// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "SwiftTerm", platforms: [.macOS(.v26), .iOS(.v26)],
  products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
  targets: [.target(name: "SwiftTerm", path: "Sources/SwiftTerm", exclude: ["Mac/README.md"], swiftSettings: [.swiftLanguageMode(.v5)])])
