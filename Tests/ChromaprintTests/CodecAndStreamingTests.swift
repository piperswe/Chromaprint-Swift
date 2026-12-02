import Chromaprint
import XCTest

final class CodecAndStreamingTests: XCTestCase {
  private func inputRate(_ fixtureRate: Int) -> Int {
    #if FFmpegResampler || CoreAudioResampler
      return fixtureRate
    #else
      return Algorithm.sampleRate
    #endif
  }

  func testWireRoundTripsAcrossByteBoundariesAndArbitraryIDs() throws {
    var seed: UInt32 = 0x3141_5926
    let dense = (0..<257).map { _ -> UInt32 in
      seed = seed &* 1_664_525 &+ 1_013_904_223
      return seed
    }
    let sparse = (0..<32).map { UInt32(1) << $0 }
    for id: UInt8 in [0, 1, 4, 55, 128, 255] {
      for n in [0, 1, 2, 3, 7, 8, 9, 255, 256, 257] {
        for values in [
          Array(dense.prefix(n)), Array(repeating: UInt32.max, count: n), Array(sparse.prefix(n)),
        ] {
          let fp = Fingerprint(rawValues: values, algorithmID: id)
          let binary = try fp.compressed()
          let encoded = try fp.encoded()
          let header = try FingerprintHeader(compressed: Data(binary.prefix(4)))
          XCTAssertEqual(header.algorithmID, id)
          XCTAssertEqual(header.count, values.count)
          XCTAssertEqual(try FingerprintHeader(encoded: String(encoded.prefix(6))), header)
          XCTAssertEqual(try Fingerprint(compressed: binary), fp)
          XCTAssertEqual(try Fingerprint(encoded: encoded), fp)
          XCTAssertTrue(
            encoded.utf8.allSatisfy {
              (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                || $0 == 45 || $0 == 95
            })
        }
      }
    }
  }

  func testCodecRejectsEachTruncatedPrefixAndAcceptsTrailingData() throws {
    let fp = Fingerprint(rawValues: [0, .max, 0, 1 << 31, 1 << 8, 0])
    let bytes = try fp.compressed()
    for end in 0..<bytes.count {
      XCTAssertThrowsError(try Fingerprint(compressed: Data(bytes.prefix(end))), "prefix \(end)") {
        XCTAssertEqual($0 as? ChromaprintError, .malformedFingerprint)
      }
    }
    XCTAssertEqual(try Fingerprint(compressed: bytes + Data([17, 255])), fp)
  }

  func testSimilarityHashCountsEachBitAndClearsTies() {
    for bit in 0..<32 {
      let mask = UInt32(1) << bit
      XCTAssertEqual(Fingerprint(rawValues: [mask, 0]).similarityHash, 0)
      XCTAssertEqual(Fingerprint(rawValues: [0, .max, mask]).similarityHash, mask)
    }
  }

  func testPartialChannelFrameSurvivesFlushButNotRestart() throws {
    let data = try Fixture.wav("arpeggio.wav")
    let rate = inputRate(22050)
    let expected = try Fingerprint(samples: data, sampleRate: rate, channels: 2)
    let engine = try Fingerprinter(sampleRate: rate, channels: 2)
    engine.feed(data.prefix(1))
    XCTAssertTrue(engine.finish().rawValues.isEmpty)
    engine.feed(data.dropFirst())
    let snapshot = engine.finish()
    XCTAssertEqual(snapshot, expected)
    engine.clearFingerprint()
    engine.feed([Int16.min])
    try engine.restart(sampleRate: rate, channels: 2)
    engine.feed(data)
    XCTAssertEqual(engine.finish(), snapshot)
  }

  func testFeedOverloadsSharePartialFramesAndBlockHistory() throws {
    let samples = try Fixture.wav("arpeggio.wav")
    let rate = inputRate(22050)
    let expected = try Fingerprinter(sampleRate: rate, channels: 2)
    expected.feed(AnySequence(samples))
    let stream = try Fingerprinter(sampleRate: rate, channels: 2)
    stream.feed(Array(samples.prefix(1)))
    stream.feed(samples[1..<1])
    stream.feed(samples[1..<65535])
    stream.feed(AnySequence(samples[65535..<65537]))
    stream.feed(Array(samples.dropFirst(65537)))
    let fingerprint = expected.finish()
    XCTAssertFalse(fingerprint.rawValues.isEmpty)
    XCTAssertEqual(stream.finish(), fingerprint)
  }

  func testInvalidRestartPreservesCurrentSessionAndFormat() throws {
    let original = try Fixture.wav("jfk.wav")
    let rate = inputRate(16000)
    let engine = try Fingerprinter(sampleRate: rate)
    engine.feed(original.prefix(50001))
    XCTAssertThrowsError(try engine.restart(sampleRate: 0, channels: 2))
    XCTAssertEqual(engine.sampleRate, rate)
    XCTAssertEqual(engine.channels, 1)
    engine.feed(original.dropFirst(50001))
    XCTAssertEqual(engine.finish(), try Fingerprint(samples: original, sampleRate: rate))
  }

  func testRestartChangesRateAndChannelCount() throws {
    let engine = try Fingerprinter(sampleRate: inputRate(48000), channels: 6)
    engine.feed([1, 2, 3])
    try engine.restart(sampleRate: 11025, channels: 1)
    let mono = Fixture.pcm(try Data(contentsOf: Fixture.url("test_mono_11025.raw")))
    let audio = mono + mono
    engine.feed(audio)
    XCTAssertEqual(engine.finish(), try Fingerprint(samples: audio, sampleRate: 11025))
  }

  #if !FFmpegResampler && !CoreAudioResampler
    func testUnsupportedRatePreservesCurrentSession() throws {
      let samples = try Fixture.wav("arpeggio.wav")
      let rate = Algorithm.sampleRate
      let stream = try Fingerprinter(sampleRate: rate, channels: 2)
      stream.feed(samples.prefix(65_537))
      let snapshot = stream.finish()
      XCTAssertThrowsError(try Fingerprinter(sampleRate: 44_100)) {
        XCTAssertEqual($0 as? ChromaprintError, .invalidAudioFormat)
      }
      XCTAssertThrowsError(try Fingerprint(samples: samples, sampleRate: 44_100)) {
        XCTAssertEqual($0 as? ChromaprintError, .invalidAudioFormat)
      }
      XCTAssertThrowsError(try stream.restart(sampleRate: 44_100, channels: 1)) {
        XCTAssertEqual($0 as? ChromaprintError, .invalidAudioFormat)
      }
      XCTAssertEqual(stream.sampleRate, rate)
      XCTAssertEqual(stream.channels, 2)
      XCTAssertEqual(stream.fingerprint, snapshot)
      stream.feed(samples.dropFirst(65_537))
      XCTAssertEqual(stream.finish(), try Fingerprint(samples: samples, sampleRate: rate, channels: 2))
    }
  #endif

  func testLengthsOutsideTheWireAndMatcherLimits() {
    let oversized = Fingerprint(rawValues: Array(repeating: 0, count: 1 << 24))
    XCTAssertThrowsError(try oversized.compressed()) {
      XCTAssertEqual($0 as? ChromaprintError, .fingerprintTooLong)
    }
    let matcher = FingerprintMatcher()
    let overLimit = Fingerprint(rawValues: Array(repeating: 1, count: (1 << 19) - 2))
    XCTAssertThrowsError(try matcher.matches(between: overLimit, and: overLimit)) {
      XCTAssertEqual($0 as? ChromaprintError, .fingerprintTooLong)
    }
  }

  func testMatcherThresholdNoMatchAndReverseAlignment() throws {
    let words = (0..<100).map { UInt32($0) << 20 }
    let clean = Fingerprint(rawValues: words)
    let noisy = Fingerprint(rawValues: words[12..<64].map { $0 ^ 0xff })
    let hit = try XCTUnwrap(
      FingerprintMatcher(threshold: 9).matches(between: noisy, and: clean).first)
    XCTAssertEqual(hit.firstRange, 0..<52)
    XCTAssertEqual(hit.secondRange, 12..<64)
    XCTAssertEqual(hit.score, 8, accuracy: 0.0011)
    XCTAssertTrue(try FingerprintMatcher(threshold: 7).matches(between: noisy, and: clean).isEmpty)
    let disjoint = Fingerprint(rawValues: words.map { $0 ^ 0xfff0_0000 })
    XCTAssertTrue(try FingerprintMatcher().matches(between: clean, and: disjoint).isEmpty)
  }

  func testMatcherSeparatesTwoExcerptsAcrossAnUnrelatedMiddle() throws {
    let words = (0..<220).map { UInt32($0) << 20 }
    let damaged = words.enumerated().map {
      (70..<150).contains($0.offset) ? $0.element ^ 0xfffff : $0.element
    }
    let matches = try FingerprintMatcher().matches(
      between: .init(rawValues: words), and: .init(rawValues: damaged))
    XCTAssertEqual(matches.count, 2)
    guard matches.count == 2 else { return }
    XCTAssertEqual(matches[0].firstRange.lowerBound, 0)
    XCTAssertEqual(matches[1].firstRange.upperBound, 220)
    XCTAssertTrue((68...72).contains(matches[0].firstRange.upperBound))
    XCTAssertTrue((148...152).contains(matches[1].firstRange.lowerBound))
    XCTAssertTrue(matches.allSatisfy { $0.firstRange == $0.secondRange && $0.score < 1 })
  }
}
