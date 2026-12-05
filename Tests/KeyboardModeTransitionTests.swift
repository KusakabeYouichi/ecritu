import CryptoKit
import XCTest
import UIKit
@testable import EcrituConversion

final class KeyboardModeTransitionTests: XCTestCase {
    // 3300: 共有設定に抑制語(poubelle)の値が無い(アプリ未起動・読み取り失敗)ときは同梱の初期値で抑制する。値があればそちらを優先
    func testSuppressionFallsBackToBundledPoubelleWhenSharedDefaultsMissing() throws {
        let suite = "test.poubelle.fallback.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let missing = KanaKanjiStore(appGroupID: suite).suppressedCandidatesByReading()
        XCTAssertTrue(missing["いたって"]?.contains("至って") == true, "同梱の poubelle で抑制される")
        // ユーザーが抑制を外した(空にした)状態は尊重する
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(try JSONEncoder().encode([String: [String]]()), forKey: KanaKanjiStorageKeys.suppressionVocabulary)
        let edited = KanaKanjiStore(appGroupID: suite).suppressedCandidatesByReading()
        XCTAssertFalse(edited["いたって"]?.contains("至って") == true, "共有設定の値(空)を優先する")
    }

    // 3296: かな 1 文字の正規化の速い道は、旧実装(ICU の文字変換)と全文字で結果が同じ
    private static func legacyNormalizedKanaCharacter(from text: String) -> Character? {
        guard text.count == 1 else { return nil }
        let source = text.precomposedStringWithCanonicalMapping
        let normalized = source.applyingTransform(.hiraganaToKatakana, reverse: true) ?? source
        guard normalized.count == 1, let character = normalized.first,
            let scalar = String(character).unicodeScalars.first,
            (0x3040...0x309F).contains(scalar.value) || scalar.value == 0x30FC else {
            return nil
        }
        return character
    }

