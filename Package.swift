// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "Chromaprint",
  products: [.library(name: "Chromaprint", targets: ["Chromaprint"])],
  targets: [
    .target(name: "Chromaprint"),
    .testTarget(name: "ChromaprintTests", dependencies: ["Chromaprint"], resources: [.copy("Fixtures")])
  ]
)
