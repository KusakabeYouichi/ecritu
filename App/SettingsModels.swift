import SwiftUI
import CoreFoundation
import UIKit

// 最後に当てた初期設定(3432)。値が無い端末(この印より前から使っている人)は現代的初期設定とみなす(ユーザ指定)。
// 保存する値はフランス語(ユーザ指定 3433)。é の NFC/NFD の違いは Swift の文字列比較が同じものとして扱う
enum SettingsBasePreset: String, CaseIterable {
    case strategic = "stratégique"
    case conservative = "conservateur"
    case contemporary = "contemporain"

    static let fallback: SettingsBasePreset = .contemporary

    var menuAction: LogoMenuAction {
        switch self {
        case .strategic: return .strategicDefaults
        case .conservative: return .conservativeDefaults
        case .contemporary: return .contemporaryDefaults
        }
    }

    var title: String { menuAction.title }

    // 初期設定ごとの色。題字のアイコンのメニューの基準の初期設定のアイコンと、そこから変えた項目の ●(設定画面の見出しと題字の
    // メニュー)に使う(3740、ユーザ指定: どの初期設定からの差分かが分かるように、色はそれぞれの初期設定のキーボードの背景色に合わせる)。
    // 戦略的初期設定(背景 bleu)は以前からの青。現代的初期設定(背景 sakura、色相 338°)は同じ色相の桜色寄りのピンク(紫にも
    // オレンジにも寄らない 338°、彩度は青より控えめ)。保守的初期設定(背景 chartreuse、色相 81°)は黄緑寄りの緑(色相 90°。黄色に
    // 寄せすぎると白地で見えにくい)。明るさは青に揃える
    var markColor: Color {
        switch self {
        case .strategic: return .blue
        case .contemporary: return Color(red: 230.0 / 255.0, green: 105.0 / 255.0, blue: 150.0 / 255.0)
        case .conservative: return Color(red: 110.0 / 255.0, green: 170.0 / 255.0, blue: 50.0 / 255.0)
        }
    }
}

enum SettingsKeys {
    // App Group ID は App/Info.plist の EcrituAppGroupIdentifier(= $(ECRITU_APP_GROUP_IDENTIFIER)、拡張と同じ設定値)から読む。
    // 以前は INFOPLIST_KEY_ で指定していたが Xcode は独自キーを生成物に入れず、たまたま同じ規則のこの代替で一致していた
    // (提出前監査 第3回)。代替は保険として残す
    private static func fallbackAppGroupID() -> String {
        guard let bundleID = Bundle.main.bundleIdentifier,
            !bundleID.isEmpty else {
            return "group.com.kusakabe.ecritu"
        }

        return "group.\(bundleID)"
    }

