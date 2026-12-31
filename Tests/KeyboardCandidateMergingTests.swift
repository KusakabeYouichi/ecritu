import XCTest
@testable import EcrituConversion
@testable import EcrituConversionBase

final class KeyboardCandidateMergingTests: XCTestCase {
    func testSupplementaryMergingKeepsConverterSlotsForTopCandidates() {
        let supplementary = (1...40).map { "補助候補\($0)" }
        let converter = ["カナダ", "金田", "叶田", "鐘田"] + (1...40).map { "変換候補\($0)" }

        let merged = SupplementaryCandidateMerger.mergeSupplementaryAndConverterCandidates(
            reading: "かなだ",
            supplementaryCandidates: supplementary,
            converterCandidates: converter,
            limit: 24
        )

        XCTAssertEqual(merged.count, 24)
        XCTAssertTrue(merged.contains("カナダ"), "merged=\(merged)")
    }

    func testSupplementaryMergingPrioritizesConverterBeforeSupplementary() {
        let supplementary = (1...20).map { "補助候補\($0)" }
        let converter = (1...20).map { "変換候補\($0)" }

        let merged = SupplementaryCandidateMerger.mergeSupplementaryAndConverterCandidates(
            reading: "かな",
            supplementaryCandidates: supplementary,
            converterCandidates: converter,
            limit: 24
        )

        // 短い読み(≤2文字)では変換候補を優先しつつ、補助候補(連絡先・ユーザー辞書 等)が
        // 完全に消えないよう一定スロットを確保する設計。limit=24では先頭18件が変換候補、
        // 残り6枠に補助候補を先頭4件+末尾2件のサンプリングで配置する。
        XCTAssertEqual(merged.count, 24)
        XCTAssertEqual(Array(merged.prefix(18)), Array(converter.prefix(18)))
        XCTAssertEqual(
            Array(merged.suffix(6)),
            ["補助候補1", "補助候補2", "補助候補3", "補助候補4", "補助候補19", "補助候補20"]
        )
    }

    func testSupplementaryMergingFallsBackWhenConverterIsSparse() {
        let supplementary = (1...20).map { "補助候補\($0)" }
        let converter = ["変換候補A", "変換候補B"]

        let merged = SupplementaryCandidateMerger.mergeSupplementaryAndConverterCandidates(
            reading: "かな",
            supplementaryCandidates: supplementary,
            converterCandidates: converter,
            limit: 12
        )

        XCTAssertEqual(merged.count, 12)
        XCTAssertTrue(merged.contains("変換候補A"), "merged=\(merged)")
        XCTAssertTrue(merged.contains("変換候補B"), "merged=\(merged)")
    }

    func testKatakanaSupplementaryForSameReadingIsKeptAndDedupedAgainstConverter() {
        // 連絡先・ユーザー辞書由来のカタカナ候補(ヤマダ)は後ろに回さず通常の補助候補として
        // 扱う。変換候補が漢字を優先(山田が先頭)しつつ、カタカナ候補も保持され、
        // 変換候補側と重複する場合は merge の重複排除で1件にまとまる。
        let merged = SupplementaryCandidateMerger.mergeSupplementaryAndConverterCandidates(
            reading: "やまだ",
            supplementaryCandidates: ["ヤマダ"],
            converterCandidates: ["山田", "ヤマダ"],
            limit: 8
        )

        XCTAssertEqual(merged.first, "山田", "merged=\(merged)")
        XCTAssertTrue(merged.contains("ヤマダ"), "merged=\(merged)")
        XCTAssertEqual(merged.filter { $0 == "ヤマダ" }.count, 1, "merged=\(merged)")
    }

    // 「出来る」系は「できる」系より必ず後ろ。かな版が存在する時だけ漢字版を直後へ回す。
    func testDekiKanjiIsDemotedBelowKanaCounterpart() {
        let ordered = SupplementaryCandidateMerger.demotingDekiKanjiBelowKana(
            ["入力出来ちゃう", "入力できちゃう", "にゅうりょくできちゃう"]
        )
        let kanaIndex = ordered.firstIndex(of: "入力できちゃう")!
        let kanjiIndex = ordered.firstIndex(of: "入力出来ちゃう")!
        XCTAssertLessThan(kanaIndex, kanjiIndex, "ordered=\(ordered)")
        // 漢字版はかな版の直後に置かれる。
        XCTAssertEqual(kanjiIndex, kanaIndex + 1, "ordered=\(ordered)")
    }

