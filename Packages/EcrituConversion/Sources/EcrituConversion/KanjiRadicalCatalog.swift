import Foundation

// 部首の位置カテゴリー(偏/旁/冠/脚/垂/繞/構/独立)と、その字形一覧。
// 分類の源泉は references/bushu.plist(バンドル同梱)。1字形が複数カテゴリーに
// 属してよく、位置を持たない部首は「独立」に入る(2444)。
public enum RadicalPositionCategory: String, CaseIterable, Identifiable, Sendable {
    // case の名前は位置を表す英語(3837 まではローマ字の hen/tsukuri/kanmuri/ashi/tare/nyou/kamae だった)。
    // 値(偏・旁…)は画面の題字と bushu.plist の区分に使うので変えない
    case leftSide = "偏"
    case rightSide = "旁"
    case crown = "冠"
    case foot = "脚"
    case hangingCover = "垂"
    case lowerLeftWrap = "繞"
    case enclosure = "構"
    case independent = "独立"

    public var id: String { rawValue }

    public var title: String { rawValue }

    public var reading: String {
        switch self {
        case .leftSide: return "へん"
        case .rightSide: return "つくり"
        case .crown: return "かんむり"
        case .foot: return "あし"
        case .hangingCover: return "たれ"
        case .lowerLeftWrap: return "にょう"
        case .enclosure: return "かまえ"
        case .independent: return "その他"
        }
    }

    public var accessibilityLabel: String { "\(title)(\(reading))" }
}

// 部首の画数の数え方。辞書によって流儀が分かれる字形(艹 3/4、辶 3/4、礻 4/5、飠 7/8)の
// 扱いをコンテナーアプリの設定で切り替える(2448)。
// 流儀が分かれる部首の画数の選択肢(字形と画数)。部首ごとに個別に選べる(2502)。
// 先頭の画数が Unihan の総画数の計算基準で、字グリッドの総画数はどの選択でも変わらない。
struct RadicalStrokeOption: Equatable, Hashable, Identifiable {
    let form: String
    let strokes: Int

    var id: String { "\(form)-\(strokes)" }
}

public enum RadicalStrokeChoiceCatalog {
    // 部首番号 → 選択肢。しめすへんは 礻(4)/⺭(5)/示(5) で画数が重複するが3択で並べる(ユーザー指定)
    static let optionsByRadical: [Int: [RadicalStrokeOption]] = [
        140: [.init(form: "⺾", strokes: 3), .init(form: "⺿", strokes: 4), .init(form: "艸", strokes: 6)],
        162: [.init(form: "⻌", strokes: 3), .init(form: "⻍", strokes: 4), .init(form: "辵", strokes: 7)],
        113: [.init(form: "礻", strokes: 4), .init(form: "⺭", strokes: 5), .init(form: "示", strokes: 5)],
        184: [.init(form: "飠", strokes: 7), .init(form: "⻟", strokes: 8), .init(form: "食", strokes: 9)]
    ]

    // 設定画面の並び順(部首番号順ではなく画数の小さい部首から)
    static let orderedRadicals: [Int] = [140, 162, 113, 184]

    static func options(forRadical radical: Int) -> [RadicalStrokeOption] {
        optionsByRadical[radical] ?? []
    }

    // 総画数(Unihan kTotalStrokes)の計算基準になる画数 = 選択肢の先頭
    public static func totalBasisStrokes(forRadical radical: Int) -> Int? {
        optionsByRadical[radical]?.first?.strokes
    }
}

// 部首ごとの画数選択。共有 defaults には "140:4,162:3" のような1本の文字列で持つ
// (キーボードへの受け渡し経路を増やさないため)。旧設定 modern/traditional も受け取る。
public struct RadicalStrokeChoices: Equatable {
    private var strokesByRadical: [Int: Int]

    public init(strokesByRadical: [Int: Int] = [:]) {
        self.strokesByRadical = strokesByRadical
    }

    public init(rawValue: String) {
        // 旧設定(単一の流儀)からの移行: traditional は各部首の2番目の選択肢に対応する
        switch rawValue {
        case "traditional":
            var mapped: [Int: Int] = [:]
            for radical in RadicalStrokeChoiceCatalog.orderedRadicals {
                let options = RadicalStrokeChoiceCatalog.options(forRadical: radical)
                if options.count >= 2 {
                    mapped[radical] = options[1].strokes
                }
            }
            self.init(strokesByRadical: mapped)
            return
        case "", "modern":
            self.init(strokesByRadical: [:])
            return
        default:
            break
        }
        var parsed: [Int: Int] = [:]
        for pair in rawValue.split(separator: ",") {
            let fields = pair.split(separator: ":")
            guard fields.count == 2,
                let radical = Int(fields[0]),
                let strokes = Int(fields[1]) else {
                continue
            }
            parsed[radical] = strokes
        }
        self.init(strokesByRadical: parsed)
    }

