import Foundation
import SQLite3

private struct KanaKanjiInflectionEntry: Codable {
    let candidate: String
    let inflectionClass: String
}

public final class KanaKanjiStore {
    private let appGroupID: String
    let defaults: UserDefaults?
    private let fileManager = FileManager.default
    // システム辞書 JSON キャッシュの排他。DispatchQueue.sync はジェネリックな sync が呼び出しごとに箱を確保する
    // (供給段で打鍵あたり約 250 回。3096)ので NSLock に。全部 sync 利用だったので意味は同じ
    private let systemDictionaryLock = NSLock()

    @inline(__always)
    private func withSystemDictionaryLock<T>(_ body: () throws -> T) rethrows -> T {
        systemDictionaryLock.lock()
        defer { systemDictionaryLock.unlock() }
        return try body()
    }
    // キャッシュ保護ロック。変換は通常 candidateGenerationQueue(直列)で走るが、
    // 変換キーの同期変換(main)とメモリ警告時のキャッシュ解放(main)が並行し得るため、
    // 可変キャッシュへのアクセスはすべてこのロック越しに行う。sqlite クエリや JSON
    // デコード等の重い処理はロックの外で行うこと(二重計算は無害、競合変異は未定義)。
    private let cacheLock = NSLock()

    // 学習データ永続化用のバックグラウンドキュー。確定(learn)のたびに学習辞書・学習スコア
    // 全体を JSONEncoder で再エンコードして UserDefaults へ書くのは、学習データの成長に
    // 比例して確定タップを重くするため、メモリ内キャッシュだけ同期更新し永続化は非同期で
    // 行う(直列キューなので最終書き込みが必ず勝つ)。手動の追加語彙(addUserEntry)は
    // 頻度が低くテストが直後にフレッシュな store で読むため同期のまま。
    let learningPersistQueue = DispatchQueue(
        label: "com.kusakabe.ecritu.kana-kanji.learning-persist",
        qos: .utility
    )

    func withCacheLock<T>(_ body: () -> T) -> T {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return body()
    }
    // かな識別(候補==読み)の学習を許可する読みの最大長。ちゃんと/そして/ありがとう 等の
    // 単語相当は許可し、文丸ごと(きょうはいいてんきですね 等)は拒否して連文節の
    // 最安素通りブロック事故(かな確定学習の事故時代の汚染含む)を防ぐ。
    static let kanaIdentityLearnableMaxReadingCount = 6
    static let initialLearningScores: [String: Int] = [
        "かった\t交った": -1_000_000_000,
        "かった\t支った": -1_000_000_000
    ]
    // 汎用Latinサジェスト語彙(同梱の頻度リスト。追加語彙とは別レイヤー)のエントリ。
    // rank はリスト内の頻度順位(小さいほど高頻度)。
    struct GenericLatinLexiconEntry {
        let searchKey: String
        let candidate: String
        let rank: Int
    }
    private var sqliteIndex: KanaKanjiSQLiteIndex?
    private var didAttemptSQLiteIndexLoad = false
    // 開いた辞書ファイルの身元(inode・大きさ・更新時刻)。版の更新で差し替わったら開き直す(2026-12-21)
    private var sqliteIndexFileIdentity: [FileAttributeKey: AnyHashable]?
    private var sqliteIndexLastIdentityCheck: TimeInterval = 0
    private var cachedSystemDictionary: [String: [String]]?
    private var cachedSupplementalSystemDictionary: SupplementalVocabCompactStore? {
        didSet { cachedCuratedLongReadingLengths = nil }
    }
    // 追加語彙(補助語彙 SecondVocab)由来の欧文サジェスト索引。ビルド時に前計算した
    // LatinSuggestionSupplemental.txt(キーのバイト順ソート済み)を mmap で保持するだけで、
    // 実行時構築(補助語彙 15k 件の走査で fp +8MB のピーク)は無くなった(2770)
    var cachedLatinSupplementalIndex: GenericLatinLexiconFileIndex?
    // 汎用Latinサジェスト語彙のmmap索引キャッシュ(言語別)と有効言語
    // (既定は全言語OFF。設定で言語別にON)。索引は Data(mappedIfSafe) 保持のみで
    // 常駐フットプリントを持たない(GenericLatinLexiconFileIndex 定義コメント参照)。
    var cachedGenericLatinLexiconIndexByLanguage: [String: GenericLatinLexiconFileIndex] = [:]
    var genericLatinLexiconEnabledLanguages: Set<String> = []
    // テスト用: bundle 未同梱の環境(unit test)でリポジトリのtxtを直接読ませるディレクトリ
    var genericLatinLexiconDirectoryURLOverride: URL?
    // 漢字1文字ピッカーの索引(mmap)。テスト用に読み込み元を差し替えられるようにする。
    var cachedKanjiRadicalIndex: KanjiRadicalFileIndex?
    // 単漢字入力の読みの絞り込みの索引(mmap。4185)。読み込み元は kanjiRadicalIndexDirectoryURLOverride と同じ
    var cachedKanjiReadingIndex: KanjiReadingFileIndex?
    var kanjiRadicalIndexDirectoryURLOverride: URL?
    // テスト用: bundle 未同梱の環境(unit test)で初期投入の語彙(sacoche+misc)を直接渡す(3427)
    var initialAjoutVocabularyOverride: [String: [String]]?
    /// テスト用: 同梱の追加語彙(sacoche)の代わり
    var shippedAjoutVocabularyOverride: [String: [String]]?
    private var cachedSystemCandidateSources: [String: [String: Set<String>]]?
    private var cachedInflectionDictionary: [String: [String: String]]?
    // 読み別の inflection_classes キャッシュ(連文節の辞書形述語判定用)
    // 上限なしの [String: [String: String]] だった(3208)。区間ごとに読みが増えるので長いセッションで
    // 単調増加し(Mac の模擬 1,500 読みで 1,720 / 3,694 件)、String キー+入れ子辞書の小片が一時確保の
    // 間に散って malloc アリーナを返せなくする「くさび」になっていた。word_costs と同じ 2 世代方式で
    // 上限を付ける(直近 limit/2 件は必ず残る)
    private var cachedInflectionClassMapsByReading = TwoGenerationCache<String, [String: String]>()
    // 読み別の人名区分キャッシュ(連文節の人名判定用。表層→姓/名。空も覚える)
    private var cachedPersonNameKindsByReading = TwoGenerationCache<String, [String: String]>()
    // 読み別の地名区分キャッシュ(連文節の地名判定用。表層→国/一般。3633)
    private var cachedPlaceNameKindsByReading = TwoGenerationCache<String, [String: String]>()
    private static let readingMapCacheLimit = 2048
    // 連文節 DP の LM 点引きキャッシュ。前置き入力ではスパン/ペアの大半が毎キーストロークで
    // 再出現するため、点クエリ(1変換あたり unigram 数百+bigram 千超)を初出のみに抑える。
    // 「未観測」も番兵(-1)で覚える — LM のヒット率は低く、negative キャッシュが本体。
    // 上限超過時は全消去(まれな一括再クエリで済ませ、LRU 管理のオーバーヘッドを避ける)。
    // LM 点引きキャッシュは長寿命のためキーを64bitハッシュ化し、POD 辞書
    // ([UInt64: Int]=キー・値とも単一連続バッファに内蔵)へ集約する。エントリごとの
    // String がヒープに散在して malloc アリーナを断片化させるのを防ぐ(2566)。
    // Hasher はプロセス内で安定(キャッシュはプロセス内限り)。64bit 衝突(〜10^-10)は
    // コスト近似として許容。
    // 2 世代方式(3038): 以前は上限到達で全消しだったため、1 変換で数百〜千件強の点クエリが続く
    // 連続入力では数変換ごとに全部捨てて sqlite を引き直していた(perf テストの warm 計測で
    // 実行時間の約 18% が sqlite3_step)。半分ずつ世代を送ることで、直近 limit/2 件は必ず残る
    struct TwoGenerationCache<Key: Hashable, Value> {
        private var current: [Key: Value] = [:]
        private var previous: [Key: Value] = [:]
        // 世代の 1 本目だけ reserveCapacity が掛かっていなかった(3201)。空から育つと
        // rehash のたびに一回り大きい塊を確保して前のを捨てる成長列になり、長寿命の
        // キャッシュがアリーナに穴を開ける側に回る。最初から上限ぶんを一度で取る
        private var didReserveCurrent = false
        var count: Int { current.count + previous.count }
        subscript(key: Key) -> Value? {
            current[key] ?? previous[key]
        }
        mutating func set(_ value: Value, for key: Key, limit: Int) {
            if !didReserveCurrent {
                didReserveCurrent = true
                current.reserveCapacity(max(1, limit / 2))
            }
            if current.count >= max(1, limit / 2) {
                previous = current
                current = [:]
                current.reserveCapacity(max(1, limit / 2))
            }
            current[key] = value
        }
        mutating func removeAll(keepingCapacity: Bool) {
            current.removeAll(keepingCapacity: keepingCapacity)
            previous.removeAll(keepingCapacity: false)
            // 容量を手放したなら次の set で取り直す(3201)
            didReserveCurrent = keepingCapacity
        }
    }
    typealias TwoGenerationLMCache = TwoGenerationCache<UInt64, Int>
    private var cachedWordLMUnigram = TwoGenerationLMCache()
    private var cachedWordLMBigram = TwoGenerationLMCache()
    #if DEBUG
    // perf テスト用: bigram 点クエリの要求数と sqlite まで行った数(ヒット率の確認。3038)
    nonisolated(unsafe) static var diagnosticsLMBigramRequested = 0
    nonisolated(unsafe) static var diagnosticsLMBigramFetched = 0
    #endif
    private static func lmCacheKey(_ a: String) -> UInt64 {
        var hasher = Hasher()
        hasher.combine(a)
        return UInt64(bitPattern: Int64(hasher.finalize()))
    }
    private static func lmCacheKey(_ a: String, _ b: String) -> UInt64 {
        var hasher = Hasher()
        hasher.combine(a)
        hasher.combine(b)
        return UInt64(bitPattern: Int64(hasher.finalize()))
    }
    // 表層→全読み最安 word_cost(読み跨ぎ unigram 借用の遮断用。未収録は番兵)
    private var cachedCandidateMinWordCosts: [String: Int] = [:]
    // 8192 で通常の入力セッションには十分(1変換あたりの点クエリは数百〜千件強で、
    // negative キャッシュのヒット率は上限縮小の影響をほぼ受けない)。32768 時代は
    // 最悪ケースで両テーブル合計 ~8MB 級に育ち得た(メモリ監査 2026-07 の残項目)。
    private static let wordLMCacheLimit = 8192
    private static let wordLMCacheLimitConstrained = 2048
    private static let wordLMMissingSentinel = -1
    // 読み別 word_costs キャッシュ(連文節のノード列挙が span ごとに引く)
    // 2 世代方式(3075): 上限で全消しだと数十変換ごとに読み別 word_costs を全部引き直していた(Mac の長セッション模擬で wc=4025→309)
    private var cachedWordCostsByReading = TwoGenerationCache<String, [String: Int]>()
    private static let wordCostsCacheLimit = 4096
    private static let wordCostsCacheLimitConstrained = 1024
    // メモリ警告が続くときの縮小モード(cacheLock 保護)。キャッシュ上限を下げて再成長を
    // 抑える — sqlite クローズ(節約約2MB・変換品質全損)より割の良い中間手段。
    private var isConstrainedMemoryCacheMode = false
    private var activeWordLMCacheLimit: Int {
        isConstrainedMemoryCacheMode ? Self.wordLMCacheLimitConstrained : Self.wordLMCacheLimit
    }
    private var activeWordCostsCacheLimit: Int {
        isConstrainedMemoryCacheMode ? Self.wordCostsCacheLimitConstrained : Self.wordCostsCacheLimit
    }
    private var cachedInitialAjoutVocabulary: [String: [String]]?
    /// cachedInitialAjoutVocabulary を作ったときに除いた、端末で消された語(4232)
    private var removedShippedWordsInCache: [String: [String]] = [:]
    private var cachedInitialShortcutVocabulary: [String]?
    var cachedAjoutVocabulary: [String: [String]]? {
        didSet {
            cachedCuratedLongReadingLengths = nil
            if cachedAjoutVocabulary == nil {
                cachedUserRegisteredAjoutVocabulary = nil
            }
        }
    }
    // 追加語彙のうち、使う人が自分で登録した語(読み→表記。4259)
    private var cachedUserRegisteredAjoutVocabulary: [String: [String]]?
    private var cachedCuratedLongReadingLengths: Set<Int>?
    var cachedLearnedDictionary: [String: [String]]?
    var cachedChosenSurfaces: [String: [String]]?
    private var cachedSuppressedCandidatesByReading: [String: Set<String>]?
    private var cachedShortcutVocabulary: [String]?
    private var cachedBundledHiddenSuppression: [String: [String]]?
    private var cachedBundledHiddenNounSuppression: [String: [String]]?
    private var cachedSuppressedCandidatesByReadingForDeinflection: [String: Set<String>]?
    // 設定で決まる抑制(X.7 名詞以外の熟字訓やそれに類するもの の、活用する語。読み→表記。4073)。converter が設定から作って渡す。
    // キャッシュではないので clearSharedDataCaches では消さない(cacheLock 保護)
    private var settingDrivenSuppression: [String: [String]] = [:]
    var cachedLearningScores: [String: Int]?
    var cachedLearningScoresByReading: [String: [String: Int]]?
    // 共有設定から最後に読めた生のデータ(キーごと。cacheLock 保護。4037)。キャッシュを捨てても残し、読み取りに失敗したときに使う
    var lastGoodSharedData: [String: Data] = [:]
    var lastSharedReadFailureLogAt: [String: CFAbsoluteTime] = [:]
    // 読み取りの失敗を残す先(キーボードは診断ログの重要な記録へ。設定しなければ何もしない)
    nonisolated(unsafe) public static var sharedReadFailureLogHandler: ((String) -> Void)?
    // 学習の永続化デバウンス(2715): 確定ごとの全量コピー+全量 JSON 化をやめ、数秒まとめて1回書く
    var learningPersistDirtyLearned = false
    var learningPersistDirtyScores = false
    var learningPersistDirtyChosen = false
    var learningPersistWorkItem: DispatchWorkItem?

