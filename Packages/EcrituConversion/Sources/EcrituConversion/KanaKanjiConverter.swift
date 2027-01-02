import Foundation

public final class KanaKanjiConverter {
    struct CandidateCacheKey: Hashable {
        let reading: String
        let limit: Int
        let modeRawValue: String
        // 数字接頭の有無。正規化読みは数字を落とすため、これをキーに含めないと
        // 「2もん」が先に計算済みの「もん」のキャッシュを引き当て、数字直後の助数詞
        // ブースト(下の digitContextCounterBoostedCandidates)に到達しない。
        // 呼び出し順に依存して助数詞が出る/出ないが変わる状態だった(2596)。
        let hasDigitPrefix: Bool
        // 数字接頭の 1 の位(2ばい と 3ばい は助数詞の連濁で 杯 の出方が違う。3778)。有無だけだと 2ばい の結果を 3ばい が引き当てていた
        var digitPrefixTail: Character? = nil
    }

    public let store: KanaKanjiStore

    // 変換器の可変状態(キャッシュ等)の排他。以前は DispatchQueue.sync だったが、ジェネリックな sync は呼び出しごとに
    // 脱抽象化サンクの箱を確保する(打鍵あたり約 1500 回。3096 の確保実測)。NSLock なら確保ゼロ。全部 sync 利用だったので意味は同じ
    let stateLock = NSLock()

