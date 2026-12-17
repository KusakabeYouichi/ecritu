import Foundation
import SwiftUI
import UIKit

// 設定 F.3 guillemets(3975、ユーザ指定)。地域ごとの引用符の組をチェックボックスで選び、選んだ地域だけを
// 記号パネルの[括弧と引用符]に国名つきの行で並べる(同じ字が複数の地域に出てもよい)。数字 clavier の『"』『'』の長押しにも効く。
// 永続値は raw value のカンマ区切り。キーが無いときはすべて(戦略的初期設定と同じ。3976)、空文字は「どれも選ばない」
enum QuotationStyle: String, CaseIterable, Equatable {
    case france
    case switzerland
    case germany
    case germanyBooks
    case poland
    case sweden
    case swedenBooks
    case britishAmerican

    static let sharedDefaultsKey = "quotationStyles"
    static let defaultSelection: [QuotationStyle] = allCases

    var label: String {
        switch self {
        case .france: return "フランス"
        case .switzerland: return "スイス"
        case .germany: return "ドイツ"
        case .germanyBooks: return "ドイツ(書籍)"
        case .poland: return "ポーランド"
        case .sweden: return "スウェーデン"
        case .swedenBooks: return "スウェーデン(書籍)"
        case .britishAmerican: return "英国/米国"
        }
    }

    // 二重の組(開き・閉じ)
    var doublePair: [String] {
        switch self {
        case .france, .switzerland: return ["«", "»"]
        case .germany: return ["\u{201E}", "\u{201C}"]
        case .germanyBooks: return ["»", "«"]
        case .poland: return ["\u{201E}", "\u{201D}"]
        case .sweden: return ["\u{201D}", "\u{201D}"]
        case .swedenBooks: return ["»", "»"]
        case .britishAmerican: return ["\u{201C}", "\u{201D}"]
        }
    }

    // 一重の組(開き・閉じ)。フランスは一重を使わない
    var singlePair: [String] {
        switch self {
        case .france: return []
        case .switzerland: return ["‹", "›"]
        case .germany: return ["\u{201A}", "\u{2018}"]
        case .germanyBooks: return ["›", "‹"]
        case .poland: return ["\u{201A}", "\u{2019}"]
        case .sweden: return ["\u{2019}", "\u{2019}"]
        case .swedenBooks: return ["›", "›"]
        case .britishAmerican: return ["\u{2018}", "\u{2019}"]
        }
    }

    // 引用の中の引用に、二重・一重とは別の組を使う地域だけ(3977、ユーザ指定)。どちらも二重の字
    // フランス « » の内側に “ ”、ポーランド „ ” の内側に « »
    var innerPair: [String] {
        switch self {
        case .france: return ["\u{201C}", "\u{201D}"]
        case .poland: return ["«", "»"]
        default: return []
        }
    }

    // 記号パネルのキー。ショートカットの括弧と同じく、開きと閉じを両方打ってカーソルを間へ戻す(開き‸閉じ。3976、ユーザ指定)。
    // 二重・一重・内側の順で、無い組は空文字。フランスの « » は内側に細い空白(U+202F)も入れ、カーソルは空白どうしの間(3977、ユーザ指定)
    var pairKeySlots: [String] {
        let marker = String(ShortcutCursorMarker.marker)
        let doubleKey = self == .france
            ? doublePair.joined(separator: "\u{202F}" + marker + "\u{202F}")
            : doublePair.joined(separator: marker)
        return [doubleKey, singlePair.joined(separator: marker), innerPair.joined(separator: marker)]
    }

    var pairKeys: [String] {
        pairKeySlots.filter { !$0.isEmpty }
    }

    // 並びは allCases の順にそろえる(選んだ順ではない)
    static func selection(rawValue: String?) -> [QuotationStyle] {
        guard let rawValue else { return defaultSelection }
        let chosen = Set(rawValue.split(separator: ",").compactMap { QuotationStyle(rawValue: String($0)) })
        return allCases.filter { chosen.contains($0) }
    }

    // clavier の長押し: 選んだ地域の字を重ねずに並べる。『'』にはアポストロフィーの ’ をいつも残す
    static func doubleQuoteCandidates(_ styles: [QuotationStyle]) -> [String] {
        uniqued(styles.flatMap { $0.doublePair + $0.innerPair })
    }

    static func singleQuoteCandidates(_ styles: [QuotationStyle]) -> [String] {
        uniqued(styles.flatMap(\.singlePair) + ["\u{2019}"])
    }

    private static func uniqued(_ symbols: [String]) -> [String] {
        var seen = Set<String>()
        return symbols.filter { seen.insert($0).inserted }
    }
}

// 候補バー系の状態(未確定文字列/変換候補/選択位置/ラテン文字サジェスト)。毎打鍵で変わるのは
// ここだけなので、rootView 差し替えではなく publish で更新して SwiftUI に差分再評価させる。
final class KeyboardCandidateBarModel: ObservableObject {
    @Published var composingText: String = ""
    // tokushima(3211): 候補欄に出す未確定(下線付き)。他の方式では空
    @Published var internalCompositionPreviewText: String = ""
    @Published var conversionCandidates: [String] = []
    @Published var selectedConversionCandidateIndex: Int? = nil
    @Published var latinSuggestionQuery: String = ""
    @Published var latinSuggestions: [String] = []
    // 後置修飾ボタン(濁点/小書き/顔文字)の状態。直前文脈で毎打鍵変わるため、rootView 差し替え
    // ではなく publish で渡す(2686)。以前は RenderConfiguration 経由だったので「か/は/つ」等を
    // 打つたびに候補バー除外判定をすり抜けて全キーを作り直していた
    @Published var kanaPostModifierButtonState: KanaPostModifierButtonState = .kaomoji
    // メモリ切迫の可視化(でばぐ用途。後で取り除く可能性あり)。かな削除キーの背景色に反映:
    // 1回目=黄 / 2回目以降=橙+回数(えんじ=sqlite アンロードは 2769 で撤去)。
    @Published var memoryWarningCountForDebugDisplay: Int = 0
    @Published var memoryWarningBurstCountForDebugDisplay: Int = 0
    // このセッションの footprint 最大値(MB、切り上げ)。赤くなる描画異常の調査用: 画面を撮るのは現象の後なので
    // 現在値では「そのとき切迫していたか」が分からない。警告(62MB 手前)より下の帯もこれなら見える(2918)
    @Published var memoryFootprintPeakMBForDebugDisplay: Int = 0
    // プロセス生涯の footprint 最大値。セッション側は表示のたびに 0 に戻るので、
    // 「いつか 45 を超えた」記録はこちらにしか残らない(ユーザ指定 2924)
    @Published var memoryFootprintProcessPeakMBForDebugDisplay: Int = 0
    // footprint の今の値(でばぐ表示のみ。3298)
    @Published var memoryFootprintCurrentMBForDebugDisplay: Int = 0
    // 削除キーに数値を出すか(アプリのスイッチ。初期設定はオフ。色は常に出す。3334)
    @Published var showsMemoryBadgeForDebugDisplay: Bool = false
}

enum KeyboardThemePalette {
    static let keyLabel = Color(uiColor: .label)
    static let keyLabelSecondary = Color(uiColor: .secondaryLabel)

    static let keyBackground = Color(uiColor: .secondarySystemBackground).opacity(0.92)
    static let keyBackgroundDisabled = Color(uiColor: .tertiarySystemFill).opacity(0.92)
    static let keyBorder = Color(uiColor: .separator).opacity(0.42)
    static let keyBorderEmphasis = Color(uiColor: .separator).opacity(0.62)
    static let keyStrokeOnAccent = Color.white.opacity(0.32)

    static let categoryButtonBackground = Color(uiColor: .tertiarySystemBackground).opacity(0.9)
    static let categoryButtonBackgroundSelected = Color(uiColor: .secondarySystemBackground)

    static let candidateHeaderChipBackground = Color(uiColor: .secondarySystemBackground).opacity(0.82)
    static let candidateHeaderSubtleBackground = Color(uiColor: .secondarySystemBackground).opacity(0.68)
    static let candidateHeaderPlaceholderBackground = Color(uiColor: .tertiarySystemFill).opacity(0.9)
    static let candidateHeaderBorder = Color(uiColor: .separator).opacity(0.38)

    static let longPressPanelText = Color(uiColor: .label)
    static let longPressPanelCellBackground = Color(uiColor: .tertiarySystemBackground)
    static let longPressPanelCellHighlight = Color(
        uiColor: UIColor { trait in
            if trait.userInterfaceStyle == .dark {
                return UIColor(red: 0.24, green: 0.33, blue: 0.49, alpha: 1.0)
            }

            return UIColor(red: 0.84, green: 0.89, blue: 1.0, alpha: 1.0)
        }
    )
    static let longPressPanelBackground = Color(uiColor: .secondarySystemBackground)
    static let longPressPanelBorder = Color(uiColor: .separator).opacity(0.45)
    static let longPressPanelShadow = Color.black.opacity(0.18)

