import XCTest
@testable import EcrituInput

/// 設計 5 章「状態機械」S1〜S60
final class InputSessionTests: XCTestCase {
    private var fake: FakeConversion!
    private var session: InputSession!

    override func setUp() {
        super.setUp()
        fake = FakeConversion()
        session = InputSession(conversion: fake)
    }

    private func learned(_ reading: String, _ candidate: String) -> FakeConversion.Learned {
        FakeConversion.Learned(reading: reading, candidate: candidate)
    }

    /// S3 の状態: kanji Space
    @discardableResult
    private func selectKanji() -> InputResult {
        session.type("kanji")
        return session.handle(.space)
    }

    /// S7 の状態: kanji ⇧←
    @discardableResult
    private func shrinkKanji() -> InputResult {
        session.type("kanji")
        return session.handle(.left(shift: true))
    }

    func testS01MarkedTextFollowsEachKey() {
        let expected = ["k", "か", "かn", "缶j", "漢字"]
        for (character, display) in zip("kanji", expected) {
            let result = session.handle(.character(character))
            XCTAssertEqual(result.markedString, display)
            XCTAssertEqual(result.committed, "")
            XCTAssertTrue(result.handled)
            if display == "かn" {
                XCTAssertEqual(result.marked?.segments, [segment("か", .converted), segment("n", .raw)])
            }
        }
    }

    // ライヴ変換の表示をそのまま確定したときは学習しない(ユーザ指定 2026-12-01)
    func testS02EnterCommitsBestWithoutLearning() {
        session.type("kanji")
        let result = session.handle(.enter)
        XCTAssertEqual(result.committed, "漢字")
        XCTAssertNil(result.marked)
        XCTAssertEqual(fake.learned, [])
    }

    func testS03SpaceSelectsSecondCandidate() {
        let result = selectKanji()
        XCTAssertEqual(result.marked?.segments, [segment("感じ", .target)])
        XCTAssertEqual(result.candidates, CandidateList(items: ["漢字", "感じ", "幹事"], selectedIndex: 1))
    }

    func testS04SpaceMovesToNextCandidateAndWraps() {
        selectKanji()
        XCTAssertEqual(session.handle(.space).candidates?.selectedIndex, 2)
        XCTAssertEqual(session.handle(.space).candidates?.selectedIndex, 0)
    }

    func testS05UpMovesToPreviousCandidateAndWraps() {
        selectKanji()
        XCTAssertEqual(session.handle(.up).candidates?.selectedIndex, 0)
        XCTAssertEqual(session.handle(.up).candidates?.selectedIndex, 2)
    }

    func testS06EnterInSelectionCommitsAndLearns() {
        selectKanji()
        let result = session.handle(.enter)
        XCTAssertEqual(result.committed, "感じ")
        XCTAssertEqual(fake.learned, [learned("かんじ", "感じ")])
        XCTAssertNil(result.marked)
    }

    func testS07ShiftLeftTargetsAllButLastCharacter() {
        let result = shrinkKanji()
        XCTAssertEqual(result.marked?.segments, [segment("缶", .target), segment("字", .converted)])
        XCTAssertEqual(result.candidates, CandidateList(items: ["缶", "感"], selectedIndex: 0))
        XCTAssertTrue(fake.calls.contains(FakeConversion.Call(reading: "じ", precedingText: "缶")))
    }

    func testS08EnterOnShrunkTargetLeavesRestComposing() {
        shrinkKanji()
        let first = session.handle(.enter)
        XCTAssertEqual(first.committed, "缶")
        XCTAssertEqual(fake.learned, [learned("かん", "缶")])
        XCTAssertEqual(first.markedString, "字")
        XCTAssertNil(first.candidates)

        let second = session.handle(.enter)
        XCTAssertEqual(second.committed, "字")
        XCTAssertEqual(fake.learned, [learned("かん", "缶")])
    }

    func testS09ShrinkStopsAtOneCharacter() {
        shrinkKanji()
        let once = session.handle(.left(shift: true))
        XCTAssertEqual(once.marked?.segments.first, segment("か", .target))
        XCTAssertEqual(once.candidates, CandidateList(items: ["か"], selectedIndex: 0))

        let twice = session.handle(.left(shift: true))
        XCTAssertEqual(twice.marked?.segments.first, segment("か", .target))
        XCTAssertEqual(twice.candidates, CandidateList(items: ["か"], selectedIndex: 0))
    }

    func testS10ExtendStopsAtWholeText() {
        shrinkKanji()
        let expected = CandidateList(items: ["漢字", "感じ", "幹事"], selectedIndex: 0)
        XCTAssertEqual(session.handle(.right(shift: true)).candidates, expected)
        let again = session.handle(.right(shift: true))
        XCTAssertEqual(again.candidates, expected)
        XCTAssertEqual(again.marked?.segments, [segment("漢字", .target)])
    }

    func testS11DigitCommitsAndPassesThrough() {
        session.type("kanji")
        let result = session.handle(.character("3"))
        XCTAssertEqual(result.committed, "漢字")
        XCTAssertFalse(result.handled)
        XCTAssertNil(result.marked)
    }

    func testS12DigitPassesAndBecomesPrecedingText() {
        let digit = session.handle(.character("3"))
        XCTAssertFalse(digit.handled)
        XCTAssertEqual(digit.committed, "")
        XCTAssertEqual(session.type("ko").markedString, "個")
    }

    func testS13CommaAndPeriodCommitWithJapanesePunctuation() {
        session.type("kanji")
        let comma = session.handle(.character(","))
        XCTAssertEqual(comma.committed, "漢字、")
        XCTAssertTrue(comma.handled)

        session.type("kanji")
        let period = session.handle(.character("."))
        XCTAssertEqual(period.committed, "漢字。")
        XCTAssertTrue(period.handled)
    }

    // S65: 空の状態で z に続けて h j k l → 矢印をそのまま確定。未確定は残らない
    func testS65ZThenHJKLCommitsArrowWhenEmpty() {
        let cases: [(Character, String)] = [("h", "\u{2190}"), ("j", "\u{2193}"), ("k", "\u{2191}"), ("l", "\u{2192}")]
        for (key, arrow) in cases {
            let first = session.handle(.character("z"))
            XCTAssertEqual(first.committed, "")
            XCTAssertEqual(first.marked?.segments.map(\.text).joined(), "z")
            let second = session.handle(.character(key))
            XCTAssertEqual(second.committed, arrow)
            XCTAssertTrue(second.handled)
            XCTAssertNil(second.marked)
        }
    }

