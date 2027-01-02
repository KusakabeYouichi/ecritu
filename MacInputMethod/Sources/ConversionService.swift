import EcrituConversion
import EcrituInput
import Foundation

/// 変換エンジンを包み、入力の状態機械(InputSession)へ候補を渡す。
/// 単文節と連文節の合流・提示の整え・後処理は共通パッケージの KanaKanjiConverter+CandidateAssembly にあり、iPhone 版と同じものを呼ぶ
final class ConversionService: ConversionProviding {
    /// 提示する候補の件数(iOS の effectiveKanaPresentationCandidateLimit の通常時)
    private static let presentationLimit = 24
    /// 単文節の候補を取る件数(iOS と同じ: max(提示の件数 × 2, 提示の件数 + 12))
    private static let singleCandidateLimit = max(
        presentationLimit * ExternalCandidateLimits.lookupMultiplier,
        presentationLimit + 12
    )

    /// 結果の覚え書きの件数の上限(超えたら全部捨てる)
    private static let memoLimit = 64

    private struct MemoKey: Hashable {
        let reading: String
        let precedingCharacter: Character?
        /// 直前のラテン文字の語(Mac)。連文節の文頭の文脈に使う
        let contextWord: String?

        init(reading: String, precedingText: String) {
            self.reading = reading
            precedingCharacter = precedingText.last
            // 語が直前の文字列の先頭まで続き、文字列が持てる長さいっぱいなら、語の途中で切れているかもしれないので使わない
            let word = KanaKanjiConverter.latinContextWord(in: precedingText)
            if let word, word.count == precedingText.count, precedingText.count >= InputSession.precedingTextLength {
                contextWord = nil
            } else {
                contextWord = word
            }
        }
    }

    private let converter: KanaKanjiConverter
    /// 結果の覚え書き。Backspace・選択中の伸縮・自動確定の判定で同じ読みを引き直すときの重複を省く。learn と設定の変更で全部捨てる
    private var memo: [MemoKey: [String]] = [:]
    /// 末尾に足したカタカナの候補(読み→カタカナ)。learn で、これを選んだ確定なら追加語彙に入れる。memoLock で守る
    private var offeredKatakanaCandidates: [String: String] = [:]
    /// memo を守る。短い間だけ取る
    private let memoLock = NSLock()
    /// 直前の learn が返した、学習前の状態(1 つだけ。converterLock で守る)
    private var lastLearningSnapshot: KanaKanjiStore.LearningUndoSnapshot?
    /// converter(エンジン)を守る。変換 1 回の間ずっと取る
    private let converterLock = NSLock()
    /// 変換の設定の置き場(学習と同じ suite)。suite 名が使えないときは nil で、設定は保存しない
    private let defaults: UserDefaults?
    /// 今の変換の設定。書くときは converterLock と memoLock の両方を取る。読むときはどちらか一方を取っていればよい
    /// (変換の最中は converterLock、設定画面などは memoLock)
    private var currentSettings: ConversionSettings

    /// appGroupID は UserDefaults の suite 名(学習と変換の設定の置き場)。containerDirectory はエンジンが同名の辞書を探す場所
    init(appGroupID: String, containerDirectory: URL) {
        KanaKanjiStore.sharedContainerURLOverride = containerDirectory
        // Mac 版だけの並びの直しを、変換が seed を引く前に入れる
        MacConversionAdditions.install()
        defaults = UserDefaults(suiteName: appGroupID)
        // エンジンが追加語彙を読む前に、出荷時の追加語彙を書き写す(iOS ではアプリが初めて起動したときに行なう)
        if let defaults {
            Self.seedInitialAjoutVocabulary(into: defaults, bundled: Self.bundledInitialAjoutVocabulary())
        }
        converter = KanaKanjiConverter(store: KanaKanjiStore(appGroupID: appGroupID))
        // 値の無い Mac は現代的初期設定(新規インストールの iOS と同じ値)
        currentSettings = defaults.map(ConversionSettings.init(defaults:)) ?? .contemporary
        currentSettings.apply(to: converter)
    }

    /// 今の変換の設定(どのスレッドからでも読める)
    var settings: ConversionSettings {
        memoLock.lock()
        defer { memoLock.unlock() }
        return currentSettings
    }

    /// 設定を変えてエンジンへ入れ、保存する。覚え書きは前の設定の結果なので捨てる。
    /// 裏で変換している最中なら、それが終わるのを待ってから入れる
    func updateSettings(_ newSettings: ConversionSettings) {
        converterLock.lock()
        defer { converterLock.unlock() }
        newSettings.apply(to: converter)
        memoLock.lock()
        currentSettings = newSettings
        memo.removeAll()
        memoLock.unlock()
        if let defaults {
            newSettings.save(to: defaults)
        }
    }

