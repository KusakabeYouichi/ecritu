import XCTest
@testable import EcrituConversion
import EcrituConversionBase

// 忘れられた離脱個体の掃除(3199)の資格判定。UIKit を使わない純関数なので Mac 上で固定できる。
// 誤爆すると「表示中のキーボードのビュー階層を消す」(2604 の事故)ので、否定側を厚めに置く。
final class KeyboardControllerLifecycleTests: XCTestCase {
    private func isEligible(
        hasBeenDemoted: Bool = false,
        ageSeconds: Double = 600,
        isInWindow: Bool = false,
        hasSuperview: Bool = false,
        hasParent: Bool = false,
        isHostingViewInWindow: Bool = false,
        hasDisplayedSibling: Bool = true
    ) -> Bool {
        ForgottenDetachedControllerGate.isEligible(
            hasBeenDemoted: hasBeenDemoted,
            ageSeconds: ageSeconds,
            isInWindow: isInWindow,
            hasSuperview: hasSuperview,
            hasParent: hasParent,
            isHostingViewInWindow: isHostingViewInWindow,
            hasDisplayedSibling: hasDisplayedSibling
        )
    }

    // ホスト枠 17pt の補正判定(3264): Gboard と同じく縦画面は常に補う(常に 261 を申告)
    // 4036: 閉じた時点で 57MB でもキャッシュを温存し、開き直して面を かな へ戻した瞬間の +7MB で警告が届いた(実機 12-05 23:39)。
    // 55MB 以上で閉じたら捨てる。それ未満は温存(作り直しの方が高くつく)。警告などの後始末は常に捨てる
    @MainActor
    func testHiddenTrimClearsSharedCachesFrom55MB() {
        typealias VC = KeyboardViewController
        XCTAssertFalse(VC.keepsSharedCachesWhileHidden(honorsSlimmingToggle: true, profile: .normal, footprintMB: 57.1))
        XCTAssertFalse(VC.keepsSharedCachesWhileHidden(honorsSlimmingToggle: true, profile: .normal, footprintMB: 55.0))
        XCTAssertTrue(VC.keepsSharedCachesWhileHidden(honorsSlimmingToggle: true, profile: .normal, footprintMB: 54.9))
        XCTAssertTrue(VC.keepsSharedCachesWhileHidden(honorsSlimmingToggle: true, profile: .normal, footprintMB: 48))
        XCTAssertFalse(VC.keepsSharedCachesWhileHidden(honorsSlimmingToggle: false, profile: .normal, footprintMB: 40))
        XCTAssertFalse(VC.keepsSharedCachesWhileHidden(honorsSlimmingToggle: true, profile: .elevated, footprintMB: 40))
    }

    func testHostTopInsetCompensationRule() {
        typealias Kind = KeyboardViewController.PreviousDisappearanceKind
        for initial in [CGFloat(216), 244, 261] {
            for kind in [Kind.unknown, .dismissed, .replaced] {
                XCTAssertTrue(KeyboardViewController.shouldCompensateHostTopInset(
                    initialHeight: initial, requestedHeight: 244, previousDisappearance: kind
                ), "\(initial) \(kind)")
            }
        }
    }

    // 実機ログ(2026-09-24 08:17 JST)の id=68540833 と同じ形: 完全離脱・降格経路なし・17分生存
    func testForgottenDetachedControllerIsEligible() {
        XCTAssertTrue(isEligible(ageSeconds: 1032.6))
    }

    func testDisplayedControllerIsNeverEligible() {
        XCTAssertFalse(isEligible(isInWindow: true))
        XCTAssertFalse(isEligible(hasSuperview: true))
        XCTAssertFalse(isEligible(hasParent: true))
        XCTAssertFalse(isEligible(isHostingViewInWindow: true))
    }

    // 表示中の個体が他に無いときは、これが唯一のキーボードかもしれないので触らない
    func testWithoutDisplayedSiblingIsNotEligible() {
        XCTAssertFalse(isEligible(hasDisplayedSibling: false))
    }

    // 降格済みはゾンビ・カナリア側の担当(温存/keep-1 の判断がそちらにある)
    func testDemotedControllerIsLeftToZombieCanary() {
        XCTAssertFalse(isEligible(hasBeenDemoted: true))
    }

    // iOS が取り付ける前の投機生成個体を巻き込まない
    func testYoungControllerIsNotEligible() {
        XCTAssertFalse(isEligible(ageSeconds: 59))
        XCTAssertTrue(isEligible(ageSeconds: ForgottenDetachedControllerGate.minimumAgeSeconds))
    }
}

