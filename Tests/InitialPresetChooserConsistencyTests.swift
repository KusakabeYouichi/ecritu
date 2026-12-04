import XCTest

// 初めて開いたときの 初期設定を選ぶ画面(3926)の決まりを、ソースの文字列で見る。アプリのモジュールはテストから import しない
// (SettingsKeyTableConsistencyTests と同じ方針)。画面の操作そのものはここでは確かめられない(実機で確認する)
final class InitialPresetChooserConsistencyTests: XCTestCase {
    private func source(_ relativePath: String) throws -> String {
        try String(contentsOfFile: "\(ecrituRepositoryRoot)/\(relativePath)", encoding: .utf8)
    }

    private func slice(_ text: String, from start: String, to end: String) throws -> String {
        let startRange = try XCTUnwrap(text.range(of: start), "\(start) が見つからない")
        let endRange = try XCTUnwrap(text.range(of: end, range: startRange.upperBound..<text.endIndex), "\(end) が見つからない")
        return String(text[startRange.lowerBound..<endRange.lowerBound])
    }

    // 関数 1 つぶんの本文(次の「\n    }\n」まで)
    private func functionBody(_ signature: String, in text: String) throws -> String {
        try slice(text, from: signature, to: "\n    }\n")
    }

    private func occurrences(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    private func logoMenuSource() throws -> String {
        try source("App/ContentView+LogoMenu.swift")
    }

    // どの初期設定でも 連絡先の候補は「使わない」で始め、「使わないで始めた」印を立てる(審査ガイドライン 5.1.1)。
    // 戦略的も組み込みの値を明示して書く(値が無いと、次の起動で前から使っている人向けの値が書かれる)
    func testInitialChoiceValuesStartWithContactsOff() throws {
        let logoMenu = try logoMenuSource()
        let values = try functionBody("static func initialChoiceValues(for preset: SettingsBasePreset)", in: logoMenu)
        XCTAssertTrue(values.contains("values[SettingsKeys.contactCandidateDisplayMode] = ContactCandidateDisplayModeOption.off.rawValue"))
        XCTAssertTrue(values.contains("builtInDefaultValues.merging(presetValues(for: preset))"))

        let apply = try functionBody("func applyInitialChoice(_ preset: SettingsBasePreset)", in: logoMenu)
        XCTAssertTrue(apply.contains("applyPreset(Self.initialChoiceValues(for: preset))"))
        XCTAssertTrue(apply.contains("Self.recordBasePreset(preset, contactsStartedOff: true)"))
    }

    // 初めてのインストールの自動の適用も、選ぶ画面の完了も、当てる道は applyInitialChoice だけ。
    // メニュー用の適用や初期設定の表を直接当てない(保守的・現代的の表は連絡先を使う値)
    func testFreshInstallAndCompletionApplyOnlyThroughInitialChoice() throws {
        let logoMenu = try logoMenuSource()
        let fresh = try functionBody("func applyInitialPresetIfFreshInstall()", in: logoMenu)
        let complete = try functionBody("func completeInitialPresetChoice(_ preset: SettingsBasePreset)", in: logoMenu)
        XCTAssertTrue(fresh.contains("applyInitialChoice(.contemporary)"))
        XCTAssertTrue(complete.contains("applyInitialChoice(preset)"))
        for body in [fresh, complete] {
            for forbidden in ["applyPreset(", "recordBasePreset(", "PresetValues", "applyConservativePreset(", "applyStrategicDefaults("] {
                XCTAssertFalse(body.contains(forbidden), "applyInitialChoice 以外で当てない: \(forbidden)")
            }
        }
    }

    // 選ぶ画面を出す印を立てるのは、初めてのインストールと判定した後(既存の端末の guard の後、値を当てた後)の 1 か所だけ。
    // デバッグ版専用の「選ぶ画面を出す」は印を立てない(立てると、アプリを閉じても既存の端末に選ぶ画面が出続ける)
    func testPendingMarkIsSetOnlyAfterFreshInstallCheck() throws {
        let logoMenu = try logoMenuSource()
        let setTrue = "set(true, forKey: SettingsKeys.initialPresetChoicePending)"
        let fresh = try functionBody("func applyInitialPresetIfFreshInstall()", in: logoMenu)
        let guardRange = try XCTUnwrap(fresh.range(of: "guard !Self.isExistingInstall(defaults) else"))
        let applyRange = try XCTUnwrap(fresh.range(of: "applyInitialChoice(.contemporary)"))
        let setRange = try XCTUnwrap(fresh.range(of: setTrue))
        XCTAssertTrue(guardRange.upperBound < applyRange.lowerBound, "当てるのは既存の端末の判定の後")
        XCTAssertTrue(applyRange.upperBound < setRange.lowerBound, "印は値を当てた後で立てる")

        var total = 0
        for path in [
            "App/ContentView.swift", "App/ContentView+LogoMenu.swift", "App/ContentView+Bootstrap.swift",
            "App/InitialPresetChooserView.swift", "App/SettingsModels.swift",
        ] {
            total += occurrences(of: setTrue, in: try source(path))
        }
        XCTAssertEqual(total, 1, "印を立てる場所は 初めてのインストールの判定の後 の 1 つだけ")
    }

    // 選び終えたら印を下ろす。印が立っていないのに設定を書き換えない
    func testCompletionAppliesOnlyWhilePendingAndClearsTheMark() throws {
        let complete = try functionBody("func completeInitialPresetChoice(_ preset: SettingsBasePreset)", in: try logoMenuSource())
        let pendingGuard = try XCTUnwrap(complete.range(of: "defaults.bool(forKey: SettingsKeys.initialPresetChoicePending) else"))
        let applyRange = try XCTUnwrap(complete.range(of: "applyInitialChoice(preset)"))
        let clearRange = try XCTUnwrap(complete.range(of: "defaults.set(false, forKey: SettingsKeys.initialPresetChoicePending)"))
        XCTAssertTrue(pendingGuard.upperBound < applyRange.lowerBound, "印が立っているときだけ当てる")
        XCTAssertTrue(applyRange.upperBound < clearRange.lowerBound)
    }

    // 印は 初期設定を当てるときに消すキー(userSettingsKeys)に入れない
    func testPendingMarkIsNotAUserSettingKey() throws {
        let keys = try slice(try logoMenuSource(), from: "static let userSettingsKeys:", to: "\n    ]")
        XCTAssertFalse(keys.contains("initialPresetChoicePending"))
        XCTAssertFalse(keys.contains("initialPresetApplied"))
    }

    // 起動処理は、初めてのインストールの判定の後で、画面の状態を印に合わせる
    func testBootstrapSyncsChooserAfterFreshInstallCheck() throws {
        let bootstrap = try source("App/ContentView+Bootstrap.swift")
        let checkRange = try XCTUnwrap(bootstrap.range(of: "applyInitialPresetIfFreshInstall()"))
        let syncRange = try XCTUnwrap(bootstrap.range(of: "syncInitialPresetChooserWithPendingMark()"))
        XCTAssertTrue(checkRange.upperBound < syncRange.lowerBound)
    }

    // カードの文のうち 配列の 3 点(かな・ラテン文字・数字)が、初期設定の値と合っている。値を変えたら文も変える
    // (表記の文=かなで書く言葉・書きかえ は、ここでは突き合わせていない)
    func testCardLayoutTextsMatchPresetLayoutValues() throws {
        let logoMenu = try logoMenuSource()
        let chooser = try source("App/InitialPresetChooserView.swift")
        let points = try slice(chooser, from: "var chooserPoints: [String] {", to: "\n    }\n}")
        let tables: [(caseName: String, table: String)] = [
            ("contemporary", try slice(logoMenu, from: "static let contemporaryPresetValues:", to: "\n    ]")),
            ("conservative", try slice(logoMenu, from: "static let conservativePresetValues:", to: "\n    ]")),
            ("strategic", try slice(logoMenu, from: "static let builtInDefaultValues:", to: "\n    ]")),
        ]
        let displayNames: [String: String] = [
            "KanaLayoutOption.threeByThreePlusWa": "かなは 3×3+わ", "KanaLayoutOption.fiveByTwo": "かなは 5×2",
            "LatinLayoutOption.azerty": "ラテン文字は AZERTY", "LatinLayoutOption.flick": "ラテン文字も 3×3",
            "NumberLayoutOption.clavier": "数字は clavier", "NumberLayoutOption.telephone": "数字は téléphone",
            "NumberLayoutOption.calculette": "数字は calculette",
        ]
        for (index, entry) in tables.enumerated() {
            let next = index + 1 < tables.count ? "case .\(tables[index + 1].caseName):" : "\n        }"
            let cardText = try slice(points, from: "case .\(entry.caseName):", to: next)
            for key in ["kanaLayoutMode", "latinLayoutMode", "numberLayoutMode"] {
                let line = try XCTUnwrap(
                    entry.table.split(separator: "\n").first { $0.contains("SettingsKeys.\(key):") },
                    "\(entry.caseName) の \(key) が見つからない"
                )
                let option = try XCTUnwrap(displayNames.keys.first { line.contains($0 + ".rawValue") }, "知らない値: \(line)")
                XCTAssertTrue(cardText.contains(displayNames[option]!), "\(entry.caseName): カードに \(displayNames[option]!) が無い")
            }
        }
    }

    // カードの並びは、初期設定を 1 回ずつ全部並べる(初期設定が増減したら並びも直す)
    func testChooserOrderListsEveryPresetOnce() throws {
        let models = try source("App/SettingsModels.swift")
        let presetEnum = try slice(models, from: "enum SettingsBasePreset: String, CaseIterable {", to: "static let fallback")
        let caseNames = presetEnum.components(separatedBy: "\n    case ").dropFirst().compactMap { $0.split(separator: " ").first.map(String.init) }
        XCTAssertFalse(caseNames.isEmpty)
        let chooser = try source("App/InitialPresetChooserView.swift")
        let order = try slice(chooser, from: "static let presetOrder: [SettingsBasePreset] = [", to: "]")
        for name in caseNames {
            XCTAssertEqual(occurrences(of: ".\(name)", in: order), 1, "\(name) が並びに 1 回だけ出る")
        }
        XCTAssertEqual(occurrences(of: ".", in: order), caseNames.count)
    }

    // 4011(ユーザ指定): カードは 戦略的・現代的・保守的 の順(アイコンのメニューと同じ)。最初に選ばれているのは現代的。
    // 戦略的(かなが 5×2)をうっかり選ばないよう、カードより上の文と戦略的のカードの文で、残りの 2 つへ誘導する
    func testChooserOrderIsStrategicFirstAndSteersToTheOtherTwo() throws {
        let chooser = try source("App/InitialPresetChooserView.swift")
        let order = try slice(chooser, from: "static let presetOrder: [SettingsBasePreset] = [", to: "]")
        XCTAssertTrue(order.hasSuffix("[.strategic, .contemporary, .conservative"), order)
        XCTAssertTrue(chooser.contains("@State private var selection: SettingsBasePreset = .contemporary"))

        let note = try slice(chooser, from: "static let steeringNote = \"", to: "\"\n")
        let recommendation = try XCTUnwrap(note.range(of: "[現代的初期設定]か[保守的初期設定]を選んでください"))
        let caution = try XCTUnwrap(note.range(of: "[戦略的初期設定]はかなの並びが違い(5×2)"))
        XCTAssertTrue(recommendation.upperBound < caution.lowerBound, "勧める 2 つを先に書く")
        // 誘導の文は見出しの中(カードの ForEach より上)に出す
        let header = try slice(chooser, from: "private var header: some View {", to: "\n    }\n")
        XCTAssertTrue(header.contains("Text(Self.steeringNote)"))
        let body = try slice(chooser, from: "var body: some View {", to: "\n    }\n")
        let headerRange = try XCTUnwrap(body.range(of: "header\n"))
        let cardsRange = try XCTUnwrap(body.range(of: "ForEach(Self.presetOrder"))
        XCTAssertTrue(headerRange.upperBound < cardsRange.lowerBound)

        let audience = try slice(chooser, from: "var chooserAudience: String {", to: "\n    }\n")
        let strategicAudience = try XCTUnwrap(audience.split(separator: "\n").first { $0.contains("case .strategic:") })
        XCTAssertTrue(strategicAudience.contains("かなの並びが大きく変わります"))
        XCTAssertTrue(strategicAudience.contains("人だけに"))
    }

    // 4012(ユーザ指摘): 背景はカードの並びから作る。色を名指しで並べると、順を変えたとき背景だけ前の順のまま残る
    // (青のカードの後ろが桜色、桜色のカードの後ろが青になった)
    func testChooserBackgroundFollowsCardOrder() throws {
        let chooser = try source("App/InitialPresetChooserView.swift")
        let background = try slice(chooser, from: "private struct InitialPresetChooserBackground: View {", to: "\n}\n")
        XCTAssertTrue(background.contains("InitialPresetChooserView.presetOrder.map { ContentView.themeColorOption(for: $0).gradientColors }"))
        for named in ["KeyboardBackgroundThemeOption.bleu", "KeyboardBackgroundThemeOption.sakura", "KeyboardBackgroundThemeOption.chartreuse"] {
            XCTAssertFalse(background.contains(named), "色を名指しで並べない: \(named)")
        }
        // 上から下へ(並びの順)。斜めにすると、縦に並ぶカードと色の帯がずれる
        XCTAssertTrue(background.contains("startPoint: .top,"))
        XCTAssertTrue(background.contains("endPoint: .bottom"))
    }

    // 4012(提出前の検査): 削除キーの記録は、デバッグ版と出荷前診断を入れた版(TestFlight 配布用)だけにコンパイルする。
    // TestFlight かどうかをレシートの名前だけで見ると、同じ名前になる審査の環境でカードが出て、キーボードも記録する
    func testDeleteKeyTraceIsCompiledOutOfSubmissionBuilds() throws {
        let bootstrap = try source("App/ContentView+Bootstrap.swift")
        let install = try slice(bootstrap, from: "static let isTestFlightInstall: Bool = {", to: "}()")
        let receiptRange = try XCTUnwrap(install.range(of: "lastPathComponent == \"sandboxReceipt\""))
        let prereleaseRange = try XCTUnwrap(install.range(of: "#elseif ECRITU_PRERELEASE_DIAGNOSTICS"))
        let elseRange = try XCTUnwrap(install.range(of: "#else\n        return false"))
        XCTAssertTrue(prereleaseRange.upperBound < receiptRange.lowerBound, "レシートを見るのは出荷前診断を入れた版だけ")
        XCTAssertTrue(receiptRange.upperBound < elseRange.lowerBound, "提出用の版は常に false")

        let content = try source("App/ContentView.swift")
        let card = try slice(content, from: "#if DEBUG || ECRITU_PRERELEASE_DIAGNOSTICS\n        if Self.isTestFlightInstall {", to: "#endif")
        XCTAssertTrue(card.contains("DeleteKeyTraceSection()"))
        XCTAssertEqual(occurrences(of: "DeleteKeyTraceSection()", in: content), 1, "カードを出す場所は条件つきの 1 か所だけ")
        let sections = try source("App/SettingsSectionViews.swift")
        XCTAssertTrue(sections.contains("#if DEBUG || ECRITU_PRERELEASE_DIAGNOSTICS\nstruct DeleteKeyTraceSection: View {"))

        let components = try source("KeyboardExtension/KeyboardKeyComponents.swift")
        let trace = try slice(components, from: "enum DeleteKeyTrace {", to: "private(set) static var lines")
        XCTAssertTrue(trace.contains("#if DEBUG || ECRITU_PRERELEASE_DIAGNOSTICS\n    static var isEnabled = false\n    #else"))
        XCTAssertTrue(trace.contains("get { false }"), "提出用の版では常に切")
        let start = try functionBody("func startDeleteKeyTrace() {", in: try source("KeyboardExtension/KeyboardViewController+Diagnostics.swift"))
        XCTAssertTrue(start.contains("#elseif ECRITU_PRERELEASE_DIAGNOSTICS\n        let isEnabled = defaults?.bool(forKey: SharedDefaultsKeys.deleteKeyTraceEnabled) ?? false"))
        XCTAssertTrue(start.contains("#else\n        // 提出用の版(App Store・審査)は、アプリが書いた印に関わらず記録しない(4012)\n        let isEnabled = false"))

        // 枠の重なりの行に、触れた瞬間のキー以外のキーの名前(フリックキーは中心の字)を書かない
        let flick = try source("KeyboardExtension/FlickKeyView.swift")
        XCTAssertFalse(flick.contains("先=\\(keyID) 枠=\\(overlapping.joined"))
        XCTAssertTrue(flick.contains("touchDownKeyIDs.contains($0) ? $0 : \"ほかのキー\""))
    }

    // 4012(提出前の検査): 提出用の版は、デバッグ版・TestFlight の版が残した診断の記録を消す(直近の変換の記録は読みと候補を含む)。
    // キーボードが提出用の版でも使う印は消さない
    func testSubmissionBuildRemovesLeftoverDiagnostics() throws {
        let bootstrap = try source("App/ContentView+Bootstrap.swift")
        let keys = try slice(bootstrap, from: "static let leftoverDiagnosticsKeys: [String] = [", to: "\n    ]")
        for expected in [
            "SettingsKeys.keyboardConversionLastTrace", "\"keyboardConversionTimingSummaries\"", "SettingsKeys.keyboardDiagnosticsLogLines",
            "SettingsKeys.keyboardDiagnosticsCriticalLogLines", "SettingsKeys.keyboardDiagnosticsFlightRecorderEvents",
            "SettingsKeys.deleteKeyTraceLines", "SettingsKeys.footprintPeakLines", "\"keyboardLaunchTimingHistory\"",
            "SettingsKeys.containerBootstrapTimingHistory",
        ] {
            XCTAssertTrue(keys.contains(expected), "消すキーに \(expected) が無い")
        }
        for kept in ["SessionOwnerToken", "FailSafeProfile", "InstallMarker", "deleteKeyTraceEnabled"] {
            XCTAssertFalse(keys.contains(kept), "提出用の版でも使う印は消さない: \(kept)")
        }
        // セッションの印は 4016 から提出用の版が書かない(デバッグ版と出荷前診断を入れた版だけ)。残りは消す
        for removed in ["keyboardDiagnosticsSessionActive", "keyboardDiagnosticsLastSessionID", "keyboardDiagnosticsLastHeartbeat"] {
            XCTAssertTrue(keys.contains("SettingsKeys.\(removed)"), "消すキーに \(removed) が無い")
        }
        let diagnostics = try source("KeyboardExtension/KeyboardViewController+Diagnostics.swift")
        for write in [
            "sharedDefaults.set(true, forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionActive)",
            "sharedDefaults.set(diagnosticsState.diagnosticsSessionID, forKey: SharedDefaultsKeys.keyboardDiagnosticsLastSessionID)",
            "sharedDefaults.set(false, forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionActive)",
        ] {
            let range = try XCTUnwrap(diagnostics.range(of: write), write)
            let before = diagnostics[..<range.lowerBound]
            let lastIf = try XCTUnwrap(before.range(of: "#if ", options: .backwards))
            let lastEndif = before.range(of: "#endif", options: .backwards)
            XCTAssertTrue(lastEndif == nil || lastEndif!.lowerBound < lastIf.lowerBound, "条件つきコンパイルの中にある: \(write)")
            XCTAssertTrue(diagnostics[lastIf.lowerBound...].hasPrefix("#if DEBUG || ECRITU_PRERELEASE_DIAGNOSTICS"), write)
        }
        // 文字列で書いたキー名は、キーボード側の定義と同じ
        let controller = try source("KeyboardExtension/KeyboardViewController.swift")
        XCTAssertTrue(controller.contains("static let keyboardConversionTimingSummaries = \"keyboardConversionTimingSummaries\""))
        let keyboardSources = try ["KeyboardExtension/KeyboardViewController+Diagnostics.swift", "KeyboardExtension/KeyboardViewController.swift"]
            .map { try source($0) }.joined()
        XCTAssertTrue(keyboardSources.contains("\"keyboardLaunchTimingHistory\""))
        XCTAssertTrue(keyboardSources.contains("\"keyboardLaunchSlowTimingHistory\""))

        let remove = try functionBody("static func removeLeftoverDiagnosticsIfSubmissionBuild() {", in: bootstrap)
        XCTAssertTrue(remove.contains("#if !DEBUG && !ECRITU_PRERELEASE_DIAGNOSTICS"))
        let publish = try functionBody("static func publishDeleteKeyTraceEnabled() {", in: bootstrap)
        XCTAssertTrue(publish.contains("removeLeftoverDiagnosticsIfSubmissionBuild()"))
    }

    // 3987: 診断ログのコピーに削除キーの記録も入る(別の画面にしか無いと、テスターが診断ログだけを送ってきて記録が届かない)。
    // logs の後、flight file の前に置き、普段のコピーと詳細コピーのどちらにも入れる
    func testDiagnosticsExportIncludesDeleteKeyTrace() throws {
        let diagnostics = try source("App/ContentView+Diagnostics.swift")
        let export = try functionBody("func keyboardDiagnosticsExportText(detail: Bool = false) -> String {", in: diagnostics)
        let section = try slice(export, from: "sections.append(\"--- 削除キーの記録 ---\")", to: "sections.append(\"--- flight file (crash-safe) ---\")")
        XCTAssertTrue(section.contains("stringArray(forKey: SettingsKeys.deleteKeyTraceLines)"))
        XCTAssertFalse(section.contains("detail"), "普段のコピーにも入れる")
        let logsIndex = try XCTUnwrap(export.range(of: "\"--- logs ---\"")).lowerBound
        let traceIndex = try XCTUnwrap(export.range(of: "\"--- 削除キーの記録 ---\"")).lowerBound
        XCTAssertLessThan(logsIndex, traceIndex)
    }

    // 4002(ユーザ指定): footprint の高水位の記録(流れない置き場)も診断ログのコピーに入れ、診断ログを消すときに一緒に消す
    func testDiagnosticsExportIncludesFootprintPeaks() throws {
        let diagnostics = try source("App/ContentView+Diagnostics.swift")
        let export = try functionBody("func keyboardDiagnosticsExportText(detail: Bool = false) -> String {", in: diagnostics)
        let section = try slice(export, from: "sections.append(\"--- メモリの高水位 ---\")", to: "sections.append(\"--- flight file (crash-safe) ---\")")
        XCTAssertTrue(section.contains("stringArray(forKey: SettingsKeys.footprintPeakLines)"))
        XCTAssertFalse(section.contains("detail"), "普段のコピーにも入れる")
        let clear = try functionBody("func clearKeyboardDiagnosticsState() {", in: diagnostics)
        XCTAssertTrue(clear.contains("removeObject(forKey: SettingsKeys.footprintPeakLines)"))
    }
}
