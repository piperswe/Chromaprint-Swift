// Swift translation of FFmpeg's resample2.c, copyright (c) 2004 Michael Niedermayer.
// Distributed under LGPL-2.1-or-later. See LICENSE.md and COPYING.LESSER.
// SPDX-License-Identifier: LGPL-2.1-or-later
// SwiftPM can schedule this target even when its dependency condition is disabled.
#if FFmpegResampler
import Foundation

/// The fixed-point polyphase converter used by Chromaprint's PCM API.
package struct FixedPointResampler {
  private let taps: Int
  private let bank: [Int16]
  private let packedBank: [SIMD8<Int16>]
  private let step, remainder, outputRate: Int
  private var index: Int
  private var fraction = 0

  package init(inputRate: Int, outputRate: Int) {
    let phases = 256
    let factor = min(Double(outputRate) * 0.8 / Double(inputRate), 1)
    let length = Int(ceil(16 / factor))
    let center = (length - 1) / 2
    var bank = [Int16](repeating: 0, count: length * phases)
    var weights = [Double](repeating: 0, count: length)
    for phase in 0..<phases {
      var sum = 0.0
      for tap in 0..<length {
        let x = Double.pi * (Double(tap - center) - Double(phase) / Double(phases)) * factor
        let w = 2 * x / (factor * Double(length) * Double.pi)
        let window = Self.bessel(9 * sqrt(max(1 - w * w, 0)))
        weights[tap] = (x == 0 ? 1 : sin(x) / x) * window
        sum += weights[tap]
      }
      for tap in 0..<length {
        let value = Float(weights[tap] * 32768 / sum).rounded(.toNearestOrEven)
        bank[phase * length + tap] = Int16(clamping: Int(value))
      }
    }
    // Longer contiguous dot products vectorize more efficiently in the scalar loop.
    packedBank = (0..<(length <= 32 ? phases * (length / 8) : 0)).map { i in
      let phase = i / (length / 8)
      let group = i % (length / 8)
      return Self.loadEight(bank, at: phase * length + group * 8)
    }
    self.taps = length
    self.bank = bank
    self.outputRate = outputRate
    index = -phases * center
    step = inputRate * phases / outputRate
    remainder = inputRate * phases % outputRate
  }

  package mutating func reset() {
    index = -256 * ((taps - 1) / 2)
    fraction = 0
  }

  @inline(__always)
  private static func loadEight(_ samples: [Int16], at i: Int) -> SIMD8<Int16> {
    SIMD8(
      samples[i], samples[i + 1], samples[i + 2], samples[i + 3],
      samples[i + 4], samples[i + 5], samples[i + 6], samples[i + 7])
  }

  private static func bessel(_ x: Double) -> Double {
    let squared = x * x / 4
    var sum = 1.0
    var term = 1.0
    var i = 1
    while true {
      term *= squared / Double(i * i)
      let next = sum + term
      if next == sum { return sum }
      sum = next
      i += 1
    }
  }

  /// Advances until the input window or upstream's output block is exhausted.
  package mutating func convert(_ input: inout [Int16]) -> [Int16] {
    guard !input.isEmpty else { return [] }
    var output = [Int16]()
    while output.count < 32768 {
      let start = index >> 8
      let filter = (index & 255) * taps
      var value: Int32 = 0
      if start < 0 {
        for k in 0..<taps {
          value &+= Int32(input[abs(start + k) % input.count]) * Int32(bank[filter + k])
        }
      } else {
        guard start + taps <= input.count else { break }
        if packedBank.isEmpty {
          for k in 0..<taps {
            value &+= Int32(input[start + k]) * Int32(bank[filter + k])
          }
        } else {
          let groups = taps / 8
          let phaseStart = (index & 255) * groups
          var sums = SIMD8<Int32>.zero
          for group in 0..<groups {
            let audio = SIMD8<Int32>(
              truncatingIfNeeded: Self.loadEight(input, at: start + 8 * group))
            let weights = SIMD8<Int32>(truncatingIfNeeded: packedBank[phaseStart + group])
            sums = sums &+ (audio &* weights)
          }
          // Integer addition modulo 2^32 permits reducing in any lane order.
          value = sums.wrappedSum()
          for k in (groups * 8)..<taps {
            let sample = Int32(input[start + k])
            value &+= sample * Int32(bank[filter + k])
          }
        }
      }
      output.append(Int16(clamping: (value &+ 16384) >> 15))
      fraction += remainder
      index += step
      if fraction >= outputRate {
        fraction -= outputRate
        index += 1
      }
    }
    if index >= 0 {
      input.removeFirst(min(input.count, index >> 8))
      index &= 255
    }
    return output
  }
}
#endif
