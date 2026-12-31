import Foundation
import UIKit

extension KeyboardViewController {
    enum KanaPostModifierSafetyLimits {
        static let rapidDakutenSecondTapSuppressionSec: CFTimeInterval = 0.14
    }

    static let rapidDakutenSecondTapTargets: Set<Character> = ["っ", "ぅ"]

    func handleTextInput(_ text: String) {
        reconcileHostCommittedMarkedTextIfNeeded(trigger: "textInput")
        guard !text.isEmpty else {
            return
        }

        clearRecentKanaPlainCommitUpgradeContext()

        if consumeLatinSuggestionAutoSpace(beforeInserting: text) {
            refreshKeyboardStateAsync()
            return
        }

        if currentInputMode == .kana,
            let activeConversion,
            shouldAutoCommitConversion(beforeInserting: text) {
            commitActiveConversionBeforeDelimiterInput(activeConversion, delimiter: text)
            refreshKeyboardStateForUserInitiatedAction(.kanaInput)
            return
        }

        commitActiveConversion(learn: true)
        // 確定に続けて文字を打った(確定を受け入れた)ので、直後の削除による学習の取り消しの対象から外す(3741)
        recentLearnedCommit = nil

        if currentInputMode == .kana,
            let normalizedKana = KanaTextNormalizer.normalizedKanaCharacter(from: text) {
            if composingRawText.isEmpty {
                rememberComposingContextPrefixTail()
            }

            // mountain view でカーソルが未確定の中にあるときは、その位置へ差し込む(3210)
            if !insertPlainCompositionCharacterAtCursor(raw: text, normalized: String(normalizedKana)) {
                composingRawText.append(text)
                composingReading.append(normalizedKana)

                setMarkedComposingText(composingRawText)
            }
        } else {
            if currentInputMode == .kana,
                !composingReading.isEmpty,
                shouldAutoCommitConversion(beforeInserting: text) {
                commitComposingTextBeforeDelimiterInput(delimiter: text)
                refreshKeyboardStateForUserInitiatedAction(.kanaInput)
                return
            }

            if !composingRawText.isEmpty {
                commitMarkedComposingTextAsIs()
                clearComposingState()
            }

            insertTextAfterPendingCommit(text)
            clearComposingState()
        }

        if currentInputMode == .kana {
            refreshKeyboardStateForUserInitiatedAction(.kanaInput)
        } else {
            refreshKeyboardStateAsync()
        }
    }

    // ショートカットのカーソル位置の印 ‸(3735): 入れた直後にカーソルを印の位置へ戻す。入れるのは handleTextInput で
    // 同期に済んでいる(絵文字・顔文字の面は未確定を持たない)
    func moveCursorAfterShortcutInsertion(by offset: Int) {
        guard offset != 0 else {
            return
        }
        flushPendingCommitInsertion()
        markTextProxyEdit()
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
    }

    // 空白キーの長押しのトラックパッド(c10)。文脈はこの時点で 1 回だけ読み、以後はその上でカーソル位置を持つ
    // (カーソルを動かした直後に読み直すと古い値のことがある)。端に着いたときだけ少し待って読み直す
    // 始めてよいか: キーボードが出ていて、空白キーを押している間(発動までの 0.4 秒)にほかのキーの編集が無いこと
    // (押したままの削除キーなど。かな・ラテン文字・数字のキーの押下はルート側の activeLayerIndex で見る)
    func canBeginSpaceTrackpad() -> Bool {
        viewIfLoaded?.window != nil
            && CFAbsoluteTimeGetCurrent() - lastTextProxyEditAt >= SpaceTrackpad.activationDelay
    }

    func beginSpaceTrackpad() {
        guard viewIfLoaded?.window != nil else {
            return
        }
        let proxy = textDocumentProxy
        spaceTrackpadEditSerial = textProxyEditSerial
        spaceTrackpadLineEdgeLogged = []
        spaceTrackpadLineCounts = [0, 0, 0, 0]
        let before = proxy.documentContextBeforeInput
        let after = proxy.documentContextAfterInput
        spaceTrackpadSession = SpaceTrackpadCursorSession(before: before, after: after, now: CACurrentMediaTime())
        SpaceTrackpadDisplayState.shared.setActive(true)
        // 文脈は長さと改行の数だけ(中身は残さない。上下が止まる件の切り分け 3917)
        let shape: (String?) -> String = { text in
            guard let text else { return "nil" }
            return "\(text.count)字(改行\(text.filter(\.isNewline).count))"
        }
        appendKeyboardDiagnosticsLog(
            "トラックパッド開始 かな配列=\(sharedEnumValue(from: sharedDefaults, key: SharedDefaultsKeys.kanaLayoutMode, fallback: KanaLayoutMode.fiveByTwo)) 横画面=\(traitCollection.verticalSizeClass == .compact ? 1 : 0) 文脈 前=\(shape(before)) 後=\(shape(after))",
            // 個体が複数生きていると、ふつうの行は後から書いた個体のバッファーで上書きされて消える(3909 の報告の回が残らなかった)。
            // critical は別の帳簿にも積まれるので残る
            critical: true
        )
        if spaceTrackpadTouchShield == nil {
            let shield = SpaceTrackpadTouchShieldView(frame: view.bounds)
            shield.onTouch = { [weak self] in
                self?.endSpaceTrackpad()
            }
            view.addSubview(shield)
            spaceTrackpadTouchShield = shield
        }
    }

    func moveSpaceTrackpad(by step: SpaceTrackpadStep) {
        guard var session = spaceTrackpadSession else {
            return
        }
        // ほかの自前の編集が挟まった(押したままの削除キー等)。スナップショットが古いので終える
        guard textProxyEditSerial == spaceTrackpadEditSerial else {
            endSpaceTrackpad()
            return
        }
        let proxy = textDocumentProxy
        let now = CACurrentMediaTime()
        // 読み直した文脈の形(長さと改行の数だけ。中身は残さない)。上下が止まる件の切り分け(3917)
        var rereadShape: String?
        let reread = { () -> (before: String?, after: String?) in
            let before = proxy.documentContextBeforeInput
            let after = proxy.documentContextAfterInput
            let shape: (String?) -> String = { text in
                guard let text else { return "nil" }
                return "\(text.count)字(改行\(text.filter(\.isNewline).count))"
            }
            rereadShape = "前=\(shape(before)) 後=\(shape(after))"
            return (before, after)
        }
        // 行を先に動かし、同じ指の動きの横の分はその行の中で動かす(3916)。ホストへは合わせて 1 回で送る
        let lineOffset = session.utf16Offset(forLines: step.lines, now: now, rereadContext: reread)
        if step.lines != 0 {
            let base = step.lines < 0 ? 0 : 2
            spaceTrackpadLineCounts[base] += 1
            if lineOffset != 0 {
                spaceTrackpadLineCounts[base + 1] += 1
            }
        }
        if step.lines != 0, lineOffset == 0, let shape = rereadShape,
            spaceTrackpadLineEdgeLogged.insert(step.lines < 0 ? -1 : 1).inserted {
            appendKeyboardDiagnosticsLog(
                "トラックパッド 上下が端で止まった 向き=\(step.lines < 0 ? "上" : "下") 読み直した文脈 \(shape)",
                critical: true
            )
        }
        let offset = lineOffset + session.utf16Offset(forSteps: step.characters, now: now, rereadContext: reread)
        spaceTrackpadSession = session
        guard offset != 0 else {
            return
        }
        markTextProxyEdit()
        spaceTrackpadEditSerial = textProxyEditSerial
        proxy.adjustTextPosition(byCharacterOffset: offset)
    }

