import Foundation

/// 変換の設定(X.1〜X.15)。保存のキー・値の読み方・エンジンへの入れ方を iPhone 版のキーボードと Mac 版で共有する。
/// 設定を足すときは、ここの init(fallback:…)・save・apply の 3 か所を揃える(両方の版に同時に入る)。
/// 値が無いときの値だけは版ごとに違うので、fallback で渡す(iPhone 版 = existingInstall、Mac 版 = contemporary)
public struct ConversionSettings: Equatable {
    /// X.1 かな漢字候補モード(エンジンの設定ではなく、変換のたびに systemCandidateMode として渡す)
    public var candidateSourceMode: KanaKanjiCandidateSourceMode
    /// X.2 旧仮名遣い候補
    public var historicalKanaAllowed: Bool
    /// X.3 仮名の踊り字候補
    public var iterationMarkAllowed: Bool
    /// X.4 カタカナ強調表記の候補
    public var katakanaEmphasisMode: ScriptVariantCandidateMode
    /// X.5 交ぜ書きの候補
    public var mixedScriptMode: ScriptVariantCandidateMode
    /// X.6 旧字体・異体字の候補(入っている小分類を抑制する)
    public var suppressedScriptVariants: Set<ScriptVariantSuppressionCategory>
    /// X.7 名詞以外の熟字訓など(入っている仲間を抑制する)
    public var suppressedCompoundReadings: Set<CompoundReadingCategory>
    /// X.7 の[よく使うので例外にする(1)/(2)](入っている組 1・2 は抑制しない)
    public var keptCommonCompoundReadingGroups: Set<Int>
    /// X.8 その他かな書きすべき言葉(入っている仲間を抑制する)
    public var suppressedKanaSpellings: Set<KanaSpellingCategory>
    /// X.9 常用漢字による書きかえ
    public var kanjiRewrite: KanjiRewritePreference
    /// X.9 の例外(日常語は常用漢字を先に)
    public var kanjiRewriteEverydayException: Bool
    /// X.10 常用漢字による書きかえ(後に追加)
    public var lateStandardizedRewrite: KanjiRewritePreference
    /// X.11 助数詞の『か』の表記
    public var kaCounterVariants: KaCounterVariantPreference
    /// X.12 送り仮名の許容形
    public var inflectionalKanaVariants: InflectionalKanaVariantPreference
    /// X.13 序数化: 目(漢字)が先か
    public var ordinalMeKanjiPreferred: Bool
    /// X.13 形式名詞化: 形式名詞の『目』にひらがな『め』の候補も出すか
    public var formalNounMeKanaEnabled: Bool
    /// X.13 形状名詞化・傾向派生: 程度の『め』に漢字『目』の候補も出すか
    public var adjectiveMeKanjiEnabled: Bool
    /// X.14 数詞の表記
    public var numeralStyle: NumeralStylePreference
    /// X.15 カタカナ言葉のナカグロ(ロー・ギア)を付けた形が先か
    public var katakanaMiddleDotPreferred: Bool

    /// 現代的初期設定の値(iOS: App/ContentView+LogoMenu.swift の contemporaryPresetValues のうち X.1〜X.15)。
    /// 値の無い Mac はこれで動く
    public static let contemporary = ConversionSettings(
        candidateSourceMode: .surface,
        historicalKanaAllowed: false,
        iterationMarkAllowed: false,
        katakanaEmphasisMode: .suppress,
        mixedScriptMode: .suppress,
        suppressedScriptVariants: [.kyujitai, .itaiji, .ryakuji, .confusable, .lookalike],
        suppressedCompoundReadings: Set(CompoundReadingCategory.allCases),
        keptCommonCompoundReadingGroups: [1],
        suppressedKanaSpellings: [.adverb, .conjunction, .auxiliary, .formalNoun, .demonstrative],
        kanjiRewrite: .bothBeforeFirst,
        kanjiRewriteEverydayException: true,
        lateStandardizedRewrite: .bothBeforeFirst,
        kaCounterVariants: .conservative,
        inflectionalKanaVariants: .contemporary,
        ordinalMeKanjiPreferred: false,
        formalNounMeKanaEnabled: true,
        adjectiveMeKanjiEnabled: true,
        numeralStyle: .contemporaryDefault,
        katakanaMiddleDotPreferred: true
    )

