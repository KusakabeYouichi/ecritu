import XCTest
@testable import EcrituInput

/// ラテン文字で見えている語の削除: 1 字ずつ消えてラテン文字のまま残り、続けて打つと初めから打ったときと同じになる(ユーザ指定 2027-01-03)
final class LatinRunDeletionTests: XCTestCase {
    /// "<" は削除キー
    private func run(_ keys: String, revertsToKana: Bool = false) -> (session: InputSession, shown: String, committed: String) {
        let session = InputSession(conversion: FakeConversion())
        session.backspaceRevertsToKana = revertsToKana
        var shown = "", committed = ""
        for key in keys {
            let result = session.handle(key == "<" ? .backspace : .character(key))
            shown = result.markedString ?? ""
            committed += result.committed
        }
        return (session, shown, committed)
    }

    func testDeletesOneVisibleLetterAtATime() {
        for on in [false, true] {
            for word in ["Apple", "Chardonnay", "Phone", "PDF", "écritu", "Café", "Renée"] {
                for count in 1..<word.count {
                    let keys = word + String(repeating: "<", count: count)
                    let result = run(keys, revertsToKana: on)
                    XCTAssertEqual(result.shown, String(word.dropLast(count)), keys)
                    XCTAssertEqual(result.session.handle(.enter).committed, String(word.dropLast(count)), keys)
                }
                let emptied = run(word + String(repeating: "<", count: word.count), revertsToKana: on)
                XCTAssertEqual(emptied.shown, "", word)
                XCTAssertFalse(emptied.session.handle(.backspace).handled, word)
            }
        }
    }

    /// 消した後に続けて打つと、残りの字を初めから打ったときと同じ表示・確定になる
    func testTypingAfterDeletionMatchesTypingFromScratch() {
        for (edited, direct) in [
            ("Apple<e", "Apple"), ("Apple<<<ple", "Apple"), ("Kimp<ono", "Kimono"), ("Chardonnay<<<nay", "Chardonnay"), ("Phone<<ne", "Phone"),
            ("PDF<Fsiryou", "PDFsiryou"), ("PDFs<no", "PDFno"), ("écritu<u", "écritu"), ("Kimp<B", "KimB"), ("Apple<<<<<kanji", "kanji"), ("kanjiApple<e", "kanjiApple"),
            ("Kimp<n\u{27}", "Kimn\u{27}"), ("Kimp<o-", "Kimo-"), ("Kimp<<<<kanji", "kanji"),
        ] {
            let a = run(edited), b = run(direct)
            XCTAssertEqual(a.shown, b.shown, edited)
            XCTAssertEqual(a.committed, b.committed, edited)
            XCTAssertEqual(a.session.handle(.enter).committed, b.session.handle(.enter).committed, edited)
        }
        XCTAssertEqual(run("Apple<e").shown, "Apple")
        XCTAssertEqual(run("Kimp<ono").shown, "キモノ")
    }

    /// 消した残りのまま: Space・記号・数字・Shift の単独打鍵は見えているとおりに確定し、⌃K・⌃J はかなにする
    func testOtherKeysAfterDeletion() {
        XCTAssertEqual(run("Kimp<").session.handle(.space).committed, "Kim")
        XCTAssertEqual(run("Kimp<").session.handle(.character(".")).committed, "Kim。")
        XCTAssertEqual(run("Kimp<").session.handle(.shiftTap).committed, "Kim")
        XCTAssertEqual(run("Apple<<<<").shown, "A")
        XCTAssertEqual(run("Apple<<<<").session.handle(.toKatakana).markedString, "ア")
        XCTAssertEqual(run("Apple<<<<").session.handle(.toHiragana).markedString, "あ")
    }

    /// かな・カタカナで見えている所の消し方は変わらない
    func testKanaDeletionIsUnchanged() {
        XCTAssertEqual(run("Mac<").shown, "マ")
        XCTAssertEqual(run("KIMONO<").shown, "キモ")
        XCTAssertEqual(run("NASA<").shown, "ナ")
        XCTAssertEqual(run("kanji<").shown, "缶")
    }
}
