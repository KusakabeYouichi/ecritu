import Foundation

// 活用派生: 活用ルール適用(inflectionCandidates/derivedCandidates)と活用クラス解決
// (サ変/一段推定・ガル形・行く不規則)。
extension KanaKanjiConverter {
    static let mixedScriptSuruVerbOptInReadings: Set<String> = [
        "ねおち"
    ]

    // サ変派生の並びを「名詞そのものの unigram」で決める読み(opt-in。2859)。
    // 派生形(選択され/洗濯され)は表層が LM 未収録で同コストになり、順は辞書 rank
    // (=Sudachi の読み別 word_cost)頼みになる。せんたく はその word_cost が
    // 洗濯 4012 < 選択 6473 と実勢(unigram は 選択 4895 < 洗濯 6049)の逆で、
    // 連文節が「候補が洗濯され」を先頭にしていた(抜き取り検査 2859)。
    // 名詞頻度での一律並べ替えは不可 — 商談/棲息 等の人手で決めた例外読み(2639)を壊す。
    static let inflectionNounUnigramOrderReadings: Set<String> = [
        "せんたく"
    ]

    static let suruVerbPhraseParticleSuffixes: [String] = [
        "には", "では", "とは", "へは",
        "が", "を", "に", "で", "と", "へ", "は", "も", "の", "や"
    ]

    static let consonantStemRuKanjiSuffixOverrides: [String] = [
        "入る",
        "減る"
    ]

    static let iVowelKanaBeforeRu: Set<Character> = [
        "い", "き", "ぎ", "し", "じ", "ち", "ぢ", "に", "ひ", "び", "ぴ", "み", "り", "ゐ"
    ]

    static let eVowelKanaBeforeRu: Set<Character> = [
        "え", "け", "げ", "せ", "ぜ", "て", "で", "ね", "へ", "べ", "ぺ", "め", "れ", "ゑ"
    ]

    // excludingLearnedClausePhraseBases: 学習した句(皿に遅れる)を活用の基底にしない(連文節の格子から呼ぶとき。
    // isLearnedClausePhrase のコメント参照。4241)
    func inflectionCandidates(
        for reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        limit: Int,
        excludingLearnedClausePhraseBases: Bool = false
    ) -> [String] {
        guard reading.count >= 2,
                limit > 0 else {
            return []
        }

        var derived: [String] = []

        // "行く" is irregular in te/ta forms (行って/行った), so place it first.
        derived.append(
            contentsOf: deriveIkuIrregularCandidates(
                for: reading,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode,
                excludingLearnedClausePhraseBases: excludingLearnedClausePhraseBases
            )
        )

        // 基底読み族のopt-in昇格(おく/はる 等 multiClauseInflectionFamilyPreferenceBaseReadings)。
        // ルール定義順だと同形の別族(おいた=老いる系>置く系)が先行するため、指定族の
        // ブロックを行く不規則の直後・他ルールの前へ(族内の並びは維持)。
        // おいた/おいてある 等の単文節順に効く(2434)
        var preferredDerived: [String] = []
        var otherDerived: [String] = []
        // 基底読みの漢字表層がすべて収穫底値(wc>=10000)のレア動詞族(あやまつ→過つ 10750 等)は、
        // ルール定義順(consonantStemPatterns の つ が る より先)で常用族(あやまる→謝る/誤る)より前に出て
        // あやまった→過った/あやまっている→過っている になっていた。族ごと後方へ(2731)。
        // 常用表層を1つでも持つ読み(える=選る 10096/得る)は対象外
        var rareBaseDerived: [String] = []
        for ruleIndex in Self.candidateInflectionRuleIndices(forReadingEndingWith: reading.last) {
            let rule = Self.allInflectionRules[ruleIndex]
            let items = derivedCandidates(
                for: reading,
                rule: rule,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode,
                excludingLearnedClausePhraseBases: excludingLearnedClausePhraseBases
            ).items
            guard !items.isEmpty else {
                continue
            }
            let baseReading = removingSuffix(reading, suffix: rule.readingSuffix)
                .map { $0 + rule.baseReadingSuffix } ?? ""
            let baseCosts = store.wordCosts(for: baseReading)
            let kanjiBaseCosts = baseCosts.filter { $0.key != baseReading }
            let isRareBaseReading = !kanjiBaseCosts.isEmpty
                && kanjiBaseCosts.values.allSatisfy { $0 >= CandidateScore.harvestTierWordCostFloor }
            if KanaKanjiConverter.multiClauseInflectionFamilyPreferenceBaseReadings.contains(baseReading)
                || KanaKanjiConverter.inflectionFamilyPreferenceByReadingPrefix[baseReading].map({ reading.hasPrefix($0) }) == true {
                // かな識別は昇格させない(先頭に乗ると b2 の「かなは先頭のときだけ供給」を
                // 誤発動させ、はったら のかなが 貼ったら を抑えてしまう)。かなの扱いは
                // 従来位置(other側)のまま既存規則に委ねる
                preferredDerived.append(contentsOf: items.filter { $0 != reading })
                otherDerived.append(contentsOf: items.filter { $0 == reading })
            } else if KanaKanjiConverter.inflectionFamilyLeadPreferenceByReadingPrefix[baseReading].map({ reading.hasPrefix($0) }) == true,
                let lead = items.first(where: { $0 != reading }) {
                // 族の先頭の表記だけを前に出す(行きたくない)。残り(逝き/往き/去き)は元の位置のままにして、
                // 別の族の常用の表記(生きたくない)を 2 番めに残す(定数コメント参照。3957)
                preferredDerived.append(lead)
                otherDerived.append(contentsOf: items.filter { $0 != lead })
            } else if isRareBaseReading {
                rareBaseDerived.append(contentsOf: items)
            } else {
                otherDerived.append(contentsOf: items)
            }
        }
        derived.append(contentsOf: preferredDerived)
        derived.append(contentsOf: otherDerived)
        derived.append(contentsOf: rareBaseDerived)

        // て形など活用形そのものに seed があり、その後に補助動詞連鎖(みて/おいて 等)が続く派生(よんでみて)は、
        // seed の並び(よんで=読んで/呼んで)で揃える。基底の読みが別々(よぶ/よむ)なので基底 seed では拾えず、
        // 辞書順(呼ぶ族先行)のまま 呼んでみて が先頭だった(もよんでみてね→も呼んでみてね。ユーザ報告 2910)
        return Array(Self.reorderingDerivedBySeededPrefix(uniqueCandidates(from: derived), reading: reading).prefix(limit))
    }

    // 読みの真の接頭部分に seed があれば、その seed 表層で始まる派生候補を seed の順に並べ直す(相対位置は先頭の候補の位置)
    static let seededPrefixTeFormTailHeads: [String] = ["み", "おい", "おき", "おく", "い", "しま", "あ", "くだ", "ちゃ", "じゃ", "ほし", "も", "は", "ね", "よ", "な"]

    static func reorderingDerivedBySeededPrefix(_ candidates: [String], reading: String) -> [String] {
        // 活用候補の列ごとに呼ばれるので確保を避ける(3096): 読みを Array にせず、分割点を String.Index で
        // 後ろから動かし、前後は Substring のまま判定する。String 化は seed を引く直前だけ
        let readingCount = reading.count
        guard readingCount >= 3 else { return candidates }
        var splitIndex = reading.index(before: reading.endIndex)
        var length = readingCount - 1
        while length >= 2 {
            let prefix = reading[..<splitIndex]
            // 対象は活用形の seed だけ: て/で形(+補助動詞連鎖 みて/おいて/います)と ない形(+終助詞 な/よ/ね)。
            // 名詞・語幹の seed(すすめ/しめ/うまそう/みえ)まで拾うと 進めて/占めています/旨そう/見えにくさ が退行した
            let tail = reading[splitIndex...]
            let isTeForm = (prefix.hasSuffix("て") || prefix.hasSuffix("で"))
                && seededPrefixTeFormTailHeads.contains(where: { tail.hasPrefix($0) })
            let isNaiForm = prefix.hasSuffix("ない") && KanaKanjiConverter.multiClauseFinalParticleReadings.contains(String(tail))
            defer {
                length -= 1
                if length >= 2 { splitIndex = reading.index(before: splitIndex) }
            }
            guard isTeForm || isNaiForm, let seedOrder = KanaKanjiSeedDictionary.seed[String(prefix)] else { continue }
            func seedRank(_ candidate: String) -> Int? {
                seedOrder.firstIndex { candidate.count > $0.count && candidate.hasPrefix($0) }
            }
            let indices = candidates.indices.filter { seedRank(candidates[$0]) != nil }
            guard indices.count >= 2, let first = indices.first else { return candidates }
            // seed に並ぶ語のグループを、先頭メンバーの位置にまとめて置く(お紅な/お暮れないな のような接頭辞派生を
            // 間に挟まない。おくれないな。2910)
            let group = indices.map { candidates[$0] }.sorted { seedRank($0)! < seedRank($1)! }
            let rest = candidates.enumerated().filter { !indices.contains($0.offset) }.map { $0.element }
            return Array(rest[0..<first]) + group + Array(rest[first...])
        }
        return candidates
    }

