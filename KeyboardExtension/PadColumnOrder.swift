import Foundation
import UIKit

// P.1 iPad の列の並び(縦画面・横画面)。コンテナーアプリ(設定画面)・キーボード・テストの 3 つでコンパイルする。
// 保存は App Group の文字列 "switches,kana,latin,number,actions"(左から)。縦画面でも 5 つを持ち、
// 数字の列を出さないとき(縦画面で ラテン文字が QWERTY/AZERTY)は number を飛ばして並べる。
// 列の描き方・幅は PadSideBySideLayout(キーボードだけ)にあり、ここは並びの読み書きと並べ替えだけ
struct PadColumnOrder: Equatable {
    // 列の種類(PadSideBySideLayout.Column と 1 対 1)。rawValue が保存の名前
    enum Element: String, CaseIterable, Identifiable {
        case switches
        case kana
        case latin
        case number
        case actions

        var id: String { rawValue }

        // 設定画面のチップの名前(ユーザ指定)
        var title: String {
            switch self {
            case .switches:
                return "切替"
            case .kana:
                return "かな"
            case .latin:
                return "ラテン"
            case .number:
                return "数字"
            case .actions:
                return "編集"
            }
        }
    }

    // 左から。常に 5 つで、重なりは無い
    let elements: [Element]

    // 3 つの初期設定とも、縦横ともこの並び(P.1 を足す前の並び)
    static let standard = PadColumnOrder(validated: Element.allCases)

    // 3 つの初期設定の表と、キーボードの読み損ねのときに使う値
    static var standardEncoded: String {
        standard.encoded
    }

    private init(validated elements: [Element]) {
        self.elements = elements
    }

    // 保存の文字列から読む。知らない名前・2 度めの名前は捨て、欠けた要素は standard の順で末尾に補う
    // (空や壊れた値は standard になる)
    init(decoding rawValue: String) {
        var seen = Set<Element>()
        var result: [Element] = []
        for name in rawValue.split(separator: ",") {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard let element = Element(rawValue: trimmed), seen.insert(element).inserted else {
                continue
            }
            result.append(element)
        }
        for element in Element.allCases where !seen.contains(element) {
            result.append(element)
        }
        self.init(validated: result)
    }

    var encoded: String {
        elements.map(\.rawValue).joined(separator: ",")
    }

    // ドラッグで運んでいる要素(moved)を、指の下の要素(target)の位置へ移す。間の要素は 1 つずつずれる
    // (入れ替えではない。5 つを入れ替えで動かすと、通り過ぎた要素が次々に並びを崩す)
    func moving(_ moved: Element, onto target: Element) -> PadColumnOrder {
        guard moved != target,
            let sourceIndex = elements.firstIndex(of: moved),
            let targetIndex = elements.firstIndex(of: target) else {
            return self
        }
        var result = elements
        result.remove(at: sourceIndex)
        result.insert(moved, at: targetIndex)
        return PadColumnOrder(validated: result)
    }
}

// P.1 を設定画面(カードと題字のメニュー)に出すか。キーボードの iPad の配列が使える端末だけ。
// iPhone では隠す(値は持つ)。iPad 版を Mac で動かすときも、キーボードが動かないので隠す
enum PadSettingsVisibility {
    static let cardIDPrefix = "P."

    static func isAvailable(idiom: UIUserInterfaceIdiom, isiOSAppOnMac: Bool) -> Bool {
        idiom == .pad && !isiOSAppOnMac
    }

    // 題字のメニューに項目を出すか。P の群だけを、使えない端末で隠す
    static func isCardVisible(cardID: String, padSettingsAvailable: Bool) -> Bool {
        padSettingsAvailable || !cardID.hasPrefix(cardIDPrefix)
    }

    @MainActor
    static var isAvailableOnThisDevice: Bool {
        isAvailable(
            idiom: UIDevice.current.userInterfaceIdiom,
            isiOSAppOnMac: ProcessInfo.processInfo.isiOSAppOnMac
        )
    }
}
