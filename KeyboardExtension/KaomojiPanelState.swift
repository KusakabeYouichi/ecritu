import Foundation
import Observation

// 顔文字パネルの分類(基本/ショートカット/検索/取り込み分類)。
struct KaomojiCategory: Identifiable, Hashable {
    enum Kind: Hashable {
        case shortcut
        case existing
        case imported(String)
        case search
    }

    let kind: Kind

    var id: String {
        switch kind {
        case .shortcut:
            return "shortcut"
        case .existing:
            return "existing"
        case .imported(let name):
            return "imported:\(name)"
        case .search:
            return "search"
        }
    }

    var title: String {
        switch kind {
        case .shortcut:
            return "Raccourcis (ショートカット)"
        case .existing:
            return "Base (基本)"
        case .imported(let name):
            switch name {
            case "etincelles":
                return "Étincelles (きらめき/キラキラ)"
            case "rire":
                return "Sourire / Rire (笑顔)"
            case "kawaii":
                return "Kawaii / Chou (かわいい)"
            case "timide":
                return "Timide (照れ)"
            case "panique":
                return "Stress / Panique (焦り)"
            case "decu":
                return "Déçu / Déprimé (がっかり)"
            case "triste":
                return "Triste (悲しい)"
            case "colere":
                return "En colère (怒り)"
            case "surprise":
                return "Surprise (驚き)"
            case "dodo":
                return "Dodo (眠い)"
            case "coucou":
                return "Coucou (挨拶)"
            case "amour":
                return "Amour (愛)"
            case "excite":
                return "Excité / Crazy (興奮)"
            case "action":
                return "Action (動き)"
            case "bizarre":
                return "Bizarre (奇妙)"
            case "heros":
                return "Héros (キャラ)"
            case "special":
                return "Spécial (特殊)"
            case "lignes":
                return "Lignes (区切り線)"
            default:
                return name
            }
        case .search:
            return "Recherche (検索)"
        }
    }

    var icon: String {
        switch kind {
        case .shortcut:
            return "⚡️"
        case .existing:
            return "🙂"
        case .imported(let name):
            switch name {
            case "etincelles":
                return "✨"
            case "rire":
                return "😂"
            case "kawaii":
                return "🥰"
            case "timide":
                return "😊"
            case "panique":
                return "💦"
            case "decu":
                return "😔"
            case "triste":
                return "😢"
            case "colere":
                return "😠"
            case "surprise":
                return "😲"
            case "dodo":
                return "😴"
            case "coucou":
                return "🙋"
            case "amour":
                return "❤️"
            case "excite":
                return "💥"
            case "action":
                return "🏃"
            case "bizarre":
                return "🤪"
            case "heros":
                return "🧑"
            case "special":
                // ✨ は きらめき(etincelles)へ。特殊に残るのは ♪ と 泡(○o。)など(3724)
                return "🎵"
            case "lignes":
                return "💬"
            default:
                return "🗂️"
            }
        case .search:
            return "🔎"
        }
    }
}

