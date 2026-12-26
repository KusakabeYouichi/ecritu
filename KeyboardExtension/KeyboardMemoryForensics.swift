import Darwin
import Foundation
import SQLite3

// ============================================================================
// ★時限デバッグ装置(2611)— メモリ切迫の根本原因調査用の計測パッケージ。
//
// 原因解明・対策完了後は綺麗に剥がすこと:
//   1. `grep -rn "MEMFORENSICS" KeyboardExtension Tests` で呼び出し点を列挙して削除
//      (viewDidLoad の sink 設定 / 変換完了 note / 絵文字切替 note / census4)
//   2. 本ファイルと Tests/MemoryForensicsTests.swift を削除
//   3. pbxproj から両ファイルの登録を削除
// 本体コードへの依存はゼロ(このファイルは他から参照されるだけ)。
//
// 計測の狙い(playbook 既知原因5=malloc アリーナ保持、の帰属を取る):
//   A. 高水位台帳 noteOperation — 「どの操作が alloc 高水位を育てたか」の帰属
//   C. sqlite 自己申告      — sqlite ヒープと自前ヒープの切り分け
//   D. footprint 内訳       — internal/compressed(dirty がどこに計上されているか)
//   解剖 heapAnatomy        — ページ占有×dirty で「free済みdirtyの居場所」と
//                             「何バイトの生き残りが16KBページを釘付けにしているか」を定量化
// ============================================================================
enum MemoryForensics {
    // 台帳イベントの出力先(診断ログへ)。viewDidLoad で1回だけ設定される。
    // 変換キュー等の非 main からも呼ばれるため、設定側で main へディスパッチすること。
    nonisolated(unsafe) static var logSink: ((String) -> Void)?
    // 負荷カウンタ(2712): メモリ比較は経過時間でなく「変換回数・確定文字数」で正規化する
    // (ユーザ指摘: Facebook は眺めている時間が長く、分数では負荷が揃わない)。プロセス生涯で累積。
    nonisolated(unsafe) static var conversionCount = 0
    nonisolated(unsafe) static var committedCharacterCount = 0
    static func noteConversion() { conversionCount += 1 }
    static func noteCommitted(characters: Int) { committedCharacterCount += max(0, characters) }
    static var loadSummary: String { "load=変換\(conversionCount)回/確定\(committedCharacterCount)字" }

    // ──────────────────────────────────────────────
    // A. 高水位台帳
    // ──────────────────────────────────────────────
    private static let ledgerLock = NSLock()
    nonisolated(unsafe) private static var allocHighWaterBytes = 0
    nonisolated(unsafe) private static var ledgerEventCount = 0

    // A2. フットプリント変化台帳(2855)
    // 高水位台帳は「alloc が育ったとき」しか出ないので、alloc が動かないまま footprint だけ
    // 上がる経路(compressed への移動、malloc 外の領域、ゾンビ個体の積み上がり)を取り逃す。
    // 実機 2026-09-10 は fp 35 → 56 の上昇が 1 行も残らず、警告の直前で初めて見えた。
    // 5MB 動いたら理由付きで 1 行残す。読みは task_info 1 回で数μs、0.5 秒に 1 回までに絞る。
    nonisolated(unsafe) private static var lastLoggedFootprintMB: Double = 0
    nonisolated(unsafe) private static var lastFootprintCheckAt: CFAbsoluteTime = 0
    static let footprintDriftThresholdMB: Double = 5

    // A3. 起動の段階台帳(3273)。5MB 変化台帳は閾値を越えた時点の op しか書かないため、+10MB の増加が
    // 「プリロード開始」に帰属して見えた(実際はその前の表示・起動処理の合計)。表示のたびに段階ごとの
    // footprint と used を差分つきで 1 行ずつ残す(1 表示あたり 10 行前後)
    nonisolated(unsafe) private static var lastPhaseFootprintMB: Double = 0
    nonisolated(unsafe) private static var lastPhaseUsedMB: Double = 0
    nonisolated(unsafe) static var firstConversionPhasePending = false
    // 変化台帳の行に添える文脈(生存個体の内訳。KeyboardViewController が設定する)
    nonisolated(unsafe) static var driftExtraContext: (() -> String)?

