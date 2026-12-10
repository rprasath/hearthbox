// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Hearthbox",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Hearthbox", targets: ["Organizer"])
    ],
    targets: [
        // Pure logic: file index, fingerprints, scanning. No UI, easy to test.
        .target(
            name: "OrganizerCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // SwiftUI app: folder picker, photo grid, viewer.
        .executableTarget(
            name: "Organizer",
            dependencies: ["OrganizerCore"]
        ),
        .testTarget(
            name: "OrganizerCoreTests",
            dependencies: ["OrganizerCore"]
        )
    ]
)