    /// 値の無い iPhone(アプリを開く前の更新直後など)のキーボードが使う値。この設定より前から使っている人の動きを変えない側。
    /// X.7 の 2 つは init(fallback:…) が基準の初期設定と X.8 の[副詞]から決めるので、ここの値は使わない
    public static let existingInstall = ConversionSettings(
        candidateSourceMode: .surface,
        historicalKanaAllowed: false,
        iterationMarkAllowed: false,
        katakanaEmphasisMode: .suppress,
        mixedScriptMode: .suppress,
        suppressedScriptVariants: ScriptVariantSuppressionCategory.defaultEnabled,
        suppressedCompoundReadings: Set(CompoundReadingCategory.allCases),
        keptCommonCompoundReadingGroups: [1],
        suppressedKanaSpellings: Set(KanaSpellingCategory.allCases.filter(\.suppressedByDefault)),
        kanjiRewrite: .existingInstallDefault,
        kanjiRewriteEverydayException: true,
        lateStandardizedRewrite: .existingInstallDefault,
        kaCounterVariants: .default,
        inflectionalKanaVariants: .default,
        ordinalMeKanjiPreferred: true,
        formalNounMeKanaEnabled: true,
        adjectiveMeKanjiEnabled: false,
        numeralStyle: .strategicDefault,
        katakanaMiddleDotPreferred: false
    )

    /// 保存のキー。iOS の App/SettingsModels.swift の SettingsKeys(拡張側は SharedDefaultsKeys)と同じ文字列。
    /// X.6・X.7・X.8 の小分類のキーと X.7 の例外のキーはパッケージのもの(settingsKey、CompoundReadingTable.keepCommonSettingsKeys)を使う
    public enum Key {
        public static let candidateSourceMode = "kanaKanjiCandidateSourceMode"
        public static let historicalKana = "historicalKanaCandidatesEnabled"
        public static let iterationMark = "iterationMarkCandidatesEnabled"
        public static let katakanaEmphasis = "katakanaEmphasisCandidateMode"
        public static let mixedScript = "mazegakiCandidateMode"
        public static let kanjiRewrite = "kakikaePreference"
        public static let kanjiRewriteEverydayException = "kakikaeEverydayException"
        public static let lateStandardizedRewrite = "lateStandardizedRewritePreference"
        public static let kaCounterVariants = "kaCounterVariantPreference"
        public static let inflectionalKanaVariants = "okuriganaVariantPreference"
        public static let ordinalMeKanjiPreferred = "ordinalMeKanjiPreferred"
        public static let formalNounMeKana = "formalNounMeKanaCandidatesEnabled"
        public static let adjectiveMeKanji = "adjectiveMeKanjiCandidatesEnabled"
        public static let numeralStyle = "numeralStylePreference"
        public static let katakanaMiddleDotPreferred = "katakanaMiddleDotPreferred"
    }

    public init(
        candidateSourceMode: KanaKanjiCandidateSourceMode,
        historicalKanaAllowed: Bool,
        iterationMarkAllowed: Bool,
        katakanaEmphasisMode: ScriptVariantCandidateMode,
        mixedScriptMode: ScriptVariantCandidateMode,
        suppressedScriptVariants: Set<ScriptVariantSuppressionCategory>,
        suppressedCompoundReadings: Set<CompoundReadingCategory>,
        keptCommonCompoundReadingGroups: Set<Int>,
        suppressedKanaSpellings: Set<KanaSpellingCategory>,
        kanjiRewrite: KanjiRewritePreference,
        kanjiRewriteEverydayException: Bool,
        lateStandardizedRewrite: KanjiRewritePreference,
        kaCounterVariants: KaCounterVariantPreference,
        inflectionalKanaVariants: InflectionalKanaVariantPreference,
        ordinalMeKanjiPreferred: Bool,
        formalNounMeKanaEnabled: Bool,
        adjectiveMeKanjiEnabled: Bool,
        numeralStyle: NumeralStylePreference,
        katakanaMiddleDotPreferred: Bool
    ) {
        self.candidateSourceMode = candidateSourceMode
        self.historicalKanaAllowed = historicalKanaAllowed
        self.iterationMarkAllowed = iterationMarkAllowed
        self.katakanaEmphasisMode = katakanaEmphasisMode
        self.mixedScriptMode = mixedScriptMode
        self.suppressedScriptVariants = suppressedScriptVariants
        self.suppressedCompoundReadings = suppressedCompoundReadings
        self.keptCommonCompoundReadingGroups = keptCommonCompoundReadingGroups
        self.suppressedKanaSpellings = suppressedKanaSpellings
        self.kanjiRewrite = kanjiRewrite
        self.kanjiRewriteEverydayException = kanjiRewriteEverydayException
        self.lateStandardizedRewrite = lateStandardizedRewrite
        self.kaCounterVariants = kaCounterVariants
        self.inflectionalKanaVariants = inflectionalKanaVariants
        self.ordinalMeKanjiPreferred = ordinalMeKanjiPreferred
        self.formalNounMeKanaEnabled = formalNounMeKanaEnabled
        self.adjectiveMeKanjiEnabled = adjectiveMeKanjiEnabled
        self.numeralStyle = numeralStyle
        self.katakanaMiddleDotPreferred = katakanaMiddleDotPreferred
    }