    @inline(__always)
    public func withStateLock<T>(_ body: () throws -> T) rethrows -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return try body()
    }

    var candidateCache: [CandidateCacheKey: [String]] = [:]

    // 読み → その読み+た の活用形の一覧(isInflectedTaFormOfKnownVerb。3848)
    var multiClauseTaFormsByReading: [String: Set<String>] = [:]
    // 読み → 活用を戻して抑制を照らす手がかり(candidatesForReading。3848)
    var deinflectionSuppressionProbeCache: [String: [DeinflectionSuppressionProbe]] = [:]

    // 助数詞の後ろの読みを変換した結果(counterTailConversion。値が nil のものも覚える)
    var counterTailConversionCache: [String: String?] = [:]

    var candidateCacheOrder: [CandidateCacheKey] = []

    let candidateCacheLimit = 96

    // 連文節の span 別活用派生キャッシュ(キー "mode|読み")。前置き入力ではスパンの大半が
    // 毎キーストロークで再出現し、活用派生はルール全走査×基底候補取得で最も高くつくため。
    // 学習・抑制・設定変更時は invalidateCandidateCache で一緒に消える。
    var multiClauseInflectionCache: [String: [String]] = [:]
    // 連文節の作業容器プール(定義コメント参照。案 2、3097)。stateLock 保護
    var multiClauseScratchPool: [MultiClauseScratch] = []
    // 前の打鍵の経路選びの控え(定義コメント参照。4065)。新しいものが末尾。stateLock 保護。設定・学習が変わると候補のキャッシュと一緒に消える
    var multiClauseViterbiReuses: [MultiClauseViterbiReuse] = []
    let multiClauseInflectionCacheLimit = 1024
    // 名詞+た の遮断判定(isInflectedTaFormOfKnownVerb)のメモ。DP の遷移ごとに活用エンジンを呼んでいて
    // 連文節の処理時間の約7%を占めていた(2805 プロファイル)。キー "prevReading\tprevSurface"

    // shouldKeepKanaIdentityLeading のメモ(結果適用のたび main で全ルール走査+sqlite点
    // クエリが走っていた)。学習・抑制・設定変更で invalidateCandidateCache と一緒に消える。
    var kanaIdentityLeadingCache: [String: Bool] = [:]
    let kanaIdentityLeadingCacheLimit = 256
    // かな先頭を保つ判定が立った根拠のラベル(KanaIdentity の行番号。空=立たなかった、cache=キャッシュ命中。3689)
    var lastKanaIdentityGroundForDiagnostics: String = ""
    var kanaIdentityGroundByReadingForDiagnostics: [String: String] = [:]
    // 直近の単文節 finalize の点数内訳(DEBUG の実機トレース用。stateLock 保護。2732)
    // 読みごとに残す(3688)。1 本だけだと、表示の読みの後に部分の読み(連文節の区間)の finalize が走って上書きされ、
    // 実機の記録に点数が載らなかった(かってなかった)。件数は scoreTraceByReadingLimit まで
    var scoreTraceByReadingForDiagnostics: [String: String] = [:]
    let scoreTraceByReadingLimit = 64
    var scoreLedgerForDiagnostics: [String: [Int]] = [:]
    public func scoreTraceForDiagnostics(reading: String) -> String? {
        withStateLock { scoreTraceByReadingForDiagnostics[reading] }
    }

    // applyScriptVariantCandidateModes へ活用派生集合を渡すための一時置き場(candidates() 内のみ使用)
    var inflectionDerivedCandidatesForScriptVariant: Set<String> = []
    var historicalKanaSurfaceAllowed: Bool = false
    // 仮名踊り字(ゝ/ゞ/ヽ/ヾ)。旧仮名遣い(ゐゑヰヱ)とは独立に制御する。
    var iterationMarkSurfaceAllowed: Bool = false
    // カタカナ強調表記(ウマイ/ばかリ 等=表層のひらがな化が読みと一致)と
    // 交ぜ書き(まん延/作ひん 等=常用漢字外を嫌ったかな開き)の扱い。既定は抑制。
    var katakanaEmphasisCandidateMode: ScriptVariantCandidateMode = .suppress
    var mixedScriptCandidateMode: ScriptVariantCandidateMode = .suppress
    // 旧字体・異体字の抑制(小分類ごとにコンテナー設定。人名は分類に関わらず常に対象外。2991)
    var scriptVariantSuppressionCategories: Set<ScriptVariantSuppressionCategory> =
        ScriptVariantSuppressionCategory.defaultEnabled
    // かなで書く言葉(所謂/即ち/下さい/事/此処 等。KanaSpellingTable)を抑制する仲間。入っていない仲間は抑制せず、
    // かなを先頭にして漢字はその後ろに置く(3404)。初期設定は全部抑制
    // 初期設定: 副詞(漢字も残す) 以外を抑制(3552)。実機は設定読み込みで上書きされる
    var kanaSpellingSuppressedCategories: Set<KanaSpellingCategory> = Set(KanaSpellingCategory.allCases.filter(\.suppressedByDefault))
    // 名詞以外の熟字訓やそれに類するものの抑制(美味しい/流石/素敵/態々 等。CompoundReadingTable、X.7、4073)。
    // 初期値は現代的初期設定と同じ(4 つの仲間とも抑制、よく使うものは例外)。実機は設定読み込みで上書きされる。
    // activeCompoundReadingEntries は設定から作った引き方(KanaKanjiConverter+CompoundReading.swift)
    var compoundReadingSuppressionSetting = CompoundReadingSuppressionSetting.contemporary
    var activeCompoundReadingEntries = ActiveCompoundReadingEntries(setting: .contemporary)
    // 同音の漢字による書きかえ(臆測⇄憶測。KanjiRewriteTable、3422)。キーボードが設定を読んで入れる。
    // nil(設定を入れる前)は並びに触らない。キーボードは値の無い端末でも 両方(前を先に) を入れる
    var kanjiRewritePreference: KanjiRewritePreference?
    // 報告の後に常用漢字に加わった字の組(臆測⇄憶測、肝腎⇄肝心。KanjiRewriteTable.lateStandardizedPairs、X.10。3570)。
    // kanjiRewritePreference とは別に選ぶ。nil は並びに触らない(テストの既定)
    var lateStandardizedRewritePreference: KanjiRewritePreference?
    // 書きかえの例外グループ(KanjiRewritePreference.everydayAfterFirstPairs)を設定にかかわらず常用漢字先にする(3644)
    var kanjiRewriteEverydayException = true
    // ナカグロでつなぐカタカナ言葉(ロー・ギア)を、ナカグロ付きで先に出す(コンテナー設定 X.15。4229)
    var katakanaMiddleDotPreferred = true
    // 変換候補に絵文字を出すか。コンテナーの emoji 候補(C.1)に従う(3423)。読みからの絵文字(ねこ→🐱)はキーボード側で
    // 止めているが、国旗(drapeaux の 🇫🇷 等は辞書に入っている)と学習した絵文字はここで止める。
    // 追加語彙(ショートカット)の絵文字はこの設定に関わらず出す
    var emojiCandidatesEnabled = true
    // 記号・文字に紛れやすい絵文字のうち抑制する分(C.1 の 2 つのスイッチ、ConfusableEmojiGroup。4135)。追加語彙の絵文字は残す
    var suppressedConfusableEmojis: Set<String> = []
    // め終わり読みの『め/目』選好(コンテナー設定。applyMeSuffixPreferences 参照)。
    // 序数(première…): true=漢字『目』を先に(既定。1973年内閣告示第2号 通則4 の表記)。
    // 形容詞語幹(un peu…): true=『目』形も出す(かな『め』が先)。既定はオフ(告示 付表の語1)。
    public var ordinalMeKanjiPreferred: Bool = true
    // 助数詞「か」の表記(1か所/数か月)の表示順とオン/オフ(コンテナー設定。2816)
    var kaCounterVariantPreference: KaCounterVariantPreference = .default
    // 数詞+助数詞の表記(アラビア数字/漢数字の順と有無。コンテナー設定 X.14。3702)。テスト(設定なし)は両方・アラビア数字が先
    var numeralStylePreference: NumeralStylePreference = .arabicFirst
    // 送り仮名の許容形(終る/取扱う/届)の扱い(コンテナー設定。2820)
    var inflectionalKanaVariantPreference: InflectionalKanaVariantPreference = .default
    var adjectiveMeKanjiCandidatesEnabled: Bool = false
    // 形式名詞の 目(ひどい目に遭う/痛い目を見る)に ひらがなの め の候補も出す(コンテナー設定 X.13 のサブ項目。3790)。
    // true=目 の次に め の形も出す(組み込みの値)。false=め の形は出さない(applyFormalNounMeKana 参照)
    var formalNounMeKanaCandidatesEnabled: Bool = true
    // ワイン用語優先(デバッグ版専用。3805、ユーザ指定)。true のとき WineTermPriority の表の語を、同じ読みの一般語より先にする
    // (どうろ→Douro/ドウロ、たな→Tannat)。変換の本体の初期値は false(テストは今までどおりの並びで動く)。
    // デバッグ版のキーボードが設定(初期値オン)を読んで true にする。リリース版では表も処理も入らない
    var wineTermPriorityEnabled: Bool = false

    public init(store: KanaKanjiStore) {
        self.store = store
        // 設定で決まる抑制(X.7 の活用する語)の初期値を store へ渡す(setter は値が変わったときしか動かないので、ここで 1 回。4073)
        store.setSettingDrivenSuppression(activeCompoundReadingEntries.inflectingSuppression)
    }

    // 設定の値を入れ替える。値が変わったときだけ候補のキャッシュを捨てる。以前は下の set〜 17 本がそれぞれ同じ形
    // (ロック→同じ値なら戻る→代入→キャッシュを捨てる)を書いていた(3837)
    private func updateSetting<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<KanaKanjiConverter, Value>, to newValue: Value
    ) {
        withStateLock {
            guard self[keyPath: keyPath] != newValue else {
                return
            }
            self[keyPath: keyPath] = newValue
            invalidateCandidateCache()
        }
    }

    public func setHistoricalKanaSurfaceAllowed(_ allowed: Bool) {
        updateSetting(\.historicalKanaSurfaceAllowed, to: allowed)
    }

    public func setIterationMarkSurfaceAllowed(_ allowed: Bool) {
        updateSetting(\.iterationMarkSurfaceAllowed, to: allowed)
    }

    public func setOrdinalMeKanjiPreferred(_ enabled: Bool) {
        updateSetting(\.ordinalMeKanjiPreferred, to: enabled)
    }

    public func setNumeralStylePreference(_ preference: NumeralStylePreference) {
        updateSetting(\.numeralStylePreference, to: preference)
    }

    public func setKaCounterVariantPreference(_ preference: KaCounterVariantPreference) {
        updateSetting(\.kaCounterVariantPreference, to: preference)
    }

    public func setInflectionalKanaVariantPreference(_ preference: InflectionalKanaVariantPreference) {
        updateSetting(\.inflectionalKanaVariantPreference, to: preference)
    }

    public func setAdjectiveMeKanjiCandidatesEnabled(_ enabled: Bool) {
        updateSetting(\.adjectiveMeKanjiCandidatesEnabled, to: enabled)
    }

    public func setWineTermPriorityEnabled(_ enabled: Bool) {
        updateSetting(\.wineTermPriorityEnabled, to: enabled)
    }

    public func setFormalNounMeKanaCandidatesEnabled(_ enabled: Bool) {
        updateSetting(\.formalNounMeKanaCandidatesEnabled, to: enabled)
    }

    public func setKatakanaEmphasisCandidateMode(_ mode: ScriptVariantCandidateMode) {
        updateSetting(\.katakanaEmphasisCandidateMode, to: mode)
    }

    public func setScriptVariantSuppressionCategories(_ categories: Set<ScriptVariantSuppressionCategory>) {
        updateSetting(\.scriptVariantSuppressionCategories, to: categories)
    }

    public func setKanaSpellingSuppressedCategories(_ categories: Set<KanaSpellingCategory>) {
        updateSetting(\.kanaSpellingSuppressedCategories, to: categories)
    }

    public func setEmojiCandidatesEnabled(_ enabled: Bool) {
        updateSetting(\.emojiCandidatesEnabled, to: enabled)
    }

    public func setSuppressedConfusableEmojiGroups(_ groups: Set<ConfusableEmojiGroup>) {
        updateSetting(\.suppressedConfusableEmojis, to: ConfusableEmojiGroup.suppressedEmojis(for: groups))
    }

    // 絵文字を含むか。国旗(地域指示記号)、絵文字表示が既定の字(🐱)、異体字セレクタ 16 付きの絵文字(☺︎ でなく ☺️)。
    // ★・☆・✕ のような記号(絵文字表示が既定でない)は含めない
    static func containsEmoji(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        for (index, scalar) in scalars.enumerated() {
            if (0x1F1E6...0x1F1FF).contains(scalar.value) || scalar.properties.isEmojiPresentation {
                return true
            }
            if scalar.properties.isEmoji, index + 1 < scalars.count, scalars[index + 1].value == 0xFE0F {
                return true
            }
        }
        return false
    }

    public func setKatakanaMiddleDotPreferred(_ enabled: Bool) {
        updateSetting(\.katakanaMiddleDotPreferred, to: enabled)
    }

    // ナカグロ付き/無しの並び(X.15)。単文節と連文節で共用
    func katakanaMiddleDotOrdered(reading: String, candidates: [String]) -> [String] {
        KatakanaMiddleDotOrdering.ordered(
            reading: reading, candidates: candidates,
            dottedFirst: withStateLock { katakanaMiddleDotPreferred }, learned: store.learnedDictionary()
        )
    }

    public func setKanjiRewriteEverydayException(_ enabled: Bool) {
        updateSetting(\.kanjiRewriteEverydayException, to: enabled)
    }

    public func setKanjiRewritePreference(_ preference: KanjiRewritePreference) {
        updateSetting(\.kanjiRewritePreference, to: preference)
    }

    public func setLateStandardizedRewritePreference(_ preference: KanjiRewritePreference) {
        updateSetting(\.lateStandardizedRewritePreference, to: preference)
    }

    public func setMixedScriptCandidateMode(_ mode: ScriptVariantCandidateMode) {
        updateSetting(\.mixedScriptCandidateMode, to: mode)
    }

    public func preloadSystemDictionaryIfNeeded(onLoaded: (() -> Void)? = nil) {
        store.prepareSystemDictionaryIfNeeded { [weak self] in
            guard let self else {
                onLoaded?()
                return
            }

            self.withStateLock {
                self.invalidateCandidateCache()
            }

            onLoaded?()
        }
    }

    public func clearSharedDataCaches() {
        store.clearSharedDataCaches()

        withStateLock {
            invalidateCandidateCache()
        }
    }

    // 学習リセットの反映(2968)。学習キャッシュを書き出さずに捨ててから通常の破棄を行う
    public func applyLearningReset() {
        store.discardLearningCachesWithoutPersist()
        clearSharedDataCaches()
    }

    // メモリ対策用の全キャッシュ破棄。sqlite インデックス(連文節LM)は保持する
    // (close しても解放量はごく僅かなのに連文節が停止して劣化変換になるため)。
    public func clearAllCaches() {
        store.clearSystemDictionaryJSONCaches()
        store.clearSharedDataCaches()

        withStateLock {
            invalidateCandidateCache()
        }
    }

    // メモリ内訳census用: converter 側キャッシュの件数+store 側の要約を1行で返す。
    // 診断ログ(DEBUG)とテストにしか使わないので DEBUG だけで組み立てる(3313)
    #if DEBUG
    public func diagnosticsCacheCountsSummary() -> String {
        let converterPart = withStateLock {
            "cand=\(candidateCache.count)"
                + " kanaLead=\(kanaIdentityLeadingCache.count)"
                + " multiInfl=\(multiClauseInflectionCache.count)"
        }
        return converterPart + " " + store.diagnosticsCacheCountsSummary()
    }
    #endif

    public func preloadSharedDataCachesIfNeeded() {
        _ = store.ajoutVocabulary()
        _ = store.learnedDictionary()
        _ = store.initialAjoutVocabulary()
        _ = store.suppressedCandidatesByReading()
        _ = store.learningScores(for: "あ")
    }


    // 候補スコアの基礎点。生成経路ごとの優先順位をここで一元管理する。
    // 大小関係の意図: 追加語彙 > 学習語彙 > 辞書 > 丁寧接頭辞 > 序数
    //   > 数値単位 > postfix(語幹キャッシュ/BFS とも同点) > 名詞漢字接辞 > 活用 > ガル形。
    // 補正(ブースト/ペナルティ)は +RankingHeuristics の定数を参照。
    enum CandidateScore {
        // 漢数字+ケ/ヶ の地名断片(二ケ所 等)を数詞複合の後ろへ下げる幅(辞書 1200 → 複合 400 未満に)
        static let kanjiNumeralKePlaceNameDemotion = 1000
        static let ajoutVocabulary = 2400        // 追加語彙(手動+初期)
        static let learnedDictionary = 2280     // 学習語彙
        // 補助語彙(ryukyu/vin/it.plist=SecondVocab)。人手で足した語なので辞書より上に置く。
        // 既定 word_cost が高め(3字11000/4字7500)なので、そのままだと同読みの収穫語より後ろに
        // 沈む(いちまん の 糸満 が 一満 の後)。学習(2280)/追加語彙(2400)より下=ユーザーの
        // 直接の意思表示は依然として優先。**同じ読みに語LM実在の一般語がある場合は昇格しない**
        // (び→美 が 日 を、にほん→🇯🇵 が 日本 を押し下げる事故を防ぐ。実測で先頭が入れ替わる
        // 読みは2331件・うち頻出語衝突525件だった。2497)
        static let supplementalVocabulary = 1500
        static let systemDictionary = 1200      // 辞書(sqlite/seed)
        // 押し上げない補助語彙(同読みに LM 実在の一般語がある。上の supplementalVocabulary の注記)の帯(3326)。
        // 辞書の普通の語(1200)より下、合成(当時の quickPostfix 1120)のすぐ上。1150 では から の 嘉良(ryukyu の地名)が
        // 普通の語の 唐 を抜いた(全網)ので、合成をぎりぎり超える値にする。収穫帯(1030)より上。
        // 普通の語の並びは保ったまま、vin/ryukyu などの語を 名詞+や のような合成の後ろに埋もれさせない
        static let unpromotedSupplementalVocabulary = 1125
        // 辞書を作る段の上限で落ちていて辞書へ戻した名詞(恒星/校歌/管。4101)。押し上げない補助語彙(1125)のすぐ下、合成より上
        static let restoredNounDictionary = 1110
        static let politePrefix = 1100          // お/ご 丁寧接頭辞派生
        static let ordinalMeFallback = 1080     // 序数(〜つ目)
        static let numericUnitFallback = 1070   // 数値+単位
        // postfix 合成は語幹キャッシュ経路(quick)と BFS 探索経路で同じ集合を別々に作るが、点数は同じにする。
        // quick が 1120 で BFS より上だったころは、直前の読み(おす)がキャッシュにあるかどうか=打鍵の速さで
        // 丁寧接頭辞(1100)/序数/数値単位との上下が入れ替わり、同じ おすし が お寿司 先頭のときと 押すし 先頭の
        // ときがあった(実機トレース 3443、Mac でも温めたキャッシュで再現)。2509/2513/3256 も同じ原因の個別対処だった(3534)
        static let bfsPostfix = 1040            // postfix(BFS完全探索)
        static let nativeWordDayTailCompound = 1300   // 日付の和語+目/間/前/後/以内(3日以内)。数詞の帯(400/360)を足し、後段の減点(260)を引いても合成(1260)より上に
        static let quickPostfix = bfsPostfix    // postfix(語幹キャッシュ利用)
        // かな先頭の用言の活用形で、かなを先頭に置く点差の上限(同じ経路の候補は並び順で 1〜2 点ずつ下がる。経路の違いは 40 点以上。3956)
        static let kanaLeadingNearTieMargin = 8
        // 否定の形の後ろに付いてよい語(空=否定で終わる形)。の/に/で は入れない(以内の/以内に/以内で)
        static let kanaLeadingNegativeTails: Set<String> = [
            "", "よ", "ね", "な", "わ", "ぞ", "よね", "けど", "から", "し", "です", "ですよ", "ですね", "って", "んだ", "んです", "かな", "かも",
        ]
        static let nounKanjiAffix = 1000        // 名詞+漢字接辞(課/可/別 等)
        static let inflection = 980             // 活用形派生
        // 五段の裸の連用形(複合動詞 誘い出し/思い出し)への加点。点数は経路ごとに加算されるため、
        // かな接尾の合成(誘い+だし=bfsPostfix 1040)と派生(誘いだす→誘いだし 979)の両方を持つ表記(2019)を
        // 派生だけの 誘い出し(980)が抜くには合成点を超える加点が要る(3250)。合成点は経路で違い、実機の語幹キャッシュ経由
        // (quickPostfix 1120)は Mac の探索経路(bfsPostfix 1040)より高い(実機トレース 3253: 誘いだし=2099 > 誘い出し=2030)。
        // 高い方の 1120 を超える値にする(3256)
        static let consonantStemBareContinuativeCompoundBoost = 1160
        // 一段の語幹(辞書語が実質無い読み。ゆで/あずけ/とらえ)への加点。かな識別(1417)+派生のかな(979)=2396 と
        // X+で 合成(湯で 1260)の上に 茹で/預け を出す(3251)
        static let vowelStemStemCompoundBoost = 1500
        // 関西方言の ている→とる 縮約形(騙しとった)を同経路の標準形(騙し取った)より後ろへ下げる幅(2887)
        static let kansaiContractionDemotion = 60
        // ガル形派生(許可リストの語だけ)。postfix 合成(1040)より上にする(3722、ユーザ報告: 実機で ほしがって が
        // 星がって/干しがって/法師がって(ほしが+って の合成 1260)で埋まり、欲しがって(970+220=1190)が 9 番め以降だった。
        // 合成は打鍵の途中の候補のキャッシュがあるときだけ出るので、打鍵の速さで OK/NG が入れ替わっていた)。辞書(1200)より下
        static let adjectiveGaru = 1100
        // 歴史的経緯: 数詞複合はブースト値(360)を基礎点として流用してきた。
        // 辞書語より大きく下に置く意図はそのまま名前だけ明示する。
        static let numericCounterCompound = 360
        // 算用数字+助数詞(2本/第1回)。漢数字複合(360)より上・辞書(1200)より下=にほんは日本が
        // 勝つが 2本 も候補に出し、漢数字 二本 より前に置く(ユーザ方針: 算用優先)。
        static let numericArabicCompound = 400
        // 収穫底値(word_cost>=10000)の辞書丸ごとエントリ。Sudachi のレア名前・表記ゆれ
        // 収穫がほぼ全てで、高頻度語の合成(夏+は/水+は 等)より下に置く。ただし bfs 合成
        // (1040)の直下に留め、深いジャンク合成(侑瞳か 等の名前+かな断片)よりは上に
        // 残す(ゆずか の 柚佳 等、名前入力の受け皿として選択可能な位置を保つ)。
        static let harvestTierDictionary = 1030
        static let harvestTierWordCostFloor = 10000
        // 収穫帯から外す語LM unigram の上限(3420)。副作用 6024。7500 では件数が倍(約 1.6 万)になり人名が増える
        static let harvestTierLMAttestedMaxUnigramCost = 7000
        // 完全一致専用候補(踊り字 等)。辞書語より下位に置き、末尾寄りに出す。
        static let exactReadingOnly = 300
        // 完全一致専用候補のうち記号だけのもの(ほし→★、しかく→■)。かな接尾の合成(bfsPostfix 1040)の上に置く。
        // 300 では ほし の 補し/帆し/歩偲 のような合成と収穫帯の名前が 24 件の枠を埋め、★/☆ が枠の外に出ていた(Mac 版で見つかった。ユーザ指定 2026-12-14)。
        // 合成の 1 位より 1 点上では、並び順で 1 点ずつ下がる記号が合成と交互になった(やじるし の →、←、弥次るし、↑)ので、表の 1 行(最大 6 個)が収まる幅を空ける
        static let exactReadingSymbol = bfsPostfix + 10
        // 候補の続き(辞書を作る段の上限を超えた分。overflowCandidates)。どの帯よりも下(受け身にならないサ変+される の 250 より下)
        static let overflowDictionary = 200
        // 外来語のカタカナ保護(辞書コスト基準)。SudachiDict のカタカナ強調収穫は元の語と
        // 同一コストで入る(ウマイ=旨い5415/シテ=仕手4212/バカリ=秤5401/イヤ=嫌3673)一方、
        // 実在の外来語はその読みの主語彙として明確に安い(デマ2137 ≪ 手間9327)。同読みの
        // 非カタカナ候補の最安より この幅以上安いカタカナは外来語とみなし、強調抑止から外す。
        // LM unigram 基準の保護(同音の漢字が安いと外来語でも落ちる。手間6037 < デマ6955)を
        // 補う二段目の判定(2485)。
        static let loanwordKatakanaWordCostGap = 2500
    }

    // candidates() のステージ間で共有する読み・辞書・直接候補のスナップショット。
    struct CandidateGenerationContext {
        let reading: String
        let limit: Int
        let mode: KanaKanjiCandidateSourceMode
        let ajoutVocabulary: [String: [String]]
        let learnedDictionary: [String: [String]]
        let initialAjoutVocabulary: [String: [String]]
        let learningScoresForReading: [String: Int]
        let suppressedCandidatesByReading: [String: Set<String>]
        // 活用の逆引きに使う抑制集合(名詞だけの抑制を除く。3700)
        let suppressedCandidatesByReadingForDeinflection: [String: Set<String>]
        let systemCandidates: [String]
        let userCandidates: [String]
        let userCandidateSet: Set<String>
        let learnedCandidates: [String]
        let hasDirectCandidates: Bool
    }

    public func candidates(
        for reading: String,
        limit: Int,
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        generatedCandidates(for: reading, limit: limit, systemCandidateMode: systemCandidateMode, overflowInjection: nil)
    }

    // 短い読み(3 かな以下)の候補の続き(4099、ユーザ指定)。辞書を作る段は 1 つの読みの候補を 24 件(1 字の読みは 21 件)に絞っていて、
    // こう の 抗、かん の 艦/館 など、接頭辞・接尾辞で使う字が候補に出なかった。絞られた分を別の表(dictionary_overflow)に残し、
    // 読み全体がその読みのときにだけ、今までの候補の後ろへ足す。
    // candidates() の結果・キャッシュ・語幹の合成・文の変換の部品には入れない(まれな字が文に割り込まないように)。
    // 抑制語彙・旧字体・かなで書く言葉・書きかえ・送り仮名などの設定は、同じ段を通して掛ける(続きを足した状態でもう 1 回生成し、
    // 足した語のうち残ったものだけを返す)。続きがある読みは約 940 なので、ほとんどの読みは辞書を 1 回引くだけで空を返す
    public static let overflowMaximumReadingLength = 3
    // 続きを通すときの生成の上限(今までの候補が多い読みでも、点の低い続きが切られないように)
    static let overflowGenerationLimit = 512
    // 続きのキャッシュの鍵(candidates() の鍵と重ならない上限の値にする)
    static let overflowCacheLimitMarker = -1

    public func overflowCandidates(
        for reading: String,
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

        // 数字で始まる読み(3こ)は助数詞の文脈なので足さない
        guard !normalizedReading.isEmpty,
            normalizedReading.count <= Self.overflowMaximumReadingLength,
            normalizedReading == reading else {
            return []
        }

        let cacheKey = CandidateCacheKey(
            reading: normalizedReading,
            limit: Self.overflowCacheLimitMarker,
            modeRawValue: systemCandidateMode.rawValue,
            hasDigitPrefix: false
        )
        if let cached = withStateLock({ candidateCache[cacheKey] }) {
            return cached
        }

        let raw = store.overflowSystemCandidates(for: normalizedReading, mode: systemCandidateMode)
        guard !raw.isEmpty else {
            return []
        }
        let injection = harvestFilteredSystemSurfaces(raw, reading: normalizedReading)
        guard !injection.isEmpty else {
            return []
        }

        #if DEBUG
        // 2 回めの生成は診断の点数の記録を上書きするので、1 回め(candidates())の記録を戻す
        let savedTrace = withStateLock { scoreTraceByReadingForDiagnostics[normalizedReading] }
        #endif
        let tail = generatedCandidates(
            for: normalizedReading,
            limit: Self.overflowGenerationLimit,
            systemCandidateMode: systemCandidateMode,
            overflowInjection: injection
        )
        #if DEBUG
        withStateLock { scoreTraceByReadingForDiagnostics[normalizedReading] = savedTrace }
        #endif

        withStateLock {
            if candidateCache[cacheKey] == nil {
                candidateCacheOrder.append(cacheKey)
            }
            candidateCache[cacheKey] = tail
            while candidateCacheOrder.count > candidateCacheLimit {
                let removedKey = candidateCacheOrder.removeFirst()
                candidateCache.removeValue(forKey: removedKey)
            }
        }
        return tail
    }

    // overflowInjection が nil でなければ、その語(候補の続き)を点のいちばん低い帯に足して全部の段を通し、
    // 足した語のうち最後まで残ったものだけを返す(キャッシュには触らない)。overflowCandidates からだけ使う
    func generatedCandidates(
        for reading: String,
        limit: Int,
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        overflowInjection: [String]?
    ) -> [String] {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

        guard !normalizedReading.isEmpty,
                limit > 0 else {
            return []
        }

        let hasDigitPrefix = reading.first.map {
            ("0"..."9").contains(String($0)) || ("０"..."９").contains(String($0))
        } ?? false
        // 数字の並びの最後の桁(13ばい なら 3)。助数詞の連濁は 1 の位で決まる
        let digitPrefixTail = hasDigitPrefix ? reading.prefix(while: { Self.isCounterBoostDigit($0) }).last : nil
        let cacheKey = CandidateCacheKey(
            reading: normalizedReading,
            limit: limit,
            modeRawValue: systemCandidateMode.rawValue,
            hasDigitPrefix: hasDigitPrefix,
            digitPrefixTail: digitPrefixTail
        )

        if overflowInjection == nil, let cachedCandidates = withStateLock({ candidateCache[cacheKey] }) {
            return cachedCandidates
        }

        // 最初の probe は基準点(差分 0)。これが無いと DB オープン+辞書引きが未計測になる(3032)
        let context = makeGenerationContext(
            reading: normalizedReading,
            limit: limit,
            mode: systemCandidateMode
        )

        var scores: [String: Int] = [:]
        collectDirectCandidates(context, into: &scores)
        var numeralStyleArrangement = NumeralStyleArrangement(pairs: [], style: .arabicFirst)
        let inflectionDerivedCandidates = collectDerivedCandidates(context, into: &scores, numeralStyleArrangement: &numeralStyleArrangement)
        supplyLongVowelKanaIfMissing(context, into: &scores)
        applyRankingAdjustments(
            context,
            inflectionDerivedCandidates: inflectionDerivedCandidates,
            to: &scores
        )
        // 候補の続き(overflowCandidates)。ほかの経路でもう点が付いている語は足さない(今までの候補の側に出ている)。
        // 並べ替えの補正の後・抑制の段の前に足すので、並びは辞書の順のまま、設定の抑制だけが掛かる
        var injectedOverflow: Set<String> = []
        if let overflowInjection {
            let fresh = overflowInjection.filter { scores[$0] == nil }
            addCandidates(fresh, baseScore: CandidateScore.overflowDictionary, to: &scores)
            injectedOverflow = Set(fresh)
        }
        inflectionDerivedCandidatesForScriptVariant = Set(inflectionDerivedCandidates)
        // 形容詞+し(高い+し)も活用の形と同じく交ぜ書きの抑制から外す(4245)。高いし は 高石 の 石 をかなにした交ぜ書きに見えて
        // 落ちていた(たかいし の候補に 高いし が無かった。ユーザ指定)
        if reading.hasSuffix("し"), reading.count >= 3 {
            let stemReading = String(reading.dropLast())
            for (surface, inflectionClass) in inflectionMetadata(for: stemReading).classMap
            where inflectionClass == InflectionClass.adjectiveI && scores[surface + "し"] != nil {
                inflectionDerivedCandidatesForScriptVariant.insert(surface + "し")
            }
        }
        applySuppressionsAndDecorativeFilter(context, to: &scores)
        inflectionDerivedCandidatesForScriptVariant = []

        var finalCandidates = finalizeSortedCandidates(context, scores: scores)
        #if DEBUG
        // 実機だけで並びが違うときの切り分け(4052、おかいどくひん): 後段ごとの先頭 2 つを診断の点数の記録に足す
        var stageTrace: [String] = []
        func markStage(_ name: String) {
            stageTrace.append("\(name):" + finalCandidates.prefix(2).joined(separator: ","))
        }
        markStage("並べ")
        #endif
        // その読みでは意味をなさない候補を単文節でも外す(じゅくごくん の 熟語くん: 敬称の合成。3890)
        for rule in Self.contextCuedDroppedSurfaces where normalizedReading.contains(rule.cue) {
            finalCandidates.removeAll { $0.contains(rule.surface) }
        }
        finalCandidates = Self.rareTonaruVerbLast(reading: normalizedReading, candidates: finalCandidates)
        // 星座の標準和名(さそり座)を先頭へ(2897、実機報告 さそりざ→蠍座)。Sudachi の別表記(蠍座 wc 3703)は辞書点 1200、
        // 標準名(18554)は収穫底値点 1030 で負け、normalise モードでは正規化形(魚座)の並び替えにも押される。
        // 点数でなく最終列で動かす(連文節側の標準名供給と対)。学習・追加語彙がある読みは触らない
        if context.userCandidates.isEmpty, context.learnedCandidates.isEmpty,
            let standard = Self.multiClauseConstellationStandardSurfacesByReading[normalizedReading],
            scores[standard] != nil, finalCandidates.first != standard {
            if let index = finalCandidates.firstIndex(of: standard) {
                finalCandidates.remove(at: index)
            } else if finalCandidates.count >= limit {
                // limit で切られて列に無い(surface モードの さそり座 は 蠍座/サソリ座/かな の後)。末尾を落として先頭へ
                finalCandidates.removeLast()
            }
            finalCandidates.insert(standard, at: 0)
        }
        // 語+助詞 1 字の読みで、助詞を名前の字に吸った語(こと+の→古藤野、くに+が→国賀、やま+は→ヤマハ)が先頭なら、語の先頭+助詞 を先頭にする
        // (定数コメント参照。4024、助詞での入れ替わりの洗い出し)
        if !hasDigitPrefix, context.userCandidates.isEmpty, context.learnedCandidates.isEmpty,
            let lead = particleAbsorbedNameLead(reading: normalizedReading, current: finalCandidates, mode: context.mode) {
            finalCandidates.removeAll { $0 == lead }
            finalCandidates.insert(lead, at: 0)
            finalCandidates = Array(finalCandidates.prefix(limit))
        }
        // 語+助詞 1 字の読みで、先頭を 語だけの先頭+助詞 にそろえる(表の語だけ。定数コメント参照。4027、助詞での入れ替わりの確認表)
        if !hasDigitPrefix, context.userCandidates.isEmpty, context.learnedCandidates.isEmpty,
            let lead = particleFollowingSingleTopLead(reading: normalizedReading, mode: context.mode), finalCandidates.first != lead {
            finalCandidates.removeAll { $0 == lead }
            finalCandidates.insert(lead, at: 0)
            finalCandidates = Array(finalCandidates.prefix(limit))
        }
        // 表の語+助詞 1 字は、2 番め以降も 語だけの seed の順+助詞(かいは: 会は/貝は/櫂は/下位は/…、会派/海波 はその後ろ。4031)
        if !hasDigitPrefix, context.userCandidates.isEmpty, context.learnedCandidates.isEmpty {
            finalCandidates = Array(Self.particleFormsInSeedOrder(reading: normalizedReading, candidates: finalCandidates).prefix(limit))
        }
        // 上一段の裸の連用形(とじ→閉じ/あび→浴び/しんじ→信じ/おうじ→応じ。定数コメント参照。4017)。単文節の最終段で足すだけ。
        // 学習・追加語彙がある読みでも足す(先頭に並ぶ学習・追加語彙の後ろへ)。以前は足さず、とじ で 徒爾/刀自 などを確定した後は
        // 閉じ が候補から消えた(Mac 版で見つかった。ユーザ報告 2026-12-04)
        if !hasDigitPrefix {
            let suppressed = context.suppressedCandidatesByReading[normalizedReading] ?? []
            // 五段(のぞき→除き/はぶき→省き。4137)は上一段の後ろに続けて、最もよく使う 1 語を見る
            let ichidanStems = upperIchidanBareContinuatives(for: normalizedReading)
            let godanForms = godanBareContinuatives(for: normalizedReading)
            let stems = ichidanStems.first(where: { !suppressed.contains($0) }) != nil ? ichidanStems : godanForms
            // 最もよく使う動詞の連用形がもう出ていれば足さない(落ち/感じ/過ぎ)。綴じ は出ていても 閉じ が無ければ足す(とじ)
            if let stem = stems.first(where: { !suppressed.contains($0) }), !finalCandidates.contains(stem) {
                let pinned = Set(context.userCandidates).union(context.learnedCandidates)
                let pinnedLeadCount = pinned.isEmpty ? 0 : finalCandidates.prefix { pinned.contains($0) }.count
                let insertion = pinned.isEmpty
                    ? min(Self.upperIchidanBareContinuativeInsertionIndex, finalCandidates.count)
                    : pinnedLeadCount
                finalCandidates.insert(stem, at: insertion)
                finalCandidates = Array(finalCandidates.prefix(limit))
            }
        }
        // 1 字の読みの単独の並び(ユーザ指定 3999、KanaKanjiSeedDictionary.singleKanaOrder)。最後の段で並べ替えるだけにして、
        // 派生形や連文節には効かせない。表の語は辞書の候補に無くても足し、抑制した語は足さない。
        // 学習・追加語彙がある読みでは、学習・追加語彙(点数の順)を先頭に、その後ろに表の並びを置く。以前は表ごと効かせず、き で 紀 を学習すると
        // 表で足していた 器 が消え、先頭が かなの き になった(Mac 版で見つかった。ユーザ指定 2026-12-04)
        if !hasDigitPrefix, let order = KanaKanjiSeedDictionary.singleKanaOrder[normalizedReading] {
            let suppressed = context.suppressedCandidatesByReading[normalizedReading] ?? []
            let pinned = Set(context.userCandidates).union(context.learnedCandidates)
            let pinnedLead = pinned.isEmpty ? [] : finalCandidates.filter { pinned.contains($0) }
            let lead = pinnedLead + order.filter { !suppressed.contains($0) && !pinnedLead.contains($0) }
            finalCandidates = Array((lead + finalCandidates.filter { !lead.contains($0) }).prefix(limit))
        }
        // て形のかなを漢字の後ろへ(定数コメント参照。なれている/なれてるんだけどねー。3748)
        if context.learnedCandidates.isEmpty, finalCandidates.first == normalizedReading,
            let entry = Self.teFormKanjiLeadStems.first(where: { normalizedReading.hasPrefix($0.kanaStem + "て") }) {
            let kanji = entry.kanjiStem + String(normalizedReading.dropFirst(entry.kanaStem.count))
            if let index = finalCandidates.firstIndex(of: kanji) {
                finalCandidates.remove(at: index)
                finalCandidates.insert(kanji, at: 0)
            }
        }
        // 数詞+助数詞の 2 つの形(1枚/一枚)は、辞書・seed の語でも X.14 の順と有無に揃える(生成した形は帯の点で並んでいる)。
        // め/目 の組(2日目/2日め)を隣り合わせる次の段より前に置く(後ろに置くと 2日目、二日目、2日め の順に割れる)。
        // 抑制した形を含む組は触らない(足し戻さない)。足して limit を超えたら末尾を落とす。
        // 前段のフィルター(装飾表記・旧字体)が落とした形を足し戻しうるが、数詞+助数詞の形で当たるのは『か』の字(1ヶ所/1カ月)だけで、
        // それは後ろの X.11 の段が設定どおりに除く(2026-11-27 に確かめた)。
        // 読みが数字で始まるとき(2いちまい)は掛けない(数字の後ろに 1枚 を足すと 21枚 になる。並びも今までどおり)。
        // このとき …だけ の設定でも、もう一方の形を除くことはしない(変更前と同じ)
        if !numeralStyleArrangement.pairs.isEmpty, !hasDigitPrefix {
            let suppressed = context.suppressedCandidatesByReading[normalizedReading] ?? []
            // 五万 の数+助数詞では、接頭の ご+万… は出さない(ごまんにん の先頭が ご万人 だった。4221)
            if normalizedReading.hasPrefix("ごまん") {
                finalCandidates.removeAll { $0.hasPrefix("ご万") }
            }
            finalCandidates = Self.numeralStyleOrdered(
                finalCandidates,
                pairs: numeralStyleArrangement.pairs.filter { !suppressed.contains($0.arabic) && !suppressed.contains($0.kanji) },
                style: numeralStyleArrangement.style,
                learned: Set(context.learnedCandidates)
            )
            if finalCandidates.count > limit {
                finalCandidates.removeLast(finalCandidates.count - limit)
            }
        }
        // め終わり読みの『め/目』選好(序数/形容詞語幹。設定に応じたペア整列・補生成・除去)。
        finalCandidates = applyMeSuffixPreferences(reading: normalizedReading, to: finalCandidates)
        #if DEBUG
        markStage("め")
        #endif
        finalCandidates = Self.applyFormalNounMeKana(
            to: finalCandidates, reading: normalizedReading, enabled: withStateLock { formalNounMeKanaCandidatesEnabled }
        )
        // 月名・日付の 2 つの形(四月/4月)は、seed の並び(しがつ は 四月 が seed 先頭)より X.14 の順を優先する(3804)
        if let day = Self.nativeWordDayComposition(for: normalizedReading) {
            let style = withStateLock { numeralStylePreference }
            let kanjiForm = "\(Self.kanjiNumeralString(day.value))\(day.unit)\(day.tail)"
            let arabicForm = "\(day.value)\(day.unit)\(day.tail)"
            let (first, second) = style.kanjiBeforeArabic ? (kanjiForm, arabicForm) : (arabicForm, kanjiForm)
            if let firstIndex = finalCandidates.firstIndex(of: first), let secondIndex = finalCandidates.firstIndex(of: second),
                secondIndex < firstIndex {
                finalCandidates.remove(at: firstIndex)
                finalCandidates.insert(first, at: secondIndex)
            }
        }
        // 助数詞+付属語(かい+しか 等)の合成をレア語合成(芥子か 等)より前へ(先頭候補の直後)。
        finalCandidates = Self.counterKanaTailPromotedCandidates(finalCandidates, reading: normalizedReading)
        // 合成中の読みが数字接頭(4まんえん 等。normalizedReading は数字を落とすため元の reading で
        // 判定)なら、確定済み数字直後と同じ助数詞ブーストを適用して 万円/本 等を先頭へ。
        if hasDigitPrefix, let digit = digitPrefixTail {
            finalCandidates = Self.digitContextCounterBoostedCandidates(
                finalCandidates,
                reading: normalizedReading,
                precedingCharacter: digit,
                suppressedCandidates: context.suppressedCandidatesByReading[normalizedReading] ?? [],
                isCommonWord: { [self] in isCommonWordForCounterBlock($0) }
            )
        }
        // 助数詞「か」の表記(1か所/数か月/何か国)を設定順に並べ、出さない表記を外す(2816)
        finalCandidates = applyKaCounterVariantPreference(reading: normalizedReading, to: finalCandidates)
        // 可能動詞の辞書順を五段の並びに揃える(のみほせる: 飲乾せる→…→飲み干せる を 飲み干せる 先頭に。2820)
        finalCandidates = potentialVerbBaseCandidatesAlignedToConsonantStem(finalCandidates, reading: normalizedReading)
        // 送り仮名の許容形(終る/届)を設定に従って並べ替え・除去(2820)
        finalCandidates = applyInflectionalKanaVariantPreference(reading: normalizedReading, to: finalCandidates)
        #if DEBUG
        markStage("送り")
        #endif
        // カタカナだけ/ラテン文字だけの先頭には、もう一方の文字の候補を 2 番目に(ユーザ指定 3677: Ice/アイス、Kona/コナ)
        finalCandidates = Self.scriptCounterpartSecond(finalCandidates)
        #if DEBUG
        markStage("文字")
        #endif
        // 同音の漢字による書きかえの組(聯想/連想)は、両方を出す設定のとき隣り合わせに並べる(間の語を割り込ませない。3644)
        // X.10 の組(臆測/憶測)はその設定で(3570)
        let (kanjiRewrite, lateStandardized) = withStateLock { (kanjiRewritePreference, lateStandardizedRewritePreference) }
        if kanjiRewrite != nil || lateStandardized != nil {
            finalCandidates = Self.kanjiRewritePairsAdjacent(
                finalCandidates,
                preference: kanjiRewrite,
                lateStandardized: lateStandardized,
                everydayException: withStateLock { kanjiRewriteEverydayException }
            )
        }
        // ワイン用語優先(デバッグ版専用。3805)。ほかの並べ替え(送り仮名・書きかえ・可能動詞)の後、最後に掛ける
        #if DEBUG
        if withStateLock({ wineTermPriorityEnabled }) {
            finalCandidates = WineTermPriority.ordered(reading: normalizedReading, candidates: finalCandidates, isSuruNoun: { self.store.isSuruNoun(reading: $0, candidate: $1) })
        }
        #endif
        // ワインの語はカタカナの形を先に(単独・助詞つき・文の中で揃える。ユーザ指定 3846)
        finalCandidates = WineScriptOrdering.katakanaFirst(reading: normalizedReading, candidates: finalCandidates)
        #if DEBUG
        markStage("ワイン")
        #endif
        // 読みそのままのかなを末尾に置く読み(よぶんだよね。連文節の側と揃える。3850)
        finalCandidates = Self.kanaLastOrdered(reading: normalizedReading, candidates: finalCandidates)
        // 文の頭の表記の並びを決めた読み(はしのほうがいいね。連文節の側と揃える。3855)
        finalCandidates = Self.leadingSurfaceOrdered(reading: normalizedReading, candidates: finalCandidates)
        finalCandidates = reduplicatedMimeticSuruOrdered(reading: normalizedReading, candidates: finalCandidates)
        finalCandidates = Self.countBeforeOrdered(reading: normalizedReading, candidates: finalCandidates)
        // 副詞の あえて と 会えて の取り違え(うちではあえて。連文節の側と揃える。4248)
        finalCandidates = Self.adverbAeteOrdered(reading: normalizedReading, candidates: finalCandidates)
        // 好き過ぎて、好きすぎて の順(連文節の側と揃える。4250)
        finalCandidates = Self.sukiSugiOrdered(reading: normalizedReading, candidates: finalCandidates)
        // 数+単位(3度ぶり/1年め。連文節の側と揃える。4251)
        if !hasDigitPrefix {
            finalCandidates = countedUnitNumeralOrdered(reading: normalizedReading, candidates: finalCandidates, limit: limit)
        }
        // 名字+家(山岡家/田中家。連文節の側と揃える。4253)
        if !hasDigitPrefix {
            finalCandidates = familyHouseOrdered(reading: normalizedReading, candidates: finalCandidates)
        }
        // 〜もの の読みは、辞書に 1 語である 〜者 を 語+かなの もの より先に(人気者。連文節の側と揃える。4247)
        finalCandidates = personNounOverKanaMonoTop(reading: normalizedReading, candidates: finalCandidates)
        // て形の後ろの ほしい はかなが先(してほしい。連文節の側と揃える。3859)
        finalCandidates = Self.teHoshiiKanaFirstOrdered(finalCandidates)
        // になっ〜 は かな(に+なる)が先(になっています。4059)
        finalCandidates = Self.niNatteKanaFirstOrdered(reading: normalizedReading, candidates: finalCandidates)
        // 候補の後ろのほうに足す語(旧国名・州・藩の名前。references/provinces-fiefs.plist。3860、3861)。読み全体が表の読みのときだけ 3 番めに足す。
        // 1 語として登録すると ほかの文を奪う(高梁藩 → 高橋班長 が 高梁藩長)ので、読み全体が合うときだけ候補に出す(辞書にほかの語が無い読みでは連文節の側で先頭になる。3862)
        finalCandidates = TrailingCandidateTable.inserted(reading: normalizedReading, candidates: finalCandidates)
        // 日常語と同じ読みの専門語(裄=ゆき、袷=あわせ、袘=ふき)は、読み全体が合うときだけ決めた番めへ動かす(references/kimono.plist の
        // position のある行。3874、ユーザ指定)。先頭は変えない
        finalCandidates = TrailingCandidateTable.promoted(reading: normalizedReading, candidates: finalCandidates)
        // ナカグロでつなぐカタカナ言葉(X.15。連文節の側と揃える。4229)
        finalCandidates = katakanaMiddleDotOrdered(reading: normalizedReading, candidates: finalCandidates)
        // 使う人が選んだ表記は、どの表・設定の並びよりも先(4259、ユーザ指定。連文節の側と揃える)
        if !hasDigitPrefix {
            finalCandidates = chosenSurfacesLeading(reading: normalizedReading, candidates: finalCandidates, keepsChosenTop: true)
        }
        #if DEBUG
        markStage("末尾")
        #endif

        if overflowInjection != nil {
            return finalCandidates.filter { injectedOverflow.contains($0) }
        }

        if !finalCandidates.isEmpty {
            withStateLock {
                if candidateCache[cacheKey] == nil {
                    candidateCacheOrder.append(cacheKey)
                }

                candidateCache[cacheKey] = finalCandidates

                while candidateCacheOrder.count > candidateCacheLimit {
                    let removedKey = candidateCacheOrder.removeFirst()
                    candidateCache.removeValue(forKey: removedKey)
                }
            }
        }

        #if DEBUG
        markStage("最後")
        let stageText = stageTrace.joined(separator: " ")
        withStateLock {
            if let current = scoreTraceByReadingForDiagnostics[context.reading] {
                scoreTraceByReadingForDiagnostics[context.reading] = current + " 段[" + stageText + "]"
            }
        }
        #endif
        return finalCandidates
    }

    // ステージ0: 辞書スナップショットと直接候補(辞書/追加語彙/学習語彙)の収集。
    private func makeGenerationContext(
        reading: String,
        limit: Int,
        mode: KanaKanjiCandidateSourceMode
    ) -> CandidateGenerationContext {
        let manualAjoutVocabulary = store.ajoutVocabulary()
        let learnedDictionary = store.learnedDictionary()
        let initialAjoutVocabulary = store.initialAjoutVocabulary()

        let systemCandidates = systemCandidates(for: reading, mode: mode)
        let userCandidates = uniqueCandidates(
            from: (manualAjoutVocabulary[reading] ?? [])
                + (initialAjoutVocabulary[reading] ?? [])
        )
        let userCandidateSet = Set(userCandidates)
        let learnedCandidates = uniqueCandidates(
            from: (learnedDictionary[reading] ?? []).filter {
                !userCandidateSet.contains($0)
            }
        )

        return CandidateGenerationContext(
            reading: reading,
            limit: limit,
            mode: mode,
            ajoutVocabulary: manualAjoutVocabulary,
            learnedDictionary: learnedDictionary,
            initialAjoutVocabulary: initialAjoutVocabulary,
            learningScoresForReading: store.learningScores(for: reading),
            suppressedCandidatesByReading: store.suppressedCandidatesByReading(),
            suppressedCandidatesByReadingForDeinflection: store.suppressedCandidatesByReadingForDeinflection(),
            systemCandidates: systemCandidates,
            userCandidates: userCandidates,
            userCandidateSet: userCandidateSet,
            learnedCandidates: learnedCandidates,
            // 学習語彙は数えない。学習は並びを変えるだけで、〜め の補い(2回目/二階目)を止めない
            // (以前は数えていて、にかいめ で 2回目 を確定すると 二階目 が消えた。ユーザ指定 2026-12-04)
            hasDirectCandidates: !systemCandidates.isEmpty
                || !userCandidates.isEmpty
        )
    }

    // ステージ1: 直接候補(辞書/追加語彙/学習語彙)を基礎点で登録する。
    private func collectDirectCandidates(
        _ context: CandidateGenerationContext,
        into scores: inout [String: Int]
    ) {
        // 収穫底値(wc>=10000)の丸ごとエントリはレア名前・表記ゆれ収穫がほとんどで、
        // 放置すると 夏羽/捺葉…(なつは)のような名前群が 夏+は の合成より先に並ぶ
        // (なつは/みずは/からだが 型)。合成チャネルより下の帯へ一般降格する。
        // 読みに正規の語(wc<10000)しか無い通常ケースや、全候補が収穫底値の読み
        // (相対順維持)は無影響。
        let wordCosts = store.wordCosts(for: context.reading)
        // seed 掲載語は人手の選別済みなので降格しない(柚香 等、wc が収穫底値でも
        // 正規の代表候補として seed に載せた語を守る)。
        let seedExempt = Set(KanaKanjiSeedDictionary.seed[context.reading] ?? [])
        // 補助語彙の昇格判定(定数コメント参照)。同読みに語LM実在の一般語があれば昇格しない。
        let supplementalCandidates = Set(
            store.loadSupplementalSystemDictionary().candidates(for: context.reading)
        )
        let promotesSupplemental: Bool = {
            guard !supplementalCandidates.isEmpty else {
                return false
            }
            let others = context.systemCandidates.filter { !supplementalCandidates.contains($0) }
            guard !others.isEmpty else {
                return true
            }
            return store.wordLMUnigramCosts(for: others).isEmpty
        }()
        var normalSystemCandidates: [String] = []
        var harvestTierCandidates: [String] = []
        var supplementalSystemCandidates: [String] = []
        var unpromotedSupplementalCandidates: [String] = []
        // 語コストが収穫帯でも、語LMに普通の頻度で載る複合語は収穫帯に落とさない(3420)。Sudachi は分けられる複合語
        // (副作用/国会議員/電子レンジ)に高い語コストを付けるので、副作用 が 福+さよう 等の合成の下の 20 番目だった。
        // 表層 unigram は別の読みの頻度も数える(西=にし、小石=こいし)ので、2 字以上で、この読みがその表層の
        // いちばん安い読みのときだけ(該当は辞書全体で約 5,200 語、ほぼ全部が一般の複合語)
        let lmAttestedHarvestExempt: Set<String> = {
            // かな・カタカナの収穫(ちば/シゲル)は対象外(読みのエコーで、語LMの頻度は別の用法のもの)
            let targets = context.systemCandidates.filter {
                $0.count >= 2 && containsKanji($0) && (wordCosts[$0] ?? 0) >= CandidateScore.harvestTierWordCostFloor
            }
            guard !targets.isEmpty else {
                return []
            }
            let unigrams = store.wordLMUnigramCosts(for: targets)
            let attested = targets.filter { (unigrams[$0] ?? Int.max) < CandidateScore.harvestTierLMAttestedMaxUnigramCost }
            guard !attested.isEmpty else {
                return []
            }
            let minCosts = store.candidateMinWordCosts(for: attested)
            return Set(attested.filter { candidate in
                guard let cost = wordCosts[candidate], let minCost = minCosts[candidate] else {
                    return false
                }
                return cost <= minCost
            })
        }()
        // 上限で落ちていて辞書へ戻した名詞(恒星/校歌/管。4101)は、今までの語・seed・補助語彙の後ろの帯に置く
        // (こう の指定の並び …耕/交/科 の 科(補助語彙 1125)の前に 項 が入った)。合成(1040〜1100)よりは前
        let restoredNouns = store.restoredNouns(for: context.reading)
        var restoredNounCandidates: [String] = []
        for candidate in context.systemCandidates {
            if promotesSupplemental, supplementalCandidates.contains(candidate) {
                supplementalSystemCandidates.append(candidate)
            } else if restoredNouns.contains(candidate), !seedExempt.contains(candidate) {
                restoredNounCandidates.append(candidate)
            } else if let cost = wordCosts[candidate],
                cost >= CandidateScore.harvestTierWordCostFloor,
                !seedExempt.contains(candidate),
                !lmAttestedHarvestExempt.contains(candidate) {
                // 押し上げない補助語彙は、収穫帯(1030、合成より下)に落とさず合成より前に出す(3326、ユーザ指定)。
                // たまや で ryukyu の 玉家(語コストが収穫帯)が 玉や/多摩や の後ろの 13 番目だった。
                // 語コストが普通の帯の補助語彙(海葱/器官 等)は従来どおり普通の語として並べる(全網で 11 件の順位が動いた)
                if supplementalCandidates.contains(candidate) {
                    unpromotedSupplementalCandidates.append(candidate)
                } else {
                    harvestTierCandidates.append(candidate)
                }
            } else {
                normalSystemCandidates.append(candidate)
            }
        }
        addCandidates(
            supplementalSystemCandidates,
            baseScore: CandidateScore.supplementalVocabulary,
            to: &scores
        )
        addCandidates(normalSystemCandidates, baseScore: CandidateScore.systemDictionary, to: &scores)
        addCandidates(unpromotedSupplementalCandidates, baseScore: CandidateScore.unpromotedSupplementalVocabulary, to: &scores)
        addCandidates(harvestTierCandidates, baseScore: CandidateScore.harvestTierDictionary, to: &scores)
        addCandidates(restoredNounCandidates, baseScore: CandidateScore.restoredNounDictionary, to: &scores)
        addCandidates(context.userCandidates, baseScore: CandidateScore.ajoutVocabulary, to: &scores)
        addCandidates(context.learnedCandidates, baseScore: CandidateScore.learnedDictionary, to: &scores)
        // 完全一致専用候補(踊り字 等)。入力全体がこの読みと一致した単文節でのみ供給する。
        // systemCandidates には入れていないので、語幹合成・連文節には現れない。
        if let exactOnly = KanaKanjiSeedDictionary.exactReadingOnlySeed[context.reading] {
            let symbols = exactOnly.filter(Self.isSymbolOnlyExactReadingCandidate)
            addCandidates(exactOnly.filter { !symbols.contains($0) }, baseScore: CandidateScore.exactReadingOnly, to: &scores)
            addCandidates(symbols, baseScore: CandidateScore.exactReadingSymbol, to: &scores)
        }
        // 部首名の完全一致(くさかんむり→艹 等)は字形を末尾供給する(2565)。
        // 名前は bushu.plist 由来(2字以上のみ。の/に 等の1字名は一般語と衝突するため対象外)
        if let radicalForms = KanjiRadicalCatalog.formsByKanaName[context.reading] {
            addCandidates(radicalForms, baseScore: CandidateScore.exactReadingOnly, to: &scores)
        }
    }

    // 末尾を長音で引き伸ばした形(なるほどー)は辞書に無く、単文節では候補が1件も
    // 作れない。keepKana(末尾長音の剥がし)が根拠を認める読みに限り、かな全長を
    // 供給する。keepKana は既にあるかな候補を維持するだけで供給はしないため(2564)。
    // 派生の段の後に置き、かな全長がまだ無いときだけ足す。以前は直接の段で無条件に足しており、合成(postfix)でも
    // かな全長ができる読みでは点が重なって、なれているんだけどねー が 慣れているんだけどねー より前だった
    // (けど の根拠は「維持」で昇格ではない。3747、ユーザ報告)
    private func supplyLongVowelKanaIfMissing(_ context: CandidateGenerationContext, into scores: inout [String: Int]) {
        guard context.reading.hasSuffix("ー"),
            scores[context.reading] == nil,
            shouldKeepKanaIdentityLeading(for: context.reading) else {
            return
        }
        addCandidates([context.reading], baseScore: CandidateScore.supplementalVocabulary, to: &scores)
    }

    // ステージ2: 派生候補(活用/ガル形/丁寧接頭辞/序数/数値/名詞接辞/postfix)を登録する。
    // 戻り値は活用派生の集合(ランキング補正で正規活用形を優遇するために使う)。
    // numeralStyleArrangement には数詞+助数詞の組(1枚/一枚)と、この段で読んだ X.14 の設定を返す
    // (整形の段で並べ替えに使う。生成を 2 度走らせず、設定も読み直さない)
    private func collectDerivedCandidates(
        _ context: CandidateGenerationContext,
        into scores: inout [String: Int],
        numeralStyleArrangement: inout NumeralStyleArrangement
    ) -> [String] {
        let reading = context.reading
        let limit = context.limit

        let inflectionDerivedCandidates = inflectionCandidates(
            for: reading,
            ajoutVocabulary: context.ajoutVocabulary,
            initialAjoutVocabulary: context.initialAjoutVocabulary,
            systemCandidateMode: context.mode,
            limit: limit * 3
        )
        addCandidates(inflectionDerivedCandidates, baseScore: CandidateScore.inflection, to: &scores)
        // 五段の裸の連用形(語幹 3 かな以上の複合動詞)は、かな接尾の合成(誘い+だし=bfsPostfix 1040)に負けて
        // 4 番手に沈む。基底の辞書順で最初の派生だけを合成の上へ(ユーザ報告 3250: さそいだし→誘い出し)。
        // 読みに辞書語(systemDictionary 1200 以上の直接候補)があるとき(ものがたり=物語)は触らない
        // (物語り が 物語 を抜くのを防ぐ)=供給欠落の穴埋めに限る
        if reading.count >= Self.consonantStemBareContinuativeMinimumStemLength + 1,
            let tail = reading.last,
            let rule = Self.consonantStemBareContinuativeRuleByTail[tail],
            context.systemCandidates.isEmpty {
            let bare = derivedCandidates(
                for: reading,
                rule: rule,
                ajoutVocabulary: context.ajoutVocabulary,
                initialAjoutVocabulary: context.initialAjoutVocabulary,
                systemCandidateMode: context.mode
            ).items
            if let first = bare.first(where: { scores[$0] != nil }) {
                scores[first, default: 0] += CandidateScore.consonantStemBareContinuativeCompoundBoost
            }
        }
        // 一段の語幹(辞書語が実質無い読み。3251): 湯で(X+で 合成 1260)とかな識別に負けて 茹で が 5 番手だった。
        // 語幹供給の条件(vowelStemContinuativeSuppliedForEmptyStem)を満たす読みだけ、漢字の派生の先頭に加点する
        if Self.vowelStemContinuativeSuppliedForEmptyStem(reading, wordCostsAreNegligible: { Self.wordCostsAreNegligible(store.wordCosts(for: reading)) }) {
            let stems = derivedCandidates(
                for: reading,
                rule: Self.vowelStemBareContinuativeRule,
                ajoutVocabulary: context.ajoutVocabulary,
                initialAjoutVocabulary: context.initialAjoutVocabulary,
                systemCandidateMode: context.mode
            ).items
            if let first = stems.first(where: { $0 != reading && scores[$0] != nil }) {
                scores[first, default: 0] += CandidateScore.vowelStemStemCompoundBoost
            }
        }
        // 関西方言の ている→とる 縮約(騙しとった)は標準形の複合(騙し取った)の後ろに(ユーザ報告 2887)。
        // 連文節側の multiClauseKansaiTeOruContractionPenalty と同じ判定
        for candidate in inflectionDerivedCandidates where Self.isKansaiTeOruContractionSurface(candidate) {
            scores[candidate, default: 0] -= CandidateScore.kansaiContractionDemotion
        }

        addCandidates(
            adjectiveGaruCandidates(
                for: reading,
                ajoutVocabulary: context.ajoutVocabulary,
                initialAjoutVocabulary: context.initialAjoutVocabulary,
                systemCandidateMode: context.mode,
                limit: limit * 3
            ),
            baseScore: CandidateScore.adjectiveGaru,
            to: &scores
        )

        addCandidates(
            politePrefixPassthroughCandidates(
                for: reading,
                ajoutVocabulary: context.ajoutVocabulary,
                initialAjoutVocabulary: context.initialAjoutVocabulary,
                systemCandidateMode: context.mode,
                limit: limit * 2
            ),
            baseScore: CandidateScore.politePrefix,
            to: &scores
        )

        addCandidates(
            ordinalMeFallbackCandidates(
                for: reading,
                hasDirectCandidates: context.hasDirectCandidates,
                ajoutVocabulary: context.ajoutVocabulary,
                initialAjoutVocabulary: context.initialAjoutVocabulary,
                systemCandidateMode: context.mode,
                limit: limit * 2
            ),
            baseScore: CandidateScore.ordinalMeFallback,
            to: &scores
        )

        let numericUnitFallback = numericUnitFallbackCandidates(
            for: reading,
            limit: limit * 2
        )
        addCandidates(numericUnitFallback, baseScore: CandidateScore.numericUnitFallback, to: &scores)

        // 数詞+助数詞の表記の設定(X.14。3702): アラビア数字/漢数字のどちらを先の帯(400)に置くか、片方だけにするか。
        // 生成は設定に関わらず両方とも走らせ、組(1枚/一枚)を整形の段の並べ替えに渡す(辞書・seed の 一枚/三人 にも設定を効かせる)。
        // 帯に足すのは設定で出す側だけ
        let numeralStyle = withStateLock { numeralStylePreference }
        let arabicBand = numeralStyle.kanjiBeforeArabic ? CandidateScore.numericCounterCompound : CandidateScore.numericArabicCompound
        let kanjiBand = numeralStyle.kanjiBeforeArabic ? CandidateScore.numericArabicCompound : CandidateScore.numericCounterCompound
        let generatedArabicNumericCompound = arabicNumericCompoundCandidates(for: reading)
        let arabicNumericCompound = numeralStyle.includesArabic ? generatedArabicNumericCompound : []
        addCandidates(arabicNumericCompound, baseScore: arabicBand, to: &scores)

        let generatedNumericCounterCompound = numericCounterCompoundCandidates(
            for: reading,
            ajoutVocabulary: context.ajoutVocabulary,
            initialAjoutVocabulary: context.initialAjoutVocabulary,
            systemCandidateMode: context.mode,
            limit: limit * 2
        )
        let numericCounterCompound = numeralStyle.includesKanji ? generatedNumericCounterCompound : []
        addCandidates(numericCounterCompound, baseScore: kanjiBand, to: &scores)
        // 漢語・和語数詞の漢数字表記(二枚/第二回/一桁)。辞書にも他の生成にも無いものだけ足す(3694)
        let generatedKanjiNumeralCompound = kanjiNumeralCompoundCandidates(for: reading)
        numeralStyleArrangement = NumeralStyleArrangement(
            pairs: Self.numeralStylePairs(
                arabic: generatedArabicNumericCompound,
                kanji: generatedKanjiNumeralCompound + generatedNumericCounterCompound
            ),
            style: numeralStyle
        )
        let kanjiNumeralCompound = numeralStyle.includesKanji
            ? generatedKanjiNumeralCompound.filter { scores[$0] == nil }
            : []
        // curated の数量語(misc の 二つ/2つ)が両方あるときは、生成と同じ帯を足して X.14 の順にする(3708)
        let curatedNumeric = Self.curatedNumeralStylePairs(context.userCandidates)
        if !curatedNumeric.isEmpty {
            let generated = Set(arabicNumericCompound + numericCounterCompound + kanjiNumeralCompound)
            for surface in curatedNumeric where !generated.contains(surface) {
                addCandidates([surface], baseScore: Self.startsWithArabicDigit(surface) ? arabicBand : kanjiBand, to: &scores)
            }
        }
        addCandidates(kanjiNumeralCompound, baseScore: kanjiBand, to: &scores)
        // 助数詞の無い数(にじゅうなな→二十七。定義コメント参照。4218)は辞書の語の帯に置く。数詞の帯(400)だと 二重+なな の合成(1040)の
        // 後ろになる。X.14 の設定に関わらず漢数字(二十/十五 と同じ)
        if let bareNumeral = Self.bareKanaNumeralKanji(for: reading) {
            addCandidates([bareNumeral], baseScore: CandidateScore.systemDictionary, to: &scores)
        }
        // 日付・日数の和語の読み(ふつか。3793): 漢数字の形(二日)は misc の登録語や辞書の語として高い点で入っているので、
        // 生成したアラビア数字の形(2日)をその点に揃え、X.14 の順の分(帯の差)だけ前後させる
        if numeralStyle.includesArabic, let day = Self.nativeWordDayComposition(for: reading) {
            let kanjiForm = "\(Self.kanjiNumeralString(day.value))\(day.unit)\(day.tail)"
            let arabicForm = "\(day.value)\(day.unit)\(day.tail)"
            if let kanjiScore = scores[kanjiForm], scores[arabicForm] != nil {
                scores[arabicForm] = kanjiScore + (arabicBand - kanjiBand)
            }
            // 目/間/前/後/以内 が続く形(3日以内/2日間)は生成の帯(400/360)のままだと、かな接尾の合成(密会+ない 1260)に負ける
            // (みっかいない が 密会ない、みっかいないに の 2 番めに 3日ないに。ユーザ報告 3802)。合成より上の点に置く
            if !day.tail.isEmpty {
                for (form, band) in [(arabicForm, arabicBand), (kanjiForm, kanjiBand)] {
                    if let score = scores[form] {
                        scores[form] = max(score, CandidateScore.nativeWordDayTailCompound + band)
                    }
                }
            }
            // かなが先頭の読み(いつか。seed の先頭がかな)では、日付の 2 つの形をかなのすぐ次へ(ユーザ指定 3794: 人名の いつか さんは
            // 滅多にいないので、人名 28 件の後ろでなく いつか、5日、五日、人名… の順に)
            if KanaKanjiSeedDictionary.seed[reading]?.first == reading, let kanaScore = scores[reading] {
                let ordered = numeralStyle.kanjiBeforeArabic ? [kanjiForm, arabicForm] : [arabicForm, kanjiForm]
                for (offset, form) in ordered.filter({ scores[$0] != nil }).enumerated() {
                    scores[form] = kanaScore - 1 - offset
                }
            }
        }

        // 月名+日付の和語(ごがついつか→5月5日/五月五日。3805)も、生成の帯のままでは合成に負けるので同じ点に置く
        if let monthDay = Self.monthNativeWordDayByReading[reading] {
            for (form, band) in [(monthDay.arabic, arabicBand), (monthDay.surface, kanjiBand)] {
                if let score = scores[form] {
                    scores[form] = max(score, CandidateScore.nativeWordDayTailCompound + band)
                }
            }
        }

        // 漢数字+ケ/ヶ の辞書語(二ケ所/五ケ所/六ヶ所/三ヶ日 等)は地名の収穫で、数詞複合(2か所)が
        // 作れる読みでは地名断片が rank 0 で先頭を取っていた(ユーザ指摘 2814)。生成した複合(2か所/二か所)
        // より後ろへ下げる。六ヶ所村/五ヶ所湾 のような完全な地名は読みが違うので無傷
        if !arabicNumericCompound.isEmpty || !kanjiNumeralCompound.isEmpty {
            let generated = Set(arabicNumericCompound + numericCounterCompound + kanjiNumeralCompound)
            for candidate in Array(scores.keys)
            where !generated.contains(candidate) && Self.isKanjiNumeralKePlaceNameFragment(candidate) {
                scores[candidate, default: 0] -= CandidateScore.kanjiNumeralKePlaceNameDemotion
            }
        }

        // 連濁・促音便形の助数詞(3ぼん/6ぽん/3びき)は数詞に付いたときにしか現れないため、
        // 数詞複合を辞書級へ引き上げる(さんぼん→三盆/山本 に負けていた)。
        applyVoicedCounterNumericCompoundBoost(
            for: reading,
            candidates: arabicNumericCompound + numericCounterCompound,
            to: &scores
        )

        // 数+助数詞(数問/数本)は先頭、何+助数詞(何問/何本)は少なくとも 2 番目に(3274 の一般則)。
        // 派生の点数(360)のままだと、辞書語(難問/南門)や断片の合成(数門)に負けて後ろに沈んでいた(ユーザ報告)
        applyInterrogativeCounterCompoundPlacement(
            for: reading,
            compounds: numericCounterCompound,
            to: &scores
        )

        applyNumericUnitFallbackPriorityBoost(
            for: reading,
            fallbackCandidates: numericUnitFallback,
            to: &scores
        )

        // 名詞+漢字接辞の合成は辞書に無い語の補完なので、既に登録済みの候補(辞書語 表化 rank4 等)には
        // 重ねない(2734)。addCandidates は経路ごとに加算するため、ひょうか で 表化(1196+986=2182)が
        // 評価(1200)を越えていた(候補数 limit≥8 で合成 表化 が届くとき。limit 3 のテストでは見えなかった)
        let affixCandidates = nounKanjiAffixCandidates(
            for: reading,
            ajoutVocabulary: context.ajoutVocabulary,
            initialAjoutVocabulary: context.initialAjoutVocabulary,
            systemCandidateMode: context.mode,
            limit: limit * 2
        )
        addCandidates(
            affixCandidates.filter { scores[$0] == nil },
            baseScore: CandidateScore.nounKanjiAffix,
            to: &scores
        )

        let quickPostfixCandidates = quickPostfixCandidatesUsingCachedStem(
            for: reading,
            limit: limit,
            systemCandidateMode: context.mode
        )

        // かな識別(読みそのもの)が辞書項目として登録済みなら postfix のかなエコーは重ねない(2731)。
        // addCandidates は経路ごとに加算するため、辞書にかな収穫項目がある読み(ひょうか rank5)は
        // エコー(ひょう+か)と合算されて 1195+1036=2231 となり 評価(1200)を常に押しのけていた。
        // 辞書に無い読み(ひとにでも/だよ/いかなくて/うまいのだ)は活用派生のかなエコーとの合算を含め従来どおり
        let postfixCandidates: [String]
        let postfixBaseScore: Int
        if !quickPostfixCandidates.isEmpty {
            postfixCandidates = quickPostfixCandidates
            postfixBaseScore = CandidateScore.quickPostfix
        } else {
            postfixCandidates = postfixPassthroughCandidates(
                for: reading,
                ajoutVocabulary: context.ajoutVocabulary,
                initialAjoutVocabulary: context.initialAjoutVocabulary,
                systemCandidateMode: context.mode,
                limit: limit * 3
            )
            postfixBaseScore = CandidateScore.bfsPostfix
        }
        // 否定の形(くわない/すわない/あらわない)は、活用で出たかなと かなの名詞+ない の合成(くわ+ない/すわ+ない/あらわ+ない)が
        // 同じ表層になって合算され(978+1039)、食わない(980)/吸わない/洗わない より上だった。活用で出ているときは重ねない(3965)。
        // う で終わる用言の否定(〜わない/〜わなかった)だけ。ほかの否定の形(いかない/やりたくない/やらない)はこの合算でかなが先頭に
        // なっていて、それが指定の並びなので変えない。基底の seed がかな先頭の用言も同じ理由で除く
        let isInflectedNegativeEcho = (reading.hasSuffix("わない") || reading.hasSuffix("わなかった"))
            && inflectionDerivedCandidates.contains(reading)
            && !negativeFormBaseHasKanaLeadingSeed(KanaTextNormalizer.normalizedReading(reading))
        let skipsKanaEcho = context.systemCandidates.contains(reading) || isInflectedNegativeEcho
        // 〜なきゃ/〜なくちゃ は、活用で出た表記に 名詞+さなきゃ の合成の点を重ねない(4269、ユーザ報告)。ころさなきゃ は かな(活用 979+
        // ころ+さなきゃ 1040)が先頭で 殺さなきゃ(980)が 5 番め、ださなきゃ は 堕さなきゃ(堕す の活用+堕+さなきゃ)が 出さなきゃ の前だった。
        // 基底の seed がかな先頭の用言(やらなきゃ/しなきゃ)は、この合算でかなが先頭になっているので変えない
        // でなきゃ/でなくちゃ は 断定の で+なきゃ(そうでなきゃ)の形でもあるので、かな先頭のまま(4018、ユーザ指定)
        let obligationTail = ["なきゃ", "なくちゃ"].first { reading.hasSuffix($0) }
        let skipsInflectedObligationEcho = obligationTail.map { tail in
            reading != "で" + tail
                && !negativeFormBaseHasKanaLeadingSeed(KanaTextNormalizer.normalizedReading(String(reading.dropLast(tail.count)) + "ない"))
        } ?? false
        var postfixToAdd = skipsKanaEcho ? postfixCandidates.filter { $0 != reading } : postfixCandidates
        if skipsInflectedObligationEcho {
            postfixToAdd = postfixToAdd.filter { !inflectionDerivedCandidates.contains($0) }
        }
        addCandidates(
            postfixToAdd,
            baseScore: postfixBaseScore,
            to: &scores
        )

        return inflectionDerivedCandidates
    }

    /// 完全一致専用候補が記号だけか(★、■、→、×、〃)。字・かな・数字を含むもの(々、ゝ、レアな名前)は含めない
    static func isSymbolOnlyExactReadingCandidate(_ candidate: String) -> Bool {
        !candidate.isEmpty && candidate.unicodeScalars.allSatisfy {
            !CharacterSet.letters.contains($0) && !CharacterSet.decimalDigits.contains($0)
        }
    }

    // ステージ3: ランキング補正(活用/学習/スクリプト種/単漢字seed)。
    private func applyRankingAdjustments(
        _ context: CandidateGenerationContext,
        inflectionDerivedCandidates: [String],
        to scores: inout [String: Int]
    ) {
        applyInflectionRankingHeuristics(
            for: context.reading,
            ajoutVocabulary: context.ajoutVocabulary,
            initialAjoutVocabulary: context.initialAjoutVocabulary,
            systemCandidateMode: context.mode,
            systemCandidates: context.systemCandidates,
            inflectionDerivedCandidates: Set(inflectionDerivedCandidates),
            to: &scores
        )
        applyLearning(context.learningScoresForReading, to: &scores)
        // 抑制語彙はステージ4で除去されるが、スクリプト種の比較グループ(LM首位化・
        // カタカナ保護)には抑制前のジャンク(市市 等)が混ざると誤判定するため先に除く。
        let suppressed = context.suppressedCandidatesByReading[context.reading] ?? []
        // LM 圧倒的最良の辞書候補を rank0 の上へ(一般機構 2545。ゲートは定数コメント参照)。
        // 追加語彙/学習語彙がある読みはユーザーの矯正済み(へいき→平気 等)なので触らない —
        // 昇格目標が rank0 の現スコア(curated 2400 込み)基準のため、ここで弾かないと
        // LM 優位の同音語(兵器)が curated を跨いで先頭化してしまう。
        if context.userCandidates.isEmpty, context.learnedCandidates.isEmpty {
            applyLMDominantDictCandidateBoost(
                for: context.reading,
                systemCandidates: suppressed.isEmpty
                    ? context.systemCandidates
                    : context.systemCandidates.filter { !suppressed.contains($0) },
                to: &scores
            )
        }
        // 単漢字+ない断片が辞書語を跨ぐ構造の是正(定義コメント参照。2618)と、続く並びの調整。
        // 追加/学習語彙がある読みでも行なう。以前は 2545 と同じく触らず、学習が 1 つ入るだけで 海苔か/蹉跎よし のような断片が
        // 辞書の語(紀香/貞義)を追い越し、件数の上限で語が消えた(のりか/さだよし。Mac 版で見つかった。ユーザ指定 2026-12-04)。
        // 学習・追加語彙の並びは利用者が決めたものなので、この塊では動かさない: 学習・追加語彙の点は塊の前の値に戻し、
        // 塊で上がった他の語は学習・追加語彙の最低点の直下までに留める
        do {
            let pinned = context.userCandidateSet.union(context.learnedCandidates)
            let pinnedFloor = pinned.compactMap { scores[$0] }.min()
            let scoresBeforeAdjustments = pinnedFloor == nil ? [:] : scores
            defer {
                if let pinnedFloor {
                    for candidate in pinned {
                        if let before = scoresBeforeAdjustments[candidate] {
                            scores[candidate] = before
                        }
                    }
                    for (candidate, score) in scores where !pinned.contains(candidate)
                        && score >= pinnedFloor && score != scoresBeforeAdjustments[candidate] {
                        scores[candidate] = max(scoresBeforeAdjustments[candidate] ?? 0, pinnedFloor - 1)
                    }
                }
            }
            applyDictOverNaiFragmentBoost(
                for: context.reading,
                systemCandidates: suppressed.isEmpty
                    ? context.systemCandidates
                    : context.systemCandidates.filter { !suppressed.contains($0) },
                to: &scores
            )
            // 多字語+末尾1かな断片(実業か/池だ 等)版。〜家問題の一般対応(2637)
            applyDictOverTailKanaFragmentBoost(
                for: context.reading,
                systemCandidates: suppressed.isEmpty
                    ? context.systemCandidates
                    : context.systemCandidates.filter { !suppressed.contains($0) },
                to: &scores
            )
            // 頭1かな断片(あ闊歩句/あ尾っぽ句 等)より活用派生(赤っぽく)を上へ(2650)
            applyDerivedOverHeadKanaFragmentBoost(
                for: context.reading,
                systemCandidates: context.systemCandidates,
                inflectionDerivedCandidates: Set(inflectionDerivedCandidates),
                to: &scores
            )
            // 形容詞連用形(高く/寒く/近く)の順位補正(2026-08-27)
            applyAdjectiveContinuativeBoost(
                for: context.reading,
                dictionaryCandidates: context.systemCandidates,
                inflectionDerivedCandidates: Set(inflectionDerivedCandidates),
                to: &scores
            )
            // 形式名詞 とき のかな正書(2690)
            applyFormalNounTokiKanaPreference(for: context.reading, to: &scores)
            // 述語+終助詞クラスタで終助詞を漢字化した合成(菊鹿も)を下へ(2705)
            applyPredicateFinalParticleClusterPreference(for: context.reading, to: &scores)
            // て/で+ください でて形をかなに保たない合成(仕手ください)を下へ(2720)
            applyTeKudasaiKanaPreference(for: context.reading, to: &scores)
            // 辞書の主要語(格下)を活用族(隠した/画した/…/かくした)の先頭直下へ(2657)
            applyDictWordOverInflectionSiblingsBoost(
                for: context.reading,
                systemCandidates: suppressed.isEmpty
                    ? context.systemCandidates
                    : context.systemCandidates.filter { !suppressed.contains($0) },
                inflectionDerivedCandidates: Set(inflectionDerivedCandidates),
                to: &scores
            )
        }
        applySameReadingScriptPreference(
            for: context.reading,
            systemCandidates: suppressed.isEmpty
                ? context.systemCandidates
                : context.systemCandidates.filter { !suppressed.contains($0) },
            to: &scores
        )
        applySeedSingleKanjiPriorityBoost(for: context.reading, to: &scores)
        applyRegionalProduceBoost(for: context.reading, to: &scores)
        applyYoiKanjiBelowKanaPreference(to: &scores)
        applySeedOrderNormalization(
            for: context.reading,
            learningScoresForReading: context.learningScoresForReading,
            to: &scores
        )
        // あった/あって系の単独読みはかな先頭(seed 順正規化の後に置く。RankingHeuristics の isStandaloneAttaReading 参照。2740)
        if Self.isStandaloneAttaReading(context.reading), let identity = scores[context.reading] {
            let maxOther = scores.filter { $0.key != context.reading }.values.max() ?? 0
            scores[context.reading] = max(identity, maxOther + 1)
        }
        applyPlaceNameSanPreference(
            for: context.reading,
            learned: Set(context.learningScoresForReading.filter { $0.value > 0 }.keys),
            to: &scores
        )
        applyShopWordOverListingYaPreference(
            for: context.reading,
            learned: Set(context.learningScoresForReading.filter { $0.value > 0 }.keys),
            to: &scores
        )
    }

    // ステージ4: 抑制語彙(直接+脱活用)と装飾表記の除去。
    private func applySuppressionsAndDecorativeFilter(
        _ context: CandidateGenerationContext,
        to scores: inout [String: Int]
    ) {
        if let suppressedCandidates = context.suppressedCandidatesByReading[context.reading],
            !suppressedCandidates.isEmpty {
            for candidate in suppressedCandidates {
                scores.removeValue(forKey: candidate)
            }
            // suppr+exactReadingOnlySeed の二段構え(坐す/在す(います)、ここ のレア人名 等):
            // 辞書からは抑制して合成・連文節を守りつつ、完全一致の単文節でのみ末尾
            // (exactReadingOnly 級)に再供給する。除去後に入れ直すことで、辞書スコアと
            // 合流して上位に残ることも防ぐ。
            let resupplied = (KanaKanjiSeedDictionary.exactReadingOnlySeed[context.reading] ?? [])
                .filter { suppressedCandidates.contains($0) }
            if !resupplied.isEmpty {
                addCandidates(resupplied, baseScore: CandidateScore.exactReadingOnly, to: &scores)
            }
        }

        let deinflectionProbes = deinflectionSuppressionProbes(
            reading: context.reading,
            suppressedByReading: context.suppressedCandidatesByReadingForDeinflection
        )
        // 完全一致で末尾に再供給した語(上の二段構え)は、別の抑制語の活用形と同じ形でも落とさない(4116)。已む(やむ)を抑制すると、
        // その可能形と同じ形の 已める が、やめる の再供給から消えていた
        let resuppliedExactOnly = Set((KanaKanjiSeedDictionary.exactReadingOnlySeed[context.reading] ?? [])
            .filter { context.suppressedCandidatesByReading[context.reading]?.contains($0) ?? false })
        for candidate in Array(scores.keys) where !resuppliedExactOnly.contains(candidate) && (isDeinflectedSuppressed(
            candidate: candidate,
            probes: deinflectionProbes
        ) || isComposedSuppressed(
            candidate: candidate,
            reading: context.reading,
            suppressedByReading: context.suppressedCandidatesByReading
        )) {
            scores.removeValue(forKey: candidate)
        }

        // 装飾表記(ちゃ〜んと/ち・ゃ・んと 等)と連濁収穫(墓(ばか)等)はどの生成経路
        // (学習含む)から入っても最終段で除去する。ただしユーザ明示登録(追加語彙/手動)は
        // 尊重して残す(あ・うん/ぱ・る・る 等、実在固有名の復活経路)。
        // 補助語彙(personnalités/vin 等の手選別リスト=SecondVocab)も同じく免除する。あ〜ちゃん(Perfume)が
        // 辞書 rank 0 で入っているのに 〜 の装飾判定で消えていた(ユーザ報告 3217)
        let supplementalCandidates = Set(store.loadSupplementalSystemDictionary().candidates(for: context.reading))
        for candidate in Array(scores.keys)
        where !context.userCandidateSet.contains(candidate)
            && !supplementalCandidates.contains(candidate)
            && (Self.isDecorativeVariantSurface(candidate, reading: context.reading)
                // 助詞 まで の読みに ま の単漢字+で(真でみたいよ)の合成(3717)
                || Self.isMaDeFragmentComposition(candidate, reading: context.reading)
                // 単独入力の候補列では多字表層の連濁収穫(でま→手間/手ま)も弾く
                || isSequentialVoicingHarvestSurface(
                    candidate,
                    reading: context.reading,
                    includingMultiCharacterSurfaces: true
                )) {
            scores.removeValue(forKey: candidate)
        }

        applyScriptVariantCandidateModes(
            context,
            inflectionDerivedCandidates: inflectionDerivedCandidatesForScriptVariant,
            to: &scores
        )
        applyScriptVariantSurfaceSuppression(context, to: &scores)
        applyKanaSpellingPreference(context, to: &scores)
        applyKanjiRewritePreference(context, to: &scores)
        // 受け身・尊敬の される が付かない サ変名詞(発酵/発効/発光 等)+される は末尾へ(3483)
        for candidate in Array(scores.keys)
        where Self.isNonPassivizableSuruForm(candidate) && !context.userCandidateSet.contains(candidate) {
            scores[candidate] = min(scores[candidate] ?? 0, CandidateScore.exactReadingOnly - 50)
        }
        // emoji 候補がオフなら絵文字(国旗・学習した絵文字)を出さない(3423)。追加語彙(ショートカット)の絵文字は残す
        if !withStateLock({ emojiCandidatesEnabled }) {
            for candidate in Array(scores.keys)
            where Self.containsEmoji(candidate) && !context.userCandidateSet.contains(candidate) {
                scores.removeValue(forKey: candidate)
            }
        }
        // 記号・文字に紛れやすい絵文字の抑制(C.1、4135)。追加語彙(ショートカット)の絵文字は残す
        let suppressedEmojis = withStateLock({ suppressedConfusableEmojis })
        if !suppressedEmojis.isEmpty {
            for candidate in Array(scores.keys)
            where suppressedEmojis.contains(candidate) && !context.userCandidateSet.contains(candidate) {
                scores.removeValue(forKey: candidate)
            }
        }
    }

    // 両方を出す設定で、書きかえの組(好む側→他方)を隣り合わせにする。好む側の直後へ他方を移す(聯想、連想、連奏… の順)。
    // X.9 の組は preference、X.10 の組(臆測/憶測。3570)は lateStandardized で判定する。nil のグループの組は触らない
    static func kanjiRewritePairsAdjacent(
        _ candidates: [String],
        preference basePreference: KanjiRewritePreference?,
        lateStandardized: KanjiRewritePreference? = nil,
        everydayException: Bool = true
    ) -> [String] {
        let switchableMayShowBoth = basePreference.map { ($0 != .beforeOnly || everydayException) && $0 != .afterOnly } ?? false
        let lateShowsBoth = lateStandardized.map { $0 == .bothBeforeFirst || $0 == .bothAfterFirst } ?? false
        guard switchableMayShowBoth || lateShowsBoth, candidates.count > 2 else {
            return candidates
        }
        func counterpart(of candidate: String) -> (other: String, isPreferred: Bool)? {
            var rest = Substring(candidate)
            while !rest.isEmpty {
                for matchingBefore in [true, false] {
                    guard let pair = kanjiRewritePair(at: rest, matchingBefore: matchingBefore,
                        switchable: switchableMayShowBoth, lateStandardized: lateShowsBoth) else {
                        continue
                    }
                    let preference = pair.isLateStandardized
                        ? lateStandardized?.demotingEverydayPair(for: candidate, enabled: everydayException)
                        : basePreference?.demotingEverydayPair(for: candidate, enabled: everydayException)
                    guard preference == .bothBeforeFirst || preference == .bothAfterFirst else {
                        return nil
                    }
                    return matchingBefore
                        ? (candidate.replacingOccurrences(of: pair.before, with: pair.after), preference == .bothBeforeFirst)
                        : (candidate.replacingOccurrences(of: pair.after, with: pair.before), preference == .bothAfterFirst)
                }
                rest = rest.dropFirst()
            }
            return nil
        }
        var result = candidates
        var index = 0
        while index < result.count {
            if let pair = counterpart(of: result[index]), pair.isPreferred,
                let otherIndex = result.firstIndex(of: pair.other), otherIndex > index + 1 {
                let moved = result.remove(at: otherIndex)
                result.insert(moved, at: index + 1)
            }
            index += 1
        }
        return result
    }

    // 同音の漢字による書きかえ(KanjiRewriteTable、3422)。候補の中の書きかえ前の語(臆測/醗酵前)は書きかえ後の表記を作り、
    // 書きかえ後の語(憶測/回転寿司)は書きかえ前の表記を作って、設定どおりに片方を落とすか、好む側を上に並べる。
    // 書きかえ後の語は普通の語の一部になりやすい(一丁→一丁目)ので、前の表記を作るのは候補が語そのものか、
    // 作った表記が同じ読みの候補に既にあるときだけ。追加語彙・学習語彙の語は対象外
    // 候補の rest の先頭から始まる書きかえの組。switchable=X.9 の組、lateStandardized=X.10 の組(3570)を探すか
    static func kanjiRewritePair(
        at rest: Substring,
        matchingBefore: Bool,
        switchable: Bool,
        lateStandardized: Bool
    ) -> (before: String, after: String, isLateStandardized: Bool)? {
        guard let head = rest.first else {
            return nil
        }
        func find(in index: [Character: [(before: String, after: String)]]) -> (before: String, after: String)? {
            index[head]?.first(where: { rest.hasPrefix(matchingBefore ? $0.before : $0.after) })
        }
        if switchable,
            let pair = find(in: matchingBefore ? KanjiRewriteTable.switchablePairsByBeforeHead : KanjiRewriteTable.switchablePairsByAfterHead) {
            return (pair.before, pair.after, false)
        }
        if lateStandardized,
            let pair = find(in: matchingBefore ? KanjiRewriteTable.lateStandardizedPairsByBeforeHead : KanjiRewriteTable.lateStandardizedPairsByAfterHead) {
            return (pair.before, pair.after, true)
        }
        return nil
    }

    private func applyKanjiRewritePreference(
        _ context: CandidateGenerationContext,
        to scores: inout [String: Int]
    ) {
        // X.9 の組は kanjiRewritePreference、X.10 の組は lateStandardizedRewritePreference で判定する。nil のグループの組は触らない(3570)
        let (switchablePreference, latePreference) = withStateLock { (kanjiRewritePreference, lateStandardizedRewritePreference) }
        guard switchablePreference != nil || latePreference != nil else {
            return
        }
        let everydayException = withStateLock { kanjiRewriteEverydayException }
        // 対象外は利用者が自分で入れた語(追加語彙=ショートカット、学習語彙)だけ。初期投入の misc/compenser
        // (交叉点/氷酢酸 等の変換対策語)は X.9 に従わせる(ユーザ指定 3427)
        let exempt = Set(context.ajoutVocabulary[context.reading] ?? []).union(context.learnedCandidates)
        let original = scores
        func occurrence(in candidate: String, matchingBefore: Bool) -> (before: String, after: String, isLateStandardized: Bool)? {
            var rest = Substring(candidate)
            while !rest.isEmpty {
                if let pair = Self.kanjiRewritePair(at: rest, matchingBefore: matchingBefore,
                    switchable: switchablePreference != nil, lateStandardized: latePreference != nil) {
                    return pair
                }
                rest = rest.dropFirst()
            }
            return nil
        }
        // 点の高い順に見る。Dictionary の順は起動ごとに変わり、書きかえ前の語が 2 つある組(牴触・觝触→抵触)の並びが揺れていた
        let ordered = original.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        for (candidate, score) in ordered where !exempt.contains(candidate) {
            let beforeForm: String
            let afterForm: String
            let isLateStandardized: Bool
            if let pair = occurrence(in: candidate, matchingBefore: true) {
                let made = candidate.replacingOccurrences(of: pair.before, with: pair.after)
                // X.10 の組の字(腎・潰・磨)は今は常用漢字で、その字で書く複合語が多い(肝腎症候群)。
                // 語そのものか、作った表記が同じ読みの候補に既にあるときだけ(3570)
                guard !pair.isLateStandardized || candidate == pair.before || original[made] != nil else {
                    continue
                }
                beforeForm = candidate
                afterForm = made
                isLateStandardized = pair.isLateStandardized
            } else if let pair = occurrence(in: candidate, matchingBefore: false) {
                let made = candidate.replacingOccurrences(of: pair.after, with: pair.before)
                guard candidate == pair.after || original[made] != nil else {
                    continue
                }
                beforeForm = made
                afterForm = candidate
                isLateStandardized = pair.isLateStandardized
            } else {
                continue
            }
            let top = max(score, original[beforeForm] ?? Int.min, original[afterForm] ?? Int.min)
            // 日常語の例外(了解/回復)。X.10 の組も例外の表に載る語(理屈/理窟。3739、ユーザ指定)だけ同じに扱う
            guard let effective = isLateStandardized
                ? latePreference?.demotingEverydayPair(for: candidate, enabled: everydayException)
                : switchablePreference?.demotingEverydayPair(for: candidate, enabled: everydayException) else {
                continue
            }
            let preferred = effective.prefersBefore ? beforeForm : afterForm
            let other = effective.prefersBefore ? afterForm : beforeForm
            switch effective {
            case .beforeOnly, .afterOnly:
                // 出さない側を落とし、出す側は(無ければ作って)二つのうち高い方の点にする
                scores.removeValue(forKey: other)
                scores[preferred] = max(scores[preferred] ?? Int.min, top)
            case .bothBeforeFirst, .bothAfterFirst:
                // 両方あって前後が逆のときだけ入れ替える(他の候補との位置は動かさない)。好む側が無ければ作って上に置く
                if let preferredScore = scores[preferred], let otherScore = scores[other] {
                    if preferredScore <= otherScore {
                        scores[preferred] = otherScore
                        scores[other] = preferredScore < otherScore ? preferredScore : otherScore - 1
                    }
                } else if scores[preferred] == nil, let otherScore = scores[other] {
                    scores[preferred] = otherScore
                    scores[other] = otherScore - 1
                }
            }
        }
    }

    // 名前の一部なのでかなに開かない続き(多々良/多々羅 が たた良/たた羅 になり、たたらやき で 多々良焼 より先に出ていた。4232)
    static let kanaSpellingNameContinuations: [String: [String]] = ["多々": ["良", "羅"], "多多": ["良", "羅"]]

    // かなで書く言葉(KanaSpellingTable、3404)。抑制する仲間は漢字の候補を落としてかなに置き換え、抑制しない仲間は
    // かなを漢字の上に置く。読み全体が一致する語(いわゆる→所謂)に加えて、2 字以上の語は合成の中でも置き換える
    // (所謂風邪→いわゆる風邪、して下さい→してください)。1 字の語(事/為/時)は 事件/為替/時計 を巻き込むので読み全体の一致だけ。
    // 追加語彙・学習語彙の語は対象外
    private func applyKanaSpellingPreference(
        _ context: CandidateGenerationContext,
        to scores: inout [String: Int]
    ) {
        let suppressed = withStateLock { kanaSpellingSuppressedCategories }
        let reading = context.reading
        var exempt = context.userCandidateSet.union(context.learnedCandidates)
        // 部首名から出す字形(また→又 等)は字そのものが目的なので落とさない
        exempt.formUnion(KanjiRadicalCatalog.formsByKanaName[reading] ?? [])
        func place(_ kana: String, above score: Int) {
            scores[kana] = max(scores[kana] ?? Int.min, score + 1)
        }
        // 名詞以外の熟字訓やそれに類するもの(X.7)の、効いている活用しない語を先に落とす(4073。表記の長い語から)
        applyCompoundReadingSuppression(reading: reading, exempt: exempt, to: &scores)
        if let table = KanaSpellingTable.categoryByReadingAndSurface[reading] {
            for (surface, category) in table {
                guard let score = scores[surface], !exempt.contains(surface) else {
                    continue
                }
                // 形式名詞(事/時/為)は、その語だけを打ったときは前が述語かどうか分からない(時は金なり の 時 もある)ので
                // 抑制せず かな を先頭にするだけ。述語の直後で抑制するのは連文節側(3404)
                if suppressed.contains(category), category != .formalNoun {
                    scores.removeValue(forKey: surface)
                } else if Self.kanaSpellingKanjiLeadExceptions.contains(surface) {
                    // 6 つめの仲間の例外(初めて)は、抑制しないときは漢字のまま先頭(4144)
                    continue
                }
                place(reading, above: score)
            }
        }
        for (category, items) in KanaSpellingTable.entries {
            for item in items where item.surface.count >= 2 && reading.count > item.reading.count
                && reading.contains(item.reading) {
                let nameContinuations = Self.kanaSpellingNameContinuations[item.surface] ?? []
                for (candidate, score) in scores where candidate.contains(item.surface) && !exempt.contains(candidate) {
                    if nameContinuations.contains(where: { candidate.contains(item.surface + $0) }) {
                        continue
                    }
                    let replaced = candidate.replacingOccurrences(of: item.surface, with: item.reading)
                    if suppressed.contains(category) {
                        scores.removeValue(forKey: candidate)
                    } else if Self.kanaSpellingKanjiLeadExceptions.contains(item.surface) {
                        continue
                    }
                    place(replaced, above: score)
                }
            }
        }
        // 文の中の ください(見てください/お待ちください)。下さい は辞書にも活用の生成にも無いので、上の置き換えの元になる
        // 漢字の形がそもそも無い。補助用言を抑制していないときは、いちばん上の 〜ください のすぐ下に 〜下さい を 1 つ補う
        // (ユーザ指定 3839。単独の ください は seed で供給)
        if !suppressed.contains(.auxiliary), reading.count > 4, reading.hasSuffix("ください") {
            let best = scores
                .filter { $0.key.hasSuffix("ください") && $0.key != reading }
                .max { ($0.value, $1.key) < ($1.value, $0.key) }
            if let best {
                let kanjiForm = String(best.key.dropLast(4)) + "下さい"
                if scores[kanjiForm] == nil {
                    scores[kanjiForm] = best.value - 1
                }
            }
        }
    }

    // seed が標準字体と旧字体を両方並べた読みのうち、旧字体の側も設定に従わせるもの(4120、ユーザ指定)
    static let seedScriptVariantsFollowingSettingReadings: Set<String> = ["もとのもくあみ"]

    // 旧字体・異体字(氣持/會社/變更/仝じ/聯合 等)は、同じ読みに標準字体版の候補が実在する
    // ときだけ落とす(2987、小分類の設定化は 2991)。標準字体版が無い固有名詞(和氣あず未/
    // 國場組/守禮門、魚香肉絲 等)や、ユーザが明示した語(追加語彙/学習/seed/補助語彙)、
    // 人名(Sudachi の姓/名)は対象外。小分類は scriptVariantSuppressionCategories で制御
    private func applyScriptVariantSurfaceSuppression(
        _ context: CandidateGenerationContext,
        to scores: inout [String: Int]
    ) {
        let categories = withStateLock { scriptVariantSuppressionCategories }
        guard !categories.isEmpty else {
            return
        }
        let targets = scores.keys.filter {
            Self.standardizedScriptVariantSurface($0, categories: categories) != nil
        }
        guard !targets.isEmpty else {
            return
        }
        var exempt = context.userCandidateSet.union(context.learnedCandidates)
        // 名指しの読み(元の木阿弥/元の木阿彌)は、seed が並べた旧字体の側も設定に従う(4120、ユーザ指定)。ほかの seed の旧字体
        // (萬/漫畫 などユーザ指定で並べたもの)は今までどおり設定の対象外
        let seedForms = KanaKanjiSeedDictionary.seed[context.reading] ?? []
        exempt.formUnion(seedForms.filter { form in
            guard Self.seedScriptVariantsFollowingSettingReadings.contains(context.reading),
                let standard = Self.standardizedScriptVariantSurface(form, categories: categories), standard != form else { return true }
            return !seedForms.contains(standard)
        })
        exempt.formUnion(KanaKanjiSeedDictionary.exactReadingOnlySeed[context.reading] ?? [])
        exempt.formUnion(store.loadSupplementalSystemDictionary().candidates(for: context.reading))
        // 部首名から供給する字形(せい→齊 等)は旧字体でも字そのものが目的なので落とさない
        exempt.formUnion(KanjiRadicalCatalog.formsByKanaName[context.reading] ?? [])
        exempt.formUnion(Self.scriptVariantKeepSurfaces)
        // 人名(Sudachi の姓/名)の旧字体表記は残す。小野澤/千惠/眞子/濱二 等、辞書全体で
        // 抑制対象 6868 組のうち 5661 組が人名だった(ユーザ指定 2991)
        exempt.formUnion(store.personNameKinds(for: context.reading).keys)
        let pool = Set(scores.keys).union(context.systemCandidates)
        for candidate in targets where !exempt.contains(candidate) {
            guard let standard = Self.standardizedScriptVariantSurface(candidate, categories: categories),
                standard != candidate,
                pool.contains(standard) else {
                continue
            }
            scores.removeValue(forKey: candidate)
        }
    }

    // カタカナ強調表記(ウマイ/ばかリ 等)と交ぜ書き(まん延/作ひん 等)へ、コンテナ設定の
    // [抑制/候補リスト後方/同列] を適用する。ユーザ明示登録(追加語彙/手動)は常に尊重して対象外。
    // 外来語(パン/アンケート 等)は LM 基準で保護する — カタカナ側が unigram 優位なら強調ではない。
    private func applyScriptVariantCandidateModes(
        _ context: CandidateGenerationContext,
        inflectionDerivedCandidates: Set<String>,
        to scores: inout [String: Int]
    ) {
        let katakanaMode = katakanaEmphasisCandidateMode
        let mixedScriptMode = mixedScriptCandidateMode
        guard katakanaMode != .normal || mixedScriptMode != .normal else {
            return
        }

        let reading = context.reading
        // ユーザ明示(追加語彙)・学習(明示タップ)・完全一致専用seed(抑制→末尾再供給の二段構え)
        // は対象外
        var exemptCandidates = context.userCandidateSet.union(context.learnedCandidates)
        exemptCandidates.formUnion(KanaKanjiSeedDictionary.exactReadingOnlySeed[reading] ?? [])
        // 補助語彙(poké/ryukyu/vin 等の手選別リスト=SecondVocab)のカタカナは強調表記ではない。
        // ひとかげ=ヒトカゲ/ふしぎだね=フシギダネ のようなポケモンの種族名が、同じ読みにかな・漢字の候補があるだけで
        // 「LM 未収録のカタカナ化」として抑制されていた(3587)
        exemptCandidates.formUnion(store.loadSupplementalSystemDictionary().candidates(for: reading))
        var katakanaTargets: [String] = []
        var mixedScriptTargets: [String] = []
        var kanjiAlternatives: [String] = []
        var allKanjiSameReading: [String] = []

        for candidate in scores.keys where !exemptCandidates.contains(candidate) {
            // 外来語保護の比較対象(下記)。全漢字だけでなく漢字を含む表層(気持ち 等の
            // 送り仮名付き標準表記)も入れる。全漢字限定だと キモチ(7489)が 気持(7537)より
            // 安いだけで「正当な外来語」と誤判定され、標準表記の 気持ち(5798)が比較から
            // 漏れていた(2987、ユーザ報告 きもち)
            if Self.containsKanjiCandidate(candidate), !kanjiAlternatives.contains(candidate) {
                kanjiAlternatives.append(candidate)
            }
            if katakanaMode != .normal,
                candidate != reading,
                let hira = Self.hiraganizedKanaOnlySurface(candidate),
                hira == reading,
                // seed 掲載(イカ 等の人手選別)と、seed 掲載カタカナ連のみの混在(イカの 等)は
                // 正当なカタカナ語として対象外
                !(KanaKanjiSeedDictionary.seed[reading]?.contains(candidate) ?? false),
                !Self.katakanaRunsAreSeedProtected(candidate) {
                katakanaTargets.append(candidate)
            }
            if Self.isAllKanjiSurface(candidate) {
                allKanjiSameReading.append(candidate)
            }
        }
        for candidate in context.systemCandidates {
            if Self.isAllKanjiSurface(candidate), !allKanjiSameReading.contains(candidate) {
                allKanjiSameReading.append(candidate)
            }
            if Self.containsKanjiCandidate(candidate), !kanjiAlternatives.contains(candidate) {
                kanjiAlternatives.append(candidate)
            }
        }

        if mixedScriptMode != .normal {
            // 全漢字側は LM unigram 実在(蔓延/作品 等の常用語)を要求 — 名前収穫(中野/夏羽 等)を
            // 「開かれた元」と誤認して正当な合成を巻き込まない
            let fullKanjiUni = store.wordLMUnigramCosts(for: allKanjiSameReading)
            // 活用派生(勝って/切って 等のて形)は 勝手/切手 と構造衝突するため対象外。
            // seed 先頭指定(うつ病 等、交ぜ書きが現代の主表記として人手選別された語)も
            // 対象外。先頭以外の seed 掲載(かぶと虫 等の並び指定のみ)は従来どおり抑制対象
            // 星座の標準和名(さそり座)は かな+座 が正書で交ぜ書きではない(2895)
            for candidate in scores.keys
            where !exemptCandidates.contains(candidate)
                && !inflectionDerivedCandidates.contains(candidate)
                && KanaKanjiSeedDictionary.seed[reading]?.first != candidate
                && Self.multiClauseConstellationStandardSurfacesByReading[reading] != candidate {
                guard let kanjiPart = Self.mixedScriptKanjiPart(candidate, reading: reading) else { continue }
                if allKanjiSameReading.contains(where: { full in
                    full != candidate
                        && fullKanjiUni[full] != nil
                        && kanjiPart.count < full.count
                        && Self.isSubsequence(kanjiPart, of: full)
                }) {
                    mixedScriptTargets.append(candidate)
                }
            }
        }

        guard !katakanaTargets.isEmpty || !mixedScriptTargets.isEmpty else {
            return
        }

        // 外来語保護: カタカナ表層に unigram があり、かな識別・漢字側のどれよりも安ければ
        // 正当な外来語表記(パン/アンケート)とみなして対象から外す。
        if !katakanaTargets.isEmpty {
            let probes = katakanaTargets + kanjiAlternatives + [reading]
            let uni = store.wordLMUnigramCosts(for: probes)
            let altBest = (kanjiAlternatives.compactMap { uni[$0] } + [uni[reading]].compactMap { $0 }).min()
            // 辞書コストによる外来語保護(定数コメント参照)。同読みの非カタカナ候補の最安と比べる。
            let readingWordCosts = store.wordCosts(for: reading)
            let nonKatakanaBestWordCost = readingWordCosts
                .filter { !Self.isKatakanaString($0.key) }
                .values
                .min()
            katakanaTargets = katakanaTargets.filter { candidate in
                // 辞書コスト差による保護は、カタカナ側が LM 実在(デマ 6955)か、非カタカナ側に LM 実在語が無いときに限る。
                // 姓のカタカナ収穫(ハネダ wc 4734 / LM 未収録)は 羽田(wc 9349、uni 5747)との差 4615 で保護され
                // 2 位に居座っていた(ユーザ指定 3215: カタカナは末尾近くへ)
                if let katakanaWordCost = readingWordCosts[candidate],
                    let nonKatakanaBestWordCost,
                    nonKatakanaBestWordCost - katakanaWordCost >= CandidateScore.loanwordKatakanaWordCostGap,
                    uni[candidate] != nil || altBest == nil {
                    return false
                }
                // カタカナの語+かなの付属語(パリは/パリに)は、先頭のカタカナを自分の読み(ぱり)で外来語か判定する(3468)。
                // 読み全体(ぱりは)の辞書コストも LM も無いので、上の保護が効かず、surface モードで 巴里は があると
                // パリは が強調として消えていた(ユーザ報告: ぱり は パリ が先頭なのに ぱりは に パリは が出ない)
                if let (stem, stemReading) = Self.katakanaStemWithKanaTail(candidate, reading: reading),
                    isLoanwordKatakanaStem(stem, stemReading: stemReading) {
                    return false
                }
                guard let kataUni = uni[candidate] else {
                    // LM未収録のカタカナ化は、かな/漢字の代替が存在する限り強調とみなす
                    return altBest != nil || !kanjiAlternatives.isEmpty
                }
                // 国名のカタカナ(チリ)が同じ読みの語(地理)と僅差で負けているだけなら強調ではない(連文節側と同じ判定。3762)
                if isKatakanaCountryNameNearTie(reading: reading, surface: candidate, katakanaUnigram: kataUni, alternativeUnigram: altBest) {
                    return false
                }
                if let altBest { return altBest < kataUni }
                return false
            }
        }

        for candidate in katakanaTargets + mixedScriptTargets {
            let mode = katakanaTargets.contains(candidate) ? katakanaMode : mixedScriptMode
            switch mode {
            case .suppress:
                scores.removeValue(forKey: candidate)
            case .demote:
                // 完全一致専用(300)よりさらに下=リスト末尾へ
                scores[candidate] = min(scores[candidate] ?? 0, CandidateScore.exactReadingOnly - 50)
            case .normal:
                break
            }
        }
    }

    // 先頭がカタカナ(長音を含む)の連で、残りが全部ひらがなの候補を、カタカナ部分とその読みに分ける(3468)。
    // パリは/ぱりは → (パリ, ぱり)。形が違えば nil
    static func katakanaStemWithKanaTail(_ candidate: String, reading: String) -> (String, String)? {
        let characters = Array(candidate)
        var splitIndex = 0
        while splitIndex < characters.count, isKatakanaString(String(characters[splitIndex])) {
            splitIndex += 1
        }
        guard splitIndex > 0, splitIndex < characters.count else {
            return nil
        }
        let tail = String(characters[splitIndex...])
        guard tail.allSatisfy({ ("ぁ"..."ゖ").contains($0) }), reading.hasSuffix(tail) else {
            return nil
        }
        let stem = String(characters[..<splitIndex])
        let stemReading = String(reading.dropLast(tail.count))
        guard hiraganizedKanaOnlySurface(stem) == stemReading else {
            return nil
        }
        return (stem, stemReading)
    }

    // カタカナの語が、その読みで正当な外来語表記か(3468)。上の外来語保護と同じ基準(辞書コストの差、または
    // LM でかな・漢字の代わりより安い)を、語の読みで当てる
    func isLoanwordKatakanaStem(_ stem: String, stemReading: String) -> Bool {
        let wordCosts = store.wordCosts(for: stemReading)
        guard !wordCosts.isEmpty else {
            return false
        }
        let kanjiAlternatives = wordCosts.keys.filter { Self.containsKanjiCandidate($0) }
        let uni = store.wordLMUnigramCosts(for: [stem, stemReading] + kanjiAlternatives)
        let altBest = (kanjiAlternatives.compactMap { uni[$0] } + [uni[stemReading]].compactMap { $0 }).min()
        let nonKatakanaBest = wordCosts.filter { !Self.isKatakanaString($0.key) }.values.min()
        if let stemWordCost = wordCosts[stem], let nonKatakanaBest,
            nonKatakanaBest - stemWordCost >= CandidateScore.loanwordKatakanaWordCostGap,
            uni[stem] != nil || altBest == nil {
            return true
        }
        if let stemUni = uni[stem] {
            return altBest.map { stemUni < $0 } ?? true
        }
        return false
    }

    // ステージ5: スコア降順に整列し、旧形容詞/旧仮名フィルタを通して確定する。
    private func finalizeSortedCandidates(
        _ context: CandidateGenerationContext,
        scores: [String: Int]
    ) -> [String] {
        // 同点のときかなを後ろに回すのは、かな正書の根拠が無い読みだけ(やめない 等の かな先頭 の指定は守る)
        let keepsKanaLeading = shouldKeepKanaIdentityLeading(for: context.reading)
        let kanaLeadingGround = withStateLock {
            kanaIdentityGroundByReadingForDiagnostics[KanaTextNormalizer.normalizedReading(context.reading)] ?? "?"
        }
        let demotesReadingOnTie = scores[context.reading] != nil && !keepsKanaLeading
        var sortedCandidates = scores.keys.sorted { lhs, rhs in
            let lhsScore = scores[lhs, default: 0]
            let rhsScore = scores[rhs, default: 0]

            if lhsScore != rhsScore {
                return lhsScore > rhsScore
            }

            // 同点なら読みそのままのかなを後ろに(かってなかった=2518 と 買ってなかった=2518 が同点で、文字数も同じなので
            // 文字コード順で かな が先頭になっていた。連文節が間に合わない回だけこの並びが出て、先頭が入れ替わって見えた。ユーザ報告 3688)
            let lhsIsReading = lhs == context.reading
            let rhsIsReading = rhs == context.reading
            if demotesReadingOnTie, lhsIsReading != rhsIsReading {
                return rhsIsReading
            }

            if lhs.count != rhs.count {
                return lhs.count < rhs.count
            }

            return lhs < rhs
        }
        // 基底の seed がかな先頭の用言(やる/やめる)の否定の形(やりたくない/やりたくなかった)は、かなが先頭と僅差(同じ経路の中の
        // 並び順の刻み)なら先頭に置く。語幹(やりたく)が候補キャッシュにあるかどうかで合成の経路が変わり、やりたくない の先頭が
        // やりたくない(2520)と 演りたくない(2519。かなは 2516 で 3 番め)で入れ替わっていた(実機では打つ速さで変わる。3956、ユーザ指定)。
        // 入れ替わりを確認した否定の形に限る(やり/なり/でき のような短い活用形には広げない)。ない/なかった の後ろに終助詞などが付く形
        // (やりたくないよ/やりたくないけど)と、たく+は/も+ない(やりたくもない)も同じ入れ替わりがあった(3957)。
        // 判定は診断用の根拠ラベルでなく、読みから直接見る
        if keepsKanaLeading,
            let kanaIndex = sortedCandidates.firstIndex(of: context.reading), kanaIndex > 0,
            let top = sortedCandidates.first,
            scores[top, default: 0] - scores[context.reading, default: 0] <= CandidateScore.kanaLeadingNearTieMargin,
            negativeFormBaseHasKanaLeadingSeed(KanaTextNormalizer.normalizedReading(context.reading)) {
            sortedCandidates.remove(at: kanaIndex)
            sortedCandidates.insert(context.reading, at: 0)
        }
        #if DEBUG
        // 時限トレース(2660): SINGLE_TRACE=1 のときだけ単文節の最終スコア上位を吐く
        // (MULTI_TRACE の単文節版。チャネル基準値 1200/1120/1040/980 からの増減で経路が読める)
        // 実機の変換トレース(keyboardConversionLastTrace)向けに上位の点数内訳を残す(2732)。
        // 実機では環境変数が使えず、Mac と実機で単文節の並びが違う(ひょうか: 表化/評価)ときの切り分け用
        let ledger = withStateLock { scoreLedgerForDiagnostics }
        if Self.singleTraceEnabled {
            for (index, candidate) in sortedCandidates.prefix(14).enumerated() {
                let paths = (ledger[candidate] ?? []).map(String.init).joined(separator: "+")
                print("SINGLETRACE[\(context.reading)] #\(index) \(candidate) score=\(scores[candidate, default: 0]) [\(paths)]")
            }
        }
        let scoreTrace = sortedCandidates.prefix(8).map { candidate in
            let paths = (ledger[candidate] ?? []).map(String.init).joined(separator: "+")
            return "\(candidate)=\(scores[candidate, default: 0])[\(paths)]"
        }.joined(separator: " ")
        withStateLock {
            if scoreTraceByReadingForDiagnostics.count >= scoreTraceByReadingLimit {
                scoreTraceByReadingForDiagnostics.removeAll(keepingCapacity: true)
            }
            // 同点のときかなを後ろに回したか(かな正書の判定で外れたか)も残す
            scoreTraceByReadingForDiagnostics[context.reading] = scoreTrace
                + " 同点かな後置=\(demotesReadingOnTie ? 1 : 0) かな先頭=\(keepsKanaLeading ? 1 : 0)[\(kanaLeadingGround)]"
            scoreLedgerForDiagnostics.removeAll(keepingCapacity: true)
        }
        #endif

        let archaicAdjectiveFiltered = filterArchaicAdjectiveSurfaceCandidates(
            for: context.reading,
            candidates: sortedCandidates,
            ajoutVocabulary: context.ajoutVocabulary,
            learnedDictionary: context.learnedDictionary,
            initialAjoutVocabulary: context.initialAjoutVocabulary
        )

        let filteredSortedCandidates = filterHistoricalKanaSurfaceCandidates(
            for: context.reading,
            candidates: archaicAdjectiveFiltered
        )

        return Array(filteredSortedCandidates.prefix(context.limit))
    }

    static func hiraganaToKatakana(_ text: String) -> String {
        text.applyingTransform(.hiraganaToKatakana, reverse: false) ?? text
    }

    // 学習した場合は学習する前の状態を返す(確定の直後に削除キーで消したときの取り消しに使う。3741)
    @discardableResult
    public func learn(
        reading: String, candidate: String, allowKanaIdentity: Bool = false, chosen: Bool = false
    ) -> KanaKanjiStore.LearningUndoSnapshot? {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)
        let trimmedCandidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalizedReading.isEmpty,
                !trimmedCandidate.isEmpty else {
            return nil
        }

        // かな識別(変換せず読みのかなのまま確定)は原則学習しない。学習すると連文節DPの
        // 追加/学習語彙優遇で最安の単スパン(素通り)になり、以後その読みが二度と変換でき
        // なくなる(joined==reading で連文節候補が消える)。
        // 例外: かな候補チップの明示タップ(allowKanaIdentity)かつ単語相当の短い読み。
        // ちゃんと/そして 等「かなが正書」の語を変換候補側にも出せるようにする。
        // 連文節側は surface==segmentReading スキップで引き続き防護されるため安全。
        if trimmedCandidate == normalizedReading {
            guard allowKanaIdentity,
                normalizedReading.count <= KanaKanjiStore.kanaIdentityLearnableMaxReadingCount else {
                return nil
            }
        }

        let undoSnapshot = store.learningUndoSnapshot(reading: normalizedReading, candidate: trimmedCandidate)
        store.addLearnedEntry(
            reading: normalizedReading,
            candidate: trimmedCandidate,
            allowKanaIdentity: allowKanaIdentity
        )
        store.incrementLearning(reading: normalizedReading, candidate: trimmedCandidate)
        // chosen: 先頭でない候補を使う人が自分で選んだ(タップ、変換キーで送って確定)。どの表・設定の並びよりも先にする(4259)。
        // 先頭の候補の確定(句読点での自動の確定を含む)は false。今までどおり学習だけ
        if chosen, Self.isWordForChosenRecord(trimmedCandidate) {
            store.recordChosenSurface(reading: normalizedReading, candidate: trimmedCandidate)
        }

        withStateLock {
            // 学習は派生基底(かう→かった 等)経由で任意の読みに波及するため、読みで絞る
            // 部分無効化は stale 候補(学習が効かない)の温床になる。全無効化のままとし、
            // 再計算コストは store 層の LM/wordCosts キャッシュ(learn では無効化されない)
            // が吸収する。
            invalidateCandidateCache()
        }
        return undoSnapshot
    }

    // 選んだ記録に入れる表記か。文字と、語の中で使う記号だけの表記に限る。絵文字・顔文字・記号は入れない
    // (かめら で 📷 を 1 度選んだだけで、次から カメラ より先になるのを防ぐ。4259)
    static func isWordForChosenRecord(_ surface: String) -> Bool {
        guard !containsEmoji(surface), surface.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else {
            return false
        }
        let marks = CharacterSet(charactersIn: "・ー々ゝゞヽヾ〆、 .,'’-&%")
        return surface.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || marks.contains($0) }
    }

    // 学習を学習する前の状態に戻す(確定の直後に削除キーで消したとき。3741、ユーザ指定)
    public func undoLearning(_ snapshot: KanaKanjiStore.LearningUndoSnapshot) {
        store.restoreLearning(snapshot)
        withStateLock {
            invalidateCandidateCache()
        }
    }

    /// 自分で登録した語を消す。登録したときの確定は学習にも入っていて、残すと先頭に出続けるので、その組の学習も消す
    @discardableResult
    public func removeUserRegisteredAjoutEntry(reading: String, surface: String) -> Bool {
        guard store.removeUserRegisteredAjoutEntry(reading: reading, surface: surface) else {
            return false
        }
        store.forgetLearning(reading: reading, candidate: surface)
        clearSharedDataCaches()
        return true
    }

    // かな正書の副詞の末尾(いまだ/まだ)。これで終わる読みは提示層でかな識別を先頭維持する
    // 根拠にする(これはいまだ/これはまだ)。連濁・同音の漢字(未だ)が繰り上がるのを防ぐ。
    static let kanaOrthographyAdverbTails: [String] = ["いまだ", "まだ"]
    // 上記副詞の直前に来て「副詞」と判定できる助詞(しまだ→島田 の誤爆回避のためのゲート)。
    static let kanaOrthographyAdverbBoundaryParticles: Set<Character> = ["は", "も", "が", "で", "に"]

    func invalidateCandidateCache() {
        candidateCache.removeAll(keepingCapacity: true)
        candidateCacheOrder.removeAll(keepingCapacity: true)
        counterTailConversionCache.removeAll(keepingCapacity: true)
        multiClauseInflectionCache.removeAll(keepingCapacity: true)
        multiClauseTaFormsByReading.removeAll(keepingCapacity: true)
        deinflectionSuppressionProbeCache.removeAll(keepingCapacity: true)
        kanaIdentityLeadingCache.removeAll(keepingCapacity: true)
        multiClauseViterbiReuses.removeAll()
    }

    func systemCandidates(
        for reading: String,
        mode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        var storeCandidates = store.systemCandidates(for: reading, mode: mode)
        let seedCandidates = KanaKanjiSeedDictionary.seed[reading] ?? []
        // 上限で落ちていて辞書へ戻した名詞(4101)は、seed の語の後ろへ回す(今までの語と seed の語の並び=点数を動かさない)
        let restoredNouns = store.restoredNouns(for: reading)
        var restoredCandidates: [String] = []
        if !restoredNouns.isEmpty {
            restoredCandidates = storeCandidates.filter { restoredNouns.contains($0) }
            storeCandidates.removeAll { restoredNouns.contains($0) }
        }

        let mergedCandidates: [String]

        if storeCandidates.isEmpty && restoredCandidates.isEmpty {
            mergedCandidates = seedCandidates
        } else {
            mergedCandidates = uniqueCandidates(
                from: storeCandidates + seedCandidates + restoredCandidates
            )
        }

        return harvestFilteredSystemSurfaces(mergedCandidates, reading: reading)
    }

    // 辞書の候補から、古い形容詞の形・歴史的かなづかい・装飾表記・連濁の収穫を除く(systemCandidates と 候補の続き で共通)
    func harvestFilteredSystemSurfaces(_ mergedCandidates: [String], reading: String) -> [String] {
        let archaicAdjectiveFiltered = filterArchaicAdjectiveSurfaceCandidates(
            for: reading,
            candidates: mergedCandidates
        )

        // 装飾表記(〜水増し・中黒散らし)と連濁収穫(墓(ばか)等)はここで一括除去する。
        // candidates() の直接列挙のほか、postfix 語幹・活用基底(candidatesForReading)も
        // 本関数を通るため、ち・ゃ・ん+と→ち・ゃ・んと/墓+すぎる のような合成前に断てる。
        // 補助語彙(手選別)の装飾表記(あ〜ちゃん)は残す(3217。最終段の免除と同じ)
        let supplemental = store.loadSupplementalSystemDictionary()
        return filterHistoricalKanaSurfaceCandidates(
            for: reading,
            candidates: archaicAdjectiveFiltered
        ).filter {
            !(Self.isDecorativeVariantSurface($0, reading: reading) && !supplemental.contains(reading: reading, surface: $0))
                && !isSequentialVoicingHarvestSurface($0, reading: reading)
        }
    }

    func candidatesForReading(
        _ reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

        guard !normalizedReading.isEmpty else {
            return []
        }

        // 3 本の連結(a + b + c)は中間配列を 2 本作る。区間ごとに呼ぶ場所なので、
        // 容量を先に取って 1 本へ詰める(3201。確保センサスで array の成長が上位だった)
        let userCandidates = combinedUserCandidates(
            for: normalizedReading,
            ajoutVocabulary: ajoutVocabulary
        )
        let initialAjout = initialAjoutVocabulary[normalizedReading] ?? []
        let system = systemCandidates(for: normalizedReading, mode: systemCandidateMode)
        var collected: [String] = []
        collected.reserveCapacity(userCandidates.count + initialAjout.count + system.count)
        collected.append(contentsOf: userCandidates)
        collected.append(contentsOf: initialAjout)
        collected.append(contentsOf: system)
        let candidates = uniqueCandidates(from: collected)

        let suppressedByReading = store.suppressedCandidatesByReading()

        guard !suppressedByReading.isEmpty else {
            return candidates
        }

        let directSuppressed = suppressedByReading[normalizedReading] ?? []
        // 読みごとに覚える(3848。打鍵の模擬で 6%。同じ区間の読みを連文節の中で何度も引く)。抑制が変わる時は
        // clearSharedDataCaches → invalidateCandidateCache で捨てる
        let probes = cachedDeinflectionSuppressionProbes(for: normalizedReading)

        return candidates.filter { candidate in
            if directSuppressed.contains(candidate) {
                return false
            }

            return !isDeinflectedSuppressed(candidate: candidate, probes: probes)
        }
    }

    // 抑制した語の活用の形を見分ける探針を、読みごとに覚えて返す(単文節の候補と、格子の活用派生のノードで共用。4248)
    func cachedDeinflectionSuppressionProbes(for normalizedReading: String) -> [DeinflectionSuppressionProbe] {
        if let cached = withStateLock({ deinflectionSuppressionProbeCache[normalizedReading] }) {
            return cached
        }
        let probes = deinflectionSuppressionProbes(
            reading: normalizedReading, suppressedByReading: store.suppressedCandidatesByReadingForDeinflection()
        )
        withStateLock {
            if deinflectionSuppressionProbeCache.count >= 512 {
                deinflectionSuppressionProbeCache.removeAll(keepingCapacity: true)
            }
            deinflectionSuppressionProbeCache[normalizedReading] = probes
        }
        return probes
    }

    func combinedUserCandidates(
        for reading: String,
        ajoutVocabulary: [String: [String]]
    ) -> [String] {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

        guard !normalizedReading.isEmpty else {
            return []
        }

        let learnedDictionary = store.learnedDictionary()

        return uniqueCandidates(
            from: (ajoutVocabulary[normalizedReading] ?? [])
                + (learnedDictionary[normalizedReading] ?? [])
        )
    }

    // 学習した句(皿に置く=名詞+助詞+続き)かどうか。辞書・追加語彙に無い表記で、頭が 辞書の語+助詞 1 字 のもの
    // (頭は漢字・カタカナの語か、かなのままの語)。
    // 句の学習は床 1500 の 1 節点になり、読みの一部でも最良になる。さらにおく→皿に置く を 1 度確定すると さらにおくれた が
    // 皿に置く+れ+た(皿に置くれた)だけになり、さらにおくれる→皿に遅れる を確定すると活用の基底にもなって さらにおくれた が
    // 皿に遅れた だけになっていた(どちらも さらに遅れた が候補から消える。4241、テスターの報告)。
    // 句は、読みの一部では節点にも活用の基底にもせず、格子の自然な候補の中にあれば先頭へ上げる(learnedClausePhraseLead)
    static let learnedClausePhraseParticles: Set<Character> = ["を", "に", "が", "は", "で", "と", "へ", "も", "の"]
    static let learnedClausePhraseMinReadingCount = 4

    func isLearnedClausePhrase(reading: String, surface: String) -> Bool {
        guard reading.count >= Self.learnedClausePhraseMinReadingCount, surface != reading,
            store.wordCosts(for: reading)[surface] == nil,
            !(store.ajoutVocabulary()[reading] ?? []).contains(surface),
            !(store.initialAjoutVocabulary()[reading] ?? []).contains(surface) else {
            return false
        }
        let chars = Array(reading)
        for index in 1..<(chars.count - 1) where Self.learnedClausePhraseParticles.contains(chars[index]) {
            let head = String(chars[0..<index])
            let particle = String(chars[index])
            let heads = Array(store.wordCosts(for: head).keys) + (store.ajoutVocabulary()[head] ?? []) + (store.initialAjoutVocabulary()[head] ?? [])
            if heads.contains(where: { word in
                word != head && containsKanjiOrKatakana(word) && surface.count > word.count + 1 && surface.hasPrefix(word + particle)
            }) {
                return true
            }
            // 頭がかなのままの句(さらに置く、うちに帰る、とても大きい)も同じ(4243)。読みの頭の かな 2 字以上+助詞 がそのまま表記の頭に
            // あり、その後ろに漢字かカタカナがあるもの。さらにおく の先頭は さらに置く なので、ふつうに確定するだけで
            // さらにおくれる が さらに置く+れる(さらに置くれる)だけ、さらにおくれた が さらに置くれた だけになっていた
            // (4241 は 漢字・カタカナの語+助詞 で始まる句だけを見ていた。ユーザ報告)。頭の かな が辞書の読みのときだけ。
            // 表記がかなで終わるもの(置く/置くと/帰る/大きい)に限る。漢字で終わる やまと言葉/こども食堂 は語の書き方の違いで、
            // 句にすると やまとことばを が 大和言葉を だけになり、学習した書き方が出なくなる。読みの全体が辞書の 1 語のときも対象外
            if index >= 2, surface.count > index + 1, surface.hasPrefix(head + particle),
                containsKanjiOrKatakana(String(surface.dropFirst(index + 1))),
                surface.last.map(Self.isHiraganaCharacter) ?? false,
                !heads.isEmpty || !store.wordCosts(for: head + particle).isEmpty,
                store.wordCosts(for: reading).isEmpty {
                return true
            }
        }
        return false
    }

    // 活用派生の内側で最も多く呼ばれる(サンプルで約 6%。3038)。String.hasSuffix は正規化込みの比較で高いので
    // UTF-8 バイト列で比べる。読み・表層は正規化済みのかな/漢字で、末尾一致は必ずスカラー境界に揃う
    func removingSuffix(_ text: String, suffix: String) -> String? {
        let textUTF8 = text.utf8
        let suffixUTF8 = suffix.utf8
        guard !suffixUTF8.isEmpty,
            Self.utf8HasSuffix(text, suffix) else {
            return nil
        }
        return String(decoding: textUTF8.prefix(textUTF8.count - suffixUTF8.count), as: UTF8.self)
    }

    // UTF-8 のバイト列での末尾一致(空の suffix は一致)。連続した記憶域を直接比べる。以前の suffix(_:).elementsEqual は
    // 最適化なしのビルドで 1 回 380ns かかり、活用派生の 4% を占めた(memcmp なら 54ns。3828)。
    // 記憶域が連続でない文字列(ブリッジされた NSString)だけ元の比べ方に戻る。結果は同じ
    static func utf8HasSuffix(_ text: String, _ suffix: String) -> Bool {
        let textUTF8 = text.utf8
        let suffixUTF8 = suffix.utf8
        let textCount = textUTF8.count
        let suffixCount = suffixUTF8.count
        guard suffixCount <= textCount else {
            return false
        }
        guard suffixCount > 0 else {
            return true
        }
        let fast: Bool?? = textUTF8.withContiguousStorageIfAvailable { textBytes in
            suffixUTF8.withContiguousStorageIfAvailable { suffixBytes in
                memcmp(textBytes.baseAddress! + (textCount - suffixCount), suffixBytes.baseAddress!, suffixCount) == 0
            }
        }
        if let fast, let fast {
            return fast
        }
        return textUTF8.suffix(suffixCount).elementsEqual(suffixUTF8)
    }

    func uniqueCandidates(from candidates: [String]) -> [String] {
        candidates.uniquedTrimmedCandidates()
    }
}

extension KanaKanjiConverter {
    // 漢数字で始まり 2 文字目が ケ/ヶ の表層(二ケ所/六ヶ所/三ヶ日)。Sudachi では地名(および地名の断片)。
    // 数詞複合の表層(2か所/二か所/二箇所)はこの形にならない(か/箇/カ/ヵ を使う)
    static func isKanjiNumeralKePlaceNameFragment(_ candidate: String) -> Bool {
        let chars = Array(candidate)
        guard chars.count >= 3, "一二三四五六七八九十百千".contains(chars[0]) else {
            return false
        }
        return chars[1] == "ケ" || chars[1] == "ヶ"
    }
}
