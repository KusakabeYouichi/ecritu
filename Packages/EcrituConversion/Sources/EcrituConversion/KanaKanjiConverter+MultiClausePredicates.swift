import Foundation

// 連文節の判定の小さな関数(語の種類・字種の見分け)と、語をつなぐ処理。
// KanaKanjiConverter+MultiClause.swift の末尾にあったものを分けた(3843。中身は変えていない)
extension KanaKanjiConverter {
    // 仮定「なら」の直前が述語(動詞辞書形/形容詞/タ形、または活用派生)か。
    // 述語+なら=かな正書(買うなら)、体言+と+奈良=地名 の区別に使う。
    // 読みが た/だ で終わる全漢字の表層(円田=えんだ、三田=みた)。述語の た形ではなく名詞(3555)
    static func isAllKanjiNounWithTaDaReadingTail(surface: String, reading: String?) -> Bool {
        guard let last = reading?.last, last == "た" || last == "だ" else { return false }
        return isAllKanjiSurface(surface)
    }

    static func isPredicateLikePrevForConditional(_ prev: MultiClauseNode) -> Bool {
        if prev.isInflectionDerived {
            return true
        }
        // かなの の/なの/ん(説明・名詞化: だめなの+なら、行くん+なら)と、かな正書の代名詞(それ+なら)の直後も
        // 仮定の なら(3494。ぜんぶだめなのなら が 全部だめなの奈良 だった、ユーザ報告)
        if prev.isKanaIdentity,
            prev.reading.hasSuffix("の") || prev.reading.hasSuffix("ん")
                || multiClauseConditionalNaraKanaPrevReadings.contains(prev.reading) {
            return true
        }
        return prev.surface.last.map { multiClausePredicateTailCharacters.contains($0) } ?? false
    }

