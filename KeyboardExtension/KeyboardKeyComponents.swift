import Combine
import Foundation
import SwiftUI
import UIKit

// 影は SwiftUI の .shadow を使わず、ぼかした図形を下に敷いて描く(3290)。
// 実機のメモリグラフで、.shadow は UIKit の影専用ビュー(_UIRoundedRectShadowView)になり、大きさごとに
// 約 1.4MB の影の画像を UIKit の画像キャッシュへ溜めていた(47MB のプロセスで 19.7MB)。長押しパネルや
// 吹き出しは候補の数・文字の幅で大きさが毎回変わるので、出すたびに画像が増える。シミュレーターは影を
// レイヤーで描くためこの経路を通らず、再現しない
//
// 型は AnyView で包んで呼び元へ漏らさない(3298)。包まずに some View を返していた 3290 では、吹き出しの
// 型(fill/offset/blur/allowsHitTesting)が KeyboardRootView の型へ積み上がり、Release(-O wholemodule)の
// swift-frontend が opaque type の置き換えで回り続けてビルドが終わらなくなった(30 分超。.shadow に戻すと 4 分台)。
// [[project_release_wmo_body_limit]] と同じ系統。影は小さな吹き出しだけなので AnyView の差分計算の損は無視できる
extension View {
    func keyboardSoftShadow<S: Shape>(_ shape: S, color: Color, radius: CGFloat, y: CGFloat) -> ModifiedContent<Self, _BackgroundModifier<AnyView>> {
        modifier(_BackgroundModifier(
            background: AnyView(
                shape
                    .fill(color)
                    .offset(y: y)
                    .blur(radius: radius)
                    .allowsHitTesting(false)
            ),
            alignment: .center
        ))
    }
}

struct LatinShiftKeyButton: View {
    let isOn: Bool
    let isLocked: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void

    @Environment(\.keyboardAccentColor) private var accentColor
    private let keyLabelColor = KeyboardThemePalette.keyLabel
    private let shiftSymbolHorizontalOffset: CGFloat = 1
    private let shiftSymbolVerticalOffset: CGFloat = 3

    private var shiftSymbolName: String {
        "shift.fill"
    }

    private var shiftBackgroundColor: Color {
        if isLocked {
            return accentColor
        }

        if isOn {
            return Color(red: 0.38, green: 0.52, blue: 0.88)
        }

        return KeyboardThemePalette.keyBackground
    }

    private var shiftForegroundColor: Color {
        (isOn || isLocked) ? Color.white : keyLabelColor
    }

    private var shiftBorderColor: Color {
        if isLocked {
            return KeyboardThemePalette.keyStrokeOnAccent.opacity(0.95)
        }

        if isOn {
            return KeyboardThemePalette.keyStrokeOnAccent
        }

        return KeyboardThemePalette.keyBorder
    }

    // 長押し(ロック)までの時間。指を置いたまま 0.4 秒で locked
    private static let longPressDuration: TimeInterval = 0.4
    @State private var isPressing = false
    @State private var longPressWorkItem: DispatchWorkItem?
    // タッチが取り消されると SwiftUI は onEnded を呼ばない(着信、システムの操作など)。GestureState は取り消しでも
    // 元に戻るので、false に戻ったら押している印とロックの予約を捨てる。以前は取り消しの後、印が残って次のタップに
    // 反応せず、予約も残って指を離しているのにロックになった(3837)
    @GestureState private var isTouchActive = false

    var body: some View {
        // 指を置いた瞬間に切り替える(3507)。以前は Button(指を離したときに action)で、押してから色と矢印が
        // 変わるまでに「指を離すまでの時間」が丸ごと乗り、アニメーションが遅いように見えていた(ユーザ報告)。
        // 長押しのロックは自前のタイマー(0.4 秒。LongPressGesture と同じ長さ)。タップで on にした後に
        // そのまま押し続けると locked になり、ダブルタップ(0.28 秒以内の 2 度目)の locked も変わらない
        VStack(spacing: 2) {
            Image(systemName: shiftSymbolName)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(shiftForegroundColor)
                .offset(x: shiftSymbolHorizontalOffset, y: shiftSymbolVerticalOffset)

            Capsule()
                .fill(shiftForegroundColor.opacity(isLocked ? 0.95 : 0))
                .frame(width: 16, height: 2)
        }
        .hiddenDuringSpaceTrackpad()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(shiftBackgroundColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    shiftBorderColor,
                    lineWidth: isLocked ? 1.4 : 1
                )
        )
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isTouchActive) { _, active, _ in
                    active = true
                }
                .onChanged { _ in
                    guard !isPressing else {
                        return
                    }
                    isPressing = true
                    onTap()
                    let workItem = DispatchWorkItem {
                        onLongPress()
                    }
                    longPressWorkItem = workItem
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.longPressDuration, execute: workItem)
                }
                .onEnded { _ in
                    isPressing = false
                    longPressWorkItem?.cancel()
                    longPressWorkItem = nil
                }
        )
        .onChange(of: isTouchActive) { _, active in
            guard !active else {
                return
            }
            // 普通に離したときは onEnded が同じ片づけを済ませている。取り消しのときだけここが効く
            DispatchQueue.main.async {
                guard !isTouchActive else {
                    return
                }
                isPressing = false
                longPressWorkItem?.cancel()
                longPressWorkItem = nil
            }
        }
        .onDisappear {
            isPressing = false
            longPressWorkItem?.cancel()
            longPressWorkItem = nil
        }
        .accessibilityLabel(isLocked ? "シフト ロック中" : "シフト")
        .accessibilityAddTraits(.isButton)
    }
}

// 触れた瞬間のキー(削除キー)を、枠の外側のどこまで同じキーとして拾うか(3923)。
// SwiftUI は枠の少し外の接触もいちばん近いキーへ届けるので、生タッチ側も同じ範囲を拾わないと、縁の外の打鍵だけ遅い経路になる
enum RawTouchDownReach {
    // 隣にキーがある側。キーどうしの隙間(4pt 以上)の半分まで。それより先は隣のキーのほうが近い
    static let neighborSide: CGFloat = 2
    // 面の端までの残りがこの幅以下なら、端まで拾う(右端の削除キーの外側の余白)
    static let edgeSnapLimit: CGFloat = 16
    // 上が候補欄で、そこに押せるものが無いときに上へ拾う幅の上限。3923 では 22 だった(実機ログで枠の上 20pt までが
    // 削除キーへ届いていた)が、その 20pt は生タッチの位置が 17pt 上にずれていた分を含む(3945 で座標を直した)。
    // 実際の指は枠の上 3pt まで。ずれを除いた同じ届き方(22 - 17)にする
    static let freeHeaderTopReachLimit: CGFloat = 5

    static func outsets(frame: CGRect, topReach: CGFloat, surfaceWidth: CGFloat) -> UIEdgeInsets {
        let rightGap = surfaceWidth - frame.maxX
        return UIEdgeInsets(
            top: max(topReach, 0),
            left: frame.minX > 0 && frame.minX <= edgeSnapLimit ? frame.minX : neighborSide,
            bottom: neighborSide,
            right: rightGap > 0 && rightGap <= edgeSnapLimit ? rightGap : neighborSide
        )
    }
}

// 削除キーの判断の記録(3968)。テスターから「削除キーが時々まったく効かなくなる」と報告があり、コードを読んでも
// 効かなくなり続ける経路が見つからなかったので、どの経路で受け、何を理由に捨てたかを残す。TestFlight から入れた版
// (アプリが共有設定 deleteKeyTraceEnabled に書く)とデバッグ版だけで動く。App Store 版は何も書かない
// (ガイドライン 4.4.2。appendKeyboardDiagnosticsLog のコメント参照)。打った文字・入力欄の中身は入れない。
// 時刻・経路の名前・判断・真偽・小さな数だけ。メインスレッドだけで使う
// 4012: TestFlight の版かどうかはレシートの名前(sandboxReceipt)で見ているが、App Store の審査の環境も同じ名前になる。
// 審査や App Store 版で動かないよう、デバッグ版と出荷前診断を入れた版(ECRITU_PRERELEASE_DIAGNOSTICS=1。TestFlight 配布用)だけに
// コンパイルする。提出用(=0)では isEnabled が常に false で、記録も共有設定への書き込みも起きない
enum DeleteKeyTrace {
    static let capacity = 120
    // 共有設定へ書く間隔の下限(秒)。打鍵ごとに書かない
    static let persistInterval: TimeInterval = 2
    #if DEBUG || ECRITU_PRERELEASE_DIAGNOSTICS
    static var isEnabled = false
    #else
    static var isEnabled: Bool {
        get { false }
        set {}
    }
    #endif
    // 新しい行ほど後ろ。capacity を超えたら古い行から捨てる
    private(set) static var lines: [String] = []
    // 共有設定へ書く処理(KeyboardViewController が設定する)
    static var onPersist: (([String]) -> Void)?
    private static var lastPersistAt: TimeInterval = -.infinity
    private static var hasUnpersistedLines = false
    private static var isTrailingPersistScheduled = false

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    // 共有設定に残っている行で置き換える(表示のたび。アプリの[消す]で消した後に古い行を書き戻さないため)
    static func replaceLines(with stored: [String]) {
        lines = Array(stored.suffix(capacity))
        hasUnpersistedLines = false
    }

    static func record(_ event: @autoclosure () -> String, now: Date = Date()) {
        guard isEnabled else {
            return
        }
        lines.append(timestampFormatter.string(from: now) + " " + event())
        if lines.count > capacity {
            lines.removeFirst(lines.count - capacity)
        }
        hasUnpersistedLines = true
        let nowSeconds = now.timeIntervalSinceReferenceDate
        // 時計が戻ったとき(nowSeconds < lastPersistAt)も書く。待つと戻った分だけ書かれなくなる
        if nowSeconds - lastPersistAt >= persistInterval || nowSeconds < lastPersistAt {
            persist(at: nowSeconds)
            return
        }
        // 間隔の内側で記録した行は、間隔が明けたら 1 回まとめて書く(続けて記録が来なくても残す)
        guard !isTrailingPersistScheduled else {
            return
        }
        isTrailingPersistScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + persistInterval) {
            isTrailingPersistScheduled = false
            persistNow()
        }
    }

    static func persistNow() {
        guard hasUnpersistedLines else {
            return
        }
        persist(at: Date().timeIntervalSinceReferenceDate)
    }

    private static func persist(at nowSeconds: TimeInterval) {
        lastPersistAt = nowSeconds
        hasUnpersistedLines = false
        onPersist?(lines)
    }

    // テスト用: 状態を初めに戻す
    static func resetForTesting() {
        isEnabled = false
        lines = []
        onPersist = nil
        lastPersistAt = -.infinity
        hasUnpersistedLines = false
    }
}

// 画面の処理(メインスレッド)の詰まりの記録(3988)。テスターから「急に重くなると削除が効かなくなり、軽くなると直る」と
// 報告があり、重くなった時刻を削除キーの判断と突き合わせたい。裏のキューから 0.1 秒ごとにメインへ合図を送り、届くまでに
// stallThreshold 以上かかったら、遅れとそのときの footprint を削除キーの記録(DeleteKeyTrace)に 1 行足す。
// 合図は 1 つずつしか送らないので、長く詰まっても 1 行(遅れはその長さ)。削除キーの記録が動く版(TestFlight・デバッグ)
// だけで、キーボードの表示中だけ動く。打った文字は扱わない
enum MainThreadStallMonitor {
    static let probeInterval: TimeInterval = 0.1
    static let stallThreshold: TimeInterval = 0.25
    private static let probeQueue = DispatchQueue(label: "ecritu.mainThreadStallProbe", qos: .utility)
    // メインだけで触る
    private static var timer: DispatchSourceTimer?
    // probeQueue だけで触る
    private static var isProbeInFlight = false

    static var isRunning: Bool {
        timer != nil
    }

    // メインから呼ぶ。動いていれば何もしない
    static func start() {
        guard DeleteKeyTrace.isEnabled, timer == nil else {
            return
        }
        let source = DispatchSource.makeTimerSource(queue: probeQueue)
        source.schedule(deadline: .now() + probeInterval, repeating: probeInterval, leeway: .milliseconds(20))
        source.setEventHandler {
            sendProbe()
        }
        source.resume()
        timer = source
    }

    // メインから呼ぶ
    static func stop() {
        timer?.cancel()
        timer = nil
    }

    // 記録の 1 行(テストで形を固定する)
    static func stallLine(delayMs: Int, footprintMB: Double?) -> String {
        "重い 画面の処理が \(delayMs)ms 止まった fp=" + (footprintMB.map { String(format: "%.1fMB", $0) } ?? "?")
    }

