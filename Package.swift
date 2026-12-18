// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MAMPMediaSetup",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation", exact: "0.9.21")
    ],
    targets: [
        .executableTarget(name: "MAMPMediaSetup", dependencies: [.product(name: "Sparkle", package: "Sparkle"), .product(name: "ZIPFoundation", package: "ZIPFoundation")], resources: [.copy("Resources")]),
        .testTarget(name: "MAMPMediaSetupTests", dependencies: ["MAMPMediaSetup"])
    ]
)
