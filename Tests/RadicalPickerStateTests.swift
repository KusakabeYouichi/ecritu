import XCTest
@testable import EcrituConversion

// 部首ピッカーの選択と一覧の組み立て規則(RadicalPickerState / RadicalPickerListing)。
// 期待値は段 5 設計の期待表から決めた具体値
@MainActor
final class RadicalPickerStateTests: XCTestCase {
    private func makeForm(_ form: String, radical: Int, strokes: Int, traditional: Int? = nil) -> RadicalForm {
        RadicalForm(
            form: form, radical: radical, strokes: strokes, strokesTraditional: traditional,
            name: form, categories: ["偏"]
        )
    }

    private func makeEntry(_ character: String, total: Int) -> KanjiRadicalFileIndex.Entry {
        KanjiRadicalFileIndex.Entry(
            character: character, residualStrokes: 0, kuten: "", readings: "", totalStrokes: total
        )
    }

    private func markerStrokes(_ items: [(id: String, kind: RadicalListItem)]) -> [Int] {
        items.compactMap {
            if case .strokeMarker(let strokes) = $0.kind { return strokes }
            return nil
        }
    }

    // MARK: 選択

    func testInitialSelectionIsHenWithoutForm() {
        let state = RadicalPickerState()
        XCTAssertEqual(state.selectedCategory, .leftSide)
        XCTAssertNil(state.selectedForm)
    }

    func testSelectCategoryClearsOpenForm() {
        let state = RadicalPickerState()
        state.selectForm(makeForm("氵", radical: 85, strokes: 3))
        state.selectCategory(.crown)
        XCTAssertEqual(state.selectedCategory, .crown)
        XCTAssertNil(state.selectedForm)
    }

    func testSelectFormAndClearFormKeepCategory() {
        let state = RadicalPickerState()
        state.selectCategory(.foot)
        let form = makeForm("灬", radical: 86, strokes: 4)
        state.selectForm(form)
        XCTAssertEqual(state.selectedForm, form)
        XCTAssertEqual(state.selectedCategory, .foot)
        state.clearForm()
        XCTAssertNil(state.selectedForm)
        XCTAssertEqual(state.selectedCategory, .foot)
    }

    // MARK: 字の一覧

    func testCharacterListItemsInsertMarkerWhenTotalChangesAndSkipUnknown() {
        let entries = [
            makeEntry("a", total: 3), makeEntry("b", total: 3), makeEntry("c", total: 4),
            makeEntry("d", total: 0), makeEntry("e", total: 5)
        ]
        let items = RadicalPickerListing.characterListItems(entries: entries)
        XCTAssertEqual(
            items.map(\.id),
            ["total-3", "char-a", "char-b", "total-4", "char-c", "char-d", "total-5", "char-e"]
        )
    }

    func testCharacterListItemsForTwoUnknownThenKnownMarkAtFirstKnownOnly() {
        let entries = [makeEntry("a", total: 0), makeEntry("b", total: 0), makeEntry("c", total: 7)]
        let items = RadicalPickerListing.characterListItems(entries: entries)
        XCTAssertEqual(items.map(\.id), ["char-a", "char-b", "total-7", "char-c"])
    }

    func testCharacterListItemsForEmptyEntriesIsEmpty() {
        XCTAssertTrue(RadicalPickerListing.characterListItems(entries: []).isEmpty)
    }

    // MARK: 部首の一覧

    func testRadicalListItemsInsertMarkerWhenStrokesChange() {
        let f1 = makeForm("A", radical: 1, strokes: 2)
        let f2 = makeForm("B", radical: 2, strokes: 2)
        let f3 = makeForm("C", radical: 3, strokes: 3)
        let items = RadicalPickerListing.radicalListItems(forms: [f1, f2, f3], strokeChoices: RadicalStrokeChoices())
        XCTAssertEqual(items.map(\.id), ["marker-2", f1.id, f2.id, "marker-3", f3.id])
    }

