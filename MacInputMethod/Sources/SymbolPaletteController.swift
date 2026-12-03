import AppKit
import Carbon
import SwiftUI

/// 記号・絵文字・顔文字の一覧のウインドウ(上のタブで切り替える 1 枚)。プロセスで1つだけ作り、閉じても捨てずに使い回す
/// (SettingsWindowController と同じ作り)。非活性のパネルにして、クリックしても入力先のアプリが手前のまま
/// (キーの入力先が変わらない)にする。窓の中の操作部品は枠なしの Button だけにする(キーの入力先を奪わないように)
final class SymbolPaletteController {
    static let shared = SymbolPaletteController()

    /// 記号を渡す先。最後に一覧を開いた、または最後に activateServer されたコントローラー
    private weak var target: EcrituInputController?
    /// 初めて開くときに作る(activateServer のたびに呼ばれる noteActive でウインドウを作らない)
    private lazy var panel: NSPanel = makePanel()
    private let memory = PaletteTabMemory(defaults: .standard)
    private lazy var model = PaletteModel(tab: memory.lastViewed)
    /// 一覧が見えている間だけ登録する ⌘W(一覧を閉じる)
    private let closeHotKey = PaletteCloseHotKey()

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

    /// 開いて手前に出す。アプリは活性にしない(入力先のアプリからキーの入力先を奪わない)。
    /// tab が nil なら最後に見ていたタブで開く。開いていればタブを切り替えて手前に出す
    func show(for controller: EcrituInputController, tab: PaletteTab? = nil) {
        target = controller
        select(PaletteTab.toOpen(requested: tab, lastViewed: memory.lastViewed))
        panel.orderFrontRegardless()
        closeHotKey.onPress = { [weak self] in self?.close() }
        closeHotKey.register()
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

    /// 表示したタブを最後に見ていたタブとして覚える(どの開き方でも、タブの切り替えでも)
    private func select(_ tab: PaletteTab) {
        model.tab = tab
        memory.remember(tab)
        panel.title = tab.title
    }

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
        panel.title = model.tab.title
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        // 閉じたときに解放されると、次に開くときに解放済みのウインドウを触ってしまう
        panel.isReleasedWhenClosed = false
        // 入力メソッドのアプリは活性にならないので、非活性で隠れると二度と見えない
        panel.hidesOnDeactivate = false
        panel.contentMinSize = NSSize(width: 420, height: 300)
        let hostingView = FirstClickHostingView(rootView: PaletteView(
            model: model,
            onSelectTab: { [weak self] tab in self?.select(tab) },
            onInsert: { [weak self] symbol in self?.insert(symbol) }
        ))
        // 初期値のままだと、ウインドウが中身の理想の大きさ(格子が 1 列に並ぶ細い幅)に縮み、縦に長くなる。
        // 大きさはウインドウに任せ、格子はウインドウの幅いっぱいに並べる
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        panel.setContentSize(NSSize(width: 1040, height: 640))
        panel.center()
        // 変えた大きさと位置を次に開くときも使う
        panel.setFrameAutosaveName("ecritu.symbolPalette")
        // 閉じ方(閉じるボタン・Esc・⌘W)によらず、閉じたら ⌘W をアプリへ返す
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak self] _ in
            self?.closeHotKey.unregister()
        }
        return panel
    }
}

/// 選んでいるタブ。コントローラーとビューで共有する
private final class PaletteModel: ObservableObject {
    @Published var tab: PaletteTab

    init(tab: PaletteTab) {
        self.tab = tab
    }
}

/// 一覧が見えている間の ⌘W。パネルはキーにならないので、⌘W はアプリのメニューが先に受け取り、入力メソッドの
/// handle(_:client:) までは届かない(ユーザ報告 2026-12-04: アプリのウインドウが閉じかけた)。
/// Carbon のホットキーはアプリより先に届き、権限も要らないので、見えている間だけ登録して一覧を閉じる。
/// 登録している間は、どのアプリでも ⌘W は一覧を閉じるだけになる
private final class PaletteCloseHotKey {
    var onPress: (() -> Void)?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func register() {
        guard hotKey == nil else { return }
        installHandlerIfNeeded()
        // 署名は 'ecrt'
        let identifier = EventHotKeyID(signature: 0x6563_7274, id: 1)
        var registered: EventHotKeyRef?
        let status = RegisterEventHotKey(
            Self.keyCode(producing: "w"), UInt32(cmdKey), identifier, GetEventDispatcherTarget(), 0, &registered
        )
        if status == noErr {
            hotKey = registered
        } else {
            NSLog("[ecritu] 一覧を閉じる ⌘W を登録できなかった(%d)", status)
        }
    }

