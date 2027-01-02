import Foundation

// ランキング補正群: 活用形・命令形/意志形・来る・スクリプト種・単漢字seed・数値単位の
// 各ブーストとスコア加算の共通ヘルパ。candidates() のスコア確定段から呼ばれる。
extension KanaKanjiConverter {
    static let kuruKanjiCandidateBoost = 1450

    // 文頭の感動詞(2846): おっと は「おっと、忘れてた」の感動詞用法ではかなが正書だが、辞書順も LM も
    // 同音の名詞(夫 uni5318 ≪ おっと 7995)が上位で、行頭で打っても 夫 が先頭だった(ユーザ報告)。
    // 直前に確定文字が無い(行頭・改行直後・句読点直後)ときだけ、かな識別を先頭へ繰り上げる。
    // 文中(彼女の夫)は従来どおり 夫 が先頭 — 読み全体がこの語のときだけなので連文節の途中にも掛からない
    static let sentenceInitialInterjectionKanaLeadReadings: Set<String> = ["おっと"]
    // 文の切れ目とみなす直前 1 文字(句読点・終止符・開き括弧・空白)。改行と「直前が空」も切れ目
    static let sentenceInitialBoundaryCharacters: Set<Character> = [
        "。", "、", "．", "，", ".", ",", "!", "?", "！", "？", "「", "『", "(", "（", "【", "〔", " ", "\u{3000}"
    ]

    static func isSentenceInitialContext(precedingCharacter: Character?) -> Bool {
        guard let precedingCharacter else {
            return true
        }
        if precedingCharacter.isNewline {
            return true
        }
        return sentenceInitialBoundaryCharacters.contains(precedingCharacter)
    }

    // 文頭の感動詞のかな識別を先頭へ(定数コメント参照)。候補集合は変えず順序だけ入れ替える
    public static func sentenceInitialInterjectionPromotedCandidates(
        _ candidates: [String],
        reading: String,
        precedingCharacter: Character?
    ) -> [String] {
        guard sentenceInitialInterjectionKanaLeadReadings.contains(reading),
            isSentenceInitialContext(precedingCharacter: precedingCharacter),
            let index = candidates.firstIndex(of: reading),
            index > 0 else {
            return candidates
        }
        var reordered = candidates
        reordered.remove(at: index)
        reordered.insert(reading, at: 0)
        return reordered
    }

    static let consonantStemImperativeCandidateBoost = 320

    static let consonantStemVolitionalCandidateBoost = 320

    // 注意: normalizedReading が数字を除去するため、この関数の hasLeadingNumberPrefix 判定は
    // candidates() 経由では発火しない(実効は candidates() 最終段の digitContext ブースト側)。
    static let numericUnitFallbackCandidateBoost = 320

    // 連濁助数詞複合の昇格幅。算用(400)→1300、漢数字(360)→1260 で辞書(1200)を超え、
    // 追加語彙(2400)/学習語彙(2280)には届かない = ユーザ意図は常に優先される。
    static let voicedCounterNumericCompoundBoost = 900

    static let sameReadingPureKatakanaPenalty = 128

    static let seedLeadingKanjiCandidateBoost = 1600

    static let seedSingleKanjiPriorityBaseBoost = 220

    static let seedSingleKanjiPriorityStep = 12
    static let seedOrderedKanjiCompoundStep = 40

    func addCandidates(
        _ candidates: [String],
        baseScore: Int,
        to scores: inout [String: Int]
    ) {
        for (index, candidate) in uniqueCandidates(from: candidates).enumerated() {
            scores[candidate, default: 0] += max(1, baseScore - index)
            #if DEBUG
            // 登録経路の台帳(2733): 実機トレースで「どの経路が何点足したか」を見る
            withStateLock { scoreLedgerForDiagnostics[candidate, default: []].append(max(1, baseScore - index)) }
            #endif
        }
    }

    func applyLearning(
        _ learningScoresForReading: [String: Int],
        to scores: inout [String: Int]
    ) {
        for (candidate, count) in learningScoresForReading {
            scores[candidate, default: 0] += count * 64
        }
    }

    // 好い(いい)は現代の表記では いい(かな)より前に出さない(ユーザ指定 2738。学習前の初期状態の話)。
    // 好い加減(rank0)/いい加減(rank1)のように辞書順で 好い 側が先の語があるため、好い を含む候補は
    // 好い→いい に置き換えた候補が同じ読みにあれば、その直下へ下げる(除去はしない)
    func applyYoiKanjiBelowKanaPreference(to scores: inout [String: Int]) {
        for candidate in Array(scores.keys) where candidate.contains("好い") {
            let kanaVersion = candidate.replacingOccurrences(of: "好い", with: "いい")
            guard kanaVersion != candidate, let kanaScore = scores[kanaVersion], let score = scores[candidate] else {
                continue
            }
            scores[candidate] = min(score, kanaScore - 1)
        }
    }

    // 読み全体が 名詞+屋 の辞書の語(花屋/床屋/定食屋/貸本屋)のとき、名詞+や(並べる や)の合成をその語より前に出さない(4269、ユーザ報告)。
    // 並べる や の後ろには名詞が続くので、や で終わる読みを 名詞+や と読むことはまず無い。
    // - 辞書に 花や/床や/魚や/東や の見出しがあり(店の名前の表記)、辞書の点(1198)と 花+や の合成の点(1040)が足されて 花屋(1200)を
    //   超えていた(はなや が 花や、とこや が 床や、あずまや が 東や)
    // - 語のコストが 10000 以上の語(定食屋/貸本屋/雑貨屋/写真屋)は収穫帯(1030)なので、合成(定食や 1040)の後ろだった
    // 辞書で 屋 の語より安い や の見出し(坊や/姉や/婆や)と、学習した表記は動かさない
    func applyShopWordOverListingYaPreference(
        for reading: String,
        learned: Set<String>,
        to scores: inout [String: Int]
    ) {
        guard reading.count >= 3, reading.hasSuffix("や") else {
            return
        }
        let wholeReadingWords = store.wordCosts(for: reading)
        let shopCandidates = wholeReadingWords.keys.filter { $0.count >= 2 && $0.hasSuffix("屋") && scores[$0] != nil && !learned.contains($0) }
        guard !shopCandidates.isEmpty else {
            return
        }
        // LM に記録のある語だけ(薬屋/魚屋/写真屋/定食屋)。辞書にだけある まれな地名・屋号(今屋/池屋/内屋/浦屋)を上げると、
        // いまや が 今屋、いけや が 池屋 になった(4270)
        let knownShopWords = store.wordLMUnigramCosts(for: shopCandidates)
        let shopWords = shopCandidates.filter { word in
            guard knownShopWords[word] != nil else { return false }
            let listing = String(word.dropLast()) + "や"
            // 合成の 名詞+や が候補にある(頭が同じ読みの語)ことと、辞書で や の見出しの方が安くないこと
            guard scores[listing] != nil else { return false }
            if let listingCost = wholeReadingWords[listing], let shopCost = wholeReadingWords[word], listingCost <= shopCost { return false }
            return true
        }
        guard !shopWords.isEmpty else {
            return
        }
        let shopListings = Set(shopWords.map { String($0.dropLast()) + "や" })
        // 超える相手: 屋 の語と対の 名詞+や と、辞書の語でない や 終わりの合成(養殖や が 洋食屋 の前に残らないように)
        let ceiling = scores.filter { entry in
            entry.key != reading && entry.key.hasSuffix("や") && !learned.contains(entry.key)
                && (shopListings.contains(entry.key) || wholeReadingWords[entry.key] == nil)
        }.values.max() ?? 0
        // 屋 の語どうしの順は変えない
        let ordered = shopWords.sorted { lhs, rhs in
            let lhsScore = scores[lhs, default: 0], rhsScore = scores[rhs, default: 0]
            return lhsScore != rhsScore ? lhsScore > rhsScore : lhs < rhs
        }
        for (index, word) in ordered.enumerated() {
            let target = ceiling + ordered.count - index
            if scores[word, default: 0] < target {
                scores[word] = target
            }
        }
    }

    // 地名の読み+さん(ながのさん/おかやまさん/おおさかさん)の並び(ユーザ指定 3661)。読みの語幹が地名(place_names)のとき:
    // - 地名+産(長野産)を 2 番目へ上げる(先頭が 産 ならそのまま。フランス産)。長野産 は 26 番目で、学習もできなかった。
    //   姓として さん が続く実績のある語幹(田中/宮崎)は 4 番目
    // - 語幹が地名でない漢字+ひらがなの合成(丘やまさん/大佐かさん/那賀のさん/多さかさん)は全部の後ろへ
    // - カタカナ語幹+産(オオサカ産。地名の表にあるカタカナ フランス は残す)と 漢字+サン(大坂サン)の混ぜ書きは出さない
    // 学習済みの表記は動かさない
    func applyPlaceNameSanPreference(
        for reading: String,
        learned: Set<String>,
        to scores: inout [String: Int]
    ) {
        // seed で並びを決めた読み(いしきさん: 人名を先に、地名でもある 一色 は後ろ。3853)は、その並びのまま
        guard reading.count >= 4, reading.hasSuffix("さん"), Self.multiClauseSeed(reading) == nil else {
            return
        }
        let stemReading = String(reading.dropLast(2))
        let places = Set(store.placeNameKinds(for: stemReading).filter { $0.value != Self.registeredPlaceNameKind }.keys
            .filter { containsKanji($0) || Self.isKatakanaString($0) })
        guard places.contains(where: { containsKanji($0) }) else {
            return
        }
        // 読み全体が辞書の一語(たくさん=沢山/けいさん=計算)なら触らない(多久さん/奎産 を上げない)
        guard !store.wordCosts(for: reading).keys.contains(where: { !$0.hasSuffix("さん") && !$0.hasSuffix("産") && !$0.hasSuffix("サン") }) else {
            return
        }
        func isHiraganaChar(_ c: Character) -> Bool { ("ぁ"..."ゖ").contains(c) }
        // 読み全体が辞書の 1 語の表記(おこさん の お子さん)は合成ではないので、後ろへ回さない(4267)。おこ が地名(小神/尾古)の読みなので、
        // お子+さん が『語幹が地名でない漢字+ひらがなの合成』の扱いになり、お子さん が候補の終わりへ回って お古参 が先頭だった
        let wholeReadingWords = store.wordCosts(for: reading)
        var junk: [String] = []
        for candidate in Array(scores.keys) where !learned.contains(candidate) {
            if candidate.hasSuffix("サン"), containsKanji(String(candidate.dropLast(2))) {
                scores.removeValue(forKey: candidate)
                continue
            }
            if candidate.hasSuffix("産"), Self.isKatakanaString(String(candidate.dropLast())),
                !places.contains(String(candidate.dropLast())) {
                scores.removeValue(forKey: candidate)
                continue
            }
            let stem: String
            if candidate.hasSuffix("さん") {
                stem = String(candidate.dropLast(2))
            } else if candidate.hasSuffix("産") {
                stem = String(candidate.dropLast())
            } else {
                continue
            }
            if !places.contains(stem), containsKanji(stem), stem.contains(where: isHiraganaChar), wholeReadingWords[candidate] == nil {
                junk.append(candidate)
            }
        }
        if let floor = scores.filter({ !junk.contains($0.key) }).values.min() {
            for candidate in junk {
                if let score = scores[candidate] {
                    scores[candidate] = min(score, floor - 1) - 1000
                }
            }
        }
        // 先頭の語幹が地名でなく(丘山さん)、地名+さん(岡山さん)があればそれを先頭へ。先頭が辞書の 1 語(お子さん)ならそのまま(4267)
        if let top = scores.max(by: { $0.value < $1.value }), !learned.contains(top.key), wholeReadingWords[top.key] == nil,
            top.key.hasSuffix("さん"), containsKanji(String(top.key.dropLast(2))), !places.contains(String(top.key.dropLast(2))),
            let placeSan = scores.filter({ $0.key.hasSuffix("さん") && places.contains(String($0.key.dropLast(2))) && containsKanji($0.key) })
                .max(by: { $0.value < $1.value }) {
            scores[placeSan.key] = top.value + 1
        }
        let produce = scores.filter { $0.key.hasSuffix("産") && places.contains(String($0.key.dropLast())) }
        guard let best = produce.max(by: { $0.value < $1.value }) else {
            return
        }
        // 姓として さん が続く実績(LM の 田中→さん)がある語幹は 4 番目に(田中産 を 2 番目にしない)。無ければ 2 番目
        let stem = String(best.key.dropLast())
        let rank = store.wordLMBigramCost(prev: stem, cur: "さん") == nil ? 1 : 3
        let ordered = scores.filter { $0.key != best.key }.sorted { $0.value > $1.value }
        guard ordered.count > rank - 1, best.value < ordered[rank - 1].value else {
            return
        }
        scores[best.key] = ordered[rank - 1].value - 1
        if ordered.count > rank, ordered[rank].value >= ordered[rank - 1].value - 1 {
            for index in rank..<ordered.count where (scores[ordered[index].key] ?? 0) >= ordered[rank - 1].value - 1 {
                scores[ordered[index].key] = ordered[rank - 1].value - 2
            }
        }
    }