    func testKanaNormalizerMatchesLegacyForAllCharacters() {
        var inputs: [String] = []
        for value in UInt32(0x20)...UInt32(0xFFFF) {
            if let scalar = Unicode.Scalar(value) { inputs.append(String(Character(scalar))) }
        }
        for value in UInt32(0x20000)...UInt32(0x20010) {
            if let scalar = Unicode.Scalar(value) { inputs.append(String(Character(scalar))) }
        }
        // 濁点・半濁点が別の文字になった形(か+゙ 等)と、絵文字の結合
        for base in UInt32(0x3041)...UInt32(0x30FA) {
            for mark in [UInt32(0x3099), UInt32(0x309A)] {
                inputs.append(String(String.UnicodeScalarView([Unicode.Scalar(base)!, Unicode.Scalar(mark)!])))
            }
        }
        inputs += ["👍🏽", "e\u{301}", "かか", ""]
        var mismatches: [String] = []
        for input in inputs {
            let expected = Self.legacyNormalizedKanaCharacter(from: input)
            let actual = KanaTextNormalizer.normalizedKanaCharacter(from: input)
            if expected != actual {
                let codes = input.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: "+")
                mismatches.append("\(codes): 旧=\(expected.map(String.init) ?? "nil") 新=\(actual.map(String.init) ?? "nil")")
            }
        }
        XCTAssertTrue(mismatches.isEmpty, "\(mismatches.count) 件不一致: \(mismatches.prefix(20))")
    }

    // 入力補助バーの設定(inputAssistantItem の初回アクセス)で増えるメモリ(3297、計測用。DIAG_ASSIST_MEM=1 のときだけ)
    @MainActor
    func testInputAssistantItemMemoryCost() throws {
        guard ProcessInfo.processInfo.environment["DIAG_ASSIST_MEM"] != nil else {
            throw XCTSkip("DIAG_ASSIST_MEM=1 のときだけ実行")
        }
        func usedMB() -> Double {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return Double(stats.size_in_use) / 1_048_576
        }
        let controller = UIInputViewController()
        controller.loadViewIfNeeded()
        let before = usedMB()
        let assistant = controller.inputAssistantItem
        assistant.leadingBarButtonGroups = []
        assistant.trailingBarButtonGroups = []
        let after = usedMB()
        let second = UIInputViewController()
        second.loadViewIfNeeded()
        let before2 = usedMB()
        second.inputAssistantItem.leadingBarButtonGroups = []
        second.inputAssistantItem.trailingBarButtonGroups = []
        let after2 = usedMB()
        print(String(format: "DIAGASSIST 1体目 +%.2fMB 2体目 +%.2fMB", after - before, after2 - before2))
    }

    // 速さの比較(3296、計測用。DIAG_KANA_PERF=1 のときだけ)
    func testKanaNormalizerSpeedComparison() throws {
        guard ProcessInfo.processInfo.environment["DIAG_KANA_PERF"] != nil else {
            throw XCTSkip("DIAG_KANA_PERF=1 のときだけ実行")
        }
        let samples = ["か", "ア", "ー", "ん", "が", "漢", "字", "a"]
        let rounds = 20_000
        func measure(_ body: (String) -> Character?) -> Double {
            let start = CFAbsoluteTimeGetCurrent()
            var hits = 0
            for _ in 0..<rounds { for s in samples where body(s) != nil { hits += 1 } }
            XCTAssertGreaterThan(hits, 0)
            return (CFAbsoluteTimeGetCurrent() - start) * 1_000_000 / Double(rounds * samples.count)
        }
        let legacy = measure(Self.legacyNormalizedKanaCharacter)
        let current = measure(KanaTextNormalizer.normalizedKanaCharacter)
        print(String(format: "DIAGKANAPERF 旧=%.3fµs/字 新=%.3fµs/字 比=%.1f倍", legacy, current, legacy / current))
    }

    // 削除キーの空振り(3794、ユーザ報告: 続けて押すとたまに消えない)。遅れて届いた SwiftUI のドラッグ判定を
    // 「生タッチ側が実行済みの接触」として捨てるのは、触れた時刻が合うときか、面の直近の接触を生タッチが実行済みのときだけ。
    // 以前は生タッチの実行から 1 秒以内なら無条件に捨てていて、生タッチが拾えなかった次のタップが空振りになった
    func testRepeatKeySwiftUIDragIsDroppedOnlyForSameContact() {
        let same = ActionKeyButton.isSameContactAsRawPress
        // 同じ接触: 触れた時刻がほぼ同じ(SwiftUI の通知の時刻は生タッチより 15〜25ms 早い)
        XCTAssertTrue(same(1000.000, 1000.020, true, false))
        XCTAssertTrue(same(1000.000, 1000.020, true, true))
        // 別の接触: 0.25 秒あとのタップを生タッチが拾えなかった → 捨てずに実行する
        XCTAssertFalse(same(1000.250, 1000.000, true, false))
        // 触れた時刻が合わなくても、直近の接触を生タッチが実行済みなら捨てる(2 文字消える側へ倒さない)
        XCTAssertTrue(same(1000.250, 1000.000, true, true))
        // 3991(テスター報告): 時刻は合うが、生タッチは別のキー(切り替え前の面に残った枠)へ流れた → 捨てずに実行する
        XCTAssertFalse(same(1000.000, 1000.020, false, false))
    }

    // 3291: 削除キー(押し続けるとリピートするキー)は 1 打鍵で 1 回だけ実行する
    func testRepeatKeyButtonActionRunsOncePerTouch() {
        let suppress = ActionKeyButton.shouldSuppressRepeatKeyButtonAction
        // 連打で 1 回目のボタン判定が 2 回目に触れた後に遅れて届く。どちらのボタン判定も弾く(ドラッグ判定が実行済み)
        let tap2Began = 100.15
        XCTAssertTrue(suppress(100.16, tap2Began, 100.08, false), "遅れて届いた 1 回目のボタン判定")
        XCTAssertTrue(suppress(100.23, tap2Began, 100.22, false), "2 回目のボタン判定")
        // 押し続けてリピート中に離す(触れてから 1 秒超)。リピート中なので弾く
        XCTAssertTrue(suppress(102.0, 100.0, 90.0, true), "リピート中に離した")
        // 離した直後(onEnded が先に届いた)も弾く
        XCTAssertTrue(suppress(102.1, 100.0, 102.0, false), "離した直後")
        // ドラッグ判定が来ない操作(VoiceOver のダブルタップ等)は実行する
        XCTAssertFalse(suppress(200.0, 0, 0, false), "ドラッグが来ない操作")
        XCTAssertFalse(suppress(200.0, 100.0, 100.1, false), "前のタッチから十分に時間が経った")
    }

    // 3968: 削除キーの判断の記録。記録しない版では文字列を作らず、行は新しい 120 行だけ、共有設定へは 2 秒に 1 回まで書く
    private func traceDate(second: Int, millisecond: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(
            year: 2026, month: 11, day: 30, hour: 9, minute: 5, second: second, nanosecond: millisecond * 1_000_000
        ))!
    }

    func testDeleteKeyTraceRecordsNothingWhenDisabled() {
        DeleteKeyTrace.resetForTesting()
        defer { DeleteKeyTrace.resetForTesting() }
        var persisted: [[String]] = []
        DeleteKeyTrace.onPersist = { persisted.append($0) }
        var evaluated = false
        DeleteKeyTrace.record({ evaluated = true; return "受付" }(), now: traceDate(second: 0))
        XCTAssertFalse(evaluated, "記録しない版では行の文字列を作らない")
        XCTAssertEqual(DeleteKeyTrace.lines, [])
        XCTAssertEqual(persisted, [])
    }

    // 3988: 画面の処理の詰まりの記録。削除キーの記録が動かない版では動かず、動く版では 0.25 秒以上の詰まりを 1 行残す
    func testMainThreadStallMonitorRecordsStallIntoDeleteKeyTrace() {
        DeleteKeyTrace.resetForTesting()
        MainThreadStallMonitor.stop()
        defer {
            MainThreadStallMonitor.stop()
            DeleteKeyTrace.resetForTesting()
        }
        MainThreadStallMonitor.start()
        XCTAssertFalse(MainThreadStallMonitor.isRunning, "削除キーの記録が動かない版では動かない")

        DeleteKeyTrace.isEnabled = true
        MainThreadStallMonitor.start()
        XCTAssertTrue(MainThreadStallMonitor.isRunning)
        // 詰まりの無いあいだは何も残さない
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(DeleteKeyTrace.lines.contains { $0.contains("重い") })

        // メインを 0.6 秒止める。止まっている間に送られた合図が、動き出してから遅れとして残る
        Thread.sleep(forTimeInterval: 0.6)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let stallLines = DeleteKeyTrace.lines.filter { $0.contains("重い 画面の処理が ") }
        XCTAssertEqual(stallLines.count, 1, "\(DeleteKeyTrace.lines)")
        XCTAssertTrue(stallLines.first?.contains("ms 止まった fp=") ?? false)

        MainThreadStallMonitor.stop()
        XCTAssertFalse(MainThreadStallMonitor.isRunning)
        XCTAssertEqual(MainThreadStallMonitor.stallLine(delayMs: 812, footprintMB: 49.26), "重い 画面の処理が 812ms 止まった fp=49.3MB")
        XCTAssertEqual(MainThreadStallMonitor.stallLine(delayMs: 300, footprintMB: nil), "重い 画面の処理が 300ms 止まった fp=?")
    }

    func testDeleteKeyTraceKeepsNewest120LinesWithTimestamp() {
        DeleteKeyTrace.resetForTesting()
        defer { DeleteKeyTrace.resetForTesting() }
        DeleteKeyTrace.isEnabled = true
        DeleteKeyTrace.record("受付 未確定=1 変換中=0", now: traceDate(second: 7, millisecond: 250))
        XCTAssertEqual(DeleteKeyTrace.lines, ["09:05:07.250 受付 未確定=1 変換中=0"])

        for index in 1...125 {
            DeleteKeyTrace.record("行\(index)", now: traceDate(second: 8))
        }
        XCTAssertEqual(DeleteKeyTrace.lines.count, 120)
        XCTAssertEqual(DeleteKeyTrace.lines.first, "09:05:08.000 行6")
        XCTAssertEqual(DeleteKeyTrace.lines.last, "09:05:08.000 行125")
    }

    func testDeleteKeyTracePersistsAtMostEveryTwoSeconds() {
        DeleteKeyTrace.resetForTesting()
        defer { DeleteKeyTrace.resetForTesting() }
        DeleteKeyTrace.isEnabled = true
        var persisted: [[String]] = []
        DeleteKeyTrace.onPersist = { persisted.append($0) }

        DeleteKeyTrace.record("a", now: traceDate(second: 10))
        XCTAssertEqual(persisted, [["09:05:10.000 a"]], "最初の行はすぐ書く")

        DeleteKeyTrace.record("b", now: traceDate(second: 11))
        XCTAssertEqual(persisted.count, 1, "2 秒たつまでは書かない")

        DeleteKeyTrace.record("c", now: traceDate(second: 12, millisecond: 500))
        XCTAssertEqual(persisted.last, ["09:05:10.000 a", "09:05:11.000 b", "09:05:12.500 c"])

        DeleteKeyTrace.record("d", now: traceDate(second: 13))
        XCTAssertEqual(persisted.count, 2)
        DeleteKeyTrace.persistNow()
        XCTAssertEqual(persisted.count, 3, "閉じるときは間隔に関係なく書く")
        XCTAssertEqual(persisted.last?.last, "09:05:13.000 d")
        DeleteKeyTrace.persistNow()
        XCTAssertEqual(persisted.count, 3, "書いていない行が無ければ書かない")

        // 時計が戻ったときも書く(待つと戻った分だけ書かれない)
        DeleteKeyTrace.record("e", now: traceDate(second: 1))
        XCTAssertEqual(persisted.count, 4)
    }

    func testDeleteKeyTraceReplaceLinesKeepsNewestAndClears() {
        DeleteKeyTrace.resetForTesting()
        defer { DeleteKeyTrace.resetForTesting() }
        DeleteKeyTrace.replaceLines(with: (1...130).map { "古い\($0)" })
        XCTAssertEqual(DeleteKeyTrace.lines.count, 120)
        XCTAssertEqual(DeleteKeyTrace.lines.first, "古い11")
        // アプリの[消す]で共有設定が空になった後に表示されたら、残っていた行も捨てる
        DeleteKeyTrace.replaceLines(with: [])
        XCTAssertEqual(DeleteKeyTrace.lines, [])
    }

    func testSwitchInputModeResetsTransientState() {
        let state = makeState(
            inputMode: .kana,
            diacriticMode: .dakuten,
            latinShiftState: .on,
            lastLatinShiftTapAt: Date(timeIntervalSinceReferenceDate: 10),
            emojiInputSubmode: .kaomoji,
            spaceToastText: "écritu",
            spaceToastOpacity: 1
        )

        let next = KeyboardModeTransition.switchInputMode(state, to: .number)

        XCTAssertEqual(next.inputMode, .number)
        XCTAssertEqual(next.diacriticMode, .none)
        XCTAssertEqual(next.latinShiftState, .off)
        XCTAssertNil(next.lastLatinShiftTapAt)
        XCTAssertEqual(next.emojiInputSubmode, .emoji)
        XCTAssertNil(next.spaceToastText)
        XCTAssertEqual(next.spaceToastOpacity, 0)
    }

    func testSelectModifierTogglesKanaSpecificModes() {
        let initial = makeState(inputMode: .kana)

        let dakutenOn = KeyboardModeTransition.selectModifier("゛", state: initial)
        XCTAssertEqual(dakutenOn.diacriticMode, .dakuten)

        let dakutenOff = KeyboardModeTransition.selectModifier("゛", state: dakutenOn)
        XCTAssertEqual(dakutenOff.diacriticMode, .none)

        let katakana = KeyboardModeTransition.selectModifier("カ", state: initial)
        XCTAssertEqual(katakana.kanaCharacterMode, .katakana)

        let hiragana = KeyboardModeTransition.selectModifier("ひ", state: katakana)
        XCTAssertEqual(hiragana.kanaCharacterMode, .hiragana)
    }

    func testSelectModifierModeSwitches() {
        let kana = makeState(inputMode: .kana)
        XCTAssertEqual(
            KeyboardModeTransition.selectModifier("123", state: kana).inputMode,
            .number
        )

        let number = makeState(inputMode: .number)
        XCTAssertEqual(
            KeyboardModeTransition.selectModifier("abc", state: number).inputMode,
            .latin
        )

        let latin = makeState(inputMode: .latin)
        XCTAssertEqual(
            KeyboardModeTransition.selectModifier("かな", state: latin).inputMode,
            .kana
        )
    }

    func testSelectModifierIgnoresKanaSpecificSelectionOutsideKanaMode() {
        let latin = makeState(inputMode: .latin, diacriticMode: .none, kanaCharacterMode: .hiragana)

        let afterDakuten = KeyboardModeTransition.selectModifier("゛", state: latin)
        XCTAssertEqual(afterDakuten.diacriticMode, .none)

        let afterKanaToggle = KeyboardModeTransition.selectModifier("カ", state: latin)
        XCTAssertEqual(afterKanaToggle.kanaCharacterMode, .hiragana)
    }

    func testEnterEmojiAndKaomojiModes() {
        let state = makeState(inputMode: .kana)

        let kaomoji = KeyboardModeTransition.enterKaomojiMode(from: state)
        XCTAssertEqual(kaomoji.inputMode, .emoji)
        XCTAssertEqual(kaomoji.emojiInputSubmode, .kaomoji)

        let symbols = KeyboardModeTransition.enterSymbolsMode(from: kaomoji)
        XCTAssertEqual(symbols.inputMode, .emoji)
        XCTAssertEqual(symbols.emojiInputSubmode, .symbols)

        let emoji = KeyboardModeTransition.enterEmojiMode(from: symbols)
        XCTAssertEqual(emoji.inputMode, .emoji)
        XCTAssertEqual(emoji.emojiInputSubmode, .emoji)
    }

    func testFinishCommitConsumesOneShotStates() {
        let kanaState = makeState(inputMode: .kana, diacriticMode: .smallKana)
        let kanaNext = KeyboardModeTransition.finishCommit("ぁ", state: kanaState)
        XCTAssertEqual(kanaNext.diacriticMode, .none)

        let latinShiftOn = makeState(inputMode: .latin, latinShiftState: .on)
        let latinAfterLetter = KeyboardModeTransition.finishCommit("a", state: latinShiftOn)
        XCTAssertEqual(latinAfterLetter.latinShiftState, .off)

        let latinAfterDigit = KeyboardModeTransition.finishCommit("1", state: latinShiftOn)
        XCTAssertEqual(latinAfterDigit.latinShiftState, .on)

        let latinLocked = makeState(inputMode: .latin, latinShiftState: .locked)
        let latinLockedAfterLetter = KeyboardModeTransition.finishCommit("a", state: latinLocked)
        XCTAssertEqual(latinLockedAfterLetter.latinShiftState, .locked)
    }

    func testLatinShiftTapTransitionAndDoubleTapLock() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000)
        let latin = makeState(inputMode: .latin, latinShiftState: .off)

        let singleTap = KeyboardModeTransition.handleLatinShiftTap(
            latin,
            now: t0,
            doubleTapThreshold: 0.32
        )
        XCTAssertEqual(singleTap.latinShiftState, .on)
        XCTAssertEqual(singleTap.lastLatinShiftTapAt, t0)

        let doubleTap = KeyboardModeTransition.handleLatinShiftTap(
            singleTap,
            now: t0.addingTimeInterval(0.2),
            doubleTapThreshold: 0.32
        )
        XCTAssertEqual(doubleTap.latinShiftState, .locked)
        XCTAssertNil(doubleTap.lastLatinShiftTapAt)

        let tapWhenLocked = KeyboardModeTransition.handleLatinShiftTap(
            doubleTap,
            now: t0.addingTimeInterval(1.0),
            doubleTapThreshold: 0.32
        )
        XCTAssertEqual(tapWhenLocked.latinShiftState, .off)
        XCTAssertNil(tapWhenLocked.lastLatinShiftTapAt)
    }

    func testLatinShiftLongPressRequiresLatinMode() {
        let kanaState = makeState(inputMode: .kana, latinShiftState: .off)
        XCTAssertEqual(
            KeyboardModeTransition.handleLatinShiftLongPress(kanaState).latinShiftState,
            .off
        )

        let latinState = makeState(inputMode: .latin, latinShiftState: .off)
        let locked = KeyboardModeTransition.handleLatinShiftLongPress(latinState)
        XCTAssertEqual(locked.latinShiftState, .locked)
        XCTAssertNil(locked.lastLatinShiftTapAt)
    }

    func testPostfixModifierConvertsHiraganaCharacter() {
        let dakuten = FlickKanaLayout.postfixModifiedCharacter(from: "か", mode: .dakuten)
        XCTAssertEqual(dakuten, "が")

        let handakuten = FlickKanaLayout.postfixModifiedCharacter(from: "は", mode: .handakuten)
        XCTAssertEqual(handakuten, "ぱ")

        let smallKana = FlickKanaLayout.postfixModifiedCharacter(from: "つ", mode: .smallKana)
        XCTAssertEqual(smallKana, "っ")
    }

    func testPostfixModifierConvertsKatakanaCharacter() {
        let dakuten = FlickKanaLayout.postfixModifiedCharacter(from: "カ", mode: .dakuten)
        XCTAssertEqual(dakuten, "ガ")

        let handakuten = FlickKanaLayout.postfixModifiedCharacter(from: "ハ", mode: .handakuten)
        XCTAssertEqual(handakuten, "パ")

        let smallKana = FlickKanaLayout.postfixModifiedCharacter(from: "ツ", mode: .smallKana)
        XCTAssertEqual(smallKana, "ッ")
    }

    func testPostfixModifierReturnsNilWhenUnsupported() {
        XCTAssertNil(FlickKanaLayout.postfixModifiedCharacter(from: "ん", mode: .dakuten))
        XCTAssertNil(FlickKanaLayout.postfixModifiedCharacter(from: "A", mode: .smallKana))
        XCTAssertNil(FlickKanaLayout.postfixModifiedCharacter(from: "か", mode: .none))
    }

    func testPostModifierButtonStateClassificationByPreviousCharacter() {
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: nil), .kaomoji)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "あ"), .smallKana)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "う"), .smallKana)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "つ"), .smallKana)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "ゃ"), .kaomoji)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "ぁ"), .kaomoji)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "ぅ"), .dakuten)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "っ"), .dakuten)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "か"), .dakuten)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "さ"), .dakuten)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "は"), .dakuten)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "ば"), .handakuten)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "な"), .kaomoji)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "ん"), .kaomoji)
    }

    func testPostModifierButtonStateClassificationSupportsKatakana() {
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "ッ"), .dakuten)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "ャ"), .kaomoji)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "バ"), .handakuten)
        XCTAssertEqual(FlickKanaLayout.postModifierButtonState(contextBeforeInput: "ン"), .kaomoji)
    }

    func testPostfixModifierByButtonStateSupportsSecondTapProgression() {
        XCTAssertEqual(
            FlickKanaLayout.postfixModifiedCharacter(from: "う", for: .smallKana),
            "ぅ"
        )
        XCTAssertEqual(
            FlickKanaLayout.postfixModifiedCharacter(from: "ぅ", for: .dakuten),
            "ゔ"
        )
        XCTAssertEqual(
            FlickKanaLayout.postfixModifiedCharacter(from: "つ", for: .smallKana),
            "っ"
        )
        XCTAssertEqual(
            FlickKanaLayout.postfixModifiedCharacter(from: "っ", for: .dakuten),
            "づ"
        )
        XCTAssertEqual(
            FlickKanaLayout.postfixModifiedCharacter(from: "は", for: .dakuten),
            "ば"
        )
        XCTAssertEqual(
            FlickKanaLayout.postfixModifiedCharacter(from: "ば", for: .handakuten),
            "ぱ"
        )
    }

    func testPostfixModifierByButtonStateConvertsKatakana() {
        XCTAssertEqual(
            FlickKanaLayout.postfixModifiedCharacter(from: "ウ", for: .smallKana),
            "ゥ"
        )
        XCTAssertEqual(
            FlickKanaLayout.postfixModifiedCharacter(from: "ッ", for: .dakuten),
            "ヅ"
        )
        XCTAssertEqual(
            FlickKanaLayout.postfixModifiedCharacter(from: "バ", for: .handakuten),
            "パ"
        )
    }

    func testPostfixModifierByButtonStateReturnsNilForKaomoji() {
        XCTAssertNil(FlickKanaLayout.postfixModifiedCharacter(from: "な", for: .kaomoji))
    }

    func testYaKeyRemapMatchesExpectedSymbolsPerDirectionProfile() {
        let ecrituYaKey = FlickKanaLayout.fiveByTwoRows[1][2]
        XCTAssertEqual(ecrituYaKey.center, "や")
        XCTAssertEqual(ecrituYaKey.up, "『")
        XCTAssertEqual(ecrituYaKey.right, "ゆ")
        XCTAssertEqual(ecrituYaKey.left, "』")
        XCTAssertEqual(ecrituYaKey.down, "よ")

        let appleYaKey = ecrituYaKey.remapped(for: .littlebear)
        XCTAssertEqual(appleYaKey.center, "や")
        XCTAssertEqual(appleYaKey.left, "『")
        XCTAssertEqual(appleYaKey.up, "ゆ")
        XCTAssertEqual(appleYaKey.right, "』")
        XCTAssertEqual(appleYaKey.down, "よ")
    }

    // 4000(ユーザ指定): 数字 clavier の 1 段めは、シフトで上付き数字(以前は漢数字)、長押しで下付き数字
    func testClavierDigitRowShiftSuperscriptAndLongPressSubscript() {
        let shifted = FlickKanaLayout.numberRows(for: .ecritu, layoutMode: .clavier, isShifted: true)
        XCTAssertEqual(shifted.first?.map(\.center), ["¹", "²", "³", "⁴", "⁵", "⁶", "⁷", "⁸", "⁹", "⁰"])
        let plain = FlickKanaLayout.numberRows(for: .ecritu, layoutMode: .clavier, isShifted: false)
        XCTAssertEqual(plain.first?.map(\.center), ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"])
        XCTAssertEqual(FlickKanaLayout.clavierLongPressCandidates(for: "2"), ["2", "₂"])
        XCTAssertEqual(FlickKanaLayout.clavierLongPressCandidates(for: "²"), ["²", "₂"])
        XCTAssertEqual(FlickKanaLayout.clavierLongPressCandidates(for: "0"), ["0", "₀"])
    }

    // 3950: 数字 clavier の記号キーの長押しの候補(ユーザ指定の割り当て)。先頭は元の記号
    func testClavierSymbolLongPressCandidates() {
        let expected: [String: [String]] = [
            "$": ["$", "€", "¥", "₽", "₩", "£"],
            "%": ["%", "‰"],
            "&": ["&", "§"],
            "=": ["=", "≈", "≠"],
            "/": ["/", "\\"],
            ".": [".", "…"],
            "-": ["-", "–", "—", "•"],
            "!": ["!", "¡"],
            "?": ["?", "¿"],
            // 3975: 『"』『'』の後ろは設定 F.3 で選んだ地域の引用符(キーが無いときはすべて。3976)を重ねずに
            "'": ["'", "`", "‹", "›", "‚", "‘", "’"],
            // 3977: フランスの内側 “ ” が二重の « » の直後に入る
            "\"": ["\"", "«", "»", "“", "”", "„"]
        ]
        // ポーランドの内側 « » も『"』に出る(3977)
        XCTAssertEqual(
            FlickKanaLayout.clavierLongPressCandidates(for: "\"", quotationStyles: [.poland, .sweden]),
            ["\"", "„", "”", "«", "»"]
        )
        XCTAssertEqual(
            FlickKanaLayout.clavierLongPressCandidates(for: "'", quotationStyles: [.germanyBooks]),
            ["'", "`", "›", "‹", "’"]
        )
        // どれも選ばないときも『'』のアポストロフィーは残る
        XCTAssertEqual(FlickKanaLayout.clavierLongPressCandidates(for: "\"", quotationStyles: []), ["\""])
        XCTAssertEqual(FlickKanaLayout.clavierLongPressCandidates(for: "'", quotationStyles: []), ["'", "`", "’"])
        // 永続値: キーが無ければ初期設定、空文字はどれも選ばない、並びは選んだ順でなく地域の順、知らない値は捨てる
        XCTAssertEqual(QuotationStyle.selection(rawValue: nil), QuotationStyle.allCases)
        XCTAssertEqual(QuotationStyle.selection(rawValue: ""), [])
        XCTAssertEqual(QuotationStyle.selection(rawValue: "sweden,unknown,france"), [.france, .sweden])
        for (key, candidates) in expected {
            XCTAssertEqual(FlickKanaLayout.clavierLongPressCandidates(for: key), candidates, key)
            XCTAssertEqual(candidates.first, key)
            XCTAssertEqual(Set(candidates).count, candidates.count, "\(key): 重複なし")
            // U+FF00〜U+FFEF の字(いわゆる全角の記号など)は使わない
            for scalar in candidates.joined().unicodeScalars {
                XCTAssertFalse((0xFF00...0xFFEF).contains(scalar.value), "\(key): U+\(String(scalar.value, radix: 16))")
            }
        }
        // 数字(1)は 4000 から下付き数字の長押しを持つ(testClavierDigitRowShiftSuperscriptAndLongPressSubscript)
        for key in ["#", "*", "+", ":", ";", ",", "@", "(", "~", "・", "…", ""] {
            XCTAssertEqual(FlickKanaLayout.clavierLongPressCandidates(for: key), [], key)
        }

        // 候補を持つ記号は、clavier の面に実際に並んでいる(アクション行の / . - は段の表に無いので除く)
        let plain = FlickKanaLayout.numberRows(for: .littlebear, layoutMode: .clavier).flatMap { $0 }.map(\.center)
        let shifted = FlickKanaLayout.numberRows(for: .littlebear, layoutMode: .clavier, isShifted: true).flatMap { $0 }.map(\.center)
        for key in ["$", "%", "&", "="] {
            XCTAssertTrue(plain.contains(key), key)
        }
        for key in ["!", "?", "'", "\""] {
            XCTAssertTrue(shifted.contains(key), key)
        }
    }

    // 3951: ラテン文字の QWERTY/AZERTY と数字 clavier の記号キー @ / . - は、上フリックで ? & , + (ユーザ指定)
    @MainActor
    func testTypewriterSymbolKeysFlickUp() {
        XCTAssertEqual(FlickKanaLayout.typewriterSymbolUpFlick(for: "@"), "?")
        XCTAssertEqual(FlickKanaLayout.typewriterSymbolUpFlick(for: "/"), "&")
        XCTAssertEqual(FlickKanaLayout.typewriterSymbolUpFlick(for: "."), ",")
        XCTAssertEqual(FlickKanaLayout.typewriterSymbolUpFlick(for: "-"), "+")
        // ほかの記号(横画面の _ と , 、数字 clavier のシフト中の ・ 〜 … ±)にはフリックが無い
        for symbol in ["_", ",", "・", "〜", "…", "±", "'", ""] {
            XCTAssertEqual(FlickKanaLayout.typewriterSymbolUpFlick(for: symbol), "", symbol)
        }

        let slash = FlickKanaLayout.typewriterSymbolKey("/")
        XCTAssertEqual(slash.center, "/")
        XCTAssertEqual(slash.output(for: .haut), "&")
        XCTAssertEqual(slash.output(for: .bas), "")
        XCTAssertEqual(slash.output(for: .gauche), "")
        XCTAssertEqual(slash.output(for: .droite), "")
        XCTAssertFalse(slash.usesProfileDependentGuideOrder, "上は物理的な上")
        // フリックの向きの流儀で並べ替えても、上は上のまま
        for profile in [FlickDirectionProfile.littlebear, .hanabi, .ecritu] {
            XCTAssertEqual(slash.remapped(for: profile).output(for: .haut), "&", "\(profile)")
        }

        // 横画面のラテン文字の「/」(段のキー)も同じ。「,」はフリックなし、「'」は今までどおり左フリックで ’
        let landscapeKeys = makeTestKeyboardRootView().landscapeLatinInlinePunctuationKeys
        XCTAssertEqual(landscapeKeys.map(\.center), [",", "/", "'"])
        XCTAssertEqual(landscapeKeys.map { $0.output(for: .haut) }, ["", "&", ""])
        XCTAssertEqual(landscapeKeys.last?.output(for: .gauche), "’")
    }

    // 3950: 長押しの候補を出すのは、ラテン文字の QWERTY/AZERTY(アクサン付き文字)と、数字の clavier(近い記号)だけ
    func testLongPressCandidatesDependOnInputModeAndLayout() {
        func candidates(
            _ center: String,
            _ inputMode: KeyboardInputMode,
            latin: LatinLayoutMode = .azerty,
            number: NumberLayoutMode = .clavier,
            shifted: Bool = false
        ) -> [String] {
            KeyboardRootView.longPressCandidates(
                center: center, inputMode: inputMode, latinLayoutMode: latin, numberLayoutMode: number, isShifted: shifted)
        }
        XCTAssertEqual(candidates("$", .number), ["$", "€", "¥", "₽", "₩", "£"])
        XCTAssertEqual(candidates("-", .number), ["-", "–", "—", "•"])
        // シフト中の面の記号はそのまま(大文字にしない)
        XCTAssertEqual(candidates("'", .number, shifted: true), ["'", "`", "‹", "›", "‚", "‘", "’"])
        // calculette / téléphone(clavier を選んでいても横画面や数字専用欄ではこちらになる)では出さない
        XCTAssertEqual(candidates("$", .number, number: .calculette), [])
        XCTAssertEqual(candidates("-", .number, number: .telephone), [])
        // ラテン文字・かなの面の同じ記号には出さない
        XCTAssertEqual(candidates("-", .latin), [])
        XCTAssertEqual(candidates("'", .latin, latin: .qwerty), [])
        XCTAssertEqual(candidates("!", .kana), [])
        // ラテン文字のアクサン付き文字は今までどおり(シフト中は大文字、3×3 には無い)
        XCTAssertEqual(candidates("n", .latin), ["n", "ñ", "ń", "ň", "ņ"])
        XCTAssertEqual(candidates("n", .latin, shifted: true), ["N", "Ñ", "Ń", "Ň", "Ņ"])
        XCTAssertEqual(candidates("n", .latin, latin: .flick), [])
        XCTAssertEqual(candidates("n", .number), [])
    }

    func testNumberOneDirectionalArrowsAreSameAcrossProfiles() {
        let appleOne = FlickKanaLayout.numberRows(for: .littlebear, layoutMode: .telephone)[0][0]
        let ecrituOne = FlickKanaLayout.numberRows(for: .ecritu, layoutMode: .telephone)[0][0]

        XCTAssertEqual(appleOne.up, ecrituOne.up)
        XCTAssertEqual(appleOne.right, ecrituOne.right)
        XCTAssertEqual(appleOne.left, ecrituOne.left)
        XCTAssertEqual(appleOne.down, ecrituOne.down)
    }

    func testDownGuideOrderUsesProfileSpecificDirectionOrderForStandardKeys() {
        let ecrituYa = FlickKanaLayout.kanaYaSet
        let appleYa = ecrituYa.remapped(for: .littlebear)

        XCTAssertEqual(
            ecrituYa.orderedDirectionalGuideTexts(for: .ecritu),
            ["『", "ゆ", "』", "よ"]
        )
        XCTAssertEqual(
            appleYa.orderedDirectionalGuideTexts(for: .littlebear),
            ["『", "ゆ", "』", "よ"]
        )
    }

    func testDownGuideOrderKeepsFixedOrderForExceptionKeys() {
        let appleOne = FlickKanaLayout.numberRows(for: .littlebear, layoutMode: .telephone)[0][0]
        let ecrituOne = FlickKanaLayout.numberRows(for: .ecritu, layoutMode: .telephone)[0][0]

        XCTAssertEqual(
            appleOne.orderedDirectionalGuideTexts(for: .littlebear),
            ["←", "↑", "→", "↓"]
        )
        XCTAssertEqual(
            ecrituOne.orderedDirectionalGuideTexts(for: .ecritu),
            ["←", "↑", "→", "↓"]
        )

        let dakutenKey = FlickKanaSet(
            label: "小",
            center: "小",
            up: "゛",
            right: "…",
            down: "゜",
            left: "カ",
            usesProfileDependentGuideOrder: false
        )

        XCTAssertEqual(
            dakutenKey.orderedDirectionalGuideTexts(for: .littlebear),
            ["カ", "゛", "…", "゜"]
        )
        XCTAssertEqual(
            dakutenKey.orderedDirectionalGuideTexts(for: .ecritu),
            ["カ", "゛", "…", "゜"]
        )
    }

    func testYaSecondaryBracketFlickOutputMap() {
        XCTAssertEqual(
            FlickKanaLayout.secondaryBracketFlickOutput(
                forPrimaryOutput: "『",
                verticalDirection: .haut
            ),
            "("
        )
        XCTAssertEqual(
            FlickKanaLayout.secondaryBracketFlickOutput(
                forPrimaryOutput: "『",
                verticalDirection: .bas
            ),
            "「"
        )
        XCTAssertEqual(
            FlickKanaLayout.secondaryBracketFlickOutput(
                forPrimaryOutput: "』",
                verticalDirection: .haut
            ),
            ")"
        )
        XCTAssertEqual(
            FlickKanaLayout.secondaryBracketFlickOutput(
                forPrimaryOutput: "』",
                verticalDirection: .bas
            ),
            "」"
        )
        XCTAssertNil(
            FlickKanaLayout.secondaryBracketFlickOutput(
                forPrimaryOutput: "ゆ",
                verticalDirection: .haut
            )
        )
    }

    // 3585: 『や』キーの括弧を「」にすると、1段目が 「/」、2 段階フリックの下が 『/』。他のキーの 「/」 には 2 段階フリックが無い
    func testYaBracketCornerStyle() {
        let corner = FlickKanaLayout.rows(for: .none, layoutMode: .fiveByTwo, profile: .ecritu, yaBracket: .corner)
        let ya = corner.flatMap { $0 }.first { $0.label == "や" }
        XCTAssertEqual(ya?.up, "「")
        XCTAssertEqual(ya?.left, "」")
        XCTAssertEqual(ya?.right, "ゆ")
        XCTAssertEqual(ya?.down, "よ")

        let double = FlickKanaLayout.rows(for: .none, layoutMode: .fiveByTwo, profile: .ecritu, yaBracket: .doubleCorner)
        XCTAssertEqual(double.flatMap { $0 }.first { $0.label == "や" }?.up, "『")

        let threeByThree = FlickKanaLayout.rows(for: .none, layoutMode: .threeByThreePlusWa, profile: .littlebear, yaBracket: .corner)
        let yaLittleBear = threeByThree.flatMap { $0 }.first { $0.label == "や" }?.remapped(for: .littlebear)
        XCTAssertEqual(yaLittleBear?.left, "「")
        XCTAssertEqual(yaLittleBear?.right, "」")

        func out(_ primary: String, _ vertical: FlickDirection, ya: Bool) -> String? {
            FlickKanaLayout.secondaryBracketFlickOutput(forPrimaryOutput: primary, verticalDirection: vertical, isYaKey: ya)
        }
        XCTAssertEqual(out("「", .bas, ya: true), "『")
        XCTAssertEqual(out("」", .bas, ya: true), "』")
        XCTAssertEqual(out("「", .haut, ya: true), "(")
        XCTAssertEqual(out("」", .haut, ya: true), ")")
        XCTAssertNil(out("「", .bas, ya: false))
        XCTAssertNil(out("」", .bas, ya: false))
        // 『』 の設定(既定)は従来どおり
        XCTAssertEqual(out("『", .bas, ya: true), "「")
        XCTAssertEqual(out("』", .bas, ya: true), "」")
    }

    func testWaSecondaryFlickOutputsForHistoricalKana() {
        // 案C(2026-08-31): を→下=ゐ、ー→下=ゑ、ん→下=〜
        XCTAssertEqual(
            FlickKanaLayout.secondaryBracketFlickOutput(forPrimaryOutput: "を", verticalDirection: .bas),
            "ゐ"
        )
        XCTAssertEqual(
            FlickKanaLayout.secondaryBracketFlickOutput(forPrimaryOutput: "ー", verticalDirection: .bas),
            "ゑ"
        )
        XCTAssertEqual(
            FlickKanaLayout.secondaryBracketFlickOutput(forPrimaryOutput: "ん", verticalDirection: .bas),
            "〜"
        )
        // 上方向には割り当てなし
        XCTAssertNil(FlickKanaLayout.secondaryBracketFlickOutput(forPrimaryOutput: "を", verticalDirection: .haut))
        XCTAssertNil(FlickKanaLayout.secondaryBracketFlickOutput(forPrimaryOutput: "ー", verticalDirection: .haut))
    }

    func testWaKeyAssignmentPerDirectionProfile() {
        // écritu方向: 母音方向(上=い段ゐ、下=お段を)、ー/んは1段のまま
        let ecritu = FlickKanaLayout.waSet(for: .none, profile: .ecritu)
        XCTAssertEqual(ecritu.up, "ゐ")
        XCTAssertEqual(ecritu.down, "を")
        XCTAssertEqual(ecritu.left, "ー")
        XCTAssertEqual(ecritu.right, "ん")
        // Apple方向: 従来の1段割り当てを無傷で維持
        let apple = FlickKanaLayout.waSet(for: .none, profile: .littlebear)
        XCTAssertEqual(apple.up, "ん")
        XCTAssertEqual(apple.down, "〜")
        XCTAssertEqual(apple.left, "を")
        XCTAssertEqual(apple.right, "ー")
        // remapped がわキーを二重変換しないこと(profile非依存フラグ)
        XCTAssertEqual(ecritu.remapped(for: .littlebear), ecritu)
        // 5×2 の rows にも同じセットが載ること。3×3+わ は わキーを rows に含まず
        // waSet() 経由で別置きする構成なので、rows 側に わ が無いことだけ確認する
        // hanabi方向: 1998年の Newton OS 版 Hanabi(中央=わ/右=を/上=ん/左=ー)。下は空いていたので 〜 を置く
        let hanabi = FlickKanaLayout.waSet(for: .none, profile: .hanabi)
        XCTAssertEqual(hanabi.up, "ん")
        XCTAssertEqual(hanabi.right, "を")
        XCTAssertEqual(hanabi.down, "〜")
        XCTAssertEqual(hanabi.left, "ー")
        // 2段階フリックは左右からしか起動しない。を→下=ゐ、ー→下=ゑ が出せること
        XCTAssertEqual(
            FlickKanaLayout.secondaryBracketFlickOutput(forPrimaryOutput: hanabi.right, verticalDirection: .bas), "ゐ")
        XCTAssertEqual(
            FlickKanaLayout.secondaryBracketFlickOutput(forPrimaryOutput: hanabi.left, verticalDirection: .bas), "ゑ")
        for profile in [FlickDirectionProfile.ecritu, .littlebear, .hanabi] {
            let rows = FlickKanaLayout.rows(for: .none, layoutMode: .fiveByTwo, profile: profile)
            let wa = rows.flatMap { $0 }.first { $0.label == "わ" }
            XCTAssertEqual(wa, FlickKanaLayout.waSet(for: .none, profile: profile), "profile=\(profile)")

            let threeByThree = FlickKanaLayout.rows(for: .none, layoutMode: .threeByThreePlusWa, profile: profile)
            XCTAssertNil(threeByThree.flatMap { $0 }.first { $0.label == "わ" })
        }
    }

    // 永続値は画面上の名前(hanabi / littlebear / écritu。3036)。旧値 apple / ecritu の読み替えは 3377 で撤去した
    func testFlickDirectionProfileStoredValues() {
        XCTAssertEqual(FlickDirectionProfile.littlebear.rawValue, "littlebear")
        XCTAssertEqual(FlickDirectionProfile.hanabi.rawValue, "hanabi")
        XCTAssertEqual(FlickDirectionProfile.ecritu.rawValue, "écritu")
        XCTAssertNil(FlickDirectionProfile(rawValue: "apple"))
        XCTAssertNil(FlickDirectionProfile(rawValue: "ecritu"))
        XCTAssertEqual(FlickDirectionProfile(rawValue: "écritu"), .ecritu)
        // 合成形・分解形のどちらで保存されていても読める(Swift の文字列比較は正準等価)
        XCTAssertEqual(FlickDirectionProfile(rawValue: "e\u{0301}critu"), .ecritu)
        XCTAssertEqual(FlickDirectionProfile(rawValue: "littlebear"), .littlebear)
        XCTAssertNil(FlickDirectionProfile(rawValue: "style-i"))
    }

    // 3方式の母音配置(3010)。écritu式=上い/右う/左え/下お、littlebear式=左い/上う/右え/下お、
    // hanabi式=右い/下う/左え/上お。ガイド文字の並びも五十音順に見えること
    func testFlickDirectionProfilesPlaceVowelsAsDocumented() {
        let base = FlickKanaLayout.fiveByTwoRows[0][0]
        XCTAssertEqual(base.center, "あ")

        let ecritu = base.remapped(for: .ecritu)
        XCTAssertEqual([ecritu.up, ecritu.right, ecritu.left, ecritu.down], ["い", "う", "え", "お"])

        let apple = base.remapped(for: .littlebear)
        XCTAssertEqual([apple.left, apple.up, apple.right, apple.down], ["い", "う", "え", "お"])

        let hanabi = base.remapped(for: .hanabi)
        XCTAssertEqual([hanabi.right, hanabi.down, hanabi.left, hanabi.up], ["い", "う", "え", "お"])

        for profile in [FlickDirectionProfile.ecritu, .littlebear, .hanabi] {
            XCTAssertEqual(
                base.remapped(for: profile).orderedDirectionalGuideTexts(for: profile),
                ["い", "う", "え", "お"],
                "profile=\(profile)"
            )
        }
    }

    func testYaKeyAssignmentMatchesBetweenFiveByTwoAndThreeByThreePlusWa() {
        let fiveByTwoYa = FlickKanaLayout.fiveByTwoRows[1][2]
        let threeByThreeYa = FlickKanaLayout.threeByThreePlusWaRows[2][1]

        XCTAssertEqual(fiveByTwoYa.center, "や")
        XCTAssertEqual(threeByThreeYa.center, "や")
        XCTAssertEqual(fiveByTwoYa, threeByThreeYa)
        XCTAssertEqual(fiveByTwoYa.up, "『")
        XCTAssertEqual(fiveByTwoYa.right, "ゆ")
        XCTAssertEqual(fiveByTwoYa.left, "』")
        XCTAssertEqual(fiveByTwoYa.down, "よ")
    }

    private func makeState(
        inputMode: KeyboardInputMode = .kana,
        diacriticMode: DiacriticMode = .none,
        kanaCharacterMode: KanaCharacterMode = .hiragana,
        latinShiftState: LatinShiftState = .off,
        lastLatinShiftTapAt: Date? = nil,
        emojiInputSubmode: EmojiInputSubmode = .emoji,
        spaceToastText: String? = nil,
        spaceToastOpacity: Double = 0
    ) -> KeyboardModeTransitionState {
        KeyboardModeTransitionState(
            inputMode: inputMode,
            diacriticMode: diacriticMode,
            kanaCharacterMode: kanaCharacterMode,
            latinShiftState: latinShiftState,
            lastLatinShiftTapAt: lastLatinShiftTapAt,
            emojiInputSubmode: emojiInputSubmode,
            spaceToastText: spaceToastText,
            spaceToastOpacity: spaceToastOpacity
        )
    }
    // 基本記号の並びは 共通記号(りんごマーク・矢印・和文括弧) → 図形 → ASCII/JIS の順。
    // 使用頻度の高いものを手前に置くというユーザー指定(2600)。以前は ASCII が先頭で、
    // 共通記号は各並び(ASCII/EBCDIC/ANSI)の配列末尾に埋め込まれていた。
    // 中黒と矢印の間に 〃々〆〒(3726、ユーザ指定)
    func testBasicCommonSymbolsPutDittoIterationShimeAndPostalMarkAfterNakaguro() {
        let common = KeyboardRootView.SymbolCategory.basicSymbolsCommon
        let start = common.firstIndex(of: "・")
        XCTAssertEqual(start.map { Array(common[$0..<min(common.count, $0 + 6)]) }, ["・", "〃", "々", "〆", "〒", "←"])
    }

    // 4035(ユーザ指定): 電気 は 音楽記号 の次、囲み文字 の前。保存値は既存をずらさず 8。
    // オーム記号 U+2126 は Swift では Ω(U+03A9)と同じ字になるので、説明はコードポイントで引き分ける
    func testElectricCategoryFollowsMusic4035() {
        let cases = KeyboardRootView.SymbolCategory.allCases
        XCTAssertEqual(cases.firstIndex(of: .electric), cases.firstIndex(of: .music).map { $0 + 1 })
        XCTAssertEqual(cases.last, .enclosed)
        XCTAssertEqual(KeyboardRootView.SymbolCategory.electric.rawValue, 8)
        XCTAssertEqual(Set(cases.map(\.rawValue)).count, cases.count)
        let symbols = KeyboardRootView.SymbolCategory.electric.symbols(basicOrder: .ascii, temperatureUnit: .celsius)
        XCTAssertEqual(symbols.count, 21)
        XCTAssertEqual(KeyboardRootView.SymbolCategory.electricSections.map(\.count), [9, 5, 7])
        XCTAssertEqual(SymbolUnicodeNames.inspectText(for: "\u{2126}"), "U+2126\nSYMBOLE OHM\nオーム記号")
        XCTAssertEqual(SymbolUnicodeNames.inspectText(for: "\u{03A9}")?.components(separatedBy: "\n").last, "ギリシャ文字のオメガ(オーム)")
    }

    // 4035(ユーザ指定): iPad は記号のカテゴリーのタブを全部 1 画面に収める。iPhone は 7 つ分の幅のまま
    func testPadShowsAllSymbolCategoryTabs4035() {
        XCTAssertEqual(KeyboardRootView.symbolCategoryTabCount(usesPadLayout: true), KeyboardRootView.SymbolCategory.allCases.count)
        XCTAssertEqual(KeyboardRootView.symbolCategoryTabCount(usesPadLayout: false), 7)
    }

    // 3973: 記号モードのどの字にも長押しの説明(コードポイント・フランス語の正式名・日本語)がある
    func testEverySymbolHasInspectDescription() {
        for category in KeyboardRootView.SymbolCategory.allCases {
            for order in [KeyboardRootView.BasicSymbolOrder.ascii, .ebcdic, .ansi] {
                for unit in [TemperatureUnitPreference.celsius, .fahrenheit] {
                    for symbol in category.symbols(basicOrder: order, temperatureUnit: unit) {
                        let lines = SymbolUnicodeNames.inspectText(for: symbol)?.components(separatedBy: "\n") ?? []
                        // 引用符の組のキー(開き‸閉じ)は開きと閉じの説明を 1 行あけて別々に(3976)
                        // フランスの « » は細い空白の説明も挟む(3977)ので、印以外の字の種類の数だけ
                        let parts = symbol.contains("‸") ? Set(symbol.filter { $0 != "‸" }).count : 1
                        XCTAssertEqual(lines.count, 3 * parts + (parts - 1), "説明が無い: \(symbol) category=\(category)")
                    }
                }
            }
        }
        XCTAssertEqual(SymbolUnicodeNames.inspectText(for: "„"), "U+201E\nGUILLEMET-VIRGULE DOUBLE INFÉRIEUR\n下付き二重引用符")
        XCTAssertEqual(SymbolUnicodeNames.inspectText(for: "€", leading: "EUR"), "U+20AC  EUR\nSYMBOLE EURO\nユーロ記号")
        XCTAssertEqual(SymbolUnicodeNames.inspectText(for: "N°")?.components(separatedBy: "\n").first, "U+004E U+00B0")
        XCTAssertEqual(SymbolUnicodeNames.inspectText(for: "\u{1D11E}")?.components(separatedBy: "\n").first, "U+1D11E")
        // 表に無い字は通貨コード等だけ(無ければ説明なし)
        XCTAssertNil(SymbolUnicodeNames.inspectText(for: "あ"))
        XCTAssertEqual(SymbolUnicodeNames.inspectText(for: "あ", leading: "X"), "X")
    }

    func testBasicSymbolSectionsAreOrderedCommonShapesThenPunctuation() {
        let common = KeyboardRootView.SymbolCategory.basicSymbolsCommon
        let shapes = KeyboardRootView.SymbolCategory.basicSymbolsExtras

        let orders: [KeyboardRootView.BasicSymbolOrder] = [.ascii, .ebcdic, .ansi]
        for order in orders {
            let symbols = KeyboardRootView.SymbolCategory.basic.symbols(
                basicOrder: order,
                temperatureUnit: .celsius
            )
            XCTAssertEqual(
                Array(symbols.prefix(common.count)),
                common,
                "共通記号が先頭でない order=\(order)"
            )
            XCTAssertEqual(
                Array(symbols.dropFirst(common.count).prefix(shapes.count)),
                shapes,
                "図形が2番目でない order=\(order)"
            )
            // 末尾は数字 clavier から持ってきた記号(3971)。… と 〜 はかな入力で出せるので入れない
            let fromClavier = KeyboardRootView.SymbolCategory.basicSymbolsFromNumberClavier
            XCTAssertEqual(fromClavier, ["–", "—", "•", "§", "¡", "¿"])
            // 括る記号は括弧のカテゴリーへ。„ と組む ‚ も(3972)
            XCTAssertFalse(symbols.contains("„") || symbols.contains("‚"), "下付きの引用符が基本記号にある order=\(order)")
            let brackets = KeyboardRootView.SymbolCategory.brackets.symbols(basicOrder: order, temperatureUnit: .celsius)
            XCTAssertTrue(brackets.contains("„‸“") && brackets.contains("‚‸‘"), "下付きの引用符が括弧のカテゴリーに無い")
            // 3975: 括弧の後ろに、設定 F.3 で選んだ地域の組(二重の開き・閉じ、一重の開き・閉じ)が地域の順に並ぶ。
            // 欧文の引用符は括弧の表には入れない
            let bracketOnly = KeyboardRootView.SymbolCategory.bracketSymbols
            XCTAssertEqual(Array(brackets.prefix(bracketOnly.count)), bracketOnly)
            XCTAssertEqual(
                Array(brackets.dropFirst(bracketOnly.count)),
                // 3976: 開きと閉じを両方打って間へ戻るキー(開き‸閉じ)。初期設定(キーが無いとき)はすべての地域
                // 3977: 内側の組(フランス “ ”、ポーランド « »)と スウェーデン(書籍) » » › › を足す
                // フランスの « » は内側に細い空白 U+202F も入れる(3977)
                ["«\u{202F}‸\u{202F}»", "“‸”", "«‸»", "‹‸›", "„‸“", "‚‸‘", "»‸«", "›‸‹", "„‸”", "‚‸’", "«‸»", "”‸”", "’‸’", "»‸»", "›‸›", "“‸”", "‘‸’"]
            )
            for quote in ["“", "”", "‘", "’", "«", "»", "‹", "›", "„", "‚"] {
                XCTAssertFalse(bracketOnly.contains(quote), quote)
            }
            let polishSwedish = KeyboardRootView.SymbolCategory.brackets.symbols(
                basicOrder: order, temperatureUnit: .celsius,
                quotationStyles: [.poland, .sweden]
            )
            XCTAssertEqual(Array(polishSwedish.dropFirst(bracketOnly.count)), ["„‸”", "‚‸’", "«‸»", "”‸”", "’‸’"])
            XCTAssertEqual(ShortcutCursorMarker.placement(for: "„‸“").insertedText, "„“")
            XCTAssertEqual(ShortcutCursorMarker.placement(for: "„‸“").cursorOffsetFromEnd, 1)
            // フランス: « と » の内側に細い空白を入れ、カーソルは 2 つの空白の間(3977)
            let frenchKey = QuotationStyle.france.pairKeys[0]
            XCTAssertEqual(ShortcutCursorMarker.placement(for: frenchKey).insertedText, "«\u{202F}\u{202F}»")
            XCTAssertEqual(ShortcutCursorMarker.placement(for: frenchKey).cursorOffsetFromEnd, 2)
            XCTAssertEqual(
                SymbolUnicodeNames.inspectText(for: frenchKey)?.components(separatedBy: "\n\n").map { $0.components(separatedBy: "\n")[0] },
                ["U+00AB", "U+202F", "U+00BB"]
            )
            // スイスの « » には空白を入れない
            XCTAssertEqual(QuotationStyle.switzerland.pairKeys[0], "«‸»")
            XCTAssertEqual(
                SymbolUnicodeNames.inspectText(for: "„‸“"),
                "U+201E\nGUILLEMET-VIRGULE DOUBLE INFÉRIEUR\n下付き二重引用符\n\n"
                    + (SymbolUnicodeNames.inspectText(for: "“") ?? "")
            )
            let none = KeyboardRootView.SymbolCategory.brackets.symbols(
                basicOrder: order, temperatureUnit: .celsius, quotationStyles: []
            )
            XCTAssertEqual(none, bracketOnly)
            XCTAssertEqual(Array(symbols.suffix(fromClavier.count)), fromClavier, "clavier の記号が末尾でない order=\(order)")
            let punctuation = Array(symbols.dropFirst(common.count + shapes.count).dropLast(fromClavier.count))
            XCTAssertFalse(punctuation.isEmpty, "ASCII/JIS が空 order=\(order)")
            XCTAssertTrue(punctuation.allSatisfy { !fromClavier.contains($0) }, "約物に clavier の記号が混ざっている order=\(order)")
            // 約物セクションに共通記号や図形が混ざっていないこと
            XCTAssertTrue(
                punctuation.allSatisfy { !common.contains($0) && !shapes.contains($0) },
                "約物セクションに他の群が混ざっている order=\(order) punctuation=\(punctuation)"
            )
        }
    }

    // 顔文字パネルの分類カテゴリーの表示順(2026-09-02)。設定アプリの選択肢
    // (App/SettingsModels.swift KaomojiCategoryChoice、別ターゲットなので直接参照不可)は
    // この並びを写している。導入時から設定側だけ辞書の反復順になっており食い違っていたので、
    // ここで並びを固定し、変えるときは設定側も同時に直す合図にする。
    // 3997(ユーザ指定): 顔文字に和文の空白 U+3000 を入れない。いわゆる半角の空白 2 つにする(Mac 版と揃える)。
    // ソースの全文で見る(分類・読み・旧来の表のどれにも、キーボードの拡張側の別の一覧にも)
    func testKaomojiHasNoIdeographicSpace() throws {
        XCTAssertFalse(KaomojiCatalog.entries.contains { $0.contains("\u{3000}") })
        XCTAssertFalse(KaomojiCatalog.importedEntriesByReading.values.joined().contains { $0.contains("\u{3000}") })
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for file in ["KeyboardExtension/KaomojiCatalog.swift", "KeyboardExtension/KeyboardViewController.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(source.contains("\u{3000}"), file)
        }
        XCTAssertTrue(KaomojiCatalog.entries.contains("(  oдo)"))
    }

    func testKaomojiDisplayCategoryOrderIsStable() {
        XCTAssertEqual(
            KaomojiCatalog.displayCategoryOrder,
            ["etincelles", "amour", "rire", "kawaii", "timide", "panique", "decu", "triste", "colere", "surprise", "dodo",
             "coucou", "excite", "action", "bizarre", "heros", "special"]
        )
        // 表示順に載っている分類は全て実データに存在すること(誤字で並びから落ちるのを防ぐ)
        let imported = Set(KaomojiCatalog.importedCategoryOrder)
        for name in KaomojiCatalog.displayCategoryOrder {
            XCTAssertTrue(imported.contains(name), "\(name) が importedEntriesByCategory に無い")
        }
        // 逆に、実データにあって表示順に載っていない分類が無いこと(新分類の追加漏れを検知)
        XCTAssertEqual(
            Set(KaomojiCatalog.displayCategoryOrder), imported,
            "表示順に載っていない分類: \(imported.subtracting(KaomojiCatalog.displayCategoryOrder))"
        )
    }

    // 3724: きらめき(etincelles)と 愛(amour)は、ユーザが人気の順に並べたファイル(tmp/kaomoji_kirakira.txt /
    // tmp/kaomoji_heart.txt)の順。読みの きらきら/はーと の検索も同じ順。キラキラの顔文字は 特殊 から きらめき へ移した
    func testKaomojiSparkleAndHeartCategoriesKeepHandSortedOrder() {
        let byCategory = KaomojiCatalog.importedEntriesByCategory
        XCTAssertEqual(Array((byCategory["etincelles"] ?? []).prefix(3)), ["(⊙ꇴ⊙)", "(✦ ﹏ ✦)♡", "◝✩"])
        XCTAssertEqual(Array((byCategory["amour"] ?? []).prefix(3)), ["(♡⩊♡)", "♡( ˘ ³˘)", "♥‿♥"])
        XCTAssertEqual(Array((KaomojiCatalog.importedEntriesByReading["きらきら"] ?? []).prefix(3)), ["(⊙ꇴ⊙)", "(✦ ﹏ ✦)♡", "◝✩"])
        XCTAssertEqual(Array((KaomojiCatalog.importedEntriesByReading["はーと"] ?? []).prefix(3)), ["(♡⩊♡)", "♡( ˘ ³˘)", "♥‿♥"])
        for moved in ["☆彡", "☆ミ", "(-ω☆)キラリ", "(-д☆)キラッ", "(*^▽^)/★*☆"] {
            XCTAssertFalse((byCategory["special"] ?? []).contains(moved), moved)
            XCTAssertTrue((byCategory["etincelles"] ?? []).contains(moved), moved)
        }
        // 文字化け(U+FFFD)・ゼロ幅の字・いわゆる全角の範囲(U+FF00〜FFEF)を含む顔文字が無いこと
        let forbidden: (Unicode.Scalar) -> Bool = { scalar in
            scalar.value == 0xFFFD || (0x200B...0x200D).contains(scalar.value) || scalar.value == 0x2060
                || scalar.value == 0xFEFF || (0xFF00...0xFFEF).contains(scalar.value)
        }
        for face in Set(byCategory.values.joined()) where face.unicodeScalars.contains(where: forbidden) {
            XCTFail("使えない字を含む顔文字: \(face) \(face.unicodeScalars.map { String($0.value, radix: 16) })")
        }
    }

    // リットルは単位ドラムに収録され、接頭辞と組んで hL・cL・mL が作れること。
    func testLitreUnitIsAvailableWithPrefixes() {
        let litre = SIUnitCatalog.siNamed.first { $0.symbol == "L" }
        XCTAssertNotNil(litre, "単位ドラムにリットルが無い")
        XCTAssertEqual(litre?.reading, "リットル")

        // ワインで使う hL・cL・mL の接頭辞が揃っていること。
        for prefix in ["h", "c", "m"] {
            XCTAssertTrue(
                SIUnitCatalog.prefixes.contains { $0.symbol == prefix },
                "接頭辞 \(prefix) が無く \(prefix)L が作れない"
            )
        }
    }

    // 表示用グリフ(l / ℓ)への置換は大文字 L の単純置換で行うため、
    // 記号に大文字 L を含む単位はリットルただ1つでなければならない。
    // ここが破れると、新しく足した単位の L まで一緒に置換されて壊れる。
    func testCapitalLIsUsedOnlyByLitre() {
        let allUnits = SIUnitCatalog.siBase + SIUnitCatalog.siDerived + SIUnitCatalog.siNamed
        let withCapitalL = allUnits.filter { $0.symbol.contains("L") }
        XCTAssertEqual(
            withCapitalL.map(\.symbol), ["L"],
            "大文字 L を含む単位がリットル以外にある。単純置換が壊れる: \(withCapitalL.map(\.symbol))"
        )

        // 接頭辞側にも大文字 L があってはならない(prefix + symbol を一括置換するため)。
        XCTAssertTrue(
            SIUnitCatalog.prefixes.allSatisfy { !$0.symbol.contains("L") },
            "接頭辞に大文字 L がある"
        )
    }
}

