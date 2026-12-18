import XCTest
import Combine
import SwiftUI
import UIKit
@testable import EcrituConversion

// 寸法・位置の端末別分岐(KeyboardLayoutMetrics)の回帰テスト(2609)。
//
// このテストの主目的は **iPhone の値を1ptも動かさないこと** の保証。
// iPad 側を調整するときは .pad だけを触り、ここが緑のままであることを確認する。
final class KeyboardLayoutMetricsTests: XCTestCase {
    private let allProfiles: [KeyboardViewController.PortraitHeightProfile] = [
        .kanaThreeByThree, .compactGrid, .compactActionRow, .kanaFiveByTwo, .emoji, .formattedNumber
    ]

    private func inputs(
        _ profile: KeyboardViewController.PortraitHeightProfile,
        landscape: Bool,
        shorterScreenEdge: CGFloat,
        bottomInset: CGFloat,
        hasExpandedHeader: Bool = false,
        usesKanaLandscapeHeightForCompactGrid: Bool = false
    ) -> KeyboardLayoutMetrics.HeightInputs {
        KeyboardLayoutMetrics.HeightInputs(
            profile: profile,
            isLandscapeOrientation: landscape,
            shorterScreenEdge: shorterScreenEdge,
            hasExpandedHeader: hasExpandedHeader,
            portraitBottomInset: bottomInset,
            usesKanaLandscapeHeightForCompactGrid: usesKanaLandscapeHeightForCompactGrid
        )
    }

    // MARK: - iPhone(リファクタ前の実装が返していた値をそのまま固定する。3216 で +21、3219 で +13=255pt に)

    func testPhonePortraitHeightsAreUnchanged() {
        let metrics = KeyboardLayoutMetrics.phone
        let expected: [KeyboardViewController.PortraitHeightProfile: CGFloat] = [
            .kanaThreeByThree: 244,
            .compactGrid: 244,
            .compactActionRow: 244,
            .kanaFiveByTwo: 244,
            .emoji: 244,
            .formattedNumber: 334
        ]

        for profile in allProfiles {
            let height = metrics.preferredHeight(
                inputs(profile, landscape: false, shorterScreenEdge: 393, bottomInset: 34)
            )
            XCTAssertEqual(height, expected[profile], "profile=\(profile)")
        }
    }

    func testPhoneLandscapeHeightsAreUnchanged() {
        let metrics = KeyboardLayoutMetrics.phone
        let expected: [KeyboardViewController.PortraitHeightProfile: CGFloat] = [
            .kanaThreeByThree: 188,
            .compactGrid: 188,
            .compactActionRow: 188,
            .kanaFiveByTwo: 188,
            .emoji: 188,
            .formattedNumber: 230
        ]

        for profile in allProfiles {
            let height = metrics.preferredHeight(
                inputs(profile, landscape: true, shorterScreenEdge: 393, bottomInset: 34)
            )
            XCTAssertEqual(height, expected[profile], "profile=\(profile)")
        }
    }

    // 数字/ラテンフリックの compactGrid はかなと同じ横組み高さに揃える。3175 で横画面は
    // 全ての面を同じ高さ(188pt)にしたので、揃え先もその値になる
    func testPhoneLandscapeCompactGridFollowsKanaWhenRequested() {
        let metrics = KeyboardLayoutMetrics.phone
        let height = metrics.preferredHeight(
            inputs(
                .compactGrid,
                landscape: true,
                shorterScreenEdge: 393,
                bottomInset: 34,
                usesKanaLandscapeHeightForCompactGrid: true
            )
        )
        XCTAssertEqual(height, 188)
    }

    func testPhoneStillUsesCompactLandscapeLayout() {
        XCTAssertTrue(KeyboardLayoutMetrics.phone.allowsCompactLandscapeLayout)
        XCTAssertTrue(
            KeyboardLayoutMetrics.phone.usesCompactLandscapeLayout(isLandscapeOrientation: true)
        )
        XCTAssertFalse(
            KeyboardLayoutMetrics.phone.usesCompactLandscapeLayout(isLandscapeOrientation: false)
        )
    }

    // 横組みの詰めた余白は iPhone だけのもの。
    func testPhoneLandscapeFrameIsCompact() {
        let metrics = KeyboardLayoutMetrics.phone
        let landscape = metrics.frame(usesCompactLandscapeLayout: true)
        XCTAssertEqual(landscape.rowSpacing, 4)
        XCTAssertEqual(landscape.bottomPadding, 4)
        XCTAssertEqual(landscape.actionKeyHeight, 34)
        let portrait = metrics.frame(usesCompactLandscapeLayout: false)
        XCTAssertEqual(portrait.rowSpacing, 6)
        XCTAssertEqual(portrait.bottomPadding, 20)
        XCTAssertEqual(portrait.actionKeyHeight, 42)
    }

    // MARK: - iPad(下段見切れの再発防止)

    // iPad は横画面でも段を詰めない。ビュー側の isLandscapeLayout も常に false になる。
    func testPadNeverUsesCompactLandscapeLayout() {
        XCTAssertFalse(KeyboardLayoutMetrics.pad.allowsCompactLandscapeLayout)
        XCTAssertFalse(
            KeyboardLayoutMetrics.pad.usesCompactLandscapeLayout(isLandscapeOrientation: true)
        )
    }

    // 本題: iPad の横画面は縦画面とまったく同じ高さになる。
    // 以前は横画面だけ横組みの枠(約190pt)に切り替わり、縦組みで描かれた下段が見切れていた。
    func testPadLandscapeHeightMatchesPortrait() {
        let metrics = KeyboardLayoutMetrics.pad
        // iPad mini 6 は 744x1133pt。短辺は向きに依らず 744。
        for profile in allProfiles {
            let portrait = metrics.preferredHeight(
                inputs(profile, landscape: false, shorterScreenEdge: 744, bottomInset: 20)
            )
            let landscape = metrics.preferredHeight(
                inputs(profile, landscape: true, shorterScreenEdge: 744, bottomInset: 20)
            )
            XCTAssertEqual(portrait, landscape, "profile=\(profile)")
        }
    }

    // 割り当てる枠が、実際に描かれる縦組みの中身より低くならないこと(=見切れない)。
    func testPadHeightCoversPortraitContent() {
        let metrics = KeyboardLayoutMetrics.pad
        for profile in allProfiles {
            let allocated = metrics.preferredHeight(
                inputs(profile, landscape: true, shorterScreenEdge: 744, bottomInset: 20)
            )
            let content = metrics.basePortraitHeight(profile: profile, hasExpandedHeader: false)
            XCTAssertGreaterThanOrEqual(allocated, content, "profile=\(profile) allocated=\(allocated) content=\(content)")
        }
    }

    // リファクタ前の iPad 縦画面(=正常だった側)の値を維持していること。
    func testPadPortraitHeightsAreUnchanged() {
        let metrics = KeyboardLayoutMetrics.pad
        let expected: [KeyboardViewController.PortraitHeightProfile: CGFloat] = [
            // 3219 の +13 を iPad にも一律に
            .kanaThreeByThree: 275,
            .compactGrid: 254,
            .compactActionRow: 262,
            .kanaFiveByTwo: 274,
            .emoji: 275,
            .formattedNumber: 342
        ]

        for profile in allProfiles {
            let height = metrics.preferredHeight(
                inputs(profile, landscape: false, shorterScreenEdge: 744, bottomInset: 20)
            )
            XCTAssertEqual(height, expected[profile], "profile=\(profile)")
        }
    }

    // 回転中の向き判定(2026-09-02)。viewWillTransition が渡す遷移先サイズの幅を画面短辺と
    // 比べて決める。キーボードのビューは常に横長なので size 自身の縦横比では判定できない。
    // これが無いと遷移中の interfaceOrientation(他のジオメトリより先に切り替わる)を信じ、
    // 「縦の幅393に横の高さ176」という不整合な高さをホストへ publish していた。
    func testLandscapeTransitionTargetDetection() {
        // iPhone 15: 短辺393。縦の遷移先は幅393、横の遷移先は幅852。
        XCTAssertFalse(
            KeyboardLayoutMetrics.isLandscapeTransitionTarget(targetWidth: 393, shorterScreenEdge: 393)
        )
        XCTAssertTrue(
            KeyboardLayoutMetrics.isLandscapeTransitionTarget(targetWidth: 852, shorterScreenEdge: 393)
        )
        // iPad(短辺744)でも同じ規則で判定できること
        XCTAssertFalse(
            KeyboardLayoutMetrics.isLandscapeTransitionTarget(targetWidth: 744, shorterScreenEdge: 744)
        )
        XCTAssertTrue(
            KeyboardLayoutMetrics.isLandscapeTransitionTarget(targetWidth: 1133, shorterScreenEdge: 744)
        )
        // 端数のゆらぎ(±0.5pt)を横向きと誤判定しないこと
        XCTAssertFalse(
            KeyboardLayoutMetrics.isLandscapeTransitionTarget(targetWidth: 393.4, shorterScreenEdge: 393)
        )
    }

    // 回転中にセーフエリアの横向き値(21)を縦の値としてキャッシュしていた(ユーザ報告 2855)。
    // 実機ログ: 縦→横 の途中で「高さ要求 255pt 縦 下端インセット=21」を publish し、その 21 が
    // キャッシュされて次の 横→縦 でも 255pt(正しくは 242pt)を要求 → ホストの入力欄が隠れた。
    // 縦 34 / 横 21 なので、ホームインジケーターのある iPhone では 30 未満を縦の値として採用しない
    func testPortraitBottomInsetRejectsLandscapeValue() {
        XCTAssertTrue(KeyboardLayoutMetrics.isPlausiblePortraitBottomInset(34, shorterScreenEdge: 393, isPhone: true))
        XCTAssertFalse(KeyboardLayoutMetrics.isPlausiblePortraitBottomInset(21, shorterScreenEdge: 393, isPhone: true))
        // 短辺が小さい端末と iPad は実測値をそのまま信じる(ホームインジケーターの有無が違う)
        XCTAssertTrue(KeyboardLayoutMetrics.isPlausiblePortraitBottomInset(21, shorterScreenEdge: 320, isPhone: true))
        XCTAssertTrue(KeyboardLayoutMetrics.isPlausiblePortraitBottomInset(20, shorterScreenEdge: 834, isPhone: false))
    }

    // テスター報告(iPhone SE 第 3 世代 ×2、3087): 実測インセットが 0 のとき幅 375 以上の iPhone を
    // 一律ホームインジケーター機とみなして 34 を引いていたため、高さ要求が約 30pt 足りず候補欄の上が欠けた。
    // ホームボタン機(375×667、414×736)は縦横比 1.78 なので除き、mini(375×812)などは従来どおり 34 を仮定する
    func testHomeIndicatorAssumptionExcludesHomeButtonPhones() {
        XCTAssertFalse(KeyboardLayoutMetrics.assumesHomeIndicator(shorterScreenEdge: 375, longerScreenEdge: 667, isPhone: true))
        XCTAssertFalse(KeyboardLayoutMetrics.assumesHomeIndicator(shorterScreenEdge: 414, longerScreenEdge: 736, isPhone: true))
        XCTAssertTrue(KeyboardLayoutMetrics.assumesHomeIndicator(shorterScreenEdge: 375, longerScreenEdge: 812, isPhone: true))
        XCTAssertTrue(KeyboardLayoutMetrics.assumesHomeIndicator(shorterScreenEdge: 393, longerScreenEdge: 852, isPhone: true))
        XCTAssertTrue(KeyboardLayoutMetrics.assumesHomeIndicator(shorterScreenEdge: 440, longerScreenEdge: 956, isPhone: true))
        // 短辺 320(SE 第 1 世代)と iPad は従来どおり 0
        XCTAssertFalse(KeyboardLayoutMetrics.assumesHomeIndicator(shorterScreenEdge: 320, longerScreenEdge: 568, isPhone: true))
        XCTAssertFalse(KeyboardLayoutMetrics.assumesHomeIndicator(shorterScreenEdge: 834, longerScreenEdge: 1194, isPhone: false))
    }
}

// 縦向き QWERTY/AZERTY の下段にアポストロフィーのキーを足しても(3512)、削除キーの幅は足す前と同じで、
// 幅の合計は段の幅に収まり、ラテン文字は 3pt 程度しか狭くならないこと
extension KeyboardLayoutMetricsTests {
    func testPortraitLatinBottomRowApostropheKeepsDeleteWidth() {
        let spacing: CGFloat = 6
        let rowWidth: CGFloat = 381

        // QWERTY: アポストロフィーは中段右端(3515)なので、下段(シフト+7 字+削除、余白 29)は足す前のまま
        let qwerty = KeyboardRootView.portraitLatinBottomRowKeyMetrics(
            availableRowWidth: rowWidth, spacing: spacing, slackWidth: 29, letterCount: 7, includesApostrophe: false)
        let previousQwertyLetter = (rowWidth - 29 - spacing * 8) / 9
        XCTAssertEqual(qwerty.letter, previousQwertyLetter, accuracy: 0.01)
        XCTAssertEqual(qwerty.delete, previousQwertyLetter + 29 / 2, accuracy: 0.01)
        XCTAssertEqual(qwerty.shift, qwerty.delete, accuracy: 0.01)
        XCTAssertEqual(qwerty.apostrophe, 0)
        XCTAssertEqual(qwerty.shift + qwerty.letter * 7 + qwerty.delete + spacing * 8, rowWidth, accuracy: 0.01)
        // 中段(9 字)の右端に半分幅のアポストロフィー。ラテン文字は上段(10 字)より広いまま
        let middleApostrophe = KeyboardRootView.portraitQwertyMiddleRowApostropheWidth(
            availableRowWidth: rowWidth, spacing: spacing, letterCount: 9)
        let middleLetter = (rowWidth - middleApostrophe - spacing * 9) / 9
        XCTAssertEqual(middleApostrophe, middleLetter / 2, accuracy: 0.01)
        XCTAssertGreaterThan(middleLetter, (rowWidth - spacing * 9) / 10, "中段 \(middleLetter) は上段より広い")

        // AZERTY: ラテン文字 6 字、余白なし。以前は シフト+6 字+削除 の 8 キーが等幅
        let azerty = KeyboardRootView.portraitLatinBottomRowKeyMetrics(
            availableRowWidth: rowWidth, spacing: spacing, slackWidth: 0, letterCount: 6, includesApostrophe: true)
        let previousAzertyKey = (rowWidth - spacing * 7) / 8
        XCTAssertEqual(azerty.delete, previousAzertyKey, accuracy: 0.01)
        XCTAssertEqual(azerty.shift, previousAzertyKey, accuracy: 0.01)
        XCTAssertEqual(azerty.apostrophe, azerty.letter / 2, accuracy: 0.01)
        XCTAssertEqual(
            azerty.shift + azerty.letter * 6 + azerty.apostrophe + azerty.delete + spacing * 8,
            rowWidth, accuracy: 0.01)
        // AZERTY は分け合うラテン文字が 6 字なので 1 字あたり 4.2pt(QWERTY は 3.1pt)。シフトと削除は縮めない(3514)
        XCTAssertGreaterThan(azerty.letter, previousAzertyKey - 4.5, "ラテン文字の幅 \(azerty.letter) ← \(previousAzertyKey)")
    }
}

