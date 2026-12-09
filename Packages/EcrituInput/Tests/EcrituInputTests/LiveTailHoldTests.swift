import XCTest
@testable import EcrituInput

/// ライヴ変換の表示で、続きやすい語の途中の末尾をかなで止める(c17。漢字・カタカナの後は c18)。
/// 偽の変換の表は FakeConversion の「末尾をかなで止める表示」のまとまり
final class LiveTailHoldTests: XCTestCase {
    private var fake: FakeConversion!
    private var session: InputSession!

    override func setUp() {
        super.setUp()
        fake = FakeConversion()
        session = InputSession(conversion: fake)
    }

    // MARK: - 表

    // C1: 末尾が表の語(ください)の真の接頭辞になる長さを、長い順に返す
    func testC1HeldTailLengthsAreProperPrefixLengthsInDescendingOrder() {
        XCTAssertEqual(LiveTailHold.heldTailLengths(of: "してく"), [1])
        let lengths = LiveTailHold.heldTailLengths(of: "ありがとうござい")
        XCTAssertTrue(lengths.contains(3), "\(lengths)")
        XCTAssertEqual(lengths, lengths.sorted(by: >))
    }

    // C2: 語そのもの(ください)は真の接頭辞でないので、その長さは返さない
    func testC2WholeWordIsNotAHeldTail() {
        XCTAssertFalse(LiveTailHold.heldTailLengths(of: "してください").contains(4))
    }

    // C3: 末尾が表の語の頭に当たらなければ空
    func testC3TailThatStartsNoWordIsNotHeld() {
        XCTAssertEqual(LiveTailHold.heldTailLengths(of: "きょうはあめ"), [])
    }

    // C4: 読みより長い長さは返さない。空の読みは空
    func testC4LengthsNeverExceedTheReading() {
        XCTAssertEqual(LiveTailHold.heldTailLengths(of: "く"), [1])
        XCTAssertEqual(LiveTailHold.heldTailLengths(of: ""), [])
    }

    // MARK: - 止める

    // H1: してく は して(変換済み)+ く(かな)で止める
    func testH1ShitekuIsHeldAsKana() {
        let result = session.type("shiteku")
        XCTAssertEqual(result.marked?.segments, [segment("して", .converted), segment("く", .raw)])
        XCTAssertTrue(result.holdsLiveTail)
    }

    // H2: 続きを打つ間は止め、語を打ち終えたら変換の 1 位
    func testH2HoldContinuesUntilTheWordIsComplete() {
        session.type("shiteku")
        XCTAssertEqual(session.type("da").marked?.segments, [segment("して", .converted), segment("くだ", .raw)])
        let partial = session.type("sa")
        XCTAssertEqual(partial.marked?.segments, [segment("してくださ", .converted)])
        XCTAssertFalse(partial.holdsLiveTail)
        let complete = session.type("i")
        XCTAssertEqual(complete.marked?.segments, [segment("してください", .converted)])
        XCTAssertFalse(complete.holdsLiveTail)
    }

    // H3: 末尾 k 字が k 字以下の漢字まじりに化けたもの(後・後座・ご材)を止める
    func testH3ArigatouGozaiIsHeldAtEachStep() {
        XCTAssertEqual(session.type("arigatougo").marked?.segments, [segment("ありがとう", .converted), segment("ご", .raw)])
        XCTAssertEqual(session.type("za").marked?.segments, [segment("ありがとう", .converted), segment("ござ", .raw)])
        XCTAssertEqual(session.type("i").marked?.segments, [segment("ありがとう", .converted), segment("ござい", .raw)])
    }

