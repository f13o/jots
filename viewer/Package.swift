// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "JotsViewer",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "JotsViewer", targets: ["JotsViewer"])],
    targets: [.executableTarget(name: "JotsViewer", resources: [.process("Resources")])]
)
