import Foundation

// 連文節変換(案A1: 語コスト版ビタビ)。単語 n-gram LM(unigram/bigram+backoff)で
// ラティスを組み、Viterbi 最尤経路を候補にする。コスト定数・読み集合・連語表などの
// 静的テーブル群は KanaKanjiConverter+MultiClauseTables.swift に分離(2026-08-17)。
extension KanaKanjiConverter {
    // 確保の実測用(3096): multiClauseCandidates の段階境界で呼ぶ。テストが差し込んで段階ごとの確保数を数える。
    // 通常は nil(Optional の nil 判定 1 回だけ)
    // キーボード側のデバッグ版の計測(ConversionPhaseRecorder。3857)も差し込むので public
    nonisolated(unsafe) public static var multiClausePhaseProbe: ((String) -> Void)?
    // トレース用の環境変数は 1 回だけ読む(ProcessInfo.environment は呼ぶたびに辞書を組み直し、変換ごとに約 800 回確保していた。3096)
    // 変換ごとの大きな作業容器を使い回す(計画文書 案 2。3097)。ノード配列や ID 対の表は 1 回の変換で数十 KB の
    // 大きな確保になり、毎回作り直すとアリーナの大きな塊の区画を出入りして断片化を育てる。容量を保ったまま空にして
    // 次の変換に渡す。同時に走る変換(背景の候補生成と主スレッド)にはそれぞれ別の容器が渡る(プールが空なら新規)。
    // 中身は次の変換の先頭で空にする(戻す時点では入れ子関数の文脈がまだ配列を参照していて、その場で空にすると複製になる)
    final class MultiClauseScratch {
        var nodes: [MultiClauseNode] = []
        var unigramSurfaces = Set<String>()
        var localSymbolIndex: [String: Int32] = [:]
        var unigramCostByID: [Int32: Int] = [:]
        var bigramPairs: [(String, String)] = []
        var seenPairs = Set<UInt64>()
        var bigramCostByIDPair: [UInt64: Int] = [:]
        var bigramCosts: [String: Int] = [:]
        var edgeDeltaMemo: [UInt64: Int] = [:]
    }

    func takeMultiClauseScratch() -> MultiClauseScratch {
        withStateLock { multiClauseScratchPool.popLast() } ?? MultiClauseScratch()
    }

    func returnMultiClauseScratch(_ scratch: MultiClauseScratch) {
        withStateLock {
            if multiClauseScratchPool.count < 2 {
                multiClauseScratchPool.append(scratch)
            }
        }
    }

    // 前の打鍵の経路選びの結果の控え(4065)。1 字打ち足すたびに読み全体の経路を選び直すと、40 字前後で 1 打鍵 120ms かかっていた。
    // 経路の点は語の手前側だけで決まり、語より後ろの文字は最大 12 字しか見ない(下調べ 4065)。読みの頭の一致が L 字なら、
    // L - multiClauseViterbiReuseMargin より手前で終わる語は、語の中身(指紋)がそろっていれば前回の点と前の語をそのまま使える
    struct MultiClauseViterbiReuse {
        let contextKey: String
        let chars: [Character]
        let globalSignature: String
        let fingerprints: [String]
        let nodesEndingAt: [[Int]]
        let lmKnownWordCrossesBoundary: [Bool]
        let countryNameStartPositions: Set<Int>
        let placeNameStartPositions: Set<Int>
        let best: [Int]
        let backPointer: [Int]
    }
    // 語より後ろを見る規則の最大 12 字+読みの終わりでだけ立つ語の 1 字
    static let multiClauseViterbiReuseMargin = 13
    // 控えの数。1 回の打鍵で連文節を別の読み(断片)でも呼ぶので 1 件だと上書きされる
    static let multiClauseViterbiReuseLimit = 4
    // 計測・照合用の切り替え(テストだけが変える)
    nonisolated(unsafe) static var multiClauseViterbiReuseEnabled = true
    #if DEBUG
    // 照合: 使い回したときも全部計算し直して点と前の語を比べ、違えば記録して全部計算の結果を使う(テスト用)
    nonisolated(unsafe) static var multiClauseViterbiReuseVerification = false
    nonisolated(unsafe) static var multiClauseViterbiReuseMismatches: [String] = []
    nonisolated(unsafe) static var multiClauseViterbiReuseHits = 0
    #endif

    // 動詞の辞書形の直後の かなの まい への加点(使う所のコメント参照。3851)。3851 では下の DEBUG 専用の囲みの中に置いていて、
    // Release 構成だけビルドが通らなかった(3877 で外へ出した)
    // 用言の直後の かね+助詞 を 金 にする加点(使う所のコメント参照。4246)
    static let multiClauseKaneNounAfterPredicateBonus = 4000
    static let multiClauseKaneNounFollowingParticles: Set<Character> = ["に", "を", "が", "は", "も", "で", "の"]
    static let multiClauseKaneNounPrecedingKana: Set<Character> = ["う", "く", "ぐ", "す", "つ", "ぬ", "ぶ", "む", "る", "た", "だ", "い"]
    // ってば の直後の 漢字 1 字の語・辞書に無い かな の素通り の減点(使う所のコメント参照。4244)
    static let multiClauseSingleKanjiAfterTtebaPenalty = 4000
    static let multiClauseNegativeConjectureMaiAfterVerbBonus = 3000
    static let multiClauseNegativeConjectureMaiAfterVerbCost = 1500
    // かなで書く動詞の辞書形(かなの語は辞書形の述語の印が付かないので名指しする)
    static let multiClauseKanaVerbsBeforeNegativeConjectureMai: Set<String> = [
        "ある", "じゃある", "ではある", "でもある", "する", "いる", "なる", "くる", "やる", "できる", "いく", "わかる", "しれる",
    ]
    // Viterbi で前の語として調べる幅(3849。これも 3877 まで DEBUG 専用の囲みの中にあった)。前の語の点が、同じ位置で終わる語の最良よりこれ以上高ければ、その組は調べない。
    // 長い文 8 つを測ると、組の 24% は前の語が位置の最良から 20,000 より離れていた(加点・減点の規則を 1 組ずつ全部
    // 調べていて、連文節の時間の半分以上が Viterbi だった)。一括検査の 5,118 読みでは、選ばれた経路の語の前の語は
    // 位置の最良から最大 5,884。経路から外れた語には 20,000 を超えて離れた前の語が最良のもの(安い前の語からの組に
    // 大きな減点が付く語。35 読み)があり、その語の点は変わるが、変換結果は 5,305 読みで前と同じ。加点は 1 つで最大 10,000
    static let multiClauseViterbiPrevCostMargin = 20000
    #if DEBUG
    // テストからトレースを点けるための口。xcodebuild のコマンドラインからは
    // 環境変数がテスト実行プロセスまで届かないことがあるため(3141)
    nonisolated(unsafe) static var multiClauseTraceForced = false
    static var multiClauseTraceEnabled: Bool {
        multiClauseTraceForced || multiClauseTraceEnabledFromEnvironment
    }
    static let multiClauseTraceEnabledFromEnvironment = ProcessInfo.processInfo.environment["MULTI_TRACE"] != nil
    // 3 つの環境変数は DEBUG だけで読む(3316)。消費側(MULTITRACE/SINGLETRACE の print)はすべて #if DEBUG で、
    // Release では読むだけ読んで使っていなかった(セキュリティー検査 2026-10-02)。Release に環境変数の参照を残さない
    static let multiClauseTraceEdgesEnabled = ProcessInfo.processInfo.environment["MULTI_TRACE_EDGES"] != nil
    static let singleTraceEnabled = ProcessInfo.processInfo.environment["SINGLE_TRACE"] != nil
    #endif
    // 連語ボーナス表の頭(紙\t印刷 → 紙)。変換ごとに split で組み直していた(3096)。
    // 目的語で決まる動詞の表から合流した頭(旗→振 等)も含める(3777。助詞の複製ノードはこの集合の頭にだけ作られる)
    static let multiClauseAcrossNoCollocationHeads: Set<String> = Set(multiClauseAcrossNoCollocationBonusesByPrevPrev.keys)

    // chars[range] から String を作る。String.init<S: Sequence>(S) は ArraySlice<Character> に特殊化されず、
    // 要素ごとにプロトコル証人経由で確保していた(打鍵あたり約 900 回。3096)。Character の append は直呼び
    @inline(__always)
    static func spanString(_ chars: [Character], _ range: Range<Int>) -> String {
        var result = ""
        for index in range {
            result.append(chars[index])
        }
        return result
    }

    @inline(__always)
    static func spanString(_ chars: [Character], _ range: PartialRangeFrom<Int>) -> String {
        spanString(chars, range.lowerBound..<chars.count)
    }

    // 名詞の直後の なんか/なんて(副助詞)の加減点(定数コメント参照。2888)。正の値は減点、負の値は加点。
    // DP と変種の差分の両方で使う(3743: 差分に無く、佐藤なんか の次に 佐藤南下/佐藤何課/佐藤軟化 が並んで さとう の兄弟 砂糖 が枠に入らなかった)
    // カタカナの名詞(ビール)にも掛ける。漢字の名詞だけだと びーるなんて で 麦酒+なんて(加点あり)が ビール+なんて に勝ち、
    // 単独の びーる(ビール 先頭)と逆転していた(4140、ユーザ指摘)
    func multiClauseNankaAfterNounCost(prev: MultiClauseNode, node: MultiClauseNode) -> Int {
        guard !prev.isKanaIdentity, containsKanji(prev.surface) || Self.isAllKatakanaWord(prev.surface),
            !prev.isInflectionDerived, !prev.isDictionaryFormPredicate,
            let nankaReading = Self.multiClauseNankaAdverbialReadings.first(where: { node.reading.hasPrefix($0) }) else {
            return 0
        }
        // 読みが なんか/なんて そのもの(なんか/南下/軟化)か、そのサ変派生(南下してない)だけ。
        // なんかい(何回)のような別語は対象外(全網テストで 顔何回も見たい が崩れた)
        if node.reading == nankaReading, node.isKanaIdentity {
            return -Self.multiClauseNankaKanaAfterNounBonus
        }
        if node.reading == nankaReading || node.isInflectionDerived, !node.surface.hasPrefix(nankaReading) {
            return Self.multiClauseNankaKanjiAfterNounPenalty
        }
        return 0
    }

    // 付属の語と同じ読みの名詞が、付属の語の位置に立ったときの加減点(4215、ユーザ報告・小説の検査)。DP と変種の差分の両方で使う。
    // ・読み じ: 時(じ)は 3時/到着時 のように数字か漢語の名詞に付く。かなで終わる語(薄い/きれいな/彼の/書いた)の後ろの 時 は とき と
    //   読むので、読み じ なら 字(うすいじ が 薄い時 で、薄い字 が候補に無かった。ユーザ報告)。地(じ)も同じ位置では まれ
    // ・読み よう: 用 は 来客用/祝い用 のように名詞に付く。述語(辞書形、た/だ/る で終わる活用形、かなの た)の後ろは ように/ような の よう
    //   (すこしゆるやかになったようにかんじられる が なった用に感じられる だった)。用だった の 1 ノードは同音語の減点の表で下げる
    // ・読み し: 入力の終わりの し は、助詞 に/を の後ろと連用形の名詞(上書き/一回り)の後ろなら する の連用形(オンにし/上書きし)。
    //   詩(し)は登録語(3968)で強く、あんぷのすいっちをおんにし が オンに詩 だった。かな の し を持ち上げ、に/を の後ろの名詞の し は下げる。
    //   連体の形の後ろ(彼の詩/美しいし)や が/は/と の後ろ(これが詩)は変えない
    // ・読み とこ: 連体の形の後ろの とこ は ところ のくだけた形。かな を持ち上げ、床 を下げる
    // ・読み と: 終助詞の かな の後ろの と は引用の と(なんでかなと が なんで叶人 だった。4216、ユーザ報告)
    // ・読み じゅう: 接尾の 中 は かな 1 字の後ろには付かない(しじゅう が し中 だった。4217)
    func multiClauseFunctionWordRivalCost(prev: MultiClauseNode, node: MultiClauseNode, isSentenceEnd: Bool) -> Int {
        if node.readingID == SID.じ {
            guard node.surfaceID == SID.時 || node.surfaceID == SID.地 || node.surfaceID == SID.字, let last = prev.surface.last else {
                return 0
            }
            // 連体の形だけ: 助詞 の/な、た/だ で終わる活用形、形容詞・動詞の辞書形。かなで終わる語を一律に見ると、連用形の名詞の後ろの
            // 時(申し込み時/支払い時)まで 字 になった(全テストで 2 本)
            let adnominal: Bool
            switch last {
            case "の", "な": adnominal = true
            case "た", "だ": adnominal = prev.isInflectionDerived || prev.isKanaIdentity
            case "い": adnominal = store.isDictionaryFormIAdjective(reading: prev.reading, candidate: prev.surface)
            case "る", "う", "く", "ぐ", "す", "つ", "ぬ", "ぶ", "む": adnominal = prev.isDictionaryFormPredicate
            default: adnominal = false
            }
            guard adnominal else { return 0 }
            if node.surfaceID == SID.時 { return Self.multiClauseJiTimeAfterKanaModifierPenalty }
            if node.surfaceID == SID.地 { return Self.multiClauseJiGroundAfterKanaModifierPenalty }
            return -Self.multiClauseJiLetterAfterKanaModifierBonus
        }
        if node.readingID == SID.よう {
            guard node.surfaceID == SID.用 else { return 0 }
            // かな の述語は た そのものと、った/んだ で終わる形(になった/だった/読んだ)だけ。あなた用に の あなた を巻き込まない
            let afterPredicate = prev.isDictionaryFormPredicate
                || (prev.isKanaIdentity && (prev.readingID == SID.た || prev.surface.endsWithLiteral("った") || prev.surface.endsWithLiteral("んだ")))
                || (prev.isInflectionDerived && (prev.surface.endsWithLiteral("た") || prev.surface.endsWithLiteral("だ") || prev.surface.endsWithLiteral("る")))
            return afterPredicate ? Self.multiClausePurposeNounAfterPredicatePenalty : 0
        }
        if node.readingID == SID.し {
            guard isSentenceEnd else { return 0 }
            // 助詞 に/を の直後か、漢字で始まる連用形の名詞(上書き/一回り)の直後だけ。と/が/も の後ろまで広げると、
            // すぴーどをおとし が 尾+と+し(落とし より安くなった)、これが詩 のような名詞の文も崩れる
            let afterCaseParticle = prev.isKanaIdentity && (prev.surfaceID == SID.に || prev.surfaceID == SID.を)
            if node.isKanaIdentity {
                guard afterCaseParticle || (!prev.isKanaIdentity && !prev.isInflectionDerived && prev.surface.count >= 2
                    && prev.surface.last.map { Self.multiClauseContinuativeNounTailCharacters.contains($0) } == true) else {
                    return 0
                }
                return -Self.multiClauseSentenceFinalSuruStemBonus
            }
            // 名詞の し(詩/市/死/氏…)は に/を の直後の入力の終わりには来ない
            return afterCaseParticle ? Self.multiClauseSentenceFinalNounShiAfterCaseParticlePenalty : 0
        }
        if node.readingID == SID.と {
            // 終助詞の かな+引用の と(定数コメント参照。4216)。文頭の かな は 仮名 の読みなので対象外
            guard node.isKanaIdentity, prev.isKanaIdentity, prev.readingID == SID.かな, prev.start > 0 else { return 0 }
            return -Self.multiClauseFinalKanaQuotativeToBonus
        }
        if node.readingID == SID.じゅう {
            // 接尾の 中(じゅう)は読みが かな 1 字の語の後ろには付かない(定数コメント参照。4217)。かな の し だけを見ると 市+中 に替わった
            guard node.surfaceID == SID.中, prev.reading.count == 1 else { return 0 }
            return Self.multiClauseJuuSuffixAfterSingleKanaPenalty
        }
        if node.readingID == SID.とこ {
            // 連体の形の後ろの とこ は ところ のくだけた形(私のとこは/裸になったとこ/走っていくとこで が 床 だった)。床 を下げるだけだと
            // と+子/常世/常葉 に替わったので、かな の とこ を持ち上げる。文頭の 床に就く/床の間 は変えない
            guard let last = prev.surface.last, Self.multiClauseAdnominalTailCharacters.contains(last) else { return 0 }
            if node.isKanaIdentity { return -Self.multiClauseColloquialTokoAfterAdnominalBonus }
            return node.surfaceID == SID.床 ? Self.multiClauseColloquialTokoAfterAdnominalBonus : 0
        }
        return 0
    }

    // 表記がカタカナ(と長音)だけの語か(ビール)。1 字だけのものは外す(助詞と紛れるカナ 1 字を名詞扱いしない)
    static func isAllKatakanaWord(_ surface: String) -> Bool {
        surface.count >= 2 && surface.allSatisfy { ("ァ"..."ヺ").contains($0) || $0 == "ー" }
    }


    // 人を指すノードか: 人名詞の表層(友達/彼)、その読みの辞書候補に人名詞があるもの(ともだち→友達)、
    // 敬称(さん/さま)、person_names の姓/名(2883)
    // 意志形(〜う/〜よう)+と+思う か(定数コメント参照。2973)。読みの先読みで判定する。
    // 表層が「かな + う」で終わること(行こう/食べよう)を条件にし、漢字で終わる名詞(以降)と
    // かな識別(いこう)は除く。活用供給か辞書語かは問わない
    static func isVolitionalBeforeOmou(node: MultiClauseNode, chars: [Character], n: Int) -> Bool {
        guard !node.isKanaIdentity,
            node.surface.endsWithLiteral("う"),
            node.reading.endsWithLiteral("う"),
            node.surface.count >= 3 else {
            return false
        }
        let beforeU = Array(node.surface)[node.surface.count - 2]
        guard "こそとのぼもよろお".contains(beforeU) else {
            return false
        }
        let prefix = multiClauseVolitionalBeforeOmouReadingPrefix
        guard node.end + prefix.count <= n else {
            return false
        }
        return Self.spanString(chars, node.end..<n).hasPrefix(prefix)
    }

    func isPersonReferentNode(_ node: MultiClauseNode, personNameKind: String?, mode: KanaKanjiCandidateSourceMode) -> Bool {
        if Self.multiClausePersonNounSurfaces.contains(node.surface) || personNameKind != nil {
            return true
        }
        if node.isKanaIdentity, Self.multiClausePersonNameHonorificReadings.contains(node.reading) {
            return true
        }
        if node.isKanaIdentity {
            return store.systemCandidates(for: node.reading, mode: mode).contains { Self.multiClausePersonNounSurfaces.contains($0) }
        }
        return false
    }

    // word_costs に収穫底値未満の同値が 2 つ以上あるか(辞書 rank による同点割りが要るか)
    static func hasRealWordCostTie(_ costMap: [String: Int]) -> Bool {
        var seen = Set<Int>()
        for cost in costMap.values where cost < KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor {
            if !seen.insert(cost).inserted {
                return true
            }
        }
        return false
    }

    func isParticleHeadedRareVerb(node: MultiClauseNode) -> Bool {
        isParticleHeadedRareVerb(
            surface: node.surface,
            reading: node.reading,
            isInflectionDerived: node.isInflectionDerived
        )
    }

    struct MultiClauseNode {
        let start: Int
        let end: Int
        let surface: String
        let reading: String
        let isDictWord: Bool   // 辞書/変換で得た語(true) or かな素通り(false)
        let isCurated: Bool    // 追加語彙/学習語彙(sacoche/misc.plist 等の手動キュレーション or 学習)由来
        let isInflectionDerived: Bool  // (b2) 活用エンジン供給ノード(買った/断線しやすい 等)
        let wordCost: Int?     // word_costs(読み+表層)のコスト。(b) 由来のみ。レア読み床上げに使う
        // inflection_classes に登録された辞書形述語(炊く/書く 等)。Sudachi の word_cost は
        // 動詞が単漢字名詞より系統的に高く、短spanレア読み床が動詞を過剰に床上げする
        // (炊く: uni7666→wc9118)ため、床上げを免除する。読み跨ぎの頻出表層
        // (良く(いく)等)はクラス未登録なので免除されず、床の保護は維持される。
        var isDictionaryFormPredicate: Bool = false
        // 表層==読み(かな識別)。DP の遷移ごとの String 比較(非 ASCII は正規化込みで高い)を避けるため保持(3039)
        let isKanaIdentity: Bool
        // 表層・読みの整数 ID(記号表 + 変換内の一時 ID)。列挙後に一括で振る(3052)
        var surfaceID: Int32 = -1
        var readingID: Int32 = -1
        var isSeedListed = false      // KanaKanjiSeedDictionary.seed[reading] に表層が載っているか(3053)
        var minWordCost: Int? = nil   // 表層の全読み最安 word_cost(candidate_min_word_costs。3053)
        // 連語の橋渡し助詞(紙+に+印刷 の に)を、連語の頭(紙)にだけ接続する複製ノードの印(2836)。
        // 通常の に ノードは最良の前ノード(神)しか backPointer に持たず、頭が最良でない連語(紙に印刷)を
        // 跨ぐボーナスが評価されなかった。頭を固定した複製を並走させ、次の遷移で連語ボーナスを受ける
        var boundHeadSurface: String? = nil
        // 頭固定の複製の頭が補助語彙の外来の固有名で LM に無い語か(固有名の並びの加点。3738)
        var boundHeadIsSupplementalLoanword = false
        // ノード集合(ボーナス/減点/選好の記録)のキー。以前は 26 箇所で "\(start)-\(end)-\(surface)" を
        // 遷移ごとにその場で組み立てていた。生成時に 1 回だけ作る(2805 リファクタ)
        let key: String
        let spanKey: String

        init(
            start: Int, end: Int, surface: String, reading: String,
            isDictWord: Bool, isCurated: Bool, isInflectionDerived: Bool, wordCost: Int?,
            isDictionaryFormPredicate: Bool = false,
            spanKey: String? = nil
        ) {
            self.start = start
            self.end = end
            self.surface = surface
            self.reading = reading
            self.isDictWord = isDictWord
            self.isCurated = isCurated
            self.isInflectionDerived = isInflectionDerived
            self.wordCost = wordCost
            self.isDictionaryFormPredicate = isDictionaryFormPredicate
            self.isKanaIdentity = surface == reading
            // 区間キーは変換ごとに作った表(spanKeyByStart)から受け取り、補間(一時確保 1〜2 回)を避ける(3096)
            let resolvedSpanKey = spanKey ?? "\(start)-\(end)"
            self.spanKey = resolvedSpanKey
            self.key = resolvedSpanKey + "-" + surface
        }
    }

    // minReadingCountOverride: 通常は4かな以上だが、単文節が候補ゼロの読み(のいみ 等の
    // 助詞始まり断片)は短くても連文節に断片解釈(の+意味)をさせる(呼び出し側の
    // フォールバック専用。2642)
    // 名詞+た 遮断(2657)の免除判定: prev の読み+た を活用エンジンに通し、prev.surface+た が
    // 生成形に含まれれば「連用形が名詞/curated として立っているだけの正当な過去形」
    // (出来+た/貼り忘れ+た)。核子+た/話+た は生成されないので遮断対象のまま。
    func isInflectedTaFormOfKnownVerb(prevSurface: String, prevReading: String?) -> Bool {
        guard let prevReading, !prevReading.isEmpty else {
            return false
        }
        // 読みごとに た形の一覧を覚える(3848)。以前は 読み+表記 ごとに覚えていたので、同じ読みの別の表記
        // (話/放し/離し)のたびに活用の生成をやり直していた(打鍵の模擬で 7.7%)
        if let forms = withStateLock({ multiClauseTaFormsByReading[prevReading] }) {
            return forms.contains(prevSurface + "た")
        }
        let forms = Set(inflectionCandidates(
            for: prevReading + "た",
            ajoutVocabulary: store.ajoutVocabulary(),
            initialAjoutVocabulary: store.initialAjoutVocabulary(),
            systemCandidateMode: .surface,
            limit: 16
        ))
        withStateLock {
            if multiClauseTaFormsByReading.count >= multiClauseInflectionCacheLimit {
                multiClauseTaFormsByReading.removeAll(keepingCapacity: true)
            }
            multiClauseTaFormsByReading[prevReading] = forms
        }
        return forms.contains(prevSurface + "た")
    }

    /// 直前の文字列の末尾にあるラテン文字の語(iPad版 の iPad)。末尾がラテン文字でなければ nil。
    /// 1 字の語(英文の a/I、A型 の A)は使わない(統計が薄く、文頭の短い漢字の語を立たせやすい。A型 は latinContextPreferredCandidates)。
    /// 呼び出し側は語の途中で切れていない文字列を渡す(切れていると別の語として LM を引いてしまう)
    public static func latinContextWord(in precedingText: String) -> String? {
        let word = precedingText.reversed().prefix { $0.isASCII && $0.isLetter }
        guard word.count >= 2 else { return nil }
        return String(word.reversed())
    }

    /// 直前の確定済みの 1 字が、名詞の終わりになりやすい字(漢字・カタカナ・ラテン文字)か。読みが助詞から始まってよいかの判定に使う(4138)
    /// 時間の単位(分/秒)は除く。1〜2分+にだしてください は 煮出して(時間+動詞 で助詞を挟まないことが多い。4138、ユーザ指摘)
    public static func isNounLikePrecedingCharacter(_ character: Character) -> Bool {
        if character == "分" || character == "秒" {
            return false
        }
        if character.isASCII {
            return character.isLetter
        }
        guard let scalar = character.unicodeScalars.first else {
            return false
        }
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3005:   // 漢字・々
            return true
        case 0x30A1...0x30FA, 0x30FC:   // カタカナ・長音
            return true
        default:
            return false
        }
    }

    // precedingCharacter: 入力欄で読みの直前にある確定済み文字(数字なら文頭の助数詞を持ち上げる。2887)
    // precedingText: 入力欄で読みの直前にある確定済みの文字列。末尾がラテン文字の語(Mac/iPad)なら、その語を文頭の代わりに
    // 置いて最初の語との bigram を効かせる(Mac→版、iPad→用。ラテン文字を確定してからかなを打つと 版では が ばんでは だった。
    // ユーザ報告 2026-12-06)。語の切り出しは latinContextWord(in:)
    public func multiClauseCandidates(
        for reading: String,
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        minReadingCountOverride: Int? = nil,
        precedingCharacter: Character? = nil,
        precedingText: String? = nil,
        composingText: String? = nil
    ) -> [String] {
        var candidates = multiClauseCandidatesBeforeLiteralKatakanaFilter(
            for: reading,
            systemCandidateMode: systemCandidateMode,
            minReadingCountOverride: minReadingCountOverride,
            precedingCharacter: precedingCharacter,
            precedingText: precedingText,
            composingText: composingText
        )
        // 使う人が選んだ表記は、どの表・設定の並びよりも先(4259、ユーザ指定)。数字の直後(3+かい)は、数字なしで選んだ表記なので掛けない
        if !candidates.isEmpty, !(precedingCharacter.map(Self.isCounterBoostDigit) ?? false),
            !reading.contains(where: { $0.isASCII && $0.isNumber }) {
            candidates = chosenSurfacesLeading(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        }
        // カタカナで打った部分が残っていない候補(後段の アイス→Ice の差し替え)は出さない(4056)。後段の並べ替えの後で外す
        guard let composingText else {
            return candidates
        }
        return Self.candidatesKeepingLiteralKatakana(candidates, composingText: composingText, reading: reading)
    }

    private func multiClauseCandidatesBeforeLiteralKatakanaFilter(
        for reading: String,
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        minReadingCountOverride: Int?,
        precedingCharacter: Character?,
        precedingText: String?,
        composingText: String?
    ) -> [String] {
        // 1 字の読みの単独の並びを決めた読み(singleKanaOrder、3999)では連文節を返さない。候補欄は連文節の最良を先頭に置くので、
        // き が LM の 樹 で始まった(実機 4003、単文節は 気/紀/木/記/樹 の指定どおりだった。ユーザ報告 4005)
        // 4 字以上の読みは、前に文字があっても返さない(文の途中の していし が し停止、はんのうし が 藩の牛 だった。4275)
        let standaloneReading = KanaTextNormalizer.normalizedReading(reading)
        if precedingCharacter == nil || standaloneReading.count >= 4,
            KanaKanjiSeedDictionary.singleKanaOrder[standaloneReading] != nil {
            return []
        }
        // 未確定にカタカナで打った部分(composingText のカタカナ)は、カタカナのまま 1 語として扱う(定数コメント参照。4056)
        let literalKatakanaRuns = composingText.map { Self.literalKatakanaRuns(composingText: $0, reading: reading) } ?? []
        if let composingText, literalKatakanaRuns.count == 1, literalKatakanaRuns[0].count == KanaTextNormalizer.normalizedReading(reading).count {
            // 未確定がすべてカタカナなら、打ったとおりのカタカナが答え
            return [composingText]
        }
        var candidates = multiClauseCandidatesBeforeKanjiRewrite(
            for: reading,
            systemCandidateMode: systemCandidateMode,
            minReadingCountOverride: minReadingCountOverride,
            precedingCharacter: precedingCharacter,
            contextWord: precedingText.flatMap(Self.latinContextWord(in:)),
            literalKatakanaRuns: literalKatakanaRuns,
            composingText: composingText
        )
        // 後段の並べ替えのどの段で先頭が替わったかを追跡に出す(MULTI_TRACE のときだけ。4105: いいきぶんだ の調査で足した)
        func traceStage(_ name: String) {
            #if DEBUG
            if Self.multiClauseTraceEnabled {
                print("MULTITRACE stage[\(reading)] \(name) first=\(candidates.first ?? "-") 次=\(candidates.dropFirst().prefix(2).joined(separator: "、"))")
            }
            #endif
        }
        traceStage("格子")
        // かなを先にする連語(音楽をかけて)の 2 番めに漢字の形(音楽を掛けて)を置く(定数コメント参照。4050)
        candidates = Self.kanaFirstCollocationSecondFormPlaced(candidates)
        // emoji 候補がオフなら絵文字を含む連文節の候補も出さない(3423)
        if !withStateLock({ emojiCandidatesEnabled }) {
            candidates.removeAll { Self.containsEmoji($0) }
        }
        // 記号・文字に紛れやすい絵文字を含む連文節の候補も出さない(C.1、4135)
        let suppressedEmojis = withStateLock({ suppressedConfusableEmojis })
        if !suppressedEmojis.isEmpty {
            candidates.removeAll { candidate in suppressedEmojis.contains(where: { candidate.contains($0) }) }
        }
        // 読み全体を学習した表記(あいふぉんでゅお→iPhone Duo)は連文節でも先頭に(3692)。読み全体の学習語彙は
        // 格子に載せない(3240)ため、別の学習語彙を頭にした合成(iPhone(学習)+デュオ)が最良になり、候補欄の先頭
        // (連文節が先)が iPhoneデュオ になっていた(ユーザ報告)。かな識別(表記==読み)はかなチップに任せる
        if !candidates.isEmpty {
            let normalized = KanaTextNormalizer.normalizedReading(reading)
            let learnedDictionary = store.learnedDictionary()
            // 新しく学習したものがもう先頭なら動かさない(前に学習した別の表記が、選び直した表記の前に出ていた。4259)
            let wholeLearned = (learnedDictionary[normalized] ?? []).filter { $0 != normalized }
            if let latest = wholeLearned.first, latest != candidates[0] {
                candidates = wholeLearned + candidates.filter { !wholeLearned.contains($0) }
            } else if let top = candidates.first,
                learnedDictionary.contains(where: { key, surfaces in
                    key != normalized && normalized.hasPrefix(key) && surfaces.contains { $0 != key && top.hasPrefix($0) }
                }) {
                // 読み全体に一致する一語が辞書・追加語彙にある(あいふぉんでゅお=iPhone Duo)ときも、学習語彙の部分一致
                // (あいふぉん=iPhone)を頭にした合成(iPhoneデュオ)より先頭に(ユーザ報告 3634)。iPhone を学習しただけで
                // 合成(床 1500+8329)が一語(8700)に勝っていた。一語は単文節の先頭(seed 順込み)で決め、合成は 2 番目に残す
                converter_wholeWordPromotion: do {
                    let wholeWords = store.wordCosts(for: normalized).filter { surface, cost in
                        surface != normalized && cost < KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor
                    }.map(\.key)
                    guard !wholeWords.isEmpty else {
                        break converter_wholeWordPromotion
                    }
                    let singleTop = self.candidates(for: reading, limit: 1, systemCandidateMode: systemCandidateMode).first
                    if let singleTop, wholeWords.contains(singleTop), singleTop != top {
                        candidates = [singleTop] + candidates.filter { $0 != singleTop }
                    }
                }
            }
        }
        candidates = learnedClausePhraseLead(reading: reading, candidates: candidates)
        traceStage("学習・一語")
        candidates = singleTopLeadBeforeParticle(reading: reading, candidates: candidates, systemCandidateMode: systemCandidateMode)
        traceStage("語+助詞")
        candidates = singlePredicateLeadBeforeFinalParticle(reading: reading, candidates: candidates, systemCandidateMode: systemCandidateMode)
        traceStage("述語+終助詞")
        // ……て+いた/いる の先頭を ……て までの先頭にそろえる(4030、ユーザ報告。りくえすとかけていた が リクエスト欠けていた)
        candidates = teFormLeadConsistentWithStem(
            reading: reading, candidates: candidates, systemCandidateMode: systemCandidateMode,
            minReadingCountOverride: minReadingCountOverride, precedingCharacter: precedingCharacter
        )
        traceStage("て形")
        // 表の語+助詞 1 字は 語だけの先頭+助詞 を先頭に(4027。単文節の最終段と同じ表)
        if let lead = particleFollowingSingleTopLead(reading: KanaTextNormalizer.normalizedReading(reading), mode: systemCandidateMode),
            candidates.first != lead {
            candidates = [lead] + candidates.filter { $0 != lead }
        }
        traceStage("表の語+助詞")
        // 2 番め以降も 語だけの seed の順+助詞(表の語だけ。単文節と同じ関数。4031)
        candidates = Self.particleFormsInSeedOrder(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        traceStage("seed の順+助詞")
        // 確定済みの数字の直後で、読み全体がカタカナの 1 語(ドリンク/シャトー)なら、その語を先頭に(3806)。文頭の助数詞の持ち上げで
        // 度+リンク(1度リンク)、社+とー(14社とー)が最良になっていた
        // 先頭が 助数詞の字+カタカナ・長音の切れ端(度+リンク)のときだけ(位である は 位+である で正しい。イデアル にしない)
        if precedingCharacter.map(Self.isCounterBoostDigit) ?? false, let top = candidates.first,
            let whole = self.candidates(for: reading, limit: 1, systemCandidateMode: systemCandidateMode).first,
            whole != top, whole.count >= 3, Self.isKatakanaString(whole),
            top.count >= 2, top.dropFirst().allSatisfy({ ("ァ"..."ヺ").contains($0) || $0 == "ー" }) {
            candidates = [whole] + candidates.filter { $0 != whole }
        }
        // 読み全体が補助語彙(vin 等)の一語で、単文節の先頭もその語なら、連文節でも先頭に(learningBOX 検査 3658)。
        // めるろー が メル+ろー の メルろー、ゆめのか が 夢のか、ぐりゅなーゔぇるとりーなー が 具リュなー… だった。
        // 単文節の先頭は補助語彙の昇格判定(同読みに LM 実在の一般語があれば昇格しない)を通っている
        // 確定済みの数字の直後で先頭が助数詞で始まる(1000+えんぶん=円分)ときは替えない(塩分 が vin にあり 1000塩分 だった。4041、ユーザ報告)
        let normalizedForSupplemental = KanaTextNormalizer.normalizedReading(reading)
        let digitCounterLed = (precedingCharacter.map(Self.isCounterBoostDigit) ?? false) && candidates.first.map { top in
            (1...normalizedForSupplemental.count).contains { length in
                Self.digitBoostCounterSurfaces(for: String(normalizedForSupplemental.prefix(length)))?.contains { top.hasPrefix($0) } ?? false
            }
        } ?? false
        if let top = candidates.first, !digitCounterLed {
            let normalized = normalizedForSupplemental
            let wholeWords = store.loadSupplementalSystemDictionary().candidates(for: normalized)
            if !wholeWords.isEmpty, !wholeWords.contains(top) {
                // 単文節の先頭から続く補助語彙の語をまとめて先頭へ(Erzeugerabfüllung の次に エアツォイガーアプフュルング)
                let single = self.candidates(for: reading, limit: 3, systemCandidateMode: systemCandidateMode)
                let lead = Array(single.prefix { wholeWords.contains($0) })
                if !lead.isEmpty {
                    candidates = lead + candidates.filter { !lead.contains($0) }
                }
            }
        }
        if !withStateLock({ ordinalMeKanjiPreferred }) {
            candidates = Self.applyOrdinalMeKanaFirst(to: candidates, digitPrefixed: precedingCharacter.map(Self.isCounterBoostDigit) ?? false)
        }
        // 受け身・尊敬の される が付かない サ変名詞+される(商品が醗酵される 等)を含む候補は後ろへ(3483)。
        // ラティスの減点で最良からは外れるが、差し替えの変種として 2 位以降に残るため
        let hasNonPassivizable = candidates.contains { Self.containsNonPassivizableSuruForm($0) }
        if hasNonPassivizable {
            candidates = candidates.filter { !Self.containsNonPassivizableSuruForm($0) }
                + candidates.filter { Self.containsNonPassivizableSuruForm($0) }
        }
        candidates = Self.katakanaCompoundOverKatakanaLatinTop(candidates)
        candidates = Self.allLatinOverMixedTop(candidates)
        candidates = Self.promoteKatakanaCounterpartOfLatinTop(candidates) { reading, katakana in
            scriptCounterpartSurface(for: reading, wantsLatin: false, plainKatakana: katakana)
        }
        candidates = Self.latinCounterpartOfKatakanaTop(candidates) { reading in
            scriptCounterpartSurface(for: reading, wantsLatin: true, plainKatakana: nil)
        }
        candidates = leadingLatinKatakanaCounterpart(reading: reading, candidates: candidates)
        candidates = latinFirstForRegisteredWordPlusParticle(reading: reading, candidates: candidates)
        candidates = registeredLatinVariantsFirst(reading: reading, candidates: candidates)
        candidates = personNounOverKanaMonoTop(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = placeNameSanOrdered(reading: reading, candidates: candidates, systemCandidateMode: systemCandidateMode)
        candidates = Self.liquorCategoryOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.brewingTsukuruOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.contextCuedHomophoneOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.upperLowerFloorOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        // 形式名詞の 目/め(X.13 のサブ項目。3790)。読みの手掛かりの差し替え(酷い目→ひどい目)の後に置き、先頭の 目 の直後に め の形を足す
        candidates = Self.applyFormalNounMeKana(
            to: candidates, reading: KanaTextNormalizer.normalizedReading(reading),
            enabled: withStateLock { formalNounMeKanaCandidatesEnabled }
        )
        #if DEBUG
        // ワイン用語優先(デバッグ版専用。3805): 読み全体・読み+助詞 が表の語なら先頭に
        if withStateLock({ wineTermPriorityEnabled }) {
            candidates = WineTermPriority.ordered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates, isSuruNoun: { self.store.isSuruNoun(reading: $0, candidate: $1) })
        }
        #endif
        // ワインの語はカタカナの形を先に(単独・助詞つき・文の中で揃える。ユーザ指定 3846)
        candidates = WineScriptOrdering.katakanaFirst(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.suruNounTabiOrdered(candidates)
        candidates = Self.nankaKanaSecondOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.tareSauceSecondOrdered(candidates)
        candidates = Self.yokuOrthographyOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.sweetnessOrthographyOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        // 2 番めが先頭の漢字を開いただけの形なら同音の漢字の候補を 2 番めに(4030、ユーザ報告。普通に送れました)。
        // 表で決めた かなの 2 番め(先ほど→さきほど)が勝つよう、その前に置く
        candidates = kanaOpenedSecondYieldsToHomophone(candidates)
        candidates = Self.kanaSecondVariantOrdered(candidates)
        candidates = Self.kanaScriptVariantSecond(candidates)
        // ひと言、一言 の順(4221、ユーザ指定)
        candidates = Self.hitokotoOrthographyOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.kanaLastOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates, removes: true)
        candidates = Self.leadingSurfaceOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = reduplicatedMimeticSuruOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.countBeforeOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.adverbAeteOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.sukiSugiOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.teHoshiiKanaFirstOrdered(candidates)
        // 動詞の終止形+終助詞の かい を 2 番めに(4211)。開いただけの形を 3 番めへ回す段(kanaOpenedSecondYieldsToHomophone)より後ろに置く
        candidates = Self.verbPlainFormKaiSecond(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.rareTonaruVerbLast(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        // 候補の後ろのほうに足す語(旧国名・州・藩。3862)を連文節の側にも 2 番めに足す。単文節の側だけだと、連文節の候補が多い読みで
        // 7 番め以降に落ちた(あわのくに の 阿波国、さしゅう の 佐州)。読み全体に辞書の語がほかに無いとき(単文節の先頭が表の語)は
        // 表の語が先頭(じゃくしゅう が 弱集、ぐうしゅう が ぐう集 と、区切った当て字が 若州/隅州 の前に来ていた)
        if !candidates.isEmpty,
           let surfaces = TrailingCandidateTable.surfacesByReading[KanaTextNormalizer.normalizedReading(reading)] {
            let singleTop = self.candidates(for: reading, limit: 1, systemCandidateMode: systemCandidateMode).first
            if let singleTop, surfaces.contains(singleTop) {
                candidates.removeAll { surfaces.contains($0) }
                candidates.insert(contentsOf: surfaces, at: 0)
            } else {
                let missing = surfaces.filter { !candidates.contains($0) }
                candidates.insert(contentsOf: missing, at: 1)
            }
        }
        // 決めた番めへ動かす語(references/kimono.plist の position のある行)は、連文節が候補を返す読みではこちらにも置く
        // (ひとつみ は連文節が 人積み などを返し、単文節の側に置いた 一つ身 が後ろに埋もれた。3876)
        if !candidates.isEmpty {
            candidates = TrailingCandidateTable.promoted(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        }
        candidates = Self.brewingMakeOrthographyOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        candidates = Self.cocktailMakeOrthographyOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        // 名詞+っぱなし(沖っぱなし/槍っぱなし/山車っぱなし)は後ろへ。経路は 連用形+っぱなし でも、区間の兄弟表記の差し替えで
        // 名詞が先頭に来ていた(3661)。直前が送り仮名のない漢字の候補(見/寝/出/居/着 の一字動詞は除く)
        if candidates.count >= 2, candidates.contains(where: { $0.contains("っぱなし") || $0.contains("っ放し") }) {
            func isNounPpanashi(_ candidate: String) -> Bool {
                for marker in ["っぱなし", "っ放し"] {
                    guard let range = candidate.range(of: marker), range.lowerBound > candidate.startIndex else { continue }
                    let before = candidate[candidate.index(before: range.lowerBound)]
                    if before.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }), !"見寝出居着".contains(before) {
                        return true
                    }
                }
                return false
            }
            candidates = candidates.filter { !isNounPpanashi($0) } + candidates.filter(isNounPpanashi)
        }
        // 日付の和語の登録語(二日)は、X.14 の順でアラビア数字の形(2日)と並べる(3793)
        let candidatesBeforeDayNumerals = candidates
        candidates = Self.nativeWordDayNumeralStyleOrdered(
            reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates,
            style: withStateLock { numeralStylePreference },
            isRegistered: { [initial = store.initialAjoutVocabulary(), manual = store.ajoutVocabulary()] in
                (initial[$0]?.contains($1) ?? false) || (manual[$0]?.contains($1) ?? false)
            })
        // 抑制した 数+年 の表記(じゅうねん の 10年)は、読みの全体でも文の中(じゅうねんまえ)でも、上の並べ替えで作った分から外す(4250)
        if candidates != candidatesBeforeDayNumerals, reading.contains("ねん") {
            let characters = Array(KanaTextNormalizer.normalizedReading(reading))
            let suppressed = store.suppressedCandidatesByReading()
            var blocked = Set<String>()
            for end in characters.indices.dropFirst() where characters[end] == "ん" && characters[end - 1] == "ね" {
                for start in 0..<end { blocked.formUnion(suppressed[String(characters[start...end])] ?? []) }
            }
            if !blocked.isEmpty {
                candidates.removeAll { candidate in
                    !candidatesBeforeDayNumerals.contains(candidate) && blocked.contains(where: { candidate.contains($0) })
                }
            }
        }
        // かなで打った時刻(9時ぐらいに)に漢数字の形(九時ぐらいに)を並べる(4240)。直前が数字のとき(1+にじから)は掛けない
        if !(precedingCharacter.map(Self.isCounterBoostDigit) ?? false) {
            candidates = Self.kanaHourNumeralStyleOrdered(
                reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates,
                style: withStateLock { numeralStylePreference })
        }
        // 数字(未確定の頭か、確定済みの直前)の後ろの 単位+助数詞(1+まんぼん→万本)。単文節と表示の段には前からあるが(3492)、
        // 連文節は 万ボン/マンボン だけで、列の先頭に出なかった(4221、ユーザ報告)
        if !candidates.isEmpty,
            [precedingCharacter, reading.first].contains(where: { $0.map(Self.isCounterBoostDigit) ?? false }) {
            let normalized = KanaTextNormalizer.normalizedReading(reading)
            let suppressed = store.suppressedCandidatesByReading()[normalized] ?? []
            let units = (Self.numeralUnitCompositions(for: normalized) ?? []).filter { !suppressed.contains($0) }
            if !units.isEmpty {
                candidates = units + candidates.filter { !units.contains($0) }
            }
        }
        // 月と日の表記は揃える(五月2日 は出さず、5月2日 か 五月二日。3804、ユーザ指定)
        candidates = Self.monthDayNumeralStyleUnified(candidates, style: withStateLock { numeralStylePreference })
        // 読みの全体が数詞+助数詞(じゅうねん/ひゃくえん/いちまい)なら、格子が返した 十年 も X.14 の順と有無に揃える(単文節と同じ関数)。
        // 文の中の数詞(じゅうねんまえに…)には広げない(一本気/三人称 を崩さない)。前の文字が数字のとき(2+ひゃくえん)は、
        // アラビア数字の形を足すと 2100円 になるので掛けない
        if !candidates.isEmpty, !(precedingCharacter.map(Self.isCounterBoostDigit) ?? false) {
            let normalized = KanaTextNormalizer.normalizedReading(reading)
            let pairs = numeralStylePairs(forWholeReading: normalized, systemCandidateMode: systemCandidateMode)
            if !pairs.isEmpty {
                let suppressed = store.suppressedCandidatesByReading()[normalized] ?? []
                candidates = Self.numeralStyleOrdered(
                    candidates,
                    pairs: pairs.filter { !suppressed.contains($0.arabic) && !suppressed.contains($0.kanji) },
                    style: withStateLock { numeralStylePreference },
                    learned: Set(store.learnedDictionary()[normalized] ?? [])
                )
            }
        }
        // 数+単位(3年生のとき/3日ぶり/3か月前/1年め)を X.14・X.13 の順に(4251。KanaKanjiConverter+CountedUnitNumerals.swift)
        if !reading.contains(where: { $0.isASCII && $0.isNumber }) {
            candidates = countedUnitNumeralOrdered(
                reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates, precedingCharacter: precedingCharacter
            )
        }
        candidates = familyHouseSecondOrdered(reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates)
        // 名詞以外の熟字訓やそれに類するもの(X.7)の、効いている語の漢字を かな に置き換える(4073。KanaKanjiConverter+CompoundReading.swift)
        if !candidates.isEmpty {
            candidates = compoundReadingSuppressedSentenceCandidates(
                candidates, reading: KanaTextNormalizer.normalizedReading(reading)
            )
        }
        // ナカグロでつなぐカタカナ言葉(X.15。単文節の側と揃える。4229)
        if !candidates.isEmpty {
            candidates = katakanaMiddleDotOrdered(
                reading: KanaTextNormalizer.normalizedReading(reading), candidates: candidates
            )
        }
        // X.10 の組(臆測/憶測)はその設定で(3570)
        let (preference, lateStandardized) = withStateLock { (kanjiRewritePreference, lateStandardizedRewritePreference) }
        guard preference != nil || lateStandardized != nil, !candidates.isEmpty else {
            return candidates
        }
        return Self.applyKanjiRewrite(
            preference,
            lateStandardized: lateStandardized,
            toMultiClauseCandidates: candidates,
            everydayException: withStateLock { kanjiRewriteEverydayException },
            reading: KanaTextNormalizer.normalizedReading(reading)
        )
    }

    // 学習した句(かみをきる→紙を切る)で始まる読み(かみをきるのは)は、その句で始まる候補(紙を切るのは)を先頭に上げる。
    // 句は格子の節点にしない(isLearnedClausePhrase のコメント参照)ので、学習の効き目はこの並べ替えで出す。格子の自然な候補に
    // 無い形(皿に置く+れた)は作らないので、さらにおくれた は さらに遅れた のまま。読み全体の学習は手前の段が先頭にする。
    // 長い句を先に見る(4241)
    func learnedClausePhraseLead(reading: String, candidates: [String]) -> [String] {
        guard candidates.count >= 2 else {
            return candidates
        }
        let normalized = KanaTextNormalizer.normalizedReading(reading)
        let learnedDictionary = store.learnedDictionary()
        guard !learnedDictionary.isEmpty, learnedDictionary[normalized] == nil else {
            return candidates
        }
        let chars = Array(normalized)
        guard chars.count > Self.learnedClausePhraseMinReadingCount else {
            return candidates
        }
        for length in stride(from: chars.count - 1, through: Self.learnedClausePhraseMinReadingCount, by: -1) {
            let prefix = String(chars[0..<length])
            guard let surfaces = learnedDictionary[prefix] else {
                continue
            }
            for surface in surfaces.reversed() where isLearnedClausePhrase(reading: prefix, surface: surface) {
                if candidates[0].hasPrefix(surface) {
                    return candidates
                }
                if let index = candidates.firstIndex(where: { $0.hasPrefix(surface) }) {
                    var reordered = candidates
                    reordered.insert(reordered.remove(at: index), at: 0)
                    return reordered
                }
            }
        }
        return candidates
    }

    private func multiClauseCandidatesBeforeKanjiRewrite(
        for reading: String,
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        minReadingCountOverride: Int?,
        precedingCharacter: Character?,
        contextWord: String? = nil,
        literalKatakanaRuns: [Range<Int>] = [],
        composingText: String? = nil
    ) -> [String] {
        let digitPrefixed = precedingCharacter.map(Self.isCounterBoostDigit) ?? false
        guard store.hasWordLMMetadata else {
            return []
        }
        #if DEBUG
        let wineTermPrioritySurfaces: [String: [String]]? = withStateLock({ wineTermPriorityEnabled }) ? WineTermPriority.inSentenceSurfacesByReading : nil
        #endif
        let normalized = KanaTextNormalizer.normalizedReading(reading)
        let chars = Array(normalized)
        let n = chars.count
        // 長さの判定は O(n²) の前処理より先に(長いかなを未変換のまま打ち続けると、打鍵ごとに
        // 捨てる文字列を数十万本作っていた。セキュリティー検査 2026-10-25)
        // 直前に LM のラテン文字の語があるときは、短い読み(ばんと=3 かな)でも連文節でその語との bigram を効かせる
        // (iPad 確定→ばんと が iPadバント だった。4049、ユーザ報告)。ほかの場面の長さの下限は変えない
        let contextWordKnown = contextWord.map { store.wordLMUnigramCosts(for: [$0])[$0] != nil } ?? false
        // の で始まる 3 かなの断片(のくに=の国、のまえ=の前、のなか=の中)も連文節に通す(4269、ユーザ報告)。単文節に候補がある読みは
        // 候補ゼロの救済(2642)が働かず、のくに は 退くに、のまえ は 野前 だけだった(のひと/のほん は単文節が空なので の人/の本 が出ていた)
        // は で始まる断片は、は で始まる語が多いので、表に挙げた読みだけ(はだめ=はダメ。定数コメント参照。4270)
        let listedParticleLedFragment = n == 3 && Self.multiClauseListedParticleLedFragmentReadings.contains(normalized)
        let particleLedFragment = (n == 3 && chars.first == "の") || listedParticleLedFragment
        let particleLedFragmentLeadID: Int32 = chars.first == "は" ? SID.は : SID.の
        let minReadingCount = minReadingCountOverride
            ?? (contextWordKnown || !literalKatakanaRuns.isEmpty || particleLedFragment
                ? Self.multiClauseMinReadingCountAfterLatinContextWord : Self.multiClauseMinReadingCount)
        // カタカナの区間の表記(打ったとおり)。区間の始まりの位置 → (終わり, 表記)
        let literalKatakanaSurfaceByStart: [Int: (end: Int, surface: String)] = {
            guard let composingText, !literalKatakanaRuns.isEmpty else { return [:] }
            let source = Array(composingText)
            var result: [Int: (end: Int, surface: String)] = [:]
            for run in literalKatakanaRuns where run.upperBound <= source.count {
                result[run.lowerBound] = (run.upperBound, String(source[run]))
            }
            return result
        }()
        // 位置 i がカタカナの区間の中にあれば、その区間
        let literalKatakanaRunAt: [Range<Int>?] = {
            var at = [Range<Int>?](repeating: nil, count: n + 1)
            for run in literalKatakanaRuns where run.upperBound <= n {
                for i in run { at[i] = run }
            }
            return at
        }()
        var literalKatakanaNodeKeys = Set<String>()
        guard n >= minReadingCount,
            n <= Self.multiClauseMaxReadingCount else {
            return []
        }
        // 文頭からの読み(chars[0..<k])は遷移ごとに String(chars[0..<start]) で作られていた(打鍵あたり約 400 回。3096)。
        // 一度だけ n+1 本作って使い回す
        let prefixReadingByStart: [String] = (0...n).map { Self.spanString(chars, 0..<$0) }
        // 区間キー "start-end" も一度だけ(ノード生成と集合の鍵で打鍵あたり数百回補間していた。3096)
        let spanKeyByStart: [[String]] = (0...n).map { start in (0...n).map { end in "\(start)-\(end)" } }
        // 読み全体に seed(人手宣言の完全な並び)があれば連文節は単文節に委ねる(2657)。
        // かくした は 隠し+た(名詞+た の免除で正当)の2ノード経路が最良になり、その変種
        // (かな識別 等)が単文節の seed 順(格下/隠した)の前に割り込んでいた。単文節で
        // 「seed ありは最終」なのと同じく、読み全体の seed はその読みの最終回答とする
        if KanaKanjiSeedDictionary.seed[normalized] != nil {
            return []
        }

        let suppressedByReading = store.suppressedCandidatesByReading()
        // 補助語彙(ryukyu/vin/it 等の手選別リスト=SecondVocab)。LM未収録カタカナへの
        // 「何でもカタカナ化抑止」ペナルティから免除するために引く(ジャングリア 対策)。
        let supplementalSystemDictionary = store.loadSupplementalSystemDictionary()
        // 追加語彙(sacoche/misc.plist 等の手動キュレーション)と学習語彙。どちらもユーザ意図なので優遇する。
        let initialAjoutVocabulary = store.initialAjoutVocabulary()
        let learnedDictionary = store.learnedDictionary()
        let hasLearnedKaiNiHomophone = learnedDictionary["かいに"]?.contains(where: { $0 != "買いに" && $0 != "かいに" }) ?? false
        let manualAjoutVocabulary = store.ajoutVocabulary()
        // 数詞の表記(X.14)。curated の 二つ/2つ の順に使う(3708)
        let numeralStyleForLattice = withStateLock { numeralStylePreference }
        // 1 区間の上限(12 字)を超える追加語彙の読みの長さ(3505。定義コメント参照)
        let curatedLongReadingLengths = n > Self.multiClauseMaxSegmentReadingCount ? store.curatedLongReadingLengths() : []

        // --- 1. ラティスのノード列挙 ---
        let scratch = takeMultiClauseScratch()
        var nodes: [MultiClauseNode] = scratch.nodes
        scratch.nodes = []
        nodes.removeAll(keepingCapacity: true)
        defer {
            scratch.nodes = nodes
            returnMultiClauseScratch(scratch)
        }
        // b2 活用供給の各スパン先頭(orderedDerivationBaseCandidates=seed/辞書順で最優先)の
        // 活用形ノードのキー("start-end-surface")。連文節でも seed の並び意図を効かせるため、
        // DP でこのノードに軽いボーナスを与える(単文節の seed leading boost の連文節版)。
        // 同音の活用(使えた/仕えた/支えた)が僅差 LM で沈むのを、人手の並びで是正する。
        var preferredInflectedNodeKeys = Set<String>()
        // 名詞 seed 順 opt-in の読み別ボーナス(multiClauseSeedOrderNounBonusesByReading)
        var seedOrderNounNodeBonuses: [String: Int] = [:]
        // 文の中の候補の順を表で決める読みの加点(3787)。別候補の点数でも上限なしで効かせるので別に持つ
        var sentenceOrderNodeBonuses: [String: Int] = [:]
        // 先頭の語+格助詞1字のとき、先頭文節の単文節先頭候補に与えるボーナス(定数コメント参照。2720)
        var singleTopLeadNodeBonuses: [String: Int] = [:]
        // (b5) 連用形+に(目的)ノードのキー。直後の移動動詞(来る/行く)を優先するのに使う。
        var continuativeNiNodeKeys = Set<String>()
        // (b5b) 連用形+副助詞(呼びさえ/読みすら)ノードのキー。直後の する系で加点、それ以外で減点(定数コメント参照。2894)
        var continuativeFocusNodeKeys = Set<String>()
        // スパン別の活用派生表層(キー "start-end")。かな て の連用形接続判定に使う。
        var inflectedSurfacesBySpan: [String: Set<String>] = [:]
        // 短い追加語彙断片(ろー→ロー/raw 等)のうち、同じ開始位置により長い辞書語(ろーぬ→ローヌ)が
        // 実在するものは「長語を分断する断片」とみなし、conn/床(1500)を与えないノードのキー。
        var shortCuratedFragmentNodeKeys = Set<String>()
        // ワイン用語優先の値段の上限を掛けないノード(長い辞書語の頭に当たる位置。3871)。遷移の計算は語だけで上限を決めて
        // 覚えるので、位置で外すぶんは「いま計算しているノードが対象か」を呼び出し側が立ててから呼ぶ
        var wineCapExemptNodeKeys = Set<String>()
        var wineCapExemptForCurrentNode = false
        // 漢字 1 字+助詞で始まる句の登録語(気になる/気がある)のうち、手前の常用語(病気/元気/勇気)を跨ぐものの
        // キー → 跨ぐ常用語の開始位置。3765 の床外し(上限 5000)に漏れた常用語(病気 5456/勇気 6037)向けに、直前のノードが
        // その常用語と同じ位置から始まる(秒+気になる の 病気、言う+気がある の 勇気)ときだけ床を外す(定数コメント参照。3634-3635)
        var phraseCrossedCommonWordStartsByNodeKey: [String: Set<Int>] = [:]
        // 連語文脈でかなを優先するノードのキー(ひび+入る=ひびが入る 等)。日々 でなく ひび を勝たせる。
        var collocationPreferredKanaNodeKeys = Set<String>()
        var collocationPreferredVerbNodeKeys = Set<String>()
        // 国旗(drapeaux)の表層が立つ区間=国名(スペイン/フランス)。国名+さん は 産(スペイン産)が主(3537)
        var countryNameSpanKeys = Set<String>()
        var countryNameSpanEnds = Set<Int>()   // 国名の区間の終わり(国名+の+ジン。3723)
        var collocationDemotedNodeKeys = Set<String>()
        // 連体詞(こういう 等)+準体助詞 の の直後(=活用派生が述語として自然な位置)。
        var prenominalNoInflectionStarts = Set<Int>()
        // 連語の動詞側表層選好(虫がないてる→鳴いてる 等)。連語検出時に動詞区間の開始位置と
        // 優先表層プレフィクスを記録し、その位置から始まる合致表層に連語クランプを与える。
        var collocationPreferredVerbSurfacePrefixesByStart = [Int: [String]]()
        // 目的語+助詞+同音動詞の表(3774)で記録した動詞位置。ここでは頭の後ろがかなだけの表層に限る(切った 対 切田)
        var objectVerbCollocationVerbStarts = Set<Int>()
        var objectVerbCollocationRivalNodeKeys = Set<String>()
        var objectVerbCollocationRivalMaxEndByStart = [Int: Int]()
        // 表(3774)で当たった読みの頭(かかる/かかりま)。辞書形に当たったのに、その先まで続く かな の素通り(かかるきせつ)を
        // 連語の動詞として安くしないために使う(4244)
        var objectVerbCollocationMatchedFormByStart = [Int: String]()
        // 目的語+助詞+動詞の連語表に当たった名詞の表記(鑿を砥ぐ の 鑿)。連語が単独の名詞として使われていることを示すので、
        // 1 字漢字の「単独名詞になれない字」の減点(2841)から外す(3744。のみをとぐ で 鑿 が 野見/飲み に負けて候補に無かった)
        var objectVerbCollocationNounSurfaces = Set<String>()
        func surfaceMatchesCollocationVerb(_ surface: String, start: Int, prefixes: [String]) -> Bool {
            guard let head = prefixes.first(where: { surface.hasPrefix($0) }) else {
                return false
            }
            guard objectVerbCollocationVerbStarts.contains(start) else {
                return true
            }
            // 表記の頭だけの 1 字語(登=のぼる)は動詞でないので外す(山に登 が先頭になった)
            let inflectionalKana = surface.dropFirst(head.count)
            return !inflectionalKana.isEmpty && inflectionalKana.allSatisfy { ("ぁ"..."ゖ").contains($0) }
        }
        // 連語の名詞スパン("start-end")。変種列挙で名詞表記の変種(めど/メド)の
        // delta 上限を緩和するのに使う(2559)
        var collocationNounSpans = Set<String>()
        // カタカナ強調/交ぜ書きの対象ノード(供給後の一括分類パスで印付け)。
        // suppressed=+100000(事実上不採用)、demoted=+6000(後方)。
        var scriptVariantSuppressedNodeKeys = Set<String>()
        var scriptVariantDemotedNodeKeys = Set<String>()
        // 後ろへ送った国名のカタカナ(チリ。国名を並べる形で減点を打ち消す。3762)
        let countryNameDemotedNodeKeys = Set<String>()   // 3776 から空(チリ は通常の語)。打ち消しの式は残してある
        // 丁寧接頭辞合成ノードの後置対象(同スパンに実辞書語があるもの。定数コメント参照)
        var politeSupplementDemotedNodeKeys = Set<String>()
        // 丁寧接頭辞の合成ノード(お送り)の語幹の区間キー(start+1-end-送り)。最良経路の お+送り を合成ノードに差し替える判定に使う(3632)
        var politePrefixSplitStemKeys = Set<String>()
        // 丁寧接頭辞の合成ノード(ご優先/お送り)のうち、同じ区間に同じ表層の辞書語が無いもののノードキー。
        // 漢字・カタカナの直後に助詞を挟まず立つときに減点する(定数コメント参照。4031、ユーザ報告)
        var politePrefixSynthesizedNodeKeys = Set<String>()
        // 補助語彙由来のカタカナ語ノード(ジャングリア 等)。手選別語なので
        // カタカナ化ペナルティ(multiClauseKatakanaNativeCost)を免除する
        var supplementalKatakanaExemptNodeKeys = Set<String>()
        var nodesEndingAt: [[Int]] = Array(repeating: [], count: n + 1)
        var nodesStartingAt: [[Int]] = Array(repeating: [], count: n)

        for start in 0..<n {
            // カタカナの区間は、打ったとおりの表記の 1 語だけを立てる(4056)
            if let literal = literalKatakanaSurfaceByStart[start] {
                let index = nodes.count
                nodes.append(MultiClauseNode(
                    start: start,
                    end: literal.end,
                    surface: literal.surface,
                    reading: Self.spanString(chars, start..<literal.end),
                    isDictWord: true,
                    isCurated: true,
                    isInflectionDerived: false,
                    wordCost: nil,
                    isDictionaryFormPredicate: false,
                    spanKey: spanKeyByStart[start][literal.end]
                ))
                nodesEndingAt[literal.end].append(index)
                nodesStartingAt[start].append(index)
                let key = spanKeyByStart[start][literal.end] + "-" + literal.surface
                literalKatakanaNodeKeys.insert(key)
                supplementalKatakanaExemptNodeKeys.insert(key)
            }
            let maxLen = min(Self.multiClauseMaxSegmentReadingCount, n - start)
            for len in 1...maxLen {
                let end = start + len
                // カタカナの区間の中や境目をまたぐ区間には何も立てない(カタカナとひらがなの切り替わりは語の切れ目)
                if !literalKatakanaRuns.isEmpty,
                    literalKatakanaRunAt[start] != nil || (start + 1..<end).contains(where: { literalKatakanaRunAt[$0] != nil }) {
                    continue
                }
                let segmentReading = Self.spanString(chars, start..<end)
                let suppressed = suppressedByReading[segmentReading]

                var surfaces: [(surface: String, isDictWord: Bool, isCurated: Bool, isInflectionDerived: Bool, wordCost: Int?, isDictionaryFormPredicate: Bool)] = []
                var seenSurfaces = Set<String>()
                // 手前から続く常用語(時期=じき)の途中で始まり、その語の終わりを跨ぐ登録語(気がある=きがある)には床を与えない
                // (学習語彙の 3723 と同じ。じきがあるとは が 時+気がある(床 1500)の 時気があるとは になっていた。3765、ユーザ報告)
                // 手前から跨がれる常用語の unigram の最小値(無ければ nil)。使う側で基準(学習語彙 6000/句の登録語 5000)と比べる
                func computeCrossedCommonWordMinUnigram() -> Int? {
                    guard start > 0 else {
                        return nil
                    }
                    let crossing = (max(0, start - Self.multiClauseMaxSegmentReadingCount)..<start).flatMap { nodesStartingAt[$0] }
                        .map { nodes[$0] }
                        .filter { $0.end > start && $0.end < end && $0.isDictWord && !$0.isCurated && !$0.isInflectionDerived && !$0.isKanaIdentity }
                        .map(\.surface)
                    guard !crossing.isEmpty else {
                        return nil
                    }
                    return store.wordLMUnigramCosts(for: crossing).values.min()
                }
                // 手前から跨がれる常用語のうち unigram が上限以下のものの開始位置(句の登録語の床外し。3635)
                func crossedCommonWordStartsFromLeft(maxUnigram: Int) -> Set<Int> {
                    guard start > 0 else {
                        return []
                    }
                    let crossing = (max(0, start - Self.multiClauseMaxSegmentReadingCount)..<start).flatMap { nodesStartingAt[$0] }
                        .map { nodes[$0] }
                        .filter { $0.end > start && $0.end < end && $0.isDictWord && !$0.isCurated && !$0.isInflectionDerived && !$0.isKanaIdentity }
                    guard !crossing.isEmpty else {
                        return []
                    }
                    let unigrams = store.wordLMUnigramCosts(for: crossing.map(\.surface))
                    return Set(crossing.filter { (unigrams[$0.surface] ?? Int.max) <= maxUnigram }.map(\.start))
                }
                // 手前に 2 字以上・この区間の中に 2 字以上かかる常用語(計画=けい|かく)が跨いでいるか(活用形の登録語の床外し。4009)
                var derivedCrossingPenalizedSurfaces = Set<String>()
                var releaseVerbAfterNiPenalizedSurfaces = Set<String>()
                var kotokakuWithoutNiPenalizedSurfaces = Set<String>()
                var crossesByTwoOrMoreCache: Bool?
                func crossesCommonWordFromLeftByTwoOrMore(maxUnigram: Int) -> Bool {
                    if let cached = crossesByTwoOrMoreCache {
                        return cached
                    }
                    let result = computeCrossesCommonWordFromLeftByTwoOrMore(maxUnigram: maxUnigram)
                    crossesByTwoOrMoreCache = result
                    return result
                }
                func computeCrossesCommonWordFromLeftByTwoOrMore(maxUnigram: Int) -> Bool {
                    guard start >= 2 else {
                        return false
                    }
                    let crossing = (max(0, start - Self.multiClauseMaxSegmentReadingCount)...(start - 2)).flatMap { nodesStartingAt[$0] }
                        .map { nodes[$0] }
                        .filter { $0.end >= start + 2 && $0.end < end && $0.isDictWord && !$0.isCurated && !$0.isInflectionDerived && !$0.isKanaIdentity }
                        .map(\.surface)
                    guard !crossing.isEmpty else {
                        return false
                    }
                    return (store.wordLMUnigramCosts(for: crossing).values.min() ?? Int.max) <= maxUnigram
                }
                // 句の助詞の直前で終わる長い語(読み 4 字以上、句の 2 字以上手前から始まる)が跨いでいるか(定数コメント参照。4235)
                func crossesLongWordEndingBeforePhraseParticle(_ particle: Character) -> Bool {
                    guard start >= 2 else {
                        return false
                    }
                    let crossing = (max(0, start - Self.multiClauseMaxSegmentReadingCount)...(start - 2)).flatMap { nodesStartingAt[$0] }
                        .map { nodes[$0] }
                        .filter {
                            $0.end > start && $0.end < end && chars[$0.end] == particle
                                && $0.end - $0.start >= Self.multiClausePhraseCrossedLongWordMinReadingCount
                                && $0.isDictWord && !$0.isInflectionDerived && !$0.isKanaIdentity
                        }
                    guard !crossing.isEmpty else {
                        return false
                    }
                    // 〜機/〜器 は LM に無い語(粉砕機)と登録語(制御器。せいぎょきをつける が 制御+気をつける だった)も数える
                    if crossing.contains(where: { $0.surface.endsWithLiteral("機") || $0.surface.endsWithLiteral("器") }) {
                        return true
                    }
                    let known = crossing.filter { !$0.isCurated }.map(\.surface)
                    return !known.isEmpty && !store.wordLMUnigramCosts(for: known).isEmpty
                }
                var crossedCommonWordMinUnigramCache: Int??
                func crossesCommonWordFromLeft(maxUnigram: Int = Self.multiClauseLearnedCrossedCommonWordMaxUnigram) -> Bool {
                    if crossedCommonWordMinUnigramCache == nil {
                        crossedCommonWordMinUnigramCache = .some(computeCrossedCommonWordMinUnigram())
                    }
                    guard let minUnigram = crossedCommonWordMinUnigramCache ?? nil else {
                        return false
                    }
                    return minUnigram <= maxUnigram
                }
                func add(
                    _ surface: String,
                    isDictWord: Bool,
                    isCurated: Bool,
                    exemptDecorative: Bool = false,
                    isInflectionDerived: Bool = false,
                    wordCost: Int? = nil,
                    isDictionaryFormPredicate: Bool = false
                ) {
                    if let suppressed, suppressed.contains(surface) {
                        return
                    }
                    // 抑制した語(恋われる)の活用の形(恋われて/恋われている)を、活用派生のノードにも立てない(単文節の候補と同じ規則)。
                    // こわれている の 3 番めに 恋われている が出ていた(単文節の こわれて には出ない。4248、ユーザ指定)
                    if isInflectionDerived, !suppressedByReading.isEmpty,
                        isDeinflectedSuppressed(candidate: surface, probes: cachedDeinflectionSuppressionProbes(for: segmentReading)) {
                        return
                    }
                    // 抑制の同一かな末尾合成(まったく→全く なら 全くありません も)を
                    // ラティスにも載せない(単文節ステージ4と同じ規則)。
                    if isComposedSuppressed(
                        candidate: surface,
                        reading: segmentReading,
                        suppressedByReading: suppressedByReading
                    ) {
                        return
                    }
                    // 補助語彙(手選別)の装飾表記(あ〜ちゃん)は免除(3217。単文節の最終段と同じ)
                    if !exemptDecorative, Self.isDecorativeVariantSurface(surface, reading: segmentReading),
                        !supplementalSystemDictionary.contains(reading: segmentReading, surface: surface) {
                        return
                    }
                    // 連濁収穫(墓(ばか)等)もラティスに載せない(ばかすぎる→墓すぎる 対策)
                    if !exemptDecorative, isSequentialVoicingHarvestSurface(surface, reading: segmentReading) {
                        return
                    }
                    // かな正書の述語(ある 等)はどの供給経路(curated/seed/word_costs)でも
                    // 辞書形述語として扱う。curated(追加語彙 ある→ある)が先着すると dfp=false で
                    // 入り、後続 a2 seed の dfp=true が dedup で失われ、のね/のよ クランプが
                    // 効かず 有るのね に負ける(あるのね 事件)。供給元に依らず確定させる。
                    var resolvedDFP = isDictionaryFormPredicate
                    if surface == segmentReading,
                        Self.multiClauseKanaPredicateIdentities.contains(segmentReading)
                            || (start == 0 && Self.multiClauseSentenceInitialKanaPredicateIdentities.contains(segmentReading)) {
                        resolvedDFP = true
                    }
                    // 漢字 1 字+助詞で始まる句の登録語(気がある/気を配る)は、手前の常用語を跨ぐなら床を与えない(定義コメント参照。3765)。
                    // 登録語全体に掛けると 来た/ほうが/断線 のように床で守っている語まで崩れた(全網 15 件)
                    // 〜機/〜器 の登録語(翻訳機/学習器/分析器)は、最後の き からよく使う語(機能/期間/基準/機器/記録)が始まる所では
                    // 床を与えない(定数コメント参照。4235)。〜船 の登録語(海警船)も、最後の せん から始まる語(専門/センター/先生)の所で
                    // 同じにする(かいけいせんもん が 海警船+門、かいけいせんたー が 海警船+たー になった。跨ぐ語は読み 4 字以上。4236)
                    let machineSuffixCrossedByCommonWord: Bool = {
                        guard isCurated, end < n, surface.count >= 3 else { return false }
                        let suffixReadingCount: Int
                        if segmentReading.last == "き", surface.endsWithLiteral("機") || surface.endsWithLiteral("器") {
                            suffixReadingCount = 1
                        } else if segmentReading.endsWithLiteral("せん"), surface.endsWithLiteral("船") {
                            suffixReadingCount = 2
                        } else {
                            return false
                        }
                        let crossStart = end - suffixReadingCount
                        for length in (suffixReadingCount + 1)...(suffixReadingCount + 3) where crossStart + length <= n {
                            let crossingReading = Self.spanString(chars, crossStart..<(crossStart + length))
                            guard length >= suffixReadingCount + 2 || crossingReading == "きき" else { continue }
                            let crossing = Array(store.wordCosts(for: crossingReading).keys)
                            guard !crossing.isEmpty else { continue }
                            if (store.wordLMUnigramCosts(for: crossing).values.min() ?? Int.max)
                                <= Self.multiClauseMachineSuffixCrossedCommonWordMaxUnigram {
                                return true
                            }
                        }
                        return false
                    }()
                    let isCurated = isCurated && !machineSuffixCrossedByCommonWord && !(Self.isKanjiHeadParticlePhrase(surface)
                        && (surface.dropFirst().first == "の"
                            // の で始まる句(巳の日)は基準を上げる代わりに、跨ぐ語の手前の部分が助詞のときは数えない
                            // (それは+気のせい の は|き を 破棄 が跨ぐ扱いになり、それは木のせいだ になった。定数コメント参照。4016)
                            ? crossedCommonWordStartsFromLeft(maxUnigram: Self.multiClauseNoPhraseCrossedCommonWordMaxUnigram).contains { crossStart in
                                let left = Self.spanString(chars, crossStart..<start)
                                return left != "の" && !Self.multiClauseCaseParticleSurfaces.contains(left)
                            }
                            : crossesCommonWordFromLeft(maxUnigram: Self.multiClausePhraseCrossedCommonWordMaxUnigram)
                                || crossesLongWordEndingBeforePhraseParticle(surface[surface.index(after: surface.startIndex)])))
                    if isCurated, Self.isKanjiHeadParticlePhrase(surface) {
                        let starts = crossedCommonWordStartsFromLeft(maxUnigram: Self.multiClausePhraseCrossedCommonWordFromPrevStartMaxUnigram)
                        if !starts.isEmpty {
                            phraseCrossedCommonWordStartsByNodeKey["\(start)-\(end)-\(surface)"] = starts
                        }
                    }
                    // 事欠く の活用形は 〜に事欠く の形で使う。に の直後と入力の頭以外では減点する(定数コメント参照。4218)
                    if isInflectionDerived, start >= 1, chars[start - 1] != "に",
                        !(start >= 2 && chars[start - 2] == "に" && (chars[start - 1] == "は" || chars[start - 1] == "も")),
                        surface.startsWithLiteral("事欠") || surface.startsWithLiteral("こと欠"), segmentReading.startsWithLiteral("ことか"),
                        kotokakuWithoutNiPenalizedSurfaces.insert(surface).inserted {
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                            -= Self.multiClauseKotokakuWithoutNiPenalty
                    }
                    // に の直後の 放っ…(はなって/はなった)は、には+なっ… の取り違えが普通(定数コメント参照。4011)
                    if isInflectionDerived, start >= 1, chars[start - 1] == "に",
                        surface.startsWithLiteral("放っ"), segmentReading.startsWithLiteral("はなっ"),
                        !releaseVerbAfterNiPenalizedSurfaces.contains(surface),
                        !Self.isReleaseVerbContext(beforeNi: Self.spanString(chars, 0..<(start - 1))) {
                        releaseVerbAfterNiPenalizedSurfaces.insert(surface)
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                            -= Self.multiClauseReleaseVerbAfterNiPenalty
                    }
                    // 形容詞の め の形(大きめ/細め)を、稀な読み・別表記の形容詞から作ったもの(巨きい→巨きめ、細い(こまい)→細め)は減点する
                    // (定数コメント参照。4022、ユーザ報告: おおきめな が 巨きめな、直す途中で こまめな が 細めな)
                    if isInflectionDerived, surface.count >= 2, surface.endsWithLiteral("め"), segmentReading.count >= 3, segmentReading.endsWithLiteral("め"),
                        !releaseVerbAfterNiPenalizedSurfaces.contains(surface),
                        // め を い に替えた読みが形容詞の読みであるときだけ(打ち始め=うちはじめ のような動詞の連用形は対象外)
                        case let adjectiveCosts = store.wordCosts(for: String(segmentReading.dropLast()) + "い"),
                        adjectiveCosts.keys.contains(where: { $0.endsWithLiteral("い") }),
                        (adjectiveCosts[String(surface.dropLast()) + "い"] ?? Int.max) > Self.multiClauseMeNounNaAdjectiveMaxWordCost {
                        releaseVerbAfterNiPenalizedSurfaces.insert(surface)
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                            -= Self.multiClauseRareAdjectiveMeFormPenalty
                    }
                    // 文頭の は+しない… で、は を飲み込む一字漢字の活用形(派しないで/破しません)を減点する(定数コメント参照。4011)。
                    // 名詞の直後の同じ形(テスト+派しなくて。3294)は transitionCost 側で減点済みで、文頭には掛かっていなかった
                    if isInflectionDerived, start == 0, n >= 4, chars[0] == "は", segmentReading.startsWithLiteral("はし"),
                        surface.count >= 2, let head = surface.first, containsKanji(String(head)), surface.dropFirst().first == "し",
                        !releaseVerbAfterNiPenalizedSurfaces.contains(surface),
                        Self.multiClauseBOSHaSuruNegationHeads.contains(where: { Self.spanString(chars, 1..<n).hasPrefix($0) }) {
                        releaseVerbAfterNiPenalizedSurfaces.insert(surface)
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                            -= Self.multiClauseParticleSwallowingKanjiVerbPenalty
                    }
                    // 活用形のノード(隠してく/隠していきたい)が、手前から続く常用語(計画)を 2 字以上ずつ跨ぐなら減点する(定数コメント参照。4010)
                    if isInflectionDerived, surface != segmentReading,
                        segmentReading.count >= Self.multiClauseInflectedCuratedCrossedCommonWordMinReadingCount,
                        containsKanji(surface),
                        !derivedCrossingPenalizedSurfaces.contains(surface),
                        crossesCommonWordFromLeftByTwoOrMore(maxUnigram: Self.multiClausePhraseCrossedCommonWordMaxUnigram) {
                        derivedCrossingPenalizedSurfaces.insert(surface)
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                            -= Self.multiClauseDerivedNodeCrossingCommonWordPenalty
                    }
                    if seenSurfaces.insert(surface).inserted {
                        surfaces.append((surface, isDictWord, isCurated, isInflectionDerived, wordCost, resolvedDFP))
                    } else if resolvedDFP,
                        let index = surfaces.firstIndex(where: { $0.surface == surface }),
                        !surfaces[index].isDictionaryFormPredicate {
                        // 既に dfp=false で入っている かな述語を後続供給で dfp=true に格上げ。
                        surfaces[index].isDictionaryFormPredicate = true
                    } else if isInflectionDerived,
                        surface == segmentReading,
                        let index = surfaces.firstIndex(where: { $0.surface == surface }),
                        !surfaces[index].isInflectionDerived,
                        let existingWordCost = surfaces[index].wordCost,
                        existingWordCost >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor
                            // あったら は別の語(可惜。wc 9682)としても辞書にあり、底値帯に届かず ある の活用のかなが消えていた。
                            // あった(派生 7200)と違い 何かあったら/問題があったら が 会ったら/合ったら になっていた(4102)
                            || Self.multiClauseExistentialAttaReadings.contains(segmentReading) {
                        // かな識別の活用形(います 等)は (b) word_costs の収穫底値
                        // (います wc13367→一律9500)が先着し、(b2) の安い活用派生コピー
                        // (7200)が dedupe で死ぬと、かな正書の活用形が漢字派生(居ます)に
                        // 系統的に負ける。派生フラグだけ合流させる(a2 seed の先着 dedupe
                        // 対策と同族)。unigram/wc が実勢の表層(たく 等)は正直な値付けを
                        // 尊重するため対象外(底値帯のみ)。漢字表層も対象外。
                        surfaces[index].isInflectionDerived = true
                    } else if isInflectionDerived,
                        let index = surfaces.firstIndex(where: { $0.surface == surface }),
                        surfaces[index].isCurated,
                        !surfaces[index].isInflectionDerived {
                        // curated(misc の きた→来た 等)が先着すると b2 活用コピーが dedupe で
                        // 死に、後続の述語直後ボーナス(準体助詞 ん 等)が効かない。実機だけ
                        // きたんだが→着たんだが になった真因(テストは misc を読まないため
                        // 再現しなかった)。派生フラグを合流させる(2514)
                        surfaces[index].isInflectionDerived = true
                        // 活用形そのものの登録語(隠して=かくして。うまくかくして のための登録)が、手前から続く常用語(計画 4068)を
                        // 跨ぐなら床を与えない(句の登録語の 3765 と同じ)。けいかくして が 系+隠して(床)の 系隠して になり、
                        // 計画して(派生 7200)を跨いでいた(4009、ユーザ報告)。床を外しても活用派生の定額は残る。
                        // 短い登録語(来た=きた)は床で守っている並びが多いので 4 字以上に限る。跨ぐ常用語は、手前に 2 字以上・
                        // この区間の中に 2 字以上かかるものだけ(けい|かく)。1 字ずつの重なり(は|な の 花 が なかった、な|つ の 夏 が
                        // 作り方 を跨ぐ扱いになり、ことは無かった/そんなつくり方 と崩れた。全網 2 件)は偶然なので数えない
                        if segmentReading.count >= Self.multiClauseInflectedCuratedCrossedCommonWordMinReadingCount,
                            crossesCommonWordFromLeftByTwoOrMore(maxUnigram: Self.multiClausePhraseCrossedCommonWordMaxUnigram) {
                            surfaces[index].isCurated = false
                        }
                    } else if isInflectionDerived,
                        let index = surfaces.firstIndex(where: { $0.surface == surface }),
                        !surfaces[index].isInflectionDerived,
                        surfaces[index].wordCost == nil,
                        containsKanji(surface),
                        Self.multiClauseSeed(segmentReading)?.first == surface {
                        // 活用形そのものの seed の先頭(つきました=着きました)が a2 で先着すると、b2 の活用派生コピーが
                        // dedupe で死に、助詞直後の派生割引(5000)を失って派生の兄弟(尽きました)に負ける。
                        // 2514 と同族: 派生フラグを合流させる(3252)。対象は seed 先頭・漢字・Sudachi に無い表層に限る
                        // (seed の 2 番目以降(かけて の 欠けて)や辞書語(取れ立て)まで派生扱いにすると、定額の派生コストで
                        // seed 先頭のかな(かけて/採れたて)を抜いてしまう)
                        surfaces[index].isInflectionDerived = true
                    } else if isInflectionDerived,
                        let index = surfaces.firstIndex(where: { $0.surface == surface }),
                        !surfaces[index].isInflectionDerived, !surfaces[index].isCurated,
                        surfaces[index].wordCost != nil,
                        segmentReading.count >= 3,
                        containsKanji(surface),
                        // た形・て形は対象外(出来た に合流させると できたてで が 出来た+手で になった。全テストで発覚)
                        let last = surface.last, !"ただてで".contains(last),
                        Self.multiClauseSeed(segmentReading) == nil,
                        store.wordLMUnigramCosts(for: [surface]).isEmpty {
                        // 連用形が名詞としても辞書にある述語(持たせ/呼ばれ)は辞書の行が先着し、活用派生のコピーが dedupe で死んで
                        // LM 未収録の辞書語(8700)になる。派生の兄弟(持せ=持す の命令形、喚ばれ)は定額(7200、助詞の後ろ 5000)なので
                        // あじにこくをもたせ→味に濃くを持せ、ともよばれ→とも喚ばれ になっていた(3800、一括検査 3767)。
                        // LM に無く seed も無い読みに限って派生フラグを合流させる(seed のある読みは上の 3252 の条件のまま)
                        surfaces[index].isInflectionDerived = true
                    }
                }

                // (a) 追加語彙/学習語彙(curated)を常に列挙する。分割・素通りに確実に勝たせるため。
                //     追加語彙はかな識別(ございます/だが 等、かなが正書の登録)も含めて列挙する
                //     — 手動キュレーションの単語であり、かな文丸ごとの学習汚染(ですね事件)とは
                //     異なる。学習語彙側のかな識別スキップは維持。
                //     追加語彙はユーザ明示登録なので装飾フィルタも免除(あ・うん 等の実在固有名)。
                // 語を補うためだけの登録(plist の supplyOnly。香信=こうしん)は床を与えず、辞書語として LM で競わせる。
                // 床があると 契約の更新 が 契約の香信 になっていた(ユーザ報告)
                // 追加語彙の読みが よく使う語+助詞 と同じ(いろは=色+は)で、読み全体でない区間では床を与えない(LM で競わせる)。
                // さらのいろは が 皿の五六八 で、色は が 店名(五六八)に食われていた(4120、ユーザ報告)。読み全体の いろは は今までどおり
                // 追加語彙が無い区間では辞書を引かない(4121 のレビュー)。助詞は は/が/を/も だけ(なかの/みなと/やまと のような名前を巻き込まない)
                let ajoutSwallowsParticle: Bool = {
                    guard segmentReading.count >= 3, start > 0 || end < n, let last = segmentReading.last,
                        Self.multiClauseAjoutSwallowedParticles.contains(last),
                        initialAjoutVocabulary[segmentReading] != nil || manualAjoutVocabulary[segmentReading] != nil else { return false }
                    let stemCosts = store.wordCosts(for: String(segmentReading.dropLast()))
                    return stemCosts.contains { containsKanji($0.key) && $0.value < Self.multiClauseAjoutSwallowedStemMaxWordCost }
                }()
                for surface in initialAjoutVocabulary[segmentReading] ?? [] {
                    // 表記も助詞で終わる登録(方が/誠に)は 語+助詞 の登録そのものなので対象外
                    let isSupplyOnly = SupplyOnlyVocabularyTable.contains(reading: segmentReading, surface: surface)
                        || (ajoutSwallowsParticle && surface.last != segmentReading.last)
                    add(surface, isDictWord: true, isCurated: !isSupplyOnly, exemptDecorative: true)
                }
                // 手動追加語彙(アプリの語彙管理から登録)も同格の curated として列挙する
                // (従来は連文節に載らない既存ギャップだった)。supplyOnly は語の性質なので、同じ語がこちらから入っても床を与えない
                // (回帰テストは同梱の語をこちらへ入れる)
                for surface in manualAjoutVocabulary[segmentReading] ?? [] {
                    // 表記も助詞で終わる登録(方が/誠に)は 語+助詞 の登録そのものなので対象外
                    let isSupplyOnly = SupplyOnlyVocabularyTable.contains(reading: segmentReading, surface: surface)
                        || (ajoutSwallowsParticle && surface.last != segmentReading.last)
                    add(surface, isDictWord: true, isCurated: !isSupplyOnly, exemptDecorative: true)
                }
                // 読み全体に一致する学習語彙は格子に載せない(3240)。載せると床 1500 の 1 ノードが最良になり、連文節は
                // 「単文節に任せる」で空を返す。学習語彙は単文節側が先頭に出すので、格子は別解(漢字変換/感じ変換)を
                // 担当する。カンジヘンカン を学習した途端 かんじへんかん が {カンジヘンカン, かんじへんかん} だけになっていた
                // (ユーザ報告)。部分一致(かんじへんかん+を 等)は従来どおり
                // 助詞と同じ読み(でも/から/かな 等)の学習語彙は、読みの一部では優遇しない。デモ を 1 度確定すると床 1500 で
                // 文中の助詞 でも を毎回押しのけ、お金払ってデモ/そういう意味デモ になっていた(3723)。文頭でも でもにほんも が デモ日本も(3733)。
                // 辞書語として LM で競わせる(反対デモ 等は bigram で立つ)
                let learnedIsParticleReading = Self.isParticleLikeReading(segmentReading)
                // 手前から続く常用語(沖縄=おきなわ)の途中で始まり、その語の終わりを跨ぐ学習語彙(和風=わふう)も床を与えない。
                // 和風 を 1 度確定すると おきなわふう が 翁+和風(床 1500)になり、沖縄風 が候補から消えていた(3723、ユーザ報告)。
                // 辞書語としては残し、LM で競わせる
                let learnedSurfaces = (learnedDictionary[segmentReading] ?? []).filter { $0 != segmentReading && len < n }
                let learnedCrossesCommonWord = !learnedSurfaces.isEmpty && !learnedIsParticleReading && crossesCommonWordFromLeft()
                // 同じ読みによく使う語(いか=以下)がある学習語彙も、読みの一部では床を与えない。いか→イカ を 1 度確定すると
                // いかのけんしょう が イカの検証 になっていた(ユーザ判定 3603)。学習語のほうが LM で安い(よく使う)ときは床を残す。
                // 読み全体の一致(単独の いか)は上の wholeLearned で従来どおり先頭
                var learnedLosingToCommonHomophone = Set<String>()
                if !learnedSurfaces.isEmpty, !learnedIsParticleReading, !learnedCrossesCommonWord {
                    let homophones = store.wordCosts(for: segmentReading).keys
                        .filter { !learnedSurfaces.contains($0) && $0 != segmentReading }
                    if !homophones.isEmpty {
                        let unigrams = store.wordLMUnigramCosts(for: Array(homophones) + learnedSurfaces)
                        if let common = homophones.compactMap({ unigrams[$0] }).min(),
                            common <= Self.multiClauseLearnedCrossedCommonWordMaxUnigram {
                            learnedLosingToCommonHomophone = Set(learnedSurfaces.filter { (unigrams[$0] ?? Int.max) > common })
                        }
                    }
                }
                // 同じ位置から始まるもっと長い辞書語(受講者=じゅこうしゃ)の頭に当たる学習語彙(樹高=じゅこう)も床を与えない。
                // 樹高 を 1 度確定すると じゅこうしゃもきっとまよわない が 樹高+軍鶏+きっと迷わない になっていた(3869、ユーザ報告)。
                // 長い語が続かない読み(じゅこうをはかる)では床を残す。長い語はレア人名の底値より安いものに限る
                // その語で始まる長い語(樹高計)は「割る」に数えない
                func splitsLongerCommonDictionaryWord(headSurfaces: [String]) -> Bool {
                    var probeLen = len + 1
                    while probeLen <= maxLen, start + probeLen <= n {
                        let longerCosts = store.wordCosts(for: Self.spanString(chars, start..<start + probeLen))
                        if longerCosts.contains(where: { entry in
                            entry.value < KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor && containsKanji(entry.key)
                                && !headSurfaces.contains(where: { entry.key.hasPrefix($0) })
                        }) {
                            return true
                        }
                        probeLen += 1
                    }
                    return false
                }
                let learnedSplitsLongerWord = !learnedSurfaces.isEmpty && !learnedIsParticleReading && !learnedCrossesCommonWord
                    && start + len < n && splitsLongerCommonDictionaryWord(headSurfaces: learnedSurfaces)
                for surface in learnedSurfaces {
                    if learnedIsParticleReading {
                        continue
                    }
                    // 学習した句(皿に置く)は、読みの一部では節点にしない(isLearnedClausePhrase のコメント参照。4241)
                    if isLearnedClausePhrase(reading: segmentReading, surface: surface) {
                        continue
                    }
                    if learnedCrossesCommonWord || learnedSplitsLongerWord || learnedLosingToCommonHomophone.contains(surface) {
                        add(surface, isDictWord: true, isCurated: false)
                        continue
                    }
                    add(surface, isDictWord: true, isCurated: true)
                }

                // 1 字の読みのカタカナ 1 字の登録語(い→イ。カタカナのチップのタップで登録されたもの)は、文の中では床を外す。
                // 床があると安い部品になり、おかしるい が お菓子+る+イ に割れていた(4141、ユーザ報告)。単独の い の候補には残る
                if segmentReading.count == 1 {
                    for entry in surfaces where entry.isCurated && entry.surface.count == 1
                        && entry.surface.unicodeScalars.allSatisfy({ (0x30A1...0x30FA).contains($0.value) }) {
                        shortCuratedFragmentNodeKeys.insert("\(start)-\(end)-\(entry.surface)")
                    }
                }

                // 短い追加語彙断片が同じ開始位置のより長い辞書語を分断するのを防ぐ。読み≤2モーラで
                // curated を含み、[start, start+longer] (longer>len) に辞書語が実在する時だけ、その
                // curated ノードを「断片」と印付けし、後段の transitionCost で床(1500)を外す。
                // ろー(ロー/raw)は ろーぬ→ローヌ が実在=断片印。やつ/気を は長い辞書語が無く床維持。
                if segmentReading.count <= 3,
                    surfaces.contains(where: { $0.isCurated && Self.isWordLikeSurface($0.surface) }) {
                    // 「より長い語」は常用語(word_cost が harvest 底値=レア人名 未満)に限る。
                    // ろーぬ→ローヌ(4577)は常用で断片印を付けるが、かおな→華音樹(10000=底値)の
                    // ようなレア人名では 顔(かお)を誤って断片扱いしない。
                    var hasLongerCommonWord = false
                    var probeLen = len + 1
                    while probeLen <= maxLen {
                        let longerReading = Self.spanString(chars, start..<start + probeLen)
                        let longerCosts = store.wordCosts(for: longerReading)
                        if longerCosts.values.contains(where: {
                            $0 < KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor
                        }) {
                            hasLongerCommonWord = true
                            break
                        }
                        probeLen += 1
                    }
                    // 跨ぎ常用語: 断片の接頭部が指示副詞(こう/そう/どう/ああ)か準体助詞の の で、
                    // その直後から断片の末尾を跨ぐ常用語がある(香茹(こうこ)の中の こう+こたえる、
                    // のか(curated)の中の の+かいじょう=会場 等)ときも分断とみなす。
                    // 接頭を限定するのは、してる(ルナ跨ぎ)/明日(あした)等の正当な curated
                    // かな識別・名詞を巻き込まないため。文末の のか(行くのか)は跨ぐ先が無く床維持。
                    if !hasLongerCommonWord, len >= 2 {
                        outer: for adverb in ["こう", "そう", "どう", "ああ", "の"] {
                            guard segmentReading.hasPrefix(adverb), adverb.count < len else { continue }
                            let crossStart = start + adverb.count
                            var crossLen = (end - crossStart) + 1
                            while crossStart + crossLen <= min(n, crossStart + 6) {
                                let crossReading = Self.spanString(chars, crossStart..<crossStart + crossLen)
                                let crossCosts = store.wordCosts(for: crossReading)
                                if crossCosts.values.contains(where: {
                                    $0 < KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor
                                }) {
                                    hasLongerCommonWord = true
                                    break outer
                                }
                                crossLen += 1
                            }
                        }
                    }
                    if hasLongerCommonWord {
                        for entry in surfaces where entry.isCurated && Self.isWordLikeSurface(entry.surface) {
                            shortCuratedFragmentNodeKeys.insert("\(start)-\(end)-\(entry.surface)")
                        }
                    }
                }

                // 連語で特定表層を優先(ひび+入る=ひびが入る、さいど+あげる=彩度上げる 等)。
                // 文脈限定=この区間の直後(助詞 は/が/を 任意)が指定動詞の活用のときだけ。
                // 日々を大切に/再度確認 等の非連語文脈は無影響。
                if let collocation = Self.multiClauseNounBeforeVerbCollocations[segmentReading] {
                    var afterIdx = end
                    // の も読み飛ばす(いかのさしみ→イカの刺身。後ろの語が名詞の組。ユーザ指定 4001)。
                    // 直後がそのまま指定の頭に合うとき(たくさん+のめる)は読み飛ばさない(読み飛ばすと たくさんのめると が崩れた)
                    let matchesWithoutSkip = afterIdx < n
                        && collocation.verbPrefixes.contains(where: { Self.spanString(chars, afterIdx..<n).hasPrefix($0) })
                    if afterIdx < n, !matchesWithoutSkip,
                        chars[afterIdx] == "は" || chars[afterIdx] == "が" || chars[afterIdx] == "を"
                        || chars[afterIdx] == "に" || chars[afterIdx] == "の" {
                        afterIdx += 1
                    }
                    if afterIdx < n {
                        var rest = Self.spanString(chars, afterIdx..<n)
                        // 助詞の後の様子の副詞 1 つは読み飛ばす(せきをすぐにたつ が 背気をすぐに立つ だった。3649)
                        if !collocation.verbPrefixes.contains(where: { rest.hasPrefix($0) }),
                            let adverb = Self.multiClauseObjectVerbSkippableAdverbs.first(where: { rest.count > $0.count && rest.hasPrefix($0) }) {
                            let skipped = String(rest.dropFirst(adverb.count))
                            if collocation.verbPrefixes.contains(where: { skipped.hasPrefix($0) }) {
                                afterIdx += adverb.count
                                rest = skipped
                            }
                        }
                        if collocation.verbPrefixes.contains(where: { rest.hasPrefix($0) }) {
                            collocationPreferredKanaNodeKeys.insert("\(start)-\(end)-\(collocation.surface)")
                            collocationNounSpans.insert(spanKeyByStart[start][end])
                            for demoted in collocation.demotedSurfaces {
                                collocationDemotedNodeKeys.insert("\(start)-\(end)-\(demoted)")
                            }
                            if !collocation.preferredVerbSurfacePrefixes.isEmpty {
                                collocationPreferredVerbSurfacePrefixesByStart[afterIdx] = collocation.preferredVerbSurfacePrefixes
                            }
                        }
                    }
                }

                // なか+が は 中、後ろが間柄の述語(いい/悪い/深まる)のときだけ 仲(定数コメント参照。3952)。
                // 文頭か の/は の直後の なか だけ(よなか/いなか/やまなか の中の なか に掛けると 夜中が怖い が 四中が怖い になった)。
                // は の直後(へやはなかがくらい)と、は/も/を が続く形(なかはくらい/なかをみる/ふたりのなかはいい)は 3953 で足した。
                // 場所・入れ物+の+なか は、後ろが いい/悪い でも 中(いえのなかがいい)
                if segmentReading.isLiteral("なか"), end < n, start == 0 || chars[start - 1] == "の" || chars[start - 1] == "は" {
                    let particle = chars[end]
                    if particle == "が" || particle == "は" || particle == "も" || particle == "を" {
                        let rest = Self.spanString(chars, (end + 1)..<n)
                        let predicatePrefixes = particle == "を"
                            ? Self.multiClauseNakaRelationshipObjectVerbPrefixes
                            : Self.multiClauseNakaRelationshipPredicatePrefixes
                        var isRelationship = predicatePrefixes.contains(where: { rest.hasPrefix($0) })
                        if isRelationship, start >= 2, chars[start - 1] == "の" {
                            let before = Self.spanString(chars, 0..<(start - 1))
                            if Self.multiClauseNakaContainerReadingSuffixes.contains(where: { before.hasSuffix($0) }) {
                                isRelationship = false
                            }
                        }
                        let bonus = isRelationship || particle == "が"
                            ? Self.multiClauseNakaBeforeGaBonus
                            : Self.multiClauseNakaBeforeOtherParticleBonus
                        // も は 仲 の向きだけ(中 に足すと なかもみたい が 中+揉みたい になった)
                        if isRelationship || particle != "も" {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + (isRelationship ? "-仲" : "-中"), default: 0] += bonus
                        }
                    }
                }

                // か が前に無い 否(いな)+か は減点する(定数コメント参照。3953)
                if segmentReading.isLiteral("いな"), end < n, chars[end] == "か", start == 0 || chars[start - 1] != "か" {
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-否", default: 0]
                        -= Self.multiClauseInaWithoutPrecedingKaPenalty
                }

                // したく の直後が する+たい に決まる形(ない/なる/て)のとき、支度 のノードを減点する(定数コメント参照。3953)
                if segmentReading.isLiteral("したく"), end < n {
                    let rest = Self.spanString(chars, end..<n)
                    if rest == "て" || Self.multiClauseShitakuTaiTailPrefixes.contains(where: { rest.hasPrefix($0) }) {
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-支度", default: 0]
                            -= Self.multiClauseShitakuBeforeTaiTailPenalty
                    }
                    // したく+も+できる/整う は 支度(定数コメント参照。3954)
                    if start == 0 || chars[start - 1] == "の",
                        Self.multiClauseShitakuMoVerbPrefixes.contains(where: { rest.hasPrefix($0) }) {
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-支度", default: 0]
                            += Self.multiClauseShitakuBeforeMoVerbBonus
                    }
                }

                // 文頭の しないで+(終わり/ください/ね/ほしい/おく…)は する の否定(定数コメント参照。3958)。
                // しないで のかなのノードを上げ、同じ形のとき しない の区間の名詞(市内/竹刀)を下げる
                // (市+内+で の 2 語の経路が最良だったので、し の区間の 市 も下げる)
                if start == 0, segmentReading.isLiteral("しないで") || segmentReading.isLiteral("しない") || segmentReading.isLiteral("し"),
                    prefixReadingByStart[min(4, n)] == "しないで" {
                    let rest = Self.spanString(chars, 4..<n)
                    if rest.isEmpty || Self.multiClauseShinaideExactFollowers.contains(rest)
                        || Self.multiClauseShinaideFollowerPrefixes.contains(where: { rest.hasPrefix($0) }) {
                        if segmentReading.isLiteral("しないで") {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-しないで", default: 0]
                                += Self.multiClauseSentenceInitialShinaideBonus
                        } else {
                            let surfaces = segmentReading.isLiteral("し") ? Self.multiClauseShiNounSurfacesBeforeNai : Self.multiClauseShinaiNounSurfaces
                            for surface in surfaces {
                                seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                                    -= Self.multiClauseSentenceInitialShinaiNounPenalty
                            }
                        }
                    }
                }

                // 時・指示の語+の+けん は 件(さっきの件/この前の件/例の件。定数コメント参照。3961、3962)
                if segmentReading.isLiteral("けん"), start >= 2, chars[start - 1] == "の",
                    Self.multiClauseMatterKenPrecedingReadings.contains(where: { prefixReadingByStart[start - 1].hasSuffix($0) }) {
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-件", default: 0] += Self.multiClauseMatterKenAfterNoBonus
                }

                // 用言の直後で、後ろに助詞が続く かね は 金(払う金に/使った金を/働く金が)。はらうかねに が 払う+か+ね+に(かなの鎖)で
                // 払うかねに、はらうかねがない が 払うか祈がない だった(払う→金 は LM で高い)。文末の 〜かね(払うかね/そうですかね)は
                // 後ろに助詞が続かないので変わらない。手前の字が 動詞・形容詞の終わりの かな のときだけ(4246、ユーザ報告)
                // 余念 は 余念がない/余念なく の形でしか使わない。よねん を 4年 にも読むようにした(4249)ので、その形のときだけ
                // 余念 を上げ(しごとによねんがない が 仕事に4年がない になった)、ほかの続き方では 4年 に譲る
                // (よねんがたった が 余念が立った だった。余念→が の組が強い)。読みの全体が よねん のときは触らない
                if segmentReading.isLiteral("よねん"), end < n {
                    let rest = Self.spanString(chars, end..<min(n, end + 3))
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-余念", default: 0]
                        += Self.multiClauseYonenIdiomContinuations.contains(where: { rest.hasPrefix($0) })
                            ? Self.multiClauseYonenIdiomBonus : -Self.multiClauseYonenOutsideIdiomPenalty
                }
                for surface in Self.multiClauseYearHomophonePenalizedSurfaces[segmentReading] ?? [] {
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0] -= Self.multiClauseYearHomophonePenalty
                }
                if segmentReading.isLiteral("かね"), start >= 2, end < n, Self.multiClauseKaneNounFollowingParticles.contains(chars[end]),
                    Self.multiClauseKaneNounPrecedingKana.contains(chars[start - 1]) {
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-金", default: 0] += Self.multiClauseKaneNounAfterPredicateBonus
                }

                // 文頭の ご+はん の 語(定数コメント参照。3973)
                if start == 0, segmentReading.isLiteral("ご"), end + 1 < n, chars[end] == "は", chars[end + 1] == "ん" {
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-語", default: 0] -= Self.multiClauseSentenceInitialGoBeforeHanPenalty
                }

                // いちい+な は 一意な(1位な とは言わない)。seed 先頭の 1位 の加点(multiClauseSeedOrderNounBonusesByReading)を打ち消す(3983)
                if segmentReading.isLiteral("いちい"), end < n, chars[end] == "な" {
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-1位", default: 0] -= 4500
                }

                // 〜のせいか(定数コメント参照。3979)
                if segmentReading.isLiteral("せいか"), start > 0, chars[start - 1] == "の", end < n,
                    !Self.multiClauseSeikaNounFollowers.contains(chars[end]) {
                    for surface in Self.multiClauseSeikaNounSurfaces {
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0] -= Self.multiClauseReasonSeiKaPenalty
                    }
                }

                // きんきんに+(冷える・する・なる 以外)は 近々に(定義コメント参照。4010)
                if segmentReading.isLiteral("きんきん"), Self.isSoonKinkinContext(following: Self.spanString(chars, end..<n)) {
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-近々", default: 0] += Self.multiClauseSoonKinkinBonus
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-キンキン", default: 0] -= Self.multiClauseSoonKinkinKatakanaPenalty
                }

                // LM で薄い名詞(砂鉄。定数コメント参照。3968)
                if let thin = Self.multiClauseThinNounBonusesByReading[segmentReading] {
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + thin.surface, default: 0] += thin.bonus
                }

                // 文の中の学年(こうこうにねんせいのとき が 高校に粘性のとき だった。定数コメント参照。3967)
                if let gradeSurface = Self.multiClauseSchoolGradeSurfacesByReading[segmentReading] {
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + gradeSurface, default: 0] += Self.multiClauseSchoolGradeBonus
                }

                // むこう+場所の助詞 は 向こう(定数コメント参照。3964)
                if segmentReading.isLiteral("むこう"), end < n,
                    !Self.multiClauseInvalidatableSubjectReadings.contains(where: { subject in
                        ["は", "が", "も"].contains(where: { prefixReadingByStart[start].hasSuffix(subject + $0) })
                    }) {
                    let rest = String(chars[end...])
                    let isPlace: Bool
                    if rest.startsWithLiteral("で") {
                        let afterDe = rest.dropFirst()
                        isPlace = !afterDe.isEmpty && !Self.multiClauseInvalidCopulaContinuations.contains(where: { afterDe.hasPrefix($0) })
                    } else if rest.startsWithLiteral("に") {
                        let afterNi = rest.dropFirst()
                        isPlace = Self.multiClauseMotionVerbPrefixesAfterOverThere.contains(where: { afterNi.hasPrefix($0) })
                    } else {
                        isPlace = Self.multiClauseOverTherePlaceParticles.contains(where: { rest.hasPrefix($0) })
                    }
                    if isPlace {
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-向こう", default: 0] += Self.multiClauseOverThereBeforePlaceParticleBonus
                    }
                }

                // 文頭の いか+も は 以下(定数コメント参照。3954)
                if segmentReading.isLiteral("いか"), start == 0, end < n, chars[end] == "も" {
                    seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-以下", default: 0]
                        += Self.multiClauseSentenceInitialIkaBeforeMoBonus
                }

                // した の直後が形式名詞(したこと/したとき)のとき、下/舌 を減点する(定数コメント参照。3954)
                if segmentReading.isLiteral("した"), end < n {
                    let rest = Self.spanString(chars, end..<n)
                    if Self.multiClauseShitaFormalNounPrefixes.contains(where: { rest.hasPrefix($0) }) {
                        for surface in Self.multiClauseShitaNounSurfaces {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                                -= Self.multiClauseShitaBeforeFormalNounPenalty
                        }
                    }
                }

                // 目的語+助詞+同音動詞の連語(責任を取る/頭角を現す 等。表と方針は object_verb_collocations.tsv。3774)。
                // 名詞の表記は縛らず、動詞側の表記選好だけを記録する。同じ動詞位置に複数の名詞区間が掛かるときは
                // 先に処理される長い名詞(年間に 対 間に)と、上の個別指定の連語を優先する(既に記録があれば触らない)。
                // 名詞の読みが長い辞書語の末尾に埋まっているとき(げんさく の さく、もじ の じ)は発火しない
                // この区間が連語の名詞の位置のとき、表の名詞(下の辞書ノードの TopK から漏れても立てる。4101)
                var objectVerbCollocationNounsForSpan: [String] = []
                // ナカグロでつないだ登録語(ストップ・ランプ)は 1 ノードになって ランプ のつながりが効かないので、最後の言葉(らんぷ)で引く(4229)
                if end + 1 < n, let objectEntries = ConversionRuleTables.objectVerbCollocations.entries(nounReading: segmentReading, particle: chars[end])
                    ?? KatakanaMiddleDotOrdering.lastPartReadingByReading[segmentReading].flatMap({
                        ConversionRuleTables.objectVerbCollocations.entries(nounReading: $0, particle: chars[end])
                    }), !objectEntries.isEmpty {
                    let particle = chars[end]
                    // 助詞と動詞の間の様子の副詞 1 つは読み飛ばす(写真も きれいに 撮れて。定数コメント参照。3649)。
                    // 助詞の直後で連語が成り立つときは読み飛ばさない(すぐれる/もうける の頭を副詞と取り違えない)
                    let afterParticle = Self.spanString(chars, (end + 1)..<n)
                    let adjacentHit = objectEntries.contains(where: { entry in
                        entry.prefixes.contains(where: { afterParticle.hasPrefix($0) })
                    })
                    let skippedAdverb = adjacentHit ? nil : Self.multiClauseObjectVerbSkippableAdverbs.first(where: {
                        afterParticle.count > $0.count && afterParticle.hasPrefix($0)
                    })
                    // 助詞と動詞の間の 数+助数詞(牛を 二頭 飼う、本を 三冊 読む)も読み飛ばす(うしをにとうかう が 牛を二頭買う だった。4266)
                    var skippedCount = skippedAdverb?.count ?? 0
                    if !adjacentHit, skippedAdverb == nil {
                        for length in 2...6 where afterParticle.count > length {
                            let tail = afterParticle.dropFirst(length)
                            let numeralReading = String(afterParticle.prefix(length))
                            guard objectEntries.contains(where: { entry in entry.prefixes.contains(where: { tail.hasPrefix($0) }) }),
                                !numeralCompoundCandidatesForLattice(for: numeralReading).isEmpty
                                    || !numericCounterCompoundCandidates(
                                        for: numeralReading,
                                        ajoutVocabulary: manualAjoutVocabulary,
                                        initialAjoutVocabulary: initialAjoutVocabulary,
                                        systemCandidateMode: systemCandidateMode,
                                        limit: Self.multiClauseInflectionTopK
                                    ).isEmpty else { continue }
                            skippedCount = length
                            break
                        }
                    }
                    let verbStart = end + 1 + skippedCount
                    if collocationPreferredVerbSurfacePrefixesByStart[verbStart] == nil {
                        let rest = Self.spanString(chars, verbStart..<n)
                        var objectHit: (heads: [String], matchedPrefix: String, nouns: [String])?
                        for entry in objectEntries {
                            if let prefix = entry.prefixes.first(where: { rest.hasPrefix($0) }) {
                                objectHit = (entry.heads, prefix, entry.nouns)
                                break
                            }
                        }
                        // 入力が動詞の頭の途中で終わるとき(かぜがふき の ふき: 表の頭は ふきま/ふきた…の 3 字)は、残りが頭の
                        // 1 字手前まで一致すれば引く(風が付記 だった。小説の検査 4125)。1 字だけの残りは引かない
                        if objectHit == nil, rest.count >= 2 {
                            for entry in objectEntries {
                                if entry.prefixes.contains(where: { $0.count == rest.count + 1 && $0.hasPrefix(rest) }) {
                                    objectHit = (entry.heads, rest, entry.nouns)
                                    break
                                }
                            }
                        }
                        if let hit = objectHit {
                            let embeddedInLongerWord = (max(0, start - Self.multiClauseObjectVerbNounEmbedLookback)..<start)
                                .contains(where: { longerStart in
                                    !store.wordCosts(for: Self.spanString(chars, longerStart..<end)).isEmpty
                                })
                            // 時間/考え+が+あった…/あって… は存在の ある が主(2740 の指定)。合う の連語(3715)は
                            // あう/あわない/あえば の形にだけ掛ける(定数コメント参照。4102)
                            let existentialAttaWins = particle == "が" && hit.heads.contains("合")
                                && (rest.startsWithLiteral("あった") || rest.startsWithLiteral("あって"))
                                && hit.nouns.contains(where: { Self.multiClauseExistentialDominantNounsBeforeGaAtta.contains($0) })
                            if !embeddedInLongerWord, !existentialAttaWins {
                                collocationPreferredVerbSurfacePrefixesByStart[verbStart] = hit.heads
                                objectVerbCollocationNounSurfaces.formUnion(hit.nouns)
                                objectVerbCollocationVerbStarts.insert(verbStart)
                                objectVerbCollocationRivalMaxEndByStart[verbStart] = verbStart + hit.matchedPrefix.count
                                objectVerbCollocationMatchedFormByStart[verbStart] = hit.matchedPrefix
                                objectVerbCollocationNounsForSpan = hit.nouns
                            }
                        }
                    }
                }

                // 連体詞+の の直後を記録(こういうのみかけたら)。の のクランプだけでは、
                // 丸ごと活用(飲み掛けたら=のみかけたら)との OOV 同点で の のノード代分だけ
                // 構造的に負けるため、直後の活用派生も連語選好(prevひらがな限定クランプ)にする。
                if segmentReading.isLiteral("の"), start >= 4,
                    Self.multiClausePrenominalAdjectivalSurfaces.contains(Self.spanString(chars, (start - 4)..<start)) {
                    prenominalNoInflectionStarts.insert(end)
                }

                let segmentEndsWithGeminate = segmentReading.endsWithLiteral("っ")
                let costMap = store.wordCosts(for: segmentReading)

                // (b2) の供給ゲートと同条件。a2 の派生形判定でも使うため先に評価する。
                // 一段の連用形 opt-in(たべ/のせ/まぜ)は末尾かなが活用語尾でないので、読み全体+る で別途通す(まぜぐあい→混ぜ具合。2834)
                let inflectionSupplyGateSatisfied = len >= 2
                    && len <= Self.multiClauseInflectionMaxSegmentReadingCount
                    && (segmentReading.last.map { Self.inflectionRuleSuffixLastCharacters.contains($0) } == true
                        || Self.vowelStemContinuativeNounBaseReadings.contains(segmentReading + "る")
                        || Self.vowelStemContinuativeSuppliedForEmptyStem(segmentReading, wordCostsAreNegligible: { Self.wordCostsAreNegligible(costMap) }))
                // 活用派生の枠(定数コメント参照。3086)
                let inflectionTopK = Self.multiClauseInflectionWideSupplyReadingPrefixes.contains(where: { segmentReading.hasPrefix($0) })
                    ? Self.multiClauseInflectionTopKWide
                    : Self.multiClauseInflectionTopK
                // 活用エンジン供給の候補(b2 と a2 で共有。キャッシュは systemCandidateMode 込み)
                func cachedInflectedCandidates() -> [String] {
                    let inflectionCacheKey = systemCandidateMode.rawValue + "|" + segmentReading  // 列挙の補間は String(describing:) の反射を通る(3096)
                    if let cached = withStateLock({ multiClauseInflectionCache[inflectionCacheKey] }) {
                        return cached
                    }
                    // かな識別の除外(b2 の where 相当)後に topK 件を確保できるよう、
                    // 取得は topK の2倍にする(limit ちょうどだと かな が枠を潰し、
                    // かって の 勝って(4番目)が入れない)。
                    // 活用形そのものに seed(かけん=書けん/描けん/掛けん/欠けん 等)があるときは、
                    // 取得幅を広げてから単文節と同じ並びに矯正し、その上で topK を切る。辞書 rank 順
                    // (掛ける 2≪描ける 18)のままだと 描けん が取得 6 件にも入らず、a2 の seed 供給
                    // (派生扱いでないので +3700)だけになって まともに描けんのか が 掛けん/欠けん の
                    // 後ろに沈む(2799)。seed 持ちの読みは少数なので取得幅拡大のコストは限定的
                    let seedOrder = Self.multiClauseSeed(segmentReading)
                    var inflected = inflectionCandidates(
                        for: segmentReading,
                        ajoutVocabulary: manualAjoutVocabulary,
                        initialAjoutVocabulary: initialAjoutVocabulary,
                        systemCandidateMode: systemCandidateMode,
                        limit: seedOrder == nil
                            ? inflectionTopK * 2
                            : inflectionTopK * 2 + Self.multiClauseSeededInflectionExtraFetch,
                        excludingLearnedClausePhraseBases: true
                    )
                    // 関西の縮約形(書いとって/描いとって = 書いておって)で取得枠が埋まると、標準形(買い取って)が取得から漏れる。
                    // 縮約形でない形が topK に足りないときだけ広く取り直す(かいとってくれる が 書いとってくれる だった。4123、ユーザ報告)
                    if seedOrder == nil, inflected.count >= inflectionTopK * 2,
                        inflected.filter({ $0 != segmentReading && !Self.isKansaiTeOruContractionSurface($0) }).count < inflectionTopK {
                        inflected = inflectionCandidates(
                            for: segmentReading,
                            ajoutVocabulary: manualAjoutVocabulary,
                            initialAjoutVocabulary: initialAjoutVocabulary,
                            systemCandidateMode: systemCandidateMode,
                            limit: inflectionTopK * 2 + Self.multiClauseSeededInflectionExtraFetch,
                            excludingLearnedClausePhraseBases: true
                        )
                    }
                    // 形容詞+がる(寒がって/ありがたがって。許可リスト references/adjective_garu_allowlist.json の語)も
                    // 1 ノードで供給する。単文節だけが作っていて、連文節では ありが+違って/サム+勝手 に割れていた
                    // (3717、ユーザ報告)。許可リストの表記(ありがたい は かな)が正書なので先頭に置く(かな識別の供給条件)
                    if Self.adjectiveGaruInflectionForms.contains(where: { segmentReading.hasSuffix($0.readingSuffix) }) {
                        let garu = adjectiveGaruCandidates(
                            for: segmentReading,
                            ajoutVocabulary: manualAjoutVocabulary,
                            initialAjoutVocabulary: initialAjoutVocabulary,
                            systemCandidateMode: systemCandidateMode,
                            limit: inflectionTopK
                        )
                        inflected = garu + inflected.filter { !garu.contains($0) }
                    }
                    if let seedOrder {
                        let seedSet = Set(seedOrder)
                        let seeded = seedOrder.filter { inflected.contains($0) }
                        if !seeded.isEmpty {
                            inflected = seeded + inflected.filter { !seedSet.contains($0) }
                        }
                    } else if let (baseLength, baseSeed) = suruBaseSeed(of: segmentReading) {
                        // サ変名詞+する の活用形(ちょうこうできます/ちょうこうしていた)は、語幹の読みの seed の順で取る。辞書の順のままだと
                        // 調光(辞書の後ろ)の形が取得枠に入らず、こべつにちょうこうできます が 個別に聴講できます だった(4126、ユーザ報告)
                        let wide = inflectionCandidates(
                            for: segmentReading,
                            ajoutVocabulary: manualAjoutVocabulary,
                            initialAjoutVocabulary: initialAjoutVocabulary,
                            systemCandidateMode: systemCandidateMode,
                            limit: inflectionTopK * 2 + Self.multiClauseSeededInflectionExtraFetch,
                            excludingLearnedClausePhraseBases: true
                        )
                        func seedRank(_ surface: String) -> Int {
                            baseSeed.firstIndex(where: { stem in
                                surface.hasPrefix(stem) && surface.count - stem.count == segmentReading.count - baseLength
                            }) ?? Int.max
                        }
                        inflected = wide.enumerated().sorted { lhs, rhs in
                            let (lhsRank, rhsRank) = (seedRank(lhs.element), seedRank(rhs.element))
                            return lhsRank != rhsRank ? lhsRank < rhsRank : lhs.offset < rhs.offset
                        }.map(\.element)
                    }
                    withStateLock {
                        if multiClauseInflectionCache.count >= multiClauseInflectionCacheLimit {
                            multiClauseInflectionCache.removeAll(keepingCapacity: true)
                        }
                        multiClauseInflectionCache[inflectionCacheKey] = inflected
                    }
                    return inflected
                }

                // (a2) seed(人手の並び矯正/供給)もラティスに載せる。辞書に無い正書
                //      (中の/柚花 等)を連文節でも組めるようにし、コスト同値帯
                //      (名前群は一律 dictUnknown/wc10000 等)のタイブレークを seed 順で
                //      押さえる(ノード列挙順が同 delta 変種の表示順になるため)。
                for surface in Self.multiClauseSeed(segmentReading) ?? [] {
                    if segmentEndsWithGeminate, containsKanji(surface) {
                        continue
                    }
                    // (b) と同じ辞書形述語判定を付ける。無いと seed 掲載の動詞(書く 等)が
                    // 床免除を失って床上げされ、同読みの別動詞(描く)に逆転される。
                    var seedIsDictionaryFormPredicate = false
                    if let lastChar = surface.last,
                        Self.multiClauseDictionaryFormTailCharacters.contains(lastChar),
                        containsKanji(surface) {
                        seedIsDictionaryFormPredicate = store.isShortReadingDictionaryFormPredicate(
                            reading: segmentReading,
                            candidate: surface
                        )
                    }
                    // かな正書の述語(ある/いる 等、かな表記が主の動詞)は inflection_classes に
                    // (かな, かな)で登録が無く上の判定が false になるが、辞書形述語として扱う
                    // (のね/のよ クランプや床免除の対象=あるのね→有るのね 逆転の防止)。
                    if surface == segmentReading,
                        Self.multiClauseKanaPredicateIdentities.contains(segmentReading)
                            || (start == 0 && Self.multiClauseSentenceInitialKanaPredicateIdentities.contains(segmentReading)) {
                        seedIsDictionaryFormPredicate = true
                    }
                    // 辞書に無い活用派生形の seed(読んだ/呼んだ 等の並び矯正)は b2 と同じ
                    // 活用派生フラグを付ける。付けないと dictUnknown(8700)の seed ノードが
                    // 先着 dedupe で b2 の安い活用OOVコピーを潰し、seed 外の同活用
                    // (喚んだ)だけが安く残って逆転する(ほんをよんだ→本を喚んだ)。
                    // 収穫底値(wc>=10000)の表層も対象に含める — 鳴らせる は word_costs に
                    // 底値10302で実在するため costMap==nil 条件を外れ、素の辞書ノード(8700・
                    // 助詞後割引なし)になって 成らせる(活用OOV=助詞後5000)に負けていた(2519)
                    var seedIsInflectionDerived = false
                    if costMap[surface] == nil
                        || (costMap[surface] ?? 0) >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor,
                        inflectionSupplyGateSatisfied,
                        cachedInflectedCandidates().contains(surface)
                            // 活用エンジンが作れない活用形の seed(しすぎ 等。定数コメント参照。2823)
                            || Self.multiClauseSeedInflectionDerivedReadings.contains(segmentReading) {
                        seedIsInflectionDerived = true
                    }
                    add(
                        surface,
                        isDictWord: true,
                        isCurated: false,
                        isInflectionDerived: seedIsInflectionDerived,
                        wordCost: costMap[surface],
                        isDictionaryFormPredicate: seedIsDictionaryFormPredicate
                    )
                    // 補助語彙(vin 等)のカタカナ表層を seed で供給した場合も、(b) の辞書語と同じく「何でもカタカナ化抑止」から
                    // 免除する(がめい→ガメイ が 8700+1500 で変種の上限を超えて落ちていた。3693)
                    if Self.isKatakanaString(surface),
                        supplementalSystemDictionary.contains(reading: segmentReading, surface: surface) {
                        supplementalKatakanaExemptNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                    }
                    // 名詞 seed 順の opt-in(にほん→日本 等)は先頭候補ノードにボーナスを与え、
                    // 数量詞複合(2本/二本)や分割に連文節でも勝たせる(値は読み別)。
                    if let bonus = Self.multiClauseSeedOrderNounBonusesByReading[segmentReading],
                        surface == Self.multiClauseSeed(segmentReading)?.first,
                        // いち は数の 一 の文脈(一から/一足す一/一日一回)では 位置 に加点しない(定義コメント参照。4009)
                        !(segmentReading.isLiteral("いち") && Self.isNumeralIchiContext(
                            prefix: prefixReadingByStart[start], following: Self.spanString(chars, end..<n)
                        )),
                        // きんきんに+(冷える・する・なる 以外)は キンキン に加点しない(上で 近々 に寄せてある。4010)
                        !(segmentReading.isLiteral("きんきん") && Self.isSoonKinkinContext(following: Self.spanString(chars, end..<n))) {
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface] = bonus
                    }
                    // seed の 2 番めにも小さく加点する読み(定数コメント参照。3770)
                    if let secondBonus = Self.multiClauseSeedSecondNounBonusesByReading[segmentReading],
                        let seedList = Self.multiClauseSeed(segmentReading), seedList.count >= 2, surface == seedList[1] {
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface] = secondBonus
                    }
                    // 漢字が seed 先頭の読みのカタカナ兄弟(コメ/ネコ)は容認するが推奨しない(ユーザ方針 3537)。bigram だけで
                    // 漢字(米)を抜かないよう定額で下げる(こめかってた→コメ買ってた)。seed 先頭がカタカナの語(コツ)は対象外
                    // 補助語彙(vin 等)のカタカナ(ガメイ)は外来の固有名で、コメ/ネコ のような和語のカタカナ化ではないので対象外(3693)
                    if Self.isKatakanaString(surface),
                        let seedFirst = Self.multiClauseSeed(segmentReading)?.first,
                        seedFirst != surface, containsKanji(seedFirst),
                        !supplementalSystemDictionary.contains(reading: segmentReading, surface: surface) {
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0] -= Self.multiClauseKatakanaSeedSiblingDemotion
                    }
                }

                // 語の直後の にほん+を+(本に掛かる動詞)は に+本+を(机に本を置く)。日本 のノードを減点する(定数コメント参照。3959)。
                // 上の seed 順の加点(にほん は 日本 に代入で 800)の後ろに置く(前に置くと代入で消える)
                // 数の 2本/二本(と 二+本 の 2 語の経路の 二)は、本にしか掛からない動詞(読む/広げる)の前か、入れ物・置き場所の語の直後
                // (かばんにほんをいれる)のときだけ下げる(ビールにほんをおく=ビール2本を置く のような数え方は変えない。3960)
                if segmentReading.isLiteral("にほん") || segmentReading.isLiteral("に"), start > 0, start + 3 < n,
                    chars[start] == "に", chars[start + 1] == "ほ", chars[start + 2] == "ん", chars[start + 3] == "を" {
                    let before = prefixReadingByStart[start]
                    // 直前の 1 字が助詞のときは対象外。その字で終わる語(母/兄)の直後は対象(ははにほんをよむ が 母日本を読む だった)
                    let afterParticle = Self.multiClauseParticleCharactersBeforeNihon.contains(chars[start - 1])
                        && !Self.multiClauseNounReadingsEndingInParticleKana.contains(where: { before.hasSuffix($0) })
                    let rest = Self.spanString(chars, (start + 4)..<n)
                    let bookOnly = Self.multiClauseBookOnlyVerbPrefixes.contains(where: { rest.hasPrefix($0) })
                    let placement = Self.multiClauseBookObjectVerbExactReadings.contains(rest)
                        || Self.multiClauseBookObjectVerbPrefixes.contains(where: { rest.hasPrefix($0) })
                    if !afterParticle, bookOnly || placement {
                        if segmentReading.isLiteral("にほん") {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-日本", default: 0]
                                -= Self.multiClauseNihonBeforeBookVerbPenalty
                        }
                        if bookOnly || Self.multiClauseBookContainerReadingSuffixes.contains(where: { before.hasSuffix($0) }) {
                            for surface in segmentReading.isLiteral("にほん") ? ["2本", "二本"] : ["2", "二"] {
                                seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                                    -= Self.multiClauseNihonBeforeBookVerbPenalty
                            }
                        }
                    }
                }

                // 文の中の候補の順を表で決める読み(定数コメント参照。3787)。ノードがどの経路で立っても効くよう、区間に対して付ける
                // 前が文頭か助詞、後ろが助詞か文の終わりのときだけ付ける読み(しょうか: 消火器 の 1 語を割らない、ほうしょうか を
                // 法消化 にしない。3962)
                if len >= 4, let order = Self.multiClauseSentenceOrderBonusesByReading[segmentReading],
                    !Self.multiClauseSentenceOrderBeforeParticleOnlyReadings.contains(segmentReading)
                        || ((end == n || Self.multiClauseSentenceOrderFollowerParticles.contains(chars[end]))
                            && (start == 0 || Self.multiClauseSentenceOrderFollowerParticles.contains(chars[start - 1]))) {
                    for (surface, bonus) in order {
                        sentenceOrderNodeBonuses[spanKeyByStart[start][end] + "-" + surface] = bonus
                    }
                }

                // (b) word_costs(Sudachi 由来)から top-K を列挙。抑制語彙は除外。
                //     促音「っ」で終わる読みは日本語の語として自立しない断片(かっ/きっ 等)で、
                //     Sudachi の複合語内読み(核=カッ 等)由来の漢字ノードがジャンク合成
                //     (いきだけかったぜ→行きだけ核たぜ)を作るため、漢字含み表層は弾く。
                if !costMap.isEmpty {
                    // 同値のときの第 2 キーは文字コード順だったが、それだと 云わす(U+4E91)が 言わす(U+8A00)の
                    // 前に格子へ入り DP の同点勝ちをする(いわすに→云わすに。2882、ユーザ報告)。実在語同士
                    // (収穫底値未満)の同値があるときだけ辞書 rank を引いて第 2 キーにする(sqlite 1 回)
                    var dictionaryRank: [String: Int] = [:]
                    if Self.hasRealWordCostTie(costMap) {
                        for (rank, candidate) in store.systemCandidates(for: segmentReading, mode: systemCandidateMode).enumerated() {
                            dictionaryRank[candidate] = rank
                        }
                    }
                    // 辞書 rank を使うのは頭が漢字同士の同値と、片方が欧文(ASCII)始まりの同値。カタカナ頭対漢字頭(スネ肉/臑肉)は
                    // 文字コード順でカタカナが先に来ていた従来の並びを保つ(臑肉 のような稀字が rank で繰り上がるのを避ける)。
                    // 欧文対カタカナ(Acrux/アクルックス)は文字コード順だと欧文が必ず先になるので、plist の並び(=rank)に従う(2895)。
                    // カタカナ頭同士も rank に従う(3717、ユーザ指定: 文字コード順だと ェ(U+30A7)が エ(U+30A8)より先で、
                    // LM に無い語どうしの同点で 辞書の チンクェ・テッレ が 語彙の チンクエ・テッレ に勝っていた。単文節の並びと揃える)
                    func isASCIIHead(_ c: Character) -> Bool { c.isASCII && c.isLetter }
                    func isKatakanaHead(_ c: Character) -> Bool { ("ァ"..."ヺ").contains(c) }
                    let ordered = costMap.sorted { lhs, rhs in
                        if lhs.value != rhs.value { return lhs.value < rhs.value }
                        if let l = lhs.key.first, let r = rhs.key.first,
                            (containsKanji(String(l)) && containsKanji(String(r))) || isASCIIHead(l) != isASCIIHead(r)
                                || (isKatakanaHead(l) && isKatakanaHead(r)) {
                            let lhsRank = dictionaryRank[lhs.key] ?? Int.max
                            let rhsRank = dictionaryRank[rhs.key] ?? Int.max
                            if lhsRank != rhsRank { return lhsRank < rhsRank }
                        }
                        return lhs.key < rhs.key
                    }
                    var dictCount = 0
                    // かな表記の い形容詞(うまい/おいしい/いい)も辞書形述語として扱う(3108)。判定は漢字表層の形状
                    // (旨い/美味しい)にしか掛けていなかったので、かな識別 うまい の直後で 形式名詞 もん の漢字化(門)を
                    // 減点する規則が効かず うまい門 が先頭だった。同読みに い形容詞の漢字辞書形があれば、そのかな表記も述語
                    let kanaIdentityIsAdjectivePredicate: Bool = segmentReading.endsWithLiteral("い")
                        && ordered.contains { entry in
                            let surface = entry.key
                            return surface != segmentReading && surface.endsWithLiteral("い") && containsKanji(surface)
                                && store.isShortReadingDictionaryFormPredicate(reading: segmentReading, candidate: surface)
                        }
                    for (surface, cost) in ordered {
                        if segmentEndsWithGeminate, containsKanji(surface) {
                            continue
                        }
                        // 辞書形述語判定(ノード定義コメント参照)。床免除(読み≤2)に加えて
                        // のね/のよ の述語直後クランプでも使うため、長さゲートは置かず
                        // 「漢字+かな活用尾(炊く/書く/重い)」の形状だけで問い合わせを絞る
                        // (読み別キャッシュ済み)。
                        var isDictionaryFormPredicate = false
                        if let lastChar = surface.last,
                            Self.multiClauseDictionaryFormTailCharacters.contains(lastChar),
                            containsKanji(surface) {
                            isDictionaryFormPredicate = store.isShortReadingDictionaryFormPredicate(
                                reading: segmentReading,
                                candidate: surface
                            )
                        } else if surface == segmentReading, kanaIdentityIsAdjectivePredicate {
                            isDictionaryFormPredicate = true
                        }
                        add(
                            surface,
                            isDictWord: true,
                            isCurated: false,
                            wordCost: cost,
                            isDictionaryFormPredicate: isDictionaryFormPredicate
                        )
                        if Self.isKatakanaString(surface),
                            supplementalSystemDictionary.contains(reading: segmentReading, surface: surface) {
                            supplementalKatakanaExemptNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                        }
                        dictCount += 1
                        if dictCount >= Self.multiClauseTopK {
                            break
                        }
                    }
                    // 生産的な接頭辞(両/各/全 …)は wc 順の TopK から漏れても供給する(2836)。両(りょう)は wc 8073 で
                    // 15 位に落ち、両→陣営 2401 の bigram があっても 両陣営 が組めず 量陣営/領陣営 になっていた。
                    // TopK の選別を LM 順に変える案は 見/機/男 等の頻出 1 字が入り込み全網 20 件退行したため、opt-in の表にする
                    if let prefixes = Self.multiClauseAlwaysSuppliedPrefixSurfacesByReading[segmentReading] {
                        for surface in prefixes where !suppressedByReading[segmentReading, default: []].contains(surface) {
                            if let cost = costMap[surface] {
                                // 橋(ばし)は はし の連濁の形なので、連濁収穫として弾かれないよう免除して立てる(永代橋/塩浜橋。4215)
                                add(surface, isDictWord: true, isCurated: false, exemptDecorative: true, wordCost: cost, isDictionaryFormPredicate: false)
                            }
                        }
                    }
                    // 目的語+助詞+同音動詞の表の名詞の位置では、表の名詞も TopK から漏れても供給する(4101)。
                    // 校歌(こうか wc 7404)/艦(かん 7983)/校章(こうしょう 7404)は同じ読みの語が多く、語コストの順の 14 語に入らず、
                    // 連語(校歌を歌う/艦に乗る/校章を付ける)を表に足しても こうかをうたう が 効果を歌う のままだった
                    for surface in objectVerbCollocationNounsForSpan
                    where !suppressedByReading[segmentReading, default: []].contains(surface) {
                        if let cost = costMap[surface] {
                            add(surface, isDictWord: true, isCurated: false, wordCost: cost, isDictionaryFormPredicate: false)
                        }
                    }
                    // 目的語+助詞+同音動詞の表(3774)の動詞位置では、優先する表記の辞書形も TopK から漏れても供給する
                    // (重傷を+おう: 負う が TopK 外で 追う/桜/王 しか立たなかった)
                    if objectVerbCollocationVerbStarts.contains(start),
                        let heads = collocationPreferredVerbSurfacePrefixesByStart[start] {
                        for (surface, cost) in costMap
                        where surfaceMatchesCollocationVerb(surface, start: start, prefixes: heads)
                            && !suppressedByReading[segmentReading, default: []].contains(surface) {
                            add(
                                surface,
                                isDictWord: true,
                                isCurated: false,
                                wordCost: cost,
                                isDictionaryFormPredicate: store.isShortReadingDictionaryFormPredicate(
                                    reading: segmentReading,
                                    candidate: surface
                                )
                            )
                        }
                    }
                    // 星座の標準和名(さそり座 wc 18554)も TopK(蠍座/サソリ座 3703、かな 8734)から漏れるので供給する(2895)
                    if let standard = Self.multiClauseConstellationStandardSurfacesByReading[segmentReading],
                        let cost = costMap[standard],
                        !suppressedByReading[segmentReading, default: []].contains(standard) {
                        add(standard, isDictWord: true, isCurated: false, wordCost: cost, isDictionaryFormPredicate: false)
                    }
                }

                // 連語の優先表層(見/自信 等)が word_cost 順の TopK から漏れると、クランプ対象
                // ノード自体が立たない(みにいきたい→ミニ行きたい)。明示供給する(先着 dedupe
                // により (b) が既に足していれば no-op)。
                if let collocation = Self.multiClauseNounBeforeVerbCollocations[segmentReading],
                    collocationPreferredKanaNodeKeys.contains("\(start)-\(end)-\(collocation.surface)") {
                    add(
                        collocation.surface,
                        isDictWord: true,
                        isCurated: false,
                        wordCost: costMap[collocation.surface]
                    )
                }

                // (b3) 文語サ変 す+当為(成功すべく/注意すべき/為すべし): かな す は word_costs に無く
                //      素通り(7000)しか立たないので、直後が べき/べく/べし のときだけ辞書語扱いの
                //      かな す(LM unigram 4850、辞書形述語)を供給する。せいこうすべく→成功巣べく(2799)
                if segmentReading.isLiteral("す"), end < chars.count {
                    let remainder = Self.spanString(chars, end...)
                    if Self.multiClauseBekiReadings.contains(where: { remainder.hasPrefix($0) }) {
                        add("す", isDictWord: true, isCurated: false, isDictionaryFormPredicate: true)
                    }
                }

                // (b2) 活用派生ノード: 活用形(買った/行ける 等)は辞書に収穫しない設計のため、
                //      活用エンジンから供給する。表層は LM 未収録が普通で dictUnknown(8700)が
                //      付くが、断片合成(核+た)や素通りよりは安く、「いきだけかったぜ→
                //      行きだけ買ったぜ」型の分割を可能にする。コスト抑制のため span 長 2〜12(multiClauseInflectionMaxSegmentReadingCount)、
                //      活用ルール末尾文字に一致する読みのみ、上位3件に限定。
                if inflectionSupplyGateSatisfied {
                    var inflected = cachedInflectedCandidates()
                    // 終止形+わねえ(寒いわねえ/話すわねえ/行くわねえ)を 言わねえ/吸わねえ/食わねえ に割らない(4224)
                    if start > 0, len == 4, segmentReading.endsWithLiteral("わねえ"),
                        !Self.allowsNegativeWaNee(before: chars[..<start], head: chars[start]) {
                        inflected = []
                    }
                    // 「直前ノード+て」が連用形接続かの判定に使う(定数コメント参照)
                    inflectedSurfacesBySpan[spanKeyByStart[start][end]] = Set(inflected)
                    // する+たい の連用形の直後に する の活用は来ない(破約したく+しなさい)。派生ノードを減点する(定数コメント参照。3953)。
                    // かなの派生(したく で終わるかな)も文法に合わないので同じく減点する
                    if len > 3, segmentReading.endsWithLiteral("したく"), end < n {
                        let rest = Self.spanString(chars, end..<n)
                        if Self.multiClauseSuruFormReadingPrefixes.contains(where: { rest.hasPrefix($0) }) {
                            for surface in inflected {
                                seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                                    -= Self.multiClauseTaiContinuativeBeforeSuruPenalty
                            }
                        }
                    }
                    // 動詞の未然形の直後の ないで は否定で、凪ぐ/薙ぐ の て形ではない(しないでおく が し凪いでおく、たべないでおく が
                    // 食べ凪いでおく だった)。ないでおく のように補助動詞まで 1 ノードの形も同じ。凪ぐ/薙ぐ の前に立つ が/は/も/を/に/く の
                    // 直後と文頭(海が凪いで/草を薙いで/静かに凪いで)は対象外。ないです/ないでしょう(無い の丁寧)も対象外。
                    // 漢字の派生ノードを減点する(定数コメント参照。3958)
                    if start > 0, segmentReading.startsWithLiteral("ないで"),
                        !segmentReading.startsWithLiteral("ないです"), !segmentReading.startsWithLiteral("ないでし"),
                        !"がはもをにく".contains(chars[start - 1]) {
                        for surface in inflected where surface != segmentReading {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                                -= Self.multiClauseNegativeTeFormHomophoneVerbPenalty
                        }
                    }
                    // て の直後・ないで の直後の はいられ〜 は は+いられ〜 で、入る の受身ではない(しないではいられない が
                    // しないで入られない、わらわないではいられない が 笑わない出入られない だった)。名詞+で+入られ〜(土足で入られると困る)は
                    // 対象外。ではいられ〜 で始まる区間の 出入られ〜(出入る の受身)は前を問わず減点する(どそくではいられるとこまる が
                    // 土足出入られると困る だった)。漢字の派生ノードを減点する(定数コメント参照。3958)
                    // で の直後の否定の形(はいられない/はいられません)も は+いられ〜(ここではいられない が ここで入られない だった。3959)。
                    // に の直後(部屋に入られない/泥棒に入られなかった/お風呂に入られませんでした=受身・尊敬の否定)と肯定の形は対象外
                    if start > 0,
                        (segmentReading.startsWithLiteral("はいられ")
                            && (chars[start - 1] == "て" || prefixReadingByStart[start].endsWithLiteral("ないで")))
                            || segmentReading.startsWithLiteral("ではいられ")
                            || (chars[start - 1] == "で"
                                && (segmentReading.startsWithLiteral("はいられな") || segmentReading.startsWithLiteral("はいられませ"))) {
                        for surface in inflected where surface != segmentReading {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                                -= Self.multiClauseHaIrareHomophoneVerbPenalty
                        }
                    }
                    // ないで の直後の 補助動詞 おく の活用(おいて/おきます)は、漢字の派生(置いて/老いて/起きます)を減点する
                    // (しないでおいて が しないで置いて だった。し+ない+で の 3 語の経路では、助詞 で の直後の 置いて が派生の定額で
                    // かなの おいて より安い。3959)。読みが おく の活用に決まる形だけ(定数コメント参照。起きて/怒られた/送った/
                    // 行なわれた は対象外)
                    // て の直後も同じ(そのままにしておいた が そのままにして置いた だった。DP 側の減点 2500 が seed 順の加点 3000 に
                    // 負けていた。3960)。で だけの直後(ここで置いた)は格助詞なので対象外。て は して の て に限る(おい+て+おく の
                    // て に掛けると ここにおいておく が全部かなになり、ここに置いておく が先頭から落ちた)
                    if start > 0, prefixReadingByStart[start].endsWithLiteral("ないで") || prefixReadingByStart[start].endsWithLiteral("して"),
                        segmentReading.isLiteral("おく") || Self.multiClauseOkuAuxiliaryFormReadingPrefixes.contains(where: { segmentReading.hasPrefix($0) }) {
                        // seed 順で 置いた に付いた加点(おいた 3000)も打ち消す(みないでおいた が 見ないで置いた のままだった。3960)
                        let seedBonus = Self.multiClauseSeedOrderNounBonusesByReading[segmentReading] ?? 0
                        for surface in inflected where surface != segmentReading {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                                -= Self.multiClauseOkuAuxiliaryKanjiPenalty + seedBonus
                        }
                        // かなが辞書の語としても立つ読み(おいた)は、派生のかなノードが先着の辞書語に吸われて未知語の値(8700)に
                        // なり、漢字に届かない。助詞の直後の派生の値(5000)まで下げる(3960)
                        if costMap[segmentReading] != nil {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + segmentReading, default: 0]
                                += Self.multiClauseOkuAuxiliaryKanaAfterNaideBonus
                        }
                    }
                    // 〜出る の裸の連用形(抜き出/突き出)は減点する(定数コメント参照。3958)。辞書にある語(申し出/届け出)は対象外
                    if len >= 3, segmentReading.endsWithLiteral("で") {
                        for surface in inflected where surface.endsWithLiteral("出") && costMap[surface] == nil {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                                -= Self.multiClauseBareDeruContinuativePenalty
                        }
                    }
                    // のす+たい は を の後ろか文頭だけ(彼+伸したくない)。漢字の派生ノードを減点する(定数コメント参照。3953)。
                    // かな(の+したくない と同じ字面)は減点しない
                    if start > 0, chars[start - 1] != "を",
                        segmentReading.startsWithLiteral("のしたい") || segmentReading.startsWithLiteral("のしたく") || segmentReading.startsWithLiteral("のしたか") {
                        for surface in inflected where surface != segmentReading {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                                -= Self.multiClauseNosuTaiWithoutObjectPenalty
                        }
                    }
                    // このスパンを脱活用した基底読みが seed順ボーナス allowlist に含まれるか。
                    // (つかえた/つかえ→つかえる 等。含まれる時だけ先頭活用形にボーナス)
                    // 同じ走査で、かなの活用形も載せる基底の読み(繋がる。定数コメント参照。3799)かも見る
                    let (spanBaseInSeedOrderAllowlist, spanBaseSuppliesKanaSecond): (Bool, Bool) = {
                        guard let lastChar = segmentReading.last,
                            // 基底の読みは区間の読みの頭(語幹)から作るので、頭の 1 字が表のどの読みとも違えば当たらない(3849)
                            let firstChar = segmentReading.first,
                            Self.multiClauseSeedOrderBaseReadingFirstCharacters.contains(firstChar),
                            let ruleIndices = Self.deinflectionRulesByReadingLastCharacter[lastChar] else {
                            return (false, false)
                        }
                        var inAllowlist = false
                        var suppliesKana = false
                        for index in ruleIndices {
                            // 語尾が合う規則だけ本体を取り出す(3828)。読みは正規化済みのかななのでバイト列で比べる
                            let readingSuffix = Self.inflectionRuleReadingSuffixes[index]
                            guard !readingSuffix.isEmpty, Self.utf8HasSuffix(segmentReading, readingSuffix) else { continue }
                            let rule = Self.allInflectionRules[index]
                            let stem = segmentReading.dropLast(rule.readingSuffix.count)
                            guard !stem.isEmpty else { continue }
                            let base = String(stem) + rule.baseReadingSuffix
                            if Self.multiClauseSeedOrderInflectionBaseReadings.contains(base) {
                                inAllowlist = true
                            }
                            if Self.multiClauseKanaSecondInflectionBaseReadings.contains(base) {
                                suppliesKana = true
                            }
                        }
                        return (inAllowlist, suppliesKana)
                    }()
                    // かな識別(surface==読み)は原則除外(かなエコー防止)。ただし活用エンジンが
                    // かなを第1候補に据えた場合=基底並べ替えが isLMKanaPreferred でかな基底を
                    // 先頭化した場合(なる 3405≪成る/ある/いる/できる 等、かなが LM 優位な動詞)は、
                    // かなが正書なので活用形もかなを供給する。除外したままだと なった が捨てられ
                    // 成った/為った だけが残る(べんりにはなったな→便利には成ったな)。LM 劣位の
                    // 動詞(食べる/見る=たべる/みる が非優位)は依然として漢字が第1候補=かな除外。
                    // かな識別の除外(下記 where 条件)を prefix の後にやると、除外された
                    // かなが枠を潰して次点(かって の 勝って 等)が入れない。先に除外してから
                    // topK 件を採る。
                    var suppliedInflectionCount = 0
                    var suppliedInflectionSurfaces = Set<String>()
                    // 補助動詞 ておく の活用(おいて/おきながら 等)はかなが正書なので、かなが第1候補で
                    // なくても供給する(て/で 直後の漢字 置き には DP 側で減点。定数コメント参照)
                    // seed がその活用形の並びにかなを載せている(たとえて=例えて/たとえて/喩えて/譬えて)ときも、
                    // かなが第1候補でなくても供給する。無いと たとえて言うなら が変種に出ず、喩えて/譬えて の
                    // 稀表記だけが並ぶ(2804)。コストは他の派生と同じ定額で、順位は seed 順の列挙順(タイブレーク)
                    // 辞書語が実質無い短い一段の語幹(ゆで/どけ。3251)は、かな書きの複合(ゆで時間/ゆで卵)も普通なので
                    // かなも供給する(変種に ゆで時間 が並ぶ)。長い語幹(まちがえられ 等の受身)まで広げると
                    // まちがえられ過ぎ が 間違えられすぎ を変種から押し出すので 3 かな以下に限る
                    let suppliesKanaForOkuAuxiliary = Self.isOkuAuxiliaryReading(segmentReading)
                        // 補助形容詞 やすい/にくい/づらい の活用(やすくなった 等)はかなも 1 ノードで供給する。無いと
                        // みやすくなった が 見+やすく+なった で割高になり 宮+酸くなった に負けた(定数コメント参照。3653)
                        || Self.isAuxiliaryAdjectiveKanaInflectionReading(segmentReading)
                        || (Self.multiClauseSeed(segmentReading)?.contains(segmentReading) ?? false)
                        || spanBaseSuppliesKanaSecond
                        || (len <= 3 && Self.vowelStemContinuativeSuppliedForEmptyStem(segmentReading, wordCostsAreNegligible: { Self.wordCostsAreNegligible(costMap) }))
                    // 関西方言の ている→とる 縮約形(騙しとった/欺しとった/瞞しとった)は標準形の後ろに回してから
                    // topK を採る。surface モードは 欺す/瞞す の異体が残るため縮約形だけで枠が埋まり、
                    // 騙し取った が立たなかった(かれをだましとった→彼を騙しとった。2888)。offset は元の並び
                    // (かな第 1 候補の判定に使う)のまま持ち回す
                    let inflectedOrdered = inflected.enumerated().sorted { lhs, rhs in
                        let lhsKansai = lhs.element != segmentReading && Self.isKansaiTeOruContractionSurface(lhs.element)
                        let rhsKansai = rhs.element != segmentReading && Self.isKansaiTeOruContractionSurface(rhs.element)
                        if lhsKansai != rhsKansai { return !lhsKansai }
                        return lhs.offset < rhs.offset
                    }
                    // かなだけのサ変派生(ぜんしんできる: かな語幹 ぜんしん から。漢字の 前進できる は 1 ノードにならない)は、
                    // 語幹のかなが LM で漢字に劣るなら供給しない。助詞直後の派生割引(5000)で 前進+できる(6549+1500)に勝ち、
                    // すこしはぜんしんできる が 少しはぜんしんできる だった(定数コメント参照。3638、ユーザ報告)
                    let skipsKanaOnlySuruDerived = inflected.count == 1 && inflected[0] == segmentReading
                        && Self.multiClauseSuruDerivedKanaSuffixes.contains(where: { suffix in
                            guard segmentReading.hasSuffix(suffix), segmentReading.count - suffix.count >= 2 else { return false }
                            let stem = String(segmentReading.dropLast(suffix.count))
                            let kanjiStems = store.wordCosts(for: stem).keys.filter { containsKanji($0) }
                            return !kanjiStems.isEmpty && !isLMKanaPreferred(reading: stem, among: Array(kanjiStems))
                        })
                    // 五段の意志形+っと(読もっと/帰ろっと。4109)は文の終わりでだけ立てる。文の途中では擬態語(けろっと/とろっと/ころっと)や
                    // 別の語(コットン)の頭を取り、けろっとしている が 蹴ろっとしている、とろっとした が 取ろっとした になった(4110)
                    let isMidSentenceVolitionalTto = end < n && segmentReading.count >= 3 && segmentReading.endsWithLiteral("っと")
                        && Self.multiClauseVolitionalTtoStemTails.contains(segmentReading[segmentReading.index(segmentReading.endIndex, offsetBy: -3)])
                    for (offset, surface) in inflectedOrdered {
                        if surface == segmentReading, offset != 0 || skipsKanaOnlySuruDerived, !suppliesKanaForOkuAuxiliary {
                            continue
                        }
                        if isMidSentenceVolitionalTto, surface != segmentReading {
                            continue
                        }
                        add(surface, isDictWord: true, isCurated: false, isInflectionDerived: true)
                        suppliedInflectionSurfaces.insert(surface)
                        // スパン先頭(seed/辞書順で最優先)の漢字活用形を連文節ボーナス対象に
                        // 記録。ただし基底読みが allowlist の時のみ(見た/呼んだ 等への波及回避)。
                        if suppliedInflectionCount == 0, surface != segmentReading,
                            spanBaseInSeedOrderAllowlist {
                            preferredInflectedNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                        }
                        suppliedInflectionCount += 1
                        if suppliedInflectionCount >= inflectionTopK {
                            break
                        }
                    }
                    // 補助動詞 おく の活用で かなが上位の枠に入らなかったとき(おきなさい は 置き/擱き/起き で埋まる)も、
                    // かなを立てる(覚えて起きなさい。3812、ユーザ指摘)
                    if suppliesKanaForOkuAuxiliary, Self.isOkuAuxiliaryReading(segmentReading),
                        !suppliedInflectionSurfaces.contains(segmentReading), inflected.contains(segmentReading) {
                        add(segmentReading, isDictWord: true, isCurated: false, isInflectionDerived: true)
                        suppliedInflectionSurfaces.insert(segmentReading)
                    }
                    // 連語の動詞側の優先表層(消息を+たった→絶った)が取得幅(辞書 rank 順の topK×2)から漏れると、
                    // 選好以前にノードが立たない(消息を立った/経った/建った/足った だけが並ぶ)。このスパンだけ
                    // 広く取得して 1 件を明示供給する(3773)。かなを優先する組(時間が+かかった、3776)は読みそのものが優先表層
                    if let preferredVerbPrefixes = collocationPreferredVerbSurfacePrefixesByStart[start],
                        !suppliedInflectionSurfaces.contains(where: { surfaceMatchesCollocationVerb($0, start: start, prefixes: preferredVerbPrefixes) }) {
                        let prefersKana = preferredVerbPrefixes.contains { segmentReading.hasPrefix($0) }
                        let wide = inflectionCandidates(
                            for: segmentReading,
                            ajoutVocabulary: manualAjoutVocabulary,
                            initialAjoutVocabulary: initialAjoutVocabulary,
                            systemCandidateMode: systemCandidateMode,
                            limit: inflectionTopK * 2 + Self.multiClauseSeededInflectionExtraFetch,
                            excludingLearnedClausePhraseBases: true
                        )
                        if let preferred = wide.first(where: { surface in
                            (surface != segmentReading || prefersKana)
                                && surfaceMatchesCollocationVerb(surface, start: start, prefixes: preferredVerbPrefixes)
                        }) {
                            add(preferred, isDictWord: true, isCurated: false, isInflectionDerived: true)
                            suppliedInflectionSurfaces.insert(preferred)
                        }
                    }
                    // (b2b) 未代表族の追加供給: 同じ活用形が複数の基底読みから導出できるとき
                    // (はったら=はう系/はる系 等)、先行族が topK を占有すると後続族
                    // (貼ったら/張ったら)はノード自体が立たず LM 競争にすら参加できない
                    // (基底読み間順序の5例目)。topK に代表がいない族のうち、寄与基底の
                    // unigram 最小値が既代表族より明確に優勢(小さい)なものだけ先頭2件を
                    // 追加供給する — 供給の追加のみで既存の並び・ボーナスには触れない。
                    // 優劣ゲートが無いと、借用統計に乗るジャンク族(充て(みて)←あて 等、
                    // 基底が LM 未収録の文語)まで入って既存の最良を壊す。
                    if suppliedInflectionCount >= inflectionTopK {
                        let families = inflectionCandidateFamilies(
                            for: segmentReading,
                            ajoutVocabulary: manualAjoutVocabulary,
                            initialAjoutVocabulary: initialAjoutVocabulary,
                            systemCandidateMode: systemCandidateMode,
                            perFamilyLimit: 2
                        )
                        let representedBestKey = families
                            .filter { $0.items.contains(where: { suppliedInflectionSurfaces.contains($0) }) }
                            .map(\.familyKey)
                            .min() ?? Int.max
                        for family in families
                        where !family.items.contains(where: { suppliedInflectionSurfaces.contains($0) })
                            && (family.familyKey < representedBestKey
                                || Self.multiClauseInflectionFamilySupplyBaseReadings
                                    .contains(family.baseReading)) {
                            for (offset, surface) in family.items.enumerated() where surface != segmentReading {
                                add(surface, isDictWord: true, isCurated: false, isInflectionDerived: true)
                                // 追加は後着列挙のため、OOV同点(全候補LM未収録=7200)の
                                // タイブレーク(列挙順)で既存族に必ず負ける。先行ボーナス(800)は
                                // 無差別に与えると22件退行(2424検証)するため、既存の
                                // seed順allowlist(opt-in)に掲載された基底読みの族に限定する
                                // (はる → ろぐはったら=ログ貼ったら)。
                                if offset == 0,
                                    Self.multiClauseInflectionFamilyPreferenceBaseReadings
                                        .contains(family.baseReading) {
                                    preferredInflectedNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                                }
                            }
                        }
                    }
                }

                // (b3) 丁寧接頭辞派生ノード: お/ご+連用形(お渡し/お預かり/お届け 等)は
                //      Sudachi に1語で収穫されないことが多く(お願い/お知らせ は例外的に有る)、
                //      おわた+し のような断片合成に負ける。politePrefix 経路から上位を供給する。
                //      コストは dictUnknown(8700)扱い(isInflectionDerived を付けない)。派生の
                //      7200 だと Sudachi 実在の お店(unigram 7099+500)を お見せ が逆転してしまう。
                //      断片合成(苧綿+視 ≈16000)には 8700 でも十分勝てる。
                if len >= 3,
                    let firstChar = segmentReading.first,
                    firstChar == "お" || firstChar == "ご" {
                    let polite = politePrefixPassthroughCandidates(
                        for: segmentReading,
                        ajoutVocabulary: manualAjoutVocabulary,
                        initialAjoutVocabulary: initialAjoutVocabulary,
                        systemCandidateMode: systemCandidateMode,
                        limit: Self.multiClauseInflectionTopK,
                        allowsBareSinoJiruContinuative: end < n
                    )
                    // 同スパンに実辞書語(収穫底値未満)があれば合成ノードを後置(定数コメント参照)。
                    // 人名(姓/名)は「実辞書語」に数えない: おおくり は 大栗(姓 wc 9219)のために お送り が後置され、
                    // おおくりください が 大栗ください になっていた(ユーザ報告 3632)
                    let spanPersonNameKinds = store.personNameKinds(for: segmentReading)
                    let spanHasRealDictWord = costMap.contains { surface, cost in
                        cost < KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor
                            && spanPersonNameKinds[surface] == nil
                    }
                    // 語幹が LM 未収録なら合成しない(2879、ユーザ報告 おみせがわは→お三瀬川は)。
                    // お+三瀬川(地名、LM 未収録)が 1 ノード 8700 で お店+側 の 2 ノードを
                    // 下回っていた。お渡し/お預かり/お届け の語幹(渡し/預かり/届け)は LM 収録済み
                    // 接尾付き(お送りします/お送りください)は接尾を外した連用形(送り)で LM を引く(3632)
                    let politeStemSurfaces = polite.compactMap { surface -> String? in
                        guard let first = surface.first,
                            first == "お" || first == "ご" || first == "御" else {
                            return nil
                        }
                        return Self.politePrefixContinuativeSurfaceForLMCheck(String(surface.dropFirst()))
                    }
                    let politeStemLMCosts = politeStemSurfaces.isEmpty
                        ? [:]
                        : store.wordLMUnigramCosts(for: politeStemSurfaces)
                    for surface in polite.prefix(Self.multiClauseInflectionTopK)
                    where surface != segmentReading {
                        if let first = surface.first, first == "お" || first == "ご" || first == "御",
                            politeStemLMCosts[Self.politePrefixContinuativeSurfaceForLMCheck(String(surface.dropFirst()))] == nil {
                            continue
                        }
                        let isNewPoliteSurface = !seenSurfaces.contains(surface)
                        add(surface, isDictWord: true, isCurated: false)
                        if isNewPoliteSurface, seenSurfaces.contains(surface),
                            let first = surface.first, first == "お" || first == "ご" || first == "御" {
                            politePrefixSynthesizedNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                        }
                        if spanHasRealDictWord {
                            politeSupplementDemotedNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                        }
                        if let first = surface.first, first == "お" || first == "ご" || first == "御", surface.count >= 2 {
                            politePrefixSplitStemKeys.insert("\(start + 1)-\(end)-\(String(surface.dropFirst()))")
                        }
                    }
                }

                // (b4) 数量詞複合ノード: 何件/何軒/何本/何枚/数台 等はロジック生成で
                //      word_costs に無いため、連文節では 何県 分割や 軟堅 に負ける。
                //      単文節と同じ numericCounterCompoundCandidates を供給する。
                //      コストは活用派生と同じ(7200)= 分割ゴミには勝つが なんかい→難解
                //      のような実在の非数量語には基本負ける穏当な強さ。
                if len >= 2 {
                    // 補助語彙の漢数字入りの固有名(五百万石)は、数のノードより先に(定数コメント参照。ユーザ指定 3715)。
                    // 数のノードを足す前の件数を控え、数のノードを足した区間だけ調べる(打鍵ごとの走査を増やさない)
                    let surfaceCountBeforeNumeral = surfaces.count
                    var suppliedNumeral = false
                    // 算用数字+助数詞(2本/第1回)を漢数字より先に供給(ユーザ方針: 算用優先)。
                    // 日付の和語の読み(ふつか/なのか/いつか。3793)は、数量語の定額で立てるとかなの言い回しを跨いで勝つ
                    // (そうなのかー→そう7日ー、はつかうな→20日ウナ、これはつかまえにいく→これ20日前に行く、いつかごいっしょに→5日後一緒に。
                    // 全網と走査で検出)。読みそのもの(後ろに 間/目 が付かない形)は格子に立てず、登録語(二日)の表記を区切りの後で
                    // 差し替える(nativeWordDayNumeralStyleOrdered)。間/目/前/後 が続く形は文頭だけに立てる: 入力の全体のとき(登録語のある読みは
                    // 加点つき。定数コメント参照)と、登録語のある読み+間 の後ろが助詞のとき
                    // 月名+日付の和語(ごがついつか→5月5日/五月五日。定数コメント参照、3805)。なのか は後ろが決まった字のときだけ立てる
                    let monthDay = len >= 6 ? Self.monthNativeWordDayByReading[segmentReading] : nil
                    let monthDayAllowed = monthDay.map {
                        $0.dayReading != "なのか" || (start == 0 && end == n)
                            || (end < n && Self.multiClauseMonthNanokaFollowerCharacters.contains(chars[end]))
                    } ?? true
                    let nativeWordDay = Self.nativeWordDayComposition(for: segmentReading)
                    var nativeWordDayAllowed = nativeWordDay == nil && monthDayAllowed
                    var nativeWordDayTailBonus = 0
                    // 文の途中(そのふつかかんは/これからよっかかん)でも 間 なら立てる(二日+感 だった。4181)。いつか/なのか は
                    // いつかかんがえる/なのかかんけい のかなの言い回しと紛れるので文頭だけ
                    if let nativeWordDay, !nativeWordDay.tail.isEmpty,
                        start == 0 || (nativeWordDay.tail == "間"
                            && !Self.multiClauseNativeWordDayMidSentenceExcludedReadings.contains(
                                String(segmentReading.dropLast(Self.nativeWordDayTailReadingLength(segmentReading))))) {
                        let dayReading = String(segmentReading.dropLast(Self.nativeWordDayTailReadingLength(segmentReading)))
                        let dayKanji = Self.kanjiNumeralString(nativeWordDay.value) + "日"
                        if (initialAjoutVocabulary[dayReading]?.contains(dayKanji) ?? false)
                            || (manualAjoutVocabulary[dayReading]?.contains(dayKanji) ?? false) {
                            // 文の途中まで立てるのは 間 だけ(二日+感 に負ける形)。前/後/目 は 二日+前 の区切りのまま表記を差し替える
                            // (ノードを立てると後ろの に+あった の つながりが切れ、みっかまえにあった→3日前似合った になった)
                            nativeWordDayAllowed = end == n
                                || (Self.multiClauseNativeWordDayMidSentenceTails.contains(nativeWordDay.tail)
                                    && Self.multiClauseNativeWordDayFollowerCharacters.contains(chars[end]))
                            nativeWordDayTailBonus = Self.multiClauseNativeWordDayTailBonus
                        } else {
                            nativeWordDayAllowed = end == n
                        }
                    }
                    for surface in nativeWordDayAllowed ? numeralCompoundCandidatesForLattice(for: segmentReading) : []
                    where surface != segmentReading {
                        add(surface, isDictWord: true, isCurated: false, isInflectionDerived: true)
                        suppliedNumeral = true
                        // 助数詞の無い 第+数 の X.14 の順の形への加点(下の numeric の段と同じ。4038)
                        if Self.isBareOrdinalNumeral(surface),
                            Self.startsWithArabicDigit(String(surface.dropFirst())) != numeralStyleForLattice.kanjiBeforeArabic {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                                += Self.multiClauseBareOrdinalNumeralStyleBonus
                        }
                        if nativeWordDayTailBonus > 0 {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0] += nativeWordDayTailBonus
                        }
                        if monthDay != nil {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0] += Self.multiClauseMonthNativeWordDayBonus
                        }
                    }
                    // 助数詞の無い数(にじゅうご→二十五。定義コメント参照。4218)
                    // 後ろに助数詞・単位が続く位置(にじゅうご+にち)には立てない: 二十五→日 の組が LM にあって、1 語の 25日 を抜いた
                    // (にじゅうごにちがよていび が 二十五日が予定日。X.14 の順が崩れる)
                    if let bareNumeral = Self.bareKanaNumeralKanji(for: segmentReading),
                        !(end < n && (1...min(Self.longNumeralSpanCounterMaxReadingCount, n - end)).contains { extra in
                            !numeralCompoundCandidatesForLattice(for: Self.spanString(chars, start..<(end + extra))).isEmpty
                        }) {
                        add(bareNumeral, isDictWord: true, isCurated: false, isInflectionDerived: true)
                        suppliedNumeral = true
                    }
                    let numeric = numericCounterCompoundCandidates(
                        for: segmentReading,
                        ajoutVocabulary: manualAjoutVocabulary,
                        initialAjoutVocabulary: initialAjoutVocabulary,
                        systemCandidateMode: systemCandidateMode,
                        limit: Self.multiClauseInflectionTopK
                    )
                    for surface in numeric.prefix(Self.multiClauseInflectionTopK)
                    where surface != segmentReading {
                        add(surface, isDictWord: true, isCurated: false, isInflectionDerived: true)
                        suppliedNumeral = true
                        // 助数詞の無い 第+数(第1/第一)は X.14 の順の形に加点し、辞書の 第一(6700)より前に。単文節の だいいち と
                        // 連文節の だいいちこうほ で先頭の表記が入れ替わって振動した(4038、ユーザ指定)
                        if Self.isBareOrdinalNumeral(surface),
                            Self.startsWithArabicDigit(String(surface.dropFirst())) != numeralStyleForLattice.kanjiBeforeArabic {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                                += Self.multiClauseBareOrdinalNumeralStyleBonus
                        }
                    }
                    if suppliedNumeral {
                        for entry in surfaces.prefix(surfaceCountBeforeNumeral)
                        where entry.isDictWord && !entry.isInflectionDerived
                            && entry.surface.contains(where: { Self.multiClauseKanjiNumeralCharacters.contains($0) })
                            && supplementalSystemDictionary.contains(reading: segmentReading, surface: entry.surface) {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + entry.surface, default: 0]
                                += Self.multiClauseRegisteredNumeralNameBonus
                        }
                        // 漢数字+重 で始まる辞書の語(二重奏/三重唱)も、同じ読みの 数+助数詞(20層)より先に(定義コメント参照。4218)
                        for entry in surfaces.prefix(surfaceCountBeforeNumeral)
                        where entry.isDictWord && !entry.isInflectionDerived && Self.startsWithKanjiNumeralFold(entry.surface) {
                            seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + entry.surface, default: 0]
                                += Self.multiClauseRegisteredNumeralNameBonus
                        }
                    }
                    // 数+助数詞(数問/数本)は 数+門 のような 1 字名詞への分割に負けやすい。単文節と同じく先頭にするため、
                    // 表の順で最初の 数+助数詞 ノードにボーナスを付ける(3274)
                    if segmentReading.startsWithLiteral("すう"),
                        let first = numeric.first(where: { $0.startsWithLiteral("数") }) {
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + first] = Self.multiClauseSuuCounterCompoundBonus
                    }
                    // curated の数量語(二つ/2つ)が両方あるとき、X.14 の順の表記に加点(定数コメント参照。3708)
                    let curatedNumeric = Self.curatedNumeralStylePairs(surfaces.filter { $0.isCurated }.map { $0.surface })
                    for surface in curatedNumeric
                    where Self.startsWithArabicDigit(surface) != numeralStyleForLattice.kanjiBeforeArabic {
                        seedOrderNounNodeBonuses[spanKeyByStart[start][end] + "-" + surface, default: 0]
                            += Self.multiClauseNumeralStyleCuratedBonus
                    }
                }

                // 確定済み数字の直後の文頭の助数詞(1+ぽんうれた→本売れた)。ぽん/ぼん/ぴき 等は辞書の読み(ほん/ひき)と違うので
                // 助数詞のノードが立たず、持ち上げ(2887)の対象が無かった(3720、ユーザ報告)
                if digitPrefixed, start == 0, let counterSurfaces = Self.digitBoostCounterSurfaces(for: segmentReading) {
                    // 本(ぽん)は読み跨ぎの unigram 借用が遮断されて割高になるので、派生と同じ定額で立てる
                    for surface in counterSurfaces where surface != segmentReading {
                        // 連濁形(本=ぽん)は連濁収穫として弾かれるので exemptDecorative で通す
                        add(surface, isDictWord: true, isCurated: false, exemptDecorative: true, isInflectionDerived: false,
                            wordCost: Self.multiClauseInflectionDerivedOOVCost)
                    }
                }
                // 数字の直後なら先頭に来るべき語(1+まんかい→万回、3+めいじょう→芽以上)も文頭に立てる(3804)。単文節の提示では
                // 前置されるが、連文節では 満開/名城 の 1 語が勝っていた(1満開を超える/3名城の子して)
                #if DEBUG
                // ワイン用語優先: 文の中でも上げる語は、供給の上限で切られていても格子に立てる(こうちゅうでの が 鋼+中+での。
                // 口中 は語コスト順の上限で落ちていて、値段の上限を掛ける相手が無かった。3810、ユーザ報告)
                if let wineSurfaces = wineTermPrioritySurfaces?[segmentReading] {
                    // 同じ位置から始まるもっと長い辞書語(受講者=じゅこうしゃ)の頭に当たる位置では上げない(樹高=じゅこう。
                    // じゅこうしゃもきっとまよわない が 樹高+軍鶏+きっと迷わない だった。3871、ユーザ報告)。じゅこうがたかい は上げる
                    if start + len < n, splitsLongerCommonDictionaryWord(headSurfaces: wineSurfaces) {
                        for surface in wineSurfaces {
                            wineCapExemptNodeKeys.insert("\(start)-\(end)-\(surface)")
                        }
                    } else {
                        for surface in wineSurfaces {
                            add(surface, isDictWord: true, isCurated: false, exemptDecorative: true, isInflectionDerived: false,
                                wordCost: WineTermPriority.inSentenceWordCostCap)
                        }
                    }
                }
                #endif
                if digitPrefixed, start == 0, let preferred = Self.digitContextPreferredSurfacesByReading[segmentReading] {
                    for surface in preferred where surface != segmentReading {
                        add(surface, isDictWord: true, isCurated: false, exemptDecorative: true, isInflectionDerived: false,
                            wordCost: Self.multiClauseInflectionDerivedOOVCost)
                    }
                }

                // (b4) 名詞化節(のが/のは 等)と説明の のね/のよ のかな単位ノードを常設する。
                //      辞書にレア名前(野賀 wc10000 等)だけがあると (c) の素通り補完が走らず、
                //      述語直後クランプの対象ノード自体が立たない(たくのがすき→宅のが好き)。
                if Self.multiClauseNominalizerSurfaces.contains(segmentReading)
                    || Self.multiClauseExplanatoryFinalSurfaces.contains(segmentReading)
                    // 口語終止クラスタ(かなー 等)も常設 — 辞書/wc に無い読みはノード自体が立たず、
                    // クランプ(4000)が適用できない(こんないろかなー→色香なー 対策)
                    || Self.multiClauseColloquialExplanatoryTailReadings.contains(segmentReading)
                    // 授受補助動詞(あげて/くれてる 等)も常設 — 基底LM順(挙げる5399<上げる<
                    // あげる)で b2 のかな供給が落ち、て形直後クランプの対象ノード自体が立たない
                    // (教えてあげて→教えて挙げて 対策。て/で 直後以外では素通りコストのまま)
                    || Self.isTeBenefactiveAuxiliaryReading(segmentReading)
                    // っぽい族(名詞接尾)も常設 — っ始まりのかなノードは辞書に無く
                    // 立たないため、赤+っぽく が組めず あ闊歩句 等の断片が最良化していた
                    // (あかっぽく 対策。2650)
                    || Self.multiClausePpoiFamilySurfaces.contains(segmentReading)
                    // 補助動詞 おる(〜ており/〜ております)も常設 — かな おり は辞書に無く、
                    // 折り/檻/オリ しかノードが立たないので減点しても受け皿がない(2877)
                    || Self.isOruAuxiliaryReading(segmentReading)
                    // 長音で終わる終助詞クラスタ(よねー/ねー/なー)も常設 — 辞書にカタカナ(ヨネー)だけがあると素通り補完が走らず、
                    // 嬉しい+よね+ー(長音 1 字は高額)になって 宇連+強いよ+ねー に負けていた(うれしいよねー/ほしいよねー。3768、ユーザ報告)
                    || (segmentReading.endsWithLiteral("ー") && Self.multiClauseFinalParticleReadings.contains(segmentReading))
                    // する の意向形 しよう も常設 — 辞書は 使用/仕様/試用 だけでかなのノードが立たず、しようか考える が
                    // し+ヨウ化+考える、しようかな が 使用かな になっていた(3800。後ろの か への加点と組で効く)
                    || (len == 3 && segmentReading.isLiteral("しよう")) {
                    add(segmentReading, isDictWord: false, isCurated: false)
                }

                // (b4c) カ変「来る」の活用形。活用供給順で 着る/衣る/著る(一段)の後に回り
                //      来た/来て 等が topK から漏れて連文節に載らず、食べに来た鳥→食べに北鳥 等の
                //      名詞化(北)に負ける。来〜 を明示ノードで供給(北 とは競合させ LM に委ねる)。
                if let kuruSurface = Self.multiClauseKuruFormSurfaces[segmentReading] {
                    add(kuruSurface, isDictWord: true, isCurated: false, isInflectionDerived: true)
                }

                // (b4d) 入力の終わりの 格助詞+上一段の裸の連用形(目を閉じ/光を浴び/彼を信じ/要求に応じ。4017、ユーザ報告: とじ に 閉じ が出ない)。
                //      〜を閉じて/〜を信じる を打っている途中の形。語幹の読みに名詞(綴じ/阿鼻/神事/王子)があると一段の連用形を
                //      供給しない決まり(vowelStemContinuativeNounBaseReadings)のため、目を綴じ/光を阿毘/彼を神事 だった。
                //      入力の終わりで、直前が格助詞のときだけ、最もよく使う動詞の語幹を活用派生として足す(文の途中は今までどおり)
                if end == n, start > 0, len >= 2, len <= 4,
                    let tail = segmentReading.last, Self.upperIchidanStemTailCharacters.contains(tail),
                    !Self.upperIchidanBareContinuativeMultiClauseExcludedReadings.contains(segmentReading),
                    Self.multiClauseCaseParticleSurfaces.contains(String(chars[start - 1])),
                    let stem = upperIchidanBareContinuatives(for: segmentReading).first {
                    add(stem, isDictWord: true, isCurated: false, isInflectionDerived: true)
                }
                // (b4d'') 入力の終わりで、連語の表(ドア+を+閉める)が指す一段の語幹(閉め)を足す。しめ は辞書語(締め/〆)が
                //      あるので一段の連用形を作らない決まり(vowelStemContinuativeNounBaseReadings のコメント)で、ドアをしめ が
                //      ドアを染め だった(小説の検査 その9、4137)。表の頭が読み+る の一段動詞の語幹のときだけ
                if end == n, len >= 2, let heads = collocationPreferredVerbSurfacePrefixesByStart[start] {
                    let baseReading = segmentReading + "る"
                    let classMap = inflectionMetadata(for: baseReading).classMap
                    for head in heads where classMap[head + "る"] == InflectionClass.vowelStem {
                        add(head, isDictWord: true, isCurated: false, isInflectionDerived: true)
                    }
                }
                // (b4d') 同じ条件の五段の裸の連用形(その点を除き/手間を省き。4137、ユーザ報告: そのてんをのぞき に 除き が出ない)
                if end == n, start > 0, len >= 2, len <= 4,
                    !Self.upperIchidanBareContinuativeMultiClauseExcludedReadings.contains(segmentReading),
                    Self.multiClauseCaseParticleSurfaces.contains(String(chars[start - 1])),
                    let form = godanBareContinuatives(for: segmentReading).first,
                    !nodesStartingAt[start].contains(where: { nodes[$0].end == end && nodes[$0].surface == form }) {
                    add(form, isDictWord: true, isCurated: false, isInflectionDerived: true)
                }

                // (b5) 連用形+に(目的: 食べに来る/飲みに行く)ノード。動詞の連用形は活用
                //      エンジンの終点でないため 食べ 単独ノードが立たず、たべにきたとり→た部に…
                //      のような断片合成に落ちる。連用形+に を1単位で供給する(食べに/飲みに)。
                //      名詞+に(机に 等)は連用形が導出できず空になるので誤爆しない。
                //      直前の span が漢字地名(堺市/上尾市)なら立てない: 稀な動詞の派生(境す→境しに、定額 7200)が
                //      収穫コストの市名+に を常に下回る(さかいしにある→境しにある。ユーザ報告 2886)
                if len >= 3, segmentReading.endsWithLiteral("に"),
                    !nodesStartingAt[start].contains(where: {
                        nodes[$0].end == end - 1 && nodes[$0].isDictWord && !nodes[$0].isInflectionDerived
                            && Self.isKanjiPlaceNameSurface(nodes[$0].surface)
                    }) {
                    let continuativeReading = String(segmentReading.dropLast())
                    let continuativeNi = verbContinuativePlusSuffixCandidates(
                        continuativeReading: continuativeReading,
                        trailingSuffix: "に",
                        ajoutVocabulary: manualAjoutVocabulary,
                        initialAjoutVocabulary: initialAjoutVocabulary,
                        systemCandidateMode: systemCandidateMode
                    )
                    // 同じ読みの名詞(海)が連用形(生み)より十分安く、LM に 連用形→に の実績が無いなら立てない(定数コメント参照。3723)
                    let competingNounSurfaces: [String] = continuativeNi.isEmpty ? [] : nodesStartingAt[start].compactMap {
                        let node = nodes[$0]
                        return node.end == end - 1 && node.isDictWord && !node.isInflectionDerived && !node.isKanaIdentity ? node.surface : nil
                    }
                    let competingNounUnigrams = competingNounSurfaces.isEmpty ? [:]
                        : store.wordLMUnigramCosts(for: competingNounSurfaces + continuativeNi.prefix(Self.multiClauseInflectionTopK).map { String($0.dropLast()) })
                    let cheapestCompetingNoun = competingNounSurfaces.compactMap { competingNounUnigrams[$0] }.min()
                    // 文頭の と+連用形 が、よく使う漢字の名詞(都会)と同じ読みなら立てない(定数コメント参照。4239)
                    var sentenceInitialToSwallowsNoun = false
                    if start == 1, chars[0] == "と", !continuativeNi.isEmpty {
                        let nounSurfaces: [String] = nodesStartingAt[0].compactMap {
                            let node = nodes[$0]
                            return node.end == end - 1 && node.isDictWord && !node.isInflectionDerived && !node.isKanaIdentity
                                && containsKanji(node.surface) ? node.surface : nil
                        }
                        if !nounSurfaces.isEmpty {
                            sentenceInitialToSwallowsNoun = store.wordLMUnigramCosts(for: nounSurfaces).values
                                .contains { $0 <= Self.multiClauseSentenceInitialToNounMaxUnigram }
                        }
                    }
                    for surface in continuativeNi.prefix(Self.multiClauseInflectionTopK)
                    where surface != segmentReading && !sentenceInitialToSwallowsNoun {
                        if let cheapestCompetingNoun {
                            let stem = String(surface.dropLast())
                            if store.wordLMBigramCost(prev: stem, cur: "に") == nil,
                                cheapestCompetingNoun + Self.multiClauseContinuativeNiUnattestedNounMargin <= (competingNounUnigrams[stem] ?? Int.max) {
                                continue
                            }
                        }
                        add(surface, isDictWord: true, isCurated: false, isInflectionDerived: true)
                        continuativeNiNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                    }
                }

                // (b5b) 連用形+副助詞(呼びさえ/読みすら/書きこそ)。(b5) と同じ供給で末尾だけ副助詞(定数コメント参照。2894)
                if len >= 4, let focus = Self.multiClauseContinuativeFocusParticles.first(where: { segmentReading.hasSuffix($0) }) {
                    let continuativeReading = String(segmentReading.dropLast(focus.count))
                    let continuativeFocus = verbContinuativePlusSuffixCandidates(
                        continuativeReading: continuativeReading,
                        trailingSuffix: focus,
                        ajoutVocabulary: manualAjoutVocabulary,
                        initialAjoutVocabulary: initialAjoutVocabulary,
                        systemCandidateMode: systemCandidateMode
                    )
                    // 連用形が言語モデルに無い動詞では作らない(4269、ユーザ報告)。りょうりさえできない が 料りさえできない だった:
                    // 古い動詞 料る(りょうる)の連用形 料り+さえ が 1 語で立ち、料理+さえ(並びの記録が無い)に 112 だけ勝っていた。
                    // 呼び/読み/書き は言語モデルにある
                    let focusSurfaces = continuativeFocus.prefix(Self.multiClauseInflectionTopK).filter { $0 != segmentReading }
                    let attestedContinuatives = focusSurfaces.isEmpty
                        ? [:] : store.wordLMUnigramCosts(for: focusSurfaces.map { String($0.dropLast(focus.count)) })
                    for surface in focusSurfaces where attestedContinuatives[String(surface.dropLast(focus.count))] != nil {
                        add(surface, isDictWord: true, isCurated: false, isInflectionDerived: true)
                        continuativeFocusNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                    }
                }

                // (b5c) サ変名詞の連用中止形(東部に位置し、土壌を有し)。活用ルール表は接続込みの形
                //       (位置して/位置します)しか持たず、連用形単独のノードが立たないため、
                //       位置(4366)+し の分割が組めず 人名 1 ノードの 一志(6685)に負けていた
                //       (2878、抜き取り検査 40 件)。同じ start の 1 字短いスパン(=名詞)の
                //       ノードから作るので、サ変名詞の読みが 2 字以上のときだけ立つ
                //       (1 字の 化(か)から 化し を作ると 本を貸した→本を化した になる)
                // 同じ span に 〜市 の辞書語(甲州市/広州市)があるときは立てない: 派生 OOV 定額(7200)が
                // 収穫コストの市名(甲州市 7489)を常に下回り、山梨県甲州市→山梨県講習し になる
                // (2884、抜き取り検査)。位置し/有し/瓶詰めし の span に市名は無いので無傷
                // ただし直前が を なら目的語+動詞なので市名があっても立てる(これをこうしし が これを合志市 だった。4061、ユーザ指定)
                let followsObjectParticle = start > 0 && chars[start - 1] == "を"
                if len >= 3, segmentReading.endsWithLiteral("し"),
                    followsObjectParticle
                        || !surfaces.contains(where: { $0.isDictWord && !$0.isInflectionDerived && $0.surface.endsWithLiteral("市") }) {
                    let nounReading = Self.spanString(chars, start..<(end - 1))
                    let dictionaryFormReading = nounReading + "する"
                    // 辞書形 〜する が misc/追加語彙で明示登録されているか(有する/瓶詰めする)。
                    // 〜する 経由の判定は 1 字の語幹(産する→産し、Sudachi 由来)だと
                    // 根路銘さんしか→根路銘産しか のように敬称+接続助詞を食うので、明示登録に限る
                    func isRegisteredSuruForm(_ stem: String) -> Bool {
                        (initialAjoutVocabulary[dictionaryFormReading]?.contains(stem + "する") ?? false)
                            || (manualAjoutVocabulary[dictionaryFormReading]?.contains(stem + "する") ?? false)
                    }
                    for index in nodesStartingAt[start] where nodes[index].end == end - 1 {
                        let noun = nodes[index]
                        guard noun.isDictWord, noun.surface != noun.reading else { continue }
                        // 名詞読みにクラスが付いていれば従来どおり。misc.plist の pos 付き登録は
                        // 辞書形の読みでクラスが付くので 〜する 側も見る(瓶詰めし。2879)
                        let viaNoun = store.isSuruNoun(reading: noun.reading, candidate: noun.surface)
                        let viaDictionaryForm = store.isSuruNoun(reading: dictionaryFormReading, candidate: noun.surface + "する")
                            && (noun.surface.count >= 2 || isRegisteredSuruForm(noun.surface))
                        guard viaNoun || viaDictionaryForm else { continue }
                        add(noun.surface + "し", isDictWord: true, isCurated: false, isInflectionDerived: true)
                    }
                    // 名詞ノードが無い語(有=ゆう は単独では立たない)は辞書形 〜する の登録から直接引く。
                    // add は同一表層を dedupe するので上と重なっても二重にはならない
                    for stem in store.suruVerbStems(dictionaryFormReading: dictionaryFormReading)
                    where stem != nounReading {
                        guard stem.count >= 2 || isRegisteredSuruForm(stem) else { continue }
                        add(stem + "し", isDictWord: true, isCurated: false, isInflectionDerived: true)
                    }
                }

                // (c) word_costs にも無ければかな素通り(最後の手段)。ローンワード的読みはカタカナ表記。
                //     ※以前は candidates() で補完していたが、多字 span に dictUnknown 一律コストの
                //       blob(例: てんきです→天気です)を作り、正しい細分割(天気+です)を大域的に
                //       上回って DP を歪めていた(はいい→配意 等)。活用形は (b2) の活用エンジン
                //       供給(限定的・8700)で拾う。
                // 擬態語の 〜っと(ぐっと/ふらっと)は、辞書に ぐっ+と と切り離して載っていて かな のノードが無い。カタカナの語(グット/フラット)
                // しか立たないので、かな を足す(定数コメント参照。4111)
                if len >= 3, len <= 5, chars[end - 1] == "と", chars[end - 2] == "っ",
                    Self.multiClauseOnomatopoeicTtoAdverbReadings.contains(segmentReading),
                    !surfaces.contains(where: { $0.surface == segmentReading }) {
                    add(segmentReading, isDictWord: true, isCurated: false)
                }
                // 文の終わりの動詞の連用形(枯れ葉を踏み/腰を浮かし/恋人を捨て。中止法で終わる断片)。格助詞 を/に の直後で、
                // 入力の終わりまでの区間だけ、読み+ます の活用から ます を外した形を足す(定数コメント参照。4120)
                if end == n, start >= 2, len >= 2, len <= 4, chars[start - 1] == "を" || chars[start - 1] == "に",
                    let last = chars[end - 1] as Character?, Self.iVowelKanaBeforeRu.contains(last) || Self.eVowelKanaBeforeRu.contains(last),
                    // 辞書に かな の語や送り仮名の付いた語(入り/下り/おり/またがり)が既にある区間は足さない(這入り/跨がり が先頭に来た)
                    !surfaces.contains(where: { $0.isDictWord && !$0.isInflectionDerived && ($0.wordCost ?? Int.max) < Self.multiClauseSentenceFinalContinuativeBlockingWordCost
                        && ($0.surface == segmentReading
                        || ($0.surface.last == last && containsKanji($0.surface))) }) {
                    let polite = inflectionCandidates(
                        for: segmentReading + "ます",
                        ajoutVocabulary: manualAjoutVocabulary,
                        initialAjoutVocabulary: initialAjoutVocabulary,
                        systemCandidateMode: systemCandidateMode,
                        limit: Self.multiClauseSentenceFinalContinuativeTopK,
                        excludingLearnedClausePhraseBases: true
                    )
                    // 漢字の数が同じなら送り仮名の多い形(押し込み/振り向き)を先に(活用の候補は 押込み/振向き が先に来ることがある)。
                    // 漢字の少ない形(押しこみ)は後ろ
                    func kanjiCount(_ s: String) -> Int { s.filter { containsKanji(String($0)) }.count }
                    for form in polite.enumerated().sorted(by: {
                        (kanjiCount($0.element), $0.element.count, -$0.offset) > (kanjiCount($1.element), $1.element.count, -$1.offset)
                    }).map(\.element)
                    where form.endsWithLiteral("ます") {
                        let stem = String(form.dropLast(2))
                        if stem.count >= 2, containsKanji(stem), !surfaces.contains(where: { $0.surface == stem }) {
                            add(stem, isDictWord: false, isCurated: false, isInflectionDerived: true)
                        }
                    }
                }
                // かなで打った時刻(はちじから/くじまで/あさのしちじ)。前後に時刻の手がかりがあるときだけ N時 のノードを足す(定数コメント参照。4118)
                if len >= 2, len <= 7, let hour = Self.multiClauseKanaHourSurfacesByReading[segmentReading],
                    !surfaces.contains(where: { $0.surface == hour }) {
                    let before = Self.spanString(chars, max(0, start - 5)..<start)
                    let after = Self.spanString(chars, end..<min(n, end + 9))
                    // 前の手がかりは語の切れ目から(による/だから/それから の よる/から に当てない。4121 のレビュー)。
                    // から は 時刻+から(10時から8時)の 2 つめだけ
                    let beforeCue = Self.multiClauseKanaHourBeforeCues.contains { cue in
                        guard before.hasSuffix(cue) else { return false }
                        if cue == "から" { return before.endsWithLiteral("じから") }
                        let head = before.dropLast(cue.count)
                        return head.isEmpty || start - cue.count == 0 || "のはがも、".contains(head.last!)
                    }
                    let afterCue = Self.multiClauseKanaHourAfterCues.contains { after.hasPrefix($0) }
                        // 予定の語(開始/終了/集合…)。直後が小さい ゃ/ゅ/ょ なら別の語(かいしゃ=会社、かいしゅう=回収)なので手がかりにしない(4240)
                        || Self.multiClauseKanaHourAfterEventCues.contains { cue in
                            guard after.hasPrefix(cue) else { return false }
                            return after.dropFirst(cue.count).first.map { !"ゃゅょ".contains($0) } ?? true
                        }
                        // に+移動・予定の動詞、数+分(4240)
                        || (!Self.multiClauseKanaHourNiVerbExcludedReadings.contains(segmentReading)
                            && Self.multiClauseKanaHourAfterNiVerbCues.contains { after.hasPrefix($0) })
                        || Self.startsWithKanaMinutes(after)
                        || (Int(hour.dropLast()) ?? 0) >= 13 && (after.isEmpty || Self.multiClauseKanaLateHourFollowers.contains { after.hasPrefix($0) })
                        || (beforeCue && (after.isEmpty || after.startsWithLiteral("に") || after.startsWithLiteral("の") || after.startsWithLiteral("は")))
                        || (after.startsWithLiteral("に") && !Self.multiClauseKanaHourCollidingReadings.contains(segmentReading))
                    if afterCue {
                        add(hour, isDictWord: true, isCurated: false)
                    }
                }
                // 名字+家(やまおかけ→山岡家)。定義は KanaKanjiConverter+FamilyHouse.swift(4253)
                if len >= 3, chars[end - 1] == "け", !Self.familyHouseYieldsFirst(segmentReading),
                    start == 0 || Self.familyHouseLeadingCharacters.contains(chars[start - 1]),
                    Self.familyHouseCanEnd(before: Self.spanString(chars, end..<min(n, end + 2))) {
                    for house in familyHouseSurfaces(for: segmentReading) where !surfaces.contains(where: { $0.surface == house }) {
                        add(house, isDictWord: true, isCurated: false)
                    }
                }
                // 擬態語+する の形(ぱっとしない/からっとした)は、活用で作った語が カタカナ+する(パットしない)だけになる。擬態語+する が
                // ふつうの形なので、かな に替える
                if len >= 5 {
                    for headLength in 3...5 where headLength < len
                        && chars[start + headLength - 1] == "と" && chars[start + headLength - 2] == "っ" {
                        let head = Self.spanString(chars, start..<(start + headLength))
                        guard Self.multiClauseOnomatopoeicTtoAdverbReadings.contains(head),
                            Self.isKanaSuruForm(Self.spanString(chars, (start + headLength)..<end)) else { continue }
                        let katakanaHead = Self.hiraganaToKatakana(head)
                        var rewritten: [(surface: String, isDictWord: Bool, isCurated: Bool, isInflectionDerived: Bool, wordCost: Int?, isDictionaryFormPredicate: Bool)] = []
                        for entry in surfaces {
                            var entry = entry
                            if entry.isInflectionDerived, entry.surface.hasPrefix(katakanaHead) {
                                entry.surface = head + entry.surface.dropFirst(katakanaHead.count)
                            }
                            if !rewritten.contains(where: { $0.surface == entry.surface }) {
                                rewritten.append(entry)
                            }
                        }
                        surfaces = rewritten
                    }
                }
                if surfaces.isEmpty {
                    let passthrough: String
                    if readingLooksLikeLoanword(segmentReading),
                        len <= Self.multiClauseSupplementMaxLen {
                        passthrough = Self.hiraganaToKatakana(segmentReading)
                    } else {
                        passthrough = segmentReading
                    }
                    add(passthrough, isDictWord: false, isCurated: false)
                }

                // 表(3774)の動詞位置で対抗として下げる区間か。当たった読みの接頭(かく/ついた)の長さまでに終わる区間に限る
                // (つい+た は 付いた の対抗。長い別の動詞 隠した(かくした)は 書く の対抗にしない)
                let objectVerbSpanIsRival = objectVerbCollocationRivalMaxEndByStart[start].map { end <= $0 } ?? false
                for (surface, isDictWord, isCurated, isInflectionDerived, wordCost, isDictionaryFormPredicate) in surfaces {
                    // 記号(ゆーろ→€、どん→₫、おんぷ→♪)は読みの一部のノードにしない。前後の語と組んで €だけ/฿は/♪だけ が
                    // 変種に出ていた(ユーザ報告 2026-11-30)。読み全体の記号は単文節の候補に残る。
                    // 読みに直接打った記号(、。・〜…。表層が読みと同じ)は外さない
                    if start > 0 || end < n, surface != segmentReading, Self.isSymbolOnlySurface(surface) {
                        continue
                    }
                    // 連語の動詞側表層選好(虫がないてる→鳴いてる)。外側ループは start 昇順なので、
                    // 名詞区間の検出(連語キー登録)は動詞区間のノード生成より必ず先に済んでいる。
                    // かなの動詞の行(金がかかる/実がなる)は表記の頭も かな なので、辞書に無い かな の素通りにも当たる。辞書形(かかる)に
                    // 当たったのに その先まで続く素通り(かかるきせつ/なるころ)は動詞ではないので外す。外さないと 1 つの塊が安くなり、
                    // おかねがかかるきせつ が お金がかかるきせつ、りんごがなるころ が リンゴがなるころ になっていた(4244)
                    let passthroughExtendsPastDictionaryForm: Bool = {
                        guard surface == segmentReading, !isDictWord, !isInflectionDerived,
                            let form = objectVerbCollocationMatchedFormByStart[start], let last = form.last else { return false }
                        return end > start + form.count && "うくぐすつぬぶむる".contains(last)
                    }()
                    if !passthroughExtendsPastDictionaryForm,
                        let preferredVerbPrefixes = collocationPreferredVerbSurfacePrefixesByStart[start],
                        surfaceMatchesCollocationVerb(surface, start: start, prefixes: preferredVerbPrefixes) {
                        collocationPreferredVerbNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                    } else if surface == segmentReading,
                        let preferredVerbPrefixes = collocationPreferredVerbSurfacePrefixesByStart[start],
                        preferredVerbPrefixes.contains(where: { $0 == "有" || $0 == "在" }) {
                        // 存在の ある は かな が先(必要がある。ユーザ指定 3669)。表(3774)の 有/在 は 有る と 在る の選び分けなので、
                        // かな は対抗にせず同じ選好にして LM の順(あり 3422 < 有り 6316)に任せる。必要が有ります が先頭だった
                        collocationPreferredVerbNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                    } else if objectVerbSpanIsRival {
                        // 表(3774)の動詞位置で優先表記に当たらない同じ区間のノード(挙げる 対 上げる、得 対 解く)は下げる。
                        // 選好のクランプ(4000)だけでは bigram の安い対抗(を→挙げる 3528)に届かなかった
                        objectVerbCollocationRivalNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                    }
                    if isInflectionDerived, prenominalNoInflectionStarts.contains(start) {
                        collocationPreferredVerbNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                    }
                    if Self.isFlagEmojiSurface(surface) {
                        countryNameSpanKeys.insert(spanKeyByStart[start][end])
                        countryNameSpanEnds.insert(end)
                    }
                    let index = nodes.count
                    nodes.append(MultiClauseNode(
                        start: start,
                        end: end,
                        surface: surface,
                        reading: segmentReading,
                        isDictWord: isDictWord,
                        isCurated: isCurated,
                        isInflectionDerived: isInflectionDerived,
                        wordCost: wordCost,
                        isDictionaryFormPredicate: isDictionaryFormPredicate,
                        spanKey: spanKeyByStart[start][end]
                    ))
                    nodesEndingAt[end].append(index)
                    nodesStartingAt[start].append(index)
                }
            }
            // 1 区間の上限(12 字)を超える追加語彙は、その長さだけ別に引いて curated ノードに立てる(3505)。上限のままだと
            // アーリオ・オリオ・エ・ペペロンチーノ(15 字)は 1 ノードに立てず、断片の合成(アーリオ+おり+追え+ペペロンチーノ)が
            // 必ず最良になっていた(ユーザ報告)。読み全体なら 1 ノードが最良になり「単文節に任せる」で空を返す
            for len in curatedLongReadingLengths where start + len <= n {
                let end = start + len
                if !literalKatakanaRuns.isEmpty, (start..<end).contains(where: { literalKatakanaRunAt[$0] != nil }) {
                    continue
                }
                let segmentReading = Self.spanString(chars, start..<end)
                let suppressed = suppressedByReading[segmentReading]
                var seen = Set<String>()
                for surface in (initialAjoutVocabulary[segmentReading] ?? []) + (manualAjoutVocabulary[segmentReading] ?? [])
                    where seen.insert(surface).inserted && !(suppressed?.contains(surface) ?? false) {
                    let index = nodes.count
                    nodes.append(MultiClauseNode(
                        start: start,
                        end: end,
                        surface: surface,
                        reading: segmentReading,
                        isDictWord: true,
                        isCurated: true,
                        isInflectionDerived: false,
                        wordCost: nil,
                        isDictionaryFormPredicate: false,
                        spanKey: spanKeyByStart[start][end]
                    ))
                    nodesEndingAt[end].append(index)
                    nodesStartingAt[start].append(index)
                }
                // 補助語彙(vin 等)の長い語も辞書語として立てる(3696。バーディッシュ・ロートゴルト は 13 字で 1 ノードに
                // 立たず、バーディッシュ+ロート+ゴル+と+は になっていた)。追加語彙と違って床は付けない(語コストか辞書外の値段)。
                // カタカナ表層は (b) の辞書語と同じく「何でもカタカナ化抑止」から免除する
                let supplementalSurfaces = supplementalSystemDictionary.candidates(for: segmentReading)
                if !supplementalSurfaces.isEmpty {
                    let costMap = store.wordCosts(for: segmentReading)
                    for surface in supplementalSurfaces
                        where seen.insert(surface).inserted && !(suppressed?.contains(surface) ?? false) {
                        let index = nodes.count
                        nodes.append(MultiClauseNode(
                            start: start,
                            end: end,
                            surface: surface,
                            reading: segmentReading,
                            isDictWord: true,
                            isCurated: false,
                            isInflectionDerived: false,
                            wordCost: costMap[surface],
                            isDictionaryFormPredicate: false,
                            spanKey: spanKeyByStart[start][end]
                        ))
                        nodesEndingAt[end].append(index)
                        nodesStartingAt[start].append(index)
                        if Self.isKatakanaString(surface) {
                            supplementalKatakanaExemptNodeKeys.insert(spanKeyByStart[start][end] + "-" + surface)
                        }
                    }
                }
            }
            // 1 区間の上限(12 字)を超える数(さんびゃくろくじゅうごにち=13 字、せんきゅうひゃくはちじゅうねん=15 字)も 1 ノードに立てる(4218)。
            // 上限のままだと 三百+65日、線+きゅうひゃくはちじゅうねん になっていた。数詞の読みが先頭から 6 字以上続く位置だけ調べる
            if n - start > Self.multiClauseMaxSegmentReadingCount {
                let numeralPrefix = Self.numeralTokenPrefixLength(chars, from: start)
                let longest = min(n - start, numeralPrefix + Self.longNumeralSpanCounterMaxReadingCount)
                if numeralPrefix >= 6, longest > Self.multiClauseMaxSegmentReadingCount {
                    for len in (Self.multiClauseMaxSegmentReadingCount + 1)...longest {
                        let end = start + len
                        if !literalKatakanaRuns.isEmpty, (start..<end).contains(where: { literalKatakanaRunAt[$0] != nil }) {
                            continue
                        }
                        let segmentReading = Self.spanString(chars, start..<end)
                        let suppressed = suppressedByReading[segmentReading]
                        for surface in numeralCompoundCandidatesForLattice(for: segmentReading) + (Self.bareKanaNumeralKanji(for: segmentReading).map { [$0] } ?? [])
                        where !(suppressed?.contains(surface) ?? false) {
                            let index = nodes.count
                            nodes.append(MultiClauseNode(
                                start: start,
                                end: end,
                                surface: surface,
                                reading: segmentReading,
                                isDictWord: true,
                                isCurated: false,
                                isInflectionDerived: true,
                                wordCost: nil,
                                isDictionaryFormPredicate: false,
                                spanKey: spanKeyByStart[start][end]
                            ))
                            nodesEndingAt[end].append(index)
                            nodesStartingAt[start].append(index)
                        }
                    }
                }
            }
        }

        // 連語の橋渡し助詞の頭固定複製(定義コメント参照。2836): 表の頭(紙)がこの助詞(に)の直前に立ち、
        // 表の後段(印刷)が直後に立つときだけ、prev を頭に固定した複製ノードを足す。
        // 問題文の型(正解+は)・固有名の並び(Greco+や)の後ろに補助語彙の外来語が立つときも同じ複製を足す(3738)
        // 補助語彙(vin 等)の外来の固有名のノード(問題文の型・固有名の並びの加点の対象。3738)。表層がカタカナ/ラテン文字で、
        // 補助語彙にその読みで載っているもの。頭固定の複製は外来語ではないので false で足す
        var isSupplementalLoanwordNode: [Bool] = nodes.map {
            !$0.isKanaIdentity && Self.isLoanwordProperNounSurface($0.surface)
                && supplementalSystemDictionary.contains(reading: $0.reading, surface: $0.surface)
        }
        // 同じ区間に補助語彙の漢字の語(全麹=ぜんこうじ)があるとき、または問題文の型の頭からの個別の組(正解\tでんぷん)が
        // 同じ区間の兄弟にあるときは外す(正解はZenkoji仕込みです/正解はデンプンです になった。3738)
        for index in isSupplementalLoanwordNode.indices where isSupplementalLoanwordNode[index] {
            let node = nodes[index]
            let hasPreferredSibling = nodesStartingAt[node.start].contains { siblingIndex in
                let sibling = nodes[siblingIndex]
                guard siblingIndex != index, sibling.end == node.end else { return false }
                if !sibling.isKanaIdentity, containsKanji(sibling.surface),
                    supplementalSystemDictionary.contains(reading: sibling.reading, surface: sibling.surface) {
                    return true
                }
                return Self.multiClauseSupplementalFrameHeads.keys.contains {
                    Self.acrossParticleCollocationBonus(prevPrev: $0, surface: sibling.surface) != nil
                }
            }
            if hasPreferredSibling {
                isSupplementalLoanwordNode[index] = false
            }
        }
        do {
            let collocationHeads = Self.multiClauseAcrossNoCollocationHeads
            for particleIndex in nodes.indices {
                let particle = nodes[particleIndex]
                guard particle.start > 0, particle.surface == particle.reading else { continue }
                let isBridge = Self.multiClauseCollocationBridgeParticles.contains(particle.surface)
                let isPairParticle = Self.multiClauseSupplementalPairParticles.contains(particle.surface)
                let isFrameParticle = Self.multiClauseSupplementalFrameParticles.contains(particle.surface)
                // 日を指す語+か+日を指す語(今日か明日)の か も頭固定で複製する(か の最良の前ノードはかなの きょう や 糊塗し で、頭が見えなかった。3866)
                // から も同じ(明日から明後日まで。あしたからあさってまで が 明日から漁ってまで だった。3869、ユーザ指定)
                let isDayAlternativeParticle = (particle.surface.isLiteral("か") || particle.surface.isLiteral("から")) && particle.end < n
                    && nodesStartingAt[particle.end].contains { Self.multiClauseRelativeDayWords.contains(nodes[$0].surface) }
                guard isBridge || isPairParticle || isFrameParticle || isDayAlternativeParticle else { continue }
                let hasSupplementalTail = (isPairParticle || isFrameParticle) && particle.end < n
                    && nodesStartingAt[particle.end].contains { isSupplementalLoanwordNode[$0] }
                for headIndex in nodesEndingAt[particle.start] {
                    let head = nodes[headIndex].surface
                    let bindsCollocation = isBridge
                        && (collocationHeads.contains(head) || Self.acrossParticleSuffixEntries(prevPrev: head, particle: particle.surface) != nil)
                        && particle.end < n && nodesStartingAt[particle.end].contains { tailIndex in
                            Self.acrossParticleCollocationBonus(prevPrev: head, surface: nodes[tailIndex].surface, particle: particle.surface) != nil
                        }
                    let bindsSupplemental = hasSupplementalTail
                        && ((isPairParticle && isSupplementalLoanwordNode[headIndex])
                            || (Self.multiClauseSupplementalFrameHeads[head]?.particles.contains(particle.surface) ?? false))
                    let bindsDayAlternative = isDayAlternativeParticle && Self.multiClauseRelativeDayWords.contains(head)
                    guard bindsCollocation || bindsSupplemental || bindsDayAlternative else { continue }
                    var bound = particle
                    bound.boundHeadSurface = head
                    bound.boundHeadIsSupplementalLoanword = isSupplementalLoanwordNode[headIndex]
                    let index = nodes.count
                    nodes.append(bound)
                    isSupplementalLoanwordNode.append(false)
                    nodesEndingAt[particle.end].append(index)
                    nodesStartingAt[particle.start].append(index)
                }
            }
        }
        let supplementalLoanwordFlags = isSupplementalLoanwordNode
        let supplementalLoanwordNodeKeys = Set(nodes.indices.lazy.filter { supplementalLoanwordFlags[$0] }.map { nodes[$0].key })


        // --- 2. LM コスト(unigram/bigram)を一括ロード(sqlite アクセスを最小化) ---
        var unigramSurfaces = scratch.unigramSurfaces
        scratch.unigramSurfaces = []
        unigramSurfaces.removeAll(keepingCapacity: true)
        defer { scratch.unigramSurfaces = unigramSurfaces }
        unigramSurfaces.insert(Self.multiClauseBOSMarker)
        unigramSurfaces.insert(Self.multiClauseEOSMarker)
        if let contextWord {
            unigramSurfaces.insert(contextWord)
        }
        // 単独名詞判定の連接先(が/を/は/の/に/も)はラティスに無くても unigram を引いておく(addPair の門番を通すため。2841)
        for follower in Self.multiClauseStandaloneNounEvidenceFollowers {
            unigramSurfaces.insert(follower)
        }
        for node in nodes {
            unigramSurfaces.insert(node.surface)
            // 活用派生ノードの語幹トークン(通っ/追っ)も引く: 助詞が動詞の頭を食う分割の比較に使う(定数コメント参照)
            if node.isInflectionDerived, let stem = Self.stemHeadForBigramBorrow(of: node.surface) {
                unigramSurfaces.insert(stem)
            }
            // bigram 借用の補助動詞尾(auxTailForBigramBorrow)も引く(下の bigram 問い合わせの絞り込みに使う)
            if let auxTail = Self.auxTailForBigramBorrow(of: node) {
                unigramSurfaces.insert(auxTail)
            }
        }
        let unigramCosts = store.wordLMUnigramCosts(for: Array(unigramSurfaces))
        // 漢字/カタカナの辞書語(派生でない)が立っている読み。オノマトペ「〜っと」のかなクランプを、
        // デメリット(でめりっと)のような辞書語のある読みに掛けないため(2811)
        var readingsWithScriptedDictWord = Set<String>()
        for node in nodes where node.isDictWord && !node.isInflectionDerived && !node.isKanaIdentity {
            readingsWithScriptedDictWord.insert(node.reading)
        }

        // 「助詞 1 字+活用派生」の分割と同じ読み幅を 1 ノードで覆う活用派生(と+追って ↔ 通って)。
        // スパンごとに、語幹 unigram が最良のものを控える(定数コメント参照。2797)
        var mergedVerbStemCostBySpan: [String: Int] = [:]
        for node in nodes
        where node.isInflectionDerived && node.reading.count >= 3
            && Self.multiClauseParticleSwallowedVerbHeadParticles.contains(String(node.reading.first!)) {
            guard let stem = Self.stemHeadForBigramBorrow(of: node.surface), let uni = unigramCosts[stem] else { continue }
            let key = node.spanKey
            mergedVerbStemCostBySpan[key] = min(mergedVerbStemCostBySpan[key] ?? Int.max, uni)
        }
        Self.multiClausePhaseProbe?("供給")
        // 読み跨ぎ unigram 借用の遮断用(定数コメント参照)。旧形式 DB では空=機能オフ。
        let candidateMinWordCosts = store.candidateMinWordCosts(for: Array(unigramSurfaces))
        // 表層・読みの整数 ID 化(3052)。記号表(規則が参照する文字列)にあればその ID、無ければ変換内の一時 ID。
        // 遷移内の比較・集合照合・LM 引きはこの ID で行い、String の正規化つき比較/ハッシュを避ける
        var localSymbolIndex = scratch.localSymbolIndex
        scratch.localSymbolIndex = [:]
        localSymbolIndex.removeAll(keepingCapacity: true)
        defer { scratch.localSymbolIndex = localSymbolIndex }
        func symbolID(_ text: String) -> Int32 {
            if let id = MultiClauseSymbols.index[text] { return id }
            if let id = localSymbolIndex[text] { return id }
            let id = MultiClauseSymbols.count + Int32(localSymbolIndex.count)
            localSymbolIndex[text] = id
            return id
        }
        for index in nodes.indices {
            nodes[index].surfaceID = symbolID(nodes[index].surface)
            nodes[index].readingID = symbolID(nodes[index].reading)
            // seed 掲載か・表層の全読み最安 word_cost(遷移ごとに String 辞書を引いていた 5+4 か所ぶん。3053)
            nodes[index].isSeedListed = KanaKanjiSeedDictionary.seed[nodes[index].reading]?.contains(nodes[index].surface) ?? false
            nodes[index].minWordCost = candidateMinWordCosts[nodes[index].surface]
        }
        var unigramCostByID = scratch.unigramCostByID
        scratch.unigramCostByID = [:]
        unigramCostByID.removeAll(keepingCapacity: true)
        unigramCostByID.reserveCapacity(unigramCosts.count)
        defer { scratch.unigramCostByID = unigramCostByID }
        for (surface, cost) in unigramCosts {
            unigramCostByID[symbolID(surface)] = cost
        }
        // 直前のラテン文字の語(Mac/iPad)。LM にある語だけ。文頭の遷移の bigram をこの語から引く(文頭の扱いのほかの規則はそのまま)
        let contextWordID: Int32? = contextWord.map(symbolID).flatMap { unigramCostByID[$0] != nil ? $0 : nil }

        // 旧字体(氣持/會社/變更 等)のノード抑制(2987、単文節側と同基準)。同じスパンに
        // 新字体版のノードが立っているときだけ落とす。新字体版が無い固有名詞(國場組/守禮門/
        // 和氣あず未、魚香肉絲 等)は残る。curated(追加語彙/misc/補助語彙)と seed は対象外
        do {
            var spanSurfaces: [String: Set<String>] = [:]
            for node in nodes {
                spanSurfaces[node.spanKey, default: []].insert(node.surface)
            }
            var personNameKindsCache: [String: [String: String]] = [:]
            let variantCategories = withStateLock { scriptVariantSuppressionCategories }
            for node in nodes where !node.isCurated && !variantCategories.isEmpty {
                guard let modern = KanaKanjiConverter.standardizedScriptVariantSurface(
                        node.surface,
                        categories: variantCategories
                    ),
                    modern != node.surface,
                    spanSurfaces[node.spanKey]?.contains(modern) == true,
                    !(KanaKanjiSeedDictionary.seed[node.reading]?.contains(node.surface) ?? false) else {
                    continue
                }
                // 人名(Sudachi の姓/名)の旧字体表記は残す(小野澤/千惠/眞子。辞書全体で
                // 抑制対象 6868 組のうち 5661 組が人名。ユーザ指定 2991)
                if personNameKindsCache[node.reading] == nil {
                    personNameKindsCache[node.reading] = store.personNameKinds(for: node.reading)
                }
                if personNameKindsCache[node.reading]?[node.surface] != nil {
                    continue
                }
                scriptVariantSuppressedNodeKeys.insert(node.key)
            }
        }

        // カタカナ強調表記/交ぜ書きのモード適用(供給後の一括分類。単文節側と同じ述語)。
        // curated(ユーザ明示)は対象外。外来語(パン 等)は「カタカナ側が unigram 優位」で保護。
        // suppress は +100000(事実上不採用)、demote は +6000(後方)を transitionCost で加える。
        if katakanaEmphasisCandidateMode != .normal || mixedScriptCandidateMode != .normal {
            // LM未収録カタカナの「代替が存在する限り強調」判定(単文節側と同義)用: 同スパンに
            // 漢字ノード(辞書/活用派生。成った 等)が居るか。代替ゼロの外来語(サジェスチョン=
            // 辞書唯一・LM未収録)まで抑制すると、LM実在の断片(さ+ジェス+チョン)がジャンク
            // 最良になるため、そこだけ保護する。
            var spanHasKanjiSurface = Set<String>()
            // 同スパンの「漢字を含む表層」の unigram 最小値。カタカナ側が LM 収録のときの
            // 外来語保護をこれと比べる(単文節側と同基準。2987、ユーザ報告 きもち)。
            // 以前はかな識別の unigram だけが比較対象で、キモチ(7489)は きもち(7995)より
            // 安いため保護され、標準表記の 気持ち(5798)が比較から漏れていた
            var spanBestKanjiUnigram: [String: Int] = [:]
            for node in nodes where containsKanji(node.surface) {
                spanHasKanjiSurface.insert(node.spanKey)
                // 別読みからの借用(でま→手間: この読みでの wc9327 に対し全読み最小 6955)は
                // 比較対象にしない。入れると デマ(wc2137 の正規語)が強調扱いで消える
                // (でまがひろまる→手間が広まる)。気持ち は きもち が主読み(差 0)なので残る
                if let wordCost = node.wordCost,
                    let minWordCost = candidateMinWordCosts[node.surface],
                    wordCost - minWordCost >= Self.multiClauseKatakanaAlternativeCrossReadingGap {
                    continue
                }
                if let uni = unigramCosts[node.surface] {
                    let key = node.spanKey
                    if let current = spanBestKanjiUnigram[key] {
                        spanBestKanjiUnigram[key] = min(current, uni)
                    } else {
                        spanBestKanjiUnigram[key] = uni
                    }
                }
            }
            for node in nodes where !node.isCurated {
                let key = node.key
                if katakanaEmphasisCandidateMode != .normal,
                    !node.isKanaIdentity,
                    let hira = KanaKanjiConverter.hiraganizedKanaOnlySurface(node.surface),
                    hira == node.reading,
                    !(KanaKanjiSeedDictionary.seed[node.reading]?.contains(node.surface) ?? false),
                    !(KanaKanjiSeedDictionary.exactReadingOnlySeed[node.reading]?.contains(node.surface) ?? false),
                    !Self.multiClauseKatakanaGivenNames.contains(node.surface),
                    !Self.multiClauseKatakanaPlaceNamesNotEmphasis.contains(node.surface),
                    !KanaKanjiConverter.katakanaRunsAreSeedProtected(node.surface) {
                    let kataUni = unigramCosts[node.surface]
                    let altUni = [unigramCosts[node.reading], spanBestKanjiUnigram[node.spanKey]]
                        .compactMap { $0 }
                        .min()
                    let isEmphasis: Bool
                    if let kataUni {
                        isEmphasis = (altUni != nil && altUni! < kataUni)
                    } else {
                        isEmphasis = altUni != nil
                            || spanHasKanjiSurface.contains(node.spanKey)
                    }
                    // 地名の表にあるカタカナ(バンコク/カイロ)の直後が じん(人)のときは強調表記とみなさない(定数コメント参照。4238)。
                    // 同じ読みに漢字の地名があるもの(ペキン=北京/シャンハイ=上海)は抑制のまま(北京人 が ペキン人 になる)
                    if isEmphasis, node.surface.count >= 2, node.end + 1 < chars.count, chars[node.end] == "じ", chars[node.end + 1] == "ん" {
                        let placeKinds = store.placeNameKinds(for: node.reading)
                        if placeKinds[node.surface] != nil, !placeKinds.keys.contains(where: { containsKanji($0) }) {
                            continue
                        }
                    }
                    if isEmphasis {
                        // 国名のカタカナ(チリ)が同じ読みの語(地理)と僅差で負けているだけなら、消さずに後ろへ送るだけにする。
                        // 国名を や で並べる形(タイやチリ/チリやペルー)では、この減点を打ち消す(定数コメント参照。3762)
                        // 3776 から後ろへ送るのもやめた(チリの気候/チリ最大の産地/正解はチリです が 塵/地理 で、確認表の [直す] が 47 行)。
                        // 塵が積もる/地理に詳しい のような一般の言い回しは、読みの手掛かりの差し替え(homophone_rewrites.tsv)で守る
                        if isKatakanaCountryNameNearTie(reading: node.reading, surface: node.surface, katakanaUnigram: kataUni, alternativeUnigram: altUni) {
                            // 強調表記とみなさない
                        } else if katakanaEmphasisCandidateMode == .suppress {
                            scriptVariantSuppressedNodeKeys.insert(key)
                        } else {
                            scriptVariantDemotedNodeKeys.insert(key)
                        }
                        continue
                    }
                }
                // 星座の標準和名(さそり座/おおぐま座)は かな+座 が正書で交ぜ書きではない(定数コメント参照。2895)
                if mixedScriptCandidateMode != .normal,
                    !node.isInflectionDerived,
                    Self.multiClauseConstellationStandardSurfacesByReading[node.reading] != node.surface,
                    let kanjiPart = KanaKanjiConverter.mixedScriptKanjiPart(node.surface, reading: node.reading) {
                    let sameReadingCosts = store.wordCosts(for: node.reading)
                    let fullKanjiExists = sameReadingCosts.keys.contains { full in
                        full != node.surface
                            && KanaKanjiConverter.isAllKanjiSurface(full)
                            && unigramCosts[full] != nil
                            && kanjiPart.count < full.count
                            && KanaKanjiConverter.isSubsequence(kanjiPart, of: full)
                    }
                    if fullKanjiExists {
                        if mixedScriptCandidateMode == .suppress {
                            scriptVariantSuppressedNodeKeys.insert(key)
                        } else {
                            scriptVariantDemotedNodeKeys.insert(key)
                        }
                    }
                }
            }
        }

        var bigramPairs = scratch.bigramPairs
        scratch.bigramPairs = []
        bigramPairs.removeAll(keepingCapacity: true)
        var seenPairs = scratch.seenPairs
        scratch.seenPairs = []
        seenPairs.removeAll(keepingCapacity: true)
        defer {
            scratch.bigramPairs = bigramPairs
            scratch.seenPairs = seenPairs
        }
        // LM の bigram は両トークンが unigram 表に在るものしか無い(word_lm_bigram の prev/cur 全 1,096,380 件を
        // 照合、例外 0 件。2805)。どちらかが unigram 未収録(派生 OOV/かな素通り/収穫語)なら sqlite を引かずに
        // 未観測扱いにする。結果は不変で、連文節の bigram 問い合わせ(処理時間の約 2 割)を大きく減らす
        // 対の重複除去と unigram 有無は ID で(文字列連結+ハッシュを対ごとに払っていた。3053)
        func addPair(_ prev: String, _ cur: String, _ prevID: Int32, _ curID: Int32) {
            guard unigramCostByID[prevID] != nil, unigramCostByID[curID] != nil else {
                return
            }
            if seenPairs.insert(MultiClauseSymbols.pairKey(prevID, curID)).inserted {
                bigramPairs.append((prev, cur))
            }
        }
        for idx in nodesStartingAt[0] {
            addPair(Self.multiClauseBOSMarker, nodes[idx].surface, SID.BOS, nodes[idx].surfaceID)
            if let contextWord, let contextWordID {
                addPair(contextWord, nodes[idx].surface, contextWordID, nodes[idx].surfaceID)
            }
        }
        if n >= 1 {
            for boundary in 1..<n {
                for prevIdx in nodesEndingAt[boundary] {
                    let prevNode = nodes[prevIdx]
                    let auxTail = Self.auxTailForBigramBorrow(of: prevNode)
                    let auxTailID = auxTail.map(symbolID)
                    for curIdx in nodesStartingAt[boundary] {
                        let curNode = nodes[curIdx]
                        addPair(prevNode.surface, curNode.surface, prevNode.surfaceID, curNode.surfaceID)
                        if let auxTail, let auxTailID {
                            addPair(auxTail, curNode.surface, auxTailID, curNode.surfaceID)
                        }
                        // 派生ノードの入口 bigram は語幹トークンでも引く(定義コメント参照)
                        if curNode.isInflectionDerived,
                            let stemHead = Self.stemHeadForBigramBorrow(of: curNode.surface) {
                            let stemHeadID = symbolID(stemHead)
                            addPair(prevNode.surface, stemHead, prevNode.surfaceID, stemHeadID)
                            if let auxTail, let auxTailID {
                                addPair(auxTail, stemHead, auxTailID, stemHeadID)
                            }
                        }
                    }
                }
            }
        }
        for idx in nodesEndingAt[n] {
            addPair(nodes[idx].surface, Self.multiClauseEOSMarker, nodes[idx].surfaceID, SID.EOS)
            if let auxTail = Self.auxTailForBigramBorrow(of: nodes[idx]) {
                addPair(auxTail, Self.multiClauseEOSMarker, symbolID(auxTail), SID.EOS)
            }
        }
        // 単独名詞になれない 1 字漢字の LM 側判定(定数コメント参照。2841): LM 収録の 1 字漢字辞書語について
        // 格助詞/の/文末への連接を引く(1 字あたり 7 対、ラティス内の該当ノードは十数個)
        let standaloneKanjiProbeSurfaces: Set<String> = Set(nodes.compactMap { node -> String? in
            guard node.surface.count == 1, node.isDictWord, !node.isInflectionDerived, !node.isCurated,
                !node.isKanaIdentity, KanaKanjiConverter.isAllKanjiSurface(node.surface),
                unigramCosts[node.surface] != nil else {
                return nil
            }
            return node.surface
        })
        for surface in standaloneKanjiProbeSurfaces {
            let surfaceID = symbolID(surface)
            for follower in Self.multiClauseStandaloneNounEvidenceFollowers {
                addPair(surface, follower, surfaceID, symbolID(follower))
            }
        }
        // 一括引きは入力順の配列で受け、ID 対の表を直接組む。文字列鍵の表(遷移内に残る String 参照用)は
        // 当たった対だけ作る(以前は全対で "prev\tcur" を store 側と合わせて 2 回組んでいた。3096)
        // の を挟む複合の実績(3328。定数コメント参照): 頭(の の直前)→尾(の の直後)の bigram も引く
        var crossNoCompoundCandidatePairs: [(head: Int32, tail: Int32)] = []
        for particleIndex in nodes.indices {
            let particle = nodes[particleIndex]
            guard particle.start > 0, particle.end < n,
                particle.surfaceID == SID.の, particle.readingID == SID.の else { continue }
            for headIndex in nodesEndingAt[particle.start] {
                let head = nodes[headIndex]
                guard head.surface.count >= 2, !head.isKanaIdentity,
                    Self.isKanjiOnlyString(head.surface) || Self.isKatakanaString(head.surface) else { continue }
                for tailIndex in nodesStartingAt[particle.end] {
                    let tail = nodes[tailIndex]
                    guard tail.surface.count >= 2, Self.isKanjiOnlyString(tail.surface) else { continue }
                    addPair(head.surface, tail.surface, head.surfaceID, tail.surfaceID)
                    crossNoCompoundCandidatePairs.append((head.surfaceID, tail.surfaceID))
                }
            }
        }
        let alignedBigramCosts = store.wordLMBigramCostsAligned(for: bigramPairs)
        var bigramCostByIDPair = scratch.bigramCostByIDPair
        scratch.bigramCostByIDPair = [:]
        bigramCostByIDPair.removeAll(keepingCapacity: true)
        var bigramCostsBuilt = scratch.bigramCosts
        scratch.bigramCosts = [:]
        bigramCostsBuilt.removeAll(keepingCapacity: true)
        defer { scratch.bigramCostByIDPair = bigramCostByIDPair }
        for (index, pair) in bigramPairs.enumerated() {
            guard let cost = alignedBigramCosts[index] else { continue }
            bigramCostByIDPair[MultiClauseSymbols.pairKey(symbolID(pair.0), symbolID(pair.1))] = cost
            bigramCostsBuilt[pair.0 + "\t" + pair.1] = cost
        }
        let bigramCosts = bigramCostsBuilt
        // 頭→尾 の複合が LM で強く観測される組(東京→支店 3080)。DP と変種で の の後の尾に加点する(3328)
        var crossNoCompoundPairs = Set<UInt64>()
        for pair in crossNoCompoundCandidatePairs {
            let key = MultiClauseSymbols.pairKey(pair.head, pair.tail)
            if let cost = bigramCostByIDPair[key], cost <= Self.multiClauseCrossNoCompoundMaxBigramCost {
                crossNoCompoundPairs.insert(key)
            }
        }
        defer { scratch.bigramCosts = bigramCosts }
        let weakStandaloneKanjiSurfaces: Set<String> = standaloneKanjiProbeSurfaces.filter { surface in
            let surfaceID = symbolID(surface)
            let evidence = Self.multiClauseStandaloneNounEvidenceFollowers.reduce(0) { count, follower in
                count + (bigramCostByIDPair[MultiClauseSymbols.pairKey(surfaceID, symbolID(follower))] != nil ? 1 : 0)
            }
            return evidence < Self.multiClauseStandaloneNounMinEvidence
                && !Self.multiClauseNounHomophoneOfDictionaryFormVerbSurfaces.contains(surface)
        }
        #if DEBUG
        if Self.multiClauseTraceEnabled {
            print("MULTITRACE weakStandaloneKanji probe=\(standaloneKanjiProbeSurfaces.sorted()) weak=\(weakStandaloneKanjiSurfaces.sorted())")
        }
        #endif
        // 補助語彙(ryukyu/vin 等)の語は、同じ区間の候補がどれも LM に無いとき連文節でも先に立てる(3336、定数コメント参照)。
        // 単文節の補助語彙昇格(同読みに LM 実在の一般語が無ければ昇格)と同じ条件を区間単位で当てる
        do {
            // 区間を除外する条件: LM 既知の語がある/辞書語以外の候補がある/算用数字の候補がある(さんにん の 3人 は
            // 辞書語だが LM に無い。月桃(ryukyu)が 3人以内で を押しのけた)
            var spanExcluded = Set<String>()
            for node in nodes where !node.isKanaIdentity
                && (unigramCostByID[node.surfaceID] != nil || (!node.isDictWord && !node.isCurated)
                    || node.surface.unicodeScalars.contains(where: { ("0"..."9").contains($0) })) {
                spanExcluded.insert(node.spanKey)
            }
            for node in nodes where node.isDictWord && !node.isInflectionDerived && !node.isKanaIdentity
                && node.reading.count >= 2 && !spanExcluded.contains(node.spanKey) && containsKanji(node.surface)
                // その読みの補助語彙の先頭の語だけ(かねひで は かな かねひで が先頭なので 金秀 は上げない)
                && supplementalSystemDictionary.candidates(for: node.reading).first == node.surface {
                seedOrderNounNodeBonuses[node.key, default: 0] += Self.multiClauseUnknownSpanSupplementalBonus
            }
        }
        // 人名ノード(定数コメント参照。2845): 漢字辞書語の読みごとに person_names を引く(読み単位でキャッシュ)
        var personNameKindByNodeKey: [String: String] = [:]
        // transitionCost 側(読み跨ぎ借用の遮断)からも読み×表層で引くため外に出す
        var personNameKindsByReading: [String: [String: String]] = [:]
        do {
            for node in nodes where node.isDictWord && !node.isInflectionDerived && !node.isKanaIdentity {
                if personNameKindsByReading[node.reading] == nil {
                    personNameKindsByReading[node.reading] = store.personNameKinds(for: node.reading)
                }
                if let kind = personNameKindsByReading[node.reading]?[node.surface] {
                    personNameKindByNodeKey[node.key] = kind
                }
            }
        }
        // 地名ノード(国/一般。place_names、3633): 漢字・カタカナの辞書語の読みごとに引く(読み単位でキャッシュ)。
        // 地名+りょう は 領(韓国領/対馬領)の判定に使う
        var placeNameKindByNodeKey: [String: String] = [:]
        var countryNameStartPositions = Set<Int>()
        // 2 字以上の地名(国に限らない)が始まる位置(地名+か+地名+か の加点に使う。3797)
        var placeNameStartPositions = Set<Int>()
        var placeOrLanguageNameEndPositions = Set<Int>()
        // 漢字を含む活用派生ノードの区間(開始×1000+終了)。名詞+したい の分割が、同じ区間の活用形(話したい)と
        // 競っているかを遷移の中で安く引く(3768)
        var derivedKanjiSpanKeys = Set<Int>()
        for node in nodes where node.isInflectionDerived && !node.isKanaIdentity && containsKanji(node.surface) {
            derivedKanjiSpanKeys.insert(node.start * 1000 + node.end)
        }
        do {
            var placeNameKindsByReading: [String: [String: String]] = [:]
            for node in nodes where node.isDictWord && !node.isInflectionDerived && !node.isKanaIdentity {
                if placeNameKindsByReading[node.reading] == nil {
                    placeNameKindsByReading[node.reading] = store.placeNameKinds(for: node.reading)
                }
                if let kind = placeNameKindsByReading[node.reading]?[node.surface] {
                    placeNameKindByNodeKey[node.key] = kind
                    // 手で補った地名(定数コメント参照。3806)
                    // 後ろに施設・場所の語(店/小学校/駅/バス停…)が続くときだけ(かいなんのじこ は 海難の事故 のまま。3789)
                    if kind == Self.registeredPlaceNameKind,
                        Self.multiClausePlaceFacilitySuffixReadings.contains(where: { chars[node.end...].starts(with: $0) }) {
                        seedOrderNounNodeBonuses[node.key, default: 0] += Self.multiClauseRegisteredPlaceNameBonus
                    }
                    // 2 字以上の国名が始まる位置(国名+や+国名 の加点で、や の先に国名があるかを見る。3762)
                    if kind == "国", node.surface.count >= 2 {
                        countryNameStartPositions.insert(node.start)
                    }
                    if node.surface.count >= 2 {
                        placeNameStartPositions.insert(node.start)
                        placeOrLanguageNameEndPositions.insert(node.end)
                    }
                }
            }
            // 国内の旧国名の 〜州(甲州/信州/紀州)と同じ読み・同じ区間に立つ外の地名の 〜州(広州/杭州/貴州)を下げる(定数コメント参照。3810)。
            // 地名どうしの間だけの順で、地名でない同音語(講習/公衆)には触れない
            for node in nodes where node.surface.count == 2 && node.surface.endsWithLiteral("州")
                && (Self.multiClauseForeignShuPlaceNamesByReading[node.reading]?.contains(node.surface) ?? false) {
                seedOrderNounNodeBonuses[node.key, default: 0] -= Self.multiClauseForeignShuPlaceSiblingPenalty
            }
            // 文頭の 等(とう)(定数コメント参照。3812)
            for node in nodes where node.start == 0 && node.surface.isLiteral("等") && node.reading.isLiteral("とう") {
                seedOrderNounNodeBonuses[node.key, default: 0] -= Self.multiClauseSentenceInitialToSuffixPenalty
            }
            // 同じ読みで都道府県の違う市(北杜市/北斗市、堺市/坂井市)は、近くの都道府県名で見分ける(定数コメント参照。3810)
            let homophoneCityPrefectures = Self.multiClauseHomophoneCityPrefectureReadings
            for node in nodes where homophoneCityPrefectures[node.surface] != nil {
                // 語幹(北杜)は直後が し(市)のときだけ。鹿島郡/鹿島神宮(茨城)のような 市 でない語は動かさない
                guard let own = homophoneCityPrefectures[node.surface],
                    node.surface.endsWithLiteral("市") || (node.end < n && chars[node.end] == "し") else { continue }
                let window = Self.multiClauseHomophoneCityContextWindow
                let before = Self.spanString(chars, max(0, node.start - window)..<node.start)
                let after = Self.spanString(chars, node.end..<min(n, node.end + window))
                func mentioned(_ prefecture: String) -> Bool { before.contains(prefecture) || after.contains(prefecture) }
                if mentioned(own) {
                    seedOrderNounNodeBonuses[node.key, default: 0] += Self.multiClauseHomophoneCityPrefectureBonus
                } else if let rivals = Self.multiClauseHomophoneCityRivalPrefecturesBySurface[node.surface],
                    rivals.contains(where: mentioned) {
                    seedOrderNounNodeBonuses[node.key, default: 0] -= Self.multiClauseHomophoneCityPrefectureBonus
                }
            }
            // 地名・言語名の直後の なまり(定数コメント参照。3799)。遷移の規則だと変種の採点に入らず フランス鉛の が 2 番めに残るので、
            // ノードへの加点にする
            for node in nodes where node.surface.count >= 2 && node.isDictWord && !node.isKanaIdentity && node.surface.endsWithLiteral("語") {
                placeOrLanguageNameEndPositions.insert(node.end)
            }
            if !placeOrLanguageNameEndPositions.isEmpty {
                for node in nodes where node.readingID == SID.なまり && placeOrLanguageNameEndPositions.contains(node.start) {
                    if let bonus = Self.multiClauseAccentAfterPlaceBonusesBySurface[node.surface] {
                        sentenceOrderNodeBonuses[node.key, default: 0] += bonus
                    }
                }
            }
        }
        // かなの名(person_names に かなの表記で載る名)で、直後の読みが敬称(さん/ちゃん 等)のノード(3610 の規則に使う)
        var kanaGivenNameBeforeHonorificNodeKeys = Set<String>()
        // 漢字の名(読み 3 字以上)で、直後の読みが敬称のノード(姓+名+さん で漢字の名を先に。定数コメント参照。4108)
        var kanjiGivenNameBeforeHonorificNodeKeys = Set<String>()
        for node in nodes where node.end < n && node.reading.count > Self.multiClauseKanaGivenNameBeforeHonorificMaxReadingCount
            && !node.isKanaIdentity && personNameKindByNodeKey[node.key] == "名" && containsKanji(node.surface) {
            // LM に載る名か、seed で並びを決めた名だけ(まれな名の 大頼(たいら)を上げると にしたいらさん が 西平さん から 西大頼さん になった)
            guard unigramCosts[node.surface] != nil
                || (KanaKanjiSeedDictionary.seed[node.reading]?.contains(node.surface) ?? false) else {
                continue
            }
            let rest = Self.spanString(chars, node.end..<n)
            guard let honorific = Self.multiClausePersonNameHonorificReadings.first(where: { rest.hasPrefix($0) }) else {
                continue
            }
            let afterHonorific = rest.dropFirst(honorific.count)
            if afterHonorific.isEmpty || Self.multiClauseKanaGivenNameFollowingParticles.contains(afterHonorific.first!) {
                kanjiGivenNameBeforeHonorificNodeKeys.insert(node.key)
            }
        }
        // りん は短く他の語(りんさんえん=燐酸塩)を割りやすいので、敬称の後は読みの終わりか助詞 1 字に限る
        for node in nodes where node.surface == node.reading && node.end < n {
            let rest = Self.spanString(chars, node.end..<n)
            guard let honorific = Self.multiClausePersonNameHonorificReadings.first(where: { rest.hasPrefix($0) }) else {
                continue
            }
            let afterHonorific = rest.dropFirst(honorific.count)
            guard afterHonorific.isEmpty
                || Self.multiClauseKanaGivenNameFollowingParticles.contains(afterHonorific.first!) else {
                continue
            }
            // 地域接尾にもなる読み(けん=県/し=市)は除く(あいちけんさん=愛知県産。愛知 は姓でもある)
            // 読みが 3 字以上の名(けいこ/あきこ/ゆうこ)は漢字の名を先にするので対象外(定数コメント参照。4108、ユーザ指定)
            if node.reading.count <= Self.multiClauseKanaGivenNameBeforeHonorificMaxReadingCount,
                store.personNameKinds(for: node.reading)[node.reading] == "名",
                !store.wordCosts(for: node.reading).keys.contains(where: { surface in
                    surface.count == 1 && KanaKanjiConverter.regionalSuffixCharactersBeforeSan.contains(surface.first!)
                }),
                // 名+敬称 の読みが、そのまま かな で書く辞書の語(たく+さん=たくさん)なら人名として読まない(4270、ユーザ報告)。
                // あまりたくさんは が 甘利たくさんは だった(姓の 甘利+かなの名 たく+さん+は に 10000 の加点が付いた。
                // あまりたくさん は 文末の たくさん が僅差で勝っていた)。りん+さん(リン酸 は かな の語ではない)は今までどおり
                store.wordCosts(for: node.reading + honorific)[node.reading + honorific] == nil {
                kanaGivenNameBeforeHonorificNodeKeys.insert(node.key)
            }
        }
        // 動詞と同じ読みの名(守/まもる=守る、茂/しげる=茂る)は、直後が敬称か が/を/は なら名を上げ、
        // それ以外(には/ために 等)は動詞の後ろへ(定数コメント参照。3646、3649)。
        // カタカナの名(ヒカル=光る、ススム=進む)も同じ区間に終止形の動詞があれば同じ扱い(ひかるろご が ヒカルロゴ。3726、ユーザ報告)
        do {
            // 名の区間だけを見る(全ノードの表を作らない。打鍵ごとの確保を増やさない)
            let givenNameNodes = nodes.filter {
                ($0.surface.count < $0.reading.count || Self.isKatakanaString($0.surface))
                    && personNameKindByNodeKey[$0.key] == "名"
                    && Self.multiClauseVerbEndingKana.contains($0.reading.last!)
            }
            if !givenNameNodes.isEmpty {
                let spans = Set(givenNameNodes.map(\.spanKey))
                var surfacesBySpan: [String: Set<String>] = [:]
                var dictionaryFormVerbSpans = Set<String>()
                for node in nodes where node.isDictWord && !node.isKanaIdentity && spans.contains(node.spanKey) {
                    surfacesBySpan[node.spanKey, default: []].insert(node.surface)
                    if node.isDictionaryFormPredicate, containsKanji(node.surface), node.surface.last == node.reading.last {
                        dictionaryFormVerbSpans.insert(node.spanKey)
                    }
                }
                for node in givenNameNodes {
                    let hasHomographVerb = Self.isKatakanaString(node.surface)
                        ? dictionaryFormVerbSpans.contains(node.spanKey)
                        : surfacesBySpan[node.spanKey]?.contains(node.surface + String(node.reading.last!)) ?? false
                    guard hasHomographVerb else {
                        continue
                    }
                    let nameContext: Bool
                    if node.end < n {
                        let rest = Self.spanString(chars, node.end..<n)
                        nameContext = Self.multiClausePersonNameHonorificReadings.contains(where: { rest.hasPrefix($0) })
                            || Self.multiClauseVerbHomographGivenNameParticles.contains(chars[node.end])
                    } else {
                        nameContext = false
                    }
                    seedOrderNounNodeBonuses[node.key, default: 0] += nameContext
                        ? Self.multiClauseVerbHomographGivenNameContextBonus
                        : -Self.multiClauseVerbHomographGivenNamePenalty
                }
            }
        }
        // 追加語彙の語(店名の なか川)と同じ区間に立つ名字(中川)は、人を指す文脈で上げる(定数コメント参照。3954)
        do {
            // 漢字だけの表記(登録した名字)は除く。かな・ラテン文字が混ざる表記(なか川)だけを店名などと見る
            let curatedNonPersonSpans = Set(nodes.filter { node in
                node.isCurated && !node.isKanaIdentity && personNameKindByNodeKey[node.key] == nil
                    && !node.surface.allSatisfy { containsKanji(String($0)) }
            }.map(\.spanKey))
            if !curatedNonPersonSpans.isEmpty {
                for node in nodes where personNameKindByNodeKey[node.key] == "姓" && !node.isKanaIdentity
                    && curatedNonPersonSpans.contains(node.spanKey) && node.end < n {
                    let rest = Self.spanString(chars, node.end..<n)
                    let beforeHonorific = Self.multiClausePersonNameHonorificReadings.contains(where: { rest.hasPrefix($0) })
                    let selfIntroduction = (rest == "だ" || Self.multiClauseSelfIntroductionTailPrefixes.contains(where: { rest.hasPrefix($0) }))
                        && Self.multiClauseFirstPersonTopicReadings.contains(where: { prefixReadingByStart[node.start].hasSuffix($0) })
                    if beforeHonorific || selfIntroduction {
                        seedOrderNounNodeBonuses[node.key, default: 0] += Self.multiClauseSurnameOverCuratedHomophoneBonus
                    }
                }
            }
        }
        // ほとんど使わない形容詞の活用(酸く/酸かった)を下げる(定数コメント参照。3653)
        for node in nodes where node.isInflectionDerived && node.surface.first == "酸"
            && Self.multiClauseRareAdjectiveInflectionPrefixes.contains(where: { node.surface.hasPrefix($0) }) {
            seedOrderNounNodeBonuses[node.key, default: 0] -= Self.multiClauseRareAdjectiveInflectionPenalty
        }
        // 人名でない辞書語が立つ区間(3440 の「人名が末尾の助詞を飲み込む」判定に使う。やつ が立つ区間)
        var nonPersonDictWordSpanKeys = Set<String>()
        for node in nodes where node.isDictWord && !node.isKanaIdentity && personNameKindByNodeKey[node.key] == nil {
            nonPersonDictWordSpanKeys.insert(node.spanKey)
        }
        // 述語(活用派生・辞書形の用言)が立つ区間(3472 の「語尾 る+終助詞 を 1 語が飲み込む」判定に使う。つきる が立つ区間)
        var predicateSpanKeys = Set<String>()
        for node in nodes where !node.isKanaIdentity && (node.isInflectionDerived || node.isDictionaryFormPredicate) {
            predicateSpanKeys.insert(node.spanKey)
        }
        // 人名減点の「割られた語」判定: LM が知る辞書語(満席)がまたぐ境界(まん|せきな の 2)。
        // 何|円札 は 何円 が LM 未収録なので対象外 → 何円札 は従来どおり(2845)
        var lmKnownWordCrossesBoundary = [Bool](repeating: false, count: n + 1)
        for node in nodes where node.isDictWord && !node.isInflectionDerived && !node.isKanaIdentity
            && node.end - node.start >= 2 && unigramCosts[node.surface] != nil {
            for boundary in (node.start + 1)..<node.end {
                lmKnownWordCrossesBoundary[boundary] = true
            }
        }
        // 職業・店の 〜屋(鍛冶屋/花屋)が同じ区間に立つときは、敬称の前でも人名を優先しない(かじやさん=鍛冶屋さん)
        var occupationalYaSpanKeys = Set<String>()
        for node in nodes where node.isDictWord && node.surface.endsWithLiteral("屋") && node.surface.count >= 2 {
            occupationalYaSpanKeys.insert(node.spanKey)
        }
        // 数の いつつ(5つ/五つ)が立つ位置。同じ位置の いつ+つ で始まる動詞 に加点するのに使う(定数コメント参照。4269)
        var interrogativeItsuNumeralStarts = Set<Int>()
        for node in nodes where node.end - node.start == 3 && node.reading.isLiteral("いつつ") && (node.surface.isLiteral("5つ") || node.surface.isLiteral("五つ")) {
            interrogativeItsuNumeralStarts.insert(node.start)
        }
        // 名詞+屋 の語(薬屋/魚屋/写真屋)が立つ区間の、頭の名詞(薬/魚/写真)。この名詞+並べる や の後ろに文末や助詞が続く経路を
        // 下げるのに使う(定数コメント参照。4269)
        var shopWordHeadNodeKeys = Set<String>()
        var shopWordHeadIndicesByNodeIndex: [Int: Set<Int>] = [:]
        // 屋 の語は LM に記録のある語か登録語だけ(薬屋/魚屋/写真屋/うなぎ屋)。辞書にだけある まれな地名・屋号(風屋/今屋/池屋)は
        // 対象にしない(かぜやで が 風屋で だった。4270、ユーザ報告)
        for (shopIndex, node) in nodes.enumerated() where node.isDictWord && !node.isInflectionDerived && node.surface.count >= 2
            && node.surface.last == "屋" && node.reading.last == "や" && node.end - node.start >= 2
            && (node.isCurated || unigramCostByID[node.surfaceID] != nil) {
            let headSurface = String(node.surface.dropLast())
            for index in nodesEndingAt[node.end - 1] where nodes[index].start == node.start && nodes[index].surface == headSurface {
                shopWordHeadNodeKeys.insert(nodes[index].key)
                shopWordHeadIndicesByNodeIndex[shopIndex, default: []].insert(index)
            }
        }
        // 読みの終わりの ー の連なり(まったくー/ありがとーー)が始まる位置と、その直前で終わる語のうち ー で伸ばして言える語
        // (定数コメント参照。4270)
        var trailingLongVowelRunStart = n
        while trailingLongVowelRunStart > 0, chars[trailingLongVowelRunStart - 1] == "ー" {
            trailingLongVowelRunStart -= 1
        }
        var trailingProlongationWordNodeKeys = Set<String>()
        if trailingLongVowelRunStart < n, trailingLongVowelRunStart >= Self.multiClauseTrailingProlongationWordMinimumReadingLength {
            for index in nodesEndingAt[trailingLongVowelRunStart] {
                let node = nodes[index]
                // 収穫帯(語のコスト 10000 以上)で LM にも無い語は除く(たのしー が まれな名前の 憑子+ー になった)
                guard node.isDictWord, node.end - node.start >= Self.multiClauseTrailingProlongationWordMinimumReadingLength,
                    !Self.isKatakanaString(node.surface),
                    (node.wordCost ?? 0) < KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor
                        || unigramCostByID[node.surfaceID] != nil else { continue }
                // 同じ始まりで ー まで続くカタカナの辞書の語(さっかー=サッカー、ほっけー=ホッケー、はっぴー=ハッピー)があれば、そちらが本来の語
                let loanwordCoversSpan = nodesEndingAt[trailingLongVowelRunStart + 1].contains {
                    nodes[$0].start == node.start && nodes[$0].isDictWord && Self.isKatakanaString(nodes[$0].surface)
                }
                if !loanwordCoversSpan {
                    trailingProlongationWordNodeKeys.insert(node.key)
                }
            }
        }
        // す で終わる辞書形の動詞(話す/手放す)が終わる位置 → その動詞のいちばん手前の始まり(登録語の すべき… を下げる判定。定数コメント参照。4271)
        var suVerbEarliestStartByEnd: [Int: Int] = [:]
        if normalized.contains("すべき") {
            for node in nodes where node.isDictionaryFormPredicate && !node.isKanaIdentity && node.reading.last == "す"
                && node.surface.last == "す" && unigramCostByID[node.surfaceID] != nil {
                suVerbEarliestStartByEnd[node.end] = min(suVerbEarliestStartByEnd[node.end] ?? Int.max, node.start)
            }
        }
        // 後ろに って が続く位置で終わる、よく使う名詞(資料/情報)→ いちばん手前の始まり(登録語の て形 を下げる判定。定数コメント参照。4271)
        var topicTteNounEarliestStartByEnd: [Int: Int] = [:]
        if normalized.contains("って") {
            for node in nodes where node.end + 2 <= n && chars[node.end] == "っ" && chars[node.end + 1] == "て"
                && node.end - node.start >= 3 && node.isDictWord && !node.isKanaIdentity && !node.isInflectionDerived {
                guard let unigram = unigramCostByID[node.surfaceID], unigram <= Self.multiClauseTopicTteNounUnigramCeiling else { continue }
                topicTteNounEarliestStartByEnd[node.end] = min(topicTteNounEarliestStartByEnd[node.end] ?? Int.max, node.start)
            }
        }
        // 形容動詞+だ と同じ読みの名詞(らくだ: ラクダ/駱駝/かな らくだ と 楽+だ)。終助詞の前と文末では 楽だ の方を採るので、
        // 名詞の側を下げる(定数コメント参照。3727)。同じ区間に 形容動詞(prev→な の実績)+だ が組めるときだけ
        var naAdjectiveCopulaHomophoneNodeKeys = Set<String>()
        for node in nodes where node.reading.count >= 3 && node.reading.last == "だ" && node.isDictWord
            && !node.isInflectionDerived && !node.isCurated {
            let stemEnd = node.end - 1
            let hasCopula = nodesStartingAt[stemEnd].contains { nodes[$0].surfaceID == SID.だ && nodes[$0].end == node.end }
            guard hasCopula else { continue }
            let hasNaAdjectiveStem = nodesEndingAt[stemEnd].contains { index in
                let stem = nodes[index]
                guard stem.start == node.start, !stem.isKanaIdentity, !stem.isInflectionDerived,
                    let naCost = store.wordLMBigramCost(prev: stem.surface, cur: "な") else { return false }
                return naCost <= Self.multiClauseNaAdjectiveBigramThreshold
            }
            if hasNaAdjectiveStem {
                naAdjectiveCopulaHomophoneNodeKeys.insert(node.key)
            }
        }

        // 文頭のかな助詞 で(定数コメント参照)。読み で で始まる活用派生(出ない/出た/できない/でかい 等、
        // 幅 3 以上)が立っているときだけ減点する。でも/では/です は別ノードなので無関係
        let hasSentenceInitialDeVerb: Bool = inflectedSurfacesBySpan.keys.contains { key in
            key.startsWithLiteral("0-") && (Int(key.dropFirst(2)) ?? 0) >= 3
        }
        func sentenceInitialDeParticlePenalty(for node: MultiClauseNode) -> Int {
            guard hasSentenceInitialDeVerb, node.start == 0, node.surface.isLiteral("で"), node.reading.isLiteral("で") else {
                return 0
            }
            return Self.multiClauseSentenceInitialDeParticlePenalty
        }
        // 文頭の裸の助詞(も/は/が…)を跨いで、LM が知る 3 字以上の辞書語(網膜=もうまく)が文頭から立っているときは、
        // 助詞から始まる断片解釈をさらに重くする(定数コメント参照。2819)。がでないのだけど(画 は 1 字)には掛からず、
        // 2 字の語(這う=はう、乳=にう)で はうまいなあ/にうっかり の は/に を潰さないよう 3 字以上に限る
        // 2 字の語でも LM unigram が強い常用語(何=なに 4529)は対象にする(定数コメント参照。2840)
        let hasScriptedDictWordFromStart: Bool = nodes.contains { node in
            guard node.start == 0, node.isDictWord, !node.isInflectionDerived,
                !node.isKanaIdentity, let unigram = unigramCosts[node.surface] else {
                return false
            }
            return node.end >= 3
                || (node.end == 2 && unigram <= Self.multiClauseBOSOverlapStrongTwoCharUnigramMax)
        }
        // 文頭から 3 字以上の活用派生述語(入った=はいった、走らない=はしらない)が立つとき。
        // 辞書語の跨ぎ(上)と違い重ね減点はしないが、文頭助詞の減点(2000)の払い戻し
        // (直後が活用派生の述語なら打ち消す規則)だけは止める。は+行った(6983)が
        // 入った(派生 OOV 7200)に 217 差で勝ち、はいったばかり に 入ったばかり が
        // 出なかった(ユーザー報告 3141)
        let hasInflectionDerivedWordFromStart: Bool = nodes.contains { node in
            guard node.start == 0, node.isInflectionDerived, !node.isKanaIdentity, node.end >= 3 else {
                return false
            }
            // 活用派生は読める形なら何でも作れる(煮とって/似とって)ので、語幹が LM に載っている
            // 実在語(入っ 4729、走っ 5769)に限る。語尾は 1〜2 字落として見る
            for drop in 1...2 {
                let stem = String(node.surface.dropLast(drop))
                if stem.count >= 2, unigramCosts[stem] != nil {
                    return true
                }
            }
            return false
        }
        // 文頭の 度(ど)+の(定数コメント参照。4213)。確定済みの数字の直後(3+どの)は助数詞なので外す
        let sentenceInitialDegreeNounBeforeNo: Bool = !digitPrefixed && n >= 2 && chars[0] == "ど" && chars[1] == "の"
        // 文頭の は+しない…(定数コメント参照。4011)
        let sentenceInitialHaSuruNegation: Bool = n >= 4 && chars[0] == "は"
            && Self.multiClauseBOSHaSuruNegationHeads.contains { Self.spanString(chars, 1..<n).hasPrefix($0) }
        // 確定済みの数字の直後は文頭でなく語の続きなので、助詞から始まるのが正しい(iPhone 11+も来年には。11+もらいねんにはあぶない が
        // 貰い年には危ない だった。4097、ユーザ報告)。文頭の助詞への減点 3 つ(文頭の裸の助詞 2000/辞書語を跨ぐ助詞 3500/文頭の値段)を
        // 掛けない。ただし読みの頭から活用した動詞が立つとき(3+はいった=入った)は今までどおり(は+行った にしない)
        // 確定済みの漢字・カタカナ・ラテン文字(名詞の終わりになりやすい字)の直後で、読みが格助詞(に/を/が/で/へ/と/の)から始まるときも同じ。
        // 直前の語+格助詞 の形なので文頭ではない(staging+にだしてください が staging煮出してください だった。4138、ユーザ報告)。
        // 頭から立つ活用の動詞(煮出して)があっても減点しない。ひらがな・句読点の直後は今までどおり。
        // は/も(ほかの読みの頭も)は数字の直後と同じ条件で減点しない。頭から活用の動詞が立つときは今までどおり
        // (東京+はいった は 入った のまま。foo/bar+はふるぱす が 屠るパス だった。4139、ユーザ報告)
        // 部屋中/部屋から/部屋まで は、名詞の直後でも へ を助詞と読まない(学校+へやじゅう が へ野獣、へやから が へ族、へやまで が へ山で
        // だった。学校へ野菜を/へ役所に は今までどおり。4221、ユーザ報告)
        let roomLed = Self.multiClauseRoomLedHeadsAfterCommittedNoun.contains(where: { normalized.hasPrefix($0) })
            && !normalized.startsWithLiteral("へやまでら")
        let nounLikePreceding = !roomLed && (precedingCharacter.map(Self.isNounLikePrecedingCharacter) ?? false)
        // 2 字の格助詞(から/まで/より)も同じ(Mac+からだと が 体と だった。4144、ユーザ報告)
        let nounLedCaseParticle: Bool = nounLikePreceding
            && ((chars.first.map { Self.multiClauseCaseParticlesAfterCommittedNoun.contains($0) } ?? false)
                || (n >= 2 && Self.multiClauseTwoCharCaseParticlesAfterCommittedNoun.contains(Self.spanString(chars, 0..<2))))
        let digitLedParticleAllowed = ((digitPrefixed || nounLikePreceding) && !hasInflectionDerivedWordFromStart) || nounLedCaseParticle
        // 確定済みの数字・ラテン文字・漢字・カタカナの直後で、読みが の から始まるとき、その の を頭に呑む語(野茂/ノアン/野杏)は
        // 直前の語+の の形を割るので下げる(iPhone+のもうまいけど が 野茂うまいけど、575+のあんけん が ノアン県 だった。4169、ユーザ報告)
        func leadingNoSwallowedAfterCommittedPenalty(for node: MultiClauseNode) -> Int {
            guard digitPrefixed || nounLikePreceding, node.start == 0, chars.first == "の", !node.isKanaIdentity,
                node.reading.count >= 2, node.reading.startsWithLiteral("の") else {
                return 0
            }
            // 人名(野茂/野田)とまれな語(ノアン 7590)だけ。上り/登り/残り のような普通の語(東京+のぼりの電車)は下げない
            guard personNameKindByNodeKey[node.key] != nil
                || (unigramCostByID[node.surfaceID] ?? Int.max) >= Self.multiClauseLeadingNoSwallowedRareWordCost else {
                return 0
            }
            return Self.multiClauseLeadingNoSwallowedAfterCommittedPenalty
        }
        // 文頭の 度(ど)+の(定数コメント参照。4213)
        func sentenceInitialDegreeNounPenalty(for node: MultiClauseNode) -> Int {
            guard sentenceInitialDegreeNounBeforeNo, node.start == 0, node.end == 1, node.surface.isLiteral("度") else {
                return 0
            }
            return Self.multiClauseSentenceInitialDegreeNounPenalty
        }
        func sentenceInitialParticleOverlapPenalty(for node: MultiClauseNode) -> Int {
            guard !digitLedParticleAllowed, hasScriptedDictWordFromStart, node.start == 0, node.isKanaIdentity,
                Self.multiClauseBOSPenalizedParticles.contains(node.surface) else {
                return 0
            }
            return Self.multiClauseSentenceInitialParticleOverlapPenalty
        }

        // 複合動詞の前部要素になる連用形ノード(定数コメント参照)。列挙後に一度だけ走査する。
        var compoundVerbContinuativeNodeKeys = Set<String>()
        for node in nodes
        where Self.multiClauseCompoundVerbContinuativeStemReadings.contains(node.reading)
            && !node.isKanaIdentity
            && node.surface.last == node.reading.last {
            compoundVerbContinuativeNodeKeys.insert(node.key)
        }

        // かなで書く言葉の設定(3404。transitionCost で引く)
        let kanaSpellingSuppressed = withStateLock { kanaSpellingSuppressedCategories }
        // 名詞以外の熟字訓やそれに類するもの(X.7)の、効いている活用しない語(4073。transitionCost で引く)。
        // 活用する語は抑制語彙の経路(suppressedByReading)で候補の段階から落ちている
        let activeCompoundReading = withStateLock { activeCompoundReadingEntries }

        // その分(ぶん)の直後の形容動詞(prev→な の実績)と形容詞の終止形(3726)。遷移の加点と、2 語を辞書の 1 語に
        // 差し替える規則(3570。分+楽→文楽)の除外で共有する。動詞は対象外(ぶん殴る を 分+殴る にしない)
        func isBunFollowedByAdjective(prevID: Int32, prevReadingID: Int32?, surface: String,
                                      isKanaIdentity: Bool, isInflectionDerived: Bool, isDictionaryFormPredicate: Bool) -> Bool {
            guard prevID == SID.分, prevReadingID == SID.ぶん, !isKanaIdentity, !isInflectionDerived else { return false }
            if isDictionaryFormPredicate && surface.endsWithLiteral("い") { return true }
            guard let naCost = store.wordLMBigramCost(prev: surface, cur: "な") else { return false }
            return naCost <= Self.multiClauseNaAdjectiveBigramThreshold
        }

        #if DEBUG
        // ワイン用語優先の判定の控え(3827)。キーは読みと表記の ID。この関数の 1 回の呼び出しの中だけで使う
        var wineTermSurfaceMemo: [Int64: Bool] = [:]
        var wineTermCapMemo: [Int64: Bool] = [:]
        // 表(読み→表記)に載っている語か。遷移のたびに読みの文字列で表を引いていたのを、語ごとに 1 回にする
        func isWineTermSurface(readingID: Int32, surfaceID: Int32, reading: String, surface: String) -> Bool {
            guard let wineTermPrioritySurfaces else { return false }
            let memoKey = (Int64(readingID) << 32) | Int64(surfaceID)
            if let known = wineTermSurfaceMemo[memoKey] {
                return known
            }
            let value = wineTermPrioritySurfaces[reading]?.contains(surface) ?? false
            wineTermSurfaceMemo[memoKey] = value
            return value
        }
        #endif

        // 語の文字列だけで決まる判定の控え(3828)。遷移(語と語の組)のたびに同じ文字列を調べ直していたのを、語ごとに 1 回にする。
        // キーは語の ID(同じ文字列は同じ ID)。この関数の 1 回の呼び出しの中だけで使う。判定の中身は変えない
        // 形容動詞の語幹か(その語→な の言語モデルの値で見る)。語ごとに 1 回だけ引く(4271)
        var naAdjectiveStemMemo: [Int32: Bool] = [:]
        func isNaAdjectiveStemSurface(_ id: Int32, _ text: String) -> Bool {
            if let known = naAdjectiveStemMemo[id] {
                return known
            }
            let value = (store.wordLMBigramCost(prev: text, cur: "な") ?? Int.max) <= Self.multiClauseNaAdjectiveBigramThreshold
            naAdjectiveStemMemo[id] = value
            return value
        }
        var predicateTailMemo: [Int32: Bool] = [:]
        func hasPredicateTail(_ id: Int32, _ text: String) -> Bool {
            if let known = predicateTailMemo[id] {
                return known
            }
            let value = text.last.map { Self.multiClausePredicateTailCharacters.contains($0) } ?? false
            predicateTailMemo[id] = value
            return value
        }
        var elapsedTimeVerbStemMemo: [Int32: Bool] = [:]
        func startsWithElapsedTimeVerbStem(_ id: Int32, _ text: String) -> Bool {
            if let known = elapsedTimeVerbStemMemo[id] {
                return known
            }
            let value = Self.multiClauseElapsedTimeVerbStems.contains(where: { text.hasPrefix($0) })
            elapsedTimeVerbStemMemo[id] = value
            return value
        }
        var politeEndingMemo: [Int32: Bool] = [:]
        func hasPoliteEnding(_ id: Int32, _ text: String) -> Bool {
            if let known = politeEndingMemo[id] {
                return known
            }
            let value = Self.multiClausePoliteEndingSuffixes.contains(where: { text.hasSuffix($0) })
            politeEndingMemo[id] = value
            return value
        }
        var latinLetterTailMemo: [Int32: Bool] = [:]
        func hasLatinLetterTail(_ id: Int32, _ text: String) -> Bool {
            if let known = latinLetterTailMemo[id] {
                return known
            }
            let value = text.last.map({ $0.isASCII && $0.isLetter }) ?? false
            latinLetterTailMemo[id] = value
            return value
        }
        var phraseWithWoMemo: [Int32: Bool] = [:]
        func isMultiCharacterReadingWithWo(_ id: Int32, _ text: String) -> Bool {
            if let known = phraseWithWoMemo[id] {
                return known
            }
            let value = text.count > 1 && text.contains("を")
            phraseWithWoMemo[id] = value
            return value
        }
        var derivedHomophoneDemotionMemo: [Int64: Int] = [:]
        // かな の名詞か(3 字以上で、その語→を か その語→が の記録がある。ひまわり/こども/ふるさと。という/こんな/とても は当たらない。4265)
        // 5 字以上で言語モデルにある語も名詞とみなす(あきたこまち は記録が無い。4266。4 字までは ちょっと/たくさん/について がある)
        var kanaNounMemo: [String: Bool] = [:]
        func isKanaNoun(_ surface: String) -> Bool {
            if let known = kanaNounMemo[surface] { return known }
            let result = surface.count >= 3
                && (store.wordLMBigramCost(prev: surface, cur: "を") != nil || store.wordLMBigramCost(prev: surface, cur: "が") != nil
                    || (surface.count >= 5 && unigramCosts[surface] != nil))
            kanaNounMemo[surface] = result
            return result
        }
        // 活用派生の語の同音語の降格(読みの頭に当たる行を全部足す)。読みと表記だけで決まる
        func derivedHomophoneDemotion(readingID: Int32, surfaceID: Int32, reading: String, surface: String) -> Int {
            let memoKey = (Int64(readingID) << 32) | Int64(surfaceID)
            if let known = derivedHomophoneDemotionMemo[memoKey] {
                return known
            }
            var total = 0
            for (readingKey, demotions) in ConversionRuleTables.homophoneDemotions.rows(prefixing: reading)
            where !Self.multiClauseHomophoneDemotionUnderivedOnlyReadings.contains(readingKey) {
                let exactOnly = Self.multiClauseHomophoneDemotionExactOnlyReadings.contains(readingKey)
                for (demotedSurface, demotion) in demotions
                where surface == demotedSurface || (!exactOnly && surface.hasPrefix(demotedSurface)) {
                    total += demotion
                }
            }
            derivedHomophoneDemotionMemo[memoKey] = total
            return total
        }

        // --- 3. コスト関数(sim_lm.py と一致): bigram / unigram+backoff / 辞書OOV / 素通りper-char ---
        func transitionCost(
            prev: String,
            prevAuxTail: String?,
            surface: String,
            reading: String,
            prevID: Int32? = nil,
            prevAuxTailID: Int32? = nil,
            surfaceID: Int32? = nil,
            readingID: Int32? = nil,
            prevReadingID: Int32? = nil,
            isSeedListed: Bool? = nil,
            minWordCostKnown: Bool = false,
            surfaceMinWordCost: Int? = nil,
            isDictWord: Bool,
            isCurated: Bool,
            isInflectionDerived: Bool,
            wordCost: Int? = nil,
            isDictionaryFormPredicate: Bool = false,
            prevIsDictionaryFormPredicate: Bool = false,
            prevIsInflectionDerived: Bool = false,
            prevReading: String? = nil,
            isShortCuratedFragment: Bool = false,
            isPhraseCrossedFromPrevStart: Bool = false,
            isCollocationPreferredKana: Bool = false,
            isCollocationPreferredVerb: Bool = false,
            scriptVariantPenalty: Int = 0,
            prevDeniesOutgoingBigram: Bool = false,
            isSupplementalKatakanaExempt: Bool = false,
            prevStartsSentence: Bool = false,
            isKanaOrthodoxDemoted: Bool? = nil,
            nodeEndsInput: Bool = false,
            followingKnown: Bool = false,
            followingCharacter: Character? = nil
        ) -> Int {
            var base: Int
            var penaltyForNounHoshii = 0
            // 整数 ID(3052)。DP からはノードの ID が渡る。変種評価などの呼び出しは省略可で、そのときだけ intern を引く
            let prevID = prevID ?? symbolID(prev)
            let surfaceID = surfaceID ?? symbolID(surface)
            let readingID = readingID ?? symbolID(reading)
            let prevReadingID: Int32? = prevReadingID ?? prevReading.map(symbolID)
            let prevAuxTailID: Int32? = prevAuxTailID ?? prevAuxTail.map(symbolID)
            // seed 掲載・最安 wc は使う場所で初めて求める(先頭で無条件に引くと、ID を渡さない変種評価の呼び出しで
            // seed 辞書の String ハッシュ+配列走査が毎回走り 6ms 遅くなった。3053 の A/B)
            func isSeedListedValue() -> Bool {
                isSeedListed ?? (KanaKanjiSeedDictionary.seed[reading]?.contains(surface) ?? false)
            }
            func surfaceMinWordCostValue() -> Int? {
                minWordCostKnown ? surfaceMinWordCost : candidateMinWordCosts[surface]
            }
            // 遷移ごとに何十回も繰り返していた同値比較を 1 回に(非 ASCII の String == は正規化込みで高い。3039)
            let isKanaIdentity = surfaceID == readingID
            let prevIsKanaIdentity = prevReadingID == prevID
            let prevIsBOS = prevID == SID.BOS
            // かな正書の読みの漢字/カタカナ表層か(2884)。DP からはノードごとの事前計算値が渡る(3038)
            // ただし漢字の語の直後の 性 は接尾(保存性/安全性)なので下げない。せい の枠は理由の せい(所為。〜のせい)のためで、
            // 保存→性(1832)の観測を捨てて ほぞんせいがいい→保存清華いい になっていた(3570、ユーザ報告)
            let isSuffixSeiAfterKanji = surfaceID == SID.性 && readingID == SID.せい
                && !prevIsBOS && !prevIsKanaIdentity && Self.isAllKanjiSurface(prev)
            let surfaceIsKanaOrthodoxDemoted = !isSuffixSeiAfterKanji && (isKanaOrthodoxDemoted
                ?? (!isCurated && Self.isKanaOrthodoxDemotedSurface(surface: surface, reading: reading)))
            // 読み跨ぎ bigram 借用の遮断(定数コメント参照。人(にん/じん)/頭(ず) 等)。
            // 一般則(2423): bigram は表層単位の統計なので、この読みの word_cost が
            // 収穫底値(>=10000)または表層の最安読みから大きく乖離(>=2500)している場合は
            // 主読みの実績とみなして信用しない(ない→曲 4185(きょく用途)を 曲(くせ wc10067)が
            // 借用して やらない曲に を作る穴 — unigram側の底値降格/乖離床(2078/2126/2386)を
            // bigram分岐だけが素通りしていた)。seed 掲載語は人手選別のため免除。
            let crossReadingBigramDenied: Bool = {
                // かな識別(表層==読み)は表層統計がそのまま自分の統計なので借用があり得ない
                // (かな識別の wc は収穫底値(>=10000)が多く、除外しないと できた/してる 等の
                // かな bigram を没収して漢字側に負ける)。seed 掲載語も人手選別のため免除。
                guard let wordCost,
                    !isKanaIdentity,
                    !isSeedListedValue() else {
                    return false
                }
                // 付く字の読みの表の字(館=かん、艦=かん)は、語の直後なら付くときの読みの記録なので借用ではない(物産→館、護衛→艦。
                // 4265)。文頭と 2 字以下の かな(助詞)の直後は除く(の→館 は やかた の記録)。1 字の語の直後も除く
                // (国→間 2671 は 二国間/多国間 の記録で、たんくにかん が 丹+国+間 になった。4266)
                if !prevIsBOS, prev.count >= (prevIsKanaIdentity ? 3 : 2),
                    Self.multiClauseProductiveAffixReadingsBySurface[surface]?.contains(reading) == true {
                    return false
                }
                if wordCost >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor {
                    // 漢字 2 字以上の表層で、この読みがその表層の最小コストの読み(=辞書で読みがこれだけ)なら、
                    // LM の表層統計はこの語自身のもので借用ではない。拒むと 次亜→塩素酸 の bigram 91 が捨てられ、
                    // 人名の ジア と同じ unigram+バックオフで比べられて ジア塩素酸 が勝っていた(3325、ユーザ報告
                    // 2026-10-03。塩素酸 は辞書の読みが えんそさん だけで、語コストが収穫帯 13898)
                    if surface.count >= 2, Self.isKanjiOnlyString(surface),
                        let minWordCost = surfaceMinWordCostValue(), minWordCost >= wordCost {
                        return false
                    }
                    return true
                }
                if let minWordCost = surfaceMinWordCostValue(),
                    wordCost - minWordCost >= Self.multiClauseCrossReadingUnigramGapThreshold {
                    return true
                }
                return false
            }()
            // 表層別の借用禁止(化(か)/人(にん)/四(よ) 等)。ただし 化(か) はカタカナ語の直後だけ許す:
            // 外来語+化(スリム化/デジタル化/グローバル化)は最も生産的な接辞用法で、LM も スリム→化 955 と
            // 強く支持する。禁止の理由(色化なー のような裸の接辞断片)はかな/漢字 prev の話で、
            // カタカナ語+化 の後ろに終助詞が続く断片は現実に無い(すりむかする→刷無化する の是正。2777)
            // 漢語2字以上の直後も同じ生産的な接辞用法(簡略化/民主化/自動化)。簡略→化 は 78 と
            // 極めて強い実績があるのに借用禁止で捨てており、簡略かした方式 になっていた
            // (2878、抜き取り検査)。禁止の理由(色化なー)は 1 字の prev なので巻き込まない
            let surfaceDeniesBorrow = (Self.multiClauseBigramBorrowDeniedReadingsBySurfaceByID[surfaceID]?
                .contains(reading) ?? false)
                && !(surfaceID == SID.化 && prev.count >= 2
                    && (Self.isKatakanaString(prev) || Self.isKanjiOnlyString(prev)))
            // かな正書の読みの漢字/カタカナ表層(最も/ブドウ)は bigram も引かない: 減点 1500 は
            // 最も→南 3767 や ブドウ→栽培 1462 の観測 bigram に覆され、もっとも南に位置する→最も南に、
            // ぶどう栽培→ブドウ栽培 になっていた(2884、抜き取り検査 37+65 件)。かな側と同じ
            // unigram+バックオフで評価して減点だけで並びを決める。出側は DP ループ側で同じ判定
            let orthodoxDeniesBorrow = surfaceIsKanaOrthodoxDemoted
            let deniesBigramBorrow = surfaceDeniesBorrow || prevDeniesOutgoingBigram || crossReadingBigramDenied
                || orthodoxDeniesBorrow
            // BOS bigram は使わない: LMコーパス(Wikipedia)の「文頭に来やすい語」統計は
            // キーボードの断片入力(文中から打ち始めることが多い)と系統的に食い違い、
            // かくのが→各のが(BOS→各 3715 ≪ BOS→書く 6265)のような歪みを生むため、
            // 文頭は unigram+バックオフで評価する。文中の bigram は従来どおり。
            // EOS bigram は半分に圧縮して使う: 「文末に来やすい語」統計は断片入力と
            // 系統的に食い違う(記事は 〜の勝ち。で終わるが 〜の価値 は文中に続く:
            // 勝ち→EOS 1253 vs 価値→EOS 2399 の差1146が、の→価値 4234 ≪ の→勝ち 5150
            // の正しい優位916を逆転)。ただし全面無効はやり過ぎで、観測 EOS の正しい信号
            // (層2489<そう2945 が 学生層 を守る、さん2020<三3455 が 柚香さん を守る)まで
            // 消える(2094/2101/今回の全面無効で三度検証済み)。フォールバック(2119)との
            // 中間へ圧縮することで、過大な文末選好だけを弱める。
            // ペアキーは1回だけ連結して両判定で使い回す(エッジごとに呼ばれるため、
            // 二重連結は DP 全体で数千個の一時 String になる。アリーナ肥大対策 2560)
            // 直前にラテン文字の語(Mac)があるときは、文頭の遷移もその語からの bigram(Mac→版)で評価する。
            // コーパスの文頭の統計ではなく、本当に直前にある語の統計なので、上の理由は当たらない
            let bigramPrevID = prevIsBOS ? contextWordID : prevID
            let bigramPairKey = MultiClauseSymbols.pairKey(bigramPrevID ?? prevID, surfaceID)
            if bigramPrevID != nil,
                !deniesBigramBorrow,
                !Self.multiClauseBigramPairDeniedID.contains(bigramPairKey),
                let directBigram = bigramCostByIDPair[bigramPairKey] {
                // 副詞(漢字も残す)のかな識別(とくに)は、直接の観測(とくに→お)があっても漢字(特に→お)の方が安ければそちらを
                // 使う(同じ語の別表記。auxTailForBigramBorrow の代用と対。とくにお願いします が 特に のままだった。3633)
                // かな先頭 seed の opt-in(やめる→止める。3639)も同じ代用
                var bigram = directBigram
                if let prevAuxTailID, let prevReading, let prevAuxTail,
                    Self.multiClauseAdverbKanaFirstKanjiByReading[prevReading] == prevAuxTail
                        || Self.multiClauseSeedKanaLeadOverrideKanjiByReading[prevReading] == prevAuxTail,
                    let aliasBigram = bigramCostByIDPair[MultiClauseSymbols.pairKey(prevAuxTailID, surfaceID)] {
                    bigram = min(bigram, aliasBigram)
                }
                if surfaceID == SID.EOS {
                    let fallback = (unigramCosts[Self.multiClauseEOSMarker] ?? 1619)
                        + Self.multiClauseBackoffCost
                    base = fallback + (bigram - fallback) / 2
                    // 言いさし・話題断片のかな助詞終わり(〜出すと、/〜だから 等)は Wikipedia の
                    // 「この語は文末に来ない」統計(と→EOS 3879 等)が断片入力と系統的に食い違い、
                    // 半減圧縮でも 出すと が ダスト(EOS1648)に負ける。かな助詞 prev の観測 EOS は
                    // fallback より重くしない(よ→EOS 等、安い側の観測信号は保つ)。
                    if Self.multiClauseCaseParticleSurfacesID.contains(prevID)
                        || Self.multiClauseFinalParticleReadingsID.contains(prevID)
                        || Self.multiClauseEOSNotSentenceFinalSuffixSurfacesID.contains(prevID) {
                        base = min(base, fallback)
                    }
                } else {
                    base = bigram
                    // 助詞の読みを持つ 1 字漢字(は→波/歯/刃、が→蛾、を→尾)は、bigram が
                    // 観測されていても読み別 word_cost を下限にする(2876)。短spanレア読み床は
                    // unigram の枝にしか無く、bigram が観測されていると迂回される。
                    // 青海→波 1341(青海波 の統計)で 青海+波 が 正解+は を跨いでいた
                    // (せいかいはめるろです→青海波メルロです。抜き取り検査)
                    if let wordCost, surface.count == 1, containsKanji(surface),
                        Self.multiClauseParticleReadingsForKanjiGuardID.contains(readingID) {
                        base = max(base, wordCost)
                    }
                }
            } else if !deniesBigramBorrow,
                let prevAuxTailID,
                let auxBigram = bigramCostByIDPair[MultiClauseSymbols.pairKey(prevAuxTailID, surfaceID)] {
                // 活用派生ノードの末尾助動詞トークンで bigram を代用(買わない→よ を ない→よ で評価)
                if surfaceID == SID.EOS {
                    let fallback = (unigramCosts[Self.multiClauseEOSMarker] ?? 1619)
                        + Self.multiClauseBackoffCost
                    base = fallback + (auxBigram - fallback) / 2
                } else {
                    base = auxBigram
                    // 借りた bigram にも会話的時相名詞のキャップを効かせる(3335)。もしかしてさいきん: もしかして の末尾 て で借りた
                    // bigram(て→細菌 5446 < て→最近 6048。〜して細菌 の記事統計)で もしかして細菌 が先頭だった(ユーザ報告)。
                    // 本物の直前語の bigram(細菌→が 等)には触れないので さいきんが→細菌が は保たれる
                    if let temporalCap = Self.multiClauseConversationalTemporalNounUnigramCapsByID[surfaceID] {
                        base = min(base, temporalCap)
                    }
                }
            } else if let unigram = unigramCostByID[surfaceID] {
                base = unigram + Self.multiClauseBackoffCost
                // 短spanレア読み床上げ(定数コメント参照): 表層 unigram はコーパスA単位分割の
                // 影響で語幹断片(見=4181)や別読みの頻出表層(店=みせ用途)、補助動詞由来の
                // かな断片(み)を過小評価する。短spanの漢字表層とかな識別(助詞類は除外)は
                // Sudachi の読み別コストとの max で評価して断片連鎖を防ぐ。
                // 辞書形述語(inflection_classes 登録)は床上げを免除(ノード定義コメント参照)。
                // 床上げの opt-in 免除(定数コメント参照)。seed 全体の免除は退行するため語別。
                if let wordCost,
                    !isDictionaryFormPredicate
                        || (Self.multiClauseRareReadingFloorForcedSurfacesByReadingByID[readingID]?
                            .contains(surface) ?? false),
                    !(Self.multiClauseRareReadingFloorExemptSurfacesByReadingByID[readingID]?
                        .contains(surface) ?? false),
                    reading.count <= Self.multiClauseRareReadingFloorMaxReadingCount
                        || (Self.multiClauseRareReadingFloorForcedSurfacesByReadingByID[readingID]?
                            .contains(surface) ?? false),
                    containsKanji(surface)
                        || (isKanaIdentity
                            && !isCurated
                            && !Self.multiClauseKanaIdentityFloorExemptReadingsID.contains(readingID)
                            // かなで書く言葉(すぐ/かなり/ここ 等。KanaSpellingTable)のかなは正当な高頻度かなで、断片ではない。
                            // 漢字(直ぐ wc 4938)を抑制/かな先頭にしたのに、かな(すぐ wc 8075)が床上げで漢字より高くなり、
                            // なのですぐきづく が なのです+具+気づく に割れていた(ユーザ報告 3630)。
                            // 形式名詞(とき/こと/よう)は述語の直後だけ漢字を下げる仲間なので外さない(時は金なり/赤ワイン用 が崩れた)。
                            // 副詞(漢字も残す)も漢字を下げないので外さない
                            && !Self.isKanaSpellingAlwaysKanaReading(reading)
                            // X.7(名詞以外の熟字訓 など)で漢字を抑制している読みも同じ(さすが/やはり は X.8 から移した語。4073)
                            && !activeCompoundReading.kanaFloorExemptReadings.contains(reading)) {
                    base = max(base, wordCost)
                } else if wordCost == nil,
                    Self.multiClauseRareReadingFloorForcedSurfacesByReadingByID[readingID]?.contains(surface) ?? false {
                    // 読み別コストの無い seed 供給(冊(さく))は未知語と同じ値まで床上げする(3648)
                    base = max(base, Self.multiClauseDictUnknownCost)
                }
                // 会話的時相名詞の unigram キャップ(定数コメント参照)。観測 bigram
                // (機能→が/細菌→が 等)には及ばない水準なので が 文脈は同音側が保たれる。
                if let temporalCap = Self.multiClauseConversationalTemporalNounUnigramCapsByID[surfaceID] {
                    base = min(base, temporalCap)
                }
                // 収穫底値(wc>=10000)の表層は unigram があっても信頼しない — その unigram
                // は別の主読みの統計で、レア読みがタダ乗りする(田中(でんちゅう12670)が
                // たなか 用途の4821、方面(かたも11000)が ほうめん 用途の4792 に乗って
                // 正解の区切りを奪う)。dictUnknown 分岐の底値降格と同じ水準へ床上げする。
                // seed 掲載語は人手選別のため免除(他の降格と同条件)。
                // 例外(2678): 収穫底値でも「その表層自身の主読み」かつ「LM がよく知る語」なら
                // 床上げしない。床上げの目的はレア読みのタダ乗り(田中=でんちゅう12670 が
                // たなか 用途の unigram 4821 に乗る)を防ぐことで、それは下の読み跨ぎ規則が
                // word_cost の読み間乖離で判定している。乖離ゼロ(=この読みが主読み)で
                // unigram も dictUnknown より安い実在語(賠償金 wc11179/uni6461、
                // 仕様書 wc13674/uni6386)は、Sudachi の連接コストが高いだけの正当な複合語。
                // 床上げすると 杯+賞金 や テストしよう+署 のような分割に必ず負ける
                // 読み5かな以上に限る: 短い読み(あった 等)は word_costs にその読みの行しか無い
                // 表層(熱田)でも乖離ゼロになり、除外が効きすぎる(あったが で 熱田が が2位に)。
                // ただし辞書形述語(活用表に載る動詞。向く wc10699/uni6325)は人手選別済みの実在語なので
                // 読みの長さを問わない(さかなにむく→魚に無垢 が先頭で 魚に向く が変種にも無かった。2839)
                // 漢字の行政地名(堺市/上尾市)は読み 4 字から認める(定数コメント参照。2886)
                // 漢字 3 字以上の全部漢字(思想家/歴史家/武道家)も読み 4 字から認める: 〜家/〜者 の複合は Sudachi が
                // 収穫底値(wc10000)でも LM にはよく出る(思想家 uni5382)。床 9500 のままだと 思想+か(9446)に負けて
                // 思想か/歴史科 が先頭だった(一括検査 3640b)。2 字の表層(熱田)は従来どおり 5 字から
                let isOwnMainReadingWellKnownCompound: Bool = {
                    guard reading.count >= 5 || isDictionaryFormPredicate
                        || (reading.count >= 4 && Self.isKanjiPlaceNameSurface(surface))
                        || (reading.count >= 4 && surface.count >= 3 && Self.isAllKanjiSurface(surface)),
                        let wordCost, let unigram = unigramCostByID[surfaceID],
                        unigram < Self.multiClauseDictUnknownCost,
                        let minWordCost = surfaceMinWordCostValue() else {
                        return false
                    }
                    return wordCost - minWordCost < Self.multiClauseCrossReadingUnigramGapThreshold
                }()
                if let wordCost,
                    wordCost >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor,
                    !isOwnMainReadingWellKnownCompound,
                    !isSeedListedValue() {
                    base = max(base, Self.multiClauseHarvestTierUnknownCost)
                }
                // 読み跨ぎ unigram 借用の一般遮断(定数コメント参照): この読みの word_cost が
                // 表層の全読み最安より大きく乖離していたら unigram は主読みの実績とみなし、
                // word_cost を下限にする(後(うしろ)→後ろ 等。読み3字以上のみ=≤2は短span床
                // 適用済み。単一読みの正直な高コスト語(解像度)は乖離0で無傷)。
                // 読み2字以下の辞書形述語は、上の短spanレア読み床の辞書形述語免除と本規則の
                // reading.count >= 3 の両方から漏れて借用が素通りする(居る(おる wc9381)が
                // 主読み いる(6049)用の unigram 6523 に乗る)。2923 でこの穴を塞ぐ案を実測したが
                // 該当16組(入る(いる)/守る(もる)/築く(づく)/退く(のく) 等)のうち 居る(おる)と
                // 打つ(ぶつ)は実勢のある読みで、床上げすると ここにおる→ここに折る、
                // かべをぶつ→壁を打つ が4位 の退行になる。塞いで直る不具合は無かった
                // (開き直すとな居るか は終助詞かなの減点側で是正済み)ため見送る。
                // 再挑戦するなら「実勢のある読み」を免除表で個別に外すことが前提
                if let wordCost,
                    reading.count >= 3,
                    let minWordCost = surfaceMinWordCostValue(),
                    wordCost - minWordCost >= Self.multiClauseCrossReadingUnigramGapThreshold,
                    !isSeedListedValue() {
                    base = max(base, wordCost)
                }
                // 生成既定コスト(定数コメント参照)のままの人名(名)読みは、その読みのコスト実証が
                // 無い。表層により安い別読みがあるなら unigram はそちらの実績なので借りさせず、
                // LM から見て未知語と同じ(dictUnknown)に置く。既定コスト 7500 を下限にするだけでは
                // 594 点しか動かず いつ+起きた+か(活用派生の定額 6400)を跨げなかった。
                // いつおきたか → いつ興隆 の是正(2923)
                if let wordCost,
                    wordCost == Self.multiClauseGeneratedVocabDefaultWordCost,
                    surface.count >= 2,
                    personNameKindsByReading[reading]?[surface] == "名",
                    let minWordCost = surfaceMinWordCostValue(),
                    wordCost - minWordCost >= Self.multiClauseGeneratedNameReadingCrossReadingGap,
                    !isSeedListedValue() {
                    base = max(base, Self.multiClauseDictUnknownCost)
                }
            } else if isInflectionDerived
                // する の否定かな形(しない 等)は (b) word_costs の かな識別(wc 9493、LM 未収録)として立ち、活用派生の
                // 合流が無いと dictUnknown(8700)になる。かな正書の述語なので派生と同じ価格付けにする
                // (しごとなんてしない→仕事なんて市内。定数コメント参照。2889)
                || (isKanaIdentity && Self.multiClauseKanaSuruNegativeIdentitiesID.contains(surfaceID)) {
                // 格助詞・複合助詞(には/では 等)の直後は述語が続くのが自然なので割引する。
                let prevAllowsInflectionDiscount =
                    Self.multiClauseCaseParticleSurfacesID.contains(prevID)
                    || Self.multiClauseCompoundParticlesID.contains(prevID)
                    || Self.multiClauseInflectionDiscountConjunctiveParticlesID.contains(prevID)
                    || Self.isParticleTailedAdverbialSurface(prev, reading: prevReading)
                // seed がかなを先頭に置く読み(にんじん)の、seed に無い漢字派生(任じん)には割引を与えない(定数コメント参照。3638)。
                // seed に並ぶ派生(なくて/無くて)は従来どおり(かねがなくて の 2 番め 金が無くて を保つ)
                let seedLeadsWithKana = !isKanaIdentity && Self.multiClauseSeedKanaLeadReadingsID.contains(readingID)
                    && (!isSeedListedValue() || Self.multiClauseSeedKanaLeadStrictReadingsID.contains(readingID))
                base = prevAllowsInflectionDiscount && !seedLeadsWithKana
                    ? Self.multiClauseInflectionAfterParticleCost
                    : Self.multiClauseInflectionDerivedOOVCost
            } else if isDictWord {
                base = Self.multiClauseDictUnknownCost
                // LM がトークン分割していて unigram を持たない日常語(その他 等。定数コメント参照)
                if let substitute = Self.multiClauseLMSplitCompoundUnigramSubstitutesByID[surfaceID] {
                    base = substitute
                }
                // 収穫底値ノードはさらに重く(定数コメント参照)。seed 掲載語(柚香 等、
                // wc が底値でも人手で代表に選んだ語)は単文節の降格と同様に免除する。
                if let wordCost,
                    wordCost >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor,
                    !isSeedListedValue() {
                    base = Self.multiClauseHarvestTierUnknownCost
                }
            } else {
                base = Self.multiClausePassthroughPerCharCost * reading.count
            }
            // 補助語彙(vin)の語ごとの値段の上限(定数コメント参照。3738)。収穫底値(語コスト 11000 の Gin/ソノマ)の床上げや
            // bigram の値より後に掛ける(3739。床上げの前に掛けると 9500 に戻され効いていなかった)
            if let supplementalCap = Self.multiClauseSupplementalWordCostCapsByID[surfaceID] {
                base = min(base, supplementalCap)
            }
            #if DEBUG
            // ワイン用語優先(デバッグ版専用。3805): 表の語は文の中でも一般語より先に(ドウロを擁します)。読みが 2 かな以下の語
            // (Gin=じん、Dão=だん)と日常語でもある語(帰還/発声)は表の側で外してある(普通の文が軒並み崩れる)
            // 判定は語(読み・表記・辞書の語か)だけで決まるので、語ごとに 1 回だけ求めて覚える。遷移のたびに読みの字数を数え、
            // 読みの先頭を切り出して表を引いていて、オンのとき 1 打鍵が 2ms(4%)遅かった(3827)
            if let wineTermPrioritySurfaces, !wineCapExemptForCurrentNode {
                let memoKey = (Int64(readingID) << 33) | (Int64(surfaceID) << 1) | (isDictWord ? 1 : 0)
                let isCapped: Bool
                if let known = wineTermCapMemo[memoKey] {
                    isCapped = known
                } else {
                    var value = isWineTermSurface(readingID: readingID, surfaceID: surfaceID, reading: reading, surface: surface)
                    if !value, isDictWord, !isKanaIdentity, reading.count >= 4 {
                        // 表の語で始まるもっと長い語(酒石酸)も同じ上限に。短い語(酒石)だけ安いと、長い語を割った経路が勝つ
                        // (しゅせきさんがおおい が 酒石+3+… だった。3809)
                        for prefixCount in WineTermPriority.inSentenceMinReadingCount..<reading.count {
                            if let heads = wineTermPrioritySurfaces[String(reading.prefix(prefixCount))],
                                heads.contains(where: { surface.count > $0.count && surface.hasPrefix($0) }) {
                                value = true
                                break
                            }
                        }
                    }
                    wineTermCapMemo[memoKey] = value
                    isCapped = value
                }
                if isCapped {
                    base = min(base, WineTermPriority.inSentenceWordCostCap)
                }
            }
            #endif
            // seed 先頭語のコスト救済(2662→2677): seed がその読みの先頭に指定した表層が、
            // seed 掲載の兄弟より LM で高い(または LM 未収録=dictUnknown)ために連文節で必ず
            // 負けるのを是正する。紫蘇(Wikipedia 未収録で 始祖 に負けた)、正解(Sudachi は
            // 正解6465<政界7140 なのに LM は 政界6236<正解6479 で 政界では が先頭だった)。
            // 人手宣言の並びを連文節のノードコストにも反映する(2665 の変種順と同じ思想)。
            // かな識別と seed順ボーナス持ち(おとく 等、既に人手調整済み)は対象外
            // LM 収録済みの表層にも効かせるのは opt-in の読みだけ(2677 で無条件にしたら
            // 位置から/占いしか/東京中 等7件が退行した。大域変更は revert して scoped 機構へ)
            // かな識別は原則対象外だが、opt-in の読み(やめる: seed がかな先頭)はかなも対象(かいしゃをやめる が 会社を止める だった。3639)
            if isDictWord,
                !isKanaIdentity || Self.multiClauseSeedFirstLMOverrideReadingsID.contains(readingID),
                base == Self.multiClauseDictUnknownCost
                    || Self.multiClauseSeedFirstLMOverrideReadingsID.contains(readingID),
                Self.multiClauseSeedOrderNounBonusesByReadingByID[readingID] == nil,
                let seedList = KanaKanjiSeedDictionary.seed[reading],
                seedList.first == surface {
                // かなは原則比較から外す(かな正書の読みを巻き込まない)。ただし seed がかなを 2 番目以降に明示している読み
                // (おすすめ: お薦め/お勧め/おすすめ。3263)は、かなより前に置く意図の宣言なのでかなも比べる
                let siblings = Array(seedList.dropFirst())
                let siblingCosts = store.wordLMUnigramCosts(for: Array(siblings))
                if let cheapest = siblingCosts.values.min() {
                    base = min(base, cheapest - 1)
                }
                // 観測 bigram にも同じ救済を効かせる(3246)。unigram だけ下げても、prev→兄弟 の bigram が
                // 観測されていると兄弟側は bigram(の→戦闘 4074)で立ち、先頭語は の→先頭 4404 のまま負ける
                // (のせんとう→の戦闘。ユーザ報告)。同じ prev からの兄弟の最安 bigram − 1 を上限にする
                if !prevIsBOS {
                    let cheapestSiblingBigram = siblings.compactMap { bigramCosts[prev + "\t" + $0] }.min()
                    if let cheapestSiblingBigram {
                        base = min(base, cheapestSiblingBigram - 1)
                    }
                }
            }
            // 活用派生ノードは OOV 信頼水準を上限にする。LM unigram に「実在するが高い」表層
            // (付けよう=7743)が、未収録の同族(着けよう=OOV 7200)より高く付いて基底順が
            // 逆転するのを防ぐ(きをつけよう→気を着けよう対策)。bigram が安ければそちらを尊重。
            if isInflectionDerived {
                let prevAllowsInflectionDiscount =
                    Self.multiClauseCaseParticleSurfacesID.contains(prevID)
                    || Self.multiClauseCompoundParticlesID.contains(prevID)
                    || Self.multiClauseInflectionDiscountConjunctiveParticlesID.contains(prevID)
                    || Self.isParticleTailedAdverbialSurface(prev, reading: prevReading)
                // seed がかなを先頭に置く読みの漢字派生(任じん)には割引を与えない(定数コメント参照。3638)。上の基礎コストと同じ除外
                let capSeedLeadsWithKana = !isKanaIdentity && Self.multiClauseSeedKanaLeadReadingsID.contains(readingID)
                    && (!isSeedListedValue() || Self.multiClauseSeedKanaLeadStrictReadingsID.contains(readingID))
                var cap = prevAllowsInflectionDiscount && !capSeedLeadsWithKana
                    ? Self.multiClauseInflectionAfterParticleCost
                    : Self.multiClauseInflectionDerivedOOVCost
                // 語幹 bigram 借用(stemHeadForBigramBorrow)。表層(治った)は LM に無く同族(直った)と
                // 一律の派生 OOV に並ぶので、語幹トークン(治っ)の入口 bigram が観測されていれば
                // 上限を backoff 分だけ下げ、未観測の同族より先に出す。借用値そのもの(に→あっ 2989)は
                // 使わない — ある/いる 等のかな動詞は語幹 bigram が桁違いに安く、生の値を通すと
                // 人に会った→人にあった に倒れる(2757 の検証)。観測の有無だけを兄弟間の順位に反映する
                // 前ノードが派生(置いて)なら表層は LM に無いので、出口側借用と同じく助動詞末尾
                // (て→あっ)でも観測を見る。片側だけ観測されて おいてあって(かな おいて はトークン)が
                // 置いてあって に勝つのを防ぐ
                if !prevIsBOS, !deniesBigramBorrow,
                    let stemHead = Self.stemHeadForBigramBorrow(of: surface),
                    bigramCosts[prev + "\t" + stemHead] != nil
                        || (prevAuxTail.map { bigramCosts[$0 + "\t" + stemHead] != nil } ?? false) {
                    cap -= Self.multiClauseBackoffCost
                }
                base = min(base, cap)
            }
            // 追加語彙/学習語彙は強い下限で優遇(自然な LM コストがより安ければそちらを尊重)。
            // ただし絵文字/記号のみの表層(sacoche の €/🇮🇳/₿ 等)は本文へ割り込ませないため優遇せず、
            // 列挙のみ(単文節候補としては到達可)。語形(かな/漢字/ラテン字を含む)だけ強化する。
            // 追加語彙は床(1500)で優遇するが、「短い断片が同じ開始位置のより長い辞書語を分断する」
            // ノード(ろー→ロー/raw。ろーぬ→ローヌ を分断)は床を与えず自然コスト(辞書/LM実勢、
            // 未収録=高コスト)にする。個別語ではなく断片の性質(供給側で判定)で ろーぬげんさん→
            // ロー脱げんさん 等の誤分割を抑止する。長い辞書語が無い正当な短語(やつ/気を)は床維持。
            // 単文節(ろー だけ入力→ロー/raw)は別経路なので従来どおり先頭に出る。
            // 句の登録語が手前の常用語を跨ぎ、その常用語が直前の漢字ノードと同じ位置から始まる(秒+気になる の 病気、
            // 言う+気がある の 勇気)ときも床を与えない(びょうきになる→秒気になる、ゆうきがある→言う気がある。定数コメント参照。
            // 3634-3635)。起きた+気がする の 滝(起きた の途中から)は位置が合わないので従来どおり床を保つ
            let isCrossedPhraseFromPrevStart = isPhraseCrossedFromPrevStart
                && !prevIsBOS && containsKanji(prev) && !prevIsKanaIdentity
            if isCurated, Self.isWordLikeSurface(surface), !isShortCuratedFragment, !isCrossedPhraseFromPrevStart {
                // 1 字漢字の curated(芯/夜/瓶/顔)は床 1500 でなく LM 水準を下限にする(2836)。単独供給のための登録が連文節では
                // 激安ノードになり、芯(1500)+だ+例 が 死んだ(派生 7200)+例 を跨いで しんだれいも→芯だ例も になっていた
                if surface.count == 1, containsKanji(surface), let unigram = unigramCostByID[surfaceID] {
                    base = min(base, max(Self.multiClauseCuratedWordCost, unigram + Self.multiClauseBackoffCost))
                } else {
                    base = min(base, Self.multiClauseCuratedWordCost)
                }
                // 漢字体言直後のかなコピュラ・クラスタ(だよね 等)で prev→だ/です の bigram が無いときは床を上げる
                // (定数コメント参照。3214)。助詞・述語の直後、かな識別/カタカナの直後は対象外
                if isKanaIdentity,
                    Self.multiClauseNounCopulaClusterReadingsID.contains(readingID),
                    !prevIsBOS, !prevIsKanaIdentity,
                    containsKanji(prev),
                    !prevIsInflectionDerived, !prevIsDictionaryFormPredicate,
                    !Self.multiClauseCaseParticleSurfacesID.contains(prevID),
                    !Self.multiClauseCompoundParticlesID.contains(prevID) {
                    // です 頭(ですね/ですよ)は prev→です が無くても prev→だ があればコピュラ適合の証拠とみなす(丁寧体は LM で薄い)
                    let hasHeadBigram = bigramCostByIDPair[MultiClauseSymbols.pairKey(prevID, SID.だ)] != nil
                        || (reading.startsWithLiteral("です")
                            && bigramCostByIDPair[MultiClauseSymbols.pairKey(prevID, SID.です)] != nil)
                    if !hasHeadBigram {
                        base += Self.multiClauseCopulaClusterNoHeadBigramPenalty
                    }
                }
            }
            // 複合助詞(かな表層)を単位ノードとして安価にクランプ。ただし基底の格助詞
            // (には→に/では→で)が直前語からの bigram で期待される時だけに限定する。
            // 便利→に は強 bigram(1427)なので には をクランプして 便利にはなった を通す一方、
            // たにた→で は bigram 未観測(unigram 2597)なので では はクランプせず、
            // で+はかったら(計ったら)の は始まり動詞分割を潰さない(たにたではかったら対策)。
            // 文頭(BOS 直後)も除外し でも→デモ/では→出は 等の巻き添えを防ぐ。
            // クランプ値は一律 1200 ではなく「基底の格助詞の bigram+係助詞ぶん」を下限にする。一律だと
            // 日→と 2746 でも 日とも が 1200 になり、ほかのひとも が 他の日とも(人→も 1987)に化ける(2820)
            if !prevIsBOS,
                isKanaIdentity,
                Self.multiClauseCompoundParticlesID.contains(surfaceID),
                let baseParticleBigram = bigramCosts["\(prev)\t\(String(surface.dropLast()))"] {
                base = min(base, max(Self.multiClauseCompoundParticleCost, baseParticleBigram + Self.multiClauseCompoundParticleBindingParticleCost))
            }
            // 文頭の接続詞 でも/では(かな)。LM unigram が無く、文頭ではクランプもされず素通り 14000 になっていた(定数コメント参照。2823)
            if prevIsBOS, isKanaIdentity,
                Self.multiClauseSentenceInitialKanaConjunctionsID.contains(surfaceID) {
                base = min(base, Self.multiClauseSentenceInitialKanaConjunctionCost)
            }
            // カタカナ名詞直後の 1 字 な(フランスな)。定数コメント参照(2823)
            if surfaceID == SID.な, readingID == SID.な, prev.count >= 2, Self.isKatakanaString(prev) {
                base = min(base, Self.multiClauseKatakanaNounNaCost)
            }
            // っぽい族(名詞接尾)は体言直後を安価にクランプ(赤+っぽく/子供+っぽい。2650)。
            // かな素通り扱いだと1字7000で経路が組めない。BOS直後は対象外
            if isKanaIdentity,
                Self.multiClausePpoiFamilySurfacesID.contains(surfaceID),
                !prevIsBOS {
                base = min(base, Self.multiClausePpoiAfterNounCost)
            }
            // 名詞化節 のが/のは/のを/のも/のに は述語形直後のみ安価にクランプ(定数コメント参照)。
            // かなのままの直前(とうきょう)は語尾の文字(う)だけでは述語と言えないので、活用派生・辞書形の述語か、
            // 読みが動詞・形容詞として辞書にある かな(いる)に限る
            // (とうきょうのものよね が とうきょう+のも+のよね に崩れていた。3615、ユーザ報告)
            if !prevIsBOS,
                isKanaIdentity,
                Self.multiClauseNominalizerSurfacesID.contains(surfaceID),
                hasPredicateTail(prevID, prev),
                !prevIsKanaIdentity || prevIsInflectionDerived || prevIsDictionaryFormPredicate
                    || Self.multiClauseKanaAuxiliaryPredicateSurfacesID.contains(prevID)
                    || store.hasPredicateInflectionClass(reading: prev) {
                base = min(base, Self.multiClauseNominalizerAfterPredicateCost)
            }
            // 漢字名詞(2 字以上)+複数の たち(地面師たち/友達たち)。LM に 名詞→たち の連接が無い語(地面師)は
            // たち が割高になり し+た+値 に負けていた。直前が述語・かな・1 字でないときだけクランプ(気立ち/手立ち を守る。3633)
            if isKanaIdentity, !prevIsBOS, !prevIsKanaIdentity, !prevIsInflectionDerived,
                Self.multiClausePluralSuffixKanaReadingsID.contains(readingID),
                prev.count >= 2, prev.last.map(Self.isKanjiCharacter) ?? false {
                base = min(base, Self.multiClausePluralSuffixAfterNounCost)
            }
            // 連体詞(こういう/そういう 等)直後の準体助詞 の(こういうの+見かけたら)。
            // のみ(飲み)始まりの別分割が bigram で先行するため、の を名詞化節と同じ水準に
            // クランプして正しい区切りを通す(こういうのみかけたら 対策。2535)。
            // こういう は単一ノードでなく こう+いう の2ノードで来るため、prev は いう も対象
            // (X+いう+の の言い回し「〜というの」も同じ名詞化で正当)。
            if !prevIsBOS,
                surfaceID == SID.の,
                readingID == SID.の,
                prevID == SID.いう || Self.multiClausePrenominalAdjectivalSurfacesID.contains(prevID) {
                base = min(base, Self.multiClauseNominalizerAfterPredicateCost)
            }
            // 願望の ほしい/欲しい は て形等の述語直後が正書(買ってほしい)。名詞直後
            // (勝手ほしい)は「が」の脱落形でしか成立せず不自然なので減点する
            // (かってほしい の変種枠を 勝手ほしい が潰し、勝ってほしい が入れない対策)。
            if readingID == SID.ほしい,
                !prevIsBOS,
                !prevIsInflectionDerived,
                !prevIsDictionaryFormPredicate,
                !(hasPredicateTail(prevID, prev)) {
                penaltyForNounHoshii = Self.multiClauseNounHoshiiPenalty
            }
            // て形の後ろの ほしい は補助動詞でかな(買ってほしい)。文頭の 欲しい への seed 加点(3768、300)をここで打ち消す
            if readingID == SID.ほしい, surface.isLiteral("欲しい"),
                prev.endsWithLiteral("て") || prev.endsWithLiteral("で") {
                penaltyForNounHoshii += Self.multiClauseSeedOrderNounBonusesByReading["ほしい"] ?? 0
            }
            // て形直後の授受補助動詞(使ってくれない/してくれてる 等)はかなが正書。紅(名詞
            // くれない)や 暮れてる が繰り上がるのを、かな識別を安価にして防ぐ。prev が て/で
            // 終わり(て形)限定。
            // 〜てある(入れてあった)の ある も同じ(3572。会った/合った と同点で文字コード順に負けていた)。〜てくる(出てきた)も同じ(3573)
            if isKanaIdentity,
                Self.isTeBenefactiveAuxiliaryReading(reading) || Self.multiClauseTeAruAuxiliaryReadings.contains(reading)
                    || Self.multiClauseTeKuruAuxiliaryReadings.contains(reading),
                !prevIsBOS,
                (prev.endsWithLiteral("て") || prev.endsWithLiteral("で")) {
                base = min(base, Self.multiClauseKanaAdverbCost)
            }
            // て形直後の くる の漢字(来た/北)を下げる(定数コメント参照。3798)
            if !isKanaIdentity, !prevIsBOS, Self.multiClauseTeKuruAuxiliaryReadingsID.contains(readingID),
                prev.endsWithLiteral("て") || prev.endsWithLiteral("で") {
                if surfaceID == SID.北 {
                    base += Self.multiClauseTeKuruNorthPenalty
                } else if surface.startsWithLiteral("来") {
                    base = max(base, Self.multiClauseKanaAdverbCost + Self.multiClauseTeKuruKanjiMargin)
                }
            }
            // の+方が(定数コメント参照。3799)
            if readingID == SID.ほうが, surfaceID == SID.方が, prevID == SID.の {
                base -= Self.multiClauseHouGaKanjiAfterNoBonus
            }
            // 〜化+など、〜中+や(定数コメント参照。3800)
            if readingID == SID.など, isKanaIdentity, prev.count >= 3, prev.endsWithLiteral("化") {
                base -= Self.multiClauseNadoAfterKaSuffixBonus
            }
            if readingID == SID.や, isKanaIdentity, prevID == SID.中 {
                base -= Self.multiClauseYaAfterChuuSuffixBonus
            }
            // に+沿う(川に沿って/道に沿った)は漢字を先に(かな そって/そった と同点で かな が先だった。3800、一括検査 3767)
            if prevID == SID.に, isInflectionDerived, surface.startsWithLiteral("沿"), reading.startsWithLiteral("そ") {
                base -= Self.multiClauseHouGaKanjiAfterNoBonus
            }
            // 述語の直後・文頭の 自体 を下げる(定数コメント参照。3798)
            if readingID == SID.じたい, surfaceID == SID.自体,
                prevIsBOS || prevIsDictionaryFormPredicate || prevIsInflectionDerived
                    // かなの形容詞(やばい/ひどい)は述語の印が付かない
                    || (prevIsKanaIdentity && prev.count >= 3 && prev.endsWithLiteral("い")) {
                base += Self.multiClauseJitaiAfterPredicatePenalty
            }
            // 様態の そう(かな)は形容動詞語幹の直後が正書(便利そう/元気そう/静かそう)。
            // 形容動詞かどうかは LM の分布で判定する: prev→な の bigram コストが十分低い
            // (便利→な491/静か→な425/元気→な1129 等、強い連体接続)ことが「形容動詞語幹」の
            // 証拠。単なる名詞の偶発的 →な(馬→な2944 等)は閾値で除外する — でないと
            // 馬+そう が誤クランプされ 旨そう(い形容詞派生)を潰す(うまそうではある→馬そう…)。
            // な はラティスの隣接ペア先読みに載らないため store の点クエリ(キャッシュ済み)で引く。
            if isKanaIdentity,
                readingID == SID.そう,
                !prevIsBOS,
                let naCost = store.wordLMBigramCost(prev: prev, cur: "な"),
                naCost <= Self.multiClauseNaAdjectiveBigramThreshold {
                base = min(base, Self.multiClauseNominalizerAfterPredicateCost)
            }
            // 名詞化の さ も同じゲート(謙虚さ/便利さ)。形容動詞語幹+さ は正書だが、
            // サ変名詞+さ(検挙さ 等)は非文法。prev→な の実績がある語幹の直後だけ
            // さ を安価化して、けんきょさ→検挙さ の乗っ取りを防ぐ(2543)。
            // さ は元から安い(1200のクランプでは語幹の unigram 差 検挙6325 vs 謙虚7005 を
            // 跨げない)ため専用の強い値を使う。
            if surfaceID == SID.さ,
                readingID == SID.さ,
                !prevIsBOS,
                let naCost = store.wordLMBigramCost(prev: prev, cur: "な"),
                naCost <= Self.multiClauseNaAdjectiveBigramThreshold {
                base = min(base, Self.multiClauseNaAdjectiveSaCost)
            }
            // 形容動詞語幹の直後の疑問の終助詞 かな/かも/かしら(変かな/綺麗かも)も述語の直後と同じ値に(3725、ユーザ報告)。
            // 変→かな は LM の観測が無く 7276 で、活用派生の 経ん(述語クランプ 1200 付き)+かな に負けて そんなにへんかな が
            // そんなに経んかな だった。形容動詞かは そう/さ と同じく prev→な の実績で見る。名詞+けど のような非文を作らないよう か で始まるものだけ
            if isKanaIdentity, reading.count >= 2, reading.startsWithLiteral("か"),
                Self.multiClauseFinalParticleReadingsID.contains(readingID),
                !prevIsBOS, !prevIsKanaIdentity,
                let naCost = store.wordLMBigramCost(prev: prev, cur: "な"),
                naCost <= Self.multiClauseNaAdjectiveBigramThreshold {
                base = min(base, Self.multiClauseFinalParticleAfterPredicateCost)
            }
            // 説明・詠嘆の のね/のよ は辞書形述語(ノードフラグ)直後のみ安価にクランプ
            // (定数コメント参照)。表層末尾文字では名詞 思い と形容詞 重い を区別できない
            // ため、こちらは inflection_classes 由来のフラグでゲートする。
            if isKanaIdentity,
                Self.multiClauseExplanatoryFinalSurfacesID.contains(surfaceID),
                prevIsDictionaryFormPredicate || prevIsInflectionDerived {
                // 活用派生(た形/て形: 置いたのよ/食べたのね)直後も説明・詠嘆の正書。
                // 名詞(思い 等)は活用派生ノードにならないため誤爆しない(2434)
                base = min(base, Self.multiClauseNominalizerAfterPredicateCost)
            }
            var penalty = 0
            // 命令形(え段)+格助詞 込みの活用供給ノード(嗅げに 等)は非文なので減点(2644)。
            // OOV定額(7200)がスパン長に依らず、嗅げに が 影+に(7296)を僅差で跨いでいた。
            // base 側だと直後のOOV上限クランプで消されるため penalty で加算する。
            // 連用形+に(買いに)は い段なので無傷。引用の と(読めと)は文法的なので対象外。
            if isInflectionDerived, !isKanaIdentity, reading.count >= 3,
                let impTail = reading.last,
                Self.multiClauseImperativeBannedTailParticles.contains(impTail),
                let impMora = reading.dropLast().last,
                Self.multiClauseERowKanaCharacters.contains(impMora) {
                penalty += Self.multiClauseImperativeParticlePenalty
            }
            // 指示語+って の 1 ノード活用供給(それって→剃れって/反れって)。かな それ+って(9897)より OOV 定額(7200)が
            // 安く 先頭になっていた(それっておいしくない。ユーザ報告 3568)
            if isInflectionDerived, !isKanaIdentity, Self.multiClauseDemonstrativeTteReadings.contains(reading) {
                penalty += Self.multiClauseImperativeParticlePenalty
            }
            // 活用派生の え段終わり(命令形 抱け/書け、一段の連用 食べ)の直後の終助詞 か(か/かー/かな/かなー)は非文。
            // だけかー が 抱け+かー になっていた(ユーザ報告 3262)。名詞+か(丈か)や 連用形+か(行きか)は無傷
            let isQuestionKaAfterERowDerived = isKanaIdentity && surface.startsWithLiteral("か")
                && Self.multiClauseQuestionKaClusterSurfaces.contains(surface)
                && prevIsInflectionDerived && !prevIsKanaIdentity
                && (prevReading?.last.map { Self.multiClauseERowKanaCharacters.contains($0) } ?? false)
            if isQuestionKaAfterERowDerived {
                penalty += Self.multiClauseImperativeParticlePenalty
            }
            // 副助詞 だけ も 命令形(え段)の直後には付かない。それだけで が 剃れ+だけ+で(剃る の命令形)になっていた
            // (それだけでみるきなくなる。ユーザ報告 3565)。それ→だけ の bigram(2361)より 未観測の 剃れ→だけ(400)が安かった
            let isDakeAfterERowDerived = isKanaIdentity && surface.isLiteral("だけ")
                && prevIsInflectionDerived && !prevIsKanaIdentity
                && (prevReading?.last.map { Self.multiClauseERowKanaCharacters.contains($0) } ?? false)
            if isDakeAfterERowDerived {
                penalty += Self.multiClauseImperativeParticlePenalty
            }
            // 断定の だ/です も 命令形の直後には付かない(わけだった の 湧けだった、かけだった の 書けだった。4253、ユーザ指摘)。
            // 名詞になる 焼け/負け/掛け は辞書の語なので派生ノードにならない。て形は除く
            if isKanaIdentity, Self.multiClauseCopulaSurfaces.contains(surface),
                prevIsInflectionDerived, !prevIsKanaIdentity,
                let prevLast = prevReading?.last, prevLast != "て", prevLast != "で",
                Self.multiClauseERowKanaCharacters.contains(prevLast), !prev.endsWithLiteral("始め") {
                penalty += Self.multiClauseImperativeParticlePenalty
            }
            // 格助詞(で/に/を/が/は/へ/も)も 命令形・仮定形(え段)の直後には付かない。あれはあれでいい が あれは有れでいい
            // (有る の 有れ+で)だった(3726、ユーザ報告)。あれ→で は観測(2907)が未観測の 有れ→で(2597)より高かった。
            // て形(書いて/読んで)は除く(行ってでも)
            if isKanaIdentity, surface.count == 1,
                Self.multiClauseImperativeBannedTailParticles.contains(surface.first!) || surfaceID == SID.で,
                prevIsInflectionDerived, !prevIsKanaIdentity,
                let prevLast = prevReading?.last, prevLast != "て", prevLast != "で",
                Self.multiClauseERowKanaCharacters.contains(prevLast),
                // 〜始め(打ち始め/書き始め)は一段の連用形で、名詞として は/が が付く(3739、ユーザ報告: うちはじめは が うち初めは だった)
                !prev.endsWithLiteral("始め") {
                penalty += Self.multiClauseImperativeParticlePenalty
            }
            // 終止形の動詞(見る/やる/行く)の直後の きなく…/きた… は 気(見る気なくなる/やる気がない)で、一段 着る の活用形
            // (着なくなる)が動詞の終止形に直接続く文は無い。かな みる の直後は OOV 定額の 着なくなる(7200)が
            // みる→気 の bigram 欠落(6164)より安く、見る着なくなる になっていた(それだけでみるきなくなる。ユーザ報告 3566)
            if isInflectionDerived, !isKanaIdentity, surface.startsWithLiteral("着"), reading.startsWithLiteral("き"),
                prevIsDictionaryFormPredicate
                    || (prevIsKanaIdentity && (prevReading?.count ?? 0) >= 2
                        && (prevReading?.last.map { "るくぐうすつぬぶむ".contains($0) } ?? false)) {
                penalty += Self.multiClauseKiruAfterDictionaryFormVerbPenalty
            }
            // 終止形動詞の直後の 気(見る気/やる気/行く気。連体形+名詞)。bigram が無い動詞が多く(見る→気/気→なくなる 欠落)、
            // OOV の 水松着なくなった(8700)に負けていた。活用語尾の かな みる も同様に扱う(3566)
            if surface.isLiteral("気"), reading.isLiteral("き"), !isKanaIdentity,
                prevIsDictionaryFormPredicate
                    || (prevIsKanaIdentity && (prevReading?.count ?? 0) >= 2
                        && (prevReading?.last.map { "るくぐうすつぬぶむ".contains($0) } ?? false)) {
                penalty -= Self.multiClauseKiAfterDictionaryFormVerbBonus
            }
            // 着く(到着)は 〜に/へ/まで つく。それ以外の直後(区別つく/気がつく/身につく…の 付く)では 着 を後ろに(3270)。
            // つく の seed は 着く 先頭(つきました=着きました、3251)なので、文脈で 付く に譲る
            if isInflectionDerived, !prevIsBOS, reading.startsWithLiteral("つ"), surface.startsWithLiteral("着"),
                !Self.multiClauseArrivalParticleSurfaces.contains(prev) {
                penalty += Self.multiClauseArrivalVerbWithoutDestinationPenalty
            }
            // 名詞+「助詞と同音の一字漢字で始まる活用形」(テスト+派しなくて/破しなくて)は、名詞+助詞+する の取り違え(3294)。
            // 一字のサ変・す動詞(派する/破す/課す…)の活用形が、読みの頭の助詞(は/が/を/に/も/で/と/へ)を飲み込んで
            // 1 ノードで安く立つ。後ろが動詞なら助詞で切るのが自然なので減点する
            if isInflectionDerived, !prevIsInflectionDerived, surface.count >= 2,
                let head = surface.unicodeScalars.first, (0x4E00...0x9FFF).contains(head.value),
                surface.unicodeScalars.dropFirst().allSatisfy({ (0x3041...0x3096).contains($0.value) }),
                // 一字のサ変・す動詞の形(派しない/破した/課す)だけ。取って/払って/入った 等の普通の動詞は除く
                // 文頭の和語の 〜す の動詞(話す/外す/戻す)は対象外。頭の は/も が助詞ではないのに減点され、はなしなさい が
                // は+成しなさい だった(3954)。漢字の読みの長さでは分けられない(博す=はく+す は一字のサ変で、白紙に戻って が
                // 博しに戻って になった)。名詞の直後(砂糖+話しで)は元のまま減点する
                let surfaceHead = surface.first, !(prevIsBOS && Self.multiClauseNativeSuVerbHeads.contains(surfaceHead)),
                let second = surface.dropFirst().first, Self.multiClauseSuruVerbSecondCharacters.contains(second),
                let readingHead = reading.first, Self.multiClauseParticleHeadCharacters.contains(readingHead),
                let prevTail = prev.unicodeScalars.last, !(0x3041...0x3096).contains(prevTail.value) {
                penalty += Self.multiClauseParticleSwallowingKanjiVerbPenalty
            }
            // 活用派生の て/で 形の直後のカタカナ語(されて+ナイト)は、打ち消しの ない+と の取り違え(3286)。
            // て形に助詞なしで外来語名詞が続く文は稀なので減点する
            // (されて のように辞書にある かな の て形や、さ/れ/て と刻まれた て も対象。で 終わりは まで/ので を巻き込むので活用派生だけ)
            if Self.isKatakanaString(surface), surface.count >= 2, let prevLast = prev.last,
                (prevIsInflectionDerived && (prevLast == "て" || prevLast == "で"))
                    || (prevLast == "て" && prev.allSatisfy { ("ぁ"..."ゖ").contains($0) }) {
                penalty += Self.multiClauseKatakanaAfterTeFormPenalty
            }
            // 名詞の直後の かな せい/こう(定数コメント参照。3269/3397)。助詞・述語の直後、かな語の直後は対象外
            if isKanaIdentity, Self.multiClauseKanaSuffixAfterNounSurfaces.contains(surface), !prevIsBOS, !prevIsKanaIdentity,
                !prevIsInflectionDerived, !prevIsDictionaryFormPredicate,
                containsKanji(prev) || Self.isKatakanaString(prev),
                !Self.multiClauseCaseParticleSurfacesID.contains(prevID) {
                penalty += Self.multiClauseKanaSeiAfterNounPenalty
            }
            // 名詞の直後の接尾辞 港(定数コメント参照。3397)。条件は上の かな せい/こう と同じ
            // 橋 は読み ばし のときだけ(読み はし の 橋 まで上げると わたしはし が 私橋 になった。4215)
            if !isKanaIdentity, Self.multiClauseNounSuffixAfterNounBonusSurfaces.contains(surface), !prevIsBOS, !prevIsKanaIdentity,
                !prevIsInflectionDerived, !prevIsDictionaryFormPredicate,
                containsKanji(prev) || Self.isKatakanaString(prev),
                !Self.multiClauseCaseParticleSurfacesID.contains(prevID),
                !surface.isLiteral("橋") || reading.isLiteral("ばし") {
                penalty -= Self.multiClauseNounSuffixAfterNounBonus
            }
            // 形式名詞の直後の ある の漢字表層(聞いたこと会った。定数コメント参照。3262)
            if !isKanaIdentity, reading.startsWithLiteral("あ"),
                let head = surface.first, Self.multiClauseExistentialAruKanjiHeads.contains(head),
                prevIsKanaIdentity, Self.multiClauseFormalNounKanaReadings.contains(prev) {
                penalty += Self.multiClauseExistentialAruKanjiAfterFormalNounPenalty
            }
            // 打ち消しの ないで は動詞未然形直後のかなが正書(遅刻しないでね)。
            // 凪いで/薙いで/和いで(風が凪いで 等の正当な動詞)が活用派生直後に立って
            // 遅刻し凪いでねー を作るのを防ぐ(ユーザ報告 2645)。名詞・助詞直後は無傷
            if readingID == SID.ないで, !isKanaIdentity,
                prevIsInflectionDerived || prev.endsWithLiteral("し") {
                penalty += Self.multiClauseImperativeParticlePenalty
            }
            // 願望の たい も同様: 動詞連用直後の漢字化(対/態/体)は非文
            // (したいところだが→し対ところだが。ユーザ報告 2649)。名詞直後の
            // 対(巨人対阪神)は prev が連用形でないため無傷
            if readingID == SID.たい, !isKanaIdentity,
                prevIsInflectionDerived || prev.endsWithLiteral("し") {
                penalty += Self.multiClauseImperativeParticlePenalty
            }
            // いう の未然形はかなより 言わ〜(定数コメント参照。2881)
            if isInflectionDerived, isKanaIdentity, reading.startsWithLiteral("いわ") {
                penalty += Self.multiClauseKanaIrrealisIuPenalty
            }
            // bigram 未観測ペアの補完(定数コメント参照)。観測が無いと unigram 差だけで
            // 決まり、文として成立しない組み合わせが勝つ(柔らかくて農耕 等。2564)
            // 組の加点は本当の直前の語(文頭なら BOS)で引く。直前のラテン文字の語は bigram の参照にだけ使う
            if let bonus = Self.multiClauseBigramPairBonusesID[MultiClauseSymbols.pairKey(prevID, surfaceID)] {
                penalty -= bonus
            }
            // 接尾の がる を単独の動詞として活用したかな(がりそう/がって/がらない)は語として立たない。形容詞+がる は
            // 寒がり/欲しがり のように語幹ごと 1 ノードで出る。フリックがりそう が フリック+がりそう(が+理想 より安い)だった
            // (ユーザ指摘 4001: 欲しがる はあるが フリックがる は無い)
            if isInflectionDerived, isKanaIdentity, reading.first == "が",
                Self.multiClauseStandaloneGaruKanaPrefixes.contains(where: { reading.hasPrefix($0) }) {
                penalty += Self.multiClauseStandaloneGaruKanaPenalty
            }
            // 疑問の連体詞 どの の直後の名詞(定数コメント参照。3720)。辞書語で活用派生・辞書形述語でないもの。
            // かなの表層は 3 字以上だけ(どの+も の助詞を上げない。ぶどう は対象)
            // 言語モデルの記録が少ないほかの連体詞(どういう/こんな/いろんな)の直後も同じ。こちらは言語モデルにある語か登録語だけ(定数コメント参照。4271)
            if isDictWord, !isInflectionDerived, !isDictionaryFormPredicate,
                !isKanaIdentity || reading.count >= 3,
                prevID == SID.どの
                    || ((isCurated || unigramCostByID[surfaceID] != nil)
                        && !Self.multiClauseFormalNounKanaReadingsID.contains(readingID)
                        && !Self.multiClauseKanaNounsAfterAdnominalReadings.contains(reading)
                        && (Self.multiClausePrenominalAdjectivalSurfacesID.contains(prevID)
                            || Self.multiClauseDemonstrativeSurfacesID.contains(prevID))) {
                penalty -= Self.multiClauseDonoNounBonus
            }
            // 名詞(漢字・カタカナの語)の直後の なみ は接尾の 並み、次に 並(定数コメント参照。3725)
            if readingID == SID.なみ, surfaceID == SID.並み || surfaceID == SID.並, !prevIsBOS, !prevIsKanaIdentity,
                Self.isAllKanjiSurface(prev) || Self.isKatakanaString(prev) {
                penalty -= surfaceID == SID.並み ? Self.multiClauseNounSuffixNamiBonus : Self.multiClauseNounSuffixNamiBonus - 500
            }
            // その分(ぶん)の直後の形容動詞と形容詞の終止形(定数コメント参照。3726)
            if isBunFollowedByAdjective(prevID: prevID, prevReadingID: prevReadingID, surface: surface, isKanaIdentity: isKanaIdentity,
                                        isInflectionDerived: isInflectionDerived, isDictionaryFormPredicate: isDictionaryFormPredicate) {
                penalty -= Self.multiClauseBunPredicateBonus
            }
            // 連用形(活用派生)直後の すぎ は 過ぎ/すぎ。杉/椙 を減点(定数コメント参照。2823)
            // 受身・使役のかな助動詞(られ/れ/させ/され)で切れた連用形の後ろも同じ(間違え+られ+すぎ の 3 分割経路)
            if readingID == SID.すぎ, !Self.multiClauseSugiSuffixSurfacesID.contains(surfaceID),
                prevIsInflectionDerived || (prevIsKanaIdentity && Self.multiClauseContinuativeAuxKanaSurfacesID.contains(prevID)) {
                penalty += Self.multiClauseSugiOtherAfterDerivedPenalty
            }
            // 辞書形述語(ある/する/行く)の直後に助詞なしで活用派生の述語が続く(ある鳴らさせて)のは非文。形式名詞化
            // (できる限り/する度)は除く(定数コメント参照。2823)
            if prevIsDictionaryFormPredicate, isInflectionDerived, !prevIsBOS,
                !Self.multiClauseFormalNounKanaReadingsID.contains(readingID),
                !Self.multiClausePredicateAdjacentContinuativeNounReadingsID.contains(readingID) {
                penalty += Self.multiClausePredicateAdjacentDerivedPenalty
            }
            // が を落とした口語の 名詞+ない(返事ない/時間ない)。名詞→が の bigram が強い名詞の直後に限る(定数コメント参照。2823)
            // 1 字の名詞(皮/事)は除外 — 買うか買わないか→買うか皮ないか、押したことない→押した事ない を作った
            if surfaceID == SID.ない, readingID == SID.ない,
                !prevIsInflectionDerived, !prevIsDictionaryFormPredicate, !prevIsKanaIdentity,
                !prevIsBOS, prev.count >= 2, containsKanji(prev),
                // 〜がない と言わない名詞(勝手)は外す(定数コメント参照。4014)
                !Self.multiClauseGaDropNaiExcludedNouns.contains(prev),
                // が はラティスの隣接ペア先読みに載らないので store の点クエリ(キャッシュ済み。そう/さ の な と同型)
                let gaBigram = store.wordLMBigramCost(prev: prev, cur: "が"),
                gaBigram < Self.multiClauseGaDropNaiMaxGaBigram {
                penalty -= Self.multiClauseGaDropNaiBonus
            }
            // を を落とした口語の カタカナ名詞+漢字動詞(ログ取って/データ取って/メモ取って)。名詞→を の bigram が強い名詞の
            // 直後に限る(定数コメント参照。2828)。漢字名詞まで広げると 機能+値上がりした/土地+似合った/規約+煮そう のような
            // 誤分割を後押しした(全網で 8 件退行)ので、語境界が明確なカタカナ語だけ
            // 動詞は漢字始まりに限る(3529、ユーザ報告: ぱすぽーとはもってるよ→パスポートハモってるよ)。カタカナ語幹の
            // 派生(ハモってる)まで割り引くと、は+持ってる(1687+5000)を 1 ノードの ハモってる(5700)が抜いた。
            // ログ取って 型の対象は漢字動詞なので、カタカナ語幹は元から想定外
            if isInflectionDerived, !isKanaIdentity,
                surface.unicodeScalars.first.map({ (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }) == true,
                !prevIsInflectionDerived, !prevIsDictionaryFormPredicate, !prevIsKanaIdentity,
                !prevIsBOS, prev.count >= 2,
                Self.isKatakanaString(prev),
                !Self.multiClauseWoDropIntransitiveReadingPrefixes.contains(where: { reading.hasPrefix($0) }),
                // 読みが は で始まる動詞(早めた/話した)は 名詞+は+動詞 と区切りが競合する。たばこはやめたよ が タバコ早めたよ、
                // げーむはやめた が ゲーム早めた だった(3727、ユーザ報告)
                !reading.startsWithLiteral("は"),
                let woBigram = store.wordLMBigramCost(prev: prev, cur: "を"),
                woBigram < Self.multiClauseWoDropVerbMaxWoBigram {
                penalty -= Self.multiClauseWoDropVerbBonus
            }
            // 辞書形述語+気(入る気/行く気/帰る気。定数コメント参照。3532)
            if surfaceID == SID.気, readingID == SID.き, prevIsDictionaryFormPredicate {
                penalty -= Self.multiClauseIntentionKiAfterPredicateBonus
            }
            // 方向・位置の 1 字漢字(下/上/左/右/前/後…)+カタカナ語(フリック/スワイプ/ページ)は複合名詞。
            // した は し+た(bigram 547)の動詞がかな名詞 下(4332)より安く、したふりっく が したフリック
            // (連体修飾)になっていた(ユーザ報告 2820)。上/左/右 は動詞に割れないので元から通る
            if Self.multiClauseDirectionalPrefixSurfacesID.contains(prevID),
                // 接頭辞用法の読みのときだけ(定数コメント参照。2876)
                prevReading.map({ Self.multiClauseDirectionalPrefixReadingsByID[prevID]?.contains($0) ?? false }) ?? false,
                reading.count >= 3, Self.isKatakanaString(surface) {
                penalty -= Self.multiClauseDirectionalPrefixKatakanaCompoundBonus
            }
            // 色語の直後の がかった(seed かなノード)を優先: みどり/青海(かな識別・同音地名)+がかった より
            // 緑/青み+がかった を採る(定数コメント参照。2731)
            if reading.startsWithLiteral("がか"), isKanaIdentity,
                Self.multiClauseColorTintStemSurfacesID.contains(prevID) {
                penalty -= Self.multiClauseColorTintStemBeforeGakaruBonus
            }
            // 格助詞 が/を の直後の は/も/が/を(定数コメント参照。2740)
            if isKanaIdentity, surfaceID == SID.は || surfaceID == SID.も || surfaceID == SID.が || surfaceID == SID.を,
                Self.multiClauseCaseParticleEndingPhrasesID.contains(prevID),
                (prevReading ?? "").hasSuffix(String(prev.last!)) {
                penalty += Self.multiClauseParticleAfterCaseParticlePenalty
            }
            // かな のか の直後の漢字名詞(定数コメント参照。2736)
            if prevID == SID.のか, prevReadingID == SID.のか,
                isDictWord, !isInflectionDerived, !isDictionaryFormPredicate,
                !isKanaIdentity, containsKanji(surface) {
                penalty += Self.multiClauseNounAfterNokaPenalty
            }
            // 連体の な の直後の述語(定数コメント参照。2731)
            if isDictionaryFormPredicate || isInflectionDerived,
                !prevIsBOS,
                prev.count >= 2, prev.endsWithLiteral("な"), containsKanji(prev) {
                penalty += Self.multiClausePredicateAfterAttributiveNaPenalty
            }
            // 名詞+まち は接尾 待ち(定数コメント参照。2723)。前の語→町/街 が観測済み(地名)なら触らない
            if readingID == SID.まち, surfaceID == SID.待ち,
                !prevIsBOS,
                !prevIsInflectionDerived,
                prev.count >= 2, containsKanji(prev),
                bigramCosts[prev + "\t町"] == nil, bigramCosts[prev + "\t街"] == nil {
                penalty -= Self.multiClauseWaitSuffixAfterNounBonus
            }
            // 名詞+かん は接尾 感(定数コメント参照。2850)。カタカナ語(サイズ)と漢字語の両方を対象にする
            if readingID == SID.かん, surfaceID == SID.感,
                !prevIsBOS,
                !prevIsInflectionDerived,
                prev.count >= 2,
                containsKanji(prev) || Self.isKatakanaString(prev),
                Self.multiClauseFeelSuffixCompetitorSurfaces.allSatisfy({ bigramCosts[prev + "\t" + $0] == nil }) {
                penalty -= Self.multiClauseFeelSuffixAfterNounBonus
            }
            // 名詞+ごと は接尾(定数コメント参照。2859)。漢数字・算用数字の助数詞(3秒ごと)も名詞扱い
            if readingID == SID.ごと, surfaceID == SID.ごと,
                !prevIsBOS,
                !prevIsInflectionDerived,
                containsKanji(prev) || Self.isKatakanaString(prev) || prev.allSatisfy({ $0.isNumber }) {
                penalty -= Self.multiClauseGotoSuffixAfterNounBonus
            }
            // 名詞+欄 / 名詞+製 の接尾(定数コメント参照。3123)
            if readingID == SID.らん, surfaceID == SID.欄,
                !prevIsBOS,
                !prevIsInflectionDerived,
                prev.count >= 2,
                containsKanji(prev) || Self.isKatakanaString(prev) {
                penalty -= Self.multiClauseNounKanjiSuffixAfterNounBonus
            }
            // 名詞+行き は生産的な接尾(那覇行き/東京行き/成田行き)。行き(いき)は unigram 5030 で最良なのに読み別 wc 7173 で
            // 床上げされ、息(wc 7064)に負けて なはいき→那覇息 になっていた(ユーザ報告 3214)。床免除だと 息が(bigram 1337)が
            // 行きが(1299)に負けるので、体言直後(述語・助詞の直後は除く)に限る接尾ボーナスにする
            if readingID == SID.いき, surfaceID == SID.行き,
                !prevIsBOS,
                !prevIsInflectionDerived, !prevIsDictionaryFormPredicate,
                prev.count >= 2,
                containsKanji(prev) || Self.isKatakanaString(prev) {
                penalty -= Self.multiClauseNounKanjiSuffixAfterNounBonus
            }
            // 漢字 2 字以上の名詞・カタカナ語の直後の 木(き)(定数コメント参照。4235)
            if surfaceID == SID.木, readingID == SID.き,
                !prevIsBOS,
                !prevIsInflectionDerived, !prevIsDictionaryFormPredicate,
                prev.count >= 2,
                Self.isKanjiOnlyString(prev) || Self.isKatakanaString(prev) {
                penalty += Self.multiClauseTreeKiAfterKanjiNounPenalty
            }
            // 接尾の 家(か)は 1 字の漢字には付かない(定数コメント参照。3203)
            if surfaceID == SID.家, readingID == SID.か,
                !prevIsBOS,
                prev.count == 1,
                containsKanji(prev) {
                penalty += Self.multiClauseKaSuffixAfterSingleKanjiPenalty
            }
            // 接尾の 屋 は bigram 実績のある相手にしか付かない(定数コメント参照。2873)
            if surfaceID == SID.屋, readingID == SID.や,
                !prevIsBOS,
                bigramCosts[prev + "\t屋"] == nil {
                penalty += Self.multiClauseTradeSuffixKanjiWithoutEvidencePenalty
            }
            // 隙(すき)は名詞の直後に立たない(定数コメント参照。3329)
            if surfaceID == SID.隙, readingID == SID.すき,
                !prevIsBOS,
                !prevIsInflectionDerived, !prevIsDictionaryFormPredicate,
                !Self.multiClauseCaseParticleSurfacesID.contains(prevID),
                bigramCosts[prev + "\t隙"] == nil {
                penalty += Self.multiClauseGapNounWithoutEvidencePenalty
            }
            // 接尾の 語 は言語名(bigram 実績のある相手)にしか付かない(定数コメント参照。3322)
            if surfaceID == SID.語, readingID == SID.ご,
                !prevIsBOS,
                bigramCosts[prev + "\t語"] == nil {
                penalty += Self.multiClauseLanguageSuffixKanjiWithoutEvidencePenalty
            }
            // 期間の直後の たつ は「経つ」(定数コメント参照。2873)
            if !prevIsBOS,
                startsWithElapsedTimeVerbStem(surfaceID, surface),
                Self.isDurationNounSurface(prev) || Self.multiClauseDurationCounterBareSurfacesID.contains(prevID)
                    || Self.isIndefiniteDurationSurface(prev) || Self.isElapsedCountSurface(prev) {
                penalty -= Self.multiClauseElapsedTimeAfterDurationBonus
                if Self.isElapsedCountSurface(prev) {
                    penalty -= Self.multiClauseElapsedTimeAfterCountCompoundExtraBonus
                }
            }
            // 期間の直後の かかる は 掛かる(いちにちかかった が 位置に近かった だった。1日+掛かった が 位置+に+近かった に負ける。
            // 経つ の加点と同じ判定。4249 の確認で見つけた)
            if !prevIsBOS, surface.startsWithLiteral("掛か") || surface.startsWithLiteral("かか"), reading.startsWithLiteral("かか"),
                Self.isDurationNounSurface(prev) || Self.isElapsedCountSurface(prev) || Self.isIndefiniteDurationSurface(prev) {
                penalty -= Self.multiClauseTakeTimeAfterDurationBonus
            }
            // よりやすい… は 比べる より+安い が普通で、よる(寄る/因る)+やすい の活用の 1 語(よりやすい/寄りやすい。派生の定額)に
            // 負けて おもったよりやすい が 思ったよりやすい だった(4104、言い回しの検査)。立ち寄りやすい は読みが別(たちより…)
            if isInflectionDerived, reading.count >= 5, reading.first == "よ", reading.startsWithLiteral("よりやす") {
                penalty += Self.multiClauseAuxiliaryAdjectiveKanaAfterNonContinuativePenalty
            }
            // 補助形容詞のかな(やすい/にくい/づらい)は連用形にしか付かない(定数コメント参照。2872)。
            // 文頭も対象にするため DP のループでなく遷移コスト側に置く(BOS は別の呼び出し口を通る)
            if isKanaIdentity,
                Self.multiClauseAuxiliaryAdjectiveKanaReadingsID.contains(readingID)
                    || (Self.multiClauseAuxiliaryAdjectiveKanaHeads.contains(reading.first ?? " ")
                        && Self.isAuxiliaryAdjectiveKanaInflectionReading(reading)) {
                // 読み/分かり/使い のような連用形の送り仮名(い段・え段のかな)で終わる語の直後は連用形とみなして上げる
                // (辞書の名詞 読み は活用派生でないので減点されていた。格助詞 に は除く。3653)
                // 少し/より のように い段・え段で終わる副詞・助詞は連用形ではない(定数コメント参照。4104)。思ったより は活用の 1 語
                let prevIsNonContinuativeKanaTail = Self.multiClauseNonContinuativeKanaTailSurfaces.contains(prev) || prev.endsWithLiteral("より")
                if !prevIsBOS, let last = prev.last, Self.multiClauseContinuativeInflectionalKanaTails.contains(last),
                    !Self.multiClauseCaseParticleSurfacesID.contains(prevID),
                    !prevIsNonContinuativeKanaTail {
                    penalty -= Self.multiClauseAuxiliaryAdjectiveKanaAfterContinuativeKanaBonus
                } else if prevIsNonContinuativeKanaTail || !prevIsInflectionDerived,
                    !(hasPredicateTail(prevID, prev)) {
                    penalty += Self.multiClauseAuxiliaryAdjectiveKanaAfterNonContinuativePenalty
                }
            }
            // 格助詞の直後の裸のかな1字(定数コメント参照。2868)
            // 丁寧の お は格助詞の直後にも立つ(ご意見をお聞かせください。4096)。を+お に、ここの 2000 と下の 1 字かなの連鎖 4000 が
            // 掛かり、文頭なら組める お+聞かせ が 置き+か+せ に負けていた。ご は サ変名詞との合成ノード(ご確認)が立つので外さない
            // (外すと ごがつなのか が は+ご+がつ のかなになった)
            if isKanaIdentity, reading.count == 1,
                !isCurated,
                readingID != SID.お,
                !Self.multiClauseKanaIdentityFloorExemptReadingsID.contains(readingID),
                prevReading == prev,
                Self.multiClauseCaseParticleSurfacesID.contains(prevID) {
                penalty += Self.multiClauseBareKanaAfterCaseParticlePenalty
            }
            // 裸のバラ母音かなの直後の漢字語(定数コメント参照。3246)
            if !prevIsBOS, prevIsKanaIdentity, prev.count == 1,
                Self.multiClauseBareVowelKanaBeforeKanjiWordReadings.contains(prev),
                isDictWord, !isKanaIdentity, !isCurated,
                containsKanji(surface) {
                penalty += Self.multiClauseBareVowelKanaBeforeKanjiWordPenalty
            }
            // 格助詞の直後で係助詞 は/も を呑んだ活用派生(定数コメント参照。2859)
            if isInflectionDerived, reading.count >= 3,
                let head = reading.first, head == "は" || head == "も",
                Self.multiClauseBindingParticleSwallowedAfterCaseParticlesID.contains(prevID),
                prevReading == prev,
                let remainder = unigramCosts[String(reading.dropFirst())],
                remainder <= Self.multiClauseBindingParticleSwallowedRemainderMaxUnigram {
                penalty += Self.multiClauseBindingParticleSwallowedPenalty
            }
            penalty += penaltyForNounHoshii
            // 係助詞「は」(では/には/とは 等の複合助詞末尾含む)直後の ある は漢字化しない=
            // かな正書(定数コメント参照)。変種生成(pairCost)も本関数を通るため 有る/在る/或る を
            // 変種枠から落とす(うまそうでは有る 対策)。格助詞 が/を の後(在庫がある 等)は対象外。
            if readingID == SID.ある,
                surfaceID != SID.ある,
                containsKanji(surface),
                !prevIsBOS,
                prev.endsWithLiteral("は") {
                penalty += Self.multiClauseAruKanjiAfterWaPenalty
            }
            // 係助詞 は/も 直後の ない も同じ(そんなものはない→そんなものは無い が
            // そんな物はない より前に出ていた。ユーザ報告 2659)。補助形容詞・存在否定の
            // ない はかなが正書。無い は変種として残る(2位以降)
            if readingID == SID.ない,
                surfaceID != SID.ない,
                containsKanji(surface),
                !prevIsBOS,
                prev.endsWithLiteral("は") || prev.endsWithLiteral("も") {
                penalty += Self.multiClauseNaiKanjiAfterWaPenalty
            }
            // 接頭辞「お」(かな)+ そい は おそい(遅い)の誤分割。お添い/お沿い を変種から落とす。
            if readingID == SID.そい, prevID == SID.お {
                penalty += Self.multiClauseHonorificOsoiSplitPenalty
            }
            // おそい の お接頭漢字表層(お添い/お沿い=お+添う/沿う連用の誤合成)も同様に減点する。
            // 遅い/おそい 以外で お始まりの漢字表層はこの読みでは不要。
            if readingID == SID.おそい, surfaceID != SID.おそい, surface.startsWithLiteral("お"), containsKanji(surface) {
                penalty += Self.multiClauseHonorificOsoiSplitPenalty
            }
            // かな正書の副詞(いまだに 等)・口語終止クラスタ(んだが/んです…)はかな識別を安価にして
            // 漢字/レア語/分割より上位にする。
            // ただし、読みが 1 かなの漢字 1 字(日/火/非)の直後の まだ は値引きしない: ひ+まだ が安く、暇+だ を押しのけて
            // きょうはひまだ が 今日は非まだ、ひまだし が 日まだし だった(4102、言い回しの検査)。私まだ/今日まだ は読みが 2 かな以上
            let madaAfterOneKanaKanji = readingID == SID.まだ && !prevIsKanaIdentity && prev.count == 1 && prevReading?.count == 1
            if isKanaIdentity, !madaAfterOneKanaKanji,
                Self.multiClauseKanaAdverbReadingsID.contains(readingID)
                    || Self.multiClauseColloquialExplanatoryTailReadingsID.contains(readingID) {
                base = min(base, Self.multiClauseKanaAdverbCost)
            }
            // かなで打った時刻のノード(定数コメント参照。4118)。手がかりのあるときだけ立てるので、値段を常用語の水準に
            if !isKanaIdentity, surface.endsWithLiteral("時"), Self.multiClauseKanaHourSurfacesByReading[reading] == surface {
                base = min(base, Self.multiClauseKanaHourCost)
            }
            // 名字+家 のノード(4253)
            if !isKanaIdentity, surface.count >= 2, surface.endsWithLiteral("家"), reading.count >= 3, reading.endsWithLiteral("け"),
                let rank = familyHouseSurfaces(for: reading).firstIndex(of: surface) {
                base = min(base, Self.familyHouseCost + rank * 200)
            }
            // 時刻の直後の はん は 半(7時半/4時半ごろ。7時藩 だった。4118)
            // 過ぎ(11時過ぎ。11時杉 だった)も同じ
            // 前が 数字+時 のときだけ(その時/当時 の後ろは対象外。4121 のレビュー)
            // かな の くらい(9時くらいに が 9時食らいに だった)と 起床/就寝(6時起床 が 6時気象 だった)も同じ(4240)
            if surface.isLiteral("半") && reading.isLiteral("はん") || surface.isLiteral("過ぎ") && reading.isLiteral("すぎ") || surface.isLiteral("くらい") && reading.isLiteral("くらい")
                || surface.isLiteral("起床") && reading.isLiteral("きしょう") || surface.isLiteral("就寝") && reading.isLiteral("しゅうしん")
                || surface.isLiteral("開演") && reading.isLiteral("かいえん"),
                prev.endsWithLiteral("時"), prev.count >= 2,
                prev.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }) {
                base = min(base, Self.multiClauseKanaHourCost)
                // 開演 は補助語彙の カイエン(定額 1500)より安く(じゅうじかいえん が 10時カイエン だった。4240)
                if surface.isLiteral("開演") { base = min(base, Self.multiClauseKanaHourCost / 3) }
            }
            // 時刻の直後の 分(10時15分/3時5分前。さんじごふんまえ が 3時後踏んまえ、じゅうじにじゅっぷん が 10時に十分 だった。4240)
            if surface.endsWithLiteral("分"), surface.first.map({ $0.isASCII && $0.isNumber }) ?? false, Self.isNumericCompoundSurface(surface),
                prev.endsWithLiteral("時"), prev.count >= 2, prev.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }) {
                base = min(base, Self.multiClauseKanaHourCost)
            }
            // 数+分 の直後の 前(ごふんまえ が 後踏んまえ だった。5分+前 は 94 安いのに文末へのつながりで負けていた。時刻の確認で見つけた。4240)
            if surface.isLiteral("前"), reading.isLiteral("まえ"), prev.endsWithLiteral("分"), Self.isNumericCompoundSurface(prev) {
                penalty -= 1000
            }
            // 同じ読みのカタカナの語がある擬態語の 〜っと の かな(定数コメント参照。4111)
            if isKanaIdentity, Self.multiClauseOnomatopoeicTtoAdverbReadingsID.contains(readingID) {
                base = min(base, Self.multiClauseOnomatopoeicTtoAdverbBaseCost)
            }
            // オノマトペ「〜っと」(4〜5文字の全かな。ぱしゃっと/ばたっと/ふわっと 等)はかなが正書。
            // ぱ+シャット のような かな断片+カタカナ語 の合成に勝たせる。きっと/ずっと/もっと(3文字)
            // は文字数条件で対象外(既存の価格付けを尊重)。かな副詞が末尾に埋まった区間
            // (〜はもっと 等)はオノマトペではないので除外(定数コメント参照)。
            // 上限 5 文字と「辞書語の無い読み」の条件は 2811: えんじんのでめりっと(10 文字)/のでめりっと(6 文字)の全かな素通りと
            // でめりっと(デメリット が辞書に在る)が 4000 に張り付き、エンジンのデメリット が組めなかった
            if isKanaIdentity,
                reading.count >= 4, reading.count <= 5,
                reading.endsWithLiteral("っと"),
                !readingsWithScriptedDictWord.contains(reading),
                // 助詞 1 字+辞書語(で+りぞっと=リゾット)もオノマトペではない。でりぞっとでした が全かな 4000 で
                // で+リゾット に勝ち、全かなの結果として捨てられて候補が無かった(3729、ユーザ報告)
                !(reading.first.map { Self.multiClauseOnomatopoeiaExcludedLeadingParticles.contains($0) } ?? false
                    && readingsWithScriptedDictWord.contains(String(reading.dropFirst()))),
                !Self.multiClauseGeminateToAdverbTails.contains(where: {
                    reading != $0 && reading.hasSuffix($0)
                }),
                // 2 字の語+3 字の語(いい+夫)もオノマトペではない。いいおっと が全かな 4000 で いい+夫 に勝ち、全かなの結果として
                // 捨てられて候補が無かった(3982、ユーザ報告)。ふわっと(ふ+ワット)は前が 1 字なので残る
                !(reading.count == 5 && readingsWithScriptedDictWord.contains(String(reading.suffix(3)))
                    && readingsWithScriptedDictWord.contains(String(reading.prefix(2)))),
                // 5 字で っと の前に と を含む形(なとなっと)は 助詞 と+なっと… の割れ。…のだなと納得 が なとなっと+句 だった(4180)
                !(reading.count == 5 && reading.dropLast(2).contains("と")),
                // 漢字の直後はオノマトペでなく かな断片の誤爆(学主+うりせっと: 学習+リセット の せっと が
                // 全かな素通りに 4000 で負けていた。3616)。ぱしゃっと 等は助詞/かなの直後か文頭に来る
                prevIsBOS || !(prev.last.map(Self.isKanjiCharacter) ?? false) {
                base = min(base, Self.multiClauseKanaAdverbCost)
            }
            // 文節先頭(直前=BOS)の存在動詞かな過去(あった/いた)はかな正書を優先(あったんで→
            // かな先頭)。文節先頭に限定するので 気があった/目があった/サイズが合った 等(あった の
            // 直前が が/に で prev≠BOS)は無影響=「連文節でないときだけ」というユーザ指定を満たす。
            // かな副詞(もう/まだ)直後も文節先頭同等に扱う(もうあった/まだいた のかな正書。
            // 気があった 等の が/に 直後は従来どおり対象外)
            if isKanaIdentity,
                prevIsBOS || prevID == SID.もう || prevID == SID.まだ,
                Self.multiClauseClauseInitialKanaExistentialPastsID.contains(readingID) {
                base = min(base, Self.multiClauseKanaAdverbCost)
            }
            // 文頭のかな いる(3994)は 居る(7023)より少し安い値に揃える。文頭だけ述語として扱うと値段がかなの述語の底(約 3200)まで
            // 下がり、いるかを の イルカを(3573)まで いる+か+を に負けた
            if isKanaIdentity, prevIsBOS,
                Self.multiClauseSentenceInitialKanaPredicateIdentities.contains(reading) {
                base = Self.multiClauseSentenceInitialKanaIruCost
            }
            // 連語文脈でかな名詞を優先(ひび+入る=罅が入る)。かな ひび を 日々(LM5616)より安くする。
            if isCollocationPreferredKana {
                base = min(base, Self.multiClauseKanaAdverbCost)
            }
            // 連語の動詞側表層選好(見に行きたい の 行きたい、虫が鳴く の 鳴いてる 等)。
            // 直前がひらがなノード(助詞/かな名詞)の時だけ安価化する — 無条件だと同じ開始
            // 位置の別分割(ミニ+行きたい)まで恩恵を受け、連語側が149差で負けていた(2535)。
            // 数+助数詞の 1 語(二頭/3冊)の直後も同じ(牛を 二頭 飼う。4266)
            if isCollocationPreferredVerb,
                !prevIsBOS,
                prev.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" })
                    || (prevIsInflectionDerived
                        && (prev.first.map { $0.isNumber || Self.multiClauseCounterNumeralCharacters.contains($0) } ?? false)) {
                base = min(base, Self.multiClauseKanaAdverbCost)
            }
            // 述語の直後の引用の って はかな単位で安く(定数コメント参照。3086)
            // prev は辞書形述語に限る。活用派生(下がっちゃっ)まで許すと 下がっちゃ+って+ルネ の分割を安くして退行した。
            // かな識別でも辞書形述語(かな正書の い形容詞 いい/うまい。3108)なら対象 — 除外していると 善い だけが割引を受け
            // いいって→善いって に逆転していた(ユーザ報告 3112。3086 導入時はかな識別に述語印が無かった)
            if isKanaIdentity, prevIsDictionaryFormPredicate, reading.isLiteral("って") {
                base = min(base, Self.multiClauseQuotativeTteAfterPredicateCost)
            }
            // ってば(強調の言い切り)も かな 単位で安く(4243)。って だけが安く、いくってば が 行く+って+場、わかったってば が
            // 分かった+って+場、ねこってば が 猫+って+場 だった。後ろに ば が付く形は って より紛れが少ないので、活用した形や
            // 名詞の直後も対象。手前の読みが 1 字のとき(衣+ってば)は対象外(っ 始まりの例外の条件と同じ)。
            // 名詞の直後は文の途中でも対象(ねこってばかわいい が 猫って場かわいい だった。4244、ユーザ指定)。代わりに、ってば の
            // 直後の 漢字 1 字の語、辞書に無い かな の素通り、終助詞でない 2 字以下の かな は減点する(あぷりってばしょ が
            // アプリ+ってば+署、アプリ+ってば+しょ になり、アプリって場所 が崩れるのを防ぐ。さ/よ/ね は終助詞なのでそのまま)
            if isKanaIdentity, reading.isLiteral("ってば"), !prevIsBOS, (prevReading?.count ?? 0) >= 2 {
                base = min(base, Self.multiClauseQuotativeTteAfterPredicateCost)
            }
            // 〜者 が しゃ の読みで辞書にある語(栽培者=さいばいしゃ、利用者、研究者)は、もの の読みでは出さない。LM の 栽培→者 の組は
            // 読みを区別しないので、さいばいもの の先頭が 栽培者 だった(栽培もの、栽培物 が正しい。4246、ユーザ指定)。
            // しゃ の読みの語が無い組(人気+者、正直+者)は今までどおり。候補に出さないよう禁止の値にする
            if surface.isLiteral("者"), reading.isLiteral("もの"), !prevIsBOS, prev.count >= 2, Self.isAllKanjiSurface(prev),
                let prevReading, store.wordCosts(for: prevReading + "しゃ")[prev + "者"] != nil {
                penalty += Self.multiClauseForbiddenPenaltyCost
            }
            // 辞書に 〜者(もの)の 1 語がある語(人気者/働き者/変わり者)は、語+かなの もの より 者 を先に(にんきもの の先頭が
            // 人気もの、かれはにんきものだ が 彼は人気ものだ だった。4247、ユーザ指定)。かなの もの を下げると別の語(任期もの)が
            // 上がるので、者 の側を上げる。困り者 は 困りもの/困り物 が普通なので外す
            if surface.isLiteral("者"), reading.isLiteral("もの"), !prevIsBOS, prev.count >= 2, !prev.isLiteral("困り"),
                let prevReading, store.wordCosts(for: prevReading + "もの")[prev + "者"] != nil {
                penalty -= Self.multiClausePersonNounMonoAfterStemBonus
            }
            // し と読む 旨 は語の中だけ(趣旨/要旨)。seed の し の並びにあるので、述語+し+ね の し が 旨 になっていた
            // (するしね が する旨ね。する旨(むね)の LM の組が し の読みにも効く。4244 の確認で見つけた)
            if surface.isLiteral("旨"), reading.isLiteral("し") {
                penalty += Self.multiClauseSingleKanjiAfterTtebaPenalty
            }
            if prev.isLiteral("ってば"), (surface.count == 1 && containsKanji(surface))
                || (isKanaIdentity && (!isDictWord || (reading.count <= 2 && !Self.multiClauseFinalParticleReadings.contains(reading)))) {
                penalty += Self.multiClauseSingleKanjiAfterTtebaPenalty
            }
            // て/ても の直後の いる系はかなが正書(定数コメント参照。3086)。漢字表層(居ない/射ない/以内)を減点し、
            // 変種枠を先頭文節(欠けても)に譲る。prev はかな識別の て形接続助詞に限る
            // prev は て形接続助詞そのもの(かな識別)か、ても を呑んだ派生ノード(かけても)。読み末尾で見る
            if !isKanaIdentity, Self.multiClauseIruAuxiliaryReadingsID.contains(readingID),
                prevIsKanaIdentity || prevIsInflectionDerived,
                let prevReading,
                Self.multiClauseTeFormConjunctiveReadings.contains(where: { prevReading.hasSuffix($0) }) {
                penalty += Self.multiClauseIruAuxiliaryKanjiAfterTePenalty
            }
            // かな語幹 かけ は目的語の格助詞(を/に/へ)直後以外で減点(定数コメント参照。3091)
            if isKanaIdentity, Self.multiClauseKanaVerbStemDemotedReadingsID.contains(readingID),
                prevIsBOS || prevIsKanaIdentity,
                prevID != SID.を, prevID != SID.に, prevID != SID.へ {
                penalty += Self.multiClauseKanaVerbStemDemotedPenalty
            }
            // 文頭の副助詞(のみ/ばかり 等)は非文(定数コメント参照。3119)
            if isKanaIdentity, prevIsBOS, Self.multiClauseBOSAdverbialParticleReadingsID.contains(readingID) {
                penalty += Self.multiClauseBOSAdverbialParticlePenalty
            }
            // 否定の ん で終わる派生述語+格助詞(定数コメント参照。3120)
            if isKanaIdentity, prevIsInflectionDerived, prev.endsWithLiteral("ん"), prevReading?.endsWithLiteral("ん") == true,
                let head = reading.first, Self.multiClauseNegativeNFollowingParticleHeads.contains(head) {
                penalty += Self.multiClauseNegativeNDerivedBeforeCaseParticlePenalty
            }
            // 形容詞語幹+さ の派生名詞(辛さ/強さ)直後の格助詞は bigram 未観測の backoff(辛さ→が 2533)で
            // 単漢字名詞の分割(から+差→が 627)に負ける(からさがつよい→から差が強い。ユーザ報告 3537)。名詞化なので格助詞へ素直につなぐ。
            // かなの さ形(みずみずしさ)にも同じく付け、漢字/かなの並び(seed)は動かさない
            if isKanaIdentity, prevIsInflectionDerived, prev.count >= 2, prev.endsWithLiteral("さ"), prevReading?.endsWithLiteral("さ") == true,
                Self.multiClauseCaseParticleSurfacesID.contains(surfaceID) {
                penalty -= Self.multiClauseSaNominalBeforeCaseParticleBonus
            }
            // 行き先の に/へ 直後のかな いく 族は 行く が正書(定数コメント参照。3119)
            if isKanaIdentity, prevIsKanaIdentity, prevID == SID.に || prevID == SID.へ,
                Self.multiClauseKanaIkuAfterDestinationParticleReadingsID.contains(readingID) {
                penalty += Self.multiClauseKanaIkuAfterDestinationParticlePenalty
            }
            // 単漢字名詞→動詞の無助詞接続の減点(定数コメント参照)。prev が単漢字の
            // 漢字表層で、現ノードが動詞(活用派生 or 辞書形述語)のとき。
            if prev.count == 1,
                containsKanji(prev),
                !prevIsInflectionDerived,
                isInflectionDerived || isDictionaryFormPredicate {
                penalty += Self.multiClauseSingleKanjiNounBeforeVerbPenalty
            }
            // 辞書形動詞(終止形。描く/走る 等)+ して/する/した は非文法(正しくは て形)。誤合成を減点。
            // 〜たい(飼いたい/行きたい)+ して/する/した も同じ(うしをかいたいする の 牛を解体する が 牛を飼いたいする になった。4266)
            if prevIsDictionaryFormPredicate || (prevIsInflectionDerived && prev.endsWithLiteral("たい")),
                readingID == SID.して || readingID == SID.する || readingID == SID.した || readingID == SID.します {
                penalty += Self.multiClauseDictionaryFormPlusSuruPenalty
            }
            // コピュラ終止「だ」直後の動詞(定数コメント参照)。さいやくだけおとして→災厄だ蹴落として
            // のような だ|け 誤分割を、だけ(副助詞)+動詞 の正しい区切りに負けさせる。
            if prevID == SID.だ,
                isInflectionDerived || isDictionaryFormPredicate {
                penalty += Self.multiClauseCopulaDaBeforeVerbPenalty
            }
            // コピュラ終止「だ」直後の漢字名詞(芯だ+例/芯だ+人)も非文法。しんだれいも が 芯だ例も になり 死んだ例も が
            // 出なかった(だ→例 3809/だ→人 3419 の bigram は「〜だ。人」跨ぎの統計)。形式名詞かな(こと/もの)は対象外(2836)
            // 名詞+だ の合成 1 ノード(芯だ: 表層も読みも だ 終わりで漢字含み、活用派生でない)も同じ扱い
            let prevIsBareCopulaDa = prevID == SID.だ && prevReadingID == SID.だ
            let prevIsNounPlusCopulaDa = prev.count >= 2 && prev.endsWithLiteral("だ") && (prevReading?.endsWithLiteral("だ") ?? false)
                && !prevIsKanaIdentity && !prevIsInflectionDerived && containsKanji(prev)
            if prevIsBareCopulaDa || prevIsNounPlusCopulaDa,
                isDictWord, !isInflectionDerived, !isDictionaryFormPredicate, !isCurated,
                !isKanaIdentity, containsKanji(surface),
                !Self.multiClauseFormalNounKanaReadingsID.contains(readingID) {
                penalty += Self.multiClauseCopulaDaBeforeNounPenalty
            }
            // 並列助詞「や」直後の敬称さん(定数コメント参照)。薬屋さん/花屋さん の 屋 分断を排除。
            if prevID == SID.や, readingID == SID.さん {
                penalty += Self.multiClauseParallelYaBeforeSanPenalty
            }
            // カタカナ化ペナルティ(何でもカタカナ化の抑止)。ただし LM unigram を持つ表層は
            // コーパス実在の外来語(サイズ/ゲスト 等、長音なしで readingLooksLikeLoanword に
            // 引っかからない語)なので対象外 — LM が既に価格付けしており二重減点は不当。
            // 手で登録した語(curated: misc/追加語彙)も対象外。意図して入れたカタカナ語(ブレ。3778)まで消していた
            if Self.isKatakanaString(surface),
                !readingLooksLikeLoanword(reading),
                unigramCostByID[surfaceID] == nil,
                !isSupplementalKatakanaExempt,
                !isCurated {
                penalty += Self.multiClauseKatakanaNativeCost
            }
            // 1 モーラのカタカナ識別ノード(リ/ム/テ 等)は単独の語として立たない(2807)。Wikipedia LM に
            // unigram がある(リ 6461: 分割断片の統計)ため上の免除に掛かり、あとからじゃむりですね が
            // ジャム+リ+ですね(カタカナ語直後の ですね クランプに便乗)で 無理 を跨いでいた。curated は除く
            if Self.isKatakanaString(surface), reading.count == 1, !isCurated {
                penalty += Self.multiClauseKatakanaNativeCost
            }
            // を 跨ぎ文節の防止。ただし curated(気をつけて/気が合う 等、を/が 含みで明示登録
            // された慣用句)は正当な1文節なので免除する — でないと misc の 気を〜 慣用句群が
            // 連文節に一切乗れず、きをつけて→機をつけて 等の分割に負ける。
            if !isCurated, isMultiCharacterReadingWithWo(readingID, reading) {
                penalty += Self.multiClauseForbiddenPenaltyCost
            }
            // 非機能の1字かな+漢字語 の断片連結も減点(2650): あ(感動詞)+闊歩+句 が
            // 供給された 赤っぽく(7200)を僅差で跨いでいた(あかっぽく→あ闊歩句)。
            // 助詞・機能モーラ・敬語接頭(お/ご)・並立の や は正当な接続なので除外
            if Self.containsKanjiCandidate(surface), !isCurated,
                prev.count == 1,
                let prevHeadScalar = prev.unicodeScalars.first,
                (0x3041...0x3096).contains(prevHeadScalar.value),
                !Self.multiClauseCaseParticleSurfacesID.contains(prevID),
                !Self.multiClauseFinalParticleReadingsID.contains(prevID),
                !Self.multiClauseFunctionalSingleKanaSurfacesID.contains(prevID),
                prevID != SID.お, prevID != SID.ご, prevID != SID.や {
                penalty += Self.multiClauseKanaMoraChainPenalty
            }
            // 慣用句の部品の 1 字+を(気を。curated)が、助詞を挟まず漢字の名詞の直後に立つのは、名詞の読みの途中で割った形
            // (ぞうきを が 像+気を(像気を)で 臓器を が 2 番め以降だった。3748、ユーザ報告)。の/が などの後(人の気を)は対象外
            if isCurated, reading.count == 2, reading.endsWithLiteral("を"), !prevIsBOS, !prevIsKanaIdentity,
                containsKanji(prev), !prevIsInflectionDerived, !prevIsDictionaryFormPredicate {
                penalty += Self.multiClauseNounBeforeCuratedObjectFragmentPenalty
            }
            // 割合の 割(わり)は数の後ろ(3割/何割/一割)。名詞の後ろの わり は 割り(水割り/炭酸水割り)。LM は 割 5072 < 割り 6427
            // で、たんさんすいわり が 炭酸水割 だった(3748、ユーザ指定)
            // の の後ろ(緯度の割には/年の割に)は 割 のまま(いどのわりには が 緯度の割りには だった。3800、一括検査 3767)
            if surfaceID == SID.割, readingID == SID.わり, !prevIsBOS, prevID != SID.の, let last = prev.last,
                !last.isNumber, !"一二三四五六七八九十百千万何数幾".contains(last) {
                penalty += Self.multiClauseNonNumeralWariPenalty
            }
            // 丁寧の お/ご(1 字のかな)は、た形・て形の活用(来た/着た/起きて)には付かない(お来た/お着た は非文)。
            // お送り/お待ちください のような連用形と、その合成ノード(お送りください)は対象外。
            // きょうおきた が きょう+お+来た で 今日起きた が出なかった(3747、ユーザ報告)
            // 漢字の 御 も同じ(おやって が 御やって だった。4270、ユーザ報告)。お と読む 1 字の漢字の名詞(麻/尾/苧/緒)の直後の
            // た形・て形も下げる(御 を止めると 麻やって/尾やって が先頭になる。親って が先)
            if isInflectionDerived, let last = surface.last, last == "た" || last == "だ" || last == "て" || last == "で" {
                if prevID == SID.お || prevID == SID.ご || prev.isLiteral("御") {
                    penalty += Self.multiClauseForbiddenPenaltyCost
                } else if prevReadingID == SID.お, prev.count == 1 {
                    penalty += Self.multiClauseVerbFormAfterSingleKanjiOReadingPenalty
                }
            }
            // 名詞+た の非文連結の遮断(2657): 核子+た/各紙+た/客死+た が 1ノードの 格下
            // (unigram 7272、Wikipedia で希少)を跨いでいた(かくした)。過去の助動詞 た が
            // 付くのは活用語の連用形(活用派生ノード: 隠し+た)だけで、活用派生でない漢字語
            // (名詞)直後の た は非文。だ(名詞+だ=断定)は正当なので対象外。1字漢字も
            // 対象(話(はなし)+た が 話した を跨いで連文節先頭になっていた — 活用形の
            // 話し は活用派生ノードなので免除され、話した は1ノードで成立する)
            // ただし prev+た が活用エンジンの生成形(出来+た=出来た、貼り忘れ+た=貼り忘れた:
            // 連用形が辞書名詞/curated として立っている)なら正当な過去形なので免除
            if surfaceID == SID.た, readingID == SID.た, !isCurated,
                !prevIsInflectionDerived,
                Self.containsKanjiCandidate(prev),
                !isInflectedTaFormOfKnownVerb(prevSurface: prev, prevReading: prevReading) {
                penalty += Self.multiClauseKanaMoraChainPenalty
            }
            // 2本/二本 は活用の印を借りているだけの名詞なので、直後の た/て にも同じ減点を付ける。名詞の 日本+た だけが
            // 減点されて、つぎはにほんだ を打つ途中の つぎはにほんた が 次は2本た になっていた(4272、ユーザ報告)。
            // 同じ読みによく使う名詞(日本)がある にほん に限る。数詞+助数詞の全部に付けると いちまいた が 位置巻いた、さんぼんた が 山本た になる
            if surfaceID == SID.た || surface.isLiteral("て"), reading.count == 1, !isCurated, prevIsInflectionDerived,
                prevReading.isLiteral("にほん"), Self.isNumericCompoundSurface(prev) {
                penalty += Self.multiClauseKanaMoraChainPenalty
            }
            // 1字かな素通りの連鎖(さ+ら 等)の遮断(2642): さ/ら のような1字トークンは
            // corpus の字単位 bigram で不当に安く繋がり、白いさらの が 白い+さ+ら+の の
            // バブル経路で最良化していた(皿 が居るのに)。cur 側が機能モーラ(助詞・助動詞・
            // 活用断片: の/た/だ/か/れ/て 等)や活用派生ノード・curated のときは正当な文法連鎖
            // (し+た/の+だ+が/公開+さ+れ+て)なので対象外。
            if isKanaIdentity, reading.count == 1, !isCurated, !isInflectionDerived,
                let scalar = reading.unicodeScalars.first,
                (0x3041...0x3096).contains(scalar.value),
                !Self.multiClauseCaseParticleSurfacesID.contains(surfaceID),
                !Self.multiClauseFinalParticleReadingsID.contains(readingID),
                !Self.multiClauseNominalizerSurfacesID.contains(surfaceID),
                !Self.multiClauseFunctionalSingleKanaSurfacesID.contains(surfaceID),
                // 格助詞+丁寧の お(を+お+聞かせ/の+お+越し)は正当な連なり(4096)
                !(readingID == SID.お && Self.multiClauseCaseParticleSurfacesID.contains(prevID)),
                prev.count == 1,
                let prevScalar = prev.unicodeScalars.first,
                (0x3041...0x3096).contains(prevScalar.value) {
                penalty += Self.multiClauseKanaMoraChainPenalty
            }
            // seed 供給表層の連文節床(定数コメント参照)。
            if let floor = Self.multiClauseSeedSupplyCostFloorsByID[readingID]?[surface] {
                base = max(base, floor)
            }
            // 格助詞直後の でも は副助詞(定数コメント参照)。
            if readingID == SID.でも,
                !isKanaIdentity,
                Self.multiClauseCaseParticleSurfacesID.contains(prevID) {
                penalty += Self.multiClauseParticleContextDemoPenalty
            }
            // 比較の ほうが は連体形接続(定数コメント参照)。
            if readingID == SID.ほうが || readingID == SID.ほうがいい,
                !prevIsInflectionDerived,
                !prevIsDictionaryFormPredicate,
                prevID != SID.の, prevID != SID.な,
                !(!prevIsBOS
                    && (hasPredicateTail(prevID, prev))) {
                penalty += Self.multiClauseHougaAfterNonPredicatePenalty
            }
            // 文頭のかな くらい/ぐらい(副助詞は文頭に立たない。定数コメント参照)。
            if prevIsBOS,
                isKanaIdentity,
                readingID == SID.くらい || readingID == SID.ぐらい {
                penalty += Self.multiClauseSentenceInitialKuraiPenalty
            }
            // 文頭のカ変(来た/来て)を同形の一段(着た/着て)より優先(定数コメント参照)。
            if prevIsBOS,
                isInflectionDerived,
                Self.multiClauseKuruFormSurfacesByID[readingID] == surface {
                penalty -= Self.multiClauseSentenceInitialKuruBonus
            }
            // 撥音「ん」等の語頭禁止。単独「ん」は準体助詞(切る+ん+だ/行った+ん=のだ縮約)だが、
            // これは述語の連体形直後にのみ立てる。直前文節の末尾が述語末尾文字
            // (multiClausePredicateTailCharacters=う/く/…/る/い/た/だ)のときだけ免除し、
            // 脱げ+ん のような非述語直後の偽準体助詞は禁止する — ろーぬげんさん→ロー脱げんさん の
            // ような「ん始まり文節」の誤分割を個別語ではなく汎用ルールで排除する。
            // って/っていう(引用・話題)は従来どおり無条件免除。
            // かな な(形容動詞/のだ縮約の連体形: そうな+ん+だ、好きな+んです)の直後も準体助詞
            // ん とその口語クラスタ(んだけど 等)を立てる。そうなんだけどねえ が そう+な+ん… を
            // 塞がれて 遭難だけどねえ に倒れていた(2757)。名詞+な+ん(花なんです)も文法的。
            // 文頭の な は連体形ではない(なんだろう=何だろう を な+んだろう にしない)
            let prevIsKanaNa = prevID == SID.な && prevReadingID == SID.な && !prevStartsSentence
            if let first = reading.first,
                Self.multiClauseForbiddenInitials.contains(first) {
                let isForbiddenInitialExempt: Bool
                if readingID == SID.ん {
                    isForbiddenInitialExempt = !prevIsBOS
                        && ((hasPredicateTail(prevID, prev))
                            || prevIsKanaNa)
                } else if first == "ん",
                    Self.multiClauseColloquialExplanatoryTailReadingsID.contains(readingID) {
                    // のだ縮約の塊(んだけど/んです 等)も単独 ん と同じく述語の直後(辞書形 蒸す/行く、た形)に立てる。
                    // な の直後だけだったので 蒸す+んだけど が禁止(100000)され、ゆでてからむすんだけど に
                    // 茹でてから蒸すんだけど が出なかった(ユーザ報告 3537)
                    isForbiddenInitialExempt = prevIsKanaNa
                        || (!prevIsBOS
                            && (hasPredicateTail(prevID, prev)))
                } else if readingID == SID.っけ, isKanaIdentity {
                    // 想起の終助詞 っけ(かな表層のみ。っ気 は対象外)は た/だ 直後(でしたっけ/
                    // だったっけ)だけ正当な っ 始まり。塞ぐと でした+っけ が立てず 弟子たっけ が
                    // 最良になっていた(2757)
                    isForbiddenInitialExempt = prev.endsWithLiteral("た") || prev.endsWithLiteral("だ")
                } else if reading.isLiteral("ってば"), isKanaIdentity {
                    // 強調の言い切り ってば(行くってば/分かったってば/猫ってば)も正当な っ 始まり。禁止のままだと って+場 になる
                    // (いくってば が 行くって場 だった。4243 の確認で見つけた)。手前の読みが 1 字のとき(衣+ってば)は対象外
                    isForbiddenInitialExempt = !prevIsBOS && (prevReading?.count ?? 0) >= 2
                } else {
                    // っぽい族(名詞接尾)も正当な っ 始まり(赤+っぽく。2650)
                    isForbiddenInitialExempt = Self.multiClauseForbiddenInitialExemptReadingsID.contains(readingID)
                        || Self.multiClausePpoiFamilySurfacesID.contains(readingID)
                        // 連用形+っぱなし(つけ+っぱなし/やり+っぱなし/し+っぱなし。3661)。直前の読みが い段・え段 のときだけ
                        || (Self.multiClausePpanashiReadingsID.contains(readingID)
                            && (prevReading?.last.map { Self.multiClausePpanashiPrevTailCharacters.contains($0) } ?? false))
                }
                if !isForbiddenInitialExempt {
                    penalty += Self.multiClauseForbiddenPenaltyCost
                }
            }
            // 促音「っ」で終わる読みの文節(かっ/カッ 等)は日本語の自立語として成立しない断片。
            // LM コーパスが活用形を A単位(買っ+た)で分割する影響で断片チェーンが不当に安く
            // なり、正しい活用ノード(買った 7200)を阻むため強く減点する。
            // (あっ/えっ 等の感動詞の単独入力は単文節経路が扱うので影響しない)
            if reading.count >= 2, reading.endsWithLiteral("っ"), !isCurated {
                penalty += Self.multiClauseForbiddenPenaltyCost
            }
            // 助動詞「た」の単独ノードは格助詞直後・文頭に立てない(非文法)。A単位分割由来の
            // 安い unigram/bigram(に→た 等)が断片チェーン(に+た+やつ=にたやつ、
            // た+分+最初=たぶん最初 等)を不当に安くし、正しいノード(似た/たぶん)を
            // 阻むため遮断する(2404/2407)。
            if readingID == SID.た, surfaceID == SID.た,
                prevIsBOS || Self.multiClauseCaseParticleSurfacesID.contains(prevID) {
                penalty += Self.multiClauseForbiddenPenaltyCost
            }
            // 接尾の 中(じゅう)は文頭には立たない(じゅうごかいだて が 中+五階建て だった。4218)。確定済みの文字の直後
            // (一日 を確定してから じゅう)は対象外
            if prevIsBOS, readingID == SID.じゅう, surfaceID == SID.中, precedingCharacter == nil {
                penalty += Self.multiClauseJuuSuffixAfterSingleKanaPenalty
            }
            // 文頭の裸の格助詞/係助詞は非文(定数コメント参照)。禁止ではなく減点で拮抗を覆す。
            // 確定済みの数字の直後は減点しない(digitLedParticleAllowed のコメント参照。4097)
            if prevIsBOS, isKanaIdentity, !digitLedParticleAllowed,
                Self.multiClauseBOSPenalizedParticlesID.contains(surfaceID)
                    || Self.multiClauseBOSPenalizedFinalParticlesID.contains(surfaceID) {
                penalty += Self.multiClauseBOSParticlePenalty
            }
            // 確定済みの名詞らしい語の直後の格助詞は、名詞→格助詞 の bigram の代わりに持ち上げる(上の nounLedCaseParticle 参照。4138)
            if prevIsBOS, isKanaIdentity, nounLedCaseParticle,
                (surface.count == 1 && surface.first.map { Self.multiClauseCaseParticlesAfterCommittedNoun.contains($0) } ?? false)
                    || Self.multiClauseTwoCharCaseParticlesAfterCommittedNoun.contains(surface) {
                penalty -= Self.multiClauseCaseParticleAfterCommittedNounBonus
            }
            // 単独名詞になれない 1 字漢字(総/想 等)の直後に格助詞/の/文末は立たない(定数コメント参照。2841)
            // 終助詞クラスタ(かな/かも/よね…)の前も名詞の位置(同かな は文節として成り立たない。3068)
            // コピュラ(だっけ/だよ/です…)の前も同じ(どうだっけ→同だっけ。3739)。ただし その字→だ が LM にある字
            // (嫌だ/駄目だ の 嫌)は形容動詞の語幹なので減点しない(いやだけどな→嫌だけどな を守る)
            if weakStandaloneKanjiSurfaces.contains(prev),
                !objectVerbCollocationNounSurfaces.contains(prev),
                surfaceID == SID.EOS || surfaceID == SID.の
                    || Self.multiClauseCaseParticleSurfacesID.contains(surfaceID)
                    || (isKanaIdentity && Self.multiClauseFinalParticleReadingsID.contains(readingID))
                    || (isKanaIdentity && (reading.startsWithLiteral("だ") || reading.startsWithLiteral("です"))
                        && bigramCostByIDPair[MultiClauseSymbols.pairKey(prevID, SID.だ)] == nil) {
                penalty += Self.multiClauseWeakStandaloneKanjiBeforeParticlePenalty
            }
            // 同じ読みに名詞がある動詞の終止形(かえる: 変える/帰る と 蛙)の直後の を/は/も(定数コメント参照。4237)
            if prevIsDictionaryFormPredicate, isKanaIdentity,
                surfaceID == SID.を || surfaceID == SID.は || surfaceID == SID.も,
                Self.multiClauseNounHomophoneDictionaryFormVerbReadingsID.contains(prevReadingID) {
                penalty += Self.multiClauseDictionaryFormVerbBeforeNounParticlePenalty
            }
            // 連体修飾を受けない稀読み(他人=ひと: 定数コメント参照。2842)。直前が述語(活用派生/辞書形)か の/な なら減点
            if Self.multiClauseUnmodifiableRareReadingSurfacesByReadingByID[readingID]?.contains(surface) == true,
                prevIsInflectionDerived || prevIsDictionaryFormPredicate || prevID == SID.の || prevID == SID.な {
                penalty += Self.multiClauseUnmodifiableRareReadingAfterModifierPenalty
            }
            // 体言直後のかなコピュラ・クラスタ(だし/だから/だけど…)はクランプ(定数コメント参照。2771)。
            // 直前がカタカナ語(外来語名詞)で、助詞・述語(活用派生/辞書形)でないときだけ。
            // 漢字名詞にも掛けると 層でしょ/奴ですね/遭難だけど/何処だろうか のような同音の誤変換名詞が
            // かな正書(そう/やつ/どこ)に勝ってしまう(全網で6件退行)。カタカナ語にはかな識別の競合相手が無い
            if isKanaIdentity,
                Self.multiClauseNounCopulaClusterReadingsID.contains(readingID),
                !prevIsBOS,
                !prevIsKanaIdentity,
                // ラテン文字の語(iPhone/Android/YouTube)も同じ。カタカナだけ安くしていたので、iPhoneだ/iPhoneだけ なのに
                // アイフォンだけど/アイフォンだから だった(4225、ユーザ報告)。短い読み(あい=AI)は同音の語とぶつかるので 4 字から
                Self.isKatakanaString(prev) || ((prevReading?.count ?? 0) >= 4 && Self.isLatinWordSurface(prev)),
                !prevIsInflectionDerived, !prevIsDictionaryFormPredicate,
                !Self.multiClauseCaseParticleSurfacesID.contains(prevID),
                !Self.multiClauseCompoundParticlesID.contains(prevID),
                // 漢字が seed 先頭の読みのカタカナ兄弟(ヒト/コメ/ネコ。容認するが推奨しない、3537)には割り引かない。
                // 漢字(人)は割引が無いので、ひとだろうか/そっちのひとですが が ヒト先頭だった(2771 以来。3748、ユーザ報告)
                !(prevReading.flatMap { Self.multiClauseSeed($0)?.first }.map { $0 != prev && containsKanji($0) } ?? false) {
                base = min(base, Self.multiClauseFinalParticleAfterPredicateCost)
            }
            // 述語直後の終助詞かなクラスタはクランプ(定数コメント参照。2628)。
            // 1字(な/ね/し 等)は対象外 — 来ん(派生)+な が こんな を乗っ取る(検証で2件退行)。
            // のね/のよ も対象外 — 名詞除外付きの既存厳格ゲート(ExplanatoryFinal)に委譲
            // (命令形+か は非文なので、述語直後の割引を与えない。3262)
            if isKanaIdentity, reading.count >= 2,
                !isQuestionKaAfterERowDerived,
                Self.multiClauseFinalParticleReadingsID.contains(readingID),
                // ろー は入力の末尾だけ(DP 側で扱う。定数コメント参照。3674)
                readingID != Self.multiClauseRoLongReadingID,
                !Self.multiClauseExplanatoryFinalSurfacesID.contains(readingID),
                !prevIsBOS,
                (prevIsInflectionDerived || prevIsDictionaryFormPredicate
                    || (hasPredicateTail(prevID, prev))
                    // 述語末尾判定を表層でなく読みでも行う: かな識別 ぶそく(く終わり)だけが
                    // クランプされ、漢字表層 不足 は素通り(7792+500)のままになるため
                    // メモリーぶそくかも が メモリー不足かも を跨いでいた(ユーザ報告 2672)。
                    // 表記が違うだけの同じ語で遷移コストが変わるのは不公平なので読みで揃える
                    || (prevReading?.last.map { Self.multiClausePredicateTailCharacters.contains($0) } ?? false)
                    // め終わりの体言(買い占め/雨(あめ)等)+2字クラスタも自然な口語
                    // (買い占めよね)。派生の 染め だけがクランプされて 会染めよね が
                    // 買い占めよね を跨いでいた(2647)
                    // 読みでも見る(2852): 表層だけだと かな だめ しかクランプされず、ダメ/駄目 の遷移が
                    // 素通り(7000/字)のままになって だめでしょー の変種が 1 つも出なかった。
                    // 上の述語末尾判定と同じで、表記が違うだけの同じ語は同じ扱いにする
                    || prev.endsWithLiteral("め") || (prevReading?.endsWithLiteral("め") ?? false)
                    // かな正書の形式名詞・代名詞・副助詞(もの/こと/やつ/これ/だけ…)の直後も自然な口語(ものよね/これかな)。
                    // 読みで見るので 物/者 の変種も同じ遷移になる。よね が もの の後ろで 8700 のままだと、とうきょうのものよね が
                    // 東京+の+も+のよね や 東京+野母+のよね に割れていた(ユーザ報告 3617)
                    || (prevReadingID.map { Self.multiClauseKanaNounReadingsBeforeFinalParticleID.contains($0) } ?? false)),
                // 読みが た/だ で終わる全漢字の語(円田/遠田/神田)は名詞で、読みの だ はコピュラでない。
                // 名詞+けど は非文(名詞には だけど)なのに述語扱いでクランプされ、300えんだけどな の変種に
                // 円田けどな/遠田けどな が並んでいた(3555)
                !Self.isAllKanjiNounWithTaDaReadingTail(surface: prev, reading: prevReading),
                // 読みが ます で終わる全漢字の語(成増/有桝 の地名・人名)も名詞で、読みの ます は丁寧の助動詞でない。
                // 述語扱いでクランプされ、なりますよー が 成増よー(なります と同点の 1200 で語コストの 75 差)だった(3907、ユーザ報告)
                !(!prevIsInflectionDerived && (prevReading?.endsWithLiteral("ます") ?? false) && Self.isAllKanjiSurface(prev)),
                // 接続助詞 から/ので/けど は終止形・た形に付く。連用形の し(サ変の派生 糊塗し)の後ろは非文なのに
                // 述語扱いでクランプされ、ことしから が 糊塗しから(7200+1200)になって 今年から(6847+3348)を跨いでいた(3723)
                !(prevIsInflectionDerived && prev.endsWithLiteral("し")
                    && Self.multiClauseTerminalConjunctiveParticleReadings.contains(reading)) {
                base = min(base, Self.multiClauseFinalParticleAfterPredicateCost)
            }
            if isKanaIdentity, readingID == Self.multiClauseWaNeeReadingID, !prevIsBOS,
                !prevIsInflectionDerived, !prevIsDictionaryFormPredicate, !hasPredicateTail(prevID, prev) {
                penalty += Self.multiClauseWaNeeAfterNonPredicatePenalty
            }
            // て形(活用派生の 〜て/〜で)+終助詞 1 字 よ/ね/な は依頼・念押し(読んでよ/見てね/待ってな)。上の 2 字以上のクランプから外れ、
            // 読んで→よ が未観測の 5551 で、四+で+よ(で→よ の bigram が安い)に負けて よんでよ が 四でよ だった(3727、ユーザ報告)
            if isKanaIdentity, readingID == SID.よ || readingID == SID.ね || readingID == SID.な,
                prevIsInflectionDerived,
                let prevLast = prev.last, prevLast == "て" || prevLast == "で" {
                base = min(base, Self.multiClauseFinalParticleAfterPredicateCost)
            }
            // 終止の形の用言(辞書形 行く/着く/寝る、活用派生の 行った/行こう/行きます)+終助詞 1 字 よ/ね は
            // 念押し(すぐ行くね/もうすぐ着くよ/また行こうね)。上の 2 字以上のクランプから外れ、行く→ね が未観測の 5530 で、
            // 同じ読みの名前(いくね=生根/育根/郁音、つくよ=月泳/月詠)や 以降+ね に負けていた。名前を 1 つ下げても次の名前が出る
            // (4096、ユーザ指定)。な は 来ん+な が こんな を奪うので入れない(2628 の検証)。連用形(行き/食べ)の後ろには掛けない
            // かなの用言(いる/してない)の後ろも同じに扱う(漢字の 居る/模してない だけ安くすると、いるよ が 居るよ、
            // なにもしてないよ が 名に模してないよ になった)
            // かなで書くのがふつうの語の漢字表記(居る)の後ろは安くしない(prevDeniesOutgoingBigram)
            // 入力の終わりの よ/ね だけ(おそいねする が 遅い+ね+する、しょうよか が 背負う+よ+か になった)。前の語との組が
            // LM に観測されているときは、その値をそのまま使う(観測済みどうしの並びを変えない)
            if nodeEndsInput, isKanaIdentity, readingID == SID.よ || readingID == SID.ね, !prevIsBOS, !prevDeniesOutgoingBigram,
                !(prev.first.map { Self.multiClauseKanaPreferredVerbKanjiHeads.contains($0) } ?? false), !prev.startsWithLiteral("出来"),
                bigramCosts[prev + "\t" + surface] == nil,
                prevIsDictionaryFormPredicate
                    || (prevIsInflectionDerived
                        && Self.multiClauseTerminalFormTailsBeforeFinalParticle.contains(where: { prev.hasSuffix($0) })) {
                base = min(base, Self.multiClauseSingleFinalParticleAfterTerminalFormCost)
            }
            // 丁寧な命令(〜なさい)+終助詞 よ/ね も同じ(話しなさいよ/食べなさいね)。話しなさい→よ が未観測で、花+し+なさい+よ に負けて
            // はなしなさいよ が 花しなさいよ だった(3955、ユーザ指定)
            if isKanaIdentity, readingID == SID.よ || readingID == SID.ね,
                prevIsInflectionDerived, prev.endsWithLiteral("なさい") {
                base = min(base, Self.multiClauseFinalParticleAfterPredicateCost)
            }
            // て形+よかった(作らなくてよかった/来てよかった)は かな。単文節の seed(よかった→かな先頭)と同じ向きにそろえる。
            // 活用派生の 良かった(定額)が かな識別より 800 安く、つくらなくてよかった が 作らなくて良かった だった(ユーザ指定)
            if isKanaIdentity, reading.startsWithLiteral("よかっ"),
                prevIsInflectionDerived || prevIsKanaIdentity,
                let prevLast = prev.last, prevLast == "て" || prevLast == "で" {
                penalty -= Self.multiClauseKanaYokattaAfterTeBonus
            }
            // 両(車両の助数詞)は数(3両/何両)の後ろにだけ付く。名詞+両(出典両)は作らない(3769、ユーザ報告)
            if surface.isLiteral("両"), reading.isLiteral("りょう"), !prevIsBOS,
                let prevLast = prev.last, !prevLast.isNumber, !"一二三四五六七八九十百千何数".contains(prevLast) {
                penalty += Self.multiClauseRyouCounterAfterNounPenalty
            }
            // 名詞の直後で格助詞 に を頭に飲み込んだ述語(似合います/似とって/担っています/煮付けたい)の減点(定数コメント参照。3693)。
            // 3695 で DP の辺の規則からここへ移した(2 番め以降の変種の差分にも効かせる。マダムにつけたい の 2・3 番めが
            // マダム煮付けたい/マダム煮つけたい だった)。文頭(にあいます→似合います)は対象外
            if isInflectionDerived || isDictionaryFormPredicate, !prevIsBOS, !prevIsKanaIdentity,
                !prevIsInflectionDerived, !prevIsDictionaryFormPredicate,
                reading.first == "に",
                let head = surface.first, Self.multiClauseNiSwallowingVerbHeads.contains(head) {
                penalty += Self.multiClauseNiSwallowingVerbHeadPenalty
            }
            // て/で の直後の ます は丁寧の助動詞(になってます/してます)。増す(増す/増し)に替えた になって増す が 2 番めに
            // 出ていた(4059 の実機確認で見つけた)
            if reading.startsWithLiteral("ま"), surface.startsWithLiteral("増"), !prevIsBOS,
                let prevLast = prev.last, prevLast == "て" || prevLast == "で" {
                penalty += Self.multiClauseMasuAfterTeFormPenalty
            }
            // て形の直後の 他国(専念して+他国を)。してた+コク に割れて 専念してたコクを だった(日本国憲法前文。4062、ユーザ指定)
            if surface.isLiteral("他国"), !prevIsBOS, prev.last == "て" {
                penalty -= Self.multiClauseTakokuAfterTeFormBonus
            }
            // 漢字の語の直後の しょうが…(しょうがない)で、その語の読み+しょう が辞書の語になるなら下げる(定数コメント参照。4066)
            if !prevIsBOS, surface.startsWithLiteral("しょうが"), let prevReading,
                Self.containsKanjiCandidate(prev),
                store.wordCosts(for: prevReading + "しょう").contains(where: { $0.value < KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor }) {
                penalty += Self.multiClauseShougaAfterShouCompoundPenalty
            }
            // 文頭の 担う(になっています→担っています)も下げる。担う は を の後ろ(役割を担っています)で使い、文頭で打つ
            // になって〜 は ○○になっています の続きがふつう(4058、ユーザ指定)。似る(にあいます→似合います)は文頭でも残す
            if isInflectionDerived || isDictionaryFormPredicate, prevIsBOS, reading.startsWithLiteral("にな"),
                let head = surface.first, head == "担" || head == "荷" {
                penalty += Self.multiClauseNinauAtSentenceStartPenalty
            }
            // 受身・可能の られる は動詞の後ろにだけ付き、名詞の直後には来ない。かねとられるのかな が 人名 カ子ト/金戸+られる で、
            // 金+と+られる(とられる)/金+取られる に 111 差で勝っていた(ユーザ報告 3695)。1 字の名詞(見/来/居/寝/出)は
            // 動詞の字でもあるので対象外
            if isKanaIdentity, !prevIsBOS, !prevIsKanaIdentity, !prevIsInflectionDerived,
                reading.startsWithLiteral("られ"), prev.count >= 2 {
                penalty += Self.multiClauseRareruAfterNounPenalty
            }
            // 杯 を ばい/ぱい と読むのは数の後ろの連濁(3杯/一杯/何杯)だけ。それ以外の ばい は 倍/枚 等で、ばいになったそうね の
            // 2 番めが 杯になった だった(ユーザ指定 3695)。数字を確定した後の 3+ばい は助数詞の前置(digitContextCounterBoostedCandidates)が受け持つ
            // 石(こく)も同じで、数の後ろ(五百万石/百石)の単位だけ。それ以外の こく は コク(豊かなコク/コクがあり。確認表 3697 の
            // [直す]、3736。石 4945 が コク 7040 より安く 豊かな石 だった)
            if (surface.isLiteral("杯") && (reading.isLiteral("ばい") || reading.isLiteral("ぱい"))) || (surface.isLiteral("石") && reading.isLiteral("こく")),
                prevIsBOS || !(prev.last.map { $0.isNumber || "一二三四五六七八九十百千何数".contains($0) } ?? false) {
                penalty += Self.multiClauseSequentialVoicingHaiAfterNonNumeralPenalty
            }
            // 指示語(その/この/あの/どの)の直後の 間 は あいだ/かん で、ま とは読まない(定数コメント参照。3739)
            // 指示語の直後の助詞(その+まで+も)も、指示語は名詞を修飾するので立たない(なぱでもそのまでも が ソノマ でなかった)
            if prevID == SID.その || prevID == SID.この || prevID == SID.あの || prevID == SID.どの {
                if reading.isLiteral("ま"), surface.isLiteral("間") {
                    penalty += Self.multiClauseDemonstrativeMaPenalty
                } else if reading.isLiteral("かん"), surface.isLiteral("間"), prevID != SID.どの,
                    followingKnown, followingCharacter.map(Self.multiClauseNounSuffixFollowerCharacters.contains) ?? true {
                    // 指示語+間(かん)(その間/この間。定数コメント参照。4266)
                    penalty -= Self.multiClauseDemonstrativeKanBonus
                } else if isKanaIdentity, Self.multiClauseDemonstrativeFollowingParticles.contains(reading) {
                    penalty += Self.multiClauseDemonstrativeMaPenalty
                }
            }
            // 二(ふた)の直後の助詞(定数コメント参照。3740)
            if isKanaIdentity, prevID == SID.二, prevReading.isLiteral("ふた"), Self.multiClauseCollocationBridgeParticlesID.contains(surfaceID) {
                penalty += Self.multiClauseFutaNumeralBeforeParticlePenalty
            }
            // 意向形 しよう の直後の する の活用(定数コメント参照。3739)
            if isKanaIdentity, prevID == SID.にしよう || prevID == SID.しよう,
                let first = reading.first, first == "し" || first == "さ" || first == "す" || first == "せ" {
                penalty += Self.multiClauseVolitionalBeforeSuruPenalty
            }
            // 複合語の中でだけ使う読みの語(喧嘩=げんか、林=りん)は、前が文頭か かな のときは減点(定数コメント参照。3736、4261)。
            // 述語の連体形の直後(合格しちゃった+湖、行った+店)も 1 語の名詞の位置なので同じ(4264)。連用形の名詞(持ち帰り+店)は対象外
            // かな の名詞(ひまわり+亭、こども+館)の直後は、名詞の直後なので減点しない(4265)
            if !isKanaIdentity,
                prevIsBOS || prevIsKanaIdentity || prevIsDictionaryFormPredicate
                    || (prevIsInflectionDerived && (prev.last.map { "ただるい".contains($0) } ?? false)),
                Self.multiClauseCompoundOnlyReadingsBySurface[surface]?.contains(reading) == true,
                prevIsBOS || !prevIsKanaIdentity || !isKanaNoun(prev) {
                penalty += Self.multiClauseCompoundOnlyReadingAfterNonNounPenalty
            }
            // 名詞の直後に付く 1 字(ワイン祭/新潟米/山田邸)の加点(定数コメント参照。4265)
            // 後ろが文の終わりか助詞のときだけ(じろんどがわさいかりゅう の 最下流 が 川+祭+下流 になった。後ろの字は DP と変種の評価だけが渡す)
            // 数+カタカナの単位 の 1 語(60キロ/3000メートル)は合成の節点だが、カタカナ語の行(60キロ級)だけは当てる(4267)
            let prevIsNumeralUnitCompound = prevIsInflectionDerived
                && (prev.first.map { $0.isNumber || Self.multiClauseCounterNumeralCharacters.contains($0) } ?? false)
                && Self.multiClauseKatakanaUnitSurfaces.contains(where: { prev.hasSuffix($0) })
            // 数+助数詞 の 1 語(2か国/3社)の直後は、数: の行だけを当てる(2か国間。4268)
            let prevIsNumeralCompound = prevIsInflectionDerived && Self.isNumericCompoundSurface(prev)
            if !isKanaIdentity, !prevIsBOS, !prevIsInflectionDerived || prevIsNumeralCompound, !prevIsDictionaryFormPredicate,
                let suffixBonuses = Self.multiClauseNounSuffixBonusesBySurface[surface],
                followingKnown, followingCharacter.map(Self.multiClauseNounSuffixFollowerCharacters.contains) ?? true {
                let prevIsNoun = prevIsKanaIdentity ? isKanaNoun(prev) : Self.isNounTailForSuffix(prev)
                for entry in suffixBonuses where entry.reading == reading {
                    if prevIsNumeralCompound {
                        switch entry.condition {
                        case .katakanaWord:
                            if prevIsNumeralUnitCompound { penalty -= entry.bonus }
                        case .numeralCompound:
                            penalty -= entry.bonus
                        default:
                            break
                        }
                        continue
                    }
                    switch entry.condition {
                    case .anyNoun:
                        if prevIsNoun { penalty -= entry.bonus }
                    case .surname:
                        if prevIsNoun, !prevIsKanaIdentity, let prevReading, store.personNameKinds(for: prevReading)[prev] == "姓" {
                            penalty -= entry.bonus
                        }
                    case .kanaNoun:
                        if prevIsNoun, prevIsKanaIdentity { penalty -= entry.bonus }
                    case .kanaWord:
                        // 名詞でない かな の語(わくわく/すっきり。4266)
                        if !prevIsNoun, prevIsKanaIdentity, prev.count >= 3 { penalty -= entry.bonus }
                    case .katakanaWord:
                        // カタカナだけの語(トップ級/エース級。4267)。単位(メートル/キロ)は除く: 数+単位+級 は 1 語の形(3000メートル級)が
                        // あり、加点すると さんぜんめーとるきゅう が 3千+メートル+級 になる
                        if prevIsNoun, !prevIsKanaIdentity, Self.isKatakanaString(prev),
                            !Self.multiClauseKatakanaUnitSurfaces.contains(prev) {
                            penalty -= entry.bonus
                        }
                    case .numeralCompound:
                        break
                    case .nounClass(let members):
                        // 名詞の組(部門間/親子間、唐揚げ定食。4267)
                        if members.contains(prev) { penalty -= entry.bonus }
                    }
                }
            }
            // だろう/でしょう を途中で漢字・カタカナの語へ区切らない(だ+労使/だろ+牛/でしょ+宇)。いるだろうし が 居るだ労使 だった
            // (ユーザ報告 3710)。かなのまま続く形(読んだ+ろう の口語)は対象外。ID の比較で絞ってから読みを見る
            if !isKanaIdentity, prevIsKanaIdentity, prevID == SID.だ || prevID == SID.だろ || prevID == SID.でしょ,
                reading.hasPrefix(prevID == SID.だ ? "ろう" : "う") {
                penalty += Self.multiClauseSplitDarouPenalty
            }
            // 〜かどこか(上野かどこかで)の前は場所の名詞で、準体助詞 の の直後には来ない。上+の+かどこか(上のかどこかで)が
            // 上野+かどこか より安く、上野 が 1 つも出なかった(3760、ユーザ報告)
            if reading.startsWithLiteral("かどこ"), (prevID == SID.の && prevIsKanaIdentity) || prev.endsWithLiteral("の") {
                penalty += Self.multiClauseKadokokaAfterNoPenalty
            }
            // 見て+補助動詞 みる(見てみたい/見てみる/見てみよう)の 1 ノード。派生の定額 7200 で、て形の後ろの かな み(補助 みる)+て+みたい
            // に割った経路(計 6042)に負け、あらためてみてみたい が あらためて+み+て+みたい(見て が 1 つも無い)になっていた(3758、ユーザ報告)
            if isInflectionDerived, reading.startsWithLiteral("みてみ"), surface.startsWithLiteral("見てみ") {
                penalty -= Self.multiClauseMiteMiruBonus
            }
            // て形(活用派生の 〜て/〜で)+漢字の述語(切って茹でる/買って帰る)は動作の連続で、て形の典型の続き方。
            // 同じ読みの名詞(切手/勝手)+述語 は助詞なしの連接で、どちらも bigram が無く単語コストの差(切手 6717 < 派生 7200)で
            // 名詞が勝っていた(きってゆでる→切手茹でる、かってかえる→勝手変える。3751、ユーザ報告)
            if !isKanaIdentity, isInflectionDerived || isDictionaryFormPredicate,
                prevIsInflectionDerived,
                let prevLast = prev.last, prevLast == "て" || prevLast == "で",
                containsKanji(surface),
                // 補助動詞(〜てほしい/〜ている/〜てみる/〜てしまう/〜てくれる/〜ていかれる→てかれる 等)はかなが正書なので対象外
                !Self.multiClauseTeFormAuxiliaryReadingPrefixes.contains(where: { reading.hasPrefix($0) }) {
                penalty -= Self.multiClauseTeFormBeforePredicateBonus
            }
            // 連用形+まくる(荒らされまくり/食べまくった)の まくる は補助動詞でかなが正書。捲り(7540)/海人草 が
            // 荒らされ の後ろに付いていた(3730、ユーザ報告)
            if isKanaIdentity, prevIsInflectionDerived,
                Self.multiClauseMakuruAuxiliaryReadings.contains(reading) {
                base = min(base, Self.multiClauseFinalParticleAfterPredicateCost)
            }
            // 述語(活用派生/辞書形)直後の疑問終助詞「か」1字もクランプ(2700)。2字以上のクラスタと
            // 違い 1字は こんな(来ん+な)退行のため除外していたが、か は 来れる+か / 行ける+か の
            // 述語直後で終助詞以外の解釈がなく、素通り(3565+500)だと これ+ルカ(人名)の分割に
            // 負けていた(これるか→これルカ。ユーザ報告 2700)
            // 数量語(2枚/3本)は活用派生の印で供給されるが述語ではない(2枚+か+って が 2枚買って に勝っていた。3704)
            // 生成ノード(2枚/3本)と 和語数詞+つ(二つ、curated)が対象。辞書語全般(五男)まで広げると いつおきたか→五男来たか
            let prevIsNumericCompound = !prevIsBOS && (prevIsInflectionDerived || prev.endsWithLiteral("つ"))
                && Self.isNumericCompoundSurface(prev)
            if readingID == SID.か, surfaceID == SID.か,
                !prevIsBOS,
                (prevIsInflectionDerived && !prevIsNumericCompound) || prevIsDictionaryFormPredicate {
                base = min(base, Self.multiClauseFinalParticleAfterPredicateCost)
            }
            // 数量語の直後の活用派生の述語(定数コメント参照。3704)
            // 期間(3日/2か月)の直後は 経つ の規則に任せる(3日+立って を持ち上げて 三日経って に勝ってしまう)
            if prevIsNumericCompound, isInflectionDerived, !isKanaIdentity,
                !Self.isNumericCompoundSurface(surface), Self.containsKanjiCandidate(surface),
                Self.multiClausePredicateAfterNumericCompoundSuffixes.contains(where: { surface.hasSuffix($0) }),
                !Self.multiClauseDurationCounterBareSurfaces.contains(where: { prev.hasSuffix($0) }) {
                penalty -= Self.multiClausePredicateAfterNumericCompoundBonus
            }
            // 数量語の直後の かな あった(定数コメント参照。4258)。1つ は外す(防音の部屋がひとつあった は かな が先)
            if prevIsNumericCompound, isInflectionDerived, isKanaIdentity, reading.startsWithLiteral("あっ") || reading.startsWithLiteral("ありま"),
                !prev.isLiteral("1つ"), !prev.isLiteral("一つ"), !prev.isLiteral("ひとつ"),
                !Self.multiClauseMeetingCounterSuffixes.contains(where: { prev.hasSuffix($0) }),
                !Self.multiClauseDurationCounterBareSurfaces.contains(where: { prev.hasSuffix($0) }) {
                penalty -= Self.multiClauseExistenceAfterNumericCompoundBonus
            }
            // 3回/3人 の直後は 会う(さんかいあう が 3回合う だった。合う を下げると 山海合う に負けるので 会う を上げる。4258)
            if prevIsNumericCompound, !isKanaIdentity, reading.startsWithLiteral("あ"), surface.startsWithLiteral("会"), !surface.startsWithLiteral("会わせ"),
                Self.multiClauseMeetingCounterSuffixes.contains(where: { prev.hasSuffix($0) }) {
                penalty -= Self.multiClauseMeetAfterCounterBonus
            }
            // 方角 1 字の直後の複数接尾辞 ら(定数コメント参照。3705)
            // 前ノードは 北 単独とは限らず 栄町北(複合地名の 1 ノード)にもなるので末尾の字で見る
            if readingID == SID.ら, surfaceID == SID.ら, !prevIsBOS, !prevIsKanaIdentity,
                let last = prev.last, Self.multiClauseDirectionTailCharacters.contains(last) {
                penalty += Self.multiClausePluralRaAfterDirectionPenalty
            }
            // い形容詞の直後の 方(かた。定数コメント参照。3711)
            if surfaceID == SID.方, readingID == SID.かた, !prevIsBOS, !prevIsKanaIdentity,
                prevIsDictionaryFormPredicate || prevIsInflectionDerived, prev.endsWithLiteral("い") {
                penalty -= Self.multiClauseKataAfterAdjectiveBonus
            }
            // 比況の みたい(定数コメント参照。3715): 助詞のかなの直後の かな みたい* を床 1500 に
            if isKanaIdentity, Self.multiClauseMitaiAuxiliaryReadingsID.contains(readingID),
                prevIsKanaIdentity, Self.multiClauseMitaiPrecedingParticleSurfacesID.contains(prevID) {
                base = min(base, Self.multiClauseMitaiAuxiliaryCost)
            }
            // 様子・程度の副詞の直後の助詞 は(定数コメント参照。4105)
            if surfaceID == SID.は, readingID == SID.は, !prevIsBOS, Self.multiClauseAdverbsNotTakingTopicParticle.contains(prev) {
                penalty += Self.multiClauseTopicParticleAfterMannerAdverbPenalty
            }
            // 思い/想い(名詞)の直後のカタカナ語は 重い+名詞(定数コメント参照。4105)
            if prevReadingID == SID.おもい, prev.isLiteral("思い") || prev.isLiteral("想い"), surface.count >= 2,
                Self.isKatakanaString(surface) || (containsKanji(surface) && !isInflectionDerived && !isDictionaryFormPredicate) {
                penalty += Self.multiClauseOmoiNounBeforeKatakanaPenalty
            }
            // 述語の直後の ママ(定数コメント参照。4111)
            if surface.isLiteral("ママ"), prevIsInflectionDerived || prevIsDictionaryFormPredicate {
                penalty += Self.multiClauseMamaAfterPredicatePenalty
            }
            // 連体詞(小さな/大きな)の直後の格助詞(定数コメント参照。4112)。整数 ID の判定を先に
            if isKanaIdentity, Self.multiClauseCaseParticleSurfacesID.contains(surfaceID),
                Self.multiClauseAdnominalWithoutParticleSurfaces.contains(prev) {
                penalty += Self.multiClauseCaseParticleAfterAdnominalPenalty
            }
            // て形の直後の イカれ…(定数コメント参照。4112)
            // かな の て形(おいて/ついて)の直後も同じ(置いて を下げると おいて+イカれそう に移った)
            if isInflectionDerived, surface.startsWithLiteral("イカ"), reading.startsWithLiteral("いか"), let prevLast = prev.last,
                (prevIsInflectionDerived && (prevLast == "て" || prevLast == "で"))
                    || (prevLast == "て" && prev.allSatisfy { ("ぁ"..."ゖ").contains($0) }) {
                penalty += Self.multiClauseIkareAfterTeFormPenalty
            }
            // サ変動詞の 〜する+と(定数コメント参照。4107)
            if surfaceID == SID.と, readingID == SID.と, prevIsInflectionDerived, prev.endsWithLiteral("する"), prev.count >= 4 {
                base = min(base, Self.multiClauseToAfterSuruVerbCost)
            }
            // 形容詞の連体形+方(ほう)(定数コメント参照。4102)
            if surfaceID == SID.方, readingID == SID.ほう, prevIsDictionaryFormPredicate, prev.endsWithLiteral("い") {
                base = min(base, Self.multiClauseHouAfterAdjectiveCost)
            }
            // 述語の直後の かな の よう(定数コメント参照。4112)
            if isKanaIdentity, readingID == SID.よう, prevIsDictionaryFormPredicate || prevIsInflectionDerived {
                base = min(base, Self.multiClauseKanaYouAfterPredicateCost)
            }
            // 漢字の名詞の直後の 十日(定数コメント参照。4112)
            // かな の語(やま/かわ/おか)・ラテン文字の語(yama)の直後も同じ。助詞(の/は/に)の直後は日付
            if !prevIsBOS, reading.isLiteral("とおか"), surface.isLiteral("十日") || surface.isLiteral("10日"), let prevTail = prev.last,
                prevIsKanaIdentity
                    // お+か+十日(おかとおかのあいだ)のような かな 1 字の刻みの後ろも下げる。格助詞と の/や の直後は日付
                    ? !(Self.multiClauseCaseParticleSurfacesID.contains(prevID) || Self.multiClauseTenthDayKanaPrevSurfaces.contains(prev))
                    : !Self.multiClauseTenthDayPrevTailCharacters.contains(prevTail) {
                penalty += Self.multiClauseTenthDayAfterNounPenalty
            }
            // 助詞でない語の直後の 那覇(定数コメント参照。4113)
            if surface.isLiteral("那覇"), !prevIsBOS, prev.last != "県",
                !(prevIsKanaIdentity && (Self.multiClauseCaseParticleSurfacesID.contains(prevID) || prevID == SID.の)) {
                penalty += Self.multiClauseNahaAfterNonParticlePenalty
            }
            // 名詞の直後の 嵌まる/嵌る の活用の語(定数コメント参照。4113)
            // 嵌まり は辞書の語(名詞)でもあるので活用の語に限らない。かな の代名詞(ぼく/わたし)の直後も名詞の直後と同じ
            if !prevIsBOS, !prevIsInflectionDerived, reading.startsWithLiteral("はま"),
                let head = surface.first, head == "嵌" || head == "塡" || head == "填",
                !prevIsKanaIdentity || Self.multiClauseKanaPronounSurfaces.contains(prev) {
                penalty += Self.multiClauseHamaruAfterNounPenalty
            }
            // 一段の 連用形+まい(定数コメント参照。4112)。まい の手前が う段でない活用の語。〜てしまい(食べてしまい)は しまう の連用形なので除く
            if isInflectionDerived, !isKanaIdentity, surface.endsWithLiteral("まい"), reading.endsWithLiteral("まい"),
                let beforeMai = reading.dropLast(2).last, beforeMai != "し", !Self.multiClauseGodanDictionaryFormTails.contains(beforeMai) {
                penalty += Self.multiClauseVowelStemNegativeConjecturePenalty
            }
            // よう の直後の ななつ(定数コメント参照。4112)
            if prevReadingID == SID.よう, reading.isLiteral("ななつ") {
                penalty += Self.multiClauseSevenAfterYouPenalty
            }
            // かな あった(ある の過去)の同点割り(定数コメント参照。3715)
            if isKanaIdentity, Self.multiClauseExistentialAttaReadingsID.contains(readingID) {
                penalty -= Self.multiClauseKanaAttaTieBreakBonus
            }
            // 文頭の 事+助詞(ことさえ/ことも)は形式名詞のかなを先に(定数コメント参照。3713)
            if prevStartsSentence, prevID == SID.事, prevReadingID == SID.こと, isKanaIdentity,
                Self.multiClauseSentenceInitialKotoParticleSurfacesID.contains(surfaceID) {
                penalty += Self.multiClauseSentenceInitialKotoKanjiPenalty
            }
            // 時の名詞の直後の 合った/合う(定数コメント参照。3711)
            if isInflectionDerived, surface.startsWithLiteral("合"), reading.startsWithLiteral("あ"),
                Self.multiClauseTemporalNounSurfacesBeforeAu.contains(prev) {
                penalty += Self.multiClauseAuAfterTemporalNounPenalty
            }
            // 動詞て形(活用派生)直後の いって(定数コメント参照。2628)
            if readingID == SID.いって, prevIsInflectionDerived,
                prev.endsWithLiteral("て") || prev.endsWithLiteral("で") {
                if surfaceID == SID.行って {
                    base = min(base, Self.multiClauseTeIkuAuxiliaryCost)
                } else if surfaceID == SID.一手 {
                    penalty += Self.multiClauseTeNounItteAfterTeFormPenalty
                }
            }
            // 動詞て形(活用派生)直後の短いカタカナ化ノード(≤2かな)は減点(2642)。
            // さがっちゃってるね→下がっちゃて+ルネ(人名)のように、てる/るね/みて 等の
            // 補助・終助詞領域をカタカナ人名がLMバイアスで乗っ取る。て形直後に無空白で
            // カタカナ固有名が続く日本語は不自然なので一般則で沈める(curated は除外)。
            if !isCurated, !isKanaIdentity, reading.count <= 2,
                prevIsInflectionDerived,
                prev.endsWithLiteral("て") || prev.endsWithLiteral("で"),
                Self.isNonNativeScriptSurface(surface) {
                penalty += Self.multiClauseTeKatakanaShortNounPenalty
            }
            // コピュラ だ の直後の追加語彙の短い非かな断片(ろー→raw/ロー 等)は
            // だろー クラスタの乗っ取り(すごいだろー→すごいだraw)。だ+外来語の
            // 無空白連結は非文なので減点する(ユーザー報告 2618)。
            if prevID == SID.だ, isCurated, !isKanaIdentity, reading.count <= 2 {
                penalty += Self.multiClauseKanaShiAfterNonPredicatePenalty
            }
            // 表外訓はかな正書が実勢(定数コメント参照)。連文節でだけ漢字表層を減点する。
            if surfaceIsKanaOrthodoxDemoted {
                penalty += Self.multiClauseKanaOrthodoxKanjiPenalty
            }
            // 星座は標準和名(定数コメント参照。2895)。標準名以外の 〜座(大熊座/サソリ座)を減点
            if let standard = Self.multiClauseConstellationStandardSurfacesByReadingByID[readingID] {
                if surface == standard {
                    // 標準名は収穫コスト(18554 級→床 8700)でかな素通り(さそりざ 8734)にも負けるので持ち上げる
                    penalty -= Self.multiClauseConstellationKanjiPenalty
                } else if surface.endsWithLiteral("座") {
                    penalty += Self.multiClauseConstellationKanjiPenalty
                }
            }
            // Wikipedia 偏りの同音語(官僚/呼称/河川/大気/対比/人命)を連文節でだけ後ろへ(定数コメント参照。2890)。
            // サ変派生(対比した/退避した)は読み・表層とも接頭一致で見る
            // かな表記の降格(定数コメント参照。3442)
            if isKanaIdentity, let demotion = Self.multiClauseKanaIdentityDemotionsByReading[reading] {
                penalty += demotion
            } else if isKanaIdentity,
                let entry = Self.multiClauseKanaIdentityDemotionsByStem.first(where: { reading.hasPrefix($0.stem) }) {
                // 活用形のかな(あぶなく/あぶなけれ 等)も同じだけ下げる(定数コメント参照。3733)
                penalty += entry.demotion
            }
            // て形のかな(なれている)を漢字(慣れている)の後ろへ。に/く の後の なれて で区切れる形(先生になれて/優しくなれて)は
            // 可能形なので残す。可能形は てきた/ている とは続かない(仕事になれてきた は 慣れて。3749、ユーザ指摘)(定数コメント参照。3748)
            if isKanaIdentity,
                let entry = Self.teFormKanjiLeadStems.first(where: { reading.hasPrefix($0.kanaStem + "て") }),
                prevID != SID.に && !prev.endsWithLiteral("く") || reading != entry.kanaStem + "て" {
                penalty += Self.multiClauseTeFormKanaDemotion
            }
            // 1 かなの語幹+そ(酸そ/濃そ/憂そ)は作らない(すそは が 酸そは、〜こそ が 濃そ。語幹+そ は 4271)
            if isInflectionDerived, reading.count == 2, reading.last == "そ" {
                penalty += Self.multiClauseForbiddenPenaltyCost
            }
            // 文の中の あつい/あつく/あつかった/あつすぎる は 暑 を先に(定数コメント参照。4271)
            if !prevIsBOS, surface.first == "暑", isInflectionDerived || isDictionaryFormPredicate,
                Self.multiClauseHotWeatherReadingPrefixes.contains(where: { reading.hasPrefix($0) }) {
                penalty -= Self.multiClauseHotWeatherInSentenceBonus
            }
            if !isKanaIdentity {
                // 活用派生でない語は読みの完全一致だけなので辞書引き(打鍵あたり全ノード×全キーの走査をやめる。3625)。
                // 派生は読みの接頭一致が要る
                if isInflectionDerived {
                    penalty += derivedHomophoneDemotion(readingID: readingID, surfaceID: surfaceID, reading: reading, surface: surface)
                } else if let demotion = ConversionRuleTables.homophoneDemotions[reading, surface] {
                    penalty += demotion
                }
            }
            // 連用形/語幹(派生の え段)+終助詞 よ/よね/よな(さけ+よね)は非文。LM に 裂け→よね が観測され 1200 と安く、
            // 酒+よね(未観測、8700)に勝って うまい裂けよね になっていた。名詞を押しのけない(3635)
            if isKanaIdentity, !prevIsBOS, prevIsInflectionDerived,
                Self.multiClauseSentenceFinalYoReadingsID.contains(readingID),
                let prevTail = prev.last, Self.multiClauseVowelStemImperativeYoStemTails.contains(prevTail) {
                penalty += Self.multiClauseVowelStemImperativeYoPenalty
            }
            // 一段動詞の文語命令形 〜けよ/〜べよ(避けよ/裂けよ/食べよ)。口語の断片 さけよ/さけよね の よ は終助詞で、
            // 名詞(酒)+よ が正しいのに、派生 1 ノードが安く うまい酒よ を うまい避けよ が押しのけていた(3635)。
            // 派生の命令形だけを降格する(単文節の さけよ は別経路で影響しない)
            if isInflectionDerived, surface.count >= 3 {
                // 〜けよ / 〜けよね / 〜けよな(命令形+終助詞の派生)
                let tail = surface.endsWithLiteral("よ") ? 1 : ((surface.endsWithLiteral("よね") || surface.endsWithLiteral("よな")) ? 2 : 0)
                if tail > 0, surface.count >= tail + 2,
                    let stemTail = surface.dropLast(tail).last, Self.multiClauseVowelStemImperativeYoStemTails.contains(stemTail) {
                    penalty += Self.multiClauseVowelStemImperativeYoPenalty
                }
            }
            // かなで書く言葉(所謂/即ち/下さい/事/此処 等。KanaSpellingTable、3404)。抑制する仲間は禁止級の減点で実質落とし、
            // 抑制しない仲間は かな の後ろに回る程度に下げる。追加語彙・学習語彙(curated)は対象外
            // 形式名詞(事/時/為)は述語の直後(行くとき/食べること)だけ。文頭や名詞の位置(時は金なり/事の起こり)は普通の名詞として残す
            if !isKanaIdentity, !isCurated,
                let category = KanaSpellingTable.categoryByReadingAndSurface[reading]?[surface],
                category != .formalNoun || prevIsInflectionDerived || prevIsDictionaryFormPredicate
                    // 連体の な(そんな/こんな/静かな)の直後も述語の直後と同じ形式名詞の用法(そんなとき/静かなところ。3778、ユーザ指定)
                    || prev.endsWithLiteral("な")
                    // 文頭の 程 は直前の数量(50%+ほど回復した)が入力の外にあるだけで、述語の直後と同じ用法(3600、ユーザ報告)。
                    // 単文節は ほど が先頭なのに連文節だけ 程回復した になっていた。程度の 程 は文頭の名詞用法がほぼ無い
                    || (prevIsBOS && surface.isLiteral("程")) {
                if kanaSpellingSuppressed.contains(category) {
                    penalty += Self.multiClauseForbiddenPenaltyCost
                } else if category != .adverbKanaFirst {
                    penalty += Self.multiClauseKanaSpellingKanaFirstPenalty
                }
                // 副詞(漢字も残す)は漢字を下げず、下の かな側の加点だけで「かなをその漢字のすぐ上に」(単文節の place と同じ。3552)。
                // 漢字を下げると同音の別語(糖分/須玖/始めて)が繰り上がる
            }
            // 名詞以外の熟字訓やそれに類するもの(流石/沢山/矢張り 等。CompoundReadingTable、X.7、4073)のうち X.8 から移した語は、
            // X.8 にあったときと同じく禁止級の減点で実質落とす(今と同じ動き)。追加語彙・学習語彙(curated)は対象外。
            // 新しい語(上手/派手/健気)は格子では落とさない。落とすと かな(じょうず/はで)に LM の値段が無く、上図にできた/
            // 歯で名服 に割れた。区切りは漢字のまま決め、変換の結果で かな に置き換える(compoundReadingSuppressedSentenceCandidates)
            if !isKanaIdentity, !isCurated, activeCompoundReading.latticeForbiddenSurfacesByReading[reading]?.contains(surface) ?? false {
                penalty += Self.multiClauseForbiddenPenaltyCost
            }
            // 副詞(漢字も残す)を抑制しないとき、かな識別を同じ読みの漢字(特に 4238)のすぐ上に置く加点(とくに 5744 → 4038)。
            // 文頭(特に気をつけて)にも効かせるため transitionCost の中に置く(3552)
            // かなが LM に無い(ひさしぶり: 久しぶり 6763 のみ収録、とうぶん: 当分 のみ)ときは、表(読み→漢字からの差)にある読みに限り
            // 基礎コスト(未収録 8700、または借りた bigram)を「漢字のこの遷移でのコスト+差」に置き換える(ひさしぶり は漢字の 200 上、
            // とうぶん は 50 下=当分の間 の次。3634-3636、ユーザ指定)。漢字のコストは bigram(prev→漢字)があればそれ、無ければ
            // unigram+バックオフ(文頭の 当分 7488 = 6988+500。unigram だけと比べると 400 上に置いてしまい とうぶんの間 が先頭だった)。
            // 表に無い読みは従来どおり触らない
            if isKanaIdentity, !kanaSpellingSuppressed.contains(.adverbKanaFirst),
                let entries = KanaSpellingTable.categoryByReadingAndSurface[reading] {
                let kanjiCosts = entries.compactMap { entry -> (surface: String, unigram: Int)? in
                    guard entry.value == .adverbKanaFirst, !Self.kanaSpellingKanjiLeadExceptions.contains(entry.key),
                        let unigram = unigramCosts[entry.key] else { return nil }
                    return (entry.key, unigram)
                }
                if let kanji = kanjiCosts.min(by: { $0.unigram < $1.unigram }) {
                    if let kanaUni = unigramCosts[surface] {
                        if kanaUni + Self.multiClauseKanaSpellingKanaFirstMargin > kanji.unigram {
                            penalty -= kanaUni + Self.multiClauseKanaSpellingKanaFirstMargin - kanji.unigram
                        }
                    } else if let offset = Self.multiClauseKanaSpellingNoUnigramKanaOffsetByReading[reading] {
                        let kanjiBigram = bigramCostByIDPair[MultiClauseSymbols.pairKey(prevID, symbolID(kanji.surface))]
                        let kanjiBase = min(kanjiBigram ?? Int.max, kanji.unigram + Self.multiClauseBackoffCost)
                        penalty += kanjiBase + offset - base
                    }
                }
            }
            // 稀な語幹の活用派生(動じよう)は同点の常用語(同じよう)の後ろに(定数コメント参照。2890)。
            // 格助詞の直後(何事にも動じない)は本来の用法なので触らない
            if isInflectionDerived, !Self.multiClauseCaseParticleSurfacesID.contains(prevID), prevID != SID.にも {
                for (stem, rareStemPenalty) in Self.multiClauseRareDerivedStemPenalties where surface.hasPrefix(stem) {
                    penalty += rareStemPenalty
                }
            }
            // 関西方言の ている→とる 縮約(騙しとった)は標準形(騙し取った)の後ろに(定数コメント参照。2887)
            if isInflectionDerived, !isKanaIdentity, Self.isKansaiTeOruContractionSurface(surface) {
                penalty += Self.multiClauseKansaiTeOruContractionPenalty
            }
            // カタカナ強調/交ぜ書きモードのノード別ペナルティ(suppress=100000/demote=6000)
            penalty += scriptVariantPenalty
            return base + penalty
        }

        // 先頭の語+格助詞1字(かじゅうの 等): 先頭スパンに表層が2つ以上あるときだけ、単文節の最終先頭を
        // 引いてそのノードにボーナス(定数コメント参照。2720)。単文節 1 回ぶんの計算が増えるが
        // この形の入力に限る
        if n >= 3, let tailChar = chars.last, Self.multiClauseSingleTopParticleTails.contains(tailChar) {
            let leadEnd = n - 1
            let leadSurfaces = nodes.filter { $0.start == 0 && $0.end == leadEnd }.map(\.surface)
            // 時相名詞キャップ(昨日/最近 等)で手調整済みの語は助詞ごとの均衡を崩さないよう対象外
            if leadSurfaces.count >= 2,
                !leadSurfaces.contains(where: { Self.multiClauseConversationalTemporalNounUnigramCaps[$0] != nil }) {
                let leadReading = prefixReadingByStart[leadEnd]
                // 単文節先頭+この助詞の bigram が実観測のときだけ(未観測=LM が構造的に否定している形
                // (最近が 等)は上書きしない)
                if let singleTop = candidates(for: leadReading, limit: 1, systemCandidateMode: systemCandidateMode).first,
                    leadSurfaces.contains(singleTop),
                    bigramCosts["\(singleTop)\t\(tailChar)"] != nil {
                    singleTopLeadNodeBonuses["0-\(leadEnd)-\(singleTop)"] = Self.multiClauseSingleTopBeforeParticleBonus
                }
            }
        }


        // --- 4. Viterbi DP(ノード = (span, 表層)) ---
        let infinity = Int.max / 4
        // DP 本体を関数化(2736): 最良経路のほか「先頭文節を seed の次順位に固定した最良経路」を
        // 第2候補として作るために、開始ノードを1つに限定して再実行できるようにする
        // forcedBoundary(2771): その位置に文節境界を強制する(跨ぐノードを使わない)最良経路。
        // 助詞を呑んだ派生動詞(出直してた)の代替経路(で+直してた)を作るのに使う
        // requiredNodeIndices(2771): 指定ノードを必ず使う最良経路(並列動詞の表記を揃えた経路用)。
        // 指定ノードのスパンと重なる他ノードは使わない
        // 借用用の助動詞末尾はノードごとに 1 回だけ求める(遷移ごとに hasSuffix の列挙を繰り返していた。3038)
        let auxTailByNode: [String?] = nodes.map { Self.auxTailForBigramBorrow(of: $0) }
        let auxTailIDByNode: [Int32?] = auxTailByNode.map { $0.map(symbolID) }
        // かな正書の読みの漢字/カタカナ表層(2884 の判定)もノードごとに 1 回(遷移ごとに Set/辞書を 2 回引いていた。3038)
        let kanaOrthodoxDemotedByNode: [Bool] = nodes.map {
            !$0.isCurated && Self.isKanaOrthodoxDemotedSurface(surface: $0.surface, reading: $0.reading)
        }
        // 前の語の表記だけで決まる判定もノードごとに 1 回(遷移ごとに Set/hasSuffix を引いていた。長い読みのプロファイル 4063)
        let personNameKindByNode: [String?] = nodes.map { personNameKindByNodeKey[$0.key] }
        let surfaceEndsWithTeOrDeByNode: [Bool] = nodes.map { $0.surface.endsWithLiteral("て") || $0.surface.endsWithLiteral("で") }
        let isCountQuestionSurfaceByNode: [Bool] = nodes.map { Self.multiClauseCountQuestionSurfaces.contains($0.surface) }
        let isMoVerbLookalikeKatakanaByNode: [Bool] = nodes.map { Self.multiClauseMoVerbLookalikeKatakanaNouns.contains($0.surface) }
        let isPersonAddressByNode: [Bool] = nodes.map { node in
            Self.multiClausePersonNounSurfaces.contains(node.surface)
                || Self.multiClausePersonHonorificSuffixes.contains(where: { node.surface.hasSuffix($0) })
        }
        #if DEBUG
        // 環境変数の参照は 1 回だけ(遷移ごとに ProcessInfo.environment を引くと辞書を毎回組み直す。2805 プロファイル)
        let traceEdges = Self.multiClauseTraceEdgesEnabled
        let traceEnabled = Self.multiClauseTraceEnabled
        #endif
        // 組の点の控え(solveViterbi の中のコメント参照。3858)。鍵は 語の番号 4 つ(各 16 ビット)なので、語が 65,535 以上なら使わない。
        // 入れ物は変換をまたいで使い回す(容量を保ったまま空にする)
        let edgeMemoEnabled = nodes.count < 0xFFFF
        var edgeDeltaMemo = scratch.edgeDeltaMemo
        scratch.edgeDeltaMemo = [:]
        edgeDeltaMemo.removeAll(keepingCapacity: true)
        defer { scratch.edgeDeltaMemo = edgeDeltaMemo }
        // 目的語で決まる動詞の表の 助詞なしの加点(金+取)は、格助詞+られ… のかなの形(と+られる)が立つ区間を覆う活用派生
        // (取られる)にも付ける。かねとられる/かねとられるのかな は 金取られる が先頭(4237 までは 3695 の指定でこの区間だけ
        // 加点を外して 金とられる を先頭にしていて、かねとられた→金取られた と字が食い違っていた。4238、ユーザ指定)。
        // noun は組の前の語(目的語)、node は後ろの語(動詞)。助詞と同じ読みの 1 字の名詞(手=て/歯=は)は、文頭にあるときだけ
        // 当てる(定数コメント参照。4238)
        func objectVerbAdjacentBonusApplies(noun: MultiClauseNode, _ node: MultiClauseNode, head: String) -> Bool {
            Self.multiClauseObjectVerbAdjacentBonusApplies(surface: node.surface, head: head)
                && (noun.start == 0 || !Self.multiClauseObjectVerbAdjacentSentenceStartOnlyNouns.contains(noun.surface))
        }
        func solveViterbi(
            allowedStartNodeIndex: Int?,
            forcedBoundary: Int? = nil,
            requiredNodeIndices: Set<Int> = [],
            // 前の打鍵の控えから移した点と前の語(boundary 以下で終わる語の分。4065)。その境界までは計算しない
            reuseSeed: (best: [Int], backPointer: [Int], boundary: Int)? = nil
        ) -> (best: [Int], backPointer: [Int], bestTotal: Int, bestEndIndex: Int, pathIndices: [Int])? {
            var best = reuseSeed?.best ?? Array(repeating: infinity, count: nodes.count)
            var backPointer = reuseSeed?.backPointer ?? Array(repeating: -1, count: nodes.count)
            let requiredNodes = requiredNodeIndices.map { nodes[$0] }
            var prevCostCeilingByBoundary = [Int?](repeating: nil, count: n + 1)

            for boundary in ((reuseSeed?.boundary ?? 0) + 1)...n {
                for idx in nodesEndingAt[boundary] {
                    let node = nodes[idx]
                    if let forcedBoundary, node.start < forcedBoundary, forcedBoundary < node.end {
                        continue
                    }
                    if !requiredNodeIndices.isEmpty, !requiredNodeIndices.contains(idx),
                        requiredNodes.contains(where: { $0.start < node.end && node.start < $0.end }) {
                        continue
                    }
                    // スパン先頭(seed/辞書順で最優先)の活用形へのボーナス(定数コメント参照)。
                    // 読み末尾が名詞化の さ のとき、形容動詞語幹(語幹→な の bigram 実績)ノードへ
                    // ボーナス。される 分割由来の安い bigram(検挙→さ532 等)を持つサ変名詞は
                    // さ側のクランプだけでは勝てない(語幹差+bigram差 > クランプ余地)ための補完。
                    // 読み途中の さ(けんきょされた 等の受身)は末尾条件で対象外(2543)。
                    let naAdjectiveSaStemBonus: Int
                    if normalized.endsWithLiteral("さ"),
                        node.end == n - 1,
                        containsKanji(node.surface),
                        let naCost = store.wordLMBigramCost(prev: node.surface, cur: "な"),
                        naCost <= Self.multiClauseNaAdjectiveBigramThreshold {
                        naAdjectiveSaStemBonus = Self.multiClauseNaAdjectiveSaStemBonus
                    } else {
                        naAdjectiveSaStemBonus = 0
                    }
                    // ノードキーは1回だけ生成して使い回す(以前は判定ごとに再生成しており、
                    // DP 全体で数千個の一時 String を作っていた。アリーナ肥大対策 2560)
                    let nodeKeySV = node.key
                    let preferredInflectionBonus = (preferredInflectedNodeKeys.contains(nodeKeySV)
                        ? Self.multiClausePreferredInflectionBonus
                        : 0)
                        + (seedOrderNounNodeBonuses[nodeKeySV] ?? 0)
                        + (sentenceOrderNodeBonuses.isEmpty ? 0 : sentenceOrderNodeBonuses[nodeKeySV] ?? 0)
                        + (singleTopLeadNodeBonuses[nodeKeySV] ?? 0)
                        + naAdjectiveSaStemBonus
                    let nodeIsShortCuratedFragment = shortCuratedFragmentNodeKeys.contains(nodeKeySV)
                    wineCapExemptForCurrentNode = !wineCapExemptNodeKeys.isEmpty && wineCapExemptNodeKeys.contains(nodeKeySV)
                    let nodeCrossedCommonWordStarts = phraseCrossedCommonWordStartsByNodeKey[nodeKeySV]
                    let nodeIsCollocationPreferredKana = collocationPreferredKanaNodeKeys.contains(nodeKeySV)
                    let nodeIsCollocationPreferredVerb = collocationPreferredVerbNodeKeys.contains(nodeKeySV)
                    let nodeScriptVariantPenalty = (scriptVariantSuppressedNodeKeys.contains(nodeKeySV) ? 100000
                        : (scriptVariantDemotedNodeKeys.contains(nodeKeySV) ? 6000 : 0))
                        + (politeSupplementDemotedNodeKeys.contains(nodeKeySV)
                            ? Self.multiClausePoliteSupplementDemotion
                            : 0)
                        + (collocationDemotedNodeKeys.contains(nodeKeySV)
                            ? Self.multiClauseCollocationDemotionPenalty
                            : 0)
                        + (objectVerbCollocationRivalNodeKeys.contains(nodeKeySV)
                            ? Self.multiClauseObjectVerbRivalPenalty
                            : 0)
                    let nodeIsSupplementalKatakanaExempt = supplementalKatakanaExemptNodeKeys.contains(nodeKeySV)
                    // 〜ったん の丸ごと語 vs コピュラ過去+準体助詞(定数コメント参照)
                    let nodeTanContractionPenalty: Int = {
                        // かな識別の 〜たん 縮約ノード(みたん=見た+ん の丸ごとかな)は、漢字述語+ん の分割(見た 7200+ん 666)より
                        // 安い 7200 で立ち、みたんでしょ が漢字にならなかった。文頭でも文中でも分割より後ろに置く(2834)
                        // 漢字の派生(充たん/満たん=満たさない の縮約)も、直後が んだ/んでしょ の準体文脈なら同じ(見た+ん と同点で
                        // 列挙順勝ちしていた)
                        if node.isInflectionDerived, node.reading.count >= 3, node.reading.endsWithLiteral("たん"),
                            node.isKanaIdentity
                                || (node.end < n && Self.multiClauseJuntaiNFollowerCharacters.contains(chars[node.end])) {
                            return Self.multiClauseKanaTanContractionPenalty
                        }
                        guard node.reading.endsWithLiteral("ったん"),
                            !node.isKanaIdentity,
                            !node.isInflectionDerived,
                            node.end < n else {
                            return 0
                        }
                        let rest = Self.spanString(chars, node.end...)
                        for follower in ["だろう", "だろ", "でしょう", "でしょ"] where rest.hasPrefix(follower) {
                            return Self.multiClauseTanContractionSplitPenalty
                        }
                        return 0
                    }()
                    if node.start == 0, allowedStartNodeIndex == nil || allowedStartNodeIndex == idx {
                        // 文頭の形式名詞読みは実質名詞(定数コメント参照)。かな側に減点して漢字を優先
                        // こと は直後に格助詞・係助詞が続く形(ことがある/ことでもなく/ことになる)が
                        // 形式名詞用法でかなが正書。実質名詞は「事の起こり」(の+名詞)や
                        // 「事あるごとに」(助詞なしで述語が続く)なので、直後が の または
                        // 助詞以外なら実質名詞として扱う。とき は文頭で接尾辞用法になることが
                        // 稀なので無条件に漢字を優先する(2459)
                        let isFormalKotoUsage: Bool = {
                            guard node.readingID == SID.こと, node.end < n else {
                                return false
                            }
                            let next = chars[node.end]
                            if next == "の" {
                                return false
                            }
                            return Self.multiClauseCaseParticleSurfaces.contains(String(next))
                        }()
                        let substantivePenalty = (
                            Self.multiClauseSubstantiveNounReadingsID.contains(node.readingID)
                                && node.isKanaIdentity
                                && !isFormalKotoUsage
                        ) ? Self.multiClauseSubstantiveNounKanaPenalty : 0
                        var cost = transitionCost(
                            prev: Self.multiClauseBOSMarker,
                            prevAuxTail: nil,
                            surface: node.surface,
                            reading: node.reading,
                            prevID: SID.BOS,
                            surfaceID: node.surfaceID,
                            readingID: node.readingID,
                            isSeedListed: node.isSeedListed,
                            minWordCostKnown: true,
                            surfaceMinWordCost: node.minWordCost,
                            isDictWord: node.isDictWord,
                            isCurated: node.isCurated,
                            isInflectionDerived: node.isInflectionDerived,
                            wordCost: node.wordCost,
                            isDictionaryFormPredicate: node.isDictionaryFormPredicate,
                            isShortCuratedFragment: nodeIsShortCuratedFragment,
                            isCollocationPreferredKana: nodeIsCollocationPreferredKana,
                            isCollocationPreferredVerb: nodeIsCollocationPreferredVerb,
                            scriptVariantPenalty: nodeScriptVariantPenalty,
                            isSupplementalKatakanaExempt: nodeIsSupplementalKatakanaExempt
                        ) - preferredInflectionBonus + substantivePenalty + nodeTanContractionPenalty
                            + sentenceInitialDeParticlePenalty(for: node)
                            + sentenceInitialParticleOverlapPenalty(for: node)
                            + sentenceInitialDegreeNounPenalty(for: node)
                            + leadingNoSwallowedAfterCommittedPenalty(for: node)
                        // 助詞頭の稀動詞は文頭では助詞+動詞(定数コメント参照。2879)。助詞読みの 1 字漢字(歯/都)は
                        // 文字でなく直後のノードで判定するので遷移側(prevNode.start == 0 の分岐)へ移した(2885)
                        if isParticleHeadedRareVerb(node: node) {
                            cost += Self.multiClauseParticleReadingKanjiAtClauseHeadPenalty
                        }
                        // 文頭の稀な「名」が一般語の分割を割る(定数コメント参照。2917)
                        // 手で補った地名でもある名(開南。3806)は対象外。Sudachi の地名一般まで外すと あさおきた が 麻生+来た になる
                        if personNameKindByNodeKey[node.key] == "名", placeNameKindByNodeKey[node.key] != Self.registeredPlaceNameKind,
                            node.end < n, node.reading.count >= 3,
                            (node.wordCost ?? 0) >= Self.multiClauseSentenceInitialGivenNameWordCostFloor {
                            cost += Self.multiClauseSentenceInitialGivenNameSplitPenalty
                        }
                        // 確定済み数字の直後は文頭の助数詞を持ち上げる(2+じしけんが→時試験が。定数コメント参照。2887)
                        if digitPrefixed, let counterIndex = Self.digitBoostCounterSurfaces(for: node.reading)?.firstIndex(of: node.surface) {
                            // 表の並び(人手の優先順)の後ろの助数詞は少し高く(27+しゅのやくそう が 首の薬草 だった。種 が先。3806)
                            cost -= Self.multiClauseDigitContextCounterBonus - min(counterIndex, 3) * Self.multiClauseDigitContextCounterOrderStep
                        } else if digitPrefixed, Self.digitContextPreferredSurfacesByReading[node.reading]?.contains(node.surface) ?? false {
                            cost -= Self.multiClauseDigitContextCounterBonus
                        }
                        // 数字の直後でない文頭の 台(定数コメント参照。3809)
                        if !digitPrefixed, node.reading.count == 2, node.end < n, node.surface.isLiteral("台"), node.reading.isLiteral("だい") {
                            cost += Self.multiClauseDaiCounterWithoutNumberPenalty
                        }
                        // 列挙の といった(定数コメント参照。2878)。文頭は直前が述語になり得ないので無条件
                        if Self.isEnumerationToIttaKanaNode(surface: node.surface, reading: node.reading),
                            !Self.isToIttaFollowedByPredicateTail(chars: chars, from: node.end, n: n) {
                            cost = min(cost, Self.multiClauseEnumerationToIttaKanaCost)
                        }
                        // 文頭の 付き(定数コメント参照。一括検査 3640b)
                        if node.surfaceID == SID.付き, node.readingID == SID.つき {
                            cost += Self.multiClauseTsukiSuffixWithoutHostPenalty
                        }
                        // の で始まる 3 かなの断片の、頭の の(定数コメント参照。4269)
                        if particleLedFragment, node.end == 1, node.surfaceID == particleLedFragmentLeadID, node.isKanaIdentity {
                            cost -= Self.multiClauseParticleLedFragmentLeadingNoBonus
                            // は は文の頭の助詞の減点(2000)も受けているので、その分も戻す
                            if listedParticleLedFragment {
                                cost -= Self.multiClauseBOSParticlePenalty
                            }
                        } else if particleLedFragment {
                            // 頭が の でない切り方(ノア+と)と、読み全体のまれな語(姓の 野中/能見、カタカナの ノオト/ノイエ、活用形の 伸した/退かず)
                            // (定数コメント参照。4270)。よく使う語(野原/野山/農地/農家/野村/残り/望み/伸びる)と、2 かな以上のよく使う語から
                            // 始まる切り方(海苔+や/糊+や)は下げない。表に挙げた読み(はだめ)は 1 語の形を全部下げる
                            let isCommonWord = node.end - node.start >= 2 && node.isDictWord && !node.isInflectionDerived
                                && !Self.isKatakanaString(node.surface)
                                && (node.isCurated || node.isKanaIdentity || node.isDictionaryFormPredicate
                                    || ((node.wordCost ?? Int.max) <= Self.multiClauseParticleLedFragmentCommonWordCostCeiling
                                        && unigramCostByID[node.surfaceID] != nil))
                            if !isCommonWord || (listedParticleLedFragment && node.end == n) {
                                cost += Self.multiClauseParticleLedFragmentOtherSplitPenalty
                            }
                        }
                        // 受け身・尊敬の される が付かない サ変名詞+される(3483)。文頭の 1 ノード
                        if Self.isNonPassivizableSuruForm(node.surface) {
                            cost += Self.multiClauseNonPassivizableSuruPenalty
                        }
                        // 意志形+と+思う(定数コメント参照。2973)。文頭がこの形の典型(いこうと思ったら)
                        if Self.isVolitionalBeforeOmou(node: node, chars: chars, n: n) {
                            cost -= Self.multiClauseVolitionalBeforeOmouBonus
                        }
                        // 単独の名詞の 酸(定数コメント参照。3773)。文頭
                        cost += Self.standaloneAcidAdjustment(node: node, prevNode: nil, chars: chars, n: n)
                        if cost < best[idx] {
                            best[idx] = cost
                            backPointer[idx] = -1
                        }
                    }
                    // 語だけで決まる判定は、前の語のループの外で 1 回だけ求める(使うときに初めて計算する。3828)
                    lazy var nodeIsNonPassivizableSuruForm = Self.isNonPassivizableSuruForm(node.surface)
                    lazy var nodeReadingStartsWithSuruCluster = Self.readingStartsWithSuruCluster(node.reading)
                    lazy var nodeIsCrawlVerbForm = node.surface.first.map { $0 == "這" || $0 == "匍" || $0 == "匐" } ?? false
                    lazy var nodeIsEnterVerbForm = node.surface.first == "入" && node.reading.startsWithLiteral("はい")
                    lazy var nodeIsImperialHighnessTitle = node.surface.isLiteral("殿下")
                    lazy var nodeIsKanaNegativeConjectureMai = node.isKanaIdentity && (node.reading.isLiteral("まい") || node.reading.isLiteral("まいし"))
                    // なんか/なんて で始まるノードか(なんかの判定を前の語ごとに呼ばないため。3849)
                    lazy var nodeStartsWithNankaReading = Self.multiClauseNankaAdverbialReadings.contains(where: { node.reading.hasPrefix($0) })
                    // 長い読みのプロファイルで遷移ごとに重かった語だけの判定(4063)
                    let nodePersonNameKind = personNameKindByNode[idx]
                    lazy var nodeIsGreetingHead = Self.multiClauseGreetingAfterAddressPrefixes.contains(where: { node.surface.hasPrefix($0) })
                    lazy var nodeTatsuKanji = Self.tatsuVerbLeadingKanji(of: node.surface)
                    lazy var nodeReadingStartsWithMashi = node.reading.startsWithLiteral("まし")
                    // どん+なので のように、連体詞の末尾の な を取り込みうるノード(4227)
                    lazy var nodeMayStealDemonstrativeNa = (node.isKanaIdentity && (node.reading.startsWithLiteral("なの") || node.reading.startsWithLiteral("なん")))
                        || (node.surface.startsWithLiteral("何") && node.reading.startsWithLiteral("なん"))
                    lazy var nodeIsKataruForm = node.reading.startsWithLiteral("かた") && (node.surface.startsWithLiteral("語") || node.surface.startsWithLiteral("騙"))
                    // 前の語の点がその位置の最良より大きく離れている組は調べない(定数コメント参照。3849)。
                    // node.start で終わる語は、この語より前の境界で点が決まっている
                    if prevCostCeilingByBoundary[node.start] == nil {
                        let minimum = nodesEndingAt[node.start].map { best[$0] }.min() ?? infinity
                        prevCostCeilingByBoundary[node.start] = minimum >= infinity
                            ? infinity
                            : minimum + Self.multiClauseViterbiPrevCostMargin
                    }
                    let prevCostCeiling = prevCostCeilingByBoundary[node.start] ?? infinity
                    for prevIdx in nodesEndingAt[node.start] {
                        let prevCost = best[prevIdx]
                        if prevCost >= infinity || prevCost > prevCostCeiling {
                            continue
                        }
                        let prevNode = nodes[prevIdx]
                        // 頭固定の複製助詞ノードは、その頭からしか入れない(定義コメント参照。2836)
                        if let head = node.boundHeadSurface, prevNode.surface != head {
                            continue
                        }
                        // 組の点(前の語の点に足す分)は、別の区切りを探す 2 回め以降の Viterbi でも同じなので覚えておく(3858)。
                        // 下の規則が見るのは 前の語・この語 と、前の語の 1 つ前・2 つ前の語(backPointer を 2 段まで)だけ。
                        // 実機の計測で、長い文では 代替の経路 が Viterbi 本体と同じだけ時間を使っていた
                        // (字下げは変えていない。edgeDelta: の塊の終わりは下の「組の点を覚える」の所)
                        let previousOfPrev = backPointer[prevIdx]
                        let edgeMemoKey: UInt64 = edgeMemoEnabled
                            ? (UInt64(truncatingIfNeeded: prevIdx) << 48) | (UInt64(truncatingIfNeeded: idx) << 32)
                                | (UInt64(UInt16(truncatingIfNeeded: previousOfPrev)) << 16)
                                | UInt64(UInt16(truncatingIfNeeded: previousOfPrev >= 0 ? backPointer[previousOfPrev] : -1))
                            : 0
                        var cost: Int
                        edgeDelta: do {
                        if edgeMemoEnabled, let delta = edgeDeltaMemo[edgeMemoKey] {
                            cost = prevCost + delta
                            break edgeDelta
                        }
                        let prevDeniesOutgoingBigram = (Self.multiClauseOutgoingBigramBorrowDeniedReadingsBySurfaceByID[prevNode.surfaceID]?
                            .contains(prevNode.reading) ?? false)
                            // かな正書の読みの漢字/カタカナ表層(最も/ブドウ)は出側の bigram も引かない(transitionCost 側のコメント参照。2884)
                            || kanaOrthodoxDemotedByNode[prevIdx]
                        cost = prevCost + transitionCost(
                            prev: prevNode.surface,
                            prevAuxTail: auxTailByNode[prevIdx],
                            surface: node.surface,
                            reading: node.reading,
                            prevID: prevNode.surfaceID,
                            prevAuxTailID: auxTailIDByNode[prevIdx],
                            surfaceID: node.surfaceID,
                            readingID: node.readingID,
                            prevReadingID: prevNode.readingID,
                            isSeedListed: node.isSeedListed,
                            minWordCostKnown: true,
                            surfaceMinWordCost: node.minWordCost,
                            isDictWord: node.isDictWord,
                            isCurated: node.isCurated,
                            isInflectionDerived: node.isInflectionDerived,
                            wordCost: node.wordCost,
                            isDictionaryFormPredicate: node.isDictionaryFormPredicate,
                            prevIsDictionaryFormPredicate: prevNode.isDictionaryFormPredicate,
                            prevIsInflectionDerived: prevNode.isInflectionDerived,
                            prevReading: prevNode.reading,
                            isShortCuratedFragment: nodeIsShortCuratedFragment,
                            isPhraseCrossedFromPrevStart: nodeCrossedCommonWordStarts?.contains(prevNode.start) ?? false,
                            isCollocationPreferredKana: nodeIsCollocationPreferredKana,
                            isCollocationPreferredVerb: nodeIsCollocationPreferredVerb,
                            scriptVariantPenalty: nodeScriptVariantPenalty,
                            prevDeniesOutgoingBigram: prevDeniesOutgoingBigram,
                            isSupplementalKatakanaExempt: nodeIsSupplementalKatakanaExempt,
                            prevStartsSentence: prevNode.start == 0,
                            isKanaOrthodoxDemoted: kanaOrthodoxDemotedByNode[idx],
                            nodeEndsInput: node.end == n,
                            followingKnown: true,
                            followingCharacter: node.end < n ? chars[node.end] : nil
                        ) - preferredInflectionBonus + nodeTanContractionPenalty

                        // 丁寧接頭辞の合成ノード(ご不明/お返事)から出る組は、語幹(不明/返事)から出る組でも引いて安い方を採る
                        // (4096、ユーザ指定)。合成ノードの表記(ご不明)は LM に無く、後ろの語への組が未観測の素通りになって、
                        // ごふめいなてん が 後/語/五+不明+な+点(不明→な が観測済み)に負けていた。1 つ下げても次の ご が出る
                        // 合成の印(politePrefixSynthesizedNodeKeys)は同じ表記が先に候補にあると付かないので、語の値段が無い
                        // (LM にも辞書の値段にも無い)お/ご 始まりの語も同じに扱う
                        // 語幹は 2 字以上で、よく使う語(語 LM の値段が multiClausePolitePrefixStemMaxUnigram 以下)のときだけ。
                        // まれな語幹(畏敬 7022/異形 6422)まで安くすると ごいけいのさぶん が 語彙系の差分 でなく ご畏敬の差分 になった
                        let prevPolitePrefixStem: String? = prevNode.surface.count >= 3 && prevNode.reading.count >= 2
                            && (unigramCostByID[symbolID(String(prevNode.surface.dropFirst()))] ?? Int.max) <= Self.multiClausePolitePrefixStemMaxUnigram
                            && (politePrefixSynthesizedNodeKeys.contains(prevNode.key)
                                || (prevNode.wordCost == nil && prevNode.isDictWord && !prevNode.isCurated && !prevNode.isInflectionDerived
                                    && !prevNode.isKanaIdentity
                                    && (prevNode.reading.startsWithLiteral("ご") || prevNode.reading.startsWithLiteral("お"))
                                    && (prevNode.surface.startsWithLiteral("ご") || prevNode.surface.startsWithLiteral("お"))))
                            ? String(prevNode.surface.dropFirst()) : nil
                        if let prevPolitePrefixStem {
                            let viaStem = prevCost + transitionCost(
                                prev: prevPolitePrefixStem,
                                prevAuxTail: auxTailByNode[prevIdx],
                                surface: node.surface,
                                reading: node.reading,
                                prevAuxTailID: auxTailIDByNode[prevIdx],
                                surfaceID: node.surfaceID,
                                readingID: node.readingID,
                                isSeedListed: node.isSeedListed,
                                minWordCostKnown: true,
                                surfaceMinWordCost: node.minWordCost,
                                isDictWord: node.isDictWord,
                                isCurated: node.isCurated,
                                isInflectionDerived: node.isInflectionDerived,
                                wordCost: node.wordCost,
                                isDictionaryFormPredicate: node.isDictionaryFormPredicate,
                                prevIsDictionaryFormPredicate: false,
                                prevIsInflectionDerived: prevNode.isInflectionDerived,
                                prevReading: String(prevNode.reading.dropFirst()),
                                isShortCuratedFragment: nodeIsShortCuratedFragment,
                                isPhraseCrossedFromPrevStart: nodeCrossedCommonWordStarts?.contains(prevNode.start) ?? false,
                                isCollocationPreferredKana: nodeIsCollocationPreferredKana,
                                isCollocationPreferredVerb: nodeIsCollocationPreferredVerb,
                                scriptVariantPenalty: nodeScriptVariantPenalty,
                                prevDeniesOutgoingBigram: false,
                                isSupplementalKatakanaExempt: nodeIsSupplementalKatakanaExempt,
                                prevStartsSentence: false,
                                isKanaOrthodoxDemoted: kanaOrthodoxDemotedByNode[idx]
                            ) - preferredInflectionBonus + nodeTanContractionPenalty
                            cost = min(cost, viaStem)
                        }

                        // 連用形+に(目的)は移動動詞が続くときの用法。文末でも格助詞直後の活用割引
                        // (5000)が効くと 千島を裂きに が 千島を先に(を→先4557+先→に532)を
                        // 89 差で押し切るため、文末に限り割引を取り消して素の OOV 値に戻す。
                        if node.end == n, continuativeNiNodeKeys.contains(nodeKeySV),
                            Self.multiClauseCaseParticleSurfacesID.contains(prevNode.surfaceID) {
                            cost += Self.multiClauseInflectionDerivedOOVCost
                                - Self.multiClauseInflectionAfterParticleCost
                        }
                        // 丁寧接頭辞の合成ノードは、助詞を挟まない漢字・カタカナの直後では減点(定数コメント参照。4031、ユーザ報告)
                        if !politePrefixSynthesizedNodeKeys.isEmpty, politePrefixSynthesizedNodeKeys.contains(nodeKeySV),
                            let prevLast = prevNode.surface.unicodeScalars.last,
                            Self.isKanjiCharacter(Character(prevLast))
                                || (0x30A1...0x30FA).contains(prevLast.value) || prevLast.value == 0x30FC {
                            cost += Self.multiClausePolitePrefixAfterBareNounPenalty
                            // 副詞のように使う語(本日/後日/別途/早速)の後ろでなければ、ご〜 は 接尾の 後+サ変名詞 と読む
                            // (終了後確認します/食事後連絡します/三日後連絡します。定数コメント参照。4031)
                            if node.reading.startsWithLiteral("ご"), !Self.isAdverbialNounBeforeGoPolite(prevNode.surface) {
                                cost += Self.multiClauseGoPoliteAfterGoSuffixHostPenalty
                            }
                        }
                        // の/姓 の直後の かなの名+敬称 は、かなのまま人名として読む(定数コメント参照。3610)
                        if kanaGivenNameBeforeHonorificNodeKeys.contains(node.key),
                            (prevNode.surface.isLiteral("の") && prevNode.reading.isLiteral("の"))
                                || personNameKindByNodeKey[prevNode.key] == "姓" {
                            cost -= Self.multiClauseKanaGivenNameAfterNoOrSurnameBonus
                        }
                        // 姓の直後の 漢字の名+敬称(佐藤+圭子+さん。定数コメント参照。4108)
                        if kanjiGivenNameBeforeHonorificNodeKeys.contains(node.key), personNameKindByNodeKey[prevNode.key] == "姓" {
                            cost -= Self.multiClauseKanjiGivenNameAfterSurnameBeforeHonorificBonus
                        }
                        // 人名の 2 規則(定数コメント参照。2845)
                        // seed で並びを決めている読み(ゆずか: 柚花→柚香)は seed に委ね、〜屋 が同区間に立つ読み(かじや)は職業優先
                        // かな識別(かな=名 も person_names に有る)は「人名を優先」の対象外(かなちゃん→佳奈ちゃん。2893、ユーザ指定)
                        if node.isKanaIdentity,
                            Self.multiClausePersonNameHonorificReadingsID.contains(node.readingID),
                            personNameKindByNodeKey[prevNode.key] != nil,
                            !prevNode.isKanaIdentity,
                            // 産地として言う地名(瀬戸内。Rules/produce_origin_places.tsv)+さん は、姓でもある語でも人名として上げない
                            // (せとうちさん が 瀬戸内さん 先頭だった。表に書いた地名は 産 を先にする。4269)
                            !(node.readingID == SID.さん && Self.isProduceOriginPlace(reading: prevNode.reading, surface: prevNode.surface)),
                            // seed が「この人名の並び」を決めている(ゆずか: 柚花→柚香 = seed に漢字の人名が載る)ときはその読み全体を
                            // seed に委ねる(載っていない 柚佳 だけ持ち上げると seed の並びが崩れる)。かな のように seed が
                            // かな識別と 仮名/カナ を並べているだけの読みでは、人名(佳奈)は seed の外なので優先してよい(2893)
                            // ただし seed に載る人名のうち先頭のものは、seed の並びどおりなので優先してよい(3786)。うえの の seed は
                            // 上の・上野・うえの で、上野 が人名の先頭。これまでは seed に人名が載るだけで加点が止まり、
                            // うえのさんにあう が 上のさんに遭う、なかのさんは が 中のさんは だった(ユーザ指定)
                            (KanaKanjiSeedDictionary.seed[prevNode.reading]?.first(where: { seeded in
                                containsKanji(seeded) && personNameKindByNodeKey["\(prevNode.start)-\(prevNode.end)-\(seeded)"] != nil
                            }).map { seedFirstName in
                                // 人名が 2 つ続く形(西+平良+さん)には広げない(にしたいらさん が 西平さん から 西平良さん になった)
                                seedFirstName == prevNode.surface
                                    && !(backPointer[prevIdx] >= 0 && personNameKindByNodeKey[nodes[backPointer[prevIdx]].key] != nil)
                            } ?? true),
                            !occupationalYaSpanKeys.contains(prevNode.spanKey) {
                            cost -= Self.multiClausePersonNameBeforeHonorificBonus
                            // 収穫底値の 2 かな人名(佳奈/加奈 wc 11358)は短span床でその wc に張り付き、かな(7276)に届かない。
                            // 敬称の直前に限り LM unigram+バックオフの自然コストに戻す(LM 未収録の 嘉奈 等は据え置き)
                            if let wordCost = prevNode.wordCost,
                                wordCost >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor,
                                let unigram = unigramCosts[prevNode.surface],
                                unigram + Self.multiClauseBackoffCost < wordCost {
                                cost -= wordCost - (unigram + Self.multiClauseBackoffCost)
                            }
                        }
                        // 収穫底値の人名が立てるのは 文頭(BOS 分岐で別扱い)/かな(助詞・かな語)/curated の直後と、姓+名 の並びだけ。
                        // 漢字・カタカナの断片(マン/万/満)の直後は分割の産物なので減点。Sudachi はカタカナ語(マン)や
                        // 1 字(満)も人名に持つため「前も人名なら許す」では抜ける — 姓→名 の順序まで見る
                        if let nodeKind = nodePersonNameKind,
                            (node.wordCost ?? 0) >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor,
                            !prevNode.isKanaIdentity,
                            !prevNode.isCurated,
                            lmKnownWordCrossesBoundary[node.start],
                            !(personNameKindByNode[prevIdx] == "姓" && nodeKind == "名") {
                            cost += Self.multiClauseHarvestedPersonNameAfterFragmentPenalty
                        }
                        // 収穫底値の語(LM にも無い珍しい名前 袈裟尾 等)の直後に、助詞なしで漢字始まりの活用形(来た/起きた)が続くのは
                        // 読みの途中で割った形。けさおきた が 袈裟尾+来た で 今朝起きた が出なかった(3749、ユーザ報告)。
                        // サ変の し/す/さ/せ 始まり(〜した)と curated・seed の語は対象外
                        if node.isInflectionDerived, let head = node.surface.first, containsKanji(String(head)),
                            let prevWordCost = prevNode.wordCost,
                            prevWordCost >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor,
                            !prevNode.isCurated, !prevNode.isSeedListed, !prevNode.isKanaIdentity,
                            unigramCosts[prevNode.surface] == nil {
                            cost += Self.multiClauseHarvestedWordBeforePredicatePenalty
                        }
                        // 述語の連体形(使ってる/した/寒い)の直後の かな せい は 所為(〜のせい)。後ろが か/で/だ のときは加点する。
                        // つかってるせいか が 使ってる+成果 だった(貼って が追加語彙で安い はってるせいか だけ 貼って+る+せい+か の経路で
                        // 正しくなっていた。3751、ユーザ報告)。使ってる成果が のように が が続く形は対象外
                        if node.isKanaIdentity, node.readingID == SID.せい, node.end < n,
                            chars[node.end] == "か" || chars[node.end] == "で" || chars[node.end] == "だ",
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate,
                            let last = prevNode.surface.last, last == "る" || last == "た" || last == "だ" || last == "い" {
                            cost -= Self.multiClausePredicateBeforeSeiBonus
                        }
                        // 人名(姓/名)の直後に助詞なしで ください が続くのは非文(大栗ください)。お+連用形(お送りください)や
                        // 名詞(ビールください)はそのまま。姓の直後は さん/様 等の敬称が本来の続き(ユーザ報告 3632)
                        if node.isKanaIdentity, Self.multiClauseKudasaiReadingsID.contains(node.readingID),
                            personNameKindByNodeKey[prevNode.key] != nil, !prevNode.isCurated {
                            cost += Self.multiClauseKudasaiAfterPersonNamePenalty
                        }
                        // 地名(国/地域)の直後の りょう は 領(韓国領/対馬領)。量 が unigram(4727 < 5026)で 114 差で勝っていた。
                        // 日本→領/フランス→領 は連接があるので元から 領(ユーザ指定 3633)
                        if Self.multiClausePlaceNameTerritoryReadingsID.contains(node.readingID),
                            node.surface.isLiteral("領"),
                            placeNameKindByNodeKey[prevNode.key] != nil {
                            cost -= Self.multiClausePlaceNameTerritoryBonus
                        }
                        // 単独の名詞の 酸(定数コメント参照。3773)
                        if node.readingID == SID.さん {
                            cost += Self.standaloneAcidAdjustment(node: node, prevNode: prevNode, chars: chars, n: n)
                        }
                        // には の直後に格助詞 が/の は続かない(定数コメント参照。3773)。整数 ID の判定を先に
                        if node.isKanaIdentity, node.surfaceID == SID.が || node.surfaceID == SID.の, prevNode.isKanaIdentity,
                            prevNode.surface.isLiteral("には")
                                || (prevNode.surfaceID == SID.は && backPointer[prevIdx] >= 0
                                    && nodes[backPointer[prevIdx]].isKanaIdentity && nodes[backPointer[prevIdx]].surface == "に") {
                            cost += Self.multiClauseNiWaBeforeCaseParticlePenalty
                        }
                        // カタカナの名詞+買いに(定数コメント参照。3788)
                        // 文字列の比較は、長さ(3 かな)の整数の判定の後に(変換速度の予算)
                        if node.isInflectionDerived, node.end - node.start == 3, node.reading.isLiteral("かいに"), node.surface.isLiteral("買いに"),
                            !prevNode.isKanaIdentity, prevNode.isDictWord, Self.isKatakanaString(prevNode.surface),
                            node.end == n || chars[node.end] == "い" || chars[node.end] == "き" {
                            cost -= Self.multiClauseKatakanaObjectKaiNiBonus
                            // かいに を別に学習していると(会に)、学習した語は登録語の扱い(1500)で格子に入り、ジャイアント+買いに が
                            // ジャイアン+と+会に に負けて元に戻っていた(ユーザ報告 3787)。学習があるときだけ加点を足す
                            if hasLearnedKaiNiHomophone {
                                cost -= Self.multiClauseKatakanaObjectKaiNiLearnedExtraBonus
                            }
                        }
                        // 数量語+おきに の おき はかな(定数コメント参照。3800)。整数 ID の判定を先に
                        if node.surfaceID == SID.おき, node.isKanaIdentity, Self.isNumericCompoundSurface(prevNode.surface) {
                            cost -= Self.multiClauseOkiAfterNumericBonus
                        }
                        // 意向形の ようか と同じ読みの 八日(定数コメント参照。3800)。整数 ID の判定を先に
                        if node.surfaceID == SID.八日, let prevTail = prevNode.surface.last,
                            !Self.multiClauseYoukaAllowedPrevTails.contains(prevTail) {
                            cost += Self.multiClauseYoukaAfterStemPenalty
                        }
                        // 意向形+か(定数コメント参照。3800)。整数 ID と 1 字の比較だけ
                        // する の意向形 しよう はかなの語として立つ(活用派生でない)ので、表記で見る
                        // かな(しようかな/行こうかな)も同じ(3801: しようかな が 使用かな だった)
                        if node.surfaceID == SID.か || node.surfaceID == SID.かな, node.isKanaIdentity,
                            prevNode.isInflectionDerived || prevNode.surfaceID == SID.しよう,
                            node.start >= 2, chars[node.start - 1] == "う",
                            chars[node.start - 2] == "よ" || Self.multiClauseVolitionalOColumn.contains(chars[node.start - 2]),
                            // 後ろが が/を/に のときは 廊下 等の語の一部(せんせいはろうかに が 先生貼ろうか煮…。4127)
                            node.end >= n || !Self.multiClauseCaseParticlesNotAfterVolitionalKa.contains(String(chars[node.end])) {
                            cost -= Self.multiClauseKaAfterVolitionalBonus
                            if node.start == 3, prevNode.surfaceID == SID.しよう {
                                cost -= Self.multiClauseKaAfterInitialShiyouExtraBonus
                            }
                        }
                        // 文頭の しよう+ね/ぜ(定数コメント参照。3805)
                        if node.start == 3, node.surfaceID == SID.ね || node.surfaceID == SID.ぜ, prevNode.surfaceID == SID.しよう {
                            cost -= Self.multiClauseFinalParticleAfterShiyouBonus
                        }
                        // 敬称の さん の直後の なくなる は 亡くなる(定数コメント参照。3791)。整数 ID の判定を先に
                        if prevNode.surfaceID == SID.さん, prevNode.isKanaIdentity, node.isInflectionDerived, node.surface.first == "亡" {
                            // 文頭の さん(断片)は 酸 に取られるので、その分も足す
                            cost -= prevNode.start == 0 ? Self.multiClauseNakunaruAfterInitialSanBonus : Self.multiClauseNakunaruAfterSanBonus
                        }
                        // カタカナの名詞+や+さん の や は 屋(定数コメント参照。3791)。整数 ID の判定を先に
                        if node.surfaceID == SID.屋, node.end - node.start == 1, node.end + 1 < n, chars[node.end] == "さ", chars[node.end + 1] == "ん",
                            prevNode.end - prevNode.start >= 2, prevNode.isDictWord, Self.isKatakanaString(prevNode.surface) {
                            cost -= Self.multiClauseKatakanaShopYaBonus
                        }
                        // 述語+の+だし は のだ+し(定数コメント参照。3791)。整数の判定を先に、読みの比較は最後
                        if node.end - node.start == 2, !node.isKanaIdentity, prevNode.surfaceID == SID.の, prevNode.isKanaIdentity,
                            backPointer[prevIdx] >= 0, node.reading.isLiteral("だし") {
                            let head = nodes[backPointer[prevIdx]]
                            if head.isInflectionDerived || head.isDictionaryFormPredicate
                                || (head.isKanaIdentity && head.end - head.start >= 2
                                    && Self.multiClauseVerbEndingKana.contains(chars[head.end - 1])) {
                                cost += Self.multiClauseDashiNounAfterPredicateNoPenalty
                            }
                        }
                        // 夏 を 1 かなで読むノード(定数コメント参照。3796)
                        if node.surfaceID == SID.夏, node.end - node.start == 1 {
                            cost += Self.multiClauseSingleKanaSummerPenalty
                        }
                        // 名詞+入り+の(定数コメント参照。3793)。整数 ID の判定を先に
                        if node.surfaceID == SID.入り, node.end - node.start == 2, node.end < n, chars[node.end] == "の",
                            prevNode.end - prevNode.start >= 2, prevNode.isDictWord, !prevNode.isKanaIdentity, !prevNode.isInflectionDerived,
                            // 敬称が続くなら姓の 入野(田中入野さん)
                            !(node.end + 2 < n && chars[node.end + 1] == "さ" && chars[node.end + 2] == "ん") {
                            cost -= Self.multiClauseIriNoAfterNounBonus
                        }
                        // 動詞の終止形+文末の からー(定数コメント参照。3793)。整数 ID の判定を先に
                        if node.end == n, node.surfaceID == SID.カラー || node.surfaceID == SID.からー, node.start >= 2,
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate,
                            Self.multiClauseVerbEndingKana.contains(chars[node.start - 1]) {
                            cost += node.surfaceID == SID.カラー ? Self.multiClauseKaraLongAfterVerbPenalty : -Self.multiClauseKaraLongAfterVerbBonus
                        }
                        // 終助詞の ね+引用の と/って(定数コメント参照。3789)。整数 ID の判定を先に
                        // 〜ておく の縮約(寝といた/寝といて/寝とけ/寝とく)は 寝 のままにするので、と の後ろが いた/いて/け/く/こ の形は除く
                        if node.surfaceID == SID.ね, node.isKanaIdentity, node.end < n, prevNode.end - prevNode.start >= 2,
                            (chars[node.end] == "と" && !Self.multiClauseTokuContractionFollows(chars, node.end + 1, n))
                                || (chars[node.end] == "っ" && node.end + 1 < n && chars[node.end + 1] == "て") {
                            cost -= Self.multiClauseNeBeforeQuotativeBonus
                            // 意向形(行こう/やろう)の直後なら、同じ読みの名詞(以降+ね)より先に(いこうねといった が 以降ねと言った だった。3790)
                            if prevNode.isInflectionDerived, node.start >= 2, chars[node.start - 1] == "う",
                                chars[node.start - 2] == "よ" || Self.multiClauseVolitionalOColumn.contains(chars[node.start - 2]) {
                                cost -= Self.multiClauseNeAfterVolitionalExtraBonus
                            }
                        }
                        // ね の直後の引用の って(しようねっていった が 使用+練っていった だった。3790)
                        // ね の前が 2 かな以上の語のときだけ(小麦粉を+練っていった は変えない)
                        if node.surfaceID == SID.って, node.isKanaIdentity, prevNode.surfaceID == SID.ね, prevNode.isKanaIdentity,
                            backPointer[prevIdx] >= 0, nodes[backPointer[prevIdx]].end - nodes[backPointer[prevIdx]].start >= 2 {
                            cost -= Self.multiClauseQuotativeTteAfterNeBonus
                        }
                        // ね+と の後ろの いった/いって/いう は 言う(行った が先だった)。整数 ID の判定を先に
                        if prevNode.surfaceID == SID.と || prevNode.surfaceID == SID.って, prevNode.isKanaIdentity,
                            node.isInflectionDerived, node.surface.first == "言",
                            backPointer[prevIdx] >= 0, nodes[backPointer[prevIdx]].surfaceID == SID.ね, nodes[backPointer[prevIdx]].isKanaIdentity {
                            cost -= Self.multiClauseSayAfterNeToBonus
                        }
                        // 同じ読みのカタカナの語がある擬態語の 〜っと(定数コメント参照。4111)。整数 ID の判定を先に。
                        // 直後が助詞なしの内容語(活用の語・2 字以上か接尾でない漢字の語・かなの する の形)なら副詞として読む:
                        // かな(ふらっと)を値引きし、カタカナ(フラット)は その組が LM に無ければ減点する。数の直後(百ワット使う)は単位
                        if Self.multiClauseOnomatopoeicTtoAdverbReadingsID.contains(prevNode.readingID),
                            prevNode.isKanaIdentity || Self.isKatakanaString(prevNode.surface) {
                            // かな の値引きは述語の前だけ(漢字の名詞にも付けると わっと+数方+会 のような語の並びを呼び込んだ)
                            // かなで書いた動詞(たちよる)は述語の印が無いので、同じ区間に述語のノードがあるかで見る
                            // 活用で作った語のうち漢字で終わるもの(数方)は述語でない(わっとすうがたかい が わっと数方会 になった)
                            // 気ままに動く様子の語(ふらっと/ぶらっと/ぷらっと)は、後ろに 旅・出かける・立ち寄る・どこか などの語があれば、
                            // 直後が名詞やかなの語でも副詞として読む(ふらっと旅に出る/ふらっとどこかへ行ってしまう。ユーザ指定 4111)。
                            // 直後が助詞・断定(フラットな道を行く)とカタカナの語(フラットケーブル)は除く
                            let wanderingCueAhead = Self.multiClauseWanderingTtoAdverbReadings.contains(prevNode.reading)
                                && !Self.multiClauseOnomatopoeicTtoNounFollowerSurfaces.contains(node.surface)
                                && !Self.isKatakanaString(node.surface)
                                && { () -> Bool in
                                    let rest = Self.spanString(chars, node.start..<n)
                                    return Self.multiClauseWanderingCueReadings.contains { rest.contains($0) }
                                }()
                            let followerIsPredicate = wanderingCueAhead
                                || ((node.isInflectionDerived || node.isDictionaryFormPredicate)
                                    && (node.surface.unicodeScalars.last.map { (0x3041...0x309F).contains($0.value) } ?? false))
                                || (node.isKanaIdentity && Self.isKanaSuruForm(node.reading))
                                || (node.isKanaIdentity && node.isDictWord && node.end - node.start >= 3
                                    && nodesStartingAt[node.start].contains {
                                        nodes[$0].end == node.end && (nodes[$0].isDictionaryFormPredicate || nodes[$0].isInflectionDerived)
                                    })
                            let followerIsContentWord = followerIsPredicate
                                || (containsKanji(node.surface)
                                    && !(node.surface.count == 1 && Self.multiClauseSuffixLikeSingleKanji.contains(node.surface)))
                            if followerIsContentWord,
                                !(backPointer[prevIdx] >= 0
                                    && (nodes[backPointer[prevIdx]].surface.last.map { Self.multiClauseNumeralTailCharacters.contains($0) } ?? false)) {
                                if prevNode.isKanaIdentity {
                                    if followerIsPredicate {
                                        cost -= Self.multiClauseOnomatopoeicTtoAdverbBeforePredicateBonus
                                    }
                                } else if bigramCostByIDPair[MultiClauseSymbols.pairKey(prevNode.surfaceID, node.surfaceID)] == nil {
                                    cost += Self.multiClauseOnomatopoeicTtoKatakanaBeforeContentWordPenalty
                                }
                            }
                        }
                        // 彼は の直後の 助詞 1 字(定数コメント参照。4118)
                        // 助詞から始まる連語の になって/になる も同じ(かれはになって が 彼はになって だった。4124)
                        if node.isKanaIdentity,
                            (node.end - node.start == 1 && Self.multiClauseParticlesNotAfterTopicHa.contains(node.surface))
                                || node.surface.startsWithLiteral("にな"),
                            prevNode.surface.isLiteral("彼は") || (prevNode.surfaceID == SID.は && prevNode.isKanaIdentity && prevNode.end - prevNode.start == 1
                                && backPointer[prevIdx] >= 0 && nodes[backPointer[prevIdx]].surface == "彼") {
                            cost += Self.multiClauseParticleAfterKarehaPenalty
                        }
                        // 断定の な+の(なのか/なのかな/なので/なのに)を 名+の にしない(たいぷなのかな が タイプ名のかな だった。4120、ユーザ報告)
                        if node.end - node.start == 1, node.end + 1 < n, chars[node.end] == "の", node.surface.isLiteral("名"),
                            "かでにだよね".contains(chars[node.end + 1]) {
                            cost += Self.multiClauseNaCopulaAsNamePenalty
                        }
                        // 引用の って(待ってって/しろって)の後ろの いった は 言った(待ってって行った だった。4120)。持って+いった の て形は対象外
                        if prevNode.surface.endsWithLiteral("って"), node.surface.startsWithLiteral("言っ"),
                            Self.multiClauseQuotativeTteEndings.contains(where: { prevNode.surface.hasSuffix($0) }) {
                            cost -= Self.multiClauseQuotativeTteSayBonus
                        }
                        // 活用の仮定形(〜ば)の直後に 格助詞 を/が は来ない(かえばをこうかんする が 買えばを交換する だった。4126)
                        if prevNode.isInflectionDerived, prevNode.surface.endsWithLiteral("ば"), node.isKanaIdentity,
                            node.end - node.start == 1, Self.multiClauseCaseParticlesNotAfterConditional.contains(node.surface) {
                            cost += Self.multiClauseCaseParticleAfterConditionalPenalty
                        }
                        // 助詞の直後の いない は 以内 でない(くるまのいないどうろ が 車の以内道路、ひとのいないほどう が
                        // 人の以内歩道 だった。以内 は数量の後ろ。4127)
                        if node.surface.isLiteral("以内"), prevNode.isKanaIdentity,
                            Self.multiClauseParticlesBeforeNonIinai.contains(prevNode.surface) {
                            cost += Self.multiClauseIinaiAfterParticlePenalty
                        }
                        // 感動詞の あ の直後の 気(気が早い 等の句も。あきがはやい が あ+気が早い、あきが が あ気が。秋/空き/飽き を割っていた。4127)
                        if node.surface.startsWithLiteral("気"), prevNode.isKanaIdentity, prevNode.surface.isLiteral("あ") {
                            cost += Self.multiClauseKiAfterInterjectionAPenalty
                        }
                        // 打つ の命令形 うて(伐て/打て/撃て)の直後に漢字の語や格助詞は来ない(もうてちょうを が も+伐て+長、うてき が 伐て+気、
                        // もうてがない が も+伐て+が。4129)
                        if prevNode.isInflectionDerived, prevNode.reading.isLiteral("うて"), let first = node.surface.unicodeScalars.first,
                            (0x4E00...0x9FFF).contains(first.value)
                                || (node.isKanaIdentity && Self.multiClauseImperativeBannedTailParticles.contains(node.surface.first!)) {
                            cost += Self.multiClauseKanjiAfterImperativeUtePenalty
                        }
                        // 意向形(〜う/〜よう)の直後に を は来ない(だこうをやめ が 抱こう+を。蛇行 を割っていた。4129)
                        if node.isKanaIdentity, node.surface.isLiteral("を"), prevNode.isInflectionDerived, !prevNode.isKanaIdentity,
                            prevNode.reading.endsWithLiteral("う"), prevNode.surface.endsWithLiteral("う") {
                            cost += Self.multiClauseWoAfterVolitionalPenalty
                        }
                        // 過去の た の直後に へ は来ない(きたへにげる が 来た+へ。北 を割っていた。4131)
                        if node.isKanaIdentity, node.surface.isLiteral("へ"), prevNode.isInflectionDerived, !prevNode.isKanaIdentity,
                            prevNode.surface.endsWithLiteral("た") || prevNode.surface.endsWithLiteral("だ") {
                            cost += Self.multiClauseIeAfterPastPenalty
                        }
                        // て/で形の直後の はいっ は 入っ(つづけてはいってきた が 続けて+は+行って、うせつしてはいってくる が 右折して+は+言って
                        // だった。4132)。はいる/はいない は は+いる があるので いっ の形だけ
                        if node.surface.startsWithLiteral("入っ"), node.reading.startsWithLiteral("はいっ"), !prevNode.isKanaIdentity, prevNode.surface.count >= 2,
                            prevNode.surface.endsWithLiteral("て") || prevNode.surface.endsWithLiteral("で") {
                            cost -= Self.multiClauseHairuAfterTeFormBonus
                        }
                        // 会えて/逢えて の直後の動詞は 副詞の あえて の方が多い(あえてもちかえらなかった が 会えて持ち帰らなかった。4133、
                        // ユーザ指定)。前が に/と(きみにあえてはなせた)と、後ろが よかった/うれしい の類は 会えて のまま
                        if node.isInflectionDerived, !node.isKanaIdentity, Self.multiClauseAeteVerbSurfaces.contains(prevNode.surface),
                            !Self.multiClauseAfterAeteMeetingTails.contains(where: { node.surface.hasPrefix($0) }),
                            !(previousOfPrev >= 0 && nodes[previousOfPrev].isKanaIdentity
                                && (nodes[previousOfPrev].surface == "に" || nodes[previousOfPrev].surface == "と")) {
                            cost += Self.multiClauseIeAfterPastPenalty
                        }
                        // なん+で は 理由の なんで(かな)。何(なん)+で に割らない(なんできたがわさん が 何で北川さん。なにで は読みが違う。4134、ユーザ指定)
                        if node.isKanaIdentity, node.surface.isLiteral("で"), prevNode.surface.isLiteral("何"), prevNode.reading.isLiteral("なん") {
                            cost += Self.multiClauseKanaOrthodoxKanjiPenalty
                        }
                        // もう+いち… は数(もういちだい が もう一代。もう 1 台/もう 1 回。4134、ユーザ指定)
                        if prevNode.surface.isLiteral("もう"), Self.multiClauseNonCounterIchiAfterMou.contains(node.surface) {
                            cost += Self.multiClauseIeAfterPastPenalty
                        }
                        // 一+代/大/第 の 2 語に割れた形も(一 の後ろの 代 が安い)
                        if prevNode.surface.isLiteral("一"), prevNode.reading.isLiteral("いち"), previousOfPrev >= 0, nodes[previousOfPrev].surface == "もう",
                            node.surface.isLiteral("代") || node.surface.isLiteral("大") || node.surface.isLiteral("第") {
                            cost += 5000
                        }
                        // もう+一+台 に割ると表示が 一台 になる。seed の もう1台(算用数字が先。4135、ユーザ指定)を通す
                        if node.surface.isLiteral("台"), prevNode.surface.isLiteral("一"), prevNode.reading.isLiteral("いち"), previousOfPrev >= 0,
                            nodes[previousOfPrev].surface == "もう" {
                            cost += 1000
                        }
                        // 方角の語+の の後ろの ほう は 方(ぼくのうしろのほうに が うしろの法。4133、ユーザ指摘)
                        if node.surface.isLiteral("法"), prevNode.isKanaIdentity, prevNode.surface.isLiteral("の"), previousOfPrev >= 0,
                            Self.multiClauseDirectionNounsBeforeHou.contains(nodes[previousOfPrev].surface) {
                            cost += Self.multiClauseIeAfterPastPenalty
                        }
                        // 過去の た の直後に 言え(命令形・仮定形)は来ない(すんでいたいえなのだ が 住んでいた+言え+な。家 を割っていた。4129)。
                        // 言った言わない は前が 言 で始まるので除く
                        if node.isInflectionDerived, node.surface.startsWithLiteral("言え"), prevNode.isInflectionDerived,
                            prevNode.surface.endsWithLiteral("た"), !prevNode.surface.startsWithLiteral("言") {
                            cost += Self.multiClauseIeAfterPastPenalty
                        }
                        // 意向形+か の直後に 格助詞 が/に/を は来ない(ろうかに が 足ろう+か+に、のろうかが が 乗ろう+か+が で
                        // 廊下 を割っていた。4127)
                        if node.isKanaIdentity, node.end - node.start == 1,
                            Self.multiClauseCaseParticlesNotAfterVolitionalKa.contains(node.surface),
                            prevNode.isKanaIdentity, prevNode.surface.isLiteral("か"), backPointer[prevIdx] >= 0 {
                            let prevPrev = nodes[backPointer[prevIdx]]
                            if prevPrev.isInflectionDerived, prevPrev.surface.endsWithLiteral("う") {
                                cost += Self.multiClauseCaseParticleAfterConditionalPenalty
                            }
                        }
                        // 文頭の かな さ 1 字(感動詞)の直後が かな の語でないとき、さ が 先/咲き/崎 の頭を割る
                        // (さきをはしった が さ+気を+は+知った、さあいこう が さ+愛好 だった。4124)。さ、/さー は対象外
                        if node.start == 1, prevNode.surfaceID == SID.さ, prevNode.isKanaIdentity, prevNode.start == 0,
                            chars[1] != "、", chars[1] != "ー", containsKanji(node.surface) {
                            cost += Self.multiClauseSentenceInitialSaSplitPenalty
                        }
                        // 命令形+引用の と+言っ(そうしろと言った/やめろと言った)。そうしろといった が そう+白+といった だった(4123、ユーザ報告)
                        if node.surface.startsWithLiteral("言"), prevNode.surface.isLiteral("と"),
                            backPointer[prevIdx] >= 0,
                            case let before = nodes[backPointer[prevIdx]].surface, before.endsWithLiteral("ろ"),
                            before.count >= 3 || containsKanji(before) {
                            cost -= Self.multiClauseQuotativeTteSayBonus
                        }
                        // い形容詞の終止形+断定の だ(文の終わり、+よ/ね)は成り立たない(ふかいだ が 深いだ だった。不快だ。4123)
                        if node.surfaceID == SID.だ, node.end - node.start == 1,
                            node.end == n || chars[node.end] == "よ" || chars[node.end] == "ね",
                            prevNode.isDictionaryFormPredicate, !prevNode.isInflectionDerived, prevNode.surface.endsWithLiteral("い"),
                            !Self.multiClauseNaAdjectiveEndingInI.contains(where: { prevNode.surface.hasSuffix($0) }),
                            // 辞書の活用の区分が い形容詞の語だけ(名詞の お祝い/お手伝い は お祝いだ が正しい)
                            store.systemInflectionMetadata(for: Self.spanString(chars, prevNode.start..<prevNode.end))
                                .classMap[prevNode.surface] == InflectionClass.adjectiveI {
                            cost += Self.multiClauseAdjectiveBeforeCopulaPenalty
                        }
                        // 辞書形+禁止の な(+よ)(定数コメント参照。4118)
                        if node.surfaceID == SID.な, node.isKanaIdentity, node.end - node.start == 1,
                            node.end == n || chars[node.end] == "よ" || chars[node.end] == "ー" || chars[node.end] == "あ",
                            prevNode.isDictionaryFormPredicate, !prevNode.isKanaIdentity, containsKanji(prevNode.surface),
                            // 禁止の な は動詞にだけ付く。い で終わる辞書形は形容詞(羨ましいな/凄いな に加点が付き、かな の
                            // うらやましいな/すごいな が 2 番めだった。4263)
                            !prevNode.surface.endsWithLiteral("い") {
                            cost -= Self.multiClauseProhibitiveNaAfterDictionaryFormBonus
                        }
                        // 文の終わりの 終助詞 さ が 差 になる(定数コメント参照。4112)。位置と長さの判定を先に
                        if node.end == n, node.end - node.start == 1, prevNode.isKanaIdentity, node.surface.isLiteral("差") {
                            let afterExplanatoryNo = prevNode.surfaceID == SID.の && backPointer[prevIdx] >= 0 && {
                                let before = nodes[backPointer[prevIdx]]
                                // かなの語は 述語の終わりの字(そう+な+の/になる+の/した+の/ない+の)で終わるものだけ。と+の+差(彼との差)は名詞の 差
                                return before.isInflectionDerived || before.isDictionaryFormPredicate
                                    || (before.isKanaIdentity && !before.surface.isLiteral("あなた")
                                        && (before.surface.last.map { Self.multiClauseKanaPredicateTailsBeforeFinalSa.contains($0) } ?? false))
                            }()
                            if afterExplanatoryNo || Self.multiClauseFinalSaPrevSurfaces.contains(prevNode.surface) {
                                cost += Self.multiClauseDifferenceAfterFinalFormPenalty
                            }
                        }
                        // 文の終わりの 述語+の+さ の かな の さ(定数コメント参照。4112)
                        if node.end == n, node.end - node.start == 1, node.isKanaIdentity, prevNode.surfaceID == SID.の, node.surface.isLiteral("さ"),
                            backPointer[prevIdx] >= 0,
                            nodes[backPointer[prevIdx]].isInflectionDerived || nodes[backPointer[prevIdx]].isDictionaryFormPredicate {
                            cost -= Self.multiClauseFinalSaAfterExplanatoryNoBonus
                        }
                        // 述語の連体形+ほう は 方(定数コメント参照。3797)。整数 ID と長さの判定だけ
                        // 後ろが が の形(やめたほうがいい)は、かなの ほうがいい を先頭にしてある読みがあるので触らない
                        if node.surfaceID == SID.方, node.end - node.start == 2,
                            node.end == n || chars[node.end] != "が",
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate {
                            cost -= Self.multiClauseHouAfterPredicateBonus
                        }
                        // カタカナの名詞+位置(定数コメント参照。3980)。整数 ID の判定を先に
                        if node.surfaceID == SID.位置,
                            node.end == n || Self.multiClauseKatakanaPositionFollowers.contains(chars[node.end]),
                            !prevNode.isKanaIdentity, prevNode.isDictWord, prevNode.end - prevNode.start >= 2,
                            Self.isKatakanaString(prevNode.surface) {
                            cost -= Self.multiClauseKatakanaPositionBonus
                        }
                        // 述語の連体形+確率(定数コメント参照。3969)。整数 ID の判定を先に
                        if node.surfaceID == SID.確率,
                            node.end == n || !Self.multiClauseProbabilityAfterPredicateBlockedFollowers.contains(chars[node.end]),
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate {
                            cost -= Self.multiClauseProbabilityAfterPredicateBonus
                        }
                        // 形容詞・連体詞+目(定数コメント参照。3791)。整数 ID の判定を先に
                        // 動詞+たい(居たい目)は除くため、辞書形の述語(形容詞の終止・連体形)だけ。後ろは助詞か文末だけ
                        // (いいめがね が いい目がね にならないよう、が は入れない)
                        if node.surfaceID == SID.目, node.end - node.start == 1,
                            node.end == n || Self.multiClauseAdjectiveBeforeMeFollowers.contains(chars[node.end]),
                            Self.multiClauseAdnominalBeforeMeSurfacesID.contains(prevNode.surfaceID)
                                || (prevNode.isDictionaryFormPredicate && !prevNode.isInflectionDerived && prevNode.surface.endsWithLiteral("い")) {
                            cost -= Self.multiClauseAdjectiveBeforeMeBonus
                        }
                        // 数+助数詞+目(序数。定数コメント参照)
                        if Self.isOrdinalCounterBeforeMe(prev: prevNode, me: node, chars: chars, n: n) {
                            cost -= Self.multiClauseOrdinalCounterBeforeMeBonus
                            // 1つ目だった/1つ目って(1つ目立った/人つめって に負けていた。4272)。一番目立った があるので つ だけ
                            if prevNode.surface.endsWithLiteral("つ"), node.end + 1 < n {
                                let rest = String(chars[node.end..<min(n, node.end + 3)])
                                if rest == "だった" || rest.startsWithLiteral("って") { cost -= Self.multiClauseOrdinalTsuMeExtraBonus }
                            }
                        }
                        // 形容詞・連体詞+目+に+あう は 遭う(ひどい目に遭う/こんな目に遭う。定数コメント参照。3791)。連語表に素の 目 を
                        // 載せると 2回目に会う/3人目に会った まで 遭う になったので、目 の前が形容詞・連体詞のときだけここで上げる
                        if prevNode.surfaceID == SID.に, prevNode.isKanaIdentity, node.surface.first == "遭", backPointer[prevIdx] >= 0 {
                            let meNode = nodes[backPointer[prevIdx]]
                            if meNode.surfaceID == SID.目, meNode.end - meNode.start == 1,
                                backPointer[backPointer[prevIdx]] >= 0 {
                                let head = nodes[backPointer[backPointer[prevIdx]]]
                                if Self.multiClauseAdnominalBeforeMeSurfacesID.contains(head.surfaceID)
                                    || (head.isDictionaryFormPredicate && !head.isInflectionDerived && head.surface.endsWithLiteral("い")) {
                                    cost -= Self.multiClauseAdjectiveMeNiAuBonus
                                }
                            }
                        }
                        // 序数(2回目/3人目/三日目)+に+あう は 会う(定数コメント参照。3792)。整数 ID の判定を先に
                        if prevNode.surfaceID == SID.に, prevNode.isKanaIdentity, node.surface.first == "会", backPointer[prevIdx] >= 0 {
                            // 1 語の 二回目/3人目 と、二回+目 のように 目 が別の語になっている形の両方
                            let ordinal = nodes[backPointer[prevIdx]]
                            var numberHead: Character? = nil
                            // 日付・日数(2日/三日/3日後/三日前)+に+あう も 会う(3800、ユーザ指定: ふつかにあう が 2日に遭う だった)
                            if let last = ordinal.surface.last, last == "目" || last == "日" || last == "後" || last == "前" {
                                if ordinal.end - ordinal.start >= 2 {
                                    numberHead = ordinal.surface.first
                                } else if backPointer[backPointer[prevIdx]] >= 0 {
                                    numberHead = nodes[backPointer[backPointer[prevIdx]]].surface.first
                                }
                            }
                            if let numberHead, numberHead.isNumber || Self.multiClauseOrdinalHeadCharacters.contains(numberHead) {
                                cost -= Self.multiClauseOrdinalNiAuBonus
                            }
                        }
                        // 過去の連体形+と+し で終わる分割(定数コメント参照。3773)
                        if node.isKanaIdentity, node.surfaceID == SID.し, prevNode.isKanaIdentity, prevNode.surfaceID == SID.と,
                            backPointer[prevIdx] >= 0, nodes[backPointer[prevIdx]].surface.endsWithLiteral("た"),
                            node.end == n || chars[node.end] == "も"
                                || (node.end + 1 < n && chars[node.end] == "で" && chars[node.end + 1] == "す") {
                            cost += Self.multiClausePastAttributiveToShiSplitPenalty
                        }
                        // 国名+や/と+国名(定数コメント参照。3762、と は 3772)。整数 ID の判定を先に、地名の表引きは後に
                        // 前半: 国名→や で、や の先に国名が始まる。後半: や→国名 で、2 つ前が国名。
                        // 僅差で後ろへ送った国名のカタカナ(チリ)は、ここで減点(6000)も打ち消す
                        if node.surfaceID == SID.や || node.surfaceID == SID.と, node.isKanaIdentity, prevNode.surface.count >= 2,
                            countryNameStartPositions.contains(node.end), placeNameKindByNodeKey[prevNode.key] == "国" {
                            cost -= Self.multiClauseCountryEnumerationLeadBonus
                                + (countryNameDemotedNodeKeys.contains(prevNode.key) ? 6000 : 0)
                        }
                        if prevNode.surfaceID == SID.や || prevNode.surfaceID == SID.と, prevNode.isKanaIdentity, node.surface.count >= 2,
                            placeNameKindByNodeKey[node.key] == "国", backPointer[prevIdx] >= 0 {
                            let prevPrev = nodes[backPointer[prevIdx]]
                            if prevPrev.surface.count >= 2, placeNameKindByNodeKey[prevPrev.key] == "国" {
                                cost -= Self.multiClauseCountryEnumerationBonus
                                    + (countryNameDemotedNodeKeys.contains(node.key) ? 6000 : 0)
                            }
                        }
                        // 地名+か+地名(大阪か京都か。定数コメント参照。3797)。整数 ID の判定を先に、地名の表引きは後に
                        if node.surfaceID == SID.か, node.isKanaIdentity, prevNode.surface.count >= 2,
                            placeNameStartPositions.contains(node.end), placeNameKindByNodeKey[prevNode.key] != nil {
                            cost -= Self.multiClausePlaceKaPlaceLeadBonus
                        }
                        // 後ろの か(大阪か京都+か): 地名の前が か なら、この か も選択の助詞
                        if node.surfaceID == SID.か, node.isKanaIdentity, prevNode.surface.count >= 2, backPointer[prevIdx] >= 0,
                            nodes[backPointer[prevIdx]].surfaceID == SID.か, nodes[backPointer[prevIdx]].isKanaIdentity,
                            placeNameKindByNodeKey[prevNode.key] != nil {
                            cost -= Self.multiClausePlaceKaPlaceBonus
                        }
                        if prevNode.surfaceID == SID.か, prevNode.isKanaIdentity, node.surface.count >= 2,
                            placeNameKindByNodeKey[node.key] != nil, backPointer[prevIdx] >= 0 {
                            let prevPrev = nodes[backPointer[prevIdx]]
                            if prevPrev.surface.count >= 2, placeNameKindByNodeKey[prevPrev.key] != nil {
                                cost -= Self.multiClausePlaceKaPlaceBonus
                            }
                        }
                        // カタカナ語+種/州(定数コメント参照。3662)
                        // 整数 ID の判定を先に(遷移ごとの文字列走査を避ける。変換速度の予算)
                        let katakanaSuffixPreferred = Self.multiClauseKatakanaSuffixPreferredSurfacesID.contains(node.surfaceID)
                        if katakanaSuffixPreferred || Self.multiClauseKatakanaSuffixDemotedSurfacesID.contains(node.surfaceID),
                            !prevNode.isKanaIdentity,
                            // ラテン文字の学名(labrusca種/riparia種)も同じ(ラテン文字を先頭にしてから labrusca酒 になっていた。3774)
                            Self.isKatakanaString(prevNode.surface)
                                || (prevNode.surface.unicodeScalars.first.map(Self.isLatinLetterScalar) ?? false) {
                            cost += katakanaSuffixPreferred ? -Self.multiClauseKatakanaSuffixPreferenceBonus : Self.multiClauseKatakanaSuffixPreferenceBonus
                        }
                        // 地名+人(じん)/族/型/西部 等(定数コメント参照。3715)。整数 ID の判定を先に、地名の表引きは後に。
                        // 1 字の地名(塞=さい)は除く(さいせいぶにある が 塞西部 になり、最+西部 の 2880 を崩した)
                        let placeSuffixPreferred = Self.multiClausePlaceNameSuffixPreferredSurfacesID.contains(node.surfaceID)
                            && (node.surfaceID != SID.人 || node.readingID == SID.じん)
                            && (!node.surface.isLiteral("型") || node.reading.first != "け")   // 型(けい)は ボルドー系 を巻き込む
                        // 民族の名(ゲルマン/サクソン。定数コメント参照。3932)は地名の表に無いので、名指しの表でも同じ扱いにする
                        if placeSuffixPreferred || Self.multiClausePlaceNameSuffixDemotedSurfacesID.contains(node.surfaceID),
                            prevNode.surface.count >= 2,
                            placeNameKindByNodeKey[prevNode.key] != nil || Self.multiClauseEthnonymSurfacesID.contains(prevNode.surfaceID) {
                            cost += placeSuffixPreferred ? -Self.multiClausePlaceNameSuffixPreferenceBonus : Self.multiClausePlaceNameSuffixPreferenceBonus
                            // 地名+人(じん)の上乗せ(定数コメント参照。4238)
                            if node.surfaceID == SID.人, placeNameKindByNodeKey[prevNode.key] != nil {
                                cost -= Self.multiClausePlaceNamePersonSuffixBonus
                            }
                        }
                        // 名詞の直後の 人名 じんの(定数コメント参照。3932)。整数 ID の判定を先に
                        if node.readingID == SID.じんの, personNameKindByNodeKey[node.key] != nil,
                            prevNode.surfaceID != SID.BOS, prevNode.surface.count >= 2,
                            !prevNode.isKanaIdentity, !prevNode.isInflectionDerived,
                            // 中黒つきのカタカナ語(アングロ・サクソン)も同じ
                            Self.isKatakanaString(prevNode.surface.replacingOccurrences(of: "・", with: ""))
                                || Self.isAllKanjiSurface(prevNode.surface) {
                            cost += Self.multiClausePersonNameJinnoAfterNounPenalty
                        }
                        // 名詞の前の 誤った(定数コメント参照。3667)。整数 ID を先に見る
                        if Self.multiClauseErroneousAttributiveSurfacesID.contains(prevNode.surfaceID),
                            !node.isKanaIdentity, let first = node.surface.first, Self.isAllKanjiSurface(String(first)) {
                            cost -= Self.multiClauseErroneousAttributiveBonus
                        }
                        // 表外読みの活用形(定数コメント参照。3668・3670)
                        if node.isInflectionDerived, let head = node.surface.first,
                            let readingHead = Self.multiClauseRareReadingDerivedStems[head], node.reading.hasPrefix(readingHead) {
                            cost += Self.multiClauseRareReadingDerivedPenalty
                        }
                        if node.isInflectionDerived, node.surface.first == "高", node.surface.count >= 3,
                            let readingHead = Self.multiClauseRareReadingDerivedTwoCharStems[String(node.surface.prefix(2))],
                            node.reading.hasPrefix(readingHead) {
                            cost += Self.multiClauseRareReadingDerivedPenalty
                        }
                        // て形の後ろの 無(くて/い/かった)、カタカナ語の直後の かな の長音の塊(定数コメント参照。3672)
                        if node.surface.first == "無", node.reading.first == "な", prevNode.isInflectionDerived,
                            let tail = prevNode.surface.last, tail == "て" || tail == "で" {
                            cost += Self.multiClauseNaiKanjiAfterTeFormPenalty
                        }
                        if node.isKanaIdentity, node.reading.dropFirst().first == "ー", Self.isKatakanaString(prevNode.surface) {
                            cost += Self.multiClauseKanaLongVowelAfterKatakanaPenalty
                        }
                        // 助詞 から の位置の 唐、名詞の直後の かな たい、恋+名詞(定数コメント参照。3670)
                        if Self.multiClauseKaraKanjiSurfacesID.contains(node.surfaceID), node.readingID == Self.multiClauseKaraReadingID,
                            prevNode.surfaceID != SID.BOS, !prevNode.isKanaIdentity {
                            cost += Self.multiClauseKaraKanjiAfterWordPenalty
                        }
                        if node.readingID == SID.たい, node.isKanaIdentity, prevNode.surface.count >= 2,
                            !prevNode.isInflectionDerived, !prevNode.isKanaIdentity, Self.isAllKanjiSurface(prevNode.surface) {
                            cost += Self.multiClauseKanaTaiAfterNounPenalty
                        }
                        if Self.multiClauseKoiReadingsID.contains(prevNode.readingID), Self.multiClauseKoiFollowedByNounSurfacesID.contains(prevNode.surfaceID),
                            !node.isKanaIdentity, let first = node.surface.first,
                            // かな+色 の色の名前(えんじ色)も同じ(こいえんじいろの が 恋えんじ色の になった。4218)
                            Self.isAllKanjiSurface(String(first)) || Self.isKatakanaString(String(first)) || node.surface.last == "色" {
                            cost += Self.multiClauseKoiFollowedByNounPenalty
                        }
                        // かな せい(所為)+漢字・カタカナの語/敬称(定数コメント参照。3667)
                        if prevNode.surfaceID == SID.せい, prevNode.readingID == SID.せい,
                            !node.isKanaIdentity || Self.multiClauseHonorificSuffixReadingsID.contains(node.readingID) {
                            cost += Self.multiClauseKanaSeiFollowedByContentPenalty
                        }
                        // 連用形+っぱなし(定数コメント参照。3661)
                        if Self.multiClausePpanashiReadingsID.contains(node.readingID),
                            let last = prevNode.reading.last, Self.multiClausePpanashiPrevTailCharacters.contains(last) {
                            // 動詞の連用形(活用派生/かな)の後だけ加点し、名詞(槍/月)の後は減点(槍っぱなし/月っぱなし だった)
                            if prevNode.isInflectionDerived || prevNode.isKanaIdentity {
                                cost -= Self.multiClausePpanashiBonus
                            } else {
                                cost += Self.multiClausePpanashiBonus
                            }
                        }
                        // 述語の直後の人名が末尾の助詞を飲み込む形(しゃべれる+八束=やつ+か。定数コメント参照。3440)
                        if nodePersonNameKind != nil, !node.isCurated,
                            node.end - node.start >= 3,
                            let tail = node.reading.last,
                            Self.multiClausePersonNameSwallowedParticleTails.contains(tail),
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate
                                // かな表記の述語(しゃべれる)はかな識別ノードとして立つ。連体形の語尾で見る
                                || (prevNode.isKanaIdentity && prevNode.reading.count >= 2
                                    && (prevNode.reading.last.map { "るたいうくすつぬぶむぐ".contains($0) } ?? false)),
                            nonPersonDictWordSpanKeys.contains(spanKeyByStart[node.start][node.end - 1]) {
                            cost += Self.multiClausePersonNameSwallowingParticlePenalty
                        }
                        // 文末の「る+終助詞」を 1 語(ルネ/ルナ/ルカ 等の名前)が飲み込み、用言を 連用形+名前 に割る形
                        // (それにつきるね → それにつき+ルネ。定数コメント参照。3472)。直前から る までの区間に用言が立つときだけ
                        if node.end == n, node.end - node.start == 2, !node.isKanaIdentity, !node.isCurated,
                            node.reading.first == "る",
                            let tail = node.reading.last,
                            Self.multiClauseVerbEndingSwallowedFinalParticles.contains(tail),
                            predicateSpanKeys.contains(spanKeyByStart[prevNode.start][node.start + 1]) {
                            cost += Self.multiClauseVerbEndingSwallowingPenalty
                        }
                        // 名詞直後の裸のかな「な」は形容動詞語幹にしか付かない(定数コメント参照)。
                        // ただし直後が の/ん(なので/なのは/なのに/なんです)は断定の助動詞 な
                        // (だ の連体形)で全名詞に付くため対象外 ─ 除外しないと
                        // ひらがななのは→平仮名夏乃波 のように名前へ流れる。
                        // カタカナ語(オシャレな/リアルな/フランスな)は形容動詞的に な が付くのが生産的で、bigram 実績の
                        // 無い語も多いので対象外(でもふらんすな→でも振らん砂 の回避。2823)
                        if node.surfaceID == SID.な, node.readingID == SID.な,
                            !(node.end < n && (chars[node.end] == "の" || chars[node.end] == "ん")),
                            !prevNode.isInflectionDerived,
                            !prevNode.isDictionaryFormPredicate,
                            // 裸の格助詞の直後は対象外(2873): のにな は 準体助詞の+に+終助詞な で、
                            // 形容動詞の連体 な とは別物。減点すると の+ニナ(人名)に負ける
                            !(prevNode.isKanaIdentity
                                && Self.multiClauseCaseParticleSurfacesID.contains(prevNode.surfaceID)),
                            // 接続助詞(けど/し/のに…)直後の文末 な も対象外(定数コメント参照。3555)
                            !(node.end == n && prevNode.isKanaIdentity
                                && Self.multiClauseConjunctiveParticlesBeforeFinalNaID.contains(prevNode.surfaceID)),
                            !(prevNode.surface.count >= 2 && Self.isKatakanaString(prevNode.surface)),
                            !(hasPredicateTail(prevNode.surfaceID, prevNode.surface)),
                            // 丁寧接頭辞の合成(ご不明/お元気)は語幹(不明→な)の実績でも見る(4096)
                            min(bigramCosts[prevNode.surface + "\tな"] ?? Int.max,
                                prevPolitePrefixStem.flatMap { bigramCosts[$0 + "\tな"] } ?? Int.max)
                                > Self.multiClauseNaAdjectiveBigramThreshold {
                            cost += Self.multiClauseNaAfterNonNaAdjectivePenalty
                        }
                        // 終端の単独母音読みの漢字ノードは、直前ノード読み末尾と同母音なら
                        // 引き伸ばし表記の乗っ取り(いいねえ→いいね画。定数コメント参照)。
                        // 読みが母音そのもの(え/お)のときだけ。段だけで見ると とるこ+ご(お段どうし)の 語 まで減点し、
                        // とるこご が トルコご になっていた(3742、ユーザ報告)
                        if node.end == n, !node.isKanaIdentity,
                            node.reading.count == 1,
                            let nodeHead = node.reading.first, Self.multiClauseDanglingVowelKana.contains(String(nodeHead)),
                            let nodeVowel = Self.multiClauseVowelByKana[nodeHead],
                            let prevLastKana = prevNode.reading.last,
                            Self.multiClauseVowelByKana[prevLastKana] == nodeVowel {
                            cost += Self.multiClauseProlongedVowelKanjiPenalty
                        }
                        // 入力末尾の裸の接続助詞「し」は述語直後にしか立てない(定数コメント参照)。
                        // 文中の し はサ変の連用形(勉強し+まくり)なので対象外にする。
                        // 文頭の裸の格助詞(が/は/を/に/も)の直後が活用派生の述語(出ない/でかい/来た)なら、文頭助詞の
                        // 減点を打ち消す(定数コメント参照。2818)。文の途中から打ち始める「がでないのだけど」は
                        // が+出ない が自然で、画+で+ないのだ に負けていた
                        // ただし述語の読みが係助詞 は/も で始まる場合は打ち消さない(2859)。
                        // それは「格助詞+係助詞」を跨いで動詞が始まる形(にはもう→に食もう)で、
                        // まさに減点したい経路。打ち消すと transitionCost の減点(2500)が
                        // ここでの払い戻し(2000)に食われて効かなくなる(実機報告で発覚)
                        // 連体の な+言い分(勝手な言い分だ)。後ろが入力の終わりか助詞・だ のときだけ加点する(定数コメント参照。4014)
                        if node.surface.isLiteral("言い分"), prevNode.surfaceID == SID.な, prevNode.isKanaIdentity,
                            node.end == n || Self.multiClauseNaIibunFollowerCharacters.contains(chars[node.end]) {
                            cost -= Self.multiClauseNaIibunBonus
                        }
                        // 形容詞の語幹+め の辞書語(大きめ/小さめ/長め)の直後の かな な(大きめな)。辞書語→な の連接が言語モデルに無く、
                        // 活用で作る別表記の 巨きめ(派生の値段)+な に負けて おおきめな が 巨きめな だった(4022、ユーザ報告)
                        // め を い に替えた語が辞書の形容詞のとき(大きめ→大きい、多め→多い)だけ。眺め/間締め のような名詞・動詞の連用形は対象外
                        // (まじめな が 間締めな、ながめな が 眺めな になった)
                        if node.isKanaIdentity, node.surfaceID == SID.な, !prevNode.isKanaIdentity, !prevNode.isInflectionDerived,
                            prevNode.isDictWord, prevNode.surface.count >= 2, prevNode.surface.last == "め", prevNode.reading.last == "め",
                            (store.wordCosts(for: String(prevNode.reading.dropLast()) + "い")[String(prevNode.surface.dropLast()) + "い"] ?? Int.max)
                                <= Self.multiClauseMeNounNaAdjectiveMaxWordCost {
                            cost = min(cost, prevCost + Self.multiClauseMeNounNaCost)
                        }
                        // て/で 形の直後の かな なきゃ/なくちゃ(絡んでなきゃ/知っとかなきゃ の 〜ていなきゃ の縮約)。かなの なきゃ は値段が高く(10004)、
                        // からんでなきゃ が 刈らん+出なきゃ だった(4018、ユーザ報告)。活用派生の て/で 形の直後と、名詞の後ろの
                        // 断定の で(学生でなきゃ/それでなきゃ。学生+出なきゃ だった。調べる途中で見つけた崩れ)の直後だけ下げる。
                        // 上限は この区間の値段(prevCost からの増分)に掛ける。4155 までは文頭からの合計に掛けていて、どの経路も
                        // ここで 3000 にそろい、先に見つかった 亜+愛で+なければ が残った(あめでなければ。4156、ユーザ指摘)。
                        // 上の 大きめ+な と下の にし も同じ取り違えだった
                        if node.isKanaIdentity, Self.multiClauseTeFormNakyaReadings.contains(node.reading),
                            (prevNode.isInflectionDerived && (prevNode.surface.last.map({ $0 == "て" || $0 == "で" }) ?? false))
                                || (prevNode.isKanaIdentity && prevNode.surface.isLiteral("で") && prevNode.start > 0) {
                            cost = min(cost, prevCost + Self.multiClauseTeFormNakyaCost)
                        }
                        // 入力の終わりの にし(低め+にし)は 〜にして を打っている途中。西 に負けないよう下げる(定数コメント参照。4013)
                        // 直前は 〜め(低め/多め)か、形容動詞の語幹(きれい/静か/元気。prev→な の実績で見る)に限る。語なら何でも、にすると
                        // 東と西 が 日+が+しと+にし、駅の西 が 浴野+にし、川西 が 川+にし になった
                        if node.end == n, node.isKanaIdentity, node.reading.isLiteral("にし"), prevNode.reading.count >= 2,
                            !prevNode.isInflectionDerived, !prevNode.isDictionaryFormPredicate,
                            !Self.multiClauseCaseParticleSurfacesID.contains(prevNode.surfaceID),
                            !Self.multiClauseCompoundParticlesID.contains(prevNode.surfaceID),
                            (prevNode.surface.endsWithLiteral("め") && !prevNode.isKanaIdentity)
                                || (store.wordLMBigramCost(prev: prevNode.surface, cur: "な") ?? Int.max) <= Self.multiClauseNaAdjectiveBigramThreshold {
                            cost = min(cost, prevCost + Self.multiClauseTrailingNiShiCost)
                        }
                        // 文頭の は+しない…(はしないでしょ/はしません/はしていない)は、〜はしない の後ろ半分から打った断片。
                        // は の文頭の減点(2000)と、橋(はし)が跨ぐぶんの追加減点(3500)を払い戻す(定数コメント参照。4011)
                        if sentenceInitialHaSuruNegation, prevNode.start == 0, prevNode.end == 1, prevNode.isKanaIdentity,
                            prevNode.surfaceID == SID.は, node.isKanaIdentity {
                            cost -= Self.multiClauseBOSParticlePenalty
                            if hasScriptedDictWordFromStart {
                                cost -= Self.multiClauseSentenceInitialParticleOverlapPenalty
                            }
                        }
                        if prevNode.start == 0, prevNode.isKanaIdentity,
                            Self.multiClauseBOSParticleBeforePredicateExemptParticlesID.contains(prevNode.surfaceID),
                            // 辞書形の述語(強い/来る)も派生述語と同じ扱い。がつよい が 月+よい になっていた(ユーザ報告 3537)
                            node.isInflectionDerived || node.isDictionaryFormPredicate,
                            // 文頭から丸ごと活用形が読めるなら払い戻さない(定義コメント参照。3141)
                            !hasInflectionDerivedWordFromStart,
                            !(node.reading.first.map { $0 == "は" || $0 == "も" } ?? false) {
                            cost -= Self.multiClauseBOSParticlePenalty
                            // 文頭助詞の跨ぎ減点(3500。網膜=もうまく 対策)も、直後が漢字 2 字以上で始まる派生述語
                            // (指定され/設定した)なら払い戻す。にしていされています が にして(curated 1500)+医されています に
                            // 負けていた(抜き取り検査 6 件、2888)。うまく(かな)/出ない(1 字)は対象外で 網膜 は無傷
                            // 漢字 1 字+かなで始まる派生述語(使ってない)でも、それが入力の末尾まで届く 4 かな以上の活用形なら
                            // 払い戻す(3499)。もつかってない が 持つ+勝手+ない に負けていた(ユーザ報告)。網膜=もうまく の
                            // うまく は派生でなく、にでない の 出ない は 3 かななので対象外のまま
                            // 派生述語の後ろが終助詞の連なり(飲めん+やろ)だけなら、末尾まで届くのと同じ扱い(3 かな以上。3500)。
                            // ものめんやろ の も飲めんやろ が もの+面+やろ の 2 番目止まりだった(ユーザ指定: 先頭に)
                            let kanjiInitialDerived = node.surface.first.map { containsKanji(String($0)) } ?? false
                            // 辞書形の述語(強い/多い)で入力が終わる 3 かな以上の断片(がつよい)も同じ扱い(3537)
                            let longDerivedToEnd = kanjiInitialDerived
                                && ((node.end == n && (node.reading.count >= 4 || (node.isDictionaryFormPredicate && node.reading.count >= 3)))
                                    || (node.end < n && node.reading.count >= 3
                                        && Self.multiClauseBOSRefundPredicateFollowers.contains(String(chars[node.end..<n]))))
                            if hasScriptedDictWordFromStart,
                                Self.multiClauseBOSPenalizedParticlesID.contains(prevNode.surfaceID),
                                (node.surface.count >= 2
                                    && node.surface.prefix(2).allSatisfy({ containsKanji(String($0)) }))
                                    || longDerivedToEnd {
                                cost -= Self.multiClauseSentenceInitialParticleOverlapPenalty
                            }
                        }
                        // 文頭の の+漢字 2 字以上の名詞で入力が終わる断片(のせんでん=の宣伝)は、名詞の後ろから打ち始めた形として
                        // 加点する。載せ+ん+でん(載せんでん)に 416 差で負けていた(3748、ユーザ報告)。
                        // の→名詞 が LM にあるときだけ。入力全体が 1 語(のみもの=飲み物)の読みは対象外
                        if prevNode.start == 0, prevNode.isKanaIdentity, prevNode.surfaceID == SID.の,
                            node.end == n, !node.isKanaIdentity, !node.isInflectionDerived,
                            node.surface.count >= 2, node.surface.prefix(2).allSatisfy({ containsKanji(String($0)) }),
                            bigramCostByIDPair[MultiClauseSymbols.pairKey(SID.の, node.surfaceID)] != nil,
                            !nodesStartingAt[0].contains(where: { nodes[$0].end == n && !nodes[$0].isKanaIdentity }) {
                            cost -= Self.multiClauseSentenceInitialNoNounFragmentBonus
                        }
                        // 文頭の の で始まる 2 字の人名(野茂/野母)の直後に述語(うまい/行った)が来る形は、の+も+述語 の断片
                        // (のもうまいけど=…のもうまいけど)なので下げる。人名が続く形(野茂英雄)は変えない(4169、ユーザ指定)
                        if prevNode.start == 0, !prevNode.isKanaIdentity, prevNode.reading.count == 2, prevNode.reading.startsWithLiteral("の"),
                            personNameKindByNodeKey[prevNode.key] != nil
                                || (unigramCostByID[prevNode.surfaceID] ?? Int.max) >= Self.multiClauseLeadingNoSwallowedRareWordCost,
                            node.isInflectionDerived || node.isDictionaryFormPredicate {
                            cost += Self.multiClauseLeadingNoSwallowedAfterCommittedPenalty
                        }
                        // 文頭の で/と(減点の無い助詞)+漢字 2 字以上で始まる派生述語(で+開始しないと)は、文の途中から打った形として
                        // 加点する(3502)。でかいししないと は 追加語彙の でかい(床 1500)+視し+ないと が勝ち、で開始しないと が 2 番目
                        // 止まりだった(ユーザ指定: 先頭に)。文頭から丸ごと活用形が読める読み(でんわした=電話した、でかける=出かける)は対象外
                        if prevNode.start == 0, prevNode.isKanaIdentity,
                            prevNode.readingID == SID.で || prevNode.readingID == SID.と,
                            node.isInflectionDerived, !hasInflectionDerivedWordFromStart,
                            node.surface.count >= 2,
                            node.surface.prefix(2).allSatisfy({ containsKanji(String($0)) }),
                            node.end == n || Self.multiClauseBOSRefundPredicateFollowers.contains(String(chars[node.end..<n])) {
                            cost -= Self.multiClauseBOSDeToKanjiPredicateBonus
                        }
                        // 形容詞+名詞+ない(でかい+四肢+ない)は、が を落とした口語の 名詞+ない(時間ない)ではない。ペア段で付く
                        // 加点(4000)をここで打ち消す(3501)。でかいししないと が でかい四肢ないと で、で+開始しないと(3495 の別解)が
                        // 3 番目止まりだった(ユーザ指定: 先頭に)。形容詞は い で終わる活用派生か、い で終わる 3 かな以上の追加語彙(でかい/やばい)
                        if node.surfaceID == SID.ない, node.readingID == SID.ない,
                            !prevNode.isKanaIdentity, !prevNode.isInflectionDerived, containsKanji(prevNode.surface),
                            backPointer[prevIdx] >= 0 {
                            let prevPrev = nodes[backPointer[prevIdx]]
                            let prevPrevIsAdjective = prevPrev.surface.endsWithLiteral("い")
                                && (prevPrev.isInflectionDerived
                                    || (prevPrev.isCurated && prevPrev.isKanaIdentity && prevPrev.reading.count >= 3))
                            if prevPrevIsAdjective,
                                let gaBigram = store.wordLMBigramCost(prev: prevNode.surface, cur: "が"),
                                gaBigram < Self.multiClauseGaDropNaiMaxGaBigram {
                                cost += Self.multiClauseGaDropNaiBonus
                            }
                        }
                        // サ変名詞+の+たび は「〜するごとに」の たび(度)で、旅 ではない(変換のたびに/更新のたびに/旅行のたびに)。
                        // LM の の→旅 が強く、へんかんのたびに が 変換の旅に だった(ユーザ報告 3710)。世界の旅 等のサ変でない名詞は対象外。
                        // 2 番め以降の変種は suruNounTabiOrdered で並べ直す(変種の評価はこの辺の規則を見ない)
                        if node.surfaceID == SID.旅, node.readingID == SID.たび,
                            prevNode.surfaceID == SID.の, prevNode.isKanaIdentity,
                            backPointer[prevIdx] >= 0 {
                            let prevPrev = nodes[backPointer[prevIdx]]
                            if !prevPrev.isKanaIdentity, containsKanji(prevPrev.surface),
                                store.isSuruNoun(reading: prevPrev.reading, candidate: prevPrev.surface) {
                                cost += Self.multiClauseSuruNounNoTabiTravelPenalty
                            }
                        }
                        // に/と の直後の かな であっても は 出会っても の場面(定数コメント参照。2818)
                        if node.surfaceID == SID.であっても, node.readingID == SID.であっても,
                            prevNode.readingID == SID.に || prevNode.readingID == SID.と {
                            cost += Self.multiClauseDeattemoAfterCaseParticlePenalty
                        }
                        // 人(ひと)の直後の範囲接尾 以内/以上/以下/未満(定数コメント参照。2814)
                        if prevNode.readingID == SID.ひと, prevNode.surfaceID == SID.人,
                            Self.multiClauseRangeSuffixSurfacesID.contains(node.surfaceID) {
                            cost += Self.multiClauseRangeSuffixAfterHitoPenalty
                        }
                        // 文中の格助詞 と 直後の し(〜を目標とし、)は サ変 する の連用形で正文なので除外(2801)。
                        // を の直後(植物が光合成をし、/貯蔵や運搬をし、)も同じ する の連用中止で、減点すると
                        // を+師 に負けていた(learningBOX 検査 3693)。
                        // 文頭の と+し は別則(multiClauseSentenceInitialToShiPenalty)で減点する
                        if node.end == n, node.readingID == SID.し, node.surfaceID == SID.し,
                            !(hasPredicateTail(prevNode.surfaceID, prevNode.surface)),
                            !((prevNode.surfaceID == SID.と && prevNode.readingID == SID.と
                                || prevNode.surfaceID == SID.を && prevNode.readingID == SID.を) && prevNode.start > 0) {
                            cost += Self.multiClauseKanaShiAfterNonPredicatePenalty
                        }
                        // 文の途中の 名詞+し(定数コメント参照。3810、ユーザ指摘)
                        if node.end < n, node.readingID == SID.し, node.surfaceID == SID.し,
                            prevNode.isDictWord, !prevNode.isKanaIdentity, !prevNode.isInflectionDerived, !prevNode.isDictionaryFormPredicate,
                            prevNode.surface.count >= 2, prevNode.reading.count >= 3,
                            !(prevNode.surface.last.map { ("ぁ"..."ゖ").contains($0) } ?? false),
                            !store.isSuruNoun(reading: prevNode.reading, candidate: prevNode.surface),
                            // し+ます/て/た/ない… と する の続きなら辞書に印の無いサ変名詞(防除します が 暮雨+除します。3812)
                            !Self.readingStartsWithSuruCluster(Self.spanString(chars, node.start..<min(n, node.start + 3))) {
                            cost += Self.multiClauseMidSentenceShiAfterNonSuruNounPenalty
                        }
                        // ラテン文字の語の直後の 側(定数コメント参照。3812)
                        if node.surface.isLiteral("側"), node.reading.isLiteral("がわ"),
                            hasLatinLetterTail(prevNode.surfaceID, prevNode.surface) {
                            cost += Self.multiClauseGawaSideAfterLatinPenalty
                        }
                        // 助詞の直後の 単独のかな ら(定数コメント参照。3815)
                        if node.isKanaIdentity, node.surface.isLiteral("ら"), prevNode.isKanaIdentity,
                            Self.multiClauseParticlesBeforeStrayRa.contains(prevNode.surface) {
                            cost += Self.multiClauseStrayRaAfterParticlePenalty
                        }
                        // に+ついで は 次いで(定数コメント参照。3815)
                        // つい+で と割る経路(ボルドーに+つい+で+第2位)も同じ。ついでに(帰りについでに買う)は除く
                        if prevNode.readingID == SID.に, prevNode.surfaceID == SID.に,
                            node.reading.startsWithLiteral("つい"), node.start + 3 <= n,
                            chars[node.start + 1] == "い", chars[node.start + 2] == "で",
                            !(node.start + 3 < n && chars[node.start + 3] == "に") {
                            if node.surface.startsWithLiteral("次いで") {
                                cost -= Self.multiClauseNiTsuideBonus
                            } else {
                                cost += Self.multiClauseNiTsuideBonus
                            }
                        }
                        // 飼う動物+(助詞なし)飼う の活用形(定数コメント参照。3815)
                        if node.isInflectionDerived, node.surface.first == "飼",
                            Self.multiClauseKeptAnimalSurfaces.contains(prevNode.surface),
                            !node.surface.startsWithLiteral("飼ってき"), !node.surface.startsWithLiteral("飼ってく") {
                            cost -= Self.multiClauseKeptAnimalThenKauBonus
                        }
                        // 〜科+じゅう(定数コメント参照。3813)
                        if prevNode.surface.last == "科", node.reading.isLiteral("じゅう") {
                            cost += Self.multiClauseKaThenJuuPenalty
                        }
                        // 副助詞 しか+否定の述語(定数コメント参照。3811、ユーザ指摘)
                        if prevNode.readingID == SID.しか, prevNode.surfaceID == SID.しか,
                            node.surface.last.map({ ("ぁ"..."ゖ").contains($0) }) ?? false,
                            Self.multiClauseNegativeTailsAfterShika.contains(where: { node.reading.hasSuffix($0) }) {
                            cost -= Self.multiClauseShikaThenNegativeBonus
                        }
                        // 述語(活用派生・辞書形)直後の形式名詞・副助詞はかな表記が正書
                        // (行ったとき/貸し出すだけ 等)。漢字表記に減点。
                        // 連体詞(こんな/そんな/あんな/どんな)直後も同じ(そんなことしない/こんなときは)。
                        // 述語と同じく連体修飾を受けた形式名詞なので かな が正書(ユーザ指定 3202)
                        if prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate
                            || Self.multiClauseDemonstrativeSurfacesID.contains(prevNode.surfaceID),
                            Self.multiClauseFormalNounKanaReadingsID.contains(node.readingID) {
                            if node.isKanaIdentity {
                                // かな側にも加点(3108): やすいもん は競合が 安い門 でなく人名 安井+門 で、漢字側の減点だけでは
                                // 安いもん(6114+5938)が 安井門(6251+5199)に約 600 負けていた
                                cost -= Self.multiClauseFormalNounKanaBonus
                            } else {
                                cost += Self.multiClauseFormalNounKanjiPenalty
                            }
                        }
                        // 述語(活用派生)+の+だけど/です 等の のだ 文は述語側を上げる(定数コメント参照。3653)
                        // の 単独のほか、のだけど/のです のような 1 ノードのかなも見る
                        if node.isKanaIdentity, node.reading.first == "の",
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate {
                            let tail = String(node.reading.dropFirst())
                                + (node.end < n && node.reading.count <= 3 ? Self.spanString(chars, node.end..<n) : "")
                            if tail == "だ" || Self.multiClauseNodaTails.contains(where: { tail.hasPrefix($0) }) {
                                cost -= Self.multiClausePredicateNodaBonus
                            }
                        }
                        // 述語直後の当為 べき/べし/べく は助動詞=かな(冪/可き の漢字化を減点。定数コメント参照)
                        if Self.multiClauseBekiReadingsID.contains(node.readingID), !node.isKanaIdentity,
                            prevNode.isDictionaryFormPredicate || prevNode.isInflectionDerived
                                || (prevNode.surface.last.map { Self.multiClauseDictionaryFormTailCharacters.contains($0) } ?? false) {
                            cost += Self.multiClauseBekiKanjiPenalty
                        }
                        // 文頭の かな助詞 と+し(としによる→と+し+による、定数コメント参照)
                        if prevNode.start == 0, prevNode.surfaceID == SID.と, prevNode.readingID == SID.と,
                            node.surfaceID == SID.し, node.readingID == SID.し {
                            cost += Self.multiClauseSentenceInitialToShiPenalty
                        }
                        // て/で 形の直後の 補助動詞 おく(しておきながら/やっておいて)は漢字 置/擱/於 を減点(定数コメント参照)
                        if !node.isKanaIdentity,
                            let head = node.surface.first,
                            surfaceEndsWithTeOrDeByNode[prevIdx],
                            // 辞書形の 置く も、て の直後と ないで の直後は同じ(しないでおく が しないで置く だった。活用派生の 置いて/置き しか
                            // 見ていなかった。3958)。格助詞の で の直後(両手で置く)は本動詞なので広げない
                            ((node.isInflectionDerived
                                || (node.isDictionaryFormPredicate
                                    && (prevNode.surface.endsWithLiteral("て") || prevNode.surface.endsWithLiteral("ないで"))))
                                && (Self.multiClauseOkuKanjiHeads.contains(head)
                                    // 起きなさい(〜て起きなさい は まれ。覚えて起きなさい。3812、ユーザ指摘)。寝て起きたら は触らない
                                    || (head == "起" && node.reading.endsWithLiteral("なさい")))
                                && Self.isOkuAuxiliaryReading(node.reading))
                                // おる 側は活用派生に限らず表記も限定しない(2877): 折り/檻/オリ が
                                // いずれも辞書にあり、派生でないノードとして立つ(乾燥して折り)。
                                // 読みの側を閉じた列挙にしてあるので、かな以外は一律に減点してよい
                                || Self.isOruAuxiliaryReading(node.reading) {
                            cost += Self.multiClauseOkuAuxiliaryKanjiPenalty
                        }
                        // て/で ごと 1 ノードになった 補助動詞 おる(ており→手織り。定数コメント参照)。
                        // 述語(活用派生・辞書形・サ変連用形 し)の直後なら補助動詞なのでかなが正書
                        if Self.multiClauseTeOruAuxiliaryReadingsID.contains(node.readingID),
                            !node.isKanaIdentity,
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate
                                || (prevNode.isKanaIdentity && prevNode.readingID == SID.し)
                                || (hasPredicateTail(prevNode.surfaceID, prevNode.surface)) {
                            cost += Self.multiClauseOkuAuxiliaryKanjiPenalty
                        }
                        // 述語直後の 1 字漢字も同じ(〜だとされています→〜だ賭されています。2879)
                        if prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate
                            || (hasPredicateTail(prevNode.surfaceID, prevNode.surface)),
                            Self.isParticleReadingKanjiWithoutNounSupport(
                                surface: node.surface, reading: node.reading, end: node.end, chars: chars
                            ) {
                            cost += Self.multiClauseParticleReadingKanjiAtClauseHeadPenalty
                        } else if isParticleHeadedRareVerb(node: node),
                            !Self.multiClauseCaseParticleSurfacesID.contains(prevNode.surfaceID) {
                            // 助詞頭の稀動詞は名詞直後も同じ(ぶどう樹とされています→ぶどう樹賭されています、
                            // カウンティに含まれる→カウンティ煮含まれる。2884、抜き取り検査)。格助詞の直後
                            // (野菜を煮含める)だけが正当な立ち位置
                            cost += Self.multiClauseParticleReadingKanjiAtClauseHeadPenalty
                        }
                        // 連体の の 直後の数詞 一(いち)は名詞になりにくい(定数コメント参照。2880)
                        if node.surfaceID == SID.一, node.readingID == SID.いち,
                            prevNode.surfaceID == SID.の, prevNode.readingID == SID.の {
                            let prevPrevIndex = backPointer[prevIdx]
                            let prevPrevTail: Character? = prevPrevIndex >= 0 ? nodes[prevPrevIndex].surface.last : nil
                            if !(prevPrevTail.map { Self.multiClauseNoIchiNumeralExemptPrevPrevTailCharacters.contains($0) } ?? false) {
                                cost += Self.multiClauseNoIchiNumeralPenalty
                            }
                        }
                        // 述語+と の直後の いった/いって は引用の 言った(定数コメント参照。2881)
                        // そうは言っても のように 係助詞 は を挟む形も同じ
                        if node.isInflectionDerived, node.surface.startsWithLiteral("言"), node.reading.startsWithLiteral("い"),
                            prevNode.isKanaIdentity, prevNode.readingID == SID.と || prevNode.readingID == SID.は {
                            let prevPrevIndex = backPointer[prevIdx]
                            if prevPrevIndex >= 0 {
                                let prevPrev = nodes[prevPrevIndex]
                                if prevPrev.isInflectionDerived || prevPrev.isDictionaryFormPredicate
                                    || (hasPredicateTail(prevPrev.surfaceID, prevPrev.surface))
                                    || Self.multiClauseQuotativeAdverbReadingsID.contains(prevPrev.readingID) {
                                    cost -= Self.multiClauseQuotativeIuAfterPredicateBonus
                                }
                            } else if prevNode.readingID == SID.と, prevNode.start == 0 {
                                // 文頭の と(前の文を確定してから といったのに と続けた形)も引用。と の前は確定済みの
                                // 述語と見なす(と言ったのに。ユーザ指定 3459)。は(はいった=入った)は対象外
                                cost -= Self.multiClauseQuotativeIuAfterPredicateBonus
                            }
                        }
                        // 人+と の直後の いった/いって は同行の 行った(友達と行った。2883、ユーザ指定)。
                        // 言った は 2 番手に残る(派生同士の同点を割る幅)
                        if node.isInflectionDerived, node.surface.startsWithLiteral("行"), node.reading.startsWithLiteral("い"),
                            prevNode.surfaceID == SID.と, prevNode.readingID == SID.と {
                            let prevPrevIndex = backPointer[prevIdx]
                            if prevPrevIndex >= 0 {
                                let prevPrev = nodes[prevPrevIndex]
                                if isPersonReferentNode(prevPrev, personNameKind: personNameKindByNodeKey[prevPrev.key], mode: systemCandidateMode) {
                                    cost -= Self.multiClauseQuotativeIuAfterPredicateBonus
                                }
                            }
                        }
                        // 文頭の助詞読み 1 字漢字(歯=は/都=と/煮=に)は、直後がかな助詞ノードのときだけ名詞用法
                        // (歯を磨く/歯が痛い)。それ以外の後続(ハイブリッド/東部/長野県)なら文頭の助詞だったと見て減点
                        // (定数コメント参照。2879 の文字判定を置き換え。2885)
                        if prevNode.start == 0, prevNode.surface.count == 1, !prevNode.isKanaIdentity,
                            containsKanji(prevNode.surface),
                            Self.multiClauseParticleReadingsForClauseHeadGuardID.contains(prevNode.readingID),
                            !(node.isKanaIdentity && Self.multiClauseParticleFollowerSurfacesID.contains(node.surfaceID)),
                            // 目的語で決まる動詞の表の 助詞なしの組(歯+磨く)は名詞用法(はみがいて が は磨いて だった。4238、ユーザ報告)
                            !(Self.multiClauseObjectVerbAdjacentBonusesByNoun[prevNode.surface]?.contains {
                                node.surface.hasPrefix($0.head) && objectVerbAdjacentBonusApplies(noun: prevNode, node, head: $0.head)
                            } ?? false) {
                            cost += Self.multiClauseParticleReadingKanjiAtClauseHeadPenalty
                        }
                        // 隣接ペアの表層接頭一致ボーナス(ほぼ+変わ。定数コメント参照。2887)
                        // (prev 表層で事前にまとめた表を引く。遷移ごとの全走査+split は 3038 で撤去)
                        if let prefixBonuses = Self.multiClauseBigramPrefixPairBonusesByPrevByID[prevNode.surfaceID] {
                            for entry in prefixBonuses where node.surface.hasPrefix(entry.prefix)
                                && (!entry.objectVerb || objectVerbAdjacentBonusApplies(noun: prevNode, node, head: entry.prefix)) {
                                cost -= entry.bonus
                            }
                        }
                        cost += Self.multiClauseNumeralHeadFollowerPenalty(prevSurface: prevNode.surface, nodeSurface: node.surface)
                        // 文語の形容動詞の連体形 たる(猛然たる。定数コメント参照。4213)
                        if node.readingID == Self.multiClauseTaruReadingID {
                            cost += Self.multiClauseTaruAdjectiveFollowerPenalty(prevSurface: prevNode.surface, nodeSurface: node.surface)
                        }
                        // 付属の語と同じ読みの名詞(時=じ/用=よう/詩=し。定数コメント参照。4215)
                        cost += multiClauseFunctionWordRivalCost(prev: prevNode, node: node, isSentenceEnd: node.end == n)
                        // 名詞直後の なんか/なんて は副助詞(保存なんかしてない。定数コメント参照。2888)
                        if nodeStartsWithNankaReading {
                            cost += multiClauseNankaAfterNounCost(prev: prevNode, node: node)
                        }
                        // 述語(辞書形/た形)直後の形式名詞 とき(去るときに。定数コメント参照。2887)
                        if node.reading.startsWithLiteral("とき"),
                            node.surface.startsWithLiteral("とき") || node.surface.startsWithLiteral("時"),
                            prevNode.isDictionaryFormPredicate
                                || (prevNode.isInflectionDerived && prevNode.surface.endsWithLiteral("た")) {
                            cost -= Self.multiClauseTokiAfterPredicateBonus
                        }
                        // 述語の連体修飾を受ける同音名詞の選好(と思う感性。定数コメント参照。2887)
                        if let preferred = Self.multiClausePrenominalVerbNounPreferencesByID[node.readingID],
                            node.surface == preferred,
                            prevNode.isDictionaryFormPredicate
                                || (prevNode.isInflectionDerived && prevNode.surface.endsWithLiteral("た")) {
                            cost -= Self.multiClausePrenominalVerbNounBonus
                        }
                        // 格助詞+いい を丸ごと飲む漢字語(廃位/配位)は体言の直後に立たない(定数コメント参照。2886)
                        if Self.multiClauseParticleIiSwallowingReadingsID.contains(node.readingID),
                            !node.isKanaIdentity, KanaKanjiConverter.isAllKanjiSurface(node.surface),
                            !prevNode.isKanaIdentity, !prevNode.isInflectionDerived, !prevNode.isDictionaryFormPredicate {
                            cost += Self.multiClauseParticleIiSwallowingPenalty
                        }
                        // 来た(curated)は は/を の直前に立たない(来たは/来たを は非文。北はオーストリア/北をチェコ。2885)
                        if prevNode.surfaceID == SID.来た, prevNode.readingID == SID.きた, prevNode.isCurated,
                            node.isKanaIdentity, node.surfaceID == SID.は || node.surfaceID == SID.を {
                            cost += Self.multiClauseKitaCuratedNonPredicatePenalty
                        }
                        // の+来た で文が終わることもない(その北/ベーズの北。連体の の来た は後続の名詞が要る。2885)。
                        // 直前は読みで見る(その が 其 に逃げて 其来た になる)
                        if node.surfaceID == SID.来た, node.readingID == SID.きた, node.isCurated, node.end == n,
                            prevNode.reading.endsWithLiteral("の") {
                            cost += Self.multiClauseKitaCuratedNonPredicatePenalty
                        }
                        // 名詞直後の かえって は 帰って(本国帰って/実家帰って = に を落とした口語。2880、ユーザ報告)。
                        // 却って の減点だけでは 買えって/飼えって/かな と同点になり 帰って が上がらない
                        if node.isInflectionDerived, node.surface.startsWithLiteral("帰"), node.reading.startsWithLiteral("かえ"),
                            !prevNode.isKanaIdentity, containsKanji(prevNode.surface),
                            !prevNode.isInflectionDerived, !prevNode.isDictionaryFormPredicate {
                            cost -= Self.multiClauseKaeruAfterNounBonus
                        }
                        // 名詞直後の副詞漢字(却って。定数コメント参照。2879)
                        if Self.multiClauseAdverbKanjiAfterNounSurfacesID.contains(node.surfaceID),
                            !prevNode.isKanaIdentity,
                            !prevNode.isInflectionDerived, !prevNode.isDictionaryFormPredicate {
                            cost += Self.multiClauseAdverbKanjiAfterNounPenalty
                        }
                        // 格助詞 に/と の直後の にる 系は 似る(定数コメント参照。2878)
                        if node.isInflectionDerived, node.surface.startsWithLiteral("似"),
                            prevNode.isKanaIdentity,
                            prevNode.readingID == SID.に || prevNode.readingID == SID.と {
                            cost -= Self.multiClauseResembleAfterParticleBonus
                        }
                        // 国名+籍(日本籍/米国籍/フランス籍)。LM に 国名→籍 が無いと 関野(せきの、姓)が 籍+の を飲み込み
                        // 日本関野/米国関野 になっていた(中国籍/韓国籍 は LM にあって正しい。ユーザ指定 3485)
                        // カタカナの語は国名のときだけ(国旗の読みがある区間)。ほかのカタカナの語の後ろは 席(定数コメント参照。4260)
                        if node.reading.isLiteral("せき"), node.surface.isLiteral("籍") || node.surface.isLiteral("席"), !prevNode.isKanaIdentity {
                            let isAfterKatakana = Self.isKatakanaString(prevNode.surface)
                            let isAfterCountryName = prevNode.surface.endsWithLiteral("国")
                                || (isAfterKatakana && countryNameSpanKeys.contains(prevNode.spanKey))
                                || Self.multiClauseNationalityPrefixSurfaces.contains(prevNode.surface)
                            if node.surface.isLiteral("籍"), isAfterCountryName {
                                cost -= Self.multiClauseNationalitySuffixBonus
                            } else if node.surface.isLiteral("席"), isAfterKatakana, !isAfterCountryName, prevNode.reading.count >= 2 {
                                cost -= Self.multiClauseSeatAfterKatakanaBonus
                            }
                        }
                        // て形の直後の 這う(冷やして這います)。〜ては+います/いません(強調・限定の は)が 146 差で負けていた
                        // (ユーザ報告 3840)。這う のほうを下げる。床を這います/赤ちゃんが這います は て形の後ろではないのでそのまま
                        // 読んで は 読ん+で に割れることがあるので、ん の後ろの で も て形と見る
                        if nodeIsCrawlVerbForm,
                            (prevNode.reading.count >= 2
                                && (prevNode.surface.endsWithLiteral("て") || prevNode.surface.endsWithLiteral("で")))
                                || (prevNode.surface.isLiteral("で") && node.start >= 2 && chars[node.start - 2] == "ん") {
                            cost += Self.multiClauseCrawlVerbAfterTeFormPenalty
                        }
                        // 人名の直後の でんか は 殿下(悠仁殿下/佳子殿下。ひさひとでんか が 悠仁電化 だった。ユーザ指定 3843)。
                        // 称号の後ろ(親王殿下/内親王殿下/妃殿下)は組の加点の表(next_word_bonuses.tsv)
                        if nodeIsImperialHighnessTitle, personNameKindByNodeKey[prevNode.key] != nil {
                            cost -= Self.multiClauseHonorificSamaAfterPersonNameBonus
                        }
                        // 動詞の辞書形の直後の まい は、打ち消しの推量・意志の助動詞(あるまいし/行くまい/するまい)。かなの まい を
                        // 上げる(うどんじゃあるまいし が ある毎し、いくまい が 行くマイ だった。毎/枚/舞 と僅差で負けていた。ユーザ指定 3851)
                        if nodeIsKanaNegativeConjectureMai,
                            prevNode.isDictionaryFormPredicate
                                || Self.multiClauseKanaVerbsBeforeNegativeConjectureMai.contains(prevNode.surface) {
                            // 前の語によって組の値段が大きく違う(ある→まい 4951、する→まい 8813)ので、加点に加えて上限も掛ける
                            // (にどとするまい が する毎、きっぷをかうまい が 下+うまい だった。3852)
                            cost = min(
                                cost - Self.multiClauseNegativeConjectureMaiAfterVerbBonus,
                                prevCost + Self.multiClauseNegativeConjectureMaiAfterVerbCost)
                        }
                        // て形の直後の 入る(やって入る/冷やして入る)。〜ては+いる(やってはいる。強調・限定の は)が普通なので 入る を
                        // 下げる(ユーザ指定 3841)。走って入る/並んで入る のように、入り方を言う動詞の後ろはそのまま
                        if nodeIsEnterVerbForm,
                            (prevNode.reading.count >= 2
                                && (prevNode.surface.endsWithLiteral("て") || prevNode.surface.endsWithLiteral("で"))
                                && !Self.multiClauseEnterMannerTeForms.contains(prevNode.surface))
                                || (prevNode.surface.isLiteral("で") && node.start >= 2 && chars[node.start - 2] == "ん"
                                    && !Self.multiClauseEnterMannerTeForms.contains(nodes[backPointer[prevIdx]].surface + "で")) {
                            cost += Self.multiClauseCrawlVerbAfterTeFormPenalty
                        }
                        // 受け身・尊敬の される が付かない サ変名詞(発酵/発効/発光 等。3483)。1 ノード(発酵される)でも、
                        // 名詞+され…(発酵+される)の 2 ノードでも減点する
                        // される は さ+れる の 2 ノードに割れることもあるので、名詞の直後の入力が され かで見る
                        if nodeIsNonPassivizableSuruForm
                            || (node.start + 1 < n && chars[node.start] == "さ" && chars[node.start + 1] == "れ"
                                && Self.nonPassivizableSuruNouns.contains(prevNode.surface)) {
                            cost += Self.multiClauseNonPassivizableSuruPenalty
                        }
                        // 逆に を の直後の にる 系は 煮る(野菜を煮て)。基底 seed を 似る 先頭にした(3460)ので対で持つ
                        if node.surface.startsWithLiteral("煮"), node.reading.startsWithLiteral("に"),
                            prevNode.isKanaIdentity, prevNode.readingID == SID.を {
                            cost -= Self.multiClauseSimmerAfterWoBonus
                        }
                        // 列挙の といった(定数コメント参照。2878)。直前が述語なら引用の と+言った なので触れない
                        // LM 未収録の稀語(遺句 等)は「述語でない prev」として抜け道になる(述語の
                        // 行く+と+言った より 遺句+といった が安くなる)ので、prev は LM 実在語
                        // またはカタカナ語(タルディーヴァ 等の固有名は LM 未収録でも正当)に限る
                        // 人を表す名詞(友達/彼/先生)や人名の直後は「〜と行った/言った」で列挙ではない(2883、ユーザ指定)
                        // 指示副詞の読み(そう/こう/どう/ああ)の漢字表層(相/総/双/請う 等)+と は、副詞+と(そうと言った/どうと)
                        // の乗っ取り。と の前では減点する(かれはそうといった→彼は相と言った。2889)
                        if node.surfaceID == SID.と, node.readingID == SID.と,
                            !prevNode.isKanaIdentity, !prevNode.isInflectionDerived,
                            Self.multiClauseQuotativeAdverbReadingsID.contains(prevNode.readingID), prevNode.readingID != SID.なん {
                            cost += Self.multiClauseDemonstrativeAdverbKanjiBeforeToPenalty
                        }
                        // 同じく指示副詞の漢字表層+終助詞クラスタ(かな/か/かも/よね…)。どうかな→同かな(同 4323 ≪ どう 4771 の
                        // Wikipedia 頻度)。銅かな(銅は?)のような実名詞+終助詞は成り立つので減点に留め、変種に残す(ユーザ報告 3068)
                        if node.isKanaIdentity,
                            Self.multiClauseFinalParticleReadingsID.contains(node.readingID)
                                || Self.multiClauseSentenceFinalKanaParticlesID.contains(node.readingID),
                            !prevNode.isKanaIdentity, !prevNode.isInflectionDerived,
                            Self.multiClauseQuotativeAdverbReadingsID.contains(prevNode.readingID), prevNode.readingID != SID.なん {
                            cost += Self.multiClauseDemonstrativeAdverbKanjiBeforeToPenalty
                        }
                        // 指示副詞(そう/こう/どう/ああ/なん)の直後も引用(そうと言った)。相(そう)のような同音の漢字表層に
                        // 逃げて列挙クランプを受けていた(かれはそうといった→彼は相といった。2889)
                        if Self.isEnumerationToIttaKanaNode(surface: node.surface, reading: node.reading),
                            !prevNode.isInflectionDerived, !prevNode.isDictionaryFormPredicate,
                            !Self.multiClauseQuotativeAdverbReadingsID.contains(prevNode.readingID),
                            !isPersonReferentNode(prevNode, personNameKind: personNameKindByNodeKey[prevNode.key], mode: systemCandidateMode),
                            unigramCosts[prevNode.surface] != nil || Self.isKatakanaString(prevNode.surface),
                            !(prevNode.surface.last.map { Self.multiClauseDictionaryFormTailCharacters.contains($0) } ?? false) {
                            cost = min(cost, prevCost + Self.multiClauseEnumerationToIttaKanaCost)
                        }
                        // 助詞 1 字が動詞の頭を食う分割(改札と+追って)より、同じ幅の 1 動詞(通って)を優先(定数コメント参照)
                        if node.isInflectionDerived,
                            prevNode.isKanaIdentity,
                            Self.multiClauseParticleSwallowedVerbHeadParticlesID.contains(prevNode.readingID),
                            let mergedStemCost = mergedVerbStemCostBySpan["\(prevNode.start)-\(node.end)"],
                            let splitStem = Self.stemHeadForBigramBorrow(of: node.surface) {
                            // 分割側の語幹が LM 未収録なら合体側が優位とみなす(Int.max との加算はしない)
                            if let splitStemCost = unigramCosts[splitStem] {
                                if mergedStemCost <= splitStemCost + Self.multiClauseParticleSwallowedVerbHeadStemMargin {
                                    cost += Self.multiClauseParticleSwallowedVerbHeadPenalty
                                }
                            } else {
                                cost += Self.multiClauseParticleSwallowedVerbHeadPenalty
                            }
                        }
                        // 形式名詞 ため の直後の する 活用かなクラスタ(定数コメント参照)。
                        if prevNode.readingID == SID.ため, node.isKanaIdentity,
                            node.readingID == SID.し
                                || Self.multiClauseSuruClusterKanaPrefixes.contains(where: { node.reading.hasPrefix($0) }) {
                            cost += Self.multiClauseTameSuruClusterPenalty
                        }
                        // 述語(活用派生)の直後の のだ/のに/ので… の位置に、学習・追加語彙の漢字名詞(野田)が curated の床で
                        // 入るのを止める(定義コメント参照。3687)。かいてない+のだ の連なりが本筋
                        // 前が活用派生でなくても、かなで終わる語(ない/た/て 等の付属語かな)の直後なら同じ(買い手+ない+野田 を防ぐ)
                        if node.isCurated, !node.isKanaIdentity, !node.isInflectionDerived,
                            Self.multiClausePredicateFollowingFunctionReadingsID.contains(node.readingID),
                            containsKanji(node.surface),
                            prevNode.isInflectionDerived
                                || (prevNode.surface.last?.unicodeScalars.first.map { (0x3041...0x309F).contains($0.value) } ?? false) {
                            cost += Self.multiClausePredicateFollowingCuratedNounPenalty
                        }
                        // 説明の の+終助詞のかなクラスタ(のよね/のね/のよ…。misc の curated 含む)は、裸の 1 字助詞(も/は/が…)の直後には
                        // 立たない。curated の床 1500 が bigram を見ないため、とうきょうのものよね が 東京+の+も+のよね に割れ、
                        // もの が 1 ノードにならず 物/者 の変種が消えていた(ユーザ報告 3617)
                        if node.isKanaIdentity, node.reading.count >= 2, node.reading.startsWithLiteral("の"),
                            Self.multiClauseFinalParticleReadingsID.contains(node.readingID)
                                || Self.multiClausePredicateFollowingFunctionReadingsID.contains(node.readingID),
                            prevNode.isKanaIdentity, prevNode.reading.count == 1,
                            Self.multiClauseSingleTopParticleTails.contains(prevNode.reading.first!) {
                            cost += Self.multiClauseNoClusterAfterBareParticlePenalty
                        }
                        // 丁寧の終止(なのです/ます/でした)の直後に、読み 1 字・漢字 1 字の語(具/愚/巣…)が助詞なしで続くのは非文。
                        // 文は終止で切れていて、続くなら終助詞・接続助詞(ね/よ/が/し。かな識別なので対象外)か句読点。
                        // なのですぐきづく が なのです+具+気づく に割れた(具 6828 < すぐ 8075 で、なので+すぐ より安かった。ユーザ報告 3630)
                        if !node.isKanaIdentity, node.reading.count == 1, node.surface.count == 1,
                            Self.isKanjiOnlyString(node.surface),
                            hasPoliteEnding(prevNode.surfaceID, prevNode.surface) {
                            cost += Self.multiClauseSingleKanjiAfterPoliteEndingPenalty
                        }
                        // curated の名詞(香信 等)の直後に助詞なしで する/される の付属部が続くのは、その語がサ変名詞でない限り
                        // 非文(定数コメント参照。3054)。かな識別・派生の curated と、pos サ変で登録された語(有する)は対象外
                        // 直後の切り方(された 1 ノード/さ+れ+た の断片)に依らず、残りの読み列で される/した… を見る
                        // 続くノードはかな(さ/された)でも漢字(下=した)でも対象(香信下 が変種に残った)
                        if prevNode.isCurated, !prevNode.isKanaIdentity, !prevNode.isInflectionDerived,
                            node.start < n,
                            !store.isSuruNoun(reading: prevNode.reading, candidate: prevNode.surface) {
                            if Self.readingStartsWithSuruCluster(Self.spanString(chars, node.start..<n)) {
                                cost += Self.multiClauseCuratedNonSuruBeforeSuruClusterPenalty
                            }
                        }
                        // 同じ読みにサ変名詞(申請)があるのに、サ変でない漢字名詞(神聖=形容動詞)の直後に する/すると のかなが
                        // 続く分割は非文(定数コメント参照。3707)。辞書語の名詞が対象(curated は上の規則、派生・かなは対象外)
                        if node.isKanaIdentity, !prevNode.isKanaIdentity, !prevNode.isInflectionDerived, !prevNode.isCurated,
                            containsKanji(prevNode.surface),
                            nodeReadingStartsWithSuruCluster,
                            !store.isSuruNoun(reading: prevNode.reading, candidate: prevNode.surface),
                            store.hasSuruNounCandidate(reading: prevNode.reading),
                            // 連接を明示して加点している組(当然+する)は口語として認めた形なので対象外
                            ConversionRuleTables.nextWordBonuses[prevNode.surface, node.surface] == nil {
                            cost += Self.multiClauseNonSuruSiblingBeforeSuruClusterPenalty
                        }
                        // 同じ区間が丸ごと 1 つの用言の活用形(話したい)なのに、サ変でない漢字名詞(花)の直後に する の付属部のかな
                        // (したい)が続く分割も非文(定数コメント参照。3768)。上の規則の「サ変の兄弟」が「同じ区間の活用形」に替わった形
                        if node.isKanaIdentity, !prevNode.isKanaIdentity, !prevNode.isInflectionDerived, !prevNode.isCurated,
                            containsKanji(prevNode.surface),
                            derivedKanjiSpanKeys.contains(prevNode.start * 1000 + node.end),
                            nodeReadingStartsWithSuruCluster,
                            !store.isSuruNoun(reading: prevNode.reading, candidate: prevNode.surface),
                            ConversionRuleTables.nextWordBonuses[prevNode.surface, node.surface] == nil {
                            cost += Self.multiClauseNonSuruNounBeforeSuruClusterOverDerivedPenalty
                        }
                        // サ変名詞+後(ご): 受諾後/終了後/確認後 は最も生産的な接尾で、語(ご) は 国名+語 以外では立たない。
                        // 後(ご) は床免除後も 語→EOS 2114 < 後→EOS 2716 の文末統計で 46 差負けていた(定数コメント参照。3054)
                        // ラテン文字の語の直後の がわ は 側(iOS側/Android側。あいおーえすがわのもんだい が iOSが倭の問題 だった。
                        // ラテン文字の語と 側 の連接は LM に無く、が+倭 に 850 負けていた。アプリ側/サーバー側 は出ている。3865、ユーザ指定)
                        if node.surface.isLiteral("側"), node.reading.isLiteral("がわ"),
                            !prevNode.surface.isEmpty,
                            prevNode.surface.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil) }) {
                            cost -= Self.multiClauseLatinWordSideSuffixBonus
                        }
                        // 日・週・月・年を指す語+か+同じ仲間の語(明日か明後日。定数コメント参照。3866、ユーザ指定)
                        // 頭固定の複製の か なら頭は確定、通常の か は最良の前ノードで見る。から も同じ(明日から明後日まで。3869)
                        if prevNode.isKanaIdentity,
                            prevNode.surfaceID == SID.か || (prevNode.end - prevNode.start == 2 && prevNode.surface.isLiteral("から")),
                            Self.multiClauseRelativeDayWords.contains(node.surface),
                            let headSurface = prevNode.boundHeadSurface ?? (backPointer[prevIdx] >= 0 ? nodes[backPointer[prevIdx]].surface : nil),
                            // 同じ語の繰り返しは対象外(きょうからきょうとにいく が 今日から今日とに行く になった)
                            headSurface != node.surface,
                            Self.multiClauseRelativeDayWords.contains(headSurface) {
                            cost -= Self.multiClauseRelativeDayAlternativeBonus
                        }
                        // 二(ふた)で終わる形、名詞の直後の ビン(どちらも定数コメント参照。4258)
                        if node.end - node.start == 2, !node.isKanaIdentity {
                            if node.end == n, node.surfaceID == SID.二, node.reading.isLiteral("ふた") {
                                cost += Self.multiClauseFutaNumeralAtEndPenalty
                            } else if node.surface.isLiteral("ビン"), let last = prevNode.surface.last,
                                containsKanjiOrKatakana(String(last)) || (prevNode.isKanaIdentity && prevNode.end - prevNode.start >= 3 && !"いなたの".contains(last)) {
                                cost += Self.multiClauseContainerBinAfterNounPenalty
                            }
                        }
                        // 文の途中の から の直後の 手(袖口から手を入れる。定数コメント参照。3875、ユーザ指定)
                        if node.end - node.start == 1, prevNode.end - prevNode.start == 2, prevNode.start > 0,
                            prevNode.isKanaIdentity, node.surface.isLiteral("手"), prevNode.surface.isLiteral("から") {
                            cost -= Self.multiClauseHandAfterMidSentenceKaraBonus
                        }
                        // た/だ で終わる活用した形の直後の、読み り の 1 字の漢字(李/利/吏…)を下げる(定数コメント参照。3880、ユーザ指定)
                        if node.end - node.start == 1, !node.isKanaIdentity, node.reading.isLiteral("り"),
                            prevNode.end - prevNode.start >= 2,
                            prevNode.surface.endsWithLiteral("た") || prevNode.surface.endsWithLiteral("だ"),
                            containsKanji(prevNode.surface) {
                            cost += Self.multiClauseSingleKanjiRiAfterPastFormPenalty
                        }
                        // 人数(1人/一人/ひとり/3人…)の直後の 板(定数コメント参照。3885、ユーザ指定)
                        if node.surface.isLiteral("板"), node.reading.isLiteral("いた"),
                            prevNode.surface.endsWithLiteral("人") || prevNode.reading.isLiteral("ひとり") || prevNode.reading.isLiteral("ふたり") {
                            cost += Self.multiClauseBoardAfterHeadcountPenalty
                        }
                        // サ変名詞+時(じ): 再建時/更新時/変更時 も 後(ご) と同じ生産的な接尾(ぜんかいのさいけんじ が 前回の+際+健二 だった。
                        // 再建+時 は途中まで 際+健二 より安いのに、文末の統計で負けていた。3870、ユーザ指定)
                        if node.end - node.start == 1, node.surface.isLiteral("時"), node.reading.isLiteral("じ"),
                            !prevNode.isKanaIdentity, !prevNode.isInflectionDerived, containsKanji(prevNode.surface),
                            store.isSuruNoun(reading: prevNode.reading, candidate: prevNode.surface) {
                            cost -= Self.multiClauseSuruNounJiSuffixBonus
                        }
                        if node.readingID == SID.ご, node.surface.isLiteral("後"),
                            !prevNode.isKanaIdentity, !prevNode.isInflectionDerived, containsKanji(prevNode.surface),
                            store.isSuruNoun(reading: prevNode.reading, candidate: prevNode.surface) {
                            cost -= Self.multiClauseSuruNounGoSuffixBonus
                        }
                        // 呼びかけ+あいさつ(部長お疲れ様です/先生ご苦労様)は人物の名詞を先に(定数コメント参照。4031)
                        if !prevNode.isKanaIdentity,
                            isPersonAddressByNode[prevIdx],
                            nodeIsGreetingHead {
                            cost -= Self.multiClauseAddressBeforeGreetingBonus
                        }
                        // 他人 を ひと と読ませる形は、文の途中では 人 の後ろへ(買ってくれた他人 が 2 番めに上がった。4039)
                        if node.surface.isLiteral("他人"), node.reading.isLiteral("ひと") {
                            cost += Self.multiClauseTaninAsHitoPenalty
                        }
                        // 回数を問う語+動詞(何回来たら/何度言ったら)。なんかいきたら が なんか+生きたら だった(何回 は なんか より
                        // 安いのに、後ろの 来たら へのつながりで負けた。4038、ユーザ指定)
                        // 読みが助詞の字で始まる動詞は除く(かおなんかいもみたい が 顔何回揉みたい になった。何回+も+見たい)
                        if isCountQuestionSurfaceByNode[prevIdx],
                            node.isInflectionDerived, containsKanji(node.surface),
                            let head = node.reading.first, !"もはがをにでとへやの".contains(head) {
                            cost -= Self.multiClauseVerbAfterCountQuestionBonus
                        }
                        // 連用形+に(目的)の直後は移動動詞(来る/行く 系)が来る(食べに来た/飲みに行く)。
                        // 前ノードが b5 の 連用形+に なら、移動動詞にボーナスを与え 北 等の名詞化を退ける。
                        if continuativeNiNodeKeys.contains(prevNode.key),
                            Self.isMotionVerbSurface(node.surface) {
                            cost -= Self.multiClauseContinuativeNiMotionVerbBonus
                        }
                        // 逆に、連用形+に(目的)の直後に状態の動詞(住む/居る/暮らす/済む)は続かない(3503)。
                        // とかいにすんでる が と+買いに+住んでる で、都会に住んでる(1 点差)に勝っていた(ユーザ指定)
                        if continuativeNiNodeKeys.contains(prevNode.key), node.isInflectionDerived,
                            Self.multiClauseContinuativeNiStatefulVerbPrefixes.contains(where: { node.surface.hasPrefix($0) }) {
                            cost += Self.multiClauseContinuativeNiStatefulVerbPenalty
                        }
                        // 形容詞(い で終わる活用派生・3 かな以上の追加語彙)の直後に活用派生の動詞は立たない(でかい+言え。3504)。
                        // 形容詞は名詞を修飾する(でかい家)。派生の形容詞・否定(〜い で終わる)と 連用形+に は対象外
                        if node.isInflectionDerived, !node.isKanaIdentity, node.surface.count >= 2,
                            !(node.reading.last.map { $0 == "い" } ?? false),
                            !continuativeNiNodeKeys.contains(node.key),
                            prevNode.surface.endsWithLiteral("い"),
                            prevNode.isInflectionDerived
                                || (prevNode.isCurated && prevNode.isKanaIdentity && prevNode.reading.count >= 3) {
                            cost += Self.multiClauseAdjectiveBeforeVerbPenalty
                        }
                        // より(は/も)+まし は比較の まし/マシ(定数コメント参照。2898)
                        // 直前の切り方(よりは 1 ノード/より+は)に依らず、読み列で より(は/も) を見る
                        if nodeReadingStartsWithMashi, node.start >= 2,
                            Self.multiClauseYoriMashiPrevReadingSuffixes.contains(where: { prefixReadingByStart[node.start].hasSuffix($0) }) {
                            if node.surface.startsWithLiteral("まし") || node.surface.startsWithLiteral("マシ") {
                                cost -= Self.multiClauseYoriMashiBonus
                            } else if let head = node.surface.first, containsKanji(String(head)) {
                                cost += Self.multiClauseYoriMashiKanjiPenalty
                            }
                        }
                        // 述語直後の よう→用 は名詞接尾の誤用(追加しておく用。定数コメント参照。2910)
                        if node.readingID == SID.よう, node.surfaceID == SID.用,
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate {
                            cost += Self.multiClauseYouAfterPredicatePenalty
                        }
                        // 意志形+と+思う(定数コメント参照。2973)
                        if Self.isVolitionalBeforeOmou(node: node, chars: chars, n: n) {
                            cost -= Self.multiClauseVolitionalBeforeOmouBonus
                        }
                        // 格助詞+終助詞かな+内容語 は正しい語の割れ残り(定数コメント参照。2923)
                        if prevNode.isKanaIdentity,
                            Self.multiClauseFinalKanaParticlesBeforeContentWordID.contains(prevNode.readingID),
                            prevNode.start >= 1,
                            Self.multiClauseCaseParticleSurfaces.contains(
                                where: { prefixReadingByStart[prevNode.start].hasSuffix($0) }),
                            !node.isKanaIdentity {
                            cost += Self.multiClauseFinalParticleBeforeContentWordPenalty
                        }
                        // 漢字の名詞の直後の 話(はなし)+で は は+無し+で の取り違え(定数コメント参照。3955)
                        // 指示語(それ/これ)と敬称(さん/くん)の直後も同じ(それはなしで が それ話で、さとうさんはなしで が 佐藤さん話で だった。3956)
                        // で+き(話できる)は助詞の で ではないので外す
                        if node.end < n, chars[node.end] == "で", !(node.end + 1 < n && chars[node.end + 1] == "き"),
                            node.surface.isLiteral("話") || node.surface.isLiteral("話し"), node.reading.isLiteral("はなし"),
                            (!prevNode.isKanaIdentity && !prevNode.isInflectionDerived && !prevNode.isDictionaryFormPredicate
                                && Self.isAllKanjiSurface(prevNode.surface))
                                || Self.multiClauseNounLikeKanaSurfacesBeforeHanashi.contains(prevNode.surface) {
                            cost += Self.multiClauseHanashiDirectlyAfterNounPenalty
                        }
                        // 述語(動詞・形容詞の活用形)の直後の けん は 件 で、県 ではない(定数コメント参照。3961)
                        if node.surface.isLiteral("県"), node.reading.isLiteral("けん"),
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate
                                || (!Self.isAllKanjiSurface(prevNode.surface) && prevNode.reading.count >= 2
                                    && Self.multiClausePredicateEndingsBeforeKen.contains(where: { prevNode.reading.hasSuffix($0) })) {
                            cost += Self.multiClausePrefectureAfterPredicatePenalty
                        }
                        // 終助詞 かも+漢字の内容語 は語の切り違い(衣+かも+全部。定数コメント参照。3954)
                        if prevNode.isKanaIdentity, prevNode.readingID == Self.multiClauseKamoReadingID,
                            !node.isKanaIdentity, containsKanji(node.surface),
                            !Self.multiClauseKamoFollowerReadingPrefixes.contains(where: { node.reading.hasPrefix($0) }) {
                            cost += Self.multiClauseKamoBeforeContentWordPenalty
                        }
                        // 文頭の だ+漢字名詞 は非文(定数コメント参照。2910)
                        if prevNode.start == 0, prevNode.surfaceID == SID.だ, prevNode.readingID == SID.だ,
                            !node.isInflectionDerived, !node.isKanaIdentity, containsKanji(node.surface) {
                            cost += Self.multiClauseClauseInitialDaBeforeNounPenalty
                        }
                        // 形容詞 て形+形容詞(定数コメント参照。2910)
                        if prevNode.isInflectionDerived, prevNode.surface.endsWithLiteral("くて"), prevNode.reading.endsWithLiteral("くて"),
                            node.isDictionaryFormPredicate, node.surface.endsWithLiteral("い"), !node.isKanaIdentity {
                            cost -= Self.multiClauseAdjectiveAfterKuteBonus
                        }
                        // 終助詞 ろー(すごいだろー)は入力の末尾だけ述語の直後の 1200 に(定数コメント参照。3674)
                        if node.readingID == Self.multiClauseRoLongReadingID, node.isKanaIdentity, node.end == n,
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate || prevNode.surfaceID == SID.だ {
                            cost = min(cost, prevCost + Self.multiClauseFinalParticleAfterPredicateCost)
                        }
                        // 文末の長音 ー は述語の引き伸ばし(送りましたー。定数コメント参照。2898)
                        if node.surfaceID == SID.ー, node.readingID == SID.ー, node.end == n,
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate
                                || (prevNode.surface.last.map { Self.multiClauseTrailingProlongationPredicateTails.contains($0) } ?? false)
                                || (prevNode.isKanaIdentity && Self.multiClauseTrailingProlongationParticleSurfaces.contains(prevNode.surface)) {
                            cost = min(cost, prevCost + Self.multiClauseTrailingProlongationAfterPredicateCost)
                        }
                        // 語尾を伸ばす ー(まったくー/ありがとー/お疲れー/楽しみー。定数コメント参照。4270)。ー を重ねた形(まったくーー)は
                        // 2 つめからを前の ー に続ける
                        if node.surfaceID == SID.ー, node.readingID == SID.ー, node.start >= trailingLongVowelRunStart {
                            if node.start == trailingLongVowelRunStart, trailingProlongationWordNodeKeys.contains(prevNode.key) {
                                cost = min(cost, prevCost + Self.multiClauseTrailingProlongationAfterPredicateCost)
                            } else if node.start > trailingLongVowelRunStart, prevNode.surfaceID == SID.ー, prevNode.readingID == SID.ー {
                                cost = min(cost, prevCost + Self.multiClauseTrailingProlongationRepeatCost)
                            }
                        }
                        // 名詞の直後の 並べる や(定数コメント参照。4270)
                        if node.isKanaIdentity, node.surfaceID == SID.や,
                            prevNode.isDictWord, !prevNode.isKanaIdentity, !prevNode.isInflectionDerived, !prevNode.isDictionaryFormPredicate,
                            prevNode.end - prevNode.start >= 2, unigramCostByID[prevNode.surfaceID] != nil {
                            cost = min(cost, prevCost + Self.multiClauseListingYaAfterNounCostCeiling)
                        }
                        // 地名+や+地名(本州や九州。定数コメント参照。4270)
                        if prevNode.surfaceID == SID.や, prevNode.isKanaIdentity, !node.isKanaIdentity, previousOfPrev >= 0,
                            placeNameKindByNodeKey[node.key] != nil, placeNameKindByNodeKey[nodes[previousOfPrev].key] != nil {
                            cost -= Self.multiClausePlaceNameAfterListingYaBonus
                        }
                        // 1 字のまれな姓+姓(尹+古谷。定数コメント参照。4270)
                        if nodePersonNameKind == "姓", !node.isCurated, !node.isKanaIdentity, prevNode.end - prevNode.start <= 2,
                            prevNode.surface.count == 1, !prevNode.isCurated, personNameKindByNodeKey[prevNode.key] == "姓",
                            (prevNode.wordCost ?? 0) >= Self.multiClauseRareSingleKanjiSurnameWordCostFloor {
                            cost += Self.multiClauseSurnameAfterRareSingleKanjiSurnamePenalty
                        }
                        // 形容動詞の語幹+すぎ(バカ過ぎ/バカすぎ。定数コメント参照。4270)
                        if node.readingID == SID.すぎ, node.isKanaIdentity || node.surface.isLiteral("過ぎ"),
                            prevNode.isDictWord, !prevNode.isInflectionDerived, prevNode.end - prevNode.start >= 2,
                            (store.wordLMBigramCost(prev: prevNode.surface, cur: "な") ?? Int.max) <= Self.multiClauseNaAdjectiveBigramThreshold {
                            cost -= Self.multiClauseSugiAfterNaAdjectiveStemBonus
                        }
                        // 地名でない語の直後の 杉(バカ杉/アホ杉/きれい杉。定数コメント参照。4270)
                        if node.surface.isLiteral("杉"), node.readingID == SID.すぎ, prevNode.isDictWord, prevNode.end - prevNode.start >= 2,
                            placeNameKindByNodeKey[prevNode.key] == nil {
                            cost += Self.multiClauseSugiTreeAfterNonPlaceWordPenalty
                        }
                        // 動詞の命令形・仮定形の直後の なんだろう/なんです(言えなんだろう。定数コメント参照。4270)
                        if node.isCurated, prevNode.isInflectionDerived, node.end - node.start >= 4,
                            Self.multiClauseNanCopulaReadingsID.contains(node.readingID),
                            let prevLast = prevNode.reading.last, Self.multiClauseERowKana.contains(prevLast) {
                            cost += Self.multiClauseNanCopulaAfterERowVerbFormPenalty
                        }
                        // 形容動詞の語幹の直後の なの…/なん…/です(妥当なのです。定数コメント参照。4271)
                        if node.isKanaIdentity, Self.multiClauseCopulaAfterNaAdjectiveStemReadingsID.contains(node.readingID),
                            prevNode.isDictWord, !prevNode.isKanaIdentity, !prevNode.isInflectionDerived, prevNode.end - prevNode.start >= 3,
                            isNaAdjectiveStemSurface(prevNode.surfaceID, prevNode.surface) {
                            cost -= Self.multiClauseCopulaAfterNaAdjectiveStemBonus
                        }
                        // 連体修飾の直後の 安打/編んだ/あんだ/アンデス は 案+だ/です(どんな案だ。定数コメント参照。4271)
                        if prevNode.start >= 0, node.reading.isLiteral("あんだ") || node.reading.isLiteral("あんです"),
                            Self.multiClauseAdnominalBeforeProposalSurfaces.contains(prevNode.surface)
                                || (prevNode.surface.last == "い" && (prevNode.isDictionaryFormPredicate || prevNode.surface.isLiteral("いい"))) {
                            cost += Self.multiClauseProposalHomophoneAfterAdnominalPenalty
                        }
                        // 手前から す まで届く辞書形の動詞があるときの、登録語の すべき…(手鼻+すべきだ。定数コメント参照。4271)
                        if !suVerbEarliestStartByEnd.isEmpty, node.isKanaIdentity, node.reading.startsWithLiteral("すべき"),
                            let verbStart = suVerbEarliestStartByEnd[node.start + 1], verbStart <= prevNode.start {
                            cost += Self.multiClauseSubekiAfterSuVerbStemPenalty
                        }
                        // よく使う名詞+って の名詞に食い込む、登録語の て形(思慮+打って=資料って。定数コメント参照。4271)
                        if !topicTteNounEarliestStartByEnd.isEmpty, node.isCurated, node.end - node.start >= 3, node.reading.endsWithLiteral("って"),
                            let nounStart = topicTteNounEarliestStartByEnd[node.end - 2], nounStart <= prevNode.start,
                            (prevNode.isDictWord && !prevNode.isKanaIdentity && !prevNode.isInflectionDerived)
                                || (prevNode.isKanaIdentity && nounStart < prevNode.start
                                    && (prevNode.surfaceID == SID.の || prevNode.surfaceID == SID.と)) {
                            cost += Self.multiClauseCuratedTeFormCuttingTopicNounPenalty
                        }
                        // の で始まる 3 かなの断片で、頭の の の後ろが 1 かなの語(の+祖+と、の+は+な。定数コメント参照。4270)
                        if particleLedFragment, prevNode.start == 0, prevNode.end == 1, prevNode.surfaceID == particleLedFragmentLeadID,
                            prevNode.isKanaIdentity,
                            node.end < n,
                            !(node.isKanaIdentity && Self.multiClauseParticleLedFragmentSecondParticlesID.contains(node.surfaceID)) {
                            cost += Self.multiClauseParticleLedFragmentOtherSplitPenalty
                        }
                        // 文の頭(か、は/って の直後)の いつ+つ で始まる動詞(定数コメント参照。4269)
                        if !interrogativeItsuNumeralStarts.isEmpty, prevNode.surfaceID == SID.いつ, prevNode.isKanaIdentity,
                            interrogativeItsuNumeralStarts.contains(prevNode.start),
                            node.isInflectionDerived || node.isDictionaryFormPredicate, !node.isKanaIdentity, node.reading.first == "つ",
                            prevNode.start == 0 || (previousOfPrev >= 0 && nodes[previousOfPrev].isKanaIdentity
                                && (nodes[previousOfPrev].surfaceID == SID.は || nodes[previousOfPrev].surfaceID == SID.って)) {
                            cost -= Self.multiClauseInterrogativeItsuBeforeTsuVerbBonus
                        }
                        // 時の名詞の直後の動詞・形容詞(朝飲む。定数コメント参照。4269)
                        if node.isDictionaryFormPredicate || node.isInflectionDerived, !node.isKanaIdentity,
                            prevNode.end - prevNode.start >= 2,
                            Self.multiClauseTimeNounSurfacesBeforeVerbID.contains(prevNode.surfaceID) {
                            cost -= Self.multiClauseVerbAfterTimeNounBonus
                        }
                        // べき+と の後ろの 1 字の語(返すべきと地。定数コメント参照。4269)
                        if node.end - node.start == 1, !node.isKanaIdentity, prevNode.surfaceID == SID.と, prevNode.isKanaIdentity,
                            previousOfPrev >= 0, nodes[previousOfPrev].isKanaIdentity,
                            Self.multiClauseBekiReadingsID.contains(nodes[previousOfPrev].readingID) {
                            cost += Self.multiClauseSingleKanaWordAfterBekiToPenalty
                        }
                        // 名詞+並べる や の後ろに助詞は続かない。同じ区間に 名詞+屋 の語が立つならそちら(定数コメント参照。4269)
                        if !shopWordHeadNodeKeys.isEmpty, prevNode.surfaceID == SID.や, prevNode.isKanaIdentity, node.isKanaIdentity,
                            previousOfPrev >= 0, nodes[previousOfPrev].end == prevNode.start,
                            shopWordHeadNodeKeys.contains(nodes[previousOfPrev].key),
                            Self.multiClauseCaseParticleSurfacesID.contains(node.surfaceID) || node.surfaceID == SID.の {
                            cost += Self.multiClauseListingYaWithoutFollowingNounPenalty
                        }
                        // 形容動詞+だ と同じ読みの名詞(ラクダ)+終助詞 は 楽だ+終助詞 の方(定数コメント参照。3727)
                        if !naAdjectiveCopulaHomophoneNodeKeys.isEmpty, node.isKanaIdentity,
                            naAdjectiveCopulaHomophoneNodeKeys.contains(prevNode.key),
                            Self.multiClauseNaAdjectiveCopulaHomophoneFollowers.contains(node.reading) {
                            cost += Self.multiClauseNaAdjectiveCopulaHomophoneNounPenalty
                        }
                        // 連用形+副助詞(呼びさえ)は直後の する系(すれば/しない)で加点、それ以外は減点(定数コメント参照。2894)
                        if continuativeFocusNodeKeys.contains(prevNode.key) {
                            if Self.isSuruFormKanaSurface(node.surface, reading: node.reading) {
                                cost -= Self.multiClauseContinuativeFocusBeforeSuruBonus
                            } else {
                                cost += Self.multiClauseContinuativeFocusWithoutSuruPenalty
                            }
                        }
                        // のだ縮約の準体助詞 ん(定数コメント参照)。述語(活用派生)の直後に限る。
                        // 数詞+助数詞の語(2歩/3本)は活用の印を借りているだけで述語ではない(つぎはにほんだ が 次は2歩んだ。4271)
                        if node.readingID == SID.ん, node.surfaceID == SID.ん, prevNode.isInflectionDerived,
                            !Self.isNumericCompoundSurface(prevNode.surface) {
                            cost -= Self.multiClauseNominalizerNContractionBonus
                        }
                        // のだ縮約の継続(ん の直後の だ 始まりかな: だ/だが/だけど。定数コメント参照)。
                        // 単独 ん ノードは語頭禁止の免除条件により述語直後にしか生き残らない
                        if prevNode.surfaceID == SID.ん, prevNode.readingID == SID.ん,
                            node.isKanaIdentity,
                            node.reading.first == "だ"
                                || Self.multiClauseNominalizerNFinalParticlesID.contains(node.readingID) {
                            cost -= Self.multiClauseNominalizerNDaContinuationBonus
                        }
                        // かな て(接続助詞・補助動詞)は連用形接続(定数コメント参照)。
                        if node.reading.first == "て", node.isKanaIdentity,
                            !node.isInflectionDerived,
                            !prevNode.isInflectionDerived,
                            !prevNode.isDictionaryFormPredicate,
                            let derivedForExtendedSpan =
                                inflectedSurfacesBySpan["\(prevNode.start)-\(prevNode.end + 1)"],
                            containsKanji(prevNode.surface),
                            !derivedForExtendedSpan.contains(prevNode.surface + "て") {
                            cost += Self.multiClauseKanaTeAfterNonPredicatePenalty
                        }
                        // のだ縮約の ん の直後は、コピュラか終助詞のかな(だ/です/よ/ね/や)しか来ない
                        // (定数コメント参照。2870)。漢字が来るのは分割の産物
                        if prevNode.surfaceID == SID.ん, prevNode.readingID == SID.ん,
                            containsKanji(node.surface) {
                            cost += Self.multiClauseKanjiAfterNominalizerNPenalty
                        }
                        // 裸のかな う(意志・推量の助動詞)は述語の未然形にしか付かない(定数コメント参照。2870)
                        if node.readingID == SID.う, node.surfaceID == SID.う,
                            !prevNode.isInflectionDerived,
                            !prevNode.isDictionaryFormPredicate,
                            !(hasPredicateTail(prevNode.surfaceID, prevNode.surface)) {
                            cost += Self.multiClauseBareVolitionalUAfterNonPredicatePenalty
                        }
                        // 複合動詞の前部要素(連用形)+動詞(定数コメント参照)。取り/撮り忘れている を
                        // 鳥忘れている に勝たせる。
                        if compoundVerbContinuativeNodeKeys.contains(prevNode.key),
                            node.isInflectionDerived || node.isDictionaryFormPredicate
                                || Self.multiClauseCompoundVerbTailContinuativeNounSurfaces.contains(node.surface) {
                            // 複合動詞にならない後ろの動詞(取り+買ってきた。鳥買ってきた が正しい。3817)は加点せず減点する
                            if let head = node.surface.first, Self.multiClauseNonCompoundingVerbHeads.contains(head) {
                                cost += Self.multiClauseCompoundVerbContinuativeBonus
                            } else {
                                cost -= Self.multiClauseCompoundVerbContinuativeBonus
                            }
                        }
                        // 格助詞 に 直後のカ変(来る)活用は移動の到着点用法で最頻(職場に来て/こっちに来た)。
                        // 同読みの一段 着る はを格が普通(服を着て)なので、に 直後に限り来る側を押し上げる。
                        // カ変明示供給ノード(kuru map 一致)に限定し、来手 等の辞書同音や 行/言(いって)には
                        // 触れない。上に着て(重ね着)は稀用法として許容する。連用形+に(飲みに)の直後にも
                        // 等しく与え、のみ+に+来た が 飲みに+来た を新ボーナス差で逆転しないようにする。
                        if (prevNode.surfaceID == SID.に && prevNode.readingID == SID.に)
                            || continuativeNiNodeKeys.contains(prevNode.key),
                            node.isInflectionDerived,
                            Self.multiClauseKuruFormSurfacesByID[node.readingID] == node.surface {
                            cost -= Self.multiClauseNiKuruArrivalBonus
                        }
                        // 同音異義 あう の出し分け(best-effort): 現ノードが あう活用(会う/合う)で
                        // 直前が「に」なら、その前の名詞の人物性で優先を決める。人物→会う、
                        // それ以外→合う。非優先側の表層に減点(前の名詞は backPointer で辿る)。
                        if let auKanji = Self.auVerbLeadingKanji(of: node.surface),
                            Self.multiClauseAuVerbReadingsID.contains(node.readingID),
                            prevNode.readingID == SID.に || prevNode.readingID == SID.が {
                            let nounIsPerson: Bool
                            if backPointer[prevIdx] >= 0 {
                                nounIsPerson = Self.isPersonLikeNounSurface(nodes[backPointer[prevIdx]].surface)
                            } else {
                                nounIsPerson = false
                            }
                            // 人物なら 合(=非会)に減点、非人物なら 会 に減点。
                            if nounIsPerson, auKanji == "合" {
                                cost += Self.multiClauseAuPersonMismatchPenalty
                            } else if !nounIsPerson, auKanji == "会" {
                                cost += Self.multiClauseAuPersonMismatchPenalty
                            }
                        }
                        // 亡くす/亡くなる は人物(父を亡くした)。を/が の前が人物でなければ 無くした/なくした(財布を亡くした 対策。3716)
                        // 連用形 亡くし は LM トークン(辞書語扱い)なので派生に限らない
                        if node.surface.startsWithLiteral("亡く"), node.surface != node.reading,
                            prevNode.readingID == SID.を || prevNode.readingID == SID.が,
                            backPointer[prevIdx] >= 0,
                            !Self.isPersonLikeNounSurface(nodes[backPointer[prevIdx]].surface) {
                            cost += Self.multiClauseAuPersonMismatchPenalty
                        }
                        // も+動詞 と読めるカタカナ語(モデル=も+出る)の直後の長音の終助詞(よー/ねー/なー)。読みの る で述語扱いの
                        // クランプが効き、もでるよー が モデルよー になっていた(定数コメント参照。3722)
                        if isMoVerbLookalikeKatakanaByNode[prevIdx],
                            node.isKanaIdentity, Self.multiClauseLongFinalParticleReadings.contains(node.reading) {
                            cost += Self.multiClauseMoVerbLookalikeBeforeLongFinalPenalty
                        }
                        // かな あった の同点割り(3715)は 人物+に/と+あった では返す(友達に会った を保つ)。
                        // 非人物(そこにあった/問題があった)と名詞直後(設定あった)はかなが先
                        if node.isKanaIdentity, Self.multiClauseExistentialAttaReadingsID.contains(node.readingID),
                            prevNode.readingID == SID.に || prevNode.readingID == SID.と,
                            backPointer[prevIdx] >= 0,
                            Self.isPersonLikeNounSurface(nodes[backPointer[prevIdx]].surface) {
                            cost += Self.multiClauseKanaAttaTieBreakBonus + 100
                        }
                        // 敬称 さん/さま は数字の後以外では 山/三/桟 等の漢字接尾にならない。
                        // 名前+さん(かな敬称)を優先するため漢字表層に減点(数字直後は免除)。
                        // 例外: 地域接尾(県/道/府/都 等)直後の 産 は産地表記(愛知県産)なので
                        // 減点せず、逆に かな敬称(愛知県さん)より優先するボーナスを与える(2410)。
                        if Self.multiClauseHonorificSuffixReadingsID.contains(node.readingID),
                            containsKanji(node.surface),
                            !Self.isNumericContextForHonorific(prevSurface: prevNode.surface, prevReading: prevNode.reading) {
                            // 手で補った地名(references/place_names_add.json。ピュイ)+さん も人名ではない(ぴゅいさん が ピュイさん だった。
                            // 4265、ユーザ報告)。地名の表の語すべてに広げると、表にふつうの語(北側/地蔵/昭和/鍛冶屋)も入っていて
                            // きたがわさん が 北側産、しょうわさんねん が 昭和産年 になった(全網で 11 件の退行)
                            // 姓・名でもある語(根路銘)は さん のまま。カタカナの地名(ボルドー/ブルゴーニュ)も同じ扱いにする(4266)
                            let prevPlaceKind = placeNameKindByNodeKey[prevNode.key]
                            // 産地として言う地名(新潟/青森。Rules/produce_origin_places.tsv)は、姓・名でもある語でも 産 を先にする(4267)
                            let prevIsPlaceNotPerson = ((prevPlaceKind == Self.registeredPlaceNameKind
                                || (prevPlaceKind != nil && prevNode.surface.count >= 2 && Self.isKatakanaString(prevNode.surface)))
                                && personNameKindByNodeKey[prevNode.key] != "姓" && personNameKindByNodeKey[prevNode.key] != "名")
                                || Self.isProduceOriginPlace(reading: prevNode.reading, surface: prevNode.surface)
                            if node.surfaceID == SID.産,
                                prevIsPlaceNotPerson || Self.isRegionalProduceContext(
                                    prevSurface: prevNode.surface,
                                    prevPersonNameKind: personNameKindByNodeKey[prevNode.key]
                                ) {
                                cost -= Self.multiClauseRegionalProduceBonus
                                // 国名(国旗が立つ区間)+さん は人名ではない。スペイン→さん 3551 が 産(backoff)に 3000 の加点でも
                                // 勝っていた(フランス産 は bigram 実績で勝つ。ユーザ報告 3537)
                                if countryNameSpanKeys.contains(prevNode.spanKey) || prevIsPlaceNotPerson {
                                    cost -= Self.multiClauseCountryProduceExtraBonus
                                }
                            } else if node.surfaceID == SID.様,
                                personNameKindByNodeKey[prevNode.key] != nil,
                                !Self.multiClauseKanaSamaGivenNameKeys.contains(prevNode.reading + "\t" + prevNode.surface) {
                                // 人名+様(定数コメント参照。3187)
                                cost -= Self.multiClauseHonorificSamaAfterPersonNameBonus
                            } else {
                                cost += Self.multiClauseHonorificKanjiPenalty
                            }
                        }
                        // 地域接尾(県/道/府/都/市 等)直後の 人(じん) は住人表記(京都人/大阪人)。
                        // 人(にん/じん) は読み跨ぎ借用の遮断で unigram+床評価になり、同音の
                        // 陣/尽/腎 等に負けるため、産 と同じボーナスで是正する(2434)
                        if node.readingID == SID.じん, node.surfaceID == SID.人,
                            let prevLastForJin = prevNode.surface.last,
                            KanaKanjiConverter.regionalSuffixCharactersBeforeSan.contains(prevLastForJin) {
                            cost -= Self.multiClauseRegionalProduceBonus
                        }
                        // 国名+の+じん は酒の ジン(フランスのジン/イギリスのジン)。の→陣 4838 が の→ジン 6360 に勝ち
                        // フランスの陣 が先頭だった(3723、ユーザ報告)。大坂の陣/夏の陣 は国名でないので従来どおり
                        if node.readingID == SID.じん, node.surface.isLiteral("ジン"),
                            prevNode.surfaceID == SID.の,
                            countryNameSpanEnds.contains(prevNode.start) {
                            cost -= Self.multiClauseCountryNoGinBonus
                        }
                        // 述語(活用派生/辞書形)直後の かち は「〜する価値ない」等の形式名詞的
                        // 用法が主。短span床の僅差(価値7191 vs 勝6795)で 勝/勝ち に負けるため
                        // 価値 にボーナス(行く価値ないね 対策。2434)
                        // 連体の の 直後の いち は 位置 が主(定数コメント参照。2525)
                        if node.readingID == SID.いち, node.surfaceID == SID.位置,
                            prevNode.surfaceID == SID.の {
                            cost -= Self.multiClauseNoIchiPositionBonus
                        }
                        if node.readingID == SID.かち, node.surfaceID == SID.価値,
                            prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate {
                            cost -= Self.multiClausePredicateKachiValueBonus
                        }
                        // 文末の終助詞1字が裸の格助詞の直後(のにな/からな/までな)は正当な言い回し。
                        // bigram 未観測だと素通り相当まで落ち、人名カタカナ(の+ニナ=7989)に負ける
                        // (2かげつたっていないのにな→…のニナ。ユーザ報告 2873)。述語直後の
                        // 終助詞クラスタと同じ文法クランプを当てる
                        if node.end == n, node.isKanaIdentity, node.reading.count == 1,
                            Self.multiClauseSentenceFinalKanaParticlesID.contains(node.readingID),
                            prevNode.isKanaIdentity,
                            Self.multiClauseCaseParticleSurfacesID.contains(prevNode.surfaceID) {
                            cost = min(cost, prevCost + Self.multiClauseFinalParticleAfterPredicateCost)
                        }
                        // 連体の の+は+文末の な(定数コメント参照。3784)。上の底上げ(1200)の後に置く。の+は と 1 語の のは の両方
                        // の の前が用言(言ったのはな/行くのはな)のときは の が準体助詞なので対象外
                        if node.isKanaIdentity, node.end == n, node.end - node.start == 1, node.surface.isLiteral("な"), prevNode.isKanaIdentity {
                            var noHeadIndex = -2
                            if prevNode.surface.isLiteral("のは") {
                                noHeadIndex = backPointer[prevIdx]
                            } else if prevNode.surfaceID == SID.は, backPointer[prevIdx] >= 0,
                                nodes[backPointer[prevIdx]].isKanaIdentity, nodes[backPointer[prevIdx]].surfaceID == SID.の {
                                noHeadIndex = backPointer[backPointer[prevIdx]]
                            }
                            if noHeadIndex >= 0, !nodes[noHeadIndex].isInflectionDerived, !nodes[noHeadIndex].isDictionaryFormPredicate,
                                !nodes[noHeadIndex].isKanaIdentity {
                                cost += Self.multiClauseNoWaSentenceFinalNaPenalty
                            }
                        }
                        // 文末の終助詞「な」直前が非述語(地名/名詞)なら減点(三田な を避け 見た+な を優先)。
                        // 助詞(から/まで 等)直後の な は正当(遅いからな)なので免除する。
                        if node.end == n,
                            node.readingID == SID.な,
                            node.surfaceID == SID.な,
                            !Self.isPredicateLikePrevForConditional(prevNode),
                            !Self.multiClauseCaseParticleSurfacesID.contains(prevNode.surfaceID),
                            // 接続助詞(けど/し/のに…)直後も正当(だけどな。定数コメント参照。3555)
                            !(prevNode.isKanaIdentity
                                && Self.multiClauseConjunctiveParticlesBeforeFinalNaID.contains(prevNode.surfaceID)),
                            // カタカナ語+な の言いさし(フランスな…)は許す(2823)
                            !(prevNode.surface.count >= 2 && Self.isKatakanaString(prevNode.surface)),
                            // 形容動詞語幹+な の言いさし(かなりいい加減な…/地味な…)は連体形で正当。語幹かは そう/さ と同じく
                            // prev→な の実績で見る(いい加減→な 269。三田→な は観測なし)。減点で かなりいいかげんな が全かなだった(3747、ユーザ報告)
                            // 同じ読みの seed の表記のどれかに実績があればその読みの語幹とみなす(肝腎 は →な が LM に無く、肝心 だけ
                            // 減点が外れて かんじんな の seed 順 肝腎な→肝心な が逆になった)
                            !(containsKanji(prevNode.surface)
                                && ([prevNode.surface] + (Self.multiClauseSeed(prevNode.reading) ?? [])).contains { stem in
                                    containsKanji(stem)
                                        && (store.wordLMBigramCost(prev: stem, cur: "な") ?? Int.max)
                                            <= Self.multiClauseNaAdjectiveBigramThreshold
                                }) {
                            cost += Self.multiClauseSentenceFinalNaAfterNounPenalty
                        }
                        // かな語直後の そう(推量・指示)+コピュラ/否定(そうでもない/そうだ/そうじゃない)。
                        // 文末の全漢字減点(multiClauseSentenceFinalAllKanjiPenaltyReadings)の文中版:
                        // が→相 3427(A単位の 相転移/相関 由来)が が→そう 4241 より安く、
                        // ところが相でもない が最良になっていた(2757)。漢字名詞直後(学生層で)は
                        // 生産的な複合なので直前々ノードがひらがな終わりのときだけ減点する
                        if node.isKanaIdentity,
                            Self.multiClauseSouCopulaFollowerReadingsID.contains(node.readingID),
                            Self.multiClauseSentenceFinalAllKanjiPenaltyReadingsID.contains(prevNode.readingID),
                            KanaKanjiConverter.isAllKanjiSurface(prevNode.surface),
                            !prevNode.isCurated,
                            backPointer[prevIdx] >= 0,
                            let prevPrevLast = nodes[backPointer[prevIdx]].surface.unicodeScalars.last,
                            (0x3041...0x3096).contains(prevPrevLast.value) {
                            cost += Self.multiClauseFinalParticleKanjiPenalty
                        }
                        // 楽器名の直後(または 楽器名+を の直後)の 弾く 系(定数コメント参照。2771)
                        if node.surface.startsWithLiteral("弾"),
                            node.isInflectionDerived || node.isDictionaryFormPredicate,
                            Self.multiClauseInstrumentNounSurfacesID.contains(prevNode.surfaceID)
                                || (prevNode.surfaceID == SID.を && backPointer[prevIdx] >= 0
                                    && Self.multiClauseInstrumentNounSurfaces.contains(nodes[backPointer[prevIdx]].surface)) {
                            cost -= Self.multiClauseInstrumentPlayVerbBonus
                        }
                        // 名詞+だし(接続の 〜だし)の直後に て/た は続かない(えらーだして: エラー+だし+て が エラー+出して より安く、
                        // 出して の変種も上限超えで落ちていた。ユーザ報告 3640)。かなの だして/だした は 1 ノード(出して/かな)が担う
                        if prevNode.isKanaIdentity, prevNode.readingID == SID.だし,
                            node.isKanaIdentity, Self.multiClauseDashiBannedFollowerReadings.contains(node.reading) {
                            cost += Self.multiClauseForbiddenPenaltyCost
                        }
                        // 述語直後の 人(にん/じん) は文法として接続しない(定数コメント参照)。
                        if node.surfaceID == SID.人,
                            Self.multiClausePersonSuffixSinoReadingsID.contains(node.readingID),
                            Self.isPredicateLikePrevForConditional(prevNode) {
                            cost += Self.multiClauseForbiddenPenaltyCost
                        }
                        // 接尾辞の 化(か)の直後に形容詞(辞書形)は助詞なしで続かない(かんたんかむずかしいか が 簡単化難しいか:
                        // 簡単→化 の bigram(簡単化 の A 単位分割)が 簡単→か より安かった。ユーザ報告 3691)。
                        // 動詞(簡単化できる/する)は続くので形容詞だけ。判定は 化(か)の直後だけなので表引きは稀
                        if prevNode.surfaceID == SID.化, prevNode.readingID == SID.か,
                            store.isDictionaryFormIAdjective(reading: node.reading, candidate: node.surface) {
                            cost += Self.multiClauseForbiddenPenaltyCost
                        }
                        // 数詞+助数詞の複合(1問/第1問)の直後に 字 は続かない(せいかいはいちもんじがた が 正解は1問字型:
                        // は→1問 の複合価格が は→一文字 より安く、字\t型 の加点(H字型)が 1問+字+型 に漏れた。
                        // learningBOX 検査 3692)。3字/二千字 のように数字だけの直後は従来どおり
                        if node.surfaceID == SID.字, Self.isNumericCompoundSurface(prevNode.surface) {
                            cost += Self.multiClauseForbiddenPenaltyCost
                        }
                        // ほう/方+が+です は非文(比較の ほうが の後に です は来ない)。正解はほうがです が ほう+が+です に割れ、
                        // 萌芽+です に 362 差で勝っていた(1 ノードの ほうが/方が+です は組の減点。learningBOX 検査 3684 の [直す]、3696)
                        if node.surfaceID == SID.です, prevNode.surfaceID == SID.が, prevNode.isKanaIdentity,
                            backPointer[prevIdx] >= 0,
                            nodes[backPointer[prevIdx]].surface == "ほう" || nodes[backPointer[prevIdx]].surfaceID == SID.方 {
                            cost += Self.multiClauseHouGaDesuPenalty
                        }
                        // 引用の と/とも/とは の直後の いう 系の述語は漢字を下げてかなに(定数コメント参照。3693)
                        if prevNode.isKanaIdentity, Self.multiClauseQuotativeToSurfacesID.contains(prevNode.surfaceID),
                            !node.isKanaIdentity, node.isInflectionDerived || node.isDictionaryFormPredicate,
                            Self.multiClauseQuotativeIuKanaPrefixes.contains(where: { node.reading.hasPrefix($0) }) {
                            cost += Self.multiClauseQuotativeIuKanjiPenalty
                        }
                        // 連体詞 こんな/そんな/あんな/どんな を こん+な… と切る経路と、その後ろの でし→弟子 に減点(定数コメント参照。4227)
                        if nodeMayStealDemonstrativeNa,
                            Self.multiClauseDemonstrativeHeadReadings.contains(prevNode.reading),
                            Self.splitsDemonstrative(
                                prevNode, before: node, after: backPointer[prevIdx] >= 0 ? nodes[backPointer[prevIdx]] : nil
                            ) {
                            cost += Self.multiClauseSplitDemonstrativePenalty
                        }
                        if prevNode.surfaceID == SID.の, node.surface.isLiteral("弟子"), backPointer[prevIdx] >= 0,
                            Self.multiClauseDemonstrativeSurfacesID.contains(nodes[backPointer[prevIdx]].surfaceID) {
                            cost += Self.multiClauseSplitDemonstrativePenalty
                        }
                        // それは+そんな… を それ+破損 と切らない(4227)
                        if prevNode.isKanaIdentity, node.surface.isLiteral("破損"),
                            Self.kanaOrthographyDemonstrativePronounStems.contains(prevNode.surface) {
                            cost += Self.multiClauseSplitDemonstrativePenalty
                        }
                        // 連体詞直後の かんじ→漢字 に小減点(定数コメント参照。こんな感じ を最良に)。
                        if node.readingID == SID.かんじ,
                            node.surfaceID == SID.漢字,
                            Self.multiClauseDemonstrativeSurfacesID.contains(prevNode.surfaceID) {
                            cost += Self.multiClauseDemonstrativeKanjiPenalty
                        }
                        // 時間経過の名詞(時間/月日 等。助詞 が/も/は 任意)直後の たつ 活用は
                        // 経つ が正書。経 以外の たつ 族表層(立/建 等)に減点(あう の人物性
                        // 判定と同型。時間が経ってたら を最良に)(2408)。
                        if let tatsuKanji = nodeTatsuKanji,
                            tatsuKanji != "経",
                            node.reading.startsWithLiteral("たっ") || node.reading.startsWithLiteral("たつ") || node.reading.startsWithLiteral("たち") {
                            let nounSurface: String?
                            if prevNode.surfaceID == SID.が || prevNode.surfaceID == SID.も || prevNode.surfaceID == SID.は || prevNode.surfaceID == SID.か {
                                nounSurface = backPointer[prevIdx] >= 0 ? nodes[backPointer[prevIdx]].surface : nil
                            } else {
                                nounSurface = prevNode.surface
                            }
                            if let nounSurface, Self.multiClauseTemporalElapseNounSurfaces.contains(nounSurface)
                                || Self.isIndefiniteDurationSurface(nounSurface) {
                                cost += Self.multiClauseAuPersonMismatchPenalty
                            }
                        }
                        // 期間+か/も/は/が の後の 経つ(何年か経った。3891)。直後の形は遷移コスト側の加点が効く
                        if prevNode.surfaceID == SID.か || prevNode.surfaceID == SID.も || prevNode.surfaceID == SID.は || prevNode.surfaceID == SID.が,
                            Self.multiClauseElapsedTimeVerbStems.contains(where: { node.surface.hasPrefix($0) }),
                            backPointer[prevIdx] >= 0 {
                            let nounSurface = nodes[backPointer[prevIdx]].surface
                            // 数字に続けて打つと読みは ねんがたった だけで、数の付かない 年/日/か月 が立つ(5+ねんがたった が 5年が立った
                            // だった。助詞なしの 5+ねんたった は遷移コスト側の裸の助数詞の加点で 経った。4248、ユーザ指定)
                            if Self.isIndefiniteDurationSurface(nounSurface) || Self.isDurationNounSurface(nounSurface)
                                || Self.isElapsedCountSurface(nounSurface)
                                || Self.multiClauseDurationCounterBareSurfaces.contains(nounSurface) {
                                cost -= Self.multiClauseElapsedTimeAfterDurationParticleBonus
                            }
                        }
                        // 何年/何日 の直後の かたる 族は 何年か+経った に譲る(定数コメント参照。3891)
                        if nodeIsKataruForm,
                            prevNode.surface.first == "何", Self.isIndefiniteDurationSurface(prevNode.surface) {
                            cost += Self.multiClauseNarrateAfterIndefiniteDurationPenalty
                        }
                        // 準体の ん(=の。飲むん+でしょ/行くん+じゃない)は述語(辞書形・活用派生)直後で、直後に だ/で/じ/か/の/な/
                        // よ/ね/け(んだ/んでしょ/んじゃ/んか/んの/んな/んよ/んね/んけど)が続くときだけ名詞化節と同じ水準に。
                        // bigram の有無で 行く→ん 2576 / 飲む→ん 4958 と差が付き、のむんでしょ が の+ムン+でしょ に負けていた
                        // (ユーザ報告 2834)。直後を見ないと だったん+そば(韃靼蕎麦)の丸ごと語を潰す
                        // かな識別の派生(みた)には掛けない — 漢字の述語(見た)と同点になりかなが先頭に出る。かな正書の述語
                        // (ある/する/かかる)は例外
                        if node.surfaceID == SID.ん, node.readingID == SID.ん, node.end < n,
                            Self.multiClauseJuntaiNFollowerCharacters.contains(chars[node.end]),
                            prevNode.isDictionaryFormPredicate
                                // 数詞+助数詞の語(2歩/3本)は活用の印を借りているだけで述語ではない(4271、ユーザ報告)。つぎはにほんだ が
                                // 次+は+2歩+ん+だ(次は2歩んだ、先頭は 次は2本だ)だった。日本+だ 12496 より 2歩+ん+だ 11484 が安かった
                                || (prevNode.isInflectionDerived && !Self.isNumericCompoundSurface(prevNode.surface)),
                            !prevNode.isKanaIdentity || Self.multiClauseKanaPredicateIdentitiesID.contains(prevNode.readingID) {
                            cost = min(cost, prevCost + Self.multiClauseNominalizerAfterPredicateCost)
                        }
                        // 述語+と(条件)の直後の 1 字終助詞 な/ね/よ(しておかないとな/行かないとね)。1 字終助詞は
                        // こんな(来ん+な)退行のため一般にはクランプしないが、直前が述語直後の と なら 名/菜 の
                        // 名詞解釈は無い。かな素通り(7000)のままだと しておかないと名 になっていた(ユーザ報告 2820)
                        if node.isKanaIdentity, Self.multiClauseFinalParticleAfterConditionalToReadingsID.contains(node.readingID),
                            prevNode.surfaceID == SID.と, prevNode.readingID == SID.と, backPointer[prevIdx] >= 0,
                            Self.isPredicateLikePrevForConditional(nodes[backPointer[prevIdx]]) {
                            cost -= Self.multiClauseFinalParticleAfterConditionalToBonus
                        }
                        // の を挟む連語(甲州の果皮 等。定数コメント参照。2736)
                    // 頭固定の複製助詞(boundHeadSurface)なら頭は確定、通常の助詞なら backPointer の最良前ノードで見る
                    if Self.multiClauseCollocationBridgeParticlesID.contains(prevNode.surfaceID), prevNode.isKanaIdentity,
                        let prevPrevSurface = prevNode.boundHeadSurface ?? (backPointer[prevIdx] >= 0 ? nodes[backPointer[prevIdx]].surface : nil),
                        let collocationBonus = Self.acrossParticleCollocationBonus(prevPrev: prevPrevSurface, surface: node.surface, particle: prevNode.surface),
                        // こ+と(弧と/子と)は こと の読みと重なるので、と 越しの連語にしない(すきなことかいていいよ が 好きな弧と描いていいよ だった。
                        // 弧を描く の加点が 弧+と+描いて にも効き、こと+書いて より安かった。4218)
                        !(prevNode.surfaceID == SID.と && backPointer[prevIdx] >= 0 && nodes[backPointer[prevIdx]].reading == "こ"),
                        // 以下+に+ある の直後が べき なら連語にしない(いかにあるべきか は副詞の いかに。以下にある を上げたら
                        // 教育はいかにあるべきか が 教育は以下にあるべきか になった。4234)
                        !(prevPrevSurface == "以下" && node.reading.isLiteral("ある") && node.end + 1 < n && chars[node.end] == "べ" && chars[node.end + 1] == "き") {
                        cost -= collocationBonus
                    } else if prevNode.surfaceID == SID.の, prevNode.readingID == SID.の,
                        prevNode.boundHeadSurface == nil, backPointer[prevIdx] >= 0,
                        crossNoCompoundPairs.contains(MultiClauseSymbols.pairKey(nodes[backPointer[prevIdx]].surfaceID, node.surfaceID)) {
                        // 頭+尾 の複合の実績がある の 連結(東京の支店。定数コメント参照。3328)
                        cost -= Self.multiClauseCrossNoCompoundBonus
                    }
                    // 補助語彙の固有名(LM に無いか稀)の直後の は で始まる漢字の語(Arinto+破産。定数コメント参照。3739)
                    if supplementalLoanwordFlags[prevIdx], !node.isKanaIdentity, node.reading.count >= 2,
                        node.reading.startsWithLiteral("は"),
                        (unigramCosts[prevNode.surface] ?? Int.max) >= Self.multiClauseSupplementalPairHeadMinUnigram {
                        cost += Self.multiClauseLoanwordThenHaWordPenalty
                    }
                    // 補助語彙の固有名+を+擁する(定数コメント参照。3739)
                    if prevNode.surfaceID == SID.を, node.isInflectionDerived, backPointer[prevIdx] >= 0,
                        supplementalLoanwordFlags[backPointer[prevIdx]], node.surface.startsWithLiteral("擁") {
                        cost -= Self.multiClauseLoanwordObjectYouBonus
                    }
                    // 付く字(館/艦/庁/邸)で割った形は、同じ区間に辞書の 1 語(歴史観)があるときは先頭にしない(定数コメント参照。4265)。
                    // 1 語の側は言語モデルにある語だけ(ごえいかん の ご栄冠 は 御+栄冠 の合成で、護衛+艦 を下げない)
                    if !node.isKanaIdentity, Self.multiClauseProductiveAffixReadingsBySurface[node.surface]?.contains(node.reading) == true,
                        nodesStartingAt[prevNode.start].contains(where: { index in
                            let word = nodes[index]
                            return word.end == node.end && word.isDictWord && !word.isInflectionDerived && !word.isKanaIdentity
                                && unigramCosts[word.surface] != nil
                        }) {
                        cost += Self.multiClauseAffixSplitOverWholeWordPenalty
                    }
                    // 終助詞 な/ね/よ+引用の と(定数コメント参照。4265)
                    if node.surfaceID == SID.と, node.isKanaIdentity, prevNode.isKanaIdentity,
                        Self.multiClauseFinalParticleAfterConditionalToReadingsID.contains(prevNode.readingID),
                        backPointer[prevIdx] >= 0 {
                        let head = nodes[backPointer[prevIdx]]
                        if (head.isKanaIdentity && (head.surfaceID == SID.だ || head.surface.isLiteral("です")))
                            || Self.isPredicateLikePrevForConditional(head) {
                            cost = min(cost, prevCost + Self.multiClauseQuotativeToAfterFinalParticleCost)
                        }
                    }
                    // 超(ちょう)+形容詞/形容動詞の語幹/動詞(定数コメント参照。4263)
                    if prevNode.surfaceID == SID.超, prevNode.reading.isLiteral("ちょう") {
                        // い形容詞は、活用形の語尾を い に戻して辞書の活用の区分で見る。かな の形(おいしい)は読みで見る
                        func isIAdjectiveForm() -> Bool {
                            func isAdjective(_ reading: String, _ surface: String) -> Bool {
                                let classMap = store.systemInflectionMetadata(for: reading).classMap
                                return node.isKanaIdentity
                                    ? classMap.values.contains(InflectionClass.adjectiveI)
                                    : classMap[surface] == InflectionClass.adjectiveI
                            }
                            if node.reading.endsWithLiteral("い"), isAdjective(node.reading, node.surface) { return true }
                            for tail in ["かった", "くて", "くない", "ければ", "そう", "すぎる", "すぎ", "く"]
                            where node.reading.hasSuffix(tail) && node.surface.hasSuffix(tail) {
                                if isAdjective(String(node.reading.dropLast(tail.count)) + "い", String(node.surface.dropLast(tail.count)) + "い") {
                                    return true
                                }
                            }
                            return false
                        }
                        // 形容動詞の語幹は その語→な の実績で見る。な はラティスの隣の組の先読みに載らないので、store の点の問い合わせで引く
                        let isNaAdjectiveStem = !node.isKanaIdentity && node.isDictWord && !node.isInflectionDerived
                            && (store.wordLMBigramCost(prev: node.surface, cur: "な") ?? Int.max) <= Self.multiClauseChouNaAdjectiveBigramThreshold
                        // かな の動詞(わかる/できる)は、同じ区間に漢字の述語(分かる)があるかで見る(ちょうわかる が 長わかる だった。4265)
                        let isKanaVerb = node.isKanaIdentity && nodesStartingAt[node.start].contains { index in
                            let sibling = nodes[index]
                            return sibling.end == node.end && !sibling.isKanaIdentity
                                && (sibling.isInflectionDerived || sibling.isDictionaryFormPredicate)
                        }
                        // 動詞は、ちょう から始まってもっと長い語(調整/調査)が、その後ろへ続くときは除く(ちょうせいしなければ が
                        // 超+制しなければ になった)。続くかどうかは、長い語が動詞の終わりまで届くか、長い語→その後ろの語 の記録があるかで見る
                        // (調整→し はある。ちょうわかる の 調和→かる/刈る は無い。4265)
                        let isVerbForm = (node.isInflectionDerived || node.isDictionaryFormPredicate || isKanaVerb)
                            && !nodesStartingAt[prevNode.start].contains { index in
                                let word = nodes[index]
                                guard word.end > node.start, word.isDictWord, !word.isInflectionDerived, !word.isKanaIdentity,
                                    unigramCosts[word.surface] != nil else { return false }
                                if word.end >= node.end { return true }
                                return nodesStartingAt[word.end].contains {
                                    bigramCostByIDPair[MultiClauseSymbols.pairKey(word.surfaceID, nodes[$0].surfaceID)] != nil
                                }
                            }
                        if isNaAdjectiveStem || isVerbForm || isIAdjectiveForm() {
                            cost -= Self.multiClauseChouPrefixBeforePredicateBonus
                        }
                    }
                    // 名詞+で+冴えない は 助詞の でさえ+ない(定数コメント参照。4263)
                    if prevNode.surfaceID == SID.で, prevNode.isKanaIdentity, node.surface.startsWithLiteral("冴え"), node.reading.startsWithLiteral("さえ"),
                        backPointer[prevIdx] >= 0 {
                        let head = nodes[backPointer[prevIdx]]
                        if !head.isKanaIdentity, !head.isInflectionDerived, !head.isDictionaryFormPredicate,
                            (store.wordLMBigramCost(prev: head.surface, cur: "な") ?? Int.max) > Self.multiClauseNaAdjectiveBigramThreshold {
                            cost += Self.multiClauseSaeAfterNounDePenalty
                        }
                    }
                    // 文頭の と+名詞・数(定数コメント参照。3806)
                    if prevNode.start == 0, prevNode.surfaceID == SID.と, prevNode.isKanaIdentity, !node.isKanaIdentity,
                        (node.surface.first?.isNumber ?? false)
                            || (!node.isInflectionDerived && !node.isDictionaryFormPredicate && containsKanji(node.surface)) {
                        cost += Self.multiClauseSentenceInitialToNounPenalty
                    }
                    // 補助語彙の固有名+句の終わりの や(定数コメント参照。3806)
                    if node.surfaceID == SID.や, node.isKanaIdentity, node.end == n, supplementalLoanwordFlags[prevIdx],
                        // 日常語でもあるカタカナ語(ニンニク。にんにくや は かな が先の指定 3570)は対象外
                        (unigramCosts[prevNode.surface] ?? Int.max) >= Self.multiClauseSupplementalPairHeadMinUnigram {
                        cost -= Self.multiClauseLoanwordThenFinalYaBonus
                    }
                    #if DEBUG
                    // ワイン用語優先: サ変名詞+は/が/も の後ろで、同じ読みにサ変名詞の一般語があるとき(補糖は+きんし→禁止)は、
                    // サ変でないワイン用語(菌糸)の値段の上限を打ち消す(補糖は菌糸 だった。行為+は+禁止/許可 の型。3809、ユーザ指摘)
                    if let wineTermPrioritySurfaces, prevNode.start > 0, prevNode.isKanaIdentity,
                        prevNode.surfaceID == SID.は || prevNode.surface.isLiteral("が") || prevNode.surface.isLiteral("も"),
                        wineTermPrioritySurfaces[node.reading]?.contains(node.surface) ?? false,
                        !store.isSuruNoun(reading: node.reading, candidate: node.surface),
                        // 押しのけている一般語(禁止)そのものがサ変名詞のときだけ。問題文の 正解は+語 は対象外
                        // (正解は新梢の固定です が 正解+歯+新梢 になった。正解 もサ変名詞。3810、ユーザ報告)
                        let general = WineTermPriority.entriesByReading[node.reading]?.displacedGeneral,
                        store.isSuruNoun(reading: node.reading, candidate: general) {
                        let prevPrev = nodes[backPointer[prevIdx]]
                        if Self.multiClauseSupplementalFrameHeads[prevPrev.surface] == nil,
                            store.isSuruNoun(reading: prevPrev.reading, candidate: prevPrev.surface) {
                            cost += Self.multiClauseWineTermAfterSuruNounTopicPenalty
                        }
                    }
                    // ワイン用語優先: 上限を掛けた語(酒石)の直後の敬称 さん は無い(ワイン用語は人ではない)。正解は酒石酸です が
                    // 酒石+さん+です だった(酒石酸 の 1 語より 上限 3000 の 酒石+さん が安かった。3809、ユーザ指摘)
                    if let wineTermPrioritySurfaces, node.isKanaIdentity, node.reading.count == 2, node.surface.isLiteral("さん"),
                        wineTermPrioritySurfaces[prevNode.reading]?.contains(prevNode.surface) ?? false {
                        cost += Self.multiClauseWineTermAfterSuruNounTopicPenalty
                    }
                    if wineTermPrioritySurfaces != nil,
                        isWineTermSurface(readingID: node.readingID, surfaceID: node.surfaceID, reading: node.reading, surface: node.surface) {
                        // ワイン用語優先: 助詞でない 1 字のかなの直後には立てない(ごとに+さ+神蔵 が 酒蔵 に勝った。3812、ユーザ指摘)
                        if prevNode.isKanaIdentity, prevNode.reading.count == 1,
                            !Self.multiClauseWineTermAllowedPrecedingKana.contains(prevNode.surface) {
                            cost += Self.multiClauseWineTermAfterStrayKanaPenalty
                        }
                        // ワイン用語優先: 文脈で一般語に決まる読み(川の+かこう は 河口。果梗 だった。3812、ユーザ指摘)
                        // 直前の語と、その前の語(ロワール川+の、ジロンド川+際)の表記で見る
                        if let cues = Self.multiClauseWineTermGeneralContextCues[node.reading] {
                            var context = prevNode.surface
                            if prevNode.start > 0 {
                                context = nodes[backPointer[prevIdx]].surface + context
                            }
                            if cues.contains(where: { context.contains($0) }) {
                                cost += Self.multiClauseWineTermAfterStrayKanaPenalty
                            }
                        }
                    }
                    #endif
                    // 形容詞の連用形+漢字の活用形の動詞(定数コメント参照。3809)
                    // 前の語の表記(速く/早く、凄く/すごく)では差を付けない(かなで終わる く なら同じ加点。前の語の選び方を動かさない)。
                    // 〜くなる(優しくなれて/見やすくなった)は かな の なる が正しいので、な で始まる語は対象外
                    if node.isInflectionDerived, !node.isKanaIdentity, prevNode.reading.count >= 3, prevNode.surface.endsWithLiteral("く"),
                        node.reading.first != "な", !(node.reading.last.map { $0 == "い" } ?? false) {
                        cost -= Self.multiClauseAdjectiveKuThenVerbBonus
                    }
                    // 名詞・が/は の後ろの 減酸、減酸+こく…/ち…(定数コメント参照。3809)
                    if node.reading.count == 4, node.surface.isLiteral("減酸"),
                        !prevNode.isKanaIdentity || prevNode.surface.isLiteral("が") || prevNode.surfaceID == SID.は {
                        cost += Self.multiClauseGensanAfterNounPenalty
                    }
                    if prevNode.reading.count == 4, prevNode.surface.isLiteral("減酸"),
                        node.reading.startsWithLiteral("こく") || node.reading.startsWithLiteral("ち") {
                        cost += Self.multiClauseGensanSplitPenalty
                    }
                    // み+に+行く/来る は 見に(景色を見に行く/映画を見に行く が 身に行く だった。身に は 付ける/着ける/染みる の前。
                    // 3810、ユーザ指定)。に の後ろの読みが いく/くる の活用で始まるときだけ
                    if node.surfaceID == SID.に, node.isKanaIdentity, prevNode.reading.count == 1, node.end + 1 < n,
                        prevNode.surface.isLiteral("見") || prevNode.surface.isLiteral("身") {
                        let next = chars[node.end], after = chars[node.end + 1]
                        let motionVerbFollows = (next == "い" && "くっきかけこ".contains(after)) || (next == "く" && after == "る")
                            || (next == "き" && "たてま".contains(after)) || (next == "こ" && "なよら".contains(after))
                        if motionVerbFollows {
                            cost += prevNode.surface.isLiteral("見") ? -Self.multiClauseMiNiMotionVerbBonus : Self.multiClauseMiNiMotionVerbBonus
                        }
                    }
                    if node.reading.count == 2 {
                        // を+下(定数コメント参照。3809)
                        if prevNode.surfaceID == SID.を, node.surface.isLiteral("下"), node.reading.isLiteral("した"),
                            node.end == n || !Self.multiClauseWoThenShitaNounAllowedNextCharacters.contains(chars[node.end]) {
                            cost += Self.multiClauseWoThenShitaNounPenalty
                        }
                        // 数でない語の直後の 台(定数コメント参照。3809)
                        if node.surface.isLiteral("台"), node.reading.isLiteral("だい"),
                            !(prevNode.surface.last.map { Self.multiClauseNumberTailCharacters.contains($0) } ?? false) {
                            cost += Self.multiClauseDaiCounterWithoutNumberPenalty
                        }
                        // 数の無い文頭の 円/縁+分(定数コメント参照。4041)
                        if node.surface.isLiteral("分"), node.reading.isLiteral("ぶん"), prevNode.start == 0, !digitPrefixed,
                            prevNode.surface.isLiteral("円") || prevNode.surface.isLiteral("縁") {
                            cost += Self.multiClauseEnBunWithoutNumberPenalty
                        }
                    }
                    // カタカナで打った語の直後の い で始まる語(ヤバい/エモい の い)は かな のまま(定数コメント参照。4056)
                    if !literalKatakanaNodeKeys.isEmpty, literalKatakanaNodeKeys.contains(prevNode.key),
                        node.reading.startsWithLiteral("い"), !node.isKanaIdentity {
                        cost += Self.multiClauseNonKanaAfterLiteralKatakanaIPenalty
                    }
                    // 時間の長さ+で+つく は 着く(定数コメント参照。4055)
                    if node.surface.startsWithLiteral("着"), node.reading.startsWithLiteral("つ"), prevNode.surface.isLiteral("で"), prevNode.isKanaIdentity,
                        previousOfPrev >= 0,
                        Self.multiClauseDurationTailsBeforeArrive.contains(where: { nodes[previousOfPrev].surface.hasSuffix($0) }) {
                        cost -= Self.multiClauseArriveAfterDurationBonus
                    }
                    // 数・何 の前の あと は かな(定数コメント参照。4054)
                    if prevNode.isKanaIdentity, prevNode.reading.isLiteral("あと"), let head = node.surface.first,
                        head.isNumber || "一二三四五六七八九十百千万何数".contains(head) {
                        cost -= Self.multiClauseKanaAtoBeforeQuantityBonus
                    }
                    // サ変名詞の直後の読みの終わりの 島(定数コメント参照。4052)
                    if node.end == n, node.surface.isLiteral("島"), node.reading.isLiteral("しま"), !prevNode.isKanaIdentity,
                        inflectionMetadata(for: prevNode.reading).classMap[prevNode.surface] == InflectionClass.suru {
                        cost += Self.multiClauseIslandAfterSuruNounAtEndPenalty
                    }
                    if node.end == n, node.isKanaIdentity, node.reading.isLiteral("しま"), !prevNode.isKanaIdentity,
                        inflectionMetadata(for: prevNode.reading).classMap[prevNode.surface] == InflectionClass.suru {
                        cost -= Self.multiClauseKanaShimaAfterSuruNounAtEndBonus
                    }
                    // 助詞の直後の かなの でなく(定数コメント参照。4049)
                    if node.isKanaIdentity, node.isCurated, node.reading.isLiteral("でなく"),
                        prevNode.isKanaIdentity, Self.multiClauseCaseParticleSurfacesID.contains(prevNode.surfaceID) {
                        cost += Self.multiClauseKanaDenakuAfterParticlePenalty
                    }
                    // 語の直後の 何でしょう/何だろう(定数コメント参照。4043)
                    if node.reading.startsWithLiteral("なん"), Self.multiClauseNandeshouKanjiForms.contains(node.surface),
                        !prevNode.surface.unicodeScalars.allSatisfy({ (0x3041...0x309F).contains($0.value) }) {
                        cost += Self.multiClauseNandeshouKanjiAfterWordPenalty
                    }
                    // 数字の直後の 大+名詞(定数コメント参照。3809)
                    // 数字の直後の 助数詞+以内/以上…(定数コメント参照。3809)
                    if digitPrefixed, prevNode.start == 0, node.surface.count == 2, Self.multiClauseRangeWordsAfterCounter.contains(node.surface),
                        Self.digitBoostCounterSurfaces(for: prevNode.reading)?.contains(prevNode.surface) ?? false {
                        cost -= Self.multiClauseDigitCounterThenRangeWordBonus
                    }
                    // 数字の直後の 助数詞+おき(定数コメント参照。3826)。整数 ID の判定を先に
                    // 後ろが活用の続き(1行おきます=置きます)のときは掛けない。文末か助詞(に/の/で/が/は/も/を/と)の前だけ
                    if node.surfaceID == SID.おき, digitPrefixed, prevNode.start == 0, node.isKanaIdentity,
                        node.end == n || Self.multiClauseOkiFollowingParticles.contains(chars[node.end]),
                        !Self.multiClauseOffshoreDistanceUnits.contains(prevNode.surface),
                        Self.digitBoostCounterSurfaces(for: prevNode.reading)?.contains(prevNode.surface) ?? false {
                        cost -= Self.multiClauseDigitCounterThenOkiBonus
                    }
                    if digitPrefixed, prevNode.start == 0, prevNode.reading.count == 2, prevNode.surface.isLiteral("大"), prevNode.reading.isLiteral("だい"),
                        node.reading.count >= 2, node.surface.count >= 2, !node.isKanaIdentity, !node.isInflectionDerived, !node.isDictionaryFormPredicate,
                        !Self.multiClauseDaiCounterFollowingWords.contains(node.surface) {
                        cost -= Self.multiClauseDigitThenDaiPrefixNounBonus
                    }
                    // サ変の連用形+です(定数コメント参照。3806)
                    if node.surfaceID == SID.です, prevNode.isInflectionDerived, prevNode.surface.count >= 3,
                        prevNode.surface.endsWithLiteral("し"), prevNode.reading.endsWithLiteral("し"),
                        store.isSuruNoun(reading: String(prevNode.reading.dropLast()), candidate: String(prevNode.surface.dropLast())) {
                        cost += Self.multiClauseSuruContinuativeThenDesuPenalty
                    }
                    // 問題文の型(正解は/北から/または)・固有名の並び(GrecoやAglianico)の後ろの補助語彙の外来語(定数コメント参照。3738)
                    // 読みが 2 かな以下の語(Tai/Tannat)は、その語で句が終わる・です/だ が続くときだけ(正解はTaiです)。後ろに読みが続くと
                    // 正解は大正時代です が 正解はTai省時代です、正解は棚仕立てです が 正解はTannat仕立です になった(3774、一括検査の退行)
                    let frameBonusAllowed = node.reading.count >= 3 || node.end == n || chars[node.end] == "で" || chars[node.end] == "だ"
                    if supplementalLoanwordFlags[idx] {
                        if let frame = Self.multiClauseSupplementalFrameHeads[prevNode.surface], frame.particles.contains("") {
                            if frameBonusAllowed {
                                cost -= frame.bonus
                            }
                        } else if prevNode.isKanaIdentity {
                            var headIdx = backPointer[prevIdx]
                            var particleSurface = prevNode.surface
                            // で+は/に+は/で+も に割れた助詞(ソンダ・ヴァレーで+は+タナ/ナパで+も+ソノマ)は 1 つ前の語を頭に見る
                            if prevNode.boundHeadSurface == nil, prevNode.surfaceID == SID.は || prevNode.surface.isLiteral("も"), headIdx >= 0,
                                nodes[headIdx].isKanaIdentity, nodes[headIdx].surface == "で" || nodes[headIdx].surface == "に" {
                                particleSurface = nodes[headIdx].surface + prevNode.surface
                                headIdx = backPointer[headIdx]
                            }
                            if let headSurface = prevNode.boundHeadSurface ?? (headIdx >= 0 ? nodes[headIdx].surface : nil) {
                                if let frame = Self.multiClauseSupplementalFrameHeads[headSurface],
                                    frame.particles.contains(particleSurface) {
                                    if frameBonusAllowed {
                                        cost -= frame.bonus
                                    }
                                } else if Self.multiClauseSupplementalPairParticles.contains(particleSurface),
                                    prevNode.boundHeadSurface != nil
                                        ? prevNode.boundHeadIsSupplementalLoanword
                                        : supplementalLoanwordFlags[headIdx],
                                    (unigramCosts[headSurface] ?? Int.max) >= Self.multiClauseSupplementalPairHeadMinUnigram {
                                    cost -= Self.multiClauseSupplementalPairBonus
                                }
                            }
                        }
                    }
                    // サ変名詞+の+事象名詞(定数コメント参照。2944)。の の前が出来事(suru クラス)なら
                    // 前兆 を採る。道路の全長/吊り橋の全長 は サ変名詞でないので無傷
                    if let eventBonus = Self.multiClauseEventNounAfterSuruNounBonusesByID[node.surfaceID],
                        prevNode.surfaceID == SID.の, prevNode.readingID == SID.の,
                        backPointer[prevIdx] >= 0 {
                        let prevPrev = nodes[backPointer[prevIdx]]
                        if store.isSuruNoun(reading: prevPrev.reading, candidate: prevPrev.surface)
                            || Self.multiClauseEventNounsForPrecursorID.contains(prevPrev.surfaceID) {
                            cost -= eventBonus
                        }
                    }
                    // は+知っ… で は の前が名詞でないとき(定数コメント参照。4106)
                    if prevNode.surfaceID == SID.は, prevNode.readingID == SID.は, node.isInflectionDerived,
                        node.surface.startsWithLiteral("知"), node.reading.startsWithLiteral("し"), backPointer[prevIdx] >= 0 {
                        let beforeTopic = nodes[backPointer[prevIdx]]
                        if beforeTopic.isInflectionDerived || Self.multiClauseCaseParticleSurfacesID.contains(beforeTopic.surfaceID)
                            || Self.multiClauseDurationAdverbsBeforeRunVerb.contains(beforeTopic.surface) {
                            cost += Self.multiClauseKnowVerbAfterNonNounTopicPenalty
                        }
                    }
                    // 文の終わりの の+那覇(定数コメント参照。4113)
                    if node.end == n, node.end - node.start == 2, node.surface.isLiteral("那覇"),
                        prevNode.surfaceID == SID.の || prevNode.surfaceID == SID.は || prevNode.surface.isLiteral("のは") {
                        cost += Self.multiClauseNahaAfterNoAtEndPenalty
                    }
                    // 文の終わりの て形+以降(定数コメント参照。4113)
                    if node.end == n, node.end - node.start == 3, node.surface.isLiteral("以降"), prevNode.isInflectionDerived,
                        prevNode.surface.endsWithLiteral("て") || prevNode.surface.endsWithLiteral("で") {
                        cost += Self.multiClauseIkouAfterTeFormAtEndPenalty
                    }
                    // 連用形+は+しない(定数コメント参照。4113)
                    if node.end - node.start == 1, node.surfaceID == SID.は, node.isKanaIdentity,
                        // 連用形は、活用の語か、漢字+い段・え段の かな で終わる語(行き/帰り。辞書では名詞)
                        // 有り(ある の連用形の漢字)には付けない(かな の あり が先)
                        (prevNode.isInflectionDerived && !prevNode.surface.isLiteral("有り")) || prevNode.surface.isLiteral("あり")
                            || (containsKanji(prevNode.surface)
                                && (prevNode.surface.last.map { Self.multiClausePpanashiPrevTailCharacters.contains($0) } ?? false)),
                        node.end + 2 <= n, chars[node.end] == "し", node.end + 1 < n, chars[node.end + 1] == "な" || chars[node.end + 1] == "ま" {
                        cost -= Self.multiClauseTopicBeforeSuruNegationAfterContinuativeBonus
                    }
                    // 姓(〜田)が 名詞+だ を吸う(定数コメント参照。4113)。位置と字の判定を先に
                    if node.start > 0, node.end - node.start >= 2, chars[node.end - 1] == "だ",
                        node.end == n || Self.multiClauseCopulaFollowerCharacters.contains(chars[node.end])
                            || (chars[node.end] == "と" && node.end + 1 < n && chars[node.end + 1] == "い"),
                        !node.isKanaIdentity, !node.isInflectionDerived, node.surface.endsWithLiteral("田"),
                        // 姓の印が無い 〜田(瓦田)はまれな語だけ。お+姓(お金田)は接頭の合成
                        personNameKindByNodeKey[node.key] == "姓" || node.surface.startsWithLiteral("お")
                            || (unigramCosts[node.surface] ?? Int.max) >= Self.multiClauseParticleAbsorbingNameMinUnigram,
                        !store.wordCosts(for: String(node.reading.dropLast())).isEmpty {
                        cost += Self.multiClauseSurnameAbsorbingCopulaPenalty
                    }
                    // の を語の字に吸い込んだまれな語(マリノ/万莉乃)+名詞(定数コメント参照。4108)
                    // 4113: 2 字以上の漢字の名詞(まりのちゅうもん が マリノ注文)と、助詞でない 2 字以上の かな(マリノ+せり+か)の前も同じ
                    if !node.isInflectionDerived,
                        node.isKanaIdentity
                            ? (node.end - node.start >= 2 && !Self.multiClauseCaseParticleSurfacesID.contains(node.surfaceID)
                                && !Self.multiClauseCompoundParticles.contains(node.surface))
                            : (containsKanji(node.surface) || (node.surface.count >= 2 && Self.isKatakanaString(node.surface))),
                        prevNode.reading.count >= 3, !prevNode.isKanaIdentity, prevNode.reading.endsWithLiteral("の"), !prevNode.surface.endsWithLiteral("の"),
                        // 4113: 姓(庭野/草野)も。にわのずっとおくに が 庭野ずっと奥に、くさのはえるまま が 草野生えるまま。敬称の前(草野さん)は除く
                        !(node.isKanaIdentity && Self.multiClauseHonorificSuffixReadings.contains(node.reading)),
                        Self.isKatakanaString(prevNode.surface) || personNameKindByNodeKey[prevNode.key] != nil,
                        (unigramCosts[prevNode.surface] ?? Int.max) >= Self.multiClauseParticleAbsorbingNameMinUnigram,
                        !store.wordCosts(for: String(prevNode.reading.dropLast())).isEmpty {
                        cost += Self.multiClauseParticleAbsorbingNameBeforeNounPenalty
                    }
                    // カタカナの名(ナミ)は姓の直後で立てる(定数コメント参照。4107)。敬称の直前は組の表
                    if Self.multiClauseKatakanaGivenNames.contains(node.surface), personNameKindByNodeKey[prevNode.key] == "姓" {
                        cost -= Self.multiClauseKatakanaGivenNameAfterFamilyNameBonus
                    }
                    // サ変名詞の直後の 昨日(きのう)は 機能 に譲る(定数コメント参照。4102)
                    if node.surfaceID == SID.昨日, node.readingID == SID.きのう, !prevNode.isKanaIdentity,
                        prevNode.surface.count >= 2, Self.isKanjiOnlyString(prevNode.surface),
                        store.isSuruNoun(reading: prevNode.reading, candidate: prevNode.surface) {
                        cost += Self.multiClauseYesterdayAfterSuruNounPenalty
                    }
                    // 文の頭の ご の漢字 1 字+名詞 で、ご+名詞 が辞書の語のとき(定数コメント参照。4103)
                    if prevNode.readingID == SID.ご, !prevNode.isKanaIdentity, prevNode.surface.count == 1, backPointer[prevIdx] < 0,
                        node.reading.count >= 2, containsKanji(node.surface),
                        store.wordCosts(for: "ご" + node.reading)["ご" + node.surface] != nil {
                        cost += Self.multiClauseBOSGoKanjiBeforeHonorificNounPenalty
                    }
                    // が の直後の存在動詞 あった系はかな(定数コメント参照。2740)。直前の名詞が 合う 慣用なら対象外
                    if node.isKanaIdentity, Self.multiClauseExistentialAttaReadingsID.contains(node.readingID),
                        prevNode.surfaceID == SID.が, prevNode.readingID == SID.が,
                        !(backPointer[prevIdx] >= 0 && Self.multiClauseAuIdiomNounsBeforeGa.contains(nodes[backPointer[prevIdx]].surface)) {
                        cost -= Self.multiClauseExistentialAttaAfterGaBonus
                    }
                    // 色+が+漢字(買った/勝った): がかった のかなに委ねる(定数コメント参照。2731)
                        if prevNode.surfaceID == SID.が, node.reading.startsWithLiteral("か"), containsKanji(node.surface),
                            backPointer[prevIdx] >= 0,
                            Self.multiClauseColorTintStemSurfaces.contains(nodes[backPointer[prevIdx]].surface) {
                            cost += Self.multiClauseKanjiAfterColorGaPenalty
                        }
                        // 〜ないと+いけ(書かないといけなくなった。3619)。否定+と の直後の かな いけ は「しなければならない」の
                        // いけない/いけなくなる。いけない は かな いけ+ない が安く勝つが、いけなくなった は 行ける の派生 1 ノード
                        // (行けなくなった)が かな いけ+なくなった(なくなった が高い)に勝っていた。かな いけ の側を安くする
                        // (派生側を下げると いかないといけなくなった が以下ナイト… に崩れた)
                        if node.isKanaIdentity, node.reading.isLiteral("いけ"),
                            prevNode.surfaceID == SID.と, prevNode.readingID == SID.と, backPointer[prevIdx] >= 0,
                            nodes[backPointer[prevIdx]].reading.endsWithLiteral("ない") {
                            cost -= Self.multiClauseKanaIkeAfterNegativeToBonus
                        }
                        // 格助詞の直後の 付き(定数コメント参照。一括検査 3640b)
                        if node.surfaceID == SID.付き, node.readingID == SID.つき, prevNode.isKanaIdentity,
                            Self.multiClauseCaseParticleSurfacesID.contains(prevNode.surfaceID) {
                            cost += Self.multiClauseTsukiSuffixWithoutHostPenalty
                        }
                        // かなの未然形+かな れ/れる/れた(定数コメント参照。一括検査 3640b)
                        if node.isKanaIdentity, prevNode.isKanaIdentity, !prevNode.isCurated,
                            prevNode.end - prevNode.start >= 2,
                            Self.multiClauseKanaPassiveHeadReadingsID.contains(node.readingID),
                            Self.isKanaIrrealisStemReading(prevNode.reading) {
                            cost += Self.multiClauseKanaIrrealisStemBeforePassivePenalty
                        }
                        // 組の点を覚える(edgeDelta: の塊の終わり。3858)
                        if edgeMemoEnabled {
                            edgeDeltaMemo[edgeMemoKey] = cost - prevCost
                        }
                        }
                        #if DEBUG
                        // 時限トレース(2803): MULTI_TRACE_EDGES=1 で全遷移の累積コストを吐く(最良以外の prev も見える)
                        if traceEdges {
                            print("MULTIEDGE \(prevNode.surface)→\(node.surface) cum=\(cost) (prev cum=\(best[prevIdx]))")
                        }
                        #endif
                        if cost < best[idx] {
                            best[idx] = cost
                            backPointer[idx] = prevIdx
                        } else if cost == best[idx],
                            backPointer[idx] >= 0,
                            Self.isNonNativeScriptSurface(nodes[backPointer[idx]].surface),
                            !Self.isNonNativeScriptSurface(prevNode.surface) {
                            // 完全同コストのタイブレークは非ネイティブ表層(カタカナのみ/ラテン字のみ)
                            // でない経路を優先する。かな入力に対して同じ証拠の強さならカタカナ・
                            // ラテン字化しない方が自然(法律かえるのは: 変える経路 6024+1810 と
                            // カエル経路 6927+907 が 7834 で完全タイ → 変える を採る。かれらは:
                            // curated 彼ら/カレラ/Carrera が 1500 で完全タイ → 彼ら を採る。
                            // 従来はノード列挙順で先に処理された方が勝っていた)。
                            backPointer[idx] = prevIdx
                        }
                    }
                }
                // 名詞+屋 の語(薬屋/写真屋/情報屋)の点は、同じ名詞+並べる や の経路より高くしない(定数コメント参照。4269)。
                // 前の語は 名詞 の前の語に合わせる(経路として 名詞+や を 屋 の語に置き換えた形)
                if !shopWordHeadIndicesByNodeIndex.isEmpty, boundary >= 2 {
                    for listingIdx in nodesEndingAt[boundary] where nodes[listingIdx].start == boundary - 1
                        && nodes[listingIdx].surfaceID == SID.や && nodes[listingIdx].isKanaIdentity
                        && best[listingIdx] < infinity && backPointer[listingIdx] >= 0 {
                        let headIdx = backPointer[listingIdx]
                        let capped = best[listingIdx] + Self.multiClauseShopWordOverListingYaMargin
                        // 制約で外した語(点が無い語)は戻さない
                        for idx in nodesEndingAt[boundary] where capped < best[idx] && best[idx] < infinity
                            && (shopWordHeadIndicesByNodeIndex[idx]?.contains(headIdx) ?? false) {
                            best[idx] = capped
                            backPointer[idx] = backPointer[headIdx]
                        }
                    }
                }
            }

            // --- 5. EOS 込みで最良の終端ノードを選ぶ ---
            var bestTotal = infinity
            var bestEndIndex = -1
            // 同点タイブレーク: 文末が助詞(かな)の経路を優先する。EOS は unigram を持つため
            // 文末実績のない名詞も uni+バックオフで文を終えられ、助詞終わりと完全同点になる
            // ことがある(あめのひも: 紐+EOS と 日+も+EOS が同点で、列挙順により名詞側が
            // 勝っていた)。同点時のみの介入なので他の均衡には影響しない。
            var bestIsParticleFinal = false
            for idx in nodesEndingAt[n] {
                if best[idx] >= infinity {
                    continue
                }
                wineCapExemptForCurrentNode = false
                var eosCost = transitionCost(
                    prev: nodes[idx].surface,
                    prevAuxTail: auxTailByNode[idx],
                    surface: Self.multiClauseEOSMarker,
                    reading: "",
                    prevID: nodes[idx].surfaceID,
                    prevAuxTailID: auxTailIDByNode[idx],
                    surfaceID: SID.EOS,
                    readingID: SID.empty,
                    isSeedListed: false,
                    minWordCostKnown: true,
                    surfaceMinWordCost: nil,
                    isDictWord: true,
                    isCurated: false,
                    isInflectionDerived: false,
                    prevReading: nodes[idx].reading   // 出口 bigram の別表記代用(やめる→止める)に要る(3639)
                )
                // curated ノードは EOS 遷移を上限クランプ(定数コメント参照)。
                if nodes[idx].isCurated {
                    eosCost = min(eosCost, Self.multiClauseCuratedEOSCost)
                }
                // 連用形+副助詞(呼びさえ)で文が終わることはない(定数コメント参照。2894)
                if continuativeFocusNodeKeys.contains(nodes[idx].key) {
                    eosCost += Self.multiClauseContinuativeFocusWithoutSuruPenalty
                }
                // 形容動詞+だ と同じ読みの名詞(ラクダ)で文が終わるより 楽だ(定数コメント参照。3727)。
                // 読み全体がその名詞だけ(らくだ)のときと、助詞の直後(あれはラクダ/これもラクダ)は名詞のまま
                if nodes[idx].start > 0, naAdjectiveCopulaHomophoneNodeKeys.contains(nodes[idx].key),
                    !(backPointer[idx] >= 0 && nodes[backPointer[idx]].isKanaIdentity
                        && Self.multiClauseCaseParticleSurfacesID.contains(nodes[backPointer[idx]].surfaceID)) {
                    eosCost += Self.multiClauseNaAdjectiveCopulaHomophoneNounPenalty
                }
                // 読み全体が 名詞+や のとき(語だけを打ったとき)は、同じ区間に立つ 名詞+屋 の語の方(定数コメント参照。4269)。
                // 文の途中の 名詞+や で読みが終わる形(枯れた花や、黒い板壁や、庭の花や)は、後ろに名詞を続ける途中のことがあるので下げない。
                // 文の途中でも、名詞の前が 場所の名詞+の(近所の/駅前の/商店街の)か あの/この/その/どの なら店の話(定数コメント参照。4270)
                if !shopWordHeadNodeKeys.isEmpty, nodes[idx].surfaceID == SID.や, nodes[idx].isKanaIdentity,
                    backPointer[idx] >= 0, nodes[backPointer[idx]].end == nodes[idx].start,
                    shopWordHeadNodeKeys.contains(nodes[backPointer[idx]].key) {
                    let headIndex = backPointer[idx]
                    var isShopContext = nodes[headIndex].start == 0
                    let beforeHeadIndex = backPointer[headIndex]
                    if !isShopContext, beforeHeadIndex >= 0, nodes[beforeHeadIndex].isKanaIdentity {
                        let beforeHead = nodes[beforeHeadIndex]
                        if Self.multiClauseShopContextDeterminersID.contains(beforeHead.surfaceID) {
                            isShopContext = true
                        } else if beforeHead.surfaceID == SID.の, backPointer[beforeHeadIndex] >= 0,
                            Self.multiClauseShopContextPlaceNounsID.contains(nodes[backPointer[beforeHeadIndex]].surfaceID) {
                            isShopContext = true
                        }
                    }
                    if isShopContext {
                        eosCost += Self.multiClauseListingYaWithoutFollowingNounPenalty
                    }
                }
                var total = best[idx] + eosCost
                #if DEBUG
                if traceEdges {
                    print("MULTIEDGE \(nodes[idx].surface)→<EOS> total=\(total) (prev cum=\(best[idx]))")
                }
                #endif

                // 文末終助詞クラスタの最長一致ボーナス: かなー(3字) を なー(2字) より優先する
                // (こんないろかなー→色香+なー でなく 色+かなー。文末クラスタは最長で切るのが自然)。
                // 長さ×400 の差分なので、辞書語が明確に安い場合(ばか+なー 等)は逆転しない。
                if nodes[idx].surface == nodes[idx].reading,
                    Self.multiClauseFinalParticleReadings.contains(nodes[idx].reading) {
                    total -= nodes[idx].reading.count * 400
                }
                // 文末が終助詞クラスタ読み(かな/かも 等)なのに漢字表層(仮名/哉/鴨)なのは不自然。
                if Self.multiClauseFinalParticleReadings.contains(nodes[idx].reading),
                    nodes[idx].surface != nodes[idx].reading,
                    !nodes[idx].isCurated {
                    total += Self.multiClauseFinalParticleKanjiPenalty
                }
                // 文末 そう の全漢字表層(層/僧/草)への減点(定数コメント参照)。直前ノードの
                // 表層がひらがな終わり(ほとんど/たぶん/これも 等)に限定 — 漢字名詞直後は
                // 学生層/富裕層 等の生産的な複合なので減点しない(がくせいそう の防護)。
                // 連体の の の直後は名詞が続くのが自然(油の層/雲の層)なので減点しない。〜のそう を
                // 文末のかな そう で終える言い方はほぼ無い(あぶらのそう→油のそう が先頭で 層 が変種にも無かった。2840)
                if Self.multiClauseSentenceFinalAllKanjiPenaltyReadings.contains(nodes[idx].reading),
                    KanaKanjiConverter.isAllKanjiSurface(nodes[idx].surface),
                    !nodes[idx].isCurated,
                    backPointer[idx] >= 0,
                    nodes[backPointer[idx]].surface != "の",
                    let prevLast = nodes[backPointer[idx]].surface.unicodeScalars.last,
                    (0x3041...0x3096).contains(prevLast.value) {
                    total += Self.multiClauseFinalParticleKanjiPenalty
                }
                // 〜ので の直後で文末の しょう を漢字 1 語(章/省/小)にしない。なのでしょう が 文頭 な の高コストで
                // なので+章 になっていた(3341、ユーザ報告)。なので+しょう は な+の+でしょう の切り違え
                if nodes[idx].reading == "しょう",
                    KanaKanjiConverter.isAllKanjiSurface(nodes[idx].surface),
                    !nodes[idx].isCurated,
                    backPointer[idx] >= 0,
                    nodes[backPointer[idx]].surface.endsWithLiteral("ので") {
                    total += Self.multiClauseFinalParticleKanjiPenalty
                }
                let isParticleFinal = nodes[idx].surface == nodes[idx].reading
                    && (Self.multiClauseCaseParticleSurfaces.contains(nodes[idx].surface)
                        || Self.multiClauseFinalParticleReadings.contains(nodes[idx].reading))
                if total < bestTotal || (total == bestTotal && isParticleFinal && !bestIsParticleFinal) {
                    bestTotal = total
                    bestEndIndex = idx
                    bestIsParticleFinal = isParticleFinal
                }
            }
            guard bestEndIndex >= 0 else {
                return nil
            }

            // --- 6. バックトラック(ノード列を保持) ---
            var pathIndices: [Int] = []
            var idx = bestEndIndex
            while idx >= 0 {
                pathIndices.append(idx)
                idx = backPointer[idx]
            }
            pathIndices.reverse()
            return (best, backPointer, bestTotal, bestEndIndex, pathIndices)
        }
        Self.multiClausePhaseProbe?("表・前計算")
        // --- 前の打鍵の経路選びの使い回し(定義コメント参照。4065) ---
        // 語の指紋: 経路の点を決める語の中身(表記・読み・語の値段・印・語ごとの表の値)と、読み全体から集める一覧に入っているか
        let reuseMargin = Self.multiClauseViterbiReuseMargin
        let reuseEligible = Self.multiClauseViterbiReuseEnabled && literalKatakanaRuns.isEmpty && n > reuseMargin
            && !nodes.contains(where: { $0.end - $0.start > 12 })
        let reuseContextKey = "\(systemCandidateMode)|\(minReadingCountOverride ?? -1)|\(contextWord ?? "")|\(precedingCharacter.map { String($0) } ?? "")"
        let reuseGlobalSignature = "\(hasSentenceInitialDeVerb)|\(hasScriptedDictWordFromStart)|\(hasInflectionDerivedWordFromStart)|\(sentenceInitialHaSuruNegation)|\(sentenceInitialDegreeNounBeforeNo)"
        let reuseFingerprints: [String] = reuseEligible ? nodes.indices.map { index in
            let node = nodes[index]
            let reading = node.reading
            let scriptedFlags = [
                readingsWithScriptedDictWord.contains(reading),
                readingsWithScriptedDictWord.contains(String(reading.dropFirst())),
                readingsWithScriptedDictWord.contains(String(reading.suffix(3))),
                readingsWithScriptedDictWord.contains(String(reading.prefix(2))),
            ].map { $0 ? "1" : "0" }.joined()
            return [
                node.key, reading, node.boundHeadSurface ?? "-",
                "\(node.isDictWord)\(node.isCurated)\(node.isInflectionDerived)\(node.isDictionaryFormPredicate)\(node.isSeedListed)\(node.boundHeadIsSupplementalLoanword)",
                "\(node.wordCost ?? -1)", "\(node.minWordCost ?? -1)",
                auxTailByNode[index] ?? "-", kanaOrthodoxDemotedByNode[index] ? "k" : "-", personNameKindByNode[index] ?? "-",
                preferredInflectedNodeKeys.contains(node.key) ? "p" : "-",
                "\(seedOrderNounNodeBonuses[node.key] ?? 0)", "\(singleTopLeadNodeBonuses[node.key] ?? 0)",
                supplementalLoanwordNodeKeys.contains(node.key) ? "s" : "-",
                objectVerbCollocationNounSurfaces.contains(node.surface) ? "o" : "-",
                scriptedFlags,
            ].joined(separator: "\u{1F}")
        } : []
        var reuseSeed: (best: [Int], backPointer: [Int], boundary: Int)? = nil
        if reuseEligible {
            let candidates = withStateLock { multiClauseViterbiReuses }
            var bestCandidate: (reuse: MultiClauseViterbiReuse, common: Int)? = nil
            for reuse in candidates where reuse.contextKey == reuseContextKey && reuse.globalSignature == reuseGlobalSignature {
                var common = 0
                let limit = min(reuse.chars.count, n)
                while common < limit, reuse.chars[common] == chars[common] {
                    common += 1
                }
                if common > (bestCandidate?.common ?? 0) {
                    bestCandidate = (reuse, common)
                }
            }
            if let (reuse, common) = bestCandidate, common - reuseMargin >= 1 {
                let boundary = common - reuseMargin
                var matched = reuse.nodesEndingAt.count > boundary
                    && Array(reuse.lmKnownWordCrossesBoundary.prefix(boundary + 1)) == Array(lmKnownWordCrossesBoundary.prefix(boundary + 1))
                    && reuse.countryNameStartPositions.filter({ $0 <= boundary }) == countryNameStartPositions.filter({ $0 <= boundary })
                    && reuse.placeNameStartPositions.filter({ $0 <= boundary }) == placeNameStartPositions.filter({ $0 <= boundary })
                var oldByNew = [Int](repeating: -1, count: nodes.count)
                var newByOld = [Int](repeating: -1, count: reuse.fingerprints.count)
                if matched {
                    boundaryLoop: for position in 1...boundary {
                        let current = nodesEndingAt[position]
                        let previous = reuse.nodesEndingAt[position]
                        guard current.count == previous.count else {
                            matched = false
                            break boundaryLoop
                        }
                        for (newIndex, oldIndex) in zip(current, previous) {
                            guard reuseFingerprints[newIndex] == reuse.fingerprints[oldIndex] else {
                                matched = false
                                break boundaryLoop
                            }
                            oldByNew[newIndex] = oldIndex
                            newByOld[oldIndex] = newIndex
                        }
                    }
                }
                if matched {
                    var seededBest = Array(repeating: infinity, count: nodes.count)
                    var seededBack = Array(repeating: -1, count: nodes.count)
                    for newIndex in nodes.indices where oldByNew[newIndex] >= 0 {
                        let oldIndex = oldByNew[newIndex]
                        seededBest[newIndex] = reuse.best[oldIndex]
                        let oldBack = reuse.backPointer[oldIndex]
                        if oldBack >= 0 {
                            guard newByOld[oldBack] >= 0 else {
                                matched = false
                                break
                            }
                            seededBack[newIndex] = newByOld[oldBack]
                        }
                    }
                    if matched {
                        reuseSeed = (seededBest, seededBack, boundary)
                    }
                }
            }
        }
        var solvedResult = solveViterbi(allowedStartNodeIndex: nil, reuseSeed: reuseSeed)
        #if DEBUG
        if reuseSeed != nil {
            Self.multiClauseViterbiReuseHits += 1
            if Self.multiClauseViterbiReuseVerification {
                let full = solveViterbi(allowedStartNodeIndex: nil)
                if full?.best != solvedResult?.best || full?.backPointer != solvedResult?.backPointer
                    || full?.pathIndices != solvedResult?.pathIndices {
                    let firstDiff = nodes.indices.first { full?.best[$0] != solvedResult?.best[$0] || full?.backPointer[$0] != solvedResult?.backPointer[$0] }
                    let detail = firstDiff.map { "\(nodes[$0].key) best \(solvedResult?.best[$0] ?? -1)→\(full?.best[$0] ?? -1)" } ?? "path"
                    Self.multiClauseViterbiReuseMismatches.append("\(normalized) boundary=\(reuseSeed?.boundary ?? 0) \(detail)")
                    solvedResult = full
                }
            }
        }
        #endif
        if reuseEligible, let solvedResult {
            let entry = MultiClauseViterbiReuse(
                contextKey: reuseContextKey, chars: chars, globalSignature: reuseGlobalSignature,
                fingerprints: reuseFingerprints, nodesEndingAt: nodesEndingAt,
                lmKnownWordCrossesBoundary: lmKnownWordCrossesBoundary,
                countryNameStartPositions: countryNameStartPositions, placeNameStartPositions: placeNameStartPositions,
                best: solvedResult.best, backPointer: solvedResult.backPointer
            )
            withStateLock {
                multiClauseViterbiReuses.removeAll { $0.chars == chars && $0.contextKey == reuseContextKey }
                multiClauseViterbiReuses.append(entry)
                if multiClauseViterbiReuses.count > Self.multiClauseViterbiReuseLimit {
                    multiClauseViterbiReuses.removeFirst()
                }
            }
        }
        guard let solved = solvedResult else {
            return []
        }
        var best = solved.best
        var backPointer = solved.backPointer
        var bestTotal = solved.bestTotal
        var pathIndices = solved.pathIndices
        Self.multiClausePhaseProbe?("DP")

        // 末尾が助詞 1 字のとき、助詞を除いた部分(先頭)だけで最良になる語に揃える(3424)。上の 2720 は先頭が 1 語の
        // ときだけで、いい+感じ のような合成の先頭では いいかんじ→いい感じ が いいかんじの→いい漢字の になっていた
        // (漢字→の 954 ≪ 感じ→の 2048 の Wikipedia の偏り)。同じ DP の結果から「先頭だけで終わる」最良ノードを求め、
        // 助詞の直前のノードと食い違って、その語を通る経路との差が小さいときだけ差し替える
        if n >= 3, let tailChar = chars.last, Self.multiClauseSingleTopParticleTails.contains(tailChar),
            pathIndices.count >= 2, let lastIdx = pathIndices.last,
            nodes[lastIdx].start == n - 1, nodes[lastIdx].isKanaIdentity {
            let leadEnd = n - 1
            let pathLeadIdx = pathIndices[pathIndices.count - 2]
            var leadBestIdx = -1
            var leadBestTotal = infinity
            for idx in nodesEndingAt[leadEnd] where best[idx] < infinity {
                wineCapExemptForCurrentNode = false
                let eosCost = transitionCost(
                    prev: nodes[idx].surface,
                    prevAuxTail: auxTailByNode[idx],
                    surface: Self.multiClauseEOSMarker,
                    reading: "",
                    prevID: nodes[idx].surfaceID,
                    prevAuxTailID: auxTailIDByNode[idx],
                    surfaceID: SID.EOS,
                    readingID: SID.empty,
                    isSeedListed: false,
                    minWordCostKnown: true,
                    surfaceMinWordCost: nil,
                    isDictWord: true,
                    isCurated: false,
                    isInflectionDerived: false,
                    prevReading: nodes[idx].reading
                )
                if best[idx] + eosCost < leadBestTotal {
                    leadBestTotal = best[idx] + eosCost
                    leadBestIdx = idx
                }
            }
            // 2720 と同じ除外: 時相名詞(昨日/最近 等。手調整済み)と、先頭の語+この助詞の bigram が未観測の形
            // (最近が=LM が構造的に否定している)は差し替えない
            if leadBestIdx >= 0, leadBestIdx != pathLeadIdx,
                !nodes[leadBestIdx].isKanaIdentity,
                nodes[leadBestIdx].start == nodes[pathLeadIdx].start,
                // 助詞の直前が述語(辞書形/派生)なら差し替えない。名詞+助詞(感じ+の)の整合が目的で、述語+と(条件の 押すと)を
                // 「名詞+EOS の方が安い」という理由で名詞に替えると ぷらすおすと が プラス雄と になっていた(ユーザ報告 3640)
                !((nodes[pathLeadIdx].isDictionaryFormPredicate || nodes[pathLeadIdx].isInflectionDerived)
                    && !(nodes[leadBestIdx].isDictionaryFormPredicate || nodes[leadBestIdx].isInflectionDerived)),
                Self.multiClauseConversationalTemporalNounUnigramCaps[nodes[leadBestIdx].surface] == nil,
                Self.multiClauseConversationalTemporalNounUnigramCaps[nodes[pathLeadIdx].surface] == nil,
                bigramCosts["\(nodes[leadBestIdx].surface)\t\(tailChar)"] != nil,
                let aligned = solveViterbi(allowedStartNodeIndex: nil, requiredNodeIndices: [leadBestIdx]),
                aligned.bestTotal - bestTotal <= Self.multiClauseLeadAloneBestBeforeParticleMaxLoss {
                best = aligned.best
                backPointer = aligned.backPointer
                bestTotal = aligned.bestTotal
                pathIndices = aligned.pathIndices
            }
        }

        // 並列動詞の表記整合(2771): かうかかわないか の最良が 買うか+飼わないか(か→飼わ の bigram だけ
        // 観測)のように、同じ読み語幹の動詞が2か所で別の漢字になった経路は、片方だけ bigram が
        // 引けた偶然の産物で、読み手には筋が通らない。両スパンに同じ漢字語幹の兄弟が揃うとき
        // (買う/飼う と 買わない/飼わない)は、漢字を揃えた2経路を必須ノード指定で再最適化し、
        // 安い方を最良、もう一方を第2候補、元の混在経路をその次に回す
        var coordinatedAlternatives: [(delta: Int, joined: String)] = []
        if pathIndices.count >= 3 {
            func kanjiStem(_ surface: String) -> String {
                String(surface.prefix { !("ぁ"..."ゖ").contains($0) && $0 != "ー" })
            }
            func isVerbLike(_ node: MultiClauseNode) -> Bool {
                node.isInflectionDerived || node.isDictionaryFormPredicate
            }
            outer: for posA in 0..<(pathIndices.count - 1) {
                let nodeA = nodes[pathIndices[posA]]
                guard isVerbLike(nodeA), nodeA.surface != nodeA.reading else { continue }
                let stemA = kanjiStem(nodeA.surface)
                guard !stemA.isEmpty, stemA.count < nodeA.surface.count, let readingHead = nodeA.reading.first else { continue }
                for posB in (posA + 1)..<pathIndices.count {
                    let nodeB = nodes[pathIndices[posB]]
                    guard isVerbLike(nodeB), nodeB.surface != nodeB.reading, nodeB.reading.first == readingHead else { continue }
                    let stemB = kanjiStem(nodeB.surface)
                    guard !stemB.isEmpty, stemB.count < nodeB.surface.count, stemA != stemB else { continue }
                    // 兄弟: A のスパンに 語幹B+同じ活用末尾、B のスパンに 語幹A+同じ活用末尾
                    let tailA = String(nodeA.surface.dropFirst(stemA.count))
                    let tailB = String(nodeB.surface.dropFirst(stemB.count))
                    guard let altAIdx = nodes.indices.first(where: {
                            nodes[$0].start == nodeA.start && nodes[$0].end == nodeA.end && nodes[$0].surface == stemB + tailA
                        }),
                        let altBIdx = nodes.indices.first(where: {
                            nodes[$0].start == nodeB.start && nodes[$0].end == nodeB.end && nodes[$0].surface == stemA + tailB
                        }) else {
                        continue
                    }
                    let keepA = solveViterbi(allowedStartNodeIndex: nil, requiredNodeIndices: [pathIndices[posA], altBIdx])
                    let keepB = solveViterbi(allowedStartNodeIndex: nil, requiredNodeIndices: [altAIdx, pathIndices[posB]])
                    let candidates = [keepA, keepB].compactMap { $0 }
                        .filter { $0.pathIndices.count >= 2 }
                        .sorted { $0.bestTotal < $1.bestTotal }
                    guard let newBest = candidates.first,
                        newBest.bestTotal - bestTotal <= Self.multiClauseCoordinatedVerbMaxDelta else {
                        continue
                    }
                    let mixedJoined = pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                    let mixedTotal = bestTotal
                    best = newBest.best
                    backPointer = newBest.backPointer
                    bestTotal = newBest.bestTotal
                    pathIndices = newBest.pathIndices
                    if candidates.count >= 2 {
                        let second = candidates[1]
                        coordinatedAlternatives.append((second.bestTotal - bestTotal, second.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()))
                    }
                    // 元の混在経路は揃えた2経路の後ろへ(delta は第2候補の直後に固定)
                    let mixedDelta = (coordinatedAlternatives.last?.delta ?? (bestTotal - mixedTotal)) + Self.multiClauseSeedOrderVariantStep
                    coordinatedAlternatives.append((mixedDelta, mixedJoined))
                    break outer
                }
            }
        }
        // 第2候補: 先頭文節が seed 先頭なら、seed 2番目の表層で始まる最良経路を残りごと再最適化して作る
        // (こうしゅうのかひ: 甲州の果皮 の次に 講習の可否。1文節差し替えの変種では 講習の果皮 しか作れない。2736)
        // 対象は先頭・次順位とも漢字の内容語(甲州/講習)に限る。かな識別との入れ替え(そこ/其処、水/みず、
        // 日本/にほん)や など/等 まで作ると、LM の1文節変種(そこで産んだ 等)を押し出して退行した
        var leadAlternativeJoined: String? = nil
        var leadAlternativeDelta = 0
        if pathIndices.count >= 2 {
            let lead = nodes[pathIndices[0]]
            if containsKanji(lead.surface),
                let seedList = KanaKanjiSeedDictionary.seed[lead.reading], seedList.first == lead.surface, seedList.count >= 2,
                containsKanji(seedList[1]),
                // サ変名詞+される/した… の先頭を、サ変でない seed 2 番目(香信)に差し替えない(3067)
                !(lead.end < n && store.isSuruNoun(reading: lead.reading, candidate: lead.surface)
                    && Self.readingStartsWithSuruCluster(Self.spanString(chars, lead.end..<n))
                    && !store.isSuruNoun(reading: lead.reading, candidate: seedList[1])),
                let altIdx = nodes.firstIndex(where: { $0.start == lead.start && $0.end == lead.end && $0.surface == seedList[1] }),
                let alternative = solveViterbi(allowedStartNodeIndex: altIdx), alternative.pathIndices.count >= 2,
                alternative.bestTotal - bestTotal <= Self.multiClauseLeadAlternativeMaxDelta {
                let altJoined = alternative.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                if altJoined != normalized {
                    leadAlternativeJoined = altJoined
                    // 1文節の seed 順変種と同じ刻み(順位×step)に揃える。実差がそれより小さければ実差
                    leadAlternativeDelta = min(alternative.bestTotal - bestTotal, Self.multiClauseSeedOrderVariantStep)
                }
            }
        }
        // 先頭の カタカナ語が 助詞 も を呑んだ読み(もでる→モデル、ユーザ報告 3598: もでるようになったよ)は、
        // も を離した経路(も出る様…)も 第2候補群に残す。カタカナ語が最良でも、読みが も+用言 に割れる入力は日常的にある。
        // 先頭が も の 1 文字ノードを必須にして再最適化し、delta は 1 文節変種(100 刻み)より後ろの固定値にする
        var moSplitAlternativeJoined: String? = nil
        if pathIndices.count >= 2 {
            let lead = nodes[pathIndices[0]]
            if lead.start == 0, lead.reading.startsWithLiteral("も"), lead.reading.count >= 3, Self.isKatakanaString(lead.surface),
                let moIdx = nodes.firstIndex(where: { $0.start == 0 && $0.end == 1 && $0.surface == "も" }),
                let alternative = solveViterbi(allowedStartNodeIndex: nil, requiredNodeIndices: [moIdx]),
                alternative.pathIndices.count >= 2,
                alternative.bestTotal - bestTotal <= Self.multiClauseMoSplitAlternativeMaxDelta {
                let altJoined = alternative.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                if altJoined != normalized, altJoined != pathIndices.map({ nodes[$0].surface }).joinedMultiClauseSurfaces() {
                    moSplitAlternativeJoined = altJoined
                }
            }
        }
        // いつ+つ で始まる動詞 を選んだとき、数の いつつ(5つ/五つ)で読んだ経路も 2 番めに残す(定数コメント参照。4269)。
        // いつつかった は いつ使った と 5つ買った のどちらもある。変種は 1 文節の差し替えだけなので、区切りの違う経路は作り直して足す
        var itsuNumeralAlternativeJoined: String? = nil
        if !interrogativeItsuNumeralStarts.isEmpty, pathIndices.count >= 2 {
            for position in 0..<(pathIndices.count - 1) {
                let lead = nodes[pathIndices[position]]
                let follower = nodes[pathIndices[position + 1]]
                guard lead.surfaceID == SID.いつ, lead.isKanaIdentity, interrogativeItsuNumeralStarts.contains(lead.start),
                    follower.reading.first == "つ", follower.isInflectionDerived || follower.isDictionaryFormPredicate else { continue }
                var bestAlternative: (total: Int, joined: String)? = nil
                for (index, node) in nodes.enumerated() where node.start == lead.start && node.end == lead.start + 3
                    && node.reading.isLiteral("いつつ") && (node.surface.isLiteral("5つ") || node.surface.isLiteral("五つ")) {
                    guard let alternative = solveViterbi(allowedStartNodeIndex: nil, requiredNodeIndices: [index]) else { continue }
                    let altJoined = alternative.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                    if altJoined != normalized, alternative.bestTotal < (bestAlternative?.total ?? Int.max) {
                        bestAlternative = (alternative.bestTotal, altJoined)
                    }
                }
                itsuNumeralAlternativeJoined = bestAlternative?.joined
                break
            }
        }
        // 助詞を呑んだ派生動詞の代替経路(2771): 名詞直後の活用派生ノードの読みが格助詞で始まる
        // (数分+出直してた の でなおしてた、明日+出直します 等)とき、そのノードを外して再最適化した
        // 経路(数分+で+直してた)を第2候補群に加える。数分 は Sudachi では 数+分 に割れ LM に無く
        // 数分→で の bigram が引けないため、助詞の backoff 500 ぶんだけ で 分割が負けていた(397差)。
        // 意味(数分で直す / 明日出直す)は LM では判定できないのでコストは動かさず、両方を提示する。
        // 変種は1文節差し替えしか作らないため、区切りの違う経路はこの再最適化でしか出せない
        // 〜始め の活用派生(打ち始め)が最良のとき、語幹と はじめ の間で区切った経路(うち+初め)も第2候補群に残す(3740、ユーザ指定:
        // うちはじめは は 打ち始めは が先頭で、前に出ていた うち初めは も残す)。変種は 1 文節の差し替えしか作らないので、
        // 区切りの違う経路はこの再最適化でしか出せない
        var hajimeSplitAlternative: (joined: String, delta: Int)? = nil
        for nodeIdx in pathIndices {
            let node = nodes[nodeIdx]
            guard node.isInflectionDerived, node.surface.count >= 3, node.surface.endsWithLiteral("始め"),
                node.reading.count >= 4, node.reading.endsWithLiteral("はじめ") else { continue }
            if let alternative = solveViterbi(allowedStartNodeIndex: nil, forcedBoundary: node.end - 3),
                alternative.bestTotal - bestTotal <= Self.multiClauseVariantMaxDelta {
                let altJoined = alternative.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                if altJoined != normalized, altJoined != pathIndices.map({ nodes[$0].surface }).joinedMultiClauseSurfaces() {
                    hajimeSplitAlternative = (altJoined, max(1, alternative.bestTotal - bestTotal))
                }
            }
            break
        }
        var particleSplitAlternativeJoined: String? = nil
        var particleSplitAlternativeDelta = 0
        if pathIndices.count >= 2 {
            for pos in 1..<pathIndices.count {
                let node = nodes[pathIndices[pos]]
                let prevNode = nodes[pathIndices[pos - 1]]
                // 対象ノード: 辞書語か活用派生(出直してた/出直し)で読みが格助詞で始まるもの。
                // 前ノードは名詞など(かな素通り・助詞は除く。数分 は数詞合成で派生扱いなので派生も許す)
                guard node.isInflectionDerived || node.isDictWord,
                    !node.isKanaIdentity,
                    node.reading.count >= 3,
                    let head = node.reading.first,
                    Self.multiClauseSwallowedParticleHeads.contains(head),
                    !prevNode.isKanaIdentity || prevNode.isCurated,
                    !Self.multiClauseCaseParticleSurfaces.contains(prevNode.surface),
                    let alternative = solveViterbi(allowedStartNodeIndex: nil, forcedBoundary: node.start + 1),
                    alternative.pathIndices.count > pathIndices.count,
                    alternative.bestTotal - bestTotal <= Self.multiClauseSwallowedParticleAlternativeMaxDelta else {
                    continue
                }
                // 代替経路が実際に「その位置で助詞に割れ、続きが語(辞書語/派生。かな素通りの断片でない)」
                // であることを確認する(家電話→家+で+んわ のような断片経路は出さない)
                let altSurfaces = alternative.pathIndices.map { nodes[$0].surface }
                guard let splitPos = alternative.pathIndices.firstIndex(where: { nodes[$0].start == node.start }),
                    splitPos + 1 < alternative.pathIndices.count,
                    nodes[alternative.pathIndices[splitPos]].surface == String(head),
                    nodes[alternative.pathIndices[splitPos]].reading == String(head) else {
                    continue
                }
                let afterParticle = nodes[alternative.pathIndices[splitPos + 1]]
                guard afterParticle.isDictWord || afterParticle.isInflectionDerived || afterParticle.isCurated,
                    afterParticle.surface != afterParticle.reading || afterParticle.isCurated else {
                    continue
                }
                let altJoined = altSurfaces.joinedMultiClauseSurfaces()
                guard altJoined != normalized else {
                    break
                }
                // 期間の名詞(数分/3時間/2週間…)+で は「その期間で〜する」の定型で、期間名詞の直後に
                // 出直す/取る 等の動詞が助詞なしで続く読みはほぼ無い。この場合だけ割った側を最良にし、
                // 元の経路を第2候補へ(数分で直してた。ユーザ指定 2772)。時点の名詞(明日/来週)は
                // 明日出直します が自然なので従来どおり
                // 動作名詞(サ変。長押し/タップ/操作)+で も「その操作で〜する」の手段の定型で、
                // 動作名詞の直後に外来語が助詞なしで続く複合(長押しデコード)より優勢。
                // 長押しでコードが分かる が 長押しデコードが に負けていた(2859、抜き取り検査)
                let prevIsMeansNoun = head == "で"
                    && (Self.isDurationNounSurface(prevNode.surface)
                        || store.isSuruNoun(reading: prevNode.reading, candidate: prevNode.surface))
                if prevIsMeansNoun {
                    let originalJoined = pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                    best = alternative.best
                    backPointer = alternative.backPointer
                    bestTotal = alternative.bestTotal
                    pathIndices = alternative.pathIndices
                    // 元の経路(数分出直してた)は第2候補に固定する(同スパン派生の 治した/療した は delta 0 で並ぶため)
                    particleSplitAlternativeJoined = originalJoined
                    particleSplitAlternativeDelta = Int.min / 2
                } else {
                    particleSplitAlternativeJoined = altJoined
                    particleSplitAlternativeDelta = alternative.bestTotal - bestTotal
                }
                break
            }
        }
        // た形 1 ノード(結んだ)/たて複合 1 ノード(濡れたて)の区間を割った代替経路(3537): 辞書形述語+んだ(蒸す+んだけど)、
        // た形+残り(濡れた+手で)は区切りが違うので 1 文節差し替えの変種では作れない。必須ノード付きで再最適化し、
        // seed 順変種と同じ刻みで第2候補群に出す(コストは動かさない。ゆでてからむすんだけど/ぬれたてで、ユーザ報告)
        // 最良経路の お/ご(1 字のかな)+連用形(送り)を、同じ区間・同じ表層の丁寧接頭辞ノード(お送り)に差し替える(3632)。
        // 表層は変わらず、変種の軸が 送り の兄弟(贈り。delta 4286 で変種から落ちる)でなく お送り の区間(お贈り/大栗)になる。
        // お+送り は お→送り の連接(3083)で合成ノードより 37 だけ安く、おおくりください に お贈りください が並ばなかった。
        // DP の減点で揃えると ご+自宅(御自宅 が勝つ)や お+酒(お避け が勝つ)まで動くので、経路を決めたあとに差し替える
        do {
            var merged = pathIndices
            var pos = 0
            var changed = false
            while pos + 1 < merged.count {
                let lead = nodes[merged[pos]]
                let stem = nodes[merged[pos + 1]]
                if lead.isKanaIdentity, lead.reading.count == 1, lead.surface.isLiteral("お") || lead.surface.isLiteral("ご"),
                    politePrefixSplitStemKeys.contains(stem.key),
                    let mergedIndex = nodes.indices.first(where: {
                        nodes[$0].start == lead.start && nodes[$0].end == stem.end && nodes[$0].surface == lead.surface + stem.surface
                    }) {
                    merged.replaceSubrange(pos...(pos + 1), with: [mergedIndex])
                    changed = true
                }
                pos += 1
            }
            if changed {
                pathIndices = merged
            }
        }
        var taFormSplitAlternatives: [(delta: Int, joined: String)] = []
        do {
            let bestJoined = pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
            for pos in 0..<pathIndices.count {
                let node = nodes[pathIndices[pos]]
                guard node.isInflectionDerived, containsKanji(node.surface), node.reading.count >= 4 else { continue }
                var requiredIdx: Int? = nil
                if node.reading.endsWithLiteral("んだ") {
                    requiredIdx = nodes.indices.first(where: {
                        nodes[$0].start == node.start && nodes[$0].end == node.end - 2
                            && nodes[$0].isDictionaryFormPredicate && containsKanji(nodes[$0].surface)
                    })
                } else if node.reading.endsWithLiteral("たて"), node.end < n {
                    requiredIdx = nodes.indices.first(where: {
                        nodes[$0].start == node.start && nodes[$0].end == node.end - 1
                            && nodes[$0].isInflectionDerived && nodes[$0].reading.endsWithLiteral("た") && containsKanji(nodes[$0].surface)
                    })
                }
                guard let requiredIdx,
                    let alternative = solveViterbi(allowedStartNodeIndex: nil, requiredNodeIndices: [requiredIdx]),
                    alternative.bestTotal - bestTotal <= Self.multiClauseTaFormSplitAlternativeMaxDelta else {
                    continue
                }
                let altJoined = alternative.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                guard altJoined != normalized, altJoined != bestJoined,
                    !taFormSplitAlternatives.contains(where: { $0.joined == altJoined }) else {
                    continue
                }
                // たて複合が LM 未収録(濡れたて)なら、た形+名詞(濡れた手で)を最良にして元の経路を第2候補に(ユーザ指定 3553)。
                // 出来たて/焼きたて のような常用の たて複合は LM にあるので従来どおり
                // seed の先頭に置いた たて複合(開けたて)は人が選んだ語なので割らない(3799、ユーザ指定: あけたてのほうが が 開けた手の方が だった)
                if node.reading.endsWithLiteral("たて"), unigramCosts[node.surface] == nil,
                    KanaKanjiSeedDictionary.seed[node.reading]?.first != node.surface {
                    let originalJoined = bestJoined
                    best = alternative.best
                    backPointer = alternative.backPointer
                    bestTotal = alternative.bestTotal
                    pathIndices = alternative.pathIndices
                    taFormSplitAlternatives.append((Int.min / 2, originalJoined))
                    break
                }
                // 同区間の 1 文節変種(かな 茹で/掬んだ)より前の 2 番目に(ユーザ指定 3553)。seed 順変種の刻み(100)の手前
                taFormSplitAlternatives.append((-1, altJoined))
            }
        }
        // かなの 1 語(さらに=副詞)を 名詞+助詞(皿+に)に割った代替経路(ユーザ報告 3840: おなじさらに に 同じ皿に が出なかった)。
        // 区切りが違うので 1 文節差し替えの変種では作れない。名指しの読み(multiClauseKanaWordNounParticleSplitReadings)だけ、
        // 必須ノード付きで再最適化して第 2 候補群に出す(コストは動かさない。再最適化は 1 回ぶん重いので一律にはしない)
        for pos in 0..<pathIndices.count {
            let node = nodes[pathIndices[pos]]
            guard node.isKanaIdentity, Self.multiClauseKanaWordNounParticleSplitReadings.contains(node.reading) else { continue }
            let nounIndex = nodesStartingAt[node.start]
                .filter { nodes[$0].end == node.end - 1 && !nodes[$0].isKanaIdentity && containsKanji(nodes[$0].surface) }
                .min { best[$0] < best[$1] }
            guard let nounIndex,
                let alternative = solveViterbi(allowedStartNodeIndex: nil, requiredNodeIndices: [nounIndex]),
                alternative.bestTotal - bestTotal <= Self.multiClauseTaFormSplitAlternativeMaxDelta else {
                continue
            }
            let altJoined = alternative.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
            let bestJoined = pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
            guard altJoined != normalized, altJoined != bestJoined,
                !taFormSplitAlternatives.contains(where: { $0.joined == altJoined }) else {
                continue
            }
            taFormSplitAlternatives.append((-1, altJoined))
        }
        // 文頭の裸の助詞に割った代替経路(3142): 最良経路の先頭が「文頭から丸ごと読んだ活用形」
        // (入った=はいった)で、その読みが文頭助詞で始まるときは、助詞に割った経路(は+行った)も
        // 第2候補群に出す。どちらの読みかは文脈次第(直前に名詞を確定していれば は+行った)なので、
        // コストは動かさず両方を提示する。同スパンの兄弟(言った)も1つだけ添える(ユーザー指定 3142)
        var bosParticleSplitAlternatives: [String] = []
        if let firstIndex = pathIndices.first {
            let first = nodes[firstIndex]
            // 先頭がかな正書の辞書語(もの)で、助詞に割ると活用派生の述語が立つ読み(も+飲めんやろ)も同じ(3493)。
            // ものめんやろ は もの+面+やろ だけで、文の途中から打った も飲めんやろ が候補に無かった(ユーザ報告)。
            // こちらは割った直後が活用派生(飲めん)のときだけ(辞書語まで許すと は+何か のような雑音が増える)
            let firstIsKanaDictWord = first.isDictWord && first.isKanaIdentity && first.end >= 2
            if first.start == 0,
                (first.isInflectionDerived && !first.isKanaIdentity && first.end >= 3) || firstIsKanaDictWord,
                let head = first.reading.first,
                Self.multiClauseBOSParticleSplitAlternativeHeads.contains(String(head)),
                let alternative = solveViterbi(allowedStartNodeIndex: nil, forcedBoundary: 1),
                alternative.pathIndices.count >= 2,
                alternative.bestTotal - bestTotal <= Self.multiClauseBOSParticleSplitAlternativeMaxDelta {
                let particleNode = nodes[alternative.pathIndices[0]]
                let verbIndex = alternative.pathIndices[1]
                let verbNode = nodes[verbIndex]
                if particleNode.surface == String(head), particleNode.reading == String(head),
                    firstIsKanaDictWord ? verbNode.isInflectionDerived : (verbNode.isInflectionDerived || verbNode.isDictWord),
                    !verbNode.isKanaIdentity, verbNode.surface != verbNode.reading {
                    var surfaces = alternative.pathIndices.map { nodes[$0].surface }
                    let joinedAlt = surfaces.joinedMultiClauseSurfaces()
                    let bestJoined = pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                    if joinedAlt != bestJoined {
                        bosParticleSplitAlternatives.append(joinedAlt)
                        // 助詞直後の同スパン兄弟(行った→言った)を、その経路での累積コスト順に1つ
                        let sibling = nodesStartingAt[verbNode.start]
                            .filter { index in
                                let candidate = nodes[index]
                                return index != verbIndex && candidate.end == verbNode.end
                                    && candidate.surface != verbNode.surface
                                    && !candidate.isKanaIdentity
                                    && candidate.surface != candidate.reading
                                    && alternative.best[index] < infinity
                            }
                            .min { alternative.best[$0] < alternative.best[$1] }
                        if let sibling {
                            surfaces[1] = nodes[sibling].surface
                            let siblingJoined = surfaces.joinedMultiClauseSurfaces()
                            if siblingJoined != bestJoined {
                                bosParticleSplitAlternatives.append(siblingJoined)
                            }
                        }
                    }
                }
            }
        }
        // 文中の と+し で終わる最良経路(目標とし。2801 の減点除外で通るようになった)の代替(2802):
        // 同じ とし スパンを 1 ノードで覆う漢字辞書語(都市/年)を強制して再最適化した経路を第2候補群に
        // 加える。変種は 1 文節差し替えしか作らないため、2 ノード(と+し)→1 ノード(都市)の区切り違いは
        // ここでしか出せず、目標とし の次に 目標都市 が無くなっていた
        var toShiMergedAlternativeJoined: String? = nil
        var toShiMergedAlternativeDelta = 0
        if pathIndices.count >= 3 {
            let last = nodes[pathIndices[pathIndices.count - 1]]
            let prev = nodes[pathIndices[pathIndices.count - 2]]
            if last.end == n, last.surface.isLiteral("し"), last.reading.isLiteral("し"),
                prev.surface.isLiteral("と"), prev.reading.isLiteral("と"), prev.start > 0,
                let mergedIdx = nodesStartingAt[prev.start].first(where: {
                    nodes[$0].end == n && nodes[$0].isDictWord && containsKanji(nodes[$0].surface)
                        && unigramCosts[nodes[$0].surface] != nil
                }),
                let alternative = solveViterbi(allowedStartNodeIndex: nil, requiredNodeIndices: [mergedIdx]),
                alternative.bestTotal - bestTotal <= Self.multiClauseToShiMergedAlternativeMaxDelta {
                let altJoined = alternative.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                if altJoined != normalized {
                    toShiMergedAlternativeJoined = altJoined
                    toShiMergedAlternativeDelta = alternative.bestTotal - bestTotal
                }
            }
        }
        // かな断片の連鎖を 1 ノードの活用派生で覆う代替経路(3251): 最良経路の末尾側に、助詞でないかな識別ノードが
        // 2 つ以上続く区間(に+つき+まし+た の つき/まし/た、に+つい+た の つい/た)があるとき、同じ区間を 1 ノードで
        // 覆う活用派生(付きました/着きました/付いた)を強制して再最適化した経路を第2候補群に加える。
        // Wikipedia の につきまして/つい(副詞)+た の統計でかな断片の連鎖が派生ノード(助詞直後の定額 5000)に
        // 19〜1900 差で勝ち、東京につきました に漢字の候補が 1 つも並ばなかった(ユーザ報告)。
        // 変種は 1 文節差し替えしか作らないため、区切りの違う経路はこの再最適化でしか出せない
        // 昇格(3252): 区間に助動詞のかな断片(た/て/まし/ます 等)が含まれ、かつ先頭断片のかな(つき/つい)が LM で
        // 漢字の語幹(着き/付い)より優位でないときは、1 ノードの派生の経路を最良にし、元のかな経路を第2候補に固定する
        // (東京に着きました/東京に着いた が先頭。ユーザ指定)。かなが正書の動詞(いました/してました)は LM 優位で残る
        var kanaRunMergedAlternatives: [(delta: Int, joined: String)] = []
        var kanaRunPromotedOriginalJoined: String? = nil
        if pathIndices.count >= 3 {
            func isKanaFragment(_ node: MultiClauseNode) -> Bool {
                node.isKanaIdentity && !node.isCurated
                    && !Self.multiClauseCaseParticleSurfaces.contains(node.surface)
            }
            var pos = pathIndices.count - 1
            while pos >= 1 {
                guard isKanaFragment(nodes[pathIndices[pos]]) else {
                    pos -= 1
                    continue
                }
                var runStart = pos
                while runStart > 0, isKanaFragment(nodes[pathIndices[runStart - 1]]) {
                    runStart -= 1
                }
                if pos > runStart {
                    let spanStart = nodes[pathIndices[runStart]].start
                    let spanEnd = nodes[pathIndices[pos]].end
                    // 活用派生ノードだけが対象(seed 先頭の活用形は add() の dedupe で派生の印を合流済み)。
                    // seed 掲載を先に(seed 順=単文節の並び)
                    let merged = nodesStartingAt[spanStart].filter {
                        nodes[$0].end == spanEnd && !nodes[$0].isKanaIdentity && nodes[$0].isInflectionDerived
                    }.sorted { (nodes[$0].isSeedListed ? 0 : 1) < (nodes[$1].isSeedListed ? 0 : 1) }
                    // 昇格の対象は「先頭断片+助動詞断片だけ」の連鎖(つき+まし+た / つい+た)。なんか+し+ない のように
                    // 途中に一般のかな語が挟まる連鎖や、区間の読みの seed 先頭がかな(かけて/したい=かなが正書)の区間は昇格しない
                    let runReading = Self.spanString(chars, spanStart..<spanEnd)
                    let runHasAuxFragment = pos > runStart
                        && (runStart + 1...pos).allSatisfy {
                            Self.multiClauseKanaRunAuxFragmentReadings.contains(nodes[pathIndices[$0]].reading)
                        }
                        && (KanaKanjiSeedDictionary.seed[runReading]?.first).map { $0 != runReading } ?? true
                    var promoted: (best: [Int], backPointer: [Int], bestTotal: Int, bestEndIndex: Int, pathIndices: [Int])? = nil
                    for idx in merged.prefix(Self.multiClauseInflectionTopK) {
                        guard let alternative = solveViterbi(allowedStartNodeIndex: nil, requiredNodeIndices: [idx]),
                            alternative.bestTotal - bestTotal <= Self.multiClauseSwallowedParticleAlternativeMaxDelta else {
                            continue
                        }
                        let altJoined = alternative.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                        if altJoined != normalized, !kanaRunMergedAlternatives.contains(where: { $0.joined == altJoined }) {
                            kanaRunMergedAlternatives.append((alternative.bestTotal - bestTotal, altJoined))
                        }
                        // 昇格は僅差(つきました: 19)に限る。DP の文脈規則(を→欠け の減点 3091 等)で大差がついた区間
                        // (かけて→欠けて、ついた→付いた 1444)は DP の判断を尊重し、変種に出すだけにする
                        if promoted == nil, runHasAuxFragment,
                            alternative.bestTotal - bestTotal <= Self.multiClauseKanaRunPromotionMaxDelta,
                            !Self.isKanaOrthographyVerbForm(reading: nodes[idx].reading, surface: nodes[idx].surface, store: store) {
                            promoted = alternative
                        }
                    }
                    if let promoted {
                        kanaRunPromotedOriginalJoined = pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                        kanaRunMergedAlternatives.removeAll { $0.joined == promoted.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces() }
                        best = promoted.best
                        backPointer = promoted.backPointer
                        bestTotal = promoted.bestTotal
                        pathIndices = promoted.pathIndices
                    }
                    break   // 末尾側の 1 区間だけ(再最適化のコストを抑える)
                }
                pos = runStart - 1
            }
        }
        // 文中の かなの格助詞+受身・可能の られ…(金+と+られる=かねとられる)の代替(3695): と+られる は 取られる を
        // かなで書いた形なので、最良経路(金とられるのかな)の次に、同じ区間を 1 ノードの活用派生(取られる)で覆った経路を置く
        // (ユーザ指定: 金とられるのかな→金取られるのかな の順)。格助詞はかな断片の連鎖(上の 3251)から外しているので、
        // ここで別に作る。派生が同点で複数あるとき(取られる/撮られる/採られる)はノードの並び(辞書順)の先を採る
        var particleRareruMergedAlternativeJoined: String? = nil
        if pathIndices.count >= 2 {
            for pos in 0..<(pathIndices.count - 1) {
                let particle = nodes[pathIndices[pos]]
                let auxiliary = nodes[pathIndices[pos + 1]]
                guard particle.start > 0, particle.isKanaIdentity, auxiliary.isKanaIdentity,
                    Self.multiClauseCaseParticleSurfaces.contains(particle.surface),
                    auxiliary.reading.startsWithLiteral("られ") else { continue }
                var chosen: (total: Int, joined: String)? = nil
                for idx in nodesStartingAt[particle.start]
                where nodes[idx].end == auxiliary.end && !nodes[idx].isKanaIdentity && nodes[idx].isInflectionDerived {
                    guard let alternative = solveViterbi(allowedStartNodeIndex: nil, requiredNodeIndices: [idx]),
                        alternative.bestTotal - bestTotal <= Self.multiClauseSwallowedParticleAlternativeMaxDelta,
                        alternative.bestTotal < (chosen?.total ?? Int.max) else { continue }
                    chosen = (alternative.bestTotal, alternative.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces())
                }
                if let chosen, chosen.joined != normalized {
                    particleRareruMergedAlternativeJoined = chosen.joined
                }
                break
            }
        }
        // 述語+接続助詞 から+の(きたからのつめたいかぜ: 来た+から+の)は非文で、から+の は名詞の後ろにしか来ない(北からの)。
        // 文頭の 来た が安く(700)、名詞 北 の経路に 629 差で勝っていた。から の最良の前は 1 つしか残らないので DP の辺では
        // 直せない。同じ区間を漢字の名詞で覆い から/の を残した経路を再最適化し、差が上限内なら最良を差し替える
        // (learningBOX 検査 3684 の [直す]、3696)
        if pathIndices.count >= 3 {
            for pos in 0..<(pathIndices.count - 2) {
                let predicate = nodes[pathIndices[pos]]
                let kara = nodes[pathIndices[pos + 1]]
                let no = nodes[pathIndices[pos + 2]]
                guard predicate.isInflectionDerived || predicate.isDictionaryFormPredicate,
                    kara.isKanaIdentity, kara.surface.isLiteral("から"), no.isKanaIdentity, no.surface.isLiteral("の") else { continue }
                var chosen: (best: [Int], backPointer: [Int], bestTotal: Int, bestEndIndex: Int, pathIndices: [Int])? = nil
                for idx in nodesStartingAt[predicate.start]
                where nodes[idx].end == predicate.end && nodes[idx].isDictWord && !nodes[idx].isInflectionDerived
                    && !nodes[idx].isDictionaryFormPredicate && containsKanji(nodes[idx].surface) {
                    guard let alternative = solveViterbi(allowedStartNodeIndex: nil,
                                                         requiredNodeIndices: [idx, pathIndices[pos + 1], pathIndices[pos + 2]]),
                        alternative.bestTotal - bestTotal <= Self.multiClausePredicateKaraNoNounAlternativeMaxDelta,
                        alternative.bestTotal < (chosen?.bestTotal ?? Int.max) else { continue }
                    chosen = alternative
                }
                if let chosen {
                    best = chosen.best
                    backPointer = chosen.backPointer
                    bestTotal = chosen.bestTotal
                    pathIndices = chosen.pathIndices
                }
                break
            }
        }
        // 文末の活用形が同点の兄弟(欠けなくなる/掛けなくなる/書けなくなる。どれも活用派生の定額で、直前も同じ)から選ばれたときは、
        // 単文節の先頭(書けなくなる)にそろえる(4010、ユーザ報告)。とかけなくなる/こうするとかけなくなる が と欠けなくなる だった。
        // 単文節の かけない/かけなくなる は 書け が先頭なのに、連文節は基底 かける の並び(欠け が先)のままで、同点はその順で決まっていた。
        // 同点のときだけ差し替える(加点・減点で差が付いている並びは変えない)。読み 4 字以上に限る(単文節を 1 回引くので)。
        // 格助詞 が/を/に/で/へ の直後は対象外(名詞+助詞+動詞 は連語の領分。歯がかけなくなる が 歯が書けなくなる になった)
        if pathIndices.count >= 2, let lastIndex = pathIndices.last,
            !Self.multiClauseFinalDerivedTieBreakExcludedPrevSurfaces.contains(nodes[pathIndices[pathIndices.count - 2]].surface) {
            let last = nodes[lastIndex]
            if last.isInflectionDerived, !last.isKanaIdentity, last.end == n,
                last.reading.count >= Self.multiClauseFinalDerivedTieBreakMinReadingCount {
                let tied = nodesStartingAt[last.start].filter { idx in
                    idx != lastIndex && nodes[idx].end == last.end && nodes[idx].isInflectionDerived && !nodes[idx].isKanaIdentity
                        && best[idx] == best[lastIndex] && backPointer[idx] == backPointer[lastIndex]
                }
                if !tied.isEmpty,
                    let singleTop = candidates(for: last.reading, limit: 1, systemCandidateMode: systemCandidateMode).first,
                    singleTop != last.surface,
                    let replacement = tied.first(where: { nodes[$0].surface == singleTop }) {
                    pathIndices[pathIndices.count - 1] = replacement
                }
            }
        }
        #if DEBUG
        // 時限トレース(2642): MULTI_TRACE=1 のときだけ、全ノードの累積コストと選択経路を吐く
        if traceEnabled {
            print("MULTITRACE reading=\(normalized) bestTotal=\(bestTotal)")
            for (i, node) in nodes.enumerated() where best[i] < infinity {
                let bp = backPointer[i] >= 0 ? nodes[backPointer[i]].surface : "BOS"
                print("MULTITRACE node[\(i)] \(node.reading)→\(node.surface) cum=\(best[i]) prev=\(bp)\(pathIndices.contains(i) ? " *PATH" : "")"
                    + " [d\(node.isDictWord ? 1 : 0)i\(node.isInflectionDerived ? 1 : 0)c\(node.isCurated ? 1 : 0)k\(node.isKanaIdentity ? 1 : 0)p\(node.isDictionaryFormPredicate ? 1 : 0)s\(node.isSeedListed ? 1 : 0) wc=\(node.wordCost.map(String.init) ?? "-")]")
            }
        }
        #endif
        guard pathIndices.count >= 2 else {
            return []   // 単文節は既存の単文節経路に任せる
        }
        // 読みの全体(または文末の終助詞を除いた全体)が 1 つの用言の活用形(直したい)なのに、最良が全部かなの分割
        // (なお+したい)のときも単文節に任せる(3764、ユーザ報告)。なおしたい/なおしたいなー は 単文節の並びが
        // 直したい・治したい・療したい・なおしたい と正しいのに、連文節のかな(なお+したい 7738 < 直したい 7200+文末)が
        // 先頭に差し込まれ、なお死体/なお支隊 が続いていた。
        // かなの分割が LM で観測されているとき(こう→し 158/そう→し/もう→し: こうしたい/もうしたい/こうして)は分割が本物なので
        // 対象外(抗したい/申したい が先頭になる)。用言の部分がかな 1 語(やった+ね)のときも対象外(演ったね になる)。
        // かなが正書として登録された語(やって+おいて/やって+ない+けど+ね)で始まる経路も対象外(候補なしになる)
        if !nodes[pathIndices[0]].isCurated, pathIndices.allSatisfy({ nodes[$0].isKanaIdentity }) {
            var stemEnd = n
            var stemNodeCount = pathIndices.count
            for index in pathIndices.reversed() {
                guard Self.multiClauseFinalParticleReadings.contains(nodes[index].reading) else {
                    break
                }
                stemEnd = nodes[index].start
                stemNodeCount -= 1
            }
            if stemNodeCount >= 2, nodes.contains(where: {
                $0.start == 0 && $0.end == stemEnd && $0.isInflectionDerived && containsKanji($0.surface)
            }) {
                let head = nodes[pathIndices[0]]
                let next = nodes[pathIndices[1]]
                let splitIsAttested = store.wordLMBigramCost(prev: head.surface, cur: next.surface) != nil
                    || (next.reading.startsWithLiteral("し") && store.wordLMBigramCost(prev: head.surface, cur: "し") != nil)
                if !splitIsAttested {
                    return []
                }
            }
        }

        var segments = pathIndices.map { nodes[$0].surface }
        // 仮定の接続助詞「なら」が述語直後で 奈良/楢/ナラ に漢字・カタカナ化した場合は
        // かな なら に是正する(買う奈良→買うなら)。連文節の best 分節は動詞を正しく取れて
        // いる(買う+奈良)ので、助詞区間の表層だけ差し替える。元の漢字版は変種に温存する。
        var conditionalNaraKanjiVariant: String? = nil
        if pathIndices.count >= 2 {
            let lastNode = nodes[pathIndices[pathIndices.count - 1]]
            let prevNode = nodes[pathIndices[pathIndices.count - 2]]
            if Self.multiClauseConditionalParticleReadings.contains(lastNode.reading),
                !lastNode.isKanaIdentity,
                !lastNode.isCurated,
                Self.isPredicateLikePrevForConditional(prevNode) {
                conditionalNaraKanjiVariant = segments.joinedMultiClauseSurfaces()
                segments[segments.count - 1] = lastNode.reading
            }
        }

        let joined = segments.joinedMultiClauseSurfaces()
        // 全かな結果は原則返さない(素通りの丸ごとエコー防止)。ただし経路に curated ノード
        // (やって/にした 等、かなが正書として明示登録された語)を含む場合は、かな結果が
        // 正規の変換なので返す(やってそうな が候補なしになるのを防ぐ)。
        // 最良が全かなでも変種(そっちはつながる→そっちは繋がる 等の漢字混じり)は正当な
        // 変換なので捨てない — ここで即 return [] すると候補なしになる。
        // 文末が終助詞クラスタのかな表層(いるなー/だなー 等)なら、全かなでも正当な変換
        // (終助詞はかなが正書)なのでエコー抑制の対象外。抑制すると「なー→ナー にしただけ」の
        // 変種(いるナー)が最小 delta で最良に繰り上がってしまう。
        let lastNode = nodes[pathIndices[pathIndices.count - 1]]
        let lastPrevNode = pathIndices.count >= 2 ? nodes[pathIndices[pathIndices.count - 2]] : nil
        // 述語直後のかな「なら」(仮定: 買うなら/するなら)も全かなエコー抑制の対象外。
        let lastIsKanaConditionalNara = Self.multiClauseConditionalParticleReadings.contains(lastNode.reading)
            && lastNode.isKanaIdentity
            && (lastPrevNode.map { Self.isPredicateLikePrevForConditional($0) } ?? false)
        // 文末がかなの格助詞/複合助詞(ここでは/そこには 等の話題断片)や名詞化節
        // (ひらがなのは 等)も対象外 — これらはかなが唯一の正書で、抑制すると変種の
        // 漢字化(個々では)が最良に繰り上がってしまう。
        let lastIsKanaCaseParticle = lastNode.isKanaIdentity
            && (Self.multiClauseCaseParticleSurfaces.contains(lastNode.surface)
                || Self.multiClauseCompoundParticles.contains(lastNode.surface)
                || Self.multiClauseNominalizerSurfaces.contains(lastNode.surface)
                || Self.multiClauseExplanatoryFinalSurfaces.contains(lastNode.surface))
        let lastIsKanaFinalParticle = (Self.multiClauseFinalParticleReadings.contains(lastNode.reading)
            && lastNode.isKanaIdentity)
            || lastIsKanaConditionalNara
            || lastIsKanaCaseParticle
        // 末尾が「漢字語 + 単独の素通りかな1字(非助詞・非辞書・非活用)」は誤分割の余りモーラ
        // (学習した 酒造所(しゅぞうじょ)+ う → 酒造所う が しゅぞうじょう で最良化する等)。
        // このゴミ経路を返さず単文節(seed の 酒造場 等 丸ごと候補)に委ねる。
        // 末尾が「漢字語 + 単独バラ母音1字(あいうえお)」は余りモーラの誤分割(学習した
        // 酒造所(しゅぞうじょ)+ う → 酒造所う が しゅぞうじょう で最良化する等。う は辞書語でも
        // あるため isDictWord では弾けない)。単文節(seed の 酒造場 等 丸ごと候補)に委ねる。
        // 助詞(か/わ/の…)・助動詞(た/て/だ)は母音でないため対象外。
        // 手前の語がかなで終わるとき(更に+お、皿に+お)は対象外(4242)。余りモーラは漢字の語の読みの続きなので、かなで終わる語の
        // 後ろの母音は次の語の打ちはじめ。さらに→更に を学習すると さらにお/さらにあ が 更に+お で空になり、単文節にも候補が
        // 無くて候補なしになっていた(4241 の確認で見つけた)
        if lastNode.isKanaIdentity,
            !lastNode.isCurated,
            Self.multiClauseDanglingVowelKana.contains(lastNode.reading),
            let prevNode = lastPrevNode,
            containsKanji(prevNode.surface),
            !(prevNode.surface.last.map(Self.isHiraganaCharacter) ?? false) {
            return []
        }
        // 経路の全ノードが辞書語(素通り無し)の全かな=LM が変換候補の中から かな表記を
        // 選んだ結果(の+こと+です 等、かなが正書の機能語句)。素通りエコーではないので
        // 抑制しない(のことです が の事です に負けて最良を失うのを防ぐ)。
        let allNodesAreDictWords = !pathIndices.contains(where: { !nodes[$0].isDictWord })
        // 上の 2 つの緩い免除(終助詞で終わる/全ノード辞書語)は、経路の内容語のかなが正書のときに限る(3122)。
        // ちかくか は ちかく(辞書にかな収穫あり・seed ではかなが末尾=近く が正書)+か で両方の免除に当たり、
        // 全かな素通りが最良のまま返っていた。提示層は multiClauseLeadingKana で先頭を維持するので、
        // keepKana を false にしただけでは実機の並びが変わらなかった。判定は内容語(2 字以上のかな識別で
        // curated でも活用派生でも述語でもないノード)が 1 つでも非正書なら免除を取り消す
        func kanaEchoHasNonOrthographicKanaContent() -> Bool {
            for index in pathIndices {
                let node = nodes[index]
                guard node.isKanaIdentity, node.reading.count >= 2, !node.isCurated else {
                    continue
                }
                // する の意向形 しよう(常設のかなノード)は、seed の しよう(使用 が先頭)とは別の語なので非正書と見なさない
                // (しようかな が全かなとして捨てられ、使用かな が先頭だった。3801)
                if node.surfaceID == SID.しよう {
                    continue
                }
                // 連用形の語尾(い段・え段のかな)の直後の たく は助動詞 たい の連用形で、seed の たく(炊く が先頭)とは別の語なので
                // 非正書と見なさない(したくもなる が全かなとして捨てられ、したくも成る が先頭だった。3955)。
                // 助詞の後ろの たく(これをたく=炊く)は元のまま
                if node.start > 0, node.surfaceID == Self.multiClauseTaiContinuativeSurfaceID,
                    let before = prefixReadingByStart[node.start].last, Self.multiClausePpanashiPrevTailCharacters.contains(before) {
                    continue
                }
                // て/で の直後の おく(補助動詞 ておく)はかなが正書で、seed の おく(置く が先頭)とは別の使い方なので非正書と見なさない
                // (しないでおく が全かなとして捨てられ、しないで置く が先頭だった。3958)
                if node.start > 0, Self.multiClauseOkuAuxiliaryKanaEchoReadings.contains(node.reading),
                    let before = prefixReadingByStart[node.start].last, before == "て" || before == "で" {
                    continue
                }
                // 存在の ある の過去(あった)を格子がかなで選んだなら、かなが正書(4269、ユーザ指定: 会った/合った/逢った を文脈で決められない
                // ときは あった を先頭に)。seed の あった は 会った が先頭だが、格子は前の語で選び分けている(友達に会った/サイズが合った)。
                // たくさんあったらしい/たくさんあったんだ が全かなとして捨てられ、たくさん会ったらしい が先頭だった
                if node.isInflectionDerived, node.reading.isLiteral("あった") {
                    continue
                }
                // seed 宣言のある読みは人手の並びが正。かなが先頭でなければ非正書(ちかく=近く が先頭)。
                // ちかく は 近い の連用形でもあるため活用派生ノードとして立つ ─ 派生を一律に見逃すと素通りする
                if let seeded = KanaKanjiSeedDictionary.seed[node.reading] {
                    if seeded.first != node.reading {
                        return true
                    }
                    continue
                }
                // 宣言の無い読みは触らない。辞書のかな有無で判定すると でしたっけ(でした は辞書に無い)まで
                // 巻き込んで候補が消える(実測 1 件)
            }
            return false
        }
        let nonOrthographicKanaContent = (lastIsKanaFinalParticle || allNodesAreDictWords)
            && joined == normalized
            && kanaEchoHasNonOrthographicKanaContent()
        let lastIsKanaFinalParticleEffective = lastIsKanaFinalParticle && !nonOrthographicKanaContent
        let allNodesAreDictWordsEffective = allNodesAreDictWords && !nonOrthographicKanaContent
        let suppressAllKanaBest = joined == normalized
            && !pathIndices.contains(where: { nodes[$0].isCurated })
            // かなが正書の語(比較の まし)を含む全かなは素通りではない(ずいぶんましですよ が捨てられ ずいぶんマシですよ が先頭だった。4120)
            // 丁寧の まし+た(〜ましたか)は対象外(4121 のレビュー)
            && !pathIndices.contains(where: { nodes[$0].isKanaIdentity && Self.multiClauseKanaEchoExemptWordReadings.contains(nodes[$0].reading)
                && (nodes[$0].end == n || chars[nodes[$0].end] != "た") })
            && !lastIsKanaFinalParticleEffective
            && !allNodesAreDictWordsEffective
            // 文頭が する の意向形 しよう の全かな(しようか/しようねといった)は素通りでなく、かなが正書(3805。しようか が捨てられ
            // 使用か が先頭だった。しよう は常設のかなノードで辞書語でなく、か は終助詞の表に無い)
            && !pathIndices.contains(where: { nodes[$0].start == 0 && nodes[$0].surfaceID == SID.しよう })
            // て/で+授受補助動詞のかな連鎖で終わる全かな(してくれないかな 等)はかなが正書。
            // b4 常設ノードが くれないかな を1スパン化すると末尾ノードの終助詞免除が
            // 外れるため、joined 全体の一般判定で免除する(keepKana 側と同じ述語)
            && !KanaKanjiConverter.hasTeBenefactiveKanaTail(normalized)
            // かなが正書と判定済みの読み(keepKana)は素通りエコーではない(2690)。
            // いざというとき が抑制されて multi 空になり、単文節の いざという時 が
            // 先頭に出ていた。提示層は「かな先頭の維持」しかしないため、エンジンが
            // かなを返さないと漢字が先頭のままになる
            && !shouldKeepKanaIdentityLeading(for: normalized)
            // 指示副詞 そう+は で始まる全かな(そうはさせまい)はかなが正書。そう+は の組の加点(3996)で全かなが最良になると、
            // ここで捨てられて そうはさせマイ が先頭になった
            && !(pathIndices.count >= 2 && nodes[pathIndices[0]].isKanaIdentity && nodes[pathIndices[0]].reading == "そう"
                && nodes[pathIndices[1]].surface == "は")
            // て/で の直後の 補助動詞 おく のかな(しないでおいた)を選んだ全かなは、かなが正書。おいた のかなは辞書語でなく
            // 素通りのノードで立つので、上の「全ノードが辞書語」の免除に入らず、しないでおいた が捨てられて しないで尾板 が
            // 先頭になった(3960)
            && !pathIndices.contains(where: { index in
                let node = nodes[index]
                // 手前が ないで/して のときだけ(ここに+おい+て+おく の全かなまで残すと ここに置いておく が先頭から落ちた)
                guard node.start > 0, node.isKanaIdentity,
                    Self.multiClauseOkuAuxiliaryKanaEchoReadings.contains(node.reading) else { return false }
                let before = prefixReadingByStart[node.start]
                return before.endsWithLiteral("ないで") || before.endsWithLiteral("して")
            })
            // て/で の直後の いい(していい/でいい の許可・評価)を選んだ全かなは、かなが正書(4212、ユーザ報告)。し+て+いい+のですが の
            // 全かなが最良なのに捨てられ、すっきりしていいのですが が すっきりして唯々のですが、していいのですが が 指定医のですが だった
            // 手前が助詞の て/で のノードのときだけ(かえって+いい の全かなまで残すと、かえっていい の先頭が 帰っていい から かな に替わる)
            && !pathIndices.indices.contains(where: { position in
                let node = nodes[pathIndices[position]]
                guard position > 0, node.isKanaIdentity, node.reading.isLiteral("いい") else { return false }
                let prevNode = nodes[pathIndices[position - 1]]
                return prevNode.surface.isLiteral("て") || prevNode.surface.isLiteral("で")
            })
            // 文頭の は+しない…(はしないで/はしませんでした)を選んだ全かなは、かなが正書(定数コメント参照。4011)。しないで は辞書語でなく
            // 素通りのノードなので、捨てられて単文節の 派しないで が先頭になった
            && !(sentenceInitialHaSuruNegation && pathIndices.count >= 2 && nodes[pathIndices[0]].surfaceID == SID.は
                && nodes[pathIndices[0]].end == 1)
            // 動詞の辞書形+かなの まい(あるまいし/するまい)を選んだ全かなは、かなが正書(うどんじゃあるまいし が捨てられ、
            // 饂飩じゃあるまいし が先頭になる。3851、ユーザ指定)
            && !pathIndices.indices.contains(where: { position in
                let node = nodes[pathIndices[position]]
                guard position > 0, node.isKanaIdentity, node.reading.isLiteral("まい") || node.reading.isLiteral("まいし") else { return false }
                let prevNode = nodes[pathIndices[position - 1]]
                return prevNode.isDictionaryFormPredicate
                    || Self.multiClauseKanaVerbsBeforeNegativeConjectureMai.contains(prevNode.surface)
            })
            // 述語の直後の かな の まま(わからないまま/しないまま)を選んだ全かなは、かなが正書(4112、ユーザ報告)。述語の直後の ママ を
            // 下げた(4111)あと、わから+ない+まま の全かなが最良になって捨てられ、わからないまま が候補なし、しないまま が し無いまま だった
            && !pathIndices.indices.contains(where: { position in
                let node = nodes[pathIndices[position]]
                guard position > 0, node.isKanaIdentity, node.reading.isLiteral("まま") else { return false }
                let prevNode = nodes[pathIndices[position - 1]]
                return prevNode.isDictionaryFormPredicate || prevNode.isInflectionDerived
            })
            // 擬態語の 〜っと+する の形(びくっとする/むすっとした/きりっとした)を選んだ全かなは、かなが正書(4112)。辞書の副詞 Xっ の
            // 527 読みのうち約 380 読みで 〜っとする/〜っとした が候補なしだった
            && !{ () -> Bool in
                let head = nodes[pathIndices[0]]
                guard head.start == 0, head.isKanaIdentity, (3...5).contains(head.end), head.end < n,
                    chars[head.end - 1] == "と", chars[head.end - 2] == "っ" else { return false }
                return Self.isKanaSuruForm(Self.spanString(chars, head.end..<n))
            }()

        // --- 7. Nベスト風バリアント: 最良経路の1文節だけを同区間の別表層に差し替えた変種を
        //        コスト差の小さい順に付ける。bigram が拮抗する読み(しかくとらないと→
        //        視覚/資格/四角…)で第2候補以降を提示するため。1文字区間は、最良が漢字 1 字の語のときだけ対象(助詞等の かな は対象外。4120)。
        Self.multiClausePhaseProbe?("代替経路")
        var variants: [(delta: Int, order: Int, position: Int, joined: String)] = []
        // 最良の全かなを捨てるとき、上限で落とした変種(上限の 2 倍まで)を控える。列が空になったときだけ使う(4126)
        var emptyResultFallbackVariants: [(delta: Int, position: Int, reading: String, surface: String, joined: String)] = []
        // 1 かなの区間の差し替えの位置(散らしの 1 巡めでは取らない。4121 のレビュー)
        var singleKanaVariantPositions = Set<Int>()
        // 1 文節差し替えの記録(差し替え先の表層)。複数文節の組み合わせ変種(3567)の材料
        var positionalAlternatives: [String: (delta: Int, position: Int, surface: String)] = [:]
        // 目的語で決まる動詞の表の 助詞なしの組に無い兄弟(膝+炒める)は、組み合わせ変種の後ろに回す(3738)
        var adjacentCollocationRivalVariants: [(delta: Int, joined: String)] = []
        var variantOrder = 0
        for (pos, nodeIdx) in pathIndices.enumerated() {
            let chosen = nodes[nodeIdx]
            // 1 かなの区間は助詞などの かな を除くため対象外にしていたが、漢字 1 字の名詞(字/時/地、目/芽、木/気)まで外れ、
            // おおきなじで が 大きな時で で 字 が候補に 1 つも出なかった(4120、ユーザ指摘)。最良経路が漢字 1 字の語のときは差し替える
            guard chosen.reading.count >= 2 || (!chosen.isKanaIdentity && containsKanji(chosen.surface)) else {
                continue
            }
            let prevSurface = pos > 0 ? nodes[pathIndices[pos - 1]].surface : Self.multiClauseBOSMarker
            let nextNode: MultiClauseNode? = pos + 1 < pathIndices.count ? nodes[pathIndices[pos + 1]] : nil

            // 変種評価で transitionCost に渡すノード別フラグ(選好/抑制の記録から引く)。node と nextNode の
            // 2 か所に同じ 4 引数を書いていたのを 1 本に(2805)。DP 側と違い politeSupplement の降格は含めない(従来どおり)
            func variantFlags(_ node: MultiClauseNode) -> (
                isShortCuratedFragment: Bool, crossedCommonWordStarts: Set<Int>?, isCollocationPreferredKana: Bool,
                isCollocationPreferredVerb: Bool, scriptVariantPenalty: Int
            ) {
                (
                    shortCuratedFragmentNodeKeys.contains(node.key),
                    phraseCrossedCommonWordStartsByNodeKey[node.key],
                    collocationPreferredKanaNodeKeys.contains(node.key),
                    collocationPreferredVerbNodeKeys.contains(node.key),
                    (scriptVariantSuppressedNodeKeys.contains(node.key) ? 100000
                        : (scriptVariantDemotedNodeKeys.contains(node.key) ? 6000 : 0))
                        + (collocationDemotedNodeKeys.contains(node.key) ? Self.multiClauseCollocationDemotionPenalty : 0)
                    // 表(3774)の対抗の減点は最良経路の選択だけに使い、2 番め以降の変種(世紀に書く の次の 描く)は消さない
                )
            }
            func pairCost(_ node: MultiClauseNode, asCurated: Bool = true) -> Int {
                let prevAuxTail: String? = pos > 0
                    ? Self.auxTailForBigramBorrow(of: nodes[pathIndices[pos - 1]])
                    : nil
                let prevIsDictionaryFormPredicate = pos > 0
                    ? nodes[pathIndices[pos - 1]].isDictionaryFormPredicate
                    : false
                let nodeFlags = variantFlags(node)
                wineCapExemptForCurrentNode = !wineCapExemptNodeKeys.isEmpty && wineCapExemptNodeKeys.contains(node.key)
                defer { wineCapExemptForCurrentNode = false }
                let incoming = transitionCost(
                    prev: prevSurface,
                    prevAuxTail: prevAuxTail,
                    surface: node.surface,
                    reading: node.reading,
                    isDictWord: node.isDictWord,
                    isCurated: node.isCurated && asCurated,
                    isInflectionDerived: node.isInflectionDerived,
                    wordCost: node.wordCost,
                    isDictionaryFormPredicate: node.isDictionaryFormPredicate,
                    prevIsDictionaryFormPredicate: prevIsDictionaryFormPredicate,
                    prevIsInflectionDerived: pos > 0
                        ? nodes[pathIndices[pos - 1]].isInflectionDerived
                        : false,
                    prevReading: pos > 0 ? nodes[pathIndices[pos - 1]].reading : nil,
                    isShortCuratedFragment: nodeFlags.isShortCuratedFragment,
                    isPhraseCrossedFromPrevStart: pos > 0
                        ? (nodeFlags.crossedCommonWordStarts?.contains(nodes[pathIndices[pos - 1]].start) ?? false)
                        : false,
                    isCollocationPreferredKana: nodeFlags.isCollocationPreferredKana,
                    isCollocationPreferredVerb: nodeFlags.isCollocationPreferredVerb,
                    scriptVariantPenalty: nodeFlags.scriptVariantPenalty,
                    // 補助語彙(vin 等)のカタカナは DP と同じく何でもカタカナ化の減点から外す(3738。正解はClairetteです の次の
                    // 正解はクレレットです が 3000 の減点で変種に残らなかった)
                    isSupplementalKatakanaExempt: supplementalKatakanaExemptNodeKeys.contains(node.key),
                    prevStartsSentence: pos > 0 && nodes[pathIndices[pos - 1]].start == 0,
                    followingKnown: true,
                    followingCharacter: node.end < n ? chars[node.end] : nil
                )
                // DP で足していたノード単位のボーナス(seed 順/単文節先頭/の を挟む連語)を変種の差分にも反映する(2738)。
                // 無いと 郡が溶けて(seed 順ボーナス 800 を持つ 氷 との差)や 公衆の果皮(連語 2500)が負の delta になり
                // 最良の直後に並んでいた
                let nodeKey = node.key
                // 単文節先頭のボーナス(2720)は先頭の並びを決めるタイブレークなので変種の差分には含めない
                // (含めると それぞれを/それはいくつ の漢字変種が許容差を超えて消えた)
                // seed 順ボーナスは変種の差分では上限付き(みな/いくつ の 3300 級をそのまま足すと 幾つ の漢字変種が許容差を超えて消える。
                // 郡(800)を負値から 200 の刻みに戻すには 600 で足りる)
                var nodeBonus = min(seedOrderNounNodeBonuses[nodeKey] ?? 0, Self.multiClauseVariantSeedBonusCap)
                    + (sentenceOrderNodeBonuses.isEmpty ? 0 : sentenceOrderNodeBonuses[nodeKey] ?? 0)
                // 連語ボーナスは変種の差分では上限(定数コメント参照)付き。4500 の連語(米国→送)をそのまま足すと
                // 同区間の兄弟(遅れれば/後れれば)の delta が変種上限 4000 を超えて 1 件も残らなかった(ユーザ報告 3537)
                if Self.multiClauseCollocationBridgeParticles.contains(prevSurface), pos >= 2,
                    let collocationBonus = Self.acrossParticleCollocationBonus(prevPrev: nodes[pathIndices[pos - 2]].surface, surface: node.surface, particle: prevSurface) {
                    nodeBonus += min(collocationBonus, Self.multiClauseVariantCollocationBonusCap)
                } else if prevSurface.isLiteral("の"), pos >= 2,
                    crossNoCompoundPairs.contains(MultiClauseSymbols.pairKey(nodes[pathIndices[pos - 2]].surfaceID, node.surfaceID)) {
                    nodeBonus += Self.multiClauseCrossNoCompoundBonus
                }
                // 問題文の型・固有名の並びの加点(3738)も差分に入れる(上限付き)。無いと 正解はClairetteです の カタカナの兄弟
                // (クレレット)の差分が 5000 開いて変種に残らず、ラテン文字が先・カタカナが 2 番め にならなかった
                if pos >= 1, supplementalLoanwordNodeKeys.contains(node.key) {
                    let prev = nodes[pathIndices[pos - 1]]
                    var frameBonus = 0
                    if let frame = Self.multiClauseSupplementalFrameHeads[prev.surface], frame.particles.contains("") {
                        frameBonus = frame.bonus
                    } else if prev.isKanaIdentity, pos >= 2 {
                        let head = nodes[pathIndices[pos - 2]]
                        if let frame = Self.multiClauseSupplementalFrameHeads[head.surface], frame.particles.contains(prev.surface) {
                            frameBonus = frame.bonus
                        } else if Self.multiClauseSupplementalPairParticles.contains(prev.surface),
                            supplementalLoanwordFlags[pathIndices[pos - 2]], (unigramCosts[head.surface] ?? Int.max) >= Self.multiClauseSupplementalPairHeadMinUnigram {
                            frameBonus = Self.multiClauseSupplementalPairBonus
                        }
                    }
                    nodeBonus += min(frameBonus, Self.multiClauseVariantCollocationBonusCap)
                }
                // 述語の連体形+方(3797)も DP と同じく差分に入れる。無いと 法 の兄弟が負の差分になり、同じ語の別の書き方
                // (繋がっている方)より前に並んだ
                // 数+助数詞+目(序数)の加点も DP と同じく差分に入れる。無いと 日本目のビール が負の差分で 2 番めに並び、
                // 同じ数の別の書き方(二本目のビール)が後ろだった(2026-11-30)。連語と同じ上限で抑える(誤って当たったときに
                // 正しい読みが変種の枠から消えないように)
                let ordinalMeVariantBonus = min(Self.multiClauseOrdinalCounterBeforeMeBonus, Self.multiClauseVariantCollocationBonusCap)
                if pos >= 1, Self.isOrdinalCounterBeforeMe(prev: nodes[pathIndices[pos - 1]], me: node, chars: chars, n: n) {
                    nodeBonus += ordinalMeVariantBonus
                }
                if let nextNode, Self.isOrdinalCounterBeforeMe(prev: node, me: nextNode, chars: chars, n: n) {
                    nodeBonus += ordinalMeVariantBonus
                }
                if pos >= 1, node.surfaceID == SID.方, node.end - node.start == 2, node.end == n || chars[node.end] != "が" {
                    let prev = nodes[pathIndices[pos - 1]]
                    if prev.isInflectionDerived || prev.isDictionaryFormPredicate {
                        nodeBonus += Self.multiClauseHouAfterPredicateBonus
                    }
                }
                // 隣接ペアの接頭一致ボーナス(気+無くし 等)も DP と同じく差分に入れる(3537)。無いと 気+無くし の優位が
                // 変種の差分に反映されず、兄弟(亡くし/なくし)が負の delta で seed 順より前に並んだ(はいるきなくした)
                if pos >= 1, let prefixBonuses = Self.multiClauseBigramPrefixPairBonusesByPrev[prevSurface] {
                    let prevNode = nodes[pathIndices[pos - 1]]
                    for entry in prefixBonuses where node.surface.hasPrefix(entry.prefix)
                        && (!entry.objectVerb || objectVerbAdjacentBonusApplies(noun: prevNode, node, head: entry.prefix)) {
                        nodeBonus += entry.bonus
                    }
                }
                if let nextNode, let prefixBonuses = Self.multiClauseBigramPrefixPairBonusesByPrev[node.surface] {
                    for entry in prefixBonuses where nextNode.surface.hasPrefix(entry.prefix)
                        && (!entry.objectVerb || objectVerbAdjacentBonusApplies(noun: node, nextNode, head: entry.prefix)) {
                        nodeBonus += entry.bonus
                    }
                }
                nodeBonus -= Self.multiClauseNumeralHeadFollowerPenalty(prevSurface: prevSurface, nodeSurface: node.surface)
                if node.readingID == Self.multiClauseTaruReadingID {
                    nodeBonus -= Self.multiClauseTaruAdjectiveFollowerPenalty(prevSurface: prevSurface, nodeSurface: node.surface)
                }
                // 付属の語と同じ読みの名詞(時=じ/用=よう/詩=し。4215)も DP と同じく差分に入れる
                if pos >= 1 {
                    nodeBonus -= multiClauseFunctionWordRivalCost(prev: nodes[pathIndices[pos - 1]], node: node, isSentenceEnd: node.end == n)
                }
                if let nextNode {
                    nodeBonus -= multiClauseFunctionWordRivalCost(prev: node, node: nextNode, isSentenceEnd: nextNode.end == n)
                }
                if let nextNode {
                    nodeBonus -= Self.multiClauseNumeralHeadFollowerPenalty(prevSurface: node.surface, nodeSurface: nextNode.surface)
                }
                // 名詞直後の なんか/なんて(2888)も DP と同じく差分に入れる(3743)。無いと 佐藤なんか の次に 佐藤南下/佐藤何課/佐藤軟化
                // が並び、さとう の兄弟(砂糖)が変種の枠に入らなかった
                if pos >= 1 {
                    nodeBonus -= multiClauseNankaAfterNounCost(prev: nodes[pathIndices[pos - 1]], node: node)
                }
                if let nextNode {
                    nodeBonus -= multiClauseNankaAfterNounCost(prev: node, node: nextNode)
                }
                // 先頭側を差し替えると後段の連語(甲州→果皮)が失われる分も差分に入れる(公衆の果皮 が負値で先頭に来ていた)
                if pos + 2 < pathIndices.count, Self.multiClauseCollocationBridgeParticles.contains(nodes[pathIndices[pos + 1]].surface),
                    let downstream = Self.acrossParticleCollocationBonus(
                        prevPrev: node.surface, surface: nodes[pathIndices[pos + 2]].surface, particle: nodes[pathIndices[pos + 1]].surface) {
                    nodeBonus += min(downstream, Self.multiClauseVariantCollocationBonusCap)
                }
                let outgoing: Int
                if let nextNode {
                    let nextFlags = variantFlags(nextNode)
                    wineCapExemptForCurrentNode = !wineCapExemptNodeKeys.isEmpty && wineCapExemptNodeKeys.contains(nextNode.key)
                    outgoing = transitionCost(
                        prev: node.surface,
                        prevAuxTail: Self.auxTailForBigramBorrow(of: node),
                        surface: nextNode.surface,
                        reading: nextNode.reading,
                        isDictWord: nextNode.isDictWord,
                        isCurated: nextNode.isCurated,
                        isInflectionDerived: nextNode.isInflectionDerived,
                        wordCost: nextNode.wordCost,
                        isDictionaryFormPredicate: nextNode.isDictionaryFormPredicate,
                        prevIsDictionaryFormPredicate: node.isDictionaryFormPredicate,
                        prevIsInflectionDerived: node.isInflectionDerived,
                        prevReading: node.reading,
                        isShortCuratedFragment: nextFlags.isShortCuratedFragment,
                        isPhraseCrossedFromPrevStart: nextFlags.crossedCommonWordStarts?.contains(node.start) ?? false,
                        isCollocationPreferredKana: nextFlags.isCollocationPreferredKana,
                        isCollocationPreferredVerb: nextFlags.isCollocationPreferredVerb,
                        scriptVariantPenalty: nextFlags.scriptVariantPenalty,
                        isSupplementalKatakanaExempt: supplementalKatakanaExemptNodeKeys.contains(nextNode.key),
                        prevStartsSentence: node.start == 0
                    )
                } else {
                    var eosCost = transitionCost(
                        prev: node.surface,
                        prevAuxTail: Self.auxTailForBigramBorrow(of: node),
                        surface: Self.multiClauseEOSMarker,
                        reading: "",
                        isDictWord: true,
                        isCurated: false,
                        isInflectionDerived: false,
                        prevReading: node.reading
                    )
                    // curated ノードは EOS 遷移を上限クランプ(定数コメント参照)。
                    if node.isCurated {
                        eosCost = min(eosCost, Self.multiClauseCuratedEOSCost)
                    }
                    outgoing = eosCost
                }
                return incoming + outgoing - nodeBonus
            }

            // 基準コストは curated 床(1500)を外した自然コストで取る。curated の激安を
            // 基準にすると同区間の代替(殺って 等)のコスト差が常に巨大になり、変種として
            // 表示されなくなるため(経路選択には影響しない=表示順位のみの調整)。
            let baseCost = pairCost(chosen, asCurated: false)
            // ただし curated かな識別(やってる 等、かなが正書の明示登録)の区間では、活用派生の
            // 漢字化(遣ってる/演ってる/犯ってる 等の俗字)だけ curated 床込みの実コスト差で
            // 評価する。natural 基準だと delta≈0 で他区間の正当な変種(皆やってる 等)より
            // 常に上位を占拠してしまう(2404)。単文節経路では従来どおり列挙される。
            let baseCostCurated = (chosen.isCurated && chosen.surface == chosen.reading)
                ? pairCost(chosen, asCurated: true)
                : baseCost
            for altIdx in nodesStartingAt[chosen.start] {
                let alt = nodes[altIdx]
                guard alt.end == chosen.end,
                    alt.surface != chosen.surface else {
                    continue
                }
                #if DEBUG
                // 時限トレース: 変種に採らなかった同区間の兄弟とその理由(MULTI_TRACE=1)
                func variantSkipTrace(_ reason: String) {
                    if traceEnabled {
                        print("MULTITRACE variantskip[\(normalized)] \(alt.surface) p\(pos) \(reason)")
                    }
                }
                if traceEnabled {
                    print("MULTITRACE variantcand[\(normalized)] \(alt.surface) p\(pos)")
                }
                #else
                @inline(__always) func variantSkipTrace(_ reason: String) {}
                #endif
                // 終助詞クラスタ区間の非かな表層(なー→ナー/名/菜 等)は変種として出さない
                // (終助詞はかなが正書。カタカナ・漢字化は不自然)。
                if Self.multiClauseFinalParticleReadings.contains(alt.reading),
                    alt.surface != alt.reading {
                    variantSkipTrace("終助詞の非かな")
                    continue
                }
                // 指示副詞のかな(どう/そう/こう/ああ/もう)を best が選び、直後がかな(した/する/やめる/かな)のとき、
                // 漢字(銅/胴/堂/盲、何う/如何)への差し替え変種は出さない(どうした→銅した、もうやめる→盲やめる、どうかな→何うかな。
                // 単文節の後置合成と同じ判定。ユーザ報告 3639)
                if chosen.surface == chosen.reading,
                    Self.postfixKanaAdverbStemReadings.contains(chosen.reading),
                    alt.surface != alt.reading,
                    nextNode.map({ $0.surface == $0.reading }) ?? true {
                    variantSkipTrace("指示副詞の漢字")
                    continue
                }
                // 動詞の辞書形の直後で best がかなの まい(打ち消しの推量・意志)を選んでいるとき、毎/枚/マイ への差し替えは
                // 出さない(あるまいし が ある毎し、わかるまい が わかるマイ だった。3851、ユーザ指定)
                if chosen.surface == chosen.reading, chosen.reading.isLiteral("まい") || chosen.reading.isLiteral("まいし"),
                    alt.surface != alt.reading, pos > 0,
                    nodes[pathIndices[pos - 1]].isDictionaryFormPredicate
                        || Self.multiClauseKanaVerbsBeforeNegativeConjectureMai.contains(prevSurface) {
                    variantSkipTrace("辞書形の直後の まい")
                    continue
                }
                // 敬称区間(さん/さま)の漢字表層(三/讃/様 等)も変種として出さない。
                // 数字直後(だい3 等)と地域接尾直後の 産(愛知県産)は従来どおり許す(2410)。
                if Self.multiClauseHonorificSuffixReadings.contains(alt.reading),
                    containsKanji(alt.surface),
                    !(alt.surface.isLiteral("産")
                        && (prevSurface.last.map(KanaKanjiConverter.regionalSuffixCharactersBeforeSan.contains) == true
                            // 手で補った地名(ピュイ)の直後も 産 を残す(4265)
                            || (pos > 0
                                && (placeNameKindByNodeKey[nodes[pathIndices[pos - 1]].key] == Self.registeredPlaceNameKind
                                    || (placeNameKindByNodeKey[nodes[pathIndices[pos - 1]].key] != nil && prevSurface.count >= 2
                                        && Self.isKatakanaString(prevSurface)))
                                && personNameKindByNodeKey[nodes[pathIndices[pos - 1]].key] != "姓"
                                && personNameKindByNodeKey[nodes[pathIndices[pos - 1]].key] != "名")
                            // 産地として言う地名(新潟/青森)の直後も 産 を残す(4267)
                            || (pos > 0 && Self.isProduceOriginPlace(reading: nodes[pathIndices[pos - 1]].reading, surface: prevSurface)))),
                    !Self.isNumericContextForHonorific(
                        prevSurface: prevSurface,
                        prevReading: pos > 0 ? nodes[pathIndices[pos - 1]].reading : ""
                    ) {
                    variantSkipTrace("敬称の漢字")
                    continue
                }
                // かな正書の代名詞区間で best がかなを選んでいる場合、旧表記・カタカナへの
                // 差し替え変種は出さない(定数コメント参照)。
                if Self.multiClauseKanaOrthodoxPronounReadings.contains(alt.reading),
                    chosen.surface == chosen.reading,
                    alt.surface != alt.reading {
                    variantSkipTrace("かな代名詞の旧表記")
                    continue
                }
                // 機能語(かな識別免除リスト=助詞/助動詞類)の区間で best がかなを選んで
                // いる場合、カタカナ/ラテン表層への差し替え変種は出さない。Sudachi の
                // カタカナ人名収穫(テル wc3788 等)が安く、してるなあ→しテルなあ のような
                // 人名が文中に割り込む変種を作るため。漢字表層(照る 等)は対象外のまま。
                if Self.multiClauseKanaIdentityFloorExemptReadings.contains(alt.reading),
                    chosen.surface == chosen.reading,
                    Self.isNonNativeScriptSurface(alt.surface) {
                    variantSkipTrace("機能語のカタカナ")
                    continue
                }
                // 連語クランプ区間(めどが立つ 等)では、非選好の漢字動詞変種
                // (経った/建った/足った)は使いものにならないので出さない。
                // かな変種(たったら)は残す(2559)。
                // 目的語+助詞+同音動詞の表(3774)の位置は対象外(世紀に書く の次に 描く を並べる。ユーザ指定)
                if collocationPreferredVerbNodeKeys.contains(chosen.key),
                    !collocationPreferredVerbNodeKeys.contains(alt.key),
                    !objectVerbCollocationVerbStarts.contains(chosen.start),
                    containsKanji(alt.surface) {
                    variantSkipTrace("連語クランプ外の漢字動詞")
                    continue
                }
                // LM 未収録の漢字辞書語(似寄る wc9428 等のレア収穫)も派生と同じ扱い。natural 基準だと
                // 都市似寄る が delta 0 で 年による より前に並ぶ(2800)
                // LM 収録済みの辞書語も同じ(2836): curated かな(ほうが)の区間で 邦画/萌芽/宝賀 が natural 基準の負の delta で
                // 変種の先頭に並び、方が(curated、delta 0)を変種枠から押し出していた(したほうが)。chosen が curated かなで
                // なければ baseCostCurated == baseCost なので他の区間の挙動は変わらない。
                // ただし seed にかなと並記された漢字(それぞれ→其々)は正当な兄弟表記なので natural 基準のまま
                // (curated 基準だと delta 6495 で上限 4000 を超え、其々を が変種から消える)
                // サ変名詞+される/した… の名詞を、サ変でない同読み語(香信=椎茸)に差し替えない(こうしんされた→香信された が変種に。3067)
                if chosen.end < n, store.isSuruNoun(reading: chosen.reading, candidate: chosen.surface),
                    Self.readingStartsWithSuruCluster(Self.spanString(chars, chosen.end..<n)),
                    !store.isSuruNoun(reading: alt.reading, candidate: alt.surface) {
                    variantSkipTrace("サ変でない同読み")
                    continue
                }
                let isSeedListedSibling = KanaKanjiSeedDictionary.seed[alt.reading]?.contains(alt.surface) == true
                let effectiveBase: Int
                if containsKanji(alt.surface), alt.isInflectionDerived || unigramCosts[alt.surface] == nil || !isSeedListedSibling {
                    effectiveBase = baseCostCurated
                } else {
                    effectiveBase = baseCost
                }
                var delta = pairCost(alt) - effectiveBase
                // 活用派生同士の変種は OOV で同点になりやすく、列挙順(辞書順)で 熔けて/釈けて のような稀な表記が
                // 解けて の直後に並んだ。派生語幹(先頭2字: 溶け/解け/熔け)の LM unigram で差を付ける(2739):
                // 未収録なら定額、収録済みなら差の1/4(解け 6450 vs 溶け 6210 → +60 で 氷が解けて の2位は保つ)
                if alt.isInflectionDerived, chosen.isInflectionDerived, alt.surface.count >= 2, chosen.surface.count >= 2 {
                    let altStem = String(alt.surface.prefix(2))
                    let chosenStem = String(chosen.surface.prefix(2))
                    let stemCosts = store.wordLMUnigramCosts(for: [altStem, chosenStem])
                    // 収録済み同士は大差(≥800: 融け 7489 vs 溶け 6210)のときだけ後ろへ。僅差(仕え 5855/支え 5571/使え 5649)は
                    // seed 由来の列挙順を保つ(つかえたのだが の 使え/仕え/支え 順)
                    if let chosenCost = stemCosts[chosenStem] {
                        if let altCost = stemCosts[altStem] {
                            if altCost - chosenCost >= Self.multiClauseRareDerivedVariantGap {
                                delta += Self.multiClauseRareDerivedVariantPenalty
                            }
                        } else {
                            delta += Self.multiClauseUnknownDerivedVariantPenalty
                        }
                    }
                }
                // seed 順の変種反映(2665): 同じ文節で seed に掲載された表層同士は、LM コスト差
                // ではなく seed の並びで変種順を決める(しそじゃない: 始祖 6217 < シソ 7243 の
                // Wikipedia 統計で {紫蘇, 始祖, シソ} になっていた。単文節 [しそ] は seed 順が
                // 最終なのに連文節だけ違う並びになる不一致の是正)。seed 外の変種より前に出す
                // 対象は「元の delta が変種上限内(=文法/文脈ペナルティで落とされていない)」かつ
                // かな識別でない表層のみ。では有る(4200罰)や にほんビール(かな変種)を救わない
                // 選ばれた表層がかな識別(など/おいしい 等かな正書の seed 先頭)のときも対象外 —
                // その兄弟漢字(等)は床で退けた表層で、seed 順で繰り上げる対象ではない
                // seed 順の変種を、かな識別が絡む側でも使う読みの opt-in(2682→2684)。
                // いまだ: seed {今だ, いまだ, 未だ} の順に出す。かな識別(いまだ)は変種として
                // 除外され、変種上限4000も超えるため、この読みだけ両方の制限を外す。
                // 無条件に許すと などという→等という/にほんビール が復活する
                // 述語+ように(出るようになった)の 様 は、かな先頭のまま 2 番目に出す(3598、ユーザ指定)。形式名詞の 様 は
                // かなで書く言葉(X.8)で述語直後だと禁止級に下げられ変種から落ちるが、〜様に は書き言葉の正しい表記。
                // よう を全般に KanaLead へ入れると ひつよう/りよう 等の語尾で keepKana が誤発火するので、この区間だけ許す
                let isYouNiAfterPredicate: Bool = {
                    guard alt.surface.isLiteral("様"), chosen.surface.isLiteral("よう"), pos > 0,
                        nextNode?.surface.startsWithLiteral("に") == true else { return false }
                    let prevNode = nodes[pathIndices[pos - 1]]
                    return prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate
                }()
                // いる(3994)は文頭の節だけ。文の中(取り忘れて+いる)で 居る/要る の変種が 撮り忘れている を押し出した
                let allowsSeedOrderFromKanaLead =
                    (Self.multiClauseSeedOrderVariantKanaLeadReadings.contains(alt.reading)
                        && (pos == 0 || !Self.multiClauseSentenceInitialKanaPredicateIdentities.contains(alt.reading)))
                    || isYouNiAfterPredicate
                // 単独名詞になれない 1 字漢字(総/想: 定数コメント参照。2841)が名詞の位置(直後が格助詞/の/文末)に
                // ある変種は seed 順で繰り上げない(seed の そう→層→総→想 は単文節の並び用)。DP の減点をそのまま使う
                let isWeakStandaloneAltInNounSlot = weakStandaloneKanjiSurfaces.contains(alt.surface)
                    && !objectVerbCollocationNounSurfaces.contains(alt.surface)
                    && (nextNode.map { $0.surface == "の" || Self.multiClauseCaseParticleSurfaces.contains($0.surface) } ?? true)
                // 連体修飾を受けない稀読み(他人=ひと: 定数コメント参照。2842)も、修飾直後では seed 順で繰り上げない
                let isUnmodifiableRareReadingAltAfterModifier: Bool = {
                    guard Self.multiClauseUnmodifiableRareReadingSurfacesByReading[alt.reading]?.contains(alt.surface) == true,
                        pos > 0 else {
                        return false
                    }
                    let prevNode = nodes[pathIndices[pos - 1]]
                    return prevNode.isInflectionDerived || prevNode.isDictionaryFormPredicate
                        || prevNode.surface.isLiteral("の") || prevNode.surface.isLiteral("な")
                }()
                // 厳密 opt-in の読みで seed が漢字の後ろに並べたかな(とった: 取った,撮った,…,獲った,とった)は、変種でもその順位より
                // 前に出さない。下の seed 順は かな変種を対象外にしていたため、普通にとっただけ が 普通に撮っただけ より前だった
                // (3723、ユーザ報告)。全読みに掛けると seed 2〜3 番目のかな(ごはん/よろう)の 2 位が崩れる
                if alt.reading == chosen.reading,
                    alt.surface == alt.reading, chosen.surface != chosen.reading,
                    !allowsSeedOrderFromKanaLead,
                    Self.multiClauseSeedOrderVariantStrictReadings.contains(alt.reading),
                    let seedList = KanaKanjiSeedDictionary.seed[alt.reading],
                    let chosenIndex = seedList.firstIndex(of: chosen.surface),
                    let altIndex = seedList.firstIndex(of: alt.surface),
                    altIndex > chosenIndex {
                    delta = max(delta, (altIndex - chosenIndex) * Self.multiClauseSeedOrderVariantStep)
                }
                if alt.reading == chosen.reading,
                    !isWeakStandaloneAltInNounSlot,
                    !isUnmodifiableRareReadingAltAfterModifier,
                    // いない の seed 順(定数コメント参照)は、文頭か直前がかな(助詞 等)のときだけ。名詞・数量の直後(5分+いない)は
                    // 以内 が正しく、5分居ないに/5分いないに が変種に混じった(3752)
                    !Self.multiClauseSeedOrderNeedsKanaPrevReadings.contains(alt.reading) || pos == 0 || nodes[pathIndices[pos - 1]].isKanaIdentity,
                    alt.surface != alt.reading || allowsSeedOrderFromKanaLead,
                    chosen.surface != chosen.reading || allowsSeedOrderFromKanaLead,
                    delta <= Self.multiClauseVariantMaxDelta || allowsSeedOrderFromKanaLead,
                    let seedList = KanaKanjiSeedDictionary.seed[alt.reading],
                    let chosenIndex = seedList.firstIndex(of: chosen.surface),
                    let altIndex = seedList.firstIndex(of: alt.surface) {
                    let seedDelta = max(1, altIndex - chosenIndex) * Self.multiClauseSeedOrderVariantStep
                    // 厳密 opt-in(2804): 派生同士の同点(delta 0)を seed 順で割り、かな(たとえて)を
                    // 稀表記(喩えて/譬えて)より前に出す。min だけでは同点の 喩えて を後ろへ動かせない
                    delta = Self.multiClauseSeedOrderVariantStrictReadings.contains(alt.reading)
                        ? seedDelta
                        : min(delta, seedDelta)
                }
                // かな先頭の seed 順を変種に使う読み(にんにく/にんじん 等の opt-in)では、seed に無い表層(任じん=任じ+ん の
                // 関西弁否定の派生)は seed の全員の後ろに置く。述語扱いで文末が安く、差分 -2 で 人参(seed 順 200)より前だった(3638)
                if alt.reading == chosen.reading, allowsSeedOrderFromKanaLead,
                    Self.multiClauseSeedOrderVariantKanaLeadReadings.contains(alt.reading),
                    let seedList = KanaKanjiSeedDictionary.seed[alt.reading],
                    seedList.contains(chosen.surface), !seedList.contains(alt.surface) {
                    delta = max(delta, seedList.count * Self.multiClauseSeedOrderVariantStep)
                }
                // 連語表に当たった 1 字漢字の名詞(鑿/鉋 を砥ぐ)は、かな書き(のみ/かんな)を 2 番めに置く(3744、ユーザ指定: 鑿を砥ぐ→
                // のみを砥ぐ)。道具の名前の 1 字漢字はかなで書くことも多い。のみ は助詞の のみ と同じ読みで、野見/飲み より後ろだった
                if alt.reading == chosen.reading, alt.surface == alt.reading,
                    chosen.surface.count == 1, objectVerbCollocationNounSurfaces.contains(chosen.surface) {
                    delta = min(delta, 1)
                }
                // 文脈の pair bonus(行→返る 等、next_word_bonuses.tsv の正値)が付く変種は、seed 順(帰る が先)より
                // 文脈の選好を優先して変種の先頭に出す。DP ではすでに 返る<帰る なのに、変種順だけ seed 順で
                // 帰る/買える が前に並び、変種枠(3)から 返る が漏れていた(2ぎょうかえるはず、2820)
                if let contextBonus = ConversionRuleTables.nextWordBonuses[prevSurface, alt.surface], contextBonus > 0,
                    ConversionRuleTables.nextWordBonuses[prevSurface, chosen.surface] == nil {
                    delta = max(1, delta - contextBonus)
                }
                // 連語(格助詞を跨ぐ 火→通 等)に合う兄弟表記(通りすぎる/通り過ぎる)は、連語外の兄弟(徹り/透り)より前に出す(3537)。
                // 連語ボーナスを差分で頭打ちにしたぶん連語外の兄弟の delta が下がり、LM の僅差で 徹り が 通りすぎる を抜いた
                // 同じ種類(活用派生/辞書形述語)の兄弟に限る。温度を計る の 計(名詞、はかる 1 字読み)まで繰り上げない
                if Self.multiClauseCollocationBridgeParticles.contains(prevSurface), pos >= 2,
                    alt.isInflectionDerived == chosen.isInflectionDerived,
                    alt.isDictionaryFormPredicate == chosen.isDictionaryFormPredicate,
                    Self.acrossParticleCollocationBonus(prevPrev: nodes[pathIndices[pos - 2]].surface, surface: chosen.surface, particle: prevSurface) != nil,
                    Self.acrossParticleCollocationBonus(prevPrev: nodes[pathIndices[pos - 2]].surface, surface: alt.surface, particle: prevSurface) != nil {
                    delta = min(delta, Self.multiClauseSeedOrderVariantStep)
                }
                // 目的語で決まる動詞の表の 助詞なしの組(膝+痛め 3000/傷め 2500)の兄弟は、加点の差だけ後ろに置く。表に無い兄弟
                // (炒める/かな)は変種枠に入れず、組み合わせ変種(ひざ傷めるよ)の後ろに回す(3738、ユーザ指定:
                // 膝痛めるよ→膝傷めるよ→ひざ痛めるよ→ひざ傷めるよ)。seed 順(炒める が先頭)の 100 刻みで 膝炒めるよ が 2 番めだった
                var isAdjacentCollocationRival = false
                if pos >= 1, let adjacent = Self.multiClauseObjectVerbAdjacentBonusesByNoun[prevSurface] {
                    let adjacentNoun = nodes[pathIndices[pos - 1]]
                    let chosenBonus = adjacent.first {
                        chosen.surface.hasPrefix($0.head) && objectVerbAdjacentBonusApplies(noun: adjacentNoun, chosen, head: $0.head)
                    }?.bonus ?? 0
                    let altBonus = adjacent.first {
                        alt.surface.hasPrefix($0.head) && objectVerbAdjacentBonusApplies(noun: adjacentNoun, alt, head: $0.head)
                    }?.bonus ?? 0
                    if chosenBonus > altBonus {
                        delta = max(delta, chosenBonus - altBonus)
                        isAdjacentCollocationRival = altBonus == 0
                    }
                }
                // 漢字が seed 先頭の読みのカタカナ兄弟(コメ/ネコ)は、DP では定額で下げる(3544)が変種では 2 番目に(ユーザ指定 3554:
                // 米買ってた の次に コメ買ってた)。同区間の LM 僅差の兄弟(飼ってた)より前
                // seed で漢字の直後に並ぶカタカナ(米/コメ)だけ。間のかな(読みそのもの。猫/ねこ/ネコ。3570)は飛ばす。
                // 3 番目以降(減り/縁/ヘリ)は従来どおり
                // seed が 漢字、かな、カタカナ の順(鯖/さば/サバ、猫/ねこ/ネコ)のときは、かな を 2 番め、カタカナ を 3 番めにする
                // (4270、ユーザ指定: さばていしょく は 鯖定食、さば定食、サバ定食。カタカナよりひらがなが先)
                if chosen.surface != chosen.reading, containsKanji(chosen.surface),
                    let seedList = KanaKanjiSeedDictionary.seed[alt.reading], seedList.count >= 2,
                    seedList[0] == chosen.surface {
                    let kanaPrecedesKatakana = seedList.count >= 3 && seedList[1] == alt.reading && Self.isKatakanaString(seedList[2])
                    if Self.isKatakanaString(alt.surface),
                        seedList.dropFirst().first(where: { $0 != alt.reading }) == alt.surface {
                        // 同区間の兄弟(飼ってた)が負の delta でも前に出ないよう固定の順位に(代替経路の Int.min/2 より後ろ)
                        delta = min(delta, Int.min / 3 + (kanaPrecedesKatakana ? 1 : 0))
                    } else if kanaPrecedesKatakana, alt.surface == alt.reading {
                        delta = min(delta, Int.min / 3)
                    }
                }
                // よく使う語(親)を、言語モデルに無い収穫帯の人名(小弥/小矢/尾屋)に替えた変種は出さない(定数コメント参照。4270)
                if let altNameKind = personNameKindByNodeKey[alt.key], altNameKind == "姓" || altNameKind == "名", !alt.isCurated,
                    (alt.wordCost ?? 0) >= KanaKanjiConverter.CandidateScore.harvestTierWordCostFloor,
                    unigramCosts[alt.surface] == nil, unigramCosts[chosen.surface] != nil,
                    !(nextNode.map { Self.multiClausePersonNameHonorificReadings.contains($0.reading) } ?? false) {
                    continue
                }
                // 数の後ろでない 杯(ばい/ぱい)は変種にも出さない(3695 の減点は変種の差に届かない。収穫帯の人名を変種から外したら、
                // ばいになったそうね の 4 番めに 杯になったそうね が上がった。4270)
                if alt.surface.isLiteral("杯"), alt.reading.isLiteral("ばい") || alt.reading.isLiteral("ぱい"),
                    pos == 0 || !(nodes[pathIndices[pos - 1]].surface.last.map { $0.isNumber || "一二三四五六七八九十百千何数".contains($0) } ?? false) {
                    continue
                }
                // 地名でない語の直後の 杉 は変種でも下げる(バカ過ぎ の次が バカ杉 だった。DP の減点は変種の差に届かない。4270)
                if alt.surface.isLiteral("杉"), alt.readingID == SID.すぎ, pos >= 1,
                    placeNameKindByNodeKey[nodes[pathIndices[pos - 1]].key] == nil {
                    delta += Self.multiClauseSugiTreeAfterNonPlaceWordPenalty
                }
                // 他人 を ひと と読ませる変種は 人 の後ろへ(上の DP の減点は変種の差に届かない。4039)
                if alt.surface.isLiteral("他人"), alt.reading.isLiteral("ひと") {
                    delta += Self.multiClauseTaninAsHitoPenalty
                }
                // 変種順だけを下げる隣接ペア(の→一。定数コメント参照。2880)
                if let demotion = Self.multiClauseVariantDemotionPairs[prevSurface + "\t" + alt.surface] {
                    delta += demotion
                }
                // 人名の直後に助詞なしで ください が続く変種(大栗ください)は DP と同じく下げる(ユーザ指定 3632: お贈りください を
                // 2 番目に)。変種は素のコスト差で並ぶため、遷移の減点が届かない
                if let nextNode, Self.multiClauseKudasaiReadingsID.contains(nextNode.readingID),
                    personNameKindByNodeKey[alt.key] != nil {
                    delta += Self.multiClauseKudasaiAfterPersonNamePenalty
                }
                // 連語の名詞スパンの表記変種(めど/メド 等、かな識別か seed 掲載)は
                // 変種枠の主役なので delta 上限を緩和する(2559)
                let isCollocationNounScriptVariant = collocationNounSpans.contains(chosen.spanKey)
                    && (alt.surface == alt.reading
                        || KanaKanjiSeedDictionary.seed[alt.reading]?.contains(alt.surface) == true)
                let variantMaxDelta = isCollocationNounScriptVariant
                    ? Self.multiClauseVariantMaxDelta * 2
                    : Self.multiClauseVariantMaxDelta
                var altSegments = segments
                altSegments[pos] = alt.surface
                let variantJoined = altSegments.joinedMultiClauseSurfaces()
                if variantJoined == joined {
                    continue
                }
                // 入力全体にかな正書の根拠(keepKana)がある全かな変種は delta 上限を免除
                // (かな素通りノードは意図的に高コストで、上限内に入らない。2561)
                let isSanctionedFullKanaVariant = variantJoined == normalized
                    && alt.surface == alt.reading
                    && shouldKeepKanaIdentityLeading(for: normalized)
                guard delta <= variantMaxDelta || isSanctionedFullKanaVariant else {
                    if suppressAllKanaBest, variantJoined != normalized,
                        delta <= variantMaxDelta * Self.multiClauseEmptyResultFallbackDeltaFactor {
                        emptyResultFallbackVariants.append((delta, pos, alt.reading, alt.surface, variantJoined))
                    }
                    #if DEBUG
                    if traceEnabled {
                        print("MULTITRACE variantdrop[\(normalized)] \(variantJoined) delta=\(delta) max=\(variantMaxDelta) p\(pos)")
                    }
                    #endif
                    continue
                }
                // 入力そのままの全かな変種は原則捨てる(エコー防止)が、経路に curated ノード
                // を含む(やめるべし: べし が curated)か、末尾がかなの助詞/名詞化節
                // (ひらがなのは: 語幹かな差し替え+のは)なら、かな結果が正書の変換なので
                // 許す(best 経路の抑制ルールと同じ例外)。
                if variantJoined == normalized {
                    let variantHasCurated = alt.isCurated
                        || pathIndices.enumerated().contains(where: {
                            $0.offset != pos && nodes[$0.element].isCurated
                        })
                    let lastVariantNode = pos == pathIndices.count - 1
                        ? alt
                        : nodes[pathIndices[pathIndices.count - 1]]
                    let variantEndsWithKanaParticle = lastVariantNode.surface == lastVariantNode.reading
                        && (Self.multiClauseFinalParticleReadings.contains(lastVariantNode.reading)
                            || Self.multiClauseCaseParticleSurfaces.contains(lastVariantNode.surface)
                            || Self.multiClauseCompoundParticles.contains(lastVariantNode.surface)
                            || Self.multiClauseNominalizerSurfaces.contains(lastVariantNode.surface)
                            || Self.multiClauseExplanatoryFinalSurfaces.contains(lastVariantNode.surface)
                            // seed でかな先頭指定した句(ですもんね/ですかね 等)もかなが正書
                            || KanaKanjiSeedDictionary.seed[lastVariantNode.reading]?.first == lastVariantNode.reading)
                    // 入力全体にかな正書の根拠(keepKana=表示層と同じ述語)があるなら全かな
                    // 変種は正規の変換。できないですもんね は経路が丸ごと1ノードで、末尾
                    // ノード基準の例外に掛からず落ちていた(実機バーに 出来ない〜 しか
                    // 出ない。2561)
                    if !variantHasCurated && !variantEndsWithKanaParticle,
                        !shouldKeepKanaIdentityLeading(for: normalized) {
                        continue
                    }
                }
                if isAdjacentCollocationRival {
                    adjacentCollocationRivalVariants.append((delta, variantJoined))
                    continue
                }
                // 1 かなの区間の差し替え(字/時/地)は、並びだけ 2 かな以上の区間の差し替えより後ろへ(上限の判定は元の差分で。4120)。
                // 先に並ぶと 火が通り過ぎる/申込時 のような送り仮名・表記の違いが押し出された
                let orderedDelta = chosen.reading.count == 1 ? delta + Self.multiClauseSingleKanaVariantDeltaPenalty : delta
                if chosen.reading.count == 1 {
                    singleKanaVariantPositions.insert(pos)
                }
                variants.append((orderedDelta, variantOrder, pos, variantJoined))
                positionalAlternatives[variantJoined] = (delta, pos, alt.surface)
                variantOrder += 1
            }
        }

        // 先頭差し替えの再最適化経路は、コスト差で1文節変種と同列に並べる(2738)。固定で2位にすると
        // こおりがとけて で 凍りが溶けて が 氷が解けて(僅差の末尾変種)より前に出た
        if let leadAlternativeJoined, leadAlternativeJoined != joined {
            variants.append((leadAlternativeDelta, -1, -1, leadAlternativeJoined))
        }
        if let moSplitAlternativeJoined {
            variants.append((Self.multiClauseSeedOrderVariantStep * 3, -2, -1, moSplitAlternativeJoined))
        }
        if let itsuNumeralAlternativeJoined, itsuNumeralAlternativeJoined != joined {
            variants.append((Self.multiClauseSeedOrderVariantStep, -2, -1, itsuNumeralAlternativeJoined))
        }
        // 助詞に割った代替経路(2771)もコスト差で同列に並べる
        if let particleSplitAlternativeJoined, particleSplitAlternativeJoined != joined {
            variants.append((particleSplitAlternativeDelta, -2, -1, particleSplitAlternativeJoined))
        }
        // 〜始め を語幹と はじめ に割った代替経路(3740)もコスト差で同列に並べる
        if let hajimeSplitAlternative, hajimeSplitAlternative.joined != joined {
            variants.append((hajimeSplitAlternative.delta, -2, -1, hajimeSplitAlternative.joined))
        }
        // た形/たて の区間を割った代替経路(3537)は seed 順変種の刻みで
        for alternative in taFormSplitAlternatives where alternative.joined != joined {
            variants.append((alternative.delta, -2, -1, alternative.joined))
        }
        // とし を 1 ノードで覆う代替経路(2802)は先頭差し替えと同じ刻みで、1 文節変種(木標とし 等)より前に置く
        if let toShiMergedAlternativeJoined, toShiMergedAlternativeJoined != joined {
            variants.append((min(toShiMergedAlternativeDelta, Self.multiClauseSeedOrderVariantStep), -2, -1, toShiMergedAlternativeJoined))
        }
        // かな断片の連鎖を活用派生 1 ノードで覆う代替経路(3251)もコスト差で同列に並べる。
        // 昇格したとき(3252)は元のかな経路を第2候補に固定する
        if let kanaRunPromotedOriginalJoined, kanaRunPromotedOriginalJoined != joined {
            variants.append((Int.min / 2, -2, -1, kanaRunPromotedOriginalJoined))
        }
        for alternative in kanaRunMergedAlternatives where alternative.joined != joined {
            variants.append((alternative.delta, -2, -1, alternative.joined))
        }
        // 格助詞+られ… を 1 ノードで覆う代替(3695)は最良の次に固定する(かなの 金とられる と漢字の 金取られる は同じ語)
        if let particleRareruMergedAlternativeJoined, particleRareruMergedAlternativeJoined != joined {
            variants.append((Int.min / 2, -2, -1, particleRareruMergedAlternativeJoined))
        }
        // 文頭助詞に割った代替(定義箇所のコメント参照。3142)は、同スパンの稀な兄弟表記
        // (這入った/侵った)より前に置く
        for (offset, alternative) in bosParticleSplitAlternatives.enumerated() where alternative != joined {
            variants.append((Int.min / 4 + offset, -4, -1, alternative))
        }
        // 並列動詞を揃えた第2経路と元の混在経路(2771)は、1文節変種(元の混在経路より安い負の
        // delta を持ち得る)より必ず前に置く。元の混在経路と同文字列の1文節変種は後段の重複除去で畳まれる
        if !coordinatedAlternatives.isEmpty {
            for (offset, alternative) in coordinatedAlternatives.enumerated() where alternative.joined != joined {
                variants.append((Int.min / 2 + offset, -3, -1, alternative.joined))
            }
        }
        // 同 delta のタイブレークはノード列挙順(=seed/base優先順)。文字コード順だと
        // 採<撮 で 採れてる が 撮れてる を不当に上回る(でとれてる→で採れてる が先)。
        // 代替経路(order -1〜-3)を全部足してから 1 回だけ並べる(sort は安定なので、追記ごとに
        // 並べ直していた従来と結果は同じ)
        variants.sort { lhs, rhs in
            lhs.delta != rhs.delta ? lhs.delta < rhs.delta : lhs.order < rhs.order
        }
        #if DEBUG
        if traceEnabled {
            print("MULTITRACE variants[\(normalized)] " + variants.prefix(8).map { "\($0.joined)=\($0.delta)/o\($0.order)/p\($0.position)" }.joined(separator: " "))
        }
        #endif
        Self.multiClausePhaseProbe?("変種")
        var results = suppressAllKanaBest ? [] : [joined]
        // 補助語彙(personnalités 等)の 1 語の人名を、姓+名 の合成より前に置く(3333、ユーザ指定)。
        // こいずみきょうこ: 小泉+恭子(Sudachi の 名、小泉→恭子 2595)が、personnalités の 1 語 小泉今日子(LM 未収録で
        // 未知語 8700)に 345 差で勝っていた。今日子 は きょうこ の 14 番目で区間の候補上限から外れ、小泉+今日子 は組まれない。
        // 最良経路がちょうど 姓+名 の 2 文節で、読み全体に一致する補助語彙の 1 語があれば、それを先頭にする
        if pathIndices.count == 2,
            personNameKindByNodeKey[nodes[pathIndices[0]].key] == "姓",
            personNameKindByNodeKey[nodes[pathIndices[1]].key] == "名",
            let wholeName = supplementalSystemDictionary.candidates(for: normalized).first(where: {
                $0 != joined && containsKanji($0) && !(suppressedByReading[normalized]?.contains($0) ?? false)
            }) {
            results.insert(wholeName, at: 0)
        }
        // 漢字の語を 2 つ並べただけの区間で、その並びを LM が一度も見ていない(bigram なし)とき、2 語の読みに一致する
        // 辞書の 1 語があればそれに差し替えた候補を先頭にする(3570、ユーザ指定)。ちゅうせいせんざい(で): 中世(5120)+宣材
        // (追加語彙の床 1500)が、辞書の 中性洗剤(語コスト 15524。LM 未収録)に勝っていた。並びの実績が無い 2 語より、
        // 引用の と で始まる断片の と+人+は/が+行っ…(と彼女は行った)は 言っ… を先頭に(定数コメント参照。4106)
        if Self.multiClauseQuotativeSubjectSaidEnabled, results.first == joined, segments.count == pathIndices.count, pathIndices.count >= 4,
            nodes[pathIndices[0]].surface == "と", nodes[pathIndices[0]].start == 0 {
            let particle = nodes[pathIndices[2]]
            let verb = nodes[pathIndices[3]]
            if verb.isInflectionDerived, verb.surface.startsWithLiteral("行"), verb.reading.startsWithLiteral("いっ"), segments[3] == verb.surface,
                particle.isKanaIdentity, particle.surface.isLiteral("は") || particle.surface.isLiteral("が") {
                var replaced = segments
                replaced[3] = "言" + verb.surface.dropFirst()
                let replacedJoined = replaced.joinedMultiClauseSurfaces()
                results.removeAll { $0 == replacedJoined }
                results.insert(replacedJoined, at: 0)
            }
        }
        // 人+は/が+行っ… で入力が終わり、前に行き先の助詞(に/へ/まで)が無いときも 言っ… を先頭に(彼女が言った/ぼくは言った。
        // 行った は 2 番め。定数コメント参照。4165、ユーザ指定)
        if Self.multiClauseQuotativeSubjectSaidEnabled, results.first == joined, segments.count == pathIndices.count, pathIndices.count >= 3 {
            let last = pathIndices.count - 1
            let verb = nodes[pathIndices[last]]
            let particle = nodes[pathIndices[last - 1]]
            let subject = nodes[pathIndices[last - 2]]
            let hasDestination = pathIndices.prefix(last).contains { idx in
                nodes[idx].isKanaIdentity && Self.multiClauseDestinationParticles.contains(nodes[idx].surface)
            }
            let isPerson = Self.multiClausePersonSubjectSurfaces.contains(subject.surface)
                || personNameKindByNodeKey[subject.key] != nil
            if !hasDestination, isPerson, verb.isInflectionDerived, verb.surface.startsWithLiteral("行"), verb.reading.startsWithLiteral("いっ"),
                segments[last] == verb.surface, particle.isKanaIdentity, particle.surface.isLiteral("は") || particle.surface.isLiteral("が") {
                var replaced = segments
                replaced[last] = "言" + verb.surface.dropFirst()
                let replacedJoined = replaced.joinedMultiClauseSurfaces()
                results.removeAll { $0 == replacedJoined }
                results.insert(replacedJoined, at: 0)
            }
        }
        // 辞書が 1 語として持つ複合語を採る。最初に当たった 1 か所だけ差し替える
        if results.first == joined, segments.count == pathIndices.count {
            for position in 0..<max(0, pathIndices.count - 1) {
                let lhs = nodes[pathIndices[position]]
                let rhs = nodes[pathIndices[position + 1]]
                guard lhs.isDictWord, rhs.isDictWord,
                    segments[position] == lhs.surface, segments[position + 1] == rhs.surface,
                    Self.isAllKanjiSurface(lhs.surface), Self.isAllKanjiSurface(rhs.surface),
                    bigramCostByIDPair[MultiClauseSymbols.pairKey(symbolID(lhs.surface), symbolID(rhs.surface))] == nil,
                    // その分+形容動詞・形容詞(その分楽)は 2 語の並びが正しい(分+楽 を 文楽 にしない。3726)
                    !isBunFollowedByAdjective(prevID: lhs.surfaceID, prevReadingID: lhs.readingID, surface: rhs.surface,
                                              isKanaIdentity: rhs.isKanaIdentity, isInflectionDerived: rhs.isInflectionDerived,
                                              isDictionaryFormPredicate: rhs.isDictionaryFormPredicate)
                else { continue }
                let compoundReading = lhs.reading + rhs.reading
                // 2 語の読みに seed(人手で決めた並び)があれば、その並びで 1 語を選ぶ。seed の先頭の漢字の語が 2 語の
                // 並びと同じ表記なら差し替えない(この+例+文+は が 辞書順の先頭 礼文 に差し替わり この礼文は だった。4058)
                let seedKanji = (Self.multiClauseSeed(compoundReading) ?? []).filter { Self.isAllKanjiSurface($0) }
                if seedKanji.first == lhs.surface + rhs.surface { continue }
                // 2 語をつなげた表記が、辞書のその読みの先頭の漢字の語(気+分=気分)なら、もう正しい語なので差し替えない。自分自身を
                // 除いて探すので次の候補(紀文)に替わり、いいきぶんだ が いい紀文だ、わるいきぶんだ が 悪い紀文だ だった
                // (小説の全文の検査 4105)。先頭でない語(一社+線=一社線。先頭は 一車線)は今までどおり先頭の語に差し替える
                let compoundCandidates = store.systemCandidates(for: compoundReading, mode: systemCandidateMode)
                let topCompound = (seedKanji + compoundCandidates).first(where: {
                    Self.isAllKanjiSurface($0) && !(suppressedByReading[compoundReading]?.contains($0) ?? false)
                })
                if topCompound == lhs.surface + rhs.surface { continue }
                guard let compound = (seedKanji + compoundCandidates).first(where: {
                    $0 != lhs.surface + rhs.surface && Self.isAllKanjiSurface($0)
                        && !(suppressedByReading[compoundReading]?.contains($0) ?? false)
                }) else { continue }
                var replaced = segments
                replaced[position] = compound
                replaced.remove(at: position + 1)
                let replacedJoined = replaced.joinedMultiClauseSurfaces()
                if !results.contains(replacedJoined) {
                    results.insert(replacedJoined, at: 0)
                }
                break
            }
        }
        // 変種枠は文節位置で散らす(定数コメント参照。2939)。1 巡目は「まだ使っていない文節」かつ
        // コスト差が上限以内の変種を 1 つずつ採り、2 巡目で残りをコスト差順に詰める。
        // 代替経路(position -1)は位置を占有しない
        var usedPositions = Set<Int>()
        var taken = Set<Int>()
        for pass in 0..<2 {
            for (index, variant) in variants.enumerated() where !taken.contains(index) {
                guard results.count < 1 + Self.multiClauseVariantLimit else { break }
                if pass == 0, variant.position >= 0,
                    usedPositions.contains(variant.position)
                        || variant.delta > Self.multiClauseVariantSpreadMaxDelta
                        // 1 かなの区間の差し替えは 1 巡めでは取らず、2 巡めで並び(足した値込み)の順に取る(4121 のレビュー。1 巡めで元の差分で
                        // 取ると 火が通り過ぎる より 日が通りすぎる が先に並んだ)
                        || singleKanaVariantPositions.contains(variant.position) {
                    continue
                }
                taken.insert(index)
                guard !results.contains(variant.joined) else { continue }
                results.append(variant.joined)
                if variant.position >= 0 {
                    usedPositions.insert(variant.position)
                }
            }
            if results.count >= 1 + Self.multiClauseVariantLimit {
                break
            }
        }
        // seed の全表記を変種に出す読み(定数コメント参照。3749)。枠(3)で切れた残りを seed 順で枠の外に足す
        for variant in variants.sorted(by: { $0.delta < $1.delta })
        where variant.position >= 0 && variant.position < pathIndices.count
            && Self.multiClauseSeedOrderVariantFullListReadings.contains(nodes[pathIndices[variant.position]].reading)
            && !results.contains(variant.joined) {
            results.append(variant.joined)
        }
        // 採った変種どうしが別の文節の差し替えなら、両方を同時に替えた組み合わせも出す(3567)。
        // かおりはうつしても: 薫は移しても/香りは写しても は出るが、香りは移しても は 1 文節ずつの差し替えでは作れず消えていた。
        // 差し替えの delta 合計が上限(僅差の組だけ。各 delta も 0 以上=負は文脈ボーナスで押し下げられた側の差し替えで 胡椒の全長かも 級の弱い組を増やさない)以内のものを、合計の小さい順に最大 2 件(変種枠の外に追記)
        do {
            let takenPositional = results.compactMap { candidate in
                positionalAlternatives[candidate].map { (candidate, $0) }
            }
            var crossed: [(delta: Int, joined: String)] = []
            for (lhsIndex, lhs) in takenPositional.enumerated() {
                for rhs in takenPositional[(lhsIndex + 1)...] where lhs.1.position != rhs.1.position {
                    let delta = lhs.1.delta + rhs.1.delta
                    // 名詞と動詞の両方を、目的語で決まる動詞の表の 助詞なしの組の中で替えた形(ひざ+傷める)は差が開いていても作る(3738)
                    let (nounAlt, verbAlt) = lhs.1.position < rhs.1.position ? (lhs.1, rhs.1) : (rhs.1, lhs.1)
                    let isAdjacentCollocationCross = verbAlt.position == nounAlt.position + 1
                        && (Self.multiClauseObjectVerbAdjacentBonusesByNoun[nounAlt.surface]?
                            .contains { verbAlt.surface.hasPrefix($0.head) } ?? false)
                    guard lhs.1.delta >= 0, rhs.1.delta >= 0,
                        delta <= Self.multiClauseCrossVariantMaxDelta
                            || (isAdjacentCollocationCross && delta <= Self.multiClauseVariantMaxDelta) else { continue }
                    var crossSegments = segments
                    crossSegments[lhs.1.position] = lhs.1.surface
                    crossSegments[rhs.1.position] = rhs.1.surface
                    let crossJoined = crossSegments.joinedMultiClauseSurfaces()
                    guard crossJoined != normalized, !results.contains(crossJoined) else { continue }
                    crossed.append((delta, crossJoined))
                }
            }
            crossed.sort { $0.delta < $1.delta }
            for entry in crossed.prefix(Self.multiClauseCrossVariantLimit) where !results.contains(entry.joined) {
                results.append(entry.joined)
            }
        }
        for entry in adjacentCollocationRivalVariants.sorted(by: { $0.delta < $1.delta }).prefix(Self.multiClauseCrossVariantLimit)
        where !results.contains(entry.joined) {
            results.append(entry.joined)
        }
        // 先頭 2 ノード(移動+だ)を LM 未収録の漢字 1 ノード(収穫の人名 伊藤田)が覆えるとき、それを強制した経路を末尾に温存する(3610、
        // ユーザ指定: いどうだなんて は 移動だなんて が先頭になった(3609)が、以前先頭だった 伊藤田なんて も末尾に残す)。
        // 区切りの違う経路は 1 文節差し替えの変種では作れない。変種枠の外に 1 件だけ追記する(レアな地名+なんて 等)
        // 文頭の裸の 1 字助詞(は+まだ)を語(浜田)が覆うときも、LM の有無に関係なく同じく温存する
        // (ユーザ指定 3611: はまだなれない は はまだ慣れない が先頭、浜田慣れない 等も残す)
        if pathIndices.count >= 3 {
            let first = nodes[pathIndices[0]]
            let second = nodes[pathIndices[1]]
            let leadIsBareParticle = first.reading.count == 1 && first.surface == first.reading
                && Self.multiClauseSingleTopParticleTails.contains(first.reading.first!)
            // 連語の表の 助詞なしの組(金+貸し)で決まった先頭は、名詞の複合(金貸=かねかし)に組み替えた経路を残さない
            // (かねかして の 2 番めが 金貸+手 の 金貸手 だった。4237、ユーザ報告)
            let leadIsObjectVerbAdjacentPair = Self.multiClauseObjectVerbAdjacentBonusesByNoun[first.surface]?.contains {
                second.surface.hasPrefix($0.head) && objectVerbAdjacentBonusApplies(noun: first, second, head: $0.head)
            } ?? false
            if first.start == 0, !first.isKanaIdentity || leadIsBareParticle, !leadIsObjectVerbAdjacentPair,
                let mergedIdx = nodesStartingAt[first.start].first(where: {
                    nodes[$0].end == second.end && Self.isAllKanjiSurface(nodes[$0].surface)
                        && nodes[$0].surface.count >= 2 && (leadIsBareParticle || unigramCosts[nodes[$0].surface] == nil)
                }),
                let alternative = solveViterbi(allowedStartNodeIndex: nil, requiredNodeIndices: [mergedIdx]),
                alternative.bestTotal - bestTotal <= Self.multiClauseMergedLeadTailMaxDelta {
                let altJoined = alternative.pathIndices.map { nodes[$0].surface }.joinedMultiClauseSurfaces()
                if altJoined != normalized, !results.contains(altJoined) {
                    results.append(altJoined)
                }
            }
        }
        // かなに是正した「なら」の元の漢字版(買う奈良 等)は候補として温存する(#2以降)。
        if let kanjiVariant = conditionalNaraKanjiVariant, !results.contains(kanjiVariant) {
            results.append(kanjiVariant)
        }
        // 読み全体キーの抑制(suppr の つれていって→連れて言って 等)を結合結果にも適用する。
        // 従来はセグメント単位の直接surfaceチェックのみで、複数ノードの結合が抑制表層と
        // 一致するケースをすり抜けていた(2628)。
        if let directSuppressed = suppressedByReading[normalized], !directSuppressed.isEmpty {
            results.removeAll { directSuppressed.contains($0) }
        }
        // 最良の全かなを捨て、変種も上限で全部落ちて列が空になったときは、上限の 2 倍までの変種を出す
        // (ぼくたちはした: 僕たちはした が差 7252 で落ち、変換の候補が 1 つも無かった。4126、ユーザ指定)。列があるときは変えない。
        // 並びは 差し替えた表記のその読みの単文節での順位 → 左の文節 → 差。差だけだと たち の 3 位の 質 が先頭だった(ぼく質はした)
        // 単文節に候補があるとき(わからない)は、表示の段がそれを出すので使わない(わから無い が先頭になった)。
        // 使うのは、単文節も連文節も空のときにキーボードが短い読みで呼び直す候補ゼロ救済(minReadingCountOverride)の呼び出しだけ。
        // 以前は単文節を 1 件だけ引いて空かどうかを見ていたが、実機では わからない で救済が働き、分からない が先頭になった
        // (4126 の実機確認、ユーザ報告。4127)
        if results.isEmpty, suppressAllKanaBest, !emptyResultFallbackVariants.isEmpty, minReadingCountOverride != nil {
            var rankByReadingSurface = [String: Int]()
            for entry in emptyResultFallbackVariants where rankByReadingSurface[entry.reading + "\t" + entry.surface] == nil {
                let list = candidates(for: entry.reading, limit: 24, systemCandidateMode: systemCandidateMode)
                rankByReadingSurface[entry.reading + "\t" + entry.surface] = list.firstIndex(of: entry.surface) ?? Int.max
            }
            let ordered = emptyResultFallbackVariants.sorted { lhs, rhs in
                let lhsRank = rankByReadingSurface[lhs.reading + "\t" + lhs.surface] ?? Int.max
                let rhsRank = rankByReadingSurface[rhs.reading + "\t" + rhs.surface] ?? Int.max
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                if lhs.position != rhs.position { return lhs.position < rhs.position }
                return lhs.delta < rhs.delta
            }
            var seen = Set<String>()
            for entry in ordered
            where seen.insert(entry.joined).inserted
                && !(suppressedByReading[normalized]?.contains(entry.joined) ?? false) {
                results.append(entry.joined)
                if results.count >= Self.multiClauseVariantLimit {
                    break
                }
            }
        }
        // 旧仮名遣い(ゐゑヰヱ 等)の抑制は単文節と同じく連文節にも適用する(ぐらゐかなー 等)。
        // 助数詞「か」の表記(数か国対応/数か月前)は設定順に並べ直す(区切りは変えない。2816)
        // 送り仮名の許容形(食い終ってる 等)も同様に設定順へ(2820)
        Self.multiClausePhaseProbe?("結果")
        return applyInflectionalKanaVariantPreference(
            reading: normalized,
            to: applyKaCounterVariantPreference(
                reading: normalized,
                to: filterHistoricalKanaSurfaceCandidates(for: normalized, candidates: results)
            )
        )
    }
}
