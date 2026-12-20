import Foundation

// 漢字1文字ピッカーの索引。KanjiRadicalIndex.txt(部首番号→総画数→部首内画数→コードポイント順に
// バイト順ソート済み。1行 = "NNN\tSS\t字\t区点\t読み\tTT"、TT=総画数)を Data(mappedIfSafe) のまま保持し、
// 行頭 "NNN\t" のバイナリサーチで部首ブロックだけを切り出す。欧文語彙
// (GenericLatinLexiconFileIndex)と同じ方式で、常駐フットプリントを持たない。
public struct KanjiRadicalFileIndex {
    public struct Entry {
        public let character: String
        // 部首内画数。描画には使わないが、索引ファイルの並び(総画数→部首内画数)の検査(テスト)が読む
        let residualStrokes: Int
        public let kuten: String
        public let readings: String
        // 総画数(Unihan kTotalStrokes)。字グリッドの画数区切りに使う。0 は不明(区切りを出さない)
        public let totalStrokes: Int
    }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    // 部首番号(1〜214)に属する字を、ファイル順(総画数→部首内画数→コードポイント)で返す。
    public func entries(radical: Int) -> [Entry] {
        guard 1...214 ~= radical, !data.isEmpty else {
            return []
        }
        let key = Array(String(format: "%03d\t", radical).utf8)
        var results: [Entry] = []
        // キーはタブ込みの完全一致なので keyEndsAtTab=false(SortedTSVBlob の定義コメント参照)
        SortedTSVBlob.forEachLine(in: data, withKeyPrefix: key, keyEndsAtTab: false) { bytes, cursor, lineEnd in
            // フィールド分解: radical \t strokes \t 字 \t 区点 \t 読み \t 総画数
            var fieldStarts: [Int] = [cursor]
            var scan = cursor
            while scan < lineEnd {
                if bytes[scan] == 0x09 {
                    fieldStarts.append(scan + 1)
                }
                scan += 1
            }
            guard fieldStarts.count >= 5 else {
                return
            }
            func field(_ index: Int) -> String {
                let start = fieldStarts[index]
                let end = index + 1 < fieldStarts.count ? fieldStarts[index + 1] - 1 : lineEnd
                return String(decoding: bytes[start..<end], as: UTF8.self)
            }
            let character = field(2)
            if !character.isEmpty {
                results.append(
                    Entry(
                        character: character,
                        residualStrokes: Int(field(1)) ?? 0,
                        kuten: field(3),
                        readings: field(4),
                        totalStrokes: fieldStarts.count >= 6 ? (Int(field(5)) ?? 0) : 0
                    )
                )
            }
        }
        return results
    }
}

// 単漢字入力の読みの絞り込みの索引(4185、ユーザ指定)。KanjiReadingIndex.txt(tools/build_kanji_reading_index.py の出力。
// 音: "o\t読み\t字\t部首\t総画数"、訓: "k\t語幹\t訓の全体\t字\t部首\t総画数"。バイト順ソート)を mmap のまま引く。
// 音読みは完全一致(ひらがなで引く。カタカナで打っても同じ)、訓読みは語幹(KANJIDIC2 の たか.い の たか)の前方一致。
// 語幹を越えて送り仮名まで打った形(たかい)も、訓の全体の頭と合えば一致にする
public struct KanjiReadingFileIndex {
    public struct Match: Equatable {
        public let character: String
        public let radical: Int
        public let totalStrokes: Int
    }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    // 一致した字(重複なし)を 総画数→コードポイント の順で返す
    public func matches(reading rawReading: String) -> [Match] {
        let reading = Self.hiragana(rawReading)
        guard !reading.isEmpty, !data.isEmpty else {
            return []
        }
        var byCharacter: [String: Match] = [:]
        func collect(prefix: String, kunWholeMustStartWithReading: Bool) {
            let isKun = prefix.hasPrefix("k\t")
            SortedTSVBlob.forEachLine(in: data, withKeyPrefix: Array(prefix.utf8), keyEndsAtTab: false) { bytes, cursor, lineEnd in
                let fields = String(decoding: bytes[cursor..<lineEnd], as: UTF8.self).split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count >= (isKun ? 6 : 5) else {
                    return
                }
                if isKun, kunWholeMustStartWithReading, !fields[2].hasPrefix(reading) {
                    return
                }
                let offset = isKun ? 3 : 2
                let character = String(fields[offset])
                guard byCharacter[character] == nil else {
                    return
                }
                byCharacter[character] = Match(
                    character: character,
                    radical: Int(fields[offset + 1]) ?? 0,
                    totalStrokes: Int(fields[offset + 2]) ?? 0
                )
            }
        }
        // 音: 完全一致
        collect(prefix: "o\t\(reading)\t", kunWholeMustStartWithReading: false)
        // 訓: 語幹が打った読みで始まる(た→たか(高))
        collect(prefix: "k\t\(reading)", kunWholeMustStartWithReading: false)
        // 訓: 打った読みが語幹を越えて送り仮名まで来ている(たかい→語幹 たか、全体 たかい)
        var stem = ""
        for character in reading.dropLast() {
            stem.append(character)
            collect(prefix: "k\t\(stem)\t", kunWholeMustStartWithReading: true)
        }
        return byCharacter.values.sorted {
            ($0.totalStrokes, $0.character.unicodeScalars.first?.value ?? 0)
                < ($1.totalStrokes, $1.character.unicodeScalars.first?.value ?? 0)
        }
    }

    static func hiragana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0x30A1...0x30F6).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0x60) ?? scalar : scalar
        }))
    }
}

extension KanaKanjiStore {
    public func kanjiReadingIndex() -> KanjiReadingFileIndex {
        if let cached = withCacheLock({ cachedKanjiReadingIndex }) {
            return cached
        }
        let url = kanjiRadicalIndexDirectoryURLOverride?
            .appendingPathComponent("KanjiReadingIndex.txt")
            ?? Bundle(for: KanaKanjiStore.self).url(forResource: "KanjiReadingIndex", withExtension: "txt")
        let data = url.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) } ?? Data()
        let index = KanjiReadingFileIndex(data: data)
        withCacheLock { cachedKanjiReadingIndex = index }
        return index
    }

    // 索引の mmap は初回参照時に開き、以後キャッシュする(Data 保持のみなので常駐コスト無し)。
    public func kanjiRadicalIndex() -> KanjiRadicalFileIndex {
        if let cached = withCacheLock({ cachedKanjiRadicalIndex }) {
            return cached
        }
        let url = kanjiRadicalIndexDirectoryURLOverride?
            .appendingPathComponent("KanjiRadicalIndex.txt")
            ?? Bundle(for: KanaKanjiStore.self).url(forResource: "KanjiRadicalIndex", withExtension: "txt")
        let data = url.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) } ?? Data()
        let index = KanjiRadicalFileIndex(data: data)
        withCacheLock { cachedKanjiRadicalIndex = index }
        return index
    }

}