    static let pressFeedbackCircle = Color(
        uiColor: UIColor { trait in
            if trait.userInterfaceStyle == .dark {
                return UIColor.white.withAlphaComponent(0.18)
            }

            return UIColor.black.withAlphaComponent(0.15)
        }
    )
    static let pressFeedbackRounded = Color(
        uiColor: UIColor { trait in
            if trait.userInterfaceStyle == .dark {
                return UIColor.white.withAlphaComponent(0.14)
            }

            return UIColor.black.withAlphaComponent(0.12)
        }
    )
    static let pressFeedbackRoundedBorder = Color(
        uiColor: UIColor { trait in
            if trait.userInterfaceStyle == .dark {
                return UIColor.white.withAlphaComponent(0.2)
            }

            return UIColor.black.withAlphaComponent(0.16)
        }
    )
    static let thinDivider = Color(uiColor: .separator).opacity(0.5)
    // トラックパッド中の『箱入りあひる』の盤の線(c10)。キーの文字の色を薄くしたもの
    static let trackpadBoardLine = Color(
        uiColor: UIColor { trait in
            UIColor.label.resolvedColor(with: trait)
                .withAlphaComponent(trait.userInterfaceStyle == .dark ? 0.24 : 0.18)
        }
    )
}

// 面の中身を、与えられた高さに収める(3170)。横画面では ホストが枠を広げてくれず
// (3156-3162 の実測)、記号・絵文字・顔文字・部首・書式化の中身が枠より高くて上下が
// 切れていた。中身は自然な高さで組んでから、入りきらないときだけ縮める。
// 縮尺はレイアウトの大きさを変えないので、測った自然な高さが揺れ戻ることはない
private struct KeyboardPanelNaturalHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct KeyboardPanelFitsProposedHeightModifier: ViewModifier {
    @State private var naturalHeight: CGFloat = 0

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let available = proxy.size.height
            let scale = (available > 0 && naturalHeight > available + 0.5)
                ? available / naturalHeight
                : 1
            content
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { inner in
                        Color.clear.preference(
                            key: KeyboardPanelNaturalHeightKey.self,
                            value: inner.size.height
                        )
                    }
                )
                .scaleEffect(scale, anchor: .top)
                .frame(width: proxy.size.width, height: available, alignment: .top)
        }
        .onPreferenceChange(KeyboardPanelNaturalHeightKey.self) { value in
            if abs(value - naturalHeight) > 0.5 {
                naturalHeight = value
            }
        }
    }
}

// スクロールの縁に出る効果(Liquid Glass のぼかし。上の縁から下へ弱まる)を切る(3106)。
// API は iOS 26 からだが、描かれ始めるのは実測で 27(iPhone 15 は 26.6 では出ず 27 で出た。
// テスターの iPhone 15 Pro/27 は候補バーの中身が上 6 割ほどぼやけた ─ 画像 IMG_0235)。
// 当てる先は面ごと ─ 根にまとめて被せると候補欄の上の余白まで消える(3122 で入れて 3140 で撤回)。
struct KeyboardScrollEdgeEffectHiddenModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .all)
        } else {
            content
        }
    }
}

// 広い横画面(iPhone Duo の内画面)の候補欄の寸法と列分け(3570)。普通の iPhone の横画面・iPad では使わない。
// 候補欄とキー側(面切替の列+キー塊)を半分ずつにし、項目が 7 つ以上なら 2 列で縦に進めて並べる(ユーザ指定)
enum WideLandscapeCandidateLayout {
    // この数以上で 2 列にする。6 以下は従来どおり 1 列
    static let minimumCountForTwoColumns = 7

    // 行ごとの [左列, 右列] の index。左列を上から下へ埋めてから右列へ進む(r = ceil(n/2))。
    // 1 列のときは 1 要素の行。右列が足りない最終行は nil
    static func arrange(count: Int) -> [[Int?]] {
        guard count > 0 else {
            return []
        }
        guard count >= minimumCountForTwoColumns else {
            return (0..<count).map { [$0] }
        }
        let rowCount = (count + 1) / 2
        return (0..<rowCount).map { row in
            let right = row + rowCount
            return [row, right < count ? right : nil]
        }
    }

    // index 番目の項目が載る行(選択送りの scrollTo 先。2605)
    static func rowIndex(forItemAt index: Int, count: Int) -> Int {
        guard count >= minimumCountForTwoColumns else {
            return index
        }
        return index % ((count + 1) / 2)
    }

    // 候補欄の幅。使える幅から左右の外側余白と候補欄の隣の間隔 1 つを引いた残りの半分(残り半分がキー側)
    static func sidebarWidth(containerWidth: CGFloat, horizontalPadding: CGFloat, spacing: CGFloat) -> CGFloat {
        max(0, (containerWidth - horizontalPadding * 2 - spacing) / 2)
    }

    // 判定(唯一の旗): 横向きの iPhone なのに本来の縦サイズクラスが .regular(=内画面が広い)。
    // 面の縦サイズクラスを .compact に上書きする条件(syncHostVerticalSizeClassOverride)と同じ式
    static func isWideLandscapePhone(
        isPhone: Bool,
        isLandscape: Bool,
        verticalSizeClass: UIUserInterfaceSizeClass
    ) -> Bool {
        isPhone && isLandscape && verticalSizeClass == .regular
    }
}

// 記号の一覧は、長押しの吹き出しが最上段で見切れないようクリップを外している(iOS17+)。
// ただし外すと下側も描かれるため、枠が詰まる横画面では中身が下段バーに重なって見えていた
// (ユーザー報告の画像 3190)。上だけ広げた覆いにして、下は枠で切る
private struct SymbolScrollClipDisabledModifier: ViewModifier {
    // 吹き出しが上へ出る余地(吹き出しの高さぶん)
    static let bubbleAllowance: CGFloat = 56

    func body(content: Content) -> some View {
        // 対応は iOS 17 以降(3682)なので #available の分岐は不要
        content
            .scrollClipDisabled()
            .mask(
                Rectangle()
                    .padding(.top, -Self.bubbleAllowance)
                    .ignoresSafeArea()
            )
    }
}

extension KeyboardRootView {
    // 宣言順=カテゴリボタンの表示順(顔→食べ物→動物→行動→オブジェクト→乗り物→国旗→シンボル)。
    // rawValue は設定(kanaPostModifierEmptyTapEmojiCategoryID)に永続化されているため、
    // 並べ替えても歴史的な値を明示指定して互換を維持する。
    enum EmojiCategory: Int, CaseIterable, Identifiable {
        case people = 0
        case food = 2
        case animals = 1
        case activities = 3
        case objects = 5
        case travel = 4
        case flags = 7
        case symbols = 6

        var id: Int { rawValue }

        var icon: String {
            switch self {
            case .people: return "😀"
            case .animals: return "🦆"
            case .food: return "🍷"
            case .activities: return "🏀"
            case .travel: return "🚗"
            case .objects: return "💡"
            case .symbols: return "❤️"
            case .flags: return "🇫🇷"
            }
        }

        var frenchName: String {
            switch self {
            case .people: return "Personnes"
            case .animals: return "Animaux et nature"
            case .food: return "Nourriture et boissons"
            case .activities: return "Activités"
            case .travel: return "Voyages et lieux"
            case .objects: return "Objets"
            case .symbols: return "Symboles"
            case .flags: return "Drapeaux"
            }
        }

        var emojis: [String] {
            switch self {
            case .people:
                return AppleEmojiCatalog.people
            case .animals:
                return AppleEmojiCatalog.nature
            case .food:
                return AppleEmojiCatalog.foodAndDrink
            case .activities:
                return AppleEmojiCatalog.activity
            case .travel:
                return AppleEmojiCatalog.travelAndPlaces
            case .objects:
                return AppleEmojiCatalog.objects
            case .symbols:
                return AppleEmojiCatalog.symbols
            case .flags:
                return AppleEmojiCatalog.flags
            }
        }

        // サブグループ(区切り線で仕切る)。単一セクションのカテゴリは区切り線なし。
        // 国旗は動的分割(国→領土→その他)のため emojiScrollContent 側で特別扱い。
        var sections: [[String]] {
            switch self {
            case .people:
                return AppleEmojiCatalog.peopleSections
            case .animals:
                return AppleEmojiCatalog.natureSections
            case .food:
                return AppleEmojiCatalog.foodAndDrinkSections
            case .activities:
                return AppleEmojiCatalog.activitySections
            case .travel:
                return AppleEmojiCatalog.travelAndPlacesSections
            case .objects, .symbols, .flags:
                return [emojis]
            }
        }
    }

    enum BasicSymbolOrder: String {
        case ascii
        case ebcdic
        case ansi
    }

    enum SymbolCategory: Int, CaseIterable, Identifiable {
        case basic
        case brackets
        case currency
        case units
        case math
        case arrows
        // 音楽記号(3779)は 丸付文字 の前に並べるが、rawValue は設定(切替時に開くカテゴリー)に保存されるので
        // 既存の値をずらさず末尾の 7 を使う。並びは宣言順(allCases)
        case music = 7
        // 電気(4035、ユーザ指定)は 音楽記号 の次。rawValue は同じ理由で 8
        case electric = 8
        case enclosed = 6

        var id: Int { rawValue }

        func icon(temperatureUnit: TemperatureUnitPreference) -> String {
            switch self {
            case .basic: return "!?"
            case .brackets: return "『』"
            case .currency: return "€"
            case .units: return temperatureUnit.primarySymbol
            case .math: return "∑"
            case .arrows: return "↗"
            case .music: return "♪"
            // 異体字セレクター 15 で絵文字でなく文字として出す(ほかのタブと同じ単色に)
            case .electric: return "⚡\u{FE0E}"
            case .enclosed: return "⓪"
            }
        }

        var frenchName: String {
            switch self {
            case .basic: return "Symboles de base"
            case .brackets: return "Parenthèses et guillemets"
            case .currency: return "Monnaies"
            case .units: return "Unités"
            case .math: return "Mathématiques"
            case .arrows: return "Flèches"
            case .music: return "Symboles musicaux"
            case .electric: return "Électricité"
            case .enclosed: return "Caractères entourés"
            }
        }

