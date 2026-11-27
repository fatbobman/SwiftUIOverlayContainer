// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "SwiftUIOverlayContainer",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "SwiftUIOverlayContainer", targets: ["SwiftUIOverlayContainer"])],
    targets: [
        .target(
            name: "SwiftUIOverlayContainer",
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("InternalImportsByDefault"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            ]
        ),
        .testTarget(
            name: "SwiftUIOverlayContainerTests",
            dependencies: ["SwiftUIOverlayContainer"]
        ),
        .testTarget(
            name: "SwiftUIOverlayContainerConsumerTests",
            dependencies: ["SwiftUIOverlayContainer"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
