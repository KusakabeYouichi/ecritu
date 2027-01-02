import Foundation

/// 1 つの入力欄に対する入力の状態機械。キーを受け取り、確定する文字列・未確定の表示・候補一覧を返す
public final class InputSession {
    public enum Mode: Equatable { case japanese, latin }

    public static let candidatePageSize = 9

    /// 変えるのは handle(.switchTo…) だけ
    public private(set) var mode: Mode = .japanese

    /// 削除キーの動き(Mac 版の設定 M.1)。true なら、全体を打ったとおりのかなへ戻して末尾の 1 字を消し、
    /// 続けて押すと かな のまま 1 字ずつ消す(Apple の日本語入力と同じ)。false なら 1 字消すたびに変換し直す
    public var backspaceRevertsToKana = false

    /// 入力中の表記の上書き(無し / 打ったとおりのかな(Escape) / ひらがな / カタカナ / 打ったとおりのラテン文字(⌃;))
    private enum DisplayOverride { case none, typed, hiragana, katakana, latin }

    private struct Selection {
        /// 対象 = text の先頭 targetLength 文字
        var targetLength: Int
        var candidates: [String]
        var index: Int
    }

    private enum State {
        case empty
        case composing
        case selecting(Selection)
        /// 数字の直後に打った , を未確定に置いている(39,800 の , か、1、2 の 、 かを次のキーで決める。handleDigitComma)
        case digitComma
    }

    /// 自動確定: text がこの文字数を超えたら判定する。要る変換が求まっていなければ打鍵では待たず、
    /// 裏で求め終わった後の refresh で判定する
    private static let readingLengthLimit = 20
    /// 自動確定で未確定に残す文字数
    private static let autoCommitKeepLength = 8
    /// この文字数を超えたら、全体の 1 位と食い違っても先頭を確定する
    private static let readingHardLimit = 24
    /// 直前の文字列として持つ文字数。変換は末尾のラテン文字の語(MacBook)を文脈に使うので、よくある語が収まる長さにする。
    /// 語が先頭まで続いていてこの長さちょうどなら、語の途中で切れているかもしれない(使う側で捨てる)
    public static let precedingTextLength = 16

    /// 記号の対応
    private static let symbolMapping: [Character: String] = [
        ",": "、", ".": "。", "[": "『", "]": "』", "{": "「", "}": "」", "/": "・", "~": "\u{301C}",
    ]
    /// 直前が ASCII の数字のときは対応させない記号
    private static let symbolsKeptAfterDigit: Set<Character> = [",", ".", "/"]

    private let conversion: ConversionProviding
    private var state: State = .empty
    private var composer = RomajiComposer()
    private var displayOverride: DisplayOverride = .none
    private var precedingText = ""
    /// 1 回の handle / commitAll で確定した文字列
    private var committedInCall = ""
    /// 1 回の handle で自動確定の判定が求めた、読みとその 1 位。表示で同じ変換を取り直さないために使う
    private var knownBestInCall: (reading: String, candidate: String)?
    /// 1 回の handle / refresh で、表示か自動確定の判定に要るのにまだ求まっていなかった変換
    private var pendingLiveInCall: LiveConversionRequest?
    /// 1 回の handle で記号の一覧を開くキー(z に続けて Space)を受けたか
    private var opensSymbolPaletteInCall = false
    /// 入力中に最後に見せたライヴ変換(読み・そのときの直前の文字列・変換後・かなで止めた末尾)。入力を終えたら捨てる。
    /// 末尾を止めていたら candidate は止めた手前(base)で、heldTail がかなの末尾。止めていなければ heldTail は空
    private var lastShownLive: (reading: String, precedingText: String, candidate: String, heldTail: String)?
    /// 直前に返した表示が、続きやすい語の途中の末尾をかなで止めた表示だったか
    private var shownHeldTail = false
    /// settleLive で止めるのをやめたときの読みと直前の文字列。今の読みと直前の文字列がこれと同じ間は止めない
    /// (読みが変わった後に削除で戻ったときも)。入力を終えたら捨てる
    private var settledLive: (reading: String, precedingText: String)?

    /// 確定の直後に削除キーで学習を取り消せる時間(秒)
    private static let undoLearningWindow: TimeInterval = 15

    /// 直近の学習した確定。確定の後に入力中が残らなかったときだけ持つ
    private struct RecentLearnedCommit {
        /// 確定した語の後ろに、同じ呼び出しで一緒に確定した文字数
        var trailingCount: Int
        var deletions: Int
        var at: Date
    }

    private let now: () -> Date
    private var recentLearned: RecentLearnedCommit?
    /// 1 回の handle で学習した確定の語の末尾の位置(その呼び出しの committedInCall の文字数で数える)
    private var learnedEndInCall: Int?

    /// now は時刻の取り方(試験で差し替える)
    public init(conversion: ConversionProviding, now: @escaping () -> Date = { Date() }) {
        self.conversion = conversion
        self.now = now
    }

