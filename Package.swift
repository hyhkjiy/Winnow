// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "Winnow",
  platforms: [
    .macOS(.v14)
  ],
  products: [
    .executable(name: "Winnow", targets: ["Winnow"])
  ],
  targets: [
    .binaryTarget(
      name: "llama",
      url: "https://github.com/ggml-org/llama.cpp/releases/download/b13435/llama-b13435-xcframework.zip",
      checksum: "40214ecb637b019a29fb546d20417989f5a239b3fdfdb4c670238024acffdcd0"
    ),
    .executableTarget(
      name: "Winnow",
      dependencies: ["llama"],
      swiftSettings: [
        .swiftLanguageMode(.v5)
      ]
    ),
    .testTarget(
      name: "WinnowTests",
      dependencies: ["Winnow"],
      swiftSettings: [
        .swiftLanguageMode(.v5)
      ]
    ),
  ]
)
