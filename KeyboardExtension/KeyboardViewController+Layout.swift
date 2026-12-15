import SwiftUI
import UIKit
import CoreFoundation
import Darwin

extension KeyboardViewController {
    func configureKeyboardContainerSizing() {
        // 3101(切り替え直後の 470pt)でも 3159(横画面で枠が広がらない)でも true は効かなかった。
        // 枠の高さはホストが決めていて、拡張側からは動かせない
        inputView?.allowsSelfSizing = false

        if let inputView {
            migrateKeyboardConstraintsIfNeeded(to: inputView)
        }
    }

    func migrateKeyboardConstraintsIfNeeded(to sizingView: UIView) {
        guard keyboardSizingView !== sizingView else {
            return
        }

        keyboardHeightConstraint?.isActive = false
        keyboardHeightConstraint = nil
        keyboardMaxHeightConstraint?.isActive = false
        keyboardMaxHeightConstraint = nil
        keyboardSizingView = sizingView
    }

    func beginKeyboardHeightLock() {
        let lockHeight = preferredKeyboardHeight()
        keyboardHeightLockValue = lockHeight
        keyboardHeightLockReleaseTime = CFAbsoluteTimeGetCurrent() + Self.keyboardSwitchHeightLockDuration
        synchronizePreferredContentSize(height: lockHeight)

        keyboardHeightLockReleaseWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else {
                return
            }

            self.keyboardHeightLockValue = nil
            self.keyboardHeightLockReleaseTime = 0
            self.refreshKeyboardStateAsync()
        }
        keyboardHeightLockReleaseWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.keyboardSwitchHeightLockDuration,
            execute: workItem
        )
    }

    func effectivePreferredKeyboardHeight() -> CGFloat {
        if let keyboardHeightLockValue,
            CFAbsoluteTimeGetCurrent() < keyboardHeightLockReleaseTime {
            return keyboardHeightLockValue
        }

        if keyboardHeightLockValue != nil {
            self.keyboardHeightLockValue = nil
            keyboardHeightLockReleaseTime = 0
        }

        return preferredKeyboardHeight()
    }

    // 3103 で false(設定しない)を試したが 470pt の枠は変わらず、自前の preferredContentSize は無関係と判明。元に戻す
    static let synchronizesPreferredContentSize = true

    func synchronizePreferredContentSize(height: CGFloat, widthOverride: CGFloat? = nil) {
        guard Self.synchronizesPreferredContentSize else {
            return
        }
        let measuredWidth = view.bounds.width > 0 ? view.bounds.width : UIScreen.main.bounds.width
        let targetWidth = widthOverride ?? measuredWidth
        let targetSize = CGSize(width: targetWidth, height: height)

        guard abs(preferredContentSize.height - targetSize.height) > 0.5
            || abs(preferredContentSize.width - targetSize.width) > 0.5 else {
            return
        }

        preferredContentSize = targetSize
    }

    func effectiveKanaLayoutModeForHeight() -> KanaLayoutMode {
        if let mode = lastRenderConfiguration?.kanaLayoutMode {
            return mode
        }

        let sharedDefaults = self.sharedDefaults
        return sharedEnumValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.kanaLayoutMode,
            fallback: .fiveByTwo
        )
    }

    func effectiveLatinLayoutModeForHeight() -> LatinLayoutMode {
        if let mode = lastRenderConfiguration?.latinLayoutMode {
            return mode
        }

        let sharedDefaults = self.sharedDefaults
        return sharedEnumValue(
            from: sharedDefaults,
            key: SharedDefaultsKeys.latinLayoutMode,
            fallback: .azerty
        )
    }

    func hasExpandedHeaderForHeight() -> Bool {
        // 候補表示の有無でボタン群が上下しないよう、テキスト系モードでは常に候補ヘッダー領域を確保する。
        switch currentInputMode {
        case .emoji, .kana, .number, .latin, .formattedNumber:
            return true
        }
    }

    func portraitHeightProfile() -> PortraitHeightProfile {
        // iPad 用の配列では面を替えても高さを変えない(PadSideBySideLayout.heightProfile)
        if usesPadSideBySideLayout(containerWidth: pendingSizeTransitionTargetSize?.width ?? view.bounds.width) {
            return PadSideBySideLayout.heightProfile
        }
        switch currentInputMode {
        case .emoji:
            return .emoji
        case .formattedNumber:
            // 記号/絵文字/顔文字と下段バー位置・高さを完全一致させるため emoji プロファイルにする
            // (これらは全て emoji プロファイルでバーが揃う。kana だと約8pt高くバーがずれる)。
            return .emoji
        case .kana:
            return effectiveKanaLayoutModeForHeight() == .fiveByTwo
                ? .kanaFiveByTwo
                : .kanaThreeByThree
        case .number:
            return .compactGrid
        case .latin:
            return effectiveLatinLayoutModeForHeight() == .flick ? .compactGrid : .compactActionRow
        }
    }

    func shouldUseKanaLandscapeHeightForCompactGrid() -> Bool {
        if currentInputMode == .number {
            return true
        }

        if currentInputMode == .latin {
            return effectiveLatinLayoutModeForHeight() == .flick
        }

        return false
    }

    func effectivePortraitBottomInset(for shorterScreenEdge: CGFloat, isLandscapeOrientation: Bool) -> CGFloat {
        // 実測値を「縦のセーフエリア」として採用してよいのは、縦向きで、かつサイズ遷移が
        // 終わっているときだけ。横向きのホームインジケーター(21pt)や回転途中の中間値を
        // 掴むと、縦の高さが誤った値で算出される。実機ログでは回転の最中に 21 を拾って
        // 255pt(正しくは242pt)を publish していた(2026-09-02)。
        let canSampleLiveInset = !isLandscapeOrientation && pendingSizeTransitionTargetSize == nil
        let measuredInset = canSampleLiveInset
            ? max(
                view.safeAreaInsets.bottom,
                view.window?.safeAreaInsets.bottom ?? 0,
                inputView?.safeAreaInsets.bottom ?? 0
            )
            : 0

        // 横向きの値(21)を縦の値として掴まないための門番(定数コメント参照。2855)。
        // 向き判定より先にセーフエリアだけが切り替わる瞬間があり、その値をキャッシュすると次の回転に響く
        if measuredInset > 0.5,
            KeyboardLayoutMetrics.isPlausiblePortraitBottomInset(
                measuredInset,
                shorterScreenEdge: shorterScreenEdge,
                isPhone: traitCollection.userInterfaceIdiom == .phone
            ) {
            cachedPortraitSafeAreaBottomInset = measuredInset
            return measuredInset
        }

        if let cachedPortraitSafeAreaBottomInset {
            return cachedPortraitSafeAreaBottomInset
        }

        // 実測が取れないときの既定。ホームボタン機(SE/8、下端 0)は縦横比で除く(3087)
        let fixedBounds = view.window?.windowScene?.screen.fixedCoordinateSpace.bounds ?? UIScreen.main.bounds
        if KeyboardLayoutMetrics.assumesHomeIndicator(
            shorterScreenEdge: shorterScreenEdge,
            longerScreenEdge: max(fixedBounds.width, fixedBounds.height),
            isPhone: traitCollection.userInterfaceIdiom == .phone
        ) {
            return 34
        }

        // Duo の外画面の縦は安全領域を 0〜2pt と伝えてくるのに、iOS は窓の下に帯(約 41pt)を取る。0 のままだと
        // 普通の iPhone より 34pt 高く申告し、純正より窓が高く最下段も上がっていた(3570)。普通の iPhone と同じ 34 で組む。
        // 内画面(幅 600 以上)は別に高さを足している(largePortraitExtraHeight)のでここでは扱わない
        if isFoldablePhone,
            (pendingSizeTransitionTargetSize?.width ?? view.bounds.width) < Self.largePhoneShorterScreenEdge {
            return 34
        }

        return 0
    }

    // iPhone Duo の内画面(951x669)は横向きでも縦のサイズクラスが .regular のまま。並びの判定(verticalSizeClass)は
    // 縦組み、高さの判定(interfaceOrientation)は横組みになり、縦の並びを横の低い枠に押し込んで最下段が切れた(3570)。
    // 横向きの iPhone のときだけ面の縦サイズクラスを .compact に上書きし、純正と同じく横画面用の並びにそろえる。
    // 普通の iPhone は横向きなら元から .compact なので上書きは起きない。iPad は metrics 側で常に縦組み(2609)
    func syncHostVerticalSizeClassOverride(transitionTargetSize: CGSize? = nil) {
        guard let host = hostingController else {
            return
        }
        let needsOverride = isWideLandscapePhone(transitionTargetSize: transitionTargetSize)
        // 未設定の上書きを読むと UIKit が例外を投げる(読む前に contains で確かめる)
        let hasOverride = host.traitOverrides.contains(UITraitVerticalSizeClass.self)
        if needsOverride {
            if !hasOverride {
                host.traitOverrides.verticalSizeClass = .compact
            }
        } else if hasOverride {
            host.traitOverrides.remove(UITraitVerticalSizeClass.self)
        }
        // 左右の灰色の余白は安全領域ではない。iOS がキーボードの窓を 951pt の画面の中央 801pt に絞っている
        // (3570 の実測: 窓=801x203、左右の safeAreaInsets=0)。拡張からは広げられない(純正も同じ余白)。
        // 下の安全領域(18pt)は窓がホームバーより上で終わるので要らない。面の上下の余白は面の側で持つ
        // カメラで下の安全領域が膨らむとき(下記)も切り、下の余白は面の側で持つ
        let safeAreaRegions: SafeAreaRegions = needsOverride || replacedLandscapeBottomInset() > 0 ? [] : .all
        if host.safeAreaRegions != safeAreaRegions {
            host.safeAreaRegions = safeAreaRegions
        }
    }

    // Duo の外画面を横にすると右下のカメラのぶん下の安全領域が 66pt になり、面が押し上げられて最上段が切れた(3570)。
    // 純正はカメラを右の余白に任せ、下はホームバーのぶんしか空けない。普通の iPhone の横(21pt)を超えるときだけ
    // 安全領域を使わず、代わりに 21pt を返す(面の下の余白に足す)。負の additionalSafeAreaInsets は効かなかった
    func replacedLandscapeBottomInset() -> CGFloat {
        let windowBottomInset = view.window?.safeAreaInsets.bottom ?? 0
        let isLandscape = view.window?.windowScene?.interfaceOrientation.isLandscape ?? false
        guard isFoldablePhone,
            isLandscape,
            windowBottomInset > Self.landscapeHomeIndicatorInset + 0.5 else {
            return 0
        }
        return Self.landscapeHomeIndicatorInset
    }
    // 普通の iPhone の横向きの下の安全領域(ホームバー)
    static let landscapeHomeIndicatorInset: CGFloat = 21

    // 折りたたみの iPhone(Duo)か。Duo 向けの調整はすべてこの判定の内側に置き、普通の iPhone の表示を変えない(3570)。
    // シーンの画面は内画面を使っていても外画面(466x678)で報告されるので、どの姿勢でも短辺 466 以上になる。
    // iPad の互換モード(iPhone 専用の écritu は iPad ではこれで動く)は idiom が .phone で、画面は iPad の全幅
    // (短辺 744 以上)を返す(2786)。寸法だけだと Duo と間違えるので、実ハードウェアが iPad なら除く
    var isFoldablePhone: Bool {
        guard traitCollection.userInterfaceIdiom == .phone, !Self.isRunningOnIPadHardware else {
            return false
        }
        let bounds = view.window?.windowScene?.screen.fixedCoordinateSpace.bounds ?? UIScreen.main.bounds
        return min(bounds.width, bounds.height) >= Self.foldablePhoneShorterScreenEdge
    }
    // 普通の iPhone の短辺は 440 まで(17 Pro Max)。Duo の外画面は 466
    static let foldablePhoneShorterScreenEdge: CGFloat = 450

    // 広い横画面(iPhone Duo の内画面)か(3570)。面の縦サイズクラスの上書き・候補欄の半々と 2 列の
    // 唯一の判定。縦サイズクラスはこの VC の値(上書きはホスト側だけなので本来の値のまま)。向きは遷移先 →
    // シーンの向き → 画面の縦横比の順に決める(窓が無いあいだも決まるように)
    func isWideLandscapePhone(transitionTargetSize: CGSize? = nil) -> Bool {
        let isLandscape: Bool = {
            if let target = transitionTargetSize ?? pendingSizeTransitionTargetSize {
                let fixedBounds = view.window?.windowScene?.screen.fixedCoordinateSpace.bounds ?? UIScreen.main.bounds
                return KeyboardLayoutMetrics.isLandscapeTransitionTarget(
                    targetWidth: target.width,
                    shorterScreenEdge: min(fixedBounds.width, fixedBounds.height)
                )
            }
            if let orientation = view.window?.windowScene?.interfaceOrientation {
                return orientation.isLandscape
            }
            let screenBounds = view.window?.windowScene?.screen.bounds ?? UIScreen.main.bounds
            return screenBounds.width > screenBounds.height
        }()
        return WideLandscapeCandidateLayout.isWideLandscapePhone(
            isPhone: traitCollection.userInterfaceIdiom == .phone,
            isLandscape: isLandscape,
            verticalSizeClass: traitCollection.verticalSizeClass
        )
    }

    // 枠の外にある下端セーフエリア(ホームインジケーターの帯)。縦向きだけ、高さの表がこのぶんを
    // 引いて要求している(preferredHeight 参照)。面を組む側はこれを知らずに下の余白を足していたので、
    // 中身が枠より高くなり上へはみ出していた(3164)
    func bottomSafeAreaOutsideKeyboardFrame() -> CGFloat {
        let screenBounds = view.window?.windowScene?.screen.bounds
            ?? view.window?.bounds
            ?? UIScreen.main.bounds
        let fixedScreenBounds = view.window?.windowScene?.screen.fixedCoordinateSpace.bounds
        let shorterScreenEdge = fixedScreenBounds.map { min($0.width, $0.height) }
            ?? min(screenBounds.width, screenBounds.height)
        let isLandscape = view.window?.windowScene?.interfaceOrientation.isLandscape
            ?? (traitCollection.verticalSizeClass == .compact)
        guard !isLandscape else {
            return 0
        }
        return effectivePortraitBottomInset(for: shorterScreenEdge, isLandscapeOrientation: false)
    }

    func preferredKeyboardHeight() -> CGFloat {
        let screenBounds = view.window?.windowScene?.screen.bounds
            ?? view.window?.bounds
            ?? UIScreen.main.bounds
        // 画面の短辺は向きに依存しない値なので、回らない座標系から採る(2859)。
        // UIScreen.bounds は表示の向きに追随して回るため、回転の最中は「縦と判定して
        // いるのに 852x393」という不整合が出る(2026-09-10 実機ログ)。min を取る限り
        // 同じ値になるので今回の高さ自体は正しかったが、window.bounds への
        // フォールバックは iPad の分割表示で画面でなく窓の短辺を返す。固定座標系を優先する。
        let fixedScreenBounds = view.window?.windowScene?.screen.fixedCoordinateSpace.bounds
        let shorterScreenEdge = fixedScreenBounds.map { min($0.width, $0.height) }
            ?? min(screenBounds.width, screenBounds.height)
        let isLandscapeOrientation: Bool = {
            // サイズ遷移中は、UIKit が viewWillTransition で渡した遷移先サイズだけが
            // 一貫した根拠になる。interfaceOrientation は他のジオメトリより先に切り替わる
            // ことがあり、「縦の幅に横の高さ」という不整合を生む(2026-09-02 実機ログ)。
            if let target = pendingSizeTransitionTargetSize {
                return KeyboardLayoutMetrics.isLandscapeTransitionTarget(
                    targetWidth: target.width,
                    shorterScreenEdge: shorterScreenEdge
                )
            }

            if let orientation = view.window?.windowScene?.interfaceOrientation {
                return orientation.isLandscape
            }

            if traitCollection.verticalSizeClass == .compact {
                return true
            }

            return false
        }()

        // 実際の算出は KeyboardLayoutMetrics.preferredHeight(純粋関数)に委譲する。
        // ここは環境値を集めるだけ。横組みにするかの判定もビュー側と同じ metrics が持つ。
        let profile = portraitHeightProfile()
        let height = layoutMetrics.preferredHeight(
            KeyboardLayoutMetrics.HeightInputs(
                profile: profile,
                isLandscapeOrientation: isLandscapeOrientation,
                shorterScreenEdge: shorterScreenEdge,
                hasExpandedHeader: hasExpandedHeaderForHeight(),
                portraitBottomInset: effectivePortraitBottomInset(
                    for: shorterScreenEdge,
                    isLandscapeOrientation: isLandscapeOrientation
                ),
                usesKanaLandscapeHeightForCompactGrid: shouldUseKanaLandscapeHeightForCompactGrid()
            )
        )
        // ホスト枠の補正(3227)は縦画面だけ
        let compensated = height + (isLandscapeOrientation ? 0 : hostTopInsetCompensation)
        // 大きな画面の iPhone(Duo の内画面 669x951)を縦で使うと、キーが純正(段 71・間隔 8)より小さく、
        // 下が空いて見えた(3570)。申告を増やし、増やしたぶんを面の側で段に配る(+7×4 で 28)。
        // 窓はホストが 321pt で頭打ちにする(355 を申告しても 321)ので、中身(290+28)がそこに収まる量にとどめる。
        // 判定は窓の幅で行う。半開きで内画面を縦にしても、シーンの画面は外画面(466x678)のまま報告される(3570 の実測)。
        // 回転の最中は窓がまだ前の幅(外画面の横 678)なので、遷移先があればその幅で判定する(閉じた縦で誤って足していた)
        let referenceWidth = pendingSizeTransitionTargetSize?.width ?? view.bounds.width
        // 普通の iPhone も回転の途中は窓が横の幅(600 超)のまま残るので、Duo に限る
        let extra: CGFloat = !isLandscapeOrientation
            && isFoldablePhone
            && referenceWidth >= Self.largePhoneShorterScreenEdge
            ? Self.largePortraitExtraHeight
            : 0
        largePortraitExtraHeight = extra
        let contentHeight = height + extra
        // 面の高さ(補正を除く中身)を記録し、下端固定の高さ制約へ反映する(3265)
        if abs(hostContentHeight - contentHeight) > 0.5 {
            hostContentHeight = contentHeight
            hostContentHeightConstraint?.constant = contentHeight
            hostContentHeightConstraint?.isActive = true
        }
        let requested = compensated + extra
        logPreferredKeyboardHeightIfChanged(
            height: requested,
            profile: profile,
            isLandscapeOrientation: isLandscapeOrientation,
            screenBounds: screenBounds,
            shorterScreenEdge: shorterScreenEdge
        )
        return requested
    }

    // ホストがサードパーティーの枠に足す 17pt(統合ログ 3218: _UIKBCompatInputView が y=17、非表示の入力アシスタント領域)を
    // こちらで補って、見た目を常に「17+中身」にする(3227。ユーザ指定: 高さが変わるのは避けたい)。
    // 経路と窓の初期高さの対応(実機ログ 3222〜3226):
    //  - アプリで最初に出る回: ホストが既定 216 で枠を組んでから申告値に更新 → 窓が 852 → 216 → 申告値。17 は付かない
    //  - その枠を引き継ぐ再表示: 前の枠の高さを一度当ててから更新 → 窓が 852 → 前の高さ → 申告値。17 は付かない
    //  - 切り替え/スナップショット経由の再表示: 窓が 852 → 申告値 と直に来る。ホストが 17 を足す(Gboard も同じ)
    // なので「最初の縦画面レイアウトで窓の高さが自分の申告値と違っていたら 17 を補う」で 3 経路とも揃う。
    // 補った回は透明な 17pt の帯を上に置き(ホストの地が透ける)、高さも +17 申告する
    static let hostPlaceholderTopInset: CGFloat = 17
    // 大きな画面の iPhone(Duo の内画面、短辺 669)。普通の iPhone は 440 まで(3570)
    static let largePhoneShorterScreenEdge: CGFloat = 600
    // その縦画面で申告に足す高さ(段 +7pt×4)
    static let largePortraitExtraHeight: CGFloat = 28

    // 前の個体の消え方(3234)。開き直し(キーボードが引っ込む)は viewWillDisappear(animated: true)、切り替え(出たまま
    // 差し替え)は animated: false で来る(実機ログ 3233)。切り替えの後の再表示ではホストが 17 を足すので、窓が前の
    // 補正済みの高さを経由してきても補正しない。プロセス(=ホストアプリのセッション)単位で持つ
    enum PreviousDisappearanceKind: String {
        case unknown = "不明"
        case dismissed = "引っ込めた"
        case replaced = "差し替え"
    }
    nonisolated(unsafe) static var lastDisappearanceKind: PreviousDisappearanceKind = .unknown

    // ホスト枠 17pt を自前で補うかの判定(純関数。Tests/KeyboardControllerLifecycleTests で固定)。
    // 3264: 常に補う(縦画面は常に 中身 244+透明な帯 17=261 を申告)。Gboard と同じやり方。
    // 経緯: 3227〜3250 で「ホストが帯を付けるか」を窓の初期高さや前の個体の消え方から当てようとしたが、どれも外れる回が
    // あった。統合ログ(2026-09-28 07:43、/tmp/kb-gboard.logarchive)で、Gboard は常に 261 を申告し、開き直し 10 回以上で
    // ホストの枠は常に y=0(帯なし)。écritu の 244 は開き直しで帯なし→低く見え、帯が残ったのも 244 のときだけ(07:42:49)。
    // 当てにいかず Gboard と同じ申告にして、ホストの扱いを Gboard と揃える
    static func shouldCompensateHostTopInset(
        initialHeight: CGFloat,
        requestedHeight: CGFloat,
        previousDisappearance: PreviousDisappearanceKind
    ) -> Bool {
        true
    }

    func recordDisappearanceKindIfNeeded(animated: Bool) {
        // 最初の viewWillDisappear(窓がまだある)だけを見る。引っ込めた後に窓が外れてから 2 回目が animated=false で来る
        guard !disappearanceKindRecorded, view.window != nil else {
            return
        }
        disappearanceKindRecorded = true
        Self.lastDisappearanceKind = animated ? .dismissed : .replaced
    }


    func resolveHostTopInsetCompensationFromLayoutIfNeeded() {
        guard !hostTopInsetCompensationResolved, let window = view.window else {
            return
        }
        let isLandscape = window.windowScene?.interfaceOrientation.isLandscape
            ?? (traitCollection.verticalSizeClass == .compact)
        guard !isLandscape else {
            // 横画面は補わない(viewDidLoad で縦と見なして入れた値を戻す)。判定済みにはしない: 横で出てから縦に回したとき、
            // ここで判定済みにすると縦でも補正なし(244)のままになり、窓の上の 17pt にホストの本文が透けていた
            // (メッセージで横→縦、実機ログ 2026-12-15 14:45。4140、ユーザ報告)。縦の最初のレイアウトで改めて判定する
            if hostTopInsetCompensation != 0 {
                hostTopInsetCompensation = 0
                hostTopConstraint?.constant = Self.hostTopOverlapForCompensation
                updateBackgroundGradientAppearance()
            }
            return
        }
        let screenBounds = window.windowScene?.screen.bounds ?? UIScreen.main.bounds
        let screenHeight = max(screenBounds.width, screenBounds.height)
        let height = view.bounds.height
        // 表示前は窓が画面全体の寸法のまま(高さ実寸の 852)。実枠が来るまで待つ
        guard height > 0, height < screenHeight - 1 else {
            return
        }
        hostTopInsetCompensationResolved = true
        let requested = preferredKeyboardHeight()
        // 判定の規則は shouldCompensateHostTopInset のコメント参照(3227/3234/3239/3248)
        let compensates = Self.shouldCompensateHostTopInset(
            initialHeight: height,
            requestedHeight: requested,
            previousDisappearance: Self.lastDisappearanceKind
        )
        hostTopInsetCompensation = compensates ? Self.hostPlaceholderTopInset : 0
        if compensates {
            hostTopConstraint?.constant = Self.hostTopOverlapForCompensation + hostTopInsetCompensation
            updateBackgroundGradientAppearance()
        }
        appendKeyboardDiagnosticsLog(
            "ホスト枠の補正 \(compensates ? "+17pt" : "なし") 窓の初期高さ=\(Int(height)) 申告=\(Int(requested)) 前の消え方=\(Self.lastDisappearanceKind.rawValue)",
            critical: true
        )
        // 消え方は 1 回ぶんだけ有効。次の個体は自分の直前の個体の消え方で判断する
        Self.lastDisappearanceKind = .unknown
    }

    // 高さ要求が変わったときだけ critical で残す。メッセージ.app で回転を挟むと
    // ホスト側の placeholder / compat view / tracking の3値が食い違ったまま固定され、
    // 会話の最終行が入力欄の下に潜り込む症状が出る(2026-09-01 実機再現)。統合ログには
    // écritu が何ptを要求したかが残らず突き合わせができなかったため、ここで記録する。
    // 毎フレーム呼ばれる経路なので、変化時のみ・1行だけに絞る。
    private func logPreferredKeyboardHeightIfChanged(
        height: CGFloat,
        profile: PortraitHeightProfile,
        isLandscapeOrientation: Bool,
        screenBounds: CGRect,
        shorterScreenEdge: CGFloat
    ) {
        let rounded = (height * 2).rounded() / 2
        guard abs(rounded - lastLoggedPreferredKeyboardHeight) > 0.5
            || lastLoggedPreferredKeyboardHeightIsLandscape != isLandscapeOrientation else {
            return
        }
        lastLoggedPreferredKeyboardHeight = rounded
        lastLoggedPreferredKeyboardHeightIsLandscape = isLandscapeOrientation
        let orientation = isLandscapeOrientation ? "横" : "縦"
        // 実測の画面寸法は回転の途中で向きと食い違う。短辺は固定座標系から採るので影響を
        // 受けないが、食い違い自体が遷移中かどうかの手掛かりになるので両方残す(2859)
        let liveIsLandscape = screenBounds.width > screenBounds.height
        let inconsistency = liveIsLandscape == isLandscapeOrientation ? "" : "(向きと不一致)"
        appendKeyboardDiagnosticsLog(
            "高さ要求 \(rounded)pt profile=\(profile) \(orientation)"
                + " 短辺=\(Int(shorterScreenEdge))"
                + " 画面=\(Int(screenBounds.width))x\(Int(screenBounds.height))\(inconsistency)"
                + " 下端インセット=\(Int(view.window?.safeAreaInsets.bottom ?? 0))",
            critical: true
        )
    }

    // 候補欄の上の余白が時々消える件(3141)。要求値と実寸の食い違いが疑わしいので、
    // 食い違いが出た/消えた瞬間だけ 1 行残す。毎フレーム呼ばれる経路なので閾値と重複抑止を置く
    func logKeyboardHeightMismatchIfChanged() {
        // 表示前(viewWillAppear 未到達)は view が画面全体の寸法のままなので見ない。
        // 実測で毎回 610pt の食い違いとして出ていた(3143)
        guard !isAwaitingInitialHeightSettle, view.window != nil, view.superview != nil else {
            return
        }
        let expected = keyboardHeightConstraint?.constant ?? effectivePreferredKeyboardHeight()
        let actual = view.bounds.height
        guard expected > 0, actual > 0 else {
            return
        }
        let gap = ((actual - expected) * 2).rounded() / 2
        let previousGap = lastLoggedKeyboardHeightMismatch
        guard abs(gap - previousGap) > 0.5 else {
            return
        }
        lastLoggedKeyboardHeightMismatch = gap
        if abs(gap) <= 0.5 {
            keyboardHeightRetryCount = 0
        }
        // 一致し続けている間は無言。ずれた瞬間と、ずれが解消した瞬間だけ残す
        guard abs(gap) > 0.5 || abs(previousGap) > 0.5 else {
            return
        }
        let hostHeight = hostingController?.view.bounds.height ?? -1
        // 制約に入れた値も添える(3156)。横画面で面を切り替えたとき、要求 188 に対して実寸が
        // 176 のままだった。こちらが制約を更新できていないのか、ホストが拒んでいるのかを分ける
        let equalConstant = keyboardHeightConstraint.map { Int($0.constant) } ?? -1
        let maxConstant = keyboardMaxHeightConstraint.map { Int($0.constant) } ?? -1
        appendKeyboardDiagnosticsLog(
            "高さ実寸 差=\(gap)pt 要求=\(Int(expected)) view=\(Int(actual)) 面=\(Int(hostHeight))"
                + " 制約=\(equalConstant)/上限\(maxConstant)"
                + " 下端インセット view=\(Int(view.safeAreaInsets.bottom))"
                + "/窓=\(Int(view.window?.safeAreaInsets.bottom ?? 0))"
                + "/inputView=\(Int(inputView?.safeAreaInsets.bottom ?? 0))"
                + " モード=\(currentInputMode)",
            critical: true
        )
        requestKeyboardHeightAgainIfShrunk(expected: expected, actual: actual)
    }

    // 横画面で面を切り替えると、制約に 188 を入れてもホストが枠を 176 のままにすることがある
    // (実機実測 3156: 回転直後の 1 回目で再現。2 回目以降は 29ms で追随する)。中身は
    // 188 前提で組まれるので上下が切れる。ホストにもう一度要求を届けるため、制約の値を
    // 一瞬だけ 0.5pt ずらして戻し、レイアウトをやり直させる。効かないときのために回数を区切る(3158)
    func requestKeyboardHeightAgainIfShrunk(expected: CGFloat, actual: CGFloat) {
        guard actual + 0.5 < expected,
            keyboardHeightRetryCount < Self.keyboardHeightRetryLimit,
            let constraint = keyboardHeightConstraint else {
            return
        }
        keyboardHeightRetryCount += 1
        let attempt = keyboardHeightRetryCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, let sizingView = self.inputView ?? self.view else {
                return
            }
            let target = constraint.constant
            guard self.view.bounds.height + 0.5 < target else {
                return
            }
            self.appendKeyboardDiagnosticsLog(
                "高さの再要求 \(attempt)回目 要求=\(Int(target)) view=\(Int(self.view.bounds.height))",
                critical: true
            )
            UIView.performWithoutAnimation {
                constraint.constant = target + 0.5
                self.keyboardMaxHeightConstraint?.constant = target + 0.5
                sizingView.layoutIfNeeded()
                constraint.constant = target
                self.keyboardMaxHeightConstraint?.constant = target
                self.synchronizePreferredContentSize(height: target)
                sizingView.layoutIfNeeded()
                self.view.superview?.layoutIfNeeded()
            }
        }
    }

    // 横画面のホストは「その表示で一度も使っていない高さ」へは枠を広げない(3156-3159 の実測。
    // かな 176 で開くと、記号 188 を要求しても 176 のままで上下が切れる。縮める方向は常に通る)。
    // 最初の 1 回だけ、その向きで使いうる最大の高さを通しておけば、あとは縮小だけで済む(3160)
    func maximumKeyboardHeightForCurrentOrientation() -> CGFloat {
        let base = effectivePreferredKeyboardHeight()
        let screenBounds = view.window?.windowScene?.screen.bounds
            ?? view.window?.bounds
            ?? UIScreen.main.bounds
        let fixedScreenBounds = view.window?.windowScene?.screen.fixedCoordinateSpace.bounds
        let shorterScreenEdge = fixedScreenBounds.map { min($0.width, $0.height) }
            ?? min(screenBounds.width, screenBounds.height)
        // 回転の最中は interfaceOrientation がまだ古い。遷移先のサイズがあればそちらを信じる(3162)
        let isLandscape: Bool = {
            if let target = pendingSizeTransitionTargetSize {
                return KeyboardLayoutMetrics.isLandscapeTransitionTarget(
                    targetWidth: target.width,
                    shorterScreenEdge: shorterScreenEdge
                )
            }
            return view.window?.windowScene?.interfaceOrientation.isLandscape
                ?? (traitCollection.verticalSizeClass == .compact)
        }()
        let bottomInset = effectivePortraitBottomInset(
            for: shorterScreenEdge,
            isLandscapeOrientation: isLandscape
        )
        var maxHeight = base
        // 書式化は高さ計算では emoji プロファイルに写す(portraitHeightProfile 参照)ので、
        // ここでも実際に使う集合だけを見る。入れると縦画面で 333pt という使わない値になり、
        // ホストに丸ごと無視されていた(3160 の実測)
        for profile in PortraitHeightProfile.allCases where profile != .formattedNumber {
            let height = layoutMetrics.preferredHeight(
                KeyboardLayoutMetrics.HeightInputs(
                    profile: profile,
                    isLandscapeOrientation: isLandscape,
                    shorterScreenEdge: shorterScreenEdge,
                    hasExpandedHeader: true,
                    portraitBottomInset: bottomInset,
                    usesKanaLandscapeHeightForCompactGrid: false
                )
            )
            maxHeight = max(maxHeight, height)
        }
        return maxHeight
    }

    // この向きで使いうる最大の高さを、向きごとに一度だけ通す(定義コメント参照。3160)。
    // 直後の更新が本来の高さへ縮める。表示は高さが落ち着くまで隠しているので(3100)一瞬の高さは見えない
    func primeMaximumKeyboardHeightIfNeeded(on sizingView: UIView, currentHeight: CGFloat) {
        guard !didPrimeMaximumKeyboardHeight else {
            return
        }
        didPrimeMaximumKeyboardHeight = true
        let primeHeight = maximumKeyboardHeightForCurrentOrientation()
        guard primeHeight > currentHeight + 0.5 else {
            return
        }
        appendKeyboardDiagnosticsLog(
            "高さの先出し \(Int(primeHeight))pt(この向きの最大。本来は \(Int(currentHeight))pt)",
            critical: true
        )
        UIView.performWithoutAnimation {
            if let keyboardMaxHeightConstraint {
                keyboardMaxHeightConstraint.constant = primeHeight
            } else {
                let maxConstraint = sizingView.heightAnchor.constraint(lessThanOrEqualToConstant: primeHeight)
                maxConstraint.priority = .required
                maxConstraint.isActive = true
                keyboardMaxHeightConstraint = maxConstraint
            }
            if let keyboardHeightConstraint {
                keyboardHeightConstraint.constant = primeHeight
            } else {
                let constraint = sizingView.heightAnchor.constraint(equalToConstant: primeHeight)
                constraint.priority = .required
                constraint.isActive = true
                keyboardHeightConstraint = constraint
            }
            synchronizePreferredContentSize(height: primeHeight)
            sizingView.layoutIfNeeded()
            view.superview?.layoutIfNeeded()
        }
    }

    func installKeyboardHeightConstraintIfNeeded() {
        let initialHeight = effectivePreferredKeyboardHeight()
        synchronizePreferredContentSize(height: initialHeight)
        guard let sizingView = inputView ?? view else {
            return
        }

        migrateKeyboardConstraintsIfNeeded(to: sizingView)

        primeMaximumKeyboardHeightIfNeeded(on: sizingView, currentHeight: initialHeight)

        if let keyboardMaxHeightConstraint {
            if abs(keyboardMaxHeightConstraint.constant - initialHeight) > 0.5 {
                keyboardMaxHeightConstraint.constant = initialHeight
            }
        } else {
            let maxConstraint = sizingView.heightAnchor.constraint(
                lessThanOrEqualToConstant: initialHeight
            )
            maxConstraint.priority = .required
            maxConstraint.isActive = true
            keyboardMaxHeightConstraint = maxConstraint
        }

        guard keyboardHeightConstraint == nil else {
            return
        }

        let constraint = sizingView.heightAnchor.constraint(
            equalToConstant: initialHeight
        )
        constraint.priority = .required
        constraint.isActive = true
        keyboardHeightConstraint = constraint
    }

    func updateKeyboardHeightIfNeeded() {
        guard let sizingView = inputView ?? view else {
            return
        }

        migrateKeyboardConstraintsIfNeeded(to: sizingView)

        guard let keyboardHeightConstraint else {
            installKeyboardHeightConstraintIfNeeded()
            return
        }

        let nextHeight = effectivePreferredKeyboardHeight()
        primeMaximumKeyboardHeightIfNeeded(on: sizingView, currentHeight: nextHeight)
        synchronizePreferredContentSize(height: nextHeight)

        let needsEqualHeightUpdate = abs(keyboardHeightConstraint.constant - nextHeight) > 0.5
        let needsMaxHeightUpdate = {
            guard let keyboardMaxHeightConstraint else {
                return false
            }

            return abs(keyboardMaxHeightConstraint.constant - nextHeight) > 0.5
        }()

        guard needsEqualHeightUpdate || needsMaxHeightUpdate else {
            return
        }

        UIView.performWithoutAnimation {
            if needsMaxHeightUpdate {
                keyboardMaxHeightConstraint?.constant = nextHeight
            }

            if needsEqualHeightUpdate {
                keyboardHeightConstraint.constant = nextHeight
            }

            view.layoutIfNeeded()
            inputView?.layoutIfNeeded()
            view.superview?.layoutIfNeeded()
        }
    }
}