    public func handle(_ key: KeyInput) -> InputResult {
        committedInCall = ""
        knownBestInCall = nil
        pendingLiveInCall = nil
        opensSymbolPaletteInCall = false
        learnedEndInCall = nil
        if mode == .japanese, key == .backspace, case .empty = state {
            noteDeleteForRecentLearnedCommit()
        } else {
            recentLearned = nil
        }
        let handled: Bool
        switch mode {
        case .latin:
            handled = handleLatinMode(key)
        case .japanese:
            handled = handleJapanese(key)
        }
        if let learnedEnd = learnedEndInCall, case .empty = state {
            var trailing = committedInCall.count - learnedEnd
            // ホストへ通した文字(数字など)も、確定した語の後ろに入る
            // (Tab もホストがタブ文字を入れることがある)
            if !handled {
                switch key {
                case .character, .tab: trailing += 1
                default: break
                }
            }
            recentLearned = RecentLearnedCommit(trailingCount: max(trailing, 0), deletions: 0, at: now())
        }
        return makeResult(handled: handled)
    }

    /// 確定の直後の削除。確定した語まで消したら学習を取り消す
    private func noteDeleteForRecentLearnedCommit() {
        guard var recent = recentLearned else { return }
        guard now().timeIntervalSince(recent.at) <= Self.undoLearningWindow else {
            recentLearned = nil
            return
        }
        recent.deletions += 1
        if recent.deletions > recent.trailingCount {
            conversion.undoLastLearning()
            recentLearned = nil
        } else {
            recentLearned = recent
        }
    }

    /// 表示中の文字列を確定。学習しない。直接入力の連なりも終える
    public func commitAll() -> InputResult {
        recentLearned = nil
        learnedEndInCall = nil
        committedInCall = ""
        knownBestInCall = nil
        pendingLiveInCall = nil
        opensSymbolPaletteInCall = false
        commitAllInternal()
        return makeResult(handled: true)
    }

    /// 裏で求めていた変換(delivered)が求まった後に呼ぶ。反映するものが無ければ nil。
    /// - 読みが delivered のままなら、表示を作り直す(先送りにしていた自動確定の判定もここで行なう)
    /// - 読みが delivered に続けて伸びていたら(速く打ったとき)、自動確定の判定だけを delivered の読みで行なう。
    ///   先頭は今の読みの先頭でもあるので、確定してよい。確定しなかったら nil(今の読みの変換は別に求めている)
    /// - 入力中でない、直前の文字列が違う、読みが別物になった、のどれかなら nil
    public func refresh(delivered: LiveConversionRequest) -> InputResult? {
        guard case .composing = state, delivered.precedingText == precedingText,
              composer.text.hasPrefix(delivered.reading) else {
            return nil
        }
        committedInCall = ""
        knownBestInCall = nil
        pendingLiveInCall = nil
        opensSymbolPaletteInCall = false
        if delivered.wantsAutoCommit, displayOverride == .none {
            autoCommitIfLong(judging: delivered.reading)
        }
        if composer.text != delivered.reading, committedInCall.isEmpty {
            return nil
        }
        return makeResult(handled: true)
    }

    /// 末尾をかなで止めた表示(してく)のまま少し待ったときに呼ぶ。止めずに変換の 1 位(して区)を出した表示を返す。
    /// 直前に返した表示が止めた表示でなければ nil。この後、読みと直前の文字列がこのときと同じ間は止めない
    public func settleLive() -> InputResult? {
        guard shownHeldTail, case .composing = state, displayOverride == .none else {
            return nil
        }
        // 直前の呼び出しが自動確定の判定を先送りにした要求を残していたら、同じ読みの間は保つ(判定の印を落とさない)
        let previousPending = pendingLiveInCall
        committedInCall = ""
        knownBestInCall = nil
        pendingLiveInCall = nil
        opensSymbolPaletteInCall = false
        if let previousPending, previousPending.wantsAutoCommit,
           previousPending.reading == composer.text, previousPending.precedingText == precedingText {
            pendingLiveInCall = previousPending
        }
        settledLive = (composer.text, precedingText)
        return makeResult(handled: true)
    }

    /// request の変換を求めておく(求め終わるまで待つ)。裏のスレッドから呼ぶ。
    /// 自動確定の判定を先送りにした要求なら、判定に要る変換(先頭と残り)も一緒に求める。
    /// 末尾をかなで止める形で、止めた手前の読みの変換が要るなら、それも求める(読みの変換の後)
    public static func prewarm(_ request: LiveConversionRequest, conversion: ConversionProviding) {
        let text = request.reading
        let best = filtered(conversion.candidates(reading: text, precedingText: request.precedingText), reading: text)[0]
        for readingBefore in LiveTailHold.readingsNeedingBase(reading: text, best: best) {
            _ = conversion.candidates(reading: readingBefore, precedingText: request.precedingText)
        }
        guard request.wantsAutoCommit, text.count > readingLengthLimit else { return }
        let headLength = text.count - autoCommitKeepLength
        let headReading = String(text.prefix(headLength))
        let head = filtered(
            conversion.candidates(reading: headReading, precedingText: request.precedingText), reading: headReading
        )[0]
        let rest = String(text.dropFirst(headLength))
        _ = conversion.candidates(reading: rest, precedingText: String(head.suffix(precedingTextLength)))
    }

