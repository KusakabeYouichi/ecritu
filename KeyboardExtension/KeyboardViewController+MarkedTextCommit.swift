import UIKit

// markedText 確定まわり: 下線(marked)残留の掃除・確定のプリフライト/フォールバック・
// markedText ウォッチドッグ・ホスト同期。ホストアプリ差異のワークアラウンドが集まる場所。
extension KeyboardViewController {
    enum CommitSafetyLimits {
        static let composingContextPrefixTailLength = 16
        static let delayedUnderlineClearMs: Int = 30
        static let delayedUnderlineClearLongMs: Int = 480
        static let delayedUnderlineClearLongerMs: Int = 900
        static let verifiedEphemeralClearDelayMs: Int = 120
        static let verifiedEphemeralMarker = "\u{2060}"
        static let hostCallbackUnderlineClearWindow: CFTimeInterval = 2.4
        static let minimumNoReplaceClearNudgeWidth = 8
        // 確定した文字を入れてから、次の未確定を送るまでの間(4254)。カレンダーの予定の自動入力の欄は Apple Intelligence が使える
        // 機種(メモリ 8GB 以上)の iOS 27 からで、カレンダーの処理が重いと 80ms でも通知より先に着いたので、そこだけ長く取る
        static let markedTextHoldAfterCommitMs: Int = mayMeetEventAutofillField ? 120 : 30
        static let mayMeetEventAutofillField: Bool = {
            if #available(iOS 27.0, *) {
                return ProcessInfo.processInfo.physicalMemory > 7_000_000_000
            }
            return false
        }()
    }

    // 入れ直しの確定(4254/4255)。未確定を unmarkText で確定すると、文字が変わらないので、変更の通知で本文の写しを持つ入力欄
    // (iOS 27 のカレンダーの件名)が確定に気付かず、次の打鍵で範囲外になってカレンダーが落ちる。
    // そこで、未確定を空にして、確定した文字をふつうの挿入として入れる。欄によって手順を分ける(シミュレーターで確認)
    // - 下線を付けたまま insertText すると、ウェブの入力欄では未確定も残って二重になる(かいぎ会議)。空にする setMarkedText と
    //   同じ番に送っても同じ
    // - 番を分けると、どの欄でも正しいが、文字の無い画面が 1 コマはさまってちらつく(4254、ユーザ報告)
    // - 確定した直後に次の未確定を送ると、カレンダーの欄は入れた分の通知を捨て(未確定がある間は知らせない作り)、
    //   unmarkText の確定では変換した語が消えることがある(会議+です が です)。どの手順でも少し待ってから送る
    enum MarkedCommitRoute: String {
        // UIKit の欄: 空にする+入れる を同じ番に送る(途中の画面が出ない)
        case replaceInOneTurn
        // ウェブの欄: 確定する文字に置き換えて下線を外す
        case replaceAndUnmark
        // どちらか分からない欄(補正の有無を決めている UIKit の欄か、明暗を差し替えたウェブの欄): 番を分ける
        // (1 コマちらつくが、どの欄でも正しい)
        case clearThenInsert
    }

    // ウェブの欄(WebKit)は autocorrectionType が必ず yes/no で、keyboardAppearance は default のまま。
    // UIKit の欄は、指定が無ければ autocorrectionType が default で、keyboardAppearance は明暗のどちらかに決まって届く
    var markedCommitRoute: MarkedCommitRoute {
        if (textDocumentProxy.autocorrectionType ?? .default) == .default {
            return .replaceInOneTurn
        }
        guard (textDocumentProxy.keyboardAppearance ?? .default) != .default else {
            return .replaceAndUnmark
        }
        return .clearThenInsert
    }

    var usesReinsertCommit: Bool {
        !usesPlainTextComposition && !usesInternalCompositionPreview && !isCommittingForDismiss
    }

    func commitMarkedTextByReinserting(_ committedText: String) {
        heldMarkedText = nil
        guard !committedText.isEmpty else {
            clearMarkedComposingText()
            return
        }
        if let pending = pendingCommitInsertion {
            pendingCommitInsertion = pending + committedText
            return
        }
        let route = markedCommitRoute
        noteMarkedCommitRoute(route)
        switch route {
        case .replaceInOneTurn:
            markTextProxyEdit()
            textDocumentProxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
            textDocumentProxy.insertText(committedText)
            holdMarkedTextBriefly()
        case .clearThenInsert:
            markTextProxyEdit()
            textDocumentProxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
            deferInsertionToNextTurn(startingWith: committedText)
        case .replaceAndUnmark:
            // カーソルを動かす掃除(clearMarkedTextArtifactsAfterCommit)は、ウェブでは遅れて効いて、続けて打った次の
            // 未確定まで確定してしまう(はは+はな が はははな)。ウェブの下線は unmarkText だけで消える
            markTextProxyEdit()
            textDocumentProxy.setMarkedText(
                committedText,
                selectedRange: NSRange(location: committedText.utf16.count, length: 0)
            )
            textDocumentProxy.unmarkText()
            // 同じ番に続けて入れる文字は、下線を外すのと競って消えるので、次の番に回す
            deferInsertionToNextTurn(startingWith: "")
        }
    }

    func deferInsertionToNextTurn(startingWith text: String) {
        pendingCommitInsertion = text
        invalidateTextContextCache()
        isMarkedTextHeld = true
        DispatchQueue.main.async { [weak self] in
            self?.flushPendingCommitInsertion()
        }
    }

    // どの手順で確定しているかを、変わったときだけ診断ログに残す(本文は残さない)
    func noteMarkedCommitRoute(_ route: MarkedCommitRoute) {
        guard lastMarkedCommitRoute != route else {
            return
        }
        lastMarkedCommitRoute = route
        appendKeyboardDiagnosticsLogFromInputHandling(
            "確定の手順 \(route.rawValue) autocorrection=\(textDocumentProxy.autocorrectionType?.rawValue ?? -1) appearance=\(textDocumentProxy.keyboardAppearance?.rawValue ?? -1)"
        )
    }

    func flushPendingCommitInsertion() {
        guard let text = pendingCommitInsertion else {
            return
        }
        pendingCommitInsertion = nil
        markTextProxyEdit()
        if !text.isEmpty {
            textDocumentProxy.insertText(text)
        }
        holdMarkedTextBriefly()
    }

    // 本文を変えた直後の未確定は、少し待ってから送る。待つ間の未確定は最後の 1 つだけ覚える
    func holdMarkedTextBriefly() {
        guard usesReinsertCommit else {
            isMarkedTextHeld = false
            return
        }
        isMarkedTextHeld = true
        markedTextHoldGeneration &+= 1
        let generation = markedTextHoldGeneration
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .milliseconds(CommitSafetyLimits.markedTextHoldAfterCommitMs)
        ) { [weak self] in
            guard let self, self.markedTextHoldGeneration == generation, self.pendingCommitInsertion == nil else {
                return
            }
            self.isMarkedTextHeld = false
            guard let text = self.heldMarkedText else {
                return
            }
            self.heldMarkedText = nil
            // 閉じかけ・表示を奪われた後は窓口を触らない(4086)
            guard self.isHostTextSessionLive, self.activeConversion != nil || !self.composingRawText.isEmpty else {
                return
            }
            self.setMarkedComposingText(text)
        }
    }

    // 確定と同じ番に続けて入れる文字は、確定した文字の後ろに足して 1 回で入れる
    func insertTextAfterPendingCommit(_ text: String) {
        if let pending = pendingCommitInsertion {
            pendingCommitInsertion = pending + text
            invalidateTextContextCache()
            return
        }
        markTextProxyEdit()
        textDocumentProxy.insertText(text)
    }

    // 未確定を、変換も学習もせずそのまま確定する
    func commitMarkedComposingTextAsIs() {
        if usesReinsertCommit, !composingRawText.isEmpty {
            commitMarkedTextByReinserting(composingRawText)
            return
        }
        markTextProxyEdit()
        textDocumentProxy.unmarkText()
    }

    func inputHandlingTextLengthSummary(_ text: String) -> String {
        "len=\(text.count)"
    }

    func appendCommitUnderlineDiagnostics(
        _ stage: String,
        committedTextLength: Int? = nil,
        markedTextLength: Int? = nil,
        note: String = ""
    ) {
        guard Self.isCommitUnderlineDiagnosticsLoggingEnabled else {
            return
        }

        let contextBeforeInput = currentTextContextBeforeInput()
        let contextAfterInput = currentTextContextAfterInput()

        var components: [String] = [
            "下線診断",
            "stage=\(stage)",
            "before=\(inputHandlingTextLengthSummary(contextBeforeInput))",
            "after=\(inputHandlingTextLengthSummary(contextAfterInput))",
            "composingLen=\(composingRawText.count)",
            "readingLen=\(composingReading.count)",
            "active=\(activeConversion == nil ? 0 : 1)"
        ]

        if let committedTextLength {
            components.append("committedLen=\(committedTextLength)")
        }

        if let markedTextLength {
            components.append("markedLen=\(markedTextLength)")
        }

        if !note.isEmpty {
            components.append("note=\(note)")
        }

        appendKeyboardDiagnosticsLogFromInputHandling(components.joined(separator: " "))
    }

    func setMarkedComposingText(_ text: String) {
        // 未確定の方式 mountain view(3210): 下線ではなく確定文字の差分で表示する
        if usesPlainTextComposition {
            presentPlainComposition(text)
            return
        }
        // tokushima(3211): ホストには渡さず、候補欄の表示だけ更新する(描画は refresh 側が拾う)
        if usesInternalCompositionPreview {
            lastMarkedTextUpdateAt = CFAbsoluteTimeGetCurrent()
            return
        }
        // setMarkedText は documentContextBeforeInput/AfterInput を変えないため
        // キャッシュ無効化は不要(タイムスタンプのみ更新)。
        noteOwnTextProxyEditTimestamp()
        if isMarkedTextHeld {
            heldMarkedText = text.isEmpty ? nil : text
        } else {
            textDocumentProxy.setMarkedText(
                text,
                selectedRange: NSRange(location: text.utf16.count, length: 0)
            )
        }

        lastMarkedTextUpdateAt = CFAbsoluteTimeGetCurrent()

        if text.isEmpty {
            stopMarkedTextWatchdog()
            cancelIdleCommit()
        } else {
            startMarkedTextWatchdogIfNeeded()
            scheduleIdleCommitIfNeeded()
        }
    }

    func startMarkedTextWatchdogIfNeeded() {
        // marked text が無い方式では監視するものが無い(3210/3211)
        if usesPlainTextComposition || usesInternalCompositionPreview {
            return
        }
        guard markedTextWatchdogTimer == nil else {
            return
        }

        let timer = DispatchSource.makeTimerSource(queue: Self.markedTextWatchdogQueue)
        timer.schedule(
            deadline: .now() + Self.markedTextWatchdogInterval,
            repeating: Self.markedTextWatchdogInterval,
            leeway: .milliseconds(200)
        )
        timer.setEventHandler { [weak self] in
            DispatchQueue.main.async {
                self?.checkMarkedTextHealth()
            }
        }
        timer.resume()
        markedTextWatchdogTimer = timer
    }

    func stopMarkedTextWatchdog() {
        markedTextWatchdogTimer?.cancel()
        markedTextWatchdogTimer = nil
    }

    func checkMarkedTextHealth() {
        // 閉じかけ・表示を奪われた後は窓口を触らない(4086。isHostTextSessionLive のコメント)
        guard isHostTextSessionLive else {
            stopMarkedTextWatchdog()
            return
        }
        guard currentInputMode == .kana else {
            stopMarkedTextWatchdog()
            return
        }

        guard !composingRawText.isEmpty || activeConversion != nil else {
            stopMarkedTextWatchdog()
            return
        }

        guard !isMarkedTextHeld else {
            return
        }

        // 直近の marked text 更新から間もないときはスキップ
        // (キーを連打している間は無駄な hasText IPC を発生させない)
        let elapsedSinceUpdate = CFAbsoluteTimeGetCurrent() - lastMarkedTextUpdateAt
        if elapsedSinceUpdate < Self.markedTextWatchdogQuietPeriod {
            return
        }

        // documentContextBeforeInput / After は marked text を含まない仕様のため、
        // 「ホスト側で marked が失われたか」の信頼できる proxy 信号は hasText のみ。
        // 入力欄全体が空になっていれば marked text も確実に失われている。
        guard !textDocumentProxy.hasText else {
            return
        }

        appendKeyboardDiagnosticsLogFromInputHandling(
            "watchdog: 入力欄が空のため編集中状態を破棄 composingLen=\(composingRawText.count) hasActiveConversion=\(activeConversion != nil)"
        )
        self.activeConversion = nil
        clearComposingState()
        stopMarkedTextWatchdog()
        refreshKeyboardStateAsync()
    }

    func clearMarkedComposingText() {
        if usesPlainTextComposition {
            presentPlainComposition("")
            return
        }
        if usesInternalCompositionPreview {
            return
        }
        heldMarkedText = nil
        // setMarkedText("", ...) と unmarkText は marked text が空の状態では
        // documentContextBeforeInput/AfterInput を変えないため、キャッシュ無効化は不要。
        noteOwnTextProxyEditTimestamp()
        textDocumentProxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        noteOwnTextProxyEditTimestamp()
        textDocumentProxy.unmarkText()
    }

    // ホストがタップ等で未確定(marked)を自前で確定したのに拡張へコールバックが来ない
    // (実機 TAPTRACE で確認: メモ帳の余白タップは textDidChange/selectionDidChange とも無し)
    // 場合、écritu 側は未確定のままなので次の打鍵で setMarkedText が「確定済み さしす」の後ろに
    // 新たな marked さしすせ を挿入し、二重になる(ユーザ報告 2675)。打鍵の入口で
    // documentContextBeforeInput を照合し、marked が実テキストとして末尾に現れ、かつ長さが
    // marked ぶん増えていたら「ホスト確定済み」とみなして内部状態だけ捨てる(Apple の
    // タップ確定と同じ結果になる)。marked は通常 context に含まれないので、含まれていること
    // 自体が確定の証拠。長さ条件は「直前の確定文字列が偶然 marked と同じ(は+は 等)」の誤検知防止。
    // 未確定を捨てられた(文字が消える)側は context が変わらないため検知不能=従来どおり続きになる。
    @discardableResult
    func reconcileHostCommittedMarkedTextIfNeeded(trigger: String) -> Bool {
        // mountain view では未確定は常に本文にあるので、この照合は成立してしまう。カーソル追跡で代替(3210)。
        // tokushima は未確定が本文に無いので照合する対象が無い(3211)
        if usesPlainTextComposition || usesInternalCompositionPreview {
            return false
        }
        // まだホストに渡していない未確定(4254)は、ホストが確定することも無い
        guard !isMarkedTextHeld else {
            return false
        }
        let marked = activeConversion?.committedText ?? composingRawText
        guard !marked.isEmpty else {
            return false
        }
        invalidateTextContextCache()
        let contextBeforeInput = currentTextContextBeforeInput()
        guard contextBeforeInput.count < TextContextLimits.cachedContextBeforeInputMaxLength,
            context(contextBeforeInput, hasSuffix: marked),
            contextBeforeInput.count >= lastSynchronizedContextBeforeInputLength + marked.count else {
            return false
        }
        appendKeyboardDiagnosticsLogFromInputHandling(
            "ホスト側で未確定が確定済み(コールバック無し) trigger=\(trigger) markedLen=\(marked.count) context=len\(contextBeforeInput.count) prevLen=\(lastSynchronizedContextBeforeInputLength) active=\(activeConversion != nil)"
        )
        activeConversion = nil
        clearComposingState()
        stopMarkedTextWatchdog()
        lastSynchronizedContextBeforeInputTail = String(
            contextBeforeInput.suffix(TextContextLimits.synchronizedContextTailLength)
        )
        lastSynchronizedContextBeforeInputLength = contextBeforeInput.count
        return true
    }

    func rememberComposingContextPrefixTail() {
        let contextBeforeInput = currentTextContextBeforeInput()
        composingContextPrefixTail = String(
            contextBeforeInput.suffix(CommitSafetyLimits.composingContextPrefixTailLength)
        )
        // 未確定を始める時点の文脈を、ホストが確定したかの照合(reconcileHostCommittedMarkedTextIfNeeded)の起点にする。
        // 自分の確定では textDidChange が来ず起点が古いままなので、はは を確定した直後の はな が『は はホストが確定済み』と
        // 取り違えられて な だけになっていた(4254)
        lastSynchronizedContextBeforeInputTail = String(
            contextBeforeInput.suffix(TextContextLimits.synchronizedContextTailLength)
        )
        lastSynchronizedContextBeforeInputLength = contextBeforeInput.count
    }

    func performNonDestructiveUnderlineClearPass(
        stage: String,
        nudgeWidth: Int
    ) {
        // 下線が無い方式では消す下線も無い(3210/3211)
        if usesPlainTextComposition || usesInternalCompositionPreview {
            return
        }
        let resolvedNudgeWidth = max(0, nudgeWidth)

        appendCommitUnderlineDiagnostics(
            "clearPass:start:\(stage)",
            note: "nudge=\(resolvedNudgeWidth)"
        )

        // 直前のコミット/送信で host 側テキストが変化している可能性が高いため、
        // pass の入口で1回キャッシュを破棄して fresh な context で nudge 幅を算出する。
        // (cc7bad3 で全部 noteOwn... 化したら iMessage 送信時に stale context で
        // adjustTextPosition が実コンテンツより長く動こうとして下線残留する不具合あり)。
        invalidateTextContextCache()

        markTextProxyEdit()
        textDocumentProxy.unmarkText()

        let contextBeforeInput = currentTextContextBeforeInput()
        let contextAfterInput = currentTextContextAfterInput()

        if resolvedNudgeWidth > 0,
            !contextBeforeInput.isEmpty {
            let backwardOffset = min(resolvedNudgeWidth, contextBeforeInput.count)
            noteOwnTextProxyEditTimestamp()
            textDocumentProxy.adjustTextPosition(byCharacterOffset: -backwardOffset)
            noteOwnTextProxyEditTimestamp()
            textDocumentProxy.adjustTextPosition(byCharacterOffset: backwardOffset)
        } else if resolvedNudgeWidth > 0,
            !contextAfterInput.isEmpty {
            let forwardOffset = min(resolvedNudgeWidth, contextAfterInput.count)
            noteOwnTextProxyEditTimestamp()
            textDocumentProxy.adjustTextPosition(byCharacterOffset: forwardOffset)
            noteOwnTextProxyEditTimestamp()
            textDocumentProxy.adjustTextPosition(byCharacterOffset: -forwardOffset)
        }

        noteOwnTextProxyEditTimestamp()
        textDocumentProxy.unmarkText()
        // 掃除の直後に送った未確定は、掃除のほうが遅れて効いて確定されることがある(4255)
        holdMarkedTextBriefly()

        appendCommitUnderlineDiagnostics(
            "clearPass:end:\(stage)",
            note: "nudge=\(resolvedNudgeWidth)"
        )
    }

    func clearMarkedTextArtifactsAfterCommit(
        committedTextLength: Int,
        nudgeWidth: Int = 1,
        allowVerifiedEphemeralFallback: Bool = false
    ) {
        let resolvedNudgeWidth = max(0, nudgeWidth)

        appendCommitUnderlineDiagnostics(
            "clearArtifacts:start",
            committedTextLength: committedTextLength,
            note: "nudge=\(resolvedNudgeWidth)"
        )

        // Apply repeated non-destructive unmarking so hosts such as Notes/Safari
        // can clear visual underline artifacts without mutating committed text.
        performNonDestructiveUnderlineClearPass(
            stage: "immediate-1",
            nudgeWidth: resolvedNudgeWidth
        )
        performNonDestructiveUnderlineClearPass(
            stage: "immediate-2",
            nudgeWidth: resolvedNudgeWidth
        )

        schedulePendingHostCallbackUnderlineClearPass(nudgeWidth: resolvedNudgeWidth)

        DispatchQueue.main.async { [weak self] in
            // 続けて打ち始めた未確定まで確定しない(4255。下の遅れて行なう分と同じ)
            guard let self, self.activeConversion == nil, self.composingRawText.isEmpty else {
                return
            }
            self.performNonDestructiveUnderlineClearPass(
                stage: "async",
                nudgeWidth: resolvedNudgeWidth
            )
        }

        let delayedPasses: [(interval: DispatchTimeInterval, stage: String)] = [
            (.milliseconds(CommitSafetyLimits.delayedUnderlineClearMs), "delayed-30ms"),
            (.milliseconds(120), "delayed-120ms"),
            (.milliseconds(CommitSafetyLimits.delayedUnderlineClearLongMs), "delayed-480ms"),
            (.milliseconds(CommitSafetyLimits.delayedUnderlineClearLongerMs), "delayed-900ms")
        ]

        for delayedPass in delayedPasses {
            DispatchQueue.main.asyncAfter(deadline: .now() + delayedPass.interval) { [weak self] in
                guard let self else {
                    return
                }

                // Skip delayed clear once user starts a new composition.
                guard self.activeConversion == nil,
                    self.composingRawText.isEmpty,
                    self.composingReading.isEmpty else {
                    self.appendCommitUnderlineDiagnostics(
                        "clearArtifacts:skip:\(delayedPass.stage)"
                    )
                    return
                }

                self.performNonDestructiveUnderlineClearPass(
                    stage: delayedPass.stage,
                    nudgeWidth: resolvedNudgeWidth
                )
            }
        }

        if allowVerifiedEphemeralFallback {
            appendCommitUnderlineDiagnostics(
                "clearArtifacts:verifiedEphemeralScheduled",
                committedTextLength: committedTextLength,
                note: "delayMs=\(CommitSafetyLimits.verifiedEphemeralClearDelayMs)"
            )

            DispatchQueue.main.asyncAfter(
                deadline: .now() + .milliseconds(CommitSafetyLimits.verifiedEphemeralClearDelayMs)
            ) { [weak self] in
                guard let self else {
                    return
                }

                guard self.activeConversion == nil,
                    self.composingRawText.isEmpty,
                    self.composingReading.isEmpty else {
                    self.appendCommitUnderlineDiagnostics("clearArtifacts:skip:verifiedEphemeral")
                    return
                }

                self.performVerifiedEphemeralUnderlineClearPass(stage: "verifiedEphemeral")
            }
        }

        appendCommitUnderlineDiagnostics(
            "clearArtifacts:scheduled",
            committedTextLength: committedTextLength,
            note: "nudge=\(resolvedNudgeWidth)"
        )
    }

    func performVerifiedEphemeralUnderlineClearPass(stage: String) {
        let marker = CommitSafetyLimits.verifiedEphemeralMarker
        let contextBeforeInsert = currentTextContextBeforeInput()
        let contextAfterInput = currentTextContextAfterInput()

        guard !contextBeforeInsert.isEmpty || !contextAfterInput.isEmpty else {
            appendCommitUnderlineDiagnostics("clearPass:skip:\(stage)", note: "reason=noContext")
            return
        }

        appendCommitUnderlineDiagnostics(
            "clearPass:start:\(stage)",
            note: "before=\(inputHandlingTextLengthSummary(contextBeforeInsert))"
        )

        markTextProxyEdit()
        textDocumentProxy.insertText(marker)

        let contextAfterInsert = currentTextContextBeforeInput()
        let insertAppearsAtSuffix = contextAfterInsert.hasSuffix(marker)
        let insertLikelyApplied = insertAppearsAtSuffix
            && (contextAfterInsert.count > contextBeforeInsert.count
                || !contextBeforeInsert.hasSuffix(marker))

        if insertLikelyApplied {
            appendCommitUnderlineDiagnostics("clearPass:verifiedEphemeralDelete:\(stage)")
            markTextProxyEdit()
            textDocumentProxy.deleteBackward()
        } else {
            appendCommitUnderlineDiagnostics(
                "clearPass:verifiedEphemeralSkipDelete:\(stage)",
                note: "before=\(inputHandlingTextLengthSummary(contextBeforeInsert)) afterInsert=\(inputHandlingTextLengthSummary(contextAfterInsert))"
            )
        }

        markTextProxyEdit()
        textDocumentProxy.unmarkText()
        holdMarkedTextBriefly()

        let contextAfterPass = currentTextContextBeforeInput()
        appendCommitUnderlineDiagnostics(
            "clearPass:end:\(stage)",
            note: "before=\(inputHandlingTextLengthSummary(contextBeforeInsert)) afterInsert=\(inputHandlingTextLengthSummary(contextAfterInsert)) afterPass=\(inputHandlingTextLengthSummary(contextAfterPass))"
        )
    }

    func schedulePendingHostCallbackUnderlineClearPass(nudgeWidth: Int) {
        let resolvedNudgeWidth = max(0, nudgeWidth)
        pendingHostCallbackUnderlineClearNudgeWidth = resolvedNudgeWidth
        pendingHostCallbackUnderlineClearDeadline =
            CFAbsoluteTimeGetCurrent() + CommitSafetyLimits.hostCallbackUnderlineClearWindow

        appendCommitUnderlineDiagnostics(
            "clearArtifacts:hostSyncScheduled",
            note: "nudge=\(resolvedNudgeWidth)"
        )
    }

    func consumePendingHostCallbackUnderlineClearPassIfNeeded(trigger: String) {
        guard let nudgeWidth = pendingHostCallbackUnderlineClearNudgeWidth else {
            return
        }

        let now = CFAbsoluteTimeGetCurrent()

        if now > pendingHostCallbackUnderlineClearDeadline {
            pendingHostCallbackUnderlineClearNudgeWidth = nil
            pendingHostCallbackUnderlineClearDeadline = 0
            appendCommitUnderlineDiagnostics("clearArtifacts:hostSyncExpired:\(trigger)")
            return
        }

        guard activeConversion == nil,
            composingRawText.isEmpty,
            composingReading.isEmpty else {
            pendingHostCallbackUnderlineClearNudgeWidth = nil
            pendingHostCallbackUnderlineClearDeadline = 0
            appendCommitUnderlineDiagnostics("clearArtifacts:hostSyncSkip:\(trigger)")
            return
        }

        pendingHostCallbackUnderlineClearNudgeWidth = nil
        pendingHostCallbackUnderlineClearDeadline = 0

        performNonDestructiveUnderlineClearPass(
            stage: "hostSync-\(trigger)",
            nudgeWidth: nudgeWidth
        )
    }

    func performNoReplaceCommitPreflightToggleIfNeeded(
        committedText: String,
        contextBeforeInput: String
    ) {
        guard !committedText.isEmpty else {
            return
        }

        guard !composingRawText.isEmpty || activeConversion != nil else {
            appendCommitUnderlineDiagnostics("finalize:noReplacePreflightSkip", note: "reason=noComposing")
            return
        }

        let hasContextAnchor = composingContextPrefixTail.isEmpty
            || contextBeforeInput.hasSuffix(composingContextPrefixTail)

        guard hasContextAnchor else {
            appendCommitUnderlineDiagnostics("finalize:noReplacePreflightSkip", note: "reason=anchorMismatch")
            return
        }

        appendCommitUnderlineDiagnostics(
            "finalize:noReplacePreflightToggle",
            committedTextLength: committedText.count
        )

        markTextProxyEdit()
        textDocumentProxy.setMarkedText(
            committedText,
            selectedRange: NSRange(location: 0, length: 0)
        )
        markTextProxyEdit()
        textDocumentProxy.setMarkedText(
            committedText,
            selectedRange: NSRange(location: committedText.utf16.count, length: 0)
        )
    }

    func finalizeCommitWithoutReplacingText(_ committedText: String) {
        appendCommitUnderlineDiagnostics(
            "finalize:start",
            committedTextLength: committedText.count
        )

        var shouldUseExtendedNudgeWidth = false

        if !committedText.isEmpty {
            let contextBeforeInput = currentTextContextBeforeInput()
            let expectedMarkedSuffix = composingContextPrefixTail + committedText
            let canReplaceByDeleteAndInsert = contextBeforeInput.hasSuffix(expectedMarkedSuffix)
                || contextBeforeInput.hasSuffix(committedText)

            appendCommitUnderlineDiagnostics(
                "finalize:decision",
                committedTextLength: committedText.count,
                note: "canReplace=\(canReplaceByDeleteAndInsert ? 1 : 0)"
            )

            if canReplaceByDeleteAndInsert {
                markTextProxyEdit()
                textDocumentProxy.unmarkText()

                let contextAfterUnmark = currentTextContextBeforeInput()
                if contextAfterUnmark.hasSuffix(committedText) {
                    appendCommitUnderlineDiagnostics(
                        "finalize:unmarkSucceededReplace",
                        committedTextLength: committedText.count
                    )
                } else {
                    appendCommitUnderlineDiagnostics(
                        "finalize:toggleMarkedAfterUnmark",
                        committedTextLength: committedText.count
                    )
                    markTextProxyEdit()
                    textDocumentProxy.setMarkedText(
                        committedText,
                        selectedRange: NSRange(location: 0, length: 0)
                    )
                    markTextProxyEdit()
                    textDocumentProxy.setMarkedText(
                        committedText,
                        selectedRange: NSRange(location: committedText.utf16.count, length: 0)
                    )
                }
            } else {
                shouldUseExtendedNudgeWidth = true

                // Hosts such as Notes/Safari may hide marked text from context.
                // Prime marked state first, then try unmark and fallback insert.
                performNoReplaceCommitPreflightToggleIfNeeded(
                    committedText: committedText,
                    contextBeforeInput: contextBeforeInput
                )

                // Try unmark first, then force commit with insert if needed.
                appendCommitUnderlineDiagnostics(
                    "finalize:noReplaceTryUnmark",
                    committedTextLength: committedText.count
                )
                markTextProxyEdit()
                textDocumentProxy.unmarkText()

                let contextAfterUnmark = currentTextContextBeforeInput()
                let likelyCommittedByUnmark = contextAfterUnmark.hasSuffix(committedText)
                    && contextAfterUnmark.count >= contextBeforeInput.count

                if !likelyCommittedByUnmark {
                    appendCommitUnderlineDiagnostics(
                        "finalize:insertFallbackNoReplace",
                        committedTextLength: committedText.count,
                        note: "afterUnmark=\(inputHandlingTextLengthSummary(contextAfterUnmark))"
                    )
                    markTextProxyEdit()
                    textDocumentProxy.insertText(committedText)
                } else {
                    appendCommitUnderlineDiagnostics(
                        "finalize:unmarkSucceededNoReplace",
                        committedTextLength: committedText.count,
                        note: "afterUnmark=\(inputHandlingTextLengthSummary(contextAfterUnmark))"
                    )
                }
            }
        }

        let clearNudgeWidth: Int

        if shouldAvoidCursorNudgeAfterCommit(committedText) {
            clearNudgeWidth = 0
        } else if shouldUseExtendedNudgeWidth {
            clearNudgeWidth = max(CommitSafetyLimits.minimumNoReplaceClearNudgeWidth, committedText.count)
        } else {
            clearNudgeWidth = 1
        }

        appendCommitUnderlineDiagnostics(
            "finalize:clearPlan",
            committedTextLength: committedText.count,
            note: "nudge=\(clearNudgeWidth)"
        )

        clearMarkedTextArtifactsAfterCommit(
            committedTextLength: committedText.count,
            nudgeWidth: clearNudgeWidth,
            allowVerifiedEphemeralFallback: shouldUseExtendedNudgeWidth
        )
    }

    func commitMarkedTextByReplacingCurrentMarkedText(
        currentMarkedText: String,
        committedText: String,
        sourceTextForFallbackReplacement: String? = nil
    ) {
        // 未確定の方式 mountain view(3210): 変換対象の区間(カーソルまで)を置き換える。残りは呼び元が引き継ぐ
        if usesPlainTextComposition {
            commitPlainComposition(committedText)
            return
        }
        // tokushima(3211): 未確定はホストに無いので、確定文字を差し込むだけ
        if usesInternalCompositionPreview {
            commitInternalComposition(committedText)
            return
        }
        if usesReinsertCommit {
            commitMarkedTextByReinserting(committedText)
            appendCommitUnderlineDiagnostics(
                "commitReplace:reinsert",
                committedTextLength: committedText.count,
                markedTextLength: currentMarkedText.count
            )
            return
        }
        appendCommitUnderlineDiagnostics(
            "commitReplace:start",
            committedTextLength: committedText.count,
            markedTextLength: currentMarkedText.count
        )

        if let sourceTextForFallbackReplacement,
            !sourceTextForFallbackReplacement.isEmpty,
            sourceTextForFallbackReplacement != committedText,
            currentMarkedText == sourceTextForFallbackReplacement {
            let contextBeforeInput = currentTextContextBeforeInput()
            let expectedSourceSuffix = composingContextPrefixTail + sourceTextForFallbackReplacement
            let expectedCommittedSuffix = composingContextPrefixTail + committedText
            let hasSourceSuffix = contextBeforeInput.hasSuffix(expectedSourceSuffix)
            let alreadyCommittedAtSuffix = contextBeforeInput.hasSuffix(expectedCommittedSuffix)

            if hasSourceSuffix && !alreadyCommittedAtSuffix {
                appendKeyboardDiagnosticsLogFromInputHandling(
                    "確定置換をsource直接置換で実施 context=\(inputHandlingTextLengthSummary(contextBeforeInput)) sourceLen=\(sourceTextForFallbackReplacement.count) committedLen=\(committedText.count)"
                )

                markTextProxyEdit()
                textDocumentProxy.unmarkText()

                let contextAfterUnmark = currentTextContextBeforeInput()
                let stillHasSourceSuffix = contextAfterUnmark.hasSuffix(expectedSourceSuffix)

                if stillHasSourceSuffix {
                    deleteBackwardCharacterCount(sourceTextForFallbackReplacement.count)
                    markTextProxyEdit()
                    textDocumentProxy.insertText(committedText)

                    let clearNudgeWidth = shouldAvoidCursorNudgeAfterCommit(committedText) ? 0 : 1
                    clearMarkedTextArtifactsAfterCommit(
                        committedTextLength: committedText.count,
                        nudgeWidth: clearNudgeWidth
                    )
                    return
                }
            }
        }

        if currentMarkedText == committedText {
            appendCommitUnderlineDiagnostics(
                "commitReplace:sameText",
                committedTextLength: committedText.count,
                markedTextLength: currentMarkedText.count
            )
            finalizeCommitWithoutReplacingText(committedText)
            return
        }

        let contextBeforeInput = currentTextContextBeforeInput()
        let expectedMarkedSuffix = composingContextPrefixTail + currentMarkedText
        let canLikelyReplaceMarkedText = !currentMarkedText.isEmpty
            && contextBeforeInput.hasSuffix(expectedMarkedSuffix)

        if !canLikelyReplaceMarkedText {
            appendKeyboardDiagnosticsLogFromInputHandling(
                "確定置換をフォールバック context=\(inputHandlingTextLengthSummary(contextBeforeInput)) markedLen=\(currentMarkedText.count) committedLen=\(committedText.count)"
            )
        }

        // Prefer replacing the currently marked range directly and avoid
        // deleteBackward-based replacement that can remove surrounding text.
        appendCommitUnderlineDiagnostics(
            "commitReplace:setMarked",
            committedTextLength: committedText.count,
            markedTextLength: currentMarkedText.count
        )
        markTextProxyEdit()
        textDocumentProxy.setMarkedText(
            committedText,
            selectedRange: NSRange(location: committedText.utf16.count, length: 0)
        )

        let clearNudgeWidth = shouldAvoidCursorNudgeAfterCommit(committedText) ? 0 : 1
        clearMarkedTextArtifactsAfterCommit(
            committedTextLength: committedText.count,
            nudgeWidth: clearNudgeWidth
        )
    }

    func shouldAvoidCursorNudgeAfterCommit(_ committedText: String) -> Bool {
        guard !committedText.isEmpty else {
            return false
        }

        if committedText.unicodeScalars.contains(where: {
            $0.properties.isEmoji || $0.properties.isEmojiPresentation
        }) {
            return true
        }

        let hasLetterOrDigit = committedText.unicodeScalars.contains {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
        }

        return !hasLetterOrDigit
    }

    func synchronizeConversionContextIfNeeded(triggeredByExternalChange: Bool = false) {
        let contextBeforeInput = currentTextContextBeforeInput()
        let previousContextBeforeInputTail = lastSynchronizedContextBeforeInputTail
        let previousContextBeforeInputLength = lastSynchronizedContextBeforeInputLength

        defer {
            lastSynchronizedContextBeforeInputTail = String(
                contextBeforeInput.suffix(TextContextLimits.synchronizedContextTailLength)
            )
            lastSynchronizedContextBeforeInputLength = contextBeforeInput.count
        }

        // 未確定の方式 mountain view(3210): 未確定は本文にあるので、外部変化=カーソル移動として追跡する
        if usesPlainTextComposition {
            if triggeredByExternalChange {
                trackPlainCompositionCursorIfNeeded(trigger: "synchronize")
            }
            return
        }
        // tokushima(3211): 未確定は拡張の中にあり、ホストの変化と無関係(ATOK と同じ)
        if usesInternalCompositionPreview {
            return
        }
        // 入れ直しの確定の途中(4254)。未確定はまだホストに無い
        if isMarkedTextHeld {
            return
        }

        // ホストがタップ等で未確定(marked)を実テキストに確定した(実機 TAPTRACE 2676: メモ帳の
        // 余白タップで textDidChange が来て、文脈末尾に marked が実テキストとして現れていた)。
        // marked は通常 context に含まれないので、外部変化で「直前の文脈末尾には無かった
        // marked 文字列が末尾に現れた」ことをホスト確定の証拠とみなし、内部状態だけ捨てる。
        // 放置すると次の打鍵で setMarkedText が確定済みの後ろに marked を再挿入し
        // さしす+さしすせ と二重になる。直前末尾が同じ文字列で終わる場合(は の後に は 等)は
        // 偶然一致なので対象外。行頭(context == marked)は下の既存分岐に委ねる。
        let markedTextForHostCommitCheck = activeConversion?.committedText ?? composingRawText
        if triggeredByExternalChange,
            !markedTextForHostCommitCheck.isEmpty,
            contextBeforeInput != markedTextForHostCommitCheck,
            context(contextBeforeInput, hasSuffix: markedTextForHostCommitCheck),
            !context(previousContextBeforeInputTail, hasSuffix: markedTextForHostCommitCheck) {
            appendKeyboardDiagnosticsLogFromInputHandling(
                "ホスト側で未確定が確定済み(コールバック時) markedLen=\(markedTextForHostCommitCheck.count) context=\(inputHandlingTextLengthSummary(contextBeforeInput)) prevLen=\(previousContextBeforeInputLength) active=\(activeConversion != nil)",
                critical: true
            
            )
            self.activeConversion = nil
            clearComposingState()
            stopMarkedTextWatchdog()
            return
        }

        // 文書全体が消えた(context 空、直前は非空)外部変化 = メモの完了ボタン等で編集が終了し
        // キーボードが閉じる直前(実機ログ 2680: この callback の 6〜25ms 後に viewWillDisappear)。
        // 以前はこれを送信残留と誤判定して setMarkedText("")+unmark で未確定を削除していた
        // (「下線付き文字が消える」の正体)。viewWillDisappear まで待つと編集はホストに届かない
        // (2682 で実証)ので、この callback の中で同期的に unmarkText して確定する(Apple 純正と
        // 同じ結果)。メッセージ送信(確定文字+未確定で送信)はホストが marked を先に破棄するため
        // unmark は無害。行頭(直前も空)の送信残留は従来の削除分岐に残す。
        if triggeredByExternalChange,
            contextBeforeInput.isEmpty,
            previousContextBeforeInputLength > 0,
            activeConversion != nil || !composingRawText.isEmpty {
            appendKeyboardDiagnosticsLogFromInputHandling(
                "文書消失(直前は非空) → 未確定を確定 prevLen=\(previousContextBeforeInputLength) composingLen=\(composingRawText.count) active=\(activeConversion != nil)",
                critical: true
            
            )
            // 通常は textWillChange 側(2685)で先に確定済みでここには来ない。来た場合の保険として
            // unmark を試す(2683 実機では届かなかった。insertText も 2684 で届かず)。
            markTextProxyEdit()
            textDocumentProxy.unmarkText()
            self.activeConversion = nil
            clearComposingState()
            stopMarkedTextWatchdog()
            return
        }

        if let activeConversion {
            guard context(contextBeforeInput, hasSuffix: activeConversion.committedText) else {
                appendKeyboardDiagnosticsLogFromInputHandling(
                    "変換状態不一致で破棄 external=\(triggeredByExternalChange) context=\(inputHandlingTextLengthSummary(contextBeforeInput)) committedLen=\(activeConversion.committedText.count)",
                critical: true
            
                )
                self.activeConversion = nil
                clearComposingState()
                return
            }

            return
        }

        guard !composingRawText.isEmpty else {
            return
        }

        if context(contextBeforeInput, hasSuffix: composingRawText) {
            let hostLikelyConsumedCommittedText =
                !previousContextBeforeInputTail.isEmpty
                && context(previousContextBeforeInputTail, hasSuffix: composingRawText)
                && previousContextBeforeInputLength > contextBeforeInput.count
                && contextBeforeInput == composingRawText

            if (triggeredByExternalChange && contextBeforeInput == composingRawText)
                || hostLikelyConsumedCommittedText {
                // Host app actions such as send can leave only marked text.
                // Treat it as stale composition and clear it so it doesn't remain.
                appendKeyboardDiagnosticsLogFromInputHandling(
                    "編集中テキストを破棄 external=\(triggeredByExternalChange) hostConsumed=\(hostLikelyConsumedCommittedText) context=\(inputHandlingTextLengthSummary(contextBeforeInput)) composingLen=\(composingRawText.count) prevContext=len=\(previousContextBeforeInputLength)",
                critical: true
            
                )
                markTextProxyEdit()
                textDocumentProxy.unmarkText()
                clearComposingState()
            }

            return
        }

        // Host app side actions (for example send button) can consume marked text.
        // Drop stale internal state so next key starts from a clean composition.
        appendKeyboardDiagnosticsLogFromInputHandling(
            "文脈不一致で編集中テキストを破棄 external=\(triggeredByExternalChange) context=\(inputHandlingTextLengthSummary(contextBeforeInput)) composingLen=\(composingRawText.count) prevContext=len=\(previousContextBeforeInputLength)",
                critical: true
            
        )

        if triggeredByExternalChange && contextBeforeInput.isEmpty {
            // 行頭・確定文字なしで送信した場合、host は marked を送信済みだが入力欄に
            // marked を残す。ここで unmarkText すると残った marked が実テキストとして確定し
            // 入力欄に残る(送信済みなのに残留)。確定文字が無い(context空)場面なので、
            // commit せず marked を空置換して取り除く。確定済みテキストが無いため
            // 巻き込み削除のリスクがない。
            markTextProxyEdit()
            textDocumentProxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
            markTextProxyEdit()
            textDocumentProxy.unmarkText()
        } else {
            markTextProxyEdit()
            textDocumentProxy.unmarkText()
        }

        clearComposingState()
    }
}
