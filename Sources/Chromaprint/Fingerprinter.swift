// Based on Chromaprint, copyright (C) 2010–2026 Lukas Lalinsky.
// SPDX-License-Identifier: MIT
import Foundation

/// One streaming fingerprint session. Confine each instance to one task or thread.
public final class Fingerprinter {
  public let algorithm: Algorithm
  public private(set) var sampleRate: Int
  public private(set) var channels: Int
  /// A conversion failure stops this session until it is restarted.
  public private(set) var resamplingError: Error?
  /// Leading-silence amplitude threshold used by algorithm 4.
  public var silenceThreshold: Int = 50
  private let spectrum: Spectrum
  private let classifiers: [Classifier]
  private var resampler: (any PCMResampler)?
  private var mono = [Int16]()
  private var channelSum = 0, channelIndex = 0
  private var samples = [Int16]()
  private var history = [[Double]]()
  private var image = IntegralImage()
  private var words = [UInt32]()
  private var skippingSilence: Bool
  private var levels = [Int](repeating: 0, count: 55)
  private var levelIndex = 0, levelSum = 0, levelCount = 0
  private static let blockSize = 32768

  public init(sampleRate: Int, channels: Int = 1, algorithm: Algorithm = .default) throws {
    try Self.validate(sampleRate: sampleRate, channels: channels)
    self.sampleRate = sampleRate
    self.channels = channels
    self.algorithm = algorithm
    classifiers = algorithm == .test1 ? Classifier.test1 : Classifier.test2
    spectrum = Spectrum(size: algorithm.frameSize)
    skippingSilence = algorithm == .test4
    resampler = try makePCMResampler(inputRate: sampleRate)
    mono.reserveCapacity(Self.blockSize)
  }

  private static func validate(sampleRate: Int, channels: Int) throws {
    guard sampleRate > 1000, sampleRate <= Int(Int32.max) / 256,
      channels > 0, channels <= Int(Int32.max)
    else { throw ChromaprintError.invalidAudioFormat }
  }

  /// Starts a new analysis with a different PCM input format.
  public func restart(sampleRate: Int, channels: Int) throws {
    try Self.validate(sampleRate: sampleRate, channels: channels)
    let nextResampler = try makePCMResampler(inputRate: sampleRate)
    self.sampleRate = sampleRate
    self.channels = channels
    resampler = nextResampler
    resetAnalysis()
  }

  /// Starts a new analysis at the same input format. As in 1.6.2, a session's
  /// algorithm-4 leading-silence gate is shared across restarts. Construct a
  /// new instance to trim the start of each independent recording.
  public func restart() {
    resampler?.reset()
    resetAnalysis()
  }

  private func resetAnalysis() {
    resamplingError = nil
    channelIndex = 0
    channelSum = 0
    mono.removeAll(keepingCapacity: true)
    samples.removeAll(keepingCapacity: true)
    history.removeAll(keepingCapacity: true)
    words.removeAll(keepingCapacity: true)
    image = IntegralImage()
  }

  /// Interleaved signed 16-bit PCM. Blocks may end partway through a channel frame.
  public func feed(_ samples: ArraySlice<Int16>) {
    guard resamplingError == nil, !samples.isEmpty else { return }
    guard channels <= 2 else {
      consume(samples)
      return
    }

    var start = samples.startIndex
    if channelIndex != 0 {
      consume(samples.prefix(1))
      guard resamplingError == nil else { return }
      start += 1
    }
    let end = samples.endIndex - (samples.endIndex - start) % channels
    while start < end {
      let stop = min(end, start + (Self.blockSize - mono.count) * channels)
      if channels == 1 {
        mono.append(contentsOf: samples[start..<stop])
      } else {
        appendStereo(samples[start..<stop])
      }
      start = stop
      if mono.count == Self.blockSize {
        flushBlock()
        guard resamplingError == nil else { return }
      }
    }
    if start < samples.endIndex { consume(samples[start...]) }
  }