// 個体の解放検査(3107): 実機で KeyboardViewController が閉じたあとも 22 体、最長 14 時間 retain=5 で残っていた
// (2026-09-19 のログ)。表示→非表示→参照を捨てる の後に deinit するかを Mac で直接見る。
// 解放されなければプロセス内(écritu 側)に掴んでいるものがある
final class KeyboardViewControllerLifecycleTests: XCTestCase {
    // 3985: 同じプロセスの 2 つの個体が交互に診断ログを書いても、どちらの行も残る。以前は個体ごとに写しを持ち、
    // 保存のたびに共有設定を自分の写しで上書きしていたので、片方の保存でもう片方の行が消えていた
    // (テスター実機のログで 25 分ぶんが丸ごと無かった)
    @MainActor
    func testDiagnosticsLogKeepsLinesFromEveryControllerInProcess() throws {
        var first: KeyboardViewController? = KeyboardViewController()
        var second: KeyboardViewController? = KeyboardViewController()
        guard let defaults = first?.sharedDefaults else {
            throw XCTSkip("App Group の UserDefaults が無い")
        }
        let key = KeyboardViewController.SharedDefaultsKeys.keyboardDiagnosticsLogLines
        let previous = defaults.object(forKey: key)
        defer {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
            let store = DiagnosticsLogStore.shared
            store.lock.withLock {
                store.textBuffer = nil
                store.lineCount = 0
                store.isDirty = false
            }
        }
        // ほかのテストが残したバッファーを捨て、空の共有設定から始める
        first?.persistBufferedKeyboardDiagnostics()
        KeyboardViewController.diagnosticsWriteQueue.sync {}
        defaults.removeObject(forKey: key)
        let store = DiagnosticsLogStore.shared
        store.lock.withLock {
            store.textBuffer = nil
            store.lineCount = 0
            store.isDirty = false
        }

        first?.appendKeyboardDiagnosticsLog("個体1の行 3985a")
        second?.appendKeyboardDiagnosticsLog("個体2の行 3985b")
        first?.appendKeyboardDiagnosticsLog("個体1の行 3985c")
        // 個体1だけが保存する(以前はここで 個体1 の写し[a, c]が書かれ、b が消えた)
        first?.persistBufferedKeyboardDiagnostics()
        KeyboardViewController.diagnosticsWriteQueue.sync {}

        let stored = first?.diagnosticsLogLines(from: defaults) ?? []
        let markers = stored.compactMap { line in
            ["3985a", "3985b", "3985c"].first { line.contains($0) }
        }
        XCTAssertEqual(markers, ["3985a", "3985b", "3985c"])

        first = nil
        second = nil
        // 個体の deinit が張るスパイク窓(1.2 秒)を、次のテスト(MemoryForensicsTests の窓計数)へ漏らさない
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    }

