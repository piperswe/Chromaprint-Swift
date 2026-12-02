"""Check a fixed corpus independently against the upstream and Swift 1.6.2 builds."""
import argparse
from array import array
import difflib
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import wave

from native import Native

HERE = Path(__file__).resolve().parent
FIX = HERE.parent / "ChromaprintTests" / "Fixtures"
GOLDEN = FIX / "snapshots.json"


def samples(data):
    pcm = array("h", data)
    if sys.byteorder == "big":
        pcm.byteswap()
    return pcm


def pcm_inputs():
    for file in ("arpeggio.wav", "jfk.wav"):
        with wave.open(str(FIX / file)) as wav:
            yield file, wav.getframerate(), wav.getnchannels(), samples(wav.readframes(wav.getnframes()))
    yield "silence", 11025, 1, array("h", [0]) * 110250
    yield "short", 11025, 1, array("h", [1000]) * 2048


def legacy_snapshots(native):
    source = samples((FIX / "test_stereo_44100.raw").read_bytes())
    cases = json.loads((FIX / "reference.json").read_text())
    matrix = {(r, c, a) for r, c in [(1001, 1), (8000, 1), (11025, 1), (16000, 2), (44100, 2),
                                      (48000, 3), (96000, 1)] for a in range(5)}
    if len(cases) != len(matrix) or {(v["rate"], v["channels"], v["algorithm"]) for v in cases} != matrix:
        raise ValueError("Incomplete PCM snapshot matrix")
    for rate, channels in sorted({(r, c) for r, c, _ in matrix}):
        total = rate * channels * 10 + 1
        pcm = (source * (total // len(source) + 1))[:total]
        lead = rate * channels // 2
        pcm[:lead] = array("h", [0]) * lead
        for v in cases:
            if (rate, channels) == (v["rate"], v["channels"]):
                actual = native.fingerprint(pcm, rate, channels, v["algorithm"])["encoded"]
                compare(f"PCM {rate}/{channels}/algorithm {v['algorithm']}", v["encoded"], actual)
    return len(cases)


def cli_cases():
    for file in ("arpeggio.wav", "jfk.wav", "test.mp3"):
        for algorithm in range(1, 6):
            yield f"{file}-a{algorithm}", ["-a", str(algorithm), "-json", file], None
    yield "signed-raw", ["-signed", "-raw", "-plain", "jfk.wav"], None
    yield "duration-limit", ["-json", "-length", "6.75", "arpeggio.wav"], None
    for overlap in (False, True):
        opts = ["-overlap"] if overlap else []
        yield f"chunks-overlap-{overlap}", ["-json", "-chunk", "5.5", *opts, "arpeggio.wav"], None
    yield "multiple-inputs", ["-text", "jfk.wav", "arpeggio.wav"], None
    yield "raw-stdin", ["-f", "s16le", "-c", "2", "-r", "16000", "-json", "-"], (FIX / "test_stereo_44100.raw").read_bytes()
    yield "ac3-layout-switch", ["-json", "-"], (FIX / "test_51_stereo_switch.ac3").read_bytes() * 70
    yield "too-short", ["-f", "s16le", "-c", "1", "-r", "11025", "-"], bytes(8192)


def cli_output(binary, args, stdin):
    p = subprocess.run([binary, *args], cwd=FIX, input=stdin or b"", capture_output=True, timeout=30)
    return dict(status=p.returncode, stdout=p.stdout.decode("utf8"), stderr=p.stderr.decode("utf8"))


def observe(native, binary):
    pcm = {}
    for name, rate, channels, audio in pcm_inputs():
        pcm[name] = [native.fingerprint(audio, rate, channels, a) for a in range(5)]
    return dict(pcm=pcm, cli={name: cli_output(binary, args, stdin) for name, args, stdin in cli_cases()})


def compare(label, expected, actual):
    if expected != actual:
        def lines(value):
            return json.dumps(value, indent=2, sort_keys=True).splitlines()
        diff = difflib.unified_diff(lines(expected), lines(actual), fromfile="snapshot", tofile=label, lineterm="")
        raise ValueError(label + "\n" + "\n".join(diff))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--c-library", required=True, type=Path)
    parser.add_argument("--c-fpcalc", required=True, type=Path)
    parser.add_argument("--swift-library", required=True, type=Path)
    parser.add_argument("--swift-fpcalc", required=True, type=Path)
    args = parser.parse_args()
    libraries = [args.c_library, args.swift_library]
    binaries = [path.resolve(strict=True) for path in (args.c_fpcalc, args.swift_fpcalc)]
    for paths in (libraries, binaries):
        if paths[0].samefile(paths[1]) or paths[0].read_bytes() == paths[1].read_bytes():
            parser.error("Supply distinct upstream and Swift artifacts")
    expected = json.loads(GOLDEN.read_text())
    for name, digest in expected["inputs"].items():
        compare(name, digest, hashlib.sha256((FIX / name).read_bytes()).hexdigest())
    for label, library, binary in zip(("upstream C", "Swift"), libraries, binaries):
        version = subprocess.check_output([binary, "-version"], text=True)
        if not version.startswith("fpcalc version 1.6.2 "):
            raise ValueError(f"Wrong {label} executable: {version}")
        native = Native(library)
        count = legacy_snapshots(native)
        result = observe(native, binary)
        for section, cases in result.items():
            compare(f"{label} {section} case names", sorted(expected[section]), sorted(cases))
            for name, value in cases.items():
                compare(f"{label} {section}/{name}", expected[section][name], value)
        pcm = sum(len(group) for group in result["pcm"].values()) + count
        print(f"{label}: {pcm} PCM and {len(result['cli'])} CLI snapshots passed", flush=True)


if __name__ == "__main__":
    main()
