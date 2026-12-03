import CoreText
import Foundation

/// 一覧のウインドウの絵文字のタブに並べる絵文字。中身は iPhone 版の AppleEmojiCatalog(写さずに Mac にもコンパイルする)。
/// 分類の並びと表題は KeyboardExtension/KeyboardRootViewSupportTypes.swift の KeyboardRootView.EmojiCategory
/// (宣言順と frenchName)を写したもの。iPhone 版の分類を変えたら、ここも合わせる
enum EmojiPaletteCatalog {
    struct Section: Identifiable, Equatable {
        let title: String
        /// 小分け。間に区切り線を引く(iPhone 版と同じ)
        let groups: [[String]]
        var id: String { title }
        var emojis: [String] { groups.flatMap { $0 } }
    }

    /// この Mac で表示できる絵文字だけを並べる。表示できるかは初めて使うときに 1 回だけ確かめる
    static let sections: [Section] = sections(isDisplayable: AppleColorEmoji.canDisplay)

    /// isDisplayable が false の絵文字を落として並べる。空になった小分けは落とす
    static func sections(isDisplayable: (String) -> Bool) -> [Section] {
        Category.allCases.map { category in
            var seen = Set<String>()
            let groups = category.groups
                .map { group in group.filter { isDisplayable($0) && seen.insert($0).inserted } }
                .filter { !$0.isEmpty }
            return Section(title: category.frenchName, groups: groups)
        }
    }

    /// マウスを乗せたときに出す文。旗は iPhone 版の長押しと同じ名前(国・地域の名前は仏語)、ほかは Unicode の名前
    static func helpText(for emoji: String) -> String {
        AppleEmojiCatalog.flagOfficialNames[emoji]
            ?? AppleEmojiCatalog.flagNonCountryNames[emoji]
            ?? SymbolCatalog.unicodeName(of: emoji)
    }

    /// 宣言順が表示順(iPhone 版の EmojiCategory と同じ)
    private enum Category: CaseIterable {
        case people
        case food
        case animals
        case activities
        case objects
        case travel
        case flags
        case symbols

        var frenchName: String {
            switch self {
            case .people: return "Personnes"
            case .animals: return "Animaux et nature"
            case .food: return "Nourriture et boissons"
            case .activities: return "Activités"
            case .travel: return "Voyages et lieux"
            case .objects: return "Objets"
            case .symbols: return "Symboles"
            case .flags: return "Drapeaux"
            }
        }

        var groups: [[String]] {
            switch self {
            case .people: return AppleEmojiCatalog.peopleSections
            case .animals: return AppleEmojiCatalog.natureSections
            case .food: return AppleEmojiCatalog.foodAndDrinkSections
            case .activities: return AppleEmojiCatalog.activitySections
            case .travel: return AppleEmojiCatalog.travelAndPlacesSections
            case .objects: return [AppleEmojiCatalog.objects]
            case .symbols: return [AppleEmojiCatalog.symbols]
            case .flags: return flagGroups
            }
        }

        /// 旗は 国 → 海外領土・属領 → その他の旗 に分ける(iPhone 版の emojiGridSections と同じ)
        private var flagGroups: [[String]] {
            let territories = AppleEmojiCatalog.flagOverseasTerritories
            let nonCountries = Set(AppleEmojiCatalog.flagNonCountryNames.keys)
            let all = AppleEmojiCatalog.flags
            return [
                all.filter { !territories.contains($0) && !nonCountries.contains($0) },
                all.filter { territories.contains($0) },
                all.filter { nonCountries.contains($0) },
            ]
        }
    }
}

/// この Mac の Apple Color Emoji で絵文字を描けるか。新しい Unicode の絵文字は古い macOS では □ や
/// 部品に分かれた形になる。Apple Color Emoji だけで描け、字形の数が ZWJ で区切った部品の数より少なければ
/// (部品が 1 つなら字形がちょうど 1 つなら)描ける。旗・キーキャップ・肌の色の合成は描けるときは 1 字形にまとまる。
/// カップル(👩‍❤️‍👨 など)は左右の半分の 2 字形で描くので「ちょうど 1」にはしない。合成されない ZWJ の連結は
/// 部品の数だけ字形が出るので落ちる
enum AppleColorEmoji {
    private static let font = CTFontCreateWithName("AppleColorEmoji" as CFString, 28, nil)

    static func canDisplay(_ emoji: String) -> Bool {
        let attributed = NSAttributedString(string: emoji, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], !runs.isEmpty else {
            return false
        }
        var glyphCount = 0
        for run in runs {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let value = attributes[kCTFontAttributeName],
                  CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID() else {
                return false
            }
            let name = CTFontCopyPostScriptName(value as! CTFont) as String
            guard name == "AppleColorEmoji" else {
                return false
            }
            glyphCount += CTRunGetGlyphCount(run)
        }
        let partCount = emoji.unicodeScalars.filter { $0.value == 0x200D }.count + 1
        return partCount == 1 ? glyphCount == 1 : glyphCount < partCount
    }
}