    /// カーソルが動いた可能性があるとき。直前の文字列と連なりを捨てる。未確定には触れない
    /// restoring: 入力欄から読み直したカーソルの手前の文字列(読めないときは nil で空にする)。
    /// Mac は入力ソースを切り替えるたびに入力メソッドを止めて起こすので、捨てたままだと Mac と打って切り替えた直後の
    /// ばんでは が Mac を文脈にできなかった(ユーザ報告)
    public func contextLost(restoring documentText: String? = nil) {
        // 読めてカーソルの手前が空なら文の頭なので、行の先頭(改行の後)として扱う(『-』を - のまま通す)
        precedingText = documentText.map { $0.isEmpty ? "\n" : String($0.suffix(Self.precedingTextLength)) } ?? ""
        recentLearned = nil
    }

    /// 未確定が無いときのキーの前に、入力欄から読んだカーソルの手前の文字列で直前の文字列を置き換える(クリックで動いた後も合うように)。
    /// 学習の取り消しなどの状態には触れない。手前が空なら行の先頭
    public func refreshPrecedingText(_ documentText: String) {
        guard case .empty = state else { return }
        precedingText = documentText.isEmpty ? "\n" : String(documentText.suffix(Self.precedingTextLength))
    }

    // MARK: - モードと状態ごとのキー

    /// ラテン文字の入力のときもキーは素通しするが、打った字は直前の文字列として覚える(日本語に戻した直後の『-』の判断に使う)。
    /// 削除・Enter・矢印などでカーソルの前が分からなくなったら捨てる
    private func handleLatinMode(_ key: KeyInput) -> Bool {
        switch key {
        case .switchToJapanese:
            mode = .japanese
            return true
        case .character(let character):
            appendPreceding(String(character))
        case .space:
            appendPreceding(" ")
        case .switchToLatin, .shiftTap:
            break
        // 入力欄へ渡り改行になるので行の先頭として覚える(空の状態の Enter と同じ)
        case .enter:
            precedingText = "\n"
        default:
            precedingText = ""
        }
        return false
    }

    private func handleJapanese(_ key: KeyInput) -> Bool {
        switch state {
        case .empty:
            return handleEmpty(key)
        case .composing:
            return handleComposing(key)
        case .selecting(let selection):
            return handleSelecting(key, selection)
        case .digitComma:
            return handleDigitComma(key)
        }
    }

    /// 数字の直後の , を未確定に置いた後のキー(ユーザ指定 2026-12-12)。
    /// - もう一度 , → 、(1、2 と打ちたいとき)
    /// - 数字 → , のまま確定して数字を続ける(39,800)
    /// - そのほかの字(かな・ラテン文字・記号)→ 、 を確定してその字を続ける(1,そして → 1、そして)
    /// - Enter・Space・Tab・矢印など → 見えている , のまま確定(Space と Tab・矢印はそのまま通す)
    /// - 削除 → , を消す
    private func handleDigitComma(_ key: KeyInput) -> Bool {
        func settle(_ text: String) {
            state = .empty
            commit(text)
        }
        switch key {
        case .character(let character):
            if character == "," {
                settle("、")
                return true
            }
            if character.isASCII, character.isNumber {
                settle(",")
                return handleEmpty(key)
            }
            settle("、")
            return handleEmpty(key)
        case .backspace:
            state = .empty
            return true
        case .enter:
            settle(",")
            return true
        case .space, .tab, .left, .right, .up, .down:
            settle(",")
            return handleEmpty(key)
        case .escape, .toHiragana, .toKatakana, .toLatin, .switchToJapanese, .shiftTap:
            return true
        case .switchToLatin:
            settle(",")
            mode = .latin
            return true
        }
    }

    /// symbolsPassAfterDigit: 数字の直後の `,` `.` `/` を通す例外を当てるか(空の状態で受けたキーだけ当てる)
    private func handleEmpty(_ key: KeyInput, symbolsPassAfterDigit: Bool = true) -> Bool {
        switch key {
        case .character(let character):
            // 大文字(Shift)で始めた字も未確定に入れる。ローマ字として読めればカタカナ、読めなければラテン文字(RomajiComposer の連なり)
            if character.isLatinLetter {
                composer.input(character)
                state = .composing
                commitEmittedSymbolIfAny()
                return true
            }
            // 『-』は入力中と同じく ー で入力を始める。直前が数字・ラテン文字・記号・空白・行の先頭なら - のまま通す(dashPassesThrough)
            if character == "-", !dashPassesThrough {
                composer.input(character)
                state = .composing
                return true
            }
            // 数字の直後の , は未確定に置き、次のキーで , か 、 かを決める(handleDigitComma)
            if character == ",", symbolsPassAfterDigit, let last = precedingText.last, last.isASCII, last.isNumber {
                state = .digitComma
                return true
            }
            if let mapped = mappedSymbol(for: character, passAfterDigit: symbolsPassAfterDigit) {
                commit(mapped)
                return true
            }
            appendPreceding(String(character))
            return false
        case .space:
            appendPreceding(" ")
            return false
        // 空の状態の Enter は入力欄へ渡り改行になる(送信される入力欄でも、送った後は空)ので、行の先頭として覚える
        case .enter:
            precedingText = "\n"
            return false
        case .backspace, .tab, .left, .right, .up, .down, .escape:
            precedingText = ""
            return false
        case .toHiragana, .toKatakana, .toLatin, .shiftTap:
            return false
        // 切り替えではカーソルが動かないので、直前の文字列は残す
        case .switchToLatin:
            mode = .latin
            return true
        case .switchToJapanese:
            return true
        }
    }

