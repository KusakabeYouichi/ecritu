import SwiftUI
import UIKit
import CoreFoundation
import Darwin

extension KeyboardViewController {
    func applyConverterFeatureFlagsFromSharedDefaults() {
        let historicalKanaAllowed = sharedBoolValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.historicalKanaCandidatesEnabled,
            fallback: false
        )
        kanaKanjiConverter.setHistoricalKanaSurfaceAllowed(historicalKanaAllowed)

        let iterationMarkAllowed = sharedBoolValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.iterationMarkCandidatesEnabled,
            fallback: false
        )
        kanaKanjiConverter.setIterationMarkSurfaceAllowed(iterationMarkAllowed)

        let katakanaEmphasisMode = ScriptVariantCandidateMode(
            rawValue: sharedStringValue(
                from: sharedDefaults,
                key: SharedDefaultsKeys.katakanaEmphasisCandidateMode,
                fallback: ScriptVariantCandidateMode.suppress.rawValue
            )
        ) ?? .suppress
        kanaKanjiConverter.setKatakanaEmphasisCandidateMode(katakanaEmphasisMode)

        let mixedScriptMode = ScriptVariantCandidateMode(
            rawValue: sharedStringValue(
                from: sharedDefaults,
                key: SharedDefaultsKeys.mixedScriptCandidateMode,
                fallback: ScriptVariantCandidateMode.suppress.rawValue
            )
        ) ?? .suppress
        kanaKanjiConverter.setMixedScriptCandidateMode(mixedScriptMode)

        // 旧字体・異体字の抑制(小分類ごと。人名で生きている異体字だけ初期設定オフ。2991)
        var variantCategories = Set<ScriptVariantSuppressionCategory>()
        for category in ScriptVariantSuppressionCategory.allCases {
            let fallback = ScriptVariantSuppressionCategory.defaultEnabled.contains(category)
            if sharedBoolValue(from: sharedDefaults, key: category.settingsKey, fallback: fallback) {
                variantCategories.insert(category)
            }
        }
        kanaKanjiConverter.setScriptVariantSuppressionCategories(variantCategories)

        // かなで書く言葉(仲間ごと。初期設定は 副詞(漢字も残す) 以外は抑制。3404、3552)
        var kanaSpellingSuppressed = Set<KanaSpellingCategory>()
        for category in KanaSpellingCategory.allCases
        where sharedBoolValue(from: sharedDefaults, key: category.settingsKey, fallback: category.suppressedByDefault) {
            kanaSpellingSuppressed.insert(category)
        }
        kanaKanjiConverter.setKanaSpellingSuppressedCategories(kanaSpellingSuppressed)

        // 名詞以外の熟字訓やそれに類するものの抑制(X.7。仲間ごと+よく使うものの例外。4073)。値の無い端末は、
        // 基準の初期設定と X.8 の[副詞]から決めた値(アプリが開かれたときに書く値と同じ決め方)
        let compoundReadingInitial = CompoundReadingInitialSetting.value(
            basePresetRawValue: sharedDefaults?.string(forKey: CompoundReadingInitialSetting.basePresetSettingsKey),
            kanaSpellingAdverbSuppressed: kanaSpellingSuppressed.contains(.adverb)
        )
        var compoundReadingSuppressed = Set<CompoundReadingCategory>()
        for category in CompoundReadingCategory.allCases
        where sharedBoolValue(
            from: sharedDefaults, key: category.settingsKey, fallback: compoundReadingInitial.categories.contains(category)
        ) {
            compoundReadingSuppressed.insert(category)
        }
        // [よく使うので例外にする(1)/(2)](添字 0 が (1))
        var keptCommonGroups = Set<Int>()
        for (index, key) in CompoundReadingTable.keepCommonSettingsKeys.enumerated()
        where sharedBoolValue(from: sharedDefaults, key: key, fallback: compoundReadingInitial.keptCommonGroups.contains(index + 1)) {
            keptCommonGroups.insert(index + 1)
        }
        kanaKanjiConverter.setCompoundReadingSuppression(categories: compoundReadingSuppressed, keptCommonGroups: keptCommonGroups)

        // 国旗・学習した絵文字も emoji 候補(C.1)に従う(3423)
        kanaKanjiConverter.setEmojiCandidatesEnabled(currentEmojiCandidateDisplayEnabled(from: sharedDefaults))
        // 記号・文字に紛れやすい絵文字の抑制(C.1、4135)
        kanaKanjiConverter.setSuppressedConfusableEmojiGroups(currentSuppressedConfusableEmojiGroups(from: sharedDefaults))

        // 同音の漢字による書きかえ(3422)。値が無い(アプリを開く前の更新直後)ときは 両方(前を先に。KanjiRewritePreference.existingInstallDefault)
        kanaKanjiConverter.setKanjiRewritePreference(
            KanjiRewritePreference.decode(sharedDefaults?.string(forKey: SharedDefaultsKeys.kanjiRewritePreference))
        )
        // 例外グループ(了解/回復/連想 等)。値が無い端末(この設定より前から使っている人)は オン(3611 以来の動作を守る)
        kanaKanjiConverter.setKanjiRewriteEverydayException(
            sharedBoolValue(
                from: sharedDefaults,
                key: SharedDefaultsKeys.kanjiRewriteEverydayException,
                fallback: true
            )
        )
        // 報告の後に常用漢字に加わった字の組(臆測/肝腎。X.10、3570)。値が無い端末は 両方(本来の漢字を先に)
        kanaKanjiConverter.setLateStandardizedRewritePreference(
            KanjiRewritePreference.decode(sharedDefaults?.string(forKey: SharedDefaultsKeys.lateStandardizedRewritePreference))
        )

        kanaKanjiConverter.setOrdinalMeKanjiPreferred(
            sharedBoolValue(
                from: sharedDefaults,
                key: SharedDefaultsKeys.ordinalMeKanjiPreferred,
                fallback: true
            )
        )
        kanaKanjiConverter.setKaCounterVariantPreference(
            KaCounterVariantPreference.decode(sharedDefaults?.string(forKey: SharedDefaultsKeys.kaCounterVariantPreference))
        )
        kanaKanjiConverter.setNumeralStylePreference(
            NumeralStylePreference.decode(sharedDefaults?.string(forKey: SharedDefaultsKeys.numeralStylePreference))
        )
        kanaKanjiConverter.setInflectionalKanaVariantPreference(
            InflectionalKanaVariantPreference.decode(sharedDefaults?.string(forKey: SharedDefaultsKeys.inflectionalKanaVariantPreference))
        )
        kanaKanjiConverter.setAdjectiveMeKanjiCandidatesEnabled(
            sharedBoolValue(
                from: sharedDefaults,
                key: SharedDefaultsKeys.adjectiveMeKanjiCandidatesEnabled,
                fallback: false
            )
        )
        // 形式名詞の 目 に め の候補も出す(X.13 のサブ項目。3790)。値が無い端末は組み込みの値(オン)
        kanaKanjiConverter.setFormalNounMeKanaCandidatesEnabled(
            sharedBoolValue(
                from: sharedDefaults,
                key: SharedDefaultsKeys.formalNounMeKanaCandidatesEnabled,
                fallback: true
            )
        )
        #if DEBUG
        // ワイン用語優先(デバッグ版専用。3805)。値が無い端末はオン
        kanaKanjiConverter.setWineTermPriorityEnabled(
            sharedBoolValue(from: sharedDefaults, key: WineTermPriority.sharedDefaultsKey, fallback: true)
        )
        #endif
        // サスペンド時スリム化(キャッシュ破棄+ページ返却)。既定オン(2640)
        isSuspendMemorySlimmingEnabled = sharedBoolValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.suspendMemorySlimmingEnabled,
            fallback: true
        )

        degreeSymbolStyle = DegreeSymbolStyle(
            sharedRawValue: sharedDefaults?.string(forKey: SharedDefaultsKeys.degreeSymbol)
        )

        // 汎用Latinサジェスト語彙(同梱頻度リスト)の言語別トグル。既定は全言語OFF。
        var latinLexiconLanguages: Set<String> = []
        let latinLexiconKeysByLanguage: [(String, String)] = [
            ("en", SharedDefaultsKeys.latinLexiconEnglishEnabled),
            ("fr", SharedDefaultsKeys.latinLexiconFrenchEnabled),
            ("de", SharedDefaultsKeys.latinLexiconGermanEnabled),
            ("it", SharedDefaultsKeys.latinLexiconItalianEnabled)
        ]
        for (language, key) in latinLexiconKeysByLanguage
        where sharedBoolValue(from: sharedDefaults, key: key, fallback: false) {
            latinLexiconLanguages.insert(language)
        }
        kanaKanjiStore.setGenericLatinLexiconEnabledLanguages(latinLexiconLanguages)
        // 有効言語の索引を先読みしておく(初回の欧文キーストロークでロード待ちが
        // 出ないように。ロードはロック外・再入無害なので競合しても二重計算どまり)。
        if !latinLexiconLanguages.isEmpty {
            let store = kanaKanjiStore
            DispatchQueue.global(qos: .utility).async {
                for language in latinLexiconLanguages {
                    _ = store.genericLatinLexiconIndex(language: language)
                }
            }
        }
    }

    func startObservingSettingsDidChange() {
        guard !isObservingSettingsDidChange else {
            return
        }

        let observer = Unmanaged.passUnretained(self).toOpaque()
        let name = SharedDefaultsKeys.settingsDidChangeDarwinNotificationName as CFString

        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observer,
            Self.settingsDidChangeDarwinCallback,
            name,
            nil,
            .deliverImmediately
        )

        isObservingSettingsDidChange = true
    }

    func stopObservingSettingsDidChange() {
        guard isObservingSettingsDidChange else {
            return
        }

        let observer = Unmanaged.passUnretained(self).toOpaque()
        let name = CFNotificationName(
            SharedDefaultsKeys.settingsDidChangeDarwinNotificationName as CFString
        )

        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observer,
            name,
            nil
        )

        isObservingSettingsDidChange = false
    }

    func keyboardInputModeName(_ mode: KeyboardInputMode) -> String {
        switch mode {
        case .kana:
            return "kana"
        case .number:
            return "number"
        case .latin:
            return "latin"
        case .emoji:
            return "emoji"
        case .formattedNumber:
            return "formattedNumber"
        }
    }

    func effectiveShortcutVocabularyForRender() -> [String] {
        switch memoryFailSafeProfile {
        case .normal:
            return kanaKanjiStore.shortcutVocabulary()
        case .elevated:
            return Array(kanaKanjiStore.shortcutVocabulary().prefix(20))
        case .critical:
            return []
        }
    }

    func handleSharedSettingsDidChange() {
        // 覚えた設定の値は、重い処理を控える状態でも必ず捨てる(次に読むときに新しい値になる)
        Self.invalidateSharedSettingsReadCache()
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }

            guard !self.shouldSuppressHeavyOperations(reason: "handleSharedSettingsDidChange") else {
                return
            }
            // 削除キーの数値のスイッチ(3334)をすぐ反映する(DEBUG のでばぐ表示。出荷版では何もしない)
            if KeyboardRootView.memoryPressureVisualizationEnabled {
                self.publishMemoryFootprintPeakForDebugDisplay()
            }

            self.updateMemoryFailSafeProfile(trigger: "handleSharedSettingsDidChange")

            self.updateKeyboardDiagnosticsHeartbeat(
                event: "共有設定変更通知を受信",
                appendLog: true
            )
            self.applyConverterFeatureFlagsFromSharedDefaults()
            // 学習リセットが混じっていたら先に「書き出さずに捨てる」を通す(2968)
            if !self.applyLearningResetIfNeeded(trigger: "handleSharedSettingsDidChange") {
                self.kanaKanjiConverter.clearSharedDataCaches()
            }
            self.invalidateSettledCandidatePresentation()

            if self.memoryFailSafeProfile == .critical {
                self.hasDeferredSharedSettingsCatchUp = true

                if !self.currentContactCandidateDisplayModeFromSharedDefaults().usesContacts {
                    self.clearContactCandidatesIfNeeded(refreshKeyboardState: false)
                }

                self.appendKeyboardDiagnosticsLog(
                    "criticalフェイルセーフで共有設定変更処理を軽量化 contactRefresh=skip refresh=async deferredCatchUp=true",
                    file: #fileID,
                    line: #line,
                    function: #function
                )
                self.refreshKeyboardStateAsync()
                return
            }

            self.hasDeferredSharedSettingsCatchUp = false
            // 通知を正常処理できた時点でキャッシュは破棄済み。世代カウンタを現在値に
            // 合わせ、次の viewWillAppear で二重破棄しないようにする。
            self.syncLastSeenSettingsChangeGeneration()
            self.refreshContactCandidatesIfNeeded(force: true)
            self.refreshKeyboardState(trigger: "settingsChanged")
        }
    }

    // 設定変更世代カウンタの現在値を「反映済み」として記録する。
    func syncLastSeenSettingsChangeGeneration() {
        guard let sharedDefaults else {
            return
        }
        Self.lastSeenSettingsChangeGeneration = sharedDefaults.integer(
            forKey: SharedDefaultsKeys.settingsChangeGeneration
        )
        Self.lastSeenLearningResetGeneration = sharedDefaults.integer(
            forKey: SharedDefaultsKeys.learningResetGeneration
        )
    }

    // 学習リセットが行われていたら、プロセス内の学習キャッシュを「書き出さずに」捨てる(2968)。
    // 通常の破棄(clearSharedDataCaches)は捨てる前に書き出すため、これを先に通さないと
    // リセット前の学習が共有領域へ書き戻り、リセットが取り消される。
    // 返り値: リセットを適用したか
    @discardableResult
    func applyLearningResetIfNeeded(trigger: String) -> Bool {
        guard let sharedDefaults else {
            return false
        }
        let generation = sharedDefaults.integer(
            forKey: SharedDefaultsKeys.learningResetGeneration
        )
        guard Self.lastSeenLearningResetGeneration >= 0 else {
            Self.lastSeenLearningResetGeneration = generation
            return false
        }
        guard generation != Self.lastSeenLearningResetGeneration else {
            return false
        }
        Self.lastSeenLearningResetGeneration = generation
        kanaKanjiConverter.applyLearningReset()
        appendKeyboardDiagnosticsLog(
            "学習リセットを反映(世代=\(generation)) trigger=\(trigger)",
            file: #fileID,
            line: #line,
            function: #function
        )
        return true
    }

    // サスペンド等で Darwin 通知を取りこぼした設定変更(学習リセット/追加語彙編集等)を、
    // 世代カウンタの変化で検知して共有データキャッシュを破棄する。変化が無ければ無コスト。
    // 高価な LM 点キャッシュ(wordLM/wordCosts)は clearSharedDataCaches の対象外なので、
    // コールド化(初回変換の大幅遅延)は起きない — 破棄されるのは学習/追加語彙と候補結果のみ。
    func applyMissedSharedSettingsChangeIfNeeded(trigger: String) {
        guard let sharedDefaults else {
            return
        }
        let generation = sharedDefaults.integer(
            forKey: SharedDefaultsKeys.settingsChangeGeneration
        )
        // 未初期化(セッション開始直後)は、フレッシュに defaults を読むため破棄不要。現在値に合わせる。
        guard Self.lastSeenSettingsChangeGeneration >= 0 else {
            Self.lastSeenSettingsChangeGeneration = generation
            return
        }
        guard generation != Self.lastSeenSettingsChangeGeneration else {
            return
        }
        Self.lastSeenSettingsChangeGeneration = generation
        Self.invalidateSharedSettingsReadCache()
        // 学習リセットが混じっていたら先に「書き出さずに捨てる」を通す(2968)
        if !applyLearningResetIfNeeded(trigger: trigger) {
            kanaKanjiConverter.clearSharedDataCaches()
        }
        appendKeyboardDiagnosticsLog(
            "取りこぼした設定変更を表示時に反映(世代=\(generation)) trigger=\(trigger)",
            file: #fileID,
            line: #line,
            function: #function
        )
    }

    // 設定の値の読み出しを覚えておく(3847)。画面の組み立て(makeRenderConfiguration)が共有の設定を約 50 回読み、
    // それが 1 打鍵に 2〜4 回走っていた。設定はコンテナーアプリが書くもので、打鍵の間には変わらない。
    // 捨てる時: 設定変更の知らせ(handleSharedSettingsDidChange)、取りこぼした変更の検出(applyMissedSharedSettingsChangeIfNeeded)、
    // キーボードを出すたび(viewWillAppear)。値が無いキーも『無い』として覚える(初期値で動く)
    private static let sharedSettingsReadCacheLock = NSLock()
    private static var sharedSettingsReadCache: [String: Any] = [:]

    static func invalidateSharedSettingsReadCache() {
        sharedSettingsReadCacheLock.lock()
        sharedSettingsReadCache.removeAll(keepingCapacity: true)
        sharedSettingsReadCacheLock.unlock()
    }

    // 覚えた値(無いキーは NSNull)。defaults が無いときは覚えない
    func cachedSharedSettingObject(from defaults: UserDefaults?, key: String) -> Any? {
        guard let defaults else {
            return nil
        }
        Self.sharedSettingsReadCacheLock.lock()
        let cached = Self.sharedSettingsReadCache[key]
        Self.sharedSettingsReadCacheLock.unlock()
        if let cached {
            return cached is NSNull ? nil : cached
        }
        let value = defaults.object(forKey: key)
        Self.sharedSettingsReadCacheLock.lock()
        Self.sharedSettingsReadCache[key] = value ?? NSNull()
        Self.sharedSettingsReadCacheLock.unlock()
        return value
    }

    func sharedStringValue(
        from defaults: UserDefaults?,
        key: String,
        fallback: String
    ) -> String {
        (cachedSharedSettingObject(from: defaults, key: key) as? String) ?? fallback
    }

    func sharedBoolValue(
        from defaults: UserDefaults?,
        key: String,
        fallback: Bool
    ) -> Bool {
        (cachedSharedSettingObject(from: defaults, key: key) as? Bool) ?? fallback
    }

    func sharedEnumValue<Value: RawRepresentable>(
        from defaults: UserDefaults?,
        key: String,
        fallback: Value
    ) -> Value where Value.RawValue == String {
        let rawValue = sharedStringValue(from: defaults, key: key, fallback: fallback.rawValue)
        return Value(rawValue: rawValue) ?? fallback
    }

    func sharedDoubleValue(
        from defaults: UserDefaults?,
        key: String,
        fallback: Double,
        range: ClosedRange<Double>
    ) -> Double {
        guard let number = cachedSharedSettingObject(from: defaults, key: key) as? NSNumber else {
            return fallback
        }

        return min(max(number.doubleValue, range.lowerBound), range.upperBound)
    }

    func sharedFlickGuideDisplayModeValue(
        from defaults: UserDefaults?,
        key: String
    ) -> FlickGuideDisplayMode {
        if let rawValue = cachedSharedSettingObject(from: defaults, key: key) as? String,
            let mode = FlickGuideDisplayMode(rawValue: rawValue) {
            return mode
        }

        return .fourDirections
    }

    func currentKanaKanjiCandidateSourceMode(from defaults: UserDefaults?) -> KanaKanjiCandidateSourceMode {
        sharedEnumValue(from: defaults, key: SharedDefaultsKeys.kanaKanjiCandidateSourceMode, fallback: .surface)
    }

    func currentContactCandidateDisplayMode(from defaults: UserDefaults?) -> ContactCandidateDisplayMode {
        sharedEnumValue(from: defaults, key: SharedDefaultsKeys.contactCandidateDisplayMode, fallback: .off)
    }

    // iOS 本体のユーザ辞書(écritu の追加語彙ではない)の候補表示
    func currentUserDictionaryCandidateDisplayMode(
        from defaults: UserDefaults?
    ) -> UserDictionaryCandidateDisplayMode {
        sharedEnumValue(from: defaults, key: SharedDefaultsKeys.userDictionaryCandidateDisplayMode, fallback: .on)
    }

    func currentEmojiCandidateDisplayEnabled(from defaults: UserDefaults?) -> Bool {
        sharedBoolValue(
            from: defaults,
            key: SharedDefaultsKeys.emojiCandidateDisplayEnabled,
            fallback: true
        )
    }

    // 記号・文字に紛れやすい絵文字のうち抑制するグループ(C.1、4135)。値が無いときは現代的初期設定(どちらも抑制)
    func currentSuppressedConfusableEmojiGroups(from defaults: UserDefaults?) -> Set<ConfusableEmojiGroup> {
        var groups = Set<ConfusableEmojiGroup>()
        if sharedBoolValue(from: defaults, key: SharedDefaultsKeys.lookalikeSymbolEmojisSuppressed, fallback: true) {
            groups.insert(.lookalikeSymbols)
        }
        if sharedBoolValue(from: defaults, key: SharedDefaultsKeys.buttonCharacterEmojisSuppressed, fallback: true) {
            groups.insert(.buttonCharacters)
        }
        return groups
    }

    func currentSuppressedConfusableEmojis(from defaults: UserDefaults?) -> Set<String> {
        ConfusableEmojiGroup.suppressedEmojis(for: currentSuppressedConfusableEmojiGroups(from: defaults))
    }

    func currentKaomojiCandidateDisplayEnabled(from defaults: UserDefaults?) -> Bool {
        sharedBoolValue(
            from: defaults,
            key: SharedDefaultsKeys.kaomojiCandidateDisplayEnabled,
            fallback: true
        )
    }

    func currentDelimiterAutoCommitCandidateIndex(from defaults: UserDefaults?) -> Int {
        let rawValue = sharedStringValue(
            from: defaults,
            key: SharedDefaultsKeys.delimiterAutoCommitCandidate,
            fallback: "one"
        )

        switch rawValue {
        case "one":
            return 1
        default:
            return 0
        }
    }

    func currentTemperatureUnit() -> TemperatureUnitPreference {
        if let rawValue = UserDefaults.standard.string(forKey: "AppleTemperatureUnit"),
            let unit = TemperatureUnitPreference.fromAppleTemperatureUnit(rawValue) {
            return unit
        }

        return Locale.autoupdatingCurrent.measurementSystem == .us ? .fahrenheit : .celsius
    }

    func currentKanaKanjiCandidateSourceModeFromSharedDefaults() -> KanaKanjiCandidateSourceMode {
        currentKanaKanjiCandidateSourceMode(
            from: sharedDefaults
        )
    }

    func currentContactCandidateDisplayModeFromSharedDefaults() -> ContactCandidateDisplayMode {
        currentContactCandidateDisplayMode(
            from: sharedDefaults
        )
    }

    func currentDelimiterAutoCommitCandidateIndexFromSharedDefaults() -> Int {
        currentDelimiterAutoCommitCandidateIndex(
            from: sharedDefaults
        )
    }

    func currentIdleCommitEnabled(from defaults: UserDefaults?) -> Bool {
        sharedBoolValue(
            from: defaults,
            key: SharedDefaultsKeys.idleCommitEnabled,
            fallback: false
        )
    }

    func currentIdleCommitInterval(from defaults: UserDefaults?) -> TimeInterval {
        sharedDoubleValue(
            from: defaults,
            key: SharedDefaultsKeys.idleCommitInterval,
            fallback: Self.idleCommitIntervalDefault,
            range: Self.idleCommitIntervalRange
        )
    }
}
