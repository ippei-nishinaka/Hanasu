// 使い方: WhisperBench <音声ファイル>...
// 端末内の WhisperKit（Whisper large-v3-turbo）で文字起こしし、ファイルごとに「時間(ms)\t文」を出す。
// モデルは ~/Library/Application Support/Kikitori/whisper/ に1回だけダウンロードする。音声もテキストも外には送らない。
import Foundation
import WhisperKit

let model = ProcessInfo.processInfo.environment["WHISPER_MODEL"] ?? "openai_whisper-large-v3-v20240930_turbo"
let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Kikitori/whisper", isDirectory: true)
try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

var t0 = Date()
let pipe = try await WhisperKit(WhisperKitConfig(model: model, downloadBase: base, verbose: false, logLevel: .error,
                                                 prewarm: true, load: true, download: true))
FileHandle.standardError.write("model \(model) ready \(Int(Date().timeIntervalSince(t0) * 1000))ms\n".data(using: .utf8)!)

let options = DecodingOptions(language: "ja", temperature: 0, usePrefillPrompt: true, detectLanguage: false,
                              skipSpecialTokens: true, withoutTimestamps: ProcessInfo.processInfo.environment["WHISPER_TS"] == nil,
                              chunkingStrategy: ProcessInfo.processInfo.environment["WHISPER_VAD"] == "0" ? nil : .vad)
// 1回目は読み込みの影響があるので、最初のファイルで空回しする。
if let first = CommandLine.arguments.dropFirst().first { _ = try await pipe.transcribe(audioPath: first, decodeOptions: options) }
for path in CommandLine.arguments.dropFirst() {
    t0 = Date()
    let results = try await pipe.transcribe(audioPath: path, decodeOptions: options)
    let ms = Int(Date().timeIntervalSince(t0) * 1000)
    let text = results.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    print("\((path as NSString).lastPathComponent)\t\(ms)\t\(text)")
}
