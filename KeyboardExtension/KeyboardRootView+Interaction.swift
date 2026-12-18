import SwiftUI
import UIKit
import CoreFoundation
import Darwin

extension KeyboardRootView {
    func commitText(_ text: String) {
        inputState.commitText(text, shiftDoubleTapThreshold: shiftDoubleTapThreshold, onTextInput: onTextInput)
    }

    func consumeReturnToKanaAfterNextCommitIfNeeded() {
        inputState.consumeReturnToKanaAfterNextCommitIfNeeded()
    }

    func selectModifierMode(_ output: String) {
        selectModifierMode(output, direction: .milieu)
    }

    func selectModifierMode(_ output: String, direction: FlickDirection) {
        if output == "…" {
            commitText(output)
            return
        }

        guard inputMode == .kana,
                kanaModifierPlacementMode == .postfix else {
            transitionState = KeyboardModeTransition.selectModifier(
                output,
                state: transitionState
            )
            return
        }

        guard let buttonState = postModifierButtonState(forModifierOutput: output) else {
            transitionState = KeyboardModeTransition.selectModifier(
                output,
                state: transitionState
            )
            return
        }

        let prefersLatestContextResolution = direction == .milieu
        let outcome = onApplyKanaPostModifier(
            buttonState,
            prefersLatestContextResolution
        )

        switch outcome {
        case .applied:
            var next = transitionState
            next.diacriticMode = .none
            transitionState = next
        case .idleEmptyContext:
            if direction == .milieu {
                performPostModifierEmptyTapAction()
            }
        case .ignored:
            break
        }
    }

    func performPostModifierEmptyTapAction() {
        inputState.applyPostModifierEmptyTap(
            actionRawValue: kanaPostModifierEmptyTapActionRawValue,
            emojiCategoryID: kanaPostModifierEmptyTapEmojiCategoryID,
            symbolCategoryID: kanaPostModifierEmptyTapSymbolCategoryID,
            kaomojiCategoryID: kanaPostModifierEmptyTapKaomojiCategoryID,
            kaomojiPanel: kaomojiPanelState
        )
    }

    func commitEmojiKaomojiSymbolText(_ text: String) {
        // ショートカット語彙の先頭へ足すかどうかの規則はモデル側(3243。⚡️ 自身からの確定も先頭へ 3634)。
        // 先頭へ足すのは印 ‸ 込みの登録文字列のまま、入れるのは印を除いた文字列で、入れた後にカーソルを印の位置へ戻す(3735)
        let placement = ShortcutCursorMarker.placement(for: text)
        inputState.commitEmojiKaomojiSymbolText(
            text,
            onShortcutCandidateCommitted: onShortcutCandidateCommitted,
            onTextInput: { _ in
                onTextInput(placement.insertedText)
                if placement.cursorOffsetFromEnd > 0 {
                    onMoveCursorBy(-placement.cursorOffsetFromEnd)
                }
            }
        )
    }

    // 書式化数値入力モード: 左端列の右フリック(初期設定は [123])か面選択のパレットから起動。1件確定でかなへ戻す。
    func enterFormattedNumberMode() {
        formattedNumberState.resetBuffer()
        inputState.enterFormattedNumberMode()
    }

    func deleteFormattedNumberBackward() {
        formattedNumberState.deleteBackward()
    }

    // 確定: 現在のバッファを整形(3桁区切り/小数点)してホストへ挿入し、かな入力へ戻す。
    func commitFormattedNumber() {
        // カレンダーは日付ホイールから常に確定できる。単位系は数値未入力なら何もせず戻す。
        guard let text = formattedNumberState.takeCommitText(settings: formattedNumberFormatSettings) else {
            switchInputMode(.kana)
            return
        }
        onTextInput(text)
        consumeReturnToKanaAfterNextCommitIfNeeded()
    }

    func postModifierButtonState(forModifierOutput output: String) -> KanaPostModifierButtonState? {
        switch output {
        case "^_^":
            return .kaomoji
        case "゛":
            return .dakuten
        case "゜":
            return .handakuten
        case "小":
            return .smallKana
        default:
            return nil
        }
    }

