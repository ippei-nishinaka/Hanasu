import Foundation

/// チャットモードで、話した文から用件以外（先頭の呼びかけ・宛先・挨拶、末尾の結び）を外す。LLM は使わない
/// （Apple のモデルは、言い換えを頼むと質問に答えたり、要点に無い数を作ったりした）。
/// 「レビューをよろしくお願いします」のように用件の一部になっている頼みごとは残す（文の頭から結びだけのときに外す）。
/// 「田中さんに確認します」のように「〇〇さんに」は用件のことがあるので外さない（「〇〇さんへ」「〇〇さん宛て」は外す）。
enum ChatReplyCleaner {
    /// 先頭の「田中さん、」「@tanaka 」など。後ろが「、」・空白・改行のときだけ（「田中さんの件」は残す）。
    private static let callOut = try! NSRegularExpression(
        pattern: "^(@[^\\s、,，]+|[^\\s、。,，!?！？\\n]{1,12}(さん|様|さま))([、，,]|\\s)+")
    /// 先頭の宛先「田中さんへ」「田中さん宛て」（「田中さんへの返事」は残す）。
    private static let address = try! NSRegularExpression(
        pattern: "^[^\\s、。,，!?！？\\n]{1,12}(さん|様|さま)(へ(?!の)|宛て?)[、，,]?\\s*")
    /// 先頭の挨拶。
    private static let greeting = try! NSRegularExpression(
        pattern: "^(お疲れ様です|お疲れさまです|おつかれさまです|お疲れ様でした|お疲れさまでした|お世話になっております|お世話になります|こんにちは|おはようございます)[。！!、,，]*\\s*")
    /// 末尾の結び（文の頭から始まるときだけ）。
    private static let closing = try! NSRegularExpression(
        pattern: "(^|(?<=[。！!？?\\n]))\\s*(以上(です)?[、,，。]?\\s*)?((引き続き|何卒|どうぞ|今後とも)[、,，]?)?(よろしく|宜しく)(お願い|おねがい)(いたし|致し|し)ます[。！!]*\\s*$")
    private static let ending = try! NSRegularExpression(
        pattern: "(^|(?<=[。！!？?\\n]))\\s*以上(です)?[。！!]*\\s*$")

    static func clean(_ s: String) -> String {
        let original = s.trimmingCharacters(in: .whitespacesAndNewlines)
        var t = original
        var changed = true
        while changed {
            changed = false
            for re in [callOut, address, greeting] {
                let r = remove(re, from: t)
                if r != t { t = r; changed = true }
            }
        }
        changed = true
        while changed {
            changed = false
            for re in [closing, ending] {
                let r = remove(re, from: t)
                if r != t { t = r; changed = true }
            }
        }
        return t.isEmpty ? original : t
    }

    private static func remove(_ re: NSRegularExpression, from t: String) -> String {
        let ns = t as NSString
        let out = re.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
