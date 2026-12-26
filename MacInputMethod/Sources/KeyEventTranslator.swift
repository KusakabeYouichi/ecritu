import AppKit
import Carbon.HIToolbox
import EcrituInput

/// キーの打鍵をどう扱うか
enum KeyAction: Equatable {
    /// InputSession へ渡す
    case session(KeyInput)
    /// 未確定を確定(commitAll)してから、キーをホストへ通す
    case commitAndPass
    /// 何もせずホストへ通す
    case pass
}

/// キーコード・文字・修飾の組から動きを決める。判定は純粋な関数で、AppKit に触るのは NSEvent から引数を取り出すところだけ
enum KeyEventTranslator {
    struct Modifiers: OptionSet, Equatable {
        let rawValue: Int
        static let shift = Modifiers(rawValue: 1 << 0)
        static let control = Modifiers(rawValue: 1 << 1)
        static let option = Modifiers(rawValue: 1 << 2)
        static let command = Modifiers(rawValue: 1 << 3)
    }

    /// 物理キーのキーコード(Carbon の kVK_*)
    enum KeyCode {
        static let returnKey: UInt16 = 36
        static let tab: UInt16 = 48
        static let space: UInt16 = 49
        static let delete: UInt16 = 51
        static let escape: UInt16 = 53
        static let keypadEnter: UInt16 = 76
        static let f6: UInt16 = 97
        static let f7: UInt16 = 98
        /// 英数キー
        static let alphanumeric: UInt16 = 102
        static let kana: UInt16 = 104
        static let left: UInt16 = 123
        static let right: UInt16 = 124
        static let down: UInt16 = 125
        static let up: UInt16 = 126
    }

    /// NSEvent から引数を取り出して translate へ渡す
    static func action(for event: NSEvent) -> KeyAction {
        translate(
            keyCode: event.keyCode,
            characters: event.characters ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            modifiers: modifiers(of: event)
        )
    }

    static func modifiers(of event: NSEvent) -> Modifiers {
        let flags = event.modifierFlags
        var modifiers: Modifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }

    /// characters は Shift・CapsLock を反映した文字。charactersIgnoringModifiers は ⌃ の組み合わせを見分けるのに使う
    static func translate(
        keyCode: UInt16,
        characters: String,
        charactersIgnoringModifiers: String,
        modifiers: Modifiers
    ) -> KeyAction {
        // 英数 / かな は見ない。モードは setValue が運ぶ
        if keyCode == KeyCode.alphanumeric || keyCode == KeyCode.kana {
            return .pass
        }
        // アクサン付きなどのラテン文字(US 配列の ⌥C の ç、AZERTY の é のキー)は、ラテン文字の語として未確定に入れる
        if modifiers.isDisjoint(with: [.command, .control]), characters.count == 1,
           let character = characters.first, character.isAccentedLatinLetter {
            return .session(.character(character))
        }
        if modifiers.contains(.command) || modifiers.contains(.option) {
            return .commitAndPass
        }
        if modifiers.contains(.control) {
            switch charactersIgnoringModifiers.lowercased() {
            case "j":
                return .session(.toHiragana)
            case "k":
                return .session(.toKatakana)
            case ";":
                return .session(.toLatin)
            default:
                return .commitAndPass
            }
        }

        let shift = modifiers.contains(.shift)
        switch keyCode {
        case KeyCode.f6:
            return .session(.toHiragana)
        case KeyCode.f7:
            return .session(.toKatakana)
        case KeyCode.left:
            return .session(.left(shift: shift))
        case KeyCode.right:
            return .session(.right(shift: shift))
        case KeyCode.up:
            return .session(.up)
        case KeyCode.down:
            return .session(.down)
        case KeyCode.returnKey, KeyCode.keypadEnter:
            return .session(.enter)
        case KeyCode.delete:
            return .session(.backspace)
        case KeyCode.escape:
            return .session(.escape)
        case KeyCode.tab:
            return .session(.tab)
        case KeyCode.space:
            return .session(.space)
        default:
            break
        }

        // 印字できる ASCII(U+0021...U+007E)をセッションへ。それ以外の文字は確定してから通す
        if characters.unicodeScalars.count == 1,
            let scalar = characters.unicodeScalars.first,
            (0x21...0x7E).contains(scalar.value) {
            return .session(.character(Character(scalar)))
        }
        return .commitAndPass
    }
}

