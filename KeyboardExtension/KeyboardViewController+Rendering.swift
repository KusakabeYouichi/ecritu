import UIKit

// キーボードの描画設定(RenderConfiguration)の構築と、それを SwiftUI ルートビューへ
// 橋渡しする処理。設定の読み出しヘルパは +Settings、候補提示は +CandidatePresentation に
// あり、本ファイルはそれらを集約して 1 つの RenderConfiguration / KeyboardRootView を組む。
extension KeyboardViewController {
    // 描画に必要な設定を一括で保持する値型(差分検出で再描画要否を判定)。
    struct RenderConfiguration: Equatable {
        let directionProfile: FlickDirectionProfile
        let kanaLayoutMode: KanaLayoutMode
        let kanaModifierPlacementMode: KanaModifierPlacementMode
        let kanaYaBracketMode: KanaYaBracketMode
        let numberLayoutMode: NumberLayoutMode
        let latinLayoutMode: LatinLayoutMode
        let accentPaletteRawValue: String
        let isSystemDictionaryFallback: Bool
        let hasFullAccess: Bool
        let keyboardBackgroundThemeRawValue: String
        // 候補の文字(V.3)。tokushima 方式で apple を選んでいたら 16pt に落としたあとの値
        let candidateFontStyle: CandidateFontStyle
        let reservesCandidateCompositionRow: Bool
        let basicSymbolOrderRawValue: String
        let temperatureUnitRawValue: String
        let quotationStyles: [QuotationStyle]
        // 絵文字の一覧から外す絵文字(C.1 の抑制。4135)
        let suppressedEmojis: Set<String>
        let radicalStrokeCountStyleRawValue: String
        let spaceToastTrigger: Int
        let returnKeySystemImageName: String?
        // UIReturnKeyType の文字ラベル(送信/開く/完了/次へ/移動 等。nil=⏎)。2785
        let returnKeyTitleOverride: String?
        let isReturnKeyEnabled: Bool
        let kanaFlickGuideDisplayMode: FlickGuideDisplayMode
        let latinFlickGuideDisplayMode: FlickGuideDisplayMode
        let numberFlickGuideDisplayMode: FlickGuideDisplayMode
        let modifierFlickGuideDisplayMode: FlickGuideDisplayMode
        let keyRepeatInitialDelay: TimeInterval
        let keyRepeatInterval: TimeInterval
        let leftModeSwitchNumberKeyRightFlickActionRawValue: String
        let leftModeSwitchLatinKeyRightFlickActionRawValue: String
        let leftModeSwitchKanaKeyRightFlickActionRawValue: String
        let kanaModeSwitcherTapActionRawValue: String
        let kanaModeSwitcherRightFlickActionRawValue: String
        let compactKeyboardSwitchKeyRightFlickActionRawValue: String
        let compactKeyboardSwitchKeyUpFlickActionRawValue: String
        let kanaPostModifierEmptyTapActionRawValue: String
        let kanaPostModifierEmptyTapKaomojiCategoryID: String
        let kanaPostModifierEmptyTapEmojiCategoryID: String
        let kanaPostModifierEmptyTapSymbolCategoryID: String
        let kanaPostModifierFlickDakutenEnabled: Bool
        let shortcutVocabularyRecentsFirst: Bool
        let landscapeCandidateSideRawValue: String
        let landscapeNumberPaneSideRawValue: String
        let landscapeLatinSuggestionModeRawValue: String
        // P.1 iPad の列の並び(縦画面・横画面)。変えたら差分検出で面を作り直す
        let padPortraitColumnOrderRawValue: String
        let padLandscapeColumnOrderRawValue: String
        let showsNextKeyboardKey: Bool
        // キーボードビューのウィンドウ座標の枠(0.5pt 丸め)。iPad 互換モードでは UIScreen.main(iPad 全幅)
        // と食い違い、幅の見積もりを UIScreen から取ると盤面が中央の箱からはみ出す(2786)。zero=未レイアウト
        let containerFrame: CGRect
        // 枠の外(ホームインジケーターの帯)にある下端セーフエリアの量。高さの表はこのぶんを
        // 引いた値を要求しているのに、面を組む側は下の余白を足したままで二重になっていた(3164)
        let bottomSafeAreaOutsideFrame: CGFloat
        // 広い横画面(iPhone Duo の内画面。3570)。開閉・回転で変わったら差分検出で面を作り直す
        var usesWideLandscapeLayout: Bool = false
        // iPad 用の配列(PadSideBySideLayout)を使うか・数字を出すか。回転・幅の変化で面を作り直す
        var usesPadSideBySideLayout: Bool = false
        var padSideBySideIsLandscape: Bool = false
        // 大きな画面の iPhone(Duo の内画面)を縦で使うとき、ホストが申告より高い窓を渡してくるぶん(3570)
        var largePortraitExtraHeight: CGFloat = 0
        // 横向きでカメラのぶん膨らんだ下の安全領域の代わりに、面の下に空ける量(Duo の外画面。3570)
        var replacedLandscapeBottomInset: CGFloat = 0
        // 面の高さ(ホスト枠の補正の帯を除く。3265)。containerFrame は帯を含む
        var faceHeight: CGFloat = 0
        // 折りたたみの iPhone(Duo)か。Duo 向けの面の調整はこの旗の内側だけで行なう(3570)
        var isFoldablePhone: Bool = false
        let shortcutVocabulary: [String]
        var composingText: String
        // tokushima(3211): 候補欄に下線付きで出す未確定(他の方式では空)
        var internalCompositionPreviewText: String
        var conversionCandidates: [String]
        var selectedConversionCandidateIndex: Int?
        var latinSuggestionQuery: String
        var latinSuggestions: [String]
        let showsParenthesesWrapper: Bool
        // フィールドの keyboardType から決まる初期入力モード。フィールド移動で trait が
        // 変わったときに rootView 差し替えガード(== / equalIgnoringCandidateBar)を通すため
        // configuration に含める(4.4.1: 数字・小数フィールドへの追従)
        let initialInputMode: KeyboardInputMode

