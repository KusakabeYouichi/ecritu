import EcrituConversion

/// Mac 版だけが使う、変換の並びの直し。形は KanaKanjiSeedDictionary の seed と同じ(読み → 先頭に並べる表層。後ろは今までの並び)。
/// 抑制は MacInputMethod/References/suppr-mac.plist に置く。
/// iPhone 版にも入れるときは、行をコメントごと Packages/EcrituConversion の KanaKanjiSeedDictionary.swift の sharedSeed へ移し、ここから消す
enum MacConversionAdditions {
    static let seed: [String: [String]] = [
        // やすみ は 姓の 八角・安見 が先に並び、休み が 3 番めだった(やすみに も 八角に。Mac 版の測定で見つけた。
        // 今は Mac 版だけ=ユーザ指定 2026-12-04)
        "やすみ": ["休み"],
    ]

    /// 変換を始める前に一度呼ぶ(seed は最初に引いたときに作られる)
    static func install() {
        KanaKanjiSeedDictionary.installPlatformSeed(seed)
    }
}