    // S66: 入力中なら、表示中の文字列に続けて矢印を 1 つの結果で確定(対応のある記号と同じ。ライヴ変換の表示は学習しない)
    func testS66ArrowAfterComposingCommitsDisplayedTextAndArrow() {
        session.type("kanjiz")
        let result = session.handle(.character("l"))
        XCTAssertEqual(result.committed, "漢字\u{2192}")
        XCTAssertTrue(result.handled)
        XCTAssertNil(result.marked)
        XCTAssertEqual(fake.learned, [])
    }

    // S68: z に続けて . , / - → … ‥ ・ 〜 をそのまま確定(句読点や ー にならない)
    func testS68ZThenPunctuationCommitsEllipsisAndOthers() {
        let cases: [(Character, String)] = [(".", "\u{2026}"), (",", "\u{2025}"), ("/", "\u{30FB}"), ("-", "\u{301C}")]
        for (key, symbol) in cases {
            _ = session.handle(.character("z"))
            let result = session.handle(.character(key))
            XCTAssertEqual(result.committed, symbol, String(key))
            XCTAssertTrue(result.handled, String(key))
            XCTAssertNil(result.marked, String(key))
        }
    }

    // S69: 入力中の z. は、表示中の文字列に続けて … を確定する。z を挟まない . は今までどおり 。
    func testS69EllipsisAfterComposingAndPlainPeriodUnchanged() {
        session.type("kanjiz")
        let ellipsis = session.handle(.character("."))
        XCTAssertEqual(ellipsis.committed, "漢字\u{2026}")
        XCTAssertNil(ellipsis.marked)

        session.type("kanji")
        let period = session.handle(.character("."))
        XCTAssertEqual(period.committed, "漢字。")
    }

    // S67: 矢印の直後は空の状態に戻っていて、続きは新しい読みになる
    func testS67TypingContinuesAfterArrow() {
        session.type("zl")
        let result = session.type("ka")
        XCTAssertEqual(result.committed, "")
        XCTAssertEqual(result.marked?.segments.map(\.text).joined(), "か")
    }

    // S70: 空の状態で z に続けて Space → 記号の一覧を開く。何も確定せず、未確定も残らない
    func testS70ZThenSpaceOpensSymbolPaletteWithoutCommitOrMarkedText() {
        session.type("z")
        let result = session.handle(.space)
        XCTAssertTrue(result.handled)
        XCTAssertTrue(result.opensSymbolPalette)
        XCTAssertEqual(result.committed, "")
        XCTAssertNil(result.marked)
        XCTAssertNil(result.candidates)
    }

    // S71: z に続けて Space の後は空の状態に戻っていて、続きは新しい読みになる(z は残らない)
    func testS71TypingAfterZSpaceStartsNewReading() {
        session.type("z")
        session.handle(.space)
        let result = session.type("ka")
        XCTAssertEqual(result.committed, "")
        XCTAssertEqual(result.markedString, "か")
        XCTAssertFalse(result.opensSymbolPalette)
    }

    // S72: 入力中の z に続けて Space → 記号の一覧を開き、z だけを消して読みのライヴ変換を残す。何も確定しない
    func testS72ZSpaceWhileComposingKeepsLiveConversionAndDropsZ() {
        session.type("kanz")
        let result = session.handle(.space)
        XCTAssertTrue(result.handled)
        XCTAssertTrue(result.opensSymbolPalette)
        XCTAssertEqual(result.committed, "")
        XCTAssertEqual(result.marked?.segments, [segment("缶", .converted)])
        XCTAssertNil(result.candidates)
    }

    // S73: S72 の後の Enter は、残した読みのライヴ変換を確定する
    func testS73EnterAfterZSpaceWhileComposingCommitsRemainingReading() {
        session.type("kanz")
        session.handle(.space)
        let result = session.handle(.enter)
        XCTAssertEqual(result.committed, "缶")
        XCTAssertNil(result.marked)
    }

    // S74: z で終わらない読みの Space は今までどおり選択へ入り、記号の一覧は開かない
    func testS74SpaceWithoutZStillSelects() {
        session.type("kan")
        let result = session.handle(.space)
        XCTAssertFalse(result.opensSymbolPalette)
        XCTAssertEqual(result.candidates, CandidateList(items: ["缶", "感"], selectedIndex: 1))
    }

    func testS14MappedSymbolsCommitWhenEmpty() {
        let cases: [(Character, String)] = [(",", "、"), (".", "。"), ("[", "『"), ("]", "』"), ("{", "「"), ("}", "」"), ("/", "・"), ("~", "\u{301C}")]
        for (key, expected) in cases {
            let result = session.handle(.character(key))
            XCTAssertEqual(result.committed, expected, String(key))
            XCTAssertTrue(result.handled, String(key))
        }
    }

    func testS15OtherKeysPassWhenEmpty() {
        let keys: [KeyInput] = [.character("!"), .character("?"), .character("("),
                                .character("'"), .character("3"), .space]
        for key in keys {
            let result = session.handle(key)
            XCTAssertFalse(result.handled, "\(key)")
            XCTAssertEqual(result.committed, "", "\(key)")
        }
    }

    // 先頭の『-』: 直前が数字・ラテン文字・記号・空白・行の先頭なら - のまま、それ以外は ー で入力を始める(ユーザ指定 2026-12-01)
    func testLeadingHyphenStartsChoonWhenNothingPrecedes() {
        let result = session.handle(.character("-"))
        XCTAssertTrue(result.handled)
        XCTAssertEqual(result.markedString, "ー")
        XCTAssertEqual(session.type("ka").markedString, "ーか")
    }

    func testLeadingHyphenAfterKanaIsChoon() {
        session.type("ka")
        session.press(.enter)
        XCTAssertEqual(session.handle(.character("-")).markedString, "ー")
    }

    func testLeadingHyphenAfterDigitOrLatinPasses() {
        for prefix in ["03", "A1"] {
            let fresh = InputSession(conversion: FakeConversion())
            fresh.type(prefix)
            let result = fresh.handle(.character("-"))
            XCTAssertFalse(result.handled, prefix)
            XCTAssertNil(result.marked, prefix)
            XCTAssertEqual(result.committed, "", prefix)
        }
    }

