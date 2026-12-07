import XCTest
@testable import EcrituConversion

// 未確定の方式 mountain view(3210)の純関数: 表示差分の手順と、カーソル位置の追跡。
// ホストへ出す deleteBackward/insertText の回数と位置がここで決まるので、ずれると本文を壊す
final class PlainTextCompositionTests: XCTestCase {
    func testPlanAppendsAtEnd() {
        let plan = PlainTextComposition.plan(old: "かん", new: "かんじ", cursorOffset: nil)
        XCTAssertEqual(plan, .init(moveCursorToEndFirst: 0, deleteCount: 0, insertText: "じ", cursorOffsetAfter: nil))
    }

    func testPlanDeletesLastAtEnd() {
        let plan = PlainTextComposition.plan(old: "かんじ", new: "かん", cursorOffset: nil)
        XCTAssertEqual(plan, .init(moveCursorToEndFirst: 0, deleteCount: 1, insertText: "", cursorOffsetAfter: nil))
    }

    // 候補循環: かんじ → 漢字。共通の先頭が無いので全部消して差し込む
    func testPlanReplacesWholeForCandidateCycle() {
        let plan = PlainTextComposition.plan(old: "かんじ", new: "漢字", cursorOffset: nil)
        XCTAssertEqual(plan, .init(moveCursorToEndFirst: 0, deleteCount: 3, insertText: "漢字", cursorOffsetAfter: nil))
        let next = PlainTextComposition.plan(old: "漢字", new: "感じ", cursorOffset: nil)
        XCTAssertEqual(next, .init(moveCursorToEndFirst: 0, deleteCount: 2, insertText: "感じ", cursorOffsetAfter: nil))
    }

    // カーソルが途中(かんじ|へんかん)で 1 字打つ: その位置に 1 字挿入、カーソルは 1 つ右へ
    func testPlanInsertsAtCursorInsideComposition() {
        let plan = PlainTextComposition.plan(old: "かんじへんかん", new: "かんじをへんかん", cursorOffset: 3)
        XCTAssertEqual(plan, .init(moveCursorToEndFirst: 0, deleteCount: 0, insertText: "を", cursorOffsetAfter: 4))
    }

    // カーソルが途中で削除: 直前 1 字を消す、カーソルは 1 つ左へ
    func testPlanDeletesBeforeCursorInsideComposition() {
        let plan = PlainTextComposition.plan(old: "かんじへんかん", new: "かんへんかん", cursorOffset: 3)
        XCTAssertEqual(plan, .init(moveCursorToEndFirst: 0, deleteCount: 1, insertText: "", cursorOffsetAfter: 2))
    }

    // カーソルが途中で、その左の 1 字を置き換える(濁点の後置 ほ|くは → ぼ|くは。テスター報告 3697):
    // 1 字消して 1 字差し込み、カーソルは同じ位置のまま(末尾へ飛ばない)
    func testPlanReplacesCharacterBeforeCursorInsideComposition() {
        let plan = PlainTextComposition.plan(old: "ほくは", new: "ぼくは", cursorOffset: 1)
        XCTAssertEqual(plan, .init(moveCursorToEndFirst: 0, deleteCount: 1, insertText: "ぼ", cursorOffsetAfter: 1))
        // 左の途中の字(か|ん|じ の ん の左までは同じ)だけが変わるときも、共通の先頭は残す
        let middle = PlainTextComposition.plan(old: "かんしへんかん", new: "かんじへんかん", cursorOffset: 3)
        XCTAssertEqual(middle, .init(moveCursorToEndFirst: 0, deleteCount: 1, insertText: "じ", cursorOffsetAfter: 3))
    }

    // カーソルが途中で全置換が要る変更: 末尾へ送ってから全部入れ替え、カーソルは末尾
    func testPlanFallsBackToWholeReplaceWhenChangeIsNotAtCursor() {
        let plan = PlainTextComposition.plan(old: "かんじへんかん", new: "漢字変換", cursorOffset: 3)
        XCTAssertEqual(plan.moveCursorToEndFirst, "へんかん".utf16.count)
        XCTAssertEqual(plan.deleteCount, 7)
        XCTAssertEqual(plan.insertText, "漢字変換")
        XCTAssertNil(plan.cursorOffsetAfter)
    }

    // 追跡: 末尾を優先する。前の文脈 + 未確定 全部が before の末尾にあれば末尾
    func testLocateCursorAtEnd() {
        XCTAssertEqual(
            PlainTextComposition.locateCursor(before: "今日はかんじへんかん", after: "", prefixTail: "今日は", presented: "かんじへんかん"),
            7
        )
    }

    // 追跡: かんじ|へんかん にカーソルがあると 3
    func testLocateCursorInside() {
        XCTAssertEqual(
            PlainTextComposition.locateCursor(before: "今日はかんじ", after: "へんかんです", prefixTail: "今日は", presented: "かんじへんかん"),
            3
        )
    }

