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
  private let step, remainder, outputRate: Int
  private var index: Int
  private var fraction = 0

  package init(inputRate: Int, outputRate: Int) {
    let phases = 256
    // An integer input/output ratio always lands on phase zero.
    let phaseCount = inputRate % outputRate == 0 ? 1 : phases
    let factor = min(Double(outputRate) * 0.8 / Double(inputRate), 1)
    let length = Int(ceil(16 / factor))
    let center = (length - 1) / 2
    var bank = [Int16](repeating: 0, count: length * phaseCount)
    var weights = [Double](repeating: 0, count: length)
    for phase in 0..<phaseCount {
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

  @inline(__always)
  private func dotProduct(_ audio: [Int16], at start: Int, filter: Int, taps: Int) -> Int16 {
    var value: Int32 = 0
    // The caller has established that both windows cover all taps.
    for k in 0..<taps {
      value &+= Int32(audio[start &+ k]) * Int32(bank[filter &+ k])
    }
    return Int16(clamping: (value &+ 16384) >> 15)
  }

  @inline(__always)
  private func convertIntegerRatio(
    _ audio: [Int16], start: Int, stride: Int, taps: Int, output: inout [Int16]
  ) {
    for i in output.indices {
      output[i] = dotProduct(audio, at: start &+ i &* stride, filter: 0, taps: taps)
    }
  }

  /// Advances until the input window or upstream's output block is exhausted.
  package mutating func convert(_ input: inout [Int16]) -> [Int16] {
    guard !input.isEmpty else { return [] }
    // Each output advances by step * outputRate + remainder in this coordinate
    // system. Negative indices use reflected input, even on a short block.
    let inputLimit = Int64(max(0, input.count - taps + 1)) * 256 * Int64(outputRate)
    let firstPosition = Int64(index) * Int64(outputRate) + Int64(fraction)
    let advance = Int64(step) * Int64(outputRate) + Int64(remainder)
    let count = inputLimit > firstPosition
      ? Int(min(32768, (inputLimit - firstPosition - 1) / advance + 1)) : 0
    var output = [Int16](repeating: 0, count: count)
    let audio = input
    if index >= 0 && step & 255 == 0 && remainder == 0 {
      let start = index >> 8
      let stride = step >> 8
      if taps == 80 {
        // Specialize the 44.1 kHz filter loop so its fixed tap count can be unrolled.
        convertIntegerRatio(audio, start: start, stride: stride, taps: 80, output: &output)
      } else {
        convertIntegerRatio(audio, start: start, stride: stride, taps: taps, output: &output)
      }
      input.removeFirst(min(input.count, start + count * stride))
      index = 0
      return output
    }
    var index = self.index
    var fraction = self.fraction
    for i in output.indices {
      let start = index >> 8
      let filter = (index & 255) * taps
      if start < 0 {
        var value: Int32 = 0
        for k in 0..<taps {
          value &+= Int32(audio[abs(start + k) % audio.count]) * Int32(bank[filter + k])
        }
        output[i] = Int16(clamping: (value &+ 16384) >> 15)
      } else {
        output[i] = dotProduct(audio, at: start, filter: filter, taps: taps)
      }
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
    self.index = index
    self.fraction = fraction
    return output
  }
}
#endif