    func testLeadingHyphenAfterLatinModeTextPasses() {
        session.press(.switchToLatin)
        session.type("mail")
        session.press(.switchToJapanese)
        XCTAssertFalse(session.handle(.character("-")).handled)
    }

    // 記号・空白・ASCII でないラテン文字の後と、行の先頭でも - のまま。日本語の記号の後は ー(ユーザ指定 2026-12-21)
    func testLeadingHyphenPassesAfterSymbolSpaceLatinAndAtLineStart() {
        for preceding in ["(", "1 +", "1 ", "café", "x\n", ""] {
            let fresh = InputSession(conversion: FakeConversion())
            fresh.contextLost(restoring: preceding)
            XCTAssertFalse(fresh.handle(.character("-")).handled, preceding.debugDescription)
        }
        for preceding in ["これは", "、", "「", "ー", "・"] {
            let fresh = InputSession(conversion: FakeConversion())
            fresh.contextLost(restoring: preceding)
            XCTAssertEqual(fresh.handle(.character("-")).markedString, "ー", preceding)
        }
        // 読めない入力欄(nil)は分からないので ー
        let unknown = InputSession(conversion: FakeConversion())
        unknown.contextLost(restoring: nil)
        XCTAssertEqual(unknown.handle(.character("-")).markedString, "ー")
    }

    // 入力欄から読み直した手前の字で決める(クリックで動いた後)。未確定があるときは置き換えない
    func testRefreshPrecedingTextDecidesLeadingHyphen() {
        session.type("ko")
        session.press(.enter)
        session.refreshPrecedingText("abc")
        XCTAssertFalse(session.handle(.character("-")).handled)
        session.refreshPrecedingText("かな")
        XCTAssertEqual(session.handle(.character("-")).markedString, "ー")
        session.refreshPrecedingText("abc")
        XCTAssertEqual(session.type("ka").markedString, "ーか")
    }

    // Enter で改行した後は行の先頭(かなを確定した Enter は改行しないので ー のまま: testLeadingHyphenAfterKanaIsChoon)
    func testLeadingHyphenPassesAfterNewlineEnter() {
        session.press(.enter)
        XCTAssertFalse(session.handle(.character("-")).handled)
        let latin = InputSession(conversion: FakeConversion())
        latin.press(.switchToLatin)
        latin.type("abc")
        latin.press(.enter)
        latin.press(.switchToJapanese)
        XCTAssertFalse(latin.handle(.character("-")).handled)
    }

    // 大文字で始めたラテン文字の連なりの中の『-』は打ったとおり(COVID-19)
    func testHyphenInLatinRunStaysAsTyped() {
        session.type("COVID")
        XCTAssertEqual(session.handle(.character("-")).markedString, "COVID-")
        XCTAssertEqual(session.handle(.character("1")).committed, "COVID-")
    }

    func testLeadingHyphenIsChoonOnceTheCursorMayHaveMoved() {
        for key in [KeyInput.backspace, .left(shift: false)] {
            let fresh = InputSession(conversion: FakeConversion())
            fresh.press(.switchToLatin)
            fresh.type("abc")
            fresh.press(key)
            fresh.press(.switchToJapanese)
            XCTAssertEqual(fresh.handle(.character("-")).markedString, "ー", "\(key)")
        }
        session.type("03")
        _ = session.commitAll()
        XCTAssertEqual(session.handle(.character("-")).markedString, "ー")
    }

    // 数字の直後の . と / は通す(3.5、1/2)。, は未確定に置いて次のキーで決める(testS72〜)
    func testS16SymbolsAfterDigitArePassedThrough() {
        for sequence in ["3.5", "3/"] {
            let fresh = InputSession(conversion: FakeConversion())
            for character in sequence {
                let result = fresh.handle(.character(character))
                XCTAssertFalse(result.handled, "\(sequence) \(character)")
                XCTAssertEqual(result.committed, "", "\(sequence) \(character)")
            }
        }
    }

    // 数字の直後の , は未確定に置く(ユーザ指定 2026-12-12)。数字が続けば , のまま(39,800)
    func testS72CommaAfterDigitIsHeldAndStaysBeforeDigit() {
        XCTAssertFalse(session.type("39").handled)
        let comma = session.handle(.character(","))
        XCTAssertTrue(comma.handled)
        XCTAssertEqual(comma.committed, "")
        XCTAssertEqual(comma.markedString, ",")
        let digit = session.handle(.character("8"))
        XCTAssertEqual(digit.committed, ",")
        XCTAssertFalse(digit.handled, "数字はそのまま通す")
        XCTAssertNil(digit.marked)
        // 続けて , を打っても同じ(1,234,567)
        session.type("00")
        XCTAssertEqual(session.handle(.character(",")).markedString, ",")
    }

    // もう一度 , を打つと 、 にする(1、2、)
    func testS73SecondCommaAfterDigitBecomesTouten() {
        session.type("1")
        session.press(.character(","))
        let second = session.handle(.character(","))
        XCTAssertEqual(second.committed, "、")
        XCTAssertNil(second.marked)
        // 、 の後の数字はそのまま通り、続く , もまた未確定に置く
        XCTAssertFalse(session.handle(.character("2")).handled)
        XCTAssertEqual(session.handle(.character(",")).markedString, ",")
    }

    // 数字以外の字が続けば 、 にして、その字を続ける(1,そして → 1、そして / 4,Mac → 4、Mac)
    func testS74LetterAfterDigitCommaMakesTouten() {
        session.type("1")
        session.press(.character(","))
        let letter = session.handle(.character("s"))
        XCTAssertEqual(letter.committed, "、")
        XCTAssertEqual(letter.markedString, "s")

        let fresh = InputSession(conversion: FakeConversion())
        fresh.type("4")
        fresh.press(.character(","))
        let bracket = fresh.handle(.character("{"))
        XCTAssertEqual(bracket.committed, "、「")
    }

    // Enter・Space は見えている , のまま確定。Space は空白として通す。削除は , を消す。クリックなどでの確定も ,
    func testS75OtherKeysAfterDigitComma() {
        session.type("3")
        session.press(.character(","))
        let enter = session.handle(.enter)
        XCTAssertEqual(enter.committed, ",")
        XCTAssertTrue(enter.handled)

        let spaced = InputSession(conversion: FakeConversion())
        spaced.type("3")
        spaced.press(.character(","))
        let space = spaced.handle(.space)
        XCTAssertEqual(space.committed, ",")
        XCTAssertFalse(space.handled)

        let deleted = InputSession(conversion: FakeConversion())
        deleted.type("3")
        deleted.press(.character(","))
        let backspace = deleted.handle(.backspace)
        XCTAssertTrue(backspace.handled)
        XCTAssertEqual(backspace.committed, "")
        XCTAssertNil(backspace.marked)

        let clicked = InputSession(conversion: FakeConversion())
        clicked.type("3")
        clicked.press(.character(","))
        XCTAssertEqual(clicked.commitAll().committed, ",")
    }

