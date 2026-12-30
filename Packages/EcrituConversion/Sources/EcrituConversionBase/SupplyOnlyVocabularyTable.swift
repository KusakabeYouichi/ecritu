import Foundation

// 生成ファイル。tools/build_supply_only_table.py が references/misc.plist と references/compenser.plist の
// <key>supplyOnly</key><true/> の行から作る。手で直さない
// 辞書に無い語を補うためだけに登録した語。連文節では登録語の床を与えず、辞書語として LM で競わせる
public enum SupplyOnlyVocabularyTable {
    public static let surfacesByReading: [String: Set<String>] = [
        "おとし": ["お年"],
        "こうしん": ["香信"],
        "せんざい": ["宣材"],
        "そうそう": ["草々"],
        "ふえ": ["フエ"],
    ]

    public static func contains(reading: String, surface: String) -> Bool {
        surfacesByReading[reading]?.contains(surface) == true
    }
}