    /// 『-』を - のまま通すか。直前が数字・ラテン文字・記号・空白・改行(行の先頭)のとき(03-1234、COVID-19、café-crème、(-1)、1 - 2。
    /// ユーザ指定 2026-12-01・2026-12-21)。日本語の記号(、。「」・ー など)とかなと漢字の後は ー。
    /// 直前が分からないとき(読めない入力欄・削除や矢印の後)は ー
    private var dashPassesThrough: Bool {
        guard let last = precedingText.last else { return false }
        if last.isWhitespace || last.isNumber {
            return true
        }
        guard let scalar = last.unicodeScalars.first else { return false }
        if last.isLetter {
            // ラテン文字(ASCII・ラテン1補助・拡張A/B・拡張追加)
            return scalar.value < 0x0250 || (0x1E00...0x1EFF).contains(scalar.value)
        }
        // CJK の記号と句読点(U+3000〜U+303F)、かなの範囲の記号(・ ー)は除く
        if (0x3000...0x30FF).contains(scalar.value) {
            return false
        }
        return last.isPunctuation || last.isSymbol
    }

    /// 入力中にこの字を打つと、確定せずに未確定へ足すか(ラテン文字、長音の -、n の後の '、記号の綴りの続き)
    private static func continuesComposition(_ character: Character, composer: RomajiComposer) -> Bool {
        character.isLatinLetter || character == "-"
            || (character == "'" && composer.pending == "n")
            || composer.continuesSymbolSpelling(with: character)
    }

    private func handleComposing(_ key: KeyInput) -> Bool {
        switch key {
        case .character(let character):
            // ⌃; で打ったとおりのラテン文字にしているときは、それを確定してから、空の状態としてキーを扱う
            // (ラテン文字は未確定に残さない)
            if displayOverride == .latin {
                commitDisplayed()
                return handleEmpty(key, symbolsPassAfterDigit: false)
            }
            // 削除で短くしたラテン文字の語の続き: 残りの字と合わせて、初めから打ったときと同じに組み立て直す
            var reparsed = composer
            reparsed.reparseRunAfterDelete()
            if Self.continuesComposition(character, composer: reparsed) {
                composer = reparsed
            }
            // ラテン文字として見せている連なりの後に新しい連なりを始めるときは、先にそこまでを確定する(MacBook の Mac。
            // ラテン文字を未確定の途中に残さない)
            if composer.startsNewRun(with: character), composer.runWouldBeLatin(after: character) {
                commitDisplayed()
                return handleEmpty(key, symbolsPassAfterDigit: false)
            }
            // 大文字を 2 字以上続けたラテン文字の語(OK、PDF)の後の小文字が、かなになったところで語を確定して、
            // 小文字の側をひらがなの入力として続ける(OKdesita → OKでした、PDFsiryou → PDF資料。PDFs は s がかなにならないので PDFs のまま。
            // ユーザ指定 2026-12-21)
            if displayOverride == .none, composer.runWouldBeLatin(after: character),
               let split = composer.latinHeadSplit(adding: character) {
                settleRunForCommit()
                commit(composer.textBeforeRun + split.head)
                resetComposition()
                for typed in split.tail {
                    composer.input(typed)
                }
                state = .composing
                if !commitEmittedSymbolIfAny() {
                    autoCommitIfLong()
                }
                return true
            }
            // 大文字(Shift)で打った字は連なりとして未確定に足す。ローマ字として読めればカタカナ(ここでは+KIMONO → ここではキモノ)、
            // 読めなければ打ったとおりのラテン文字(ここでは+Apple → ここではApple。ユーザ指定 2026-12-07)
            if Self.continuesComposition(character, composer: composer) {
                // ⌃K・⌃J で変えた表記のまま続けて打ったら、その表記を未確定に残す(kimono ⌃K ga で キモノが。
                // カタカナの部分は変換でもカタカナのまま 1 語。ユーザ報告 2026-12-07)。Escape の打ったとおりは元々その表記
                switch displayOverride {
                case .katakana: composer.transformText(katakana(from:))
                case .hiragana: composer.transformText(hiragana(from:))
                case .none, .typed, .latin: break
                }
                displayOverride = .none
                composer.input(character)
                if !commitEmittedSymbolIfAny() {
                    commitTextBeforeLatinRun()
                    autoCommitIfLong()
                }
                return true
            }
            // 数字・記号: 表示中の文字列を確定してから、空の状態としてキーを扱う(対応のある記号は常に対応先)
            composer.flush()
            commitDisplayed()
            return handleEmpty(key, symbolsPassAfterDigit: false)
        case .backspace:
            if backspaceRevertsToKana {
                deleteLastKanaShowingKana()
                return true
            }
            if displayOverride != .none {
                displayOverride = .none
            } else {
                composer.deleteBackward()
                if composer.isEmpty {
                    state = .empty
                }
            }
            return true
        case .enter:
            composer.flush()
            commitDisplayed()
            return true
        case .tab:
            composer.flush()
            commitDisplayed()
            precedingText = ""
            return false
        case .space:
            // z に続けて Space: 選択へ入らず、打ちかけの z を捨てて記号の一覧を開く。読みが残っていれば入力中のまま
            if composer.pending == "z" {
                composer.discardPending()
                if composer.isEmpty {
                    resetComposition()
                }
                opensSymbolPaletteInCall = true
                return true
            }
            // ラテン文字の連なり(打ちかけが残っていてラテン文字になるものも)は、確定して空白を入れる
            var settled = composer
            settled.flush()
            settled.resolveRunPendingAsLatin()
            if settled.runIsLatin, displayOverride == .none || displayOverride == .typed {
                commitDisplayed()
                appendPreceding(" ")
                return false
            }
            startSelection(shrinkByOne: false)
            return true
        case .left(shift: true):
            startSelection(shrinkByOne: true)
            return true
        case .left, .right, .up, .down, .switchToJapanese:
            return true
        case .shiftTap:
            // ラテン文字の連なり(Chardonnay)を、空白を入れずに確定して、ローマ字のかなに戻す(Chardonnay ⇧ desu → Chardonnayです)。
            // かなやカタカナの入力中は何もしない(ユーザ指定 2026-12-21)
            var settled = composer
            settled.flush()
            settled.resolveRunPendingAsLatin()
            if settled.runIsLatin, displayOverride == .none || displayOverride == .typed {
                commitDisplayed()
            }
            return true
        case .escape:
            if displayOverride == .none {
                displayOverride = .typed
            }
            return true
        case .toHiragana, .toKatakana:
            composer.reparseRunAfterDelete()
            // 末尾の n を確定した後の text が空(pending だけ)なら上書きへ入らない
            composer.flush()
            if !composer.text.isEmpty {
                displayOverride = key == .toHiragana ? .hiragana : .katakana
            }
            return true
        case .toLatin:
            // 打ったとおりのラテン文字(Apple の日本語入力の ⌃; と同じ。打ちかけの子音も含める)
            if !composer.isEmpty {
                displayOverride = .latin
            }
            return true
        case .switchToLatin:
            commitAllInternal(keepsPrecedingText: true)
            mode = .latin
            return true
        }
    }

