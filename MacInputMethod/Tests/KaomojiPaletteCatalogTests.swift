import XCTest

/// 一覧のウインドウの顔文字のタブ(KaomojiPaletteCatalog)の検査
final class KaomojiPaletteCatalogTests: XCTestCase {
    private func entries(of id: String) throws -> [String] {
        try XCTUnwrap(KaomojiPaletteCatalog.sections.first { $0.id == id }, id).entries
    }

    func testHeadingsAreBaseThenTheSeventeenCategoriesInIPhoneOrder() {
        XCTAssertEqual(KaomojiPaletteCatalog.sections.map(\.title), [
            "Base (基本)",
            "Étincelles (きらめき/キラキラ)",
            "Amour (愛)",
            "Sourire / Rire (笑顔)",
            "Kawaii / Chou (かわいい)",
            "Timide (照れ)",
            "Stress / Panique (焦り)",
            "Déçu / Déprimé (がっかり)",
            "Triste (悲しい)",
            "En colère (怒り)",
            "Surprise (驚き)",
            "Dodo (眠い)",
            "Coucou (挨拶)",
            "Excité / Crazy (興奮)",
            "Action (動き)",
            "Bizarre (奇妙)",
            "Héros (キャラ)",
            "Spécial (特殊)",
        ])
        XCTAssertEqual(KaomojiPaletteCatalog.searchTitle, "Recherche (検索)")
    }

    func testBaseStartsWithTheLegacyEntriesInOrder() throws {
        XCTAssertEqual(try entries(of: "existing").prefix(4), ["^_^", "^ ^", "^ - ^", "^^"])
    }

    // 中身は iPhone 版の分類の全部を同じ順で(和文の空白だけ空白 2 つに)
    func testImportedCategoriesKeepAllIPhoneEntriesInOrder() throws {
        for key in ["rire", "amour"] {
            let iPhone = KaomojiCatalog.entries(forImportedCategory: key)
                .map { $0.replacingOccurrences(of: "\u{3000}", with: "  ") }
            XCTAssertFalse(iPhone.isEmpty, key)
            XCTAssertEqual(try entries(of: key), iPhone, key)
        }
    }

    // U+3000 は 1 つにつき空白 2 つに(ユーザ指定 2026-12-02)
    func testIdeographicSpaceBecomesTwoSpaces() throws {
        let base = try entries(of: "existing")
        XCTAssertTrue(base.contains("(  oдo)"))
        XCTAssertFalse(base.contains("(\u{3000}oдo)"))
        XCTAssertEqual(KaomojiPaletteCatalog.displayed(["a\u{3000}b\u{3000}"]), ["a  b  "])
    }

    // 置き換えで同じになったものは 1 つにする
    func testEntriesThatBecomeEqualAfterReplacementAreMerged() {
        XCTAssertEqual(KaomojiPaletteCatalog.displayed(["a\u{3000}b", "a  b"]), ["a  b"])
    }

    func testNoDisplayedKaomojiContainsFullwidthFormsOrIdeographicSpace() {
        let readingEntries = KaomojiCatalog.allReadings.flatMap { KaomojiPaletteCatalog.entries(forReading: $0) }
        for kaomoji in KaomojiPaletteCatalog.sections.flatMap(\.entries) + readingEntries {
            let forbidden = kaomoji.unicodeScalars.contains { (0xFF00...0xFFEF).contains($0.value) || $0.value == 0x3000 }
            XCTAssertFalse(forbidden, kaomoji)
        }
    }

    func testNoCategoryHasDuplicates() {
        for section in KaomojiPaletteCatalog.sections {
            XCTAssertEqual(Set(section.entries).count, section.entries.count, section.title)
        }
    }

    func testReadingHeadingsStartWithAllThenA() {
        XCTAssertEqual(KaomojiPaletteCatalog.readingHeadings.prefix(2), ["全", "あ"])
    }

    func testHeadingAListsOnlyReadingsStartingWithA() {
        let readings = KaomojiPaletteCatalog.readings(heading: "あ")
        XCTAssertTrue(readings.contains("あせ"))
        XCTAssertTrue(readings.allSatisfy { $0.hasPrefix("あ") })
    }

    func testAllHeadingListsEveryReading() {
        let readings = KaomojiPaletteCatalog.readings(heading: "全")
        XCTAssertTrue(readings.contains("あせ"))
        XCTAssertTrue(readings.contains("あいーん"))
        XCTAssertEqual(readings.count, KaomojiCatalog.importedEntriesByReading.count)
    }

    func testReadingListsItsKaomojis() {
        XCTAssertEqual(KaomojiPaletteCatalog.entries(forReading: "あざらし"), ["ᶘ ᵒᴥᵒᶅ"])
        XCTAssertEqual(KaomojiPaletteCatalog.entries(forReading: "あせ").prefix(2), ["(´ε`;)", "(;一_一)"])
    }
}
