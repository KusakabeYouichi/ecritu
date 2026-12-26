import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 各項目が基準の初期設定(最後に当てた初期設定)から変わっているかの印(3432)。設定の値が変わるたびに描き直すため、
// UserDefaults の変更通知を数えるだけの観測対象を持つ
final class SettingsChangeTracker: ObservableObject {
    static let shared = SettingsChangeTracker()
    @Published private(set) var revision = 0
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.revision += 1
        }
    }
}

// 項目番号(X.9 等)→ その項目が表示・編集する設定キー(3432。ContentView のカード群と照合済み)
enum SettingsCardKeys {
    static let keysByCardID: [String: [String]] = [
        "E.1": [SettingsKeys.directionProfile],
        "E.2": [SettingsKeys.keyRepeatInitialDelay, SettingsKeys.keyRepeatInterval],
        "E.3": [SettingsKeys.idleCommitEnabled, SettingsKeys.idleCommitInterval],
        "E.5": [SettingsKeys.composingTextStyle],
        "T.4": [SettingsKeys.leftModeSwitchNumberKeyRightFlickAction, SettingsKeys.leftModeSwitchLatinKeyRightFlickAction,
                SettingsKeys.leftModeSwitchKanaKeyRightFlickAction,
                SettingsKeys.kanaModeSwitcherTapAction, SettingsKeys.kanaModeSwitcherRightFlickAction,
                SettingsKeys.compactKeyboardSwitchKeyRightFlickAction, SettingsKeys.compactKeyboardSwitchKeyUpFlickAction],
        "T.2": [SettingsKeys.kanaPostModifierEmptyTapAction, SettingsKeys.kanaPostModifierEmptyTapKaomojiCategory,
                SettingsKeys.kanaPostModifierEmptyTapEmojiCategory, SettingsKeys.kanaPostModifierEmptyTapSymbolCategory],
        "T.3": [SettingsKeys.kanaPostModifierFlickDakutenEnabled],
        "C.4": [SettingsKeys.latinLexiconEnglishEnabled, SettingsKeys.latinLexiconFrenchEnabled,
                SettingsKeys.latinLexiconGermanEnabled, SettingsKeys.latinLexiconItalianEnabled],
        "T.5": [SettingsKeys.kanaYaBracketStyle],
        "F.1": [SettingsKeys.numberThousandsSeparator, SettingsKeys.numberGroupFourDigits, SettingsKeys.numberDecimalSeparator,
                SettingsKeys.numberUnitProductSeparator, SettingsKeys.numberLitreSymbol],
        "F.2": [SettingsKeys.degreeSymbol],
        "F.3": [SettingsKeys.quotationStyles],
        "F.4": [SettingsKeys.calendarWeekStart, SettingsKeys.calendarWeekdayLanguage, SettingsKeys.calendarSundayColor,
                SettingsKeys.calendarFridayColor, SettingsKeys.calendarSaturdayColor, SettingsKeys.dateFormatStyle],
        "V.4": [SettingsKeys.kanaFlickGuideDisplayMode, SettingsKeys.latinFlickGuideDisplayMode,
                SettingsKeys.numberFlickGuideDisplayMode, SettingsKeys.modifierFlickGuideDisplayMode],
        "L.1": [SettingsKeys.kanaLayoutMode],
        "L.2": [SettingsKeys.latinLayoutMode],
        "L.3": [SettingsKeys.numberLayoutMode, SettingsKeys.formattedNumberKeypadLayout],
        "L.4": [SettingsKeys.basicSymbolOrder],
        "T.1": [SettingsKeys.kanaModifierPlacement],
        "L.5": [SettingsKeys.landscapeCandidateSide, SettingsKeys.landscapeLatinSuggestionMode],
        "L.6": [SettingsKeys.landscapeNumberPaneSide],
        "V.1": [SettingsKeys.accentPalette],
        "V.2": [SettingsKeys.keyboardBackgroundTheme],
        "V.3": [SettingsKeys.candidateFontStyle],
        "E.4": [SettingsKeys.delimiterAutoCommitCandidate],
        "X.1": [SettingsKeys.kanaKanjiCandidateSourceMode],
        "X.2": [SettingsKeys.historicalKanaCandidatesEnabled],
        "X.3": [SettingsKeys.iterationMarkCandidatesEnabled],
        "X.4": [SettingsKeys.katakanaEmphasisCandidateMode],
        "X.5": [SettingsKeys.mixedScriptCandidateMode],
        "X.6": [SettingsKeys.scriptVariantSuppressKyujitai, SettingsKeys.scriptVariantSuppressItaiji, SettingsKeys.scriptVariantSuppressRyakuji,
                SettingsKeys.scriptVariantSuppressConfusable, SettingsKeys.scriptVariantSuppressLookalike, SettingsKeys.scriptVariantSuppressPersonNameVariant],
        "X.7": [SettingsKeys.compoundReadingSuppressCompoundReading, SettingsKeys.compoundReadingSuppressPhoneticKanji,
                SettingsKeys.compoundReadingSuppressReduplication, SettingsKeys.compoundReadingSuppressOther,
                SettingsKeys.compoundReadingKeepCommon, SettingsKeys.compoundReadingKeepCommon2],
        "X.8": [SettingsKeys.kanaSpellingSuppressAdverb, SettingsKeys.kanaSpellingSuppressConjunction, SettingsKeys.kanaSpellingSuppressAuxiliary,
                SettingsKeys.kanaSpellingSuppressFormalNoun, SettingsKeys.kanaSpellingSuppressDemonstrative, SettingsKeys.kanaSpellingSuppressAdverbKanaFirst],
        "X.9": [SettingsKeys.kanjiRewritePreference, SettingsKeys.kanjiRewriteEverydayException],
        "X.10": [SettingsKeys.lateStandardizedRewritePreference],
        "R.1": [SettingsKeys.radicalStrokeCountStyle],
        "P.1": [SettingsKeys.padPortraitColumnOrder, SettingsKeys.padLandscapeColumnOrder],
        "X.11": [SettingsKeys.kaCounterVariantPreference],
        "X.12": [SettingsKeys.inflectionalKanaVariantPreference],
        // X.13 は め/目 の 3 つのサブ項目(3790。それまで別の項目だった 形状名詞化 を取り込んだ)
        "X.13": [SettingsKeys.ordinalMeKanjiPreferred, SettingsKeys.formalNounMeKanaCandidatesEnabled,
                 SettingsKeys.adjectiveMeKanjiCandidatesEnabled],
        "C.1": [SettingsKeys.emojiCandidateDisplayEnabled, SettingsKeys.kaomojiCandidateDisplayEnabled,
                SettingsKeys.lookalikeSymbolEmojisSuppressed, SettingsKeys.buttonCharacterEmojisSuppressed],
        "C.2": [SettingsKeys.contactCandidateDisplayMode],
        "C.3": [SettingsKeys.userDictionaryCandidateDisplayMode],
        "X.14": [SettingsKeys.numeralStylePreference],
        "X.15": [SettingsKeys.katakanaMiddleDotPreferred]
    ]