    // A4. footprint 高水位台帳(3507)
    // 高水位台帳(A)は malloc の alloc が育ったときしか刻まず、変化台帳(A2)は 5MB 動いたときに変換の終端と
    // 診断イベントでしか読まない。実機 2026-10-11 01:1x は削除キーのバッジが fp 52 を示したのに、ログの最大は
    // 48.2(表示後 4 秒のサンプラ)で、alloc は 60MB のまま動かず 1 行も残らなかった。
    // fp がプロセス生涯の最大を 1MB 以上更新し、かつ 50MB 以上なら、操作タグ付きで 1 行と、帰属(vmTags。
    // region 走査のみで確保ゼロ・クラス表不使用なので安全)を 1 行残す。操作終端(noteOperation)のほか、
    // 削除キーのバッジが fp を読む経路(updateMemoryFailSafeProfile)からも呼ぶので、変換していない瞬間の上昇も拾う
    nonisolated(unsafe) private static var footprintHighWaterMB: Double = 0
    // 高水位の行の、流れない置き場(4002。KeyboardViewController が App Group の footprintPeakLines へ足す)
    nonisolated(unsafe) static var peakSink: (([String]) -> Void)?
    static let footprintHighWaterThresholdMB: Double = 50
    static let footprintHighWaterStepMB: Double = 1

    /// footprint 高水位の更新を刻む。`footprintMB` は呼び出し側が読み済みなら渡す(読み直しを省く。テストでも注入)。
    /// 刻んだら true
    @discardableResult
    static func noteFootprintHighWater(_ tag: @autoclosure () -> String, footprintMB: Double? = nil) -> Bool {
        #if DEBUG
        guard let footprint = footprintMB ?? currentPhysFootprintMB() else {
            return false
        }
        ledgerLock.lock()
        let previous = footprintHighWaterMB
        guard footprint >= footprintHighWaterThresholdMB,
            footprint - previous >= footprintHighWaterStepMB else {
            ledgerLock.unlock()
            return false
        }
        footprintHighWaterMB = footprint
        ledgerLock.unlock()

        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        let line = "MEMFORENSICS高水位(fp) \(String(format: "%.1f", previous))→\(String(format: "%.1f", footprint))"
            + " op=\(tag())"
            + " alloc=\(String(format: "%.1f", Double(stats.size_allocated) / 1_048_576))"
            + " used=\(String(format: "%.1f", Double(stats.size_in_use) / 1_048_576))"
            + " \(loadSummary)"
            + (driftExtraContext.map { " " + $0() } ?? "")
        let attribution = "MEMFORENSICS帰属@高水位(fp) \(vmRegionSummaryByTag())"
        logSink?(line)
        logSink?(attribution)
        // 診断ログは約 10 分で流れるので、別の置き場にも残す(4002)
        peakSink?([line, attribution])
        return true
        #else
        return false
        #endif
    }

    static func notePhase(_ name: @autoclosure () -> String) {
        #if DEBUG
        guard let footprint = currentPhysFootprintMB() else {
            return
        }
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        let used = Double(stats.size_in_use) / 1_048_576
        ledgerLock.lock()
        let previousFootprint = lastPhaseFootprintMB
        let previousUsed = lastPhaseUsedMB
        lastPhaseFootprintMB = footprint
        lastPhaseUsedMB = used
        ledgerLock.unlock()
        func signed(_ value: Double) -> String { (value >= 0 ? "+" : "") + String(format: "%.1f", value) }
        logSink?(
            "MEMFORENSICS段階 \(name()) fp=\(String(format: "%.1f", footprint))(\(signed(footprint - previousFootprint)))"
                + " used=\(String(format: "%.1f", used))(\(signed(used - previousUsed)))"
                + " alloc=\(String(format: "%.1f", Double(stats.size_allocated) / 1_048_576))"
                + (driftExtraContext.map { " " + $0() } ?? "")
        )
        #endif
    }

