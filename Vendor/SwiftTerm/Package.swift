// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "SwiftTerm", platforms: [.macOS(.v27), .iOS(.v27)],
  products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
  targets: [.target(name: "SwiftTerm", path: "Sources/SwiftTerm", exclude: ["Mac/README.md"], swiftSettings: [.swiftLanguageMode(.v5)])])
