// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PadInputKit",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [
        .library(name: "PadInputKit", targets: ["PadInputKit"]),
        .executable(name: "padprobe", targets: ["padprobe"]),
    ],
    targets: [
        .target(name: "PadInputKit"),
        .executableTarget(name: "padprobe", dependencies: ["PadInputKit"]),
        .testTarget(name: "PadInputKitTests", dependencies: ["PadInputKit"]),
    ],
    swiftLanguageModes: [.v5]
)
