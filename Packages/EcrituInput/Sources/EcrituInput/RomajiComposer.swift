import Foundation

/// ローマ字をかなに組み立てる。text はかな(規則に当たらなかったラテン文字が混ざり得る)、pending は打ちかけのローマ字(常に末尾。小文字)。
/// Shift で打った字(大文字)を含む音はカタカナにする(KIMONO → キモノ。頭だけ大文字なら続く小文字の音も: Yamada → ヤマダ。未確定にカタカナで打った部分は、変換でもカタカナのまま 1 語になる)。
/// 大文字で始めた連なりにローマ字として読めない字があれば、連なりを打ったとおりのラテン文字として見せる(Apple)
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
        !text.isEmpty && !text.contains { $0.isASCII || $0.isAccentedLatinLetter }
    }

    /// 直前の入力で記号の綴り(zh など)が完成したとき、その記号を 1 回だけ返す。記号は読みに入れず、呼び出し側がそのまま確定する
    mutating func takeEmittedSymbol() -> String? {
        defer { emittedSymbol = nil }
        return emittedSymbol
    }

    private var emittedSymbol: String?

    // MARK: - 大文字で始めた連なり
    //
    // 大文字(Shift)で打ち始めた字から後ろを 1 つの連なりとし、ローマ字として読めればカタカナ(KIMONO → キモノ)、
    // 読めない字が 1 つでもあれば打ったとおりのラテン文字(Apple)として見せる。小文字の後に打った大文字から新しい連なりになる
    // (MacBook は Mac と Book)。読めるかどうかが決まらない打ちかけ(IIJ の J)は、確定のときにラテン文字とする(ユーザ指定 2026-12-07)

    /// 今の連なりが始まる chunks の位置。nil = 連なりは無い
    private var runStart: Int?
    /// 直前に打った字が大文字か
    private var lastTypedUppercase = false

    /// この字を打つと、新しい連なりが始まるか
    func startsNewRun(with typed: Character) -> Bool {
        typed.isUppercase && typed.isLatinLetter && !lastTypedUppercase
    }

    /// 今の連なりに読めない字がある(ラテン文字として見せる)
    var runIsLatin: Bool {
        guard let runStart else { return false }
        return chunks[min(runStart, chunks.count)...].contains { chunk in
            chunk.text.contains { $0.isLatinLetter }
        }
    }

    /// typed を打つと、今の連なりがラテン文字になるか(打ちかけが読めなくなる Mac + B の c も)
    func runWouldBeLatin(after typed: Character) -> Bool {
        guard runStart != nil else { return false }
        var copy = self
        copy.feed(typed)
        return copy.runIsLatin
    }

    /// 今の連なりが頭だけ大文字(Yamada)か。そうなら、続けて小文字で打った音もカタカナにする(Yamada → ヤマダ)。
    /// 全部を大文字で打った連なり(KIMONOwo)の小文字はひらがなのまま(キモノを)。連なりの最初の 2 字で決める(ユーザ指定 2026-12-08)。
    /// adding は、これから打つ字(まだ打鍵に入っていない)
    private func runIsCapitalized(adding typed: Character? = nil) -> Bool {
        guard let runStart else { return false }
        var letters = (chunks[min(runStart, chunks.count)...].map(\.typed).joined() + displayedPending)
            .filter { $0.isLatinLetter }
        if let typed, typed.isLatinLetter {
            letters.append(typed)
        }
        let firstTwo = Array(letters.prefix(2))
        return firstTwo.count == 2 && firstTwo[0].isUppercase && firstTwo[1].isLowercase
    }

    /// 大文字を 2 字以上続けて打ち始めたラテン文字の連なり(OK、PDF)に typed(小文字)を打ったとき、
    /// 末尾の小文字だけでかなが作れるようになったら、大文字の側(head)と小文字の側(tail)に分ける(OKde → OK と de)。
    /// 小文字がかなにならないうち(PDFs の s)は分けない。そのまま確定すればラテン文字の語になる(PDFs)。
    /// 頭だけ大文字の連なり(Chardonnay)は分けない(Shift の単独打鍵で区切る。ユーザ指定 2026-12-21)
    func latinHeadSplit(adding typed: Character) -> (head: String, tail: String)? {
        guard let runStart, typed.isASCII, typed.isLowercase, !runIsCapitalized(adding: typed) else { return nil }
        let all = chunks[min(runStart, chunks.count)...].map(\.typed).joined() + displayedPending + String(typed)
        let lowercase = String(all.reversed().prefix { $0.isASCII && $0.isLowercase && $0.isLetter }.reversed())
        guard all.dropLast(lowercase.count).contains(where: \.isUppercase) else { return nil }
        // かなとして読める一番長い末尾で分ける。読めない頭の小文字は語に付ける(PDFsno → PDFs と の)
        for start in lowercase.indices {
            let tail = String(lowercase[start...])
            var trial = RomajiComposer()
            for character in tail {
                trial.input(character)
            }
            if trial.takeEmittedSymbol() == nil, !trial.text.isEmpty, !trial.text.unicodeScalars.contains(where: \.isASCII) {
                return (String(all.dropLast(tail.count)), tail)
            }
        }
        return nil
    }

    /// 今の連なりより前の text(連なりが無ければ text 全体)
    var textBeforeRun: String {
        guard let runStart else { return text }
        return chunks.prefix(runStart).map(\.text).joined()
    }

    /// 打ちかけを、連なりの中なら打ったとおりのラテン文字として text に移す(確定の前。末尾の n は先に flush で ん にする)
    mutating func resolveRunPendingAsLatin() {
        guard runStart != nil, !pending.isEmpty else { return }
        for character in displayedPending {
            append(String(character), typed: String(character))
        }
        clearPending()
    }

    /// typed は打った字。大文字(Shift)なら小文字として綴りを引き、できた音をカタカナにする。
    /// 1 つの音の綴り(kya など)のどれかの字が大文字なら、その音をカタカナにする
    mutating func input(_ typed: Character) {
        guard typed.isLatinLetter else {
            feed(typed)
            return
        }
        let startsRun = startsNewRun(with: typed)
        lastTypedUppercase = typed.isUppercase
        let before = chunks.count
        feed(typed)
        // アクサン付きの字はローマ字に無いので、小文字でもラテン文字の連なりを始める(écritu)。打ちかけがあればそこから(fé)
        if typed.isAccentedLatinLetter, runStart == nil, !startsRun {
            runStart = before
        }
        // 連なりは、この字を含む区切りから。打ちかけの残り(kB の k)が先に区切りになったときは、その後ろから
        if startsRun {
            runStart = (before..<chunks.count).first { chunks[$0].typed.contains(where: \.isUppercase) } ?? chunks.count
        }
    }

    private mutating func feed(_ typed: Character) {
        // アクサン付きの字はかなにならない。打ちかけは n も含めて打ったとおりのラテン文字にする(Renée)
        if typed.isAccentedLatinLetter {
            for waiting in displayedPending {
                append(String(waiting), typed: String(waiting))
            }
            clearPending()
            append(String(typed), typed: String(typed))
            return
        }
        let character = Character(typed.lowercased())
        let shifted = typed != character
        let joined = pending + String(character)
        let capitalized = runIsCapitalized(adding: typed)
        let joinedShifted = shifted || pendingShifted.contains(true) || capitalized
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
            append(Self.kana("ん", shifted: pendingShifted[0] || capitalized), typed: displayedPending)
            clearPending()
            feed(typed)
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
            feed(next)
        }
    }

    /// ラテン文字として見せている連なりを削除で短くした後か。連なりは 1 字ずつの区切りになっていて、次の字を打つときに組み立て直す
    private var runNeedsReparse = false

    /// 削除で短くしたラテン文字の連なりを、残りの字を初めから打ったときと同じ形に組み立て直す(Appl + e → Apple、Kim + ono → キモノ)。
    /// 続きの字を打つとき・かなに変えるときに呼ぶ
    mutating func reparseRunAfterDelete() {
        guard runNeedsReparse else { return }
        runNeedsReparse = false
        guard let start = runStart, start <= chunks.count else { return }
        let typed = chunks[start...].map(\.typed).joined() + displayedPending
        chunks.removeSubrange(start...)
        text = chunks.map(\.text).joined()
        clearPending()
        runStart = nil
        lastTypedUppercase = false
        for character in typed {
            input(character)
        }
    }

    /// ラテン文字として見せている連なりの末尾の 1 字を消す。中では le を 1 つの音(ぇ)で持っていることがあり、そのまま消すと
    /// 見えている字が 2 つ消える(Apple → App)ので、打った字ごとの区切りに直してから消す。残りもラテン文字のまま見せる
    private mutating func deleteLastLetterOfLatinRun(from start: Int) {
        let typed = (chunks[start...].map(\.typed).joined() + displayedPending).dropLast()
        chunks.removeSubrange(start...)
        chunks += typed.map { (String($0), String($0)) }
        text = chunks.map(\.text).joined()
        clearPending()
        runNeedsReparse = !typed.isEmpty
        if typed.isEmpty {
            runStart = nil
        }
    }

    /// 1 字削除: pending があれば末尾 1 字、無ければ text の末尾 1 文字
    mutating func deleteBackward() {
        if runIsLatin, let runStart {
            deleteLastLetterOfLatinRun(from: runStart)
        } else if !pending.isEmpty {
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
        if let runStart, pending.isEmpty, chunks.count <= runStart {
            self.runStart = nil
        }
        // 次の字が新しい連なりを始めるかは、残った最後の字で決める
        let lastTyped = displayedPending.last ?? chunks.last?.typed.last
        lastTypedUppercase = lastTyped.map { $0.isUppercase && $0.isLatinLetter } ?? false
    }

    /// 末尾の n の確定: pending が n ちょうどなら ん にする。ほかの pending は残す
    mutating func flush() {
        if pending == "n" {
            append(Self.kana("ん", shifted: pendingShifted[0] || runIsCapitalized()), typed: displayedPending)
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
        if let runStart, chunks.count <= runStart {
            self.runStart = nil
        }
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
                runStart = runStart.map { max($0 - 1, 0) }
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
            // 小さい か・け(Apple の日本語入力と同じ綴り。⌃K で ヵ ヶ。ユーザ指定 2026-12-09)
            table[prefix + "ka"] = "ゕ"
            table[prefix + "ke"] = "ゖ"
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
