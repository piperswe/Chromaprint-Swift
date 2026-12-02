// Based on Chromaprint, copyright (C) 2010–2026 Lukas Lalinsky.
// SPDX-License-Identifier: MIT
import CFFmpeg
import Chromaprint
import ChromaprintFFmpeg
import Foundation

func diagnostic(_ message: String) {
  FileHandle.standardError.write(Data("ERROR: \(message)\n".utf8))
}

func printResult(
  _ fingerprint: Fingerprint, options: Options, first: Bool, timestamp: Double, duration: Double
) throws {
  if fingerprint.rawValues.isEmpty {
    if first { throw CommandError("Empty fingerprint") }
    return
  }
  let output: String
  if options.raw {
    output = fingerprint.rawValues.map {
      options.signed ? String(Int32(bitPattern: $0)) : String($0)
    }.joined(separator: ",")
  } else {
    output = try fingerprint.encoded()
  }
  func decimal(_ value: Double) -> String { String(format: "%.2f", value) }
  var line = ""
  switch options.output {
  case .text:
    if !first { line += "\n" }
    if options.timestamp { line += "TIMESTAMP=\(decimal(timestamp))\n" }
    line += "DURATION=\(Int(duration))\nFINGERPRINT=\(output)"
  case .json:
    let time = options.chunk == 0 ? "" : "\"timestamp\": \(decimal(timestamp)), "
    let value = options.raw ? "[\(output)]" : "\"\(output)\""
    line = "{\(time)\"duration\": \(decimal(duration)), \"fingerprint\": \(value)}"
  case .plain: line = output
  }
  FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func process(file: String, options: Options, engine: Fingerprinter) throws {
  let reader = try AudioFileReader(
    source: file == "-" ? "pipe:0" : file,
    inputFormat: options.format, sampleRate: options.rate, channels: options.channels)
  let rate = Double(Algorithm.sampleRate)
  let streamLimit = Int(options.length * rate)
  let chunkLimit = Int(options.chunk * rate)
  var extra = options.overlap && chunkLimit > 0 ? options.algorithm.delay : 0
  let overlap = floor(Double(extra) / rate * 1000) / 1000
  var time = options.timestamp ? Date().timeIntervalSince1970 : 0
  var total = 0
  var count = 0
  var first = true
  var readError: Error?
  func emit() throws {
    let duration = options.chunk == 0 ? reader.duration : Double(count - extra) / rate + overlap
    try printResult(
      engine.finish(), options: options, first: first, timestamp: time, duration: max(0, duration))
    time = (options.timestamp ? Date().timeIntervalSince1970 : time + duration) - overlap
    first = false
    extra = 0
    count = 0
  }
  while streamLimit == 0 || total < streamLimit {
    let buffer: [Int16]
    do {
      guard let block = try reader.read() else { break }
      buffer = block
    } catch {
      readError = error
      break
    }
    let end = streamLimit == 0 ? buffer.count : min(buffer.count, streamLimit - total)
    var index = 0
    while index < end {
      if chunkLimit > 0 && count == chunkLimit + extra {
        try emit()
        if options.overlap { engine.clearFingerprint() } else { engine.restart() }
      }
      let space = chunkLimit > 0 ? chunkLimit + extra - count : end - index
      let take = min(space, end - index)
      engine.feed(buffer[index..<index + take])
      index += take
      total += take
      count += take
    }
  }
  if let readError { diagnostic(String(describing: readError)) }
  if count > 0 { try emit() } else if first { throw CommandError("Not enough audio data") }
  if readError != nil && !options.ignoreErrors { exit(3) }
}

do {
  let options = try Options(Array(CommandLine.arguments.dropFirst()))
  av_log_set_level(AV_LOG_QUIET)
  let engine = try Fingerprinter(sampleRate: Algorithm.sampleRate, algorithm: options.algorithm)
  for file in options.files {
    engine.restart()
    try process(file: file, options: options, engine: engine)
  }
} catch {
  diagnostic(String(describing: error))
  exit((error as? CommandError)?.code ?? 2)
}