// 押している間の吹き出し(白・太字・rounded・緑のカプセル)が、半幅のアポストロフィーのキー(約 15pt)の中でも
// 字を描くこと(3516)。ZStack がキーの幅を提案するので、fixedSize が無いと字の取り分が負になり緑の丸だけになる
// (実機の報告 3514〜3515。48pt に大きくしても空のままだった)。白い画素の数で判定する
extension KeyboardLayoutMetricsTests {
    @MainActor
    private func whitePixelCount(previewText: String, keyWidth: CGFloat, fixedSize: Bool) -> Int? {
        let text = Text(previewText)
            .font(.system(size: 24, weight: .bold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .allowsTightening(true)
        let capsule = Group {
            if fixedSize {
                text.fixedSize()
            } else {
                text
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.green))
        let view = ZStack {
            Color.blue
            capsule
        }
        .frame(width: keyWidth, height: 44)
        .padding(30)
        .background(Color.gray)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage else {
            return nil
        }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(
            data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var white = 0
        for i in stride(from: 0, to: data.count, by: 4)
        where data[i] > 240 && data[i + 1] > 240 && data[i + 2] > 240 && data[i + 3] > 200 {
            white += 1
        }
        return white
    }

    @MainActor
    func testApostrophePreviewRendersInsideHalfWidthKey() {
        let narrowKeyWidth: CGFloat = 15
        guard let without = whitePixelCount(previewText: "’", keyWidth: narrowKeyWidth, fixedSize: false),
            let with = whitePixelCount(previewText: "’", keyWidth: narrowKeyWidth, fixedSize: true),
            let wideKey = whitePixelCount(previewText: "ゐ", keyWidth: 60, fixedSize: true) else {
            XCTFail("render failed")
            return
        }
        print("PREVIEW narrow fixedSize=0: \(without) / fixedSize=1: \(with) / wide ゐ: \(wideKey)")
        XCTAssertEqual(without, 0, "fixedSize 無しでは字が描かれない(この前提が変わったら FlickKeyView の注記を見直す)")
        XCTAssertGreaterThan(with, 10, "fixedSize ありなら半幅のキーでも ’ が描かれる")
        XCTAssertGreaterThan(wideKey, 100, "広いキーの通常の字も描かれる")
    }
}

// 生タッチ駆動の長押し(RawTouchLongPress 3516)の状態機械。枠の登録→触れた位置のキー→0.35 秒で起動→
// 動き/離しの合図、離すのが早ければ起動しない、生タッチ側で確定した印は 1 回だけ取れる
extension KeyboardLayoutMetricsTests {
    @MainActor
    private func collectRawLongPressEvents(
        timeout: TimeInterval,
        _ body: () -> Void
    ) -> [RawTouchLongPress.Event] {
        var received: [RawTouchLongPress.Event] = []
        let subscription = RawTouchLongPress.events.sink { received.append($0) }
        body()
        let waiter = expectation(description: "raw long press")
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { waiter.fulfill() }
        wait(for: [waiter], timeout: timeout + 2)
        subscription.cancel()
        return received
    }

    @MainActor
    func testRawTouchLongPressActivatesAfterDelayAndFollowsTheFinger() {
        RawTouchLongPress.resetForTesting()
        defer { RawTouchLongPress.resetForTesting() }
        RawTouchLongPress.register(keyID: "c", frame: CGRect(x: 100, y: 150, width: 30, height: 44))
        RawTouchLongPress.register(keyID: "v", frame: CGRect(x: 136, y: 150, width: 30, height: 44))
        XCTAssertEqual(RawTouchLongPress.registeredKeyCount, 2)

        let touch = ObjectIdentifier(NSObject())
        let events = collectRawLongPressEvents(timeout: RawTouchLongPress.delay + 0.25) {
            RawTouchLongPress.touchBegan(id: touch, at: CGPoint(x: 110, y: 170))
            RawTouchLongPress.touchMoved(id: touch, to: CGPoint(x: 112, y: 170))  // 起動前の動きは流さない
            DispatchQueue.main.asyncAfter(deadline: .now() + RawTouchLongPress.delay + 0.1) {
                RawTouchLongPress.touchMoved(id: touch, to: CGPoint(x: 150, y: 170))
                RawTouchLongPress.touchEnded(id: touch, at: CGPoint(x: 152, y: 170), cancelled: false)
            }
        }
        XCTAssertEqual(events.map(\.kind), [.activate, .move, .end])
        XCTAssertEqual(events.map(\.keyID), ["c", "c", "c"], "起動したキーに付いて行く(隣の v に入っても変えない)")
        XCTAssertEqual(events.map(\.globalX), [112, 150, 152])

        XCTAssertFalse(RawTouchLongPress.takeConsumed(keyID: "c"))
        RawTouchLongPress.noteConsumed(keyID: "c")
        XCTAssertFalse(RawTouchLongPress.takeConsumed(keyID: "v"))
        XCTAssertTrue(RawTouchLongPress.takeConsumed(keyID: "c"))
        XCTAssertFalse(RawTouchLongPress.takeConsumed(keyID: "c"), "印は 1 回だけ")
    }

    // 3992(テスター報告 3991): 隠れたときに力ずくで外した面の削除キーの枠が残り、新しい面の削除キーと重なって合図を奪った。
    // 新しい面を組み立てる前に枠を全部捨てれば、合図は新しい面の削除キーへ流れる
    @MainActor
    func testRawTouchPressGoesToTheNewFaceAfterClearingRegistrations() {
        RawTouchLongPress.resetForTesting()
        defer { RawTouchLongPress.resetForTesting() }
        let deleteFrame = CGRect(x: 300, y: 100, width: 80, height: 50)
        RawTouchLongPress.register(keyID: "⌫ 古い面", frame: deleteFrame, firesOnTouchDown: true)

        RawTouchLongPress.clearRegistrations()
        XCTAssertEqual(RawTouchLongPress.registeredKeyCount, 0)
        RawTouchLongPress.register(keyID: "⌫ kana", frame: deleteFrame, firesOnTouchDown: true)

        let touch = ObjectIdentifier(NSObject())
        let events = collectRawLongPressEvents(timeout: 0.1) {
            RawTouchLongPress.touchBegan(id: touch, at: CGPoint(x: 340, y: 120))
            RawTouchLongPress.touchEnded(id: touch, at: CGPoint(x: 340, y: 120), cancelled: false)
        }
        XCTAssertEqual(events.map(\.kind), [.press, .end])
        XCTAssertEqual(events.map(\.keyID), ["⌫ kana", "⌫ kana"])
        XCTAssertEqual(RawTouchLongPress.lastPressTouchKeyID, "⌫ kana")
    }

    // 3993: 枠の表は個体ごと。隠れた個体(A)の別の面の枠は、見えている個体(B)の削除キーの合図を奪わない。
    // A がまた見えたら、A が前に登録した枠がそのまま効く(登録し直しを待たない)。合図には流したときの個体が付く
    @MainActor
    func testRawTouchRegistrationsAreScopedPerKeyboardInstance() {
        RawTouchLongPress.resetForTesting()
        defer { RawTouchLongPress.resetForTesting() }
        let a = NSObject(), b = NSObject()
        let ownerA = ObjectIdentifier(a), ownerB = ObjectIdentifier(b)
        let deleteFrame = CGRect(x: 300, y: 100, width: 80, height: 50)
        let point = CGPoint(x: 340, y: 120)

        RawTouchLongPress.activate(owner: ownerA)
        RawTouchLongPress.register(keyID: "⌫ number", frame: deleteFrame, firesOnTouchDown: true)
        // B が組み立てられて見える。A は隠れただけで枠を外していない
        RawTouchLongPress.activate(owner: ownerB)
        RawTouchLongPress.clearRegistrations(owner: .some(ownerB))
        RawTouchLongPress.register(keyID: "⌫ kana", frame: deleteFrame, firesOnTouchDown: true)
        XCTAssertNil(RawTouchLongPress.registeredFrame(for: "⌫ number"), "B の表に A の枠は無い")

        func press() -> [RawTouchLongPress.Event] {
            let touch = ObjectIdentifier(NSObject())
            return collectRawLongPressEvents(timeout: 0.1) {
                RawTouchLongPress.touchBegan(id: touch, at: point)
                RawTouchLongPress.touchEnded(id: touch, at: point, cancelled: false)
            }
        }
        let onB = press()
        XCTAssertEqual(onB.map(\.keyID), ["⌫ kana", "⌫ kana"])
        XCTAssertEqual(onB.map(\.owner), [ownerB, ownerB])

        // A がまた見えた: 登録し直さなくても A の枠が効く
        RawTouchLongPress.activate(owner: ownerA)
        let onA = press()
        XCTAssertEqual(onA.map(\.keyID), ["⌫ number", "⌫ number"])
        XCTAssertEqual(onA.map(\.owner), [ownerA, ownerA])

        // A が消えたら表も捨てる。B の表は残る
        RawTouchLongPress.dropTable(owner: ownerA)
        XCTAssertNil(RawTouchLongPress.registeredFrame(for: "⌫ number"))
        RawTouchLongPress.activate(owner: ownerB)
        XCTAssertEqual(RawTouchLongPress.registeredFrame(for: "⌫ kana"), deleteFrame)
        // B の個体を名指しして外す(キーは最初に登録した個体を覚えて渡す)。見えている個体が別でも外れる
        RawTouchLongPress.activate(owner: nil)
        RawTouchLongPress.unregister(keyID: "⌫ kana", frame: deleteFrame, owner: .some(ownerB))
        RawTouchLongPress.activate(owner: ownerB)
        XCTAssertNil(RawTouchLongPress.registeredFrame(for: "⌫ kana"))
        withExtendedLifetime((a, b)) {}
    }

    // 3992: 面を組み立てる処理が、組み立てる前に残った枠を捨てていること
    func testSetupKeyboardViewClearsRawTouchRegistrations() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("KeyboardExtension/KeyboardViewController.swift"), encoding: .utf8)
        let setup = try XCTUnwrap(source.range(of: "private func setupKeyboardView() {"))
        let host = try XCTUnwrap(source.range(of: "UIHostingController(rootView:", range: setup.upperBound..<source.endIndex))
        XCTAssertTrue(source[setup.upperBound..<host.lowerBound].contains("RawTouchLongPress.activate(owner: ObjectIdentifier(self))"))
        XCTAssertTrue(source[setup.upperBound..<host.lowerBound].contains("RawTouchLongPress.clearRegistrations(owner: .some(ObjectIdentifier(self)))"))
    }

    // 生タッチが上の段の g を起動したあと、SwiftUI が同じ接触を下の段の c に届けたら g を取り消す(3590 の実機)。
    // 以後の動きと離しは g へ流さない
    @MainActor
    func testRawTouchLongPressYieldsToTheKeySwiftUIHit() {
        RawTouchLongPress.resetForTesting()
        defer { RawTouchLongPress.resetForTesting() }
        RawTouchLongPress.register(keyID: "g", frame: CGRect(x: 100, y: 100, width: 30, height: 44))
        RawTouchLongPress.register(keyID: "c", frame: CGRect(x: 100, y: 150, width: 30, height: 44))

        let touch = ObjectIdentifier(NSObject())
        let events = collectRawLongPressEvents(timeout: RawTouchLongPress.delay + 0.25) {
            RawTouchLongPress.touchBegan(id: touch, at: CGPoint(x: 110, y: 140))
            DispatchQueue.main.asyncAfter(deadline: .now() + RawTouchLongPress.delay + 0.1) {
                RawTouchLongPress.yield(toKeyID: "c")
                RawTouchLongPress.touchMoved(id: touch, to: CGPoint(x: 150, y: 140))
                RawTouchLongPress.touchEnded(id: touch, at: CGPoint(x: 152, y: 140), cancelled: false)
            }
        }
        XCTAssertEqual(events.map(\.kind), [.activate, .cancel])
        XCTAssertEqual(events.map(\.keyID), ["g", "g"])
    }

    // 同じキーへ SwiftUI が遅れて届いたときは取り消さない
    @MainActor
    func testRawTouchLongPressKeepsTheSameKeyOnYield() {
        RawTouchLongPress.resetForTesting()
        defer { RawTouchLongPress.resetForTesting() }
        RawTouchLongPress.register(keyID: "c", frame: CGRect(x: 100, y: 150, width: 30, height: 44))

        let touch = ObjectIdentifier(NSObject())
        let events = collectRawLongPressEvents(timeout: RawTouchLongPress.delay + 0.25) {
            RawTouchLongPress.touchBegan(id: touch, at: CGPoint(x: 110, y: 170))
            DispatchQueue.main.asyncAfter(deadline: .now() + RawTouchLongPress.delay + 0.1) {
                RawTouchLongPress.yield(toKeyID: "c")
                RawTouchLongPress.touchEnded(id: touch, at: CGPoint(x: 112, y: 170), cancelled: false)
            }
        }
        XCTAssertEqual(events.map(\.kind), [.activate, .end])
    }

    // 3950: 数字 clavier の記号キー(長押しの候補つき・フリック不可)を本物の FlickKeyView で描く。生タッチの長押しで盤が
    // 開き、動かさずに離すと元の記号、右端まで滑らせて離すと最後の候補が確定する(SwiftUI のジェスチャーは届いていない)
    @MainActor
    func testClavierSymbolKeyCommitsLongPressCandidateFromRawTouch() {
        RawTouchLongPress.resetForTesting()
        RawPressHighlight.resetForTesting()
        defer {
            RawTouchLongPress.resetForTesting()
            RawPressHighlight.resetForTesting()
        }
        let candidates = FlickKanaLayout.clavierLongPressCandidates(for: "$")
        XCTAssertEqual(candidates.count, 6)
        var committed: [String] = []
        let size = CGSize(width: 393, height: 200)
        let key = FlickKeyView(
            kana: FlickKanaSet(label: "$", center: "$", up: "", right: "", down: "", left: ""),
            onCommit: { committed.append($0) },
            longPressCandidates: candidates,
            allowsDirectionalFlick: false
        )
            .frame(width: 36, height: 46)
            .frame(width: size.width, height: size.height)
        let host = UIHostingController(rootView: key)
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func settle(_ seconds: TimeInterval) {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        // 最初のレイアウト(枠の登録)を待つ。重い実行でも足りるよう長めに取る
        settle(0.3)
        XCTAssertEqual(RawTouchLongPress.registeredKeyCount, 1, "長押しの候補つき・フリック不可のキーは生タッチ駆動で登録される")

        // キーはウインドウの中央
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let finger = NSObject()
        let touch = ObjectIdentifier(finger)

        // 短いタップでは盤が開かず、生タッチ側は確定しない(確定は SwiftUI のジェスチャーの仕事)
        RawTouchLongPress.touchBegan(id: touch, at: center)
        RawTouchLongPress.touchEnded(id: touch, at: center, cancelled: false)
        settle(0.1)
        XCTAssertEqual(committed, [])

        // 長押しして、動かさずに離す → 元の記号
        RawTouchLongPress.touchBegan(id: touch, at: center)
        settle(RawTouchLongPress.delay + 0.2)
        RawTouchLongPress.touchEnded(id: touch, at: center, cancelled: false)
        settle(0.1)
        XCTAssertEqual(committed, ["$"])

        // 長押しして、右端まで滑らせて離す → 最後の候補
        RawTouchLongPress.touchBegan(id: touch, at: center)
        settle(RawTouchLongPress.delay + 0.2)
        let farRight = CGPoint(x: size.width - 4, y: center.y)
        RawTouchLongPress.touchMoved(id: touch, to: farRight)
        settle(0.05)
        RawTouchLongPress.touchEnded(id: touch, at: farRight, cancelled: false)
        settle(0.1)
        XCTAssertEqual(committed, ["$", "£"])
    }

    // 3951: フリックを持つキー(数字 clavier の / . -)は、盤を出す前に指が動いたら長押しを取りやめる。
    // フリックを持たないキー(ラテン文字)は今までどおり、動いても時間で盤を出す
    @MainActor
    func testRawTouchLongPressCancelsWhenAFlickKeyMovesBeforeActivation() {
        RawTouchLongPress.resetForTesting()
        defer { RawTouchLongPress.resetForTesting() }
        RawTouchLongPress.register(
            keyID: "/",
            frame: CGRect(x: 100, y: 150, width: 36, height: 44),
            flickCancel: RawTouchLongPress.FlickCancel(threshold: 18, directions: [.haut]))
        RawTouchLongPress.register(keyID: "c", frame: CGRect(x: 200, y: 150, width: 30, height: 44))
        let began = CGPoint(x: 118, y: 172)

        // 字の無い向き(下・横)へ 20pt 動いただけでは取りやめない
        for moved in [CGPoint(x: 118, y: 192), CGPoint(x: 98, y: 172), CGPoint(x: 138, y: 172)] {
            let touch = ObjectIdentifier(NSObject())
            let events = collectRawLongPressEvents(timeout: RawTouchLongPress.delay + 0.2) {
                RawTouchLongPress.touchBegan(id: touch, at: began)
                RawTouchLongPress.touchMoved(id: touch, to: moved)
                DispatchQueue.main.asyncAfter(deadline: .now() + RawTouchLongPress.delay + 0.1) {
                    RawTouchLongPress.touchEnded(id: touch, at: moved, cancelled: false)
                }
            }
            XCTAssertEqual(events.map(\.kind), [.activate, .end], "\(moved)")
        }

        // 上へ 20pt 動いた → 起動しない(離しても合図は流れない)
        var touch = ObjectIdentifier(NSObject())
        var events = collectRawLongPressEvents(timeout: RawTouchLongPress.delay + 0.2) {
            RawTouchLongPress.touchBegan(id: touch, at: began)
            RawTouchLongPress.touchMoved(id: touch, to: CGPoint(x: 118, y: 152))
            DispatchQueue.main.asyncAfter(deadline: .now() + RawTouchLongPress.delay + 0.1) {
                RawTouchLongPress.touchEnded(id: touch, at: CGPoint(x: 118, y: 152), cancelled: false)
            }
        }
        XCTAssertEqual(events.map(\.kind), [])

        // 17pt までの揺れでは取りやめない
        touch = ObjectIdentifier(NSObject())
        events = collectRawLongPressEvents(timeout: RawTouchLongPress.delay + 0.2) {
            RawTouchLongPress.touchBegan(id: touch, at: began)
            RawTouchLongPress.touchMoved(id: touch, to: CGPoint(x: 118, y: 155))
            DispatchQueue.main.asyncAfter(deadline: .now() + RawTouchLongPress.delay + 0.1) {
                RawTouchLongPress.touchEnded(id: touch, at: CGPoint(x: 118, y: 155), cancelled: false)
            }
        }
        XCTAssertEqual(events.map(\.kind), [.activate, .end])
        XCTAssertEqual(events.map(\.keyID), ["/", "/"])

        // フリックを持たないキーは、20pt 動いても起動する
        touch = ObjectIdentifier(NSObject())
        events = collectRawLongPressEvents(timeout: RawTouchLongPress.delay + 0.2) {
            RawTouchLongPress.touchBegan(id: touch, at: CGPoint(x: 215, y: 172))
            RawTouchLongPress.touchMoved(id: touch, to: CGPoint(x: 215, y: 152))
            DispatchQueue.main.asyncAfter(deadline: .now() + RawTouchLongPress.delay + 0.1) {
                RawTouchLongPress.touchEnded(id: touch, at: CGPoint(x: 215, y: 152), cancelled: false)
            }
        }
        XCTAssertEqual(events.map(\.kind), [.activate, .end])
        XCTAssertEqual(events.map(\.keyID), ["c", "c"])

        // 登録を外して登録し直すと、動いたら取りやめる指定も付け替わる
        RawTouchLongPress.unregister(keyID: "/")
        RawTouchLongPress.register(keyID: "/", frame: CGRect(x: 100, y: 150, width: 36, height: 44))
        touch = ObjectIdentifier(NSObject())
        events = collectRawLongPressEvents(timeout: RawTouchLongPress.delay + 0.2) {
            RawTouchLongPress.touchBegan(id: touch, at: began)
            RawTouchLongPress.touchMoved(id: touch, to: CGPoint(x: 118, y: 152))
            DispatchQueue.main.asyncAfter(deadline: .now() + RawTouchLongPress.delay + 0.1) {
                RawTouchLongPress.touchEnded(id: touch, at: CGPoint(x: 118, y: 152), cancelled: false)
            }
        }
        XCTAssertEqual(events.map(\.kind), [.activate, .end])
    }

    // 3951: 候補と上フリックの両方を持つ記号キー(数字 clavier の /)を本物の FlickKeyView で描く。フリックを持っていても
    // 長押しは生タッチ駆動のままで、動かさずに長押しすると盤が開いて元の記号が確定する。盤が出る前に上へ動かすと
    // 生タッチ側は何も確定しない(上フリックの確定は SwiftUI のジェスチャーの仕事)
    @MainActor
    func testSymbolKeyWithFlickAndCandidatesKeepsRawLongPress() {
        RawTouchLongPress.resetForTesting()
        RawPressHighlight.resetForTesting()
        defer {
            RawTouchLongPress.resetForTesting()
            RawPressHighlight.resetForTesting()
        }
        let kana = FlickKanaLayout.typewriterSymbolKey("/")
        var committed: [String] = []
        let size = CGSize(width: 393, height: 200)
        let key = FlickKeyView(
            kana: kana,
            onCommit: { committed.append($0) },
            longPressCandidates: FlickKanaLayout.clavierLongPressCandidates(for: "/"),
            allowsDirectionalFlick: true
        )
            .frame(width: 36, height: 46)
            .frame(width: size.width, height: size.height)
        let host = UIHostingController(rootView: key)
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func settle(_ seconds: TimeInterval) {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        settle(0.3)
        XCTAssertEqual(RawTouchLongPress.registeredKeyCount, 1, "フリックを持っていても、横並びの候補のキーは生タッチ駆動で登録される")

        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let finger = NSObject()
        let touch = ObjectIdentifier(finger)

        // 盤が出る前に上へ 24pt 動かして、そのまま長く押す → 盤は出ず、生タッチ側は確定しない
        RawTouchLongPress.touchBegan(id: touch, at: center)
        RawTouchLongPress.touchMoved(id: touch, to: CGPoint(x: center.x, y: center.y - 24))
        settle(RawTouchLongPress.delay + 0.2)
        RawTouchLongPress.touchEnded(id: touch, at: CGPoint(x: center.x, y: center.y - 24), cancelled: false)
        settle(0.1)
        XCTAssertEqual(committed, [])

        // 動かさずに長押しして離す → 元の記号
        RawTouchLongPress.touchBegan(id: touch, at: center)
        settle(RawTouchLongPress.delay + 0.2)
        RawTouchLongPress.touchEnded(id: touch, at: center, cancelled: false)
        settle(0.1)
        XCTAssertEqual(committed, ["/"])

        // 長押しして盤が出たあと、右端まで滑らせて離す → 最後の候補
        RawTouchLongPress.touchBegan(id: touch, at: center)
        settle(RawTouchLongPress.delay + 0.2)
        let farRight = CGPoint(x: size.width - 4, y: center.y)
        RawTouchLongPress.touchMoved(id: touch, to: farRight)
        settle(0.05)
        RawTouchLongPress.touchEnded(id: touch, at: farRight, cancelled: false)
        settle(0.1)
        XCTAssertEqual(committed, ["/", "\\"])
    }

    @MainActor
    func testRawTouchLongPressDoesNotActivateForShortTapOrOutsideKeys() {
        RawTouchLongPress.resetForTesting()
        defer { RawTouchLongPress.resetForTesting() }
        RawTouchLongPress.register(keyID: "c", frame: CGRect(x: 100, y: 150, width: 30, height: 44))

        let shortTap = ObjectIdentifier(NSObject())
        let shortTapEvents = collectRawLongPressEvents(timeout: RawTouchLongPress.delay + 0.2) {
            RawTouchLongPress.touchBegan(id: shortTap, at: CGPoint(x: 110, y: 170))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                RawTouchLongPress.touchEnded(id: shortTap, at: CGPoint(x: 110, y: 170), cancelled: false)
            }
        }
        XCTAssertTrue(shortTapEvents.isEmpty, "0.35 秒より前に離したら起動しない")

        let outside = ObjectIdentifier(NSObject())
        let outsideEvents = collectRawLongPressEvents(timeout: RawTouchLongPress.delay + 0.2) {
            RawTouchLongPress.touchBegan(id: outside, at: CGPoint(x: 10, y: 10))
        }
        XCTAssertTrue(outsideEvents.isEmpty, "登録の無い場所は何もしない")
        RawTouchLongPress.touchEnded(id: outside, at: CGPoint(x: 10, y: 10), cancelled: false)

        RawTouchLongPress.noteConsumed(keyID: "c")
        RawTouchLongPress.touchBegan(id: ObjectIdentifier(NSObject()), at: CGPoint(x: 10, y: 10))
        XCTAssertFalse(RawTouchLongPress.takeConsumed(keyID: "c"), "次の接触が始まったら古い印は捨てる")
    }

    // 削除キー(3525): firesOnTouchDown で登録したキーは触れた瞬間に .press、離したら .end。delay 後の .activate は来ない
    @MainActor
    func testRawTouchPressFiresOnTouchDownForDeleteKey() {
        RawTouchLongPress.resetForTesting()
        defer { RawTouchLongPress.resetForTesting() }
        RawTouchLongPress.register(keyID: "⌫", frame: CGRect(x: 300, y: 100, width: 50, height: 44), firesOnTouchDown: true)
        RawTouchLongPress.register(keyID: "c", frame: CGRect(x: 100, y: 150, width: 30, height: 44))

        let touch = ObjectIdentifier(NSObject())
        let events = collectRawLongPressEvents(timeout: RawTouchLongPress.delay + 0.2) {
            RawTouchLongPress.touchBegan(id: touch, at: CGPoint(x: 320, y: 120))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                RawTouchLongPress.touchEnded(id: touch, at: CGPoint(x: 320, y: 120), cancelled: false)
            }
        }
        XCTAssertEqual(events.map(\.kind), [.press, .end])
        XCTAssertEqual(Set(events.map(\.keyID)), ["⌫"])
        // 触れた瞬間の合図は指の高さも運ぶ(国旗の一覧が指の下の項目を求める。3699)
        XCTAssertEqual(events.first?.globalX, 320)
        XCTAssertEqual(events.first?.globalY, 120)

        // 枠を渡した片づけは、別の枠で登録し直されていれば何もしない(面の切り替えで新旧が同居する間の保険)
        RawTouchLongPress.register(keyID: "⌫", frame: CGRect(x: 0, y: 0, width: 50, height: 44), firesOnTouchDown: true)
        RawTouchLongPress.unregister(keyID: "⌫", frame: CGRect(x: 300, y: 100, width: 50, height: 44))
        XCTAssertEqual(RawTouchLongPress.registeredKeyCount, 2, "古い枠の片づけで新しい枠を消さない")
        RawTouchLongPress.unregister(keyID: "⌫", frame: CGRect(x: 0, y: 0, width: 50, height: 44))
        XCTAssertEqual(RawTouchLongPress.registeredKeyCount, 1)
    }

    // 3943: 下の段のキーは、軽く触れただけでは緑にならなかった(SwiftUI のジェスチャーが約 0.75 秒遅れて届く)。
    // 生タッチが触れた瞬間に、触れた位置のキーへ「押されている」印を立て、離したら下ろす
    @MainActor
    func testRawPressHighlightMarksTheTouchedKeyFromTouchDownToRelease() {
        RawPressHighlight.resetForTesting()
        defer { RawPressHighlight.resetForTesting() }
        let maFrame = CGRect(x: 60, y: 160, width: 80, height: 47)
        let yaFrame = CGRect(x: 146, y: 160, width: 80, height: 47)
        RawPressHighlight.register(keyID: "ま", frame: maFrame, replacing: .zero)
        RawPressHighlight.register(keyID: "や", frame: yaFrame, replacing: .zero)
        XCTAssertNil(RawPressHighlight.state(for: "ま").pressedFrame)

        let touch = ObjectIdentifier(NSObject())
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 185))
        XCTAssertEqual(RawPressHighlight.state(for: "ま").pressedFrame, maFrame)
        XCTAssertNil(RawPressHighlight.state(for: "や").pressedFrame, "隣のキーは緑にしない")

