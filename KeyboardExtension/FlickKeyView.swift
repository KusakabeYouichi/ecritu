import Combine
import SwiftUI

enum FlickGuideDisplayMode: String {
    case off
    case fourDirections
    case down
}

// 押下表示残留(赤キー)のフェイルセーフ発火を診断へ通知するフック。
// KeyboardViewController が viewDidLoad で設定し、watchdog が強制解除した時に呼ぶ。
enum KeyboardStuckTouchDiagnostics {
    static var onForceClear: ((String) -> Void)?
    // 調査用ログ(記号面切替 2838): touchForensicsLabel 付きのキーが commit したときの接触詳細。原因判明後に外す
    static var onTouchForensics: ((String) -> Void)?
    // 直近の commit の接触時間(ms)。面を切り替えるキーだけが「短すぎる接触は採らない」判定に使う(2938)。
    // FlickKeyView に格納プロパティを足すとキー群の巨大なタプルが太る(2921 のスタック超過)ので、
    // キー側でなくここへ置いて受け手(selectKanaModeSwitcher)が読む。測れなかったときは nil
    static var lastCommitDurationMs: Int?
    // 調査用ログ(長押しパネルの遅れ 3507): 下段(c 等)のアクサン候補だけ出るのが遅い件。接触の時刻(value.time)、
    // onChanged が届いた時刻、タイマー発火、パネル出現 の 4 点を 1 本指前提で記録し、パネルの onAppear で 1 行流す。
    // 原因判明後に外す
    #if DEBUG
    static var longPressProbeLabel: String?
    // DragGesture.Value.time は端末の稼働時間を基準にした Date(2001 年基準の wall clock ではない)。
    // 配送遅れは稼働時間(RawTouchLongPress.uptimeNow)と突き合わせて届いた時点で ms に直す(実測 2026-10-11: 下段 c だけ +660ms)
    static var longPressProbeDeliveryDelayMs: Int?
    static var longPressProbeKeyMidY: CGFloat?
    static var longPressProbeTouchHandlingMs: Int?
    static var longPressProbeCompensationMs: Int?
    static var longPressProbeDeliveredAt: Date?
    static var longPressProbeFiredAt: Date?
    // 生タッチ駆動で盤を出したときは、触れてから起動までを生タッチ側の時刻で出す(3516)
    static var longPressProbeRawBeganAt: Date?
    static var longPressProbeRawActivatedAt: Date?
    // 調査用ログ(削除キーの 1 文字め 3524): かな面と AZERTY で 1 文字めが消えるまでの時間が違った件。
    // 生タッチの認識器が見た直近の touch の開始(稼働時間基準)と位置(.global)。削除キーのドラッグ判定が
    // 届いた時点で突き合わせ、門番の握りか処理の重さかを切り分ける。原因判明後に外す
    static var rawTouchBeganUptime: TimeInterval?
    static var rawTouchBeganPoint: CGPoint?
    #endif
}

// 生タッチ駆動の長押し(3516)。縦画面では画面下端のシステム操作の門番(_UISystemGestureGate)が、下の段に
// 触れた touch を約 0.75 秒握ってから SwiftUI のジェスチャーへ配る(3172 で名指し。待ちの指定を外しても
// 効かず、門番を止めるとホストが落ちた 3173/3181)。一方、面に付けた素の UIGestureRecognizer には
// 30ms 以内に届く(3150 の実測)。そこで、アクサン候補を持つラテン文字キー(フリックの効かないキー)だけ、
// 素の認識器で見た touch から長押しの待ちを数え、盤を SwiftUI の判定より先に出す。
//
// 役割分担: ここは「触れた位置がどのキーか」「0.35 秒経った」「指が動いた/離れた」を Combine で流すだけ。
// 盤の表示・候補の選択・確定は受け手の FlickKeyView が今までどおり行なう。遅れて届いた SwiftUI の
// ジェスチャーは、盤が出ていればそのまま引き継ぎ(選択と確定は SwiftUI 側)、生タッチ側で既に確定して
// いれば何もしない(takeConsumed)。キーの枠は FlickKeyView が onGeometryChange で登録する(SwiftUI の
// .global = ウインドウの座標。認識器も位置をその座標で取る。3945)
//
// 削除キー(3525): 同じ門番で AZERTY の削除キーの 1 文字めが約 0.75 秒遅れ、連続削除の出だしも
// その分ずれていた(実測 3524: かな 106ms / AZERTY 780ms)。firesOnTouchDown で登録したキーには待たずに
// .press を流し、受け手(ActionKeyButton)が 1 回めの実行と連続削除の予約をそこから始める
enum RawTouchLongPress {
    enum Kind {
        // 長押し用: 触れて delay 後(アクサン候補の盤)
        case activate
        // 触れた瞬間(削除キーの 1 回めの実行 3525)。firesOnTouchDown で登録したキーだけ
        case press
        case move
        case end
        case cancel
    }

    struct Event {
        let keyID: String
        let globalX: CGFloat
        let kind: Kind
        // 指の高さ(.move と .press。アクサン候補の盤へ真上に動いたかを見る 3613、国旗の一覧の指の下の項目 3699)
        var globalY: CGFloat = 0
    }

    static let events = PassthroughSubject<Event, Never>()
    // 面(ホスティングビュー)。面の幅を見るのに使う。生タッチの位置と枠の座標はウインドウ(SwiftUI の .global)で、
    // この view の座標ではない(3945)
    static weak var surfaceView: UIView?
    static let delay: TimeInterval = 0.35
    // 生タッチ側で確定した押しの印は、SwiftUI の判定が届かないまま残っても次の接触で捨てる。念のため期限も置く
    static let consumedLifetime: TimeInterval = 1.5

    private static var frames: [String: CGRect] = [:]
    // 触れた瞬間に .press を流すキー(削除キー 3525)。それ以外は delay 後に .activate
    private static var touchDownKeyIDs: Set<String> = []
    private static var touchDownOutsets: [String: UIEdgeInsets] = [:]
    private static var trackedTouchID: ObjectIdentifier?
    private static var pendingKeyID: String?
    private static var pendingWorkItem: DispatchWorkItem?
    private static var activeKeyID: String?
    private static var lastGlobalX: CGFloat = 0
    private static var consumedKeyID: String?
    private static var consumedAt: Date?

    static func keyID(for kana: FlickKanaSet) -> String {
        kana.center.lowercased()
    }

    // 端末の稼働時間(秒)。UITouch.timestamp / DragGesture.Value.time と同じ基準(起動からの経過、スリープ中は止まる)。
    // ProcessInfo.systemUptime は「必要な理由」の申告が要る API(3301)なので、Release で使う経路はこちら
    static func uptimeNow() -> TimeInterval {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }

    // outsets: 触れた瞬間のキー(削除キー)だけ、枠の外側でも同じキーとして拾う幅(3923)。SwiftUI は枠の少し外の接触も
    // いちばん近いキーへ届けるが、生タッチは枠の中しか見ず、枠の縁より外の削除は約 0.1 秒遅い SwiftUI 経由になっていた
    // (実機ログ: 削除 64 回のうち 13 回。どれも枠の上端から 1〜20pt 上)
    static func register(keyID: String, frame: CGRect, firesOnTouchDown: Bool = false, outsets: UIEdgeInsets = .zero) {
        if frame.isEmpty {
            frames[keyID] = nil
        } else {
            frames[keyID] = frame
        }
        if firesOnTouchDown {
            touchDownKeyIDs.insert(keyID)
            touchDownOutsets[keyID] = outsets == .zero ? nil : outsets
        } else {
            touchDownKeyIDs.remove(keyID)
            touchDownOutsets[keyID] = nil
        }
    }

    // 接触の位置のキー。枠の中が先。どの枠にも入らなければ、触れた瞬間のキーの外側の幅まで広げて探す(いちばん近い枠)
    static func keyID(
        at point: CGPoint,
        frames: [String: CGRect],
        touchDownOutsets: [String: UIEdgeInsets]
    ) -> String? {
        if let keyID = frames.first(where: { $0.value.contains(point) })?.key {
            return keyID
        }
        var best: (keyID: String, distance: CGFloat)?
        for (keyID, outsets) in touchDownOutsets {
            guard let frame = frames[keyID] else {
                continue
            }
            let reach = CGRect(
                x: frame.minX - outsets.left,
                y: frame.minY - outsets.top,
                width: frame.width + outsets.left + outsets.right,
                height: frame.height + outsets.top + outsets.bottom
            )
            guard reach.contains(point) else {
                continue
            }
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            let distance = max(dx, dy)
            if best == nil || distance < best!.distance {
                best = (keyID, distance)
            }
        }
        return best?.keyID
    }

    // frame を渡したときは、その枠で登録されているときだけ外す。面の切り替えで同じ keyID の新しいキーが先に
    // 登録し、古いキーの onDisappear が後から来て新しい枠を消してしまうのを防ぐ(3525)
    static func unregister(keyID: String, frame: CGRect? = nil) {
        if let frame, let registered = frames[keyID], registered != frame {
            return
        }
        frames[keyID] = nil
        touchDownKeyIDs.remove(keyID)
        touchDownOutsets[keyID] = nil
    }

    // 調査用: 登録してある枠(削除キーの空振りの切り分け。3794)
    static func registeredFrame(for keyID: String) -> CGRect? {
        frames[keyID]
    }

    static var registeredKeyCount: Int {
        frames.count
    }

    // .press を流した接触の、指が触れた時刻(UITouch.timestamp。稼働時間基準)。受け手(削除キー)が、遅れて届く SwiftUI の
    // ドラッグ判定が同じ接触かどうかを、触れた時刻どうしで見分けるのに使う(3794)
    static var lastPressTouchTimestamp: TimeInterval = 0
    // 直近の接触で .press を流さなかった理由(調査用。空なら流した)
    static var lastBeganSkipReason = ""
    // 直近の接触で .press を流したキー(流さなかったら nil)
    static var lastBeganPressedKeyID: String?

