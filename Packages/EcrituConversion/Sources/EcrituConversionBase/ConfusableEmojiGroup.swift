import Foundation

// ふつうの文字や記号に紛れ込みやすい絵文字のグループ(C.1、4135。ユーザ指定)。
// 抑制すると、読みからの変換候補にも、絵文字の一覧(絵文字の面)にも出さない。
// 異体字セレクタ 16(U+FE0F)の付かない形(▶ © ✖ など)は ふつうの記号なので抑制しない。
// iPhone のキーボードと Mac の入力メソッドの両方から使う表なので、表示や保存には触らない。
public enum ConfusableEmojiGroup: String, CaseIterable, Sendable {
    // 記号に似た絵文字(➕ ❗ ©️ ⭕ ▪️ 〰️ など)
    case lookalikeSymbols
    // 文字・数字・矢印のボタンの絵文字(🅰️ 1️⃣ 🆗 🈁 ⬆️ ▶️ など)
    case buttonCharacters

    public var emojis: [String] {
        switch self {
        case .lookalikeSymbols:
            return [
                "➕", "➖", "➗", "✖️", "🟰",
                "▪️", "▫️", "◾", "◽", "◼️", "◻️", "⬛", "⬜",
                "〰️", "➰", "➿", "〽️",
                "©️", "®️", "™️",
                "⭕", "❌", "✔️", "☑️", "❎",
                "❗", "❓", "❕", "❔", "‼️", "⁉️",
                "✳️", "✴️", "❇️",
            ]
        case .buttonCharacters:
            return [
                "▶️", "◀️", "🔼", "🔽",
                "⏩", "⏪", "⏫", "⏬", "⏭️", "⏮️", "⏯️", "⏸️", "⏹️", "⏺️", "⏏️",
                "ℹ️", "Ⓜ️", "🅿️",
                "🅰️", "🅱️", "🆎", "🅾️",
                "🆑", "🆒", "🆓", "🆔", "🆕", "🆖", "🆗", "🆘", "🆙", "🆚",
                "0️⃣", "1️⃣", "2️⃣", "3️⃣", "4️⃣", "5️⃣", "6️⃣", "7️⃣", "8️⃣", "9️⃣", "🔟", "#️⃣", "*️⃣",
                "🔠", "🔡", "🔢", "🔣", "🔤",
                "㊗️", "㊙️",
                "🈁", "🈂️",
                "🈚", "🈶", "🈯", "🈳", "🈵", "🈴", "🈹", "🉐", "🉑", "🈸", "🈺", "🈷️", "🈲",
                "⬆️", "⬇️", "⬅️", "➡️", "↗️", "↘️", "↙️", "↖️", "↕️", "↔️",
                "⤴️", "⤵️", "↩️", "↪️", "🔄", "🔃", "🔀", "🔁", "🔂",
            ]
        }
    }

    // 抑制するグループの絵文字の集合。肌の色の修飾は付かない字ばかりなので、表のままの文字列で引く。
    // 同じ字に U+FE0F が付かない形で並んでいる表(絵文字の一覧の一部)にも当たるよう、付けた形も足す。
    public static func suppressedEmojis(for groups: Set<ConfusableEmojiGroup>) -> Set<String> {
        var result = Set<String>()
        for group in groups {
            for emoji in group.emojis {
                result.insert(emoji)
                if !emoji.unicodeScalars.contains(where: { $0.value == 0xFE0F }),
                    emoji.unicodeScalars.count == 1 {
                    result.insert(emoji + "\u{FE0F}")
                }
            }
        }
        return result
    }
}
