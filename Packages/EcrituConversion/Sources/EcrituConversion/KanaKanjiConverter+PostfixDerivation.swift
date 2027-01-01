import Foundation

// 後置(postfix)派生: 語幹+助詞/助動詞の素通り合成(quick=キャッシュ利用/BFS=完全)と、
// お/ご 丁寧接頭辞ファミリの派生。
extension KanaKanjiConverter {
    static let politePrefixPassthroughPrefixes: [String] = ["お", "ご"]
    // 読みの末尾がこれなら、それを除いた読みが用言かも確かめる(おくるわ → おくる。4125)
    static let politePrefixSentenceFinalParticles: Set<Character> = ["わ", "よ", "ね", "な", "ぞ", "さ", "か"]
    // お/ご+語幹 の合成で、語幹の LM unigram がこれより高い(=珍しい)か無いときは作らない(3395)。
    // 料理 4934 / 酒 5387 / 稽古 6455 は残り、良吏 8139・綾里(LM なし)・料り(LM なし)は落ちる。LM の無い辞書(テストの小辞書)では判定しない
    static let politePrefixStemMaxUnigramCost = 7500
    // 姓+敬称 の読みと見なす姓の、言語モデルの語の値の上限(4267。後藤 5472、五島 6109、五味 6753。尾山 7120、小神 7792 は数えない)
    static let politePrefixCommonSurnameMaxUnigramCost = 6800
    // お ではなく ご が付く漢語(ご持参/ご連絡)と、どちらも付かない漢語(自賛)。お+ を作らない。
    // サ変名詞は お も許している(お勉強/お掃除。3379)ため、おじさん から お持参・お自賛 が立っていた(ユーザ報告 3606)。
    // お返事/お食事/お電話 のように お も付く語は入れない
    static let honorificOExcludedSinoNouns: Set<String> = [
        // 前頭(相撲の地位。漢語ではないが お は付かない。おまえがしらない が お前頭ない で、お前が知らない が候補に無かった。ユーザ指定 3901)
        "前頭",
        "持参", "自賛", "心配", "連絡", "案内", "説明", "利用", "確認", "相談", "報告",
        "招待", "紹介", "注文", "協力", "参加", "返信", "検討", "理解", "了承", "承知",
        "指導", "支援", "提案", "依頼", "対応", "予約", "入金", "購入", "契約", "登録",
        "記入", "来店", "来場", "出席", "欠席", "結婚", "出産", "入学", "卒業", "就職",
        "入院", "退院", "安心", "迷惑", "期待", "意見", "質問", "回答", "要望", "希望",
        "配慮", "尽力", "遠慮", "訪問", "送付", "返送", "請求", "了解", "選択", "判断",
        "注意", "指摘", "賛同", "愛顧", "贔屓", "参考", "検収", "査収", "清聴", "来社",
        "来訪", "家族", "両親", "主人", "近所", "本人", "自身", "自宅", "住所", "職業",
        "意向", "用件", "用命", "注目", "支持", "活躍", "健康", "無事", "冥福",
        // おかんがする が お官衙する になっていた(官衙 の LM が 7369 で床を通る。ユーザ報告 3754)
        "官衙",
    ]

    static let sentenceFinalParticlesKeepingKanaStem: Set<String> = [
        "よ", "ね", "な", "わ", "ぞ", "ぜ", "さ", "なあ", "ねえ", "よね", "わね", "わよ",
    ]

    // 呼ばれるたびに組んで並べ替えていた(サンプルで約 2%。3038)。内容は静的なので 1 回だけ作る
    static func honorificOSuruInflectionSuffixes() -> [String] {
        honorificOSuruInflectionSuffixesCache
    }

    // お/ご+連用形+接尾(お送りします/お送りください/お送りになる)の表層から、LM で語幹の実在を見るための
    // 連用形(送り)を取り出す。連文節 (b3) は接尾付きの合成ノードも供給するが、語幹の LM 判定が
    // 接尾ごと(送りします)で引いて必ず外れ、おおくりします が 多く利します になっていた(ユーザ報告 3632)
    static func politePrefixContinuativeSurfaceForLMCheck(_ stemSurface: String) -> String {
        var candidates = honorificOSuruInflectionSuffixes()
        candidates.append(contentsOf: ["ください", "くださいませ", "くださいな", "になる", "になります", "になった", "になって",
                                       "になりました", "になれば", "になり", "になろう"])
        candidates.append(contentsOf: honorificOSoftRequestSuffixes)
        var best = stemSurface
        for suffix in candidates where stemSurface.hasSuffix(suffix) && stemSurface.count > suffix.count {
            let remainder = String(stemSurface.dropLast(suffix.count))
            if remainder.count < best.count {
                best = remainder
            }
        }
        return best
    }

    private static let honorificOSuruInflectionSuffixesCache: [String] = {
        var suffixes = ["する"]
        suffixes.append(contentsOf: KanaKanjiConverter.suruInflectionRules.map(\.readingSuffix))

        var seen = Set<String>()
        var unique: [String] = []

        for suffix in suffixes where !suffix.isEmpty {
            guard seen.insert(suffix).inserted else {
                continue
            }

            unique.append(suffix)
        }

        return unique.sorted {
            if $0.count != $1.count {
                return $0.count > $1.count
            }

            return $0 > $1
        }
    }()

    static let honorificONaruInflectionSuffixes: [String] = [
        "になりません",
        "になりました",
        "になります",
        "にならない",
        "になった",
        "になって",
        "になり",
        "になる"
    ]

    static let honorificOSoftRequestSuffixes: [String] = [
        "なきように",
        "なきよう",
        "なく"
    ]

    static let maxPostfixPassthroughDepth = 3

    static func postfixOutputSuffixVariants(for suffix: String) -> [String] {
        var variants = [suffix]

        for replacement in Self.postfixPassthroughPrefixReplacements where suffix.hasPrefix(replacement.from) {
            let tail = String(suffix.dropFirst(replacement.from.count))
            let converted = replacement.to + tail

            if !variants.contains(converted) {
                variants.append(converted)
            }
        }

        return variants
    }

