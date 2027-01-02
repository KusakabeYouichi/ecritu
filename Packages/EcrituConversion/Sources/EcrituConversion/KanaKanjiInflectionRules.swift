import Foundation

// 活用ルールデータ: InflectionRule/ConsonantStemPattern の型定義と、形容詞/一段/五段/サ変/カ変の
// 活用テーブル、te系アスペクト等の派生サフィックス生成、ランキング用サフィックス、
// postfix 素通りサフィックス。ロジックは KanaKanjiConverter+Inflection.swift 側にあり、
// 本ファイルは宣言的データの置き場に徹する。
//
// 識別子に出てくる文法の用語(3844 でローマ字の名前を英語に替えた。左が識別子の中の語、右が日本語)
//   consonantStem = 五段(子音語幹の動詞。書く・読む)      vowelStem = 一段(母音語幹の動詞。見る・食べる)
//   suruVerb = サ変(する・勉強する)                        continuative = 連用形(書き・食べ)
//   irrealis = 未然形(書か・食べ)                          terminal = 終止形        attributive = 連体形
//   euphonic = 音便(書いて の い、読んで の ん)           geminate = 促音(っ)
//   sequentialVoicing = 連濁(やま+かわ→やまがわ)         nativeWord = 和語(ひとつ・ふたつ の数え方など)
//   inflectionalKana = 送り仮名                            kanjiRewrite = 同音の漢字による書きかえ
//   kanaSpelling = かなで書く言葉(かな書き)               mixedScript = 交ぜ書き(改ざん・漏えい)
// 保存されている値(設定のキー kakikaePreference、kanaGakiSuppress…、辞書の活用クラス godan-ku、ichidan など)は
// 文字列のまま変えていない(変えると既存の端末の設定や辞書が読めなくなる)
extension KanaKanjiConverter {
    enum InflectionClass {
        static let adjectiveI = "adjective-i"
        static let vowelStem = "ichidan"
        static let consonantStemU = "godan-u"
        static let consonantStemKu = "godan-ku"
        static let consonantStemGu = "godan-gu"
        static let consonantStemSu = "godan-su"
        static let consonantStemTsu = "godan-tsu"
        static let consonantStemNu = "godan-nu"
        static let consonantStemBu = "godan-bu"
        static let consonantStemMu = "godan-mu"
        static let consonantStemRu = "godan-ru"
        static let suru = "suru"
        static let kuru = "kuru"
    }

    // 活用クラス集合のビットマスク版。以前は InflectionRule.allowedClasses が Set<String> で、
    // ルール展開(約7,000本)ごとに SetStorage+String 要素をヒープに持ち、初回変換の常駐を
    // 約1MB以上押し上げていた(高水位台帳 2615 の解剖で特定)。クラス語彙は13種で固定なので
    // ビット集合にする。sqlite の inflection_classes が返すクラス名(String)との照合は
    // init(className:) で橋渡しする。
    struct InflectionClassSet: OptionSet, Hashable {
        let rawValue: UInt16

        static let adjectiveI = InflectionClassSet(rawValue: 1 << 0)
        static let vowelStem = InflectionClassSet(rawValue: 1 << 1)
        static let consonantStemU = InflectionClassSet(rawValue: 1 << 2)
        static let consonantStemKu = InflectionClassSet(rawValue: 1 << 3)
        static let consonantStemGu = InflectionClassSet(rawValue: 1 << 4)
        static let consonantStemSu = InflectionClassSet(rawValue: 1 << 5)
        static let consonantStemTsu = InflectionClassSet(rawValue: 1 << 6)
        static let consonantStemNu = InflectionClassSet(rawValue: 1 << 7)
        static let consonantStemBu = InflectionClassSet(rawValue: 1 << 8)
        static let consonantStemMu = InflectionClassSet(rawValue: 1 << 9)
        static let consonantStemRu = InflectionClassSet(rawValue: 1 << 10)
        static let suru = InflectionClassSet(rawValue: 1 << 11)
        static let kuru = InflectionClassSet(rawValue: 1 << 12)

        init(rawValue: UInt16) {
            self.rawValue = rawValue
        }

        // sqlite/JSON 由来のクラス名(InflectionClass の文字列)からの橋渡し。未知名は nil
        init?(className: String) {
            switch className {
            case InflectionClass.adjectiveI: self = .adjectiveI
            case InflectionClass.vowelStem: self = .vowelStem
            case InflectionClass.consonantStemU: self = .consonantStemU
            case InflectionClass.consonantStemKu: self = .consonantStemKu
            case InflectionClass.consonantStemGu: self = .consonantStemGu
            case InflectionClass.consonantStemSu: self = .consonantStemSu
            case InflectionClass.consonantStemTsu: self = .consonantStemTsu
            case InflectionClass.consonantStemNu: self = .consonantStemNu
            case InflectionClass.consonantStemBu: self = .consonantStemBu
            case InflectionClass.consonantStemMu: self = .consonantStemMu
            case InflectionClass.consonantStemRu: self = .consonantStemRu
            case InflectionClass.suru: self = .suru
            case InflectionClass.kuru: self = .kuru
            default: return nil
            }
        }

        func contains(className: String) -> Bool {
            guard let bit = InflectionClassSet(className: className) else {
                return false
            }
            return contains(bit)
        }

        func intersects(classNames: Set<String>) -> Bool {
            classNames.contains { contains(className: $0) }
        }
    }

    // sqlite の inflection_classes は (読み, 表層) につき1クラスしか持てず、同表記に
    // 一段と五段が同居する語で片方が失われる(いる: かな表記が 要る/入る 系の五段に
    // 巻き添えで consonantStem-ru のみ登録され、居る系一段の います/いた/いて が導出できない)。
    // 辞書再ビルドで複数クラス化するまでのコード側補完(既存クラスに追加。置換しない)。
    // かかれる: 書かれる/描かれる は seed 供給のみで inflection_classes に無く、かかれる 基底からの
    // 一段派生(かかれている/かかれた 等)が 係れている 族だけになっていた(2784)
    static let supplementaryInflectionClassesByReading: [String: [String: Set<String>]] = [
        "いる": ["いる": [InflectionClass.vowelStem]],
        "かかれる": ["書かれる": [InflectionClass.vowelStem], "描かれる": [InflectionClass.vowelStem]]
    ]

    struct InflectionRule {
        let readingSuffix: String
        let baseReadingSuffix: String
        // 明示指定が無いルール(全体の9割超)は baseReadingSuffix を使う。以前はここで
        // [baseReadingSuffix] の1要素配列を作っており、ルール展開約7,000本ぶんの
        // ArrayStorage が常駐していた(高水位台帳 2615 の解剖で特定)。nil のまま持ち、
        // 消費側は forEachBaseCandidateSuffix/firstBaseCandidateSuffix 経由で読む。
        private let explicitBaseCandidateSuffixes: [String]?
        let outputCandidateSuffix: String
        let allowedClasses: InflectionClassSet

        init(
            readingSuffix: String,
            baseReadingSuffix: String,
            baseCandidateSuffixes: [String]? = nil,
            outputCandidateSuffix: String? = nil,
            allowedClasses: InflectionClassSet
        ) {
            self.readingSuffix = readingSuffix
            self.baseReadingSuffix = baseReadingSuffix
            self.explicitBaseCandidateSuffixes = baseCandidateSuffixes
            self.outputCandidateSuffix = outputCandidateSuffix ?? readingSuffix
            self.allowedClasses = allowedClasses
        }

        func firstBaseCandidateSuffix(where predicate: (String) -> Bool) -> String? {
            if let explicitBaseCandidateSuffixes {
                return explicitBaseCandidateSuffixes.first(where: predicate)
            }
            return predicate(baseReadingSuffix) ? baseReadingSuffix : nil
        }

        func forEachBaseCandidateSuffix(_ body: (String) -> Void) {
            if let explicitBaseCandidateSuffixes {
                for suffix in explicitBaseCandidateSuffixes {
                    body(suffix)
                }
            } else {
                body(baseReadingSuffix)
            }
        }

        // 中身の同じ文字列・配列を 1 つの実体に寄せた写し(4040)。ルールは品詞ごとの生成で同じ接尾辞を毎回連結して作るので、
        // UTF-8 で 16 バイト以上(かな 6 字以上)の文字列は中身が同じでも別々のヒープの塊になる。表の確保は 0.83→0.76MB
        // (読みと出力が同じ実体を共有するものなど、もとから寄っていた分が多く、見込みの 0.35MB には届かなかった)
        func interned(_ strings: inout [String: String], _ arrays: inout [[String]: [String]]) -> InflectionRule {
            func pool(_ text: String) -> String {
                // 15 バイト以下は String の中に収まりヒープを使わないので寄せる意味が無い
                guard text.utf8.count > 15 else {
                    return text
                }
                if let shared = strings[text] {
                    return shared
                }
                strings[text] = text
                return text
            }
            var sharedArray: [String]?
            if let explicitBaseCandidateSuffixes {
                if let shared = arrays[explicitBaseCandidateSuffixes] {
                    sharedArray = shared
                } else {
                    let pooled = explicitBaseCandidateSuffixes.map(pool)
                    arrays[explicitBaseCandidateSuffixes] = pooled
                    sharedArray = pooled
                }
            }
            let reading = pool(readingSuffix)
            return InflectionRule(
                readingSuffix: reading,
                baseReadingSuffix: pool(baseReadingSuffix),
                baseCandidateSuffixes: sharedArray,
                // 既定(読みと同じ)は読みの実体をそのまま使う
                outputCandidateSuffix: outputCandidateSuffix == readingSuffix ? reading : pool(outputCandidateSuffix),
                allowedClasses: allowedClasses
            )
        }
    }

    struct ConsonantStemPattern {
        let dictionaryEnding: String
        let inflectionClass: String
        // 動的生成ルール用のビット版(InflectionClassSet(className:) は13種を必ず解決する)
        var classBit: InflectionClassSet { InflectionClassSet(className: inflectionClass) ?? [] }
        let aForm: String
        let iForm: String
        let eForm: String
        let oForm: String
        let teForm: String
        let taForm: String
    }

