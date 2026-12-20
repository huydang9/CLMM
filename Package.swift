// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DonDep",
    platforms: [.macOS(.v14)],
    dependencies: [
        // In-app updates (Settings › Updates, "Check for Updates…"); see docs/DEVELOPMENT.md "Publishing a release".
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0"),
    ],
    targets: [
        .executableTarget(
            name: "DonDep",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/DonDep",
            // build-app.sh puts Sparkle.framework in Contents/Frameworks.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "DonDepTests", dependencies: ["DonDep"], path: "Tests/DonDepTests"),
    ]
)