    func quickPostfixCandidatesUsingCachedStem(
        for reading: String,
        limit: Int,
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        guard reading.count >= 2,
                limit > 0 else {
            return []
        }

        // priority: 説明の んだ 系(のだ縮約)を述語らしい語幹に付けた合成は最優先。長語幹優先だけで
        // 並べると きたん(奇譚/忌憚)+だ が きた(来た)+んだ より前に出て、逐次入力でキャッシュに
        // 載った並びがそのまま伝播する(きたんだ→きたんだが)。BFS 側と同じ優先付けにする(2509)
        var weightedDerivedCandidates: [(priority: Int, stemLength: Int, derived: [String])] = []

        for passthrough in Self.postfixPassthroughSuffixes where reading.hasSuffix(passthrough) {
            let stem = String(reading.dropLast(passthrough.count))

            guard !stem.isEmpty else {
                continue
            }

            if Self.explanatorySuffixRequiresPredicateStem(passthrough),
                !Self.isPredicateLikeStemReading(stem) {
                continue
            }
            // なきゃ/なくちゃ は動詞の未然形(行か/作ら)にだけ付くが、語幹のキャッシュには未然形が無く(いか=以下/イカ/井か)、
            // い+か の 井か が残って 井かなきゃ/伊かなきゃ… が並び、行かなきゃ が消えていた(実機だけ。3609、ユーザ報告)。
            // キャッシュを使わず BFS(未然形を活用から作る)に任せる
            if passthrough.hasPrefix("なきゃ") || passthrough.hasPrefix("なくちゃ") {
                continue
            }

            // 語幹の再利用なので数字接頭は無し(語幹は常にかな)。
            let stemKey = CandidateCacheKey(
                reading: stem,
                limit: limit,
                modeRawValue: systemCandidateMode.rawValue,
                hasDigitPrefix: false
            )

            guard let cachedStemCandidates = withStateLock({ candidateCache[stemKey] }),
                    !cachedStemCandidates.isEmpty else {
                continue
            }

            // 完全一致専用候補(踊り字 等)は語幹合成に載せない。candidates() の結果に
            // 含まれてキャッシュされるため、除外しないと くりかえし+は → 々は 等が漏れる。
            // 記号(どん→₫、おんぷ→♪)も語幹にしない(₫だけ/♪だけ。BFS 側と同じ。ユーザ報告 2026-11-30)。
            // 読みに直接打った記号(語幹の読みと同じ表層)は残す
            let exactOnly = Set(KanaKanjiSeedDictionary.exactReadingOnlySeed[stem] ?? [])
            let stemCandidates = cachedStemCandidates.filter {
                !exactOnly.contains($0) && ($0 == stem || !Self.isSymbolOnlySurface($0))
            }

            guard !stemCandidates.isEmpty else {
                continue
            }

            let nEndingFiltered = filterKanjiNounStemsBeforeConjunctiveParticle(
                filterVerbStemFragmentCandidatesIfNeeded(
                    stemCandidates,
                    stemReading: stem,
                    nextSuffix: passthrough
                ),
                stemReading: stem,
                nextSuffix: passthrough
            )
            // 否定の ない 系(なきゃ 等)の語幹の絞り込みも BFS と同じにする。逐次入力でキャッシュに載った語幹(つくら→津倉)が
            // ここを素通りし、実機だけ 津倉なきゃ が先頭だった(3766、ユーザ報告。テストは読みを一度に渡すので BFS 側しか通らなかった)
            let filteredStemCandidates = filterConjugableStemsForNegativeAuxiliaryPostfix(
                filterConsonantStemEDanStemsForCaseParticle(
                    filterNonVerbalCandidatesForVerbalPostfix(
                        filterKanjiStemsForKanaAdverbReading(nEndingFiltered, stemReading: stem),
                        stemReading: stem,
                        nextSuffix: passthrough
                    ),
                    stemReading: stem,
                    nextSuffix: passthrough
                ),
                stemReading: stem,
                nextSuffix: passthrough
            )

            let suruFilteredStemCandidates = suruStemsForShiPostfix(filteredStemCandidates, stemReading: stem, nextSuffix: passthrough)
            guard !suruFilteredStemCandidates.isEmpty else {
                continue
            }
            // 終助詞の前で seed が かな を先頭に置く語幹(もん)は、キャッシュの並びが学習で漢字先頭(門)でも かな を先にする。
            // 逐次入力では もん の並びがそのまま伝わり、門 を確定した後の もんね が 門ね だった(実機だけ。3759、ユーザ報告)
            let orderedStemCandidates: [String]
            if Self.sentenceFinalParticlesKeepingKanaStem.contains(passthrough),
                KanaKanjiSeedDictionary.seed[stem]?.first == stem,
                suruFilteredStemCandidates.first != stem,
                suruFilteredStemCandidates.contains(stem) {
                orderedStemCandidates = [stem] + suruFilteredStemCandidates.filter { $0 != stem }
            } else {
                orderedStemCandidates = suruFilteredStemCandidates
            }

            let suffixVariants = Self.postfixOutputSuffixVariants(for: passthrough)
            let derived = orderedStemCandidates.flatMap { candidate in
                suffixVariants.map { candidate + $0 }
            }

            guard !derived.isEmpty else {
                continue
            }

            let isPredicateExplanatory = Self.explanatorySuffixRequiresPredicateStem(passthrough)
                && Self.isPredicateLikeStemReading(stem)
            weightedDerivedCandidates.append((
                priority: isPredicateExplanatory ? 1 : 0,
                stemLength: stem.count,
                derived: derived
            ))
        }

        guard !weightedDerivedCandidates.isEmpty else {
            return []
        }

        let prioritized = weightedDerivedCandidates.sorted { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority > rhs.priority
            }
            if lhs.stemLength != rhs.stemLength {
                return lhs.stemLength > rhs.stemLength
            }

            return lhs.derived.count > rhs.derived.count
        }

