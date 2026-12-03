import Foundation

/// 記号・絵文字・顔文字の一覧のウインドウのタブ。rawValue は UserDefaults に覚える値
enum PaletteTab: String, CaseIterable, Identifiable {
    case symbols
    case emoji
    case kaomoji

    var id: String { rawValue }

    /// タブの切り替えのボタンとウインドウの題
    var title: String {
        switch self {
        case .symbols: return "記号"
        case .emoji: return "絵文字"
        case .kaomoji: return "顔文字"
        }
    }

    /// 開くタブ。requested はタブを指定した開き方(入力メニュー)、指定の無い開き方(z に続けて Space)は最後に見ていたタブ
    static func toOpen(requested: PaletteTab?, lastViewed: PaletteTab) -> PaletteTab {
        requested ?? lastViewed
    }
}

/// 最後に見ていたタブを覚える。読めない値・壊れた値のときは記号のタブ
struct PaletteTabMemory {
    static let defaultsKey = "ecritu.palette.lastTab"

    let defaults: UserDefaults

    var lastViewed: PaletteTab {
        defaults.string(forKey: Self.defaultsKey).flatMap(PaletteTab.init(rawValue:)) ?? .symbols
    }

    func remember(_ tab: PaletteTab) {
        defaults.set(tab.rawValue, forKey: Self.defaultsKey)
    }
}

/// 入力メニューに足す項目。この順で並べる
enum InputMenuItem: CaseIterable {
    case symbols
    case emoji
    case kaomoji
    case settings
    case resetLearning

    var title: String {
        switch self {
        case .symbols: return "記号…"
        case .emoji: return "絵文字…"
        case .kaomoji: return "顔文字…"
        case .settings: return "設定…"
        case .resetLearning: return "学習をリセット…"
        }
    }

    /// 選んだときに EcrituInputController へ送る操作(Objective-C のセレクターの名前)。入力メニューはこの表から作る。
    /// IMK が送り返すメニュー項目が元の項目のまま(tag 等が残る)かは確かめられないので、項目ごとに別の操作にする
    var actionName: String {
        switch self {
        case .symbols: return "showSymbolPalette:"
        case .emoji: return "showEmojiPalette:"
        case .kaomoji: return "showKaomojiPalette:"
        case .settings: return "showPreferences:"
        case .resetLearning: return "resetLearning:"
        }
    }

    /// 一覧のウインドウをそのタブで開く項目なら、そのタブ
    var paletteTab: PaletteTab? {
        switch self {
        case .symbols: return .symbols
        case .emoji: return .emoji
        case .kaomoji: return .kaomoji
        case .settings, .resetLearning: return nil
        }
    }
}