    // 3985: フライトレコーダー(終了直前 6 秒のイベント列)も、2 つの個体が交互に記録して片方だけが保存しても
    // 両方の記録が残る(以前は個体ごとの列で上書きしていた)
    @MainActor
    func testFlightRecorderKeepsEventsFromEveryControllerInProcess() throws {
        var first: KeyboardViewController? = KeyboardViewController()
        var second: KeyboardViewController? = KeyboardViewController()
        guard let defaults = first?.sharedDefaults else {
            throw XCTSkip("App Group の UserDefaults が無い")
        }
        let key = KeyboardViewController.SharedDefaultsKeys.keyboardDiagnosticsFlightRecorderEvents
        let previous = defaults.object(forKey: key)
        let store = DiagnosticsLogStore.shared
        defer {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
            store.lock.withLock {
                store.flightEvents = nil
                store.flightIsDirty = false
            }
        }
        first?.persistBufferedKeyboardDiagnostics()
        defaults.removeObject(forKey: key)
        store.lock.withLock {
            store.flightEvents = nil
            store.flightIsDirty = false
            // 次の記録を間引かずすぐ保存させないよう、直前に保存したことにする(保存は最後の persist だけ)
            store.flightLastPersistedAt = Date().timeIntervalSince1970
        }

        first?.observeKeyboardDiagnosticsEvent("個体1の記録 3985a")
        second?.observeKeyboardDiagnosticsEvent("個体2の記録 3985b")
        first?.observeKeyboardDiagnosticsEvent("個体1の記録 3985c")
        first?.persistBufferedKeyboardDiagnostics()

        let stored = first?.flightRecorderEvents(from: defaults) ?? []
        let markers = stored.compactMap { item in
            ["3985a", "3985b", "3985c"].first { item.event.contains($0) }
        }
        XCTAssertEqual(markers, ["3985a", "3985b", "3985c"])

        first = nil
        second = nil
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    }

