// Based on Chromaprint, copyright (C) 2010–2026 Lukas Lalinsky.
// SPDX-License-Identifier: MIT
import Foundation

public enum Chromaprint {
  public static let version = "1.6.2"
}

/// Wire identifiers start at zero. The fpcalc command numbers algorithms from one.
public enum Algorithm: UInt8, CaseIterable, Sendable {
  case test1 = 0
  case test2, test3, test4, test5
  public static let `default` = Algorithm.test2
  public static let sampleRate = 11_025
  public static let channelCount = 1

  var frameSize: Int { self == .test5 ? 2048 : 4096 }

  /// Number of mono samples between successive fingerprint items.
  public var itemDuration: Int {
    switch self {
    case .test3: return 4096
    case .test5: return 1024
    default: return 1365
    }
  }
  /// Pipeline latency in samples, excluding one item duration.
  public var delay: Int { 19 * itemDuration + frameSize - itemDuration }
  public var itemDurationInSeconds: TimeInterval { Double(itemDuration) / Double(Self.sampleRate) }
  public var itemDurationInMilliseconds: Int { itemDuration * 1000 / Self.sampleRate }
  public var delayInMilliseconds: Int { delay * 1000 / Self.sampleRate }
  public var delayInSeconds: TimeInterval { Double(delay) / Double(Self.sampleRate) }
}

public enum ChromaprintError: Error, Equatable {
  case invalidAudioFormat
  case malformedFingerprint
  case fingerprintTooLong
  case incompatibleAlgorithms
}
