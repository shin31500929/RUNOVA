// swift-tools-version: 6.0
import PackageDescription

// 画面やセンサーに依存しない処理。iPhone と Watch で共有し、Mac 上でもテストできる。
let package = Package(
    name: "RunCore",
    platforms: [.iOS(.v18), .watchOS(.v11), .macOS(.v15)],
    products: [
        .library(name: "RunCore", targets: ["RunCore"]), // 記録、距離、スコア
        .library(name: "RunAPI", targets: ["RunAPI"]), // サーバーとの通信（iPhone だけが使う）
    ],
    targets: [
        .target(name: "RunCore"),
        .target(name: "RunAPI", dependencies: ["RunCore"]),
        .testTarget(name: "RunCoreTests", dependencies: ["RunCore"]),
        .testTarget(name: "RunAPITests", dependencies: ["RunAPI"]),
    ]
)
