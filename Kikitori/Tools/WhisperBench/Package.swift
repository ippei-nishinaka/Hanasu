// swift-tools-version: 6.0
// Whisper（WhisperKit、端末内）と Apple の認識を比べるための計測ツール。アプリには入れない。
// 2026-12-05 にユーザーが「比較だけ例外」として許可した（オープンウェイトのモデルは原則使わない）。
import PackageDescription

let package = Package(
    name: "WhisperBench",
    platforms: [.macOS("14.0")],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "0.9.0"),
    ],
    targets: [
        .executableTarget(name: "WhisperBench", dependencies: [.product(name: "WhisperKit", package: "WhisperKit")],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
