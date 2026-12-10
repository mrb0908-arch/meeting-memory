// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MeetingMemoryKit",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "MeetingMemoryKit", targets: ["MeetingMemoryKit"]),
    ],
    targets: [
        .target(
            name: "MeetingMemoryKit",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "MeetingMemoryKitTests",
            dependencies: ["MeetingMemoryKit"]
        ),
    ]
)