        var tintColor: Color {
            switch self {
            case .basic:
                return Color(red: 0.16, green: 0.40, blue: 0.86)
            case .brackets:
                return Color(red: 0.08, green: 0.60, blue: 0.48)
            case .currency:
                return Color(red: 0.10, green: 0.66, blue: 0.32)
            case .units:
                return Color(red: 0.92, green: 0.50, blue: 0.14)
            case .math:
                return Color(red: 0.77, green: 0.30, blue: 0.23)
            case .arrows:
                return Color(red: 0.48, green: 0.36, blue: 0.87)
            case .music:
                return Color(red: 0.72, green: 0.52, blue: 0.08)
            case .electric:
                return Color(red: 0.05, green: 0.55, blue: 0.78)
            case .enclosed:
                return Color(red: 0.88, green: 0.26, blue: 0.57)
            }
        }

        func symbols(
            basicOrder: BasicSymbolOrder,
            temperatureUnit: TemperatureUnitPreference,
            quotationStyles: [QuotationStyle] = QuotationStyle.defaultSelection
        ) -> [String] {
            switch self {
            case .basic:
                let baseSymbols: [String]
                switch basicOrder {
                case .ascii:
                    baseSymbols = Self.basicSymbolsASCII
                case .ebcdic:
                    baseSymbols = Self.basicSymbolsEBCDIC
                case .ansi:
                    baseSymbols = Self.basicSymbolsANSI
                }
                return Self.basicSymbolsCommon + Self.basicSymbolsExtras + baseSymbols + Self.basicSymbolsFromNumberClavier
            case .brackets:
                return Self.bracketSymbols + quotationStyles.flatMap(\.pairKeys)
            case .currency:
                return Self.currencySymbols + Self.bitcoinSymbols + Self.cryptoAlternativeSymbols
            case .units:
                return Self.unitSymbols(for: temperatureUnit) + Self.numeroSymbols
            case .math:
                return Self.mathSymbols
            case .arrows:
                return Self.arrowSymbols
            case .music:
                return Self.musicNoteSymbols + Self.musicAccidentalSymbols + Self.musicStaffSymbols
            case .electric:
                return Self.electricSections.flatMap { $0 }
            case .enclosed:
                return Self.enclosedSymbols
            }
        }

        // ASCII punctuation in code point order.
        private static let basicSymbolsASCII: [String] = [
            "!", "\"", "#", "$", "%", "&", "'", "(", ")", "*", "+", ",", "-", ".", "/",
            ":", ";", "<", "=", ">", "?", "@", "[", "\\", "]", "^", "_", "`", "{", "|", "}", "~"
        ]

        private static let basicSymbolsEBCDIC: [String] = [
            ".", "<", "(", "+", "|", "&", "!", "$", "*", ")", ";", "-", "/", ",", "%", "_",
            ">", "?", "`", ":", "#", "@", "'", "=", "\"", "~", "^", "[", "]", "{", "}", "\\"
        ]

        private static let basicSymbolsANSI: [String] = [
            "!", "@", "#", "$", "%", "^", "&", "*",
            "(", ")", "-", "_", "=", "+", "[", "]",
            "{", "}", ";", ":", "'", "\"", ",", ".",
            "<", ">", "/", "?", "\\", "|", "`", "~"
        ]

        // どの並び(ASCII/EBCDIC/ANSI)でも共通で出す記号。りんごマーク・⌘・中黒・〃々〆〒(3726、ユーザ指定)・矢印・和文括弧。
        // basic カテゴリーの先頭セクションに置く(ユーザー指定 2600: 共通記号 → 図形 →
        // ASCII/JIS の順。使用頻度の高いものを手前に)。
        static let basicSymbolsCommon: [String] = [
            "", "⌘", "☻", "・", "〃", "々", "〆", "〒", "←", "↑", "→", "↓", "「", "」", "『", "』"
        ]

        // basicカテゴリーの2番目のセクションに置く図形記号(16個)。
        static let basicSymbolsExtras: [String] = [
            "○", "●", "△", "▲", "▽", "▼", "□", "■",
            "◇", "◆", "☆", "★", "◎", "×", "※", "✓"
        ]

        // basic カテゴリーの末尾(区切り線の後ろ)。数字 clavier の長押しで出せて、ほかのカテゴリーに無かった記号(3971、ユーザ指定)。
        // 同じく clavier にしか無かった … と 〜(U+301C)は、かな入力で出せるので入れない。括る記号の „ は括弧のカテゴリーへ(3972)
        static let basicSymbolsFromNumberClavier: [String] = ["–", "—", "•", "§", "¡", "¿"]

        // 括弧と和文の引用符。欧文の引用符はこの後ろに、設定 F.3 で選んだ地域ごとの行で並べる(QuotationStyle。3975、ユーザ指定)
        static let bracketSymbols: [String] = [
            "(", ")", "[", "]", "{", "}", "<", ">",
            "『", "』", "「", "」", "【", "】", "〔", "〕", "〈", "〉", "《", "》",
            "〝", "〟"
        ]

        private static let currencySymbols: [String] = [
            "€", "$", "¢", "£", "¥", "₩", "₹", "₽", "₺", "฿", "₫", "₴", "₦", "₱", "₡", "₲", "₵", "₭", "₸", "₮", "₰", "₪", "₾", "﷼"
        ]

        // 通貨カテゴリー末尾に区切り線を挟んで配置する暗号資産記号。
        static let bitcoinSymbols: [String] = ["₿"]

        // 専用記号を持たない暗号資産の代替表記。
        static let cryptoAlternativeSymbols: [String] = [
            "Ξ", "⟠", "Ł", "Ð", "₳", "₮", "✕"
        ]

        // 長押し中に吹き出し表示する通貨コード(ISO-4217)。¢・₰はISOコードを持たないため割り当てない。
        static let currencyISOCodes: [String: String] = [
            "€": "EUR", "$": "USD", "£": "GBP", "¥": "JPY", "₩": "KRW",
            "₹": "INR", "₽": "RUB", "₺": "TRY", "฿": "THB", "₫": "VND",
            "₴": "UAH", "₦": "NGN", "₱": "PHP", "₡": "CRC", "₲": "PYG",
            "₵": "GHS", "₭": "LAK", "₸": "KZT", "₮": "MNT", "₪": "ILS",
            "₾": "GEL", "﷼": "SAR"
        ]

        // 長押し中に吹き出し表示する暗号資産のティッカーシンボル。
        static let cryptoTickerSymbols: [String: String] = [
            "₿": "BTC", "Ξ": "ETH", "⟠": "ETH", "Ł": "LTC",
            "Ð": "DOGE", "₳": "ADA", "₮": "USDT", "✕": "XRP"
        ]

        // 補助単位(ISO通貨コードを持たない)。吹き出しは別色・コードでなく名称を表示する。
        static let currencySubunitLabels: [String: String] = [
            "¢": "cent", "₰": "Pfennig"
        ]

        // 単位カテゴリーの末尾に区切り線を挟んで置くヌメロ記号(№ / Nº / N°。ユーザ指定 3623)
        static let numeroSymbols: [String] = ["\u{2116}", "N\u{00BA}", "N\u{00B0}"]

        private static let unitSymbolsTail: [String] = [
            "°", "′", "″", "%", "‰", "μ", "Ω", "ℓ", "㎜", "㎝", "㎞", "㎡", "㎢", "㎥", "㎎", "㎏", "㏄", "㎖", "㎗", "㎐", "㎑", "㎒", "㎓"
        ]

        private static func unitSymbols(for temperatureUnit: TemperatureUnitPreference) -> [String] {
            switch temperatureUnit {
            case .celsius:
                return ["℃", "℉"] + unitSymbolsTail
            case .fahrenheit:
                return ["℉", "℃"] + unitSymbolsTail
            }
        }

        private static let mathSymbols: [String] = [
            "+", "-", "±", "×", "÷", "=", "≠", "≈", "≡", "<", ">", "≤", "≥", "¬", "∧", "∨", "⊻",
            "∀", "∃", "∞", "√", "∛", "∜", "∑", "∏", "∫", "∬", "∮", "∂", "∇",
            "∈", "∉", "∋", "∌", "∩", "∪", "⊂", "⊃", "⊆", "⊇", "⊄", "⊅", "∝", "∴", "∵", "⊥", "∠"
        ]

        private static let arrowSymbols: [String] = [
            "←", "↑", "→", "↓", "↔", "↕", "↖", "↗", "↘", "↙",
            "⇐", "⇑", "⇒", "⇓", "⇔", "⇕", "↩", "↪",
            "➔", "➜", "➝", "➞", "➟", "➠"
        ]

        // 音楽記号(3779)。音符 → 変化記号 → 譜表の記号 の 3 グループ。最初の 2 グループ(U+2669〜266F)は
        // ほぼどのフォントにもあり、♪♭♯ は JIS X 0208 にもある。譜表の記号(Musical Symbols ブロック U+1D100〜)は
        // iOS では出るが、和文フォントには無いことが多く、送り先の環境によっては □ になる
        static let musicNoteSymbols: [String] = ["♩", "♪", "♫", "♬"]
        static let musicAccidentalSymbols: [String] = ["♭", "♮", "♯"]
        static let musicStaffSymbols: [String] = ["\u{1D11E}", "\u{1D122}", "\u{1D12A}", "\u{1D12B}"]