    static func touchBegan(id: ObjectIdentifier, at point: CGPoint, timestamp: TimeInterval? = nil) {
        #if DEBUG
        // 調査用ログ(削除キーの 1 文字め 3524): 枠に入らない touch も記録する(削除キーは枠を登録しない)
        KeyboardStuckTouchDiagnostics.rawTouchBeganUptime = uptimeNow()
        KeyboardStuckTouchDiagnostics.rawTouchBeganPoint = point
        #endif
        consumedKeyID = nil
        consumedAt = nil
        lastBeganPressedKeyID = nil
        // UITouch は UIKit が使い回すので、同じ id で began が来たら新しい接触として扱う(終わりを取りこぼした保険)。
        // 別の id なら 2 本目の指なので無視する
        guard trackedTouchID == nil || trackedTouchID == id else {
            lastBeganSkipReason = "別の接触を追跡中"
            return
        }
        trackedTouchID = id
        lastGlobalX = point.x
        cancelPending()
        guard let keyID = keyID(at: point, frames: frames, touchDownOutsets: touchDownOutsets) else {
            lastBeganSkipReason = "枠外"
            return
        }
        lastBeganSkipReason = ""
        if touchDownKeyIDs.contains(keyID) {
            // 触れた瞬間に流す(削除キー 3525)。離すまで追跡し、.end/.cancel も同じ keyID へ流す
            activeKeyID = keyID
            lastPressTouchTimestamp = timestamp ?? uptimeNow()
            lastBeganPressedKeyID = keyID
            // 高さも渡す(国旗の一覧が指の下の項目を求める。3699)
            events.send(Event(keyID: keyID, globalX: point.x, kind: .press, globalY: point.y))
            return
        }
        #if DEBUG
        KeyboardStuckTouchDiagnostics.longPressProbeRawBeganAt = Date()
        #endif
        pendingKeyID = keyID
        let workItem = DispatchWorkItem {
            guard let keyID = pendingKeyID else {
                return
            }
            pendingKeyID = nil
            pendingWorkItem = nil
            activeKeyID = keyID
            events.send(Event(keyID: keyID, globalX: lastGlobalX, kind: .activate))
        }
        pendingWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    static func touchMoved(id: ObjectIdentifier, to point: CGPoint) {
        guard id == trackedTouchID else {
            return
        }
        lastGlobalX = point.x
        if let activeKeyID {
            events.send(Event(keyID: activeKeyID, globalX: point.x, kind: .move, globalY: point.y))
        }
    }

    static func touchEnded(id: ObjectIdentifier, at point: CGPoint, cancelled: Bool) {
        guard id == trackedTouchID else {
            return
        }
        trackedTouchID = nil
        cancelPending()
        guard let keyID = activeKeyID else {
            return
        }
        activeKeyID = nil
        events.send(Event(keyID: keyID, globalX: point.x, kind: cancelled ? .cancel : .end))
    }

    // 認識器がリセットされた(接触の列が終わった、または他の認識器に妨げられた)。追跡を解き、盤が出ていれば取り消す
    static func recognizerDidReset() {
        guard trackedTouchID != nil else {
            return
        }
        trackedTouchID = nil
        cancelPending()
        if let keyID = activeKeyID {
            activeKeyID = nil
            events.send(Event(keyID: keyID, globalX: lastGlobalX, kind: .cancel))
        }
    }

    // SwiftUI のジェスチャーがキーに届いたときに呼ぶ。生タッチ側が別のキーを追っていたら、そちらを取り消す。
    // 同じ接触を、生タッチは上の段の g、SwiftUI は下の段の c と割り当て、盤が 2 つ出た(3590 の実機ログ。
    // 行の境目付近)。どのキーかは SwiftUI のヒットテストを正とする
    static func yield(toKeyID keyID: String) {
        if let pendingKeyID, pendingKeyID != keyID {
            cancelPending()
        }
        guard let activeKeyID, activeKeyID != keyID else {
            return
        }
        #if DEBUG
        let activeFrame = frames[activeKeyID].map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height))" } ?? "nil"
        let yieldFrame = frames[keyID].map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height))" } ?? "nil"
        KeyboardStuckTouchDiagnostics.onTouchForensics?(
            "長押しの割り当て食い違い 生タッチ=\(activeKeyID)[\(activeFrame)] SwiftUI=\(keyID)[\(yieldFrame)] 指x=\(Int(lastGlobalX))"
        )
        #endif
        self.activeKeyID = nil
        events.send(Event(keyID: activeKeyID, globalX: lastGlobalX, kind: .cancel))
    }

    // 受け手(FlickKeyView)が生タッチ側で確定したときに呼ぶ。遅れて届く SwiftUI の判定に「済み」を伝える
    static func noteConsumed(keyID: String) {
        consumedKeyID = keyID
        consumedAt = Date()
    }

    static func takeConsumed(keyID: String) -> Bool {
        guard consumedKeyID == keyID, let consumedAt else {
            return false
        }
        consumedKeyID = nil
        self.consumedAt = nil
        return Date().timeIntervalSince(consumedAt) <= consumedLifetime
    }

    private static func cancelPending() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        pendingKeyID = nil
    }

    // テスト用: 状態を初期に戻す
    static func resetForTesting() {
        frames = [:]
        touchDownKeyIDs = []
        touchDownOutsets = [:]
        trackedTouchID = nil
        cancelPending()
        activeKeyID = nil
        lastGlobalX = 0
        consumedKeyID = nil
        consumedAt = nil
    }
}

// 触れた瞬間のキーの緑(3943)。縦画面の下の段(ラテン文字の w〜n の段、かなの ま や ら の段から下)は、システム操作の
// 門番が touch を約 0.75 秒握ってから SwiftUI へ配るので、軽く触れただけでは緑にならず、長押しになってから緑に
// なっていた(ユーザ報告 3942)。素の認識器(RawTouchLongPressGestureRecognizer)は 30ms 以内に touch を見るので、
// 触れた位置のキーに「押されている」印を立て、FlickKeyView が押している間と同じ見た目を描く。
// 変えるのは見た目だけで、入力(字の確定・フリック・長押し)は今までどおり SwiftUI のジェスチャーが行なう。
//
// 印はキーごとの小さな監視オブジェクト(KeyState)に持つ。触れたキーの body だけが描き直され、全キーに購読(onReceive)を
// 付けずに済む。枠は FlickKeyView が既存の onGeometryChange から登録する(.global = ウインドウの座標)。
// 同じ字のキーが別の面や別の実体で登録されていても、キー側が自分の枠と一致するときだけ描くので、古い登録は見た目に出ない
enum RawPressHighlight {
    @Observable
    final class KeyState {
        // 押されているキーの枠(.global)。押されていなければ空。同じ字で枠の違う登録(古い登録)が重なることがあるので複数持つ
        var pressedFrames: [CGRect] = []
    }

    struct Entry: Equatable {
        let keyID: String
        let frame: CGRect
    }

    private struct TrackedTouch {
        let beganPoint: CGPoint
        let entries: [Entry]
    }

    // キーの上端からこの幅は印を立てない。最上段では候補チップの当たり判定がキーの上端に重なっていて(3838)、
    // そこに触れると候補が選ばれる。キーを緑にすると押したキーと起きたことが食い違う
    static var topInset: CGFloat {
        KeyboardRootView.candidateChipTapIntoKeyHeight
    }

    // SwiftUI のジェスチャーの開始位置と生タッチの開始位置が、これ以内なら同じ接触とみなす(yield)
    static let sameTouchDistance: CGFloat = 12

    private static var states: [String: KeyState] = [:]
    // 登録は重複を許す(同じ枠を 2 つの実体が登録し、片方だけ外すことがある)
    private static var entries: [Entry] = []
    private static var touches: [ObjectIdentifier: TrackedTouch] = [:]

    // キーの印。一度作ったものは捨てない(body が見ているものと別のものに差し替えると、描き直しが届かなくなる)
    static func state(for keyID: String) -> KeyState {
        if let state = states[keyID] {
            return state
        }
        let state = KeyState()
        states[keyID] = state
        return state
    }

    // 同じキーが前に登録していたもの(枠は oldFrame。無ければ .zero)を外して、今の字と枠で登録する。
    // 枠が同じで字だけが変わるキーがある(最下段の修飾キー ^_^→小→゛、修飾で行が替わるかなキー)。字が変わったときも呼ぶ。
    // 前の字は呼び出し側に残っていない(旧値つきの onGeometryChange は iOS 18 から)ので、枠で探す
    static func register(_ new: Entry, replacingFrame oldFrame: CGRect) {
        if oldFrame == new.frame {
            // 字だけが変わった: 同じ枠の、別の字の登録(このキーの前の字)を外す
            if !oldFrame.isEmpty, let index = entries.firstIndex(where: { $0.frame == oldFrame && $0.keyID != new.keyID }) {
                removeEntry(at: index)
            }
        } else if moveEntry(from: Entry(keyID: new.keyID, frame: oldFrame), to: new) {
            return
        } else {
            unregister(Entry(keyID: new.keyID, frame: oldFrame))
        }
        if !new.keyID.isEmpty, !new.frame.isEmpty {
            entries.append(new)
        }
    }

    // 同じ字のまま枠だけが動いた: 登録を付け替え、押されている印と接触の追跡も新しい枠へ移す(3948)。
    // キーの幅が端数(79.33pt など)のとき、キーが緑になる(字が太字になりガイド文字が消える)と、同じ段のキーの幅や位置が
    // 浮動小数の末尾だけ変わる。3943〜3947 は枠が変わるたびに登録を外して印も下ろしていたので、緑の body が評価された
    // 直後に印が消え、画面には 1コマも緑が出なかった(実機の画面収録 3947: 『や』『ら』は 0コマ、中列と右列は SwiftUI の
    // ジェスチャーが届いてからの 1〜3コマだけ。テストでは面の幅 394 で左列が出ない)。
    // 同じ枠を別の実体も登録していたら(重複)、古い枠の登録と印はそちらのために残す
    private static func moveEntry(from old: Entry, to new: Entry) -> Bool {
        guard !new.keyID.isEmpty, !new.frame.isEmpty, let index = entries.firstIndex(of: old) else {
            return false
        }
        entries[index] = new
        let oldIsStillRegistered = entries.contains(old)
        var isPressed = false
        for (id, touch) in touches where touch.entries.contains(old) {
            var moved = oldIsStillRegistered ? touch.entries : touch.entries.filter { $0 != old }
            if !moved.contains(new) {
                moved.append(new)
            }
            touches[id] = TrackedTouch(beganPoint: touch.beganPoint, entries: moved)
            isPressed = true
        }
        guard isPressed else {
            return true
        }
        let state = state(for: new.keyID)
        var pressedFrames = oldIsStillRegistered ? state.pressedFrames : state.pressedFrames.filter { $0 != old.frame }
        if !pressedFrames.contains(new.frame) {
            pressedFrames.append(new.frame)
        }
        state.pressedFrames = pressedFrames
        #if DEBUG
        RawPressHighlightProbe.frameMoved(from: old.frame, to: new.frame)
        #endif
        return true
    }

    static func unregister(_ entry: Entry) {
        guard !entry.frame.isEmpty else {
            return
        }
        // 字まで一致する登録が無ければ、同じ枠の登録を外す(字と枠が同時に変わったキー、字が変わった直後に消えたキー。
        // 古い登録を積もらせない)
        guard let index = entries.firstIndex(of: entry) ?? entries.firstIndex(where: { $0.frame == entry.frame }) else {
            return
        }
        removeEntry(at: index)
    }

    private static func removeEntry(at index: Int) {
        let removed = entries.remove(at: index)
        if !entries.contains(removed) {
            clearPressed(removed)
        }
    }

    // 接触の位置にあるキー(上端の topInset を除く)。古い登録が重なっていることがあるので全部返す
    static func keys(at point: CGPoint, entries: [Entry]) -> [Entry] {
        var seen: [Entry] = []
        for entry in entries where !seen.contains(entry) {
            let frame = entry.frame
            guard point.x >= frame.minX, point.x < frame.maxX,
                point.y >= frame.minY + topInset, point.y < frame.maxY else {
                continue
            }
            seen.append(entry)
        }
        return seen
    }

    static func touchBegan(id: ObjectIdentifier, at point: CGPoint) {
        // UITouch は UIKit が使い回すので、同じ id の前の接触が残っていたら先に下ろす
        touchEnded(id: id)
        let hits = keys(at: point, entries: entries)
        guard !hits.isEmpty else {
            return
        }
        touches[id] = TrackedTouch(beganPoint: point, entries: hits)
        for entry in hits {
            let state = state(for: entry.keyID)
            if !state.pressedFrames.contains(entry.frame) {
                state.pressedFrames.append(entry.frame)
            }
        }
    }

    static func touchEnded(id: ObjectIdentifier) {
        guard let touch = touches.removeValue(forKey: id) else {
            return
        }
        release(touch.entries)
    }

    // 認識器がリセットされた(接触の列が終わった)。終わりを取りこぼしても緑が残らないよう全部下ろす
    static func reset() {
        let released = touches.values.flatMap(\.entries)
        touches = [:]
        release(released)
    }

