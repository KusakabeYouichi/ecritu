import AppKit
import SwiftUI

/// 記号の一覧のウインドウ。プロセスで1つだけ作り、閉じても捨てずに使い回す(SettingsWindowController と同じ作り)。
/// 非活性のパネルにして、クリックしても入力先のアプリが手前のまま(キーの入力先が変わらない)にする
final class SymbolPaletteController {
    static let shared = SymbolPaletteController()

    /// 記号を渡す先。最後に一覧を開いた、または最後に activateServer されたコントローラー
    private weak var target: EcrituInputController?
    /// 初めて開くときに作る(activateServer のたびに呼ばれる noteActive でウインドウを作らない)
    private lazy var panel: NSPanel = makePanel()

    private init() {}

    /// 記号を渡す先を覚える。ウインドウは開かない
    func noteActive(_ controller: EcrituInputController) {
        target = controller
    }

    /// 記号を渡す先が controller なら外す(deactivateServer のとき)。外れている間のクリックは何もしない。
    /// パネルは開いたまま。欄を移ったときは後の activateServer で付け直される
    func forget(_ controller: EcrituInputController) {
        if target === controller {
            target = nil
        }
    }

    /// 開いて手前に出す。アプリは活性にしない(入力先のアプリからキーの入力先を奪わない)
    func show(for controller: EcrituInputController) {
        target = controller
        panel.orderFrontRegardless()
    }

    /// パネルが見えているか(まだ作っていなければ false。確かめるためにパネルを作らない)
    var isVisible: Bool {
        isPanelMade && panel.isVisible
    }

    func close() {
        guard isPanelMade else { return }
        panel.close()
    }

    private var isPanelMade = false

    private func insert(_ symbol: String) {
        target?.insertSymbol(symbol)
    }

    private func makePanel() -> NSPanel {
        isPanelMade = true
        let panel = SymbolPanel(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.title = "記号"
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        // 閉じたときに解放されると、次に開くときに解放済みのウインドウを触ってしまう
        panel.isReleasedWhenClosed = false
        // 入力メソッドのアプリは活性にならないので、非活性で隠れると二度と見えない
        panel.hidesOnDeactivate = false
        panel.contentMinSize = NSSize(width: 420, height: 300)
        let hostingView = FirstClickHostingView(rootView: SymbolPaletteView { [weak self] symbol in
            self?.insert(symbol)
        })
        // 初期値のままだと、ウインドウが中身の理想の大きさ(格子が 1 列に並ぶ細い幅)に縮み、縦に長くなる。
        // 大きさはウインドウに任せ、格子はウインドウの幅いっぱいに並べる
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        panel.setContentSize(NSSize(width: 1040, height: 640))
        panel.center()
        // 変えた大きさと位置を次に開くときも使う
        panel.setFrameAutosaveName("ecritu.symbolPalette")
        return panel
    }
}

/// Esc で閉じる(パネルがキーになっているとき)
private final class SymbolPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

/// キーでないパネルでも、最初のクリックでボタンが効くようにする
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

private struct SymbolPaletteView: View {
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(SymbolCatalog.sections) { section in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(section.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 4)], spacing: 4) {
                            ForEach(section.symbols, id: \.self) { symbol in
                                Button {
                                    onSelect(symbol)
                                } label: {
                                    Text(symbol)
                                        .font(.system(size: 22))
                                        .frame(width: 40, height: 40)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .help(Self.unicodeName(of: symbol))
                            }
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// マウスを乗せたときに出す Unicode の名前(例: ★ → BLACK STAR)。名前の無い文字は U+F8FF の形で出す。
    /// 2 字以上の記号(N° など)は名前を + でつなぐ
    private static func unicodeName(of symbol: String) -> String {
        symbol.unicodeScalars.map { scalar -> String in
            let code = String(format: "U+%04X", scalar.value)
            guard let raw = String(scalar).applyingTransform(.toUnicodeName, reverse: false),
                  raw.hasPrefix("\\N{"), raw.hasSuffix("}") else {
                return code
            }
            return String(raw.dropFirst(3).dropLast())
        }.joined(separator: " + ")
    }
}
