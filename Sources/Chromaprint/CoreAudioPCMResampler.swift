// SPDX-License-Identifier: MIT
#if CoreAudioResampler && canImport(AVFAudio)
  import AVFAudio

  private enum CoreAudioResamplingError: Error {
    case conversionFailed
    case unexpectedStreamStatus
  }

  final class CoreAudioPCMResampler: PCMResampler {
    private let converter: AVAudioConverter
    private let source: AVAudioPCMBuffer
    private let destination: AVAudioPCMBuffer

    init(inputRate: Int) throws {
      guard
        let inputFormat = AVAudioFormat(
          commonFormat: .pcmFormatInt16, sampleRate: Double(inputRate), channels: 1,
          interleaved: false),
        let outputFormat = AVAudioFormat(
          commonFormat: .pcmFormatInt16, sampleRate: Double(Algorithm.sampleRate), channels: 1,
          interleaved: false),
        let converter = AVAudioConverter(from: inputFormat, to: outputFormat),
        let source = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 4096),
        let destination = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 4096)
      else { throw ChromaprintError.invalidAudioFormat }
      self.converter = converter
      self.source = source
      self.destination = destination
    }

    func reset() { converter.reset() }

    func convert(_ input: inout [Int16]) throws -> [Int16] {
      guard !input.isEmpty else { return [] }
      var consumed = 0
      var output: [Int16] = []
      let sourceCapacity = Int(source.frameCapacity)
      let sourceSamples = source.int16ChannelData![0]
      let destinationSamples = destination.int16ChannelData![0]
      try input.withUnsafeBufferPointer { samples in
        while true {
          destination.frameLength = 0
          var error: NSError?
          let status = converter.convert(to: destination, error: &error) { requested, inputStatus in
            let count = min(Int(requested), sourceCapacity, samples.count - consumed)
            guard count > 0 else {
              // finish() takes a snapshot, so more input can follow this block.
              inputStatus.pointee = .noDataNow
              return nil
            }
            self.source.frameLength = AVAudioFrameCount(count)
            sourceSamples.update(from: samples.baseAddress! + consumed, count: count)
            consumed += count
            inputStatus.pointee = .haveData
            return self.source
          }
          let produced = Int(destination.frameLength)
          let pcm = UnsafeBufferPointer(start: destinationSamples, count: produced)
          switch status {
          case .haveData:
            guard produced > 0 else { throw CoreAudioResamplingError.unexpectedStreamStatus }
            output.append(contentsOf: pcm)
          case .inputRanDry:
            guard consumed == samples.count else {
              throw CoreAudioResamplingError.unexpectedStreamStatus
            }
            output.append(contentsOf: pcm)
            return
          case .error:
            if let error { throw error }
            throw CoreAudioResamplingError.conversionFailed
          case .endOfStream: throw CoreAudioResamplingError.unexpectedStreamStatus
          @unknown default:
            throw CoreAudioResamplingError.unexpectedStreamStatus
          }
        }
      }
      input.removeAll(keepingCapacity: true)
      return output
    }
  }
#endif
