import CoreGraphics
import Foundation

// iPad 用の配列(かな・ラテン文字・数字を同時に並べる。docs/ipad-keyboard-layout-plan.md)の判定と寸法。
// ビューに依らない純関数だけを置き、条件と列の構成を単体テストで固定する。iPhone の経路はここを通らない
enum PadSideBySideLayout {
    // 列の種類。並びは columns(…) が設定 P.1 から決める
    enum Column: Equatable {
        case panelSwitches
        case kana
        case latin
        case number
        case actions
    }

    // キーボードの幅がこれ未満(Slide Over 等)なら iPhone の配列のまま(計画の「保険」)
    static let minimumContainerWidth: CGFloat = 700
    // 列と列の間。段の中の隙間より広くして、かな・ラテン文字・数字のまとまりを見分けやすくする
    static let columnGap: CGFloat = 12

    // iPad の配列を使うか。端末が iPad で、キーボードの幅が 700pt 以上のとき
    static func isEnabled(isPad: Bool, containerWidth: CGFloat) -> Bool {
        isPad && containerWidth >= minimumContainerWidth
    }

    // iPad の配列で描く入力モード。記号・絵文字・顔文字・単漢字・書式化数値は従来の面のまま
    static func applies(to inputMode: KeyboardInputMode) -> Bool {
        switch inputMode {
        case .kana, .latin, .number:
            return true
        case .emoji, .formattedNumber:
            return false
        }
    }

    // 数字の列を出すか。横画面は常に出す。縦画面は幅が足りないので隠すが、ラテン文字が 3×3 のときは列が少なく
    // 幅が余るので出す(かなが 3×3+わ でも 5×2 でも。4014、ユーザ指定)。QWERTY/AZERTY の縦画面は[123]で数字の配列に切り替える
    static func showsNumberPad(
        isLandscape: Bool,
        kanaLayoutMode: KanaLayoutMode,
        latinLayoutMode: LatinLayoutMode
    ) -> Bool {
        isLandscape || latinLayoutMode == .flick
    }

    // 列の並び(左から)。並びは設定 P.1(PadColumnOrder)。数字の列を出さないときは number を飛ばし、
    // 残りの順はそのまま
    static func columns(showsNumberPad: Bool, order: PadColumnOrder) -> [Column] {
        order.elements
            .filter { showsNumberPad || $0 != .number }
            .map(column(for:))
    }

    // 描画が呼ぶ入口。縦画面・横画面それぞれの保存の文字列から、いまの向きの並びを選ぶ
    static func columns(
        portraitOrderRawValue: String,
        landscapeOrderRawValue: String,
        isLandscape: Bool,
        showsNumberPad: Bool
    ) -> [Column] {
        columns(
            showsNumberPad: showsNumberPad,
            order: PadColumnOrder(decoding: isLandscape ? landscapeOrderRawValue : portraitOrderRawValue)
        )
    }

    // 列の重なり順。触れている列だけを前に出す(何も触れていなければ全部同じ)。列は HStack の兄弟で、
    // 何もしないと右の列ほど前に描かれ、右隣の列に吹き出しがはみ出すとその下に隠れた(かなの右フリックが削除・空白の下)。
    // 列の中の段の zIndex は列の中の順にしか効かないので、列どうしはここで決める
    static func columnZIndex(_ column: Column, touchingColumn: Column?) -> Double {
        column == touchingColumn ? 1 : 0
    }

    static func column(for element: PadColumnOrder.Element) -> Column {
        switch element {
        case .switches:
            return .panelSwitches
        case .kana:
            return .kana
        case .latin:
            return .latin
        case .number:
            return .number
        case .actions:
            return .actions
        }
    }

    // 左端の面の切り替え(上から)。アイコンで出す(面選択のパレットと同じ字)
    static let panelSwitchTitles = ["単漢字", "絵文字", "顔文字", "記号"]

    // 左端のアイコンの大きさ(面選択のパレットの大きさに掛ける倍率)。基本は 1.5 倍。
    // 熙 は画数が多く、同じ倍率だとほかより大きく重く見えるので小さくする(横画面 24→21pt、列の細い縦画面は 24→18pt)。
    // ^_^ も少しだけ小さく(19.5→17.5pt、縦横とも)。ユーザ指定 4015
    static func panelSwitchIconScale(title: String, isLandscape: Bool) -> CGFloat {
        switch title {
        case "単漢字":
            return isLandscape ? 1.3 : 1.15
        case "顔文字":
            return 1.35
        default:
            return 1.5
        }
    }