    // 基底読み族(=活用ルール)単位のグループ列。並びは inflectionCandidates と同一
    // (行く不規則→ルール定義順、族内は orderedDerivationBaseCandidates の seed/辞書順)で、
    // 族をまたぐ重複は先着に寄せる。連文節 b2 の「未代表族の追加供給」(はったら=はう系が
    // TopK を占有して はる系(貼った/張った)が供給されない、基底読み間順序の5例目)にだけ
    // 使う — 単文節の並び(既存の語別調整が乗っている)には影響させない(2423)。
    func inflectionCandidateFamilies(
        for reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        perFamilyLimit: Int
    ) -> [(items: [String], familyKey: Int, baseReading: String)] {
        guard reading.count >= 2, perFamilyLimit > 0 else {
            return []
        }
        var families: [(items: [String], familyKey: Int, baseReading: String)] = []
        var seen = Set<String>()

        // 連文節の格子だけが呼ぶので、学習した句は基底にしない(isLearnedClausePhrase のコメント参照。4241)
        let iku = deriveIkuIrregularCandidates(
            for: reading,
            ajoutVocabulary: ajoutVocabulary,
            initialAjoutVocabulary: initialAjoutVocabulary,
            systemCandidateMode: systemCandidateMode,
            excludingLearnedClausePhraseBases: true
        ).filter { seen.insert($0).inserted }
        if !iku.isEmpty {
            // 行く不規則は LM 代表値を 行く の unigram で測る
            let ikuKey = store.wordLMUnigramCosts(for: ["行く"])["行く"] ?? Int.max
            families.append((items: Array(iku.prefix(perFamilyLimit)), familyKey: ikuKey, baseReading: "いく"))
        }

        for ruleIndex in Self.candidateInflectionRuleIndices(forReadingEndingWith: reading.last) {
            let rule = Self.allInflectionRules[ruleIndex]
            let (rawItems, familyKey) = derivedCandidates(
                for: reading,
                rule: rule,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode,
                excludingLearnedClausePhraseBases: true
            )
            // かな識別は除外(b2b の追加供給はかなを扱わないため、枠(perFamilyLimit)を
            // かなが潰して 貼ったら が切られるのを防ぐ)
            let items = rawItems.filter { $0 != reading && seen.insert($0).inserted }
            if !items.isEmpty {
                let baseReading = removingSuffix(reading, suffix: rule.readingSuffix)
                    .map { $0 + rule.baseReadingSuffix } ?? ""
                families.append((
                    items: Array(items.prefix(perFamilyLimit)),
                    familyKey: familyKey,
                    baseReading: baseReading
                ))
            }
        }
        return families
    }

    func adjectiveGaruCandidates(
        for reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        limit: Int
    ) -> [String] {
        guard reading.count >= 3,
            limit > 0 else {
            return []
        }

        var derived: [String] = []

        for form in Self.adjectiveGaruInflectionForms where reading.hasSuffix(form.readingSuffix) {
            guard let readingStem = removingSuffix(reading, suffix: form.readingSuffix),
                !readingStem.isEmpty else {
                continue
            }

            // 形容動詞の語幹+がる(嫌がって/不思議がって。3717、ユーザ指定)。許可リストに語幹の読み(いや→嫌)で載せた語だけ。
            // 活用する語(暑い 等の い形容詞・動詞)は除く(読み あつい に がって が付いた 暑いがって を作らない)
            let stemMetadata = adjectiveGaruMetadata(for: readingStem)
            if stemMetadata.hasMetadata, !stemMetadata.allowedCandidates.isEmpty {
                let stemClassMap = inflectionMetadata(for: readingStem).classMap
                for candidate in candidatesForReading(
                    readingStem,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                ) where stemMetadata.allowedCandidates.contains(candidate) && stemClassMap[candidate] == nil {
                    derived.append(candidate + form.outputSuffix)
                }
            }

            let baseReading = readingStem + "い"
            let baseCandidates = candidatesForReading(
                baseReading,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode
            )

            guard !baseCandidates.isEmpty else {
                continue
            }

            let metadata = inflectionMetadata(for: baseReading)
            let semanticMetadata = adjectiveGaruMetadata(for: baseReading)

            guard semanticMetadata.hasMetadata,
                !semanticMetadata.allowedCandidates.isEmpty else {
                continue
            }

            let userCandidateSet = Set(
                combinedUserCandidates(
                    for: baseReading,
                    ajoutVocabulary: ajoutVocabulary
                ) + (initialAjoutVocabulary[baseReading] ?? [])
            )

            for candidate in baseCandidates {
                let resolvedClass = resolvedInflectionClass(
                    for: candidate,
                    baseReading: baseReading,
                    systemClassMap: metadata.classMap,
                    userCandidateSet: userCandidateSet
                )

                guard resolvedClass == InflectionClass.adjectiveI,
                    semanticMetadata.allowedCandidates.contains(candidate),
                    candidate.hasSuffix("い") else {
                    continue
                }

                let candidateStem = String(candidate.dropLast(1))
                derived.append(candidateStem + form.outputSuffix)
            }
        }

        return Array(uniqueCandidates(from: derived).prefix(limit))
    }

    func deriveIkuIrregularCandidates(
        for reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        excludingLearnedClausePhraseBases: Bool = false
    ) -> [String] {
        var results: [String] = []

        for irregularSuffix in Self.ikuIrregularInflectionSuffixes {
            guard let stem = removingSuffix(reading, suffix: irregularSuffix) else {
                continue
            }

            let baseReading = stem + "く"
            for candidate in candidatesForReading(
                baseReading,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode
            ) where candidate.hasSuffix("行く") {
                if excludingLearnedClausePhraseBases, isLearnedClausePhraseBase(candidate, baseReading: baseReading) {
                    continue
                }
                let prefix = String(candidate.dropLast("行く".count))
                results.append(prefix + "行" + irregularSuffix)
            }
        }

        return results
    }

