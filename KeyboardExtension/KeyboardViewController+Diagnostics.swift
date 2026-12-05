import SwiftUI
import UIKit
import CoreFoundation
import Darwin

// 診断ログのメモリ内バッファー(2707): 改行区切りの 1 本の連続テキスト(Data)。保存もそのまま書く。
// 読み手(diagnosticsLogLines / アプリの decodeStringArray)は旧 JSON 形式も受け付ける。
// 以前は個体(VC)ごとに持ち、保存のたびに共有設定を自分の写しで丸ごと上書きしていた。個体は同じプロセスに
// 6〜8 体いるので、早く読み込んだ個体が後から書くと、その間にほかの個体が書いた行が消えていた(テスター実機の
// ログで 11:53〜12:18 が丸ごと無く、12:18 直前に表示されていた個体の起動・表示の行も無かった。削除キーが
// 効かなかった時刻の行がこれで消えた。3985)。プロセスで 1 つにして、どの個体も同じものに足す。
// 追記はメインだけでなく候補生成キュー(e93b85ae)からも来るので、変異はすべて lock の下で行なう(3111。
// 無防備だと切り詰めの removeSubrange が範囲外で SIGTRAP)
final class DiagnosticsLogStore: @unchecked Sendable {
    static let shared = DiagnosticsLogStore()
    let lock = NSLock()
    // nil=未ロード(次の追記で共有設定から読む)
    var textBuffer: Data?
    var lineCount = 0
    // 共有設定へ書いていない行がある(2704: 非 critical 行は 5 秒後にまとめて書く)
    var isDirty = false
    var flushWorkItem: DispatchWorkItem?
    #if DEBUG
    // フライトレコーダー(終了直前 6 秒のイベント列)のバッファーも同じ理由でプロセスで 1 つ(3985)。
    // 個体ごとだと、ある個体の保存がほかの個体の記録を上書きし、落ちる直前の様子が別の個体の古い列に差し替わっていた。
    // nil=未ロード。flightIsDirty は共有設定へ書いていないイベントがある
    var flightEvents: [KeyboardViewController.DiagnosticsFlightRecorderEvent]?
    var flightLastPersistedAt: TimeInterval = 0
    var flightIsDirty = false
    #endif
}

// 診断まわりの帳簿状態。VC本体の状態肥大を防ぐため分離(挙動不変の移動)。
extension KeyboardViewController {
    final class DiagnosticsState {
        var diagnosticsSessionID = UUID().uuidString
        var diagnosticsSessionStartedAt = Date()
        let diagnosticsControllerID = UUID().uuidString
        #if DEBUG
        var diagnosticsFlightRecorderLastObservedAt: [String: TimeInterval] = [:]
        #endif
        // 診断ログとフライトレコーダーのメモリ内バッファーは個体ごとでなくプロセスで 1 つ(DiagnosticsLogStore、3985)。
        // 毎打鍵の UserDefaults ラウンドトリップを避け、永続化は2秒スロットル+重要イベント即時+ライフサイクルでフラッシュ
        // deinit 中は true。解体中の self への weak 参照(DispatchWorkItem の [weak self])は
        // ObjC ランタイムが "Cannot form weak reference" で即クラッシュさせる(2704 で混入、
        // 閉じるたびに落ちて launchd の3連続クラッシュ判定→起動拒否→Apple キーボードに
        // 落ちていた。8/29 19:12 実機ログで確定)。deinit 中は同期保存に切り替える。
        var diagnosticsIsDeinitializing = false
        var diagnosticsHeartbeatLastPersistedAt: TimeInterval = 0
        var diagnosticsLastPersistedFailSafeProfile: MemoryFailSafeProfile?
        // 診断: 押下表示残留(赤キー)を watchdog が強制解除した回数(セッション累計)。
        var stuckTouchForceClearCount = 0
        // 診断: このセッションで受けたメモリ警告の回数。2回目以降は最終手段として
        // 連文節LM(sqlite)もアンロードする(初回は ef56d52 の方針どおり保持)。
        // footprint のセッション最大値(MB、切り上げ)。**publish しない** ─ レイアウト経路から
        // @Published を書くと再描画→レイアウトの輪になる(2921)
        var memoryFootprintPeakMB = 0
        // footprint の直近の値(MB、四捨五入)。でばぐ表示の「今の値」(ユーザ指定 3298)。最大値と同じく publish しない
        var memoryFootprintCurrentMB = 0
        // footprint のプロセス生涯の最大値(MB、切り上げ)。セッション側は viewWillAppear で
        // 0 に戻すので「いつか 45 を超えた」記録が消える。拡張プロセスはアプリ切替をまたいで
        // 1 時間以上生きるため、その間の水位を残す方が切迫の追跡に効く(ユーザ指定 2924)。
        // 個体(VC)ごとの帳簿に置いていたため、キーボードを閉じて開くたび 0 に戻り「45 が出て次で消えた」に
        // なっていた(ユーザ報告 3115)。プロセス単位の static に移す
        static var memoryFootprintProcessPeakMB = 0
        var memoryFootprintProcessPeakMB: Int {
            get { Self.memoryFootprintProcessPeakMB }
            set { Self.memoryFootprintProcessPeakMB = newValue }
        }
        var memoryWarningCountThisSession = 0
        // 診断: 警告の「バースト」数。iOS は警告を数百ms内に複数回投げる(実測 16:44:42 に0.6秒で
        // 4回)ので、2秒以内の連続は1イベントとして数える。表示は バースト(実回数) の形(2702)
        var memoryWarningBurstCountThisSession = 0
        var lastMemoryWarningAt: CFAbsoluteTime = 0
    }
}

extension KeyboardViewController {
    func physicalMemoryGBText() -> String {
        let physicalMemoryGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        return String(format: "%.1f", physicalMemoryGB)
    }

    func diagnosticsProcessLabel() -> String {
        let bundleID = Bundle.main.bundleIdentifier ?? "unknown.keyboard.bundle"
        let processName = ProcessInfo.processInfo.processName
        return "\(bundleID)(\(processName))"
    }

    func diagnosticsProcessID() -> Int32 {
        getpid()
    }

    func diagnosticsSessionOwnerToken() -> String {
        "\(diagnosticsProcessID()):\(diagnosticsState.diagnosticsControllerID)"
    }

