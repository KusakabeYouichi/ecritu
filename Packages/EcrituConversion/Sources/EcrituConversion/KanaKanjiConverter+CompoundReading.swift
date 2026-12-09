import Foundation

// 名詞以外の熟字訓やそれに類するものの抑制(CompoundReadingTable。コンテナー設定 X.7、4073)。
// 仲間ごとに抑制するかと、[よく使うものを例外にする]で決まる。「効いている語」= 仲間が抑制に入っている かつ
// (例外がオフ または よく使う語でない)。効いていない語には何もしない(辞書の順のまま)。
// 効いている語の扱いは語の種類で 2 つ:
//  - 活用する語(動詞・形容詞。美味しい/出来る): 抑制語彙と同じ経路(store の設定で決まる抑制)。活用形(美味しかった/出来ない)と
//    連用形の名詞(流行り/微笑み)もまとめて消える
//  - 活用しない語(副詞・形容動詞 など。流石/素敵): X.8(かなで書く言葉)の抑制と同じ動き。その表記だけを落として かな を
//    元の位置に置く(単文節)、(読み, 表記)が一致するノードを禁止級に下げる(連文節)

// 設定の値
struct CompoundReadingSuppressionSetting: Equatable {
    var categories: Set<CompoundReadingCategory>
    // 例外にする よく使う語の組(1 = [よく使うので例外にする(1)]、2 = (2))
    var keptCommonGroups: Set<Int>

    // 変換の本体の初期値。現代的初期設定と同じ(4 つとも抑制、よく使う語は (1) だけ例外)。実機は設定の読み込みで上書きされる
    static let contemporary = CompoundReadingSuppressionSetting(
        categories: Set(CompoundReadingCategory.allCases), keptCommonGroups: [1]
    )

    func isActive(_ entry: CompoundReadingTable.Entry, in category: CompoundReadingCategory) -> Bool {
        categories.contains(category) && !keptCommonGroups.contains(entry.commonGroup)
    }
}

// 設定から作っておく「効いている語」の引き方(設定が変わったときだけ作り直す)
struct ActiveCompoundReadingEntries {
    // 活用しない語: 読み → 表記(単文節の読み全体の一致、連文節のノードの一致)
    let surfacesByReading: [String: Set<String>]
    // 表にあるが効いていない語(よく使う語の例外 など): 読み → 表記。同じ読みでこれが候補にあれば、単文節で かな を上に上げない
    // (下手糞 を落としても よく使う 下手くそ が先頭のまま。へたくそ を その上に置かない)
    let keptSurfacesByReading: [String: Set<String>]
    // 活用しない語のうち合成の中でも置き換える語(表記 2 字以上。表記の長い順。矢張り を 矢張 より先に見る)
    let compositeEntries: [CompoundReadingTable.Entry]
    // 連文節の格子で禁止級に下げる語(X.8 から移した活用しない語。X.8 にあったときと同じ動き): 読み → 表記
    let latticeForbiddenSurfacesByReading: [String: Set<String>]
    // 連文節で かな識別の床上げを免除する読み(X.8 から移した語。X.8 にあったときと同じ)
    let kanaFloorExemptReadings: Set<String>
    // 連文節の結果で かな に置き換える(漢字, かな)。新しい活用しない語は表記そのもの(上手→じょうず)、活用する語は
    // 表記の漢字の部分(胡散臭い→胡散臭/うさんくさ。語が 2 つのノードに割れて抑制をすり抜けた形 胡散+臭かった 向け)。
    // 漢字の部分の長い順
    struct SentenceReplacement {
        let kanji: String
        let kana: String
        // 形容動詞・名詞。後ろに漢字が続く所(無駄遣い/野暮用)は複合語なので置き換えない
        let isNominal: Bool
    }
    let sentenceReplacements: [SentenceReplacement]
    // 活用する語: 読み → 表記(store の設定で決まる抑制へ渡す)
    let inflectingSuppression: [String: [String]]

