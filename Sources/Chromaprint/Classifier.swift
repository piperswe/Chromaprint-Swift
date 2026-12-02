// Based on Chromaprint, copyright (C) 2010–2026 Lukas Lalinsky.
// SPDX-License-Identifier: MIT
import Foundation

/// Summed-area table with a zero border. Seventeen rows retain both endpoints
/// of any rectangle used by the sixteen-frame classifiers.
struct IntegralImage {
  private var rows = Array(repeating: 0.0, count: 17 * 13)
  private(set) var count = 0

  mutating func append(_ values: [Double]) {
    let previous = count % 17 * 13
    count += 1
    let current = count % 17 * 13
    var prefix = 0.0
    for i in values.indices {
      prefix += values[i]
      rows[current + i + 1] = rows[previous + i + 1] + prefix
    }
  }

  func area(_ x: Int, _ y: Int, _ endX: Int, _ endY: Int) -> Double {
    let start = x % 17 * 13
    let end = endX % 17 * 13
    return rows[end + endY] - rows[start + endY] - rows[end + y] + rows[start + y]
  }
}

struct Classifier {
  let kind, pitch, height, width: Int
  let low, middle, high: Double

  init(
    _ kind: Int, _ pitch: Int, _ height: Int, _ width: Int,
    _ low: Double, _ middle: Double, _ high: Double
  ) {
    self.kind = kind
    self.pitch = pitch
    self.height = height
    self.width = width
    self.low = low
    self.middle = middle
    self.high = high
  }

  func code(in image: IntegralImage, at x: Int) -> UInt32 {
    let y = pitch
    let endX = x + width
    let endY = y + height
    let midX = x + width / 2
    let midY = y + height / 2
    let a: Double
    let b: Double
    switch kind {
    case 0:
      a = image.area(x, y, endX, endY)
      b = 0
    case 1:
      a = image.area(x, midY, endX, endY)
      b = image.area(x, y, endX, midY)
    case 2:
      a = image.area(midX, y, endX, endY)
      b = image.area(x, y, midX, endY)
    case 3:
      a = image.area(x, midY, midX, endY) + image.area(midX, y, endX, midY)
      b = image.area(x, y, midX, midY) + image.area(midX, midY, endX, endY)
    case 4:
      let third = height / 3
      a = image.area(x, y + third, endX, y + 2 * third)
      b = image.area(x, y, endX, y + third) + image.area(x, y + 2 * third, endX, endY)
    default:
      let third = width / 3
      a = image.area(x + third, y, x + 2 * third, endY)
      b = image.area(x, y, x + third, endY) + image.area(x + 2 * third, y, endX, endY)
    }
    let value = log((1 + a) / (1 + b))
    if value < middle { return value < low ? 0 : 1 }
    return value < high ? 3 : 2
  }
}

extension Classifier {
  static let test1: [Classifier] = [
    .init(0, 0, 3, 15, 2.10543, 2.45354, 2.69414),
    .init(1, 0, 4, 14, -0.345922, 0.0463746, 0.446251),
    .init(1, 4, 4, 11, -0.392132, 0.0291077, 0.443391),
    .init(3, 0, 4, 14, -0.192851, 0.00583535, 0.204053),
    .init(2, 8, 2, 4, -0.0771619, -0.00991999, 0.0575406),
    .init(5, 6, 2, 15, -0.710437, -0.518954, -0.330402),
    .init(1, 9, 2, 16, -0.353724, -0.0189719, 0.289768),
    .init(3, 4, 2, 10, -0.128418, -0.0285697, 0.0591791),
    .init(3, 9, 2, 16, -0.139052, -0.0228468, 0.0879723),
    .init(2, 1, 3, 6, -0.133562, 0.00669205, 0.155012),
    .init(3, 3, 6, 2, -0.0267, 0.00804829, 0.0459773),
    .init(2, 8, 1, 10, -0.0972417, 0.0152227, 0.129003),
    .init(3, 4, 4, 14, -0.141434, 0.00374515, 0.149935),
    .init(5, 4, 2, 15, -0.64035, -0.466999, -0.285493),
    .init(5, 9, 2, 3, -0.322792, -0.254258, -0.174278),
    .init(2, 1, 8, 4, -0.0741375, -0.00590933, 0.0600357),
  ]
}

extension Classifier {
  static let test2: [Classifier] = [
    .init(0, 4, 3, 15, 1.98215, 2.35817, 2.63523),
    .init(4, 4, 6, 15, -1.03809, -0.651211, -0.282167),
    .init(1, 0, 4, 16, -0.298702, 0.119262, 0.558497),
    .init(3, 8, 2, 12, -0.105439, 0.0153946, 0.135898),
    .init(3, 4, 4, 8, -0.142891, 0.0258736, 0.200632),
    .init(4, 0, 3, 5, -0.826319, -0.590612, -0.368214),
    .init(1, 2, 2, 9, -0.557409, -0.233035, 0.0534525),
    .init(2, 7, 3, 4, -0.0646826, 0.00620476, 0.0784847),
    .init(2, 6, 2, 16, -0.192387, -0.029699, 0.215855),
    .init(2, 1, 3, 2, -0.0397818, -0.00568076, 0.0292026),
    .init(5, 10, 1, 15, -0.53823, -0.369934, -0.190235),
    .init(3, 6, 2, 10, -0.124877, 0.0296483, 0.139239),
    .init(2, 1, 1, 14, -0.101475, 0.0225617, 0.231971),
    .init(3, 5, 6, 4, -0.0799915, -0.00729616, 0.063262),
    .init(1, 9, 2, 12, -0.272556, 0.019424, 0.302559),
    .init(3, 4, 2, 14, -0.164292, -0.0321188, 0.0846339),
  ]
}