    private static func sendProbe() {
        guard !isProbeInFlight else {
            return
        }
        isProbeInFlight = true
        let postedAt = CFAbsoluteTimeGetCurrent()
        DispatchQueue.main.async {
            let delay = CFAbsoluteTimeGetCurrent() - postedAt
            probeQueue.async {
                isProbeInFlight = false
            }
            guard delay >= stallThreshold, DeleteKeyTrace.isEnabled else {
                return
            }
            DeleteKeyTrace.record(stallLine(
                delayMs: Int((delay * 1000).rounded()),
                footprintMB: MemoryForensics.currentPhysFootprintMB()
            ))
        }
    }
}

// 生タッチ駆動の対象キーだけ、枠の登録(onGeometryChange)と合図の購読を付ける(3525)。keyID が nil なら何も足さない
private struct RawTouchDownKeyModifier: ViewModifier {
    let keyID: String?
    // 枠の上へ拾う幅(3923)。上が候補欄で、そこに押せるものが無いときは広い
    var topReach: CGFloat = RawTouchDownReach.neighborSide
    let handler: (RawTouchLongPress.Event) -> Void
    @State private var frameInGlobal: CGRect = .zero
    // 最初に登録したときに見えていた個体(3993)。以後の登録・外す・合図の受け取りはこの個体の分だけ。外側の nil は未登録
    @State private var owner: ObjectIdentifier?? = nil
    // 今登録している名前と枠(3996)。名前(面・配列で変わる)が変わっても同じビューが使い回されると、前の名前の枠が残った
    @State private var registered: (keyID: String, frame: CGRect)?

    private func unregisterRegistered() {
        guard let registered else {
            return
        }
        RawTouchLongPress.unregister(keyID: registered.keyID, frame: registered.frame, owner: owner)
        self.registered = nil
    }

    private func register(keyID: String, frame: CGRect) {
        if let registered, registered.keyID != keyID || registered.frame != frame {
            unregisterRegistered()
        }
        // 枠はウインドウの座標。面の端までの残りは、面のウインドウの中の位置から求める(3945。面がウインドウの左端に
        // 無い配置でも狂わない)
        let surfaceFrame = RawTouchLongPress.surfaceView.map { $0.convert($0.bounds, to: nil) } ?? .zero
        let owner = self.owner ?? RawTouchLongPress.activeOwner
        if self.owner == nil {
            self.owner = .some(owner)
        }
        RawTouchLongPress.register(
            keyID: keyID,
            frame: frame,
            firesOnTouchDown: true,
            outsets: RawTouchDownReach.outsets(
                frame: frame.offsetBy(dx: -surfaceFrame.minX, dy: 0),
                topReach: topReach,
                surfaceWidth: surfaceFrame.width
            ),
            owner: .some(owner)
        )
        registered = (keyID, frame)
    }

    func body(content: Content) -> some View {
        if let keyID {
            content
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { newValue in
                    frameInGlobal = newValue
                    register(keyID: keyID, frame: newValue)
                }
                // 枠は同じでも、候補が出る・消えるで上へ拾う幅が変わる
                .onChange(of: topReach) { _, _ in
                    register(keyID: keyID, frame: frameInGlobal)
                }
                // 名前だけが変わった(枠は同じ)ときも付け替える(3996)
                .onChange(of: keyID) { _, newKeyID in
                    if !frameInGlobal.isEmpty {
                        register(keyID: newKeyID, frame: frameInGlobal)
                    }
                }
                .onReceive(RawTouchLongPress.events) { event in
                    // 隠れた個体の同じ名前のキーは受け取らない(3993)
                    if event.keyID == keyID, owner.map({ $0 == event.owner }) ?? true {
                        handler(event)
                    }
                }
                // ウインドウから外れて戻ったキーは onDisappear で枠を外したまま、枠の値が同じなので onGeometryChange が来ず、
                // 登録が無いままだった(生タッチが拾えず SwiftUI 経由になる)。現れたら覚えている枠で登録し直す(3993、シミュレーターで確認)
                .onAppear {
                    if !frameInGlobal.isEmpty {
                        register(keyID: keyID, frame: frameInGlobal)
                    }
                }
                .onDisappear {
                    unregisterRegistered()
                }
        } else {
            content
        }
    }
}

struct ActionKeyButton: View {
    let title: String
    var systemImageName: String? = nil
    var accessibilityLabel: String? = nil
    var fontSize: CGFloat = 16
    // 字の書体を差し替えるとき(iPad の左端で 熙 を明朝で出す)。nil なら丸ゴシックの fontSize
    var titleFontOverride: Font? = nil
    var titleOpacity: Double = 1
    var fixedWidth: CGFloat? = nil
    var isEnabled: Bool = true
    var onLongPress: (() -> Void)? = nil
    var onDoubleTap: (() -> Void)? = nil
    var doubleTapThreshold: TimeInterval = 0.28
    var prefersImmediateSingleTapWhenDoubleTapEnabled = false
    var repeatsWhileHolding = false
    var repeatInitialDelay: TimeInterval = 0.5
    var repeatInterval: TimeInterval = 0.1
    // メモリ切迫の可視化(でばぐ表示)等、キー背景を状態色で塗り替えたいときに使う。
    var backgroundColorOverride: Color? = nil
    // キー左下隅の小さな注記(メモリ警告回数 等)。
    var cornerBadgeText: String? = nil
    // 調査用ログ(削除キーの 1 文字め 3524): リピートするキーの 1 回めの実行で、触れてから届くまでと実行の時間を
    // 1 行流すときの見出し(面の名前)。nil なら流さない。DEBUG だけで読む。原因判明後に外す
    var touchProbeLabel: String? = nil
    // 生タッチ駆動(RawTouchLongPress 3525): リピートするキーの 1 回めの実行と連続の予約を、SwiftUI の判定を
    // 待たず面の認識器が見た touch から始める。縦画面の下半分ではシステム操作の門番が touch を約 0.75 秒
    // 握るので、AZERTY の削除キーだけ 1 文字めと連続削除の出だしが遅れていた(実測 3524)。nil なら従来どおり
    var rawTouchKeyID: String? = nil
    // 生タッチで枠の上へ拾う幅(3923。RawTouchDownReach 参照)
    var rawTouchTopReach: CGFloat = RawTouchDownReach.neighborSide
    // 削除キーの判断の記録(DeleteKeyTrace 3968)の行の頭に付ける名前。削除キーだけが渡す。nil なら記録しない
    var traceLabel: String? = nil
    let action: () -> Void
    // 生タッチ側で 1 回めを実行した時刻。遅れて届く SwiftUI のドラッグ判定はこの時刻から 1 秒以内なら同じ接触とみなす
    @State private var lastRawPressAt: CFAbsoluteTime = 0
    // 遅れて届いた SwiftUI のドラッグ判定を、生タッチ側が実行済みの接触として捨てるかどうか(3794)。接触ごとに 1 回だけ決める
    // (0 = 未決定、1 = 生タッチが実行済みなので捨てる、2 = 生タッチが実行していない接触なのでここで実行する)。
    // 以前は「生タッチの実行から 1 秒以内に届いたら同じ接触」としていたので、生タッチ側が拾えなかった次のタップ
    // (実機ログ: 連打の約 3 割が生タッチでなく SwiftUI 経由)を、直前のタップと同じ接触とみなして捨て、空振りになっていた
    // (ユーザ報告: 削除キーを続けて押すとたまに消えない)。指が触れた時刻どうしを比べて見分ける
    @State private var dragRouteDecision = 0
    private static let sameContactTouchTimeTolerance: TimeInterval = 0.06

    // 遅れて届いた SwiftUI のドラッグ判定が、生タッチ側が実行済みの接触と同じか(3794)。触れた時刻が合えば同じ接触。
    // 合わなくても、面の直近の接触がこのキーで .press を流していて 1 秒以内なら同じ接触とみなす(従来の安全側の扱い。
    // 2 文字消える側へ倒さない)。「直近の接触を生タッチが拾わなかった」と分かるときだけ別の接触として実行する。
    // 時刻が合っても、.press を流した先が別のキーなら同じ接触ではない(3991、テスター報告: かな面で削除キーが全く効かない。
    // 面を切り替えた後も古い面(latin)の削除キーの枠が残り、生タッチはそちらへ流れて誰も実行せず、SwiftUI は時刻が
    // 合うので捨て、ボタン判定は離してから 0.5 秒以内なので見送り、と 3 経路とも実行しなかった)
    static func isSameContactAsRawPress(
        touchBeganAt: TimeInterval,
        rawPressTouchTimestamp: TimeInterval,
        rawPressWasForThisKey: Bool,
        rawHandledLatestTouch: Bool
    ) -> Bool {
        (rawPressWasForThisKey && abs(touchBeganAt - rawPressTouchTimestamp) < sameContactTouchTimeTolerance)
            || rawHandledLatestTouch
    }
    @State private var didTriggerLongPress = false
    @State private var pendingSingleTapWorkItem: DispatchWorkItem?
    @State private var lastImmediateSingleTapAt: Date?
    @State private var repeatStartWorkItem: DispatchWorkItem?
    @State private var repeatTimer: Timer?
    // リピートするキー(⌫ 等)の 1 打鍵 1 回の保証(3291)。ドラッグ判定が触れた瞬間に 1 回実行した時刻と、
    // 指を離した(onEnded)時刻。ボタン判定はこの時刻から一定時間内なら実行しない。以前は「実行済み」の
    // 印 1 つで弾いていたため、連打で前の打鍵のボタン判定が次の打鍵の後に遅れて届くと、次の打鍵の印を
    // 倒してしまい、次の打鍵で 2 回消えた
    @State private var repeatDragBeganAt: CFAbsoluteTime = 0
    @State private var repeatDragEndedAt: CFAbsoluteTime = 0
    // 1 打鍵ぶんの実行(ドラッグ判定の触れた瞬間/ボタン判定)を最後に行なった時刻(3344)。タッチの配送が遅れると
    // (Facebook の投稿欄で触れてから 157ms)、ボタン判定がドラッグ判定より先に届き、どちらも実行して 2 文字消えた
    // (実機ログ: 削除が 20ms 間隔で 2 回)。どちらの順で届いても、間隔が人の連打より短ければ 2 回目を捨てる
    @State private var repeatSingleActionAt: CFAbsoluteTime = 0
    private static let repeatDuplicateActionWindow: CFTimeInterval = 0.08
    // タッチが取り消されると SwiftUI は onEnded を呼ばない。GestureState は取り消しでも元に戻るので、
    // これが false に戻ったらリピートの予約を必ず捨てる(3291)
    @GestureState private var isRepeatTouchActive = false
    private static let repeatTapSuppressionWindow: CFTimeInterval = 1.0

    // リピートするキーのボタン判定を弾くか(3291)。触れてから 1 秒以内、リピート中、離してから 0.5 秒以内の
    // どれかなら、そのタッチはドラッグ判定が実行済み。どれでもない(VoiceOver 等でドラッグが来ない)ときだけ実行する
    static func shouldSuppressRepeatKeyButtonAction(
        now: CFAbsoluteTime,
        dragBeganAt: CFAbsoluteTime,
        dragEndedAt: CFAbsoluteTime,
        isRepeatPending: Bool
    ) -> Bool {
        now - dragBeganAt < repeatTapSuppressionWindow
            || isRepeatPending
            || now - dragEndedAt < 0.5
    }
    private let keyLabelColor = KeyboardThemePalette.keyLabel

