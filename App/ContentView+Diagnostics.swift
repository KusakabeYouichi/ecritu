import SwiftUI
import UIKit
import CoreFoundation
import Darwin
import Contacts

extension ContentView {
    func keyboardExtensionBundleForDiagnostics() -> Bundle? {
        guard let pluginsURL = Bundle.main.builtInPlugInsURL,
            let pluginURLs = try? FileManager.default.contentsOfDirectory(
                at: pluginsURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
            return nil
        }

        for pluginURL in pluginURLs where pluginURL.pathExtension == "appex" {
            guard let bundle = Bundle(url: pluginURL),
                let bundleID = bundle.bundleIdentifier else {
                continue
            }

            if bundleID.hasSuffix(".keyboard") {
                return bundle
            }
        }

        guard let firstPluginURL = pluginURLs.first(where: { $0.pathExtension == "appex" }) else {
            return nil
        }

        return Bundle(url: firstPluginURL)
    }

    func keyboardDiagnosticsInstallMarkerForCurrentBuild() -> String {
        let bundle = keyboardExtensionBundleForDiagnostics() ?? Bundle.main
        let bundleID = bundle.bundleIdentifier ?? "unknown.keyboard.bundle"
        let buildNumber = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?"
        return "\(bundleID)|\(buildNumber)|build"
    }