    // SwiftUI のジェスチャーがキーに届いたときに呼ぶ。同じ接触を生タッチが別のキーに割り当てていたら、そちらの印を下ろす
    // (段の境目付近。RawTouchLongPress.yield と同じ事情)。どのキーかは SwiftUI のヒットテストを正とする。
    // もう 1 本の指で別のキーを押しているときにその印まで下ろさないよう、開始位置が近い接触だけを見る
    static func yield(toKeyID keyID: String, frame: CGRect, startPoint: CGPoint) {
        let arrived = Entry(keyID: keyID, frame: frame)
        for (id, touch) in touches {
            let distance = hypot(touch.beganPoint.x - startPoint.x, touch.beganPoint.y - startPoint.y)
            guard distance <= sameTouchDistance, !touch.entries.contains(arrived) else {
                continue
            }
            touches[id] = nil
            release(touch.entries)
        }
    }

    // 他の接触が同じキーを押していなければ印を下ろす
    private static func release(_ released: [Entry]) {
        for entry in released where !touches.values.contains(where: { $0.entries.contains(entry) }) {
            clearPressed(entry)
        }
    }

    private static func clearPressed(_ entry: Entry) {
        guard let state = states[entry.keyID], let index = state.pressedFrames.firstIndex(of: entry.frame) else {
            return
        }
        state.pressedFrames.remove(at: index)
    }

    // テスト用: 状態を初期に戻す(印のオブジェクトは残し、押されていない状態にする)
    static func resetForTesting() {
        entries = []
        touches = [:]
        for state in states.values where !state.pressedFrames.isEmpty {
            state.pressedFrames = []
        }
    }

    #if DEBUG
    // 調査用(RawPressHighlightProbe): その接触が印を立てたキーの枠
    static func trackedFrames(forTouch id: ObjectIdentifier) -> [CGRect] {
        touches[id]?.entries.map(\.frame) ?? []
    }
    #endif
}

#if DEBUG
// 調査用ログ(触れた瞬間の緑 3944): 3943 のあと、下の段のうち『ま』は速くなったが『や』『ら』『わ』は緑が出るのが遅い
// (ユーザ報告)。どのキーも同じ部品・同じ経路なので、位置で何が違うのかを実機で測る。キー(枠の左上)ごとに、
// 触れてから 生タッチが届くまで/body が緑で評価されるまで/その次の run loop まで/SwiftUI のジェスチャーが届くまで
// の時間を集計する。打った順が残らないよう接触 1 回ごとの行は出さず、キーボードを閉じるときに集計だけを流す。
// 3946: 座標のずれ(3945)を直したあとも『や』『ら』の反応が悪い(ユーザ報告)。緑が出ていた時間(触れてから離すまでが
// 短いと一瞬しか出ない)、指を離したあとに SwiftUI のジェスチャーが届いた回数、ジェスチャーが届かなかった接触も数える。
// 原因判明後に外す
enum RawPressHighlightProbe {
    struct Stat: Equatable {
        var count = 0
        var sum = 0
        var max = 0

        mutating func add(_ milliseconds: Int) {
            count += 1
            sum += milliseconds
            max = Swift.max(max, milliseconds)
        }

        var text: String {
            count == 0 ? "-" : "平均\(sum / count)/最大\(max)ms(\(count)回)"
        }
    }

    struct Bucket: Equatable {
        // SwiftUI のジェスチャーが届いた回数
        var gestures = 0
        // うち、生タッチが同じキーに印を立てていた/別のキーに立てていた/どのキーにも入らなかった/生タッチが見つからなかった
        var rawSameKey = 0
        var rawOtherKey = 0
        var rawNoKey = 0
        var rawUnseen = 0
        // 生タッチはこのキーに印を立てたが、SwiftUI のジェスチャーが届かなかった回数
        var rawOnly = 0
        // SwiftUI のジェスチャーが届いたうち、指を離したあとに届いた回数
        var gestureAfterRelease = 0
        var rawDelay = Stat()
        var bodyDelay = Stat()
        var nextTurnDelay = Stat()
        var gestureDelay = Stat()
        // 触れてから離すまで
        var touchDuration = Stat()
        // 生タッチの緑が出ていた時間(body が緑で評価されてから離すまで)
        var rawGreenDuration = Stat()
        // 押している間に、そのキーの枠が動いた回数(3948。緑になるとレイアウトの端数が変わる)
        var frameMoves = 0
    }

    private struct Pending {
        let touchID: ObjectIdentifier
        let touchTimestamp: TimeInterval
        let point: CGPoint
        let rawDelayMs: Int
        var hitFrames: [CGRect]
        var frameMoves = 0
        var bodyDelayMs: Int?
        var nextTurnDelayMs: Int?
        var releasedDelayMs: Int?
        var gestureFrame: CGRect?
        var gestureDelayMs: Int?
    }

    // まだ集計に入れていない接触(離すのと SwiftUI のジェスチャーが届くのと、両方そろったら集計へ入れる)。
    // 下の段では離すまでジェスチャーが届かないので数本ぶん持つ。あふれた分は届かなかったものとして集計へ入れる
    static let pendingLimit = 4
    static let bucketLimit = 48
    // 集計に出すのは、これ以上の回数を打ったキーだけ(ふだんの入力で行数を食わない)
    static let reportedMinimumTouches = 3

    private static var pendings: [Pending] = []
    private(set) static var buckets: [String: Bucket] = [:]

    private static func milliseconds(_ seconds: TimeInterval) -> Int {
        Int((seconds * 1000).rounded())
    }

    static func bucketKey(for frame: CGRect) -> String {
        "\(Int(frame.minX)),\(Int(frame.minY))"
    }

    static func rawBegan(
        id: ObjectIdentifier,
        at point: CGPoint,
        touchTimestamp: TimeInterval,
        now: TimeInterval,
        hitFrames: [CGRect]
    ) {
        pendings.append(
            Pending(
                touchID: id,
                touchTimestamp: touchTimestamp,
                point: point,
                rawDelayMs: milliseconds(now - touchTimestamp),
                hitFrames: hitFrames
            )
        )
        while pendings.count > pendingLimit {
            settle(pendings.removeFirst())
        }
    }

    // 指が離れた(取り消しも含む)
    static func rawEnded(id: ObjectIdentifier, now: TimeInterval) {
        guard let index = pendings.lastIndex(where: { $0.touchID == id && $0.releasedDelayMs == nil }) else {
            return
        }
        pendings[index].releasedDelayMs = milliseconds(now - pendings[index].touchTimestamp)
        if pendings[index].gestureFrame != nil {
            settle(pendings.remove(at: index))
        }
    }

    // 押している間に、印を立てたキーの枠が動いた(RawPressHighlight が印を新しい枠へ移した)。あとの突き合わせが
    // 新しい枠でできるよう、覚えている枠も付け替える
    static func frameMoved(from old: CGRect, to new: CGRect) {
        for index in pendings.indices where pendings[index].releasedDelayMs == nil {
            guard let hit = pendings[index].hitFrames.firstIndex(of: old) else {
                continue
            }
            pendings[index].hitFrames[hit] = new
            pendings[index].frameMoves += 1
        }
    }

    // body が生タッチの印で緑を描くと評価した。接触ごとに最初の 1 回だけ記録し、その接触の触れた時刻を返す
    // (呼び出し側が次の run loop で nextTurn を呼ぶ)
    static func bodyShowedPressed(frame: CGRect, now: TimeInterval) -> TimeInterval? {
        guard let index = pendings.lastIndex(where: { $0.bodyDelayMs == nil && $0.hitFrames.contains(frame) }) else {
            return nil
        }
        pendings[index].bodyDelayMs = milliseconds(now - pendings[index].touchTimestamp)
        return pendings[index].touchTimestamp
    }

    static func nextTurn(touchTimestamp: TimeInterval, now: TimeInterval) {
        guard let index = pendings.firstIndex(where: { $0.touchTimestamp == touchTimestamp }) else {
            return
        }
        pendings[index].nextTurnDelayMs = milliseconds(now - touchTimestamp)
    }

    // SwiftUI のジェスチャーがキーに届いた。開始位置の近い生タッチと突き合わせる。生タッチが見つからなければ、
    // そのキーの集計に「生タッチなし」として足す
    static func gestureArrived(frame: CGRect, startPoint: CGPoint, gestureTime: TimeInterval, now: TimeInterval) {
        let delayMs = milliseconds(now - gestureTime)
        let matched = pendings.lastIndex {
            $0.gestureFrame == nil
                && hypot($0.point.x - startPoint.x, $0.point.y - startPoint.y) <= RawPressHighlight.sameTouchDistance
        }
        guard let matched else {
            update(bucketKey(for: frame)) { bucket in
                bucket.gestures += 1
                bucket.rawUnseen += 1
                bucket.gestureDelay.add(delayMs)
            }
            return
        }
        pendings[matched].gestureFrame = frame
        pendings[matched].gestureDelayMs = delayMs
        if pendings[matched].releasedDelayMs != nil {
            settle(pendings.remove(at: matched))
        }
    }

    private static func update(_ key: String, _ change: (inout Bucket) -> Void) {
        guard buckets[key] != nil || buckets.count < bucketLimit else {
            return
        }
        var bucket = buckets[key] ?? Bucket()
        change(&bucket)
        buckets[key] = bucket
    }

    // 接触 1 回を集計へ入れる。ジェスチャーが届いたキー(届かなかったら、生タッチが印を立てたキー)の集計に足す。
    // どのキーにも入らず、ジェスチャーも届かなかった接触(キー以外の場所)は数えない
    private static func settle(_ pending: Pending) {
        guard let frame = pending.gestureFrame ?? pending.hitFrames.first else {
            return
        }
        update(bucketKey(for: frame)) { bucket in
            bucket.rawDelay.add(pending.rawDelayMs)
            bucket.frameMoves += pending.frameMoves
            if let releasedDelayMs = pending.releasedDelayMs {
                bucket.touchDuration.add(releasedDelayMs)
            }
            let rawMarkedThisKey = pending.hitFrames.contains(frame)
            if let gestureDelayMs = pending.gestureDelayMs {
                bucket.gestures += 1
                bucket.gestureDelay.add(gestureDelayMs)
                if rawMarkedThisKey {
                    bucket.rawSameKey += 1
                } else if pending.hitFrames.isEmpty {
                    bucket.rawNoKey += 1
                } else {
                    bucket.rawOtherKey += 1
                }
                if let releasedDelayMs = pending.releasedDelayMs, gestureDelayMs >= releasedDelayMs {
                    bucket.gestureAfterRelease += 1
                }
            } else {
                bucket.rawOnly += 1
            }
            guard rawMarkedThisKey else {
                return
            }
            if let bodyDelayMs = pending.bodyDelayMs {
                bucket.bodyDelay.add(bodyDelayMs)
                if let releasedDelayMs = pending.releasedDelayMs {
                    bucket.rawGreenDuration.add(max(0, releasedDelayMs - bodyDelayMs))
                }
            }
            if let nextTurnDelayMs = pending.nextTurnDelayMs {
                bucket.nextTurnDelay.add(nextTurnDelayMs)
            }
        }
    }

    // 集計を行にして返し、集計を空にする。まだ集計に入れていない接触も入れる
    static func takeSummaryLines() -> [String] {
        for pending in pendings {
            settle(pending)
        }
        pendings = []
        let taken = buckets
        buckets = [:]
        return taken.keys.sorted().compactMap { key in
            guard let bucket = taken[key], bucket.gestures + bucket.rawOnly >= reportedMinimumTouches else {
                return nil
            }
            return "枠\(key) 回数=\(bucket.gestures) 同じキー=\(bucket.rawSameKey) 別のキー=\(bucket.rawOtherKey)"
                + " 枠外=\(bucket.rawNoKey) 生タッチなし=\(bucket.rawUnseen) 届かず=\(bucket.rawOnly)"
                + " 離した後=\(bucket.gestureAfterRelease) 生=\(bucket.rawDelay.text)"
                + " 描=\(bucket.bodyDelay.text) 次周=\(bucket.nextTurnDelay.text) SwiftUI=\(bucket.gestureDelay.text)"
                + " 接触=\(bucket.touchDuration.text) 緑=\(bucket.rawGreenDuration.text) 枠の動き=\(bucket.frameMoves)"
        }
    }
}