    /// M.1 変換中の削除キー: 最初の削除で全体をかなに戻すか(初期設定はオフ)。入力の動きの設定なので、エンジンには渡さない
    var deleteRevertsToKanaFirst: Bool {
        get { defaults?.bool(forKey: Self.deleteRevertsToKanaFirstKey) ?? false }
        set { defaults?.set(newValue, forKey: Self.deleteRevertsToKanaFirstKey) }
    }

    static let deleteRevertsToKanaFirstKey = "macDeleteRevertsToKanaFirst"

    func preload() {
        converterLock.lock()
        defer { converterLock.unlock() }
        converter.preloadSystemDictionaryIfNeeded()
        converter.preloadSharedDataCachesIfNeeded()
    }

    /// 起動時の自己検査用: 同梱の sqlite 辞書を開けているか
    var isSystemDictionaryOpen: Bool {
        !converter.store.isSystemDictionaryFallback()
    }

    /// 求め終わるまで待つ。メインスレッド(確定・候補の選択)と裏のスレッド(打鍵のたびのライヴ変換)の両方から呼ばれる
    func candidates(reading: String, precedingText: String) -> [String] {
        let key = MemoKey(reading: reading, precedingText: precedingText)
        if let memorized = memorized(key) {
            return memorized
        }
        // エンジンは 1 度に 1 つの変換だけ。裏で同じ読みを求めている最中なら、それを待って覚え書きから返す
        converterLock.lock()
        defer { converterLock.unlock() }
        if let memorized = memorized(key) {
            return memorized
        }
        let result = convert(reading: reading, precedingCharacter: key.precedingCharacter, contextWord: key.contextWord)
        memoLock.lock()
        if memo.count >= Self.memoLimit {
            memo.removeAll()
        }
        memo[key] = result
        memoLock.unlock()
        return result
    }

    /// 覚え書きにあるときだけ返す。エンジンを待たない(打鍵を待たせないため、converterLock は取らない)
    func cachedCandidates(reading: String, precedingText: String) -> [String]? {
        memorized(MemoKey(reading: reading, precedingText: precedingText))
    }

    /// chosen: 先頭でない候補を使う人が自分で選んだ確定。変換が記録して、次からどの表や設定の並びよりも先にする(4259)
    func learn(reading: String, candidate: String, chosen: Bool = false) {
        converterLock.lock()
        defer { converterLock.unlock() }
        // Shift で打ったカタカナを含む読みは学習しない(カタカナは打った人が決めた表記で、選んだ変換ではない。
        // ひらがなの読みで覚えると、ひらがなで打った きもの まで キモノ になる)。取り消しの的も残さない
        if reading.contains(where: { $0.unicodeScalars.contains { (0x30A1...0x30FA).contains($0.value) } }) {
            lastLearningSnapshot = nil
            return
        }
        // Mac が学習するのは候補を選んで確定したときと F7 のカタカナだけ(ライヴ変換の表示のままの確定は学習しない)。
        // どれも明示の選択なので、かな(読みそのまま)を選んだときも覚える(iPhone 版で候補の列からかなを選んだときと同じ。4139)
        lastLearningSnapshot = converter.learn(reading: reading, candidate: candidate, allowKanaIdentity: true, chosen: chosen)
        memoLock.lock()
        let offeredKatakana = offeredKatakanaCandidates[reading]
        memo.removeAll()
        offeredKatakanaCandidates.removeAll()
        memoLock.unlock()
        // 末尾に足したカタカナの候補を選んだ確定は、読み→カタカナを追加語彙に入れる(自分で登録した語として。iPhone 版と同じ)。
        // 1 字の読み(い→イ)は入れない。追加語彙は文の中で優遇され、1 字のカタカナが安い部品になる(4141)
        if offeredKatakana == candidate, KanaTextNormalizer.normalizedReading(reading).count >= 2,
            converter.store.addUserRegisteredAjoutEntry(reading: reading, surface: candidate) {
            converter.clearSharedDataCaches()
        }
    }

    /// 直前の learn を学習前に戻す。覚えていなければ(学習しなかった・取り消し済み)何もしない
    func undoLastLearning() {
        converterLock.lock()
        defer { converterLock.unlock() }
        if let snapshot = lastLearningSnapshot {
            converter.undoLearning(snapshot)
            lastLearningSnapshot = nil
        }
        memoLock.lock()
        memo.removeAll()
        memoLock.unlock()
    }