    var body: some View {
        Button(action: {
            if repeatsWhileHolding {
                handleRepeatKeyButtonAction()
                return
            }
            if didTriggerLongPress {
                didTriggerLongPress = false
                return
            }

            handleTapAction()
        }) {
            Group {
                if let systemImageName {
                    Image(systemName: systemImageName)
                        .font(.system(size: fontSize, weight: .semibold))
                } else {
                    Text(title)
                        .font(titleFontOverride ?? .system(size: fontSize, weight: .semibold, design: .rounded))
                        .opacity(titleOpacity)
                }
            }
            .foregroundStyle(isEnabled ? keyLabelColor : KeyboardThemePalette.keyLabelSecondary)
            .hiddenDuringSpaceTrackpad()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(backgroundColorOverride
                        ?? (isEnabled ? KeyboardThemePalette.keyBackground : KeyboardThemePalette.keyBackgroundDisabled))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(KeyboardThemePalette.keyBorder, lineWidth: 1)
            )
            .overlay(alignment: .bottomLeading) {
                if let cornerBadgeText {
                    // 2 行になることがある(1 行目=メモリ警告のバースト数、2 行目=footprint 最大値。2921)。
                    // **修飾子を足さないこと**: ここの型はキー群の巨大なタプルに載るのでスタックを食う
                    Text(cornerBadgeText)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(keyLabelColor)
                        .padding(.leading, 4)
                        .padding(.bottom, 2)
                }
            }
        }
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel ?? title)
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4)
                .onEnded { _ in
                    guard isEnabled,
                            !repeatsWhileHolding,
                            let onLongPress else {
                        return
                    }

                    cancelPendingSingleTapAction()
                    lastImmediateSingleTapAt = nil
                    didTriggerLongPress = true
                    onLongPress()
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .updating($isRepeatTouchActive) { _, active, _ in
                    active = true
                }
                .onChanged { value in
                    guard isEnabled,
                            repeatsWhileHolding else {
                        return
                    }
                    // 生タッチ側が先に実行済みの接触(門番に握られて遅れて届いた)。実行も予約もしない。
                    // 同じ接触かどうかは、この判定の最初の通知の時刻(=指が触れた時刻)と、生タッチが .press を流した接触の
                    // 触れた時刻を比べて決める(状態のコメント参照。3794)
                    if rawTouchKeyID != nil {
                        if dragRouteDecision == 0 {
                            let touchBeganAt = value.time.timeIntervalSinceReferenceDate
                            let rawHandledLatest = RawTouchLongPress.lastBeganPressedKeyID == rawTouchKeyID
                                && CFAbsoluteTimeGetCurrent() - lastRawPressAt < Self.repeatTapSuppressionWindow
                            let rawPressKeyID = RawTouchLongPress.lastPressTouchKeyID
                            let sameContact = Self.isSameContactAsRawPress(
                                touchBeganAt: touchBeganAt,
                                rawPressTouchTimestamp: RawTouchLongPress.lastPressTouchTimestamp,
                                rawPressWasForThisKey: rawPressKeyID == rawTouchKeyID,
                                rawHandledLatestTouch: rawHandledLatest
                            )
                            dragRouteDecision = sameContact ? 1 : 2
                            trace(sameContact ? "SwiftUI 同じ接触→見送り"
                                : "SwiftUI 別の接触" + (rawPressKeyID != rawTouchKeyID ? " 生タッチの先=\(rawPressKeyID ?? "なし")" : ""))
                        }
                        if dragRouteDecision == 1 {
                            return
                        }
                    }

                    beginRepeatingActionIfNeeded(touchTime: value.time, route: "SwiftUI")
                }
                .onEnded { _ in
                    if repeatsWhileHolding {
                        trace("SwiftUI 離した")
                    }
                    dragRouteDecision = 0
                    repeatDragEndedAt = CFAbsoluteTimeGetCurrent()
                    cancelRepeatingActionStart()
                    stopRepeatingAction()
                }
        )
        .modifier(RawTouchDownKeyModifier(
            keyID: repeatsWhileHolding ? rawTouchKeyID : nil,
            topReach: rawTouchTopReach,
            handler: handleRawTouch
        ))
        .onChange(of: isRepeatTouchActive) { _, active in
            guard !active, repeatsWhileHolding else {
                return
            }
            trace("SwiftUI 接触終わり")
            dragRouteDecision = 0
            // onEnded と同じ更新で届くことがあるので、次の周回で片づける
            DispatchQueue.main.async {
                cancelRepeatingActionStart()
                stopRepeatingAction()
            }
        }
        .onAppear {
            trace("表示")
        }
        .onDisappear {
            trace("消去")
            cancelPendingSingleTapAction()
            lastImmediateSingleTapAt = nil
            cancelRepeatingActionStart()
            stopRepeatingAction()
        }
        .frame(width: fixedWidth)
    }

    // 削除キーの判断の記録(3968)。traceLabel が無いキーと、記録しない版では文字列を作らない
    private func trace(_ event: @autoclosure () -> String) {
        guard DeleteKeyTrace.isEnabled, let traceLabel else {
            return
        }
        DeleteKeyTrace.record(traceLabel + " " + event())
    }

    private static func milliseconds(_ seconds: CFTimeInterval) -> Int {
        Int((seconds * 1000).rounded())
    }

    private func handleTapAction() {
        guard isEnabled else {
            return
        }

        guard !repeatsWhileHolding,
                let onDoubleTap else {
            action()
            return
        }

        if prefersImmediateSingleTapWhenDoubleTapEnabled {
            let now = Date()
            let safeThreshold = max(0.05, doubleTapThreshold)

            if let lastImmediateSingleTapAt,
                now.timeIntervalSince(lastImmediateSingleTapAt) <= safeThreshold {
                self.lastImmediateSingleTapAt = nil
                onDoubleTap()
                return
            }

            self.lastImmediateSingleTapAt = now
            action()
            return
        }

        if let pendingSingleTapWorkItem {
            pendingSingleTapWorkItem.cancel()
            self.pendingSingleTapWorkItem = nil
            onDoubleTap()
            return
        }

        let safeThreshold = max(0.05, doubleTapThreshold)

        let workItem = DispatchWorkItem {
            pendingSingleTapWorkItem = nil
            action()
        }

        pendingSingleTapWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + safeThreshold, execute: workItem)
    }

    private func cancelPendingSingleTapAction() {
        pendingSingleTapWorkItem?.cancel()
        pendingSingleTapWorkItem = nil
    }

    // 生タッチ側からの合図(3525)。触れた瞬間に 1 回めを実行して連続の予約を始め、離したら止める
    private func handleRawTouch(_ event: RawTouchLongPress.Event) {
        switch event.kind {
        case .press:
            guard isEnabled else {
                trace("生タッチ 押下 無効")
                return
            }
            trace("生タッチ 押下")
            lastRawPressAt = CFAbsoluteTimeGetCurrent()
            beginRepeatingActionIfNeeded(touchTime: nil, route: "生タッチ")
        case .end, .cancel:
            trace(event.kind == .end ? "生タッチ 離した" : "生タッチ 取り消し")
            repeatDragEndedAt = CFAbsoluteTimeGetCurrent()
            cancelRepeatingActionStart()
            stopRepeatingAction()
        case .activate, .move:
            break
        }
    }

    // touchTime は SwiftUI のドラッグ判定が届いたときの指が触れた時刻(配送遅れの計測用)。生タッチ側からは nil
    private func beginRepeatingActionIfNeeded(touchTime: Date?, route: String) {
        guard repeatTimer == nil,
                repeatStartWorkItem == nil else {
            trace("捨てた 予約あり timer=\(repeatTimer == nil ? 0 : 1) work=\(repeatStartWorkItem == nil ? 0 : 1) 経路=\(route)")
            return
        }

        cancelPendingSingleTapAction()
        lastImmediateSingleTapAt = nil
        didTriggerLongPress = true
        let now = CFAbsoluteTimeGetCurrent()
        repeatDragBeganAt = now
        // ボタン判定が先に実行済み(配送の遅れで順序が逆転)なら、このタッチはもう離れているので実行もリピート予約もしない
        if now - repeatSingleActionAt < Self.repeatDuplicateActionWindow {
            let elapsedMs = Self.milliseconds(now - repeatSingleActionAt)
            trace("捨てた 重複窓 \(elapsedMs)ms 経路=\(route)" + (elapsedMs < 0 ? " 時計が戻った" : ""))
            return
        }
        trace("実行 経路=\(route)")
        repeatSingleActionAt = now
        #if DEBUG
        // 調査用ログ(削除キーの 1 文字め 3524): 配送遅れ = 指が触れた時刻(value.time、稼働時間基準)と届いた時刻の差。
        // 生タッチから = 面の認識器が見た直近の touch 開始からの差(門番に握られていなければ配送遅れとほぼ同じ)。
        // 実行 = action() にかかった時間(かな面は未確定文字列の処理が乗る)。原因判明後に外す
        if let touchProbeLabel {
            let uptime = RawTouchLongPress.uptimeNow()
            let deliveryMs = touchTime.map { Int(((uptime - $0.timeIntervalSinceReferenceDate) * 1000).rounded()) } ?? 0
            let rawMs = KeyboardStuckTouchDiagnostics.rawTouchBeganUptime.map { Int(((uptime - $0) * 1000).rounded()) } ?? -1
            let fingerY = KeyboardStuckTouchDiagnostics.rawTouchBeganPoint?.y ?? -1
            let actionStartedAt = CFAbsoluteTimeGetCurrent()
            action()
            let actionMs = Int(((CFAbsoluteTimeGetCurrent() - actionStartedAt) * 1000).rounded())
            KeyboardStuckTouchDiagnostics.onTouchForensics?(
                "削除キー計測 面=\(touchProbeLabel) 経路=\(route) 配送遅れ=\(deliveryMs)ms 生タッチから=\(rawMs)ms 実行=\(actionMs)ms"
                    // 3945 からウインドウの座標(枠と同じ)。3944 までは面の上端からで、縦画面では枠より 17 小さく出ていた
                    + String(format: " 指y=%.0f(ウインドウの上端から)", fingerY)
                    + (route == "SwiftUI"
                        ? String(format: " 生タッチ見送り=%@ 指x=%.0f 枠=%@",
                            RawTouchLongPress.lastBeganSkipReason.isEmpty ? "なし" : RawTouchLongPress.lastBeganSkipReason,
                            KeyboardStuckTouchDiagnostics.rawTouchBeganPoint?.x ?? -1,
                            rawTouchKeyID.flatMap { RawTouchLongPress.registeredFrame(for: $0) }.map { NSCoder.string(for: $0) } ?? "未登録")
                        : "")
            )
            scheduleRepeatingActionStartIfNeeded()
            return
        }
        #endif
        action()
        scheduleRepeatingActionStartIfNeeded()
    }

    // リピートするキーのボタン判定(3291)。ドラッグ判定が直前に実行していれば何もしない。
    // ドラッグ判定が来ない操作(VoiceOver のダブルタップ等)だけここで 1 回実行する
    private func handleRepeatKeyButtonAction() {
        didTriggerLongPress = false
        guard isEnabled else {
            trace("ボタン 無効")
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        let isRepeatPending = repeatTimer != nil || repeatStartWorkItem != nil
        if Self.shouldSuppressRepeatKeyButtonAction(
            now: now,
            dragBeganAt: repeatDragBeganAt,
            dragEndedAt: repeatDragEndedAt,
            isRepeatPending: isRepeatPending
        ) {
            trace("ボタン 見送り 触れてから=\(Self.milliseconds(now - repeatDragBeganAt))ms"
                + " 離してから=\(Self.milliseconds(now - repeatDragEndedAt))ms 予約=\(isRepeatPending ? 1 : 0)")
            return
        }
        if now - repeatSingleActionAt < Self.repeatDuplicateActionWindow {
            let elapsedMs = Self.milliseconds(now - repeatSingleActionAt)
            trace("ボタン 捨てた 重複窓 \(elapsedMs)ms" + (elapsedMs < 0 ? " 時計が戻った" : ""))
            return
        }
        trace("ボタン 実行")
        repeatSingleActionAt = now
        action()
    }

    private func scheduleRepeatingActionStartIfNeeded() {
        guard repeatTimer == nil,
                repeatStartWorkItem == nil else {
            return
        }

        let safeInitialDelay = max(0, repeatInitialDelay)

        let workItem = DispatchWorkItem {
            startRepeatingAction()
            repeatStartWorkItem = nil
        }

        repeatStartWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + safeInitialDelay, execute: workItem)
    }

    private func cancelRepeatingActionStart() {
        repeatStartWorkItem?.cancel()
        repeatStartWorkItem = nil
    }

    private func startRepeatingAction() {
        stopRepeatingAction()

        let safeRepeatInterval = max(0.01, repeatInterval)

        let timer = Timer(timeInterval: safeRepeatInterval, repeats: true) { _ in
            action()
        }

        RunLoop.main.add(timer, forMode: .common)
        repeatTimer = timer
    }

    private func stopRepeatingAction() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }
}

struct SpaceFlickActionKeyButton: View {
    let title: String
    var titleOpacity: Double = 1
    var fixedWidth: CGFloat? = nil
    var isEnabled: Bool = true
    var accessibilityLabelText: String = "空白"
    let onSpace: () -> Void
    let onTab: () -> Void
    // 長押しで onSpace を連続発火(変換中の候補送り。Apple 純正の変換キー長押しと同じ)。
    // 呼び出し側は変換キーとして機能している間だけ true にする(空白入力では連打しない)。
    var repeatsWhileHolding = false
    var repeatInitialDelay: TimeInterval = 0.5
    var repeatInterval: TimeInterval = 0.2
    // 長押しのトラックパッド(c10)。nil なら従来どおり
    var trackpad: SpaceTrackpadCallbacks? = nil

    @Environment(\.keyboardAccentColor) private var accentColor
    @GestureState private var isGestureInProgress = false
    @State private var activeDirection: FlickDirection = .milieu
    @State private var isTouching = false
    @State private var stuckTouchWatchdogWorkItem: DispatchWorkItem?
    @State private var repeatStartWorkItem: DispatchWorkItem?
    @State private var repeatTimer: Timer?
    @State private var didRepeatDuringTouch = false
    @State private var trackpadGesture = SpaceTrackpadGesture()
    @State private var trackpadActivationWorkItem: DispatchWorkItem?

    private let keyLabelColor = KeyboardThemePalette.keyLabel
    private let tabPreviewText = "⇥"

    private var displayText: String {
        activeDirection == .haut ? tabPreviewText : title
    }

