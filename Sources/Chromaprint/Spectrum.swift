// Based on Chromaprint, copyright (C) 2010–2026 Lukas Lalinsky.
// SPDX-License-Identifier: MIT
import Foundation

#if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
  import Accelerate
#endif

/// Computes only the bins contributing to the twelve pitch classes.
final class Spectrum {
  private let bins: Range<Int>
  private let pitch: [Int]
  #if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
    private let window: [Float]
    private var real: [Float]
    private var imaginary: [Float]
    private let setup: FFTSetup
    private let exponent: vDSP_Length
  #else
    private typealias Lanes = SIMD8<Float>

    private struct ComplexGroup {
      let real: Lanes
      let imaginary: Lanes

      @inline(__always)
      func multiplied(by other: Self) -> Self {
        Self(
          real: real * other.real - imaginary * other.imaginary,
          imaginary: imaginary * other.real + real * other.imaginary)
      }

      @inline(__always)
      static func + (lhs: Self, rhs: Self) -> Self {
        Self(real: lhs.real + rhs.real, imaginary: lhs.imaginary + rhs.imaginary)
      }

      @inline(__always)
      static func - (lhs: Self, rhs: Self) -> Self {
        Self(real: lhs.real - rhs.real, imaginary: lhs.imaginary - rhs.imaginary)
      }
    }

    private let reversedOffsets: [Int]
    private let windowGroups: [ComplexGroup]
    private var groups: [ComplexGroup]
    private let twiddles: [ComplexGroup]
    private let unpackTwiddles: [ComplexGroup]
  #endif

  init(size: Int) {
    let rate = Double(Algorithm.sampleRate)
    bins = Int((28 * Double(size) / rate).rounded())..<Int((3520 * Double(size) / rate).rounded())
    pitch = bins.map { bin in
      let octave = log(Double(bin) * rate / Double(size) / 27.5) / log(2)
      return Int(12 * (octave - floor(octave)))
    }
    // Both real FFT paths produce twice the desired amplitude. Apply the
    // correction to the window so the transform needs no separate scale pass.
    let scale = 0.5 / Double(Int16.max)
    let weights = (0..<size).map {
      Float(scale * (0.54 - 0.46 * cos(Double($0) * 2 * .pi / Double(size - 1))))
    }
    #if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
      exponent = vDSP_Length(size.trailingZeroBitCount)
      setup = vDSP_create_fftsetup(exponent, FFTRadix(kFFTRadix2))!
      real = .init(repeating: 0, count: size / 2)
      imaginary = real
      window = weights
    #else
      let complexSize = size / 2
      groups = .init(repeating: ComplexGroup(real: .zero, imaginary: .zero), count: complexSize / 8)
      var table = [ComplexGroup]()
      var width = 16
      while width <= complexSize {
        for k in stride(from: 0, to: width / 2, by: 8) {
          var c = Lanes.zero
          var s = Lanes.zero
          for lane in 0..<8 {
            let angle = -2 * Double.pi * Double(k + lane) / Double(width)
            c[lane] = Float(cos(angle))
            s[lane] = Float(sin(angle))
          }
          table.append(ComplexGroup(real: c, imaginary: s))
        }
        width *= 2
      }
      twiddles = table
      unpackTwiddles = (bins.lowerBound / 8...(bins.upperBound - 1) / 8).map { group in
        var c = Lanes.zero
        var s = Lanes.zero
        for lane in 0..<8 {
          let angle = -2 * Double.pi * Double(group * 8 + lane) / Double(size)
          c[lane] = Float(cos(angle))
          s[lane] = Float(sin(angle))
        }
        return ComplexGroup(real: c, imaginary: s)
      }
      let baseIndices = (0..<(complexSize / 8)).map { index in
        var value = index
        var result = 0
        for _ in 0..<(complexSize / 8).trailingZeroBitCount {
          result = (result << 1) | (value & 1)
          value >>= 1
        }
        return 2 * result
      }
      reversedOffsets = baseIndices
      // Bit-reverse the three low bits within each group.
      let spacing = size / 8
      let order = [0, 4, 2, 6, 1, 5, 3, 7]
      windowGroups = baseIndices.map { base in
        var real = Lanes.zero
        var imaginary = Lanes.zero
        for lane in order.indices {
          let i = base + order[lane] * spacing
          real[lane] = weights[i]
          imaginary[lane] = weights[i + 1]
        }
        return ComplexGroup(real: real, imaginary: imaginary)
      }
    #endif
  }

