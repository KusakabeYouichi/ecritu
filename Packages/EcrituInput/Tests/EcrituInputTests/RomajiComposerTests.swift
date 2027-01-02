import XCTest
@testable import EcrituInput

/// 設計 5 章「ローマ字」R1〜R25。期待値は (text, pending)
final class RomajiComposerTests: XCTestCase {
    private func compose(_ romaji: String) -> RomajiComposer {
        var composer = RomajiComposer()
        for character in romaji {
            composer.input(character)
        }
        return composer
    }

    private func assertComposes(_ romaji: String, text: String, pending: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        let composer = compose(romaji)
        XCTAssertEqual(composer.text, text, "text of \(romaji)", file: file, line: line)
        XCTAssertEqual(composer.pending, pending, "pending of \(romaji)", file: file, line: line)
    }

    func testR01KaBecomesKana() {
        assertComposes("ka", text: "か", pending: "")
    }

    func testR02LoneConsonantStaysPending() {
        assertComposes("k", text: "", pending: "k")
    }

    func testR03ContractedSound() {
        assertComposes("kya", text: "きゃ", pending: "")
    }

    func testR04HepburnAndKunreiBothWork() {
        let cases = [("shi", "し"), ("si", "し"), ("chi", "ち"), ("ti", "ち"), ("tsu", "つ"),
                     ("tu", "つ"), ("fu", "ふ"), ("hu", "ふ"), ("ji", "じ"), ("zi", "じ")]
        for (romaji, kana) in cases {
            assertComposes(romaji, text: kana, pending: "")
        }
    }

    func testR05DoubledConsonantBecomesSmallTsu() {
        assertComposes("kitte", text: "きって", pending: "")
    }

    func testR06TchBecomesSmallTsuAndCha() {
        assertComposes("matcha", text: "まっちゃ", pending: "")
    }

    func testR07NBeforeConsonantBecomesN() {
        assertComposes("kanji", text: "かんじ", pending: "")
    }

    func testR08TrailingNStaysPending() {
        assertComposes("kan", text: "か", pending: "n")
    }

    func testR09DoubleNBecomesN() {
        assertComposes("kann", text: "かん", pending: "")
    }

    func testR10ApostropheAfterNBecomesN() {
        assertComposes("kan'i", text: "かんい", pending: "")
    }

    func testR11NyaIsContractedSound() {
        assertComposes("kanya", text: "かにゃ", pending: "")
    }

    func testR12TripleNThenVowel() {
        assertComposes("konnnichiha", text: "こんにちは", pending: "")
    }

    func testR13DoubleNThenVowelConsumesBothN() {
        assertComposes("konnichiha", text: "こんいちは", pending: "")
    }

    func testR14SmallKanaWithXAndL() {
        let cases = [("xa", "ぁ"), ("la", "ぁ"), ("ltu", "っ"), ("xtu", "っ"), ("xya", "ゃ")]
        for (romaji, kana) in cases {
            assertComposes(romaji, text: kana, pending: "")
        }
    }

    func testR15LoanwordSounds() {
        let cases = [("va", "ゔぁ"), ("vu", "ゔ"), ("fa", "ふぁ"), ("thi", "てぃ"), ("dhi", "でぃ"),
                     ("wi", "うぃ"), ("we", "うぇ")]
        for (romaji, kana) in cases {
            assertComposes(romaji, text: kana, pending: "")
        }
    }

    func testR16ContractedSoundsInBothSystems() {
        let cases = [("sha", "しゃ"), ("sya", "しゃ"), ("cha", "ちゃ"), ("tya", "ちゃ"), ("ja", "じゃ"),
                     ("jya", "じゃ"), ("zya", "じゃ")]
        for (romaji, kana) in cases {
            assertComposes(romaji, text: kana, pending: "")
        }
    }

    func testR17VowelsWoAndNn() {
        let cases = [("a", "あ"), ("i", "い"), ("u", "う"), ("e", "え"), ("o", "お"), ("wo", "を"), ("nn", "ん")]
        for (romaji, kana) in cases {
            assertComposes(romaji, text: kana, pending: "")
        }
    }

    func testR18DeleteRemovesLastKanaCharacter() {
        var composer = compose("kya")
        composer.deleteBackward()
        XCTAssertEqual(composer.text, "き")
        XCTAssertEqual(composer.pending, "")
    }

    func testR19DeleteRemovesLastPendingLetter() {
        var composer = compose("ky")
        composer.deleteBackward()
        XCTAssertEqual(composer.text, "")
        XCTAssertEqual(composer.pending, "k")
    }

    func testR20UnmatchedLetterStaysLatin() {
        assertComposes("qaka", text: "qあか", pending: "")
    }

    func testR21UnmatchedPairMovesFirstLetterAsLatin() {
        assertComposes("kq", text: "kq", pending: "")
    }

    func testR22HyphenBecomesLongVowelMark() {
        assertComposes("ko-hi-", text: "こーひー", pending: "")
    }

