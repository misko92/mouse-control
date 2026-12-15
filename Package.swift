// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MouseControl",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "MouseControl",
            path: "Sources/MouseControl"
        )
    ]
)
