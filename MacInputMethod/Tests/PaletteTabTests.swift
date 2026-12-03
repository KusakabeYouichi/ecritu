import XCTest

/// 一覧のウインドウのタブ(最後に見ていたタブ・開くタブ)と入力メニューの並びの検査
final class PaletteTabTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "PaletteTabTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testRememberedTabIsTheLastViewed() {
        let memory = PaletteTabMemory(defaults: defaults)
        memory.remember(.emoji)
        XCTAssertEqual(PaletteTabMemory(defaults: defaults).lastViewed, .emoji)
    }

    func testWithoutSavedValueLastViewedIsSymbols() {
        XCTAssertEqual(PaletteTabMemory(defaults: defaults).lastViewed, .symbols)
    }

    func testBrokenSavedValueFallsBackToSymbols() {
        defaults.set("xyz", forKey: "ecritu.palette.lastTab")
        XCTAssertEqual(PaletteTabMemory(defaults: defaults).lastViewed, .symbols)
    }

    // z に続けて Space(タブの指定なし)は最後に見ていたタブ
    func testOpeningWithoutTabUsesLastViewed() {
        XCTAssertEqual(PaletteTab.toOpen(requested: nil, lastViewed: .kaomoji), .kaomoji)
    }

    // 入力メニューの項目(タブの指定あり)はそのタブ
    func testOpeningFromMenuUsesThatTab() {
        XCTAssertEqual(PaletteTab.toOpen(requested: .emoji, lastViewed: .kaomoji), .emoji)
    }

    func testTabTitles() {
        XCTAssertEqual(PaletteTab.allCases.map(\.title), ["記号", "絵文字", "顔文字"])
    }

    // 入力メニューの並びと、各項目の操作・開くタブ(メニューはこの表から作る)
    func testInputMenuItemsInOrderWithTheirActionsAndTabs() {
        let rows = InputMenuItem.allCases.map { "\($0.title) \($0.actionName) \($0.paletteTab?.rawValue ?? "-")" }
        XCTAssertEqual(rows, [
            "記号… showSymbolPalette: symbols",
            "絵文字… showEmojiPalette: emoji",
            "顔文字… showKaomojiPalette: kaomoji",
            "設定… showPreferences: -",
            "学習をリセット… resetLearning: -",
        ])
    }
}
