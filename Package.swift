// swift-tools-version: 6.4

import CompilerPluginSupport
import PackageDescription

let package = Package(
    name: "EffectSwift",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "EffectSwiftCore", targets: ["EffectSwiftCore"]),
        .library(name: "EffectSwiftPipe", targets: ["EffectSwiftPipe"]),
        .library(name: "EffectSwift", targets: ["EffectSwift"]),
        .library(name: "EffectSwiftTesting", targets: ["EffectSwiftTesting"]),
        .library(name: "EffectSwiftTCA", targets: ["EffectSwiftTCA"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2"),
        .package(url: "https://github.com/apple/swift-async-algorithms", from: "1.1.7"),
        .package(url: "https://github.com/apple/swift-collections", from: "1.7.8"),
        .package(url: "https://github.com/pointfreeco/swift-composable-architecture", from: "1.27.0"),
        .package(url: "https://github.com/pointfreeco/swift-macro-testing", from: "0.7.0"),
        .package(url: "https://github.com/swiftlang/swift-syntax", from: "604.0.0"),
    ],
    targets: [
        .target(name: "EffectSwiftMacroCore", dependencies: [
            .product(name: "SwiftDiagnostics", package: "swift-syntax"),
            .product(name: "SwiftSyntax", package: "swift-syntax"),
            .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
            .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
        ]),
        .macro(name: "EffectSwiftMacros", dependencies: [
            "EffectSwiftMacroCore",
            .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
            .product(name: "SwiftSyntax", package: "swift-syntax"),
            .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
        ]),
        .target(name: "EffectSwiftCore", dependencies: [
            "EffectSwiftMacros",
        ]),
        .target(name: "EffectSwiftPipe", dependencies: [
            "EffectSwiftCore",
            "EffectSwiftMacros",
            .product(name: "DequeModule", package: "swift-collections"),
        ]),
        .target(name: "EffectSwift", dependencies: ["EffectSwiftCore", "EffectSwiftPipe"]),
        .target(name: "EffectSwiftTesting", dependencies: ["EffectSwift"]),
        .target(name: "EffectSwiftTCA", dependencies: [
            "EffectSwift",
            .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
        ]),
        .target(name: "CIndexStore"),
        .target(name: "EffectSwiftLintCore", dependencies: [
            .target(name: "CIndexStore", condition: .when(platforms: [.macOS])),
            .product(name: "SwiftParser", package: "swift-syntax", condition: .when(platforms: [.macOS])),
            .product(name: "SwiftSyntax", package: "swift-syntax", condition: .when(platforms: [.macOS])),
        ]),
        .executableTarget(name: "effect-lint", dependencies: [
            "EffectSwiftLintCore",
            .product(name: "ArgumentParser", package: "swift-argument-parser", condition: .when(platforms: [.macOS])),
        ]),
        .testTarget(name: "EffectSwiftCoreTests", dependencies: ["EffectSwiftCore"]),
        .testTarget(name: "EffectSwiftPipeTests", dependencies: [
            "EffectSwift",
            .product(name: "AsyncAlgorithms", package: "swift-async-algorithms"),
        ]),
        .testTarget(name: "EffectSwiftMacroTests", dependencies: [
            "EffectSwiftMacroCore",
            "EffectSwiftCore",
            "EffectSwiftPipe",
            "EffectSwift",
            .product(name: "MacroTesting", package: "swift-macro-testing"),
        ]),
        .testTarget(name: "EffectSwiftTests", dependencies: ["EffectSwift", "EffectSwiftTesting"]),
        .testTarget(name: "EffectSwiftTestingTests", dependencies: [
            "EffectSwift",
            "EffectSwiftTesting",
            .product(name: "AsyncAlgorithms", package: "swift-async-algorithms"),
        ]),
        .testTarget(name: "EffectSwiftTCATests", dependencies: ["EffectSwift", "EffectSwiftTCA", "EffectSwiftTesting",
                                                                .product(
                                                                    name: "ComposableArchitecture",
                                                                    package: "swift-composable-architecture"
                                                                )]),
        .testTarget(name: "EffectSwiftLintTests", dependencies: ["EffectSwiftLintCore", "effect-lint"]),
    ]
)
