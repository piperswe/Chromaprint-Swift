// Based on Chromaprint, copyright (C) 2010–2026 Lukas Lalinsky.
// SPDX-License-Identifier: MIT
import Foundation

/// The first four bytes of a compressed fingerprint, independent of its payload.
public struct FingerprintHeader: Equatable, Sendable {
  public let algorithmID: UInt8
  public let count: Int
  public var algorithm: Algorithm? { Algorithm(rawValue: algorithmID) }

  public init(compressed: Data) throws {
    let bytes = Array(compressed.prefix(4))
    guard bytes.count == 4 else { throw ChromaprintError.malformedFingerprint }
    algorithmID = bytes[0]
    count = Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
  }

  public init(encoded: String) throws {
    try self.init(compressed: decodeBase64(encoded.utf8.prefix(6)))
  }
}

/// An immutable snapshot in the AcoustID wire format. Unknown wire identifiers
/// round-trip even when this version cannot generate that algorithm.
public struct Fingerprint: Equatable, Sendable {
  public let algorithmID: UInt8
  public let rawValues: [UInt32]
  public var algorithm: Algorithm? { Algorithm(rawValue: algorithmID) }

  /// Fingerprints a complete interleaved buffer in a single call.
  public init<S: Sequence>(
    samples: S, sampleRate: Int, channels: Int = 1,
    algorithm: Algorithm = .default
  ) throws where S.Element == Int16 {
    let stream = try Fingerprinter(sampleRate: sampleRate, channels: channels, algorithm: algorithm)
    stream.feed(samples)
    let result = stream.finish()
    if let error = stream.resamplingError { throw error }
    self = result
  }

  public init(rawValues: [UInt32], algorithm: Algorithm = .default) {
    self.init(rawValues: rawValues, algorithmID: algorithm.rawValue)
  }

  public init(rawValues: [UInt32], algorithmID: UInt8) {
    self.rawValues = rawValues
    self.algorithmID = algorithmID
  }

  /// The bitwise majority across items, with ties cleared.
  public var similarityHash: UInt32 {
    var counts = Array(repeating: 0, count: 32)
    for var word in rawValues {
      while word != 0 {
        counts[word.trailingZeroBitCount] += 1
        word &= word - 1
      }
    }
    var hash: UInt32 = 0
    for bit in counts.indices where counts[bit] > rawValues.count / 2 { hash |= 1 << bit }
    return hash
  }

  public func compressed() throws -> Data {
    let count = rawValues.count
    guard count <= 0xFFFFFF else { throw ChromaprintError.fingerprintTooLong }
    var data = Data([
      algorithmID, UInt8(count >> 16), UInt8(truncatingIfNeeded: count >> 8),
      UInt8(truncatingIfNeeded: count),
    ])
    var normal = BitWriter(width: 3)
    var exceptions = BitWriter(width: 5)
    var previous: UInt32 = 0
    for word in rawValues {
      var changed = word ^ previous
      previous = word
      var last = 0
      while changed != 0 {
        let position = changed.trailingZeroBitCount + 1
        let distance = position - last
        normal.append(min(7, distance))
        if distance >= 7 { exceptions.append(distance - 7) }
        last = position
        changed &= changed - 1
      }
      normal.append(0)
    }
    data.append(normal.finish())
    data.append(exceptions.finish())
    return data
  }

  public func encoded() throws -> String {
    try compressed().base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  public init(encoded: String) throws {
    try self.init(compressed: decodeBase64(encoded.utf8))
  }

  public init(compressed: Data) throws {
    let header = try FingerprintHeader(compressed: compressed)
    // Locate the start of the byte-aligned exception stream without
    // allocating based on a count that the input has not yet substantiated.
    let bytes = [UInt8](compressed)
    var scan = BitReader(bytes: bytes, bit: 32)
    var ends = 0
    var escapes = 0
    while ends < header.count {
      switch try scan.read(3) {
      case 0: ends += 1
      case 7: escapes += 1
      default: break
      }
    }
    var extra = BitReader(bytes: bytes, bit: ((scan.bit + 7) / 8) * 8)
    guard escapes * 5 <= bytes.count * 8 - extra.bit else {
      throw ChromaprintError.malformedFingerprint
    }
    var normal = BitReader(bytes: bytes, bit: 32)
    var words = [UInt32]()
    words.reserveCapacity(header.count)
    var word: UInt32 = 0
    for _ in 0..<header.count {
      var position = 0
      while true {
        var distance = try normal.read(3)
        if distance == 0 { break }
        if distance == 7 { distance += try extra.read(5) }
        position += distance
        guard position <= 32 else { throw ChromaprintError.malformedFingerprint }
        word ^= 1 << (position - 1)
      }
      words.append(word)
    }
    self.init(rawValues: words, algorithmID: header.algorithmID)
  }
}

private struct BitWriter {
  let width: Int
  private var bits = 0, pending = 0
  private var data = Data()
  init(width: Int) { self.width = width }
  mutating func append(_ value: Int) {
    pending |= value << bits
    bits += width
    if bits >= 8 {
      data.append(UInt8(truncatingIfNeeded: pending))
      pending >>= 8
      bits -= 8
    }
  }
  mutating func finish() -> Data {
    if bits > 0 { data.append(UInt8(pending)) }
    return data
  }
}

private struct BitReader {
  let bytes: [UInt8]
  var bit: Int
  mutating func read(_ width: Int) throws -> Int {
    guard bit + width <= bytes.count * 8 else { throw ChromaprintError.malformedFingerprint }
    let index = bit >> 3
    let shift = bit & 7
    var value = Int(bytes[index]) >> shift
    if shift + width > 8 { value |= Int(bytes[index + 1]) << (8 - shift) }
    bit += width
    return value & ((1 << width) - 1)
  }
}

private func decodeBase64<S: Sequence>(_ input: S) -> Data where S.Element == UInt8 {
  var data = Data()
  var bits = 0
  var pending = 0
  for byte in input {
    let digit: Int
    switch byte {
    case 65...90: digit = Int(byte) - 65
    case 97...122: digit = Int(byte) - 97 + 26
    case 48...57: digit = Int(byte) - 48 + 52
    case 45: digit = 62
    case 95: digit = 63
    default: digit = 0  // The 1.6.2 reverse lookup table maps other bytes to zero.
    }
    pending = (pending << 6) | digit
    bits += 6
    if bits >= 8 {
      bits -= 8
      data.append(UInt8(pending >> bits))
      pending &= (1 << bits) - 1
    }
  }
  return data
}