    func unregister() {
        guard let hotKey else { return }
        UnregisterEventHotKey(hotKey)
        self.hotKey = nil
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // このオブジェクトはプロセスが終わるまで生きる(SymbolPaletteController.shared が持つ)
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetEventDispatcherTarget(), { _, _, context in
            guard let context else { return noErr }
            Unmanaged<PaletteCloseHotKey>.fromOpaque(context).takeUnretainedValue().onPress?()
            return noErr
        }, 1, &spec, context, &handler)
    }

    /// 今のキー配列で character を打つキーのキーコード(AZERTY などでは W の位置が違う)。分からなければ ANSI の W
    static func keyCode(producing character: String) -> UInt32 {
        let fallback = UInt32(kVK_ANSI_W)
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return fallback }
        let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return layoutData.withUnsafeBytes { bytes -> UInt32 in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return fallback }
            for keyCode in UInt16(0)..<UInt16(51) {
                var deadKeyState: UInt32 = 0
                var characters = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = UCKeyTranslate(
                    layout, keyCode, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, characters.count, &length, &characters
                )
                if status == noErr, length == 1, String(utf16CodeUnits: characters, count: 1) == character {
                    return UInt32(keyCode)
                }
            }
            return fallback
        }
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

// MARK: - ビュー

private struct PaletteView: View {
    @ObservedObject var model: PaletteModel
    let onSelectTab: (PaletteTab) -> Void
    let onInsert: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(PaletteTab.allCases) { tab in
                    PlainChoiceButton(title: tab.title, isSelected: model.tab == tab, font: .body, fitsTitle: true) {
                        onSelectTab(tab)
                    }
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            Divider()
            switch model.tab {
            case .symbols:
                SymbolTabView(onInsert: onInsert)
            case .emoji:
                EmojiTabView(onInsert: onInsert)
            case .kaomoji:
                KaomojiTabView(onInsert: onInsert)
            }
        }
    }
}

/// 枠なしの選択肢のボタン(タブ・左の見出し・読みの索引)。選んでいるものは色の付いた背景。
/// 横に並べるもの(上のタブ・読みの見出し)は字の幅、縦に並べるもの(左の一覧)は行の幅いっぱい
private struct PlainChoiceButton: View {
    let title: String
    let isSelected: Bool
    let font: Font
    var fitsTitle = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(font)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isSelected ? Color.accentColor : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .fixedSize(horizontal: fitsTitle, vertical: false)
    }
}

/// 左に見出しの一覧、右に見出しつきで全部を縦に並べた 1 枚。見出しをクリックすると右がその見出しへ飛ぶ。
/// extraHeading を渡すと見出しの一覧の最後に足し、選ぶと右を extraContent に替える(顔文字の読みの索引)
private struct SectionedPalette<Item: Identifiable, SectionContent: View, ExtraContent: View>: View where Item.ID == String {
    let items: [Item]
    let title: (Item) -> String
    let sectionContent: (Item) -> SectionContent
    var extraHeading: String?
    var extraContent: () -> ExtraContent

