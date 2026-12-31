import Foundation

/// 読みごとの表記の並びの表。中身は Rules/*.tsv(4256 で Swift のリテラルから移した。重複や書き間違いはビルドのときに止まる)
public enum KanaKanjiSeedDictionary {
    /// 1 字の読みなどを単独で変換したときの並び(3999)。Rules/standalone_orders.tsv
    public static let singleKanaOrder = ReadingSurfaces(ConversionRuleTables.standaloneOrders)

    /// 端末の版だけが足す並び(Mac 版の MacConversionAdditions.seed)。形は Rules/seed.tsv と同じで、同じ読みは端末の版を使う。
    /// 全部の版に入れるときは、行をそのまま Rules/seed.tsv へ移して端末の版の表から消す。iPhone 版は何も入れない(空のまま)
    private static var platformSeed: [String: [String]] = [:]
    private static var isSeedBuilt = false

    /// 端末の版の並びを入れる。seed は最初に引いたときに一度だけ作るので、変換を始める前に呼ぶ
    public static func installPlatformSeed(_ additions: [String: [String]]) {
        if isSeedBuilt {
            assert(additions == platformSeed, "seed を引いた後に端末の版の並びを変えようとした")
            return
        }
        platformSeed = additions
    }

    /// 候補の先頭に置く並び。連文節の部品の供給と並びにも使う。Rules/seed.tsv
    public static let seed: ReadingSurfaces = {
        isSeedBuilt = true
        return ReadingSurfaces(ConversionRuleTables.seed, replacing: platformSeed)
    }()

    /// 表示の段で最後尾へ回す表記。Rules/presentation_tail.tsv
    static let presentationTailSeed = ReadingSurfaces(ConversionRuleTables.presentationTail)

    /// 表示の段で先頭に並べる表記。Rules/presentation_orders.tsv
    static let presentationOrderSeed = ReadingSurfaces(ConversionRuleTables.presentationOrders)

    /// 読みが完全に一致するときだけ末尾に足す表記。Rules/exact_reading_surfaces.tsv に、辞書の「の込み」読みの表
    /// (GenitiveReadingTable、生成)を合流させる(3678)
    static let exactReadingOnlySeed = ReadingSurfaces(
        ConversionRuleTables.exactReadingSurfaces, appending: GenitiveReadingTable.resupplied
    )
}

/// 読み → 表記の並び。Dictionary と同じ書き方で引ける
public struct ReadingSurfaces: Sequence {
    private let table: ConversionRuleTable
    /// 同じ読みがあれば、表の代わりに使う並び
    private let replacements: [String: [String]]
    /// 表の並びの後ろに足す表記
    private let additions: [String: [String]]

    init(_ table: ConversionRuleTable, replacing replacements: [String: [String]] = [:], appending additions: [String: [String]] = [:]) {
        self.table = table
        self.replacements = replacements
        self.additions = additions
    }

    public subscript(reading: String) -> [String]? {
        guard let surfaces = replacements[reading] ?? table[reading] else {
            return additions[reading]
        }
        guard let added = additions[reading] else {
            return surfaces
        }
        return surfaces + added.filter { !surfaces.contains($0) }
    }

    public var count: Int {
        readings.count
    }

    public var isEmpty: Bool {
        table.rowCount == 0 && replacements.isEmpty && additions.isEmpty
    }

    /// 全部の読み。順は決まっていない
    private var readings: Set<String> {
        Set(table.keys).union(replacements.keys).union(additions.keys)
    }

    public func makeIterator() -> AnyIterator<(key: String, value: [String])> {
        AnyIterator(readings.lazy.compactMap { reading in self[reading].map { (key: reading, value: $0) } }.makeIterator())
    }
}
