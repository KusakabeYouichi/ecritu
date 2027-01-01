import SwiftUI
import Contacts
#if os(iOS)
import UIKit
#endif

struct ContentView: View {
    static let sharedDefaults = UserDefaults(suiteName: SettingsKeys.appGroupID)
    private static let editionUpdatedAtRaw: String = "20270101235152"
    static let diagnosticsTimestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static let contactFetchKeys: [CNKeyDescriptor] = [
        CNContactGivenNameKey as CNKeyDescriptor,
        CNContactMiddleNameKey as CNKeyDescriptor,
        CNContactFamilyNameKey as CNKeyDescriptor,
        CNContactNicknameKey as CNKeyDescriptor,
        CNContactOrganizationNameKey as CNKeyDescriptor,
        CNContactPhoneticOrganizationNameKey as CNKeyDescriptor,
        CNContactPhoneticGivenNameKey as CNKeyDescriptor,
        CNContactPhoneticMiddleNameKey as CNKeyDescriptor,
        CNContactPhoneticFamilyNameKey as CNKeyDescriptor
    ]

    static let editionNumberText: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let editionNumber = (info["CFBundleVersion"] as? String) ?? "?"

        if let dateText = editionDateText(from: editionUpdatedAtRaw) {
            return "édition n°\(editionNumber) (\(dateText))"
        }