        // 電気の記号(4035、ユーザ指定)。電流・回路 → 電源・スイッチ → 単位・その他 の 3 グループ。
        // Ω は単位カテゴリーのギリシャ文字(U+03A9)と別のオーム記号(U+2126)、µ も U+03BC と別のマイクロ記号(U+00B5)。
        // 最後の 3 つと ⚡ は絵文字として出る
        static let electricSections: [[String]] = [
            ["\u{2393}", "\u{23E4}", "\u{23E6}", "\u{223F}", "\u{23DA}", "\u{23DB}", "\u{23E7}", "\u{2301}", "\u{23E8}"],
            ["\u{23FB}", "\u{23FC}", "\u{23FD}", "\u{2B58}", "\u{23FE}"],
            ["\u{26A1}", "\u{2126}", "\u{2127}", "\u{00B5}", "\u{1F50C}", "\u{1F50B}", "\u{1FAAB}"],
        ]

        private static let enclosedSymbols: [String] = [
            "©", "®", "⓪", "①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩", "⑪", "⑫", "⑬", "⑭", "⑮", "⑯", "⑰", "⑱", "⑲", "⑳",
            "㉑", "㉒", "㉓", "㉔", "㉕", "㉖", "㉗", "㉘", "㉙", "㉚",
            "Ⓐ", "Ⓑ", "Ⓒ", "Ⓓ", "Ⓔ", "Ⓕ", "Ⓖ", "Ⓗ", "Ⓘ", "Ⓙ", "Ⓚ", "Ⓛ", "Ⓜ", "Ⓝ", "Ⓞ", "Ⓟ", "Ⓠ", "Ⓡ", "Ⓢ", "Ⓣ", "Ⓤ", "Ⓥ", "Ⓦ", "Ⓧ", "Ⓨ", "Ⓩ",
            "ⓐ", "ⓑ", "ⓒ", "ⓓ", "ⓔ", "ⓕ", "ⓖ", "ⓗ", "ⓘ", "ⓙ", "ⓚ", "ⓛ", "ⓜ", "ⓝ", "ⓞ", "ⓟ", "ⓠ", "ⓡ", "ⓢ", "ⓣ", "ⓤ", "ⓥ", "ⓦ", "ⓧ", "ⓨ", "ⓩ"
        ]
    }

    // 面を切り替えるキーに割り当てられる行き先(設定 T.4)。値はコンテナーアプリの KanaModeSwitcherActionOption と同じ。
    // 単漢字・書式化は 3618 で追加(左端列の右フリックに割り当てられるようにした)
    enum KanaModeSwitcherAction: String, CaseIterable {
        case emoji
        case kaomoji
        case symbols
        case kanjiRadical
        case formattedNumber

        // キーに出す字(面選択のパレットのアイコンと同じ字。LongPressVerticalCandidatePanel.iconByLabel)
        var keyLabel: String {
            switch self {
            case .emoji:
                return "☺︎"
            case .kaomoji:
                return "^_^"
            case .symbols:
                return "⌘"
            case .kanjiRadical:
                return "熙"
            case .formattedNumber:
                return "1,000"
            }
        }

        // キーに出ている字から逆引きする(押している間の字の大きさを決めるとき)
        init?(keyLabel: String) {
            guard let action = Self.allCases.first(where: { $0.keyLabel == keyLabel }) else {
                return nil
            }
            self = action
        }
    }

    enum LandscapeCandidateSide: String {
        case left
        case right
    }

    enum LandscapeLatinSuggestionMode: String {
        case sidebar
        case off
    }

    enum AccentPalette: String {
        case tuile
        case emeraude

        var color: Color {
            switch self {
            case .tuile:
                return Color(red: 136.0 / 255.0, green: 63.0 / 255.0, blue: 53.0 / 255.0)
            case .emeraude:
                return Color(red: 0.06, green: 0.73, blue: 0.56)
            }
        }
    }

    enum KeyboardBackgroundTheme: String {
        case bleu
        case sakura
        case chartreuse

        func gradientStops(for colorScheme: ColorScheme) -> [Gradient.Stop] {
            switch self {
            case .bleu:
                if colorScheme == .dark {
                    return [
                        .init(color: Color(red: 0.12, green: 0.14, blue: 0.18), location: 0.0),
                        .init(color: Color(red: 0.12, green: 0.21, blue: 0.30), location: 0.34),
                        .init(color: Color(red: 0.10, green: 0.17, blue: 0.25), location: 1.0)
                    ]
                }

                return [
                    .init(color: Color(red: 0.89, green: 0.90, blue: 0.92), location: 0.0),
                    .init(color: Color(red: 0.8, green: 0.86, blue: 0.95), location: 0.34),
                    .init(color: Color(red: 0.9, green: 0.95, blue: 1.0), location: 1.0)
                ]
            case .sakura:
                if colorScheme == .dark {
                    return [
                        .init(color: Color(red: 0.13, green: 0.13, blue: 0.16), location: 0.0),
                        .init(color: Color(red: 0.24, green: 0.18, blue: 0.23), location: 0.34),
                        .init(color: Color(red: 0.18, green: 0.14, blue: 0.20), location: 1.0)
                    ]
                }

                return [
                    .init(color: Color(red: 0.89, green: 0.90, blue: 0.92), location: 0.0),
                    .init(color: Color(red: 0.95, green: 0.84, blue: 0.88), location: 0.34),
                    .init(color: Color(red: 1.0, green: 0.94, blue: 0.96), location: 1.0)
                ]
            case .chartreuse:
                if colorScheme == .dark {
                    return [
                        .init(color: Color(red: 0.13, green: 0.14, blue: 0.13), location: 0.0),
                        .init(color: Color(red: 0.19, green: 0.23, blue: 0.13), location: 0.34),
                        .init(color: Color(red: 0.15, green: 0.18, blue: 0.12), location: 1.0)
                    ]
                }

                return [
                    .init(color: Color(red: 0.89, green: 0.90, blue: 0.91), location: 0.0),
                    .init(color: Color(red: 0.83, green: 0.92, blue: 0.66), location: 0.34),
                    .init(color: Color(red: 0.95, green: 0.98, blue: 0.88), location: 1.0)
                ]
            }
        }
    }