    func currentResidentMemoryBytes() -> UInt64? {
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

    // iOS の jetsam 判定に使われる phys_footprint。RSS(resident_size)と違い
    // 共有/クリーンページや mmap を含まないため、実際の強制終了圧の指標になる。
    func currentFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )

        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPointer, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return nil
        }

        return UInt64(info.phys_footprint)
    }

    func currentFootprintMB() -> Double? {
        guard let bytes = currentFootprintBytes() else {
            return nil
        }

        return Double(bytes) / 1_048_576
    }

    func diagnosticsFootprintMBText() -> String {
        guard let bytes = currentFootprintBytes() else {
            return "unknown"
        }

        let mb = Double(bytes) / 1_048_576
        return String(format: "%.1f", mb)
    }

    func diagnosticsResidentMemoryMBText() -> String {
        guard let bytes = currentResidentMemoryBytes() else {
            return "unknown"
        }

        let mb = Double(bytes) / 1_048_576
        return String(format: "%.1f", mb)
    }

    // 今この瞬間、別インスタンスがセッションのオーナーかどうか。lostActiveOwnershipAt は
    // 降格時に立つ一度きりのフラグなので、破壊的な解放の直前には現在値を取り直す。
    func isConfirmedNonOwnerSession() -> Bool {
        guard let sharedDefaults,
            let activeOwnerToken = sharedDefaults.string(
                forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionOwnerToken
            ),
            !activeOwnerToken.isEmpty else {
            return false
        }

        return activeOwnerToken != diagnosticsSessionOwnerToken()
    }

    func shouldSuppressHeavyOperations(reason: String) -> Bool {
        guard let sharedDefaults,
            let activeOwnerToken = sharedDefaults.string(
                forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionOwnerToken
            ),
            !activeOwnerToken.isEmpty else {
            didApplyInactiveSessionMitigation = false
            return false
        }

        let currentOwnerToken = diagnosticsSessionOwnerToken()

        guard activeOwnerToken != currentOwnerToken else {
            didApplyInactiveSessionMitigation = false
            return false
        }

        // 別個体が画面を持っている間に届いた更新。この個体は予備(表示予定なし)の可能性が高い(3147)
        observedAnotherInstanceAsDisplayOwner = true

        let now = CFAbsoluteTimeGetCurrent()

        if now - lastInactiveSessionSuppressionLogAt >= 1.0 {
            appendKeyboardDiagnosticsLog(
                "多重生存中の非アクティブインスタンスで重い更新を抑止 reason=\(reason) activeOwner=\(activeOwnerToken) currentOwner=\(currentOwnerToken)",
                file: #fileID,
                line: #line,
                function: #function
            )
            lastInactiveSessionSuppressionLogAt = now
        }

        if !didApplyInactiveSessionMitigation {
            // 共有キャッシュ(連絡先 compact/LM/活用)は静的でプロセス共有。降格した個体のトリムで捨てると、
            // 表示中の個体の bootstrap が同じ blob を復号し直し(連絡先: alloc +4MB の新規領域)、
            // 断片化した空きに収まらず alloc が 4MB 刻みで伸びるラチェットになっていた
            // (実機ログ 2026-09-27 03:25 JST: 60→64→68 の直後に iOS のメモリ警告 fp 60.8)。
            // 通常の非表示と同じ温存方針(honorsSlimmingToggle)に揃える。ビュー階層の解放と観測停止は従来どおり
            performHiddenKeyboardMemoryTrim(
                reason: "inactiveSession-\(reason)",
                releaseHostingView: view.window == nil,
                includeSystemCaches: true,
                honorsSlimmingToggle: true
            )
            // 非アクティブ(ゾンビ)側は通知の受信そのものを止めて不活性化する。iOS が旧
            // インスタンスを保持し続ける間(数分に及ぶことがある)、共有設定変更通知や
            // watchdog で無駄に起こされないように。再アクティブ化時は viewWillAppear が
            // observer を再登録する(2411)。
            stopObservingSettingsDidChange()
            stopMarkedTextWatchdog()
            // オーナー権を得ていた間に予約した起動処理(bootstrap/辞書プリロード)も取り消す。
            // 双子起動の敗者が遅延実行で重い処理を走らせない(オーナー復帰時は viewWillAppear→
            // viewDidAppear が bootstrap を再予約する)。
            keyboardBootstrapWorkItem?.cancel()
            keyboardBootstrapWorkItem = nil
            dictionaryPreloadWorkItem?.cancel()
            dictionaryPreloadWorkItem = nil
            if lostActiveOwnershipAt == 0 {
                lostActiveOwnershipAt = CFAbsoluteTimeGetCurrent()
                logLiveControllerCensus(trigger: "inactive-\(reason)")
                scheduleZombieSurvivalCanary()
            }
            didApplyInactiveSessionMitigation = true
        }

        return true
    }

    // ──── 多重生存センサス(原因特定用のでばぐ計測)────
    // 生存インスタンス一覧を UIKit アンカー付きでログする。window/superview/parent が全て無く
    // 当方保持(hosting/observer/watchdog)も無いのに CF参照数が残っていれば、保持者は
    // プロセス外=UIKit/システム側と確定できる。
    func instanceAnchorSummary() -> String {
        let v = viewIfLoaded
        let age = String(format: "%.1f", CFAbsoluteTimeGetCurrent() - controllerCreatedAt)
        let zombieSec = lostActiveOwnershipAt > 0
            ? String(format: "%.1f", CFAbsoluteTimeGetCurrent() - lostActiveOwnershipAt)
            : "-"
        // addr はメモリーグラフ(leaks --trace)で保持経路を辿るための実アドレス(3107)
        return "id=\(diagnosticsState.diagnosticsControllerID.prefix(8)) addr=\(String(UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque()), radix: 16)) age=\(age)s zombie=\(zombieSec)s"
            + " window=\(v?.window != nil) superview=\(v?.superview != nil)"
            + " parentVC=\(parent != nil) hosting=\(hostingController != nil)"
            + " observing=\(isObservingSettingsDidChange)"
            + " retain=\(CFGetRetainCount(self))"
    }

    func logLiveControllerCensus(trigger: String) {
        let controllers = KeyboardViewController.liveControllerCensus.allObjects
        guard controllers.count >= 2 else {
            return
        }
        let summaries = controllers.map { $0.instanceAnchorSummary() }.joined(separator: " | ")
        appendKeyboardDiagnosticsLog(
            "多重生存センサス alive=\(controllers.count) trigger=\(trigger) [\(summaries)]",
            critical: true,
            file: #fileID,
            line: #line,
            function: #function
        )
        sweepForgottenDetachedControllers(trigger: trigger)
    }

    // 生存個体の内訳(3273): 表示中 / 使われなくなって 5 分以内 / 1 時間以内 / それ以上 / 降格経路なし(不明)
    static func liveControllerIdleSummary() -> String {
        let now = CFAbsoluteTimeGetCurrent()
        var shown = 0, within5m = 0, within1h = 0, over1h = 0, unknown = 0
        for controller in liveControllerCensus.allObjects {
            if controller.viewIfLoaded?.window != nil {
                shown += 1
            } else if controller.lostActiveOwnershipAt > 0 {
                let idle = now - controller.lostActiveOwnershipAt
                if idle < 300 { within5m += 1 } else if idle < 3600 { within1h += 1 } else { over1h += 1 }
            } else {
                unknown += 1
            }
        }
        return "個体[表示\(shown) 5分内\(within5m) 1時間内\(within1h) 1時間超\(over1h) 不明\(unknown)]"
    }

    // 忘れられた離脱個体の掃除(3199)。
    // 既存の回収機構(ゾンビ・カナリア、releaseHostingViewIfZombie、メモリ警告3回目の強制解放)は
    // すべて lostActiveOwnershipAt > 0 = 降格経路を通ったことを前提にしている。降格は
    // shouldSuppressHeavyOperations が「その個体に更新が届いたとき」にしか走らないので、
    // 更新が来なくなった個体はどの機構からも見えない。実測(2026-09-24 08:17 JST の実機ログ):
    //   id=68540833 age=1032.6s window=false superview=false parentVC=false hosting=true
    //   observing=true retain=6 zombie=-s
    // ビュー木から完全に外れているのに SwiftUI 階層と設定通知の observer を17分抱えたままで、
    // ログには解放も見送りも1行も出ていなかった(=誰も見ていない)。1体あたり used 約2MB。
    // 誤爆(表示中のキーボードを壊す、2604)を防ぐため、対象は次を全て満たすものだけにする:
    //   - 降格経路を通っていない(通った個体はカナリアの担当なので二重に触らない)
    //   - window/superview/parentVC/host.view.window が全て無い=完全離脱
    //   - 生成から60秒以上(iOS が取り付ける前の投機生成個体を巻き込まない)
    //   - 別に表示中の個体が実在する(自分が唯一の表示個体なら絶対に触らない)
    func sweepForgottenDetachedControllers(trigger: String) {
        let controllers = KeyboardViewController.liveControllerCensus.allObjects
        let hasDisplayedSibling = controllers.contains { $0.viewIfLoaded?.window != nil }
        guard hasDisplayedSibling else {
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        var releasedCount = 0
        for controller in controllers where controller !== self {
            guard let host = controller.hostingController else {
                continue
            }
            let isEligible = ForgottenDetachedControllerGate.isEligible(
                hasBeenDemoted: controller.lostActiveOwnershipAt > 0,
                ageSeconds: now - controller.controllerCreatedAt,
                isInWindow: controller.viewIfLoaded?.window != nil,
                hasSuperview: controller.viewIfLoaded?.superview != nil,
                hasParent: controller.parent != nil,
                isHostingViewInWindow: host.view.window != nil,
                hasDisplayedSibling: hasDisplayedSibling
            )
            guard isEligible else {
                continue
            }
            // 対象個体のアンカー付きログは releaseDetachedKeyboardResources 側が残す
            controller.releaseDetachedKeyboardResources(
                reason: "forgottenDetached-\(trigger)",
                logLabel: "忘れられた離脱個体の保持物を解放"
            )
            releasedCount += 1
        }
        guard releasedCount > 0 else {
            return
        }
        // 解放したビュー階層のページをOSへ返す(2646 と同じ理由。malloc が抱えたままだと fp が動かない)
        let beforeText = diagnosticsFootprintMBText()
        malloc_zone_pressure_relief(nil, 0)
        appendKeyboardDiagnosticsLog(
            "忘れられた離脱個体の掃除を完了 count=\(releasedCount)"
                + " footprintMB=\(beforeText)→\(diagnosticsFootprintMBText())",
            critical: true,
            file: #fileID,
            line: #line,
            function: #function
        )
    }

    // ゾンビ・カナリア: 降格から一定時間後に弱参照で生存確認し、まだ生きていれば
    // アンカーを再ダンプする(何も強参照しないので延命はしない)。
    // 併せてビュー階層の解放を再試行する: 降格時点の一度きりの解放判定
    // (shouldSuppressHeavyOperations の releaseHostingView: view.window == nil)は、
    // その瞬間まだ window に載っていると false になり、didApplyInactiveSessionMitigation
    // により二度と試されない。実測(2570 census)でゾンビ2体が80分/97分ビュー階層を
    // 抱えたまま生存しており、footprint 固定費の主因だった(2574)。
    func scheduleZombieSurvivalCanary() {
        // 30s は window から外れたゾンビだけを穏当に回収する。それでも生き残る個体は
        // window に載ったままなので、120s 以降は window 条件を外して解放する。
        for delay in [30.0, 120.0, 300.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.lostActiveOwnershipAt > 0 else {
                    return
                }
                self.appendKeyboardDiagnosticsLog(
                    "ゾンビ生存確認 +\(Int(delay))s \(self.instanceAnchorSummary())",
                    critical: true,
                    file: #fileID,
                    line: #line,
                    function: #function
                )
                self.releaseHostingViewIfZombie(
                    reason: "zombieCanary+\(Int(delay))s",
                    ignoringWindowAttachment: delay >= 120.0
                )
            }
        }
    }

    // 非表示のゾンビが抱えるビュー階層(UIHostingController+SwiftUI階層)を解放する。
    // 表示中(window あり)やオーナー復帰後は何もしない。再表示時は
    // ensureKeyboardViewIfNeeded が再構築する。
    func releaseHostingViewIfZombie(reason: String, ignoringWindowAttachment: Bool = false) {
        guard lostActiveOwnershipAt > 0, let host = hostingController else {
            return
        }
        if ignoringWindowAttachment {
            // 長期滞留カナリアからの再試行。window に載ったままのゾンビも対象にする。
            // 実測(2582 census)で zombie=109.8s のインスタンスが window=true のため
            // 上の条件で毎回弾かれ、SwiftUI 階層を抱えたまま生存していた。旧入力
            // ウィンドウに載り続けること自体が漏れなので window は判断材料にしない。
            // 誤爆(表示中のキーボードを消す)を防ぐため、代わりに二つ確認する:
            //   - viewWillAppear を通っていない(observer 未登録=再表示されていない)
            //   - 今この瞬間も別インスタンスがオーナーである
            // オーナートークンが「不在」の場合も解放する(2601)。降格させた側の
            // インスタンスが破棄されるとき releaseKeyboardSessionOwnershipIfHeld() が
            // トークンを消すため、降格済みインスタンスから見ると不在が普通に起きる。
            // isConfirmedNonOwnerSession() は不在を false(=確認できない)として扱うので、
            // それだけを条件にすると解放が永久に走らなかった(実測: 2601 で
            // ゾンビ生存確認 +120s/+300s が発火しても hosting=true のまま23分滞留)。
            // 不在は「誰もオーナーを主張していない」状態で、表示中なら viewWillAppear が
            // 必ず主張するので、不在かつ observer 未登録なら表示中ではないと判断できる。
            // 「トークン不在なら解放してよい」は危険だった(2604で撤回)。表示中の A が
            // 投機生成の B に一瞬オーナーを奪われ、B が破棄されてトークンを消すと、
            // 画面に出たままの A が解放対象になってしまう(=表示中のキーボードを壊す)。
            // 代わりに「他に生きて表示中のインスタンスが実在するか」を直接見る。
            // これなら自分が唯一の表示インスタンスのときは絶対に解放しない。
            let hasOtherActiveController = KeyboardViewController.liveControllerCensus.allObjects
                .contains { other in
                    other !== self
                        && other.lostActiveOwnershipAt == 0
                        && other.isObservingSettingsDidChange
                }
            // ビュー木から完全に外れている(window/superview/parentVC 全て無し)ゾンビは、
            // オーナー確認が取れなくても解放してよい(2646)。表示中のキーボードは必ず
            // window を持つ(2604 の誤爆は window=true の個体をトークン不在だけで解放
            // しようとしたのが原因)。全インスタンス降格中はオーナー不在かつ他アクティブ
            // 無しになり、hosting を抱えた降格個体が解放されずに正味常駐を押し上げていた
            // (2026-08-25 0:49 の死: 見送り3連発の後 fp61.8 で per-process-limit)。
            let fullyDetached = viewIfLoaded?.window == nil
                && viewIfLoaded?.superview == nil
                && parent == nil
                && host.view.window == nil
            // window 残留ゾンビの温存(2653): 実測(2026-08-25 16:48〜16:54 の Facebook 死)で
            // 二つ判明した。(1) ホストは同一コントローラを48分再利用し続け、canary が解放する
            // たびに再表示時の SwiftUI 再構築(数百ms)をユーザに強いていた。(2) その解放は
            // footprint を 1MB も下げなかった(56.3→56.3 / 59.1→59.1、解放分は malloc
            // ラチェット内に消える)。よって window 階層に残っている個体=再利用され得る個体は
            // fp に余裕がある間(<50MB)は温存し、危険域では 2582 以来の解放を維持する。
            if !fullyDetached,
                let footprintMB = currentFootprintMB(),
                footprintMB < 50 {
                appendKeyboardDiagnosticsLog(
                    "ゾンビ解放を温存(window残留・再利用待ち) reason=\(reason)"
                        + " footprintMB=\(String(format: "%.1f", footprintMB))",
                    critical: true,
                    file: #fileID,
                    line: #line,
                    function: #function
                )
                return
            }
            // 適応型 keep-1(2652): 解放理由が fullyDetached だけ(=2646 で新設した経路)の
            // 場合、直近まで使っていた個体1体はビューを温存する — Facebook↔メモ 等の往復で
            // 戻った瞬間の SwiftUI 再構築(数百ms)を避ける。footprint 45MB 以上なら温存せず
            // 従来どおり解放(死の実測条件 alive≥4 かつ fp>55 から十分手前で安全側へ)。
            if fullyDetached,
                !isObservingSettingsDidChange,
                !isConfirmedNonOwnerSession(),
                !hasOtherActiveController,
                let footprintMB = currentFootprintMB(),
                footprintMB < 45 {
                let isMostRecentDetached = KeyboardViewController.liveControllerCensus.allObjects
                    .filter { $0.lostActiveOwnershipAt > 0 && $0.hostingController != nil }
                    .max(by: { $0.lostActiveOwnershipAt < $1.lostActiveOwnershipAt })
                    .map { $0 === self } ?? false
                if isMostRecentDetached {
                    appendKeyboardDiagnosticsLog(
                        "ゾンビ解放を温存(keep-1) reason=\(reason)"
                            + " footprintMB=\(String(format: "%.1f", footprintMB))",
                        critical: true,
                        file: #fileID,
                        line: #line,
                        function: #function
                    )
                    return
                }
            }
            guard !isObservingSettingsDidChange,
                isConfirmedNonOwnerSession() || hasOtherActiveController || fullyDetached else {
                // 弾いた理由を残す。ログに「ゾンビ生存確認」だけが並んで解放が来ないとき、
                // どちらのゲートで止まったのかが分からず調査が遠回りになった(2601)。
                appendKeyboardDiagnosticsLog(
                    "ゾンビ解放を見送り reason=\(reason)"
                        + " observing=\(isObservingSettingsDidChange)"
                        + " confirmedNonOwner=\(isConfirmedNonOwnerSession())"
                        + " otherActive=\(hasOtherActiveController)"
                        + " detached=\(fullyDetached)",
                    critical: true,
                    file: #fileID,
                    line: #line,
                    function: #function
                )
                return
            }
        } else {
            guard view.window == nil, host.view.window == nil else {
                return
            }
        }
        let beforeMB = currentFootprintMB()
        let beforeSnapshot = MemoryForensics.snapshot()
        let layersBefore = retainedLayerSummary()
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        stripHostingViewForRelease(host)
        hostingController = nil
        releaseBackgroundGradientLayerForRelease()
        logRetainedLayersAfterRelease(reason: "zombie-\(reason)", layersBefore: layersBefore)
        lastRenderConfiguration = nil
        // 解放したビュー階層のページをOSへ返す(2646)。実測でビュー解放だけでは
        // footprint が動かなかった(57.7→57.7)— malloc が抱えたままだった
        malloc_zone_pressure_relief(nil, 0)
        let beforeText = beforeMB.map { String(format: "%.1f", $0) } ?? "?"
        appendKeyboardDiagnosticsLog(
            "ゾンビのビュー階層を解放 reason=\(reason) footprintMB=\(beforeText)→\(diagnosticsFootprintMBText())"
                + " " + (MemoryForensics.syncDeltaLine("痩せ", since: beforeSnapshot, minDeltaMB: -1) ?? "")
                + " idle=\(lostActiveOwnershipAt > 0 ? String(format: "%.0f", CFAbsoluteTimeGetCurrent() - lostActiveOwnershipAt) : "-")s",
            critical: true,
            file: #fileID,
            line: #line,
            function: #function
        )
    }

    // ホストと背景の層を外したときの記録(調査用 3462)。外す前の層の要約と、外した直後・1.5 秒後の cg_data を並べる
    // (描画物の返却は Core Animation の次のコミットで起きるので、直後だけでは減ったか分からない)。
    // deinit からは呼ばれない(weak self を作ってよい経路)
    func logRetainedLayersAfterRelease(reason: String, layersBefore: String) {
        let cgNow = MemoryForensics.cgDataRegionSummary()
        let layersAfter = retainedLayerSummary()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else {
                return
            }
            self.appendKeyboardDiagnosticsLog(
                "層の後始末 reason=\(reason) 前{\(layersBefore)} 後{\(layersAfter)} 直後 \(cgNow) 1.5秒後 \(MemoryForensics.cgDataRegionSummary())"
                    + " alive=\(Self.liveControllerCensus.allObjects.count)",
                critical: true
            )
        }
    }

    // honorsSlimmingToggle: 通常の非表示時(viewWillDisappear/viewDidDisappear)だけ true。
    // メモリ警告・ゾンビ不活性化・attach失敗の後始末は生存機構なのでトグルに関係なく実行する(2640)
    func performHiddenKeyboardMemoryTrim(
        reason: String,
        releaseHostingView: Bool,
        includeSystemCaches: Bool,
        honorsSlimmingToggle: Bool = false
    ) {
        let slimmingActive = !honorsSlimmingToggle || isSuspendMemorySlimmingEnabled
        pendingRefreshKeyboardStateRequests = 0
        isRefreshKeyboardStateAsyncScheduled = false
        activeConversion = nil
        // 診断のバッファー(ログとフライトレコーダー。プロセスで 1 つ、3985)は、降格時に書き出して手放す(2603。
        // 個体ごとに持っていた頃は alive=10→37.0MB / 12→40.6MB / 15→46.7MB と1体あたり約1.3MB増えていた)。
        // 手放すのは、アプリの[消す]を次の追記で読み直すため
        persistBufferedKeyboardDiagnostics()
        Self.releaseDiagnosticsLogBufferAfterPendingWrites()
        clearComposingState()
        clearRecentKanaPlainCommitUpgradeContext()
        lastSynchronizedContextBeforeInputTail = ""
        lastSynchronizedContextBeforeInputLength = 0
        invalidateTextContextCache()

        keyboardHeightLockReleaseWorkItem?.cancel()
        keyboardHeightLockReleaseWorkItem = nil
        keyboardHeightLockValue = nil
        keyboardHeightLockReleaseTime = 0

        dictionaryPreloadWorkItem?.cancel()
        dictionaryPreloadWorkItem = nil

        keyboardBootstrapWorkItem?.cancel()
        keyboardBootstrapWorkItem = nil

        sharedDataPrewarmWorkItem?.cancel()
        sharedDataPrewarmWorkItem = nil

        clearSupplementaryLexiconCandidatesForMemoryTrim()

        // 共有キャッシュ(補助語彙 compact/LM/活用/かな識別/連絡先)の破棄は、通常の非表示では
        // 高水位のときだけ(A/B 2727)。実測(8/30、推移サンプラ): 破棄で返る used は −2.2〜−2.7MB、
        // 次のセッションの最初の変換で作り直すコストは used +3.4(瞬間ピーク +7)/alloc +8 で、
        // 安定運転では差し引き損。さらに作り直しの確保が断片化した空きに収まらず alloc が
        // 4MB 刻みで伸びる(56→60→64)ラチェットの機構でもあった。警告・ゾンビ不活性化・attach
        // 失敗の後始末(honorsSlimmingToggle=false)は従来どおり無条件に捨てる
        let hiddenFootprintMB = currentFootprintMB() ?? 0
        let keepsSharedCachesWhileHidden = Self.keepsSharedCachesWhileHidden(
            honorsSlimmingToggle: honorsSlimmingToggle,
            profile: memoryFailSafeProfile,
            footprintMB: hiddenFootprintMB
        )
        if !keepsSharedCachesWhileHidden {
            clearContactCandidatesIfNeeded(refreshKeyboardState: false)
        }

        // 変換キャッシュ破棄はスリム化設定に従う(オフ=調査時など、破棄も返却もしない)
        if slimmingActive, !keepsSharedCachesWhileHidden {
            if includeSystemCaches {
                kanaKanjiConverter.clearAllCaches()
            } else {
                kanaKanjiConverter.clearSharedDataCaches()
            }
        }

        if releaseHostingView,
            let host = hostingController {
            let layersBefore = retainedLayerSummary()
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            stripHostingViewForRelease(host)
            hostingController = nil
            releaseBackgroundGradientLayerForRelease()
            logRetainedLayersAfterRelease(reason: reason, layersBefore: layersBefore)
        }

        lastRenderConfiguration = nil

        // free済みdirtyページをOSへ返す(2640)。キャッシュ解放だけでは malloc が
        // ページを抱えたままで footprint が下がらず(実測: 退出後も alloc 68MB 据え置き)、
        // 長寝プロセスが高水位のまま叩き起こされて per-process-limit 即死→
        // 再起動ペナルティ(40秒→141秒とエスカレート)→Apple KB 化していた。
        // 寝る瞬間に返却しておけば起床時の最初の変換(+4MB)に耐えられる。
        if slimmingActive {
            malloc_zone_pressure_relief(nil, 0)
            #if DEBUG
            // 以下の帰属・内訳の集計は診断ログにしか出ないので、ログ本体と同じく DEBUG だけで組み立てる(3313)
            // VM タグ別の帰属(malloc 外の untagged/tcmalloc/CoreAnimation 等)は高水位更新時にしか
            // 出ないため、alloc が張り付いた長いセッションでは比較材料が取れなかった。非表示時に
            // fp≥30 なら120秒に1回だけ記録する(走査は数ms)。2713
            if let fp = currentFootprintMB(), fp >= 30,   // 2715 で閉じる時の fp が 33 前後に下がり 40 では記録されなくなった
                CFAbsoluteTimeGetCurrent() - Self.lastHiddenAttributionLogAt >= 120 {
                Self.lastHiddenAttributionLogAt = CFAbsoluteTimeGetCurrent()
                appendKeyboardDiagnosticsLog(
                    "MEMFORENSICS帰属@非表示 fp=\(String(format: "%.1f", fp)) \(MemoryForensics.loadSummary) \(MemoryForensics.vmRegionSummaryByTag()) \(MemoryForensics.cgDataRegionSummary())",
                    critical: true
                )
                // 内訳(3208): used 28〜31MB のうち変換キャッシュは Mac の模擬で 7.5MB 止まりだった。
                // 残りが UI 側か自前構造かを実機で切り分けるため、ゾーン別 used/alloc・キャッシュ件数・
                // 常駐構造の概算・静的表の概算を同じタイミングで残す(件数の集計だけで軽い)
                appendKeyboardDiagnosticsLog(
                    "MEMFORENSICS内訳@非表示 \(Self.diagnosticsAllMallocZonesSummary())"
                        + " | \(kanaKanjiConverter.diagnosticsCacheCountsSummary())"
                        + " | \(kanaKanjiConverter.store.diagnosticsStructureBytesSummary())"
                        + " | \(Self.diagnosticsStaticCatalogBytesSummary())",
                    critical: true
                )
            }
            #endif
            // MEMFORENSICS(時限計測 2640): スリム化の返却量(1MB以上動いたときだけ記録)
            MemoryForensics.noteSpikeWindow("スリム化(\(reason))")
        }

        updateKeyboardDiagnosticsHeartbeat(
            event: "キーボード非表示でメモリ解放 reason=\(reason) releaseView=\(releaseHostingView) clearSystem=\(includeSystemCaches)"
                + " caches=\(keepsSharedCachesWhileHidden ? "kept" : "cleared")(fp\(String(format: "%.1f", hiddenFootprintMB)))"
                + " slim=\(slimmingActive ? "on" : "off") profile=\(memoryFailSafeProfile.rawValue)",
            appendLog: true
        )
    }

    // ★実機でのヒープ解剖(malloc 全ブロック列挙)は禁止(2667)。2666 で「非表示直後・fp40〜55」に
    // 仕込んだ census2/4 が初回発火で fp 39.6→77MB(+37MB、1.5秒)の即死を起こした(8/26 15:24、
    // カーネルログ確定)。プロセス内の列挙はヒープ規模に比例した一時確保を行うため、ゲートを
    // どこに置いても安全にならない。断片化の解剖は simulator 上の heap/vmmap 等で行う。

    // 予防的な malloc アリーナ返却(2658)。変換直後に footprint が閾値を超えていたら
    // pressure_relief でページを OS へ返す。iOS のメモリ警告は fp≈58(上限77の75%)で
    // 来るため、その手前(50MB)で返しておけば警告に至りにくい。
    // 効果はログ「予防スリム化」で計測する(返却量が常にゼロなら閾値か頻度を見直す)
    static let preventiveReliefFootprintMB: Double = 50
    // 横画面は面ごとに別レイアウトを組むぶん確保が増え、同じ上限(77MB)に早く近づく。
    // 予防の返却をひと回り早く始める(ユーザー報告 3186: 横画面で削除キーが黄色になった)
    static let preventiveReliefFootprintMBLandscape: Double = 42
    // 通常の非表示で共有キャッシュを捨てはじめる footprint(A/B 2727。performHiddenKeyboardMemoryTrim 参照)。
    // 警告は fp≈60 で届くので、その手前では作り直しコストの方が高い分を温存する
    // 55 → 60(3250): 長寿命プロセスの非表示時の土台が 55〜58 に育つと毎回の非表示で捨て、次のセッションで
    // 作り直す(used +3.4 / alloc +4〜8)ため、土台が高いほど断片化が進む自己増幅になっていた。
    // 軽減(elevated)の閾値 62 の手前まで温存する
    // 60 → 55(4036): 温存したまま 57MB で閉じ、開き直した直後に面を かな へ戻すと一時的に +7MB 確保されて
    // 62MB で警告が届いた(実機 2026-12-05 23:39。ラテン文字 AZERTY から出るときの確保はシミュレーターでも +7MB を再現。
    // 外す面と作る面が同じ瞬間に並ぶ SwiftUI の内部の確保で、アプリ側からは減らせなかった)。同じ晩の記録では、捨てた後は
    // 51.5MB まで下がり alloc も 64MB のまま育たなかったので、3250 の「閉じるたびに捨てて作り直す」繰り返しにはならない
    static let hiddenCacheClearMinFootprintMB: Double = 55

    // 通常の非表示で共有キャッシュを温存するか(performHiddenKeyboardMemoryTrim)
    static func keepsSharedCachesWhileHidden(
        honorsSlimmingToggle: Bool,
        profile: MemoryFailSafeProfile,
        footprintMB: Double
    ) -> Bool {
        honorsSlimmingToggle && profile == .normal && footprintMB < hiddenCacheClearMinFootprintMB
    }
    static let preventiveReliefMinimumInterval: CFAbsoluteTime = 3
    nonisolated(unsafe) static var lastPreventiveReliefAt: CFAbsoluteTime = 0
    nonisolated(unsafe) static var lastPreventiveReliefLogAt: CFAbsoluteTime = 0
    nonisolated(unsafe) static var lastHiddenAttributionLogAt: CFAbsoluteTime = 0

    // 回転直後の後始末(3186)。横画面は面ごとに別のレイアウトを組むため、回転のたびに
    // 前の向きのビュー群が捨てられ、その跡地が malloc アリーナに残る(返らないと次の面で
    // 4MB 刻みに伸びる=既知のラチェット)。捨てたページを OS へ返し、幅に依存する
    // 補助語彙の候補も落とす。走査は数ms で、次に必要になれば作り直される
    func performRotationMemoryTrim() {
        guard isSuspendMemorySlimmingEnabled else {
            return   // 「キーボードが閉じたときにメモリを整理」トグルに追従する
        }
        let before = currentFootprintMB() ?? 0
        clearSupplementaryLexiconCandidatesForMemoryTrim()
        // 高いときは共有キャッシュ(辞書 JSON)も落とす。回転は面を組み直す区切りなので、
        // 作り直しの痛みが最も軽いタイミング(3186)
        if before >= Self.rotationTrimClearCachesFootprintMB {
            kanaKanjiConverter.store.clearSystemDictionaryJSONCaches()
            kanaKanjiConverter.clearSharedDataCaches()
        }
        malloc_zone_pressure_relief(nil, 0)
        let after = currentFootprintMB() ?? 0
        guard abs(before - after) >= 1 || before >= Self.rotationTrimLogFootprintMB else {
            return
        }
        appendKeyboardDiagnosticsLog(
            "回転後の整理 fp=\(String(format: "%.1f", before))→\(String(format: "%.1f", after))",
            critical: true
        )
    }

    static let rotationTrimLogFootprintMB: Double = 40
    // 回転時に共有キャッシュまで捨てる高さ。通常の非表示(55)より低くてよい ─ 回転は
    // どのみち面を組み直すので、作り直しの費用が相対的に小さい
    static let rotationTrimClearCachesFootprintMB: Double = 45

    func performPreventiveMallocReliefIfNeeded() {
        guard isSuspendMemorySlimmingEnabled else {
            return   // 「キーボードが閉じたときにメモリを整理」トグルに追従する
        }
        let now = CFAbsoluteTimeGetCurrent()
        // 横画面は同じ上限に早く近づくので、返却を始める高さを下げる(定数コメント参照。3186)
        let isLandscape = view.window?.windowScene?.interfaceOrientation.isLandscape
            ?? (traitCollection.verticalSizeClass == .compact)
        let threshold = isLandscape
            ? Self.preventiveReliefFootprintMBLandscape
            : Self.preventiveReliefFootprintMB
        guard now - Self.lastPreventiveReliefAt >= Self.preventiveReliefMinimumInterval,
            let footprintMB = currentFootprintMB(),
            footprintMB >= threshold else {
            return
        }
        Self.lastPreventiveReliefAt = now
        var before = malloc_statistics_t()
        malloc_zone_statistics(nil, &before)
        malloc_zone_pressure_relief(nil, 0)
        var after = malloc_statistics_t()
        malloc_zone_statistics(nil, &after)
        let returnedMB = Double(before.size_allocated - after.size_allocated) / 1_048_576
        // 返却があった時は毎回、返却ゼロの高水位は60秒に1行に間引く(2704)。以前は fp≥55 で
        // 3秒おきに critical 行を書き続け、その保存(320行 JSON 化)自体がヒープを荒らしていた
        if returnedMB < 0.5 {
            guard footprintMB >= 55,
                now - Self.lastPreventiveReliefLogAt >= 60 else {
                return
            }
        }
        Self.lastPreventiveReliefLogAt = now
        appendKeyboardDiagnosticsLog(
            "予防スリム化 footprintMB=\(String(format: "%.1f", footprintMB))→\(diagnosticsFootprintMBText())"
                + " allocMB=\(String(format: "%.1f", Double(before.size_allocated) / 1_048_576))"
                + "→\(String(format: "%.1f", Double(after.size_allocated) / 1_048_576))"
                + " usedMB=\(String(format: "%.1f", Double(after.size_in_use) / 1_048_576))",
            critical: true,
            file: #fileID,
            line: #line,
            function: #function
        )
    }

    func updateMemoryFailSafeProfile(trigger: String) {
        guard let footprintMB = currentFootprintMB() else {
            return
        }

        // でばぐ可視化用にセッション最大値を更新(切り上げ)。ここは viewDidLayoutSubviews →
        // makeRenderConfiguration から呼ばれるレイアウト経路なので publish しない(2921)
        diagnosticsState.memoryFootprintPeakMB = max(
            diagnosticsState.memoryFootprintPeakMB,
            Int(footprintMB.rounded(.up))
        )
        diagnosticsState.memoryFootprintCurrentMB = Int(footprintMB.rounded())
        // footprint 高水位台帳(MEMFORENSICS A4、3507)。バッジが読む fp をそのまま渡し、変換していない瞬間の
        // 上昇(ゾンビ個体の積み上がり・面の切替)も操作タグ付きで残す
        MemoryForensics.noteFootprintHighWater("バッジ更新:\(trigger)", footprintMB: footprintMB)
        diagnosticsState.memoryFootprintProcessPeakMB = max(
            diagnosticsState.memoryFootprintProcessPeakMB,
            diagnosticsState.memoryFootprintPeakMB
        )

        let nextProfile = nextMemoryFailSafeProfile(for: footprintMB)

        guard nextProfile != memoryFailSafeProfile else {
            return
        }

        let previousProfile = memoryFailSafeProfile
        memoryFailSafeProfile = nextProfile
        persistKeyboardDiagnosticsFailSafeProfile()

        appendKeyboardDiagnosticsLog(
            "メモリフェイルセーフ遷移 \(previousProfile.rawValue) -> \(nextProfile.rawValue) trigger=\(trigger) footprintMB=\(String(format: "%.1f", footprintMB))",
            critical: true,
            file: #fileID,
            line: #line,
            function: #function
        )

        switch nextProfile {
        case .normal:
            break
        case .elevated:
            kanaKanjiConverter.clearSharedDataCaches()
        case .critical:
            kanaKanjiConverter.clearAllCaches()
        }

        if previousProfile == .critical,
            nextProfile != .critical {
            applyDeferredSharedSettingsCatchUpIfNeeded(trigger: trigger)
        }
    }

    func applyDeferredSharedSettingsCatchUpIfNeeded(trigger: String) {
        guard hasDeferredSharedSettingsCatchUp,
            memoryFailSafeProfile != .critical else {
            return
        }

        guard view.window != nil || hostingController != nil else {
            return
        }

        hasDeferredSharedSettingsCatchUp = false

        appendKeyboardDiagnosticsLog(
            "critical中に保留した共有設定反映を再開 trigger=\(trigger) profile=\(memoryFailSafeProfile.rawValue)",
            file: #fileID,
            line: #line,
            function: #function
        )

        kanaKanjiConverter.clearSharedDataCaches()
        refreshContactCandidatesIfNeeded(force: true)
        refreshKeyboardStateAsync()
    }

    func nextMemoryFailSafeProfile(for footprintMB: Double) -> MemoryFailSafeProfile {
        let elevatedStart = Self.memoryFailSafeElevatedStartMB
        let criticalStart = Self.memoryFailSafeCriticalStartMB
        let recoverDelta = Self.memoryFailSafeRecoverDeltaMB

        switch memoryFailSafeProfile {
        case .normal:
            if footprintMB >= criticalStart {
                return .critical
            }

            if footprintMB >= elevatedStart {
                return .elevated
            }

            return .normal
        case .elevated:
            if footprintMB >= criticalStart {
                return .critical
            }

            if footprintMB < elevatedStart - recoverDelta {
                return .normal
            }

            return .elevated
        case .critical:
            if footprintMB >= criticalStart - recoverDelta {
                return .critical
            }

            if footprintMB >= elevatedStart - recoverDelta {
                return .elevated
            }

            return .normal
        }
    }

    func diagnosticsRuntimeContext() -> String {
        "process=\(diagnosticsProcessLabel()) pid=\(diagnosticsProcessID()) controllerID=\(diagnosticsState.diagnosticsControllerID) rssMB=\(diagnosticsResidentMemoryMBText()) footprintMB=\(diagnosticsFootprintMBText()) failSafe=\(memoryFailSafeProfile.rawValue)"
    }

    func persistKeyboardDiagnosticsFailSafeProfile(in defaults: UserDefaults? = nil) {
        // 毎ハートビートで同値を書き直さない(変化時のみ)。
        guard memoryFailSafeProfile != diagnosticsState.diagnosticsLastPersistedFailSafeProfile else {
            return
        }
        let targetDefaults = defaults ?? sharedDefaults
        targetDefaults?.set(
            memoryFailSafeProfile.rawValue,
            forKey: SharedDefaultsKeys.keyboardDiagnosticsFailSafeProfile
        )
        diagnosticsState.diagnosticsLastPersistedFailSafeProfile = memoryFailSafeProfile
    }

    func diagnosticsLogLines(
        from defaults: UserDefaults,
        key: String = SharedDefaultsKeys.keyboardDiagnosticsLogLines
    ) -> [String] {
        if let data = defaults.data(forKey: key) {
            return Self.diagnosticsLogLines(fromStoredData: data)
        }

        if let raw = defaults.array(forKey: key) {
            return raw.compactMap { $0 as? String }
        }

        return []
    }

    // 保存形式は2種: 旧 JSON 配列("[" 始まり)と、2707 以降の改行区切りテキスト
    static func diagnosticsLogLines(fromStoredData data: Data) -> [String] {
        if data.first == UInt8(ascii: "["),
            let decoded = try? JSONDecoder().decode([String].self, from: data) {
            return decoded
        }
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
    }

    // 連続テキストバッファへ1行追記し、上限行数を超えた分を先頭から落とす
    static func appendDiagnosticsLogLine(_ line: String, to buffer: inout Data, lineCount: inout Int, maxLineCount: Int) {
        // 一時配列を作らず String の UTF-8 バッファから直接コピーする(追記ごとの小片確保を避ける)
        var text = line
        text.withUTF8 { bytes in buffer.append(bytes) }
        buffer.append(UInt8(ascii: "\n"))
        lineCount += 1
        let excess = lineCount - maxLineCount
        guard excess > 0 else { return }
        var seen = 0
        var cut = 0
        for (offset, byte) in buffer.enumerated() where byte == UInt8(ascii: "\n") {
            seen += 1
            if seen == excess {
                cut = offset + 1
                break
            }
        }
        if cut > 0 {
            buffer.removeSubrange(0..<cut)
            lineCount -= excess
        }
    }

    func saveDiagnosticsLogLines(
        _ lines: [String],
        to defaults: UserDefaults,
        key: String = SharedDefaultsKeys.keyboardDiagnosticsLogLines
    ) {
        defaults.set(Data((lines.joined(separator: "\n") + "\n").utf8), forKey: key)
    }

    // 診断ログの保存は裏の直列のキューで行なう(3847)。以前は main で、1 行ごとに 160KB の Data と設定 3 つを書き、
    // 重要な行はさらに重要ログ全体を読んで足して書き直していて、打鍵の途中で時々 1 フレームを塞いでいた。
    // 直列なので書く順は呼んだ順のまま。解体中(diagnosticsIsDeinitializing)はその場で書く(後で動く作業を残さない)
    static let diagnosticsWriteQueue = DispatchQueue(label: "ecritu.diagnosticsWrite", qos: .utility)

    func performDiagnosticsWrite(_ write: @escaping () -> Void) {
        if diagnosticsState.diagnosticsIsDeinitializing {
            write()
        } else {
            Self.diagnosticsWriteQueue.async(execute: write)
        }
    }

    // 削除キーの判断の記録(DeleteKeyTrace 3968)を表示のたびに整える。記録するのは TestFlight から入れた版
    // (アプリが共有設定に true を書く)とデバッグ版だけ。表示のたびに共有設定の行で置き換えるのは、アプリの[消す]で
    // 消した後に、プロセスに残った古い行を書き戻さないため(消える前の行は viewWillDisappear で書き済み)。
    // 書き込みは診断ログと同じ裏のキュー。self を捕まえない(解体中の個体から呼ばれても安全)
    func startDeleteKeyTrace() {
        let defaults = sharedDefaults
        #if DEBUG
        let isEnabled = true
        #elseif ECRITU_PRERELEASE_DIAGNOSTICS
        let isEnabled = defaults?.bool(forKey: SharedDefaultsKeys.deleteKeyTraceEnabled) ?? false
        #else
        // 提出用の版(App Store・審査)は、アプリが書いた印に関わらず記録しない(4012)
        let isEnabled = false
        #endif
        DeleteKeyTrace.isEnabled = isEnabled
        guard isEnabled, let defaults else {
            DeleteKeyTrace.onPersist = nil
            DeleteKeyTrace.replaceLines(with: [])
            return
        }
        DeleteKeyTrace.replaceLines(with: defaults.stringArray(forKey: SharedDefaultsKeys.deleteKeyTraceLines) ?? [])
        DeleteKeyTrace.onPersist = { lines in
            Self.diagnosticsWriteQueue.async {
                defaults.set(lines, forKey: SharedDefaultsKeys.deleteKeyTraceLines)
            }
        }
    }

    func saveDiagnosticsLogText(_ text: Data, to defaults: UserDefaults) {
        performDiagnosticsWrite {
            defaults.set(text, forKey: SharedDefaultsKeys.keyboardDiagnosticsLogLines)
        }
    }

    // 表示未到達の監視: viewDidLoad後この秒数以内にviewWillAppearが来なければ、
    // 「iOSがリモートビューを取り付けずシステムキーボードへフォールバックした疑い」として
    // critical logへ累積カウント付きで記録する(2521)。プロセス内の遅延ではなく
    // ホスト側の接続失敗を数えるのが目的(2518事象: viewDidLoad 4ms完了後29秒未表示)。
    // 正常時のviewDidLoad→viewWillAppearは数百ms以内なので5秒は誤検知しない余裕。
    static let keyboardAttachWatchdogDelaySec: TimeInterval = 5
    // 遅延発火の許容幅。asyncAfterのタイマーはプロセスsuspend中は進まないため、
    // キーボード退場直後にiOSが投機生成した未表示VCの分が、次回resume時にまとめて
    // 遅延発火する(2528実測: viewDidLoad後21.6秒)。真性のattach失敗はほぼ定刻
    // (実測5.0〜5.3秒)に発火するので、これを超える遅れは失敗として数えない。
    static let keyboardAttachWatchdogLateFireToleranceSec: TimeInterval = 5

    // 見張りと「表示に至らなかった個体の解放」はどのビルドでも動かす(3351)。以前は丸ごと出荷前診断
    // (ECRITU_PRERELEASE_DIAGNOSTICS)の中にあり、App Store 版(0)だけ未表示の個体が保持物を抱えたまま
    // 滞留し、テスターが使っている版よりメモリに弱くなっていた(提出前監査 第3回)。
    // 起動・未到達・予備・遅延復帰の回数の記録だけを出荷前診断に残す(ユーザーの入力文字は含まないが、
    // App Store 版には入れない。3009)
    func startKeyboardAttachWatchdog() {
#if ECRITU_PRERELEASE_DIAGNOSTICS
        if let sharedDefaults {
            let launchCount =
                sharedDefaults.integer(forKey: SharedDefaultsKeys.keyboardDiagnosticsLaunchCount) + 1
            sharedDefaults.set(launchCount, forKey: SharedDefaultsKeys.keyboardDiagnosticsLaunchCount)
        }
#endif

        let scheduledAt = CFAbsoluteTimeGetCurrent()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else {
                return
            }
            self.keyboardAttachWatchdogWorkItem = nil
            let elapsedSec = CFAbsoluteTimeGetCurrent() - scheduledAt
            if elapsedSec > Self.keyboardAttachWatchdogDelaySec + Self.keyboardAttachWatchdogLateFireToleranceSec {
                self.appendKeyboardDiagnosticsLog(
                    "表示未到達watchdogの遅延発火を偽陽性として除外(suspend跨ぎ・投機生成VCの疑い) 実経過\(String(format: "%.1f", elapsedSec))秒",
                    critical: true
                )
                self.releaseNeverDisplayedKeyboardResources(reason: "lateFire")
                return
            }
            // 監視開始より後に別インスタンスが表示されていれば、ユーザーは écritu を見ている
            // (2531実測: 同一プロセスで2秒差の連続発火)。iOS の投機生成VCであって attach
            // 失敗ではないので数えない。
            if KeyboardViewController.lastAttachedViewWillAppearAt > scheduledAt {
                self.appendKeyboardDiagnosticsLog(
                    "表示未到達watchdogを偽陽性として除外(同一プロセスで別インスタンスが表示済み=投機生成VC) 実経過\(String(format: "%.1f", elapsedSec))秒",
                    critical: true
                )
                self.releaseNeverDisplayedKeyboardResources(reason: "otherInstanceAttached")
                return
            }
            // 予備の個体(定数コメント参照。3147)は未到達に数えない。別勘定で残す
            if self.observedAnotherInstanceAsDisplayOwner {
#if ECRITU_PRERELEASE_DIAGNOSTICS
                if let defaults = self.sharedDefaults {
                    let spareCount =
                        defaults.integer(forKey: SharedDefaultsKeys.keyboardDiagnosticsSpareControllerCount) + 1
                    defaults.set(spareCount, forKey: SharedDefaultsKeys.keyboardDiagnosticsSpareControllerCount)
                    self.appendKeyboardDiagnosticsLog(
                        "予備の個体として除外(読み込み中に別個体が画面を持っていた) 累計\(spareCount)回",
                        critical: true
                    )
                }
#endif
                self.releaseNeverDisplayedKeyboardResources(reason: "spareController")
                return
            }
#if ECRITU_PRERELEASE_DIAGNOSTICS
            guard let defaults = self.sharedDefaults else {
                self.releaseNeverDisplayedKeyboardResources(reason: "noDefaults")
                return
            }
            let failureCount =
                defaults.integer(forKey: SharedDefaultsKeys.keyboardDiagnosticsAttachFailureCount) + 1
            defaults.set(failureCount, forKey: SharedDefaultsKeys.keyboardDiagnosticsAttachFailureCount)
            let totalLaunchCount =
                defaults.integer(forKey: SharedDefaultsKeys.keyboardDiagnosticsLaunchCount)
            self.appendKeyboardDiagnosticsLog(
                "表示未到達(attach失敗の疑い) viewDidLoad後\(Int(Self.keyboardAttachWatchdogDelaySec))秒viewWillAppear未到達 累計\(failureCount)回/起動\(totalLaunchCount)回",
                critical: true
            )
            // 遅延復帰の判定用に「未到達と数えた」ことを覚えておく。ホスト接続の再確立に
            // 数秒かかるケース(実測6.5秒)では、この後 viewWillAppear が来る。真の失敗と
            // 区別できないと統計が実態からずれる(2564)
            self.keyboardAttachWatchdogFiredAt = CFAbsoluteTimeGetCurrent()
            // 失敗時の同居状況を残す(3145)。実測ではこの端末の未到達が全て「長生きプロセスに
            // ゾンビ個体が溜まった状態」で起きており、相関を確かめるため。直前に別個体が
            // 画面に出ていたか(=投機生成の疑い)も添える
            let sinceOtherAttached = KeyboardViewController.lastAttachedViewWillAppearAt > 0
                ? String(format: "%.1f", CFAbsoluteTimeGetCurrent() - KeyboardViewController.lastAttachedViewWillAppearAt)
                : "なし"
            self.appendKeyboardDiagnosticsLog(
                "未到達の周辺 別個体の最終表示から\(sinceOtherAttached)秒 生存\(KeyboardViewController.liveControllerCensus.allObjects.count)個"
                    + " 窓=\(self.view.window != nil) 親=\(self.parent != nil)",
                critical: true
            )
            self.logLiveControllerCensus(trigger: "attachFailure")
#endif
            self.releaseNeverDisplayedKeyboardResources(reason: "attachFailure")
        }
        keyboardAttachWatchdogWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.keyboardAttachWatchdogDelaySec,
            execute: workItem
        )
    }

    func cancelKeyboardAttachWatchdog() {
        keyboardAttachWatchdogWorkItem?.cancel()
        keyboardAttachWatchdogWorkItem = nil
    }

    // watchdog が「表示未到達」と数えた後に viewWillAppear が来たケース。ホスト接続の
    // 再確立が遅かっただけで attach は最終的に成立しているので、失敗カウントを取り消して
    // 遅延復帰として記録する。ユーザー体験としては「その待ち時間だけ純正キーボードが出る」
    // という別の問題なので、遅延そのものは残す(2564)。
    func recordKeyboardAttachLateRecoveryIfNeeded() {
        guard let firedAt = keyboardAttachWatchdogFiredAt else {
            return
        }
        keyboardAttachWatchdogFiredAt = nil
        let lateSec = CFAbsoluteTimeGetCurrent() - firedAt
        guard let defaults = sharedDefaults else {
            return
        }
        let failureCount = defaults.integer(forKey: SharedDefaultsKeys.keyboardDiagnosticsAttachFailureCount)
        if failureCount > 0 {
            defaults.set(failureCount - 1, forKey: SharedDefaultsKeys.keyboardDiagnosticsAttachFailureCount)
        }
        let lateCount =
            defaults.integer(forKey: SharedDefaultsKeys.keyboardDiagnosticsAttachLateRecoveryCount) + 1
        defaults.set(lateCount, forKey: SharedDefaultsKeys.keyboardDiagnosticsAttachLateRecoveryCount)
        let totalDelaySec = Self.keyboardAttachWatchdogDelaySec + lateSec
        appendKeyboardDiagnosticsLog(
            "表示未到達から遅延復帰(attach失敗ではない) viewDidLoad→viewWillAppear=\(String(format: "%.1f", totalDelaySec))秒"
                + " 累計遅延復帰\(lateCount)回 / 未到達\(max(failureCount - 1, 0))回",
            critical: true
        )
    }

    // 表示されたインスタンスがオーナー権(重い処理を担う権利)を主張する。viewWillAppear から
    // 呼ぶ。オーナー権を viewDidLoad で主張しないのは startKeyboardDiagnosticsSession の
    // コメント参照(投機生成VCによる横取りを防ぐ)。
    // どのビルドでも動かす(3351)。以前は出荷前診断(ECRITU_PRERELEASE_DIAGNOSTICS)の中にあり、App Store 版(0)では
    // オーナー権の印が書かれず、shouldSuppressHeavyOperations が常に false = 多重生存した非表示の個体の重い処理を
    // 抑えられなかった。書くのはプロセス番号とセッションの UUID だけ(ユーザーの入力文字は含まない)
    func claimKeyboardSessionOwnership() {
        guard let sharedDefaults else {
            return
        }
        let token = diagnosticsSessionOwnerToken()
        let storedToken = sharedDefaults.string(
            forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionOwnerToken
        )
        guard storedToken != token else {
            return
        }
        sharedDefaults.set(token, forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionOwnerToken)
        didApplyInactiveSessionMitigation = false
        appendKeyboardDiagnosticsLog(
            "表示インスタンスがオーナー権を取得 previousOwner=\(storedToken ?? "none") currentOwner=\(token)"
        )
    }

    // オーナー権を手放す(未表示のまま解放されるインスタンス用)。保持したままだと
    // 表示中のインスタンスが抑止分岐に落ち続ける。
    func releaseKeyboardSessionOwnershipIfHeld() {
        guard let sharedDefaults else {
            return
        }
        let token = diagnosticsSessionOwnerToken()
        guard sharedDefaults.string(
            forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionOwnerToken
        ) == token else {
            return
        }
        sharedDefaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionOwnerToken)
    }

    // 表示に至らなかったインスタンスの保持物を解放する(2532)。
    // iOS が取り付けなかった VC は自分がセッションのオーナーだと思っているため、
    // 非アクティブ降格経路(shouldSuppressHeavyOperations)の trim が発動せず、
    // hostingController(SwiftUIビュー階層)と Darwin observer を抱えたまま滞留する
    // (2531実測: 未表示のまま683秒/655秒生存、同時4インスタンスでメモリ警告5回・
    // フェイルセーフcritical昇格2回・LMキャッシュ縮小に至っていた)。
    // 後から iOS が同じ VC を表示する可能性は残るため、破棄ではなく解放に留める
    // (viewWillAppear が observer を再登録し、hostingController は setupKeyboardView が再生成)。
    func releaseNeverDisplayedKeyboardResources(reason: String) {
        releaseDetachedKeyboardResources(
            reason: "neverDisplayed-\(reason)",
            logLabel: "表示未到達インスタンスの保持物を解放"
        )
    }

    // 表示に至らなかった個体(2532)と、降格経路を通らずに忘れられた離脱個体(3199)で共通の解放。
    // 呼ぶ側が対象の資格を判定し、ここは解放の手順だけを持つ。
    func releaseDetachedKeyboardResources(reason: String, logLabel: String) {
        guard viewIfLoaded?.window == nil else {
            return
        }

        releaseKeyboardSessionOwnershipIfHeld()
        performHiddenKeyboardMemoryTrim(
            reason: reason,
            releaseHostingView: true,
            includeSystemCaches: true
        )
        stopObservingSettingsDidChange()
        stopMarkedTextWatchdog()

        appendKeyboardDiagnosticsLog(
            "\(logLabel) reason=\(reason) \(instanceAnchorSummary())",
            critical: true
        )
    }

    // 重大イベント(メモリ警告/最終手段アンロード/フェイルセーフ遷移)の保護ログ追記。
    // 通常ログの320行ローテーションと install 変更リセットの対象外に別キーで残す
    // (2026-07: 辞書永久停止事件の証拠行がローテで流れて検証不能だった対策)。
    // 発生はまれなので都度デコード/エンコードでよい。
    static let diagnosticsCriticalLogMaxLineCount = 60
    func appendKeyboardDiagnosticsCriticalLog(_ entry: String, to defaults: UserDefaults) {
        // 開発ビルド専用(appendKeyboardDiagnosticsLog と同方針)
        #if DEBUG
        // 読んで足して書き直すので、裏の直列のキューで行なう(saveDiagnosticsLogText のコメント参照。3847)
        let maxLineCount = Self.diagnosticsCriticalLogMaxLineCount
        performDiagnosticsWrite {
            let key = SharedDefaultsKeys.keyboardDiagnosticsCriticalLogLines
            var lines: [String]
            if let data = defaults.data(forKey: key) {
                lines = Self.diagnosticsLogLines(fromStoredData: data)
            } else {
                lines = (defaults.array(forKey: key) ?? []).compactMap { $0 as? String }
            }
            lines.append(entry)
            if lines.count > maxLineCount {
                lines.removeFirst(lines.count - maxLineCount)
            }
            defaults.set(Data((lines.joined(separator: "\n") + "\n").utf8), forKey: key)
        }
        #else
        return
        #endif
    }

    // メモリ内バッファの永続化スロットル。クラッシュ時に失われ得るのは最大この秒数分だが、
    // メモリ警告等の重要イベント(forceRecord/appendLog)は即時永続化される。
    static let diagnosticsBufferPersistIntervalSec: TimeInterval = 2

    // フライトレコーダー(終了直前6秒のイベント列)は開発ビルド専用(2026-08-31)。
    // Release では時刻だけの記録は不具合調査に足りず、「打鍵タイミングの記録」に見える
    // 構造だけが残るため、フラグでなくコードごと外す(以下のFR系関数すべて同様)。
    #if DEBUG
    func flightRecorderEvents(from defaults: UserDefaults) -> [DiagnosticsFlightRecorderEvent] {
        guard
            let data = defaults.data(forKey: SharedDefaultsKeys.keyboardDiagnosticsFlightRecorderEvents),
            let decoded = try? JSONDecoder().decode([DiagnosticsFlightRecorderEvent].self, from: data)
        else {
            return []
        }

        return decoded
    }
    #endif

    #if DEBUG
    func saveFlightRecorderEvents(_ events: [DiagnosticsFlightRecorderEvent], to defaults: UserDefaults) {
        // 2 秒ごとに最大 120 件を JSON にするので、裏の直列のキューで行なう(3847。以前は main)
        performDiagnosticsWrite {
            if let encoded = try? JSONEncoder().encode(events) {
                defaults.set(encoded, forKey: SharedDefaultsKeys.keyboardDiagnosticsFlightRecorderEvents)
                return
            }
            defaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsFlightRecorderEvents)
        }
    }
    #endif

    #if DEBUG
    func trimmedFlightRecorderEvents(
        _ events: [DiagnosticsFlightRecorderEvent],
        anchorTimestamp: TimeInterval
    ) -> [DiagnosticsFlightRecorderEvent] {
        let minimumTimestamp = anchorTimestamp - Self.diagnosticsFlightRecorderWindowSec
        var filtered = events.filter { $0.timestamp >= minimumTimestamp }

        if filtered.count > Self.diagnosticsFlightRecorderMaxEventCount {
            filtered.removeFirst(filtered.count - Self.diagnosticsFlightRecorderMaxEventCount)
        }

        return filtered
    }
    #endif

    #if DEBUG
    func clearFlightRecorderEvents(in defaults: UserDefaults) {
        defaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsFlightRecorderEvents)
        #if DEBUG
        diagnosticsState.diagnosticsFlightRecorderLastObservedAt.removeAll(keepingCapacity: true)
        #endif
        let store = DiagnosticsLogStore.shared
        store.lock.withLock {
            store.flightEvents = nil
            store.flightIsDirty = false
        }
    }
    #endif

    #if DEBUG
    func observeKeyboardDiagnosticsEvent(
        _ event: String,
        file: String = #fileID,
        line: Int = #line,
        function: String = #function,
        forceRecord: Bool = false
    ) {
        guard let sharedDefaults else {
            return
        }

        let now = Date().timeIntervalSince1970
        let sourceFile = (file as NSString).lastPathComponent
        let source = "\(sourceFile):\(line) \(function)"
        let dedupeKey = "\(event)|\(source)"

        if !forceRecord,
            let previous = diagnosticsState.diagnosticsFlightRecorderLastObservedAt[dedupeKey],
            now - previous < Self.diagnosticsFlightRecorderMinRecordIntervalSec {
            return
        }

        // バッファーはプロセスで 1 つ(3985)。どの個体の記録も同じ列に足す
        let store = DiagnosticsLogStore.shared
        let toSave: [DiagnosticsFlightRecorderEvent]? = store.lock.withLock {
            var events = store.flightEvents ?? flightRecorderEvents(from: sharedDefaults)
            events.append(
                DiagnosticsFlightRecorderEvent(
                    timestamp: now,
                    event: event,
                    source: source
                )
            )
            let anchorTimestamp = events.last?.timestamp ?? now
            events = trimmedFlightRecorderEvents(events, anchorTimestamp: anchorTimestamp)
            store.flightEvents = events
            // 毎打鍵の JSON エンコード+defaults 書き込みを避け、スロットル付きで永続化する。
            // forceRecord(メモリ警告等)は即時。クラッシュ時の欠損は最大2秒分。
            guard forceRecord || now - store.flightLastPersistedAt >= Self.diagnosticsBufferPersistIntervalSec else {
                store.flightIsDirty = true
                return nil
            }
            store.flightLastPersistedAt = now
            store.flightIsDirty = false
            return events
        }
        diagnosticsState.diagnosticsFlightRecorderLastObservedAt[dedupeKey] = now
        if let toSave {
            saveFlightRecorderEvents(toSave, to: sharedDefaults)
        }
    }
    #endif

    static let diagnosticsLogFlushDelay: TimeInterval = 5

    func scheduleDiagnosticsLogFlushIfNeeded() {
        // 解体中に [weak self] を作ってはならない(定義コメント参照)
        if diagnosticsState.diagnosticsIsDeinitializing {
            flushDiagnosticsLogLinesIfDirty()
            return
        }
        guard let sharedDefaults else {
            return
        }
        // バッファーはプロセスで 1 つなので、予約も 1 つ。self を捕まえない(どの個体が消えても書かれる)
        let store = DiagnosticsLogStore.shared
        let scheduled: DispatchWorkItem? = store.lock.withLock {
            guard store.flushWorkItem == nil else {
                return nil
            }
            let work = DispatchWorkItem {
                let text: Data? = store.lock.withLock {
                    store.flushWorkItem = nil
                    return Self.takeDirtyDiagnosticsLogText(from: store)
                }
                if let text {
                    Self.diagnosticsWriteQueue.async {
                        sharedDefaults.set(text, forKey: SharedDefaultsKeys.keyboardDiagnosticsLogLines)
                    }
                }
            }
            store.flushWorkItem = work
            return work
        }
        if let scheduled {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.diagnosticsLogFlushDelay, execute: scheduled)
        }
    }

    // lock の下で呼ぶ。書いていない行があれば全文を返して dirty を下ろす
    static func takeDirtyDiagnosticsLogText(from store: DiagnosticsLogStore) -> Data? {
        guard store.isDirty, let text = store.textBuffer else {
            return nil
        }
        store.isDirty = false
        return text
    }

    func flushDiagnosticsLogLinesIfDirty() {
        guard let sharedDefaults else {
            return
        }
        let store = DiagnosticsLogStore.shared
        let text: Data? = store.lock.withLock {
            Self.takeDirtyDiagnosticsLogText(from: store)
        }
        if let text {
            saveDiagnosticsLogText(text, to: sharedDefaults)
        }
    }

    // 非表示になった個体がログのバッファーを手放す。保存の後に並べるので、次の追記で共有設定から読み直しても
    // 保存した行は欠けない。その間に別の個体が足した行がある(dirty)なら手放さない
    static func releaseDiagnosticsLogBufferAfterPendingWrites() {
        let store = DiagnosticsLogStore.shared
        diagnosticsWriteQueue.async {
            store.lock.withLock {
                guard !store.isDirty else {
                    return
                }
                store.textBuffer = nil
                store.lineCount = 0
            }
            #if DEBUG
            store.lock.withLock {
                guard !store.flightIsDirty else {
                    return
                }
                store.flightEvents = nil
            }
            #endif
        }
    }

    // メモリ内バッファを defaults へ確定させる(終了・警告・バックグラウンド遷移時)。
    func persistBufferedKeyboardDiagnostics() {
        let store = DiagnosticsLogStore.shared
        store.lock.withLock {
            store.flushWorkItem?.cancel()
            store.flushWorkItem = nil
        }
        flushDiagnosticsLogLinesIfDirty()
        guard let sharedDefaults else {
            return
        }
        #if DEBUG
        let flightEvents: [DiagnosticsFlightRecorderEvent]? = store.lock.withLock {
            guard let events = store.flightEvents else {
                return nil
            }
            store.flightIsDirty = false
            store.flightLastPersistedAt = Date().timeIntervalSince1970
            return events
        }
        if let flightEvents {
            saveFlightRecorderEvents(flightEvents, to: sharedDefaults)
        }
        #endif
        // 裏のキューに積んだ保存を書き終えるまで待つ(終了・警告・バックグラウンド遷移の時。3847)
        if !diagnosticsState.diagnosticsIsDeinitializing {
            Self.diagnosticsWriteQueue.sync {}
        }
    }

    #if DEBUG
    func flushFlightRecorderEventsIfPresent(reason: String) {
        guard let sharedDefaults else {
            return
        }

        let events = flightRecorderEvents(from: sharedDefaults)
        guard !events.isEmpty else {
            return
        }

        let anchorTimestamp = events.last?.timestamp ?? Date().timeIntervalSince1970
        let trimmed = trimmedFlightRecorderEvents(events, anchorTimestamp: anchorTimestamp)

        appendKeyboardDiagnosticsLog(
            "終了直前の高頻度イベントを退避 count=\(trimmed.count) windowSec=\(Int(Self.diagnosticsFlightRecorderWindowSec)) reason=\(reason)",
            file: #fileID,
            line: #line,
            function: #function
        )

        for item in trimmed {
            let timestampText = Self.diagnosticsTimestampFormatter.string(
                from: Date(timeIntervalSince1970: item.timestamp)
            )
            appendKeyboardDiagnosticsLog(
                "直前イベント \(timestampText) \(item.event) @ \(item.source)",
                file: #fileID,
                line: #line,
                function: #function
            )
        }

        clearFlightRecorderEvents(in: sharedDefaults)
    }
    #endif

    func keyboardDiagnosticsCurrentInstallMarker() -> String {
        let bundle = Bundle.main
        let bundleID = bundle.bundleIdentifier ?? "unknown.keyboard.bundle"
        let buildNumber = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?"
        return "\(bundleID)|\(buildNumber)|build"
    }

    func clearKeyboardDiagnosticsStorage(
        in defaults: UserDefaults,
        preservingInstallMarker installMarker: String
    ) {
        defaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsLogLines)
        defaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsFlightRecorderEvents)
        // criticalLogLines は意図的に消さない(install 変更をまたいで重大イベントの
        // 証拠を残す。明示クリアはコンテナアプリの診断クリア操作から行う)
        let store = DiagnosticsLogStore.shared
        store.lock.withLock {
            store.textBuffer = nil
            store.lineCount = 0
            store.isDirty = false
            #if DEBUG
            store.flightEvents = nil
            store.flightIsDirty = false
            #endif
        }
        defaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionActive)
        defaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionOwnerToken)
        defaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsLastHeartbeat)
        defaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsLastEvent)
        defaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsLastSessionID)
        defaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsFailSafeProfile)
        defaults.set(installMarker, forKey: SharedDefaultsKeys.keyboardDiagnosticsInstallMarker)
    }

    func resetKeyboardDiagnosticsIfInstallChanged() {
        guard let sharedDefaults else {
            return
        }

        let currentMarker = keyboardDiagnosticsCurrentInstallMarker()
        let previousMarker = sharedDefaults.string(forKey: SharedDefaultsKeys.keyboardDiagnosticsInstallMarker)

        guard previousMarker != currentMarker else {
            return
        }

        clearKeyboardDiagnosticsStorage(
            in: sharedDefaults,
            preservingInstallMarker: currentMarker
        )

        let previousMarkerDescription = previousMarker ?? "none"
        appendKeyboardDiagnosticsLog(
            "診断ログをインストール単位で初期化 previous=\(previousMarkerDescription) current=\(currentMarker)",
            file: #fileID,
            line: #line,
            function: #function
        )
    }

    // フライトファイル(App Group 直下への1行追記)は実機で一度も作成できておらず、行ごとの
    // Data 化とファイルI/O を無駄にしていたため撤去(2710)。落ちても残す役割は defaults 側の
    // 診断ログ(critical 行は即時保存)と criticalLogLines が担う。

    // App Group への書き込み健全性を起動時に1回記録する(コンテナURL到達性と
    // defaults の書き戻し確認)。書けない環境では診断が空になるため、その事実自体を残す。
    // 出荷前診断(ECRITU_PRERELEASE_DIAGNOSTICS)。App Group への読み書き可否を調べる固定値の
    // プローブだけで、ユーザーの入力文字は含まない(同上)
    func recordKeyboardDiagnosticsAppGroupHealth() {
#if ECRITU_PRERELEASE_DIAGNOSTICS
        let containerReachable = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SharedDefaultsKeys.appGroupID
        ) != nil
        var defaultsRoundTrip = "nil"

        if let sharedDefaults {
            let probeKey = "keyboardDiagnosticsWriteProbe"
            let probeValue = "\(diagnosticsState.diagnosticsSessionID)-\(Int(Date().timeIntervalSince1970))"
            sharedDefaults.set(probeValue, forKey: probeKey)
            defaultsRoundTrip = sharedDefaults.string(forKey: probeKey) == probeValue ? "ok" : "mismatch"
        }

        // フルアクセスの実効値も残す(2857): オフだと共有 UserDefaults に書けず、設定も学習も拡張へ届かない。
        // 削除→再インストールで既定のオフに戻るため、一般の利用者が最も踏みやすい。問い合わせで最初に見る値
        // 設定が既定値に戻っていた、という報告(3177)の裏取り用。代表的な 3 つの保存値を添える。
        // 「未設定」が並んでいたら、その時刻に設定が消えていたと分かる(critical に残すので
        // 詳細ログが流れた後でも追える)
        func storedValue(_ key: String) -> String {
            sharedDefaults?.string(forKey: key) ?? "未設定"
        }
        appendKeyboardDiagnosticsLog(
            "AppGroup健全性 group=\(SharedDefaultsKeys.appGroupID) fullAccess=\(hasFullAccess ? 1 : 0)"
                + " containerURL=\(containerReachable ? "ok" : "nil") defaults=\(defaultsRoundTrip)"
                + " かな配列=\(storedValue(SharedDefaultsKeys.kanaLayoutMode))"
                + " 欧文配列=\(storedValue(SharedDefaultsKeys.latinLayoutMode))"
                + " 背景=\(storedValue(SharedDefaultsKeys.keyboardBackgroundTheme))",
            critical: true
        )