    // あった/あって に助詞・接続(が/し/ら/り/て/から/けど 等)が続くだけの読み(あった/あったが/あったり/あったら/あって/あってさ)
    static func isStandaloneAttaReading(_ reading: String) -> Bool {
        for head in ["あった", "あって"] where reading.hasPrefix(head) {
            let tail = String(reading.dropFirst(head.count))
            if tail.isEmpty { return true }
            if ["が", "し", "ら", "り", "て", "から", "けど", "の", "よ", "ね", "な", "わ", "さ", "ので", "のに", "とき"].contains(tail) { return true }
        }
        return false
    }

    // だ/です(+った/でした)に終助詞クラスタ(な/なー/よ/ね/よね/かな 等)が付いた読みそのもの
    static func isCopulaFinalParticleClusterReading(_ reading: String) -> Bool {
        for copula in ["だった", "でした", "です", "だ"] where reading.count > copula.count && reading.hasPrefix(copula) {
            let tail = String(reading.dropFirst(copula.count))
            if KanaKanjiConverter.multiClauseFinalParticleReadings.contains(tail) {
                return true
            }
        }
        return false
    }

    func applySameReadingScriptPreference(
        for reading: String,
        systemCandidates: [String],
        to scores: inout [String: Int]
    ) {
        var matchingCandidates: [String] = []

        for candidate in scores.keys {
            if KanaTextNormalizer.normalizedReading(candidate) == reading {
                matchingCandidates.append(candidate)
            }
        }

        guard !matchingCandidates.isEmpty else {
            return
        }

        let nonKatakanaCandidates = matchingCandidates.filter {
            !Self.isPureKatakanaCandidate($0)
        }

        guard !nonKatakanaCandidates.isEmpty else {
            return
        }

        let lowestNonKatakanaScore = nonKatakanaCandidates
            .map { scores[$0, default: 0] }
            .min() ?? 0

        var protectedKatakanaCandidates = preferredLeadingKatakanaCandidates(
            fromSystemCandidates: systemCandidates,
            reading: reading
        )
        // curated(plist/追加語彙)のカタカナ語も外来語・固有名として保護する(2912): いずにー は辞書に無く保護カタカナが空で、
        // keepKana の根拠(末尾 ー)が立つとかな識別 1500 の直下 1499 に落とされ、原語 Isigny(2399)の後ろに沈んでいた
        let curatedForReading = (store.initialAjoutVocabulary()[reading] ?? []) + (store.ajoutVocabulary()[reading] ?? [])
        protectedKatakanaCandidates.formUnion(curatedForReading.filter { Self.isPureKatakanaCandidate($0) })

        // かな識別が同読みグループ内で LM 優位(ここ4556 vs 個々/ココ…)なら、
        // グループ首位へ引き上げる(此処/個々 等の辞書順よりかな正書を優先)。
        // 今日(LM優位)vs きょう のような漢字正書の読みでは発火しない。
        // 複合助詞・接続詞そのもの(でも/には/とは 等)を単独で打ったときは、かなが正書。辞書が デモ(rank0)しか持たない
        // でも で {デモ, でも} になっていた。seed で供給すると連文節の でも ノードの性質が変わる(反対デモ/ことでもなく が退行)
        // ため、単文節の並びだけをここで矯正する(2736)
        // コピュラ だ/です+終助詞クラスタ(だなー/だよね/ですね 等)も同型: 辞書が ダナー(靴ブランド、rank0)しか
        // 持たない だなー で {ダナー, だなー, 打なー} になっていた(ユーザ指定 2737)
        // あった/あって系(ある の過去・て形)を単独で打ったときもかな先頭(ユーザ指定 2740)。seed を [あった, 会った…] に
        // すると連文節の 人に会った/気が合った(文節途中の あう 慣用)まで かな化して退行したため、単文節の並びだけ矯正する
        if let identityScore = scores[reading],
            KanaKanjiConverter.multiClauseCompoundParticles.contains(reading)
                || Self.isCopulaFinalParticleClusterReading(reading)
                || Self.isStandaloneAttaReading(reading) {
            let maxOther = scores.filter { $0.key != reading }.values.max() ?? 0
            scores[reading] = max(identityScore, maxOther + 1)
            return
        }
        if let identityScore = scores[reading] {
            // グループは辞書の同読みリスト全体(systemCandidates)で組む。表層から読みを
            // 判定するかな/カタカナ限定だと、成る程 のような漢字表記が比較対象から漏れて
            // boost がタイ止まりになり、タイブレーク(短い方優先)で漢字が勝ってしまう。
            // seed 宣言のある読みで かな が seed 非掲載なら、人手の並び宣言を尊重して
            // かな識別を同読みグループ末尾へ降格する(あきの: 辞書にかな人名収穫があり
            // 識別供給と二重加算されて#4へ浮上していた。しない/ただの/どうだ 等かなを
            // 出したい読みは seed にかなを掲載済みなので発火しない)。
            let seedDeclared = KanaKanjiSeedDictionary.seed[reading]
            let kanaSkippedBySeed = seedDeclared != nil && !(seedDeclared?.contains(reading) ?? false)
            // 派生読み(とっていて 等)は、基底 seed がかな非掲載(とる {取る,…})なら
            // 同じ人手宣言としてかな識別を全候補の末尾へ降格する。辞書直候補ゼロの
            // 派生専用読みなので systemCandidates 基準では others が空になり、
            // 全 scores 基準で降格する(かな とって+いて の quickPostfix 合成(1120)が
            // 活用チャネル(980)より高スコアで先頭化していた。2644)
            // 降格先は「最上位の直下」: 先頭は譲るがかなは2位に残す(知って/しって の
            // 既存期待と両立。末尾送りは しって の退行になった)
            if seedDeclared == nil, derivationBaseSeedSkipsKanaLead(for: reading) {
                let allOthers = scores.keys.filter { $0 != reading }
                if let top = allOthers.compactMap({ scores[$0] }).max() {
                    scores[reading] = min(identityScore, top - 1)
                }
            }
            // 活用形でも漢字を先頭にする基底(定数コメント参照。3733): 基底の seed の先頭(危ない)から作った活用形(危なければ)を
            // 先頭に、かなをその直下に置く
            var derivedKanjiLeadApplied = false
            if seedDeclared == nil, let leader = derivedKanjiLeadSurface(for: reading), let leaderScore = scores[leader] {
                let rivalTop = scores.filter { $0.key != reading && $0.key != leader }.values.max() ?? leaderScore
                let leaderTop = max(leaderScore, identityScore + 1, rivalTop + 2)
                scores[leader] = leaderTop
                scores[reading] = leaderTop - 1
                derivedKanjiLeadApplied = true
            }
            let others = uniqueCandidates(from: systemCandidates).filter { $0 != reading }
            if derivedKanjiLeadApplied {
                // 上で並びを決めた(かなの昇格・降格はしない)
            } else if kanaSkippedBySeed {
                let otherScores = others.compactMap { scores[$0] }
                if let lowest = otherScores.min() {
                    scores[reading] = min(identityScore, lowest - 1)
                }
            } else if !others.isEmpty, isLMKanaPreferred(reading: reading, among: others),
                !derivationBaseSeedSkipsKanaLead(for: reading) {
                let maxOther = others.map { scores[$0, default: 0] }.max() ?? 0
                scores[reading] = max(identityScore, maxOther + 1)
            } else if Self.kanaHarvestDemotedReadings.contains(reading) {
                // かなの席を辞書の漢字候補(上位 3 つ、現在の点の順を保存)に譲り、かなはその直下へ(定数コメント参照。2902/2903)。
                // 1 語だけと入れ替えると、その語が正規化や抑制で消える(ぶし の 五倍子)とかなが先頭に戻り、降格だけだと
                // かなの下に居た活用派生(まえ→舞え/こえ→請え)が 前/声 の上に残る。systemCandidates はモード未適用なので
                // 複数を持ち上げて、どれが残っても漢字が先頭になるようにする
                let kanji = others.filter { KanaKanjiConverter.containsKanjiCandidate($0) && scores[$0] != nil }
                    .sorted { scores[$0]! > scores[$1]! }
                    .prefix(3)
                if !kanji.isEmpty {
                    for (offset, surface) in kanji.enumerated() {
                        scores[surface] = max(scores[surface]!, identityScore - offset)
                    }
                    scores[reading] = min(identityScore, identityScore - kanji.count)
                }
            }
        }

        // 保護カタカナ(辞書先頭からカタカナが連なる=外来語・固有名: アメリカ/セミナー/
        // コーヒー 等)がある読みでは、かな識別をその直下に降格する(2645)。かな識別の
        // エコーが79読みで外来語カタカナを差し置いて先頭化していた(せみなー 型の一般是正)。
        // かな正書の読み(やっぱり 等)は辞書先頭がかななので保護カタカナが空=不発。
        // seed 宣言のある読みは人手の並び(まま/たい 等)に任せる。
        if let identityScore = scores[reading],
            KanaKanjiSeedDictionary.seed[reading] == nil {
            let protectedScores = protectedKatakanaCandidates.compactMap { scores[$0] }
            if let topProtected = protectedScores.max(), identityScore >= topProtected {
                scores[reading] = topProtected - 1
            }
        }

        // かな識別(読みそのもの)が居る場合、非保護カタカナは「かなの直後」に置く
        // (やっぱり→ヤッパリ の順。従来の lowest-1 だと当て字群より下に沈みすぎる)。
        let kanaIdentityScore = scores[reading]

        for candidate in matchingCandidates where Self.isPureKatakanaCandidate(candidate) {
            if protectedKatakanaCandidates.contains(candidate) {
                continue
            }

            if let kanaIdentityScore {
                scores[candidate] = min(scores[candidate, default: 0], kanaIdentityScore - 1)
            } else {
                let penalizedScore = scores[candidate, default: 0] - Self.sameReadingPureKatakanaPenalty
                scores[candidate] = min(penalizedScore, lowestNonKatakanaScore - 1)
            }
        }
    }

