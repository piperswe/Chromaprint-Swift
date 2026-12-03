import XCTest

@testable import Chromaprint
#if FFmpegResampler
  import ChromaprintFixedPointResampler
#endif

final class DSPTests: XCTestCase {
  func testIntegralImageAgainstDirectSumAfterWraparound() {
    var image = IntegralImage()
    let rows = (0..<67).map { x in (0..<12).map { y in Double((x * 71 + y * 19) % 31) } }
    for (i, row) in rows.enumerated() {
      image.append(row)
      for width in [1, 4, 9, 16] where i + 1 >= width {
        for y in [0, 1, 4, 11] {
          let expected = rows[(i + 1 - width)...i].reduce(0.0) { $0 + $1[y..<12].reduce(0, +) }
          XCTAssertEqual(image.area(i + 1 - width, y, i + 1, 12), expected)
        }
      }
    }
  }

  func testSixClassifierMasksAndQuantizerBoundaries() {
    let size = 7
    let start = 3
    let pitch = 2
    let pixels = (0..<14).map { x in (0..<12).map { y in Double((x + 1) * (y + 2) % 19) } }
    var image = IntegralImage()
    for row in pixels { image.append(row) }
    for kind in 0...5 {
      var positive = 0.0
      var negative = 0.0
      for x in 0..<size {
        for y in 0..<size {
          let on: Bool
          switch kind {
          case 0: on = true
          case 1: on = y >= 3
          case 2: on = x >= 3
          case 3: on = (x >= 3) != (y >= 3)
          case 4: on = (2..<4).contains(y)
          default: on = (2..<4).contains(x)
          }
          if on {
            positive += pixels[x + start][y + pitch]
          } else {
            negative += pixels[x + start][y + pitch]
          }
        }
      }
      let value = log((1 + positive) / (1 + negative))
      for (offset, expected) in [(1.0, UInt32(0)), (0.0, 1), (-1.0, 3), (-2.0, 2)] {
        let low = value + offset
        // Set the exact boundary explicitly to avoid addition roundoff.
        let middle = offset == -1 ? value : low + 1
        let high = offset == -2 ? value : low + 2
        let classifier = Classifier(kind, pitch, size, size, low, middle, high)
        XCTAssertEqual(
          classifier.code(in: image, at: start), expected, "mask \(kind), offset \(offset)")
      }
    }
  }

  func testFFTBandEnergyForAnImpulse() {
    // A unit impulse has equal energy at every frequency. Check band sums
    // independently using the number of selected bins in each pitch class.
    for n in [2048, 4096] {
      var pcm = [Int16](repeating: 0, count: n + 7)
      pcm[7 + n / 2] = Int16.max
      let bands = Spectrum(size: n).chroma(pcm[7...])
      let window = 0.54 - 0.46 * cos(2 * .pi * Double(n / 2) / Double(n - 1))
      var expected = [Double](repeating: 0, count: 12)
      let scale = Double(n) / 11025
      for bin in Int((28 * scale).rounded())..<Int((3520 * scale).rounded()) {
        let octave = log2(Double(bin) / scale / 27.5)
        expected[Int((octave - floor(octave)) * 12)] += window * window
      }
      for i in bands.indices { XCTAssertEqual(expected[i], bands[i], accuracy: 0.001) }
    }
  }

  func testBatchedChromaMatchesIndividualFrames() {
    for algorithm in [Algorithm.test2, .test3, .test5] {
      let size = algorithm.frameSize
      let hop = algorithm.itemDuration
      let start = 7
      let pcm = (0..<(start + size + 4 * hop - 1)).map { i in
        Int16(truncatingIfNeeded: i &* (i &+ 257))
      }
      let spectrum = Spectrum(size: size)
      var actual = [[Double]]()
      let consumed = spectrum.analyze(pcm[start...], hop: hop) { actual.append($0) }
      let expected = (0..<4).map { frame in
        let offset = start + frame * hop
        return spectrum.chroma(pcm[offset..<(offset + size)])
      }
      XCTAssertEqual(consumed, 4 * hop, "\(algorithm)")
      XCTAssertEqual(actual, expected, "\(algorithm)")
    }
  }

