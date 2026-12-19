import Foundation
import llama

/// .gguf のモデルを llama.cpp で端末内で動かす（設定の「モデル」で選んだときだけ）。ネットワーク通信はしない。
/// モデルは ~/Library/Application Support/Kikitori/Models/ に置く。中国系のモデルは使わない（ユーザーの方針）。
final class LlamaModel: @unchecked Sendable {
    enum LoadError: Error, CustomStringConvertible {
        case notFound(String), excluded(String), loadFailed, contextFailed
        var description: String {
            switch self {
            case .notFound(let p): "ファイルが無い: \(p)"
            case .excluded(let n): "使わない設定のモデル（\(n)）"
            case .loadFailed: "モデルを読み込めない"
            case .contextFailed: "コンテキストを作れない"
            }
        }
    }

    static var directory: URL { Settings.directory.appendingPathComponent("Models", isDirectory: true) }

    /// 使わないモデル（中国系）。ファイル名とモデルの情報（general.architecture・general.name）で見分ける。
    static let excludedPattern = try! NSRegularExpression(
        pattern: "qwen|deepseek|chatglm|glm-?\\d|\\bglm\\b|baichuan|internlm|minicpm|\\byi[-_ ]|kimi|moonshot|hunyuan|ernie|sensevoice|step-?\\d|doubao|seed-oss",
        options: [.caseInsensitive])
    static func isExcluded(_ name: String) -> Bool {
        excludedPattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    /// Models フォルダの .gguf（名前順）。分割ファイルの2つ目以降と、画像用の mmproj は除く。
    static func available() -> [String] {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.lowercased().hasSuffix(".gguf") && !$0.lowercased().contains("mmproj")
            && $0.range(of: "-0000[2-9]-of-", options: .regularExpression) == nil }
            .sorted()
    }

    let name: String
    /// 直前の依頼で、読み直さずに使ったトークン数（調べ用）。
    private(set) var lastReused = 0
    private var templateApplied = true
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer
    private let template: String?
    private let lock = NSLock()
    /// 今 KV キャッシュに入っているトークン。次の依頼と先頭が同じ部分（清書の指示文）は読み直さずに使う。
    private var cached: [llama_token] = []
    /// gpt-oss 系（OpenAI の harmony 形式）か。答える前の「考える」部分を空にして、すぐ答えを書かせる。
    private var isHarmony: Bool { template?.contains("<|channel|>") ?? false }

    init(file: String) throws {
        let url = Self.directory.appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: url.path) else { throw LoadError.notFound(url.path) }
        if Self.isExcluded(file) { throw LoadError.excluded(file) }
        Self.initBackend
        var mp = llama_model_default_params()
        mp.n_gpu_layers = 999  // Metal にすべて載せる
        guard let m = llama_model_load_from_file(url.path, mp) else { throw LoadError.loadFailed }
        for key in ["general.architecture", "general.name", "general.basename"] {
            if let v = Self.meta(m, key), Self.isExcluded(v) { llama_model_free(m); throw LoadError.excluded(v) }
        }
        var cp = llama_context_default_params()
        // 清書は指示文 約250＋答え 最大512トークンなので 1024 で足りる。4096 だとアプリのメモリが約1.06GB、
        // 1024 だと約0.4GB（速さは同じ）。メール返信モード（M4）で長いメールを読むときは、別に大きくする。
        cp.n_ctx = 1024
        cp.n_batch = 1024
        cp.n_ubatch = 512
        guard let c = llama_init_from_model(m, cp) else { llama_model_free(m); throw LoadError.contextFailed }
        model = m
        context = c
        vocab = llama_model_get_vocab(m)
        template = llama_model_chat_template(m, nil).map { String(validatingCString: $0) ?? "" }
        name = file
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    private static let initBackend: Void = {
        llama_log_set({ _, _, _ in }, nil)  // llama.cpp のログは出さない
        llama_backend_init()
    }()