    // 記号・絵文字・顔文字・単漢字の面の一覧
    enum PanelGrid {
        case emoji
        case kaomoji
        case symbols
        case radicals
        case kanjiCharacters
    }

    // iPad での一覧の列数(顔文字は 1 行に並べる上限)。iPhone の列数(絵文字 9・顔文字 5・記号 8・部首 7・字 9)のままだと
    // 幅が広いぶん間が空くので、詰めてぎっしり並べる(ユーザ指定 4010)
    static func panelColumnCount(_ grid: PanelGrid, isLandscape: Bool) -> Int {
        switch grid {
        case .emoji:
            return isLandscape ? 16 : 12
        case .kaomoji:
            return 8
        case .symbols:
            return 16
        case .radicals:
            return isLandscape ? 15 : 10
        case .kanjiCharacters:
            return isLandscape ? 16 : 12
        }
    }

    // 縦画面でかなのキーを広げる倍率。横画面(11 インチ)のかなの幅がちょうどよい(ユーザ評価 4007)ので、
    // 縦でもそれに近づける。ラテン文字はほぼそのまま(1 列あたり 48.9→48.1pt)
    static let portraitKanaWidthScale: CGFloat = 1.25

    // 列の幅の比(キー 1 つぶんを 1)。右端は文字の入るボタンなので少し広く取る。
    // 左端はアイコンなので、縦画面では 1 にしてかなに幅を回す(横画面は 4007 の幅のまま)
    static func units(
        for column: Column,
        kanaLayoutMode: KanaLayoutMode,
        latinLayoutMode: LatinLayoutMode,
        isPortrait: Bool = false,
        // かなを広げるか。縦画面でも数字の列を出すとき(ラテン文字 3×3)は、どのキーも同じ幅にする
        widensKana: Bool? = nil
    ) -> CGFloat {
        switch column {
        case .panelSwitches:
            return isPortrait ? 1 : 1.5
        case .actions:
            return 1.5
        case .kana:
            let keys: CGFloat = kanaLayoutMode == .fiveByTwo ? 5 : 3
            return (widensKana ?? isPortrait) ? keys * portraitKanaWidthScale : keys
        case .latin:
            return latinLayoutMode == .flick ? 3 : 10
        case .number:
            return 3
        }
    }

    // 列ごとの幅。使える幅から列の間を引き、残りを比で分ける
    static func columnWidths(
        columns: [Column],
        availableWidth: CGFloat,
        kanaLayoutMode: KanaLayoutMode,
        latinLayoutMode: LatinLayoutMode,
        // 縦画面か。省くと、数字の列が無ければ縦画面と見なす(4013 までの決め方)
        isPortrait: Bool? = nil,
        gap: CGFloat = columnGap
    ) -> [CGFloat] {
        let isPortrait = isPortrait ?? !columns.contains(.number)
        // 縦画面でかなを広げるのは、数字の列が無いときだけ(数字も並べるときは、どのキーも同じ幅にする)
        let widensKana = isPortrait && !columns.contains(.number)
        let unitList = columns.map {
            units(
                for: $0, kanaLayoutMode: kanaLayoutMode, latinLayoutMode: latinLayoutMode,
                isPortrait: isPortrait, widensKana: widensKana
            )
        }
        let totalUnits = unitList.reduce(0, +)
        guard totalUnits > 0 else {
            return columns.map { _ in 0 }
        }
        let gaps = gap * CGFloat(max(columns.count - 1, 0))
        let unitWidth = max(0, availableWidth - gaps) / totalUnits
        return unitList.map { floor($0 * unitWidth) }
    }

    // 閉じるキーの中心の x(使える幅の左端から)。『削除・改行の列が右端にあったとしたら、その列の中央』=
    // 並びの右端から 削除・改行の列の幅の半分だけ内側。列の並びは中央寄せ(幅は切り捨てなので端に余りが出る)。
    // 削除キーの真上に揃え(4148)、P.1 で削除・改行の列を右端以外へ移しても右端の同じ位置に置く(4151、ユーザ指定)。
    // 削除・改行の列が無ければ nil
    static func dismissKeyCenterX(
        columns: [Column],
        widths: [CGFloat],
        availableWidth: CGFloat,
        gap: CGFloat = columnGap
    ) -> CGFloat? {
        guard let index = columns.firstIndex(of: .actions), widths.count == columns.count else {
            return nil
        }
        let total = widths.reduce(0, +) + gap * CGFloat(max(columns.count - 1, 0))
        let end = (availableWidth + total) / 2
        return end - widths[index] / 2
    }

