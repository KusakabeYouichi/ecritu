import SwiftUI
import UIKit

// 設定カード内の小見出し付き項目(複数セクションで共用)
@ViewBuilder
func settingsSubItem<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title)
            .font(.subheadline.weight(.semibold))
        content()
    }
}

// 秒数のスライダー行(見出し・[初期設定]の印・値・スライダー・[初期設定に戻す])。E.2 の 2 つと E.3 の写しを 1 つに(3829)
private struct SecondsSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let defaultValue: Double
    let fractionLength: Int

    private var isAtDefault: Bool {
        abs(value - defaultValue) <= 0.001
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 12)
                if isAtDefault {
                    Text("初期設定")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.orange.opacity(0.12))
                        )
                }
                Text("\(value.formatted(.number.precision(.fractionLength(fractionLength)))) 秒")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Slider(value: $value, in: range, step: step)
                .tint(Color.orange)

            HStack {
                Text("初期設定(3つとも): \(defaultValue.formatted(.number.precision(.fractionLength(fractionLength)))) 秒")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                if !isAtDefault {
                    Button("初期設定に戻す") {
                        value = defaultValue
                    }
                    .font(.caption.weight(.semibold))
                }
            }
        }
    }
}

struct KeyRepeatSettingsSection: View {
    @Binding var keyRepeatInitialDelay: Double
    @Binding var keyRepeatInterval: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("E.2 削除キーリピート")

            VStack(alignment: .leading, spacing: 12) {
                SecondsSliderRow(
                    title: "リピート開始までの時間",
                    value: $keyRepeatInitialDelay,
                    range: RepeatSettings.initialDelayRange,
                    step: 0.01,
                    defaultValue: RepeatSettings.initialDelayDefault,
                    fractionLength: 2
                )

                SecondsSliderRow(
                    title: "リピート速度(間隔)",
                    value: $keyRepeatInterval,
                    range: RepeatSettings.intervalRange,
                    step: 0.01,
                    defaultValue: RepeatSettings.intervalDefault,
                    fractionLength: 2
                )
            }

