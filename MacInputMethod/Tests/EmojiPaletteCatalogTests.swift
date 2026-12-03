import XCTest

/// 一覧のウインドウの絵文字のタブ(EmojiPaletteCatalog)の検査
final class EmojiPaletteCatalogTests: XCTestCase {
    private let everythingDisplayable = EmojiPaletteCatalog.sections(isDisplayable: { _ in true })

    private func section(_ title: String, in sections: [EmojiPaletteCatalog.Section]) throws -> EmojiPaletteCatalog.Section {
        try XCTUnwrap(sections.first { $0.title == title }, title)
    }

    // iPhone 版の分類の並び(顔→食べ物→動物→行動→物→乗り物→国旗→記号)と frenchName
    func testSectionsAreTheEightIPhoneCategoriesInOrder() {
        XCTAssertEqual(everythingDisplayable.map(\.title), [
            "Personnes", "Nourriture et boissons", "Animaux et nature", "Activités",
            "Objets", "Voyages et lieux", "Drapeaux", "Symboles",
        ])
    }

    func testWhenEverythingIsDisplayableEachCategoryHasAllIPhoneEmojis() throws {
        let expected: [(String, [String])] = [
            ("Personnes", AppleEmojiCatalog.people),
            ("Nourriture et boissons", AppleEmojiCatalog.foodAndDrink),
            ("Animaux et nature", AppleEmojiCatalog.nature),
            ("Activités", AppleEmojiCatalog.activity),
            ("Objets", AppleEmojiCatalog.objects),
            ("Voyages et lieux", AppleEmojiCatalog.travelAndPlaces),
            ("Drapeaux", AppleEmojiCatalog.flags),
            ("Symboles", AppleEmojiCatalog.symbols),
        ]
        for (title, emojis) in expected {
            XCTAssertEqual(try section(title, in: everythingDisplayable).emojis.count, emojis.count, title)
        }
    }

    // 小分けの区切りは iPhone 版と同じ(顔と人の最初の小分けは 😀 から)
    func testPeopleKeepsIPhoneSubgroups() throws {
        let people = try section("Personnes", in: everythingDisplayable)
        XCTAssertEqual(people.groups.count, AppleEmojiCatalog.peopleSections.count)
        XCTAssertEqual(people.groups.first?.first, "😀")
    }

    func testEmojiTheMacCannotDisplayIsDroppedAndNothingElse() throws {
        let sections = EmojiPaletteCatalog.sections(isDisplayable: { $0 != "🫩" })
        let all = sections.flatMap(\.emojis)
        XCTAssertFalse(all.contains("🫩"))
        XCTAssertEqual(all.count, everythingDisplayable.flatMap(\.emojis).count - 1)
        XCTAssertEqual(try section("Drapeaux", in: sections), try section("Drapeaux", in: everythingDisplayable))
    }

    func testFlagsAreSplitIntoCountriesTerritoriesAndOthersInThatOrder() throws {
        let groups = try section("Drapeaux", in: everythingDisplayable).groups
        XCTAssertEqual(groups.count, 3)
        XCTAssertTrue(groups[0].contains("🇯🇵"))
        XCTAssertTrue(groups[0].contains("🇫🇷"))
        XCTAssertTrue(groups[1].contains("🇬🇵"))
        XCTAssertTrue(groups[1].contains("🇵🇫"))
        XCTAssertEqual(Set(groups[2]), ["🏴󠁧󠁢󠁷󠁬󠁳󠁿", "🇮🇨", "🇽🇰", "🇨🇶", "🇪🇺", "🎌"])
    }

    func testFlagGroupsTogetherAreAllFlagsWithoutDuplicates() throws {
        let flags = try section("Drapeaux", in: everythingDisplayable).emojis
        XCTAssertEqual(flags.count, AppleEmojiCatalog.flags.count)
        XCTAssertEqual(Set(flags), Set(AppleEmojiCatalog.flags))
    }

    func testFlagHelpIsTheIPhoneFlagName() {
        XCTAssertEqual(EmojiPaletteCatalog.helpText(for: "🇯🇵"), "Japon")
        XCTAssertEqual(EmojiPaletteCatalog.helpText(for: "🇪🇺"), "Union européenne")
    }

    func testOtherEmojiHelpIsTheUnicodeName() {
        XCTAssertEqual(EmojiPaletteCatalog.helpText(for: "😀"), "GRINNING FACE")
    }

    func testNoEmojiContainsFullwidthFormsOrIdeographicSpace() {
        for emoji in everythingDisplayable.flatMap(\.emojis) {
            let forbidden = emoji.unicodeScalars.contains { (0xFF00...0xFFEF).contains($0.value) || $0.value == 0x3000 }
            XCTAssertFalse(forbidden, emoji)
        }
    }

    func testNoCategoryHasDuplicates() {
        for section in everythingDisplayable {
            XCTAssertEqual(Set(section.emojis).count, section.emojis.count, section.title)
        }
    }

    // この Mac(macOS 27)の Apple Color Emoji は、合成のある絵文字も 1 字形で描ける
    func testThisMacCanDisplayComposedEmojis() {
        for emoji in ["😀", "❤️", "🇯🇵", "🏴󠁧󠁢󠁷󠁬󠁳󠁿", "#️⃣", "👨‍👩‍👧"] {
            XCTAssertTrue(AppleColorEmoji.canDisplay(emoji), emoji)
        }
    }

    // カップルは左右の半分の 2 字形で描かれるが、表示できるので一覧に残る
    func testThisMacKeepsCouplesDrawnAsTwoHalves() {
        let shown = EmojiPaletteCatalog.sections.flatMap(\.emojis)
        XCTAssertTrue(shown.contains("👩‍❤️‍👨"))
        XCTAssertTrue(shown.contains("👨‍❤️‍💋‍👨"))
    }

    // 絵文字でない字や、Apple Color Emoji に無い字は描けない扱い
    func testPlainLettersAndUnassignedCodePointsAreNotDisplayable() {
        XCTAssertFalse(AppleColorEmoji.canDisplay("a"))
        XCTAssertFalse(AppleColorEmoji.canDisplay("\u{1FAFF}"))
    }

    // 合成されない ZWJ の連結(部品 2 つが 2 字形のまま)は描けない扱い
    func testUncomposedZWJSequenceIsNotDisplayable() {
        XCTAssertFalse(AppleColorEmoji.canDisplay("😀\u{200D}😀"))
    }

    // ZWJ の無い列が 2 字形になるもの(旗 2 つ)は描けない扱い
    func testTwoGlyphsWithoutZWJAreNotDisplayable() {
        XCTAssertFalse(AppleColorEmoji.canDisplay("🇯🇵🇫🇷"))
    }
}
