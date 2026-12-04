import EcrituConversion

/// Mac 版だけが使う、変換の並びの直し。形は KanaKanjiSeedDictionary の seed と同じ(読み → 先頭に並べる表層。後ろは今までの並び)。
/// 抑制は MacInputMethod/References/suppr-mac.plist に置く。
/// iPhone 版にも入れるときは、行をコメントごと Packages/EcrituConversion の KanaKanjiSeedDictionary.swift の sharedSeed へ移し、ここから消す
enum MacConversionAdditions {
    /// 今は空。変換の直しは原則 iPhone 版と共通にする(ユーザの決定 2026-12-04)ので、Mac 版だけにする理由がある語ができたときに使う
    static let seed: [String: [String]] = [:]

    /// 変換を始める前に一度呼ぶ(seed は最初に引いたときに作られる)
    static func install() {
        KanaKanjiSeedDictionary.installPlatformSeed(seed)
    }
}