    // 数字の配列。clavier は横に 10 列で幅が足りないので、iPhone の横画面と同じく calculette で出す。
    // 数値の欄で開いたときに téléphone にするのは iPhone と同じ(effectiveNumberLayoutMode と揃える。2568)
    static func numberLayoutMode(
        setting: NumberLayoutMode,
        initialInputMode: KeyboardInputMode
    ) -> NumberLayoutMode {
        guard setting == .clavier else {
            return setting
        }
        return initialInputMode == .number ? .telephone : .calculette
    }

    // ラテン文字のキーで出す文字と、出したあとのシフト。かなのまま打つので KeyboardModeTransition のシフト
    // (ラテン文字モードでだけ効く)は使えず、ここで決める。シフトは 1 字で戻り、固定は戻らない
    static func latinOutput(
        _ text: String,
        shiftState: LatinShiftState
    ) -> (text: String, nextShiftState: LatinShiftState) {
        guard shiftState != .off, isLatinLetter(text) else {
            return (text, shiftState)
        }
        return (text.uppercased(), shiftState == .on ? .off : .locked)
    }

    // MARK: - ラテン文字の束の 右シフト・最下段(4013、ユーザ指定)。[123]/[abc] は右端の列(4144)

    // QWERTY/AZERTY の束の字の大きさ(pt)。ラテン文字と、[123]で出す数字と記号(最下段も)を同じ大きさにそろえる
    // (数字と記号は iPhone の clavier の 26 だったので、[123]を押すと字が大きくなった。ユーザ指定 4019)
    static let typewriterBlockKeyFontSize: CGFloat = 24

    // QWERTY の 3 段めは 左シフト+7 字で、右シフトが無い(iPhone は右端が削除)。iPad は削除が右端の列にあるので、
    // AZERTY と同じく右シフトを足す。AZERTY(もとから左右にある)と 3×3 は変えない
    static func latinRowsAddingRightShift(
        _ rows: [[FlickKanaSet]],
        layoutMode: LatinLayoutMode
    ) -> [[FlickKanaSet]] {
        guard layoutMode == .qwerty, rows.count >= 3,
            !rows[2].contains(where: { $0.label == FlickKanaLayout.latinRightShiftKey.label }) else {
            return rows
        }
        var result = rows
        result[2].append(FlickKanaLayout.latinRightShiftKey)
        return result
    }

    // かな5×2 とラテン文字 QWERTY/AZERTY を並べると、かなのキーの横幅が狭く、左右のガイド文字がはみ出しそうに見える。
    // 左右は中央へ 1.5pt 寄せ、上下は中央から 2pt 離す(縦画面・横画面とも。4146、ユーザ指定)。3×3+わ と iPhone は変えない(nil)
    static let kanaFiveByTwoGuideHorizontalOffset: CGFloat = 18.5
    static let kanaFiveByTwoGuideVerticalOffset: CGFloat = 18

    static func kanaGuideOffsets(
        kanaLayoutMode: KanaLayoutMode,
        usesTypewriterLatinLayout: Bool
    ) -> (horizontal: CGFloat, vertical: CGFloat)? {
        guard kanaLayoutMode == .fiveByTwo, usesTypewriterLatinLayout else {
            return nil
        }
        return (kanaFiveByTwoGuideHorizontalOffset, kanaFiveByTwoGuideVerticalOffset)
    }

    // QWERTY/AZERTY の最下段の空白キーの印(4144、ユーザ指定)。[123]/[abc] は右端の列へ移し、その場所に空白を置く
    static let latinSpaceToken = "__pad_latin_space__"

    // 右端の列のキー(4144、ユーザ指定)。rows は高さを段で数えた値(1.5 なら 1 段半)
    enum ActionSlot: Equatable {
        case delete
        case returnKey
        case space
        case latinBlockSwitch
        case nextKeyboard
    }