    // 未指定なら選択肢の先頭(=Unihan 基準)
    func selectedOption(forRadical radical: Int) -> RadicalStrokeOption? {
        let options = RadicalStrokeChoiceCatalog.options(forRadical: radical)
        guard !options.isEmpty else {
            return nil
        }
        guard let strokes = strokesByRadical[radical] else {
            return options.first
        }
        return options.first { $0.strokes == strokes } ?? options.first
    }

    func strokes(forRadical radical: Int) -> Int? {
        selectedOption(forRadical: radical)?.strokes
    }

}

public struct RadicalForm: Identifiable, Equatable {
    let form: String
    public let radical: Int
    // その字形自体の画数(氵=3画/水=4画)。部首一覧の画数区切りに使う。新字体で数えた値
    let strokes: Int
    // 旧字体(伝統)で数えた画数。流儀が分かれる字形だけ持つ(無ければ strokes と同じ)
    let strokesTraditional: Int?
    public let name: String
    let categories: [String]

    public var id: String { "\(radical)-\(form)" }

    // 部首ごとの選択(設定)を反映した字形。艸(6画)を選べば一覧・見出しも 艸 で表示する(2503)。
    public func displayForm(choices: RadicalStrokeChoices) -> String {
        guard strokesTraditional != nil,
            let option = choices.selectedOption(forRadical: radical) else {
            return form
        }
        return option.form
    }

    // 部首ごとの選択(設定)を反映した画数。選択肢を持たない字形は plist の値そのまま。
    public func strokes(choices: RadicalStrokeChoices) -> Int {
        guard strokesTraditional != nil,
            let selected = choices.strokes(forRadical: radical) else {
            return strokes
        }
        return selected
    }
}

public enum KanjiRadicalCatalog {
    // bushu.plist は245エントリーの小さなデータなので初回参照時に一度だけ読む。
    private static let lock = NSLock()
    private static var cache: [RadicalForm]?
    // テスト用: バンドル未同梱の環境(unit test)でリポジトリの references/ を直接読ませる。
    // 欧文語彙の genericLatinLexiconDirectoryURLOverride と同じ役割。
    static var resourceDirectoryURLOverride: URL? {
        didSet {
            lock.lock()
            cache = nil
            cachedFormsByKanaName = nil
            lock.unlock()
        }
    }

    static var allForms: [RadicalForm] {
        lock.lock()
        if let cache {
            lock.unlock()
            return cache
        }
        lock.unlock()
        let loaded = load()
        lock.lock()
        cache = loaded
        lock.unlock()
        return loaded
    }

    // 部首名(かな)→字形(くさかんむり→[艹] 等)。変換の完全一致末尾供給に使う。
    // 1字の名前(の/に 等)は一般語と衝突するため対象外(2565)。
    private static var cachedFormsByKanaName: [String: [String]]?
    static var formsByKanaName: [String: [String]] {
        lock.lock()
        if let cachedFormsByKanaName {
            lock.unlock()
            return cachedFormsByKanaName
        }
        lock.unlock()
        var map: [String: [String]] = [:]
        for entry in allForms where entry.name.count >= 2 {
            if !(map[entry.name]?.contains(entry.form) ?? false) {
                map[entry.name, default: []].append(entry.form)
            }
        }
        lock.lock()
        cachedFormsByKanaName = map
        lock.unlock()
        return map
    }

    // カテゴリー内は画数順(同画数は部首番号順)。部首を探すときの手掛かりが画数のため、
    // 一覧もその順に並べ、画数の区切りを挟めるようにする(2447)。画数の流儀は設定で切替(2448)。
    public static func forms(
        in category: RadicalPositionCategory,
        choices: RadicalStrokeChoices = RadicalStrokeChoices()
    ) -> [RadicalForm] {
        allForms
            .filter { $0.categories.contains(category.rawValue) }
            .sorted { lhs, rhs in
                let left = lhs.strokes(choices: choices)
                let right = rhs.strokes(choices: choices)
                return left != right ? left < right : lhs.radical < rhs.radical
            }
    }

    private static func load() -> [RadicalForm] {
        let resolved = resourceDirectoryURLOverride?.appendingPathComponent("bushu.plist")
            ?? Bundle(for: KanaKanjiStore.self).url(forResource: "bushu", withExtension: "plist")
        guard let url = resolved,
            let data = try? Data(contentsOf: url),
            let raw = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else {
            return []
        }
        return raw.compactMap { entry in
            guard let form = entry["form"] as? String,
                let radical = entry["radical"] as? Int,
                let strokes = entry["strokes"] as? Int,
                let name = entry["name"] as? String,
                let categories = entry["categories"] as? [String] else {
                return nil
            }
            return RadicalForm(
                form: form,
                radical: radical,
                strokes: strokes,
                strokesTraditional: entry["strokesTraditional"] as? Int,
                name: name,
                categories: categories
            )
        }
    }
}
