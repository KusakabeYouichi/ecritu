import Foundation

// エンジンの結果(単文節・連文節)から、候補の列を組み立てる手順。iPhone 版のキーボード
// (KeyboardViewController+CandidatePresentation)と Mac 版(ConversionService)が同じものを呼ぶ。
// 並びの規則はここだけに置き、機種ごとのファイルには書かない(以前は両方に写しがあり、片方だけ直ることがあった)。
// 手順: 単文節 → multiClauseCandidatesWithShortReadingFallback → mergedCandidates → 件数で切る(機種ごと)
//       → candidatesForPresentation → contextOrderedCandidates
extension KanaKanjiConverter {
    // MARK: - 合流

    /// 連文節の候補。候補ゼロ救済(2642): 単文節も連文節(4かな以上)も空の短い読み(のいみ 等の助詞始まり断片)は、
    /// 連文節を短読みで再試行して断片解釈(の+意味)を出す。通常読みには影響しない。
    /// composingText は未確定の文字列。カタカナで打った部分はカタカナのまま 1 語にする(4056、ユーザ指定)
    public func multiClauseCandidatesWithShortReadingFallback(
        for reading: String,
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        precedingCharacter: Character?,
        precedingText: String?,
        composingText: String?,
        singleIsEmpty: Bool
    ) -> [String] {
        // autoreleasepool: 変換の一時オブジェクトを runloop のプール排出を待たず即解放する(2570)
        let multiClause = autoreleasepool {
            multiClauseCandidates(
                for: reading,
                systemCandidateMode: systemCandidateMode,
                precedingCharacter: precedingCharacter,
                precedingText: precedingText,
                composingText: composingText
            )
        }
        guard multiClause.isEmpty, reading.count >= 2,
            singleIsEmpty || singleHasOnlyLearnedSurfaces(reading: reading, mode: systemCandidateMode) else {
            return multiClause
        }
        return autoreleasepool {
            multiClauseCandidates(
                for: reading,
                systemCandidateMode: systemCandidateMode,
                minReadingCountOverride: 2,
                composingText: composingText
            )
        }
    }

    /// 単文節の候補が、学習した語だけか(学習する前は空だった読みか)。うまそ で 馬祖 を確定すると、単文節が空でなくなって上の救済が止まり、
    /// 次から残りの候補(午祖/宇摩祖/うま祖)が全部消えていた(ユーザ報告 4271)。辞書の語や活用の語がある読みは、学習の前から救済を
    /// 使っていないので、今までどおり使わない
    private func singleHasOnlyLearnedSurfaces(reading: String, mode: KanaKanjiCandidateSourceMode) -> Bool {
        let normalized = KanaTextNormalizer.normalizedReading(reading)
        guard let learned = store.learnedDictionary()[normalized], !learned.isEmpty else {
            return false
        }
        let learnedSet = Set(learned)
        let single = candidates(for: reading, limit: 24, systemCandidateMode: mode)
        guard single.allSatisfy({ learnedSet.contains($0) || $0 == normalized }) else {
            return false
        }
        let ajout = store.ajoutVocabulary()
        let initialAjout = store.initialAjoutVocabulary()
        return systemCandidates(for: normalized, mode: mode).isEmpty
            && (ajout[normalized] ?? []).isEmpty && (initialAjout[normalized] ?? []).isEmpty
            && inflectionCandidates(
                for: normalized, ajoutVocabulary: ajout, initialAjoutVocabulary: initialAjout,
                systemCandidateMode: mode, limit: 1
            ).isEmpty
    }

    /// の で始まる 3 かなの読みで、連文節の最良が の+語 でない(乗り+可、載せて、野見+は)か、の+ラテン文字の語(のLEO)か。
    /// 4269 でこの長さも連文節に通すようにしたため、のりか(紀香)が 乗り可、のせて(乗せて)が 載せて、のびて(伸びて)が 延びて、
    /// のみは が 野見は、のりお(典夫)が のLEO になっていた(Mac 版のテストで見つけた。の で始まる 3 かな 4,624 読みを比べて見つけた 80 読みが戻る)。
    /// 単文節の先頭がカタカナだけの語(ノルト/ノムド)のときは、連文節(乗ると/飲む度)のほうがよいので対象外
    private static func leadsWithSingleClauseForNoLedFragment(multiClauseBest: String, singleBest: String?, reading: String) -> Bool {
        guard reading.count == 3, reading.first == "の", let singleBest, !isKatakanaString(singleBest) else {
            return false
        }
        guard multiClauseBest.first == "の" else {
            return true
        }
        return multiClauseBest.dropFirst().first?.isASCII == true
    }