    static let appGroupID: String = {
        guard
            let value = Bundle.main.object(forInfoDictionaryKey: "EcrituAppGroupIdentifier") as? String,
            !value.isEmpty
        else {
            return fallbackAppGroupID()
        }
        return value
    }()
    static let directionProfile = "flickDirectionProfile"
    static let kanaLayoutMode = "kanaLayoutMode"
    static let kanaModifierPlacement = "kanaModifierPlacement"
    static let latinLayoutMode = "latinLayoutMode"
    static let numberLayoutMode = "numberLayoutMode"
    static let formattedNumberKeypadLayout = "formattedNumberKeypadLayout"
    static let dateFormatStyle = "dateFormatStyle"
    // キーボードがフルアクセスありで表示された最後の時刻(3466。キーボードが書く)
    static let keyboardFullAccessConfirmedAt = "keyboardFullAccessConfirmedAt"
    static let numberThousandsSeparator = "numberThousandsSeparator"
    static let numberDecimalSeparator = "numberDecimalSeparator"
    static let numberGroupFourDigits = "numberGroupFourDigits"
    static let numberUnitProductSeparator = "numberUnitProductSeparator"
    static let numberLitreSymbol = "numberLitreSymbol"
    static let degreeSymbol = "degreeSymbol"
    // F.3 guillemets。キーボード側 QuotationStyle.sharedDefaultsKey と同じ名前(3975)。raw value のカンマ区切り
    static let quotationStyles = "quotationStyles"
    // 有効化手順カードを利用者が手動で末尾へ下げた印(アプリローカル)
    static let setupStepsDismissed = "setupStepsDismissed"
    static let calendarWeekStart = "calendarWeekStart"
    static let calendarWeekdayLanguage = "calendarWeekdayLanguage"
    static let calendarSundayColor = "calendarSundayColor"
    static let calendarFridayColor = "calendarFridayColor"
    static let calendarSaturdayColor = "calendarSaturdayColor"
    static let basicSymbolOrder = "basicSymbolOrder"
    static let accentPalette = "accentPalette"
    static let keyboardBackgroundTheme = "keyboardBackgroundTheme"
    static let kanaFlickGuideDisplayMode = "flickGuideDisplayModeKana"
    static let latinFlickGuideDisplayMode = "flickGuideDisplayModeLatin"
    static let numberFlickGuideDisplayMode = "flickGuideDisplayModeNumber"
    static let modifierFlickGuideDisplayMode = "flickGuideDisplayModeModifier"
    static let keyRepeatInitialDelay = "keyRepeatInitialDelay"
    static let keyRepeatInterval = "keyRepeatInterval"
    static let idleCommitEnabled = "idleCommitEnabled"
    static let idleCommitInterval = "idleCommitInterval"
    // 未確定の方式(3209): écritu(下線) / mountain view(本文に確定文字) / tokushima(キーボード内)
    static let composingTextStyle = "composingTextStyle"
    // 候補の文字(V.3。CandidateFontStyleOption の rawValue。3644)。拡張側の SharedDefaultsKeys と同じ文字列
    static let candidateFontStyle = "candidateFontStyle"
    // T.4 モード切り替えキーの割り当て(3618 で上 3 段の右フリックと最下段の右フリックを追加)。
    // 値は KanaModeSwitcherActionOption.rawValue。拡張側の SharedDefaultsKeys と同じ文字列
    static let leftModeSwitchNumberKeyRightFlickAction = "leftModeSwitchNumberKeyRightFlickAction"
    static let leftModeSwitchLatinKeyRightFlickAction = "leftModeSwitchLatinKeyRightFlickAction"
    static let leftModeSwitchKanaKeyRightFlickAction = "leftModeSwitchKanaKeyRightFlickAction"
    static let kanaModeSwitcherTapAction = "kanaModeSwitcherTapAction"
    static let kanaModeSwitcherRightFlickAction = "kanaModeSwitcherRightFlickAction"
    // 🌐 キー(ホームボタンのある画面の狭い iPhone の かな 5×2 縦画面)の右・上。3617 までは
    // kanaModeSwitcherRightFlickAction / kanaModeSwitcherUpFlickAction がこのキーの割り当てだった
    static let compactKeyboardSwitchKeyRightFlickAction = "compactKeyboardSwitchKeyRightFlickAction"
    static let compactKeyboardSwitchKeyUpFlickAction = "compactKeyboardSwitchKeyUpFlickAction"
    // 3617 までの 🌐 キーの上フリックの保存値。新しいキーへ 1 回写すためだけに読む(書かない)
    static let legacyKanaModeSwitcherUpFlickAction = "kanaModeSwitcherUpFlickAction"
    static let kanaPostModifierEmptyTapAction = "kanaPostModifierEmptyTapAction"
    static let kanaPostModifierEmptyTapKaomojiCategory = "kanaPostModifierEmptyTapKaomojiCategory"
    static let kanaPostModifierEmptyTapEmojiCategory = "kanaPostModifierEmptyTapEmojiCategory"
    static let kanaPostModifierEmptyTapSymbolCategory = "kanaPostModifierEmptyTapSymbolCategory"
    static let kanaPostModifierFlickDakutenEnabled = "kanaPostModifierFlickDakutenEnabled"
    // 『や』キーの左右フリックの括弧(3585): 『』(二重かぎ) / 「」(かぎ)。選ばれなかった方は 2 段階フリックの下へ回る
    static let kanaYaBracketStyle = "kanaYaBracketStyle"
    static let delimiterAutoCommitCandidate = "delimiterAutoCommitCandidate"
    static let landscapeCandidateSide = "landscapeCandidateSide"
    static let landscapeNumberPaneSide = "landscapeNumberPaneSide"
    static let landscapeLatinSuggestionMode = "landscapeLatinSuggestionMode"
    // P.1 iPad の列の並び(縦画面・横画面)。値は PadColumnOrder.encoded。拡張側の SharedDefaultsKeys と同じ文字列
    static let padPortraitColumnOrder = "padPortraitColumnOrder"
    static let padLandscapeColumnOrder = "padLandscapeColumnOrder"
    static let kanaKanjiAjoutVocabulary = "ÉcrituAjoutVocab"
    // 追加語彙のうち自分で登録したもの(読み→語)の記録(3778)。初期語彙の播種と区別するため、コンテナーアプリの
    // 登録・編集・削除のたびに更新する。App Group に置くのでアプリの更新では消えない
    static let kanaKanjiUserRegisteredAjoutVocabulary = "ÉcrituAjoutVocabUserRegistered"
    // 記録を始める前から入っていた語の振り分け(初期語彙に無いもの=自分で登録したもの)を済ませた印
    static let kanaKanjiUserRegisteredAjoutVocabularyBackfilled = "kanaKanjiUserRegisteredAjoutVocabularyBackfilled"
    // 追加語彙の一覧で自分で登録したものだけを出すか(初期設定はオフ)
    static let ajoutVocabularyShowsUserRegisteredOnly = "ajoutVocabularyShowsUserRegisteredOnly"
    static let kanaKanjiInitialAjoutVocabularyMigrated = "kanaKanjiInitialUserDictionaryMigrated"
    static let kanaKanjiInitialAjoutVocabularyAppliedSignature = "kanaKanjiInitialUserDictionaryAppliedSignature"
    // 追加語彙播種の記録(削除同期用)。抑制側 AppliedSeed と同機構
    static let kanaKanjiInitialAjoutVocabularyAppliedSeed = "kanaKanjiInitialUserDictionaryAppliedSeed"
    // 初回インストールの初期設定(現代的初期設定)を当てたかの印(3406)。userSettingsKeys には入れない(戦略的初期設定で消さない)
    static let initialPresetApplied = "initialPresetApplied"
    // 初めてのインストールで、初期設定を選ぶ画面をまだ終えていない印(3926)。立っている間は開くたびに選ぶ画面を出す。
    // userSettingsKeys には入れない(初期設定を当てるときに消さない)
    static let initialPresetChoicePending = "initialPresetChoicePending"
    // 最後に当てた初期設定(SettingsBasePreset の rawValue。3432)。ロゴメニューの下線と、各項目の「変更済み」の印の
    // 比べる相手。userSettingsKeys には入れない(初期設定を当てるときに消さない)。退避・復元では一緒に保存・復元する
    static let settingsBasePreset = "settingsBasePreset"
    // 初めてのインストールで連絡先の候補を「使わない」で始めた印(3437)。立っている間は「使わない」を C.2 の基準の値にする。
    // 初期設定を行なうと消える
    static let settingsBaseContactsStartedOff = "settingsBaseContactsStartedOff"
    // misc 分離以前の Ajout 播種残骸の one-shot 清掃(2390)実行済みフラグ
    static let kanaKanjiLearnedVocabulary = "kanaKanjiLearnedVocabulary"
    static let kanaKanjiLearningVocabularyMigrationCompleted = "kanaKanjiLearningVocabularyMigrationCompleted"
    static let kanaKanjiShortcutVocabulary = "ÉcrituShortcutVocab"
    static let kanaKanjiInitialShortcutVocabularyMigrated = "kanaKanjiInitialShortcutVocabularyMigrated"
    // 一度配った初期ショートカットの一覧(あとから初期一覧に足した項目だけを配るための記録。3769)
    static let kanaKanjiInitialShortcutVocabularyOffered = "kanaKanjiInitialShortcutVocabularyOffered"
    // 初期ショートカットのカーソル位置の印 ‸ を、すでに入っている初期項目へ当てた(3735)
    static let kanaKanjiShortcutCursorMarkerMigrated = "kanaKanjiShortcutCursorMarkerMigrated"
    // iOS のユーザ辞書で読みが ☻ の単語をショートカット語彙へ取り込む予約(3244)。拡張がレキシコン取得時に消費
    static let kanaKanjiUserDictionaryShortcutImportPending = "kanaKanjiUserDictionaryShortcutImportPending"
    // 取り込んで足した ☻ 語の記録(拡張の KanaKanjiStorageKeys と同じキー)。「使わない」にしたとき外す
    static let kanaKanjiUserDictionaryShortcutImportedCandidates = "ÉcrituShortcutVocabFromUserDictionary"
    static let kanaKanjiInitialSuppressionDictionaryMigrated = "kanaKanjiInitialSuppressionDictionaryMigrated"
    static let kanaKanjiInitialSuppressionDictionaryAppliedSignature = "kanaKanjiInitialSuppressionDictionaryAppliedSignature"
    static let kanaKanjiInitialSuppressionDictionaryAppliedSeed = "kanaKanjiInitialSuppressionDictionaryAppliedSeed"
    static let kanaKanjiSuppressionVocabulary = "ÉcrituSuppr_Vocab"
    // 抑制語彙のうち自分で登録したもの(読み→語)の記録と、記録前の語の振り分け済みの印、一覧の絞り込み
    // (追加語彙の 3778 と同じ仕組み。初期設定はオフ)
    static let kanaKanjiUserRegisteredSuppressionVocabulary = "ÉcrituSupprVocabUserRegistered"
    static let kanaKanjiUserRegisteredSuppressionVocabularyBackfilled = "kanaKanjiUserRegisteredSuppressionVocabularyBackfilled"
    static let suppressionVocabularyShowsUserRegisteredOnly = "suppressionVocabularyShowsUserRegisteredOnly"
    static let kanaKanjiCandidateSourceMode = "kanaKanjiCandidateSourceMode"
    static let historicalKanaCandidatesEnabled = "historicalKanaCandidatesEnabled"
    // カタカナ強調表記/交ぜ書きの扱い(suppress/demote/normal)。KeyboardExtension 側と同一キー
    static let katakanaEmphasisCandidateMode = "katakanaEmphasisCandidateMode"
    // 旧字体・異体字の抑制(小分類ごと。2991)。人名(Sudachi の姓/名)は分類に関わらず常に対象外
    static let scriptVariantSuppressKyujitai = "scriptVariantSuppressKyujitai"
    static let scriptVariantSuppressItaiji = "scriptVariantSuppressItaiji"
    static let scriptVariantSuppressRyakuji = "scriptVariantSuppressRyakuji"
    static let scriptVariantSuppressConfusable = "scriptVariantSuppressConfusable"
    static let scriptVariantSuppressLookalike = "scriptVariantSuppressLookalike"
    static let scriptVariantSuppressPersonNameVariant = "scriptVariantSuppressPersonNameVariant"
    // 名詞以外の熟字訓やそれに類するものの抑制(X.7。仲間ごとは CompoundReadingCategory.settingsKey、
    // よく使うので例外にする(1)(2)は CompoundReadingTable.keepCommonSettingsKeys の添字 0・1 と同じ文字列。4073)
    static let compoundReadingSuppressCompoundReading = "compoundReadingSuppressCompoundReading"
    static let compoundReadingSuppressPhoneticKanji = "compoundReadingSuppressPhoneticKanji"
    static let compoundReadingSuppressReduplication = "compoundReadingSuppressReduplication"
    static let compoundReadingSuppressOther = "compoundReadingSuppressOther"
    // (1) = 評価の言葉以外のよく使う語、(2) = 美味しい・上手い・素敵 などの評価の言葉
    static let compoundReadingKeepCommon = "compoundReadingKeepCommon"
    static let compoundReadingKeepCommon2 = "compoundReadingKeepCommon2"
    // かなで書く言葉の抑制(仲間ごと。KanaSpellingCategory.settingsKey と同じ文字列。3404)
    static let kanaSpellingSuppressAdverb = "kanaGakiSuppressAdverb"
    static let kanaSpellingSuppressConjunction = "kanaGakiSuppressConjunction"
    static let kanaSpellingSuppressAuxiliary = "kanaGakiSuppressAuxiliary"
    static let kanaSpellingSuppressFormalNoun = "kanaGakiSuppressFormalNoun"
    static let kanaSpellingSuppressDemonstrative = "kanaGakiSuppressDemonstrative"
    // 副詞(漢字でもよく書くもの。旧名 副詞(漢字も残す)): 初期設定はオフ=かなを先頭にして漢字はその後ろ(3552)
    static let kanaSpellingSuppressAdverbKanaFirst = "kanaGakiSuppressAdverbKanaFirst"
    // 保守的初期設定の かなで書く言葉 の値を 3833 の新しい値へ書き換える処理を済ませた印(3839。設定項目ではない)
    static let conservativeKanaSpellingDefaultsMigrated = "conservativeKanaGakiDefaultsMigrated"
    static let radicalStrokeCountStyle = "radicalStrokeCountStyle"
    static let ordinalMeKanjiPreferred = "ordinalMeKanjiPreferred"
    static let kaCounterVariantPreference = "kaCounterVariantPreference"
    // 数詞+助数詞の表記(X.14。3702)
    static let numeralStylePreference = "numeralStylePreference"
    // ナカグロでつなぐカタカナ言葉(ロー・ギア)を、ナカグロ付きで先に出す(X.15。4229)
    static let katakanaMiddleDotPreferred = "katakanaMiddleDotPreferred"
    static let inflectionalKanaVariantPreference = "okuriganaVariantPreference"
    // 同音の漢字による書きかえ(KanjiRewritePreference の rawValue。3422)
    static let kanjiRewritePreference = "kakikaePreference"
    // 書きかえ(X.9)の例外グループ(了解/了承/回復/連想 など日常語)は設定にかかわらず常用漢字を先に(3644)
    static let kanjiRewriteEverydayException = "kakikaeEverydayException"
    // 報告の後に常用漢字に加わった字の組(臆測/肝腎。X.10)の書きかえ(KanjiRewritePreference の rawValue。3570)
    static let lateStandardizedRewritePreference = "lateStandardizedRewritePreference"
    static let adjectiveMeKanjiCandidatesEnabled = "adjectiveMeKanjiCandidatesEnabled"
    // 形式名詞の 目(ひどい目に遭う/痛い目を見る)に ひらがなの め の候補も出す(X.13 のサブ項目。3790)
    static let formalNounMeKanaCandidatesEnabled = "formalNounMeKanaCandidatesEnabled"
    static let suspendMemorySlimmingEnabled = "suspendMemorySlimmingEnabled"
    static let mixedScriptCandidateMode = "mazegakiCandidateMode"
    static let iterationMarkCandidatesEnabled = "iterationMarkCandidatesEnabled"
    static let latinLexiconEnglishEnabled = "latinLexiconEnglishEnabled"
    static let latinLexiconFrenchEnabled = "latinLexiconFrenchEnabled"
    static let latinLexiconGermanEnabled = "latinLexiconGermanEnabled"
    static let latinLexiconItalianEnabled = "latinLexiconItalianEnabled"
    static let userDictionaryCandidateDisplayMode = "userDictionaryCandidateDisplayMode"
    // ショートカット語彙 [récents en premier](3636): 絵文字/顔文字の確定を一覧の先頭へ足す。オフなら一覧は[並べ替え]の順のまま
    static let shortcutVocabularyRecentsFirst = "shortcutVocabularyRecentsFirst"
    static let contactCandidateDisplayMode = "contactCandidateDisplayMode"
    static let emojiCandidateDisplayEnabled = "emojiCandidateDisplayEnabled"
    static let kaomojiCandidateDisplayEnabled = "kaomojiCandidateDisplayEnabled"
    // 記号に似た絵文字/文字や矢印のボタンの絵文字を出さない(C.1、4135。ConfusableEmojiGroup)
    static let lookalikeSymbolEmojisSuppressed = "lookalikeSymbolEmojisSuppressed"
    static let buttonCharacterEmojisSuppressed = "buttonCharacterEmojisSuppressed"
    // 畳んだ封緘版を書き換えるたびに更新する印(UUID)。拡張は印が変わらなければ復号をやり直さない(3080)
    static let contactCandidatesByReadingCacheCompactSealedStamp = "contactCandidatesByReadingCacheCompactSealedStamp"
    static let kanaKanjiLearningScores = "kanaKanjiLearningScores"
    static let keyboardDiagnosticsLogLines = "keyboardDiagnosticsLogLines"
    // 重大イベント(メモリ警告/最終手段アンロード/フェイルセーフ遷移)の保護ログ。
    // 拡張側の320行ローテーションとinstall変更リセットの対象外
    static let keyboardDiagnosticsCriticalLogLines = "keyboardDiagnosticsCriticalLogLines"
    // コンテナ起動の所要時間を1起動1行で蓄積する(2588)。共有ログ配列は拡張側の書き込みで
    // 320行ローテーションに押し流され、起動計測が数回で消えてしまう(実測で5行しか残らず、
    // 遅い回と速い回を比べられなかった)。起動時間はばらつくので、比較には履歴が要る。
    static let containerBootstrapTimingHistory = "containerBootstrapTimingHistory"
    // 遅い回(200ms 以上)だけの履歴。通常の履歴(40件)は数日で流れるので、引っかかった回を後から拾えるよう別キーに残す(3570)
    static let containerBootstrapSlowTimingHistory = "containerBootstrapSlowTimingHistory"
    static let keyboardDiagnosticsInstallMarker = "keyboardDiagnosticsInstallMarker"
    static let keyboardDiagnosticsSessionActive = "keyboardDiagnosticsSessionActive"
    static let keyboardDiagnosticsSessionOwnerToken = "keyboardDiagnosticsSessionOwnerToken"
    static let keyboardDiagnosticsLastHeartbeat = "keyboardDiagnosticsLastHeartbeat"
    static let keyboardDiagnosticsLastEvent = "keyboardDiagnosticsLastEvent"
    static let keyboardDiagnosticsLastSessionID = "keyboardDiagnosticsLastSessionID"
    static let keyboardDiagnosticsFailSafeProfile = "keyboardDiagnosticsFailSafeProfile"
    static let keyboardDiagnosticsFlightRecorderEvents = "keyboardDiagnosticsFlightRecorderEvents"
    // 起動回数/表示未到達回数(キーボード側と同一キー文字列)。install変更リセット対象外
    static let keyboardDiagnosticsLaunchCount = "keyboardDiagnosticsLaunchCount"
    static let keyboardDiagnosticsAttachFailureCount = "keyboardDiagnosticsAttachFailureCount"
    // 遅延復帰回数(キーボード側と同一キー文字列)。未到達と数えた後に表示が来たケース
    static let keyboardDiagnosticsAttachLateRecoveryCount = "keyboardDiagnosticsAttachLateRecoveryCount"
    // 予備の個体(表示予定なし)と判定して未到達から除外した回数(キーボード側と同一キー文字列)
    static let keyboardDiagnosticsSpareControllerCount = "keyboardDiagnosticsSpareControllerCount"
    static let keyboardDiagnosticsRegistrationHistory = "keyboardDiagnosticsRegistrationHistory"
    // デバッグ: 直近1回の変換トレース(上書き式)。KeyboardExtension 側 SharedDefaultsKeys と同一。
    static let keyboardConversionLastTrace = "keyboardConversionLastTrace"
    // 削除キーにメモリの数値(警告回数と footprint)を出すか(DEBUG のでばぐ表示。3334、ユーザ指定で初期設定はオフ)。
    // 色(黄/橙)はこの設定に関係なく出す。KeyboardExtension 側 SharedDefaultsKeys と同一キー文字列
    static let deleteKeyMemoryBadgeEnabled = "deleteKeyMemoryBadgeEnabled"
    // footprint の高水位の記録(4002)。キーボードが書く [String](時刻・fp・内訳だけ)。KeyboardExtension 側と同一キー文字列
    static let footprintPeakLines = "keyboardFootprintPeakLines"
    // iOS のユーザ辞書(UILexicon)から拡張が作る 読み→候補 の表の署名(3305。表そのものは 3318 からファイル)。拡張が書き、
    // 「iOS のユーザ辞書の単語」を「使わない」にしたときにアプリ側からも消す。KeyboardExtension 側
    // SharedDefaultsKeys と同一キー文字列
    static let supplementaryLexiconIndexSignature = "supplementaryLexiconIndexSignature"
    // 設定変更の世代カウンタ。postSettingsDidChange のたびに +1 され、キーボード拡張が
    // 通知取りこぼし後も次回表示で共有キャッシュを破棄・再読込するのに使う(学習リセット等の
    // 確実な反映)。KeyboardExtension 側 SharedDefaultsKeys と同一キー文字列。
    static let settingsChangeGeneration = "settingsChangeGeneration"
    // 学習リセットの世代カウンタ(リセットのたび +1)。通常の設定変更と分けているのは、
    // キーボード側が「書き出してから捨てる」ではなく「書き出さずに捨てる」必要があるため。
    // 拡張はプロセス内に学習キャッシュを持ち、clearSharedDataCaches は捨てる前に
    // flushPendingLearningPersists で書き戻すので、リセットが取り消されていた(2968)
    static let learningResetGeneration = "learningResetGeneration"
}

