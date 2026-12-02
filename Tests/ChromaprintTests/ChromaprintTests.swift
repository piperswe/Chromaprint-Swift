import Foundation
import XCTest

@testable import Chromaprint

final class ChromaprintTests: XCTestCase {
  private func originalPCM() throws -> [Int16] {
    Fixture.pcm(try Data(contentsOf: Fixture.url("test_stereo_44100.raw")))
  }

  #if FFmpegResampler
  func testUpstreamAPIVector() throws {
    let engine = try Fingerprinter(sampleRate: 44100)
    engine.feed(try originalPCM())
    let result = engine.finish()
    XCTAssertEqual(try result.encoded(), "AQAAC0kkZUqYREkUnFAXHk8uuMZl6EfO4zu-4ABKFGESWIIMEQE")
    XCTAssertEqual(result.similarityHash, 3_732_003_127)
  }
  #endif

  func testTaggedReferenceAcrossFormatsAndFeedBoundaries() throws {
    struct Vector: Decodable {
      let rate, channels: Int
      let algorithm: UInt8
      let encoded: String
    }
    let cases = try JSONDecoder().decode(
      [Vector].self, from: Data(contentsOf: Fixture.url("reference.json")))
    let source = try originalPCM()
    for vector in cases {
      #if !FFmpegResampler
        guard vector.rate == Algorithm.sampleRate else { continue }
      #endif
      let algorithm = try XCTUnwrap(Algorithm(rawValue: vector.algorithm))
      let engine = try Fingerprinter(
        sampleRate: vector.rate, channels: vector.channels, algorithm: algorithm)
      let total = vector.rate * vector.channels * 10 + 1
      var cursor = 0
      while cursor < total {
        let end = min(total, cursor + 4093)
        engine.feed(
          (cursor..<end).lazy.map { i in
            i < vector.rate * vector.channels / 2 ? 0 : source[i % source.count]
          })
        cursor = end
      }
      let result = engine.finish()
      let label = "algorithm \(algorithm), \(vector.rate) Hz, \(vector.channels) channels"
      XCTAssertEqual(try result.encoded(), vector.encoded, label)
      XCTAssertEqual(result, try Fingerprint(encoded: vector.encoded), label)
    }
  }

  func testCodecAndHeader() throws {
    let fp = Fingerprint(rawValues: [1, 0], algorithmID: 55)
    XCTAssertEqual(try fp.compressed(), Data([55, 0, 0, 2, 65, 0]))
    XCTAssertEqual(try fp.encoded(), "NwAAAkEA")
    XCTAssertEqual(try Fingerprint(encoded: "NwAAAkEA"), fp)
    let header = try FingerprintHeader(encoded: "NwAAAk")
    XCTAssertEqual(header.count, 2)
    XCTAssertEqual(header.algorithmID, 55)
    XCTAssertNil(header.algorithm)
    XCTAssertEqual(
      try Fingerprint(compressed: Data([1, 0, 0, 1, 7, 25, 255])).rawValues, [1 << 31])
    XCTAssertEqual(try Fingerprint(compressed: Data([2, 0, 0, 0, 255])).rawValues, [])
    XCTAssertEqual(try Fingerprint(rawValues: []).encoded(), "AQAAAA")
    XCTAssertEqual(Fingerprint(rawValues: [19681, 22345, 312312, 453425]).similarityHash, 17249)
    for bytes: [UInt8] in [
      [], [1, 0, 0], [1, 255, 255, 255], [0, 0, 0, 1, 7],
      [0, 0, 0, 1, 7, 26], [0, 0, 0, 1, 182, 109, 3],
    ] {
      XCTAssertThrowsError(try Fingerprint(compressed: Data(bytes)))
    }
  }

  func testClearingRetainsAnalysisHistoryAndRestartClearsIt() throws {
    let samples = try originalPCM()
    let streaming = try Fingerprinter(sampleRate: 11025)
    let continuous = try Fingerprinter(sampleRate: 11025)
    continuous.feed(samples)
    continuous.feed(samples)
    streaming.feed(samples)
    let first = streaming.finish()
    streaming.clearFingerprint()
    XCTAssertTrue(streaming.fingerprint.rawValues.isEmpty)
    streaming.feed(samples)
    XCTAssertEqual(first.rawValues + streaming.finish().rawValues, continuous.finish().rawValues)
    streaming.restart()
    streaming.feed(samples)
    XCTAssertEqual(streaming.finish(), first)
  }

  func testSilenceAndInputValidation() throws {
    #if FFmpegResampler
      let stream = try Fingerprinter(sampleRate: 44100)
      stream.feed(repeatElement(Int16(0), count: 130 * 1024))
    #else
      let stream = try Fingerprinter(sampleRate: Algorithm.sampleRate)
      stream.feed(repeatElement(Int16(0), count: 130 * 256))
    #endif
    XCTAssertEqual(try stream.finish().encoded(), "AQAAA0mUaEkSRZEGAA")
    let trim = try Fingerprinter(sampleRate: 11025, algorithm: .test4)
    trim.silenceThreshold = 100
    trim.feed(repeatElement(Int16(100), count: 44100))
    XCTAssertTrue(trim.finish().rawValues.isEmpty)
    trim.feed(repeatElement(Int16(110), count: 44100))
    XCTAssertFalse(trim.finish().rawValues.isEmpty)
    XCTAssertThrowsError(try Fingerprinter(sampleRate: 1000))
    XCTAssertThrowsError(try Fingerprinter(sampleRate: 11025, channels: 0))
  }

  func testMatcherFindsOffsetAndEmptyInputs() throws {
    let words = (0..<100).map { UInt32($0) &* 2_654_435_761 }
    let a = Fingerprint(rawValues: words)
    let b = Fingerprint(rawValues: Array(words[17..<87]))
    let matcher = FingerprintMatcher()
    let segments = try matcher.matches(between: a, and: b)
    XCTAssertEqual(segments.map(\.firstRange), [17..<87])
    XCTAssertEqual(segments.map(\.secondRange), [0..<70])
    XCTAssertLessThan(try XCTUnwrap(segments.first).score, 0.001)
    XCTAssertTrue(try matcher.matches(between: a, and: Fingerprint(rawValues: [])).isEmpty)
    XCTAssertThrowsError(
      try matcher.matches(between: a, and: Fingerprint(rawValues: words, algorithm: .test3)))
  }
}
