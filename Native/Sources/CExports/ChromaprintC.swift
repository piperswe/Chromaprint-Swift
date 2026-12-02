// C ownership and return conventions are confined to this optional product.
import Chromaprint
import Foundation

private final class Context {
  let id: Int32
  let engine: Fingerprinter
  init(id: Int32) throws {
    self.id = id
    let algorithm = UInt8(exactly: id).flatMap(Algorithm.init(rawValue:)) ?? .test1
    engine = try Fingerprinter(sampleRate: Algorithm.sampleRate, algorithm: algorithm)
  }
}

private func context(_ handle: UnsafeMutableRawPointer?) -> Context? {
  handle.map { Unmanaged<Context>.fromOpaque($0).takeUnretainedValue() }
}

private let version = strdup(Chromaprint.version)

@_cdecl("chromaprint_get_version")
public func versionString() -> UnsafePointer<CChar>? { UnsafePointer(version) }

@_cdecl("chromaprint_new")
public func create(_ algorithm: Int32) -> UnsafeMutableRawPointer? {
  guard let instance = try? Context(id: algorithm) else { return nil }
  return Unmanaged.passRetained(instance).toOpaque()
}

@_cdecl("chromaprint_free")
public func destroy(_ handle: UnsafeMutableRawPointer?) {
  if let handle { Unmanaged<Context>.fromOpaque(handle).release() }
}

@_cdecl("chromaprint_dealloc")
public func deallocate(_ memory: UnsafeMutableRawPointer?) { free(memory) }

@_cdecl("chromaprint_get_algorithm")
public func algorithm(_ handle: UnsafeMutableRawPointer?) -> Int32 { context(handle)?.id ?? 0 }

@_cdecl("chromaprint_set_option")
public func setOption(
  _ handle: UnsafeMutableRawPointer?, _ name: UnsafePointer<CChar>?, _ value: Int32
) -> Int32 {
  guard let engine = context(handle)?.engine, engine.algorithm == .test4, let name,
    String(cString: name) == "silence_threshold"
  else { return 0 }
  engine.silenceThreshold = Int(value)
  return 1
}

@_cdecl("chromaprint_get_num_channels")
public func channelCount(_ handle: UnsafeMutableRawPointer?) -> Int32 {
  Int32(Algorithm.channelCount)
}

@_cdecl("chromaprint_get_sample_rate")
public func sampleRate(_ handle: UnsafeMutableRawPointer?) -> Int32 {
  handle == nil ? 0 : Int32(Algorithm.sampleRate)
}

@_cdecl("chromaprint_get_item_duration")
public func itemDuration(_ handle: UnsafeMutableRawPointer?) -> Int32 {
  Int32(context(handle)?.engine.algorithm.itemDuration ?? 0)
}

@_cdecl("chromaprint_get_item_duration_ms")
public func itemDurationMS(_ handle: UnsafeMutableRawPointer?) -> Int32 {
  Int32(context(handle)?.engine.algorithm.itemDurationInMilliseconds ?? 0)
}

@_cdecl("chromaprint_get_delay")
public func delay(_ handle: UnsafeMutableRawPointer?) -> Int32 {
  Int32(context(handle)?.engine.algorithm.delay ?? 0)
}

@_cdecl("chromaprint_get_delay_ms")
public func delayMS(_ handle: UnsafeMutableRawPointer?) -> Int32 {
  Int32(context(handle)?.engine.algorithm.delayInMilliseconds ?? 0)
}

@_cdecl("chromaprint_start")
public func start(_ handle: UnsafeMutableRawPointer?, _ rate: Int32, _ channels: Int32) -> Int32 {
  guard let engine = context(handle)?.engine else { return 0 }
  do {
    try engine.restart(sampleRate: Int(rate), channels: Int(channels))
    return 1
  } catch { return 0 }
}

@_cdecl("chromaprint_feed")
public func feed(_ handle: UnsafeMutableRawPointer?, _ input: UnsafePointer<Int16>?, _ count: Int32)
  -> Int32
{
  guard let engine = context(handle)?.engine, count >= 0, input != nil || count == 0 else {
    return 0
  }
  engine.feed(UnsafeBufferPointer(start: input, count: Int(count)))
  return engine.resamplingError == nil ? 1 : 0
}

@_cdecl("chromaprint_finish")
public func finish(_ handle: UnsafeMutableRawPointer?) -> Int32 {
  guard let engine = context(handle)?.engine else { return 0 }
  engine.finish()
  return engine.resamplingError == nil ? 1 : 0
}

@_cdecl("chromaprint_clear_fingerprint")
public func clear(_ handle: UnsafeMutableRawPointer?) -> Int32 {
  guard let engine = context(handle)?.engine else { return 0 }
  engine.clearFingerprint()
  return 1
}

private func outputBytes(
  _ fp: Fingerprint, asText: Bool, to out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
  size: UnsafeMutablePointer<Int32>? = nil
) -> Int32 {
  do {
    let bytes = try asText ? Data(fp.encoded().utf8) : fp.compressed()
    guard let buffer = malloc(bytes.count + 1)?.assumingMemoryBound(to: UInt8.self) else {
      return 0
    }
    bytes.copyBytes(to: buffer, count: bytes.count)
    buffer[bytes.count] = 0
    out.pointee = UnsafeMutableRawPointer(buffer).assumingMemoryBound(to: CChar.self)
    size?.pointee = Int32(bytes.count)
    return 1
  } catch { return 0 }
}