    // かな版が候補に無い場合は漢字版を動かさない(欠落・順序破壊なし)。
    func testDekiKanjiUntouchedWhenNoKanaCounterpart() {
        let input = ["入力出来ちゃう", "その他候補"]
        XCTAssertEqual(SupplementaryCandidateMerger.demotingDekiKanjiBelowKana(input), input)
    }

    // 「出来事」「出来上がる」等(出来の直後が活用頭ひらがなでない)は誤発火しない。
    func testDekiKanjiNounFormsAreNotDemoted() {
        let input = ["出来事", "できごと", "出来上がる", "できあがる"]
        XCTAssertEqual(SupplementaryCandidateMerger.demotingDekiKanjiBelowKana(input), input)
    }

    // 診断ログの連続テキストバッファ(2707): 上限超過分を先頭から落とし、旧 JSON 形式も読める
    func testDiagnosticsLogTextBufferRingAndCompatibility() {
        var buffer = Data()
        var count = 0
        for i in 1...5 {
            KeyboardViewController.appendDiagnosticsLogLine("line\(i)", to: &buffer, lineCount: &count, maxLineCount: 3)
        }
        XCTAssertEqual(count, 3)
        XCTAssertEqual(KeyboardViewController.diagnosticsLogLines(fromStoredData: buffer), ["line3", "line4", "line5"])
        let legacy = try! JSONEncoder().encode(["a", "b"])
        XCTAssertEqual(KeyboardViewController.diagnosticsLogLines(fromStoredData: legacy), ["a", "b"])
    }

    // 絵文字の窓(3632): seed の並び(にんじん/ニンジン/人参/人蔘)の直後に 🥕 を前出しする
    func testEmojiWindowFollowsSeedOrderForSeededReading() {
        let converter = ["にんじん", "ニンジン", "人参", "人蔘", "ニン人", "任人", "人人", "仁人", "忍仁", "任陣"]
        let merged = SupplementaryCandidateMerger.mergeSupplementaryAndConverterCandidates(
            reading: "にんじん",
            supplementaryCandidates: ["🥕"],
            converterCandidates: converter,
            emojiCandidates: ["🥕"],
            limit: 24
        )
        XCTAssertEqual(Array(merged.prefix(5)), ["にんじん", "ニンジン", "人参", "人蔘", "🥕"], "\(merged)")
        XCTAssertEqual(merged.filter { $0 == "🥕" }.count, 1)
    }

    func testEmojiWindowLeavesUnseededReadingAlone() {
        XCTAssertNil(SupplementaryCandidateMerger.emojiWindowIndex(forReading: "ぜったいにseedにないよみ"))
        let converter = (1...10).map { "変換候補\($0)" }
        let merged = SupplementaryCandidateMerger.mergeSupplementaryAndConverterCandidates(
            reading: "ぜったいにseedにないよみ",
            supplementaryCandidates: ["🙂"],
            converterCandidates: converter,
            emojiCandidates: ["🙂"],
            limit: 24
        )
        // seed の無い読みは従来どおり(エンジン候補の後ろ)
        XCTAssertEqual(merged.firstIndex(of: "🙂"), converter.count, "\(merged)")
    }

    func testContactWindowPromotesFirstContactToFourth() {
        let supplementary = ["紗綾鼓"] + (1...10).map { "補助候補\($0)" }
        let converter = (1...20).map { "変換候補\($0)" }

        let merged = SupplementaryCandidateMerger.mergeSupplementaryAndConverterCandidates(
            reading: "さやこ",
            supplementaryCandidates: supplementary,
            converterCandidates: converter,
            contactCandidates: ["紗綾鼓"],
            limit: 24
        )

        XCTAssertEqual(merged[3], "紗綾鼓", "merged=\(merged)")
        XCTAssertEqual(Array(merged.prefix(3)), ["変換候補1", "変換候補2", "変換候補3"])
    }