    // 活用形でも漢字を先頭、かなを 2 番めにする基底の読み(ユーザ指定 3733)。基底の seed で漢字を先頭、かなを 2 番めに
    // 宣言しても、活用形(あぶなければ/あぶなくなる)は かな が活用の経路と 語幹+なく 等の合成で二重に加算されて先頭だった。
    // かな書きも見かける語なので、かな は消さずに 2 番めに残す。連文節は multiClauseKanaIdentityDemotionsByStem
    static let derivedKanjiLeadBaseReadings: Set<String> = ["あぶない"]

    // reading が derivedKanjiLeadBaseReadings の基底の活用形なら、基底の seed の先頭表記から作った活用形を返す
    func derivedKanjiLeadSurface(for reading: String) -> String? {
        for ruleIndex in Self.candidateInflectionRuleIndices(forReadingEndingWith: reading.last) {
            let rule = Self.allInflectionRules[ruleIndex]
            guard let stem = removingSuffix(reading, suffix: rule.readingSuffix), !stem.isEmpty else {
                continue
            }
            let base = stem + rule.baseReadingSuffix
            guard Self.derivedKanjiLeadBaseReadings.contains(base),
                let first = KanaKanjiSeedDictionary.seed[base]?.first, first != base,
                let matched = rule.firstBaseCandidateSuffix(where: { first.hasSuffix($0) }) else {
                continue
            }
            return String(first.dropLast(matched.count)) + rule.outputCandidateSuffix
        }
        return nil
    }

    // 派生読み(とっていて 等)のかな首位化の抑止判定(2644): 派生の基底読みの seed が
    // かな非掲載(=漢字正書の人手宣言。とる {取る,…} 等)なら、corpus 優位のかな識別が
    // 派生形で先頭化するのを防ぐ。基底 seed にかなを掲載した族(ある/うまい 等)は不発。
    func derivationBaseSeedSkipsKanaLead(for reading: String) -> Bool {
        for ruleIndex in Self.candidateInflectionRuleIndices(forReadingEndingWith: reading.last) {
            let rule = Self.allInflectionRules[ruleIndex]
            guard let stem = removingSuffix(reading, suffix: rule.readingSuffix),
                !stem.isEmpty else {
                continue
            }
            let base = stem + rule.baseReadingSuffix
            if let seedOrder = KanaKanjiSeedDictionary.seed[base], !seedOrder.contains(base) {
                return true
            }
        }
        return false
    }

    // コピュラ だ の活用尾。keepKana(だ剥がし)で使う。長い方を先にマッチさせる
    // (だった を だ+った と誤剥がししない)。エンジン側は合成経由で既にかな最良を
    // 選べている(そうだった 等)ため昇格はせず、提示層の先頭維持だけを担う。
    static let copulaDaTails: [String] = ["だったら", "だった", "だって", "だし", "だ"]

    // 同読みグループ内で「かな表記が LM 優位」か(ここ4556 vs 個々/ココ、やる vs 殺る 等)。
    // LM 未収録は +∞ 扱い。かな首位化(1908)と活用基底の並び(かいてある対策)で共用する。
    func isLMKanaPreferred(reading: String, among others: [String]) -> Bool {
        guard !others.isEmpty else {
            return true
        }
        let costs = store.wordLMUnigramCosts(for: [reading] + others)
        guard let kanaCost = costs[reading] else {
            return false
        }
        return others.allSatisfy { (costs[$0] ?? Int.max) > kanaCost }
    }

    // 辞書にかな表層の収穫(ひつよう rank2/ほけん rank3/ぶし rank0)があるだけの漢字正書の名詞。収穫点+識別供給の二重加算で
    // 単語だけ打つとかなが 必要/保険/武士 の上に出ていた(実機確認 ひつよう/ほけん)。BCCWJ 短単位語彙表(書き言葉の
    // 同音異義語 5,309 組)との突き合わせで見つかった 150 読みのうち、seed 宣言(ふだん 等)と かな/カナ 正書(みかん/ふぐ)を
    // 除き、LM でかながその漢字に 800 以上劣る 69 読み(2902)+第 2 弾 118 読み(2903、下記)。一般規則(LM 劣位のかなを一律降格)は いいね/したら/しって 等
    // の口語かな正書 8 件を退行させたので表で限定する。効果: 単文節でかな識別を LM 最良の漢字の直下へ、keepKana は立てない
    static let kanaHarvestDemotedReadings: Set<String> = [
        "きょうと", "こうべ",   // 地名。かな は末尾の候補だけ(ユーザ指定 3796)
        "ひつよう", "りよう", "ないよう", "ほけん", "じょうたい", "ぜったい", "きけん", "さいこう", "かんとく", "じたい", "しょうぼう", "はけん", "かっこう",
        "ひこう", "ぶたい", "たいよう", "えいよう", "いったい", "はかせ", "ぜんこう", "せいよう", "きんよう", "ぶし", "こうたい", "ぐんたい", "ゆうそう",
        "だとう", "いっこう", "りこう", "じか", "ていたい", "かめん", "じゅうたい", "すいそう", "やとう", "しゃたい", "すいたい", "ようそう", "ほそう",
        "さくい", "ようこう", "くない", "しっそう", "ほうたい", "かびん", "のうよう", "やくそう", "ふとう", "はながら", "がろう", "ふくめん", "きょうじん",
        "いろう", "せいじゃ", "しょうよう", "かんじん", "ちょうけい", "じょたい", "ころう", "ちょうば", "ほうとう", "ようらん", "ここう", "わこう",
        "いっとう", "ひとう", "きんたい", "いとく",
        // 第 2 弾(2903): 辞書にかな収穫を持つ全 19,964 読みを走査し、かなが先頭に出た 3,237 読みのうち seed/curated/かな優位を除き、
        // 漢字が BCCWJ の名詞・代名詞・形状詞で頻度の高い 147 読みから、かな表記も一般的な語(まぶた/ちまた/はらわた/
        // むちゃくちゃ/もくもく)と多義の短い読み(しょう/おう/しろ/あたい/はち/かあ/ねえ/たか)等 29 を人手で除いた 118 読み
        "まえ", "だれ", "こえ", "あいて", "すがた", "ぜんたい", "かわ", "かず", "はんたい", "しょとく", "そら", "ものがたり", "よぼう", "しかた",
        "あんない", "ちえ", "かって", "あせ", "なっとく", "じんじゃ", "つごう", "りょうて", "おおがた", "ちず", "むだ", "かくとく", "もよう", "ふまん",
        "みぎて", "はたけ", "よめ", "ひだりて", "にがて", "びよう", "どくとく", "せっとく", "おうよう", "すえ", "たな", "どうとく", "ぎゃくたい", "かわせ",
        "きがる", "こどく", "かいたく", "かずかず", "けた", "すもう", "ぶかい", "さた", "つえ", "ぼうず", "やかた", "ちゃわん", "なっとう", "なえ",
        "めいじん", "がけ", "へいたい", "むよう", "てがる", "あいよう", "ひなた", "いちよう", "おやかた", "けいもう", "くつした", "すずめ", "どて",
        "ゆかた", "おおかた", "ぶよう", "もめん", "しつよう", "みちばた", "こんだて", "いおう", "まっちゃ", "はくい", "おきて", "さしず", "はなみず",
        "はんよう", "かっか", "びょうし", "はけ", "はらいた", "くだり", "かぶり", "とうた", "つきよ", "あいどく", "おくがた", "におう", "けいず",
        "たなばた", "さっそう", "ふたまた", "きまじめ", "あまちゃ", "さくそう", "ざった", "あとかた", "こおりみず", "ぎょうじゃ", "じとく", "ばいどく",
        "しおから", "みがる", "はなうた", "ひがた", "ばたい", "させん", "いちず", "ふそう", "ぼうとく", "めいろう", "ぼんよう", "やまがた",
        // かえ: 買え 先頭、かな は末尾(辞書に かな の項目があり、それが根拠で かな が変換候補の列に残っていた。3756、ユーザ指定)
        "かえ"
    ]

    // 派生基底のLM優位昇格の例外読み(ユーザレビュー 2639: 現状の辞書順が正)。
    // 商談/閉廷/棲息/沈澱 が先頭のままで良い(LM最良の 昇段/平定/生息/沈殿 を上げない)
    static let derivationLMPromotionDeniedReadings: Set<String> = [
        "ちんでん", "しょうだん", "へいてい", "せいそく"
    ]

