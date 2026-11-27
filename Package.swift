// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WifiAdmin",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "WifiAdmin", path: "Sources/WifiAdmin")
    ]
)