enum RepeatSettings {
    static let initialDelayDefault = 0.5
    static let initialDelayRange: ClosedRange<Double> = 0.1...0.8
    static let intervalDefault = 0.1
    static let intervalRange: ClosedRange<Double> = 0.05...0.2
    static let snapThreshold = 0.01
}

enum IdleCommitSettings {
    static let enabledDefault = false
    static let intervalDefault = 1.2
    static let intervalRange: ClosedRange<Double> = 0.3...5.0
    static let snapThreshold = 0.01
}

enum KanaLayoutOption: String, CaseIterable, Identifiable {
    case fiveByTwo
    case threeByThreePlusWa

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fiveByTwo: return "5x2"
        case .threeByThreePlusWa: return "3x3+わ"
        }
    }
}

enum KanaModifierPlacementOption: String, CaseIterable, Identifiable {
    case prefix
    case postfix

    var id: String { rawValue }

    var title: String {
        switch self {
        case .prefix: return "前置修飾"
        case .postfix: return "後置修飾"
        }
    }
}

// フリック方向の割り当て。画面上の名前をそのまま永続値にする(3036。拡張側 FlickDirectionProfile と対)
enum DirectionOption: String, CaseIterable, Identifiable {
    // 並び順はピッカーの表示順(ユーザ指定 3016)
    case hanabi
    case littlebear
    case ecritu = "écritu"

