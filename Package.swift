// swift-tools-version: 5.9
import PackageDescription

// ONNX Runtime is vendored under Vendor/onnxruntime (official macOS arm64 build,
// v1.32.0, MIT — see Vendor/onnxruntime/LICENSE). ORTShim is a thin C++ wrapper
// exposing a pure-C surface so the Swift side never imports the C++ API.
let ortInclude = "../../Vendor/onnxruntime/include"

let package = Package(
    name: "XynxPixPro",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "ORTShim",
            path: "Sources/ORTShim",
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath(ortInclude),
                .unsafeFlags(["-std=c++17"]),
            ]
        ),
        .executableTarget(
            name: "XynxPixPro",
            dependencies: ["ORTShim"],
            path: "Sources/XynxPixPro",
            linkerSettings: [
                .unsafeFlags([
                    "-L", "Vendor/onnxruntime/lib", "-lonnxruntime",
                    // dev: .build/debug/XynxPixPro → repo root is two up
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../../Vendor/onnxruntime/lib",
                    // dev: .build/debug is a symlink, so dyld resolves
                    // @executable_path to .build/<triple>/debug → three up
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../../../Vendor/onnxruntime/lib",
                    // .app bundle: dylib copied into Contents/Frameworks
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                ]),
            ]
        ),
    ]
)