        RawPressHighlight.touchEnded(id: touch)
        XCTAssertNil(RawPressHighlight.state(for: "ま").pressedFrame)

        // キーの間の隙間と、キーの外では印を立てない
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 143, y: 185))
        XCTAssertNil(RawPressHighlight.state(for: "ま").pressedFrame)
        XCTAssertNil(RawPressHighlight.state(for: "や").pressedFrame)
        RawPressHighlight.touchEnded(id: touch)

        // 終わりを取りこぼしても、認識器のリセットで下ろす(緑が残らない)
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 180, y: 185))
        XCTAssertEqual(RawPressHighlight.state(for: "や").pressedFrame, yaFrame)
        RawPressHighlight.reset()
        XCTAssertNil(RawPressHighlight.state(for: "や").pressedFrame)
    }

    // 3943: 最上段のキーの上端には候補チップの当たり判定が重なっている(3838)。そこに触れると候補が選ばれるので、
    // キーは緑にしない。その幅より下は緑にする
    @MainActor
    func testRawPressHighlightSkipsTheKeyTopEdgeUnderCandidateChips() {
        RawPressHighlight.resetForTesting()
        defer { RawPressHighlight.resetForTesting() }
        let frame = CGRect(x: 60, y: 60, width: 80, height: 47)
        let entries = [RawPressHighlight.Entry(keyID: "あ", frame: frame)]
        let inset = KeyboardRootView.candidateChipTapIntoKeyHeight
        XCTAssertTrue(RawPressHighlight.keys(at: CGPoint(x: 100, y: frame.minY + inset - 0.5), entries: entries).isEmpty)
        XCTAssertEqual(RawPressHighlight.keys(at: CGPoint(x: 100, y: frame.minY + inset), entries: entries), entries)
        XCTAssertEqual(RawPressHighlight.keys(at: CGPoint(x: 100, y: frame.maxY - 0.5), entries: entries), entries)
        XCTAssertTrue(RawPressHighlight.keys(at: CGPoint(x: 100, y: frame.maxY), entries: entries).isEmpty)
    }

    // 3943: 両手の親指で 2 つのキーを続けて押したとき、片方を離してももう片方の印は残す。
    // 遅れて届いた SwiftUI のジェスチャーが別のキーなら、同じ接触(開始位置が近い)の印だけを下ろす
    @MainActor
    func testRawPressHighlightTracksEachTouchAndYieldsToTheKeySwiftUIHit() {
        RawPressHighlight.resetForTesting()
        defer { RawPressHighlight.resetForTesting() }
        let gFrame = CGRect(x: 180, y: 100, width: 30, height: 44)
        let cFrame = CGRect(x: 100, y: 150, width: 30, height: 44)
        let nFrame = CGRect(x: 250, y: 150, width: 30, height: 44)
        RawPressHighlight.register(keyID: "g", frame: gFrame, replacing: .zero)
        RawPressHighlight.register(keyID: "c", frame: cFrame, replacing: .zero)
        RawPressHighlight.register(keyID: "n", frame: nFrame, replacing: .zero)

        // 2 本の指の ID。元のオブジェクトを生かしておく(すぐ解放されると同じアドレスが使い回され、同じ ID になる)
        let fingers = [NSObject(), NSObject()]
        let left = ObjectIdentifier(fingers[0])
        let right = ObjectIdentifier(fingers[1])
        XCTAssertNotEqual(left, right)
        RawPressHighlight.touchBegan(id: left, at: CGPoint(x: 110, y: 170))
        RawPressHighlight.touchBegan(id: right, at: CGPoint(x: 260, y: 170))
        XCTAssertEqual(RawPressHighlight.state(for: "c").pressedFrame, cFrame)
        XCTAssertEqual(RawPressHighlight.state(for: "n").pressedFrame, nFrame)
        RawPressHighlight.touchEnded(id: left)
        XCTAssertNil(RawPressHighlight.state(for: "c").pressedFrame)
        XCTAssertEqual(RawPressHighlight.state(for: "n").pressedFrame, nFrame, "もう 1 本の指のキーは緑のまま")

        // SwiftUI が同じキーに届いた: 印はそのまま
        RawPressHighlight.yield(toKeyID: "n", frame: nFrame, startPoint: CGPoint(x: 261, y: 171))
        XCTAssertEqual(RawPressHighlight.state(for: "n").pressedFrame, nFrame)
        // SwiftUI が離れた所の別のキー(別の指)に届いた: n の印は下ろさない
        RawPressHighlight.yield(toKeyID: "c", frame: cFrame, startPoint: CGPoint(x: 110, y: 170))
        XCTAssertEqual(RawPressHighlight.state(for: "n").pressedFrame, nFrame)
        // SwiftUI が同じ接触を別のキーに割り当てた(段の境目): 生タッチ側の印を下ろす
        RawPressHighlight.yield(toKeyID: "g", frame: gFrame, startPoint: CGPoint(x: 258, y: 168))
        XCTAssertNil(RawPressHighlight.state(for: "n").pressedFrame)
    }

    // 3943: 枠の登録。同じキーが動いたら古い枠を外す。同じ枠を 2 つの実体が登録していたら、片方が消えても残す。
    // 面の切り替えで残った古い登録が重なっていても、今のキーにも印が立つ(描くかどうかはキー側が自分の枠で決める)
    @MainActor
    func testRawPressHighlightRegistrationFollowsFrameChangesAndSurvivesStaleEntries() {
        RawPressHighlight.resetForTesting()
        defer { RawPressHighlight.resetForTesting() }
        let oldFrame = CGRect(x: 60, y: 160, width: 80, height: 47)
        let newFrame = CGRect(x: 60, y: 210, width: 80, height: 47)
        let touch = ObjectIdentifier(NSObject())

        RawPressHighlight.register(keyID: "ま", frame: oldFrame, replacing: .zero)
        RawPressHighlight.register(keyID: "ま", frame: newFrame, replacing: oldFrame)
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 185))
        XCTAssertNil(RawPressHighlight.state(for: "ま").pressedFrame, "動く前の枠では拾わない")
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 235))
        XCTAssertEqual(RawPressHighlight.state(for: "ま").pressedFrame, newFrame)

        // 押している間にキーが消えたら印を下ろす
        RawPressHighlight.unregister(keyID: "ま", frame: newFrame)
        XCTAssertNil(RawPressHighlight.state(for: "ま").pressedFrame)
        RawPressHighlight.touchEnded(id: touch)

        // 2 つの実体が同じ枠を登録し、古い方だけが消える
        RawPressHighlight.register(keyID: "ま", frame: newFrame, replacing: .zero)
        RawPressHighlight.register(keyID: "ま", frame: newFrame, replacing: .zero)
        RawPressHighlight.unregister(keyID: "ま", frame: newFrame)
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 235))
        XCTAssertEqual(RawPressHighlight.state(for: "ま").pressedFrame, newFrame)
        RawPressHighlight.touchEnded(id: touch)

        // 別の面の古い登録(同じ位置の別のキー)が残っていても、今のキーに印が立つ
        RawPressHighlight.register(keyID: "w", frame: CGRect(x: 50, y: 205, width: 60, height: 50), replacing: .zero)
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 235))
        XCTAssertEqual(RawPressHighlight.state(for: "ま").pressedFrame, newFrame)
        RawPressHighlight.touchEnded(id: touch)
        XCTAssertNil(RawPressHighlight.state(for: "ま").pressedFrame)
        XCTAssertNil(RawPressHighlight.state(for: "w").pressedFrame)
    }

    // 3943: 枠が同じで字だけが変わるキー(最下段の修飾キー ^_^→小→゛、修飾で行が替わるかなキー)。登録を今の字に付け替え、
    // 古い字の登録は残さない。字が変わった直後に消えたキーも、同じ枠の登録を外す(古い登録を積もらせない)
    @MainActor
    func testRawPressHighlightFollowsAKeyWhoseLabelChangesInPlace() {
        RawPressHighlight.resetForTesting()
        defer { RawPressHighlight.resetForTesting() }
        let frame = CGRect(x: 6, y: 210, width: 60, height: 47)
        let point = CGPoint(x: 30, y: 235)
        let touch = ObjectIdentifier(NSObject())
        let face = RawPressHighlight.Entry(keyID: "^_^", frame: frame)
        let small = RawPressHighlight.Entry(keyID: "小", frame: frame)

        RawPressHighlight.register(face, replacingFrame: .zero)
        RawPressHighlight.register(small, replacingFrame: frame)
        RawPressHighlight.touchBegan(id: touch, at: point)
        XCTAssertEqual(RawPressHighlight.state(for: "小").pressedFrames, [frame], "今の字のキーに印が立つ")
        XCTAssertEqual(RawPressHighlight.state(for: "^_^").pressedFrames, [], "前の字の登録は残さない")
        RawPressHighlight.touchEnded(id: touch)

        // 字が変わったことが届く前に消えた: 今の字では登録が見つからないので、同じ枠の登録を外す
        RawPressHighlight.unregister(RawPressHighlight.Entry(keyID: "゛", frame: frame))
        XCTAssertTrue(RawPressHighlight.keys(at: point, entries: [small]).contains(small), "点はこの枠の中")
        RawPressHighlight.touchBegan(id: touch, at: point)
        XCTAssertEqual(RawPressHighlight.state(for: "小").pressedFrames, [], "外した登録には印が立たない")
        RawPressHighlight.touchEnded(id: touch)
    }

    // 3943: 同じキーを 2 本の指で押して片方を離しても、もう片方が離れるまで緑のまま。認識器のリセットは 2 本とも下ろす。
    // 同じ字で枠の違う古い登録が重なっていても、今の枠の印を消さない(キー側は自分の枠が含まれるかを見る)
    @MainActor
    func testRawPressHighlightKeepsTheMarkWhileAnyFingerHoldsTheKey() {
        RawPressHighlight.resetForTesting()
        defer { RawPressHighlight.resetForTesting() }
        let frame = CGRect(x: 60, y: 160, width: 80, height: 47)
        let staleFrame = CGRect(x: 58, y: 158, width: 80, height: 47)
        RawPressHighlight.register(keyID: "ま", frame: frame, replacing: .zero)
        RawPressHighlight.register(keyID: "や", frame: CGRect(x: 146, y: 160, width: 80, height: 47), replacing: .zero)
        let fingers = [NSObject(), NSObject()]
        let first = ObjectIdentifier(fingers[0])
        let second = ObjectIdentifier(fingers[1])

        RawPressHighlight.touchBegan(id: first, at: CGPoint(x: 90, y: 185))
        RawPressHighlight.touchBegan(id: second, at: CGPoint(x: 110, y: 190))
        XCTAssertEqual(RawPressHighlight.state(for: "ま").pressedFrames, [frame], "同じ枠を 2 回は積まない")
        RawPressHighlight.touchEnded(id: first)
        XCTAssertEqual(RawPressHighlight.state(for: "ま").pressedFrames, [frame], "もう 1 本が押している間は緑のまま")
        RawPressHighlight.touchEnded(id: second)
        XCTAssertEqual(RawPressHighlight.state(for: "ま").pressedFrames, [])

        RawPressHighlight.touchBegan(id: first, at: CGPoint(x: 90, y: 185))
        RawPressHighlight.touchBegan(id: second, at: CGPoint(x: 180, y: 185))
        RawPressHighlight.reset()
        XCTAssertEqual(RawPressHighlight.state(for: "ま").pressedFrames, [])
        XCTAssertEqual(RawPressHighlight.state(for: "や").pressedFrames, [])

        // 同じ字の古い登録(少しずれた枠)が後ろに重なっている
        RawPressHighlight.register(keyID: "ま", frame: staleFrame, replacing: .zero)
        RawPressHighlight.touchBegan(id: first, at: CGPoint(x: 90, y: 185))
        XCTAssertTrue(RawPressHighlight.state(for: "ま").pressedFrames.contains(frame), "今のキーの枠の印が残る")
        RawPressHighlight.touchEnded(id: first)
        XCTAssertEqual(RawPressHighlight.state(for: "ま").pressedFrames, [])
    }

    // 3943: 本物の FlickKeyView を描いて色で確かめる。生タッチが触れた瞬間に緑になり(SwiftUI のジェスチャーは届いて
    // いない)、離すと戻る。同じビューのまま字だけが変わったあとも緑になる(登録が今の字に付け替わる)
    @MainActor
    func testFlickKeyViewDrawsThePressedLookFromRawTouchDown() throws {
        RawPressHighlight.resetForTesting()
        defer { RawPressHighlight.resetForTesting() }
        let size = CGSize(width: 120, height: 90)
        let model = RawPressHighlightProbeModel()
        let host = UIHostingController(rootView: RawPressHighlightProbeView(model: model).frame(width: size.width, height: size.height))
        // 安全領域(ステータスバー)の分だけ下へずれないようにする。キーをウインドウの中央に置く
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        // キーの地の色を見る点。キー(64×58、中央)の左下寄りで、字にもガイド文字にも角の丸みにも掛からない
        let sample = CGPoint(x: size.width / 2 - 22, y: size.height / 2 + 18)
        let touchPoint = CGPoint(x: size.width / 2, y: size.height / 2)
        func sampleColor() throws -> [UInt8] {
            try renderedPixel(of: window, settling: host.view, at: sample)
        }
        func distance(_ a: [UInt8], _ b: [UInt8]) -> Int {
            colorDistance(a, b)
        }

        let idle = try sampleColor()
        let fingers = [NSObject()]
        let touch = ObjectIdentifier(fingers[0])
        RawPressHighlight.touchBegan(id: touch, at: touchPoint)
        let pressed = try sampleColor()
        XCTAssertGreaterThan(distance(idle, pressed), 40, "触れた瞬間に地の色が変わる idle=\(idle) pressed=\(pressed)")
        RawPressHighlight.touchEnded(id: touch)
        XCTAssertLessThanOrEqual(distance(idle, try sampleColor()), 4, "離すと戻る")

        // 同じビューのまま字だけを変える(枠は変わらない)
        model.kana = FlickKanaSet(label: "や", center: "や", up: "ゆ", right: "", down: "よ", left: "")
        XCTAssertLessThanOrEqual(distance(idle, try sampleColor()), 4)
        RawPressHighlight.touchBegan(id: touch, at: touchPoint)
        XCTAssertLessThanOrEqual(distance(pressed, try sampleColor()), 4, "字が変わったあとも触れた瞬間に緑になる")
        RawPressHighlight.touchEnded(id: touch)
        XCTAssertLessThanOrEqual(distance(idle, try sampleColor()), 4)

        // キーの外に触れても変わらない
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 4, y: 4))
        XCTAssertLessThanOrEqual(distance(idle, try sampleColor()), 4)
        RawPressHighlight.touchEnded(id: touch)
    }

    // 3948: 押している間に同じキーの枠が動いても、印は新しい枠へ移る(下ろさない)。キーの幅が端数のとき、緑になると
    // 枠が浮動小数の末尾だけ動き、3943〜3947 はそこで印を下ろしていた
    @MainActor
    func testRawPressHighlightFollowsTheKeyWhenItsFrameMoves() {
        RawPressHighlight.resetForTesting()
        defer { RawPressHighlight.resetForTesting() }
        let frame = CGRect(x: 72, y: 40.5, width: 238.0 / 3, height: 47)
        let nudged = CGRect(x: 72, y: 40.5, width: (238.0 / 3).nextUp, height: 47)
        XCTAssertNotEqual(frame, nudged)
        let state = RawPressHighlight.state(for: "あ")
        let fingers = [NSObject(), NSObject()]
        let touch = ObjectIdentifier(fingers[0])

        RawPressHighlight.register(keyID: "あ", frame: frame, replacing: .zero)
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 70))
        XCTAssertEqual(state.pressedFrames, [frame])
        // 緑になって枠が動いた → 印は新しい枠に付く。元に戻っても付いたまま
        RawPressHighlight.register(keyID: "あ", frame: nudged, replacing: frame)
        XCTAssertEqual(state.pressedFrames, [nudged])
        RawPressHighlight.register(keyID: "あ", frame: frame, replacing: nudged)
        XCTAssertEqual(state.pressedFrames, [frame])
        // SwiftUI のジェスチャーが今の枠で届いても、同じキーなので印は残る。離すと下りる
        RawPressHighlight.yield(toKeyID: "あ", frame: frame, startPoint: CGPoint(x: 101, y: 70))
        XCTAssertEqual(state.pressedFrames, [frame])
        RawPressHighlight.touchEnded(id: touch)
        XCTAssertEqual(state.pressedFrames, [])

        // 動いたあとの枠で、次の接触も印が立つ(登録が新しい枠に付け替わっている)
        RawPressHighlight.register(keyID: "あ", frame: nudged, replacing: frame)
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 70))
        XCTAssertEqual(state.pressedFrames, [nudged])
        RawPressHighlight.touchEnded(id: touch)
        XCTAssertEqual(state.pressedFrames, [])

        // 同じ枠を 2 つの実体が登録している(重複)とき、片方だけが動いたら、古い枠の印はもう片方のために残す
        RawPressHighlight.register(keyID: "あ", frame: nudged, replacing: .zero)
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 70))
        RawPressHighlight.register(keyID: "あ", frame: frame, replacing: nudged)
        XCTAssertEqual(state.pressedFrames, [nudged, frame])
        RawPressHighlight.touchEnded(id: touch)
        XCTAssertEqual(state.pressedFrames, [])

        // 押されていないキーが動いても印は立たない。消えた(枠が空の)キーは今までどおり登録を外す
        RawPressHighlight.resetForTesting()
        RawPressHighlight.register(keyID: "あ", frame: frame, replacing: .zero)
        RawPressHighlight.register(keyID: "あ", frame: nudged, replacing: frame)
        XCTAssertEqual(state.pressedFrames, [])
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 70))
        RawPressHighlight.register(keyID: "あ", frame: .zero, replacing: nudged)
        XCTAssertEqual(state.pressedFrames, [])
        RawPressHighlight.touchEnded(id: touch)

        // 2 本の指が同じキーを押している間に枠が動いた: 片方を離しても印は残り、両方離すと下りる
        RawPressHighlight.resetForTesting()
        let second = ObjectIdentifier(fingers[1])
        RawPressHighlight.register(keyID: "あ", frame: frame, replacing: .zero)
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 70))
        RawPressHighlight.touchBegan(id: second, at: CGPoint(x: 130, y: 70))
        RawPressHighlight.register(keyID: "あ", frame: nudged, replacing: frame)
        RawPressHighlight.touchEnded(id: touch)
        XCTAssertEqual(state.pressedFrames, [nudged])
        RawPressHighlight.touchEnded(id: second)
        XCTAssertEqual(state.pressedFrames, [])

        // 枠が動いたあとに認識器がリセットされても、キーが消えても、緑は残らない
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 70))
        RawPressHighlight.register(keyID: "あ", frame: frame, replacing: nudged)
        XCTAssertEqual(state.pressedFrames, [frame])
        RawPressHighlight.reset()
        XCTAssertEqual(state.pressedFrames, [])
        RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: 100, y: 70))
        RawPressHighlight.register(keyID: "あ", frame: nudged, replacing: frame)
        RawPressHighlight.unregister(keyID: "あ", frame: nudged)
        XCTAssertEqual(state.pressedFrames, [])
        RawPressHighlight.touchEnded(id: touch)
    }

    // 3948: 本物の面(かなの 3×3+わ)を描き、12個のキーのどれも、生タッチが触れると画面の上で緑になることを色で確かめる。
    // 面の幅 394・395 ではキーの幅が端数(79.33・79.67)になる。3943〜3947 は、緑になった瞬間に枠が浮動小数の末尾だけ
    // 動いて印が下り、緑が出ないキーがあった(このテストでは左列。実機 393pt では中列と右列)
    @MainActor
    func testEveryKanaKeyOnTheRealSurfaceTurnsGreenOnRawTouchDown() throws {
        for surfaceWidth in [CGFloat(393), 394, 395] {
            RawPressHighlight.resetForTesting()
            defer { RawPressHighlight.resetForTesting() }
            let size = CGSize(width: surfaceWidth, height: 263)
            // 背の低いウインドウは縦の size class が compact になり横画面の配置になるので、縦画面と明示する
            let host = UIHostingController(
                rootView: makeTestKeyboardRootView()
                    .environment(\.verticalSizeClass, .regular)
                    .frame(width: size.width, height: size.height))
            host.safeAreaRegions = []
            let window = UIWindow(frame: CGRect(origin: .zero, size: size))
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            XCTAssertNil(try renderedGreenBounds(of: window, settling: host.view), "幅\(surfaceWidth): 触れる前は緑が無い")

            let finger = NSObject()
            let touch = ObjectIdentifier(finger)
            // キーの中ほど(列の幅 85・段の高さ 53 の格子。左列 72〜、1 段め 40.5〜)
            for y in [CGFloat(64), 117, 170, 223] {
                for x in [CGFloat(111), 196, 281] {
                    RawPressHighlight.touchBegan(id: touch, at: CGPoint(x: x, y: y))
                    let green = try renderedGreenBounds(of: window, settling: host.view)
                    RawPressHighlight.touchEnded(id: touch)
                    let bounds = try XCTUnwrap(green, "幅\(surfaceWidth) 点\(x),\(y): 触れたキーが緑になる")
                    XCTAssertTrue(bounds.contains(CGPoint(x: x, y: y)), "幅\(surfaceWidth) 点\(x),\(y) 緑=\(bounds)")
                    XCTAssertLessThan(bounds.width, 90, "幅\(surfaceWidth) 点\(x),\(y): 緑は 1 つのキーだけ 緑=\(bounds)")
                    XCTAssertLessThan(bounds.height, 56, "幅\(surfaceWidth) 点\(x),\(y): 緑は 1 つのキーだけ 緑=\(bounds)")
                }
            }
            XCTAssertNil(try renderedGreenBounds(of: window, settling: host.view), "幅\(surfaceWidth): 離すと戻る")
        }
    }

    // 3945: 生タッチの位置は SwiftUI の .global と同じウインドウの座標で取る。実機の縦画面と同じく、面(ホスティング
    // ビュー)をルートの view の 17pt 下に置き、キーの上の方(上端から 7pt)に触れる。3518〜3944 はホスティングビューの
    // 座標で取っていて、この位置はキーの外(17pt 上)と判定され緑にならなかった(実機の集計 3944: 216 回のうち、生タッチが
    // SwiftUI の開始位置の 12pt 以内にあったのは 7 回)。ウインドウも画面の中でずらし、画面の座標でないことも確かめる
    @MainActor
    func testRawTouchPointUsesTheWindowCoordinatesOfSwiftUIGlobal() throws {
        RawPressHighlight.resetForTesting()
        defer { RawPressHighlight.resetForTesting() }
        let surfaceSize = CGSize(width: 120, height: 90)
        let bandHeight: CGFloat = 17
        let windowSize = CGSize(width: surfaceSize.width, height: surfaceSize.height + bandHeight)
        let host = UIHostingController(
            rootView: RawPressHighlightProbeView(model: RawPressHighlightProbeModel())
                .frame(width: surfaceSize.width, height: surfaceSize.height))
        host.safeAreaRegions = []
        let root = UIViewController()
        let window = UIWindow(frame: CGRect(origin: CGPoint(x: 10, y: 30), size: windowSize))
        window.rootViewController = root
        root.addChild(host)
        root.view.addSubview(host.view)
        host.view.frame = CGRect(origin: CGPoint(x: 0, y: bandHeight), size: surfaceSize)
        host.didMove(toParent: root)
        let previousSurfaceView = RawTouchLongPress.surfaceView
        defer { RawTouchLongPress.surfaceView = previousSurfaceView }
        // ウインドウの原点に無い view(面)に付けて、付けた view の中の位置がウインドウの位置へ直ることを確かめる
        // (本番はルートの view に付ける。ルートはウインドウの原点にあるので、そこでは変換が恒等になり確かめにならない)
        RawTouchLongPressGestureRecognizer.install(on: host.view, surfaceView: host.view)
        let surfaceRecognizer = try XCTUnwrap(
            host.view.gestureRecognizers?.compactMap { $0 as? RawTouchLongPressGestureRecognizer }.first)
        window.isHidden = false
        defer { window.isHidden = true }

        // キー(64×58)は面の中央。ウインドウの中では (28, 33)。色を見る点はキーの左下寄り
        let sample = CGPoint(x: 38, y: 80)
        func sampleColor() throws -> [UInt8] {
            try renderedPixel(of: window, settling: host.view, at: sample)
        }
        let idle = try sampleColor()
        let fingers = [NSObject()]
        let touch = ObjectIdentifier(fingers[0])

        // キーの上端から 7pt。面の中の位置は、帯の分だけ下のウインドウの位置になる
        let touchInSurface = CGPoint(x: 60, y: 23)
        let touchInWindow = surfaceRecognizer.globalPoint(forLocationInView: touchInSurface)
        XCTAssertEqual(touchInWindow, CGPoint(x: 60, y: 23 + bandHeight))

        RawPressHighlight.touchBegan(id: touch, at: touchInWindow)
        XCTAssertGreaterThan(colorDistance(idle, try sampleColor()), 40, "キーの上の方に触れた瞬間に緑になる")
        RawPressHighlight.touchEnded(id: touch)
        XCTAssertLessThanOrEqual(colorDistance(idle, try sampleColor()), 4)

        // 面の座標のまま(3944 まで)では、同じ接触がキーの上端より上と判定されて緑にならない
        RawPressHighlight.touchBegan(id: touch, at: touchInSurface)
        XCTAssertLessThanOrEqual(colorDistance(idle, try sampleColor()), 4)
        RawPressHighlight.touchEnded(id: touch)
    }

    // 3923: 削除キーは枠の少し外の接触も触れた瞬間に拾う。実機ログの値(枠 {{301,53},{84,47}}、面の幅 393)。
    // 枠の外側の幅より先と、ほかのキーの枠の中は拾わない。
    // 3945: 上へ拾う幅は 22 から 5 へ。3923 のログの「枠の上 20pt(指 y=33)」は生タッチの位置が 17pt 上にずれていた
    // 見かけで、実際の指は枠の上 3pt(y=50)。座標を直したあとも同じ指が届くよう、ずれの分だけ詰めた
    @MainActor
    func testRawTouchPressReachesOutsideDeleteKeyFrame() {
        RawTouchLongPress.resetForTesting()
        defer { RawTouchLongPress.resetForTesting() }
        let frame = CGRect(x: 301, y: 53, width: 84, height: 47)
        let outsets = RawTouchDownReach.outsets(
            frame: frame, topReach: RawTouchDownReach.freeHeaderTopReachLimit, surfaceWidth: 393)
        XCTAssertEqual(outsets, UIEdgeInsets(top: 5, left: 2, bottom: 2, right: 8), "右は面の端まで、隣にキーがある左と下は隙間の半分")
        RawTouchLongPress.register(keyID: "⌫", frame: frame, firesOnTouchDown: true, outsets: outsets)
        RawTouchLongPress.register(keyID: "は", frame: CGRect(x: 212, y: 53, width: 84, height: 47))

        // 上は枠の上 5pt(y=48)まで
        for point in [
            CGPoint(x: 328, y: 50), CGPoint(x: 328, y: 48), CGPoint(x: 342, y: 52), CGPoint(x: 390, y: 60), CGPoint(x: 300, y: 70)
        ] {
            let touch = ObjectIdentifier(NSObject())
            let events = collectRawLongPressEvents(timeout: 0.15) {
                RawTouchLongPress.touchBegan(id: touch, at: point)
                RawTouchLongPress.touchEnded(id: touch, at: point, cancelled: false)
            }
            XCTAssertEqual(events.map(\.kind), [.press, .end], "\(point)")
            XCTAssertEqual(RawTouchLongPress.lastBeganSkipReason, "")
        }
        // 候補欄の中(枠の上 20pt。3944 までは届いていた見かけの位置)はもう拾わない
        for point in [CGPoint(x: 328, y: 47), CGPoint(x: 328, y: 33), CGPoint(x: 297, y: 70), CGPoint(x: 328, y: 104)] {
            let touch = ObjectIdentifier(NSObject())
            let events = collectRawLongPressEvents(timeout: 0.15) {
                RawTouchLongPress.touchBegan(id: touch, at: point)
                RawTouchLongPress.touchEnded(id: touch, at: point, cancelled: false)
            }
            XCTAssertTrue(events.filter { $0.kind == .press }.isEmpty, "\(point)")
        }
        // 隣のキーの枠の中は、外側の幅に入っていても隣のキー
        XCTAssertEqual(
            RawTouchLongPress.keyID(
                at: CGPoint(x: 295, y: 70),
                frames: ["⌫": frame, "は": CGRect(x: 212, y: 53, width: 84, height: 47)],
                touchDownOutsets: ["⌫": UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 0)]
            ),
            "は"
        )
    }

    // 3923: 隣にキーがある削除キー(QWERTY の 3 段め)は、上へも隙間の半分だけ。端から遠ければ左右も同じ
    func testRawTouchDownReachDefaultsToHalfGap() {
        let outsets = RawTouchDownReach.outsets(
            frame: CGRect(x: 150, y: 160, width: 50, height: 44),
            topReach: RawTouchDownReach.neighborSide,
            surfaceWidth: 393
        )
        XCTAssertEqual(outsets, UIEdgeInsets(top: 2, left: 2, bottom: 2, right: 2))
    }

    // 3923(ユーザ指定): 候補チップの下の当たり判定は、真下が削除キーの所(最上段の右端)には広げない
    func testCandidateChipTapExtensionStopsAtDeleteKey() {
        let header = CGRect(x: 4, y: 0, width: 385, height: 49)
        let delete = CGRect(x: 301, y: 53, width: 84, height: 47)
        XCTAssertEqual(CandidateChipTapExtensionStrip.extensionMaxX(headerFrame: header, extent: 7, blockedKeyFrame: delete), 301)
        // 削除キーが下の段(QWERTY)・枠が未登録なら今までどおり候補欄の右端まで
        let lower = CGRect(x: 330, y: 160, width: 55, height: 44)
        XCTAssertEqual(CandidateChipTapExtensionStrip.extensionMaxX(headerFrame: header, extent: 7, blockedKeyFrame: lower), 389)
        XCTAssertEqual(CandidateChipTapExtensionStrip.extensionMaxX(headerFrame: header, extent: 7, blockedKeyFrame: .null), 389)
    }

    // MARK: - 広い横画面(iPhone Duo の内画面。3570)

    func testWideLandscapeSixItemsStayInOneColumn() {
        XCTAssertEqual(
            WideLandscapeCandidateLayout.arrange(count: 6),
            [[0], [1], [2], [3], [4], [5]]
        )
    }

    func testWideLandscapeSevenItemsGoDownLeftColumnThenRight() {
        XCTAssertEqual(
            WideLandscapeCandidateLayout.arrange(count: 7),
            [[0, 4], [1, 5], [2, 6], [3, nil]]
        )
    }

    func testWideLandscapeFourteenItemsFillSevenFullRows() {
        XCTAssertEqual(
            WideLandscapeCandidateLayout.arrange(count: 14),
            [[0, 7], [1, 8], [2, 9], [3, 10], [4, 11], [5, 12], [6, 13]]
        )
    }

    func testWideLandscapeFifteenItemsLeaveRightOfLastRowEmpty() {
        let rows = WideLandscapeCandidateLayout.arrange(count: 15)
        XCTAssertEqual(rows.count, 8)
        XCTAssertEqual(rows.first, [0, 8])
        XCTAssertEqual(rows.last, [7, nil])
    }

    func testWideLandscapeZeroAndOneItem() {
        XCTAssertEqual(WideLandscapeCandidateLayout.arrange(count: 0), [])
        XCTAssertEqual(WideLandscapeCandidateLayout.arrange(count: 1), [[0]])
    }

    func testWideLandscapeSelectedItemScrollsToItsRow() {
        XCTAssertEqual(WideLandscapeCandidateLayout.rowIndex(forItemAt: 9, count: 14), 2)
        XCTAssertEqual(WideLandscapeCandidateLayout.rowIndex(forItemAt: 3, count: 7), 3)
        XCTAssertEqual(WideLandscapeCandidateLayout.rowIndex(forItemAt: 4, count: 7), 0, "右列の先頭は 1 行め")
        XCTAssertEqual(WideLandscapeCandidateLayout.rowIndex(forItemAt: 5, count: 6), 5, "1 列なら index の行")
    }

    func testWideLandscapeSidebarTakesHalfOfUsableWidth() {
        // Duo 内画面 951pt、左右余白 6pt、候補欄の隣の間隔 4pt → (951 - 12 - 4) / 2
        XCTAssertEqual(
            WideLandscapeCandidateLayout.sidebarWidth(containerWidth: 951, horizontalPadding: 6, spacing: 4),
            467.5
        )
    }

    func testWideLandscapeOnlyForLandscapePhoneWithRegularHeight() {
        XCTAssertTrue(WideLandscapeCandidateLayout.isWideLandscapePhone(isPhone: true, isLandscape: true, verticalSizeClass: .regular))
        XCTAssertFalse(
            WideLandscapeCandidateLayout.isWideLandscapePhone(isPhone: true, isLandscape: true, verticalSizeClass: .compact),
            "普通の iPhone の横画面"
        )
        XCTAssertFalse(
            WideLandscapeCandidateLayout.isWideLandscapePhone(isPhone: true, isLandscape: false, verticalSizeClass: .regular),
            "iPhone の縦画面"
        )
        XCTAssertFalse(
            WideLandscapeCandidateLayout.isWideLandscapePhone(isPhone: false, isLandscape: true, verticalSizeClass: .regular),
            "iPad の横画面"
        )
    }

    // 旗が立っていない(普通の iPhone・iPad)ときの候補欄の幅は従来どおり(幅の 0.4 を 180…320 に収める)
    @MainActor
    func testLandscapeSidebarWidthIsUnchangedWithoutWideFlag() {
        XCTAssertEqual(makeRootView(containerWidth: 951).landscapeCandidateSidebarWidth(), 320)
        XCTAssertEqual(makeRootView(containerWidth: 393).landscapeCandidateSidebarWidth(), 180)
        XCTAssertEqual(makeRootView(containerWidth: 600).landscapeCandidateSidebarWidth(), 240)
    }

    @MainActor
    private func makeRootView(containerWidth: CGFloat) -> KeyboardRootView {
        makeTestKeyboardRootView(containerFrame: CGRect(x: 0, y: 0, width: containerWidth, height: 203))
    }

    // MARK: - iPad 用の配列(PadSideBySideLayout。docs/ipad-keyboard-layout-plan.md)

    // iPad で幅 700pt 以上のときだけ。iPhone(互換モードを含む)と Slide Over 等の狭い幅は iPhone の配列のまま
    func testPadSideBySideLayoutOnlyForWidePad() {
        XCTAssertTrue(PadSideBySideLayout.isEnabled(isPad: true, containerWidth: 1194), "11 インチの横画面")
        XCTAssertTrue(PadSideBySideLayout.isEnabled(isPad: true, containerWidth: 834), "11 インチの縦画面")
        XCTAssertTrue(PadSideBySideLayout.isEnabled(isPad: true, containerWidth: 700), "ちょうど 700pt")
        XCTAssertFalse(PadSideBySideLayout.isEnabled(isPad: true, containerWidth: 699), "700pt 未満")
        XCTAssertFalse(PadSideBySideLayout.isEnabled(isPad: true, containerWidth: 320), "Slide Over")
        XCTAssertFalse(PadSideBySideLayout.isEnabled(isPad: false, containerWidth: 1194), "iPhone は幅に依らない")
        XCTAssertFalse(PadSideBySideLayout.isEnabled(isPad: false, containerWidth: 951), "Duo の内画面")
    }

    // かな・ラテン文字・数字の面だけ。記号・絵文字・顔文字・単漢字・書式化数値は従来の面
    func testPadSideBySideLayoutAppliesToTextModesOnly() {
        XCTAssertTrue(PadSideBySideLayout.applies(to: .kana))
        XCTAssertTrue(PadSideBySideLayout.applies(to: .latin))
        XCTAssertTrue(PadSideBySideLayout.applies(to: .number))
        XCTAssertFalse(PadSideBySideLayout.applies(to: .emoji))
        XCTAssertFalse(PadSideBySideLayout.applies(to: .formattedNumber))
    }

    // 並びは 左端・かな・ラテン文字・数字・右端。縦画面は数字を隠す
    func testPadSideBySideColumnsHideNumberPadInPortrait() {
        XCTAssertEqual(
            PadSideBySideLayout.columns(showsNumberPad: true, order: .standard),
            [.panelSwitches, .kana, .latin, .number, .actions]
        )
        XCTAssertEqual(
            PadSideBySideLayout.columns(showsNumberPad: false, order: .standard),
            [.panelSwitches, .kana, .latin, .actions]
        )
    }

    // 列の幅: 横画面 1194pt(余白 8×2、列の間 12×4)、かな 3×3・QWERTY。比は 1.5:3:10:3:1.5 で 1 あたり 1130/19
    func testPadSideBySideColumnWidthsFollowKeyCounts() {
        let widths = PadSideBySideLayout.columnWidths(
            columns: PadSideBySideLayout.columns(showsNumberPad: true, order: .standard),
            availableWidth: 1178,
            kanaLayoutMode: .threeByThreePlusWa,
            latinLayoutMode: .qwerty
        )
        XCTAssertEqual(widths, [89, 178, 594, 178, 89])
        // 縦画面 834pt(列の間 12×3)、かな 5×2・ラテン文字 3×3。左端はアイコンで 1、かなは 1.25 倍。
        // 比は 1:6.25:3:1.5 で 1 あたり 782/11.75(4008)
        let portrait = PadSideBySideLayout.columnWidths(
            columns: PadSideBySideLayout.columns(showsNumberPad: false, order: .standard),
            availableWidth: 818,
            kanaLayoutMode: .fiveByTwo,
            latinLayoutMode: .flick
        )
        XCTAssertEqual(portrait, [66, 415, 199, 99])
    }

    // 縦画面のかな 3×3 は、横画面のかな(178pt=1 キー約 59pt)に近い幅まで広げる。
    // ラテン文字は 4007 の 488pt からほぼ変えない(ユーザ指定 4008: 縦はかなだけ狭すぎる)
    func testPadSideBySidePortraitWidensKanaTowardLandscape() {
        let portrait = PadSideBySideLayout.columnWidths(
            columns: PadSideBySideLayout.columns(showsNumberPad: false, order: .standard),
            availableWidth: 818,
            kanaLayoutMode: .threeByThreePlusWa,
            latinLayoutMode: .qwerty
        )
        // 比は 1:3.75:10:1.5 で 1 あたり 782/16.25
        XCTAssertEqual(portrait, [48, 180, 481, 72])
    }

    // 4019(ユーザ指定): QWERTY/AZERTY の束は、ラテン文字も[123]の数字と記号(最下段も)も 24pt にそろえる。
    // 数字と記号は iPhone の clavier の大きさ(26)を使っていて、[123]を押すと字が大きくなった
    func testPadTypewriterBlockUsesOneFontSize() throws {
        XCTAssertEqual(PadSideBySideLayout.typewriterBlockKeyFontSize, 24)
        let source = try String(
            contentsOfFile: "\(ecrituRepositoryRoot)/KeyboardExtension/KeyboardRootView+PadSideBySideLayout.swift", encoding: .utf8
        )
        XCTAssertFalse(source.contains("clavierMainKeyFontSize"), "[123]の配列で iPhone の clavier の大きさを使わない")
        XCTAssertEqual(source.components(separatedBy: "PadSideBySideLayout.typewriterBlockKeyFontSize").count - 1, 2,
                       "ラテン文字と数字と記号の 2 か所で同じ大きさを使う")
    }

    // 4015(ユーザ指定): 左端のアイコン。熙 は横画面でひと回り、縦画面でふた回り小さく。^_^ は縦横とも少しだけ小さく。
    // 絵文字・記号は 1.5 倍のまま
    func testPadSideBySidePanelSwitchIconScales() {
        func size(_ title: String, _ isLandscape: Bool) -> CGFloat {
            let base = LongPressVerticalCandidatePanel.iconByLabel[title]?.size ?? 0
            return base * PadSideBySideLayout.panelSwitchIconScale(title: title, isLandscape: isLandscape)
        }
        XCTAssertEqual(size("単漢字", true), 20.8, accuracy: 0.01)
        XCTAssertEqual(size("単漢字", false), 18.4, accuracy: 0.01)
        XCTAssertEqual(size("顔文字", true), 17.55, accuracy: 0.01)
        XCTAssertEqual(size("顔文字", false), 17.55, accuracy: 0.01)
        XCTAssertEqual(size("絵文字", true), 33, accuracy: 0.01)
        XCTAssertEqual(size("絵文字", false), 33, accuracy: 0.01)
        XCTAssertEqual(size("記号", true), 22.5, accuracy: 0.01)
        XCTAssertEqual(size("記号", false), 22.5, accuracy: 0.01)
        XCTAssertLessThan(size("単漢字", false), size("単漢字", true))
        XCTAssertLessThan(size("単漢字", true), 24)
    }

    // 4014(ユーザ指定): 縦画面でも、ラテン文字が 3×3 のときは数字の列を出す(列が少なく幅が余る。かなは 3×3+わ でも 5×2 でも)。
    // QWERTY/AZERTY の縦画面は今までどおり隠す([123]で切り替える)。横画面はいつも出す
    func testPadSideBySidePortraitShowsNumberPadForFlickLatin() {
        func shows(_ isLandscape: Bool, _ kana: KanaLayoutMode, _ latin: LatinLayoutMode) -> Bool {
            PadSideBySideLayout.showsNumberPad(isLandscape: isLandscape, kanaLayoutMode: kana, latinLayoutMode: latin)
        }
        XCTAssertTrue(shows(false, .threeByThreePlusWa, .flick))
        XCTAssertFalse(shows(false, .threeByThreePlusWa, .qwerty))
        XCTAssertFalse(shows(false, .threeByThreePlusWa, .azerty))
        XCTAssertTrue(shows(false, .fiveByTwo, .flick))
        XCTAssertFalse(shows(false, .fiveByTwo, .qwerty))
        XCTAssertFalse(shows(false, .fiveByTwo, .azerty))
        for kana in [KanaLayoutMode.threeByThreePlusWa, .fiveByTwo] {
            for latin in [LatinLayoutMode.flick, .qwerty, .azerty] {
                XCTAssertTrue(shows(true, kana, latin))
            }
        }
        // 縦画面 834pt(列の間 12×4)。数字も並べるときは かなを広げず、どのキーも同じ幅。比は 1:3:3:3:1.5 で 1 あたり 770/11.5
        let widths = PadSideBySideLayout.columnWidths(
            columns: PadSideBySideLayout.columns(showsNumberPad: true, order: .standard),
            availableWidth: 818,
            kanaLayoutMode: .threeByThreePlusWa,
            latinLayoutMode: .flick,
            isPortrait: true
        )
        XCTAssertEqual(widths, [66, 200, 200, 200, 100])
        // かな 5×2: 比は 1:5:3:3:1.5 で 1 あたり 770/13.5(1 キー約 57pt)
        let fiveByTwo = PadSideBySideLayout.columnWidths(
            columns: PadSideBySideLayout.columns(showsNumberPad: true, order: .standard),
            availableWidth: 818,
            kanaLayoutMode: .fiveByTwo,
            latinLayoutMode: .flick,
            isPortrait: true
        )
        XCTAssertEqual(fiveByTwo, [57, 285, 171, 171, 85])
        // 横画面の幅の決め方は変えない(isPortrait を省く=数字の列があれば横画面)
        XCTAssertEqual(
            PadSideBySideLayout.columnWidths(
                columns: PadSideBySideLayout.columns(showsNumberPad: true, order: .standard), availableWidth: 1178,
                kanaLayoutMode: .threeByThreePlusWa, latinLayoutMode: .qwerty, isPortrait: false
            ),
            [89, 178, 594, 178, 89]
        )
    }

    // 左端の切り替えの並び: 上から 単漢字・絵文字・顔文字・記号(4008 で 記号 と 単漢字 を入れ替え)。
    // どれも面選択のパレットのアイコンがある(字でなくアイコンで出す)
    func testPadSideBySidePanelSwitchOrderAndIcons() {
        XCTAssertEqual(PadSideBySideLayout.panelSwitchTitles, ["単漢字", "絵文字", "顔文字", "記号"])
        XCTAssertEqual(
            PadSideBySideLayout.panelSwitchTitles.compactMap { KeyboardPanelRouting.panelTarget(forPaletteLabel: $0) },
            [.kanjiRadical, .emoji, .kaomoji, .symbols]
        )
        XCTAssertEqual(
            PadSideBySideLayout.panelSwitchTitles.compactMap { LongPressVerticalCandidatePanel.iconByLabel[$0]?.text },
            ["熙", "☺︎", "^_^", "⌘"]
        )
    }

    // iPad の面の一覧は詰めて並べる(ユーザ指定 4010): 絵文字 縦 12/横 16、顔文字 8、記号 16、部首 縦 10/横 15、字 縦 12/横 16。
    // iPhone(iPad 用の配列を使わないとき)は従来の 絵文字 9・顔文字 5・記号 8 のまま
    @MainActor
    func testPadSideBySidePanelGridsUseDenserColumns() {
        typealias Grid = PadSideBySideLayout.PanelGrid
        let expected: [(Grid, portrait: Int, landscape: Int)] = [
            (.emoji, 12, 16), (.kaomoji, 8, 8), (.symbols, 16, 16), (.radicals, 10, 15), (.kanjiCharacters, 12, 16)
        ]
        for (grid, portrait, landscape) in expected {
            XCTAssertEqual(PadSideBySideLayout.panelColumnCount(grid, isLandscape: false), portrait, "\(grid) 縦")
            XCTAssertEqual(PadSideBySideLayout.panelColumnCount(grid, isLandscape: true), landscape, "\(grid) 横")
        }
        var root = makeTestKeyboardRootView(containerFrame: CGRect(x: 0, y: 0, width: 834, height: 275))
        XCTAssertEqual([root.emojiGridColumns.count, root.symbolGridColumns.count, root.kaomojiMaxColumns], [9, 8, 5], "iPhone")
        root.usesPadSideBySideLayout = true
        XCTAssertEqual([root.emojiGridColumns.count, root.symbolGridColumns.count, root.kaomojiMaxColumns], [12, 16, 8], "iPad 縦")
        XCTAssertEqual(root.panelGridColumnCount(.radicals, phone: 7), 10)
        root.padSideBySideIsLandscape = true
        XCTAssertEqual([root.emojiGridColumns.count, root.symbolGridColumns.count, root.kaomojiMaxColumns], [16, 16, 8], "iPad 横")
        XCTAssertEqual(root.panelGridColumnCount(.kanjiCharacters, phone: 9), 16)
    }

    // 4010(ユーザ報告): iPad で回転すると、前の向きで測ったセル幅のまま並べ直され、絵文字が縦で 11 列(横 16 列の幅)になっていた。
    // 幅が変わったらセルの大きさを測り直す(WidthTrackingGridCollectionView)。横 1178pt・16 列 → 縦 818pt・12 列 → 横 に戻す
    @MainActor
    func testGridRemeasuresCellsWhenWidthAndColumnCountChange() {
        final class Source: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
            var columnCount = 16
            func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { 60 }
            func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
                collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath)
            }
            func collectionView(
                _ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath
            ) -> CGSize {
                let available = collectionView.bounds.width - 2 * CGFloat(columnCount - 1)
                return CGSize(width: floor(available / CGFloat(columnCount)), height: 28)
            }
        }
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        let source = Source()
        let grid = WidthTrackingGridCollectionView(frame: CGRect(x: 0, y: 0, width: 1178, height: 158), collectionViewLayout: layout)
        grid.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "cell")
        grid.dataSource = source
        grid.delegate = source
        func firstRowCount() -> Int {
            grid.setNeedsLayout()
            grid.layoutIfNeeded()
            let frames = (0..<30).compactMap { grid.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))?.frame }
            guard let top = frames.first?.minY else { return 0 }
            return frames.filter { abs($0.minY - top) < 0.5 }.count
        }
        XCTAssertEqual(firstRowCount(), 16, "横")
        source.columnCount = 12
        grid.frame = CGRect(x: 0, y: 0, width: 818, height: 158)
        XCTAssertEqual(firstRowCount(), 12, "縦(測り直さないと 11)")
        source.columnCount = 16
        grid.frame = CGRect(x: 0, y: 0, width: 1178, height: 158)
        XCTAssertEqual(firstRowCount(), 16, "横に戻す(測り直さないと 17)")
    }

    // 数字の配列: clavier は calculette で出す。数値の欄で開いたときは iPhone と同じく téléphone
    func testPadSideBySideNumberLayoutMapsClavier() {
        XCTAssertEqual(PadSideBySideLayout.numberLayoutMode(setting: .clavier, initialInputMode: .kana), .calculette)
        XCTAssertEqual(PadSideBySideLayout.numberLayoutMode(setting: .clavier, initialInputMode: .number), .telephone)
        XCTAssertEqual(PadSideBySideLayout.numberLayoutMode(setting: .calculette, initialInputMode: .number), .calculette)
        XCTAssertEqual(PadSideBySideLayout.numberLayoutMode(setting: .telephone, initialInputMode: .kana), .telephone)
    }

    // ラテン文字のシフト: 1 回なら 1 字だけ大文字、固定なら続く。ラテン文字でない記号はシフトを消費しない
    func testPadSideBySideLatinShift() {
        func output(_ text: String, _ shift: LatinShiftState) -> String {
            let result = PadSideBySideLayout.latinOutput(text, shiftState: shift)
            return "\(result.text) \(result.nextShiftState)"
        }
        XCTAssertEqual(output("a", .on), "A off")
        XCTAssertEqual(output("é", .on), "É off")
        XCTAssertEqual(output("a", .locked), "A locked")
        XCTAssertEqual(output("a", .off), "a off")
        XCTAssertEqual(output("@", .on), "@ on")
        XCTAssertEqual(PadSideBySideLayout.toggledShiftState(.off), .on)
        XCTAssertEqual(PadSideBySideLayout.toggledShiftState(.on), .off)
        XCTAssertEqual(PadSideBySideLayout.toggledShiftState(.locked), .off)
    }

    // 4013(ユーザ指定): iPad のラテン文字の束。QWERTY にも右シフト、最下段の / と . の間に[123]、
    // [123]で出す数字と記号の配列は iPhone の clavier の 3 段+最下段(空白の位置に[abc]、削除の位置に右シフト)
    func testPadSideBySideLatinBlockRightShiftAndNumberSwitch() {
        let shiftToken = FlickKanaLayout.latinShiftKeyToken
        func centers(_ row: [FlickKanaSet]) -> [String] {
            row.map { $0.center == shiftToken ? "⇧" : $0.center }
        }
        // QWERTY の 3 段めに右シフトを足す。iPhone の行(latinRows)は 左シフト+7 字のまま
        let qwerty = FlickKanaLayout.latinRows(for: .littlebear, layoutMode: .qwerty)
        XCTAssertEqual(centers(qwerty[2]), ["⇧", "z", "x", "c", "v", "b", "n", "m"])
        let padQwerty = PadSideBySideLayout.latinRowsAddingRightShift(qwerty, layoutMode: .qwerty)
        XCTAssertEqual(centers(padQwerty[2]), ["⇧", "z", "x", "c", "v", "b", "n", "m", "⇧"])
        XCTAssertEqual(Set(padQwerty[2].map(\.id)).count, 9, "左右のシフトは別のキーとして並ぶ")
        XCTAssertEqual(padQwerty[0], qwerty[0])
        XCTAssertEqual(padQwerty[1], qwerty[1])
        // AZERTY はもとから左右にある。3×3 は変えない
        let azerty = FlickKanaLayout.latinRows(for: .littlebear, layoutMode: .azerty)
        XCTAssertEqual(PadSideBySideLayout.latinRowsAddingRightShift(azerty, layoutMode: .azerty), azerty)
        XCTAssertEqual(centers(azerty[2]), ["⇧", "w", "x", "c", "v", "b", "n", "⇧"])
        let flick = FlickKanaLayout.latinRows(for: .littlebear, layoutMode: .flick)
        XCTAssertEqual(PadSideBySideLayout.latinRowsAddingRightShift(flick, layoutMode: .flick), flick)

        // 最下段(アポストロフィーの右): / と . の間に空白。[123]/[abc] は右端の列(4144、ユーザ指定)
        let space = PadSideBySideLayout.latinSpaceToken
        XCTAssertEqual(PadSideBySideLayout.typewriterBottomRowKeys(showsNumbers: false, isShifted: false), ["@", "/", space, ".", "-"])
        XCTAssertEqual(PadSideBySideLayout.typewriterBottomRowKeys(showsNumbers: false, isShifted: true), ["@", "/", space, ".", "-"])
        XCTAssertEqual(PadSideBySideLayout.typewriterBottomRowKeys(showsNumbers: true, isShifted: false), ["@", "/", space, ".", "-"])
        XCTAssertEqual(PadSideBySideLayout.typewriterBottomRowKeys(showsNumbers: true, isShifted: true), ["・", "〜", space, "…", "±"])
        XCTAssertNotEqual(space, shiftToken)

        // 右端の列(4153、ユーザ指定)。上から 削除 1・[123/abc](QWERTY/AZERTY)または空白(3×3)1・改行 2。
        // 地球儀が要るときは最下段に 1 段、改行は 1 段。どれも合計 4 段(左の列と高さがそろう)
        func slots(_ typewriter: Bool, _ globe: Bool) -> [String] {
            PadSideBySideLayout.actionColumnSlots(usesTypewriterLatinLayout: typewriter, showsNextKeyboardKey: globe)
                .map { "\($0.slot):\($0.rows)" }
        }
        XCTAssertEqual(slots(true, false), ["delete:1.0", "latinBlockSwitch:1.0", "returnKey:2.0"])
        XCTAssertEqual(slots(true, true), ["delete:1.0", "latinBlockSwitch:1.0", "returnKey:1.0", "nextKeyboard:1.0"])
        XCTAssertEqual(slots(false, false), ["delete:1.0", "space:1.0", "returnKey:2.0"])
        XCTAssertEqual(slots(false, true), ["delete:1.0", "space:1.0", "returnKey:1.0", "nextKeyboard:1.0"])
        // 数字の列が出ているとき(4162、ユーザ指定)は QWERTY/AZERTY でも真ん中が空白、[123/abc] は最下段の空白の右
        XCTAssertEqual(
            PadSideBySideLayout.actionColumnSlots(usesTypewriterLatinLayout: true, showsNextKeyboardKey: false, showsNumberColumn: true)
                .map { "\($0.slot):\($0.rows)" },
            ["delete:1.0", "space:1.0", "returnKey:2.0"]
        )
        let blockSwitch = PadSideBySideLayout.latinBlockSwitchToken
        XCTAssertEqual(PadSideBySideLayout.typewriterBottomRowKeys(showsNumbers: false, isShifted: false, includesBlockSwitch: true),
                       ["@", "/", space, blockSwitch, ".", "-"])
        XCTAssertEqual(PadSideBySideLayout.typewriterBottomRowKeys(showsNumbers: true, isShifted: true, includesBlockSwitch: true),
                       ["・", "〜", space, blockSwitch, "…", "±"])
        for typewriter in [true, false] {
            for globe in [true, false] {
                let total = PadSideBySideLayout.actionColumnSlots(usesTypewriterLatinLayout: typewriter, showsNextKeyboardKey: globe)
                    .reduce(CGFloat(0)) { $0 + $1.rows }
                XCTAssertEqual(total, 4, "typewriter=\(typewriter) globe=\(globe)")
            }
        }
        // 1.5 段の高さは 段 1.5 個+隙間 0.5 個(2 つ並べると 3 段+隙間 2 個=3 段ぶんの高さに一致)
        XCTAssertEqual(PadSideBySideLayout.actionSlotHeight(rows: 1.5, rowHeight: 40, spacing: 6), 63)
        XCTAssertEqual(PadSideBySideLayout.actionSlotHeight(rows: 1.5, rowHeight: 40, spacing: 6) * 2 + 6, 40 * 3 + 6 * 2)
        XCTAssertEqual(PadSideBySideLayout.actionSlotHeight(rows: 2, rowHeight: 40, spacing: 6), 86)
        XCTAssertEqual(PadSideBySideLayout.actionSlotHeight(rows: 1, rowHeight: 40, spacing: 6), 40)

        // 最下段の空白以外のキーは 3 段めのキー(AZERTY は 8 個: ⇧ w x c v b n ⇧)と同じ幅。空白が残りを取る
        let keyWidth = PadSideBySideLayout.typewriterBottomRowKeyWidth(totalWidth: 800, thirdRowKeyCount: 8, spacing: 8)
        XCTAssertEqual(keyWidth, 93)
        let spaceWidth = 800 - keyWidth * 5 - 8 * 5
        XCTAssertGreaterThan(spaceWidth, keyWidth * 2, "空白は 2 キーぶんより広い")
        XCTAssertEqual(PadSideBySideLayout.typewriterBottomRowKeyWidth(totalWidth: 800, thirdRowKeyCount: 0, spacing: 8), 0)

        // かな5×2+QWERTY/AZERTY だけ、かなのガイド文字の位置を変える(左右は 20→18.5 で中央へ、上下は 16→18 で外へ。4146)。
        // 3×3+わ と 5×2+3×3 は FlickKeyView の初期値のまま(nil)
        let narrow = PadSideBySideLayout.kanaGuideOffsets(kanaLayoutMode: .fiveByTwo, usesTypewriterLatinLayout: true)
        XCTAssertEqual(narrow?.horizontal, 18.5)
        XCTAssertEqual(narrow?.vertical, 18)
        XCTAssertLessThan(narrow?.horizontal ?? .infinity, FlickKeyView.Metrics.directionHintHorizontalOffset)
        XCTAssertGreaterThan(narrow?.vertical ?? 0, FlickKeyView.Metrics.directionHintVerticalOffset)
        XCTAssertNil(PadSideBySideLayout.kanaGuideOffsets(kanaLayoutMode: .threeByThreePlusWa, usesTypewriterLatinLayout: true))
        XCTAssertNil(PadSideBySideLayout.kanaGuideOffsets(kanaLayoutMode: .threeByThreePlusWa, usesTypewriterLatinLayout: false))
        XCTAssertNil(PadSideBySideLayout.kanaGuideOffsets(kanaLayoutMode: .fiveByTwo, usesTypewriterLatinLayout: false))

        // 候補欄の閉じるキーは『削除・改行の列が右端にあったとしたら、その列の中央』(4148・4151)。
        // 列の並びは中央寄せで、幅の切り捨ての余りは両端に半分ずつ。
        // 幅 [100, 200, 50]・間 12・使える幅 400 → 並びの幅 374、右端 387、削除・改行の列の幅 50 → 中心 362(削除キーの真上)
        XCTAssertEqual(
            PadSideBySideLayout.dismissKeyCenterX(
                columns: [.panelSwitches, .latin, .actions], widths: [100, 200, 50], availableWidth: 400, gap: 12
            ),
            362
        )
        // P.1 で削除・改行の列を左端へ移しても同じ 362(右端の列の中心 337 ではない)
        XCTAssertEqual(
            PadSideBySideLayout.dismissKeyCenterX(
                columns: [.actions, .latin, .panelSwitches], widths: [50, 200, 100], availableWidth: 400, gap: 12
            ),
            362
        )
        XCTAssertNil(
            PadSideBySideLayout.dismissKeyCenterX(columns: [.kana, .latin], widths: [100, 200], availableWidth: 400)
        )

        // 数字と記号の配列の上 3 段は iPhone の clavier と同じ行。3 段めは 左シフト+6 字+右シフト(iPad は削除に差し替えない)
        let clavier = FlickKanaLayout.numberRows(for: .littlebear, layoutMode: .clavier)
        XCTAssertEqual(centers(clavier[0]), ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"])
        XCTAssertEqual(centers(clavier[1]), ["#", "$", "%", "&", "*", "+", "=", ":", ";", ","])
        XCTAssertEqual(centers(clavier[2]), ["⇧", "(", ")", "[", "]", "{", "}", "⇧"])
        let shifted = FlickKanaLayout.numberRows(for: .littlebear, layoutMode: .clavier, isShifted: true)
        XCTAssertEqual(centers(shifted[2]), ["⇧", "<", ">", "『", "』", "「", "」", "⇧"])

        // シフトは 1 字で戻り、固定は戻らない(ラテン文字と同じ)
        XCTAssertEqual(PadSideBySideLayout.shiftStateAfterNumberKey(.on), .off)
        XCTAssertEqual(PadSideBySideLayout.shiftStateAfterNumberKey(.locked), .locked)
        XCTAssertEqual(PadSideBySideLayout.shiftStateAfterNumberKey(.off), .off)
    }

    // iPad 用の配列の高さは面に依らず、4 段(かな 3×3 と同じ)で申告する。
    // 面ごとの申告(iPad の表)のままだと QWERTY(compactActionRow)だけ低く、面を替えるたびに跳ねる
    func testPadSideBySideHeightUsesOneFourRowProfile() {
        let metrics = KeyboardLayoutMetrics.pad
        XCTAssertEqual(PadSideBySideLayout.heightProfile, .kanaThreeByThree)
        XCTAssertNotEqual(
            metrics.preferredHeight(inputs(.compactActionRow, landscape: true, shorterScreenEdge: 834, bottomInset: 20, hasExpandedHeader: true)),
            metrics.preferredHeight(inputs(.kanaThreeByThree, landscape: true, shorterScreenEdge: 834, bottomInset: 20, hasExpandedHeader: true))
        )
    }

    // 本物の面を描き、各列のキーが置かれた位置で生タッチすると、そのキー 1 つが緑になることを確かめる。
    // 横画面 1194pt: かな(3×3)・ラテン文字(3×3 フリック)・数字がこの順。縦画面 834pt: 数字が無く、ラテン文字が右へ広がる
    @MainActor
    func testPadSideBySideSurfaceDrawsEachColumnInOrder() throws {
        // 位置は列の幅(横: 141/282/282/282/141、縦のラテン文字 3×3: 66/200/200/200/100(4014 で数字の列も出す)、
        // 縦の QWERTY: 48/180/481/72(4008 で左端を細く・かなを広く)。列の間 12)とキーの数(隙間 6)から手で求めた中心。
        // 段は下寄せ(下の余白 20、4 段 206pt)の 1 段め
        let cases: [(width: CGFloat, showsNumberPad: Bool, latin: LatinLayoutMode, points: [String: CGFloat])] = [
            (1194, true, .flick, ["かな あ": 207, "ラテン文字 a": 597, "数字 8": 891]),
            (834, false, .flick, ["かな あ": 119, "ラテン文字 a": 331, "数字 8": 612]),
            (834, false, .qwerty, ["かな あ": 96, "ラテン文字 q": 282])
        ]
        let height: CGFloat = 290
        let rowCenterY: CGFloat = height - 20 - 206 + 23.5
        for testCase in cases {
            RawPressHighlight.resetForTesting()
            defer { RawPressHighlight.resetForTesting() }
            var root = makeTestKeyboardRootView(
                containerFrame: CGRect(x: 0, y: 0, width: testCase.width, height: height),
                latinLayoutMode: testCase.latin
            )
            root.layoutMetrics = .pad
            root.usesPadSideBySideLayout = true
            root.padSideBySideIsLandscape = testCase.showsNumberPad
            let size = CGSize(width: testCase.width, height: height)
            let host = UIHostingController(
                rootView: root
                    .environment(\.verticalSizeClass, .regular)
                    .frame(width: size.width, height: size.height))
            host.safeAreaRegions = []
            let window = UIWindow(frame: CGRect(origin: .zero, size: size))
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }

            // 触れる前に 1 度描いて落ち着かせる(最初の描画の前に触れると、キーの枠がまだ登録されておらず緑にならない)
            XCTAssertNil(try renderedGreenBounds(of: window, settling: host.view), "幅\(testCase.width): 触れる前は緑が無い")
            let finger = NSObject()
            let touch = ObjectIdentifier(finger)
            for (label, x) in testCase.points {
                let point = CGPoint(x: x, y: rowCenterY)
                RawPressHighlight.touchBegan(id: touch, at: point)
                let green = try renderedGreenBounds(of: window, settling: host.view)
                RawPressHighlight.touchEnded(id: touch)
                let bounds = try XCTUnwrap(green, "幅\(testCase.width) \(label): キーが緑になる")
                XCTAssertTrue(bounds.contains(point), "幅\(testCase.width) \(label) 緑=\(bounds)")
                XCTAssertLessThan(bounds.width, 130, "幅\(testCase.width) \(label): 緑は 1 つのキーだけ 緑=\(bounds)")
            }
        }
    }

    // iPad 用の配列の最下段と、絵文字の面の下段バーは、下端が同じ位置に来る(4008、ユーザ報告)。
    // iPad は窓が中身(候補欄+4 段)より高く、iPad 用の配列は下寄せ・面は上寄せだったので、余りのぶん面の下端が上にずれていた。
    // 余りを面の上のまとまりに回して埋める(portraitPanelSlack)。窓の高さは iPad の申告(275)と、余りが大きい場合(290)の両方で確かめる
    @MainActor
    func testPadSideBySidePanelBottomEdgeMatchesPadFace() throws {
        for width in [CGFloat(834), 1194] {
            for height in [CGFloat(275), 290] {
                var bottoms: [KeyboardInputMode: Int] = [:]
                for mode in [KeyboardInputMode.kana, .emoji] {
                    var root = makeTestKeyboardRootView(
                        containerFrame: CGRect(x: 0, y: 0, width: width, height: height),
                        initialInputMode: mode
                    )
                    root.layoutMetrics = .pad
                    root.usesPadSideBySideLayout = true
                    root.padSideBySideIsLandscape = width > 1000
                    root.faceHeight = height
                    let size = CGSize(width: width, height: height)
                    let host = UIHostingController(
                        rootView: root
                            .environment(\.verticalSizeClass, .regular)
                            .frame(width: size.width, height: size.height))
                    host.safeAreaRegions = []
                    let window = UIWindow(frame: CGRect(origin: .zero, size: size))
                    window.rootViewController = host
                    window.isHidden = false
                    defer { window.isHidden = true }
                    // 面は自然な高さを測ってから置き直すので、1 度描いて落ち着かせてから測る
                    _ = try renderedPixels(of: window, settling: host.view)
                    bottoms[mode] = try XCTUnwrap(
                        try lowestDrawnRow(of: window, settling: host.view),
                        "幅\(width) 高さ\(height) \(mode): 何か描かれている"
                    )
                }
                let kana = try XCTUnwrap(bottoms[.kana]), emoji = try XCTUnwrap(bottoms[.emoji])
                XCTAssertLessThanOrEqual(abs(kana - emoji), 1, "幅\(width) 高さ\(height): 下端 かな=\(kana) 絵文字=\(emoji)")
                // 下の余白は 20pt(キーの影のぶん 1〜2pt の幅を見る)
                XCTAssertLessThanOrEqual(abs(kana - (Int(height) - 20)), 2, "幅\(width) 高さ\(height): かな の下端=\(kana)")
            }
        }
    }
}

