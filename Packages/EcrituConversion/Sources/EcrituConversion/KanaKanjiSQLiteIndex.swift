import Foundation
import SQLite3

// かな漢字辞書の SQLite 低レベルアクセス層。DB接続・プリペアドステートメントの管理と、
// 候補/活用/語コスト/単語LM(unigram/bigram)の問い合わせを担う。上位の意味処理は
// KanaKanjiStore が担当する。
private let sqliteTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class KanaKanjiSQLiteIndex {
    // 問い合わせの排他。以前は DispatchQueue.sync だったが、ジェネリックな sync は呼び出しごとに脱抽象化サンクの
    // 箱を確保する(点引き 1 回に約 5 個。3096 の確保実測)。全部 sync 利用だったので NSLock と意味は同じ
    private let queryLock = NSLock()

    @inline(__always)
    private func withQueryLock<T>(_ body: () throws -> T) rethrows -> T {
        queryLock.lock()
        defer { queryLock.unlock() }
        return try body()
    }
    // 問い合わせで読み損ねた(SQLITE_ROW/DONE 以外が返った)印。更新でファイルが差し替わった後の古い fd、
    // 壊れたページなど。立ったら Store が開き直す(2026-12-21、ユーザ指示)。queryLock の内側でだけ読み書きする
    private var readFailed = false
    var hasReadFailure: Bool { withQueryLock { readFailed } }

    // 1 行進める。行が無い(DONE)以外の失敗は readFailed に残す
    @inline(__always)
    private func stepRow(_ statement: OpaquePointer?) -> Bool {
        let result = sqlite3_step(statement)
        if result == SQLITE_ROW { return true }
        if result != SQLITE_DONE { readFailed = true }
        return false
    }

    private var database: OpaquePointer?
    private var selectCandidatesStatement: OpaquePointer?
    private var selectCandidatesBySourceStatement: OpaquePointer?
    private var selectCandidatesWithExactSourceStatement: OpaquePointer?
    // 短い読みで辞書を作る段の上限を超えた分(dictionary_overflow。4099)
    private var selectOverflowStatement: OpaquePointer?
    private var selectOverflowBySourceStatement: OpaquePointer?
    private var selectInflectionStatement: OpaquePointer?
    private var selectWordCostStatement: OpaquePointer?
    private var selectPersonNameStatement: OpaquePointer?
    private var selectPlaceNameStatement: OpaquePointer?
    private var selectWordLMUnigramStatement: OpaquePointer?
    private var selectWordLMBigramStatement: OpaquePointer?
    // 32 対をまとめて引く文(VALUES の CTE と結合)。点引きは 1 対ごとに VDBE のカーソル等を確保し直す
    // (連文節 1 打鍵で未キャッシュ 600 対超=確保 600 回超。3097)。まとめ引きなら 1 チャンクに数回
    static let wordLMBigramBatchSize = 32
    private var selectWordLMBigramBatchStatement: OpaquePointer?
    private var selectCandidateMinWordCostStatement: OpaquePointer?
    private(set) var hasSourceMetadata = false
    private(set) var hasInflectionMetadata = false
    private(set) var hasWordCostMetadata = false
    private(set) var hasPersonNameMetadata = false
    private(set) var hasPlaceNameMetadata = false
    private(set) var hasWordLMMetadata = false
    private(set) var hasCandidateMinWordCostMetadata = false
    private(set) var hasAnyEntries = false
    // 読み → 上限で落ちていて辞書へ戻した名詞(restored_nouns。4101)。開いた後は変わらない
    private(set) var restoredNounsByReading: [String: Set<String>] = [:]

    init?(databaseURL: URL) {
        var openedDatabase: OpaquePointer?
        // immutable=1: 辞書はビルド生成物の読み取り専用ファイル(実機は署名済みバンドル内)で
        // 実行中に変化しないため、SQLite にロック取得と journal/WAL 検査を一切させない。
        // 通常の READONLY オープンだと読み取り中に SHARED ロックを取り、キーボード拡張が
        // クエリ途中や未リセットのステートメントを抱えたままサスペンドされると、iOS が
        // 「suspended while holding a shared file lock」= 0xDEAD10CC で強制終了する。
        // 殺された旧インスタンスへの接続をホストアプリ(メッセージ/メモ)が再利用しようとして
        // launch failed → Apple 純正キーボードへ silent フォールバック、が実機ログで確定した
        // 「別キーボードが出る」事象の正体だった(2026-08-14 の統合ログで 2 時間に 3 回の
        // 0xDEAD10CC を確認)。URI 形式は非 ASCII パス(écritu.app)があるため percent-encode する。
        let encodedPath = databaseURL.path.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed
        ) ?? databaseURL.path
        let openResult = "file:\(encodedPath)?immutable=1".withCString { uriCString in
            sqlite3_open_v2(
                uriCString,
                &openedDatabase,
                SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI,
                nil
            )
        }

        guard openResult == SQLITE_OK,
            let openedDatabase else {
            if let openedDatabase {
                sqlite3_close(openedDatabase)
            }
            return nil
        }

        database = openedDatabase

        // メモリ対策(2570): mmap_size 未設定だと全ページ読みが malloc のページキャッシュ
        // (既定約2MB、dirty=footprint寄与)を経由する。辞書は読み取り専用+immutable なので
        // mmap 読みに切り替える(mmap ページは clean で jetsam 圧にならず、OSが自由に回収
        // できる)。ページキャッシュは mmap が効くぶん 512KB まで絞る。
        // 上限は 512MB(=辞書全体)だったが、実機の常駐は RSS 151MB まで伸びていた(3196 の実測。
        // footprint は 40MB で健全なのに常駐だけが大きい)。mmap ページは clean なので自プロセスの
        // jetsam 圧にはならないものの、端末全体の物理メモリを押さえ、前面アプリが落とされる側に
        // 加担する。よく引くページは収まる大きさに絞る(128MB)
        _ = sqlite3_exec(openedDatabase, "PRAGMA mmap_size=134217728;", nil, nil, nil)
        _ = sqlite3_exec(openedDatabase, "PRAGMA cache_size=-512;", nil, nil, nil)

        guard let candidateStatement = prepareStatement(
            sql: "SELECT candidate FROM dictionary_entries WHERE reading = ? ORDER BY rank ASC"
        ) else {
            return nil
        }
        selectCandidatesStatement = candidateStatement

        // 出どころは dictionary_entries.sources のビット集合(3302。以前は別表 candidate_sources)。
        // 列が無ければ出どころで絞らない(辞書は常にバンドル同梱のものなので、実際には起きない)
        hasSourceMetadata = columnExists(table: "dictionary_entries", column: "sources")
        if hasSourceMetadata {
            selectCandidatesBySourceStatement = prepareStatement(
                // かな識別(表層==読み)は常に残す(2854): 正規化形/表記形の区別は Sudachi が漢字語の
                // 表記ゆれを畳むための情報で、かな表記そのものには意味がない。いきなり は表記形タグしか
                // 持たないため normalise モードで候補集合から消え、唯一残った 行形(いきなり)が先頭に出ていた。
                // かなが正書かどうかの判定(LM 比較)は候補が残っていないと働けない
                // その読みに指定ソースの候補が1つも無いときは絞り込まない(2871): タグは
                // 漢字語の表記ゆれを畳むための情報で、Sudachi が付け忘れている読みがある。
                // けせる は 消せる/けせる とも 表記形タグしか持たず、normalise では 消せる が
                // 消えてかな けせる だけが残り、活用の供給元が失われて
                // かげはけせないからな が 影はけせないからな になっていた
                // ?1=読み、?2=指定ソースのビット。sources=0 は「記録なし」(旧 NOT EXISTS s_any)、
                // 最後の NOT EXISTS は「その読みに指定ソースの候補が 1 つも無い」(旧 s_reading)に対応する
                sql: "SELECT e.candidate FROM dictionary_entries e WHERE e.reading = ?1 AND (e.candidate = e.reading OR e.sources = 0 OR (e.sources & ?2) != 0 OR NOT EXISTS (SELECT 1 FROM dictionary_entries r WHERE r.reading = ?1 AND (r.sources & ?2) != 0)) ORDER BY e.rank ASC"
            )
            selectCandidatesWithExactSourceStatement = prepareStatement(
                sql: "SELECT candidate FROM dictionary_entries WHERE reading = ?1 AND (sources & ?2) != 0 ORDER BY rank ASC"
            )
        }

        // 短い読み(3 かな以下)で、辞書を作る段の上限(24 件、1 字の読みは 21 件)を超えた分(4099)。
        // 表が無い辞書では空を返す。出どころで絞るときは、記録なし(0)か指定のビットを持つ語だけ
        if tableExists("dictionary_overflow") {
            selectOverflowStatement = prepareStatement(
                sql: "SELECT candidate FROM dictionary_overflow WHERE reading = ?1 ORDER BY rank ASC"
            )
            selectOverflowBySourceStatement = prepareStatement(
                sql: "SELECT candidate FROM dictionary_overflow WHERE reading = ?1 AND (sources = 0 OR (sources & ?2) != 0) ORDER BY rank ASC"
            )
        }

        // 上限で落ちていて辞書へ戻した名詞(恒星/校歌/管。4101)。数十行なので開くときに全部読む
        if tableExists("restored_nouns"),
            let statement = prepareStatement(sql: "SELECT reading, candidate FROM restored_nouns") {
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let readingCString = sqlite3_column_text(statement, 0),
                    let candidateCString = sqlite3_column_text(statement, 1) else {
                    continue
                }
                restoredNounsByReading[String(cString: readingCString), default: []].insert(String(cString: candidateCString))
            }
            sqlite3_finalize(statement)
        }

        hasInflectionMetadata = tableExists("inflection_classes")
        if hasInflectionMetadata {
            selectInflectionStatement = prepareStatement(
                sql: "SELECT candidate, inflection_class FROM inflection_classes WHERE reading = ?"
            )
        }

        // 語コストは dictionary_entries.cost(3303。以前は別表 word_costs)。辞書は常にバンドル同梱のものを開くので
        // 旧スキーマへの分岐は持たない(列が無ければコストなしとして動く)
        hasWordCostMetadata = columnExists(table: "dictionary_entries", column: "cost")
        if hasWordCostMetadata {
            selectWordCostStatement = prepareStatement(
                sql: "SELECT candidate, cost FROM dictionary_entries WHERE reading = ? AND cost IS NOT NULL"
            )
        }

        // 人名区分(姓/名。Sudachi の 名詞,固有名詞,人名 由来)。旧形式の DB には表が無い=機能オフ(2845)
        hasPersonNameMetadata = tableExists("person_names")
        if hasPersonNameMetadata {
            selectPersonNameStatement = prepareStatement(
                sql: "SELECT candidate, kind FROM person_names WHERE reading = ?"
            )
        }

        // 地名区分(国/一般。Sudachi の 名詞,固有名詞,地名 由来。3633)。旧形式の DB には表が無い=機能オフ
        hasPlaceNameMetadata = tableExists("place_names")
        if hasPlaceNameMetadata {
            selectPlaceNameStatement = prepareStatement(
                sql: "SELECT candidate, kind FROM place_names WHERE reading = ?"
            )
        }

        // 連文節変換(案1: 自前単語 n-gram LM)。unigram/bigram の両テーブルが揃って初めて有効。
        hasWordLMMetadata = tableExists("word_lm_unigram") && tableExists("word_lm_bigram")
        if hasWordLMMetadata {
            selectWordLMUnigramStatement = prepareStatement(
                sql: "SELECT cost FROM word_lm_unigram WHERE surface = ?"
            )
            let rows = (0..<Self.wordLMBigramBatchSize).map { row in
                "(?\(row * 3 + 1), ?\(row * 3 + 2), ?\(row * 3 + 3))"
            }.joined(separator: ", ")
            selectWordLMBigramBatchStatement = prepareStatement(
                sql: "WITH pairs(idx, prev, cur) AS (VALUES \(rows)) "
                    + "SELECT pairs.idx, word_lm_bigram.cost FROM pairs JOIN word_lm_bigram "
                    + "ON word_lm_bigram.prev = pairs.prev AND word_lm_bigram.cur = pairs.cur"
            )
            selectWordLMBigramStatement = prepareStatement(
                sql: "SELECT cost FROM word_lm_bigram WHERE prev = ? AND cur = ?"
            )
        }

        // 表層→全読み最安 word_cost(読み跨ぎ unigram 借用の遮断用)。
        // 旧形式の DB には表が無い=機能オフで従来挙動のまま。
        hasCandidateMinWordCostMetadata = tableExists("candidate_min_word_costs")
        if hasCandidateMinWordCostMetadata {
            selectCandidateMinWordCostStatement = prepareStatement(
                sql: "SELECT min_cost FROM candidate_min_word_costs WHERE candidate = ?"
            )
        }

        if let probeStatement = prepareStatement(
            sql: "SELECT 1 FROM dictionary_entries LIMIT 1"
        ) {
            hasAnyEntries = sqlite3_step(probeStatement) == SQLITE_ROW
            sqlite3_finalize(probeStatement)
        }
    }

    deinit {
        if let selectCandidatesStatement {
            sqlite3_finalize(selectCandidatesStatement)
        }

        if let selectCandidatesBySourceStatement {
            sqlite3_finalize(selectCandidatesBySourceStatement)
        }

        if let selectCandidatesWithExactSourceStatement {
            sqlite3_finalize(selectCandidatesWithExactSourceStatement)
        }

        if let selectInflectionStatement {
            sqlite3_finalize(selectInflectionStatement)
        }

        if let selectOverflowStatement {
            sqlite3_finalize(selectOverflowStatement)
        }

        if let selectOverflowBySourceStatement {
            sqlite3_finalize(selectOverflowBySourceStatement)
        }

        if let selectWordCostStatement {
            sqlite3_finalize(selectWordCostStatement)
        }

        if let selectPersonNameStatement {
            sqlite3_finalize(selectPersonNameStatement)
        }

        if let selectPlaceNameStatement {
            sqlite3_finalize(selectPlaceNameStatement)
        }

        if let selectWordLMUnigramStatement {
            sqlite3_finalize(selectWordLMUnigramStatement)
        }

        if let selectWordLMBigramStatement {
            sqlite3_finalize(selectWordLMBigramStatement)
        sqlite3_finalize(selectWordLMBigramBatchStatement)
        }

        if let selectCandidateMinWordCostStatement {
            sqlite3_finalize(selectCandidateMinWordCostStatement)
        }

        if let database {
            sqlite3_close(database)
        }
    }

    func candidates(for reading: String, requiredSources: Set<String>?) -> [String] {
        withQueryLock {
            if let requiredSources,
                requiredSources.count == 1,
                hasSourceMetadata,
                let source = requiredSources.first,
                let statement = selectCandidatesBySourceStatement {
                return fetchCandidates(reading: reading, source: source, statement: statement)
            }

            guard let statement = selectCandidatesStatement else {
                return []
            }

            return fetchCandidates(reading: reading, source: nil, statement: statement)
        }
    }

    // 短い読みで辞書を作る段の上限を超えた分(4099)。dictionary_entries の候補とは重ならない
    func overflowCandidates(for reading: String, requiredSources: Set<String>?) -> [String] {
        withQueryLock {
            if let requiredSources,
                requiredSources.count == 1,
                let source = requiredSources.first,
                let statement = selectOverflowBySourceStatement {
                return fetchCandidates(reading: reading, source: source, statement: statement)
            }

            guard let statement = selectOverflowStatement else {
                return []
            }

            return fetchCandidates(reading: reading, source: nil, statement: statement)
        }
    }

    func candidates(withExactSource source: String, for reading: String) -> [String] {
        withQueryLock {
            guard hasSourceMetadata,
                let statement = selectCandidatesWithExactSourceStatement else {
                return []
            }

            return fetchCandidates(reading: reading, source: source, statement: statement)
        }
    }

    func inflectionClassMap(for reading: String) -> [String: String] {
        withQueryLock {
            guard hasInflectionMetadata,
                let statement = selectInflectionStatement else {
                return [:]
            }

            resetStatement(statement)

            let bindResult = reading.withCString { readingCString in
                sqlite3_bind_text(statement, 1, readingCString, -1, sqliteTransientDestructor)
            }

            guard bindResult == SQLITE_OK else {
                return [:]
            }

            var result: [String: String] = [:]

            while stepRow(statement) {
                guard let candidateCString = sqlite3_column_text(statement, 0),
                    let inflectionClassCString = sqlite3_column_text(statement, 1) else {
                    continue
                }

                let candidate = String(cString: candidateCString)
                let inflectionClass = String(cString: inflectionClassCString)

                guard !candidate.isEmpty,
                    !inflectionClass.isEmpty else {
                    continue
                }

                result[candidate] = inflectionClass
            }

            return result
        }
    }

    // 読みに対する人名候補(表層→姓/名)。表が無ければ空
    func personNameKindMap(for reading: String) -> [String: String] {
        kindMap(for: reading, statement: hasPersonNameMetadata ? selectPersonNameStatement : nil)
    }

    func placeNameKindMap(for reading: String) -> [String: String] {
        kindMap(for: reading, statement: hasPlaceNameMetadata ? selectPlaceNameStatement : nil)
    }

    // 読み→表層→区分(人名の 姓/名、地名の 国/一般)の共通の引き方
    private func kindMap(for reading: String, statement: OpaquePointer?) -> [String: String] {
        withQueryLock {
            guard let statement else {
                return [:]
            }

            resetStatement(statement)

            let bindResult = reading.withCString { readingCString in
                sqlite3_bind_text(statement, 1, readingCString, -1, sqliteTransientDestructor)
            }

            guard bindResult == SQLITE_OK else {
                return [:]
            }

            var result: [String: String] = [:]

            while stepRow(statement) {
                guard let candidateCString = sqlite3_column_text(statement, 0),
                    let kindCString = sqlite3_column_text(statement, 1) else {
                    continue
                }
                let candidate = String(cString: candidateCString)
                guard !candidate.isEmpty else {
                    continue
                }
                result[candidate] = String(cString: kindCString)
            }

            return result
        }
    }

    func wordCostMap(for reading: String) -> [String: Int] {
        withQueryLock {
            guard hasWordCostMetadata,
                let statement = selectWordCostStatement else {
                return [:]
            }

            resetStatement(statement)

            let bindResult = reading.withCString { readingCString in
                sqlite3_bind_text(statement, 1, readingCString, -1, sqliteTransientDestructor)
            }

            guard bindResult == SQLITE_OK else {
                return [:]
            }

            var result: [String: Int] = [:]

            while stepRow(statement) {
                guard let candidateCString = sqlite3_column_text(statement, 0) else {
                    continue
                }

                let candidate = Self.decodedSudachiEscapes(String(cString: candidateCString))
                guard !candidate.isEmpty else {
                    continue
                }

                result[candidate] = Int(sqlite3_column_int(statement, 1))
            }

            return result
        }
    }

    // 連文節 DP 用: 与えた表層集合の unigram コストをまとめて引く(1 回の sync 内で完結)。
    func wordLMUnigramCosts(for surfaces: [String]) -> [String: Int] {
        withQueryLock {
            guard hasWordLMMetadata,
                let statement = selectWordLMUnigramStatement else {
                return [:]
            }

            var result: [String: Int] = [:]
            result.reserveCapacity(surfaces.count)

            for surface in surfaces where result[surface] == nil {
                if let cost = singleTextKeyCost(statement, surface) {
                    result[surface] = cost
                }
            }

            return result
        }
    }

    // 読み跨ぎ借用遮断用: 表層集合の全読み最安 word_cost をまとめて引く。
    func candidateMinWordCosts(for candidates: [String]) -> [String: Int] {
        withQueryLock {
            guard hasCandidateMinWordCostMetadata,
                let statement = selectCandidateMinWordCostStatement else {
                return [:]
            }

            var result: [String: Int] = [:]
            result.reserveCapacity(candidates.count)

            for candidate in candidates where result[candidate] == nil {
                if let cost = singleTextKeyCost(statement, candidate) {
                    result[candidate] = cost
                }
            }

            return result
        }
    }

    // 連文節 DP 用: 与えた (prev, cur) 対の bigram コストをまとめて引く。キーは "prev\tcur"。
    func wordLMBigramCosts(for pairs: [(String, String)]) -> [String: Int] {
        withQueryLock {
            guard hasWordLMMetadata,
                let statement = selectWordLMBigramStatement else {
                return [:]
            }

            var result: [String: Int] = [:]
            result.reserveCapacity(pairs.count)

            for (prev, cur) in pairs {
                let key = "\(prev)\t\(cur)"
                if result[key] != nil {
                    continue
                }
                if let cost = bigramCost(statement, prev, cur) {
                    result[key] = cost
                }
            }

            return result
        }
    }

    // 入力と同じ並びで返す(鍵文字列を作らない。連文節の bigram 一括引きは対ごとに "prev\tcur" を 2 回組んでいた。3096)
    func wordLMBigramCostsAligned(for pairs: [(String, String)]) -> [Int?] {
        withQueryLock {
            var result = [Int?](repeating: nil, count: pairs.count)
            guard hasWordLMMetadata,
                let statement = selectWordLMBigramStatement else {
                return result
            }
            guard pairs.count >= 4, let batched = selectWordLMBigramBatchStatement else {
                for (index, pair) in pairs.enumerated() {
                    result[index] = bigramCost(statement, pair.0, pair.1)
                }
                return result
            }
            // 対の文字列を 1 本の UTF-8 バッファに NUL 区切りで並べ、その中を指す SQLITE_STATIC で束縛する
            // (対ごとの withCString 入れ子や複製束縛を避ける)。余った行は NULL(結合しない)
            let batchSize = Self.wordLMBigramBatchSize
            var buffer: [UInt8] = []
            buffer.reserveCapacity(batchSize * 24)
            var offsets = [Int](repeating: 0, count: batchSize * 2)
            var start = 0
            while start < pairs.count {
                let end = min(start + batchSize, pairs.count)
                buffer.removeAll(keepingCapacity: true)
                for row in 0..<(end - start) {
                    offsets[row * 2] = buffer.count
                    buffer.append(contentsOf: pairs[start + row].0.utf8)
                    buffer.append(0)
                    offsets[row * 2 + 1] = buffer.count
                    buffer.append(contentsOf: pairs[start + row].1.utf8)
                    buffer.append(0)
                }
                resetStatement(batched)
                buffer.withUnsafeBufferPointer { base in
                    guard let baseAddress = base.baseAddress else { return }
                    baseAddress.withMemoryRebound(to: CChar.self, capacity: base.count) { chars in
                        for row in 0..<batchSize {
                            let parameter = Int32(row * 3 + 1)
                            if row < end - start {
                                sqlite3_bind_int(batched, parameter, Int32(row))
                                sqlite3_bind_text(batched, parameter + 1, chars + offsets[row * 2], -1, nil)
                                sqlite3_bind_text(batched, parameter + 2, chars + offsets[row * 2 + 1], -1, nil)
                            } else {
                                sqlite3_bind_int(batched, parameter, -1)
                                sqlite3_bind_null(batched, parameter + 1)
                                sqlite3_bind_null(batched, parameter + 2)
                            }
                        }
                        while stepRow(batched) {
                            let row = Int(sqlite3_column_int(batched, 0))
                            if row >= 0, row < end - start {
                                result[start + row] = Int(sqlite3_column_int(batched, 1))
                            }
                        }
                    }
                }
                start = end
            }
            return result
        }
    }

    // 1 対だけ引く(遷移コスト内の その場引き用。配列も辞書も作らない)
    func wordLMBigramCost(prev: String, cur: String) -> Int? {
        withQueryLock {
            guard hasWordLMMetadata,
                let statement = selectWordLMBigramStatement else {
                return nil
            }
            return bigramCost(statement, prev, cur)
        }
    }

    // 文字列 1 本を鍵に 1 行の整数を引く。C 文字列の寿命内で bind→step を済ませるので SQLITE_STATIC(複製なし)で足りる。
    // reset しても束縛は残るが、次の呼び出しで必ず全パラメータを束縛し直すので古いポインタは参照されない
    private func singleTextKeyCost(_ statement: OpaquePointer, _ key: String) -> Int? {
        resetStatement(statement)
        return key.withCString { keyCString -> Int? in
            guard sqlite3_bind_text(statement, 1, keyCString, -1, nil) == SQLITE_OK else {
                return nil
            }
            return stepRow(statement) ? Int(sqlite3_column_int(statement, 0)) : nil
        }
    }

    private func bigramCost(_ statement: OpaquePointer, _ prev: String, _ cur: String) -> Int? {
        resetStatement(statement)
        return prev.withCString { prevCString -> Int? in
            cur.withCString { curCString -> Int? in
                guard sqlite3_bind_text(statement, 1, prevCString, -1, nil) == SQLITE_OK,
                    sqlite3_bind_text(statement, 2, curCString, -1, nil) == SQLITE_OK else {
                    return nil
                }
                return stepRow(statement) ? Int(sqlite3_column_int(statement, 0)) : nil
            }
        }
    }

    private func fetchCandidates(
        reading: String,
        source: String?,
        statement: OpaquePointer
    ) -> [String] {
        resetStatement(statement)

        let readingBindResult = reading.withCString { readingCString in
            sqlite3_bind_text(statement, 1, readingCString, -1, sqliteTransientDestructor)
        }

        guard readingBindResult == SQLITE_OK else {
            return []
        }

        if let source {
            // ?2=指定ソースのビット。知らない名前は 0 で、旧実装と同じく「候補ごとの照合は常に不成立・
            // 読み全体にも無い」= 絞り込まない(完全一致の文では 0 件)になる
            guard sqlite3_bind_int(statement, 2, Self.sourceBit(source)) == SQLITE_OK else {
                return []
            }
        }

        var results: [String] = []

        while stepRow(statement) {
            guard let candidateCString = sqlite3_column_text(statement, 0) else {
                continue
            }

            let candidate = Self.decodedSudachiEscapes(String(cString: candidateCString))

            if !candidate.isEmpty {
                results.append(candidate)
            }
        }

        return results
    }

    // Sudachi 由来の生エスケープ(\u0028( /\u0029) /\u002C, /\u002F/)のデコード。
    // 辞書ビルドが未デコードのまま収録した29件(\u0028株\u0029 等)への実行時対処。
    // 根本対処はビルド側(build_kana_kanji_sqlite.py)でのデコード+辞書再ビルド。
    static func decodedSudachiEscapes(_ text: String) -> String {
        guard text.contains("\\u") else {
            return text
        }
        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "\\",
                let hexStart = text.index(index, offsetBy: 2, limitedBy: text.endIndex),
                let hexEnd = text.index(index, offsetBy: 6, limitedBy: text.endIndex),
                text[text.index(after: index)] == "u",
                let value = UInt32(text[hexStart..<hexEnd], radix: 16),
                let scalar = Unicode.Scalar(value) {
                result.append(Character(scalar))
                index = hexEnd
                continue
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    private func resetStatement(_ statement: OpaquePointer) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    private func prepareStatement(sql: String) -> OpaquePointer? {
        guard let database else {
            return nil
        }

        var statement: OpaquePointer?
        let prepareResult = sql.withCString { sqlCString in
            sqlite3_prepare_v2(database, sqlCString, -1, &statement, nil)
        }

        guard prepareResult == SQLITE_OK,
            let statement else {
            return nil
        }

        return statement
    }

    // 出どころ名 → dictionary_entries.sources のビット。tools/build_kana_kanji_sqlite.py の SOURCE_BITS と一致させる
    static func sourceBit(_ source: String) -> Int32 {
        switch source {
        case KanaKanjiCandidateSourceTag.surface: return 1
        case KanaKanjiCandidateSourceTag.normalized: return 2
        case KanaKanjiCandidateSourceTag.adjectiveGaru: return 4
        default: return 0
        }
    }

    private func columnExists(table: String, column: String) -> Bool {
        guard database != nil,
            let statement = prepareStatement(sql: "SELECT 1 FROM pragma_table_info(?) WHERE name = ? LIMIT 1") else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        let bound = table.withCString { t in
            column.withCString { c in
                sqlite3_bind_text(statement, 1, t, -1, sqliteTransientDestructor) == SQLITE_OK
                    && sqlite3_bind_text(statement, 2, c, -1, sqliteTransientDestructor) == SQLITE_OK
            }
        }
        guard bound else {
            return false
        }
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private func tableExists(_ tableName: String) -> Bool {
        guard database != nil,
            let statement = prepareStatement(
                sql: "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1"
            ) else {
            return false
        }

        defer {
            sqlite3_finalize(statement)
        }

        let bindResult = tableName.withCString { tableNameCString in
            sqlite3_bind_text(statement, 1, tableNameCString, -1, sqliteTransientDestructor)
        }

        guard bindResult == SQLITE_OK else {
            return false
        }

        return sqlite3_step(statement) == SQLITE_ROW
    }
}