    func clearKeyboardDiagnosticsIfInstallChanged() {
        // 開発ビルド専用(Release は診断キーを書かないので掃除も不要。2785)
        #if DEBUG
        guard let defaults = Self.sharedDefaults else {
            return
        }

        let currentMarker = keyboardDiagnosticsInstallMarkerForCurrentBuild()
        let savedMarker = defaults.string(forKey: SettingsKeys.keyboardDiagnosticsInstallMarker)

        if savedMarker != currentMarker {
            // criticalLogLines は消さない(installをまたいで重大イベントの証拠を残す)
            defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsLogLines)
            defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsFlightRecorderEvents)
            defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsSessionActive)
            defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsSessionOwnerToken)
            defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsLastHeartbeat)
            defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsLastEvent)
            defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsLastSessionID)
            defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsFailSafeProfile)
            defaults.set(currentMarker, forKey: SettingsKeys.keyboardDiagnosticsInstallMarker)
        }

        keyboardDiagnosticsInstallMarker = currentMarker
        #endif
    }

    // 設定>一般>キーボード の登録状態を毎回記録する。
    // 「écritu 以外のキーボードが出る」事象には3種類あり、うち2つは拡張側にログが残らない。
    // ①attach失敗=viewDidLoadは走るので未到達としてcriticalに残る。②署名失効=拡張が起動不可。
    // ③iOSが登録一覧から外す=痕跡なし。実測(2026-08-13)では地球儀キーすら出ておらず、
    // iOSが「有効キーボードは1つだけ」と認識していた=écritu が一覧から外れていた。
    // Personal Team のプロファイルは7日で失効し、失効すると登録が外れるため③が起きる。
    // 事後に設定を見ても手遅れなので、アプリ起動ごとに登録の有無を残す。
    static let keyboardRegistrationHistoryLimit = 24

    func keyboardExtensionBundleIdentifierForDiagnostics() -> String {
        if let identifier = keyboardExtensionBundleForDiagnostics()?.bundleIdentifier {
            return identifier
        }
        let base = Bundle.main.bundleIdentifier ?? "unknown"
        return "\(base).keyboard"
    }

    func isKeyboardExtensionRegistered() -> Bool? {
        // AppleKeyboards はアプリ自身の defaults ドメインに現れる有効キーボード一覧。
        // 非公開キーのため開発ビルド専用(2026-08-31)。Release バイナリにはキー文字列ごと
        // 含めない(用途は診断の登録状態記録のみで、ユーザ向けUIは依存していない)
        #if DEBUG
        guard let enabled = UserDefaults.standard.object(forKey: "AppleKeyboards") as? [String] else {
            return nil
        }
        let identifier = keyboardExtensionBundleIdentifierForDiagnostics()
        return enabled.contains { $0 == identifier || $0.hasPrefix("\(identifier).") }
        #else
        return nil
        #endif
    }

    func recordKeyboardExtensionRegistrationState() {
        // 開発ビルド専用(AppleKeyboards 非公開キー依存。Releaseでは何も記録しない)
        #if DEBUG
        guard let defaults = Self.sharedDefaults else {
            return
        }

        let state: String
        switch isKeyboardExtensionRegistered() {
        case .some(true): state = "registered"
        case .some(false): state = "MISSING"
        case .none: state = "unknown"
        }

        var history = decodeStringArray(
            forKey: SettingsKeys.keyboardDiagnosticsRegistrationHistory,
            defaults: defaults
        )
        // 状態が変わったときだけ積む(毎起動で埋まって履歴が流れるのを防ぐ)。
        if let last = history.last, last.hasSuffix(" \(state)") {
            return
        }
        let stamp = ISO8601DateFormatter().string(from: Date())
        history.append("\(stamp) \(state)")
        if history.count > Self.keyboardRegistrationHistoryLimit {
            history.removeFirst(history.count - Self.keyboardRegistrationHistoryLimit)
        }
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: SettingsKeys.keyboardDiagnosticsRegistrationHistory)
        }
        #endif
    }

    func loadKeyboardDiagnosticsState() {
        // 診断状態は開発ビルド専用の診断セクションだけが使う(2785)
        #if DEBUG
        guard let defaults = Self.sharedDefaults else {
            keyboardDiagnosticsLogLines = []
            keyboardDiagnosticsCriticalLogLines = []
            keyboardDiagnosticsInstallMarker = ""
            keyboardDiagnosticsSessionActive = false
            keyboardDiagnosticsLastHeartbeatDate = nil
            keyboardDiagnosticsLastEvent = ""
            keyboardDiagnosticsLastSessionID = ""
            keyboardDiagnosticsFailSafeProfile = "normal"
            keyboardDiagnosticsLaunchCount = 0
            keyboardDiagnosticsAttachFailureCount = 0
            keyboardConversionLastTrace = ""
            return
        }

        keyboardDiagnosticsLogLines = decodeStringArray(
            forKey: SettingsKeys.keyboardDiagnosticsLogLines,
            defaults: defaults
        )
        keyboardDiagnosticsCriticalLogLines = decodeStringArray(
            forKey: SettingsKeys.keyboardDiagnosticsCriticalLogLines,
            defaults: defaults
        )
        keyboardDiagnosticsInstallMarker = defaults.string(
            forKey: SettingsKeys.keyboardDiagnosticsInstallMarker
        ) ?? ""
        keyboardDiagnosticsSessionActive = defaults.bool(
            forKey: SettingsKeys.keyboardDiagnosticsSessionActive
        )

        let heartbeatRawValue = defaults.double(forKey: SettingsKeys.keyboardDiagnosticsLastHeartbeat)
        keyboardDiagnosticsLastHeartbeatDate = heartbeatRawValue > 0
            ? Date(timeIntervalSince1970: heartbeatRawValue)
            : nil

        keyboardDiagnosticsLastEvent = defaults.string(
            forKey: SettingsKeys.keyboardDiagnosticsLastEvent
        ) ?? ""
        keyboardDiagnosticsLastSessionID = defaults.string(
            forKey: SettingsKeys.keyboardDiagnosticsLastSessionID
        ) ?? ""
        keyboardConversionLastTrace = defaults.string(
            forKey: SettingsKeys.keyboardConversionLastTrace
        ) ?? ""

        let failSafeRawValue = defaults.string(
            forKey: SettingsKeys.keyboardDiagnosticsFailSafeProfile
        ) ?? "normal"
        keyboardDiagnosticsFailSafeProfile = normalizedKeyboardDiagnosticsFailSafeProfile(
            failSafeRawValue
        )
        keyboardDiagnosticsLaunchCount = defaults.integer(
            forKey: SettingsKeys.keyboardDiagnosticsLaunchCount
        )
        keyboardDiagnosticsAttachFailureCount = defaults.integer(
            forKey: SettingsKeys.keyboardDiagnosticsAttachFailureCount
        )
        keyboardDiagnosticsAttachLateRecoveryCount = defaults.integer(
            forKey: SettingsKeys.keyboardDiagnosticsAttachLateRecoveryCount
        )
        keyboardDiagnosticsSpareControllerCount = defaults.integer(
            forKey: SettingsKeys.keyboardDiagnosticsSpareControllerCount
        )
        #endif
    }

    #if DEBUG
    func clearKeyboardDiagnosticsState() {
        guard let defaults = Self.sharedDefaults else {
            return
        }

        defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsLogLines)
        defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsCriticalLogLines)
        defaults.removeObject(forKey: SettingsKeys.footprintPeakLines)
        defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsFlightRecorderEvents)
        defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsSessionActive)
        defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsSessionOwnerToken)
        defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsLastHeartbeat)
        defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsLastEvent)
        defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsLastSessionID)
        defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsFailSafeProfile)
        defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsLaunchCount)
        defaults.removeObject(forKey: SettingsKeys.keyboardDiagnosticsAttachFailureCount)

        if let flightFileURL = keyboardDiagnosticsFlightFileURL() {
            try? FileManager.default.removeItem(at: flightFileURL)
        }

        loadKeyboardDiagnosticsState()
    }
    #endif

    // ──── 以下、診断セクション(開発ビルド専用 UI)からしか呼ばれない表示・書き出し系。
    // Release バイナリからログ整形・ペーストボード書き出しごと除く(2785) ────
    #if DEBUG
    func normalizedKeyboardDiagnosticsFailSafeProfile(_ rawValue: String) -> String {
        switch rawValue {
        case "normal", "elevated", "critical":
            return rawValue
        default:
            return "normal"
        }
    }

    func keyboardDiagnosticsLastHeartbeatText() -> String {
        guard let keyboardDiagnosticsLastHeartbeatDate else {
            return "記録なし"
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: keyboardDiagnosticsLastHeartbeatDate)
    }

    // キーボード拡張が書く「落ちても残る」フライトレコーダファイル。
    // ファイル名は KeyboardViewController+Diagnostics.swift 側の定義と一致させること。
    static let keyboardDiagnosticsFlightFileName = "keyboard_diagnostics_flight.log"

    // 診断ログは開発ビルド専用(#if !DEBUG で早期 return)なので、ログが空のときに
    // 「Release だから出ていない」のか「Debug なのに出ていない=異常」のかを区別できる
    // ようにビルド構成を明示する。⌘R しただけでは構成が分からないという指摘への対応(2564)
    static var buildConfigurationLabel: String {
        #if DEBUG
        return "Debug(診断ログ有効)"
        #else
        return "Release(診断ログ無効)"
        #endif
    }

    func keyboardDiagnosticsFlightFileURL() -> URL? {
        FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SettingsKeys.appGroupID
        )?.appendingPathComponent(Self.keyboardDiagnosticsFlightFileName)
    }

    func keyboardDiagnosticsFlightFileTailLines(maxLines: Int = 200) -> [String] {
        guard let url = keyboardDiagnosticsFlightFileURL(),
            let data = try? Data(contentsOf: url),
            !data.isEmpty,
            let text = String(data: data, encoding: .utf8) else {
            return []
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        return lines.suffix(maxLines).map(String.init)
    }

    // コンパクトコピーで省く定型行(解決済み調査の常設ログ: メモリ解放/プリロード/
    // 補助語彙更新 等)。記録自体は従来どおり全部残す — 問題が起きてから採れない情報を
    // 失わないため、間引くのはエクスポート時のみ。全文は「詳細コピー」で取得できる。
    static func isRoutineKeyboardDiagnosticsLine(_ line: String) -> Bool {
        // ライフサイクルの定型(セッション開始/終了・viewDidLoad・viewWillAppear は
        // attach失敗調査に必要なので残す)
        if line.contains(" viewDidAppear {") || line.contains(" viewWillDisappear {")
            || line.contains(" viewDidDisappear {") {
            return true
        }
        // 非表示時の定型メモリ解放(failSafe が normal 以外の解放は異常系なので残す)
        if line.contains("キーボード非表示でメモリ解放"), line.contains("profile=normal") {
            return true
        }
        if line.contains("システム辞書プリロードを遅延予定")
            || line.contains("システム辞書プリロード開始")
            || line.contains("システム辞書プリロード完了")
            || line.contains("キーボード非表示のため辞書プリロード予約をキャンセル") {
            return true
        }
        // 補助語彙の定常更新(indexCache=miss は再構築=要調査なので残す)
        if line.contains("補助語彙を更新"), line.contains("indexCache=hit") {
            return true
        }
        if line.contains("共有データプリウォーム遅延") || line.contains("HB textDidChange") {
            return true
        }
        // refreshKeyboardState は恒常的に 28-45ms 出る。80ms 以上だけ異常として残す
        if line.contains("refreshKeyboardState遅延"),
            let range = line.range(of: #"elapsedMs=(\d+)"#, options: .regularExpression),
            let elapsedMs = Int(line[range].dropFirst("elapsedMs=".count)),
            elapsedMs < 80 {
            return true
        }
        return false
    }

    func keyboardDiagnosticsExportText(detail: Bool = false) -> String {
        var sections: [String] = []
        sections.append("installMarker: \(keyboardDiagnosticsInstallMarker)")
        sections.append("buildConfiguration: \(Self.buildConfigurationLabel)")
        // App Group の実体。entitlement に群が無いと iOS では containerURL が nil になり、コンテナーと拡張が
        // それぞれ自分のサンドボックスに書いて「設定が届かない/拡張のログが見えない」になる(ベータテスター調査 2818)
        let appGroupContainer = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SettingsKeys.appGroupID)
        sections.append(
            "appGroup: \(SettingsKeys.appGroupID) container="
                + (appGroupContainer == nil ? "なし(entitlement に App Group が無い疑い)" : "あり")
                + " bundle=\(Bundle.main.bundleIdentifier ?? "?")"
        )
        sections.append("sessionActive: \(keyboardDiagnosticsSessionActive ? "true" : "false")")
        sections.append("failSafeProfile: \(keyboardDiagnosticsFailSafeProfile)")
        sections.append("lastHeartbeat: \(keyboardDiagnosticsLastHeartbeatText())")
        sections.append("lastSessionID: \(keyboardDiagnosticsLastSessionID)")
        sections.append("lastEvent: \(keyboardDiagnosticsLastEvent)")
        sections.append(
            "起動\(keyboardDiagnosticsLaunchCount)回 / 表示未到達(attach失敗の疑い)\(keyboardDiagnosticsAttachFailureCount)回"
                + " / 遅延復帰\(keyboardDiagnosticsAttachLateRecoveryCount)回"
                + " / 予備の個体\(keyboardDiagnosticsSpareControllerCount)回"
        )
        let registrationState: String
        switch isKeyboardExtensionRegistered() {
        case .some(true): registrationState = "登録あり"
        case .some(false): registrationState = "登録なし(iOSの有効キーボード一覧に不在)"
        case .none: registrationState = "判定不能"
        }
        sections.append("キーボード登録: \(registrationState)")
        #if DEBUG
        // 有効キーボード一覧のうち écritu 系を全部出す。別 bundle id の écritu(作者の配布版と自前ビルド等)が
        // 同居していると、使っているキーボードと開いているコンテナーが別の App Group を見て「設定が届かない」になる
        if let enabled = UserDefaults.standard.object(forKey: "AppleKeyboards") as? [String] {
            let ecrituKeyboards = enabled.filter { $0.localizedCaseInsensitiveContains("ecritu") }
            sections.append("有効キーボードのうち écritu 系: \(ecrituKeyboards.isEmpty ? "なし" : ecrituKeyboards.joined(separator: ", "))")
        }
        #endif
        let registrationHistory = Self.sharedDefaults.map {
            decodeStringArray(forKey: SettingsKeys.keyboardDiagnosticsRegistrationHistory, defaults: $0)
        } ?? []
        sections.append("登録状態の履歴(変化時のみ): \(registrationHistory.isEmpty ? "(記録なし)" : registrationHistory.joined(separator: ", "))")
        // 最後に打った読みと候補を含むので、詳細コピーのときだけ出す(テスターが普段のコピーで
        // 打った内容まで送ってしまわないように。セキュリティー検査 2026-10-25)
        sections.append("--- 最終変換トレース(デバッグ) ---")
        if detail {
            sections.append(keyboardConversionLastTrace.isEmpty ? "(記録なし)" : keyboardConversionLastTrace)
        } else {
            sections.append("(詳細コピーにだけ含めます)")
        }
        sections.append("--- critical events (ローテ保護) ---")
        if keyboardDiagnosticsCriticalLogLines.isEmpty {
            sections.append("(記録なし)")
        } else {
            sections.append(contentsOf: keyboardDiagnosticsCriticalLogLines)
        }
        sections.append("--- 追加語彙のseed外エントリ(件数のみ) ---")
        sections.append(contentsOf: ajoutVocabularyNonSeedDiagnosticsLines())
        sections.append("--- logs ---")
        if detail {
            sections.append(contentsOf: keyboardDiagnosticsLogLines)
        } else {
            let filtered = keyboardDiagnosticsLogLines.filter { !Self.isRoutineKeyboardDiagnosticsLine($0) }
            sections.append(contentsOf: filtered)
            let omitted = keyboardDiagnosticsLogLines.count - filtered.count
            if omitted > 0 {
                sections.append("(定型行\(omitted)件を省略 — 全文は詳細コピー)")
            }
        }
        // 削除キーの判断の記録(3968)も添える。別の画面([削除キーの記録(テスト版)])にしか無いと、テスターが
        // 診断ログだけを送ってきて肝心の記録が届かない(ユーザ指定 3987)。中身は時刻・経路・判断・真偽だけで、打った文字は無い
        sections.append("--- 削除キーの記録 ---")
        let deleteKeyTraceLines = Self.sharedDefaults?.stringArray(forKey: SettingsKeys.deleteKeyTraceLines) ?? []
        if deleteKeyTraceLines.isEmpty {
            sections.append("(記録なし)")
        } else {
            sections.append(contentsOf: deleteKeyTraceLines)
        }
        // footprint の高水位(4002)。診断ログは約 10 分で流れるので、50MB 以上の最大の更新はここに直近 40 行を残す
        sections.append("--- メモリの高水位 ---")
        let footprintPeakLines = Self.sharedDefaults?.stringArray(forKey: SettingsKeys.footprintPeakLines) ?? []
        if footprintPeakLines.isEmpty {
            sections.append("(記録なし)")
        } else {
            sections.append(contentsOf: footprintPeakLines)
        }
        sections.append("--- flight file (crash-safe) ---")
        var flightLines = keyboardDiagnosticsFlightFileTailLines()
        if !detail {
            // logs と重複する行と定型行を除き、クラッシュ時にしか意味を持たない差分だけ残す
            let knownLines = Set(keyboardDiagnosticsLogLines)
            flightLines = flightLines.filter {
                !knownLines.contains($0) && !Self.isRoutineKeyboardDiagnosticsLine($0)
            }
        }
        if flightLines.isEmpty {
            sections.append(detail ? "(記録なし)" : "(logsとの差分なし)")
        } else {
            sections.append(contentsOf: flightLines)
        }
        return sections.joined(separator: "\n")
    }

    // 追加語彙のうち現行 seed(appex バンドルの InitialAjoutVocabMigration.json)に無い
    // (読み, 候補) ペアを数える。手動追加分と、播種の削除同期(2338)導入以前に
    // plist から撤回されて実機に残った残骸の切り分け用。
    // 中身(読み → 候補)は本人の登録語なので出さない。一覧は [追加語彙] の [コピー] で本人が選んで送る
    // (セキュリティー検査 2026-10-25)
    func ajoutVocabularyNonSeedDiagnosticsLines() -> [String] {
        let current = loadDictionaryEntries(forKey: SettingsKeys.kanaKanjiAjoutVocabulary)
        guard let bundle = keyboardExtensionBundleForDiagnostics(),
            let seedURL = bundle.url(forResource: "InitialAjoutVocabMigration", withExtension: "json"),
            let seedData = try? Data(contentsOf: seedURL),
            let decodedSeed = try? JSONDecoder().decode([String: [String]].self, from: seedData) else {
            return ["(seed JSON をバンドルから読めませんでした)"]
        }
        var seed: [String: Set<String>] = [:]
        for (reading, candidates) in decodedSeed {
            seed[reading] = Set(candidates)
        }
        var nonSeedCount = 0
        var totalCount = 0
        for (reading, candidates) in current {
            for candidate in candidates {
                totalCount += 1
                if !(seed[reading]?.contains(candidate) ?? false) {
                    nonSeedCount += 1
                }
            }
        }
        return ["総数 \(totalCount) 件 / seed \(totalCount - nonSeedCount) 件 / seed外 \(nonSeedCount) 件"]
    }

    func copyKeyboardDiagnosticsToPasteboard(detail: Bool = false) {
#if os(iOS)
        // 表示用stateは最後のload時点のスナップショットで、その後に拡張が書いた
        // カウント/ログが反映されない(2528: 実カウント53/10に対し2.5h前の18/2を
        // エクスポートした事故)。コピーはflight fileと同時点の値を出すべきなので
        // 直前に必ず再読込する。
        loadKeyboardDiagnosticsState()
        UIPasteboard.general.string = keyboardDiagnosticsExportText(detail: detail)
#endif
    }
    #endif

    func containerDiagnosticsProcessLabel() -> String {
        let bundleID = Bundle.main.bundleIdentifier ?? "unknown.container.bundle"
        let processName = ProcessInfo.processInfo.processName
        return "\(bundleID)(\(processName))"
    }

    func containerCurrentResidentMemoryBytes() -> UInt64? {
        var info = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<integer_t>.size
        )

        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPointer, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return nil
        }

        return UInt64(info.resident_size)
    }

    // ページイン(ディスクから実メモリへ読み込んだ回数)と全フォールト数。
    // バンドル498MB(うち sqlite 417MB)の遅延ページイン+署名検証が疑わしいという仮説を
    // 検証するための計測(2591)。カーネル内で待つのでアプリ側の所要時間には現れず、
    // 「計測範囲外の6秒」の正体かどうかはこの差分で判定できる。
    func containerTaskPageEvents() -> (faults: Int, pageins: Int)? {
        var info = task_events_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_events_info>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_EVENTS_INFO), rebound, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return nil
        }

        return (Int(info.faults), Int(info.pageins))
    }

    func containerResidentMemoryMBText() -> String {
        guard let bytes = containerCurrentResidentMemoryBytes() else {
            return "unknown"
        }

        let mb = Double(bytes) / 1_048_576
        return String(format: "%.1f", mb)
    }

    func appendContainerDiagnosticsLog(
        _ event: String,
        file: String = #fileID,
        line: Int = #line,
        function: String = #function
    ) {
        // コンテナー側の診断ログも開発ビルド専用(Release では一切書かない。ガイドライン 4.4.2 / 5.1.1。2785)
        #if DEBUG
        guard let defaults = Self.sharedDefaults else {
            return
        }

        let sourceFile = (file as NSString).lastPathComponent
        let timestamp = Self.diagnosticsTimestampFormatter.string(from: Date())
        let context =
            "process=\(containerDiagnosticsProcessLabel()) rssMB=\(containerResidentMemoryMBText())"
        let entry =
            "\(timestamp) [container:\(containerDiagnosticsSessionID)] \(event) {\(context)} (\(sourceFile):\(line) \(function))"

        var lines = decodeStringArray(
            forKey: SettingsKeys.keyboardDiagnosticsLogLines,
            defaults: defaults
        )
        lines.append(entry)

        let maxLineCount = 320
        if lines.count > maxLineCount {
            lines.removeFirst(lines.count - maxLineCount)
        }

        saveStringArray(lines, forKey: SettingsKeys.keyboardDiagnosticsLogLines, defaults: defaults)
        #endif
    }

    func containerDiagnosticsElapsedMilliseconds(since start: CFAbsoluteTime) -> Int {
        max(0, Int((CFAbsoluteTimeGetCurrent() - start) * 1000))
    }

    // 起動計測の断片を溜める。段の順序どおりに並ぶよう、計測した側から呼ぶ。
    func recordBootstrapTimingPart(_ part: String) {
        // 開発ビルド専用(2785)
        #if DEBUG
        bootstrapTimingParts.append(part)
        #endif
    }

    // 起動からの経過(ms)。所要時間だけでは事象の位置が分からないため併記する。
    func containerBootstrapOffsetMilliseconds() -> Int {
        guard containerBootstrapStartedAt > 0 else {
            return -1
        }

        return containerDiagnosticsElapsedMilliseconds(since: containerBootstrapStartedAt)
    }

    // 1起動を1行にまとめて専用キーへ残す。共有ログと違い拡張側の書き込みで流れないので、
    // 遅い回と速い回を後から比べられる(起動時間はばらつくため単発の計測では判断できない)。
    func flushBootstrapTimingHistory(totalMs: Int) {
        // 起動計測の履歴も開発ビルド専用(2785)
        #if DEBUG
        guard let defaults = Self.sharedDefaults else {
            return
        }

        let timestamp = Self.diagnosticsTimestampFormatter.string(from: Date())
        // ページイン/フォールトの増分。カーネル内の待ちは所要時間に現れないので、
        // 「計測範囲外の時間」がページインによるものかをこの数で判定する。
        var pageText = ""
        if let end = containerTaskPageEvents() {
            if let start = containerBootstrapPageEventsAtStart {
                pageText = " pageins=\(end.pageins - start.pageins) faults=\(end.faults - start.faults)"
            } else {
                pageText = " pageinsTotal=\(end.pageins)"
            }
        }
        containerBootstrapPageEventsAtStart = nil
        let entry = "\(timestamp) totalMs=\(totalMs) "
            + bootstrapTimingParts.joined(separator: " ")
            + pageText
            + " rssMB=\(containerResidentMemoryMBText())"
        bootstrapTimingParts = []

        var history = decodeStringArray(
            forKey: SettingsKeys.containerBootstrapTimingHistory,
            defaults: defaults
        )
        history.append(entry)

        let maxEntryCount = 40
        if history.count > maxEntryCount {
            history.removeFirst(history.count - maxEntryCount)
        }

        saveStringArray(
            history,
            forKey: SettingsKeys.containerBootstrapTimingHistory,
            defaults: defaults
        )

        // 遅い回は別キーにも残す(通常の履歴は 40 件で流れる。時刻を覚えていなくても後から吸える)
        if totalMs >= 200 {
            var slowHistory = decodeStringArray(
                forKey: SettingsKeys.containerBootstrapSlowTimingHistory,
                defaults: defaults
            )
            slowHistory.append(entry)
            if slowHistory.count > 40 {
                slowHistory.removeFirst(slowHistory.count - 40)
            }
            saveStringArray(
                slowHistory,
                forKey: SettingsKeys.containerBootstrapSlowTimingHistory,
                defaults: defaults
            )
        }
        #endif
    }
}