#endif
    }

    // ---- 押下表示残留(赤キー)の証拠収集 ----
    func recordStuckTouchForceClear(_ detail: String) {
        diagnosticsState.stuckTouchForceClearCount += 1
        appendKeyboardDiagnosticsLog(
            "押下残留をwatchdogが強制解除 \(detail) 累計=\(diagnosticsState.stuckTouchForceClearCount)"
        )
    }

    // event は @autoclosure(3313)。Release では本体が空なので、呼び出し側の文字列補間(件数・MB の整形 等)を
    // 評価せずに済ませる。以前は 90 か所あまりの呼び出しが Release でも文字列を組み立てて捨てていた
    // (セキュリティー検査 2026-10-02)。重い集計(メモリ内訳 census)はさらに呼び出し側ごと #if DEBUG で外してある
    func appendKeyboardDiagnosticsLog(
        _ event: @autoclosure () -> String,
        critical: Bool = false,
        file: String = #fileID,
        line: Int = #line,
        function: String = #function
    ) {
        // 診断ログは開発ビルド専用(App Store ガイドライン4.4.2: キーボードの
        // 入力周辺情報を保存しない)。リリースでは一切書き込まない。
        #if DEBUG
        let sourceFile = (file as NSString).lastPathComponent
        let timestamp = Self.diagnosticsTimestampFormatter.string(from: Date())
        let entry =
            "\(timestamp) [\(diagnosticsState.diagnosticsSessionID)] \(event()) {\(diagnosticsRuntimeContext())} (\(sourceFile):\(line) \(function))"

        guard let sharedDefaults else {
            return
        }

        // メモリ内バッファは改行区切りの連続テキスト(2707)で、プロセスで 1 つ(3985)。未ロードなら defaults から復元
        // (旧 JSON 形式ならテキストへ変換)。保存は critical 行のみ即時、他は5秒バッチ。
        // バッファーの変異はロック下で行ない、defaults への書き込みは Data の写し(COW)で外に出す。
        // 使われていない個体(ゾンビ・予備)が 1 体ずつ 160KB を抱える問題(3490)は、バッファーが 1 つになったので起きない
        let maxLineCount = 320
        let store = DiagnosticsLogStore.shared
        let isDeinitializing = diagnosticsState.diagnosticsIsDeinitializing
        let immediateSave: Data? = store.lock.withLock {
            if store.textBuffer == nil {
                let existing = diagnosticsLogLines(from: sharedDefaults).suffix(maxLineCount)
                var buffer = Data(capacity: 160 * 1024)
                var count = 0
                for line in existing {
                    Self.appendDiagnosticsLogLine(line, to: &buffer, lineCount: &count, maxLineCount: maxLineCount)
                }
                store.textBuffer = buffer
                store.lineCount = count
            }
            Self.appendDiagnosticsLogLine(
                entry,
                to: &store.textBuffer!,
                lineCount: &store.lineCount,
                maxLineCount: maxLineCount
            )
            // 解体中: 後で動く作業を残さず、その場で保存する
            if critical || isDeinitializing {
                store.isDirty = false
                return store.textBuffer ?? Data()
            }
            store.isDirty = true
            return nil
        }
        if let immediateSave {
            saveDiagnosticsLogText(immediateSave, to: sharedDefaults)
            if critical {
                appendKeyboardDiagnosticsCriticalLog(entry, to: sharedDefaults)
            }
        } else {
            scheduleDiagnosticsLogFlushIfNeeded()
        }
        let sessionID = diagnosticsState.diagnosticsSessionID
        let now = Date().timeIntervalSince1970
        performDiagnosticsWrite {
            sharedDefaults.set(entry, forKey: SharedDefaultsKeys.keyboardDiagnosticsLastEvent)
            sharedDefaults.set(now, forKey: SharedDefaultsKeys.keyboardDiagnosticsLastHeartbeat)
            sharedDefaults.set(sessionID, forKey: SharedDefaultsKeys.keyboardDiagnosticsLastSessionID)
        }
        #else
        return
        #endif
    }

    func updateKeyboardDiagnosticsHeartbeat(
        event: String,
        file: String = #fileID,
        line: Int = #line,
        function: String = #function,
        appendLog: Bool = false,
        criticalLog: Bool = false
    ) {
        // 節目(表示/非表示/モード変更/警告 等)ごとにフットプリントの変化を拾う(2855)
        MemoryForensics.noteFootprintDrift(event)

        guard let sharedDefaults else {
            return
        }

        #if DEBUG
        observeKeyboardDiagnosticsEvent(event, file: file, line: line, function: function)
        #endif
        persistKeyboardDiagnosticsFailSafeProfile(in: sharedDefaults)

        // ここから先はログ書き込み(開発ビルド専用)。failSafe の永続化は機能なので残す。
        #if DEBUG
        // ハートビートのスカラー書き込みもスロットル(粒度2秒で生存確認には十分)。
        // appendLog 付き(メモリ警告/ライフサイクル等の重要イベント)は即時。
        // 要約(メモリの値を 2 回測る diagnosticsRuntimeContext を含む)は、書くと決まってから作る(3847。以前は打鍵のたびに
        // 作ってから間引いていた)。書き込みは裏の直列のキュー
        let now = Date().timeIntervalSince1970
        if appendLog || now - diagnosticsState.diagnosticsHeartbeatLastPersistedAt >= Self.diagnosticsBufferPersistIntervalSec {
            let sourceFile = (file as NSString).lastPathComponent
            let summary = "\(event) [\(diagnosticsRuntimeContext())] @ \(sourceFile):\(line) \(function)"
            let sessionID = diagnosticsState.diagnosticsSessionID
            performDiagnosticsWrite {
                sharedDefaults.set(now, forKey: SharedDefaultsKeys.keyboardDiagnosticsLastHeartbeat)
                sharedDefaults.set(summary, forKey: SharedDefaultsKeys.keyboardDiagnosticsLastEvent)
                sharedDefaults.set(sessionID, forKey: SharedDefaultsKeys.keyboardDiagnosticsLastSessionID)
            }
            diagnosticsState.diagnosticsHeartbeatLastPersistedAt = now
        }

        if appendLog {
            appendKeyboardDiagnosticsLog(event, critical: criticalLog, file: file, line: line, function: function)
        }
        #else
        return
        #endif
    }

    func startKeyboardDiagnosticsSession() {
        resetKeyboardDiagnosticsIfInstallChanged()

        guard let sharedDefaults else {
            return
        }

        #if DEBUG
        diagnosticsState.diagnosticsFlightRecorderLastObservedAt.removeAll(keepingCapacity: true)
        #endif

        let previousSessionWasActive = sharedDefaults.bool(
            forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionActive
        )
        let previousOwnerToken = sharedDefaults.string(
            forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionOwnerToken
        ) ?? "unknown"

        if previousSessionWasActive {
            let previousSessionID = sharedDefaults.string(
                forKey: SharedDefaultsKeys.keyboardDiagnosticsLastSessionID
            ) ?? "unknown"
            let previousEvent = sharedDefaults.string(
                forKey: SharedDefaultsKeys.keyboardDiagnosticsLastEvent
            ) ?? "unknown"
            let previousHeartbeat = sharedDefaults.double(
                forKey: SharedDefaultsKeys.keyboardDiagnosticsLastHeartbeat
            )
            let elapsed: String = {
                guard previousHeartbeat > 0 else {
                    return "unknown"
                }

                let delta = max(0, Date().timeIntervalSince(Date(timeIntervalSince1970: previousHeartbeat)))
                return String(format: "%.1f", delta)
            }()

            let activeOwnerPrefix = "\(diagnosticsProcessID()):"
            let looksLikeControllerOverlap = previousOwnerToken.hasPrefix(activeOwnerPrefix)
                && previousOwnerToken != diagnosticsSessionOwnerToken()
            let reason = looksLikeControllerOverlap
                ? "前回セッション継続中の可能性(多重生存)"
                : "前回セッションが非正常終了の可能性"

            appendKeyboardDiagnosticsLog(
                "\(reason) session=\(previousSessionID) owner=\(previousOwnerToken) lastEvent=\(previousEvent) elapsedSec=\(elapsed)",
                file: #fileID,
                line: #line,
                function: #function
            )
            #if DEBUG
            flushFlightRecorderEventsIfPresent(reason: reason)
            #endif
        } else {
            #if DEBUG
            clearFlightRecorderEvents(in: sharedDefaults)
            #endif
        }

        diagnosticsState.diagnosticsSessionID = UUID().uuidString
        diagnosticsState.diagnosticsSessionStartedAt = Date()
        // セッションの印(動作中・ID・終了時刻)は診断のためだけのもの。読むのは前回の終わり方を調べるログだけなので、
        // デバッグ版と出荷前診断を入れた版だけが書く。提出用の版は書かない(4016、提出前の検査)
        #if DEBUG || ECRITU_PRERELEASE_DIAGNOSTICS
        sharedDefaults.set(true, forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionActive)
        #endif
        // オーナー権(=重い処理を担う権利)はここでは主張しない。viewDidLoad 時点で主張すると
        // 「最後にロードされたインスタンス」がオーナーになり、iOS が表示中キーボードの後に
        // 投機生成した未表示VCがオーナー権を奪ってしまう。奪われた表示中インスタンスは
        // textDidChange/viewWillAppear で抑止分岐に落ち、observer 解除・bootstrap 取消まで
        // 受けるため、固まる/空白になる。オーナー権は viewWillAppear で主張する(2532)。
        #if DEBUG || ECRITU_PRERELEASE_DIAGNOSTICS
        sharedDefaults.set(diagnosticsState.diagnosticsSessionID, forKey: SharedDefaultsKeys.keyboardDiagnosticsLastSessionID)
        #endif
        persistKeyboardDiagnosticsFailSafeProfile(in: sharedDefaults)
        // 版(edition)を添える(3520)。実機ログがどのビルドのものか、ログだけで分かるように
        appendKeyboardDiagnosticsLog(
            "キーボード拡張セッション開始 版=\((Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?")",
            file: #fileID,
            line: #line,
            function: #function
        )
        // footprint 高止まり調査(2541): 誕生→50MB級への登り区間が320行ローテで消えて
        // 観測できなかったため、セッション開始ごとに malloc ヒープと自前キャッシュ件数を
        // 1行記録する(どのセッションで何が積んだかの標本化)。
        #if DEBUG
        do {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            let usedMB = Double(stats.size_in_use) / 1_048_576
            appendKeyboardDiagnosticsLog(
                "メモリ内訳census mallocUsedMB=\(String(format: "%.1f", usedMB))"
                    + " \(kanaKanjiConverter.diagnosticsCacheCountsSummary())",
                file: #fileID,
                line: #line,
                function: #function
            )
        }
        #endif
    }

    func finishKeyboardDiagnosticsSession(
        reason: String,
        file: String = #fileID,
        line: Int = #line,
        function: String = #function
    ) {
        guard let sharedDefaults else {
            return
        }

        let elapsedSec = max(0, Date().timeIntervalSince(diagnosticsState.diagnosticsSessionStartedAt))

        appendKeyboardDiagnosticsLog(
            "キーボード拡張セッション終了 reason=\(reason) elapsedSec=\(String(format: "%.1f", elapsedSec))",
            file: file,
            line: line,
            function: function
        )

        let currentOwnerToken = diagnosticsSessionOwnerToken()
        let storedOwnerToken = sharedDefaults.string(
            forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionOwnerToken
        )

        if storedOwnerToken == nil || storedOwnerToken == currentOwnerToken {
            sharedDefaults.removeObject(forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionOwnerToken)
            #if DEBUG || ECRITU_PRERELEASE_DIAGNOSTICS
            sharedDefaults.set(false, forKey: SharedDefaultsKeys.keyboardDiagnosticsSessionActive)
            sharedDefaults.set(
                Date().timeIntervalSince1970,
                forKey: SharedDefaultsKeys.keyboardDiagnosticsLastHeartbeat
            )
            #endif
            #if DEBUG
            clearFlightRecorderEvents(in: sharedDefaults)
            #endif
        } else {
            appendKeyboardDiagnosticsLog(
                "終了時owner不一致のためactive更新を見送り currentOwner=\(currentOwnerToken) storedOwner=\(storedOwnerToken ?? "none")",
                file: file,
                line: line,
                function: function
            )
        }
    }

    func appendKeyboardDiagnosticsLogFromInputHandling(_ event: @autoclosure () -> String, critical: Bool = false) {
        appendKeyboardDiagnosticsLog(event(), critical: critical)
    }

    func performanceElapsedMilliseconds(since startedAt: CFAbsoluteTime) -> Int {
        max(0, Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000))
    }
}