    init?(rawValue: String) {
        switch rawValue {
        case "hanabi": self = .hanabi
        case "littlebear": self = .littlebear
        case "écritu": self = .ecritu
        default: return nil
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .littlebear: return "littlebear"
        case .hanabi: return "hanabi"
        case .ecritu: return "écritu"
        }
    }
}

// 『や』キーの左右フリックに置く括弧(3585)。永続値は名前(corner / doubleCorner。3656 で括弧そのもの
// から変更: 保存値や YAML に「」を出さない)。画面の見出しは括弧そのもの(記号の説明なので「」『』のまま)。
// 選ばれなかった方の括弧は、同じ側から下へ 2 段階フリックして出す(二重かぎを選ぶと 『→下=「 / 』→下=」、
// かぎを選ぶと 「→下=『 / 」→下=』)
enum KanaYaBracketOption: String, CaseIterable, Identifiable {
    case doubleCorner
    case corner

    // 3656 より前に保存された値(括弧そのもの)も読む。保存値の書き換えは ContentView の
    // normalizeLegacyKanaYaBracketValueIfNeeded が起動時に行なう
    init?(rawValue: String) {
        switch rawValue {
        case "doubleCorner", "『』": self = .doubleCorner
        case "corner", "「」": self = .corner
        default: return nil
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .doubleCorner: return "『』"
        case .corner: return "「」"
        }
    }
}

// 未確定文字の方式(3209)。画面上の名前をそのまま永続値にする(フリック方向と同じ流儀)。
// 名前は各方式の出身地: écritu(下線付きの未確定=iOS 標準の仕組み) / mountain view(未確定を本文に
// 確定文字として置く。Google 日本語入力の方式) / tokushima(未確定をキーボードの中に表示。ATOK の方式)。
// mountain view は 3210、tokushima は 3211 で実装
enum ComposingTextStyleOption: String, CaseIterable, Identifiable {
    case ecritu = "écritu"
    case mountainView = "mountain view"
    case tokushima

    init?(rawValue: String) {
        switch rawValue {
        case "écritu", "ecritu": self = .ecritu
        case "mountain view", "mountainview", "mountainView": self = .mountainView
        case "tokushima": self = .tokushima
        default: return nil
        }
    }

    var id: String { rawValue }
    var title: String { rawValue }

    // 選択肢の下に出す 1 行ずつの解説
    var summary: String {
        switch self {
        case .ecritu:
            return "écritu式: 入力中の文字を本文に下線付きで表示します(iOS 標準の仕組み)。入力欄をタップすると表示が消えることがありますが、次の打鍵で戻ります。先行する確定文字があると、未確定は送信時に切り捨てられます。"
        case .mountainView:
            return "mountain view式: 入力中の文字を本文に普通の文字として置き、変換のときに置き換えます。下線は出ません。タップでカーソルを動かせ、カーソルより左だけを変換して、残りは次の変換対象になります。送信でも消えません。"
        case .tokushima:
            return "tokushima式: 入力中の文字をキーボードの中(縦画面は候補の上、横画面は候補列の一番上)に下線付きで表示し、確定したときだけ本文へ入れます。本文のカーソル位置には入力中の文字が出ません。タップや送信で未確定が消えることはありません。"
        }
    }
}