    // 何度呼んでもよい。表示は VC の状態に関わらず解く(解除漏れでキーの文字が消えたままにならないように)
    func endSpaceTrackpad() {
        if spaceTrackpadSession != nil {
            // かなで盤が出ず枠だけのことがある件の切り分け(3909)。盤を描いた回数が 0 なら、重ねる側に届いていない
            let display = SpaceTrackpadDisplayState.shared
            appendKeyboardDiagnosticsLog(
                "トラックパッド終了 盤の描画=\(display.boardDrawCount)回 大きさ=\(Int(display.lastBoardSize.width))x\(Int(display.lastBoardSize.height)) 描いた個体=\(display.boardDrawOwnersSummary) 自分=\(diagnosticsState.diagnosticsSessionID.prefix(8)) \(display.lastBoardAppearance) 上下 上=試\(spaceTrackpadLineCounts[0])/動\(spaceTrackpadLineCounts[1]) 下=試\(spaceTrackpadLineCounts[2])/動\(spaceTrackpadLineCounts[3])",
                critical: true
            )
        }
        spaceTrackpadSession = nil
        SpaceTrackpadDisplayState.shared.setActive(false)
        spaceTrackpadTouchShield?.removeFromSuperview()
        spaceTrackpadTouchShield = nil
    }

    // トラックパッド自身の移動以外でテキスト・選択が変わったら終える(改訂 2 の R2)。自前の編集は 0.35 秒の窓で除く
    func endSpaceTrackpadOnExternalChangeIfNeeded() {
        guard spaceTrackpadSession != nil, shouldTreatAsExternalTextChange() else {
            return
        }
        endSpaceTrackpad()
    }

    func shouldAutoCommitConversion(beforeInserting text: String) -> Bool {
        guard !text.isEmpty else {
            return false
        }

        return text.unicodeScalars.allSatisfy { scalar in
            CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.symbols.contains(scalar)
        }
    }

    func commitComposingTextBeforeDelimiterInput(delimiter: String) {
        clearRecentKanaPlainCommitUpgradeContext()

        guard !composingRawText.isEmpty,
                !composingReading.isEmpty else {
            commitMarkedComposingTextAsIs()
            clearComposingState()
            return
        }

        let sourceText = composingRawText
        let sourceReading = composingReading

        // 表示中の候補(非同期で連文節変換をマージ済み)をそのまま使う。以前は同期の単文節候補
        // (kanaKanjiCandidates)だけを見ており、連文節しか変換が無い長文では index1 が存在せず
        // 設定に関わらず常に未変換かなへ fallback していた。表示中候補なら「先頭の変換候補」設定が
        // 連文節にも効き、かつ主スレッドでの連文節DP再計算も避けられる。
        // stale-while-revalidate 表示中(前回読みの候補)に句読点で自動確定されると、
        // 古い候補を現在の読みへ確定してしまうため、鮮度が確認できない場合は同期の
        // 単文節候補へフォールバックする(非同期化以前と同等の挙動)。
        let mode = currentKanaKanjiCandidateSourceModeFromSharedDefaults()
        let isPresentationFresh = settledCandidatePresentationKey?.reading == sourceReading
        let presentationCandidates = isPresentationFresh
            ? currentCandidatePresentationForRender(systemCandidateMode: mode).candidates
            : kanaKanjiCandidates(
                for: sourceReading,
                limit: CandidateLimits.conversionDefault,
                systemCandidateMode: mode
            )

        // 自動確定候補: index0=未変換かな, index1=表示中の先頭変換候補, ... 。設定
        // delimiterAutoCommitCandidate(既定=先頭の変換候補=index1)でどれを確定するか選ぶ。
        // 確定キーは別実装で常に未変換かな。
        // かなが正書の読み(ちゃんと 等)や学習済みかな識別では表示先頭がかな自身になる。
        // その場合は index1 にもかなを置く(重複除外で次の漢字候補が繰り上がると、
        // ちゃんと。→喜屋武と のような不本意な自動確定になるため)。
        var autoCommitCandidates: [String] = [sourceText]
        if let first = presentationCandidates.first, first == sourceText {
            autoCommitCandidates.append(first)
        }
        for candidate in presentationCandidates where !autoCommitCandidates.contains(candidate) {
            autoCommitCandidates.append(candidate)
        }

        let preferredIndex = currentDelimiterAutoCommitCandidateIndexFromSharedDefaults()
        let preferredCandidate: String?

        if autoCommitCandidates.indices.contains(preferredIndex) {
            preferredCandidate = autoCommitCandidates[preferredIndex]
        } else {
            preferredCandidate = autoCommitCandidates.first
        }

        let committedText = preferredCandidate ?? sourceText
        commitComposingText(
            sourceText: sourceText,
            sourceReading: sourceReading,
            committedText: committedText,
            learn: true,
            trailingText: delimiter
        )
    }

    func commitActiveConversionBeforeDelimiterInput(
        _ conversion: ActiveConversion,
        delimiter: String
    ) {
        var autoCommitCandidates: [String] = [conversion.sourceText]

        for candidate in conversion.candidates where !autoCommitCandidates.contains(candidate) {
            autoCommitCandidates.append(candidate)
        }

        let preferredIndex = currentDelimiterAutoCommitCandidateIndexFromSharedDefaults()
        let preferredCandidate: String

        if conversion.selectedIndex > 0 {
            // 変換キーで先頭以外へ送ってあるときは、選んだ候補で確定する(以前は先頭の候補に戻って確定した。4259)
            preferredCandidate = conversion.committedText
        } else if autoCommitCandidates.indices.contains(preferredIndex) {
            preferredCandidate = autoCommitCandidates[preferredIndex]
        } else if let fallbackCandidate = autoCommitCandidates.first {
            preferredCandidate = fallbackCandidate
        } else {
            preferredCandidate = conversion.committedText
        }

        commitActiveConversion(
            conversion,
            committedText: preferredCandidate,
            learn: true,
            trailingText: delimiter
        )
    }

