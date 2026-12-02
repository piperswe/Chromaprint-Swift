// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "ChromaprintNative",
  products: [
    .library(name: "ChromaprintFFmpeg", targets: ["ChromaprintFFmpeg"]),
    .library(name: "ChromaprintC", type: .dynamic, targets: ["ChromaprintC", "CExports"]),
    .executable(name: "fpcalc", targets: ["fpcalc"]),
  ],
  dependencies: [.package(name: "Core", path: "..")],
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
  ]
)