// 候補の文字(V.3。3644、ユーザ指定)。拡張側の CandidateFontStyle と同じ rawValue。
// apple は純正のかなキーボードと同じ regular で iOS の文字サイズに追従(標準 19pt、最大 25pt)。tokushima 方式では 16pt 以外は選べない(3649)
enum CandidateFontStyleOption: String, CaseIterable, Identifiable {
    // 画面の並び(allCases)は 16pt/17.5pt/Apple と同じ(ユーザ指定 3649)。rawValue は保存値なので変えない
    case semibold16
    case semibold17_5
    case apple

    var id: String { rawValue }

    var title: String {
        switch self {
        case .semibold16: return "16pt"
        case .semibold17_5: return "17.5pt"
        case .apple: return "Apple と同じ"
        }
    }

    var summary: String {
        switch self {
        case .semibold16:
            return "16pt: 少し太い文字で 16pt に固定します。tokushima式でも使えます。"
        case .semibold17_5:
            return "17.5pt: 少し太い文字で 17.5pt に固定します。候補欄の高さを全部候補に使います。tokushima式では使えません。"
        case .apple:
            return "Apple と同じ: 純正の日本語キーボードと同じ太さ(標準の太さ)で、iOS の[文字を拡大]に合わせて 19pt から 25pt まで大きくなります。候補欄の高さを全部候補に使います。tokushima式では使えません。"
        }
    }

    // tokushima式は候補欄の上に未確定の行を取るので、16pt しか入らない(3649)
    func isAvailable(composingTextStyle: ComposingTextStyleOption) -> Bool {
        self == .semibold16 || composingTextStyle != .tokushima
    }
}

enum LatinLayoutOption: String, CaseIterable, Identifiable {
    case azerty
    case qwerty
    case flick

    var id: String { rawValue }

    var title: String {
        switch self {
        case .flick: return "3x3"
        case .qwerty: return "qwerty"
        case .azerty: return "azerty"
        }
    }
}

enum NumberLayoutOption: String, CaseIterable, Identifiable {
    case calculette
    case telephone
    case clavier

    var id: String { rawValue }

    var title: String {
        switch self {
        case .calculette: return "calculette"
        case .telephone: return "téléphone"
        case .clavier: return "clavier"
        }
    }
}

// SI単位の積の区切り記号(内部は U+00B7 で保持し、表示/確定時にこの設定へ変換)。
enum UnitProductSeparatorOption: String, CaseIterable, Identifiable {
    case middleDot    // · U+00B7(中点)
    case dotOperator  // ⋅ U+22C5(ドット演算子)
    case space        // 半角スペース U+0020

    var id: String { rawValue }

    // コンテナーアプリの表示はグリフでなくユニコードのコードで示す(実際の文字への変換はキーボード側)。
    var title: String {
        switch self {
        case .middleDot: return "U+00B7"
        case .dotOperator: return "U+22C5"
        case .space: return "U+0020"
        }
    }
}

// リットルの記号(内部は常に大文字 L で保持し、表示/確定時にこの設定へ変換)。
// SI では l と L がどちらも正式。ℓ は規格外の慣用字形。
enum LitreSymbolOption: String, CaseIterable, Identifiable {
    case small    // l 小文字エル(初期設定)
    case capital  // L 大文字エル
    case script   // ℓ U+2113 スクリプト小文字エル

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: return "l"
        case .capital: return "L"
        case .script: return "ℓ"
        }
    }

    // 設定カードに併記する、記号ごとのSI上の位置づけ。
    var standardNote: String {
        switch self {
        case .small:
            return "l: 1879年に CIPM が採用した最初の記号。SI で正式に認められています。"
        case .capital:
            return "L: 1979年の第16回 CGPM が、数字の 1 との混同を避けるために追加した記号。SI では l と同格で、どちらを使ってもかまいません。"
        case .script:
            return "ℓ: SI にも ISO/JIS にも規定のない、日本などで広く使われる慣用の字形です。"
        }
    }
}

// 欧文の引用符を地域ごとに選ぶ(F.3 guillemets。3975、ユーザ指定)。キーボード側 QuotationStyle と同じ raw value・並び。
// 選んだ地域が記号モードの[括弧と引用符]に国名つきの行で並び、数字 clavier の『"』『'』の長押しにも出る。
// 現代的・戦略的初期設定はすべて、保守的初期設定は 英国/米国・フランス・スイス・ドイツ(3974 までに出していた字を全部含む組。3976、ユーザ指定)
enum QuotationStyleOption: String, CaseIterable, Identifiable {
    case france
    case switzerland
    case germany
    case germanyBooks
    case poland
    case sweden
    case swedenBooks
    case britishAmerican

    var id: String { rawValue }

    static let defaultRawValue = allCases.map(\.rawValue).joined(separator: ",")
    static let conservativeRawValue = [QuotationStyleOption.france, .switzerland, .germany, .britishAmerican]
        .map(\.rawValue).joined(separator: ",")

    var label: String {
        switch self {
        case .france: return "フランス"
        case .switzerland: return "スイス"
        case .germany: return "ドイツ"
        case .germanyBooks: return "ドイツ(書籍)"
        case .poland: return "ポーランド"
        case .sweden: return "スウェーデン"
        case .swedenBooks: return "スウェーデン(書籍)"
        case .britishAmerican: return "英国/米国"
        }
    }

    // 表の列: 二重・一重・内側(引用の中の引用に別の組を使う地域だけ。3977)。無い組は空文字
    var doubleExample: String {
        switch self {
        case .france: return "«\u{202F}…\u{202F}»"   // 内側に細い空白(3980)
        case .switzerland: return "«…»"
        case .germany: return "\u{201E}…\u{201C}"
        case .germanyBooks: return "»…«"
        case .poland: return "\u{201E}…\u{201D}"
        case .sweden: return "\u{201D}…\u{201D}"
        case .swedenBooks: return "»…»"
        case .britishAmerican: return "\u{201C}…\u{201D}"
        }
    }

    var singleExample: String {
        switch self {
        case .france: return ""
        case .switzerland: return "‹…›"
        case .germany: return "\u{201A}…\u{2018}"
        case .germanyBooks: return "›…‹"
        case .poland: return "\u{201A}…\u{2019}"
        case .sweden: return "\u{2019}…\u{2019}"
        case .swedenBooks: return "›…›"
        case .britishAmerican: return "\u{2018}…\u{2019}"
        }
    }

    var innerExample: String {
        switch self {
        case .france: return "\u{201C}…\u{201D}"
        case .poland: return "«…»"
        default: return ""
        }
    }

    static func selection(rawValue: String) -> Set<QuotationStyleOption> {
        Set(rawValue.split(separator: ",").compactMap { QuotationStyleOption(rawValue: String($0)) })
    }

    static func rawValue(for selection: Set<QuotationStyleOption>) -> String {
        allCases.filter { selection.contains($0) }.map(\.rawValue).joined(separator: ",")
    }
}

// 温度の度記号(degré)。内部の正規形は SI 形(° + 大文字。°C/°F)で、表示・確定時にこの設定へ変換する。
// 数値入力モードの単位ドラムだけでなく、変換候補(せっし→°C、数字+ど→度/°C/°F)にも効く。
enum DegreeSymbolOption: String, CaseIterable, Identifiable {
    case composed   // °C / °F(SI・ISO の規定。度記号 U+00B0 + 文字)。標準の初期設定
    case compat     // ℃ / ℉(U+2103 / U+2109。日本語環境の互換文字、1文字幅)

    var id: String { rawValue }

    // iOS の温度単位設定(設定 > 一般 > 言語と地域 > 温度)に合わせて、選択肢は Celsius か Fahrenheit の
    // どちらか一方の字面で示す(もう一方も同じ規則で変わる旨を説明文に書く)
    static var prefersFahrenheit: Bool {
        if let raw = UserDefaults.standard.string(forKey: "AppleTemperatureUnit") {
            return raw.lowercased().hasPrefix("f")
        }
        return Locale.autoupdatingCurrent.measurementSystem == .us
    }