    // トラックパッドの接触中は強調色を出さない
    private var showsTouchHighlight: Bool {
        isTouching && trackpadGesture.phase != .active
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isEnabled
                        ? (showsTouchHighlight ? accentColor.opacity(0.85) : KeyboardThemePalette.keyBackground)
                        : KeyboardThemePalette.keyBackgroundDisabled
                )

            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(KeyboardThemePalette.keyBorder, lineWidth: 1)

            Text(title)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(isEnabled ? keyLabelColor : KeyboardThemePalette.keyLabelSecondary)
                .opacity(activeDirection == .haut ? 0 : titleOpacity)
                .hiddenDuringSpaceTrackpad()

            if showsTouchHighlight {
                Text(displayText)
                    .font(
                        .system(
                            size: activeDirection == .haut ? 22 : 16,
                            weight: activeDirection == .haut ? .bold : .semibold,
                            design: .rounded
                        )
                    )
                    .foregroundStyle(.white)
                    .opacity(titleOpacity)
            }

            if isTouching && activeDirection == .haut {
                Text(tabPreviewText)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(accentColor.opacity(0.95)))
                    .overlay(
                        Capsule()
                            .stroke(KeyboardThemePalette.keyStrokeOnAccent, lineWidth: 1)
                    )
                    .keyboardSoftShadow(Capsule(), color: Color.black.opacity(0.16), radius: 1.5, y: 1)
                    .offset(y: -44)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isGestureInProgress) { _, state, _ in
                    state = true
                }
                .onChanged { value in
                    guard isEnabled else { return }

                    if !isTouching {
                        scheduleStuckTouchWatchdog()
                        trackpadGesture.begin(at: CACurrentMediaTime())
                        if repeatsWhileHolding {
                            scheduleRepeatStart()
                        } else {
                            scheduleTrackpadActivation()
                        }
                    }
                    isTouching = true
                    let steps = trackpadGesture.move(to: value.translation)
                    if trackpadGesture.phase == .active {
                        activeDirection = .milieu
                        if !steps.isZero {
                            trackpad?.onMove(steps)
                        }
                        return
                    }
                    if trackpadGesture.phase == .flick {
                        cancelTrackpadActivation()
                    }
                    activeDirection = trackpadGesture.feedbackDirection
                    // 上フリック(タブ)に転じたら候補送りは止める
                    if activeDirection == .haut {
                        cancelRepeatStart()
                        stopRepeating()
                    }
                }
                .onEnded { _ in
                    let repeated = didRepeatDuringTouch
                    let wasTrackpad = trackpadGesture.phase == .active
                    let release = trackpadGesture.end()
                    if wasTrackpad {
                        trackpad?.onEnd()
                    }
                    defer {
                        finalizeTouchInteractionState()
                    }

                    guard isEnabled else { return }

                    switch release {
                    case .tab:
                        onTab()
                    case .space:
                        if !repeated {
                            onSpace()
                        }
                    case .nothing:
                        break
                    }
                }
        )
        .onChange(of: isGestureInProgress) { _, inProgress in
            if !inProgress {
                finalizeTouchInteractionState()
            }
        }
        .onDisappear {
            finalizeTouchInteractionState()
        }
        .zIndex(isTouching ? KeyboardLayerZIndex.touchingKey : 0)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityHint(trackpad == nil ? "上フリックでタブ" : "上フリックでタブ、長押しでカーソル移動")
        .frame(width: fixedWidth)
    }

    // 押して 0.4 秒たったときに、まだフリックでなく・発動できればトラックパッドにする
    private func scheduleTrackpadActivation() {
        cancelTrackpadActivation()
        guard trackpad != nil else {
            return
        }
        let work = DispatchWorkItem {
            trackpadActivationWorkItem = nil
            guard isTouching, let trackpad else {
                return
            }
            if trackpadGesture.activateIfDue(at: CACurrentMediaTime(), isAvailable: trackpad.isAvailable()) {
                activeDirection = .milieu
                trackpad.onBegin()
            }
        }
        trackpadActivationWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + SpaceTrackpad.activationDelay, execute: work)
    }

    private func cancelTrackpadActivation() {
        trackpadActivationWorkItem?.cancel()
        trackpadActivationWorkItem = nil
    }

    private func scheduleStuckTouchWatchdog() {
        // FlickKeyView と同じく、.onEnded / @GestureState reset がメインスレッド
        // 過負荷で取りこぼされ isTouching が残るケースのフェイルセーフ。
        // 1.2 秒後に「指は離れているのに isTouching=true」なら強制解除する。
        stuckTouchWatchdogWorkItem?.cancel()

        let workItem = DispatchWorkItem {
            if isTouching && !isGestureInProgress {
                KeyboardStuckTouchDiagnostics.onForceClear?("SpaceFlickActionKeyButton key=空白")
                finalizeTouchInteractionState()
            }
        }
        stuckTouchWatchdogWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }

    // 長押し候補送り: 初期遅延後に1回送り、以後 repeatInterval ごとに送る。指を離すか
    // 上フリックに転じるまで続く。発火した場合、離した時の onSpace は抑止する(二重送り防止)。
    private func scheduleRepeatStart() {
        cancelRepeatStart()
        didRepeatDuringTouch = false
        let work = DispatchWorkItem {
            guard isTouching, activeDirection == .milieu else { return }
            didRepeatDuringTouch = true
            onSpace()
            let timer = Timer(timeInterval: repeatInterval, repeats: true) { _ in
                guard isTouching, activeDirection == .milieu else { return }
                onSpace()
            }
            repeatTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        repeatStartWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + repeatInitialDelay, execute: work)
    }

    private func cancelRepeatStart() {
        repeatStartWorkItem?.cancel()
        repeatStartWorkItem = nil
    }

    private func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    private func cancelStuckTouchWatchdog() {
        stuckTouchWatchdogWorkItem?.cancel()
        stuckTouchWatchdogWorkItem = nil
    }

    private func finalizeTouchInteractionState() {
        cancelStuckTouchWatchdog()
        cancelRepeatStart()
        stopRepeating()
        cancelTrackpadActivation()
        // 離す・取り消し・消える・見張りのどれで来ても、トラックパッドの表示を必ず解く
        if trackpadGesture.phase == .active {
            trackpad?.onEnd()
        }
        if trackpadGesture.phase != .idle {
            _ = trackpadGesture.end()
        }
        didRepeatDuringTouch = false
        activeDirection = .milieu
        if isTouching {
            isTouching = false
        }
    }
}

// 空白キーのトラックパッドの配線(c10)。可否は発動判定の時点で聞く。動かす量は文字数(左が負)と行数(上が負。3916)
struct SpaceTrackpadCallbacks {
    let isAvailable: () -> Bool
    let onBegin: () -> Void
    let onMove: (SpaceTrackpadStep) -> Void
    let onEnd: () -> Void
}

struct SymbolKeyButton: View {
    let symbol: String
    let font: Font
    let longPressLabel: String?
    let longPressLabelKind: SymbolInspectBubbleKind
    let action: () -> Void

    init(
        symbol: String,
        font: Font = .system(size: 24, weight: .semibold, design: .rounded),
        longPressLabel: String? = nil,
        longPressLabelKind: SymbolInspectBubbleKind = .standard,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.font = font
        self.longPressLabel = longPressLabel
        self.longPressLabelKind = longPressLabelKind
        self.action = action
    }

    var body: some View {
        Group {
            if let longPressLabel {
                Button(action: action) { symbolLabel }
                    .buttonStyle(SymbolInspectButtonStyle(label: longPressLabel, kind: longPressLabelKind))
            } else {
                Button(action: action) { symbolLabel }
                    .buttonStyle(EmojiTapFeedbackButtonStyle())
            }
        }
        .accessibilityLabel(accessibilityText)
    }

    private var symbolLabel: some View {
        Text(symbol)
            .font(font)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
    }

    private var accessibilityText: String {
        guard let longPressLabel else {
            return symbol
        }
        return "\(symbol) \(longPressLabel)"
    }
}

// 通貨記号/国旗用: 押している間だけ通貨コード・ティッカー・国名を吹き出し表示する。
// ScrollView 内でも確実に発火するよう、ジェスチャーではなく isPressed で駆動する。
// 吹き出しの色種別。通貨記号/ティッカー(黒)、非ISO国旗(青)、補助単位 cent/Pfennig(緑)。
enum SymbolInspectBubbleKind {
    case standard
    case alternate
    case subunit

    var bubbleColor: Color {
        switch self {
        case .standard: return Color.black.opacity(0.82)
        case .alternate: return Color(red: 0.12, green: 0.30, blue: 0.62).opacity(0.94)
        case .subunit: return Color(red: 0.10, green: 0.45, blue: 0.38).opacity(0.94)
        }
    }
}

private struct SymbolInspectButtonStyle: ButtonStyle {
    let label: String
    var kind: SymbolInspectBubbleKind = .standard

    func makeBody(configuration: Configuration) -> some View {
        SymbolInspectPressedBody(configuration: configuration, label: label, kind: kind)
    }
}

// 吹き出しは押してから少し待って出す(3973。記号モードの全部の字に説明が付いたので、タップのたびに出ると煩い)
private struct SymbolInspectPressedBody: View {
    let configuration: ButtonStyleConfiguration
    let label: String
    let kind: SymbolInspectBubbleKind
    @State private var showsBubble = false

    static let bubbleDelayNanoseconds: UInt64 = 350_000_000

    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.84 : 1)
            .background(
                Circle()
                    .fill(configuration.isPressed ? KeyboardThemePalette.pressFeedbackCircle : Color.clear)
                    .frame(width: 24, height: 24)
            )
            // 吹き出しはキーの上には描かず、位置と文を親(symbolInspectBubbleHost)へ渡して、そこで全部のキーより手前に描く。
            // キーの overlay に描くと、格子で後に並ぶキーや下の行の格子が吹き出しの上に重なった(3978、ユーザ報告)
            .anchorPreference(key: SymbolInspectBubbleRequestKey.self, value: .bounds) { anchor in
                configuration.isPressed && showsBubble
                    ? SymbolInspectBubbleRequest(text: label, backgroundColor: kind.bubbleColor, keyBounds: anchor)
                    : nil
            }
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            .task(id: configuration.isPressed) {
                guard configuration.isPressed else {
                    showsBubble = false
                    return
                }
                try? await Task.sleep(nanoseconds: Self.bubbleDelayNanoseconds)
                if !Task.isCancelled {
                    showsBubble = true
                }
            }
    }
}

// 記号の説明の吹き出しを出すキーの位置と文(3978)。押しているキーは 1 つなので、最初の 1 件だけを使う
struct SymbolInspectBubbleRequest {
    let text: String
    let backgroundColor: Color
    let keyBounds: Anchor<CGRect>
}

struct SymbolInspectBubbleRequestKey: PreferenceKey {
    static var defaultValue: SymbolInspectBubbleRequest? { nil }

    static func reduce(value: inout SymbolInspectBubbleRequest?, nextValue: () -> SymbolInspectBubbleRequest?) {
        if value == nil {
            value = nextValue()
        }
    }
}

