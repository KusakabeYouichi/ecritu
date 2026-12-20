import Foundation
import Observation

// 字グリッドに総画数の区切り(タップ不可)を挟む。索引は総画数順に並んでいるので
// 値が変わった位置に入れるだけでよい(2483)
enum KanjiCharacterListItem {
    case totalStrokeMarker(Int)
    case character(KanjiRadicalFileIndex.Entry)
}

// 部首一覧に画数の区切り(タップ不可)を挟む。部首を探す手掛かりは画数のため(2447)
enum RadicalListItem {
    case strokeMarker(Int)
    case form(RadicalForm)
}

// 部首ピッカーの一覧の組み立て規則(表示から切り離した純関数)。
enum RadicalPickerListing {
    // 総画数は Unicode(Unihan kTotalStrokes)の値をそのまま使う。部首の数え方の設定ぶんを
    // 足し引きする方式(2483)は、字ごとにどの字形を使うか索引に無いため一律加算になり不正確
    // だった。数え方が分かれる字形はヘッダーに「N画に数えてください」と添えて読み替えを促す(2492)。
    static func characterListItems(entries: [KanjiRadicalFileIndex.Entry]) -> [(id: String, kind: KanjiCharacterListItem)] {
        var items: [(id: String, kind: KanjiCharacterListItem)] = []
        var lastTotal = -1
        for entry in entries {
            let total = entry.totalStrokes
            if total > 0, total != lastTotal {
                items.append((id: "total-\(total)", kind: .totalStrokeMarker(total)))
                lastTotal = total
            }
            items.append((id: "char-\(entry.character)", kind: .character(entry)))
        }
        return items
    }

    // 読みで絞り込むときの部首の一覧(4185)。読みの字を 1 つも持たない部首は外す。分類を問わないとき(category が nil)は
    // 全部の分類から集め、同じ部首の字形(氵/水)は画数の少ない 1 つにまとめる(開く字の一覧は部首番号で決まり、どちらも同じ)
    static func readingFilteredForms(
        category: RadicalPositionCategory?,
        choices: RadicalStrokeChoices,
        matchedRadicals: Set<Int>
    ) -> [RadicalForm] {
        guard let category else {
            var seen = Set<Int>()
            return RadicalPositionCategory.allCases
                .flatMap { KanjiRadicalCatalog.forms(in: $0, choices: choices) }
                .filter { matchedRadicals.contains($0.radical) }
                .sorted { lhs, rhs in
                    let left = lhs.strokes(choices: choices)
                    let right = rhs.strokes(choices: choices)
                    return left != right ? left < right : lhs.radical < rhs.radical
                }
                .filter { seen.insert($0.radical).inserted }
        }
        return KanjiRadicalCatalog.forms(in: category, choices: choices).filter { matchedRadicals.contains($0.radical) }
    }

    static func radicalListItems(
        forms: [RadicalForm],
        strokeChoices: RadicalStrokeChoices
    ) -> [(id: String, kind: RadicalListItem)] {
        var items: [(id: String, kind: RadicalListItem)] = []
        var lastStrokes = -1
        for form in forms {
            let strokes = form.strokes(choices: strokeChoices)
            if strokes != lastStrokes {
                items.append((id: "marker-\(strokes)", kind: .strokeMarker(strokes)))
                lastStrokes = strokes
            }
            items.append((id: form.id, kind: .form(form)))
        }
        return items
    }
}

// 部首ピッカーの選択(分類と、開いている部首)。分類を変えたら部首の選択は閉じる。
@Observable
@MainActor
final class RadicalPickerState {
    private(set) var selectedCategory: RadicalPositionCategory = .leftSide
    private(set) var selectedForm: RadicalForm?

    func selectCategory(_ category: RadicalPositionCategory) {
        selectedCategory = category
        selectedForm = nil
        isReadingScopeAllCategories = false
    }

    func selectForm(_ form: RadicalForm) {
        selectedForm = form
        isReadingFieldFocused = false
    }

    func clearForm() {
        selectedForm = nil
    }

    // MARK: 読みで絞り込む(4185、ユーザ指定)
    // 見出しの読みの欄に打った読み(ひらがな)で、全部の漢字から字を探す。読みがあるあいだは、その読みの字を 1 つも持たない部首を
    // 一覧から外し、部首を開くと読みの合う字だけを並べる。音読みは完全一致、訓読みは語幹の前方一致(KanjiReadingFileIndex)。
    // かなのキー(顔文字の検索と同じ 3×3+わ のサブセット)は、部首を選ぶ場面で読みの欄にフォーカスがあるときだけ出す。
    // 最初(まだ打っていない)と、読みを全部消したときは出さない。字を選ぶ場面でも読みは見出しに出したままにし、欄に触れると部首を選ぶ場面へ戻る
    private(set) var readingQuery = ""
    private(set) var isReadingFieldFocused = false
    // 読みを打ったときは分類を問わず全部の部首から探す。分類のキーを押すとその分類の中に絞る
    private(set) var isReadingScopeAllCategories = false
    private(set) var readingMatches: [KanjiReadingFileIndex.Match] = []
    @ObservationIgnored var lookupReading: (String) -> [KanjiReadingFileIndex.Match] = { _ in [] }

    var isReadingActive: Bool {
        !readingQuery.isEmpty
    }

    var matchedRadicals: Set<Int> {
        Set(readingMatches.map(\.radical))
    }

    var matchedCharacters: Set<String> {
        Set(readingMatches.map(\.character))
    }

    func focusReadingField() {
        isReadingFieldFocused = true
        selectedForm = nil
    }

    func appendReadingKana(_ text: String) {
        guard KaomojiPanelState.isAllowedSearchKana(text) else {
            return
        }
        setReadingQuery(readingQuery + text)
        isReadingFieldFocused = true
    }

    func deleteReadingCharacter() {
        setReadingQuery(String(readingQuery.dropLast()))
        if readingQuery.isEmpty {
            isReadingFieldFocused = false
        }
    }

    func clearReadingQuery() {
        setReadingQuery("")
        isReadingFieldFocused = false
    }

    // 小゛゜(後置)。顔文字の検索と同じ規則で直前の字を 濁点/半濁点/小書き に替える
    func applyReadingPostModifier() {
        guard let modified = KaomojiPanelState.postModifiedSearchQuery(readingQuery) else {
            return
        }
        setReadingQuery(modified)
    }

    private func setReadingQuery(_ query: String) {
        let wasActive = isReadingActive
        readingQuery = query
        readingMatches = query.isEmpty ? [] : lookupReading(query)
        selectedForm = nil
        if !wasActive, isReadingActive {
            isReadingScopeAllCategories = true
        }
    }
}