    // 見出しの先頭の番号(「X.9 常用漢字による書きかえ」→ X.9)
    // 変更済みの印で比べるキー。T.2 は今の動作のカテゴリーだけを見る。一時的に絵文字・記号へ切り替えて選んだ
    // カテゴリーが、顔文字に戻したあとも隠れて残り、印が消えなかった(3593、ユーザ報告)
    static func keysForModifiedMark(cardID: String, action: KanaPostModifierEmptyTapActionOption) -> [String]? {
        guard cardID == "T.2" else {
            return keysByCardID[cardID]
        }
        let categoryKey: String
        switch action {
        case .kaomoji: categoryKey = SettingsKeys.kanaPostModifierEmptyTapKaomojiCategory
        case .emoji: categoryKey = SettingsKeys.kanaPostModifierEmptyTapEmojiCategory
        case .symbols: categoryKey = SettingsKeys.kanaPostModifierEmptyTapSymbolCategory
        }
        return [SettingsKeys.kanaPostModifierEmptyTapAction, categoryKey]
    }

    static var currentPostModifierEmptyTapAction: KanaPostModifierEmptyTapActionOption {
        ContentView.sharedDefaults?.string(forKey: SettingsKeys.kanaPostModifierEmptyTapAction)
            .flatMap(KanaPostModifierEmptyTapActionOption.init(rawValue:)) ?? .default
    }

    static func cardID(fromTitle title: String) -> String? {
        guard let first = title.split(separator: " ", maxSplits: 1).first,
            keysByCardID[String(first)] != nil else {
            return nil
        }
        return String(first)
    }
}

// 見出しの右に置く「変更済み」の印。基準の初期設定から変わっている項目にだけ、小さく淡く出す(3432、ユーザ指定)
struct SettingsModifiedMark: View {
    let title: String
    @ObservedObject private var tracker = SettingsChangeTracker.shared