extension View {
    // 記号のキーを並べた面の根に付ける。押しているキーの吹き出しを、面の全部のキーより手前に描く(3978)
    func symbolInspectBubbleHost() -> some View {
        overlayPreferenceValue(SymbolInspectBubbleRequestKey.self) { request in
            GeometryReader { proxy in
                if let request {
                    let keyRect = proxy[request.keyBounds]
                    SymbolInspectBubbleOverlay(text: request.text, backgroundColor: request.backgroundColor)
                        .frame(width: keyRect.width, height: keyRect.height)
                        .position(x: keyRect.midX, y: keyRect.midY)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// 丸ゴシックの UIFont と吹き出しの端寄せの計算。このファイルの 3 か所・2 か所で共通(3829)
private enum KeyComponentUIKitSupport {
    static func roundedSystemFont(ofSize size: CGFloat, weight: UIFont.Weight) -> UIFont {
        var font = UIFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = font.fontDescriptor.withDesign(.rounded) {
            font = UIFont(descriptor: descriptor, size: size)
        }
        return font
    }

    // 吹き出し中心を枠内[minX+margin+half, maxX-margin-half]にクランプする(3829)
    static func clampedBubbleCenterX(_ centerX: CGFloat, minX: CGFloat, maxX: CGFloat, margin: CGFloat, half: CGFloat) -> CGFloat {
        min(
            max(centerX, minX + margin + half),
            max(minX + margin + half, maxX - margin - half)
        )
    }
}

// キー上に吹き出しを配置する。なるべく1行で表示し、画面端に当たる場合は内側へずらす。
// 1行で最大幅を超える長い名前(バチカン等)のみ2行に折り返す。
private struct SymbolInspectBubbleOverlay: View {
    @Environment(\.keyboardHorizontalBounds) private var keyboardHorizontalBounds
    let text: String
    var backgroundColor: Color = Color.black.opacity(0.82)

    private let maxBubbleWidth: CGFloat = 320
    private let screenMargin: CGFloat = 6
    private let horizontalPadding: CGFloat = 10
    // キーと吹き出しの間(1 行のときに以前の -36 と同じ位置になる値)
    private let keyGap: CGFloat = 10
    private let verticalPadding: CGFloat = 5

    private var textFont: UIFont {
        KeyComponentUIKitSupport.roundedSystemFont(ofSize: 13, weight: .bold)
    }

    // 1行表示に必要なテキスト幅を UIFont で実測する。改行を含む文(記号の説明は 3 行。3973)は最も長い行の幅
    private var idealTextWidth: CGFloat {
        text.components(separatedBy: "\n")
            .map { ceil(($0 as NSString).size(withAttributes: [.font: textFont]).width) }
            .max() ?? 0
    }

    // 折り返しを含めた吹き出しの高さ
    private func bubbleHeight(textWidth: CGFloat) -> CGFloat {
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: [.font: textFont],
            context: nil
        )
        return ceil(rect.height) + verticalPadding * 2
    }

    private func bubbleOffsetY(keyMinY: CGFloat, keyHeight: CGFloat, bubbleHeight: CGFloat) -> CGFloat {
        let aboveRoom = keyMinY - keyGap
        if bubbleHeight <= aboveRoom {
            return -(bubbleHeight + keyGap)
        }
        if bubbleHeight / 2 <= aboveRoom {
            return screenMargin - keyMinY
        }
        return keyHeight + keyGap
    }

    var body: some View {
        let maxTextWidth = maxBubbleWidth - horizontalPadding * 2
        let textWidth = min(idealTextWidth, maxTextWidth)
        let bubbleWidth = textWidth + horizontalPadding * 2
        let height = bubbleHeight(textWidth: textWidth)

        GeometryReader { proxy in
            let keyFrame = proxy.frame(in: .global)
            // 上に置く。キーボードの上端を越えるとき(最上段の 3 行の説明)はキーの下に置く(3973)。
            // 上に半分以上入るときは下へ回さず、上端にそろえて置く(キーに少し掛かってよい)。フランスの « » の 3 つの説明(11 行)が
            // 下へ回って見切れた(3980、ユーザ報告)
            let offsetY = bubbleOffsetY(keyMinY: keyFrame.minY, keyHeight: proxy.size.height, bubbleHeight: height)
            // キーボード枠(iPad 互換モードでは画面より狭い箱)の内側にクランプ(2786)
            let bounds = keyboardHorizontalBounds
            let half = bubbleWidth / 2
            let keyCenterX = keyFrame.midX
            // 吹き出し中心を枠内[minX+margin+half, maxX-margin-half]にクランプし、はみ出しを内側へずらす。
            let clampedCenterX = KeyComponentUIKitSupport.clampedBubbleCenterX(
                keyCenterX, minX: bounds.minX, maxX: bounds.maxX, margin: screenMargin, half: half
            )
            let dx = clampedCenterX - keyCenterX

            SymbolLongPressBubble(text: text, textWidth: textWidth, backgroundColor: backgroundColor)
                .frame(width: proxy.size.width, alignment: .center)
                .offset(x: dx, y: offsetY)
        }
    }
}

private struct SymbolLongPressBubble: View {
    let text: String
    let textWidth: CGFloat
    var backgroundColor: Color = Color.black.opacity(0.82)

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: textWidth)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(KeyboardThemePalette.keyStrokeOnAccent, lineWidth: 1)
            )
            .keyboardSoftShadow(RoundedRectangle(cornerRadius: 9, style: .continuous), color: Color.black.opacity(0.18), radius: 2, y: 1)
    }
}

struct EmojiTapFeedbackButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.84 : 1)
            .background(
                Circle()
                    .fill(configuration.isPressed ? KeyboardThemePalette.pressFeedbackCircle : Color.clear)
                    .frame(width: 24, height: 24)
            )
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

struct KaomojiKeyButton: View {
    let kaomoji: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(kaomoji)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(KaomojiTapFeedbackButtonStyle())
        .accessibilityLabel(kaomoji)
    }
}

struct KaomojiTapFeedbackButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(configuration.isPressed ? KeyboardThemePalette.pressFeedbackRounded : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        configuration.isPressed ? KeyboardThemePalette.pressFeedbackRoundedBorder : Color.clear,
                        lineWidth: 1
                    )
            )
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

struct EmojiCategoryKeyButton: View {
    let icon: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(icon)
                .font(.system(size: 18))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(
                    CategoryKeyChrome(
                        isSelected: isSelected,
                        fill: isSelected
                            ? KeyboardThemePalette.categoryButtonBackgroundSelected
                            : KeyboardThemePalette.categoryButtonBackground,
                        border: isSelected
                            ? KeyboardThemePalette.keyBorderEmphasis
                            : KeyboardThemePalette.keyBorder
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon)
    }
}

/// 分類ボタン 3 種で共通の角丸の塗りと縁(3829)
private struct CategoryKeyChrome: ViewModifier {
    let isSelected: Bool
    let fill: Color
    let border: Color

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        border,
                        lineWidth: isSelected ? 1.4 : 1
                    )
            )
    }
}

struct SymbolCategoryKeyButton: View {
    let icon: String
    let tintColor: Color
    let isSelected: Bool
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(icon)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(isSelected ? tintColor : tintColor.opacity(0.8))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(
                    CategoryKeyChrome(
                        isSelected: isSelected,
                        fill: isSelected
                            ? tintColor.opacity(0.22)
                            : KeyboardThemePalette.categoryButtonBackground,
                        border: isSelected
                            ? tintColor.opacity(0.75)
                            : KeyboardThemePalette.keyBorder
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct KaomojiCategoryKeyButton: View {
    let icon: String
    let accessibilityLabel: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(icon)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(
                isSelected
                    ? KeyboardThemePalette.keyLabel
                    : KeyboardThemePalette.keyLabelSecondary
            )
            .modifier(
                CategoryKeyChrome(
                    isSelected: isSelected,
                    fill: isSelected
                        ? KeyboardThemePalette.categoryButtonBackgroundSelected
                        : KeyboardThemePalette.categoryButtonBackground,
                    border: isSelected
                        ? KeyboardThemePalette.keyBorderEmphasis
                        : KeyboardThemePalette.keyBorder
                )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

// ============================================================================
// 絵文字の描画を SwiftUI Text から UIKit(UILabel)へ(2668)
// ----------------------------------------------------------------------------
// メモリグラフ(simulator、8/26)で判明: SwiftUI の Text でカラー絵文字を描くと、描画済みの
// 絵文字1個ごとに 48KB の CGImage がシステム側の NSCache(_os_alloc_once_table 配下)に溜まり、
// パネルで眺めた絵文字の数だけ増えて退出でも消えない(601枚=27.3MB を実測。実機の per-process
// 上限 77MB に対し最大の押し上げ源)。UILabel は CoreText で直接レイヤーへ描くのでこの
// キャッシュを通らず、UICollectionView のセル再利用で同時生存を画面分(約40個)に固定する。
// ============================================================================

// 絵文字の描画メモリについて(2669〜2685 の調査結果):
// CoreText はカラー絵文字を描くたびに展開画像をシステムの NSCache に保持する(1個あたり
// 24pt 倍率3 で約54KB。UILabel/CTLineDraw/SwiftUI のどの経路でも同じで、経路では避けられない。
// sbix の emjc は Apple 独自の予測圧縮で自前復号は断念)。ただし実機ではこのキャッシュは
// per-process のメモリ警告時に OS が捨てる(実測 8/26 19:27: fp59.1→27.5、used44→15)ので
// 青天井には積まれない。シミュレータには上限が無いため 121MB まで積み上がるが実機とは別物。
// よって描画倍率を落とす節約(2672〜2679)は撤去し、常に画面倍率で鮮明に描く(ユーザ指定 2685)。
// メモリ面で残す価値があるのは UICollectionView のセル再利用(SwiftUI の LazyVGrid は生成した
// セルを閉じるまで保持していた)。

/// 絵文字パネルのグリッド。セクションの間に区切り線(ヘッダー)を挟む。
// UIKit のスクロールビューにもスクロール縁の効果(Liquid Glass のぼかし)が付く(iOS 26 で追加、実測で
// 描かれ始めたのは 27)。SwiftUI 側の scrollEdgeEffectHidden は UIViewRepresentable の中の
// UIScrollView には伝播しないため、顔文字・絵文字の面(UICollectionView)だけ 3122 の対処が効かなかった
// (ユーザ報告)。UIKit 側は 4 辺それぞれの hidden を立てる
@MainActor
func hideScrollEdgeEffects(_ scrollView: UIScrollView) {
    if #available(iOS 26.0, *) {
        scrollView.topEdgeEffect.isHidden = true
        scrollView.bottomEdgeEffect.isHidden = true
        scrollView.leftEdgeEffect.isHidden = true
        scrollView.rightEdgeEffect.isHidden = true
    }
}

// 面選択のパレット(3124)。長押しでキーの真上に縦に積み、指を滑らせて離すと決まる。
// 欧文のアクセント選択(FlickKeyView の長押し候補)と同じ操作で、項目が語のラベルなので縦に置く。
// FlickKeyView と、面の下段の あい キー(ReturnToKanaPaletteKey)の両方から使う
struct LongPressVerticalCandidatePanel: View {
    let candidates: [String]
    let highlightedIndex: Int
    var cellWidth: CGFloat = 116
    // 横画面は盤の高さが足りず、縦 1 列だと最上段が画面の外へ出る。2 列に折る(ユーザー指定 3171)
    var columnCount: Int = 1

    // 名前だけだと分かりにくいので、面のアイコンを頭に付ける(ユーザ指定 3126/3135)。
    // 絵文字は他より大きく、部首は康熙字典の 熙 を明朝で、書式化は桁区切りの見本を小さく出す
    struct Icon {
        let text: String
        let size: CGFloat
        let usesMincho: Bool

        init(_ text: String, _ size: CGFloat, mincho: Bool = false) {
            self.text = text
            self.size = size
            self.usesMincho = mincho
        }
    }

    static let iconByLabel: [String: Icon] = [
        "記号": Icon("⌘", 15),
        "絵文字": Icon("☺︎", 22),
        "顔文字": Icon("^_^", 13),
        "単漢字": Icon("熙", 16, mincho: true),
        "書式化": Icon("1,000", 11)
    ]
    // 表層からの逆引き。押している間のキーにも同じ大きさで出す(ユーザー指定 3149)
    static let iconByText: [String: Icon] = Dictionary(
        uniqueKeysWithValues: iconByLabel.values.map { ($0.text, $0) }
    )
    static let iconColumnWidth: CGFloat = 38

    static let cellHeight: CGFloat = 33
    static let horizontalPadding: CGFloat = 8
    // キーの左辺からの寄せ。左端のキーでも画面内に収まる(キー自身が枠の内側に置かれているため)
    static let keyLeadingInset: CGFloat = 2
    static let spacing: CGFloat = 3
    static let verticalPadding: CGFloat = 3
    // 盤の下端とキーの上辺の間隔。0 = キーの上辺に接する。盤面の上端で最上段が見切れるため、
    // キーに接するまで下げた(ユーザ指定 3132。段の判定もこの値を基準にしているので自動で追従する)
    static let gap: CGFloat = 0

    // 列数ぶんに折ったときの段数
    static func rowCount(count: Int, columns: Int) -> Int {
        let columns = max(1, columns)
        return (max(0, count) + columns - 1) / columns
    }

    static func panelHeight(count: Int, columns: Int = 1) -> CGFloat {
        let n = CGFloat(rowCount(count: count, columns: columns))
        return n * cellHeight + max(0, n - 1) * spacing + verticalPadding * 2
    }

    // 何段目かは指の位置(キー上辺 y=0 のローカル座標)で決める。盤を overlay に変えてキーの
    // 枠が伸びなくなったので、指が乗っている段がそのまま選ばれる(3129: 1 つ上が選ばれていた)。
    // index 0 は最下段
    // 指が盤に入っていなければ noSelection(どれも選ばれていない。ユーザ指定 3138)
    static let noSelection = -1

    static func index(
        forLocalX x: CGFloat = 0,
        localY y: CGFloat,
        count: Int,
        columns: Int = 1,
        cellWidth: CGFloat = 116
    ) -> Int {
        guard count > 0 else {
            return noSelection
        }
        let columns = max(1, columns)
        let slot = cellHeight + spacing
        let distance = -y - gap
        guard distance >= 0 else {
            return noSelection
        }
        let row = min(rowCount(count: count, columns: columns) - 1, Int(floor(distance / slot)))
        guard columns > 1 else {
            return min(count - 1, row)
        }
        // 盤はキーの左辺 + keyLeadingInset に置いてある。横は指の x から列を決める
        let columnSlot = cellWidth + spacing
        let inPanelX = x - keyLeadingInset - horizontalPadding
        let column = max(0, min(columns - 1, Int(floor(inPanelX / columnSlot))))
        return min(count - 1, row * columns + column)
    }

    // 下の段から順に、列数ぶんずつ折った並び(index 0 = 最下段の左)
    private var rows: [[(index: Int, candidate: String)]] {
        let columns = max(1, columnCount)
        let indexed = Array(candidates.enumerated()).map { (index: $0.offset, candidate: $0.element) }
        return stride(from: 0, to: indexed.count, by: columns)
            .map { Array(indexed[$0..<min($0 + columns, indexed.count)]) }
            .reversed()
    }

    var body: some View {
        VStack(spacing: Self.spacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: Self.spacing) {
                    ForEach(row, id: \.index) { entry in
                        cell(index: entry.index, candidate: entry.candidate)
                    }

                    // 端数の段(5 項目を 2 列に折ると最上段が 1 つ)は左に寄せる
                    if row.count < max(1, columnCount) {
                        Spacer(minLength: 0)
                            .frame(width: cellWidth * CGFloat(max(1, columnCount) - row.count))
                    }
                }
            }
        }
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, Self.verticalPadding)
        .modifier(LongPressPanelFrame(cornerRadius: 10))
    }

    private func cell(index: Int, candidate: String) -> some View {
        let icon = Self.iconByLabel[candidate]
        return AnyView(
                HStack(spacing: 6) {
                    Text(icon?.text ?? "")
                        .font(
                            icon?.usesMincho == true
                                ? .custom("HiraMinProN-W6", size: icon?.size ?? 14)
                                : .system(size: icon?.size ?? 14, weight: .semibold, design: .rounded)
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: Self.iconColumnWidth, alignment: .center)
                    Text(candidate)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                    .foregroundStyle(KeyboardThemePalette.longPressPanelText)
                    .padding(.horizontal, 8)
                    .frame(width: cellWidth, height: Self.cellHeight)
                    .modifier(LongPressPanelCellChrome(isHighlighted: index == highlightedIndex))
        )
    }
}

/// 長押しの盤の外枠(塗り・縁・影、触れない)。キーの盤 2 か所で共通(3829)
struct LongPressPanelFrame: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(KeyboardThemePalette.longPressPanelBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(KeyboardThemePalette.longPressPanelBorder, lineWidth: 1)
            )
            .keyboardSoftShadow(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), color: KeyboardThemePalette.longPressPanelShadow, radius: 4, y: 1)
            .allowsHitTesting(false)
    }
}