    static func noteFootprintDrift(_ context: @autoclosure () -> String) {
        #if DEBUG
        let now = CFAbsoluteTimeGetCurrent()

        ledgerLock.lock()
        let throttled = now - lastFootprintCheckAt < 0.5
        if !throttled {
            lastFootprintCheckAt = now
        }
        ledgerLock.unlock()

        guard !throttled, let footprint = currentPhysFootprintMB() else {
            return
        }

        ledgerLock.lock()
        let previous = lastLoggedFootprintMB
        let isFirst = previous == 0
        guard isFirst || abs(footprint - previous) >= footprintDriftThresholdMB else {
            ledgerLock.unlock()
            return
        }
        lastLoggedFootprintMB = footprint
        ledgerLock.unlock()

        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        let delta = isFirst ? 0 : footprint - previous
        logSink?(
            "MEMFORENSICSフットプリント変化"
                + (isFirst
                    ? "(ベースライン) fp=\(String(format: "%.1f", footprint))"
                    : " \(String(format: "%.1f", previous))→\(String(format: "%.1f", footprint))"
                        + "(\(delta > 0 ? "+" : "")\(String(format: "%.1f", delta)))")
                + " op=\(context())"
                + " alloc=\(String(format: "%.1f", Double(stats.size_allocated) / 1_048_576))"
                + " used=\(String(format: "%.1f", Double(stats.size_in_use) / 1_048_576))"
                + " \(loadSummary)"
                + (driftExtraContext.map { " " + $0() } ?? "")
        )
        #endif
    }

    #if DEBUG
    /// テスト用。同じプロセスで先に走ったテストが上げた高水位を消し、次の noteOperation をベースラインにする(4230)
    static func resetAllocHighWaterForTesting() {
        ledgerLock.lock()
        allocHighWaterBytes = 0
        ledgerLock.unlock()
    }
    #endif

    /// 操作の終端で呼ぶ。DefaultMallocZone の alloc(dirty 高水位)が前回記録から
    /// 1MB 以上育っていたら、操作タグ付きで台帳に刻む。コストは数μs(統計読み1回)。
    /// 初回呼び出しはベースラインとして必ず1件出る。
    static func noteOperation(_ tag: @autoclosure () -> String) {
        #if DEBUG
        // footprint 側の高水位(A4、3507)。alloc が動かない上昇もここで拾う
        noteFootprintHighWater(tag())
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        let alloc = Int(stats.size_allocated)
        ledgerLock.lock()
        let previous = allocHighWaterBytes
        guard alloc - previous >= 1_048_576 else {
            ledgerLock.unlock()
            return
        }
        allocHighWaterBytes = alloc
        ledgerEventCount += 1
        let eventNumber = ledgerEventCount
        ledgerLock.unlock()
        let grewMB = Double(alloc - previous) / 1_048_576
        let line = "MEMFORENSICS高水位#\(eventNumber)"
            + (previous == 0 ? "(ベースライン)" : " +\(String(format: "%.1f", grewMB))MB")
            + " op=\(tag())"
            + " alloc=\(String(format: "%.1f", Double(alloc) / 1_048_576))"
            + " used=\(String(format: "%.1f", Double(stats.size_in_use) / 1_048_576))"
            + " fp=\(String(format: "%.1f", currentPhysFootprintMB() ?? -1))"
        logSink?(line)
        // ★高水位時の自動解剖は停止(2626)。実機で「alloc が初めて48MBに達した高水位
        // イベントの直後に警告→per-process-limit 即死」が4回一致した(17:00/20:17/20:38 他)。
        // 解剖の釘の正体集計が objc_getClassList で全クラスを realize し、①数十MBの
        // メモリスパイク ②Contacts 系クラスの実体化(distnoted の AB 登録=誤認の元)を
        // 起こしていた疑いが濃厚 — 診断自体が死因になっては本末転倒(2603の教訓の再演)。
        // 解剖は summaryLine(軽量)だけ残し、フル解剖は必要時に手動ビルドで行う。
        if previous != 0, alloc >= 48 * 1_048_576 {
            logSink?("MEMFORENSICS概況@高水位#\(eventNumber) \(summaryLine())")
            // vmTags(タグ別のdirty集計)は region 走査のみで安全(数ms・確保ゼロ・
            // クラス表不使用)。凶器だったのは heapAnatomy のクラス表(objc_getClassList=
            // 全クラスrealize)で、そちらは停止のまま。malloc外 internal 約45MB の帰属を
            // 名指しするための本命データ(2629)
            logSink?("MEMFORENSICS帰属@高水位#\(eventNumber) \(vmRegionSummaryByTag())")
        }
        #endif
    }

