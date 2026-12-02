"""Run black-box CLI checks; optionally compare against an upstream 1.6.2 binary."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("fpcalc", type=Path)
parser.add_argument("--reference", type=Path, help="upstream fpcalc linked to the same FFmpeg libraries")
args = parser.parse_args()
program = args.fpcalc.resolve()
fixtures = Path(__file__).resolve().parents[1] / "ChromaprintTests" / "Fixtures"
mp3 = str(fixtures / "test.mp3")


def run(tool, options, data=None):
    return subprocess.run([str(tool), *options], input=data, capture_output=True, check=False, timeout=30)


def require(condition, detail):
    if not condition:
        raise AssertionError(detail)


result = run(program, ["-raw", mp3])
require(result.returncode == 0 and result.stdout == (fixtures / "test.mp3.fpcalc.out").read_bytes(),
        "MP3 output differs from the upstream fixture")
before = time.time()
result = run(program, ["-ts", "-json", "-overlap", "-chunk", "4", mp3])
after = time.time()
records = [json.loads(line) for line in result.stdout.splitlines()]
require(result.returncode == 0 and len(records) == 2, "expected two timestamped chunks")
require(before - 0.02 <= records[0]["timestamp"] <= after + 0.02, "expected a UNIX timestamp")
require(records[0]["duration"] > 4 and all(row["fingerprint"] for row in records), "invalid overlap")
for options in [[], ["-unknown"], ["-a", "0", mp3], ["-length", "-1", mp3], ["-format", "missingformat", mp3]]:
    require(run(program, options).returncode == 2, f"expected exit 2 for {options}")
print("CLI fixture, timestamp, and error checks passed")

if args.reference:
    reference = args.reference.resolve()
    cases = []
    for algorithm in range(1, 6):
        for options in [[], ["-raw", "-signed", "-json"], ["-length", "5", "-plain"],
                        ["-chunk", "4", "-overlap", "-json"], ["-chunk", "4", "-json"]]:
            cases.append((["-a", str(algorithm), *options, mp3], None))
    cases.extend([
        (["-raw", mp3, mp3], None),
        (["-json", "--", mp3], None),
        (["-json", "-"], Path(mp3).read_bytes()),
        (["-f", "s16le", "-r", "8000", "-c", "2", "-json", "-"],
         (fixtures / "test_stereo_44100.raw").read_bytes()),
        (["-version"], None),
        (["-json", "-"], (fixtures / "test_51_stereo_switch.ac3").read_bytes() * 70),
    ])
    with tempfile.TemporaryDirectory() as temp:
        for extension in ["flac", "m4a", "ogg", "wav"]:
            path = str(Path(temp) / ("test." + extension))
            subprocess.run(["ffmpeg", "-v", "error", "-i", mp3, path], check=True)
            cases.append((["-json", path], None))
        for options, data in cases:
            actual = run(program, options, data)
            expected = run(reference, options, data)
            if expected.returncode == 0:
                require(bool(expected.stdout.strip()), f"reference produced no output for {options}")
            require((actual.returncode, actual.stdout) == (expected.returncode, expected.stdout),
                    f"reference mismatch for {options}: {actual.stderr.decode(errors='replace')}")
    print(f"Matched upstream stdout and exit status for {len(cases)} cases")

# Concatenating overlapped raw output must reconstruct one continuous stream.
# Plain and signed representations must preserve every bit of each raw item.
music = str(fixtures / "arpeggio.wav")
for algorithm in range(1, 6):
    opts = ["-a", str(algorithm), "-length", "0", "-raw"]
    whole = run(program, [*opts, "-json", music])
    split = run(program, [*opts, "-json", "-chunk", "5.5", "-overlap", music])
    signed = run(program, [*opts, "-signed", "-plain", music])
    require(all(r.returncode == 0 for r in [whole, split, signed]), f"algorithm {algorithm} failed")
    words = json.loads(whole.stdout)["fingerprint"]
    chunks = [json.loads(line) for line in split.stdout.splitlines()]
    require(len(chunks) >= 2 and chunks[0]["timestamp"] == 0, "missing initial chunk")
    require([v for chunk in chunks for v in chunk["fingerprint"]] == words, "lost a boundary item")
    require([int(v) & 0xffffffff for v in signed.stdout.split(b",")] == words, "signed round-trip")

with tempfile.TemporaryDirectory() as directory:
    path = Path(directory) / "-filename with spaces.mp3"
    path.write_bytes(Path(mp3).read_bytes())
    result = subprocess.run([str(program), "-raw", "--", path.name], cwd=directory, capture_output=True, timeout=30)
    require(result.returncode == 0 and result.stdout == (fixtures / "test.mp3.fpcalc.out").read_bytes(),
            "literal filename after option terminator")
print("CLI overlap continuity, signed conversion, and literal path checks passed")

# A live input has no duration metadata. Its emitted item count distinguishes
# the 120-second default from unlimited input even on an all-zero stream.
pcm = bytes(122 * 11025 * 2)
for flags, seconds in [([], 120), (["-length", "0"], 122)]:
    result = run(program, ["-raw", "-json", "-format", "s16le", "-rate", "11025",
                           "-channels", "1", *flags, "-"], pcm)
    require(result.returncode == 0 and
            len(json.loads(result.stdout)["fingerprint"]) == (seconds * 11025 - 28666) // 1365,
            f"unexpected item count for {seconds} seconds")

if args.reference:
    # An interrupted transfer contains valid audio followed by a partial frame.
    with tempfile.TemporaryDirectory() as directory:
        audio = Path(directory) / "interrupted.flac"
        subprocess.run(["ffmpeg", "-v", "error", "-i", music, str(audio)], check=True)
        with audio.open("r+b") as file:
            file.truncate(audio.stat().st_size // 2)
        for flags, status in [([], 3), (["-ignore-errors"], 0)]:
            options = ["-json", *flags, str(audio)]
            expected = run(reference, options)
            actual = run(program, options)
            require(expected.returncode == actual.returncode == status and
                    json.loads(expected.stdout)["fingerprint"] and actual.stdout == expected.stdout
                    and actual.stderr, f"partial decoding failed for {flags}")
    print("Partial decode and ignore-errors checks passed")
