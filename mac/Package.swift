// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "R1Presenter",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "r1-relay", targets: ["r1-relay"]),
        .executable(name: "R1Receiver", targets: ["R1Receiver"]),
    ],
    targets: [
        // Message format and tunable values shared by the relay and the receiver (PRD §4.5).
        .target(name: "R1Protocol"),
        // Relay server that runs on the Mac mini (PRD §5 REL-*).
        .target(name: "R1RelayCore", dependencies: ["R1Protocol"]),
        .executableTarget(name: "r1-relay", dependencies: ["R1RelayCore"]),
        // Receiver logic for the presenting Mac (PRD §4.3 MAC-*).
        .target(name: "R1ReceiverCore", dependencies: ["R1Protocol"]),
        .executableTarget(name: "R1Receiver", dependencies: ["R1ReceiverCore"]),
        .testTarget(
            name: "R1PresenterTests",
            dependencies: ["R1Protocol", "R1RelayCore", "R1ReceiverCore"]
        ),
    ]
)
