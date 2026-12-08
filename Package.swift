// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "XynxPixPro",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "XynxPixPro",
            path: "Sources/XynxPixPro"
        )
    ]
)
