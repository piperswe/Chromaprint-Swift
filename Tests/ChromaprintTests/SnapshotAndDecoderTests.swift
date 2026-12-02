import Chromaprint
import XCTest

final class SnapshotAndDecoderTests: XCTestCase {
  func testNativeSwiftAPIAgainstCGeneratedSnapshots() throws {
    let snapshots = try Fixture.snapshots()
    let cases: [(String, Int, Int, [Int16])] = [
      ("jfk.wav", 16000, 1, try Fixture.wav("jfk.wav")),
      ("arpeggio.wav", 22050, 2, try Fixture.wav("arpeggio.wav")),
      ("silence", 11025, 1, .init(repeating: 0, count: 110250)),
      ("short", 11025, 1, .init(repeating: 1000, count: 2048)),
    ]
    for (name, rate, channels, samples) in cases {
      #if !FFmpegResampler
        guard rate == Algorithm.sampleRate else { continue }
      #endif
      let expected = try XCTUnwrap(snapshots.pcm[name])
      XCTAssertEqual(expected.count, Algorithm.allCases.count)
      for (algorithm, golden) in zip(Algorithm.allCases, expected) {
        let actual = try Fingerprint(
          samples: samples, sampleRate: rate, channels: channels, algorithm: algorithm)
        let label = "\(name), \(algorithm)"
        XCTAssertEqual(actual.rawValues, golden.raw, label)
        XCTAssertEqual(try actual.encoded(), golden.encoded, label)
        XCTAssertEqual(actual.similarityHash, golden.similarityHash, label)
      }
    }
  }

}
