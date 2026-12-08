// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ClaudeDesk",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0"),
    ],
    targets: [
        .executableTarget(
            name: "ClaudeDesk",
            dependencies: ["SwiftTerm"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "ClaudeDeskTests",
            dependencies: ["ClaudeDesk"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
