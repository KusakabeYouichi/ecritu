import Carbon.HIToolbox
import EcrituInput
import XCTest

/// キーコード・文字・修飾の組 → 動き(設計 B 7 章 T1〜T10、8 章 N7)
final class KeyEventTranslatorTests: XCTestCase {
    private func action(
        _ keyCode: UInt16,
        _ characters: String,
        ignoringModifiers: String? = nil,
        _ modifiers: KeyEventTranslator.Modifiers = []
    ) -> KeyAction {
        KeyEventTranslator.translate(
            keyCode: keyCode,
            characters: characters,
            charactersIgnoringModifiers: ignoringModifiers ?? characters,
            modifiers: modifiers
        )
    }

    // T1
    func testLowercaseLetterGoesToSessionAsCharacter() {
        XCTAssertEqual(action(0, "a"), .session(.character("a")))
    }

    // T2
    func testShiftedLetterGoesToSessionAsUppercaseCharacter() {
        XCTAssertEqual(action(0, "A", ignoringModifiers: "a", .shift), .session(.character("A")))
    }

    // T3
    func testCommandOrOptionCommitsThenPasses() {
        XCTAssertEqual(action(0, "a", .command), .commitAndPass)
        XCTAssertEqual(action(28, "\u{2022}", ignoringModifiers: "8", .option), .commitAndPass)
        XCTAssertEqual(action(29, "\u{BA}", ignoringModifiers: "0", .option), .commitAndPass)
    }

    // アクサン付きの文字は ⌥ で打っても、直に打っても(AZERTY)、入力中の語に入れる
    func testAccentedLetterGoesToSession() {
        XCTAssertEqual(action(8, "\u{E7}", ignoringModifiers: "c", .option), .session(.character("ç")))
        XCTAssertEqual(action(19, "\u{E9}"), .session(.character("é")))
        XCTAssertEqual(action(8, "\u{E7}", ignoringModifiers: "c", [.option, .command]), .commitAndPass)
    }

    private func layout(_ id: String) throws -> Data {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
        return try XCTUnwrap(AccentKeyComposer.layoutData(of: XCTUnwrap(sources?.first, id)), id)
    }

    // ⌥E e で é など(ABC 配列)
    func testAccentKeysComposeLettersOnABCLayout() throws {
        let abc = try layout("com.apple.keylayout.ABC")
        let cases: [(UInt16, UInt16, KeyEventTranslator.Modifiers, Character)] = [
            (14, 14, [], "é"), (14, 14, .shift, "É"), (50, 14, [], "è"), (50, 0, [], "à"),
            (34, 14, [], "ê"), (34, 31, [], "ô"), (32, 14, [], "ë"), (32, 34, [], "ï"), (45, 45, [], "ñ"),
        ]
        for (accent, letter, modifiers, expected) in cases {
            var composer = AccentKeyComposer()
            guard case .waiting(let shown) = composer.process(keyCode: accent, modifiers: .option, capsLock: false, layout: abc) else {
                XCTFail("\(expected): アクサンのキーを受けていない"); continue
            }
            XCTAssertEqual(shown.count, 1, "\(expected)")
            XCTAssertEqual(composer.process(keyCode: letter, modifiers: modifiers, capsLock: false, layout: abc), .composed(expected))
            XCTAssertFalse(composer.isWaiting)
        }
    }

    func testAccentKeyIsDroppedOrInsertedAlone() throws {
        let abc = try layout("com.apple.keylayout.ABC")
        var composer = AccentKeyComposer()
        func wait() { _ = composer.process(keyCode: 14, modifiers: .option, capsLock: false, layout: abc) }
        wait()
        XCTAssertEqual(composer.process(keyCode: 40, modifiers: [], capsLock: false, layout: abc), .none)
        wait()
        XCTAssertEqual(composer.process(keyCode: 51, modifiers: [], capsLock: false, layout: abc), .cancelled)
        wait()
        XCTAssertEqual(composer.process(keyCode: 49, modifiers: [], capsLock: false, layout: abc), .accentOnly("\u{B4}"))
        wait()
        XCTAssertEqual(composer.process(keyCode: 0, modifiers: .command, capsLock: false, layout: abc), .none)
        XCTAssertFalse(composer.isWaiting)
        // 普通の字は受けない
        XCTAssertEqual(composer.process(keyCode: 14, modifiers: [], capsLock: false, layout: abc), .none)
        XCTAssertEqual(composer.process(keyCode: 8, modifiers: .option, capsLock: false, layout: abc), .none)
    }

    // AZERTY の ^ のキーは ⌥ 無しでアクサンを待つ
    func testAccentKeyWithoutOptionOnFrenchLayout() throws {
        let french = try layout("com.apple.keylayout.French")
        var composer = AccentKeyComposer()
        XCTAssertEqual(composer.process(keyCode: 33, modifiers: [], capsLock: false, layout: french), .waiting("^"))
        XCTAssertEqual(composer.process(keyCode: 14, modifiers: [], capsLock: false, layout: french), .composed("ê"))
    }

    // T4
    func testControlJAndControlKSwitchDisplayToHiraganaAndKatakana() {
        XCTAssertEqual(action(38, "\n", ignoringModifiers: "j", .control), .session(.toHiragana))
        XCTAssertEqual(action(40, "\u{0B}", ignoringModifiers: "k", .control), .session(.toKatakana))
    }

    // T4b
    func testControlSemicolonSwitchesDisplayToTypedLatin() {
        XCTAssertEqual(action(41, ";", ignoringModifiers: ";", .control), .session(.toLatin))
    }

    // T5
    func testOtherControlCombinationCommitsThenPasses() {
        XCTAssertEqual(action(0, "\u{01}", ignoringModifiers: "a", .control), .commitAndPass)
    }

    // T6
    func testF6AndF7SwitchDisplayToHiraganaAndKatakana() {
        XCTAssertEqual(action(97, "\u{F709}"), .session(.toHiragana))
        XCTAssertEqual(action(98, "\u{F70A}"), .session(.toKatakana))
    }

    // T7
    func testArrowsGoToSessionWithShiftState() {
        XCTAssertEqual(action(123, "\u{F702}"), .session(.left(shift: false)))
        XCTAssertEqual(action(123, "\u{F702}", .shift), .session(.left(shift: true)))
        XCTAssertEqual(action(124, "\u{F703}"), .session(.right(shift: false)))
        XCTAssertEqual(action(124, "\u{F703}", .shift), .session(.right(shift: true)))
        XCTAssertEqual(action(126, "\u{F700}"), .session(.up))
        XCTAssertEqual(action(125, "\u{F701}"), .session(.down))
    }

    // T8
    func testEditingKeysGoToSession() {
        XCTAssertEqual(action(36, "\r"), .session(.enter))
        XCTAssertEqual(action(76, "\u{03}"), .session(.enter))
        XCTAssertEqual(action(51, "\u{7F}"), .session(.backspace))
        XCTAssertEqual(action(53, "\u{1B}"), .session(.escape))
        XCTAssertEqual(action(48, "\t"), .session(.tab))
        XCTAssertEqual(action(49, " "), .session(.space))
        XCTAssertEqual(action(49, " ", .shift), .session(.space))
    }

    // T9
    func testNonASCIICharactersCommitThenPass() {
        XCTAssertEqual(action(93, "\u{A5}"), .commitAndPass)
        XCTAssertEqual(action(0, "\u{3042}"), .commitAndPass)
    }

    // T10
    func testAlphanumericAndKanaKeysPassWithoutTouchingSession() {
        XCTAssertEqual(action(102, ""), .pass)
        XCTAssertEqual(action(104, ""), .pass)
    }
}
