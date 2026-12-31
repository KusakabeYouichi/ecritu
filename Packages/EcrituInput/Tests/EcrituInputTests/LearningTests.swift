import XCTest
@testable import EcrituInput

/// 入力中の確定の学習と、確定の直後の削除による取り消し(iPhone 版 3741 にそろえる)。
/// ライヴ変換の表示をそのまま確定したときは学習しない(ユーザ指定 2026-12-01)。学習するのは候補の選択と F7 のカタカナ
final class LearningTests: XCTestCase {
    private var fake: FakeConversion!
    private var session: InputSession!
    private var clock = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() {
        super.setUp()
        fake = FakeConversion()
        clock = Date(timeIntervalSince1970: 1_000_000)
        session = InputSession(conversion: fake, now: { [unowned self] in self.clock })
    }

    private func learned(_ reading: String, _ candidate: String) -> FakeConversion.Learned {
        FakeConversion.Learned(reading: reading, candidate: candidate)
    }

    /// かんじ を打って F7 でカタカナの表示にする(学習する確定の経路)
    private func typeKanjiAsKatakana(_ romaji: String = "kanji") {
        session.type(romaji)
        session.press(.toKatakana)
    }

    // MARK: - ライヴ変換の表示の確定は学習しない

    func testEnterOnLiveDisplayCommitsWithoutLearning() {
        session.type("kanji")
        XCTAssertEqual(session.handle(.enter).committed, "漢字")
        XCTAssertEqual(fake.learned, [])
        let result = session.handle(.backspace)
        XCTAssertFalse(result.handled)
        XCTAssertEqual(fake.undoCount, 0)
    }

    func testTabOnLiveDisplayPassesTheKeyWithoutLearning() {
        session.type("kanji")
        let result = session.handle(.tab)
        XCTAssertEqual(result.committed, "漢字")
        XCTAssertFalse(result.handled)
        XCTAssertEqual(fake.learned, [])
    }

    func testDigitAfterLiveDisplayCommitsWithoutLearning() {
        session.type("kanji")
        let result = session.handle(.character("1"))
        XCTAssertEqual(result.committed, "漢字")
        XCTAssertFalse(result.handled)
        XCTAssertEqual(fake.learned, [])
    }

    func testPunctuationAfterLiveDisplayCommitsWithoutLearning() {
        session.type("kanji")
        XCTAssertEqual(session.handle(.character(".")).committed, "漢字。")
        XCTAssertEqual(fake.learned, [])
    }

    func testSymbolSpellingAfterLiveDisplayCommitsWithoutLearning() {
        session.type("kanjiz")
        XCTAssertEqual(session.handle(.character("l")).committed, "漢字\u{2192}")
        XCTAssertEqual(fake.learned, [])
    }

    /// ⇧← で前を選んで確定したあと、残り(じ→字)を Enter で確定しても、残りの 1 字の読みは学習しない
    func testRestAfterShrunkCommitIsNotLearned() {
        session.type("kanji")
        session.press(.left(shift: true))
        XCTAssertEqual(session.handle(.enter).committed, "缶")
        XCTAssertEqual(session.handle(.enter).committed, "字")
        XCTAssertEqual(fake.learned, [learned("かん", "缶")])
        // 残りの確定は学習していないので、直後の削除で 缶 の学習を取り消さない
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
    }

