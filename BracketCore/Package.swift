// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BracketCore",
    defaultLocalization: "en",
    platforms: [.macOS("27.0"), .iOS("27.0"), .visionOS("27.0")],
    products: [
        .library(name: "BracketCore", targets: ["BracketCore"])
    ],
    dependencies: [
        // Before 1.0, a minor release can break its API, so only patches are picked up.
        .package(url: "https://github.com/ajevans99/swift-json-schema", .upToNextMinor(from: "0.16.0")),
        // JSONValue keeps objects in an OrderedDictionary.
        .package(url: "https://github.com/apple/swift-collections", from: "1.1.0"),
    ],
    targets: [
        .target(
            name: "BracketCore",
            dependencies: [
                .product(name: "OrderedJSON", package: "swift-json-schema"),
                .product(name: "JSONSchema", package: "swift-json-schema"),
                .product(name: "OrderedCollections", package: "swift-collections"),
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "BracketCoreTests",
            dependencies: [
                "BracketCore",
                .product(name: "OrderedJSON", package: "swift-json-schema"),
            ]
        ),
        // Times the engine on generated documents: `swift run -c release bracket-bench 100`.
        .executableTarget(
            name: "bracket-bench",
            dependencies: ["BracketCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