    var body: some View {
        let _ = tracker.revision
        if let cardID = SettingsCardKeys.cardID(fromTitle: title),
            let keys = SettingsCardKeys.keysForModifiedMark(
                cardID: cardID,
                action: SettingsCardKeys.currentPostModifierEmptyTapAction
            ),
            ContentView.isModifiedFromBasePreset(keys: keys) {
            // 色は基準の初期設定ごと(戦略的=青/現代的=ピンク/保守的=緑。3740)
            Text("●")
                .font(.system(size: 8))
                .foregroundStyle(ContentView.currentBasePreset.markColor.opacity(0.75))
                .accessibilityLabel("初期設定から変更あり")
        }
    }
}

// 選択肢の説明文(『名前: 説明』)。名前の部分を本文の色にして、説明との区切りを見やすくする(ユーザ指定 3649)
enum SettingsOptionNote {
    static func text(_ note: String) -> Text {
        guard let range = note.range(of: ": ") else {
            return Text(note).foregroundColor(.secondary)
        }
        return Text(String(note[..<range.upperBound])).foregroundColor(.primary)
            + Text(String(note[range.upperBound...])).foregroundColor(.secondary)
    }
}

// 項目の見出し(太字)と変更済みの印(3432)
struct SettingsCardHeadline: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        HStack(alignment: .center, spacing: 5) {
            Text(title)
                .font(.headline)
            SettingsModifiedMark(title: title)
        }
    }
}

// 設定カードの見出し。subtitle(旧タイトルの仏語例など)は小さく薄い字で 2 行目に置く(2817)
struct SettingsCardTitle: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SettingsCardHeadline(title)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

struct SegmentedSettingsCard<Option: Hashable>: View {
    let title: String
    var subtitle: String? = nil
    let pickerTitle: String
    @Binding var selection: Option
    let options: [Option]
    let optionTitle: (Option) -> String
    let footnote: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardTitle(title: title, subtitle: subtitle)

            Picker(pickerTitle, selection: $selection) {
                ForEach(options, id: \.self) { option in
                    Text(optionTitle(option)).tag(option)
                }
            }
            .pickerStyle(.segmented)

            Text(footnote)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

// 脚注をビューで組み立てる版。箇条書きや消し線のように、ひとつの文字列では表せない説明に使う。
enum LatinCandidatePaneArrangementItem: String, CaseIterable, Identifiable {
    case latin
    case candidate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .latin:
            return "ラテン文字"
        case .candidate:
            return "候補"
        }
    }
}

enum NumberPaneArrangementItem: String, CaseIterable, Identifiable {
    case number
    case symbols

    var id: String { rawValue }

    var title: String {
        switch self {
        case .number:
            return "数字"
        case .symbols:
            return "記号"
        }
    }
}

struct PanePairSwapDropDelegate<Item: Equatable>: DropDelegate {
    let targetItem: Item
    let orderedItems: [Item]
    @Binding var draggingItem: Item?
    // 指が今どのチップの上にあるか(枠の強調に使う)。チップの外で指を離すと performDrop が来ないので、
    // dropExited で消えるこちらを見て、離した後に枠が残らないようにする(4031、ユーザ報告)
    @Binding var hoveringItem: Item?
    let onReorder: ([Item]) -> Void

    func dropEntered(info _: DropInfo) {
        hoveringItem = targetItem
        guard let draggingItem,
            draggingItem != targetItem,
            let sourceIndex = orderedItems.firstIndex(of: draggingItem),
            let targetIndex = orderedItems.firstIndex(of: targetItem) else {
            return
        }

        var nextOrder = orderedItems
        nextOrder.swapAt(sourceIndex, targetIndex)
        onReorder(nextOrder)
        self.draggingItem = targetItem
        hoveringItem = targetItem
    }

    func dropExited(info _: DropInfo) {
        if hoveringItem == targetItem {
            hoveringItem = nil
        }
    }

    func performDrop(info _: DropInfo) -> Bool {
        draggingItem = nil
        hoveringItem = nil
        return true
    }
}

struct DraggablePanePairRow<Item: Identifiable & Equatable>: View where Item.ID == String {
    let items: [Item]
    let title: (Item) -> String
    let onReorder: ([Item]) -> Void

    @State private var draggingItem: Item?
    @State private var hoveringItem: Item?