    struct KaomojiRowLayout {
        let items: [String]
        let spacing: CGFloat
    }
}

    struct KeyboardRootEmojiKeyboardSectionView: View {
        @Binding var selectedEmojiCategory: KeyboardRootView.EmojiCategory
        // 一覧から外す絵文字(C.1 の抑制。4135)
        var suppressedEmojis: Set<String> = []
        let keyboardRowSpacing: CGFloat
        let emojiGridColumns: [GridItem]
        let emojiGridSpacing: CGFloat
        let compactEmojiKeyHeight: CGFloat
        let mainFlickKeyHeight: CGFloat
        let fourRowAlignedTopContentHeight: CGFloat
        let fourRowAlignedClusterHeight: CGFloat
        let keyRepeatInitialDelay: TimeInterval
        let keyRepeatInterval: TimeInterval
        let onTextInput: (String) -> Void
        let onSwitchToKana: () -> Void
        // あい の長押しで出す面選択のパレット(3124)
        let onSelectModePalette: (String) -> Void
        // 横画面は 2 列に折る(3171)
        var paletteColumnCount: Int = 1
        // 下段バーの端のキー幅(3189)
        var returnKeyWidth: CGFloat = 56
        var deleteKeyWidth: CGFloat = 56
        let onDeleteBackward: () -> Void
        // 地球儀キーが要る機種(ホームボタン機)だけ非 nil。あい の右に 🌐 を置く(4.4.1。2785)
        var onAdvanceKeyboard: (() -> Void)? = nil
        // 圧迫可視化(削除キーの色/回数)。かなレイアウトの⌫と同じ状態を絵文字パネルでも見せる(2673)
        var deleteKeyBackgroundColorOverride: Color? = nil
        var deleteKeyCornerBadgeText: String? = nil

        var body: some View {
            VStack(spacing: keyboardRowSpacing) {
                // UIKit のセル再利用グリッド(2668)。SwiftUI の LazyVGrid+Text は生成したセルを
                // 閉じるまで保持し、描画済み絵文字1個ごとに 48KB の CGImage がシステムの
                // NSCache に溜まって退出でも消えなかった(601枚=27.3MB 実測)。
                EmojiGridCollectionView(
                    sections: emojiGridSections,
                    columnCount: emojiGridColumns.count,
                    itemSpacing: emojiGridSpacing,
                    itemHeight: compactEmojiKeyHeight,
                    dividerBlockHeight: 5 + keyboardRowSpacing,
                    longPressLabels: emojiLongPressLabels,
                    categoryKey: selectedEmojiCategory.rawValue,
                    onTextInput: onTextInput
                )
                .frame(height: fourRowAlignedTopContentHeight)

                HStack(spacing: keyboardRowSpacing) {
                    ModePanelLeadingKeys(
                        returnKeyWidth: returnKeyWidth,
                        paletteColumnCount: paletteColumnCount,
                        height: mainFlickKeyHeight,
                        onReturn: onSwitchToKana,
                        onSelectCandidate: onSelectModePalette,
                        onAdvanceKeyboard: onAdvanceKeyboard
                    )

                    ForEach(KeyboardRootView.EmojiCategory.allCases, id: \.self) { category in
                        EmojiCategoryKeyButton(
                            icon: category.icon,
                            isSelected: selectedEmojiCategory == category,
                            action: { selectedEmojiCategory = category }
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: mainFlickKeyHeight)
                    }

                    ActionKeyButton.panelDeleteKey(
                        fixedWidth: deleteKeyWidth,
                        repeatInitialDelay: keyRepeatInitialDelay,
                        repeatInterval: keyRepeatInterval,
                        backgroundColorOverride: deleteKeyBackgroundColorOverride,
                        cornerBadgeText: deleteKeyCornerBadgeText,
                        action: onDeleteBackward
                    )
                    .frame(height: mainFlickKeyHeight)
                }
                .frame(height: mainFlickKeyHeight)
            }
            .frame(height: fourRowAlignedClusterHeight, alignment: .top)
        }

        // 複数セクションのカテゴリー(顔/食べ物/動物/行動/乗り物)は、サブグループの間に
        // 区切り線を挟む。国旗は動的分割(国→領土→その他)のため特別扱い。
        private var emojiGridSections: [EmojiGridCollectionView.Section] {
            let unfiltered = unfilteredEmojiGridSections
            guard !suppressedEmojis.isEmpty else {
                return unfiltered
            }
            return unfiltered.map { section in
                EmojiGridCollectionView.Section(
                    emojis: section.emojis.filter { !suppressedEmojis.contains($0) },
                    showsDividerBefore: section.showsDividerBefore
                )
            }
        }

        private var unfilteredEmojiGridSections: [EmojiGridCollectionView.Section] {
            let sections = selectedEmojiCategory.sections
            if selectedEmojiCategory != .flags, sections.count > 1 {
                return sections.enumerated().map { index, section in
                    EmojiGridCollectionView.Section(emojis: section, showsDividerBefore: index > 0)
                }
            } else if selectedEmojiCategory == .flags {
                let territorySet = AppleEmojiCatalog.flagOverseasTerritories
                let nonCountrySet = Set(AppleEmojiCatalog.flagNonCountryNames.keys)
                let all = selectedEmojiCategory.emojis
                // {普通の国 → 海外領土・属領 → その他の旗} の順に区切り線で分ける。
                let countryFlags = all.filter { !territorySet.contains($0) && !nonCountrySet.contains($0) }
                let territoryFlags = all.filter { territorySet.contains($0) }
                let otherFlags = all.filter { nonCountrySet.contains($0) }
                var result = [EmojiGridCollectionView.Section(emojis: countryFlags, showsDividerBefore: false)]
                if !territoryFlags.isEmpty {
                    result.append(EmojiGridCollectionView.Section(emojis: territoryFlags, showsDividerBefore: true))
                }
                if !otherFlags.isEmpty {
                    result.append(EmojiGridCollectionView.Section(emojis: otherFlags, showsDividerBefore: true))
                }
                return result
            } else {
                return [EmojiGridCollectionView.Section(emojis: selectedEmojiCategory.emojis, showsDividerBefore: false)]
            }
        }

        // 国旗の押下吹き出し(国名。領土・その他は青系)
        private var emojiLongPressLabels: [String: (text: String, kind: SymbolInspectBubbleKind)] {
            guard selectedEmojiCategory == .flags else {
                return [:]
            }
            var labels: [String: (text: String, kind: SymbolInspectBubbleKind)] = [:]
            for emoji in selectedEmojiCategory.emojis {
                if let name = AppleEmojiCatalog.flagOfficialNames[emoji] {
                    labels[emoji] = (name, .standard)
                } else if let name = AppleEmojiCatalog.flagNonCountryNames[emoji] {
                    labels[emoji] = (name, .alternate)
                }
            }
            return labels
        }
    }

    struct KeyboardRootSymbolKeyboardSectionView: View {
        @Binding var selectedSymbolCategory: KeyboardRootView.SymbolCategory
        let basicSymbolOrder: KeyboardRootView.BasicSymbolOrder
        let temperatureUnit: TemperatureUnitPreference
        // 設定 F.3 で選んだ地域の引用符(3975)
        var quotationStyles = QuotationStyle.defaultSelection
        let keyboardRowSpacing: CGFloat
        let symbolGridColumns: [GridItem]
        let emojiGridSpacing: CGFloat
        let compactEmojiKeyHeight: CGFloat
        let mainFlickKeyHeight: CGFloat
        let fourRowAlignedTopContentHeight: CGFloat
        let fourRowAlignedClusterHeight: CGFloat
        let keyRepeatInitialDelay: TimeInterval
        let keyRepeatInterval: TimeInterval
        let onTextInput: (String) -> Void
        let onSwitchToKana: () -> Void
        // あい の長押しで出す面選択のパレット(3124)
        let onSelectModePalette: (String) -> Void
        // 横画面は 2 列に折る(3171)
        var paletteColumnCount: Int = 1
        // 下段バーの端のキー幅(3189)
        var returnKeyWidth: CGFloat = 56
        var deleteKeyWidth: CGFloat = 56
        let onDeleteBackward: () -> Void
        var onAdvanceKeyboard: (() -> Void)? = nil

        var body: some View {
            VStack(spacing: keyboardRowSpacing) {
                ScrollView(.vertical, showsIndicators: false) {
                    symbolCategoryContentView
                        .padding(.vertical, 2)
                        // 長押しの説明の吹き出しは、ここで全部のキーより手前に描く(3978)
                        .symbolInspectBubbleHost()
                }
                .frame(height: fourRowAlignedTopContentHeight)
                // 通貨記号の長押し吹き出しが最上段で見切れないようクリップを解除(iOS17+)。
                .modifier(SymbolScrollClipDisabledModifier())

                HStack(spacing: keyboardRowSpacing) {
                    ModePanelLeadingKeys(
                        returnKeyWidth: returnKeyWidth,
                        paletteColumnCount: paletteColumnCount,
                        height: mainFlickKeyHeight,
                        onReturn: onSwitchToKana,
                        onSelectCandidate: onSelectModePalette,
                        onAdvanceKeyboard: onAdvanceKeyboard
                    )

                    symbolCategoryTabs
                        .frame(maxWidth: .infinity)
                        .frame(height: mainFlickKeyHeight)

                    ActionKeyButton.panelDeleteKey(
                        fixedWidth: deleteKeyWidth,
                        repeatInitialDelay: keyRepeatInitialDelay,
                        repeatInterval: keyRepeatInterval,
                        action: onDeleteBackward
                    )
                    .frame(height: mainFlickKeyHeight)
                }
                .frame(height: mainFlickKeyHeight)
            }
            .frame(height: fourRowAlignedClusterHeight, alignment: .top)
        }

        // カテゴリーのタブ(3779)。タブの幅は 7 つで割っていたときのまま変えず、音楽記号を足して増えた分は
        // 横スクロールで出す。末尾の 電気(4035)と 丸付文字 はスクロールしないと見えない(ユーザ指定)。選んだカテゴリーが
        // 見えていなければ(切替時に 丸付文字 を開く設定など)見える所まで動かす
        static let symbolCategoryVisibleTabCount = 7

        // 一度に見せるタブの数。iPad は全部を 1 画面に収めてスクロールさせない(4035、ユーザ指定)
        var visibleCategoryTabCount: Int = Self.symbolCategoryVisibleTabCount

        private var symbolCategoryTabs: some View {
            GeometryReader { proxy in
                let visibleCount = CGFloat(max(1, visibleCategoryTabCount))
                let tabWidth = max(0, (proxy.size.width - keyboardRowSpacing * (visibleCount - 1)) / visibleCount)
                ScrollViewReader { scroller in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: keyboardRowSpacing) {
                            ForEach(KeyboardRootView.SymbolCategory.allCases, id: \.self) { category in
                                SymbolCategoryKeyButton(
                                    icon: category.icon(temperatureUnit: temperatureUnit),
                                    tintColor: category.tintColor,
                                    isSelected: selectedSymbolCategory == category,
                                    accessibilityLabel: category.frenchName,
                                    action: { selectedSymbolCategory = category }
                                )
                                .frame(width: tabWidth, height: mainFlickKeyHeight)
                                .id(category)
                            }
                        }
                    }
                    .onAppear {
                        scroller.scrollTo(selectedSymbolCategory)
                    }
                    .onChange(of: selectedSymbolCategory) { _, category in
                        withAnimation(.easeOut(duration: 0.2)) {
                            scroller.scrollTo(category)
                        }
                    }
                }
            }
        }

        @ViewBuilder
        private var symbolCategoryContentView: some View {
            let symbols = selectedSymbolCategory.symbols(
                basicOrder: basicSymbolOrder,
                temperatureUnit: temperatureUnit,
                quotationStyles: quotationStyles
            )

            switch selectedSymbolCategory {
            case .basic:
                // 並びは 共通記号 → 図形 → ASCII/JIS → 数字 clavier から(3971)。件数から素直に切る(末尾からの
                // 逆算とマジックナンバーをやめた)。
                let commonCount = KeyboardRootView.SymbolCategory.basicSymbolsCommon.count
                let extrasCount = KeyboardRootView.SymbolCategory.basicSymbolsExtras.count
                let clavierCount = KeyboardRootView.SymbolCategory.basicSymbolsFromNumberClavier.count
                let commonEnd = min(symbols.count, commonCount)
                let extrasEnd = min(symbols.count, commonCount + extrasCount)
                let punctuationEnd = max(extrasEnd, symbols.count - clavierCount)
                let commonSymbols = Array(symbols.prefix(commonEnd))
                let shapeSymbols = Array(symbols[commonEnd..<extrasEnd])
                let punctuationSymbols = Array(symbols[extrasEnd..<punctuationEnd])
                let clavierSymbols = Array(symbols.dropFirst(punctuationEnd))
                symbolGridSections([commonSymbols, shapeSymbols, punctuationSymbols, clavierSymbols])

            case .currency:
                let cryptoCount = KeyboardRootView.SymbolCategory.cryptoAlternativeSymbols.count
                let bitcoinCount = KeyboardRootView.SymbolCategory.bitcoinSymbols.count
                let cryptoStart = max(0, symbols.count - cryptoCount)
                let bitcoinStart = max(0, cryptoStart - bitcoinCount)
                let fiatSymbols = Array(symbols.prefix(bitcoinStart))
                let bitcoinSymbols = Array(symbols[bitcoinStart..<cryptoStart])
                let cryptoSymbols = Array(symbols.suffix(cryptoCount))
                let isoCodes = KeyboardRootView.SymbolCategory.currencyISOCodes
                let subunits = KeyboardRootView.SymbolCategory.currencySubunitLabels
                let fiatLabels = isoCodes.merging(subunits) { current, _ in current }
                let tickers = KeyboardRootView.SymbolCategory.cryptoTickerSymbols
                symbolGridSectionsLabeled([
                    (fiatSymbols, fiatLabels),
                    (bitcoinSymbols, tickers),
                    (cryptoSymbols, tickers)
                ])

            case .brackets:
                // 括弧の後ろに、設定 F.3 で選んだ地域の引用符を 1 地域 1 行で国名つきに並べる(3975、ユーザ指定)
                LazyVStack(alignment: .leading, spacing: keyboardRowSpacing) {
                    symbolGridSection(KeyboardRootView.SymbolCategory.bracketSymbols)
                    ForEach(quotationStyles, id: \.self) { style in
                        quotationStyleRow(style)
                    }
                }

            case .units:
                let numeroCount = KeyboardRootView.SymbolCategory.numeroSymbols.count
                let numeroStart = max(0, symbols.count - numeroCount)
                symbolGridSections([Array(symbols.prefix(numeroStart)), Array(symbols.suffix(numeroCount))])

            case .music:
                let noteCount = KeyboardRootView.SymbolCategory.musicNoteSymbols.count
                let accidentalCount = KeyboardRootView.SymbolCategory.musicAccidentalSymbols.count
                let accidentalEnd = min(symbols.count, noteCount + accidentalCount)
                LazyVStack(alignment: .leading, spacing: keyboardRowSpacing) {
                    symbolGridSections([
                        Array(symbols.prefix(noteCount)),
                        Array(symbols[min(symbols.count, noteCount)..<accidentalEnd])
                    ])
                    symbolSectionDivider
                    // 譜表の記号は送り先のフォントに無いことがある旨を、区切り線の下・記号の前に書き添える(ユーザ指定 3779)
                    Text("以下の記号は、フォントによっては表示されません(□ などになります)。")
                        .font(.system(size: 11))
                        .foregroundStyle(KeyboardThemePalette.keyLabel.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                    symbolGridSection(Array(symbols.dropFirst(accidentalEnd)))
                }

            case .electric:
                symbolGridSections(KeyboardRootView.SymbolCategory.electricSections)

            case .enclosed:
                let numberStart = symbols.firstIndex(of: "⓪")
                let upperStart = symbols.firstIndex(of: "Ⓐ")
                let lowerStart = symbols.firstIndex(of: "ⓐ")

                if let numberStart,
                    let upperStart,
                    let lowerStart,
                    numberStart < upperStart,
                    upperStart < lowerStart {
                    let markSymbols = Array(symbols[..<numberStart])
                    let numberSymbols = Array(symbols[numberStart..<upperStart])
                    let upperSymbols = Array(symbols[upperStart..<lowerStart])
                    let lowerSymbols = Array(symbols[lowerStart...])
                    symbolGridSections([markSymbols, numberSymbols, upperSymbols, lowerSymbols])
                } else {
                    symbolGridSection(symbols)
                }

            default:
                symbolGridSection(symbols)
            }
        }

        @ViewBuilder
        private func symbolGridSections(_ sections: [[String]]) -> some View {
            LazyVStack(alignment: .leading, spacing: keyboardRowSpacing) {
                ForEach(Array(sections.enumerated()), id: \.offset) { index, sectionSymbols in
                    symbolGridSection(sectionSymbols)

                    if index + 1 < sections.count {
                        let nextSectionSymbols = sections[index + 1]
                        if !sectionSymbols.isEmpty && !nextSectionSymbols.isEmpty {
                            symbolSectionDivider
                        }
                    }
                }
            }
        }

        @ViewBuilder
        private func symbolGridSectionsLabeled(
            _ sections: [(symbols: [String], labels: [String: String])]
        ) -> some View {
            LazyVStack(alignment: .leading, spacing: keyboardRowSpacing) {
                ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                    symbolGridSection(section.symbols, labels: section.labels)

                    if index + 1 < sections.count {
                        let nextSectionSymbols = sections[index + 1].symbols
                        if !section.symbols.isEmpty && !nextSectionSymbols.isEmpty {
                            symbolSectionDivider
                        }
                    }
                }
            }
        }

        private func symbolGridSection(
            _ symbols: [String],
            labels: [String: String]? = nil
        ) -> some View {
            let symbolFont: Font = selectedSymbolCategory == .enclosed
                ? .custom("HiraginoSans-W6", size: 24)
                : .system(size: 24, weight: .semibold, design: .rounded)

            return LazyVGrid(columns: symbolGridColumns, spacing: emojiGridSpacing) {
                ForEach(Array(symbols.enumerated()), id: \.offset) { _, symbol in
                    let kind: SymbolInspectBubbleKind = KeyboardRootView.SymbolCategory.currencySubunitLabels[symbol] != nil
                        ? .subunit
                        : .standard
                    // 長押しの説明はどの字にも出す(コードポイント・正式名・日本語の呼び名。3973)。通貨コード等はその 1 行めに添える
                    SymbolKeyButton(
                        symbol: symbol,
                        font: symbolFont,
                        longPressLabel: SymbolUnicodeNames.inspectText(for: symbol, leading: labels?[symbol]),
                        longPressLabelKind: kind
                    ) {
                        onTextInput(symbol)
                    }
                    .frame(height: compactEmojiKeyHeight)
                }
            }
        }

        // 引用符の 1 地域ぶんの行。列は記号の格子と同じ 8 列で、1 列めに国名(3 列めまではみ出してよい)、
        // 4 列めに二重、5 列めに一重、6 列めに内側の組のキー。無い組の列は空ける(地域どうしで列をそろえる。3977)。
        // キーはタップで開きと閉じを両方打ち、カーソルを間へ戻す(3976)
        private func quotationStyleRow(_ style: QuotationStyle) -> some View {
            let symbols = style.pairKeySlots
            let symbolFont: Font = .system(size: 24, weight: .semibold, design: .rounded)
            return LazyVGrid(columns: symbolGridColumns, spacing: emojiGridSpacing) {
                // 国名は 1 列めの左端に寄せ、右の空き列へはみ出させる。frame で包むと枠が字の幅まで広がって格子に
                // 中央寄せされ、左が切れた(3978、ユーザ報告)ので、大きさを持たない overlay で描く
                Color.clear
                    .frame(height: compactEmojiKeyHeight)
                    .overlay(alignment: .leading) {
                        Text(style.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                ForEach(0..<7, id: \.self) { slot in
                    let index = slot - 2
                    if index >= 0, index < symbols.count, !symbols[index].isEmpty {
                        let symbol = symbols[index]
                        SymbolKeyButton(
                            symbol: symbol.filter { $0 != ShortcutCursorMarker.marker },
                            font: symbolFont,
                            longPressLabel: SymbolUnicodeNames.inspectText(for: symbol, leading: nil),
                            longPressLabelKind: .standard
                        ) {
                            onTextInput(symbol)
                        }
                        .frame(height: compactEmojiKeyHeight)
                    } else {
                        Color.clear
                            .frame(height: compactEmojiKeyHeight)
                            .accessibilityHidden(true)
                    }
                }
            }
        }

        private var symbolSectionDivider: some View {
            Rectangle()
                .fill(KeyboardThemePalette.thinDivider)
                .frame(height: 1)
                .padding(.vertical, 2)
        }
    }

    struct KeyboardRootKanaCandidateHeaderView: View {
        let showsParenthesesWrapper: Bool
        let composingText: String
        // tokushima(3211): 候補の上に小さく出す未確定(下線付き)。空なら従来どおり
        var internalCompositionPreviewText: String = ""
        let conversionStateLabel: String
        let conversionStateIconName: String
        let conversionStateColor: Color
        let candidateStateFontSize: CGFloat
        let candidateTextFontSize: CGFloat
        // 候補の文字の太さと、未確定の行を取るか(V.3。3644)
        var candidateTextFontWeight: Font.Weight = .semibold
        var reservesCompositionRow: Bool = true
        let canTapComposingTextToCommit: Bool
        let showsKatakanaCommitFeedback: Bool
        let accentColor: Color
        let keyLabelColor: Color
        let conversionCandidates: [String]
        let selectedConversionCandidateIndex: Int?
        let kanaCandidateHeaderTopPadding: CGFloat
        // チップの当たり判定を見た目の下へ広げる幅(定数コメント参照。3818)
        var tapExtension: CGFloat = 0
        // 当たり判定を重ねないキーの枠(削除キー。CandidateChipTapExtensionStrip 参照。3923)
        var tapExtensionBlockedKeyFrame: CGRect = .null
        let onSelectConversionCandidate: (Int) -> Void
        let onComposingTextCommitTap: () -> Void
        let onComposingTextCommitLongPress: () -> Void
        // カタカナのチップ(全部カタカナの形が候補の列に無いときだけ。4127)
        var katakanaChipText: String? = nil
        var onKatakanaChipTap: () -> Void = {}

        @ViewBuilder private var conversionCandidateChips: some View {
            if conversionCandidates.isEmpty {
                if !(showsParenthesesWrapper && composingText.isEmpty) {
                    // 変換候補が入力かなのみ=「候補なし」。文字ラベルでなく空集合アイコンで示す。
                    PortraitNoCandidateMark(fontSize: candidateTextFontSize, labelColor: keyLabelColor)
                }
            }

            ForEach(Array(conversionCandidates.enumerated()), id: \.offset) { index, candidate in
                let isSelected = selectedConversionCandidateIndex == index

                Button {
                    onSelectConversionCandidate(index)
                } label: {
                    // 括弧付き/なしでラベル内容だけ分岐し、チップの装飾(余白・背景・枠)は共通(2805 で 2 重を解消)
                    Group {
                        if showsParenthesesWrapper {
                            HStack(spacing: 0) {
                                Text("(")
                                    .foregroundStyle(isSelected ? Color.white : accentColor)
                                CandidateGlyphText(candidate, fontSize: candidateTextFontSize, weight: candidateTextFontWeight, color: isSelected ? Color.white : keyLabelColor)
                                Text(")")
                                    .foregroundStyle(isSelected ? Color.white : accentColor)
                            }
                            .font(.system(size: candidateTextFontSize, weight: candidateTextFontWeight))
                        } else {
                            CandidateGlyphText(candidate, fontSize: candidateTextFontSize, weight: candidateTextFontWeight, color: isSelected ? Color.white : keyLabelColor)
                        }
                    }
                    .lineLimit(1)
                    .modifier(PortraitCandidateChip(
                        fill: isSelected
                            ? accentColor.opacity(0.9)
                            : KeyboardThemePalette.candidateHeaderChipBackground,
                        borderWidth: isSelected ? 0 : 1
                    ))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(candidate)
                .reportsCandidateChipFrame(enabled: tapExtension > 0 && index < CandidateChipTapExtensionStrip.maxChips) { frame in
                    chipFrames[index] = frame
                }
                // かな識別(候補==入力かな)は末尾のかな確定チップと同様に
                // ロングタップでカタカナ確定できるようにする(挙動の一貫性)。
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.4)
                        .onEnded { _ in
                            if candidate == composingText {
                                onComposingTextCommitLongPress()
                            }
                        }
                )
                // 選択追従のスクロール先。ForEach の id と揃える。
                .id(index)
            }
        }

        // 末尾に「かなのみの候補」として出す(変換候補と同じチップ体裁)。タップで確定、
        // ロングタップでカタカナ確定。カタカナ確定フィードバック時はハイライト。
        @ViewBuilder private func composingKanaChip(_ text: String) -> some View {
            Text(text)
                .font(.system(size: candidateTextFontSize, weight: candidateTextFontWeight))
                .foregroundStyle(showsKatakanaCommitFeedback ? Color.white : keyLabelColor)
                .lineLimit(1)
                .modifier(PortraitCandidateChip(
                    fill: showsKatakanaCommitFeedback
                        ? accentColor.opacity(0.9)
                        : KeyboardThemePalette.candidateHeaderChipBackground,
                    borderWidth: showsKatakanaCommitFeedback ? 0 : 1
                ))
        }

        // tokushima(3211): 未確定の行を上に足すぶん、チップ側の余白を詰めて 35pt の枠に収める
        private var showsInternalCompositionPreview: Bool {
            !internalCompositionPreviewText.isEmpty
        }

        // tokushima(3212): 縦画面では状態カプセル(鉛筆/循環矢印)を候補チップと同じ行に固定幅で置き、
        // 未確定の行の先頭には同じ幅の空きを置いて、未確定の書き始めと 1 つめの候補の左端を揃える。
        // カプセルを未確定の行に載せると行が高くなり 35pt の枠から上にはみ出て見切れた(ユーザ報告 3212)
        private static let conversionStateCapsuleFixedWidth: CGFloat = 30

        @ViewBuilder private var conversionStateCapsule: some View {
            Group {
                if showsParenthesesWrapper && composingText.isEmpty {
                    Text("()")
                } else {
                    Image(systemName: conversionStateIconName)
                }
            }
            .modifier(ConversionStateCapsuleStyle(fontSize: candidateStateFontSize, color: conversionStateColor, label: conversionStateLabel))
        }

        var body: some View {
            // 変換キー連打で選択を送ると、選択チップが画面外のままになっていた(2605)。
            // スワイプで手動スクロールしていると気づけない。選択が変わったら追従させる。
            ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
            // 未確定の行は方式に関わらず常に確保する(定数コメント参照。3216)。tokushima だけ文字を出す。
            // 候補の文字が apple/17.5pt で tokushima でないときは取らず、候補欄の高さを全部チップに使う(V.3。3644)
            if reservesCompositionRow {
            HStack(spacing: 6) {
                Color.clear
                    .frame(width: Self.conversionStateCapsuleFixedWidth, height: 1)
                if showsInternalCompositionPreview {
                    Text(internalCompositionPreviewText)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))  // 9→11(3235)。行高 約 13pt は 行 8+余白 2+チップ内側 2 に収める
                        .underline()
                        .lineLimit(1)
                        .truncationMode(.head)
                        .foregroundStyle(keyLabelColor.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .offset(y: -1)  // 1pt 上へ(ユーザ指定 3235)
                        .allowsHitTesting(false)
                        .accessibilityLabel("未確定 \(internalCompositionPreviewText)")
                } else {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
            .frame(height: KeyboardRootView.candidateHeaderCompositionRowHeight, alignment: .top)
            .padding(.horizontal, 2)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    let showsWrapperOnly = showsParenthesesWrapper && composingText.isEmpty

                    if showsInternalCompositionPreview {
                        // tokushima: カプセルは候補と同じ行に固定幅で。未確定の行の先頭の空きと幅を揃える
                        conversionStateCapsule
                            .frame(width: Self.conversionStateCapsuleFixedWidth)
                    } else if showsWrapperOnly || (!composingText.isEmpty && !conversionCandidates.isEmpty) {
                        // 候補なし(⊘)のとき状態は必ず未確定なので、カプセルは冗長 — 出さずに左へ詰める。
                        // 状態はアイコンのミニカプセルで示す(鉛筆=未確定/循環矢印=変換中)。
                        conversionStateCapsule
                    }

                    conversionCandidateChips

                    // 変換チップ側に同一のかな候補が出ている場合は末尾チップを重複表示しない
                    if !composingText.isEmpty, !conversionCandidates.contains(composingText) {
                        let kanaChipText = showsParenthesesWrapper ? "(\(composingText))" : composingText
                        if canTapComposingTextToCommit {
                            Button {
                                onComposingTextCommitTap()
                            } label: {
                                composingKanaChip(kanaChipText)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(composingText)を確定")
                            .accessibilityHint("通常タップで変換せずに確定。ロングタップでカタカナ確定")
                            .simultaneousGesture(
                                LongPressGesture(minimumDuration: 0.4)
                                    .onEnded { _ in
                                        onComposingTextCommitLongPress()
                                    }
                            )
                        } else {
                            composingKanaChip(kanaChipText)
                        }
                    } else if showsWrapperOnly {
                        composingKanaChip("()")
                    }

                    // カタカナのチップ(4127)。かなのチップの隣。タップでカタカナで確定し、追加語彙に入れる
                    if let katakanaChipText {
                        Button {
                            onKatakanaChipTap()
                        } label: {
                            Text(katakanaChipText)
                                .font(.system(size: candidateTextFontSize, weight: candidateTextFontWeight))
                                .foregroundStyle(keyLabelColor)
                                .lineLimit(1)
                                .modifier(PortraitCandidateChip(
                                    fill: KeyboardThemePalette.candidateHeaderChipBackground,
                                    borderWidth: 1
                                ))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(katakanaChipText)を確定")
                        .accessibilityHint("カタカナで確定して追加語彙に入れる")
                    }

                }
                .padding(.horizontal, 2)
                .padding(.top, reservesCompositionRow ? kanaCandidateHeaderTopPadding : 0)
                .padding(.bottom, 0)
                // 未確定の行を取らないとき(V.3)は大きな文字のチップを候補欄の上下中央に置く
                .frame(maxHeight: .infinity, alignment: reservesCompositionRow ? .top : .center)
            }
            }
            .onChange(of: selectedConversionCandidateIndex) { _, index in
                guard let index else {
                    return
                }
                // 端では SwiftUI が clamp するので、先頭でも不自然な余白にはならない。
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(index, anchor: .center)
                }
            }
            .modifier(KeyboardScrollEdgeEffectHiddenModifier())
            }
            .reportsCandidateChipFrame(enabled: tapExtension > 0) { headerFrame = $0 }
            .overlay(alignment: .topLeading) {
                if tapExtension > 0 {
                    CandidateChipTapExtensionStrip(
                        chipFrames: chipFrames.filter { $0.key < conversionCandidates.count },
                        headerFrame: headerFrame, extent: tapExtension, blockedKeyFrame: tapExtensionBlockedKeyFrame,
                        onSelect: onSelectConversionCandidate)
                }
            }
        }

        // 候補チップと候補欄の位置(.global)。チップの下の当たり判定に使う(3818)
        @State private var chipFrames: [Int: CGRect] = [:]
        @State private var headerFrame: CGRect = .zero
    }

    struct KeyboardRootLatinSuggestionHeaderView: View {
        let latinSuggestions: [String]
        let candidateTextFontSize: CGFloat
        var candidateTextFontWeight: Font.Weight = .semibold
        var reservesCompositionRow: Bool = true
        let keyLabelColor: Color
        let kanaCandidateHeaderTopPadding: CGFloat
        var tapExtension: CGFloat = 0
        var tapExtensionBlockedKeyFrame: CGRect = .null
        let onSelectConversionCandidate: (Int) -> Void

        var body: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if latinSuggestions.isEmpty {
                        // かな側と同じ空集合アイコン(候補なし)。
                        PortraitNoCandidateMark(fontSize: candidateTextFontSize, labelColor: keyLabelColor)
                    }

                    ForEach(Array(latinSuggestions.enumerated()), id: \.offset) { index, candidate in
                        Button {
                            onSelectConversionCandidate(index)
                        } label: {
                            Text(candidate)
                                .font(.system(size: candidateTextFontSize, weight: candidateTextFontWeight))
                                .foregroundStyle(keyLabelColor)
                                .lineLimit(1)
                                .modifier(PortraitCandidateChip(fill: KeyboardThemePalette.candidateHeaderChipBackground, borderWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(candidate)
                        .reportsCandidateChipFrame(enabled: tapExtension > 0 && index < CandidateChipTapExtensionStrip.maxChips) { frame in
                            chipFrames[index] = frame
                        }
                    }
                }
                .padding(.horizontal, 2)
                // かな側の未確定の行(3216)と同じだけ下げて、面の切り替えでチップの位置が動かないようにする
                .padding(.top, reservesCompositionRow ? kanaCandidateHeaderTopPadding + KeyboardRootView.candidateHeaderCompositionRowHeight : 0)
                .padding(.bottom, 0)
                .frame(maxHeight: .infinity, alignment: reservesCompositionRow ? .top : .center)
            }
            // かな側(3095)と同じく iOS 26 以降のスクロール縁のぼかしを切る。欧文面だけ残っていた(ユーザ報告 3119、iOS 27)
            .modifier(KeyboardScrollEdgeEffectHiddenModifier())
            .reportsCandidateChipFrame(enabled: tapExtension > 0) { headerFrame = $0 }
            .overlay(alignment: .topLeading) {
                if tapExtension > 0 {
                    CandidateChipTapExtensionStrip(
                        chipFrames: chipFrames.filter { $0.key < latinSuggestions.count },
                        headerFrame: headerFrame, extent: tapExtension, blockedKeyFrame: tapExtensionBlockedKeyFrame,
                        onSelect: onSelectConversionCandidate)
                }
            }
        }

        @State private var chipFrames: [Int: CGRect] = [:]
        @State private var headerFrame: CGRect = .zero
    }