    public init(appGroupID: String) {
        self.appGroupID = appGroupID
        self.defaults = UserDefaults(suiteName: appGroupID)
    }

    // バンドル優先で辞書ファイルを解決する。以前は app-group 優先だったが、正当な更新経路の
    // 無い遺物(旧仕組みで実機の app group に残った古い辞書)が半永久的に新しいバンドル辞書を
    // 覆い隠し、鴣う 等の旧ハーベストのジャンクや修正済みの誤り(のめる→飲む)が実機だけで
    // 再発し続けていた。バンドルは毎ビルド tmp から最新が入るため、実体があればバンドルを使い、
    // その際 app-group 側の同名遺物は削除して容量も回収する。app-group はバンドルに実体が
    // 無い場合のフォールバックとしてのみ残す。
    // テスト用: App Group コンテナの代わりに使うディレクトリー。テスト環境の偽 group ID での
    // containerURL(forSecurityApplicationGroupIdentifier:) はプロセス初回に約40秒かかる
    // (containermanagerd の解決/作成)ため、テストはローカルディレクトリーで代替する(2515)。
    public static var sharedContainerURLOverride: URL?
    /// 同梱の資源を探す束の差し替え(テスト用。4267)
    static var resourceBundleOverride: Bundle?

    func sharedOrBundledDictionaryURL(filename: String) -> URL? {
        let sharedURL: URL? = (Self.sharedContainerURLOverride
            ?? fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
        ).map { $0.appendingPathComponent(filename) }

        func isUsableFile(_ url: URL) -> Bool {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true,
                let size = values.fileSize,
                size > 0 else {
                return false
            }
            return true
        }

        // Bundle の検索は、名前が合成形の É(U+00C9)のファイルを見つけない(分解形 E+U+0301 なら見つける。macOS で確認、iOS 26.5 の
        // シミュレーターでも同じ)。同梱の ÉcrituSecondVocab.eccs は合成形なので、下の 3 つめで置き場を直接見る(4267。Mac 版の d9f7cd4b と同じ)
        let bundle = Self.resourceBundleOverride ?? Bundle(for: KanaKanjiStore.self)
        let nsFilename = filename as NSString
        let resourceName = nsFilename.deletingPathExtension
        let resourceExtension = nsFilename.pathExtension

        let resourceURLs: [URL?] = [
            bundle.url(forResource: filename, withExtension: nil),
            resourceExtension.isEmpty
                ? nil
                : bundle.url(forResource: resourceName, withExtension: resourceExtension),
            // macOS の Bundle は É で始まる名前(ÉcrituSecondVocab.eccs)を見つけられず、Mac 版で補助語彙が読めていなかった(4261)。置き場を直接見る
            bundle.resourceURL?.appendingPathComponent(filename)
        ]

        for resourceURL in resourceURLs.compactMap({ $0 }) where isUsableFile(resourceURL) {
            if let sharedURL, isUsableFile(sharedURL) {
                try? fileManager.removeItem(at: sharedURL)
            }
            return resourceURL
        }

        if let sharedURL, isUsableFile(sharedURL) {
            return sharedURL
        }

        return nil
    }

    // JSONフォールバックのサイズ上限。キーボード拡張の footprint 予算(60〜80MB)に対し、
    // JSON時代(edition 1829以前)の App Group に残った巨大辞書JSON(30〜54MB、デコード後
    // 実メモリ3〜5倍)を丸ごとデコードすると jetsam 確実なため、デコード自体を拒否して
    // seed フォールバックに劣化させる。現行のバンドル同梱はプレースホルダ(数バイト)。
    private static let dictionaryDataMaxByteCount = 4 * 1024 * 1024

    private func sharedOrBundledDictionaryData(filename: String) -> Data? {
        guard let resourceURL = sharedOrBundledDictionaryURL(filename: filename),
            let values = try? resourceURL.resourceValues(forKeys: [.fileSizeKey]),
            let size = values.fileSize,
            size <= Self.dictionaryDataMaxByteCount,
            let data = try? Data(contentsOf: resourceURL),
            !data.isEmpty else {
            return nil
        }

        return data
    }

    private func sqliteIndexIfAvailable() -> KanaKanjiSQLiteIndex? {
        withSystemDictionaryLock {
            if let sqliteIndex {
                // 読み損ねた・ファイルが差し替わったときは開き直す。身元の確認は打鍵ごとに stat しないよう 2 秒に 1 回
                let now = Date().timeIntervalSinceReferenceDate
                var needsReopen = sqliteIndex.hasReadFailure
                if !needsReopen, now - sqliteIndexLastIdentityCheck >= 2 {
                    sqliteIndexLastIdentityCheck = now
                    if let url = sharedOrBundledDictionaryURL(filename: KanaKanjiStorageKeys.systemDictionarySQLiteFilename) {
                        needsReopen = Self.fileIdentity(of: url) != sqliteIndexFileIdentity
                    }
                }
                guard needsReopen else {
                    return sqliteIndex
                }
                self.sqliteIndex = nil
                sqliteIndexFileIdentity = nil
                didAttemptSQLiteIndexLoad = false
            }

            guard let databaseURL = sharedOrBundledDictionaryURL(
                filename: KanaKanjiStorageKeys.systemDictionarySQLiteFilename
            ) else {
                // Keep retry enabled so a later App Group install can be picked up.
                didAttemptSQLiteIndexLoad = false
                return nil
            }

            guard !didAttemptSQLiteIndexLoad else {
                return nil
            }

            didAttemptSQLiteIndexLoad = true

            guard let sqliteIndex = KanaKanjiSQLiteIndex(databaseURL: databaseURL) else {
                // Allow retry in case the database is still being copied.
                didAttemptSQLiteIndexLoad = false
                return nil
            }

            self.sqliteIndex = sqliteIndex
            sqliteIndexFileIdentity = Self.fileIdentity(of: databaseURL)
            sqliteIndexLastIdentityCheck = Date().timeIntervalSinceReferenceDate
            return sqliteIndex
        }
    }

