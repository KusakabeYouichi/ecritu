import Foundation

/// ローマ字をかなに組み立てる。text はかな(規則に当たらなかったラテン文字が混ざり得る)、pending は打ちかけのローマ字(常に末尾。小文字)。
/// Shift で打った字(大文字)を含む音はカタカナにする(KIMONO → キモノ。未確定にカタカナで打った部分は、変換でもカタカナのまま 1 語になる)
struct RomajiComposer {
    private(set) var text = ""
    private(set) var pending = ""
    /// pending の字ごとに、Shift で打ったか
    private var pendingShifted: [Bool] = []
    /// text を、できた区切り(1 つの音か 1 字)ごとに、それを作った打鍵と組にしたもの。つなぐと text になる。
    /// 削除や確定で区切りの途中まで消えたときは、残りの打鍵が分からないので、残りの文字そのものを打鍵とみなす
    private var chunks: [(text: String, typed: String)] = []

    var isEmpty: Bool { text.isEmpty && pending.isEmpty }

    /// 打ったとおりの字(Shift で打った字は大文字)。⌃; の表示に使う
    var typedText: String {
        chunks.map(\.typed).joined() + displayedPending
    }

    /// 表示する打ちかけ(Shift で打った字は大文字のまま)
    var displayedPending: String {
        String(zip(pending, pendingShifted).map { $0.1 ? Character($0.0.uppercased()) : $0.0 })
    }

    /// 変換できる = text が空でなく、ASCII を 1 字も含まない
    var isConvertible: Bool {
        !text.isEmpty && !text.unicodeScalars.contains { $0.isASCII }
    }

    /// 直前の入力で記号の綴り(zh など)が完成したとき、その記号を 1 回だけ返す。記号は読みに入れず、呼び出し側がそのまま確定する
    mutating func takeEmittedSymbol() -> String? {
        defer { emittedSymbol = nil }
        return emittedSymbol
    }

    private var emittedSymbol: String?

    /// typed は打った字。大文字(Shift)なら小文字として綴りを引き、できた音をカタカナにする。
    /// 1 つの音の綴り(kya など)のどれかの字が大文字なら、その音をカタカナにする
    mutating func input(_ typed: Character) {
        let character = Character(typed.lowercased())
        let shifted = typed != character
        let joined = pending + String(character)
        let joinedShifted = shifted || pendingShifted.contains(true)
        if let symbol = Self.symbolTable[joined] {
            emittedSymbol = symbol
            clearPending()
            return
        }
        if let kana = Self.table[joined] {
            append(Self.kana(kana, shifted: joinedShifted), typed: displayedPending + String(typed))
            clearPending()
            return
        }
        if Self.prefixes.contains(joined) {
            pending = joined
            pendingShifted.append(shifted)
            return
        }
        if pending == "n" {
            append(Self.kana("ん", shifted: pendingShifted[0]), typed: displayedPending)
            clearPending()
            input(typed)
            return
        }
        if pending.count == 1, pending == String(character), Self.isConsonant(character) {
            append(Self.kana("っ", shifted: joinedShifted), typed: displayedPending)
            pending = String(character)
            pendingShifted = [shifted]
            return
        }
        guard !pending.isEmpty else {
            append(String(typed), typed: String(typed))
            return
        }
        // pending の先頭 1 字をラテン文字のまま移し、残り + 入力を処理し直す(打ったときの大文字・小文字のまま)
        let pendingTyped = Array(displayedPending)
        append(String(pendingTyped[0]), typed: String(pendingTyped[0]))
        clearPending()
        for next in pendingTyped.dropFirst() + [typed] {
            input(next)
        }
    }

    /// 1 字削除: pending があれば末尾 1 字、無ければ text の末尾 1 文字
    mutating func deleteBackward() {
        if !pending.isEmpty {
            pending.removeLast()
            pendingShifted.removeLast()
        } else if !text.isEmpty {
            text.removeLast()
            var last = chunks.removeLast()
            last.text.removeLast()
            if !last.text.isEmpty {
                chunks.append((last.text, last.text))
            }
        }
    }

    /// 末尾の n の確定: pending が n ちょうどなら ん にする。ほかの pending は残す
    mutating func flush() {
        if pending == "n" {
            append(Self.kana("ん", shifted: pendingShifted[0]), typed: displayedPending)
            clearPending()
        }
    }

    private mutating func append(_ produced: String, typed: String) {
        text += produced
        chunks.append((produced, typed))
    }

    /// 打ちかけのローマ字を捨てる。text は変えない
    mutating func discardPending() {
        clearPending()
    }

    private mutating func clearPending() {
        pending = ""
        pendingShifted = []
    }

    private static func kana(_ kana: String, shifted: Bool) -> String {
        shifted ? katakana(from: kana) : kana
    }

    /// text を書き換える(⌃K・⌃J で変えた表記のまま続けて打つとき)。transform は 1 字を 1 字に置き換えるもの。pending と打鍵は変えない
    mutating func transformText(_ transform: (String) -> String) {
        chunks = chunks.map { (transform($0.text), $0.typed) }
        text = chunks.map(\.text).joined()
    }

    /// text の先頭 count 文字を取り除く(確定した分)
    mutating func removePrefix(_ count: Int) {
        text = String(text.dropFirst(count))
        var remaining = count
        while remaining > 0, let first = chunks.first {
            if first.text.count <= remaining {
                remaining -= first.text.count
                chunks.removeFirst()
            } else {
                let rest = String(first.text.dropFirst(remaining))
                chunks[0] = (rest, rest)
                remaining = 0
            }
        }
    }

