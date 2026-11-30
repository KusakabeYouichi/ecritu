import Foundation

/// 記号の一覧ウインドウに並べる記号。見出しごとの区切りで持つ。
/// 写しの元: KeyboardExtension/KeyboardRootViewSupportTypes.swift の SymbolCategory(iPhone 版の記号の面)。
/// basicSymbolsCommon・basicSymbolsExtras・bracketAndQuoteSymbols・currencySymbols + bitcoinSymbols +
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

    /// ASCII だけでできた記号と、先に出た記号を落とす
    private static func kept(_ symbols: [String]) -> [String] {
        var seen = Set<String>()
        return symbols.filter { symbol in
            guard !symbol.unicodeScalars.allSatisfy(\.isASCII) else { return false }
            return seen.insert(symbol).inserted
        }
    }

    private static let rawSections: [(String, [String])] = [
        ("よく使う記号", basicSymbolsCommon),
        ("図形", basicSymbolsExtras),
        ("括弧と引用符", bracketAndQuoteSymbols),
        ("通貨", currencySymbols + bitcoinSymbols + cryptoAlternativeSymbols),
        ("単位", ["℃", "℉"] + unitSymbolsTail + numeroSymbols),
        ("数学", mathSymbols),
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

    private static let bracketAndQuoteSymbols: [String] = [
        "(", ")", "[", "]", "{", "}", "<", ">",
        "『", "』", "「", "」", "【", "】", "〔", "〕", "〈", "〉", "《", "》",
        "“", "”", "‘", "’", "«", "»", "‹", "›", "〝", "〟"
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