    // 派生(活用基底・postfix語幹)の候補並びを整える(かいてある対策の一般化):
    // (1) seed の並び(書く/描く…)を先頭へ — 派生が正書から出るように。
    // (2) 生の辞書順が LM 実勢と大きく乖離している読みは LM 最良の辞書語を先頭へ
    //     (2545 の派生版: 出演しちゃう が 出捐しちゃう の下に沈む型の構造対応。
    //     スイープ真性90件の一掃。ガードは 2545 と同じ gap/主読み/ユーザ矯正済み除外。2639)
    // (3) かな識別(候補==読み)は LM 優位なら先頭へ(ある/やる 等)、劣位で先頭に居る
    //     場合は末尾へ(かく 等)。生の辞書順は 書く rank15・有る先頭 等の歪みがある。
    // 可能動詞(のみほせる=飲み干せる)が五段動詞(のみほす=飲み干す)と別の辞書エントリとして収録されていて、
    // その順が 飲乾せる→飲干せる→飲み乾せる→飲み干せる と五段側(飲み干す rank0)と食い違う。派生(のみほせない)
    // は可能動詞の一段ルールが先に立つのでこの順が表に出ていた(2820)。五段側の並びに揃える
    private static let potentialVerbEndingToConsonantStem: [Character: Character] = [
        "せ": "す", "け": "く", "げ": "ぐ", "て": "つ", "ね": "ぬ", "べ": "ぶ", "め": "む", "れ": "る", "え": "う"
    ]
    func potentialVerbBaseCandidatesAlignedToConsonantStem(_ candidates: [String], reading: String) -> [String] {
        let chars = Array(reading)
        // seed のある読み(ならせる=鳴らせる 先頭 等)は人手の並びが最終なので触らない
        guard chars.count >= 3, chars.last == "る", candidates.count >= 2,
            KanaKanjiSeedDictionary.seed[reading] == nil,
            let consonantStemEnding = Self.potentialVerbEndingToConsonantStem[chars[chars.count - 2]] else {
            return candidates
        }
        let consonantStemReading = String(chars.dropLast(2)) + String(consonantStemEnding)
        // 基底が本物の五段動詞のときだけ並べ替える(2868)。おさめる は一段動詞で、
        // おさむ は動詞として登録が無い(オサム/修/収/治 等の人名)。それを可能動詞の基底と
        // 誤認して、収める 先頭の辞書順が人名の並び(治→修→納→収)で塗り替えられていた。
        // のみほせる の基底 のみほす は全候補が consonantStem-su を持つので従来どおり働く
        guard store.hasConsonantStemVerbClass(reading: consonantStemReading) else {
            return candidates
        }
        let consonantStemCandidates = candidatesForReading(
            consonantStemReading,
            ajoutVocabulary: store.ajoutVocabulary(),
            initialAjoutVocabulary: store.initialAjoutVocabulary(),
            systemCandidateMode: .surface
        )
        guard !consonantStemCandidates.isEmpty else {
            return candidates
        }
        // 五段の語幹(飲み干)順に、対応する可能動詞(飲み干せる)を並べ直す。漢字候補の全部が五段に対応する
        // (=純粋な可能動詞の読み)ときだけ。かける(書ける/描ける は 書く/描く に対応するが 掛ける は一段の別語)の
        // ような混在読みは触らない(掛ける を沈めてしまう)
        let potentialEnding = String(chars.suffix(2))
        let kanjiCandidates = candidates.filter { $0 != reading && Self.containsKanjiCandidate($0) }
        guard !kanjiCandidates.isEmpty else {
            return candidates
        }
        let consonantStemStems = Set(consonantStemCandidates.filter { $0.count >= 2 }.map { String($0.dropLast()) })
        guard kanjiCandidates.allSatisfy({ $0.count >= 3 && consonantStemStems.contains(String($0.dropLast(2))) }) else {
            return candidates
        }
        var aligned: [String] = []
        for consonantStem in consonantStemCandidates where consonantStem.count >= 2 {
            let potential = String(consonantStem.dropLast()) + potentialEnding
            if kanjiCandidates.contains(potential), !aligned.contains(potential) {
                aligned.append(potential)
            }
        }
        return aligned + candidates.filter { !aligned.contains($0) }
    }

    func orderedDerivationBaseCandidates(_ candidates: [String], reading: String) -> [String] {
        var ordered = potentialVerbBaseCandidatesAlignedToConsonantStem(candidates, reading: reading)
        if let seedOrder = KanaKanjiSeedDictionary.seed[reading] {
            let seedSet = Set(seedOrder)
            let seeded = seedOrder.filter { ordered.contains($0) }
            ordered = seeded + ordered.filter { !seedSet.contains($0) }
        } else if !Self.derivationLMPromotionDeniedReadings.contains(reading),
            store.ajoutVocabulary()[reading] == nil,
            store.learnedDictionary()[reading] == nil,
            let currentFirst = ordered.first {
            let kanjiCandidates = ordered.filter { $0 != reading && Self.containsKanjiCandidate($0) }
            let costs = store.wordLMUnigramCosts(for: kanjiCandidates)
            if let best = kanjiCandidates.min(by: { (costs[$0] ?? Int.max) < (costs[$1] ?? Int.max) }),
                let bestUni = costs[best],
                best != currentFirst,
                (costs[currentFirst] ?? Int.max) - bestUni >= Self.lmDominantDictBoostMinGap {
                // 読み跨ぎの誤昇格防止(2545と同じ主読みガード。word_cost 記録なしは主読み扱い)
                let isMainReading: Bool
                if let wc = store.wordCosts(for: reading)[best],
                    let minWc = store.candidateMinWordCosts(for: [best])[best] {
                    isMainReading = wc - minWc <= Self.lmDominantDictBoostMaxReadingGap
                } else {
                    isMainReading = true
                }
                if isMainReading {
                    ordered.removeAll { $0 == best }
                    ordered.insert(best, at: 0)
                }
            }
        }
        guard ordered.contains(reading) else {
            return ordered
        }
        // seed のある読みは人手の並びが最終決定(2644)。かな識別の LM 昇格が seed の
        // 漢字先頭を覆す(とる: かな とる が corpus 優位で、seed {取る,…} を差し置いて
        // とっていて 等の派生でかなが先頭化)のを防ぐ。かな先頭にしたい読みは seed の
        // 先頭にかなを書けばよい(うまい 等の既存流儀)。
        if KanaKanjiSeedDictionary.seed[reading] != nil {
            return ordered
        }
        let others = ordered.filter { $0 != reading }
        guard !others.isEmpty else {
            return ordered
        }
        if isLMKanaPreferred(reading: reading, among: others) {
            return [reading] + others
        }
        if ordered.first == reading {
            return others + [reading]
        }
        return ordered
    }

    func preferredLeadingKatakanaCandidates(
        fromSystemCandidates candidates: [String],
        reading: String
    ) -> Set<String> {
        let uniqueSystemCandidates = uniqueCandidates(from: candidates)

        guard !uniqueSystemCandidates.isEmpty else {
            return []
        }

        var protectedCandidates = Set<String>()

        // 読みと一致する候補をシステム順に走査し、最初に non-katakana が
        // 現れるまでに登場した katakana を保護対象にする。
        // 読みと無関係な kanji 候補(例: 「かっと」に対する 褐土 が rank0)で
        // 早期 break しないよう、 mismatch する候補は単にスキップする。
        for candidate in uniqueSystemCandidates {
            if KanaTextNormalizer.normalizedReading(candidate) != reading {
                continue
            }
            if !Self.isPureKatakanaCandidate(candidate) {
                break
            }
            protectedCandidates.insert(candidate)
        }

        // LM(コーパス)でかな表記が優位な語(やっぱり: かな6438/カタカナ未収録)は
        // native のかなが正書なので、辞書先頭がカタカナでも保護しない。
        // 外来語(パン/アンケート等)はカタカナ側が LM 優位なので保護が維持される。
        if !protectedCandidates.isEmpty {
            let costs = store.wordLMUnigramCosts(for: [reading] + Array(protectedCandidates))
            if let kanaCost = costs[reading],
                protectedCandidates.allSatisfy({ (costs[$0] ?? Int.max) > kanaCost }) {
                return []
            }
        }

        return protectedCandidates
    }

    // 地域接尾(県/道/府/都/市/町/村/州/郡/国)で終わる語幹+産(産地表記)は、敬称さん
    // 合成(愛知県さん=bfsPostfix 1040)より優先する(愛知県産/北海道産 等。2410)。
    // 人名(田中さん)は語幹末尾が地域接尾でないため対象外。
    static let regionalSuffixCharactersBeforeSan: Set<Character> = [
        "県", "道", "府", "都", "市", "町", "村", "州", "郡", "国"
    ]
    static let regionalProduceBoost = 200
    // 国名+さん の 産(スペイン産)を敬称の合成(Spainさん/スペインさん=postfix 1040)より前に出す幅(3537)
    static let countryProduceBoost = 300

    func applyRegionalProduceBoost(
        for reading: String,
        to scores: inout [String: Int]
    ) {
        guard reading.hasSuffix("さん") else {
            return
        }
        // 国名(語幹に国旗の表層 🇪🇸さん が並ぶ)+さん はカタカナ語幹の 産 を敬称の合成より前に(スペイン産。ユーザ指定 3537)
        let stemIsCountry = scores.keys.contains { candidate in
            candidate.hasSuffix("さん") && Self.isFlagEmojiSurface(String(candidate.dropLast(2)))
        }
        // 手で補った地名(references/place_names_add.json。ピュイ)+さん も同じ(ピュイ産。4265、ユーザ報告)。姓・名でもある語(根路銘)は除く
        let stemReading = String(reading.dropLast(2))
        let stemPlaceNames = store.placeNameKinds(for: stemReading)
        let stemPersonNames = stemPlaceNames.isEmpty ? [:] : store.personNameKinds(for: stemReading)
        for candidate in scores.keys
        where candidate.count >= 3 && candidate.hasSuffix("産") {
            let beforeSan = candidate[candidate.index(candidate.endIndex, offsetBy: -2)]
            let stem = String(candidate.dropLast())
            if Self.regionalSuffixCharactersBeforeSan.contains(beforeSan) {
                scores[candidate, default: 0] += Self.regionalProduceBoost
            } else if stemIsCountry, Self.isKatakanaString(stem) {
                scores[candidate, default: 0] += Self.countryProduceBoost
            } else if stemPlaceNames[stem] == Self.registeredPlaceNameKind, stemPersonNames[stem] != "姓", stemPersonNames[stem] != "名" {
                scores[candidate, default: 0] += Self.countryProduceBoost
            } else if Self.isProduceOriginPlace(reading: stemReading, surface: stem) {
                // 産地として言う地名(新潟産/青森産。4267)
                scores[candidate, default: 0] += Self.countryProduceBoost
            }
        }
    }