    private static func makeAdjectiveInflectionRules() -> [InflectionRule] { [
        InflectionRule(readingSuffix: "いです", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "のだ", baseReadingSuffix: "", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "のです", baseReadingSuffix: "", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くない", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなさそう", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなさそうだ", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなさそうです", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなく", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くないです", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなかった", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなかったです", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "かった", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "かったり", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        // 〜かったりする(高かったりする/じゃなかったりする)。かったり+する の 2 ノードより、〜かった+利する(1 語 7649)が
        // 安く じゃなかった利する だった(ユーザ報告 3715。動詞の なかったりする は 2757)
        InflectionRule(readingSuffix: "かったりする", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "かったりした", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "かったりして", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "かったりします", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "かったです", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くありません", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くありませんでした", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くて", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "ければ", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そう", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そうだ", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そうな", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そうに", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そうで", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そうもない", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そうにない", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        // 様態そう の長音カジュアル表記「そー」(おいしそー 等)。そう と同じ位置付けで
        // 受け、出力も そー のまま(Apple純正と同じ解釈)。
        InflectionRule(readingSuffix: "そー", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そーだ", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そーな", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そーに", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そーで", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        // 様態そう の言いさしの そ(うまそ/おいしそ/たかそ/たのしそ。話し言葉)。うまそ は候補が無く、候補ゼロの救済が 馬祖/午祖/宇摩祖/うま祖 を、
        // おいしそ は おい紫蘇、たのしそ は 他の始祖 を出していた(ユーザ報告 4271)。そう を打つ途中の読みでもある
        InflectionRule(readingSuffix: "そ", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        // 伝聞「〜そうだ」: 終止形にそのまま付く(様態=語幹+そう とは別物)。おおいそうな→多いそうな 等。
        // baseReadingSuffix "" は「のだ/のです」と同型で、読みからそう系接尾を外した全体を基本形として引く。
        InflectionRule(readingSuffix: "そう", baseReadingSuffix: "", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そうだ", baseReadingSuffix: "", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そうな", baseReadingSuffix: "", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そうです", baseReadingSuffix: "", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そー", baseReadingSuffix: "", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そーだ", baseReadingSuffix: "", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そーな", baseReadingSuffix: "", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "そーです", baseReadingSuffix: "", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "く", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くする", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        // 連用+する の活用(速くしても/早くして。3778、ユーザ報告: をはやくしても→を破約しても)。くする だけで
        // 活用形が無く、しても がかな素通りになって 破約+して に負けていた。misc に しても を登録すると
        // 同+しても(どうしても)/打つ+しても に化けたので、形容詞の活用として作る。くした は 財布をなくした を
        // かなの なくし+た に倒したので入れない
        InflectionRule(readingSuffix: "くして", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くしても", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くしない", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        // くしたい/くしたくない/くしたくて/くしなさい も(はやくしたい が 破約したい、はやくしなさい が は+訳しなさい だった。3953)
        InflectionRule(readingSuffix: "くしたい", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くしたくない", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くしたくて", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くしなさい", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなり", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなる", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなります", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなりました", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなりません", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなった", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなって", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなってる", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなっている", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなってた", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなっていた", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなってくる", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなってきた", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなってきて", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "くなってきます", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "すぎ", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "すぎる", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "すぎない", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "すぎなかった", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "すぎて", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "すぎた", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "すぎます", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "すぎました", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "すぎません", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "すぎれば", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "さ", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        // 程度の「〜め」(新しめ/大きめ/早め/安め)。めの/めに 等は postfix の/に が繋ぐ
        InflectionRule(readingSuffix: "め", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "めの", baseReadingSuffix: "い", allowedClasses: .adjectiveI),
        InflectionRule(readingSuffix: "めに", baseReadingSuffix: "い", allowedClasses: .adjectiveI)
    ] }

    // 一段の連用形(語幹そのもの)を供給する基底読みの opt-in(2026-08-27)。
    // 五段は iForm(食い/つき)があるのに一段には規則が無く、さんかくたべ→三角夛部 の人名合成
    // しか出なかった。ただし全一段に開くと 溜め/占め 等が既存の並びを崩す(ため→為 が
    // 溜め に、買い占めよね が 買いしめよね に退行)ため、報告のあった語だけ有効にする。
    // 空の readingSuffix = 読み全体が語幹(derivedCandidates 側で分岐)
    // のせる: のせわすれた が の+世話+擦れた になっていた。連用形 乗せ/載せ を供給し、複合動詞の
    // 前部要素ボーナス(multiClauseCompoundVerbContinuativeStemReadings)と対で 載せ忘れた を組む(2784)
    // まぜる: まぜぐあい が 馬瀬具合/間瀬具合(姓)にしかならず 混ぜ具合 が組めなかった(ユーザ報告 2834)
    static let vowelStemContinuativeNounBaseReadings: Set<String> = ["たべる", "のせる", "まぜる"]
    // opt-in に加えて、語幹読み(2 かな以上、末尾がい段/え段)に辞書語が実質無い(1 つも無いか、全部が収穫底値
    // wc≥10000 のレア姓・地名)ときは一段の連用形を供給する(3215→3251)。ひろげ が候補なし(ひろげて は 広げて が出る)、
    // ゆでじかん が 湯で時間(ゆで は 湯出/油出 の収穫底値だけ)だった(ユーザ報告)。中止法(広げ、〜)と
    // 語幹+名詞の複合(茹で時間/預け先/奏で手)は普通の書き方。辞書語のある語幹(ため/しめ/はじめ/みせ/あげ)は
    // 既存の並びを崩すので従来どおり opt-in のみ。2 かなで該当するのは どけ/ゆで/めで/うせ 等の十数語幹
    static let vowelStemStemTailCharacters: Set<Character> = [
        "い", "き", "し", "ち", "に", "ひ", "み", "り", "ぎ", "じ", "び", "ぴ",
        "え", "け", "せ", "て", "ね", "へ", "め", "れ", "げ", "ぜ", "で", "べ", "ぺ"
    ]
    static func vowelStemContinuativeSuppliedForEmptyStem(_ reading: String, wordCostsAreNegligible: () -> Bool) -> Bool {
        reading.count >= 2
            && reading.last.map { vowelStemStemTailCharacters.contains($0) } == true
            && wordCostsAreNegligible()
    }

    // 語幹読みの辞書語が「無いか、全部が収穫底値(wc≥10000)」か
    static func wordCostsAreNegligible(_ costs: [String: Int]) -> Bool {
        costs.values.allSatisfy { $0 >= CandidateScore.harvestTierWordCostFloor }
    }

    // 一段命令形(ろ/よ)を供給しない基底読み。居ろ が 色 を、射ろ が 意呂 を跨ぐ等、
    // 命令形として使う頻度より同音語の実害が大きいもの(2026-08-27)
    static let vowelStemImperativeDeniedBaseReadings: Set<String> = ["いる", "える", "うる", "おる"]
    // 命令形+引用 って を組む一段動詞の word_cost 上限(3771。定義箇所のコメント参照)
    static let vowelStemImperativeQuoteMaxBaseWordCost = 9500
    // 意志を持てない動詞(原因・根拠を表す よる 族、要る)。意志形(因ろう/要ろう)は文法上は組めても意味的にありえないので、
    // 活用派生で作らない(ユーザ指摘 3255)。選る/寄る/撚る/縒る 等の意志動詞は対象外。
    // 関す(〜に関する)も行為ではないので意志形を持たない(関そう。ユーザ指摘 3812)。
    // 靄る(霧がかかる様子)も同じ(こうしもやりましょう が こうし靄りましょう。〜ましょう も作らない。3823、ユーザ報告)
    static let nonVolitionalVerbSurfaces: Set<String> = ["因る", "由る", "縁る", "依る", "拠る", "據る", "要る", "関す", "關す", "靄る", "もやる"]
    // 意志形の活用尾(五段 o段+う、一段 よう)。readingSuffix がこれで始まる規則(ろう/ろうか/ろうと…)が意志形
    static let volitionalReadingSuffixHeads: [String] = consonantStemPatterns.map { $0.oForm + "う" } + ["よう"]

    private static func makeVowelStemContinuativeNounRules() -> [InflectionRule] { [
        InflectionRule(readingSuffix: "", baseReadingSuffix: "る", allowedClasses: .vowelStem)
    ] }

    // 一段の受身+te-aspect(間違えられている/間違えられてた/間違えられていた 等。3593)。五段は passiveTeForm の te-aspect を
    // 持つが、一段は られ の単体規則しか無く、まちがえられてた が 街が選られてた(五段 選る の受身)に負けていた
    // 連用形+次第(届き次第/着き次第/分かり次第)。1 語として作る。無いと とどきしだい が と土器次第、えきにつきしだい が 駅仁木氏第 だった
    // (連用形の 届き/着き が文の変換の部品に立たない。4103、言い回しの検査)。連用形+忘れる/終わる も同じ形で試したが、
    // でおわる が 出終わる、はりわすれている がかな先頭になり、既存の複合動詞の仕組み(前部要素の加点 2477、送り仮名の許容形)と
    // 衝突したので入れない(足りない語は misc に登録する)
    private static let continuativeAuxiliaryKanjiForms: [(reading: String, candidate: String)] = [
        ("しだい", "次第"),
    ]

    private static func makeVowelStemInflectionRules() -> [InflectionRule] {
        let base = makeVowelStemBaseInflectionRules()
        let existing = Set(base.map { $0.readingSuffix })
        let passiveAspect = KanaKanjiConverter.teAspectInflectionSuffixes(for: "られて")
            .filter { !existing.contains($0) }
            .map { InflectionRule(readingSuffix: $0, baseReadingSuffix: "る", allowedClasses: .vowelStem) }
        let continuativeAuxiliary = continuativeAuxiliaryKanjiForms.map { form in
            InflectionRule(readingSuffix: form.reading, baseReadingSuffix: "る", outputCandidateSuffix: form.candidate, allowedClasses: .vowelStem)
        }
        return base + passiveAspect + continuativeAuxiliary
    }

    // サ変の受身+te-aspect(発明されてて/されてたら/されてれば 等。3778、ユーザ報告: はつめいされてて→発明されて手)。
    // されて/されてる/されてた は個別にあったが、されていて の縮約 されてて 等が無かった。一段の受身(上)と同じく
    // されて の te-aspect 一式を足す(既にある読みは足さない)
    private static func addingSuruPassiveTeAspect(_ base: [InflectionRule], suruVerbNoun: Bool) -> [InflectionRule] {
        let existing = Set(base.map { $0.readingSuffix })
        let added = KanaKanjiConverter.teAspectInflectionSuffixes(for: "されて")
            .filter { !existing.contains($0) }
            .map { suffix in
                suruVerbNoun
                    ? InflectionRule(readingSuffix: suffix, baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru)
                    : InflectionRule(readingSuffix: suffix, baseReadingSuffix: "する", allowedClasses: .suru)
            }
        return base + added
    }

    // サ変名詞+しかける(断線しかけてる/忘却しかけた。もう少しでそうなる の かける。3778、ユーザ報告:
    // だんせんしかけてる→断線仕掛けてる)。し+かけ の かな正書を 1 ノードで作り、辞書語 仕掛ける に勝たせる。
    // 動詞 する 自体(しかける)には付けない(仕掛ける と同形になる)
    private static func suruVerbNounKakeruAspectRules() -> [InflectionRule] {
        (["しかける", "しかけた", "しかけます", "しかけました", "しかけない", "しかけなかった"]
            + KanaKanjiConverter.teAspectInflectionSuffixes(for: "しかけて"))
            .map { InflectionRule(readingSuffix: $0, baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru) }
    }

    private static func makeVowelStemBaseInflectionRules() -> [InflectionRule] { [
        InflectionRule(readingSuffix: "ない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 否定の様態(いなさそう/食べなさそう。ない→なさそう)。無くて つかうひといなさそう が 使う人衣なさそう に割れていた(3238)
        InflectionRule(readingSuffix: "なさそう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なさそうだ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なさそうです", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なさそうな", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なく", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ず", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 否定の並列(食べなかったり/食べなかったりする)。連文節の1ノード上限(12字)を超える
        // 食べたり食べなかったりする は 食べたり+食べなかったりする の2ノードで組む必要があり、
        // 後半が派生に無いと しなかった+利する に負ける(2757)
        InflectionRule(readingSuffix: "なかったり", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なかったりする", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なかったりした", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なかったりして", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なかったりします", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なかったら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 否定テ形(食べなくて/食べなくても)。願望否定テ(たくなくて)だけあって素の形が
        // 無かった(いかなくて→いか+なくて/凧なくて 等の断片合成に全長を取られる)
        InflectionRule(readingSuffix: "なくて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくても", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 否定仮定形(食べなければ/食べなければならない)。口語縮約(なきゃ/なくちゃ)だけあって
        // 標準形が欠けており、ねなければ→ね無ければ、たべなければ→候補なし になっていた
        // (ユーザ報告 2026-08-27)
        InflectionRule(readingSuffix: "なければ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なければならない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なければいけない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なけれ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 命令形+引用「って」(食べろって 等の口語)
        // 一段の命令形(食べろ/見ろ/起きろ)。命令+引用の ろって はあるのに素の ろ が無く、
        // たべろ は候補ゼロ、みろ→ミロ、おきろ→お帰路 になっていた(2026-08-27)。
        // ただし いる は除外(こんないろかなー→こんな居ろかなー と 色 を跨ぐ。
        // vowelStemImperativeDeniedBaseReadings)
        InflectionRule(readingSuffix: "ろ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "よ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ろって", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 「〜なくなる」(状態変化の否定): 食べなくなった/食べなくなったら 等
        InflectionRule(readingSuffix: "なくなる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくなった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくなったら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくなって", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくなります", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくなりました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくなりません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくなりませんでした", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくなれば", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくなり", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 関西弁・口語の否定縮約形(食べない→食べん, 食べなかった→食べんかった 等)
        InflectionRule(readingSuffix: "ん", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "んかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "んかったら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "んで", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 関西の打ち消し 〜へん/〜ひん(食べへん/見ひん/できへん。3726)
        InflectionRule(readingSuffix: "へん", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "へんかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ひん", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ひんかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 語幹 1 かなは伸ばして言う(見いひん/寝えへん/出えへん。3727)。語幹 1 かなだけ(Inflection 側のゲート)
        InflectionRule(readingSuffix: "いひん", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "いひんかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "えへん", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "えへんかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 「〜なくては/〜なければ」の口語縮約(食べなくちゃ, 食べなきゃ 等)
        InflectionRule(readingSuffix: "なくちゃ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なきゃ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくちゃいけない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なきゃいけない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なくちゃならない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なきゃならない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 関西方言の「〜ている→〜とる」縮約(食べとる, 食べとった 等)
        InflectionRule(readingSuffix: "とる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とって", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とったら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とらない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とらん", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とらなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とらんかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とります", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とりました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とりません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とれば", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 関西方言の「〜てしまった→〜てもうた」縮約(食べてもうた 等)
        InflectionRule(readingSuffix: "てもう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てもうた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てもうて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 同時進行の ながら(見ながら/食べながら)。連用形+ながら(2518)
        InflectionRule(readingSuffix: "ながら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 連用形+つつ/っこない/っぷり と、一段の 連用形+まい(考えつつ/負けまい/できっこない/食べっぷり)。形が無く、あるきつつ が ある気つつ、
        // まけまい が 負けマイ、できっこない が で吉根ない、たべっぷり が 他別府李 だった(小説の全文の検査 4112)。
        // 一段の まい/っこない/っぷり は語幹 2 かな以上(みまい=見舞い、いまい=今井 を跨がない。vowelStemLongStemOnlySuffixes)
        InflectionRule(readingSuffix: "つつ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "まい", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "っこない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "っぷり", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ましたら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ましょう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // ぞんざいな ましょ(ましょう の口語): つなぎましょ が 繋+ましょ(名詞+素通り)に割れていた(2735)
        InflectionRule(readingSuffix: "ましょ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なさい", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 連用形+なよ(やめなよ/食べなよ/行きなよ。軽い命令)。形が無く、くるまやめなよ が 車+已め+な+よ だった(4113、ユーザ報告)。
        // な だけの形(やめな/行きな)は 粋な/好きな/皆 を跨ぐので作らない
        InflectionRule(readingSuffix: "なよ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "なさいませ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たい", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たく", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たくて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たくない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たくなくて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たくなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たくありません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たければ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 願望+変化(食べたくなって 等。2647)
        InflectionRule(readingSuffix: "たくなる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たくなった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たくなって", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "そう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 連用形+たて(〜したばかり: 取れたて/生まれたて/出来たて/揚げたて)。辞書に無い動詞でも組めるよう
        // 一般則で供給する(ほりたて→掘りたて。ユーザ報告 3247)
        InflectionRule(readingSuffix: "たて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "そうだ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "そうな", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "そうに", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "そうで", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "そうもない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "そうにない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 様態そう の長音カジュアル表記(たべそー 等)。
        InflectionRule(readingSuffix: "そー", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "そーだ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "そーな", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "そーに", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "そーで", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "にくい", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "にくく", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "にくくない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "にくかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 補助形容詞の 様態そう(やりにくそう/食べにくそう)。にくい/にくく/にくかった は在るのに
        // にくそう だけ無く、1ノードで供給されないため連文節が 槍+にくそう に割れていた
        // (やりにくそう→槍にくそう。ユーザ報告 2870)
        InflectionRule(readingSuffix: "にくそう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 補助形容詞の さ名詞化(食べやすさ/見えにくさ)。やすい は在るのに やすさ が無く
        // うちやすさ→内安さ になっていた(ユーザー報告 2614)
        InflectionRule(readingSuffix: "にくさ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 補助形容詞 づらい(見づらい/食べづらい)。にくい は在るのに づらい の規則が無く、辞書に語として在る 書きづらい/読みづらい/
        // 分かりづらい しか出なかった(いいづらい に 言いづらい が無かった。4103、言い回しの検査)
        InflectionRule(readingSuffix: "づらい", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "づらく", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "づらくない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "づらくて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "づらかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "づらそう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "づらさ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "すぎ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "すぎる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "すぎない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "すぎなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "すぎて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "すぎた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 連用形+始める(補助動詞)。きはじめる で 着始める(着る)が出ず、カ変ペアの 来始める
        // だけになっていた(ユーザ指定 2658)。他の一段(食べ始める 等)も1ノードで供給される
        InflectionRule(readingSuffix: "はじめる", baseReadingSuffix: "る", outputCandidateSuffix: "始める", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめた", baseReadingSuffix: "る", outputCandidateSuffix: "始めた", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめて", baseReadingSuffix: "る", outputCandidateSuffix: "始めて", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめない", baseReadingSuffix: "る", outputCandidateSuffix: "始めない", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめなかった", baseReadingSuffix: "る", outputCandidateSuffix: "始めなかった", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめます", baseReadingSuffix: "る", outputCandidateSuffix: "始めます", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめました", baseReadingSuffix: "る", outputCandidateSuffix: "始めました", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめません", baseReadingSuffix: "る", outputCandidateSuffix: "始めません", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめたら", baseReadingSuffix: "る", outputCandidateSuffix: "始めたら", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめれば", baseReadingSuffix: "る", outputCandidateSuffix: "始めれば", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめると", baseReadingSuffix: "る", outputCandidateSuffix: "始めると", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめてる", baseReadingSuffix: "る", outputCandidateSuffix: "始めてる", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめている", baseReadingSuffix: "る", outputCandidateSuffix: "始めている", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "はじめてから", baseReadingSuffix: "る", outputCandidateSuffix: "始めてから", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "すぎます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "すぎました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "すぎません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "すぎれば", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "て", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てある", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てくる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てきた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てきて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てこない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てこなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てきます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てきました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てきません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てきちゃう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てきちゃった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てきちゃって", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 〜てろ(〜ていろ の縮約の命令。見てろ/待ってろ/じっとしてろ)。てる はあるのに てろ が無く、じっとしてろ が じっとしテロ だった
        // (小説のひらがなだけの断片の検査 4111)
        InflectionRule(readingSuffix: "てろ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ている", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 仮定の縮約 〜てれば(着てれば=着ていれば)。五段は teForm+れば で既存、
        // 一段とカ変が欠けていた(きてれば→木てれば。ユーザ報告 2649)
        InflectionRule(readingSuffix: "てれば", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていれば", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 過去仮定の縮約(疲れてたら=疲れていたら)。五段の teForm + たら と同じ(2407)。一段には無く、つかれてたら が
        // 着かれてたら(着く の受身)になっていた(4094、一括チェック)
        InflectionRule(readingSuffix: "てたら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていたら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 〜てた/〜ていた の派生「〜てたり/〜ていたり」(食べてたり, 食べていたりする 等)
        InflectionRule(readingSuffix: "てたり", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てたりする", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てたりしない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てたりしなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てたりします", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てたりしました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てたりしません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていたり", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていたりする", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていたりしない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていたりしなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていたりします", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていたりしました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていたりしません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ています", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ていません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ておく", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ておいた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ておいて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ておかない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ておかなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ておきます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ておきました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ておきません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とく", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "といた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "といて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とけば", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とけ", baseReadingSuffix: "る", allowedClasses: .vowelStem),   // 命令形 やめとけ(3638、ユーザ報告)
        InflectionRule(readingSuffix: "とかない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とかなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 〜ておかなきゃ/〜とかなきゃ(見とかなきゃ/決めとかなきゃ。五段の teOkuInflectionSuffixes と対。4018)
        InflectionRule(readingSuffix: "ておかなきゃ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ておかなくちゃ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ておかなければ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とかなきゃ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とかなくちゃ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "とかなければ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ときます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ときました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ときません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみたい", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみたく", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみたくて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみたくない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみたくなくて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみたくなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみたくありません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみたかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てみたければ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てしまう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てしまわない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てしまわなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てしまいます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てしまいました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てしまい", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 〜てしまったり(並列の たり。やめてしまったり が やめてしまった李 だった。4113)
        InflectionRule(readingSuffix: "てしまったり", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てしまいません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てしまった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "てしまって", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ちゃう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ちゃわない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ちゃわなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ちゃいます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ちゃいました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ちゃいません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ちゃった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ちゃって", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ちゃおう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ちゃ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "かた", baseReadingSuffix: "る", outputCandidateSuffix: "方", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "た", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たり", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりする", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりしない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりしなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 〜たりしなかったりする(食べたり食べなかったりする)。たり+し+なかった+り+する の
        // 断片連鎖は しなかったり が派生に無く、しなかった+利する に負けていた(2757)
        InflectionRule(readingSuffix: "たりしなかったりする", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりしなかったりした", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりしなかったりして", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりしなかったりします", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりします", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりしますか", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりしました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりしません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりしませんか", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "たりするのですか", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "よう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 意志形+口語の引用促音(買ってみよっと/たべようっと)。よっと/ようっと で終わる読みは
        // 語彙が無く候補ゼロになっていた(かってみよっと、2534)。よう と同じ基底(る)から生成する
        InflectionRule(readingSuffix: "よっと", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "ようっと", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "れば", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 受身+ん(口語の否定縮約: 食べられん/見られん)
        InflectionRule(readingSuffix: "られん", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 受身・可能の過去/丁寧/仮定(変えられます/食べられた/見られれば)。五段(帰られます)と使役受身(させられます)には
        // あるのに一段だけ無く、あじをかえられます が 変えられ+ます の 2 ノードに割れて 味を帰られます に負けていた(3777、ユーザ報告)。
        // たべられます は候補が空だった
        InflectionRule(readingSuffix: "られた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られたら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られれば", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られませんでした", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 受身+てくる アスペクト連鎖(見られてくる/食べられてきます 等)。
        InflectionRule(readingSuffix: "られてくる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られてきた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られてきて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られてきます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られてきました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 受身+たい 願望連鎖(見られたくない/食べられたかった 等)。プレーン語幹の たい 系
        // (readingSuffix: たくない)はあるが受身を挟む形が未定義で、おくられたくないね→
        // 置く+られたくない(かな断片合成)等に全長を取られる。
        InflectionRule(readingSuffix: "られたい", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られたく", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られたくない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られたくなくて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られたくなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られたかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "られたければ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させてる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させている", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させてた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させていた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させたら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させたり", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させれば", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させよう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させませんでした", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させなさい", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させたい", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させたく", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させたくない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させたかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させられる", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させられない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させられなかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させられた", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させられて", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させられたら", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させられれば", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させられます", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させられました", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "させられません", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "やすい", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "やすく", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "やすくない", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "やすかった", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "やすそう", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "やすさ", baseReadingSuffix: "る", allowedClasses: .vowelStem),
        // 「〜やすい」の漢字「易い」候補(食べ易い 等)
        InflectionRule(readingSuffix: "やすい", baseReadingSuffix: "る", outputCandidateSuffix: "易い", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "やすく", baseReadingSuffix: "る", outputCandidateSuffix: "易く", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "やすくない", baseReadingSuffix: "る", outputCandidateSuffix: "易くない", allowedClasses: .vowelStem),
        InflectionRule(readingSuffix: "やすかった", baseReadingSuffix: "る", outputCandidateSuffix: "易かった", allowedClasses: .vowelStem)
    ] }

    // 五段の裸の連用形ルール(iForm 単独)の識別キー(iForm\t辞書形語尾)。derivedCandidates の語幹長ゲート用
    static let consonantStemBareContinuativeRuleKeys: Set<String> = Set(consonantStemPatterns.map { $0.iForm + "\t" + $0.dictionaryEnding })
    static let consonantStemBareContinuativeMinimumStemLength = 3
    // 一段の裸の連用形(語幹)ルール。単文節の順位付け用(collectDerivedCandidates 参照。3251)
    static let vowelStemBareContinuativeRule = InflectionRule(readingSuffix: "", baseReadingSuffix: "る", allowedClasses: .vowelStem)
    // 裸の連用形ルールを iForm の末尾かなで引く(単文節の順位付け用。collectDerivedCandidates 参照)
    static let consonantStemBareContinuativeRuleByTail: [Character: InflectionRule] = Dictionary(
        uniqueKeysWithValues: consonantStemPatterns.map {
            (Character($0.iForm), InflectionRule(readingSuffix: $0.iForm, baseReadingSuffix: $0.dictionaryEnding, allowedClasses: $0.classBit))
        }
    )

    static let consonantStemPatterns: [ConsonantStemPattern] = [
        ConsonantStemPattern(dictionaryEnding: "う", inflectionClass: InflectionClass.consonantStemU, aForm: "わ", iForm: "い", eForm: "え", oForm: "お", teForm: "って", taForm: "った"),
        ConsonantStemPattern(dictionaryEnding: "く", inflectionClass: InflectionClass.consonantStemKu, aForm: "か", iForm: "き", eForm: "け", oForm: "こ", teForm: "いて", taForm: "いた"),
        ConsonantStemPattern(dictionaryEnding: "ぐ", inflectionClass: InflectionClass.consonantStemGu, aForm: "が", iForm: "ぎ", eForm: "げ", oForm: "ご", teForm: "いで", taForm: "いだ"),
        ConsonantStemPattern(dictionaryEnding: "す", inflectionClass: InflectionClass.consonantStemSu, aForm: "さ", iForm: "し", eForm: "せ", oForm: "そ", teForm: "して", taForm: "した"),
        ConsonantStemPattern(dictionaryEnding: "つ", inflectionClass: InflectionClass.consonantStemTsu, aForm: "た", iForm: "ち", eForm: "て", oForm: "と", teForm: "って", taForm: "った"),
        ConsonantStemPattern(dictionaryEnding: "ぬ", inflectionClass: InflectionClass.consonantStemNu, aForm: "な", iForm: "に", eForm: "ね", oForm: "の", teForm: "んで", taForm: "んだ"),
        ConsonantStemPattern(dictionaryEnding: "ぶ", inflectionClass: InflectionClass.consonantStemBu, aForm: "ば", iForm: "び", eForm: "べ", oForm: "ぼ", teForm: "んで", taForm: "んだ"),
        ConsonantStemPattern(dictionaryEnding: "む", inflectionClass: InflectionClass.consonantStemMu, aForm: "ま", iForm: "み", eForm: "め", oForm: "も", teForm: "んで", taForm: "んだ"),
        ConsonantStemPattern(dictionaryEnding: "る", inflectionClass: InflectionClass.consonantStemRu, aForm: "ら", iForm: "り", eForm: "れ", oForm: "ろ", teForm: "って", taForm: "った")
    ]

    static func teShimauInflectionSuffixes(for teForm: String) -> [String] {
        guard !teForm.isEmpty else {
            return []
        }

        var suffixes = [
            teForm + "しまう",
            teForm + "しまわない",
            teForm + "しまわなかった",
            teForm + "しまいます",
            teForm + "しまいました",
            teForm + "しまい",
            teForm + "しまったり",
            teForm + "しまいません",
            teForm + "しまった",
            teForm + "しまって",
            // 意向形(使ってしまおう)。縮約側の ちゃおう/じゃおう と対
            teForm + "しまおう"
        ]
        suffixes.append(contentsOf: taiAdjectiveFamilyInflectionSuffixes(for: teForm + "しまい"))
        suffixes.append(contentsOf: taRiSuruInflectionSuffixes(for: teForm + "しまった"))

        if teForm.hasSuffix("て") {
            let contractionStem = String(teForm.dropLast())
            suffixes.append(contractionStem + "ちゃ")
            suffixes.append(contractionStem + "ちゃう")
            suffixes.append(contractionStem + "ちゃわない")
            suffixes.append(contractionStem + "ちゃわなかった")
            suffixes.append(contractionStem + "ちゃいます")
            suffixes.append(contractionStem + "ちゃいました")
            suffixes.append(contractionStem + "ちゃいません")
            suffixes.append(contractionStem + "ちゃった")
            suffixes.append(contractionStem + "ちゃって")
            // 縮約意向形(使っちゃおう=使ってしまおう)
            suffixes.append(contractionStem + "ちゃおう")
            suffixes.append(contentsOf: taiAdjectiveFamilyInflectionSuffixes(for: contractionStem + "ちゃい"))
            suffixes.append(contentsOf: taRiSuruInflectionSuffixes(for: contractionStem + "ちゃった"))
        } else if teForm.hasSuffix("で") {
            let contractionStem = String(teForm.dropLast())
            suffixes.append(contractionStem + "じゃ")
            suffixes.append(contractionStem + "じゃう")
            suffixes.append(contractionStem + "じゃわない")
            suffixes.append(contractionStem + "じゃわなかった")
            suffixes.append(contractionStem + "じゃいます")
            suffixes.append(contractionStem + "じゃいました")
            suffixes.append(contractionStem + "じゃいません")
            suffixes.append(contractionStem + "じゃった")
            suffixes.append(contractionStem + "じゃって")
            // 縮約意向形(読んじゃおう=読んでしまおう)
            suffixes.append(contractionStem + "じゃおう")
            suffixes.append(contentsOf: taiAdjectiveFamilyInflectionSuffixes(for: contractionStem + "じゃい"))
            suffixes.append(contentsOf: taRiSuruInflectionSuffixes(for: contractionStem + "じゃった"))
        }

        // 関西方言の「〜てしまった→〜てもうた」縮約
        // 「しまう→もう/まう」(食べてしまう→食べてもう/食べてまう, 食べてしまった→食べてもうた/食べてまった)
        suffixes.append(teForm + "もう")
        suffixes.append(teForm + "もうた")
        suffixes.append(teForm + "もうて")
        suffixes.append(teForm + "もうたら")
        suffixes.append(teForm + "もわない")
        suffixes.append(teForm + "まう")
        suffixes.append(teForm + "まった")
        suffixes.append(teForm + "まって")
        suffixes.append(teForm + "まったら")
        suffixes.append(teForm + "まわない")
        suffixes.append(contentsOf: taRiSuruInflectionSuffixes(for: teForm + "もうた"))
        suffixes.append(contentsOf: taRiSuruInflectionSuffixes(for: teForm + "まった"))

        return suffixes
    }

    static func teIruContractionInflectionSuffixes(for teForm: String) -> [String] {
        // 関西方言の「〜ている→〜とる」(〜でいる→〜どる)縮約
        // 「いる→おる」+ 音便で「と/ど」に変化
        guard !teForm.isEmpty else {
            return []
        }
        let lastChar = teForm.last!
        let stem = String(teForm.dropLast())
        let baseSyllable: String
        if lastChar == "て" {
            baseSyllable = "と"
        } else if lastChar == "で" {
            baseSyllable = "ど"
        } else {
            return []
        }

        let endings = [
            "る", "った", "って", "ったら",
            "らない", "らん", "らなかった", "らんかった",
            "ります", "りました", "りません",
            "れば", "ろう", "れ"
        ]
        var suffixes = endings.map { stem + baseSyllable + $0 }
        suffixes.append(contentsOf: taRiSuruInflectionSuffixes(for: stem + baseSyllable + "った"))
        return suffixes
    }

    static func consonantStemCausativeInflectionSuffixes(for aForm: String) -> [String] {
        // 五段の使役・使役受身。「〜せる」「〜させられる」は一段動詞として活用する。
        // 例: 書く → 書かせる/書かせた/書かせて/書かせられた 等
        guard !aForm.isEmpty else {
            return []
        }

        let causativeStem = aForm + "せ"
        let causativePassiveStem = aForm + "せられ"

        let oneDanEndings = [
            "る", "ない", "なかった",
            "た", "たら", "たり", "て",
            "れば", "よう",
            // 命令形(飲ませろ/飲ませよ)。一段化した使役の命令。
            "ろ", "よ", "ろって", "よって",
            "ます", "ました", "ません", "ませんでした",
            "なさい",
            "たい", "たく", "たくない", "たくなくて", "たくなかった", "たかった", "たければ"
        ]

        var suffixes = oneDanEndings.flatMap { ending in
            [causativeStem + ending, causativePassiveStem + ending]
        }
        suffixes.append(contentsOf: taRiSuruInflectionSuffixes(for: causativeStem + "た"))
        suffixes.append(contentsOf: taRiSuruInflectionSuffixes(for: causativePassiveStem + "た"))
        return suffixes
    }

    static func teOkuInflectionSuffixes(for teForm: String) -> [String] {
        guard !teForm.isEmpty else {
            return []
        }

        var suffixes = [
            teForm + "おく",
            teForm + "おいた",
            teForm + "おいて",
            teForm + "おかない",
            teForm + "おかなかった",
            teForm + "おきます",
            teForm + "おきました",
            teForm + "おきません",
            // 仮定形(言っておけば/読んでおけば)。縮約側の とけば/どけば と対
            teForm + "おけば",
            // 〜しておかなければ の口語(知っておかなきゃ/知っとかなきゃ。4018、ユーザ報告: しっとかなきゃ が 嫉妬かなきゃ)
            teForm + "おかなきゃ",
            teForm + "おかなくちゃ",
            teForm + "おかなければ"
        ]
        suffixes.append(contentsOf: taiAdjectiveFamilyInflectionSuffixes(for: teForm + "おき"))

        if teForm.hasSuffix("て") {
            let contractionStem = String(teForm.dropLast())
            suffixes.append(contractionStem + "とく")
            suffixes.append(contractionStem + "といた")
            suffixes.append(contractionStem + "といて")
            suffixes.append(contractionStem + "とかない")
            suffixes.append(contractionStem + "とかなかった")
            suffixes.append(contractionStem + "ときます")
            suffixes.append(contractionStem + "ときました")
            suffixes.append(contractionStem + "ときません")
            // 縮約仮定形(言っとけば=言っておけば)と命令形(言っとけ)。命令形は 解け との衝突を避けて外していたが、
            // やめとけ が 已め+解け の合成になっていた(3638、ユーザ報告)
            suffixes.append(contractionStem + "とけば")
            suffixes.append(contractionStem + "とけ")
            suffixes.append(contractionStem + "とかなきゃ")
            suffixes.append(contractionStem + "とかなくちゃ")
            suffixes.append(contractionStem + "とかなければ")
            suffixes.append(contentsOf: taiAdjectiveFamilyInflectionSuffixes(for: contractionStem + "とき"))
        } else if teForm.hasSuffix("で") {
            let contractionStem = String(teForm.dropLast())
            suffixes.append(contractionStem + "どく")
            suffixes.append(contractionStem + "どいた")
            suffixes.append(contractionStem + "どいて")
            suffixes.append(contractionStem + "どかない")
            suffixes.append(contractionStem + "どかなかった")
            suffixes.append(contractionStem + "どきます")
            suffixes.append(contractionStem + "どきました")
            suffixes.append(contractionStem + "どきません")
            // 縮約仮定形(読んどけば=読んでおけば)と命令形(読んどけ)
            suffixes.append(contractionStem + "どけば")
            suffixes.append(contractionStem + "どけ")
            suffixes.append(contractionStem + "どかなきゃ")
            suffixes.append(contractionStem + "どかなくちゃ")
            suffixes.append(contractionStem + "どかなければ")
            suffixes.append(contentsOf: taiAdjectiveFamilyInflectionSuffixes(for: contractionStem + "どき"))
        }

        return suffixes
    }

    static func taiAdjectiveFamilyInflectionSuffixes(for iStem: String) -> [String] {
        guard !iStem.isEmpty else {
            return []
        }

        return [
            iStem + "たい",
            iStem + "たく",
            iStem + "たくて",
            iStem + "たくない",
            iStem + "たくなくて",
            iStem + "たくなかった",
            iStem + "たくありません",
            iStem + "たかった",
            iStem + "たければ",
            // 願望+変化(食いたくなって/読みたくなる 等)。単一スパンの供給が無いと
            // 連文節で 悔いたく(7200)+なって(7200)=2スパンが 句+痛くなって(BOS bigram
            // 持ち)に僅差で跨がれ、食いたくなって が候補から消えていた(2647)
            iStem + "たくなる",
            iStem + "たくなった",
            iStem + "たくなって"
        ]
    }

    static func teMiruInflectionSuffixes(for teForm: String) -> [String] {
        guard !teForm.isEmpty else {
            return []
        }

        return [
            teForm + "みる",
            teForm + "みよう",
            // 意志形+口語の引用促音(買ってみよっと/やってみようっと。2534)
            teForm + "みよっと",
            teForm + "みようっと",
            teForm + "みましょう",
            teForm + "みるか",
            teForm + "みた",
            teForm + "みたら",
            teForm + "みれば",
            teForm + "みて",
            teForm + "みない",
            teForm + "みなかった",
            teForm + "みます",
            teForm + "みました",
            teForm + "みません"
        ] + taiAdjectiveFamilyInflectionSuffixes(for: teForm + "み")
    }

    static func teAruInflectionSuffixes(for teForm: String) -> [String] {
        guard !teForm.isEmpty else {
            return []
        }

        return [
            teForm + "ある",
            teForm + "あった"
        ]
    }

    static func teKuruInflectionSuffixes(for teForm: String) -> [String] {
        guard !teForm.isEmpty else {
            return []
        }

        return [
            teForm + "くる",
            teForm + "きた",
            teForm + "きて",
            teForm + "こない",
            teForm + "こなかった",
            teForm + "きます",
            teForm + "きました",
            teForm + "きません"
        ] + taiAdjectiveFamilyInflectionSuffixes(for: teForm + "き")
    }

    static func teIkuInflectionSuffixes(for teForm: String) -> [String] {
        guard !teForm.isEmpty else {
            return []
        }

        return [
            teForm + "いく",
            teForm + "く",
            teForm + "け",
            teForm + "いった",
            teForm + "いって",
            teForm + "いかない",
            teForm + "いかなかった",
            teForm + "いきます",
            teForm + "いきました",
            teForm + "いきません",
            teForm + "って"
        ] + taiAdjectiveFamilyInflectionSuffixes(for: teForm + "いき")
    }

    static func taiGaruInflectionSuffixes(for iForm: String) -> [String] {
        guard !iForm.isEmpty else {
            return []
        }

        return [
            iForm + "たがる",
            iForm + "たがった",
            iForm + "たがって",
            iForm + "たがらない",
            iForm + "たがらなかった",
            iForm + "たがります",
            iForm + "たがりました",
            iForm + "たがりません"
        ]
    }

    static func makuInflectionSuffixes(for continuativeForm: String) -> [String] {
        guard !continuativeForm.isEmpty else {
            return []
        }

        return [
            continuativeForm + "まくる",
            continuativeForm + "まくらない",
            continuativeForm + "まくらなかった",
            continuativeForm + "まくり",
            continuativeForm + "まくります",
            continuativeForm + "まくりました",
            continuativeForm + "まくりません",
            continuativeForm + "まくれ",
            continuativeForm + "まくれば",
            continuativeForm + "まくろう",
            continuativeForm + "まくった",
            continuativeForm + "まくって"
        ]
    }

    // 受け身(がられる)・使役(がらせる)・ます形・仮定・意志も足す(3723、ユーザ報告: かわいがられる が 河合がられる。
    // めいわくがられる は 迷惑+が+られる の組み立てがたまたま同じ文字列になっていただけ)。名詞の 嫌がらせ は辞書語なので がらせ 単独は入れない
    static let adjectiveGaruInflectionForms: [(readingSuffix: String, outputSuffix: String)] = [
        ("がらなかった", "がらなかった"),
        ("がられない", "がられない"),
        ("がりました", "がりました"),
        ("がりません", "がりません"),
        ("がります", "がります"),
        ("がらない", "がらない"),
        ("がられる", "がられる"),
        ("がられた", "がられた"),
        ("がられて", "がられて"),
        ("がらせる", "がらせる"),
        ("がらせた", "がらせた"),
        ("がらせて", "がらせて"),
        ("がられ", "がられ"),
        ("がらず", "がらず"),
        ("がれば", "がれば"),
        ("がろう", "がろう"),
        // 様態の そう(欲しがりそう/寒がりそう)。無いと 欲しがり+そう に割れ、文頭の ほしがりそう が 星が理想 に負けた(4001)
        ("がりそう", "がりそう"),
        ("がり", "がり"),
        ("がった", "がった"),
        ("がって", "がって"),
        ("がる", "がる")
    ]

    static func taRiSuruInflectionSuffixes(for taForm: String) -> [String] {
        guard !taForm.isEmpty else {
            return []
        }

        let tari = taForm + "り"

        return [
            tari,
            tari + "する",
            tari + "しない",
            tari + "しなかった",
            tari + "します",
            tari + "しますか",
            tari + "しました",
            tari + "しません",
            tari + "しませんか",
            tari + "するのですか"
        ]
    }

    static func teAspectInflectionSuffixes(for teForm: String) -> [String] {
        guard !teForm.isEmpty else {
            return []
        }

        var suffixes: [String] = [
            teForm,
            teForm + "る",
            teForm + "ろ",
            teForm + "いる",
            teForm + "て",
            teForm + "いて",
            teForm + "た",
            teForm + "いた",
            teForm + "ない",
            teForm + "いない",
            teForm + "なかった",
            teForm + "いなかった",
            teForm + "ます",
            teForm + "います",
            teForm + "ました",
            teForm + "いました",
            teForm + "ません",
            teForm + "いません",
            // 仮定の縮約(使ってれば=使っていれば)。無いと れば 単独区間が word_costs の
            // レバ(肝)しか持たず、使って+レバ の誤合成が先頭化する(2406)
            teForm + "れば",
            teForm + "いれば",
            // 過去仮定の縮約(経ってたら=経っていたら)。無いと ら 単独区間が 等(ら)に化けて
            // 経ってた+等 の誤合成が先頭化する(2407)
            teForm + "たら",
            teForm + "いたら"
        ]
        suffixes.append(contentsOf: taiAdjectiveFamilyInflectionSuffixes(for: teForm + "い"))
        suffixes.append(contentsOf: taiAdjectiveFamilyInflectionSuffixes(for: teForm))
        // 〜てた(=ていた)/〜ていた の派生「〜てたり/〜ていたり/〜てたりする/〜ていたりする」等
        suffixes.append(contentsOf: taRiSuruInflectionSuffixes(for: teForm + "た"))
        suffixes.append(contentsOf: taRiSuruInflectionSuffixes(for: teForm + "いた"))
        return suffixes
    }

    private static func makeConsonantStemInflectionRules() -> [InflectionRule] {
        var rules: [InflectionRule] = []

        for pattern in consonantStemPatterns {
            let passiveTeForm = pattern.aForm + "れて"

            var suffixes = [
                pattern.aForm + "ない",
                // 否定のくだけた形(使わねえ/知らねえ/行かねえ)。一段は 連用形+ねえ(食べねえ)で出るが、五段は未然形の供給が無く
                // 塚輪ねえ/都川ねえ だった(4224、ユーザ報告)
                pattern.aForm + "ねえ",
                // 否定の様態(使わなさそう。一段側のコメント参照。3238)
                pattern.aForm + "なさそう",
                pattern.aForm + "なさそうだ",
                pattern.aForm + "なさそうです",
                pattern.aForm + "なさそうな",
                // 否定の連用形(わからなく/行かなく。〜なくなる 系はあるが素の なく が欠けていた)
                pattern.aForm + "なく",
                pattern.aForm + "なかった",
                pattern.aForm + "なかったら",
                // 否定の並列(行かなかったり/行かなかったりする。一段側のコメント参照)
                pattern.aForm + "なかったり",
                pattern.aForm + "なかったりする",
                pattern.aForm + "なかったりした",
                pattern.aForm + "なかったりして",
                pattern.aForm + "なかったりします",
                // 否定テ形(行かなくて/行かなくても)
                pattern.aForm + "なくて",
                pattern.aForm + "なくても",
                // 否定仮定形(行かなければ 等。標準形が欠けていた。2026-08-27)
                pattern.aForm + "なければ",
                pattern.aForm + "なければならない",
                pattern.aForm + "なければいけない",
                pattern.aForm + "なけれ",
                // 命令形+引用「って」(払えって/待てって 等の口語)
                pattern.eForm + "って",
                // 「〜なくなる」(状態変化の否定): 使わなくなった/使わなくなったら 等
                pattern.aForm + "なくなる",
                pattern.aForm + "なくなった",
                pattern.aForm + "なくなったら",
                pattern.aForm + "なくなって",
                pattern.aForm + "なくなります",
                pattern.aForm + "なくなりました",
                pattern.aForm + "なくなりません",
                pattern.aForm + "なくなりませんでした",
                pattern.aForm + "なくなれば",
                pattern.aForm + "なくなり",
                // 「〜なくては/〜なければ」の口語縮約(知らなくちゃ, 知らなきゃ 等)
                pattern.aForm + "なくちゃ",
                pattern.aForm + "なきゃ",
                pattern.aForm + "なくちゃいけない",
                pattern.aForm + "なきゃいけない",
                pattern.aForm + "なくちゃならない",
                pattern.aForm + "なきゃならない",
                pattern.aForm + "ねば",
                pattern.aForm + "ず",
                pattern.aForm + "れる",
                pattern.aForm + "れない",
                pattern.aForm + "れた",
                pattern.aForm + "れ",
                // 受身「〜れる」は一段活用なので、条件形・否定過去・丁寧・意志形も派生させる。
                // (書かれた はあるのに 書かれたら が無い、等の穴を塞ぐ)
                pattern.aForm + "れたら",
                pattern.aForm + "れれば",
                pattern.aForm + "れなかった",
                pattern.aForm + "れなかったら",
                pattern.aForm + "れます",
                pattern.aForm + "れました",
                pattern.aForm + "れません",
                pattern.aForm + "れよう",
                pattern.aForm + "れたり",
                // 受身+てくる アスペクト連鎖(送られてくる/送られてきます 等)。未定義だと
                // 奥+られてきます(られる基底のかな合成)等の断片に全長を取られる。
                pattern.aForm + "れてくる",
                pattern.aForm + "れてきた",
                pattern.aForm + "れてきて",
                pattern.aForm + "れてきます",
                pattern.aForm + "れてきました",
                // 受身+たい 願望連鎖(送られたくない/言われたかった 等)。
                pattern.aForm + "れたい",
                pattern.aForm + "れたく",
                pattern.aForm + "れたくない",
                pattern.aForm + "れたくなくて",
                pattern.aForm + "れたくなかった",
                pattern.aForm + "れたかった",
                pattern.aForm + "れたければ",
                // 受身+ん(口語の否定縮約: 送られん/言われん)
                pattern.aForm + "れん",
                // 同時進行の ながら(書きながら/聞きながら。2518)
                pattern.iForm + "ながら",
                // 連用形+つつ/っこない/っぷり(歩きつつ/わかりっこない/飲みっぷり。4112)
                pattern.iForm + "つつ",
                pattern.iForm + "っこない",
                pattern.iForm + "っぷり",
                pattern.iForm + "ます",
                pattern.iForm + "ました",
                // 丁寧の仮定(ありましたら/できましたら。ありましたら が 有馬+したら に割れていた。4092、ユーザ報告)
                pattern.iForm + "ましたら",
                pattern.iForm + "ません",
                pattern.iForm + "ましょう",
                pattern.iForm + "ましょ",
                pattern.iForm + "なさい",
                pattern.iForm + "なよ",
                pattern.iForm + "なさいませ",
                // くだけた勧め(行きなよ/飲みなよ/休みなよ)。無いと いきなよ が 粋なよ、もっていきなよ が もって粋なよ、
                // のみなよ が の皆よ だった(4103、言い回しの検査)
                pattern.iForm + "なよ",
                pattern.iForm + "たい",
                pattern.iForm + "たく",
                pattern.iForm + "たくて",
                pattern.iForm + "たくない",
                pattern.iForm + "たくなくて",
                pattern.iForm + "たくなかった",
                pattern.iForm + "たくありません",
                pattern.iForm + "たかった",
                pattern.iForm + "たければ",
                // 願望+変化(食いたくなって 等。単一スパン供給が無いと連文節で
                // 句+痛くなって に跨がれる。2647)
                pattern.iForm + "たくなる",
                pattern.iForm + "たくなった",
                pattern.iForm + "たくなって",
                pattern.iForm + "そう",
                // 連用形+たて(掘りたて/焼きたて/搾りたて/炊きたて。一段側のコメント参照。3247)
                pattern.iForm + "たて",
                // 裸の連用形(誘い出し/思い出し/引き出し)。Sudachi は 〜出す の動詞を 146 語持つが 連用形の名詞は
                // 一部しか無く、さそいだし が さ+削いだ+し の合成に負けていた(ユーザ報告 3250)。
                // 短い名詞(貸し/切り/話し)を派生で汚さないよう、語幹 3 かな以上・辞書語無しに限る(derivedCandidates のゲート)
                pattern.iForm,
                pattern.iForm + "そうだ",
                pattern.iForm + "そうな",
                pattern.iForm + "そうに",
                pattern.iForm + "そうで",
                pattern.iForm + "そうもない",
                pattern.iForm + "そうにない",
                pattern.iForm + "そー",
                pattern.iForm + "そーだ",
                pattern.iForm + "そーな",
                pattern.iForm + "そーに",
                pattern.iForm + "そーで",
                pattern.iForm + "にくい",
                // 補助形容詞の 様態そう(やりにくそう。2870。一段側と対)
                pattern.iForm + "にくそう",
                pattern.iForm + "やすそう",
                pattern.iForm + "にくく",
                pattern.iForm + "にくくない",
                pattern.iForm + "にくかった",
                pattern.iForm + "にくさ",
                // 補助形容詞 づらい(言いづらい/行きづらい。一段側のコメント参照。4103)
                pattern.iForm + "づらい",
                pattern.iForm + "づらく",
                pattern.iForm + "づらくない",
                pattern.iForm + "づらくて",
                pattern.iForm + "づらかった",
                pattern.iForm + "づらそう",
                pattern.iForm + "づらさ",
                pattern.iForm + "やすい",
                pattern.iForm + "やすく",
                pattern.iForm + "やすくない",
                pattern.iForm + "やすかった",
                pattern.iForm + "やすさ",
                pattern.iForm + "すぎ",
                pattern.iForm + "すぎる",
                pattern.iForm + "すぎない",
                pattern.iForm + "すぎなかった",
                pattern.iForm + "すぎて",
                pattern.iForm + "すぎた",
                pattern.iForm + "すぎます",
                pattern.iForm + "すぎました",
                pattern.iForm + "すぎません",
                pattern.iForm + "すぎれば",
                pattern.eForm,
                pattern.eForm + "ば",
                pattern.oForm + "う",
                // 意志形+口語の引用促音(読もっと/書こっと/行こっと、読もうっと)。一段(食べよっと)と サ変(しよっと)にはあったが、
                // 五段に無く よもっと がかなのまま、かこっと/いこっと は候補なし だった(4109、ユーザ報告)
                pattern.oForm + "っと",
                pattern.oForm + "うっと",
                pattern.taForm,
                pattern.taForm + "ら"
            ]

            // 関西弁・口語の否定縮約形(知らない→知らん, 知らなかった→知らんかった 等)。
            // 五段す(aForm=さ)だけは除外 — 託さん/托さん/話さん が敬称「さん」と衝突し、
            // たくさん→託さん のように日常入力を邪魔する(方言形の損失より害が大きい。2462)
            // 「〜んで」(否定の連用: 選らんで=選らないで)は関西でも「ん」以外の形では稀で、
            // 稀な動詞(選る/彫る=える)と組んで 選らんで/彫らんで を えらんで の候補に混ぜていた
            // (ユーザ報告 2721)ため供給しない。ん/んかった/んかったら は残す
            if pattern.inflectionClass != InflectionClass.consonantStemSu {
                suffixes.append(contentsOf: [
                    pattern.aForm + "ん",
                    pattern.aForm + "んかった",
                    pattern.aForm + "んかったら"
                ])
            }
            // 関西の打ち消し 〜へん(行かへん/分からへん/知らへん。3726、ユーザ報告: いかへん が イカ変、わからへん が わから変)。
            // さへん は 敬称 さん と衝突しないので 五段す も含める
            suffixes.append(contentsOf: [
                pattern.aForm + "へん",
                pattern.aForm + "へんかった",
                pattern.aForm + "へんかったら"
            ])
            // 五段ら行の口語縮約「らない→んない」(わからない→わかんない、変わらない→変わんない、
            // つまらない→つまんない、やらない→やんない)。無いと かわんない が 買わん+ない の
            // 2 ノードにしか組めず 保母買わんない/ほぼ買わんない になる(ユーザ報告 2887)。
            // ら行だけの縮約なので pattern.aForm(ら)を ん に置き換えた形を足す
            if pattern.inflectionClass == InflectionClass.consonantStemRu {
                suffixes.append(contentsOf: [
                    "んない",
                    "んねえ",
                    "んなかった",
                    "んなくて",
                    "んなくちゃ",
                    "んなきゃ",
                    "んなければ"
                ])
            }

            suffixes.append(contentsOf: KanaKanjiConverter.taRiSuruInflectionSuffixes(for: pattern.taForm))
            suffixes.append(contentsOf: KanaKanjiConverter.taiGaruInflectionSuffixes(for: pattern.iForm))
            suffixes.append(contentsOf: KanaKanjiConverter.makuInflectionSuffixes(for: pattern.iForm))
            suffixes.append(contentsOf: KanaKanjiConverter.teAspectInflectionSuffixes(for: pattern.teForm))
            suffixes.append(contentsOf: KanaKanjiConverter.teAspectInflectionSuffixes(for: passiveTeForm))
            suffixes.append(contentsOf: KanaKanjiConverter.consonantStemCausativeInflectionSuffixes(for: pattern.aForm))
            // 使役/使役受身の te-aspect 派生(書かせている, 書かせていた, 書かせられている 等)
            suffixes.append(contentsOf: KanaKanjiConverter.teAspectInflectionSuffixes(for: pattern.aForm + "せて"))
            suffixes.append(contentsOf: KanaKanjiConverter.teAspectInflectionSuffixes(for: pattern.aForm + "せられて"))
            suffixes.append(contentsOf: KanaKanjiConverter.teAruInflectionSuffixes(for: pattern.teForm))
            suffixes.append(contentsOf: KanaKanjiConverter.teKuruInflectionSuffixes(for: pattern.teForm))
            suffixes.append(contentsOf: KanaKanjiConverter.teIkuInflectionSuffixes(for: pattern.teForm))
            suffixes.append(contentsOf: KanaKanjiConverter.teOkuInflectionSuffixes(for: pattern.teForm))
            suffixes.append(contentsOf: KanaKanjiConverter.teMiruInflectionSuffixes(for: pattern.teForm))
            suffixes.append(contentsOf: KanaKanjiConverter.teShimauInflectionSuffixes(for: pattern.teForm))
            suffixes.append(contentsOf: KanaKanjiConverter.teIruContractionInflectionSuffixes(for: pattern.teForm))

            for suffix in suffixes {
                rules.append(
                    InflectionRule(
                        readingSuffix: suffix,
                        baseReadingSuffix: pattern.dictionaryEnding,
                        allowedClasses: pattern.classBit
                    )
                )
            }

            rules.append(
                InflectionRule(
                    readingSuffix: pattern.iForm + "かた",
                    baseReadingSuffix: pattern.dictionaryEnding,
                    outputCandidateSuffix: pattern.iForm + "方",
                    allowedClasses: pattern.classBit
                )
            )

            // 「〜やすい」を漢字「易い」でも出せるようにする(打ち易い 等)。
            // かな候補は上の suffixes(やすい/やすく/…)で別途生成される。
            let yasuiKanjiForms: [(reading: String, candidate: String)] = [
                ("やすい", "易い"),
                ("やすく", "易く"),
                ("やすくない", "易くない"),
                ("やすかった", "易かった")
            ]
            for form in yasuiKanjiForms {
                rules.append(
                    InflectionRule(
                        readingSuffix: pattern.iForm + form.reading,
                        baseReadingSuffix: pattern.dictionaryEnding,
                        outputCandidateSuffix: pattern.iForm + form.candidate,
                        allowedClasses: pattern.classBit
                    )
                )
            }

            // 連用形+始める(補助動詞。のみはじめる→飲み始める。2658)。一段側は
            // InflectionRule の outputCandidateSuffix で同じく 始め を漢字出力する
            let hajimeruKanjiForms: [(reading: String, candidate: String)] = [
                ("はじめる", "始める"),
                ("はじめた", "始めた"),
                ("はじめて", "始めて"),
                ("はじめない", "始めない"),
                ("はじめなかった", "始めなかった"),
                ("はじめます", "始めます"),
                ("はじめました", "始めました"),
                ("はじめません", "始めません"),
                ("はじめたら", "始めたら"),
                ("はじめれば", "始めれば"),
                ("はじめると", "始めると"),
                ("はじめてる", "始めてる"),
                ("はじめている", "始めている"),
                ("はじめてから", "始めてから")
            ]
            for form in hajimeruKanjiForms {
                rules.append(
                    InflectionRule(
                        readingSuffix: pattern.iForm + form.reading,
                        baseReadingSuffix: pattern.dictionaryEnding,
                        outputCandidateSuffix: pattern.iForm + form.candidate,
                        allowedClasses: pattern.classBit
                    )
                )
            }
            // 連用形+次第(表のコメント参照。4103)
            for form in continuativeAuxiliaryKanjiForms {
                rules.append(
                    InflectionRule(
                        readingSuffix: pattern.iForm + form.reading,
                        baseReadingSuffix: pattern.dictionaryEnding,
                        outputCandidateSuffix: pattern.iForm + form.candidate,
                        allowedClasses: pattern.classBit
                    )
                )
            }
        }

        return rules
    }

    private static func makeSuruInflectionRules() -> [InflectionRule] { [
        InflectionRule(readingSuffix: "しない", baseReadingSuffix: "する", allowedClasses: .suru),
        // 否定+終助詞(積立しないの/しないのか/しないのに。3593)。無いと しないの が 市内の に割れて 外貨積みたて市内の になっていた
        InflectionRule(readingSuffix: "しないの", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しないのか", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しないのに", baseReadingSuffix: "する", allowedClasses: .suru),
        // 打ち消しの連用 せず/せずに(気にせず/連絡せずに)。規則が無く、きにせず が 木+に+せず の断片に割れていた(ユーザ報告 3259)
        InflectionRule(readingSuffix: "せず", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "せずに", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなさそう", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなさそうだ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなさそうです", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなさそうな", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        // 否定の並列(再現しなかったり/しなかったりする。一段側のコメント参照)
        InflectionRule(readingSuffix: "しなかったり", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなかったりする", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなかったりした", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなかったりして", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなかったりします", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなければ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなければならない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなければいけない", baseReadingSuffix: "する", allowedClasses: .suru),
        // 否定テ形(しなくて/しなくても)
        InflectionRule(readingSuffix: "しなくて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなくても", baseReadingSuffix: "する", allowedClasses: .suru),
        // 命令形(理解しろ/勉強しろ、文語 せよ)。無いと りかいしろ が単文節候補なし・連文節 理解白/理解城 になっていた(2722)
        InflectionRule(readingSuffix: "しろ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "せよ", baseReadingSuffix: "する", allowedClasses: .suru),
        // 命令形+引用「って」(集中しろって 等の口語)
        InflectionRule(readingSuffix: "しろって", baseReadingSuffix: "する", allowedClasses: .suru),
        // 「〜なくなる」(状態変化の否定): 利用しなくなった 等
        InflectionRule(readingSuffix: "しなくなる", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなくなった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなくなったら", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなくなります", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなくなりました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなくなりません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなくなって", baseReadingSuffix: "する", allowedClasses: .suru),
        // 関西弁・口語の否定縮約形(しない→せん, しなかった→せんかった 等)
        InflectionRule(readingSuffix: "せん", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "せんかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "せんかったら", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "せんで", baseReadingSuffix: "する", allowedClasses: .suru),
        // 関西の打ち消し(せえへん/せーへん/しいひん。3726)
        InflectionRule(readingSuffix: "せえへん", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "せーへん", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "せえへんかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しいひん", baseReadingSuffix: "する", allowedClasses: .suru),
        // 「〜なくては/〜なければ」の口語縮約(しなくちゃ, しなきゃ 等)
        InflectionRule(readingSuffix: "しなくちゃ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなきゃ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなくちゃいけない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなきゃいけない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなくちゃならない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなきゃならない", baseReadingSuffix: "する", allowedClasses: .suru),
        // 関西方言の「〜している→〜しとる」縮約
        InflectionRule(readingSuffix: "しとる", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとって", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとったら", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとらない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとらん", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとらなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとらんかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとります", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとりました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとりません", baseReadingSuffix: "する", allowedClasses: .suru),
        // 関西方言の「〜してしまった→〜してもうた」縮約
        InflectionRule(readingSuffix: "してもう", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してもうた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してもうて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しながら", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しつつ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "します", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しましょう", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しましょ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなさい", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなさいませ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したい", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したく", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したくて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したくない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したくなくて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したくなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したくありません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したければ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそう", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうだ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうな", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうに", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうで", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうもない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうにない", baseReadingSuffix: "する", allowedClasses: .suru),
        // 様態そう の長音カジュアル表記(しそー 等)。
        InflectionRule(readingSuffix: "しそー", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそーだ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそーな", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそーに", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそーで", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しにくい", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しにくく", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しにくくない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しにくかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しにくさ", baseReadingSuffix: "する", allowedClasses: .suru),  // サ変の さ名詞化(参加しにくさ。3572)
        InflectionRule(readingSuffix: "しづらい", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらく", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらくない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらくて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらそう", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらさ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しやすさ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しやすい", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しやすく", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しやすくない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しやすかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎる", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎます", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎれば", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "して", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してる", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してろ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "している", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していた", baseReadingSuffix: "する", allowedClasses: .suru),
        // 〜してた/〜していた の派生「〜してたり/〜していたり」
        InflectionRule(readingSuffix: "してたり", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりする", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりしない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりしなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりします", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりしました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりしません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたり", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりする", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりしない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりしなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりします", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりしました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりしません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してます", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しています", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "していません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておく", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておいた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておいて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておかない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておかなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておきます", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておきました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておきません", baseReadingSuffix: "する", allowedClasses: .suru),
        // 仮定形・命令形(攻撃しておけば/しておけ)。縮約 しとけば はあるのに非縮約が抜けていて、
        // こうげきしておけば が こう+激しておけば(激する の 1 ノード)に負けていた(2812)
        InflectionRule(readingSuffix: "しておけば", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておけ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとく", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しといた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しといて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとけば", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとかない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとかなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとかなきゃ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておかなきゃ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しときます", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しときました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しときません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみる", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみます", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたい", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたく", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたくて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたくない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたくなくて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたくなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたくありません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたければ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまう", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまわない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまわなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまいます", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまいました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまい", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまったり", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまいません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまって", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃう", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃおう", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃわない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃわなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃいます", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃいました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃいません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃって", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃ", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "した", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したら", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したり", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりする", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        // 〜したりしなかったりする(再現したりしなかったりする。vowelStem 側のコメント参照)
        InflectionRule(readingSuffix: "したりしなかったりする", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしなかったりした", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしなかったりして", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしなかったりします", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりします", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしますか", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしませんか", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりするのですか", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しよう", baseReadingSuffix: "する", allowedClasses: .suru),
        // 意志形+口語の引用促音(掃除しよっと 等。vowelStem 側の よっと/ようっと と対)
        InflectionRule(readingSuffix: "しよっと", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "しようっと", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "すれば", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "され", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "される", baseReadingSuffix: "する", allowedClasses: .suru),
        // 受身+ちゃう縮約(規定されちゃった 等。てしまう系の受身版)
        InflectionRule(readingSuffix: "されちゃう", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されちゃった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されちゃって", baseReadingSuffix: "する", allowedClasses: .suru),
        // 受身+てくる アスペクト連鎖(送信されてくる/されてきます 等)。
        InflectionRule(readingSuffix: "されてくる", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されてきた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されてきて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されてきます", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されてきました", baseReadingSuffix: "する", allowedClasses: .suru),
        // 受身+たい 願望連鎖(送信されたくない/注目されたかった 等)。
        InflectionRule(readingSuffix: "されたい", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されたく", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されたくない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されたくなくて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されたくなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されたかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されたければ", baseReadingSuffix: "する", allowedClasses: .suru),
        // 受身+ん(口語の否定縮約: 実用化されん)
        InflectionRule(readingSuffix: "されん", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "された", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されてる", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されている", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されてた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されていた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されています", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されていました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されてました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されていません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されていない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されます", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "されませんでした", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させる", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させている", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させてる", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させてた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させていた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させます", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させなかった", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられる", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられた", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられて", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられている", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられます", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられました", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられない", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられません", baseReadingSuffix: "する", allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられなかった", baseReadingSuffix: "する", allowedClasses: .suru)
    ] }

    private static func makeSuruVerbNounSuruInflectionRules() -> [InflectionRule] { [
        InflectionRule(readingSuffix: "する", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できる", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できてる", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できている", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できてて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できていて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できていた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できてない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できていない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できてなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できていなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できてます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できています", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できてました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できていました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できてません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できていません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できれば", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        // 「〜ちゃう」(てしまう縮約)の可能形。入力できちゃう 等。かな でき が既定出力なので
        // 入力できちゃう(かな)が生成され、出来ちゃう より前に出せる。
        InflectionRule(readingSuffix: "できちゃう", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できちゃった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できちゃって", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できちゃいます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "できちゃいました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        // 当然・義務の べき(文語 す+べき)。軽視すべき/検討すべきだ 等。規則が無く けいしすべき が
        // ケイしすべき/刑しすべき の断片合成になっていた(2509)
        InflectionRule(readingSuffix: "すべき", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "すべきだ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "すべきです", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "すべきだった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "すべきでない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "すべきではない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しないの", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しないのか", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しないのに", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        // 関西・口語の打ち消し(勉強せん/掃除せんで/勉強せえへん)。〜する の動詞の側(せん/せえへん、base する)にしか無く、
        // サ変名詞では べんきょうせん が 勉強線、べんきょうせえへん が 便供せえへん だった(3727、ユーザ報告)。
        // 名詞 1 字(害/得)とは組まない(がいせん→害せん にしない。Inflection 側のゲート)。
        // せんで は 〜線で/〜船で とぶつかるので作らない(かんじょうせんで が 1 語の 勘定せんで になり 環状線で に勝った)
        InflectionRule(readingSuffix: "せん", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "せんかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "せんかったら", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "せえへん", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "せーへん", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "せえへんかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しいひん", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなさそう", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなさそうだ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなさそうです", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなさそうな", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなかったり", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなかったりする", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなかったりした", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなかったりして", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなかったりします", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなければ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなければならない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなくて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しなくても", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されん", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しながら", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しつつ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "します", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しましょう", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しましょ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したい", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したく", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したくて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したくない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したくなくて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したくなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したくありません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したければ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそう", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうだ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうな", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうに", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうで", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうもない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しそうにない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しにくい", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しにくく", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しにくくない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しにくかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しにくさ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),  // 参加しにくさ(3572)
        InflectionRule(readingSuffix: "しづらい", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらく", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらくない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらくて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらそう", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しづらさ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しやすさ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しやすい", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しやすく", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しやすくない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しやすかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎる", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しすぎれば", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "して", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してる", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してろ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "している", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        // 〜してた/〜していた の派生「〜してたり/〜していたり」(サ変名詞用)
        InflectionRule(readingSuffix: "してたり", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりする", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりしない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりしなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりします", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりしました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してたりしません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたり", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりする", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりしない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりしなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりします", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりしました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していたりしません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しています", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "していません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておく", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておいた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておいて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておかない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておかなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておきます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておきました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておきません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておけば", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておけ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとく", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しといた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しといて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとけば", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとかない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとかなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しとかなきゃ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しておかなきゃ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しときます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しときました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しときません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみる", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたい", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたく", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたくて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたくない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたくなくて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたくなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたくありません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してみたければ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまう", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまわない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまわなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまいます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまいました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまい", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまったり", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまいません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "してしまって", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃう", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃおう", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃわない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃわなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃいます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃいました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃいません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃって", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しちゃ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "した", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        // 命令形(理解しろ/勉強しろ、文語 注意せよ)。無いと りかいしろ が単文節候補なし・連文節 理解白/理解城 だった(2722)
        InflectionRule(readingSuffix: "しろ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "せよ", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しろって", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したら", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したり", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりする", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしなかったりする", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしなかったりした", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしなかったりして", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしなかったりします", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりします", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしますか", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりしませんか", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "したりするのですか", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しよう", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        // サ変名詞+しよっと/しようっと(勉強しよっと/掃除しよっと)。動詞の する 側にはあったがサ変名詞の側に無く、
        // べんきょうしよっと は候補なし、そうじしよっと は 掃じしよっと だった(4109、っと の形の確認中に見つけた)
        InflectionRule(readingSuffix: "しよっと", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "しようっと", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "すれば", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "され", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "される", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されちゃう", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されちゃった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されちゃって", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "された", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されてる", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されている", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されています", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されていました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されてました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されていません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されていない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されてた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されていた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "されませんでした", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させる", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させている", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させてる", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させてた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させていた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられる", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられた", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられて", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられている", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられます", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられました", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられない", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられません", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru),
        InflectionRule(readingSuffix: "させられなかった", baseReadingSuffix: "", baseCandidateSuffixes: [""], allowedClasses: .suru)
    ] }

    static let kuruInflectionForms: [(readingSuffix: String, kanjiOutputSuffix: String)] = [
        ("こない", "来ない"),
        ("こなさそう", "来なさそう"),
        ("こなさそうだ", "来なさそうだ"),
        ("こなさそうです", "来なさそうです"),
        ("こなかった", "来なかった"),
        ("こさせる", "来させる"),
        ("こさせた", "来させた"),
        ("こさせて", "来させて"),
        ("こられる", "来られる"),
        ("こなければ", "来なければ"),
        ("こなければならない", "来なければならない"),
        ("こなければいけない", "来なければいけない"),
        // 否定テ形(来なくて/来なくても)
        ("こなくて", "来なくて"),
        ("こなくても", "来なくても"),
        // 「〜なくなる」(状態変化の否定): 来なくなった 等
        ("こなくなる", "来なくなる"),
        ("こなくなった", "来なくなった"),
        ("こなくなったら", "来なくなったら"),
        ("こなくなって", "来なくなって"),
        ("こなくなります", "来なくなります"),
        ("こなくなりました", "来なくなりました"),
        ("こなくなりません", "来なくなりません"),
        // 関西弁・口語の否定縮約形(来ない→来ん 等)
        ("こん", "来ん"),
        ("こんかった", "来んかった"),
        ("こんかったら", "来んかったら"),
        ("こんで", "来んで"),
        // 関西の打ち消し(来おへん/来えへん。3726)
        ("こおへん", "来おへん"),
        ("けえへん", "来えへん"),
        ("こおへんかった", "来おへんかった"),
        ("けえへんかった", "来えへんかった"),
        // 「〜なくては/〜なければ」の口語縮約(来なくちゃ, 来なきゃ 等)
        ("こなくちゃ", "来なくちゃ"),
        ("こなきゃ", "来なきゃ"),
        ("こなくちゃいけない", "来なくちゃいけない"),
        ("こなきゃいけない", "来なきゃいけない"),
        ("こなくちゃならない", "来なくちゃならない"),
        ("こなきゃならない", "来なきゃならない"),
        // 関西方言の「〜ている→〜とる」縮約(来とる, 来とった 等)
        ("きとる", "来とる"),
        ("きとった", "来とった"),
        ("きとって", "来とって"),
        ("きとったら", "来とったら"),
        ("きとらない", "来とらない"),
        ("きとらん", "来とらん"),
        ("きとらなかった", "来とらなかった"),
        ("きとらんかった", "来とらんかった"),
        ("きとります", "来とります"),
        ("きとりました", "来とりました"),
        ("きとりません", "来とりません"),
        // 関西方言の「〜てしまった→〜てもうた」縮約(来てもうた 等)
        ("きてもう", "来てもう"),
        ("きてもうた", "来てもうた"),
        ("きてもうて", "来てもうて"),
        ("こい", "来い"),
        ("こいって", "来いって"),
        ("きながら", "来ながら"),
        ("きます", "来ます"),
        ("きました", "来ました"),
        ("きません", "来ません"),
        ("きましょう", "来ましょう"),
        ("きなさい", "来なさい"),
        ("きなよ", "来なよ"),
        ("きなさいませ", "来なさいませ"),
        ("きたい", "来たい"),
        ("きたく", "来たく"),
        ("きたくて", "来たくて"),
        ("きたくない", "来たくない"),
        ("きたくなくて", "来たくなくて"),
        ("きたくなかった", "来たくなかった"),
        ("きたくありません", "来たくありません"),
        ("きたかった", "来たかった"),
        ("きたければ", "来たければ"),
        ("きそう", "来そう"),
        ("きそうだ", "来そうだ"),
        ("きそうな", "来そうな"),
        ("きそうに", "来そうに"),
        ("きそうで", "来そうで"),
        ("きそうもない", "来そうもない"),
        ("きそうにない", "来そうにない"),
        ("きそー", "来そー"),
        ("きそーだ", "来そーだ"),
        ("きそーな", "来そーな"),
        ("きそーに", "来そーに"),
        ("きそーで", "来そーで"),
        ("きにくい", "来にくい"),
        ("きにくく", "来にくく"),
        ("きにくくない", "来にくくない"),
        ("きにくかった", "来にくかった"),
        ("きすぎ", "来すぎ"),
        ("きすぎる", "来すぎる"),
        ("きすぎない", "来すぎない"),
        ("きすぎなかった", "来すぎなかった"),
        ("きすぎて", "来すぎて"),
        ("きすぎた", "来すぎた"),
        ("きすぎます", "来すぎます"),
        ("きすぎました", "来すぎました"),
        ("きすぎません", "来すぎません"),
        ("きすぎれば", "来すぎれば"),
        // 連用形+始める(きはじめる→木始める。ユーザ報告 2658)。他の動詞は 連用形ノード
        // (食べ 等)+始める の2ノードで成立するが、来 は辞書に き→来 が無く供給欠落だった
        ("きはじめる", "来始める"),
        ("きはじめた", "来始めた"),
        ("きはじめて", "来始めて"),
        ("きはじめない", "来始めない"),
        ("きはじめなかった", "来始めなかった"),
        ("きはじめます", "来始めます"),
        ("きはじめました", "来始めました"),
        ("きはじめません", "来始めません"),
        ("きはじめたら", "来始めたら"),
        ("きはじめれば", "来始めれば"),
        ("きはじめると", "来始めると"),
        ("きはじめてる", "来始めてる"),
        ("きはじめている", "来始めている"),
        ("きはじめてから", "来始めてから"),
        ("きて", "来て"),
        ("きてる", "来てる"),
        ("きてろ", "来てろ"),
        ("きている", "来ている"),
        ("きてて", "来てて"),
        ("きていて", "来ていて"),
        ("きてれば", "来てれば"),
        ("きていれば", "来ていれば"),
        ("きてた", "来てた"),
        ("きていた", "来ていた"),
        // 〜てた/〜ていた の派生「〜てたり/〜ていたり」(来てたり, 来ていたりする 等)
        ("きてたり", "来てたり"),
        ("きてたりする", "来てたりする"),
        ("きてたりしない", "来てたりしない"),
        ("きてたりしなかった", "来てたりしなかった"),
        ("きてたりします", "来てたりします"),
        ("きてたりしました", "来てたりしました"),
        ("きてたりしません", "来てたりしません"),
        ("きていたり", "来ていたり"),
        ("きていたりする", "来ていたりする"),
        ("きていたりしない", "来ていたりしない"),
        ("きていたりしなかった", "来ていたりしなかった"),
        ("きていたりします", "来ていたりします"),
        ("きていたりしました", "来ていたりしました"),
        ("きていたりしません", "来ていたりしません"),
        ("きてない", "来てない"),
        ("きていない", "来ていない"),
        ("きてなかった", "来てなかった"),
        ("きていなかった", "来ていなかった"),
        ("きてます", "来てます"),
        ("きています", "来ています"),
        ("きてました", "来てました"),
        ("きていました", "来ていました"),
        ("きてません", "来てません"),
        ("きていません", "来ていません"),
        ("きておく", "来ておく"),
        ("きておいた", "来ておいた"),
        ("きておいて", "来ておいて"),
        ("きておかない", "来ておかない"),
        ("きておかなかった", "来ておかなかった"),
        ("きておきます", "来ておきます"),
        ("きておきました", "来ておきました"),
        ("きておきません", "来ておきません"),
        ("きとく", "来とく"),
        ("きといた", "来といた"),
        ("きといて", "来といて"),
        ("きとけば", "来とけば"),
        ("きとかない", "来とかない"),
        ("きとかなかった", "来とかなかった"),
        ("きときます", "来ときます"),
        ("きときました", "来ときました"),
        ("きときません", "来ときません"),
        ("きてみる", "来てみる"),
        ("きてみた", "来てみた"),
        ("きてみて", "来てみて"),
        ("きてみない", "来てみない"),
        ("きてみなかった", "来てみなかった"),
        ("きてみます", "来てみます"),
        ("きてみました", "来てみました"),
        ("きてみません", "来てみません"),
        ("きてみたい", "来てみたい"),
        ("きてみたく", "来てみたく"),
        ("きてみたくて", "来てみたくて"),
        ("きてみたくない", "来てみたくない"),
        ("きてみたくなくて", "来てみたくなくて"),
        ("きてみたくなかった", "来てみたくなかった"),
        ("きてみたくありません", "来てみたくありません"),
        ("きてみたかった", "来てみたかった"),
        ("きてみたければ", "来てみたければ"),
        ("きてしまう", "来てしまう"),
        ("きてしまわない", "来てしまわない"),
        ("きてしまわなかった", "来てしまわなかった"),
        ("きてしまいます", "来てしまいます"),
        ("きてしまいました", "来てしまいました"),
        ("きてしまい", "来てしまい"),
        ("きてしまいません", "来てしまいません"),
        ("きてしまった", "来てしまった"),
        ("きてしまって", "来てしまって"),
        ("きちゃう", "来ちゃう"),
        ("きちゃわない", "来ちゃわない"),
        ("きちゃわなかった", "来ちゃわなかった"),
        ("きちゃいます", "来ちゃいます"),
        ("きちゃいました", "来ちゃいました"),
        ("きちゃいません", "来ちゃいません"),
        ("きちゃった", "来ちゃった"),
        ("きちゃって", "来ちゃって"),
        ("きちゃ", "来ちゃ"),
        ("きた", "来た"),
        ("きたら", "来たら"),
        ("きたり", "来たり"),
        ("きたりする", "来たりする"),
        ("きたりしない", "来たりしない"),
        ("きたりしなかった", "来たりしなかった"),
        ("きたりします", "来たりします"),
        ("きたりしますか", "来たりしますか"),
        ("きたりしました", "来たりしました"),
        ("きたりしません", "来たりしません"),
        ("きたりしませんか", "来たりしませんか"),
        ("きたりするのですか", "来たりするのですか"),
        ("こよう", "来よう"),
        ("こよっと", "来よっと"),
        ("こようっと", "来ようっと"),
        ("くれば", "来れば"),
        ("こられ", "来られ"),
        ("こられる", "来られる"),
        ("こられない", "来られない")
    ]

    private static func makeKuruInflectionRules() -> [InflectionRule] {
        var rules: [InflectionRule] = []

        for form in kuruInflectionForms {
            rules.append(
                InflectionRule(
                    readingSuffix: form.readingSuffix,
                    baseReadingSuffix: "くる",
                    baseCandidateSuffixes: ["くる"],
                    outputCandidateSuffix: form.readingSuffix,
                    allowedClasses: .kuru
                )
            )
            rules.append(
                InflectionRule(
                    readingSuffix: form.readingSuffix,
                    baseReadingSuffix: "くる",
                    baseCandidateSuffixes: ["来る"],
                    outputCandidateSuffix: form.kanjiOutputSuffix,
                    allowedClasses: .kuru
                )
            )
        }

        return rules
    }

    // 活用ルールの実体はこの1本だけ(2719)。以前は品詞別 static let(計7,676本)+ 連結コピーの
    // allInflectionRules + 末尾文字バケツ(ルールのコピー)で、同じ64B構造体を3重に常駐させていた
    // (≈1.5MB、memgraph 2645 の godanInflectionRules 1.06MB / allInflectionRules 0.90MB)。
    // 品詞別は生成関数にして一時化し、バケツは添字(Int)で参照する。
    private static let inflectionRuleTable: (rules: [InflectionRule], suruRange: Range<Int>) = {
        var rules: [InflectionRule] = []
        rules.append(contentsOf: makeAdjectiveInflectionRules())
        rules.append(contentsOf: makeVowelStemInflectionRules())
        rules.append(contentsOf: makeVowelStemContinuativeNounRules())
        rules.append(contentsOf: makeConsonantStemInflectionRules())
        rules.append(contentsOf: addingSuruPassiveTeAspect(makeSuruVerbNounSuruInflectionRules(), suruVerbNoun: true) + suruVerbNounKakeruAspectRules())
        let suruStart = rules.count
        rules.append(contentsOf: addingSuruPassiveTeAspect(makeSuruInflectionRules(), suruVerbNoun: false))
        let suruRange = suruStart..<rules.count
        rules.append(contentsOf: makeKuruInflectionRules())
        // 追加で育てた配列は入れ物が倍々に広がり、7,927 本(64B×7,927=約 500KB)に対して約 900KB を占めていた
        // (実機のメモリグラフ 2026-10-10)。本数ぴったりの入れ物に写し直す(3491)。Array(スライス) は全体を指す
        // スライスだと元の入れ物をそのまま使い回すので縮まない
        // 未初期化の入れ物への添字代入(buffer[index] = rule)は「前の値」を解放しようとするので、そこにゴミが
        // 残っているとここで落ちる(連語スキャン 3774 で TSV 読み込み後の最初の変換が毎回 SIGSEGV)。initialize で写す
        // 同じ中身の文字列を 1 つの実体に寄せる(InflectionRule.interned。4040)。寄せ表は作り終えたら捨てる
        var stringPool: [String: String] = [:]
        var arrayPool: [[String]: [String]] = [:]
        rules = rules.map { $0.interned(&stringPool, &arrayPool) }
        let compactRules = Array(unsafeUninitializedCapacity: rules.count) { buffer, initializedCount in
            _ = buffer.initialize(from: rules)
            initializedCount = rules.count
        }
        return (compactRules, suruRange)
    }()
    static let allInflectionRules: [InflectionRule] = inflectionRuleTable.rules
    // サ変(する)ルールだけは丁寧接頭辞の接尾辞列挙が参照する。実体は allInflectionRules の範囲
    static var suruInflectionRules: ArraySlice<InflectionRule> {
        allInflectionRules[inflectionRuleTable.suruRange]
    }

    static let emptyStemAllowedBaseReadingSuffixes: Set<String> = [
        "する",
        "くる"
    ]

    static let inflectionRankingSuffixes: [String] = [
        "させられない", "させられる", "せられない", "せられる", "こられない", "こられる", "られない", "られる",
        "こられ", "され", "られ",
        "くありませんでした", "くなかったです", "くないです", "かったです", "くありません",
        "くなりません", "くなりました", "くなります",
        "すぎなかった", "すぎました", "すぎません", "にくくない", "すぎない", "すぎます", "にくかった",
        "させない", "させる", "せない", "せる", "やすくない", "たがらなかった", "たがりました", "たがりません", "がらなかった", "がりました", "がりません", "たくない", "なかったら", "たら", "なかった", "やすかった", "たかった", "くなかった",
        "すぎて", "すぎれば", "すぎた", "すぎる", "にくい", "にくく", "いです", "すぎ",
        "していなかった", "きていなかった", "でいなかった", "ていなかった", "してなかった", "きてなかった", "でなかった", "てなかった",
        "していません", "きていません", "でいません", "ていません", "していました", "きていました", "でいました", "ていました",
        "しています", "きています", "でいます", "ています", "してません", "きてません", "でません", "てません",
        "してました", "きてました", "でました", "てました", "してます", "きてます", "でます", "てます",
        "していない", "きていない", "でいない", "ていない", "してない", "きてない", "でない", "てない",
        "していた", "きていた", "でいた", "ていた", "してた", "きてた", "でた", "てた",
        "たりしなかったりします", "たりしなかったりする", "たりしなかったりした", "たりしなかったりして",
        "なかったりします", "なかったりする", "なかったりした", "なかったりして", "なかったり",
        "たりするのですか", "たりしませんか", "たりしますか", "たりしなかった", "たりしません", "たりしました", "たりします", "たりしない", "たりする",
        "したり", "きたり", "んだり", "いだり", "いたり", "ったり", "たり", "だり",
        // 仮定形(書けば/言えば/読めば 等)。無いと 書けば(980)が 駆け場(辞書1200)に沈む
        "ければ", "えば", "けば", "せば", "てば", "ねば", "めば", "べば", "げば", "れば",
        "てしまわなかった", "でしまわなかった", "てしまいません", "でしまいません", "てしまいました", "でしまいました", "てしまいます", "でしまいます", "てしまわない", "でしまわない",
        "てしまい", "でしまい",
        "ちゃわなかった", "じゃわなかった", "ちゃいません", "じゃいません", "ちゃいました", "じゃいました", "ちゃいます", "じゃいます", "ちゃわない", "じゃわない",
        "ておかなかった", "でおかなかった", "とかなかった", "どかなかった", "ておきません", "でおきません", "ときません", "どきません", "ておきました", "でおきました", "ときました", "どきました",
        "ておきます", "でおきます", "ときます", "どきます", "ておかない", "でおかない", "とかない", "どかない", "ておいた", "でおいた", "といた", "どいた", "ておいて", "でおいて", "といて", "どいて",
        "てみなかった", "でみなかった", "てみません", "でみません", "てみました", "でみました", "てみます", "でみます", "てみない", "でみない", "ておく", "でおく", "とく", "どく", "てみた", "でみた", "てみて", "でみて", "てみる", "でみる",
        "てしまって", "でしまって", "ちゃって", "じゃって",
        "てしまった", "でしまった", "ちゃった", "じゃった",
        "てしまう", "でしまう", "ちゃう", "じゃう",
        "ちゃ", "じゃ",
        "している", "きている", "でいる", "ている", "してる", "きてる", "でる", "てる",
        "きました", "しました", "きません", "しません", "ました", "ます",
        "だったら", "だった", "だ", "なら", "から",
        "んですけれど", "んですけど", "んだけれど", "んだけど", "けれど", "けど",
        "んです", "んだ",
        // 〜なければ の話し言葉(殺さなきゃ/話さなきゃ/返さなきゃ。4269、ユーザ報告)。無いと 活用の形(980)が 名詞+さなきゃ の合成
        // (頃さなきゃ/花さなきゃ 1040)の後ろになり、ころさなきゃ の 殺さなきゃ が 5 番め、はなさなきゃ の 話さなきゃ は候補の外だった。
        // なくちゃ は ちゃ、なければ は れば の行で当たる
        "なきゃ",
        "くない", "かったり", "かった", "ければ", "くれば", "くなり", "くする", "やすい", "やすく", "よう", "こよう", "こい", "たがらない", "たがります", "がらない", "たい", "れば", "ねば", "せずに", "ずに", "ず",
        "がり",
        "たがった", "たがって", "たがる", "がった", "がって", "がる",
        "って", "った", "いて", "いた", "いで", "いだ", "んで", "んだ", "して", "した",
        "なさそうです", "なさそうだ", "なさそうな", "なさそう", "ない", "ねえ", "きて", "きた", "くて", "て", "た"
    ]

    static let ikuIrregularInflectionSuffixes: [String] = {
        var suffixes = ["った", "ったら"]
        suffixes.append(contentsOf: KanaKanjiConverter.taRiSuruInflectionSuffixes(for: "った"))
        suffixes.append(contentsOf: KanaKanjiConverter.teAspectInflectionSuffixes(for: "って"))
        suffixes.append(contentsOf: KanaKanjiConverter.teAruInflectionSuffixes(for: "って"))
        suffixes.append(contentsOf: KanaKanjiConverter.teKuruInflectionSuffixes(for: "って"))
        suffixes.append(contentsOf: KanaKanjiConverter.teIkuInflectionSuffixes(for: "って"))
        suffixes.append(contentsOf: KanaKanjiConverter.teOkuInflectionSuffixes(for: "って"))
        suffixes.append(contentsOf: KanaKanjiConverter.teMiruInflectionSuffixes(for: "って"))
        suffixes.append(contentsOf: KanaKanjiConverter.teShimauInflectionSuffixes(for: "って"))
        suffixes.append(contentsOf: KanaKanjiConverter.teIruContractionInflectionSuffixes(for: "って"))
        return suffixes
    }()

    static let postfixPassthroughSuffixes: [String] = [
        // 推量の らしい(なかったらしい→無かったらしい。みたい/よう/っぽい は在るのに らしい だけ漏れていた。3474)
        // 敬称: 人名/名詞に付く高頻度接尾辞。単文節が辞書の全人名(博子/弘子…)に敬称を
        // 付けられるようにし、連文節の「最良+変種3件」だけに依存して候補が激減する
        // (ひろこさん→5件、博子さん欠落 等)のを防ぐ。出力はかな(さん/くん/ちゃん/さま)。
        // 計算/生産 等の -さん 複合語は直接辞書(1200)が postfix(1120)より上位で正解維持。
        "ちゃん", "くん", "さま", "さん",
        // 補助動詞しまう: て形語幹+しまって(売ってしまって 等)。全長活用派生は基底列挙順が
        // 悪く(うる系が後方)、語幹curated(売って)の順を活かす合成経路をここで作る
        "しまいました", "しまった", "しまって", "しまう",
        // 当為の べき/べし/べく(辞書形+)。ふむべき が 踏む+べき に合成されず 府ムベキ(ムベキ収穫)だけ
        // だった。長い形を先に(べきでは/べきだった 等)(2798)
        "べきではない", "べきではなかった", "べきだった", "べきでした", "べきです", "べきだ", "べきで", "べきか", "べき", "べし", "べく",
        "ほうがいい", "ほうがよい", "ほうが", "かもしれなかった", "かもしれません", "かもしれない", "かもしれず", "ようになる", "ようにする", "ようにして", "ように", "よう", "ような", "ようだ", "ようです", "らしかった", "らしいです", "らしくて", "らしく", "らしい", "みたいでした", "みたいだった", "みたいです", "みたいだ", "みたいな", "みたいに", "みたい", "っぽくなかった", "っぽくないです", "っぽくなった", "っぽくなって", "っぽくなる", "っぽければ", "っぽかった", "っぽいですか", "っぽいです", "っぽくない", "っぽくて", "っぽく", "っぽい", "はずがない", "はずだった", "はずでした", "はずです", "はずだ", "はず", "です", "んですけれど", "んですけど", "んだけれど", "んだけど", "のだ", "んです", "んだ", "だろう", "だったら", "だった", "なければ", "なくても", "なくなりました", "なくなりません", "なくなります", "なくなりたい", "なくならなかった", "なくならない", "なくなったら", "なくなった", "なくなって", "なくなれば", "なくなろう", "なくなり", "なくなる", "なくちゃいけない", "なきゃいけない", "なくちゃならない", "なきゃならない", "なくちゃ", "なきゃ", "なくて", "なかった", "なく", "ない", "だ", "けれど", "けど", "ください", "だけだ", "こと", "やつ", "ため", "など", "だけ", "のみ", "ほど", "にしたいです", "にしましょう", "にしました", "にしません", "にしたら", "にしたい", "にします", "にしよう", "にしとく", "にしても", "にすれば", "にできる", "にしないで", "にしない", "にして", "にした", "にする", "にせず", "によって", "によれば", "によると", "により", "による", "では", "には", "とは", "よりも", "より", "まで", "なら", "から", "へ", "は", "を", "に", "で", "と", "が", "も", "の", "し", "なあ", "なぁ", "ねえ", "ねぇ", "かー", "ねー", "なー", "よー", "わー", "ね", "よ", "な", "か",
        // 限定の しか(+ない系): 従来は し+か+ない の3段連鎖で組んでいたが、か+ない の連鎖を
        // 非文として弾いた(2723)ので、しか を1接尾辞として持つ(食う+しかない/石+しかない)。
        // 出力順は接尾辞の列挙順なので か の直後に置く(歴史+か が 礫+しか より前に出る従来順を維持)
        "しかなかった", "しかなくて", "しかなく", "しかない", "しか",
        // 色+がかる(紫がかった 等)。単文節でも 紫+がかった で組めるように(2731)
        "がかっている", "がかってる", "がかった", "がかって", "がかる",
        "や", "ぞ", "ぜ", "さ",
        // 話題・引用の って(赤って/栗って)。単文節で 名詞+って が組めず、あかって は 頒って(あかつ のて形)だけだった(ユーザ報告)
        "って"
    ]
    static let postfixPassthroughPrefixReplacements: [(from: String, to: String)] = [
        ("ほう", "方")
    ]
}
