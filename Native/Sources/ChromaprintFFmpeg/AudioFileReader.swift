// Based on Chromaprint, copyright (C) 2010–2026 Lukas Lalinsky.
// SPDX-License-Identifier: MIT
import CFFmpeg
import Chromaprint
import Foundation

/// A demuxing, decoding, or format-conversion failure reported by FFmpeg.
public struct AudioDecodingError: Error, CustomStringConvertible {
  public let description: String
  init(_ description: String) { self.description = description }
}

@discardableResult private func checked(_ status: Int32, _ operation: String) throws -> Int32 {
  if status < 0 {
    var text = [CChar](repeating: 0, count: 128)
    av_strerror(status, &text, text.count)
    throw AudioDecodingError("\(operation) (\(String(cString: text)))")
  }
  return status
}

/// Owns demuxer, decoder, and conversion state for a single input.
public final class AudioFileReader {
  private var format: UnsafeMutablePointer<AVFormatContext>?
  private var codec: UnsafeMutablePointer<AVCodecContext>?
  private var packet: UnsafeMutablePointer<AVPacket>?
  private var frame: UnsafeMutablePointer<AVFrame>?
  private var converter: OpaquePointer?
  private var layout = CPLayout()
  private var rate: Int32 = 0, sampleFormat: Int32 = -1
  private var streamIndex: Int32 = -1
  private var finished = false
  private static let outputRate = Int32(Algorithm.sampleRate)
  /// Estimated total duration in seconds. Zero when the demuxer has no estimate.
  public private(set) var duration = 0.0

  public convenience init(url: URL) throws {
    try self.init(source: url.isFileURL ? url.path : url.absoluteString)
  }

  /// Opens a path or FFmpeg input URL. The optional overrides describe raw input.
  public init(
    source: String, inputFormat formatName: String? = nil,
    sampleRate: Int32? = nil, channels: Int32? = nil
  ) throws {
    var inputOptions: OpaquePointer?
    defer { av_dict_free(&inputOptions) }
    if let rate = sampleRate {
      try checked(
        av_dict_set_int(&inputOptions, "sample_rate", Int64(rate), 0), "Invalid input rate")
    }
    if let channels {
      try checked(cp_input_channels(&inputOptions, channels), "Invalid channel count")
    }
    let inputFormat = formatName.flatMap { av_find_input_format($0) }
    if formatName != nil && inputFormat == nil { throw AudioDecodingError("Invalid input format") }
    try checked(
      avformat_open_input(&format, source, inputFormat, &inputOptions), "Could not open \(source)")
    try checked(avformat_find_stream_info(format, nil), "Could not find stream information")
    var decoder: UnsafePointer<AVCodec>?
    streamIndex = try checked(cp_audio_stream(format, &decoder), "Could not find audio stream")
    let stream = format!.pointee.streams[Int(streamIndex)]!.pointee
    if stream.duration != Int64.min {
      duration =
        floor(
          Double(stream.duration) * 1000 * Double(stream.time_base.num)
            / Double(stream.time_base.den)) / 1000
    } else if format!.pointee.duration != Int64.min {
      duration = floor(Double(format!.pointee.duration) / 1000) / 1000
    }
    codec = avcodec_alloc_context3(decoder)
    packet = av_packet_alloc()
    frame = av_frame_alloc()
    guard let codec, packet != nil, frame != nil else {
      throw AudioDecodingError("Could not allocate decoder")
    }
    codec.pointee.request_sample_fmt = AV_SAMPLE_FMT_S16
    try checked(
      avcodec_parameters_to_context(codec, stream.codecpar), "Could not copy codec parameters")
    try checked(avcodec_open2(codec, decoder, nil), "Could not open codec")
  }

  deinit {
    cp_layout_free(&layout)
    swr_free(&converter)
    av_frame_free(&frame)
    av_packet_free(&packet)
    avcodec_free_context(&codec)
    avformat_close_input(&format)
  }

  /// Returns the next block of mono 11,025 Hz PCM, or nil at end of stream.
  /// A decoder or converter may buffer input and return an empty block.
  public func read() throws -> [Int16]? {
    guard !finished, let packet, let frame else { return nil }
    while true {
      let received = avcodec_receive_frame(codec, frame)
      if received >= 0 { return try samples(from: frame) }
      if received == cp_av_eof { break }
      if received != cp_av_again { try checked(received, "Error decoding audio") }
      var status: Int32
      repeat {
        av_packet_unref(packet)
        status = av_read_frame(format, packet)
      } while status >= 0 && packet.pointee.stream_index != streamIndex
      if status == cp_av_eof { break }
      try checked(status, "Error reading audio")
      try checked(avcodec_send_packet(codec, packet), "Error submitting audio packet")
    }
    finished = true
    return try convert(nil, capacity: 8192)
  }

  private func samples(from frame: UnsafeMutablePointer<AVFrame>) throws -> [Int16] {
    let input = frame.pointee
    let capacity = max(8192, Int(input.nb_samples) * 4)
    if converter == nil, input.format == AV_SAMPLE_FMT_S16.rawValue,
      input.sample_rate == Self.outputRate, cp_channels(frame) == 1
    {
      let data = UnsafeRawPointer(input.extended_data[0]!).assumingMemoryBound(to: Int16.self)
      return Array(UnsafeBufferPointer(start: data, count: Int(input.nb_samples)))
    }
    var result = [Int16]()
    if converter == nil || rate != input.sample_rate || sampleFormat != input.format
      || cp_layout_matches(&layout, frame) == 0
    {
      result = try convert(nil, capacity: capacity)
      swr_free(&converter)
      converter = swr_alloc()
      guard let converter else { throw AudioDecodingError("Could not allocate audio converter") }
      try checked(cp_layout_copy(&layout, frame), "Invalid input channel layout")
      try checked(cp_layout_options(converter, &layout), "Invalid output channel layout")
      rate = input.sample_rate
      sampleFormat = input.format
      for (name, value) in [
        ("in_sample_rate", Int(rate)), ("out_sample_rate", Int(Self.outputRate)),
        ("in_sample_fmt", Int(sampleFormat)), ("out_sample_fmt", Int(AV_SAMPLE_FMT_S16.rawValue)),
        ("filter_size", 16), ("phase_shift", 8), ("linear_interp", 1),
      ] {
        try checked(
          av_opt_set_int(UnsafeMutableRawPointer(converter), name, Int64(value), 0),
          "Could not set \(name)")
      }
      try checked(
        av_opt_set_double(UnsafeMutableRawPointer(converter), "cutoff", 0.8, 0),
        "Could not set cutoff")
      try checked(swr_init(converter), "Could not initialize audio converter")
    }
    result += try convert(frame, capacity: capacity - result.count)
    return result
  }

  private func convert(_ frame: UnsafeMutablePointer<AVFrame>?, capacity: Int) throws -> [Int16] {
    guard let converter else { return [] }
    var output = [Int16](repeating: 0, count: capacity)
    let count = try checked(
      cp_convert(converter, &output, Int32(capacity), frame), "Could not convert audio")
    output.removeLast(capacity - Int(count))
    return output
  }
}