/// 長押しの盤の 1 マスの塗りと縁(3829)
struct LongPressPanelCellChrome: ViewModifier {
    let isHighlighted: Bool

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isHighlighted
                            ? KeyboardThemePalette.longPressPanelCellHighlight
                            : KeyboardThemePalette.longPressPanelCellBackground
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(KeyboardThemePalette.keyBorder, lineWidth: 1)
            )
    }
}

// 面の下段の あい(かなへ戻る)キー。タップで戻り、長押しで面選択のパレットを出す(3124)。
// ActionKeyButton に機能を足すと、あのキーは盤面のあちこちで使われていて型が膨らむ(本体の注記参照)ため、
// 見た目だけ合わせた専用のキーにしている
struct ReturnToKanaPaletteKey: View {
    let title: String
    var fontSize: CGFloat = 16
    var fixedWidth: CGFloat? = 56
    let candidates: [String]
    // 横画面では 2 列に折る(ユーザー指定 3171)
    var paletteColumnCount: Int = 1
    let onReturn: () -> Void
    let onSelectCandidate: (String) -> Void

    // タッチの取り消しを知るための印(取り消しでも false に戻る。3837)
    @GestureState private var isTouchActive = false
    @State private var paletteIsActive = false
    @State private var highlightedIndex = 0
    @State private var longPressWorkItem: DispatchWorkItem?

    @State private var touchBeganAt: Date?
    @Environment(\.keyboardAccentColor) private var accentColor

    // 面の切り替えは「選び直し」ではないので待たせない(ユーザ指定 3125)
    // 盤は触れた瞬間に出す(ユーザー指定 3174)。押してから出るまでの待ちが、下端の帯の
    // 配送遅れに上乗せされて遅く感じるため。タップとの区別は離すときの時間で付ける
    private static let longPressDelay: TimeInterval = 0
    // 何も選ばずにこれ以内で離したら「ただのタップ」= かなへ戻る
    private static let paletteTapReleaseMaxMs = 400

    // 盤を出しているあいだは、左下の ⌘ キーと同じように緑にして選んでいる面のアイコンを出す
    // (ユーザー指定 3177)。何も選んでいないときは元のラベルのまま
    private var selectedIcon: LongPressVerticalCandidatePanel.Icon? {
        guard paletteIsActive, candidates.indices.contains(highlightedIndex) else {
            return nil
        }
        return LongPressVerticalCandidatePanel.iconByLabel[candidates[highlightedIndex]]
    }

    var body: some View {
        ZStack {
            Text(selectedIcon?.text ?? title)
                .font(
                    selectedIcon?.usesMincho == true
                        ? .custom("HiraMinProN-W6", size: selectedIcon?.size ?? fontSize)
                        : .system(
                            size: selectedIcon?.size ?? fontSize,
                            weight: paletteIsActive ? .bold : .semibold,
                            design: .rounded
                        )
                )
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 2)
                .foregroundStyle(paletteIsActive ? Color.white : KeyboardThemePalette.keyLabel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            paletteIsActive
                                ? accentColor.opacity(0.85)
                                : KeyboardThemePalette.keyBackground
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(KeyboardThemePalette.keyBorder, lineWidth: 1)
                )

        }
        .overlay(alignment: .topLeading) {
            // キーの左上を基準に置く(測定に頼らない。3128)
            if paletteIsActive {
                LongPressVerticalCandidatePanel(
                    candidates: candidates,
                    highlightedIndex: highlightedIndex,
                    columnCount: paletteColumnCount
                )
                    .offset(
                        x: LongPressVerticalCandidatePanel.keyLeadingInset,
                        y: -(LongPressVerticalCandidatePanel.panelHeight(
                            count: candidates.count,
                            columns: paletteColumnCount
                        ) + LongPressVerticalCandidatePanel.gap)
                    )
                    .zIndex(KeyboardLayerZIndex.floatingOverlay)
            }
        }
        .frame(width: fixedWidth)
        .contentShape(Rectangle())
        .accessibilityLabel(title)
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isTouchActive) { _, active, _ in
                    active = true
                }
                .onChanged { value in
                    if touchBeganAt == nil {
                        touchBeganAt = value.time
                    }
                    if paletteIsActive {
                        highlightedIndex = LongPressVerticalCandidatePanel.index(
                            forLocalX: value.location.x,
                            localY: value.location.y,
                            count: candidates.count,
                            columns: paletteColumnCount
                        )
                        return
                    }
                    guard longPressWorkItem == nil else {
                        return
                    }
                    let work = DispatchWorkItem {
                        paletteIsActive = true
                        highlightedIndex = LongPressVerticalCandidatePanel.noSelection
                    }
                    longPressWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.longPressDelay, execute: work)
                }
                .onEnded { value in
                    longPressWorkItem?.cancel()
                    longPressWorkItem = nil
                    guard paletteIsActive else {
                        touchBeganAt = nil
                        onReturn()
                        return
                    }
                    paletteIsActive = false
                    defer { touchBeganAt = nil }
                    guard candidates.indices.contains(highlightedIndex) else {
                        // 盤を出したまま、どれも選ばずに離した。さっと離したならただのタップ =
                        // かなへ戻る。長く押していたなら何もしない(3138 の指定を保つ)
                        let heldMs = touchBeganAt.map { Int(value.time.timeIntervalSince($0) * 1000) } ?? 0
                        if heldMs <= Self.paletteTapReleaseMaxMs {
                            onReturn()
                        }
                        return
                    }
                    onSelectCandidate(candidates[highlightedIndex])
                }
        )
        // タッチが取り消されると onEnded は呼ばれない。盤の予約と表示、触れた時刻を捨てる(3837。以前は盤が出たまま
        // 残り、次に触れたときの長さの判定も前の時刻から数えていた)。普通に離したときは onEnded が先に済ませているので、
        // 次の周回で片づける(同じ更新の中で先に消すと、選んだ面への切り替えが かなへ戻る になってしまう)
        .onChange(of: isTouchActive) { _, active in
            guard !active else {
                return
            }
            DispatchQueue.main.async {
                guard !isTouchActive else {
                    return
                }
                longPressWorkItem?.cancel()
                longPressWorkItem = nil
                paletteIsActive = false
                touchBeganAt = nil
            }
        }
        .onDisappear {
            longPressWorkItem?.cancel()
            longPressWorkItem = nil
            paletteIsActive = false
        }
    }
}

// 左端のモード切り替え列の上 3 段([123][abc][あい])のキー(3618)。タップで面を切り替え、右フリックで
// 設定 T.4 に割り当てた面を開く。今いる面のキーはタップが効かない(灰色)が、右フリックは効く。
// ActionKeyButton に方向の判定を足すと、あのキーは盤面のあちこちで使われていて型が膨らむ(本体の注記参照)
// ため、ReturnToKanaPaletteKey と同じく見た目だけ合わせた専用のキーにしている
struct ModeSwitchColumnKey: View {
    enum ReleaseOutcome: Equatable {
        case tap
        case rightFlick
        case nothing
    }

    let title: String
    var fontSize: CGFloat = 16
    // タップが効くか(今いる面のキーは押せない)。右フリックはこれに関わらず効く
    var isTapEnabled: Bool = true
    // 右フリックで開く面の字(面選択のパレットのアイコンと同じ字)。右へ動かしている間はキーにこれを出す。
    // フリックガイドがオンでも、ふだんは右上に出さない(3712、ユーザ指定: 3618 で出していたが要らない)
    let rightFlickLabel: String
    // 長押し(0.3 秒)の割り当て。nil なら押し続けたときにタップと同じ切り替えを行なう(指を離す前に)
    var onLongPress: (() -> Void)? = nil
    let onTap: () -> Void
    let onRightFlick: () -> Void

    // 文字キーと同じ距離(FlickKeyView.directionalFlickThreshold の初期値)。方向は FlickGestureResolver で決める
    static let rightFlickThreshold: CGFloat = 18
    // ActionKeyButton の LongPressGesture(0.4 秒)より少し短く(押し続けての切り替えが遅いとの報告。3624)
    static let longPressDelay: TimeInterval = 0.3

    @State private var isTouching = false
    @State private var isRightFlickActive = false
    @State private var didTriggerLongPress = false
    @State private var longPressWorkItem: DispatchWorkItem?
    @State private var touchBeganAt: Date?
    @State private var keySize: CGSize = .zero
    @GestureState private var isGestureInProgress = false
    @Environment(\.keyboardAccentColor) private var accentColor

    // 離したときに何をするか(純関数。テストで見る)。長押しが済んでいれば何もしない。右へ動かしていれば右フリック
    // (面の切り替えなので、左下のキーと同じ短すぎる接触の下限を通す)。ほかの方向へ動かして離したときは、
    // 指がキーの中にあればタップ(Button と同じ)、外なら何もしない
    static func releaseOutcome(
        translation: CGSize,
        location: CGPoint,
        keySize: CGSize,
        heldMs: Int?,
        didTriggerLongPress: Bool,
        isTapEnabled: Bool
    ) -> ReleaseOutcome {
        if didTriggerLongPress {
            return .nothing
        }
        let direction = FlickGestureResolver.resolve(translation: translation, threshold: rightFlickThreshold)
        if direction == .droite {
            if KeyboardRootView.shouldIgnoreModeSwitchForShortTouch(commitDurationMs: heldMs) {
                return .nothing
            }
            return .rightFlick
        }
        guard isTapEnabled else {
            return .nothing
        }
        if direction != .milieu,
            keySize.width > 0,
            !CGRect(origin: .zero, size: keySize).contains(location) {
            return .nothing
        }
        return .tap
    }

    private var rightFlickIcon: LongPressVerticalCandidatePanel.Icon? {
        LongPressVerticalCandidatePanel.iconByText[rightFlickLabel]
    }

    private var labelColor: Color {
        if isRightFlickActive {
            return .white
        }
        return isTapEnabled ? KeyboardThemePalette.keyLabel : KeyboardThemePalette.keyLabelSecondary
    }

    private var backgroundColor: Color {
        if isRightFlickActive {
            return accentColor.opacity(0.85)
        }
        return isTapEnabled ? KeyboardThemePalette.keyBackground : KeyboardThemePalette.keyBackgroundDisabled
    }