    // 戻り値の familyKey = 実際に派生へ寄与した基底表層の LM unigram 最小値(かな識別も
    // 寄与すれば含む)。連文節 b2b の「未代表族の追加供給」の優劣ゲートにだけ使う。
    // 関西弁・口語の否定縮約(する→せん 系)。文語サ変ゲート(derivedCandidates)で参照
    static let kansaiContractionReadingSuffixes: Set<String> = [
        "せん", "せんかった", "せんかったら", "せんで", "せえへん", "せーへん", "せえへんかった", "しいひん"
    ]
    // 関西弁の否定縮約(ん/んかった/んかったら、サ変 せん系)の全読み接尾辞。稀な読みの動詞には組まない
    // ゲート(derivedCandidates)で参照する。ユーザ指摘(2721): 選る/彫る(える)の 選らん/彫らん は
    // 書き言葉で使わず、えらん 等で常用語(選ぶ)の候補列を汚すだけ。知る/分かる 等の常用動詞は残す
    static let kansaiNegativeContractionSuffixes: Set<String> = {
        var set = kansaiContractionReadingSuffixes
        for pattern in consonantStemPatterns {
            for tail in ["ん", "んかった", "んかったら", "へん", "へんかった", "へんかったら"] {
                set.insert(pattern.aForm + tail)
            }
        }
        set.formUnion(consonantStemRuNnaiContractionSuffixes)
        set.formUnion(vowelStemKansaiHenSuffixes)
        set.formUnion(vowelStemKansaiLongHenSuffixes)
        // 一段の る→ん(食べん/見ん)も同じ。稀な 干る/簸る/乾る(ひる)の 干ん/簸ん が 〜品(ひん)の読みに割り込み、
        // おかいどくひん が おかいどく干ん、わからひん が わから干ん だった(4050、ユーザ報告)
        set.formUnion(vowelStemRuNContractionSuffixes)
        return set
    }()
    static let vowelStemRuNContractionSuffixes: Set<String> = ["ん", "んかった", "んかったら", "んで"]
    // 一段の語幹 1 かなの 〜へん/〜ひん は伸ばした形(見いひん/寝えへん/出えへん。3727)。語幹 1 かなのときだけ作る
    static let vowelStemKansaiLongHenSuffixes: Set<String> = ["いひん", "いひんかった", "えへん", "えへんかった"]
    // 一段の 連用形+まい/っこない/っぷり(負けまい/できっこない/食べっぷり。4112)は語幹 2 かな以上。語幹 1 かな(みまい/いまい/ねまい)は
    // 同じ読みの語(見舞い/今井)を跨ぐ
    static let vowelStemLongStemOnlySuffixes: Set<String> = ["まい", "っこない", "っぷり"]
    // 一段の関西の打ち消し 〜へん/〜ひん(食べへん/できへん。3726)。語幹 1 かなの動詞(得る/寝る/出る)には組まない:
    // えへん(咳払い)が 得へん になった。1 かなの語幹は 寝えへん/出えへん/見いひん と伸ばして言うのがふつう
    static let vowelStemKansaiHenSuffixes: Set<String> = ["へん", "へんかった", "ひん", "ひんかった"]
    // 五段ら行の口語縮約 らない→んない(わかんない/変わんない。2887)。稀な動詞の同ゲートに加え、語幹 1 かなの
    // 動詞(蹴る→蹴んない/刈る→刈んない/遣る→やんない)には組まない: けんない/かんない の候補列に
    // 蹴んない/刈んない が混ざり、県内/管内 が先頭から落ちた(全網テストで検出)
    static let consonantStemRuNnaiContractionSuffixes: Set<String> = [
        "んない", "んなかった", "んなくて", "んなくちゃ", "んなきゃ", "んなければ", "んねえ"
    ]
    // 名詞・副詞・助詞+終助詞 ねえ が普通の読み。五段の否定(敷かねえ/忌まねえ/居着かねえ/刈らねえ/待たねえ)を組まない(4224)。
    // それしかねえ が それ敷かねえ になった
    static let particleNeeReadings: Set<String> = ["しかねえ", "いまねえ", "いつかねえ", "からねえ", "またねえ"]

    // ウ音便の五段う動詞(促音便形 った/って を作らず、うた/うて が正)。
    // 現代語で頻出の 問う/請う/乞う を中心に、辞書に載る同型のみ
    static let uEuphonicConsonantStemUSurfaces: Set<String> = ["問う", "請う", "乞う", "訪う", "厭う", "恋う"]

    // 学習語彙にある句(isLearnedClausePhrase)の基底かどうか。学習語彙の引きを先にして、句の判定は該当があるときだけ
    func isLearnedClausePhraseBase(_ candidate: String, baseReading: String) -> Bool {
        guard baseReading.count >= Self.learnedClausePhraseMinReadingCount,
            let learned = store.learnedDictionary()[baseReading], learned.contains(candidate) else {
            return false
        }
        return isLearnedClausePhrase(reading: baseReading, surface: candidate)
    }