#if DEBUG
final class LaunchStallMonitorTests: XCTestCase {
    // 3574: メインスレッドを 600ms 止めると、停止時間と停止中の呼び出し元が記録される
    func testRecordsMainThreadStallWithStack() {
        let monitor = LaunchStallMonitor()
        monitor.start()
        // 先に 1 往復させて基準を作ってから止める
        let warm = expectation(description: "warm")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { warm.fulfill() }
        wait(for: [warm], timeout: 2)
        Thread.sleep(forTimeInterval: 0.6)
        let spin = expectation(description: "spin")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { spin.fulfill() }
        wait(for: [spin], timeout: 2)
        let text = monitor.finish()
        XCTAssertNotNil(text)
        XCTAssertTrue(text?.contains("mainStallMaxMs=") ?? false, "text=\(text ?? "nil")")
        XCTAssertTrue(text?.contains("stack@") ?? false, "text=\(text ?? "nil")")
        print("STALLTEXT \(text ?? "nil")")
    }

    func testNoStallReportsNothing() {
        let monitor = LaunchStallMonitor()
        monitor.start()
        let wait1 = expectation(description: "wait")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { wait1.fulfill() }
        wait(for: [wait1], timeout: 2)
        XCTAssertNil(monitor.finish())
    }
}

#endif


// 4037(ユーザ指定): 追加語彙・学習語彙・抑制語彙・学習の点数の共有設定の読み取りに失敗したとき。
// 前回読めた値で補い、失敗を記録に残す。前回の値が無い失敗は空をキャッシュせず次に読み直す(空のまま学習を書き戻して消さない)
final class SharedDefaultsReadFallbackTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var logged: [String] = []

    override func setUp() {
        super.setUp()
        suiteName = "SharedDefaultsReadFallbackTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        logged = []
        KanaKanjiStore.sharedReadFailureLogHandler = { [weak self] line in self?.logged.append(line) }
    }

    override func tearDown() {
        KanaKanjiStore.sharedReadFailureLogHandler = nil
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func setJSON<T: Encodable>(_ value: T, forKey key: String) throws {
        defaults.set(try JSONEncoder().encode(value), forKey: key)
    }

    func testAjoutVocabularyFallsBackToLastGoodValueAndLogs() throws {
        let store = KanaKanjiStore(appGroupID: suiteName)
        try setJSON(["てすとご": ["試験語"]], forKey: KanaKanjiStorageKeys.ajoutVocabulary)
        XCTAssertEqual(store.ajoutVocabulary()["てすとご"], ["試験語"])
        XCTAssertTrue(logged.isEmpty)

        // 壊れたデータ: 前回の値で補い、理由を残す
        defaults.set(Data([0x7B, 0x00]), forKey: KanaKanjiStorageKeys.ajoutVocabulary)
        store.clearSharedDataCaches()
        XCTAssertEqual(store.ajoutVocabulary()["てすとご"], ["試験語"])
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(logged[0].contains("追加語彙") && logged[0].contains("データが壊れている") && logged[0].contains("補った"), logged[0])
    }

    func testVanishedValueAfterSuccessfulReadIsAFailure() throws {
        let store = KanaKanjiStore(appGroupID: suiteName)
        try setJSON(["てすとご": ["試験語"]], forKey: KanaKanjiStorageKeys.ajoutVocabulary)
        _ = store.ajoutVocabulary()
        defaults.removeObject(forKey: KanaKanjiStorageKeys.ajoutVocabulary)
        store.clearSharedDataCaches()
        XCTAssertEqual(store.ajoutVocabulary()["てすとご"], ["試験語"])
        XCTAssertTrue(logged.first?.contains("前は読めたのに値が無い") ?? false, "\(logged)")
    }

    func testNeverWrittenValueIsNotAFailure() {
        let store = KanaKanjiStore(appGroupID: suiteName)
        XCTAssertEqual(store.ajoutVocabulary(), [:])
        XCTAssertEqual(store.learnedDictionary(), [:])
        XCTAssertTrue(logged.isEmpty, "\(logged)")
    }

    // 以前は壊れた学習語彙を空としてキャッシュし、次の学習で 1 語だけの表を書き戻して、それまでの学習が消えた
    func testLearningDoesNotOverwriteUnreadableLearnedDictionary() throws {
        let broken = Data([0x7B, 0x00])
        defaults.set(broken, forKey: KanaKanjiStorageKeys.learnedDictionary)
        let store = KanaKanjiStore(appGroupID: suiteName)
        XCTAssertEqual(store.learnedDictionary(), [:])
        store.addLearnedEntry(reading: "てすと", candidate: "試験")
        store.flushPendingLearningPersists()
        XCTAssertEqual(defaults.data(forKey: KanaKanjiStorageKeys.learnedDictionary), broken, "読めなかった学習語彙を上書きしない")
        XCTAssertTrue(logged.first?.contains("学習語彙") ?? false, "\(logged)")

        // 次の読み取りで直っていれば、そのまま使う(空をキャッシュしていない)
        try setJSON(["まえから": ["前から"]], forKey: KanaKanjiStorageKeys.learnedDictionary)
        XCTAssertEqual(store.learnedDictionary()["まえから"], ["前から"])
    }

    func testLearningResetDoesNotResurrectLastGoodValue() throws {
        let store = KanaKanjiStore(appGroupID: suiteName)
        try setJSON(["まえから": ["前から"]], forKey: KanaKanjiStorageKeys.learnedDictionary)
        XCTAssertEqual(store.learnedDictionary()["まえから"], ["前から"])
        // コンテナーアプリの学習リセットはキーを取り除き、キーボードは書き出さずに捨てる
        defaults.removeObject(forKey: KanaKanjiStorageKeys.learnedDictionary)
        store.discardLearningCachesWithoutPersist()
        XCTAssertEqual(store.learnedDictionary(), [:])
        XCTAssertTrue(logged.isEmpty, "\(logged)")
    }

    func testSuppressionUsesLastGoodUserEditsOverBundledDefaults() throws {
        let store = KanaKanjiStore(appGroupID: suiteName)
        try setJSON(["てすとよみ": ["抑制語"]], forKey: KanaKanjiStorageKeys.suppressionVocabulary)
        XCTAssertEqual(store.suppressedCandidatesByReading()["てすとよみ"], ["抑制語"])
        defaults.set(Data([0x7B]), forKey: KanaKanjiStorageKeys.suppressionVocabulary)
        store.clearSharedDataCaches()
        XCTAssertEqual(store.suppressedCandidatesByReading()["てすとよみ"], ["抑制語"])
        XCTAssertTrue(logged.first?.contains("抑制語彙") ?? false, "\(logged)")
    }
}

