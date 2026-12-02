// SPDX-License-Identifier: MIT
#if CoreAudioResampler && canImport(AVFAudio)
  import XCTest

  @testable import Chromaprint

  final class CoreAudioResamplerTests: XCTestCase {
    func testConversionRateAndStateAcrossBlocks() throws {
      for inputRate in [8_000, 44_100] {
        let converter = try CoreAudioPCMResampler(inputRate: inputRate)
        let samples = (0..<inputRate).map { index in
          Int16(12_000 * sin(2 * .pi * 440 * Double(index) / Double(inputRate)))
        }
        var whole = samples
        let expected = try converter.convert(&whole)
        XCTAssertTrue(whole.isEmpty)
        XCTAssertEqual(Double(expected.count), Double(Algorithm.sampleRate), accuracy: 128)
        XCTAssertTrue(expected.contains { $0 > 10_000 })

        converter.reset()
        var streamed: [Int16] = []
        for start in stride(from: 0, to: samples.count, by: 4093) {
          var block = Array(samples[start..<min(start + 4093, samples.count)])
          streamed += try converter.convert(&block)
          XCTAssertTrue(block.isEmpty)
        }
        XCTAssertEqual(streamed, expected, "Input rate \(inputRate)")
      }
    }

    func testFinishCanResumeAndRestartResetsConverter() throws {
      let stereo = try Fixture.wav("arpeggio.wav")
      let rate = 22_050
      let expected = try Fingerprint(samples: stereo, sampleRate: rate, channels: 2)
      let stream = try Fingerprinter(sampleRate: rate, channels: 2)
      let split = 180_003
      stream.feed(stereo.prefix(split))
      let first = stream.finish()
      XCTAssertFalse(first.rawValues.isEmpty)
      XCTAssertEqual(stream.finish(), first)
      stream.feed(stereo.dropFirst(split))
      XCTAssertEqual(stream.finish(), expected)
      XCTAssertNil(stream.resamplingError)
      stream.restart()
      stream.feed(stereo)
      XCTAssertEqual(stream.finish(), expected)
      XCTAssertNil(stream.resamplingError)
    }
  }
#endif
