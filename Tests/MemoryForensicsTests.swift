import XCTest
@testable import EcrituConversion

// ★時限デバッグ装置(2611)の検証。KeyboardMemoryForensics.swift を剥がすときは
// このファイルも一緒に削除する(grep MEMFORENSICS)。
// libmalloc の introspection / task_vm_info / sqlite3_memory_used は macOS 共通なので
// Mac 上で仕掛けの健全性(クラッシュしない・意味のある数字が出る)を確認できる。
final class MemoryForensicsTests: XCTestCase {
    func testSummaryLineProducesFields() {
        let line = MemoryForensics.summaryLine()
        XCTAssertTrue(line.contains("sqliteMB="), "line=\(line)")
        XCTAssertTrue(line.contains("fp="), "line=\(line)")
        XCTAssertTrue(line.contains("internal="), "line=\(line)")
    }

    func testVMRegionSummaryProducesTags() {
        let line = MemoryForensics.vmRegionSummaryByTag()
        print("FORENSICS \(line)")
        XCTAssertTrue(line.hasPrefix("vmTags["), "line=\(line)")
        XCTAssertTrue(line.contains("malloc"), "line=\(line)")
    }

    func testWatermarkLedgerEmitsOnGrowth() {
        var captured: [String] = []
        MemoryForensics.logSink = { captured.append($0) }
        defer { MemoryForensics.logSink = nil }

        // 先に走ったテストの高水位が 4MB より上にあると 1 行も出ない(全テストの通しで 4230 に失敗)ので、消してから始める
        MemoryForensics.resetAllocHighWaterForTesting()
        MemoryForensics.noteOperation("テスト基準")
        // 4MB を保持したまま高水位を押し上げる
        let ballast = [UInt8](repeating: 0x5A, count: 4 * 1_048_576)
        withExtendedLifetime(ballast) {
            MemoryForensics.noteOperation("テスト成長")
        }
        XCTAssertFalse(captured.isEmpty, "captured=\(captured)")
        // 高水位行のほか、alloc≥48MB では概況行(summaryLine)も出る(2626)
        XCTAssertTrue(captured.allSatisfy { $0.contains("MEMFORENSICS") }, "captured=\(captured)")
        let watermarkLines = captured.filter { $0.contains("MEMFORENSICS高水位") }
        XCTAssertTrue(watermarkLines.last?.contains("op=テスト") ?? false, "captured=\(captured)")
    }

    // footprint 高水位台帳(A4、3507): 50MB 以上で生涯最大を 1MB 以上更新したときだけ、高水位行と帰属行が出ること。
    // 値は注入する(実際の fp に依存しない)。他テストと静的状態を共有するので、桁違いに大きい値で進める
    func testFootprintHighWaterEmitsOnlyOnNewPeak() {
        var captured: [String] = []
        // 4002: 流れない置き場(peakSink)にも同じ 2 行を渡す
        var peaks: [[String]] = []
        MemoryForensics.logSink = { captured.append($0) }
        MemoryForensics.peakSink = { peaks.append($0) }
        defer {
            MemoryForensics.logSink = nil
            MemoryForensics.peakSink = nil
        }

        XCTAssertTrue(MemoryForensics.noteFootprintHighWater("テスト1", footprintMB: 10_000))
        XCTAssertEqual(captured.count, 2, "高水位行+帰属行: \(captured)")
        XCTAssertEqual(peaks, [captured], "\(peaks)")
        XCTAssertTrue(captured[0].contains("MEMFORENSICS高水位(fp)") && captured[0].contains("op=テスト1"), "\(captured)")
        XCTAssertTrue(captured[1].hasPrefix("MEMFORENSICS帰属@高水位(fp)"), "\(captured)")
        // 1MB 未満の更新と、下がった値は刻まない
        XCTAssertFalse(MemoryForensics.noteFootprintHighWater("テスト2", footprintMB: 10_000.5))
        XCTAssertFalse(MemoryForensics.noteFootprintHighWater("テスト3", footprintMB: 9_000))
        XCTAssertEqual(captured.count, 2, "\(captured)")
        // 1MB 以上の更新で再び刻む
        XCTAssertTrue(MemoryForensics.noteFootprintHighWater("テスト4", footprintMB: 10_001))
        XCTAssertEqual(captured.count, 4, "\(captured)")
        XCTAssertTrue(captured[2].contains("10000.0→10001.0") && captured[2].contains("op=テスト4"), "\(captured)")
    }

    // スパイク窓: 前後差分の行が出ること(minDeltaMB を負にして必ずログさせる)
    func testSpikeWindowEmitsDeltaLine() {
        var captured: [String] = []
        MemoryForensics.logSink = { captured.append($0) }
        defer { MemoryForensics.logSink = nil }

        let expectation = expectation(description: "spike window fired")
        MemoryForensics.noteSpikeWindow("テスト窓", delaySeconds: 0.1, minDeltaMB: -1_000)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { expectation.fulfill() }
        wait(for: [expectation], timeout: 3.0)

        let spikeLines = captured.filter { $0.contains("MEMFORENSICSスパイク") }
        XCTAssertEqual(spikeLines.count, 1, "captured=\(captured)")
        let line = spikeLines[0]
        XCTAssertTrue(line.contains("op=テスト窓"), line)
        XCTAssertTrue(line.contains("used=") && line.contains("alloc=") && line.contains("fp="), line)
        XCTAssertTrue(line.contains("→"), line)
    }

