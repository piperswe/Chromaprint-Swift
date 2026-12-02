"""Compare upstream and Swift Chromaprint fingerprints for a directory of audio files."""

import argparse
import filecmp
import json
import mimetypes
import os
from pathlib import Path
import shutil
import subprocess
import sys


# Some audio suffixes are absent from the platform's MIME database. Suffixes
# are used only when probing fails, so a damaged audio file counts as an error.
AUDIO_SUFFIXES = set("""
.aac .ac3 .aif .aifc .aiff .alac .amr .ape .au .caf .dff .dsf .dts .eac3
.flac .m4a .m4b .mka .mp2 .mp3 .mpc .oga .ogg .opus .pcm .ra .tak .tta
.wav .wma .wv
""".split())
ALGORITHMS = range(1, 6)


def executable(path, name):
    candidate = path if path is not None else shutil.which(name)
    if candidate is None:
        raise RuntimeError(f"Could not find {name} on PATH")
    # Preserve the invoked filename for tools provided by a dispatching shim.
    candidate = Path(candidate).absolute()
    if not candidate.is_file() or not os.access(candidate, os.X_OK):
        raise RuntimeError(f"{name} is not executable at {candidate}")
    return candidate


def run(command):
    return subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True)


def failure(result):
    detail = result.stderr.decode(errors="replace").strip()
    status = f"exit status {result.returncode}"
    return f"{status} ({detail})" if detail else status


def output(command):
    result = run(command)
    if result.returncode:
        raise RuntimeError(f"{command[0]} failed with {failure(result)}")
    return result.stdout


def build_swift_fpcalc():
    package = Path(__file__).resolve().parents[2] / "Native"
    command = ["swift", "build", "--package-path", package, "-c", "release", "--product", "fpcalc"]
    print("Building Swift fpcalc in release mode", flush=True)
    subprocess.run(command, check=True)
    directory = Path(os.fsdecode(output([*command, "--show-bin-path"]).strip()))
    return directory / "fpcalc"


def has_audio(probe, path):
    result = run([probe, "-v", "error", "-select_streams", "a", "-show_entries", "stream=index",
                  "-of", "csv=p=0", "-i", path])
    if result.returncode:
        media_type, _ = mimetypes.guess_type(path.name, strict=False)
        if path.suffix.lower() in AUDIO_SUFFIXES or (media_type or "").startswith("audio/"):
            raise RuntimeError(f"ffprobe failed with {failure(result)}")
        return False
    return bool(result.stdout.strip())


def fingerprint(tool, path, algorithm):
    payload = output([tool, "-length", "0", "-algorithm", str(algorithm), "-raw", "-json", "--", path])
    if not payload.strip():
        raise RuntimeError("no fingerprint output")
    try:
        record = json.loads(payload)
    except ValueError as error:
        raise RuntimeError(f"invalid fingerprint JSON ({error})") from error
    words = record.get("fingerprint") if isinstance(record, dict) else None
    if words == []:
        raise RuntimeError("empty fingerprint")
    if not isinstance(words, list) or any(
        type(word) is not int or not 0 <= word <= 0xFFFFFFFF for word in words
    ):
        raise RuntimeError("expected a fingerprint of unsigned 32-bit words")
    return words


def compare(tools, path, algorithm):
    fingerprints, errors = [], []
    for label, tool in tools:
        try:
            fingerprints.append(fingerprint(tool, path, algorithm))
        except (OSError, RuntimeError) as error:
            errors.append(f"{label} ({error})")
    if errors:
        return " and ".join(errors)
    upstream, swift = fingerprints
    if upstream == swift:
        return None
    detail = f"fingerprint mismatch (C {len(upstream)} words, Swift {len(swift)} words)"
    for index, (expected, actual) in enumerate(zip(upstream, swift), start=1):
        if expected != actual:
            return f"{detail}, first difference at word {index} (C {expected}, Swift {actual})"
    return detail


def check_corpus(root, probe, tools, algorithms):
    matched = audio = skipped = comparisons = failed = scan_errors = 0

    def scan_error(error):
        nonlocal scan_errors
        scan_errors += 1
        print(f"ERROR {error}", file=sys.stderr, flush=True)

    for directory, subdirectories, names in os.walk(root, onerror=scan_error):
        subdirectories.sort()
        for name in sorted(names):
            path = Path(directory) / name
            label = repr(str(path.relative_to(root)))
            try:
                if not path.is_file() or not has_audio(probe, path):
                    skipped += 1
                    continue
            except (OSError, RuntimeError) as error:
                scan_error(f"{label} {error}")
                continue

            audio += 1
            previous_failures = failed
            for algorithm in algorithms:
                comparisons += 1
                problem = compare(tools, path, algorithm)
                if problem:
                    failed += 1
                    print(f"FAIL {label} algorithm {algorithm} {problem}", file=sys.stderr, flush=True)
            if failed == previous_failures:
                matched += 1
                print(f"PASS {label}", flush=True)

    if not audio:
        print("ERROR No audio files to compare", file=sys.stderr, flush=True)
    print(f"{matched}/{audio} audio files matched, {comparisons - failed}/{comparisons} comparisons passed, "
          f"{skipped} files skipped, {scan_errors} scan errors", flush=True)
    return 0 if audio and not (failed or scan_errors) else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="audio corpus to scan recursively")
    parser.add_argument("--c-fpcalc", type=Path, help="upstream executable (default: fpcalc on PATH)")
    parser.add_argument("--swift-fpcalc", type=Path, help="prebuilt Swift executable (default: build Native)")
    parser.add_argument("--algorithm", type=int, choices=ALGORITHMS, help="run only this algorithm (default: all five)")
    args = parser.parse_args()

    try:
        root = args.directory.resolve(strict=True)
        if not root.is_dir():
            raise RuntimeError(f"Expected a corpus directory at {root}")
        probe = executable(None, "ffprobe")
        output([probe, "-version"])
        upstream = executable(args.c_fpcalc, "fpcalc")
        swift = executable(args.swift_fpcalc or build_swift_fpcalc(), "Swift fpcalc")
        if filecmp.cmp(upstream, swift, shallow=False):
            raise RuntimeError("Supply distinct upstream and Swift fpcalc executables")
        tools = [("upstream C", upstream), ("Swift", swift)]
        for label, tool in tools:
            version = output([tool, "-version"]).decode(errors="replace").strip()
            if not version.startswith("fpcalc version "):
                raise RuntimeError(f"Expected fpcalc version output from {tool}")
            print(f"{label} {tool} ({version})", flush=True)
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        parser.exit(2, f"ERROR {error}\n")

    algorithms = ALGORITHMS if args.algorithm is None else (args.algorithm,)
    return check_corpus(root, probe, tools, algorithms)


if __name__ == "__main__":
    sys.exit(main())