    func testContactWindowDoesNotDemoteAlreadyHighContact() {
        // 学習等で先頭に来ている場合は動かさない
        let converter = ["紗綾鼓", "変換候補1", "変換候補2"]

        let merged = SupplementaryCandidateMerger.mergeSupplementaryAndConverterCandidates(
            reading: "さやこ",
            supplementaryCandidates: ["紗綾鼓"],
            converterCandidates: converter,
            contactCandidates: ["紗綾鼓"],
            limit: 24
        )

        XCTAssertEqual(merged.first, "紗綾鼓", "merged=\(merged)")
        XCTAssertEqual(merged.filter { $0 == "紗綾鼓" }.count, 1)
    }

    func testContactWindowKeepsLimitAndSecondContactStays() {
        let supplementary = ["連絡先A", "連絡先B"] + (1...10).map { "補助候補\($0)" }
        let converter = (1...30).map { "変換候補\($0)" }

        let merged = SupplementaryCandidateMerger.mergeSupplementaryAndConverterCandidates(
            reading: "れんらく",
            supplementaryCandidates: supplementary,
            converterCandidates: converter,
            contactCandidates: ["連絡先A", "連絡先B"],
            limit: 12
        )

        XCTAssertEqual(merged.count, 12)
        XCTAssertEqual(merged[3], "連絡先A", "merged=\(merged)")
        // 2件目は窓に入れない(従来の補完位置に居るか、枠から溢れてもよい)
        XCTAssertNotEqual(merged[4], "連絡先B")
    }
}


extension KeyboardCandidateMergingTests {
    // 2810: ほんと の 本当 は表示の最後尾(絵文字より後ろ)。読みが違えば触らない
    func testPresentationTailSeedDemotesHontouAfterEmoji() {
        let input = ["ほんと", "本当", "ホント", "🤔", "本途"]
        XCTAssertEqual(
            SupplementaryCandidateMerger.demotingPresentationTailSeed(input, reading: "ほんと"),
            ["ほんと", "ホント", "🤔", "本途", "本当"]
        )
        XCTAssertEqual(SupplementaryCandidateMerger.demotingPresentationTailSeed(input, reading: "ほんとだ"), input)
    }

    // 3772: そう は表示だけ そう,添う,沿う,総 の順(無い表層は供給)。読みが違えば触らない
    func testPresentationOrderSeedPromotesSou() {
        let input = ["そう", "層", "総", "想", "沿う"]
        XCTAssertEqual(
            SupplementaryCandidateMerger.promotingPresentationOrderSeed(input, reading: "そう"),
            ["そう", "添う", "沿う", "総", "層", "想"]
        )
        XCTAssertEqual(SupplementaryCandidateMerger.promotingPresentationOrderSeed(input, reading: "そうだ"), input)
    }

