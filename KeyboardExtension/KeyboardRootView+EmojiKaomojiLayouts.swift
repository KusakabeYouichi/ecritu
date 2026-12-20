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

    // 顔文字の検索(4166、ユーザ指定)。左に かな 3×3+わ(後置の 小゛゜ と削除だけ。句読点・空白・カタカナ・変換・面の切り替えは無し)、
    // 右に打った読みで前方一致した読みの縦の一覧。読みをタップすると右がその読みの顔文字に替わり、打ち足すと読みの一覧に戻る
    // 入力欄にフォーカスがあるときだけ左に かな のキーを出し、外れたら(読みを選んだ・全部消した)右側を幅いっぱいにする(4175、ユーザ指定)
    @ViewBuilder
    func kaomojiSearchView(totalWidth: CGFloat) -> some View {
        if kaomojiPanelState.isSearchFieldFocused {
            let padWidth = floor((totalWidth - keyboardRowSpacing) * 0.5)
            let listWidth = max(0, totalWidth - keyboardRowSpacing - padWidth)
            HStack(alignment: .top, spacing: keyboardRowSpacing) {
                kaomojiSearchKanaPad
                    .frame(width: padWidth)
                kaomojiSearchListPane(width: listWidth, readingColumns: 1)
                    .frame(width: listWidth)
            }
        } else {
            kaomojiSearchListPane(width: totalWidth, readingColumns: 3)
                .frame(width: totalWidth)
        }
    }

    // 読みの入力欄。大きめの字で打った読みを出す。タップするとフォーカスが戻り、かな のキーと読みの一覧になる
    // 候補欄のタイトル(Recherche)の右に右寄せで置く(4176、ユーザ指定)。フォーカスがあるときは点滅する縦棒の擬似カーソルを出す。
    // 何も打っていないときの『よみ』は薄い透かし
    func kaomojiSearchField(height: CGFloat = 32) -> some View {
        readingSearchField(
            query: kaomojiPanelState.searchQuery,
            isFocused: kaomojiPanelState.isSearchFieldFocused,
            height: height,
            onTap: { kaomojiPanelState.focusSearchField() }
        )
    }

    // 読みの入力欄の見た目(顔文字の検索と単漢字入力の読みの絞り込みで共通。4185)
    func readingSearchField(query: String, isFocused: Bool, height: CGFloat, onTap: @escaping () -> Void) -> some View {
        // 字の大きさは 20(横画面の低い候補欄では高さに合わせて縮める)
        let textSize = min(20, max(13, height - 10))
        return Button(action: onTap) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KeyboardThemePalette.keyLabelSecondary.opacity(0.6))
                HStack(spacing: 1) {
                    if query.isEmpty {
                        if isFocused {
                            KaomojiSearchCaret(height: textSize)
                        }
                        Text("よみ")
                            .font(.system(size: textSize, weight: .semibold, design: .rounded))
                            .foregroundStyle(KeyboardThemePalette.keyLabelSecondary.opacity(0.3))
                    } else {
                        Text(query)
                            .font(.system(size: textSize, weight: .semibold, design: .rounded))
                            .foregroundStyle(KeyboardThemePalette.keyLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        if isFocused {
                            KaomojiSearchCaret(height: textSize)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(KeyboardThemePalette.categoryButtonBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isFocused ? KeyboardThemePalette.keyBorderEmphasis : KeyboardThemePalette.keyBorder,
                            lineWidth: isFocused ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(query.isEmpty ? "読みの入力欄" : "読みの入力欄 \(query)")
    }

    // 検索のかなのキー。かな配列の 3×3+わ と同じフリック(方向の設定に従う)で、ひらがなと ー 以外の出力(括弧・ゐ・〜)は外す
    var kaomojiSearchKanaRows: [[FlickKanaSet]] {
        let rows = FlickKanaLayout.rows(for: .none, layoutMode: .threeByThreePlusWa, profile: directionProfile, yaBracket: kanaYaBracketMode)
            .map { row in row.map { $0.remapped(for: directionProfile) } }
        let wa = FlickKanaLayout.waSet(for: .none, profile: directionProfile)
        func kept(_ text: String) -> String {
            KaomojiPanelState.isAllowedSearchKana(text) ? text : ""
        }
        func sanitized(_ kana: FlickKanaSet) -> FlickKanaSet {
            FlickKanaSet(
                label: kana.label,
                center: kept(kana.center),
                up: kept(kana.up),
                right: kept(kana.right),
                down: kept(kana.down),
                left: kept(kana.left),
                usesProfileDependentGuideOrder: kana.usesProfileDependentGuideOrder
            )
        }
        return rows.map { $0.map(sanitized) } + [[sanitized(wa)]]
    }

    var kaomojiSearchKanaPad: some View {
        searchKanaPad(
            onAppend: { kaomojiPanelState.appendSearchKana($0) },
            onPostModifier: { kaomojiPanelState.applySearchPostModifier() },
            onDelete: { kaomojiPanelState.deleteSearchCharacter() },
            onClear: { kaomojiPanelState.clearSearchQuery() }
        )
    }

    // 読みを打つ かな のキー(3×3+わ のサブセット)。顔文字の検索と単漢字入力の読みの絞り込みで共通(4185)
    func searchKanaPad(
        onAppend: @escaping (String) -> Void,
        onPostModifier: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onClear: @escaping () -> Void
    ) -> some View {
        let rows = kaomojiSearchKanaRows
        let rowHeight = floor((fourRowAlignedTopContentHeight - keyboardRowSpacing * 3) / 4)
        return VStack(spacing: keyboardRowSpacing) {
            ForEach(0..<3, id: \.self) { rowIndex in
                HStack(spacing: keyboardRowSpacing) {
                    ForEach(rows[rowIndex]) { kana in
                        searchKanaKey(kana, onCommit: onAppend)
                    }
                }
                .frame(height: rowHeight)
            }
            HStack(spacing: keyboardRowSpacing) {
                ActionKeyButton(
                    title: "小゛゜",
                    accessibilityLabel: "濁点・半濁点・小書き",
                    fontSize: 15,
                    action: onPostModifier
                )
                searchKanaKey(rows[3][0], onCommit: onAppend)
                ActionKeyButton(
                    title: "",
                    systemImageName: "delete.left",
                    accessibilityLabel: "1字消す(長押しで全部消す)",
                    fontSize: 18,
                    onLongPress: onClear,
                    action: onDelete
                )
            }
            .frame(height: rowHeight)
        }
    }

    func searchKanaKey(_ kana: FlickKanaSet, onCommit: @escaping (String) -> Void) -> some View {
        FlickKeyView(
            kana: kana,
            onCommit: onCommit,
            mainLabelFontSize: 22,
            flickGuideDisplayModeOverride: currentFlickGuideDisplayMode,
            showsDirectionalHints: currentFlickGuideDisplayMode == .fourDirections
        )
        .frame(maxWidth: .infinity)
    }

    // 右側(フォーカスが外れているときは幅いっぱい)。読みを選んでいなければ前方一致した読みの一覧、
    // 選んでいればその読みの顔文字。読みの一覧は かな のキーと並ぶときは 1 列、幅いっぱいのときは 3 列
    func kaomojiSearchListPane(width: CGFloat, readingColumns: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // 選んだ読みの顔文字は、分類の一覧と同じ使い回しの一覧(UICollectionView。3084)で描く。SwiftUI の並びで一度に全部作ると、
            // 数の多い読み(きらきら は約 420 個)で実機のメモリの上限を超え、キーボードごと終了させられた(クラッシュレポートは残らない。
            // えがお/ねこ は落ちない。4170 は別のスクロールに分けただけで直らなかった。4174、ユーザ報告)
            if let reading = kaomojiPanelState.selectedReading, !reading.isEmpty {
                let rows = kaomojiRows(for: width, entries: kaomojiPanelState.searchResults)
                if rows.isEmpty {
                    Text("該当する顔文字がありません")
                        .font(.system(size: 12, weight: .regular, design: .rounded))
                        .foregroundStyle(KeyboardThemePalette.keyLabelSecondary)
                    Spacer(minLength: 0)
                } else {
                    KaomojiGridCollectionView(
                        rows: rows.map { row in
                            KaomojiGridCollectionView.Row(
                                items: row.items.map { KaomojiGridCollectionView.Item(text: $0, width: min(measuredKaomojiWidth($0), width)) },
                                spacing: row.spacing
                            )
                        },
                        rowSpacing: keyboardRowSpacing,
                        itemHeight: compactKaomojiKeyHeight,
                        categoryKey: "search-\(reading)",
                        onTextInput: commitEmojiKaomojiSymbolText
                    )
                }
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    // 読みを全部(816 個)並べても見えている分しか作らないよう、遅延の並びにする
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: keyboardRowSpacing), count: max(1, readingColumns)),
                        spacing: keyboardRowSpacing
                    ) {
                        ForEach(kaomojiPanelState.searchReadings, id: \.self) { reading in
                            kaomojiSearchReadingButton(
                                reading: reading,
                                isSelected: false,
                                action: { kaomojiPanelState.selectReading(reading) }
                            )
                        }
                        if kaomojiPanelState.searchReadings.isEmpty {
                            Text("該当する読みがありません")
                                .font(.system(size: 12, weight: .regular, design: .rounded))
                                .foregroundStyle(KeyboardThemePalette.keyLabelSecondary)
                        }
                    }
                }
                .id("kaomoji-search-readings")
            }
        }
        .padding(.vertical, 2)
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
            VStack(spacing: keyboardRowSpacing) {
                Group {
                    if kaomojiPanelState.isSearchCategorySelected {
                        // 左に かな 3×3+わ(読みの入力)、右に絞り込んだ読みの一覧。読みをタップすると右がその読みの顔文字に替わる(4166、ユーザ指定)
                        kaomojiSearchView(totalWidth: geometry.size.width)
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

                    // 顔文字の検索で かな のキーが出ている間は、削除は かな のキーの ⌫ が受けるので、右端の削除キーを隠して
                    // カテゴリーの列を広げる(4177、ユーザ指定)
                    if !(kaomojiPanelState.isSearchCategorySelected && kaomojiPanelState.isSearchFieldFocused) {
                        deleteActionKey(fixedWidth: modePanelDeleteKeyWidth)
                            .frame(height: mainFlickKeyHeight)
                    }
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
                return "\(radicalHeaderScopeTitle) › \(displayForm)(\(form.name))\(note)"
            }
            // 読みを打って分類を問わず探しているときは 全部(N字)(4185)
            if radicalPickerState.isReadingActive, radicalPickerState.isReadingScopeAllCategories {
                return "全部(\(radicalPickerState.readingMatches.count)字)"
            }
            return "\(radicalPickerState.selectedCategory.title)(\(radicalPickerState.selectedCategory.reading))"
        }
    }
}

extension KeyboardRootView {
    // 単漢字入力の見出しの分類の部分。読みで分類を問わず探しているときは 全部(4185)
    var radicalHeaderScopeTitle: String {
        radicalPickerState.isReadingActive && radicalPickerState.isReadingScopeAllCategories
            ? "全部"
            : radicalPickerState.selectedCategory.title
    }
}

// 顔文字の検索の入力欄の擬似カーソル(4176、ユーザ指定)。フォーカスがあるときだけ出し、0.5 秒ごとに点滅する
struct KaomojiSearchCaret: View {
    var height: CGFloat = 20
    @State private var isVisible = true

    var body: some View {
        Rectangle()
            .fill(Color.accentColor)
            .frame(width: 2, height: height)
            .opacity(isVisible ? 1 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true)) {
                    isVisible = false
                }
            }
            .accessibilityHidden(true)
    }
}