    func derivedCandidates(
        for reading: String,
        rule: InflectionRule,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        excludingLearnedClausePhraseBases: Bool = false
    ) -> (items: [String], familyKey: Int) {
        // 空の readingSuffix は「読み全体が語幹」を意味する(一段の連用形: たべ→食べる の 食べ)。
        // removingSuffix は空文字を弾くのでここで分ける(2026-08-27)
        let readingStem: String
        if rule.readingSuffix.isEmpty {
            // 一段の連用形は opt-in の基底読みだけ(全一段に開くと 溜め/占め 等が
            // 既存の並びを崩す。ため→為 が 溜め に、買い占めよね が 買いしめよね に退行した)
            guard Self.vowelStemContinuativeNounBaseReadings.contains(reading + rule.baseReadingSuffix)
                || Self.vowelStemContinuativeSuppliedForEmptyStem(reading, wordCostsAreNegligible: { Self.wordCostsAreNegligible(store.wordCosts(for: reading)) }) else {
                return ([], Int.max)
            }
            readingStem = reading
        } else if let stem = removingSuffix(reading, suffix: rule.readingSuffix) {
            readingStem = stem
        } else {
            return ([], Int.max)
        }

        if readingStem.isEmpty,
            !Self.emptyStemAllowedBaseReadingSuffixes.contains(rule.baseReadingSuffix) {
            return ([], Int.max)
        }

        // 五段の裸の連用形は語幹 3 かな以上、かつ読みに辞書語が無いときだけ(複合動詞 誘い出し/思い出し の
        // 供給欠落の穴埋め。定義コメント参照。3250)。点数は経路ごとに加算されるので、辞書語がある読みに派生を
        // 重ねると 物語り(辞書 rank1 + 派生)が 物語 を抜く。辞書語のある読みに「辞書に無い表層だけ」を足す案(3252)は、
        // 連文節で派生の定額(7200/助詞直後 5000)が辞書語の word_cost を下回り、でもいい→でも言い/のみはじめ→喫み始め/
        // 貸した→課した など 41 件が退行したので撤回。へり→減り のような欠落は seed で供給する
        if rule.readingSuffix.count == 1,
            Self.consonantStemBareContinuativeRuleKeys.contains(rule.readingSuffix + "\t" + rule.baseReadingSuffix),
            readingStem.count < Self.consonantStemBareContinuativeMinimumStemLength || !store.wordCosts(for: reading).isEmpty {
            return ([], Int.max)
        }
        // らない→んない 縮約は語幹 2 かな以上(定義コメント参照。2887)
        if rule.baseReadingSuffix == "る", Self.consonantStemRuNnaiContractionSuffixes.contains(rule.readingSuffix),
            readingStem.count < 2 {
            return ([], Int.max)
        }
        // 一段の 〜へん/〜ひん は語幹 2 かな以上(定義コメント参照。3726)
        if rule.baseReadingSuffix == "る", Self.vowelStemKansaiHenSuffixes.contains(rule.readingSuffix),
            readingStem.count < 2 {
            return ([], Int.max)
        }
        if rule.baseReadingSuffix == "る", Self.vowelStemKansaiLongHenSuffixes.contains(rule.readingSuffix),
            readingStem.count != 1 {
            return ([], Int.max)
        }
        // 一段の 〜まい/〜っこない/〜っぷり は語幹 2 かな以上(みまい=見舞い、いまい=今井 を跨がない。4112)
        if rule.baseReadingSuffix == "る", Self.vowelStemLongStemOnlySuffixes.contains(rule.readingSuffix),
            readingStem.count < 2 {
            return ([], Int.max)
        }
        // サ変名詞の関西の打ち消し(勉強せん。3727)は、読み全体が辞書の語(耳下腺/回線/環状線/新幹線)のときは作らない。
        // じかせんが が 磁化せんが、かいせん の候補に 飼いせん が入った(全網で検出)
        if rule.baseReadingSuffix.isEmpty, Self.kansaiContractionReadingSuffixes.contains(rule.readingSuffix),
            !store.wordCosts(for: reading).isEmpty {
            return ([], Int.max)
        }

        let baseReading = readingStem + rule.baseReadingSuffix
        // 一段命令形(ろ/よ)の除外(2026-08-27): 居ろ/射ろ 等は同音語(色/意呂)を跨ぐ実害が
        // 命令形の利便を上回る
        if (rule.readingSuffix == "ろ" || rule.readingSuffix == "よ"),
            rule.baseReadingSuffix == "る",
            Self.vowelStemImperativeDeniedBaseReadings.contains(baseReading) {
            return ([], Int.max)
        }
        // 形容詞の 連用+する(くして/くしても。3778)は ない(無い)には組まない。かな なくして が 失くす/亡くす の活用
        // (財布をなくして)を塞ぐ
        if baseReading == "ない", rule.readingSuffix.hasPrefix("くし") {
            return ([], Int.max)
        }
        if rule.readingSuffix.hasSuffix("ねえ"), Self.particleNeeReadings.contains(reading) {
            return ([], Int.max)
        }

        // 関西弁の否定縮約は、この読みでは稀な動詞(word_cost が収穫底値 10000 以上:
        // える→選る 10096 / 彫る 11052。知る 7155 / 分かる 6927 は常用)には組まない(2721)
        let isKansaiNegativeContraction = Self.kansaiNegativeContractionSuffixes.contains(rule.readingSuffix)
        // 一段の命令形+引用 って(見ろって/食べろって)も、この読みで稀な動詞(word_cost 9500 以上: 干る 9957/簸る 9897/乾る 9957。
        // 着る 9378/似る 9261 は常用)には組まない。ひろって が 干ろって/簸ろって/乾ろって で 拾って より前だった(3771、ユーザ報告)
        // 一段の る→ん(干ん/簸ん)も同じ 9500 の基準(干る 9957/簸る 9897 は収穫底値 10000 を下回り、関西の縮約の門を通っていた。4050)
        let isVowelStemImperativeQuote = (rule.readingSuffix == "ろって" || Self.vowelStemRuNContractionSuffixes.contains(rule.readingSuffix))
            && rule.baseReadingSuffix == "る"
        let baseWordCostsForKansaiGate = isKansaiNegativeContraction || isVowelStemImperativeQuote ? store.wordCosts(for: baseReading) : [:]
        var baseCandidates = candidatesForReading(
            baseReading,
            ajoutVocabulary: ajoutVocabulary,
            initialAjoutVocabulary: initialAjoutVocabulary,
            systemCandidateMode: systemCandidateMode
        ).filter {
            // カタカナ強調の語幹(ウマい 等)は合成前に弾く(postfix 語幹と同じ判定。2402)
            !isKatakanaEmphasisBaseCandidate($0, reading: baseReading)
                // 連濁収穫の動詞基底(どる→取る 等)も派生させない(定義コメント参照。2419)
                && !isSequentialVoicingHarvestVerbBase($0, baseReading: baseReading)
                // 稀な読みの動詞には関西弁縮約を組まない(上の定義コメント参照。2721)
                && !(isKansaiNegativeContraction
                    && (baseWordCostsForKansaiGate[$0] ?? 0) >= CandidateScore.harvestTierWordCostFloor)
                // 稀な一段動詞には 命令形+って を組まない(上の定義コメント参照。3771)
                && !(isVowelStemImperativeQuote
                    && (baseWordCostsForKansaiGate[$0] ?? 0) >= Self.vowelStemImperativeQuoteMaxBaseWordCost)
                // 関西弁縮約(せん/せんで 等)は文語調の漢語一字サ変(有する/科する/幽する)とは
                // 組まない — ゆうせんで→有せんで が 優先で を乗っ取っていた(2614)。
                // 勉強する 等の語幹2字以上はそのまま(掃除せんで は自然な口語)
                && !(Self.kansaiContractionReadingSuffixes.contains(rule.readingSuffix)
                    && rule.baseReadingSuffix == "する"
                    && $0.hasSuffix("する") && $0.count == 3
                    && ($0.first.map { !("ぁ"..."ん").contains($0) && !("ァ"..."ヶ").contains($0) } ?? false))
                // サ変名詞の側(勉強せん。3727)も 1 字の名詞(害/得)とは組まない(がいせん→害せん にしない)
                && !(Self.kansaiContractionReadingSuffixes.contains(rule.readingSuffix)
                    && rule.baseReadingSuffix.isEmpty && $0.count < 2)
                // サ変名詞 揣摩(しま)は、活用形の読みが する の丁寧形と丸ごと重なる(しま+せん=しません、しま+して=しまして、
                // しま+した=しました)。しません/それはしません/しませんでした が 揣摩せん… になっていた(4011)。名詞の 揣摩 は残す
                && !(rule.baseReadingSuffix.isEmpty && baseReading == "しま" && $0 == "揣摩")
        }
        // 学習した句(皿に遅れる)は、連文節の格子では活用の基底にしない(isLearnedClausePhrase のコメント参照。4241)
        if excludingLearnedClausePhraseBases, baseReading.count >= Self.learnedClausePhraseMinReadingCount,
            store.learnedDictionary()[baseReading] != nil {
            baseCandidates.removeAll { isLearnedClausePhraseBase($0, baseReading: baseReading) }
        }

        guard !baseCandidates.isEmpty else {
            return ([], Int.max)
        }

        // 基底候補の並びを整える(seed順+かな識別のLM昇格/降格。postfix語幹と共通ヘルパ)。
        baseCandidates = orderedDerivationBaseCandidates(baseCandidates, reading: baseReading)
        // サ変名詞の語幹(きふ)から作る活用は、語幹に seed が無く 〜する に seed があればその順にそろえる。
        // きふして(seed)は 寄附 先頭なのに、seed の無い きふしてた/きふしました は 語幹の辞書順で 寄付 先頭だった
        // (4044、ユーザ指定: 活用はすべて 3772 の判定 寄附/寄付/記譜/帰府 の順)
        if rule.baseReadingSuffix.isEmpty, rule.allowedClasses == .suru,
            KanaKanjiSeedDictionary.seed[baseReading] == nil,
            let suruSeed = KanaKanjiSeedDictionary.seed[baseReading + "する"] {
            let stems = suruSeed.compactMap { $0.hasSuffix("する") ? String($0.dropLast(2)) : nil }.filter { baseCandidates.contains($0) }
            if !stems.isEmpty {
                let stemSet = Set(stems)
                baseCandidates = stems + baseCandidates.filter { !stemSet.contains($0) }
            }
        }

        let metadata = inflectionMetadata(for: baseReading)
        // 追加語彙(sacoche/misc.plist 等=initialAjoutVocabulary)も手動追加と同様にサ変推論の対象に
        // 含める。以前は「本当の手動追加分のみ」に絞っていたが、まかいぞうしてる→魔改造してる
        // のような追加語彙由来サ変名詞の活用が導出できず、し→市 等の誤分割だけが残っていた。
        // 暴発は inferredSahen 側のゲート(isLikelySuruVerbPhraseStem 等)で抑えられており、
        // そもそも該当読み(Xしてる)を打った時しか発動しない。
        // 追加語彙の 〜する(調光する)の語幹(調光)も、語幹の読み(ちょうこう)のサ変の語として扱う。語幹を名詞として登録すると
        // 名詞の位置(病気の調光)でも強くなりすぎる。こべつにちょうこうできます が 個別に聴講できます だった(4126、ユーザ報告)
        let suruPhraseStems = rule.allowedClasses == .suru
            ? ((initialAjoutVocabulary[baseReading + "する"] ?? []) + (ajoutVocabulary[baseReading + "する"] ?? [])).compactMap { $0.hasSuffix("する") ? String($0.dropLast(2)) : nil }.filter { !$0.isEmpty && !containsHiragana($0) }
            : []
        let initialCandidatesForBase = Set(initialAjoutVocabulary[baseReading] ?? []).union(suruPhraseStems)
        let initialOrUserCandidateSet = Set(
            combinedUserCandidates(
                for: baseReading,
                ajoutVocabulary: ajoutVocabulary
            )
        ).union(initialCandidatesForBase)
        let userOwnCandidateSet = initialOrUserCandidateSet
        // 学習しただけの候補(追加語彙には無い)。辞書の名詞を学習で選んだだけではサ変にしない(inferredSuruVerbInflectionClass。4009)
        let learnedOnlyCandidateSet = initialOrUserCandidateSet
            .subtracting(ajoutVocabulary[baseReading] ?? [])
            .subtracting(initialCandidatesForBase)
        var results: [String] = []
        var contributingBases: [String] = []
        // 丁寧の意志・勧誘(〜ましょう/〜ましょうか)も意志形と同じに扱う(靄りましょう。3823)
        let isVolitionalRule = Self.volitionalReadingSuffixHeads.contains { rule.readingSuffix.hasPrefix($0) }
            || rule.readingSuffix.contains("ましょう")

        for candidate in baseCandidates {
            // 意志を持てない動詞の意志形は作らない(定数コメント参照。3255)
            if isVolitionalRule, Self.nonVolitionalVerbSurfaces.contains(candidate) {
                continue
            }
            guard let matchedSuffix = rule.firstBaseCandidateSuffix(where: { candidate.hasSuffix($0) }) else {
                continue
            }

            let resolvedClass = resolvedInflectionClass(
                for: candidate,
                baseReading: baseReading,
                systemClassMap: metadata.classMap,
                userCandidateSet: initialOrUserCandidateSet
            )

            // 追加語彙の 〜する の語幹は、同じ読みに辞書のサ変名詞(聴講)があってもサ変(推論の hasSuruNoun の門を通らない)
            let inflectionClass = resolvedClass
                ?? (suruPhraseStems.contains(candidate) ? InflectionClass.suru : nil)
                ?? inferredSuruVerbInflectionClass(
                    for: candidate,
                    baseReading: baseReading,
                    rule: rule,
                    userCandidateSet: userOwnCandidateSet,
                    learnedOnlyCandidateSet: learnedOnlyCandidateSet
                )
                ?? inferredExplicitSuruInflectionClass(
                    for: candidate,
                    rule: rule
                )

            // 補助クラス(いる=一段 等、sqlite が1クラスしか持てない同表記多クラス語の補完)
            // も許可判定に含める。sqlite に無い seed 供給のみの基底(かかれる→書かれる)は
            // 本クラスが nil なので、補助クラスの許可分をそのまま採用する(2784)
            let supplementaryClasses = Self.supplementaryInflectionClassesByReading[baseReading]?[candidate] ?? []
            guard let inflectionClass = inflectionClass
                    ?? supplementaryClasses.first(where: { rule.allowedClasses.contains(className: $0) }),
                rule.allowedClasses.contains(className: inflectionClass)
                    || rule.allowedClasses.intersects(classNames: supplementaryClasses) else {
                continue
            }

            // い形容詞「いい」は語幹活用しない(連用・過去は よ- 系: よく/よかった)。
            // いい 基底からの派生(良く/善く(いく)、良かった(いかった) 等の非標準形)は
            // 作らない — いくかちないね に 善く勝ないね が混ざる誤供給の一般対策(2434)
            if baseReading == "いい", inflectionClass == InflectionClass.adjectiveI {
                continue
            }
            // 得る/獲る の うる 読みは文語(現代語は える)。一段として登録されているため語幹「う」
            // から 得てる/獲てる/得て のような現代語では使わない活用が作られ、うてる→打てる を
            // 押し下げていた(いい 基底の除外と同型の一般対策。2494)。
            // える 読みの 得る/獲る は無傷なので 得られる/得ています 等は従来どおり作れる。
            if baseReading == "うる", inflectionClass == InflectionClass.vowelStem {
                continue
            }
            // ウ音便動詞(問う/請う/乞う/訪う/厭う/恋う)は促音便形を作らない。
            // 正しくは 問うた/問うて(ウ音便)で、consonantStem-u の機械適用が 問った/問って を
            // 誤生成し とった/とって系の上位に紛れ込んでいた(ユーザ報告 2643)
            if inflectionClass == InflectionClass.consonantStemU,
                rule.outputCandidateSuffix.hasPrefix("っ"),
                Self.uEuphonicConsonantStemUSurfaces.contains(candidate) {
                continue
            }

            // かな識別(候補==基底読み)の語幹に補助形容詞の漢字「易い」は付けない。おい易い/よみ易い/つかい易い のような
            // 交ぜ書きの誤供給(ユーザ報告 2916)。漢字表記の基底(読む→読み易い)は従来どおり。
            // 「方」(やり方)と「始める」(やり始める)はかな語幹でも正書なので対象外
            if candidate == baseReading, rule.outputCandidateSuffix.contains("易") {
                continue
            }

            let stem = String(candidate.dropLast(matchedSuffix.count))
            results.append(stem + rule.outputCandidateSuffix)
            contributingBases.append(candidate)
        }

        // サ変名詞の派生順を辞書形(基底+する)の LM 頻度で揃える(2731)。基底名詞の順(てき: 的/敵/適)は
        // 名詞としての頻度で、サ変としての頻度(適する 6641 は LM 既知、敵する は未収録)と食い違う。
        // てきする は 適する の unigram で 適 が先頭になるのに てきしている/てきした は 敵 先頭だった。
        // 辞書形の unigram を持つ基底を安い順に前へ、持たない基底とかな識別は従来順のまま後ろに。
        // seed のある基底読みは人手の並びを優先して触らない
        // する単独動詞の規則群(基底読み Xする、基底候補 適する/敵する)と、サ変名詞の規則群(基底読み X、
        // 基底候補 適/敵)の両方に効かせる(定義順で前者が先に並び、先着 dedupe で順が決まる)
        // 文語サ変(基底 Xす: 敵す/適す、五段サ行の規則)も同じ語なので 現代語の Xする の頻度で並べる。
        // 定義順では五段サ行の規則(した/す)が する の規則より先に並び、てきした→敵した が先着していた
        let isSuruDictionaryFormBase = rule.baseReadingSuffix == "する"
        let isClassicalSuBase = rule.baseReadingSuffix == "す"
        // seed の有無は名詞語幹(なんとか)でも見る: する単独動詞群の基底読み(なんとかする)には seed が無いため、
        // 名詞側の seed(なんとか→かな先頭)を無視して 何とかしろ が先頭になっていた(2739)
        let suruVerbNounReading: String = isSuruDictionaryFormBase ? String(baseReading.dropLast(2))
            : (isClassicalSuBase && baseReading.hasSuffix("す") ? String(baseReading.dropLast()) : baseReading)
        if rule.baseReadingSuffix.isEmpty || isSuruDictionaryFormBase || isClassicalSuBase,
            isClassicalSuBase || rule.allowedClasses.contains(className: InflectionClass.suru),
            results.count >= 2,
            KanaKanjiSeedDictionary.seed[baseReading] == nil,
            KanaKanjiSeedDictionary.seed[suruVerbNounReading] == nil {
            func dictionaryForm(_ base: String) -> String {
                if isSuruDictionaryFormBase { return base }
                if isClassicalSuBase { return base.hasSuffix("す") ? String(base.dropLast()) + "する" : base }
                return base + "する"
            }
            let dictionaryForms = contributingBases.filter { $0 != baseReading }.map(dictionaryForm)
            let unigramCosts = store.wordLMUnigramCosts(for: dictionaryForms)
            var known: [(cost: Int, index: Int)] = []
            var others: [Int] = []
            for (index, base) in contributingBases.enumerated() {
                if base != baseReading, let cost = unigramCosts[dictionaryForm(base)] {
                    known.append((cost, index))
                } else {
                    others.append(index)
                }
            }
            if !known.isEmpty {
                let order = known.sorted { $0.cost != $1.cost ? $0.cost < $1.cost : $0.index < $1.index }.map(\.index) + others
                if order != Array(results.indices) {
                    results = order.map { results[$0] }
                    contributingBases = order.map { contributingBases[$0] }
                }
            } else if Self.inflectionNounUnigramOrderReadings.contains(suruVerbNounReading) {
                // 辞書形(Xする)が LM に 1 つも無い読みの、名詞 unigram による並べ替え(定数コメント参照)
                let nounCosts = store.wordLMUnigramCosts(for: contributingBases.filter { $0 != baseReading })
                var nounKnown: [(cost: Int, index: Int)] = []
                var nounOthers: [Int] = []
                for (index, base) in contributingBases.enumerated() {
                    if base != baseReading, let cost = nounCosts[base] {
                        nounKnown.append((cost, index))
                    } else {
                        nounOthers.append(index)
                    }
                }
                if nounKnown.count >= 2 {
                    let order = nounKnown.sorted { $0.cost != $1.cost ? $0.cost < $1.cost : $0.index < $1.index }
                        .map(\.index) + nounOthers
                    if order != Array(results.indices) {
                        results = order.map { results[$0] }
                        contributingBases = order.map { contributingBases[$0] }
                    }
                }
            }
        }

        // 文語サ変(基底 Xす)の派生順は、対応する Xする の seed に従わせる(2740)。そうしちゃう は す 群(奏す/そうす)が
        // する 群(seed: そうする/奏する)より先に走って 奏しちゃう が先着していた
        if isClassicalSuBase, results.count >= 2,
            let suruSeed = KanaKanjiSeedDictionary.seed[suruVerbNounReading + "する"] {
            func seedIndex(_ base: String) -> Int {
                guard base.hasSuffix("す") else { return Int.max }
                return suruSeed.firstIndex(of: String(base.dropLast()) + "する") ?? Int.max
            }
            let order = contributingBases.indices.sorted { lhs, rhs in
                let li = seedIndex(contributingBases[lhs]), ri = seedIndex(contributingBases[rhs])
                return li != ri ? li < ri : lhs < rhs
            }
            if order != Array(results.indices) {
                results = order.map { results[$0] }
                contributingBases = order.map { contributingBases[$0] }
            }
        }

        let familyKey = contributingBases.isEmpty
            ? Int.max
            : (store.wordLMUnigramCosts(for: contributingBases).values.min() ?? Int.max)
        return (results, familyKey)
    }

