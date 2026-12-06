// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "InsurancePolicyExtractor",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "InsurancePolicyExtractor",
            targets: ["InsurancePolicyExtractor"]
        )
    ],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "InsurancePolicyExtractor",
            dependencies: [],
            path: "Sources/InsurancePolicyExtractor",
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "InsurancePolicyExtractorTests",
            dependencies: ["InsurancePolicyExtractor"],
            path: "Tests/InsurancePolicyExtractorTests"
        )
    ]
)