    func switchInputMode(_ mode: KeyboardInputMode) {
        inputState.switchInputMode(mode)
    }

    func switchToLatinMode(with shiftState: LatinShiftState) {
        inputState.switchToLatinMode(with: shiftState)
    }

    func handleLatinModeSwitchTap() {
        guard inputMode != .latin else {
            return
        }

        switchToLatinMode(with: .off)
        startLatinModeSwitchSecondTapWindow()
    }

    func handleLatinModeSwitchDoubleTap() {
        guard inputMode == .latin,
                isAwaitingLatinModeSwitchSecondTap else {
            return
        }

        cancelLatinModeSwitchSecondTapWindow()
        switchToLatinMode(with: .locked)
    }

    func handleLatinModeSwitchLongPress() {
        cancelLatinModeSwitchSecondTapWindow()
        switchToLatinMode(with: .locked)
    }

    func startLatinModeSwitchSecondTapWindow() {
        inputState.startLatinModeSwitchSecondTapWindow(threshold: latinModeSwitchDoubleTapThreshold)
    }

    func cancelLatinModeSwitchSecondTapWindow() {
        inputState.cancelLatinModeSwitchSecondTapWindow()
    }

    // カタカナのチップに出す文字列(出さないときは nil。判定は共通の KatakanaCandidateChip。4127)。
    // 括弧で囲む入力のときは出さない(かなのチップの (かな) と並べると何を確定するのか分かりにくい)
    var katakanaChipText: String? {
        guard canTapComposingTextToCommit, !showsParenthesesWrapper else {
            return nil
        }
        return KatakanaCandidateChip.katakana(forReading: composingText, candidates: conversionCandidates)
    }

    func handleKatakanaChipTap() {
        guard katakanaChipText != nil else {
            return
        }
        cancelPendingKatakanaCommit()
        onCommitKatakanaChip()
    }

    func handleComposingTextCommitTap() {
        guard canTapComposingTextToCommit else {
            return
        }

        if didTriggerComposingCommitLongPress {
            didTriggerComposingCommitLongPress = false
            return
        }

        onCommitComposingText()
    }

    func handleComposingTextCommitLongPress() {
        guard canTapComposingTextToCommit else {
            return
        }

        didTriggerComposingCommitLongPress = true
        triggerKatakanaComposingCommitFeedbackAndCommit()
    }

    func handleReturnKeyKatakanaDoubleTap() {
        if !composingText.isEmpty {
            triggerKatakanaComposingCommitFeedbackAndCommit()
            return
        }

        _ = onUpgradeRecentKanaCommitToKatakana()
    }

    func handleReturnKeyKatakanaLongPress() {
        if !composingText.isEmpty {
            triggerKatakanaComposingCommitFeedbackAndCommit()
        }
    }