// 描かれたものの最下行(背景=左下隅の色と違う画素がある、いちばん下の行。倍率 1 なので pt)
@MainActor
private func lowestDrawnRow(of window: UIWindow, settling view: UIView) throws -> Int? {
    let (buffer, width, height) = try renderedPixels(of: window, settling: view)
    let cornerOffset = ((height - 1) * width) * 4
    let corner = (Int(buffer[cornerOffset]), Int(buffer[cornerOffset + 1]), Int(buffer[cornerOffset + 2]))
    for y in stride(from: height - 1, through: 0, by: -1) {
        for x in 0..<width {
            let offset = (y * width + x) * 4
            if abs(Int(buffer[offset]) - corner.0) > 6
                || abs(Int(buffer[offset + 1]) - corner.1) > 6
                || abs(Int(buffer[offset + 2]) - corner.2) > 6 {
                return y
            }
        }
    }
    return nil
}

// テスト補助(3943): 触れた瞬間の緑を、本物の FlickKeyView を描いて確かめるための入れ物。字だけを差し替えられる
@Observable
private final class RawPressHighlightProbeModel {
    var kana = FlickKanaSet(label: "ま", center: "ま", up: "む", right: "め", down: "も", left: "み")
}

private struct RawPressHighlightProbeView: View {
    let model: RawPressHighlightProbeModel

