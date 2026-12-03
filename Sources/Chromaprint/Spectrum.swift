// Based on Chromaprint, copyright (C) 2010–2026 Lukas Lalinsky.
// SPDX-License-Identifier: MIT
import Foundation

#if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
  import Accelerate
#endif

/// Computes only the bins contributing to the twelve pitch classes.
final class Spectrum {
  private let size: Int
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

    private enum Input {
      case pcm(ArraySlice<Int16>)
      case packed([SIMD4<Float>], start: Int, quartetStride: Int)
    }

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

    private let reversedGroups: [Int]
    private let windowGroups: [SIMD4<Float>]
    private var groups: [ComplexGroup]
    private let twiddles: [ComplexGroup]
    private let unpackTwiddles: [ComplexGroup]
  #endif

  init(size: Int) {
    self.size = size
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
        return result
      }
      reversedGroups = baseIndices
      // Bit-reverse the three low bits within each group.
      let spacing = size / 8
      let order = [0, 4, 2, 6, 1, 5, 3, 7]
      windowGroups = (0..<(complexSize / 16)).flatMap { group in
        order.map { row in
          let i = 4 * group + row * spacing
          return SIMD4(weights[i], weights[i + 1], weights[i + 2], weights[i + 3])
        }
      }
    #endif
  }

  #if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
    deinit { vDSP_destroy_fftsetup(setup) }
  #else
    @inline(__always)
    private static func rotate(_ z: SIMD4<Float>) -> SIMD4<Float> {
      SIMD4(z.y, -z.x, z.w, -z.z)
    }

    @inline(__always)
    private static func transformFour(
      _ a: SIMD4<Float>, _ b: SIMD4<Float>, _ c: SIMD4<Float>, _ d: SIMD4<Float>
    ) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
      let leftEven = a + b
      let leftOdd = a - b
      let rightEven = c + d
      let rightOdd = rotate(c - d)
      return (leftEven + rightEven, leftOdd + rightOdd, leftEven - rightEven, leftOdd - rightOdd)
    }

    @inline(__always)
    private static func transformEightPairs(
      _ a: SIMD4<Float>, _ b: SIMD4<Float>, _ c: SIMD4<Float>, _ d: SIMD4<Float>,
      _ e: SIMD4<Float>, _ f: SIMD4<Float>, _ g: SIMD4<Float>, _ h: SIMD4<Float>
    ) -> (ComplexGroup, ComplexGroup) {
      let (u0, u1, u2, u3) = transformFour(a, b, c, d)
      let (v0, v1, v2, v3) = transformFour(e, f, g, h)
      let diagonal: Float = 0.7071067811865476
      let d1 = v1 * diagonal
      let d3 = v3 * diagonal
      let t1 = d1 + rotate(d1)
      let t2 = rotate(v2)
      let t3 = rotate(d3) - d3
      let o0 = u0 + v0, o4 = u0 - v0
      let o1 = u1 + t1, o5 = u1 - t1
      let o2 = u2 + t2, o6 = u2 - t2
      let o3 = u3 + t3, o7 = u3 - t3
      return (
        ComplexGroup(
          real: Lanes(o0.x, o1.x, o2.x, o3.x, o4.x, o5.x, o6.x, o7.x),
          imaginary: Lanes(o0.y, o1.y, o2.y, o3.y, o4.y, o5.y, o6.y, o7.y)),
        ComplexGroup(
          real: Lanes(o0.z, o1.z, o2.z, o3.z, o4.z, o5.z, o6.z, o7.z),
          imaginary: Lanes(o0.w, o1.w, o2.w, o3.w, o4.w, o5.w, o6.w, o7.w))
      )
    }
  #endif

  /// Analyzes complete frames and returns the number of samples to advance.
  func analyze(_ samples: ArraySlice<Int16>, hop: Int, consume: ([Double]) -> Void) -> Int {
    guard samples.count >= size else { return 0 }
    let frameCount = (samples.count - size) / hop + 1
    #if !canImport(Accelerate) || !CHROMAPRINT_ACCELERATE
      if frameCount > 1 && hop < size {
        let needed = (frameCount - 1) * hop + size
        // Overlapping frames share converted samples. If all frame starts
        // have the same alignment, only store non-overlapping quartets.
        let packingStride = hop.isMultiple(of: 4) ? 4 : 1
        let packed = Self.pack(samples.prefix(needed), stride: packingStride)
        let frameStride = hop / packingStride
        let quartetStride = 4 / packingStride
        for frame in 0..<frameCount {
          consume(chroma(.packed(packed, start: frame * frameStride, quartetStride: quartetStride)))
        }
        return frameCount * hop
      }
    #endif
    for frame in 0..<frameCount {
      let start = samples.startIndex + frame * hop
      consume(chroma(samples[start..<(start + size)]))
    }
    return frameCount * hop
  }

  #if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
    func chroma(_ samples: ArraySlice<Int16>) -> [Double] {
      let start = samples.startIndex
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
      var bands = Array(repeating: 0.0, count: 12)
      for i in bins {
        bands[pitch[i - bins.lowerBound]] += Double(real[i] * real[i] + imaginary[i] * imaginary[i])
      }
      return bands
    }
  #else
    @inline(__always)
    private static func readFour(_ samples: ArraySlice<Int16>, at i: Int) -> SIMD4<Float> {
      SIMD4(
        Float(samples[i]), Float(samples[i &+ 1]), Float(samples[i &+ 2]), Float(samples[i &+ 3]))
    }

    private static func pack(_ samples: ArraySlice<Int16>, stride: Int) -> [SIMD4<Float>] {
      let start = samples.startIndex
      if stride == 4 {
        return (0..<(samples.count / 4)).map { i in
          readFour(samples, at: start &+ 4 &* i)
        }
      }
      // An unaligned hop can start at any of the four lanes.
      var a = Float(samples[start])
      var b = Float(samples[start + 1])
      var c = Float(samples[start + 2])
      return samples.dropFirst(3).map { sample in
        let d = Float(sample)
        defer { (a, b, c) = (b, c, d) }
        return SIMD4(a, b, c, d)
      }
    }

    func chroma(_ samples: ArraySlice<Int16>) -> [Double] {
      chroma(.pcm(samples))
    }

    @inline(__always)
    private func loadGroups(
      _ groups: inout [ComplexGroup], quartetStride: Int, read: (Int) -> SIMD4<Float>
    ) {
      // Each four-lane load supplies two adjacent complex inputs. Compute both
      // eight-point transforms together before writing the bit-reversed groups.
      let spacing = quartetStride * (groups.count / 2)
      for inputGroup in 0..<(groups.count / 2) {
        let base = inputGroup &* quartetStride
        let w = 8 * inputGroup
        let (first, second) = Self.transformEightPairs(
          read(base) * windowGroups[w],
          read(base &+ 4 * spacing) * windowGroups[w + 1],
          read(base &+ 2 * spacing) * windowGroups[w + 2],
          read(base &+ 6 * spacing) * windowGroups[w + 3],
          read(base &+ spacing) * windowGroups[w + 4],
          read(base &+ 5 * spacing) * windowGroups[w + 5],
          read(base &+ 3 * spacing) * windowGroups[w + 6],
          read(base &+ 7 * spacing) * windowGroups[w + 7])
        groups[reversedGroups[2 * inputGroup]] = first
        groups[reversedGroups[2 * inputGroup + 1]] = second
      }
    }

    private func chroma(_ input: Input) -> [Double] {
      // Move the scratch storage into the hot loop with unique ownership.
      var groups = [ComplexGroup]()
      swap(&groups, &self.groups)
      defer { swap(&groups, &self.groups) }
      groups.reserveCapacity(groups.count)
      switch input {
      case .pcm(let samples):
        loadGroups(&groups, quartetStride: 4) { Self.readFour(samples, at: samples.startIndex &+ $0) }
      case .packed(let samples, let start, let quartetStride):
        loadGroups(&groups, quartetStride: quartetStride) { samples[start &+ $0] }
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
      var bands = Array(repeating: 0.0, count: 12)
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
      return bands
    }
  #endif
}
