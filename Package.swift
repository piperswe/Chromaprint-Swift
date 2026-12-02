// swift-tools-version: 6.1
import PackageDescription

let fixedPoint: Target.Dependency = .target(
  name: "ChromaprintFixedPointResampler", condition: .when(traits: ["FFmpegResampler"]))

let package = Package(
  name: "Chromaprint",
  products: [.library(name: "Chromaprint", targets: ["Chromaprint"])],
  traits: [
    .trait(name: "FFmpegResampler", description: "Use the LGPL FFmpeg-derived fixed-point resampler."),
    .trait(name: "CoreAudioResampler", description: "Use Apple's Core Audio sample-rate converter."),
    .trait(name: "NoResampler", description: "Require 11,025 Hz PCM and exclude both resamplers."),
    .default(enabledTraits: ["FFmpegResampler"]),
  ],
  targets: [
    .target(name: "Chromaprint", dependencies: [fixedPoint]),
    .target(name: "ChromaprintFixedPointResampler"),
    .testTarget(
      name: "ChromaprintTests", dependencies: ["Chromaprint", fixedPoint],
      resources: [.copy("Fixtures")]),
  ],
  swiftLanguageModes: [.v5]
)
