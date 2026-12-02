# Chromaprint 1.6.2 for Swift

Generate AcoustID-compatible audio fingerprints from signed 16-bit PCM or decoded audio files. The DSP pipeline, fixed-point PCM resampler, fingerprint codec, matcher, and command-line logic are implemented in Swift. The root package uses a portable four-lane Swift SIMD radix-2 FFT on every platform. The fixed-point resampler uses eight-lane integer SIMD for filters up to 32 taps and a contiguous dot product for longer filters. It has no package dependencies or C targets. The native integrations are in a separate local SwiftPM package under `Native/`.

| SwiftPM product | Use | Dependencies |
| --- | --- | --- |
| `Chromaprint` | Fingerprint PCM, encode and decode, compute similarity hashes, and match recordings | Swift and platform frameworks |
| `ChromaprintFFmpeg` | Decode a file or stream to the same mono PCM that `fpcalc` uses | FFmpeg development libraries |
| `fpcalc` | Run the command-line calculator | FFmpeg development libraries |
| `ChromaprintC` | Call the Swift implementation through the 1.6.2 C header | Swift runtime and platform frameworks |

## Add the package

Requires a Swift 5.9 or newer toolchain. In Xcode, use **Add Package Dependencies → Add Local** and select the extracted directory. Select the `Chromaprint` product for an app that already decodes audio. For a SwiftPM consumer with the package alongside it, add these entries to its manifest.

```swift
// Package dependencies
.package(path: "../Chromaprint-1.6.2")

// Target dependencies
.product(name: "Chromaprint", package: "Chromaprint-1.6.2")
```

Only the optional decoder and CLI require FFmpeg. To build these products, install FFmpeg headers, libraries, and pkg-config. On macOS, run `brew install ffmpeg pkgconf`. On Debian or Ubuntu, install `pkg-config libavformat-dev libavcodec-dev libavutil-dev libswresample-dev`. The core library builds on its own with `swift build --target Chromaprint`.

```sh
swift build --package-path Native -c release
swift test -c release
swift run --package-path Native -c release fpcalc -json recording.flac
```

## Use the Swift library

```swift
import Chromaprint

func identify(stereoPCM: [Int16]) throws -> String {
    let fp = try Fingerprint(samples: stereoPCM, sampleRate: 44_100, channels: 2)
    return try fp.encoded()
}
```

For a microphone or decoder, construct a `Fingerprinter` and feed interleaved `Int16` samples as they arrive. It accepts an array, a slice, or an `UnsafeBufferPointer<Int16>`. Buffers may split a multichannel sample frame. `finish()` flushes the current input and returns an immutable snapshot. A short recording can produce an empty fingerprint while the analysis window fills.

For decoded files, explicitly add the nested `Native/` package as a second local dependency and select its `ChromaprintFFmpeg` product. Keep the extracted directory structure so its relative core dependency resolves.

```swift
import Chromaprint
import ChromaprintFFmpeg
import Foundation

func identify(file: URL) throws -> (duration: TimeInterval, fingerprint: String) {
    let reader = try AudioFileReader(url: file)
    let engine = try Fingerprinter(sampleRate: Algorithm.sampleRate)
    while let pcm = try reader.read() {
        engine.feed(pcm)
    }
    return (reader.duration, try engine.finish().encoded())
}
```

The example processes the entire file. The CLI defaults to the first 120 seconds. File duration comes from FFmpeg stream or container metadata and can be zero for a live stream. FFmpeg selects the audio stream and handles mid-stream channel-layout changes. For a capture device that supplies PCM directly, pass its native rate and channel count to `Fingerprinter` to use the library resampler.

| Operation | Swift API |
| --- | --- |
| Read raw 32-bit items | `fp.rawValues` |
| Encode for AcoustID | `try fp.encoded()` |
| Encode binary data | `try fp.compressed()` |
| Read either representation | `try Fingerprint(encoded: text)` or `try Fingerprint(compressed: data)` |
| Inspect the first four bytes or six Base64 characters | `try FingerprintHeader(compressed: data)` or `try FingerprintHeader(encoded: text)` |
| Compute a 32-bit similarity hash | `fp.similarityHash` |
| Find matching ranges of two raw fingerprints | `try FingerprintMatcher().matches(between: first, and: second)` |
| Read a live snapshot or clear emitted items while retaining history | `engine.fingerprint`, `engine.clearFingerprint()` |
| Start another analysis | `engine.restart()` or `try engine.restart(sampleRate:channels:)` |
| Get item spacing and pipeline delay | `algorithm.itemDuration`, `algorithm.delay` in samples, with corresponding `InSeconds` and `InMilliseconds` properties |