#endif

// 対象のキーだけ RawTouchLongPress の合図を購読する(全キーに onReceive を付けると購読の分だけ SwiftUI 内部が太る)
struct RawLongPressReceiver: ViewModifier {
    let enabled: Bool
    let handler: (RawTouchLongPress.Event) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onReceive(RawTouchLongPress.events, perform: handler)
        } else {
            content
        }
    }
}

// 生タッチを RawTouchLongPress へ流すだけの認識器。状態を変えない(.possible のまま)ので他の操作を邪魔しない
final class RawTouchLongPressGestureRecognizer: UIGestureRecognizer {
    // 認識器を付けた view の中の位置を、SwiftUI の .global と同じ座標(ウインドウ)へ直す(3945)。
    // .global はウインドウの座標で、ホスティングビューの座標ではない(テストで確認)。3518〜3944 はホスティングビューの
    // 座標で取っていて、縦画面ではホスティングビューが透明な帯(17pt。3264)の分だけ下にあるので、生タッチの位置が
    // 枠より 17pt 上に見えていた。キーの上から 17pt に触れると、上の段のキーか隙間と判定されていた
    // (3590 の「段の境目付近」の食い違い、3923 の「枠の上 1〜20pt」の削除、3943 の緑が出ないキー)
    func globalPoint(forLocationInView point: CGPoint) -> CGPoint {
        view?.convert(point, to: nil) ?? point
    }

    private func forward(_ touches: Set<UITouch>, phase: UITouch.Phase) {
        guard let view else {
            return
        }
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let point = globalPoint(forLocationInView: touch.location(in: view))
            switch phase {
            case .began:
                RawTouchLongPress.touchBegan(id: id, at: point, timestamp: touch.timestamp)
                RawPressHighlight.touchBegan(id: id, at: point)
                #if DEBUG
                RawPressHighlightProbe.rawBegan(
                    id: id,
                    at: point,
                    touchTimestamp: touch.timestamp,
                    now: RawTouchLongPress.uptimeNow(),
                    hitFrames: RawPressHighlight.trackedFrames(forTouch: id)
                )
                #endif
            case .moved:
                RawTouchLongPress.touchMoved(id: id, to: point)
            case .ended:
                RawTouchLongPress.touchEnded(id: id, at: point, cancelled: false)
                RawPressHighlight.touchEnded(id: id)
                #if DEBUG
                RawPressHighlightProbe.rawEnded(id: id, now: RawTouchLongPress.uptimeNow())
                #endif
            default:
                RawTouchLongPress.touchEnded(id: id, at: point, cancelled: true)
                RawPressHighlight.touchEnded(id: id)
                #if DEBUG
                RawPressHighlightProbe.rawEnded(id: id, now: RawTouchLongPress.uptimeNow())
                #endif
            }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        // 空白キーのトラックパッド中の 2 本目の指は受け板が受けて捨てる(c10)。受け板はこの認識器を付けた view の
        // 子なので、受け板への touch もここに届く。流すと削除キー(生タッチ駆動)が 1 文字消すので、ここでも止める
        guard !SpaceTrackpadDisplayState.shared.isActive else {
            return
        }
        forward(touches, phase: .began)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        forward(touches, phase: .moved)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        forward(touches, phase: .ended)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        forward(touches, phase: .cancelled)
    }

    // 版 3438 の実機ログでは 2 本目以降の touch が捨てられていた(「生タッチ 判定」が無い)。SwiftUI の認識器が
    // 始まった時点で UIKit がこの認識器を妨げて(prevent)リセットし、touchesEnded/Cancelled が来ないまま
    // 追跡が残ったため。妨げられず・妨げずの認識器にし、リセットでも追跡を解く(3522)
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    override func reset() {
        super.reset()
        RawTouchLongPress.recognizerDidReset()
        RawPressHighlight.reset()
    }

    static func install(on view: UIView, surfaceView: UIView) {
        let recognizer = RawTouchLongPressGestureRecognizer(target: nil, action: nil)
        RawTouchLongPress.surfaceView = surfaceView
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        view.addGestureRecognizer(recognizer)
    }
}

enum LongPressCandidatePanelPlacement {
    case above
    case below
}

// 長押し候補パネルの並び。既定は横(欧文のアクセント選択)。縦は面選択のパレット(3124):
// 左下キーの真上に縦に積み、指を上へ滑らせて離すと決まる。項目が 2〜3 文字の語なので横だと
// 盤が盤面いっぱいに広がってしまう
enum LongPressCandidateAxis {
    case horizontal
    case vertical
}

// 横の長押しパネル(アクセント候補)で、指の真下にある候補を求める(3590)。パネルはキーの中央に揃えて
// 端で寄せるので、以前の「押した位置から何マス動いたか」で数えると、見た目と選ばれる候補がずれていた
// (9 候補の e では、キーの真上が 5 番目なのに 1 番目から数えていた。ユーザ報告)
enum LongPressHorizontalCandidateHitTest {
    // 出た直後の 1 番目から、指が半マス以上動いたキー。FlickKeyView に格納プロパティを足すとキー群の
    // 巨大なタプルが太る(2921 のスタック超過)ので、ここに置く。盤は同時に 1 つしか出ない
    static var keyIDLeftAnchor: String?

    // 出た直後の 1 番目から離れたか。横に半マス以上動くか、キーの上端(localY = 0)を越えて盤へ入ったら離れた(3613)
    static func hasLeftAnchor(deltaX: CGFloat, localY: CGFloat, slotWidth: CGFloat) -> Bool {
        abs(deltaX) >= slotWidth * 0.5 || localY < 0
    }

    // localX はキーの左端からの位置。パネルはキーの中央に置いて panelOffsetX だけ寄せたもの
    static func index(
        forLocalX localX: CGFloat,
        keyWidth: CGFloat,
        panelOffsetX: CGFloat,
        count: Int,
        cellWidth: CGFloat,
        spacing: CGFloat,
        padding: CGFloat
    ) -> Int {
        guard count > 0 else {
            return 0
        }
        let contentWidth = CGFloat(count) * cellWidth + CGFloat(max(0, count - 1)) * spacing
        let firstCellMinX = keyWidth * 0.5 + panelOffsetX - (contentWidth + padding * 2) * 0.5 + padding
        let slotWidth = cellWidth + spacing
        let rawIndex = Int(floor((localX - firstCellMinX + spacing * 0.5) / slotWidth))
        return max(0, min(count - 1, rawIndex))
    }
}

private struct KeyboardAccentColorKey: EnvironmentKey {
    static let defaultValue = Color(red: 0.06, green: 0.73, blue: 0.56)
}

private struct FlickGuideDisplayModeKey: EnvironmentKey {
    static let defaultValue: FlickGuideDisplayMode = .fourDirections
}

private struct FlickDirectionProfileKey: EnvironmentKey {
    static let defaultValue: FlickDirectionProfile = .ecritu
}

// キーボードのルートビューのグローバル座標での枠。iPad 互換モード(iPhone 専用アプリの拡張が
// 画面中央の小さな箱で出る)では UIScreen.main が iPad 全幅を返し、吹き出し・候補パネルの
// はみ出し判定が箱の外を基準にしてしまうため、実枠でクランプする(2786)。zero=未計測(UIScreen で代用)
private struct KeyboardContainerFrameKey: EnvironmentKey {
    static let defaultValue: CGRect = .zero
}

extension EnvironmentValues {
    var keyboardContainerFrame: CGRect {
        get { self[KeyboardContainerFrameKey.self] }
        set { self[KeyboardContainerFrameKey.self] = newValue }
    }

    // 横方向のクランプ範囲: 実枠が測れていれば [minX, maxX]、未計測なら画面全幅
    var keyboardHorizontalBounds: (minX: CGFloat, maxX: CGFloat) {
        let frame = keyboardContainerFrame
        if frame.width > 0 {
            return (frame.minX, frame.maxX)
        }
        return (0, UIScreen.main.bounds.width)
    }

    var keyboardAccentColor: Color {
        get { self[KeyboardAccentColorKey.self] }
        set { self[KeyboardAccentColorKey.self] = newValue }
    }

    var flickGuideDisplayMode: FlickGuideDisplayMode {
        get { self[FlickGuideDisplayModeKey.self] }
        set { self[FlickGuideDisplayModeKey.self] = newValue }
    }

    var flickDirectionProfile: FlickDirectionProfile {
        get { self[FlickDirectionProfileKey.self] }
        set { self[FlickDirectionProfileKey.self] = newValue }
    }
}

/// ガイド文字を 1 行で詰めて置く 3 つの修飾。ガイド文字の 3 か所で共通(3829)
private struct SingleLineGuideHint: ViewModifier {
    func body(content: Content) -> some View {
        content
            .lineLimit(1)
            .allowsTightening(true)
            .fixedSize(horizontal: true, vertical: false)
    }
}

struct FlickKeyView: View {
    private enum Metrics {
        static let keyCornerRadius: CGFloat = 10
        static let previewDistance: CGFloat = 44
        static let secondaryFlickThreshold: CGFloat = 12
        static let directionHintVerticalOffset: CGFloat = 16
        static let directionHintHorizontalOffset: CGFloat = 20

        static let longPressDelay: TimeInterval = 0.35
        static let candidateCellWidth: CGFloat = 34
        static let candidateCellHeight: CGFloat = 34
        static let candidateSpacing: CGFloat = 3
        static let candidatePanelPadding: CGFloat = 8
        static let candidatePanelVerticalPadding: CGFloat = 3
        static let candidatePanelContentInset: CGFloat = 16
        static let candidatePanelMinCellWidth: CGFloat = 24

        static let panelHorizontalMargin: CGFloat = 24
        static let panelSafetyInset: CGFloat = 10
        static let panelEdgeBuffer: CGFloat = 12
    }

    let kana: FlickKanaSet
    let onCommit: (String) -> Void
    var onCommitWithDirection: ((String, FlickDirection) -> Void)? = nil
    var mainLabelFontSize: CGFloat = 28
    var mainLabelFontWeight: Font.Weight = .bold
    var flickGuideDisplayModeOverride: FlickGuideDisplayMode? = nil
    var showsDirectionalHints: Bool = true
    var showsGuideText: Bool = true
    var idleReplacement: AnyView? = nil
    var longPressCandidates: [String] = []
    var longPressCandidatePanelPlacement: LongPressCandidatePanelPlacement = .above
    var longPressCandidateAxis: LongPressCandidateAxis = .horizontal
    // 縦並びのときの 1 項目の幅(語のラベル用)。横並びでは使わない
    var longPressCandidateCellWidth: CGFloat? = nil
    // 縦の盤(面選択のパレット)の列数。横画面は高さが足りないので 2 列に折る(ユーザー指定 3171)
    var longPressCandidateColumnCount: Int = 1
    // 長押し成立までの待ち時間の上書き(面選択のパレットは待たせない。3125)
    var longPressDelayOverride: TimeInterval? = nil
    var onLongPress: (() -> Void)? = nil
    var allowsDirectionalFlick: Bool = true
    var directionalFlickThreshold: CGFloat = 18
    var directionalCommitThreshold: CGFloat? = nil
    var activePreviewFontSize: CGFloat = 24
    var activeMainLabelFontSizeProvider: ((FlickDirection, String) -> CGFloat)? = nil
    var activePreviewFontSizeProvider: ((FlickDirection, String) -> CGFloat)? = nil
    var activePreviewHorizontalPadding: CGFloat = 12
    var directionalHintHorizontalOffset: CGFloat = Metrics.directionHintHorizontalOffset
    var directionalHintFontScale: CGFloat = 1
    var downDirectionalHintFontScale: CGFloat = 1
    var downDirectionalHintVerticalOffsetAdjustment: CGFloat = 0
    // ガイド文字の濃さ(ラベル色に掛ける不透明度)。数字モードだけ濃くする(3715)
    var directionalHintOpacity: Double = 0.55
    var onTouchStateChanged: (Bool) -> Void = { _ in }
    // 調査用ログ(記号面切替 2838): 設定するとこのキーの commit ごとに接触詳細(開始位置/移動量/接触時間)を診断へ流す。原因判明後に外す
    var touchForensicsLabel: String? = nil

