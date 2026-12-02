import Chromaprint
import ChromaprintFFmpeg
import XCTest

private enum Fixture {
  static func url(_ name: String) throws -> URL {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<4 { root.deleteLastPathComponent() }
    return root.appendingPathComponent("Tests/ChromaprintTests/Fixtures").appendingPathComponent(name)
  }
  struct Snapshots: Decodable {
    struct Record: Decodable { let stdout: String }
    let cli: [String: Record]
  }
  static func snapshots() throws -> Snapshots {
    try JSONDecoder().decode(Snapshots.self, from: Data(contentsOf: url("snapshots.json")))
  }
  static func pcm(_ data: Data) -> [Int16] {
    stride(from: 0, to: data.count, by: 2).map { Int16(bitPattern: UInt16(data[$0]) | UInt16(data[$0+1]) << 8) }
  }
}
final class DecoderTests: XCTestCase {
  func testFFmpegFileReaderFeedsAllAlgorithmsThroughEOF() throws {
    struct Record: Decodable {
      let fingerprint: String
      let duration: Double
    }
    let snapshots = try Fixture.snapshots()
    for name in ["test.mp3", "arpeggio.wav", "jfk.wav"] {
      let reader = try AudioFileReader(url: Fixture.url(name))
      let engines = try Algorithm.allCases.map {
        try Fingerprinter(sampleRate: Algorithm.sampleRate, algorithm: $0)
      }
      while let chunk = try reader.read() {
        for engine in engines { engine.feed(chunk) }
      }
      XCTAssertNil(try reader.read())
      for (i, engine) in engines.enumerated() {
        let json = try XCTUnwrap(snapshots.cli["\(name)-a\(i+1)"])
        let record = try JSONDecoder().decode(Record.self, from: Data(json.stdout.utf8))
        XCTAssertEqual(try engine.finish().encoded(), record.fingerprint, name)
        XCTAssertEqual(reader.duration, record.duration, accuracy: 0.005, name)
      }
    }
  }

  func testRawReaderNativeRateIsSampleExact() throws {
    let url = try Fixture.url("test_mono_11025.raw")
    let reader = try AudioFileReader(
      source: url.path, inputFormat: "s16le", sampleRate: 11025, channels: 1)
    var audio = [Int16]()
    while let block = try reader.read() { audio += block }
    let expected = Fixture.pcm(try Data(contentsOf: url))
    XCTAssertEqual(audio, expected)
    XCTAssertNil(try reader.read())
  }

  func testDecoderRejectsMissingFileAndUnknownInputFormat() throws {
    let real = try Fixture.url("jfk.wav")
    for open in [
      {
        try AudioFileReader(
          url: real.deletingLastPathComponent().appendingPathComponent("absent.wav"))
      },
      { try AudioFileReader(source: real.path, inputFormat: "unknown-format") },
    ] {
      XCTAssertThrowsError(try open()) { XCTAssertTrue($0 is AudioDecodingError) }
    }
  }
}