    var body: some View {
        Text(isRightFlickActive ? rightFlickLabel : title)
            .font(
                isRightFlickActive && rightFlickIcon?.usesMincho == true
                    ? .custom("HiraMinProN-W6", size: rightFlickIcon?.size ?? fontSize)
                    : .system(
                        size: isRightFlickActive ? (rightFlickIcon?.size ?? fontSize) : fontSize,
                        weight: .semibold,
                        design: .rounded
                    )
            )
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 2)
            .foregroundStyle(labelColor)
            .hiddenDuringSpaceTrackpad()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .spaceTrackpadNeutralFace(normal: backgroundColor, cornerRadius: 10)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(KeyboardThemePalette.keyBorder, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newValue in
                keySize = newValue
            }
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                if isTapEnabled {
                    onTap()
                }
            }
            .gesture(dragGesture)
            .onChange(of: isGestureInProgress) { _, active in
                // タッチが取り消されると onEnded は呼ばれない。GestureState は取り消しでも戻るので、ここで片づける
                guard !active, isTouching else {
                    return
                }
                DispatchQueue.main.async {
                    finalizeTouch()
                }
            }
            .onDisappear {
                finalizeTouch()
            }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isGestureInProgress) { _, state, _ in
                state = true
            }
            .onChanged { value in
                if !isTouching {
                    isTouching = true
                    touchBeganAt = value.time
                    didTriggerLongPress = false
                    isRightFlickActive = false
                    scheduleLongPressIfNeeded(touchTime: value.time)
                }
                guard !didTriggerLongPress else {
                    return
                }
                let direction = FlickGestureResolver.resolve(
                    translation: value.translation,
                    threshold: Self.rightFlickThreshold
                )
                if direction != .milieu {
                    // 動かしたなら長押しではない
                    cancelLongPress()
                }
                isRightFlickActive = direction == .droite
            }
            .onEnded { value in
                cancelLongPress()
                let heldMs = touchBeganAt.map { Int(value.time.timeIntervalSince($0) * 1000) }
                let outcome = Self.releaseOutcome(
                    translation: value.translation,
                    location: value.location,
                    keySize: keySize,
                    heldMs: heldMs,
                    didTriggerLongPress: didTriggerLongPress,
                    isTapEnabled: isTapEnabled
                )
                finalizeTouch()
                switch outcome {
                case .tap:
                    onTap()
                case .rightFlick:
                    onRightFlick()
                case .nothing:
                    break
                }
            }
    }

    // 長押しの待ち時間は指が触れた時刻から数える(FlickKeyView.longPressDelayCompensation と同じ考え。3515)。
    // 下段では触れてから届くまでに配送の遅れがあるので、届いてから数えると遅く見える
    private func scheduleLongPressIfNeeded(touchTime: Date) {
        // 長押しはタップと同じく、今いる面のキー(灰色)では効かせない(ActionKeyButton のときと同じ)。
        // 長押しの割り当てが無いキー([123][あい])は、押し続けたら指を離す前に切り替える(ユーザ指定 3622。
        // 右フリックを足した結果、離すまで何も起きないのが待たされて見えた)
        guard isTapEnabled else {
            return
        }
        let holdAction = onLongPress ?? onTap
        cancelLongPress()
        let workItem = DispatchWorkItem {
            guard isTouching, !isRightFlickActive else {
                return
            }
            didTriggerLongPress = true
            holdAction()
        }
        longPressWorkItem = workItem
        let deliveryDelay = RawTouchLongPress.uptimeNow() - touchTime.timeIntervalSinceReferenceDate
        // 稼働時間基準でない Date が来たら(負や桁違い)補正しない
        let compensation = (deliveryDelay > 0 && deliveryDelay < 5) ? deliveryDelay : 0
        DispatchQueue.main.asyncAfter(
            deadline: .now() + max(0, Self.longPressDelay - compensation),
            execute: workItem
        )
    }

    private func cancelLongPress() {
        longPressWorkItem?.cancel()
        longPressWorkItem = nil
    }

    private func finalizeTouch() {
        cancelLongPress()
        isTouching = false
        isRightFlickActive = false
        didTriggerLongPress = false
        touchBeganAt = nil
    }
}

struct EmojiGridCollectionView: UIViewRepresentable {
    struct Section: Equatable {
        let emojis: [String]
        let showsDividerBefore: Bool
    }

    let sections: [Section]
    let columnCount: Int
    let itemSpacing: CGFloat
    let itemHeight: CGFloat
    let dividerBlockHeight: CGFloat
    /// 国旗カテゴリー: 押下中に国名の吹き出しを出す。
    let longPressLabels: [String: (text: String, kind: SymbolInspectBubbleKind)]
    /// カテゴリー切替の検知(変わったら先頭へスクロール)。
    let categoryKey: Int
    let onTextInput: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumInteritemSpacing = itemSpacing
        layout.minimumLineSpacing = itemSpacing
        layout.sectionInset = .zero
        let view = EmojiGridUICollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.alwaysBounceVertical = true
        view.delaysContentTouches = false
        hideScrollEdgeEffects(view)
        // 国旗の吹き出しが最上段で見切れないようクリップしない(旧 SymbolScrollClipDisabledModifier 相当)
        view.clipsToBounds = false
        // 位置・窓が変わったら、国旗の吹き出し用の生タッチの枠を登録し直す(3699)
        view.onPlacementChange = { [weak coordinator = context.coordinator] in
            coordinator?.updateRawTouchRegistration()
        }
        context.coordinator.collectionView = view
        view.register(EmojiGridCell.self, forCellWithReuseIdentifier: EmojiGridCell.reuseIdentifier)
        view.register(
            EmojiGridDividerView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: EmojiGridDividerView.reuseIdentifier
        )
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        context.coordinator.parent = self
        return view
    }

    func updateUIView(_ uiView: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        let categoryChanged = coordinator.parent.categoryKey != categoryKey
        let sectionsChanged = coordinator.parent.sections != sections
        let columnCountChanged = coordinator.parent.columnCount != columnCount
        coordinator.parent = self
        if columnCountChanged {
            uiView.collectionViewLayout.invalidateLayout()
        }
        if let layout = uiView.collectionViewLayout as? UICollectionViewFlowLayout {
            layout.minimumInteritemSpacing = itemSpacing
            layout.minimumLineSpacing = itemSpacing
        }
        if categoryChanged || sectionsChanged {
            coordinator.hideBubble()
            uiView.reloadData()
            if categoryChanged {
                uiView.setContentOffset(.zero, animated: false)
            }
        }
        coordinator.updateRawTouchRegistration()
    }

    static func dismantleUIView(_ uiView: UICollectionView, coordinator: Coordinator) {
        coordinator.hideBubble()
        coordinator.unregisterRawTouch()
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
        var parent: EmojiGridCollectionView
        private weak var bubble: UIView?
        weak var collectionView: UICollectionView?
        // 国旗の国名の吹き出しは、コレクションビューの強調表示(touchesBegan 待ち)だけでは画面の左端の列で遅れた。
        // 左端はシステム操作の門番がタッチの配送を握る(下段と同じ。project_bottom_row_touch_gate)。ルートの生タッチ
        // (RawTouchLongPress、25ms で届く)の触れた瞬間の合図でも出す(ユーザ報告 3698)。強調表示の経路はそのまま残す
        static let rawTouchKeyID = "emojiGridFlagLabel"
        private var rawTouchSubscription: AnyCancellable?

        init(parent: EmojiGridCollectionView) {
            self.parent = parent
            super.init()
            rawTouchSubscription = RawTouchLongPress.events.sink { [weak self] event in
                self?.handleRawTouch(event)
            }
        }

        private var registeredFrame: CGRect?

        // 国旗(吹き出しの文字がある)の一覧を表示中だけ、一覧の見えている枠を触れた瞬間の合図の対象にする。
        // レイアウトのたびに登録し直す(同じ値なら辞書の上書きだけ)。面の切り替えで新旧の一覧が同居し、古い方の片づけが
        // 同じ枠の登録を消しても、次のレイアウトで戻る
        func updateRawTouchRegistration() {
            guard !parent.longPressLabels.isEmpty,
                let collectionView, collectionView.window != nil else {
                unregisterRawTouch()
                return
            }
            // 生タッチの位置と同じウインドウの座標で登録する(3945)
            let frame = collectionView.convert(collectionView.bounds, to: nil)
            // 最初に登録したときに見えていた個体の表へ(3993)
            let owner = registeredOwner ?? RawTouchLongPress.activeOwner
            registeredOwner = .some(owner)
            RawTouchLongPress.register(keyID: Self.rawTouchKeyID, frame: frame, firesOnTouchDown: true, owner: .some(owner))
            registeredFrame = frame
        }

        private var registeredOwner: ObjectIdentifier??

        // 自分が登録した枠のときだけ外す(別の一覧が登録し直した枠は消さない。削除キーと同じ作法 3525)
        func unregisterRawTouch() {
            guard let registeredFrame else {
                return
            }
            RawTouchLongPress.unregister(keyID: Self.rawTouchKeyID, frame: registeredFrame, owner: registeredOwner)
            self.registeredFrame = nil
        }

        private func handleRawTouch(_ event: RawTouchLongPress.Event) {
            guard event.keyID == Self.rawTouchKeyID, registeredOwner.map({ $0 == event.owner }) ?? true else {
                return
            }
            switch event.kind {
            case .press:
                // 慣性で流れている最中の接触は止めるだけ(UIKit も強調表示しない)
                guard let collectionView, !collectionView.isDecelerating, collectionView.window != nil else {
                    return
                }
                let point = collectionView.convert(CGPoint(x: event.globalX, y: event.globalY), from: nil)
                guard let indexPath = collectionView.indexPathForItem(at: point),
                    indexPath.section < parent.sections.count,
                    indexPath.item < parent.sections[indexPath.section].emojis.count else {
                    return
                }
                let emoji = parent.sections[indexPath.section].emojis[indexPath.item]
                guard let label = parent.longPressLabels[emoji],
                    let cell = collectionView.cellForItem(at: indexPath) else {
                    return
                }
                showBubble(text: label.text, kind: label.kind, above: cell, in: collectionView)
            case .end, .cancel:
                hideBubble()
            case .activate, .move:
                break
            }
        }

        func numberOfSections(in collectionView: UICollectionView) -> Int {
            parent.sections.count
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.sections[section].emojis.count
        }

        func collectionView(
            _ collectionView: UICollectionView,
            cellForItemAt indexPath: IndexPath
        ) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: EmojiGridCell.reuseIdentifier,
                for: indexPath
            )
            let emoji = parent.sections[indexPath.section].emojis[indexPath.item]
            (cell as? EmojiGridCell)?.configure(
                emoji: emoji,
                accessibilityText: parent.longPressLabels[emoji].map { "\(emoji) \($0.text)" } ?? emoji
            )
            return cell
        }

        func collectionView(
            _ collectionView: UICollectionView,
            viewForSupplementaryElementOfKind kind: String,
            at indexPath: IndexPath
        ) -> UICollectionReusableView {
            collectionView.dequeueReusableSupplementaryView(
                ofKind: kind,
                withReuseIdentifier: EmojiGridDividerView.reuseIdentifier,
                for: indexPath
            )
        }

        func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            sizeForItemAt indexPath: IndexPath
        ) -> CGSize {
            let columns = max(1, parent.columnCount)
            let available = collectionView.bounds.width - parent.itemSpacing * CGFloat(columns - 1)
            let width = floor(max(1, available / CGFloat(columns)))
            return CGSize(width: width, height: parent.itemHeight)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            referenceSizeForHeaderInSection section: Int
        ) -> CGSize {
            guard parent.sections[section].showsDividerBefore else {
                return .zero
            }
            return CGSize(width: collectionView.bounds.width, height: parent.dividerBlockHeight)
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            let emoji = parent.sections[indexPath.section].emojis[indexPath.item]
            parent.onTextInput(emoji)
        }

        func collectionView(_ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath) {
            let emoji = parent.sections[indexPath.section].emojis[indexPath.item]
            guard let label = parent.longPressLabels[emoji],
                let cell = collectionView.cellForItem(at: indexPath) else {
                return
            }
            showBubble(text: label.text, kind: label.kind, above: cell, in: collectionView)
        }

        func collectionView(_ collectionView: UICollectionView, didUnhighlightItemAt indexPath: IndexPath) {
            hideBubble()
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            hideBubble()
        }

        // 国旗の国名吹き出し(旧 SymbolInspectBubbleOverlay と同じ寸法: 13pt bold rounded、
        // 左右 padding 10、キーの上 36pt、画面端で 6pt 内側にクランプ)
        private func showBubble(text: String, kind: SymbolInspectBubbleKind, above cell: UIView, in host: UIView) {
            hideBubble()
            let font = KeyComponentUIKitSupport.roundedSystemFont(ofSize: 13, weight: .bold)
            let label = UILabel()
            label.text = text
            label.font = font
            label.textColor = .white
            label.textAlignment = .center
            label.numberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            let textWidth = min(ceil((text as NSString).size(withAttributes: [.font: font]).width), 300)
            let bubbleWidth = textWidth + 20
            let bubbleHeight: CGFloat = 26
            let container = UIView()
            container.backgroundColor = UIColor(kind.bubbleColor)
            container.layer.cornerRadius = 8
            container.layer.cornerCurve = .continuous
            container.isUserInteractionEnabled = false
            label.frame = CGRect(x: 10, y: 0, width: textWidth, height: bubbleHeight)
            container.addSubview(label)
            let cellFrame = cell.convert(cell.bounds, to: host)
            // 枠=ホスト(グリッド)のウィンドウ座標。iPad 互換モードの箱でも枠内に収まる(2786)
            let hostFrameInWindow = host.convert(host.bounds, to: nil)
            let hostOriginX = hostFrameInWindow.minX
            let half = bubbleWidth / 2
            let centerXInScreen = hostOriginX + cellFrame.midX
            let clampedCenterX = KeyComponentUIKitSupport.clampedBubbleCenterX(
                centerXInScreen, minX: hostFrameInWindow.minX, maxX: hostFrameInWindow.maxX, margin: 6, half: half
            )
            let centerX = clampedCenterX - hostOriginX
            container.frame = CGRect(
                x: centerX - half,
                y: cellFrame.midY - 36 - bubbleHeight / 2,
                width: bubbleWidth,
                height: bubbleHeight
            )
            host.addSubview(container)
            bubble = container
        }

        func hideBubble() {
            bubble?.removeFromSuperview()
            bubble = nil
        }
    }
}