    func triggerKatakanaComposingCommitFeedbackAndCommit() {
        guard !composingText.isEmpty else {
            return
        }

        cancelPendingKatakanaCommit()

        let previewText = composingText
        katakanaCommitFeedbackText = previewText

        let workItem = DispatchWorkItem {
            self.pendingKatakanaCommitWorkItem = nil
            self.katakanaCommitFeedbackText = nil
            onCommitComposingTextAsKatakana()
        }

        pendingKatakanaCommitWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + katakanaCommitFeedbackDelay, execute: workItem)
    }

    func isShowingKatakanaCommitFeedback(for text: String) -> Bool {
        katakanaCommitFeedbackText == text
    }

    func cancelPendingKatakanaCommit() {
        pendingKatakanaCommitWorkItem?.cancel()
        pendingKatakanaCommitWorkItem = nil
        katakanaCommitFeedbackText = nil
    }

    // 面選択のパレット(左下キーの長押しで縦に出す。3124)。よく使う面はタップとフリックに残し、
    // たまにしか使わない面はラベルを読んで選べるようにする。長押しの書式化入力もここへ移した
    // 「部首」→「単漢字」(ユーザー指定 3194)。部首を入力する面ではなく、部首や画数から
    // 1 文字を探して入れる面なので、機能を言い当てる名前にする
    static let modePaletteLabels: [String] = ["記号", "絵文字", "顔文字", "単漢字", "書式化"]
    // 面選択のパレットが出るまでの待ち。触れた瞬間に出す(3174 と同じ。3618 で右フリックのため 0.35 に戻し、
    // 3621 で 0.2、3623 で 0 に。ユーザ指定)。右フリックは、盤が出たあとに右へ動けば盤を畳んで効く(FlickKeyView)
    static let modePaletteLongPressDelay: TimeInterval = 0

    func selectModePalette(_ label: String) -> Bool {
        guard let target = KeyboardPanelRouting.panelTarget(forPaletteLabel: label) else {
            return false
        }
        // 書式化数値はバッファーも空にするのでビューから入る
        if target == .formattedNumber {
            enterFormattedNumberMode()
        } else {
            inputState.enterPanel(target)
        }
        #if DEBUG
        inputModeChangeTrigger = "面選択パレット(\(label))"  // 調査用ログ(記号面切替 2838)
        #endif
        return true
    }

    // キー部品の onCommit の型に合わせて出力文字列を受ける。切替キーは通常ラベル文字を出力しないが、
    // パレットから決めたときだけ選んだ面のラベルが渡る
    func selectKanaModeSwitcher(_ text: String) {
        selectKanaModeSwitcher(text, direction: .milieu)
    }

    // 左端最下段のキーのタップ(.milieu)と右フリック(.droite。3618 で復活)。パレットから決めたときは
    // text に面のラベルが渡るので先に見る
    func selectKanaModeSwitcher(_ text: String, direction: FlickDirection) {
        if selectModePalette(text) {
            return
        }
        selectKanaModeSwitcher(direction: direction)
    }

    func selectCompactKeyboardSwitchKey(_: String) {
        selectCompactKeyboardSwitchKey(direction: .milieu)
    }

    func selectCompactKeyboardSwitchKey(_: String, direction: FlickDirection) {
        selectCompactKeyboardSwitchKey(direction: direction)
    }

    func selectCompactKeyboardSwitchKey(direction: FlickDirection) {
        switch KeyboardPanelRouting.compactSwitchKeyRoute(direction: direction) {
        case .advanceKeyboard:
            onAdvanceKeyboard()
        case .switchPanel:
            selectCompactKeyboardSwitchPanel(direction: direction)
        case .ignore:
            return
        }
    }

    func handleCompactKeyboardSwitchLongPress() {
        selectCompactKeyboardSwitchPanel(direction: .milieu, triggerLabel: "🌐 キー長押し")
    }

    // 🌐 キーの長押し(.milieu=最下段のタップの割り当て)・右・上(🌐 キー用の割り当て)・下(単漢字固定)
    private func selectCompactKeyboardSwitchPanel(direction: FlickDirection, triggerLabel: String? = nil) {
        guard !rejectsModeSwitchForShortTouch(direction: direction) else {
            return
        }
        guard let target = KeyboardPanelRouting.panelTarget(
            forModeSwitchDirection: direction,
            tapAction: kanaModeSwitcherTapAction,
            rightAction: compactKeyboardSwitchKeyRightFlickAction,
            upAction: compactKeyboardSwitchKeyUpFlickAction
        ) else {
            return
        }
        openModeSwitcherPanel(target, triggerLabel: triggerLabel ?? "🌐 キー \(direction)")
    }

    // 左端上段[123]・中段[abc]・下段[あい] の右フリック(3618)。割り当ては設定 T.4
    func selectLeftModeSwitchKeyRightFlick(_ action: KanaModeSwitcherAction, keyTitle: String) {
        openModeSwitcherPanel(
            KeyboardPanelRouting.panelTarget(for: action),
            triggerLabel: "左端列[\(keyTitle)] 右フリック"
        )
    }

    // 割り当てで決まった面を開く。書式化数値はバッファーも空にするのでビューから入り、ほかは inputState へ
    private func openModeSwitcherPanel(_ target: KeyboardPanelTarget, triggerLabel: String) {
        // 調査用ログ(記号面切替 2838): どの操作で面が変わったかを記録。原因判明後に外す
        #if DEBUG
        inputModeChangeTrigger = triggerLabel
        #endif
        if target == .formattedNumber {
            enterFormattedNumberMode()
        } else {
            inputState.enterPanel(target)
        }
    }

    /// 面の切り替えを「短すぎる接触」として無視するか(定数コメント参照。2938)。
    /// 測れなかったとき(nil)と負値は通す。文字入力のキーはこの判定を通らない
    static func shouldIgnoreModeSwitchForShortTouch(commitDurationMs: Int?) -> Bool {
        guard let commitDurationMs, commitDurationMs >= 0 else {
            return false
        }
        return commitDurationMs < kanaModeSwitcherMinimumTouchDurationMs
    }

    // 短すぎる接触では面を切り替えない(2938、ユーザ報告: 机に置いた衝撃で部首入力面になった)。
    // 実測の誤発火は接触 58ms・開始位置がキーの外(-6,44)・移動量 41pt の下フリック。人のタップは
    // 概ね 80〜150ms なので、面の切り替えという戻しにくい操作にだけ下限を設ける。
    // 文字入力のキーは対象外(この分岐を通らない)。測れなかったとき(nil)は通す。
    // 却下は診断へ残すので、実使用で弾かれるようなら閾値を下げるか撤去する
    private func rejectsModeSwitchForShortTouch(direction: FlickDirection) -> Bool {
        guard Self.shouldIgnoreModeSwitchForShortTouch(
            commitDurationMs: KeyboardStuckTouchDiagnostics.lastCommitDurationMs
        ) else {
            return false
        }
        let durationMs = KeyboardStuckTouchDiagnostics.lastCommitDurationMs ?? -1
        KeyboardStuckTouchDiagnostics.onTouchForensics?(
            "面切替を却下(接触が短すぎ) dir=\(direction) durMs=\(durationMs)"
                + " 下限=\(Self.kanaModeSwitcherMinimumTouchDurationMs)ms"
        )
        return true
    }

    // 左端最下段のキーのタップ(.milieu)と右フリック(.droite)。割り当ては設定 T.4、上・下・左は何もしない
    func selectKanaModeSwitcher(direction: FlickDirection, triggerLabel: String? = nil) {
        guard !rejectsModeSwitchForShortTouch(direction: direction) else {
            return
        }
        guard let target = KeyboardPanelRouting.panelTarget(
            forModeSwitcherKeyDirection: direction,
            tapAction: kanaModeSwitcherTapAction,
            rightFlickAction: kanaModeSwitcherRightFlickAction
        ) else {
            return
        }
        openModeSwitcherPanel(target, triggerLabel: triggerLabel ?? "左下キー \(direction)")
    }

    // 単漢字・顔文字・絵文字の面へはパレットと左下キーから inputState 経由で入る。ビュー側の取り次ぎは
    // 面内のキーから呼ぶ記号だけ残す
    func enterSymbolsMode() {
        inputState.enterSymbolsMode()
    }

    func spaceActionKeyButton(
        title: String,
        titleOpacity: Double = 1,
        fixedWidth: CGFloat? = nil
    ) -> some View {
        SpaceFlickActionKeyButton(
            title: title,
            titleOpacity: titleOpacity,
            fixedWidth: fixedWidth,
            accessibilityLabelText: spaceKeyAccessibilityLabel,
            onSpace: onSpace,
            onTab: { onTextInput("\t") },
            // 変換キーとして働く間だけ長押しで候補送り(Apple 純正と同じ)。空白入力では連打しない
            repeatsWhileHolding: isSpaceActsAsConversionKey,
            trackpad: spaceTrackpadCallbacks,
            // 4方向のガイドを出す設定なら、空白キーの上フリックのタブ(⇥)も出す(iPhone・iPad とも。4147、ユーザ指定)
            showsTabGuide: currentFlickGuideDisplayMode == .fourDirections,
            // iPhone は 2pt 大きく 2pt 上へ(4149)。iPad は大きさは 4147 のまま、2pt 上へ(4150。右端の列の空白もラテン文字の最下段の空白も。ユーザ指定)
            tabGuideFontSize: usesPadSideBySideLayout ? 11 : 13,
            tabGuideTopPadding: 2
        )
    }

    // 空白キーの長押しのトラックパッド(c10)。可否は発動判定の時点で評価する: 変換前の文字が空で、
    // ほかのキー(かな・ラテン文字・数字・左の列)を押したままでなく、押している間にほかのキーの編集も無いとき
    var spaceTrackpadCallbacks: SpaceTrackpadCallbacks {
        SpaceTrackpadCallbacks(
            isAvailable: {
                SpaceTrackpad.isAvailable(composingEmpty: composingText.isEmpty)
                    && activeLayerIndex == nil
                    && !isTouchingLeftModeSwitchColumn
                    && canBeginSpaceTrackpad()
            },
            onBegin: onSpaceTrackpadBegan,
            onMove: onSpaceTrackpadMoved,
            onEnd: onSpaceTrackpadEnded
        )
    }

    func showInitialSpaceToastIfNeeded() {
        guard inputMode == .kana,
                let initialSpaceToastText,
                !initialSpaceToastText.isEmpty else {
            return
        }

        guard lastShownSpaceToastTrigger != spaceToastTrigger else {
            return
        }

        lastShownSpaceToastTrigger = spaceToastTrigger

        spaceToastText = initialSpaceToastText
        spaceToastOpacity = 1

        let fadeDelay: TimeInterval = 0.85
        let fadeDuration: TimeInterval = 0.32

        DispatchQueue.main.asyncAfter(deadline: .now() + fadeDelay) {
            withAnimation(.easeOut(duration: fadeDuration)) {
                spaceToastOpacity = 0
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + fadeDuration + 0.02) {
                spaceToastText = nil
            }
        }
    }

    func spaceKeyButton(
        fixedWidth: CGFloat?,
        keyHeight: CGFloat? = nil
    ) -> some View {
        let resolvedKeyHeight = keyHeight ?? compactActionKeyHeight

        return spaceActionKeyButton(
            title: spaceKeyDisplayTitle,
            titleOpacity: spaceKeyDisplayOpacity,
            fixedWidth: fixedWidth
        )
        .frame(maxWidth: fixedWidth == nil ? .infinity : nil)
        .frame(height: resolvedKeyHeight)
    }

    func longPressCandidates(for kana: FlickKanaSet) -> [String] {
        Self.longPressCandidates(
            center: kana.center,
            inputMode: inputMode,
            latinLayoutMode: latinLayoutMode,
            numberLayoutMode: effectiveNumberLayoutMode,
            isShifted: latinShiftState != .off,
            quotationStyles: quotationStyles
        )
    }

    // 長押しで出す候補。ラテン文字の QWERTY/AZERTY はアクサン付き文字(シフト中は大文字)。
    // 数字の clavier は近い記号(3950)。シフト中の面の記号はそのまま引き、大文字にはしない
    static func longPressCandidates(
        center: String,
        inputMode: KeyboardInputMode,
        latinLayoutMode: LatinLayoutMode,
        numberLayoutMode: NumberLayoutMode,
        isShifted: Bool,
        quotationStyles: [QuotationStyle] = QuotationStyle.defaultSelection
    ) -> [String] {
        switch inputMode {
        case .latin:
            let candidates = FlickKanaLayout.latinLongPressCandidates(for: center, layoutMode: latinLayoutMode)
            return isShifted ? candidates.map(uppercasedLongPressCandidate) : candidates
        case .number:
            return numberLayoutMode == .clavier ? FlickKanaLayout.clavierLongPressCandidates(for: center, quotationStyles: quotationStyles) : []
        case .kana, .emoji, .formattedNumber:
            return []
        }
    }

    func longPressCandidatePanelPlacement(forRowIndex rowIndex: Int) -> LongPressCandidatePanelPlacement {
        if isLandscapeLayout,
            inputMode == .latin,
            rowIndex == 0 {
            return .below
        }

        return .above
    }

    static func uppercasedLongPressCandidate(_ candidate: String) -> String {
        if candidate == "ß" {
            return "ẞ"
        }

        return candidate.uppercased()
    }

    func allowsDirectionalFlick(for kana: FlickKanaSet) -> Bool {
        // 数字 clavier の段の、長押しの候補を持つ記号キー(3950)。段のキーはフリックを持たないので、フリック不可にする
        // (上フリックを持つアクション行の @ / . - は、ここを通らず typewriterSymbolKeyView が決める。3951)
        if inputMode == .number, !longPressCandidates(for: kana).isEmpty {
            return false
        }

        guard inputMode == .latin,
                latinLayoutMode != .flick,
                isLatinAlphabetKey(kana.center) else {
            return true
        }

        return false
    }

    func displayedKanaForKanaCharacterModeIfNeeded(_ kana: FlickKanaSet) -> FlickKanaSet {
        guard inputMode == .kana,
                kanaCharacterMode == .katakana else {
            return kana
        }

        return FlickKanaSet(
            label: kanaTextForDisplay(kana.label),
            center: kanaTextForDisplay(kana.center),
            up: kanaTextForDisplay(kana.up),
            right: kanaTextForDisplay(kana.right),
            down: kanaTextForDisplay(kana.down),
            left: kanaTextForDisplay(kana.left)
        )
    }

    func kanaTextForDisplay(_ text: String) -> String {
        text.applyingTransform(.hiraganaToKatakana, reverse: false) ?? text
    }

    func displayedKana(for kana: FlickKanaSet) -> FlickKanaSet {
        guard inputMode == .latin,
                latinShiftState != .off,
                isLatinAlphabetKey(kana.center) else {
            return kana
        }

        return FlickKanaSet(
            label: kana.label.uppercased(),
            center: kana.center.uppercased(),
            up: kana.up.uppercased(),
            right: kana.right.uppercased(),
            down: kana.down.uppercased(),
            left: kana.left.uppercased()
        )
    }

    func latinFlickIdleReplacement(for kana: FlickKanaSet) -> AnyView? {
        guard inputMode == .latin,
                latinLayoutMode == .flick,
                            isCurrentFlickGuideDisplayOff else {
            return nil
        }

        let compactText = latinFlickCompactText(for: kana)

        return AnyView(
            Text(compactText)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .foregroundStyle(keyLabelColor)
                .padding(.horizontal, 3)
        )
    }

    func latinFlickCompactText(for kana: FlickKanaSet) -> String {
        let parts = [kana.center, kana.left, kana.up, kana.right, kana.down]
            .filter { !$0.isEmpty }

        guard kana.center == "'",
                parts.count >= 2,
                parts[0] == "'",
                parts[1] == "\"" else {
            return parts.joined()
        }

        // Add a thin gap only between adjacent single/double quotes.
        return parts[0] + "\u{2009}" + parts.dropFirst().joined()
    }

    func numberPunctuationIdleReplacement(for kana: FlickKanaSet) -> AnyView? {
        guard inputMode == .number,
                isCurrentFlickGuideDisplayOff,
                            effectiveNumberLayoutMode != .clavier,
                            kana.center == "." || kana.center == "'" || kana.center == "(" else {
            return nil
        }

        let compactText = [kana.center, kana.left, kana.up, kana.right, kana.down]
            .filter { !$0.isEmpty }
            .joined()

        return AnyView(
            Text(compactText)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundStyle(keyLabelColor)
                .padding(.horizontal, 3)
        )
    }

    func rowKeyIdleReplacement(for kana: FlickKanaSet) -> AnyView? {
        if let latinReplacement = latinFlickIdleReplacement(for: kana) {
            return latinReplacement
        }

        if let numberReplacement = numberPunctuationIdleReplacement(for: kana) {
            return numberReplacement
        }

        return nil
    }

    var punctuationIdleReplacement: AnyView? {
        guard inputMode == .kana,
                            isCurrentFlickGuideDisplayOff else {
            return nil
        }

        let topLineText = [
            punctuationKana.center,
            punctuationKana.left
        ]
        .filter { !$0.isEmpty }
        .joined()

        let bottomLineText = [
            punctuationKana.up,
            punctuationKana.right,
            punctuationKana.down
        ]
        .filter { !$0.isEmpty }
        .joined()

        return AnyView(
            VStack(spacing: -3) {
                Text(topLineText)
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)

                Text(bottomLineText)
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            }
                .foregroundStyle(keyLabelColor)
                .padding(.horizontal, 2)
                .padding(.vertical, 1)
        )
    }

    func isLatinShiftKey(_ kana: FlickKanaSet) -> Bool {
        kana.center == FlickKanaLayout.latinShiftKeyToken
    }

    func handleLatinShiftTap() {
        inputState.handleLatinShiftTap(now: Date(), doubleTapThreshold: shiftDoubleTapThreshold)
    }

    func handleLatinShiftLongPress() {
        transitionState = KeyboardModeTransition.handleLatinShiftLongPress(
            transitionState
        )
    }

    func isLatinAlphabetKey(_ value: String) -> Bool {
        guard value.count == 1,
                let scalar = value.unicodeScalars.first else {
            return false
        }

        return CharacterSet.letters.contains(scalar)
    }

    func updateActiveLayer(_ isTouching: Bool, layerIndex: Int, isLeftModeSwitchColumn: Bool = false) {
        if isLeftModeSwitchColumn {
            isTouchingLeftModeSwitchColumn = isTouching
        }

        if isTouching {
            activeLayerIndex = layerIndex
            return
        }

        if activeLayerIndex == layerIndex {
            activeLayerIndex = nil
        }
    }

    // 左の面切替の列の重なり順(3167)。列のキーを触っているあいだ、または何も触っていないときは
    // 段より前(列の吹き出しが段に隠れないように)。段のキーを触っているあいだは段より後ろへ下げ、
    // あ・た・濁点の左フリックの吹き出しが列に隠れないようにする。休んでいる段(0)よりは前に置く
    // 列と段の束は HStack の兄弟なので、勝ち負けはこの 2 つの値だけで決まる(段の内部の
    // zIndex は束の中の順序にしか効かない。3167 はここを取り違えて効かなかった)
    var leftModeSwitchColumnZIndex: Double {
        isTouchingLeftModeSwitchColumn || activeLayerIndex == nil ? 2 : 0
    }

    var kanaMainClusterZIndex: Double { 1 }

    func zIndex(for layerIndex: Int) -> Double {
        activeLayerIndex == layerIndex ? KeyboardLayerZIndex.activeRow : 0
    }

    var modifierIdleReplacement: AnyView? {
        guard inputMode == .kana, isModifierFlickGuideDisplayOff else {
            return nil
        }

        if kanaModifierPlacementMode == .postfix {
            return AnyView(
                Group {
                    switch kanaPostModifierButtonState {
                    case .kaomoji:
                        DakutenDuckCompositeIconView()
                    case .smallKana:
                        DakutenDuckCompositeIconView(isSmallKanaMode: true)
                            .scaleEffect(0.6)
                            .offset(x: -3, y: 3)
                    case .dakuten:
                        DakutenDuckCompositeIconView(showsDakutenMark: true)
                    case .handakuten:
                        DakutenDuckCompositeIconView(showsHandakutenMark: true)
                    }
                }
                    .padding(7)
            )
        }

        return AnyView(
            DakutenDuckCompositeIconView(
                showsDakutenMark: diacriticMode == .dakuten,
                showsHandakutenMark: diacriticMode == .handakuten,
                isSmallKanaMode: diacriticMode == .smallKana
            )
                .scaleEffect(diacriticMode == .smallKana ? 0.6 : 1)
                .offset(
                    x: diacriticMode == .smallKana ? -3 : 0,
                    y: diacriticMode == .smallKana ? 3 : 0
                )
                .padding(7)
        )
    }
}
