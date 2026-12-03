# Chromaprint 1.6.2 for Swift

Generate AcoustID-compatible audio fingerprints from signed 16-bit PCM or decoded audio files. The root package uses a portable eight-lane Swift SIMD real FFT and lets you select the PCM resampler at build time. The default fixed-point resampler uses contiguous dot products and a single filter phase for integer downsampling ratios. The root package has no external package dependencies or C targets. The native integrations are in a separate local SwiftPM package under `Native/`.

| SwiftPM product | Use | Dependencies |
| --- | --- | --- |
| `Chromaprint` | Fingerprint PCM, encode and decode, compute similarity hashes, and match recordings | Swift and platform frameworks |
| `ChromaprintFFmpeg` | Decode a file or stream to the same mono PCM that `fpcalc` uses | FFmpeg development libraries |
| `fpcalc` | Run the command-line calculator | FFmpeg development libraries |
| `ChromaprintC` | Call the Swift implementation through the 1.6.2 C header | Swift runtime and platform frameworks |

## Add the package

Requires a Swift 6.1 or newer toolchain. To use the default resampler in Xcode, choose **Add Package Dependencies → Add Local**, select the extracted directory, and add the `Chromaprint` product. In a SwiftPM consumer, choose a dependency declaration in `Package.swift` and depend on the same product for every variant.

```swift
// Choose one package dependency.
.package(path: "../Chromaprint-1.6.2")                                // Default
.package(path: "../Chromaprint-1.6.2", traits: ["CoreAudioResampler"])  // Apple platforms
.package(path: "../Chromaprint-1.6.2", traits: ["NoResampler"])         // Pre-resampled PCM

// Target dependency.
.product(name: "Chromaprint", package: "Chromaprint-1.6.2")
```

### Choose a resampler

| SwiftPM trait | PCM input | Chromaprint build |
| --- | --- | --- |
| `FFmpegResampler` (default) | Resamples with the upstream-compatible fixed-point Swift port on all supported platforms | Includes the LGPL-2.1-or-later resampler |
| `CoreAudioResampler` | Uses Apple's Core Audio converter. Fingerprints for resampled audio can differ from the fixed-point version | MIT |
| `NoResampler` | Requires 11,025 Hz PCM, including multichannel input | MIT |

All builds downmix to mono and bypass conversion at 11,025 Hz. Without a resampler, a different rate causes the `Fingerprinter` initializer, the one-shot `Fingerprint` initializer, or `restart(sampleRate:channels:)` to throw `ChromaprintError.invalidAudioFormat`.

An explicit trait set replaces the default for that dependency declaration. SwiftPM combines trait requests across the dependency graph. Use the same explicit selection on every dependency that requests a resampler, including `Native/` if present. Incompatible requests fail at build time. You can also pass `traits: []` to request no traits. Use `["NoResampler"]` to detect another dependency requesting a resampler as a conflict.

Build from this checkout with SwiftPM.

```sh
swift build --target Chromaprint
swift build --target Chromaprint --traits CoreAudioResampler
swift build --target Chromaprint --traits NoResampler
swift build --target Chromaprint --disable-default-traits
```

Only the optional decoder and CLI require system FFmpeg. To build these products, install FFmpeg headers, libraries, and pkg-config. On macOS, run `brew install ffmpeg pkgconf`. On Debian or Ubuntu, install `pkg-config libavformat-dev libavcodec-dev libavutil-dev libswresample-dev`.

```sh
swift build --package-path Native -c release
swift test -c release
swift run --package-path Native -c release fpcalc -json recording.flac
```

## Use the Swift library

```swift
import Chromaprint

func identify(stereoPCM: [Int16], sampleRate: Int) throws -> String {
    let fp = try Fingerprint(samples: stereoPCM, sampleRate: sampleRate, channels: 2)
    return try fp.encoded()
}
```

For a microphone or decoder, construct a `Fingerprinter` and feed interleaved `Int16` samples as they arrive. It accepts an array, a slice, or an `UnsafeBufferPointer<Int16>`. Buffers may split a multichannel sample frame. `finish()` processes pending input and returns an immutable snapshot. You can continue feeding afterward. A short recording can produce an empty fingerprint while the analysis window fills.

Check `resamplingError` after feeding or finishing a streaming session. A conversion failure leaves the last valid fingerprint prefix available and stops input processing until a successful restart. The one-shot initializer throws conversion errors.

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

The example processes the entire file. The CLI defaults to the first 120 seconds. File duration comes from FFmpeg stream or container metadata and can be zero for a live stream. FFmpeg selects the audio stream and handles mid-stream channel-layout changes. For a capture device that supplies PCM directly, pass its rate and channel count to `Fingerprinter`. If the build has no resampler, convert the PCM to 11,025 Hz before feeding it.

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

Build the dynamic product with `swift build --package-path Native -c release --product ChromaprintC`. Add `--traits CoreAudioResampler` or `--traits NoResampler` for an MIT build. If you depend on the native package from SwiftPM, select the trait on its dependency declaration, for example `.package(path: "../Chromaprint-1.6.2/Native", traits: ["NoResampler"])`.

