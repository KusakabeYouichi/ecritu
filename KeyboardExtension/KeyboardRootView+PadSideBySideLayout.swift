import SwiftUI
import UIKit

// iPad 用の配列(docs/ipad-keyboard-layout-plan.md)。左端の面の切り替え・かな・ラテン文字・数字・右端の
// 削除/空白/改行を横に並べ(並びは設定 P.1)、モードを切り替えずに行き来する。候補欄は iPhone と同じ topHeaderView。
// 既存の段の組み立ては inputMode を暗に読むので使わず、行の表(FlickKanaLayout)から組む。
// 判定と寸法は PadSideBySideLayout(純関数)。iPhone はここを通らない
extension KeyboardRootView {
    // iPad の配列で描くか(VC が端末と幅から決めた旗と、いまの面)
    var usesPadSideBySideMainContent: Bool {
        usesPadSideBySideLayout && PadSideBySideLayout.applies(to: inputMode)
    }

    // body の型を増やさないよう、呼び元(keyboardMainContent)で AnyView に包む
    // 列の並びと幅。キーの列と、候補欄の閉じるキーの位置(padDismissKeyCenterX)で同じものを使う
    var padColumnsAndWidths: (columns: [PadSideBySideLayout.Column], widths: [CGFloat]) {
        let columns = PadSideBySideLayout.columns(
            portraitOrderRawValue: padPortraitColumnOrderRawValue,
            landscapeOrderRawValue: padLandscapeColumnOrderRawValue,
            isLandscape: padSideBySideIsLandscape,
            showsNumberPad: padSideBySideShowsNumberPad
        )
        let widths = PadSideBySideLayout.columnWidths(
            columns: columns,
            availableWidth: keyboardContainerWidth - keyboardHorizontalPadding * 2,
            kanaLayoutMode: kanaLayoutMode,
            latinLayoutMode: latinLayoutMode,
            isPortrait: !padSideBySideIsLandscape
        )
        return (columns, widths)
    }

    var padDismissKeyCenterX: CGFloat? {
        let layout = padColumnsAndWidths
        return PadSideBySideLayout.dismissKeyCenterX(
            columns: layout.columns,
            widths: layout.widths,
            availableWidth: keyboardContainerWidth - keyboardHorizontalPadding * 2
        )
    }