  #if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
    deinit { vDSP_destroy_fftsetup(setup) }
  #else
    @inline(__always)
    private static func transformEight(_ input: Lanes, _ imag: Lanes) -> ComplexGroup {
      @inline(__always)
      func pairs(_ x: Lanes) -> Lanes {
        let left = Lanes(x[0], x[0], x[2], x[2], x[4], x[4], x[6], x[6])
        let right = Lanes(x[1], x[1], x[3], x[3], x[5], x[5], x[7], x[7])
        return left + right * Lanes(1, -1, 1, -1, 1, -1, 1, -1)
      }

      let re2 = pairs(input)
      let im2 = pairs(imag)
      @inline(__always)
      func lowQuads(_ x: Lanes) -> Lanes {
        Lanes(x[0], x[1], x[0], x[1], x[4], x[5], x[4], x[5])
      }
      @inline(__always)
      func highQuads(_ x: Lanes) -> Lanes {
        Lanes(x[2], x[3], x[2], x[3], x[6], x[7], x[6], x[7])
      }
      let turned = ComplexGroup(real: highQuads(re2), imaginary: highQuads(im2)).multiplied(
        by: ComplexGroup(
          real: Lanes(1, 0, -1, 0, 1, 0, -1, 0),
          imaginary: Lanes(0, -1, 0, 1, 0, -1, 0, 1)))
      let re4 = lowQuads(re2) + turned.real
      let im4 = lowQuads(im2) + turned.imaginary

      @inline(__always)
      func lowHalf(_ x: Lanes) -> Lanes {
        Lanes(x[0], x[1], x[2], x[3], x[0], x[1], x[2], x[3])
      }
      @inline(__always)
      func highHalf(_ x: Lanes) -> Lanes {
        Lanes(x[4], x[5], x[6], x[7], x[4], x[5], x[6], x[7])
      }
      let diagonal: Float = 0.7071067811865476
      let right = ComplexGroup(real: highHalf(re4), imaginary: highHalf(im4)).multiplied(
        by: ComplexGroup(
          real: Lanes(1, diagonal, 0, -diagonal, -1, -diagonal, 0, diagonal),
          imaginary: Lanes(0, -diagonal, -1, -diagonal, 0, diagonal, 1, diagonal)))
      return ComplexGroup(real: lowHalf(re4) + right.real, imaginary: lowHalf(im4) + right.imaginary)
    }
  #endif