// 忘れられた離脱個体を解放してよいかの判定(3199)。
// UIKit に触らない純関数にして、誤爆(表示中のキーボードを壊す、2604)の条件を回帰テストで固定する。
enum ForgottenDetachedControllerGate {

    // 生成直後の投機生成個体を巻き込まないための待ち時間。iOS が取り付けるまでの猶予。
    static let minimumAgeSeconds: Double = 60

    static func isEligible(
        hasBeenDemoted: Bool,
        ageSeconds: Double,
        isInWindow: Bool,
        hasSuperview: Bool,
        hasParent: Bool,
        isHostingViewInWindow: Bool,
        hasDisplayedSibling: Bool
    ) -> Bool {
        // 降格済みはゾンビ・カナリアの担当(温存/keep-1 の判断がそちらにある)
        guard !hasBeenDemoted else {
            return false
        }
        guard hasDisplayedSibling else {
            return false
        }
        guard ageSeconds >= minimumAgeSeconds else {
            return false
        }
        return !isInWindow && !hasSuperview && !hasParent && !isHostingViewInWindow
    }
}


// 起動の内訳の履歴(3573、ユーザ報告: 入力欄をタップしてからキーボードが開くまでが時々遅い)。
// 遅い回は時刻を覚えていないことが多いので、起動ごとに 1 行を残し、遅い回(合計 400ms 以上)は別キーにも残す。
// 共有ログ(320 行)は他の記録で流れるため専用キーを使う。開発ビルド専用(コンテナーの起動計測と同じ)
extension KeyboardViewController {
    static let launchTimingHistoryKey = "keyboardLaunchTimingHistory"
    static let launchTimingSlowHistoryKey = "keyboardLaunchSlowTimingHistory"