    init(setting: CompoundReadingSuppressionSetting) {
        var surfacesByReading: [String: Set<String>] = [:]
        var keptSurfacesByReading: [String: Set<String>] = [:]
        var compositeEntries: [CompoundReadingTable.Entry] = []
        var latticeForbiddenSurfacesByReading: [String: Set<String>] = [:]
        var kanaFloorExemptReadings = Set<String>()
        var sentenceReplacements: [SentenceReplacement] = []
        var inflectingSuppression: [String: [String]] = [:]
        // 仲間の順(allCases)と plist の順で回す(辞書の反復の順に頼らない)
        for category in CompoundReadingCategory.allCases {
            for entry in CompoundReadingTable.entries[category] ?? [] {
                guard setting.isActive(entry, in: category) else {
                    keptSurfacesByReading[entry.reading, default: []].insert(entry.surface)
                    continue
                }
                if entry.inflects {
                    inflectingSuppression[entry.reading, default: []].append(entry.surface)
                    // 送りがな(末尾のひらがな)を除いた漢字の部分と、読みから同じ字数を除いたもの
                    let okurigana = entry.surface.reversed().prefix { ("ぁ"..."ゖ").contains($0) }.count
                    let kanji = String(entry.surface.dropLast(okurigana))
                    if kanji.count >= 2, entry.reading.count > okurigana {
                        sentenceReplacements.append(SentenceReplacement(kanji: kanji, kana: String(entry.reading.dropLast(okurigana)), isNominal: false))
                    }
                    continue
                }
                surfacesByReading[entry.reading, default: []].insert(entry.surface)
                if entry.surface.count >= 2 {
                    compositeEntries.append(entry)
                }
                if entry.replacesAnywhere {
                    latticeForbiddenSurfacesByReading[entry.reading, default: []].insert(entry.surface)
                    kanaFloorExemptReadings.insert(entry.reading)
                } else {
                    sentenceReplacements.append(SentenceReplacement(kanji: entry.surface, kana: entry.reading, isNominal: entry.isNominal))
                }
            }
        }
        self.surfacesByReading = surfacesByReading
        self.keptSurfacesByReading = keptSurfacesByReading
        // 長い順(同じ長さは元の順。安定な並べ替え)
        func longestFirst<T>(_ items: [T], length: (T) -> Int) -> [T] {
            let indexed: [(offset: Int, element: T)] = items.enumerated().map { ($0.offset, $0.element) }
            let sorted: [(offset: Int, element: T)] = indexed.sorted { lhs, rhs in
                let left = length(lhs.element)
                let right = length(rhs.element)
                return left != right ? left > right : lhs.offset < rhs.offset
            }
            return sorted.map { $0.element }
        }
        self.compositeEntries = longestFirst(compositeEntries) { $0.surface.count }
        self.latticeForbiddenSurfacesByReading = latticeForbiddenSurfacesByReading
        self.kanaFloorExemptReadings = kanaFloorExemptReadings
        self.sentenceReplacements = longestFirst(sentenceReplacements) { $0.kanji.count }
        self.inflectingSuppression = inflectingSuppression
    }
}

extension KanaKanjiConverter {
    // 設定を入れる(キーボードが共有設定から読んで呼ぶ)。値が変わったら候補のキャッシュを捨てる
    public func setCompoundReadingSuppression(categories: Set<CompoundReadingCategory>, keptCommonGroups: Set<Int>) {
        let setting = CompoundReadingSuppressionSetting(categories: categories, keptCommonGroups: keptCommonGroups.subtracting([0]))
        let active: ActiveCompoundReadingEntries = withStateLock {
            if compoundReadingSuppressionSetting != setting {
                compoundReadingSuppressionSetting = setting
                activeCompoundReadingEntries = ActiveCompoundReadingEntries(setting: setting)
                invalidateCandidateCache()
            }
            return activeCompoundReadingEntries
        }
        // store は別の converter と共有していることがあるので、値が同じでも毎回合わせる。store の側が変わったら
        // 候補のキャッシュ(活用の逆引きの覚えも含む)を捨てる
        if store.setSettingDrivenSuppression(active.inflectingSuppression) {
            withStateLock { invalidateCandidateCache() }
        }
    }