    private static func fileIdentity(of url: URL) -> [FileAttributeKey: AnyHashable]? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        var identity: [FileAttributeKey: AnyHashable] = [:]
        for key in [FileAttributeKey.systemFileNumber, .size, .modificationDate] {
            if let value = attributes[key] as? AnyHashable {
                identity[key] = value
            }
        }
        return identity
    }

    public func isSystemDictionaryFallback() -> Bool {
        guard let sqliteIndex = sqliteIndexIfAvailable() else {
            return true
        }

        return !sqliteIndex.hasAnyEntries
    }

    func prepareSystemDictionaryIfNeeded(onLoaded: (() -> Void)? = nil) {
        guard onLoaded != nil else {
            _ = sqliteIndexIfAvailable()
            return
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            _ = self?.sqliteIndexIfAvailable()

            DispatchQueue.main.async {
                onLoaded?()
            }
        }
    }

    // 辞書を作る段の上限(1 つの読みに 24 件)で落ちていて、辞書へ戻した名詞(恒星/校歌/管。sqlite の restored_nouns。4101)。
    // 辞書の候補(systemCandidates)にも入っている。読み全体がその読みのときの候補で、今までの語の後ろに並べるのに使う
    func restoredNouns(for reading: String) -> Set<String> {
        sqliteIndexIfAvailable()?.restoredNounsByReading[reading] ?? []
    }

    // 短い読みで辞書を作る段の上限を超えた分(sqlite の dictionary_overflow。4099)。systemCandidates には入らないので、
    // 文の変換の部品・語幹の合成・活用の基底には現れない。sqlite が開けないとき(JSON の予備)は空
    func overflowSystemCandidates(
        for reading: String,
        mode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

        guard !normalizedReading.isEmpty,
            let sqliteIndex = sqliteIndexIfAvailable() else {
            return []
        }

        return sqliteIndex.overflowCandidates(
            for: normalizedReading,
            requiredSources: mode.requiredSystemSources
        )
    }

    func systemCandidates(
        for reading: String,
        mode: KanaKanjiCandidateSourceMode
    ) -> [String] {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

        guard !normalizedReading.isEmpty else {
            return []
        }

        if let sqliteIndex = sqliteIndexIfAvailable() {
            return sqliteIndex.candidates(
                for: normalizedReading,
                requiredSources: mode.requiredSystemSources
            )
        }

        let supplementalCandidates = loadSupplementalSystemDictionary().candidates(for: normalizedReading)
        let dictionary = loadSystemDictionary()
        let baseCandidates = dictionary[normalizedReading] ?? []

        guard let requiredSources = mode.requiredSystemSources else {
            return mergedSystemCandidates(
                primary: baseCandidates,
                supplemental: supplementalCandidates
            )
        }

        let sourceMap = loadSystemCandidateSources()[normalizedReading] ?? [:]

        guard !sourceMap.isEmpty else {
            return mergedSystemCandidates(
                primary: baseCandidates,
                supplemental: supplementalCandidates
            )
        }

        let filteredPrimaryCandidates = baseCandidates.filter { candidate in
            // かな識別(表層==読み)は常に残す(sqlite 側と同条件。2854)
            if candidate == normalizedReading {
                return true
            }

            guard let candidateSources = sourceMap[candidate],
                !candidateSources.isEmpty else {
                // Keep fallback candidates even when no source metadata exists.
                return true
            }

            return !requiredSources.isDisjoint(with: candidateSources)
        }

        return mergedSystemCandidates(
            primary: filteredPrimaryCandidates,
            supplemental: supplementalCandidates
        )
    }

    // inflection_classes(活用クラス表)自体を持っているか。読み単位の有無ではない点が
    // systemInflectionMetadata との違いで、「表はあるのにこの読みには行が無い」=用言ではない、
    // という判断に使う(クラス推論の暴発防止)。
    var hasSystemInflectionMetadataTable: Bool {
        if let sqliteIndex = sqliteIndexIfAvailable() {
            return sqliteIndex.hasInflectionMetadata
        }
        return !loadInflectionDictionary().isEmpty
    }

    // 辞書(Sudachi)の品詞・活用クラス誤りの否認(2639)。既存 は suru(サ変可能)が
    // 付くが 既存する は規範的でなく、既存しちゃう 等の派生ゴミの源になる(ユーザ指摘)。
    // 源泉は references/grammaire.plist(バンドル直読み・同期不要)。phrase=表層/
    // shortcut=読み で、語自体は候補に残し活用クラスだけ否認する
    nonisolated(unsafe) private static var cachedInflectionClassDeniedSurfaces: [String: Set<String>]?
    private static let inflectionClassDeniedLock = NSLock()

    static func inflectionClassDeniedSurfacesByReading() -> [String: Set<String>] {
        inflectionClassDeniedLock.lock()
        defer { inflectionClassDeniedLock.unlock() }
        if let cached = cachedInflectionClassDeniedSurfaces {
            return cached
        }
        var denied: [String: Set<String>] = [:]
        let bundle = Bundle(for: KanaKanjiStore.self)
        if let url = bundle.url(forResource: "grammaire", withExtension: "plist"),
            let data = try? Data(contentsOf: url),
            let entries = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
            ) as? [[String: String]] {
            for entry in entries {
                guard let phrase = entry["phrase"], let shortcut = entry["shortcut"],
                    !phrase.isEmpty, !shortcut.isEmpty else { continue }
                denied[shortcut, default: []].insert(phrase)
            }
        }
        cachedInflectionClassDeniedSurfaces = denied
        return denied
    }

    func systemInflectionMetadata(for reading: String) -> (classMap: [String: String], hasMetadata: Bool) {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

        guard !normalizedReading.isEmpty else {
            return ([:], false)
        }

        var classMap: [String: String]
        if let sqliteIndex = sqliteIndexIfAvailable() {
            classMap = sqliteIndex.inflectionClassMap(for: normalizedReading)
        } else {
            classMap = loadInflectionDictionary()[normalizedReading] ?? [:]
        }
        if let denied = Self.inflectionClassDeniedSurfacesByReading()[normalizedReading] {
            classMap = classMap.filter { !denied.contains($0.key) }
        }
        return (classMap, !classMap.isEmpty)
    }

    // 連文節の辞書形述語判定(短spanレア読み床の免除)。読み単位のインデックス付きクエリ+
    // キャッシュで引く。以前の「length(reading)<=2 の一括ロード」はインデックスが効かず
    // inflection_classes 全行スキャンになり、キーボード起動ごと(=アプリ切替ごと)の
    // 初回変換を遅くしていた。呼び出し側の形状ゲート(かな終止形尾+漢字)でクエリ回数
    // 自体も span あたり高々1回に抑えている。
    func isShortReadingDictionaryFormPredicate(reading: String, candidate: String) -> Bool {
        inflectionClassMapCached(reading: reading)[candidate] != nil
    }

    // その表層が形容詞(い形容詞)の辞書形として登録されているか(連文節の 化(か)+形容詞 の接続判定。3691)
    func isDictionaryFormIAdjective(reading: String, candidate: String) -> Bool {
        inflectionClassMapCached(reading: reading)[candidate] == "adjective-i"  // InflectionClass.adjectiveI の rawValue
    }

    // その読みが動詞・形容詞(サ変名詞を除く活用の分類)として登録されているか。かなのままの語(いる)が述語かを見る(3615)
    func hasPredicateInflectionClass(reading: String) -> Bool {
        inflectionClassMapCached(reading: reading).values.contains { $0 != "suru" }  // InflectionClass.suru(変換層の定義。ストアからは見えない)
    }

    private func inflectionClassMapCached(reading: String) -> [String: String] {
        if let cached = withCacheLock({ cachedInflectionClassMapsByReading[reading] }) {
            return cached
        }
        let classMap: [String: String]
        if let sqliteIndex = sqliteIndexIfAvailable() {
            classMap = sqliteIndex.inflectionClassMap(for: reading)
        } else {
            classMap = loadInflectionDictionary()[reading] ?? [:]
        }
        withCacheLock { cachedInflectionClassMapsByReading.set(classMap, for: reading, limit: Self.readingMapCacheLimit) }
        return classMap
    }

    // その読みが五段動詞として登録されているか(inflection_classes の consonantStem-*)。
    // 可能動詞の並べ替え(のみほせる→のみほす)を、基底が本物の五段動詞のときだけに絞るために使う(2868)。
    // おさむ のように動詞として登録が無い読み(人名の 修/収/治)を基底と誤認すると、
    // おさめる の並びが人名の辞書順で塗り替えられる。
    func hasConsonantStemVerbClass(reading: String) -> Bool {
        if let cached = withCacheLock({ cachedInflectionClassMapsByReading[reading] }) {
            return cached.values.contains { $0.hasPrefix("godan") }
        }
        let classMap: [String: String]
        if let sqliteIndex = sqliteIndexIfAvailable() {
            classMap = sqliteIndex.inflectionClassMap(for: reading)
        } else {
            classMap = loadInflectionDictionary()[reading] ?? [:]
        }
        withCacheLock { cachedInflectionClassMapsByReading.set(classMap, for: reading, limit: Self.readingMapCacheLimit) }
        return classMap.values.contains { $0.hasPrefix("godan") }
    }

    // サ変名詞(動作名詞。長押し/タップ/操作/削除 = inflection_classes の suru)かどうか。
    // 連文節で「動作名詞+で」(手段の定型)を、助詞を呑んだ外来語1語(長押しデコード)より
    // 優先するために使う(2859)。上と同じ読み単位キャッシュに相乗りする。
    // 同じ読みにサ変名詞の候補があるか(しんせい: 申請=suru、神聖=無し。3707)
    func hasSuruNounCandidate(reading: String) -> Bool {
        if let cached = withCacheLock({ cachedInflectionClassMapsByReading[reading] }) {
            return cached.values.contains("suru")
        }
        _ = isSuruNoun(reading: reading, candidate: "")
        return withCacheLock({ cachedInflectionClassMapsByReading[reading] })?.values.contains("suru") ?? false
    }

    func isSuruNoun(reading: String, candidate: String) -> Bool {
        if let cached = withCacheLock({ cachedInflectionClassMapsByReading[reading] }) {
            return cached[candidate] == "suru"
        }
        let classMap: [String: String]
        if let sqliteIndex = sqliteIndexIfAvailable() {
            classMap = sqliteIndex.inflectionClassMap(for: reading)
        } else {
            classMap = loadInflectionDictionary()[reading] ?? [:]
        }
        withCacheLock { cachedInflectionClassMapsByReading.set(classMap, for: reading, limit: Self.readingMapCacheLimit) }
        return classMap[candidate] == "suru"
    }

    // この読みに辞書(inflection_classes)のサ変名詞が 1 つでも在るか。pos 無しの curated 名詞(香信=椎茸)を
    // サ変と推論するかの門番に使う(3067)
    func hasSuruNoun(reading: String) -> Bool {
        if let cached = withCacheLock({ cachedInflectionClassMapsByReading[reading] }) {
            return cached.values.contains("suru")
        }
        let classMap: [String: String]
        if let sqliteIndex = sqliteIndexIfAvailable() {
            classMap = sqliteIndex.inflectionClassMap(for: reading)
        } else {
            classMap = loadInflectionDictionary()[reading] ?? [:]
        }
        withCacheLock { cachedInflectionClassMapsByReading.set(classMap, for: reading, limit: Self.readingMapCacheLimit) }
        return classMap.values.contains("suru")
    }

    // 連文節用: 辞書形の読み(〜する)に suru クラスで登録された表層の語幹(〜する を外したもの)。
    // misc.plist の pos 付き登録(有する/瓶詰めする)は名詞単体(有/瓶詰め)がノードとして
    // 立たないことがあり、連用中止形(有し)を名詞ノードから作れない。辞書形側から直接引く(2879)
    func suruVerbStems(dictionaryFormReading: String) -> [String] {
        guard dictionaryFormReading.hasSuffix("する") else {
            return []
        }
        let classMap: [String: String]
        if let cached = withCacheLock({ cachedInflectionClassMapsByReading[dictionaryFormReading] }) {
            classMap = cached
        } else if let sqliteIndex = sqliteIndexIfAvailable() {
            classMap = sqliteIndex.inflectionClassMap(for: dictionaryFormReading)
            withCacheLock { cachedInflectionClassMapsByReading.set(classMap, for: dictionaryFormReading, limit: Self.readingMapCacheLimit) }
        } else {
            classMap = loadInflectionDictionary()[dictionaryFormReading] ?? [:]
            withCacheLock { cachedInflectionClassMapsByReading.set(classMap, for: dictionaryFormReading, limit: Self.readingMapCacheLimit) }
        }
        return classMap.compactMap { surface, inflectionClass -> String? in
            guard inflectionClass == "suru", surface.hasSuffix("する"),
                surface != dictionaryFormReading else {
                return nil
            }
            return String(surface.dropLast(2))
        }.sorted()
    }

    // 連文節用: 読みに対する人名候補(表層→姓/名)。sqlite の person_names 表(Sudachi の 名詞,固有名詞,人名)。
    // 表が無い旧 DB やテスト用の JSON 経路では空(2845)
    func personNameKinds(for reading: String) -> [String: String] {
        if let cached = withCacheLock({ cachedPersonNameKindsByReading[reading] }) {
            return cached
        }
        let kinds = sqliteIndexIfAvailable()?.personNameKindMap(for: reading) ?? [:]
        withCacheLock { cachedPersonNameKindsByReading.set(kinds, for: reading, limit: Self.readingMapCacheLimit) }
        return kinds
    }

    // 読みに対する地名区分(表層→国/一般。Sudachi の 名詞,固有名詞,地名 由来。3633)。表が無い辞書では空
    func placeNameKinds(for reading: String) -> [String: String] {
        if let cached = withCacheLock({ cachedPlaceNameKindsByReading[reading] }) {
            return cached
        }
        let kinds = sqliteIndexIfAvailable()?.placeNameKindMap(for: reading) ?? [:]
        withCacheLock { cachedPlaceNameKindsByReading.set(kinds, for: reading, limit: Self.readingMapCacheLimit) }
        return kinds
    }

    // 案A(連文節ビタビ)用: 読みに対する語コスト(Sudachi由来, 小さいほど高頻度)。
    // sqlite の dictionary_entries.cost 由来(3303 までは word_costs 表)。無ければ空(= 呼び出し側で既定コストにフォールバック)。
    func wordCosts(for reading: String) -> [String: Int] {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)
        guard !normalizedReading.isEmpty,
            let sqliteIndex = sqliteIndexIfAvailable() else {
            return [:]
        }
        if let cached = withCacheLock({ cachedWordCostsByReading[normalizedReading] }) {
            return cached
        }
        let costMap = sqliteIndex.wordCostMap(for: normalizedReading)
        withCacheLock {
            cachedWordCostsByReading.set(costMap, for: normalizedReading, limit: activeWordCostsCacheLimit)
        }
        return costMap
    }

    // 連文節 DP(案1: 自前単語 n-gram LM)が利用可能か。
    public var hasWordLMMetadata: Bool {
        sqliteIndexIfAvailable()?.hasWordLMMetadata ?? false
    }

    // 連文節 DP 用: 表層集合の unigram コストをまとめて取得(点引きキャッシュ経由)。
    func wordLMUnigramCosts(for surfaces: [String]) -> [String: Int] {
        guard let sqliteIndex = sqliteIndexIfAvailable() else {
            return [:]
        }
        // 結果辞書と未取得リストの容量を先に取る(3201)。挿入で育つと 2KB 超の rehash が
        // 毎打鍵に数回走り、長寿命キャッシュの隣に穴を作る
        var result: [String: Int] = [:]
        result.reserveCapacity(surfaces.count)
        var uncached: [String] = []
        uncached.reserveCapacity(surfaces.count)
        withCacheLock {
            for surface in surfaces {
                if let cached = cachedWordLMUnigram[Self.lmCacheKey(surface)] {
                    if cached != Self.wordLMMissingSentinel {
                        result[surface] = cached
                    }
                } else {
                    uncached.append(surface)
                }
            }
        }
        guard !uncached.isEmpty else {
            return result
        }
        let fetched = sqliteIndex.wordLMUnigramCosts(for: uncached)
        withCacheLock {
            let limit = activeWordLMCacheLimit
            for surface in uncached {
                if let cost = fetched[surface] {
                    cachedWordLMUnigram.set(cost, for: Self.lmCacheKey(surface), limit: limit)
                    result[surface] = cost
                } else {
                    cachedWordLMUnigram.set(Self.wordLMMissingSentinel, for: Self.lmCacheKey(surface), limit: limit)
                }
            }
        }
        return result
    }

    // 読み跨ぎ借用遮断用: 表層集合の全読み最安 word_cost をまとめて取得(点引きキャッシュ経由)。
    // 旧形式 DB(表なし)では常に空=機能オフ。
    func candidateMinWordCosts(for candidates: [String]) -> [String: Int] {
        guard let sqliteIndex = sqliteIndexIfAvailable(),
            sqliteIndex.hasCandidateMinWordCostMetadata else {
            return [:]
        }
        var result: [String: Int] = [:]
        result.reserveCapacity(candidates.count)
        var uncached: [String] = []
        uncached.reserveCapacity(candidates.count)
        withCacheLock {
            for candidate in candidates {
                if let cached = cachedCandidateMinWordCosts[candidate] {
                    if cached != Self.wordLMMissingSentinel {
                        result[candidate] = cached
                    }
                } else {
                    uncached.append(candidate)
                }
            }
        }
        guard !uncached.isEmpty else {
            return result
        }
        let fetched = sqliteIndex.candidateMinWordCosts(for: uncached)
        withCacheLock {
            if cachedCandidateMinWordCosts.count + uncached.count > activeWordLMCacheLimit {
                cachedCandidateMinWordCosts.removeAll(keepingCapacity: true)
            }
            for candidate in uncached {
                if let cost = fetched[candidate] {
                    cachedCandidateMinWordCosts[candidate] = cost
                    result[candidate] = cost
                } else {
                    cachedCandidateMinWordCosts[candidate] = Self.wordLMMissingSentinel
                }
            }
        }
        return result
    }

    // 連文節 DP 用: (prev, cur) 対の bigram コストをまとめて取得(キー "prev\tcur"、点引きキャッシュ経由)。
    // 1 対だけ(遷移コスト内の その場引き用)。配列・辞書・鍵文字列を作らない(3096)
    func wordLMBigramCost(prev: String, cur: String) -> Int? {
        guard let sqliteIndex = sqliteIndexIfAvailable() else {
            return nil
        }
        #if DEBUG
        Self.diagnosticsLMBigramRequested += 1
        #endif
        let hashedKey = Self.lmCacheKey(prev, cur)
        if let cached = withCacheLock({ cachedWordLMBigram[hashedKey] }) {
            return cached == Self.wordLMMissingSentinel ? nil : cached
        }
        #if DEBUG
        Self.diagnosticsLMBigramFetched += 1
        #endif
        let fetched = sqliteIndex.wordLMBigramCost(prev: prev, cur: cur)
        withCacheLock {
            cachedWordLMBigram.set(fetched ?? Self.wordLMMissingSentinel, for: hashedKey, limit: activeWordLMCacheLimit)
        }
        return fetched
    }

    // 入力と同じ並びで返す(鍵文字列を作らない版。連文節の一括引き用。3096)
    func wordLMBigramCostsAligned(for pairs: [(String, String)]) -> [Int?] {
        var result = [Int?](repeating: nil, count: pairs.count)
        guard let sqliteIndex = sqliteIndexIfAvailable() else {
            return result
        }
        #if DEBUG
        Self.diagnosticsLMBigramRequested += pairs.count
        #endif
        // append の成長列(4→8→16…)で中くらいの確保が毎打鍵に散るのを避ける(3201)
        var uncachedIndices: [Int] = []
        uncachedIndices.reserveCapacity(pairs.count)
        withCacheLock {
            for (index, pair) in pairs.enumerated() {
                if let cached = cachedWordLMBigram[Self.lmCacheKey(pair.0, pair.1)] {
                    if cached != Self.wordLMMissingSentinel {
                        result[index] = cached
                    }
                } else {
                    uncachedIndices.append(index)
                }
            }
        }
        guard !uncachedIndices.isEmpty else {
            return result
        }
        #if DEBUG
        Self.diagnosticsLMBigramFetched += uncachedIndices.count
        #endif
        var uncachedPairs: [(String, String)] = []
        uncachedPairs.reserveCapacity(uncachedIndices.count)
        for index in uncachedIndices {
            uncachedPairs.append(pairs[index])
        }
        let fetched = sqliteIndex.wordLMBigramCostsAligned(for: uncachedPairs)
        withCacheLock {
            let limit = activeWordLMCacheLimit
            for (position, index) in uncachedIndices.enumerated() {
                let hashedKey = Self.lmCacheKey(pairs[index].0, pairs[index].1)
                if let cost = fetched[position] {
                    cachedWordLMBigram.set(cost, for: hashedKey, limit: limit)
                    result[index] = cost
                } else {
                    cachedWordLMBigram.set(Self.wordLMMissingSentinel, for: hashedKey, limit: limit)
                }
            }
        }
        return result
    }

    func wordLMBigramCosts(for pairs: [(String, String)]) -> [String: Int] {
        guard let sqliteIndex = sqliteIndexIfAvailable() else {
            return [:]
        }
        #if DEBUG
        Self.diagnosticsLMBigramRequested += pairs.count
        #endif
        var result: [String: Int] = [:]
        var uncached: [(String, String)] = []
        withCacheLock {
            for (prev, cur) in pairs {
                if let cached = cachedWordLMBigram[Self.lmCacheKey(prev, cur)] {
                    if cached != Self.wordLMMissingSentinel {
                        result[prev + "\t" + cur] = cached
                    }
                } else {
                    uncached.append((prev, cur))
                }
            }
        }
        guard !uncached.isEmpty else {
            return result
        }
        #if DEBUG
        Self.diagnosticsLMBigramFetched += uncached.count
        #endif
        let fetched = sqliteIndex.wordLMBigramCosts(for: uncached)
        withCacheLock {
            let limit = activeWordLMCacheLimit
            for (prev, cur) in uncached {
                let key = prev + "\t" + cur
                let hashedKey = Self.lmCacheKey(prev, cur)
                if let cost = fetched[key] {
                    cachedWordLMBigram.set(cost, for: hashedKey, limit: limit)
                    result[key] = cost
                } else {
                    cachedWordLMBigram.set(Self.wordLMMissingSentinel, for: hashedKey, limit: limit)
                }
            }
        }
        return result
    }

    func systemCandidates(
        for reading: String,
        taggedWith sourceTag: String
    ) -> (candidates: Set<String>, hasMetadata: Bool) {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

        guard !normalizedReading.isEmpty else {
            return ([], false)
        }

        var candidates = Set<String>()
        let sqliteIndex = sqliteIndexIfAvailable()
        let hasSQLiteSourceMetadata = sqliteIndex?.hasSourceMetadata == true

        if let sqliteIndex,
            sqliteIndex.hasSourceMetadata {
            candidates.formUnion(
                sqliteIndex.candidates(
                    withExactSource: sourceTag,
                    for: normalizedReading
                )
            )
        }

        let sourceMapByCandidate: [String: Set<String>]

        if hasSQLiteSourceMetadata {
            sourceMapByCandidate = [:]
        } else {
            sourceMapByCandidate = loadSystemCandidateSources()[normalizedReading] ?? [:]
        }

        for (candidate, sources) in sourceMapByCandidate where sources.contains(sourceTag) {
            candidates.insert(candidate)
        }

        var hasMetadata = !sourceMapByCandidate.isEmpty
            || (sqliteIndex?.hasSourceMetadata == true)

        if sourceTag == KanaKanjiCandidateSourceTag.adjectiveGaru,
            let seedCandidates = KanaKanjiSemanticSeed.adjectiveGaruCandidatesByReading[normalizedReading],
            !seedCandidates.isEmpty {
            candidates.formUnion(seedCandidates)
            hasMetadata = true
        }

        return (candidates, hasMetadata)
    }

    func loadSystemDictionary() -> [String: [String]] {
        if let cached = withCacheLock({ cachedSystemDictionary }) {
            return cached
        }

        guard let data = sharedOrBundledDictionaryData(
            filename: KanaKanjiStorageKeys.systemDictionaryFilename
        ),
                let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return [:]
        }

        guard !decoded.isEmpty else {
            // Do not pin an empty placeholder; allow retry after dictionary install.
            return [:]
        }

        // The generated Sudachi index is already normalized to hiragana readings.
        withCacheLock { cachedSystemDictionary = decoded }
        return decoded
    }

    func loadSupplementalSystemDictionary() -> SupplementalVocabCompactStore {
        if let cached = withCacheLock({ cachedSupplementalSystemDictionary }) {
            return cached
        }

        // ビルド時に畳んだ版(3030)があればそれを読む。JSON を [String: [String]](16,226 読み)へ
        // 復元してから畳む従来経路は、その一瞬の辞書が malloc アリーナを +8MB 広げて返さなかった
        // (実機の区間計測: 「直接候補: 補助語彙の読み込み alloc 28→36」)。畳んだ版なら配列 4 本を
        // 作るだけで済む。旧環境向けに JSON 経路は残す
        // mmap で開く(3031): Data(contentsOf:) で読むと heap にコピーが乗り、配列 4 本の復元でも
        // 約 1.5MB を確保して malloc アリーナを 4MB 広げていた。mappedIfSafe なら読み取り専用の
        // ファイルページとして OS が管理し、heap にも phys_footprint にも乗らない
        if let compactURL = sharedOrBundledDictionaryURL(
            filename: KanaKanjiStorageKeys.supplementalSystemDictionaryCompactFilename
        ),
            let compactData = try? Data(contentsOf: compactURL, options: .mappedIfSafe),
            compactData.count <= Self.dictionaryDataMaxByteCount,
            let compact = SupplementalVocabCompactStore(serialized: compactData) {
            withCacheLock { cachedSupplementalSystemDictionary = compact }
            #if DEBUG
            recordSupplementalDictionaryDiagnostics(readingCount: compact.readingCount)
            #endif
            return compact
        }

        guard let data = sharedOrBundledDictionaryData(
            filename: KanaKanjiStorageKeys.supplementalSystemDictionaryFilename
        ),
            let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            // 失敗もキャッシュする。以前は「後からのデプロイを拾うため」毎回リトライしていたが、
            // candidates() 毎回の呼び出し(2497)でファイル探索+デコード試行が変換ごとに走り、
            // テストスイートを数十秒遅くしていた(実機でも無駄)。後からのデプロイは
            // 設定変更世代カウンタ→clearSharedDataCaches 経由でこのキャッシュも破棄して拾う(2515)
            withCacheLock { cachedSupplementalSystemDictionary = SupplementalVocabCompactStore.empty }
            #if DEBUG
            recordSupplementalDictionaryDiagnostics(readingCount: 0)
            #endif
            return .empty
        }

        // [String: [String]] のまま常駐させると約6.8MB食う(実測: 初回変換の used +6.8MB の主因、
        // 高水位台帳 2615)。使い道は読み単位の点引きと一度きりの全走査だけなので、
        // UTF8ブロブ+オフセット表へ詰め直して常駐を約1/7にする。decode結果は使い捨て。
        let packed = SupplementalVocabCompactStore(dictionary: normalizeDictionary(decoded))
        withCacheLock { cachedSupplementalSystemDictionary = packed }
        #if DEBUG
        recordSupplementalDictionaryDiagnostics(readingCount: packed.readingCount)
        #endif
        return packed
    }

    #if DEBUG
    /// 同梱の補助語彙をどこから読めたかを共有の設定へ書く(実機での確認用。打った文字は入らない。4267)。
    /// devicectl で共有の設定を取り出して keyboardDiagnosticsSupplementalVocabSource を読む
    private func recordSupplementalDictionaryDiagnostics(readingCount: Int) {
        let filename = KanaKanjiStorageKeys.supplementalSystemDictionaryCompactFilename
        let bundle = Self.resourceBundleOverride ?? Bundle(for: KanaKanjiStore.self)
        let foundByLookup = bundle.url(forResource: filename, withExtension: nil) != nil
        let foundByPath = bundle.resourceURL.map { fileManager.fileExists(atPath: $0.appendingPathComponent(filename).path) } ?? false
        let foundInShared = (Self.sharedContainerURLOverride ?? fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID))
            .map { fileManager.fileExists(atPath: $0.appendingPathComponent(filename).path) } ?? false
        defaults?.set(
            "束の検索=\(foundByLookup) 束の置き場=\(foundByPath) 共有=\(foundInShared) 読みの数=\(readingCount) 束=\(bundle.bundleURL.lastPathComponent)",
            forKey: "keyboardDiagnosticsSupplementalVocabSource"
        )
    }
    #endif

    func loadSystemCandidateSources() -> [String: [String: Set<String>]] {
        if let cached = withCacheLock({ cachedSystemCandidateSources }) {
            return cached
        }

        guard let data = sharedOrBundledDictionaryData(
            filename: KanaKanjiStorageKeys.systemCandidateSourcesFilename
        ),
                let decoded = try? JSONDecoder().decode([String: [String: [String]]].self, from: data) else {
            return [:]
        }

        var normalized: [String: [String: Set<String>]] = [:]

        for (reading, candidateMap) in decoded {
            var sourceMap: [String: Set<String>] = [:]

            for (candidate, rawSources) in candidateMap {
                var sources: Set<String> = []

                for source in rawSources {
                    if source == KanaKanjiCandidateSourceTag.normalized
                        || source == KanaKanjiCandidateSourceTag.surface
                        || source == KanaKanjiCandidateSourceTag.adjectiveGaru {
                        sources.insert(source)
                    }
                }

                if !sources.isEmpty {
                    sourceMap[candidate] = sources
                }
            }

            if !sourceMap.isEmpty {
                normalized[reading] = sourceMap
            }
        }

        guard !normalized.isEmpty else {
            // Do not cache empty source metadata from placeholder resources.
            return [:]
        }

        withCacheLock { cachedSystemCandidateSources = normalized }
        return normalized
    }

    func loadInflectionDictionary() -> [String: [String: String]] {
        if let cached = withCacheLock({ cachedInflectionDictionary }) {
            return cached
        }

        guard let data = sharedOrBundledDictionaryData(
            filename: KanaKanjiStorageKeys.inflectionDictionaryFilename
        ) else {
            return [:]
        }

        if let decodedMap = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            var normalizedMap: [String: [String: String]] = [:]

            for (reading, candidateMap) in decodedMap {
                let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

                guard !normalizedReading.isEmpty else {
                    continue
                }

                var filteredMap: [String: String] = [:]

                for (candidate, inflectionClass) in candidateMap {
                    let trimmedCandidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedInflectionClass = inflectionClass.trimmingCharacters(in: .whitespacesAndNewlines)

                    guard !trimmedCandidate.isEmpty,
                        !trimmedInflectionClass.isEmpty else {
                        continue
                    }

                    filteredMap[trimmedCandidate] = trimmedInflectionClass
                }

                if !filteredMap.isEmpty {
                    normalizedMap[normalizedReading] = filteredMap
                }
            }

            guard !normalizedMap.isEmpty else {
                return [:]
            }

            withCacheLock { cachedInflectionDictionary = normalizedMap }
            return normalizedMap
        }

        guard let decoded = try? JSONDecoder().decode([String: [KanaKanjiInflectionEntry]].self, from: data) else {
            return [:]
        }

        var inflectionMap: [String: [String: String]] = [:]

        for (reading, entries) in decoded {
            var candidateClassMap: [String: String] = inflectionMap[reading] ?? [:]

            for entry in entries {
                let candidate = entry.candidate.trimmingCharacters(in: .whitespacesAndNewlines)

                guard !candidate.isEmpty,
                        !entry.inflectionClass.isEmpty else {
                    continue
                }

                candidateClassMap[candidate] = entry.inflectionClass
            }

            if !candidateClassMap.isEmpty {
                inflectionMap[reading] = candidateClassMap
            }
        }

        guard !inflectionMap.isEmpty else {
            return [:]
        }

        withCacheLock { cachedInflectionDictionary = inflectionMap }
        return inflectionMap
    }

    // 以下 2 つの集計は診断ログ(DEBUG)とテストにしか使わないので DEBUG だけで組み立てる(3313)
    #if DEBUG
    // メモリ内訳census用: 常駐辞書構造の概算バイト数(文字実体のみ、下限値)を1行で返す。
    // ベースライン固定費(キャッシュ空でも残る mallocUsed 約35MB)の正体特定に使う(2570)。
    // 読み込み済みの構造だけ集計する(census がロードを誘発しないよう nil はスキップ)。
    public func diagnosticsStructureBytesSummary() -> String {
        func dictBytes(_ dict: [String: [String]]?) -> Int {
            guard let dict else { return -1 }
            var total = 0
            for (key, values) in dict {
                total += key.utf8.count + 32
                for value in values {
                    total += value.utf8.count + 32
                }
                total += 16
            }
            return total
        }
        // 活用辞書([String: [String: String]])はコピーせずその場で集計する
        // (警告時に22k件の一時辞書を作らないため)
        func inflectionBytes(_ dict: [String: [String: String]]?) -> Int {
            guard let dict else { return -1 }
            var total = 0
            for (key, inner) in dict {
                total += key.utf8.count + 32
                for (surface, className) in inner {
                    total += surface.utf8.count + className.utf8.count + 64
                }
                total += 16
            }
            return total
        }
        func kb(_ bytes: Int) -> String {
            bytes < 0 ? "-" : String(bytes / 1024)
        }
        return withCacheLock {
            "structKB: suppl=\(kb(cachedSupplementalSystemDictionary?.estimatedBytes ?? -1))"
                + " sysDict=\(kb(dictBytes(cachedSystemDictionary)))"
                + " initialUser=\(kb(dictBytes(cachedInitialAjoutVocabulary)))"
                + " user=\(kb(dictBytes(cachedAjoutVocabulary)))"
                + " learned=\(kb(dictBytes(cachedLearnedDictionary)))"
                + " infl=\(kb(inflectionBytes(cachedInflectionDictionary)))"
        }
    }

    // メモリ内訳census用: 主要キャッシュの件数を1行で返す(メモリ警告時の診断ログ向け)。
    // footprint 高止まりの正体切り分け(自前キャッシュ vs malloc外の常駐)に使う。
    func diagnosticsCacheCountsSummary() -> String {
        withCacheLock {
            "sysDict=\(cachedSystemDictionary?.count ?? -1)"
                + " suppl=\(cachedSupplementalSystemDictionary?.readingCount ?? -1)"
                + " latin=\(cachedLatinSupplementalIndex?.entryCount ?? -1)"
                + " latinIdx=\(cachedGenericLatinLexiconIndexByLanguage.count)"
                + " lmUni=\(cachedWordLMUnigram.count)"
                + " lmBi=\(cachedWordLMBigram.count)"
                + " wc=\(cachedWordCostsByReading.count)"
                + " infl=\(cachedInflectionDictionary?.count ?? -1)"
                + " inflMap=\(cachedInflectionClassMapsByReading.count)"
                + " personMap=\(cachedPersonNameKindsByReading.count)"
        }
    }
    #endif

    // JSON フォールバック辞書のキャッシュのみ破棄する。sqlite インデックスは保持する。
    // sqlite は mmap 未使用(PRAGMA mmap_size 未設定)で 400MB は常駐せず、close しても
    // 解放されるのはごく小さいページキャッシュのみ。一方 close すると hasWordLMMetadata が
    // false になり連文節が丸ごと停止して劣化変換(しゃしん→者芯 等)になるため、
    // メモリ対策では sqlite を落とさない。
    public func clearSystemDictionaryJSONCaches() {
        withCacheLock {
            cachedSystemDictionary = nil
            cachedSupplementalSystemDictionary = nil
            cachedLatinSupplementalIndex = nil
            cachedGenericLatinLexiconIndexByLanguage = [:]
            cachedKanjiRadicalIndex = nil
            cachedKanjiReadingIndex = nil
            cachedSystemCandidateSources = nil
            cachedInflectionDictionary = nil
            cachedInflectionClassMapsByReading.removeAll(keepingCapacity: false)
            cachedPersonNameKindsByReading.removeAll(keepingCapacity: false)
            cachedWordLMUnigram = TwoGenerationLMCache()
            cachedWordLMBigram = TwoGenerationLMCache()
            cachedWordCostsByReading = TwoGenerationCache()
        }
    }

    // メモリ警告が続くときの縮小モード: LM/word_costs キャッシュを破棄した上で上限を
    // 下げ、再成長を抑える(sqlite クローズと違い変換品質は維持される)。
    public func enterConstrainedMemoryCacheMode() {
        withCacheLock {
            isConstrainedMemoryCacheMode = true
            cachedWordLMUnigram.removeAll(keepingCapacity: false)
            cachedWordLMBigram.removeAll(keepingCapacity: false)
            cachedCandidateMinWordCosts.removeAll(keepingCapacity: false)
            cachedWordCostsByReading.removeAll(keepingCapacity: false)
        }
    }

    // 新しい表示セッションで縮小モードを解除する(圧迫エピソードは表示単位で区切る)。
    public func exitConstrainedMemoryCacheMode() {
        withCacheLock { isConstrainedMemoryCacheMode = false }
    }

    // 学習リセット専用: プロセス内の学習キャッシュを「書き出さずに」捨てる(2968)。
    // 通常の clearSharedDataCaches は捨てる前に書き出すため、コンテナ app が共有領域の
    // 学習を消しても、拡張が持っていたリセット前の学習が書き戻ってリセットが取り消される。
    // dirty フラグも落とし、デバウンス中の書き出し予約も取り消す。
    func discardLearningCachesWithoutPersist() {
        withCacheLock {
            learningPersistWorkItem?.cancel()
            learningPersistWorkItem = nil
            learningPersistDirtyLearned = false
            learningPersistDirtyScores = false
            learningPersistDirtyChosen = false
            cachedLearnedDictionary = nil
            cachedChosenSurfaces = nil
            cachedLearningScores = nil
            cachedLearningScoresByReading = nil
            // リセットで消えた学習を、前回読めた値として復活させない(4037)
            lastGoodSharedData[KanaKanjiStorageKeys.learnedDictionary] = nil
            lastGoodSharedData[KanaKanjiStorageKeys.learningScores] = nil
            lastGoodSharedData[ChosenSurfacesRecord.storageKey] = nil
        }
    }

    func clearSharedDataCaches() {
        // 未保存の学習をキャッシュ破棄前に書き出す(デバウンス中のデータを失わない)。
        // 学習リセット経由のときは呼び出し側が先に discardLearningCachesWithoutPersist を
        // 呼んでいるので、ここで書き戻るものは無い(2968)
        flushPendingLearningPersists()
        // 出荷時の追加語彙は、端末で消された語が変わったときだけ作り直す(misc の JSON の読み直しを避ける。4232)
        let removedShippedWords = shippedWordsRemovedByUser()
        withCacheLock {
            if removedShippedWords != removedShippedWordsInCache {
                cachedInitialAjoutVocabulary = nil
                cachedCuratedLongReadingLengths = nil
            }
            cachedAjoutVocabulary = nil
            cachedLearnedDictionary = nil
            cachedChosenSurfaces = nil
            cachedSuppressedCandidatesByReading = nil
            cachedSuppressedCandidatesByReadingForDeinflection = nil
            cachedLearningScores = nil
            cachedLearningScoresByReading = nil
            cachedShortcutVocabulary = nil
            // 補助語彙は失敗(未デプロイ)もキャッシュするため、後からのデプロイはここで拾う
            cachedSupplementalSystemDictionary = nil
        }
    }

    func ajoutVocabulary() -> [String: [String]] {
        if let cached = withCacheLock({ cachedAjoutVocabulary }) {
            return cached
        }

        let read = readSharedStringArrayDictionary(forKey: KanaKanjiStorageKeys.ajoutVocabulary, label: "追加語彙")
        guard let decoded = read.value else {
            // 失敗(前回の値も無い)は空をキャッシュせず、次の変換で読み直す(4037)
            if read.cacheable {
                withCacheLock { cachedAjoutVocabulary = [:] }
            }
            return [:]
        }

        let normalized = normalizeDictionary(decoded)
        withCacheLock { cachedAjoutVocabulary = normalized }
        return normalized
    }

    /// 読み全体に対して、使う人が自分で選んだ表記(先頭でない候補を選んだ記録を新しい順に、その後ろに自分で登録した語)。4259
    /// 並びを決める表(文の頭の並び、書き換え、表示の並びなど)や設定より先に置くために使う。優先順位は RULES.md
    func chosenSurfaces(for reading: String) -> [String] {
        let learned = learnedDictionary()[reading] ?? []
        let chosen = learned.isEmpty ? [] : (chosenSurfacesByReading()[reading] ?? []).filter { learned.contains($0) }
        let registered = userRegisteredAjoutVocabulary()[reading] ?? []
        return chosen + registered.filter { !chosen.contains($0) }
    }

    private func userRegisteredAjoutVocabulary() -> [String: [String]] {
        if let cached = withCacheLock({ cachedUserRegisteredAjoutVocabulary }) {
            return cached
        }
        // 登録の記録にあっても、追加語彙から消した語は使わない(userRegisteredAjoutEntries と同じ)
        let vocabulary = ajoutVocabulary()
        let read = readSharedStringArrayDictionary(forKey: KanaKanjiStorageKeys.userRegisteredAjoutVocabulary, label: "登録の記録")
        var registered: [String: [String]] = [:]
        for (reading, surfaces) in normalizeDictionary(read.value ?? [:]) {
            let kept = surfaces.filter { vocabulary[reading]?.contains($0) == true }
            if !kept.isEmpty {
                registered[reading] = kept
            }
        }
        if read.value != nil || read.cacheable {
            withCacheLock { cachedUserRegisteredAjoutVocabulary = registered }
        }
        return registered
    }

    // 連文節の 1 区間の上限(12 字)を超える追加語彙(初期+手動)の読みの長さ(3505)。ラティスは上限内の長さしか
    // 走査しないので、超える長さは追加語彙に限って別に引く(9 件、13〜15 字。アーリオ・オリオ・エ・ペペロンチーノ 等)
    func curatedLongReadingLengths() -> Set<Int> {
        if let cached = withCacheLock({ cachedCuratedLongReadingLengths }) {
            return cached
        }
        let cap = KanaKanjiConverter.multiClauseMaxSegmentReadingCount
        var lengths = Set<Int>()
        for key in initialAjoutVocabulary().keys where key.count > cap {
            lengths.insert(key.count)
        }
        for key in ajoutVocabulary().keys where key.count > cap {
            lengths.insert(key.count)
        }
        // 補助語彙(vin 等。12 字を超える読みが約 1,200 語)も同じ(3696)。バーディッシュ・ロートゴルト(13 字)が
        // 1 ノードに立たず、バーディッシュ+ロート+ゴル+と+は になっていた(learningBOX 検査 3684 の [直す])
        lengths.formUnion(loadSupplementalSystemDictionary().readingLengths(longerThan: cap))
        withCacheLock { cachedCuratedLongReadingLengths = lengths }
        return lengths
    }

    func learnedDictionary() -> [String: [String]] {
        if let cached = withCacheLock({ cachedLearnedDictionary }) {
            return cached
        }

        let read = readSharedStringArrayDictionary(forKey: KanaKanjiStorageKeys.learnedDictionary, label: "学習語彙")
        guard let decoded = read.value else {
            // 失敗(前回の値も無い)は空をキャッシュしない。空のまま学習すると、その 1 語だけの表を書き戻して
            // それまでの学習語彙が消える(4037)。キャッシュが無い間の学習は書き戻さない(cachedLearnedDictionary が nil)
            if read.cacheable {
                withCacheLock { cachedLearnedDictionary = [:] }
            }
            return [:]
        }

        let normalized = normalizeDictionary(decoded)
        // かな識別(候補==読み)は原則「変換」ではない。文丸ごとの誤学習(かな確定を学習して
        // いた時代の汚染)は読み込み時に除外し、連文節の最安素通りブロックを防ぐ。
        // ただし単語相当の短い読み(ちゃんと/そして 等。かな候補チップの明示タップで学習)は
        // 許可し、変換候補側にも出せるようにする。
        var cleaned: [String: [String]] = [:]
        cleaned.reserveCapacity(normalized.count)
        for (reading, candidates) in normalized {
            let allowsIdentity = reading.count <= Self.kanaIdentityLearnableMaxReadingCount
            let filtered = allowsIdentity ? candidates : candidates.filter { $0 != reading }
            if !filtered.isEmpty {
                cleaned[reading] = filtered
            }
        }
        withCacheLock { cachedLearnedDictionary = cleaned }
        return cleaned
    }

    private func shippedWordsRemovedByUser() -> [String: [String]] {
        guard let defaults else {
            return [:]
        }
        return SeededVocabularyMigration.entriesRemovedByUser(
            defaults: defaults, keys: SeededVocabularyMigration.initialAjoutVocabularyKeys)
    }

    func initialAjoutVocabulary() -> [String: [String]] {
        if let cached = withCacheLock({ cachedInitialAjoutVocabulary }) {
            return cached
        }

        // 追加語彙(sacoche=InitialAjout)と変換対策語(misc=InitialMisc)を統合してラティスの
        // curated 供給に使う。どちらも変換には効かせるが、コンテナアプリの「追加語彙」への
        // 初期表示は sacoche(InitialAjout)側のみ(App 側のマイグレーションが分離管理)。
        // sacoche の語をアプリの「追加語彙」で消したら、ここからも除く(残すと変換に出続けた。4232、ユーザ報告)
        let removedShippedWords = shippedWordsRemovedByUser()
        let shipped = shippedAjoutVocabularyOverride
            ?? bundledDictionary(resourceName: KanaKanjiStorageKeys.initialAjoutVocabularyResourceName)
        var combined = SeededVocabularyMigration.excluding(
            removedShippedWords, from: SeededVocabularyMigration.normalizedEntries(shipped))
        for (reading, candidates) in bundledDictionary(resourceName: KanaKanjiStorageKeys.initialMiscDictionaryResourceName) {
            combined[reading, default: []].append(contentsOf: candidates)
        }
        if let override = initialAjoutVocabularyOverride {
            combined = override
        }

        let normalized = normalizeDictionary(combined)
        withCacheLock {
            cachedInitialAjoutVocabulary = normalized
            removedShippedWordsInCache = removedShippedWords
        }
        return normalized
    }

    public func shortcutVocabulary() -> [String] {
        if let cached = withCacheLock({ cachedShortcutVocabulary }) {
            return cached
        }
        let resolved = resolveShortcutVocabulary()
        withCacheLock { cachedShortcutVocabulary = resolved }
        return resolved
    }

    // makeRenderConfiguration が打鍵ごとに呼ぶため、JSON デコードは初回のみにする
    // (設定変更時は clearSharedDataCaches で破棄)。
    // 保存された一覧の順がそのまま表示順(3243)。以前は 初期一覧 + 保存分 で初期一覧を常に先頭にしていたが、
    // 並べ替えと「確定した絵文字を先頭へ」を保存順で表すため、保存があるときは保存順だけを使う。
    // 初期一覧はコンテナーアプリの初回移行で保存の末尾へ足される(migrateInitialShortcutVocabularyIfNeeded)
    private func resolveShortcutVocabulary() -> [String] {
        let userCandidates = decodedStringArray(forKey: KanaKanjiStorageKeys.shortcutVocabulary) ?? []

        if !userCandidates.isEmpty {
            return uniqueShortcutCandidates(from: userCandidates)
        }

        return initialShortcutVocabulary()
    }

    // 絵文字/顔文字パネルで確定した文字列をショートカット語彙の先頭へ(3243)。既に在れば先頭へ移す。
    // 保存が無い/空(コンテナーアプリ未起動、全削除)ときは表示と同じく初期一覧を土台にする。上限はアプリ側の登録と同じ 128
    static let shortcutVocabularyMaxCount = 128

    public func prependShortcutCandidate(_ candidate: String) {
        // 前後の空白も含めてそのまま保存する(3261。「 > 」が「>」になっていた)。空白だけのものは捨てる
        guard !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let defaults else {
            return
        }
        var current = decodedStringArray(forKey: KanaKanjiStorageKeys.shortcutVocabulary) ?? []
        if current.isEmpty {
            current = initialShortcutVocabulary()
        }
        current.removeAll { $0 == candidate }
        current.insert(candidate, at: 0)
        if current.count > Self.shortcutVocabularyMaxCount {
            current = Array(current.prefix(Self.shortcutVocabularyMaxCount))
        }
        guard let encoded = try? JSONEncoder().encode(current) else {
            return
        }
        defaults.set(encoded, forKey: KanaKanjiStorageKeys.shortcutVocabulary)
        withCacheLock { cachedShortcutVocabulary = nil }
    }

    /// 追加語彙に 1 語足し、自分で登録した語の記録にも入れる(カタカナのチップのタップ。4127)。
    /// 形式はアプリの追加語彙の画面と同じ(読み→表記の一覧の JSON)。すでにあれば何もしない。足したら true
    @discardableResult
    public func addUserRegisteredAjoutEntry(reading: String, surface: String) -> Bool {
        guard !reading.isEmpty, !surface.isEmpty, let defaults else {
            return false
        }
        var vocabulary = SeededVocabularyMigration.loadEntries(defaults: defaults, key: KanaKanjiStorageKeys.ajoutVocabulary)
        guard vocabulary[reading]?.contains(surface) != true else {
            return false
        }
        vocabulary[reading, default: []].append(surface)
        var registered = SeededVocabularyMigration.loadEntries(
            defaults: defaults, key: KanaKanjiStorageKeys.userRegisteredAjoutVocabulary)
        if registered[reading]?.contains(surface) != true {
            registered[reading, default: []].append(surface)
        }
        guard let encodedVocabulary = try? JSONEncoder().encode(vocabulary),
            let encodedRegistered = try? JSONEncoder().encode(registered) else {
            return false
        }
        defaults.set(encodedVocabulary, forKey: KanaKanjiStorageKeys.ajoutVocabulary)
        defaults.set(encodedRegistered, forKey: KanaKanjiStorageKeys.userRegisteredAjoutVocabulary)
        withCacheLock { cachedAjoutVocabulary = nil }
        return true
    }

    /// 自分で登録した語(addUserRegisteredAjoutEntry の記録のうち、今も追加語彙にあるもの)。読みの順
    public func userRegisteredAjoutEntries() -> [(reading: String, surface: String)] {
        guard let defaults else {
            return []
        }
        let vocabulary = SeededVocabularyMigration.loadEntries(defaults: defaults, key: KanaKanjiStorageKeys.ajoutVocabulary)
        let registered = SeededVocabularyMigration.loadEntries(
            defaults: defaults, key: KanaKanjiStorageKeys.userRegisteredAjoutVocabulary)
        return registered.keys.sorted().flatMap { reading in
            (registered[reading] ?? [])
                .filter { vocabulary[reading]?.contains($0) == true }
                .map { (reading: reading, surface: $0) }
        }
    }

    /// 自分で登録した語を、追加語彙と登録の記録から消す。出荷時の追加語彙にもある語は、記録だけ消して追加語彙には残す。
    /// 登録の記録に無い語は消さない。消したら true
    func removeUserRegisteredAjoutEntry(reading: String, surface: String) -> Bool {
        guard let defaults else {
            return false
        }
        func removing(_ entries: [String: [String]]) -> [String: [String]] {
            var entries = entries
            let kept = (entries[reading] ?? []).filter { $0 != surface }
            entries[reading] = kept.isEmpty ? nil : kept
            return entries
        }
        let registeredKey = KanaKanjiStorageKeys.userRegisteredAjoutVocabulary
        let registered = SeededVocabularyMigration.loadEntries(defaults: defaults, key: registeredKey)
        guard registered[reading]?.contains(surface) == true else {
            return false
        }
        let seeded = SeededVocabularyMigration.loadEntries(
            defaults: defaults, key: SeededVocabularyMigration.initialAjoutVocabularyKeys.appliedSeed)
        if seeded[reading]?.contains(surface) != true {
            let vocabularyKey = KanaKanjiStorageKeys.ajoutVocabulary
            let vocabulary = SeededVocabularyMigration.loadEntries(defaults: defaults, key: vocabularyKey)
            SeededVocabularyMigration.saveEntries(removing(vocabulary), defaults: defaults, key: vocabularyKey)
        }
        SeededVocabularyMigration.saveEntries(removing(registered), defaults: defaults, key: registeredKey)
        withCacheLock { cachedAjoutVocabulary = nil }
        return true
    }

    /// iOS のユーザ辞書で読みが ☻ の単語をショートカット語彙の先頭へ足す(3244)。
    /// すでにある単語は元の位置のまま(先頭へ動かさない)。足した件数を返す。
    @discardableResult
    public func prependNewShortcutCandidates(_ candidates: [String]) -> Int {
        guard let defaults else {
            return 0
        }
        var current = decodedStringArray(forKey: KanaKanjiStorageKeys.shortcutVocabulary) ?? []
        if current.isEmpty {
            current = initialShortcutVocabulary()
        }
        let existing = Set(current)
        let additions = uniqueShortcutCandidates(from: candidates).filter { !existing.contains($0) }
        guard !additions.isEmpty else {
            return 0
        }
        current = additions + current
        if current.count > Self.shortcutVocabularyMaxCount {
            current = Array(current.prefix(Self.shortcutVocabularyMaxCount))
        }
        guard let encoded = try? JSONEncoder().encode(current) else {
            return 0
        }
        defaults.set(encoded, forKey: KanaKanjiStorageKeys.shortcutVocabulary)
        let imported = decodedStringArray(forKey: KanaKanjiStorageKeys.userDictionaryShortcutImportedCandidates) ?? []
        let importedSet = Set(imported)
        let recorded = imported + additions.filter { !importedSet.contains($0) }
        if let encodedRecord = try? JSONEncoder().encode(recorded) {
            defaults.set(encodedRecord, forKey: KanaKanjiStorageKeys.userDictionaryShortcutImportedCandidates)
        }
        withCacheLock { cachedShortcutVocabulary = nil }
        return additions.count
    }

    /// iOS のユーザ辞書から取り込んだ ☻ 語のうち、まだ一覧に残っているものを外して記録を消す。
    /// 「iOS のユーザ辞書の単語」を「使わない」にしたときに呼ぶ(記録が空なら何もしない)。外した件数を返す
    @discardableResult
    public func removeImportedUserDictionaryShortcutCandidates() -> Int {
        guard let defaults,
            let imported = decodedStringArray(forKey: KanaKanjiStorageKeys.userDictionaryShortcutImportedCandidates) else {
            return 0
        }
        defaults.removeObject(forKey: KanaKanjiStorageKeys.userDictionaryShortcutImportedCandidates)
        let importedSet = Set(imported)
        guard !importedSet.isEmpty,
            let current = decodedStringArray(forKey: KanaKanjiStorageKeys.shortcutVocabulary) else {
            return 0
        }
        let kept = current.filter { !importedSet.contains($0) }
        guard kept.count != current.count,
            let encoded = try? JSONEncoder().encode(kept) else {
            return 0
        }
        defaults.set(encoded, forKey: KanaKanjiStorageKeys.shortcutVocabulary)
        withCacheLock { cachedShortcutVocabulary = nil }
        return current.count - kept.count
    }

    /// レキシコン(iOS のユーザ辞書)の項目から、読みが ☻ の単語だけを取り出す(3244)。
    static let userDictionaryShortcutReading = "☻"

    public static func shortcutCandidatesFromUserDictionaryEntries(
        _ entries: [(userInput: String, candidate: String)]
    ) -> [String] {
        entries.compactMap { entry in
            let reading = entry.userInput.trimmingCharacters(in: .whitespacesAndNewlines)
            guard reading == userDictionaryShortcutReading else {
                return nil
            }
            // 候補の前後の空白は意味がある(「 > 」のような区切り記号)。削らずに保存する。空白だけのものは捨てる(3261)
            let candidate = entry.candidate
            return candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : candidate
        }
    }

    func initialShortcutVocabulary() -> [String] {
        if let cached = withCacheLock({ cachedInitialShortcutVocabulary }) {
            return cached
        }

        let bundle = Bundle(for: KanaKanjiStore.self)

        guard let initialDictionaryURL = bundle.url(
            forResource: KanaKanjiStorageKeys.initialShortcutVocabularyResourceName,
            withExtension: "json"
        ),
            let data = try? Data(contentsOf: initialDictionaryURL) else {
            withCacheLock { cachedInitialShortcutVocabulary = [] }
            return []
        }

        if let decodedArray = try? JSONDecoder().decode([String].self, from: data) {
            let normalized = uniqueShortcutCandidates(from: decodedArray)
            withCacheLock { cachedInitialShortcutVocabulary = normalized }
            return normalized
        }

        if let decodedDictionary = try? JSONDecoder().decode([String: [String]].self, from: data) {
            let candidates = decodedDictionary["☻"] ?? decodedDictionary
                .keys
                .sorted()
                .flatMap { decodedDictionary[$0] ?? [] }
            let normalized = uniqueShortcutCandidates(from: candidates)
            withCacheLock { cachedInitialShortcutVocabulary = normalized }
            return normalized
        }

        withCacheLock { cachedInitialShortcutVocabulary = [] }
        return []
    }

    // 同梱の JSON(読み→候補)を読む。無ければ空
    private func bundledDictionary(resourceName: String) -> [String: [String]] {
        guard let url = Bundle(for: KanaKanjiStore.self).url(forResource: resourceName, withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return [:]
        }
        return decoded
    }

    // suppr.plist 由来の抑制(バンドル同梱、UI非表示)。poubelle の UserDefaults 経路とは別に
    // キーボードが直接読む。実機/バンドル解決は追加語彙(initialAjoutVocabulary)と同じ仕組み。
    // 端末の版だけが同梱する抑制(Mac 版の suppr-mac.plist 由来)もここで足す
    private func bundledHiddenSuppressionDictionary() -> [String: [String]] {
        if let cached = withCacheLock({ cachedBundledHiddenSuppression }) {
            return cached
        }
        var decoded = bundledDictionary(resourceName: KanaKanjiStorageKeys.initialSuppressionHiddenResourceName)
        for (reading, candidates) in bundledDictionary(resourceName: KanaKanjiStorageKeys.platformSuppressionHiddenResourceName) {
            decoded[reading, default: []].append(contentsOf: candidates)
        }
        withCacheLock { cachedBundledHiddenSuppression = decoded }
        return decoded
    }

    // pos=名詞 の抑制(同梱 JSON + テスト/将来の UserDefaults 経路)。「この語だけ」を抑制し、活用の語幹とは見なさない(3700)
    private func hiddenNounSuppressionDictionary() -> [String: [String]] {
        if let cached = withCacheLock({ cachedBundledHiddenNounSuppression }) {
            return cached
        }
        var merged = bundledDictionary(resourceName: KanaKanjiStorageKeys.initialSuppressionHiddenNounResourceName)
        if let fromDefaults = decodedStringArrayDictionary(forKey: KanaKanjiStorageKeys.suppressionNounVocabulary) {
            for (reading, candidates) in fromDefaults {
                merged[reading, default: []].append(contentsOf: candidates)
            }
        }
        withCacheLock { cachedBundledHiddenNounSuppression = merged }
        return merged
    }

    // 設定で決まる抑制を入れ替える(X.7。4073)。抑制語彙と合わせて効くので、活用形(美味しかった/出来ない)や文の中にも同じに効く。
    // 変わったときだけ、合成した抑制の集合を作り直させる。戻り値: 変わったか
    @discardableResult
    func setSettingDrivenSuppression(_ suppression: [String: [String]]) -> Bool {
        withCacheLock {
            guard settingDrivenSuppression != suppression else {
                return false
            }
            settingDrivenSuppression = suppression
            cachedSuppressedCandidatesByReading = nil
            cachedSuppressedCandidatesByReadingForDeinflection = nil
            return true
        }
    }

    // 活用の逆引き(deinflectionSuppressionProbes)に渡す抑制集合。名詞だけの抑制(一る/味そ 等)を除く。
    // 一る(いちる)を含めると 一(いち)の活用形と見なされて 一 まで消える(3699 で発覚)
    func suppressedCandidatesByReadingForDeinflection() -> [String: Set<String>] {
        if let cached = withCacheLock({ cachedSuppressedCandidatesByReadingForDeinflection }) {
            return cached
        }
        var result = suppressedCandidatesByReading()
        for (reading, candidates) in hiddenNounSuppressionDictionary() {
            let normalizedReading = KanaTextNormalizer.normalizedReading(reading)
            guard var set = result[normalizedReading] else { continue }
            for candidate in candidates {
                set.remove(candidate.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if set.isEmpty { result.removeValue(forKey: normalizedReading) } else { result[normalizedReading] = set }
        }
        withCacheLock { cachedSuppressedCandidatesByReadingForDeinflection = result }
        return result
    }

    public func suppressedCandidatesByReading() -> [String: Set<String>] {
        if let cached = withCacheLock({ cachedSuppressedCandidatesByReading }) {
            return cached
        }

        // UserDefaults(poubelle=アプリ移行分+アプリUIでの手動抑制)と、バンドル直読みの
        // hidden(suppr.plist 由来=変換対策で非表示)を統合する。変換時は両者を対等に抑制。
        // 共有設定に値が無い(アプリをまだ一度も開いていない/読み取りに失敗した)ときは、同梱の poubelle 初期値で
        // 代わりに抑制する。値があればユーザーの編集(抑制を外した語)を優先する(3300)。なおフルアクセスがオフでも
        // 共有設定の読み取りは効く(書き込みだけ不可。シミュレーター実測 2026-09-24)ので、オフ自体はこの経路に入らない
        let read = readSharedStringArrayDictionary(forKey: KanaKanjiStorageKeys.suppressionVocabulary, label: "抑制語彙")
        var decodedDictionary = read.value
            ?? bundledDictionary(resourceName: KanaKanjiStorageKeys.initialSuppressionResourceName)
        for (reading, candidates) in bundledHiddenSuppressionDictionary() {
            decodedDictionary[reading, default: []].append(contentsOf: candidates)
        }
        for (reading, candidates) in hiddenNounSuppressionDictionary() {
            decodedDictionary[reading, default: []].append(contentsOf: candidates)
        }
        // 設定で決まる抑制(X.7 の活用する語。4073)
        for (reading, candidates) in withCacheLock({ settingDrivenSuppression }) {
            decodedDictionary[reading, default: []].append(contentsOf: candidates)
        }
        // 辞書の「の込み」読み(みなもとの=源、たちばなの=橘 …)。ちょうどその読みのときだけ末尾に再供給する(3678)
        for (reading, candidates) in GenitiveReadingTable.suppressed {
            decodedDictionary[reading, default: []].append(contentsOf: candidates)
        }

        guard !decodedDictionary.isEmpty else {
            if read.cacheable {
                withCacheLock { cachedSuppressedCandidatesByReading = [:] }
            }
            return [:]
        }

        var result: [String: Set<String>] = [:]

        for (reading, candidates) in decodedDictionary {
            let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

            guard !normalizedReading.isEmpty else {
                continue
            }

            var filteredCandidates = result[normalizedReading] ?? []

            for candidate in candidates {
                let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)

                guard !trimmed.isEmpty else {
                    continue
                }

                filteredCandidates.insert(trimmed)
            }

            if !filteredCandidates.isEmpty {
                result[normalizedReading] = filteredCandidates
            }
        }

        // 失敗(前回の値も無い)のときは同梱の初期値で抑制したまま、キャッシュせず次で読み直す(4037)
        if read.cacheable {
            withCacheLock { cachedSuppressedCandidatesByReading = result }
        }
        return result
    }

    private func decodedStringArray(forKey key: String) -> [String]? {
        guard let defaults else {
            return nil
        }

        if let arrayData = defaults.data(forKey: key),
            let decoded = try? JSONDecoder().decode([String].self, from: arrayData) {
            return decoded
        }

        if let rawArray = defaults.array(forKey: key) {
            return rawArray.compactMap { $0 as? String }
        }

        return nil
    }

    // 共有設定の読み取り(4037)。読めた生のデータは前回の値として残し、読み取りに失敗したらそれで補う。
    // 失敗は 3 種類: 共有設定を開けない/データが壊れている/前は読めたのに値が無い。どれも sharedReadFailureLogHandler へ
    // 1 行残す(同じ語彙は 60 秒に 1 回まで)。前は読めていない「値が無い」は、まだ作っていないだけなので失敗としない。
    // value が nil で cacheable が false のときは本当の失敗で前回の値も無い。呼び出し側は空をキャッシュせず次に読み直す
    func readSharedJSON<T: Decodable>(
        _ type: T.Type,
        forKey key: String,
        label: String,
        legacy: (UserDefaults) -> T? = { _ in nil }
    ) -> (value: T?, cacheable: Bool) {
        guard let defaults else {
            return sharedReadFallback(type, forKey: key, label: label, reason: "共有設定を開けない")
        }
        if let data = defaults.data(forKey: key) {
            if let decoded = try? JSONDecoder().decode(T.self, from: data) {
                withCacheLock { lastGoodSharedData[key] = data }
                return (decoded, true)
            }
            return sharedReadFallback(type, forKey: key, label: label, reason: "データが壊れている(\(data.count) バイト)")
        }
        if let legacyValue = legacy(defaults) {
            return (legacyValue, true)
        }
        guard withCacheLock({ lastGoodSharedData[key] }) != nil else {
            return (nil, true)
        }
        return sharedReadFallback(type, forKey: key, label: label, reason: "前は読めたのに値が無い")
    }

    private func sharedReadFallback<T: Decodable>(
        _ type: T.Type,
        forKey key: String,
        label: String,
        reason: String
    ) -> (value: T?, cacheable: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        let (lastGood, shouldLog): (Data?, Bool) = withCacheLock {
            let shouldLog = now - (lastSharedReadFailureLogAt[key] ?? 0) >= 60
            if shouldLog {
                lastSharedReadFailureLogAt[key] = now
            }
            return (lastGoodSharedData[key], shouldLog)
        }
        let recovered = lastGood.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        if shouldLog {
            Self.sharedReadFailureLogHandler?(
                "共有設定の読み取りに失敗 \(label) 理由=\(reason) "
                    + (recovered != nil ? "前回読めた値(\(lastGood?.count ?? 0) バイト)で補った" : "前回の値が無く、次の変換で読み直す")
            )
        }
        return recovered.map { ($0, true) } ?? (nil, false)
    }

    func readSharedStringArrayDictionary(forKey key: String, label: String) -> (value: [String: [String]]?, cacheable: Bool) {
        readSharedJSON([String: [String]].self, forKey: key, label: label) { defaults in
            guard let rawDictionary = defaults.dictionary(forKey: key) else {
                return nil
            }
            var decoded: [String: [String]] = [:]
            for (reading, rawCandidates) in rawDictionary {
                if let candidates = rawCandidates as? [String] {
                    decoded[reading] = candidates
                } else if let candidates = rawCandidates as? [Any] {
                    decoded[reading] = candidates.compactMap { $0 as? String }
                }
            }
            return decoded
        }
    }

    func decodedStringArrayDictionary(forKey key: String) -> [String: [String]]? {
        guard let defaults else {
            return nil
        }

        if let dictionaryData = defaults.data(forKey: key),
            let decoded = try? JSONDecoder().decode([String: [String]].self, from: dictionaryData) {
            return decoded
        }

        guard let rawDictionary = defaults.dictionary(forKey: key) else {
            return nil
        }

        var decoded: [String: [String]] = [:]

        for (reading, rawCandidates) in rawDictionary {
            if let candidates = rawCandidates as? [String] {
                decoded[reading] = candidates
            } else if let candidates = rawCandidates as? [Any] {
                decoded[reading] = candidates.compactMap { $0 as? String }
            }
        }

        return decoded
    }

    func normalizeDictionary(_ dictionary: [String: [String]]) -> [String: [String]] {
        var normalized: [String: [String]] = [:]

        for (reading, candidates) in dictionary {
            let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

            guard !normalizedReading.isEmpty else {
                continue
            }

            let mergedCandidates = (normalized[normalizedReading] ?? []) + candidates
            normalized[normalizedReading] = uniqueCandidates(from: mergedCandidates)
        }

        return normalized
    }

    private func uniqueCandidates(from candidates: [String]) -> [String] {
        candidates.uniquedTrimmedCandidates()
    }

    private func uniqueShortcutCandidates(from candidates: [String]) -> [String] {
        candidates.uniquedTrimmedCandidates(keepingOriginalText: true)
    }

    private func mergedSystemCandidates(primary: [String], supplemental: [String]) -> [String] {
        guard !supplemental.isEmpty else {
            return primary
        }

        return uniqueCandidates(from: primary + supplemental)
    }

}