    private static func isConsonant(_ character: Character) -> Bool {
        guard let ascii = character.asciiValue, character.isLetter else { return false }
        return !"aiueon".utf8.contains(ascii)
    }

    /// キー→かな。ヘボン式と訓令式の両方、小書き(x / l 接頭)、外来音
    static let table: [String: String] = {
        var table: [String: String] = [:]
        let vowels = ["a", "i", "u", "e", "o"]
        // 5 母音の行。空文字列の箇所はキーを作らない
        func addRow(_ consonant: String, _ kana: [String]) {
            for (vowel, value) in zip(vowels, kana) where !value.isEmpty {
                table[consonant + vowel] = value
            }
        }
        addRow("", ["あ", "い", "う", "え", "お"])
        addRow("k", ["か", "き", "く", "け", "こ"])
        addRow("g", ["が", "ぎ", "ぐ", "げ", "ご"])
        addRow("s", ["さ", "し", "す", "せ", "そ"])
        addRow("z", ["ざ", "じ", "ず", "ぜ", "ぞ"])
        addRow("t", ["た", "ち", "つ", "て", "と"])
        addRow("d", ["だ", "ぢ", "づ", "で", "ど"])
        addRow("n", ["な", "に", "ぬ", "ね", "の"])
        addRow("h", ["は", "ひ", "ふ", "へ", "ほ"])
        addRow("b", ["ば", "び", "ぶ", "べ", "ぼ"])
        addRow("p", ["ぱ", "ぴ", "ぷ", "ぺ", "ぽ"])
        addRow("m", ["ま", "み", "む", "め", "も"])
        addRow("r", ["ら", "り", "る", "れ", "ろ"])
        addRow("y", ["や", "", "ゆ", "", "よ"])
        addRow("w", ["わ", "うぃ", "", "うぇ", "を"])
        addRow("f", ["ふぁ", "ふぃ", "ふ", "ふぇ", "ふぉ"])
        addRow("v", ["ゔぁ", "ゔぃ", "ゔ", "ゔぇ", "ゔぉ"])
        addRow("j", ["じゃ", "じ", "じゅ", "じぇ", "じょ"])
        addRow("sh", ["しゃ", "し", "しゅ", "しぇ", "しょ"])
        addRow("ch", ["ちゃ", "ち", "ちゅ", "ちぇ", "ちょ"])
        addRow("ts", ["つぁ", "つぃ", "つ", "つぇ", "つぉ"])
        addRow("tch", ["っちゃ", "っち", "っちゅ", "っちぇ", "っちょ"])
        // 拗音: い段 + 小書きの ゃ ぃ ゅ ぇ ょ
        let contracted = ["ゃ", "ぃ", "ゅ", "ぇ", "ょ"]
        let iColumn: [(String, String)] = [
            ("ky", "き"), ("gy", "ぎ"), ("sy", "し"), ("zy", "じ"), ("jy", "じ"), ("ty", "ち"), ("dy", "ぢ"),
            ("ny", "に"), ("hy", "ひ"), ("by", "び"), ("py", "ぴ"), ("my", "み"), ("ry", "り"),
        ]
        for (consonant, base) in iColumn {
            addRow(consonant, contracted.map { base + $0 })
        }
        for prefix in ["x", "l"] {
            addRow(prefix, ["ぁ", "ぃ", "ぅ", "ぇ", "ぉ"])
            table[prefix + "tu"] = "っ"
            table[prefix + "tsu"] = "っ"
            table[prefix + "ya"] = "ゃ"
            table[prefix + "yu"] = "ゅ"
            table[prefix + "yo"] = "ょ"
            table[prefix + "wa"] = "ゎ"
        }
        table["thi"] = "てぃ"
        table["dhi"] = "でぃ"
        table["twu"] = "とぅ"
        table["dwu"] = "どぅ"
        // ワ行の旧かな(macOS 標準の日本語入力・Google 日本語入力と同じ綴り。F7 で ヰ ヱ。ユーザ指定 2026-12-01)
        table["wyi"] = "ゐ"
        table["wye"] = "ゑ"
        table["kwa"] = "くぁ"
        table["gwa"] = "ぐぁ"
        table["nn"] = "ん"
        table["n'"] = "ん"
        table["-"] = "ー"
        return table
    }()

    /// 記号の綴り。かなではないので読みには入れない。
    /// z に続けて h j k l(左・下・上・右)で矢印(純正と同じ)。z に続けて . , / - で … ‥ ・ 〜(écritu 独自。ユーザ指定)
    static let symbolTable: [String: String] = [
        "zh": "\u{2190}", "zj": "\u{2193}", "zk": "\u{2191}", "zl": "\u{2192}",
        "z.": "\u{2026}", "z,": "\u{2025}", "z/": "\u{30FB}", "z-": "\u{301C}",
    ]

    /// 打ちかけが z のとき、記号の綴りの続きとして受け取る文字か(. , / は普段は記号として確定するので、呼び出し側が先に尋ねる)
    func continuesSymbolSpelling(with character: Character) -> Bool {
        Self.symbolTable[pending + character.lowercased()] != nil
    }

    /// 表のキーの真の接頭辞(打ちかけとして待つもの)
    private static let prefixes: Set<String> = {
        var prefixes = Set<String>()
        for key in Array(table.keys) + Array(symbolTable.keys) where key.count > 1 {
            for length in 1..<key.count {
                prefixes.insert(String(key.prefix(length)))
            }
        }
        return prefixes
    }()
}
