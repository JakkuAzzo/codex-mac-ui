// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AppScopeMCP",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "app-scope-mcp", targets: ["AppScopeMCP"])
    ],
    targets: [
        .executableTarget(
            name: "AppScopeMCP",
            path: "Sources/AppScopeMCP"
        )
    ]
)