    // ──────────────────────────────────────────────
    // A'. スパイク窓 noteSpikeWindow — 操作「前→後」のペア計測(2631)
    // noteOperation は SwiftUI 再構築の前に発火するため、op タグは「水位を跨いだ時点の
    // 操作」であって直前の成長の犯人とは限らない(#10 絵文字切替 +12.6MB は切替前
    // 2分間の入力分を含む)。こちらは同一操作の前後で used/alloc/fp の差分を取り、
    // その操作自身の寄与だけを名指しする。
    // ──────────────────────────────────────────────
    static func noteSpikeWindow(
        _ tag: String,
        delaySeconds: Double = 1.2,
        minDeltaMB: Double = 1.0
    ) {
        #if DEBUG
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        let usedBefore = Double(stats.size_in_use) / 1_048_576
        let allocBefore = Double(stats.size_allocated) / 1_048_576
        let fpBefore = currentPhysFootprintMB() ?? -1
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds) {
            var after = malloc_statistics_t()
            malloc_zone_statistics(nil, &after)
            let usedAfter = Double(after.size_in_use) / 1_048_576
            let allocAfter = Double(after.size_allocated) / 1_048_576
            let fpAfter = currentPhysFootprintMB() ?? -1
            // 増減どちらも記録対象(スリム化の返却量も見る。2640)
            guard abs(usedAfter - usedBefore) >= minDeltaMB
                || abs(fpAfter - fpBefore) >= minDeltaMB else { return }
            func fmt(_ value: Double) -> String { String(format: "%.1f", value) }
            logSink?(
                "MEMFORENSICSスパイク op=\(tag) 窓\(fmt(delaySeconds))s"
                    + " used=\(fmt(usedBefore))→\(fmt(usedAfter))(+\(fmt(usedAfter - usedBefore)))"
                    + " alloc=\(fmt(allocBefore))→\(fmt(allocAfter))(+\(fmt(allocAfter - allocBefore)))"
                    + " fp=\(fmt(fpBefore))→\(fmt(fpAfter))(+\(fmt(fpAfter - fpBefore)))"
                    + " \(loadSummary)"
            )
        }
        #endif
    }

    // ──────────────────────────────────────────────
    // B''. 時系列サンプラ(2726): 表示直後の used/fp を等間隔に採り1行で記録する。
    // 静的呼び出しで self を捕まえない。統計読み(malloc_zone_statistics/task_info)のみ
    // ──────────────────────────────────────────────
    static func sampleTimeline(_ tag: String, intervalSeconds: Double, sampleCount: Int) {
        #if DEBUG
        var usedSeries: [String] = []
        var fpSeries: [String] = []
        func sample(_ index: Int) {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            usedSeries.append(String(format: "%.1f", Double(stats.size_in_use) / 1_048_576))
            fpSeries.append(String(format: "%.1f", currentPhysFootprintMB() ?? -1))
            if index + 1 < sampleCount {
                DispatchQueue.main.asyncAfter(deadline: .now() + intervalSeconds) { sample(index + 1) }
            } else {
                logSink?(
                    "MEMFORENSICS推移 op=\(tag) 刻み\(String(format: "%.2f", intervalSeconds))s"
                        + " used=[\(usedSeries.joined(separator: " "))]"
                        + " fp=[\(fpSeries.joined(separator: " "))] \(loadSummary)"
                )
            }
        }
        sample(0)
        #endif
    }

    // ──────────────────────────────────────────────
    // B'. 同期区間の前後差(2654)
    // ──────────────────────────────────────────────
    // noteSpikeWindow は「呼んだ瞬間→N秒後」を測るため、同期処理(変換本体)の
    // 前後差は取れなかった(2651 の初回変換プローブは変換完了後に呼んでいたので
    // 尾だけを測っていた)。呼び出し側で区間の前に snapshot() を取り、区間の後で
    // noteSyncDelta() に渡す。alloc はほぼ単調増加なので一時ピークも Δalloc に残る。
    struct Snapshot {
        let usedMB: Double
        let allocMB: Double
        let fpMB: Double
    }

    static func snapshot() -> Snapshot {
        #if DEBUG
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Snapshot(
            usedMB: Double(stats.size_in_use) / 1_048_576,
            allocMB: Double(stats.size_allocated) / 1_048_576,
            fpMB: currentPhysFootprintMB() ?? -1
        )
        #else
        return Snapshot(usedMB: 0, allocMB: 0, fpMB: 0)
        #endif
    }

    /// 区間の終端で呼ぶ。Δalloc か |Δfp| が minDeltaMB 以上のときだけ記録する
    /// (minDeltaMB を負にすると必ず記録)。
    static func noteSyncDelta(_ tag: String, since before: Snapshot, minDeltaMB: Double = 3.0) {
        #if DEBUG
        guard let line = syncDeltaLine(tag, since: before, minDeltaMB: minDeltaMB) else { return }
        logSink?(line)
        #endif
    }

    /// noteSyncDelta の行を作るだけで、記録はしない。ログ書き込み(defaults への保存)自体が
    /// 数百 KB の一時確保を伴い、直後の区間に紛れ込むので、連続する区間計測では行を溜めて
    /// 最後にまとめて記録する(3032: 初回変換の区間計測で +4MB がログ書き込みの直後の区間に
    /// 常に付いて回った)。
    static func syncDeltaLine(_ tag: String, since before: Snapshot, minDeltaMB: Double = 3.0) -> String? {
        #if DEBUG
        let after = snapshot()
        guard after.allocMB - before.allocMB >= minDeltaMB
            || abs(after.fpMB - before.fpMB) >= minDeltaMB else { return nil }
        func fmt(_ value: Double) -> String { String(format: "%.1f", value) }
        return "MEMFORENSICS同期Δ op=\(tag)"
            + " used=\(fmt(before.usedMB))→\(fmt(after.usedMB))(+\(fmt(after.usedMB - before.usedMB)))"
            + " alloc=\(fmt(before.allocMB))→\(fmt(after.allocMB))(+\(fmt(after.allocMB - before.allocMB)))"
            + " fp=\(fmt(before.fpMB))→\(fmt(after.fpMB))(+\(fmt(after.fpMB - before.fpMB)))"
        #else
        return nil
        #endif
    }

    // ──────────────────────────────────────────────
    // C+D. sqlite 自己申告 + footprint 内訳(census4 の1行目)
    // ──────────────────────────────────────────────
    static func summaryLine() -> String {
        #if DEBUG
        // C: sqlite が malloc から借りている量(mmap は含まれない=含まれないこと自体が情報)
        let sqliteUsedMB = Double(sqlite3_memory_used()) / 1_048_576
        let sqliteHighMB = Double(sqlite3_memory_highwater(0)) / 1_048_576
        // D: footprint の内訳。internal=アプリ由来 dirty、compressed=圧縮器に居る分。
        // free済みdirtyページは internal に居座り、圧迫が進むと compressed へ移る。
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let kern = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        let vmPart: String
        if kern == KERN_SUCCESS {
            func mb(_ value: UInt64) -> String { String(format: "%.1f", Double(value) / 1_048_576) }
            vmPart = "fp=\(mb(info.phys_footprint))"
                + " internal=\(mb(UInt64(max(0, info.internal))))"
                + " compressed=\(mb(UInt64(max(0, info.compressed))))"
        } else {
            vmPart = "fp=?"
        }
        return "sqliteMB=\(String(format: "%.1f", sqliteUsedMB))"
            + "(hw=\(String(format: "%.1f", sqliteHighMB)))"
            + " \(vmPart)"
        #else
        return "off"
        #endif
    }

    // 計測各所から参照するため internal(store 側の欧文構築ゲートからの参照は 2770 で無くなった)
    static func currentPhysFootprintMB() -> Double? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let kern = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard kern == KERN_SUCCESS else { return nil }
        return Double(info.phys_footprint) / 1_048_576
    }

}