// パネル(絵文字/顔文字/記号/単漢字/書式化数値)の下段の左端: [あい](長押しで面を選ぶ盤)と 🌐。5 つの面に同じ形で
// 書いていたのをまとめた(3837)。HStack の直下に置く前提で、包む入れ物を足さずに 2 つを並べて返す
struct ModePanelLeadingKeys: View {
    let returnKeyWidth: CGFloat
    let paletteColumnCount: Int
    let height: CGFloat
    let onReturn: () -> Void
    let onSelectCandidate: (String) -> Void
    let onAdvanceKeyboard: (() -> Void)?

    var body: some View {
        ReturnToKanaPaletteKey(
            title: "あい",
            fixedWidth: returnKeyWidth,
            candidates: KeyboardRootView.modePaletteLabels,
            paletteColumnCount: paletteColumnCount,
            onReturn: onReturn,
            onSelectCandidate: onSelectCandidate
        )
        .frame(height: height)
        PanelAdvanceKeyboardKey(action: onAdvanceKeyboard, height: height)
    }
}

extension ActionKeyButton {
    // 面(絵文字・記号・単漢字)の下段の削除キー。3 つの面に同じ引数で書いていたのをまとめた(3837)。
    // かな・ラテン文字の面の deleteActionKey(KeyboardRootView)と同じ見た目で、長押しで連続して消える
    static func panelDeleteKey(
        fixedWidth: CGFloat,
        repeatInitialDelay: TimeInterval,
        repeatInterval: TimeInterval,
        backgroundColorOverride: Color? = nil,
        cornerBadgeText: String? = nil,
        action: @escaping () -> Void
    ) -> ActionKeyButton {
        ActionKeyButton(
            title: "⌫",
            accessibilityLabel: "削除",
            fontSize: 26,
            fixedWidth: fixedWidth,
            repeatsWhileHolding: true,
            repeatInitialDelay: repeatInitialDelay,
            repeatInterval: repeatInterval,
            backgroundColorOverride: backgroundColorOverride,
            cornerBadgeText: cornerBadgeText,
            action: action
        )
    }
}

