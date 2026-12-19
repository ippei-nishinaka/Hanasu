import Foundation

/// 画面のテキストから英字語（ファイル名・識別子・略語・英単語）を抜き出す。テストからも使えるよう Foundation だけに依存する。
enum TermExtractor {

    private static let fileRegex = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9_.-])[A-Za-z_][A-Za-z0-9_-]*(?:\\.[A-Za-z0-9_-]+)*\\.[A-Za-z][A-Za-z0-9]{0,7}(?![A-Za-z0-9_])")
    private static let wordRegex = try! NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9]*(?:_[A-Za-z0-9]+)*")
    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "this", "that", "from", "you", "your", "are", "was", "were", "has", "have",
        "not", "but", "can", "will", "all", "any", "its", "our", "out", "into", "than", "then", "there", "these",
        "they", "what", "when", "which", "who", "why", "how", "also", "been", "more", "most", "such", "only",
        "http", "https", "www", "com",
    ]

    /// テキストから英字語を抜き出す。ファイル名・識別子・略語を優先し、多く出る語から上限まで残す。
    static func extract(_ text: String, maxTerms: Int = 600) -> [PhoneticMatcher.Term] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var count: [String: (PhoneticMatcher.Term, Int)] = [:]
        func add(_ s: String, _ kind: PhoneticMatcher.Term.Kind) {
            if var e = count[s] { e.1 += 1; if kind > e.0.kind { e.0.kind = kind }; count[s] = e }
            else { count[s] = (.init(text: s, kind: kind), 1) }
        }
        for m in fileRegex.matches(in: text, range: all) {
            let s = ns.substring(with: m.range)
            let ext = s.split(separator: ".").last.map(String.init) ?? ""
            // バージョン番号や文末の略記（e.g.）、URL のドメインらしいものは除く。
            if s.count < 4 || ext.count > 8 || ["com", "org", "net", "jp", "io", "co", "www"].contains(ext.lowercased()) { continue }
            add(s, .file)
        }
        for m in wordRegex.matches(in: text, range: all) {
            let s = ns.substring(with: m.range)
            guard s.count >= 2, s.count <= 40 else { continue }
            let hasLower = s.contains(where: \.isLowercase), hasUpper = s.contains(where: \.isUppercase)
            let kind: PhoneticMatcher.Term.Kind
            if s.contains("_") {
                kind = .identifier
            } else if hasLower && hasUpper && s.dropFirst().contains(where: \.isUppercase) {
                kind = .identifier  // camelCase, CamelCase, ServiceNow
            } else if hasUpper && !hasLower && s.count >= 2 && s.count <= 6 {
                kind = .acronym      // MUTB, JSON
            } else if s.count >= 3 && s.allSatisfy(\.isLetter) && !stopWords.contains(s.lowercased()) {
                kind = .word
            } else {
                continue
            }
            add(s, kind)
        }
        return count.values
            .sorted { ($0.0.kind, $0.1) > ($1.0.kind, $1.1) }
            .prefix(maxTerms)
            .map(\.0)
    }
}