  private func appendStereo(_ samples: ArraySlice<Int16>) {
    let count = samples.count / 2
    var mixed = [Int16](repeating: 0, count: count)
    for frame in 0..<count {
      let i = samples.startIndex + 2 * frame
      let sum = Int32(samples[i]) + Int32(samples[i + 1])
      mixed[frame] = Int16(truncatingIfNeeded: sum / 2)
    }
    mono.append(contentsOf: mixed)
  }

  /// Feeds a whole interleaved PCM array through its shared-storage slice.
  public func feed(_ samples: [Int16]) {
    feed(samples[...])
  }

  /// Copies bounded chunks from other random-access PCM storage.
  @inlinable public func feed<C: RandomAccessCollection>(_ input: C) where C.Element == Int16 {
    var start = input.startIndex
    while start != input.endIndex && resamplingError == nil {
      let end = input.index(start, offsetBy: 32768, limitedBy: input.endIndex) ?? input.endIndex
      feed(Array(input[start..<end]))
      start = end
    }
  }

  /// Accepts arbitrary sequences, including single-pass sources.
  public func feed<S: Sequence>(_ input: S) where S.Element == Int16 {
    consume(input)
  }

  private func consume<S: Sequence>(_ input: S) where S.Element == Int16 {
    guard resamplingError == nil else { return }
    for sample in input {
      channelSum += Int(sample)
      channelIndex += 1
      if channelIndex == channels {
        mono.append(Int16(channelSum / channels))
        channelIndex = 0
        channelSum = 0
        if mono.count == Self.blockSize {
          flushBlock()
          if resamplingError != nil { return }
        }
      }
    }
  }

  /// Items produced by full input blocks so far.
  public var fingerprint: Fingerprint { Fingerprint(rawValues: words, algorithm: algorithm) }

  /// Flushes pending input and takes a snapshot. Further feeding is supported.
  @discardableResult public func finish() -> Fingerprint {
    if resamplingError == nil && !mono.isEmpty { flushBlock() }
    return fingerprint
  }

  /// Discards emitted items while retaining all overlap and filter history.
  public func clearFingerprint() { words.removeAll(keepingCapacity: true) }

  private func flushBlock() {
    let block: [Int16]
    do {
      if let converted = try resampler?.convert(&mono) {
        block = converted
      } else {
        block = mono
        mono.removeAll(keepingCapacity: true)
      }
    } catch {
      resamplingError = error
      mono.removeAll(keepingCapacity: true)
      return
    }
    var first = 0
    while skippingSilence && first < block.count {
      // Upstream stores absolute levels in a signed 16-bit moving average.
      let level = Int(Int16(truncatingIfNeeded: abs(Int(block[first]))))
      levelSum += level - levels[levelIndex]
      levels[levelIndex] = level
      levelIndex = (levelIndex + 1) % levels.count
      levelCount = min(levelCount + 1, levels.count)
      if levelSum / levelCount > silenceThreshold { skippingSilence = false } else { first += 1 }
    }
    samples.append(contentsOf: block[first...])
    let size = algorithm.frameSize
    var offset = 0
    while offset + size <= samples.count {
      process(spectrum.chroma(samples[offset..<offset + size]))
      offset += algorithm.itemDuration
    }
    samples.removeFirst(offset)
  }

  private func process(_ bands: [Double]) {
    history.append(bands)
    guard history.count == 5 else { return }
    var filtered = [Double](repeating: 0, count: 12)
    let weights = [0.25, 0.75, 1.0, 0.75, 0.25]
    for j in history.indices {
      for i in filtered.indices { filtered[i] += history[j][i] * weights[j] }
    }
    history.removeFirst()
    let norm = sqrt(filtered.reduce(0) { $0 + $1 * $1 })
    for i in filtered.indices { filtered[i] = norm < 0.01 ? 0 : filtered[i] / norm }
    image.append(filtered)
    if image.count >= 16 {
      let word = classifiers.reduce(UInt32(0)) {
        ($0 << 2) | $1.code(in: image, at: image.count - 16)
      }
      words.append(word)
    }
  }
}