    // 数字の直後でなければ今までどおり 、
    func testS76CommaNotAfterDigitIsTouten() {
        XCTAssertEqual(session.handle(.character(",")).committed, "、")
    }

    func testS17HyphenExtendsReading() {
        session.type("ko")
        let result = session.handle(.character("-"))
        XCTAssertEqual(result.markedString, "こー")
        XCTAssertEqual(result.committed, "")
    }

    func testS18KatakanaOverrideCommitsAndLearnsKatakana() {
        session.type("kanji")
        XCTAssertEqual(session.handle(.toKatakana).marked?.segments, [segment("カンジ", .raw)])
        XCTAssertEqual(session.handle(.enter).committed, "カンジ")
        XCTAssertEqual(fake.learned, [learned("かんじ", "カンジ")])
    }

    func testS19HiraganaOverrideCommitsWithoutLearning() {
        session.type("kanji")
        session.press(.toHiragana)
        XCTAssertEqual(session.handle(.enter).committed, "かんじ")
        XCTAssertEqual(fake.learned, [])
    }

    func testS20EscapeShowsHiraganaAndRepeatsHarmlessly() {
        session.type("kanji")
        XCTAssertEqual(session.handle(.escape).markedString, "かんじ")
        let again = session.handle(.escape)
        XCTAssertEqual(again.markedString, "かんじ")
        XCTAssertEqual(again.committed, "")
        XCTAssertTrue(again.handled)
    }

    // ⌃K の後に続けて打つと、カタカナにした部分はカタカナのまま残る(前はひらがなに戻っていた。ユーザ報告 2026-12-07。S67 も)
    func testS21TypingAfterKatakanaOverrideKeepsKatakana() {
        session.type("kanji")
        session.press(.toKatakana)
        XCTAssertEqual(session.handle(.character("a")).markedString, "カンジあ")
    }

    func testS22BackspaceOnlyClearsOverride() {
        session.type("kanji")
        session.press(.toKatakana)
        XCTAssertEqual(session.handle(.backspace).markedString, "漢字")
    }

    func testS23BackspaceDeletesOneCharacter() {
        session.type("kanji")
        XCTAssertEqual(session.handle(.backspace).markedString, "缶")
    }

    // 設定 M.1 がオン: 最初の削除で全体をかなに戻して末尾の 1 字を消し、次からかなのまま 1 字ずつ消す
    func testBackspaceShowsKanaAndDeletesWhenEnabled() {
        session.backspaceRevertsToKana = true
        session.type("kanji")
        var result = session.handle(.backspace)
        XCTAssertEqual(result.markedString, "かん")
        XCTAssertNil(result.pendingConversion)
        XCTAssertEqual(session.handle(.backspace).markedString, "か")
        result = session.handle(.backspace)
        XCTAssertNil(result.marked)
        XCTAssertTrue(result.handled)
        // 空になった後はホストの削除に任せ、次に打つと普通に変換する
        XCTAssertFalse(session.handle(.backspace).handled)
        session.type("kanji")
        XCTAssertEqual(session.handle(.enter).committed, "漢字")
    }

    // かなに戻した後: 続けて打つと変換に戻る、Space で候補、Enter でかなのまま確定
    func testAfterBackspaceShowsKana() {
        func deleted() -> InputSession {
            let fresh = InputSession(conversion: FakeConversion())
            fresh.backspaceRevertsToKana = true
            fresh.type("kanjiji")
            XCTAssertEqual(fresh.handle(.backspace).markedString, "かんじ")
            return fresh
        }
        XCTAssertEqual(deleted().handle(.enter).committed, "かんじ")
        XCTAssertEqual(deleted().handle(.space).candidates?.items.first, "漢字")
        let typed = deleted()
        typed.press(.backspace)
        typed.type("ji")
        XCTAssertEqual(typed.handle(.enter).committed, "漢字")
    }

    // 候補を選んでいるとき・カタカナやラテン文字の表示にしたときも、かなに戻して 1 字消す
    func testBackspaceFromOtherConversionsShowsKanaAndDeletes() {
        for key in [KeyInput.space, .toKatakana, .toLatin, .toHiragana, .escape] {
            let fresh = InputSession(conversion: FakeConversion())
            fresh.backspaceRevertsToKana = true
            fresh.type("kanji")
            fresh.press(key)
            let result = fresh.handle(.backspace)
            XCTAssertEqual(result.markedString, "かん", "\(key)")
            XCTAssertNil(result.candidates, "\(key)")
            XCTAssertEqual(fresh.handle(.backspace).markedString, "か", "\(key)")
        }
    }

    // 打ちかけの子音は子音だけ、ラテン文字の語は 1 字消す。1 字だけを選んでいるときは空になる
    func testBackspaceShowingKanaOnPendingLatinAndSingleKana() {
        func afterBackspace(_ keys: String, then key: KeyInput? = nil) -> InputResult {
            let fresh = InputSession(conversion: FakeConversion())
            fresh.backspaceRevertsToKana = true
            fresh.type(keys)
            if let key { fresh.press(key) }
            return fresh.handle(.backspace)
        }
        XCTAssertEqual(afterBackspace("kanjik").markedString, "かんじ")
        XCTAssertEqual(afterBackspace("Chardonnay").markedString, "Chardonna")
        let emptied = afterBackspace("ka", then: .space)
        XCTAssertNil(emptied.marked)
        XCTAssertNil(emptied.candidates)
        XCTAssertTrue(emptied.handled)
    }

    func testS24BackspaceToEmptyClearsMarked() {
        session.type("k")
        let result = session.handle(.backspace)
        XCTAssertNil(result.marked)
        XCTAssertTrue(result.handled)
        XCTAssertEqual(result.committed, "")
    }

    func testS25EditingKeysPassWhenEmpty() {
        let keys: [KeyInput] = [.backspace, .enter, .left(shift: false), .tab, .escape]
        for key in keys {
            let result = session.handle(key)
            XCTAssertFalse(result.handled, "\(key)")
            XCTAssertEqual(result.committed, "", "\(key)")
        }
    }