    var body: some View {
        FlickKeyView(kana: model.kana) { _ in }
            .frame(width: 64, height: 58)
    }
}

// テスト補助(3945): ウインドウを描いて 1 点の色(RGBA)を取る。描き直しを待ってから描く
@MainActor
private func renderedPixel(of window: UIWindow, settling view: UIView, at sample: CGPoint) throws -> [UInt8] {
    let (buffer, width, _) = try renderedPixels(of: window, settling: view)
    // バッファの先頭の行が画像の上端
    let offset = (Int(sample.y) * width + Int(sample.x)) * 4
    return Array(buffer[offset..<offset + 4])
}

// ウインドウを描いた RGBA の画素(1pt = 1 画素)
private func renderedPixels(of window: UIWindow, settling view: UIView) throws -> (buffer: [UInt8], width: Int, height: Int) {
    view.setNeedsLayout()
    view.layoutIfNeeded()
    CATransaction.flush()
    // 描き直しを待つ。重い実行でも足りるよう長めに取る
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    let size = window.bounds.size
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(bounds: CGRect(origin: .zero, size: size), format: format).image { context in
        window.layer.render(in: context.cgContext)
    }
    let width = Int(size.width), height = Int(size.height)
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    let context = try XCTUnwrap(CGContext(
        data: &buffer, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(try XCTUnwrap(image.cgImage), in: CGRect(origin: .zero, size: size))
    return (buffer, width, height)
}

// ウインドウを描いて、緑の画素(押している間のキーの地の色)を囲む枠を返す。緑がまとまって無ければ nil
private func renderedGreenBounds(of window: UIWindow, settling view: UIView) throws -> CGRect? {
    let (buffer, width, height) = try renderedPixels(of: window, settling: view)
    var count = 0
    var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
    for y in 0..<height {
        for x in 0..<width {
            let offset = (y * width + x) * 4
            let red = Int(buffer[offset]), green = Int(buffer[offset + 1]), blue = Int(buffer[offset + 2])
            guard green > 110, green - red > 45, green - blue > 25 else {
                continue
            }
            count += 1
            minX = min(minX, x)
            maxX = max(maxX, x)
            minY = min(minY, y)
            maxY = max(maxY, y)
        }
    }
    guard count > 1000 else {
        return nil
    }
    return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
}

private func colorDistance(_ a: [UInt8], _ b: [UInt8]) -> Int {
    zip(a, b).prefix(3).map { abs(Int($0) - Int($1)) }.max() ?? 0
}

// テスト補助(3943): 字と枠を別々に渡す書き方
private extension RawPressHighlight {
    static func register(keyID: String, frame: CGRect, replacing oldFrame: CGRect) {
        register(Entry(keyID: keyID, frame: frame), replacingFrame: oldFrame)
    }

    static func unregister(keyID: String, frame: CGRect) {
        unregister(Entry(keyID: keyID, frame: frame))
    }
}

private extension RawPressHighlight.KeyState {
    // 押されている枠(1 つだけのときの確認用)
    var pressedFrame: CGRect? {
        pressedFrames.first
    }
}

// テスト補助(3996): 長押しの盤を持つラテン文字のキー(FlickKeyView)の、字・盤の中身・出し入れを変える入れ物
@Observable
private final class LongPressKeyProbeModel {
    var showsKey = true
    var center = "o"
    var candidates = ["ô", "ö", "ò"]
}

private struct LongPressKeyProbeView: View {
    let model: LongPressKeyProbeModel
    var body: some View {
        VStack {
            if model.showsKey {
                FlickKeyView(
                    kana: FlickKanaSet(label: model.center, center: model.center, up: "", right: "", down: "", left: ""),
                    onCommit: { _ in },
                    longPressCandidates: model.candidates
                )
                .frame(width: 40, height: 50)
            } else {
                Color.clear.frame(width: 40, height: 50)
            }
        }
    }
}

extension KeyboardLayoutMetricsTests {
    // 3996(実機 3994 の削除キーの記録: 生タッチ 枠の重なり 先=o 枠=o / ⌫ kana): かなの面に切り替えた後も AZERTY の o の
    // 長押しの枠が残り、削除キーの合図を奪っていた。外すかどうかを外す時点の盤の中身で決めていたので、盤が空になってから
    // 消えると外さなかった。字が変わったときも前の字の枠が残った
    @MainActor
    func testLongPressKeyFrameIsRemovedEvenIfCandidatesEmptiedFirst() {
        func run(_ change: (LongPressKeyProbeModel) -> Void, label: String) {
            RawTouchLongPress.resetForTesting()
            defer { RawTouchLongPress.resetForTesting() }
            let model = LongPressKeyProbeModel()
            let host = UIHostingController(rootView: LongPressKeyProbeView(model: model))
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            func settle() {
                CATransaction.flush()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            }
            settle()
            XCTAssertNotNil(RawTouchLongPress.registeredFrame(for: "o"), "\(label): 表示で登録")
            change(model)
            settle()
            XCTAssertNil(RawTouchLongPress.registeredFrame(for: "o"), "\(label): o の枠が残った")
        }
        run({ $0.candidates = []; $0.showsKey = false }, label: "盤が空になってから消える")
        run({ $0.candidates = [] }, label: "盤が空になる")
        run({ $0.center = "p" }, label: "字が変わる")
    }

    // 3996: 削除キーも、同じビューのまま名前(面・配列で変わる)だけが変わったら前の名前の枠を外す
    @MainActor
    func testDeleteKeyFrameFollowsKeyIDChange() {
        RawTouchLongPress.resetForTesting()
        defer { RawTouchLongPress.resetForTesting() }
        let model = DeleteKeyIDProbeModel()
        let host = UIHostingController(rootView: DeleteKeyIDProbeView(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func settle() {
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        settle()
        XCTAssertNotNil(RawTouchLongPress.registeredFrame(for: "⌫ latin"))
        model.keyID = "⌫ kana"
        settle()
        XCTAssertNil(RawTouchLongPress.registeredFrame(for: "⌫ latin"), "前の名前の枠が残った")
        XCTAssertNotNil(RawTouchLongPress.registeredFrame(for: "⌫ kana"))
    }
}

@Observable
private final class DeleteKeyIDProbeModel {
    var keyID = "⌫ latin"
}

private struct DeleteKeyIDProbeView: View {
    let model: DeleteKeyIDProbeModel
    var body: some View {
        ActionKeyButton(title: "⌫", repeatsWhileHolding: true, rawTouchKeyID: model.keyID, action: {})
            .frame(width: 80, height: 50)
    }
}

// テスト補助(3993): 生タッチの枠を登録する本物の削除キー(ActionKeyButton)を出し入れする入れ物
@Observable
private final class StripProbeModel {
    var showsKey = true
    var appear = 0
    var disappear = 0
}

private struct StripProbeView: View {
    let model: StripProbeModel
    var body: some View {
        VStack {
            if model.showsKey {
                ActionKeyButton(title: "⌫", repeatsWhileHolding: true, rawTouchKeyID: "⌫ probe", action: {})
                    .frame(width: 80, height: 50)
                    .onAppear { model.appear += 1 }
                    .onDisappear { model.disappear += 1 }
            } else {
                Color.clear.frame(width: 80, height: 50)
            }
        }
    }
}

extension KeyboardLayoutMetricsTests {
    // 3993(テスター報告 3991 の調査): 削除キーの生タッチの枠が、面の出し入れのどの手順で残り・消えるか。
    // 面の中身を外す手順(stripHostingViewForRelease)では onDisappear が来て枠は消える。残るのはウインドウを隠しただけの
    // とき(onDisappear が来ない)。ウインドウから外して戻したキーは、3992 までは枠を外したまま登録し直さなかった
    @MainActor
    func testRawTouchFrameRegistrationAcrossFaceTeardown() {
        let expectedAfter: [String: Bool] = [
            "面の切り替え": false, "隠してから外す": false, "表示中に外す": false, "外すだけ(中身は残す)": false,
            "隠すだけ": true, "隠して再表示": true, "隠したまま外す": false, "ウインドウから外して戻す": true,
        ]
        func settle() {
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        func registered() -> String {
            RawTouchLongPress.registeredFrame(for: "⌫ probe").map { NSCoder.string(for: $0) } ?? "なし"
        }
        for scenario in ["面の切り替え", "隠してから外す", "表示中に外す", "外すだけ(中身は残す)", "隠すだけ",
                         "隠して再表示", "隠したまま外す", "ウインドウから外して戻す"] {
            RawTouchLongPress.resetForTesting()
            let model = StripProbeModel()
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
            let root = UIViewController()
            window.rootViewController = root
            window.isHidden = false
            var host: UIHostingController<StripProbeView>? = UIHostingController(rootView: StripProbeView(model: model))
            root.addChild(host!)
            host!.view.frame = root.view.bounds
            root.view.addSubview(host!.view)
            host!.didMove(toParent: root)
            settle()
            var steps = ["表示 appear=\(model.appear) 枠=\(registered())"]
            func strip() {
                guard let h = host else { return }
                h.willMove(toParent: nil)
                h.view.removeFromSuperview()
                h.removeFromParent()
                for subview in h.view.subviews { subview.removeFromSuperview() }
                h.view.layer.sublayers?.forEach { $0.removeFromSuperlayer() }
                h.view.layer.contents = nil
                host = nil
            }
            switch scenario {
            case "面の切り替え":
                model.showsKey = false
            case "隠してから外す":
                root.view.removeFromSuperview()
                settle()
                steps.append("隠した disappear=\(model.disappear) 枠=\(registered())")
                strip()
            case "表示中に外す":
                strip()
            case "外すだけ(中身は残す)":
                host?.willMove(toParent: nil)
                host?.view.removeFromSuperview()
                host?.removeFromParent()
                host = nil
            case "隠して再表示":
                window.isHidden = true
                settle()
                steps.append("隠した disappear=\(model.disappear) 枠=\(registered())")
                window.isHidden = false
                settle()
                steps.append("再表示 appear=\(model.appear)")
            case "隠したまま外す":
                window.isHidden = true
                settle()
                steps.append("隠した disappear=\(model.disappear) 枠=\(registered())")
                strip()
            case "ウインドウから外して戻す":
                root.view.removeFromSuperview()
                settle()
                steps.append("外した disappear=\(model.disappear) 枠=\(registered())")
                window.addSubview(root.view)
                settle()
                steps.append("戻した appear=\(model.appear)")
            default:
                window.isHidden = true
            }
            settle()
            steps.append("後 disappear=\(model.disappear) 枠=\(registered())")
            XCTAssertEqual(RawTouchLongPress.registeredFrame(for: "⌫ probe") != nil, expectedAfter[scenario],
                           "\(scenario): " + steps.joined(separator: " → "))
            window.isHidden = true
        }
        RawTouchLongPress.resetForTesting()
    }
}

// P.1 iPad の列の並び(PadColumnOrder)。保存の文字列の読み書き、ドラッグの並べ替え、列への写し、設定画面に出す端末
final class PadColumnOrderTests: XCTestCase {
    private func names(_ order: PadColumnOrder) -> [String] {
        order.elements.map(\.rawValue)
    }

    private func source(_ relativePath: String) throws -> String {
        try String(contentsOfFile: "\(ecrituRepositoryRoot)/\(relativePath)", encoding: .utf8)
    }

    // MARK: - 保存の文字列

    func testStandardOrderIsTheLayoutBeforeP1() {
        XCTAssertEqual(PadColumnOrder.standardEncoded, "switches,kana,latin,number,actions")
    }

    func testEmptyValueDecodesToStandardOrder() {
        XCTAssertEqual(names(PadColumnOrder(decoding: "")), ["switches", "kana", "latin", "number", "actions"])
    }

    func testCompleteValueDecodesInSavedOrder() {
        XCTAssertEqual(
            names(PadColumnOrder(decoding: "kana,switches,latin,number,actions")),
            ["kana", "switches", "latin", "number", "actions"]
        )
    }

    func testMissingElementsAreAppendedInStandardOrder() {
        XCTAssertEqual(
            names(PadColumnOrder(decoding: "kana,latin")),
            ["kana", "latin", "switches", "number", "actions"]
        )
    }

    func testUnknownAndRepeatedNamesAreDropped() {
        XCTAssertEqual(
            names(PadColumnOrder(decoding: "kana,kana,foo,latin")),
            ["kana", "latin", "switches", "number", "actions"]
        )
    }

    func testBrokenValueDecodesToStandardOrder() {
        XCTAssertEqual(names(PadColumnOrder(decoding: ",,?;")), ["switches", "kana", "latin", "number", "actions"])
    }

    // 書くときは常に正規の形(空白・欠け・重なりの無い 5 つ)
    func testEncodingIsCanonical() {
        XCTAssertEqual(PadColumnOrder(decoding: " latin , kana").encoded, "latin,kana,switches,number,actions")
        let saved = "actions,number,latin,kana,switches"
        XCTAssertEqual(PadColumnOrder(decoding: saved).encoded, saved)
    }

    // MARK: - ドラッグの並べ替え(運んでいるチップを指の下の位置へ移す)

    func testMovingRightPlacesTheChipAtTheTargetPosition() {
        XCTAssertEqual(
            names(PadColumnOrder.standard.moving(.switches, onto: .latin)),
            ["kana", "latin", "switches", "number", "actions"]
        )
    }

    func testMovingLeftPlacesTheChipAtTheTargetPosition() {
        XCTAssertEqual(
            names(PadColumnOrder.standard.moving(.actions, onto: .kana)),
            ["switches", "actions", "kana", "latin", "number"]
        )
    }

    func testMovingOntoItselfKeepsTheOrder() {
        XCTAssertEqual(PadColumnOrder.standard.moving(.latin, onto: .latin), PadColumnOrder.standard)
    }

    // 指が かな・ラテン・数字 の上を順に通っても、通り過ぎたチップどうしの順は崩れない(入れ替え方式の崩れの再発防止)
    func testDraggingAcrossSeveralChipsKeepsTheOthersInOrder() {
        var order = PadColumnOrder.standard
        for target in [PadColumnOrder.Element.kana, .latin, .number] {
            order = order.moving(.switches, onto: target)
        }
        XCTAssertEqual(names(order), ["kana", "latin", "number", "switches", "actions"])
    }

    // MARK: - 列への写し

    func testColumnsFollowTheOrderWithNumberPad() {
        let order = PadColumnOrder(decoding: "actions,latin,kana,number,switches")
        XCTAssertEqual(
            PadSideBySideLayout.columns(showsNumberPad: true, order: order),
            [.actions, .latin, .kana, .number, .panelSwitches]
        )
    }

    func testColumnsSkipNumberWhenNumberPadIsHidden() {
        let order = PadColumnOrder(decoding: "actions,latin,kana,number,switches")
        XCTAssertEqual(
            PadSideBySideLayout.columns(showsNumberPad: false, order: order),
            [.actions, .latin, .kana, .panelSwitches]
        )
    }

    // 数字が先頭・中ほどにあっても、4 列のときは残りの順がそのまま
    func testHiddenNumberAtFirstOrMiddleKeepsTheOthersInOrder() {
        XCTAssertEqual(
            PadSideBySideLayout.columns(showsNumberPad: false, order: PadColumnOrder(decoding: "number,kana,switches,latin,actions")),
            [.kana, .panelSwitches, .latin, .actions]
        )
        XCTAssertEqual(
            PadSideBySideLayout.columns(showsNumberPad: false, order: PadColumnOrder(decoding: "kana,latin,number,actions,switches")),
            [.kana, .latin, .actions, .panelSwitches]
        )
    }

    // MARK: - 列の重なり順

    // ユーザ報告: かなを右から 2 番め(編集が右端)にすると、さ・は・ら の右フリックの吹き出しが削除・空白の下に隠れた。
    // かなに触れている間は、かなの列が右隣の編集の列より前
    func testTouchedKanaIsAboveTheActionsColumnOnItsRight() {
        let columns = PadSideBySideLayout.columns(
            showsNumberPad: true, order: PadColumnOrder(decoding: "switches,latin,number,kana,actions")
        )
        XCTAssertEqual(columns.map { PadSideBySideLayout.columnZIndex($0, touchingColumn: .kana) }, [0, 0, 0, 1, 0])
    }

    // 並び(5 列の 120 通り)と触れている列のどの組でも、触れている列だけが一番前(左隣・右隣のどちらにはみ出しても隠れない)
    func testTouchedColumnIsStrictlyFrontmostInEveryOrder() {
        func permutations(_ items: [PadColumnOrder.Element]) -> [[PadColumnOrder.Element]] {
            guard items.count > 1 else { return [items] }
            return items.indices.flatMap { index -> [[PadColumnOrder.Element]] in
                var rest = items
                let head = rest.remove(at: index)
                return permutations(rest).map { [head] + $0 }
            }
        }
        let orders = permutations(PadColumnOrder.Element.allCases)
        XCTAssertEqual(orders.count, 120)
        for elements in orders {
            let encoded = elements.map(\.rawValue).joined(separator: ",")
            for showsNumberPad in [true, false] {
                let columns = PadSideBySideLayout.columns(showsNumberPad: showsNumberPad, order: PadColumnOrder(decoding: encoded))
                for touched in columns {
                    let touchedZ = PadSideBySideLayout.columnZIndex(touched, touchingColumn: touched)
                    for other in columns where other != touched {
                        XCTAssertGreaterThan(
                            touchedZ, PadSideBySideLayout.columnZIndex(other, touchingColumn: touched),
                            "\(encoded) 数字\(showsNumberPad) 触れている \(touched) / \(other)"
                        )
                    }
                }
            }
        }
    }

    // 何も触れていなければ、どの列も同じ高さ(今までの描き順のまま)
    func testNoColumnIsRaisedWhenNothingIsTouched() {
        let columns = PadSideBySideLayout.columns(showsNumberPad: true, order: .standard)
        XCTAssertEqual(columns.map { PadSideBySideLayout.columnZIndex($0, touchingColumn: nil) }, [0, 0, 0, 0, 0])
    }

    // 描画の入口: 縦画面は縦の値、横画面は横の値を使う。縦でもラテン文字 3×3 なら数字を入れて 5 列
    func testRawValueEntryPicksTheOrderOfTheCurrentOrientation() {
        let portrait = "kana,latin,switches,number,actions"
        let landscape = "actions,number,latin,kana,switches"
        func columns(_ isLandscape: Bool, _ showsNumberPad: Bool) -> [PadSideBySideLayout.Column] {
            PadSideBySideLayout.columns(
                portraitOrderRawValue: portrait, landscapeOrderRawValue: landscape,
                isLandscape: isLandscape, showsNumberPad: showsNumberPad
            )
        }
        XCTAssertEqual(columns(false, false), [.kana, .latin, .panelSwitches, .actions])
        XCTAssertEqual(columns(false, true), [.kana, .latin, .panelSwitches, .number, .actions])
        XCTAssertEqual(columns(true, true), [.actions, .number, .latin, .kana, .panelSwitches])
    }

    // 値が無い端末(キーボードは standardEncoded を代わりに読む)は P.1 の前と同じ並び
    func testRawValueEntryWithEmptyValuesKeepsTheLayoutBeforeP1() {
        XCTAssertEqual(
            PadSideBySideLayout.columns(portraitOrderRawValue: "", landscapeOrderRawValue: "", isLandscape: false, showsNumberPad: false),
            [.panelSwitches, .kana, .latin, .actions]
        )
        XCTAssertEqual(
            PadSideBySideLayout.columns(portraitOrderRawValue: "", landscapeOrderRawValue: "", isLandscape: true, showsNumberPad: true),
            [.panelSwitches, .kana, .latin, .number, .actions]
        )
    }

    // MARK: - 設定画面に出す端末

    func testPadSettingsAreAvailableOnlyOnIPad() {
        XCTAssertTrue(PadSettingsVisibility.isAvailable(idiom: .pad, isiOSAppOnMac: false))
        XCTAssertFalse(PadSettingsVisibility.isAvailable(idiom: .phone, isiOSAppOnMac: false))
        XCTAssertFalse(PadSettingsVisibility.isAvailable(idiom: .pad, isiOSAppOnMac: true))
    }

    func testJumpMenuHidesOnlyTheIPadGroupWhenUnavailable() {
        XCTAssertFalse(PadSettingsVisibility.isCardVisible(cardID: "P.1", padSettingsAvailable: false))
        XCTAssertTrue(PadSettingsVisibility.isCardVisible(cardID: "P.1", padSettingsAvailable: true))
        XCTAssertTrue(PadSettingsVisibility.isCardVisible(cardID: "R.1", padSettingsAvailable: false))
        XCTAssertTrue(PadSettingsVisibility.isCardVisible(cardID: "L.6", padSettingsAvailable: false))
    }

    // カードと題字のメニューが同じ判定を使う(アプリのモジュールはテストから import しないので、ソースで見る)
    func testCardAndJumpMenuUseTheSameVisibility() throws {
        let contentView = try source("App/ContentView.swift")
        // P.1 のカードと目印が、判定の if の中にある(if の閉じ括弧より前)
        let condition = try XCTUnwrap(contentView.range(of: "if PadSettingsVisibility.isAvailableOnThisDevice {"))
        let anchor = try XCTUnwrap(
            contentView.range(of: "sectionAnchorID(\"P.1\")", range: condition.upperBound..<contentView.endIndex)
        )
        let guarded = contentView[condition.upperBound..<anchor.lowerBound]
        XCTAssertTrue(guarded.contains("PadColumnOrderSettingsSection("))
        XCTAssertFalse(guarded.contains("\n        }"), "if の塊がカードより前で閉じている")
        XCTAssertEqual(contentView.components(separatedBy: "sectionAnchorID(\"P.1\")").count - 1, 1, "P.1 の目印は 1 つだけ")
        let logoMenu = try source("App/ContentView+LogoMenu.swift")
        XCTAssertTrue(logoMenu.contains("PadSettingsVisibility.isCardVisible("))
        XCTAssertTrue(logoMenu.contains("padSettingsAvailable: PadSettingsVisibility.isAvailableOnThisDevice"))
    }

    // MARK: - 設定のキーと初期設定

    // アプリが書くキーとキーボードが読むキーが同じ文字列
    func testAppAndKeyboardUseTheSameKeys() throws {
        let models = try source("App/SettingsModels.swift")
        XCTAssertTrue(models.contains("static let padPortraitColumnOrder = \"padPortraitColumnOrder\""))
        XCTAssertTrue(models.contains("static let padLandscapeColumnOrder = \"padLandscapeColumnOrder\""))
        XCTAssertEqual(KeyboardViewController.SharedDefaultsKeys.padPortraitColumnOrder, "padPortraitColumnOrder")
        XCTAssertEqual(KeyboardViewController.SharedDefaultsKeys.padLandscapeColumnOrder, "padLandscapeColumnOrder")
    }

    // 戦略的(builtInDefaultValues)・保守的・現代的の 3 つとも、縦横とも standardEncoded
    // (= "switches,kana,latin,number,actions"。testStandardOrderIsTheLayoutBeforeP1)
    func testEveryPresetUsesTheStandardOrder() throws {
        let logoMenu = try source("App/ContentView+LogoMenu.swift")
        for table in ["builtInDefaultValues", "conservativePresetValues", "contemporaryPresetValues"] {
            let start = try XCTUnwrap(logoMenu.range(of: "static let \(table):"), table)
            let end = try XCTUnwrap(logoMenu.range(of: "\n    ]", range: start.upperBound..<logoMenu.endIndex), table)
            let body = logoMenu[start.upperBound..<end.lowerBound]
            for key in ["padPortraitColumnOrder", "padLandscapeColumnOrder"] {
                let prefix = "SettingsKeys.\(key): "
                let usesStandard = body.contains(prefix + "PadColumnOrder.standardEncoded")
                    || body.contains(prefix + "\"switches,kana,latin,number,actions\"")
                XCTAssertTrue(usesStandard, "\(table) の \(key)")
            }
        }
    }
}

// 面の切り替えで、消える面のキーを新しい面の値で作り直さない(4040)。実機 12-05 23:39 に AZERTY から面を戻した瞬間
// malloc の使用量が 7MB 跳ね、メモリ警告の線を越えた。inputState が @Observable なので、キーを並べる ForEach の closure が
// 消える前に新しい面の状態で呼び直され、AZERTY の 26 キーがかなのガイド文字まで作っていた。
// 面の切り替えを知らせる時点(新しい面ができ、古い面がまだ残る山)の増分を、AZERTY から出るときと他の面から出るときで比べる
@MainActor
final class SurfaceSwitchTransientAllocationTests: XCTestCase {
    private func used() -> Double {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return Double(s.size_in_use) / 1_048_576
    }

    private func settle(_ view: UIView) {
        view.setNeedsLayout()
        view.layoutIfNeeded()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    // 面を順に切り替え、それぞれの切り替えを知らせた時点の増分(MB)を返す
    private func transientPeaks(landscape: Bool, sequence: [KeyboardInputMode]) -> [Double] {
        let size = landscape ? CGSize(width: 852, height: 200) : CGSize(width: 393, height: 261)
        var atCallback: Double?
        func root(_ mode: KeyboardInputMode) -> some View {
            makeTestKeyboardRootView(initialInputMode: mode, latinLayoutMode: .azerty, onInputModeChanged: { _, _ in
                atCallback = self.used()
            })
            .environment(\.verticalSizeClass, landscape ? .compact : .regular)
            .frame(width: size.width, height: size.height)
        }
        let host = UIHostingController(rootView: AnyView(root(.number)))
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        settle(host.view)
        // 同じビューの木で initialInputMode を変えると、欄の種類への追従(onChange)で面が切り替わる
        return sequence.map { mode in
            atCallback = nil
            let before = used()
            host.rootView = AnyView(root(mode))
            settle(host.view)
            return (atCallback ?? before) - before
        }
    }

    // 修正前: 数字→かな +2.4 に対し AZERTY→かな +7.2(縦)/ +2.6 に対し +4.1(横)。修正後はどちらも差 0.2 以内
    func testLeavingAzertyDoesNotRebuildOutgoingKeys() {
        for landscape in [false, true] {
            let peaks = transientPeaks(landscape: landscape, sequence: [.kana, .latin, .kana])
            let fromNumber = peaks[0]
            let fromAzerty = peaks[2]
            XCTAssertLessThan(fromAzerty - fromNumber, 0.8,
                              "landscape=\(landscape): 数字→かな \(fromNumber)MB / AZERTY→かな \(fromAzerty)MB")
        }
    }
}

// 顔文字の検索で読みを選んだ後の描画(4170/4174。実機で きらきら(約 420 個)をタップするとメモリの上限で落ちた。シミュレーターでは再現しないが、描画の煙試験として残す)
@MainActor
final class KaomojiSearchCrashReproTests: XCTestCase {
    func testSelectingReadingRendersResults() throws {
        let root = makeTestKeyboardRootView()
        let state = root.kaomojiPanelState
        for ch in ["き", "ら", "き", "ら"] { state.appendSearchKana(ch) }
        let host = UIHostingController(rootView: root.kaomojiSearchView(totalWidth: 393).frame(width: 393, height: 200))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 200))
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        state.selectReading("きらきら")
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(state.searchResults.isEmpty)
        window.isHidden = true
    }
}