    func applySeedSingleKanjiPriorityBoost(
        for reading: String,
        to scores: inout [String: Int]
    ) {
        guard let seedCandidates = KanaKanjiSeedDictionary.seed[reading],
            !seedCandidates.isEmpty else {
            return
        }

        for (index, candidate) in uniqueCandidates(from: seedCandidates).enumerated() {
            // seed 先頭は最強ブースト。かな正書の seed(これ/それ/あなた 等、先頭がかな)でも
            // 先頭を持ち上げる。以前は index0 が漢字の時だけで、先頭かな+2番目漢字の seed
            // (これ:[これ,此れ])だと 2番目の熟語ブーストに先頭かなが逆転されていた。
            if index == 0 {
                scores[candidate, default: 0] += Self.seedLeadingKanjiCandidateBoost
            }

            if Self.isSingleKanjiCandidate(candidate) {
                let boost = max(
                    24,
                    Self.seedSingleKanjiPriorityBaseBoost - (index * Self.seedSingleKanjiPriorityStep)
                )
                scores[candidate, default: 0] += boost
            } else if index > 0,
                Self.containsKanjiCandidate(candidate) || candidate == reading
                    || KanaKanjiConverter.hiraganizedKanaOnlySurface(candidate) == reading {
                // 複数字の熟語 seed(高校/孝行, 描く 等)を seed 順で辞書ベースの上へ。
                // 先頭は上の leading ブーストで既に持ち上がるため index>0 のみ対象。
                // SudachiDict の rank で「々」形容動詞群が頻出熟語を埋める歪みを是正する。
                // 非漢字(カタカナ/かな語)への一般拡張は 山田>やまだ 等の序列を崩すため
                // 不採用(2098で検証済み)だが、かな識別(候補==読み)と seed 掲載の
                // カタカナ識別(オス/メス 等=ひらがな化が読みと一致する人手選別)は対象 —
                // 元クラス抑制対象のカタカナは素点が最下位級で、seed 再割当(持ち点の
                // 並べ替え)だけでは浮上できない。
                let boost = max(
                    200,
                    Self.seedLeadingKanjiCandidateBoost - (index * Self.seedOrderedKanjiCompoundStep)
                )
                scores[candidate, default: 0] += boost
            }
        }
    }

    // seed 掲載語同士の相対順を seed 順に固定する(スコア値の集合はそのままに再割当)。
    // ブースト絶対量の調整では、かな識別が別経路の加点(識別ボーナス等)を拾って seed
    // 先頭(平仮名)を追い越したり、合成の二重加点(平がな=辞書+postfix)に届かなかったり、
    // 読みごとに過不足が変わって安定しない。順序だけを保証すれば非 seed 候補との相対
    // 位置は保たれる。学習済み候補は除外(学習 > seed の序列を維持)。
    func applySeedOrderNormalization(
        for reading: String,
        learningScoresForReading: [String: Int],
        to scores: inout [String: Int]
    ) {
        guard let seedCandidates = KanaKanjiSeedDictionary.seed[reading] else {
            return
        }
        let present = uniqueCandidates(from: seedCandidates).filter {
            scores[$0] != nil && learningScoresForReading[$0] == nil
        }
        guard present.count >= 2 else {
            return
        }
        let values = present.compactMap { scores[$0] }.sorted(by: >)
        for (index, candidate) in present.enumerated() {
            scores[candidate] = values[index]
        }
    }

    func applyInflectionRankingHeuristics(
        for reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        systemCandidates: [String],
        inflectionDerivedCandidates: Set<String>,
        to scores: inout [String: Int]
    ) {
        guard let matchedSuffix = matchingInflectionRankingSuffix(for: reading) else {
            applyConsonantStemImperativeBoost(
                for: reading,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode,
                to: &scores
            )
            applyConsonantStemVolitionalBoost(
                for: reading,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode,
                to: &scores
            )
            applyStativeSouBoost(
                for: reading,
                inflectionDerivedCandidates: inflectionDerivedCandidates,
                to: &scores
            )
            applyAdjectiveSaBoost(
                for: reading,
                inflectionDerivedCandidates: inflectionDerivedCandidates,
                to: &scores
            )
            applyKanaLeadAdjectiveFormPreference(for: reading, to: &scores)
            // カ変の明示ペア(きはじめる→来始める 等)は活用順位サフィックスに無い語尾でも
            // 成立する。ここで抜けると 来始める(979)がかな識別(980)の下に残る(2658)
            applyKuruCandidateBoost(for: reading, to: &scores)
            return
        }

        let trustedDirectCandidates = Set(systemCandidates.prefix(3))
        // 語尾が活用らしく見えるだけの読み(ふくさよう の よう)。活用の派生が 1 つも無く、辞書の先頭語が語LMに
        // 普通の頻度で載る漢字語なら、語尾一致の +220 を合成(福+さよう/吹く+さよう)には与えない。
        // 副作用(1200)が +220 された 福さよう(1260)以下 19 個の下だった(ユーザ報告 3420)
        let suffixLooksInflectedOnly: Bool = {
            guard inflectionDerivedCandidates.isEmpty,
                let rank0 = systemCandidates.first,
                rank0 != reading,
                !containsHiragana(rank0),
                !KanaKanjiConverter.isPureKatakanaCandidate(rank0),
                let unigram = store.wordLMUnigramCosts(for: [rank0])[rank0] else {
                return false
            }
            return unigram <= Self.lmDominantDictBoostMaxBestUnigram
        }()
        // 純カタカナの suffix 一致語(ハネダ/シマダ: 語尾 ダ がかな だ に一致)は Sudachi の強調収穫で、
        // LM 未収録なら +500 の対象にしない(+220 のかな識別と同じ扱い)。LM に在る カナダ/オランダ/ホンダ は従来どおり(3214)
        let katakanaCandidates = scores.keys.filter { KanaKanjiConverter.isPureKatakanaCandidate($0) }
        let katakanaUnigrams = katakanaCandidates.isEmpty ? [:] : store.wordLMUnigramCosts(for: katakanaCandidates)

        for candidate in Array(scores.keys) {
            var delta = 0

            if inflectionDerivedCandidates.contains(candidate) {
                // 正規の活用形(書かない/食べない 等)は、語幹+ない の分解ゴミ(呵々ない/田部ない)
                // や辞書の別候補より確実に上位へ。postfix(1120)+語尾(220) を超える強めのブースト。
                delta += 500
            } else if hasMatchingInflectionRankingSuffix(candidate, readingSuffix: matchedSuffix) {
                // 読み全体が1語として辞書に実在する suffix 一致語(少ない/危ない 等)は、
                // 派生の +500(酸くない/漉くない)に逆転されないよう同等のブーストを与える。
                // かな識別(すくない 等)は 220 のままにして辞書順(漢字先頭)を保つ。
                if candidate != reading, systemCandidates.contains(candidate),
                    !KanaKanjiConverter.isPureKatakanaCandidate(candidate) || katakanaUnigrams[candidate] != nil {
                    delta += 500
                } else if !(suffixLooksInflectedOnly && !systemCandidates.contains(candidate)) {
                    delta += 220
                }
            } else if !containsHiragana(candidate),
                !trustedDirectCandidates.contains(candidate) {
                // Readings that look inflected should not prioritize pure-kanji name-like entries,
                // except for top-ranked direct dictionary candidates which are trusted common words.
                delta -= 260
            }

            if delta != 0 {
                scores[candidate, default: 0] += delta
            }
        }

        applyCopulaLookingWholeWordBoost(
            for: reading,
            systemCandidates: systemCandidates,
            inflectionDerivedCandidates: inflectionDerivedCandidates,
            to: &scores
        )
        applyKuruCandidateBoost(for: reading, to: &scores)
        applyConsonantStemImperativeBoost(
            for: reading,
            ajoutVocabulary: ajoutVocabulary,
            initialAjoutVocabulary: initialAjoutVocabulary,
            systemCandidateMode: systemCandidateMode,
            to: &scores
        )
        applyConsonantStemVolitionalBoost(
            for: reading,
            ajoutVocabulary: ajoutVocabulary,
            initialAjoutVocabulary: initialAjoutVocabulary,
            systemCandidateMode: systemCandidateMode,
            to: &scores
        )
        // 活用語尾の加点(+500)を足し終えたあとに、かな正書の形容詞のかなを先頭へ(3332)
        applyKanaLeadAdjectiveFormPreference(for: reading, to: &scores)
    }

    // 読みが だ で終わる(コピュラに見える)とき、読み全体が辞書先頭の常用語(羽田/上田/島田 等の姓、体/涙/間)なら
    // X+だ 合成(1260)とかな識別(1417)の上へ出す幅。活用派生(噛んだ 1700)には勝たせない(かんだ は 噛んだ が先)。
    // 該当は 135 読み(だ 終わりで辞書先頭の unigram≤6800)。池田/岡田/山田/浜田 は個別 seed で救済されていたが
    // はねだ→ハネダ/羽根だ、うえだ→うえだ/上だ、しまだ→シマダ/島だ のように 羽田/上田/島田 が 12〜23 位に沈む
    // 氷山の一角型だった(ユーザ報告 3214)
    static let copulaLookingWholeWordBoost = 300

    func applyCopulaLookingWholeWordBoost(
        for reading: String,
        systemCandidates: [String],
        inflectionDerivedCandidates: Set<String>,
        to scores: inout [String: Int]
    ) {
        guard reading.count >= 3, reading.hasSuffix("だ"),
            let rank0 = systemCandidates.first,
            rank0 != reading,
            !KanaKanjiConverter.isPureKatakanaCandidate(rank0),
            !inflectionDerivedCandidates.contains(rank0),
            scores[rank0] != nil,
            let unigram = store.wordLMUnigramCosts(for: [rank0])[rank0],
            unigram <= Self.lmDominantDictBoostMaxBestUnigram else {
            return
        }
        scores[rank0, default: 0] += Self.copulaLookingWholeWordBoost
    }

    // 様態そう(連用形+そう=「買いそう/降りそう/来そう」looks like ~ing)は活用派生スコア
    // (980)のまま辞書名詞群に沈み候補に出ない。控えめなブーストで top 圏へ出す(名詞を
    // 完全に押しのけない中庸値。#1 独占ではなく「出てくる」ことを狙う)。読み末尾が
    // 様態そう系のときだけ、そう系で終わる活用派生候補に加点する。
    static let stativeSouBoost = 220
    static let multiClauseStativeSouReadingSuffixes = ["そうです", "そうだ", "そうな", "そうに", "そうで", "そう"]
    func applyStativeSouBoost(
        for reading: String,
        inflectionDerivedCandidates: Set<String>,
        to scores: inout [String: Int]
    ) {
        guard let suffix = Self.multiClauseStativeSouReadingSuffixes.first(where: { reading.hasSuffix($0) }),
            reading.count > suffix.count else {
            return
        }
        // 元の い形容詞がかな正書(seed 先頭がかな: うまい/すごい、misc の かな識別: おいしい)なら
        // かな派生(うまそうな/うまそうに)にも同じ加点をして先頭を保つ。うまそう は個別 seed で
        // かな先頭だったが、そうな/そうに は漢字だけが +220 されて 旨そうな が先頭になっていた(2784)
        let adjectiveBase = String(reading.dropLast(suffix.count)) + "い"
        let keepsKanaLead = KanaKanjiSeedDictionary.seed[adjectiveBase]?.first == adjectiveBase
            || hasCuratedKanaIdentity(for: adjectiveBase)
        for candidate in inflectionDerivedCandidates where candidate.hasSuffix(suffix) {
            // かな識別(買いそう が かな のまま=かいそう)は素通りと同じなので対象外。
            guard (candidate != reading && containsKanji(candidate)) || (candidate == reading && keepsKanaLead) else {
                continue
            }
            scores[candidate, default: 0] += Self.stativeSouBoost
        }
    }