    // 3602: 単独の読みの先頭そろえ(ユーザ指定)。らん→欄、みそに→味噌煮、しょうがく→少額、うるか→売るか、ぜひ/すげー→かな、ひがわ→樋川
    func testPresentationOrderSeedUserReport3602() {
        XCTAssertEqual(SupplementaryCandidateMerger.promotingPresentationOrderSeed(["蘭", "欄", "乱"], reading: "らん"), ["欄", "蘭", "乱"])
        XCTAssertEqual(SupplementaryCandidateMerger.promotingPresentationOrderSeed(["味噌に", "みそに", "味噌煮"], reading: "みそに"), ["味噌煮", "味噌に", "みそに"])
        XCTAssertEqual(SupplementaryCandidateMerger.promotingPresentationOrderSeed(["小学", "小額", "少額"], reading: "しょうがく").first, "少額")
        XCTAssertEqual(SupplementaryCandidateMerger.promotingPresentationOrderSeed(["うるか", "売るか"], reading: "うるか").first, "売るか")
        XCTAssertEqual(SupplementaryCandidateMerger.promotingPresentationOrderSeed(["是非", "ぜひ"], reading: "ぜひ"), ["ぜひ", "是非"])
        XCTAssertEqual(SupplementaryCandidateMerger.promotingPresentationOrderSeed(["スゲー", "すげー"], reading: "すげー"), ["すげー", "スゲー"])
        XCTAssertEqual(
            SupplementaryCandidateMerger.promotingPresentationOrderSeed(["ひがわ", "比川", "樋川", "比側"], reading: "ひがわ"),
            ["樋川", "比川", "比側", "ひがわ"]
        )
        // 3610: 元素名はカタカナが先(本来の漢字は残す)。4260: りん と読む 林 は単独の名詞に使わないので、かな・凛・鈴 より後ろ(ユーザ指摘)
        XCTAssertEqual(
            SupplementaryCandidateMerger.promotingPresentationOrderSeed(["燐", "林", "リン", "りん"], reading: "りん"),
            ["リン", "燐", "りん", "凛", "鈴", "林"]
        )
        XCTAssertEqual(SupplementaryCandidateMerger.promotingPresentationOrderSeed(["砒素", "檜曽", "ヒ素"], reading: "ひそ"), ["ヒ素", "砒素", "檜曽"])
        XCTAssertEqual(
            SupplementaryCandidateMerger.promotingPresentationOrderSeed(["放射", "硼砂", "ホウ砂", "報謝"], reading: "ほうしゃ"),
            ["放射", "ホウ砂", "硼砂", "報謝"]
        )
        // 3611: 炊かそう は 高価そう の後ろ
        XCTAssertEqual(
            SupplementaryCandidateMerger.promotingPresentationOrderSeed(["炊かそう", "高そう", "高価そう", "貴三"], reading: "たかそう"),
            ["高そう", "高価そう", "炊かそう", "貴三"]
        )
    }

    // 3602: 知能/智能 は書きかえの日常語の例外(本来の漢字を先に の設定でも 知能 が先)
    func testKanjiRewriteEverydayExceptionIncludesChinou() {
        XCTAssertEqual(KanjiRewritePreference.bothBeforeFirst.demotingEverydayPair(for: "知能"), .bothAfterFirst)
        XCTAssertEqual(KanjiRewritePreference.bothBeforeFirst.demotingEverydayPair(for: "知能", enabled: false), .bothBeforeFirst)
    }

    // 3632: 人参/人蔘(蔘→参 の代用)も日常語の例外(本来の漢字を先に の設定でも 人参 が先)
    func testKanjiRewriteEverydayExceptionIncludesNinjin() {
        XCTAssertEqual(KanjiRewritePreference.bothBeforeFirst.demotingEverydayPair(for: "人参"), .bothAfterFirst)
        XCTAssertEqual(KanjiRewritePreference.beforeOnly.demotingEverydayPair(for: "人蔘"), .bothAfterFirst)
        XCTAssertTrue(KanjiRewriteTable.pairs.contains { $0.before == "人蔘" && $0.after == "人参" && !$0.isLateStandardized })
    }