    /// backspaceRevertsToKana のときの削除。末尾の 1 字を消し、残りは変換せずに打ったとおりのかなで見せる
    /// (次の字を打つとライヴ変換に戻る)。ひらがなの表示(⌃J)はひらがなのまま
    private func deleteLastKanaShowingKana() {
        composer.deleteBackward()
        if composer.isEmpty {
            state = .empty
            displayOverride = .none
        } else if composer.runIsLatin, composer.textBeforeRun.isEmpty {
            // ラテン文字の連なりは、いつも打ったとおりに見せている
            displayOverride = .none
        } else if displayOverride != .hiragana {
            displayOverride = .typed
        }
    }

    private func handleSelecting(_ key: KeyInput, _ selection: Selection) -> Bool {
        var selection = selection
        switch key {
        case .space, .down:
            selection.index = (selection.index + 1) % selection.candidates.count
            state = .selecting(selection)
            return true
        case .up:
            selection.index = (selection.index + selection.candidates.count - 1) % selection.candidates.count
            state = .selecting(selection)
            return true
        case .left(shift: true):
            resizeTarget(selection, by: -1)
            return true
        case .right(shift: true):
            resizeTarget(selection, by: 1)
            return true
        case .left, .right:
            return true
        case .enter:
            commitSelection(selection)
            return true
        case .backspace, .escape:
            state = .composing
            displayOverride = .none
            if key == .backspace, backspaceRevertsToKana {
                deleteLastKanaShowingKana()
            }
            return true
        case .toHiragana, .toKatakana, .toLatin:
            state = .composing
            return handleComposing(key)
        case .character(let character):
            if let digit = character.wholeNumberValue, character.isASCII {
                // 1〜9: 選択位置のページでその番号の候補。0 と、候補の無い番号は何もしない
                let page = selection.index / Self.candidatePageSize
                let index = page * Self.candidatePageSize + digit - 1
                if digit >= 1, index < selection.candidates.count {
                    selection.index = index
                    commitSelection(selection)
                }
                return true
            }
            // 確定の後は入力中か空。どちらでも対応のある記号は常に対応先
            commitSelection(selection)
            if case .composing = state {
                return handleComposing(key)
            }
            return handleEmpty(key, symbolsPassAfterDigit: false)
        case .tab:
            let displayed = displayedText()
            learn(selection)
            commit(displayed)
            resetComposition()
            precedingText = ""
            return false
        case .switchToLatin:
            commitAllInternal(keepsPrecedingText: true)
            mode = .latin
            return true
        case .switchToJapanese, .shiftTap:
            // 何もしない(handled=true)
            return true
        }
    }

    // MARK: - 選択

    /// 入力中から選択中へ。shrinkByOne なら対象を text 全体 − 1 文字(1 文字なら全体)にする
    private func startSelection(shrinkByOne: Bool) {
        composer.flush()
        guard composer.isConvertible else { return }
        displayOverride = .none
        let length = composer.text.count
        let targetLength = shrinkByOne ? max(length - 1, 1) : length
        let candidates = fetchCandidates(reading: String(composer.text.prefix(targetLength)), precedingText: precedingText)
        // 1 位はもう見えているので 2 番めから。末尾をかなで止めた表示だったときは、1 位を見ていないので 1 番めから
        let index = !shrinkByOne && !shownHeldTail && candidates.count >= 2 ? 1 : 0
        state = .selecting(Selection(targetLength: targetLength, candidates: candidates, index: index))
    }