    // かな正書の い形容詞(seed 先頭がかな: おもしろい/うまい/すごい、misc の かな識別: おいしい)の活用形は、
    // かな(おもしろくない/おもしろさ/おもしろかった)を先頭にする(3332、ユーザ指定)。様態の そう(上)だけでなく
    // 形容詞の活用語尾全般に広げた一般則。読み末尾を活用語尾で剥がして 語幹+い が かな先頭の形容詞なら、
    // 読みそのもの(かな)の点を最上位+1 にする。かなが候補に無いときは何もしない
    static let kanaLeadAdjectiveInflectionSuffixes: [String] = [
        "くなかった", "かったら", "かったです", "くないです", "くなくて", "かった", "くない", "ければ", "くて",
        "そうな", "そうに", "そうだ", "そう", "さ", "く", "げ"
    ]
    func applyKanaLeadAdjectiveFormPreference(for reading: String, to scores: inout [String: Int]) {
        guard let current = scores[reading] else {
            return
        }
        // 形容詞+がる の活用形(おもしろがって)も同じ(3723、ユーザ報告: 打鍵の途中の 面白 に がって を継ぎ足す合成の点が
        // がる の派生の点に足され、面白がって が おもしろがって の前に出た)
        for suffix in Self.kanaLeadAdjectiveInflectionSuffixes + Self.adjectiveGaruInflectionForms.map(\.readingSuffix)
        where reading.hasSuffix(suffix) && reading.count > suffix.count {
            let base = String(reading.dropLast(suffix.count)) + "い"
            guard KanaKanjiSeedDictionary.seed[base]?.first == base || hasCuratedKanaIdentity(for: base) else {
                continue
            }
            let top = scores.filter { $0.key != reading }.values.max() ?? current
            if current <= top {
                scores[reading] = top + 1
            }
            return
        }
    }

    // 形容詞の さ 名詞化(辛い→辛さ)。Sudachi は「形容詞+さ」を生産的な派生として扱い、
    // core_lex 86万行のうち さ で終わる名詞は40件しかない(寒さ/暑さ/高さ/長さ 等の慣用形のみ)。
    // そのため 辛さ/甘さ/苦さ/弱さ/優しさ は辞書に存在せず活用派生(980)でしか出ない一方、
    // 終助詞さ の postfix 素通り(1120)が から+さ を全候補に付けるため、レア人名(嘉良さ/迦羅さ/
    // 佳羅さ…)が20件並んで 辛さ を押し下げる。読み末尾が さ で、語幹+い が adjective-i と
    // して実在するときだけ、その派生候補を辞書語と同じ 1200 相当まで持ち上げる。
    // ゲートを「候補の語幹+い が adjective-i」に置くことで、五段サ行の未然形(話す→話さ)や
    // 単なる名詞は対象外になる。
    // LM 圧倒的最良の辞書候補を rank0 の上へ出す一般機構(2544)のゲート値。
    // 一括スイープ(tools/audit_lm_rank_mismatch.py)で、常用語(行動/思想/更新/解放 等
    // 1218読み)がレア語の辞書 rank 順に埋もれたままと判明した。従来は げんかい/いがい/
    // いしょく 等を1件ずつ seed 矯正していた氷山の一角問題の構造対応。
    // - 最良候補の unigram がこの値以下(=会話でも使う常用語)
    static let lmDominantDictBoostMaxBestUnigram = 6800
    // - rank0 の unigram との差がこの値以上(または rank0 が LM 未収録)
    static let lmDominantDictBoostMinGap = 1200
    // - 読み跨ぎの誤昇格(宇宙=たかおき 等)を防ぐ: この読みの word_cost が
    //   表層の全読み最安からこの値以内(=主読み)であること
    static let lmDominantDictBoostMaxReadingGap = 500
    static let adjectiveSaBoost = 220
    // 形容動詞さ名詞化のブースト。語幹の word_cost 差(検挙6498 vs 謙虚7798 等)を
    // 跨いで非文法のサ変名詞+さ を確実に下へ送る(い形の220は同族間の並び用で小さい)。
    static let naAdjectiveSaBoost = 600
    // LM 圧倒的最良の辞書候補を rank0 の上へ(ゲート定数のコメント参照)。
    // 辞書層(1200)内での並び替えなので、curated(2400)/学習(2280)のユーザー明示矯正には
    // 勝たない。seed 掲載読みは人手の並び指定を尊重して対象外。かな識別は既存の
    // かな首位化(applySameReadingScriptPreference)が担当するため対象外。
    func applyLMDominantDictCandidateBoost(
        for reading: String,
        systemCandidates: [String],
        to scores: inout [String: Int]
    ) {
        guard reading.count >= 2,
            systemCandidates.count >= 2,
            KanaKanjiSeedDictionary.seed[reading] == nil else {
            return
        }

        let rank0 = systemCandidates[0]
        let unigrams = store.wordLMUnigramCosts(for: systemCandidates)
        var best: (surface: String, uni: Int)?
        for candidate in systemCandidates where candidate != reading {
            guard let uni = unigrams[candidate] else { continue }
            if best == nil || uni < best!.uni {
                best = (candidate, uni)
            }
        }
        guard let best,
            best.surface != rank0,
            best.uni <= Self.lmDominantDictBoostMaxBestUnigram else {
            return
        }
        if let rank0Uni = unigrams[rank0],
            rank0Uni - best.uni < Self.lmDominantDictBoostMinGap {
            return
        }
        // 読み跨ぎの誤昇格(宇宙=たかおき 等、別読みの主表層が LM を持ち込む)を防ぐ:
        // この読みの word_cost が表層の全読み最安に近い(=主読み)場合だけ昇格する。
        // word_cost 記録なし(こうげん の 光源 型=データ欠落)は主読みとみなす。
        if let wc = store.wordCosts(for: reading)[best.surface],
            let minWc = store.candidateMinWordCosts(for: [best.surface])[best.surface],
            wc - minWc > Self.lmDominantDictBoostMaxReadingGap {
            return
        }

        // アンカーは rank0 でなく辞書候補群の現最高スコア(rank0 が調整で2位以下に居る
        // 読み=こうしん の 香信 等でも、確実に辞書層の先頭へ出すため)。
        let dictTop = systemCandidates.compactMap { scores[$0] }.max() ?? 0
        let target = dictTop + 40
        if scores[best.surface, default: 0] < target {
            scores[best.surface] = target
        }
    }

    // 「単漢字+ない」の素通り合成断片(件ない/券ない/千ない 等)が複数チャネルの累積で
    // 読み全体の辞書語(県内 uni5537/圏内)を追い越す構造の是正(2618)。
    // 断片は「辞書に無い 1漢字+ない」に限定 — 切ない/危ない は辞書掲載なので対象外、
    // 濃くない 等の活用合成(語幹2字以上)も対象外。LM unigram 実在の辞書語だけを
    // 断片群の直上へ持ち上げる(相対順は維持)。せんない の 詮ない(1699)のような
    // 高スコアの正当語は跨がない(断片 top 基準の底上げのみ)。
    // 候補を断片群(いちばん上の点が fragmentTop)のすぐ上へ持ち上げる。渡した並びを保つため、前のものほど高い下駄を
    // 履かせる。すでに断片より上にある候補は触らない。下の 3 つの補正が同じ 6 行を書いていた(3842)
    static func liftCandidates(_ lifted: [String], above fragmentTop: Int, in scores: inout [String: Int]) {
        for (index, candidate) in lifted.enumerated() {
            let target = fragmentTop + 40 + (lifted.count - index)
            if scores[candidate, default: 0] < target {
                scores[candidate] = target
            }
        }
    }

    func applyDictOverNaiFragmentBoost(
        for reading: String,
        systemCandidates: [String],
        to scores: inout [String: Int]
    ) {
        guard reading.count >= 3, reading.hasSuffix("ない"),
            !systemCandidates.isEmpty else {
            return
        }
        let dictSet = Set(systemCandidates)
        // 断片クラスタ: 辞書非掲載の「1文字(かな以外)+ない」
        var fragmentTop = 0
        for (candidate, score) in scores where candidate.count == 3 && candidate.hasSuffix("ない") {
            guard !dictSet.contains(candidate),
                let head = candidate.first,
                !("ぁ"..."ん").contains(head), !("ァ"..."ヶ").contains(head) else {
                continue
            }
            fragmentTop = max(fragmentTop, score)
        }
        guard fragmentTop > 0 else {
            return
        }
        // LM unigram 実在の辞書語(読み全体が1語)を、断片群の直上へ。相対順維持のため
        // 上位から降順の下駄を履かせる。既に断片より上の語(線内 2495 等)は触らない
        let unigrams = store.wordLMUnigramCosts(for: systemCandidates)
        let lifted = systemCandidates.filter { unigrams[$0] != nil && $0 != reading }
        Self.liftCandidates(lifted, above: fragmentTop, in: &scores)
    }

    // 「多字語+末尾1かな」の素通り合成断片(実業か/演算し 等)が読み全体の
    // 辞書語(実業家/演算子)を追い越す構造の是正(2637、〜家問題の一般対応)。
    // applyDictOverNaiFragmentBoost の同型で、断片は「辞書非掲載の 漢字含み+読み末尾の
    // 1かな」に限定。対象末尾は か/し のみ(scoped): だ/は/が は 来たんだ/夏は 等の
    // 正当な助詞・縮約合成が同じ形になり、レア辞書語(木反田/夏羽)の誤昇格を招くため
    // 対象外(全スイートで実証済み)。だ/は 系の実害読みは seed で個別是正する。
    // 持ち上げは LM unigram 実在の辞書語を先(相対順維持)、次いでその他の辞書候補
    // (実業科/実業課 等のレア複合)— 断片より辞書語が下に居る状態だけを直す。
    static let tailKanaFragmentBoostTails: Set<Character> = ["か", "し"]