// パネル(絵文字/顔文字/記号/漢字ピッカー/書式化数値)下段の 🌐。地球儀キーが要る機種
// (needsInputModeSwitchKey=true のホームボタン機)だけ action が渡され、それ以外は何も描かない
// (iPhone 15/16 等の表示は不変)。かなが 3×3 のときパネルからしか純正へ戻れないケースの受け皿(2785)
struct PanelAdvanceKeyboardKey: View {
    let action: (() -> Void)?
    let height: CGFloat

    var body: some View {
        if let action {
            ActionKeyButton(
                title: "🌐",
                accessibilityLabel: "次のキーボード",
                fontSize: 22,
                fixedWidth: 44,
                action: action
            )
            .frame(height: height)
        }
    }
}

extension View {
    // 候補チップの位置(.global)を受け取る。当たり判定を下へ広げるときだけ測る(測ると横スクロールのたびに呼ばれるため)
    @ViewBuilder
    func reportsCandidateChipFrame(enabled: Bool, _ action: @escaping (CGRect) -> Void) -> some View {
        if enabled {
            onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                action(frame)
            }
        } else {
            self
        }
    }
}

// 候補チップの真下にだけ置く透明な当たり判定(ユーザ報告 3818)。右手の親指で左上の第一候補を押すと、接触の中心が下へずれて
// 最上段の あ に入っていた。チップの下端から、候補欄の枠の下端までの余白(約 2pt)と、枠とキーの間の隙間(段の間隔 5〜6pt)を
// 通って、キーの上端から決めた幅まで(extent = 段の間隔+キーに食い込む幅)を、見えているチップの幅で覆う。
// 候補欄の枠(横スクロール)は延ばさない(延ばすとチップの無い所でもキーの上端を奪う)。座標は .global でそろえる
struct CandidateChipTapExtensionStrip: View {
    // 測るチップの数(先頭から。押し間違いが起きるのは画面の左寄りの候補)
    static let maxChips = 8
    let chipFrames: [Int: CGRect]
    let headerFrame: CGRect
    let extent: CGFloat
    // 真下に来ると当たり判定を重ねないキーの枠(.global。削除キー。ユーザ指定 3923)。無ければ .null
    var blockedKeyFrame: CGRect = .null
    let onSelect: (Int) -> Void

