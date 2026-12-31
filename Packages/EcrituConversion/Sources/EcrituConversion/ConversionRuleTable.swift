import Foundation

// 変換の規則の表を、バイナリ(ConversionRules.bin)を mmap したまま引く(表のデータ化。4256)。
// 表の元は Rules/*.tsv で、ビルドのたびに Tools/build_conversion_rules.py が検査してバイナリと ConversionRuleTables(表の位置)を作る。
// 形の説明はそのスクリプトの頭。Dictionary と違ってヒープを使わず、無い読みを引くのも速い
// (4,481 項目で 39ns。Dictionary は 288ns。Mac のシミュレーター)
struct ConversionRuleTable {
    let offset: Int
    let slotCount: Int
    let rowCount: Int
    /// いちばん長いキーの字数
    let longestKeyLength: Int

    struct Row {
        /// 元の表での行の順(0 から)
        let order: Int
        fileprivate let values: UnsafeRawPointer
        fileprivate let valueCount: Int

        var strings: [String] {
            var result: [String] = []
            result.reserveCapacity(valueCount)
            var cursor = values
            for _ in 0..<valueCount {
                let length = Int(cursor.loadUnaligned(as: UInt16.self))
                result.append(String(decoding: UnsafeRawBufferPointer(start: cursor + 2, count: length), as: UTF8.self))
                cursor += 2 + length
            }
            return result
        }

        // 重みの表の値は 表記(長さ+UTF-8)と Int32 の組の並び
        fileprivate var weights: WeightedRuleTable.Weights {
            var result: WeightedRuleTable.Weights = []
            result.reserveCapacity(valueCount)
            var cursor = values
            for _ in 0..<valueCount {
                let length = Int(cursor.loadUnaligned(as: UInt16.self))
                let surface = String(decoding: UnsafeRawBufferPointer(start: cursor + 2, count: length), as: UTF8.self)
                cursor += 2 + length
                result.append((surface, Int(cursor.loadUnaligned(as: Int32.self))))
                cursor += 4
            }
            return result
        }

        fileprivate func weight(of surface: String) -> Int? {
            var surface = surface
            return surface.withUTF8 { bytes in
                guard let start = bytes.baseAddress else { return nil }
                var cursor = values
                for _ in 0..<valueCount {
                    let length = Int(cursor.loadUnaligned(as: UInt16.self))
                    if length == bytes.count, memcmp(cursor + 2, start, length) == 0 {
                        return Int((cursor + 2 + length).loadUnaligned(as: Int32.self))
                    }
                    cursor += 2 + length + 4
                }
                return nil
            }
        }
    }

    private static let slotSize = 16
    // mmap したファイル。プロセスが終わるまで離さない
    private static let file: NSData = {
        guard let url = Bundle.module.url(forResource: "ConversionRules", withExtension: "bin"),
            let data = try? NSData(contentsOf: url, options: .alwaysMapped), data.length == ConversionRuleTables.byteCount else {
            // ビルドが必ず作って入れるので、ここへ来るのは組み込みが壊れたときだけ
            fatalError("ConversionRules.bin がありません")
        }
        return data
    }()

    func row(_ key: some StringProtocol) -> Row? {
        var key = String(key)
        let slots = Self.file.bytes + offset
        let text = slots + slotCount * Self.slotSize
        return key.withUTF8 { bytes in
            guard let start = bytes.baseAddress else { return nil }
            var hash: UInt64 = 0xCBF2_9CE4_8422_2325
            for byte in bytes {
                hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3
            }
            var index = Int(truncatingIfNeeded: hash) & (slotCount - 1)
            while true {
                let slot = slots + index * Self.slotSize
                let length = Int(slot.load(fromByteOffset: 4, as: UInt16.self))
                guard length > 0 else { return nil }
                if length == bytes.count, memcmp(text + Int(slot.load(as: UInt32.self)), start, length) == 0 {
                    return Row(
                        order: Int(slot.load(fromByteOffset: 12, as: UInt32.self)),
                        values: text + Int(slot.load(fromByteOffset: 8, as: UInt32.self)),
                        valueCount: Int(slot.load(fromByteOffset: 6, as: UInt16.self))
                    )
                }
                index = (index + 1) & (slotCount - 1)
            }
        }
    }

    subscript(key: some StringProtocol) -> [String]? {
        row(key)?.strings
    }