    func applyDictOverTailKanaFragmentBoost(
        for reading: String,
        systemCandidates: [String],
        to scores: inout [String: Int]
    ) {
        guard reading.count >= 3,
            let tail = reading.last,
            Self.tailKanaFragmentBoostTails.contains(tail),
            !systemCandidates.isEmpty else {
            return
        }
        let dictSet = Set(systemCandidates)
        // 断片クラスタ: 辞書非掲載の「漢字含み(2文字以上)+末尾1かな」
        var fragmentTop = 0
        for (candidate, score) in scores where candidate.count >= 3 && candidate.last == tail {
            guard !dictSet.contains(candidate) else { continue }
            let stem = String(candidate.dropLast())
            guard Self.containsKanjiCandidate(stem) else { continue }
            fragmentTop = max(fragmentTop, score)
        }
        guard fragmentTop > 0 else {
            return
        }
        let unigrams = store.wordLMUnigramCosts(for: systemCandidates)
        let lmBacked = systemCandidates.filter { unigrams[$0] != nil && $0 != reading }
        let others = systemCandidates.filter { unigrams[$0] == nil && $0 != reading }
        let lifted = lmBacked + others
        Self.liftCandidates(lifted, above: fragmentTop, in: &scores)
    }

    // 「頭1かな+漢字含み」の素通り合成断片(あ闊歩句/あ尾っぽ句 等)が、読み全体の
    // 活用派生(赤っぽく/青っぽく)を追い越す構造の是正(2650)。ない断片ブーストの鏡像。
    // 断片=読み頭のかな1字で始まり、残りに漢字を含む非辞書・非派生の合成。
    // 持ち上げ=漢字含みの活用派生を断片群の直上へ(相対順維持)。お茶/ご飯 等の
    // 辞書語は dictSet 側なので断片扱いされない。
    func applyDerivedOverHeadKanaFragmentBoost(
        for reading: String,
        systemCandidates: [String],
        inflectionDerivedCandidates: Set<String>,
        to scores: inout [String: Int]
    ) {
        guard reading.count >= 4,
            let head = reading.first,
            ("ぁ"..."ん").contains(head),
            !inflectionDerivedCandidates.isEmpty else {
            return
        }
        let dictSet = Set(systemCandidates)
        var fragmentTop = 0
        for (candidate, score) in scores where candidate.first == head && candidate.count >= 3 {
            guard candidate != reading,
                !dictSet.contains(candidate),
                !inflectionDerivedCandidates.contains(candidate),
                Self.containsKanjiCandidate(String(candidate.dropFirst())) else {
                continue
            }
            fragmentTop = max(fragmentTop, score)
        }
        guard fragmentTop > 0 else {
            return
        }
        let lifted = inflectionDerivedCandidates
            .filter { $0 != reading && Self.containsKanjiCandidate($0) }
            .sorted { (scores[$0] ?? 0) > (scores[$1] ?? 0) }
        Self.liftCandidates(lifted, above: fragmentTop, in: &scores)
    }

    func applyAdjectiveSaBoost(
        for reading: String,
        inflectionDerivedCandidates: Set<String>,
        to scores: inout [String: Int]
    ) {
        guard reading.count >= 3, reading.hasSuffix("さ") else {
            return
        }

        var boosted = false

        // い形容詞の連用さ名詞化(辛さ/弱さ 等)。
        let adjectiveReading = String(reading.dropLast()) + "い"
        let adjectiveClassMap = store.systemInflectionMetadata(for: adjectiveReading).classMap
        if !adjectiveClassMap.isEmpty {
            for candidate in inflectionDerivedCandidates where candidate.hasSuffix("さ") {
                // かな識別(からさ のまま)は素通りと同じなので対象外。
                guard candidate != reading, containsKanji(candidate) else {
                    continue
                }
                let adjectiveCandidate = String(candidate.dropLast()) + "い"
                guard adjectiveClassMap[adjectiveCandidate] == InflectionClass.adjectiveI else {
                    continue
                }
                scores[candidate, default: 0] += Self.adjectiveSaBoost
                boosted = true
            }
        }

        // 形容動詞語幹+さ(謙虚さ/便利さ)。い形容詞と違い活用メタデータでは判定できない
        // ため、連文節の様態そうクランプと同じ prev→な の bigram 実績ゲート(2120)で
        // 形容動詞性を判定する。サ変名詞+さ(検挙さ 等の非文法)は な が続かないので
        // 昇格せず沈む(けんきょさ→検挙さ 対策。2543)。
        let stemReading = String(reading.dropLast())
        let kanjiStems = systemCandidates(for: stemReading, mode: .lesDeux).filter { containsKanji($0) }
        if !kanjiStems.isEmpty {
            let naCosts = store.wordLMBigramCosts(for: kanjiStems.map { ($0, "な") })
            for stem in kanjiStems {
                let candidate = stem + "さ"
                guard let naCost = naCosts["\(stem)\tな"],
                    naCost <= KanaKanjiConverter.multiClauseNaAdjectiveBigramThreshold,
                    scores[candidate] != nil else {
                    continue
                }
                scores[candidate, default: 0] += Self.naAdjectiveSaBoost
                boosted = true
            }
        }

        // かな識別(からさ)は末尾へ。から は LM で 嘉良/唐 等より低コスト(2848)なため派生の
        // 基底として最優先され、からさ が先頭に居座る。さ 名詞化が成立する読みでは かな は
        // 求められないので、他候補の最小点より下へ落として末尾に置く(消さずに残す)。
        guard boosted, scores[reading] != nil else {
            return
        }
        let otherScores = scores.filter { $0.key != reading }.values
        if let minimum = otherScores.min() {
            scores[reading] = minimum - 1
        }
    }

    func hasMatchingInflectionRankingSuffix(
        _ candidate: String,
        readingSuffix: String
    ) -> Bool {
        if candidate.hasSuffix(readingSuffix) {
            return true
        }

        guard let katakanaSuffix = readingSuffix.applyingTransform(
            .hiraganaToKatakana,
            reverse: false
        ),
            katakanaSuffix != readingSuffix else {
            return false
        }

        return candidate.hasSuffix(katakanaSuffix)
    }

    func applyNumericUnitFallbackPriorityBoost(
        for reading: String,
        fallbackCandidates: [String],
        to scores: inout [String: Int]
    ) {
        guard hasLeadingNumberPrefix(in: reading),
            !fallbackCandidates.isEmpty else {
            return
        }

        for candidate in fallbackCandidates {
            scores[candidate, default: 0] += Self.numericUnitFallbackCandidateBoost
        }
    }

    // 連濁・促音便形の助数詞読み(ぼん/ぽん/びき/ぴき/ぷん/ぱつ/ぱい)+数詞 の複合を辞書級へ。
    // 連濁形は数詞に付いた時にしか現れない(単独で ぼん と読む助数詞は無い)ので、同読みの
    // レア辞書語(さんぼん の 三盆/山本/上鳳)より 3本/三本 を上に置ける。清音形(ほん/ひき)は
    // にほん→日本 のような一般語と衝突するため対象にしない(算用優先の並びは基礎点差で維持)。
    func applyVoicedCounterNumericCompoundBoost(
        for reading: String,
        candidates: [String],
        to scores: inout [String: Int]
    ) {
        guard !candidates.isEmpty, Self.hasVoicedCounterSuffixReading(reading) else {
            return
        }
        for candidate in candidates {
            scores[candidate, default: 0] += Self.voicedCounterNumericCompoundBoost
        }
    }

    // 読みが「数詞+連濁/促音便形の助数詞」か。清音形も助数詞マップに在ることを条件にして、
    // 濁点付きの一般語(ぶん=分 等、清音側に助数詞が無い読み)を巻き込まない。
    static func hasVoicedCounterSuffixReading(_ reading: String) -> Bool {
        for counterReading in numericCounterSuffixCandidatesByReading.keys
        where reading.count > counterReading.count && reading.hasSuffix(counterReading) {
            guard let first = counterReading.first,
                let devoiced = sequentialVoicingDevoicedKanaCharacter[first] else {
                continue
            }
            let devoicedReading = String(devoiced) + counterReading.dropFirst()
            guard numericCounterSuffixCandidatesByReading[devoicedReading] != nil else {
                continue
            }
            let numberReading = String(reading.dropLast(counterReading.count))
            if japaneseNumberReadingValue(numberReading) != nil {
                return true
            }
        }
        return false
    }

    func hasLeadingNumberPrefix(in text: String) -> Bool {
        let trimmed = trimmingLeadingNumberPrefix(from: text)
        return !trimmed.isEmpty && trimmed != text
    }