    // 当たり判定を広げてよい右端(.global の x)。削除キーが候補欄の真下にあるとき(最上段の右端)は、その左端まで。
    // 削除キーを押したつもりで、上に重なった候補の当たり判定を選ばないようにする
    static func extensionMaxX(headerFrame: CGRect, extent: CGFloat, blockedKeyFrame: CGRect) -> CGFloat {
        guard !blockedKeyFrame.isNull, !blockedKeyFrame.isEmpty,
            blockedKeyFrame.minY < headerFrame.maxY + extent,
            blockedKeyFrame.maxY > headerFrame.maxY else {
            return headerFrame.maxX
        }
        return min(headerFrame.maxX, blockedKeyFrame.minX)
    }

    var body: some View {
        let limitX = Self.extensionMaxX(headerFrame: headerFrame, extent: extent, blockedKeyFrame: blockedKeyFrame)
        ZStack(alignment: .topLeading) {
            ForEach(chipFrames.keys.sorted(), id: \.self) { index in
                if let chip = chipFrames[index] {
                    let minX = max(chip.minX, headerFrame.minX)
                    let maxX = min(chip.maxX, limitX)
                    let top = min(max(chip.maxY - headerFrame.minY, 0), headerFrame.height)
                    if maxX - minX > 1 {
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: maxX - minX, height: headerFrame.height - top + extent)
                            .offset(x: minX - headerFrame.minX, y: top)
                            .onTapGesture { onSelect(index) }
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .frame(width: headerFrame.width, height: headerFrame.height, alignment: .topLeading)
    }
}

/// 状態カプセル(鉛筆/循環矢印)の見た目。縦画面の候補欄と横画面の候補列で共通(3829)
struct ConversionStateCapsuleStyle: ViewModifier {
    let fontSize: CGFloat
    let color: Color
    let label: String

    func body(content: Content) -> some View {
        content
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(Color.white)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(color.opacity(0.95))
            )
            .accessibilityLabel(label)
    }
}

/// 縦画面の候補チップの余白と角丸 7 の塗り・縁(3829)
private struct PortraitCandidateChip: ViewModifier {
    let fill: Color
    let borderWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, KeyboardRootView.candidateChipVerticalPadding)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(
                        KeyboardThemePalette.candidateHeaderBorder,
                        lineWidth: borderWidth
                    )
            )
    }
}

/// 縦画面の候補欄の「候補なし」(空集合アイコン)。かな・欧文で共通(3829)
private struct PortraitNoCandidateMark: View {
    let fontSize: CGFloat
    let labelColor: Color

    var body: some View {
        Image(systemName: "circle.slash")
            .font(.system(size: fontSize, weight: .regular))
            .foregroundStyle(labelColor.opacity(0.6))
            .padding(.horizontal, 8)
            .padding(.vertical, KeyboardRootView.candidateChipVerticalPadding)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(KeyboardThemePalette.candidateHeaderPlaceholderBackground)
            )
            .accessibilityLabel("候補なし")
    }
}