    // 上から 削除 1・[123/abc](QWERTY/AZERTY。空白は最下段)または空白(3×3)1・改行 2(4153、ユーザ指定。改行を下に)。
    // 地球儀が要るとき(ガイドライン 4.4.1)は最下段に地球儀 1 段を置き、改行は 1 段にする
    // 数字の列が出ているとき(横画面など)は、QWERTY/AZERTY でも真ん中を空白にし、[123/abc] はラテン文字の最下段へ移す
    // (数字の列があれば切り替える用が減る。空白はラテン文字の最下段と 2 つになる。4162、ユーザ指定)
    static func actionColumnSlots(
        usesTypewriterLatinLayout: Bool,
        showsNextKeyboardKey: Bool,
        showsNumberColumn: Bool = false
    ) -> [(slot: ActionSlot, rows: CGFloat)] {
        let middle: ActionSlot = usesTypewriterLatinLayout && !showsNumberColumn ? .latinBlockSwitch : .space
        if showsNextKeyboardKey {
            return [(.delete, 1), (middle, 1), (.returnKey, 1), (.nextKeyboard, 1)]
        }
        return [(.delete, 1), (middle, 1), (.returnKey, 2)]
    }

    // 段で数えた高さを pt に(段のあいだの隙間も含める。1.5 段なら隙間 0.5 個ぶん)
    static func actionSlotHeight(rows: CGFloat, rowHeight: CGFloat, spacing: CGFloat) -> CGFloat {
        rowHeight * rows + spacing * max(0, rows - 1)
    }

    // QWERTY/AZERTY の最下段の、空白以外のキーの幅。3 段めのキー(w/x/c)と同じ幅にそろえ、空白が残りを取る(4144、ユーザ指定)
    static func typewriterBottomRowKeyWidth(totalWidth: CGFloat, thirdRowKeyCount: Int, spacing: CGFloat) -> CGFloat {
        guard thirdRowKeyCount > 0 else {
            return 0
        }
        let count = CGFloat(thirdRowKeyCount)
        return max(0, (totalWidth - spacing * (count - 1)) / count)
    }

    // QWERTY/AZERTY の最下段の、アポストロフィーの右に並べるキー。/ と . の間に空白を置く(4144 までは切り替えのキー)。
    // 数字と記号の配列のときは iPhone の clavier の最下段と同じ記号(シフト中は ・ 〜 … ±)。[123]/[abc] は右端の列
    // 数字の列が出ているとき(includesBlockSwitch)は、空白のすぐ右に [123/abc] を置く(QWERTY では n の下。空白がその分短くなる。4162、ユーザ指定)
    static let latinBlockSwitchToken = "__pad_latin_block_switch__"

    static func typewriterBottomRowKeys(showsNumbers: Bool, isShifted: Bool, includesBlockSwitch: Bool = false) -> [String] {
        let keys = showsNumbers && isShifted
            ? ["・", "〜", latinSpaceToken, "…", "±"]
            : ["@", "/", latinSpaceToken, ".", "-"]
        guard includesBlockSwitch, let spaceIndex = keys.firstIndex(of: latinSpaceToken) else {
            return keys
        }
        var result = keys
        result.insert(latinBlockSwitchToken, at: spaceIndex + 1)
        return result
    }

    // 数字と記号の配列で 1 字打ったあとのシフト。ラテン文字と同じく 1 字で戻り、固定は戻らない
    static func shiftStateAfterNumberKey(_ state: LatinShiftState) -> LatinShiftState {
        state == .on ? .off : state
    }

    // シフトのキーのタップ。切る・入れるの 2 つ(固定は長押し)
    static func toggledShiftState(_ state: LatinShiftState) -> LatinShiftState {
        state == .off ? .on : .off
    }

    // 高さの申告に使う面の種類。iPad の配列では面を替えても高さが跳ねないよう、どの面も同じ種類で申告する
    // (iPad の表は面ごとに上限が違い、ラテン文字 QWERTY・数字・絵文字の面でそれぞれ高さが変わる)
    static let heightProfile: KeyboardViewController.PortraitHeightProfile = .kanaThreeByThree

    private static func isLatinLetter(_ value: String) -> Bool {
        guard value.count == 1, let scalar = value.unicodeScalars.first else {
            return false
        }
        return CharacterSet.letters.contains(scalar)
    }
}