The matcher returns ranges in fingerprint items. Multiply a range's lower bound by the algorithm's item duration in seconds to obtain its start time. Its audio duration includes the algorithm delay. Scores are mean differing bits per item. The matcher uses the reference threshold of 10 and adds a small random perturbation to break ties, so low-order score digits can vary.

### Algorithms

| Swift | Wire ID | CLI | Analysis |
| --- | ---: | ---: | --- |
| `.test1` | 0 | 1 | Original classifier bank |
| `.test2` (default) | 1 | 2 | Standard AcoustID classifier bank |
| `.test3` | 2 | 3 | 4,096-sample hop, matching the effective 1.6.2 pipeline |
| `.test4` | 3 | 4 | Standard bank with leading-silence removal |
| `.test5` | 4 | 5 | 2,048-sample FFT with a 1,024-sample hop |

Algorithm 4 uses a 55-sample amplitude window. Set `engine.silenceThreshold` to override its default of 50. As in 1.6.2, restarting a session preserves the silence gate. Create a fresh instance for each recording that should trim its own leading silence.

## Command line

```sh
fpcalc -json recording.flac
fpcalc -raw -signed -plain recording.m4a
fpcalc -chunk 20 -overlap -length 0 -json concert.wav
fpcalc -format s16le -rate 44100 -channels 2 - < recording.pcm
```

`fpcalc -help` lists all options, including absolute timestamps, forced input formats, algorithm selection, and decode-error handling. Multiple filenames are processed in argument order. Each JSON result is one line.

## C callers

Build the dynamic product with `swift build --package-path Native -c release --product ChromaprintC`. The original header is in `Native/Sources/ChromaprintC/include/chromaprint.h`. Link with `-lChromaprintC` and make the Swift runtime available to the loader. All 24 public `chromaprint_*` functions retain the 1.6.2 signatures and allocation conventions.

## Compatibility checks

Run the core tests with `swift test -c release` and the file-decoder integration tests with `swift test --package-path Native -c release`. These tests use bundled inputs and committed expected results. They cover the FFT, all six classifier masks, quantizer boundaries, the integral-image ring buffer, sample-exact resampling, streaming state, codec boundaries, similarity hashing, matching, and FFmpeg decoding.

To run the complete suite against both implementations, build the [upstream 1.6.2 source](https://github.com/acoustid/chromaprint/releases/tag/v1.6.2) with CMake. Use the same FFmpeg installation for both builds. The runner requires Python 3, Bash, a C compiler, pkg-config, the FFmpeg command-line tools, and the FFmpeg development libraries. From the extracted Swift package, with the upstream source in a sibling directory named `chromaprint-upstream`, run:

```sh
cmake -S ../chromaprint-upstream -B ../chromaprint-reference -DBUILD_TOOLS=ON \
  -DBUILD_TESTS=OFF -DBUILD_SHARED_LIBS=ON -DUSE_INTERNAL_AVRESAMPLE=ON -DCMAKE_BUILD_TYPE=Release
cmake --build ../chromaprint-reference --parallel
Tests/run-all.sh ../chromaprint-reference
Tests/run-all.sh ../chromaprint-reference -Xswiftc -DCHROMAPRINT_ACCELERATE
```

Each run checks 55 PCM and 23 CLI snapshots independently on upstream and Swift, compares 35 additional CLI scenarios directly, and compiles a C caller against each shared library. CLI checks include overlap continuity, signed output, stdin, duration limits, multiple files, input names starting with a dash, and usable output after an interrupted FLAC transfer. On Apple platforms the two invocations exercise the portable Swift FFT and Accelerate, respectively. The [corpus notes](Tests/Snapshots/PROVENANCE.md) identify the audio and explain how to review a snapshot change.

Verified on Apple Silicon macOS with Swift 6.4.4 and FFmpeg 9.0.2. Platform and decoder differences can be investigated with the same runner.

## Source and licensing

`LICENSE.md` contains the upstream notices. The Swift resampler derives from FFmpeg's LGPL-2.1-or-later resampler. Its license text is included in `COPYING.LESSER`. The Chromaprint-specific algorithms and trained classifier tables carry the upstream MIT notice. The optional decoder links to your FFmpeg installation.
