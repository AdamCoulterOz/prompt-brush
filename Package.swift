// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PromptBrush",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "PromptBrush", path: "Sources/PromptBrush")
    ]
)