    var padSideBySideMainContent: some View {
        let (columns, widths) = padColumnsAndWidths

        return HStack(alignment: .top, spacing: PadSideBySideLayout.columnGap) {
            ForEach(Array(columns.enumerated()), id: \.offset) { index, column in
                padColumnView(column)
                    .frame(width: widths[index], height: fourRowDesignedHeight, alignment: .top)
                    // 触れている列を前に。並び(P.1)で右隣・左隣のどちらに何が来ても、吹き出しが隣の列に隠れない
                    .zIndex(PadSideBySideLayout.columnZIndex(column, touchingColumn: touchingPadColumn))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func padColumnView(_ column: PadSideBySideLayout.Column) -> AnyView {
        switch column {
        case .panelSwitches:
            return AnyView(padPanelSwitchColumn)
        case .kana:
            return AnyView(padKanaBlock)
        case .latin:
            return AnyView(padLatinBlock)
        case .number:
            return AnyView(padNumberBlock)
        case .actions:
            return AnyView(padActionColumn)
        }
    }

    // 段の重なり順(activeLayerIndex)に加えて、触れている列を覚える。離したときは、覚えている列が自分のときだけ消す
    // (別の列を押したまま離した指で、押している列を下げない)。吹き出し・長押しの盤は触れている間だけ出るので、
    // 盤の寿命はこの間に収まる(FlickKeyView の finalizeTouchInteractionState で盤と触れている印を一緒に下ろす)
    private func updatePadActiveLayer(_ isTouching: Bool, layerIndex: Int, column: PadSideBySideLayout.Column) {
        updateActiveLayer(isTouching, layerIndex: layerIndex)
        if isTouching {
            touchingPadColumn = column
        } else if touchingPadColumn == column {
            touchingPadColumn = nil
        }
    }

    // 段の数が 4 でない束(かな 5×2 の 3 段)は、4 段ぶんの高さを段の数で割る
    private func padRowHeight(rowCount: Int) -> CGFloat {
        let count = CGFloat(max(rowCount, 1))
        return floor((fourRowDesignedHeight - keyboardRowSpacing * (count - 1)) / count)
    }

    // MARK: - 左端(単漢字・絵文字・顔文字・記号)

    // 並びは上から 単漢字・絵文字・顔文字・記号(ユーザ指定 4008)。字でなくアイコンで出して列を細くし、
    // 縦画面のかなに幅を回す。アイコンは面選択のパレットと同じ(LongPressVerticalCandidatePanel.iconByLabel)
    private static let padPanelSwitches: [(title: String, target: KeyboardPanelTarget)] = PadSideBySideLayout
        .panelSwitchTitles.compactMap { title in
            KeyboardPanelRouting.panelTarget(forPaletteLabel: title).map { (title, $0) }
        }

    private var padPanelSwitchColumn: some View {
        VStack(spacing: keyboardRowSpacing) {
            ForEach(Self.padPanelSwitches.indices, id: \.self) { index in
                let entry = Self.padPanelSwitches[index]
                let icon = LongPressVerticalCandidatePanel.iconByLabel[entry.title]
                let iconSize = (icon?.size ?? 16)
                    * PadSideBySideLayout.panelSwitchIconScale(title: entry.title, isLandscape: padSideBySideIsLandscape)
                ActionKeyButton(
                    title: icon?.text ?? entry.title,
                    accessibilityLabel: entry.title,
                    fontSize: iconSize,
                    titleFontOverride: icon?.usesMincho == true
                        ? .custom("HiraMinProN-W6", size: iconSize)
                        : nil,
                    action: { openPadPanel(entry.target, title: entry.title) }
                )
                    .frame(maxWidth: .infinity)
                    .frame(height: mainFlickKeyHeight)
            }
        }
    }

    // 面の「あい」で戻るとかなになり、この配列に戻る。かなの未確定は面へ移るときに VC が確定する
    private func openPadPanel(_ target: KeyboardPanelTarget, title: String) {
        // 調査用ログ(記号面切替 2838): どの操作で面が変わったかを記録。原因判明後に外す
        #if DEBUG
        inputModeChangeTrigger = "iPad 左端 \(title)"
        #endif
        inputState.enterPanel(target)
    }

    // MARK: - かな

    private var padKanaRows: [[FlickKanaSet]] {
        FlickKanaLayout.rows(
            for: activeKanaModifierMode,
            layoutMode: kanaLayoutMode,
            profile: directionProfile,
            yaBracket: kanaYaBracketMode
        ).map { row in
            row.map {
                displayedKanaForKanaCharacterModeIfNeeded($0.remapped(for: directionProfile))
            }
        }
    }

    // 最下段: 修飾キー・(3×3 なら わ)・句読点。5×2 は わ が段の中にある
    private var padKanaBottomRow: [FlickKanaSet] {
        kanaLayoutMode == .threeByThreePlusWa
            ? [modifierSelectorKey, threeByThreeWaKana, punctuationKana]
            : [modifierSelectorKey, punctuationKana]
    }

    private var padKanaBlock: some View {
        let kanaRows = padKanaRows
        let rowHeight = padRowHeight(rowCount: kanaRows.count + 1)
        let fontSize = kanaThreeByThreeMainLabelFontSize(for: kanaFlickGuideDisplayMode)
        // かな5×2+QWERTY/AZERTY だけガイド文字の位置を変える(4146)。ほかは FlickKeyView の初期値のまま
        let guideOffsets = PadSideBySideLayout.kanaGuideOffsets(
            kanaLayoutMode: kanaLayoutMode,
            usesTypewriterLatinLayout: usesTypewriterLatinLayout
        )

        return VStack(spacing: keyboardRowSpacing) {
            ForEach(Array(kanaRows.enumerated()), id: \.offset) { rowIndex, row in
                HStack(spacing: keyboardRowSpacing) {
                    ForEach(row) { kana in
                        FlickKeyView(
                            kana: kana,
                            onCommit: commitPadKanaText,
                            mainLabelFontSize: fontSize,
                            flickGuideDisplayModeOverride: kanaFlickGuideDisplayMode,
                            showsDirectionalHints: kanaFlickGuideDisplayMode == .fourDirections,
                            directionalHintHorizontalOffset: guideOffsets?.horizontal ?? FlickKeyView.Metrics.directionHintHorizontalOffset,
                            directionalHintVerticalOffset: guideOffsets?.vertical ?? FlickKeyView.Metrics.directionHintVerticalOffset,
                            onTouchStateChanged: { isTouching in
                                updatePadActiveLayer(isTouching, layerIndex: rowIndex, column: .kana)
                            }
                        )
                            .frame(maxWidth: .infinity)
                            .frame(height: rowHeight)
                    }
                }
                .zIndex(zIndex(for: rowIndex))
            }

            HStack(spacing: keyboardRowSpacing) {
                ForEach(padKanaBottomRow) { kana in
                    padKanaBottomRowKey(kana, fontSize: fontSize, layerIndex: kanaRows.count)
                        .frame(maxWidth: .infinity)
                        .frame(height: rowHeight)
                }
            }
            .zIndex(zIndex(for: kanaRows.count))
        }
    }

    @ViewBuilder
    private func padKanaBottomRowKey(_ kana: FlickKanaSet, fontSize: CGFloat, layerIndex: Int) -> some View {
        if kana.id == modifierSelectorKey.id {
            FlickKeyView(
                kana: kana,
                onCommit: selectPadModifierMode,
                onCommitWithDirection: selectPadModifierMode,
                mainLabelFontSize: modifierMainLabelFontSize,
                flickGuideDisplayModeOverride: modifierFlickGuideDisplayMode,
                showsDirectionalHints: showsModifierFlickGuideCharacters,
                idleReplacement: modifierIdleReplacement,
                onLongPress: onToggleParenthesesWrapper,
                directionalFlickThreshold: modifierDirectionalFlickThreshold,
                directionalCommitThreshold: modifierDirectionalCommitThreshold,
                onTouchStateChanged: { isTouching in
                    updatePadActiveLayer(isTouching, layerIndex: layerIndex, column: .kana)
                }
            )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            isPrefixModifierActive ? accentColor.opacity(0.95) : Color.clear,
                            lineWidth: 2
                        )
                )
        } else {
            FlickKeyView(
                kana: kana,
                onCommit: commitPadKanaText,
                mainLabelFontSize: fontSize,
                flickGuideDisplayModeOverride: kanaFlickGuideDisplayMode,
                showsDirectionalHints: kanaFlickGuideDisplayMode == .fourDirections,
                idleReplacement: kana.id == punctuationKana.id ? punctuationIdleReplacement : nil,
                onTouchStateChanged: { isTouching in
                    updatePadActiveLayer(isTouching, layerIndex: layerIndex, column: .kana)
                }
            )
        }
    }

    // かなのキーは、面がラテン文字・数字(欄の種類で開いたとき)でも、かなに戻してから打つ。
    // VC への通知(onInputModeChanged)を先に済ませる。変化の監視(body の onChange)は描画の後なので、
    // 待つと最初の 1 字が未確定にならずにそのまま入る。監視からの 2 度目の通知は VC が同じモードとして捨てる
    private func ensurePadKanaMode() {
        guard inputMode != .kana else {
            return
        }
        switchInputMode(.kana)
        onInputModeChanged(.kana, "iPad の かなキー")
    }

    private func commitPadKanaText(_ text: String) {
        ensurePadKanaMode()
        commitText(text)
    }

    private func selectPadModifierMode(_ output: String) {
        selectPadModifierMode(output, direction: .milieu)
    }

    private func selectPadModifierMode(_ output: String, direction: FlickDirection) {
        ensurePadKanaMode()
        selectModifierMode(output, direction: direction)
    }

    // MARK: - ラテン文字・数字(かなのまま入れる)

    // かなの未確定があれば確定し、その字を後ろに続けて 1 回で入れる(VC の handlePadDirectTextInput)。
    // 確定してから別に入れると、字が確定した文字列の前に入った(4010、ユーザ報告。同じ回の 2 つの編集の順がホストで
    // 入れ替わる理由は突き止めていない。1 回の編集にまとめれば順は決まる)
    private func commitPadDirectText(_ text: String) {
        if inputMode == .kana, let onPadDirectTextInput {
            onPadDirectTextInput(text)
        } else {
            onTextInput(text)
        }
    }

    private func commitPadLatinText(_ text: String) {
        if text == FlickKanaLayout.latinShiftKeyToken {
            togglePadLatinShift()
            return
        }
        let output = PadSideBySideLayout.latinOutput(text, shiftState: latinShiftState)
        commitPadDirectText(output.text)
        if latinShiftState != output.nextShiftState {
            latinShiftState = output.nextShiftState
        }
    }

    private func togglePadLatinShift() {
        latinShiftState = PadSideBySideLayout.toggledShiftState(latinShiftState)
    }

    private func lockPadLatinShift() {
        latinShiftState = .locked
    }

    // シフト中はラテン文字のキーを大文字で出す(displayedKana はラテン文字モードでしか効かないので別に持つ)
    private func padDisplayedLatinKana(_ kana: FlickKanaSet) -> FlickKanaSet {
        guard latinShiftState != .off, isLatinAlphabetKey(kana.center) else {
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

    // ラテン文字の束に 数字と記号の配列を出しているか(QWERTY/AZERTY のときだけ。3×3 には切り替えのキーが無い)
    private var padLatinBlockShowsNumbers: Bool {
        usesTypewriterLatinLayout && inputState.padLatinBlockShowsNumbers
    }

    // [123]/[abc]。シフトは切り替えのたびに切る(ラテン文字の大文字のシフトを、記号のシフトとして持ち越さない)
    private func setPadLatinBlockShowsNumbers(_ showsNumbers: Bool) {
        inputState.padLatinBlockShowsNumbers = showsNumbers
        if latinShiftState != .off {
            latinShiftState = .off
        }
    }

    // 数字と記号の配列のキー。かなの未確定があれば確定してから入れる(ラテン文字のキーと同じ)
    private func commitPadLatinBlockNumberText(_ text: String) {
        if text == FlickKanaLayout.latinShiftKeyToken {
            togglePadLatinShift()
            return
        }
        commitPadDirectText(text)
        let nextShiftState = PadSideBySideLayout.shiftStateAfterNumberKey(latinShiftState)
        if latinShiftState != nextShiftState {
            latinShiftState = nextShiftState
        }
    }

    private var padLatinRows: [[FlickKanaSet]] {
        let rows = FlickKanaLayout.latinRows(for: directionProfile, layoutMode: latinLayoutMode)
        guard usesTypewriterLatinLayout else {
            return rows
        }
        let showsNumbers = padLatinBlockShowsNumbers
        let isShifted = latinShiftState != .off
        // 上の 3 段: ラテン文字(QWERTY は右シフトを足す)か、iPhone の clavier と同じ 数字・記号・括弧の 3 段(4013、ユーザ指定)。
        // clavier の 3 段めは 左シフト+6 字+右シフト。iPhone の縦画面は右シフトを削除に差し替えるが、iPad は削除が
        // 右端の列にあるので右シフトのまま
        let upperRows = showsNumbers
            ? FlickKanaLayout.numberRows(
                for: directionProfile,
                layoutMode: .clavier,
                temperatureUnit: temperatureUnit,
                isShifted: isShifted
            )
            : PadSideBySideLayout.latinRowsAddingRightShift(rows, layoutMode: latinLayoutMode)
        // 最下段: アポストロフィーと @ / 空白 . -(上フリックは iPhone の配列と同じ。3951)。[123]/[abc] は右端の列(4144)
        // 数字の列が出ているときは [123/abc] も最下段(空白の右)に置く(4162)
        let bottomKeys = PadSideBySideLayout.typewriterBottomRowKeys(
            showsNumbers: showsNumbers,
            isShifted: isShifted,
            includesBlockSwitch: padSideBySideShowsNumberPad
        ).map { key in
            key == PadSideBySideLayout.latinSpaceToken || key == PadSideBySideLayout.latinBlockSwitchToken
                ? FlickKanaSet(label: key, center: key, up: "", right: "", down: "", left: "", usesProfileDependentGuideOrder: false)
                : FlickKanaLayout.typewriterSymbolKey(key)
        }
        return upperRows + [[Self.latinApostropheKey] + bottomKeys]
    }

    private var padLatinGuideDisplayMode: FlickGuideDisplayMode {
        latinLayoutMode == .flick ? latinFlickGuideDisplayMode : .off
    }

    private var padLatinBlock: some View {
        let latinRows = padLatinRows
        let rowHeight = padRowHeight(rowCount: latinRows.count)

        return VStack(spacing: keyboardRowSpacing) {
            ForEach(Array(latinRows.enumerated()), id: \.offset) { rowIndex, row in
                Group {
                    if usesTypewriterLatinLayout, rowIndex == latinRows.count - 1, latinRows.count >= 3 {
                        padTypewriterBottomRow(row, rowIndex: rowIndex, thirdRowKeyCount: latinRows[2].count, rowHeight: rowHeight)
                    } else {
                        HStack(spacing: keyboardRowSpacing) {
                            ForEach(row) { kana in
                                padLatinKey(kana, rowIndex: rowIndex)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: rowHeight)
                            }
                        }
                    }
                }
                .zIndex(zIndex(for: rowIndex))
            }
        }
    }

    // QWERTY/AZERTY の最下段(' @ / 空白 . -)。空白以外は 3 段めのキー(w/x/c)と同じ幅にそろえ、空白が残りを取る(4144、ユーザ指定)
    private func padTypewriterBottomRow(_ row: [FlickKanaSet], rowIndex: Int, thirdRowKeyCount: Int, rowHeight: CGFloat) -> some View {
        GeometryReader { geometry in
            let keyWidth = PadSideBySideLayout.typewriterBottomRowKeyWidth(
                totalWidth: geometry.size.width,
                thirdRowKeyCount: thirdRowKeyCount,
                spacing: keyboardRowSpacing
            )
            HStack(spacing: keyboardRowSpacing) {
                ForEach(row) { kana in
                    if kana.center == PadSideBySideLayout.latinSpaceToken {
                        padLatinKey(kana, rowIndex: rowIndex)
                            .frame(maxWidth: .infinity)
                            .frame(height: rowHeight)
                    } else {
                        padLatinKey(kana, rowIndex: rowIndex)
                            .frame(width: keyWidth)
                            .frame(height: rowHeight)
                    }
                }
            }
        }
        .frame(height: rowHeight)
    }

    @ViewBuilder
    private func padLatinKey(_ kana: FlickKanaSet, rowIndex: Int) -> some View {
        if isLatinShiftKey(kana) {
            LatinShiftKeyButton(
                isOn: latinShiftState != .off,
                isLocked: latinShiftState == .locked,
                onTap: togglePadLatinShift,
                onLongPress: lockPadLatinShift
            )
        } else if kana.center == PadSideBySideLayout.latinSpaceToken {
            // QWERTY/AZERTY の最下段の空白(4144、ユーザ指定)。かなの途中は[変換]になる(右端にあったときと同じ)
            spaceActionKeyButton(
                title: spaceKeyDisplayTitle,
                titleOpacity: spaceKeyDisplayOpacity
            )
        } else if kana.center == PadSideBySideLayout.latinBlockSwitchToken {
            padLatinBlockSwitchButton
        } else if padLatinBlockShowsNumbers {
            FlickKeyView(
                kana: kana,
                onCommit: commitPadLatinBlockNumberText,
                mainLabelFontSize: PadSideBySideLayout.typewriterBlockKeyFontSize,
                mainLabelFontWeight: .semibold,
                flickGuideDisplayModeOverride: .off,
                showsDirectionalHints: false,
                // 長押しの候補は iPhone の clavier と同じ(下付き数字・近い記号・引用符。3950/3975/4000)
                longPressCandidates: Self.longPressCandidates(
                    center: kana.center,
                    inputMode: .number,
                    latinLayoutMode: latinLayoutMode,
                    numberLayoutMode: .clavier,
                    isShifted: latinShiftState != .off,
                    quotationStyles: quotationStyles
                ),
                onTouchStateChanged: { isTouching in
                    updatePadActiveLayer(isTouching, layerIndex: rowIndex, column: .latin)
                }
            )
        } else {
            let isLetter = isLatinAlphabetKey(kana.center)
            FlickKeyView(
                kana: padDisplayedLatinKana(kana),
                onCommit: commitPadLatinText,
                mainLabelFontSize: usesTypewriterLatinLayout ? PadSideBySideLayout.typewriterBlockKeyFontSize : 28,
                mainLabelFontWeight: usesTypewriterLatinLayout ? .semibold : .bold,
                flickGuideDisplayModeOverride: padLatinGuideDisplayMode,
                showsDirectionalHints: padLatinGuideDisplayMode == .fourDirections,
                longPressCandidates: Self.longPressCandidates(
                    center: kana.center,
                    inputMode: .latin,
                    latinLayoutMode: latinLayoutMode,
                    numberLayoutMode: numberLayoutMode,
                    isShifted: latinShiftState != .off,
                    quotationStyles: quotationStyles
                ),
                // QWERTY/AZERTY のラテン文字はフリックを持たない(iPhone の allowsDirectionalFlick と同じ)
                allowsDirectionalFlick: latinLayoutMode == .flick || !isLetter,
                onTouchStateChanged: { isTouching in
                    updatePadActiveLayer(isTouching, layerIndex: rowIndex, column: .latin)
                }
            )
        }
    }

    private var padNumberRows: [[FlickKanaSet]] {
        FlickKanaLayout.numberRows(
            for: directionProfile,
            layoutMode: PadSideBySideLayout.numberLayoutMode(
                setting: numberLayoutMode,
                initialInputMode: initialInputMode
            ),
            temperatureUnit: temperatureUnit
        )
    }

    private var padNumberBlock: some View {
        let numberRows = padNumberRows
        let rowHeight = padRowHeight(rowCount: numberRows.count)
        let showsHints = numberFlickGuideDisplayMode == .fourDirections

        return VStack(spacing: keyboardRowSpacing) {
            ForEach(Array(numberRows.enumerated()), id: \.offset) { rowIndex, row in
                HStack(spacing: keyboardRowSpacing) {
                    ForEach(row) { kana in
                        FlickKeyView(
                            kana: kana,
                            onCommit: commitPadDirectText,
                            mainLabelFontSize: showsHints ? 24 : 28,
                            flickGuideDisplayModeOverride: numberFlickGuideDisplayMode,
                            showsDirectionalHints: showsHints,
                            directionalHintFontScale: showsHints ? 1.2 : 1,
                            downDirectionalHintFontScale: numberDownDirectionalHintScale,
                            downDirectionalHintVerticalOffsetAdjustment: numberDownDirectionalHintVerticalOffsetAdjustment,
                            directionalHintOpacity: numberDirectionalHintOpacity,
                            onTouchStateChanged: { isTouching in
                                updatePadActiveLayer(isTouching, layerIndex: rowIndex, column: .number)
                            }
                        )
                            .frame(maxWidth: .infinity)
                            .frame(height: rowHeight)
                    }
                }
                .zIndex(zIndex(for: rowIndex))
            }
        }
    }

    // MARK: - 右端(削除・空白・改行)

    // 並びは PadSideBySideLayout.actionColumnSlots(4153、ユーザ指定): 上から 削除・[123/abc](QWERTY/AZERTY。空白は
    // ラテン文字の束の最下段)または空白(3×3)・改行(2 段)。地球儀が要るとき(needsInputModeSwitchKey)は
    // 最下段に 🌐 を置く(ガイドライン 4.4.1。2785)。数字の列が出ているときは真ん中も空白(4162)
    private var padActionColumn: some View {
        let rowHeight = mainFlickKeyHeight
        let slots = PadSideBySideLayout.actionColumnSlots(
            usesTypewriterLatinLayout: usesTypewriterLatinLayout,
            showsNextKeyboardKey: showsNextKeyboardKey,
            showsNumberColumn: padSideBySideShowsNumberPad
        )

        return VStack(spacing: keyboardRowSpacing) {
            ForEach(Array(slots.enumerated()), id: \.offset) { index, entry in
                padActionSlotView(entry.slot)
                    .frame(maxWidth: .infinity)
                    .frame(height: PadSideBySideLayout.actionSlotHeight(rows: entry.rows, rowHeight: rowHeight, spacing: keyboardRowSpacing))
            }
        }
    }

    // [123]/[abc]。右端の列(数字の列が無いとき)か、ラテン文字の最下段(数字の列があるとき。4162)に置く
    private var padLatinBlockSwitchButton: some View {
        let showsNumbers = padLatinBlockShowsNumbers
        return ActionKeyButton(
            title: showsNumbers ? "abc" : "123",
            accessibilityLabel: showsNumbers ? "ラテン文字" : "数字と記号",
            fontSize: 18,
            action: { setPadLatinBlockShowsNumbers(!showsNumbers) }
        )
    }

    @ViewBuilder
    private func padActionSlotView(_ slot: PadSideBySideLayout.ActionSlot) -> some View {
        switch slot {
        case .delete:
            deleteActionKey(isBelowCandidateHeader: true)
        case .returnKey:
            returnActionKey()
        case .space:
            spaceActionKeyButton(
                title: spaceKeyDisplayTitle,
                titleOpacity: spaceKeyDisplayOpacity
            )
        case .latinBlockSwitch:
            padLatinBlockSwitchButton
        case .nextKeyboard:
            ActionKeyButton(
                title: "🌐",
                accessibilityLabel: "次のキーボード",
                fontSize: 22,
                action: onAdvanceKeyboard
            )
        }
    }
}
