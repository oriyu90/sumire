// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "sumire",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "sumire", targets: ["sumire"])
    ],
    targets: [
        .executableTarget(
            name: "sumire",
            path: "Sources",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "SumireTests",
            dependencies: ["sumire"],
            path: "Tests/SumireTests"
        )
    ]
)