    /// 連文節の並び(最良+変種)を先頭にそのまま置き、単文節候補を後ろに続ける(重複は単文節側から除去)。
    /// 連文節が返せる読み(4文字以上)では大域最適の方が単文節合成より信頼できるため。連文節が空なら単文節のまま
    public func mergedCandidates(multiClause: [String], single: [String], reading: String) -> [String] {
        guard !multiClause.isEmpty else {
            return single
        }
        // の で始まる 3 かなの断片の連文節(4269)は の+語(の国/の中)を出すためのもの。最良がその形でないときは、単文節の並びを先にする
        if Self.leadsWithSingleClauseForNoLedFragment(multiClauseBest: multiClause[0], singleBest: single.first, reading: reading) {
            return single + multiClause.filter { !single.contains($0) }
        }
        let multiSet = Set(multiClause)
        var merged = multiClause
        // 単文節#1 は連文節最良の「直後(2位)」に挿入する(消えない保険は維持しつつ、
        // 先頭は常に連文節の大域最適)。以前は先頭に前置していたが、基底列挙順の悪い
        // 単文節#1(はってある→這ってある 等)が連文節の正解(貼ってある)を潰していた。
        // かな正書ケース(ところもあるが)もこの一般形に包含される。
        // ただし単文節#1 が読みそのままの全かなで、かな正書の根拠(keepKana)も無いなら差し込まない。
        // あらためてみてみたい で 連文節 あらためて見てみたい の直後に 全かな が入っていた(3758、ユーザ報告)。
        // 全かなは後ろの単文節の並びと末尾のかなチップに残る
        let singleBestIsBareKanaEcho = single.first == reading && !shouldKeepKanaIdentityLeading(for: reading)
        if let first = single.first, !multiSet.contains(first), !singleBestIsBareKanaEcho {
            let insertionIndex: Int
            // 連文節の最良が 名詞+付く字(護衛+艦。productive_affix_readings.tsv)の形なら、お/ご の派生(ご栄冠)を前に出さない(4265)
            if shouldPromoteSingleBestAboveMultiClause(reading: reading, singleBest: first),
                !Self.endsWithProductiveAffix(merged[0], reading: reading) {
                // 例外: 〜しゃ/〜車 の全読み接辞複合(フランス車)は連文節の LM合成(フランス社)より先頭に置く(2522)
                insertionIndex = 0
            } else if merged.count >= 2, Self.keepsSecondAgainstSingleBest(merged[0], merged[1]) {
                insertionIndex = 2
            } else {
                insertionIndex = 1
            }
            merged.insert(first, at: insertionIndex)
        }
        for candidate in single where !multiSet.contains(candidate) && !merged.contains(candidate) {
            merged.append(candidate)
        }
        return merged
    }

    // 表記の最後の字が、付く字の読みの表の字で、読みの終わりがその読みか(護衛艦 と ごえいかん)
    static func endsWithProductiveAffix(_ surface: String, reading: String) -> Bool {
        guard let last = surface.last, let readings = multiClauseProductiveAffixReadingsBySurface[String(last)] else {
            return false
        }
        return readings.contains { reading.hasSuffix($0) }
    }

    // MARK: - 提示の整え

    // たこ: 胼胝/胝/胼/腓胝 の次に かな(3749、ユーザ指定)。きが: 起臥/木香 の次に かな(3752、ユーザ指定)
    // うそつく/うそついて/うそついた: 嘘つく の次に かな(3840、ユーザ指定)
    public static let kanaKeptAtSeedPositionReadings: Set<String> = ["かぶ", "ひろし", "しょう", "たこ", "きが", "うそつく", "うそついて", "うそついた"]
    // かなを変換候補の列のエンジンの位置に残す読み(seed の無い連文節の読み。3824、ユーザ指定)
    // いっしょに: 表示の並び(presentationOrderSeed)で先頭に置いた かな を残す(4211、ユーザ指定)
    // たった: 表示の並びで先頭に置いた かな を残す(4246、ユーザ指定)
    public static let kanaKeptAtEnginePositionReadings: Set<String> = ["なんでしたっけ", "なんでしたっけね", "なんでしたか", "いっしょに", "たった"]

