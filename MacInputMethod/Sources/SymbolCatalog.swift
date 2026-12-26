import Foundation

/// 記号の一覧ウインドウに並べる記号。見出しごとの区切りで持つ。
/// 写しの元: KeyboardExtension/KeyboardRootViewSupportTypes.swift の SymbolCategory(iPhone 版の記号の面)。
/// basicSymbolsCommon + basicSymbolsFromNumberClavier・basicSymbolsExtras・bracketSymbols + 引用符(QuotationStyle のすべての地域)・currencySymbols + bitcoinSymbols +
/// cryptoAlternativeSymbols・unitSymbols(摂氏を先)+ numeroSymbols・mathSymbols・arrowSymbols・音楽の 3 つ・enclosedSymbols。
/// 元の並びのまま写し、ASCII だけでできた記号(キーで打てるもの)と区切りの中の重複は sections を作るときに落とす。
/// 区切りをまたぐ重複は残す(探す場所が増えるので)。iPhone 版の一覧を変えたら、ここも合わせる
enum SymbolCatalog {
    struct Section: Identifiable, Equatable {
        let title: String
        let symbols: [String]
        var id: String { title }
    }

    static let sections: [Section] = rawSections.map { title, symbols in
        Section(title: title, symbols: kept(symbols))
    }

    /// マウスを乗せたときに出す Unicode の名前(例: ★ → BLACK STAR)。名前の無い文字は U+F8FF の形で出す。
    /// 2 字以上の記号(N° など)は名前を + でつなぐ。絵文字のタブも同じ出し方(旗を除く)
    static func unicodeName(of symbol: String) -> String {
        symbol.unicodeScalars.map { scalar -> String in
            let code = String(format: "U+%04X", scalar.value)
            guard let raw = String(scalar).applyingTransform(.toUnicodeName, reverse: false),
                  raw.hasPrefix("\\N{"), raw.hasSuffix("}") else {
                return code
            }
            return String(raw.dropFirst(3).dropLast())
        }.joined(separator: " + ")
    }

    /// ASCII だけでできた記号と、先に出た記号を落とす
    private static func kept(_ symbols: [String]) -> [String] {
        var seen = Set<String>()
        return symbols.filter { symbol in
            guard !symbol.unicodeScalars.allSatisfy(\.isASCII) else { return false }
            return seen.insert(symbol).inserted
        }
    }

    private static let rawSections: [(String, [String])] = [
        ("よく使う記号", basicSymbolsCommon + basicSymbolsFromNumberClavier),
        ("図形", basicSymbolsExtras),
        ("括弧と引用符", bracketAndQuoteSymbols),
        ("通貨", currencySymbols + bitcoinSymbols + cryptoAlternativeSymbols),
        ("単位", ["℃", "℉"] + unitSymbolsTail + numeroSymbols),
        ("数学", mathSymbols),
        ("上付き・下付き", superscriptDigits + subscriptDigits),
        ("矢印", arrowSymbols),
        ("音楽", musicNoteSymbols + musicAccidentalSymbols + musicStaffSymbols),
        ("囲み文字", enclosedSymbols),
    ]

    // 先頭のりんごマーク(U+F8FF)は Apple の端末だけで表示される。iPhone 版と同じく入れる
    private static let basicSymbolsCommon: [String] = [
        "\u{F8FF}", "⌘", "☻", "・", "〃", "々", "〆", "〒", "←", "↑", "→", "↓", "「", "」", "『", "』"
    ]

    private static let basicSymbolsExtras: [String] = [
        "○", "●", "△", "▲", "▽", "▼", "□", "■",
        "◇", "◆", "☆", "★", "◎", "×", "※", "✓"
    ]

    // iPhone 版の基本記号の末尾(数字 clavier の長押しにしか無かった記号。3971)
    private static let basicSymbolsFromNumberClavier: [String] = ["–", "—", "•", "§", "¡", "¿"]

    // iPhone 版の bracketSymbols の後ろに、F.3 の地域ごとの引用符(QuotationStyle の二重・一重・内側の組)を
    // すべての地域の分だけ並べたもの(Mac には地域の設定を置かない。ユーザ指定 2026-12-01)。
    // iPhone 版のキーは開きと閉じを両方打つが、Mac の一覧は 1 字ずつ入れる。重複は sections を作るときに落ちる
    private static let bracketAndQuoteSymbols: [String] = [
        "(", ")", "[", "]", "{", "}", "<", ">",
        "『", "』", "「", "」", "【", "】", "〔", "〕", "〈", "〉", "《", "》",
        "〝", "〟",
        "«", "»", "\u{201E}", "\u{201C}", "\u{201D}", "‹", "›", "\u{201A}", "\u{2018}", "\u{2019}"
    ]