    private func resizeTarget(_ selection: Selection, by delta: Int) {
        let targetLength = min(max(selection.targetLength + delta, 1), composer.text.count)
        let candidates = fetchCandidates(reading: String(composer.text.prefix(targetLength)), precedingText: precedingText)
        state = .selecting(Selection(targetLength: targetLength, candidates: candidates, index: 0))
    }

    /// 対象の選択候補を確定して学習する。残りの text か pending があれば入力中として続ける
    private func commitSelection(_ selection: Selection) {
        learn(selection)
        commit(selection.candidates[selection.index])
        composer.removePrefix(selection.targetLength)
        displayOverride = .none
        state = composer.isEmpty ? .empty : .composing
    }

    private func learn(_ selection: Selection) {
        let reading = String(composer.text.prefix(selection.targetLength))
        let candidate = selection.candidates[selection.index]
        conversion.learn(reading: reading, candidate: candidate, chosen: isChosen(candidate, over: selection.candidates.first))
        if reading != candidate {
            learnedEndInCall = committedInCall.count + candidate.count
        }
    }

    /// 先頭と違う語を自分で選んだか。数字の後ろで選んだ助数詞(3+階)は、数字なしの読み(かい)で選んだことにしない(iPhone 版 4259 と同じ)。
    /// 直前の文字列を見るので、確定の前に呼ぶ
    private func isChosen(_ word: String, over top: String?) -> Bool {
        let followsDigit = precedingText.last.map { $0.isASCII && $0.isNumber } ?? false
        return word != top && !followsDigit
    }

    /// 入力中の表示を確定するときの学習の中身(読みと語)。F7 でカタカナにした表示だけを学習する。確定できない子音の残りは含めない。
    /// ライヴ変換の表示(エンジンの 1 位)をそのまま確定したときは学習しない。並びは変わらず、気づかなかった誤変換(の→乃 など)や
    /// 文まるごと・区切りの残りの 1 字の読みを溜めて、連文節を乗っ取るだけだから(ユーザ指定 2026-12-01)。ひらがなの表示も学習しない。
    /// 学習は変換の覚え書きを捨てるので、learn は確定した後に行なう
    private func displayedLearning() -> (reading: String, word: String)? {
        guard displayOverride == .katakana else { return nil }
        let reading = composer.text
        guard !reading.isEmpty else { return nil }
        let word = katakana(from: reading)
        return word == reading ? nil : (reading, word)
    }

    // MARK: - 確定

    /// keepsPrecedingText: 確定した文字列を直前の文字列に残すか(カーソルが動かない切り替えのとき。クリックなどでは捨てる)
    private func commitAllInternal(keepsPrecedingText: Bool = false) {
        defer {
            if !keepsPrecedingText {
                precedingText = ""
            }
        }
        switch state {
        case .composing, .selecting:
            composer.flush()
            settleRunForCommit()
            commit(displayedText())
            resetComposition()
        case .digitComma:
            state = .empty
            commit(",")
        case .empty:
            break
        }
    }

    /// 入力中の表示中の文字列(に suffix を続けたもの)を確定して空に戻し、カタカナの表示なら確定した後で学習する。
    /// 確定する文字列と学習の中身は、学習(変換の覚え書きを捨てる)より先に取る
    private func commitDisplayed(appending suffix: String = "") {
        settleRunForCommit()
        let learning = displayedLearning()
        let isChosenKatakana = learning.map {
            isChosen($0.word, over: conversion.cachedCandidates(reading: $0.reading, precedingText: precedingText)?.first)
        } ?? false
        let text = displayedText()
        let learnedEnd = learning.map { committedInCall.count + $0.word.count }
        commit(text + suffix)
        resetComposition()
        if let learning {
            conversion.learn(reading: learning.reading, candidate: learning.word, chosen: isChosenKatakana)
            learnedEndInCall = learnedEnd
        }
    }

    /// 記号の綴り(zh など)が完成していたら、表示中の文字列に続けてその記号を確定する(対応のある記号と同じ扱い。表示中の文字列はカタカナの表示のときだけ学習する)
    @discardableResult
    private func commitEmittedSymbolIfAny() -> Bool {
        guard let symbol = composer.takeEmittedSymbol() else { return false }
        commitDisplayed(appending: symbol)
        return true
    }

    private func resetComposition() {
        composer = RomajiComposer()
        displayOverride = .none
        state = .empty
        lastShownLive = nil
        settledLive = nil
    }

    /// 入力中に見せたライヴ変換を覚える(次の打鍵で変換がまだ求まっていないときの表示に使う)
    private func rememberShownLive(_ candidate: String, heldTail: String = "") {
        lastShownLive = (composer.text, precedingText, candidate, heldTail)
    }

    private func commit(_ text: String) {
        committedInCall += text
        appendPreceding(text)
    }

    private func appendPreceding(_ text: String) {
        precedingText = String((precedingText + text).suffix(Self.precedingTextLength))
    }