    private static func meta(_ m: OpaquePointer, _ key: String) -> String? {
        var buf = [CChar](repeating: 0, count: 256)
        let n = llama_model_meta_val_str(m, key, &buf, buf.count)
        return n > 0 ? String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }

    /// 1回の依頼を生成する（greedy、履歴は持ち越さない）。途中で Task が取り消されたら止める。
    func generate(system: String, user: String, maxTokens: Int = 512) throws -> String {
        lock.lock(); defer { lock.unlock() }
        let memory = llama_get_memory(context)

        var prompt = applyTemplate(system: system, user: user)
        if isHarmony { prompt += "<|channel|>analysis<|message|><|end|><|start|>assistant<|channel|>final<|message|>" }
        let tokens = tokenize(prompt)
        guard !tokens.isEmpty else { return "" }
        // 先頭が前回と同じ部分（指示文）は KV キャッシュに残し、違うところから後ろだけ読む。
        var keep = 0
        while keep < min(cached.count, tokens.count - 1), cached[keep] == tokens[keep] { keep += 1 }
        if keep == 0 || !llama_memory_seq_rm(memory, 0, Int32(keep), -1) {
            llama_memory_clear(memory, true)
            keep = 0
        }
        let rc = Self.process(context, tokens[keep...], from: Int32(keep))
        guard rc == 0 else { llama_memory_clear(memory, true); cached = []; throw LoadError.contextFailed }
        var nextPos = Int32(tokens.count)
        cached = tokens
        lastReused = keep

        let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
        defer { llama_sampler_free(sampler) }

        var bytes: [UInt8] = []
        let t0 = ContinuousClock.now
        var produced = 0
        defer {
            let ms = (ContinuousClock.now - t0) / .milliseconds(1)
            AppLog.write("gguf 生成 入力 \(tokens.count)トークン（使い回し \(keep)） 出力 \(produced)トークン \(Int(ms))ms\(templateApplied ? "" : " テンプレートなし")")
        }
        for _ in 0..<maxTokens {
            if Task.isCancelled { throw CancellationError() }
            let tok = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, tok) { break }
            bytes += piece(tok)
            produced += 1
            let r = Self.process(context, [tok][...], from: nextPos)
            guard r == 0 else { break }
            nextPos += 1
            cached.append(tok)
        }
        var out = String(decoding: bytes, as: UTF8.self)
        // 考える部分が出てしまった場合に備えて、答えの部分だけを残す。
        if let r = out.range(of: "final<|message|>", options: .backwards) { out = String(out[r.upperBound...]) }
        return out
    }

    /// 長い入力（メール返信モード）：そのときだけ大きい作業領域（コンテキスト）を作って生成し、終わったら捨てる
    /// （普段の作業領域は清書用に 1024 トークンに絞ってあり、メモリを使わないため）。onText に途中の文を渡す。
    func generateLong(system: String, user: String, maxTokens: Int = 800, onText: ((String) -> Void)? = nil) throws -> String {
        lock.lock(); defer { lock.unlock() }
        var prompt = applyTemplate(system: system, user: user)
        if isHarmony { prompt += "<|channel|>analysis<|message|><|end|><|start|>assistant<|channel|>final<|message|>" }
        var tokens = tokenize(prompt)
        guard !tokens.isEmpty else { return "" }
        var cp = llama_context_default_params()
        cp.n_ctx = UInt32(min(8192, tokens.count + maxTokens + 64))
        cp.n_batch = 1024
        cp.n_ubatch = 512
        guard let ctx = llama_init_from_model(model, cp) else { throw LoadError.contextFailed }
        defer { llama_free(ctx) }
        // 入力を n_batch ずつ読む。
        var pos = 0
        while pos < tokens.count {
            let n = min(1024, tokens.count - pos)
            let rc = Self.process(ctx, tokens[pos..<(pos + n)], from: Int32(pos))
            guard rc == 0 else { throw LoadError.contextFailed }
            pos += n
        }
        _ = tokens  // 読み終えた
        tokens = []
        let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
        defer { llama_sampler_free(sampler) }
        var bytes: [UInt8] = []
        let t0 = ContinuousClock.now
        var produced = 0
        defer {
            let ms = (ContinuousClock.now - t0) / .milliseconds(1)
            AppLog.write("gguf 生成（長文） 入力 \(pos)トークン 出力 \(produced)トークン \(Int(ms))ms")
        }
        for _ in 0..<maxTokens {
            if Task.isCancelled { throw CancellationError() }
            let tok = llama_sampler_sample(sampler, ctx, -1)
            if llama_vocab_is_eog(vocab, tok) { break }
            bytes += piece(tok)
            produced += 1
            if produced % 4 == 0, let onText { onText(String(decoding: bytes, as: UTF8.self)) }
            guard Self.process(ctx, [tok][...], from: Int32(pos)) == 0 else { break }
            pos += 1
        }
        var out = String(decoding: bytes, as: UTF8.self)
        if let r = out.range(of: "final<|message|>", options: .backwards) { out = String(out[r.upperBound...]) }
        return out
    }

    /// トークンを位置 from から順に読む（llama.cpp の新しい書き方：llama_batch_ext と llama_process）。
    /// 最後のトークンだけ出力（次のトークンの予測）を取る。戻り値は llama_process と同じ（0 が成功）。
    private static func process(_ ctx: OpaquePointer, _ tokens: ArraySlice<llama_token>, from start: Int32) -> Int32 {
        guard !tokens.isEmpty, let batch = llama_batch_ext_init(ctx) else { return -1 }
        defer { llama_batch_ext_free(batch) }
        var pos = start
        for (k, t) in tokens.enumerated() {
            let idx = llama_batch_ext_add_token(batch, 0, t)
            guard idx >= 0 else { return idx }
            _ = llama_batch_ext_set_pos(batch, idx, &pos)
            _ = llama_batch_ext_set_output_logits(batch, idx, k == tokens.count - 1)
            pos += 1
        }
        return llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch)
    }

    private func applyTemplate(system: String, user: String) -> String {
        // Gemma 4 の書式は llama.cpp の組み込みの一覧に無いので、モデルのテンプレートと同じ形を自分で組む
        // （考える部分は空にして、すぐ答えを書かせる）。先頭の BOS は tokenize が付ける。
        if template?.contains("<|turn>") ?? false {
            templateApplied = true
            return "<|turn>system\n\(system.trimmingCharacters(in: .whitespacesAndNewlines))<turn|>\n<|turn>user\n\(user)<turn|>\n<|turn>model\n<|channel>thought\n<channel|>"
        }
        let roles = [strdup("system"), strdup("user")]
        let contents = [strdup(system), strdup(user)]
        defer { (roles + contents).forEach { free($0) } }
        var msgs = [llama_chat_message(role: roles[0], content: contents[0]),
                    llama_chat_message(role: roles[1], content: contents[1])]
        var buf = [CChar](repeating: 0, count: (system.utf8.count + user.utf8.count) * 2 + 512)
        var len = llama_chat_apply_template(template, &msgs, 2, true, &buf, Int32(buf.count))
        if len > buf.count {
            buf = [CChar](repeating: 0, count: Int(len) + 1)
            len = llama_chat_apply_template(template, &msgs, 2, true, &buf, Int32(buf.count))
        }
        // テンプレートが使えないモデルは、素朴な形にする。
        templateApplied = len > 0
        guard len > 0 else { return "\(system)\n\n入力: \(user)\n出力:" }
        return String(decoding: buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private func tokenize(_ text: String) -> [llama_token] {
        let count = Int32(text.utf8.count) + 16
        var tokens = [llama_token](repeating: 0, count: Int(count))
        let n = llama_tokenize(vocab, text, Int32(text.utf8.count), &tokens, count, true, true)
        return n > 0 ? Array(tokens.prefix(Int(n))) : []
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        var buf = [CChar](repeating: 0, count: 64)
        let n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        guard n > 0 else { return [] }
        return buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }
    }
}
