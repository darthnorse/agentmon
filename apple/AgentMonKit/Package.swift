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
        .package(url: "https://github.com/swiftlang/swift-markdown", exact: "0.9.0"),
        .package(url: "https://github.com/swiftlang/swift-cmark.git", exact: "0.9.0"),
    ],
    targets: [
        .target(name: "AgentMonCore"),
        .target(
            name: "AgentMonUI",
            dependencies: [
                "AgentMonCore", "SwiftTerm", .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
            ]
        ),
        .target(name: "TestSupport", dependencies: ["AgentMonCore"], path: "Tests/TestSupport"),
        .testTarget(name: "AgentMonCoreTests", dependencies: ["AgentMonCore", "TestSupport"]),
        .testTarget(
            name: "AgentMonUITests",
            dependencies: ["AgentMonUI", "AgentMonCore", "SwiftTerm", "TestSupport"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