    var symbol: String {
        switch (self, Self.prefersFahrenheit) {
        case (.composed, false): return "°C"
        case (.compat, false): return "℃"
        case (.composed, true): return "°F"
        case (.compat, true): return "℉"
        }
    }

    // 符号位置の注記(選択肢に併記。ユーザ指定 2776)
    var codePointNote: String {
        switch (self, Self.prefersFahrenheit) {
        case (.composed, false): return "U+00B0+C"
        case (.compat, false): return "U+2103"
        case (.composed, true): return "U+00B0+F"
        case (.compat, true): return "U+2109"
        }
    }

    var title: String {
        symbol + " (" + codePointNote + ")"
    }
}

// 書式化数値入力のテンキー配列。calculette=上段789、téléphone=上段123。
enum FormattedNumberKeypadOption: String, CaseIterable, Identifiable {
    case calculette
    case telephone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .calculette: return "calculette"
        case .telephone: return "téléphone"
        }
    }
}

// 書式化数値モードのカレンダー日付書式の方式。rawValue は拡張側 DateFormatStyle と一致させる。
enum DateFormatStyleOption: String, CaseIterable, Identifiable {
    case japanese
    case french
    case british
    case american

    var id: String { rawValue }

    var title: String {
        switch self {
        case .japanese: return "日本式"
        case .french: return "フランス式"
        case .british: return "英国式"
        case .american: return "米国式"
        }
    }
}

// 自前カレンダーの週開始曜日。
enum CalendarWeekStartOption: String, CaseIterable, Identifiable {
    case sunday
    case monday
    case saturday

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sunday: return "日曜始まり"
        case .monday: return "月曜始まり"
        case .saturday: return "土曜始まり"
        }
    }
}

// 書式化数値の千の位区切り文字(sep_mil オン時に3桁ごとに挿入)。
enum ThousandsSeparatorOption: String, CaseIterable, Identifiable {
    case space
    case comma
    case dot

    var id: String { rawValue }

    // 実際に挿入する文字への変換はキーボード側(space はノーブレークスペースではなく通常空白)
    var title: String {
        switch self {
        case .space: return "espace"
        case .comma: return ","
        case .dot: return "."
        }
    }
}

// 書式化数値の小数点区切り文字。キーボードの小数点キーの表示/挿入文字に反映する。
enum DecimalSeparatorOption: String, CaseIterable, Identifiable {
    case dot
    case comma

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dot: return "."
        case .comma: return ","
        }
    }
}

// 自前カレンダーの曜日表記の言語。rawValue は拡張側 CalendarWeekdayLanguage と一致させる。
enum CalendarWeekdayLanguageOption: String, CaseIterable, Identifiable {
    case japanese
    case english
    case french

    var id: String { rawValue }

    var title: String {
        switch self {
        case .japanese: return "日 月 火"
        case .english: return "Sun Mon Tue"
        case .french: return "dim lun mar"
        }
    }
}

// 自前カレンダーの日曜列の色。off=他曜日と同じ。rawValue は拡張側の色マップと一致させる。
// 曜日列の色(日曜/金曜/土曜で共用)。曜日ごとに提示する4択は SettingsSectionViews 側で選ぶ。
enum CalendarDayColorOption: String, CaseIterable, Identifiable {
    case off
    case bordeaux
    case bourgogne
    case dic156
    case dicF101
    case dic641
    case dicF46

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "オフ"
        case .bordeaux: return "bordeaux"
        case .bourgogne: return "bourgogne"
        case .dic156: return "DIC-156"
        case .dicF101: return "DIC-F101"
        case .dic641: return "DIC-641"
        case .dicF46: return "DIC-F46"
        }
    }
}

enum BasicSymbolOrderOption: String, CaseIterable, Identifiable {
    case ascii
    case ebcdic
    case ansi

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ascii: return "ASCII"
        case .ebcdic: return "EBCDIC"
        case .ansi: return "ANSI"
        }
    }
}

enum FlickGuideDisplayOption: String, CaseIterable, Identifiable {
    case off
    case fourDirections
    case down

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "オフ"
        case .fourDirections: return "4方向"
        case .down: return "下"
        }
    }
}

enum KanaKanjiCandidateSourceModeOption: String, CaseIterable, Identifiable {
    case normalise
    case surface
    case lesDeux

    var id: String { rawValue }

    var title: String {
        switch self {
        case .normalise: return "normalisé"
        case .surface: return "surface"
        case .lesDeux: return "les deux"
        }
    }
}

enum UserDictionaryCandidateDisplayModeOption: String, CaseIterable, Identifiable {
    case off
    case on

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off:
            return "使わない"
        case .on:
            return "使う"
        }
    }
}

enum ContactCandidateDisplayModeOption: String, CaseIterable, Identifiable {
    case off
    case namesOnly
    case namesPlusFullName

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off:
            return "連絡先候補を使わない"
        case .namesOnly:
            return "姓と名を別々に候補にする"
        case .namesPlusFullName:
            return "フルネイムも候補にする"
        }
    }

    var subtitle: String {
        switch self {
        case .off:
            return "連絡先由来の候補を表示しません(戦略的初期設定)。"
        case .namesOnly:
            return "姓のふりがなで姓を、名のふりがなで名を表示します(うつみ → 内海、えみこ → えみこ)。会社名もふりがなで表示します。表記とふりがなの片方しかない項目は使いません。選ぶと連絡先へのアクセス許可を求めます(名前は端末内だけで使い、外部には送りません)。保守的初期設定はこれです。"
        case .namesPlusFullName:
            return "上に加えて、姓・名・姓名を続けたふりがなのどれでもフルネイムを表示します(うつみ/えみこ/うつみえみこ → 内海えみこ)。フルネイムを出すのは、姓と名のどちらも表記とふりがながそろっている連絡先だけです。選ぶと連絡先へのアクセス許可を求めます。現代的初期設定はこれです。"
        }
    }
}

// T.4 の行き先。並びは面選択のパレットと同じ(記号・絵文字・顔文字・単漢字・書式化)。
// rawValue は拡張側の KeyboardRootView.KanaModeSwitcherAction と同じ
enum KanaModeSwitcherActionOption: String, CaseIterable, Identifiable {
    case symbols
    case emoji
    case kaomoji
    case kanjiRadical
    case formattedNumber

    var id: String { rawValue }

    var title: String {
        switch self {
        case .symbols: return "記号"
        case .emoji: return "絵文字"
        case .kaomoji: return "顔文字"
        case .kanjiRadical: return "単漢字"
        case .formattedNumber: return "書式化"
        }
    }
}

enum KanaPostModifierEmptyTapActionOption: String, CaseIterable, Identifiable {
    case kaomoji
    case emoji
    case symbols

    var id: String { rawValue }

    var title: String {
        switch self {
        case .kaomoji: return "顔文字入力モードに一時切り替え"
        case .emoji: return "絵文字入力モードに一時切り替え"
        case .symbols: return "記号入力モードに一時切り替え"
        }
    }

    var iconLabel: String {
        switch self {
        case .kaomoji: return "^_^"
        case .emoji: return "☺︎"
        case .symbols: return "⌘"
        }
    }

    static let `default`: KanaPostModifierEmptyTapActionOption = .kaomoji
}

struct CategoryChoiceDescriptor: Identifiable, Hashable {
    let id: String
    let title: String
    let icon: String
}