The header is in `Native/Sources/ChromaprintC/include/chromaprint.h`. Link with `-lChromaprintC` and make the Swift runtime available to the loader. All 24 public `chromaprint_*` functions retain the 1.6.2 signatures and allocation conventions. In a no-resampler build, `chromaprint_start` returns 0 for rates other than 11,025 Hz. A conversion error causes `chromaprint_feed` and `chromaprint_finish` to return 0 until a successful restart.

## Linting

CI uses [SwiftLint 0.65.1](https://github.com/realm/SwiftLint/releases/tag/0.65.1) to check both Swift packages. With that version on your `PATH`, run this from the repository root:

```sh
swiftlint lint --config .swiftlint.yml --disable-sourcekit --no-cache
```

## Compatibility checks

Run the core tests with `swift test -c release` and the file-decoder integration tests with `swift test --package-path Native -c release`. Add `--traits CoreAudioResampler` or `--traits NoResampler` to run the core tests for that build. The default tests include sample-exact resampling vectors, and every build runs the 11,025 Hz reference vectors. `bash Tests/Integration/resamplers.sh NoResampler` checks a downstream Swift build and the C library for that trait. Pass `CoreAudioResampler` on Apple platforms to check the Core Audio build.

To run the complete suite against both implementations, build the [upstream 1.6.2 source](https://github.com/acoustid/chromaprint/releases/tag/v1.6.2) with CMake. Use the same FFmpeg installation for both builds. The runner requires Python 3, Bash, a C compiler, pkg-config, the FFmpeg command-line tools, and the FFmpeg development libraries. From the extracted Swift package, with the upstream source in a sibling directory named `chromaprint-upstream`, run:

```sh
cmake -S ../chromaprint-upstream -B ../chromaprint-reference -DBUILD_TOOLS=ON \
  -DBUILD_TESTS=OFF -DBUILD_SHARED_LIBS=ON -DUSE_INTERNAL_AVRESAMPLE=ON -DCMAKE_BUILD_TYPE=Release
cmake --build ../chromaprint-reference --parallel
Tests/run-all.sh ../chromaprint-reference
Tests/run-all.sh ../chromaprint-reference -Xswiftc -DCHROMAPRINT_ACCELERATE
```

Each run checks 55 PCM and 23 CLI snapshots independently on upstream and Swift, compares 35 additional CLI scenarios directly, and compiles a C caller against each shared library. CLI checks include overlap continuity, signed output, stdin, duration limits, multiple files, input names starting with a dash, and usable output after an interrupted FLAC transfer. On Apple platforms the two invocations exercise the portable Swift FFT and Accelerate, respectively. The [corpus notes](Tests/Snapshots/PROVENANCE.md) identify the audio and explain how to review a snapshot change.

To stress-test fingerprint parity on your own audio collection, run the manual corpus test with Python 3 and `ffprobe` on `PATH`.

```sh
python3 Tests/Integration/fingerprint-parity.py /path/to/audio \
  --c-fpcalc ../chromaprint-reference/src/cmd/fpcalc
```

The test scans subdirectories for audio streams and compares every raw fingerprint word over the full recording for all five algorithms. Pass `--algorithm 2` to test only the default AcoustID algorithm. The upstream executable defaults to `fpcalc` on `PATH`. The test builds the Swift executable in release mode unless you pass `--swift-fpcalc /path/to/swift/fpcalc`. Use the same FFmpeg build for both executables and `ffprobe`.

The test continues after errors and exits `1` if it finds a mismatch, encounters an audio or scan error, or finds no audio to compare. Clips too short to produce a fingerprint count as errors. Usage and setup errors exit `2`.

Verified on Apple Silicon macOS with Swift 6.4.4 and FFmpeg 9.0.2. Platform and decoder differences can be investigated with the same runner.

## Performance benchmark

Build the upstream shared library as above, then build the Swift C-compatible library in release mode. Supply both paths to the benchmark.

```sh
swift build --package-path Native -c release --product ChromaprintC
bin=$(swift build --package-path Native -c release --show-bin-path)
python3 -B Tests/Benchmarks/pcm.py \
  ../chromaprint-reference/src/libchromaprint.so "$bin/libChromaprintC.so"
```

On macOS, use the corresponding `.dylib` paths. The benchmark repeats bundled PCM fixtures to 120 seconds for 11,025 Hz mono, 44,100 Hz stereo, and 16,000 Hz mono. It checks fingerprint equality before reporting median process CPU time over 11 interleaved runs. Pass `--baseline` with a previous Swift library to include it in the same run, or `--algorithm` to select another CLI algorithm number. Record the upstream version and FFT backend when sharing results.

## Source and licensing

See [LICENSE.md](LICENSE.md) for the MIT and LGPL notices and the scope of each build. The fixed-point resampler's license text is in [COPYING.LESSER](COPYING.LESSER). The [fixture provenance](Tests/Snapshots/PROVENANCE.md) records the licenses and sources of the bundled audio.