    private static let currencySymbols: [String] = [
        "€", "$", "¢", "£", "¥", "₩", "₹", "₽", "₺", "฿", "₫", "₴", "₦", "₱", "₡", "₲", "₵", "₭", "₸", "₮", "₰", "₪", "₾", "﷼"
    ]

    private static let bitcoinSymbols: [String] = ["₿"]

    private static let cryptoAlternativeSymbols: [String] = [
        "Ξ", "⟠", "Ł", "Ð", "₳", "₮", "✕"
    ]

    private static let numeroSymbols: [String] = ["\u{2116}", "N\u{00BA}", "N\u{00B0}"]

    private static let unitSymbolsTail: [String] = [
        "°", "′", "″", "%", "‰", "μ", "Ω", "ℓ", "㎜", "㎝", "㎞", "㎡", "㎢", "㎥", "㎎", "㎏", "㏄", "㎖", "㎗", "㎐", "㎑", "㎒", "㎓"
    ]

    private static let mathSymbols: [String] = [
        "+", "-", "±", "×", "÷", "=", "≠", "≈", "≡", "<", ">", "≤", "≥", "¬", "∧", "∨", "⊻",
        "∀", "∃", "∞", "√", "∛", "∜", "∑", "∏", "∫", "∬", "∮", "∂", "∇",
        "∈", "∉", "∋", "∌", "∩", "∪", "⊂", "⊃", "⊆", "⊇", "⊄", "⊅", "∝", "∴", "∵", "⊥", "∠"
    ]

    // iPhone 版では記号の面でなく、clavier の数字キーのシフト(上付き)と長押し(下付き)にある(4000)
    private static let superscriptDigits: [String] = ["⁰", "¹", "²", "³", "⁴", "⁵", "⁶", "⁷", "⁸", "⁹"]
    private static let subscriptDigits: [String] = ["₀", "₁", "₂", "₃", "₄", "₅", "₆", "₇", "₈", "₉"]

    private static let arrowSymbols: [String] = [
        "←", "↑", "→", "↓", "↔", "↕", "↖", "↗", "↘", "↙",
        "⇐", "⇑", "⇒", "⇓", "⇔", "⇕", "↩", "↪",
        "➔", "➜", "➝", "➞", "➟", "➠"
    ]

    // 譜表の記号(U+1D100〜)は和文フォントに無いことが多く、送り先の環境によっては □ になる
    private static let musicNoteSymbols: [String] = ["♩", "♪", "♫", "♬"]
    private static let musicAccidentalSymbols: [String] = ["♭", "♮", "♯"]
    private static let musicStaffSymbols: [String] = ["\u{1D11E}", "\u{1D122}", "\u{1D12A}", "\u{1D12B}"]

    private static let enclosedSymbols: [String] = [
        "©", "®", "⓪", "①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩", "⑪", "⑫", "⑬", "⑭", "⑮", "⑯", "⑰", "⑱", "⑲", "⑳",
        "㉑", "㉒", "㉓", "㉔", "㉕", "㉖", "㉗", "㉘", "㉙", "㉚",
        "Ⓐ", "Ⓑ", "Ⓒ", "Ⓓ", "Ⓔ", "Ⓕ", "Ⓖ", "Ⓗ", "Ⓘ", "Ⓙ", "Ⓚ", "Ⓛ", "Ⓜ", "Ⓝ", "Ⓞ", "Ⓟ", "Ⓠ", "Ⓡ", "Ⓢ", "Ⓣ", "Ⓤ", "Ⓥ", "Ⓦ", "Ⓧ", "Ⓨ", "Ⓩ",
        "ⓐ", "ⓑ", "ⓒ", "ⓓ", "ⓔ", "ⓕ", "ⓖ", "ⓗ", "ⓘ", "ⓙ", "ⓚ", "ⓛ", "ⓜ", "ⓝ", "ⓞ", "ⓟ", "ⓠ", "ⓡ", "ⓢ", "ⓣ", "ⓤ", "ⓥ", "ⓦ", "ⓧ", "ⓨ", "ⓩ"
    ]
}
