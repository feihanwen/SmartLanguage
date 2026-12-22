// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LangFlow",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "LangFlowCore", targets: ["LangFlowCore"]),
        .executable(name: "LangFlow", targets: ["LangFlow"])
    ],
    targets: [
        .target(
            name: "LangFlowCore",
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("NaturalLanguage")
            ]
        ),
        .executableTarget(
            name: "LangFlow",
            dependencies: ["LangFlowCore"],
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("NaturalLanguage")
            ]
        ),
        .testTarget(
            name: "LangFlowCoreTests",
            dependencies: ["LangFlowCore"]
        )
    ]
)