    /// 学習のリセットと変換のキャッシュの破棄(入力メニューの [学習をリセット…])。
    /// iOS の resetKanaKanjiLearning + applyLearningReset と同じく、保存した学習を消し、メモリ上の学習は書き出さずに捨てる
    /// (書き出すと、消した学習が戻る。2968)。変換の設定・追加語彙は残す
    func resetLearningAndCaches() {
        converterLock.lock()
        defer { converterLock.unlock() }
        if let defaults {
            defaults.removeObject(forKey: Self.learningScoresKey)
            defaults.removeObject(forKey: Self.learnedVocabularyKey)
            defaults.removeObject(forKey: ChosenSurfacesRecord.storageKey)
        }
        converter.applyLearningReset()
        converter.clearAllCaches()
        lastLearningSnapshot = nil
        memoLock.lock()
        memo.removeAll()
        memoLock.unlock()
    }

    /// 自分で登録した語(末尾のカタカナの候補を選んで追加語彙に入ったもの)。設定画面の一覧に出す
    func registeredWords() -> [RegisteredWord] {
        converterLock.lock()
        defer { converterLock.unlock() }
        return converter.store.userRegisteredAjoutEntries().map { RegisteredWord(reading: $0.reading, surface: $0.surface) }
    }

    /// 自分で登録した語を、追加語彙と学習から消す
    func removeRegisteredWord(_ word: RegisteredWord) {
        converterLock.lock()
        defer { converterLock.unlock() }
        guard converter.removeUserRegisteredAjoutEntry(reading: word.reading, surface: word.surface) else {
            return
        }
        // 直前の確定の取り消しで、消した語の学習が戻らないようにする
        lastLearningSnapshot = nil
        memoLock.lock()
        memo.removeAll()
        memoLock.unlock()
    }

    /// 学習の置き場のキー(エンジンの KanaKanjiStore と同じ名前。iOS の SettingsKeys と同じ)
    static let learningScoresKey = "kanaKanjiLearningScores"
    static let learnedVocabularyKey = "kanaKanjiLearnedVocabulary"

    /// 追加語彙と、出荷時の追加語彙を書き写した記録のキー(iOS の SettingsKeys と同じ名前。共通の手順の表から引く)
    static let ajoutVocabularyKey = SeededVocabularyMigration.initialAjoutVocabularyKeys.vocabulary
    static let initialAjoutResourceName = "InitialAjoutVocabMigration"
    static let initialAjoutAppliedSeedKey = SeededVocabularyMigration.initialAjoutVocabularyKeys.appliedSeed
    static let initialAjoutAppliedSignatureKey = SeededVocabularyMigration.initialAjoutVocabularyKeys.appliedSignature

    /// 出荷時の追加語彙(references/sacoche.plist から作る InitialAjoutVocabMigration.json)を、保存した追加語彙へ書き写す。
    /// 手順(中身が前回と同じなら何もしない・前回書き写して今は同梱に無い語だけ消す・保存してある語を先にする)は
    /// iPhone 版と共通の SeededVocabularyMigration にある。ここはつなぎだけ(入力メソッドの起動時に Mac の共有設定で呼ぶ)。
    /// 書き写した語は追加語彙なので、送り仮名などの設定より優先される(おこなう→行なう。ユーザ報告 2026-12-06)。
    /// Mac 版には追加語彙を手で足す画面がまだ無いので、iOS の初回だけの既知の撤回リストは要らない(初回の基準は空)
    static func seedInitialAjoutVocabulary(into defaults: UserDefaults, bundled: [String: [String]]) {
        SeededVocabularyMigration.run(
            defaults: defaults,
            bundled: bundled,
            keys: SeededVocabularyMigration.initialAjoutVocabularyKeys,
            firstRunRemovalBaseline: { _ in [:] }
        )
    }

    /// この束に同梱した出荷時の追加語彙
    static func bundledInitialAjoutVocabulary() -> [String: [String]] {
        guard let url = Bundle(for: ConversionService.self).url(
                forResource: initialAjoutResourceName, withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let value = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return [:]
        }
        return value
    }

    private func memorized(_ key: MemoKey) -> [String]? {
        memoLock.lock()
        defer { memoLock.unlock() }
        return memo[key]
    }

