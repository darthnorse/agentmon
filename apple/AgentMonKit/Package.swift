// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AgentMonKit",
    platforms: [.iOS("27.0"), .macOS("27.0")],
    products: [
        .library(name: "AgentMonCore", targets: ["AgentMonCore"]),
        .library(name: "AgentMonUI", targets: ["AgentMonUI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.6"),
    ],
    targets: [
        .target(name: "AgentMonCore"),
        .target(name: "AgentMonUI", dependencies: ["AgentMonCore", "SwiftTerm"]),
        .target(name: "TestSupport", dependencies: ["AgentMonCore"], path: "Tests/TestSupport"),
        .testTarget(
            name: "AgentMonCoreTests",
            dependencies: ["AgentMonCore", "SwiftTerm", "TestSupport"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "AgentMonUITests", dependencies: ["AgentMonUI", "AgentMonCore", "SwiftTerm", "TestSupport"]),
    ],
    swiftLanguageModes: [.v6]
)