    /// 使う人が自分で選んだ表記(先頭でない候補を選んだ記録、自分で登録した語)を先頭に置く。優先順位は 抑制 > 選んだ表記 > 設定 > 表
    /// (RULES.md。4259、ユーザ指定)。以前は、学習を先頭にした後で文の頭の並び・書き換え・表示の並びの表が掛かり、選び直しても
    /// 先頭にならなかった(はしのほうがいいね→橋の方がいいね、らん→蘭)。
    /// 列にある表記だけを動かす(抑制や、出さない設定で外れた表記は足し戻さない)。最後に選んだのがかなで、列にかなが無いときは
    /// 動かさない(前に選んだ漢字が先頭に戻らないように)
    /// keepsChosenTop: 選んだ表記どうしの順を変えない(単文節は、選んだ回数も見る点数の順のまま)。連文節と表示の表の読みは新しい順
    func chosenSurfacesLeading(reading: String, candidates: [String], keepsChosenTop: Bool = false) -> [String] {
        let chosen = store.chosenSurfaces(for: reading)
        guard let latest = chosen.first, let top = candidates.first, top != latest, !(keepsChosenTop && chosen.contains(top)) else {
            return candidates
        }
        if latest == reading, !candidates.contains(latest) {
            return candidates
        }
        let lead = chosen.filter { candidates.contains($0) }
        guard !lead.isEmpty else {
            return candidates
        }
        return lead + candidates.filter { !lead.contains($0) }
    }

    /// 候補の列を表示用に整える。composingText は かな識別(候補==入力かな)を見分ける文字列。
    /// multiClauseLeadingKana は連文節エンジンが全かなを最良に選んだか(かな識別の退避を免除する根拠。
    /// エンジン側は全かな結果を素通りエコーから守る妥当性フィルタ(curated/終助詞/全ノード辞書語/keepKana)を
    /// 通しているので、ここで別基準で覆すと なるといいなー→成るといいなー のような食い違いになる。2688)
    public func candidatesForPresentation(
        from candidates: [String],
        reading: String,
        composingText: String,
        multiClauseLeadingKana: Bool
    ) -> [String] {
        // どの経路から来ても表示リストに同一文字列が二度出ないようにする(先勝ち)。
        var seen = Set<String>()
        var candidates = candidates.filter { seen.insert($0).inserted }

        // ユーザ方針: 「出来る」は候補に出してよいが、必ず「できる」より後ろ。
        // 「出来」の直後がひらがな(できる活用の頭 る/た/て/ま/な/ち/れ)で、同一リストに
        // 「でき」に置換した版が存在する場合のみ、漢字版をかな版の直後へ回す。
        // 出来事/出来高/出来上がる 等(直後が漢字 or あ 等)は対象外。
        candidates = SupplementaryCandidateMerger.demotingDekiKanjiBelowKana(candidates)
        // 読みが完全一致するときだけ、指定表層を表示リストの最後尾(絵文字・顔文字より後ろ)へ回す
        // (ほんと→本当。抑制すると ほんとだ 等の合成から消えるので、順位だけ落とす。2810)
        candidates = SupplementaryCandidateMerger.demotingPresentationTailSeed(candidates, reading: reading)
        // 読みが完全一致するときだけ、指定表層をこの順で先頭に並べる(そう→添う,沿う。seed だと連文節が崩れる。3772)
        candidates = SupplementaryCandidateMerger.promotingPresentationOrderSeed(candidates, reading: reading)
        // 使う人が選んだ表記は、上の 2 つの表より先(らん→蘭、ほんと→本当 を学習したら先頭に。4259、ユーザ指定)
        if KanaKanjiSeedDictionary.presentationTailSeed[reading] != nil || KanaKanjiSeedDictionary.presentationOrderSeed[reading] != nil {
            candidates = chosenSurfacesLeading(reading: reading, candidates: candidates)
        }

        // 未確定がかなだけでなければ、かな識別は無い
        guard Self.isKanaOnlyText(composingText) else {
            return candidates
        }

        // かな識別(候補==入力かな)の扱い:
        // かなが正書とみなせる根拠(辞書に実在するかな語=ちゃんと、追加語彙=だが/なのに、
        // 学習済み)がある読みだけ変換候補側にも残す。活用+postfix の合成で組み上がった
        // かな全文一致(かってみようかな 等)は変換意図の入力なので末尾チップに一本化する。
        // 合流済みリストの先頭がかな識別=エンジンが変換の最良としてかなを選んだ場合でも、
        // かな正書の根拠(shouldKeepKanaIdentityLeading)がある時だけ先頭で残す。根拠が無い
        // のに先頭に来ているのはエンジンのかな識別スコアの偶発的先行(ずかんで→ずかんで が
        // 図鑑で より前 等)で、これは下で末尾寄せ・除去する。やってそうな/
        // のことです/あるのね 等は keepLeading=true なのでここで先頭維持される。
        if candidates.first == composingText,
            multiClauseLeadingKana || shouldKeepKanaIdentityLeading(for: reading) {
            return candidates
        }
        // かなを変換候補の列の seed の位置に残す読み(かぶ: 株/カブ/蕪/下部/かぶ/🫜 の順。ユーザ指定 3688)。
        // seed が 2 番目以降にかなを並べている読みは 454 あるので、一律にはせず名指しの読みだけ
        if Self.kanaKeptAtSeedPositionReadings.contains(reading),
            KanaKanjiSeedDictionary.seed[reading]?.dropFirst().contains(composingText) == true {
            return candidates
        }
        let kanaIndex = candidates.firstIndex(of: composingText)
        // かなを変換候補の列のエンジンの位置(2 番め)に残す読み(何でしたっけ/なんでしたっけ/ナンでしたっけ。かなが末尾のチップに
        // 回って ナン が 2 番めになっていた。3824、ユーザ指定)
        // ただだった は活用の続き(ただだったよ/ただだったので)でも タダだった の次に かな(4260、ユーザ指定)
        if Self.kanaKeptAtEnginePositionReadings.contains(reading) || reading.hasPrefix("ただだった"), let kanaIndex, kanaIndex <= 2 {
            return candidates
        }
        let withoutKana = candidates.filter { $0 != composingText }
        guard shouldKeepKanaIdentityLeading(for: reading), let kanaIndex else {
            return withoutKana
        }
        // かな正書の根拠があり、かつ合流後の上位(3位以内=ひらがなのは/あったが 等、
        // 会った/合った 等の妥当な漢字候補の直後に置きたいかな)に居るかな識別は位置維持。
        // それより下位のかな識別は末尾へ回す。うってしまって 等で 売ってしまって
        // (1位)の直後にかなが挟まるのを防ぎ、かな確定チップに近い位置に揃える(候補としては残す)。
        return kanaIndex <= 2 ? candidates : withoutKana + [composingText]
    }