    @State private var showsExtra = false
    @State private var selectedID: String?
    @State private var pendingScrollID: String?

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(items) { item in
                        PlainChoiceButton(title: title(item), isSelected: !showsExtra && selectedID == item.id, font: .callout) {
                            selectedID = item.id
                            showsExtra = false
                            pendingScrollID = item.id
                        }
                    }
                    if let extraHeading {
                        PlainChoiceButton(title: extraHeading, isSelected: showsExtra, font: .callout) {
                            showsExtra = true
                        }
                    }
                }
                .padding(8)
            }
            .frame(width: 220)
            Divider()
            if showsExtra {
                extraContent()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        // 外側は遅延しない並び(見出しへ飛ぶ目印を確実に置く)、見出しごとの格子は遅延して作る
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(items) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(title(item))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .id(item.id)
                                    sectionContent(item)
                                }
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: pendingScrollID) { _, id in
                        guard let id else { return }
                        proxy.scrollTo(id, anchor: .top)
                        pendingScrollID = nil
                    }
                    .onAppear {
                        // 索引から見出しを選んで戻ったときは、戻った後に飛ぶ
                        if let id = pendingScrollID {
                            DispatchQueue.main.async {
                                proxy.scrollTo(id, anchor: .top)
                                pendingScrollID = nil
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct SymbolTabView: View {
    let onInsert: (String) -> Void

    var body: some View {
        SectionedPalette(
            items: SymbolCatalog.sections,
            title: \.title,
            sectionContent: { section in
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 4)], spacing: 4) {
                    ForEach(section.symbols, id: \.self) { symbol in
                        Button {
                            onInsert(symbol)
                        } label: {
                            Text(symbol)
                                .font(.system(size: 22))
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .help(SymbolCatalog.unicodeName(of: symbol))
                    }
                }
            },
            extraContent: { EmptyView() }
        )
    }
}

private struct EmojiTabView: View {
    let onInsert: (String) -> Void

    var body: some View {
        SectionedPalette(
            items: EmojiPaletteCatalog.sections,
            title: \.title,
            sectionContent: { section in
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(section.groups.enumerated()), id: \.offset) { index, group in
                        if index > 0 {
                            Divider()
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 2)], spacing: 2) {
                            ForEach(group, id: \.self) { emoji in
                                Button {
                                    onInsert(emoji)
                                } label: {
                                    Text(emoji)
                                        .font(.system(size: 28))
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .help(EmojiPaletteCatalog.helpText(for: emoji))
                            }
                        }
                    }
                }
            },
            extraContent: { EmptyView() }
        )
    }
}

private struct KaomojiTabView: View {
    let onInsert: (String) -> Void

    var body: some View {
        SectionedPalette(
            items: KaomojiPaletteCatalog.sections,
            title: \.title,
            sectionContent: { section in
                KaomojiGrid(entries: section.entries, onInsert: onInsert)
            },
            extraHeading: KaomojiPaletteCatalog.searchTitle,
            extraContent: { KaomojiReadingIndexView(onInsert: onInsert) }
        )
    }
}

/// 顔文字は長さがまちまちなので、広めの列に 1 行で並べ、収まらなければ縮める
private struct KaomojiGrid: View {
    let entries: [String]
    let onInsert: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 4)], spacing: 4) {
            ForEach(entries, id: \.self) { kaomoji in
                Button {
                    onInsert(kaomoji)
                } label: {
                    Text(kaomoji)
                        .font(.system(size: 15))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                // 縮んでいても全部読めるように
                .help(kaomoji)
            }
        }
    }
}

/// 顔文字の読みの索引(iPhone 版の 🔎 と同じ 3 段): 見出し(全 あ か さ …)→ その見出しで始まる読み → その読みの顔文字
private struct KaomojiReadingIndexView: View {
    let onInsert: (String) -> Void

    @State private var heading = KaomojiPaletteCatalog.allReadingsHeading
    @State private var reading: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(KaomojiPaletteCatalog.readingHeadings, id: \.self) { item in
                        PlainChoiceButton(title: item, isSelected: heading == item, font: .body, fitsTitle: true) {
                            heading = item
                            reading = nil
                        }
                    }
                }
                .padding(8)
            }
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(KaomojiPaletteCatalog.readings(heading: heading), id: \.self) { item in
                            PlainChoiceButton(title: item, isSelected: reading == item, font: .callout) {
                                reading = item
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(width: 180)
                Divider()
                ScrollView {
                    if let reading {
                        KaomojiGrid(entries: KaomojiPaletteCatalog.entries(forReading: reading), onInsert: onInsert)
                            .padding(16)
                    } else {
                        Text("読みを選ぶと、その読みの顔文字が並びます")
                            .foregroundStyle(.secondary)
                            .padding(16)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