    /// 読みの長さの上限による自動確定(学習しない)
    ///
    /// judging は判定に使う読み。nil なら今の読み。裏の変換が届いたとき(refresh)は、求めた時点の読みを渡す。
    /// それは今の読みの先頭なので、その先頭を確定してよい
    private func autoCommitIfLong(judging judged: String? = nil) {
        guard composer.isConvertible else { return }
        let text = judged ?? composer.text
        let length = text.count
        guard length > Self.readingLengthLimit else { return }
        let headLength = length - Self.autoCommitKeepLength
        let rest = String(text.dropFirst(headLength))
        // 判定に要る 3 つの変換のどれかがまだ求まっていなければ、打鍵を待たせずに先送りにする(refresh で判定し直す)
        guard let whole = cachedBest(reading: text, precedingText: precedingText),
              let head = cachedBest(reading: String(text.prefix(headLength)), precedingText: precedingText),
              let tail = cachedBest(reading: rest, precedingText: String(head.suffix(Self.precedingTextLength)))
        else {
            if text == composer.text {
                pendingLiveInCall = LiveConversionRequest(
                    reading: text, precedingText: precedingText, wantsAutoCommit: true
                )
            }
            return
        }
        // 先頭の 1 位 P と残りの 1 位 Q をつないだものが全体の 1 位 T と一致したら P を確定する。
        // 一致しなくても、今の読みが上限を超えていれば P を確定する。確定の後の表示は、残りが Q の読みのままなら Q を使う
        if whole == head + tail || composer.text.count > Self.readingHardLimit {
            commit(head)
            composer.removePrefix(headLength)
            if composer.text == rest {
                knownBestInCall = (rest, tail)
            }
            // 確定で読みと直前の文字列が変わった。残りの変換 Q を「見せていた変換」にしておく
            // (読みがその後に伸びていたら、Q に続けて伸びた分をかなで見せる)
            lastShownLive = (rest, precedingText, tail, "")
        } else if text == composer.text {
            knownBestInCall = (text, whole)
        }
    }

    // MARK: - 表示

    /// deferrable = true は打鍵の結果として返す表示: ライヴ変換がまだ求まっていなければ、待たずにかなを出して
    /// pendingLiveInCall に要る変換を残す。false は確定に使う表示: 求め終わるまで待つ
    private func currentMarked(deferrable: Bool = false) -> MarkedText? {
        var segments: [MarkedText.Segment] = []
        func add(_ text: String, _ style: MarkedText.Style) {
            if !text.isEmpty {
                segments.append(MarkedText.Segment(text: text, style: style))
            }
        }
        // 打鍵・refresh の表示では、続きやすい語の途中の末尾(してく の く)をかなで止める。
        // 確定に使う表示(deferrable = false)と、読みと直前の文字列が settleLive のときと同じ間は止めない
        let settled = settledLive.map { $0.reading == composer.text && $0.precedingText == precedingText } ?? false
        func addLive(_ best: String) {
            if deferrable, !settled,
               let held = LiveTailHold.split(reading: composer.text, best: best, baseBest: { [precedingText] in
                   cachedBest(reading: $0, precedingText: precedingText)
               }) {
                add(held.base, .converted)
                add(held.tail, .raw)
                rememberShownLive(held.base, heldTail: held.tail)
                shownHeldTail = true
            } else {
                add(best, .converted)
                rememberShownLive(best)
            }
        }
        switch state {
        case .empty:
            return nil
        case .digitComma:
            add(",", .raw)
            return MarkedText(segments: segments)
        case .composing:
            // ラテン文字の連なり(その前は確定済み)は、打ったとおりに見せる。Escape でも同じ
            if composer.runIsLatin, composer.textBeforeRun.isEmpty, displayOverride == .none || displayOverride == .typed {
                add(composer.typedText, .raw)
                return MarkedText(segments: segments)
            }
            switch displayOverride {
            case .none:
                if let known = knownBestInCall, known.reading == composer.text {
                    addLive(known.candidate)
                } else if composer.isConvertible {
                    if !deferrable {
                        add(bestCandidate(reading: composer.text, precedingText: precedingText), .converted)
                    } else if let best = cachedBest(reading: composer.text, precedingText: precedingText) {
                        addLive(best)
                    } else {
                        // まだ求まっていない。直前に見せていた変換が今の読みの先頭に当たるなら、それを残して
                        // 打ち足した分だけをかなで続ける(全体をかなへ戻すと、打つたびに全体がちらつく)。
                        // 末尾をかなで止めていたら、止めた末尾もかなのまま続ける(して区 に戻さない)
                        if let shown = lastShownLive, shown.precedingText == precedingText,
                           composer.text.hasPrefix(shown.reading) {
                            add(shown.candidate, .converted)
                            add(shown.heldTail + String(composer.text.dropFirst(shown.reading.count)), .raw)
                            // 止めた末尾をかなで続けている表示も、止めた表示として扱う(settleLive の後で読みが同じ間は除く。
                            // 変換がまだなので settleLive でも同じ表示になり、待つたびに繰り返すだけになる)
                            if !shown.heldTail.isEmpty, !settled {
                                shownHeldTail = true
                            }
                        } else {
                            add(composer.text, .raw)
                        }
                        // 自動確定の判定を先送りにした要求が同じ読みで残っていれば、それを保つ(判定の印を落とさない)
                        if pendingLiveInCall?.reading != composer.text {
                            pendingLiveInCall = LiveConversionRequest(
                                reading: composer.text, precedingText: precedingText, wantsAutoCommit: false
                            )
                        }
                    }
                } else {
                    add(composer.text, .raw)
                }
            case .typed:
                add(composer.text, .raw)
            case .hiragana:
                add(hiragana(from: composer.text), .raw)
            case .katakana:
                add(katakana(from: composer.text), .raw)
            case .latin:
                // 打ちかけの子音まで含む
                add(composer.typedText, .raw)
                return MarkedText(segments: segments)
            }
        case .selecting(let selection):
            let target = selection.candidates[selection.index]
            add(target, .target)
            let rest = String(composer.text.dropFirst(selection.targetLength))
            // 選択中へ入れるのは text が変換できるときだけなので、残りも変換できる
            if !rest.isEmpty {
                let precedingForRest = String(target.suffix(Self.precedingTextLength))
                add(bestCandidate(reading: rest, precedingText: precedingForRest), .converted)
            }
        }
        add(composer.displayedPending, .raw)
        return segments.isEmpty ? nil : MarkedText(segments: segments)
    }

