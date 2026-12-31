// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Rounds",
    platforms: [.macOS("27.0")],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
    targets: [
        .target(name: "RoundsCore"),
        .executableTarget(name: "rounds-hook", dependencies: ["RoundsCore"]),
        // The looks that the app and House Rules share: the style scale, the Settings page and row, the author line.
        .target(name: "RoundsUI"),
        // House Rules (docs/auto-git): its models and rules, then its menu and window. Rounds shows them when the user turns House Rules on.
        .target(name: "AutoGitCore"),
        .target(name: "AutoGit", dependencies: ["AutoGitCore", "RoundsUI"]),
        .executableTarget(
            name: "Rounds", dependencies: ["RoundsCore", "RoundsUI", "AutoGit", "AutoGitCore", .product(name: "Sparkle", package: "Sparkle")],
            // scripts/bundle.sh puts Sparkle.framework in Contents/Frameworks.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        // Settings in memory for the tests. No product has it.
        .target(name: "TestDefaults", path: "Tests/TestDefaults"),
        .testTarget(name: "RoundsCoreTests", dependencies: ["RoundsCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "RoundsAppTests", dependencies: ["Rounds", "RoundsCore", "RoundsUI", "AutoGit", "AutoGitCore", "TestDefaults"]),
        .testTarget(name: "AutoGitCoreTests", dependencies: ["AutoGitCore", "TestDefaults"]),
    ]
)