    // 大文字で始めた連なりは、ローマ字として読めればカタカナ、読めなければラテン文字(ユーザ指定 2026-12-07)。
    // [I] で イ、[II] で イイ、[IIJ] で イイJ(確定すると IIJ)、[IIJE] で イイジェ
    func testS26RunStartedWithUppercaseIsKatakanaOrLatin() {
        XCTAssertEqual(session.type("I").markedString, "イ")
        XCTAssertEqual(session.type("I").markedString, "イイ")
        XCTAssertEqual(session.type("J").markedString, "イイJ")
        XCTAssertEqual(session.type("E").markedString, "イイジェ")
        session.press(.escape)
        session.press(.enter)

        session.type("IIJ")
        XCTAssertEqual(session.press(.enter).committed, "IIJ")

        // 読めなくなったところでラテン文字に変わる(頭だけ大文字なので、続けて小文字で打った音もカタカナ)
        XCTAssertEqual(session.type("App").markedString, "アッp")
        XCTAssertEqual(session.type("l").markedString, "Appl")
        XCTAssertEqual(session.type("e").markedString, "Apple")
        XCTAssertEqual(session.press(.enter).committed, "Apple")
    }

    // ラテン文字の連なりは Space で確定して空白を入れる。カタカナなら変換へ進む
    func testS28SpaceCommitsLatinRunAndPassesTheSpace() {
        session.type("Apple")
        let space = session.handle(.space)
        XCTAssertFalse(space.handled)
        XCTAssertEqual(space.committed, "Apple")
        XCTAssertNil(space.marked)
        XCTAssertEqual(session.type("ka").markedString, "か")
        session.press(.enter)

        // 打ちかけが残ってラテン文字になるもの
        session.type("IIJ")
        XCTAssertEqual(session.handle(.space).committed, "IIJ")

        session.type("KIMONO")
        XCTAssertTrue(session.handle(.space).handled)
    }

    // 入力中に打ち始めた連なりがラテン文字になったら、その前を変換して確定し、連なりだけを未確定に残す
    func testS29LatinRunWhileComposingCommitsTextBefore() {
        session.type("kanjiApp")
        let result = session.type("l")
        XCTAssertEqual(result.committed, "漢字")
        XCTAssertEqual(result.markedString, "Appl")
        session.type("e")
        XCTAssertEqual(session.press(.enter).committed, "Apple")
    }

    // 小文字の後の大文字から新しい連なり。前の連なりがラテン文字なら、そこまでを確定する(MacBook)
    func testS30NewRunAfterLowercaseCommitsLatinRunBefore() {
        session.type("Mac")
        let result = session.handle(.character("B"))
        XCTAssertEqual(result.committed, "Mac")
        session.type("ook")
        XCTAssertEqual(session.press(.enter).committed, "Book")

        // 前の連なりがカタカナなら続ける
        session.type("KIMONOwoAKA")
        XCTAssertEqual(session.press(.escape).markedString, "キモノをアカ")
    }

    // 大文字を 2 字以上続けたラテン文字の語の後の小文字は、かなになったところで語を確定してひらがなの入力に戻る
    // (OKdesita → OKでした)。かなにならない小文字(PDFs の s)は語に付けたまま(ユーザ指定 2026-12-21)
    func testS32LowercaseAfterUppercaseWordReturnsToKanaWhenItReadsAsKana() {
        XCTAssertEqual(session.type("OKd").markedString, "OKd")
        let split = session.type("e")
        XCTAssertEqual(split.committed, "OK")
        XCTAssertEqual(split.markedString, "で")
        XCTAssertEqual(session.press(.enter).committed, "で")

        session.type("PDFkanji")
        XCTAssertEqual(session.press(.enter).committed, "漢字")

        session.type("PDFs")
        let space = session.handle(.space)
        XCTAssertEqual(space.committed, "PDFs")
        XCTAssertFalse(space.handled)

        session.type("URLs")
        XCTAssertEqual(session.press(.enter).committed, "URLs")

        // かなにならない小文字の後でかなになったら、そこで分ける(PDFsno → PDFs と の)
        XCTAssertEqual(session.type("PDFsn").markedString, "PDFsn")
        let afterS = session.type("o")
        XCTAssertEqual(afterS.committed, "PDFs")
        XCTAssertEqual(afterS.markedString, "の")
        session.press(.enter)

        // ローマ字として読める大文字の語(KIMONO)は今までどおりカタカナで、続く小文字はひらがな
        session.type("KIMONOwo")
        XCTAssertEqual(session.press(.escape).markedString, "キモノを")
    }

    // 頭だけ大文字のラテン文字の語(Chardonnay)は小文字が続いても分けず、Shift の単独打鍵で確定してひらがなに戻る(ユーザ指定 2026-12-21)
    func testS33ShiftTapCommitsCapitalizedLatinWordWithoutSpace() {
        XCTAssertEqual(session.type("Chardonnaydesu").markedString, "Chardonnaydesu")
        session.press(.enter)
        session.type("Chardonnay")
        let tap = session.handle(.shiftTap)
        XCTAssertTrue(tap.handled)
        XCTAssertEqual(tap.committed, "Chardonnay")
        XCTAssertNil(tap.marked)
        XCTAssertEqual(session.type("kanji").markedString, "漢字")
        XCTAssertEqual(session.press(.enter).committed, "漢字")

        // かな・カタカナの入力中は何もしない
        session.type("kanji")
        let onKana = session.handle(.shiftTap)
        XCTAssertEqual(onKana.committed, "")
        XCTAssertEqual(onKana.markedString, "漢字")
        session.press(.enter)
        session.type("Yamada")
        XCTAssertEqual(session.handle(.shiftTap).committed, "")
        session.press(.enter)

        // 何も打っていないときは通す
        XCTAssertFalse(session.handle(.shiftTap).handled)
    }

    // 読めない字を削除キーで消しても、見えていたラテン文字のまま残る。続けて打つか ⌃K でカタカナになる(ユーザ指定 2027-01-03)
    func testS31BackspaceKeepsLatinUntilNextKey() {
        session.type("KIMOQ")
        XCTAssertEqual(session.handle(.escape).markedString, "KIMOQ")
        session.press(.backspace)
        session.press(.backspace)
        XCTAssertEqual(session.press(.escape).markedString, "KIMO")
        XCTAssertEqual(session.press(.toKatakana).markedString, "キモ")
        session.press(.backspace)
        XCTAssertEqual(session.type("NO").markedString, "キモノ")
    }