    func handleDeleteBackward() {
        latinSuggestionAutoSpacedWord = nil
        reconcileHostCommittedMarkedTextIfNeeded(trigger: "deleteBackward")
        if revertIdleCommitToComposingIfNeeded() {
            return
        }

        clearRecentKanaPlainCommitUpgradeContext()

        if let conversion = activeConversion {
            if usesReinsertCommit {
                // 確定と削除を同じ番に送ると、削除が落ちることがある。最後の 1 字を除いて確定する(4255)
                let committedText = wrappedCommittedTextIfNeeded(conversion.committedText)
                hasParenthesesWrapper = false
                commitActiveConversion(conversion, committedText: String(committedText.dropLast()), learn: false)
                clearComposingState()
            } else {
                commitActiveConversion(learn: false)
                clearComposingState()
                markTextProxyEdit()
                textDocumentProxy.deleteBackward()
            }
            refreshKeyboardStateAsync()
            return
        }

        if !composingRawText.isEmpty {
            // mountain view でカーソルが未確定の中にあるときは、その左 1 字を消す(3210)
            if deletePlainCompositionCharacterBeforeCursor() {
                refreshKeyboardStateAsync()
                return
            }
            // 調査用(3481): 未確定の 1 字消しで、ホストが確定済みの文字まで消す現象(メッセージで新着・通知が来た直後に
            // 数文字消える、ユーザ報告)の証拠を取る。メッセージは context に未確定を含めないので、未確定を消す前後で
            // 確定済みの文字数は変わらないはず。減っていたら消えた数と前後の長さを critical に残す
            #if DEBUG
            invalidateTextContextCache()
            let committedContextBeforeDelete = currentTextContextBeforeInput()
            let markedBeforeDelete = composingRawText
            let sinceOwnEditBeforeDeleteMs = Int((CFAbsoluteTimeGetCurrent() - lastTextProxyEditAt) * 1000)
            #endif
            composingRawText.removeLast()

            if !composingReading.isEmpty {
                composingReading.removeLast()
            }

            if composingRawText.isEmpty {
                clearMarkedComposingText()
                clearComposingState()
            } else {
                setMarkedComposingText(composingRawText)
            }

            #if DEBUG
            // ホストから届く context は setMarkedText の直後だと古いことがあるので、少し待ってから比べる
            let markedAfterDelete = composingRawText
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else {
                    return
                }
                self.invalidateTextContextCache()
                let committedContextAfterDelete = self.currentTextContextBeforeInput()
                let lostCount = committedContextBeforeDelete.count - committedContextAfterDelete.count
                // context に未確定を含めるホストでは、未確定の 1 字ぶん減るのが正常
                let includesMarkedInContext = committedContextBeforeDelete.hasSuffix(markedBeforeDelete)
                if lostCount > (includesMarkedInContext ? 1 : 0) {
                    self.appendKeyboardDiagnosticsLogFromInputHandling(
                        "未確定の1字消しで確定済みが減った lost=\(lostCount) context=len\(committedContextBeforeDelete.count)→len\(committedContextAfterDelete.count)"
                            + " markedLen=\(markedBeforeDelete.count)→\(markedAfterDelete.count) sinceOwnEditMs=\(sinceOwnEditBeforeDeleteMs)",
                        critical: true
                    )
                }
            }
            #endif

            refreshKeyboardStateAsync()
            return
        }

        if hasParenthesesWrapper {
            hasParenthesesWrapper = false
            refreshKeyboardStateAsync()
            return
        }

