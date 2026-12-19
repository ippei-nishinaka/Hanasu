import Foundation

/// 録音1回ぶんの各時刻を記録し、latency.jsonl に1行ずつ書く。
@MainActor
final class LatencyLogger {
    enum Mark: String, CaseIterable {
        case hotkey        // ホットキー押下
        case audioStarted  // マイク取り込み開始
        case firstResult   // 最初の認識結果
        case stop          // 録音停止
        case final         // 認識確定
        case llm           // LLM完了（M3）
        case paste         // 貼り付け（M2）
    }

    private var marks: [Mark: ContinuousClock.Instant] = [:]
    private(set) var lastSummary = "まだ計測していません"

    func begin() { marks = [.hotkey: .now] }

    func mark(_ m: Mark) { if marks[m] == nil { marks[m] = .now } }

    /// 書き出す。各値は録音停止からのミリ秒（hotkey 起点の値は別キー）。
    func commit(mode: String, chars: Int, llm: String = "skipped") {
        func ms(_ from: Mark, _ to: Mark) -> Int? {
            guard let a = marks[from], let b = marks[to] else { return nil }
            let d = b - a
            return Int(Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
        }
        var row: [String: Any] = [
            "time": ISO8601DateFormatter().string(from: Date()),
            "mode": mode,
            "chars": chars,
            "llm": llm,
        ]
        row["hotkey_to_audio_ms"] = ms(.hotkey, .audioStarted)
        row["hotkey_to_first_result_ms"] = ms(.hotkey, .firstResult)
        row["recording_ms"] = ms(.hotkey, .stop)
        row["stop_to_final_ms"] = ms(.stop, .final)
        row["stop_to_llm_ms"] = ms(.stop, .llm)
        row["stop_to_paste_ms"] = ms(.stop, .paste)

        if let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) {
            AppLog.append(line + "\n", to: "latency.jsonl")
        }
        let parts = [("停止→確定", ms(.stop, .final)), ("停止→LLM", ms(.stop, .llm)), ("停止→貼付", ms(.stop, .paste))]
            .compactMap { name, v in v.map { "\(name) \($0)ms" } }
        lastSummary = parts.isEmpty ? "計測値なし" : parts.joined(separator: " / ")
        marks = [:]
    }
}