    private func displayedText() -> String {
        currentMarked()?.segments.map(\.text).joined() ?? ""
    }

    private func currentCandidates() -> CandidateList? {
        guard case .selecting(let selection) = state else { return nil }
        return CandidateList(items: selection.candidates, selectedIndex: selection.index)
    }

    private func makeResult(handled: Bool) -> InputResult {
        #if DEBUG
        if Self.containsForbiddenCharacter(committedInCall) {
            assertionFailure("確定した文字列に U+FF00...U+FFFD の文字が残っている")
        }
        #endif
        // 入力を終えたら(削除で空にした・候補で全部確定した、も含む)止めるのをやめた印を捨てる
        switch state {
        case .composing, .selecting: break
        case .empty, .digitComma: settledLive = nil
        }
        shownHeldTail = false
        let marked = currentMarked(deferrable: true)
        // 要る変換が残るのは入力中だけ(確定や選択へ移った後は要らない)
        var pending: LiveConversionRequest?
        if case .composing = state {
            pending = pendingLiveInCall
        }
        return InputResult(
            handled: handled, committed: committedInCall, marked: marked, candidates: currentCandidates(),
            pendingConversion: pending, opensSymbolPalette: opensSymbolPaletteInCall, holdsLiveTail: shownHeldTail
        )
    }

    // MARK: - 変換

    /// 空の文字列と、U+FF00...U+FFFD の文字を含む候補を落とす。空になったら読みそのものを唯一の候補にする
    private static func filtered(_ candidates: [String], reading: String) -> [String] {
        let kept = candidates.filter { !$0.isEmpty && !containsForbiddenCharacter($0) }
        return kept.isEmpty ? [reading] : kept
    }

    private func fetchCandidates(reading: String, precedingText: String) -> [String] {
        Self.filtered(conversion.candidates(reading: reading, precedingText: precedingText), reading: reading)
    }

    /// 確定の前: 末尾の n を ん にし、連なりに残った打ちかけを打ったとおりのラテン文字にして(IIJ の J)、
    /// ラテン文字の連なりより前を確定しておく
    private func settleRunForCommit() {
        composer.flush()
        composer.resolveRunPendingAsLatin()
        commitTextBeforeLatinRun()
    }

    /// 連なりがラテン文字になったら、その前の text を確定する(ライヴ変換の 1 位か、上書きしている表記で)。
    /// ラテン文字は変換の読みに入れないので、未確定には連なりだけを残す
    private func commitTextBeforeLatinRun() {
        guard composer.runIsLatin else { return }
        let before = composer.textBeforeRun
        guard !before.isEmpty else { return }
        let shown: String
        switch displayOverride {
        case .none:
            let convertible = !before.contains { $0.isASCII || $0.isAccentedLatinLetter }
            shown = convertible ? bestCandidate(reading: before, precedingText: precedingText) : before
        case .typed, .latin: shown = before
        case .hiragana: shown = hiragana(from: before)
        case .katakana: shown = katakana(from: before)
        }
        commit(shown)
        composer.removePrefix(before.count)
        lastShownLive = nil
    }

    private func bestCandidate(reading: String, precedingText: String) -> String {
        fetchCandidates(reading: reading, precedingText: precedingText)[0]
    }

    /// 待たずに答えられるときだけ 1 位を返す
    private func cachedBest(reading: String, precedingText: String) -> String? {
        conversion.cachedCandidates(reading: reading, precedingText: precedingText)
            .map { Self.filtered($0, reading: reading)[0] }
    }

    private func mappedSymbol(for character: Character, passAfterDigit: Bool) -> String? {
        if passAfterDigit, Self.symbolsKeptAfterDigit.contains(character),
           let last = precedingText.last, last.isASCII, last.isNumber {
            return nil
        }
        return Self.symbolMapping[character]
    }

    private static func containsForbiddenCharacter(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xFF00...0xFFFD).contains($0.value) }
    }
}