enum KaomojiCategoryChoice {
    // Mirrored from KeyboardExtension/KaomojiPanelState.swift (KaomojiCategory)
    // and KeyboardExtension/KaomojiCatalog.swift (displayCategoryOrder).
    // 先頭3件(基本→ショートカット→検索)の順はこちらが正で、キーボード側をこれに合わせている。
    // 初期設定は ショートカット(戦略的初期設定でも保守的でも同じ。ユーザ指定 3241)。キーボード側の fallback と揃える
    static let defaultID = "shortcut"

    static let all: [CategoryChoiceDescriptor] = {
        var entries: [CategoryChoiceDescriptor] = [
            CategoryChoiceDescriptor(id: "existing", title: "基本", icon: "🙂"),
            CategoryChoiceDescriptor(id: "shortcut", title: "ショートカット", icon: "⚡️"),
            CategoryChoiceDescriptor(id: "search", title: "検索", icon: "🔎")
        ]

        // 分類の並びは KeyboardExtension/KaomojiCatalog.swift の displayCategoryOrder を写す
        // (別ターゲットのため直接参照できない。キーボードのカテゴリーバーと同じ順に保つこと)。
        // 以前は importedCategoryOrder(辞書の反復順)を写していたため、導入時からキーボードと
        // 並びが食い違っていた(2026-09-02 是正)
        let importedCategories: [(name: String, icon: String)] = [
            // 3724: きらめき を新設し、愛 と並べて先頭 2 つに(ユーザ指定)
            ("etincelles", "✨"),
            ("amour", "❤️"),
            ("rire", "😂"),
            ("kawaii", "🥰"),
            ("timide", "😊"),
            ("panique", "💦"),
            ("decu", "😔"),
            ("triste", "😢"),
            ("colere", "😠"),
            ("surprise", "😲"),
            ("dodo", "😴"),
            ("coucou", "🙋"),
            ("excite", "💥"),
            ("action", "🏃"),
            ("bizarre", "🤪"),
            ("heros", "🧑"),
            ("special", "🎵")
            // lignes(区切り線)は 3678 で顔文字を複数サイト掲載分に絞った際に空になり、分類ごと撤去
        ]

        entries.append(contentsOf: importedCategories.map {
            CategoryChoiceDescriptor(id: "imported:\($0.name)", title: KaomojiCategoryChoice.displayTitle(forID: "imported:\($0.name)"), icon: $0.icon)
        })

        return entries
    }()

    // キーボードのヘッダー表示名(KaomojiPanelState.swift KaomojiCategory.title のミラー)。
    // 設定YAMLエクスポートで ID の代わりに使う
    static func displayTitle(forID id: String) -> String {
        switch id {
        case "shortcut": return "Raccourcis (ショートカット)"
        case "existing": return "Base (基本)"
        case "search": return "Recherche (検索)"
        default: break
        }
        guard id.hasPrefix("imported:") else { return id }
        let name = String(id.dropFirst("imported:".count))
        switch name {
        case "etincelles": return "Étincelles (きらめき/キラキラ)"
        case "rire": return "Sourire / Rire (笑顔)"
        case "kawaii": return "Kawaii / Chou (かわいい)"
        case "timide": return "Timide (照れ)"
        case "panique": return "Stress / Panique (焦り)"
        case "decu": return "Déçu / Déprimé (がっかり)"
        case "triste": return "Triste (悲しい)"
        case "colere": return "En colère (怒り)"
        case "surprise": return "Surprise (驚き)"
        case "dodo": return "Dodo (眠い)"
        case "coucou": return "Coucou (挨拶)"
        case "amour": return "Amour (愛)"
        case "excite": return "Excité / Crazy (興奮)"
        case "action": return "Action (動き)"
        case "bizarre": return "Bizarre (奇妙)"
        case "heros": return "Héros (キャラ)"
        case "special": return "Spécial (特殊)"
        case "lignes": return "Lignes (区切り線)"
        default: return name
        }
    }
}

enum EmojiCategoryChoice {
    // Mirrored from KeyboardExtension/KeyboardRootViewSupportTypes.swift (EmojiCategory).
    static let defaultID = "0"

    static let all: [CategoryChoiceDescriptor] = [
        CategoryChoiceDescriptor(id: "0", title: "ひと", icon: "😀"),
        CategoryChoiceDescriptor(id: "1", title: "動物・自然", icon: "🐻"),
        CategoryChoiceDescriptor(id: "2", title: "食べもの・飲みもの", icon: "🍔"),
        CategoryChoiceDescriptor(id: "3", title: "アクティビティ", icon: "🏀"),
        CategoryChoiceDescriptor(id: "4", title: "旅行・場所", icon: "🚗"),
        CategoryChoiceDescriptor(id: "5", title: "もの", icon: "💡"),
        CategoryChoiceDescriptor(id: "6", title: "記号", icon: "❤️"),
        CategoryChoiceDescriptor(id: "7", title: "国旗", icon: "🇫🇷")
    ]

    // キーボードのヘッダー表示名(KeyboardRootViewSupportTypes.swift EmojiCategory.frenchName のミラー)
    static func displayTitle(forID id: String) -> String {
        switch id {
        case "0": return "Personnes"
        case "1": return "Animaux et nature"
        case "2": return "Nourriture et boissons"
        case "3": return "Activités"
        case "4": return "Voyages et lieux"
        case "5": return "Objets"
        case "6": return "Symboles"
        case "7": return "Drapeaux"
        default: return id
        }
    }
}

enum SymbolCategoryChoice {
    // Mirrored from KeyboardExtension/KeyboardRootViewSupportTypes.swift (SymbolCategory).
    static let defaultID = "0"

    static let all: [CategoryChoiceDescriptor] = [
        CategoryChoiceDescriptor(id: "0", title: "基本記号", icon: "!?"),
        CategoryChoiceDescriptor(id: "1", title: "括弧・引用符", icon: "『』"),
        CategoryChoiceDescriptor(id: "2", title: "通貨", icon: "€"),
        CategoryChoiceDescriptor(id: "3", title: "単位", icon: "℃"),
        CategoryChoiceDescriptor(id: "4", title: "数学", icon: "∑"),
        CategoryChoiceDescriptor(id: "5", title: "矢印", icon: "↗"),
        // 音楽記号は id 7(既存の保存値をずらさないため)。並びはキーボードと同じく 囲み文字 の前(3779)
        CategoryChoiceDescriptor(id: "7", title: "音楽記号", icon: "♪"),
        // 電気は id 8、音楽記号 の次(4035)
        CategoryChoiceDescriptor(id: "8", title: "電気", icon: "⚡\u{FE0E}"),
        CategoryChoiceDescriptor(id: "6", title: "囲み文字", icon: "⓪")
    ]

    // キーボードのヘッダー表示名(KeyboardRootViewSupportTypes.swift SymbolCategory.frenchName のミラー)
    static func displayTitle(forID id: String) -> String {
        switch id {
        case "0": return "Symboles de base"
        case "1": return "Parenthèses et guillemets"
        case "2": return "Monnaies"
        case "3": return "Unités"
        case "4": return "Mathématiques"
        case "5": return "Flèches"
        case "6": return "Caractères entourés"
        case "7": return "Symboles musicaux"
        case "8": return "Électricité"
        default: return id
        }
    }
}

enum DelimiterAutoCommitCandidateOption: String, CaseIterable, Identifiable {
    // rawValue は既存設定との互換のため "one"/"zero" のまま。表示順(allCases)は
    // 「先頭の変換候補」を先、「未変換かな」を後にする。
    case one
    case zero

    var id: String { rawValue }

    var title: String {
        switch self {
        case .one: return "先頭の変換候補"
        case .zero: return "未変換かな"
        }
    }
}