  func chroma(_ samples: ArraySlice<Int16>) -> [Double] {
    let start = samples.startIndex
    #if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
      for i in real.indices {
        real[i] = Float(samples[start + 2 * i]) * window[2 * i]
        imaginary[i] = Float(samples[start + 2 * i + 1]) * window[2 * i + 1]
      }
      real.withUnsafeMutableBufferPointer { re in
        imaginary.withUnsafeMutableBufferPointer { im in
          var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
          vDSP_fft_zrip(setup, &split, 1, exponent, FFTDirection(FFT_FORWARD))
        }
      }
    #else
      // Move the scratch storage into the hot loop with unique ownership.
      var groups = [ComplexGroup]()
      swap(&groups, &self.groups)
      defer { swap(&groups, &self.groups) }
      groups.reserveCapacity(groups.count)
      // Treat consecutive real samples as the real and imaginary parts of a
      // half-size complex FFT, then recover only the bins used for chroma.
      let spacing = 2 * groups.count
      for group in groups.indices {
        let a = start + reversedOffsets[group]
        let b = a + 4 * spacing
        let c = a + 2 * spacing
        let d = a + 6 * spacing
        let e = a + spacing
        let f = a + 5 * spacing
        let g = a + 3 * spacing
        let h = a + 7 * spacing
        let weight = windowGroups[group]
        let even = SIMD8(
          samples[a], samples[b], samples[c], samples[d],
          samples[e], samples[f], samples[g], samples[h])
        let odd = SIMD8(
          samples[a + 1], samples[b + 1], samples[c + 1], samples[d + 1],
          samples[e + 1], samples[f + 1], samples[g + 1], samples[h + 1])
        groups[group] = Self.transformEight(Lanes(even) * weight.real, Lanes(odd) * weight.imaginary)
      }
      // Fuse consecutive radix-2 stages so their intermediate groups stay in registers.
      var span = 1
      var tableIndex = 0
      while 4 * span <= groups.count {
        for base in stride(from: 0, to: groups.count, by: 4 * span) {
          for k in 0..<span {
            let a = base + k
            let b = a + span
            let c = b + span
            let d = c + span
            let twiddle = tableIndex + k
            let first = twiddles[twiddle]
            let ab = groups[b].multiplied(by: first)
            let cd = groups[d].multiplied(by: first)
            let even = groups[a] + ab
            let odd = groups[a] - ab
            let evenRight = (groups[c] + cd).multiplied(by: twiddles[twiddle + span])
            let oddRight = (groups[c] - cd).multiplied(by: twiddles[twiddle + 2 * span])
            groups[a] = even + evenRight
            groups[c] = even - evenRight
            groups[b] = odd + oddRight
            groups[d] = odd - oddRight
          }
        }
        tableIndex += 3 * span
        span *= 4
      }
      if span < groups.count {
        for k in 0..<span {
          let left = groups[k]
          let right = groups[k + span].multiplied(by: twiddles[tableIndex + k])
          groups[k] = left + right
          groups[k + span] = left - right
        }
      }
    #endif
    var bands = Array(repeating: 0.0, count: 12)
    #if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
      for i in bins {
        bands[pitch[i - bins.lowerBound]] += Double(real[i] * real[i] + imaginary[i] * imaginary[i])
      }
    #else
      let firstGroup = bins.lowerBound / 8
      let lastGroup = (bins.upperBound - 1) / 8
      let groupMask = groups.count - 1
      for k in unpackTwiddles.indices {
        let groupIndex = firstGroup + k
        let group = groups[groupIndex]
        let mirrorTail = groups[groups.count - 1 - groupIndex]
        let mirrorHead = groups[(groups.count - groupIndex) & groupMask]
        @inline(__always)
        func reflect(_ head: Lanes, _ tail: Lanes) -> Lanes {
          Lanes(head[0], tail[7], tail[6], tail[5], tail[4], tail[3], tail[2], tail[1])
        }
        let mirrorReal = reflect(mirrorHead.real, mirrorTail.real)
        let mirrorImaginary = reflect(mirrorHead.imaginary, mirrorTail.imaginary)
        // Separate the even and odd transforms using conjugate bin pairs.
        // The window already includes the factor of one half.
        let odd = ComplexGroup(
          real: group.imaginary + mirrorImaginary,
          imaginary: mirrorReal - group.real).multiplied(by: unpackTwiddles[k])
        let real = (group.real + mirrorReal) + odd.real
        let imaginary = (group.imaginary - mirrorImaginary) + odd.imaginary
        let energy = real * real + imaginary * imaginary
        let bin = groupIndex * 8
        let offset = bin - bins.lowerBound
        if groupIndex > firstGroup && groupIndex < lastGroup {
          // Full groups can accumulate directly from constant SIMD lanes.
          bands[pitch[offset]] += Double(energy[0])
          bands[pitch[offset + 1]] += Double(energy[1])
          bands[pitch[offset + 2]] += Double(energy[2])
          bands[pitch[offset + 3]] += Double(energy[3])
          bands[pitch[offset + 4]] += Double(energy[4])
          bands[pitch[offset + 5]] += Double(energy[5])
          bands[pitch[offset + 6]] += Double(energy[6])
          bands[pitch[offset + 7]] += Double(energy[7])
        } else {
          for i in max(0, -offset)..<min(8, bins.upperBound - bin) {
            bands[pitch[offset + i]] += Double(energy[i])
          }
        }
      }
    #endif
    return bands
  }
}
