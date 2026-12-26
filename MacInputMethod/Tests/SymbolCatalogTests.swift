import XCTest

/// 記号の一覧ウインドウに並べる記号(SymbolCatalog)の検査
final class SymbolCatalogTests: XCTestCase {
    private var allSymbols: [String] {
        SymbolCatalog.sections.flatMap(\.symbols)
    }

    private func symbols(in title: String) throws -> [String] {
        try XCTUnwrap(SymbolCatalog.sections.first { $0.title == title }, title).symbols
    }

    func testSectionsAreTheTenHeadingsInOrder() {
        XCTAssertEqual(SymbolCatalog.sections.map(\.title), [
            "よく使う記号", "図形", "括弧と引用符", "通貨", "単位", "数学", "上付き・下付き", "矢印", "音楽", "囲み文字",
        ])
    }

    // iPhone 版で増えた記号(3971〜3977)。基本記号の末尾の 6 字と、F.3 のすべての地域の引用符
    func testSymbolsAddedOnIPhoneAreListed() throws {
        XCTAssertEqual(try symbols(in: "よく使う記号").suffix(6), ["–", "—", "•", "§", "¡", "¿"])
        let quotes = try symbols(in: "括弧と引用符")
        for quote in ["«", "»", "\u{201E}", "\u{201C}", "\u{201D}", "‹", "›", "\u{201A}", "\u{2018}", "\u{2019}", "〝", "〟"] {
            XCTAssertTrue(quotes.contains(quote), quote)
        }
    }

    func testNoSectionIsEmpty() {
        for section in SymbolCatalog.sections {
            XCTAssertFalse(section.symbols.isEmpty, section.title)
        }
    }

    func testNoSymbolConsistsOnlyOfASCII() {
        for symbol in allSymbols {
            XCTAssertFalse(symbol.unicodeScalars.allSatisfy(\.isASCII), symbol)
        }
    }

    func testASCIIBracketsAndOperatorsAreDroppedButMixedSymbolsKept() throws {
        XCTAssertEqual(try symbols(in: "括弧と引用符").prefix(2), ["『", "』"])
        let math = try symbols(in: "数学")
        XCTAssertEqual(math.prefix(2), ["±", "×"])
        XCTAssertTrue(try symbols(in: "単位").contains("N\u{00B0}"))
        XCTAssertFalse(try symbols(in: "通貨").contains("$"))
    }

    func testNoSymbolContainsFullwidthOrHalfwidthForms() {
        for symbol in allSymbols {
            let forbidden = symbol.unicodeScalars.contains { (0xFF00...0xFFFD).contains($0.value) }
            XCTAssertFalse(forbidden, symbol)
        }
    }

    // 和文の空白(U+3000)は入れない(ユーザ指定 2026-11-30)
    func testNoSymbolContainsIdeographicSpace() {
        for symbol in allSymbols {
            XCTAssertFalse(symbol.unicodeScalars.contains { $0.value == 0x3000 }, symbol)
        }
    }

    func testNoDuplicateWithinASection() {
        for section in SymbolCatalog.sections {
            XCTAssertEqual(Set(section.symbols).count, section.symbols.count, section.title)
        }
    }

    func testDuplicatesAcrossSectionsAreKept() throws {
        XCTAssertTrue(try symbols(in: "よく使う記号").contains("→"))
        XCTAssertTrue(try symbols(in: "矢印").contains("→"))
    }

    func testCommonSymbolsArePresent() {
        for symbol in ["★", "※", "〒", "→", "℃", "①"] {
            XCTAssertTrue(allSymbols.contains(symbol), symbol)
        }
    }

    func testCelsiusComesFirstInUnits() throws {
        XCTAssertEqual(try symbols(in: "単位").prefix(2), ["℃", "℉"])
    }
}
