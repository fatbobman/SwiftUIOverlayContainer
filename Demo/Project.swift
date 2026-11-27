import ProjectDescription

let app = "OverlayDemo"
let uiTests = "OverlayDemoUITests"
let bundleID = "com.fatbobman.SwiftUIOverlayContainerDemo"
let deploymentTargets: DeploymentTargets = .multiplatform(iOS: "17.0", macOS: "14.0")

let project = Project(
    name: app,
    packages: [.local(path: "..")],
    settings: .settings(base: ["SWIFT_VERSION": "6.0"]),
    targets: [
        .target(
            name: app,
            destinations: [.iPhone, .iPad, .mac],
            product: .app,
            bundleId: bundleID,
            deploymentTargets: deploymentTargets,
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "Overlay Container",
                "NSPrincipalClass": "NSApplication",
                "UIApplicationSceneManifest": ["UIApplicationSupportsMultipleScenes": true],
                "UILaunchScreen": [:],
            ]),
            sources: ["Sources/**"],
            dependencies: [.package(product: "SwiftUIOverlayContainer")]
        ),
        .target(
            name: uiTests,
            destinations: [.iPhone, .iPad, .mac],
            product: .uiTests,
            bundleId: bundleID + ".uitests",
            deploymentTargets: deploymentTargets,
            infoPlist: .default,
            sources: ["UITests/**"],
            dependencies: [.target(name: app)]
        ),
    ],
    schemes: [
        .scheme(
            name: app, shared: true,
            buildAction: .buildAction(targets: [.target(app)]),
            testAction: .targets([.testableTarget(target: .target(uiTests))]))
    ]
)
