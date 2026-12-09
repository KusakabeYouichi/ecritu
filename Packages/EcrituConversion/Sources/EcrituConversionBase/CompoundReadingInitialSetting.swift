import Foundation

// 名詞以外の熟字訓やそれに類するものの抑制(X.7、4073)の、保存値が無い端末での値。
// この設定ができる前から使っている端末と、更新のあとアプリをまだ開いていない端末(キーボードの読み込み)が同じ決め方を使う。
//  - X.8(かなで書く言葉)の[副詞]をオフにしている端末は 4 つともオフ(例外は 2 つともオン)で始める。
//    流石/沢山/矢張り など、X.8 の[副詞]から移した語の漢字を残していた人の動きを変えない側
//  - それ以外は基準の初期設定ごと: 戦略的 = 4 つともオン・例外は 2 つともオフ / 保守的 = 4 つともオフ・例外は 2 つともオン /
//    現代的(と不明) = 4 つともオン・例外は (1) だけオン(美味しい を含む (2) は抑制。4073、ユーザ指定)
public enum CompoundReadingInitialSetting {
    // 基準の初期設定の保存値(共有設定のキー)と、その値(アプリの SettingsBasePreset の rawValue と同じ文字列)
    public static let basePresetSettingsKey = "settingsBasePreset"
    static let strategicRawValue = "stratégique"
    static let conservativeRawValue = "conservateur"

    public static func value(
        basePresetRawValue: String?,
        kanaSpellingAdverbSuppressed: Bool
    ) -> (categories: Set<CompoundReadingCategory>, keptCommonGroups: Set<Int>) {
        let all = Set(CompoundReadingCategory.allCases)
        guard kanaSpellingAdverbSuppressed else {
            return ([], [1, 2])
        }
        switch basePresetRawValue {
        case strategicRawValue: return (all, [])
        case conservativeRawValue: return ([], [1, 2])
        default: return (all, [1])
        }
    }
}