    // 運んでいるチップで、指がどれかのチップの上にあるときだけ枠を強調する
    private func isHighlighted(_ item: Item) -> Bool {
        draggingItem == item && hoveringItem != nil
    }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(items) { item in
                HStack(spacing: 7) {
                    Image(systemName: "line.3.horizontal")
                        .rotationEffect(.degrees(90))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Text(title(item))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 11)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AppTheme.controlBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            isHighlighted(item)
                                ? Color.accentColor.opacity(0.55)
                                : AppTheme.subtleBorder,
                            lineWidth: isHighlighted(item) ? 1.4 : 1
                        )
                )
                .onDrag {
                    // 枠の強調は dropEntered(指がチップに入った)で始める。長押しして動かさずに離すとドラッグが始まらず、
                    // 消す知らせ(dropExited/performDrop)が来ないので、ここでは強調の印を立てない(4032、ユーザ報告)
                    draggingItem = item
                    hoveringItem = nil
                    return NSItemProvider(object: NSString(string: item.id))
                }
                .onDrop(
                    of: [UTType.text],
                    delegate: PanePairSwapDropDelegate(
                        targetItem: item,
                        orderedItems: items,
                        draggingItem: $draggingItem,
                        hoveringItem: $hoveringItem,
                        onReorder: onReorder
                    )
                )
            }
        }
    }
}

// P.1 の 5 つのチップ。指の下のチップの位置へ、運んでいるチップを移す(PadColumnOrder.moving)。
// DraggablePanePairRow(2 つの入れ替え)は 3 つ以上だと通り過ぎたチップが次々に入れ替わるので使わない
struct PadColumnOrderMoveDropDelegate: DropDelegate {
    let targetItem: PadColumnOrder.Element
    let order: PadColumnOrder
    @Binding var draggingItem: PadColumnOrder.Element?
    // 指が今どのチップの上にあるか(枠の強調に使う。PanePairSwapDropDelegate と同じ)
    @Binding var hoveringItem: PadColumnOrder.Element?
    let onReorder: (PadColumnOrder) -> Void

    func dropEntered(info _: DropInfo) {
        hoveringItem = targetItem
        guard let draggingItem, draggingItem != targetItem else {
            return
        }
        let nextOrder = order.moving(draggingItem, onto: targetItem)
        if nextOrder != order {
            onReorder(nextOrder)
        }
    }

    func dropUpdated(info _: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func dropExited(info _: DropInfo) {
        if hoveringItem == targetItem {
            hoveringItem = nil
        }
    }

    func performDrop(info _: DropInfo) -> Bool {
        draggingItem = nil
        hoveringItem = nil
        return true
    }
}

struct DraggablePadColumnOrderRow: View {
    let order: PadColumnOrder
    let onReorder: (PadColumnOrder) -> Void

    @State private var draggingItem: PadColumnOrder.Element?
    @State private var hoveringItem: PadColumnOrder.Element?

    // 運んでいるチップで、指がどれかのチップの上にあるときだけ枠を強調する
    private func isHighlighted(_ item: PadColumnOrder.Element) -> Bool {
        draggingItem == item && hoveringItem != nil
    }

    var body: some View {
        // 狭い幅(Split View の 1/3 など)では、つまみのアイコンを省いて字だけにする。
        // それでも入らなければ字を縮める(カードからはみ出さない)
        ViewThatFits(in: .horizontal) {
            chips(showsHandle: true)
            chips(showsHandle: false)
        }
    }

    private func chips(showsHandle: Bool) -> some View {
        HStack(spacing: showsHandle ? 10 : 6) {
            ForEach(order.elements) { item in
                HStack(spacing: 7) {
                    if showsHandle {
                        Image(systemName: "line.3.horizontal")
                            .rotationEffect(.degrees(90))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .padding(.horizontal, showsHandle ? 10 : 4)
                // 5 つとも同じ幅にする(minWidth 0 で HStack が均等に割る)。幅が違うと、移したあとも広いチップが
                // 指の下に残って dropEntered が続けて起き、行ったり来たりする
                .frame(minWidth: 0, maxWidth: .infinity, alignment: showsHandle ? .leading : .center)
                .padding(.vertical, 11)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AppTheme.controlBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            isHighlighted(item)
                                ? Color.accentColor.opacity(0.55)
                                : AppTheme.subtleBorder,
                            lineWidth: isHighlighted(item) ? 1.4 : 1
                        )
                )
                .onDrag {
                    // 枠の強調は dropEntered(指がチップに入った)で始める。長押しして動かさずに離すとドラッグが始まらず、
                    // 消す知らせ(dropExited/performDrop)が来ないので、ここでは強調の印を立てない(4032、ユーザ報告)
                    draggingItem = item
                    hoveringItem = nil
                    return NSItemProvider(object: NSString(string: item.id))
                }
                .onDrop(
                    of: [UTType.text],
                    delegate: PadColumnOrderMoveDropDelegate(
                        targetItem: item,
                        order: order,
                        draggingItem: $draggingItem,
                        hoveringItem: $hoveringItem,
                        onReorder: onReorder
                    )
                )
                .accessibilityLabel(item.title)
            }
        }
    }
}

struct ScrollIndexBadgeView: View {
    let title: String
    let isVisible: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Spacer(minLength: 8)

            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(minWidth: 26, minHeight: 20)
                .background(
                    Capsule(style: .continuous)
                        .fill(AppTheme.indexBadgeBackground)
                )
                .opacity(isVisible ? 1 : 0)
                .animation(.easeOut(duration: 0.28), value: isVisible)
        }
    }
}

