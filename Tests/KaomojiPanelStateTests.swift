import XCTest
@testable import EcrituConversion

// 顔文字パネルの選択規則(KaomojiPanelState)。期待値は段 4 設計の期待表から決めた具体値
@MainActor
final class KaomojiPanelStateTests: XCTestCase {
    private let searchCategory = KaomojiCategory(kind: .search)
    private let existingCategory = KaomojiCategory(kind: .existing)

    // 読みの候補と、その読みの結果が空でないものを 1 つ取る(カタログの語彙が変わっても成り立つように)
    private func sampleReading() throws -> String {
        let reading = KaomojiCatalog.readings(prefix: nil).first { !KaomojiCatalog.entries(forReading: $0).isEmpty }
        return try XCTUnwrap(reading)
    }

    func testInitialSelectionIsExistingWithoutSearchState() {
        let state = KaomojiPanelState()
        XCTAssertEqual(state.selectedCategory.id, "existing")
        XCTAssertNil(state.selectedReadingPrefix)
        XCTAssertNil(state.selectedReading)
    }

    // 検索の見出しは清音→濁音→半濁音の順(初出順だと[が]が[か]より先、[ぴ][び][ひ]などになっていた)
    func testReadingIndexHeadingsPutSeionBeforeDakuonAndHandakuon() throws {
        let headings = KaomojiCatalog.readingIndexHeadings
        for (former, latter) in [("か", "が"), ("は", "ば"), ("ば", "ぱ"), ("ひ", "び"), ("び", "ぴ"), ("ふ", "ぶ"), ("ぶ", "ぷ")] {
            let formerIndex = try XCTUnwrap(headings.firstIndex(of: former), former)
            let latterIndex = try XCTUnwrap(headings.firstIndex(of: latter), latter)
            XCTAssertLessThan(formerIndex, latterIndex, "\(former) は \(latter) より前")
        }
        XCTAssertEqual(headings.first, "あ")
    }

    func testCategoriesStartWithExistingShortcutSearch() {
        let ids = KaomojiPanelState.categories.map(\.id)
        XCTAssertEqual(Array(ids.prefix(3)), ["existing", "shortcut", "search"])
    }

    func testCategoriesPutDisplayOrderedImportedFirstThenRemainingInImportedOrder() {
        let ids = KaomojiPanelState.categories.map(\.id)
        let importedSet = Set(KaomojiCatalog.importedCategoryOrder)
        let ordered = KaomojiCatalog.displayCategoryOrder.filter { importedSet.contains($0) }
        let remaining = KaomojiCatalog.importedCategoryOrder.filter { !ordered.contains($0) }
        XCTAssertEqual(Array(ids.dropFirst(3)), (ordered + remaining).map { "imported:\($0)" })
        // きらめき と 愛 が先頭(3724、ユーザ指定)
        XCTAssertEqual(Array(ids[3..<6]), ["imported:etincelles", "imported:amour", "imported:rire"])
    }

    // 最後に開いていた区分で開く(3726、ユーザ指定)。覚えるのは区分だけで、検索の頭の字・読みは覚えない
    func testReopensWithLastSelectedCategory() throws {
        let suiteName = "KaomojiPanelStateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(KaomojiPanelState(defaults: defaults).selectedCategoryID, "existing")

        let first = KaomojiPanelState(defaults: defaults)
        first.selectCategory(id: "imported:amour")
        XCTAssertEqual(KaomojiPanelState(defaults: defaults).selectedCategoryID, "imported:amour")

        first.selectCategory(searchCategory)
        first.selectReadingPrefix("か")
        first.selectReading("かお")
        let reopened = KaomojiPanelState(defaults: defaults)
        XCTAssertEqual(reopened.selectedCategoryID, "search")
        XCTAssertNil(reopened.selectedReadingPrefix)
        XCTAssertNil(reopened.selectedReading)
    }

    func testUnknownRememberedCategoryFallsBackToExisting() throws {
        let suiteName = "KaomojiPanelStateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("imported:inexistant", forKey: KaomojiPanelState.lastCategoryDefaultsKey)
        XCTAssertEqual(KaomojiPanelState(defaults: defaults).selectedCategoryID, "existing")
    }

