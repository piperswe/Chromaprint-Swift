// SPDX-License-Identifier: MIT
#if FFmpegResampler
  import ChromaprintFixedPointResampler
#endif

#if (FFmpegResampler && CoreAudioResampler) || (NoResampler && (FFmpegResampler || CoreAudioResampler))
  #error(
    "Select only one Chromaprint resampler trait across the dependency graph. Specify trait sets without .defaults for CoreAudioResampler or NoResampler."
  )
#endif

#if CoreAudioResampler && !canImport(AVFAudio)
  #error(
    "Chromaprint's CoreAudioResampler trait requires AVFAudio. Select FFmpegResampler or NoResampler on this platform."
  )
#endif

protocol PCMResampler {
  mutating func convert(_ input: inout [Int16]) throws -> [Int16]
  mutating func reset()
}

#if FFmpegResampler
  extension FixedPointResampler: PCMResampler {}
#endif

func makePCMResampler(inputRate: Int) throws -> (any PCMResampler)? {
  guard inputRate != Algorithm.sampleRate else { return nil }
  #if FFmpegResampler
    return FixedPointResampler(inputRate: inputRate, outputRate: Algorithm.sampleRate)
  #elseif CoreAudioResampler && canImport(AVFAudio)
    return try CoreAudioPCMResampler(inputRate: inputRate)
  #else
    throw ChromaprintError.invalidAudioFormat
  #endif
}