    // R26: z に続けて h j k l で矢印(左・下・上・右)。読みにも打ちかけにも残らない
    func testR26ZThenHJKLEmitsArrowsOutsideTheReading() {
        // z に続けて . , / - は … ‥ ・ 〜
        let cases: [(String, String)] = [
            ("zh", "\u{2190}"), ("zj", "\u{2193}"), ("zk", "\u{2191}"), ("zl", "\u{2192}"),
            ("z.", "\u{2026}"), ("z,", "\u{2025}"), ("z/", "\u{30FB}"), ("z-", "\u{301C}"),
        ]
        for (keys, arrow) in cases {
            var composer = RomajiComposer()
            for character in keys {
                composer.input(character)
            }
            XCTAssertEqual(composer.takeEmittedSymbol(), arrow, keys)
            XCTAssertEqual(composer.text, "", keys)
            XCTAssertEqual(composer.pending, "", keys)
            XCTAssertNil(composer.takeEmittedSymbol(), "2 回めは返さない: \(keys)")
        }
    }

    // R27: z で始まるかなの綴りは今までどおり
    func testR27ZaRowStillComposesKana() {
        assertComposes("zazizuzezo", text: "ざじずぜぞ", pending: "")
        assertComposes("zya", text: "じゃ", pending: "")
    }

    func testR23HyphenAfterConsonantLeavesConsonantLatin() {
        assertComposes("kok-", text: "こkー", pending: "")
    }

    func testR24FlushTurnsOnlyLoneNIntoN() {
        var kan = compose("kan")
        kan.flush()
        XCTAssertEqual(kan.text, "かん")
        XCTAssertEqual(kan.pending, "")

        var kank = compose("kank")
        kank.flush()
        XCTAssertEqual(kank.text, "かん")
        XCTAssertEqual(kank.pending, "k")
    }

    // 小さい か・け(Apple の日本語入力と同じ綴り。ユーザ指定 2026-12-09)。⌃K で ヵ ヶ、⌃J で戻る。Shift で打てば カタカナ
    func testR37SmallKaAndKe() {
        assertComposes("xka", text: "ゕ", pending: "")
        assertComposes("lka", text: "ゕ", pending: "")
        assertComposes("xke", text: "ゖ", pending: "")
        assertComposes("lke", text: "ゖ", pending: "")
        assertComposes("ixkesyo", text: "いゖしょ", pending: "")
        assertComposes("XKE", text: "ヶ", pending: "")
        XCTAssertEqual(katakana(from: "ゕゖ"), "ヵヶ")
        XCTAssertEqual(hiragana(from: "ヵヶ"), "ゕゖ")
        assertComposes("ka", text: "か", pending: "")
        assertComposes("ke", text: "け", pending: "")
    }

    // ワ行の旧かな(ユーザ指定 2026-12-01)。wi/we は今までどおり うぃ/うぇ
    func testR29OldWRowKana() {
        assertComposes("wyi", text: "ゐ", pending: "")
        assertComposes("wye", text: "ゑ", pending: "")
        assertComposes("wy", text: "", pending: "wy")
        assertComposes("kowye", text: "こゑ", pending: "")
        assertComposes("wi", text: "うぃ", pending: "")
        assertComposes("we", text: "うぇ", pending: "")
        XCTAssertEqual(katakana(from: "ゐゑ"), "ヰヱ")
    }

    // Shift で打った字(大文字)を含む音はカタカナ(未確定の途中のカタカナ。ユーザ指定 2026-12-07)
    func testR30ShiftedLettersComposeKatakana() {
        assertComposes("KIMONO", text: "キモノ", pending: "")
        assertComposes("kokodehaKIMONOwo", text: "ここではキモノを", pending: "")
        // 1 つの音の綴りのどれかの字が大文字ならカタカナ
        assertComposes("Kya", text: "キャ", pending: "")
        assertComposes("kYa", text: "キャ", pending: "")
        assertComposes("SHAtsu", text: "シャつ", pending: "")
    }

    func testR31ShiftedNAndSokuonAndLongVowel() {
        assertComposes("PANda", text: "パンだ", pending: "")
        assertComposes("PANNda", text: "パンだ", pending: "")
        assertComposes("KITTO", text: "キット", pending: "")
        assertComposes("SU-PA-", text: "スーパー", pending: "")
        var composer = compose("PAN")
        composer.flush()
        XCTAssertEqual(composer.text, "パン")
    }

    func testR32ShiftedPendingIsShownAsTyped() {
        var composer = compose("koKY")
        XCTAssertEqual(composer.text, "こ")
        XCTAssertEqual(composer.pending, "ky")
        XCTAssertEqual(composer.displayedPending, "KY")
        composer.deleteBackward()
        XCTAssertEqual(composer.displayedPending, "K")
        // 綴りにならない字は打ったとおりの大文字・小文字でラテン文字のまま
        assertComposes("Kq", text: "Kq", pending: "")
    }

