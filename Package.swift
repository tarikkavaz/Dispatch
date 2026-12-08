// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "Dispatch",
  platforms: [.macOS(.v15)],
  products: [
    // The binary is named after the product. The target is not called "dispatch" because a module of
    // that name would clash with Apple's Dispatch module on a case-insensitive file system.
    .executable(name: "dispatch", targets: ["DispatchCLI"])
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2")
  ],
  targets: [
    .executableTarget(
      name: "DispatchCLI",
      dependencies: [
        "DispatchCore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ]
    ),
    .target(name: "DispatchCore"),
    .testTarget(name: "DispatchCoreTests", dependencies: ["DispatchCore"]),
  ]
)