    // 下の 2 つは起動の計測(デバッグ版)だけが呼ぶ。提出用の版にはコンパイルしない(4016)
    #if DEBUG
    // プロセス開始からの経過(ms)。拡張が起動し直された回(新規プロセス)だけ、起動の前半(dyld/ホスト接続)を表す
    static func processAgeMilliseconds() -> Int? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else {
            return nil
        }
        let start = info.kp_proc.p_un.__p_starttime
        let startSeconds = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        return max(0, Int((Date().timeIntervalSince1970 - startSeconds) * 1000))
    }

    func taskPageEvents() -> (faults: Int, pageins: Int)? {
        var info = task_events_info()
        var count = mach_msg_type_number_t(MemoryLayout<task_events_info>.size / MemoryLayout<natural_t>.size)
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
    #endif

    func beginLaunchTimingRecord() {
        #if DEBUG
        launchTimingProcessAgeMs = Self.processAgeMilliseconds() ?? -1
        launchTimingToWillAppearMs = -1
        launchTimingPageEventsAtLoad = taskPageEvents()
        launchStallMonitor?.stop()
        launchStallMonitor = LaunchStallMonitor()
        launchStallMonitor?.start()
        #endif
    }

    func recordLaunchTimingEntry(toAppearMs: Int) {
        #if DEBUG
        guard let defaults = sharedDefaults else {
            return
        }
        var pageText = ""
        if let end = taskPageEvents(), let start = launchTimingPageEventsAtLoad {
            pageText = " pageins=\(end.pageins - start.pageins) faults=\(end.faults - start.faults)"
        }
        // 新規プロセスは起動から数秒以内に viewDidLoad に着く。長く生きているプロセスの 2 回目以降は前半が無い
        let stallText = launchStallMonitor?.finish().map { " " + $0 } ?? ""
        launchStallMonitor = nil
        let isFreshProcess = launchTimingProcessAgeMs >= 0 && launchTimingProcessAgeMs < 10_000
        let preMs = isFreshProcess ? launchTimingProcessAgeMs : 0
        let entry = "\(Self.diagnosticsTimestampFormatter.string(from: Date()))"
            + " total=\(preMs + toAppearMs)ms fresh=\(isFreshProcess)"
            + " processAge=\(launchTimingProcessAgeMs)ms viewDidLoad=\(launchTimingViewDidLoadMs)ms setup=\(launchTimingSetupMs)ms"
            + " toWillAppear=\(launchTimingToWillAppearMs)ms toDidAppear=\(toAppearMs)ms"
            + pageText
            + stallText
            + " rssMB=\(currentResidentMemoryBytes().map { String(format: "%.0f", Double($0) / 1_048_576) } ?? "?")"
            + " fpMB=\(currentFootprintMB().map { String(format: "%.0f", $0) } ?? "?")"
        func append(key: String) {
            var history = defaults.stringArray(forKey: key) ?? []
            history.append(entry)
            if history.count > 40 {
                history.removeFirst(history.count - 40)
            }
            defaults.set(history, forKey: key)
        }
        append(key: Self.launchTimingHistoryKey)
        if preMs + toAppearMs >= 400 {
            append(key: Self.launchTimingSlowHistoryKey)
        }
        #endif
    }
}