// 4127(ユーザ指定): カタカナのチップ。全部カタカナの形が変換候補の列に無いときだけ出し、タップで追加語彙に入れる
final class KatakanaCandidateChipTests: XCTestCase {
    func testChipAppearsOnlyWhenKatakanaFormIsMissing() {
        // 列に無い → 出す
        XCTAssertEqual(KatakanaCandidateChip.katakana(forReading: "えくりちゅ", candidates: ["えくりちゅ"]), "エクリチュ")
        // 列にある(候補欄に見えていなくても) → 出さない
        XCTAssertNil(KatakanaCandidateChip.katakana(forReading: "ぱん", candidates: ["パン", "版", "判", "ぱん"]))
        XCTAssertNil(KatakanaCandidateChip.katakana(forReading: "ぱん", candidates: ["版", "判", "犯", "班", "坂", "般", "藩", "ぱん", "パン"]))
        // 8 字まで出し、9 字からは出さない
        XCTAssertEqual(KatakanaCandidateChip.katakana(forReading: "あいうえおかきく", candidates: []), "アイウエオカキク")
        XCTAssertNil(KatakanaCandidateChip.katakana(forReading: "あいうえおかきくけ", candidates: []))
        // ひらがなを含まない(カタカナ・数字だけ)・空 → 出さない
        XCTAssertNil(KatakanaCandidateChip.katakana(forReading: "テスト", candidates: []))
        XCTAssertNil(KatakanaCandidateChip.katakana(forReading: "123", candidates: []))
        XCTAssertNil(KatakanaCandidateChip.katakana(forReading: "", candidates: []))
        // 長音や小書きもそのまま
        XCTAssertEqual(KatakanaCandidateChip.katakana(forReading: "ぼーるぺん", candidates: ["ボール弁"]), "ボールペン")
    }

    func testTapRegistersToAjoutVocabularyAsUserRegistered() throws {
        let suiteName = "KatakanaCandidateChipTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(try JSONEncoder().encode(["てすとご": ["試験語"]]), forKey: KanaKanjiStorageKeys.ajoutVocabulary)
        let store = KanaKanjiStore(appGroupID: suiteName)
        XCTAssertEqual(store.ajoutVocabulary()["えくりちゅ"], nil)

        XCTAssertTrue(store.addUserRegisteredAjoutEntry(reading: "えくりちゅ", surface: "エクリチュ"))
        // 既存の語は残り、足した語はすぐ読める(キャッシュを捨てている)
        XCTAssertEqual(store.ajoutVocabulary()["えくりちゅ"], ["エクリチュ"])
        XCTAssertEqual(store.ajoutVocabulary()["てすとご"], ["試験語"])
        // アプリの画面で『自分で登録した語』として出る記録
        let registered = try JSONDecoder().decode([String: [String]].self,
            from: try XCTUnwrap(defaults.data(forKey: "ÉcrituAjoutVocabUserRegistered")))
        XCTAssertEqual(registered["えくりちゅ"], ["エクリチュ"])
        // 2 回めは足さない
        XCTAssertFalse(store.addUserRegisteredAjoutEntry(reading: "えくりちゅ", surface: "エクリチュ"))
        XCTAssertEqual(store.ajoutVocabulary()["えくりちゅ"], ["エクリチュ"])
    }

