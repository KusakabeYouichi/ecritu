import AppKit
import EcrituInput
import InputMethodKit
import os

/// 入力メニューの項目が出ないことがある件(12-14)の調査用の記録。どの受け持ち役がいつ呼ばれたかだけを残し、打った内容は残さない。原因が分かったら外す
private let menuTraceLog = Logger(subsystem: "jp.or.pleiades.merope.inputmethod.ecritu", category: "menu-trace")

/// 入力欄(クライアント)ごとのコントローラー。キーを InputSession へ渡し、結果をクライアントと候補ウインドウへ反映する
final class EcrituInputController: IMKInputController {
    /// 入力モードの値(Info.plist の tsInputModeListKey のキー)
    private enum InputModeID {
        static let japanese = "com.apple.inputmethod.Japanese"
        static let roman = "com.apple.inputmethod.Roman"
    }

    private lazy var session = InputSession(conversion: conversionService)
    private let candidateWindow = CandidateWindow()
    /// 直前の反映で未確定があったか(nil になったときに空の未確定で消すため)
    private var hasMarkedText = false
    /// 直前に反映した未確定(アクサンのキーで次の字を待つ間、その後ろにアクサンを見せるため)
    private var shownMarked: MarkedText?
    private var accentKeys = AccentKeyComposer()

    /// 裏で変換を求める列。打鍵は待たせず、求め終わったら表示を差し替える
    private static let liveConversionQueue = DispatchQueue(
        label: "jp.or.pleiades.merope.inputmethod.ecritu.live-conversion", qos: .userInitiated
    )
    /// 反映のたびに進む番号。裏の仕事は、自分の番号が古くなっていたら何もしない(速く打ったときに古い変換をためない)
    private let liveGeneration = GenerationCounter()

    /// 末尾をかなで止めた表示(してく)のまま、この時間だけ次の反映が無ければ変換した表示(して区)にする
    private static let liveTailSettleDelay: TimeInterval = 0.35
    /// 止めた表示を返したときに掛けるタイマー。反映のたびに掛け直すか捨てる
    private var liveTailSettleTimer: Timer?

