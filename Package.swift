// swift-tools-version:6.2
import PackageDescription

// Binnacle: a Kubernetes client for macOS.
//
// Logic lives in library targets with no UI (the `*Kit` targets), so it is testable without a
// window. Each feature's views live in their own `*UI` target. The `Binnacle` executable is the
// shell that wires them together.
let swift6: [SwiftSetting] = [.swiftLanguageMode(.v6)]

let package = Package(
    name: "Binnacle",
    platforms: [.macOS(.v26), .iOS(.v26)],
    targets: [
        .executableTarget(name: "Binnacle", swiftSettings: swift6),
    ]
)
