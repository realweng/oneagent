// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OneAgent",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "OneAgentCore", targets: ["OneAgentCore"]),
        .executable(name: "OneAgentApp", targets: ["OneAgentApp"]),
        .executable(name: "OneAgentPerfProbe", targets: ["OneAgentPerfProbe"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.99.7"),
    ],
    targets: [
        .target(
            name: "OneAgentCore",
            resources: [
                .process("Resources"),
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "OneAgentApp",
            dependencies: [
                "OneAgentCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ]
        ),
        .executableTarget(
            name: "OneAgentPerfProbe",
            dependencies: ["OneAgentCore"]
        ),
        .testTarget(
            name: "OneAgentCoreTests",
            dependencies: ["OneAgentCore"]
        ),
    ]
)
