import Foundation

// カタカナのチップ(4127)。読みを全部カタカナにした形が変換候補の列に無いときだけ、末尾のひらがなのチップの隣に出す。
// 列にあれば(候補欄に見えていなくても)その位置のままにし、チップは足さない。タップで確定し、追加語彙に入れる。
// iPhone のキーボードと Mac の入力メソッドの両方から使う判定なので、表示や保存には触らない。
public enum KatakanaCandidateChip {
    // 読みの長さの上限(カタカナの名詞の大半が 8 字以内。2026-12-12 ユーザ決定)
    public static let maxReadingLength = 8

    /// 出すカタカナの文字列。出さないときは nil。
    /// - reading: 未確定のかな(ひらがな)。
    /// - candidates: 変換候補の列の全体(候補欄に見えている範囲だけでなく)。
    public static func katakana(forReading reading: String, candidates: [String]) -> String? {
        guard !reading.isEmpty, reading.count <= maxReadingLength,
            reading.unicodeScalars.contains(where: { (0x3041...0x3096).contains($0.value) }) else {
            return nil
        }
        guard let katakana = reading.applyingTransform(.hiraganaToKatakana, reverse: false),
            katakana != reading, !candidates.contains(katakana) else {
            return nil
        }
        return katakana
    }
}