    // 入力中の大文字(Shift)は確定せず、カタカナの音として未確定に足す(ユーザ指定 2026-12-07)
    func testS27UppercaseWhileComposingAddsKatakana() {
        session.type("kanji")
        let upper = session.handle(.character("A"))
        XCTAssertEqual(upper.committed, "")
        XCTAssertTrue(upper.handled)
        XCTAssertEqual(upper.markedString, "かんじア")
        XCTAssertEqual(fake.calls.last?.reading, "かんじア")

        let lower = session.handle(.character("b"))
        XCTAssertTrue(lower.handled)
        XCTAssertEqual(lower.markedString, "かんじアb")
    }

    // 変換には、Shift で打ったカタカナを含む未確定の文字列をそのまま渡す(カタカナのまま 1 語にするのは変換の側)
    func testS64KatakanaTypedWithShiftIsPassedToConversionAsTyped() {
        session.type("kokodehaKIMONOwo")
        XCTAssertEqual(fake.calls.last?.reading, "ここではキモノを")
        // 選択の対象を縮めても、カタカナはカタカナのまま渡す
        session.press(.left(shift: true))
        XCTAssertTrue(fake.calls.contains { $0.reading == "ここではキモノ" }, "\(fake.calls)")
    }

    // Escape は打ったとおり(カタカナはカタカナ)、⌃J はひらがな、⌃K はカタカナ
    func testS65OverridesWithKatakanaTypedWithShift() {
        session.type("koKO")
        XCTAssertEqual(session.press(.escape).markedString, "こコ")
        XCTAssertEqual(session.press(.toHiragana).markedString, "ここ")
        XCTAssertEqual(session.press(.toKatakana).markedString, "ココ")
        XCTAssertEqual(session.press(.enter).committed, "ココ")
    }

    // ⌃K・⌃J の後に続けて打つと、変えた表記のまま未確定に残す(kimono ⌃K ga で キモノが。ユーザ報告 2026-12-07)
    func testS67TypingAfterOverrideKeepsTheOverriddenForm() {
        session.type("kimono")
        session.press(.toKatakana)
        session.type("ga")
        XCTAssertEqual(fake.calls.last?.reading, "キモノが")
        XCTAssertEqual(session.press(.escape).markedString, "キモノが")

        session.press(.enter)
        session.type("koKO")
        session.press(.toHiragana)
        session.type("no")
        XCTAssertEqual(fake.calls.last?.reading, "ここの")
    }

    // 打ちかけの大文字は大文字で見せる
    func testS66ShiftedPendingIsShownAsTyped() {
        XCTAssertEqual(session.type("koK").markedString, "子K")
    }

    // ⌃; は打ったとおりのラテン文字(Apple の日本語入力と同じ)
    func testS68ControlSemicolonShowsTypedLatinAndCommitsIt() {
        session.type("apple")
        XCTAssertEqual(session.press(.toLatin).markedString, "apple")
        XCTAssertEqual(session.press(.enter).committed, "apple")
        XCTAssertTrue(fake.learned.isEmpty)

        session.type("koK")
        XCTAssertEqual(session.press(.toLatin).markedString, "koK")
        // 削除キーで上書きをやめる(Escape で打ったとおりのかなを見る)
        session.press(.backspace)
        XCTAssertEqual(session.press(.escape).markedString, "こK")
    }

    // ⌃; の後に続けて打つと、ラテン文字を確定してから打った字を扱う(ラテン文字は未確定に残さない)
    func testS69TypingAfterControlSemicolonCommitsLatinFirst() {
        session.type("kimono")
        session.press(.toLatin)
        XCTAssertEqual(session.handle(.character("g")).committed, "kimono")
        session.press(.character("a"))
        XCTAssertEqual(session.press(.escape).markedString, "が")
    }

    func testS70ControlSemicolonWhenEmptyPassesKey() {
        XCTAssertFalse(session.handle(.toLatin).handled)
    }

    // 選択中の ⌃; は、対象を戻して打ったとおりにする
    func testS71ControlSemicolonWhileSelectingShowsTypedLatin() {
        session.type("kanji")
        session.press(.space)
        XCTAssertEqual(session.press(.toLatin).markedString, "kanji")
    }

    func testS32EnterFlushesTrailingN() {
        session.type("kan")
        XCTAssertEqual(session.handle(.enter).committed, "缶")
    }

    func testS33EnterKeepsOtherPending() {
        session.type("kank")
        XCTAssertEqual(session.handle(.enter).committed, "缶k")
    }

    func testS34DigitPicksCandidateOnPage() {
        selectKanji()
        let result = session.handle(.character("3"))
        XCTAssertEqual(result.committed, "幹事")
        XCTAssertEqual(fake.learned, [learned("かんじ", "幹事")])
        XCTAssertNil(result.marked)
        XCTAssertTrue(result.handled)
    }

    func testS35DigitWithoutCandidateAndZeroDoNothing() {
        selectKanji()
        for digit: Character in ["4", "0"] {
            let result = session.handle(.character(digit))
            XCTAssertTrue(result.handled, String(digit))
            XCTAssertEqual(result.committed, "", String(digit))
            XCTAssertEqual(result.candidates?.selectedIndex, 1, String(digit))
        }
    }

    func testS36DigitPicksFromSecondPage() {
        session.type("sa")
        session.press(.space)
        var result = session.handle(.down)
        for _ in 1..<8 {
            result = session.handle(.down)
        }
        XCTAssertEqual(result.candidates?.selectedIndex, 9)
        XCTAssertEqual(session.handle(.character("2")).committed, "瑳")
    }

    func testS37LetterCommitsSelectionThenStartsReading() {
        selectKanji()
        let result = session.handle(.character("a"))
        XCTAssertEqual(result.committed, "感じ")
        XCTAssertEqual(fake.learned, [learned("かんじ", "感じ")])
        XCTAssertEqual(result.markedString, "亜")
    }

    func testS38SymbolCommitsSelectionAndRestInOneResult() {
        shrinkKanji()
        let result = session.handle(.character(","))
        XCTAssertEqual(result.committed, "缶字、")
        // 学習するのは選択した対象だけ。残りの入力中の表示(ライヴ変換)は学習しない
        XCTAssertEqual(fake.learned, [learned("かん", "缶")])
    }

