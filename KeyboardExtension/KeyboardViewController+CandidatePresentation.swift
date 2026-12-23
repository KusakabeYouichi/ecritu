import UIKit

// 変換ジョブの世代管理。kickoff の重複抑止(同一キーの in-flight 再投入禁止)と、直列
// キュー上の旧世代ジョブの早期スキップ判定を、main/変換キューの両方から行うためロックで
// 守る。1打鍵で refreshKeyboardState が複数トリガ(入力処理/ホスト通知/レイアウト)から
// 重複発火するため、抑止が無いと同じ読みのフル変換が2〜4回直列に完走していた。
final class CandidateGenerationSequencer {
    private let lock = NSLock()
    private var latestGeneration: UInt64 = 0
    private var pendingKey: KeyboardViewController.CandidatePresentationCacheKey?

    // 同一キーが in-flight なら nil(再投入不要)。それ以外は新世代を発行する。
    func requestGeneration(
        for key: KeyboardViewController.CandidatePresentationCacheKey
    ) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        if pendingKey == key {
            return nil
        }
        latestGeneration &+= 1
        pendingKey = key
        return latestGeneration
    }

    func isCurrent(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == latestGeneration
    }

    // ジョブ終了(適用・破棄とも)。自分が最新のときだけ in-flight 印を解除する。
    func finish(_ generation: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if generation == latestGeneration {
            pendingKey = nil
        }
    }
}

// 候補提示: 変換候補プレゼンテーションの生成(同期/非同期)・連文節候補の合流・
// 表示用フィルタ(かな識別の扱い)・Latin サジェストのクエリ/トークン判定。
extension KeyboardViewController {
    enum CandidateLimits {
        static let conversionDefault = 24
        static let latinSuggestionDefault = 40
    }

    enum DiagnosticsThresholds {
        static let latinSuggestionSlowMs = 18
    }

    func currentLatinSuggestionQueryFromTextContext() -> String {
        guard currentInputMode == .latin else {
            return ""
        }

        let contextBeforeInput = currentTextContextBeforeInputTail(
            maxLength: TextContextLimits.latinSuggestionScanTailLength
        )

        guard !contextBeforeInput.isEmpty else {
            return ""
        }

        return trailingLatinSuggestionToken(from: contextBeforeInput)
    }

    func currentLatinSuggestions(limit: Int = CandidateLimits.latinSuggestionDefault) -> [String] {
        currentLatinSuggestionsWithMatchedQuery(limit: limit).results
    }

    // 候補と、候補が一致した問い合わせの部分(Early Bir なら Bir)。語句全体で一致が無いときは
    // 空白の後ろから探し直すので、置き換えと大小文字の適応はこの部分だけに当てる(3372)
    func currentLatinSuggestionsWithMatchedQuery(
        limit: Int = CandidateLimits.latinSuggestionDefault
    ) -> (results: [String], matchedQuery: String) {
        let startedAt = CFAbsoluteTimeGetCurrent()
        let fullQuery = currentLatinSuggestionQueryFromTextContext()
        let effectiveLimit = effectiveLatinSuggestionLimit(defaultLimit: limit)

        guard !fullQuery.isEmpty,
            effectiveLimit > 0 else {
            return ([], "")
        }

        let lookupLimit = max(effectiveLimit + 12, effectiveLimit * 2)
        let lookup = kanaKanjiStore.latinSuggestionsWithMatchedQuery(prefix: fullQuery, limit: lookupLimit)
        let suggestions = lookup.results
        let query = lookup.matchedQuery
        // 打った先頭が大文字なら候補の表記も大文字へ適応(Natur→Natural)。表示と確定の
        // 両方に効くようここで変換し、変換後の重複(natural と Natural 等)は先勝ちで畳む。
        var seenAdapted = Set<String>()
        let filteredSuggestions = suggestions
            .map { Self.adaptedLatinSuggestionCase($0, toQuery: query) }
            .filter { suggestion in
                !isCurrentLatinSuggestionQuery(suggestion, query: query)
                    && seenAdapted.insert(suggestion).inserted
            }
        let results = Array(filteredSuggestions.prefix(effectiveLimit))

        let elapsedMs = performanceElapsedMilliseconds(since: startedAt)
        if elapsedMs >= DiagnosticsThresholds.latinSuggestionSlowMs {
            appendKeyboardDiagnosticsLogFromInputHandling(
                "latin候補取得遅延 elapsedMs=\(elapsedMs) queryLen=\(query.count) lookupLimit=\(lookupLimit) result=\(results.count)"
            )
        }

        return (results, query)
    }

