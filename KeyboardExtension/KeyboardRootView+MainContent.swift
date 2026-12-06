import SwiftUI

// キーボード本体(候補バーより下)の描画。入力モード(かな/英/数/記号/絵文字/顔文字)と
// レイアウトモードに応じて各レイアウトビューを組み立てる中核。個々のレイアウトは
// +GridLayouts / +LandscapeLayouts / +EmojiKaomojiLayouts に委譲する。
extension KeyboardRootView {
    @ViewBuilder
    var keyboardMainContent: some View {
        // 特殊モード(書式化数値・絵文字・顔文字・記号・部首)は AnyView で型を消す(2921)。
        // この分岐は 300 行超の巨大な条件型になり、Xcode 27 の最適化が壊れた値を retain して落ちる。
        // かな入力の本流はここを通らないので、型消去による再構築の不利は受けない
        // (モード切替のときだけ通り、そこでは元々作り直しになる)
        // iPad 用の配列も AnyView で包み、iPhone の分岐の型に混ぜない(定義は +PadSideBySideLayout)
        if usesPadSideBySideMainContent {
            AnyView(padSideBySideMainContent)
        } else if inputMode == .formattedNumber {
            AnyView(formattedNumberKeyboardView)
        } else if inputMode == .emoji {
            switch emojiInputSubmode {
            case .emoji:
                AnyView(emojiKeyboardView)
            case .kaomoji:
                AnyView(kaomojiKeyboardView)
            case .symbols:
                AnyView(symbolKeyboardView)
            case .kanjiRadical:
                AnyView(kanjiRadicalKeyboardView)
            }
        } else if usesLandscapeLatinTypewriterLayout {
            HStack(spacing: keyboardRowSpacing) {
                landscapeLatinModeSwitchColumn
                landscapeLatinTypewriterMainCluster
                    .frame(maxWidth: .infinity)
            }
        } else if isKanaThreeByThreeMode {
            threeByThreeKanaGrid
        } else if usesLandscapeCompactNumberLayout {
            landscapeNumberNarrowGrid
        } else if usesThreeByThreeGridForNumberOrLatin {
            threeByThreeNumberOrLatinGrid
        } else {
            if isKanaFiveByTwoMode {
                HStack(spacing: keyboardRowSpacing) {
                    compactLeftModeSwitchButton(slot: 0, height: mainFlickKeyHeight)

                    ForEach(kanaFiveByTwoTopNumberKeys, id: \.self) { key in
                        ActionKeyButton(
                            title: key,
                            fontSize: 18,
                            action: { commitText(key) }
                        )
                            .frame(maxWidth: .infinity)
                            .frame(height: mainFlickKeyHeight)
                    }
                }
            }

            // 面を切り替えると、消える段の中身(ForEach の closure)が消える前に新しい面の状態で作り直される(4040)。
            // inputState は @Observable で、closure が読んだ inputMode の変化で closure だけが先に呼び直されるため。
            // AZERTY の 26 キーがかなの値でガイド文字まで作り、一時確保が +3MB 増えていた。組み立てたときの面と
            // 今の面が違えば、その段はもう消えるのでキーを並べない。if で空のビューに差し替える形は型が太って
            // 落ちる(2921 と同じ AttributeGraph の比較で SIGSEGV。シミュレーターで確認)ので、並べる一覧のほうを空にする
            let surfaceInputMode = inputMode
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                HStack(spacing: keyboardRowSpacing) {
                    let bottomRowKeyMetrics = portraitLatinBottomRowKeyMetrics(rowIndex: rowIndex)
                    let compactLeftModeSwitchSlot = isKanaFiveByTwoMode ? rowIndex + 1 : rowIndex

                    if showsCompactLeftModeSwitchButtons && compactLeftModeSwitchSlot < 4 {
                        compactLeftModeSwitchButton(slot: compactLeftModeSwitchSlot, height: mainFlickKeyHeight)
                    }

                    ForEach(inputMode == surfaceInputMode ? row : []) { kana in
                        if shouldReplacePortraitAzertyRightShiftWithDelete(
                            rowIndex: rowIndex,
                            kana: kana
                        ) {
                            // AZERTY: 右シフトの位置に アポストロフィー + 削除(3512。定義コメント参照)
                            latinApostropheKeyView(width: bottomRowKeyMetrics?.apostrophe, rowIndex: rowIndex)
                            inlineLatinDeleteKey(fixedWidth: bottomRowKeyMetrics?.delete)
                        } else if shouldReplacePortraitClavierRightShiftWithDelete(
                            rowIndex: rowIndex,
                            kana: kana
                        ) {
                            inlineLatinDeleteKey()
                        } else if isLatinShiftKey(kana) {
                            let shiftKey = LatinShiftKeyButton(
                                isOn: latinShiftState != .off,
                                isLocked: latinShiftState == .locked,
                                onTap: handleLatinShiftTap,
                                onLongPress: handleLatinShiftLongPress
                            )

                            if let bottomRowKeyMetrics {
                                shiftKey
                                    .frame(width: bottomRowKeyMetrics.shift, height: mainFlickKeyHeight)
                            } else {
                                shiftKey
                                    .frame(maxWidth: .infinity)
                                    .frame(height: mainFlickKeyHeight)
                            }
                        } else {
                            let renderedKana = displayedKana(for: kana)

                            let letterKey = FlickKeyView(
                                kana: renderedKana,
                                onCommit: commitText,
                                mainLabelFontSize: (inputMode == .number && effectiveNumberLayoutMode == .clavier)
                                    ? clavierMainKeyFontSize(for: renderedKana.center)
                                    : 28,
                                mainLabelFontWeight: rowKeyMainLabelFontWeight,
                                showsDirectionalHints: showsFlickGuideCharacters,
                                idleReplacement: rowKeyIdleReplacement(for: renderedKana),
                                longPressCandidates: longPressCandidates(for: kana),
                                longPressCandidatePanelPlacement: longPressCandidatePanelPlacement(forRowIndex: rowIndex),
                                allowsDirectionalFlick: allowsDirectionalFlick(for: kana),
                                onTouchStateChanged: { isTouching in
                                    updateActiveLayer(isTouching, layerIndex: rowIndex)
                                }
                            )

                            if let bottomRowKeyMetrics {
                                letterKey
                                    .frame(width: bottomRowKeyMetrics.letter, height: mainFlickKeyHeight)
                            } else {
                                letterKey
                                    .frame(maxWidth: .infinity)
                                    .frame(height: mainFlickKeyHeight)
                            }
                        }
                    }

                    // QWERTY: 中段(asdfghjkl)の右端に半分幅のアポストロフィー(3515。横向きの配列と同じ位置)
                    if let apostropheWidth = portraitQwertyMiddleRowApostropheWidth(rowIndex: rowIndex) {
                        latinApostropheKeyView(width: apostropheWidth, rowIndex: rowIndex)
                    }

                    if shouldAppendPortraitQwertyDeleteKey(rowIndex: rowIndex) {
                        inlineLatinDeleteKey(fixedWidth: bottomRowKeyMetrics?.delete)
                    }
                }
                .padding(horizontalInsetsForMainRow(rowIndex))
                .zIndex(zIndex(for: rowIndex))
            }

            let unifiedActionRowHeight = isLandscapeLayout ? compactActionKeyHeight : mainFlickKeyHeight
            let unifiedActionRowTopSpacing = isLandscapeLayout ? actionRowTopSpacing : 0

            HStack(spacing: keyboardRowSpacing) {
                if shouldShowCompactLeftModeSwitchInBottomActionRow {
                    let compactLeftModeSwitchSlot = isKanaFiveByTwoMode ? rows.count + 1 : rows.count
                    compactLeftModeSwitchButton(slot: compactLeftModeSwitchSlot, height: unifiedActionRowHeight)
                }

                if showsNextKeyboardKey {
                    if usesCompactKanaFiveByTwoBottomActionRow {
                        FlickKeyView(
                            kana: compactKeyboardSwitchKana,
                            onCommit: selectCompactKeyboardSwitchKey,
                            onCommitWithDirection: selectCompactKeyboardSwitchKey,
                            mainLabelFontSize: kaomojiTransitionIconFontSize,
                            showsDirectionalHints: showsFlickGuideCharacters,
                            showsGuideText: false,
                            onLongPress: handleCompactKeyboardSwitchLongPress,
                            activePreviewFontSize: kanaModeSwitcherPreviewFontSize,
                            activeMainLabelFontSizeProvider: { direction, mainText in
                                kanaModeSwitcherMainLabelFontSizeForDirection(
                                    direction,
                                    mainText: mainText
                                )
                            },
                            activePreviewFontSizeProvider: { direction, previewText in
                                kanaModeSwitcherPreviewFontSizeForDirection(
                                    direction,
                                    previewText: previewText
                                )
                            },
                            activePreviewHorizontalPadding: kanaModeSwitcherPreviewHorizontalPadding,
                            directionalHintHorizontalOffset: 16
                        )
                            .frame(width: bottomActionRowGlobeKeyWidth, height: unifiedActionRowHeight)
                    } else {
                        ActionKeyButton(
                            title: "🌐",
                            fixedWidth: bottomActionRowGlobeKeyWidth,
                            action: onAdvanceKeyboard
                        )
                            .frame(height: unifiedActionRowHeight)
                    }
                }

                if usesPortraitLatinInlineDeleteLayout {
                    // 上フリックを持つ(3951)。段のキーと同じ部品で描く
                    typewriterSymbolKeyView(
                        portraitLatinDeleteReplacementSymbol,
                        fontSize: clavierInlineSymbolFontSize(for: portraitLatinDeleteReplacementSymbol),
                        width: portraitLatinInlineActionSymbolKeyWidth,
                        height: unifiedActionRowHeight,
                        layerIndex: rows.count
                    )
                } else if usesPortraitClavierInlineDeleteLayout {
                    // delete 自体は行3 右端に配置済み。AZERTY 行末の `@` と同じスロットには
                    // clavier の最初の記号(`@`/shift時 `・`)を置き、space 位置を AZERTY と
                    // 揃える。フォントサイズは記号ごと(clavierInlineSymbolFontSize)。
                    clavierInlineSymbolKey(at: 0, height: unifiedActionRowHeight, layerIndex: rows.count)
                } else {
                    deleteActionKey(fixedWidth: bottomActionRowDeleteKeyWidth)
                        .frame(height: unifiedActionRowHeight)
                }

                if usesPortraitLatinInlineDeleteLayout {
                    latinSpaceLeftActionButtons(
                        fixedWidth: portraitLatinInlineActionSymbolKeyWidth,
                        keyHeight: unifiedActionRowHeight,
                        layerIndex: rows.count
                    )
                } else if usesPortraitClavierInlineDeleteLayout {
                    // AZERTY の space-left 位置(`/`)に clavier の2番目の記号を置く。
                    clavierInlineSymbolKey(at: 1, height: unifiedActionRowHeight, layerIndex: rows.count)
                }

                spaceKeyButton(fixedWidth: nil, keyHeight: unifiedActionRowHeight)

                if inputMode == .latin {
                    latinSpaceRightActionButtons(
                        fixedWidth: usesPortraitLatinInlineDeleteLayout
                            ? portraitLatinInlineActionSymbolKeyWidth
                            : nil,
                        keyHeight: unifiedActionRowHeight,
                        layerIndex: rows.count
                    )
                } else if usesPortraitClavierInlineDeleteLayout {
                    // AZERTY の space-right 位置(`.`/`-`)に clavier の3,4番目の記号を置く。
                    ForEach([2, 3], id: \.self) { index in
                        clavierInlineSymbolKey(at: index, height: unifiedActionRowHeight, layerIndex: rows.count)
                    }
                }

                if inputMode == .kana {
                    FlickKeyView(
                        kana: modifierSelectorKey,
                        onCommit: selectModifierMode,
                        onCommitWithDirection: selectModifierMode,
                        mainLabelFontSize: modifierMainLabelFontSize,
                        flickGuideDisplayModeOverride: modifierFlickGuideDisplayMode,
                        showsDirectionalHints: showsModifierFlickGuideCharacters,
                        idleReplacement: modifierIdleReplacement,
                        onLongPress: onToggleParenthesesWrapper,
                        directionalFlickThreshold: modifierDirectionalFlickThreshold,
                        directionalCommitThreshold: modifierDirectionalCommitThreshold,
                        onTouchStateChanged: { isTouching in
                            updateActiveLayer(isTouching, layerIndex: rows.count)
                        }
                    )
                        .frame(width: bottomActionRowKanaTrailingKeyWidth, height: selectorKeySize)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(
                                    isPrefixModifierActive
                                        ? accentColor.opacity(0.95)
                                        : Color.clear,
                                    lineWidth: 2
                                )
                        )

                    FlickKeyView(
                        kana: punctuationKana,
                        onCommit: commitText,
                        showsDirectionalHints: showsFlickGuideCharacters,
                        idleReplacement: punctuationIdleReplacement,
                        onTouchStateChanged: { isTouching in
                            updateActiveLayer(isTouching, layerIndex: rows.count)
                        }
                    )
                        .frame(width: bottomActionRowKanaTrailingKeyWidth, height: selectorKeySize)
                } else if inputMode == .number {
                    if effectiveNumberLayoutMode == .clavier && !isLandscapeLayout {
                        // clavier portrait: shift は行3 左、delete は行3 右、#$%& は
                        // delete跡 / space-left / space-right に配置済み(AZERTY と
                        // 同じ位置)。 あい/abc/⌘ は左 compact mode switch 列に集約
                        // しているので system 行右端には何も追加しない。
                        EmptyView()
                    } else {
                        ReturnToKanaPaletteKey(
                            title: "あい",
                            fixedWidth: 58,
                            candidates: KeyboardRootView.modePaletteLabels,
                            paletteColumnCount: modePaletteColumnCount,
                            onReturn: { switchInputMode(.kana) },
                            onSelectCandidate: { _ = selectModePalette($0) }
                        )
                            .frame(height: unifiedActionRowHeight)

                        ActionKeyButton(
                            title: "abc",
                            fontSize: leftModeSwitchLatinFontSize,
                            fixedWidth: 58,
                            action: { switchInputMode(.latin) }
                        )
                            .frame(height: unifiedActionRowHeight)

                        ActionKeyButton(
                            title: "⌘",
                            accessibilityLabel: "記号入力",
                            fontSize: symbolTransitionIconFontSize,
                            fixedWidth: 58,
                            action: enterSymbolsMode
                        )
                            .frame(height: unifiedActionRowHeight)
                    }
                } else {
                    if !showsCompactLeftModeSwitchButtons {
                        ReturnToKanaPaletteKey(
                            title: "あい",
                            fixedWidth: 58,
                            candidates: KeyboardRootView.modePaletteLabels,
                            paletteColumnCount: modePaletteColumnCount,
                            onReturn: { switchInputMode(.kana) },
                            onSelectCandidate: { _ = selectModePalette($0) }
                        )
                            .frame(height: unifiedActionRowHeight)

                        ActionKeyButton(
                            title: "123",
                            fontSize: 20,
                            fixedWidth: 58,
                            action: { switchInputMode(.number) }
                        )
                            .frame(height: unifiedActionRowHeight)
                    }
                }

                returnActionKey(
                    fixedWidth: (usesPortraitLatinInlineDeleteLayout || usesPortraitClavierInlineDeleteLayout)
                        ? portraitLatinInlineReturnKeyWidth
                        : bottomActionRowReturnKeyWidth
                )
                    .frame(height: unifiedActionRowHeight)
            }
            .padding(.top, unifiedActionRowTopSpacing)
            .zIndex(zIndex(for: rows.count))
        }
    }
}