            Text("削除キーは1回目の押下で削除され、上の時間が過ぎると設定した間隔で連続削除されます。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

struct ComposingTextStyleSettingsSection: View {
    @Binding var rawValue: String

    private var selection: ComposingTextStyleOption {
        ComposingTextStyleOption(rawValue: rawValue) ?? .ecritu
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("E.5 未確定の方式")

            // 3 方式の並び(選択中は枠付き)。以前は未実装の方式を灰色で押せなくする(isAvailable)ための自前の並びだった
            HStack(spacing: 8) {
                ForEach(ComposingTextStyleOption.allCases) { option in
                    let isSelected = option == selection
                    Button {
                        rawValue = option.rawValue
                    } label: {
                        ChipOptionLabel(title: option.title, isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.primary)
                    .accessibilityLabel(option.title)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(ComposingTextStyleOption.allCases) { option in
                    SettingsOptionNote.text(option.summary)
                        .font(.footnote)
                }
                Text("初期設定は3つとも écritu です。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .settingsCardStyle()
    }
}

struct IdleCommitSettingsSection: View {
    @Binding var idleCommitEnabled: Bool
    @Binding var idleCommitInterval: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("E.3 自動確定(アイドル)")

            Toggle("入力が止まったら未確定を自動確定", isOn: $idleCommitEnabled)
                .font(.subheadline.weight(.semibold))
                .tint(Color.orange)

            if idleCommitEnabled {
                SecondsSliderRow(
                    title: "確定までの待ち時間",
                    value: $idleCommitInterval,
                    range: IdleCommitSettings.intervalRange,
                    step: 0.1,
                    defaultValue: IdleCommitSettings.intervalDefault,
                    fractionLength: 1
                )
            }

            Text("先行する確定文字があると、未確定(下線)は送信時に切り捨てられます(iOSの拡張キーボード共通の制約)。入力が上の時間だけ止まると未確定を確定して送信に乗せます。行頭から全部が未確定のときは元々送信に乗るため対象外です。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

struct SetupStepsSection: View {
    let steps: [String]
    // 先頭に出ているときだけ「手順を隠す」を見せる(押すと末尾のアプリ情報へ移る)
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("有効化手順")
                    .font(.headline)
                Spacer()
                if let onDismiss {
                    Button("手順を隠す", action: onDismiss)
                        .font(.footnote)
                }
            }

            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(index + 1).")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(step)
                        .font(.subheadline)
                }
            }

            Text(
                "[フルアクセスを許可]がOFFでも文字入力と変換は使えますが、一部の機能が働きません: "
                    + "学習語彙・学習スコアの保存、追加語彙・抑制語彙のキーボードへの反映、"
                    + "このアプリで変えた設定の反映。ONにしてお使いになることをおすすめします。"
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

// フルアクセスの状態(3466)。アプリからは直接分からないので、キーボードがフルアクセスありで表示されたときに共有領域へ
// 書く時刻で判断する(届いていればオン)。7 日より古ければ、その後オフにした可能性があるので未確認に戻す。
// 未確認のときは、効かなくなる機能・設定アプリへの近道・通信しないことの説明を出す(審査 4.4.1: 強要はしない)
struct FullAccessStatusSection: View {
    let confirmedAt: Date?
    let privacyPolicyURL: URL

    static let staleInterval: TimeInterval = 7 * 24 * 3600

    // 確認済み(7 日以内)か。置き場所の判断(3489: 未確認なら冒頭、オンなら末尾)にも使うので static
    static func isConfirmed(_ confirmedAt: Date?) -> Bool {
        guard let confirmedAt else {
            return false
        }
        return Date().timeIntervalSince(confirmedAt) < staleInterval
    }

    private var isConfirmed: Bool {
        Self.isConfirmed(confirmedAt)
    }

    private func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M月d日 H:mm"
        return formatter.string(from: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: isConfirmed ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(isConfirmed ? Color.green : Color.orange)
                Text(isConfirmed ? "フルアクセス: オン" : "フルアクセス: 未確認")
                    .font(.headline)
                Spacer(minLength: 8)
                if let confirmedAt {
                    Text("\(dateText(confirmedAt)) に確認")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !isConfirmed {
                Text(
                    "キーボードからの確認が届いていません。[フルアクセスを許可]がオフだと、学習の保存、"
                        + "追加語彙・抑制語彙、このアプリで変えた設定がキーボードに届きません(入力と変換はそのまま使えます)。"
                )
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)

                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("設定を開く", systemImage: "gear")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)

                Text("開いた画面の[キーボード]で[フルアクセスを許可]をオンにしてください。オンにしたあと一度 écritu のキーボードを開くと、ここが[オン]になります。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("écritu には通信のコードがありません。フルアクセスは、このアプリとキーボードで設定と学習を共有するためだけに使い、打った内容が外へ送られることはありません。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Link("プライバシーについて", destination: privacyPolicyURL)
                    .font(.footnote)
            }
        }
        .settingsCardStyle()
    }
}

// 変換キャッシュのクリア。キーボード拡張はプロセス内に読みごとの候補キャッシュ(96件)を持ち、
// quick postfix 経路がそれを語幹の候補列として読むため内容が並びに影響する。設定変更の世代
// カウンタを +1 すると、キーボード側が次の表示または Darwin 通知で clearSharedDataCaches() を
// 呼んで候補キャッシュ・学習/追加語彙キャッシュを破棄する(語彙自体は消えない。2510)
struct ConversionCacheSettingsSection: View {
    @Binding var suspendMemorySlimmingEnabled: Bool
    @State private var isClearedBadgeVisible = false
    // 表示を消す予約は最後のタップのものだけ有効にする。前のタップの予約が残って、続けてタップしたときの表示を
    // すぐ消していた(数回続けてタップすると「クリアしました」が出ない回があった。ユーザ報告)
    @State private var clearedBadgeGeneration = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("変換キャッシュ")
                .font(.headline)

            Toggle("キーボードが閉じたときにメモリを整理", isOn: $suspendMemorySlimmingEnabled)
                .toggleStyle(.switch)

            Text("キーボードが画面から消えるたびに、変換キャッシュの破棄と使い終わったメモリのシステムへの返却を行ないます。長時間使い続けたときにキーボードがシステムに強制終了されて標準キーボードに切り替わってしまう問題を抑えます。次回表示時のキャッシュ再構築ぶんだけ、最初の変換がわずかに遅くなることがあります。初期設定は3つともオンです。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Divider()

            Text("キーボードが持っている変換結果のキャッシュを破棄します。学習語彙や追加語彙は消えません。誤変換を直したのに『前の並びが残っている』ときに使ってください(キーボードを閉じて開き直すか、他のアプリに切り替えても破棄されます)。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("変換キャッシュをクリア") {
                    SettingsSyncNotification.postSettingsDidChange()
                    isClearedBadgeVisible = true
                    clearedBadgeGeneration += 1
                    let generation = clearedBadgeGeneration
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                        if generation == clearedBadgeGeneration {
                            isClearedBadgeVisible = false
                        }
                    }
                }
                .buttonStyle(.bordered)

                if isClearedBadgeVisible {
                    Text("クリアしました")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .settingsCardStyle()
    }
}

// 削除キーの記録(テスト版。3968)。TestFlight から入れた版とデバッグ版だけに出す(呼び元で isTestFlightInstall を見る)。
// キーボードが共有設定に書いた行(時刻・経路・判断だけ。打った文字は入らない)を数え、コピーと消去ができる。
// 提出用の版には型ごと入れない(4012。デバッグ版と、出荷前診断を入れた TestFlight 配布用の版だけ)
#if DEBUG || ECRITU_PRERELEASE_DIAGNOSTICS
struct DeleteKeyTraceSection: View {
    @State private var lines: [String] = []
    @State private var statusText: String?
    // 続けて押したとき、前の回の予約が表示を早く消さないようにする(最後の回の予約だけが消す)
    @State private var statusGeneration = 0

    private func reload() {
        lines = ContentView.sharedDefaults?.stringArray(forKey: SettingsKeys.deleteKeyTraceLines) ?? []
    }

    private func showStatus(_ text: String) {
        statusText = text
        statusGeneration += 1
        let generation = statusGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if generation == statusGeneration {
                statusText = nil
            }
        }
    }

    private var exportText: String {
        let header = "削除キーの記録 \(ContentView.marketingVersionText) \(ContentView.editionNumberText) \(lines.count)行"
        return ([header] + lines).joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("削除キーの記録(テスト版)")
                    .font(.headline)

                Text("\(lines.count)行")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("削除キーが効かなくなる件を調べるため、テスト版だけで削除キーを押したときの時刻と、キーボードが受け取った経路・判断を記録しています。打った文字や入力欄の中身は記録しません。新しい120行だけを残します。削除キーが効かなくなったら、キーボードを閉じてからここで[コピー]を押し、送ってください。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("コピー") {
                    reload()
                    UIPasteboard.general.string = exportText
                    showStatus("コピーしました")
                }
                .buttonStyle(.bordered)

                Button("読み直す") {
                    reload()
                    showStatus("読み直しました")
                }
                .buttonStyle(.bordered)

                Button("消す") {
                    ContentView.sharedDefaults?.removeObject(forKey: SettingsKeys.deleteKeyTraceLines)
                    reload()
                    showStatus("消しました")
                }
                .buttonStyle(.bordered)

                if let statusText {
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .settingsCardStyle()
        .onAppear {
            reload()
        }
    }
}

#endif

// キーボード/コンテナー診断の表示・コピー UI。開発ビルド専用(Release には型ごと存在しない。2785)
#if DEBUG
// ワイン用語優先(デバッグ版専用。3805、ユーザ指定)。設定の末尾に置き、メニューには出さない。対象の語は表(WineTermPriority)から
// 全部出す(代表例だけにしない)
struct WineTermPrioritySettingsSection: View {
    @AppStorage(WineTermPriority.sharedDefaultsKey, store: ContentView.sharedDefaults)
    private var isEnabled = true
    @State private var showsEntryList = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ワイン用語優先(デバッグ版専用)")
                .font(.headline)

            Toggle("ワイン用語を一般語より先に", isOn: $isEnabled)
                .toggleStyle(.switch)
                .onChange(of: isEnabled) { _, _ in
                    SettingsSyncNotification.postSettingsDidChange()
                }

            Text("オンのとき、下の読みではワイン用語を同じ読みの一般語より先に出します(一般語の変換は崩れることがあります)。読み全体がその語のときと、助詞が 1 つ付いた形(〜は/〜が/〜を など)で先頭になります。文の中では、下の一覧で『※文の中でも』と付いた語(読みが \(WineTermPriority.inSentenceMinReadingCount) 文字以上で、日常の文にまず出ない語)だけ一般語より先になります。デバッグ版の初期設定はオンで、リリース版にはこの機能はありません。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Divider()

            // 一覧(193 行)は畳んでおき、開いたときだけ組む(4011)。開いたまま置くと、この 1 つの Text の組版で主スレッドが
            // 1〜3.5 秒(シミュレーター。実機はもっと長い)止まった。設定カードの最後の塊なので、アプリを開いて 1 秒ほど後に
            // 画面全体が固まり、設定のセグメントをタップしても反応しなかった(ユーザ報告。部品を 1 つずつ外して測った)
            DisclosureGroup(isExpanded: $showsEntryList) {
                if showsEntryList {
                    Text(WineTermPriority.descriptionLines.joined(separator: "\n"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } label: {
                Text("対象の語(全 \(WineTermPriority.entries.count) 読み。読み: ワイン用語(押しのける一般語))")
                    .font(.footnote.weight(.semibold))
            }
        }
        .settingsCardStyle()
    }
}

struct KeyboardDiagnosticsSection: View {
    let isSessionActive: Bool
    let failSafeProfile: String
    let lastHeartbeatText: String
    let lastHeartbeatDate: Date?
    // キーボードがフルアクセスありで最後に開かれた時刻(3466)。新しい版を入れると診断ログ(ハートビート)は消えるが
    // こちらは残るので、警告の判断に使う(3482)
    let fullAccessConfirmedAt: Date?
    let lastEvent: String
    let lastSessionID: String
    let installMarker: String
    let logLines: [String]
    let launchCount: Int
    let attachFailureCount: Int
    let attachLateRecoveryCount: Int
    let onReload: () -> Void
    let onCopy: () -> Void
    let onCopyDetail: () -> Void
    let onClear: () -> Void

    // 診断ログは開発ビルド専用(#if !DEBUG で早期 return)。ログが空のときに構成の
    // 違いなのか異常なのかを画面で切り分けられるようにする(2564)
    private var buildConfigurationLabel: String {
        #if DEBUG
        return "Debug(診断ログ有効)"
        #else
        return "Release(診断ログ無効)"
        #endif
    }

    @AppStorage(SettingsKeys.deleteKeyMemoryBadgeEnabled, store: ContentView.sharedDefaults)
    private var showsDeleteKeyMemoryBadge = false

    @State private var isClearConfirmationPresented = false
    @State private var isCopiedBadgeVisible = false
    // 更新の成否可視化: 内容が変わらない(たまたま最新だった)場合でも取得完了が
    // わかるよう、取得時刻付きのバッジを一時表示する
    @State private var reloadedBadgeText: String?
    // 続けて押したとき、前の回の予約が表示を早く消さないようにする(最後の回の予約だけが消す。3837)
    @State private var reloadedBadgeGeneration = 0
    @State private var copiedBadgeGeneration = 0

    // 最終ハートビートが 24 時間より古い(または一度も無い)ときの警告文(3464)
    static let heartbeatStaleThreshold: TimeInterval = 24 * 3600
    private var heartbeatStaleWarning: String? {
        // ハートビートとフルアクセスの確認時刻の新しい方で判断する。新しい版を入れた直後はハートビートが消えているが、
        // フルアクセスの確認が新しければ記録は届く状態なので警告しない(3482、ユーザ指摘: オン表示と矛盾)
        let lastSignal = [lastHeartbeatDate, fullAccessConfirmedAt].compactMap { $0 }.max()
        guard let lastHeartbeatDate = lastSignal else {
            return "キーボードからの記録が一度も届いていません。écritu のキーボードを使ったのにこの表示が出るなら、"
                + "フルアクセスがオフです(設定 › 一般 › キーボード › キーボード › écritu › フルアクセスを許可)。"
                + "オフのままでは診断ログが取れません。"
        }
        let hours = Int(Date().timeIntervalSince(lastHeartbeatDate) / 3600)
        guard Date().timeIntervalSince(lastHeartbeatDate) > Self.heartbeatStaleThreshold else {
            return nil
        }
        return "キーボードからの記録が \(hours) 時間届いていません。この間に écritu のキーボードを使っていたなら、"
            + "フルアクセスがオフです(設定 › 一般 › キーボード › キーボード › écritu › フルアクセスを許可)。"
            + "オフのままでは診断ログが取れません。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("キーボード診断ログ")
                    .font(.headline)

                Text("\(logLines.count)件")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                Text(isSessionActive ? "稼働中" : "停止")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSessionActive ? .green : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill((isSessionActive ? Color.green : Color.secondary).opacity(0.12))
                    )
            }

            // キーボードからの記録が途絶えている警告(3464)。フルアクセスがオフだとキーボードは共有領域に書けず、
            // ログもハートビートも届かない。テスターが空のログを送ってくることがあったので、コピーする画面で知らせる
            if let warning = heartbeatStaleWarning {
                Text(warning)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 3) {
                // 診断ログは Debug 専用。ログが空のときに構成の違いか異常かを切り分ける
                Text("ビルド: \(buildConfigurationLabel)")
                Text("fail-safe: \(failSafeProfile)")
                // attach失敗頻度の観察用(コピーせず画面で読み取れるように常時表示)
                Text("起動\(launchCount)回 / 表示未到達\(attachFailureCount)回 / 遅延復帰\(attachLateRecoveryCount)回")
                Text("最終ハートビート: \(lastHeartbeatText)")
                Text("最終セッションID: \(lastSessionID.isEmpty ? "なし" : lastSessionID)")
                Text("最終イベント: \(lastEvent.isEmpty ? "なし" : lastEvent)")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            // 削除キーのメモリの数値(3334、ユーザ指定。初期設定はオフ。オフでも最大値が 45MB を超えたら出る。
            // 黄/橙の色はこのスイッチに関係なく出る)
            VStack(alignment: .leading, spacing: 2) {
                Toggle("削除キーにメモリの数値を常に表示", isOn: $showsDeleteKeyMemoryBadge)
                    .font(.subheadline)
                    .onChange(of: showsDeleteKeyMemoryBadge) { _, _ in
                        SettingsSyncNotification.postSettingsDidChange()
                    }
                Text("オフでも、使用量の最大値が 45MB を超えると表示します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button("更新") {
                    onReload()
                    let formatter = DateFormatter()
                    formatter.dateFormat = "HH:mm:ss"
                    let timeText = formatter.string(from: Date())
                    withAnimation(.easeOut(duration: 0.16)) {
                        reloadedBadgeText = "更新しました(\(timeText)時点)"
                    }
                    reloadedBadgeGeneration += 1
                    let generation = reloadedBadgeGeneration
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        guard generation == reloadedBadgeGeneration else {
                            return
                        }
                        withAnimation(.easeOut(duration: 0.2)) {
                            reloadedBadgeText = nil
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("コピー") {
                    onCopy()
                    withAnimation(.easeOut(duration: 0.16)) {
                        isCopiedBadgeVisible = true
                    }

                    copiedBadgeGeneration += 1
                    let generation = copiedBadgeGeneration
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        guard generation == copiedBadgeGeneration else {
                            return
                        }
                        withAnimation(.easeOut(duration: 0.2)) {
                            isCopiedBadgeVisible = false
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                // 定型行を省かない全文コピー(コンパクト版で欠けた文脈が要るとき用)
                Button("詳細コピー") {
                    onCopyDetail()
                    withAnimation(.easeOut(duration: 0.16)) {
                        isCopiedBadgeVisible = true
                    }

                    copiedBadgeGeneration += 1
                    let generation = copiedBadgeGeneration
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        guard generation == copiedBadgeGeneration else {
                            return
                        }
                        withAnimation(.easeOut(duration: 0.2)) {
                            isCopiedBadgeVisible = false
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    isClearConfirmationPresented = true
                } label: {
                    Text("ログクリア")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .confirmationDialog(
                    "診断ログを削除しますか?",
                    isPresented: $isClearConfirmationPresented,
                    titleVisibility: .visible
                ) {
                    Button("削除", role: .destructive) {
                        onClear()
                    }
                    Button("キャンセル", role: .cancel) {}
                } message: {
                    Text("保存済みの診断ログが削除されます。")
                }

                if let reloadedBadgeText {
                    Text(reloadedBadgeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if isCopiedBadgeVisible {
                    Text("コピーしました")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if logLines.isEmpty {
                Text("診断ログはまだありません。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                // 行ごとに分け、見えている行だけ組む(4011)。以前は全文を 1 つの Text にしていて、ログが 139KB(320 行)あると
                // 組版だけで 2.5 秒(シミュレーター。実機はもっと長い)主スレッドが止まった。設定カードの最後の塊なので、
                // アプリを開いて 1 秒ほど後に画面全体が固まり、設定のセグメントをタップしても反応しなかった(ユーザ報告)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(logLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .frame(maxHeight: 220)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AppTheme.controlBackground)
                )
            }

            Text("インストール識別子: \(installMarker.isEmpty ? "未設定" : installMarker)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

#endif

// T.4 モード切り替えキーの割り当て(3618 で上 3 段と最下段の右フリックを追加)。
// 行の名前はキーの位置で呼ぶ(上段[123] 等。ユーザ指定)。🌐 キーの 2 行は地球儀を付けて別物と分かるようにする
struct KanaModeSwitcherAssignmentSection: View {
    @Binding var numberKeyRightFlickSelection: KanaModeSwitcherActionOption
    @Binding var latinKeyRightFlickSelection: KanaModeSwitcherActionOption
    @Binding var kanaKeyRightFlickSelection: KanaModeSwitcherActionOption
    @Binding var tapSelection: KanaModeSwitcherActionOption
    @Binding var rightFlickSelection: KanaModeSwitcherActionOption
    @Binding var compactKeyRightFlickSelection: KanaModeSwitcherActionOption
    @Binding var compactKeyUpFlickSelection: KanaModeSwitcherActionOption

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("T.4 モード切り替えキーの割り当て")

            // 見出しと項目の間に、中間の大きさの小見出し(左端列 / ホームボタンのある機種。ユーザ指定 3629)
            subheading("左端列")
            VStack(alignment: .leading, spacing: 10) {
                assignmentRow("上段[123] 右フリック", selection: $numberKeyRightFlickSelection)
                assignmentRow("中段[abc] 右フリック", selection: $latinKeyRightFlickSelection)
                assignmentRow("下段[あい] 右フリック", selection: $kanaKeyRightFlickSelection)
                // 最下段は右フリックを先に(上 3 段と揃える。ユーザ指定 3625)
                assignmentRow("最下段 右フリック", selection: $rightFlickSelection)
                assignmentRow("最下段 タップ", selection: $tapSelection)
            }
            .padding(.leading, 8)

            // ☺︎ は字の大きさでは小さく見えるので、⌘ と釣り合うまで大きくする(ユーザ指定 3626)
            (Text("かな・ラテン文字・数字の各モードの左端の列は、上から[123][abc][あい]と面を切り替えるキー(最下段)です。それぞれを右へフリックしたときに開く面と、最下段をタップしたときに開く面を選びます。最下段のキーには、タップに割り当てた面の字(⌘ / ")
                + Text("☺︎").font(.system(size: 18, weight: .semibold)).baselineOffset(-3)
                + Text(" / ^_^ / 熙 / 1,000)が出ます。最下段を押したままにすると[面選択のパレット]が出て、ほかの面へも移れます。同じ面を複数に割り当てることもできます。"))
                .font(.footnote)
                .foregroundStyle(.secondary)

            // 🌐 キーの 2 行は説明の段落の間に置く(ユーザ指定 3625)
            subheading("ホームボタンのある機種(iPhone SE など)")
            VStack(alignment: .leading, spacing: 10) {
                assignmentRow("🌐 キー 右フリック", selection: $compactKeyRightFlickSelection)
                assignmentRow("🌐 キー 上フリック", selection: $compactKeyUpFlickSelection)
            }
            .padding(.leading, 8)

            Text("🌐 キーの2行は、ホームボタンのある画面の狭い iPhone で、かなの5×2配列を縦画面で使うときに最下段の代わりに出る 🌐 キーのフリックに効きます(このときパレットは出ません。🌐 キーの長押しで[最下段 タップ]の面、下フリックで単漢字の面が開きます)。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }

    // 見出し(.headline 17pt)と項目名(.subheadline 15pt)の中間の大きさ
    private func subheading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 16, weight: .semibold))
            .padding(.top, 2)
    }

    private func assignmentRow(
        _ title: String,
        selection: Binding<KanaModeSwitcherActionOption>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Picker(title, selection: selection) {
                ForEach(KanaModeSwitcherActionOption.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
        }
    }
}

struct KanaPostModifierEmptyTapAssignmentSection: View {
    @Binding var actionSelection: KanaPostModifierEmptyTapActionOption
    @Binding var kaomojiCategoryID: String
    @Binding var emojiCategoryID: String
    @Binding var symbolCategoryID: String

    private var currentCategoryDescriptors: [CategoryChoiceDescriptor] {
        switch actionSelection {
        case .kaomoji: return KaomojiCategoryChoice.all
        case .emoji: return EmojiCategoryChoice.all
        case .symbols: return SymbolCategoryChoice.all
        }
    }

    private var currentCategoryBinding: Binding<String> {
        switch actionSelection {
        case .kaomoji: return $kaomojiCategoryID
        case .emoji: return $emojiCategoryID
        case .symbols: return $symbolCategoryID
        }
    }

    private var currentCategoryLabel: String {
        let id = currentCategoryBinding.wrappedValue
        guard let descriptor = currentCategoryDescriptors.first(where: { $0.id == id }) else {
            return id
        }
        return "\(descriptor.icon)  \(descriptor.title)"
    }

    private var currentCategoryFallback: String {
        switch actionSelection {
        case .kaomoji: return KaomojiCategoryChoice.defaultID
        case .emoji: return EmojiCategoryChoice.defaultID
        case .symbols: return SymbolCategoryChoice.defaultID
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 見出しはキーの名前で呼び、あひるは括弧の中に添える(3618。修飾キーの表示はガイド表示オフのときだけ
            // あひるで、ふつうは ^_^/小/゛/゜ なので、あひるを見出しの頭に置くと別のキーに見える)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("T.2 修飾キー(")
                    .font(.headline)
                DakutenDuckCompositeIconView()
                    .frame(width: 18, height: 18)
                    .alignmentGuide(.firstTextBaseline) { dimensions in
                        dimensions[VerticalAlignment.center] + 6
                    }
                Text(")のタップ (後置修飾、未確定なし)")
                    .font(.headline)
                SettingsModifiedMark(title: "T.2 修飾キーのタップ (後置修飾、未確定なし)")
                    .padding(.leading, 5)
            }

            VStack(spacing: 8) {
                ForEach(KanaPostModifierEmptyTapActionOption.allCases) { option in
                    let isSelected = actionSelection == option

                    Button {
                        actionSelection = option
                    } label: {
                        HStack(spacing: 9) {
                            // ☺︎ は字の大きさでは小さく見えるので、⌘ と釣り合うまで大きくする(ユーザ指定 3626)
                            Text(option.iconLabel)
                                .font(.system(size: option == .emoji ? 23 : 16, weight: .semibold, design: .rounded))
                                .frame(width: 38, alignment: .center)

                            Text(option.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(
                                    isSelected
                                        ? Color.accentColor
                                        : AppTheme.subduedIcon
                                )
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(
                                    isSelected
                                        ? AppTheme.selectedControlBackground
                                        : AppTheme.controlBackground
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("切替時に開くカテゴリー")
                    .font(.subheadline.weight(.semibold))

                // 見出しは自前で描く。.menu の Picker は見出しの幅を自分で詰め、fixedSize でも
                // [ショートカット]が 2 行に折れていた(3593・3594、ユーザ報告)
                Menu {
                    Picker("カテゴリー", selection: currentCategoryBinding) {
                        ForEach(currentCategoryDescriptors) { descriptor in
                            Text("\(descriptor.icon)  \(descriptor.title)").tag(descriptor.id)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 6) {
                        Text(currentCategoryLabel)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                    }
                }
                .onAppear {
                    let validIDs = Set(currentCategoryDescriptors.map(\.id))

                    if !validIDs.contains(currentCategoryBinding.wrappedValue) {
                        currentCategoryBinding.wrappedValue = currentCategoryFallback
                    }
                }
                .onChange(of: actionSelection) { _, _ in
                    let validIDs = Set(currentCategoryDescriptors.map(\.id))

                    if !validIDs.contains(currentCategoryBinding.wrappedValue) {
                        currentCategoryBinding.wrappedValue = currentCategoryFallback
                    }
                }
            }

            Text("後置修飾モードで未確定文字がないときに修飾キーをタップしたとき切り替える入力モードと、初期表示するカテゴリーを指定します。切り替え先で1つ確定すると自動的にかな入力モードへ戻ります。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}
