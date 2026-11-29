// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ARPiano",
    platforms: [
        .iOS(.v16)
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