    // ⌃; のための打ったとおりの字
    func testR33TypedTextKeepsKeystrokes() {
        XCTAssertEqual(compose("apple").typedText, "apple")
        XCTAssertEqual(compose("konnnichiha").typedText, "konnnichiha")
        XCTAssertEqual(compose("macbook").typedText, "macbook")
        XCTAssertEqual(compose("KIMONO").typedText, "KIMONO")
        XCTAssertEqual(compose("kok").typedText, "kok")

        var flushed = compose("kan")
        flushed.flush()
        XCTAssertEqual(flushed.typedText, "kan")

        var transformed = compose("kimono")
        transformed.transformText(katakana(from:))
        XCTAssertEqual(transformed.text, "キモノ")
        XCTAssertEqual(transformed.typedText, "kimono")

        var deleted = compose("kanji")
        deleted.deleteBackward()
        XCTAssertEqual(deleted.typedText, "kan")

        var removed = compose("kyouto")
        removed.removePrefix(2)
        XCTAssertEqual(removed.text, "うと")
        XCTAssertEqual(removed.typedText, "uto")
    }

    // 区切りの途中まで消えたときは、残りの打鍵が分からないので残りの字そのもの
    func testR34PartlyRemovedChunkFallsBackToItsText() {
        var removed = compose("kyaku")
        removed.removePrefix(1)
        XCTAssertEqual(removed.typedText, "ゃku")
    }

    // 大文字で始めた連なり: 読めない字があればラテン文字。小文字の後の大文字から新しい連なり
    func testR35RunStartedWithUppercase() {
        XCTAssertFalse(compose("KIMONO").runIsLatin)
        XCTAssertTrue(compose("Apple").runIsLatin)
        XCTAssertFalse(compose("IIJ").runIsLatin)
        XCTAssertFalse(compose("apple").runIsLatin, "連なりが無ければラテン文字の扱いにしない")

        var pendingLeft = compose("IIJ")
        pendingLeft.resolveRunPendingAsLatin()
        XCTAssertTrue(pendingLeft.runIsLatin)
        XCTAssertEqual(pendingLeft.typedText, "IIJ")

        let afterKana = compose("kanjiApple")
        XCTAssertEqual(afterKana.textBeforeRun, "かんじ")
        XCTAssertTrue(afterKana.runIsLatin)

        let twoRuns = compose("KIMONOwoAKAI")
        XCTAssertEqual(twoRuns.textBeforeRun, "キモノを")
        XCTAssertTrue(compose("Mac").runWouldBeLatin(after: "B"))
        XCTAssertFalse(compose("KIMONOwo").runWouldBeLatin(after: "A"))

        var deleted = compose("KIMOQ")
        deleted.deleteBackward()
        XCTAssertTrue(deleted.runIsLatin, "消した残りも、次の字を打つまではラテン文字のまま")
        XCTAssertEqual(deleted.typedText, "KIMO")
        deleted.reparseRunAfterDelete()
        XCTAssertFalse(deleted.runIsLatin)
        XCTAssertEqual(deleted.text, "キモ")
    }

    // 頭だけ大文字の連なりは、続けて小文字で打った音もカタカナ。全部を大文字で打った連なりの小文字はひらがな(ユーザ指定 2026-12-08)
    func testR36CapitalizedRunContinuesInKatakana() {
        assertComposes("Ya", text: "ヤ", pending: "")
        assertComposes("Yama", text: "ヤマ", pending: "")
        assertComposes("Yam", text: "ヤ", pending: "m")
        assertComposes("Yamada", text: "ヤマダ", pending: "")
        assertComposes("Kitta", text: "キッタ", pending: "")
        assertComposes("Hontou", text: "ホントウ", pending: "")
        assertComposes("kanjiYamada", text: "かんじヤマダ", pending: "")
        assertComposes("YamadaTarou", text: "ヤマダタロウ", pending: "")
        assertComposes("KIMONOwo", text: "キモノを", pending: "")
        assertComposes("Ika", text: "イカ", pending: "")
        XCTAssertEqual(compose("Yam").displayedPending, "m", "打ちかけは打ったとおりの小文字で見せる")
        XCTAssertEqual(compose("Yamada").typedText, "Yamada")

        var flushed = compose("Nihon")
        flushed.flush()
        XCTAssertEqual(flushed.text, "ニホン")

        var deleted = compose("Ya")
        deleted.deleteBackward()
        deleted.deleteBackward()
        deleted.input("k")
        deleted.input("a")
        XCTAssertEqual(deleted.text, "か", "連なりを消し切った後の小文字はひらがな")
    }

    func testR28DiscardPendingDropsOnlyPending() {
        var composer = compose("kanz")
        composer.discardPending()
        XCTAssertEqual(composer.text, "かん")
        XCTAssertEqual(composer.pending, "")
    }

    func testR25TableOutputsOnlyHiraganaAndLongVowelMark() {
        for (key, kana) in RomajiComposer.table {
            for scalar in kana.unicodeScalars {
                let isHiragana = (0x3041...0x3096).contains(scalar.value)
                XCTAssertTrue(isHiragana || scalar.value == 0x30FC, "\(key) -> \(kana)")
            }
        }
    }
}