    func testRadicalListItemsForRealCatalogStartWithMarkerAndAscendingUniqueStrokes() throws {
        KanjiRadicalCatalog.resourceDirectoryURLOverride = URL(
            fileURLWithPath: "\(ecrituRepositoryRoot)/references", isDirectory: true
        )
        defer { KanjiRadicalCatalog.resourceDirectoryURLOverride = nil }
        let choices = RadicalStrokeChoices()
        let forms = KanjiRadicalCatalog.forms(in: .leftSide, choices: choices)
        XCTAssertFalse(forms.isEmpty)
        let items = RadicalPickerListing.radicalListItems(forms: forms, strokeChoices: choices)
        let first = try XCTUnwrap(items.first)
        guard case .strokeMarker = first.kind else {
            return XCTFail("先頭が区切りではない: \(first.id)")
        }
        let strokes = markerStrokes(items)
        XCTAssertEqual(strokes, Array(Set(strokes)).sorted())
        XCTAssertEqual(items.count, forms.count + strokes.count)
    }

    func testRadicalListItemsMoveMarkerWithStrokeChoice() {
        // 艹(部首 140): 3 画/4 画の数え方が分かれる。並びはカタログが設定ごとに返す順(画数昇順)
        let kusa = makeForm("艹", radical: 140, strokes: 3, traditional: 4)
        let three = makeForm("X", radical: 200, strokes: 3)
        let four = makeForm("Y", radical: 201, strokes: 4)

        let asThree = RadicalPickerListing.radicalListItems(
            forms: [kusa, three, four], strokeChoices: RadicalStrokeChoices(strokesByRadical: [140: 3])
        )
        XCTAssertEqual(asThree.map(\.id), ["marker-3", kusa.id, three.id, "marker-4", four.id])

        let asFour = RadicalPickerListing.radicalListItems(
            forms: [three, kusa, four], strokeChoices: RadicalStrokeChoices(strokesByRadical: [140: 4])
        )
        XCTAssertEqual(asFour.map(\.id), ["marker-3", three.id, "marker-4", kusa.id, four.id])
    }

    // MARK: 読みで絞り込む(4185、ユーザ指定)

    private func readingIndex() -> KanjiReadingFileIndex {
        let store = KanaKanjiStore(appGroupID: "com.kusakabe.ecritu.tests.radical-reading.\(UUID().uuidString)")
        store.kanjiRadicalIndexDirectoryURLOverride = URL(
            fileURLWithPath: "\(ecrituRepositoryRoot)/KeyboardExtension", isDirectory: true
        )
        return store.kanjiReadingIndex()
    }

    func testReadingIndexOnReadingIsExactMatchIgnoringKanaKind() {
        let index = readingIndex()
        let kou = index.matches(reading: "こう").map(\.character)
        XCTAssertTrue(kou.contains("高"), "音 コウ の 高")
        XCTAssertEqual(index.matches(reading: "コウ").map(\.character), kou, "カタカナで打っても同じ")
        // 音は完全一致なので、打ちかけ(こ)や長い読み(こうし)では 高 は出ない(高 の訓に こ/こうし で始まるものは無い)
        XCTAssertFalse(index.matches(reading: "こ").map(\.character).contains("高"))
        XCTAssertFalse(index.matches(reading: "こうし").map(\.character).contains("高"))
    }

    func testReadingIndexKunReadingMatchesStemPrefixAndOkurigana() {
        let index = readingIndex()
        // 高: 訓 たか.い/たか.まる/たか.める(語幹 たか)
        for reading in ["た", "たか", "たかい", "たかまる"] {
            XCTAssertTrue(index.matches(reading: reading).map(\.character).contains("高"), reading)
        }
        // 送り仮名が合わない(たかえ)、語幹から外れる(たけ)ものは出ない
        XCTAssertFalse(index.matches(reading: "たかえ").map(\.character).contains("高"))
        XCTAssertFalse(index.matches(reading: "たけ").map(\.character).contains("高"))
    }

