// Based on Chromaprint, copyright (C) 2010–2026 Lukas Lalinsky.
// SPDX-License-Identifier: MIT
import Foundation

public struct FingerprintMatch: Equatable, Sendable {
  /// Offsets and length in fingerprint items. Each range has the same count.
  public let firstRange: Range<Int>
  public let secondRange: Range<Int>
  /// Mean number of differing bits per item (lower means closer).
  public let score: Double
}

/// Aligns two fingerprints and locates matching sections along the best offset.
public struct FingerprintMatcher: Sendable {
  public var threshold: Double
  public init(threshold: Double = 10) { self.threshold = threshold }

  public func matches(between first: Fingerprint, and second: Fingerprint) throws
    -> [FingerprintMatch]
  {
    guard first.algorithmID == second.algorithmID else {
      throw ChromaprintError.incompatibleAlgorithms
    }
    let a = first.rawValues
    let b = second.rawValues
    guard max(a.count, b.count) < (1 << 19) - 2 else { throw ChromaprintError.fingerprintTooLong }
    guard !a.isEmpty, !b.isEmpty else { return [] }
    var positions = [[Int]](repeating: [], count: 4096)
    for (i, word) in b.enumerated() { positions[Int(word >> 20)].append(i) }
    var votes = [Int](repeating: 0, count: a.count + b.count)
    for (i, word) in a.enumerated() {
      for j in positions[Int(word >> 20)] { votes[i + b.count - j] += 1 }
    }
    // Upstream breaks ties in favour of the larger offset.
    var peak = 0
    for i in votes.indices where votes[i] >= votes[peak] { peak = i }
    guard votes[peak] > 1 else { return [] }
    let left = max(0, peak - b.count)
    let right = max(0, b.count - peak)
    let length = min(a.count - left, b.count - right)
    // The reference adds a small dither to break ties in flat gradients.
    let distances: [Float] = (0..<length).map { i in
      let distance = (a[left + i] ^ b[right + i]).nonzeroBitCount
      return Float(distance) + Float.random(in: 0...0.001)
    }
    // Three box filters approximate the reference Gaussian (sigma = 8).
    var smooth = distances
    for width in [15, 15, 17] { smooth = boxFilter(smooth, width: width) }
    var derivative = [Float](repeating: 0, count: length)
    if length > 1 {
      derivative[0] = abs(smooth[1] - smooth[0])
      derivative[length - 1] = abs(smooth[length - 1] - smooth[length - 2])
      for i in 1..<(length - 1) { derivative[i] = abs(smooth[i + 1] - smooth[i - 1]) / 2 }
    }
    var edges = [Int]()
    if length > 2 {
      for i in 1..<(length - 1)
      where derivative[i] > 0.15 && derivative[i] >= derivative[i - 1]
        && derivative[i] >= derivative[i + 1]
      {
        if i > (edges.last ?? -2) + 1 { edges.append(i) }
      }
    }
    edges.append(length)
    var result = [FingerprintMatch]()
    var begin = 0
    for end in edges {
      defer { begin = end }
      let size = end - begin
      let score = distances[begin..<end].reduce(0.0) { $0 + Double($1) } / Double(size)
      guard score < threshold else { continue }
      var from = begin
      var combined = score
      if let last = result.last, last.firstRange.upperBound == left + begin,
        abs(last.score - score) < 0.7
      {
        from = last.firstRange.lowerBound - left
        combined = (last.score * Double(begin - from) + score * Double(size)) / Double(end - from)
        result.removeLast()
      }
      result.append(
        .init(
          firstRange: (left + from)..<(left + end), secondRange: (right + from)..<(right + end),
          score: combined))
    }
    return result
  }

  private func boxFilter(_ values: [Float], width: Int) -> [Float] {
    func reflected(_ index: Int) -> Int {
      let period = values.count * 2
      let p = (index % period + period) % period
      return p < values.count ? p : period - p - 1
    }
    let half = width / 2
    var sum: Float = 0
    for i in -half...half { sum += values[reflected(i)] }
    return values.indices.map { i in
      let mean = sum / Float(width)
      sum += values[reflected(i + half + 1)] - values[reflected(i - half)]
      return mean
    }
  }
}
