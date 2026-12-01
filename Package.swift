// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MAMPMediaSetup",
    platforms: [.macOS("26.0")],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
    targets: [
        .executableTarget(name: "MAMPMediaSetup", dependencies: [.product(name: "Sparkle", package: "Sparkle")], resources: [.copy("Resources")])
    ]
)
