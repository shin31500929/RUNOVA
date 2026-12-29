// swift-tools-version: 6.0
import PackageDescription

// 画面やセンサーに依存しない記録処理。iPhone と Watch で共有し、Mac 上でもテストできる。
let package = Package(
    name: "RunCore",
    platforms: [.iOS(.v18), .watchOS(.v11), .macOS(.v15)],
    products: [.library(name: "RunCore", targets: ["RunCore"])],
    targets: [
        .target(name: "RunCore"),
        .testTarget(name: "RunCoreTests", dependencies: ["RunCore"]),
    ]
)