extension MemoryForensics {
    // ──────────────────────────────────────────────
    // 設定化けの監視(2624)— レイアウト系設定が勝手に変わる事象の証拠採取
    // ──────────────────────────────────────────────
    // 2026-08-22 に保存済みの配列設定(かな/ラテン/数字)が1日に3回、別々の歴史的状態へ
    // 飛んだ(qwerty/telephone/fiveByTwo/キー欠落)。écritu には配列設定を書くコードが
    // App の Picker 以外に無く、cfprefsd の plist 巻き戻り(iOS 側)を疑っている。
    // 変化の瞬間を時刻+旧新値で criticalLog に残し、次回の発生を帰属する。
    nonisolated(unsafe) private static var lastObservedLayoutSnapshot: String?

    static func noteLayoutSettingsSnapshot(_ snapshot: String) {
        #if DEBUG
        ledgerLock.lock()
        let previous = lastObservedLayoutSnapshot
        lastObservedLayoutSnapshot = snapshot
        ledgerLock.unlock()
        guard let previous, previous != snapshot else {
            return
        }
        logSink?("MEMFORENSICS設定変化 \(previous) → \(snapshot)")
        #endif
    }

    // ──────────────────────────────────────────────
    // VM リージョン走査: malloc 外の internal dirty の帰属
    // ──────────────────────────────────────────────
    // 実機解剖(2620)で footprint 71.9MB のうち malloc ヒープの dirty は約23MB しかなく、
    // 残り約45MB が malloc 外の internal と判明した。AttributeGraph(SwiftUI の依存グラフ)は
    // malloc ゾーンでなく自前の vm_allocate を使うため malloc 解剖に写らない。
    // 全リージョンを user_tag 別に dirty+swapped で集計して帰属を名指しする。
    static func vmRegionSummaryByTag() -> String {
        #if DEBUG
        var totalsByTag: [UInt32: (dirtyPages: Int, regions: Int)] = [:]
        var address: mach_vm_address_t = 0
        var iterations = 0
        while iterations < 8192 {
            iterations += 1
            var size: mach_vm_size_t = 0
            var info = vm_region_submap_info_64()
            var count = mach_msg_type_number_t(
                MemoryLayout<vm_region_submap_info_64>.size / MemoryLayout<Int32>.size
            )
            var depth: natural_t = 0
            let kern = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: Int32.self, capacity: Int(count)) { rebound in
                    ecritu_mach_vm_region_recurse(mach_task_self_, &address, &size, &depth, rebound, &count)
                }
            }
            guard kern == KERN_SUCCESS else { break }
            if info.is_submap != 0 {
                // submap は潜らず(深さ0集計で共有キャッシュ等は除外側に落ちる)、次へ
                address += size
                continue
            }
            // internal(アプリ由来 dirty)+ 圧縮器へ退避済み(どちらも footprint に計上)。
            // dirtied は「一度でも書いたページ」で、手放した後も数え続ける(cg_data が 1.4MB×個体数に見えたが、
            // メモリグラフでは常駐 32KB だった。3479)。常駐との少ない方を取り、今メモリにある書き込み済みだけを数える
            let dirty = Self.footprintPages(info)
            if dirty > 0 {
                totalsByTag[info.user_tag, default: (0, 0)].dirtyPages += dirty
                totalsByTag[info.user_tag, default: (0, 0)].regions += 1
            }
            address += size
        }
        // 主要タグ名(mach/vm_statistics.h の VM_MEMORY_*)。3287 で SDK の定義と突き合わせて直した
        // (以前は 53/54 などがずれていて、CoreGraphics のデータ領域 54 を tcmalloc と表示していた)
        func tagName(_ tag: UInt32) -> String {
            switch tag {
            case 0: return "untagged"
            case 1: return "malloc"
            case 2: return "malloc_small"
            case 3: return "malloc_large"
            case 4: return "malloc_huge"
            case 6: return "realloc"
            case 7: return "malloc_tiny"
            case 8: return "malloc_large_reusable"
            case 9: return "malloc_large_reused"
            case 11: return "malloc_nano"
            case 12: return "malloc_medium"
            case 13: return "malloc_prob_guard"
            case 20: return "mach_msg"
            case 21: return "iokit"
            case 30: return "stack"
            case 31: return "guard"
            case 32: return "shared_pmap"
            case 33: return "dylib"
            case 34: return "objc_dispatchers"
            case 35: return "unshared_pmap"
            case 41: return "foundation"
            case 42: return "coregraphics"
            case 43: return "coreservices"
            case 50: return "ats"
            case 51: return "layerkit(CA)"
            case 52: return "cgimage"
            case 53: return "tcmalloc"
            case 54: return "cg_data"
            case 55: return "cg_shared"
            case 56: return "cg_framebuffers"
            case 57: return "cg_backingstores"
            case 58: return "cg_xalloc"
            case 60: return "dyld"
            case 61: return "dyld_malloc"
            case 62: return "sqlite"
            case 68: return "coreimage"
            case 70: return "imageio"
            case 73: return "os_alloc_once"
            case 74: return "libdispatch"
            case 75: return "accelerate"
            case 76: return "coreui"
            case 77: return "coreuifile"
            case 78: return "genealogy"
            case 82: return "swift_runtime"
            case 83: return "swift_metadata"
            case 88: return "iosurface"
            case 100: return "ioaccelerator"
            case 103: return "coreui_cached_image"
            case 104: return "colorsync"
            case 240: return "AttributeGraph?"
            case 241: return "AttributeGraph?"
            default: return "tag\(tag)"
            }
        }
        let sorted = totalsByTag.sorted { $0.value.dirtyPages > $1.value.dirtyPages }.prefix(12)
        let parts = sorted.map { entry in
            let mb = Double(entry.value.dirtyPages) * 16384 / 1_048_576
            return "\(tagName(entry.key))=\(String(format: "%.1f", mb))MB(\(entry.value.regions)r)"
        }
        return "vmTags[\(parts.joined(separator: " "))]"
        #else
        return "off"
        #endif
    }

    // footprint に効くページ数(3479): 今メモリにある書き込み済み(dirtied と resident の少ない方)+ 圧縮退避済み
    static func footprintPages(_ info: vm_region_submap_info_64) -> Int {
        min(Int(info.pages_dirtied), Int(info.pages_resident)) + Int(info.pages_swapped_out)
    }

    // CoreGraphics のデータ領域(VM タグ 54 = cg_data)の量と、領域ごとの大きさ(KB、大きい順)。
    // 正体の切り分け用(3441): どの操作で増えるかを面の切り替えごとに記録し、領域の大きさから画像の寸法を推す
    static func cgDataRegionSummary() -> String {
        #if DEBUG
        var sizesKB: [Int] = []
        var address: mach_vm_address_t = 0
        var iterations = 0
        while iterations < 8192 {
            iterations += 1
            var size: mach_vm_size_t = 0
            var info = vm_region_submap_info_64()
            var count = mach_msg_type_number_t(
                MemoryLayout<vm_region_submap_info_64>.size / MemoryLayout<Int32>.size
            )
            var depth: natural_t = 0
            let kern = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: Int32.self, capacity: Int(count)) { rebound in
                    ecritu_mach_vm_region_recurse(mach_task_self_, &address, &size, &depth, rebound, &count)
                }
            }
            guard kern == KERN_SUCCESS else { break }
            if info.is_submap == 0, info.user_tag == 54 {
                let dirty = Self.footprintPages(info)
                if dirty > 0 {
                    sizesKB.append(dirty * 16)
                }
            }
            address += size
        }
        let totalMB = Double(sizesKB.reduce(0, +)) / 1024
        let sizes = sizesKB.sorted(by: >).prefix(30).map(String.init).joined(separator: ",")
        return "cg_data=\(String(format: "%.1f", totalMB))MB(\(sizesKB.count)r) KB[\(sizes)]"
        #else
        return "off"
        #endif
    }
}

// mach_vm_region_recurse も同様に直接束ねる(自タスクへの照会は entitlement 不要)。呼ぶのはデバッグ版の計測だけ(4016)
#if DEBUG
@_silgen_name("mach_vm_region_recurse")
private func ecritu_mach_vm_region_recurse(
    _ targetTask: mach_port_name_t,
    _ address: UnsafeMutablePointer<mach_vm_address_t>,
    _ size: UnsafeMutablePointer<mach_vm_size_t>,
    _ nestingDepth: UnsafeMutablePointer<natural_t>,
    _ info: UnsafeMutablePointer<Int32>,
    _ infoCount: UnsafeMutablePointer<mach_msg_type_number_t>
) -> kern_return_t
#endif