    func currentCandidatePresentationForRender(
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> CandidatePresentation {
        guard currentInputMode == .kana else {
            invalidateSettledCandidatePresentation()
            return CandidatePresentation(composingText: "", candidates: [], selectedIndex: nil)
        }

        if let activeConversion {
            invalidateSettledCandidatePresentation()
            return CandidatePresentation(
                composingText: activeConversion.sourceText,
                candidates: activeConversion.candidates,
                selectedIndex: activeConversion.selectedIndex
            )
        }

        // mountain view でカーソルが未確定の中にあるときは、左区間だけを変換対象にする(3210)
        let targetReading = effectiveComposingReading
        let targetRawText = effectiveComposingRawText
        guard !targetReading.isEmpty else {
            invalidateSettledCandidatePresentation()
            return CandidatePresentation(composingText: "", candidates: [], selectedIndex: nil)
        }

        let cacheKey = CandidatePresentationCacheKey(
            reading: targetReading,
            composingRawText: targetRawText,
            modeRawValue: systemCandidateMode.rawValue
        )

        if let cached = settledCandidatePresentation,
            settledCandidatePresentationKey == cacheKey {
            return cached
        }

        kickOffAsyncCandidateGeneration(
            reading: targetReading,
            composingRawText: targetRawText,
            systemCandidateMode: systemCandidateMode
        )

        // stale-while-revalidate: 非同期変換が完了するまで前回の候補を表示したままにする。
        // 空を返すと1打鍵ごとに [消去→変換→表示] のチラつきになる(連文節導入以降の体感悪化の原因)。
        // 古い候補のタップ事故は handleConversionCandidateSelection 側の鮮度ガードで防ぐ。
        if let cached = settledCandidatePresentation, !cached.candidates.isEmpty {
            // 前の読みのかなそのもの(かな識別: これぐらいか)は、新しい未確定(これぐらいが)と一致しないので
            // かなチップでなく変換候補の見た目で描かれてしまう(3043、ユーザ報告)。ただし **取り除くと列が左へ詰まり**、
            // 打鍵ごとに 1 コマ(約 50ms)だけ並びが動いて「一度書いて書き直す」ちらつきに見える(録画のコマ送りで確認。3134)。
            // 位置は保ったまま、今打っているかなへ差し替える ─ 結果にもほぼ必ず出る文字列なので消えたようには見えない
            let previousReading = settledCandidatePresentationKey?.reading
            var seen = Set<String>()
            var carried: [String] = []
            for candidate in cached.candidates {
                let replaced = (candidate == cached.composingText || candidate == previousReading)
                    ? targetRawText
                    : candidate
                if seen.insert(replaced).inserted {
                    carried.append(replaced)
                }
            }
            // 残せる候補が無いとき列を空にすると、行の畳み込みで未確定ラベルと先頭候補が瞬く(ユーザ報告 3043 の 2 巡目:
            // く→ぐ/か/が の打鍵)。新しい読みのかな(結果でもほぼ必ず出る)を仮に置いて行の形を保つ
            if carried.isEmpty {
                carried = [targetRawText]
            }
            return CandidatePresentation(
                composingText: targetRawText,
                candidates: carried,
                selectedIndex: nil
            )
        }

        return CandidatePresentation(
            composingText: targetRawText,
            candidates: [],
            selectedIndex: nil
        )
    }

    func invalidateSettledCandidatePresentation() {
        settledCandidatePresentation = nil
        settledCandidatePresentationKey = nil
    }

    func kickOffAsyncCandidateGeneration(
        reading: String,
        composingRawText: String,
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) {
        let presentationLimit = effectiveKanaPresentationCandidateLimit()

        guard presentationLimit > 0 else {
            return
        }

        let converter = kanaKanjiConverter
        let pendingKey = CandidatePresentationCacheKey(
            reading: reading,
            composingRawText: composingRawText,
            modeRawValue: systemCandidateMode.rawValue
        )

        // 同一キーの変換が既に走行中なら再投入しない(重複kickoff抑止)。
        guard let generation = candidateGenerationSequencer.requestGeneration(for: pendingKey) else {
            return
        }
        let sequencer = candidateGenerationSequencer
        // 直前の確定済み文字は main で読んでから渡す(textDocumentProxy は UIKit の main 専用で、
        // 候補生成キューから読むと main の編集と順序が不定になる。セキュリティー検査 2026-10-25)
        // 未確定が文脈に入っているとき(mountain view など)は、未確定の手前の字を見る(4011)
        let precedingCharacter = precedingCharacterBeforeComposition(composingRawText: composingRawText)
        // 直前のラテン文字の語(Mac 確定→ばんでは の Mac)。連文節の文頭の文脈に使う(ユーザ報告 2026-12-06)
        let precedingLatinWord = precedingLatinContextWordBeforeComposition(composingRawText: composingRawText)
        #if DEBUG
        // 調査用(3827): 段階ごとの時間(ConversionTimingProbe)
        let timingKickoffAt = CFAbsoluteTimeGetCurrent()
        #endif

        candidateGenerationQueue.async { [weak self] in
            // 旧世代ジョブの早期スキップ: 直列キューで自分の番が来た時点で新しい打鍵が
            // 来ていたら、フル変換を完走せず即座に譲る(連打バーストでN件の変換が
            // 直列に積み上がるのを防ぐ)。
            guard sequencer.isCurrent(generation) else {
                return
            }
            #if DEBUG
            let timingQueueStartAt = CFAbsoluteTimeGetCurrent()
            var timingMultiMs = 0.0
            var timingTraceMs = 0.0
            // 連文節の段ごとの時間(3857)
            if KanaKanjiConverter.multiClausePhaseProbe == nil {
                KanaKanjiConverter.multiClausePhaseProbe = { ConversionPhaseRecorder.mark($0) }
            }
            ConversionPhaseRecorder.begin()
            #endif
            let converterLimit = max(
                presentationLimit * ExternalCandidateLimits.lookupMultiplier,
                presentationLimit + 12
            )
            // MEMFORENSICS(時限計測 2654): 変換1回(単文節+連文節)の同期前後差。
            // 8/25 16:56 の死は警告時 fp59.6 から 0.7 秒で 77MB(ActiveHard)に達しており、
            // 一時ピークがどの読み長で何MB育つかを Δalloc/Δfp で捕える。
            let conversionSnapshot = MemoryForensics.snapshot()
            // autoreleasepool: 変換バースト中の ObjC ブリッジ一時オブジェクト(NSString等)を
            // runloop のプール排出を待たず即解放し、malloc アリーナを押し広げるピークを抑える(2570)
            var converterCandidates = autoreleasepool {
                converter.candidates(
                    for: reading,
                    limit: converterLimit,
                    systemCandidateMode: systemCandidateMode
                )
            }
            // 未確定にカタカナで打った部分があれば、それが残っていない単文節の候補(キモノ→着物)は出さない(4056、ユーザ指定)
            converterCandidates = KanaKanjiConverter.candidatesKeepingLiteralKatakana(
                converterCandidates, composingText: composingRawText, reading: reading)
            let singleForTrace = Array(converterCandidates.prefix(8))
            var multiClauseLeadingKana = false
            #if DEBUG
            let timingSingleEndAt = CFAbsoluteTimeGetCurrent()
            #endif

            // 連文節変換(案1: 自前単語LM): フラグ on の時のみ、連文節候補を上位(先頭候補の次)へ
            // 合流。既存の単文節候補は必ず残し、重複は除外する(退行防止)。
            if Self.isMultiClauseConversionEnabled {
                // 直前の確定済み文字が数字なら文頭の助数詞を持ち上げる(2 確定→じしけんが→次試験が。2887)。
                // 単文節側の digitContextCounterBoostedCandidates と同じ文脈判定(値は kickoff 時に main で読んだもの)
                #if DEBUG
                ConversionPhaseRecorder.restart()
                #endif
                var multiClause = autoreleasepool {
                    converter.multiClauseCandidates(
                        for: reading,
                        systemCandidateMode: systemCandidateMode,
                        precedingCharacter: precedingCharacter,
                        precedingText: precedingLatinWord,
                        // 未確定にカタカナで打った部分はカタカナのまま 1 語に(4056、ユーザ指定)
                        composingText: composingRawText
                    )
                }
                // 候補ゼロ救済(2642): 単文節も連文節(4かな以上)も空の短い読み
                // (のいみ 等の助詞始まり断片)は、連文節を短読みで再試行して
                // 断片解釈(の+意味)を出す。通常読みには影響しない。
                if multiClause.isEmpty, converterCandidates.isEmpty, reading.count >= 2 {
                    multiClause = autoreleasepool {
                        converter.multiClauseCandidates(
                            for: reading,
                            systemCandidateMode: systemCandidateMode,
                            minReadingCountOverride: 2
                        )
                    }
                }
                #if DEBUG
                ConversionPhaseRecorder.pause()
                let timingMultiEndAt = CFAbsoluteTimeGetCurrent()
                timingMultiMs = (timingMultiEndAt - timingSingleEndAt) * 1000
                #endif
                self?.recordConversionTrace(
                    reading: reading,
                    multi: multiClause,
                    single: singleForTrace,
                    mode: systemCandidateMode
                )
                #if DEBUG
                timingTraceMs = (CFAbsoluteTimeGetCurrent() - timingMultiEndAt) * 1000
                #endif
                // MEMFORENSICS(時限計測 2611): 変換がアリーナ高水位を育てたかの帰属
                MemoryForensics.noteOperation("変換\(reading.count)字")
                // フットプリントが 5MB 動いたら理由付きで残す(2855)。alloc が動かない上昇を取り逃さない
                MemoryForensics.noteFootprintDrift("変換\(reading.count)字")
                if MemoryForensics.firstConversionPhasePending {
                    MemoryForensics.firstConversionPhasePending = false
                    MemoryForensics.notePhase("表示後の最初の変換")
                }
                MemoryForensics.noteConversion()
                // 予防的スリム化(2658): 変換はアリーナを押し広げる主因なので、その直後に
                // footprint が高ければ返却しておく。実測(8/27 05:39)では警告時点で
                // alloc 68 / used 39 = 29MB が「free 済みだが返していない」領域だった。
                // 警告(fp≈58)を待たずに返せば、警告そのものを減らせる。
                // relief は数ms だが連続変換で毎回走らせない(最短間隔 preventiveReliefMinimumInterval)
                // 実行は、下で変換結果を画面へ渡した後にする(3845)。以前はここで main に積んでいて、変換結果より先に
                // 順番が来るので、返却の時間がそのまま候補の表示の遅れになっていた(実機の main 待ち 90% 16〜18ms の一因)
                // MEMFORENSICS(時限計測 2651→2654): プロセス初回変換は必ず記録(2651 の
                // 実測: レキシコンオフ下で used +10〜12MB、自前構造は1MB弱=残りは遅延
                // ロード+フレームワーク側の初回ウォームアップ)。以降は Δalloc/|Δfp| が
                // 3MB 以上の変換だけ読み長付きで記録し、一時ピークの読み長依存を見る。
                let isFirstConversion = !KeyboardViewController.didProbeFirstConversionSpike
                MemoryForensics.noteSyncDelta(
                    "変換\(reading.count)字\(isFirstConversion ? "(初回)" : "")",
                    since: conversionSnapshot,
                    minDeltaMB: isFirstConversion ? -1_000 : 3.0
                )
                if isFirstConversion {
                    KeyboardViewController.didProbeFirstConversionSpike = true
                }
                // 連文節エンジンが全かなを最良に選んだか(提示層のかな識別退避を免除する根拠。
                // エンジン側は全かな結果を素通りエコーから守る妥当性フィルタ(curated/終助詞/
                // 全ノード辞書語/keepKana)を通しているので、提示層が別基準で覆すと
                // なるといいなー→成るといいなー のような食い違いになる。2688)
                multiClauseLeadingKana = (multiClause.first == pendingKey.composingRawText)
                if !multiClause.isEmpty {
                    // 連文節の並び(最良+変種)を先頭にそのまま置き、単文節候補を後ろに
                    // 続ける(重複は単文節側から除去)。連文節が返せる読み(4文字以上)では
                    // 大域最適の方が単文節合成より信頼できるため。
                    let multiSet = Set(multiClause)
                    var merged: [String] = multiClause
                    // 単文節#1 は連文節最良の「直後(2位)」に挿入する(消えない保険は維持しつつ、
                    // 先頭は常に連文節の大域最適)。以前は先頭に前置していたが、基底列挙順の悪い
                    // 単文節#1(はってある→這ってある 等)が連文節の正解(貼ってある)を潰していた。
                    // かな正書ケース(ところもあるが)もこの一般形に包含される。
                    // ただし単文節#1 が読みそのままの全かなで、かな正書の根拠(keepKana)も無いなら差し込まない。
                    // あらためてみてみたい で 連文節 あらためて見てみたい の直後に 全かな が入っていた(3758、ユーザ報告)。
                    // 全かなは後ろの単文節の並びと末尾のかなチップに残る
                    let singleBestIsBareKanaEcho = converterCandidates.first == reading
                        && !converter.shouldKeepKanaIdentityLeading(for: reading)
                    if let first = converterCandidates.first,
                        !multiSet.contains(first),
                        !singleBestIsBareKanaEcho {
                        // 例外: 〜しゃ/〜車 の全読み接辞複合(フランス車)は連文節の
                        // LM合成(フランス社)より先頭に置く(2522)。
                        let insertionIndex = converter.shouldPromoteSingleBestAboveMultiClause(
                            reading: reading,
                            singleBest: first
                        ) ? 0 : (merged.count >= 2 && KanaKanjiConverter.keepsSecondAgainstSingleBest(merged[0], merged[1]) ? 2 : min(1, merged.count))
                        merged.insert(first, at: insertionIndex)
                    }
                    for candidate in converterCandidates where !multiSet.contains(candidate) {
                        if !merged.contains(candidate) {
                            merged.append(candidate)
                        }
                    }
                    converterCandidates = merged
                }
            }

            // 仕上げ(main の applyAsyncCandidateGenerationResult)が引く重い問い合わせを、ここ(変換のキュー)で先に済ませて
            // キャッシュへ入れておく(3845)。結果は使わない。main は覚えた結果を引くだけになる
            // - かなを先頭に残すかの判定: 読みが 1 字伸びるたびにキャッシュが外れ、main で規則を全部たどっていた
            // - 数字の直後: 助数詞の後ろの読みを変換し直す(counterTailConversion)。main で変換そのものを呼んでいた
            _ = converter.shouldKeepKanaIdentityLeading(for: reading)
            // 短い読みの候補の続き(こう の 抗、かん の 艦/館 など。4099)。未確定がひらがなだけのときに、今までの候補の後ろへ足す。
            // メモリの切迫で候補を減らしているときは足さない。続きがある読みは約 940 で、ほかの読みは辞書を 1 回引くだけで空が返る
            let overflowTail: [String] = presentationLimit >= CandidateLimits.conversionDefault && composingRawText == reading
                ? converter.overflowCandidates(for: reading, systemCandidateMode: systemCandidateMode)
                : []
            if precedingCharacter != nil {
                _ = KanaKanjiConverter.digitContextCounterBoostedCandidates(
                    converterCandidates,
                    reading: reading,
                    precedingCharacter: precedingCharacter,
                    tailConversion: { converter.counterTailConversion($0) },
                    isCommonWord: { converter.isCommonWordForCounterBlock($0) },
                    verbTailConversion: { converter.counterVerbTailConversion($0) }
                )
            }
            #if DEBUG
            let timingQueueEndAt = CFAbsoluteTimeGetCurrent()
            let timingMulti = timingMultiMs
            let timingTrace = timingTraceMs
            let timingMultiPhases = ConversionPhaseRecorder.end()
            #endif
            DispatchQueue.main.async {
                defer {
                    sequencer.finish(generation)
                }
                guard let self else {
                    return
                }
                #if DEBUG
                let timingMainStartAt = CFAbsoluteTimeGetCurrent()
                #endif

                let applied = self.applyAsyncCandidateGenerationResult(
                    generation: generation,
                    cacheKey: pendingKey,
                    converterCandidates: converterCandidates,
                    multiClauseLeadingKana: multiClauseLeadingKana,
                    presentationLimit: presentationLimit,
                    overflowTail: overflowTail
                )
                #if DEBUG
                // 画面に使われた変換だけ数える(次の打鍵に追い越されたものは仕上げをしないので混ぜない)
                if applied {
                    let timingEndAt = CFAbsoluteTimeGetCurrent()
                    self.recordConversionTiming(ConversionTimingSample(
                        readingLength: reading.count,
                        queueWaitMs: (timingQueueStartAt - timingKickoffAt) * 1000,
                        singleMs: (timingSingleEndAt - timingQueueStartAt) * 1000,
                        multiMs: timingMulti,
                        traceMs: timingTrace,
                        mainWaitMs: (timingMainStartAt - timingQueueEndAt) * 1000,
                        applyMs: (timingEndAt - timingMainStartAt) * 1000,
                        totalMs: (timingEndAt - timingKickoffAt) * 1000,
                        multiPhaseMs: timingMultiPhases
                    ))
                }
                #else
                _ = applied
                #endif
                // 予防的スリム化(上のコメント参照)。候補を画面へ渡した後なので、表示を待たせない
                self.performPreventiveMallocReliefIfNeeded()
            }
        }
    }

    // 調査用(3827): 変換時間を集め、まとまった数ごとに要約を共有設定へ足す。main で呼ぶ。デバッグ版だけにコンパイルする(4016)
    #if DEBUG
    func recordConversionTiming(_ sample: ConversionTimingSample) {
        guard let line = conversionTimingProbe.record(sample), let sharedDefaults else {
            return
        }
        let edition = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"
        let timestamp = Self.diagnosticsTimestampFormatter.string(from: Date())
        var stored = sharedDefaults.stringArray(forKey: SharedDefaultsKeys.keyboardConversionTimingSummaries) ?? []
        stored.append("\(timestamp) [\(edition)] \(line)")
        if stored.count > ConversionTimingProbe.storedSummaryLimit {
            stored.removeFirst(stored.count - ConversionTimingProbe.storedSummaryLimit)
        }
        sharedDefaults.set(stored, forKey: SharedDefaultsKeys.keyboardConversionTimingSummaries)
    }
    #endif

    // 戻り値: 結果を画面に使ったか(次の打鍵に追い越されていたら false)
    @discardableResult
    func applyAsyncCandidateGenerationResult(
        generation: UInt64,
        cacheKey: CandidatePresentationCacheKey,
        converterCandidates: [String],
        multiClauseLeadingKana: Bool = false,
        presentationLimit: Int,
        overflowTail: [String] = []
    ) -> Bool {
        guard candidateGenerationSequencer.isCurrent(generation) else {
            return false
        }

        guard cacheKey.reading == effectiveComposingReading,
            cacheKey.composingRawText == effectiveComposingRawText,
            currentInputMode == .kana,
            activeConversion == nil else {
            return false
        }

        // 直前の確定済みの文字は 1 回だけ読む(以前は下の 4 か所でそれぞれ読んでいた。3845)。
        // 未確定が文脈に入っているとき(mountain view など)は、未確定の手前の字を見る(4011)
        let precedingCharacter = precedingCharacterBeforeComposition(composingRawText: cacheKey.composingRawText)
        let supplementaryCandidates = supplementaryLexiconCandidates(for: cacheKey.reading)

        let mergedWithinLimit: [String]
        if supplementaryCandidates.isEmpty {
            mergedWithinLimit = Array(converterCandidates.prefix(presentationLimit))
        } else {
            mergedWithinLimit = SupplementaryCandidateMerger.mergeSupplementaryAndConverterCandidates(
                reading: cacheKey.reading,
                supplementaryCandidates: supplementaryCandidates,
                converterCandidates: converterCandidates,
                contactCandidates: contactCandidatesForMergeWindow(reading: cacheKey.reading),
                emojiCandidates: emojiCandidatesForMergeWindow(reading: cacheKey.reading),
                limit: presentationLimit
            )
        }
        // 短い読みの候補の続き(4099)。今までの列(上限 24 件)は先頭にそのまま残し、後ろへ足す
        let merged = SupplementaryCandidateMerger.appendingOverflowTail(
            to: mergedWithinLimit,
            converterCandidates: converterCandidates,
            overflowTail: overflowTail,
            totalLimit: ExternalCandidateLimits.overflowExtendedLimit
        )

        let filtered = candidatesForPresentation(
            from: merged,
            composingText: cacheKey.composingRawText,
            multiClauseLeadingKana: multiClauseLeadingKana
        )

        // め終わり読みの『め/目』選好(序数/形容詞語幹)。連文節混じりの一覧にも一様に効かせる。
        let mePreferred = kanaKanjiConverter.applyMeSuffixPreferences(
            reading: cacheKey.reading,
            to: filtered
        )
        // 助数詞+付属語(回しか 等)を先頭候補の直後へ。直前確定が数字ならさらに先頭へ
        // (90確定→びょう→秒、1確定→かいしか→回しか)。main 実行なので proxy 可。
        let promoted = KanaKanjiConverter.counterKanaTailPromotedCandidates(
            mePreferred,
            reading: cacheKey.reading
        )
        let boosted = KanaKanjiConverter.digitContextCounterBoostedCandidates(
            KanaKanjiConverter.latinContextPreferredCandidates(
                promoted,
                reading: cacheKey.reading,
                precedingCharacter: precedingCharacter
            ),
            reading: cacheKey.reading,
            precedingCharacter: precedingCharacter,
            suppressedCandidates: kanaKanjiConverter.store
                .suppressedCandidatesByReading()[cacheKey.reading] ?? [],
            ordinalMeKanaFirst: !kanaKanjiConverter.withStateLock { kanaKanjiConverter.ordinalMeKanjiPreferred },
            tailConversion: { [weak self] tail in
                // 助数詞の後ろの読みを変換した形(しけん→試験、まえの→前の)を合成供給に使う(2645/2700/2820)
                self?.kanaKanjiConverter.counterTailConversion(tail)
            },
            isCommonWord: { [weak self] surface in
                self?.kanaKanjiConverter.isCommonWordForCounterBlock(surface) ?? false
            },
            // 助数詞の後ろの動詞の活用形(1+かいいこう→回行こう。4214)
            verbTailConversion: { [weak self] tail in
                self?.kanaKanjiConverter.counterVerbTailConversion(tail)
            }
        )
        // 助数詞「か」の表記(1か所/数か月)を設定順に(連文節混じりの一覧にも一様に効かせる。2816)
        let kaOrdered = kanaKanjiConverter.applyInflectionalKanaVariantPreference(
            reading: cacheKey.reading,
            to: kanaKanjiConverter.applyKaCounterVariantPreference(
                reading: cacheKey.reading, to: boosted,
                precedingCharacter: precedingCharacter
            )
        )

        // 文頭の感動詞(おっと 等)はかなを先頭へ(定数コメント参照。2846)。main 実行なので proxy 可
        let interjectionOrdered = KanaKanjiConverter.sentenceInitialInterjectionPromotedCandidates(
            kaOrdered,
            reading: cacheKey.reading,
            precedingCharacter: precedingCharacter
        )

        // 温度の度記号を設定の字形へ(内部正規形 °C/°F → ℃/℉ 等。同じになった候補は畳む。2773)
        let styled = degreeSymbolStyle.styled(interjectionOrdered)

        // あさって→10月10日(土) 等の実際の日付(カレンダーの日付書式に合わせる。3445)
        let dated = RelativeDateCandidates.inserting(
            into: styled,
            reading: cacheKey.reading,
            style: currentDateFormatStyle
        )

        let presentation = CandidatePresentation(
            composingText: cacheKey.composingRawText,
            candidates: dated,
            selectedIndex: nil
        )

        settledCandidatePresentation = presentation
        settledCandidatePresentationKey = cacheKey

        refreshKeyboardStateAsync()
        return true
    }

    // デバッグ: 実機のみ再現する誤変換の層特定用。直近1回の変換の生の連文節/単文節結果と
    // LM・フェイルセーフ・モードを上書き記録する(候補バーには出さない)。コンテナ診断で確認する。
    // 背景キュー(candidateGenerationQueue)から呼ばれるため UserDefaults 直書きのみ行う。
    func recordConversionTrace(
        reading: String,
        multi: [String],
        single: [String],
        mode: KanaKanjiCandidateSourceMode
    ) {
        // 打鍵内容そのものを記録するため開発ビルド専用(App Store ガイドライン4.4.2)。
        #if DEBUG
        guard let sharedDefaults else {
            return
        }
        let edition = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"
        let multiText = multi.prefix(4).joined(separator: "/")
        // 単文節は 8 つまで(3720: ほしがって で 星がって/干しがって/法師がって の 3 つしか残らず、欲しがって が
        // 4 番め以降にあるのか無いのかを見分けられなかった)
        let singleText = single.prefix(8).joined(separator: "/")
        let wordLM = kanaKanjiStore.hasWordLMMetadata ? "1" : "0"
        let fallback = kanaKanjiStore.isSystemDictionaryFallback() ? "1" : "0"
        let trace = "[\(edition)] \(reading)\n連文節: \(multiText.isEmpty ? "(空)" : multiText)\n単文節: \(singleText.isEmpty ? "(空)" : singleText)\nwLM=\(wordLM) fallback=\(fallback) fs=\(memoryFailSafeProfile.rawValue) mode=\(mode.rawValue)"
        // 単文節の点数内訳(2732。Mac/実機の並び差の切り分け用)
        let scoreTrace = kanaKanjiConverter.scoreTraceForDiagnostics(reading: reading).map { "\n点数: \($0)" } ?? ""
        sharedDefaults.set(trace + scoreTrace, forKey: SharedDefaultsKeys.keyboardConversionLastTrace)
        #else
        return
        #endif
    }

    func kanaKanjiCandidates(
        for reading: String,
        limit: Int,
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        guard limit > 0 else {
            return []
        }

        let converterLimit = max(limit * ExternalCandidateLimits.lookupMultiplier, limit + 12)
        let converter = kanaKanjiConverter
        // 変換の実行系を candidateGenerationQueue に一本化する(呼び出し元は main のみ)。
        // main 直呼びだと非同期経路と並行してエンジンが2系統で走っていた。直前まで表示
        // していた読みなら converter 側キャッシュにヒットするため、sync でも実質即時。
        let converterCandidates = candidateGenerationQueue.sync {
            converter.candidates(
                for: reading,
                limit: converterLimit,
                systemCandidateMode: systemCandidateMode
            )
        }
        let supplementaryCandidates = supplementaryLexiconCandidates(for: reading)

        let merged: [String]
        if supplementaryCandidates.isEmpty {
            merged = Array(converterCandidates.prefix(limit))
        } else {
            merged = SupplementaryCandidateMerger.mergeSupplementaryAndConverterCandidates(
                reading: reading,
                supplementaryCandidates: supplementaryCandidates,
                converterCandidates: converterCandidates,
                contactCandidates: contactCandidatesForMergeWindow(reading: reading),
                emojiCandidates: emojiCandidatesForMergeWindow(reading: reading),
                limit: limit
            )
        }

        // 表示経路(applyAsyncCandidateGenerationResult)と同じ位置に日付を入れる(3445)
        return RelativeDateCandidates.inserting(
            into: merged,
            reading: KanaTextNormalizer.normalizedReading(reading),
            style: currentDateFormatStyle
        )
    }

    // コンテナーの「カレンダー > 日付書式」の方式。相対の日付語の候補に使う(3445)
    var currentDateFormatStyle: DateFormatStyle {
        let raw = sharedDefaults?.string(forKey: SharedDefaultsKeys.dateFormatStyle) ?? ""
        return DateFormatStyle(rawValue: raw) ?? .japanese
    }

    func candidatesForPresentation(
        from candidates: [String],
        composingText: String,
        multiClauseLeadingKana: Bool = false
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
        candidates = SupplementaryCandidateMerger.demotingPresentationTailSeed(candidates, reading: composingReading)
        // 読みが完全一致するときだけ、指定表層をこの順で先頭に並べる(そう→添う,沿う。seed だと連文節が崩れる。3772)
        candidates = SupplementaryCandidateMerger.promotingPresentationOrderSeed(candidates, reading: composingReading)

        guard !composingText.isEmpty else {
            return candidates
        }

        // かな識別(候補==入力かな)の扱い:
        // かなが正書とみなせる根拠(辞書に実在するかな語=ちゃんと、追加語彙=だが/なのに、
        // 学習済み)がある読みだけ変換候補側にも残す。活用+postfix の合成で組み上がった
        // かな全文一致(かってみようかな 等)は変換意図の入力なので末尾チップに一本化する。
        // 合流済みリストの先頭がかな識別=エンジンが変換の最良としてかなを選んだ場合でも、
        // かな正書の根拠(shouldKeepKanaIdentityLeading)がある時だけ先頭で残す。根拠が無い
        // のに先頭に来ているのはエンジンのかな識別スコアの偶発的先行(ずかんで→ずかんで が
        // 図鑑で より前 等)で、これは下の (B)/(C) で末尾寄せ・除去する。やってそうな/
        // のことです/あるのね 等は keepLeading=true なのでここで先頭維持される。
        if let first = candidates.first,
            first == composingText,
            isKanaOnlyText(first),
            multiClauseLeadingKana
                || kanaKanjiConverter.shouldKeepKanaIdentityLeading(for: composingReading) {
            return candidates
        }
        // かなを変換候補の列の seed の位置に残す読み(かぶ: 株/カブ/蕪/下部/かぶ/🫜 の順。ユーザ指定 3688)。
        // seed が 2 番目以降にかなを並べている読みは 454 あるので、一律にはせず名指しの読みだけ
        if Self.kanaKeptAtSeedPositionReadings.contains(composingReading), isKanaOnlyText(composingText),
            KanaKanjiSeedDictionary.seed[composingReading]?.dropFirst().contains(composingText) == true {
            return candidates
        }
        // かなを変換候補の列のエンジンの位置(2 番め)に残す読み(何でしたっけ/なんでしたっけ/ナンでしたっけ。かなが末尾のチップに
        // 回って ナン が 2 番めになっていた。3824、ユーザ指定)
        if Self.kanaKeptAtEnginePositionReadings.contains(composingReading), isKanaOnlyText(composingText),
            let kanaIndex = candidates.firstIndex(of: composingText), kanaIndex <= 2 {
            return candidates
        }
        if kanaKanjiConverter.shouldKeepKanaIdentityLeading(for: composingReading) {
            // かな正書の根拠があり、かつ合流後の上位(3位以内=ひらがなのは/あったが 等、
            // 会った/合った 等の妥当な漢字候補の直後に置きたいかな)に居るかな識別は位置維持。
            if let kanaIndex = candidates.firstIndex(where: {
                $0 == composingText && isKanaOnlyText($0)
            }), kanaIndex <= 2 {
                return candidates
            }
            // それより下位のかな識別は末尾へ回す。うってしまって 等で 売ってしまって
            // (1位)の直後にかなが挟まるのを防ぎ、かな確定チップに近い位置に揃える
            // (候補としては残す)。
            var reordered = candidates.filter { candidate in
                !(candidate == composingText && isKanaOnlyText(candidate))
            }
            if reordered.count != candidates.count, isKanaOnlyText(composingText) {
                reordered.append(composingText)
            }
            return reordered
        }

        return candidates.filter { candidate in
            !(candidate == composingText && isKanaOnlyText(candidate))
        }
    }

    // たこ: 胼胝/胝/胼/腓胝 の次に かな(3749、ユーザ指定)。きが: 起臥/木香 の次に かな(3752、ユーザ指定)
    // うそつく/うそついて/うそついた: 嘘つく の次に かな(3840、ユーザ指定)
    static let kanaKeptAtSeedPositionReadings: Set<String> = ["かぶ", "ひろし", "しょう", "たこ", "きが", "うそつく", "うそついて", "うそついた"]
    // かなを変換候補の列のエンジンの位置に残す読み(seed の無い連文節の読み。3824、ユーザ指定)
    // いっしょに: 表示の並び(presentationOrderSeed)で先頭に置いた かな を残す(4211、ユーザ指定)
    static let kanaKeptAtEnginePositionReadings: Set<String> = ["なんでしたっけ", "なんでしたっけね", "なんでしたか", "いっしょに"]

    func isKanaOnlyText(_ text: String) -> Bool {
        guard !text.isEmpty else {
            return false
        }

        return text.allSatisfy { character in
            KanaTextNormalizer.normalizedKanaCharacter(from: String(character)) != nil
        }
    }

    func trailingLatinSuggestionToken(from context: String) -> String {
        guard !context.isEmpty else {
            return ""
        }

        var tokenScalars: [UnicodeScalar] = []
        let maxTokenScalars = 64
        var containsLatinCore = false

        for scalar in context.unicodeScalars.reversed() {
            if isLatinSuggestionCoreScalar(scalar) {
                tokenScalars.append(scalar)
                containsLatinCore = true
            } else if isLatinSuggestionMarkScalar(scalar) {
                guard !tokenScalars.isEmpty else {
                    break
                }

                tokenScalars.append(scalar)
            } else if isLatinSuggestionConnectorScalar(scalar) {
                guard containsLatinCore else {
                    break
                }

                tokenScalars.append(scalar)
            } else {
                break
            }

            if tokenScalars.count >= maxTokenScalars {
                break
            }
        }

        guard !tokenScalars.isEmpty,
            containsLatinCore else {
            return ""
        }

        let token = String(String.UnicodeScalarView(tokenScalars.reversed()))
            .trimmingCharacters(in: latinSuggestionTokenBoundaryCharacterSet)

        guard isLatinSuggestionToken(token) else {
            return ""
        }

        return token
    }

    var latinSuggestionTokenBoundaryCharacterSet: CharacterSet {
        CharacterSet(charactersIn: " -.&'’/,+:;()!?")
            .union(.whitespacesAndNewlines)
    }

    func isLatinSuggestionConnectorScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar {
        case " ", "-", ".", "&", "'", "’", "/", ",", "+", ":", ";", "(", ")", "!", "?":
            return true
        default:
            return false
        }
    }

