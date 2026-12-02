// Based on Chromaprint, copyright (C) 2010–2026 Lukas Lalinsky.
// SPDX-License-Identifier: MIT
import CFFmpeg
import Chromaprint
import Foundation

struct CommandError: Error, CustomStringConvertible {
  let description: String
  let code: Int32
  init(_ description: String, code: Int32 = 2) {
    self.description = description
    self.code = code
  }
}

struct Options {
  enum Output { case text, json, plain }
  var files: [String] = []
  var format: String?
  var channels: Int32?, rate: Int32?
  var length = 120.0, chunk = 0.0
  var algorithm = Algorithm.default
  var overlap = false, timestamp = false, raw = false, signed = false, ignoreErrors = false
  var output = Output.text

  init(_ arguments: [String]) throws {
    var args = arguments.makeIterator()
    while let option = args.next() {
      func argument() throws -> String {
        guard let next = args.next() else { throw CommandError("Missing argument for \(option)") }
        return next
      }
      func seconds() throws -> Double {
        guard let n = Double(try argument()), n >= 0, n.isFinite,
          n * Double(Algorithm.sampleRate) < Double(Int.max / 2)
        else { throw CommandError("Invalid duration for \(option)") }
        return n
      }
      switch option {
      case "--":
        files.append(contentsOf: args)
        args = [].makeIterator()
      case "-format", "-f": format = try argument()
      case "-channels", "-c":
        guard let n = Int32(try argument()), n > 0 else {
          throw CommandError("Invalid channel count")
        }
        channels = n
      case "-rate", "-r":
        guard let n = Int32(try argument()), n >= 0 else {
          throw CommandError("Invalid sample rate")
        }
        rate = n == 0 ? nil : n
      case "-length", "-t": length = try seconds()
      case "-chunk": chunk = try seconds()
      case "-algorithm", "-a":
        guard let n = UInt8(try argument()), n > 0, let method = Algorithm(rawValue: n - 1) else {
          throw CommandError("Algorithm must be 1–5")
        }
        algorithm = method
      case "-overlap": overlap = true
      case "-ts": timestamp = true
      case "-raw": raw = true
      case "-signed": signed = true
      case "-ignore-errors": ignoreErrors = true
      case "-json": output = .json
      case "-text": output = .text
      case "-plain": output = .plain
      case "-version", "-v":
        func version(_ n: UInt32) -> String { "\(n >> 16).\((n >> 8) & 255).\(n & 255)" }
        print(
          "fpcalc version \(Chromaprint.version) (FFmpeg Lavc\(version(avcodec_version())) Lavf\(version(avformat_version())) SwR\(version(swresample_version())))"
        )
        exit(0)
      case "-h", "-help", "--help":
        print(
          """
          Usage: fpcalc [OPTIONS] FILE [FILE...]

          Generate fingerprints from audio files or streams. Use - for standard input.
            -format NAME     Input demuxer (such as s16le for raw PCM)
            -rate HZ         Input sample rate
            -channels NUM    Input channel count
            -length SECS     Audio to process (default 120, 0 for unlimited)
            -chunk SECS      Emit fingerprints for successive chunks
            -algorithm NUM   Fingerprinting algorithm, 1–5 (default 2)
            -overlap         Preserve analysis history across chunk boundaries
            -ts              Use UNIX timestamps
            -raw             Print the uncompressed fingerprint
            -signed          Print raw items as signed 32-bit integers
            -json            Print one JSON object per result
            -text            Print key=value records (default)
            -plain           Print only the fingerprint
            -ignore-errors   Keep partial results after decoding errors
            -version         Print library versions
            --               Treat all following arguments as filenames
          """)
        exit(0)
      default:
        guard !option.hasPrefix("-") || option == "-" else {
          throw CommandError("Unknown option \(option)")
        }
        files.append(option)
      }
    }
    guard !files.isEmpty else { throw CommandError("No input files") }
  }
}
