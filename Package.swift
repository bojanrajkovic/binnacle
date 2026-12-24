// swift-tools-version:6.2
import PackageDescription

// This package builds Binnacle, a Kubernetes client for macOS, and the library that its iPhone and
// iPad app links.
//
// Logic lives in library targets with no UI (the `*Kit` targets), so it is testable without a
// window. Each feature's views live in their own `*UI` target. The `Binnacle` executable is the
// shell that wires them together.
let swift6: [SwiftSetting] = [.swiftLanguageMode(.v6)]

let package = Package(
    name: "Binnacle",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        // Everything the iPhone and iPad app in Mobile/ links.
        .library(name: "BinnacleShared", targets: ["KubeKit", "StateKit", "BinnacleUI", "ResourcesUI", "LogsUI", "ShellUI", "ContextsUI"]),
    ],
    dependencies: [
        // Kubeconfig loading, exec credential plugins, API discovery, and watches.
        .package(url: "https://github.com/swiftkube/client.git", from: "0.26.0"),
        // swiftkube hands back the client certificate as NIOSSL types. KubeKit converts them for URLSession.
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.39.1"),
        // Requests tokens from OIDC providers and checks the ID tokens. Only the iPhone and iPad app signs
        // in this way, because the Mac app runs kubelogin.
        .package(url: "https://github.com/openid/AppAuth-iOS.git", from: "3.1.0"),
        // Draws the terminal in the Shell tab. Pinned to the release that Hermes uses.
        .package(url: "https://github.com/Lakr233/libghostty-spm.git", exact: "2.2.2026121401"),
        // Batches log lines, so a log's backlog reaches the view in one update rather than line by line.
        .package(url: "https://github.com/apple/swift-async-algorithms.git", from: "1.1.7"),
    ],
    targets: [
        // Talks to clusters: tables, logs, changes to workloads, and port-forwards.
        .target(
            name: "KubeKit",
            dependencies: [
                .product(name: "SwiftkubeClient", package: "client"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "AppAuthCore", package: "AppAuth-iOS"),
            ],
            swiftSettings: swift6
        ),

        // The models every screen reads: one per window, plus the app-wide port-forwards and settings.
        .target(
            name: "StateKit",
            dependencies: ["KubeKit", .product(name: "AsyncAlgorithms", package: "swift-async-algorithms")],
            swiftSettings: swift6
        ),

        // Shared fonts, metrics, colors, and small views.
        .target(name: "BinnacleUI", dependencies: ["KubeKit"], swiftSettings: swift6),
        // The resource table and the Describe and Events tabs.
        .target(name: "ResourcesUI", dependencies: ["BinnacleUI", "KubeKit", "StateKit"], swiftSettings: swift6),
        // The log viewer.
        .target(name: "LogsUI", dependencies: ["BinnacleUI", "KubeKit", "StateKit"], swiftSettings: swift6),
        // The port-forward list and the sheet that starts one.
        .target(name: "ForwardsUI", dependencies: ["BinnacleUI", "KubeKit", "StateKit"], swiftSettings: swift6),
        // The sheet that copies files to and from a container.
        .target(name: "TransferUI", dependencies: ["BinnacleUI", "KubeKit", "StateKit"], swiftSettings: swift6),
        // The shell in a container.
        .target(
            name: "ShellUI",
            dependencies: ["BinnacleUI", "KubeKit", "StateKit", .product(name: "GhosttyTerminal", package: "libghostty-spm")],
            swiftSettings: swift6
        ),

        // The iPhone app's list of contexts and its kubeconfig import.
        .target(name: "ContextsUI", dependencies: ["BinnacleUI", "KubeKit", "StateKit"], swiftSettings: swift6),

        .executableTarget(
            name: "Binnacle",
            dependencies: ["BinnacleUI", "ResourcesUI", "LogsUI", "ForwardsUI", "TransferUI", "ShellUI", "KubeKit", "StateKit"],
            swiftSettings: swift6
        ),

        .testTarget(name: "KubeKitTests", dependencies: ["KubeKit", .product(name: "AppAuthCore", package: "AppAuth-iOS")], resources: [.copy("Fixtures")]),
        .testTarget(name: "StateKitTests", dependencies: ["StateKit", "KubeKit"]),
        .testTarget(name: "ResourcesUITests", dependencies: ["ResourcesUI", "KubeKit"]),
        // Runs against the local kind cluster. Every test is skipped unless BINNACLE_KIND_KUBECONFIG is set.
        .testTarget(name: "KindTests", dependencies: ["KubeKit"]),
    ]
)