    // H4: 文頭(末尾を除くと何も残らない)では止めない
    func testH4ReadingThatIsAllTailIsNotHeld() {
        let result = session.type("ku")
        XCTAssertEqual(result.marked?.segments, [segment("区", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
    }

    // 未確定の頭から続く語を打っているときは、2 字以上なら全体をかなで止める(でし、にな、しま。ユーザ指定 2026-12-09)
    func testWordFromTheStartIsHeldAsKanaWhenTwoOrMoreLong() {
        XCTAssertEqual(session.type("de").marked?.segments, [segment("で", .converted)])
        let deshi = session.type("shi")
        XCTAssertEqual(deshi.marked?.segments, [segment("でし", .raw)])
        XCTAssertTrue(deshi.holdsLiveTail)
        let deshita = session.type("ta")
        XCTAssertEqual(deshita.marked?.segments, [segment("でした", .converted)])
        XCTAssertFalse(deshita.holdsLiveTail)

        let nina = InputSession(conversion: fake).type("nina")
        XCTAssertEqual(nina.marked?.segments, [segment("にな", .raw)])
        XCTAssertTrue(nina.holdsLiveTail)
        XCTAssertEqual(InputSession(conversion: fake).type("shima").marked?.segments, [segment("しま", .raw)])
    }

    // 止めた表示でも、Enter で確定するのは変換の 1 位
    func testEnterOnWordHeldFromTheStartCommitsBest() {
        session.type("deshi")
        XCTAssertEqual(session.press(.enter).committed, "弟子")
    }

    // 末尾がカタカナに化けたとき(学生ニナ)も止める
    func testTailConvertedToKatakanaIsHeld() {
        let result = session.type("gakuseinina")
        XCTAssertEqual(result.marked?.segments, [segment("学生", .converted), segment("にな", .raw)])
        XCTAssertTrue(result.holdsLiveTail)
        XCTAssertEqual(session.type("tta").marked?.segments, [segment("学生になった", .converted)])
    }

    // H5: 末尾が表の語の頭に当たらなければ、すぐ変換の 1 位
    func testH5TailThatStartsNoWordShowsBestImmediately() {
        let result = session.type("kyouhaame")
        XCTAssertEqual(result.marked?.segments, [segment("今日は雨", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
    }

    // H6: 1 位が 手前 + 末尾の化けた形でない(前ごと組み替わる)ときは止めない
    func testH6RearrangedBestIsNotHeld() {
        XCTAssertEqual(session.type("onegai").marked?.segments, [segment("お願い", .converted)])
    }

    // H7: 止めた手前の最後の字が漢字(横浜)で、末尾が 1 字なら止めない
    func testH7OneKanaTailAfterKanjiIsNotHeld() {
        let result = session.type("yokohamashi")
        XCTAssertEqual(result.marked?.segments, [segment("横浜市", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
        // どこにでも続く語(します・ください)の頭の 1 字でも同じ
        XCTAssertEqual(InputSession(conversion: fake).type("benkyoushi").markedString, "勉強市")
        XCTAssertEqual(InputSession(conversion: fake).type("kakuninku").markedString, "確認句")
    }

    // 漢字の後でも、末尾が 2 字以上なら止める(学生 + でし)。語を打ち終えたら変換の 1 位
    func testTwoKanaTailAfterKanjiIsHeld() {
        let result = session.type("gakuseideshi")
        XCTAssertEqual(result.marked?.segments, [segment("学生", .converted), segment("でし", .raw)])
        XCTAssertTrue(result.holdsLiveTail)
        let complete = session.type("ta")
        XCTAssertEqual(complete.marked?.segments, [segment("学生でした", .converted)])
        XCTAssertFalse(complete.holdsLiveTail)
    }

    // 漢字の後の します・ください の途中(勉強 + しま、確認 + くだ)
    func testShimaAndKudaAfterKanjiAreHeld() {
        XCTAssertEqual(
            session.type("benkyoushima").marked?.segments, [segment("勉強", .converted), segment("しま", .raw)]
        )
        XCTAssertEqual(
            InputSession(conversion: fake).type("kakuninkuda").marked?.segments,
            [segment("確認", .converted), segment("くだ", .raw)]
        )
    }

    // カタカナの後(テスト + でし)、々 の後(人々 + でし)も漢字の後と同じ
    func testTwoKanaTailAfterKatakanaAndIterationMarkIsHeld() {
        XCTAssertEqual(
            session.type("tesutodeshi").marked?.segments, [segment("テスト", .converted), segment("でし", .raw)]
        )
        XCTAssertEqual(
            InputSession(conversion: fake).type("hitobitodeshi").marked?.segments,
            [segment("人々", .converted), segment("でし", .raw)]
        )
    }

    // 長音の ー で終わるカタカナの後も同じ(サーバー + でし)
    func testTwoKanaTailAfterKatakanaEndingInLongVowelMarkIsHeld() {
        let result = session.type("sa-ba-deshi")
        XCTAssertEqual(result.marked?.segments, [segment("サーバー", .converted), segment("でし", .raw)])
        XCTAssertTrue(result.holdsLiveTail)
    }

    // 数字の後は止めない(3 + 弟子)
    func testTailAfterDigitIsNotHeld() {
        let result = session.type("sandeshi")
        XCTAssertEqual(result.marked?.segments, [segment("3弟子", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
    }

    // 漢字の後でも、手前の読みの 1 位が手前と一致しなければ止めない(ひろ の 1 位は ひろ。広島 はすぐ出す)
    func testAfterKanjiBaseMustBeTheBestOfTheReadingBeforeTheTail() {
        let result = session.type("hiroshima")
        XCTAssertEqual(result.marked?.segments, [segment("広島", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
    }

    // 手前の読みの 1 位が手前と一致する語(福 + 島)は止まる(少し待つと 福島。広げた条件の副作用として決めた形)
    func testCompoundWhoseHeadIsTheBestOfItsReadingIsHeldUntilSettled() {
        let result = session.type("fukushima")
        XCTAssertEqual(result.marked?.segments, [segment("福", .converted), segment("しま", .raw)])
        XCTAssertEqual(session.settleLive()?.marked?.segments, [segment("福島", .converted)])
    }

    // 補助の語(います)の途中にしか当たらない末尾は、漢字の後では 2 字でも止めない(会社 今)
    func testAuxiliaryTailAfterKanjiIsNotHeld() {
        let result = session.type("kaishaima")
        XCTAssertEqual(result.marked?.segments, [segment("会社今", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
    }

    // ください の途中は、て・で 以外のひらがなの後でも止める(お待ち + く)
    func testKudasaiTailIsHeldAfterAnyHiragana() {
        let result = session.type("omachiku")
        XCTAssertEqual(result.marked?.segments, [segment("お待ち", .converted), segment("く", .raw)])
        XCTAssertTrue(result.holdsLiveTail)
    }

    // H8: 手前に漢字があり、手前の読みの変換が待たずに取れないときは止めず、1 位を出す
    func testH8BaseWithKanjiIsNotHeldWhenItsConversionIsNotReady() {
        let deferred = DeferredFakeConversion()
        _ = deferred.candidates(reading: "かくにんしてく", precedingText: "")
        let result = InputSession(conversion: deferred).type("kakuninshiteku")
        XCTAssertEqual(result.marked?.segments, [segment("確認して区", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
    }

    // H9a: 1 位が 手前 + 末尾の化けた形でない(確認し手区)ときは止めない
    func testH9BestNotOfTheFormBasePlusConvertedTailIsNotHeld() {
        fake.additionalRule = { $0 == "かくにんしてく" ? ["確認し手区"] : nil }
        XCTAssertEqual(session.type("kakuninshiteku").marked?.segments, [segment("確認し手区", .converted)])
    }

    // H9b: 末尾 1 字が 3 字に化けたもの(区区区)は止めない
    func testH9ConvertedPartLongerThanTailIsNotHeld() {
        fake.additionalRule = { $0 == "してく" ? ["して区区区"] : nil }
        XCTAssertEqual(session.type("shiteku").marked?.segments, [segment("して区区区", .converted)])
    }

    // 手前に漢字があるときは、手前の読みの 1 位が手前と一致するときだけ止める(へやの の 1 位は 部屋野)
    func testBaseMustBeTheBestOfTheReadingBeforeTheTail() {
        let result = session.type("heyanoshi")
        XCTAssertEqual(result.marked?.segments, [segment("部屋の市", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
    }

    // 手前に漢字があり、手前の読みの 1 位が手前と一致すれば止める(確認して + く)
    func testBaseWithKanjiMatchingItsBestIsHeld() {
        let result = session.type("kakuninshiteku")
        XCTAssertEqual(result.marked?.segments, [segment("確認して", .converted), segment("く", .raw)])
        XCTAssertTrue(result.holdsLiveTail)
    }

    // 補助の語(みる)の途中にしか当たらない末尾は、て・で の後でなければ止めない(本を 見 はすぐ出す)
    func testAuxiliaryTailIsHeldOnlyAfterTeOrDeKana() {
        let result = session.type("honwomi")
        XCTAssertEqual(result.marked?.segments, [segment("本を見", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
    }

    // 末尾の く(ください・くれる の頭)は、で の後でも止める(読んで + く)
    func testKuTailIsHeldAfterDeKana() {
        let result = session.type("yondeku")
        XCTAssertEqual(result.marked?.segments, [segment("読んで", .converted), segment("く", .raw)])
        XCTAssertTrue(result.holdsLiveTail)
    }

    // 補助の語(いる)の途中にしか当たらない末尾は、て の後なら止める(考えて + い)
    func testAuxiliaryOnlyTailIsHeldAfterTeKana() {
        let result = session.type("kangaetei")
        XCTAssertEqual(result.marked?.segments, [segment("考えて", .converted), segment("い", .raw)])
        XCTAssertTrue(result.holdsLiveTail)
    }

    // 補助の語(みる)の途中にしか当たらない末尾は、で の後なら止める(読んで + み)
    func testAuxiliaryOnlyTailIsHeldAfterDeKana() {
        let result = session.type("yondemi")
        XCTAssertEqual(result.marked?.segments, [segment("読んで", .converted), segment("み", .raw)])
        XCTAssertTrue(result.holdsLiveTail)
    }

    // なか で止めない(なかった は表に無い。家の 中 はすぐ出す)
    func testNakaIsNotHeld() {
        let result = session.type("ienonaka")
        XCTAssertEqual(result.marked?.segments, [segment("家の中", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
    }

    // どこにでも続く語(ございます)の途中は、て・で の後でなくても止める
    func testGeneralTailIsHeldAfterAnyHiragana() {
        let result = session.type("arigatougo")
        XCTAssertEqual(result.marked?.segments, [segment("ありがとう", .converted), segment("ご", .raw)])
        XCTAssertTrue(result.holdsLiveTail)
    }

    // 化けた部分の最後の字がかな(行き)なら止めない
    func testConvertedPartEndingInKanaIsNotHeld() {
        let result = session.type("gakkouniiki")
        XCTAssertEqual(result.marked?.segments, [segment("学校に行き", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
    }

    // 末尾が漢字でないもの(い が 1)に化けたときは止めない
    func testTailConvertedToNonKanjiIsNotHeld() {
        fake.additionalRule = { $0 == "してい" ? ["して1"] : nil }
        let result = session.type("shitei")
        XCTAssertEqual(result.marked?.segments, [segment("して1", .converted)])
        XCTAssertFalse(result.holdsLiveTail)
    }

    // 削除で止める形へ入る・出る
    func testBackspaceEntersAndLeavesTheHeldForm() {
        session.type("shitekuda")
        let back = session.handle(.backspace)
        XCTAssertEqual(back.marked?.segments, [segment("して", .converted), segment("く", .raw)])
        XCTAssertTrue(back.holdsLiveTail)
        let again = session.handle(.backspace)
        XCTAssertEqual(again.marked?.segments, [segment("して", .converted)])
        XCTAssertFalse(again.holdsLiveTail)
    }

    // 確定の直後に続けて打つ(直前の文字列がある)ときも、手前の読みの変換を同じ直前の文字列で引いて止める
    func testHoldAppliesWithPrecedingText() {
        let deferred = DeferredFakeConversion()
        let session = InputSession(conversion: deferred)
        session.type("a")
        session.press(.enter)
        let typed = session.type("kakuninshiteku")
        XCTAssertEqual(typed.pendingConversion?.precedingText, "亜")
        let refreshed = deliver(typed.pendingConversion, to: session, using: deferred)
        XCTAssertEqual(refreshed?.marked?.segments, [segment("確認して", .converted), segment("く", .raw)])
    }

    // F: 自動確定の後の残りも、止める形なら止める
    func testRemainderAfterAutoCommitIsHeld() {
        useFillerRule()
        let result = session.type(String(repeating: "i", count: 13) + "arigatougozai")
        XCTAssertEqual(result.committed, String(repeating: "胃", count: 13))
        XCTAssertEqual(result.marked?.segments, [segment("ありがとう", .converted), segment("ござい", .raw)])
        XCTAssertTrue(result.holdsLiveTail)
    }

    // MARK: - 確定と他の状態

    // K1: 止めた表示のまま Enter を押すと、変換の 1 位で確定する。学習しない
    func testK1EnterOnHeldDisplayCommitsBestWithoutLearning() {
        session.type("shiteku")
        let result = session.handle(.enter)
        XCTAssertEqual(result.committed, "して区")
        XCTAssertNil(result.marked)
        XCTAssertEqual(fake.learned, [])
    }

    // K2: 止めた表示の後の Space は、読み全体の候補を 1 番めから選ぶ(見ていない 1 位を飛ばさない)
    func testK2SpaceOnHeldDisplayStartsAtTheFirstCandidate() {
        session.type("shiteku")
        let result = session.handle(.space)
        XCTAssertEqual(result.candidates, CandidateList(items: ["して区", "してく", "四手区"], selectedIndex: 0))
    }

    // K3: カタカナ・ひらがなの表示は今までどおり
    func testK3OverridesShowWholeReading() {
        session.type("shiteku")
        let katakana = session.handle(.toKatakana)
        XCTAssertEqual(katakana.marked?.segments, [segment("シテク", .raw)])
        XCTAssertFalse(katakana.holdsLiveTail)
        XCTAssertEqual(session.handle(.toHiragana).marked?.segments, [segment("してく", .raw)])
    }

    // K4: 句読点は変換の 1 位に続けて確定する
    func testK4PunctuationCommitsBest() {
        session.type("shiteku")
        XCTAssertEqual(session.type(",").committed, "して区、")
    }

    // MARK: - settleLive

    // S1: 止めた表示の後の settleLive は、変換の 1 位を出す
    func testS1SettleShowsTheBest() {
        session.type("shiteku")
        let settled = session.settleLive()
        XCTAssertEqual(settled?.marked?.segments, [segment("して区", .converted)])
        XCTAssertEqual(settled?.holdsLiveTail, false)
        XCTAssertEqual(settled?.committed, "")
    }

    // S2: 読みを変えないキー(打ちかけの子音)の後も止め直さない。読みが変わったらまた止める
    func testS2SettledStaysUntilTheReadingChanges() {
        session.type("shiteku")
        session.settleLive()
        XCTAssertEqual(session.type("d").marked?.segments, [segment("して区", .converted), segment("d", .raw)])
        XCTAssertEqual(session.type("a").marked?.segments, [segment("して", .converted), segment("くだ", .raw)])
    }

    // 止めるのをやめた読みへ削除で戻ったときも、止め直さない
    func testSettledReadingStaysSettledAfterBackspace() {
        session.type("shiteku")
        session.settleLive()
        session.type("da")
        let back = session.handle(.backspace)
        XCTAssertEqual(back.marked?.segments, [segment("して区", .converted)])
        XCTAssertFalse(back.holdsLiveTail)
    }

    // 入力を終えたら、止めるのをやめた印は残らない
    func testSettledIsForgottenAfterTheCompositionEnds() {
        session.type("shiteku")
        session.settleLive()
        session.handle(.backspace)
        session.handle(.backspace)
        session.handle(.backspace)
        XCTAssertEqual(session.type("shiteku").marked?.segments, [segment("して", .converted), segment("く", .raw)])
    }

    // S3: 止めた表示でないときは nil
    func testS3SettleIsNilWhenNothingIsHeld() {
        XCTAssertNil(session.settleLive())
        session.type("kyouhaame")
        XCTAssertNil(session.settleLive())
        let katakana = InputSession(conversion: FakeConversion())
        katakana.type("shiteku")
        katakana.press(.toKatakana)
        XCTAssertNil(katakana.settleLive())
    }

    // S4: 2 回続けて呼ぶと、2 回めは nil
    func testS4SecondSettleIsNil() {
        session.type("shiteku")
        XCTAssertNotNil(session.settleLive())
        XCTAssertNil(session.settleLive())
    }

    // settleLive で 1 位を見せた後の Space は、今までどおり 2 番めから選ぶ
    func testSpaceAfterSettleStartsAtTheSecondCandidate() {
        session.type("shiteku")
        session.settleLive()
        XCTAssertEqual(
            session.handle(.space).candidates, CandidateList(items: ["して区", "してく", "四手区"], selectedIndex: 1)
        )
    }

    // 自動確定の判定を先送りにした打鍵の後に settleLive しても、届いた変換で自動確定する
    func testSettleKeepsDeferredAutoCommitJudgement() {
        let deferred = DeferredFakeConversion()
        useFillerRule(on: deferred.inner)
        let whole = String(repeating: "い", count: 13) + "ありがとうござい"
        // 全体と、止める手前(胃… + ありがとう)の変換は求まっていて、自動確定の判定に要る先頭はまだ
        _ = deferred.candidates(reading: whole, precedingText: "")
        _ = deferred.candidates(reading: String(repeating: "い", count: 13) + "ありがとう", precedingText: "")
        let session = InputSession(conversion: deferred)
        let typed = session.type(String(repeating: "i", count: 13) + "arigatougozai")
        XCTAssertTrue(typed.holdsLiveTail)
        XCTAssertEqual(typed.committed, "")
        let settled = session.settleLive()
        let refreshed = deliver(settled?.pendingConversion, to: session, using: deferred)
        XCTAssertEqual(refreshed?.committed, String(repeating: "胃", count: 13))
    }

    // 自動確定のあった打鍵の後の settleLive は、確定を出し直さない
    func testSettleAfterAutoCommitDoesNotRepeatCommit() {
        useFillerRule()
        session.type(String(repeating: "i", count: 13) + "arigatougozai")
        let settled = session.settleLive()
        XCTAssertEqual(settled?.committed, "")
        XCTAssertEqual(settled?.marked?.segments, [segment("ありがとうご材", .converted)])
    }

    // MARK: - 変換がまだのとき

    // D1: 変換がまだの打鍵は 見せた変換 + かな。届いたら止めた表示(見た目は同じ)
    func testD1PendingKeystrokeThenDeliveryShowsHeldDisplay() {
        let deferred = DeferredFakeConversion()
        let session = InputSession(conversion: deferred)
        _ = deliver(session.type("shite").pendingConversion, to: session, using: deferred)
        let typed = session.type("ku")
        XCTAssertEqual(typed.marked?.segments, [segment("して", .converted), segment("く", .raw)])
        let refreshed = deliver(typed.pendingConversion, to: session, using: deferred)
        XCTAssertEqual(refreshed?.marked?.segments, [segment("して", .converted), segment("く", .raw)])
        XCTAssertEqual(refreshed?.holdsLiveTail, true)
    }

    // D2: 止めた表示の後、次の読みの変換がまだのときも、止めた末尾はかなのまま(して区だ にしない)
    func testD2HeldTailStaysKanaWhileNextConversionIsPending() {
        let deferred = DeferredFakeConversion()
        let session = InputSession(conversion: deferred)
        _ = deliver(session.type("shite").pendingConversion, to: session, using: deferred)
        _ = deliver(session.type("ku").pendingConversion, to: session, using: deferred)
        let typed = session.type("da")
        XCTAssertEqual(typed.marked?.segments, [segment("して", .converted), segment("くだ", .raw)])
        XCTAssertTrue(typed.holdsLiveTail)
    }

    // 変換がまだで止めた末尾をかなで続けている表示の後の Space も、1 番めから選ぶ
    func testSpaceOnPendingHeldDisplayStartsAtTheFirstCandidate() {
        let deferred = DeferredFakeConversion()
        let session = InputSession(conversion: deferred)
        _ = deliver(session.type("shite").pendingConversion, to: session, using: deferred)
        _ = deliver(session.type("ku").pendingConversion, to: session, using: deferred)
        session.type("da")
        XCTAssertEqual(
            session.handle(.space).candidates, CandidateList(items: ["して管", "してくだ"], selectedIndex: 0)
        )
    }

    // 変換がまだで止めた末尾をかなで続けている表示にも settleLive が効く。変換が届くまで表示は同じで、止めた表示とは扱わない
    func testSettleOnPendingHeldDisplayIsNotHeldAgain() {
        let deferred = DeferredFakeConversion()
        let session = InputSession(conversion: deferred)
        _ = deliver(session.type("shite").pendingConversion, to: session, using: deferred)
        _ = deliver(session.type("ku").pendingConversion, to: session, using: deferred)
        let pending = session.type("da").pendingConversion
        let settled = session.settleLive()
        XCTAssertEqual(settled?.marked?.segments, [segment("して", .converted), segment("くだ", .raw)])
        XCTAssertEqual(settled?.holdsLiveTail, false)
        // 変換が届いたら止めずに 1 位
        let refreshed = deliver(pending, to: session, using: deferred)
        XCTAssertEqual(refreshed?.marked?.segments, [segment("して管", .converted)])
    }

    // D3: 手前に漢字があるときも、裏の変換の後には止めた表示になる
    func testD3PrewarmMakesHeldDisplayPossibleForBaseWithKanji() {
        let deferred = DeferredFakeConversion()
        let session = InputSession(conversion: deferred)
        let typed = session.type("kakuninshiteku")
        let refreshed = deliver(typed.pendingConversion, to: session, using: deferred)
        XCTAssertEqual(refreshed?.marked?.segments, [segment("確認して", .converted), segment("く", .raw)])
        XCTAssertEqual(refreshed?.holdsLiveTail, true)
    }

    // MARK: - 準備

    /// い の連なりは 胃、続く ありがとうござい はそのまま表を引く(全体は 胃… + ありがとうご材)
    private func useFillerRule(on conversion: FakeConversion? = nil) {
        let rests = ["": "", "ありがとう": "ありがとう", "ありがとうござい": "ありがとうご材"]
        (conversion ?? fake).additionalRule = { reading in
            let fillers = reading.prefix { $0 == "い" }
            guard !fillers.isEmpty, let rest = rests[String(reading.dropFirst(fillers.count))] else { return nil }
            return [String(repeating: "胃", count: fillers.count) + rest]
        }
    }

    /// 裏の仕事の代わり: 要る変換を求めてから refresh する
    private func deliver(
        _ request: LiveConversionRequest?, to session: InputSession, using conversion: ConversionProviding,
        file: StaticString = #filePath, line: UInt = #line
    ) -> InputResult? {
        guard let request else {
            XCTFail("要る変換が残っていない", file: file, line: line)
            return nil
        }
        InputSession.prewarm(request, conversion: conversion)
        return session.refresh(delivered: request)
    }
}