        return "édition n°\(editionNumber)"
    }()

    @AppStorage(
        SettingsKeys.directionProfile,
        store: Self.sharedDefaults
    )
    private var directionProfileRawValue: String = DirectionOption.ecritu.rawValue

    @AppStorage(
        SettingsKeys.kanaLayoutMode,
        store: Self.sharedDefaults
    )
    private var kanaLayoutModeRawValue: String = KanaLayoutOption.fiveByTwo.rawValue

    @AppStorage(
        SettingsKeys.landscapeCandidateSide,
        store: Self.sharedDefaults
    )
    private var landscapeCandidateSideRawValue: String = LandscapeCandidateSideOption.left.rawValue

    @AppStorage(
        SettingsKeys.landscapeNumberPaneSide,
        store: Self.sharedDefaults
    )
    private var landscapeNumberPaneSideRawValue: String = LandscapeCandidateSideOption.left.rawValue

    @AppStorage(
        SettingsKeys.landscapeLatinSuggestionMode,
        store: Self.sharedDefaults
    )
    private var landscapeLatinSuggestionModeRawValue: String = LandscapeLatinSuggestionModeOption.sidebar.rawValue

    @AppStorage(
        SettingsKeys.padPortraitColumnOrder,
        store: Self.sharedDefaults
    )
    private var padPortraitColumnOrderRawValue: String = PadColumnOrder.standardEncoded

    @AppStorage(
        SettingsKeys.padLandscapeColumnOrder,
        store: Self.sharedDefaults
    )
    private var padLandscapeColumnOrderRawValue: String = PadColumnOrder.standardEncoded

    @AppStorage(
        SettingsKeys.kanaModifierPlacement,
        store: Self.sharedDefaults
    )
    private var kanaModifierPlacementRawValue: String = KanaModifierPlacementOption.prefix.rawValue

    @AppStorage(
        SettingsKeys.latinLayoutMode,
        store: Self.sharedDefaults
    )
    private var latinLayoutModeRawValue: String = LatinLayoutOption.azerty.rawValue

    @AppStorage(
        SettingsKeys.numberLayoutMode,
        store: Self.sharedDefaults
    )
    private var numberLayoutModeRawValue: String = NumberLayoutOption.calculette.rawValue

    @AppStorage(
        SettingsKeys.formattedNumberKeypadLayout,
        store: Self.sharedDefaults
    )
    private var formattedNumberKeypadLayoutRawValue: String = FormattedNumberKeypadOption.calculette.rawValue

    @AppStorage(
        SettingsKeys.dateFormatStyle,
        store: Self.sharedDefaults
    )
    private var dateFormatStyleRawValue: String = DateFormatStyleOption.japanese.rawValue

    @AppStorage(
        SettingsKeys.numberThousandsSeparator,
        store: Self.sharedDefaults
    )
    private var numberThousandsSeparatorRawValue: String = ThousandsSeparatorOption.space.rawValue

    @AppStorage(
        SettingsKeys.numberDecimalSeparator,
        store: Self.sharedDefaults
    )
    private var numberDecimalSeparatorRawValue: String = DecimalSeparatorOption.dot.rawValue

    @AppStorage(
        SettingsKeys.numberGroupFourDigits,
        store: Self.sharedDefaults
    )
    private var numberGroupFourDigits: Bool = false

    @AppStorage(
        SettingsKeys.numberUnitProductSeparator,
        store: Self.sharedDefaults
    )
    private var numberUnitProductSeparatorRawValue: String = UnitProductSeparatorOption.middleDot.rawValue

    @AppStorage(
        SettingsKeys.numberLitreSymbol,
        store: Self.sharedDefaults
    )
    private var numberLitreSymbolRawValue: String = LitreSymbolOption.small.rawValue

    @AppStorage(
        SettingsKeys.degreeSymbol,
        store: Self.sharedDefaults
    )
    private var degreeSymbolRawValue: String = DegreeSymbolOption.composed.rawValue

    @AppStorage(
        SettingsKeys.quotationStyles,
        store: Self.sharedDefaults
    )
    private var quotationStylesRawValue: String = QuotationStyleOption.defaultRawValue

    @AppStorage(
        SettingsKeys.calendarWeekStart,
        store: Self.sharedDefaults
    )
    private var calendarWeekStartRawValue: String = CalendarWeekStartOption.monday.rawValue

    @AppStorage(
        SettingsKeys.calendarWeekdayLanguage,
        store: Self.sharedDefaults
    )
    private var calendarWeekdayLanguageRawValue: String = CalendarWeekdayLanguageOption.french.rawValue

    @AppStorage(
        SettingsKeys.calendarSundayColor,
        store: Self.sharedDefaults
    )
    private var calendarSundayColorRawValue: String = CalendarDayColorOption.dic156.rawValue

    @AppStorage(
        SettingsKeys.calendarFridayColor,
        store: Self.sharedDefaults
    )
    private var calendarFridayColorRawValue: String = CalendarDayColorOption.off.rawValue

    @AppStorage(
        SettingsKeys.calendarSaturdayColor,
        store: Self.sharedDefaults
    )
    private var calendarSaturdayColorRawValue: String = CalendarDayColorOption.off.rawValue

    @AppStorage(
        SettingsKeys.basicSymbolOrder,
        store: Self.sharedDefaults
    )
    private var basicSymbolOrderRawValue: String = BasicSymbolOrderOption.ascii.rawValue

    @AppStorage(
        SettingsKeys.accentPalette,
        store: Self.sharedDefaults
    )
    private var accentPaletteRawValue: String = AccentColorOption.emeraude.rawValue

    @AppStorage(
        SettingsKeys.keyboardBackgroundTheme,
        store: Self.sharedDefaults
    )
    private var keyboardBackgroundThemeRawValue: String = KeyboardBackgroundThemeOption.bleu.rawValue

    // 候補の文字(V.3。3644)。組み込みの標準値は 16pt(戦略的と同じ。この設定より前の見た目)
    @AppStorage(SettingsKeys.candidateFontStyle, store: Self.sharedDefaults)
    private var candidateFontStyleRawValue: String = CandidateFontStyleOption.semibold16.rawValue

    @AppStorage(
        SettingsKeys.kanaFlickGuideDisplayMode,
        store: Self.sharedDefaults
    )
    private var kanaFlickGuideDisplayModeRawValue: String = FlickGuideDisplayOption.fourDirections.rawValue

    @AppStorage(
        SettingsKeys.latinFlickGuideDisplayMode,
        store: Self.sharedDefaults
    )
    private var latinFlickGuideDisplayModeRawValue: String = FlickGuideDisplayOption.fourDirections.rawValue

    @AppStorage(
        SettingsKeys.numberFlickGuideDisplayMode,
        store: Self.sharedDefaults
    )
    private var numberFlickGuideDisplayModeRawValue: String = FlickGuideDisplayOption.fourDirections.rawValue

    @AppStorage(
        SettingsKeys.modifierFlickGuideDisplayMode,
        store: Self.sharedDefaults
    )
    private var modifierFlickGuideDisplayModeRawValue: String = FlickGuideDisplayOption.fourDirections.rawValue

    @AppStorage(
        SettingsKeys.keyRepeatInitialDelay,
        store: Self.sharedDefaults
    )
    private var keyRepeatInitialDelay: Double = RepeatSettings.initialDelayDefault

    @AppStorage(
        SettingsKeys.keyRepeatInterval,
        store: Self.sharedDefaults
    )
    private var keyRepeatInterval: Double = RepeatSettings.intervalDefault

    @AppStorage(
        SettingsKeys.idleCommitEnabled,
        store: Self.sharedDefaults
    )
    private var idleCommitEnabled: Bool = IdleCommitSettings.enabledDefault

    @AppStorage(
        SettingsKeys.idleCommitInterval,
        store: Self.sharedDefaults
    )
    private var idleCommitInterval: Double = IdleCommitSettings.intervalDefault

    @AppStorage(
        SettingsKeys.composingTextStyle,
        store: Self.sharedDefaults
    )
    private var composingTextStyleRawValue: String = ComposingTextStyleOption.ecritu.rawValue

    // T.4 モード切り替えキーの割り当て。初期値は builtInDefaultValues と同じ式にする(3242)
    @AppStorage(
        SettingsKeys.leftModeSwitchNumberKeyRightFlickAction,
        store: Self.sharedDefaults
    )
    private var leftModeSwitchNumberKeyRightFlickActionRawValue: String = KanaModeSwitcherActionOption.formattedNumber.rawValue

    @AppStorage(
        SettingsKeys.leftModeSwitchLatinKeyRightFlickAction,
        store: Self.sharedDefaults
    )
    private var leftModeSwitchLatinKeyRightFlickActionRawValue: String = KanaModeSwitcherActionOption.emoji.rawValue

    @AppStorage(
        SettingsKeys.leftModeSwitchKanaKeyRightFlickAction,
        store: Self.sharedDefaults
    )
    private var leftModeSwitchKanaKeyRightFlickActionRawValue: String = KanaModeSwitcherActionOption.kanjiRadical.rawValue

    @AppStorage(
        SettingsKeys.kanaModeSwitcherTapAction,
        store: Self.sharedDefaults
    )
    private var kanaModeSwitcherTapActionRawValue: String = KanaModeSwitcherActionOption.emoji.rawValue

    @AppStorage(
        SettingsKeys.kanaModeSwitcherRightFlickAction,
        store: Self.sharedDefaults
    )
    private var kanaModeSwitcherRightFlickActionRawValue: String = KanaModeSwitcherActionOption.kaomoji.rawValue

    @AppStorage(
        SettingsKeys.compactKeyboardSwitchKeyRightFlickAction,
        store: Self.sharedDefaults
    )
    private var compactKeyboardSwitchKeyRightFlickActionRawValue: String = KanaModeSwitcherActionOption.kaomoji.rawValue

    @AppStorage(
        SettingsKeys.compactKeyboardSwitchKeyUpFlickAction,
        store: Self.sharedDefaults
    )
    private var compactKeyboardSwitchKeyUpFlickActionRawValue: String = KanaModeSwitcherActionOption.symbols.rawValue

    @AppStorage(
        SettingsKeys.kanaPostModifierEmptyTapAction,
        store: Self.sharedDefaults
    )
    private var kanaPostModifierEmptyTapActionRawValue: String = KanaPostModifierEmptyTapActionOption.default.rawValue

    @AppStorage(
        SettingsKeys.kanaPostModifierEmptyTapKaomojiCategory,
        store: Self.sharedDefaults
    )
    private var kanaPostModifierEmptyTapKaomojiCategoryID: String = KaomojiCategoryChoice.defaultID

    @AppStorage(
        SettingsKeys.kanaPostModifierEmptyTapEmojiCategory,
        store: Self.sharedDefaults
    )
    private var kanaPostModifierEmptyTapEmojiCategoryID: String = EmojiCategoryChoice.defaultID

    @AppStorage(
        SettingsKeys.kanaPostModifierEmptyTapSymbolCategory,
        store: Self.sharedDefaults
    )
    private var kanaPostModifierEmptyTapSymbolCategoryID: String = SymbolCategoryChoice.defaultID

    @AppStorage(
        SettingsKeys.kanaPostModifierFlickDakutenEnabled,
        store: Self.sharedDefaults
    )
    private var kanaPostModifierFlickDakutenEnabled = true

    @AppStorage(
        SettingsKeys.kanaYaBracketStyle,
        store: Self.sharedDefaults
    )
    private var kanaYaBracketStyleRawValue: String = KanaYaBracketOption.doubleCorner.rawValue

    @AppStorage(
        SettingsKeys.delimiterAutoCommitCandidate,
        store: Self.sharedDefaults
    )
    private var delimiterAutoCommitCandidateRawValue: String = DelimiterAutoCommitCandidateOption.one.rawValue

    @AppStorage(
        SettingsKeys.kanaKanjiCandidateSourceMode,
        store: Self.sharedDefaults
    )
    private var kanaKanjiCandidateSourceModeRawValue: String = KanaKanjiCandidateSourceModeOption.surface.rawValue

    @AppStorage(
        SettingsKeys.userDictionaryCandidateDisplayMode,
        store: Self.sharedDefaults
    )
    private var userDictionaryCandidateDisplayModeRawValue: String = UserDictionaryCandidateDisplayModeOption.on.rawValue

    @AppStorage(
        SettingsKeys.shortcutVocabularyRecentsFirst,
        store: Self.sharedDefaults
    )
    private var shortcutVocabularyRecentsFirst = true

    @AppStorage(
        SettingsKeys.contactCandidateDisplayMode,
        store: Self.sharedDefaults
    )
    // 既定はオフ(2785): 初回起動でいきなり連絡先の許可ダイアログが出ないように。オンにした操作の
    // onChange だけが requestContactsAccessIfNeededInBackground を呼ぶ(ガイドライン 5.1.1)
    var contactCandidateDisplayModeRawValue: String = ContactCandidateDisplayModeOption.off.rawValue

    @AppStorage(
        SettingsKeys.emojiCandidateDisplayEnabled,
        store: Self.sharedDefaults
    )
    private var emojiCandidateDisplayEnabled = true

    @AppStorage(
        SettingsKeys.radicalStrokeCountStyle,
        store: Self.sharedDefaults
    )
    private var radicalStrokeCountStyleRawValue: String = ""

    @AppStorage(
        SettingsKeys.ordinalMeKanjiPreferred,
        store: Self.sharedDefaults
    )
    private var ordinalMeKanjiPreferred = true

    @AppStorage(
        SettingsKeys.kaCounterVariantPreference,
        store: Self.sharedDefaults
    )
    private var kaCounterVariantPreferenceRawValue: String = KaCounterVariantPreference.default.encoded

    @AppStorage(
        SettingsKeys.numeralStylePreference,
        store: Self.sharedDefaults
    )
    private var numeralStylePreferenceRawValue: String = NumeralStylePreference.strategicDefault.rawValue

    // ナカグロでつなぐカタカナ言葉(ロー・ギア)を、ナカグロ付きで先に出す(X.15、4229)
    @AppStorage(SettingsKeys.katakanaMiddleDotPreferred, store: Self.sharedDefaults)
    private var katakanaMiddleDotPreferred: Bool = true

    @AppStorage(
        SettingsKeys.inflectionalKanaVariantPreference,
        store: Self.sharedDefaults
    )
    private var inflectionalKanaVariantPreferenceRawValue: String = InflectionalKanaVariantPreference.default.encoded

    @AppStorage(SettingsKeys.kanjiRewritePreference, store: Self.sharedDefaults)
    private var kanjiRewritePreferenceRawValue: String = KanjiRewritePreference.strategicDefault.rawValue

    // 書きかえの例外グループ(了解/了承/回復/連想 等)を設定にかかわらず常用漢字先にする。戦略的初期設定はオフ(3644)
    @AppStorage(SettingsKeys.kanjiRewriteEverydayException, store: Self.sharedDefaults)
    private var kanjiRewriteEverydayException: Bool = false

    // 報告の後に常用漢字に加わった字の組(臆測/肝腎。X.10、3570)
    @AppStorage(SettingsKeys.lateStandardizedRewritePreference, store: Self.sharedDefaults)
    private var lateStandardizedRewritePreferenceRawValue: String = KanjiRewritePreference.strategicDefault.rawValue

    @AppStorage(
        SettingsKeys.adjectiveMeKanjiCandidatesEnabled,
        store: Self.sharedDefaults
    )
    private var adjectiveMeKanjiCandidatesEnabled = false

    // 形式名詞の 目 に ひらがなの め の候補も出す(X.13 のサブ項目。3790)。組み込みの値(戦略的)はオン
    @AppStorage(
        SettingsKeys.formalNounMeKanaCandidatesEnabled,
        store: Self.sharedDefaults
    )
    private var formalNounMeKanaCandidatesEnabled = true

    @AppStorage(
        SettingsKeys.suspendMemorySlimmingEnabled,
        store: Self.sharedDefaults
    )
    private var suspendMemorySlimmingEnabled = true

    @AppStorage(
        SettingsKeys.kaomojiCandidateDisplayEnabled,
        store: Self.sharedDefaults
    )
    private var kaomojiCandidateDisplayEnabled = true

    @AppStorage(
        SettingsKeys.lookalikeSymbolEmojisSuppressed,
        store: Self.sharedDefaults
    )
    private var lookalikeSymbolEmojisSuppressed = true

    @AppStorage(
        SettingsKeys.buttonCharacterEmojisSuppressed,
        store: Self.sharedDefaults
    )
    private var buttonCharacterEmojisSuppressed = true

    @AppStorage(
        SettingsKeys.historicalKanaCandidatesEnabled,
        store: Self.sharedDefaults
    )
    private var historicalKanaCandidatesEnabled = false

    @AppStorage(
        SettingsKeys.iterationMarkCandidatesEnabled,
        store: Self.sharedDefaults
    )
    private var iterationMarkCandidatesEnabled = false

    @AppStorage(
        SettingsKeys.latinLexiconEnglishEnabled,
        store: Self.sharedDefaults
    )
    private var latinLexiconEnglishEnabled = false

    @AppStorage(
        SettingsKeys.latinLexiconFrenchEnabled,
        store: Self.sharedDefaults
    )
    private var latinLexiconFrenchEnabled = false

    @AppStorage(
        SettingsKeys.latinLexiconGermanEnabled,
        store: Self.sharedDefaults
    )
    private var latinLexiconGermanEnabled = false

    @AppStorage(
        SettingsKeys.latinLexiconItalianEnabled,
        store: Self.sharedDefaults
    )
    private var latinLexiconItalianEnabled = false

    @AppStorage(
        SettingsKeys.katakanaEmphasisCandidateMode,
        store: Self.sharedDefaults
    )
    private var katakanaEmphasisCandidateModeRawValue: String = ScriptVariantModeOption.suppress.rawValue

    @AppStorage(
        SettingsKeys.mixedScriptCandidateMode,
        store: Self.sharedDefaults
    )
    private var mixedScriptCandidateModeRawValue: String = ScriptVariantModeOption.suppress.rawValue

    // 旧字体・異体字の抑制(小分類ごと。2991)。人名(Sudachi の姓/名)は分類に関わらず常に残す
    @AppStorage(SettingsKeys.scriptVariantSuppressKyujitai, store: Self.sharedDefaults)
    private var scriptVariantSuppressKyujitai = true

    @AppStorage(SettingsKeys.scriptVariantSuppressItaiji, store: Self.sharedDefaults)
    private var scriptVariantSuppressItaiji = true

    @AppStorage(SettingsKeys.scriptVariantSuppressRyakuji, store: Self.sharedDefaults)
    private var scriptVariantSuppressRyakuji = true

    @AppStorage(SettingsKeys.scriptVariantSuppressConfusable, store: Self.sharedDefaults)
    private var scriptVariantSuppressConfusable = true

    @AppStorage(SettingsKeys.scriptVariantSuppressLookalike, store: Self.sharedDefaults)
    private var scriptVariantSuppressLookalike = true

    @AppStorage(SettingsKeys.scriptVariantSuppressPersonNameVariant, store: Self.sharedDefaults)
    private var scriptVariantSuppressPersonNameVariant = false

    @AppStorage(SettingsKeys.compoundReadingSuppressCompoundReading, store: Self.sharedDefaults)
    private var compoundReadingSuppressCompoundReading = true

    @AppStorage(SettingsKeys.compoundReadingSuppressPhoneticKanji, store: Self.sharedDefaults)
    private var compoundReadingSuppressPhoneticKanji = true

    @AppStorage(SettingsKeys.compoundReadingSuppressReduplication, store: Self.sharedDefaults)
    private var compoundReadingSuppressReduplication = true

    @AppStorage(SettingsKeys.compoundReadingSuppressOther, store: Self.sharedDefaults)
    private var compoundReadingSuppressOther = true

    @AppStorage(SettingsKeys.compoundReadingKeepCommon, store: Self.sharedDefaults)
    private var compoundReadingKeepCommon = false

    @AppStorage(SettingsKeys.compoundReadingKeepCommon2, store: Self.sharedDefaults)
    private var compoundReadingKeepCommon2 = false

    @AppStorage(SettingsKeys.kanaSpellingSuppressAdverb, store: Self.sharedDefaults)
    private var kanaSpellingSuppressAdverb = true

    @AppStorage(SettingsKeys.kanaSpellingSuppressConjunction, store: Self.sharedDefaults)
    private var kanaSpellingSuppressConjunction = true

    @AppStorage(SettingsKeys.kanaSpellingSuppressAuxiliary, store: Self.sharedDefaults)
    private var kanaSpellingSuppressAuxiliary = true

    @AppStorage(SettingsKeys.kanaSpellingSuppressFormalNoun, store: Self.sharedDefaults)
    private var kanaSpellingSuppressFormalNoun = true

    @AppStorage(SettingsKeys.kanaSpellingSuppressDemonstrative, store: Self.sharedDefaults)
    private var kanaSpellingSuppressDemonstrative = true

    @AppStorage(SettingsKeys.kanaSpellingSuppressAdverbKanaFirst, store: Self.sharedDefaults)
    private var kanaSpellingSuppressAdverbKanaFirst = false

    @State var ajoutVocabularyEntries: [VocabularyEntry] = []
    @State var ajoutVocabularyReadingInput = ""
    @State var ajoutVocabularyCandidateInput = ""
    @State private var isAjoutVocabularyRegistrationVisible = false
    @State private var ajoutVocabularyScrollIndexTitle = ""
    @State private var isAjoutVocabularyScrollIndexVisible = false
    @State var learnedDictionaryEntries: [VocabularyEntry] = []
    @State private var learnedDictionaryScrollIndexTitle = ""
    @State private var isLearnedDictionaryScrollIndexVisible = false
    @State var suppressionDictionaryEntries: [VocabularyEntry] = []
    @State var suppressionDictionaryReadingInput = ""
    @State var suppressionDictionaryCandidateInput = ""
    @State private var isSuppressionDictionaryRegistrationVisible = false
    @State private var suppressionDictionaryScrollIndexTitle = ""
    @State private var isSuppressionDictionaryScrollIndexVisible = false
    @State var shortcutDictionaryEntries: [VocabularyEntry] = []
    @State var shortcutDictionaryCandidateInput = ""
    @State private var isShortcutDictionaryRegistrationVisible = false
    @State var firstVocabularyEntries: [VocabularyEntry] = []
    @State private var firstVocabularyScrollIndexTitle = ""
    @State private var isFirstVocabularyScrollIndexVisible = false
    @State var secondVocabularyEntries: [VocabularyEntry] = []
    @State private var secondVocabularyScrollIndexTitle = ""
    @State private var isSecondVocabularyScrollIndexVisible = false
    @State var didLoadFirstVocabularyEntries = false
    @State var isLoadingFirstVocabularyEntries = false
    @State var didLoadSecondVocabularyEntries = false
    @State var isLoadingSecondVocabularyEntries = false
    @State var keyboardDiagnosticsLogLines: [String] = []
    @State var keyboardDiagnosticsCriticalLogLines: [String] = []
    @State var keyboardDiagnosticsInstallMarker = ""
    @State var keyboardDiagnosticsSessionActive = false
    @State var keyboardDiagnosticsLastHeartbeatDate: Date?
    @State var keyboardDiagnosticsLastEvent = ""
    @State var keyboardDiagnosticsLastSessionID = ""
    @State var keyboardDiagnosticsFailSafeProfile = "normal"
    @State var keyboardDiagnosticsLaunchCount = 0
    @State var keyboardDiagnosticsAttachFailureCount = 0
    @State var keyboardDiagnosticsAttachLateRecoveryCount = 0
    @State var keyboardDiagnosticsSpareControllerCount = 0
    @State var keyboardConversionLastTrace = ""
    @State var containerDiagnosticsSessionID = UUID().uuidString
    @State var didRunFirstAppearanceBootstrap = false
    @State var didCompleteInitialDataSnapshot = false
    @State var isBootstrappingInitialData = true
    @State var containerBootstrapFailSafeWorkItem: DispatchWorkItem?
    @GestureState private var isEditionNumberPressed = false
    // ロゴのメニュー(ContentView+LogoMenu.swift)。触れた途端に出て、指を離すと消える
    // ここに持つのは「触れているか」だけ。指の下の行は tracker に置き、メニューの view だけが見る(3761。PressMenuTracker のコメント参照)
    @GestureState var isLogoMenuPressed = false
    @State var logoMenuTracker = PressMenuTracker()
    // ロゴの枠(スクロールで毎フレーム変わる)。@State の値にすると書くたびに body を作り直すので、参照の入れ物に置く(3756)
    @State var logoMenuLogoFrameBox = LogoMenuLogoFrameBox()
    @State var pendingLogoMenuAction: LogoMenuAction?
    @State var logoMenuInfo: LogoMenuInfo?
    // 退避した設定の日時(無ければ nil)。メニューを描くたびに Keychain を読まないよう、起動時と退避・復元のあとに読む
    @State var settingsStashSavedAt: Date?
    @State var settingsToastMessage: String?
    // トーストを Loading... と同じ青地に白で出すか(学習リセット+変換キャッシュクリア 3717)
    @State var settingsToastAccented = false
    // 初回フレーム軽量化: 設定カード群は最初の描画後に、1 フレームに 1 塊ずつ作る(起動直後の白背景 Loading 対策。
    // 塊に分けるのは 3712)。いくつめの塊まで作ったか。題字のメニューで飛ぶときは残りを先に作る
    @State var settingsCardStagesBuilt = 0
    static let settingsCardStageCount = 10
    // ナビバーのタイトル(筆記体の écritu)タップで先頭へ戻す(3205)。設定は縦に長く、
    // 一番上のロゴやテーマ選択まで指で戻すのが大変というユーザ要望。値の増減が合図で、
    // ScrollViewReader 側の onChange が受ける
    @State var scrollToTopTrigger = 0
    static let scrollTopAnchorID = "container-scroll-top"
    // 題字(écritu)のメニュー: 設定の各項目へ飛ぶ(ContentView+LogoMenu.swift の SettingsJumpMenu。3699)。
    // 触れた途端に出て指を離すと消える。題字の枠はツールバーの中なので preference でなく onGeometryChange で受ける
    @GestureState var isTitleMenuPressed = false
    @State var titleMenuTracker = PressMenuTracker()
    @State var titleMenuTitleFrame: CGRect = .zero
    // 題字のウィンドウ上の枠(UIKit で測る)。ツールバーの .global との原点の差で指の位置をウィンドウ座標に直す
    @State var titleMenuTitleWindowFrame: CGRect = .zero
    @State var settingsJumpRequest: SettingsJumpRequest?
    // 1起動ぶんの計測断片。bootstrap完了で1行にまとめて履歴キーへ流す。
    @State var bootstrapTimingParts: [String] = []
    // 各事象が起動から何ms後に起きたかを出すための基準時刻。
    @State var containerBootstrapStartedAt: CFAbsoluteTime = 0
    // 起動開始時点のページイン/フォールト数(完了時に差分を取る)。
    @State var containerBootstrapPageEventsAtStart: (faults: Int, pageins: Int)?
    @Environment(\.scenePhase) private var scenePhase

    private let setupSteps: [String] = [
        "iOS の 設定 › 一般 › キーボード › キーボード › 新しいキーボードを追加 で[écritu]を追加",
        "一覧の[écritu]をタップし、[フルアクセスを許可] をオン(任意。学習と設定の反映に使います)",
        "文字を打つ画面で地球儀 🌐 を長押しして[écritu]を選ぶ"
    ]

    // 操作マニュアルとプライバシーポリシー(GitHub Pages)。アイコンのメニューから Safari で開く
    // (カードは置かない。ユーザ指定 2792)。ただしプライバシーポリシーは審査(5.1.1)のため、設定末尾の
    // 「プライバシーポリシーとライセンス」カードにも置く(3349)
    static let manualURL = URL(string: "https://kusakabeyouichi.github.io/ecritu/manual/")!

    // 有効化手順カードの配置: 拡張が一度も表示されていない(印なし)かつ手動で隠していない間だけ先頭。
    // それ以外は末尾の「アプリ情報」へ(先頭に居続けると邪魔。ユーザ指定 2789)
    // écritu のキーボードが現在有効か。UITextInputMode.activeInputModes(必須理由 API、3EC4.1 =
    // カスタムキーボードアプリが自分の有効状態を判定する用途)で一覧を見る。要素に公開の識別子は無く
    // description にも出ない(iPad 実測: 純正=<UIKeyboardInputMode>、他社製=<UIKeyboardExtensionInputMode>)ので、
    // 「primaryLanguage が ja-JP の他社製(型名に Extension を含む)モードがある」を有効と見なす。
    // 他の日本語他社製キーボードだけが有効なときも真になるが、有効化手順カードの位置決めだけの用途なので許容。
    // 「一度表示された印」は App Group がアプリ削除後も残るため外した(2792〜2793)。効かない環境は「手順を隠す」
    @State var isKeyboardCurrentlyEnabled: Bool = ContentView.detectKeyboardEnabled()
    // 初めて開いたときの 初期設定を選ぶ画面 を出しているか(3926)。最初の値は予測(設定の一覧が一瞬見えてから重ならないように)。
    // 起動処理の applyInitialPresetIfFreshInstall の後で、印(initialPresetChoicePending)に合わせ直す
    @State var showsInitialPresetChooser: Bool = ContentView.shouldShowInitialPresetChooserAtLaunch()
    // デバッグ版の「選ぶ画面を出す」から出しているか(保存しない。[やめる]を出し、印が無くても当てられる)
    @State var initialPresetChooserIsDebugPreview = false
    @AppStorage(SettingsKeys.setupStepsDismissed)
    var setupStepsDismissed: Bool = false

    var showsSetupStepsAtTop: Bool {
        !isKeyboardCurrentlyEnabled && !setupStepsDismissed
    }

    // キーボードがフルアクセスありで最後に表示された時刻(3466。キーボードが共有領域に書く)
    @State var keyboardFullAccessConfirmedAt: Date? = ContentView.readKeyboardFullAccessConfirmedAt()

    // 設定を変えたとき、フルアクセスを一度も確認できていなければ届かないかもしれないと知らせる(3467)。
    // オンでキーボードを一度でも使った人には出さない(上部の状態表示と違い 7 日の期限は見ない)。起動ごとに 1 回まで
    @State var didShowFullAccessSettingsNotice = false

    func showFullAccessSettingsNoticeIfNeeded() {
        guard isKeyboardCurrentlyEnabled,
            !didShowFullAccessSettingsNotice,
            Self.readKeyboardFullAccessConfirmedAt() == nil else {
            return
        }
        didShowFullAccessSettingsNotice = true
        showSettingsToast(
            "フルアクセスがまだ確認できていないので、この変更はキーボードに届かないかもしれません(上の[設定を開く]から確認できます)",
            duration: 5
        )
    }

    static func readKeyboardFullAccessConfirmedAt() -> Date? {
        let raw = sharedDefaults?.double(forKey: SettingsKeys.keyboardFullAccessConfirmedAt) ?? 0
        return raw > 0 ? Date(timeIntervalSince1970: raw) : nil
    }

    static func detectKeyboardEnabled() -> Bool {
        UITextInputMode.activeInputModes.contains { mode in
            mode.primaryLanguage?.hasPrefix("ja") == true
                && NSStringFromClass(type(of: mode)).contains("Extension")
        }
    }
    static let privacyPolicyURL = URL(string: "https://kusakabeyouichi.github.io/ecritu/manual/privacy.html")!

    var isContainerBusy: Bool {
        isBootstrappingInitialData || isLoadingFirstVocabularyEntries || isLoadingSecondVocabularyEntries
    }

    private var settingsSyncSignature: String {
        [
            directionProfileRawValue,
            kanaLayoutModeRawValue,
            landscapeCandidateSideRawValue,
            landscapeNumberPaneSideRawValue,
            landscapeLatinSuggestionModeRawValue,
            padPortraitColumnOrderRawValue,
            padLandscapeColumnOrderRawValue,
            kanaModifierPlacementRawValue,
            kanaYaBracketStyleRawValue,
            latinLayoutModeRawValue,
            numberLayoutModeRawValue,
            formattedNumberKeypadLayoutRawValue,
            dateFormatStyleRawValue,
            numberThousandsSeparatorRawValue,
            numberDecimalSeparatorRawValue,
            String(numberGroupFourDigits),
            numberUnitProductSeparatorRawValue,
            numberLitreSymbolRawValue,
            degreeSymbolRawValue,
            quotationStylesRawValue,
            calendarWeekStartRawValue,
            calendarWeekdayLanguageRawValue,
            calendarSundayColorRawValue,
            calendarFridayColorRawValue,
            calendarSaturdayColorRawValue,
            basicSymbolOrderRawValue,
            accentPaletteRawValue,
            keyboardBackgroundThemeRawValue,
            candidateFontStyleRawValue,
            kanaFlickGuideDisplayModeRawValue,
            latinFlickGuideDisplayModeRawValue,
            numberFlickGuideDisplayModeRawValue,
            modifierFlickGuideDisplayModeRawValue,
            String(keyRepeatInitialDelay),
            String(keyRepeatInterval),
            leftModeSwitchNumberKeyRightFlickActionRawValue,
            leftModeSwitchLatinKeyRightFlickActionRawValue,
            leftModeSwitchKanaKeyRightFlickActionRawValue,
            kanaModeSwitcherTapActionRawValue,
            kanaModeSwitcherRightFlickActionRawValue,
            compactKeyboardSwitchKeyRightFlickActionRawValue,
            compactKeyboardSwitchKeyUpFlickActionRawValue,
            delimiterAutoCommitCandidateRawValue,
            kanaKanjiCandidateSourceModeRawValue,
            userDictionaryCandidateDisplayModeRawValue,
            String(shortcutVocabularyRecentsFirst),
            contactCandidateDisplayModeRawValue,
            String(emojiCandidateDisplayEnabled),
            radicalStrokeCountStyleRawValue,
            String(ordinalMeKanjiPreferred),
            kaCounterVariantPreferenceRawValue,
            numeralStylePreferenceRawValue,
            String(katakanaMiddleDotPreferred),
            inflectionalKanaVariantPreferenceRawValue,
            kanjiRewritePreferenceRawValue,
            String(kanjiRewriteEverydayException),
            lateStandardizedRewritePreferenceRawValue,
            String(adjectiveMeKanjiCandidatesEnabled),
            String(formalNounMeKanaCandidatesEnabled),
            String(suspendMemorySlimmingEnabled),
            String(kaomojiCandidateDisplayEnabled),
            String(lookalikeSymbolEmojisSuppressed),
            String(buttonCharacterEmojisSuppressed),
            String(historicalKanaCandidatesEnabled),
            String(iterationMarkCandidatesEnabled),
            katakanaEmphasisCandidateModeRawValue,
            mixedScriptCandidateModeRawValue,
            String(scriptVariantSuppressKyujitai),
            String(scriptVariantSuppressItaiji),
            String(scriptVariantSuppressRyakuji),
            String(scriptVariantSuppressConfusable),
            String(scriptVariantSuppressLookalike),
            String(scriptVariantSuppressPersonNameVariant),
            String(compoundReadingSuppressCompoundReading),
            String(compoundReadingSuppressPhoneticKanji),
            String(compoundReadingSuppressReduplication),
            String(compoundReadingSuppressOther),
            String(compoundReadingKeepCommon),
            String(compoundReadingKeepCommon2),
            String(kanaSpellingSuppressAdverb),
            String(kanaSpellingSuppressConjunction),
            String(kanaSpellingSuppressAuxiliary),
            String(kanaSpellingSuppressFormalNoun),
            String(kanaSpellingSuppressDemonstrative),
            String(kanaSpellingSuppressAdverbKanaFirst),
            String(latinLexiconEnglishEnabled),
            String(latinLexiconFrenchEnabled),
            String(latinLexiconGermanEnabled),
            String(latinLexiconItalianEnabled),
            // 以下の 8 つは 3837 まで入っておらず、変えてもキーボードへの知らせが飛ばなかった(次にキーボードを
            // 出し直すまで前の値で動いた)。足し忘れは Tests/SettingsKeyTableConsistencyTests が見つける
            String(idleCommitEnabled),
            String(idleCommitInterval),
            composingTextStyleRawValue,
            kanaPostModifierEmptyTapActionRawValue,
            kanaPostModifierEmptyTapKaomojiCategoryID,
            kanaPostModifierEmptyTapEmojiCategoryID,
            kanaPostModifierEmptyTapSymbolCategoryID,
            String(kanaPostModifierFlickDakutenEnabled)
        ]
            .joined(separator: "|")
    }

    // 設定内容の YAML エクスポート(ロゴメニューからクリップボードへ)。項目は設定画面の
    // グループ・表示順に合わせ、コメントにアプリ内のタイトルを付ける。
    func settingsYAMLExportText() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = [
            "# écritu 設定 (YAML エクスポート)",
            "# \(Self.editionNumberText)",
            "# \(formatter.string(from: Date()))",
            "# 基準の初期設定: \(Self.currentBasePreset.title)(\(Self.currentBasePreset.rawValue))"
        ]

        func group(_ title: String) {
            lines.append("")
            lines.append("# ──── \(title) ────")
        }
        func str(_ key: String, _ raw: String, _ comment: String) {
            lines.append("\(key): \"\(raw)\" # \(comment)")
        }
        func bool(_ key: String, _ value: Bool, _ comment: String) {
            lines.append("\(key): \(value) # \(comment)")
        }
        func num(_ key: String, _ value: Double, _ comment: String) {
            lines.append("\(key): \(String(format: "%g", value)) # \(comment)")
        }

        group("キー配列")
        str(SettingsKeys.kanaLayoutMode, kanaLayoutModeRawValue, "かな配列")
        str(SettingsKeys.latinLayoutMode, latinLayoutModeRawValue, "ラテン文字配列")
        str(SettingsKeys.numberLayoutMode, numberLayoutModeRawValue, "数字配列: 数字入力")
        str(SettingsKeys.formattedNumberKeypadLayout, formattedNumberKeypadLayoutRawValue, "数字配列: 書式化数値入力")
        str(SettingsKeys.basicSymbolOrder, basicSymbolOrderRawValue, "基本記号の並び順")
        str(SettingsKeys.landscapeLatinSuggestionMode, landscapeLatinSuggestionModeRawValue, "ラテン文字候補ペイン (horizontal): 横向きラテン文字入力で候補ペインを使う")
        str(SettingsKeys.landscapeCandidateSide, landscapeCandidateSideRawValue, "ラテン文字候補ペイン (horizontal): 並び順")
        str(SettingsKeys.landscapeNumberPaneSide, landscapeNumberPaneSideRawValue, "数字ペイン配列 (horizontal)")

        group("見た目")
        str(SettingsKeys.accentPalette, accentPaletteRawValue, "アクセントカラー")
        str(SettingsKeys.keyboardBackgroundTheme, keyboardBackgroundThemeRawValue, "テーマカラー")
        str(SettingsKeys.candidateFontStyle, candidateFontStyleRawValue, "候補の文字: apple(Apple と同じ)/semibold17_5(17.5pt)/semibold16(16pt)")
        str(SettingsKeys.kanaFlickGuideDisplayMode, kanaFlickGuideDisplayModeRawValue, "ガイド文字表示: かな入力")
        str(SettingsKeys.latinFlickGuideDisplayMode, latinFlickGuideDisplayModeRawValue, "ガイド文字表示: ラテン文字入力")
        str(SettingsKeys.numberFlickGuideDisplayMode, numberFlickGuideDisplayModeRawValue, "ガイド文字表示: 数字入力")
        str(SettingsKeys.modifierFlickGuideDisplayMode, modifierFlickGuideDisplayModeRawValue, "ガイド文字表示: 濁点・半濁点・小文字キー")

        group("キーの割り当て")
        str(SettingsKeys.kanaModifierPlacement, kanaModifierPlacementRawValue, "かな修飾")
        str(SettingsKeys.kanaPostModifierEmptyTapAction, kanaPostModifierEmptyTapActionRawValue, "修飾キーのタップ (後置修飾、未確定なし)")
        // カテゴリーは内部ID(0/1/shortcut等)ではなく、キーボードのヘッダーに表示されるタイトルで書き出す(YAMLは書き出し専用)
        str(SettingsKeys.kanaPostModifierEmptyTapKaomojiCategory, KaomojiCategoryChoice.displayTitle(forID: kanaPostModifierEmptyTapKaomojiCategoryID), "修飾キーのタップ (後置修飾、未確定なし): 切替時に開くカテゴリー(顔文字)")
        str(SettingsKeys.kanaPostModifierEmptyTapEmojiCategory, EmojiCategoryChoice.displayTitle(forID: kanaPostModifierEmptyTapEmojiCategoryID), "修飾キーのタップ (後置修飾、未確定なし): 切替時に開くカテゴリー(絵文字)")
        str(SettingsKeys.kanaPostModifierEmptyTapSymbolCategory, SymbolCategoryChoice.displayTitle(forID: kanaPostModifierEmptyTapSymbolCategoryID), "修飾キーのタップ (後置修飾、未確定なし): 切替時に開くカテゴリー(記号)")
        bool(SettingsKeys.kanaPostModifierFlickDakutenEnabled, kanaPostModifierFlickDakutenEnabled, "後置修飾キーのフリックで濁点・半濁点")
        str(SettingsKeys.leftModeSwitchNumberKeyRightFlickAction, leftModeSwitchNumberKeyRightFlickActionRawValue, "モード切り替えキーの割り当て: 左端列 上段[123] 右フリック")
        str(SettingsKeys.leftModeSwitchLatinKeyRightFlickAction, leftModeSwitchLatinKeyRightFlickActionRawValue, "モード切り替えキーの割り当て: 左端列 中段[abc] 右フリック")
        str(SettingsKeys.leftModeSwitchKanaKeyRightFlickAction, leftModeSwitchKanaKeyRightFlickActionRawValue, "モード切り替えキーの割り当て: 左端列 下段[あい] 右フリック")
        str(SettingsKeys.kanaModeSwitcherTapAction, kanaModeSwitcherTapActionRawValue, "モード切り替えキーの割り当て: 左端列 最下段 タップ")
        str(SettingsKeys.kanaModeSwitcherRightFlickAction, kanaModeSwitcherRightFlickActionRawValue, "モード切り替えキーの割り当て: 左端列 最下段 右フリック")
        str(SettingsKeys.compactKeyboardSwitchKeyRightFlickAction, compactKeyboardSwitchKeyRightFlickActionRawValue, "モード切り替えキーの割り当て: ホームボタンのある機種 🌐 キー 右フリック")
        str(SettingsKeys.compactKeyboardSwitchKeyUpFlickAction, compactKeyboardSwitchKeyUpFlickActionRawValue, "モード切り替えキーの割り当て: ホームボタンのある機種 🌐 キー 上フリック")
        str(SettingsKeys.kanaYaBracketStyle, kanaYaBracketStyleRawValue, "『や』キーの左右フリックの括弧")

        group("入力の動作")
        str(SettingsKeys.directionProfile, directionProfileRawValue, "フリック方向")
        num(SettingsKeys.keyRepeatInitialDelay, keyRepeatInitialDelay, "削除キーリピート: リピート開始までの時間(秒)")
        num(SettingsKeys.keyRepeatInterval, keyRepeatInterval, "削除キーリピート: リピート速度(間隔)(秒)")
        bool(SettingsKeys.idleCommitEnabled, idleCommitEnabled, "自動確定(アイドル): 入力が止まったら未確定を自動確定")
        num(SettingsKeys.idleCommitInterval, idleCommitInterval, "自動確定(アイドル): 確定までの待ち時間(秒)")
        str(SettingsKeys.delimiterAutoCommitCandidate, delimiterAutoCommitCandidateRawValue, "句読点入力時の自動確定候補")
        str(SettingsKeys.composingTextStyle, composingTextStyleRawValue, "未確定の方式")

        group("変換")
        str(SettingsKeys.kanaKanjiCandidateSourceMode, kanaKanjiCandidateSourceModeRawValue, "かな漢字候補モード")
        bool(SettingsKeys.historicalKanaCandidatesEnabled, historicalKanaCandidatesEnabled, "旧仮名遣い候補")
        bool(SettingsKeys.iterationMarkCandidatesEnabled, iterationMarkCandidatesEnabled, "仮名の踊り字候補")
        str(SettingsKeys.katakanaEmphasisCandidateMode, katakanaEmphasisCandidateModeRawValue, "カタカナ強調表記の候補")
        str(SettingsKeys.mixedScriptCandidateMode, mixedScriptCandidateModeRawValue, "交ぜ書きの候補")
        bool(SettingsKeys.scriptVariantSuppressKyujitai, scriptVariantSuppressKyujitai, "旧字体を抑制")
        bool(SettingsKeys.scriptVariantSuppressItaiji, scriptVariantSuppressItaiji, "異体字を抑制")
        bool(SettingsKeys.scriptVariantSuppressRyakuji, scriptVariantSuppressRyakuji, "略字を抑制")
        bool(SettingsKeys.scriptVariantSuppressConfusable, scriptVariantSuppressConfusable, "紛らわしい別字を抑制")
        bool(SettingsKeys.scriptVariantSuppressLookalike, scriptVariantSuppressLookalike, "見分けにくい字形を抑制")
        bool(SettingsKeys.scriptVariantSuppressPersonNameVariant, scriptVariantSuppressPersonNameVariant, "人名で生きている異体字を抑制")
        bool(SettingsKeys.compoundReadingSuppressCompoundReading, compoundReadingSuppressCompoundReading, "名詞以外の熟字訓など: 名詞以外の熟字訓を抑制")
        bool(SettingsKeys.compoundReadingSuppressPhoneticKanji, compoundReadingSuppressPhoneticKanji, "名詞以外の熟字訓など: 当て字を抑制")
        bool(SettingsKeys.compoundReadingSuppressReduplication, compoundReadingSuppressReduplication, "名詞以外の熟字訓など: 重ね言葉を抑制")
        bool(SettingsKeys.compoundReadingSuppressOther, compoundReadingSuppressOther, "名詞以外の熟字訓など: その他を抑制")
        bool(SettingsKeys.compoundReadingKeepCommon, compoundReadingKeepCommon, "名詞以外の熟字訓など: よく使うので例外にする(1)")
        bool(SettingsKeys.compoundReadingKeepCommon2, compoundReadingKeepCommon2, "名詞以外の熟字訓など: よく使うので例外にする(2)")
        bool(SettingsKeys.kanaSpellingSuppressAdverb, kanaSpellingSuppressAdverb, "その他かな書きすべき言葉: 漢字の副詞を抑制")
        bool(SettingsKeys.kanaSpellingSuppressConjunction, kanaSpellingSuppressConjunction, "その他かな書きすべき言葉: 漢字の接続詞を抑制")
        bool(SettingsKeys.kanaSpellingSuppressAuxiliary, kanaSpellingSuppressAuxiliary, "その他かな書きすべき言葉: 漢字の補助の言葉・挨拶を抑制")
        bool(SettingsKeys.kanaSpellingSuppressFormalNoun, kanaSpellingSuppressFormalNoun, "その他かな書きすべき言葉: 漢字の形式名詞を抑制")
        bool(SettingsKeys.kanaSpellingSuppressDemonstrative, kanaSpellingSuppressDemonstrative, "その他かな書きすべき言葉: 漢字の指示語・代名詞を抑制")
        bool(SettingsKeys.kanaSpellingSuppressAdverbKanaFirst, kanaSpellingSuppressAdverbKanaFirst, "その他かな書きすべき言葉: 漢字の副詞を抑制(漢字でもよく書くもの)")
        str(SettingsKeys.kanjiRewritePreference, kanjiRewritePreferenceRawValue, "常用漢字による書きかえ: beforeOnly(本来の漢字だけ)/afterOnly(常用漢字だけ)/bothBeforeFirst(両方、前を先に)/bothAfterFirst(両方、後を先に)")
        bool(SettingsKeys.kanjiRewriteEverydayException, kanjiRewriteEverydayException, "常用漢字による書きかえ: 日常語(了解・回復・連想 等)は常用漢字を先に")
        str(SettingsKeys.lateStandardizedRewritePreference, lateStandardizedRewritePreferenceRawValue, "常用漢字による書きかえ(後に追加): beforeOnly(本来の漢字だけ)/afterOnly(常用漢字だけ)/bothBeforeFirst(両方、前を先に)/bothAfterFirst(両方、後を先に)")
        str(SettingsKeys.kaCounterVariantPreference, kaCounterVariantPreferenceRawValue, "助数詞型suffixe / 数詞類別suffixe – ka(un endroit…): か の表記(出す表記と順。- は出さない)")
        str(SettingsKeys.inflectionalKanaVariantPreference, inflectionalKanaVariantPreferenceRawValue, "送り仮名の許容形 – orthographe: 語幹の中(stem)/複合語の前部要素(compound)/名詞化(noun)ごとに standardOnly(本則だけ)/standardFirst(本則を先に)/permittedFirst(許容を先に)")
        bool(SettingsKeys.ordinalMeKanjiPreferred, ordinalMeKanjiPreferred, "suffixe – me(め/目)の 序数化(première…): 順序の『目』を漢字で先に")
        bool(SettingsKeys.formalNounMeKanaCandidatesEnabled, formalNounMeKanaCandidatesEnabled, "suffixe – me(め/目)の 形式名詞化(nom vide): 形式名詞の『目』に『め』の候補も出す")
        bool(SettingsKeys.adjectiveMeKanjiCandidatesEnabled, adjectiveMeKanjiCandidatesEnabled, "suffixe – me(め/目)の 形状名詞化 / 傾向派生(un peu …): 形容詞語幹の『目』候補も出す")
        str(SettingsKeys.numeralStylePreference, numeralStylePreferenceRawValue, "数詞の表記 – chiffres: arabicFirst(arabe が先)/kanjiFirst(漢数字が先)/arabicOnly(arabe だけ)/kanjiOnly(漢数字だけ)")
        bool(SettingsKeys.katakanaMiddleDotPreferred, katakanaMiddleDotPreferred, "カタカナ言葉のナカグロ: ナカグロ付き(ロー・ギア)を先に")

        group("候補の追加")
        bool(SettingsKeys.emojiCandidateDisplayEnabled, emojiCandidateDisplayEnabled, "emojis & les émoticônes: emoji 😀")
        bool(SettingsKeys.kaomojiCandidateDisplayEnabled, kaomojiCandidateDisplayEnabled, "emojis & les émoticônes: émoticône (^_^)")
        bool(SettingsKeys.lookalikeSymbolEmojisSuppressed, lookalikeSymbolEmojisSuppressed, "emojis & les émoticônes: 記号に似た絵文字を出さない")
        bool(SettingsKeys.buttonCharacterEmojisSuppressed, buttonCharacterEmojisSuppressed, "emojis & les émoticônes: 文字や矢印のボタンの絵文字を出さない")
        str(SettingsKeys.contactCandidateDisplayMode, contactCandidateDisplayModeRawValue, "iOSの連絡先の姓、名、会社名")
        str(SettingsKeys.userDictionaryCandidateDisplayMode, userDictionaryCandidateDisplayModeRawValue, "iOSのユーザ辞書の単語")
        bool(SettingsKeys.latinLexiconFrenchEnabled, latinLexiconFrenchEnabled, "欧文サジェスチョンの言語: français (フランス語)")
        bool(SettingsKeys.latinLexiconItalianEnabled, latinLexiconItalianEnabled, "欧文サジェスチョンの言語: italiano (イタリア語)")
        bool(SettingsKeys.latinLexiconGermanEnabled, latinLexiconGermanEnabled, "欧文サジェスチョンの言語: Deutsch (ドイツ語)")
        bool(SettingsKeys.latinLexiconEnglishEnabled, latinLexiconEnglishEnabled, "欧文サジェスチョンの言語: anglais (英語)")

        group("書式")
        str(SettingsKeys.numberThousandsSeparator, numberThousandsSeparatorRawValue, "format numérique: Séparateur de milliers")
        bool(SettingsKeys.numberGroupFourDigits, numberGroupFourDigits, "format numérique: que quatre")
        str(SettingsKeys.numberDecimalSeparator, numberDecimalSeparatorRawValue, "format numérique: Séparateur décimal")
        str(SettingsKeys.numberUnitProductSeparator, numberUnitProductSeparatorRawValue, "format numérique: 単位の積の記号")
        str(SettingsKeys.numberLitreSymbol, numberLitreSymbolRawValue, "format numérique: リットルの記号")
        str(SettingsKeys.degreeSymbol, degreeSymbolRawValue, "degré: 温度の度記号(composed=°C・°F / compat=℃・℉)")
        str(SettingsKeys.quotationStyles, quotationStylesRawValue, "guillemets: 出す地域(france/switzerland/germany/germanyBooks/poland/sweden/swedenBooks/britishAmerican のカンマ区切り)")
        str(SettingsKeys.calendarWeekStart, calendarWeekStartRawValue, "カレンダー: 週開始")
        str(SettingsKeys.calendarWeekdayLanguage, calendarWeekdayLanguageRawValue, "カレンダー: 曜日表記")
        str(SettingsKeys.calendarSundayColor, calendarSundayColorRawValue, "カレンダー: 日曜列の色")
        str(SettingsKeys.calendarSaturdayColor, calendarSaturdayColorRawValue, "カレンダー: 土曜列の色")
        str(SettingsKeys.calendarFridayColor, calendarFridayColorRawValue, "カレンダー: 金曜列の色")
        str(SettingsKeys.dateFormatStyle, dateFormatStyleRawValue, "カレンダー: 日付書式")

        group("部首")
        str(SettingsKeys.radicalStrokeCountStyle, radicalStrokeCountStyleRawValue, "部首の画数の数え方")

        group("iPad")
        str(SettingsKeys.padPortraitColumnOrder, padPortraitColumnOrderRawValue, "iPad の列の並び: 縦画面(switches=切替/kana=かな/latin=ラテン/number=数字/actions=編集 を左から)")
        str(SettingsKeys.padLandscapeColumnOrder, padLandscapeColumnOrderRawValue, "iPad の列の並び: 横画面")

        // 項目番号の無い設定(3899 までは 変換 の群の末尾に混ざっていた)
        group("その他")
        bool(SettingsKeys.suspendMemorySlimmingEnabled, suspendMemorySlimmingEnabled, "キーボードが閉じたときにメモリを整理")
        bool(SettingsKeys.shortcutVocabularyRecentsFirst, shortcutVocabularyRecentsFirst, "ショートカット語彙: récents en premier")

        return lines.joined(separator: "\n") + "\n"
    }

    func copySettingsYAMLToPasteboard() {
#if os(iOS)
        UIPasteboard.general.string = settingsYAMLExportText()
#endif
        showSettingsToast("設定を YAML 形式でコピーしました")
    }

    @ViewBuilder
    private var settingsToast: some View {
        if let settingsToastMessage {
            VStack {
                Text(settingsToastMessage)
                    .font(.footnote.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(settingsToastAccented ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    // 複数行(フルアクセスの知らせ 3467)でも崩れないよう角丸の四角にし、画面の端から離す。
                    // 青地に白は Loading... と同じ色(3717、ユーザ指定。学習リセット+変換キャッシュクリア のトースト)
                    .background(
                        settingsToastAccented ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.ultraThinMaterial),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    // 保存値(rawValue の文字列)の Binding を、選択肢の型の Binding に読み替える。読めない値は fallback。
    // 以前は項目ごとに同じ形の計算プロパティが 39 個あった(3830 でここへ寄せ、使う側に直接書く)
    private func rawValueSelection<Option: RawRepresentable>(
        _ rawValue: Binding<String>,
        default fallback: Option
    ) -> Binding<Option> where Option.RawValue == String {
        // 値はここ(画面を組み立てている最中)で読んでおく。以前の計算プロパティと同じく、渡した先は
        // この時点の値を見て、値が変われば組み立て直しで新しい値が渡る
        let currentRawValue = rawValue.wrappedValue
        return Binding(
            get: { Option(rawValue: currentRawValue) ?? fallback },
            set: { rawValue.wrappedValue = $0.rawValue }
        )
    }

    // 桁区切りと小数点は同じ記号(, または .)にできない。衝突する変更をしたら、もう一方を
    // 自動で反対の記号に切り替える(espace は記号ではないので衝突しない)。
    private var numberThousandsSeparatorSelection: Binding<ThousandsSeparatorOption> {
        Binding(
            get: { ThousandsSeparatorOption(rawValue: numberThousandsSeparatorRawValue) ?? .space },
            set: { newValue in
                if newValue == .comma, numberDecimalSeparatorRawValue == DecimalSeparatorOption.comma.rawValue {
                    numberDecimalSeparatorRawValue = DecimalSeparatorOption.dot.rawValue
                } else if newValue == .dot, numberDecimalSeparatorRawValue == DecimalSeparatorOption.dot.rawValue {
                    numberDecimalSeparatorRawValue = DecimalSeparatorOption.comma.rawValue
                }
                numberThousandsSeparatorRawValue = newValue.rawValue
            }
        )
    }

    private var numberDecimalSeparatorSelection: Binding<DecimalSeparatorOption> {
        Binding(
            get: { DecimalSeparatorOption(rawValue: numberDecimalSeparatorRawValue) ?? .dot },
            set: { newValue in
                if newValue == .comma, numberThousandsSeparatorRawValue == ThousandsSeparatorOption.comma.rawValue {
                    numberThousandsSeparatorRawValue = ThousandsSeparatorOption.dot.rawValue
                } else if newValue == .dot, numberThousandsSeparatorRawValue == ThousandsSeparatorOption.dot.rawValue {
                    numberThousandsSeparatorRawValue = ThousandsSeparatorOption.comma.rawValue
                }
                numberDecimalSeparatorRawValue = newValue.rawValue
            }
        )
    }

    private var isLatinFlickLayoutSelected: Bool {
        (LatinLayoutOption(rawValue: latinLayoutModeRawValue) ?? .azerty) == .flick
    }

    var shouldUseContactCandidates: Bool {
        (ContactCandidateDisplayModeOption(rawValue: contactCandidateDisplayModeRawValue) ?? .off) != .off
    }

    // スライダーの値が初期値の近傍(snapThreshold 以内)なら初期値に吸着させる
    private func snappedValue(_ value: Double, to defaultValue: Double, threshold: Double) -> Double {
        abs(value - defaultValue) <= threshold ? defaultValue : value
    }

    private func snappedRepeatValue(_ value: Double, to defaultValue: Double) -> Double {
        snappedValue(value, to: defaultValue, threshold: RepeatSettings.snapThreshold)
    }

    private var keyRepeatInitialDelayBinding: Binding<Double> {
        Binding(
            get: { keyRepeatInitialDelay },
            set: { keyRepeatInitialDelay = snappedRepeatValue($0, to: RepeatSettings.initialDelayDefault) }
        )
    }

    private var keyRepeatIntervalBinding: Binding<Double> {
        Binding(
            get: { keyRepeatInterval },
            set: { keyRepeatInterval = snappedRepeatValue($0, to: RepeatSettings.intervalDefault) }
        )
    }

    private var idleCommitIntervalBinding: Binding<Double> {
        Binding(
            get: { idleCommitInterval },
            set: {
                idleCommitInterval = snappedValue(
                    $0, to: IdleCommitSettings.intervalDefault, threshold: IdleCommitSettings.snapThreshold
                )
            }
        )
    }

    private var canAddAjoutVocabularyEntry: Bool {
        !normalizedKanaReading(from: ajoutVocabularyReadingInput).isEmpty
            && !ajoutVocabularyCandidateInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canAddSuppressionDictionaryEntry: Bool {
        !normalizedKanaReading(from: suppressionDictionaryReadingInput).isEmpty
            && !suppressionDictionaryCandidateInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canAddShortcutDictionaryEntry: Bool {
        !shortcutDictionaryCandidateInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var userVocabularyListMaxHeight: CGFloat {
        // Give section-index titles more vertical breathing room.
        336
    }

    private var userVocabularyListMinHeight: CGFloat {
        // Keep this above the custom-index top/bottom insets to avoid layout conflicts.
        40
    }

    private var userVocabularyListRowHeight: CGFloat {
        30
    }

    private func userVocabularyListHeight(for entryCount: Int) -> CGFloat {
        let contentHeight = CGFloat(max(entryCount, 1)) * userVocabularyListRowHeight
        return min(userVocabularyListMaxHeight, max(userVocabularyListMinHeight, contentHeight))
    }

    struct InitialDataSnapshot: Equatable {
        let ajoutVocabularyEntries: [VocabularyEntry]
        let learnedDictionaryEntries: [VocabularyEntry]
        let suppressionDictionaryEntries: [VocabularyEntry]
        let shortcutDictionaryEntries: [VocabularyEntry]
    }

    private var loadingToastMessage: String {
        if isLoadingFirstVocabularyEntries && isLoadingSecondVocabularyEntries {
            return "Loading... 第1/第2語彙を読み込み中"
        }

        if isLoadingFirstVocabularyEntries {
            return "Loading... 第1語彙を読み込み中"
        }

        if isLoadingSecondVocabularyEntries {
            return "Loading... 第2語彙を読み込み中"
        }

        if isBootstrappingInitialData {
            return "Loading... 起動準備中"
        }

        return "Loading... 語彙データを読み込み中"
    }

    // 青地に白(3713、ユーザ指定。前は半透明の素材で背景に紛れた)。起動直後の RootLoadingView と同じ見た目
    private var loadingToastLabel: some View {
        LoadingCapsule(message: loadingToastMessage)
    }

    @ViewBuilder
    private var initialLoadingToast: some View {
        if isContainerBusy || !didCompleteInitialDataSnapshot {
            VStack {
                loadingToastLabel
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .padding(.horizontal, 24)
            .allowsHitTesting(false)
        }
    }

    // 設定カードを 1 塊ずつ作る(3712)。塊を足したら 1 ms 譲る。譲っている間に主スレッドがその塊を作って描くので、
    // 戻るまでの時間がその塊の作成と描画の時間。どのフレームも 1 塊ぶんで済み、起動直後の画面が止まらない。
    // 題字のメニューで飛ぶと残りを一度に作る(startSettingsJump)ので、そのときはここで終わる。
    // 画面から外れて止められたら(.task の取り消し)、残りは作らずに終わる(戻ったときの .task が続きを作る)。
    // 塊ごとの時間は診断ログ(開発ビルドだけ)に残す
    func buildSettingsCardsInStages() async {
        let startedAt = CFAbsoluteTimeGetCurrent()
        // ロゴと説明を先に描かせる
        await Task.yield()
        var stageMilliseconds: [Int] = []
        while settingsCardStagesBuilt < Self.settingsCardStageCount {
            let stageStartedAt = CFAbsoluteTimeGetCurrent()
            settingsCardStagesBuilt += 1
            // 取り消されると sleep はすぐ戻るので、続けると残りを 1 フレームで作ってしまう
            guard (try? await Task.sleep(for: .milliseconds(1))) != nil else {
                return
            }
            stageMilliseconds.append(containerDiagnosticsElapsedMilliseconds(since: stageStartedAt))
        }
        appendContainerDiagnosticsLog(
            "設定一覧の組み立て 塊ごとms=\(stageMilliseconds.map(String.init).joined(separator: ","))"
                + " 最大ms=\(stageMilliseconds.max() ?? 0) 計ms=\(containerDiagnosticsElapsedMilliseconds(since: startedAt))"
        )
    }

    // 設定カード群(body の見出しコメントごとに小さなビューへ分割。1 つの body に 40 枚以上を並べると
    // 型検査と Release(WMO)のコンパイルが重く、過去にクラッシュもした。2805 リファクタ)
    // 各カードの .id は題字のメニュー(項目へ飛ぶ。SettingsJumpMenu、3699)の目印
    @ViewBuilder
    private var layoutSettingsCards: some View {
        KanaLayoutSettingsSection(selection: rawValueSelection($kanaLayoutModeRawValue, default: .fiveByTwo))
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("L.1"))

        LatinLayoutSettingsSection(selection: rawValueSelection($latinLayoutModeRawValue, default: .azerty))
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("L.2"))

        NumberLayoutSettingsSection(
            selection: rawValueSelection($numberLayoutModeRawValue, default: .calculette),
            formattedNumberKeypad: rawValueSelection($formattedNumberKeypadLayoutRawValue, default: .calculette)
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("L.3"))

        BasicSymbolOrderSettingsSection(selection: rawValueSelection($basicSymbolOrderRawValue, default: .ascii))
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("L.4"))

        LandscapeCandidateSideSettingsSection(
            selection: rawValueSelection($landscapeCandidateSideRawValue, default: .left),
            latinSuggestionMode: rawValueSelection($landscapeLatinSuggestionModeRawValue, default: .sidebar)
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("L.5"))

        LandscapeNumberPaneSideSettingsSection(selection: rawValueSelection($landscapeNumberPaneSideRawValue, default: .left))
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("L.6"))
    }

    // 見た目(色・候補の文字・ガイド文字)。横画面のペインの左右は配列(L)へ、ガイド文字表示は G からここへ移した(3899 の分類替え)
    @ViewBuilder
    private var displaySettingsCards: some View {
        AccentColorSettingsSection(selection: rawValueSelection($accentPaletteRawValue, default: .emeraude))
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("V.1"))

        ThemeColorSettingsSection(selection: rawValueSelection($keyboardBackgroundThemeRawValue, default: .bleu))
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("V.2"))

        CandidateFontStyleSettingsSection(
            rawValue: $candidateFontStyleRawValue,
            composingTextStyleRawValue: composingTextStyleRawValue
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("V.3"))

        FlickGuideDisplaySettingsSection(
            kanaSelection: rawValueSelection($kanaFlickGuideDisplayModeRawValue, default: .fourDirections),
            latinSelection: rawValueSelection($latinFlickGuideDisplayModeRawValue, default: .fourDirections),
            numberSelection: rawValueSelection($numberFlickGuideDisplayModeRawValue, default: .fourDirections),
            modifierSelection: rawValueSelection($modifierFlickGuideDisplayModeRawValue, default: .fourDirections),
            isLatinGuideAvailable: isLatinFlickLayoutSelected
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("V.4"))
    }

    // キーの割り当て(どのキーの、どの操作に、何を割り当てるか。3899 の分類替えで L と E から集めた)
    @ViewBuilder
    private var keyAssignmentSettingsCards: some View {
        KanaModifierSettingsSection(selection: rawValueSelection($kanaModifierPlacementRawValue, default: .prefix))
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("T.1"))

        KanaPostModifierEmptyTapAssignmentSection(
            actionSelection: rawValueSelection($kanaPostModifierEmptyTapActionRawValue, default: .default),
            kaomojiCategoryID: $kanaPostModifierEmptyTapKaomojiCategoryID,
            emojiCategoryID: $kanaPostModifierEmptyTapEmojiCategoryID,
            symbolCategoryID: $kanaPostModifierEmptyTapSymbolCategoryID
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("T.2"))

        KanaPostModifierFlickDakutenSettingsSection(
            isEnabled: $kanaPostModifierFlickDakutenEnabled
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("T.3"))

        KanaModeSwitcherAssignmentSection(
            numberKeyRightFlickSelection: rawValueSelection($leftModeSwitchNumberKeyRightFlickActionRawValue, default: .formattedNumber),
            latinKeyRightFlickSelection: rawValueSelection($leftModeSwitchLatinKeyRightFlickActionRawValue, default: .emoji),
            kanaKeyRightFlickSelection: rawValueSelection($leftModeSwitchKanaKeyRightFlickActionRawValue, default: .kanjiRadical),
            tapSelection: rawValueSelection($kanaModeSwitcherTapActionRawValue, default: .emoji),
            rightFlickSelection: rawValueSelection($kanaModeSwitcherRightFlickActionRawValue, default: .kaomoji),
            compactKeyRightFlickSelection: rawValueSelection($compactKeyboardSwitchKeyRightFlickActionRawValue, default: .kaomoji),
            compactKeyUpFlickSelection: rawValueSelection($compactKeyboardSwitchKeyUpFlickActionRawValue, default: .symbols)
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("T.4"))

        KanaYaBracketSettingsSection(selection: rawValueSelection($kanaYaBracketStyleRawValue, default: .doubleCorner))
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("T.5"))
    }

    @ViewBuilder
    private var inputSettingsCards: some View {
        DirectionSettingsSection(selection: rawValueSelection($directionProfileRawValue, default: .ecritu))
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("E.1"))

        KeyRepeatSettingsSection(
            keyRepeatInitialDelay: keyRepeatInitialDelayBinding,
            keyRepeatInterval: keyRepeatIntervalBinding
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("E.2"))

        IdleCommitSettingsSection(
            idleCommitEnabled: $idleCommitEnabled,
            idleCommitInterval: idleCommitIntervalBinding
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("E.3"))

        // 句読点での自動確定。候補の中身でなく確定の動作を決めるので、変換(X)からここへ移した(3899 の分類替え)
        DelimiterAutoCommitCandidateSettingsSection(
            selection: rawValueSelection($delimiterAutoCommitCandidateRawValue, default: .one)
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("E.4"))

        ComposingTextStyleSettingsSection(rawValue: $composingTextStyleRawValue)
            // tokushima式では V.3 は 16pt しか使えないので、切り替えたら V.3 も 16pt にそろえる(画面と表示を食い違わせない。3650)
            .onChange(of: composingTextStyleRawValue) { _, newValue in
                if newValue == ComposingTextStyleOption.tokushima.rawValue,
                    candidateFontStyleRawValue != CandidateFontStyleOption.semibold16.rawValue {
                    candidateFontStyleRawValue = CandidateFontStyleOption.semibold16.rawValue
                }
            }
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("E.5"))
    }

    // かな漢字変換の候補に何を出すか・出さないか(X)。エンジンに渡すだけで効く設定だけを集めた(3899 の分類替え)
    @ViewBuilder
    private var conversionSettingsCards: some View {
        KanaKanjiCandidateSourceModeSettingsSection(
            selection: rawValueSelection($kanaKanjiCandidateSourceModeRawValue, default: .surface)
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.1"))

        HistoricalKanaCandidatesSettingsSection(
            isEnabled: $historicalKanaCandidatesEnabled
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.2"))

        IterationMarkCandidatesSettingsSection(
            isEnabled: $iterationMarkCandidatesEnabled
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.3"))

        ScriptVariantModeSettingsSection(
            title: "X.4 カタカナ強調表記の候補",
            selectionRawValue: $katakanaEmphasisCandidateModeRawValue,
            footnote: "辞書が収穫した『ウマイ/コレ/ばかリ』のような読みのカタカナ化表記の扱いです。抑制=候補に出さない(3つの初期設定とも)、リスト後方=候補の末尾に回す、同列に使う=通常の順位。パンやアンケートのような外来語のカタカナは対象外です。"
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.4"))

        ScriptVariantModeSettingsSection(
            title: "X.5 交ぜ書きの候補",
            selectionRawValue: $mixedScriptCandidateModeRawValue,
            footnote: "『まん延(蔓延)』『作ひん(作品)』のような、漢字の一部をかなに開いた交ぜ書き表記の扱いです。抑制=候補に出さない(3つの初期設定とも)、リスト後方=候補の末尾に回す、同列に使う=通常の順位。『子ども』『手すり』『太もも』など定着した表記は対象外です。"
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.5"))

        ScriptVariantSuppressionSettingsSection(
            kyujitai: $scriptVariantSuppressKyujitai,
            itaiji: $scriptVariantSuppressItaiji,
            ryakuji: $scriptVariantSuppressRyakuji,
            confusable: $scriptVariantSuppressConfusable,
            lookalike: $scriptVariantSuppressLookalike,
            personNameVariant: $scriptVariantSuppressPersonNameVariant
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.6"))

        CompoundReadingSettingsSection(
            compoundReading: $compoundReadingSuppressCompoundReading,
            phoneticKanji: $compoundReadingSuppressPhoneticKanji,
            reduplication: $compoundReadingSuppressReduplication,
            other: $compoundReadingSuppressOther,
            keepCommon: $compoundReadingKeepCommon,
            keepCommon2: $compoundReadingKeepCommon2
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.7"))

        KanaSpellingSettingsSection(
            adverb: $kanaSpellingSuppressAdverb,
            conjunction: $kanaSpellingSuppressConjunction,
            auxiliary: $kanaSpellingSuppressAuxiliary,
            formalNoun: $kanaSpellingSuppressFormalNoun,
            demonstrative: $kanaSpellingSuppressDemonstrative,
            adverbKanaFirst: $kanaSpellingSuppressAdverbKanaFirst
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.8"))
    }

    // 変換の後半(X.9〜)。一覧は 1 フレームに 1 塊ずつ作るので、カードの多い変換は 2 つの塊に分ける(3712)
    @ViewBuilder
    private var conversionLateSettingsCards: some View {
        KanjiRewriteSettingsSection(rawValue: $kanjiRewritePreferenceRawValue, everydayException: $kanjiRewriteEverydayException)
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.9"))

        LateStandardizedRewriteSettingsSection(rawValue: $lateStandardizedRewritePreferenceRawValue)
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.10"))

        KaCounterVariantSettingsSection(rawValue: $kaCounterVariantPreferenceRawValue)
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.11"))

        InflectionalKanaVariantSettingsSection(rawValue: $inflectionalKanaVariantPreferenceRawValue)
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.12"))

        // X.13 は め/目 の 3 つのサブ項目(序数化・形式名詞化・形状名詞化/傾向派生)を 1 枚にまとめたカード(3790、ユーザ指定)。
        // 3790 までは 序数化 と 形状名詞化 の 2 枚だった
        MeSuffixCandidateSettingsSection(
            ordinalKanjiPreferred: $ordinalMeKanjiPreferred,
            formalNounKanaEnabled: $formalNounMeKanaCandidatesEnabled,
            adjectiveKanjiEnabled: $adjectiveMeKanjiCandidatesEnabled
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.13"))

        NumeralStyleSettingsSection(selection: rawValueSelection($numeralStylePreferenceRawValue, default: .strategicDefault))
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.14"))

        KatakanaMiddleDotSettingsSection(dottedFirst: $katakanaMiddleDotPreferred)
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("X.15"))
    }

    // 候補の追加(C)。エンジンの辞書の外(絵文字の表・連絡先・iOS のユーザ辞書・欧文の語彙)から来る候補(3899 の分類替え)
    @ViewBuilder
    private var candidateSourceSettingsCards: some View {
        EmojiKaomojiCandidateSettingsSection(
            enablesEmojiCandidates: $emojiCandidateDisplayEnabled,
            enablesKaomojiCandidates: $kaomojiCandidateDisplayEnabled,
            suppressesLookalikeSymbolEmojis: $lookalikeSymbolEmojisSuppressed,
            suppressesButtonCharacterEmojis: $buttonCharacterEmojisSuppressed
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("C.1"))

        ContactCandidateDisplaySettingsSection(
            selection: rawValueSelection($contactCandidateDisplayModeRawValue, default: .off)
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("C.2"))

        UserDictionaryCandidateDisplaySettingsSection(
            selection: rawValueSelection($userDictionaryCandidateDisplayModeRawValue, default: .on)
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("C.3"))

        LatinLexiconSettingsSection(
            enablesEnglish: $latinLexiconEnglishEnabled,
            enablesFrench: $latinLexiconFrenchEnabled,
            enablesGerman: $latinLexiconGermanEnabled,
            enablesItalian: $latinLexiconItalianEnabled
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("C.4"))
    }

    // 書式(数値・温度・カレンダー)。入力の挙動ではなく「出力の書き方」を決める設定なので
    // 入力カテゴリーから独立させた(ユーザ指定 3002)。
    // 部首(R)は 1 枚だけなので、一覧を組み立てる塊は書式と同じにする(3899 の分類替え)
    @ViewBuilder
    private var formatSettingsCards: some View {
        FormatNumeriqueSettingsSection(
            thousandsSeparator: numberThousandsSeparatorSelection,
            groupFourDigits: $numberGroupFourDigits,
            decimalSeparator: numberDecimalSeparatorSelection,
            unitProductSeparator: rawValueSelection($numberUnitProductSeparatorRawValue, default: .middleDot),
            litreSymbol: rawValueSelection($numberLitreSymbolRawValue, default: .small)
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("F.1"))

        DegreSettingsSection(degreeSymbol: rawValueSelection($degreeSymbolRawValue, default: .composed))
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("F.2"))

        GuillemetsSettingsSection(rawValue: $quotationStylesRawValue)
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("F.3"))

        CalendarSettingsGroupSection(
            weekStart: rawValueSelection($calendarWeekStartRawValue, default: .monday),
            weekdayLanguage: rawValueSelection($calendarWeekdayLanguageRawValue, default: .japanese),
            sundayColor: rawValueSelection($calendarSundayColorRawValue, default: .off),
            fridayColor: rawValueSelection($calendarFridayColorRawValue, default: .off),
            saturdayColor: rawValueSelection($calendarSaturdayColorRawValue, default: .off),
            dateFormatStyle: rawValueSelection($dateFormatStyleRawValue, default: .japanese)
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("F.4"))

        RadicalStrokeCountSettingsSection(
            rawValue: $radicalStrokeCountStyleRawValue
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("R.1"))

        // iPad(P)も 1 枚だけなので同じ塊。iPhone と Mac では出さない(値は持つ)
        if PadSettingsVisibility.isAvailableOnThisDevice {
            PadColumnOrderSettingsSection(
                portraitRawValue: $padPortraitColumnOrderRawValue,
                landscapeRawValue: $padLandscapeColumnOrderRawValue
            )
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("P.1"))
        }
    }

    @ViewBuilder
    private var vocabularySettingsCards: some View {
        AjoutVocabularySettingsSection(
            entries: $ajoutVocabularyEntries,
            readingInput: $ajoutVocabularyReadingInput,
            candidateInput: $ajoutVocabularyCandidateInput,
            isRegistrationVisible: $isAjoutVocabularyRegistrationVisible,
            scrollIndexTitle: $ajoutVocabularyScrollIndexTitle,
            isScrollIndexVisible: $isAjoutVocabularyScrollIndexVisible,
            canAddEntry: canAddAjoutVocabularyEntry,
            listHeight: userVocabularyListHeight(for: ajoutVocabularyEntries.count),
            onAddEntry: addAjoutVocabularyEntry,
            onUpdateEntry: updateAjoutVocabularyEntry,
            onDeleteEntry: removeAjoutVocabularyEntry,
            onDeleteAll: removeAllAjoutVocabularyEntries,
            onDeleteUserRegistered: removeUserRegisteredAjoutVocabularyEntries,
            onReimportInitialEntries: reimportInitialAjoutVocabularyEntries
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("vocab.ajout"))

        LearnedDictionarySettingsSection(
            entries: $learnedDictionaryEntries,
            scrollIndexTitle: $learnedDictionaryScrollIndexTitle,
            isScrollIndexVisible: $isLearnedDictionaryScrollIndexVisible,
            listHeight: userVocabularyListHeight(for: learnedDictionaryEntries.count),
            onDeleteEntry: removeLearnedDictionaryEntry,
            onDeleteAll: removeAllLearnedDictionaryEntries,
            onResetLearning: resetKanaKanjiLearning
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("vocab.learned"))

        SuppressionDictionarySettingsSection(
            entries: $suppressionDictionaryEntries,
            readingInput: $suppressionDictionaryReadingInput,
            candidateInput: $suppressionDictionaryCandidateInput,
            isRegistrationVisible: $isSuppressionDictionaryRegistrationVisible,
            scrollIndexTitle: $suppressionDictionaryScrollIndexTitle,
            isScrollIndexVisible: $isSuppressionDictionaryScrollIndexVisible,
            canAddEntry: canAddSuppressionDictionaryEntry,
            listHeight: userVocabularyListHeight(for: suppressionDictionaryEntries.count),
            onAddEntry: addSuppressionDictionaryEntry,
            onUpdateEntry: updateSuppressionDictionaryEntry,
            onDeleteEntry: removeSuppressionDictionaryEntry
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("vocab.suppr"))

        ShortcutDictionarySettingsSection(
            entries: $shortcutDictionaryEntries,
            candidateInput: $shortcutDictionaryCandidateInput,
            isRegistrationVisible: $isShortcutDictionaryRegistrationVisible,
            recentsFirst: $shortcutVocabularyRecentsFirst,
            canAddEntry: canAddShortcutDictionaryEntry,
            listHeight: userVocabularyListHeight(for: shortcutDictionaryEntries.count),
            onAddEntry: addShortcutDictionaryEntry,
            onUpdateEntry: updateShortcutDictionaryEntry,
            onDeleteEntry: removeShortcutDictionaryEntry,
            onMoveEntries: moveShortcutDictionaryEntries
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("vocab.shortcut"))

        ReadOnlyDictionarySettingsSection(
            title: "第1語彙",
            entries: firstVocabularyEntries,
            scrollIndexTitle: $firstVocabularyScrollIndexTitle,
            isScrollIndexVisible: $isFirstVocabularyScrollIndexVisible,
            listHeight: userVocabularyListHeight(for: firstVocabularyEntries.count),
            emptyMessage: isLoadingFirstVocabularyEntries
                ? "第1語彙を読み込み中..."
                : "第1語彙はまだ読み込まれていません。",
            description: "Dictionnaire système premier (読み取り専用) 追加や削除はできません。",
            actionButtonTitle: didLoadFirstVocabularyEntries
                ? "第1語彙を再読み込み"
                : "第1語彙を読み込む",
            actionButtonLoadingTitle: "第1語彙を読み込み中...",
            isActionLoading: isLoadingFirstVocabularyEntries,
            isActionDisabled: isLoadingSecondVocabularyEntries,
            onAction: {
                requestFirstSystemVocabularyEntriesLoadIfNeeded(force: true)
            }
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("vocab.first"))

        ReadOnlyDictionarySettingsSection(
            title: "第2語彙",
            entries: secondVocabularyEntries,
            scrollIndexTitle: $secondVocabularyScrollIndexTitle,
            isScrollIndexVisible: $isSecondVocabularyScrollIndexVisible,
            listHeight: userVocabularyListHeight(for: secondVocabularyEntries.count),
            emptyMessage: isLoadingSecondVocabularyEntries
                ? "第2語彙を読み込み中..."
                : "第2語彙はまだ読み込まれていません。",
            description: "Dictionnaire système secondaire (読み取り専用) 追加や削除はできません。",
            actionButtonTitle: didLoadSecondVocabularyEntries
                ? "第2語彙を再読み込み"
                : "第2語彙を読み込む",
            actionButtonLoadingTitle: "第2語彙を読み込み中...",
            isActionLoading: isLoadingSecondVocabularyEntries,
            isActionDisabled: isLoadingFirstVocabularyEntries,
            onAction: {
                requestSecondSystemVocabularyEntriesLoadIfNeeded(force: true)
            }
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("vocab.second"))
    }

    @ViewBuilder
    private var appInfoSettingsCards: some View {
        if !showsSetupStepsAtTop {
            SetupStepsSection(steps: setupSteps)
        }

        ThirdPartyLicensesSection()
            .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("info.licenses"))
    }

    private var fullAccessStatusCard: some View {
        FullAccessStatusSection(
            confirmedAt: keyboardFullAccessConfirmedAt,
            privacyPolicyURL: Self.privacyPolicyURL
        )
    }

    @ViewBuilder
    private var diagnosticsSettingsCards: some View {
        ConversionCacheSettingsSection(
            suspendMemorySlimmingEnabled: $suspendMemorySlimmingEnabled
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("diag.cache"))

        // フルアクセスがオン(確認済み)のときの置き場所。末尾、診断ログの前(3489)
        if isKeyboardCurrentlyEnabled,
            FullAccessStatusSection.isConfirmed(keyboardFullAccessConfirmedAt) {
            fullAccessStatusCard
        }

        // キーボード診断ログは開発ビルド専用(キーボード側の記録も
        // DEBUG 専用のため、リリースでは常に空。審査ガイドライン2.2対策)
        #if DEBUG
        // ワイン用語優先(デバッグ版専用。3805)。メニューには出さない
        WineTermPrioritySettingsSection()
        // 初期設定を選ぶ画面をもう一度出す(デバッグ版専用。既存の端末には出ない画面なので、確かめる手段。3926)
        InitialPresetChooserDebugRow(onShow: showInitialPresetChooserForDebug)
        KeyboardDiagnosticsSection(
            isSessionActive: keyboardDiagnosticsSessionActive,
            failSafeProfile: keyboardDiagnosticsFailSafeProfile,
            lastHeartbeatText: keyboardDiagnosticsLastHeartbeatText(),
            lastHeartbeatDate: keyboardDiagnosticsLastHeartbeatDate,
            fullAccessConfirmedAt: keyboardFullAccessConfirmedAt,
            lastEvent: keyboardDiagnosticsLastEvent,
            lastSessionID: keyboardDiagnosticsLastSessionID,
            installMarker: keyboardDiagnosticsInstallMarker,
            logLines: keyboardDiagnosticsLogLines,
            launchCount: keyboardDiagnosticsLaunchCount,
            attachFailureCount: keyboardDiagnosticsAttachFailureCount,
            attachLateRecoveryCount: keyboardDiagnosticsAttachLateRecoveryCount,
            onReload: {
                clearKeyboardDiagnosticsIfInstallChanged()
                loadKeyboardDiagnosticsState()
            },
            onCopy: { copyKeyboardDiagnosticsToPasteboard() },
            onCopyDetail: { copyKeyboardDiagnosticsToPasteboard(detail: true) },
            onClear: clearKeyboardDiagnosticsState
        )
        .settingsJumpAnchor(SettingsJumpMenu.sectionAnchorID("diag.log"))
        #endif

        Text("フリック入力に加えて、かな漢字変換・追加単語・抑制単語に対応しています。")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.screenBackground
                    .ignoresSafeArea()

                // UI は初期化(snapshot/migration)完了を待たず即表示する。初期化中は下の
                // initialLoadingToast(小さいトースト)を重ね、.disabled で操作だけ止める
                // (白背景の全画面 Loading で待たせない。ユーザ方針)。
                ScrollViewReader { scrollProxy in
                ScrollView {
                        // VStack: 設定カードは約 290 個のコントロールを持つ。一度に全部を作ると実機で初回フレームまで
                        // 400〜900ms(OS のハング検出 0.44s)だったので、2849 で LazyVStack にした。ただ LazyVStack は
                        // まだ作っていないカードの高さを見積もるので、題字のメニューで飛んだ先がずれ、飛び直しても着いたあとに
                        // 上下へ動いた(3702〜3709)。全部を作る VStack に戻し、作るのは 1 フレームに 1 塊ずつにする
                        // (buildSettingsCardsInStages。起動直後はロゴと説明だけを描く。3712、ユーザ指定)
                        VStack(alignment: .leading, spacing: 16) {
                            // 先頭へ戻すときの目印(高さ 0。タイトルタップで ここへ scrollTo する)
                            Color.clear
                                .frame(height: 0)
                                .id(Self.scrollTopAnchorID)

                            HStack {
                                Spacer(minLength: 0)

                                VStack(spacing: 4) {
                                    Image("AppLogoDisplay")
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 92, height: 92)
                                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                                        .shadow(color: Color.black.opacity(0.12), radius: 5, y: 2)
                                        // ロゴに触れた途端にメニュー(初期設定/YAML コピー/退避・復元/について)。
                                        // 指を項目まで滑らせて離すと実行(ContentView+LogoMenu.swift。3648 で長押しから「触れた途端」に変更)
                                        // ロゴの枠は再描画を起こさない入れ物へ書く。以前は preference → @State(logoMenuFrames)で、
                                        // スクロールの 1 フレームごとに枠が変わって ContentView の body 全体(設定の全カード)を作り直していた。
                                        // 一覧を LazyVStack から全部作る VStack に戻した 3712 から、スクロールが重くなった(3756、ユーザ報告)
                                        .onGeometryChange(for: CGRect.self) { proxy in
                                            proxy.frame(in: .global)
                                        } action: { newValue in
                                            logoMenuLogoFrameBox.frame = newValue
                                        }
                                        .highPriorityGesture(logoPressAndDragGesture)
                                        .accessibilityLabel("アプリロゴ")
                                        .accessibilityHint("触れると設定メニューを表示します")

                                    Text(Self.editionNumberText)
                                        .font(.system(size: 4, weight: .regular, design: .monospaced))
                                        .foregroundStyle(.secondary.opacity(0.9))
                                        .lineLimit(1)
                                        .scaleEffect(isEditionNumberPressed ? 6.0 : 1.0, anchor: .top)
                                        .animation(.easeOut(duration: 0.08), value: isEditionNumberPressed)
                                        .contentShape(Rectangle())
                                        .simultaneousGesture(
                                            DragGesture(minimumDistance: 0)
                                                .updating($isEditionNumberPressed) { _, state, _ in
                                                    state = true
                                                }
                                        )
                                        .zIndex(1)
                                        .accessibilityHidden(true)
                                }

                                Spacer(minLength: 0)
                            }

                        Text("écritu は日本語フリック入力のキーボードです。このアプリでは、キーボードの設定と語彙(追加・抑制・学習・ショートカット)を管理します。")
                            .font(.body)
                            .foregroundStyle(.secondary)

                        if showsSetupStepsAtTop {
                            SetupStepsSection(steps: setupSteps, onDismiss: { setupStepsDismissed = true })
                        }

                        // フルアクセスの状態(3466)。キーボードを有効にした後だけ出す。未確認のときは冒頭に置いて気づかせ、
                        // オンになったら末尾(診断ログの前)へ移す(ユーザ指定 3489)
                        if isKeyboardCurrentlyEnabled,
                            !FullAccessStatusSection.isConfirmed(keyboardFullAccessConfirmedAt) {
                            fullAccessStatusCard
                        }

                        // 設定カード群は初回フレームの後に、下の .task が 1 フレームに 1 塊ずつ作る
                        // (settingsCardStageCount 塊)。起動直後はロゴ+ヘッダーだけを即描画し、白背景の
                        // Loading 表示が長引かないようにする。
                        // ──── 配列(L) ────
                        if settingsCardStagesBuilt >= 1 {
                            layoutSettingsCards
                        }
                        // ──── 見た目(V) ────
                        if settingsCardStagesBuilt >= 2 {
                            displaySettingsCards
                        }
                        // ──── キーの割り当て(T) ────
                        if settingsCardStagesBuilt >= 3 {
                            keyAssignmentSettingsCards
                        }
                        // ──── 入力の動作(E) ────
                        if settingsCardStagesBuilt >= 4 {
                            inputSettingsCards
                        }
                        // ──── かな漢字変換の候補(X) ────
                        if settingsCardStagesBuilt >= 5 {
                            conversionSettingsCards
                        }
                        if settingsCardStagesBuilt >= 6 {
                            conversionLateSettingsCards
                        }
                        // ──── 候補の追加(C) ────
                        if settingsCardStagesBuilt >= 7 {
                            candidateSourceSettingsCards
                        }
                        // ──── 書式(F)、部首(R)、iPad(P) ────
                        if settingsCardStagesBuilt >= 8 {
                            formatSettingsCards
                        }
                        // ──── 語彙管理、アプリ情報(分類が 1 つ増えたので 1 塊にまとめ、body の枝を 10 のままにする。3899) ────
                        if settingsCardStagesBuilt >= 9 {
                            vocabularySettingsCards
                            appInfoSettingsCards
                        }
                        // ──── 診断 ────
                        if settingsCardStagesBuilt >= 10 {
                            diagnosticsSettingsCards
                        }
                        }
                        .padding(20)
                    }
                    .disabled(isBootstrappingInitialData)
                    // ロゴメニューの表示中はスクロールを止める。止めないと指を項目へ下ろした
                    // 瞬間に ScrollView のパンがドラッグを奪い、メニューは残るが項目が選ばれない(2762)
                    .scrollDisabled(isLogoMenuPressed || isTitleMenuPressed)
                    .onChange(of: scrollToTopTrigger) { _, _ in
                        withAnimation(.easeOut(duration: 0.3)) {
                            scrollProxy.scrollTo(Self.scrollTopAnchorID, anchor: .top)
                        }
                    }
                    // 題字のメニューで選んだ項目へ飛ぶ(startSettingsJump。3699/3712)
                    .onChange(of: settingsJumpRequest) { _, request in
                        guard let request else {
                            return
                        }
                        startSettingsJump(request, proxy: scrollProxy)
                    }
                }
            }
            .task {
                // 途中で画面から外れて止まった(下の画面へ移った)ときは、戻ったときに続きから作る
                guard settingsCardStagesBuilt < Self.settingsCardStageCount else {
                    return
                }
                await buildSettingsCardsInStages()
            }
            .onAppear {
                handleContainerAppAppear()
            }
            .onChange(of: settingsSyncSignature) { _, _ in
                SettingsSyncNotification.postSettingsDidChange()
                showFullAccessSettingsNoticeIfNeeded()
            }
            .onChange(of: userDictionaryCandidateDisplayModeRawValue) { _, newValue in
                // 「使う」にしたとき、iOS のユーザ辞書の ☻ 語をショートカットへ取り込む予約(3244)
                guard UserDictionaryCandidateDisplayModeOption(rawValue: newValue) == .on else {
                    // 「使わない」にしたら、拡張が共有領域に残した iOS ユーザ辞書の表(読み→候補)をその場で消す(3305)。
                    // 拡張側も次の表示で消すが、キーボードを開くまで残るのを待たせない。表は 3318 からファイル
                    // (連絡先の対応表と同じ場所・同じ保護)
                    ContactCacheCipher.removeCompactFile(
                        appGroupID: SettingsKeys.appGroupID,
                        fileName: ContactCacheCipher.userLexiconCompactFileName
                    )
                    Self.sharedDefaults?.removeObject(forKey: SettingsKeys.supplementaryLexiconIndexSignature)
                    // 取り込んだ ☻ 語のうち一覧に残っているものも外す(編集したものは文字列が変わるので残る。
                    // セキュリティー検査 2026-10-25)
                    removeImportedUserDictionaryShortcutCandidates()
                    return
                }
                Self.sharedDefaults?.set(true, forKey: SettingsKeys.kanaKanjiUserDictionaryShortcutImportPending)
            }
            .onChange(of: contactCandidateDisplayModeRawValue) { _, newValue in
                let mode = ContactCandidateDisplayModeOption(rawValue: newValue) ?? .off

                guard mode != .off else {
                    syncContactCandidatesCacheFromContainerApp()
                    return
                }

                // 許可の確認の終わりに対応表を作り直す(requestContactsAccessIfNeeded の末尾)。以前はここでも続けて
                // 作り直していて、許可済みの端末では連絡先を 2 回読んでいた(3837)
                requestContactsAccessIfNeededInBackground()
            }
            .onChange(of: scenePhase) { _, newPhase in
                // トーストは、消える前に他のアプリへ切り替えると、戻ったときにまだ出ていた(消すタイマーは止められた
                // プロセスでは進まない。ユーザ報告 3783)。前面を離れたらその場で消す
                if newPhase != .active, settingsToastMessage != nil {
                    settingsToastMessage = nil
                }
                guard newPhase == .active else {
                    return
                }

                // 有効化状態を読み直す(設定アプリで有効化して戻ってきた直後に反映。2790)
                isKeyboardCurrentlyEnabled = Self.detectKeyboardEnabled()
                // 設定アプリでフルアクセスをオンにしてキーボードを開き、戻ってきた直後に反映(3466)
                keyboardFullAccessConfirmedAt = Self.readKeyboardFullAccessConfirmedAt()

                // バックグラウンド滞在中に拡張が書いた診断(起動/未到達カウント・
                // ログ行)を表示へ反映する。onAppearは復帰では再発火しないため、
                // ここで再読込しないと診断セクションが古いスナップショットのまま残る。
                clearKeyboardDiagnosticsIfInstallChanged()
                recordKeyboardExtensionRegistrationState()
                loadKeyboardDiagnosticsState()
                // 学習語彙は拡張が書く語彙リスト。起動時のスナップショットのままだと、
                // アプリを背景に置いて打っている間の学習(ぴの→ピノ)が一覧に出ず「学習されていないのに
                // 候補順が変わった」ように見える(ユーザ報告 3113)。抑制はこのアプリしか書かないので対象外
                loadLearnedDictionaryEntries()
                // 追加語彙もカタカナのチップのタップで拡張が書く(4127)。読み直さないと一覧に出ない(ユーザ報告 4127)
                loadAjoutVocabularyEntries()
                // ショートカット語彙も拡張が書く(絵文字/顔文字の確定を先頭へ足す。3243)ので読み直す
                loadShortcutDictionaryEntries()
                // 設定アプリで連絡先の許可を取り消して戻ってきたら、対応表をその場で消す(3310)
                removeContactCandidatesCacheIfAccessRevoked()

                if shouldUseContactCandidates {
                    syncContactCandidatesCacheFromContainerApp()
                    SettingsSyncNotification.postSettingsDidChange()
                }
            }
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            // ナビバー(タイトル écritu)は最初から出す。以前は初期ロード中に隠していた
            // (7d5226a: ローディングの縦位置合わせ)が、UI を即表示する方式(cf4a75c)以降は
            // ローディング表示が NavigationStack 外の overlay になりナビバーの有無に影響されない。
            // 隠したままだと初期化完了時にナビバーが現れてロゴ以下がガクンと下がる(2766)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    // 触れた途端に設定の各項目へ飛ぶメニュー、そのまま離せば先頭へ戻る(3205/3699。ContentView+LogoMenu.swift)
                    Text("écritu")
                        .font(.custom("SnellRoundhand-Bold", size: 34))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .contentShape(Rectangle())
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .global)
                        } action: { newValue in
                            titleMenuTitleFrame = newValue
                        }
                        .background {
                            WindowFrameReader { titleMenuTitleWindowFrame = $0 }
                        }
                        .highPriorityGesture(titlePressAndDragGesture)
                        .accessibilityLabel("écritu")
                        .accessibilityHint("一番上へ戻る")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction {
                            scrollToTopTrigger += 1
                        }
                }
            }
#endif
        }
        // ナビバーの内側ではなくデバイスのセーフエリア中央に乗せ、
        // 起動時の他のローディング表示と縦位置を揃える。
        .overlay {
            initialLoadingToast
        }
        .overlay {
            settingsToast
        }
        .overlay {
            logoMenuOverlay
        }
        .overlay {
            titleMenuOverlay
        }
        .overlay {
            initialPresetChooserOverlay
        }
        .alert(
            pendingLogoMenuAction?.title ?? "",
            isPresented: Binding(
                get: { pendingLogoMenuAction != nil },
                set: { if !$0 { pendingLogoMenuAction = nil } }
            ),
            presenting: pendingLogoMenuAction
        ) { action in
            Button("適用", role: .destructive) {
                confirmLogoMenuAction(action)
            }
            Button("キャンセル", role: .cancel) {}
        } message: { action in
            Text(logoMenuConfirmationMessage(for: action))
        }
        .alert(
            logoMenuInfo?.title ?? "",
            isPresented: Binding(
                get: { logoMenuInfo != nil },
                set: { if !$0 { logoMenuInfo = nil } }
            ),
            presenting: logoMenuInfo
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { info in
            Text(info.message)
        }
    }
}

#Preview {
    ContentView()
}