    /// 選択中に `,` を押すと 感じ、 を確定する。削除 1 回めは 、 を消すだけで、2 回めで 感じ の学習を取り消す
    func testSelectionCommitWithPunctuationUndoesOnSecondBackspace() {
        session.type("kanji")
        session.press(.space)
        XCTAssertEqual(session.handle(.character(",")).committed, "感じ、")
        XCTAssertEqual(fake.learned, [learned("かんじ", "感じ")])
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    // MARK: - 学習する経路(候補の選択と F7 のカタカナ)

    func testSelectionCommitLearns() {
        session.type("kanji")
        session.press(.space)
        XCTAssertEqual(session.handle(.enter).committed, "感じ")
        XCTAssertEqual(fake.learned, [learned("かんじ", "感じ")])
    }

    func testKatakanaDisplayLearnsKatakana() {
        typeKanjiAsKatakana()
        XCTAssertEqual(session.handle(.enter).committed, "カンジ")
        XCTAssertEqual(fake.learned, [learned("かんじ", "カンジ")])
    }

    // z の記号の綴りは対象外(z を打つとカタカナの表示が解けてライヴ変換に戻る)
    func testKatakanaDisplayLearnsOnTabDigitAndPunctuation() {
        let keys: [(KeyInput, String)] = [(.tab, "カンジ"), (.character("1"), "カンジ"), (.character("."), "カンジ。")]
        for (key, committed) in keys {
            let before = fake.learned.count
            typeKanjiAsKatakana()
            XCTAssertEqual(session.handle(key).committed, committed, "\(key)")
            XCTAssertEqual(Array(fake.learned.dropFirst(before)), [learned("かんじ", "カンジ")], "\(key)")
        }
    }

    // MARK: - 先頭でない候補を自分で選んだ確定(iPhone 版 4259)

    func testChoosingAnotherCandidateIsMarkedAsChosen() {
        // 2 番めの 感じ を選ぶ
        session.type("kanji")
        session.press(.space)
        session.press(.enter)
        // ↑ で先頭の 漢字 に戻して確定
        session.type("kanji")
        session.press(.space)
        session.press(.up)
        XCTAssertEqual(session.handle(.enter).committed, "漢字")
        // 番号で 3 番めの 幹事
        session.type("kanji")
        session.press(.space)
        XCTAssertEqual(session.handle(.character("3")).committed, "幹事")
        // F7 のカタカナ
        typeKanjiAsKatakana()
        session.press(.enter)
        // 選択中のまま句読点
        session.type("kanji")
        session.press(.space)
        XCTAssertEqual(session.handle(.character(".")).committed, "感じ。")
        XCTAssertEqual(fake.chosenFlags, [true, false, true, true, true])
    }

    /// 3+こ で選んだ 子 は、数字なしの こ で選んだことにしない
    func testChoosingAfterDigitIsNotMarkedAsChosen() {
        session.press(.character("3"))
        session.type("ko")
        session.press(.space)
        XCTAssertEqual(session.handle(.enter).committed, "子")
        XCTAssertEqual(fake.learned, [learned("こ", "子")])
        XCTAssertEqual(fake.chosenFlags, [false])
    }

    func testHiraganaDisplayDoesNotLearn() {
        session.type("kanji")
        session.press(.toHiragana)
        XCTAssertEqual(session.handle(.enter).committed, "かんじ")
        XCTAssertEqual(fake.learned, [])
    }

    func testAutoCommitOfLongReadingDoesNotLearn() {
        fake.additionalRule = { reading in
            guard !reading.isEmpty, reading.allSatisfy({ $0 == "あ" }) else { return nil }
            return [String(repeating: "亜", count: reading.count)]
        }
        let result = session.type(String(repeating: "a", count: 21))
        XCTAssertEqual(result.committed, String(repeating: "亜", count: 13))
        XCTAssertEqual(fake.learned, [])
    }

    func testCommitAllDoesNotLearn() {
        typeKanjiAsKatakana()
        XCTAssertEqual(session.commitAll().committed, "カンジ")
        XCTAssertEqual(fake.learned, [])
    }

    func testSwitchToLatinDoesNotLearn() {
        typeKanjiAsKatakana()
        _ = session.handle(.switchToLatin)
        XCTAssertEqual(fake.learned, [])
    }

    // MARK: - 取り消し

    func testBackspaceRightAfterEnterUndoesLearning() {
        typeKanjiAsKatakana()
        session.press(.enter)
        let result = session.handle(.backspace)
        XCTAssertFalse(result.handled)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testBackspaceAfterPunctuationUndoesOnlyOnSecondPress() {
        typeKanjiAsKatakana()
        session.press(.character("."))
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testBackspaceAfterDigitUndoesOnlyOnSecondPress() {
        typeKanjiAsKatakana()
        session.press(.character("1"))
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testBackspaceExactlyAtTheWindowEdgeUndoes() {
        typeKanjiAsKatakana()
        session.press(.enter)
        clock = clock.addingTimeInterval(15)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testBackspaceAfterPendingConsonantCommitUndoesOnlyOnSecondPress() {
        typeKanjiAsKatakana("kanjik")
        let result = session.handle(.enter)
        XCTAssertEqual(result.committed, "カンジk")
        XCTAssertEqual(fake.learned, [learned("かんじ", "カンジ")])
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testBackspaceAfterTabUndoesOnlyOnSecondPress() {
        typeKanjiAsKatakana()
        session.press(.tab)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testBackspaceAfterTheWindowDoesNotUndo() {
        typeKanjiAsKatakana()
        session.press(.enter)
        clock = clock.addingTimeInterval(16)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
    }

    func testBackspaceWithinTheWindowUndoes() {
        typeKanjiAsKatakana()
        session.press(.enter)
        clock = clock.addingTimeInterval(14)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testTypingAnotherCharacterForgetsTheCommit() {
        typeKanjiAsKatakana()
        session.press(.enter)
        session.press(.character("1"))
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
    }

    func testCommitAllForgetsTheCommit() {
        typeKanjiAsKatakana()
        session.press(.enter)
        _ = session.commitAll()
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
    }

    func testContextLostForgetsTheCommit() {
        typeKanjiAsKatakana()
        session.press(.enter)
        session.contextLost()
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
    }

    func testCommitOfFirstPartLeavingCompositionDoesNotArmUndo() {
        session.type("kanji")
        session.press(.left(shift: true))
        let first = session.handle(.enter)
        XCTAssertEqual(first.committed, "缶")
        XCTAssertEqual(first.markedString, "字")
        // 残りの入力中の文字は Backspace で消えるだけで、取り消さない
        let result = session.handle(.backspace)
        XCTAssertTrue(result.handled)
        XCTAssertNil(result.marked)
        XCTAssertEqual(fake.undoCount, 0)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
    }

    func testSecondBackspaceAfterUndoDoesNotUndoAgain() {
        typeKanjiAsKatakana()
        session.press(.enter)
        session.press(.backspace)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testSelectionCommitFollowedByBackspaceUndoes() {
        session.type("kanji")
        session.press(.space)
        XCTAssertEqual(session.handle(.enter).committed, "感じ")
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }
}