func applyScrollIndexIndicatorState(
    title: String,
    isVisible: Bool,
    scrollIndexTitle: Binding<String>,
    isScrollIndexVisible: Binding<Bool>
) {
    DispatchQueue.main.async {
        if !title.isEmpty, scrollIndexTitle.wrappedValue != title {
            scrollIndexTitle.wrappedValue = title
        }

        if isScrollIndexVisible.wrappedValue != isVisible {
            withAnimation(.easeOut(duration: 0.28)) {
                isScrollIndexVisible.wrappedValue = isVisible
            }
        }
    }
}

// 索引の表示を 2 つの Binding へ渡す閉包。辞書の 4 つのカードで同じ閉包を書いていたのを 1 つに(3829)
func scrollIndexIndicatorStateHandler(
    scrollIndexTitle: Binding<String>,
    isScrollIndexVisible: Binding<Bool>
) -> (String, Bool) -> Void {
    { title, isVisible in
        applyScrollIndexIndicatorState(
            title: title,
            isVisible: isVisible,
            scrollIndexTitle: scrollIndexTitle,
            isScrollIndexVisible: isScrollIndexVisible
        )
    }
}

struct DictionaryRegistrationHeaderView: View {
    let title: String
    let count: Int
    let isRegistrationVisible: Bool
    let showAccessibilityLabel: String
    let hideAccessibilityLabel: String
    let onToggleRegistration: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.headline)

            Text("\(count)件")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            Button(action: onToggleRegistration) {
                Image(systemName: isRegistrationVisible ? "xmark" : "plus")
                    .font(.headline.weight(.bold))
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(
                                isRegistrationVisible
                                    ? Color.red.opacity(0.16)
                                    : Color.accentColor.opacity(0.14)
                            )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                isRegistrationVisible
                    ? hideAccessibilityLabel
                    : showAccessibilityLabel
            )
        }
    }
}

struct DictionaryInputField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        TextField(placeholder, text: $text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.controlBackground)
            )
            .frame(maxWidth: .infinity)
    }
}

struct DictionaryRegistrationActionRow: View {
    let isEditing: Bool
    let canSubmit: Bool
    let onSubmit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(isEditing ? "保存" : "登録") {
                onSubmit()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .font(.footnote.weight(.semibold))
            .disabled(!canSubmit)

            if isEditing {
                Button("キャンセル") {
                    onCancel()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .font(.subheadline)
            }
        }
    }
}

struct DictionaryRegistrationForm<Fields: View>: View {
    let title: String
    let isEditing: Bool
    let canSubmit: Bool
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let fields: Fields

    init(
        title: String,
        isEditing: Bool,
        canSubmit: Bool,
        onSubmit: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        @ViewBuilder fields: () -> Fields
    ) {
        self.title = title
        self.isEditing = isEditing
        self.canSubmit = canSubmit
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        self.fields = fields()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 8) {
                fields

                DictionaryRegistrationActionRow(
                    isEditing: isEditing,
                    canSubmit: canSubmit,
                    onSubmit: onSubmit,
                    onCancel: onCancel
                )
            }
        }
    }
}

// 青地に白の Loading 表示。起動直後の RootLoadingView と ContentView の loadingToastLabel の写しを 1 つに(3829)
struct LoadingCapsule: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(.white)

            Text(message)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.accentColor, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }
}

// 横並びの選択肢の札(角丸 8、選択中は accent 0.18 の塗りと枠)。E.5 と V.3 の写しを 1 つに(3829)。
// ボタン側の色・押せなさ・読み上げ名は呼ぶ側で付ける
struct ChipOptionLabel: View {
    let title: String
    let isSelected: Bool

    var body: some View {
        Text(title)
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1)
            )
    }
}
