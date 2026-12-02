# Snapshot corpus

All inputs needed to replay the snapshots are bundled. The reference program is the AcoustID project's Chromaprint 1.6.2 C/C++ implementation, built as a shared library and a separate `fpcalc` executable. The Swift adapter exposes the same C functions. The harness invokes each implementation and checks it against the committed expectations.

| Input | Source and purpose |
| --- | --- |
| `arpeggio.wav` | Original 18-second, 22,050 Hz stereo fixture. A silent lead-in precedes triangle-wave notes and seeded percussion with different left and right signals. `make_music.py` reproduces the audio with integer arithmetic. |
| `jfk.wav` | An 11-second, 16 kHz mono excerpt of John F. Kennedy's inaugural address. The audio was taken from [whisper.cpp v1.7.4](https://github.com/ggml-org/whisper.cpp/blob/v1.7.4/samples/jfk.wav). The project license is included alongside this document. |
| `test.mp3`, `test.mp3.fpcalc.out`, `test_51_stereo_switch.ac3`, `test_mono_11025.raw`, `test_stereo_44100.raw` | Unmodified [Chromaprint 1.6.2 fixtures](https://github.com/acoustid/chromaprint/tree/v1.6.2/tests/data). They exercise compressed decoding, channel-layout changes, individual resampled samples, and multichannel input. |
| Silence and short PCM | Generated in memory. Ten seconds of silence exercise the leading-silence gate. A 2,048-sample constant input ends before the first fingerprint item. |

`reference.json` holds 35 encoded PCM fingerprints, one per combination of five algorithms and seven input formats. `snapshots.json` holds 20 further PCM snapshots with all raw words, encoded strings and similarity hashes, plus 23 CLI records with stdout, stderr and exit status. Checksums identify the audio bytes. Chunk timestamps based on the stream position are captured exactly. Live wall-clock timestamps have a separate integration assertion.

Expectations were generated with upstream revision `3b38c100022bdfb49be7797c4828a476f1621d55`, the vDSP FFT, internal PCM resampling, and FFmpeg 9.0.2 on Apple Silicon. Decoder upgrades can change output, independently of the fingerprint algorithm. When investigating a mismatch, compare the two runs against the same FFmpeg build and inspect the first differing raw item or CLI record.

To generate a candidate for review from an upstream build, run the following from the package directory. Normal test runs only read the expectations.

```sh
python3 Tests/Snapshots/record.py "$UPSTREAM_LIBRARY" "$UPSTREAM_FPCALC" > candidate.json
diff -u Tests/ChromaprintTests/Fixtures/snapshots.json candidate.json
```
