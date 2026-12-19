// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kikitori",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "Kikitori",
            dependencies: ["llama"],
            path: "Sources/Kikitori",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        // llama.cpp（.gguf のモデルを端末内で動かす）。公式リリース b12563（2026-11-20）の xcframework。
        // checksum はリリースに載っている sha256。設定の「モデル」で .gguf を選んだときだけ使う。
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b12563/llama-b12563-xcframework.zip",
            checksum: "7405d4e024fa24c517661bc01365a46a25938a77af1cd0591f63528a8a41a009"
        ),
    ]
)