        noteDeleteForRecentLearnedCommit()
        markTextProxyEdit()
        textDocumentProxy.deleteBackward()
        refreshKeyboardStateAsync()
    }

    func handleSpaceInput() {
        reconcileHostCommittedMarkedTextIfNeeded(trigger: "space")
        clearRecentKanaPlainCommitUpgradeContext()

        guard currentInputMode == .kana else {
            commitActiveConversion(learn: true)

            if !composingRawText.isEmpty {
                commitMarkedComposingTextAsIs()
            }

            clearComposingState()
            insertTextAfterPendingCommit(" ")
            refreshKeyboardStateAsync()
            return
        }

        if activeConversion != nil {
            cycleActiveConversionCandidate()
            refreshKeyboardStateAsync()
            return
        }

        guard !composingReading.isEmpty else {
            if hasParenthesesWrapper {
                hasParenthesesWrapper = false
            }

            markTextProxyEdit()
            textDocumentProxy.insertText(" ")
            refreshKeyboardStateAsync()
            return
        }

        guard beginConversionFromComposingText() else {
            commitMarkedComposingTextAsIs()
            insertTextAfterPendingCommit(" ")
            clearComposingState()
            refreshKeyboardStateAsync()
            return
        }

        refreshKeyboardStateAsync()
    }

    func handleReturnInput() {
        reconcileHostCommittedMarkedTextIfNeeded(trigger: "return")
        let hasActiveConversion = activeConversion != nil
        let hasComposingText = !composingRawText.isEmpty

        if hasActiveConversion {
            if let activeConversion {
                rememberRecentKanaPlainCommit(
                    sourceText: activeConversion.sourceText,
                    sourceReading: activeConversion.reading,
                    committedText: activeConversion.sourceText
                )
            }

            commitActiveConversion(learn: true)
            refreshKeyboardStateForUserInitiatedAction(.commit)
            return
        }

        if hasComposingText {
            rememberRecentKanaPlainCommit(
                sourceText: composingRawText,
                sourceReading: composingReading,
                committedText: composingRawText
            )

            commitComposingText(
                sourceText: composingRawText,
                sourceReading: composingReading,
                committedText: composingRawText,
                learn: true
            )
            refreshKeyboardStateForUserInitiatedAction(.commit)
            return
        }

        if hasParenthesesWrapper {
            clearRecentKanaPlainCommitUpgradeContext()
            markTextProxyEdit()
            textDocumentProxy.insertText("()")
            clearComposingState()
            refreshKeyboardStateAsync()
            return
        }

        clearRecentKanaPlainCommitUpgradeContext()
        clearComposingState()
        markTextProxyEdit()
        textDocumentProxy.insertText("\n")
        refreshKeyboardStateAsync()
    }

    func handleConversionCandidateSelection(_ index: Int) {
        reconcileHostCommittedMarkedTextIfNeeded(trigger: "candidate")
        clearRecentKanaPlainCommitUpgradeContext()

        // stale-while-revalidate 表示中(前回読みの候補を暫定表示)にタップされた場合、
        // 古い候補を現在の読みへ確定する事故を防ぐ(表示が確定していない間は無視)。
        if currentInputMode == .kana,
            activeConversion == nil,
            !composingReading.isEmpty,
            settledCandidatePresentationKey?.reading != effectiveComposingReading {
            return
        }

        if currentInputMode == .latin {
            // 置き換えるのは候補が一致した部分だけ(Early Bir で Birds を選んだら Bir だけを置き換える。3372)
            let lookup = currentLatinSuggestionsWithMatchedQuery(limit: CandidateLimits.latinSuggestionDefault)
            let token = lookup.matchedQuery

            guard !token.isEmpty,
                lookup.results.indices.contains(index) else {
                return
            }

            commitLatinSuggestion(lookup.results[index], replacing: token)
            refreshKeyboardStateAsync()
            return
        }

        guard currentInputMode == .kana else {
            return
        }

        if let conversion = activeConversion {
            guard conversion.candidates.indices.contains(index) else {
                return
            }

            let selectedCandidate = conversion.candidates[index]
            // 候補の列からかな(読みそのまま)を選ぶのも、かな候補チップのタップと同じ明示の選択なので、かなを学習する。
            // 漢字で学習した後(さん→産)にかなを選んでも戻らなかった(4139、ユーザ報告)
            commitActiveConversion(
                conversion,
                committedText: selectedCandidate,
                learn: true,
                learnKanaIdentity: true
            )
            refreshKeyboardStateAsync()
            return
        }

        guard !composingReading.isEmpty else {
            return
        }

        // 表示に使っているのと同一の候補リストを index 参照する(再計算しない)。
        // 連文節候補は非同期経路(settled presentation)にのみ挿入されるため、ここで
        // kanaKanjiCandidates を再計算すると表示とズレて末尾候補が範囲外になり、タップ
        // しても確定しない不具合になっていた。表示と同じ presentation を使うことで一致させる。
        let presentation = currentCandidatePresentationForRender(
            systemCandidateMode: currentKanaKanjiCandidateSourceModeFromSharedDefaults()
        )

        guard presentation.candidates.indices.contains(index) else {
            return
        }

        // mountain view でカーソルが未確定の中にあるときは、左区間だけが対象(3210)
        commitComposingText(
            sourceText: effectiveComposingRawText,
            sourceReading: effectiveComposingReading,
            committedText: presentation.candidates[index],
            learn: true,
            learnKanaIdentity: true,  // 候補の列からかなを選んだときも学習する(上の activeConversion の分岐と同じ。4139)
            chosen: index > 0
        )
        refreshKeyboardStateAsync()
    }

    func commitLatinSuggestion(_ suggestion: String, replacing token: String) {
        guard !suggestion.isEmpty,
            !token.isEmpty else {
            return
        }

        commitActiveConversion(learn: true)

        if !composingRawText.isEmpty {
            commitMarkedComposingTextAsIs()
            clearComposingState()
        }
        flushPendingCommitInsertion()

        let contextBeforeInput = currentTextContextBeforeInput()

        if contextBeforeInput.hasSuffix(token) {
            deleteBackwardCharacterCount(token.count)
        }

        markTextProxyEdit()
        textDocumentProxy.insertText(suggestion)
        clearComposingState()

        // 純正の予測変換と同じく、確定した語の後ろに空白を 1 つ付ける(カーソルの直後が既に空白なら付けない。3373)
        let nextCharacter = textDocumentProxy.documentContextAfterInput?.first
        if nextCharacter.map({ !$0.isWhitespace }) ?? true {
            markTextProxyEdit()
            textDocumentProxy.insertText(" ")
            latinSuggestionAutoSpacedWord = suggestion
        } else {
            latinSuggestionAutoSpacedWord = nil
        }
    }

    // 欧文サジェストで付けた空白の直後に句読点を打ったら、空白を句読点の後ろへ回す(Birds , → Birds, )。純正と同じ動き(3373)
    static let latinAutoSpaceSwappingPunctuation: Set<String> = [".", ",", "!", "?", ";", ":"]
    // こちらは空白を消して語の直後に付けるだけ(後ろに空白を付けない)。日本語の句読点と閉じ括弧・閉じ引用符
    // (『A』が『A 』にならない)。かな入力・数字入力に切り替えて打っても効く(3373)
    static let latinAutoSpaceAbsorbingPunctuation: Set<String> = [
        "。", "、", "，", "．", "！", "？", "：", "；", "…", "・",
        "』", "」", "）", "】", "〉", "》", "〕", "］", "｝", "”", "’",
        ")", "]", "}", "\"", "'",
    ]

    func consumeLatinSuggestionAutoSpace(beforeInserting text: String) -> Bool {
        guard let word = latinSuggestionAutoSpacedWord else {
            return false
        }

        latinSuggestionAutoSpacedWord = nil

        let swaps = Self.latinAutoSpaceSwappingPunctuation.contains(text)
        guard swaps || Self.latinAutoSpaceAbsorbingPunctuation.contains(text),
            composingRawText.isEmpty,
            activeConversion == nil,
            currentTextContextBeforeInput().hasSuffix(word + " ") else {
            return false
        }

        markTextProxyEdit()
        textDocumentProxy.deleteBackward()
        markTextProxyEdit()
        textDocumentProxy.insertText(swaps ? text + " " : text)
        return true
    }

    func handleCommitComposingText() {
        reconcileHostCommittedMarkedTextIfNeeded(trigger: "commit")
        clearRecentKanaPlainCommitUpgradeContext()

        guard currentInputMode == .kana else {
            return
        }

        if let activeConversion {
            commitActiveConversion(
                activeConversion,
                committedText: activeConversion.sourceText,
                learn: true
            )
            clearComposingState()
            refreshKeyboardStateForUserInitiatedAction(.commit)
            return
        }

        guard !composingRawText.isEmpty else {
            return
        }

        let topCandidate = currentCandidatePresentationForRender(
            systemCandidateMode: currentKanaKanjiCandidateSourceModeFromSharedDefaults()
        ).candidates.first
        commitComposingText(
            sourceText: composingRawText,
            sourceReading: composingReading,
            committedText: composingRawText,
            learn: true,
            learnKanaIdentity: true,  // かな候補チップの明示タップ=かなが正書という意思表示
            chosen: topCandidate != composingRawText
        )
        refreshKeyboardStateForUserInitiatedAction(.commit)
    }

    // カタカナのチップのタップ(4127)。カタカナで確定し、読み→カタカナを追加語彙に入れる(自分で登録した語として。
    // 取り消しの表示や印は付けない。12-12 ユーザ決定)。次からは変換候補の列に並ぶのでチップは出なくなる
    func handleCommitKatakanaChip() {
        guard currentInputMode == .kana else {
            return
        }
        let reading = activeConversion?.reading ?? (composingReading.isEmpty ? composingRawText : composingReading)
        let katakana = katakanaCommittedText(from: activeConversion?.sourceText ?? composingRawText)
        handleCommitComposingTextAsKatakana()
        // 1 字の読み(い→イ)は登録しない。追加語彙は文の中で優遇されるので、1 字のカタカナが安い部品になり
        // おかしるい が お菓子+る+イ に割れた(4141、ユーザ報告)。確定はカタカナのまま行なう
        guard KanaTextNormalizer.normalizedReading(reading).count >= 2 else {
            return
        }
        if kanaKanjiStore.addUserRegisteredAjoutEntry(reading: reading, surface: katakana) {
            kanaKanjiConverter.clearSharedDataCaches()
        }
    }

    func handleCommitComposingTextAsKatakana() {
        reconcileHostCommittedMarkedTextIfNeeded(trigger: "commitKatakana")
        clearRecentKanaPlainCommitUpgradeContext()

        guard currentInputMode == .kana else {
            return
        }

        if let activeConversion {
            let committedText = katakanaCommittedText(from: activeConversion.sourceText)

            commitActiveConversion(
                activeConversion,
                committedText: committedText,
                learn: true
            )
            clearComposingState()
            refreshKeyboardStateForUserInitiatedAction(.commit)
            return
        }

        guard !composingRawText.isEmpty else {
            return
        }

        let committedText = katakanaCommittedText(from: composingRawText)

        commitComposingText(
            sourceText: composingRawText,
            sourceReading: composingReading,
            committedText: committedText,
            learn: true
        )
        refreshKeyboardStateForUserInitiatedAction(.commit)
    }

    func katakanaCommittedText(from text: String) -> String {
        guard !text.isEmpty else {
            return text
        }

        return text.applyingTransform(.hiraganaToKatakana, reverse: false) ?? text
    }

    func clearRecentKanaPlainCommitUpgradeContext() {
        recentKanaPlainCommit = nil
    }

    func rememberRecentKanaPlainCommit(
        sourceText: String,
        sourceReading: String,
        committedText: String,
        fromIdleCommit: Bool = false
    ) {
        guard !sourceText.isEmpty,
                !committedText.isEmpty else {
            recentKanaPlainCommit = nil
            return
        }

        recentKanaPlainCommit = RecentKanaPlainCommit(
            sourceText: sourceText,
            sourceReading: sourceReading,
            committedText: committedText,
            committedAt: Date(),
            fromIdleCommit: fromIdleCommit
        )
    }

    func upgradeRecentKanaCommitToKatakana() -> Bool {
        guard let recentKanaPlainCommit else {
            return false
        }

        if Date().timeIntervalSince(recentKanaPlainCommit.committedAt) > recentKanaPlainCommitUpgradeWindow {
            self.recentKanaPlainCommit = nil
            return false
        }

        let katakanaText = katakanaCommittedText(from: recentKanaPlainCommit.committedText)
        guard katakanaText != recentKanaPlainCommit.committedText else {
            self.recentKanaPlainCommit = nil
            return false
        }

        let contextBeforeInput = currentTextContextBeforeInput()
        guard contextBeforeInput.hasSuffix(recentKanaPlainCommit.committedText) else {
            self.recentKanaPlainCommit = nil
            return false
        }

        deleteBackwardCharacterCount(recentKanaPlainCommit.committedText.count)
        markTextProxyEdit()
        textDocumentProxy.insertText(katakanaText)
        markTextProxyEdit()
        textDocumentProxy.unmarkText()

        if !recentKanaPlainCommit.sourceReading.isEmpty, allowsLearningInCurrentField {
            kanaKanjiConverter.learn(
                reading: recentKanaPlainCommit.sourceReading,
                candidate: katakanaText
            )
        }

        self.recentKanaPlainCommit = nil
        clearComposingState()
        return true
    }

    // キーボードが閉じる(メモの完了ボタン/他アプリへ切替/キーボード切替)ときに未確定を確定する。
    // Apple 純正はキーボード終了で未確定を確定するが、écritu は marked のまま残していたため、
    // ホスト次第で「下線付きのまま残る」「未確定が消える」のどちらかになっていた(ユーザ報告 2680)。
    // viewWillDisappear の時点ではプロキシ編集がまだ届くので、ここで実テキストに確定する。
    // 学習はしない(ユーザが候補を選んだわけではない)。
    func commitPendingComposingTextForKeyboardDismiss() {
        // 閉じた後の番では届かないので、待たせているものはここで入れる(4254)
        flushPendingCommitInsertion()
        isCommittingForDismiss = true
        defer { isCommittingForDismiss = false }
        guard currentInputMode == .kana else {
            return
        }
        // まだホストへ渡していない未確定は、下線を外すだけでは入らない
        if let held = heldMarkedText, activeConversion != nil || !composingRawText.isEmpty {
            heldMarkedText = nil
            markTextProxyEdit()
            textDocumentProxy.insertText(held)
            activeConversion = nil
            clearComposingState()
            return
        }
        if let activeConversion {
            appendKeyboardDiagnosticsLogFromInputHandling(
                "キーボード終了で変換中を確定 committedLen=\(activeConversion.committedText.count)"
            )
            commitActiveConversion(learn: false)
            clearComposingState()
            return
        }
        guard !composingRawText.isEmpty else {
            return
        }
        appendKeyboardDiagnosticsLogFromInputHandling(
            "キーボード終了で未確定を確定 composingLen=\(composingRawText.count)"
        )
        commitComposingText(
            sourceText: composingRawText,
            sourceReading: composingReading,
            committedText: composingRawText,
            learn: false
        )
    }

    // iPad 用の配列: かなのままラテン文字・数字のキーを押したとき。かなの未確定(変換中も)があれば確定し、その字を
    // 確定した文字列の後ろに続けて 1 回で入れる(句読点で確定するときと同じ trailingText)。確定と字を別々に入れると、
    // 字が確定した文字列の前に入った(4010、ユーザ報告)。確定するのは未確定のかなそのまま(モード切替のときと同じ。
    // かな識別の学習はしない)。未確定が無ければふつうの入力
    func handlePadDirectTextInput(_ text: String) {
        guard !text.isEmpty else {
            return
        }
        reconcileHostCommittedMarkedTextIfNeeded(trigger: "padDirectInput")
        guard currentInputMode == .kana, activeConversion != nil || !composingRawText.isEmpty else {
            handleTextInput(text)
            return
        }
        clearRecentKanaPlainCommitUpgradeContext()
        if let activeConversion {
            commitActiveConversion(
                activeConversion,
                committedText: activeConversion.committedText,
                learn: true,
                trailingText: text
            )
        } else {
            commitComposingText(
                sourceText: composingRawText,
                sourceReading: composingReading,
                committedText: composingRawText,
                learn: true,
                trailingText: text
            )
        }
        refreshKeyboardStateForUserInitiatedAction(.kanaInput)
    }

    func commitPendingComposingTextBeforeInputModeSwitch() {
        clearRecentKanaPlainCommitUpgradeContext()

        guard currentInputMode == .kana else {
            return
        }

        if activeConversion != nil {
            commitActiveConversion(learn: true)
            return
        }

        guard !composingRawText.isEmpty else {
            return
        }

        commitComposingText(
            sourceText: composingRawText,
            sourceReading: composingReading,
            committedText: composingRawText,
            learn: true
        )
    }

    func cycleActiveConversionCandidate() {
        reconcileHostCommittedMarkedTextIfNeeded(trigger: "cycle")
        guard var conversion = activeConversion,
                !conversion.candidates.isEmpty else {
            return
        }

        let nextIndex = (conversion.selectedIndex + 1) % conversion.candidates.count
        replaceActiveConversionText(with: conversion.candidates[nextIndex], conversion: &conversion)
        activeConversion = conversion
    }

    // 変換キーで送る候補の列(3714)。候補欄に出している列(連文節+単文節の合流、提示層の並べ替え済み)がその読みのものなら
    // それをそのまま使う。無ければ単文節、それも空なら連文節を同期で引く。以前は単文節だけを見ていたので、
    // かんじへんかん のように連文節しか候補を返さない読みでは変換を始められず、かなのまま確定して空白が入っていた(ユーザ報告)
    func conversionKeyCandidates(for reading: String, composingRawText: String, limit: Int) -> [String] {
        let mode = currentKanaKanjiCandidateSourceModeFromSharedDefaults()
        if let settled = settledCandidatePresentation, let key = settledCandidatePresentationKey,
            key.reading == reading, key.composingRawText == composingRawText, !settled.candidates.isEmpty {
            return settled.candidates
        }
        let single = kanaKanjiCandidates(for: reading, limit: limit, systemCandidateMode: mode)
        if !single.isEmpty {
            return single
        }
        let converter = kanaKanjiConverter
        return candidateGenerationQueue.sync {
            converter.multiClauseCandidates(for: reading, systemCandidateMode: mode)
        }
    }

    func beginConversionFromComposingText() -> Bool {
        guard !composingRawText.isEmpty,
                !composingReading.isEmpty else {
            return false
        }

        // mountain view でカーソルが未確定の中にあるときは、左区間を先頭候補で確定する(循環はしない。3210)
        if usesPlainTextComposition, plainCompositionCursorOffset != nil {
            let reading = effectiveComposingReading
            guard !reading.isEmpty,
                let first = conversionKeyCandidates(
                    for: reading,
                    composingRawText: effectiveComposingRawText,
                    limit: 1
                ).first else {
                return false
            }
            commitComposingText(
                sourceText: effectiveComposingRawText,
                sourceReading: reading,
                committedText: first,
                learn: true
            )
            return true
        }

        let candidates = conversionKeyCandidates(
            for: composingReading,
            composingRawText: composingRawText,
            limit: effectiveKanaConversionCandidateLimit()
        )

        guard let firstCandidate = candidates.first else {
            return false
        }

        let sourceText = composingRawText
        let reading = composingReading
        replaceComposingText(with: firstCandidate)

        activeConversion = ActiveConversion(
            reading: reading,
            sourceText: sourceText,
            candidates: candidates,
            selectedIndex: 0,
            committedText: firstCandidate
        )

        // mountain view では、いま本文に置いた候補(firstCandidate)を変換中も覚えておく。clearComposingState は
        // これも空にするので、残さないと確定(削除キー・候補のタップ・次の打鍵)が本文の候補を消さずにもう一度差し込み、
        // 変換を送るたびにも前の候補が残っていた(了解 → [削除] で 了解了。テスター報告 3985)
        let presentedConversionText = plainCompositionPresentedText
        clearComposingState()
        if usesPlainTextComposition {
            plainCompositionPresentedText = presentedConversionText
        }
        return true
    }

    func replaceComposingText(with replacement: String) {
        setMarkedComposingText(replacement)
    }

    func replaceActiveConversionText(
        with replacement: String,
        conversion: inout ActiveConversion
    ) {
        setMarkedComposingText(replacement)

        if let replacementIndex = conversion.candidates.firstIndex(of: replacement) {
            conversion.selectedIndex = replacementIndex
        }

        conversion.committedText = replacement
    }

    // 入力が一定時間止まったら未確定(marked)を実テキストに確定する。
    // ホストは送信時に拡張のmarkedを破棄するため、送信前に確定しておくことで送信に乗せる。
    func scheduleIdleCommitIfNeeded() {
        cancelIdleCommit()

        // mountain view では未確定は最初から本文にあり、tokushima では未確定はキーボードの中に
        // ある(送信で消えるものが無い)ので、アイドル確定は不要(3210/3211)
        guard !usesPlainTextComposition, !usesInternalCompositionPreview,
            currentInputMode == .kana,
            activeConversion == nil,
            !composingRawText.isEmpty,
            currentIdleCommitEnabled(from: sharedDefaults) else {
            return
        }

        let interval = currentIdleCommitInterval(from: sharedDefaults)
        let work = DispatchWorkItem { [weak self] in
            self?.performIdleCommit()
        }
        idleCommitWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: work)
    }

    func cancelIdleCommit() {
        idleCommitWorkItem?.cancel()
        idleCommitWorkItem = nil
    }

    func performIdleCommit() {
        idleCommitWorkItem = nil
        // 閉じかけ・表示を奪われた後は窓口を触らない(4086。isHostTextSessionLive のコメント)
        guard isHostTextSessionLive else {
            return
        }

        guard currentInputMode == .kana,
            activeConversion == nil,
            !composingRawText.isEmpty,
            currentIdleCommitEnabled(from: sharedDefaults) else {
            return
        }

        // 行頭・確定文字なし(context空)では未確定のまま送信に乗る(host が marked を送る)。
        // この場合はアイドル確定する必要がなく、確定すると再変換できなくなるので避ける。
        guard !currentTextContextBeforeInput().isEmpty else {
            appendKeyboardDiagnosticsLogFromInputHandling(
                "アイドル確定スキップ 行頭(確定文字なし) composingLen=\(composingRawText.count)"
            )
            return
        }

        let committedRawText = composingRawText
        let committedReading = composingReading

        appendKeyboardDiagnosticsLogFromInputHandling(
            "アイドル確定 composingLen=\(committedRawText.count)"
        )

        commitComposingText(
            sourceText: committedRawText,
            sourceReading: committedReading,
            committedText: committedRawText,
            learn: false
        )
        refreshKeyboardStateForUserInitiatedAction(.commit)

        // 直後の削除キーで未確定へ戻せるよう記録する(fromIdleCommit)。
        rememberRecentKanaPlainCommit(
            sourceText: committedRawText,
            sourceReading: committedReading,
            committedText: committedRawText,
            fromIdleCommit: true
        )
    }

    // アイドル確定の直後に削除キーが押されたら、1文字削除ではなく
    // 確定した文字列を未確定(marked)状態に戻す。
    func revertIdleCommitToComposingIfNeeded() -> Bool {
        guard let recent = recentKanaPlainCommit,
            recent.fromIdleCommit,
            currentInputMode == .kana,
            activeConversion == nil,
            composingRawText.isEmpty else {
            return false
        }

        if Date().timeIntervalSince(recent.committedAt) > idleCommitUndoWindow {
            recentKanaPlainCommit = nil
            return false
        }

        let contextBeforeInput = currentTextContextBeforeInput()
        guard contextBeforeInput.hasSuffix(recent.committedText) else {
            recentKanaPlainCommit = nil
            return false
        }

        recentKanaPlainCommit = nil

        deleteBackwardCharacterCount(recent.committedText.count)
        composingRawText = recent.sourceText
        composingReading = recent.sourceReading
        rememberComposingContextPrefixTail()
        // 消した直後なので、未確定は少し待ってから送る(4254)
        holdMarkedTextBriefly()
        setMarkedComposingText(recent.sourceText)

        appendKeyboardDiagnosticsLogFromInputHandling(
            "アイドル確定を削除キーで未確定へ復帰 len=\(recent.sourceText.count)"
        )
        refreshKeyboardStateAsync()
        return true
    }

    func deleteBackwardCharacterCount(_ count: Int) {
        guard count > 0 else {
            return
        }

        flushPendingCommitInsertion()
        markTextProxyEdit()
        for _ in 0..<count {
            textDocumentProxy.deleteBackward()
        }
    }

    func clearComposingState() {
        composingRawText = ""
        composingReading = ""
        plainCompositionPresentedText = ""
        plainCompositionCursorOffset = nil
        hasParenthesesWrapper = false
        composingContextPrefixTail = ""
        invalidateSettledCandidatePresentation()
        cancelIdleCommit()

        if activeConversion == nil {
            stopMarkedTextWatchdog()
        }
    }

    func toggleParenthesesWrapper() {
        guard currentInputMode == .kana else {
            return
        }

        hasParenthesesWrapper.toggle()
        refreshKeyboardStateForUserInitiatedAction(.postModifier)
    }

    func wrappedCommittedTextIfNeeded(_ text: String) -> String {
        guard hasParenthesesWrapper else {
            return text
        }

        if text.hasPrefix("(") && text.hasSuffix(")") {
            return text
        }

        return "(\(text))"
    }

    // パスワード等の secure フィールド(isSecureTextEntry)では入力内容を学習語彙に残さない
    // (ガイドライン5.1.1)。実際には iOS が secure 欄でカスタムキーボードを純正に自動で
    // 差し替えるため通常この経路には到達しないが、ホスト実装の不備や将来の挙動変化に
    // 備えて全学習経路の合流点(kanaKanjiConverter.learn の3呼び出し)で防御的に遮断する。
    // secure でないことが多いワンタイムコード・クレジットカード番号・パスワード種別の
    // textContentType も対象(2785)
    var allowsLearningInCurrentField: Bool {
        // textContentType は UITextContentType?? (プロトコル要件 optional の optional)
        Self.allowsLearning(
            isSecureTextEntry: textDocumentProxy.isSecureTextEntry,
            keyboardType: textDocumentProxy.keyboardType,
            textContentType: textDocumentProxy.textContentType ?? nil
        )
    }

    // 判定の本体(テストから直接呼ぶ。privacy.html で約束している挙動なので回帰テストで守る。2026-10-25)
    static func allowsLearning(
        isSecureTextEntry: Bool?,
        keyboardType: UIKeyboardType?,
        textContentType: UITextContentType?
    ) -> Bool {
        guard isSecureTextEntry != true else {
            return false
        }
        // 数字入力用のキーボード種別(電話番号・暗証番号・金額)の欄でも学習しない(3309)。ホストが
        // numberPad 等を指定していても écritu は出てくるので、かな→数字の変換(さんぜん→3000)が
        // 読みと対で覚えられるのを防ぐ
        if let keyboardType,
            learningDeniedKeyboardTypes.contains(keyboardType) {
            return false
        }
        guard let textContentType else {
            return true
        }
        return !learningDeniedTextContentTypes.contains(textContentType)
    }

    // ユーザー名・メールアドレス・電話番号は 3309 で追加(セキュリティー検査 2026-10-02)。
    // 個人を識別する値で、変換の学習に残す意味も無い
    static let learningDeniedTextContentTypes: Set<UITextContentType> = [
        .password, .newPassword, .oneTimeCode, .creditCardNumber,
        .username, .emailAddress, .telephoneNumber
    ]

    static let learningDeniedKeyboardTypes: Set<UIKeyboardType> = [
        .numberPad, .phonePad, .asciiCapableNumberPad, .decimalPad
    ]

    func commitComposingText(
        sourceText: String,
        sourceReading: String,
        committedText: String,
        learn: Bool,
        learnKanaIdentity: Bool = false,
        chosen: Bool = false,
        trailingText: String = ""
    ) {
        MemoryForensics.noteCommitted(characters: committedText.count + trailingText.count)
        let isChosen = chosen && !isCompositionAfterDigit(composingRawText: sourceText)
        let committedTextForInsertion = wrappedCommittedTextIfNeeded(committedText) + trailingText
        // mountain view: 確定は左区間だけ。右側に残りがあれば次の未確定として引き継ぐ(3210)
        let plainRemainderRaw: String = usesPlainTextComposition
            ? String(composingRawText.dropFirst(min(sourceText.count, composingRawText.count)))
            : ""
        let plainRemainderReading: String = usesPlainTextComposition
            ? String(composingReading.dropFirst(min(sourceReading.count, composingReading.count)))
            : ""
        commitMarkedTextByReplacingCurrentMarkedText(
            currentMarkedText: sourceText,
            committedText: committedTextForInsertion,
            sourceTextForFallbackReplacement: sourceText
        )

        // 日付の候補(あさって→10月10日 等)は日ごとに変わるので学習しない(3445)
        var learnedUndo: KanaKanjiStore.LearningUndoSnapshot? = nil
        if learn, allowsLearningInCurrentField,
            !RelativeDateCandidates.isGeneratedCandidate(committedText, reading: sourceReading) {
            learnedUndo = kanaKanjiConverter.learn(
                reading: sourceReading,
                candidate: committedText,
                allowKanaIdentity: learnKanaIdentity,
                chosen: isChosen
            )
        }

        if usesPlainTextComposition, !plainRemainderRaw.isEmpty {
            // 右側の残りが次の未確定になるので、直後の削除は未確定に掛かる(学習の取り消しの対象にしない)
            recentLearnedCommit = nil
            adoptPlainCompositionRemainder(rawRemainder: plainRemainderRaw, readingRemainder: plainRemainderReading)
            return
        }
        clearComposingState()
        rememberLearnedCommit(learnedUndo, committedText: committedText, insertedText: committedTextForInsertion)
    }

    func commitActiveConversion(learn: Bool) {
        guard let activeConversion else {
            return
        }

        commitActiveConversion(
            activeConversion,
            committedText: activeConversion.committedText,
            learn: learn
        )
    }

    func commitActiveConversion(
        _ conversion: ActiveConversion,
        committedText: String,
        learn: Bool,
        learnKanaIdentity: Bool = false,
        trailingText: String = ""
    ) {
        let committedTextForInsertion = wrappedCommittedTextIfNeeded(committedText) + trailingText
        MemoryForensics.noteCommitted(characters: committedTextForInsertion.count)
        let isAfterDigit = isCompositionAfterDigit(composingRawText: conversion.committedText)

        commitMarkedTextByReplacingCurrentMarkedText(
            currentMarkedText: conversion.committedText,
            committedText: committedTextForInsertion,
            sourceTextForFallbackReplacement: conversion.sourceText
        )

        // 先頭でない候補を自分で選んだ確定(候補のタップ、変換キーで送って確定)。4259
        let isExplicitSelection = learnKanaIdentity
            || (conversion.selectedIndex > 0 && committedText == conversion.committedText)
        let isChosen = isExplicitSelection && committedText != conversion.candidates.first && !isAfterDigit
        var learnedUndo: KanaKanjiStore.LearningUndoSnapshot? = nil
        if learn, allowsLearningInCurrentField,
            !RelativeDateCandidates.isGeneratedCandidate(committedText, reading: conversion.reading) {
            learnedUndo = kanaKanjiConverter.learn(
                reading: conversion.reading,
                candidate: committedText,
                allowKanaIdentity: learnKanaIdentity,
                chosen: isChosen
            )
        }

        self.activeConversion = nil
        clearComposingState()
        rememberLearnedCommit(learnedUndo, committedText: committedText, insertedText: committedTextForInsertion)
    }

    // 未確定の直前が数字か。数字の後ろで選んだ助数詞(3+階)は、数字なしの読み(かい)で選んだことにしない(4259)。確定の前に呼ぶ
    func isCompositionAfterDigit(composingRawText: String) -> Bool {
        precedingCharacterBeforeComposition(composingRawText: composingRawText)
            .map(KanaKanjiConverter.isCounterBoostDigit) ?? false
    }

    // 学習した確定を覚えておく(直後の削除で取り消すため。3741、ユーザ指定)。確定した語の後ろに一緒に入れた文字
    // (句読点・括弧の閉じ)の数を数え、削除がそれを越えて確定した語に入ったら取り消す
    func rememberLearnedCommit(
        _ undo: KanaKanjiStore.LearningUndoSnapshot?,
        committedText: String,
        insertedText: String
    ) {
        guard let undo else {
            recentLearnedCommit = nil
            return
        }
        var trailingCount = 0
        if let range = insertedText.range(of: committedText, options: .backwards) {
            trailingCount = insertedText.distance(from: range.upperBound, to: insertedText.endIndex)
        }
        recentLearnedCommit = RecentLearnedCommit(
            undo: undo,
            trailingCount: trailingCount,
            committedAt: Date(),
            expectedEditSerial: textProxyEditSerial
        )
    }

    // 削除キー(未確定が無いとき)。学習した確定の直後(15 秒以内)で、間に別の編集が挟まっておらず、削除が確定した語まで
    // 届いたら、その確定の学習を学習する前の状態に戻す(打ち間違いで確定した語を学習に残さない。3741、ユーザ指定)。
    // ホストから受け取る文書の内容は当てにならないことがあるので、削除キーの回数と編集の通し番号で判定する
    func noteDeleteForRecentLearnedCommit() {
        guard var recent = recentLearnedCommit else {
            return
        }
        guard recent.expectedEditSerial == textProxyEditSerial,
            Date().timeIntervalSince(recent.committedAt) <= Self.learnedCommitUndoWindow else {
            recentLearnedCommit = nil
            return
        }
        recent.deletes += 1
        if recent.deletes > recent.trailingCount {
            kanaKanjiConverter.undoLearning(recent.undo)
            recentLearnedCommit = nil
            // 診断ログに語は残さない(入力内容を記録しない)
            appendKeyboardDiagnosticsLogFromInputHandling("確定直後の削除で学習を取り消した 読み=\(recent.undo.reading.count)字")
        } else {
            // この削除の markTextProxyEdit で通し番号が 1 進む
            recent.expectedEditSerial = textProxyEditSerial &+ 1
            recentLearnedCommit = recent
        }
    }

    func applyKanaPostModifier(
        _ buttonState: KanaPostModifierButtonState,
        preferLatestContext: Bool = false
    ) -> KanaPostModifierApplyOutcome {
        let hadPendingComposingText = !composingRawText.isEmpty
            || !composingReading.isEmpty
            || activeConversion != nil

        commitActiveConversion(learn: true)

        let resolvedButtonState: KanaPostModifierButtonState = {
            guard preferLatestContext else {
                return buttonState
            }

            let contextForResolution: String?

            if !composingRawText.isEmpty {
                // mountain view でカーソルが途中なら、その左の字で決める。描画(postModifierContextForRender)と同じ値にする(3697)
                contextForResolution = effectiveComposingRawText.isEmpty ? nil : effectiveComposingRawText
            } else {
                contextForResolution = currentTextContextBeforeInputTail(
                    maxLength: TextContextLimits.synchronizedContextTailLength
                )
            }

            let latestState = FlickKanaLayout.postModifierButtonState(
                contextBeforeInput: contextForResolution
            )

            return latestState == .kaomoji ? buttonState : latestState
        }()

        func normalizedHiraganaKanaForPostModifier(_ character: Character) -> Character? {
            let source = String(character)
            let transformed = source.applyingTransform(.hiraganaToKatakana, reverse: true) ?? source

            guard transformed.count == 1,
                let normalized = transformed.first else {
                return nil
            }

            return normalized
        }

        func shouldSuppressRapidDakutenSecondTap(for character: Character) -> Bool {
            guard resolvedButtonState == .dakuten,
                let normalized = normalizedHiraganaKanaForPostModifier(character),
                Self.rapidDakutenSecondTapTargets.contains(normalized) else {
                return false
            }

            let elapsed = CFAbsoluteTimeGetCurrent() - lastKanaPostModifierAppliedAt

            guard elapsed >= 0,
                elapsed < KanaPostModifierSafetyLimits.rapidDakutenSecondTapSuppressionSec,
                let previousCharacter = lastKanaPostModifierResultCharacter,
                let normalizedPrevious = normalizedHiraganaKanaForPostModifier(previousCharacter),
                normalizedPrevious == normalized else {
                return false
            }

            appendKeyboardDiagnosticsLogFromInputHandling(
                "後置修飾2段階抑止 normalized=\(normalized) elapsedMs=\(Int((elapsed * 1000).rounded()))"
            )
            return true
        }

        func resolvedPostModifierCharacter(from character: Character) -> Character? {
            guard !shouldSuppressRapidDakutenSecondTap(for: character) else {
                return nil
            }

            return FlickKanaLayout.postfixModifiedCharacter(
                from: character,
                for: resolvedButtonState
            )
        }

        // mountain view でカーソルが未確定の途中にあるときは、末尾ではなくカーソルの左の 1 字に当てる。ほくは の ほ を消して
        // 打ち直し、濁点を押しても ぼ にならなかった(末尾の は を見ていた。テスター報告 3697)。カーソルが先頭なら何もしない
        if currentInputMode == .kana, usesPlainTextComposition, let offset = plainCompositionCursorOffset {
            var rawChars = Array(composingRawText)
            guard offset > 0, offset <= rawChars.count,
                let replacedCharacter = resolvedPostModifierCharacter(from: rawChars[offset - 1]) else {
                return .ignored
            }
            rawChars[offset - 1] = replacedCharacter
            var readingChars = Array(composingReading)
            if offset - 1 < readingChars.count,
                let normalizedKana = KanaTextNormalizer.normalizedKanaCharacter(from: String(replacedCharacter)) {
                readingChars[offset - 1] = normalizedKana
            }
            composingRawText = String(rawChars)
            composingReading = String(readingChars)
            presentPlainComposition(composingRawText)
            lastKanaPostModifierAppliedAt = CFAbsoluteTimeGetCurrent()
            lastKanaPostModifierResultCharacter = replacedCharacter
            refreshKeyboardStateForUserInitiatedAction(.postModifier)
            return .applied
        }

        if currentInputMode == .kana,
            !composingRawText.isEmpty,
            let lastCharacter = composingRawText.last,
            let replacedCharacter = resolvedPostModifierCharacter(from: lastCharacter) {
            composingRawText.removeLast()
            composingRawText.append(String(replacedCharacter))

            if !composingReading.isEmpty {
                composingReading.removeLast()
            }

            if let normalizedKana = KanaTextNormalizer.normalizedKanaCharacter(from: String(replacedCharacter)) {
                composingReading.append(normalizedKana)
            }

            setMarkedComposingText(composingRawText)
            lastKanaPostModifierAppliedAt = CFAbsoluteTimeGetCurrent()
            lastKanaPostModifierResultCharacter = replacedCharacter
            refreshKeyboardStateForUserInitiatedAction(.postModifier)
            return .applied
        }

        // 確定済み文字列の末尾には濁点/半濁点/小書きを適用しない。
        // 直前に commitActiveConversion が走っていた場合(hadPendingComposingText=true)は
        // ユーザの直近操作が「変換確定」だったので mode 切替は不適切→.ignored、
        // 完全に編集状態が無い(idle)場合は .idleEmptyContext を返して後置修飾空タップ
        // アクション(顔文字/絵文字/記号モードへの一時切替)を発火させる。
        return hadPendingComposingText ? .ignored : .idleEmptyContext
    }
}