    /// 全部のキー。順は決まっていない
    var keys: [String] {
        let slots = Self.file.bytes + offset
        let text = slots + slotCount * Self.slotSize
        return (0..<slotCount).compactMap { index in
            let slot = slots + index * Self.slotSize
            let length = Int(slot.load(fromByteOffset: 4, as: UInt16.self))
            guard length > 0 else { return nil }
            return String(decoding: UnsafeRawBufferPointer(start: text + Int(slot.load(as: UInt32.self)), count: length), as: UTF8.self)
        }
    }

    /// キーが読みの頭に当たる行のうち、元の表でいちばん上のもの
    func firstRow(prefixing reading: String) -> (key: Substring, row: Row)? {
        var best: (key: Substring, row: Row)?
        for length in stride(from: 1, through: min(longestKeyLength, reading.count), by: 1) {
            let key = reading.prefix(length)
            if let row = row(key), row.order < best?.row.order ?? .max {
                best = (key, row)
            }
        }
        return best
    }
}

// 前の語(か読み) → 表記ごとの重み の表。1 つのキーに 表記と整数の組が並ぶ
struct WeightedRuleTable {
    typealias Weights = [(surface: String, weight: Int)]
    let table: ConversionRuleTable

    subscript(key: some StringProtocol) -> Weights? {
        table.row(key)?.weights
    }

    subscript(key: String, surface: String) -> Int? {
        table.row(key)?.weight(of: surface)
    }

    /// 全部の行。順は決まっていない
    var rows: [(key: String, weights: Weights)] {
        table.keys.map { ($0, self[$0] ?? []) }
    }

    /// キーが読みの頭に当たる行(読みそのものも含む)
    func rows(prefixing reading: String) -> [(key: String, weights: Weights)] {
        stride(from: 1, through: min(table.longestKeyLength, reading.count), by: 1).compactMap { length in
            let key = String(reading.prefix(length))
            return self[key].map { (key, $0) }
        }
    }
}

// 読みの中の手がかりで選ぶ差し替えの規則の表。手がかりの読みごとに 行の順、差し替える語の読み、前の表記、後の表記 が並ぶ
struct RewriteRuleTable {
    struct Rule {
        /// 元の表での行の順
        let order: Int
        let targetReading: String
        let from: String
        let to: String
    }
    let table: ConversionRuleTable

    /// 手がかりが読みのどこかにある規則を、元の表の順に返す。読みの中の区間を引くので、規則が増えても遅くならない
    func rules(in reading: String) -> [Rule] {
        var rules: [Rule] = []
        var seen = Set<Substring>()
        for start in reading.indices {
            var end = start
            for _ in 0..<table.longestKeyLength where end < reading.endIndex {
                end = reading.index(after: end)
                let cue = reading[start..<end]
                guard let values = table[cue], seen.insert(cue).inserted else {
                    continue
                }
                for index in stride(from: 0, to: values.count, by: 4) {
                    rules.append(Rule(order: Int(values[index]) ?? 0, targetReading: values[index + 1], from: values[index + 2], to: values[index + 3]))
                }
            }
        }
        return rules.sorted { $0.order < $1.order }
    }
}

// 目的語で決まる動詞の表。名詞の読みごとに 助詞、動詞の形の名前、動詞の表記の頭、名詞の表記、加点 が並ぶ
struct CollocationRuleTable {
    struct Entry {
        let particle: Character
        /// 動詞の活用形の読みの頭
        let prefixes: [String]
        /// 動詞の表記の頭
        let heads: [String]
        /// 名詞の表記
        let nouns: [String]
        let nounBonus: Int
    }
    let table: ConversionRuleTable

    /// 名詞の読みと助詞に合う組(表の順)。名詞の読みが表に無ければ nil、あっても助詞が合わなければ空
    func entries(nounReading: String, particle: Character) -> [Entry]? {
        entries(nounReading: nounReading) { $0 == particle }
    }

    /// 全部の組。順は決まっていない
    var allEntries: [Entry] {
        table.keys.flatMap { entries(nounReading: $0) { _ in true } ?? [] }
    }

    private func entries(nounReading: String, matching isMatch: (Character) -> Bool) -> [Entry]? {
        guard let values = table[nounReading] else { return nil }
        return stride(from: 0, to: values.count, by: 5).compactMap { index in
            guard let particle = values[index].first, isMatch(particle) else { return nil }
            return Entry(
                particle: particle,
                prefixes: ConversionRuleTables.objectVerbForms[values[index + 1]] ?? [],
                heads: values[index + 2].split(separator: ",").map(String.init),
                nouns: values[index + 3].split(separator: ",").map(String.init),
                nounBonus: Int(values[index + 4]) ?? 0
            )
        }
    }
}