    // 単文節: 効いている活用しない語を候補から落とし、かな を元の点数のすぐ上に置く(X.8 の抑制と同じ動き)。
    // applyKanaSpellingPreference の頭で呼ぶ(X.8 の表より先。表記の長い語から置き換えるため)
    //  - 読み全体が一致する語: その表記を落として かな を置く
    //  - 合成の中(表記 2 字以上):
    //    - X.8 から移した語: X.8 と同じく、読みにその読みを含み候補にその表記を含めば置き換える(所謂風邪→いわゆる風邪)
    //    - 新しい語の 副詞・接続詞・連体詞・感動詞: 候補がその表記で始まり、読みもその読みで始まるとき(屹度大丈夫→きっと大丈夫)
    //    - 新しい語の 形容動詞・名詞: さらに、表記の後ろがひらがなだけのとき(素敵な/上手に/駄目だった)。
    //      名詞の複合語(無駄遣い/野暮用/駄目押し)は別の語なので触らない
    // exempt(追加語彙・学習語彙・部首名の字形)は X.8 と同じく対象外
    func applyCompoundReadingSuppression(
        reading: String,
        exempt: Set<String>,
        to scores: inout [String: Int]
    ) {
        let active = withStateLock { activeCompoundReadingEntries }
        guard !active.surfacesByReading.isEmpty else {
            return
        }
        func place(_ kana: String, above score: Int) {
            scores[kana] = max(scores[kana] ?? Int.min, score + 1)
        }
        if let surfaces = active.surfacesByReading[reading] {
            for surface in surfaces {
                guard let score = scores[surface], !exempt.contains(surface) else {
                    continue
                }
                scores.removeValue(forKey: surface)
                // 同じ読みの効いていない漢字の語(よく使う語)が候補にあれば、かな は上げない
                if !(active.keptSurfacesByReading[reading]?.contains { scores[$0] != nil } ?? false) {
                    place(reading, above: score)
                }
            }
        }
        for entry in active.compositeEntries where reading.count > entry.reading.count && reading.contains(entry.reading) {
            if !entry.replacesAnywhere, !reading.hasPrefix(entry.reading) {
                continue
            }
            for (candidate, score) in scores where !exempt.contains(candidate) {
                let replaced: String
                if entry.replacesAnywhere {
                    guard candidate.contains(entry.surface) else {
                        continue
                    }
                    replaced = candidate.replacingOccurrences(of: entry.surface, with: entry.reading)
                } else {
                    guard candidate.hasPrefix(entry.surface) else {
                        continue
                    }
                    let rest = candidate.dropFirst(entry.surface.count)
                    if entry.isNominal, !rest.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" }) {
                        continue
                    }
                    replaced = entry.reading + rest
                }
                scores.removeValue(forKey: candidate)
                place(replaced, above: score)
            }
        }
    }

    // 連文節の結果の漢字を かな に置き換える(新しい活用しない語と、活用する語の漢字の部分。4073)。
    // 区切り(上手+に+できた)は漢字のまま格子で決めてから置き換えるので、かな(じょうず)に LM の値段が無くても文が割れない。
    // 置き換えるのは、前後が漢字でない所だけ(無駄遣い/野暮用/駄目押し の複合語は別の語なので触らない)、かつ読みに
    // その かな を含むとき(読みの違う同じ字 正面(しょうめん)/今日(きょう)を巻き込まない)。追加語彙・学習語彙の語は対象外
    func compoundReadingSuppressedSentenceCandidates(_ candidates: [String], reading: String) -> [String] {
        let replacements = withStateLock { activeCompoundReadingEntries.sentenceReplacements }
            .filter { reading.contains($0.kana) }
        guard !replacements.isEmpty else {
            return candidates
        }
        let exempt = Set(store.learnedDictionary()[reading] ?? []).union(store.ajoutVocabulary()[reading] ?? [])
        func isKanji(_ character: Character) -> Bool {
            character.unicodeScalars.allSatisfy { (0x3400...0x9FFF).contains($0.value) || $0 == "々" || $0 == "〆" }
        }
        var seen = Set<String>()
        var result: [String] = []
        for candidate in candidates {
            var replaced = candidate
            if !exempt.contains(candidate) {
                for replacement in replacements where replaced.contains(replacement.kanji) {
                    let (kanji, kana) = (replacement.kanji, replacement.kana)
                    var output = ""
                    var rest = Substring(replaced)
                    while let range = rest.range(of: kanji) {
                        let before = range.lowerBound == rest.startIndex
                            ? output.last : rest[rest.index(before: range.lowerBound)]
                        let after = range.upperBound < rest.endIndex ? rest[range.upperBound] : nil
                        output += rest[rest.startIndex..<range.lowerBound]
                        // 読みと合うか: 後ろがひらがなならそれも含めて読みにあること(流行の服 の 流行 を はや+の にしない)、
                        // 文の終わりなら読みがその かな で終わること
                        let matchesReading: Bool
                        if let after, ("ぁ"..."ゖ").contains(after) {
                            matchesReading = reading.contains(kana + String(after))
                        } else if after == nil {
                            matchesReading = reading.hasSuffix(kana)
                        } else {
                            matchesReading = true
                        }
                        let insideCompound = (before.map(isKanji) ?? false)
                            || (replacement.isNominal && (after.map(isKanji) ?? false))
                        output += matchesReading && !insideCompound ? kana : kanji
                        rest = rest[range.upperBound...]
                    }
                    replaced = output + rest
                }
            }
            if seen.insert(replaced).inserted {
                result.append(replaced)
            }
        }
        return result
    }
}
