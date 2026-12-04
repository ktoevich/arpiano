// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ARPiano",
    platforms: [
        .iOS(.v16),
        .macOS(.v12) // lets `swift test` run the pure-logic tests on a Mac / CI
    ],
    products: [
        .library(
            name: "ARPianoLogic",
            targets: ["ARPianoLogic"]
        )
    ],
    targets: [
        .target(
            name: "ARPianoLogic",
            path: "ARPiano/Sources/Logic"
        ),
        .testTarget(
            name: "ARPianoLogicTests",
            dependencies: ["ARPianoLogic"],
            path: "Tests"
        )
    ]
)
