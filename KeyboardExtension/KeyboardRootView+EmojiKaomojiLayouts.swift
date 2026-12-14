import SwiftUI
import UIKit
import CoreFoundation
import Darwin

extension KeyboardRootView {
    // 一覧の列数。iPad 用の配列を使うときは詰めて並べる(PadSideBySideLayout.panelColumnCount。4010)。iPhone は従来の数
    func panelGridColumnCount(_ grid: PadSideBySideLayout.PanelGrid, phone: Int) -> Int {
        usesPadSideBySideLayout
            ? PadSideBySideLayout.panelColumnCount(grid, isLandscape: padSideBySideIsLandscape)
            : phone
    }

    var emojiGridColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: emojiGridSpacing),
            count: panelGridColumnCount(.emoji, phone: 9)
        )
    }

    var symbolGridColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: emojiGridSpacing),
            count: panelGridColumnCount(.symbols, phone: 8)
        )
    }

    var kaomojiSearchReadingColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: keyboardRowSpacing), count: 3)
    }

    func measuredKaomojiWidth(_ kaomoji: String) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: kaomojiFontSize, weight: .semibold)
        ]
        let textWidth = ceil((kaomoji as NSString).size(withAttributes: attributes).width)
        return max(kaomojiMinKeyWidth, textWidth + kaomojiHorizontalPadding * 2)
    }

    func kaomojiRows(
        for availableWidth: CGFloat,
        entries: [String]
    ) -> [KaomojiRowLayout] {
        let minSpacing = keyboardRowSpacing * kaomojiMinInterItemSpacingMultiplier

        guard !entries.isEmpty else {
            return []
        }

        guard availableWidth > 0 else {
            return [KaomojiRowLayout(items: entries, spacing: minSpacing)]
        }

        var rows: [KaomojiRowLayout] = []
        var currentRow: [String] = []
        var currentRowItemsWidth: CGFloat = 0

        func appendCurrentRow() {
            guard !currentRow.isEmpty else {
                return
            }

            let resolvedSpacing: CGFloat
            if currentRow.count > 1 {
                let distributed = (availableWidth - currentRowItemsWidth)
                    / CGFloat(currentRow.count - 1)
                resolvedSpacing = max(minSpacing, distributed)
            } else {
                resolvedSpacing = minSpacing
            }

            rows.append(KaomojiRowLayout(items: currentRow, spacing: resolvedSpacing))
            currentRow.removeAll(keepingCapacity: true)
            currentRowItemsWidth = 0
        }

        for kaomoji in entries {
            let keyWidth = min(measuredKaomojiWidth(kaomoji), availableWidth)

            if currentRow.isEmpty {
                currentRow = [kaomoji]
                currentRowItemsWidth = keyWidth
                continue
            }

            let nextItemCount = currentRow.count + 1
            let nextItemsWidth = currentRowItemsWidth + keyWidth
            let nextRequiredWidth = nextItemsWidth + minSpacing * CGFloat(nextItemCount - 1)
            let canAppendByWidth = nextRequiredWidth <= availableWidth
            let canAppendByCount = nextItemCount <= kaomojiMaxColumns

            if canAppendByWidth && canAppendByCount {
                currentRow.append(kaomoji)
                currentRowItemsWidth = nextItemsWidth
            } else {
                appendCurrentRow()
                currentRow = [kaomoji]
                currentRowItemsWidth = keyWidth
            }
        }

        appendCurrentRow()

        return rows
    }

    @ViewBuilder
    func kaomojiRowLayoutsView(
        _ rows: [KaomojiRowLayout],
        availableWidth: CGFloat,
        sectionID: String
    ) -> some View {
        let indexedRows = Array(rows.enumerated()).map { index, row in
            (id: "\(sectionID)-row-\(index)", row: row)
        }

        ForEach(indexedRows, id: \.id) { rowEntry in
            let row = rowEntry.row
            HStack(spacing: row.spacing) {
                ForEach(Array(row.items.enumerated()), id: \.offset) { _, kaomoji in
                    KaomojiKeyButton(kaomoji: kaomoji) {
                        commitEmojiKaomojiSymbolText(kaomoji)
                    }
                    .frame(
                        width: min(measuredKaomojiWidth(kaomoji), availableWidth),
                        height: compactKaomojiKeyHeight
                    )
                }

                if row.items.count == 1 {
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // 面ごとにスクロール縁のぼかしを切る(3140)。根で被せると候補欄の上余白まで消えた
    var emojiKeyboardView: some View {
        KeyboardRootEmojiKeyboardSectionView(
            selectedEmojiCategory: Bindable(inputState).selectedEmojiCategory,
            suppressedEmojis: suppressedEmojis,
            keyboardRowSpacing: keyboardRowSpacing,
            emojiGridColumns: emojiGridColumns,
            emojiGridSpacing: emojiGridSpacing,
            compactEmojiKeyHeight: compactEmojiKeyHeight,
            mainFlickKeyHeight: mainFlickKeyHeight,
            fourRowAlignedTopContentHeight: fourRowAlignedTopContentHeight,
            fourRowAlignedClusterHeight: fourRowAlignedClusterHeight,
            keyRepeatInitialDelay: keyRepeatInitialDelay,
            keyRepeatInterval: keyRepeatInterval,
            onTextInput: commitEmojiKaomojiSymbolText,
            onSwitchToKana: { switchInputMode(.kana) },
            onSelectModePalette: { _ = selectModePalette($0) },
            paletteColumnCount: modePaletteColumnCount,
            returnKeyWidth: modePanelReturnKeyWidth,
            deleteKeyWidth: modePanelDeleteKeyWidth,
            onDeleteBackward: onDeleteBackward,
            onAdvanceKeyboard: showsNextKeyboardKey ? onAdvanceKeyboard : nil,
            deleteKeyBackgroundColorOverride: memoryPressureDeleteKeyColor,
            deleteKeyCornerBadgeText: memoryPressureDeleteKeyBadge
        )
        .modifier(KeyboardScrollEdgeEffectHiddenModifier())
        // 枠に収まらないときだけ縮める(定義箇所のコメント参照。3170)
        .modifier(KeyboardPanelFitsProposedHeightModifier())
    }

    var symbolKeyboardView: some View {
        KeyboardRootSymbolKeyboardSectionView(
            selectedSymbolCategory: Bindable(inputState).selectedSymbolCategory,
            basicSymbolOrder: basicSymbolOrder,
            temperatureUnit: temperatureUnit,
            quotationStyles: quotationStyles,
            keyboardRowSpacing: keyboardRowSpacing,
            symbolGridColumns: symbolGridColumns,
            emojiGridSpacing: emojiGridSpacing,
            compactEmojiKeyHeight: compactEmojiKeyHeight,
            mainFlickKeyHeight: mainFlickKeyHeight,
            fourRowAlignedTopContentHeight: fourRowAlignedTopContentHeight,
            fourRowAlignedClusterHeight: fourRowAlignedClusterHeight,
            keyRepeatInitialDelay: keyRepeatInitialDelay,
            keyRepeatInterval: keyRepeatInterval,
            onTextInput: commitEmojiKaomojiSymbolText,
            onSwitchToKana: { switchInputMode(.kana) },
            onSelectModePalette: { _ = selectModePalette($0) },
            paletteColumnCount: modePaletteColumnCount,
            returnKeyWidth: modePanelReturnKeyWidth,
            deleteKeyWidth: modePanelDeleteKeyWidth,
            onDeleteBackward: onDeleteBackward,
            onAdvanceKeyboard: showsNextKeyboardKey ? onAdvanceKeyboard : nil,
            visibleCategoryTabCount: Self.symbolCategoryTabCount(usesPadLayout: usesPadSideBySideLayout)
        )
        .modifier(KeyboardScrollEdgeEffectHiddenModifier())
        // 枠に収まらないときだけ縮める(定義箇所のコメント参照。3170)
        .modifier(KeyboardPanelFitsProposedHeightModifier())
    }

    // 記号のカテゴリーのタブを一度に見せる数。iPhone は 7 つ分の幅で残りは横スクロール、
    // iPad は縦横とも全部を収めてスクロールさせない(4035、ユーザ指定)
    static func symbolCategoryTabCount(usesPadLayout: Bool) -> Int {
        usesPadLayout
            ? SymbolCategory.allCases.count
            : KeyboardRootSymbolKeyboardSectionView.symbolCategoryVisibleTabCount
    }

    func kaomojiSearchPrefixButton(
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(
                    isSelected
                        ? KeyboardThemePalette.keyLabel
                        : KeyboardThemePalette.keyLabelSecondary
                )
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            isSelected
                                ? KeyboardThemePalette.categoryButtonBackgroundSelected
                                : KeyboardThemePalette.categoryButtonBackground
                        )
                )
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(
                            isSelected
                                ? KeyboardThemePalette.keyBorderEmphasis
                                : KeyboardThemePalette.keyBorder,
                            lineWidth: isSelected ? 1.2 : 1
                        )
                )
        }
        .buttonStyle(.plain)
    }

    func kaomojiSearchReadingButton(
        reading: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(reading)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .foregroundStyle(
                    isSelected
                        ? KeyboardThemePalette.keyLabel
                        : KeyboardThemePalette.keyLabelSecondary
                )
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            isSelected
                                ? KeyboardThemePalette.categoryButtonBackgroundSelected
                                : KeyboardThemePalette.categoryButtonBackground
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            isSelected
                                ? KeyboardThemePalette.keyBorderEmphasis
                                : KeyboardThemePalette.keyBorder,
                            lineWidth: isSelected ? 1.2 : 1
                        )
                )
        }
        .buttonStyle(.plain)
    }

    var kaomojiKeyboardView: some View {
        GeometryReader { geometry in
            let categoryRows = kaomojiRows(
                for: geometry.size.width,
                entries: kaomojiPanelState.entries(shortcutEntries: shortcutVocabularyEntries)
            )
            let searchResultRows = kaomojiRows(
                for: geometry.size.width,
                entries: kaomojiPanelState.searchResults
            )

            VStack(spacing: keyboardRowSpacing) {
                Group {
                    if kaomojiPanelState.isSearchCategorySelected {
                        ScrollView(.vertical, showsIndicators: false) {
                        // 読みを全部(816 個)並べても見えている分しか作らないよう、外側も遅延の並びにする
                        LazyVStack(alignment: .leading, spacing: keyboardRowSpacing) {
                            Text("1) 上の文字を選ぶ  2) 読みを選ぶ  3) 下の顔文字をタップ")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(KeyboardThemePalette.keyLabelSecondary)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    kaomojiSearchPrefixButton(
                                        title: "全",
                                        isSelected: kaomojiPanelState.selectedReadingPrefix == nil,
                                        action: { kaomojiPanelState.selectReadingPrefix(nil) }
                                    )

                                    ForEach(KaomojiCatalog.readingIndexHeadings, id: \.self) { heading in
                                        kaomojiSearchPrefixButton(
                                            title: heading,
                                            isSelected: kaomojiPanelState.selectedReadingPrefix == heading,
                                            action: { kaomojiPanelState.selectReadingPrefix(heading) }
                                        )
                                    }
                                }
                            }

                            if let selectedKaomojiReading = kaomojiPanelState.selectedReading,
                                !selectedKaomojiReading.isEmpty {
                                HStack(spacing: 8) {
                                    Text("よみ: \(selectedKaomojiReading)")
                                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                                        .foregroundStyle(KeyboardThemePalette.keyLabelSecondary)

                                    Spacer(minLength: 0)

                                    Button(action: { kaomojiPanelState.clearReading() }) {
                                        Text("読みを選び直す")
                                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                                            .lineLimit(1)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .foregroundStyle(KeyboardThemePalette.keyLabelSecondary)
                                            .background(
                                                Capsule(style: .continuous)
                                                    .fill(KeyboardThemePalette.categoryButtonBackground)
                                            )
                                            .overlay(
                                                Capsule(style: .continuous)
                                                    .stroke(KeyboardThemePalette.keyBorder, lineWidth: 1)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }

                                Rectangle()
                                    .fill(KeyboardThemePalette.thinDivider)
                                    .frame(height: 1)
                                    .padding(.vertical, 4)

                                if searchResultRows.isEmpty {
                                    Text("該当する顔文字がありません")
                                        .font(.system(size: 12, weight: .regular, design: .rounded))
                                        .foregroundStyle(KeyboardThemePalette.keyLabelSecondary)
                                } else {
                                    Text("候補をタップして入力")
                                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                                        .foregroundStyle(KeyboardThemePalette.keyLabelSecondary)

                                    kaomojiRowLayoutsView(
                                        searchResultRows,
                                        availableWidth: geometry.size.width,
                                        sectionID: "kaomoji-search-results"
                                    )
                                }
                            } else {
                                LazyVGrid(columns: kaomojiSearchReadingColumns, spacing: keyboardRowSpacing) {
                                    ForEach(kaomojiPanelState.searchReadings, id: \.self) { reading in
                                        kaomojiSearchReadingButton(
                                            reading: reading,
                                            isSelected: kaomojiPanelState.selectedReading == reading,
                                            action: { kaomojiPanelState.selectReading(reading) }
                                        )
                                    }
                                }

                                if kaomojiPanelState.searchReadings.isEmpty {
                                    Text("該当する読みがありません")
                                        .font(.system(size: 12, weight: .regular, design: .rounded))
                                        .foregroundStyle(KeyboardThemePalette.keyLabelSecondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 2)
                        }
                    } else {
                        // 分類の顔文字一覧は UICollectionView(セル再利用)で描く(3084)。SwiftUI の VStack/HStack だと分類の全顔文字
                        // (百数十個)のビューを一度に実体化し、パネル表示のたび fp +5.6MB(実機)。絵文字パネル(2633)と同型
                        KaomojiGridCollectionView(
                            rows: categoryRows.map { row in
                                KaomojiGridCollectionView.Row(
                                    items: row.items.map { KaomojiGridCollectionView.Item(text: $0, width: min(measuredKaomojiWidth($0), geometry.size.width)) },
                                    spacing: row.spacing
                                )
                            },
                            rowSpacing: keyboardRowSpacing,
                            itemHeight: compactKaomojiKeyHeight,
                            categoryKey: "\(kaomojiPanelState.selectedCategoryID)",
                            onTextInput: commitEmojiKaomojiSymbolText
                        )
                        .padding(.vertical, 2)
                    }
                }
                .frame(height: fourRowAlignedTopContentHeight)

                HStack(spacing: keyboardRowSpacing) {
                    ModePanelLeadingKeys(
                        returnKeyWidth: modePanelReturnKeyWidth,
                        paletteColumnCount: modePaletteColumnCount,
                        height: mainFlickKeyHeight,
                        onReturn: { switchInputMode(.kana) },
                        onSelectCandidate: { _ = selectModePalette($0) },
                        onAdvanceKeyboard: showsNextKeyboardKey ? onAdvanceKeyboard : nil
                    )

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: keyboardRowSpacing) {
                            ForEach(KaomojiPanelState.categories) { category in
                                KaomojiCategoryKeyButton(
                                    icon: category.icon,
                                    accessibilityLabel: category.title,
                                    isSelected: kaomojiPanelState.selectedCategoryID == category.id,
                                    action: { kaomojiPanelState.selectCategory(category) }
                                )
                                .frame(width: kaomojiCategoryButtonWidth)
                                .frame(height: mainFlickKeyHeight)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)

                    deleteActionKey(fixedWidth: modePanelDeleteKeyWidth)
                        .frame(height: mainFlickKeyHeight)
                }
                .frame(height: mainFlickKeyHeight)
            }
            .frame(height: fourRowAlignedClusterHeight, alignment: .top)
        }
        .frame(height: fourRowAlignedClusterHeight, alignment: .top)
        .modifier(KeyboardScrollEdgeEffectHiddenModifier())
        // 枠に収まらないときだけ縮める(定義箇所のコメント参照。3170)
        .modifier(KeyboardPanelFitsProposedHeightModifier())
    }

    var emojiHeaderTitle: String {
        switch emojiInputSubmode {
        case .emoji:
            return selectedEmojiCategory.frenchName
        case .kaomoji:
            return kaomojiPanelState.selectedCategory.title
        case .symbols:
            return selectedSymbolCategory.frenchName
        case .kanjiRadical:
            if let form = radicalPickerState.selectedForm {
                // 数え方が分かれる字形(艹/辶/礻/飠)は総画数の計算基準を添える。部首一覧の並びに
                // 使う画数は設定で変えられるが、総画数(Unihan)はどの設定でも変わらないため、
                // 「総画数は3画で計算」と事実を示す(2502)
                let note = RadicalStrokeChoiceCatalog.totalBasisStrokes(forRadical: form.radical)
                    .map { " (総画数は\($0)画で計算)" } ?? ""
                let displayForm = form.displayForm(choices: radicalStrokeChoices)
                return "\(radicalPickerState.selectedCategory.title) › \(displayForm)(\(form.name))\(note)"
            }
            return "\(radicalPickerState.selectedCategory.title)(\(radicalPickerState.selectedCategory.reading))"
        }
    }
}