  #if FFmpegResampler
  func testResamplingMatchesUpstreamPCMAtEverySample() throws {
    let stereo = Fixture.pcm(try Data(contentsOf: Fixture.url("test_stereo_44100.raw")))
    let mono = stride(from: 0, to: stereo.count, by: 2).map {
      Int16((Int(stereo[$0]) + Int(stereo[$0 + 1])) / 2)
    }
    let expected = Fixture.pcm(try Data(contentsOf: Fixture.url("test_mono_11025.raw")))
    var converted = [Int16]()
    var pending = [Int16]()
    var converter = FixedPointResampler(inputRate: 44100, outputRate: Algorithm.sampleRate)
    XCTAssertTrue(converter.convert(&pending).isEmpty)
    for start in stride(from: 0, to: mono.count, by: 4093) {
      pending.append(contentsOf: mono[start..<min(start + 4093, mono.count)])
      converted += converter.convert(&pending)
    }
    XCTAssertEqual(converted.count, expected.count)
    XCTAssertNil(
      zip(converted, expected).enumerated().first { $0.element.0 != $0.element.1 }?.offset)
  }

  func testShortFilterOutputMatchesUpstreamFixedPointResampler() throws {
    // Upstream av_resample, 256 phases, cutoff 0.8, destination capacity 32768.
    let samples = Fixture.pcm(try Data(contentsOf: Fixture.url("test_stereo_44100.raw")))
    let vectors: [(Int, Int, UInt64)] = [
      (8000, 32768, 0x615c_f6af_2d42_cfb6), (12000, 30096, 0x6695_299c_cae9_bda4),
      (16000, 22569, 0x4be1_efc5_9802_7ee0),
    ]
    for (rate, count, expected) in vectors {
      var converter = FixedPointResampler(inputRate: rate, outputRate: Algorithm.sampleRate)
      var input = Array(samples.prefix(32768))
      let output = converter.convert(&input)
      let digest = output.reduce(UInt64(0xcbf2_9ce4_8422_2325)) {
        ($0 ^ UInt64(UInt16(bitPattern: $1))) &* 1_099_511_628_211
      }
      XCTAssertEqual(output.count, count)
      XCTAssertEqual(digest, expected, "Input rate \(rate)")
    }
  }
  #endif

  func testFirstOutputSampleBoundaryForEveryAlgorithm() throws {
    let hops = [1365, 1365, 4096, 1365, 1024]
    let delays = [28666, 28666, 77824, 28666, 20480]
    for (index, algorithm) in Algorithm.allCases.enumerated() {
      XCTAssertEqual(algorithm.itemDuration, hops[index])
      XCTAssertEqual(algorithm.delay, delays[index])
      XCTAssertEqual(algorithm.itemDurationInMilliseconds, hops[index] * 1000 / 11025)
      XCTAssertEqual(algorithm.delayInMilliseconds, delays[index] * 1000 / 11025)
      XCTAssertEqual(algorithm.itemDurationInSeconds, Double(hops[index]) / 11025)
      XCTAssertEqual(algorithm.delayInSeconds, Double(delays[index]) / 11025)
      let engine = try Fingerprinter(sampleRate: 11025, algorithm: algorithm)
      engine.feed(repeatElement(Int16(1000), count: delays[index] + hops[index] - 1))
      XCTAssertTrue(engine.finish().rawValues.isEmpty)
      engine.feed([1000])
      XCTAssertEqual(engine.finish().rawValues.count, 1)
      engine.feed(repeatElement(Int16(1000), count: hops[index]))
      XCTAssertEqual(engine.finish().rawValues.count, 2)
    }
  }
}