    // 確定した 感じ の後なので、先頭の『-』の決まりで ー の入力を始める(2026-12-01 までは - を通していた)
    func testS39HyphenAfterWholeSelectionCommitsAndStartsChoon() {
        selectKanji()
        let result = session.handle(.character("-"))
        XCTAssertEqual(result.committed, "感じ")
        XCTAssertEqual(fake.learned, [learned("かんじ", "感じ")])
        XCTAssertTrue(result.handled)
        XCTAssertEqual(result.markedString, "ー")
    }

    func testS40HyphenAfterShrunkSelectionExtendsRest() {
        shrinkKanji()
        let result = session.handle(.character("-"))
        XCTAssertEqual(result.committed, "缶")
        XCTAssertEqual(fake.learned, [learned("かん", "缶")])
        XCTAssertEqual(result.markedString, "じー")
        XCTAssertTrue(result.handled)
    }

    func testS41EscapeAndBackspaceReturnToComposing() {
        for key in [KeyInput.escape, .backspace] {
            let fresh = InputSession(conversion: FakeConversion())
            fresh.type("kanji")
            fresh.press(.space)
            let result = fresh.handle(key)
            XCTAssertEqual(result.marked?.segments, [segment("漢字", .converted)], "\(key)")
            XCTAssertNil(result.candidates, "\(key)")
            // 読みが削られていないこと: 確定すると読み全体の 1 位になる
            XCTAssertEqual(fresh.handle(.enter).committed, "漢字", "\(key)")
        }
    }

    func testS42TabInSelectionCommitsLearnsAndPasses() {
        selectKanji()
        let result = session.handle(.tab)
        XCTAssertEqual(result.committed, "感じ")
        XCTAssertEqual(fake.learned, [learned("かんじ", "感じ")])
        XCTAssertFalse(result.handled)
    }

    func testS43CommitAllWhileComposing() {
        session.type("kanji")
        let result = session.commitAll()
        XCTAssertEqual(result.committed, "漢字")
        XCTAssertEqual(fake.learned, [])
        XCTAssertNil(result.marked)
    }

    func testS44CommitAllWhileSelectingDoesNotLearn() {
        selectKanji()
        XCTAssertEqual(session.commitAll().committed, "感じ")
        XCTAssertEqual(fake.learned, [])
    }

    func testS45LatinModePassesEverything() {
        session.press(.switchToLatin)
        for key in [KeyInput.character("a"), .space, .enter] {
            XCTAssertFalse(session.handle(key).handled, "\(key)")
        }
        XCTAssertEqual(session.mode, .latin)
    }

    func testS46SwitchToLatinCommitsAndBackToJapanese() {
        session.type("kanji")
        XCTAssertEqual(session.handle(.switchToLatin).committed, "漢字")
        XCTAssertEqual(session.mode, .latin)
        session.press(.switchToJapanese)
        XCTAssertEqual(session.type("ka").markedString, "か")
    }

    func testS47ForbiddenCandidateIsDropped() {
        session.type("e")
        XCTAssertEqual(session.handle(.character("-")).markedString, "ええ")
    }

    func testS48AllCandidatesDroppedFallsBackToReading() {
        XCTAssertEqual(session.type("dame").markedString, "だめ")
        XCTAssertEqual(session.handle(.space).candidates, CandidateList(items: ["だめ"], selectedIndex: 0))
    }

    func testS49ArrowsWhileComposingDoNothing() {
        session.type("kanji")
        let keys: [KeyInput] = [.left(shift: false), .right(shift: false), .up, .down, .right(shift: true)]
        for key in keys {
            let result = session.handle(key)
            XCTAssertTrue(result.handled, "\(key)")
            XCTAssertEqual(result.markedString, "漢字", "\(key)")
        }
    }

    func testS50TextWithLatinIsShownRawAndCannotBeConverted() {
        let typed = session.type("qa")
        XCTAssertEqual(typed.marked?.segments, [segment("qあ", .raw)])
        XCTAssertEqual(fake.calls, [])
        for key in [KeyInput.space, .left(shift: true)] {
            let result = session.handle(key)
            XCTAssertTrue(result.handled, "\(key)")
            XCTAssertEqual(result.marked?.segments, [segment("qあ", .raw)], "\(key)")
            XCTAssertNil(result.candidates, "\(key)")
        }
        XCTAssertEqual(session.handle(.enter).committed, "qあ")
    }

    func testS51ApostropheAfterNIsPartOfReading() {
        let result = session.type("kan'i")
        XCTAssertEqual(result.markedString, "かんい")
        XCTAssertEqual(result.committed, "")
    }

    func testS52ApostropheWithoutNCommitsAndPasses() {
        session.type("ka")
        let result = session.handle(.character("'"))
        XCTAssertEqual(result.committed, "か")
        XCTAssertFalse(result.handled)
    }

    func testS53EnterClearsPrecedingText() {
        session.press(.character("3"))
        session.press(.enter)
        XCTAssertEqual(session.type("ko").markedString, "子")
    }

    func testS54ContextLostClearsPrecedingText() {
        session.press(.character("3"))
        session.contextLost()
        XCTAssertEqual(session.type("ko").markedString, "子")
    }

    // 入力欄から読み直した文字列があれば、それを直前の文字列にする(長さは precedingTextLength まで)
    func testS54bContextLostRestoresDocumentText() {
        session.contextLost(restoring: "これは 3")
        XCTAssertNotEqual(session.type("ko").markedString, "子")
        XCTAssertTrue(fake.calls.contains(FakeConversion.Call(reading: "こ", precedingText: "これは 3")))
        session.press(.escape)
        session.contextLost(restoring: String(repeating: "x", count: 20) + "3")
        session.type("ko")
        XCTAssertTrue(fake.calls.contains(FakeConversion.Call(reading: "こ", precedingText: String(repeating: "x", count: 15) + "3")))
    }

    func testS55LongReadingCommitsHeadMatchingWhole() {
        fake.additionalRule = { reading in
            guard !reading.isEmpty, reading.allSatisfy({ $0 == "あ" }) else { return nil }
            return [String(repeating: "亜", count: reading.count)]
        }
        let first20 = session.type(String(repeating: "a", count: 20))
        XCTAssertEqual(first20.committed, "")
        let result = session.press(.character("a"))
        XCTAssertEqual(result.committed, String(repeating: "亜", count: 13))
        XCTAssertEqual(result.markedString, String(repeating: "亜", count: 8))
        XCTAssertEqual(fake.learned, [])
    }