    private static func isKanaOnlyText(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { character in
            KanaTextNormalizer.normalizedKanaCharacter(from: String(character)) != nil
        }
    }

    // MARK: - 後処理(直前の文字と設定による並べ替え)

    /// 直前の確定が数字のときの助数詞の並び(90確定→びょう→秒、1確定→かいしか→回しか)。
    /// 助数詞の後ろの読みを変換し直すので重い。iPhone 版は変換のキューで先に呼んでキャッシュへ入れておく(3845)
    public func digitContextOrderedCandidates(
        _ candidates: [String],
        reading: String,
        precedingCharacter: Character?
    ) -> [String] {
        Self.digitContextCounterBoostedCandidates(
            candidates,
            reading: reading,
            precedingCharacter: precedingCharacter,
            suppressedCandidates: store.suppressedCandidatesByReading()[reading] ?? [],
            ordinalMeKanaFirst: !withStateLock { ordinalMeKanjiPreferred },
            // 助数詞の後ろの読みを変換した形(しけん→試験、まえの→前の)を合成供給に使う(2645/2700/2820)
            tailConversion: { self.counterTailConversion($0) },
            isCommonWord: { self.isCommonWordForCounterBlock($0) },
            // 助数詞の後ろの動詞の活用形(1+かいいこう→回行こう。4214)
            verbTailConversion: { self.counterVerbTailConversion($0) }
        )
    }

    /// candidatesForPresentation の後に通す。連文節混じりの一覧にも一様に効かせる
    public func contextOrderedCandidates(
        _ candidates: [String],
        reading: String,
        precedingCharacter: Character?
    ) -> [String] {
        // め終わり読みの『め/目』選好(序数/形容詞語幹)
        let mePreferred = applyMeSuffixPreferences(reading: reading, to: candidates)
        // 助数詞+付属語(回しか 等)を先頭候補の直後へ。直前確定が数字ならさらに先頭へ
        let promoted = Self.counterKanaTailPromotedCandidates(mePreferred, reading: reading)
        let boosted = digitContextOrderedCandidates(
            Self.latinContextPreferredCandidates(promoted, reading: reading, precedingCharacter: precedingCharacter),
            reading: reading,
            precedingCharacter: precedingCharacter
        )
        // 助数詞「か」の表記(1か所/数か月)と、活用のかなの表記を設定順に(2816)
        let variantOrdered = applyInflectionalKanaVariantPreference(
            reading: reading,
            to: applyKaCounterVariantPreference(reading: reading, to: boosted, precedingCharacter: precedingCharacter)
        )
        // 文頭の感動詞(おっと 等)はかなを先頭へ(定数コメント参照。2846)
        return Self.sentenceInitialInterjectionPromotedCandidates(
            variantOrdered,
            reading: reading,
            precedingCharacter: precedingCharacter
        )
    }
}