enum LandscapeCandidateSideOption: String, CaseIterable, Identifiable {
    case left
    case right

    var id: String { rawValue }
}

enum LandscapeLatinSuggestionModeOption: String, CaseIterable, Identifiable {
    case sidebar
    case off

    var id: String { rawValue }
}

enum AccentColorOption: String, CaseIterable, Identifiable {
    case tuile
    case emeraude

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tuile: return "tuilé"
        case .emeraude: return "émeraude"
        }
    }

    var color: Color {
        switch self {
        case .tuile:
            return Color(red: 136.0 / 255.0, green: 63.0 / 255.0, blue: 53.0 / 255.0)
        case .emeraude:
            return Color(red: 0.06, green: 0.73, blue: 0.56)
        }
    }
}

enum KeyboardBackgroundThemeOption: String, CaseIterable, Identifiable {
    case bleu
    case sakura
    case chartreuse

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bleu: return "bleu ciel brumeux"
        case .sakura: return "rose sakura poudré"
        case .chartreuse: return "vert chartreuse tendre"
        }
    }

    var subtitle: String {
        switch self {
        case .bleu: return "brume douce et lumière du ciel"
        case .sakura: return "rose poudré inspiré des fleurs"
        case .chartreuse: return "vert tendre de jeune pousse"
        }
    }

    var gradientColors: [Color] {
        switch self {
        case .bleu:
            return [
                Color(red: 0.86, green: 0.91, blue: 1.0),
                Color(red: 0.95, green: 0.97, blue: 1.0)
            ]
        case .sakura:
            return [
                Color(red: 1.0, green: 0.88, blue: 0.93),
                Color(red: 1.0, green: 0.95, blue: 0.97)
            ]
        case .chartreuse:
            return [
                Color(red: 0.89, green: 0.95, blue: 0.76),
                Color(red: 0.96, green: 0.98, blue: 0.90)
            ]
        }
    }
}

struct VocabularyEntry: Identifiable, Equatable {
    let reading: String
    let candidate: String
    // 追加語彙のうちコンテナーアプリで自分で登録したもの(初期語彙と区別する。3778)。他の一覧では常に false
    var isUserRegistered = false

    var id: String { reading + "\t" + candidate }
}

enum SettingsSyncNotification {
    static var darwinNotificationName: String {
        "com.kusakabe.ecritu.settings-changed.\(SettingsKeys.appGroupID)"
    }

    static func postSettingsDidChange() {
        // 世代カウンタを進める(コンテナ app が唯一の書き手なので単純 read+1+write で安全)。
        // サスペンド中のキーボードが下の Darwin 通知を取りこぼしても、次回表示でこの変化を
        // 検知して共有キャッシュを破棄する保険になる。
        if let defaults = UserDefaults(suiteName: SettingsKeys.appGroupID) {
            let next = defaults.integer(forKey: SettingsKeys.settingsChangeGeneration) &+ 1
            defaults.set(next, forKey: SettingsKeys.settingsChangeGeneration)
        }

        let notificationName = CFNotificationName(darwinNotificationName as CFString)

        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            notificationName,
            nil,
            nil,
            true
        )
    }
}

enum AppTheme {
    static let screenBackground = Color(uiColor: .systemGroupedBackground)
    static let cardBackground = Color(uiColor: .secondarySystemGroupedBackground)
    static let cardInnerBackground = Color(uiColor: .tertiarySystemGroupedBackground)
    static let controlBackground = Color(uiColor: .tertiarySystemBackground)
    static let selectedControlBackground = Color(uiColor: .secondarySystemBackground)
    static let listRowBackground = Color(uiColor: .secondarySystemGroupedBackground)
    static let indexBadgeBackground = Color(uiColor: .tertiarySystemFill)
    static let subtleBorder = Color(uiColor: .separator).opacity(0.35)
    static let emphasisBorder = Color(uiColor: .separator).opacity(0.6)
    static let subduedIcon = Color(uiColor: .tertiaryLabel)
}

extension View {
    func settingsCardStyle() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AppTheme.cardBackground)
            )
    }
}

// カタカナ強調表記/交ぜ書きの扱い(コンテナ設定)。KeyboardExtension 側 ScriptVariantCandidateMode と同 rawValue。
enum ScriptVariantModeOption: String, CaseIterable, Identifiable {
    case suppress
    case demote
    case normal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .suppress: return "抑制"
        case .demote: return "リスト後方"
        case .normal: return "同列に使う"
        }
    }
}


// 部首の画数の選択肢(キーボード側 RadicalStrokeChoiceCatalog と同じ内容。ターゲットが別なので
// アプリ側にも小さな表を持つ)。共有 defaults の値は "140:4,162:3" 形式の1本の文字列で、
// 旧設定 modern/traditional も受け取れる(移行はキーボード側 RadicalStrokeChoices が行う)。
// 艸/辵/食 は単独では6画/7画/9画で、ここの数字は「その部首として数えるときの画数」(2502)。
struct AppRadicalStrokeOption: Identifiable {
    let form: String
    let strokes: Int

    var id: String { "\(form)-\(strokes)" }
    var title: String { "\(form) \(strokes)画" }
}

enum AppRadicalStrokeChoices {
    static let orderedRadicals: [Int] = [140, 162, 113, 184]

    static let namesByRadical: [Int: String] = [
        140: "くさかんむり",
        162: "しんにょう",
        113: "しめすへん",
        184: "しょくへん"
    ]

    static let optionsByRadical: [Int: [AppRadicalStrokeOption]] = [
        140: [.init(form: "⺾", strokes: 3), .init(form: "⺿", strokes: 4), .init(form: "艸", strokes: 6)],
        162: [.init(form: "⻌", strokes: 3), .init(form: "⻍", strokes: 4), .init(form: "辵", strokes: 7)],
        113: [.init(form: "礻", strokes: 4), .init(form: "⺭", strokes: 5), .init(form: "示", strokes: 5)],
        184: [.init(form: "飠", strokes: 7), .init(form: "⻟", strokes: 8), .init(form: "食", strokes: 9)]
    ]

    static func options(forRadical radical: Int) -> [AppRadicalStrokeOption] {
        optionsByRadical[radical] ?? []
    }

    static func name(forRadical radical: Int) -> String {
        namesByRadical[radical] ?? "部首\(radical)"
    }

    // 総画数(Unihan)の計算基準 = 選択肢の先頭
    static func defaultStrokes(forRadical radical: Int) -> Int {
        options(forRadical: radical).first?.strokes ?? 0
    }

    static func parsed(_ rawValue: String) -> [Int: Int] {
        if rawValue == "traditional" {
            var mapped: [Int: Int] = [:]
            for radical in orderedRadicals {
                let radicalOptions = options(forRadical: radical)
                if radicalOptions.count >= 2 {
                    mapped[radical] = radicalOptions[1].strokes
                }
            }
            return mapped
        }
        guard rawValue != "modern" else {
            return [:]
        }
        var values: [Int: Int] = [:]
        for pair in rawValue.split(separator: ",") {
            let fields = pair.split(separator: ":")
            if fields.count == 2, let radical = Int(fields[0]), let strokes = Int(fields[1]) {
                values[radical] = strokes
            }
        }
        return values
    }

    static func strokes(forRadical radical: Int, in rawValue: String) -> Int {
        parsed(rawValue)[radical] ?? defaultStrokes(forRadical: radical)
    }

    static func updating(_ rawValue: String, radical: Int, strokes: Int) -> String {
        var values = parsed(rawValue)
        values[radical] = strokes
        return orderedRadicals
            .compactMap { key in values[key].map { "\(key):\($0)" } }
            .joined(separator: ",")
    }
}