        // 候補バー系(composing/変換候補/選択位置/ラテン文字サジェスト)を除いた等価判定。
        // これが等しい打鍵ではキー盤面に影響がなく、rootView 差し替えを省略できる。
        func equalIgnoringCandidateBar(_ other: RenderConfiguration) -> Bool {
            var normalizedSelf = self
            var normalizedOther = other
            normalizedSelf.clearCandidateBarFields()
            normalizedOther.clearCandidateBarFields()
            return normalizedSelf == normalizedOther
        }

        // 候補バー系 5 フィールドだけ空にする(比較用)。以前は全 45 フィールドを転記して再構築していた
        private mutating func clearCandidateBarFields() {
            composingText = ""
            internalCompositionPreviewText = ""
            conversionCandidates = []
            selectedConversionCandidateIndex = nil
            latinSuggestionQuery = ""
            latinSuggestions = []
        }
    }

    // 候補バー系の状態を publish する(値が同じなら publish しない — SwiftUI の無駄な
    // 再評価を避ける)。
    func updateCandidateBarModel(from configuration: RenderConfiguration) {
        let model = candidateBarModel
        // 後置修飾ボタンの状態も publish 経由(2686)。直前文脈から毎回算出する
        let postModifierState = FlickKanaLayout.postModifierButtonState(
            contextBeforeInput: postModifierContextForRender()
        )
        if model.kanaPostModifierButtonState != postModifierState {
            model.kanaPostModifierButtonState = postModifierState
        }
        if model.composingText != configuration.composingText {
            model.composingText = configuration.composingText
        }
        if model.internalCompositionPreviewText != configuration.internalCompositionPreviewText {
            model.internalCompositionPreviewText = configuration.internalCompositionPreviewText
        }
        if model.conversionCandidates != configuration.conversionCandidates {
            model.conversionCandidates = configuration.conversionCandidates
        }
        if model.selectedConversionCandidateIndex != configuration.selectedConversionCandidateIndex {
            model.selectedConversionCandidateIndex = configuration.selectedConversionCandidateIndex
        }
        if model.latinSuggestionQuery != configuration.latinSuggestionQuery {
            model.latinSuggestionQuery = configuration.latinSuggestionQuery
        }
        if model.latinSuggestions != configuration.latinSuggestions {
            model.latinSuggestions = configuration.latinSuggestions
        }
    }

    // 後置修飾(濁点/小書き等)の判定に使う「直前文脈」。未確定入力→変換確定文脈→
    // 同期済み末尾→本文、の順で最初に非空のものを採る。
    // 後置修飾ボタンの表示状態(アヒルの大小・濁点/半濁点の印)を決める文脈。
    //
    // 後置修飾は未確定文字にしか作用しない(applyKanaPostModifier は確定済み文字列の末尾に
    // 濁点/半濁点/小書きを適用しない)。したがって表示も未確定文字だけから決める。
    // 以前は未確定が無いとき activeConversion.committedText → lastSynchronizedContextBeforeInputTail
    // → currentTextContextBeforeInput() と確定済み文脈へ落ちていたため、キーが作用しない
    // 状況で「小書きにできる」印(小さいアヒル)が出ていた。さらに lastSynchronized… は
    // 診断リセット時にしか空に戻らないキャッシュで、ホスト側で文字を消しても古い末尾を
    // 根拠に小さいアヒルが残り続けた(ユーザ報告 2755)。
    // mountain view でカーソルが未確定の途中にあるときは、カーソルの左(後置修飾を当てる字)で決める(3697)
    private func postModifierContextForRender() -> String? {
        let context = effectiveComposingRawText
        return context.isEmpty ? nil : context
    }