    func inflectionMetadata(for reading: String) -> (classMap: [String: String], hasMetadata: Bool) {
        store.systemInflectionMetadata(for: reading)
    }

    // 語+助詞 1 字の読み(ことの/くにが/やまは/いまに)の単文節で、助詞を名前の字に吸った稀な語が先頭に来ていた(4024、BCCWJ の上位 3000 の
    // 名詞に の/を/が/は/に を付けた洗い出し。区切りが違う 250 読み)。こと+の→古藤野、とき+の→時野、くに+が→国賀、いみ+の→イミノ、
    // やま+は→ヤマハ、いま+に→今仁 のように、名字・名前・地名の 野/乃/ノ・賀/ガ・ハ・ニ/仁/谷 が助詞を吸っている。
    // 先頭がこの字で終わり、その語が辞書で稀(語のコスト 9000 以上か無い。カタカナは問わない)なら、語だけの読みの先頭+助詞(事の/国が)を先頭にする。
    // 絵画/会派/雑煮/銀河 のような普通の語(助詞と同じ音の字で終わる)は、字が表に無いか、語のコストが低いので変えない
    static let particleAbsorbingNameCharacters: [Character: Set<Character>] = [
        "の": ["野", "乃", "ノ"], "が": ["賀", "ガ"], "は": ["ハ"], "に": ["ニ", "仁", "谷"],
    ]
    static let particleAbsorbedNameMinWordCost = 9000
    static let particleAbsorbedRareWordMinWordCost = 9500
    func particleAbsorbedNameLead(reading: String, current: [String], mode: KanaKanjiCandidateSourceMode) -> String? {
        guard reading.count >= 3, let particle = reading.last,
            let absorbing = Self.particleAbsorbingNameCharacters[particle],
            let top = current.first, let topLast = top.last, !top.hasSuffix(String(particle)) else {
            return nil
        }
        // 並びを決めてある読み(seed。でんじは=電磁波、いんしょうは=印象派、おかの=岡野 の二段構え)は触らない
        guard KanaKanjiSeedDictionary.seed[reading] == nil, KanaKanjiSeedDictionary.exactReadingOnlySeed[reading] == nil else {
            return nil
        }
        let isKatakana = top.allSatisfy { ("ァ"..."ヺ").contains($0) || $0 == "ー" }
        let cost = store.wordCosts(for: reading)[top] ?? Int.max
        // 名前の字で終わる稀な語か、字を問わずごく稀な語(芳葩/偃臥/懸河/別駕/天耳。語のコスト 9500 以上)
        let absorbedByName = absorbing.contains(topLast) && (isKatakana || cost >= Self.particleAbsorbedNameMinWordCost)
        guard absorbedByName || cost >= Self.particleAbsorbedRareWordMinWordCost else {
            return nil
        }
        let base = String(reading.dropLast())
        guard let baseTop = candidates(for: base, limit: 12, systemCandidateMode: mode).first else {
            return nil
        }
        let lead = baseTop + String(particle)
        return lead == top ? nil : lead
    }

