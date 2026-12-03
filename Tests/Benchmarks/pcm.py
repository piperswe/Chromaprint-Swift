#!/usr/bin/env python3
"""Compare release Chromaprint libraries on identical in-memory PCM."""
import argparse
from array import array
from collections import deque
from pathlib import Path
from statistics import median
import sys
from time import process_time
import wave

HERE = Path(__file__).resolve().parent
FIXTURES = HERE.parent / "ChromaprintTests" / "Fixtures"
sys.path.insert(0, str(HERE.parent / "Snapshots"))
from native import Native


def workloads():
    for name, rate, channels in (
        ("test_mono_11025.raw", 11025, 1),
        ("test_stereo_44100.raw", 44100, 2),
    ):
        pcm = array("h", (FIXTURES / name).read_bytes())
        if sys.byteorder == "big":
            pcm.byteswap()
        yield pcm, rate, channels
    with wave.open(str(FIXTURES / "jfk.wav")) as wav:
        pcm = array("h", wav.readframes(wav.getnframes()))
        if sys.byteorder == "big":
            pcm.byteswap()
        yield pcm, wav.getframerate(), wav.getnchannels()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("upstream", type=Path, help="release libchromaprint shared library")
    parser.add_argument("swift", type=Path, help="release libChromaprintC shared library")
    parser.add_argument("--baseline", type=Path, help="optional unmodified Swift library")
    parser.add_argument("--rounds", type=int, default=11)
    parser.add_argument("--seconds", type=int, default=120)
    parser.add_argument("--algorithm", type=int, choices=range(1, 6), default=2)
    args = parser.parse_args()
    if args.rounds < 1 or args.seconds < 10:
        parser.error("Use at least one round and at least 10 seconds of PCM")

    paths = {"Upstream": args.upstream, "Swift": args.swift}
    if args.baseline:
        paths["Baseline"] = args.baseline
    if len({path.resolve() for path in paths.values()}) != len(paths):
        parser.error("Supply a distinct library for each build")
    libraries = {name: Native(path) for name, path in paths.items()}

    print(f"Algorithm {args.algorithm}, {args.seconds}s PCM, "
          f"median of {args.rounds} CPU-time runs (ms)")
    print(f"{'Rate/channels':>14}  " + "  ".join(f"{name:>10}" for name in libraries)
          + f"  {'Swift/upstream':>14}")
    for source, rate, channels in workloads():
        count = args.seconds * rate * channels
        pcm = (source * ((count + len(source) - 1) // len(source)))[:count]
        times = {name: [] for name in libraries}
        order = deque(libraries)

        # Warm the libraries and validate the entire fingerprint before timing.
        expected = libraries["Upstream"].fingerprint(pcm, rate, channels, args.algorithm - 1)
        if not expected["raw"]:
            raise RuntimeError(f"Empty fingerprint at {rate} Hz / {channels} channel(s)")
        for name, native in libraries.items():
            result = native.fingerprint(pcm, rate, channels, args.algorithm - 1)
            if result != expected:
                raise RuntimeError(f"{name} fingerprint differs at {rate} Hz / {channels} channel(s)")

        for _ in range(args.rounds):
            for name in order:
                begin = process_time()
                libraries[name].fingerprint(pcm, rate, channels, args.algorithm - 1)
                times[name].append((process_time() - begin) * 1000)
            order.rotate()

        medians = {name: median(samples) for name, samples in times.items()}
        ratio = medians["Swift"] / medians["Upstream"]
        print(f"{rate:>10}/{channels:<3}  "
              + "  ".join(f"{value:>10.2f}" for value in medians.values())
              + f"  {ratio:>13.2f}x", flush=True)


if __name__ == "__main__":
    main()