    // 診断ログの追記はメインと候補生成キューの両方から来る(初回変換の区間計測 e93b85ae)。
    // バッファーの切り詰め(320 行超)を同時に走らせると removeSubrange が範囲外で SIGTRAP
    // (実機 3106/3110 で 2 件、数時間放置→数文字打つと落ちる)。ロック下でなければここで落ちる。
    @MainActor
    func testDiagnosticsLogAppendIsSafeAcrossThreads() throws {
        var controllerHolder: KeyboardViewController? = KeyboardViewController()
        guard let controller = controllerHolder, controller.sharedDefaults != nil else {
            throw XCTSkip("App Group の UserDefaults が無い環境")
        }
        let group = DispatchGroup()
        let queues = (0..<4).map { DispatchQueue(label: "diag-race-\($0)") }
        for (index, queue) in queues.enumerated() {
            group.enter()
            queue.async {
                for i in 0..<1_500 {
                    controller.appendKeyboardDiagnosticsLog("競合試験 q\(index) #\(i) " + String(repeating: "x", count: 40))
                }
                group.leave()
            }
        }
        for i in 0..<1_500 {
            controller.appendKeyboardDiagnosticsLog("競合試験 main #\(i)")
        }
        XCTAssertEqual(group.wait(timeout: .now() + 60), .success)
        controller.persistBufferedKeyboardDiagnostics()
        XCTAssertLessThanOrEqual(DiagnosticsLogStore.shared.lock.withLock { DiagnosticsLogStore.shared.lineCount }, 320)
        controllerHolder = nil
        // 個体の deinit が張るスパイク窓(1.2 秒)を、次のテスト(MemoryForensicsTests の窓計数)へ漏らさない
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    }

    @MainActor
    func testControllerDeallocatesAfterDismissal() {
        weak var weakController: KeyboardViewController?
        weak var weakView: UIView?
        autoreleasepool {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
            let controller = KeyboardViewController()
            weakController = controller
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.loadViewIfNeeded()
            weakView = controller.view
            controller.beginAppearanceTransition(true, animated: false)
            controller.endAppearanceTransition()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
            window.rootViewController = nil
            window.isHidden = true
        }
        // 遅延実行(下線消し 900ms、bootstrap 2s、取り付け監視 5s)が [weak self] なら待たずに解放されるはずだが、
        // 強参照で握っている場合に区別できるよう 6 秒まで待つ
        let deadline = Date().addingTimeInterval(6)
        while weakController != nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertNil(weakController, "KeyboardViewController が閉じたあとも解放されない(retain=\(weakController.map { CFGetRetainCount($0) } ?? 0))")
        if let v = weakView {
            print("LIFECYCLE view alive retain=\(CFGetRetainCount(v)) window=\(v.window != nil) superview=\(v.superview != nil) subviews=\(v.subviews.count) constraints=\(v.constraints.count) sublayers=\(v.layer.sublayers?.count ?? 0) nextResponder=\(String(describing: v.next))")
            for c in v.constraints { print("LIFECYCLE constraint \(c)") }
            for sv in v.subviews { print("LIFECYCLE subview \(type(of: sv)) retain=\(CFGetRetainCount(sv))") }
        }
        // root の UIInputView はテストホスト(アプリ)の入力系に掴まれて残る(_UIInputViewContent ×2、retain=4)。
        // 実機の個体ごとの残留と同じ現象かは実機のメモリーグラフで確かめる。ここでは観察だけにして落とさない
        if weakView != nil {
            print("LIFECYCLE note: root UIInputView はコントローラー解放後も残る(テストホスト側の保持の可能性)")
        }
    }

