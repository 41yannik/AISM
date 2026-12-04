// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AISessionMonitor",
    defaultLocalization: "de",
    // Compile floor verified by audit on 2026-07-29: macOS 14 builds clean
    // (macOS 13 fails on onChange(of:initial:_:) in OnboardingView).
    // The support claim still follows the oldest macOS version with a real
    // system run: the claim for 14.x activates only after the P5–P7 matrix
    // passes on that OS.
    platforms: [.macOS("14.0")],
    products: [
        .executable(name: "aism", targets: ["AISMCLI"]),
        .executable(name: "aism-relay", targets: ["AISMRelay"]),
        .executable(name: "aism-tracking-lab", targets: ["AISMTrackingLab"]),
        .executable(name: "aism-navigation-lab", targets: ["AISMNavigationLab"]),
        .executable(name: "aism-load-lab", targets: ["AISMLoadLab"]),
    ],
    targets: [
        .target(name: "DomainCore"),
        .target(name: "HookContract", dependencies: ["DomainCore"]),
        .target(name: "LifecycleKit", dependencies: ["DomainCore"]),
        .target(name: "SessionSourceKit", dependencies: ["DomainCore"]),
        .target(name: "OTLPKit", dependencies: ["DomainCore"]),
        .target(name: "Persistence", dependencies: ["DomainCore"]),
        .target(name: "SessionStoreKit", dependencies: ["DomainCore", "Persistence"]),
        .target(name: "RelayKit", dependencies: ["DomainCore", "HookContract"]),
        .target(name: "ServerKit", dependencies: ["HookContract", "SessionStoreKit"]),
        .target(name: "InstallerKit"),
        .target(name: "AccountKit", dependencies: ["DomainCore"]),
        .target(name: "UpdateCheckKit"),
        .target(name: "UIModel", dependencies: ["DomainCore"]),
        .target(name: "ServerHost", dependencies: ["DomainCore", "Persistence", "SessionStoreKit", "ServerKit", "HookContract", "RelayKit", "LifecycleKit", "SessionSourceKit", "OTLPKit"]),
        .target(name: "CorrelationCore", dependencies: ["DomainCore"]),
        .target(name: "AdapterCore", dependencies: ["DomainCore", "CorrelationCore"]),
        .target(name: "AccessibilityKit", dependencies: ["AdapterCore", "DomainCore"]),
        .target(name: "TrackingBenchmark", dependencies: ["DomainCore", "LifecycleKit"]),
        .target(
            name: "NavigationBenchmark",
            dependencies: ["DomainCore", "AdapterCore", "CorrelationCore"]),
        .target(
            name: "LoadHarness",
            dependencies: ["DomainCore", "Persistence", "SessionStoreKit",
                           "CorrelationCore", "AdapterCore", "UIModel"]),
        .target(name: "AppCore", dependencies: ["UIModel", "DomainCore", "Persistence", "SessionStoreKit", "ServerKit", "InstallerKit", "CorrelationCore", "AdapterCore", "SessionSourceKit", "AccountKit"]),
        .target(
            name: "AppKitUI",
            dependencies: ["AppCore", "UIModel", "ServerHost", "DomainCore", "Persistence", "SessionStoreKit", "ServerKit", "InstallerKit", "LifecycleKit", "AdapterCore", "AccessibilityKit", "OTLPKit", "AccountKit", "UpdateCheckKit"],
            resources: [.process("Resources")]),
        .executableTarget(
            name: "AISMCLI",
            dependencies: ["DomainCore", "HookContract", "Persistence", "SessionStoreKit", "RelayKit",
                           "ServerKit", "InstallerKit", "AppKitUI", "ServerHost", "LifecycleKit",
                           "SessionSourceKit", "OTLPKit", "AppCore"]
        ),
        .executableTarget(
            name: "AISMRelay",
            dependencies: ["RelayKit", "HookContract", "SessionSourceKit"]
        ),
        .executableTarget(
            name: "AISMTrackingLab",
            dependencies: ["TrackingBenchmark"]
        ),
        .executableTarget(
            name: "AISMNavigationLab",
            dependencies: ["NavigationBenchmark"]
        ),
        .executableTarget(
            name: "AISMLoadLab",
            dependencies: ["LoadHarness"]
        ),
        .testTarget(name: "DomainCoreTests", dependencies: ["DomainCore"]),
        .testTarget(name: "HookContractTests", dependencies: ["HookContract"]),
        .testTarget(name: "LifecycleKitTests", dependencies: ["LifecycleKit"]),
        .testTarget(name: "SessionSourceKitTests", dependencies: ["SessionSourceKit"]),
        .testTarget(name: "OTLPKitTests", dependencies: ["OTLPKit"]),
        // Frozen schema fixtures are read by path (`#filePath`), not through
        // `Bundle.module`, so they are excluded rather than bundled.
        .testTarget(name: "PersistenceTests", dependencies: ["Persistence"], exclude: ["Fixtures"]),
        .testTarget(name: "SessionStoreKitTests", dependencies: ["SessionStoreKit"]),
        .testTarget(name: "RelayKitTests", dependencies: ["RelayKit", "ServerKit"]),
        .testTarget(name: "ServerKitTests", dependencies: ["ServerKit"]),
        .testTarget(name: "AccountKitTests", dependencies: ["AccountKit", "DomainCore", "UpdateCheckKit"]),
        .testTarget(name: "InstallerKitTests", dependencies: ["InstallerKit", "HookContract"]),
        .testTarget(name: "UpdateCheckKitTests", dependencies: ["UpdateCheckKit"]),
        .testTarget(name: "UIModelTests", dependencies: ["UIModel"]),
        .testTarget(name: "ServerHostTests", dependencies: ["ServerHost", "HookContract", "RelayKit", "SessionSourceKit", "SessionStoreKit"]),
        .testTarget(
            name: "AppCoreTests",
            dependencies: [
                "AppCore", "SessionSourceKit", "SessionStoreKit", "ServerKit",
                "Persistence", "DomainCore", "UIModel", "AccountKit",
            ]),
        .testTarget(name: "AISMCLITests", dependencies: ["DomainCore"]),
        .testTarget(name: "CorrelationCoreTests", dependencies: ["CorrelationCore"]),
        .testTarget(name: "AdapterCoreTests", dependencies: ["AdapterCore"]),
        .testTarget(name: "AccessibilityKitTests", dependencies: ["AccessibilityKit"]),
        .testTarget(name: "TrackingBenchmarkTests", dependencies: ["TrackingBenchmark"]),
        .testTarget(name: "NavigationBenchmarkTests", dependencies: ["NavigationBenchmark"]),
        .testTarget(
            name: "LoadHarnessTests",
            dependencies: ["LoadHarness", "DomainCore", "UIModel"]),
        .testTarget(name: "AppKitUITests", dependencies: ["AppKitUI", "AppCore", "AccountKit", "UpdateCheckKit"]),
    ]
)