    @State private var touchBeganAt: Date?
    @State private var activeDirection: FlickDirection = .milieu
    @State private var isTouching = false
    @State private var longPressIsActive = false
    @State private var highlightedLongPressIndex = 0
    @State private var longPressWorkItem: DispatchWorkItem?
    @State private var stuckTouchWatchdogWorkItem: DispatchWorkItem?
    @State private var didTriggerLongPressAction = false
    @State private var latestTouchLocationX: CGFloat = 0
    @State private var longPressAnchorLocationX: CGFloat = 0
    @State private var keyFrameInGlobal: CGRect = .zero
    @State private var secondaryFlickPrimaryDirection: FlickDirection?
    @State private var secondaryFlickVerticalDirection: FlickDirection?
    @State private var secondaryFlickAnchorTranslation: CGSize = .zero
    @GestureState private var isGestureInProgress = false
    @Environment(\.keyboardAccentColor) private var accentColor
    @Environment(\.flickGuideDisplayMode) private var flickGuideDisplayMode
    @Environment(\.flickDirectionProfile) private var flickDirectionProfile
    @Environment(\.keyboardHorizontalBounds) private var keyboardHorizontalBounds

    private let keyLabelColor = KeyboardThemePalette.keyLabel

    private var effectiveFlickGuideDisplayMode: FlickGuideDisplayMode {
        flickGuideDisplayModeOverride ?? flickGuideDisplayMode
    }

    private var centerLabelOffsetY: CGFloat {
        effectiveFlickGuideDisplayMode == .down ? -6 : 0
    }

    private var idleMainLabelFontSize: CGFloat {
        effectiveFlickGuideDisplayMode == .down ? min(mainLabelFontSize, 24) : mainLabelFontSize
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Metrics.keyCornerRadius, style: .continuous)
                .fill(showsPressedLook ? accentColor.opacity(0.85) : KeyboardThemePalette.keyBackground)

            RoundedRectangle(cornerRadius: Metrics.keyCornerRadius, style: .continuous)
                .stroke(KeyboardThemePalette.keyBorder, lineWidth: 1)

            // キーの字とガイド文字。空白キーのトラックパッド中はまとめて消す(c10)。購読をキーごとに 1 つにするため 1 つの束にする
            ZStack {
                if showsPressedLook {
                    Text(displayText)
                        .font(
                            .system(
                                size: resolvedActiveMainLabelFontSize(for: activeDirection),
                                weight: .bold,
                                design: .rounded
                            )
                            // 書式化の見本 1,000 は 5 字ぶん横に長い。幅の詰まった字面にして、
                            // それでも入らなければ縮める(ユーザー指摘 3155)。1 字のキーには影響しない
                            .width(displayTextNeedsCondensedWidth ? .condensed : .standard)
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 2)
                        .foregroundStyle(Color.white)
                } else if let idleReplacement {
                    idleReplacement
                        .offset(y: centerLabelOffsetY)
                } else {
                    Text(kana.center)
                        .font(.system(size: idleMainLabelFontSize, weight: mainLabelFontWeight, design: .rounded))
                        .foregroundStyle(keyLabelColor)
                        .offset(y: centerLabelOffsetY)
                }

                // ガイド文字は「隠す」のではなく「作らない」(2686)。以前は .opacity(0) で
                // 隠していたため、非表示のキーでも4方向ぶんの Text が常時生成され、
                // SwiftUI の AttributeGraph(実機実測 7.9MB、PropertyList.Tracker 1446件)を
                // 押し上げていた。押下中(showsPressedLook)も非表示なので同じ条件で分岐する
                if showsDirectionalHintTexts {
                    directionalHints
                }
                if showsDownDirectionalHintTexts {
                    downDirectionalHints
                }
            }
            .hiddenDuringSpaceTrackpad()