    // 3741(ユーザ指定): 学習した確定の直後に削除キーで確定した語まで消したら、その学習を取り消す。確定と一緒に入れた句読点を
    // 消す分は数えない。確定と削除の間に別の編集が挟まったら取り消さない
    @MainActor
    func testDeleteRightAfterLearnedCommitUndoesLearning() throws {
        let controller = KeyboardViewController()
        let converter = controller.kanaKanjiConverter
        let store = converter.store
        let reading = "がくしゅうとりけしてすと"
        let candidate = "学習取消テスト"
        func learned() -> [String]? { store.learnedDictionary()[reading] }
        func score() -> Int? { store.learningScores()[reading + "\t" + candidate] }
        // 前の回が途中で落ちて学習が残っていても始められるよう、最初に学習の無い状態にする
        store.restoreLearning(KanaKanjiStore.LearningUndoSnapshot(reading: reading, candidate: candidate, learnedCandidates: nil, score: nil))
        XCTAssertNil(learned())

        // 句読点つきの確定: 1 回めの削除(。)では取り消さず、2 回めで確定した語に入ったら取り消す
        let undo = try XCTUnwrap(converter.learn(reading: reading, candidate: candidate))
        controller.rememberLearnedCommit(undo, committedText: candidate, insertedText: candidate + "。")
        XCTAssertEqual(learned(), [candidate])
        controller.handleDeleteBackward()
        XCTAssertEqual(learned(), [candidate], "句読点を消しただけでは取り消さない")
        controller.handleDeleteBackward()
        XCTAssertNil(learned(), "確定した語まで消したら取り消す")
        XCTAssertNil(score())

        // 確定と削除の間に別の編集が入ったら取り消さない
        let undo2 = try XCTUnwrap(converter.learn(reading: reading, candidate: candidate))
        controller.rememberLearnedCommit(undo2, committedText: candidate, insertedText: candidate)
        controller.markTextProxyEdit()   // 確定の後に文字を足した、等
        controller.handleDeleteBackward()
        XCTAssertEqual(learned(), [candidate], "間に別の編集があれば取り消さない")
        XCTAssertNil(controller.recentLearnedCommit)

        // 2 回めの学習の取り消しは 1 回めの学習の状態(点数 1)に戻す
        let undo3 = try XCTUnwrap(converter.learn(reading: reading, candidate: candidate))
        XCTAssertEqual(score(), 2)
        controller.rememberLearnedCommit(undo3, committedText: candidate, insertedText: candidate)
        controller.handleDeleteBackward()
        XCTAssertEqual(score(), 1)
        XCTAssertEqual(learned(), [candidate])

        // 後始末(学習前に戻す)
        converter.undoLearning(undo2)
        XCTAssertNil(learned())
        XCTAssertNil(score())
        // かなのまま(学習しない確定)は取り消しの記録も無い
        XCTAssertNil(converter.learn(reading: reading, candidate: reading))
    }

    // 3985: mountain view で[変換]を push した後も、本文に置いた候補を覚えている。以前は変換を始めた直後に空にして
    // いたので、削除キーで確定すると候補を消さずにもう一度差し込み、了解 が 了解了 になっていた(テスター報告)
    @MainActor
    func testMountainViewConversionKeepsPresentedCandidate() throws {
        let controller = KeyboardViewController()
        controller.plainTextCompositionModeCached = .mountainView
        // 設定の読み直し(1 秒ごと)でテストの指定を上書きさせない
        controller.plainTextCompositionModeCheckedAt = CFAbsoluteTimeGetCurrent() + 3600
        XCTAssertTrue(controller.usesPlainTextComposition)

        controller.composingRawText = "りょうかい"
        controller.composingReading = "りょうかい"
        controller.presentPlainComposition("りょうかい")
        XCTAssertTrue(controller.beginConversionFromComposingText())
        let first = try XCTUnwrap(controller.activeConversion?.committedText)
        XCTAssertNotEqual(first, "りょうかい")
        XCTAssertEqual(controller.plainCompositionPresentedText, first, "変換を始めた後も本文の候補を覚えている")

        // 次の候補へ送っても、本文に置いた候補と覚えている文字列がそろう
        controller.cycleActiveConversionCandidate()
        let second = try XCTUnwrap(controller.activeConversion?.committedText)
        XCTAssertEqual(controller.plainCompositionPresentedText, second)

        // 削除キーは候補を確定して(本文はそのまま)、変換の状態を片付ける
        controller.handleDeleteBackward()
        XCTAssertNil(controller.activeConversion)
        XCTAssertEqual(controller.plainCompositionPresentedText, "")
    }
}

// 入力の状態のモデル(iPad 版に向けた切り分け 段 1)。以前はビューの @State で、テストから触れなかった
@MainActor
final class KeyboardInputStateTests: XCTestCase {
    // 2 度押しの窓がテスト中に勝手に閉じないよう、十分長く取る
    private let longSecondTapThreshold: TimeInterval = 60

    func testSwitchingToKanaClearsReturnToKanaMark() {
        let state = KeyboardInputState()
        state.switchInputMode(.emoji)
        state.returnToKanaAfterNextCommit = true

        state.switchInputMode(.kana)

        XCTAssertEqual(state.inputMode, .kana)
        XCTAssertFalse(state.returnToKanaAfterNextCommit)
    }

    func testSwitchingToNumberClearsReturnToKanaMark() {
        let state = KeyboardInputState()
        state.returnToKanaAfterNextCommit = true

        state.switchInputMode(.number)

        XCTAssertEqual(state.inputMode, .number)
        XCTAssertFalse(state.returnToKanaAfterNextCommit)
    }

    func testSwitchingToEmojiKeepsReturnToKanaMark() {
        let state = KeyboardInputState()
        state.returnToKanaAfterNextCommit = true

        state.switchInputMode(.emoji)

        XCTAssertEqual(state.inputMode, .emoji)
        XCTAssertTrue(state.returnToKanaAfterNextCommit)
    }

    func testSwitchingToFormattedNumberKeepsReturnToKanaMark() {
        let state = KeyboardInputState()
        state.returnToKanaAfterNextCommit = true

        state.switchInputMode(.formattedNumber)

        XCTAssertEqual(state.inputMode, .formattedNumber)
        XCTAssertTrue(state.returnToKanaAfterNextCommit)
    }

    func testSwitchingAwayFromLatinClosesSecondTapWindow() throws {
        let state = KeyboardInputState()
        state.switchToLatinMode(with: .off)
        state.startLatinModeSwitchSecondTapWindow(threshold: longSecondTapThreshold)
        let pendingReset = try XCTUnwrap(state.pendingLatinModeSwitchSecondTapResetWorkItem)

        state.switchInputMode(.kana)

        XCTAssertFalse(state.isAwaitingLatinModeSwitchSecondTap)
        XCTAssertNil(state.pendingLatinModeSwitchSecondTapResetWorkItem)
        XCTAssertTrue(pendingReset.isCancelled)
    }

    func testSwitchingToLatinKeepsSecondTapWindowOpen() {
        let state = KeyboardInputState()
        state.switchToLatinMode(with: .off)
        state.startLatinModeSwitchSecondTapWindow(threshold: longSecondTapThreshold)

        state.switchInputMode(.latin)

        XCTAssertTrue(state.isAwaitingLatinModeSwitchSecondTap)
        state.cancelLatinModeSwitchSecondTapWindow()
    }

    func testSecondTapWindowClosesByItselfAfterThreshold() {
        let state = KeyboardInputState()
        state.startLatinModeSwitchSecondTapWindow(threshold: 0.05)
        XCTAssertTrue(state.isAwaitingLatinModeSwitchSecondTap)

        let closed = expectation(description: "2 度押しの窓が閉じる")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { closed.fulfill() }
        wait(for: [closed], timeout: 2)

        XCTAssertFalse(state.isAwaitingLatinModeSwitchSecondTap)
        XCTAssertNil(state.pendingLatinModeSwitchSecondTapResetWorkItem)
    }

    func testSwitchToLatinModeWithLockedSetsLockedShift() {
        let state = KeyboardInputState()
        state.lastLatinShiftTapAt = Date(timeIntervalSinceReferenceDate: 10)

        state.switchToLatinMode(with: .locked)

        XCTAssertEqual(state.inputMode, .latin)
        XCTAssertEqual(state.latinShiftState, .locked)
        XCTAssertNil(state.lastLatinShiftTapAt)
    }

    func testConsumeReturnToKanaSwitchesToKanaAndClearsMark() {
        let state = KeyboardInputState()
        state.switchInputMode(.emoji)
        state.emojiInputSubmode = .kaomoji
        state.returnToKanaAfterNextCommit = true

        state.consumeReturnToKanaAfterNextCommitIfNeeded()

        XCTAssertEqual(state.inputMode, .kana)
        XCTAssertEqual(state.emojiInputSubmode, .emoji)
        XCTAssertFalse(state.returnToKanaAfterNextCommit)
    }

    func testConsumeReturnToKanaStaysWhenMarkIsNotSet() {
        let state = KeyboardInputState()
        state.switchInputMode(.emoji)
        state.emojiInputSubmode = .kaomoji

        state.consumeReturnToKanaAfterNextCommitIfNeeded()

        XCTAssertEqual(state.inputMode, .emoji)
        XCTAssertEqual(state.emojiInputSubmode, .kaomoji)
    }

    func testTransitionStateAssignmentIsReadBackFieldByField() {
        let state = KeyboardInputState()
        let tappedAt = Date(timeIntervalSinceReferenceDate: 42)
        let assigned = KeyboardModeTransitionState(
            inputMode: .latin,
            diacriticMode: .dakuten,
            kanaCharacterMode: .katakana,
            latinShiftState: .on,
            lastLatinShiftTapAt: tappedAt,
            emojiInputSubmode: .symbols,
            spaceToastText: "空白",
            spaceToastOpacity: 0.5
        )

        state.transitionState = assigned

        XCTAssertEqual(state.inputMode, .latin)
        XCTAssertEqual(state.diacriticMode, .dakuten)
        XCTAssertEqual(state.kanaCharacterMode, .katakana)
        XCTAssertEqual(state.latinShiftState, .on)
        XCTAssertEqual(state.lastLatinShiftTapAt, tappedAt)
        XCTAssertEqual(state.emojiInputSubmode, .symbols)
        XCTAssertEqual(state.spaceToastText, "空白")
        XCTAssertEqual(state.spaceToastOpacity, 0.5)
        XCTAssertEqual(state.transitionState, assigned)
    }

    func testInitialStateMatchesFormerViewDefaults() {
        let state = KeyboardInputState()

        XCTAssertEqual(state.inputMode, .kana)
        XCTAssertEqual(state.diacriticMode, .none)
        XCTAssertEqual(state.kanaCharacterMode, .hiragana)
        XCTAssertEqual(state.latinShiftState, .off)
        XCTAssertNil(state.lastLatinShiftTapAt)
        XCTAssertEqual(state.emojiInputSubmode, .emoji)
        XCTAssertNil(state.spaceToastText)
        XCTAssertEqual(state.spaceToastOpacity, 0)
        XCTAssertFalse(state.returnToKanaAfterNextCommit)
        XCTAssertFalse(state.isAwaitingLatinModeSwitchSecondTap)
    }
}

// 確定の規則(iPad 版に向けた切り分け 段 2)。以前はビューの commitText / commitEmojiKaomojiSymbolText と
// 部首ピッカーの確定の中にあった。期待値は移す前のコードから作った期待表(経過ファイル)による
@MainActor
final class KeyboardCommitRulesTests: XCTestCase {
    private let shiftDoubleTapThreshold: TimeInterval = 0.32

    // ホストへ出た文字と履歴へ足した文字を、起きた順に残す
    private enum Event: Equatable {
        case text(String)
        case history(String)
    }

    private final class Recorder {
        var events: [Event] = []
    }

    private func commit(_ text: String, on state: KeyboardInputState, recorder: Recorder) {
        state.commitText(text, shiftDoubleTapThreshold: shiftDoubleTapThreshold) { recorder.events.append(.text($0)) }
    }

    private func commitFromPanel(
        _ text: String,
        on state: KeyboardInputState,
        recorder: Recorder
    ) {
        state.commitEmojiKaomojiSymbolText(
            text,
            onShortcutCandidateCommitted: { recorder.events.append(.history($0)) },
            onTextInput: { recorder.events.append(.text($0)) }
        )
    }

    private func latinState(shift: LatinShiftState) -> KeyboardInputState {
        let state = KeyboardInputState()
        state.switchToLatinMode(with: shift)
        return state
    }

    private func emojiState(submode: EmojiInputSubmode) -> KeyboardInputState {
        let state = KeyboardInputState()
        state.switchInputMode(.emoji)
        state.emojiInputSubmode = submode
        return state
    }

    // MARK: 純関数 committedOutput

    func testCommittedOutputUppercasesLetterWhileShiftIsOn() {
        let state = latinState(shift: .on)
        XCTAssertEqual(KeyboardModeTransition.committedOutput("a", state: state.transitionState), "A")
    }

    func testCommittedOutputKeepsLetterWhileShiftIsOff() {
        let state = latinState(shift: .off)
        XCTAssertEqual(KeyboardModeTransition.committedOutput("a", state: state.transitionState), "a")
    }

    func testCommittedOutputKeepsNonLetterAndMultiCharacterTextWhileShiftIsOn() {
        let state = latinState(shift: .on)
        XCTAssertEqual(KeyboardModeTransition.committedOutput("1", state: state.transitionState), "1")
        XCTAssertEqual(KeyboardModeTransition.committedOutput("ab", state: state.transitionState), "ab")
    }

    func testCommittedOutputUppercasesSharpSToDoubleS() {
        // 表示用のキーの字(ẞ)とは別に、確定は String.uppercased() のまま
        let state = latinState(shift: .on)
        XCTAssertEqual(KeyboardModeTransition.committedOutput("ß", state: state.transitionState), "SS")
    }

    func testCommittedOutputConvertsKanaToKatakanaInKatakanaMode() {
        let state = KeyboardInputState()
        state.kanaCharacterMode = .katakana
        XCTAssertEqual(KeyboardModeTransition.committedOutput("か", state: state.transitionState), "カ")
    }

    func testCommittedOutputKeepsHiraganaInHiraganaMode() {
        let state = KeyboardInputState()
        XCTAssertEqual(KeyboardModeTransition.committedOutput("か", state: state.transitionState), "か")
    }

    // MARK: commitText

    func testCommitWithShiftOnEmitsUppercaseAndTurnsShiftOff() {
        let state = latinState(shift: .on)
        let recorder = Recorder()

        commit("a", on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [.text("A")])
        XCTAssertEqual(state.latinShiftState, .off)
    }

    func testCommitWithShiftLockedKeepsShiftLocked() {
        let state = latinState(shift: .locked)
        let recorder = Recorder()

        commit("a", on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [.text("A")])
        XCTAssertEqual(state.latinShiftState, .locked)
    }

    func testCommitOfDigitWithShiftOnKeepsShiftOn() {
        let state = latinState(shift: .on)
        let recorder = Recorder()

        commit("1", on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [.text("1")])
        XCTAssertEqual(state.latinShiftState, .on)
    }

    func testCommitInKatakanaModeEmitsKatakanaAndClearsDiacritic() {
        let state = KeyboardInputState()
        state.kanaCharacterMode = .katakana
        state.diacriticMode = .dakuten
        let recorder = Recorder()

        commit("か", on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [.text("カ")])
        XCTAssertEqual(state.kanaCharacterMode, .katakana)
        XCTAssertEqual(state.diacriticMode, .none)
    }

    func testCommitOfEmptyTextEmitsNothing() {
        let state = latinState(shift: .on)
        let recorder = Recorder()

        commit("", on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [])
        XCTAssertEqual(state.latinShiftState, .on)
    }

    func testShiftKeyTokenTogglesShiftWithoutEmittingText() {
        let state = latinState(shift: .off)
        let recorder = Recorder()

        commit(FlickKanaLayout.latinShiftKeyToken, on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [])
        XCTAssertEqual(state.latinShiftState, .on)
        XCTAssertNotNil(state.lastLatinShiftTapAt)
    }

