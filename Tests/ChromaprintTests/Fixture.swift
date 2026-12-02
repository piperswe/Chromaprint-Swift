import Foundation
import XCTest

enum Fixture {
  static func url(_ name: String) throws -> URL {
    try XCTUnwrap(
      Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
  }

  static func pcm(_ data: Data) -> [Int16] {
    let bytes = Array(data)
    return stride(from: 0, to: bytes.count - 1, by: 2).map {
      Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)
    }
  }

  /// Read the PCM payload of the two known 16-bit WAV fixtures independently of FFmpeg.
  static func wav(_ name: String) throws -> [Int16] {
    let bytes = [UInt8](try Data(contentsOf: url(name)))
    var i = 12
    while i + 8 <= bytes.count {
      let tag = String(decoding: bytes[i..<i + 4], as: UTF8.self)
      let length = (0..<4).reduce(0) { $0 | Int(bytes[i + 4 + $1]) << (8 * $1) }
      i += 8
      guard length <= bytes.count - i else { break }
      if tag == "data" { return pcm(Data(bytes[i..<i + length])) }
      i += length + (length % 2)
    }
    throw CocoaError(.fileReadCorruptFile)
  }

  struct Snapshots: Decodable {
    struct PCM: Decodable {
      let raw: [UInt32]
      let encoded: String
      let similarityHash: UInt32
    }
    struct CLI: Decodable { let stdout: String }
    let pcm: [String: [PCM]]
    let cli: [String: CLI]
  }
  static func snapshots() throws -> Snapshots {
    try JSONDecoder().decode(Snapshots.self, from: Data(contentsOf: url("snapshots.json")))
  }
}