    /// 保存した値を読む。savedValue は保存のキーの値を返す(iPhone 版は覚えた値、Mac 版は UserDefaults から引く)。
    /// 値が無い・読めないときは、そのキーだけ fallback の値にする。
    /// basePresetRawValue は基準の初期設定(CompoundReadingInitialSetting.basePresetSettingsKey の値)。無い版は nil
    public init(fallback base: ConversionSettings, basePresetRawValue: String?, savedValue: (String) -> Any?) {
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            savedValue(key) as? Bool ?? fallback
        }
        func string(_ key: String) -> String? {
            savedValue(key) as? String
        }

        candidateSourceMode = string(Key.candidateSourceMode).flatMap(KanaKanjiCandidateSourceMode.init(rawValue:))
            ?? base.candidateSourceMode
        historicalKanaAllowed = bool(Key.historicalKana, base.historicalKanaAllowed)
        iterationMarkAllowed = bool(Key.iterationMark, base.iterationMarkAllowed)
        katakanaEmphasisMode = string(Key.katakanaEmphasis).flatMap(ScriptVariantCandidateMode.init(rawValue:))
            ?? base.katakanaEmphasisMode
        mixedScriptMode = string(Key.mixedScript).flatMap(ScriptVariantCandidateMode.init(rawValue:))
            ?? base.mixedScriptMode
        suppressedScriptVariants = Set(ScriptVariantSuppressionCategory.allCases.filter { category in
            bool(category.settingsKey, base.suppressedScriptVariants.contains(category))
        })
        suppressedKanaSpellings = Set(KanaSpellingCategory.allCases.filter { category in
            bool(category.settingsKey, base.suppressedKanaSpellings.contains(category))
        })
        // X.7 の値が無いときは、基準の初期設定と X.8 の[副詞]から決める(オフにしていた人は 4 つともオフ・例外は 2 つとも。
        // 流石/沢山 など X.8 の[副詞]から移した語の漢字を残す)。アプリが開かれたときに書く値と同じ決め方
        let compoundInitial = CompoundReadingInitialSetting.value(
            basePresetRawValue: basePresetRawValue, kanaSpellingAdverbSuppressed: suppressedKanaSpellings.contains(.adverb)
        )
        suppressedCompoundReadings = Set(CompoundReadingCategory.allCases.filter { category in
            bool(category.settingsKey, compoundInitial.categories.contains(category))
        })
        keptCommonCompoundReadingGroups = Set(CompoundReadingTable.keepCommonSettingsKeys.enumerated().compactMap { index, key in
            bool(key, compoundInitial.keptCommonGroups.contains(index + 1)) ? index + 1 : nil
        })
        kanjiRewrite = string(Key.kanjiRewrite).flatMap(KanjiRewritePreference.init(rawValue:)) ?? base.kanjiRewrite
        kanjiRewriteEverydayException = bool(Key.kanjiRewriteEverydayException, base.kanjiRewriteEverydayException)
        lateStandardizedRewrite = string(Key.lateStandardizedRewrite).flatMap(KanjiRewritePreference.init(rawValue:))
            ?? base.lateStandardizedRewrite
        kaCounterVariants = string(Key.kaCounterVariants).flatMap(Self.decodedKaCounterVariants) ?? base.kaCounterVariants
        inflectionalKanaVariants = string(Key.inflectionalKanaVariants).flatMap(Self.decodedInflectionalKanaVariants)
            ?? base.inflectionalKanaVariants
        ordinalMeKanjiPreferred = bool(Key.ordinalMeKanjiPreferred, base.ordinalMeKanjiPreferred)
        formalNounMeKanaEnabled = bool(Key.formalNounMeKana, base.formalNounMeKanaEnabled)
        adjectiveMeKanjiEnabled = bool(Key.adjectiveMeKanji, base.adjectiveMeKanjiEnabled)
        numeralStyle = string(Key.numeralStyle).flatMap(NumeralStylePreference.init(rawValue:)) ?? base.numeralStyle
        katakanaMiddleDotPreferred = bool(Key.katakanaMiddleDotPreferred, base.katakanaMiddleDotPreferred)
    }

    /// iOS のアプリが書くのと同じキー・同じ形で書く(真偽は Bool、選択肢は rawValue、X.11・X.12 は encoded)
    public func save(to defaults: UserDefaults) {
        defaults.set(candidateSourceMode.rawValue, forKey: Key.candidateSourceMode)
        defaults.set(historicalKanaAllowed, forKey: Key.historicalKana)
        defaults.set(iterationMarkAllowed, forKey: Key.iterationMark)
        defaults.set(katakanaEmphasisMode.rawValue, forKey: Key.katakanaEmphasis)
        defaults.set(mixedScriptMode.rawValue, forKey: Key.mixedScript)
        for category in ScriptVariantSuppressionCategory.allCases {
            defaults.set(suppressedScriptVariants.contains(category), forKey: category.settingsKey)
        }
        for category in CompoundReadingCategory.allCases {
            defaults.set(suppressedCompoundReadings.contains(category), forKey: category.settingsKey)
        }
        for (index, key) in CompoundReadingTable.keepCommonSettingsKeys.enumerated() {
            defaults.set(keptCommonCompoundReadingGroups.contains(index + 1), forKey: key)
        }
        for category in KanaSpellingCategory.allCases {
            defaults.set(suppressedKanaSpellings.contains(category), forKey: category.settingsKey)
        }
        defaults.set(kanjiRewrite.rawValue, forKey: Key.kanjiRewrite)
        defaults.set(kanjiRewriteEverydayException, forKey: Key.kanjiRewriteEverydayException)
        defaults.set(lateStandardizedRewrite.rawValue, forKey: Key.lateStandardizedRewrite)
        defaults.set(kaCounterVariants.encoded, forKey: Key.kaCounterVariants)
        defaults.set(inflectionalKanaVariants.encoded, forKey: Key.inflectionalKanaVariants)
        defaults.set(ordinalMeKanjiPreferred, forKey: Key.ordinalMeKanjiPreferred)
        defaults.set(formalNounMeKanaEnabled, forKey: Key.formalNounMeKana)
        defaults.set(adjectiveMeKanjiEnabled, forKey: Key.adjectiveMeKanji)
        defaults.set(numeralStyle.rawValue, forKey: Key.numeralStyle)
        defaults.set(katakanaMiddleDotPreferred, forKey: Key.katakanaMiddleDotPreferred)
    }

    /// エンジンへ入れる(X.1 を除く。X.1 は変換のたびに渡す)
    public func apply(to converter: KanaKanjiConverter) {
        converter.setHistoricalKanaSurfaceAllowed(historicalKanaAllowed)
        converter.setIterationMarkSurfaceAllowed(iterationMarkAllowed)
        converter.setKatakanaEmphasisCandidateMode(katakanaEmphasisMode)
        converter.setMixedScriptCandidateMode(mixedScriptMode)
        converter.setScriptVariantSuppressionCategories(suppressedScriptVariants)
        converter.setKanaSpellingSuppressedCategories(suppressedKanaSpellings)
        converter.setCompoundReadingSuppression(
            categories: suppressedCompoundReadings, keptCommonGroups: keptCommonCompoundReadingGroups
        )
        converter.setKanjiRewritePreference(kanjiRewrite)
        converter.setKanjiRewriteEverydayException(kanjiRewriteEverydayException)
        converter.setLateStandardizedRewritePreference(lateStandardizedRewrite)
        converter.setOrdinalMeKanjiPreferred(ordinalMeKanjiPreferred)
        converter.setKaCounterVariantPreference(kaCounterVariants)
        converter.setNumeralStylePreference(numeralStyle)
        converter.setKatakanaMiddleDotPreferred(katakanaMiddleDotPreferred)
        converter.setInflectionalKanaVariantPreference(inflectionalKanaVariants)
        converter.setAdjectiveMeKanjiCandidatesEnabled(adjectiveMeKanjiEnabled)
        converter.setFormalNounMeKanaCandidatesEnabled(formalNounMeKanaEnabled)
    }

    /// X.11 の保存値を読む。読み方は decode。表記を1つも読めない値は読めないものとして nil
    /// (decode はそのとき全部オフの並びを返すので、そのまま使うと候補から『か』の表記が全部消える)
    private static func decodedKaCounterVariants(_ encoded: String) -> KaCounterVariantPreference? {
        let recognizesAnyVariant = encoded.split(separator: ",").contains { token in
            let raw = token.hasPrefix("-") ? String(token.dropFirst()) : String(token)
            // 旧形式(表記そのもの。"か" など)も decode は受け付ける
            return KaCounterVariant(rawValue: raw) != nil
                || KaCounterVariant.allCases.contains { String($0.character) == raw }
        }
        return recognizesAnyVariant ? KaCounterVariantPreference.decode(encoded) : nil
    }

    /// X.12 の保存値を読む。読み方は decode。グループを1つも読めない値は読めないものとして nil
    /// (decode はそのとき戦略的初期設定の値を返す)
    private static func decodedInflectionalKanaVariants(_ encoded: String) -> InflectionalKanaVariantPreference? {
        let recognizesAnyGroup = encoded.split(separator: ",").contains { token in
            let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
            return parts.count == 2
                && InflectionalKanaVariantGroup(rawValue: parts[0]) != nil
                && InflectionalKanaVariantMode(rawValue: parts[1]) != nil
        }
        return recognizesAnyGroup ? InflectionalKanaVariantPreference.decode(encoded) : nil
    }
}
