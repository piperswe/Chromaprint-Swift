// Based on Chromaprint, copyright (C) 2010–2026 Lukas Lalinsky.
// SPDX-License-Identifier: MIT
import Foundation

#if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
  import Accelerate
#endif

/// Computes only the bins contributing to the twelve pitch classes.
final class Spectrum {
  private let window: [Float]
  private let bins: Range<Int>
  private let pitch: [Int]
  #if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
    private var real: [Float]
    private var imaginary: [Float]
    private let setup: FFTSetup
    private let exponent: vDSP_Length
  #else
    private let reversed: [Int]
    private var realGroups, imaginaryGroups: [SIMD4<Float>]
    private let twiddles: [(SIMD4<Float>, SIMD4<Float>)]

  #endif

  init(size: Int) {
    let rate = Double(Algorithm.sampleRate)
    bins = Int((28 * Double(size) / rate).rounded())..<Int((3520 * Double(size) / rate).rounded())
    pitch = bins.map { bin in
      let octave = log(Double(bin) * rate / Double(size) / 27.5) / log(2)
      return Int(12 * (octave - floor(octave)))
    }
    #if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
      exponent = vDSP_Length(size.trailingZeroBitCount)
      setup = vDSP_create_fftsetup(exponent, FFTRadix(kFFTRadix2))!
      let scale = 0.5 / Double(Int16.max)
      real = .init(repeating: 0, count: size / 2)
      imaginary = real
    #else
      let scale = 1.0 / Double(Int16.max)
      realGroups = .init(repeating: .zero, count: size / 4)
      imaginaryGroups = realGroups
      var table = [(SIMD4<Float>, SIMD4<Float>)]()
      var width = 8
      while width <= size {
        for k in stride(from: 0, to: width / 2, by: 4) {
          var c = SIMD4<Float>.zero
          var s = SIMD4<Float>.zero
          for lane in 0..<4 {
            let angle = -2 * Double.pi * Double((k + lane) * (size / width)) / Double(size)
            c[lane] = Float(cos(angle))
            s[lane] = Float(sin(angle))
          }
          table.append((c, s))
        }
        width *= 2
      }
      twiddles = table
      reversed = (0..<size).map { index in
        var value = index
        var result = 0
        for _ in 0..<size.trailingZeroBitCount {
          result = (result << 1) | (value & 1)
          value >>= 1
        }
        return result
      }
    #endif
    window = (0..<size).map {
      Float(scale * (0.54 - 0.46 * cos(Double($0) * 2 * .pi / Double(size - 1))))
    }
  }

  #if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
    deinit { vDSP_destroy_fftsetup(setup) }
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
      let size = window.count
      // Fuse bit reversal with the first two radix-2 stages. Each vector
      // then holds four consecutive complex values in split-complex form.
      for group in realGroups.indices {
        func input(_ lane: Int) -> Float {
          let i = reversed[4 * group + lane]
          return Float(samples[start + i]) * window[i]
        }
        let a = input(0)
        let b = input(1)
        let c = input(2)
        let d = input(3)
        let u = a + b
        let v = a - b
        let w = c + d
        let z = c - d
        let quarterTurnReal = Float(cos(-Double.pi / 2)) * z
        realGroups[group] = SIMD4(u + w, v + quarterTurnReal, u - w, v - quarterTurnReal)
        imaginaryGroups[group] = SIMD4(0, -z, 0, z)
      }
      var width = 8
      var tableIndex = 0
      while width <= size {
        let half = width / 8
        for base in stride(from: 0, to: realGroups.count, by: half * 2) {
          for k in 0..<half {
            let l = base + k
            let r = l + half
            let (c, s) = twiddles[tableIndex + k]
            let tr = c * realGroups[r] - s * imaginaryGroups[r]
            let ti = c * imaginaryGroups[r] + s * realGroups[r]
            realGroups[r] = realGroups[l] - tr
            imaginaryGroups[r] = imaginaryGroups[l] - ti
            realGroups[l] += tr
            imaginaryGroups[l] += ti
          }
        }
        tableIndex += half
        width *= 2
      }
    #endif
    var bands = Array(repeating: 0.0, count: 12)
    for i in bins {
      #if canImport(Accelerate) && CHROMAPRINT_ACCELERATE
        bands[pitch[i - bins.lowerBound]] += Double(real[i] * real[i] + imaginary[i] * imaginary[i])
      #else
        let r = realGroups[i / 4][i % 4]
        let im = imaginaryGroups[i / 4][i % 4]
        bands[pitch[i - bins.lowerBound]] += Double(r * r + im * im)
      #endif
    }
    return bands
  }
}