#if DEBUG
// viewDidLoad から viewDidAppear までのメインスレッド停止を、別スレッドから 50ms ごとの往復で見張る(3574)。
// 停止が 200ms を超えたら、その時点のメインスレッドの呼び出し元(フレームポインタをたどる)を最大 2 回残す。
// 「自分の処理で止めたか(自前の関数名が並ぶ)/ホスト待ちか(mach_msg 等のアイドル)」を切り分けるのが目的。
// メインスレッドを止めている間(suspend 中)は確保・ロックを行わない(確保済みのバッファに書くだけ)
final class LaunchStallMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPongAt = CFAbsoluteTimeGetCurrent()
    private var maxStallMs = 0
    private var captures: [(atMs: Int, text: String)] = []
    private var capturedLevel = 0
    private let startedAt = CFAbsoluteTimeGetCurrent()
    private var timer: DispatchSourceTimer?
    private let mainThreadPort: mach_port_t
    private let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: 24)
    private let monitorQueue = DispatchQueue(label: "ecritu.launchStallMonitor", qos: .userInteractive)

    init() {
        mainThreadPort = pthread_mach_thread_np(pthread_self())
    }

    deinit {
        buffer.deallocate()
    }

    func start() {
        let source = DispatchSource.makeTimerSource(queue: monitorQueue)
        source.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50))
        source.setEventHandler { [weak self] in
            self?.tick()
        }
        timer = source
        source.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        let now = CFAbsoluteTimeGetCurrent()
        if now - startedAt > 10 {
            stop()
            return
        }
        DispatchQueue.main.async { [self] in
            let pong = CFAbsoluteTimeGetCurrent()
            lock.lock()
            let gapMs = Int((pong - lastPongAt) * 1000) - 50
            if gapMs > maxStallMs {
                maxStallMs = gapMs
            }
            lastPongAt = pong
            capturedLevel = 0
            lock.unlock()
        }
        lock.lock()
        let stallMs = Int((now - lastPongAt) * 1000)
        let level = capturedLevel
        lock.unlock()
        // 停止が 200ms と 1000ms を超えた時点で 1 回ずつ
        let wanted = stallMs >= 1000 ? 2 : (stallMs >= 200 ? 1 : 0)
        if wanted > level {
            let count = captureMainThreadStack()
            let text = symbolicate(count: count)
            lock.lock()
            capturedLevel = wanted
            if captures.count < 4 {
                captures.append((Int((now - startedAt) * 1000), text))
            }
            lock.unlock()
        }
    }

    // 戻り値は buffer に入れた個数。suspend 中は確保しない
    private func captureMainThreadStack() -> Int {
        #if arch(arm64)
        var count = 0
        guard thread_suspend(mainThreadPort) == KERN_SUCCESS else {
            return 0
        }
        var state = arm_thread_state64_t()
        var stateCount = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(stateCount)) { rebound in
                thread_get_state(mainThreadPort, ARM_THREAD_STATE64, rebound, &stateCount)
            }
        }
        if result == KERN_SUCCESS {
            buffer[count] = UInt(state.__pc)
            count += 1
            var fp = UInt(state.__fp)
            var previous: UInt = 0
            while count < 24, fp != 0, fp % 16 == 0, fp > previous {
                var frame: (UInt, UInt) = (0, 0)
                var outSize: vm_size_t = 0
                let readResult = withUnsafeMutablePointer(to: &frame) { pointer in
                    vm_read_overwrite(mach_task_self_, vm_address_t(fp), 16, vm_address_t(UInt(bitPattern: pointer)), &outSize)
                }
                guard readResult == KERN_SUCCESS, outSize == 16 else {
                    break
                }
                buffer[count] = frame.1
                count += 1
                previous = fp
                fp = frame.0
            }
        }
        thread_resume(mainThreadPort)
        return count
        #else
        return 0
        #endif
    }

    private func symbolicate(count: Int) -> String {
        var parts: [String] = []
        for index in 0..<count {
            let address = buffer[index]
            var info = Dl_info()
            if dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0 {
                let imagePath = info.dli_fname.map { String(cString: $0) } ?? "?"
                let image = (imagePath as NSString).lastPathComponent
                let base = UInt(bitPattern: info.dli_fbase)
                if let name = info.dli_sname {
                    parts.append(String(cString: name))
                } else {
                    parts.append("\(image)+0x\(String(address - base, radix: 16))")
                }
            } else {
                parts.append("0x\(String(address, radix: 16))")
            }
        }
        return parts.prefix(14).joined(separator: " < ")
    }

    // 履歴の行に足す文字列。停止が 200ms 未満なら何も足さない
    func finish() -> String? {
        stop()
        lock.lock()
        defer { lock.unlock() }
        guard maxStallMs >= 200 || !captures.isEmpty else {
            return nil
        }
        var text = "mainStallMaxMs=\(maxStallMs)"
        for capture in captures {
            text += " stack@\(capture.atMs)ms=[\(capture.text)]"
        }
        return text
    }
}

#endif