// 国旗の吹き出し用に、レイアウトと窓への出入りを知らせるだけのコレクションビュー(3699)。見えている枠はスクロールでは
// 変わらないが、layoutSubviews はスクロール中も呼ばれる(登録は辞書の上書きだけなので負担は小さい)
// 幅が変わったらセルの大きさを測り直す格子(4010)。iPad は向きで列数を変える(PadSideBySideLayout.panelColumnCount)が、
// 回転しても前の向きで測ったセル幅のまま並べ直され、絵文字が縦で 11 列(横 16 列の幅)、部首が横で 14 列、字が横で 17 列に
// なっていた(ユーザ報告)。開いた順・回した順で列数が変わる。列数だけが変わったとき(updateUIView)も測り直す
class WidthTrackingGridCollectionView: UICollectionView {
    private var lastLaidOutWidth: CGFloat = -1

    override func layoutSubviews() {
        if abs(bounds.width - lastLaidOutWidth) > 0.5 {
            lastLaidOutWidth = bounds.width
            collectionViewLayout.invalidateLayout()
        }
        super.layoutSubviews()
    }
}

final class EmojiGridUICollectionView: WidthTrackingGridCollectionView {
    var onPlacementChange: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onPlacementChange?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onPlacementChange?()
    }
}

final class EmojiGridCell: UICollectionViewCell {
    static let reuseIdentifier = "EmojiGridCell"
    private let label = UILabel()
    // アプリ本体が作った絵文字の画像(EmojiTileStore。3873)。あればこちらで描き、無ければ label で文字として描く
    private let tileView = UIImageView()
    private let feedbackCircle = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        tileView.isHidden = true
        tileView.isAccessibilityElement = false
        feedbackCircle.backgroundColor = UIColor(KeyboardThemePalette.pressFeedbackCircle)
        feedbackCircle.layer.cornerRadius = 12
        feedbackCircle.isHidden = true
        feedbackCircle.isUserInteractionEnabled = false
        label.font = .systemFont(ofSize: 24)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = false
        label.isAccessibilityElement = false
        contentView.addSubview(feedbackCircle)
        contentView.addSubview(label)
        contentView.addSubview(tileView)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // ラベルの描画面は絵文字の幅まで(3868)。セルいっぱい(幅 47pt 前後)だと、絵文字の左右の透明な部分まで
        // 3 倍の解像度の描画面になり、絵文字面を開いた瞬間の footprint を押し上げていた。見た目は同じ(中央のまま)
        let bounds = contentView.bounds
        let labelWidth = min(bounds.width, ceil(label.intrinsicContentSize.width) + 2)
        // 押している間は縮小の変形が掛かっているので、frame でなく bounds と center で置く
        label.bounds = CGRect(x: 0, y: 0, width: labelWidth, height: bounds.height)
        label.center = CGPoint(x: bounds.midX, y: bounds.midY)
        if let image = tileView.image {
            // ラベルが文字を置くのと同じく、中央に置いて画素の格子に合わせる
            let scale = max(1, window?.screen.scale ?? traitCollection.displayScale)
            let originX = ((bounds.width - image.size.width) / 2 * scale).rounded() / scale
            let originY = ((bounds.height - image.size.height) / 2 * scale).rounded() / scale
            tileView.bounds = CGRect(origin: .zero, size: image.size)
            tileView.center = CGPoint(x: bounds.minX + originX + image.size.width / 2, y: bounds.minY + originY + image.size.height / 2)
        }
        feedbackCircle.frame = CGRect(
            x: contentView.bounds.midX - 12,
            y: contentView.bounds.midY - 12,
            width: 24,
            height: 24
        )
    }

    func configure(emoji: String, accessibilityText: String) {
        let scale = max(1, traitCollection.displayScale)
        if let directory = EmojiTileStore.keyboardDirectory(scale: scale),
            let image = EmojiTileStore.image(for: emoji, in: directory, scale: scale) {
            tileView.image = image
            tileView.isHidden = false
            label.text = nil
            label.isHidden = true
        } else {
            tileView.image = nil
            tileView.isHidden = true
            label.text = emoji
            label.isHidden = false
        }
        accessibilityLabel = accessibilityText
        setNeedsLayout()
    }

    // 旧 EmojiTapFeedbackButtonStyle と同じ押下表現(0.84 倍+中央の薄い円)
    override var isHighlighted: Bool {
        didSet {
            let pressed = isHighlighted
            UIView.animate(withDuration: 0.08, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.label.transform = pressed ? CGAffineTransform(scaleX: 0.84, y: 0.84) : .identity
                self.tileView.transform = self.label.transform
                self.feedbackCircle.isHidden = !pressed
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        label.transform = .identity
        tileView.transform = .identity
        // 画面から外れたセルは画像を手放す(展開した画素を持ち続けない)
        tileView.image = nil
        feedbackCircle.isHidden = true
    }
}

final class EmojiGridDividerView: UICollectionReusableView {
    static let reuseIdentifier = "EmojiGridDividerView"
    private let line = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        line.backgroundColor = UIColor(KeyboardThemePalette.thinDivider)
        addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 旧 emojiSectionDivider: 高さ1の線+上下 padding 2
        line.frame = CGRect(x: 0, y: (bounds.height - 1) / 2, width: bounds.width, height: 1)
    }
}

/// UILabel で1行のテキストを描く(候補チップの絵文字用)。intrinsic サイズで SwiftUI に載る。
struct EmojiUILabelText: UIViewRepresentable {
    let text: String
    let font: UIFont
    let color: UIColor

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }

    func updateUIView(_ uiView: UILabel, context: Context) {
        uiView.text = text
        uiView.font = font
        uiView.textColor = color
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        let size = uiView.intrinsicContentSize
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }
}

/// 候補チップの文字: 絵文字を含むときだけ UILabel 経由(SwiftUI Text の絵文字 CGImage キャッシュ回避)。
struct CandidateGlyphText: View {
    let text: String
    let fontSize: CGFloat
    let weight: Font.Weight
    let color: Color

    init(_ text: String, fontSize: CGFloat, weight: Font.Weight = .semibold, color: Color) {
        self.text = text
        self.fontSize = fontSize
        self.weight = weight
        self.color = color
    }

    var body: some View {
        if Self.containsEmoji(text) {
            EmojiUILabelText(
                text: text,
                font: .systemFont(ofSize: fontSize, weight: Self.uiWeight(weight)),
                color: UIColor(color)
            )
            .fixedSize()
        } else {
            Text(text)
                .font(.system(size: fontSize, weight: weight))
                .foregroundStyle(color)
        }
    }

    static func containsEmoji(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if scalar.properties.isEmojiPresentation
                || value == 0xFE0F
                || (0x1F1E6...0x1F1FF).contains(value)
                || (0x1F300...0x1FAFF).contains(value) {
                return true
            }
        }
        return false
    }

    private static func uiWeight(_ weight: Font.Weight) -> UIFont.Weight {
        switch weight {
        case .bold: return .bold
        case .semibold: return .semibold
        case .medium: return .medium
        case .light: return .light
        case .heavy: return .heavy
        default: return .regular
        }
    }
}

// 顔文字パネルの分類一覧を UICollectionView で描く(3084)。SwiftUI の VStack/HStack(kaomojiRowLayoutsView)だと
// 分類の全顔文字(百数十個)のボタンを一度に実体化し、パネル表示のたび footprint +5.6MB(実機、メッセージ/メモ)が
// 乗っていた。絵文字パネル(EmojiGridCollectionView、2633)と同型で、セル再利用により見えている行ぶんしか作らない。
// 行の切り方と幅・間隔は従来の kaomojiRows(幅計測+均等配分)をそのまま受け取り、1 行=1 セクションで並べる
struct KaomojiGridCollectionView: UIViewRepresentable {
    struct Item: Equatable {
        let text: String
        let width: CGFloat
    }
    struct Row: Equatable {
        let items: [Item]
        let spacing: CGFloat
    }

    let rows: [Row]
    let rowSpacing: CGFloat
    let itemHeight: CGFloat
    // 分類が変わったらスクロール位置を先頭へ
    let categoryKey: String
    let onTextInput: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.alwaysBounceVertical = true
        view.delaysContentTouches = false
        hideScrollEdgeEffects(view)
        view.register(KaomojiGridCell.self, forCellWithReuseIdentifier: KaomojiGridCell.reuseIdentifier)
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        context.coordinator.parent = self
        return view
    }

    func updateUIView(_ uiView: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        let categoryChanged = coordinator.parent.categoryKey != categoryKey
        let rowsChanged = coordinator.parent.rows != rows
        coordinator.parent = self
        if categoryChanged || rowsChanged {
            uiView.reloadData()
            if categoryChanged {
                uiView.setContentOffset(.zero, animated: false)
            }
        }
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
        var parent: KaomojiGridCollectionView

        init(parent: KaomojiGridCollectionView) {
            self.parent = parent
        }

        func numberOfSections(in collectionView: UICollectionView) -> Int {
            parent.rows.count
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.rows[section].items.count
        }

        func collectionView(
            _ collectionView: UICollectionView,
            cellForItemAt indexPath: IndexPath
        ) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: KaomojiGridCell.reuseIdentifier,
                for: indexPath
            )
            (cell as? KaomojiGridCell)?.configure(text: parent.rows[indexPath.section].items[indexPath.item].text)
            return cell
        }

        func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            sizeForItemAt indexPath: IndexPath
        ) -> CGSize {
            let item = parent.rows[indexPath.section].items[indexPath.item]
            // 行の幅計算は kaomojiRows 側で済んでいる。丸め誤差で 2 行に割れないよう幅を切り下げる
            return CGSize(width: floor(min(item.width, collectionView.bounds.width)), height: parent.itemHeight)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            minimumInteritemSpacingForSectionAt section: Int
        ) -> CGFloat {
            // 均等配分の間隔。切り下げた幅ぶんの余りは末尾に残る(左寄せ)
            floor(parent.rows[section].spacing)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            insetForSectionAt section: Int
        ) -> UIEdgeInsets {
            UIEdgeInsets(top: 0, left: 0, bottom: section == parent.rows.count - 1 ? 0 : parent.rowSpacing, right: 0)
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            parent.onTextInput(parent.rows[indexPath.section].items[indexPath.item].text)
        }
    }
}

final class KaomojiGridCell: UICollectionViewCell {
    static let reuseIdentifier = "KaomojiGridCell"
    private let label = UILabel()
    private let feedback = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        // KaomojiTapFeedbackButtonStyle と同じ見た目(角丸 8 の塗り+縁、押下で 0.98 倍)
        feedback.backgroundColor = UIColor(KeyboardThemePalette.pressFeedbackRounded)
        feedback.layer.cornerRadius = 8
        feedback.layer.cornerCurve = .continuous
        feedback.layer.borderWidth = 1
        feedback.layer.borderColor = UIColor(KeyboardThemePalette.pressFeedbackRoundedBorder).cgColor
        feedback.isHidden = true
        feedback.isUserInteractionEnabled = false
        label.font = KeyComponentUIKitSupport.roundedSystemFont(ofSize: 18, weight: .semibold)
        label.textColor = UIColor(KeyboardThemePalette.keyLabel)
        label.textAlignment = .center
        label.numberOfLines = 1
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.45
        label.isAccessibilityElement = false
        contentView.addSubview(feedback)
        contentView.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        feedback.frame = contentView.bounds
        label.frame = contentView.bounds.insetBy(dx: 4, dy: 0)
    }

    func configure(text: String) {
        label.text = text
        accessibilityLabel = text
    }

    override var isHighlighted: Bool {
        didSet {
            let pressed = isHighlighted
            UIView.animate(withDuration: 0.08, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.label.transform = pressed ? CGAffineTransform(scaleX: 0.98, y: 0.98) : .identity
                self.feedback.isHidden = !pressed
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        label.transform = .identity
        feedback.isHidden = true
    }
}