    // あさって 等の相対の日付語を実際の日付へ(カレンダーの日付書式に合わせる。3445)
    private func relativeDateTestNow() -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 10, day: 8, hour: 12))!
    }

    func testRelativeDateCandidatesFollowDateFormatStyle() {
        let now = relativeDateTestNow()
        XCTAssertEqual(
            RelativeDateCandidates.candidates(for: "あさって", style: .japanese, now: now),
            ["10月10日", "10月10日(土)", "10月10日土曜日",
             "2026年10月10日", "2026年10月10日 (土)", "2026年10月10日 土曜日", "土曜日"]
        )
        XCTAssertEqual(
            RelativeDateCandidates.candidates(for: "きのう", style: .american, now: now).first,
            "10/7/2026"
        )
        XCTAssertEqual(
            RelativeDateCandidates.candidates(for: "さらいげつ", style: .japanese, now: now),
            ["12月", "2026年12月"]
        )
        XCTAssertEqual(
            RelativeDateCandidates.candidates(for: "らいげつ", style: .french, now: now),
            ["novembre", "novembre 2026", "11/2026"]
        )
        XCTAssertEqual(
            RelativeDateCandidates.candidates(for: "らいねん", style: .japanese, now: now),
            ["2027年"]
        )
        XCTAssertTrue(RelativeDateCandidates.candidates(for: "あさっての", style: .japanese, now: now).isEmpty)
    }

    func testRelativeDateCandidatesInsertAfterTwoWordsAndAreNotLearned() {
        let now = relativeDateTestNow()
        let inserted = RelativeDateCandidates.inserting(
            into: ["明後日", "あさって", "朝って", "土曜日"],
            reading: "あさって",
            style: .japanese,
            now: now
        )
        // 純正と同じ並び: 日付は 3〜4 番目、語の 3 番目の候補を 5 番目に挟んで 6 番目以降
        XCTAssertEqual(inserted, [
            "明後日", "あさって", "10月10日", "10月10日(土)", "朝って",
            "10月10日土曜日", "2026年10月10日", "2026年10月10日 (土)", "2026年10月10日 土曜日", "土曜日"
        ])
        // 語の候補が 2 つしか無ければ日付を続けて並べる
        XCTAssertEqual(
            RelativeDateCandidates.inserting(into: ["明後日", "あさって"], reading: "あさって", style: .japanese, now: now)
                .prefix(5),
            ["明後日", "あさって", "10月10日", "10月10日(土)", "10月10日土曜日"]
        )
        XCTAssertEqual(inserted.filter { $0 == "土曜日" }.count, 1)
        XCTAssertTrue(RelativeDateCandidates.isGeneratedCandidate("10/10/2026", reading: "あさって", now: now))
        XCTAssertFalse(RelativeDateCandidates.isGeneratedCandidate("明後日", reading: "あさって", now: now))
    }

    // 前ゼロの書式(03月04日 / 04/03/2026)は日付の候補に出さない
    func testRelativeDateCandidatesExcludeZeroPaddedTemplates() {
        let now = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 12))!
        XCTAssertEqual(
            RelativeDateCandidates.candidates(for: "あさって", style: .japanese, now: now),
            ["3月4日", "3月4日(水)", "3月4日水曜日",
             "2026年3月4日", "2026年3月4日 (水)", "2026年3月4日 水曜日", "水曜日"]
        )
        XCTAssertEqual(
            RelativeDateCandidates.candidates(for: "あさって", style: .british, now: now).first,
            "4/3/2026"
        )
        XCTAssertFalse(RelativeDateCandidates.candidates(for: "あさって", style: .french, now: now).contains("04/03/2026"))
        XCTAssertEqual(
            RelativeDateCandidates.candidates(for: "らいげつ", style: .american, now: now),
            ["April", "April 2026", "4/2026"]
        )
    }
}