    // 静的カタログの実測フットプリント(みぐるみ化の標的決め。2648)。
    // 各 static の初回タッチで materialize される malloc used の増分を測る。
    func testDiagnosticStaticCatalogFootprint() throws {
        guard ProcessInfo.processInfo.environment["CATALOG_PROBE"] != nil else {
            throw XCTSkip("CATALOG_PROBE=1 のときだけ実行")
        }
        func usedMB() -> Double {
            var s = malloc_statistics_t()
            malloc_zone_statistics(nil, &s)
            return Double(s.size_in_use) / 1_048_576
        }
        var last = usedMB()
        func step(_ name: String, _ body: () -> Int) {
            let count = body()
            let now = usedMB()
            print(String(format: "CATALOG %@ +%.2fMB (count=%d)", name, now - last, count))
            last = now
        }
        step("kaomoji.entries") { KaomojiCatalog.entries.count }
        step("kaomoji.byCategory") { KaomojiCatalog.importedEntriesByCategory.count }
        step("kaomoji.byReading") { KaomojiCatalog.importedEntriesByReading.count }
        step("kaomoji.categoryOrder+headings") {
            KaomojiCatalog.importedCategoryOrder.count + KaomojiCatalog.readingIndexHeadings.count
        }
        step("emoji.sections") {
            AppleEmojiCatalog.people.count + AppleEmojiCatalog.nature.count
                + AppleEmojiCatalog.foodAndDrink.count + AppleEmojiCatalog.activity.count
                + AppleEmojiCatalog.travelAndPlaces.count + AppleEmojiCatalog.objects.count
                + AppleEmojiCatalog.symbols.count
        }
        step("emoji.flags") {
            AppleEmojiCatalog.flags.count + AppleEmojiCatalog.flagOfficialNames.count
                + AppleEmojiCatalog.flagNonCountryNames.count
        }
        step("seedDictionary") { KanaKanjiSeedDictionary.seed.count + KanaKanjiSeedDictionary.exactReadingOnlySeed.count }
        step("kaomojiEntriesByReading(全読み)") { KaomojiCatalog.importedEntriesByReading.values.reduce(0) { $0 + $1.count } }
        step("inflectionRules") { KanaKanjiConverter.allInflectionRules.count }
        step("connectionMatrix?") { KanaKanjiConverter.allInflectionRules.reduce(0) { $0 + $1.readingSuffix.count } }
        // 活用ルールの文字列のうちヒープに置かれるもの(UTF-8 で 16 バイト以上)の本数と、中身の種類数
        var heapStrings = 0
        var heapBytes = 0
        var uniqueHeap = Set<String>()
        for rule in KanaKanjiConverter.allInflectionRules {
            for text in [rule.readingSuffix, rule.baseReadingSuffix, rule.outputCandidateSuffix] where text.utf8.count > 15 {
                heapStrings += 1
                heapBytes += text.utf8.count
                uniqueHeap.insert(text)
            }
        }
        print("CATALOG inflection heapStrings=\(heapStrings) heapBytes=\(heapBytes) unique=\(uniqueHeap.count) uniqueBytes=\(uniqueHeap.reduce(0) { $0 + $1.utf8.count })")
        KanjiRadicalCatalog.resourceDirectoryURLOverride = URL(
            fileURLWithPath: "\(ecrituRepositoryRoot)/references", isDirectory: true
        )
        defer { KanjiRadicalCatalog.resourceDirectoryURLOverride = nil }
        last = usedMB()
        step("radical.allForms") { KanjiRadicalCatalog.allForms.count }
        step("radical.formsByKanaName") { KanjiRadicalCatalog.formsByKanaName.count }
        print(String(format: "CATALOG total(touched)=%.2fMB", usedMB()))
    }

}

// 活用ルールの文字列は中身が同じなら 1 つの実体を共有する(4040)。品詞ごとの生成で同じ接尾辞を毎回連結して作るので、
// かな 6 字以上(UTF-8 で 16 バイト以上)の文字列が中身ごとに何度もヒープに作られていた(表の確保 0.83→0.76MB)
final class InflectionRuleStringSharingTests: XCTestCase {
    func testLongSuffixesShareOneStoragePerContent() {
        var addressByText: [String: UInt] = [:]
        var mismatches: [String] = []
        var checked = 0
        for rule in KanaKanjiConverter.allInflectionRules {
            for text in [rule.readingSuffix, rule.baseReadingSuffix, rule.outputCandidateSuffix] where text.utf8.count > 15 {
                guard let address = text.utf8.withContiguousStorageIfAvailable({ UInt(bitPattern: $0.baseAddress) }) else {
                    continue
                }
                checked += 1
                if let known = addressByText[text] {
                    if known != address, mismatches.count < 5 {
                        mismatches.append(text)
                    }
                } else {
                    addressByText[text] = address
                }
            }
        }
        XCTAssertGreaterThan(checked, 1000)
        XCTAssertEqual(mismatches, [], "同じ中身で別の実体: \(mismatches)")
    }
}