    // 語形(かな・漢字・ラテン字を含む)か。絵文字/記号のみなら false。curated 優遇の対象判定に使う。
    static func isWordLikeSurface(_ text: String) -> Bool {
        // 温度の単位記号(°C/°F)はラテン字を含むが記号として扱う。misc の せっし/かし→°C/°F を
        // 語形扱いすると連文節で curated 床(1500)が付き、かし を含む読み(貸した/化した)を
        // °F が乗っ取る(すりむかした→スリム°Fた。2777)
        if text == "\u{00B0}C" || text == "\u{00B0}F" {
            return false
        }
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if (0x3041...0x3096).contains(value)      // ひらがな
                || (0x30A1...0x30FA).contains(value)  // カタカナ
                || value == 0x30FC                    // 長音符
                || (0x4E00...0x9FFF).contains(value)  // CJK 統合漢字
                || (0x3400...0x4DBF).contains(value)  // CJK 拡張A
                || (0x0041...0x005A).contains(value)  // A-Z
                || (0x0061...0x007A).contains(value) { // a-z
                return true
            }
        }
        return false
    }

    // タイブレーク用: カタカナのみ、またはラテン字のみの表層(かな入力に対する
    // 非ネイティブ表記)。同コストならこれらでない表層(漢字/かな)を優先する。
    static func isNonNativeScriptSurface(_ text: String) -> Bool {
        if isKatakanaString(text) {
            return true
        }
        guard !text.isEmpty else {
            return false
        }
        return text.unicodeScalars.allSatisfy { scalar in
            (0x0041...0x005A).contains(scalar.value)
                || (0x0061...0x007A).contains(scalar.value)
        }
    }

    // 期間を表す数量名詞か(数分/3時間/2週間/数か月/五年間 等。2772)。数詞(算用/漢数字/数/何)+期間の助数詞。
    // 日/月/年 単独は時点(3日=三日目)と両義なので入れない(日間/年間 は入れる)
    // 数+年/日/週/世紀(5年/3日/2週)。年 と 日 は時点(2005年/5日)にも使うので isDurationNounSurface には入れていないが、
    // 後ろに たつ が続くときは期間に決まる(ごねんがたった が 5年が立った、みっかがたった が 3日が立った、とおかたった が
    // 十日立った だった。4247、ユーザ指定)。経つ の加点の判定にだけ使う
    static func isElapsedCountSurface(_ surface: String) -> Bool {
        guard let counter = ["世紀", "年", "日", "週", "晩"].first(where: { surface.hasSuffix($0) }) else {
            return false
        }
        let numeral = surface.dropLast(counter.count)
        guard !numeral.isEmpty else { return false }
        return numeral.allSatisfy { multiClauseNumeralCharacters.contains($0) }
    }

    static func isDurationNounSurface(_ surface: String) -> Bool {
        guard let counter = multiClauseDurationCounterSuffixes.first(where: { surface.hasSuffix($0) }) else {
            return false
        }
        let numeral = surface.dropLast(counter.count)
        guard !numeral.isEmpty else { return false }
        return numeral.allSatisfy { multiClauseNumeralCharacters.contains($0) }
    }

    // 記号だけでできた表層か(₫/€/♪/♩/※/・/〜/→/★/♥/✓ など)。Unicode の一般カテゴリーの Sm・Sc・Sk・So と、
    // 句読点の Po・Pd(※ ・ … 〃 〜)、monnaies の暗号資産の字で文字の分類に入るもの(Ξ/Ł/Ð は Lu)。
    // 記号は前後の語と組まないので、助詞・接尾との合成(₫だけ/♪だけ/※だけ)と、連文節で読みの途中にかかるノード
    // (いちどる→1$ など)に使わない。読み全体の候補には残す(ユーザ報告 2026-11-30、記号全般はユーザ指定)。
    // 既定で絵文字表示の字(Emoji_Presentation)と国旗の地域指標は当てない。国旗+さん(🇪🇸さん)と読みの途中の国旗のノードは、
    // 国名を見分ける印に使っている(スペイン産/フランスのジン。3537/3723)。テキスト表示が既定の ♥ ✓ ★ は当てる。
    // 絵文字(Emoji_Presentation の字と、語彙が FE0F 付きで持つ絵文字。FE0F は Mn なので当たらない)を外すのは、
    // ユーザの言う記号は記号の一覧に並ぶような字で絵文字は別扱いだから(国旗の 国名+さん→産 の経路も壊さない)。
    // 々(Lm)・ー(Lm)・〆(Lo。seed の しめ で 2 番めに置き、〆の と組む)は文字の分類なので当たらない
    static func isSymbolOnlySurface(_ text: String) -> Bool {
        guard !text.isEmpty else {
            return false
        }
        for scalar in text.unicodeScalars {
            if scalar.properties.isEmojiPresentation || (0x1F1E6...0x1F1FF).contains(scalar.value) {
                return false
            }
            if symbolOnlySurfaceLetterScalars.contains(scalar) {
                continue
            }
            switch scalar.properties.generalCategory {
            case .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol, .otherPunctuation, .dashPunctuation:
                continue
            default:
                return false
            }
        }
        return true
    }
    // monnaies の暗号資産の字のうち文字の分類(Lu)に入るもの(イーサリアム Ξ、ライトコイン Ł、ドージコイン Ð)
    static let symbolOnlySurfaceLetterScalars: Set<Unicode.Scalar> = ["Ξ", "Ł", "Ð"]

    // 序数の 目 の後ろに続く 2 字以上の助詞・助動詞と が(4272、定数コメント参照)
    static func isParticleAfterOrdinalMe(chars: [Character], at index: Int, n: Int) -> Bool {
        let rest = String(chars[index..<min(n, index + 3)])
        return multiClauseOrdinalMeFollowerPrefixes.contains { rest.hasPrefix($0) }
            && !multiClauseOrdinalMeBlockedFollowerPrefixes.contains { rest.hasPrefix($0) }
            || rest == "か"
    }
    // 数+助数詞(2本/1つ/二本 等の数のノード)の直後の序数の 目 か(multiClauseOrdinalCounterBeforeMeBonus の条件。2026-11-30)。
    // 目 の後ろは助詞か文末だけ(にほんめいし の 名刺 を跨がない)。前の語は 数(算用数字・漢数字・何・数・幾)+助数詞 だけでできていること。
    // 助数詞は数詞の合成に使う表(numericCounterSuffixCandidatesByReading と supplementalCounterSurfacesByReading の表層)と
    // 和語数詞の つ(1つ/一つ)。先頭の字だけで見ると 何か/何だか/一緒/一体/数学 も当たる。
    // 辞書の語(一本/何回)も同じに扱う(数のノードだけに限ると、変種で 一本目のビール/何回目 の差分が開いて枠から落ちた)
    static func isOrdinalCounterBeforeMe(prev: MultiClauseNode, me: MultiClauseNode, chars: [Character], n: Int) -> Bool {
        guard me.surfaceID == SID.目, me.end - me.start == 1, prev.surface.count >= 2,
            me.end == n || multiClauseAdjectiveBeforeMeFollowers.contains(chars[me.end])
                || isParticleAfterOrdinalMe(chars: chars, at: me.end, n: n) else {
            return false
        }
        let surface = prev.surface
        for counterLength in 1...min(3, surface.count - 1) {
            let counter = String(surface.suffix(counterLength))
            // 日数(2日/二日+目)は日付の和語の仕組み(ふつかめ は単文節に委ね、X.13 の め/目 の 4 つの形を並べる)に任せる
            guard counter != "日", multiClauseOrdinalCounterSurfaces.contains(counter) else {
                continue
            }
            if surface.dropLast(counterLength).allSatisfy({ multiClauseNumeralCharacters.contains($0) }) {
                return true
            }
        }
        return false
    }
    static let multiClauseOrdinalCounterSurfaces: Set<String> = Set(numericCounterSuffixCandidatesByReading.values.joined())
        .union(supplementalCounterSurfacesByReading.values.joined())
        .union(["つ"])

    // 国旗の絵文字(地域指標 2 文字)か。drapeaux 由来の国名判定に使う(3537)
    static func isFlagEmojiSurface(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        guard scalars.count == 2 else { return false }
        return scalars.allSatisfy { (0x1F1E6...0x1F1FF).contains($0.value) }
    }

    // どん+なので のように、連体詞(どんな)の頭だけを別の語にした切り方か(multiClauseSplitDemonstrativePenalty のコメント参照。4227)。
    // かなの どん+なので は どんなので と同じ文字列なので数えない。ドン/来ん は手前によらず、案/丼 等は修飾されていなければ割れとみなす
    static func splitsDemonstrative(_ head: MultiClauseNode, before node: MultiClauseNode, after previous: MultiClauseNode?) -> Bool {
        if head.isKanaIdentity {
            return !node.isKanaIdentity
        }
        if isKatakanaString(head.surface) || head.isInflectionDerived {
            return true
        }
        guard let previous else {
            return true
        }
        if previous.isInflectionDerived || previous.isDictionaryFormPredicate
            || ["の", "な", "この", "その", "あの", "どの"].contains(previous.surface)
            || multiClauseDemonstrativeSurfaces.contains(previous.surface) {
            return false
        }
        // 修正+案、海鮮+丼
        return !(["案", "餡", "丼"].contains(head.surface) && containsKanjiCandidate(previous.surface)
            && !multiClauseTemporalNounSurfacesBeforeAu.contains(previous.surface))
    }

    static func isKatakanaString(_ text: String) -> Bool {
        guard !text.isEmpty else {
            return false
        }
        for scalar in text.unicodeScalars {
            // カタカナ(ァ U+30A1 〜 ヺ U+30FA)と長音符(ー U+30FC)。
            if (0x30A1...0x30FA).contains(scalar.value) || scalar.value == 0x30FC {
                continue
            }
            return false
        }
        return true
    }

    func readingLooksLikeLoanword(_ reading: String) -> Bool {
        for character in reading where Self.multiClauseLoanwordMarkers.contains(character) {
            return true
        }
        // 外来語にしか無い拗音(ぴゅ/みゅ/ふゅ/てゅ/でゅ。4265)
        if reading.contains("ゅ") {
            return Self.multiClauseLoanwordDigraphs.contains { reading.contains($0) }
        }
        return false
    }
}

