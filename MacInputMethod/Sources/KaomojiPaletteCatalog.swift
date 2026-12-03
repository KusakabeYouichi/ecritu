import Foundation

/// 一覧のウインドウの顔文字のタブに並べる顔文字。中身は iPhone 版の KaomojiCatalog(写さずに Mac にもコンパイルする)。
/// 見出しは Base → 取り込みの分類(displayCategoryOrder の順、載っていない分類はその後ろ)→ 読みの索引。
/// iPhone 版の ⚡ Raccourcis(ショートカット語彙)は Mac に編集する画面が無いので置かない
enum KaomojiPaletteCatalog {
    struct Section: Identifiable, Equatable {
        /// 分類の識別子("existing" または取り込みの分類のキー)
        let id: String
        let title: String
        let entries: [String]
    }

    static let sections: [Section] = {
        let importedKeys = Set(KaomojiCatalog.importedCategoryOrder)
        let ordered = KaomojiCatalog.displayCategoryOrder.filter { importedKeys.contains($0) }
        let remaining = KaomojiCatalog.importedCategoryOrder.filter { !ordered.contains($0) }
        let imported = (ordered + remaining).map { key in
            Section(id: key, title: title(ofImportedCategory: key), entries: displayed(KaomojiCatalog.entries(forImportedCategory: key)))
        }
        return [Section(id: "existing", title: "Base (基本)", entries: displayed(KaomojiCatalog.legacyEntries))] + imported
    }()

    /// 左の見出しの一覧の最後の項目。選ぶと右が読みの索引に替わる
    static let searchTitle = "Recherche (検索)"

    /// 読みの索引の見出しの「全」(全部の読み)。iPhone 版と同じく先頭に置く
    static let allReadingsHeading = "全"

    /// 読みの索引の見出し。全 → あ か さ …(KaomojiCatalog.readingIndexHeadings の順)
    static let readingHeadings: [String] = [allReadingsHeading] + KaomojiCatalog.readingIndexHeadings

    /// 見出しで始まる読み。「全」なら全部の読み
    static func readings(heading: String) -> [String] {
        KaomojiCatalog.readings(prefix: heading == allReadingsHeading ? nil : heading)
    }

    /// 読みの顔文字
    static func entries(forReading reading: String) -> [String] {
        displayed(KaomojiCatalog.entries(forReading: reading))
    }

    /// Mac の一覧に出す形にする。和文の空白(U+3000)は 1 つにつき空白(U+0020)2 つに置き換え(ユーザ指定 2026-12-02)、
    /// 置き換えで同じになったものと先に出たものを落とす
    static func displayed(_ entries: [String]) -> [String] {
        var seen = Set<String>()
        return entries
            .map { $0.replacingOccurrences(of: "\u{3000}", with: "  ") }
            .filter { seen.insert($0).inserted }
    }

    /// 分類の表題。写しの元: KeyboardExtension/KaomojiPanelState.swift の KaomojiCategory.title
    /// (KaomojiPanelState.swift は Mac に入れない)。iPhone 版の表題を変えたら、ここも合わせる
    private static func title(ofImportedCategory key: String) -> String {
        switch key {
        case "etincelles": return "Étincelles (きらめき/キラキラ)"
        case "rire": return "Sourire / Rire (笑顔)"
        case "kawaii": return "Kawaii / Chou (かわいい)"
        case "timide": return "Timide (照れ)"
        case "panique": return "Stress / Panique (焦り)"
        case "decu": return "Déçu / Déprimé (がっかり)"
        case "triste": return "Triste (悲しい)"
        case "colere": return "En colère (怒り)"
        case "surprise": return "Surprise (驚き)"
        case "dodo": return "Dodo (眠い)"
        case "coucou": return "Coucou (挨拶)"
        case "amour": return "Amour (愛)"
        case "excite": return "Excité / Crazy (興奮)"
        case "action": return "Action (動き)"
        case "bizarre": return "Bizarre (奇妙)"
        case "heros": return "Héros (キャラ)"
        case "special": return "Spécial (特殊)"
        case "lignes": return "Lignes (区切り線)"
        default: return key
        }
    }
}
