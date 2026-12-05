// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "QueenCore",
  platforms: [.iOS("17.2"), .macOS(.v13)],
  products: [
    .library(name: "QueenCore", targets: ["QueenCore"])
  ],
  targets: [
    .target(name: "QueenCore"),
    .testTarget(name: "QueenCoreTests", dependencies: ["QueenCore"]),
    // The app's control flow, built here only so it can be tested on Linux.
    // The two files in Sources/QueenPipeline are symbolic links to
    // App/ScanPipeline.swift and App/ClaudeClient.swift, which import nothing
    // but Foundation and QueenCore; the app compiles the same two files into
    // its own target. This target is in no product, so the app's build never
    // builds it.
    .target(name: "QueenPipeline", dependencies: ["QueenCore"]),
    .testTarget(name: "QueenPipelineTests", dependencies: ["QueenPipeline", "QueenCore"]),
  ]
)