    // 語+助詞 1 字(の/を/が/は/に)の読みで、先頭を 語だけの読みの先頭+助詞 にそろえる語の読み(4027。BCCWJ の上位 3000 の名詞に
    // 助詞を付けた洗い出しの確認表で、ユーザ確認)。ひと+は が 日とは、してき+を が して気を、そうき+を が そう気を、けが+に が 毛がに、
    // ぶし+の が 五倍子の、みず+に が みずに のように、助詞を付けると同音の別語・別の区切り・別の字種が先頭だった。
    // 表に無い読みは今までどおり(とく+に=特に、さら+に=さらに、こんにち+は=こんにちは、ひろう+の=披露の は入れ替わってよい)
    static let particleLeadFollowsSingleTopReadings: Set<String> = [
        "ひと", "くに", "かげつ", "きたい", "とりひき", "かんじゃ", "してき", "といあわせ", "ひよう", "かつよう", "うで", "こよう",
        "かしょ", "となり", "におい", "むこう", "うけつけ", "けいき", "くろう", "こい", "うりあげ", "かんし", "たべもの", "いと",
        "いくじ", "おもいで", "あかり", "そうき", "けが", "こうき", "ゆうき", "きもの", "ようじ", "ほんき", "きたく", "ぶし",
        "へた", "たいこう", "あしもと", "いな", "かじょう", "たいき", "かいてき", "きよ", "すまい", "しらべ", "こういき", "いわい",
        "かたわら", "きんこう", "ぶちょう", "あらし", "ゆうそう", "わかれ", "けいこ", "かくさ", "いらいら", "いきもの", "かたまり", "おろしうり",
        "ちゅうこ", "こさじ", "めいき", "わけ", "うえ", "みず", "ふう", "はは", "じむ", "おと", "いこう",
        "みずから", "かず", "つくり", "かあ", "ひだり", "ちゅう", "あめ", "ばか", "そら", "あに", "はる", "よそう",
        "かべ", "ながれ", "がん", "てき", "がす", "ゆえ", "かって", "うそ", "はだ", "まつり", "ういんどー",
        "おば", "かたがた", "へい", "ちず", "くせ", "なかみ", "みょう", "びん", "げん", "かっと", "すたー", "まちづくり",
        "ぴあの", "いたく", "とい", "こうほう", "よめ", "みす", "ごむ", "ふこう", "たおる", "びよう", "ぺん", "がら",
        "つめ", "ばら", "たな", "しょうほう", "たまねぎ", "まね", "こめ", "おに", "たに", "ふくそう", "ふい", "さと",
        "どうほう", "こうへい", "もも", "すみ", "もち", "まゆ", "えび", "しらせ", "はで", "こんびに", "たいない", "おくれ",
        "なじみ", "そば",
    ]
    // 上の表の読みのうち、そろえない助詞(みょう+が は 茗荷 のかな書き みょうが のまま)
    static let particleLeadFollowsSingleTopExcludedParticles: [String: Set<Character>] = ["みょう": ["が"]]
    // 語だけの先頭+助詞 でなく、決まった表記を先頭にする 語+助詞 の読み(語だけの先頭とは別の語。ユーザ確認 4027)
    static let particleLeadOverrides: [String: String] = [
        "あんに": "暗に", "おきを": "沖を", "いきが": "息が",
        "きたの": "北の", "まつの": "松の",
    ]
    // 語+助詞 の読みのうち、助詞まで 1 語に吸った稀な語(ほう+は=芳葩、てん+が=典雅、やま+の=山野、おとな+は=音那覇)が
    // 先頭だったもの(4028。同じ洗い出しの『区切りが違う』173 組の確認表で、ユーザ確認)。語だけの先頭+助詞 にそろえる。
    // 表に無い組は 1 語のまま(映画、漫画、銀河、生姜、雑煮、地上波、保守派、干物、河野、黄河、脳波、蒸し煮、トマト煮 など)
    static let particleSplitLeadReadings: Set<String> = [
        "ほうは", "ほうに", "てんが", "てんに", "えんが", "かいの", "かいは", "けんが", "あいだに", "べつが", "ともの", "ごうが",
        "だいが", "だいに", "ぶんが", "やまの", "やまが", "かんの", "かんが", "としは", "れいが", "しゃが", "もとの", "はなの",
        "しきの", "どうは", "えきが", "かみの", "さいは", "たいは", "ばんが", "そとは", "ぐんが", "いちの", "いちが", "ゆめの",
        "おくが", "しゅが", "ぜんが", "ぜんに", "くろの", "せきが", "せきは", "おとなは", "せいが", "あじの", "おうが", "おうに",
        "せんが", "くみは", "きんが", "わんが", "こしの", "こしに", "そうは", "そうに", "あきは", "かくが", "うまに",
        "ぞうは", "とうに", "ふくが", "ふくは", "もりの", "にくに", "はらの", "あかに", "だんなは", "しまの", "すいが", "すいは",
        "しんに", "かしは", "ほしの", "じえいが", "みその", "つみに", "こなは", "じょうとの", "らんが", "わきが", "わきに", "えだは",
        "あおに", "ひめの", "ひめに", "ぼうが", "ぼうは", "ぼうに", "いけの", "じんが", "かしつけが", "とくは", "すえの", "じまんが",
        "げきに", "つりに", "たての", "たては", "さまに", "くまの", "さかに", "かたなは", "こつが", "はくが", "けいが", "けいは",
        "さんが", "たきの", "しまつの", "いもの", "いもに", "りゃくが", "げつが", "うわきの", "はやしの", "きれは",
    ]
    // の+位置の名詞+助詞(のしたに=の下に。名詞を確定した後に続けて打つ形)。伸したに/野下に/熨斗谷 のように
    // の を語に吸った稀な語が先頭だった(4030、ユーザ指定)。名詞は表の表記に決める(した の単独の先頭は かな の した)
    static let positionalNounAfterNo: [String: String] = [
        "うえ": "上", "した": "下", "まえ": "前", "うしろ": "後ろ", "なか": "中", "よこ": "横", "そと": "外",
        "となり": "隣", "あいだ": "間", "おく": "奥", "まわり": "周り", "うら": "裏", "てまえ": "手前", "むこう": "向こう",
    ]
    static let positionalNounAfterNoParticles = ["から", "まで", "に", "で", "を", "が", "は", "の", "へ", "も"]
    static func positionalNounAfterNoLead(reading: String) -> String? {
        guard reading.hasPrefix("の") else {
            return nil
        }
        let rest = reading.dropFirst()
        for particle in positionalNounAfterNoParticles where rest.hasSuffix(particle) {
            if let noun = positionalNounAfterNo[String(rest.dropLast(particle.count))] {
                return "の" + noun + particle
            }
        }
        return nil
    }