extension Sequence where Element == String {
    // 連文節の語をつなぐ。ラテン文字で終わる語とラテン文字で始まる語の間には空白を 1 つ入れる(Beaujolais-Villages+Nouveau が
    // Beaujolais-VillagesNouveau だった。欧文は語の間を空ける。3815、ユーザ指定)。どちらかが日本語の字・数字・記号なら詰める
    func joinedMultiClauseSurfaces() -> String {
        var result = ""
        for surface in self {
            if let last = result.last, let first = surface.first,
                KanaKanjiConverter.isLatinLetterForWordSpacing(last), KanaKanjiConverter.isLatinLetterForWordSpacing(first) {
                result.append(" ")
            }
            result.append(surface)
        }
        return result
    }
}

extension KanaKanjiConverter {
    // ラテン文字(基本・拡張 A/B のアクセント付きを含む)の字か
    static func isLatinLetterForWordSpacing(_ character: Character) -> Bool {
        guard character.isLetter, let scalar = character.unicodeScalars.first else { return false }
        return scalar.value < 0x0250
    }

    // ラテン文字の語か(iPhone、iPhone 17 Pro、YouTube)。数字と空白は語の途中なら許す
    static func isLatinWordSurface(_ surface: String) -> Bool {
        guard let first = surface.first, isLatinLetterForWordSpacing(first) else { return false }
        return surface.allSatisfy { isLatinLetterForWordSpacing($0) || $0.isNumber || $0 == " " }
    }
}