    // 追跡: 未確定が本文から消えていたら nil(手放す)
    func testLocateCursorReturnsNilWhenCompositionIsGone() {
        XCTAssertNil(
            PlainTextComposition.locateCursor(before: "今日は", after: "", prefixTail: "今日は", presented: "かんじへんかん")
        )
    }

    func testMountainViewRawValues() {
        XCTAssertTrue(PlainTextComposition.isMountainView(rawValue: "mountain view"))
        XCTAssertTrue(PlainTextComposition.isMountainView(rawValue: "mountainview"))
        XCTAssertFalse(PlainTextComposition.isMountainView(rawValue: "écritu"))
        XCTAssertFalse(PlainTextComposition.isMountainView(rawValue: "tokushima"))
    }
}

extension PlainTextCompositionTests {
    func testComposingTextStyleParsing() {
        XCTAssertEqual(ComposingTextStyle(rawValue: "écritu"), .ecritu)
        XCTAssertEqual(ComposingTextStyle(rawValue: "ecritu"), .ecritu)
        XCTAssertEqual(ComposingTextStyle(rawValue: "mountain view"), .mountainView)
        XCTAssertEqual(ComposingTextStyle(rawValue: "tokushima"), .tokushima)
        XCTAssertEqual(ComposingTextStyle(rawValue: "なにか"), .ecritu)
        XCTAssertTrue(PlainTextComposition.isTokushima(rawValue: "tokushima"))
    }

    // 4011: 未確定の直前の字。mountain view は未確定が本文にあるので、文脈の最後(未確定のかな)でなく、その手前を見る
    // (2+つも で 数字の直後と判定できず 2ツモ が先頭だった)
    func testPrecedingCharacterSkipsCompositionInDocument() {
        func preceding(_ context: String?, _ composing: String, tail: String, inDocument: Bool) -> Character? {
            PlainTextComposition.precedingCharacter(
                context: context, composingText: composing, prefixTail: tail, composingIsInDocument: inDocument
            )
        }
        // mountain view: 未確定は本文の中
        XCTAssertEqual(preceding("りんごを2つも", "つも", tail: "りんごを2", inDocument: true), "2")
        XCTAssertNil(preceding("つも", "つも", tail: "", inDocument: true))
        // カーソルが未確定の中にあるとき(左側だけが変換対象)も、左側の手前
        XCTAssertEqual(preceding("A2つ", "つ", tail: "A2", inDocument: true), "2")
        // 未確定(marked)を文脈に含めないホスト(ふつう): 文脈の最後がそのまま直前の字
        XCTAssertEqual(preceding("りんごを2", "つも", tail: "りんごを2", inDocument: false), "2")
        // 含めないホストで、確定済みの本文がたまたま未確定と同じかなで終わる: 除かない
        XCTAssertEqual(preceding("いつも", "つも", tail: "いつも", inDocument: false), "も")
        // 未確定(marked)を文脈に含めるホスト: 打ち始めに覚えた文脈+未確定 の形のときだけ除く
        XCTAssertEqual(preceding("りんごを2つも", "つも", tail: "りんごを2", inDocument: false), "2")
        XCTAssertNil(preceding("つも", "つも", tail: "", inDocument: false))
        // 覚えた文脈と合わないとき(tokushima など)は文脈の最後
        XCTAssertEqual(preceding("3つも", "つも", tail: "べつの文", inDocument: false), "も")
        XCTAssertNil(preceding(nil, "つも", tail: "", inDocument: false))
        XCTAssertNil(preceding("", "つも", tail: "", inDocument: true))
        XCTAssertEqual(preceding("abc", "", tail: "", inDocument: false), "c")
    }

    // 未確定の直前の文字列(precedingCharacter と同じ判定で手前全部)と、その末尾のラテン文字の語。
    // 変換は語(Mac)を連文節の文頭の文脈に使う(Mac 確定→ばんでは が 版では に。ユーザ報告 2026-12-06)
    func testPrecedingTextAndLatinContextWord() {
        func word(_ context: String?, _ composing: String, tail: String, inDocument: Bool) -> String? {
            PlainTextComposition.precedingText(
                context: context, composingText: composing, prefixTail: tail, composingIsInDocument: inDocument
            ).flatMap { KanaKanjiConverter.latinContextWord(in: String($0)) }
        }
        XCTAssertEqual(word("これは iPad", "ばんとは", tail: "これは iPad", inDocument: false), "iPad")
        XCTAssertEqual(word("Macばんでは", "ばんでは", tail: "Mac", inDocument: true), "Mac")
        XCTAssertEqual(word("Macばんでは", "ばんでは", tail: "Mac", inDocument: false), "Mac")
        XCTAssertNil(word("Mac。", "ばん", tail: "Mac。", inDocument: false))
        XCTAssertNil(word("まっく", "ばん", tail: "まっく", inDocument: false))
        XCTAssertNil(word("iPhone15", "ばん", tail: "iPhone15", inDocument: false))
        XCTAssertNil(word(nil, "ばん", tail: "", inDocument: false))
    }
}