    func testReadingIndexResultsAreUniqueAndOrderedByTotalStrokes() {
        let matches = readingIndex().matches(reading: "たか")
        XCTAssertEqual(Set(matches.map(\.character)).count, matches.count, "字は重複しない")
        XCTAssertEqual(matches.map(\.totalStrokes), matches.map(\.totalStrokes).sorted())
        XCTAssertEqual(matches.first { $0.character == "高" }?.radical, 189)
        XCTAssertTrue(readingIndex().matches(reading: "").isEmpty)
    }

    func testReadingFilteredFormsDropRadicalsWithoutMatches() {
        KanjiRadicalCatalog.resourceDirectoryURLOverride = URL(
            fileURLWithPath: "\(ecrituRepositoryRoot)/references", isDirectory: true
        )
        defer { KanjiRadicalCatalog.resourceDirectoryURLOverride = nil }
        let choices = RadicalStrokeChoices()
        // 分類を問わないときは 水 の字形(氵/水/氺)を画数の少ない 氵 の 1 つにまとめる
        let all = RadicalPickerListing.readingFilteredForms(category: nil, choices: choices, matchedRadicals: [85])
        XCTAssertEqual(all.map(\.radical), [85])
        XCTAssertEqual(all.first?.displayForm(choices: choices), "氵")
        // 分類の中では、その分類の字形だけ(偏 なら 氵)。一致しない部首は外す
        let leftSide = RadicalPickerListing.readingFilteredForms(category: .leftSide, choices: choices, matchedRadicals: [85])
        XCTAssertEqual(leftSide.map { $0.displayForm(choices: choices) }, ["氵"])
        XCTAssertTrue(RadicalPickerListing.readingFilteredForms(category: .crown, choices: choices, matchedRadicals: [85]).isEmpty)
    }

    func testReadingQueryFocusAndScope() {
        let state = RadicalPickerState()
        state.lookupReading = { reading in
            reading == "たか" ? [KanjiReadingFileIndex.Match(character: "高", radical: 189, totalStrokes: 10)] : []
        }
        // 最初は読みが空で、かな のキーは出さない
        XCTAssertFalse(state.isReadingFieldFocused)
        XCTAssertFalse(state.isReadingActive)

        state.appendReadingKana("た")
        state.appendReadingKana("か")
        XCTAssertEqual(state.readingQuery, "たか")
        XCTAssertTrue(state.isReadingFieldFocused)
        XCTAssertTrue(state.isReadingScopeAllCategories, "打ちはじめは分類を問わない")
        XCTAssertEqual(state.matchedRadicals, [189])
        XCTAssertEqual(state.matchedCharacters, ["高"])

        // 部首を開くとフォーカスが外れ、読みは残る。欄に触れると部首を選ぶ場面へ戻る
        state.selectForm(makeForm("高", radical: 189, strokes: 10))
        XCTAssertFalse(state.isReadingFieldFocused)
        XCTAssertEqual(state.readingQuery, "たか")
        state.focusReadingField()
        XCTAssertTrue(state.isReadingFieldFocused)
        XCTAssertNil(state.selectedForm)

        // 分類のキーを押すとその分類に絞る
        state.selectCategory(.independent)
        XCTAssertFalse(state.isReadingScopeAllCategories)

        // 全部消すと かな のキーも消える
        state.deleteReadingCharacter()
        state.deleteReadingCharacter()
        XCTAssertFalse(state.isReadingActive)
        XCTAssertFalse(state.isReadingFieldFocused)
        XCTAssertTrue(state.matchedRadicals.isEmpty)

        // ASCII など、かなのキーに無い字は入らない
        state.appendReadingKana("a")
        XCTAssertEqual(state.readingQuery, "")
    }

    func testReadingPostModifierUsesKanaRule() {
        let state = RadicalPickerState()
        state.appendReadingKana("か")
        state.applyReadingPostModifier()
        XCTAssertEqual(state.readingQuery, "が")
    }
}