    func testCategoryIDsAreUnique() {
        let ids = KaomojiPanelState.categories.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testSelectingSearchKeepsPrefixAndReading() {
        let state = KaomojiPanelState()
        state.selectCategory(searchCategory)
        state.selectReadingPrefix("か")
        state.selectReading("かお")
        state.selectCategory(searchCategory)
        XCTAssertEqual(state.selectedCategory.id, "search")
        XCTAssertEqual(state.selectedReadingPrefix, "か")
        XCTAssertEqual(state.selectedReading, "かお")
    }

    func testSelectingNonSearchCategoryClearsPrefixAndReading() {
        let state = KaomojiPanelState()
        state.selectCategory(searchCategory)
        state.selectReadingPrefix("か")
        state.selectReading("かお")
        state.selectCategory(existingCategory)
        XCTAssertEqual(state.selectedCategory.id, "existing")
        XCTAssertNil(state.selectedReadingPrefix)
        XCTAssertNil(state.selectedReading)
    }

    func testSelectReadingPrefixSetsPrefixAndClearsReading() {
        let state = KaomojiPanelState()
        state.selectReading("かお")
        state.selectReadingPrefix("さ")
        XCTAssertEqual(state.selectedReadingPrefix, "さ")
        XCTAssertNil(state.selectedReading)
    }

    func testSelectCategoryByIDChangesOnlyTheID() {
        let state = KaomojiPanelState()
        state.selectReadingPrefix("か")
        state.selectReading("かお")
        state.selectCategory(id: "imported:rire")
        XCTAssertEqual(state.selectedCategory.id, "imported:rire")
        XCTAssertEqual(state.selectedReadingPrefix, "か")
        XCTAssertEqual(state.selectedReading, "かお")
    }

    func testUnknownIDFallsBackToExisting() {
        let state = KaomojiPanelState()
        state.selectCategory(id: "imported:inexistant")
        XCTAssertEqual(state.selectedCategory.id, "existing")
    }

    func testClearReadingKeepsPrefix() {
        let state = KaomojiPanelState()
        state.selectReadingPrefix("か")
        state.selectReading("かお")
        state.clearReading()
        XCTAssertEqual(state.selectedReadingPrefix, "か")
        XCTAssertNil(state.selectedReading)
    }

    func testEntriesForShortcutReturnsGivenArray() {
        let state = KaomojiPanelState()
        state.selectCategory(id: "shortcut")
        XCTAssertEqual(state.entries(shortcutEntries: ["(a)", "(b)"]), ["(a)", "(b)"])
    }

    func testEntriesForExistingComeFromCatalog() {
        let state = KaomojiPanelState()
        XCTAssertFalse(KaomojiCatalog.existingEntries.isEmpty)
        XCTAssertEqual(state.entries(shortcutEntries: ["(a)"]), KaomojiCatalog.existingEntries)
    }

    func testEntriesForImportedComeFromCatalog() {
        let state = KaomojiPanelState()
        state.selectCategory(id: "imported:rire")
        let expected = KaomojiCatalog.entries(forImportedCategory: "rire")
        XCTAssertFalse(expected.isEmpty)
        XCTAssertEqual(state.entries(shortcutEntries: ["(a)"]), expected)
    }

    func testEntriesForSearchAreEmpty() {
        let state = KaomojiPanelState()
        state.selectCategory(searchCategory)
        XCTAssertEqual(state.entries(shortcutEntries: ["(a)"]), [])
    }

    func testSearchResultsAreEmptyWithoutReading() {
        let state = KaomojiPanelState()
        XCTAssertEqual(state.searchResults, [])
        state.selectReading("")
        XCTAssertEqual(state.searchResults, [])
    }

    func testSearchResultsForReadingComeFromCatalog() throws {
        let reading = try sampleReading()
        let state = KaomojiPanelState()
        state.selectReading(reading)
        XCTAssertFalse(state.searchResults.isEmpty)
        XCTAssertEqual(state.searchResults, KaomojiCatalog.entries(forReading: reading))
    }

    // 4166(ユーザ指定): 検索は かな 3×3+わ で打った読みで前方一致。入るのは ひらがなと ー だけ。小゛゜ は後置で直前の字を替え、
    // 削除は 1 字、長押しで全部。打ち足すと選んでいた読みは外れ、読みの一覧に戻る
    func testSearchQueryTypingFiltersByPrefix() {
        let state = KaomojiPanelState()
        state.appendSearchKana("か")
        XCTAssertEqual(state.searchQuery, "か")
        XCTAssertEqual(state.searchReadings, KaomojiCatalog.readings(prefix: "か"))
        state.applySearchPostModifier()
        XCTAssertEqual(state.searchQuery, "が")
        state.appendSearchKana("、")
        state.appendSearchKana("カ")
        state.appendSearchKana(" ")
        state.appendSearchKana("ゐ")
        XCTAssertEqual(state.searchQuery, "が")
        state.appendSearchKana("ー")
        XCTAssertEqual(state.searchQuery, "がー")
        state.deleteSearchCharacter()
        XCTAssertEqual(state.searchQuery, "が")
        state.deleteSearchCharacter()
        XCTAssertNil(state.selectedReadingPrefix)
        XCTAssertEqual(state.searchReadings, KaomojiCatalog.readings(prefix: nil))
        // つ → っ(小書き)
        state.appendSearchKana("つ")
        state.applySearchPostModifier()
        XCTAssertEqual(state.searchQuery, "っ")
        state.clearSearchQuery()
        XCTAssertEqual(state.searchQuery, "")
        // 読みを選んだあとに打ち足すと読みの一覧に戻る
        if let reading = KaomojiCatalog.readings(prefix: nil).first {
            state.selectReading(reading)
            state.appendSearchKana("あ")
            XCTAssertNil(state.selectedReading)
        }
    }

    // 4175(ユーザ指定): 読みの入力欄のフォーカス。最初は無し(4177)、打つ・入力欄をタップ(focusSearchField)すると付き、読みを選ぶ・全部消すと外れる
    func testSearchFieldFocus() {
        let state = KaomojiPanelState()
        XCTAssertFalse(state.isSearchFieldFocused, "最初は読みが空なので外れている(4177)")
        state.appendSearchKana("か")
        state.deleteSearchCharacter()
        XCTAssertFalse(state.isSearchFieldFocused, "全部消すと外れる")
        state.focusSearchField()
        XCTAssertTrue(state.isSearchFieldFocused)
        state.appendSearchKana("き")
        XCTAssertTrue(state.isSearchFieldFocused)
        if let reading = state.searchReadings.first {
            state.selectReading(reading)
            XCTAssertFalse(state.isSearchFieldFocused, "読みを選ぶと外れる")
            state.focusSearchField()
            XCTAssertTrue(state.isSearchFieldFocused)
            XCTAssertNil(state.selectedReading, "フォーカスが戻ると読みの一覧に戻る")
        }
        state.clearSearchQuery()
        XCTAssertFalse(state.isSearchFieldFocused, "長押しで全部消しても外れる")
    }

    // 読みの一覧は ForEach(id: \.self) の遅延の並びなので、同じ読みが 2 度あると落ちうる(4169)
    func testSearchReadingsAreUnique() {
        let readings = KaomojiCatalog.readings(prefix: nil)
        XCTAssertEqual(Set(readings).count, readings.count)
    }

    func testSearchReadingsFollowPrefix() {
        let state = KaomojiPanelState()
        XCTAssertEqual(state.searchReadings, KaomojiCatalog.readings(prefix: nil))
        state.selectReadingPrefix("か")
        XCTAssertEqual(state.searchReadings, KaomojiCatalog.readings(prefix: "か"))
    }

    func testIsShortcutCategorySelectedOnlyForShortcut() {
        let state = KaomojiPanelState()
        XCTAssertFalse(state.isShortcutCategorySelected)
        state.selectCategory(id: "shortcut")
        XCTAssertTrue(state.isShortcutCategorySelected)
        state.selectCategory(searchCategory)
        XCTAssertFalse(state.isShortcutCategorySelected)
        XCTAssertTrue(state.isSearchCategorySelected)
    }

    // ショートカットのカーソル位置の印 ‸(3735): 入れる文字列は印を除いたもの、カーソルは印の位置(末尾からの UTF-16 数)へ戻す
    func testShortcutCursorMarkerPlacement() {
        let cases: [(String, String, Int)] = [
            ("(‸)", "()", 1), ("『‸』", "『』", 1), ("[設定]-[‸]-[]", "[設定]-[]-[]", 4), ("-[‸]", "-[]", 1),
            // 印が無い・末尾にある → 動かさない。先頭 → 全体の長さぶん戻す
            ("()", "()", 0), ("abc‸", "abc", 0), ("‸abc", "abc", 3),
            // 2 つめ以降の印も消し、最初の印の位置へ
            ("a‸b‸c", "abc", 2),
            // 戻す量は UTF-16 単位(絵文字は 2)
            ("(‸😀)", "(😀)", 3),
        ]
        for (registered, inserted, offset) in cases {
            let placement = ShortcutCursorMarker.placement(for: registered)
            XCTAssertEqual(placement.insertedText, inserted, registered)
            XCTAssertEqual(placement.cursorOffsetFromEnd, offset, registered)
        }
    }

    // 初期ショートカットの括弧は印つき(ユーザ指定 3735)。印の無い旧形は残っていない
    func testInitialShortcutsUseCursorMarker() throws {
        let url = URL(fileURLWithPath: ecrituRepositoryRoot).appendingPathComponent("KeyboardExtension/InitialShortcutVocabMigration.json")
        let entries = try JSONDecoder().decode([String].self, from: Data(contentsOf: url))
        // [設定]-[一般]-… と [設定]-[アプリ]-… は 3769 で追加(既存の端末にも配る。ContentView+Bootstrap の initialShortcutEntriesAddedWithDelivery と同じ文字列)
        for expected in ["(‸)", "『‸』", "[設定]-[‸]-[]", "[設定]-[一般]-[‸]-[]", "[設定]-[アプリ]-[‸]-[]", "-[‸]"] {
            XCTAssertTrue(entries.contains(expected), expected)
        }
        for old in ["()", "[設定]-[]-[]", "-[]"] {
            XCTAssertFalse(entries.contains(old), old)
        }
    }
}