// 顔文字パネルの選択状態と、そこから決まる規則(分類の並び・一覧・読み検索)。
// 幅の計算や描画はビューに残す
@Observable
@MainActor
final class KaomojiPanelState {
    var selectedCategoryID: String
    var selectedReadingPrefix: String? = nil
    var selectedReading: String? = nil
    // 最後に開いていた区分の置き場(3726、ユーザ指定)。キーボードが作り直されてもその区分で開く(以前は毎回 基本)。
    // nil(テストの既定)なら覚えない。検索の頭の字・読みは覚えない
    @ObservationIgnored private let defaults: UserDefaults?
    static let lastCategoryDefaultsKey = "kaomoji.lastCategory"

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        let saved = defaults?.string(forKey: Self.lastCategoryDefaultsKey)
        // 区分が無くなった(取り込みの作り直し等)ときは 基本
        selectedCategoryID = saved.flatMap { id in Self.categories.contains(where: { $0.id == id }) ? id : nil } ?? "existing"
    }

    private func rememberSelectedCategory() {
        defaults?.set(selectedCategoryID, forKey: Self.lastCategoryDefaultsKey)
    }

    static var categories: [KaomojiCategory] {
        // 分類の表示順は KaomojiCatalog.displayCategoryOrder に一元化(設定アプリも同じ並びを写す)
        let importedCategorySet = Set(KaomojiCatalog.importedCategoryOrder)
        let orderedImportedCategories = KaomojiCatalog.displayCategoryOrder
            .filter { importedCategorySet.contains($0) }
        let remainingImportedCategories = KaomojiCatalog.importedCategoryOrder
            .filter { !orderedImportedCategories.contains($0) }

        // 先頭3件(基本→ショートカット→検索)は設定アプリの選択肢と同じ順。
        // 導入時から ⚡→🙂→🔎 で設定側(🙂→⚡→🔎)と食い違っていたのを是正(ユーザ指示 2755)
        var categories: [KaomojiCategory] = [
            KaomojiCategory(kind: .existing),
            KaomojiCategory(kind: .shortcut),
            KaomojiCategory(kind: .search)
        ]

        categories.append(contentsOf: orderedImportedCategories.map { name in
            KaomojiCategory(kind: .imported(name))
        })
        categories.append(contentsOf: remainingImportedCategories.map { name in
            KaomojiCategory(kind: .imported(name))
        })
        return categories
    }

    var selectedCategory: KaomojiCategory {
        Self.categories.first(where: { $0.id == selectedCategoryID })
            ?? KaomojiCategory(kind: .existing)
    }

    var isSearchCategorySelected: Bool {
        if case .search = selectedCategory.kind {
            return true
        }

        return false
    }

    var isShortcutCategorySelected: Bool {
        if case .shortcut = selectedCategory.kind {
            return true
        }

        return false
    }

    // ショートカット分類の一覧はビューの設定(shortcutVocabularyEntries)なので引数で受ける
    func entries(shortcutEntries: [String]) -> [String] {
        switch selectedCategory.kind {
        case .shortcut:
            return shortcutEntries
        case .existing:
            return KaomojiCatalog.existingEntries
        case .imported(let name):
            return KaomojiCatalog.entries(forImportedCategory: name)
        case .search:
            return []
        }
    }

    // 「全」では全部の読み(816 個)を出す。以前は先頭 120 個で切っていて、か行の途中から後ろの読みは「全」から
    // たどれず、切れている表示も無かった(ユーザ指摘)。一覧は遅延描画なので見えている分しか作らない
    var searchReadings: [String] {
        KaomojiCatalog.readings(prefix: selectedReadingPrefix)
    }

    var searchResults: [String] {
        guard let selectedReading,
            !selectedReading.isEmpty else {
            return []
        }

        return KaomojiCatalog.entries(forReading: selectedReading)
    }

    func selectCategory(_ category: KaomojiCategory) {
        selectedCategoryID = category.id
        rememberSelectedCategory()

        if case .search = category.kind {
            return
        }

        selectedReadingPrefix = nil
        selectedReading = nil
    }

    // 修飾キーの空タップから開くとき用。ID だけ変え、検索の接頭・読みは触らない
    func selectCategory(id: String) {
        selectedCategoryID = id
        rememberSelectedCategory()
    }

    func selectReadingPrefix(_ prefix: String?) {
        selectedReadingPrefix = prefix
        selectedReading = nil
    }

    func selectReading(_ reading: String?) {
        selectedReading = reading
        // 読みを選んだら入力欄のフォーカスを外し、顔文字を幅いっぱいに出す(4175)
        if reading != nil {
            isSearchFieldFocused = false
        }
    }

    func clearReading() {
        selectedReading = nil
    }

    // 検索の読みの入力(4166、ユーザ指定)。左の かな 3×3+わ で打った文字列(selectedReadingPrefix)で読みを前方一致で絞り込む。
    // 入れてよいのは ひらがな(濁点・半濁点・小書きを含む。ゐ/ゑ/ゔ は除く)と長音 ー だけ
    static func isAllowedSearchKana(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            ((0x3041...0x3093).contains(scalar.value) && scalar.value != 0x3090 && scalar.value != 0x3091) || scalar.value == 0x30FC
        }
    }

    var searchQuery: String {
        selectedReadingPrefix ?? ""
    }

    // 読みの入力欄にフォーカスがあるか(4175、ユーザ指定)。あるときだけ左に かな のキーを出す。読みをタップしたとき・字を全部消したときに外れ、
    // 入力欄をタップすると戻る(戻ると選んでいた読みは外れ、読みの一覧に戻る)。最初は読みが空なので外れた状態(読みの一覧を 3 列で幅いっぱい。4177)
    var isSearchFieldFocused = false

    func focusSearchField() {
        isSearchFieldFocused = true
        selectedReading = nil
    }

    func appendSearchKana(_ text: String) {
        guard Self.isAllowedSearchKana(text) else {
            return
        }
        selectReadingPrefix(searchQuery + text)
        isSearchFieldFocused = true
    }

    func deleteSearchCharacter() {
        let next = String(searchQuery.dropLast())
        selectReadingPrefix(next.isEmpty ? nil : next)
        if next.isEmpty {
            isSearchFieldFocused = false
        }
    }

    func clearSearchQuery() {
        selectReadingPrefix(nil)
        isSearchFieldFocused = false
    }

    // 小゛゜(後置)。直前の字を かな配列の後置修飾と同じ順で 濁点/半濁点/小書き に替える
    func applySearchPostModifier() {
        guard let modified = Self.postModifiedSearchQuery(searchQuery) else {
            return
        }
        selectReadingPrefix(modified)
    }

    // 読みの末尾の字を後置修飾した読み(替えられなければ nil)。単漢字入力の読みの欄でも使う(4185)
    static func postModifiedSearchQuery(_ query: String) -> String? {
        guard let last = query.last else {
            return nil
        }
        let state = FlickKanaLayout.postModifierButtonState(contextBeforeInput: query)
        guard let replaced = FlickKanaLayout.postfixModifiedCharacter(from: last, for: state),
            isAllowedSearchKana(String(replaced)) else {
            return nil
        }
        return String(query.dropLast()) + String(replaced)
    }
}

// ショートカット語彙のカーソル位置の印(3735、ユーザ指定)。『(‸)』のように登録すると、確定した後にカーソルを印の位置
// (括弧の中)へ戻す。印は入力しない。印が 2 つ以上あれば最初の印の位置で、残りの印も消して入れる
enum ShortcutCursorMarker {
    static let marker: Character = "‸"

    // 入れる文字列と、入れた後にカーソルを左へ戻す量(UTF-16 単位。adjustTextPosition に渡す)
    static func placement(for text: String) -> (insertedText: String, cursorOffsetFromEnd: Int) {
        guard let index = text.firstIndex(of: marker) else {
            return (text, 0)
        }
        let after = text[text.index(after: index)...].filter { $0 != marker }
        let before = text[..<index]
        return (String(before) + after, after.utf16.count)
    }
}