            if isTouching,
                !longPressIsActive,
                (activeDirection != .milieu || secondaryFlickPrimaryDirection != nil) {
                Text(displayText)
                    .font(
                        .system(
                            size: resolvedActivePreviewFontSize(for: activeDirection),
                            weight: .bold,
                            design: .rounded
                        )
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .allowsTightening(true)
                    // 吹き出しはキーの幅に縛らず字の幅で描く(3516)。ZStack はキーの幅を提案するので、半幅の
                    // アポストロフィーのキー(約 15pt)では字の取り分が負になり、緑のカプセルだけで字が描かれなかった
                    .fixedSize()
                    .foregroundStyle(.white)
                    .padding(.horizontal, activePreviewHorizontalPadding)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(accentColor.opacity(0.95)))
                    .offset(resolvedPreviewOffset)
            }

        }
        // 横長の長押しパネル(ラテン文字のアクセント候補)もキーの大きさに影響しない overlay に置く(3488)。以前は ZStack の
        // 子で、パネルの幅までキーが広がり同じ段の他のキーを押し縮めていた(上段では消えた。ユーザ報告の画像)
        .overlay {
            if longPressIsActive,
                !longPressCandidates.isEmpty,
                longPressCandidateAxis == .horizontal {
                longPressCandidatePanel
                    .fixedSize()
                    .offset(x: candidatePanelOffsetX, y: candidatePanelOffsetY)
                    .zIndex(KeyboardLayerZIndex.floatingOverlay)
                    .onAppear {
                        #if DEBUG
                        reportLongPressProbe()  // 調査用ログ(長押しパネルの遅れ 3507)
                        #endif
                    }
            }
        }
        // 縦の盤(面選択のパレット)はキーの左上を基準に置く(3128)。キー枠の測定値(preference)は
        // 実機でずっと (0,0) のままで寄せが効かず、盤の左が画面外へ出ていた(ユーザ報告の画像)。
        // overlay はレイアウトに影響せず、キーの枠に揃うので測定が要らない
        .overlay(alignment: .topLeading) {
            if longPressIsActive,
                !longPressCandidates.isEmpty,
                longPressCandidateAxis == .vertical {
                LongPressVerticalCandidatePanel(
                    candidates: longPressCandidates,
                    highlightedIndex: highlightedLongPressIndex,
                    cellWidth: longPressCandidateCellWidth ?? Metrics.candidateCellWidth,
                    columnCount: longPressCandidateColumnCount
                )
                    .offset(
                        x: LongPressVerticalCandidatePanel.keyLeadingInset,
                        y: -(LongPressVerticalCandidatePanel.panelHeight(
                            count: longPressCandidates.count,
                            columns: longPressCandidateColumnCount
                        ) + LongPressVerticalCandidatePanel.gap)
                    )
                    .zIndex(KeyboardLayerZIndex.floatingOverlay)
            }
        }
        .contentShape(Rectangle())
        .gesture(flickGesture)
        // キー枠の測定(横長の長押しパネルを画面端で寄せる計算に使う)。以前は GeometryReader+preference で、
        // キーごとに背景のビュー・preference の受け渡し・変更通知が AttributeGraph に常駐していた。
        // onGeometryChange は値が変わったときだけ呼ばれる軽い仕組み(3480。実機メモリグラフで SwiftUI 内部が約 2MB)
        // 枠といっしょにキーの字(生タッチの鍵)も測る(3943): 枠が同じで字だけが変わるキー(最下段の修飾キー、修飾で行が
        // 替わるかなキー)でも、生タッチ側の登録を今の字に付け替える
        .onGeometryChange(for: RawPressHighlight.Entry.self) { proxy in
            RawPressHighlight.Entry(keyID: rawLongPressKeyID, frame: proxy.frame(in: .global))
        } action: { newValue in
            RawPressHighlight.register(newValue, replacingFrame: keyFrameInGlobal)
            keyFrameInGlobal = newValue.frame
            if isRawLongPressDriven {
                RawTouchLongPress.register(keyID: newValue.keyID, frame: newValue.frame)
            }
        }
        .modifier(RawLongPressReceiver(enabled: isRawLongPressDriven, handler: handleRawLongPress))
        .onChange(of: isGestureInProgress) { _, inProgress in
            if !inProgress {
                finalizeTouchInteractionState()
            }
        }
        .onDisappear {
            finalizeTouchInteractionState()
            RawPressHighlight.unregister(RawPressHighlight.Entry(keyID: rawLongPressKeyID, frame: keyFrameInGlobal))
            if isRawLongPressDriven {
                RawTouchLongPress.unregister(keyID: rawLongPressKeyID, frame: keyFrameInGlobal)
            }
        }
        .zIndex(isTouching ? KeyboardLayerZIndex.touchingKey : 0)
    }

    // 横に長い字面(書式化の 1,000)かどうか。押している間のキーの描き方を変える
    private var displayTextNeedsCondensedWidth: Bool {
        displayText.count >= 4
    }

    private var displayText: String {
        if longPressIsActive,
            !longPressCandidates.isEmpty,
            longPressCandidates.indices.contains(highlightedLongPressIndex) {
            let candidate = longPressCandidates[highlightedLongPressIndex]
            // 面選択のパレットでは、押している間のキーの表示は面のアイコンだけにする(ユーザ指定 3129)。
            // 語のラベル(顔文字 等)はキーの幅に入らず 2 行に折り返してしまう
            if longPressCandidateAxis == .vertical {
                return LongPressVerticalCandidatePanel.iconByLabel[candidate]?.text ?? candidate
            }
            return candidate
        }

        if let secondaryOutput = resolvedSecondaryFlickOutput {
            return secondaryOutput
        }

        if let primaryDirection = secondaryFlickPrimaryDirection {
            return kana.output(for: primaryDirection)
        }

        return kana.output(for: activeDirection)
    }

    private var resolvedSecondaryFlickOutput: String? {
        guard let primaryDirection = secondaryFlickPrimaryDirection,
            let verticalDirection = secondaryFlickVerticalDirection else {
            return nil
        }

        return FlickKanaLayout.secondaryBracketFlickOutput(
            forPrimaryOutput: kana.output(for: primaryDirection),
            verticalDirection: verticalDirection,
            isYaKey: FlickKanaLayout.isYaKey(kana)
        )
    }

    private var resolvedPreviewOffset: CGSize {
        if let primaryDirection = secondaryFlickPrimaryDirection {
            let xOffset = primaryDirection == .gauche ? -Metrics.previewDistance : Metrics.previewDistance

            if let verticalDirection = secondaryFlickVerticalDirection,
                resolvedSecondaryFlickOutput != nil {
                let yOffset = verticalDirection == .haut ? -Metrics.previewDistance : Metrics.previewDistance
                return CGSize(width: xOffset, height: yOffset)
            }

            return CGSize(width: xOffset, height: 0)
        }

        return previewOffset(for: activeDirection)
    }

    private func resolvedActiveMainLabelFontSize(for direction: FlickDirection) -> CGFloat {
        // 面選択のパレット中は、キーの出力ではなく選んでいる面のアイコンを描いている。
        // 大きさの判定にキーの出力を渡すと別の字の指定が選ばれ、☺︎/^_^ の大きさが効かなかった
        // (ユーザー報告 3154)。この場合だけ実際に描いている字を渡す
        let currentText = longPressIsActive && longPressCandidateAxis == .vertical
            ? displayText
            : kana.output(for: direction)

        if let activeMainLabelFontSizeProvider {
            return activeMainLabelFontSizeProvider(direction, currentText)
        }

        return mainLabelFontSize
    }

    private func resolvedActivePreviewFontSize(for direction: FlickDirection) -> CGFloat {
        let previewText = kana.output(for: direction)

        if let activePreviewFontSizeProvider {
            return activePreviewFontSizeProvider(direction, previewText)
        }

        return activePreviewFontSize
    }

    private func previewOffset(for direction: FlickDirection) -> CGSize {
        switch direction {
        case .milieu:
            return CGSize(width: 0, height: -Metrics.previewDistance)
        case .haut:
            return CGSize(width: 0, height: -Metrics.previewDistance)
        case .droite:
            return CGSize(width: Metrics.previewDistance, height: 0)
        case .bas:
            return CGSize(width: 0, height: Metrics.previewDistance)
        case .gauche:
            return CGSize(width: -Metrics.previewDistance, height: 0)
        }
    }

    private var directionalHints: some View {
        ZStack {
            directionalHintText(kana.up, direction: .haut)
                .offset(y: -Metrics.directionHintVerticalOffset)

            directionalHintText(kana.down, direction: .bas)
                .offset(y: Metrics.directionHintVerticalOffset)

            directionalHintText(kana.left, direction: .gauche)
                .offset(x: -directionalHintHorizontalOffset)

            directionalHintText(kana.right, direction: .droite)
                .offset(x: directionalHintHorizontalOffset)
        }
        .allowsHitTesting(false)
    }

    // 押している間の見た目(緑の地・白い字)を描くか。SwiftUI のジェスチャーが届く前でも、生タッチが触れた瞬間に
    // 印を立てたら描く(RawPressHighlight 3943)。押していないときは自分の枠を読まない(body の描き直しを増やさない)
    private var showsPressedLook: Bool {
        if isTouching {
            return true
        }
        let pressedFrames = RawPressHighlight.state(for: rawLongPressKeyID).pressedFrames
        guard !pressedFrames.isEmpty else {
            return false
        }
        let showsRawPress = pressedFrames.contains(keyFrameInGlobal)
        #if DEBUG
        // 調査用ログ(触れた瞬間の緑 3944): body が緑で評価された時刻と、その次の run loop の時刻
        if showsRawPress,
            let touchTimestamp = RawPressHighlightProbe.bodyShowedPressed(
                frame: keyFrameInGlobal,
                now: RawTouchLongPress.uptimeNow()
            ) {
            DispatchQueue.main.async {
                RawPressHighlightProbe.nextTurn(touchTimestamp: touchTimestamp, now: RawTouchLongPress.uptimeNow())
            }
        }
        #endif
        return showsRawPress
    }

    // 4方向ガイドを描くか(旧 .opacity 条件と同値)
    private var showsDirectionalHintTexts: Bool {
        !showsPressedLook
            && showsGuideText
            && showsDirectionalHints
            && effectiveFlickGuideDisplayMode == .fourDirections
    }

    // 下段まとめガイドを描くか(旧 .opacity 条件と同値)
    private var showsDownDirectionalHintTexts: Bool {
        !showsPressedLook && showsGuideText && effectiveFlickGuideDisplayMode == .down
    }

    private var downDirectionalHints: some View {
        HStack(spacing: 2) {
            ForEach(Array(downDirectionalHintTexts.enumerated()), id: \.offset) { _, text in
                Text(text)
                    .font(downDirectionalHintFont(for: text))
                    .minimumScaleFactor(0.1)
                    .modifier(SingleLineGuideHint())
                    .foregroundStyle(keyLabelColor.opacity(directionalHintOpacity))
            }
        }
        .padding(.horizontal, 4)
        .offset(y: Metrics.directionHintVerticalOffset + downDirectionalHintVerticalOffsetAdjustment)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func directionalHintText(_ text: String, direction: FlickDirection) -> some View {
        if isModeSwitchHintText(text) {
            Text(text)
                .font(.system(size: 8, weight: .semibold, design: .rounded))
                .minimumScaleFactor(0.01)
                .modifier(SingleLineGuideHint())
                .tracking(-0.2)
                .scaleEffect(0.32)
                .foregroundStyle(keyLabelColor.opacity(directionalHintOpacity))
                .offset(specialDirectionalHintOffset(for: text, direction: direction))
        } else {
            Text(text)
                .font(directionalHintFont(for: text))
                .minimumScaleFactor(0.1)
                .modifier(SingleLineGuideHint())
                .foregroundStyle(keyLabelColor.opacity(directionalHintOpacity))
                .offset(specialDirectionalHintOffset(for: text, direction: direction))
        }
    }

    private func isModeSwitchHintText(_ text: String) -> Bool {
        let normalized = text.lowercased()
        return text == "123" || normalized == "abc"
    }

    private func directionalHintFont(for text: String) -> Font {
        guideTextFont(
            for: text,
            dakutenSize: 25,
            smallSize: 6,
            sizesByLength: (6, 7, 8, 9, 10),
            scale: scaledDirectionalHintSize
        )
    }

    private var downDirectionalHintTexts: [String] {
        kana.orderedDirectionalGuideTexts(for: flickDirectionProfile)
    }

    private func downDirectionalHintFont(for text: String) -> Font {
        guideTextFont(
            for: text,
            dakutenSize: 12,
            smallSize: 6,
            sizesByLength: (5, 6, 7, 8, 9),
            scale: scaledDownDirectionalHintSize
        )
    }

    // ガイド文字の字の大きさの表。sizesByLength は文字数 7 以上/5〜6/3〜4/2/1 の順の基準の大きさ(3829)
    private func guideTextFont(
        for text: String,
        dakutenSize: CGFloat,
        smallSize: CGFloat,
        sizesByLength: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat),
        scale: (CGFloat) -> CGFloat
    ) -> Font {
        if isDakutenGuideText(text) {
            return .system(size: scale(dakutenSize), weight: .bold, design: .rounded)
        }

        if text == "小" {
            return .system(size: scale(smallSize), weight: .semibold, design: .rounded)
        }

        switch text.count {
        case 7...:
            return .system(size: scale(sizesByLength.0), weight: .medium, design: .rounded)
        case 5...6:
            return .system(size: scale(sizesByLength.1), weight: .medium, design: .rounded)
        case 3...4:
            return .system(size: scale(sizesByLength.2), weight: .semibold, design: .rounded)
        case 2:
            return .system(size: scale(sizesByLength.3), weight: .semibold, design: .rounded)
        default:
            return .system(size: scale(sizesByLength.4), weight: .semibold, design: .rounded)
        }
    }

    private func scaledDirectionalHintSize(_ baseSize: CGFloat) -> CGFloat {
        baseSize * directionalHintFontScale
    }

    private func scaledDownDirectionalHintSize(_ baseSize: CGFloat) -> CGFloat {
        scaledDirectionalHintSize(baseSize) * downDirectionalHintFontScale
    }

    private func isDakutenGuideText(_ text: String) -> Bool {
        text == "゛" || text == "゜"
    }

    private func specialDirectionalHintOffset(for text: String, direction: FlickDirection) -> CGSize {
        guard isDakutenGuideText(text) else {
            return .zero
        }

        let baseOffset: CGSize

        switch direction {
        case .haut:
            baseOffset = CGSize(width: 4, height: 8)
        case .gauche:
            baseOffset = CGSize(width: 8, height: 4)
        case .droite:
            baseOffset = CGSize(width: 4, height: 4)
        case .bas:
            baseOffset = CGSize(width: 4, height: 4)
        case .milieu:
            baseOffset = CGSize(width: 4, height: 4)
        }

        // Keep the two marks visually distinct: handakuten slightly right/down,
        // dakuten slightly down to stay inside the key while preserving alignment.
        if text == "゜" {
            return CGSize(width: baseOffset.width + 1, height: baseOffset.height + 1)
        }

        if text == "゛" {
            return CGSize(width: baseOffset.width, height: baseOffset.height + 2)
        }

        return baseOffset
    }

    @ViewBuilder
    private func longPressCandidateCell(index: Int, candidate: String, cellWidth: CGFloat, fontSize: CGFloat) -> some View {
        Text(candidate)
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(KeyboardThemePalette.longPressPanelText)
            .frame(width: cellWidth, height: Metrics.candidateCellHeight)
            .modifier(LongPressPanelCellChrome(isHighlighted: index == highlightedLongPressIndex))
    }

    private var longPressCandidatePanel: some View {
        let cellWidth = effectiveCandidateCellWidth
        let candidateFontSize: CGFloat = cellWidth < 30 ? 18 : 20

        return HStack(spacing: Metrics.candidateSpacing) {
            ForEach(Array(longPressCandidates.enumerated()), id: \.offset) { index, candidate in
                longPressCandidateCell(index: index, candidate: candidate, cellWidth: cellWidth, fontSize: candidateFontSize)
            }
        }
        .padding(.horizontal, Metrics.candidatePanelPadding)
        .padding(.vertical, Metrics.candidatePanelVerticalPadding)
        .modifier(LongPressPanelFrame(cornerRadius: Metrics.keyCornerRadius))
    }

    private var candidatePanelWidth: CGFloat {
        let count = CGFloat(longPressCandidates.count)
        let contentWidth = count * effectiveCandidateCellWidth + max(0, count - 1) * Metrics.candidateSpacing
        return contentWidth + Metrics.candidatePanelContentInset
    }

    private var effectiveCandidateCellWidth: CGFloat {
        guard !longPressCandidates.isEmpty else {
            return Metrics.candidateCellWidth
        }

        let count = CGFloat(longPressCandidates.count)
        let sideInset = Metrics.panelHorizontalMargin + Metrics.panelSafetyInset + Metrics.panelEdgeBuffer
        let bounds = keyboardHorizontalBounds
        let maxPanelWidth = (bounds.maxX - bounds.minX) - sideInset * 2
        let availableContentWidth = maxPanelWidth - Metrics.candidatePanelContentInset - max(0, count - 1) * Metrics.candidateSpacing
        let maxCellWidth = floor(availableContentWidth / count)

        return max(Metrics.candidatePanelMinCellWidth, min(Metrics.candidateCellWidth, maxCellWidth))
    }

    private var candidatePanelOffsetX: CGFloat {
        guard keyFrameInGlobal.width > 0,
                !longPressCandidates.isEmpty else {
            return 0
        }

        let panelWidth = candidatePanelWidth
        let bounds = keyboardHorizontalBounds
        let panelMinX = keyFrameInGlobal.midX - panelWidth * 0.5
        let panelMaxX = keyFrameInGlobal.midX + panelWidth * 0.5
        let minX = bounds.minX + Metrics.panelHorizontalMargin + Metrics.panelSafetyInset + Metrics.panelEdgeBuffer
        let maxX = bounds.maxX - (Metrics.panelHorizontalMargin + Metrics.panelSafetyInset + Metrics.panelEdgeBuffer)
        var shift: CGFloat = 0

        if panelMinX < minX {
            shift += minX - panelMinX
        }

        if panelMaxX > maxX {
            shift -= panelMaxX - maxX
        }

        return shift
    }

    private var candidatePanelOffsetY: CGFloat {
        switch longPressCandidatePanelPlacement {
        case .above:
            return -Metrics.previewDistance
        case .below:
            return Metrics.previewDistance
        }
    }

    private var flickGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isGestureInProgress) { _, state, _ in
                state = true
            }
            .onChanged { value in
                if !isTouching {
                    // 生タッチ側で既に確定した押し(RawTouchLongPress 3516)。遅れて届いた SwiftUI の判定では何もしない
                    if isRawLongPressDriven, RawTouchLongPress.takeConsumed(keyID: rawLongPressKeyID) {
                        didTriggerLongPressAction = true
                        return
                    }
                    if isRawLongPressDriven {
                        RawTouchLongPress.yield(toKeyID: rawLongPressKeyID)
                    }
                    let gestureStartPoint = CGPoint(
                        x: keyFrameInGlobal.minX + value.startLocation.x,
                        y: keyFrameInGlobal.minY + value.startLocation.y
                    )
                    #if DEBUG
                    // 調査用ログ(触れた瞬間の緑 3944)。value.time は端末の稼働時間が基準(上の longPressProbe と同じ)
                    RawPressHighlightProbe.gestureArrived(
                        frame: keyFrameInGlobal,
                        startPoint: gestureStartPoint,
                        gestureTime: value.time.timeIntervalSinceReferenceDate,
                        now: RawTouchLongPress.uptimeNow()
                    )
                    #endif
                    RawPressHighlight.yield(
                        toKeyID: rawLongPressKeyID,
                        frame: keyFrameInGlobal,
                        startPoint: gestureStartPoint
                    )
                    // 調査用ログ(長押しパネルの遅れ 3507): 接触の時刻と届いた時刻(差が配送遅れ)。接触開始の処理
                    // (onTouchStateChanged 等)より前に取り、OS の配送と自前の処理を切り分ける(3511)。
                    // 自前の処理の時間は「接触処理」として別に出す
                    #if DEBUG
                    let probeStartedAt = Date()
                    if !longPressCandidates.isEmpty {
                        KeyboardStuckTouchDiagnostics.longPressProbeLabel = longPressCandidates.first
                        KeyboardStuckTouchDiagnostics.longPressProbeDeliveryDelayMs = Int(
                            ((RawTouchLongPress.uptimeNow() - value.time.timeIntervalSinceReferenceDate) * 1000).rounded())
                        KeyboardStuckTouchDiagnostics.longPressProbeKeyMidY = keyFrameInGlobal.midY
                        KeyboardStuckTouchDiagnostics.longPressProbeDeliveredAt = probeStartedAt
                        KeyboardStuckTouchDiagnostics.longPressProbeFiredAt = nil
                    }
                    #endif
                    onTouchStateChanged(true)
                    didTriggerLongPressAction = false
                    scheduleLongPressIfNeeded(touchTime: value.time)
                    resetSecondaryFlickState()
                    scheduleStuckTouchWatchdog()
                    touchBeganAt = value.time
                    #if DEBUG
                    if !longPressCandidates.isEmpty {
                        KeyboardStuckTouchDiagnostics.longPressProbeTouchHandlingMs = Int(
                            (Date().timeIntervalSince(probeStartedAt) * 1000).rounded())
                    }
                    #endif
                }
                isTouching = true
                latestTouchLocationX = value.location.x

                if didTriggerLongPressAction {
                    return
                }

                if longPressIsActive {
                    let nextIndex = longPressCandidateAxis == .vertical
                        ? longPressIndex(forVertical: value.location.y)
                        : longPressIndex(for: value.location.x, localY: value.location.y)
                    // 面選択のパレット(縦)は触れた瞬間に出る(3174。3623 で戻した)ので、盤が出たあとに右へ動いたら
                    // 盤を畳んで右フリックに切り替える。盤の中の面を選んでいる(上へ動いた)ときは畳まない
                    if longPressCandidateAxis == .vertical,
                        nextIndex == LongPressVerticalCandidatePanel.noSelection,
                        allowsDirectionalFlick,
                        !kana.output(for: .droite).isEmpty,
                        FlickGestureResolver.resolve(
                            translation: value.translation,
                            threshold: directionalFlickThreshold
                        ) == .droite {
                        longPressIsActive = false
                        highlightedLongPressIndex = LongPressVerticalCandidatePanel.noSelection
                    } else {
                        highlightedLongPressIndex = nextIndex
                        return
                    }
                }

                guard allowsDirectionalFlick else {
                    activeDirection = .milieu
                    resetSecondaryFlickState()
                    return
                }

                let resolvedDirection = FlickGestureResolver.resolve(
                    translation: value.translation,
                    threshold: directionalFlickThreshold
                )
                let effectiveResolvedDirection = effectiveDirection(for: resolvedDirection)
                activeDirection = effectiveResolvedDirection

                if effectiveResolvedDirection != .milieu,
                    (onLongPress != nil && longPressCandidates.isEmpty) || longPressCandidateAxis == .vertical {
                    // Do not let long-press override a deliberate directional flick.
                    // 面選択のパレット(縦)のキーも同じ: 右フリックの途中で盤を出さない(3618)
                    cancelLongPressTimer()
                }

                updateSecondaryFlickState(
                    translation: value.translation,
                    resolvedDirection: effectiveResolvedDirection
                )
            }
            .onEnded { value in
                cancelLongPressTimer()

                if didTriggerLongPressAction {
                    finalizeTouchInteractionState()
                    return
                }

                let committedDirection: FlickDirection = {
                    guard !longPressIsActive,
                        allowsDirectionalFlick,
                        let directionalCommitThreshold else {
                        return activeDirection
                    }

                    let resolvedDirection = FlickGestureResolver.resolve(
                        translation: value.translation,
                        threshold: directionalCommitThreshold
                    )
                    return effectiveDirection(for: resolvedDirection)
                }()

                let committedText: String
                let committedDirectionForCallback: FlickDirection

                if longPressIsActive,
                    longPressCandidateAxis == .vertical,
                    !longPressCandidates.indices.contains(highlightedLongPressIndex) {
                    // 盤を出したまま、どれも選ばずに離した。長く押していたなら何も起きない
                    // (ユーザ指定 3138)。盤は触れた瞬間に出る(modePaletteLongPressDelay=0。3618 で右フリックのため 0.35 に戻したが 3623 で元に。右へ動けば盤を畳む)ので、
                    // 出た直後(400ms まで)に離したときは「ただのタップ」として扱う
                    // ─ でないと面切替のタップが遅い指で効かなくなる
                    let heldMs = touchBeganAt.map { Int(value.time.timeIntervalSince($0) * 1000) } ?? 0
                    guard heldMs <= Self.paletteTapReleaseMaxMs else {
                        finalizeTouchInteractionState()
                        return
                    }

                    let tapText = kana.output(for: .milieu)
                    finalizeTouchInteractionState()
                    if let onCommitWithDirection {
                        onCommitWithDirection(tapText, .milieu)
                    } else {
                        onCommit(tapText)
                    }
                    return
                }

                if longPressIsActive,
                    !longPressCandidates.isEmpty,
                    longPressCandidates.indices.contains(highlightedLongPressIndex) {
                    committedText = longPressCandidates[highlightedLongPressIndex]
                    committedDirectionForCallback = committedDirection
                } else if let secondaryOutput = resolvedSecondaryFlickOutput,
                    let primaryDirection = secondaryFlickPrimaryDirection {
                    committedText = secondaryOutput
                    committedDirectionForCallback = primaryDirection
                } else if let primaryDirection = secondaryFlickPrimaryDirection {
                    committedText = kana.output(for: primaryDirection)
                    committedDirectionForCallback = primaryDirection
                } else {
                    committedText = kana.output(for: committedDirection)
                    committedDirectionForCallback = committedDirection
                }

                // 面を切り替えるキーの「短すぎる接触」判定に使う(定数コメント参照。2938)
                let commitDurationMs = touchBeganAt.map { Int(value.time.timeIntervalSince($0) * 1000) }
                KeyboardStuckTouchDiagnostics.lastCommitDurationMs = commitDurationMs
                // 調査用ログ(記号面切替 2838): 触った覚えの無い左下キー commit の接触詳細。原因判明後に外す
                // 受け手のログは Debug だけなので、Release では文字列も組み立てない(3413)
                #if DEBUG
                if let touchForensicsLabel {
                    let size = keyFrameInGlobal.size
                    let start = value.startLocation
                    let durationMs = commitDurationMs ?? -1
                    let detail = String(
                        format: "%@ dir=%@ start=(%.0f,%.0f)/key=(%.0f,%.0f) move=(%.0f,%.0f) durMs=%d longPress=%d",
                        touchForensicsLabel, String(describing: committedDirectionForCallback),
                        start.x, start.y, size.width, size.height,
                        value.translation.width, value.translation.height, durationMs, longPressIsActive ? 1 : 0
                    )
                    KeyboardStuckTouchDiagnostics.onTouchForensics?(detail)
                }
                #endif

                finalizeTouchInteractionState()

                if let onCommitWithDirection {
                    onCommitWithDirection(committedText, committedDirectionForCallback)
                } else {
                    onCommit(committedText)
                }
            }
    }

    private func effectiveDirection(for direction: FlickDirection) -> FlickDirection {
        guard direction != .milieu else {
            return .milieu
        }

        return kana.output(for: direction).isEmpty ? .milieu : direction
    }

    private func updateSecondaryFlickState(
        translation: CGSize,
        resolvedDirection: FlickDirection
    ) {
        if secondaryFlickPrimaryDirection == nil {
            guard resolvedDirection == .gauche || resolvedDirection == .droite else {
                return
            }

            let primaryOutput = kana.output(for: resolvedDirection)

            guard FlickKanaLayout.hasSecondaryFlickOutput(forPrimaryOutput: primaryOutput, isYaKey: FlickKanaLayout.isYaKey(kana)) else {
                return
            }

            secondaryFlickPrimaryDirection = resolvedDirection
            secondaryFlickVerticalDirection = nil
            secondaryFlickAnchorTranslation = translation
            return
        }

        guard let primaryDirection = secondaryFlickPrimaryDirection else {
            return
        }

        if (primaryDirection == .gauche && resolvedDirection == .droite)
            || (primaryDirection == .droite && resolvedDirection == .gauche) {
            resetSecondaryFlickState()
            return
        }

        let relativeTranslation = CGSize(
            width: translation.width - secondaryFlickAnchorTranslation.width,
            height: translation.height - secondaryFlickAnchorTranslation.height
        )
        let resolvedVerticalDirection = FlickGestureResolver.resolve(
            translation: relativeTranslation,
            threshold: Metrics.secondaryFlickThreshold
        )

        if resolvedVerticalDirection == .haut || resolvedVerticalDirection == .bas {
            secondaryFlickVerticalDirection = resolvedVerticalDirection
            return
        }

        secondaryFlickVerticalDirection = nil
    }

    private func resetSecondaryFlickState() {
        secondaryFlickPrimaryDirection = nil
        secondaryFlickVerticalDirection = nil
        secondaryFlickAnchorTranslation = .zero
    }

    // 盤を出したまま何も選ばずに離したとき、これ以内なら「ただのタップ」とみなす(3174)
    static let paletteTapReleaseMaxMs = 400

    // 生タッチ駆動の長押し(RawTouchLongPress 3516)の対象: アクサン候補を持ちフリックの効かないラテン文字キー
    private var isRawLongPressDriven: Bool {
        !allowsDirectionalFlick && !longPressCandidates.isEmpty && longPressCandidateAxis == .horizontal && onLongPress == nil
    }

    private var rawLongPressKeyID: String {
        RawTouchLongPress.keyID(for: kana)
    }

    // 生タッチ側からの合図。盤を出す/選択を動かす/離したら確定。SwiftUI のジェスチャーが既に届いている
    // (isGestureInProgress)なら選択と確定は SwiftUI 側に任せ、ここでは盤を出すだけ
    private func handleRawLongPress(_ event: RawTouchLongPress.Event) {
        guard event.keyID == rawLongPressKeyID else {
            return
        }
        let localX = event.globalX - keyFrameInGlobal.minX
        switch event.kind {
        case .activate:
            guard !longPressIsActive, !didTriggerLongPressAction else {
                return
            }
            cancelLongPressTimer()
            if !isTouching {
                isTouching = true
                onTouchStateChanged(true)
            }
            activeDirection = .milieu
            latestTouchLocationX = localX
            longPressAnchorLocationX = localX
            LongPressHorizontalCandidateHitTest.keyIDLeftAnchor = nil
            highlightedLongPressIndex = 0
            longPressIsActive = true
            #if DEBUG
            KeyboardStuckTouchDiagnostics.longPressProbeLabel = longPressCandidates.first
            KeyboardStuckTouchDiagnostics.longPressProbeRawActivatedAt = Date()
            KeyboardStuckTouchDiagnostics.longPressProbeFiredAt = nil
            #endif
        case .move:
            guard longPressIsActive, !isGestureInProgress else {
                return
            }
            latestTouchLocationX = localX
            highlightedLongPressIndex = longPressIndex(for: localX, localY: event.globalY - keyFrameInGlobal.minY)
        case .end:
            guard longPressIsActive, !isGestureInProgress else {
                return
            }
            let committedText = longPressCandidates.indices.contains(highlightedLongPressIndex)
                ? longPressCandidates[highlightedLongPressIndex]
                : kana.output(for: .milieu)
            RawTouchLongPress.noteConsumed(keyID: rawLongPressKeyID)
            finalizeTouchInteractionState()
            if let onCommitWithDirection {
                onCommitWithDirection(committedText, .milieu)
            } else {
                onCommit(committedText)
            }
        case .cancel:
            guard longPressIsActive, !isGestureInProgress else {
                return
            }
            finalizeTouchInteractionState()
        case .press:
            // 触れた瞬間の合図は削除キー(ActionKeyButton)向け。アクサン候補のキーには来ない
            break
        }
    }

    // 長押しの待ち時間は、指が触れた時刻(touchTime。端末の稼働時間基準)から数える(3515)。
    // 実機(2026-10-11)では、下段(常に)と中段(ときどき)で、触れてから onChanged が届くまでに約 0.67 秒の
    // 遅れがあった(上段は約 0.1 秒。自前の接触処理は 0ms なので OS 側の配送)。届いてから 0.35 秒数えると
    // 下段のアクサン候補だけ 1.1 秒かかって見える。届いた時点で既に 0.35 秒以上押していれば、すぐ出す。
    // フリックが効くキー(かな)は、遅れて届いた最初のイベントが既に移動中のことがあるので補正しない。
    // ただし面選択のパレット(縦)のキーは補正する(3618。右フリックを生かすため待ちを 0 から 0.35 秒に戻した。
    // 届いた時点で既に動いていればタイマーを捨て、発火時にも動いていないことを見るので、移動中でも盤は出ない)
    private func longPressDelayCompensation(touchTime: Date) -> TimeInterval {
        guard !longPressCandidates.isEmpty,
            !allowsDirectionalFlick || longPressCandidateAxis == .vertical else {
            return 0
        }
        let deliveryDelay = RawTouchLongPress.uptimeNow() - touchTime.timeIntervalSinceReferenceDate
        // 稼働時間基準でない Date が来たら(負や桁違い)補正しない
        guard deliveryDelay > 0, deliveryDelay < 5 else {
            return 0
        }
        return deliveryDelay
    }

    private func scheduleLongPressIfNeeded(touchTime: Date) {
        guard !longPressCandidates.isEmpty || onLongPress != nil else {
            return
        }

        cancelLongPressTimer()
        let compensation = longPressDelayCompensation(touchTime: touchTime)
        #if DEBUG
        if !longPressCandidates.isEmpty {
            KeyboardStuckTouchDiagnostics.longPressProbeCompensationMs = Int((compensation * 1000).rounded())
        }
        #endif

        let workItem = DispatchWorkItem {
            if let onLongPress {
                didTriggerLongPressAction = true
                onLongPress()
                return
            }
            // 生タッチ側が先に盤を出していたら、選択位置をここで戻さない(3516)
            guard !longPressIsActive else {
                return
            }
            // 面選択のパレット(縦)のキーで既に指が動いている(右フリックの途中)なら盤を出さない(3618)
            if longPressCandidateAxis == .vertical, activeDirection != .milieu {
                return
            }

            longPressIsActive = true
            #if DEBUG
            KeyboardStuckTouchDiagnostics.longPressProbeFiredAt = Date()  // 調査用ログ(長押しパネルの遅れ 3507)
            #endif
            activeDirection = .milieu
            longPressAnchorLocationX = latestTouchLocationX
            LongPressHorizontalCandidateHitTest.keyIDLeftAnchor = nil
            // 縦(面選択のパレット)は、指が盤に入るまでどれも選ばない(ユーザ指定 3138)
            highlightedLongPressIndex = longPressCandidateAxis == .vertical
                ? LongPressVerticalCandidatePanel.noSelection
                : 0
        }

        longPressWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + max(0, (longPressDelayOverride ?? Metrics.longPressDelay) - compensation),
            execute: workItem
        )
    }

    private func cancelLongPressTimer() {
        longPressWorkItem?.cancel()
        longPressWorkItem = nil
    }

    #if DEBUG
    // 調査用ログ(長押しパネルの遅れ 3507): 接触→配送→タイマー発火→パネル出現 の各区間(ms)を診断ログへ 1 行。
    // 配送遅れ = 指が触れた時刻(value.time)と onChanged が届いた時刻の差。下段だけ大きければ OS 側の遅延、
    // パネル出現だけ大きければ描画(main の詰まり)。原因判明後に外す
    private func reportLongPressProbe() {
        if let label = KeyboardStuckTouchDiagnostics.longPressProbeLabel,
            let activatedAt = KeyboardStuckTouchDiagnostics.longPressProbeRawActivatedAt {
            // 生タッチ駆動(3516): 触れてから起動まで(生タッチ側の時刻)と、起動からパネル出現まで
            KeyboardStuckTouchDiagnostics.longPressProbeLabel = nil
            KeyboardStuckTouchDiagnostics.longPressProbeRawActivatedAt = nil
            let now = Date()
            let beganAt = KeyboardStuckTouchDiagnostics.longPressProbeRawBeganAt
            let sinceBeganMs = beganAt.map { Int((activatedAt.timeIntervalSince($0) * 1000).rounded()) } ?? -1
            let appearMs = Int((now.timeIntervalSince(activatedAt) * 1000).rounded())
            KeyboardStuckTouchDiagnostics.onTouchForensics?(
                "長押し計測(生タッチ駆動) key=\(label) 触れてから起動=\(sinceBeganMs)ms パネル出現=\(appearMs)ms"
                    + " 合計=\(sinceBeganMs + appearMs)ms 登録キー=\(RawTouchLongPress.registeredKeyCount)"
            )
            return
        }
        guard let label = KeyboardStuckTouchDiagnostics.longPressProbeLabel,
            let deliveryDelayMs = KeyboardStuckTouchDiagnostics.longPressProbeDeliveryDelayMs,
            let deliveredAt = KeyboardStuckTouchDiagnostics.longPressProbeDeliveredAt,
            let firedAt = KeyboardStuckTouchDiagnostics.longPressProbeFiredAt else {
            return
        }
        KeyboardStuckTouchDiagnostics.longPressProbeLabel = nil
        let now = Date()
        func ms(_ from: Date, _ to: Date) -> Int { Int((to.timeIntervalSince(from) * 1000).rounded()) }
        let plannedMs = Int(((longPressDelayOverride ?? Metrics.longPressDelay) * 1000).rounded())
        let timerMs = ms(deliveredAt, firedAt)
        let appearMs = ms(firedAt, now)
        let midY = KeyboardStuckTouchDiagnostics.longPressProbeKeyMidY ?? -1
        let screenHeight = UIScreen.main.bounds.height
        KeyboardStuckTouchDiagnostics.onTouchForensics?(
            "長押し計測 key=\(label) 配送遅れ=\(deliveryDelayMs)ms"
                + " 接触処理=\(KeyboardStuckTouchDiagnostics.longPressProbeTouchHandlingMs ?? -1)ms"
                + " 補正=\(KeyboardStuckTouchDiagnostics.longPressProbeCompensationMs ?? 0)ms"
                + " タイマー=\(timerMs)ms(予定 \(plannedMs))"
                + " パネル出現=\(appearMs)ms 合計=\(deliveryDelayMs + timerMs + appearMs)ms"
                + String(format: " キー中心y=%.0f/画面高=%.0f(下端まで %.0fpt)", midY, screenHeight, screenHeight - midY)
        )
    }
    #endif

    private func scheduleStuckTouchWatchdog() {
        // SwiftUI の @GestureState reset / .onEnded がメインスレッド過負荷等で
        // 取りこぼされ isTouching が残ってしまうケースのフェイルセーフ。
        // 既存タイマーをキャンセルして 1.2 秒後に「指は離れているのに isTouching=true」
        // の状態を検知したら強制的に押下表示を解除する。
        stuckTouchWatchdogWorkItem?.cancel()

        let workItem = DispatchWorkItem {
            if isTouching && !isGestureInProgress {
                KeyboardStuckTouchDiagnostics.onForceClear?("FlickKeyView key=\(kana.label)")
                finalizeTouchInteractionState()
            }
        }
        stuckTouchWatchdogWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }

    private func cancelStuckTouchWatchdog() {
        stuckTouchWatchdogWorkItem?.cancel()
        stuckTouchWatchdogWorkItem = nil
    }

    private func finalizeTouchInteractionState() {
        cancelLongPressTimer()
        cancelStuckTouchWatchdog()
        activeDirection = .milieu
        resetSecondaryFlickState()
        longPressIsActive = false
        latestTouchLocationX = 0
        longPressAnchorLocationX = 0
        if LongPressHorizontalCandidateHitTest.keyIDLeftAnchor == rawLongPressKeyID {
            LongPressHorizontalCandidateHitTest.keyIDLeftAnchor = nil
        }
        didTriggerLongPressAction = false

        if isTouching {
            isTouching = false
            onTouchStateChanged(false)
        }
    }

    // 縦並び: キー上辺(local y = 0)より上に積んだ盤の何段目かを、指の y から決める
    private func longPressIndex(forVertical locationY: CGFloat) -> Int {
        guard !longPressCandidates.isEmpty else {
            return 0
        }

        return LongPressVerticalCandidatePanel.index(
            forLocalX: latestTouchLocationX,
            localY: locationY,
            count: longPressCandidates.count,
            columns: longPressCandidateColumnCount,
            cellWidth: longPressCandidateCellWidth ?? Metrics.candidateCellWidth
        )
    }

    private func longPressIndex(for locationX: CGFloat, localY: CGFloat) -> Int {
        guard !longPressCandidates.isEmpty else {
            return 0
        }

        // 出た直後は 1 番目(元の文字)。指が横に半マス以上動くか、キーの上端を越えて盤へ入ってからは、指の真下の候補を選ぶ
        // (3590。真上の盤へ動かしても 1 番目のままで、e の真上の é が選べなかった。3613、ユーザ報告)
        let slotWidth = effectiveCandidateCellWidth + Metrics.candidateSpacing
        if LongPressHorizontalCandidateHitTest.keyIDLeftAnchor != rawLongPressKeyID {
            guard LongPressHorizontalCandidateHitTest.hasLeftAnchor(
                deltaX: locationX - longPressAnchorLocationX,
                localY: localY,
                slotWidth: slotWidth
            ) else {
                return 0
            }
            LongPressHorizontalCandidateHitTest.keyIDLeftAnchor = rawLongPressKeyID
        }
        return LongPressHorizontalCandidateHitTest.index(
            forLocalX: locationX,
            keyWidth: keyFrameInGlobal.width,
            panelOffsetX: candidatePanelOffsetX,
            count: longPressCandidates.count,
            cellWidth: effectiveCandidateCellWidth,
            spacing: Metrics.candidateSpacing,
            padding: Metrics.candidatePanelPadding
        )
    }
}

#Preview {
    FlickKeyView(kana: FlickKanaLayout.fiveByTwoRows[0][0]) { _ in }
        .frame(width: 64, height: 58)
        .padding()
}