    override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        super.init(server: server, delegate: delegate, client: inputClient)
        traceMenu("init", sender: inputClient)
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        let mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]
        return Int(mask.rawValue)
    }

    /// Shift だけを押した時刻(ほかのキーや修飾を挟んだら nil)。離したときに単独打鍵かを決める
    private var shiftDownAt: Date?
    private var previousFlags: NSEvent.ModifierFlags = []
    /// これより長く押していたら単独打鍵とみなさない(押したまま考えて、やめたとき)
    private static let shiftTapMaxDuration: TimeInterval = 0.5

    /// Shift の押し離しを見て、ほかのキーを挟まずに短く押して離したら true
    private func isShiftTap(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        defer { previousFlags = flags }
        if flags == .shift {
            // ほかの修飾キーを先に離して Shift が残ったとき(⌥⇧C の後)は、単独で押したのではない
            shiftDownAt = previousFlags.isEmpty ? Date() : nil
            return false
        }
        defer { shiftDownAt = nil }
        guard flags.isEmpty, let downAt = shiftDownAt else { return false }
        return Date().timeIntervalSince(downAt) <= Self.shiftTapMaxDuration
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, let client = sender as? IMKTextInput else {
            return false
        }
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            shiftDownAt = nil
            apply(session.commitAll(), to: client)
            return false
        case .flagsChanged:
            // Shift の単独打鍵: ラテン文字の語(Chardonnay)を確定して、ローマ字のかなに戻す。修飾キーはアプリにも通す
            if isShiftTap(event) {
                apply(session.handle(.shiftTap), to: client)
            }
            return false
        case .keyDown:
            shiftDownAt = nil
            // 未確定が無いときは、キーのたびにカーソルの手前を入力欄から読み直す。未確定が無いとクリックは IMK から届かないので、
            // クリックで動いたことは知れない(12-21 の記録で確認)。読めない入力欄では打った字から覚えた分をそのまま使う
            if !hasMarkedText, let read = Self.textBeforeCursor(in: client) {
                session.refreshPrecedingText(read)
            }
        default:
            return false
        }

        if session.mode == .japanese, let layout = AccentKeyComposer.currentLayout() {
            let wasWaiting = accentKeys.isWaiting
            let outcome = accentKeys.process(
                keyCode: event.keyCode, modifiers: KeyEventTranslator.modifiers(of: event),
                capsLock: event.modifierFlags.contains(.capsLock), layout: layout
            )
            switch outcome {
            case .waiting(let accent):
                showMarked(shownMarked, accent: accent, in: client)
                return true
            case .composed(let character):
                apply(session.handle(.character(character)), to: client)
                return true
            case .accentOnly(let accent):
                apply(session.commitAll(), to: client)
                client.insertText(accent, replacementRange: NSRange(location: NSNotFound, length: 0))
                return true
            case .cancelled:
                showMarked(shownMarked, in: client)
                return true
            case .none:
                // 組めない字が続いたら、見せていたアクサンを消してから普段どおり扱う
                if wasWaiting {
                    showMarked(shownMarked, in: client)
                }
            }
        }

        switch KeyEventTranslator.action(for: event) {
        case .session(let key):
            session.backspaceRevertsToKanaFirst = conversionService.deleteRevertsToKanaFirst
            let result = session.handle(key)
            apply(result, to: client)
            // 入力層が受けなかった Esc(未確定が無いとき)は、記号・絵文字・顔文字の一覧が見えていれば閉じる。アプリへは通さない
            if key == .escape, !result.handled, SymbolPaletteController.shared.isVisible {
                SymbolPaletteController.shared.close()
                return true
            }
            return result.handled
        case .commitAndPass:
            apply(session.commitAll(), to: client)
            return false
        case .pass:
            return false
        }
    }

    override func setValue(_ value: Any!, forTag tag: Int, client sender: Any!) {
        guard let modeID = value as? String, let client = sender as? IMKTextInput else {
            return
        }
        switch modeID {
        case InputModeID.roman:
            apply(session.handle(.switchToLatin), to: client)
        case InputModeID.japanese:
            apply(session.handle(.switchToJapanese), to: client)
        default:
            break
        }
    }

    /// 入力ソースの切り替え(⌘Space など)のたびに止めて起こされるので、直前の文字列は入力欄から読み直す
    override func activateServer(_ sender: Any!) {
        previousFlags = []
        traceMenu("activate", sender: sender)
        session.contextLost(restoring: (sender as? IMKTextInput).flatMap(Self.textBeforeCursor(in:)))
        SymbolPaletteController.shared.noteActive(self)
    }

    override func deactivateServer(_ sender: Any!) {
        traceMenu("deactivate", sender: sender)
        commitAndClose(sender)
        SymbolPaletteController.shared.forget(self)
    }

    override func commitComposition(_ sender: Any!) {
        commitAndClose(sender)
    }

    /// カーソル(選択があればその始まり)の手前の文字列(InputSession.precedingTextLength まで)。読めない入力欄では nil。
    /// 選択した文字は打つと置き換わるので、手前の文字列は選択があっても同じ。Safari のアドレス欄は補完を選択状態で出す
    static func textBeforeCursor(in client: IMKTextInput) -> String? {
        let selection = client.selectedRange()
        guard selection.location != NSNotFound else {
            return nil
        }
        // 先頭なら空(行の先頭として扱う)
        guard selection.location > 0 else {
            return ""
        }
        let length = min(selection.location, InputSession.precedingTextLength)
        return client.attributedSubstring(from: NSRange(location: selection.location - length, length: length))?.string
    }

    // MARK: - 入力メニュー

    /// 入力メニューに足す項目。IMK は項目の action をこのコントローラーへ送る(sender は項目を入れた辞書)ので target は置かない。
    /// メニューはプロセスで 1 つ作って使い回す。IMK は打鍵や切り替えのたびに menu を問い合わせ(記録では数分で数百回)、
    /// 以前は毎回作り直して返していた。問い合わせは来ているのに入力メニューに項目が出ないことがあり(12-14 の記録)、
    /// 返した直後に手放される作り直しの NSMenu が原因の候補なので、ほかの入力メソッドと同じく持ち続けるものを返す
    override func menu() -> NSMenu! {
        traceMenu("menu", sender: client())
        return Self.inputMenu
    }

    private static let inputMenu: NSMenu = {
        let menu = NSMenu()
        for item in InputMenuItem.allCases {
            menu.addItem(NSMenuItem(title: item.title, action: Selector(item.actionName), keyEquivalent: ""))
        }
        return menu
    }()

    /// 調査用の記録: 何が呼ばれたか、受け持ち役の番号、入力欄のアプリ(bundle ID)
    private func traceMenu(_ event: String, sender: Any?) {
        let controllerID = String(UInt(bitPattern: ObjectIdentifier(self).hashValue), radix: 16)
        let app = (sender as? IMKTextInput)?.bundleIdentifier() ?? "(なし)"
        menuTraceLog.notice("\(event, privacy: .public) controller=\(controllerID, privacy: .public) client=\(app, privacy: .public)")
    }

    /// 入力メニューの [学習をリセット…]。確かめてから、学習を消して変換のキャッシュを捨てる。変換の設定は残す
    @objc private func resetLearning(_ sender: Any!) {
        if let client = client() {
            apply(session.commitAll(), to: client)
        }
        let alert = NSAlert()
        alert.messageText = "学習をリセットしますか?"
        alert.informativeText = "学習した変換をすべて消し、変換のキャッシュも捨てます。変換の設定はそのまま残ります。消した学習は元に戻せません。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "リセット")
        alert.addButton(withTitle: "キャンセル")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }
        conversionService.resetLearningAndCaches()
    }

    /// 入力メニューの [記号…](操作の名前は InputMenuItem.actionName)
    @objc private func showSymbolPalette(_ sender: Any!) {
        showPalette(from: .symbols)
    }

    /// 入力メニューの [絵文字…]
    @objc private func showEmojiPalette(_ sender: Any!) {
        showPalette(from: .emoji)
    }

    /// 入力メニューの [顔文字…]
    @objc private func showKaomojiPalette(_ sender: Any!) {
        showPalette(from: .kaomoji)
    }

    /// 一覧のウインドウを、入力メニューの項目のタブ(InputMenuItem.paletteTab)で開く
    private func showPalette(from item: InputMenuItem) {
        SymbolPaletteController.shared.show(for: self, tab: item.paletteTab)
    }

    /// 一覧のウインドウでクリックした記号・絵文字・顔文字を、今入力している場所に入れる。未確定があれば先に確定する
    func insertSymbol(_ symbol: String) {
        guard let client = client() else {
            return
        }
        apply(session.commitAll(), to: client)
        client.insertText(symbol, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// 入力メニューの [設定…] と、IMK の環境設定の呼び出しの両方がここに来る
    override func showPreferences(_ sender: Any!) {
        SettingsWindowController.shared.show()
    }

    private func commitAndClose(_ sender: Any!) {
        // sender が入力欄でなく反映を通らないときも、止めた表示のタイマーは捨てる(欄を移った後で表示を書き換えない)
        cancelLiveTailSettle()
        if let client = sender as? IMKTextInput {
            apply(session.commitAll(), to: client)
        }
        candidateWindow.close()
    }

    // MARK: - 反映

    private func apply(_ result: InputResult, to client: IMKTextInput) {
        let noReplacement = NSRange(location: NSNotFound, length: 0)
        if !result.committed.isEmpty {
            client.insertText(result.committed, replacementRange: noReplacement)
        }
        // 次の字を待つ間に裏の変換が届いても、待つのを続ける。確定して未確定が無くなったら(クリックなど)捨てる
        if result.marked == nil {
            accentKeys.reset()
        }
        shownMarked = result.marked
        showMarked(result.marked, accent: accentKeys.accent, in: client)

        if let candidates = result.candidates {
            var lineRect = NSRect.zero
            _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &lineRect)
            candidateWindow.show(candidates, below: lineRect)
        } else {
            candidateWindow.close()
        }
        scheduleLiveConversion(result.pendingConversion)
        if result.holdsLiveTail {
            scheduleLiveTailSettle()
        } else {
            cancelLiveTailSettle()
        }
        if result.opensSymbolPalette {
            // z に続けて Space。最後に見ていたタブで開く
            SymbolPaletteController.shared.show(for: self, tab: nil)
        }
    }

    /// 未確定を見せる(nil なら消す)。accent は、アクサンのキーで次の字を待つ間だけ後ろに付ける
    private func showMarked(_ marked: MarkedText?, accent: String = "", in client: IMKTextInput) {
        let noReplacement = NSRange(location: NSNotFound, length: 0)
        var shown = marked ?? MarkedText(segments: [])
        if !accent.isEmpty {
            shown.segments.append(MarkedText.Segment(text: accent, style: .raw))
        }
        if !shown.segments.isEmpty {
            let text = Self.attributedMarkedText(shown)
            client.setMarkedText(text, selectionRange: NSRange(location: text.length, length: 0), replacementRange: noReplacement)
            hasMarkedText = true
        } else if hasMarkedText {
            client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: noReplacement)
            hasMarkedText = false
        }
    }

    /// 表示に要る変換がまだ求まっていなければ、裏で求めてから表示を作り直す。
    /// 反映のたびに番号を進める。列で順番を待っている間に別の反映(次の打鍵など)があった仕事は、始めずに捨てる
    /// (速く打ったときに古い変換をためない)。始めた仕事の結果は捨てない: 読みがその後に伸びていても、
    /// 自動確定の判定には使える(使えるかどうかは InputSession.refresh が決める)
    private func scheduleLiveConversion(_ request: LiveConversionRequest?) {
        let generation = liveGeneration.advance()
        guard let request else {
            return
        }
        // 裏のスレッドではコントローラーを強くつかまない(裏で最後の参照になると、ウインドウがメイン以外で解放される)
        Self.liveConversionQueue.async { [liveGeneration, weak self] in
            guard liveGeneration.isCurrent(generation) else {
                return
            }
            InputSession.prewarm(request, conversion: conversionService)
            DispatchQueue.main.async {
                guard let self, let client = self.client(),
                      let result = self.session.refresh(delivered: request) else {
                    return
                }
                self.apply(result, to: client)
            }
        }
    }

    /// 末尾をかなで止めた表示を返したとき、少し待って変換した表示にするタイマーを掛け直す(前のは捨てる)。
    /// メインで動かし、コントローラーは強くつかまない
    private func scheduleLiveTailSettle() {
        cancelLiveTailSettle()
        let timer = Timer(timeInterval: Self.liveTailSettleDelay, repeats: false) { [weak self] _ in
            guard let self, let client = self.client(), let result = self.session.settleLive() else {
                return
            }
            self.apply(result, to: client)
        }
        RunLoop.main.add(timer, forMode: .common)
        liveTailSettleTimer = timer
    }

    private func cancelLiveTailSettle() {
        liveTailSettleTimer?.invalidate()
        liveTailSettleTimer = nil
    }

    /// 区切りごとの下線: 選択中の対象は太い下線、ほかは細い下線
    private static func attributedMarkedText(_ marked: MarkedText) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for (index, segment) in marked.segments.enumerated() {
            let underline: NSUnderlineStyle = segment.style == .target ? .thick : .single
            text.append(NSAttributedString(string: segment.text, attributes: [
                .underlineStyle: underline.rawValue,
                .markedClauseSegment: index,
            ]))
        }
        return text
    }
}

/// スレッドをまたいで読める番号。メインスレッドが進め、裏の列が「まだ最新か」を見る
private final class GenerationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func advance() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    func isCurrent(_ generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value == generation
    }
}