        let merged = prioritized.flatMap(\.derived)

        return Array(uniqueCandidates(from: merged).prefix(limit))

    }

    func postfixPassthroughCandidates(
        for reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        limit: Int
    ) -> [String] {
        guard reading.count >= 2,
                limit > 0 else {
            return []
        }

        var derived: [String] = []
        // 説明の んだ 系(のだ縮約)を用言に付けた合成は最優先で前へ。BFS は長い語幹から処理する
        // ため、放置すると きたん(奇譚/忌憚)+だが が きた(来た)+んだが より前に出る。
        // 話し言葉では のだ縮約の方が圧倒的に頻出なので、述語語幹+説明の んだ を先頭群にする(2506)
        var predicateExplanatoryDerived: [String] = []
        // 収穫底値(wc>=10000)のレア語(木反田/三反田 等の名前収穫)を語幹にした合成は後方へ。
        // BFS は長い語幹から処理するため、放置すると 木反田+が が 来た+んだが より前に出る。
        // 候補としては残す(名前+ちゃん 等の正当な合成を失わない。2504)
        var harvestTierDerived: [String] = []
        var queue: [(stem: String, suffix: String, depth: Int)] = [(reading, "", 0)]
        var visited = Set<String>()
        // 語幹に抑制対象(例: これ→凝れ/梱れ の動詞活用、之レ 等)が混じると 凝れは のように
        // 合成されてしまう。合成前に語幹側の抑制を効かせる(candidates() のステージ4は
        // 合成後の これは 表層しか見ないため、ここで別途フィルタする)。
        let suppressedByReading = store.suppressedCandidatesByReading()

        while !queue.isEmpty {
            let current = queue.removeFirst()

            guard current.depth < Self.maxPostfixPassthroughDepth else {
                continue
            }

            for passthrough in Self.postfixPassthroughSuffixes where current.stem.hasSuffix(passthrough) {
                // 話題の って は語の末尾にだけ(赤って)。後ろに語尾が続く って(たまってしまう→玉ってしまう)は て形なので組まない。
                // 前にも連鎖させない(おい+や+って→甥やって/老いやって)
                if (passthrough == "って" && !current.suffix.isEmpty) || current.suffix == "って" {
                    continue
                }
                let nextStem = String(current.stem.dropLast(passthrough.count))

                guard !nextStem.isEmpty else {
                    continue
                }

                let nextSuffix = passthrough + current.suffix
                // か+ない の連鎖は漢字語幹には組まない(定義コメント参照。2723)。かな識別
                // (いかなくて 等の全かなエコー)は従来どおり残す
                let kaNaiChainKanaOnly = Self.isImpossibleKaNaiPostfixChain(nextSuffix)
                let visitKey = nextStem + "\u{1}" + nextSuffix

                guard visited.insert(visitKey).inserted else {
                    continue
                }

                let allowAttachment = !Self.explanatorySuffixRequiresPredicateStem(nextSuffix)
                    || Self.isPredicateLikeStemReading(nextStem)

                if allowAttachment {
                    let suppressedStemSurfaces = suppressedByReading[nextStem] ?? []
                    let inflectedStemCandidates = inflectionCandidates(
                        for: nextStem,
                        ajoutVocabulary: ajoutVocabulary,
                        initialAjoutVocabulary: initialAjoutVocabulary,
                        systemCandidateMode: systemCandidateMode,
                        limit: limit
                    )
                    var stemCandidates = orderedDerivationBaseCandidates(
                        uniqueCandidates(
                            from: candidatesForReading(
                                nextStem,
                                ajoutVocabulary: ajoutVocabulary,
                                initialAjoutVocabulary: initialAjoutVocabulary,
                                systemCandidateMode: systemCandidateMode
                            ) + inflectedStemCandidates
                        ).filter {
                            !suppressedStemSurfaces.contains($0)
                                && !isKatakanaEmphasisBaseCandidate($0, reading: nextStem)
                                // 記号は語幹にしない(どんだけ→₫だけ、おんぷだけ→♪だけ。ユーザ報告 2026-11-30)。
                                // 読みに直接打った記号(語幹の読みと同じ表層)は残す
                                && ($0 == nextStem || !Self.isSymbolOnlySurface($0))
                        },
                        reading: nextStem
                    )
                    // 説明の んだ/んです は用言の連体形に付く(名詞なら なんだ が必要)。読みが述語形
                    // (きた)でも辞書側は名詞(北/喜多)が先に並ぶため、活用派生の表層(来た/着た)を
                    // 前に出す。名詞側は候補として残す(北んだ 等は後方。2504)
                    if Self.explanatorySuffixRequiresPredicateStem(nextSuffix),
                        !inflectedStemCandidates.isEmpty {
                        // かな識別(語幹==読み)は昇格させない — b2 供給と同じ原則。昇格すると
                        // きたんだが のかな全文一致が 来たんだが を抑えてしまう
                        let promoted = Set(inflectedStemCandidates.filter { $0 != nextStem })
                        stemCandidates = stemCandidates.filter { promoted.contains($0) }
                            + stemCandidates.filter { !promoted.contains($0) }
                        // カ変(きた→来た/きて→来て)は同形の一段(着た/着て)より頻度が高い。
                        // 活用ルールの定義順ではカ変が最後なので、この表層だけ先頭へ寄せる
                        // (族ごと昇格させる案は 服を着ていました を壊した。2504)
                        if let kuruSurface = KanaKanjiConverter.multiClauseKuruFormSurfaces[nextStem],
                            let index = stemCandidates.firstIndex(of: kuruSurface),
                            index > 0 {
                            stemCandidates.remove(at: index)
                            stemCandidates.insert(kuruSurface, at: 0)
                        }
                    }

                    if kaNaiChainKanaOnly {
                        stemCandidates = stemCandidates.filter { $0 == nextStem }
                    }
                    // 話題の って は漢字を含む語幹にだけ付ける。かなの語幹(あお+って)まで組むと、て形の読み全体(あおって)の
                    // かな識別が合成側から先頭に上がり 煽って を押しのけていた
                    // 活用形(干ろ=干る の命令形 等)にも付けない(命令形+って は 3771 で外した組)
                    // 辞書に直接ある語(語コストあり)で、収穫底値のレア語(追矢/小祖谷 等の名前)でないものだけ。合成の 甥や/老いや
                    // まで組むと候補が増えた分だけ かな識別が前に寄り、おいやって の かな が 2 番めに上がっていた
                    if nextSuffix == "って" {
                        let inflectedSurfaces = Set(inflectedStemCandidates)
                        let stemCosts = store.wordCosts(for: nextStem)
                        stemCandidates.removeAll {
                            !containsKanji($0) || inflectedSurfaces.contains($0)
                                || (stemCosts[$0] ?? Int.max) >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor
                        }
                    }
                    // 1かなの語幹に対する1字カタカナ(で→デ、か→カ 等)は語幹にしない(2736)。辞書に で|デ rank1 があり、
                    // でも で デも/デで のような合成が出ていた。カタカナ1字は名詞として助詞に付かない
                    if nextStem.count == 1 {
                        stemCandidates.removeAll { $0.count == 1 && Self.isKatakanaString($0) && Self.hiraganizedKanaOnlySurface($0) == nextStem }
                    }
                    let nEndingFiltered = filterKanjiNounStemsBeforeConjunctiveParticle(
                        filterVerbStemFragmentCandidatesIfNeeded(
                            stemCandidates,
                            stemReading: nextStem,
                            nextSuffix: nextSuffix
                        ),
                        stemReading: nextStem,
                        nextSuffix: nextSuffix
                    )
                    let filteredStemCandidates = filterConjugableStemsForNegativeAuxiliaryPostfix(
                        filterConsonantStemEDanStemsForCaseParticle(
                            filterNonVerbalCandidatesForVerbalPostfix(
                                filterKanjiStemsForKanaAdverbReading(nEndingFiltered, stemReading: nextStem),
                                stemReading: nextStem,
                                nextSuffix: nextSuffix
                            ),
                            stemReading: nextStem,
                            nextSuffix: nextSuffix
                        ),
                        stemReading: nextStem,
                        nextSuffix: nextSuffix
                    )

                    let stemWordCosts = store.wordCosts(for: nextStem)
                    let isExplanatorySuffix = Self.explanatorySuffixRequiresPredicateStem(nextSuffix)
                    let inflectedSurfaces = Set(inflectedStemCandidates.filter { $0 != nextStem })
                    for candidate in suruStemsForShiPostfix(filteredStemCandidates, stemReading: nextStem, nextSuffix: nextSuffix) {
                        let isHarvestTierStem = (stemWordCosts[candidate] ?? 0)
                            >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor
                        let isPredicateExplanatory = isExplanatorySuffix
                            && inflectedSurfaces.contains(candidate)
                        for outputSuffix in Self.postfixOutputSuffixVariants(for: nextSuffix) {
                            if isPredicateExplanatory {
                                predicateExplanatoryDerived.append(candidate + outputSuffix)
                            } else if isHarvestTierStem {
                                harvestTierDerived.append(candidate + outputSuffix)
                            } else {
                                derived.append(candidate + outputSuffix)
                            }
                        }
                    }
                }

                queue.append((nextStem, nextSuffix, current.depth + 1))
            }
        }

        return Array(
            uniqueCandidates(from: predicateExplanatoryDerived + derived + harvestTierDerived)
                .prefix(limit)
        )
    }

    func politePrefixPassthroughCandidates(
        for reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        limit: Int,
        allowsBareSinoJiruContinuative: Bool = false
    ) -> [String] {
        guard reading.count >= 2,
            limit > 0 else {
            return []
        }

        var derived: [String] = []
        var deferredBareContinuative: [String] = []

        // フル読み自体が「お/ご/御 始まりでない漢字語」(おそい→遅い、おもい→重い 等)を辞書に
        // 持つなら、それは丁寧接頭辞ではなく1語。お+[語幹候補]の総なめ合成(お添い/お沿い/お初位…
        // =おそい の誤分割)を止める。お名前/お仕事(フル語なし)や お金/お店(丸ごと辞書語)は
        // この判定に該当しないため温存される。
        // ただし収穫底値(word_cost>=10000)のレア語(尾持=姓の収穫 等)は「1語がある」とは見なさない。
        // おもち が 尾持 だけで塞がれ、お持ち/お餅 が一切出なかった(ユーザ報告 2798)。LM に
        // 表層が実在する語は常用と見て従来どおり塞ぐ
        let fullReadingWordCosts = store.wordCosts(for: reading)
        let fullReadingCandidates = candidatesForReading(
            reading,
            ajoutVocabulary: ajoutVocabulary,
            initialAjoutVocabulary: initialAjoutVocabulary,
            systemCandidateMode: systemCandidateMode
        )
        let fullReadingUnigrams = store.wordLMUnigramCosts(for: fullReadingCandidates)
        // 人名(姓/名)は「1 語がある」と見なさず、お+連用形(お送り)を作る。おおくり が 大栗(姓)で塞がれ、
        // お送り/お送りください が一切出なかった(ユーザ報告 3632)。お+名詞の素通り合成(下のゲート)には効かせない
        // (おおの→お斧 のような合成を増やさない)
        let fullReadingPersonNameKinds = store.personNameKinds(for: reading)
        func hasStandaloneWord(ignoringPersonNames: Bool) -> Bool {
            fullReadingCandidates.contains { candidate in
            guard let firstScalar = candidate.unicodeScalars.first else {
                return false
            }
            if candidate.hasPrefix("お") || candidate.hasPrefix("ご") || candidate.hasPrefix("御") {
                return false
            }
            let isKanjiLead = (0x4E00...0x9FFF).contains(firstScalar.value)
                || (0x3400...0x4DBF).contains(firstScalar.value)
                || firstScalar.value == 0x3005
            guard isKanjiLead else {
                return false
            }
            if ignoringPersonNames, fullReadingPersonNameKinds[candidate] != nil {
                return false
            }
            if let wordCost = fullReadingWordCosts[candidate],
                wordCost >= CandidateScore.harvestTierWordCostFloor,
                fullReadingUnigrams[candidate] == nil {
                return false
            }
            return true
            }
        }
        let fullReadingHasStandaloneNonPersonWord = hasStandaloneWord(ignoringPersonNames: true)
        let fullReadingHasStandaloneWord = hasStandaloneWord(ignoringPersonNames: false)

        // 姓+敬称 の読み(ごとうさん=後藤さん、おのさん=小野さん)では、お/ご で始まる丁寧の合成を作らない(4267)。ごとうさん の先頭が
        // ご+東讃(地名)の ご東讃 で 後藤さん が 3 番め、ごとうさんは が ご倒産は だった。よくある姓(言語モデルの語の値が 6800 以下:
        // 後藤 5472、五島 6109、小野 5541)だけ数える。辞書の語コストでは決められない(後藤 9489、まれな 五字 が 8000 で、
        // ごじさん の ご持参 が出なくなった)
        let isSurnameWithHonorific: Bool = {
            for suffix in ["さん", "さま", "くん", "ちゃん"] where reading.count > suffix.count + 1 && reading.hasSuffix(suffix) {
                let surnames = store.personNameKinds(for: String(reading.dropLast(suffix.count))).filter { $0.value == "姓" }.map(\.key)
                guard !surnames.isEmpty else { continue }
                if store.wordLMUnigramCosts(for: surnames).values.contains(where: { $0 <= Self.politePrefixCommonSurnameMaxUnigramCost }) {
                    return true
                }
            }
            return false
        }()

        for prefix in Self.politePrefixPassthroughPrefixes where reading.hasPrefix(prefix) && !isSurnameWithHonorific {
            let stem = String(reading.dropFirst(prefix.count))

            guard !stem.isEmpty else {
                continue
            }
            // ご+助数詞読み(ごかこく/ごかしょ/ごほん 等)は数詞 5 の複合(5か国)で、丁寧接頭辞ではない。
            // ご箇国/ご過酷 の合成が 5か国 を押し下げていた(2814)。本表の助数詞(2 文字以上)に限る
            if prefix == "ご", stem.count >= 2, Self.numericCounterSuffixCandidatesByReading[stem] != nil {
                continue
            }

            derived.append(
                contentsOf: politePrefixSuruCandidates(
                    prefix: prefix,
                    stemReading: stem,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            )

            // バラの お+連用形(お持ち/お以ち/お保ち)は先頭の1件だけ名詞合成(お餅)より前に置き、
            // 同読みの別動詞由来(以つ/保つ)は名詞の後ろへ回す。お持ち→お以ち→お保ち→お餅 と
            // レア動詞の連用形が名詞を押し下げていた(ユーザ報告 2799)
            if !fullReadingHasStandaloneNonPersonWord {
                let bareContinuative = politePrefixContinuativeCandidates(
                    prefix: prefix,
                    trailingSuffix: "",
                    continuativeReading: stem,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
                // 連用形が LM に無いか珍しい(お料り/お以ち)なら作らない(連文節 b3 の語幹 LM 判定と同じ趣旨。3395)
                let bareContinuativeStemCosts = store.wordLMUnigramCosts(
                    for: bareContinuative.map { String($0.dropFirst(prefix.count)) }
                )
                let usableBareContinuative = (!store.hasWordLMMetadata ? bareContinuative : bareContinuative.filter { surface in
                    let stemSurface = String(surface.dropFirst(prefix.count))
                    return (bareContinuativeStemCosts[stemSurface] ?? Int.max) <= Self.politePrefixStemMaxUnigramCost
                }).filter { surface in
                    // 単独の お変じ/お信じ は語にならない(おへんじ が お変じ→お返事 の順だった。3607)。連文節で後ろに
                    // ください/になる が続く区間では部品として要る(お信じください。allowsBareSinoJiruContinuative、3608)
                    allowsBareSinoJiruContinuative || !Self.isSinoJiruContinuative(String(surface.dropFirst(prefix.count)))
                }
                derived.append(contentsOf: usableBareContinuative.prefix(1))
                deferredBareContinuative.append(contentsOf: usableBareContinuative.dropFirst())
            }
            derived.append(
                contentsOf: politePrefixContinuativeCandidates(
                    prefix: prefix,
                    stemReading: stem,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode,
                    allowBareContinuative: false
                )
            )

            derived.append(
                contentsOf: politePrefixSoftRequestCandidates(
                    prefix: prefix,
                    stemReading: stem,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            )

            // お+名詞の素通り合成はフル読みが1語でない時だけ(お名前/お仕事)。おそい→遅い の
            // ように1語なら お+[そい候補]の誤合成を作らない。※お〜する/お〜になる/お〜ください
            // (上の3ブランチ)は接尾辞でゲート済みなので影響しない。
            guard !fullReadingHasStandaloneWord else {
                continue
            }

            let stemCandidates = orderedDerivationBaseCandidates(
                candidatesForReading(
                    stem,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                ),
                reading: stem
            )

            guard !stemCandidates.isEmpty else {
                continue
            }

            let metadata = inflectionMetadata(for: stem)
            let userCandidateSet = Set(
                combinedUserCandidates(
                    for: stem,
                    ajoutVocabulary: ajoutVocabulary
                ) + (initialAjoutVocabulary[stem] ?? [])
            )
            // 収穫底値(wc>=10000)の語=レア人名収穫(皿野/紗良乃 等)に敬語接頭は
            // 付かない。お皿野 が8700定額で立ち、正解の お+皿+の 経路(連文節)を
            // 跨いでいた(おさらのちょっけい→お皿野直径。ユーザ報告 2647)
            let stemWordCosts = store.wordCosts(for: stem)
            // 稀な姓(井野 9410/伊野 9410。person_names の 姓 で wc 9000 以上)にも敬語接頭は付かない。ご井野 が定額 8700 で
            // 立ち、正解の 語彙+の 経路を跨いで しょーとかっとごいの→ショートカットご井野 になっていた(ユーザ報告 2910)。
            // 花(4268、名/姓 両登録)のような常用語は残す(お花)
            let stemPersonNames = store.personNameKinds(for: stem)
            // 語幹が LM に無いか珍しい(お綾里/お良吏)なら作らない。追加語彙・seed の語幹は除く(3395)
            let stemUnigramCosts = store.wordLMUnigramCosts(for: stemCandidates)

            for candidate in stemCandidates {
                // お+名詞 の名詞は辞書の見出し語(語コストがある語)か追加語彙の語に限る。seed の 活用形の並び(きます: 来ます/着ます)を
                // 拾うと おきます に お来ます/お着ます が出ていた(丁寧の お は活用形に付かない。3749、ユーザ指摘)
                if store.hasWordLMMetadata, stemWordCosts[candidate] == nil,
                    !userCandidateSet.contains(candidate) {
                    continue
                }
                if let wc = stemWordCosts[candidate],
                    wc >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor,
                    !userCandidateSet.contains(candidate),
                    !(KanaKanjiSeedDictionary.seed[stem]?.contains(candidate) ?? false) {
                    continue
                }
                if store.hasWordLMMetadata,
                    (stemUnigramCosts[candidate] ?? Int.max) > Self.politePrefixStemMaxUnigramCost,
                    !userCandidateSet.contains(candidate),
                    !(KanaKanjiSeedDictionary.seed[stem]?.contains(candidate) ?? false) {
                    continue
                }
                if stemPersonNames[candidate] == "姓", !userCandidateSet.contains(candidate),
                    (stemWordCosts[candidate] ?? 0) >= 9000 {
                    continue
                }
                // 連濁した読みの語(火矢=びや。ひや の連濁)に敬語接頭は付かない。連濁は複合語の後ろでしか起きず、お/ご の後ろでは
                // 濁らない。ごびや が ご+火矢 の ご火矢 で、語尾や より先だった(4011、ユーザ報告)
                if !userCandidateSet.contains(candidate),
                    isSequentialVoicingHarvestSurface(candidate, reading: stem, includingMultiCharacterSurfaces: true) {
                    continue
                }
                let resolvedClass = resolvedInflectionClass(
                    for: candidate,
                    baseReading: stem,
                    systemClassMap: metadata.classMap,
                    userCandidateSet: userCandidateSet
                )

                guard !shouldSkipPolitePrefixCandidate(
                    prefix,
                    candidate: candidate,
                    resolvedClass: resolvedClass
                ) else {
                    continue
                }

                guard shouldApplyPolitePrefix(prefix, to: candidate) else {
                    continue
                }

                derived.append(prefix + candidate)
            }
        }

        derived.append(contentsOf: deferredBareContinuative)
        return Array(uniqueCandidates(from: derived).prefix(limit))
    }

    func politePrefixSoftRequestCandidates(
        prefix: String,
        stemReading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        guard prefix == "お" else {
            return []
        }

        var derived: [String] = []

        for requestSuffix in Self.honorificOSoftRequestSuffixes where stemReading.hasSuffix(requestSuffix) {
            guard let baseStemReading = removingSuffix(stemReading, suffix: requestSuffix),
                !baseStemReading.isEmpty else {
                continue
            }

            derived.append(
                contentsOf: politePrefixDirectStemCandidates(
                    prefix: prefix,
                    stemReading: baseStemReading,
                    trailingSuffix: requestSuffix,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            )

            derived.append(
                contentsOf: politePrefixContinuativeCandidates(
                    prefix: prefix,
                    trailingSuffix: requestSuffix,
                    continuativeReading: baseStemReading,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            )
        }

        return uniqueCandidates(from: derived)
    }

    func politePrefixDirectStemCandidates(
        prefix: String,
        stemReading: String,
        trailingSuffix: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        guard !stemReading.isEmpty else {
            return []
        }

        let stemCandidates = orderedDerivationBaseCandidates(
            candidatesForReading(
                stemReading,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode
            ),
            reading: stemReading
        )

        guard !stemCandidates.isEmpty else {
            return []
        }

        let metadata = inflectionMetadata(for: stemReading)
        var derived: [String] = []

        for candidate in stemCandidates {
            let resolvedClass = metadata.classMap[candidate]

            guard !shouldSkipPolitePrefixCandidate(
                prefix,
                candidate: candidate,
                resolvedClass: resolvedClass
            ) else {
                continue
            }

            guard shouldApplyPolitePrefix(prefix, to: candidate) else {
                continue
            }

            derived.append(prefix + candidate + trailingSuffix)
        }

        return uniqueCandidates(from: derived)
    }

    func politePrefixContinuativeCandidates(
        prefix: String,
        stemReading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        allowBareContinuative: Bool = true
    ) -> [String] {
        guard prefix == "お" else {
            return []
        }

        var derived: [String] = []

        // バラの お+連用形(接尾辞なし)は お願い/お知らせ 等の名詞化連用のみ有効で、フル読みが
        // 1語(おそい→遅い)の場合は お添い/お沿い の誤合成になる。allowBareContinuative で抑止する。
        // お〜になる(下の naruSuffix ループ)は接尾辞でゲート済みなので常に許可。
        if allowBareContinuative {
            derived.append(
                contentsOf: politePrefixContinuativeCandidates(
                    prefix: prefix,
                    trailingSuffix: "",
                    continuativeReading: stemReading,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            )
        }

        for naruSuffix in Self.honorificONaruInflectionSuffixes where stemReading.hasSuffix(naruSuffix) {
            guard let continuativeReading = removingSuffix(stemReading, suffix: naruSuffix),
                !continuativeReading.isEmpty else {
                continue
            }

            derived.append(
                contentsOf: politePrefixContinuativeCandidates(
                    prefix: prefix,
                    trailingSuffix: naruSuffix,
                    continuativeReading: continuativeReading,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            )
        }

        return uniqueCandidates(from: derived)
    }

    // 動詞の連用形(漢字)+ 指定接尾を生成する。丁寧接頭辞を伴わない素の連用形派生で、
    // 「連用形+に(目的: 食べに来る/飲みに行く)」や「連用形+ながら」等の供給に使う。
    // politePrefixContinuativeCandidates の接頭辞なし版(空 prefix は shouldApplyPolitePrefix を
    // 通らないため別関数にする)。continuativeReading=たべ → 食べ+suffix、のみ → 飲み+suffix。
    func verbContinuativePlusSuffixCandidates(
        continuativeReading: String,
        trailingSuffix: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        guard !continuativeReading.isEmpty else {
            return []
        }
        var derived: [String] = []
        // 一段: 基本形 = 連用形読み + る(食べ→食べる)
        derived.append(contentsOf: verbContinuativeStemsWithSuffix(
            baseReading: continuativeReading + "る",
            expectedInflectionClass: InflectionClass.vowelStem,
            dictionaryEnding: "る",
            continuativeEnding: "",
            trailingSuffix: trailingSuffix,
            ajoutVocabulary: ajoutVocabulary,
            initialAjoutVocabulary: initialAjoutVocabulary,
            systemCandidateMode: systemCandidateMode
        ))
        // 五段: 連用形(i段)→ 基本形(u段)。飲み→飲む、書き→書く
        for pattern in Self.consonantStemPatterns where continuativeReading.hasSuffix(pattern.iForm) {
            guard let readingStem = removingSuffix(continuativeReading, suffix: pattern.iForm) else {
                continue
            }
            derived.append(contentsOf: verbContinuativeStemsWithSuffix(
                baseReading: readingStem + pattern.dictionaryEnding,
                expectedInflectionClass: pattern.inflectionClass,
                dictionaryEnding: pattern.dictionaryEnding,
                continuativeEnding: pattern.iForm,
                trailingSuffix: trailingSuffix,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode
            ))
        }
        return uniqueCandidates(from: derived)
    }

    func verbContinuativeStemsWithSuffix(
        baseReading: String,
        expectedInflectionClass: String,
        dictionaryEnding: String,
        continuativeEnding: String,
        trailingSuffix: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        guard !baseReading.isEmpty, !dictionaryEnding.isEmpty else {
            return []
        }
        let baseCandidates = orderedDerivationBaseCandidates(
            candidatesForReading(
                baseReading,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode
            ),
            reading: baseReading
        )
        guard !baseCandidates.isEmpty else {
            return []
        }
        let metadata = inflectionMetadata(for: baseReading)
        let userCandidateSet = Set(
            combinedUserCandidates(for: baseReading, ajoutVocabulary: ajoutVocabulary)
                + (initialAjoutVocabulary[baseReading] ?? [])
        )
        var derived: [String] = []
        for candidate in baseCandidates {
            let resolvedClass = resolvedInflectionClass(
                for: candidate,
                baseReading: baseReading,
                systemClassMap: metadata.classMap,
                userCandidateSet: userCandidateSet
            )
            guard resolvedClass == expectedInflectionClass,
                candidate.hasSuffix(dictionaryEnding) else {
                continue
            }
            // かな基本形(食べる が かな のまま=辞書に漢字が無い)は連用形もかなになり
            // 素通りと変わらないので除外(漢字連用形のみ供給)。
            let stem = String(candidate.dropLast(dictionaryEnding.count))
            let continuativeSurface = stem + continuativeEnding
            guard continuativeSurface != String(baseReading.dropLast(dictionaryEnding.count)) + continuativeEnding else {
                continue
            }
            derived.append(continuativeSurface + trailingSuffix)
        }
        return uniqueCandidates(from: derived)
    }

    func politePrefixContinuativeCandidates(
        prefix: String,
        trailingSuffix: String,
        continuativeReading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        guard !continuativeReading.isEmpty else {
            return []
        }

        var derived: [String] = []

        derived.append(
            contentsOf: politePrefixContinuativeCandidates(
                prefix: prefix,
                trailingSuffix: trailingSuffix,
                baseReading: continuativeReading + "る",
                expectedInflectionClass: InflectionClass.vowelStem,
                dictionaryEnding: "る",
                continuativeEnding: "",
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode
            )
        )

        for pattern in Self.consonantStemPatterns where continuativeReading.hasSuffix(pattern.iForm) {
            guard let readingStem = removingSuffix(continuativeReading, suffix: pattern.iForm) else {
                continue
            }

            let baseReading = readingStem + pattern.dictionaryEnding

            derived.append(
                contentsOf: politePrefixContinuativeCandidates(
                    prefix: prefix,
                    trailingSuffix: trailingSuffix,
                    baseReading: baseReading,
                    expectedInflectionClass: pattern.inflectionClass,
                    dictionaryEnding: pattern.dictionaryEnding,
                    continuativeEnding: pattern.iForm,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            )
        }

        return uniqueCandidates(from: derived)
    }

    func politePrefixContinuativeCandidates(
        prefix: String,
        trailingSuffix: String,
        baseReading: String,
        expectedInflectionClass: String,
        dictionaryEnding: String,
        continuativeEnding: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        guard !baseReading.isEmpty,
            !dictionaryEnding.isEmpty else {
            return []
        }

        let baseCandidates = orderedDerivationBaseCandidates(
            candidatesForReading(
                baseReading,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode
            ),
            reading: baseReading
        )

        guard !baseCandidates.isEmpty else {
            return []
        }

        let metadata = inflectionMetadata(for: baseReading)
        let userCandidateSet = Set(
            combinedUserCandidates(
                for: baseReading,
                ajoutVocabulary: ajoutVocabulary
            ) + (initialAjoutVocabulary[baseReading] ?? [])
        )
        var derived: [String] = []

        for candidate in baseCandidates {
            let resolvedClass = resolvedInflectionClass(
                for: candidate,
                baseReading: baseReading,
                systemClassMap: metadata.classMap,
                userCandidateSet: userCandidateSet
            )

            guard resolvedClass == expectedInflectionClass,
                candidate.hasSuffix(dictionaryEnding) else {
                continue
            }

            let stem = String(candidate.dropLast(dictionaryEnding.count))
            let continuativeCandidate = stem + continuativeEnding

            guard shouldApplyPolitePrefix(prefix, to: continuativeCandidate) else {
                continue
            }
            // 漢字 1 字+じる(変じる/感じる/信じる)の連用形は、お〜になる/お〜ください(お感じになる)にはなるが、
            // お〜する には ならない(お変じします。ユーザ報告 3607)。単独(お変じ)は politePrefixPassthroughCandidates で外す
            if Self.isSinoJiruContinuative(continuativeCandidate),
                Self.honorificOSuruInflectionSuffixes().contains(trailingSuffix) {
                continue
            }

            derived.append(prefix + continuativeCandidate + trailingSuffix)
        }

        return uniqueCandidates(from: derived)
    }

    func politePrefixSuruCandidates(
        prefix: String,
        stemReading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        // ご+サ変名詞+する の活用(ご案内します/ご連絡しました/ご説明して)。お+連用形 の活用だけを作っていたので
        // ご案内します が立たず、ごあんないします が 後+案内します、さっそくごれんらくします が さっそく+後+連絡します だった
        // (接尾の 後 は床を下げてあり文頭で 4029。4031、ユーザ報告の検査で発見)。語幹は 2 字以上の漢字のサ変名詞で、安い順に 2 つまで
        if prefix == "ご" {
            var derived: [String] = []
            for suruSuffix in Self.honorificOSuruInflectionSuffixes() where stemReading.hasSuffix(suruSuffix) {
                guard let nounReading = removingSuffix(stemReading, suffix: suruSuffix), nounReading.count >= 2 else {
                    continue
                }
                let suruNouns = store.wordCosts(for: nounReading)
                    .filter { noun, _ in
                        noun.count >= 2 && noun.allSatisfy(Self.isKanjiCharacter)
                            && store.isSuruNoun(reading: nounReading, candidate: noun)
                    }
                    .sorted { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }
                derived.append(contentsOf: suruNouns.prefix(2).map { prefix + $0.key + suruSuffix })
            }
            return uniqueCandidates(from: derived)
        }
        guard prefix == "お" else {
            return []
        }

        var derived: [String] = []

        for suruSuffix in Self.honorificOSuruInflectionSuffixes() where stemReading.hasSuffix(suruSuffix) {
            // 連用形1文字(い/み 等)の敬語o-suru合成は日本語に無い(お貸しする/お見せする は
            // 連用2文字以上)。一段 居る/射る/鋳る の連用「い」が おいしそー→お射しそー 等の
            // 暴発を作るため、2文字以上に限定する。
            guard let continuativeReading = removingSuffix(stemReading, suffix: suruSuffix),
                continuativeReading.count >= 2 else {
                continue
            }

            // 一段/五段の連用形+接尾の生成は お〜になる 系と同じ(politePrefixContinuativeCandidates の連用形版に委譲)
            derived.append(
                contentsOf: politePrefixContinuativeCandidates(
                    prefix: prefix,
                    trailingSuffix: suruSuffix,
                    continuativeReading: continuativeReading,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            )
        }

        return uniqueCandidates(from: derived)
    }

    func shouldSkipPolitePrefixCandidate(
        _ prefix: String,
        candidate: String,
        resolvedClass: String?
    ) -> Bool {
        guard let resolvedClass else {
            return false
        }

        // Allow honorific-go for sahen nouns like "相談" that may be tagged as suru-capable.
        // お も同じ(お勉強/お掃除/お散歩。以前は ご だけで、おべんきょう から お勉強 が作れず
        // 連文節が 御+勉強 を選んでいた。ユーザ報告 3379)
        if prefix == "ご" || prefix == "お",
            resolvedClass == InflectionClass.suru,
            !candidate.hasSuffix("する") {
            return false
        }

        return true
    }

    // 漢字 1 字+じ(変じ/信じ)。2 文字で じ で終わる連用形は一段の じる 動詞だけ(五段に じ の連用形は無い)
    static func isSinoJiruContinuative(_ continuative: String) -> Bool {
        guard continuative.count == 2, continuative.hasSuffix("じ"), let firstScalar = continuative.unicodeScalars.first else {
            return false
        }
        return (0x4E00...0x9FFF).contains(firstScalar.value) || (0x3400...0x4DBF).contains(firstScalar.value)
    }

    func shouldApplyPolitePrefix(_ prefix: String, to candidate: String) -> Bool {
        guard !candidate.hasPrefix(prefix),
            !candidate.hasPrefix("御"),
            let firstScalar = candidate.unicodeScalars.first else {
            return false
        }

        if prefix == "お", Self.honorificOExcludedSinoNouns.contains(candidate) {
            return false
        }

        if (0x4E00...0x9FFF).contains(firstScalar.value)
            || (0x3400...0x4DBF).contains(firstScalar.value)
            || firstScalar.value == 0x3005 {
            return true
        }

        return false
    }
}