@_cdecl("chromaprint_get_fingerprint")
public func encoded(
  _ handle: UnsafeMutableRawPointer?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
  guard let ctx = context(handle), let out else { return 0 }
  return outputBytes(
    Fingerprint(
      rawValues: ctx.engine.fingerprint.rawValues, algorithmID: UInt8(truncatingIfNeeded: ctx.id)),
    asText: true, to: out)
}

private func outputWords(
  _ words: [UInt32], to output: UnsafeMutablePointer<UnsafeMutablePointer<UInt32>?>,
  count: UnsafeMutablePointer<Int32>
) -> Int32 {
  guard let size = Int32(exactly: words.count),
    let buffer = malloc(max(1, words.count * MemoryLayout<UInt32>.stride))?.assumingMemoryBound(
      to: UInt32.self)
  else { return 0 }
  words.withUnsafeBufferPointer { source in
    if let base = source.baseAddress { buffer.initialize(from: base, count: source.count) }
  }
  output.pointee = buffer
  count.pointee = size
  return 1
}

@_cdecl("chromaprint_get_raw_fingerprint")
public func raw(
  _ handle: UnsafeMutableRawPointer?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt32>?>?,
  _ count: UnsafeMutablePointer<Int32>?
) -> Int32 {
  guard let fp = context(handle)?.engine.fingerprint, let out, let count else { return 0 }
  return outputWords(fp.rawValues, to: out, count: count)
}

@_cdecl("chromaprint_get_raw_fingerprint_size")
public func rawCount(_ handle: UnsafeMutableRawPointer?, _ count: UnsafeMutablePointer<Int32>?)
  -> Int32
{
  guard let fp = context(handle)?.engine.fingerprint, let count,
    let size = Int32(exactly: fp.rawValues.count)
  else { return 0 }
  count.pointee = size
  return 1
}

@_cdecl("chromaprint_get_fingerprint_hash")
public func hashValue(_ handle: UnsafeMutableRawPointer?, _ out: UnsafeMutablePointer<UInt32>?)
  -> Int32
{
  guard let fp = context(handle)?.engine.fingerprint, let out else { return 0 }
  out.pointee = fp.similarityHash
  return 1
}

@_cdecl("chromaprint_hash_fingerprint")
public func hashWords(
  _ input: UnsafePointer<UInt32>?, _ count: Int32, _ out: UnsafeMutablePointer<UInt32>?
) -> Int32 {
  guard let input, count >= 0, let out else { return 0 }
  out.pointee =
    Fingerprint(rawValues: Array(UnsafeBufferPointer(start: input, count: Int(count))))
    .similarityHash
  return 1
}

@_cdecl("chromaprint_encode_fingerprint")
public func encode(
  _ input: UnsafePointer<UInt32>?, _ count: Int32, _ id: Int32,
  _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ size: UnsafeMutablePointer<Int32>?,
  _ base64: Int32
) -> Int32 {
  guard (0...0xFFFFFF).contains(count), input != nil || count == 0, let out, let size else {
    return 0
  }
  let words = Array(UnsafeBufferPointer(start: input, count: Int(count)))
  return outputBytes(
    Fingerprint(rawValues: words, algorithmID: UInt8(truncatingIfNeeded: id)), asText: base64 != 0,
    to: out, size: size)
}

// Map each non-ASCII input byte to the codec's invalid-digit table entry.
private func ascii(_ data: Data) -> String {
  String(decoding: data.map { $0 < 128 ? $0 : 63 }, as: UTF8.self)
}

@_cdecl("chromaprint_decode_fingerprint")
public func decode(
  _ input: UnsafePointer<CChar>?, _ size: Int32,
  _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt32>?>?,
  _ count: UnsafeMutablePointer<Int32>?, _ algorithm: UnsafeMutablePointer<Int32>?, _ base64: Int32
) -> Int32 {
  guard let out, let count else { return 0 }
  out.pointee = nil
  count.pointee = 0
  algorithm?.pointee = 0
  guard let input, size >= 0 else { return 0 }
  let bytes = Data(bytes: input, count: Int(size))
  do {
    let fp = try base64 == 0 ? Fingerprint(compressed: bytes) : Fingerprint(encoded: ascii(bytes))
    algorithm?.pointee = Int32(CChar(bitPattern: fp.algorithmID))
    return outputWords(fp.rawValues, to: out, count: count)
  } catch { return 0 }
}

@_cdecl("chromaprint_decode_fingerprint_header")
public func decodeHeader(
  _ input: UnsafePointer<CChar>?, _ size: Int32, _ count: UnsafeMutablePointer<Int32>?,
  _ algorithm: UnsafeMutablePointer<Int32>?, _ base64: Int32
) -> Int32 {
  count?.pointee = 0
  algorithm?.pointee = 0
  guard let input, size >= 0 else { return 0 }
  let bytes = Data(bytes: input, count: min(Int(size), 6))
  do {
    let header =
      try base64 == 0
      ? FingerprintHeader(compressed: bytes) : FingerprintHeader(encoded: ascii(bytes))
    count?.pointee = Int32(header.count)
    algorithm?.pointee = Int32(CChar(bitPattern: header.algorithmID))
    return 1
  } catch { return 0 }
}