/// アクサンのキー(US 配列の ⌥E・⌥`・⌥I・⌥U・⌥N、AZERTY の ^ など)に続けて打った字を、é などの 1 字に組む。
/// 組み合わせはキー配列の表(UCKeyTranslate)に従う
struct AccentKeyComposer {
    enum Outcome: Equatable {
        /// アクサンのキーに関係しない。普段どおり扱う
        case none
        /// アクサンのキーを受けて、次の字を待つ。text は待つ間に見せるアクサン
        case waiting(String)
        /// 組み上がった字
        case composed(Character)
        /// アクサンに続けて Space を打った。アクサンだけを入れる
        case accentOnly(String)
        /// アクサンに続けて削除か Escape を打った。アクサンを捨てる
        case cancelled
    }

    private var deadKeyState: UInt32 = 0
    /// 待つ間に見せるアクサン。待っていなければ空
    private(set) var accent = ""

    var isWaiting: Bool { deadKeyState != 0 }

    mutating func reset() {
        deadKeyState = 0
        accent = ""
    }

    /// layout はキー配列の表(kTISPropertyUnicodeKeyLayoutData)
    mutating func process(
        keyCode: UInt16, modifiers: KeyEventTranslator.Modifiers, capsLock: Bool, layout: Data
    ) -> Outcome {
        let waited = accent
        let state = deadKeyState
        reset()
        guard modifiers.isDisjoint(with: [.command, .control]) else { return .none }
        if state != 0 {
            switch keyCode {
            case KeyEventTranslator.KeyCode.space: return .accentOnly(waited)
            case KeyEventTranslator.KeyCode.delete, KeyEventTranslator.KeyCode.escape: return .cancelled
            default: break
            }
        }
        // 文字のキーだけ(51 = 削除 から後ろは編集・テンキー・矢印)
        guard keyCode < KeyEventTranslator.KeyCode.delete,
              ![KeyEventTranslator.KeyCode.returnKey, KeyEventTranslator.KeyCode.tab, KeyEventTranslator.KeyCode.space].contains(keyCode)
        else { return .none }

        var carbon = 0
        if modifiers.contains(.shift) { carbon |= shiftKey }
        if modifiers.contains(.option) { carbon |= optionKey }
        if capsLock { carbon |= alphaLock }
        let modifierState = UInt32(carbon >> 8) & 0xFF
        if state != 0 {
            var next = state
            let text = Self.translate(keyCode, modifierState, &next, layout)
            if text.count == 1, let character = text.first, character.isAccentedLatinLetter {
                return .composed(character)
            }
        }
        // 初めの打鍵か、組めない字(´ の後の k)。組めなかったアクサンは捨てる
        var next: UInt32 = 0
        let text = Self.translate(keyCode, modifierState, &next, layout)
        guard next != 0, text.isEmpty else { return .none }
        deadKeyState = next
        // 待つ間に見せるアクサンは、同じ状態に Space を続けたときの字
        var shown = next
        accent = Self.translate(KeyEventTranslator.KeyCode.space, 0, &shown, layout)
        return .waiting(accent)
    }

    private static func translate(_ keyCode: UInt16, _ modifierState: UInt32, _ state: inout UInt32, _ layout: Data) -> String {
        layout.withUnsafeBytes { bytes -> String in
            guard let table = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return "" }
            var characters = [UniChar](repeating: 0, count: 8)
            var length = 0
            let status = UCKeyTranslate(
                table, keyCode, UInt16(kUCKeyActionDown), modifierState, UInt32(LMGetKbdType()),
                0, &state, characters.count, &length, &characters
            )
            guard status == noErr else { return "" }
            return String(utf16CodeUnits: characters, count: length).precomposedStringWithCanonicalMapping
        }
    }

    /// 今使っているキー配列の表
    static func currentLayout() -> Data? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return layoutData(of: source)
    }

    static func layoutData(of source: TISInputSource) -> Data? {
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
    }
}