    // 4259: 先頭でない候補を選んだ記録は、保存され、学習を消すと一緒に消える(消した語を端末に残さない)
    func testChosenSurfacesPersistAndFollowLearningRemoval4259() throws {
        let suiteName = "KatakanaCandidateChipTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let converter = KanaKanjiConverter(store: KanaKanjiStore(appGroupID: suiteName))
        converter.learn(reading: "らん", candidate: "蘭", chosen: true)
        converter.learn(reading: "らん", candidate: "欄", chosen: true)
        converter.learn(reading: "ひそ", candidate: "砒素", chosen: true)
        converter.learn(reading: "りん", candidate: "燐")
        XCTAssertEqual(converter.store.chosenSurfaces(for: "らん"), ["欄", "蘭"], "新しい順")
        XCTAssertTrue(converter.store.chosenSurfaces(for: "りん").isEmpty, "先頭の候補の確定は記録しない")
        converter.store.waitForPendingLearningPersists()

        let reloaded = KanaKanjiStore(appGroupID: suiteName)
        XCTAssertEqual(reloaded.chosenSurfaces(for: "らん"), ["欄", "蘭"])
        // 1 組だけ消す
        XCTAssertTrue(LearnedWordRemoval.remove(
            reading: "らん", surface: "欄", defaults: defaults,
            learnedKey: KanaKanjiStorageKeys.learnedDictionary, scoresKey: KanaKanjiStorageKeys.learningScores))
        reloaded.clearSharedDataCaches()
        XCTAssertEqual(reloaded.chosenSurfaces(for: "らん"), ["蘭"])
        XCTAssertEqual(SeededVocabularyMigration.loadEntries(defaults: defaults, key: ChosenSurfacesRecord.storageKey), ["らん": ["蘭"], "ひそ": ["砒素"]])
        // 学習語彙全削除
        ChosenSurfacesRecord.prune(defaults: defaults, learned: [:])
        XCTAssertNil(defaults.object(forKey: ChosenSurfacesRecord.storageKey))
    }

    // 4228: 追加語彙から消すと、その語の学習も消える。同じ読みのほかの語の学習は残る
    func testRemovingRegisteredWordForgetsItsLearning4228() throws {
        let suiteName = "KatakanaCandidateChipTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        func learn(_ store: KanaKanjiStore, _ reading: String, _ surface: String) {
            store.addLearnedEntry(reading: reading, candidate: surface)
            store.incrementLearning(reading: reading, candidate: surface)
        }
        let store = KanaKanjiStore(appGroupID: suiteName)
        XCTAssertTrue(store.addUserRegisteredAjoutEntry(reading: "じゅう", surface: "ジュウ"))
        learn(store, "じゅう", "銃")
        learn(store, "じゅう", "ジュウ")
        learn(store, "ほし", "干し")
        store.waitForPendingLearningPersists()

        // アプリ側: 保存してある学習から 1 組だけ消し、キーボードが読み直すと消えている
        XCTAssertTrue(LearnedWordRemoval.remove(
            reading: "じゅう", surface: "ジュウ", defaults: defaults,
            learnedKey: KanaKanjiStorageKeys.learnedDictionary, scoresKey: KanaKanjiStorageKeys.learningScores))
        store.clearSharedDataCaches()
        XCTAssertEqual(store.learnedDictionary()["じゅう"], ["銃"])
        XCTAssertNil(store.learningScores(for: "じゅう")["ジュウ"])
        XCTAssertEqual(store.learningScores(for: "じゅう")["銃"], 1)
        XCTAssertEqual(store.learnedDictionary()["ほし"], ["干し"])
        XCTAssertFalse(LearnedWordRemoval.remove(
            reading: "じゅう", surface: "ジュウ", defaults: defaults,
            learnedKey: KanaKanjiStorageKeys.learnedDictionary, scoresKey: KanaKanjiStorageKeys.learningScores))

        // 共通部分(Mac 版が使う): 登録・記録・学習をまとめて消す。登録していない語は消さない
        let converter = KanaKanjiConverter(store: store)
        learn(store, "じゅう", "ジュウ")
        XCTAssertEqual(store.userRegisteredAjoutEntries().map(\.surface), ["ジュウ"])
        XCTAssertFalse(converter.removeUserRegisteredAjoutEntry(reading: "じゅう", surface: "銃"))
        XCTAssertTrue(converter.removeUserRegisteredAjoutEntry(reading: "じゅう", surface: "ジュウ"))
        XCTAssertTrue(store.userRegisteredAjoutEntries().isEmpty)
        XCTAssertNil(store.ajoutVocabulary()["じゅう"])
        XCTAssertEqual(store.learnedDictionary()["じゅう"], ["銃"])
    }
}
