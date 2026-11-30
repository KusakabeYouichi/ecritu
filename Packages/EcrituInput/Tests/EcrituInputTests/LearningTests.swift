import XCTest
@testable import EcrituInput

/// 入力中の確定の学習と、確定の直後の削除による取り消し(iPhone 版 3741 にそろえる)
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

    // MARK: - 学習する経路

    func testEnterLearnsReadingAndConversion() {
        session.type("kanji")
        XCTAssertEqual(session.handle(.enter).committed, "漢字")
        XCTAssertEqual(fake.learned, [learned("かんじ", "漢字")])
    }

    func testTabLearnsAndPassesTheKeyToTheHost() {
        session.type("kanji")
        let result = session.handle(.tab)
        XCTAssertEqual(result.committed, "漢字")
        XCTAssertFalse(result.handled)
        XCTAssertEqual(fake.learned, [learned("かんじ", "漢字")])
    }

    func testDigitCommitsAndLearns() {
        session.type("kanji")
        let result = session.handle(.character("1"))
        XCTAssertEqual(result.committed, "漢字")
        XCTAssertFalse(result.handled)
        XCTAssertEqual(fake.learned, [learned("かんじ", "漢字")])
    }

    func testPunctuationCommitsAndLearns() {
        session.type("kanji")
        XCTAssertEqual(session.handle(.character(".")).committed, "漢字。")
        XCTAssertEqual(fake.learned, [learned("かんじ", "漢字")])
    }

    func testSymbolSpellingCommitsAndLearns() {
        session.type("kanjiz")
        XCTAssertEqual(session.handle(.character("l")).committed, "漢字\u{2192}")
        XCTAssertEqual(fake.learned, [learned("かんじ", "漢字")])
    }

    func testKatakanaDisplayLearnsKatakana() {
        session.type("kanji")
        session.press(.toKatakana)
        XCTAssertEqual(session.handle(.enter).committed, "カンジ")
        XCTAssertEqual(fake.learned, [learned("かんじ", "カンジ")])
    }

    func testHiraganaDisplayDoesNotLearn() {
        session.type("kanji")
        session.press(.toHiragana)
        XCTAssertEqual(session.handle(.enter).committed, "かんじ")
        XCTAssertEqual(fake.learned, [])
    }

    func testReadingLeftAsKanaIsNotLearned() {
        fake.additionalRule = { reading in reading == "かんじ" ? ["かんじ", "漢字"] : nil }
        session.type("kanji")
        XCTAssertEqual(session.handle(.enter).committed, "かんじ")
        XCTAssertEqual(fake.learned, [])
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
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
        session.type("kanji")
        XCTAssertEqual(session.commitAll().committed, "漢字")
        XCTAssertEqual(fake.learned, [])
    }

    func testSwitchToLatinDoesNotLearn() {
        session.type("kanji")
        _ = session.handle(.switchToLatin)
        XCTAssertEqual(fake.learned, [])
    }

    // MARK: - 取り消し

    func testBackspaceRightAfterEnterUndoesLearning() {
        session.type("kanji")
        session.press(.enter)
        let result = session.handle(.backspace)
        XCTAssertFalse(result.handled)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testBackspaceAfterPunctuationUndoesOnlyOnSecondPress() {
        session.type("kanji")
        session.press(.character("."))
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testBackspaceAfterDigitUndoesOnlyOnSecondPress() {
        session.type("kanji")
        session.press(.character("1"))
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testBackspaceExactlyAtTheWindowEdgeUndoes() {
        session.type("kanji")
        session.press(.enter)
        clock = clock.addingTimeInterval(15)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testBackspaceAfterPendingConsonantCommitUndoesOnlyOnSecondPress() {
        session.type("kanjik")
        let result = session.handle(.enter)
        XCTAssertEqual(result.committed, "漢字k")
        XCTAssertEqual(fake.learned, [learned("かんじ", "漢字")])
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testBackspaceAfterTabUndoesOnlyOnSecondPress() {
        session.type("kanji")
        session.press(.tab)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    /// 確定する文字列は、学習(変換の結果を変える)より前の表示と同じ
    func testCommittedTextIsTheOneShownBeforeLearning() {
        let shown = session.type("kanji").markedString
        XCTAssertEqual(shown, "漢字")
        fake.additionalRule = { [unowned self] reading in
            reading == "かんじ" && !self.fake.learned.isEmpty ? ["幹事"] : nil
        }
        XCTAssertEqual(session.handle(.enter).committed, "漢字")
        XCTAssertEqual(fake.learned, [learned("かんじ", "漢字")])
    }

    func testBackspaceAfterTheWindowDoesNotUndo() {
        session.type("kanji")
        session.press(.enter)
        clock = clock.addingTimeInterval(16)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
    }

    func testBackspaceWithinTheWindowUndoes() {
        session.type("kanji")
        session.press(.enter)
        clock = clock.addingTimeInterval(14)
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 1)
    }

    func testTypingAnotherCharacterForgetsTheCommit() {
        session.type("kanji")
        session.press(.enter)
        session.press(.character("1"))
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
    }

    func testCommitAllForgetsTheCommit() {
        session.type("kanji")
        session.press(.enter)
        _ = session.commitAll()
        session.press(.backspace)
        XCTAssertEqual(fake.undoCount, 0)
    }

    func testContextLostForgetsTheCommit() {
        session.type("kanji")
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
        session.type("kanji")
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
