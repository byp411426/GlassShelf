// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GlassShelf",
    platforms: [.macOS(.v15)],
    dependencies: [.package(url: "https://github.com/soffes/HotKey.git", exact: "0.2.1")],
    targets: [
        .executableTarget(name: "GlassShelf", dependencies: ["HotKey"])
    ], swiftLanguageModes: [.v5]
)
