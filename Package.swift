// swift-tools-version:5.9
import PackageDescription

// 仕様: docs/spec/raw-logger.md
// ロジック(待機判定・モード切替・距離計算・書き出し・ログ保存)は UI や OS API に依存しない
// MichifudeCore に置き、Mac 上で `swift test` により検証する。
let package = Package(
    name: "MichifudeCore",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "MichifudeCore", targets: ["MichifudeCore"]),
    ],
    targets: [
        .target(name: "MichifudeCore"),
        .testTarget(name: "MichifudeCoreTests", dependencies: ["MichifudeCore"]),
    ]
)