    /// typed は未確定の文字列。Shift で打ったカタカナを含むことがある(ここではキモノをぬいで)。エンジンにはひらがなの読みと、
    /// カタカナがあれば未確定の文字列(composingText)を渡し、カタカナの部分はカタカナのまま 1 語にする(iPhone 版と同じ。4056)
    private func convert(reading typed: String, precedingCharacter: Character?, contextWord: String?) -> [String] {
        let normalized = KanaTextNormalizer.normalizedReading(typed)
        let composingText: String? =
            KanaKanjiConverter.literalKatakanaRuns(composingText: typed, reading: normalized).isEmpty ? nil : typed
        let reading = composingText == nil ? typed : normalized
        let merged = mergedCandidates(
            reading: reading, composingText: composingText, precedingCharacter: precedingCharacter, contextWord: contextWord
        )
        // iOS と同じ位置(合流の後、提示の整えの前)で提示の件数に切る
        let withinLimit = Array(merged.candidates.prefix(Self.presentationLimit))
        // 短い読みの候補の続き(こう の 抗、かん の 艦/館 など。iPhone 版の 4099)。未確定がひらがなだけのときに、
        // 今までの列(24 件)は先頭にそのまま残し、後ろへ足す(合わせて 64 件まで)
        let overflowTail = composingText == nil && typed == reading
            ? converter.overflowCandidates(for: reading, systemCandidateMode: currentSettings.candidateSourceMode)
            : []
        let extended = SupplementaryCandidateMerger.appendingOverflowTail(
            to: withinLimit,
            converterCandidates: merged.candidates,
            overflowTail: overflowTail,
            totalLimit: ExternalCandidateLimits.overflowExtendedLimit
        )
        let presented = converter.candidatesForPresentation(
            from: extended,
            reading: reading,
            composingText: reading,
            multiClauseLeadingKana: merged.multiClauseLeadingKana
        )
        let processed = converter.contextOrderedCandidates(presented, reading: reading, precedingCharacter: precedingCharacter)

        var seen = Set<String>()
        var result = processed.filter { candidate in
            !Self.containsForbiddenCharacter(candidate) && seen.insert(candidate).inserted
        }
        if let composingText {
            // 後処理で足された候補も含め、カタカナの部分が残らない候補は出さない。最後の候補は打ったとおり
            result = KanaKanjiConverter.candidatesKeepingLiteralKatakana(result, composingText: composingText, reading: reading)
        }
        if !result.contains(typed) {
            result.append(typed)
        }
        // カタカナの候補(iPhone 版のカタカナのチップ。4127)。全部カタカナの形が列に無いときだけ、最後の かな の後ろに足す。
        // 選んで確定すると learn で追加語彙に入り、次からは変換候補の列に並ぶ。Shift で打ったカタカナを含むときは足さない
        if composingText == nil, let katakana = KatakanaCandidateChip.katakana(forReading: typed, candidates: result) {
            result.append(katakana)
            memoLock.lock()
            offeredKatakanaCandidates[typed] = katakana
            memoLock.unlock()
        }
        return result
    }

    // MARK: - 合流

    private func mergedCandidates(
        reading: String,
        composingText: String?,
        precedingCharacter: Character?,
        contextWord: String?
    ) -> (candidates: [String], multiClauseLeadingKana: Bool) {
        // X.1 かな漢字候補モード。converterLock の中なので、memoLock を取らずに読める
        let sourceMode = currentSettings.candidateSourceMode
        var single = converter.candidates(
            for: reading,
            limit: Self.singleCandidateLimit,
            systemCandidateMode: sourceMode
        )
        // カタカナで打った部分が残っていない単文節の候補(キモノ→着物)は出さない(iPhone 版の提示の層と同じ。4056)
        if let composingText {
            single = KanaKanjiConverter.candidatesKeepingLiteralKatakana(single, composingText: composingText, reading: reading)
        }
        let multiClause = converter.multiClauseCandidatesWithShortReadingFallback(
            for: reading,
            systemCandidateMode: sourceMode,
            precedingCharacter: precedingCharacter,
            precedingText: contextWord,
            composingText: composingText,
            singleIsEmpty: single.isEmpty
        )
        // 2 つめは、連文節エンジンが全かなを最良に選んだか(提示の整えで、かなを先頭に残す根拠になる)
        return (converter.mergedCandidates(multiClause: multiClause, single: single, reading: reading), multiClause.first == reading)
    }

    /// U+FF00...U+FFFD の文字を含むか(入力できない文字。候補ウインドウに出す列から落とす)
    static func containsForbiddenCharacter(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xFF00...0xFFFD).contains($0.value) }
    }
}

extension ConversionSettings {
    /// 値の無い・読めないキーは現代的初期設定の値にする(Mac 版は現代的初期設定で始める。基準の初期設定はまだ無い)
    init(defaults: UserDefaults) {
        self.init(fallback: .contemporary, basePresetRawValue: nil) { defaults.object(forKey: $0) }
    }
}

/// 自分で登録した語(読みと表記)
struct RegisteredWord: Identifiable, Hashable {
    let reading: String
    let surface: String
    var id: Self { self }
}