    func testShiftKeyTokenInNumberModeTogglesShift() {
        let state = KeyboardInputState()
        state.switchInputMode(.number)
        let recorder = Recorder()

        commit(FlickKanaLayout.latinShiftKeyToken, on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [])
        XCTAssertEqual(state.latinShiftState, .on)
    }

    func testCommitWithReturnToKanaMarkSwitchesToKana() {
        let state = emojiState(submode: .symbols)
        state.returnToKanaAfterNextCommit = true
        let recorder = Recorder()

        commit("★", on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [.text("★")])
        XCTAssertEqual(state.inputMode, .kana)
        XCTAssertFalse(state.returnToKanaAfterNextCommit)
    }

    // MARK: 絵文字・顔文字・記号の面からの確定

    func testEmojiCommitAddsToHistoryBeforeEmittingText() {
        let state = emojiState(submode: .emoji)
        let recorder = Recorder()

        commitFromPanel("😀", on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [.history("😀"), .text("😀")])
        XCTAssertEqual(state.inputMode, .emoji)
    }

    // 顔文字パネルからの確定は分類を問わず先頭へ(⚡️ 自身から選んだときも。3634)。足すか否かは受け手が設定で判断する
    func testKaomojiCommitAddsToHistoryRegardlessOfCategory() {
        let state = emojiState(submode: .kaomoji)
        let recorder = Recorder()

        commitFromPanel("(^_^)", on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [.history("(^_^)"), .text("(^_^)")])
    }

    func testSymbolCommitDoesNotAddToHistory() {
        let state = emojiState(submode: .symbols)
        let recorder = Recorder()

        commitFromPanel("→", on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [.text("→")])
    }

    func testEmojiCommitWithReturnToKanaMarkSwitchesToKana() {
        let state = emojiState(submode: .emoji)
        state.returnToKanaAfterNextCommit = true
        let recorder = Recorder()

        commitFromPanel("😀", on: state, recorder: recorder)

        XCTAssertEqual(recorder.events, [.history("😀"), .text("😀")])
        XCTAssertEqual(state.inputMode, .kana)
        XCTAssertFalse(state.returnToKanaAfterNextCommit)
    }

    // MARK: 部首ピッカーの確定

    func testRadicalCommitEmitsCharacterAndReturnsToKana() {
        let state = emojiState(submode: .kanjiRadical)
        let recorder = Recorder()

        state.commitRadicalCharacter("漢") { recorder.events.append(.text($0)) }

        XCTAssertEqual(recorder.events, [.text("漢")])
        XCTAssertEqual(state.inputMode, .kana)
    }

    func testRadicalCommitClearsReturnToKanaMark() {
        let state = emojiState(submode: .kanjiRadical)
        state.returnToKanaAfterNextCommit = true

        state.commitRadicalCharacter("漢") { _ in }

        XCTAssertEqual(state.inputMode, .kana)
        XCTAssertFalse(state.returnToKanaAfterNextCommit)
    }
}

// 面の切り替えの割り当て(iPad 版に向けた切り分け 段 6)。以前はビューの selectModePalette /
// selectKanaModeSwitcher / selectCompactKeyboardSwitchKey / performPostModifierEmptyTapAction の中にあった。
// 期待値は設計の期待表(c01-phase6-design.md)による
@MainActor
final class KeyboardPanelRoutingTests: XCTestCase {
    // MARK: 面選択のパレット

    func testPaletteLabelsOpenTheirPanels() {
        XCTAssertEqual(KeyboardPanelRouting.panelTarget(forPaletteLabel: "記号"), .symbols)
        XCTAssertEqual(KeyboardPanelRouting.panelTarget(forPaletteLabel: "絵文字"), .emoji)
        XCTAssertEqual(KeyboardPanelRouting.panelTarget(forPaletteLabel: "顔文字"), .kaomoji)
        XCTAssertEqual(KeyboardPanelRouting.panelTarget(forPaletteLabel: "単漢字"), .kanjiRadical)
        XCTAssertEqual(KeyboardPanelRouting.panelTarget(forPaletteLabel: "書式化"), .formattedNumber)
    }

    // パレットに並べる文言と割り当て表の両端を結ぶ。文言を足して割り当てを忘れると、
    // selectModePalette が false を返して黙ってタップ扱いに落ちるため
    func testEveryPaletteLabelHasAPanel() {
        for label in KeyboardRootView.modePaletteLabels {
            XCTAssertNotNil(KeyboardPanelRouting.panelTarget(forPaletteLabel: label), "パレットの文言 \(label) に面の割り当てが無い")
        }
        XCTAssertEqual(KeyboardRootView.modePaletteLabels.count, 5)
    }

    func testUnknownPaletteLabelOpensNothing() {
        XCTAssertNil(KeyboardPanelRouting.panelTarget(forPaletteLabel: "x"))
        // 切替キーがパレットを使わずに確定したときに渡る空文字も面ではない
        XCTAssertNil(KeyboardPanelRouting.panelTarget(forPaletteLabel: ""))
    }

    // MARK: 左下キーの方向

    func testDownFlickAlwaysOpensKanjiRadical() {
        XCTAssertEqual(
            KeyboardPanelRouting.panelTarget(
                forModeSwitchDirection: .bas,
                tapAction: .emoji,
                rightAction: .kaomoji,
                upAction: .symbols
            ),
            .kanjiRadical
        )
    }

    func testTapRightAndUpFollowTheirAssignedActions() {
        func target(_ direction: FlickDirection) -> KeyboardPanelTarget? {
            KeyboardPanelRouting.panelTarget(
                forModeSwitchDirection: direction,
                tapAction: .kaomoji,
                rightAction: .symbols,
                upAction: .emoji
            )
        }

        XCTAssertEqual(target(.milieu), .kaomoji)
        XCTAssertEqual(target(.droite), .symbols)
        XCTAssertEqual(target(.haut), .emoji)
    }

    func testLeftFlickOpensNothing() {
        XCTAssertNil(
            KeyboardPanelRouting.panelTarget(
                forModeSwitchDirection: .gauche,
                tapAction: .emoji,
                rightAction: .emoji,
                upAction: .emoji
            )
        )
    }

    // MARK: 割り当て→面(3618)

    func testEveryAssignmentOpensItsPanel() {
        XCTAssertEqual(KeyboardPanelRouting.panelTarget(for: .symbols), .symbols)
        XCTAssertEqual(KeyboardPanelRouting.panelTarget(for: .emoji), .emoji)
        XCTAssertEqual(KeyboardPanelRouting.panelTarget(for: .kaomoji), .kaomoji)
        XCTAssertEqual(KeyboardPanelRouting.panelTarget(for: .kanjiRadical), .kanjiRadical)
        XCTAssertEqual(KeyboardPanelRouting.panelTarget(for: .formattedNumber), .formattedNumber)
    }

    // 割り当ての字は面選択のパレットのアイコンと同じ字。字から割り当てを引き戻せる(押している間の字の大きさに使う)
    func testAssignmentKeyLabelsMatchPaletteIconsAndRoundTrip() {
        for action in KeyboardRootView.KanaModeSwitcherAction.allCases {
            XCTAssertNotNil(LongPressVerticalCandidatePanel.iconByText[action.keyLabel], "\(action) の字がパレットのアイコンに無い")
            XCTAssertEqual(KeyboardRootView.KanaModeSwitcherAction(keyLabel: action.keyLabel), action)
        }
        XCTAssertNil(KeyboardRootView.KanaModeSwitcherAction(keyLabel: "🌐"))
        XCTAssertNil(KeyboardRootView.KanaModeSwitcherAction(keyLabel: ""))
    }

    // MARK: 左端最下段のキー(タップ/右フリック)

    func testModeSwitcherKeyTapAndRightFlickFollowTheirAssignments() {
        XCTAssertEqual(
            KeyboardPanelRouting.panelTarget(forModeSwitcherKeyDirection: .milieu, tapAction: .emoji, rightFlickAction: .kaomoji),
            .emoji
        )
        XCTAssertEqual(
            KeyboardPanelRouting.panelTarget(forModeSwitcherKeyDirection: .droite, tapAction: .emoji, rightFlickAction: .kaomoji),
            .kaomoji
        )
        XCTAssertEqual(
            KeyboardPanelRouting.panelTarget(forModeSwitcherKeyDirection: .droite, tapAction: .emoji, rightFlickAction: .formattedNumber),
            .formattedNumber
        )
    }

    // 🌐 キーの右・上に単漢字・書式化を割り当てても経路が通る
    func testGlobeKeyAcceptsNewAssignments() {
        XCTAssertEqual(
            KeyboardPanelRouting.panelTarget(forModeSwitchDirection: .droite, tapAction: .emoji, rightAction: .formattedNumber, upAction: .kanjiRadical),
            .formattedNumber
        )
        XCTAssertEqual(
            KeyboardPanelRouting.panelTarget(forModeSwitchDirection: .haut, tapAction: .emoji, rightAction: .formattedNumber, upAction: .kanjiRadical),
            .kanjiRadical
        )
    }

    // MARK: コンパクト配列の左下キー

    func testCompactSwitchKeyTapAdvancesKeyboardAndFlicksSwitchPanel() {
        XCTAssertEqual(KeyboardPanelRouting.compactSwitchKeyRoute(direction: .milieu), .advanceKeyboard)
        XCTAssertEqual(KeyboardPanelRouting.compactSwitchKeyRoute(direction: .droite), .switchPanel)
        XCTAssertEqual(KeyboardPanelRouting.compactSwitchKeyRoute(direction: .haut), .switchPanel)
        XCTAssertEqual(KeyboardPanelRouting.compactSwitchKeyRoute(direction: .bas), .switchPanel)
        XCTAssertEqual(KeyboardPanelRouting.compactSwitchKeyRoute(direction: .gauche), .ignore)
    }

    // MARK: 面への入り方の適用

    func testEnterPanelKanjiRadicalOpensRadicalPicker() {
        let state = KeyboardInputState()

        state.enterPanel(.kanjiRadical)

        XCTAssertEqual(state.inputMode, .emoji)
        XCTAssertEqual(state.emojiInputSubmode, .kanjiRadical)
    }

    func testEnterPanelOpensEmojiKaomojiAndSymbols() {
        let emoji = KeyboardInputState()
        emoji.enterPanel(.emoji)
        XCTAssertEqual(emoji.inputMode, .emoji)
        XCTAssertEqual(emoji.emojiInputSubmode, .emoji)

        let kaomoji = KeyboardInputState()
        kaomoji.enterPanel(.kaomoji)
        XCTAssertEqual(kaomoji.inputMode, .emoji)
        XCTAssertEqual(kaomoji.emojiInputSubmode, .kaomoji)

        let symbols = KeyboardInputState()
        symbols.enterPanel(.symbols)
        XCTAssertEqual(symbols.inputMode, .emoji)
        XCTAssertEqual(symbols.emojiInputSubmode, .symbols)
    }

    // 書式化数値はバッファーの初期化を伴うためビュー側の enterFormattedNumberMode() から入る。
    // モデルの enterPanel は何もしない(iPad 側の呼び手が頼りにしないよう固定しておく)
    func testEnterPanelFormattedNumberIsLeftToTheView() {
        let state = KeyboardInputState()

        state.enterPanel(.formattedNumber)

        XCTAssertEqual(state.inputMode, .kana)
        XCTAssertFalse(state.returnToKanaAfterNextCommit)
    }

    func testEnterFormattedNumberModeMarksReturnToKana() {
        let state = KeyboardInputState()

        state.enterFormattedNumberMode()

        XCTAssertEqual(state.inputMode, .formattedNumber)
        XCTAssertTrue(state.returnToKanaAfterNextCommit)
    }

    // 🌐 キーの下フリックは割り当てに関わらず単漢字。経路(純関数)の結果を面の状態まで通す
    func testGlobeKeyDownFlickOpensRadicalPickerRegardlessOfAssignment() {
        let state = KeyboardInputState()
        let target = KeyboardPanelRouting.panelTarget(
            forModeSwitchDirection: .bas,
            tapAction: .symbols,
            rightAction: .symbols,
            upAction: .symbols
        )

        XCTAssertEqual(target, .kanjiRadical)
        state.enterPanel(target!)

        XCTAssertEqual(state.inputMode, .emoji)
        XCTAssertEqual(state.emojiInputSubmode, .kanjiRadical)
    }

    // 左端最下段のキーの割り当ては タップと右フリックだけ(左・上・下は nil。キーは字の無い方向を
    // タップに畳むので、ビューからこれらの方向は届かない)
    func testModeSwitcherKeyOtherDirectionsHaveNoAssignment() {
        for direction in [FlickDirection.gauche, .haut, .bas] {
            XCTAssertNil(
                KeyboardPanelRouting.panelTarget(
                    forModeSwitcherKeyDirection: direction,
                    tapAction: .symbols,
                    rightFlickAction: .kaomoji
                ),
                "\(direction)"
            )
        }
    }

    // MARK: 修飾キーの空タップ

    func testEmptyTapEmojiSelectsConfiguredCategoryAndMarksReturnToKana() {
        let state = KeyboardInputState()

        state.applyPostModifierEmptyTap(
            actionRawValue: "emoji",
            emojiCategoryID: "7",
            symbolCategoryID: "0",
            kaomojiCategoryID: "existing",
            kaomojiPanel: KaomojiPanelState()
        )

        XCTAssertEqual(state.selectedEmojiCategory, .flags)
        XCTAssertEqual(state.inputMode, .emoji)
        XCTAssertEqual(state.emojiInputSubmode, .emoji)
        XCTAssertTrue(state.returnToKanaAfterNextCommit)
    }

    func testEmptyTapEmojiWithNonNumericCategoryKeepsCurrentCategory() {
        let state = KeyboardInputState()
        state.selectedEmojiCategory = .food

        state.applyPostModifierEmptyTap(
            actionRawValue: "emoji",
            emojiCategoryID: "flags",
            symbolCategoryID: "0",
            kaomojiCategoryID: "existing",
            kaomojiPanel: KaomojiPanelState()
        )

        XCTAssertEqual(state.selectedEmojiCategory, .food)
        XCTAssertEqual(state.inputMode, .emoji)
        XCTAssertEqual(state.emojiInputSubmode, .emoji)
    }

    func testEmptyTapSymbolsSelectsConfiguredCategoryAndMarksReturnToKana() {
        let state = KeyboardInputState()

        state.applyPostModifierEmptyTap(
            actionRawValue: "symbols",
            emojiCategoryID: "0",
            symbolCategoryID: "7",
            kaomojiCategoryID: "existing",
            kaomojiPanel: KaomojiPanelState()
        )

        XCTAssertEqual(state.selectedSymbolCategory, .music)
        XCTAssertEqual(state.inputMode, .emoji)
        XCTAssertEqual(state.emojiInputSubmode, .symbols)
        XCTAssertTrue(state.returnToKanaAfterNextCommit)
    }