    // 語+助詞 1 字の 2 番め以降も、語だけの seed の順+助詞 に並べる語(ユーザ指定 4031)。先頭は particleFollowingSingleTopLead
    // (ワイン用語優先がオンなら 櫂は)。seed の形を順に並べ、ほかの候補(会派/海波 のような助詞を吸った語)はその後ろ
    static let particleFormsInSeedOrderReadings: Set<String> = ["かい"]
    static func particleFormsInSeedOrder(reading: String, candidates: [String]) -> [String] {
        guard reading.count >= 2, let particle = reading.last, "のをがはに".contains(particle),
            particleFormsInSeedOrderReadings.contains(String(reading.dropLast())),
            let seed = KanaKanjiSeedDictionary.seed[String(reading.dropLast())], let top = candidates.first else {
            return candidates
        }
        let ordered = seed.map { $0 + String(particle) }.filter { $0 != top }
        return [top] + ordered + candidates.dropFirst().filter { !ordered.contains($0) }
    }

    func particleFollowingSingleTopLead(reading: String, mode: KanaKanjiCandidateSourceMode) -> String? {
        if let override = Self.particleLeadOverrides[reading] {
            return override
        }
        if let positional = Self.positionalNounAfterNoLead(reading: reading) {
            return positional
        }
        guard reading.count >= 2, let particle = reading.last, "のをがはに".contains(particle) else {
            return nil
        }
        let base = String(reading.dropLast())
        guard Self.particleSplitLeadReadings.contains(reading)
            || (Self.particleLeadFollowsSingleTopReadings.contains(base)
                && !(Self.particleLeadFollowsSingleTopExcludedParticles[base]?.contains(particle) ?? false)),
            // limit 1 だと後段の並べ替え(か条 を 過剰 の後ろへ回す 3435)が効かず、か条 が先頭になる
            let baseTop = candidates(for: base, limit: 12, systemCandidateMode: mode).first else {
            return nil
        }
        return baseTop + String(particle)
    }

    // 上一段の裸の連用形(4017、ユーザ報告: とじ に 閉じ が出ない)。一段の連用形(語幹)は、語幹の読みに辞書語があると
    // 供給しない(溜め/占め/始め などが既存の並びを崩した。vowelStemContinuativeNounBaseReadings のコメント)。そのため
    // 語幹の読みに名詞がある上一段(とじ=綴じ・徒事、あび=阿鼻、しんじ=神事、おうじ=王子、はじ=恥)では 閉じ/浴び/信じ/応じ/恥じ が
    // 1 つも出なかった。落ち/起き/伸び/借り は辞書に名詞の形があるので出ていた。
    // 上一段(語幹の末尾が い段)だけ、辞書が一段と申告する動詞のうち最もよく使う 1 語(語のコストが最も低い)の語幹を、単文節の
    // 最終段で 2 番めに足す。その連用形がもう出ているとき(落ち/起き/感じ/過ぎ)は足さない
    // (全部の動詞を足すと 堕ち/墜ち/経過ぎ/藉り のような稀な形が上に並んだ)。点数の段・連文節には入れない
    // (派生の定額が辞書語より安くなり、文の割れ方を変えるため)。下一段(え段)は今までどおり
    static let upperIchidanStemTailCharacters: Set<Character> = ["い", "き", "し", "ち", "に", "ひ", "み", "り", "ぎ", "じ", "び", "ぴ"]
    static let upperIchidanBareContinuativeInsertionIndex = 1
    // 連文節で足さない読み。おり は 居る の連用形のかな(家におり/〜しており)で、下り にすると 家に下り になった
    static let upperIchidanBareContinuativeMultiClauseExcludedReadings: Set<String> = ["おり"]
    func upperIchidanBareContinuatives(for reading: String) -> [String] {
        guard reading.count >= 2, let tail = reading.last, Self.upperIchidanStemTailCharacters.contains(tail) else {
            return []
        }
        let baseReading = reading + "る"
        let classMap = inflectionMetadata(for: baseReading).classMap
        guard !classMap.isEmpty else {
            return []
        }
        let wordCosts = store.wordCosts(for: baseReading)
        return systemCandidates(for: baseReading, mode: .surface).compactMap { verb -> (stem: String, cost: Int)? in
            guard classMap[verb] == InflectionClass.vowelStem, verb.hasSuffix("る"), verb.count >= 2,
                let head = verb.unicodeScalars.first, (0x4E00...0x9FFF).contains(head.value),
                let cost = wordCosts[verb], cost < CandidateScore.harvestTierWordCostFloor else {
                return nil
            }
            return (String(verb.dropLast()), cost)
        }
        .sorted { $0.cost < $1.cost }
        .map(\.stem)
    }

    // 五段の裸の連用形(4137、ユーザ報告: そのてんをのぞき に その点を除き が出ない)。五段の連用形は語幹 3 かな以上で、
    // 読みに辞書語が無いときだけ作る決まり(consonantStemBareContinuativeMinimumStemLength のコメント)のため、
    // 覗き が辞書にある のぞき では 除き が、羽吹 が辞書にある はぶき では 省き が 1 つも出なかった。
    // 上一段と同じく、最もよく使う五段動詞 1 語の連用形を単文節の最終段で 2 番めに足し、連文節では入力の終わりの格助詞の直後だけ足す
    static let godanContinuativeTailToBaseTail: [Character: (tail: String, inflectionClass: String)] = [
        "い": ("う", InflectionClass.consonantStemU), "き": ("く", InflectionClass.consonantStemKu),
        "ぎ": ("ぐ", InflectionClass.consonantStemGu), "し": ("す", InflectionClass.consonantStemSu),
        "ち": ("つ", InflectionClass.consonantStemTsu), "に": ("ぬ", InflectionClass.consonantStemNu),
        "び": ("ぶ", InflectionClass.consonantStemBu), "み": ("む", InflectionClass.consonantStemMu),
        "り": ("る", InflectionClass.consonantStemRu),
    ]
    func godanBareContinuatives(for reading: String) -> [String] {
        guard reading.count >= 2, let tail = reading.last, let mapping = Self.godanContinuativeTailToBaseTail[tail] else {
            return []
        }
        let baseReading = String(reading.dropLast()) + mapping.tail
        let classMap = inflectionMetadata(for: baseReading).classMap
        guard !classMap.isEmpty else {
            return []
        }
        let wordCosts = store.wordCosts(for: baseReading)
        let verbs = systemCandidates(for: baseReading, mode: .surface).filter { verb in
            guard classMap[verb] == mapping.inflectionClass, verb.hasSuffix(mapping.tail), verb.count >= 2,
                let head = verb.unicodeScalars.first, (0x4E00...0x9FFF).contains(head.value),
                let cost = wordCosts[verb], cost < CandidateScore.harvestTierWordCostFloor else {
                return false
            }
            return true
        }
        // よく使う順は言語モデルの費用で決める(辞書の費用では 除く 9496 が 覗く 5626 より高い。言語モデルでは 除く 4881・覗く 7537)。
        // 言語モデルに無い動詞は辞書の費用で後ろに並べる
        let unigrams = store.wordLMUnigramCosts(for: verbs)
        let forms = verbs.compactMap { verb -> (form: String, cost: Int)? in
            guard let cost = unigrams[verb] ?? wordCosts[verb].map({ $0 + 100_000 }) else {
                return nil
            }
            return (String(verb.dropLast()) + String(tail), cost)
        }
        .sorted { $0.cost < $1.cost }
        .map(\.form)
        // 足すのは、読みの辞書の候補に無く、連用形そのものが言語モデルにあって、辞書の候補のどれよりも安い形だけ。
        // 条件なしでは かし→課し(6422、菓子 5889)/いい→言い/くらい→食らい/とき→解き/むき→剥き が割り込んだ(全網で 33 件)。
        // 除き 5219 は 覗き 7590・のぞき 6896 より安い。省き は はぶき の辞書の候補(羽吹)に言語モデルの値が無いので足す
        let dictionary = systemCandidates(for: reading, mode: .surface)
        let dictionarySet = Set(dictionary)
        let formUnigrams = store.wordLMUnigramCosts(for: forms)
        // かなの読みそのもの(またがり 7216)も比べる相手に入れる(跨り 7590 が カワサキにまたがり に割り込んだ)
        let floor = store.wordLMUnigramCosts(for: dictionary + [reading]).values.min() ?? Int.max
        return forms.filter { form in
            guard !dictionarySet.contains(form), let cost = formUnigrams[form] else {
                return false
            }
            return cost < floor
        }
    }