    func testS55bHeadIsCommittedOverTwentyFourEvenWhenRestDiffers() {
        // 残りがちょうど 8 文字のときだけ 羽 を返す。T != P + Q なので 24 文字までは確定しない
        fake.additionalRule = { reading in
            guard !reading.isEmpty, reading.allSatisfy({ $0 == "う" }) else { return nil }
            return [String(repeating: reading.count == 8 ? "羽" : "宇", count: reading.count)]
        }
        session.type(String(repeating: "u", count: 20))
        for count in 21...24 {
            XCTAssertEqual(session.press(.character("u")).committed, "", "\(count)")
        }
        let result = session.press(.character("u"))
        XCTAssertEqual(result.committed, String(repeating: "宇", count: 17))
        XCTAssertEqual(result.markedString, String(repeating: "羽", count: 8))
    }

    func testS56HeadIsCommittedOverTwentyFourWhenWholeDiffers() {
        // 21 文字以上の読みには 井、それ未満には 胃 を返す。全体の 1 位が P + Q と一致することが無い
        fake.additionalRule = { reading in
            guard !reading.isEmpty, reading.allSatisfy({ $0 == "い" }) else { return nil }
            return [String(repeating: reading.count >= 21 ? "井" : "胃", count: reading.count)]
        }
        session.type(String(repeating: "i", count: 20))
        for count in 21...24 {
            XCTAssertEqual(session.press(.character("i")).committed, "", "\(count)")
        }
        let result = session.press(.character("i"))
        XCTAssertEqual(result.committed, String(repeating: "胃", count: 17))
        XCTAssertEqual(result.markedString, String(repeating: "胃", count: 8))
    }

    func testS64AutoCommitKeystrokeConvertsOnlyThreeTimes() {
        // 所要時間の上限を守るための仕様なので、呼び出しの回数を観点にする(全体・先頭 13 文字・残り 8 文字)
        fake.additionalRule = { reading in
            guard !reading.isEmpty, reading.allSatisfy({ $0 == "あ" }) else { return nil }
            return [String(repeating: "亜", count: reading.count)]
        }
        session.type(String(repeating: "a", count: 20))
        let before = fake.calls.count
        session.press(.character("a"))
        let readings = fake.calls.dropFirst(before).map(\.reading)
        XCTAssertEqual(readings.sorted(), [String(repeating: "あ", count: 21),
                                           String(repeating: "あ", count: 13),
                                           String(repeating: "あ", count: 8)].sorted())
    }

    func testS57OverrideKeysPassWhenEmpty() {
        XCTAssertFalse(session.handle(.toKatakana).handled)
        XCTAssertFalse(session.handle(.toHiragana).handled)
    }

    func testS58PendingOnlyIgnoresSelectionAndOverride() {
        for key in [KeyInput.space, .left(shift: true), .toKatakana] {
            let fresh = InputSession(conversion: FakeConversion())
            fresh.type("k")
            let result = fresh.handle(key)
            XCTAssertTrue(result.handled, "\(key)")
            XCTAssertEqual(result.markedString, "k", "\(key)")
            XCTAssertNil(result.candidates, "\(key)")
        }
    }

    func testS59KatakanaOverrideFlushesTrailingN() {
        session.type("kan")
        XCTAssertEqual(session.handle(.toKatakana).markedString, "カン")
    }

    func testS60TabWhileComposingCommitsAndPasses() {
        session.type("kanji")
        let result = session.handle(.tab)
        XCTAssertEqual(result.committed, "漢字")
        XCTAssertFalse(result.handled)
    }

    func testS61CommaAfterDigitIsMappedWhileComposing() {
        // に の 1 位は ASCII の数字で終わる 2。確定した直後でも、入力中に受けた記号は対応先になる
        session.type("ni")
        let result = session.press(.character(","))
        XCTAssertEqual(result.committed, "2、")
        XCTAssertTrue(result.handled)
    }

    func testS62OverrideIsNotEnteredWithPendingOnly() {
        session.type("k")
        session.press(.toKatakana)
        let result = session.press(.backspace)
        XCTAssertNil(result.marked)
    }

    func testS63EmptyCandidateIsDropped() {
        XCTAssertEqual(session.type("sora").markedString, "空")
    }
}

/// アクサン付きの文字(ユーザ指定 2026-12-27)。ローマ字に無いので、小文字でもラテン文字の連なりを始める
final class AccentedLatinTests: XCTestCase {
    private let conversion = FakeConversion()
    private lazy var session = InputSession(conversion: conversion)

    func testWordStartingWithAccentedLetterStaysLatin() {
        XCTAssertEqual(session.type("écritu").markedString, "écritu")
        XCTAssertEqual(session.press(.enter).committed, "écritu")
        XCTAssertEqual(session.type("École").markedString, "École")
        XCTAssertEqual(session.press(.enter).committed, "École")
        XCTAssertEqual(session.type("ÉCRITU").markedString, "ÉCRITU")
        XCTAssertEqual(session.press(.enter).committed, "ÉCRITU")
    }

    func testAccentedLetterInsideCapitalizedWordContinuesTheWord() {
        for word in ["Café", "Hélène", "Renée", "Noël", "Façade", "LÉON", "Orléans"] {
            XCTAssertEqual(session.type(word).markedString, word)
            XCTAssertEqual(session.press(.enter).committed, word)
        }
    }

    func testKanaBeforeAccentedWordIsCommittedFirst() {
        let result = session.type("kokodeé")
        XCTAssertEqual(result.markedString, "é")
        XCTAssertEqual(session.type("critu").markedString, "écritu")
        XCTAssertEqual(session.press(.enter).committed, "écritu")
    }

    func testSpaceAndShiftTapEndTheAccentedWord() {
        session.type("écritu")
        let space = session.press(.space)
        XCTAssertEqual(space.committed, "écritu")
        XCTAssertFalse(space.handled)
        session.type("écritu")
        XCTAssertEqual(session.press(.shiftTap).committed, "écritu")
        XCTAssertEqual(session.type("de").markedString, "で")
    }

    func testBackspaceRemovesTheAccentedLetterAndReturnsToKana() {
        session.type("éc")
        session.press(.backspace)
        XCTAssertEqual(session.press(.backspace).markedString ?? "", "")
        XCTAssertEqual(session.type("ka").markedString, "か")
    }
}