    // 修飾キーのフリックガイド表示: 個別設定があればそれ、無ければ かな 設定を継承。
    private func resolvedModifierFlickGuideDisplayMode(
        from sharedDefaults: UserDefaults?,
        kanaFallback: FlickGuideDisplayMode
    ) -> FlickGuideDisplayMode {
        guard sharedDefaults?.object(forKey: SharedDefaultsKeys.modifierFlickGuideDisplayMode) != nil else {
            return kanaFallback
        }
        return sharedFlickGuideDisplayModeValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.modifierFlickGuideDisplayMode
        )
    }

    func makeRenderConfiguration() -> RenderConfiguration {
        updateMemoryFailSafeProfile(trigger: "makeRenderConfiguration")

        let sharedDefaults = self.sharedDefaults
        let candidateSourceMode = currentKanaKanjiCandidateSourceMode(from: sharedDefaults)
        let candidatePresentation = currentCandidatePresentationForRender(
            systemCandidateMode: candidateSourceMode
        )
        let directionProfile = sharedEnumValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.directionProfile,
            fallback: FlickDirectionProfile.ecritu
        )
        let kanaLayoutMode = sharedEnumValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaLayoutMode,
            fallback: KanaLayoutMode.fiveByTwo
        )
        let kanaModifierPlacementMode = sharedEnumValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaModifierPlacement,
            fallback: KanaModifierPlacementMode.prefix
        )
        let kanaYaBracketMode = sharedEnumValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaYaBracketStyle,
            fallback: KanaYaBracketMode.doubleCorner
        )
        let numberLayoutMode = sharedEnumValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.numberLayoutMode,
            fallback: NumberLayoutMode.calculette
        )
        let latinLayoutMode = sharedEnumValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.latinLayoutMode,
            fallback: LatinLayoutMode.azerty
        )
        // MEMFORENSICS(時限計測 2624): 配列設定の化け(勝手な書き換わり/キー欠落)の監視。
        // 剥がすときはこのブロックと KeyboardMemoryForensics.swift を削除
        MemoryForensics.noteLayoutSettingsSnapshot(
            "kana=\(sharedDefaults?.string(forKey: SharedDefaultsKeys.kanaLayoutMode) ?? "欠落")"
                + " latin=\(sharedDefaults?.string(forKey: SharedDefaultsKeys.latinLayoutMode) ?? "欠落")"
                + " number=\(sharedDefaults?.string(forKey: SharedDefaultsKeys.numberLayoutMode) ?? "欠落")"
        )
        let accentPaletteRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.accentPalette,
            fallback: "emeraude"
        )
        let keyboardBackgroundThemeRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.keyboardBackgroundTheme,
            fallback: "bleu"
        )
        let candidateFontStyle = CandidateFontStyle.effective(
            rawValue: sharedDefaults?.string(forKey: SharedDefaultsKeys.candidateFontStyle),
            usesInternalCompositionPreview: usesInternalCompositionPreview
        )
        let basicSymbolOrderRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.basicSymbolOrder,
            fallback: "ascii"
        )
        let temperatureUnitRawValue = currentTemperatureUnit().rawValue
        let quotationStyles = QuotationStyle.selection(
            rawValue: sharedDefaults?.string(forKey: QuotationStyle.sharedDefaultsKey)
        )
        let suppressedEmojis = currentSuppressedConfusableEmojis(from: sharedDefaults)
        let radicalStrokeCountStyleRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.radicalStrokeCountStyle,
            fallback: ""
        )
        let returnKeyType = textDocumentProxy.returnKeyType
        let hasAnyText = textDocumentProxy.hasText
        let hasPendingComposingText = !candidatePresentation.composingText.isEmpty
        let returnKeySystemImageName: String? = returnKeyType == .search ? "magnifyingglass" : nil
        // .search 以外の種別も表示に反映する(以前は全部 ⏎ で、送信欄で「改行」と読まれていた。2785)
        let returnKeyTitleOverride: String? = returnKeyType.flatMap(Self.returnKeyTitle(for:))
        let isReturnKeyEnabled = hasPendingComposingText || (returnKeyType == .search ? hasAnyText : true)
        let kanaFlickGuideDisplayMode = sharedFlickGuideDisplayModeValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaFlickGuideDisplayMode
        )
        let latinFlickGuideDisplayMode = sharedFlickGuideDisplayModeValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.latinFlickGuideDisplayMode
        )
        let numberFlickGuideDisplayMode = sharedFlickGuideDisplayModeValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.numberFlickGuideDisplayMode
        )
        let modifierFlickGuideDisplayMode = resolvedModifierFlickGuideDisplayMode(
            from: sharedDefaults,
            kanaFallback: kanaFlickGuideDisplayMode
        )
        let keyRepeatInitialDelay = sharedDoubleValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.keyRepeatInitialDelay,
            fallback: 0.5,
            range: 0.1...0.8
        )
        let keyRepeatInterval = sharedDoubleValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.keyRepeatInterval,
            fallback: 0.1,
            range: 0.05...0.2
        )
        // 左端のモード切り替え列の割り当て(T.4)。fallback は組み込みの初期値(App の builtInDefaultValues と同じ)
        let leftModeSwitchNumberKeyRightFlickActionRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.leftModeSwitchNumberKeyRightFlickAction,
            fallback: "formattedNumber"
        )
        let leftModeSwitchLatinKeyRightFlickActionRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.leftModeSwitchLatinKeyRightFlickAction,
            fallback: "emoji"
        )
        let leftModeSwitchKanaKeyRightFlickActionRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.leftModeSwitchKanaKeyRightFlickAction,
            fallback: "kanjiRadical"
        )
        let kanaModeSwitcherTapActionRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaModeSwitcherTapAction,
            fallback: "emoji"
        )
        let kanaModeSwitcherRightFlickActionRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaModeSwitcherRightFlickAction,
            fallback: "kaomoji"
        )
        // 🌐 キーの右・上は、新しいキーが無ければ 3617 までの保存値(右=kanaModeSwitcherRightFlickAction、
        // 上=旧 kanaModeSwitcherUpFlickAction)を読む。コンテナーアプリが起動すれば新しいキーへ写される
        let compactKeyboardSwitchKeyRightFlickActionRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.compactKeyboardSwitchKeyRightFlickAction,
            fallback: kanaModeSwitcherRightFlickActionRawValue
        )
        let compactKeyboardSwitchKeyUpFlickActionRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.compactKeyboardSwitchKeyUpFlickAction,
            fallback: sharedStringValue(
                from: sharedDefaults,
                key: SharedDefaultsKeys.legacyKanaModeSwitcherUpFlickAction,
                fallback: "symbols"
            )
        )
        let kanaPostModifierEmptyTapActionRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaPostModifierEmptyTapAction,
            fallback: "kaomoji"
        )
        let kanaPostModifierEmptyTapKaomojiCategoryID = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaPostModifierEmptyTapKaomojiCategory,
            fallback: "shortcut"  // 初期設定は ショートカット(App の KaomojiCategoryChoice.defaultID と揃える。3241)
        )
        let kanaPostModifierEmptyTapEmojiCategoryID = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaPostModifierEmptyTapEmojiCategory,
            fallback: "0"
        )
        let kanaPostModifierEmptyTapSymbolCategoryID = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaPostModifierEmptyTapSymbolCategory,
            fallback: "0"
        )
        let kanaPostModifierFlickDakutenEnabled = sharedBoolValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaPostModifierFlickDakutenEnabled,
            fallback: true
        )
        let shortcutVocabularyRecentsFirst = sharedBoolValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.shortcutVocabularyRecentsFirst,
            fallback: true
        )
        let landscapeCandidateSideRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.landscapeCandidateSide,
            fallback: "left"
        )
        let landscapeNumberPaneSideRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.landscapeNumberPaneSide,
            fallback: "left"
        )
        let landscapeLatinSuggestionModeRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.landscapeLatinSuggestionMode,
            fallback: "sidebar"
        )
        let padPortraitColumnOrderRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.padPortraitColumnOrder,
            fallback: PadColumnOrder.standardEncoded
        )
        let padLandscapeColumnOrderRawValue = sharedStringValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.padLandscapeColumnOrder,
            fallback: PadColumnOrder.standardEncoded
        )
        let latinSuggestionQuery = currentLatinSuggestionQueryFromTextContext()
        let latinSuggestions = currentLatinSuggestions()

        let containerFrame = Self.roundedToHalfPoint(view.convert(view.bounds, to: nil))
        return RenderConfiguration(
            directionProfile: directionProfile,
            kanaLayoutMode: kanaLayoutMode,
            kanaModifierPlacementMode: kanaModifierPlacementMode,
            kanaYaBracketMode: kanaYaBracketMode,
            numberLayoutMode: numberLayoutMode,
            latinLayoutMode: latinLayoutMode,
            accentPaletteRawValue: accentPaletteRawValue,
            isSystemDictionaryFallback: kanaKanjiStore.isSystemDictionaryFallback(),
            hasFullAccess: hasFullAccess,
            keyboardBackgroundThemeRawValue: keyboardBackgroundThemeRawValue,
            candidateFontStyle: candidateFontStyle,
            reservesCandidateCompositionRow: candidateFontStyle.reservesCompositionRow(
                usesInternalCompositionPreview: usesInternalCompositionPreview
            ),
            basicSymbolOrderRawValue: basicSymbolOrderRawValue,
            temperatureUnitRawValue: temperatureUnitRawValue,
            quotationStyles: quotationStyles,
            suppressedEmojis: suppressedEmojis,
            radicalStrokeCountStyleRawValue: radicalStrokeCountStyleRawValue,
            spaceToastTrigger: spaceToastTrigger,
            returnKeySystemImageName: returnKeySystemImageName,
            returnKeyTitleOverride: returnKeyTitleOverride,
            isReturnKeyEnabled: isReturnKeyEnabled,
            kanaFlickGuideDisplayMode: kanaFlickGuideDisplayMode,
            latinFlickGuideDisplayMode: latinFlickGuideDisplayMode,
            numberFlickGuideDisplayMode: numberFlickGuideDisplayMode,
            modifierFlickGuideDisplayMode: modifierFlickGuideDisplayMode,
            keyRepeatInitialDelay: keyRepeatInitialDelay,
            keyRepeatInterval: keyRepeatInterval,
            leftModeSwitchNumberKeyRightFlickActionRawValue: leftModeSwitchNumberKeyRightFlickActionRawValue,
            leftModeSwitchLatinKeyRightFlickActionRawValue: leftModeSwitchLatinKeyRightFlickActionRawValue,
            leftModeSwitchKanaKeyRightFlickActionRawValue: leftModeSwitchKanaKeyRightFlickActionRawValue,
            kanaModeSwitcherTapActionRawValue: kanaModeSwitcherTapActionRawValue,
            kanaModeSwitcherRightFlickActionRawValue: kanaModeSwitcherRightFlickActionRawValue,
            compactKeyboardSwitchKeyRightFlickActionRawValue: compactKeyboardSwitchKeyRightFlickActionRawValue,
            compactKeyboardSwitchKeyUpFlickActionRawValue: compactKeyboardSwitchKeyUpFlickActionRawValue,
            kanaPostModifierEmptyTapActionRawValue: kanaPostModifierEmptyTapActionRawValue,
            kanaPostModifierEmptyTapKaomojiCategoryID: kanaPostModifierEmptyTapKaomojiCategoryID,
            kanaPostModifierEmptyTapEmojiCategoryID: kanaPostModifierEmptyTapEmojiCategoryID,
            kanaPostModifierEmptyTapSymbolCategoryID: kanaPostModifierEmptyTapSymbolCategoryID,
            kanaPostModifierFlickDakutenEnabled: kanaPostModifierFlickDakutenEnabled,
            shortcutVocabularyRecentsFirst: shortcutVocabularyRecentsFirst,
            landscapeCandidateSideRawValue: landscapeCandidateSideRawValue,
            landscapeNumberPaneSideRawValue: landscapeNumberPaneSideRawValue,
            landscapeLatinSuggestionModeRawValue: landscapeLatinSuggestionModeRawValue,
            padPortraitColumnOrderRawValue: padPortraitColumnOrderRawValue,
            padLandscapeColumnOrderRawValue: padLandscapeColumnOrderRawValue,
            // iPad のフローティング表示では、システムが箱の下のバーに 🌐 を出すのに
            // needsInputModeSwitchKey=true が返るので二重になる。フル表示では純正同様に枠内の 🌐 が
            // 必要(システムは枠外に出さない)。箱の幅が画面より明らかに狭いときだけ抑える(2788)
            // needsInputModeSwitchKey は viewDidAppear で取った値を使う。描画ごとに直接読むと、ホスト接続前の
            // 呼び出しとして UIKit がエラーログを出し続ける(実機統合ログで 30 分に 1,244 件。2824)
            showsNextKeyboardKey: cachedNeedsInputModeSwitchKey && !Self.isIPadFloatingContainer(containerFrame),
            containerFrame: containerFrame,
            bottomSafeAreaOutsideFrame: bottomSafeAreaOutsideKeyboardFrame(),
            usesWideLandscapeLayout: isWideLandscapePhone(),
            usesPadSideBySideLayout: usesPadSideBySideLayout(containerWidth: containerFrame.width),
            padSideBySideIsLandscape: padSideBySideIsLandscape(containerWidth: containerFrame.width),
            largePortraitExtraHeight: largePortraitExtraHeight,
            replacedLandscapeBottomInset: replacedLandscapeBottomInset(),
            // 普通の iPhone は 0 に固定(高さが変わるたびに設定の差分で作り直さないように)。
            // iPad 用の配列でも渡す(記号などの面の下段バーを最下段に揃えるため。portraitPanelSlack。4008)
            faceHeight: isFoldablePhone || usesPadSideBySideLayout(containerWidth: containerFrame.width)
                ? hostContentHeight
                : 0,
            isFoldablePhone: isFoldablePhone,
            shortcutVocabulary: effectiveShortcutVocabularyForRender(),
            composingText: candidatePresentation.composingText,
            internalCompositionPreviewText: internalCompositionPreviewTextForRender,
            conversionCandidates: candidatePresentation.candidates,
            selectedConversionCandidateIndex: candidatePresentation.selectedIndex,
            latinSuggestionQuery: latinSuggestionQuery,
            latinSuggestions: latinSuggestions,
            showsParenthesesWrapper: hasParenthesesWrapper,
            initialInputMode: preferredInitialInputMode()
        )
    }

    // フィールドの keyboardType に入力モードを追従させる(App Store ガイドライン
    // 4.4.1: 数字・小数用のキーボードタイプへの対応)。数値系フィールドでは数字モードで
    // 開く。それ以外は かな。同一フィールド内のユーザ手動切替は上書きしない(trait が
    // 変わったフィールド移動時のみ、rootView の .onChange(of: initialInputMode) で追従)。
    func preferredInitialInputMode() -> KeyboardInputMode {
        Self.initialInputMode(for: textDocumentProxy.keyboardType)
    }

    static func initialInputMode(for keyboardType: UIKeyboardType?) -> KeyboardInputMode {
        switch keyboardType {
        case .numberPad, .decimalPad, .asciiCapableNumberPad, .phonePad, .numbersAndPunctuation:
            return .number
        case .URL, .asciiCapable:
            // ASCII系フィールドはラテン面で開く(IsASCIICapable 申告とセット)。数字・記号は面切替で到達できる
            return .latin
        default:
            // メールの欄(.emailAddress)はかな面。メールの[宛先]は名前で連絡先を引く欄でもあり、
            // 連絡先の[メールを追加]と届く性質が全部同じで見分けられない(3588 の実機ログ)
            return .kana
        }
    }

    func makeRootView(from configuration: RenderConfiguration) -> KeyboardRootView {
        let rootViewYaBracketMode = configuration.kanaYaBracketMode
        var rootView = KeyboardRootView(
            onTextInput: { [weak self] text in
                self?.handleTextInput(text)
            },
            onDeleteBackward: { [weak self] in
                self?.handleDeleteBackward()
            },
            onLookupRadicalEntries: { [weak self] radical in
                self?.kanaKanjiConverter.store.kanjiRadicalIndex().entries(radical: radical) ?? []
            },
            onLookupKanjiReading: { [weak self] reading in
                self?.kanaKanjiConverter.store.kanjiReadingIndex().matches(reading: reading) ?? []
            },
            onSpace: { [weak self] in
                self?.handleSpaceInput()
            },
            onReturn: { [weak self] in
                self?.handleReturnInput()
            },
            onAdvanceKeyboard: { [weak self] in
                // 勝手に Apple のキーボードへ替わる件の切り分け(ユーザ報告 3915)。この行が無ければ、自前の地球儀キーでは替えていない
                self?.appendKeyboardDiagnosticsLog("地球儀キーで次のキーボードへ", critical: true)
                self?.advanceToNextInputMode()
            },
            onDismissKeyboard: { [weak self] in
                self?.dismissKeyboard()
            },
            onApplyKanaPostModifier: { [weak self] buttonState, preferLatestContext in
                self?.applyKanaPostModifier(
                    buttonState,
                    preferLatestContext: preferLatestContext
                ) ?? .ignored
            },
            onToggleParenthesesWrapper: { [weak self] in
                self?.toggleParenthesesWrapper()
            },
            onSelectConversionCandidate: { [weak self] index in
                self?.handleConversionCandidateSelection(index)
            },
            onCommitComposingText: { [weak self] in
                self?.handleCommitComposingText()
            },
            onCommitComposingTextAsKatakana: { [weak self] in
                self?.handleCommitComposingTextAsKatakana()
            },
            onCommitKatakanaChip: { [weak self] in
                self?.handleCommitKatakanaChip()
            },
            onUpgradeRecentKanaCommitToKatakana: { [weak self] in
                guard let self else {
                    return false
                }

                let upgraded = self.upgradeRecentKanaCommitToKatakana()

                if upgraded {
                    self.refreshKeyboardStateAsync()
                }

                return upgraded
            },
            onInputModeChanged: { [weak self] mode, changeDetail in
                self?.handleInputModeChanged(mode, changeDetail: changeDetail)
            },
            onMemoryDebugDisplayRefreshRequested: { [weak self] face in
                self?.refreshMemoryPressureDebugDisplay(trigger: "面切替(\(face))")
            },
            onFormattedNumberCategoryChanged: { [weak self] in
                // カレンダー↔単位でキーボード高さが変わるため、カテゴリー変更で高さを再計算する。
                self?.updateKeyboardHeightIfNeeded()
            },
            showsNextKeyboardKey: configuration.showsNextKeyboardKey,
            containerFrame: configuration.containerFrame,
            bottomSafeAreaOutsideFrame: configuration.bottomSafeAreaOutsideFrame,
            directionProfile: configuration.directionProfile,
            kanaLayoutMode: configuration.kanaLayoutMode,
            kanaModifierPlacementMode: configuration.kanaModifierPlacementMode,
            numberLayoutMode: configuration.numberLayoutMode,
            latinLayoutMode: configuration.latinLayoutMode,
            accentPaletteRawValue: configuration.accentPaletteRawValue,
            isSystemDictionaryFallback: configuration.isSystemDictionaryFallback,
            hasFullAccess: configuration.hasFullAccess,
            basicSymbolOrderRawValue: configuration.basicSymbolOrderRawValue,
            temperatureUnitRawValue: configuration.temperatureUnitRawValue,
            quotationStyles: configuration.quotationStyles,
            suppressedEmojis: configuration.suppressedEmojis,
            radicalStrokeCountStyleRawValue: configuration.radicalStrokeCountStyleRawValue,
            spaceToastTrigger: configuration.spaceToastTrigger,
            returnKeySystemImageName: configuration.returnKeySystemImageName,
            returnKeyTitleOverride: configuration.returnKeyTitleOverride,
            isReturnKeyEnabled: configuration.isReturnKeyEnabled,
            kanaFlickGuideDisplayMode: configuration.kanaFlickGuideDisplayMode,
            latinFlickGuideDisplayMode: configuration.latinFlickGuideDisplayMode,
            numberFlickGuideDisplayMode: configuration.numberFlickGuideDisplayMode,
            modifierFlickGuideDisplayMode: configuration.modifierFlickGuideDisplayMode,
            keyRepeatInitialDelay: configuration.keyRepeatInitialDelay,
            keyRepeatInterval: configuration.keyRepeatInterval,
            leftModeSwitchNumberKeyRightFlickActionRawValue: configuration.leftModeSwitchNumberKeyRightFlickActionRawValue,
            leftModeSwitchLatinKeyRightFlickActionRawValue: configuration.leftModeSwitchLatinKeyRightFlickActionRawValue,
            leftModeSwitchKanaKeyRightFlickActionRawValue: configuration.leftModeSwitchKanaKeyRightFlickActionRawValue,
            kanaModeSwitcherTapActionRawValue: configuration.kanaModeSwitcherTapActionRawValue,
            kanaModeSwitcherRightFlickActionRawValue: configuration.kanaModeSwitcherRightFlickActionRawValue,
            compactKeyboardSwitchKeyRightFlickActionRawValue: configuration.compactKeyboardSwitchKeyRightFlickActionRawValue,
            compactKeyboardSwitchKeyUpFlickActionRawValue: configuration.compactKeyboardSwitchKeyUpFlickActionRawValue,
            kanaPostModifierEmptyTapActionRawValue: configuration.kanaPostModifierEmptyTapActionRawValue,
            kanaPostModifierEmptyTapKaomojiCategoryID: configuration.kanaPostModifierEmptyTapKaomojiCategoryID,
            kanaPostModifierEmptyTapEmojiCategoryID: configuration.kanaPostModifierEmptyTapEmojiCategoryID,
            kanaPostModifierEmptyTapSymbolCategoryID: configuration.kanaPostModifierEmptyTapSymbolCategoryID,
            kanaPostModifierFlickDakutenEnabled: configuration.kanaPostModifierFlickDakutenEnabled,
            landscapeCandidateSideRawValue: configuration.landscapeCandidateSideRawValue,
            landscapeNumberPaneSideRawValue: configuration.landscapeNumberPaneSideRawValue,
            landscapeLatinSuggestionModeRawValue: configuration.landscapeLatinSuggestionModeRawValue,
            padPortraitColumnOrderRawValue: configuration.padPortraitColumnOrderRawValue,
            padLandscapeColumnOrderRawValue: configuration.padLandscapeColumnOrderRawValue,
            shortcutVocabulary: configuration.shortcutVocabulary,
            candidateBarModel: candidateBarModel,
            showsParenthesesWrapper: configuration.showsParenthesesWrapper,
            initialSpaceToastText: "écritu",
            initialInputMode: configuration.initialInputMode
        )
        // 寸法・位置の端末別分岐(KeyboardLayoutMetrics)。引数順に依存しないよう生成後に渡す。
        rootView.layoutMetrics = layoutMetrics
        rootView.kanaYaBracketMode = rootViewYaBracketMode
        rootView.usesWideLandscapeLayout = configuration.usesWideLandscapeLayout
        rootView.usesPadSideBySideLayout = configuration.usesPadSideBySideLayout
        rootView.padSideBySideIsLandscape = configuration.padSideBySideIsLandscape
        rootView.onPadDirectTextInput = { [weak self] text in
            self?.handlePadDirectTextInput(text)
        }
        rootView.largePortraitExtraHeight = configuration.largePortraitExtraHeight
        rootView.replacedLandscapeBottomInset = configuration.replacedLandscapeBottomInset
        rootView.faceHeight = configuration.faceHeight
        rootView.isFoldablePhone = configuration.isFoldablePhone
        rootView.candidateFontStyle = configuration.candidateFontStyle
        rootView.reservesCandidateCompositionRow = configuration.reservesCandidateCompositionRow
        // 絵文字/顔文字の確定をショートカット語彙の先頭へ(3243)。保存は共有領域、表示側はキャッシュ破棄で次の描画から反映。
        // 設定[récents en premier]がオフなら足さない(一覧は[並べ替え]の順のまま。3636)
        let shortcutVocabularyRecentsFirst = configuration.shortcutVocabularyRecentsFirst
        rootView.onShortcutCandidateCommitted = { [weak self] text in
            guard shortcutVocabularyRecentsFirst else { return }
            self?.kanaKanjiStore.prependShortcutCandidate(text)
        }
        rootView.trackpadBoardOwnerTag = String(diagnosticsState.diagnosticsSessionID.prefix(8))
        rootView.onMoveCursorBy = { [weak self] offset in
            self?.moveCursorAfterShortcutInsertion(by: offset)
        }
        // 空白キーの長押しのトラックパッド(c10)。VC が既に無くても表示だけは必ず解く
        rootView.canBeginSpaceTrackpad = { [weak self] in
            self?.canBeginSpaceTrackpad() ?? false
        }
        rootView.onSpaceTrackpadBegan = { [weak self] in
            self?.beginSpaceTrackpad()
        }
        rootView.onSpaceTrackpadMoved = { [weak self] steps in
            self?.moveSpaceTrackpad(by: steps)
        }
        rootView.onSpaceTrackpadEnded = { [weak self] in
            if let self {
                self.endSpaceTrackpad()
            } else {
                SpaceTrackpadDisplayState.shared.setActive(false)
            }
        }
        return rootView
    }

    // キーボード側から入力モードが変わったと届いたとき(makeRootView の onInputModeChanged。3829 で移設)
    func handleInputModeChanged(_ mode: KeyboardInputMode, changeDetail: String) {
        let previousMode = self.currentInputMode

        guard previousMode != mode else {
            return
        }

        if previousMode == .kana,
            mode != .kana {
            self.commitPendingComposingTextBeforeInputModeSwitch()
        }

        self.currentInputMode = mode
        // 調査用ログ(記号面切替 2838): 引き金(changeDetail)を添える。原因判明後に外す
        #if DEBUG
        self.updateKeyboardDiagnosticsHeartbeat(
            event: "入力モード変更 \(self.keyboardInputModeName(previousMode)) -> \(self.keyboardInputModeName(mode)) 引き金=\(changeDetail) \(MemoryForensics.cgDataRegionSummary())",
            appendLog: true
        )
        #else
        self.updateKeyboardDiagnosticsHeartbeat(
            event: "入力モード変更 \(self.keyboardInputModeName(previousMode)) -> \(self.keyboardInputModeName(mode))",
            appendLog: true
        )
        #endif
        // 絵文字モードはピッカー構築で footprint が跳ねる。長寿命プロセスが高水位の
        // まま切り替えると per-process limit の jetsam で即死する(2026-08-14 17:01
        // 実測: footprint 63MB 圏で latin→emoji 切替直後に jetsam(1)
        // per-process-limit(7)。この kill は iOS がレポートを non-actionable として
        // 破棄するため .ips も残らない)。高水位なら先に再構築可能な dirty キャッシュ
        // (LM/word_costs/JSON辞書系。欧文辞書本体は mmap でfootprint非寄与)を落として
        // 余白を作る。sqlite は保持されるので変換は劣化せず、キャッシュは次の利用時に
        // 遅延再構築される。
        // MEMFORENSICS(時限計測 2611): 絵文字ピッカー構築の高水位帰属
        if mode == .emoji {
            MemoryForensics.noteOperation("絵文字切替")
            // ピッカー構築そのものの寄与を前後差分で名指しする(2631)。
            // 1.2s=初期構築、5s=初期スクロール・グリフキャッシュ含む
            MemoryForensics.noteSpikeWindow("絵文字切替")
            MemoryForensics.noteSpikeWindow("絵文字切替+5s", delaySeconds: 5.0)
        }
        if previousMode == .emoji {
            // 退出後に used が戻るか(=グリフキャッシュが解放されるか)の判定材料。
            // 戻るなら退出時 pressure_relief でページ返却が根治になる(2632)
            // 絵文字を画像から描けていたか(EmojiTileStore。3873)。効果を実機のログで確かめるため
            self.updateKeyboardDiagnosticsHeartbeat(event: "絵文字の画像=\(EmojiTileStore.keyboardStatusText)", appendLog: true)
            MemoryForensics.noteSpikeWindow("絵文字退出", minDeltaMB: -1_000)
            MemoryForensics.noteSpikeWindow("絵文字退出+5s", delaySeconds: 5.0, minDeltaMB: -1_000)
        }
        // 面(記号・絵文字・顔文字・部首・書式化)から出るときは、その面で膨らんだぶんを
        // その場で返す(3191)。実機の Jetsam 記録では拡張が 51MB、前面のメモアプリが 78MB で
        // 端末全体が逼迫し、前面アプリが落とされていた。面の閲覧はグリフ・セルの保持が大きく、
        // 戻った直後が最も捨てやすい
        if previousMode == .emoji || previousMode == .formattedNumber,
            mode != .emoji, mode != .formattedNumber {
            self.kanaKanjiConverter.store.clearSystemDictionaryJSONCaches()
            malloc_zone_pressure_relief(nil, 0)
            if let footprintMB = self.currentFootprintMB() {
                self.updateKeyboardDiagnosticsHeartbeat(
                    event: "面から出るときの整理 footprintMB=\(String(format: "%.1f", footprintMB))"
                        + "→\(self.diagnosticsFootprintMBText())",
                    appendLog: true
                )
            }
        }
        // 面を開く前の整理。横画面は同じ上限に早く近づくので閾値を下げる(3186)
        let isLandscape = self.view.window?.windowScene?.interfaceOrientation.isLandscape
            ?? (self.traitCollection.verticalSizeClass == .compact)
        if mode == .emoji,
            let footprintMB = self.currentFootprintMB(),
            footprintMB >= (isLandscape ? 42 : 50) {
            self.kanaKanjiConverter.store.clearSystemDictionaryJSONCaches()
            // free 済み dirty ページも OS へ返す(census 実測でアリーナ保持が
            // footprint の主成分だったため。メモリ警告時と同じ処方)
            malloc_zone_pressure_relief(nil, 0)
            self.updateKeyboardDiagnosticsHeartbeat(
                event: "絵文字モード切替前にキャッシュ解放 footprintMB=\(String(format: "%.1f", footprintMB))"
                    + "→\(self.diagnosticsFootprintMBText())",
                appendLog: true
            )
        }

        if mode != .kana {
            self.clearComposingState()
        }

        self.refreshKeyboardStateAsync()
    }

    // UIReturnKeyType → キーの文字ラベル。純正キーボードの日本語表記に合わせる。
    // .default/.search(アイコン)/.join/.route/.emergencyCall/.continue は nil(⏎)
    static func returnKeyTitle(for type: UIReturnKeyType) -> String? {
        switch type {
        case .go: return "開く"
        case .send: return "送信"
        case .done: return "完了"
        case .next: return "次へ"
        case .google, .yahoo: return "検索"
        default: return nil
        }
    }

    static func roundedToHalfPoint(_ rect: CGRect) -> CGRect {
        func r(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 }
        return CGRect(x: r(rect.minX), y: r(rect.minY), width: r(rect.width), height: r(rect.height))
    }

    // iPad 用の配列を使うか(端末が iPad で、キーボードの幅が 700pt 以上。PadSideBySideLayout)。
    // 互換モードの iPhone 専用版は idiom が .phone なので対象外
    func usesPadSideBySideLayout(containerWidth: CGFloat) -> Bool {
        PadSideBySideLayout.isEnabled(
            isPad: traitCollection.userInterfaceIdiom == .pad,
            containerWidth: containerWidth
        )
    }

    // iPad 用の配列が横画面か。キーボードの幅が画面の短辺より広いとき。数字の列を出すかは、これと配列の設定から
    // ルート側で決める(PadSideBySideLayout.showsNumberPad。4014)
    func padSideBySideIsLandscape(containerWidth: CGFloat) -> Bool {
        let screenBounds = view.window?.windowScene?.screen.fixedCoordinateSpace.bounds ?? UIScreen.main.bounds
        return KeyboardLayoutMetrics.isLandscapeTransitionTarget(
            targetWidth: containerWidth,
            shorterScreenEdge: min(screenBounds.width, screenBounds.height)
        )
    }

    // iPad のフローティングキーボード(画面中央の小さな箱)か。互換モードの iPhone 専用拡張も
    // この箱で出る。箱の幅は 300〜400pt 台で、画面幅(縦 744〜1032pt)より明らかに狭い
    static func isIPadFloatingContainer(_ frame: CGRect) -> Bool {
        guard isRunningOnIPadHardware, frame.width > 0 else { return false }
        return frame.width < UIScreen.main.bounds.width - 120
    }

    // 実ハードウェアが iPad か(iPhone 専用アプリの互換モードでは userInterfaceIdiom が .phone を返すため
    // sysctl hw.machine で判定。"iPad8,3" 等)。必須理由 API ではない
    static let isRunningOnIPadHardware: Bool = {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        guard size > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &buffer, &size, nil, 0)
        return String(cString: buffer).hasPrefix("iPad")
    }()
}