    func adjectiveGaruMetadata(
        for reading: String
    ) -> (allowedCandidates: Set<String>, hasMetadata: Bool) {
        let metadata = store.systemCandidates(
            for: reading,
            taggedWith: KanaKanjiCandidateSourceTag.adjectiveGaru
        )

        return (
            allowedCandidates: metadata.candidates,
            hasMetadata: metadata.hasMetadata
        )
    }

    func resolvedInflectionClass(
        for candidate: String,
        baseReading: String,
        systemClassMap: [String: String],
        userCandidateSet: Set<String>
    ) -> String? {
        if let inflectionClass = systemClassMap[candidate] {
            return inflectionClass
        }

        // クラス推論はユーザ追加/追加語彙の救済用に留める。システム辞書候補に推論を許すと
        // 「その読みの用言が実在しない」読みで誤活用が生まれる — かわう(カワウ/河鵜/河う)の
        // 河う を五段う動詞と推論して 河って/河ってきて を作り、変わってきてる を逆転していた
        // (音の借用による誤活用の温床)。inflection_classes テーブルを持つ辞書では、読みに行が
        // 無いこと自体が「この読みの用言は無い」証拠なので推論しない(2465)。
        guard userCandidateSet.contains(candidate) || !store.hasSystemInflectionMetadataTable else {
            return nil
        }

        return inferredInflectionClass(for: candidate, baseReading: baseReading)
    }

    func inferredSuruVerbInflectionClass(
        for candidate: String,
        baseReading: String,
        rule: InflectionRule,
        userCandidateSet: Set<String>,
        learnedOnlyCandidateSet: Set<String> = []
    ) -> String? {
        guard rule.baseReadingSuffix.isEmpty,
            rule.allowedClasses == .suru,
            !candidate.hasSuffix("する"),
            !candidate.hasSuffix("くる"),
            !candidate.hasSuffix("来る"),
            containsKanjiOrKatakana(candidate) else {
            return nil
        }

        // 接尾 化(X化、読みが か で終わる)は生産的なサ変名詞(正規化する/効率化した)。Sudachi はこの形の 458 語に
        // サ変の印を付けていない(141 語には有る)ので、辞書語でも推論する。せいきかした が 正規化した にならず
        // 世紀かした/正気化した に割れていた(ユーザ報告 3237)。読みが け(道化)等のものは対象外
        if candidate.hasSuffix("化"), candidate.count >= 2, baseReading.hasSuffix("か"),
            containsKanji(String(candidate.dropLast())) {
            return InflectionClass.suru
        }
        // システム辞書がサ変クラス情報を持っている前提では、明示的に classMap に
        // 載っていない候補(りんご→林檎、ぶどう→葡萄 等)は「辞書がサ変ではないと判定」
        // とみなして推論しない。ユーザ追加の候補のみ推論で救済する。
        guard userCandidateSet.contains(candidate) else {
            return nil
        }
        // 学習で選んだだけの辞書の名詞(そう→層)も、辞書がサ変でないと判定した語なので推論しない。層 を学習すると
        // 層すれば/層しないと が作られ、そうすれば/そうしないと の先頭に来ていた(4009、ユーザ報告)。
        // 辞書に無い語(追加語彙の 魔改造、学習した造語)は従来どおり推論する。辞書の語かどうかは seed の供給も含めて見る
        // (層 は そう の辞書の行に無く、seed が供給している)
        // 活用の表(inflection_classes)を持つ辞書のときだけ(表が無い辞書では「表に無い=サ変でない」と言えない)
        if learnedOnlyCandidateSet.contains(candidate),
            store.hasSystemInflectionMetadataTable,
            systemCandidates(for: baseReading, mode: .lesDeux).contains(candidate) {
            return nil
        }
        // 同じ読みに辞書のサ変名詞(更新/行進/交信)が既に在るなら、pos 無しの curated(香信=椎茸)は名詞として
        // 登録されたものとみなして推論しない。こうしんされた→{更新された, 香信された, 行進された…} で椎茸の
        // 香信 がサ変化して 2 位に居た(ユーザ報告 3067)。魔改造(まかいぞう)のように辞書にサ変が無い読みは従来どおり
        if store.hasSuruNoun(reading: baseReading) {
            return nil
        }

        if !containsHiragana(candidate) {
            return InflectionClass.suru
        }

        if isLikelySuruVerbPhraseStem(candidate) {
            return InflectionClass.suru
        }

        guard Self.mixedScriptSuruVerbOptInReadings.contains(baseReading) else {
            return nil
        }

        return InflectionClass.suru
    }

    func isLikelySuruVerbPhraseStem(_ candidate: String) -> Bool {
        guard containsKanji(candidate) else {
            return false
        }

        for suffix in Self.suruVerbPhraseParticleSuffixes where candidate.hasSuffix(suffix) {
            let stem = String(candidate.dropLast(suffix.count))

            guard !stem.isEmpty,
                containsKanji(stem) else {
                continue
            }

            return true
        }

        return false
    }

    func inferredExplicitSuruInflectionClass(
        for candidate: String,
        rule: InflectionRule
    ) -> String? {
        guard rule.allowedClasses.contains(.suru),
            candidate.hasSuffix("する") else {
            return nil
        }

        return InflectionClass.suru
    }

    func inferredInflectionClass(for candidate: String, baseReading: String) -> String? {
        if candidate.hasSuffix("する") {
            return InflectionClass.suru
        }

        if candidate.hasSuffix("来る") || candidate.hasSuffix("くる") {
            return InflectionClass.kuru
        }

        if Self.consonantStemRuKanjiSuffixOverrides.contains(where: { candidate.hasSuffix($0) }) {
            return InflectionClass.consonantStemRu
        }

        if baseReading.hasSuffix("る") && candidate.hasSuffix("る") {
            if isLikelyVowelStemBaseReading(baseReading) {
                return InflectionClass.vowelStem
            }

            return InflectionClass.consonantStemRu
        }

        for pattern in Self.consonantStemPatterns where baseReading.hasSuffix(pattern.dictionaryEnding) {
            if candidate.hasSuffix(pattern.dictionaryEnding) {
                // く 終わりは い形容詞の連用形収穫(多く/近く/早く 等、クラス無しエントリ)と
                // 衝突する。同語幹の い形(おおい→多い)が adjective-i で実在するなら連用形と
                // みなし、五段く動詞の推論をしない(多く→多いた 型の非文法合成の温床)。
                if pattern.dictionaryEnding == "く" {
                    let adjectiveReading = String(baseReading.dropLast()) + "い"
                    let adjectiveCandidate = String(candidate.dropLast()) + "い"
                    let adjectiveClassMap = store.systemInflectionMetadata(for: adjectiveReading).classMap
                    if adjectiveClassMap[adjectiveCandidate] == InflectionClass.adjectiveI {
                        return nil
                    }
                }
                return pattern.inflectionClass
            }
        }

        if baseReading.hasSuffix("い") && candidate.hasSuffix("い") {
            return InflectionClass.adjectiveI
        }

        return nil
    }

    func isLikelyVowelStemBaseReading(_ reading: String) -> Bool {
        guard reading.hasSuffix("る"),
                reading.count >= 2 else {
            return false
        }

        let chars = Array(reading)
        let preRu = chars[chars.count - 2]

        return Self.iVowelKanaBeforeRu.contains(preRu)
            || Self.eVowelKanaBeforeRu.contains(preRu)
    }
}