// 同梱の初期語彙を保存した語彙へ書き写す手順(iPhone/Mac 共通。SeededVocabularyMigration)
final class SeededVocabularyMigrationTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "SeededVocabularyMigrationTests"
    private let keys = SeededVocabularyMigration.initialAjoutVocabularyKeys

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suiteName)
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func stored() -> [String: [String]] {
        SeededVocabularyMigration.loadEntries(defaults: defaults, key: keys.vocabulary)
    }

    private func run(_ bundled: [String: [String]], baseline: [String: [String]] = [:]) -> Bool {
        SeededVocabularyMigration.run(defaults: defaults, bundled: bundled, keys: keys, firstRunRemovalBaseline: { _ in baseline })
    }

    func testFirstRunKeepsStoredWordsFirstAndAddsBundled() {
        SeededVocabularyMigration.saveEntries(["おこなう": ["行う"], "ねこ": ["猫"]], defaults: defaults, key: keys.vocabulary)
        XCTAssertTrue(run(["おこなう": ["行なう"], "いぬ": ["犬"]]))
        XCTAssertEqual(stored(), ["おこなう": ["行う", "行なう"], "ねこ": ["猫"], "いぬ": ["犬"]])
        XCTAssertNotNil(defaults.string(forKey: keys.appliedSignature))
    }

    func testSameBundleRunsOnlyOnce() {
        XCTAssertTrue(run(["いぬ": ["犬"]]))
        XCTAssertFalse(run(["いぬ": ["犬"]]))
    }

    func testRetractedBundledWordIsRemovedButUserWordStays() {
        XCTAssertTrue(run(["いぬ": ["犬", "狗"]]))
        var current = stored()
        current["いぬ"]?.append("戌")   // 利用者が足した語
        SeededVocabularyMigration.saveEntries(current, defaults: defaults, key: keys.vocabulary)
        XCTAssertTrue(run(["いぬ": ["犬"]]))   // 狗 を撤回
        XCTAssertEqual(stored(), ["いぬ": ["犬", "戌"]])
    }

    // 4232(ユーザ報告): 端末で消した出荷時の語は、出荷時の語が変わる更新でも戻さない。再取り込み(署名を消す)なら戻す
    func testWordRemovedByUserStaysRemovedUntilReimport() {
        XCTAssertTrue(run(["いぬ": ["犬", "狗"], "ねこ": ["猫"]]))
        SeededVocabularyMigration.saveEntries(["いぬ": ["犬"]], defaults: defaults, key: keys.vocabulary)   // 狗 と 猫 を消す
        XCTAssertEqual(SeededVocabularyMigration.entriesRemovedByUser(defaults: defaults, keys: keys), ["いぬ": ["狗"], "ねこ": ["猫"]])
        let updated = ["いぬ": ["犬", "狗"], "ねこ": ["猫"], "とり": ["鳥"]]
        XCTAssertTrue(run(updated))
        XCTAssertEqual(stored(), ["いぬ": ["犬"], "とり": ["鳥"]])
        XCTAssertTrue(run(updated.merging(["うま": ["馬"]]) { $1 }))
        XCTAssertEqual(stored(), ["いぬ": ["犬"], "とり": ["鳥"], "うま": ["馬"]], "2 回めの更新でも戻さない")
        defaults.removeObject(forKey: keys.appliedSignature)
        XCTAssertTrue(run(updated))
        XCTAssertEqual(stored(), updated)
    }

    func testNothingIsTreatedAsRemovedWithoutRecords() {
        XCTAssertEqual(SeededVocabularyMigration.entriesRemovedByUser(defaults: defaults, keys: keys), [:])
        SeededVocabularyMigration.saveEntries(["いぬ": ["犬"]], defaults: defaults, key: keys.appliedSeed)
        XCTAssertEqual(SeededVocabularyMigration.entriesRemovedByUser(defaults: defaults, keys: keys), [:], "保存した語彙が読めない")
    }

    func testFirstRunBaselineRemovesKnownRetractedOnly() {
        SeededVocabularyMigration.saveEntries(["にほん": ["2本", "日本"]], defaults: defaults, key: keys.vocabulary)
        XCTAssertTrue(run(["いぬ": ["犬"]], baseline: ["にほん": ["2本"]]))
        XCTAssertEqual(stored(), ["にほん": ["日本"], "いぬ": ["犬"]])
    }

    func testRecordMissingRunsOnceEvenIfSignatureMatches() {
        let bundled = ["いぬ": ["犬"]]
        defaults.set(SeededVocabularyMigration.signature(bundled), forKey: keys.appliedSignature)
        XCTAssertTrue(run(bundled))
        XCTAssertFalse(run(bundled))
    }

    func testKatakanaReadingIsNormalizedAndKeysMatchApp() {
        XCTAssertEqual(SeededVocabularyMigration.normalizedReading("イヌ ー"), "いぬー")
        XCTAssertEqual(keys.vocabulary, "ÉcrituAjoutVocab")
        XCTAssertEqual(keys.appliedSeed, "kanaKanjiInitialUserDictionaryAppliedSeed")
        XCTAssertEqual(keys.appliedSignature, "kanaKanjiInitialUserDictionaryAppliedSignature")
    }
}
