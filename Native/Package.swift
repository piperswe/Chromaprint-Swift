// swift-tools-version: 6.1
import PackageDescription

let resamplers: Set<String> = ["FFmpegResampler", "CoreAudioResampler", "NoResampler"]
let resamplerTraits = Set(resamplers.map { Trait(name: $0) })

let package = Package(
  name: "ChromaprintNative",
  products: [
    .library(name: "ChromaprintFFmpeg", targets: ["ChromaprintFFmpeg"]),
    .library(name: "ChromaprintC", type: .dynamic, targets: ["ChromaprintC", "CExports"]),
    .executable(name: "fpcalc", targets: ["fpcalc"]),
  ],
  traits: resamplerTraits.union([.default(enabledTraits: ["FFmpegResampler"])]),
  dependencies: [
    .package(
      name: "Core", path: "..",
      traits: Set(resamplers.map { .trait(name: $0, condition: .when(traits: [$0])) })),
  ],
  targets: [
    .target(name: "CExports", dependencies: [.product(name: "Chromaprint", package: "Core")]),
    .target(name: "ChromaprintC"),
    .systemLibrary(
      name: "CFFmpeg", pkgConfig: "libavformat",
      providers: [
        .brew(["ffmpeg"]),
        .apt(["libavformat-dev", "libavcodec-dev", "libavutil-dev", "libswresample-dev"]),
      ]),
    .target(name: "ChromaprintFFmpeg", dependencies: [.product(name: "Chromaprint", package: "Core"), "CFFmpeg"]),
    .executableTarget(
      name: "fpcalc", dependencies: [.product(name: "Chromaprint", package: "Core"), "ChromaprintFFmpeg", "CFFmpeg"]),
    .testTarget(name: "DecoderTests", dependencies: [.product(name: "Chromaprint", package: "Core"), "ChromaprintFFmpeg"]),
  ],
  swiftLanguageModes: [.v5]
)