    func isLatinSuggestionCoreScalar(_ scalar: UnicodeScalar) -> Bool {
        if CharacterSet.decimalDigits.contains(scalar) {
            return true
        }

        let scalarText = String(scalar)

        if scalarText.range(of: #"\p{Latin}"#, options: .regularExpression) != nil {
            return true
        }

        return false
    }

    func isLatinSuggestionMarkScalar(_ scalar: UnicodeScalar) -> Bool {
        let category = scalar.properties.generalCategory

        return category == .nonspacingMark || category == .spacingMark
    }

    func isLatinSuggestionToken(_ token: String) -> Bool {
        guard token.range(of: #"[\p{Latin}0-9]"#, options: .regularExpression) != nil else {
            return false
        }

        return token.range(
            of: #"^[\p{Latin}\p{M}0-9 \-\.&'’/,+:;()!?]+$"#,
            options: .regularExpression
        ) != nil
    }

    func isCurrentLatinSuggestionQuery(_ suggestion: String, query: String) -> Bool {
        suggestion.trimmingCharacters(in: .whitespacesAndNewlines) == query
    }

    // 打った文字の大小に候補の表記を適応させる(付与のみ、除去はしない):
    // - 全大文字入力(2文字以上)なら候補全体を大文字化(NATUR→NATURAL)
    // - 先頭だけ大文字入力なら候補の先頭を大文字化(Natur→Natural)
    // - 候補が既に大文字を含む(独名詞 Natur、NÜCHI 等)場合はそのまま。
    //   小文字入力で独名詞を小文字化することもしない(正書の大文字を壊さない)。
    static func adaptedLatinSuggestionCase(_ suggestion: String, toQuery query: String) -> String {
        guard let queryFirst = query.first, queryFirst.isUppercase else {
            return suggestion
        }

        let queryLetters = query.filter(\.isLetter)

        if queryLetters.count >= 2, queryLetters.allSatisfy(\.isUppercase) {
            return suggestion.uppercased()
        }

        guard let suggestionFirst = suggestion.first, suggestionFirst.isLowercase else {
            return suggestion
        }

        return suggestionFirst.uppercased() + suggestion.dropFirst()
    }
}