    func applyConsonantStemImperativeBoost(
        for reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        to scores: inout [String: Int]
    ) {
        for pattern in Self.consonantStemPatterns where reading.hasSuffix(pattern.eForm) {
            guard let stem = removingSuffix(reading, suffix: pattern.eForm) else {
                continue
            }

            let baseReading = stem + pattern.dictionaryEnding
            let baseCandidates = Set(
                candidatesForReading(
                    baseReading,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            )

            guard !baseCandidates.isEmpty else {
                continue
            }

            for candidate in Array(scores.keys) where candidate.hasSuffix(pattern.eForm) {
                let candidateStem = String(candidate.dropLast(pattern.eForm.count))
                let baseCandidate = candidateStem + pattern.dictionaryEnding

                guard baseCandidates.contains(baseCandidate) else {
                    continue
                }

                scores[candidate, default: 0] += Self.consonantStemImperativeCandidateBoost
            }
        }
    }

    // 五段の意志形(行こう/書こう/読もう…=oForm+う)は活用ゴミではなく実在動詞の派生。
    // 「いこう→意向/移行/以降…」のような同音異義の名詞群(辞書1200)に埋もれて最下位に
    // 落ちるのを防ぐため、基本形(行く 等)が辞書にあることを確認したうえでブーストする。
    // 一段/カ変/サ変の意志形(よう/こよう/しよう)は inflectionRankingSuffixes 側で +500 され
    // るため対象外。ここは consonantStem(oForm≠よ)専用。
    func applyConsonantStemVolitionalBoost(
        for reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        to scores: inout [String: Int]
    ) {
        for pattern in Self.consonantStemPatterns {
            let volitionalEnding = pattern.oForm + "う"

            guard reading.hasSuffix(volitionalEnding),
                let stem = removingSuffix(reading, suffix: volitionalEnding) else {
                continue
            }

            let baseReading = stem + pattern.dictionaryEnding
            let baseCandidates = Set(
                candidatesForReading(
                    baseReading,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            )

            guard !baseCandidates.isEmpty else {
                continue
            }

            // サ変名詞の五段化(解す=解する/会す=会する 等)の意向形はまれ。真正五段(話す→
            // 話そう)だけを優先したいので、基底の語幹がサ変名詞(〜する が成立)の時は
            // 意向ブーストを外す(かいそう→解そう/会そう/介そう が名詞・様態を押しのける対策)。
            let stemIsSuruVerbNoun: Bool = {
                guard pattern.dictionaryEnding == "す" else { return false }
                let suruReading = stem + "する"
                let suruCandidates = candidatesForReading(
                    suruReading,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
                return !suruCandidates.isEmpty
            }()

            for candidate in Array(scores.keys) where candidate.hasSuffix(volitionalEnding) {
                let candidateStem = String(candidate.dropLast(volitionalEnding.count))
                let baseCandidate = candidateStem + pattern.dictionaryEnding

                guard baseCandidates.contains(baseCandidate) else {
                    continue
                }
                // サ変名詞語幹(解/会/介)+する が成立し、その漢字語幹の場合は五段化意向の
                // ブーストを外す(解そう 等)。真正五段(話す)の 話そう は suruReading=はなする が
                // 成立しないので従来どおりブーストされる。
                if stemIsSuruVerbNoun, containsKanji(candidateStem) {
                    continue
                }

                scores[candidate, default: 0] += Self.consonantStemVolitionalCandidateBoost
            }
        }
    }

    // 辞書の主要語を活用族の先頭直下へ(2657): かくした は活用派生の族(隠した/画した/劃した/
    // 匿した/かくした=+500 で 1480〜1476)が族ごと辞書語 格下(1200)を跨ぎ、格下 が6番目
    // だった。族の先頭(隠した)が辞書語に勝つのは正当だが、劣位の派生(画した/劃した)や
    // かな識別(かくした)まで主要語を跨ぐのは不当。読み全体で辞書 rank0・Sudachi 連接コスト
    // が収穫底値未満・LM 収録・漢字含み・非カタカナの語を、活用族先頭の直下へ置く。
    // はなした の 咄下(wc10000)、かった の カッタ(カタカナ)は条件で外れる。seed/学習/
    // 追加語彙のある読みは呼び出し側ガードで対象外。
    func applyDictWordOverInflectionSiblingsBoost(
        for reading: String,
        systemCandidates: [String],
        inflectionDerivedCandidates: Set<String>,
        to scores: inout [String: Int]
    ) {
        guard reading.count >= 3, !inflectionDerivedCandidates.isEmpty,
            let dictTop = systemCandidates.first,
            dictTop != reading,
            containsKanji(dictTop),
            !Self.isKatakanaString(dictTop),
            !inflectionDerivedCandidates.contains(dictTop),
            let dictScore = scores[dictTop] else {
            return
        }
        let inflectionScores = inflectionDerivedCandidates.compactMap { scores[$0] }
        guard let topInflection = inflectionScores.max(), topInflection > dictScore else {
            return
        }
        let wordCost = store.wordCosts(for: reading)[dictTop] ?? Int.max
        guard wordCost < CandidateScore.harvestTierWordCostFloor,
            store.wordLMUnigramCosts(for: [dictTop])[dictTop] != nil else {
            return
        }
        // 先頭以外の派生を1つ下げて主要語の席を空ける(同点タイブレーク=文字数/辞書順に
        // 頼らない)。族内の相対順は保たれる
        for sibling in inflectionDerivedCandidates where sibling != dictTop {
            if let score = scores[sibling], score < topInflection {
                scores[sibling] = score - 1
            }
        }
        scores[dictTop] = topInflection - 1
    }

    // 形式名詞「とき」はかなが正書(2690)。連体修飾を受けた 〜するとき/〜というとき/〜のとき は
    // かな、時刻そのものを指す 3時/その時刻 は漢字、という書き分けが標準。辞書に句として
    // 両形が入っている読み(いざというとき: 時=rank0/かな=rank1)で漢字が先頭に出ていた。
    // keepKana(= かなが正書と判定済み)の読みでだけ、同じ読みのかな識別を漢字版の直上へ置く。
    // 提示層は「かな先頭の維持」しかしないため、ここで並べ替える必要がある
    func applyFormalNounTokiKanaPreference(
        for reading: String,
        to scores: inout [String: Int]
    ) {
        guard Self.formalNounTokiTails.contains(where: { reading.hasSuffix($0) }),
            scores[reading] != nil,
            shouldKeepKanaIdentityLeading(for: reading) else {
            return
        }
        // 「とき」を「時」に置き換えた表層(いざという時)より上に置く
        let kanjiForm = reading.replacingOccurrences(of: "とき", with: "時")
        guard kanjiForm != reading, let kanjiScore = scores[kanjiForm] else {
            return
        }
        let kanaScore = scores[reading, default: 0]
        if kanaScore <= kanjiScore {
            scores[reading] = kanjiScore + 1
        }
    }

    static let formalNounTokiTails = ["とき", "ときに", "ときは", "ときの", "ときも", "ときには"]

    // 形容詞の連用形(高く/寒く/近く)の順位補正(2026-08-27)。規則(く←い)で供給はされるが
    // 順位補正が無く、たかく→高久/多角/他覚… と人名・熟語に埋もれて 高く が9番目だった。
    // 汎用の inflectionRankingSuffixes に "く" を足すと たく→炷く/卓 のような く で終わる
    // 一般の読みまで巻き込む(卓/択 が沈む)ので、
    // 「読みが く で終わる」かつ「活用派生」かつ「LM が辞書先頭より安い」ものだけ引き上げる
    // 述語+終助詞クラスタ(きく+かも/かな/よね 等)の単文節候補で、終助詞部分が漢字化した
    // 合成(菊鹿も/麴嘉も)を、終助詞をかなに保つ候補(聞くかも)より下へ送る(2705)。
    // 語幹(読みからクラスタを除いた部分)が inflection_classes の用言(動詞/形容詞)のときだけ
    // 適用し、ひらがな→平仮名(語幹 ひらが は用言でない)のような正当な語には触れない。
    // 連文節側は述語直後の終助詞クラスタをクランプ済みで、単文節と候補バー合流(単文節#1 を
    // 2位に挿入)で 菊鹿も が2位に食い込んでいた(ユーザ報告 2705)。
    static let predicateFinalParticleKanjiTailPenalty = 300

    // て/で+ください(依頼の補助動詞)で終わる読みの単文節候補で、て形をかなに保たない合成
    // (仕手ください/為手ください/志手ください=名詞 して+ください)を、てください を含む候補
    // (してください/選んでください)より下へ送る(2720)。連文節側は してください を返すが、
    // 候補バーは単文節#1 を2位に挿入するため 仕手ください が2位に食い込んでいた。
    static let teKudasaiKanjiPenalty = 300

    func applyTeKudasaiKanaPreference(for reading: String, to scores: inout [String: Int]) {
        for tail in ["てください", "でください", "てください", "でください"]
        where reading.count > tail.count && reading.hasSuffix(tail) {
            let kanaMarker = String(tail.prefix(1)) + "くださ"
            for candidate in scores.keys where !candidate.contains(kanaMarker) {
                scores[candidate, default: 0] -= Self.teKudasaiKanjiPenalty
            }
            return
        }
    }

    func applyPredicateFinalParticleClusterPreference(
        for reading: String,
        to scores: inout [String: Int]
    ) {
        for cluster in Self.multiClauseFinalParticleReadings
        where cluster.count >= 2 && reading.count > cluster.count + 1 && reading.hasSuffix(cluster) {
            let stem = String(reading.dropLast(cluster.count))
            let classMap = inflectionMetadata(for: stem).classMap
            guard classMap.values.contains(where: { $0 != "suru" }) else {
                continue
            }
            for candidate in scores.keys where !candidate.hasSuffix(cluster) {
                scores[candidate, default: 0] -= Self.predicateFinalParticleKanjiTailPenalty
            }
            return
        }
    }

    func applyAdjectiveContinuativeBoost(
        for reading: String,
        dictionaryCandidates: [String],
        inflectionDerivedCandidates: Set<String>,
        to scores: inout [String: Int]
    ) {
        // 辞書に読みの項目が無い読み(すくなく)は、派生以外の最高点候補(postfix の すくなく エコー/守宮なく 等)を
        // 比較相手にする(2731)。かなエコー(unigram すくなく 7884)も 少なく 4770 より高ければ越える
        let comparisonTop = dictionaryCandidates.first
            ?? scores.filter { !inflectionDerivedCandidates.contains($0.key) || $0.key == reading }
                .max(by: { $0.value < $1.value })?.key
        guard reading.count >= 3, reading.hasSuffix("く"),
            !inflectionDerivedCandidates.isEmpty,
            let dictTop = comparisonTop,
            let dictTopScore = scores[dictTop] else {
            return
        }
        // 対象は「基底が い形容詞」の派生に限る(高く←高い)。辞書形の動詞(炷く 等)は
        // 活用派生ではないので入らない
        let adjectiveBase = String(reading.dropLast()) + "い"
        let adjectiveBaseCandidates = self.systemCandidates(
            for: adjectiveBase,
            mode: KanaKanjiCandidateSourceMode.lesDeux
        )
        guard adjectiveBaseCandidates.contains(where: { $0.hasSuffix("い") }) else {
            return
        }
        let costs = store.wordLMUnigramCosts(for: Array(inflectionDerivedCandidates) + [dictTop])
        // 辞書先頭は unigram 必須(従来どおり慎重に)。辞書項目の無い読みの比較相手(合成)は unigram 無し=最弱とみなす
        let dictTopCost: Int
        if let cost = costs[dictTop] {
            dictTopCost = cost
        } else if dictionaryCandidates.isEmpty {
            dictTopCost = Int.max
        } else {
            return
        }
        // 複数の派生(少なく 4770/少く 7xxx)が対象になるときは LM の安い順に並べる(同点だと短い 少く が先に出る。2731)
        let eligible = inflectionDerivedCandidates.filter { candidate in
            guard candidate != reading, candidate.hasSuffix("く"), let cost = costs[candidate], cost < dictTopCost,
                let score = scores[candidate], score <= dictTopScore else {
                return false
            }
            return true
        }.sorted { (costs[$0] ?? Int.max) < (costs[$1] ?? Int.max) }
        for (index, candidate) in eligible.enumerated() {
            scores[candidate] = dictTopScore + eligible.count - index
        }
    }

    func applyKuruCandidateBoost(
        for reading: String,
        to scores: inout [String: Int]
    ) {
        for form in Self.kuruInflectionForms where reading.hasSuffix(form.readingSuffix) {
            for candidate in Array(scores.keys) where candidate.hasSuffix(form.kanjiOutputSuffix) {
                scores[candidate, default: 0] += Self.kuruKanjiCandidateBoost
            }
        }
    }

    func matchingInflectionRankingSuffix(for reading: String) -> String? {
        for suffix in Self.inflectionRankingSuffixes where reading.hasSuffix(suffix) {
            return suffix
        }

        return nil
    }
}