    func testEmptyTapOtherSelectsKaomojiCategoryKeepingSearchReading() {
        let state = KeyboardInputState()
        let kaomojiPanel = KaomojiPanelState()
        kaomojiPanel.selectedReadingPrefix = "か"
        kaomojiPanel.selectedReading = "かお"

        state.applyPostModifierEmptyTap(
            actionRawValue: "kaomoji",
            emojiCategoryID: "0",
            symbolCategoryID: "0",
            kaomojiCategoryID: "shortcut",
            kaomojiPanel: kaomojiPanel
        )

        XCTAssertEqual(kaomojiPanel.selectedCategoryID, "shortcut")
        XCTAssertEqual(kaomojiPanel.selectedReadingPrefix, "か")
        XCTAssertEqual(kaomojiPanel.selectedReading, "かお")
        XCTAssertEqual(state.inputMode, .emoji)
        XCTAssertEqual(state.emojiInputSubmode, .kaomoji)
        XCTAssertTrue(state.returnToKanaAfterNextCommit)
    }

    func testInitialCategoriesMatchFormerViewDefaults() {
        let state = KeyboardInputState()

        XCTAssertEqual(state.selectedEmojiCategory, .people)
        XCTAssertEqual(state.selectedSymbolCategory, .basic)
    }
}

// c02(1.1.1): 左下のキー(パレット付き)はフリックの案内を出さない。フリックはパレットに先取りされて
// 届かないため(3174 以降)。右・上・下の割り当ては 🌐 キー(画面の狭い iPhone の 5×2 縦)が持ち続ける。
// 3 方向を別々の値にして、取り違えを検出できるようにする(初期値に頼らない)
@MainActor
final class KanaModeSwitcherGuideTests: XCTestCase {
    // 左端最下段のキー: 中央=タップの面、右=右フリックの面(3618 で復活)。上・下・左は無し(パレットは長押し)
    func testLeftKeyShowsTapAndRightFlickAssignments() {
        let view = makeRootView(tap: "symbols", right: "kaomoji")

        let kana = view.kanaModeSwitcherKana

        XCTAssertEqual(kana.label, "⌘")
        XCTAssertEqual(kana.center, "⌘")
        XCTAssertEqual(kana.up, "")
        XCTAssertEqual(kana.right, "^_^")
        XCTAssertEqual(kana.down, "")
        XCTAssertEqual(kana.left, "")
    }

    // 🌐 キーの右・上は 🌐 キー用の割り当て(最下段の右フリックとは別)
    func testGlobeKeyUsesItsOwnFlickAssignments() {
        let view = makeRootView(tap: "symbols", right: "kaomoji", compactRight: "formattedNumber", compactUp: "emoji")

        let kana = view.compactKeyboardSwitchKana

        XCTAssertEqual(kana.center, "🌐")
        XCTAssertEqual(kana.up, "☺︎")
        XCTAssertEqual(kana.right, "1,000")
        XCTAssertEqual(kana.down, "熙")
        XCTAssertEqual(view.kanaModeSwitcherKana.right, "^_^")
    }

    func testNewTargetsShowTheirPaletteIconsOnTheLeftKey() {
        let view = makeRootView(tap: "kanjiRadical", right: "formattedNumber")

        XCTAssertEqual(view.kanaModeSwitcherKana.center, "熙")
        XCTAssertEqual(view.kanaModeSwitcherKana.right, "1,000")
    }

    // 上 3 段の右フリックの割り当て。読めない値は組み込みの初期値(書式化/絵文字/単漢字)に倒す
    func testUpperKeysRightFlickAssignmentsAndFallbacks() {
        let view = makeRootView(numberKeyRight: "symbols", latinKeyRight: "kaomoji", kanaKeyRight: "emoji")

        XCTAssertEqual(view.leftModeSwitchNumberKeyRightFlickAction, .symbols)
        XCTAssertEqual(view.leftModeSwitchLatinKeyRightFlickAction, .kaomoji)
        XCTAssertEqual(view.leftModeSwitchKanaKeyRightFlickAction, .emoji)

        let fallback = makeRootView(numberKeyRight: "", latinKeyRight: "x", kanaKeyRight: "radical")

        XCTAssertEqual(fallback.leftModeSwitchNumberKeyRightFlickAction, .formattedNumber)
        XCTAssertEqual(fallback.leftModeSwitchLatinKeyRightFlickAction, .emoji)
        XCTAssertEqual(fallback.leftModeSwitchKanaKeyRightFlickAction, .kanjiRadical)
    }

    private func makeRootView(
        numberKeyRight: String = "formattedNumber",
        latinKeyRight: String = "emoji",
        kanaKeyRight: String = "kanjiRadical",
        tap: String = "emoji",
        right: String = "kaomoji",
        compactRight: String = "kaomoji",
        compactUp: String = "symbols"
    ) -> KeyboardRootView {
        makeTestKeyboardRootView(
            showsNextKeyboardKey: true,
            containerFrame: CGRect(x: 0, y: 0, width: 375, height: 203),
            kanaLayoutMode: .fiveByTwo,
            leftModeSwitchNumberKeyRightFlickActionRawValue: numberKeyRight,
            leftModeSwitchLatinKeyRightFlickActionRawValue: latinKeyRight,
            leftModeSwitchKanaKeyRightFlickActionRawValue: kanaKeyRight,
            kanaModeSwitcherTapActionRawValue: tap,
            kanaModeSwitcherRightFlickActionRawValue: right,
            compactKeyboardSwitchKeyRightFlickActionRawValue: compactRight,
            compactKeyboardSwitchKeyUpFlickActionRawValue: compactUp
        )
    }
}

// 欄の種類(keyboardType)から決める初期の面。メールの欄は[宛先]で名前を打つのでかな(3588)
final class InitialInputModeForKeyboardTypeTests: XCTestCase {
    func testEmailFieldOpensOnKana() {
        XCTAssertEqual(KeyboardViewController.initialInputMode(for: .emailAddress), .kana)
    }

    func testURLAndASCIIFieldsOpenOnLatin() {
        XCTAssertEqual(KeyboardViewController.initialInputMode(for: .URL), .latin)
        XCTAssertEqual(KeyboardViewController.initialInputMode(for: .asciiCapable), .latin)
    }

    func testNumericFieldsOpenOnNumber() {
        XCTAssertEqual(KeyboardViewController.initialInputMode(for: .numberPad), .number)
        XCTAssertEqual(KeyboardViewController.initialInputMode(for: .decimalPad), .number)
        XCTAssertEqual(KeyboardViewController.initialInputMode(for: .phonePad), .number)
    }

    func testDefaultAndWebSearchFieldsOpenOnKana() {
        XCTAssertEqual(KeyboardViewController.initialInputMode(for: .default), .kana)
        XCTAssertEqual(KeyboardViewController.initialInputMode(for: .webSearch), .kana)
        XCTAssertEqual(KeyboardViewController.initialInputMode(for: nil), .kana)
    }
}

// 欄の種類(keyboardType)への面の追従。欄の種類は表示の約 130ms 後に届くので、
// 表示時点を基準にした最初の変化でも合わせる(3586 の実機ログ、メールの欄で確認)
final class InputModeTraitFollowTests: XCTestCase {
    private func observation(_ inputMode: KeyboardInputMode, initial: KeyboardInputMode) -> InputModeObservation {
        InputModeObservation(inputMode: inputMode, initialInputMode: initial, emojiInputSubmode: .emoji)
    }

    func testNoPreviousObservationDoesNotFollow() {
        XCTAssertNil(InputModeObservation.traitFollowTarget(
            previous: nil,
            signal: observation(.kana, initial: .latin),
            currentInputMode: .kana
        ))
    }

    func testEmailFieldArrivingAfterAppearSwitchesKanaToLatin() {
        XCTAssertEqual(InputModeObservation.traitFollowTarget(
            previous: observation(.kana, initial: .kana),
            signal: observation(.kana, initial: .latin),
            currentInputMode: .kana
        ), .latin)
    }

    func testAlreadyOnTargetModeDoesNotFollow() {
        XCTAssertNil(InputModeObservation.traitFollowTarget(
            previous: observation(.latin, initial: .kana),
            signal: observation(.latin, initial: .latin),
            currentInputMode: .latin
        ))
    }

    func testManualSwitchInSameFieldIsNotOverridden() {
        XCTAssertNil(InputModeObservation.traitFollowTarget(
            previous: observation(.latin, initial: .latin),
            signal: observation(.kana, initial: .latin),
            currentInputMode: .kana
        ))
    }

    func testMovingToNumberFieldSwitchesLatinToNumber() {
        XCTAssertEqual(InputModeObservation.traitFollowTarget(
            previous: observation(.latin, initial: .latin),
            signal: observation(.latin, initial: .number),
            currentInputMode: .latin
        ), .number)
    }
}

// 横の長押しパネル(アクセント候補)で、指の真下の候補を選ぶ(3590)。
// 幅 34 のマス・間 3・左右の余白 8。キー幅 40 で、パネルはキーの中央に置く
final class LongPressHorizontalCandidateHitTestTests: XCTestCase {
    private func index(localX: CGFloat, offset: CGFloat = 0, count: Int = 9) -> Int {
        LongPressHorizontalCandidateHitTest.index(
            forLocalX: localX,
            keyWidth: 40,
            panelOffsetX: offset,
            count: count,
            cellWidth: 34,
            spacing: 3,
            padding: 8
        )
    }

    // 9 候補(e)の真ん中、5 番目のマスがキーの真上に来る
    func testKeyCenterIsOverMiddleCandidate() {
        XCTAssertEqual(index(localX: 20), 4)
    }

    // 1 マス(37)左へずらすと 4 番目、2 マス右へで 7 番目
    func testOneSlotStepsMoveOneCandidate() {
        XCTAssertEqual(index(localX: 20 - 37), 3)
        XCTAssertEqual(index(localX: 20 + 74), 6)
    }

    // 端で寄せたパネル(右へ 100 寄せ)では、寄せた分だけ候補もずれる
    func testShiftedPanelFollowsOffset() {
        XCTAssertEqual(index(localX: 20, offset: 100), 1)
    }

    // パネルの外は端の候補に丸める
    func testOutsidePanelClampsToEnds() {
        XCTAssertEqual(index(localX: -500), 0)
        XCTAssertEqual(index(localX: 500), 8)
    }
}

// 出た直後の 1 番目(元の文字)から離れたか(3613)。横に半マス、またはキーの上端を越えて盤へ入ったら離れた
final class LongPressHorizontalCandidateLeaveAnchorTests: XCTestCase {
    // 真上へ動かして盤へ入ったら、横に動いていなくても指の真下を選ぶ(e の真上の é。ユーザ報告)
    func testMovingStraightUpIntoPanelLeavesAnchor() {
        XCTAssertTrue(LongPressHorizontalCandidateHitTest.hasLeftAnchor(deltaX: 0, localY: -1, slotWidth: 37))
    }

    // キーの中で少し揺れただけなら 1 番目のまま
    func testSmallWobbleInsideKeyKeepsAnchor() {
        XCTAssertFalse(LongPressHorizontalCandidateHitTest.hasLeftAnchor(deltaX: 10, localY: 5, slotWidth: 37))
    }

    func testHalfSlotSidewaysLeavesAnchor() {
        XCTAssertTrue(LongPressHorizontalCandidateHitTest.hasLeftAnchor(deltaX: -18.5, localY: 20, slotWidth: 37))
    }
}

// 左端上段[123]・中段[abc]・下段[あい] のキー(ModeSwitchColumnKey)の離したときの判定(3618)
final class ModeSwitchColumnKeyReleaseTests: XCTestCase {
    private let keySize = CGSize(width: 32, height: 47)

    private func outcome(
        translation: CGSize,
        location: CGPoint = CGPoint(x: 16, y: 23),
        heldMs: Int? = 120,
        didTriggerLongPress: Bool = false,
        isTapEnabled: Bool = true
    ) -> ModeSwitchColumnKey.ReleaseOutcome {
        ModeSwitchColumnKey.releaseOutcome(
            translation: translation,
            location: location,
            keySize: keySize,
            heldMs: heldMs,
            didTriggerLongPress: didTriggerLongPress,
            isTapEnabled: isTapEnabled
        )
    }

    func testStillFingerIsATap() {
        XCTAssertEqual(outcome(translation: .zero), .tap)
        // 文字キーの閾値(18pt)の手前の揺れはタップ
        XCTAssertEqual(outcome(translation: CGSize(width: 10, height: -8)), .tap)
    }

    func testRightMovementBeyondThresholdIsARightFlick() {
        XCTAssertEqual(outcome(translation: CGSize(width: 24, height: 2), location: CGPoint(x: 40, y: 25)), .rightFlick)
        // 今いる面のキー(タップ無効)でも右フリックは効く
        XCTAssertEqual(
            outcome(translation: CGSize(width: 30, height: 0), location: CGPoint(x: 46, y: 23), isTapEnabled: false),
            .rightFlick
        )
    }

    // 面の切り替えは短すぎる接触では行なわない(左下のキーと同じ下限 70ms)。測れなかったときは通す
    func testTooShortRightFlickIsIgnored() {
        XCTAssertEqual(outcome(translation: CGSize(width: 30, height: 0), heldMs: 40), .nothing)
        XCTAssertEqual(outcome(translation: CGSize(width: 30, height: 0), heldMs: 70), .rightFlick)
        XCTAssertEqual(outcome(translation: CGSize(width: 30, height: 0), heldMs: nil), .rightFlick)
    }

    func testDisabledTapDoesNothing() {
        XCTAssertEqual(outcome(translation: .zero, isTapEnabled: false), .nothing)
    }

    func testLongPressConsumesTheRelease() {
        XCTAssertEqual(outcome(translation: .zero, didTriggerLongPress: true), .nothing)
        XCTAssertEqual(outcome(translation: CGSize(width: 30, height: 0), didTriggerLongPress: true), .nothing)
    }

    // ほかの方向へ動かして離したとき: 指がキーの中ならタップ(Button と同じ)、外なら何もしない
    func testOtherDirectionsTapOnlyWhenReleasedInsideTheKey() {
        XCTAssertEqual(outcome(translation: CGSize(width: 0, height: 20), location: CGPoint(x: 16, y: 43)), .tap)
        XCTAssertEqual(outcome(translation: CGSize(width: 0, height: 40), location: CGPoint(x: 16, y: 63)), .nothing)
        XCTAssertEqual(outcome(translation: CGSize(width: -40, height: 0), location: CGPoint(x: -24, y: 23)), .nothing)
    }

    // 上フリックの誤判定にならない: 縦の動きが横より大きければ右フリックではない
    func testDiagonalUpwardMovementIsNotARightFlick() {
        XCTAssertEqual(outcome(translation: CGSize(width: 20, height: -30), location: CGPoint(x: 36, y: -7)), .nothing)
    }
}
