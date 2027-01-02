import Foundation

// 連文節変換の定数表と静的補助判定(コスト定数/読み集合/連語・ボーナス表/クランプ対象/
// カ変供給マップ 等)。本体(ラティス構築〜Viterbi DP〜変種列挙)は
// KanaKanjiConverter+MultiClause.swift。2026-08-17 に肥大化(2756行)した本体から分離。
extension KanaKanjiConverter {
    // MARK: - 連文節変換(案A1: 語コスト版ビタビ)
    //
    // 読み全体を文節ラティスに分割し、Sudachi 語コスト最小の経路を DP(ビタビ)で選ぶ。
    // 連接コスト(matrix.def)は未導入(=案A2)。連接が無いため各文節は「最安の変換」を
    // 独立に選べば最適で、経路コスト = Σ(語コスト) + 文節数ペナルティ。
    //   - 語コストは store.wordCosts(dictionary_entries.cost 列。3303 までは word_costs テーブル。Sudachi連接エントリ由来)。
    //   - コスト不明な文節(活用形・追加語彙・かな素通り)は candidates() の top1 を
    //     既定コストで補完。かな素通りは強く減点。
    // 呼び出し側でフラグ(isMultiClauseConversionEnabled)により on/off する。
    static let multiClauseMinReadingCount = 4
    // 直前に LM のラテン文字の語(iPad/Mac)があるときの下限(iPad+ばんと→版と。4049)
    static let multiClauseMinReadingCountAfterLatinContextWord = 2
    // 未確定にカタカナで打った部分(4056、ユーザ指定)。カタカナとひらがなの切り替わりを語の切れ目とし、カタカナの区間は
    // 打ったとおりの表記の 1 語(名詞と同じ扱い。表記の LM があればその値、無ければ登録語と同じ床)にする。区間の中や境目を
    // またぐノードは作らない(ここではキモノをぬいでください が 履き物 で割れず、着物 にも変えない)。
    // 長音 ー はカタカナの直後に続くときだけカタカナの区間に含める(すーぱー のようなひらがなの長音は対象外)。
    // 読みと未確定の文字が 1 字ずつ対応しないとき(記号の混じった入力など)は何もしない
    // カタカナで打った語の直後の い で始まる漢字・カタカナの語(ヤバ+稲/イネ)。ヤバい/エモい/ダサい の い は形容詞の語尾
    static let multiClauseNonKanaAfterLiteralKatakanaIPenalty = 4000
    public static func literalKatakanaRuns(composingText: String, reading: String) -> [Range<Int>] {
        let source = Array(composingText)
        let normalized = Array(KanaTextNormalizer.normalizedReading(reading))
        guard source.count == normalized.count, source.contains(where: { isKatakanaLetter($0) }) else {
            return []
        }
        var runs: [Range<Int>] = []
        var runStart: Int?
        for (i, character) in source.enumerated() {
            let isKatakana = isKatakanaLetter(character) || (character == "ー" && runStart != nil)
            if isKatakana {
                if runStart == nil { runStart = i }
            } else if let start = runStart {
                runs.append(start..<i)
                runStart = nil
            }
        }
        if let start = runStart {
            runs.append(start..<source.count)
        }
        return runs
    }

    /// 未確定にカタカナで打った部分が 1 つでも残っていない候補(キモノ→着物、アイス→Ice)を外す。カタカナの部分が無ければそのまま。
    /// 連文節(multiClauseCandidates の中)と、iPhone 版・Mac 版の単文節の候補で使う(4056)
    public static func candidatesKeepingLiteralKatakana(_ candidates: [String], composingText: String, reading: String) -> [String] {
        let runs = literalKatakanaRuns(composingText: composingText, reading: reading)
        guard !runs.isEmpty else {
            return candidates
        }
        let source = Array(composingText)
        let literals = runs.filter { $0.upperBound <= source.count }.map { String(source[$0]) }
        return candidates.filter { candidate in literals.allSatisfy { candidate.contains($0) } }
    }

    static func isKatakanaLetter(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else { return false }
        return (0x30A1...0x30FA).contains(scalar.value)
    }
    // これを超える長文は連文節DPを回さない(計算量抑制)。50→55(小説の検査の 54 字の文が候補なしだった。4120、ユーザ指定)
    static let multiClauseMaxReadingCount = 55
    static let multiClauseMaxSegmentReadingCount = 12
    static let multiClauseSupplementMaxLen = 8
    // 1文節あたり列挙する変換候補数。Sudachi の語コストは動詞が単漢字名詞より高く付く
    // 傾向があり、8 では かく の 書く(13位)のような頻出動詞がラティスから漏れて
    // 各のが 等の名詞ジャンクしか組めなくなるため 14 に拡大(順位付けは LM bigram が行う
    // ので、列挙が広がっても最良経路の質は落ちない)。
    static let multiClauseTopK = 14
    static let multiClauseInflectionTopK = 3        // 活用派生ノードの1文節あたり上限
    // 同音の動詞が多い読み(かけ-: 掛/欠/書/描/駆/賭)は 3 枠では 欠けてる/描けてる が立たない(ユーザ報告 3086、surface モードで
    // 辞書順 かける/書ける/掛ける/駆ける/欠ける)。読みの接頭が一致する文節だけ枠を広げる
    static let multiClauseInflectionTopKWide = 7
    static let multiClauseInflectionWideSupplyReadingPrefixes: [String] = ["かけ", "すっ", "あっ", "あい", "あわ", "あえ", "なくな"]   // なくな: 亡くなる(無くなる/失くなる/なくなる の次で枠 3 から漏れ、もうなくなってる の 3 番めに出なかった。3716)   // すっ: 吸う/擦る/刷る/摺る/掏る(すった。3629、ユーザ報告)。あ〜: 会う/合う/逢う/遭う/遇う(被害に遭った が枠 3 から漏れていた。3698)
    static let multiClauseSeededInflectionExtraFetch = 14  // 活用形に seed がある読みの取得幅の上乗せ(2799、定義箇所コメント参照)
    // 活用派生ノードが LM 未収録(普通)のときの専用コスト。LM コーパスは Sudachi A単位で
    // 活用形を「買っ+た」に分割するため、正しい活用表層(買った)は unigram に無い。
    // 一律 dictUnknown(8700)だと LM 収録済みのかな断片チェーン(かっ7079+た2102)や
    // word_costs ジャンク(カッタ7715/多部田7884)に負けるので、unigram 最大(8139)より
    // 下に置き「文法的に検証済みの派生は既知のレア語より僅かに信頼する」とする。
    static let multiClauseInflectionDerivedOOVCost = 7200
    // 格助詞の直後に来る活用派生ノード(に置かない/を書かない 等)の incoming OOV 割引。
    // 格助詞の後は述語が続くのが文法的に自然だが、活用形は LM 未収録が多く bigram も無いため
    // 7200 固定だと 高頻度語の断片チェーン(に+おか+ない+と 計~7538)に負ける。
    // 格助詞直後に限り 5000 へ下げ、断片チェーンに勝てるようにする(名詞は影響なし)。
    static let multiClauseInflectionAfterParticleCost = 5000
    // seed がかなを先頭に置く読み(にんじん/ぜひ 等)。その読みの、seed に無い漢字の活用派生(任じん=任じ+ん の関西弁否定)には
    // 上の割引を与えない。こっちがにんじん が が→任じん(5000)でかな にんじん(5302)に 302 勝っていた(3638、ユーザ報告)。
    // seed に並ぶ派生(無くて)まで外すと かねがなくて の 2 番めが 鐘がなくて になる(全網 1 件)
    // seed がかな先頭で、seed に並ぶ漢字の派生(熟した)にも割引を与えない読み(5000もこなした が も熟した だった。ユーザ報告 3664)。
    // 既定では seed に並ぶ派生は割引を受ける(かねがなくて の 金が無くて を 2 番めに保つため)
    static let multiClauseSeedKanaLeadStrictReadings: Set<String> = ["こなした", "こなして", "こなし"]
    static let multiClauseSeedKanaLeadStrictReadingsID = MultiClauseIDSet(multiClauseSeedKanaLeadStrictReadings)
    static let multiClauseSeedKanaLeadReadings: Set<String> = Set(KanaKanjiSeedDictionary.seed.compactMap { $0.value.first == $0.key ? $0.key : nil })
    // サ変の派生のうち、かなの語幹から作った かな派生(ぜんしんできる)だけが立つときの判定に使う接尾(3638)。
    // 語幹のかな(ぜんしん 8139)が LM で漢字(前身 5238/前進 6049)に劣るなら供給しない。漢字側は 前進+できる の 2 ノードが担う
    static let multiClauseSuruDerivedKanaSuffixes: [String] = [
        "できる", "できた", "できて", "できない", "できなかった", "できます", "できました", "できません", "できれば",
        "する", "した", "して", "しない", "しなかった", "します", "しました", "しません", "すれば", "しよう", "しろ",
        "される", "された", "されて", "されない", "させる", "させた", "させて"
    ]
    static let multiClauseCaseParticleSurfaces: Set<String> = [
        "に", "を", "が", "へ", "と", "で", "は", "も", "から", "まで", "より"
    ]
    // 単独のバラ母音(あいうえお)。学習した接頭語(酒造所=しゅぞうじょ)より1モーラ長い入力
    // (しゅぞうじょう)で、末尾に余る母音がこれ。漢字語直後の単独バラ母音ノードは余りモーラの
    // 誤分割なので落とす。助詞(が/を/か/わ/の…)や助動詞(た/て/だ)は母音でないため保護される。
    static let multiClauseDanglingVowelKana: Set<String> = ["あ", "い", "う", "え", "お"]
    // 複合助詞(格助詞+係助詞は/も)。Sudachi は「に+は」に分割するため word_costs に無く、
    // 連文節では単位ノードを組めない。結果「べんりにはなったね」が「便利に放ったね」に化ける
    // (はなった が動詞1ノードに吸われ、に→は の1遷移分だけ得をする)。素通り(7000/字)で
    // 既にノード自体は列挙されるので、ここでは (1) 安価にクランプして単位ノードを競争させ、
    // (2) 直後の述語に格助詞と同じ活用割引を効かせる。文頭(BOS 直後)はクランプせず、
    // 「でも→デモ」「では→出は」等の文頭巻き添えを防ぐ。
    static let multiClauseCompoundParticles: Set<String> = [
        "には", "にも", "では", "でも", "とは", "とも",
        "へは", "へも", "からは", "からも", "までは", "までも", "よりは",
        // とか(並立・例示の副助詞): 辞書ではかなが収穫底値(wc 10828)で LM 未収録、渡河/都下 等の名詞に負けて
        // さんこうにしたとかなのかな が と+仮名+のかな に割れていた(ユーザ報告 2740)
        "とか",
        // にて(場所・手段の格助詞): 派生の 烹て(にる の異体字。定額)が安く、たんくにてじゅくせい が タンク烹て熟成 だった
        // (3800、一括検査 3767)
        "にて"
    ]
    // 複合助詞ノードのクランプ後コスト。名詞→格助詞の実 bigram(便利→に=1427 等)より
    // 安くして単位経路を勝たせる一方、極端に安くして別解を歪めない中庸値。
    static let multiClauseCompoundParticleCost = 1200
    // 複合助詞クランプの下限に足す係助詞(は/も)ぶんのコスト。基底の格助詞 bigram(日→と 2746)にこれを足した値と
    // 1200 の大きい方でクランプする(2820)
    static let multiClauseCompoundParticleBindingParticleCost = 900
    // 述語+と(条件)の直後の 1 字終助詞(しておかないとな)。かな素通り 7000 から 名(bigram 経由 約 4500)を下回る水準まで下げる(2820)
    static let multiClauseFinalParticleAfterConditionalToReadings: Set<String> = ["な", "ね", "よ"]
    static let multiClauseFinalParticleAfterConditionalToBonus = 5000
    // 準体の ん の直後に来る文字(んだ/んでしょ/んじゃ/んか/んの/んな/んよ/んね/んけど)。これ以外(だったん+そば)は準体扱いしない(2834)
    static let multiClauseJuntaiNFollowerCharacters: Set<Character> = ["だ", "で", "じ", "か", "の", "な", "よ", "ね", "け"]
    // かな識別の 〜たん 縮約ノード(みたん)への加算。漢字述語+ん の分割(見た+ん、ん は上のクランプで 666)を上回る幅(2834)
    static let multiClauseKanaTanContractionPenalty = 1000
    // 語の前や後ろに付いて語を作る 1 字(両/最/港/橋/館/艦/庁/邸)の、付くときの読み(読み → 表記)。中身は
    // Rules/productive_affix_readings.tsv。Sudachi の読みごとの語コストが高く、連文節の辞書の語の TopK(14)から漏れるので、
    // 漏れても格子に入れる(両 は 2836、港 は 3397、橋 は 4215。TopK の選別を LM 順に変える案は 見/機/男 などの頻出の 1 字が
    // 入り込んで全網 20 件退行したので、opt-in の表にした)。4265 で表にして 館/艦/庁/邸 を足し、語の直後では
    // 読み跨ぎの bigram の遮断(crossReadingBigramDenied)も外す(物産→館 1176 があるのに、館 が格子に無く 物産感 だった)
    static let multiClauseAlwaysSuppliedPrefixSurfacesByReading: [String: Set<String>] = {
        var surfacesByReading: [String: Set<String>] = [:]
        for (reading, surfaces) in ReadingSurfaces(ConversionRuleTables.productiveAffixReadings) {
            surfacesByReading[reading, default: []].formUnion(surfaces)
        }
        return surfacesByReading
    }()
    static let multiClauseProductiveAffixReadingsBySurface: [String: Set<String>] = {
        var readingsBySurface: [String: Set<String>] = [:]
        for (reading, surfaces) in multiClauseAlwaysSuppliedPrefixSurfacesByReading {
            for surface in surfaces { readingsBySurface[surface, default: []].insert(reading) }
        }
        return readingsBySurface
    }()
    // 名詞の直後に付く 1 字の加点(表記 → 読み、加点、前の語の条件)。中身は Rules/noun_suffix_bonuses.tsv(4265)。
    // わいんさい が ワイン際、にいがたまい が 新潟マイ、やまだてい が 山田帝 だった。前の語が名詞(isNounTailForSuffix か isKanaNoun)で、
    // 後ろが文の終わりか助詞のときだけ(数、活用形の後ろは対象外。見た際/その際/三枚 はそのまま)
    // 前の語の条件は、どの名詞でも(anyNoun)、姓、かな の名詞、名詞でない かな の語、カタカナだけの語(4267)、名詞の組(4267)、
    // 数+助数詞 の 1 語(4268)
    enum NounSuffixCondition { case anyNoun, surname, kanaNoun, kanaWord, katakanaWord, numeralCompound, nounClass(Set<String>) }
    static let multiClauseNounSuffixBonusesBySurface: [String: [(reading: String, bonus: Int, condition: NounSuffixCondition)]] = {
        var entriesBySurface: [String: [(reading: String, bonus: Int, condition: NounSuffixCondition)]] = [:]
        for (key, bonuses) in ConversionRuleTables.nounSuffixBonuses.rows {
            var condition = NounSuffixCondition.anyNoun
            var reading = key
            if let colon = key.lastIndex(of: ":") {
                reading = String(key[key.index(after: colon)...])
                switch String(key[..<colon]) {
                case "姓": condition = .surname
                case "かな": condition = .kanaNoun
                case "かな語": condition = .kanaWord
                case "カタカナ": condition = .katakanaWord
                case "数": condition = .numeralCompound
                case let name: condition = .nounClass(multiClauseNounClasses[name] ?? [])
                }
            }
            for bonus in bonuses {
                entriesBySurface[bonus.surface, default: []].append((reading, bonus.weight, condition))
            }
        }
        return entriesBySurface
    }()
    // 名詞の組(組の名前 → 名詞)。中身は Rules/noun_classes.tsv(4267)。言語モデルに 2 語の記録が無く、前の名詞の意味で
    // 後ろの字が決まる組(部門間/親子間)のために、名詞を 1 か所に並べて noun_suffix_bonuses.tsv の 組の名前:読み の行から引く
    static let multiClauseNounClasses: [String: Set<String>] = {
        var membersByName: [String: Set<String>] = [:]
        for (name, members) in ReadingSurfaces(ConversionRuleTables.nounClasses) {
            membersByName[name] = Set(members)
        }
        return membersByName
    }()
    // 産地として言う地名(読み → 表記)。中身は Rules/produce_origin_places.tsv(4267、ユーザ報告)。にいがたさん が 新潟さん、
    // あおもりさん が 青森さん だった。この語の直後の さん は 産 を先にする(姓・名でもある語でも。表に書くかどうかで決める)。
    // 地名の表の語すべてに広げると きたがわさん が 北側産、しょうわさんねん が 昭和産年 になる(4265)
    static let multiClauseProduceOriginPlaceSurfacesByReading: [String: Set<String>] = {
        var surfacesByReading: [String: Set<String>] = [:]
        for (reading, surfaces) in ReadingSurfaces(ConversionRuleTables.produceOriginPlaces) {
            surfacesByReading[reading, default: []].formUnion(surfaces)
        }
        return surfacesByReading
    }()
    // カタカナの単位(数の後ろで 1 語に組む。メートル/キロ/グラム)。カタカナ語の直後の加点(トップ級)から除く(4267)
    static let multiClauseKatakanaUnitSurfaces: Set<String> = Set(kanaNumeralUnitSurfacesByReading.flatMap(\.surfaces)).union(["トン"])
    static func isProduceOriginPlace(reading: String, surface: String) -> Bool {
        multiClauseProduceOriginPlaceSurfacesByReading[reading]?.contains(surface) == true
    }
    // 付く字で割った形(歴史+館)は、同じ区間に辞書の 1 語(歴史観)があるときは先頭にしない(4265)。歴史→館 2411 の記録で
    // れきしかん が 歴史館 になった(歴史観 は語コスト 12515 の 1 語)。1 語の側が先、割った形は 2 番め以降
    static let multiClauseAffixSplitOverWholeWordPenalty = 3000
    // 終助詞 な/ね/よ+引用の と(平凡だなと思う。4265、ユーザ報告)。な→と 3444 は連体形の な の記録が混ざって高く、
    // へいぼんだな は 平凡だな なのに、へいぼんだなと が 平凡ダナと だった(ダナ→と 2599)。だ・です・述語の直後の な/ね/よ に
    // 続く と は引用なので、名詞→と 並みの値にする
    static let multiClauseQuotativeToAfterFinalParticleCost = 1500
    // 指示語(その/この/あの)+間(かん)の加点(4266、ユーザ指定)。そのかん が その官、このかん が この官 だった。間(かん)は語コスト 9500 で、
    // 2 字の かな の直後では 2 語の記録を使わない(の→間 は あいだ の記録)。後ろが文の終わりか助詞のときだけ
    // (語として登録すると このかんじをよむ が この間時を読む、そのかんばんと が その間バント になった)
    static let multiClauseDemonstrativeKanBonus = 4500
    // 超+形容動詞の語幹 の判定に使う その語→な の上限(4265)。共通の 2000 では 心配 2261 が外れて ちょうしんぱい が 長心配 だった。
    // 名詞は 子供 3050、問題 3121、普通 3256、人気 3470
    static let multiClauseChouNaAdjectiveBigramThreshold = 2600
    // 外来語にしか無い拗音(ピュア/ミュスカ/フュメ/デュポン。4265)。長音も小書きの母音も無いので外来語と見なされず、
    // 辞書のカタカナの語(ピュイ)に『何でもカタカナ化』の減点 3000 が掛かって、ぴゅいさん が ぴゅ+遺産 だった(ユーザ報告)
    static let multiClauseLoanwordDigraphs: [String] = ["ぴゅ", "みゅ", "ふゅ", "てゅ", "でゅ"]
    // 名詞の終わりの字か(漢字かカタカナ。数の字は除く)
    static func isNounTailCharacter(_ surface: String) -> Bool {
        guard let last = surface.unicodeScalars.last else { return false }
        if ("ァ"..."ヺ").contains(last) || last == "ー" { return true }
        guard (0x4E00...0x9FFF).contains(last.value) || last == "々" else { return false }
        return !"一二三四五六七八九十百千万億兆〇".unicodeScalars.contains(last)
    }
    // 1 字の接尾を付ける名詞か。2 字以上で、数+1 字(7時/七時/五月)でない語(こきゅう が 小+級、しちじかん が 7時+感 になった。4265)
    static func isNounTailForSuffix(_ surface: String) -> Bool {
        guard surface.count >= 2,
            !surface.dropLast().allSatisfy({ $0.isNumber || multiClauseCounterNumeralCharacters.contains($0) }) else { return false }
        return isNounTailCharacter(surface)
    }
    // 名詞の直後の加点を掛けるときの、後ろの字(助詞の頭。文の終わりも可)
    static let multiClauseNounSuffixFollowerCharacters: Set<Character> = ["の", "が", "を", "は", "に", "で", "と", "も", "へ", "や", "だ"]
    // 変種の並びだけを下げる隣接ペア(prev\t表層 → 加算)。DP の最良経路は別の規則で守られている
    // (三分の一 は直前が 分 のとき免除)が、変種順は各ノードの素のコスト差で決まるため DP 側の減点が
    // 届かない。島の一はいいね で 一 が 市 より前に並ぶのを直す(ユーザ指定 3 番目以降。2880)
    static let multiClauseVariantDemotionPairs: [String: Int] = [
        "の\t一": 2500,
        // の+もの の変種は 物 を 者 より先に(東京の物よね→東京の者よね。差 211。ユーザ指定 3617)。最良経路(者 が LM で先の文)はそのまま
        "の\t者": 400,
        // に+着た/着て/着る は変種に出さない(着る は を を取る。沖縄に着たばかりの頃 が 来た と同点で 2 番目だった。ユーザ報告 3630)。
        // 最良経路は に→来た のカ変供給が勝つが、変種は素のコスト差(同点)で並ぶため上限 4000 超で落とす
        "に\t着た": 4500, "に\t着て": 4500, "に\t着る": 4500,
        // 小説+描いて/掻いて/買い手 は変種に出さない(小説を描く とは言わない。3767、ユーザ指定)。上限 4000 を超えるので変種から落ちる
        "小説\t描いて": 5000, "小説\t掻いて": 5000, "小説\t買い手": 5000, "小説\t買手": 5000, "小説\t飼手": 5000
    ]
    // 方向・位置の 1 字漢字の直後のカタカナ語(下フリック/左スワイプ/前ページ)の複合名詞ボーナス(2820)。
    // した(し+た 3284)と 下(4832)の差 1548 を埋めて余る幅
    static let multiClauseDirectionalPrefixSurfaces: Set<String> = ["下", "上", "左", "右", "前", "後", "横", "縦", "内", "外", "逆"]
    // 接頭辞用法の読み(2876)。読みを見ないと 内(ない)+ワイン にも加点され、
    // 「地理的表示のないワイン」が 地理的表示の内ワイン になっていた(抜き取り検査)。
    // 接頭辞として立つのは訓読み(うちポケット/したフリック)で、音読みの 内(ない)は接尾用法
    static let multiClauseDirectionalPrefixReadings: [String: Set<String>] = [
        "下": ["した"], "上": ["うえ"], "左": ["ひだり"], "右": ["みぎ"], "前": ["まえ"],
        "後": ["うしろ", "あと"], "横": ["よこ"], "縦": ["たて"], "内": ["うち"], "外": ["そと"], "逆": ["ぎゃく"]
    ]
    static let multiClauseDirectionalPrefixKatakanaCompoundBonus = 2500
    // 名詞化節(準体助詞の+係/格助詞)。述語形(動詞終止形/形容詞/タ形)直後の
    // のが/のは/のを/のも/のに は「炊くのが好き」型の名詞化でかな単位が正書。Sudachi は
    // の+が に分割するため word_costs に無く、動詞→の の bigram も未観測が多い
    // (Wikipedia は名詞文体)ため、名詞側だけ bigram(宅→の 1484)で安くなり
    // 宅のが好き/核のが好き 等へ逆転する。述語形の直後に限り単位ノードを安価に
    // クランプする(名詞直後はクランプせず通常経路のまま)。
    // のにー は詠嘆の長音形(よめればいいのにー)。のに だけだと ー が余って
    // いいの→飯野(人名収穫 wc9141)+に+ー の分割に負ける(2538)。
    static let multiClauseNominalizerSurfaces: Set<String> = ["のが", "のは", "のを", "のも", "のに", "のにー"]
    static let multiClauseNominalizerAfterPredicateCost = 1200
    // 希望の たい は かなの単独ノード(覚えて+おき+たい)で、辞書の述語でも活用派生でもないため、上のクランプが掛からず
    // たい→のは が 8700 だった。1 ノードの 起きたい→のは(1200)に負け、おさえておきたいのは が 抑えて起きたいのは に
    // なっていた(learningBOX 検査 3693)
    static let multiClauseKanaAuxiliaryPredicateSurfaces: Set<String> = ["たい", "たかった"]
    // 説明・詠嘆の終助詞連結「のね/のよ」。用言の辞書形述語(重い 等、inflection_classes
    // 登録)直後に限り単位ノードとして安価にする(おもいのね→重いのね)。名詞(思い)は
    // 表層末尾が い でも辞書形述語ではないため対象外 — の+ね 分割の従来経路のまま
    // (思いの外/思いのまま 等の名詞+の を歪めない)。
    static let multiClauseExplanatoryFinalSurfaces: Set<String> = ["のね", "のよ"]
    // かな表記が主の述語動詞の識別。inflection_classes に (かな, かな) 登録が無く辞書形述語
    // 判定が false になるが、のね/のよ クランプ・床免除の対象として辞書形述語扱いにする
    // (あるのね→有るのね 逆転の防止)。漢字が主の動詞(買う/見る 等)は含めない。
    // する を追加(2618): するのね→擦るのね — かな する は述語判定されず のね クランプが
    // 擦る(辞書形述語)側だけに効いていた
    // かかる を追加(2777): おかねかかるのね→お金係るのね — かな かかる(時間/お金がかかる はかなが主)は
    // 述語判定されず のね クランプが 係る/掛かる 側だけに効いていた
    // やる を追加(3037): どうやるか→同やるか — curated かな やる(misc)は述語判定されず、単漢字名詞→動詞の
    // 無助詞接続の減点(同/道/銅+やる)が掛からなかった。読む(活用派生)では掛かって どう読むか になる
    // なし(無し/ない の文語終止形。口語の「〜なしか」「〜なしよね」): 述語扱いにしないと直後の か が素通り(3565+500)で、
    // どうがもなしか が 動画も名しか(名→しか の bigram)に負けていた(ユーザ報告 3225)
    // やめる を追加(3639): seed をかな先頭にしても、述語判定されないかな やめる は文末(EOS)が 止める より 35 高く
    // かいしゃをやめる が 会社を止める のままだった
    // もいる を追加(4218、ユーザ報告): misc の かな の句 もいる(〜もいる)は述語判定されず、後ろの もん(もの)が安くならなかった
    // (へんなこというひともいるもんだね が 変なこと言う人もいる揉んだね。いるもんだね/よくやるもんだね は元から かな)
    // なる を追加(4243、ユーザ報告): かなの なる は述語判定されず、述語の直後の引用の って の割引が 成る にだけ付いて
    // なるって が 成るって、なるってことがわかってない が 成るってことが分かってない、そうなるって が そう成るって だった
    // (語だけの なる は かな が先頭)。seed に なる を書く方法は なるよ/なるね が 奈留よ/奈留ね になって使えなかった
    static let multiClauseKanaPredicateIdentities: Set<String> = ["ある", "する", "かかる", "やる", "なし", "やめる", "もいる", "なる"]
    // 文頭(読みの先頭から始まるノード)だけ述語として扱うかな(3994、ユーザ指定 いるのは を先頭に)。いるのだ/いるのです が 居るのだ
    // だった(のだ の述語の加点が 居る にだけ付く)。文の中でも述語にすると 的をいる(射る)が崩れた
    static let multiClauseSentenceInitialKanaPredicateIdentities: Set<String> = ["いる"]
    static let multiClauseSentenceInitialKanaIruCost = 6400

    // 同音異義 あう の出し分け(best-effort): 前の名詞が人物なら 会う、それ以外は 合う を優先。
    // 辞書に動物性タグが無く助詞跨ぎ bigram も無いため、名詞の人物性を語彙+敬称接尾で近似する。
    // あう の活用読み(会う/合う が競合する形)。この読みのノードのみ調整対象。
    static let multiClauseAuVerbReadings: Set<String> = [
        "あう", "あった", "あって", "あい", "あいたい", "あいました", "あいます",
        "あわない", "あえる", "あえば", "あおう", "あわ", "あえ", "あいそう", "あってる"
    ]
    // 人物・役柄の名詞(会う を取りやすい)。網羅は不可能なので高頻度語を近似列挙。
    static let multiClausePersonNounSurfaces: Set<String> = [
        "人", "友達", "友人", "彼", "彼女", "彼氏", "皆", "みんな", "皆さん", "家族",
        "先生", "父", "母", "親", "兄", "姉", "弟", "妹", "息子", "娘", "子", "子供",
        "客", "お客", "自分", "僕", "私", "俺", "君", "あなた", "誰", "仲間", "恋人",
        "上司", "部下", "同僚", "先輩", "後輩", "夫", "妻", "社長", "部長", "課長",
        "祖父", "祖母", "叔父", "叔母", "医者", "店員", "神", "人々", "みな"
    ]
    // 人物を示す敬称・呼称の接尾(名前+これ で人物と判断)。
    static let multiClausePersonHonorificSuffixes: [String] = [
        "さん", "くん", "君", "ちゃん", "様", "さま", "氏", "先生", "せんせい", "殿"
    ]
    // 会う/合う のどちらの活用形かの判定(表層の先頭漢字で見る)。
    static func auVerbLeadingKanji(of surface: String) -> Character? {
        guard let first = surface.first, first == "会" || first == "合" else {
            return nil
        }
        return first
    }
    // 時間経過の名詞(直後の たつ 活用は 経つ が正書。立つ/建つ は不自然)。
    static let multiClauseTemporalElapseNounSurfaces: Set<String> = [
        "時間", "時", "月日", "年月", "歳月", "日にち", "日数", "とき", "日"
    ]
    // たつ 活用の表層先頭漢字(経 以外の たつ 族への減点判定に使う)。
    private static let tatsuVerbLeadingKanjiSet: Set<Character> = Set("立建経断絶発起勃佇")
    static func tatsuVerbLeadingKanji(of surface: String) -> Character? {
        guard let first = surface.first,
            tatsuVerbLeadingKanjiSet.contains(first) else {
            return nil
        }
        return first
    }
    // 名詞表層が人物らしいか(語彙一致 or 敬称接尾 or 敬称単独ノード)。
    // 田中さん が 田中+さん に分割されると直前ノードが「さん」単独になるため、敬称そのものも
    // 人物シグナルとして扱う(名前は無限で網羅できないが 敬称付きは高確度で人物)。
    static func isPersonLikeNounSurface(_ surface: String) -> Bool {
        if multiClausePersonNounSurfaces.contains(surface) {
            return true
        }
        if multiClausePersonHonorificSuffixes.contains(surface) {
            return true
        }
        for suffix in multiClausePersonHonorificSuffixes where surface.count > suffix.count && surface.hasSuffix(suffix) {
            return true
        }
        return false
    }
    // あう の出し分けペナルティ。LM 差(に→会っ/合っ が約90)を確実に超え、かつ他の
    // 構造(床/クランプ)を乱さない中庸値。非優先側の 会/合 表層にだけ課す。
    static let multiClauseAuPersonMismatchPenalty = 900
    // b2 活用供給のスパン先頭(seed/辞書順で最優先)の活用形に与える連文節ボーナス。
    // 同音活用(使えた/仕えた/支えた)が僅差 LM で沈むのを人手の並びで是正。汎用適用は
    // 見た/呼んだ 等の別動詞を潰すため、下記 allowlist の基底読みに限定する。
    // 分割経路([支え][た] の 支え→た bigram)まで覆すため大きめの値が要る。
    static let multiClausePreferredInflectionBonus = 800
    // 連文節でも seed 順を勝たせたい活用の基底読み(オプトイン)。span を脱活用して
    // ここに含まれる基底になる場合のみ、スパン先頭活用形にボーナスを与える。
    // たつ: せきをたつ→籍を絶つ(を→絶つ 4890 < を→立つ 5988、籍→を 483 < 席→を 1156 の
    // Wikipedia 統計)。seed たつ={立つ,経つ,建つ} の先頭 立つ 族を連文節でも優先(2663)
    // おきる: おきた の辞書登録は 沖田/オキタ/置田 と固有名詞ばかりで、起きた は活用供給のため
    // LM 未収録扱い(派生OOV 7200)になり、Wikipedia 観測済みの 沖田 に一律負けていた。
    // おきたきがする→沖田気がする、おきたところ→沖田ところ になっていた(ユーザ報告 2753)
    // ためす: ためしたことない が連文節で かな ためした/為した に負け、単文節では先頭の 試した が
    // 連文節の上位4件にも入っていなかった(ユーザ報告 2756)
    // seed が漢字を先頭・かなを 2 番めに置く動詞(繋がる、つながる)で、活用形のかな(つながってる)も格子に載せる基底の読み(3799、
    // ユーザ報告: つながってるほう の 2 番めに つながってる方 が出ず、繋がってる法 だった)。かなの活用形は、活用エンジンがかなを
    // 第 1 候補にした読みだけ載せているので、漢字を先にした途端にかなのノードが無くなる。値段は他の派生と同じ定額で、
    // 並びは列挙順(漢字が先)
    static let multiClauseKanaSecondInflectionBaseReadings: Set<String> = ["つながる"]
    // 上の 2 つの表の読みの頭の字(区間ごとの照合を、頭の字が合わない区間で省く。3849)
    static let multiClauseSeedOrderBaseReadingFirstCharacters: Set<Character> = Set(
        (multiClauseSeedOrderInflectionBaseReadings.union(multiClauseKanaSecondInflectionBaseReadings)).compactMap(\.first)
    )
    static let multiClauseSeedOrderInflectionBaseReadings: Set<String> = [
        "おくる",  // おくれない seed(送れない/遅れない/贈れない/後れない)の先頭に連文節でもボーナス(2910)
"つかえる", "おく", "たつ", "おきる", "ためす",
        "さます",  // 連文節でも 冷ます を先に(お湯を覚まして だった。目を のときは連語の表で 醒ます。3840)
    ]
    // いう の未然形(いわず/いわない/いわなくて/いわれる)はかなより漢字(言わ〜)が正書。いう(3293)が
    // 言う(4804)より LM 優位なためかな活用形も供給され、OOV 同点で列挙順のかなが勝っていた
    // (いわずに→いわずに。2881 ユーザ報告)。同点を割るだけの小さな減点。という/そういう(かなが正書)は
    // 未然形でないので触れない
    static let multiClauseKanaIrrealisIuPenalty = 300
    // (b2b) 未代表族の追加供給に先行ボーナス(800)を与える基底読みのopt-in。
    // 上の seed順allowlist と分離する — 共用すると主ループのspan判定(脱活用先が一致)が
    // 既存族の先頭(這ったら)にも同じボーナスを与えて同点に戻る(2424の検証で確認)。
    // 無差別に与えると 有った/要った/足って 等22件が退行するため、必ずopt-inで運用する。
    // まつ: まって/まっている/まった が 舞う(まう)族に先を越されていた。ルール定義順が
    // う→…→つ のため 舞って が先に立つが、LM は 待つ(6049)/待ち(5928)が 舞う(6578)/
    // 舞い(7446)より優勢で、日常頻度も 待つ が上(2495)
    // すくない: すくなかった/すくなかったので が ルール定義順で 酸い族(酸くなかった)に
    // 先を越されていた(酸い は LM 未収録のレア語、少ない は unigram 4804 の最頻出語)。
    // 少ない族を昇格(単文節の列挙順と連文節 b2 の両方に効く。2535)
    // くう: 悔いる族(vowelStem ルールが先)より 食う族 を先頭に(くいたくなって 等。2647)
    // くる: きて/きてます が 着る族(vowelStem ルールが先)と名詞の後で同点(派生定額)になり 種類着てます が先頭だった。
    // LM は 来る 5510 < 着る 6530 で日常頻度も 来る が上(ユーザ報告 2910)。を の後(服を着て)は下の prefix pair bonus で 着 を守る
    // おきる を足す案は撤回(2973): 棚に置きます→棚に起きます、本を置きますか→本を起きますか に
    // なる。おく と両方に先行ボーナスが乗ると 起きる 側が全面的に勝ってしまう
    // うる: うってる/うってた が 打ってる(うつ族)と 売ってる(うる族)の派生定額 7200 で同点になり、列挙順で 打 が勝っていた。
    // うっている は 売っている が先頭で、てる 縮約だけ食い違っていた(ユーザ報告 3330: 切り身を打ってる/打ってる店)。
    // 売る族を昇格し、打つ が自然な目的語(釘/ボール/鉄砲…)は下の を を挟む連語(\t打)で守る
    // 4081(ユーザ指定)で逆にした: うった/うって/うってる など重なる活用形はどれも 打つ を先に(打つ のほうが頻度がずっと高い)。
    // 本を売った のように目的語で決まる文は連語の表で 売る
    static let multiClauseInflectionFamilyPreferenceBaseReadings: Set<String> = ["はる", "おく", "まつ", "すくない", "くう", "くる", "うつ"]
    // 読みの接頭で限定した族の優先(3270): つき で始まる活用(付きやすい/付きました/付きます)は五段 付く を一段 尽きる より先に。
    // 族ごと優先(3251 で試した)だと つかれた が 付かれた になる(疲れた が負ける)ので、つき 始まりの読みに限る
    static let inflectionFamilyPreferenceByReadingPrefix: [String: String] = ["つく": "つき"]
    // いきた で始まる活用(行きたくない/行きたくて/行きたかった)は五段 行く の先頭の表記(行き〜)を一段 生きる より先に(3957、ユーザ指定)。
    // いきたい と いきたくなる は seed で 行き〜 が先頭なのに、ほかの形は規則の定義順(一段が先)で 生きたくない が先頭、行きたくない が
    // 4 番めだった。連文節(学校に行きたくない)は元から 行き が先頭。族ごと前に出すと 逝き/往き/去き が 生きたくない より前に並ぶので、
    // 先頭の表記だけを前に出す
    static let inflectionFamilyLeadPreferenceByReadingPrefix: [String: String] = ["いく": "いきた"]
    // 未代表族の追加供給(b2b)を、寄与基底の LM 優劣ゲート抜きで許す基底読み(2980、ユーザ報告
    // ひんぱんにおきますか)。おきます の族は 置く が上の族選好で先頭に固まり、surface モードでは
    // 異体(擱きます/於きます)まで昇格して topK=3 を使い切るため 起きます がノードとして立たず、
    // 地震が起きます/事件が起きました/朝早く起きます も surface では作れなかった
    // (normalise は 擱く が normalized タグを持たないため 3 枠目に滑り込んでいた)。
    // b2b の既定ゲート(familyKey < 既代表の最小)は 置く(LM 優勢)に阻まれて発動しない。
    // 供給を足すだけでボーナスは与えない(順位は DP と既存の連語ボーナスに委ねる)
    static let multiClauseInflectionFamilySupplyBaseReadings: Set<String> = ["おきる"]
    // 連文節でも seed 先頭の「名詞」を勝たせたい読み(オプトイン)と読み別ボーナス値。
    // 数量詞複合(2本/二本)や分割に押されて seed 既定(日本)が沈むのを是正する。
    // a2 seed の先頭候補ノードにボーナス。既定は 800(multiClausePreferredInflectionBonus と同値)。
    // そうりょう は Wikipedia の観測 bigram(総量→は700/の875/が・を1424)が日常頻度(送料)と
    // 系統的に食い違う語で、最大不利 ≈3950(uni差966+の差2985)を超える 4200 で全助詞文脈を反転
    // (ユーザ要望: 学習なしで 送料の が一発)。
    // 短spanレア読み床上げの免除(読み→表層)。Sudachi の読み別 word_cost が実勢と大きく乖離して
    // いる語だけ opt-in で外す。向き は unigram 5555 で 無機(6037)/無期(7143)/剥き(7216)より
    // 安いのに読み別 wc 7924 で床上げされ、こっちむき→こっち無機/こっちむきに→こっち剥きに に
    // なっていた。seed 掲載語を一律免除する案は いくのが好き/いるので/うちで水を使う/
    // とり忘れてる 等7件が退行したため不可(2499)。
    // 逆に、辞書形述語の床上げ免除を取り消す語(読み→表層)。読み 2 字以下の辞書形述語は
    // 短spanレア読み床(isDictionaryFormPredicate 免除)からも読み跨ぎ遮断(reading.count >= 3)からも
    // 漏れて、主読みの unigram をそのまま借りる(1662 のコメント参照。2923 で一般化を見送った穴)。
    // 得る(える) は word_cost 9263/うる 9751 とどちらの読みも高いのに LM unigram 4907 が安く、
    // たっぷするときえる→タップするとき得る のように 形式名詞+得る の分割を勝たせていた
    // (ユーザ報告 3204)。実勢のある読み(居る(おる)/打つ(ぶつ))は入れない
    // ここに載せた組は読みの長さの制限(短 span)も外して床上げする(3327)。界(さかい) は読み別 wc 8456 なのに、
    // LM unigram 4954・界→の 827 は 世界/業界 の接辞用法(かい)の統計で、さかいの が 界の 先頭だった(ユーザ報告)
    static let multiClauseRareReadingFloorForcedSurfacesByReading: [String: Set<String>] = [
        "える": ["得る"],
        "さかい": ["界"],
        // 冊(さく)は seed で単文節に供給しただけで、unigram は さつ の統計。名詞+さく の 対処策 が 対処冊 になった(3648)
        "さく": ["冊"],
        // 小中(おなか)は名字の読みで、unigram は 小中学校(しょうちゅう)の統計。おなかに が 小中に 先頭だった(ユーザ指定 3897: お腹に詰めて)
        "おなか": ["小中"]
    ]

    static let multiClauseRareReadingFloorExemptSurfacesByReading: [String: Set<String>] = [
        "むき": ["向き"],
        // 岐阜(ぎふ) は読み別 wc 9219(収穫底値手前)で床上げされ、義父(7399)に負ける。
        // LM unigram は 岐阜 5733 と 義父 6658 より安く、地名として日常語(2879、ユーザ報告)
        "ぎふ": ["岐阜"],
        // 縁(ふち) は unigram 5639 で 淵 6438 より安いのに、読み別 wc 7553(主読み えん の統計)で床上げされ
        // ふちのこうか→淵の効果 になっていた(ユーザ報告 3108)
        "ふち": ["縁"],
        // 段(だん) は unigram 5091 の常用語なのに読み別 wc 8733 で床上げされ、ダン(wc 5385)に負けて
        // だんでならびます→ダンで並びます になっていた(マニュアル検査 14 件、2890)
        "だん": ["段"],
        // 時(じ) は unigram 3807 の最頻出語なのに読み別 wc 6156 で床上げされ、字(wc4066)に
        // 一律負けて 申し込み時 が 申し込み字 になっていた(名詞+時 接尾の一般対策。2535)
        "じ": ["時"],
        // 後(ご) は 受諾後/終了後/確認後 の接尾で常用だが、読み別 wc 6845 が最安読み あと(3995)から 2850 乖離して
        // 床上げされ、語(wc 4401)に常敗していた(じゅだくご→受諾語。ユーザ報告 3054)
        "ご": ["後"],
        // 系(uni3925)/計(uni5171)は接尾の最常用なのに wc(7051/7136)で床上げされ、
        // がめんけい→画面ケイ(wc5959)に負けていた(名詞+系/計 接尾の一般対策。2547)
        "けい": ["系", "計"],
        // 器具 は unigram 5885 で 危惧(6112)より安く単文節も rank0 なのに、読み別
        // wc が 器具7179 > 危惧6518 と実勢と逆で、床上げ後に逆転する。きぐなんて が
        // 危惧なんて になっていた(2583)
        "きぐ": ["器具"],
        // 用(よう) は名詞に広く付く接尾(unigram 4020)なのに読み別 wc 7143 で床上げされ、洋(wc 7027)に負けて
        // あかわいんよう→赤ワイン洋 になっていた。洋 は 太平洋/外洋 等の固定語の一部で生産的な接尾ではない(2813)
        "よう": ["用"],
        // 食い(くい) は 食う の連用形(unigram 6925)なのに読み別 wc 9019 で床上げされ、悔い(7159)に負けて
        // くいおわってる→悔い終わってる になっていた(ユーザ報告 2818)
        "くい": ["食い"],
        // 水(すい) は名詞に付く接尾(昆布水/炭酸水/レモン水。unigram 4621)なのに読み別 wc 7429 で床上げされ、
        // 錐(wc 7409、主読み)に 20 差で負けて こんぶすい→昆布錐 になっていた(ユーザ報告 2833)
        "すい": ["水"],
        // 例(れい) は unigram 4236 の常用語で Sudachi の読みも れい 1 つだけなのに wc 7566 で床上げされ、
        // 霊(wc 5656、uni 5845)に約 170 差で負けて しんだれいも→死んだ霊も になっていた(ユーザ報告 2837)
        "れい": ["例"],
        // 名(めい) は名詞に広く付く接尾(議員名/会社名/商品名/店名。unigram 4025)なのに読み別 wc 6830 で床上げされ、
        // 姪(wc 4230、主読み)に負けて ぎいんめい→議員姪 になっていた(ユーザ報告 2854)
        "めい": ["名"],
        // 選択(せんたく) は unigram 4895 で 洗濯(6049)より安いのに、読み別 wc が 選択6473 > 洗濯4012 と
        // 実勢の逆で、床上げ後に 6473 > 6049 と逆転する。こうほがせんたくされ が 候補が洗濯され に
        // なっていた(抜き取り検査 2859)。単文節の並び(辞書 rank は 洗濯 が先)は動かさない
        "せんたく": ["選択"],
        // 欄(らん) は名詞に付く接尾(候補欄/記入欄/備考欄。unigram 5539)なのに読み別 wc 6187 で床上げされ、
        // かな素通りの別分割に僅差で負けていた(こうほらんまで→候補らんまで。ユーザ報告 3123)
        "らん": ["欄"],
        // 背(せ) は LM 5820 で 畝6883/瀬6925 より 1000 以上安い最頻出語なのに、読み1字の床上げで
        // 読み別 wc 8098 に持ち上げられ、畝(7918)に 180 差で負けていた(せにしながら→畝にしながら。
        // ユーザ報告 2868)。背 の読みは せ だけで、読み跨ぎの疑いも無い
        "せ": ["背"]
    ]

    // 「先頭の語+格助詞1字」(かじゅうの/かじゅうを 等)の入力で、先頭文節の並びを単文節の最終順位に
    // 揃えるためのボーナス(2720)。単文節=辞書順+補正、連文節=LM で並べており、辞書全体の21%の読み
    // (4,895/23,340)で [語]+の の先頭が入れ替わる(かじゅう→果汁 / かじゅうの→荷重の: 荷重→の の
    // bigram 938 が 果汁→の 1562 より安い差 660)。助詞1字は語義をほとんど絞らないので、この場面では
    // 単文節の先頭を優先し、bigram 差がこの値を超える強い文脈だけ LM に従う。
    static let multiClauseSingleTopBeforeParticleBonus = 700
    // 同じ趣旨で、先頭だけで最良になる語(いい+感じ)を通る経路に差し替えてよい損失の上限(3424)。いいかんじの は
    // 感じ→の と 漢字→の の bigram 差 1094 から 前の部分の差 287 を引いた 807 で 漢字 に負けていた
    static let multiClauseLeadAloneBestBeforeParticleMaxLoss = 1000
    // 〜まち: 名詞に続く まち は生産的な接尾 待ち(順番待ち/返事待ち/効果測定待ち)だが、LM は
    // 町 4577 < 街 5103 < 待ち 5928 で、前の語→町 が未観測(=地名複合ではない)でも 町 を採り
    // 効果測定町/順番町 になっていた(ユーザ報告 2723)。前の語が漢字2字以上の名詞で、
    // 前の語→町/街 の bigram が未観測のときだけ 待ち を優先する(城下→町 1060 等の地名は無傷)。
    // 値の根拠: 待ち は2かなの短スパン床で word_cost 7877 に床上げされ(町 は 4577+500=5077)、
    // さらに 町→EOS 1794 の観測分で約160差 → 合計約3000を跨ぐ幅
    static let multiClauseWaitSuffixAfterNounBonus = 3200
    // 名詞+かん は接尾 感(サイズ感/スピード感/距離感)。LM は 官 5297 < 観 5446 < 感 5626 < 缶 5866 で
    // 感 が中位、さらに カン→は 1114 が 感→は 1780 より安いため さいずかんは が サイズカンは になっていた
    // (ユーザ報告 2850)。よく使う複合(スピード感 7079/距離感 7302/違和感 6347、逆に 空き缶 7489/図書館)は
    // LM が 1 語として持つので分割経路が勝たず、この加点は「LM の知らない新しい複合」にだけ効く。
    // 前の語→缶/館/管/観/官 が観測済み(映画→観/館 等の実在複合)なら触らない
    static let multiClauseFeelSuffixCompetitorSurfaces: [String] = ["缶", "館", "管", "観", "官", "巻", "韓"]
    static let multiClauseFeelSuffixAfterNounBonus = 1200
    // 名詞+ごと は接尾(括弧ごと/入力モードごと/秒ごと)。表記はかなが本則で、漢字の 毎 は使わない。
    // LM は かな ごと 4766 に対し 語 4085 が安く、括弧ごと入力 が 括弧+語+と+入力 に 1 点差で
    // 負けていた(毎 5440 も 秒毎に を先頭にしていた)。名詞の直後に限って かな ごと を加点し、
    // 分割(語+と)と 毎 の両方に勝たせる。文頭や かな断片の後には効かない(2859、抜き取り検査)
    static let multiClauseGotoSuffixAfterNounBonus = 1500
    // 名詞+欄(候補欄/記入欄/備考欄)と 名詞+製(樹脂製/鉄製/ガラス製)。どちらも生産的な接尾だが、LM が 1 語として
    // 知らない複合では読み別 wc(欄 6187/製 7346)で立つため、かな素通りの別分割や同音の名詞に僅差で負ける
    // (こうほらんまで→候補らんまで は 116 点差、じゅしせいの→樹脂清野。ユーザ報告 3123)。
    // 前の語が漢字 2 字以上かカタカナ語のときに加点する。bigram の有無では分けない ─ 樹脂→製 は観測済み(1194)
    // なのに短span床が勝って使われず、床免除を入れてもなお かな せい(6066)に 701 差で負けたため。
    // 実在の 1 語(特製/精製/混乱)は 1 ノードで立つのでこの規則に掛からない
    // 接尾の 家(か)は 1 字の漢字には付かない。画家/医家/一家/旧家 のような 1 字+家 の語は
    // すべて辞書に 1 語として在るので、分割で 1 字漢字+家 が組まれたらまず誤り
    // (さんかのしかた→三家の仕方。三(さん)+家(か) の 2 ノードが 参加 に 362 差で勝っていた。
    // ユーザ指摘 3203)
    static let multiClauseKaSuffixAfterSingleKanjiPenalty = 2000
    static let multiClauseNounKanjiSuffixAfterNounBonus = 1500
    // 漢字 2 字以上の名詞・カタカナ語の直後の 木(き)。読み き の 1 字の語は LM で 木(4548)がいちばん安く、機(6462)/気/期 より
    // 先に選ばれて、辞書に 1 語の登録が無い複合が全部 〜木 になっていた(ぶんせきき が 分析木、しきべつき が 識別木。
    // ユーザ報告 4235)。漢語の名詞に付く 木 は ぎ/ぼく と読み(解析木=かいせきぎ、流木=りゅうぼく)、
    // き と読む 植木/並木/庭木/材木 は辞書に 1 語で在るので、分割で 2 字以上の漢語+木(き) が組まれたらまず誤り。
    // 木 を下げるだけで、機/気/期/記 のどれが続くかは LM に任せる(機 を上げると 旅行記/成長期 の型を崩す)
    static let multiClauseTreeKiAfterKanjiNounPenalty = 2000
    // 体言直後のかなコピュラ・クラスタ(だよね/ですね 等の curated)は床 1500 の定額で prev との bigram を見ない。
    // だ 単独ノードなら 妥当→だ(1589)の bigram が効いて 妥当だ/妥当だよ が先頭なのに、だよね で 1 ノードになった途端
    // unigram 順(打倒 5967 < 妥当 6203)に戻って だとうだよね→打倒だよね が先頭だった(ユーザ報告 3214)。
    // 漢字体言の直後で prev→だ(です)の bigram が無いときだけ床を上げる(bigram のある prev は従来どおり 1500)
    static let multiClauseCopulaClusterNoHeadBigramPenalty = 800
    // 格助詞の直後で係助詞 は/も を呑んだ活用派生(に+食もう ← にはもう)の減点(2859、抜き取り検査)。
    // 格助詞+係助詞(には/にも/では/でも)は最頻の並びで、そこを跨いで動詞が始まる読みは稀。
    // ただし 学校に入る(にはいる)のような正当例があるので、剥がした残りがかな1語として
    // LM に強く在るときだけ発火させる(にはもう→もう 4963 は在る、にはいろう→いろう は無い)。
    // 入る/入った は辞書語・LM 既知なので活用派生の条件で外れる
    static let multiClauseBindingParticleSwallowedAfterCaseParticles: Set<String> = ["に", "で", "と", "へ", "から", "まで", "より"]
    static let multiClauseBindingParticleSwallowedRemainderMaxUnigram = 5000
    static let multiClauseBindingParticleSwallowedPenalty = 2500
    // 格助詞の直後に立つ裸のかな1字の減点(2868、ユーザ報告 かべをせにしながら→壁をせにしながら)。
    // を+せ の bigram(4322)は古語・助詞用法の統計で、これが 背(5236)に勝っていた。
    // 短spanレア読み床(かな せ の wc 8528)は bigram が観測されていると迂回されるため効かない。
    // 助詞・終助詞・助動詞など「1字で正当に立つかな」は multiClauseKanaIdentityFloorExemptReadings が
    // ちょうどその一覧なので、それを白名簿として使う(に/を/が/て/た/ん/か/ね… は無傷)
    static let multiClauseBareKanaAfterCaseParticlePenalty = 2000
    // 裸のバラ母音かな(あ/い/う/え)の直後の漢字語。え(unigram 5352)+文字(bigram 文字→や 2076)が
    // 絵文字(6633、絵文字→や は未観測)+や を 670 差で抜き、えもじや が え文字や になっていた(ユーザ報告 3246)。
    // 母音 1 字が漢字の内容語に助詞なしで直結する並びは、正しい語を割った残りかす。
    // お は接頭辞(お名前)なので対象外。末尾側の余り母音は multiClauseDanglingVowelKana で別途落とす
    static let multiClauseBareVowelKanaBeforeKanjiWordPenalty = 2000
    static let multiClauseBareVowelKanaBeforeKanjiWordReadings: Set<String> = ["あ", "い", "う", "え"]
    // 終助詞のかな(な/ね/よ 等)は節末にしか立たない。格助詞の直後に立って、さらに内容語が
    // 続く並びは、正しい語を割った残りかす(ひらきなおすとなおるか で と+な+居る が
    // と+直る を跨いでいた。居る(おる)は主読み いる の unigram を読み跨ぎで借りて安い)。
    // 上の「格助詞直後の裸のかな1字」減点は終助詞を白名簿で外している(いいなー/そうだよな を
    // 守るため)ので、その裏側の「後ろに内容語が続く」場合だけを補う。
    // 曖昧な さ(大きさ)/し(連用形)は入れない(2923)
    static let multiClauseFinalKanaParticlesBeforeContentWord: Set<String> = ["な", "ね", "よ", "わ", "ぞ", "ぜ"]
    static let multiClauseFinalParticleBeforeContentWordPenalty = 3000
    // 意志形(〜う/〜よう)+と+思う の加点(2973、ユーザ報告 いこうとおもったら→以降と思ったら)。
    // 「〜うと思う」は意志を述べる定型で、と思う の前に名詞は立たない(以降と思った は非文)。
    // LM は名詞が安い(以降 4513 対 行こう 6496)ので、活用で供給される意志形が一律負ける。
    // 読みの先読みで「この span の直後が とおも で始まる」ときだけ効かせる。
    // 値は実測の最大不利(約 2000)を超える幅
    static let multiClauseVolitionalBeforeOmouBonus = 2500
    static let multiClauseVolitionalBeforeOmouReadingPrefix = "とおも"
    // 裸のかな う(意志・推量の助動詞)の減点(2870、ユーザ報告 たかいのかうのか→高いのかうのか)。
    // う は述語の未然形にしか付かない(行こう/買おう)。独立ノードとして助詞やクラスタの
    // 直後に立つのは、正しい語(買う)の分断で出た残りかす。
    // 実測: 高い|のか|う|のか(14791)が 高い|の|買う|のか に約 200 差で勝っていた
    static let multiClauseBareVolitionalUAfterNonPredicatePenalty = 3000
    // のだ縮約の ん の直後に来る漢字の減点(2870、ユーザ報告 なににつかうんや→何に使うん屋)。
    // 単独の ん ノードは語頭禁止の免除により述語直後にしか生き残らず、その後ろに来るのは
    // コピュラ(だ/です)か終助詞(よ/ね/や/か)のかなだけ。接尾の 屋 や名詞が付く形は無い。
    // ん+だ には既にボーナス(multiClauseNominalizerNDaContinuationBonus)があり、その裏側
    static let multiClauseKanjiAfterNominalizerNPenalty = 3000
    // 補助形容詞のかな(やすい/にくい/づらい)が連用形以外の直後に立つときの減点
    // (2872、ユーザ報告 やすいのかうか→やすいの買うか)。かな やすい の unigram 4890 は
    // 「使いやすい」が A 単位で 使い+やすい に割れた統計で、単独の 安い(6114)より安く出る。
    // 補助形容詞は連用形にしか付かない(使いやすい/読みにくい)ので、文頭や助詞の直後に
    // 裸で立つのは形容詞(安い)の誤りとみなす。合成済みの1ノード(使いやすい)は表層が
    // 読みと違うので対象外
    static let multiClauseAuxiliaryAdjectiveKanaReadings: Set<String> = ["やすい", "にくい", "づらい"]
    static let multiClauseAuxiliaryAdjectiveKanaAfterNonContinuativePenalty = 2000
    // 補助形容詞の活用のかな 1 ノード(やすくなった/にくかった/づらければ 等。3653)。連文節は 安くなった/易くなった の
    // 漢字の 1 ノードしか持たず、かなは やすく+なった に割れて割高で、みやすくなった が 宮+酸くなった、
    // よみやすくなった が 読み安くなった だった(ユーザ報告)。上の減点と同じく連用形以外の直後では下げる(値段が安くなった)
    // 述語+の+だ 系(いらんのだけど/書くのです)。名詞+の(イランの)の Wikipedia 実績が強く、いらんのだけど が
    // イランのだけど だった(差 約 3000。ユーザ指定 3653)。だいとうりょう 等の名詞に続かないよう語尾を限る
    static let multiClauseNodaTails: [String] = ["だけど", "だけれど", "だから", "だよ", "だね", "だろう", "だった", "です", "でしょう"]
    static let multiClausePredicateNodaBonus = 3500
    static let multiClauseAuxiliaryAdjectiveKanaHeads: Set<Character> = ["や", "に", "づ"]
    // 連用形の送り仮名(い段・え段)。この字で終わる語(読み/分かり/使い/食べ)の直後の補助形容詞のかなは上げる。
    // よみにくくなった が よ+醜くなった(12516)に 読み+にくくなった(12956)が負けたので減点の取り消しに加えて 1000
    static let multiClauseContinuativeInflectionalKanaTails: Set<Character> = [
        "い", "き", "ぎ", "し", "じ", "ち", "に", "ひ", "び", "み", "り",
        "え", "け", "げ", "せ", "ぜ", "て", "で", "ね", "へ", "べ", "め", "れ"
    ]
    static let multiClauseAuxiliaryAdjectiveKanaAfterContinuativeKanaBonus = 1000
    // い段・え段のかなで終わるが連用形ではない語(副詞・助詞)。この直後の かな やすい/にくい は上の加点をせず、連用形でない語の
    // 直後として減点する(すこしやすい が 少しやすい、おもったよりやすい が 思ったよりやすい だった。安い を先に。4104、言い回しの検査)
    static let multiClauseNonContinuativeKanaTailSurfaces: Set<String> = [
        "少し", "すこし", "より", "あまり", "余り", "かなり", "やはり", "やっぱり", "つまり", "ばかり", "もし", "しかし", "ただし", "但し",
        "だけ", "まで", "とても", "すごく", "もっと", "ずっと", "いつも", "わりに", "割に", "意外に", "非常に", "本当に", "ほんとに", "特に",
    ]
    static let multiClauseAuxiliaryAdjectiveKanaInflectionPrefixes: [String] = [
        "やすく", "やすかっ", "やすけれ", "にくく", "にくかっ", "にくけれ", "づらく", "づらかっ", "づらけれ"
    ]
    static func isAuxiliaryAdjectiveKanaInflectionReading(_ reading: String) -> Bool {
        multiClauseAuxiliaryAdjectiveKanaInflectionPrefixes.contains(where: { reading.hasPrefix($0) })
    }
    // ほとんど使わない形容詞 酸い の活用(酸く/酸かった)。宮+酸くなった のような断片連結を作るので下げる(ユーザ報告 3653)
    static let multiClauseRareAdjectiveInflectionPrefixes: [String] = ["酸く", "酸かっ", "酸けれ"]
    static let multiClauseRareAdjectiveInflectionPenalty = 3000
    // 連体の な(大きな/小さな/静かな 等、漢字含み・2字以上・な終わり)の直後は名詞が続く。辞書形述語
    // (足る)や活用派生が続くのは非文なので減点し、おおきなたる→大きな足る を 大きな樽 に(2731)。
    // かなの な終わり(みんな 等の名詞)は対象外
    static let multiClausePredicateAfterAttributiveNaPenalty = 2500
    // 色+がかった(紫がかった/緑がかった/青みがかった): がかる は「〜の色を帯びる」の接尾動詞でかなが正書。
    // LM は が+買った/勝った を採り 紫が買った になっていた(ユーザ報告 2731)。色語(+み/味/色)の直後の
    // が の次に来る漢字表層(買った/勝った/掛かった 等)に減点し、seed の がかった かなノードに委ねる
    static let multiClauseColorTintStemSurfaces: Set<String> = {
        let bases = ["赤", "青", "緑", "紫", "黄", "白", "黒", "茶", "灰", "桃", "朱", "紺", "藍", "橙", "金", "銀", "銅", "銀", "緋", "翠", "碧"]
        var set = Set(bases)
        for base in bases {
            set.insert(base + "み"); set.insert(base + "味"); set.insert(base + "色")
        }
        return set
    }()
    static let multiClauseKanjiAfterColorGaPenalty = 3000
    // 一段動詞の文語命令形(〜けよ/〜べよ)の降格(3635)。語幹末の え段かな
    static let multiClauseVowelStemImperativeYoPenalty = 3500
    static let multiClauseVowelStemImperativeYoStemTails: Set<Character> = ["け", "げ", "せ", "ぜ", "ね", "べ", "ぺ", "め", "れ", "え", "へ"]   // て/で は 〜てよ(食べてよ)で正しいので入れない
    // 漢字名詞+複数の たち(地面師たち)のクランプ(3633)
    static let multiClausePluralSuffixAfterNounCost = 3000
    static let multiClausePluralSuffixKanaReadings: Set<String> = ["たち"]
    static let multiClauseSentenceFinalYoReadings: Set<String> = ["よ", "よね", "よな"]
    static let multiClauseKanaIkeAfterNegativeToBonus = 8000
    // 付き(つき)は名詞の直後にしか付かない接尾(保証付き)。文頭・格助詞の直後では 月(つき)より LM の 付き→の(1071)が
    // 安く、つきをしゅうかいする→付きを周回する、むじんきでつきのつち→で付きの土 だった(一括検査 3640b)。
    // 文頭と格助詞直後の 付き に減点
    static let multiClauseTsukiSuffixWithoutHostPenalty = 2500
    static let multiClauseTsukiSuffixSymbols: Set<String> = ["付き", "つき"]  // SID.付き/つき の記号表登録用
    static let multiClauseWariSymbols: Set<String> = ["割", "わり"]  // SID.割/わり の記号表登録用(3748)
    // かなの未然形(よば/とわ/おこなわ。LM にかな書きのトークンとして有る)+かな れ/れる/れた は、
    // 活用派生の 1 ノード(呼ばれる 5000)より かな断片の連鎖(よば 3636+れる 140)が安く、
    // と呼ばれる→とよばれる、行なわれている→おこなわれている だった(一括検査 3640b)。
    // かな断片の側に減点(漢字の派生ノードは触らない)
    static let multiClauseKanaIrrealisStemBeforePassivePenalty = 3000
    static let multiClauseKanaPassiveHeadReadings: Set<String> = ["れ", "れる", "れた", "れて", "れない", "れている", "れていた", "れます", "れず", "れぬ"]
    static let multiClauseKanaPassiveHeadReadingsID = MultiClauseIDSet(multiClauseKanaPassiveHeadReadings)
    // 遷移ごとに呼ぶので文字列の長さを数えない(呼び出し側で span の長さを見る)。末尾 1 スカラーだけ見る
    static let multiClauseIrrealisTailScalars: Set<Unicode.Scalar> = Set("あかさたなはまらがざだばぱわ".unicodeScalars)
    static func isKanaIrrealisStemReading(_ reading: String) -> Bool {
        guard let last = reading.unicodeScalars.last else { return false }
        return multiClauseIrrealisTailScalars.contains(last)
    }
    static let multiClauseColorTintStemBeforeGakaruBonus = 2500
    // かなの のか(疑問・説明の終端)の直後に漢字名詞は続かない(講習のか日 の か+日 断片。2736)。述語(食べる 等)や
    // 活用派生、かな表層は対象外。単独の か(赤か青 の「または」)は正当な用法が多いので対象にしない
    static let multiClauseNounAfterNokaPenalty = 3000
    // 格助詞 が/を の直後に係助詞・格助詞(は/も/が/を)が続く「がは」「をも」は非文(引用の「〜が」は 等を除く)。
    // まっくののほうがはやくから が 方が+は+約+から に割れて 早く が出なかった(ユーザ報告 2740)
    static let multiClauseParticleAfterCaseParticlePenalty = 2500
    // 上の減点の「直前」として認める、格助詞 が/を で終わる短いかな/漢字かな句(ほうが=方が 等の複合ノード込み)。
    // まんが(漫画)+は のような が 終わりの名詞は含めない
    static let multiClauseCaseParticleEndingPhrases: Set<String> = ["が", "を", "ほうが", "方が", "のが", "のを", "ことが", "ことを", "ものが", "ものを"]
    // が の直後の あった/あったり/あったら/あって は存在の ある(かな正書)が主(時間があった/元があったりして)。
    // 合う の慣用(気が合った/目が合った/サイズが合った/条件に合った)は直前の名詞で除外する(ユーザ指定 2740)
    static let multiClauseExistentialAttaReadings: Set<String> = ["あった", "あったり", "あったら", "あって", "あったんで", "あったので", "あったし"]
    static let multiClauseAuIdiomNounsBeforeGa: Set<String> = [
        "気", "目", "サイズ", "条件", "ピント", "息", "馬", "計算", "意見", "趣味", "波長", "辻褄", "反り", "肌", "口", "話", "足", "手", "都合",
        "予定", "リズム", "呼吸", "帳尻", "収支", "答え", "解", "寸法", "色", "味", "相性", "性格", "タイミング", "時間帯"
    ]
    static let multiClauseExistentialAttaAfterGaBonus = 1500
    // サ変名詞(漢字 2 字以上)の直後の きのう は 機能(保存機能/予約機能/翻訳機能/削除機能)。昨日 は会話の語の上限(4300)があり、
    // 保存→機能 の組が LM に無いと 保存昨日 になっていた(検索機能/通知機能 は組が LM にあって無事だった)。
    // 助詞を挟まずにサ変名詞へ 昨日 が続く形(予約昨日した)はまれ(4102、ユーザ報告: はっこうきのう が 醗酵昨日)
    static let multiClauseYesterdayAfterSuruNounPenalty = 2000
    // 文の頭の ご と読む漢字 1 字(後/語/五)+名詞 で、ご+その名詞 が辞書の語(ご都合/ご足労)のときは、丁寧の ご の語を先にする。
    // ご都合 は辞書の語コストが収穫帯(11360)で 9500 になり、後(4029)+都合 に負けて ごつごうがよければ が 後都合がよければ だった
    // (4095 では 後+面倒/不明/依頼 を組ごとに下げていた)。文の途中の 〜後+名詞(終了後確認します/食事後連絡します)は変えない(4103)
    static let multiClauseBOSGoKanjiBeforeHonorificNounPenalty = 4000
    // 様子・程度の副詞の直後の助詞 は(ゆっくり+は/もっと+は)はまれ。活用の 走った(派生の定額 7200)が は+知った(助詞の直後の派生 5000)に
    // 負けて ゆっくりはしった が ゆっくりは知った、もっとはしって が もっとは知って だった。彼は知った のような名詞の後ろの は は変えない。
    // ちょっとは/すこしは/よくは は言うので入れない(小説の全文の検査 4105)
    static let multiClauseAdverbsNotTakingTopicParticle: Set<String> = [
        "ゆっくり", "もっと", "いろいろ", "どんどん", "のんびり", "さっさと", "ぐんぐん", "まっすぐ", "真っ直ぐ", "そのまま", "一気に", "いっきに",
    ]
    static let multiClauseTopicParticleAfterMannerAdverbPenalty = 2000
    // 思い/想い(名詞)の直後のカタカナ語・漢字の名詞: 形容詞の 重い+名詞(おもいぶーつ が 思いブーツ、おもいがらすど が 思い硝子戸)。
    // 重い荷物 は組が LM にあって出ていた。思い出/思い違い は 1 語なので掛からない(4105)
    static let multiClauseOmoiNounBeforeKatakanaPenalty = 2000
    // カタカナの名(ナミ)。文の中のカタカナの人名は、強調の抑制と人名の切れ端の減点で立たない(してるなあ が しテルなあ になるのを防ぐ)。
    // 名と分かる場面(姓の直後、敬称の直前)だけ立てる: まつおかなみ が 松岡ナミ、なみさん が ナミさん。なみは/なみが は 波/並み のまま
    // (4107、ユーザ指定)
    static let multiClauseKatakanaGivenNames: Set<String> = ["ナミ"]
    // カタカナの都市・国の名で、同じ読みの漢字の語のほうが安いために強調のカタカナとして格子から外れていたもの
    // (カイロ 5889 対 回路 5158、ハイチ 6371 対 配置 4925)。外さずに費用で競わせる。費用では 回路/配置 に勝てないので
    // かいろをくむ/はいちをきめる は 回路/配置 のままで、行き先の言い方(に/へ+行く/住む など)だけ連語の表(manual.json)で立てる。
    // バンコク(対 万国)は seed に載せて外れなくしている(seed のコメント参照)。地名の表(place_names)で一律に外さないのは、
    // 表に メス/マン/ルイ/バラ/シナイ/トカイ のような、よく使う語と同じ読みの名が多いため(抑制されているカタカナの地名は 76 語で、
    // 名指しにできる数。ユーザ報告 4239)
    static let multiClauseKatakanaPlaceNamesNotEmphasis: Set<String> = ["カイロ", "ハイチ"]
    static let multiClauseKatakanaGivenNameAfterFamilyNameBonus = 4000
    // 助詞 は の直後の 知っ…/知り…(は+知った)で、は の前が名詞でないとき(しばらく+は、並んで+は、さきを+は)は、走っ…(はしった)の
    // 取り違え。しばらくはしった が しばらくは知った、ならんではしりつつ が 並んでは知りつつ だった。彼は知った/それは知ってる/少しは知ってる は
    // 変えない(小説の全文の検査 4106)
    static let multiClauseDurationAdverbsBeforeRunVerb: Set<String> = ["しばらく", "暫く", "ずっと", "かなり", "だいぶ"]
    static let multiClauseKnowVerbAfterNonNounTopicPenalty = 2500
    // 引用の と で始まる断片の と+人+は/が+いった… は 言った…(とかのじょはいった が と彼女は行った だった。小説の地の文に多い形。
    // と が無い形は下の 4165 の条件で)。同じ区間の活用形どうしは値が同じで格子では選び分けられないので、
    // 最良の経路が と+語+は/が+行っ… のときに 言っ… の形を先頭に置く(行った は 2 番めに残る。4106)
    static let multiClauseQuotativeSubjectSaidEnabled = true
    // と が無くても、人+は/が+いった… で入力が終わり、前に行き先の助詞が無ければ 言っ… を先頭に(彼女が言った/男が言った/先生は言った。
    // 小説の地の文で 23 件が 行った だった。4165、ユーザ指定)。行き先があれば(学校に行った)今までどおり。人の語はこの表か人名の表(4165)
    static let multiClauseDestinationParticles: Set<String> = ["に", "へ", "まで"]
    static let multiClausePersonSubjectSurfaces: Set<String> = [
        "彼", "彼女", "僕", "ぼく", "私", "わたし", "あたし", "俺", "おれ", "君", "きみ", "あなた", "誰か", "だれか", "みんな", "皆",
        "男", "女", "男性", "女性", "少年", "少女", "青年", "老人", "子供", "子ども", "人", "一人", "ひとり", "者", "相手", "客",
        "先生", "父", "母", "兄", "姉", "弟", "妹", "夫", "妻", "友達", "友人", "店主", "店員", "主人", "刑事", "警官", "医者", "社長",
        "部長", "課長", "上司", "責任者", "運転手", "記者", "さん", "くん", "ちゃん", "様", "氏",
    ]
    // が+あった…/あって… で、合う の連語(連語表の 時間が合う。3715)より存在の ある を先にする名詞。
    // 上の 2740 の指定(時間があった)が、後から足した連語表で 時間が合った に戻っていた(じかんがあったら が 時間が合ったら。4102)。
    // あう/あわない/あえば の形(時間が合えば)は連語表のまま
    static let multiClauseExistentialDominantNounsBeforeGaAtta: Set<String> = ["時間", "考え", "鍵", "靴", "服"]
    // 先頭文節を seed 2番目に固定した再最適化経路を第2候補に採る許容差(最良との合計コスト差。2736)
    static let multiClauseLeadAlternativeMaxDelta = 6000
    // 先頭 2 ノードを LM 未収録の漢字 1 ノード(収穫の人名)で覆う経路を末尾に温存するときの、最良経路との差の上限(3610)
    static let multiClauseMergedLeadTailMaxDelta = 8000
    // 先頭カタカナ語(もでる→モデル)の も を離す代替経路の最良経路との差の上限(3598)。実差は 5000〜10000 級(モデル用 vs も出る様)
    static let multiClauseMoSplitAlternativeMaxDelta = 16000
    // 助詞を呑んだ派生動詞(でなおす=出直す / で+直す)の代替経路(2771、適用箇所のコメント参照)。
    // 対象は読みがこれらの格助詞で始まる派生ノード。に は 逃げる/似合う 等の頻出動詞と衝突しやすいので入れない
    static let multiClauseSwallowedParticleHeads: Set<Character> = ["で", "と", "が", "を", "は"]
    static let multiClauseSwallowedParticleAlternativeMaxDelta = 2500
    // かな断片の連鎖(つき+まし+た / つい+た)を活用派生 1 ノードへ昇格する条件の「助動詞の断片」(3252)。
    // 動詞の連用形・音便形にしか付かない助動詞・接続助詞のかな。区間にこれが含まれるときだけ昇格の対象にする
    static let multiClauseKanaRunAuxFragmentReadings: Set<String> = [
        "た", "て", "で", "まし", "ます", "ました", "ません", "ませ", "ましょ", "ない", "なかった", "たい", "たく"
    ]
    // 活用形(reading/surface)を辞書形に戻し、基底の LM でかなが漢字より明確に安い(いる 2726 ≪ 居る 6523、
    // する/ある/なる/できる)ならかな正書の動詞とみなす(3252)。つく 5683 vs 付く 5893、くる/いく/わかる のような
    // 僅差はかな正書ではない(付きました/来ました/行きました は漢字が普通)。判定できない形は false
    static let multiClauseKanaOrthographyVerbMargin = 1000
    // かな断片の連鎖から派生 1 ノードへ昇格を許すコスト差の上限(3252)。かけて→欠けて(DP の文脈減点で大差)を昇格させない
    static let multiClauseKanaRunPromotionMaxDelta = 300
    static func isKanaOrthographyVerbForm(reading: String, surface: String, store: KanaKanjiStore) -> Bool {
        guard let lastChar = reading.last,
            let ruleIndices = deinflectionRulesByReadingLastCharacter[lastChar] else {
            return false
        }
        for index in ruleIndices {
            let rule = allInflectionRules[index]
            guard !rule.readingSuffix.isEmpty, reading.hasSuffix(rule.readingSuffix),
                surface.hasSuffix(rule.outputCandidateSuffix) else { continue }
            let stem = reading.dropLast(rule.readingSuffix.count)
            let kanjiStem = surface.dropLast(rule.outputCandidateSuffix.count)
            guard !stem.isEmpty, !kanjiStem.isEmpty else { continue }
            let baseReading = String(stem) + rule.baseReadingSuffix
            let baseSurface = String(kanjiStem) + (rule.firstBaseCandidateSuffix { _ in true } ?? rule.baseReadingSuffix)
            // 規則は複数当たる(つきました: 一段 ました→る の つきる/着きる と 五段 きました→く の つく/着く)。
            // 辞書形が LM に実在する組だけで判定し、無い組(着きる)は次の規則へ
            let costs = store.wordLMUnigramCosts(for: [baseReading, baseSurface])
            guard let kanji = costs[baseSurface] else { continue }
            guard let kana = costs[baseReading] else { return false }
            return kana + multiClauseKanaOrthographyVerbMargin < kanji
        }
        return false
    }
    // 文中の と+し で終わる経路に対する、とし を 1 ノード(都市/年)で覆う代替経路の許容差(2802。目標とし→目標都市 は 3300)
    static let multiClauseToShiMergedAlternativeMaxDelta = 4500
    // 期間名詞の判定(isDurationNounSurface。2772)。長い順に照合する
    static let multiClauseDurationCounterSuffixes: [String] = [
        "時間", "週間", "日間", "年間", "分間", "秒間", "か月", "ヶ月", "カ月", "ケ月", "箇月", "か月間", "ヶ月間",
        "分", "秒"
    ].sorted { $0.count > $1.count }
    static let multiClauseNumeralCharacters: Set<Character> = Set("0123456789０１２３４５６７８９〇一二三四五六七八九十百千万数何幾")
    // 数詞+助数詞の生成ノード(2枚/3本/第2回/数か所)か。活用派生の印(isInflectionDerived)で供給されるため、
    // 述語直後の規則(終助詞 か のクランプ 等)が数量語を述語と取り違えないよう見分ける(3704)
    static func isNumericCompoundSurface(_ surface: String) -> Bool {
        var chars = surface[...]
        if chars.hasPrefix("第") { chars = chars.dropFirst() }
        guard let first = chars.first, multiClauseNumeralCharacters.contains(first),
            let last = chars.last, !multiClauseNumeralCharacters.contains(last) else {
            return false
        }
        return true
    }
    static func startsWithArabicDigit(_ surface: String) -> Bool {
        surface.first.map { "0123456789０１２３４５６７８９".contains($0) } ?? false
    }
    // curated の表記群から、同じ助数詞(つ)でアラビア数字と漢数字の両方がある表記だけを返す(3708)。
    // 八岐大蛇/八俣遠呂智 のように 数字で始まるだけの語が数量語の組と見なされないよう、数詞を除いた尾で組にする
    static func curatedNumeralStylePairs(_ surfaces: [String]) -> [String] {
        var byTail: [String: [String]] = [:]
        for surface in surfaces where isNumericCompoundSurface(surface) {
            let tail = String(surface.drop(while: { multiClauseNumeralCharacters.contains($0) || $0 == "第" }))
            byTail[tail, default: []].append(surface)
        }
        return byTail.values.filter { group in
            group.contains(where: startsWithArabicDigit) && group.contains(where: { !startsWithArabicDigit($0) })
        }.flatMap { $0 }
    }
    // curated の数量語(misc の 二つ/2つ)が同じ読みに両方あるとき、X.14 の順の表記に付ける加点(3708)。
    // 生成でなく登録語なので帯(400/360)の差が付かず、登録順(二つ が先)のままだった(ふたつかって→二つ買って)
    static let multiClauseNumeralStyleCuratedBonus = 500
    // 余念 が後ろに取る形(余念がない/余念が無い/余念もない/余念はない/余念なく/余念がありません)。読みで見る(定義は適用箇所のコメント。4249)
    static let multiClauseYonenIdiomContinuations: [String] = ["がな", "もな", "はな", "なく", "なし", "があり"]
    static let multiClauseYonenIdiomBonus = 3000
    static let multiClauseYonenOutsideIdiomPenalty = 4000
    // 数+年 と同じ読みの稀な語への減点(さんねんの が 産年の、ごねんの が 護念の、じゅうねんの が 揉捻の、にねんの が 仁念の だった。4250)
    static let multiClauseYearHomophonePenalizedSurfaces: [String: [String]] = [
        "さんねん": ["産年", "賛念"], "にねん": ["仁念"], "ごねん": ["護念", "御年", "後年"], "じゅうねん": ["揉捻"], "よねん": ["予燃"],
    ]
    static let multiClauseYearHomophonePenalty = 6000
    // 述語の連体形(繋がっている/安い/買った)の直後の ほう は 方(3797、ユーザ報告: つながっているほう が 繋がっている法、
    // やすいほう が 安い法、かったほう が 買った法 だった)。後ろに は/が があれば 方+は のつながりで 方 になるが、文末で止まると
    // 語の頻度だけの勝負で 法 が 341 安かった。名詞+法(勉強法/解決法)は述語でないので対象外
    // 文の中の候補の順を表で決める読み(3787、ユーザ指定: もへいこうする/もへいこうしよう は 並行、閉口、平行、併行、閉校、並航 の順。
    // 単独の へいこうする だけは seed で 閉口する が先頭)。活用形のノードは定額(7200)の同点で、順は辞書の並び(平行、並行、併行)
    // だった。位置に応じた加点で順を付ける。
    // する の形は、活用エンジンの上位 3 件(辞書順の 平行/並行/併行)とそれ以外(閉口/閉校/並航。seed の供給)で点が 3500 違うので、
    // その分も足す(別候補の点数は供給順に 100 ずつ下がるので、閉口する はさらに 300)。しよう/した/して/してる/しない の形は
    // 全部同じ点なので段差だけ(3791、ユーザ指定: した/して も同じ順に)
    static let multiClauseSentenceOrderBonusesByReading: [String: [(surface: String, bonus: Int)]] = [
        // 開けたて/焼きたて(seed 先頭)。活用から組んだ 空けたて/嫉きたて(定額 7200)が、辞書の 開けたて(LM 未収録 8700)・
        // 焼きたて(8384)より安く、あけたてのほうが が 空けたて→開けた手 に、やきたてのぱん が 嫉きたてのパン になっていた(3799、ユーザ指定)。
        // seed 順の加点(変種の採点では上限つき)だと 空けたての〜 が 2 番めに残るので、こちらの表で付ける
        "あけたて": [("開けたて", 2500)],
        "やきたて": [("焼きたて", 2500)],
        // せんとう の語(seed の 4 語)を、助詞の直後でも 数+助数詞(1000頭/千頭)より先に(ユーザ報告 2026-11-27)。数量詞のノードは
        // 値段のために活用派生の印を持つので、格助詞の直後の割引(5000)と文頭の助詞の減点の払い戻し(2000。千頭 は跨ぎ減点の
        // 払い戻し 3500 も)を受け、がせんとう が が1000頭(が+3000)で 先頭(が+4922)に、はせんとう が は千頭(は-500)で 先頭に勝っていた。
        // 4 語に同じ点を付けて語どうしの順(戦闘が始まる/先頭を走る)は変えず、数量詞の 2 つは跨ぎ減点の払い戻しの分だけ戻す。
        // seed 順の表(multiClauseSeedOrderNounBonusesByReading)に入れると 先頭 の LM の救済(multiClauseSeedFirstLMOverrideReadings)が
        // 外れて 戦闘 が先に出る(ぎんこうのせんとう が 銀行の戦闘)ので、こちらの表で付ける
        // 棟 を かな の数からも組むようにしたので、1000棟/千棟 も同じ(はせんとう が は千棟 になった。4267)
        "せんとう": [("先頭", 2500), ("戦闘", 2500), ("銭湯", 2500), ("尖塔", 2500), ("1000頭", -3500), ("千頭", -3500),
                     ("1000棟", -3500), ("千棟", -3500)],
        // しょうか の文の中の順を単文節の seed(消化、消火、昇華、唱歌、商家、硝化、松果、商科)と同じに(しょうかにふたんが が 昇華に負担が
        // だった。昇華→に 1514/消火→に 1417 が 消化→に 1855 より安い。ユーザ指定 3962)
        "しょうか": [("消化", 1800), ("消火", 1400), ("昇華", 1000), ("唱歌", 700), ("商家", 500), ("硝化", 300), ("松果", 200), ("商科", 100)],
        "へいこうする": [("並行する", 1000), ("閉口する", 4300), ("平行する", 400), ("併行する", 300), ("閉校する", 3700), ("並航する", 3600)],
        "へいこうした": [("並行した", 600), ("閉口した", 500), ("平行した", 400), ("併行した", 300), ("閉校した", 200), ("並航した", 100)],
        "へいこうして": [("並行して", 600), ("閉口して", 500), ("平行して", 400), ("併行して", 300), ("閉校して", 200), ("並航して", 100)],
        "へいこうしてる": [("並行してる", 600), ("閉口してる", 500), ("平行してる", 400), ("併行してる", 300), ("閉校してる", 200), ("並航してる", 100)],
        "へいこうしない": [("並行しない", 600), ("閉口しない", 500), ("平行しない", 400), ("併行しない", 300), ("閉校しない", 200), ("並航しない", 100)],
        "へいこうしよう": [("並行しよう", 600), ("閉口しよう", 500), ("平行しよう", 400), ("併行しよう", 300), ("閉校しよう", 200), ("並航しよう", 100)]
    ]
    // 上の表のうち、前が文頭か助詞・後ろが助詞か文の終わりのときだけ付ける読み(3962)
    static let multiClauseSentenceOrderBeforeParticleOnlyReadings: Set<String> = ["しょうか"]
    static let multiClauseSentenceOrderFollowerParticles: Set<Character> = ["に", "は", "が", "を", "も", "の", "で", "と", "へ", "や", "か", "、", "。"]
    static let multiClauseHouAfterPredicateBonus = 1000
    // 述語の連体形+かくりつ は 確率(おきるかくりつは が 起きる確立は だった。確立 は する名詞で、述語に修飾されるのは 確率。
    // ユーザ報告 3969)。後ろが し/さ/す/せ(確立する/確立された)のときは付けない
    static let multiClauseProbabilityAfterPredicateBonus = 2000
    static let multiClauseProbabilityAfterPredicateBlockedFollowers: Set<Character> = ["し", "さ", "す", "せ"]
    // 日付の和語の後ろがこの字(助詞の頭)か文末のときだけ、アラビア数字の形を並べる(3793)。語が続く形(三日坊主/二十日大根/
    // 二日酔い/四日市)は漢数字の形だけ
    static let multiClauseNativeWordDayFollowerCharacters: Set<Character> = ["に", "は", "が", "も", "を", "の", "で", "か", "ま", "と", "へ", "や", "お", "、", "。"]
    // 日数の後ろに助詞なしで続く動詞の頭(三日経って/三日掛かった/三日続いた/三日待った/三日泊まった/三日過ぎた/三日たった)。
    // みっかたって が 三日経って だけで 3日経って が無く、みっかがたった(3日が経った)と揃っていなかった(4248、ユーザ指定)
    static let multiClauseNativeWordDayVerbFollowerCharacters: Set<Character> = ["経", "掛", "続", "待", "泊", "過", "た"]
    // 数+年(一年/三年/十年)。格子は 1年/3年 のノードのほかに、辞書の 一年 や 三+年 の漢数字の経路を持ち、LM の組(一年→掛かっ/
    // 三年→の/年→前)で漢数字が勝つので、いちねんたった が 一年経った、さんねんのため が 三年のため、さんねんまえ が 三年前 だった
    // (4249 は いちねん だけ。4250 で全部の数へ。ユーザ指定)。日数の和語と同じく、区切りが決まった後の表記だけを X.14 の順に差し替える。
    // 後ろが助詞・文の終わり・動詞の頭か、前/後/目/間/以内/ぶり/ごと のときだけで、一年中/一年生/三年半/十年一昔 のような語は変えない。
    // 百・千の付く数は 百年の恋/千年の都 があるので、後ろが 前/後/以内/のため などのときだけ
    static let yearNumeralTailSurfaces = ["前", "後", "間", "分", "以内", "以上", "ぶり", "ごと", "越し"]
    // 漢数字のまま残す言い回し(一年の計/国家百年の計、ことわざ)
    static let yearKanjiNumeralIdiomTails: [String] = ["の計"]
    static let yearKanjiNumeralIdioms: [String] = ["石の上にも三年", "桃栗三年柿八年", "三年寝太郎"]
    // 漢数字(千の位まで)の値。一九 のような並べ書きや、万の付く数は nil
    static func kanjiNumeralValue(_ text: ArraySlice<Character>) -> Int? {
        var total = 0
        var current = 0
        for character in text {
            if let unit = ["十": 10, "百": 100, "千": 1000][character] {
                total += max(current, 1) * unit
                current = 0
            } else if current == 0, let digit = kanjiNumerals.firstIndex(of: String(character)), (1...9).contains(digit) {
                current = digit
            } else {
                return nil
            }
        }
        let value = total + current
        return value > 0 ? value : nil
    }
    // 候補の中の 数+年 を、もう一方の数字の形にしたもの(toArabic: 三年前→3年前、false: 3年前→三年前)。変わらなければ nil
    static func yearNumeralVariant(of candidate: String, toArabic: Bool) -> String? {
        guard candidate.contains("年"), !yearKanjiNumeralIdioms.contains(where: { candidate.contains($0) }) else { return nil }
        var characters = Array(candidate)
        var changed = false
        var index = 0
        while index < characters.count {
            guard multiClauseNumeralCharacters.contains(characters[index]) else {
                index += 1
                continue
            }
            let start = index
            while index < characters.count, multiClauseNumeralCharacters.contains(characters[index]) { index += 1 }
            guard index < characters.count, characters[index] == "年" else { continue }
            let numeral = characters[start..<index]
            let rest = String(characters[(index + 1)...])
            let value = toArabic ? kanjiNumeralValue(numeral) : (numeral.count <= 2 ? Int(String(numeral)) : nil)
            guard let value, value > 0, !yearKanjiNumeralIdiomTails.contains(where: { rest.hasPrefix($0) }) else { continue }
            let hasTail = yearNumeralTailSurfaces.contains(where: { rest.hasPrefix($0) })
                || rest.first.map(multiClauseNativeWordDayVerbFollowerCharacters.contains) ?? false
            let follows = value < 100
                ? hasTail || rest.isEmpty || rest.hasPrefix("目") || multiClauseNativeWordDayFollowerCharacters.contains(rest.first!)
                : hasTail || rest.hasPrefix("のため")
            guard follows else { continue }
            let replacement = Array(toArabic ? String(value) : kanjiNumeralString(value))
            characters.replaceSubrange(start..<index, with: replacement)
            index = start + replacement.count
            changed = true
        }
        return changed ? String(characters) : nil
    }
    // 連文節の候補の中の、日付の和語の登録語(二日/三日…。misc の登録語)を、X.14 の順でアラビア数字の形と並べる(3793、ユーザ指摘:
    // 文の中では 二日に〜 が先頭のままだった)。格子にアラビア数字のノードを足すと、登録語の 二日 に掛かっている個別の扱い(より長い
    // 辞書語を分断する短い登録語の床外し 等)が付かず、よっかいち→4日一、はつかねずみ→20日ネズミ になったので、区切りが決まった後の
    // 表記だけを差し替える。対象は上から 3 件、漢数字の形の直前が数字でなく、直後が文末か助詞の頭か 目/間/前/後 などのときだけ
    // 月名の後ろに続いてよい字(五月上旬/五月末/五月頃/五月号/五月分/五月度)。五月病 などの語は漢数字のまま
    static let multiClauseMonthFollowerCharacters: Set<Character> = ["上", "中", "下", "末", "頃", "号", "分", "度"]
    // 月と日の表記を揃える(3804、ユーザ指定: ごがつふつか で 五月2日 は出さず、5月2日 か 五月二日 だけ)。候補の中の
    // N月M日 で月と日の数字の種類が違うものを、両方アラビア数字・両方漢数字の 2 つに置き換える(X.14 の順)。
    // 揃っているものが上位 3 件にあれば、もう一方の表記もすぐ隣に並べる。月 と 日 を含む候補だけ調べる
    static let monthDayPattern = try? NSRegularExpression(pattern: "([0-9]{1,2}|[一二三四五六七八九十]{1,3})月([0-9]{1,2}|[一二三四五六七八九十]{1,3})日")
    static func monthDayNumeralStyleUnified(_ candidates: [String], style: NumeralStylePreference) -> [String] {
        guard let pattern = monthDayPattern, candidates.contains(where: { $0.contains("月") && $0.contains("日") }) else {
            return candidates
        }
        func number(_ text: Substring) -> Int? {
            if let value = Int(text) { return value }
            var total = 0
            var current = 0
            for character in text {
                if character == "十" {
                    total += max(current, 1) * 10
                    current = 0
                } else if let digit = kanjiNumerals.firstIndex(of: String(character)), digit >= 1, digit <= 9 {
                    current = digit
                } else {
                    return nil
                }
            }
            return total + current
        }
        // (アラビア数字に揃えた形, 漢数字に揃えた形, 元が揃っていたか)
        func unified(_ candidate: String) -> (arabic: String, kanji: String, wasMixed: Bool)? {
            let source = candidate as NSString
            let matches = pattern.matches(in: candidate, range: NSRange(location: 0, length: source.length))
            guard !matches.isEmpty else { return nil }
            var arabic = candidate
            var kanji = candidate
            var wasMixed = false
            for match in matches.reversed() {
                let monthText = source.substring(with: match.range(at: 1))
                let dayText = source.substring(with: match.range(at: 2))
                guard let month = number(monthText[...]), let day = number(dayText[...]), (1...12).contains(month), (1...31).contains(day) else {
                    continue
                }
                if (Int(monthText) != nil) != (Int(dayText) != nil) { wasMixed = true }
                arabic = (arabic as NSString).replacingCharacters(in: match.range, with: "\(month)月\(day)日")
                kanji = (kanji as NSString).replacingCharacters(in: match.range, with: "\(kanjiNumeralString(month))月\(kanjiNumeralString(day))日")
            }
            return arabic == kanji ? nil : (arabic, kanji, wasMixed)
        }
        var result: [String] = []
        var seen = Set<String>()
        for (offset, candidate) in candidates.enumerated() {
            var forms = [candidate]
            if candidate.contains("月"), candidate.contains("日"), let pair = unified(candidate), pair.wasMixed || offset < 3 {
                forms = !style.includesKanji ? [pair.arabic] : !style.includesArabic ? [pair.kanji]
                    : style.kanjiBeforeArabic ? [pair.kanji, pair.arabic] : [pair.arabic, pair.kanji]
            }
            for surface in forms where seen.insert(surface).inserted {
                result.append(surface)
            }
        }
        return result
    }
    // 月名+日付の和語(ごがついつか/ごがつむいか/ごがつなのか)は 1 つのノードで立てる(3805、ユーザ指定: ごがついつか で 5月5日)。
    // 日付だけの読みは格子に立てない(いつか/なのか はかなの言い回し)ので、五月+いつか のままだった。むいか は 語が+紡いか、
    // なのか+に は ごがつなの下に に崩れていた。月名が前にあれば日付と決まる。入力の全体がこの読みのときは単文節の生成で出す。なのか だけは 五月なのか(疑問)があるので、後ろが下の字のときだけ
    // 立てる(文末は 五月なのか のまま。入力の全体のときは 五月なのか の次に日付)
    static let monthNativeWordDayByReading: [String: (surface: String, arabic: String, dayReading: String)] = {
        var table: [String: (surface: String, arabic: String, dayReading: String)] = [:]
        for (monthReading, month) in arabicMonthReadings {
            for (dayReading, day) in arabicNativeWordDayReadings {
                table[monthReading + dayReading] = (kanjiNumeralString(month) + "月" + kanjiNumeralString(day) + "日", "\(month)月\(day)日", dayReading)
            }
        }
        return table
    }()
    static let multiClauseMonthNativeWordDayBonus = 4500
    static let multiClauseMonthNanokaFollowerCharacters: Set<Character> = ["に", "の", "ま", "で", "、", "。"]
    // 日付の後ろに続いてよい語の表記(二日目/二日間/二日前)。この形も差し替えの対象
    static let nativeWordDayTailSurfaces: [[Character]] = arabicNativeWordDayTailSurfacesByReading.values.filter { !$0.isEmpty }.map(Array.init)
    static func nativeWordDayNumeralStyleOrdered(
        reading: String, candidates: [String], style: NumeralStylePreference,
        isRegistered: (_ reading: String, _ surface: String) -> Bool
    ) -> [String] {
        guard style.includesArabic, !candidates.isEmpty else { return candidates }
        // 月名(五月)は読みが紛れないので登録語かどうかを問わない。後ろは 助詞・文末 のほか 日付(五月二日)と 上旬/中旬/下旬/末/頃
        let months = arabicMonthReadings.filter { reading.contains($0.reading) }
            .map { (kanji: kanjiNumeralString($0.value) + "月", arabic: "\($0.value)月", reading: $0.reading, isMonth: true, allowsTails: true) }
        let days = months + arabicNativeWordDayReadings.filter { reading.contains($0.reading) }
            .map { (kanji: kanjiNumeralString($0.value) + "日", arabic: "\($0.value)日", reading: $0.reading, isMonth: false, allowsTails: true) }
            // じゅうよっか/にじゅうよっか は読みが長く紛れないので登録語でなくても揃える(4204)
            .filter { isRegistered($0.reading, $0.kanji) || $0.reading.hasSuffix("じゅうよっか") }
        // 数+年 も同じ扱い(yearNumeralVariant。4249、4250)
        let hasYear = reading.contains("ねん")
        guard !days.isEmpty || hasYear else { return candidates }
        func arabicVariant(of candidate: String) -> String? {
            var characters = Array(candidate)
            var changed = false
            for day in days {
                let kanji = Array(day.kanji)
                var index = 0
                while index + kanji.count <= characters.count {
                    let end = index + kanji.count
                    if Array(characters[index..<end]) == kanji,
                        index == 0 || !multiClauseNumeralCharacters.contains(characters[index - 1]),
                        end == characters.count || multiClauseNativeWordDayFollowerCharacters.contains(characters[end])
                            || (day.isMonth
                                ? multiClauseMonthFollowerCharacters.contains(characters[end]) || multiClauseNumeralCharacters.contains(characters[end])
                                : (day.allowsTails && nativeWordDayTailSurfaces.contains(where: { characters[end...].starts(with: $0) }))
                                    || multiClauseNativeWordDayVerbFollowerCharacters.contains(characters[end])) {
                        characters.replaceSubrange(index..<end, with: Array(day.arabic))
                        changed = true
                        index += day.arabic.count
                    } else {
                        index += 1
                    }
                }
            }
            let daysReplaced = String(characters)
            if hasYear, let yearsReplaced = yearNumeralVariant(of: daysReplaced, toArabic: true) {
                return yearsReplaced
            }
            return changed ? daysReplaced : nil
        }
        // 先頭が 2年前 のように初めから算用数字のときは、漢数字の形をすぐ隣に並べる(に寝ん前/に年前 が間に入っていた。4250)
        var candidates = candidates
        // 稀な同音の語(産年の/護念の/揉捻の)は後ろへ。格子の減点だけでは、語+助詞 の合成が先頭に入れる(4250)。生産年 は対象外
        if hasYear {
            let rare = multiClauseYearHomophonePenalizedSurfaces.filter { reading.contains($0.key) }.flatMap(\.value)
            func isRare(_ candidate: String) -> Bool {
                rare.contains { surface in
                    guard let range = candidate.range(of: surface) else { return false }
                    return candidate[..<range.lowerBound].last.map { !containsKanjiCandidate(String($0)) } ?? true
                }
            }
            if !rare.isEmpty, let top = candidates.first, isRare(top) {
                candidates = candidates.filter { !isRare($0) } + candidates.filter(isRare)
            }
        }
        if hasYear, style.includesKanji, let top = candidates.first, let kanji = yearNumeralVariant(of: top, toArabic: false),
            !reading.contains(where: { $0.isNumber }) {
            candidates.removeAll { $0 == kanji }
            candidates.insert(kanji, at: style.kanjiBeforeArabic ? 0 : 1)
        }
        var result: [String] = []
        var seen = Set<String>()
        for (offset, candidate) in candidates.enumerated() {
            let variant = offset < 3 ? arabicVariant(of: candidate) : nil
            // アラビア数字だけ の設定では漢数字の形を出さない
            let pair = variant.map { !style.includesKanji ? [$0] : style.kanjiBeforeArabic ? [candidate, $0] : [$0, candidate] } ?? [candidate]
            for surface in pair where seen.insert(surface).inserted {
                result.append(surface)
            }
        }
        return result
    }
    // 登録語の日付+間/目/前/後(2日間/二日間)への加点(3793)。定額 7200 から登録語+1 字(二日 1500+感)より安い水準へ
    static let multiClauseNativeWordDayTailBonus = 4500
    // 文の途中まで(後ろが助詞のとき)立てる 日付+続く語。間 は 二日+感 に、以内 は 密会+ない に負ける形(みっかいないに)
    static let multiClauseNativeWordDayMidSentenceTails: Set<String> = ["間", "以内", "以上"]
    // 文の途中には立てない日付の和語(いつかかんがえる/なのかかんけい と紛れる。4181)
    static let multiClauseNativeWordDayMidSentenceExcludedReadings: Set<String> = ["いつか", "なのか", "はつか"]
    // 日付の和語+続く語 の読みの、続く語の部分の長さ(ふつかかん→2)
    static func nativeWordDayTailReadingLength(_ reading: String) -> Int {
        for (dayReading, _) in arabicNativeWordDayReadings where reading.hasPrefix(dayReading) {
            return reading.count - dayReading.count
        }
        return 0
    }
    // 数詞+助数詞の直後の活用派生の述語(2枚買って/3本買った/2つください)への加点(3704)。数量語は固定コスト 7200 で
    // 供給されるため、同じ読みの固有名(山本 5414/不達 1500)に先頭を取られ、述語の直前でも 山本買った になっていた。
    // 名詞(2枚組/3本立て)には加点も減点もしない。連用形(組み/立て/入り)は名詞になるので、加点は下の語尾に限る。
    // たい は 何回+も+見たい が 何回+揉みたい になるので入れない
    static let multiClausePredicateAfterNumericCompoundBonus = 2000
    static let multiClausePredicateAfterNumericCompoundSuffixes = ["て", "で", "た", "だ", "ます", "ません", "ない", "う", "れば", "たら"]
    // 数量語の直後の かな あった/あって/あったら(4258、ユーザ報告: すうまんけんあった が 数万件会った、合った… だった)。上の加点は漢字の
    // 述語にしか付かず、かなの あった だけ残っていた。軒 は 件 より 1500 高いので、数万軒あった が 2 番めに来る幅にする。
    // 会う回数・相手になる 人/名/回/度 と期間は外す(3人会った/3回会った)
    static let multiClauseExistenceAfterNumericCompoundBonus = 3700
    static let multiClauseMeetAfterCounterBonus = 500
    static let multiClauseMeetingCounterSuffixes = ["人", "名", "回", "度", "遍"]
    // 方角 1 字(東西南北)の直後の複数接尾辞 ら への減点(3705)。ら は頻出かなとして床免除で安く、
    // 栄町+北(住所の連接)+ら が 栄町+来たら に勝っていた(さかえまちきたら→栄町北ら)
    static let multiClausePluralRaAfterDirectionPenalty = 3000
    static let multiClauseDirectionTailCharacters: Set<Character> = ["北", "南", "東", "西"]
    // 時の名詞(先月/昨日/去年 等)の直後の あった は 会った/あった/逢った/遭った で、合った(合う)は不自然(3711、ユーザ指定:
    // せんげつあった)。派生の た形は全部同点(7200)で供給順(会った・合った…)のままだったので 合 だけ下げる
    static let multiClauseTemporalNounSurfacesBeforeAu: Set<String> = [
        "先月", "今月", "来月", "先週", "今週", "来週", "昨日", "今日", "明日", "去年", "今年", "来年", "一昨日", "一昨年",
        "先日", "昨年", "昨夜", "今朝", "今晩", "前回", "以前", "最近", "当時", "さっき", "先ほど", "この前", "この間"
    ]
    static let multiClauseAuAfterTemporalNounPenalty = 2000
    // い形容詞(辞書形)の直後の 方(かた、人)への加点(3711、ユーザ報告: おいそがしいかたなのでしょう→お磯が強い方なのでしょう)。
    // 忙しい→方 は LM 未観測(4950)で、強い→方(強い方=比較の方)の観測 bigram に 磯が強い が勝っていた
    static let multiClauseKataAfterAdjectiveBonus = 2500
    // 並列動詞の表記整合(2771、適用箇所のコメント参照): 漢字を揃えた経路が元の混在経路より
    // この差までなら揃えた方を最良にする(かうかかわないか: 揃え 買う…買わない は +100 程度)
    static let multiClauseCoordinatedVerbMaxDelta = 3000
    // 体言直後のかなコピュラ・クラスタ(だし/だから/だけど…。2771): 体言+だ は最も基本的な述定で、
    // 続く接続助詞・終助詞までかなが正書。ぴんくだし が ピン+下し(下し 5852)に負けて
    // ピン下し が先頭だった。述語直後の終助詞クランプ(multiClauseFinalParticleReadings)と同じ
    // 水準(1200)へクランプする。直前がカタカナ語(助詞・述語は除く)のときだけ — 漢字名詞に掛けると
    // 同音の誤変換名詞(層/奴/遭難/何処)がかな正書に勝つため(適用箇所のコメント参照)
    static let multiClauseNounCopulaClusterReadings: Set<String> = [
        "だし", "だから", "だけど", "だけれど", "だって", "だよ", "だね", "だよね", "だな", "だなあ",
        "だろう", "だろ", "でしょ", "でしょう", "ですし", "ですね", "ですよ", "ですよね", "ですが", "ですけど"
    ]
    // 楽器名(2771): 直後の 弾く 系(弾ける/弾いて/弾く…)を同音の 引く/曳く 系より優遇する。
    // 楽器名+を+弾く は LM の を→弾 で足りるが、助詞を省いた口語(チェロひける)は名詞直後の派生が
    // 一律 7200 で辞書順(曳ける)に落ちていた
    static let multiClauseInstrumentNounSurfaces: Set<String> = [
        "ピアノ", "ギター", "バイオリン", "ヴァイオリン", "ビオラ", "ヴィオラ", "チェロ", "コントラバス", "ハープ",
        "三味線", "琴", "箏", "ウクレレ", "マンドリン", "リュート", "ベース", "エレキ", "二胡", "胡弓", "琵琶",
        "大正琴", "シタール", "バンジョー", "オルガン", "キーボード", "チェンバロ", "ハープシコード", "ピアニカ",
        "鍵盤", "エレキギター", "アコギ", "アコースティックギター", "クラシックギター", "ベースギター", "ハーモニカ"
    ]
    static let multiClauseInstrumentPlayVerbBonus = 1500
    // 変種の差分に反映する seed 順ボーナスの上限(2738。pairCost 参照)
    static let multiClauseVariantSeedBonusCap = 600
    // 変種の差分に入れる連語ボーナス(の を挟む/格助詞を跨ぐ連語)の上限。DP の経路選択には影響しない(表示順位のみ)。
    // 変種上限(multiClauseVariantMaxDelta 4000)より小さくしないと、連語で勝った区間の兄弟表記が 1 件も残らない
    // (米国に遅れれば/後れれば。3537)。甲州の果皮 の 公衆の果皮(2500)は上限内なので従来どおり
    static let multiClauseVariantCollocationBonusCap = 3999
    // 区間の候補がどれも LM に無いときの補助語彙ノードへの加点(3336)。くもじで: 久茂地(ryukyu、wc 9219)と 雲路(wc 7864)が
    // どちらも LM 未収録で、辞書コストだけで 雲路で が先頭だった(単文節は補助語彙の昇格で 久茂地 が先頭。ユーザ報告)
    static let multiClauseUnknownSpanSupplementalBonus = 2000
    // 活用派生の変種で語幹が LM 未収録(熔け 等)のときの加算(2739。変種ループ参照)
    static let multiClauseUnknownDerivedVariantPenalty = 500
    static let multiClauseRareDerivedVariantGap = 800
    static let multiClauseRareDerivedVariantPenalty = 300
    // の を挟む連語(前々ノード→現ノード)のボーナス(2736)。甲州の果皮: の→可否 5248 < の→果皮 5955 で 可否 が勝つが、
    // 甲州 の後なら 果皮。かひ 全体を seed 順ボーナスで持ち上げると 講習の可否 まで 講習の果皮 になるため連語に限定
    // の を挟む複合の実績(3328、ユーザ報告 2026-10-03)。A+の+B で、A→B の bigram(A B と続けた複合)が LM で強く
    // 観測されていれば B に加点する。とうきょうのしてん: の→視点 4343 < の→支店 5185 で 東京の視点 が勝っていたが、
    // 東京→支店 3080(東京支店)が観測されている。下の表(人手の連語)の一般版で、表に無い組だけに効く。
    // 頭は漢字/カタカナ 2 字以上、尾は漢字 2 字以上に限る(助詞・かなの断片を巻き込まない)
    static let multiClauseCrossNoCompoundMaxBigramCost = 4000
    static let multiClauseCrossNoCompoundBonus = 1200
    // 連語の後段は表層の前方一致で引く(解けて/解けてきます 等の活用派生ノードにも効かせる。2739)
    // 後段は丁寧接頭辞 お/ご を剥がした表層でも照合する(春慶塗の お箸。2809)
    // prevPrev 表層でまとめた形(3038)。遷移ごとに表を全走査+split していたのを O(1) の引きに
    static let multiClauseAcrossNoCollocationBonusesByPrevPrev: [String: [(prefix: String, bonus: Int)]] = {
        var byPrevPrev: [String: [(prefix: String, bonus: Int)]] = [:]
        for (prevPrev, bonuses) in ConversionRuleTables.acrossParticleBonuses.rows where !prevPrev.hasPrefix("*") && !prevPrev.hasPrefix("数:") {
            byPrevPrev[prevPrev] = bonuses.map { ($0.surface, $0.weight) }
        }
        // 目的語+同音動詞の連語表の 名詞の表記→動詞の頭 も同じ引きに合流する(名詞側の取り違えを防ぐ。3777)
        for entry in ConversionRuleTables.objectVerbCollocations.allEntries where entry.nounBonus > 0 {
            for noun in entry.nouns {
                for head in entry.heads where !(byPrevPrev[noun]?.contains { $0.prefix == head && $0.bonus >= entry.nounBonus } ?? false) {
                    byPrevPrev[noun, default: []].append((head, entry.nounBonus))
                }
            }
        }
        return byPrevPrev
    }()

    // 表の前の語が * で始まる行は、表記の後ろ一致で引く(*焼 → 有田焼/九谷焼 の 碗、*塗 → 輪島塗/津軽塗 の 椀。4262)。
    // 焼き物と漆器の名前は 200 近くあり、名前ごとの行では足りない。2 字の語(夕焼/朝焼)は巻き込まないよう、後ろ一致は
    // 3 字以上の語だけ(京焼/萩焼 などの 2 字の名前は表に 1 行ずつ書く)。遷移のたびに呼ばれるので、最後の 1 字で先に振り分ける
    static let multiClauseAcrossParticleSuffixBonuses: [(last: Unicode.Scalar, suffix: String, entries: [(prefix: String, bonus: Int)])] = {
        var rules: [(last: Unicode.Scalar, suffix: String, entries: [(prefix: String, bonus: Int)])] = []
        for (key, bonuses) in ConversionRuleTables.acrossParticleBonuses.rows where key.hasPrefix("*") {
            let suffix = String(key.dropFirst())
            guard let last = suffix.unicodeScalars.last else { continue }
            rules.append((last, suffix, bonuses.map { ($0.surface, $0.weight) }))
        }
        return rules.sorted { $0.suffix < $1.suffix }
    }()

    // 表の前の語が 数: で始まる行は、数+助数詞の 1 語(数:頭 → 三頭/3頭/十二頭/何頭/数頭)で引く(4265)。
    // さんとうのうま が 三等の馬、さんせきのふね が 3席の船 だった。助数詞は数えるものが決まっている。
    // 数と分かれた 頭 だけの語には当てない(当てると 三+頭 の 2 語の形が勝って 3頭の馬 が並ばず、いちだいいちだいのくるま が 一第一台の車 になった)
    // 助数詞の後ろに +助詞 を書いた行(数:円+で)は、挟む助詞がその助詞のときだけ当てる(4269)。2+まんえんでかえた が 万円で変えた だった。
    // 金額+で の後ろの かえ は 買え(1万円で買える)だが、に/を の後ろは 替え/変え(千円に替える)なので、助詞を決めて書く
    static let multiClauseAcrossParticleCounterBonuses: [(last: Unicode.Scalar, counter: String, particle: String?, entries: [(prefix: String, bonus: Int)])] = {
        var rules: [(last: Unicode.Scalar, counter: String, particle: String?, entries: [(prefix: String, bonus: Int)])] = []
        for (key, bonuses) in ConversionRuleTables.acrossParticleBonuses.rows where key.hasPrefix("数:") {
            let parts = key.dropFirst(2).split(separator: "+", maxSplits: 1).map(String.init)
            guard let counter = parts.first, let last = counter.unicodeScalars.last else { continue }
            rules.append((last, counter, parts.count == 2 ? parts[1] : nil, bonuses.map { ($0.surface, $0.weight) }))
        }
        return rules.sorted { ($0.counter, $0.particle ?? "") < ($1.counter, $1.particle ?? "") }
    }()
    static let multiClauseCounterNumeralCharacters: Set<Character> = Set("0123456789一二三四五六七八九十百千万何数幾〇")

    static func acrossParticleSuffixEntries(prevPrev: String, particle: String? = nil) -> [(prefix: String, bonus: Int)]? {
        guard let last = prevPrev.unicodeScalars.last else { return nil }
        for rule in multiClauseAcrossParticleSuffixBonuses
        where rule.last == last && prevPrev.count >= rule.suffix.count + 2 && prevPrev.hasSuffix(rule.suffix) {
            return rule.entries
        }
        var counterEntries: [(prefix: String, bonus: Int)] = []
        for rule in multiClauseAcrossParticleCounterBonuses
        where rule.last == last && (rule.particle == nil || rule.particle == particle)
            && prevPrev.count > rule.counter.count && prevPrev.hasSuffix(rule.counter)
            && prevPrev.dropLast(rule.counter.count).allSatisfy({ multiClauseCounterNumeralCharacters.contains($0) }) {
            counterEntries.append(contentsOf: rule.entries)
        }
        return counterEntries.isEmpty ? nil : counterEntries
    }

    static func acrossParticleCollocationBonus(prevPrev: String, surface: String, particle: String? = nil) -> Int? {
        // 表記そのものの行が当たれば、そちらを使う(春慶塗+箸 の 2500 は *塗+箸 の 5000 より優先)
        if let exactEntries = multiClauseAcrossNoCollocationBonusesByPrevPrev[prevPrev],
            let bonus = acrossParticleCollocationBonus(entries: exactEntries, surface: surface) {
            return bonus
        }
        guard let suffixEntries = acrossParticleSuffixEntries(prevPrev: prevPrev, particle: particle) else {
            return nil
        }
        return acrossParticleCollocationBonus(entries: suffixEntries, surface: surface)
    }

    private static func acrossParticleCollocationBonus(entries: [(prefix: String, bonus: Int)], surface: String) -> Int? {
        var best: Int? = nil
        var bestLength = 0
        let stripped: Substring? = (surface.hasPrefix("お") || surface.hasPrefix("ご")) && surface.count >= 2
            ? surface.dropFirst()
            : nil
        for entry in entries
        where surface.hasPrefix(entry.prefix) || (stripped?.hasPrefix(entry.prefix) ?? false) {
            // 負の値(外相+ない)は減点にする(4066)。長い前方一致を優先し(紙+書 の加点より 紙+書き上げ の減点。4191)、同じ長さなら大きいほう
            let length = entry.prefix.count
            if length > bestLength {
                best = entry.bonus
                bestLength = length
            } else if length == bestLength {
                best = max(best ?? Int.min, entry.bonus)
            }
        }
        return best
    }
    // 上の連語を挟める1字助詞(の/が/を/は)
    // に も橋渡しに含める(紙に印刷。2836)。表は prevPrev\t表層 の完全一致なので、に を足しても他の組には影響しない
    // から/と も同じ理由で足す(北から南へ/北と東。2885)
    // も も橋渡しにする(まだ空きもあるから。3496)
    // へ も橋渡しにする(米国へ送れれば。3530)
    // 副助詞 なんか/なんて も を/が の代わりに立つので橋渡しにする(砂糖なんか使うのか が 佐藤なんか使うのか だった。3743)
    static let multiClauseCollocationBridgeParticles: Set<String> = ["の", "が", "を", "は", "に", "から", "と", "も", "へ", "で", "なんか", "なんて"]
    // 問題文の型の後ろに来る補助語彙(vin 等)の外来の固有名(カタカナ・ラテン文字)を上げる(3738。learningBOX 確認表 3697 の
    // [直す]、ユーザ判定「文脈で上げる」)。vin の語の多くは LM に無く 8700 で、正解は+幅らか/北から→来たから/フランス語で+後ブレ
    // のように一般語に負けていた。頭の語+助詞(空文字は助詞を挟まず直後)の直後に立つ補助語彙の外来語ノードだけを下げるので、
    // 普段の文(来たから帰る/正解は二つ)は変わらない。3736 の 正解\tX の組(across_particle_bonuses.tsv)を型にしたもの
    static let multiClauseSupplementalFrameHeads: [String: (particles: Set<String>, bonus: Int)] = [
        "正解": (["は"], 5000),
        "北": (["から", "は", "が"], 5000), "南": (["から", "は", "が"], 5000),
        "フランス語": (["で", "では", "は"], 5000), "イタリア語": (["で", "では", "は"], 5000),
        "スペイン語": (["で", "では", "は"], 5000), "ポルトガル語": (["で", "では", "は"], 5000),
        "ドイツ語": (["で", "では", "は"], 5000),
        "白ぶどう": (["は"], 5000), "黒ぶどう": (["は"], 5000), "白": (["は"], 5000), "赤": (["は"], 5000),
        "古木": (["の"], 5000),
        "他": (["に"], 5000), "他に": ([""], 5000), "または": ([""], 5000),
    ]
    // 補助語彙の外来の固有名どうしを や/と/は 等でつなぐ並び(GrecoやAglianico/MeslandとAmboise/EssexはKent/ベルデホはルエダ)の
    // 後ろの語を上げる(3738)。前の語が LM に無いか稀な(7500 以上の)固有名のときだけ(ワイン 5401/タンク 5634/コルク 6844
    // のような LM でよく見る語は普段の文にも出るので、ワインは+棚 を タナ にしない)。で+は/に+は に割れた形も同じに扱う
    static let multiClauseSupplementalPairParticles: Set<String> = ["や", "と", "は", "では", "には", "でも"]
    static let multiClauseSupplementalPairHeadMinUnigram = 7500
    static let multiClauseSupplementalFrameParticles: Set<String> = Set(
        multiClauseSupplementalFrameHeads.values.flatMap { $0.particles }.filter { !$0.isEmpty }
    )
    static let multiClauseSupplementalPairBonus = 3000
    // 1字の格助詞(multiClauseCaseParticleSurfaces の1字分)+連体の の
    static let multiClauseSingleTopParticleTails: Set<Character> = ["に", "を", "が", "へ", "と", "で", "は", "も", "の"]
    // 語+助詞 の先頭を語の単文節の先頭にそろえる(singleTopLeadBeforeParticle)ときの助詞。上の表に終助詞・並列の や・
    // 言い切りの だ を足す(3998、ユーザ指定: しょうよか だけ 賞与か、しょうよが は 称誉が と助詞で先頭が振動していた)。
    // 上の表はラティスの中でも使うので広げない(広げると いわゆるかぜや が いわゆる風や になった)。さ は接尾(謙虚さ)なので入れない
    static let multiClauseSingleTopLeadParticleTails: Set<Character> = multiClauseSingleTopParticleTails
        .union(["か", "や", "よ", "ね", "わ", "ぞ", "ぜ", "だ"])

    // seed の 2 番めの語にも小さく加点する読み(3770、ユーザ指定)。にっか は連文節でも ニッカ・日課・日華 の順にする
    // (LM は 日華 6925 < 日課 7272。Wikipedia の 日華事変 など)。先頭の ニッカ は下の表で加点
    static let multiClauseSeedSecondNounBonusesByReading: [String: Int] = [
        "にっか": 700,
    ]

    // いち が数の 一 である文脈。位置 の加点(下の表の いち。4009)を掛けると 一からやり直す が 位置からやり直す、
    // 一足す一 が 位置足す位置、一日一回 の途中が 1日位置、三分の一です が 三分の位置です になった。
    // 文頭の いち+から、足す/引く の前後、一日 の直後、分の の直後
    // 一から の後ろに続く述語の頭(一からやり直す/作り直す/書き直す/始める/学ぶ/教える/説明する/組み立てる)
    static let multiClauseIchiKaraVerbHeads: [String] = [
        "やりなお", "つくりなお", "かきなお", "みなお", "しなお", "くみなお", "たてなお", "とりなお", "ねりなお", "はじめ", "まなび", "まなぶ",
        "まなん", "おしえ", "せつめい", "くみた", "つくる", "つくっ", "つくり", "そだて", "かんがえ", "べんきょう", "しらべ", "やる", "やっ", "やり",
    ]
    static func isNumeralIchiContext(prefix: String, following: String) -> Bool {
        if prefix.isEmpty, following.hasPrefix("から") {
            return true
        }
        // 文の途中の 一から+やり直す・作り直す・始める…(レイアウトを一から作り直した が 位置から だった。4024、ユーザ報告)
        if following.hasPrefix("から"),
            multiClauseIchiKaraVerbHeads.contains(where: { following.dropFirst(2).hasPrefix($0) }) {
            return true
        }
        if following.hasPrefix("たす") || following.hasPrefix("ひく") || prefix.hasSuffix("たす") || prefix.hasSuffix("ひく") {
            return true
        }
        // 分数(三分の一)
        return prefix.hasSuffix("いちにち") || prefix.hasSuffix("ぶんの")
    }

    // きんきん+に の後ろに語が続き、それが キンキン の述語(冷える/冷やす/凍る/冷たい・なる・する)でないときは 近々に(4010、ユーザ指定)。
    // キンキン を登録して seed の先頭に置いた(4009)ら、きんきんにかいさいする が キンキンに開催する になった。
    // きんきんに だけ・きんきんにひえた・きんきんのびーる・きんきんする は キンキン のまま
    static let multiClauseKinkinPredicateHeads: [String] = [
        "ひえ", "ひや", "こお", "つめた", "なる", "なっ", "なり", "なれ", "なら", "する", "して", "した", "しま", "しよ", "しな", "しと",
    ]
    static func isSoonKinkinContext(following: String) -> Bool {
        guard following.hasPrefix("に"), following.count >= 2 else {
            return false
        }
        let afterParticle = String(following.dropFirst())
        // 打っている途中(きんきんにひ)も キンキン のまま(述語の頭の途中まで一致していれば キンキン)
        return !multiClauseKinkinPredicateHeads.contains { afterParticle.hasPrefix($0) || $0.hasPrefix(afterParticle) }
    }
    // 上の文脈での 近々 の加点と キンキン(登録語の床つき)の減点
    static let multiClauseSoonKinkinBonus = 1500
    static let multiClauseSoonKinkinKatakanaPenalty = 6000

    // に の直後の 放っ…(はなって/はなった/はなっていない)の減点(4011、ユーザ報告: ぐれいひょうじにはなっていない が グレイ表示に放っていない)。
    // 複合助詞 には は に より 900 高く、はなっ… を 1 ノードで読む 放っ…(放つ の活用形)と なっ…(なる)が同じ定額なので、
    // 〜にはなった/〜にはなっていない が軒並み 〜に放った/〜に放っていない になっていた(便利に放った/問題に放っていない/有名に放っていない)。
    // 放つ は『何かを どこかに 放つ』形なので、手前に を がある(矢を的に放った)か、放つ先になる語(世/野/空/海…)の直後のときだけ今までどおり
    static let multiClauseReleaseVerbAfterNiPenalty = 2000
    // 事欠く(ことかく)の活用形(事欠いて/事欠いている/事欠かない)の、に の直後でないときの減点(4218、ユーザ報告:
    // こんなことかいているひとがいた が こんな事欠いている人がいた)。活用形は 1 ノードの定額なので、こと+書いて(こと の値段+同じ定額)より
    // 必ず安い。事欠く は『〜に事欠く』の形(話題に事欠かない/言うに事欠いて/金に事欠く)なので、に/には/にも の直後と入力の頭(ことかいて だけ)は今までどおり。
    // こと の値段(手前の語との組が LM に無いと 3,500 前後)を越える幅
    static let multiClauseKotokakuWithoutNiPenalty = 4000
    // 放つ先になる語の読み(世に放つ/空に放つ/宙に放つ)。文頭か助詞の直後にこの読みが立っているときだけ。
    // を 無しでもよく言う語に限る(自然/点/物 のような 〜にはなっていない が普通の語は入れない。野=の も、〜のにはなっていない と重なるので入れない)
    static let multiClauseReleaseTargetNounReadings: [String] = [
        "よ", "そら", "おおぞら", "よぞら", "くうちゅう", "ちゅう", "こくう", "うみ", "やみ", "しほう",
    ]
    // を を探す範囲(に の手前の字数)。矢を的に/鳥を大空に は届き、本を読んだが有名に のような前の節の を は拾わない
    static let multiClauseReleaseVerbObjectLookbackCount = 6
    static func isReleaseVerbContext(beforeNi prefix: String) -> Bool {
        if prefix.suffix(multiClauseReleaseVerbObjectLookbackCount).contains("を") {
            return true
        }
        return multiClauseReleaseTargetNounReadings.contains { noun in
            guard prefix.hasSuffix(noun) else {
                return false
            }
            let before = prefix.dropLast(noun.count)
            return before.last.map { "をはがもの".contains($0) } ?? true
        }
    }

    // 連体の な+言い分 の加点(勝手な言い分だ/一方的な言い分。4014、ユーザ報告: かってないいぶんだ)。勝手+ない の加点を外しても、
    // 買ってない(派生 7200)+異聞 が 勝手+な+言い分 に約 2500 勝った(な→言い分 は言語モデルに無く 7743)。
    // 言い分 の後ろが入力の終わりか助詞・だ のときだけ。組の表に置くと きれいないいぶんしょう(きれいないい文章)まで な+言い分+しょう になった
    static let multiClauseNaIibunBonus = 3000
    static let multiClauseNaIibunFollowerCharacters: Set<Character> = Set("だでをがはもにのとやばよねな")

    // 形容詞の語幹+め の辞書語の直後の かな な の値段の上限(4022。適用箇所のコメント参照)
    static let multiClauseMeNounNaCost = 2500
    // め を い に替えた形容詞の語のコストの上限。細い(こまい と読む稀な行。9487)で こまめな が 細めな になったので、よく使う読みの形容詞に限る
    // (大きい 8149/小さい 8677/少ない 7830 は対象)
    static let multiClauseMeNounNaAdjectiveMaxWordCost = 9000
    // 稀な読み・別表記の形容詞から作った め の形(巨きめ/細め=こまめ)の減点。活用で作る形は定額で、辞書語の 大きめ・小まめ より安かった
    static let multiClauseRareAdjectiveMeFormPenalty = 3000
    // て/で 形の直後の かな なきゃ/なくちゃ の値段の上限(4018。適用箇所のコメント参照)
    static let multiClauseTeFormNakyaReadings: Set<String> = ["なきゃ", "なくちゃ", "なけりゃ", "なけれ"]
    static let multiClauseTeFormNakyaCost = 3000

    // 入力の終わりの にし(4013、ユーザ報告: ひくめにし が 低め西/卑め西。たかめにし/おおめにし/はやめにし も 〜め西)。
    // 〜にして/〜にした/〜にします を打っている途中の形で、に+する の連用形。入力の終わりの し は裸の接続助詞として重く、
    // かなの にし(10604)も高いので、名詞 西(3450)が勝っていた。語の直後の、入力の終わりの かな にし をこの値段まで下げる。
    // 直前が 〜め(低め/多め/早め)か形容動詞の語幹(きれい/静か/元気/大事)のときだけ。ほかの語(東と西/駅の西/川西/北西)は対象外。
    // 4156 で上限を区間の値段に直したら 3000 では 静+西 に負けたので 1000(4155 までは文頭からの合計に掛かっていた)
    static let multiClauseTrailingNiShiCost = 1000

    // 文頭の は+しない…(4011、ユーザ指定: はしないでしょ が 橋ないでしょ)。〜はしない の後ろ半分から打った断片で、は は助詞。
    // 文頭の助詞の減点(2000)に、橋(はし)が文頭から立つぶんの追加減点(3500)が重なって、橋+ない に 3250 負けていた。
    // する の打ち消し・進行の打ち消しの形だけ(はしる=走る/はした=端た/はしご はここに入らない)
    static let multiClauseBOSHaSuruNegationHeads: [String] = [
        "しない", "しません", "しなかった", "しなく", "しなきゃ", "しなけれ", "してない", "していない", "してません", "していません",
    ]

    static let multiClauseSeedOrderNounBonusesByReading: [String: Int] = [
        "にほん": 800, "ほうだい": 800, "おん": 800, "うち": 800, "そうりょう": 4200,
        // かわら は文の中でも 川原 を先に(語だけの かわら は seed の順で 川原、河原、瓦。文の中は LM の順で 河原 が先頭だった:
        // かわらへおりて が 河原へ下りて、ひろいかわらだ が 広い河原だ、かわらをあるき が 河原を歩き。4244、ユーザ指定)
        "かわら": 2500,
        // こわれる は文の中でも 壊れる を先に(請う の受け身の 請われる と、かなの こわれる が活用の定額 7200 で、辞書の 壊れる 7666 に
        // 勝っていた: からだがこわれる が 体がこわれる、じんぞうがこわれるんだよ が 腎臓が恋われるんだよ。4246、ユーザ報告)
        "こわれる": 1500,
        // おとしもの は文の中でも 落とし物 を先に(おとしものをした が かな だった。4247)
        "おとしもの": 1500,
        // なまけもの は文の中でも 怠け者 を先に(なまけものだ/かれはなまけものだ が ナマケモノだ だった。語だけは 怠け者 が先頭。
        // 4248、ユーザ指定)
        "なまけもの": 2000,
        // はんとし は文の中でも 半年(いちねんとはんとし が 1年とハントし だった。4249)
        "はんとし": 1500,
        // すいすい は文の中でも かな を先に(すいすいおよぐ/すいすいにほんごをかける が スイスイ… だった。4248、ユーザ指定)
        "すいすい": 1500,
        // まぐろ/じゃこ は かな を先に(文の中も。seed と同じ順。ユーザ指定 4018)
        "まぐろ": 1500, "じゃこ": 1500,
        // うなぎ も かな、鰻、カタカナ の順(うなぎていしょく が ウナギ定食、うなぎを が 鰻を だった。4268、ユーザ指定)。
        // 鰻→を 733、ウナギ→の 638 の記録があり、かな は記録が無い(うなぎ+を は 3407)ので、まぐろ より大きい値が要る
        "うなぎ": 4000,
        // さば は文の中でも 鯖 を先に、ほっけ は かな を先に(seed と同じ順。さばていしょく が サバ定食、ほっけていしょく が 法華定食 だった。
        // 4269、ユーザ指定)。さば を かな先頭にする形は いたんださば(傷んだ鯖。4186)が全部かなになったので取らない
        "さば": 1500, "ほっけ": 3000,
        // がせねた は文の中でも ガセネタ を先に(がせねたをつかまされた が がせネタを掴まされた だった。語だけは ガセネタ が先頭。
        // 4270、ユーザ指定)。3 つとも LM に無く、カタカナは 11700、がせネタ は 8700 なので、3000 より大きい値が要る
        "がせねた": 3500,
        // 青み/茶色み/苦み、泡持ち(seed 先頭。文の中では 青味/苦味/泡持 が先だった。3800、一括検査 3767)
        "あおみ": 3000, "ちゃいろみ": 3000, "にがみ": 3000, "あわもち": 1200, "しょくりょう": 2000, "ぜんさい": 2000,
        // 四月(seed で供給。3612)。し+月 の 2 ノードより先に(しがつようか→四月八日)。ひざしがつよい(日差しが強い)は崩さない幅
        "しがつ": 1500,
        // 透過(seed 先頭、ユーザ指定 4184)。とうかにしない が 投下にしない だった
        "とうか": 1500,
        // 楽勝(seed 先頭、ユーザ指定 3747)。楽所(雅楽の語)+茹だった が 678 安く、らくしょうだった が 楽所茹だった だった
        "らくしょう": 1500,
        // 手掛かり(seed 先頭、ユーザ指定 3988)。てがかりが が 手がかりが だった(LM に 手がかり→が の組はあるが 手掛かり→が は無い)
        "てがかり": 3000,
        // かもしれん(seed の句、ユーザ指定 4004)。かもしれんね が 化も知れんね だった
        "かもしれん": 3000,
        // 下線出ない(seed 先頭、ユーザ指定 3988)。句の seed は未知語の値(8700)で、かせんでないか が 貸せんで+ない+か だった
        "かせんでない": 3000,
        // 1周(seed 先頭、ユーザ指定 3748)。いっしゅうまわった が 壱州回った だった
        "いっしゅう": 1500,
        // 悠仁(seed 先頭。3831)。LM に無い語なので、ひさひとさま/ひさひとしんのう が LM にある 寿人 になっていた
        "ひさひと": 3000,
        // 少々(seed 先頭)。LM は 少将 が安く、しょうしょうおまちください が 少将お待ちください だった(3839)
        "しょうしょう": 1500,
        // 期限(seed 先頭)。LM は 起源(5076)と 期限(5111)がほぼ同じで、後ろの 1 字ごとに入れ替わっていた
        // (きげんが は 期限、きげんがあ は 起源、きげんがあった は 期限。打っている途中で変わると困る。3843、ユーザ指摘)
        "きげん": 1200,
        // 二度と(seed 先頭、ユーザ指定 3852)。にどとしない が に+度+と+しない だった
        "にどと": 3000,
        // 位置(seed 先頭、ユーザ指定 4009: 一 より 位置 を連文節でも先に)。かたんいち が 下端一、じょうたんいち が 上端一、
        // しゅうりょういち が 終了一 だった(LM は 一 が安い。900 では届かない)。世界一/日本一/宇宙一 は LM の組で 一 のまま。
        // 数の 一 の文脈(isNumeralIchiContext)では加点しない
        "いち": 1500,
        // キンキン(seed 先頭、ユーザ指定 4009)。きんきんに/きんきんにひえた が 近々に だった
        "きんきん": 3000,
        // 附属(seed 先頭、3772 のユーザ指定の順)。連文節(ふぞくしている/ふぞくの)は 付属 が先で、活用した 5 形と食い違っていた(3855)
        "ふぞく": 1500,
        // 累計(seed 先頭、ユーザ指定 3853)。るいけいで/売上のるいけい が 類型 だった(LM は 類型 6259 < 累計 6517)
        "るいけい": 800,
        // 伊敷さん(seed 先頭、ユーザ指定 3853)。いしきさん が 意識+さん だった(意識 4003 ≪ 伊敷 9102)
        "いしきさん": 3000,
        // 今朝(seed 先頭)。袈裟 の LM(6896)が 今朝(7272)より安く、けさおきた が 袈裟起きた だった(3749、ユーザ報告)
        "けさ": 1500,
        // 個室(seed 先頭)。単独は 個室、固執 の順なのに、こしつなら は 固執なら が先頭だった(3795、ユーザ報告)
        "こしつ": 1500,
        // 大体(seed 先頭)。LM は 代替(5388)が 大体(6831)より安く、だいたいそこにある が 代替そこにある、
        // よくつかうのはだいたい が よく使うのは代替 だった(3796、ユーザ報告)。代替案/代替物/代替エネルギー/代替手段/代替する は
        // 1 語または活用形で 代替 のまま(回帰テストで確認)
        "だいたい": 2500,
        // 柘榴(seed 先頭、ユーザ指定 3796)。文の中でも ザクロ(補助語彙)より先に
        "ざくろ": 4200,
        // 銀杏の木(seed 先頭、ユーザ指定 3752)。misc の 胃腸 が安く、いちょうのきが が 胃腸+の+木+が だった(1500 では届かない)
        "いちょうのき": 4200,
        "いちょうなみき": 4200,
        // 州名(seed 先頭、3684 ユーザ指定)。連文節では 襲名 が 983 安く、州名ではありません が 襲名では… だった(3696)
        "しゅうめい": 1500,
        // 焼鳥(seed 先頭、ユーザ指定 3572)を連文節でも。LM 未収録の 焼鳥(8700)が 焼き鳥(7716)に負け、後ろの の への遷移も
        // 1212 高く、やきとりのたれがない が 焼き鳥の… だった(3710。差 1730 を越える幅)
        "やきとり": 2500,
        // 刺身(seed 先頭、ユーザ指定 4120)を連文節でも
        "さしみ": 2500,
        // いのなか: 胃の中 を先頭、井の中 を 2 番目に(ユーザ指定 3686。衣の中/井野なか 等の合成が出ていた)
        "いのなか": 3000,
        // 同音語の seed 先頭を文の中でも(learningBOX 検査 3684 の [直す]、ユーザ指定。正解は先帝です/手摘みの端緒は 等)
        "ちゅうがい": 2500, "じょうそう": 4000, "こうてい": 2500, "せんてい": 2500, "さんど": 2500,
        "がんきょう": 2500, "しんぱく": 2500,
        "じゅえき": 2500, "ねんせい": 2500, "わりみず": 2500, "こひつじ": 2500, "かぼう": 2500,
        "そくぶ": 2500, "そしゃく": 2500, "さんしゅつ": 2500, "たんしょ": 2500,
        // 甲斐ノワール を文の中でも先頭に(vin の Kai Noir が文の中で先に立っていた。learningBOX 検査 3693)
        "かいのわーる": 2500,
        "さがん": 2500, "せっく": 2500, "おりびき": 2500, "しんしゅ": 2500, "えだ": 2500, "きふじん": 2500,
        // ほしい: 文頭・単独の形容詞は 欲しい を先に(かな ほしい と 19 差。3768、ユーザ指定)
        "ほしい": 300,
        // お世話(seed 先頭)を 御世話(dictUnknown 8700 vs 9000 で 300 差)に勝たせる。登録語 になって は連接を見ないので
        // お世話→に の連接(104)では足りない(お世話になって/お世話になっております。ユーザ指定 3632)
        "おせわ": 800,
        // にんじん(seed 先頭=かな)を連文節でも ニンジン(unigram 6633 < 7302、ニンジン→を 1506 の連接あり。かなには連接が無く
        // 後退 2 千台)に勝たせる(ユーザ指定 3632)。1500 では にんじんを が ニンジンを のままだった
        "にんじん": 2500,
        // macOS(seed 先頭)を Mac+OS の合成(MacOS。Mac→OS の連接 277)に勝たせる(ユーザ報告 3632)
        "まっくおーえす": 3000,
        // 生姜(seed 先頭)を連文節でも 省+が/章+が に勝たせる(しょうがいいね→省がいいね。ユーザ指定 3711)。しょうがない は別ノード
        "しょうが": 2000,
        // 手動(seed 先頭)を連文節でも(しゅどうのやつ→主導のやつ だった。主導 5454+の 812 < 手動 6154+の 1180 の差 1068。ユーザ指定 3778)
        "しゅどう": 1500,
        // 上等(seed 先頭)を連文節でも(できればじょうとう→できれば城東 だった。城東 6497 < 上等 7216。ユーザ指定 3778)
        "じょうとう": 1200,
        // 名店(seed 先頭)を連文節でも(かくれためいてん→隠れため移転 だった。ユーザ指定 3778)
        "めいてん": 1500,
        // 親切(seed 先頭)を連文節でも(しんせつよねー→新設よねー だった。新設 5109 < 親切 6742。ユーザ報告 3781)
        "しんせつ": 2000,
        // 安静(seed 先頭)を連文節でも(なるべくあんせい→なるべく安政 だった。安政 5557 < 安静 7099、Wikipedia の年号。3761、ユーザ指定)
        "あんせい": 1700,
        // ニッカ(seed 先頭)を連文節でも(にっかのふろんてぃあ→日課のフロンティア だった。日華 6925 < 日課 7272 < ニッカ 7995。3766、ユーザ指定)
        "にっか": 1700,
        // 複数回(seed 先頭)を連文節でも(ふくすうかいつけられる→複数買い付けられる だった。複数+買い付けられる 12254 < 複数回+付けられる 13900。
        // 3782、ユーザ報告)
        "ふくすうかい": 2200,
        // 砥石(seed 先頭)を連文節でも(といしじゃないと→と意思じゃないと だった。と+意思 の分割に負けていた。ユーザ指定 3778)
        "といし": 2500,
        // サイト(seed 先頭)を連文節でも(つくるさいと→作る際と だった。際+と の分割に負けていた。ユーザ指定 3778)
        "さいと": 2000,
        // 砥げない(seed 先頭)を連文節でも(ちゃんととげないよ→ちゃんと研げないよ だった。ユーザ指定 3779: どこでも 研げない より前)。
        // 研げない は辞書の 研げる の活用で、砥げない(砥ぐ の可能の派生)より ノード 1500+直後の よ 1817 安い
        "とげない": 3500,
        // つりばし: 送り仮名の本則は 吊り橋(BCCWJ では 吊橋 は出ない)。word_cost は同値 7863 で、
        // LM の 152 点差(吊橋7120 < 吊り橋7272。Wikipedia の橋名 ◯◯吊橋 由来)だけで連文節が
        // 吊橋 を採っていた。seed 先頭を連文節にも通す(2949)
        "つりばし": 400,
        // かおり: seed 先頭 香り を連文節にも通す(3570、ユーザ報告: かおりはうつしても→薫は写しても)。文中では 薫(5647)が
        // 香り(5985)より安く 338 差で人名が先頭になった。単文節と かおりは 単独は 香りは が先頭。幅は 338 を越える値。
        // 3715 の 香り成分/香りの果汁(香 だった)は、この幅を上げずに組の加点で直す
        "かおり": 400,
        // 朝日町/仁木町/色付き(seed 先頭。learningBOX 検査 3697 の [直す]、3715)
        "あさひまち": 1500, "にきちょう": 1500, "いろづき": 3000, "たまごいり": 2000,
        // 何年/何年生(seed 先頭。なんねんに/なんねんせい が 難燃に/難燃性 だった。ユーザ報告 3715)
        "なんねん": 1500, "なんねんせい": 1500,
        // 濃さ(seed 先頭。LM に無く、こさが/味のこさ/こさを変える で コサ や かな こさ に負けていた。ユーザ報告 3719)
        "こさ": 1500,
        // 眼鏡(seed 先頭)。形容詞+めがね が 目+が+ね に 186 差で負けていた(強い→目 の観測が強い。ユーザ報告 3726)
        "めがね": 1000,
        // 辞書で先頭なのに連文節で負けていた語(陰干し→影干し/焦げ茶→焦げちゃ/唐辛子→トウガラシ/醸し→賀茂氏/落葉→洛陽/
        // 玉ねぎ/キノコ。learningBOX 検査 3678 の確認表)
        // せいてん: 単文節は seed で 晴天 が先頭なのに、連文節は LM(聖典 6097 < 晴天 6685)で 聖典率 になっていた(ユーザ報告 3680)
        "せいてん": 1000,
        // かぶ: 単文節の seed は 株 先頭(ユーザ指定 3687)なのに、文の中では LM で 下部 だった(Appleの下部)
        "かぶ": 800,
        "かげぼし": 1500, "こげちゃ": 3000, "とうがらし": 1500, "かもし": 1500, "らくよう": 1500, "たまねぎ": 1500, "きのこ": 1500,
        // さきほど: seed 先頭 先ほど を連文節にも(先程の設定が だった。ユーザ報告 3672)
        "さきほど": 1500,
        // せんか: seed 先頭 選果 を連文節にも(正解は戦火です だった。ユーザ指定 3675。LM に 選果 が無い)
        "せんか": 3000,
        // びんづめ: seed 先頭 ビン詰め を連文節にも(ユーザ指定 3670)。ビン詰め は LM に無く 瓶詰め 7334 に負ける
        "びんづめ": 2000,
        // うる: seed 先頭 売る を連文節でも通す。LM は 得る4907 ≪ 売る6203 で、うるとしたら→
        // 得るとしたら / とちをうる→土地を得る になっていた。文語の 得る(うる)も現代語だが
        // 単独の うる は 売る が主(ユーザ指定 2925)。脱活用スパン用の opt-in 表(800)は
        // 辞書形スパンには効かず、差 1296 にも届かないのでこちらで与える
        "うる": 2000,
        // くると: クルト(Kurt)は Wikipedia 観測で unigram が安く、活用供給の 来ると(派生OOV 7200)に
        // 一律勝っていた。seed 先頭 来ると を連文節でも通す(ユーザ報告 2753)
        "くると": 3000,
        // たて: seed 先頭の名詞 縦 を連文節でも通す。単文節は seed で 縦 が先頭になったが、
        // たてにしたら/たてには は連文節が採られ 立てに が先頭のままだった(ユーザ報告 2755)
        "たて": 2500,
        // おいた: 老いた→とき/ばかり が Wikipedia で観測済みなのに対し 置いた→とき は未観測で、
        // 日常頻度と逆に 老いたときに/老いたばかり が先頭だった(ユーザ報告 2755)
        "おいた": 3000,
        // みな はかなが主流(LM みな5809≈皆5748)だが wc 皆4233≪みな7460 で連文節は漢字が勝つ。
        // 短span床(かな識別=wc7460 床上げ)ぶんを跨いで反転する値
        "みな": 3300,
        // にた は 似た が辞書に無く seed 供給(dictUnknown 8700)。かな にた(wc8000 床)との差を反転
        "にた": 2000,
        // くう: 空(主読み そら)の読み跨ぎ床 7172 が 食う(6911+500)を 239 差で跨ぎ、めもりーくうやつ→
        // メモリー空やつ になっていた(めもりーくう 単体は 空→EOS 未観測で 食う が勝つ)。差を跨ぐ値(2777)
        "くう": 600,
        // きどう: 起動 を連文節でも先頭に。軌道 4585 との unigram 差 870 を跨ぐ(seed コメント参照。2777)
        "きどう": 1200,
        // たる: 2かなの短span床で 垂 7907 < 樽 7913 と6差で 垂 が勝ち 大きな垂 になっていた。seed 先頭の 樽 を優先(2731)
        "たる": 300,
        // こうしゅう: 公衆(5717、→の 1362)に 甲州(6633、→の 1506)が負ける。ワイン用途で 甲州 を連文節でも先頭に(2735)
        // 3810: こうしゅうなど が 広州など だったので 3000 に上げてみたが、講習を受ける が 甲州を受ける になり(甲州 は地名で、
        // 講習/公衆 の文まで押しのける)、甲州など も直らなかった(甲州→など の実績が無いのが原因)。1500 のまま、甲州+など の組で直す。
        // 上げたとき 甲州+し が 甲州市 に勝った件は、名詞+し の規則(multiClauseMidSentenceShiAfterNonSuruNounPenalty)で別に止めた
        "こうしゅう": 1500,
        // しょうちく: seed 先頭の 小地区 が連文節では 松竹 に負けていた(72+のしょうちく が の松竹。3810、ユーザ報告)
        "しょうちく": 5500,
        // せんだい: seed 先頭の 仙台 が文の中では 千代+は の実績に負けていた(仙台は北緯38度 が 千代は。3815、ユーザ指定)
        "せんだい": 2000,
        // むしょく: seed 先頭の 無色 を文の中でも(無色の が 無職の。3815、ユーザ指定)
        "むしょく": 1500,
        // なんすい: 軟水 が と+なん+水 に負けていた(11.7と軟水に分類 が となん水。3815、ユーザ指摘)
        "なんすい": 2500,
        // せんしゅう: 先週(unigram 6896)が 千秋 6200 / 選集 6225 / 専修 6497 に負け、私も先週 が
        // 候補に出なかった(ユーザー報告 3141)。ノード単体の差(696)に加えて、時間副詞ゆえに
        // 先週→EOS が未観測で文末にすると更に 605 不利になるぶんも跨ぐ
        "せんしゅう": 1500,
        // おしい: 惜しい(7489)が 押井(6536)に負けていた。差 953 を跨ぐ値(3182)
        "おしい": 1200,
        // ならんで: 並んで と かな ならん+で が同点(13640)。ノード単体の差に加えて、て形は
        // 文末になりにくく 並んで→EOS が で→EOS より高いぶんも跨ぐ(3187)
        "ならんで": 1500,
        // おとそ: お屠蘇 は LM 未収録で、人名収穫の 音祖 に負けていた(3187)
        "おとそ": 2000,
        // かきかた: 書き方(6371)が 描き方(6536)に 1 ノード同士で負けていた。ちょっとだけ優先(2881、ユーザ指定)
        "かきかた": 600,
        // のみかた: 飲み方 は LM 未収録で seed 供給だと dictUnknown(8700)。の+見方(6778)をわずかに下回る幅
        // (2881、ユーザ指定「ちょっとだけ優先」)。彼の味方(彼+の+見方 9977)は 彼+飲み方 より安いまま
        "のみかた": 2200,
        // つけかた: の(文の頭の助詞 7135)+付け方(7200)が 野付(9500)+型(3730)に 1100 負けていた(seed コメント参照。4102、ユーザ報告)
        "つけかた": 1800,
        // ふゆみ/みよこ: 名の 冬美/美代子(語コストは収穫帯)が 冬+水戸、三代+こ の切れ端に負けていた(ふゆみとは が 冬水戸は。4107、ユーザ指定)
        "ふゆみ": 4000, "みよこ": 2500, "まり": 3500,
        // はっこう: 醗酵 7190 vs 発行 4301。出側 bigram(発行→を 等)も 発行 側にしか無いので広く取る(seed コメント参照。2880)
        "はっこう": 5500,
        // こうし: seed は既に 仔牛 先頭だが連文節は LM で 孔子(5918)/講師(5769)が 仔牛(7649)を
        // 押し出し 孔子の骨付きスネ肉 になっていた。仔牛 を優先(ユーザ指定 2880。講師 は 2 番手に下がる)
        "こうし": 2200,
        // うりかた: 辞書の 売り方(LM に無く 8700)を かなの派生 うり方(7200)より先に(うりかたは が うり方は だった。ユーザ報告 3739)
        "うりかた": 2000,
        // めいる: seed 先頭の メイル を連文節でも先頭に(めいるや が 名るや だった。ユーザ指定 3742)
        "めいる": 2000,
        // どくまで: seed 先頭の 毒まで を連文節でも先頭に(毒+間+で/独まで が先だった。ユーザ指定 3740)
        "どくまで": 2000,
        // こうしゅうし: 甲州市 7489 vs 広州市 7302(山梨県甲州市→山梨県広州市。2884、抜き取り検査)
        "こうしゅうし": 600,
        // きたはんきゅう: 北半球 は収穫コスト 13513(床 8700 級)で、来た(curated 文頭 700)+阪急 に負ける(2885)
        "きたはんきゅう": 1500,
        // えいじ: 英字 6422 vs エイジ 6073(えいじのにゅうりょく→エイジの入力。マニュアル検査 12 件、2890)
        "えいじ": 800,
        // へんかん: 変換 4799 < 返還 5667 だが から→返還 4598(沖縄返還)で 読みから返還 になる(同 3 件)
        "へんかん": 1000,
        // きゅうせい: 旧姓 6352 vs 急性 5830(ユーザ指定 2910。きゅうせいだった→急性だった)
        "きゅうせい": 1000,
        // かせん: 下線 6940 は 河川 5321/架線 6054/歌仙 6571/寡占 6722/貸せん(派生 7200)に囲まれる(下線付き→河川付き。
        // ユーザ指定 2890)。時+下線 に割れていた 耳下腺 は misc の curated にしたので持ち上げてよい(2891)
        "かせん": 2500,
        // じょうりゅう: 蒸溜 は LM 未収録(蒸留 6510 のみ)。ユーザー指定で 蒸溜 を優先(2879)
        "じょうりゅう": 3000,
        // にっしょく/げっしょく: 日蝕 8139 vs 日食 5855、月蝕 7995 vs 月食 6396(ユーザ方針で 蝕 優先。2896)。
        // 金環日蝕/部分日蝕(astronomique)が 金環+日食 の合成に負けないための幅も兼ねる
        "にっしょく": 3000,
        "げっしょく": 2500,
        // こうみ/かじゅう/ほしょう: 辞書にはあるが LM で日常語・地名に負ける(ユーザー指定 2879)。
        // 小海(地名、こうみ)7059 < 香味 7537 / 荷重 6396 < 果汁 6433 / 保障 5398 < 保証 5502
        // こうみ は 1500 では な→子(4226)+海(2871、海→を 1418)の単漢字連鎖にも負けた
        // (芳醇な香味を形成する→芳醇な子海を形成する。2884、抜き取り検査)
        "こうみ": 2500,
        "かじゅう": 2000,
        "ほしょう": 600,
        // ぶどう: かな正書(ユーザー指定)だが、ブドウ→を 1141 のような出側 bigram の実績が
        // かな側に無く、表外訓の減点(1500)だけでは ブドウを使う に負ける。差(約600)を跨ぐ値(2878)
        "ぶどう": 1200,
        // さんち: 産地 5555 が 山地 5495 に 60 差で負ける(seed コメント参照。2878)
        "さんち": 600,
        // きこう: 気候 5091 が 機構 4758 に負ける。入り側 bigram(が→機構)も安いので
        // 単純な unigram 差(333)より広く取る(seed コメント参照。2878)
        "きこう": 1500,
        // しよう: 使用 は node は安いが出側 bigram で 仕様 に負ける(seed コメント参照。2878)
        "しよう": 600,
        // しゅうと: 州都 が 州+と の分割に負ける(seed コメント参照。2878)
        "しゅうと": 2000,
        // からくち/あまくち: 辛口/甘口 が から+口 / 甘く+力 の分割に負ける。出側 bigram が
        // 無い(未観測=バックオフ)ぶんまで跨ぐ必要があり、他の読みより大きい(seed コメント参照。2878)
        "からくち": 5000,
        "あまくち": 5000,
        // こおり: 郡(ぐん 4705 の借用、→が 1734)が 氷(5429、→が 1142)に 132 差で勝つ。日常語 氷 を優先(2737)
        "こおり": 800,
        // なはし は 那覇市(wc10199=Sudachi の収穫底値帯)しか無く、那覇(7869)+し(2760)の
        // 分割の方が安い。連文節側も 那覇→市 / 市→水道 の bigram が未観測で止められず
        // 那覇し水道局 になる。実在の自治体名なので1ノードを勝たせる(2564)
        "なはし": 3000,
        // かまぼこ は LM が かまぼこ7216 < 蒲鉾7272 の僅差で、連文節だと かな が先頭に立つ。
        // 食品名は漢字表記を主に(seed の並びと揃える。2564)
        "かまぼこ": 300,
        // ならせる系: seed 先頭の 鳴らせる(a2 供給)を なる族の使役(成らせる=b2 供給)より前へ。
        // どちらも LM 未収録の OOV なので僅差、seed の並び意図で反転する(2519)
        "ならせる": 2000, "ならせて": 2000, "ならせた": 2000,
        // たぶん はかな先頭(ユーザー指定)。LM 多分6808<たぶん7079 の僅差を反転
        "たぶん": 800,
        // おとく は Sudachi に お得/おトク が無く seed 供給(先頭=お得)。全かなエコー
        // (おとくです)や 音+下った(おとくだった)の跨ぎ合成より お得 を優先する差分。
        // 上限注意: 5000超は お得意(9205)/乙訓 等の おとく? 実在語を侵食する(2524/2526)
        "おとく": 3300,
        // ばい は助数詞 倍 の読み別 wc(8195)が 杯6866/枚7290 より重く、短span床で
        // 倍ぐらいに 等が 杯 に負ける。床差(~800)+マージンで反転
        "ばい": 1500,
        // ねあがり は地名 根上 の unigram(7406)が 値上がり(7537)より安い Wikipedia
        // バイアス。僅差(131)+マージンで反転
        "ねあがり": 800,
        // いくつ はかな主流(uni 4779≪幾つ5884)だが、かな識別の床上げで 幾つ が勝つ
        // (みな と同型)。床差を跨いで反転する値
        "いくつ": 3300,
        // はりわすれ は curated 2語(貼り忘れ/張り忘れ)が LM 無情報で分割経路の同点勝負に
        // なり、はりわすれた 等で 張り が先行する。seed 先頭(貼り忘れ)を優先
        "はりわすれ": 800,
        // きかんし は 機関誌/機関紙/気管支 が収穫底値(>=10000)で、帰還+し 等の合成に負ける。
        // seed 登録で単文節は是正済み。連文節側も seed 先頭(機関誌)へボーナスで揃える
        "きかんし": 1500,
        // とき はかな正書の形式名詞(ユーザー方針で 時 より前)。連文節では unigram
        // (時3807 < とき4282)で漢字が勝つため、seed 先頭(とき)へ差+マージンのボーナス。
        // 述語直後は既存の形式名詞ペナルティが担当し、ここは助詞直後(のときは 等)に効く
        "とき": 800,
        // ため も同方針の形式名詞(ユーザー指定 2538)。unigram はかな優位(3227≪5103)だが
        // bigram(為→に603<ため→に753 等の文語バイアス)で 為 が勝つ文脈を反転する
        "ため": 800,
        // はんにち: 半日 6988 vs 反日 6955 の僅差で連文節だけ 反日程度 になっていた(ユーザ報告 2798)
        "はんにち": 600,
        // かたん は 下端 を先頭に(ユーザ指定 2535。設計/工作で頻用)。word_cost 差
        // (下端7404 − 加担6518 = 886)+勝たん等の活用OOV との差を跨いで反転する値
        "かたん": 2000,
        // うまい はかな正書(seed済み)だが、連文節では 上手い が bigram 料理→上手
        // (3205、じょうず読みの統計)を読み跨ぎ借用して勝つ(りょうりうまい→料理上手い)。
        // 借用bigramとかなunigram(6785)の差(~3580)を跨いで反転する値(2540)
        "うまい": 4000,
        // じょうず は 上図 が wc(7388<7910)+bigram(に 1242 vs 740)の合算僅差(~20)で
        // 勝っていた。seed 先頭(上手)へ僅差+マージンのボーナス(2543)
        "じょうず": 800,
        // ごはん は ご飯 が dictionary_entries に無く(wc7629 のみ)、連文節では
        // 語+版 の分割合成が勝って 炊き込んだ語版 になっていた。seed 先頭(ご飯、
        // uni6625)を a2 供給+ボーナスで分割より前へ(ユーザ指定 2554)。ごはんだけ の 語版だけ は、ここを上げると
        // ごはんが炊ける/朝ごはんの支度 のかな先頭が崩れるので、文頭の 語 を下げて直す(multiClauseSentenceInitialGoBeforeHanPenalty)
        "ごはん": 2000,
        // 順位の 1位(seed 先頭)を文の中でも。いちいをとる が 一+位 で 1位を取る が出なかった(ユーザ指定 3982)。
        // かれがいちいだ が 彼が一意だ だった(が→一意 の組が強い。ユーザ指定 3983)ので 3000→4500。一意に決まる/一意な は残す
        "いちい": 4500,
        // おもろまち は収穫底値(wc10496)+LM 未収録で、お諸町 等の分割に負ける。
        // かな正式表記の地名なので seed 供給+強ボーナスで連文節にも出す(2554)
        "おもろまち": 3000,
        // なるので は 鳴る/成る+ので の分割が かな を上回る。かな句スパンを供給+
        // ボーナスで先頭に(音が鳴る 等、別スパンの 鳴る は不変)(2556)
        "なるので": 2000,
        // ですかね は ですか の辞書が 出須賀(収穫wc10000)のみで 出須賀ね になる。
        // かな句スパンを供給+ボーナスで先頭に(2556)
        "ですかね": 2000,
        // ですもんね も同型(です+門/物/紋+ね の合成が勝つ)。かな句スパンを先頭に(2559)
        "ですもんね": 2000,
        // ひとばん は 一晩 が辞書・LM未収録(seed供給)で、連文節は 人+版 の分割が
        // 勝って 人版 が先頭だった(実機トレースで確定)。ボーナスで 一晩 を最良にし、
        // 丸ごと1ノード経路として単文節(一晩 先頭)に委ねる(2563)
        "ひとばん": 3000
    ]
    // 形容動詞語幹の判定閾値: prev→な の bigram コストがこの値以下なら形容動詞とみなす
    // (便利491/静か425/元気1129 は形容動詞、馬2944 は偶発的な名詞→な なので除外)。
    static let multiClauseNaAdjectiveBigramThreshold = 2000
    // 形容動詞語幹直後の名詞化 さ のクランプ。語幹の unigram 差(検挙6325 vs 謙虚7005 等)を
    // 確実に跨ぐ強い値(さ は元から安く 1200 では差が出ない)。
    static let multiClauseNaAdjectiveSaCost = 400
    // 読み末尾 さ のときの形容動詞語幹ノードへのボーナス。語幹 unigram 差(680)+
    // される分割由来 bigram(検挙→さ532)を、さクランプ(400)込みで確実に跨ぐ値。
    static let multiClauseNaAdjectiveSaStemBonus = 1200
    // 疑問の連体詞 どの の直後の名詞を補う(3720、ユーザ報告: どのろご が 度のロゴ だけ)。LM は どの→名詞 の観測が少なく、
    // 度+の+名詞 の の→名詞 に負けた(どのロゴ 180 差、本 1131、地図 1142、ぶどう 883。ほかに 度の店)。
    // 度の強い/度の過ぎた は後ろが形容詞・動詞なので対象外
    // 4271: 言語モデルの記録が少ないほかの連体詞の直後も同じ(ユーザ報告: どういういえ が どういう言え)。後ろに続く語の記録は
    // どういう 8、どんな 25、そんな 19、こんな 17、あんな 4、いろんな 4、小さな 81(この 1853、その 2165 は多いので入れない)。
    // 記録が無いと、短い読みの名詞は辞書の値(家 6087)まで上がり、活用形(言え 5789)に負ける。こんないえ/そんないえ/あんないえ も 言え、
    // どういうすえ が どういう吸え だった。対象は multiClausePrenominalAdjectivalSurfaces(こういう…)と
    // multiClauseDemonstrativeSurfaces(こんな…)の直後。大きな/小さな は後ろに形容詞が続くので入れない(大きな丸い石 が 大きな丸井医師 になった)。
    // とき/もの などの形式名詞はかなで書くので除く(どういう時 になった)。
    // こちらは言語モデルにある語か登録語だけ(まれな地名・人名を上げない)
    static let multiClauseDonoNounBonus = 1500
    // 名詞(漢字・カタカナの語)の直後の なみ は接尾の 並み(韓国並み/例年並み/世間並み)。単独の語の 波 が安く、
    // 韓国波/日本波/世間波/例年波/家族波 だった(韓国→波 12323 < 並み 13244 < 並 13426。3725、ユーザ報告)。
    // 並み を先(この値)、並 を次(500 少なく)。文頭(波が高い)と助詞・連体詞の後ろ(海の波/大きな波)は対象外
    static let multiClauseNounSuffixNamiBonus = 2000
    // 中(なか)+が の加点(かっこのなかがよめません/はこのなかがみえない/なかがからっぽ)。LM は 仲が良い/悪い の記事の偏りで
    // 仲→が 692 に対し 中→が 3266。の の後ろ(の→中 2492/の→仲 4771)でも 295 負け、文頭(中 6173/仲 6264)では 2483 負けて
    // 括弧の仲が読めません/仲が空っぽ だった(ユーザ報告 3952)。文頭の差を越える幅。読みが なか の 中 のノードだけ(工事中が/一日中が は対象外)、
    // なか が文頭か の の直後のときだけ(夜中が/田舎が/山中が の中の なか は対象外。辞書の長い語で外すと 野中(のなか)が邪魔をする)。
    // 後ろが間柄の述語(下の表)のときは 中 でなく 仲 のノードに同じ幅を足す(夫婦の仲がいい。ふたりのなかがわるい は
    // 店名の なか川+ルイ だった)。が への遷移に一律に加点すると、の の後ろで 夫婦の中がいい になった。
    // 動詞で決まる名詞の表 は は/を/に と助詞なしにも効く(中はいい/中にいい物/仲良く に掛かる)ので使わない
    static let multiClauseNakaBeforeGaBonus = 2800
    // なか+が の直後に来ると 仲 に決まる述語の読みの頭。よく は 中がよく見える があるので、決まる形(よくて/よくな/よかっ)だけ
    static let multiClauseNakaRelationshipPredicatePrefixes: [String] = [
        "いい", "よい", "よくて", "よくな", "よかっ", "よさそ", "わるい", "わるく", "わるか", "わるそ", "ふかま", "こじれ", "けんあく",
    ]
    // なか+は/も/を も同じ向きに決める(なかはくらい が 仲は暗い、なかをみる が 仲を見る、ふたりのなかはいい が 2人の中はいい だった。3953)。
    // 文頭は 仲→は 1538/中→は 2230、仲→も 2375/中→も 3058、仲→を 1605/中→を 2213 でどれも 600 前後の負け。が より差が小さいので
    // 中 への加点は小さくする(なかはら/なかもと のような名字の頭の なか を割らない幅)。仲 への加点は が と同じ幅
    // (の の後ろは の→中 2492/の→仲 4771)
    static let multiClauseNakaBeforeOtherParticleBonus = 1500
    // なか+を の直後に来ると 仲 に決まる動詞の読みの頭(仲を取り持つ/仲を引き裂く/仲を深める)。さく/さい は 中を削除する/中を最初に見る に
    // 当たるので入れない
    static let multiClauseNakaRelationshipObjectVerbPrefixes: [String] = ["とりも", "ひきさ", "さかれ", "ふかめ"]
    // 場所・入れ物+の+なか は、後ろが いい/悪い でも 中(いえのなかがいい が 家の仲がいい だった。3953)。の の前の読みの末尾で見る
    // 3954 で語を増やした(がっこうのなかがいい が 学校の仲がいい)。くらす/ちーむ/かぞく のような人の集まりは入れない(仲 がふつう)。
    // 名字の末尾と同じ読み(やま/かわ/もり/むら/いけ/なべ。杉山の仲/中村の仲)も入れない
    static let multiClauseNakaContainerReadingSuffixes: [String] = [
        "いえ", "へや", "くるま", "はこ", "ふとん", "こたつ", "ふろ", "みせ", "たてもの", "でんしゃ", "ばす", "てんと", "かばん", "ふくろ",
        "がっこう", "きょうしつ", "かいしゃ", "おふぃす", "じむしょ", "こうじょう", "そうこ", "たいいくかん", "としょかん", "びょういん",
        "えき", "くうこう", "ひこうき", "ふね", "ちかてつ", "しんかんせん", "たくしー", "びる", "まんしょん", "あぱーと", "ほてる", "りょかん",
        "おてら", "じんじゃ", "きょうかい", "こうえん", "ぷーる", "おゆ", "れいぞうこ", "ひきだし", "おしいれ", "くろーぜっと", "たんす",
        "ぽけっと", "さいふ", "ばっぐ", "りゅっく", "あたま", "しつない", "とんねる", "どうくつ",
    ]
    // 否(いな)+か は 〜か否か の形だけ(するか否か/賛成か否か)。か が前に無い いな+か は減点する(いなかがすき が 否かが好き、
    // いなかのくらし が 否かの暮らし だった。否 5831+否→か 47 が 田舎 6294 より安く、田舎→が/は の記録も無い。ユーザ報告 3953)
    static let multiClauseInaWithoutPrecedingKaPenalty = 2500
    // する+たい の連用形(〜したく)の直後に する の活用は来ない(破約したく+しなさい)。したく で終わる区間の派生ノードは、
    // 後ろが する の活用のとき減点する(はやくしたくしなさい が 破約したくしなさい だった。派生の定額 7200 が 早く+支度 より安い。3953)
    static let multiClauseTaiContinuativeBeforeSuruPenalty = 3500
    static let multiClauseSuruFormReadingPrefixes: [String] = ["する", "して", "した", "しな", "しま", "しよ", "しろ", "すれ"]
    // のす(伸す/熨す)+たい は目的語の を の後ろか文頭だけ(餅を伸したくて)。それ以外の のした〜 は の+する+たい
    // (かれのしたくないこと が 彼伸したくないこと だった。の→し 4766 が高く、派生の定額 7200 の 伸したくない に 61 負けていた。3953)
    static let multiClauseNosuTaiWithoutObjectPenalty = 1500
    // したく の直後に来ると する+たい に決まる読みの頭(したくない/したくなる/したくて、したくはない/したくもない)。
    // このとき 支度 のノードを減点する(かれのしたくなかったこと が 彼の支度なかったこと だった。の の後ろでは の→支度 の加点の分を戻す
    // 幅で、文頭などほかの位置でも同じ向きに掛かる。3953)。て は後ろが決まる形だけ(支度手伝って/支度手間取る の て を巻き込まない)、
    // なか は なかっ だけ(支度なかなか終わらない/支度半ば)。読みが て で終わる形(したくて)はコード側で見る
    static let multiClauseShitakuTaiTailPrefixes: [String] = [
        "ない", "なかっ", "なく", "なる", "なっ", "なり", "なれ", "ても", "ては", "てた", "てし", "てな",
        "はない", "はなかっ", "はなく", "もない", "もなかっ", "もなく",
    ]
    static let multiClauseShitakuBeforeTaiTailPenalty = 2000
    // したく+も+できる/整う は 支度(したくもできた が したくも出来た だった。動詞で決まる名詞の表 は も を飛ばさないので別に見る。
    // 支度 を表の選好と同じ水準(4000)にする幅。3954)。文頭か の の直後だけ(べんきょうしたくもできない の する+たく+も に当てない)
    static let multiClauseShitakuBeforeMoVerbBonus = 2800
    static let multiClauseShitakuMoVerbPrefixes: [String] = ["もでき", "もととの"]
    // した の直後が形式名詞(したこと/したもの/したとき)のとき、した は する の過去で、下/舌 ではない(かれのしたこと が 彼の下こと
    // だった。の→下 が安く、の+し+た+こと に 269 勝っていた。机の下に/橋の下を は後ろが助詞なので変わらない。ユーザ報告 3954)
    static let multiClauseShitaBeforeFormalNounPenalty = 1500
    static let multiClauseShitaFormalNounPrefixes: [String] = [
        "こと", "もの", "とき", "ところ", "あと", "ため", "わけ", "はず", "つもり", "まま", "とおり", "ほう", "けっか", "ばあい", "ひと",
    ]
    static let multiClauseShitaNounSurfaces: [String] = ["下", "舌"]
    // 終助詞の かも の直後に漢字の内容語が続く並びの減点(いかもぜんぶ が 衣+かも+全部 だった。名詞+かも は 1200 で立ち、
    // 以下+も+全部 に 1410 勝っていた。ユーザ報告 3954)。かも は節の終わり(かも/かもね/かもしれない)に来る。
    // かも知れない/かも分からない は漢字でも続くので読みの頭で外す
    static let multiClauseKamoBeforeContentWordPenalty = 2000
    static let multiClauseKamoFollowerReadingPrefixes: [String] = ["しれ", "しん", "しら", "わか"]
    // 文頭の いか+も は 以下(単文節の いかも は 以下も が先頭なのに、後ろに語が続くと イカも〜 になる。以下 は読み別の値 7303 に
    // 床上げされ、文頭の イカ 7023 に 312 負ける。3954)。も の前だけ(いかがすき/いかをいためる の イカ は変えない)。
    // いかもたべる は連語表の イカ+も+食べる で出す
    static let multiClauseSentenceInitialIkaBeforeMoBonus = 800
    static let multiClauseKamoReadingID = MultiClauseSymbols.id("かも")
    // 追加語彙の語(sacoche の店名 なか川、床 1500)と同じ区間に立つ名字(中川)は、敬称の前(なかがわさんにあう)と、
    // 一人称+は の後ろの名乗り(わたしはなかがわです)で上げる(私はなか川です/なか川さんに会う だった。は→中川 と なか川 の差 3819 を
    // 越える幅。ユーザ報告 3954)。店の話(なかがわにいく/きょうのひるはなかがわです)は変えない。
    // 追加語彙の語が漢字だけの表記(登録した名字 仲河)のときは対象外(登録語を負けさせない)
    static let multiClauseSurnameOverCuratedHomophoneBonus = 4500
    static let multiClauseFirstPersonTopicReadings: [String] = ["わたしは", "わたくしは", "ぼくは", "おれは", "あたしは"]
    // 名乗りの尾。だ は読みの終わりだけ(だいすき/だけ に当てない)
    static let multiClauseSelfIntroductionTailPrefixes: [String] = ["です", "といいます", "ともうします"]
    // その分/この分(ぶん)の直後の形容動詞・形容詞(その分楽だよね/その分安い)。LM は 分→楽 の観測が無く 楽 の unigram(5449)で、
    // その+文楽(6831)+だよね に 900 差で負けて そのぶんらくだよね が その文楽だよね だった(3726、ユーザ報告)。
    // 幅は 1700〜2020 の間: になる/です は直前の語を見ない定額なので 楽 が 文楽 より安くなるまで(1700 超)要り、
    // 2020 以上では その文楽の演目 が その分楽の演目 になる(楽→の 978 と 文楽→の 658 の差)。両端はテストで守る
    static let multiClauseBunPredicateBonus = 1850
    // カ変「来る」の活用形(読み→漢字表層)。活用供給順で一段動詞の後に沈むため連文節に
    // 明示供給する。北/着た 等の同音とは競合し LM が文脈で選ぶ(単独 きた→北 は不変)。
    // 単文節の kuruInflectionForms(きてしまいました→来てしまいました 等の複合尾を含む)から
    // 自動生成する — 手書き7形だけだと きてしまいました 丸ごとspanにカ変が立たず、
    // 一段派生(着て/衣て/著て+しまいました)しか経路に無くなる(もうしょくばに… 対策)。
    static let multiClauseKuruFormSurfaces: [String: String] = {
        var map = Dictionary(
            KanaKanjiConverter.kuruInflectionForms.map { ($0.readingSuffix, $0.kanjiOutputSuffix) },
            uniquingKeysWith: { (first: String, _: String) in first }
        )
        // 終止/可能系はリスト外(単文節では辞書語・活用エンジンが賄う)なので旧map分を補完
        for (reading, surface) in ["くる": "来る", "くれ": "来れ", "これる": "来れる", "これた": "来れた"]
        where map[reading] == nil {
            map[reading] = surface
        }
        return map
    }()
    // 連用形+に(目的)直後の移動動詞ボーナス。北(名詞)5190+に→北4818 級を、来た(活用OOV
    // 7200)が上回れる水準に。移動動詞は 来/行/帰/戻 始まりの漢字表層で判定する。
    static let multiClauseContinuativeNiMotionVerbBonus = 3500
    // 連用形+に(目的)の 1 ノードを立てない、同じ読みの名詞との unigram 差(3723)。1 ノードは派生 OOV 定額(7200)で、
    // 連用形+に を LM が一度も見ていない動詞(生み/産み/膿み)でも 海(4571)+に より安く立ち、移動動詞ボーナスで
    // うみにいく→生みに行く になっていた(ユーザ報告)。LM に 連用形→に の実績が無く、名詞が連用形よりこれだけ
    // 安いときは名詞+に に任せる(分割の 生み+に は残る)。撮り(6239)/鳥(5228)、寝(6183)/値(4610) は差が小さく対象外
    static let multiClauseContinuativeNiUnattestedNounMargin = 2000
    // 連用形+に(目的)の直後の状態動詞への減点(3503)と、形容詞の直後の派生動詞への減点(3504)
    // なる/なれる/慣れる 系も目的の に には続かない(きょうしになれて が 供しに+慣れて で 教師に が出なかった。3750、ユーザ報告)
    static let multiClauseContinuativeNiStatefulVerbPrefixes: [String] = ["住", "居", "暮ら", "済", "澄", "慣", "馴", "成", "なれ", "なっ", "なる", "なり"]
    static let multiClauseContinuativeNiStatefulVerbPenalty = 2000
    // 文頭の と の直後には 連用形+に(目的)の 1 ノードを立てない: と+連用形の読み が、よく使う漢字の名詞になるとき(と+かい=都会)。
    // とかいにいく が と+買いに+行く、とかいにあこがれる が と買いに憧れる だった(と 2599+買いに 5000 が 都会 6997+に より 600 安い)。
    // 語の後ろの と(かれとかいにいく=彼と買いに行く)は助詞なのでそのまま。連語の表に 都会+に+行く を足す形は、加点が
    // 彼+都会+に+行く にも効いて 彼都会に行く になったのでやめた(バンコクの直しの確認で見つけた。4239)
    static let multiClauseSentenceInitialToNounMaxUnigram = 7000
    static let multiClauseAdjectiveBeforeVerbPenalty = 2000
    // 88 星座の標準和名(日本天文学会。astronomique.plist と対)。Sudachi の漢字/カタカナ表記(大熊座 15148、サソリ座 3703)は
    // 標準名(おおぐま座 18503)より word_cost が安く連文節で勝ってしまう(ぽらりすはこぐまざ→ポラリスは小熊座。2895)。
    // この読みでは標準名以外の 〜座 を減点する
    static let multiClauseConstellationStandardSurfacesByReading: [String: String] = [
        "あんどろめだざ": "アンドロメダ座",
        "いっかくじゅうざ": "いっかくじゅう座",
        "いてざ": "いて座",
        "いるかざ": "いるか座",
        "いんでぃあんざ": "インディアン座",
        "うおざ": "うお座",
        "うさぎざ": "うさぎ座",
        "うしかいざ": "うしかい座",
        "うみへびざ": "うみへび座",
        "えりだぬすざ": "エリダヌス座",
        "おうしざ": "おうし座",
        "おおいぬざ": "おおいぬ座",
        "おおかみざ": "おおかみ座",
        "おおぐまざ": "おおぐま座",
        "おとめざ": "おとめ座",
        "おひつじざ": "おひつじ座",
        "おりおんざ": "オリオン座",
        "かしおぺやざ": "カシオペヤ座",
        "かじきざ": "かじき座",
        "かにざ": "かに座",
        "かみのけざ": "かみのけ座",
        "かめれおんざ": "カメレオン座",
        "からすざ": "からす座",
        "かんむりざ": "かんむり座",
        "がかざ": "がか座",
        "きょしちょうざ": "きょしちょう座",
        "きりんざ": "きりん座",
        "ぎょしゃざ": "ぎょしゃ座",
        "くじゃくざ": "くじゃく座",
        "くじらざ": "くじら座",
        "けふぇうすざ": "ケフェウス座",
        "けんたうるすざ": "ケンタウルス座",
        "けんびきょうざ": "けんびきょう座",
        "こいぬざ": "こいぬ座",
        "こうまざ": "こうま座",
        "こぎつねざ": "こぎつね座",
        "こぐまざ": "こぐま座",
        "こじしざ": "こじし座",
        "こっぷざ": "コップ座",
        "ことざ": "こと座",
        "こんぱすざ": "コンパス座",
        "さいだんざ": "さいだん座",
        "さそりざ": "さそり座",
        "さんかくざ": "さんかく座",
        "ししざ": "しし座",
        "じょうぎざ": "じょうぎ座",
        "たてざ": "たて座",
        "ちょうこくぐざ": "ちょうこくぐ座",
        "ちょうこくしつざ": "ちょうこくしつ座",
        "つるざ": "つる座",
        "てんびんざ": "てんびん座",
        "てーぶるさんざ": "テーブルさん座",
        "とかげざ": "とかげ座",
        "とけいざ": "とけい座",
        "とびうおざ": "とびうお座",
        "ともざ": "とも座",
        "はえざ": "はえ座",
        "はくちょうざ": "はくちょう座",
        "はちぶんぎざ": "はちぶんぎ座",
        "はとざ": "はと座",
        "ふうちょうざ": "ふうちょう座",
        "ふたござ": "ふたご座",
        "へびざ": "へび座",
        "へびつかいざ": "へびつかい座",
        "へるくれすざ": "ヘルクレス座",
        "ぺがすすざ": "ペガスス座",
        "ぺるせうすざ": "ペルセウス座",
        "ほうおうざ": "ほうおう座",
        "ほざ": "ほ座",
        "ぼうえんきょうざ": "ぼうえんきょう座",
        "ぽんぷざ": "ポンプ座",
        "みずがめざ": "みずがめ座",
        "みずへびざ": "みずへび座",
        "みなみじゅうじざ": "みなみじゅうじ座",
        "みなみのうおざ": "みなみのうお座",
        "みなみのかんむりざ": "みなみのかんむり座",
        "みなみのさんかくざ": "みなみのさんかく座",
        "やぎざ": "やぎ座",
        "やざ": "や座",
        "やまねこざ": "やまねこ座",
        "らしんばんざ": "らしんばん座",
        "りゅうこつざ": "りゅうこつ座",
        "りゅうざ": "りゅう座",
        "りょうけんざ": "りょうけん座",
        "れちくるざ": "レチクル座",
        "ろくぶんぎざ": "ろくぶんぎ座",
        "ろざ": "ろ座",
        "わしざ": "わし座"
    ]
    static let multiClauseConstellationKanjiPenalty = 3000
    // 述語(活用派生/辞書形)直後の よう は様態・目的の助動詞でかなが正書。名詞接尾の 用 は床上げ免除(2813)で安く、
    // ついかしておくよう→追加しておく用 と立っていた(ユーザ報告 2910)
    static let multiClauseYouAfterPredicatePenalty = 3000
    // 文頭の だ(コピュラ)+漢字名詞(だくてん→だ句点)は非文。句点 は curated(床 1500)で だ+句点 5680 が 濁点 7505 に勝っていた(2910)
    static let multiClauseClauseInitialDaBeforeNounPenalty = 3000
    // 形容詞の て形(軽くて/安くて)の直後は形容詞が続くのが自然(軽くて濃い)。辞書形述語の い形容詞に加点し、
    // かるくてこい→軽くてこい/恋/故意 を是正(ユーザ報告 2910)
    static let multiClauseAdjectiveAfterKuteBonus = 2000
    // 文末の長音 ー(おくりましたー/たべましたー)は述語の引き伸ばし。素通り(7000/字)だと 送りました+ー が
    // 送り+増し+たー(派生 増し 6251+かな たー)に負けて 送り増したー になる(ユーザ報告 2898)。述語(活用派生/辞書形/
    // ます・です・た 等の末尾)直後の文末 ー は終助詞クラスタと同じ 1200 に置く
    static let multiClauseTrailingProlongationAfterPredicateCost = 1200
    // 終助詞(か/よ/ね/な/わ)+ー は既存の終助詞クラスタ(かー/よー/ねー)が受けるので含めない(なのかー の変種に 七日ー が混ざる)。
    // で(接続助詞の言いさし: はずなのでー/それでー)も伸ばし(はずなのでー→はずなのデー。ユーザ報告 2910)。に/と は なのにー が ナノにー に退行
    static let multiClauseTrailingProlongationPredicateTails: Set<Character> = ["た", "す", "だ", "い", "う", "る", "で"]
    // 副助詞・接続助詞の言いさしの伸ばし(出ないだけー/それだけー/行くけどー)。でないだけー が で+凪いだ+ケー、それだけー が それ+抱け+ー
    // だった(4171、ユーザ報告)。かなの助詞の直後の文末の ー を述語の後ろと同じ値段に。から は カラー と区別できないので入れない(赤いカラー。3793)
    static let multiClauseTrailingProlongationParticleSurfaces: Set<String> = [
        "だけ", "けど", "けれど", "まで", "ほど", "くらい", "ぐらい", "ばかり", "しか", "など", "って", "のに", "もん", "もの",
    ]
    // より(は/も) の直後の まし は比較の「まし(マシ)」でかなが正書(ないよりはましだ→ないよりは倍田。ユーザ報告 2898)。
    // ましだ には収穫底値の姓(倍田/眞志田/真志田 wc 10000)が 1 ノードで立ち、かな助詞直後は人名を許す規則の抜け道になる。
    // より 系の直後の まし 始まりは、かな/カタカナ頭を加点し漢字頭を減点する
    static let multiClauseYoriMashiPrevReadingSuffixes: [String] = ["よりは", "よりも", "より"]
    static let multiClauseYoriMashiBonus = 3000
    static let multiClauseYoriMashiKanjiPenalty = 3000
    // 連用形+副助詞(呼びさえ/読みすら/書きこそ)の供給(b5b)。五段の連用形単独は辞書に無い限りノードが立たず
    // (呼び は Sudachi に無く 予備 だけ)、よびさえすれば が 予備さえすれば になっていた(ユーザ報告 2894)。
    // この形は「連用形+さえ+する」の慣用(呼びさえすれば/読みすらしない)に限って自然で、名詞+さえ(予備さえあれば)
    // と競合するため、直後が する系(すれば/しない/する/しません)のときだけ加点し、それ以外と文末では減点する
    static let multiClauseContinuativeFocusParticles: [String] = ["さえ", "すら", "こそ"]
    static let multiClauseContinuativeFocusBeforeSuruBonus = 3500
    static let multiClauseContinuativeFocusWithoutSuruPenalty = 4000
    // 形容動詞+だ と同じ読みの名詞(らくだ: ラクダ/駱駝/かな らくだ と 楽+だ)を、終助詞の前と文末で下げる(3727、ユーザ報告)。
    // らくだよね が ラクダよね(26 差)、らくだね/すごくらくだよ が かな らくだ、じゅうぶんらくだ が 十分ラクダ だった。
    // 名詞の後ろにも付く助詞(から/や/だけ/の/に)は対象外(ラクダから降りる/ラクダや馬/ラクダに乗る)。
    // 1500 では らくだけど(ラクダ+けど と 楽+だ+けど が 116 差)に届かなかった
    static let multiClauseNaAdjectiveCopulaHomophoneNounPenalty = 2000
    // 名詞+並べる や(薬や/魚や/写真や)と 名詞+屋 の語(薬屋/魚屋/写真屋)の選び方(4269、ユーザ報告)。
    // 並べる や の後ろには名詞が続く。うなぎや が ウナギや、くすりや が 薬や、さかなや が 魚や、しゃしんやで が 写真やで、
    // くすりやへいく が 薬やへ行く だった(辞書の ○○屋 の読み 172 のうち 60 ほどで語だけの先頭が ○○や)。
    // 同じ区間に 名詞+屋 の語(辞書の語)が立つときだけ、次の 2 つをする。屋 の語が無い名詞(嘘や/雨や の関西の言い方)は変えない。
    // 1. 屋 の語の点を、名詞+や の経路の点+Margin より高くしない。屋 の語は語のコストが高いものが多く(写真屋 13011、情報屋 12398)、
    //    や の側を下げるだけでは別の切り方(写真や出、上保谷)が先頭になった。名詞+や より安くはしないので、頭が別の語の 屋(足屋)が
    //    ほかの語(芦屋)を抜くことは無い。Margin は、後ろに名詞が続く形(魚や肉/薬や食品)で や を先に残す幅
    // 2. 名詞+や の後ろに助詞(で/に/へ/の/が/を/は/も/と/から/まで/より)が続く経路と、読み全体が 名詞+や の経路(語だけを打ったとき)を
    //    Penalty だけ下げる。文の途中の 名詞+や で読みが終わる形は下げない(そなえられたかれたはなや が 枯れた花屋、
    //    くろいいたかべや が 黒飯高部屋 になった。小説の検査)
    static let multiClauseShopWordOverListingYaMargin = 300
    // 文の頭(か、は/って の直後)の いつ+つ で始まる動詞への加点(4269、ユーザ報告)。いつつくったのか が 5つ食ったのか、いつつくる が
    // 5つ来る、いつつく が 5つ句、いつつけた が 5つ桁 だった。数の いつつ(5つ/五つ)は登録語の床(1000〜1500)で、いつ(5897)+動詞(7200)より
    // 4800〜6900 安い。同じ位置に 数の いつつ が立つときだけ当てる。を/が の後ろ(りんごをいつつかった=5つ買った)は数のまま。
    // 文の頭の いつつかった は いつ使った が先、5つ買った が次になる
    static let multiClauseInterrogativeItsuBeforeTsuVerbBonus = 7500
    // 時の名詞の直後の動詞・形容詞への加点(4269、ユーザ報告)。あさのむから が 朝の無から、よるのむから が 夜の無から だった
    // (朝→の 637+の→無 4826 が、記録の無い 朝→飲む の 6995 より安い)。時の名詞は助詞なしで述語にかかる(朝飲む/夜走る/毎日食べる)
    // 晩(ばん)は入れない(ばんくさせ が 晩+腐せ になった。小説の検査)。1 かなの読み(夜=や/よ)にも当てない(あおぞらやあかるくて が 青空+夜+明るくて)
    static let multiClauseTimeNounSurfacesBeforeVerb: Set<String> = [
        "朝", "昼", "夜", "夕方", "今朝", "今夜", "今晩", "毎朝", "毎晩", "毎日", "朝晩", "夜中", "深夜", "早朝", "昼間", "日中",
    ]
    static let multiClauseVerbAfterTimeNounBonus = 2500
    // べき+と の後ろの 1 字の語への減点(4269、ユーザ報告)。かえすべきとち が 返すべきと地、すむべきとち が 住むべきと地 だった
    // (べき→と 1270 が強く、と で始まる名詞 土地 が と+地 に割れる。差は文末の点の 200 ほど)。べき+と の後ろは 思う/考える/判断 で、
    // 1 字の語は来ない
    static let multiClauseSingleKanaWordAfterBekiToPenalty = 2000
    static let multiClauseListingYaWithoutFollowingNounPenalty = 5000
    // 文の途中の 名詞+や で読みが終わる形のうち、前の語から店の話だと分かるもの(4270、ユーザ指定: 文脈を見て判断する)。
    // きんじょのはなや が 近所の花や、しょうてんがいのさかなや が 商店街の魚や、あのさかなや が あの魚や だった。
    // 名詞の前が 場所の名詞+の(近所の/駅前の/商店街の)か あの/この/その/どの のときは、読みの終わりでも 屋 の語の方にする。
    // 庭の花や、海の魚や、枯れた花や は今までどおり(花や魚そのものの話で、後ろに名詞を続ける途中)
    static let multiClauseShopContextPlaceNouns: Set<String> = [
        "近所", "近く", "近場", "近隣", "最寄り", "駅前", "駅", "駅ビル", "駅ナカ", "駅裏", "駅近", "商店街", "隣", "隣り", "となり",
        "向かい", "向こう", "角", "裏", "地元", "町", "街", "村", "町内", "市場", "通り", "表通り", "裏通り", "大通り", "横丁",
        "行きつけ", "馴染み", "なじみ", "老舗",
    ]
    static let multiClauseShopContextDeterminers: Set<String> = ["あの", "この", "その", "どの"]
    // 語尾を伸ばす ー(4270、ユーザ報告)。まったくー が 待ったクー、ありがとー が ありガトー、おつかれー が 乙カレー、たのしみー が
    // 他のシミー、やっぱりー が やっぱリー、おやすみー が おやすミー、おめでとー が お目でトー だった。文末の ー は述語と一部の助詞の
    // 後ろだけ安く(1200)、副詞・挨拶・名詞の後ろでは 1 字 20000 なので、ー を含むカタカナの切れ端(クー/ガトー/カレー/シミー)に負けていた。
    // 読みの終わりの ー の直前で終わる、3 かな以上の辞書の語(漢字・ひらがなの表記)の後ろも同じ値段にする。
    // 同じ始まりで ー まで続くカタカナの辞書の語があるとき(さっかー=サッカー、ほっけー=ホッケー、はっぴー=ハッピー)は当てない。
    // 2 かなの語(かれー=カレー、すきー=スキー)にも当てない
    static let multiClauseTrailingProlongationWordMinimumReadingLength = 3
    // ー を重ねた形(まったくーー/ありがとーー)の 2 つめからの ー
    static let multiClauseTrailingProlongationRepeatCost = 300
    static let multiClauseNaAdjectiveCopulaHomophoneFollowers: Set<String> = [
        "よ", "ね", "よね", "よな", "な", "わ", "なあ", "ねえ", "よー", "ねー", "なー", "わー", "よお", "わあ", "よねー", "よねえ",
        "けど", "けどー", "し", "ぞ", "ぜ"
    ]
    static func isSuruFormKanaSurface(_ surface: String, reading: String) -> Bool {
        surface == reading && (reading.hasPrefix("す") || reading.hasPrefix("し"))
    }
    // 格助詞 に 直後のカ変(来る)到着点ボーナス。一段 着る 派生(着て+しまいました)との
    // 同コスト帯を確実に逆転できる控えめな値(に を伴わない文脈の 着て は不変)。
    static let multiClauseNiKuruArrivalBonus = 1500
    static func isMotionVerbSurface(_ surface: String) -> Bool {
        guard let first = surface.first else { return false }
        return first == "来" || first == "行" || first == "帰" || first == "戻"
    }
    // Nベスト風バリアント: 最良経路の1文節を同区間の次点表層に差し替えて提示する件数と、
    // 採用するコスト差の上限(bigram拮抗の第2候補: しかく→視覚/資格 等を拾う)。
    static let multiClauseVariantLimit = 3
    // 変種の枠(3)で切れても、その区間の seed の表記を全部(seed 順で)枠の外に出す読み。いっしゅうまわった の 壱州回った(seed 6 番め)を
    // 無くさない(3749、ユーザ指定)
    static let multiClauseSeedOrderVariantFullListReadings: Set<String> = ["いっしゅう", "いちょうのき"]
    // 別々の文節を同時に差し替えた組み合わせ変種を、変種枠の外に追記する最大件数(3567)
    static let multiClauseCrossVariantLimit = 2
    static let multiClauseCrossVariantMaxDelta = 150
    // 変種枠を文節位置で散らすときのコスト差の上限(2939、ユーザ報告 こしょうのぜんちょうかも)。
    // コスト差順に詰めるだけだと 1 文節が枠を独占し、{故障の全長, 胡椒の全長(100), 呼称の全長(100),
    // 湖沼の全長(256)} と 全長 ばかりで 故障の前兆(451)が 1 つも出ない。1 巡目で「まだ使っていない
    // 文節」の変種を 1 つ採るが、無条件に散らすと表記変種の枠(数か国対応 の ヶ/箇/カ。後段の設定
    // フィルタで 1 つに畳まれる)を奪って 数カ国大王(2963)級のゴミが入る。実測の分離は明快:
    // 採りたい 故障の前兆=451 / 退けたい 数カ国大王=2963・今だと未だ=2808。その間に上限を置く
    static let multiClauseVariantSpreadMaxDelta = 1200
    // サ変名詞+の+事象名詞(故障の前兆/崩壊の前兆/発症の前兆)の加点(2944、ユーザ提案)。
    // 前兆 が取るのは出来事で、全長 が取るのは物の寸法。の の前が サ変名詞(inflection_classes の
    // suru クラス、15752 語)なら出来事なので 前兆 を優先してよい。道路の全長/吊り橋の全長 は
    // サ変名詞でないので無傷。判定材料は の→全長 5320 と の→前兆 5771 の bigram 差 451 だけで、
    // 前後の語を見ていなかった。加点はその差を超える幅にする。
    // 同じ形(前の語が出来事かで表記が決まる)の語が見つかったら表に足す
    static let multiClauseEventNounAfterSuruNounBonuses: [String: Int] = [
        "前兆": 800
    ]
    // 上の規則を「サ変名詞でないが出来事・状態を表す名詞」へ広げる分(ユーザ指摘 2944:
    // 「炎症になる→炎症の前兆」のように になる 型も 前兆 を取る)。辞書に になる 型の印は無いので
    // 人手の表にする。suru クラスに載っている語(噴火/貧血/発熱/下痢/便秘/老化/停滞/破綻/倒産/中毒/
    // 渋滞/停電/病気 等)は上の判定で拾えるのでここには入れない。足りなければ追加する
    static let multiClauseEventNounsForPrecursor: Set<String> = [
        "炎症", "津波", "地震", "台風", "洪水", "恐慌", "大雨", "豪雨", "猛暑", "寒波",
        "火事", "不況", "赤字", "高熱", "過労", "異変", "異常", "危機", "過敏"
    ]
    static let multiClauseVariantMaxDelta = 4000
    // 最良の全かなを捨てて列が空になったときだけ、変種の上限をこの倍まで緩める(ぼくたちはした。4126)
    static let multiClauseEmptyResultFallbackDeltaFactor = 2
    // 文末の終助詞クラスタ読み。文末セグメントがこれらの読みなのに表層が漢字・カタカナ
    // (かな→仮名/哉、かも→鴨、かー→カー 等)になるのは不自然なので、EOS 遷移で強めに
    // 減点してかな表記を優先する。伸ばし形(かー等)は長音がローンワード指標でもあるため
    // カタカナ素通り減点を受けず、この減点が唯一の防御になる。
    // し は接続助詞の文末用法(〜だろうし/〜だし)。市→EOS(1619)が し→EOS(4254)より
    // 安く出口で逆転するため(わかるだろう市)、ここで漢字表層に減点する。
    // な は終助詞の文末用法(〜だな/〜といいな)。奴/名/菜 等の文末漢字化に減点する。
    // けど/けどー は接続助詞の文末用法(〜ですけど)。けどー は uni/bigram とも未収録で、
    // 全かな best(ですけどー)がエコー抑制に捨てられ デスけどー 等の変種が繰り上がるため、
    // 終助詞クラスタと同じ「文末かなは正規の変換」扱いにする。
    // なあ/ねえ/よお/わあ は長音符でなく母音字で伸ばした終助詞(してるなあ)。ー形と同じ扱い
    // にしないと全かな best が捨てられ、名前収穫の変種(菜亜 wc10000)が繰り上がる。
    // だけ は副助詞(かなが正書)。非かな変種(抱け/竹/丈/岳)は文中でも不要で、
    // これだけ 等の全かな best のエコー例外にも効かせる。
    /// 五段わ行の 2 字の動詞の否定 〜わねえ(言わねえ/食わねえ/吸わねえ/縫わねえ)を、入力の途中に立ててよいか(4224)。
    /// 終止形+わねえ(寒いわねえ/行くわねえ/話すわねえ/死ぬわねえ)と同じ読みになるので、頭の字が い/く/す/ぬ のときは、助詞(は/も/を/と/が/に)の
    /// 直後だけに限る(何も言わねえ/飯は食わねえ)。重い/長い のように助詞と同じ字で終わる語幹と、文の頭の 吐く/履く は終止形として扱う
    static func allowsNegativeWaNee(before: ArraySlice<Character>, head: Character) -> Bool {
        guard "いくすぬ".contains(head) else { return true }
        guard before.count >= 2, let last = before.last, "はもをとがに".contains(last) else { return false }
        let previous = before[before.endIndex - 2]
        switch (last, head) {
        case ("も", "い"): return previous != "お"  // 重い
        case ("が", "い"): return previous != "な"  // 長い
        case ("は", "く"): return !"をに".contains(previous)  // 靴を履く/息を吐く
        case ("と", "く"), ("に", "く"): return false  // 解く/説く、憎い は い が頭
        default: return true
        }
    }

    static let multiClauseFinalParticleReadings: Set<String> = ["わねえ", "かな", "かなあ", "かも", "よね", "かしら", "よな", "かー", "ねー", "なー", "よー", "わー", "のー", "かなー", "よねー", "よねえ", "のよね", "のよねー", "し", "な", "ね", "よ", "や", "けど", "けどー", "なあ", "ねえ", "よお", "わあ", "だけ",
        // 接続助詞の言いさし終止(〜だから。/〜なので。=チャットで頻出)。EOS未観測の から が
        // 空(から=Wikipediaで文末頻出)に負ける じゃない空 対策
        "から", "ので",
        // のね(するのね: 全かなエコー免除が無く 擦るのね が繰り上がっていた)と
        // だろー/だろ(すごいだろー: 追加語彙 ろー(raw/ロー)が だ の後に食い込んでいた)
        // を終助詞クラスタとして扱う(ユーザー報告 2618)
        "のね", "だろー", "だろ", "ろー",
        // でしょー(だめでしょー): 末尾の長音でカタカナ語とみなされ でショー が支配していた(ユーザ報告 2851)
        "でしょー",
        // でしょうし/だろうし(わかるでしょうし が わかる+で+焼死 だった。4138、ユーザ報告)
        "でしょうし", "だろうし",
        // ってば(強調の言い切り。いくってば が 行くって場、あるってば が あるって場、なるってば が なるって場 だった。
        // んだってば は説明の言い切りの表にある。4243 の確認で見つけた)
        "ってば",
        // しね(し+ね。あるしね が あるシネ、するしね が するシネ、なるしね が なるシネ だった。4244 の確認で見つけた)
        "しね",
        // のか/のかな(疑問の説明終止: こうなるのか)。EOS 未観測で素通りとなり、
        // 人名収穫の 乃佳/乃歌/乃花 が文末で勝っていた(ユーザ報告 2666)
        "のか", "のかな",
        // 想起の っけ(でしたっけ/だったっけ)。無いと でした+っけ の全かな最良がエコー抑制され
        // 変換候補が「候補なし」になっていた(だったっけ は全ノード辞書語で免除されていた。2758)
        "っけ"]

    // 文末の そう(推量・指示: ほとんどそう/たぶんそう)はかなが正書。層/僧/草(全漢字)が
    // EOS で勝つのを防ぐ。multiClauseFinalParticleReadings に入れると最長一致ボーナスや
    // 変種の漢字ブロックまで付いてきて に沿う(動詞)が変種からも消えるため、EOS の
    // 全漢字表層減点だけを per-reading で適用する(沿う/添う は う 含みで対象外)。
    // 伝聞の そう+ね も同じ(なったそうね が なった+爽寧/総根(人名)だった。ユーザ報告 3695)
    static let multiClauseSentenceFinalAllKanjiPenaltyReadings: Set<String> = ["そう", "そうね"]
    // 上の そう に続くかなコピュラ/否定/推量(そうでもない/そうだ/そうじゃない/そうかも)。
    // 文中でも かな そう を全漢字表層(相/層/総)より優先する根拠(適用箇所のコメント参照)
    static let multiClauseSouCopulaFollowerReadings: Set<String> = [
        "で", "でも", "でもない", "でもなかった", "でもなく", "だ", "です", "でした", "じゃ", "じゃない",
        "じゃなかった", "では", "ではない", "ではなかった", "でしょ", "でしょう", "だろ", "だろう",
        "かも", "かな", "なの", "なん", "なんだ", "だね", "だよ", "ですね", "ですよ"
    ]

    // 敬称の読み。数字の直後以外(=名詞/人名の後)では さん→山/三/桟 等の漢字化は
    // 接尾語にならない(名前+さん=かな敬称 が正書)ので、漢字表層に減点する。
    // 数字の後(十三/二十三 等)は正当な 三 なので免除する。
    static let multiClauseHonorificSuffixReadings: Set<String> = ["さん", "さま"]
    // 人名の直後の さま は 様 が正書(松尾様)。敬称の漢字化減点(山/三/桟/讃 対策)から外し、
    // かな さま より前に出す(ユーザー指定 3187)。人名でない語の直後(愛知県さま 等)は従来どおり
    // 文末の さま(松尾さま)でも 様 が先に来るように、EOS 遷移の差(さま→EOS の方が安い)も跨ぐ
    // 値にする(3187 の 900 では まつおさま 単独で かなが勝っていた。ユーザー指定 3188)
    static let multiClauseHonorificSamaAfterPersonNameBonus = 2200
    // 皇族の名前の後ろの さま は かな が慣例(佳子さま、悠仁さま)。上の 様 の加点から外す(ユーザ指定 3839)。
    // 読みも見る: 佳子 は よしこ とも読み、その場合は普通の人名(佳子様)。キーは 読み+タブ+表記
    static let multiClauseKanaSamaGivenNameKeys: Set<String> = ["かこ\t佳子", "ひさひと\t悠仁", "あきこ\t彬子"]
    static let multiClauseHonorificKanjiPenalty = 3000
    // 地域接尾+産(産地表記)を かな敬称さん より優先するボーナス(2410)
    static let multiClauseRegionalProduceBonus = 3000
    // 国名(国旗の表層が立つ区間)+さん→産 の上乗せ(3537)。スペイン→さん 3551 vs 産 の backoff 7472 を逆転させる
    static let multiClauseCountryProduceExtraBonus = 1500
    // 国名+の+ジン(酒)の加点(3723)。の→陣 4838 と の→ジン 6360 の差 1522 に unigram 差を足して越える幅
    static let multiClauseCountryNoGinBonus = 3000
    // 形容詞語幹+さ の派生名詞直後の格助詞への加点(3537)。辛さ→が 2533 - 差→が 627 の差 1906 を越えつつ控えめに
    static let multiClauseSaNominalBeforeCaseParticleBonus = 1200
    // 漢字が seed 先頭の読みのカタカナ兄弟(コメ/ネコ)の定額減点(3537)。コメ→買ってた の bigram 差 2100 を 米 の 1453 差と合わせて逆転
    static let multiClauseKatakanaSeedSiblingDemotion = 1500
    // た形/たて の区間を割った代替経路の許容差(3537)。結んだ+けど 14600 vs 蒸す+んだけど 20172、濡れたて+で 10886 vs 濡れた+手で 15900
    static let multiClauseTaFormSplitAlternativeMaxDelta = 6500
    // かなの 1 語を 名詞+助詞 に割った形も 2 番めに出す読み(さらに→皿に。使う所のコメント参照。3840)
    static let multiClauseKanaWordNounParticleSplitReadings: Set<String> = ["さらに"]

    // 産 が産地表記になる文脈。地域接尾(愛知県産)に加えて、カタカナの地名
    // (ギリシャ産/アメリカ産/ザクセン産)も対象にする(2878、抜き取り検査 23 件)。
    // カタカナの人名(マリアさん)は person_names の 姓/名 で除く — 国名・地名は
    // Sudachi では 一般 か未収録なので切り分けられる
    static func isRegionalProduceContext(prevSurface: String, prevPersonNameKind: String?) -> Bool {
        if let prevLast = prevSurface.last,
            KanaKanjiConverter.regionalSuffixCharactersBeforeSan.contains(prevLast) {
            return true
        }
        return prevSurface.count >= 2 && isKatakanaString(prevSurface)
            && prevPersonNameKind != "姓" && prevPersonNameKind != "名"
    }
    // 述語直後の かち→価値 ボーナス(定義箇所のコメント参照)。床差396+マージン
    static let multiClausePredicateKachiValueBonus = 1500
    // 連体の の 直後の いち→位置 ボーナス(地図上の位置 等。ユーザー指定で seed も位置先頭)。
    // 数詞 一(wc3961)+の→一(2779) に wc差2162+bigram差660=2822 で負けるため、差を跨ぐ値。
    // 一から/一について 等、の以外の文脈の 一 は変えない(2525)
    static let multiClauseNoIchiPositionBonus = 3300
    // 係助詞「は」直後の「ある」はかなが正書(ではある/にはある/とはある 等の概言・提題)。
    // 有る/在る/或る への漢字化は不自然なので減点し、N-best 変種(maxDelta4000)から落とす
    // (うまそうでは有る 対策)。ある はかな正書動詞(seed ある=[ある,有る,在る] のかな先頭)。
    static let multiClauseAruKanjiAfterWaPenalty = 4200
    // 係助詞 は/も 直後の ない の漢字化(無い)。ある と違い変種として残す(そんなものはない→
    // {そんなものはない, そんな物はない, そんなものは無い} の3位。ユーザ指定 2659)ため、
    // N-best 上限(4000)を超えない幅で 物 差し替え変種の後ろへ送る。実測(MULTI_TRACE):
    // 物 差し替え delta=3351、無い 差し替え delta=1520(bigram)+unigram差 ≒ 1520 に本値を
    // 加えて 3520 → 物 の後ろ・上限内
    static let multiClauseNaiKanjiAfterWaPenalty = 2000
    // seed 掲載表層同士の変種順を seed の並びで決めるときの1段の delta(2665)。
    // 同スパンの seed 外変種や他スパンの変種より確実に前に出る小さな値
    static let multiClauseSeedOrderVariantStep = 100
    // 2682: 選ばれた表層がかな識別のときも seed 順で変種を並べる読み(opt-in)。
    // いまだ: {いまだ, 今だ, 未だ} の順に出す(かな副詞クランプで いまだ が最良、
    // 今だ は LM 未収録で変種上限を超えていた)
    // さすが: かな副詞クランプ(4000)で 流石(7272)が変種上限を超えて消えるため、
    // seed {さすが, 流石} の順で 流石Apple を2番目に残す(ユーザ指定 2666)
    // たいして: 同じ構図(かな副詞クランプで最良、seed {たいして, 大して, 対して} の順に変種を出す。2771)
    // おしい: seed は 惜しい→おしい→押井。かな おしい も seed 順に従わせて 押井 より前に出す(3182)
    // みずみずしさ/みずみずしい(3254): かな先頭の seed。変種 瑞々しさが減り を seed 順(100)で並べ、
    // 縁(へり の seed 2 番目、strict で 100)と同点にして文節位置の早い方を先に出す(ユーザ指定)
    // かかる(3633、ユーザ報告: いくらぐらいかかるんですか が 係るんですか 先頭): 最良経路は かな かかる で、漢字の変種は
    // LM unigram(係る 6467 < 掛かる 6803。法律文の 〜に係る)の順になっていた。seed {掛かる, 罹る, 係る, かかる} の順に
    // さとう(3744): 単文節の seed 順(佐藤→砂糖→サトウ→左党)を変種にも使う。サトウ は文中のカタカナ化の減点で差分が上限を越え、
    // さとうなんか が 佐藤なんか→砂糖なんか→左党なんか→左藤なんか と 左藤 が繰り上がっていた(ユーザ報告)。seed に無い かな/左藤 は seed の後ろ
    static let multiClauseSeedOrderVariantKanaLeadReadings: Set<String> = ["まぐろ", "ほっけ", "かかる", "さとう", "いない", "いまだ", "さすが", "たいして", "いそう", "とか", "えー", "うーむ", "あとあと", "たとえて", "であっても", "すみません", "おしい", "みずみずしさ", "みずみずしい", "おすすめ", "かけないで", "こつ", "なくし", "にんにく", "やめとけ", "にんじん", "やめる", "こなす", "こなした", "こなして", "こなし", "できて", "できた", "できる", "いる", "うなぎ"]  // いる(3994、ユーザ指定: いるのは の 2 番め以降も seed の 居る→要る→煎る→炒る の順に。かな先頭にしたら 射る が 要る より前に出た)、こなす(3661)、やめとけ/にんじん(3638。にんじん は 任じん を 人参 の後ろに)、やめる(3639)
    // できて/できた/できる(3710): かな(1500 にクランプ)と 出来て(派生の定額)の差 5700 が変種の上限 4000 を越え、もうできてるから に
    // 漢字の形が 1 つも無かった(ユーザ指定: もうできてるから を先頭、もう出来てるから を 2 番めに)。seed {できて, 出来て} の順で出す
    // seed 順を変種の差分にそのまま使う(min でなく置換)読みの opt-in(2804)。派生同士は OOV 定額で同点になり、
    // min 方式では seed 2 番目のかな(たとえて)を同点 0 の 喩えて より前に出せない
    // おしい も seed 順(惜しい→おしい→押井)をそのまま変種順に使う。かな おしい を
    // 人名 押井 より前に出すため(ユーザー指定 3182)
    // おすすめ(3263): 連文節でも seed 順(お薦め/お勧め/おすすめ/オススメ)にする(ユーザ指定)
    // こつ(3476): seed 順(コツ→こつ→骨)で、ちょっとしたこつ の 2 番目を かな にする(ユーザ指定)
    // とった(3723): seed で漢字の後ろ(獲った の次)に置いたかな とった を、変種でも 撮った 等より前に出さない(ユーザ報告 普通にとっただけ)
    // いっしゅう(3748): seed 順(1周/一周/1週/一週/一蹴)で、いっしゅうまわった の 2 番めに 一蹴 を出さない(ユーザ指定)
    // しめ(2026-11-30): seed 順(締め→〆→〆め→絞め→染め…)で、しめのらーめん の 2 番めに 〆のラーメン を出す。活用で作る 染め/沁め/浸め は
    // 差分 15 で seed 順の 100 刻みより前に入り、〆のラーメン が変種の枠から漏れていた
    static let multiClauseSeedOrderVariantStrictReadings: Set<String> = ["まぐろ", "ほっけ", "いっしゅう", "いちょうのき", "いない", "たとえて", "おしい", "みずみずしさ", "みずみずしい", "へり", "おすすめ", "かけないで", "こつ", "とった", "しめ", "うなぎ"]
    // うなぎ(4268): seed 順(うなぎ、鰻、ウナギ)で、うなぎのかばやき/うなぎはたかい の 2 番めを 鰻 にする(ウナギ→の 638 の記録で ウナギ が前だった。ユーザ指定)
    // seed 先頭語のコスト救済(2677)を「LM 収録済みでも」適用する読みの opt-in。
    // せいかい: Sudachi は 正解6465<政界7140 なのに Wikipedia LM は 政界6236<正解6479 で
    // 政界では が先頭だった。無条件適用は7件退行(位置から遣り直す/占いしか/東京中 等)
    // よういち: 連文節では LM(洋一6022<陽一6135)で 日下部洋一 が先頭になるが、ユーザ指定は
    // 陽一 先頭(2688)。seed 順をノードコストにも反映する
    // かじ: LM は 梶6391<火事6491<舵6617<鍛冶6676<家事6658 で、連文節が 舵が起きた/舵を手伝う
    // を先頭にしていた。seed 順(家事→火事→鍛冶)をノードコストへ(2689)
    // すうかこく/すうかしょ(2801/2814)はここに居たが、か の表記は設定(KaCounterVariantPreference)の後段置換に移して撤去(2816)
    // きゅうりょう(2812): LM は 丘陵 5950<給料 6381。seed 順(給料 先頭)をノードコストへ
    // はんせい(2820): 連文節 はんせいの は 半生の が先頭(半生→の の bigram)。seed 順(反省 先頭)をノードコストへ
    // だったん(2835): 連文節の だったんそば は LM(脱炭 7166<韃靼 7489)で 脱炭そば が先。seed 順(韃靼 先頭)をノードコストへ
    // せんとう(2859、抜き取り検査): LM は 戦闘 5016 < 先頭 5473(Wikipedia の合戦記述の偏り)で
    // 「先頭の候補が選択され」が「戦闘の候補が洗濯され」になっていた。Sudachi の word_cost も
    // 銭湯7396/戦闘6515/先頭6776 で 先頭 は 3 番手。日常の文章では 先頭 の方が出るので seed 順をノードコストへ
    // きょく(3262): LM は 局 4384 < 曲 4543、局→で 1560 < 曲→で 1580 で、きょくでためす が 局で試す だった(ユーザ報告)
    // やめとけ(3638): 派生同士(やめとけ/止めとけ/辞めとけ)は定額で同点になり列挙順で 止めとけ が先頭。seed 順(かな先頭)をノードコストへ
    static let multiClauseSeedFirstLMOverrideReadings: Set<String> = ["けいいち", "せいかい", "よういち", "かじ", "たんにん", "しんせん", "きゅうりょう", "じゅうそう", "はんせい", "だったん", "せんとう", "とうぶん", "きょく", "おすすめ", "かけないで", "なんだか", "やめとけ", "やめる", "てんめい", "ばんこく"]  // ばんこく(4239): バンコク を 万国 より先に(seed のコメント参照)。てんめい(3898): LM は 天明 6373 < 店名 7620(Wikipedia の年号)で、みせのてんめいも が 店の天明も だった。やめる(辞書形。かいしゃをやめる が 会社を止める だった。3639)
    // 接頭辞「お」(かな)直後の そい(添い/沿い 等)は おそい(遅い)の誤分割(お+そい)であることが
    // ほとんど。N-best 変種(お添いよね/お沿いよね)から落とすため減点する。寄り添い等の複合
    // (prev≠お)や お茶/お金(reading≠そい)は無傷。
    static let multiClauseHonorificOsoiSplitPenalty = 8000
    // かな正書として優先したい読み(副詞 いまだに、口語終止 したんだが 等)。連文節でも漢字
    // (未だに/紫檀…)や分割・レア動詞(湑む)に負けないよう、かな識別ノードを安価(< 辞書未知コスト)
    // にクランプして最上位に来られるようにする。
    // 口語のかな正書語(副詞 いまだに、口語終止 したんだが、俗語 やばい、口語断定 じゃん)。
    // カタカナ形が Wikipedia LM で安い(ヤバイ7649/ジャン5025)ため放置すると ヤバイジャン に
    // なる。かな識別を安価にして やばいじゃん を最上位にする(かなが現代口語の正書)。
    static let multiClauseKanaAdverbReadings: Set<String> = [
        "いまだに", "したんだが", "やばい", "じゃん",
        // どんだけ(どれだけ の口語、misc でかな正書): どんだけかかる の かな が表示層で 掛かる の後ろへ回されないよう、
        // かな正書の副詞で始まる句の根拠に入れる(どれだけかかる は指示語+だけ の剥がしで立つ。ユーザ報告 3731)
        "どんだけ",
        // いまだ/まだ(副詞、かな正書): 辞書 rank0 が 未だ(いまだ/まだ 両読み)で、
        // いまだとまだ→{いまだと未だ, 未だとまだ} になっていた(ユーザ指定 2676)
        "いまだ", "まだ",
        // かなり(副詞、かな正書): 辞書 rank0 が 可(可なり の縮約)で、できたらかなり→できたら可 になっていた(ユーザ指定 2736)
        "かなり",
        // やつ(かな正書の代名詞的名詞): 単文節は かな先頭(keepKana)なのに連文節は
        // 奴(LM 5963 < やつ 6578)が勝ち、やつですね→奴ですね と入れ替わっていた(2679)
        "やつ",
        // ときどき(かな正書の副詞、seed 済み): 連文節では 時々通ります と漢字化して
        // 単文節(かな先頭)と食い違っていた(ユーザ報告 2647)
        "ときどき",
        // ちゃんと(かな正書の副詞): チャン(人名)+と / 喜屋武(ちゃん)+と が読み長に
        // よって僅差で先頭を取り、順位が長さごとに揺れていた(ユーザ報告 2650)
        "ちゃんと",
        // せめて(副詞、かな正書): 攻めて/責めて(活用派生)に負けて せめてこれぐらい→
        // 攻めてこれぐらい になっていた(2513)
        "せめて",
        // なぜ(疑問副詞、かな正書): 何故 に負けて 暗いのはなぜだろう が 何故 表記になっていた
        "なぜ",
        // 並列の接続詞(かな正書。公用文の表記ルールでも かな が原則):
        // または/又は は両方 LM 未収録で辞書順(又は 上位)に従い、そーすまたは→ソース又は に
        // なっていた。および は LM 収録(および3978 < 及び4413)で元からかな先頭だったので
        // 同じ扱いに揃える。もしくは/ならびに も同様(ユーザ指定 2026-08-27)
        "または", "もしくは", "および", "ならびに", "あるいは",
        // さすが(副詞、かな正書。seed もかな先頭): 連文節では 指す(LM 4724)+が が
        // さすが(6586)を跨ぎ、さすがあっぷる→指すがApple になっていた(ユーザ報告 2666)
        "さすが",
        // たとえば(接続詞・副詞、かな正書。seed もかな先頭。ユーザ指定 2688)
        "たとえば",
        // たいして(副詞、かな正書。seed もかな先頭): 対し+て(に対して の統計 4511+219)が
        // かな たいして(7772)を跨ぎ たいしてうまくない→対してうまくない だった(ユーザ指定 2771)
        "たいして",
        // たまに(副詞、かな正書): たまには が 玉+には に負けていた(2540)
        "たまに",
        // めったに(副詞、かな正書。seed もかな先頭): 連文節では LM の 滅多に が勝ち、めったにつかわない が 滅多に使わない だった
        // (単文節は めったに が先頭。ユーザ報告 4003)
        "めったに",
        // 会話の副詞(かな正書)。文の中では地名・まれな語・カタカナの語に取られていた(だいぶちがう が 大夫違う、ついこないだ が 追呼凪いだ、
        // ぎくしゃくせずに が 疑懼釈せずに、がらっとかわる が がラット変わる。そのまま はここに入れない(値段が 4000 に揃うと
        // したりせずにそのまま が した利せずにそのまま になった。そのままじっとしていた の Sonoma は組の減点で下げる)。
        // 小説のひらがなだけの断片の検査 4111)。カタカナの語と同じ読みの擬態語(ほっと/ぐっと/ふらっと)は別の表
        // (multiClauseOnomatopoeicTtoAdverbReadings)で、後ろに続く語を見て分ける
        "がらっと", "だいぶ", "こないだ", "ぎくしゃく", "くるりと", "とんでもない", "うるせえ",
        // 小説の全文の検査の残り(4112)。あんなちいさいの が アンナ小さいの、あんまりね が 案マリネ、なぜだかまるく が なぜ高マルク、
        // くすくすとわらう が cous cousと笑う、いかついかおでにこにこしていた が イカつい顔で2個に越していた だった
        "あんな", "あんまり", "なぜだか", "くすくす", "にこにこ",
        // かな の副詞が固有名・まれな語になっていた(4113、ユーザ指定)。みんなは が みん那覇、とっくに が 特区に、がらんとしている が 伽藍としている、
        // しんとして が 親睹して、さんさんとふりそそぐ が 三山と降り注ぐ、すべすべしていた が 須部すべしていた、しばらく が 司馬らく、
        // そうこうするうちに が 走行するうちに
        "みんな", "とっくに", "がらんと", "しんと", "さんさんと", "すべすべ", "しばらく", "そうこうするうちに", "あやしげ",
        // ひとり/ふたり は かな が先(4120、ユーザ指定。文の中の ひとりで/ふたりが も)
        "ひとり", "ふたり",
        // いっしょ も かな が先(4213、ユーザ指定。文の中の いっしょに も)
        "いっしょ",
        // すげー/すげえ(俗語、seed も かな 先頭): ぐーぐるすげー が Googleスゲー だった(スゲー と同点。4117、ユーザ報告)
        "すげー", "すげえ",
        // やめな(連用形+な の軽い命令、やめなよ を打つ途中): くるまやめな が 車已めな/車八女な だった(4116、ユーザ報告)。
        // 連用形+な の活用の形は 粋な/好きな/皆 を跨ぐので作っていない。よく使う この語だけ かな で立てる
        "やめな",
        // 擬態語は語だけなら かな が先頭(辞書の並びか 4210 の seed)なのに、文の中では LM のカタカナが勝っていた(にっこりわらう が ニッコリ笑う、
        // ぴたりとついた が ピタリと付いた、ねんまつぎりぎりに が 年末ギリギリに、ばっちりみえる が バッチリ見える、ひらひらした が ヒラヒラした、
        // くちをぱくぱくさせる が 口をパクパクさせる、けらけらとわらった が ケラケラと笑った)。
        // 語だけのときと並びをそろえる(小説の検査の残り 4217)。いらいら/えくぼ は seed も かな 先頭にした。
        // ぽんと は ポン+と に割れてこの表が効かないので入れていない
        "にっこり", "ぴたり", "ぎりぎり", "ばっちり", "ひらひら", "ぱくぱく", "けらけら", "ちゃんばら", "いらいら", "えくぼ"
    ]
    // 擬態語の 〜っと のうち、同じ読みのカタカナの語が辞書にあるもの(ほっと/ホット、ぐっと/グット、ぱっと/パット、ふらっと/フラット)。
    // 文の中ではカタカナの語が取っていた(ほっとしたら が ホットしたら、ぐっとくる が グット来る、ふっとおもいだす が フット思い出す、
    // ふらっとたちよる が フラット立ち寄る、わっとなく が ワット無く。小説のひらがなだけの断片の検査 4111、ユーザ指摘: 一般的に防ぐ)。
    // 出どころ: SudachiDict で品詞が 副詞 の かな Xっ/Xっと(ぐっ+と のように と を切り離して載る語が多く、そのままでは
    // ぐっと のかなのノードが立たない)のうち、カタカナ Xット が辞書にある読み(67)。そこから次を外した
    //   - カタカナの語のほうがずっとよく使われるもの(ポケット/メリット/ペット/スポット/スコット/ビット/ノット/ニット/バット/ポット/カット。
    //     書き言葉の語彙表で名詞が副詞の 2.5 倍以上)と、商品名・音楽用語など(キュキュット/ガボット)
    //   - かなが既に安く、今の値段で正しく出ているよく使う副詞(きっと/ずっと/ちょっと/もっと/やっと)
    //   - 別の切り方とぶつかるもの(だっと=だ+っと、ぶっと=ぶっ飛ばす、ちっと)
    //   - レースの用語とぶつかるもの(ぴっと: ピットイン)
    // 決め方は後ろに続く語: 助詞なしで内容語(活用の語、漢字の語、かなの する の形)に続けば副詞として読み、かな を値引きして
    // カタカナ を減点する(ふらっと立ち寄る/わっと泣く/ほっとしたら)。格助詞・の・な・断定・カタカナの語が続く形と文の終わりは
    // 何も変えない(ホットな話題/パットを打つ/ワットの/ピットイン は今までどおり)。カタカナ+語 の組が LM にある形(ホット+100)、
    // 数の直後(百ワット使う)、接尾の漢字 1 字(ワット数/フラット化)も変えない
    static let multiClauseOnomatopoeicTtoAdverbReadings: Set<String> = [
        "ぐっと", "さっと", "ざっと", "しゃっと", "しゅっと", "しれっと", "どっと", "はっと", "ぱっと", "ふっと", "ぷっと", "ほっと", "むっと", "わっと",
        "かさっと", "からっと", "くらっと", "くりっと", "ぐらっと", "ぐりっと", "ごそっと", "すかっと", "すぱっと", "すらっと", "ずばっと", "とろっと",
        "ふいっと", "ふらっと", "ぶらっと", "ぷらっと", "ぼろっと", "ぴちっと",
        // 助詞・短い語+別の語 に割れていた擬態語(にこっとわらう が にコット笑う、どきっとする が 度きっとする、がばっとおきる が がバット起きる、
        // しゃきっとする が 社きっとする。辞書の副詞 Xっ の 527 読みに 笑う/する/した/見る を付けて変換し、割れた約 90 読みからよく使うものを
        // 選んだ。4112)。が+嫉妬(がしっと)、に+カット(にかっと)、が+チャット(がちゃっと)、の+ペット(のぺっと)のように、
        // 助詞+語+する がふつうの文になる読みは入れない
        "がくっと", "がたっと", "がちっと", "がつっと", "がばっと", "がぶっと", "がりっと", "きょろっと", "ぎょろっと", "ぐきっと", "ごきっと",
        "しゃきっと", "しゅわっと", "じゅわっと", "ちょびっと", "ちょろっと", "でれっと", "どきっと", "にこっと", "にたっと", "ひやっと",
        "びびっと", "ぼきっと", "ぼやっと", "ぽきっと", "もこっと", "もちっと", "ほわっと", "ばしゃっと", "ずずっと"
    ]
    // 気ままに動く様子の擬態語と、後ろにあれば副詞と読む手がかりの語(旅/旅行/どこか/出かける/立ち寄る/散歩/歩く/行く/出る/寄る/
    // 入る/帰る/現れる/訪ねる/訪れる/やって来る/飲みに/遊びに/消える/いなくなる)。ユーザ指定 4111: 旅 といえば ふらっと
    static let multiClauseWanderingTtoAdverbReadings: Set<String> = ["ふらっと", "ぶらっと", "ぷらっと"]
    static let multiClauseWanderingCueReadings: [String] = [
        "たび", "りょこう", "どこか", "でかけ", "たちよ", "さんぽ", "あるい", "あるく", "あるき", "いって", "いった", "いく", "いき", "でる", "でて", "でた",
        "よる", "よって", "よった", "はいる", "はいっ", "かえる", "かえっ", "あらわれ", "たずね", "おとずれ", "やってく", "やってき", "のみに", "あそびに",
        "きえ", "いなくな"
    ]
    // 擬態語の直後に来たら名詞(カタカナの語)として読む語: 格助詞・の・な・断定
    static let multiClauseOnomatopoeicTtoNounFollowerSurfaces: Set<String> = [
        "に", "を", "が", "へ", "で", "は", "も", "の", "な", "や", "から", "まで", "より", "だ", "です", "だった", "でした"
    ]
    // かな の値引き(述語の前だけ。辞書外の値段 8700 を かなの述語の底の近くまで下げる)と カタカナ の減点(内容語の前。
    // 追加語彙の フラット(1500)が かな(8700)を下回らない幅)
    static let multiClauseOnomatopoeicTtoAdverbBeforePredicateBonus = 5000
    // かな の素の値段。辞書に かな が無い語(ぐっと/ふらっと)は辞書外の値段(8700)になり、カタカナを減点しても まれな漢字の語
    // (ふっといきをはく の 布土、はっと の 法度 7185)に負けた。カタカナの語の素の値段(ホット 6600〜カラット 7078)よりは高くして、
    // 助詞の前や文の終わりでは今までどおりカタカナが先に出るようにする
    static let multiClauseOnomatopoeicTtoAdverbBaseCost = 7100
    static let multiClauseOnomatopoeicTtoKatakanaBeforeContentWordPenalty = 7500
    // カタカナの名詞に付く接尾の漢字 1 字(ワット数/フラット化/ドット絵)。この前では副詞として読まない
    static let multiClauseSuffixLikeSingleKanji: Set<String> = [
        "数", "化", "系", "式", "型", "用", "製", "級", "版", "台", "性", "的", "感", "風", "絵", "状", "時", "秒", "分", "個", "本", "面", "側", "部", "点"
    ]
    // 擬態語+する が読みの全体のとき(はっとする/ぱっとしない/とろっとした)に かな を先頭にする する の形
    static let multiClauseOnomatopoeicSuruTails: Set<String> = [
        "する", "した", "して", "しない", "します", "しました", "したら", "している", "してる", "していた", "してた", "すれば", "せず", "しなかった",
        "しません", "するね", "するよ", "したね", "したよ", "しそう", "しちゃった", "しちゃう", "するの", "したの", "しないね", "しないよ", "しないで"
    ]
    // 読みの全体が 擬態語の 〜っと+する の形か
    static func isOnomatopoeicTtoSuruReading(_ reading: String) -> Bool {
        for headLength in 3...5 where reading.count > headLength {
            let head = String(reading.prefix(headLength))
            if head.hasSuffix("っと"), multiClauseOnomatopoeicTtoAdverbReadings.contains(head),
                multiClauseOnomatopoeicSuruTails.contains(String(reading.dropFirst(headLength))) {
                return true
            }
        }
        return false
    }
    // かなの する の形(し/した/して/しない/します/したら/している/すれば/せず)。しか/しも/しかし は助詞・接続詞なので入れない
    static func isKanaSuruForm(_ reading: String) -> Bool {
        if reading == "し" || reading.hasPrefix("する") || reading.hasPrefix("すれ") || reading.hasPrefix("した") || reading.hasPrefix("して")
            || reading.hasPrefix("せず") {
            return true
        }
        guard reading.count >= 3 else { return false }
        return reading.hasPrefix("しな") || reading.hasPrefix("しま") || reading.hasPrefix("しよ") || reading.hasPrefix("しち")
            || reading.hasPrefix("しそ")
    }
    static let multiClauseNumeralTailCharacters: Set<Character> = Set("0123456789一二三四五六七八九十百千万億数何")
    // 文節先頭(直前=BOS)でのみ かな を優先する存在動詞の過去(あった=ある過去、いた=いる過去)。
    // あったんで→かな先頭にしつつ、気が/目が/サイズが+あった(prev≠BOS)は漢字 合った を守る。
    // いない/いなかった(存在の否定)も同じ(いないのかな が 以内のかな だった。3752、ユーザ報告)
    // いる(3994、ユーザ指定): 文頭の いるのは/いるので/いるから が 居る… だった(文頭の LM は 居る 7023 < いる 7643)。
    // 文の中に効かせると 学校にはいる(入る)/的をいる(射る) を崩すので文頭だけ
    static let multiClauseClauseInitialKanaExistentialPasts: Set<String> = ["あった", "いた", "いない", "いなかった"]
    // 動詞で決まる名詞の表 - (後ろの動詞で前の名詞の字を決める。彩度上げる/虫が鳴く/自信ない。助詞なしにも効く)
    // 直後に特定動詞が続く連語でだけ特定表層を優先する(同音語の文脈限定是正)。
    // ひび: 直後(助詞任意)が はいる 活用のとき ひび(罅)を 日々 より優先(ひびが入る)。
    // さいど: 直後が あげる/さげる 系のとき 彩度 を サイド/再度 より優先(彩度上げる。写真編集)。
    // むし: 直後が なく 活用のとき 虫 を 無視 より優先(は→無視 bigram 4383 < は→虫 5607 の
    //       Wikipediaバイアスで こっちは無視がないてる になる)。あわせて動詞表層は 鳴 系を優先
    //       (が→ない bigram 2654 のかなエコーが 鳴いてる 5000 に勝つため。虫が鳴く の連語限定)。
    // み: 直後(助詞任意)が いく 活用のとき 見 を 身 より優先(見に行きたい)。身→に bigram 541 ≪
    //     見→に 2304 のコーパス分割バイアス+見(み)の短spanレア読み床上げで 身に が独占するため。
    //     動詞表層は 行 系を優先(生きたい/活きたい でなく 行きたい)。
    // じしん: 直後(助詞任意)が ない 活用のとき 自信 を優先(自信ない/自信なさそう)。bigram 皆無で
    //     unigram 順(自身4428<地震4803<自信6075)になるが、会話では 自信(が)ない が最頻。
    //     自身+ない は文法的に不自然(自身 は 私自身 等の照応用法)なので demote し、地震ない を
    //     2番目に残す(ユーザ指定 2535)。
    static let multiClauseNounBeforeVerbCollocations:
        [String: (surface: String, verbPrefixes: [String], preferredVerbSurfacePrefixes: [String], demotedSurfaces: [String])] = [
        "ひび": (
            surface: "ひび",
            verbPrefixes: ["はいっ", "はいら", "はいり", "はいる", "はいれ"],
            preferredVerbSurfacePrefixes: [],
            demotedSurfaces: []
        ),
        // いか+(を)は 以下 が基本(以下→を の加点。ユーザ指定 4001)。食べ物としての扱い(たべる/さしみ/やく/つる/さばく/ほす/りょうり)
        // が続くときだけ イカ(いかをたべる/いかをさしみにする)
        "いか": (
            surface: "イカ",
            verbPrefixes: ["たべ", "さしみ", "やい", "やく", "やけ", "つる", "つっ", "つり", "つれ", "さば", "ほす", "ほし", "りょうり"],
            preferredVerbSurfacePrefixes: [],
            demotedSurfaces: []
        ),
        // こうしゅう+(を)うける/おこなう/ひらく は 講習(講習を受ける が 甲州を受ける だった。甲州 はワイン向けに加点している
        // (2735)ので、受ける/行なう/開く の前だけ 講習 にする。ユーザ指定 3810)
        "こうしゅう": (
            surface: "講習",
            verbPrefixes: ["うけ", "うける", "おこな", "ひら", "じゅこう", "かいさい"],
            preferredVerbSurfacePrefixes: [],
            demotedSurfaces: []
        ),
        // じょうだん+(は/が/を/に、助詞なし)抜き/言う/やめる/通じる/半分 は 冗談(じょうだんはぬきで が 上段は抜きで にならないように。
        // 上段→は 1832 で、冗談→は は未観測。ユーザ指定 3958)。さておき/よせ/よして も同じ(じょうだんはさておき が 上段はさておき だった。4216)
        "じょうだん": (
            surface: "冗談",
            verbPrefixes: ["ぬき", "いう", "いわ", "いっ", "やめ", "つうじ", "はんぶん", "さてお", "よせ", "よし"],
            preferredVerbSurfacePrefixes: [],
            demotedSurfaces: []
        ),
        // さとう+(は/が/を/に、助詞なし)なしで/抜きで/少なめ/控えめ は 砂糖(さとうはなしで が 佐藤は無しで にならないように。
        // 文頭は 佐藤 5228/砂糖 6575。ユーザ指定 3955)。なし だけ・おおめ・ひかえ は入れない(佐藤は成した/大目に見る/控えに回る に当たる)
        "さとう": (
            surface: "砂糖",
            verbPrefixes: ["なしで", "なしに", "なしだ", "なしです", "ぬきで", "ぬきに", "すくなめ", "ひかえめ"],
            preferredVerbSurfacePrefixes: [],
            demotedSurfaces: []
        ),
        // したく+(は/が/を/に、助詞なし)できる/整う は 支度(したくはできた)。は の後ろは する+たい の したく(したくはない)と僅差で、
        // 支度 の上限(6800)は したくはない をかなに残す値なので、できる/整う が続くときだけ 支度 に決める(3952)
        // する の活用が続く したく も 支度(したくする/したくして/はやくしたくしなさい。する+たい の したく の後ろに する は来ない。3953)。
        // しよ は入れない(したくしよう が 支度+使用 になった。支度しよう は派生の 1 ノードで出る)
        "したく": (
            surface: "支度",
            verbPrefixes: ["でき", "ととの", "する", "して", "した", "しな", "しま", "しろ", "すれ"],
            preferredVerbSurfacePrefixes: [],
            demotedSurfaces: []
        ),
        "さいど": (
            surface: "彩度",
            verbPrefixes: ["あげ", "あが", "さげ", "さが"],
            preferredVerbSurfacePrefixes: [],
            demotedSurfaces: []
        ),
        // ごはんがたける: 人名収穫 健(たける wc12426)が1ノードで 炊ける(uni未収録の
        // 可能動詞)に勝ち ご飯が健 になっていた。名詞ごはん/ご飯+たける活用で 炊 を選好
        // (ユーザー報告 2618。健 は単語レベルの入力では従来どおり)
        "ごはん": (
            surface: "ごはん",
            verbPrefixes: ["たけ", "たける", "たけた", "たけて"],
            preferredVerbSurfacePrefixes: ["炊"],
            demotedSurfaces: ["健"]
        ),
        "むし": (
            surface: "虫",
            verbPrefixes: ["ない", "なき", "なく", "なけ"],
            preferredVerbSurfacePrefixes: ["鳴"],
            demotedSurfaces: []
        ),
        "み": (
            surface: "見",
            verbPrefixes: ["いき", "いく", "いっ", "いけ", "いこ"],
            preferredVerbSurfacePrefixes: ["行"],
            demotedSurfaces: []
        ),
        "じしん": (
            surface: "自信",
            verbPrefixes: ["ない", "なく", "なさ", "なかっ"],
            preferredVerbSurfacePrefixes: [],
            demotedSurfaces: ["自身"]
        ),
        // 水に浸ける/漬ける: みず(+助詞)直後の つけ活用は 浸/漬 が主(付けてた/着けてた
        // が先頭だった)。浸→漬 の順は seed つける の並びが決める(ユーザ指定 2563)
        "みず": (
            surface: "水",
            verbPrefixes: ["つけ", "つか", "つく", "つこ"],
            preferredVerbSurfacePrefixes: ["浸", "漬"],
            demotedSurfaces: []
        ),
        // めどが立つ: たつ の変種(経った/建った/足った)は連語では使いものにならない。
        // 動詞を 立 に固定し、変種枠を 目処/メド 等の名詞表記側に譲る。名詞はかな めど を
        // 先頭に(ユーザ指定 2559/2560)
        "めど": (
            surface: "めど",
            verbPrefixes: ["たつ", "たち", "たっ", "たた", "たて", "たと"],
            preferredVerbSurfacePrefixes: ["立"],
            demotedSurfaces: []
        ),
        // たくさん+飲む活用(ユーザ報告 2674): たくさん→の bigram 461(たくさんの人 由来)が
        // 極端に安く、たくさんのめると→たくさんの+メルト(word_cost めると→メルト 2148)に
        // なっていた。びーるがのめると→ビールが飲めると は が→飲める 5760 の観測があり正常。
        // 「たくさん+飲(む/める/んで/まない)」の連語で 飲 側を優先し、名詞側はかな たくさん を維持
        "たくさん": (
            surface: "たくさん",
            verbPrefixes: ["のめ", "のみ", "のん", "のま", "のも"],
            preferredVerbSurfacePrefixes: ["飲"],
            demotedSurfaces: []
        ),
        // かじ + おきる/おこる活用 → 火事(2689): seed 順(家事先頭)は単独入力向けで、
        // 「かじがおきた/かじがおこった」は 火事 が正解。連語で文脈限定に上書きする
        // (家事が起きた/舵が起きた は非文)
        "かじ": (
            surface: "火事",
            verbPrefixes: ["おき", "おこ", "はっせい", "ひろが", "もえ"],
            preferredVerbSurfacePrefixes: [],
            demotedSurfaces: []
        ),
        // 名前/そう + よぶ活用 → 呼(2679): よむ族を b2b 供給の opt-in に入れた副作用で
        // 名前をよんでた/そうよんでた が 読んでた 先頭になったため、呼ぶ が主の文脈を連語で戻す。
        // 本を/雑誌を 等の 読む 文脈は対象外(名詞側キーで限定)
        "なまえ": (
            surface: "名前",
            verbPrefixes: ["よん", "よば", "よび", "よぶ", "よべ", "よぼ"],
            preferredVerbSurfacePrefixes: ["呼"],
            demotedSurfaces: []
        ),
        "そう": (
            surface: "そう",
            verbPrefixes: ["よん", "よば", "よび", "よぶ", "よべ", "よぼ"],
            preferredVerbSurfacePrefixes: ["呼"],
            demotedSurfaces: []
        ),
        // 席を立つ(ユーザ報告 2663): Wikipedia は 籍→を 483 < 席→を 1156、を→絶つ 4890 <
        // を→立つ 5988 で 籍を絶つ が先頭・席を立つ 不在。せき 単独では 咳/関/籍 との同音競争
        // (せきをする=咳をする)を LM に任せる必要があるため、たつ活用が続く連語に限って 席/立
        // 用事がある/用事ができた/用事が済んだ(ようじがある が 幼児がある だった。ユーザ指定 3656)。
        // なく/いる は 幼児が泣く/幼児がいる と紛れるので入れない
        "ようじ": (
            surface: "用事",
            verbPrefixes: ["ある", "あっ", "あり", "あれ", "でき", "すん", "すま", "すみ"],
            preferredVerbSurfacePrefixes: [],
            demotedSurfaces: []
        ),
        "せき": (
            surface: "席",
            verbPrefixes: ["たつ", "たち", "たっ", "たた", "たて", "たと"],
            preferredVerbSurfacePrefixes: ["立"],
            demotedSurfaces: []
        ),
        // 消息を絶つ(ユーザ指定 3773): 席を立つ のペア を→立つ と seed たって(立 先頭)で 消息を立っている が先頭だった。
        // 消息 に たつ活用が続く連語は 絶 が主
        "しょうそく": (
            surface: "消息",
            verbPrefixes: ["たつ", "たち", "たっ", "たた", "たて", "たと"],
            preferredVerbSurfacePrefixes: ["絶"],
            demotedSurfaces: []
        )
    ]
    // 連語の demotedSurfaces に課すペナルティ。自身(4428)を 地震(4803)の後ろへ送るのに
    // 十分で、候補から消すほどではない中庸値。
    static let multiClauseCollocationDemotionPenalty = 800
    // 目的語+助詞+同音動詞の表(3774)で、名詞の読みが長い辞書語の末尾に埋まっていないかを見る遡り幅(文字)。
    // げんさく の さく、もじ の じ を名詞と取り違えて 原作を詠んだ/文字を以った になっていた
    static let multiClauseObjectVerbNounEmbedLookback = 4
    // 同じ表の動詞位置で、優先表記に当たらないノードへの減点。を→挙げる(3528)対 上げる の選好クランプ(4000)、
    // 得(2716)対 解く(4000)の差を越え、候補から消すほどではない値
    static let multiClauseObjectVerbRivalPenalty = 2500
    // 特定ペアの bigram を信用しない(prev\tcur)。表層/読み単位の遮断リストでは巻き添えが
    // 大きい、コーパス分割由来のピンポイント異常値に使う。
    // 飼う→か(896): Wikipedia の疑問形分割由来で、しんぴんかうか→新品飼うか が
    // 新品買うか(買う→か 未観測)に勝ってしまう。ペア無効で unigram 比較に戻す(2547)
    static let multiClauseBigramPairDenied: Set<String> = [
        "飼う\tか",
        // あれがはじめて→有れが初めて: 文語已然形 有れ/在れ の bigram(有れ→が=Wikipediaの
        // 文語統計)を借用してかな指示語 あれ(床7195)を跨いでいた。已然形単独+が は
        // 現代文では非文(ユーザー報告 2618)
        "有れ\tが", "在れ\tが",
        // 籍→を(483): Wikipedia の 籍を抜く/移す/置く 由来で、せきをする→籍をする、
        // せきをたつ→籍を絶つ と 咳/席 を跨いでいた(2663)。日常入力では 咳を/席を が圧倒的。
        // 代償: 籍を抜く 系は 席 に譲る(手動選択+学習で救済)
        "籍\tを",
        // 火垂る→の: 題名 火垂るの墓 由来で、ほたるのむれ が 火垂るの群れ、ほたるのきせつ が 火垂るの季節 と 蛍 を跨いでいた
        // (蛍の光 の指定で見つけた。4235)。題名は misc の 火垂るの墓 で出す。かな の ほたる→の も同じ由来で、火垂る を外すと
        // ほたるの群れ/ほたるの季節 が先頭になった(単独の ほたる は 蛍 が先頭)
        "火垂る\tの", "ほたる\tの",
        // 一→晩(2958): ひとばん(一晩)の分割由来。読み いち+ばん でもこの組が使われ、文頭の いちばんに… が 一+晩+に(8053)で
        // 一番+に(8089)に 36 勝って 一晩に来た/一晩に思う、いちばんで が 一晩で、いちばんかけて が 一晩かけて だった。
        // 前に語があれば(が→一番 は観測あり)一番 が勝ち、に で入力が終われば語+助詞の段で 一番に になるので、
        // 文頭で に/で の後ろに何か続くときだけ起きていた。いちばん→一番 を 1 回でも学習していると学習した語(1500)が勝つので、
        // 学習をリセットした直後にだけ起きる(ユーザ報告 4239)。ひとばん は seed の 一晩(1 ノード)で立つ
        "一\t晩"
    ]
    // が を落とした口語の 名詞+ない(返事ない/時間ない/意味ない/問題ない)。名詞→が の bigram が強い(この値未満)ときだけ、
    // 名詞→ない を割り引く。へんじないし で 変じる(文語寄りの一段動詞)の派生 変じない(床 7200)が
    // 返事(6725)+ない(3617)を跨いでいた(ユーザ報告 2823)
    // 3000 では 返事+ない+し が 変じない+し(11756)に約 300 届かなかったので 4000
    static let multiClauseGaDropNaiMaxGaBigram = 1200
    static let multiClauseGaDropNaiBonus = 4000
    // 上の加点から外す名詞。名詞→が は強いが、〜がない とは言わない語(4014、ユーザ報告: かってないいぶんだ が 勝手ないイブンだ)。
    // 勝手 は 勝手が違う/勝手が悪い/勝手がわからない で が と強く結びつくが、勝手がない・勝手ない とは言わない。加点(4000)が付いて
    // 勝手+ない が 勝手+な より安くなり(7440 に対し 6317)、勝手+な+言い分 でなく 勝手+ない+イブン が選ばれていた
    static let multiClauseGaDropNaiExcludedNouns: Set<String> = ["勝手"]
    // を を落とした口語の 名詞+動詞(ログ取って/メモ取って/写真撮って)。名詞→を の bigram が強い名詞の直後の漢字活用派生を
    // 割り引く。ろぐとって で 名詞+名詞 ログ取手(7166、EOS 2119)が ログ取って(派生 7200、て形の EOS 2675)に 90 差で
    // 勝っていた(ユーザ報告 2828)。かな派生(とって)には掛けない(漢字の動詞を先頭にしたい)
    static let multiClauseWoDropVerbMaxWoBigram = 1500
    static let multiClauseWoDropVerbBonus = 1500
    // 辞書形述語+気(き)のボーナス(3532、ユーザ報告: はいるきなくした→入る来鳴くした)。入る→気 は未観測で 気 は素コスト
    // (6164)+単漢字名詞→動詞の無助詞減点を受け、Sudachi の 来鳴く(きなく、dictUnknown 8700)+した に負けていた。
    // 「〜る気(を)なくした/〜る気がしない」の 気 は口語の定型。やる気/本気 は 1 語なので関係ない。
    // 2000 では 気+なくした(17295)が 来鳴く+し+た(17315)に EOS 込みで 20 勝つだけで、単漢字名詞→動詞の無助詞減点(600)で逆転した
    static let multiClauseIntentionKiAfterPredicateBonus = 3000
    // を落ちの対象外にする自動詞・存在動詞の活用読み(居る/有る/成る)。を の目的語は他動詞にしか付かないので、
    // ヒト+居ない(いれているひといないかなあ→入れているヒト居ないかなあ)のような 名詞+自動詞 は割り引かない
    static let multiClauseWoDropIntransitiveReadingPrefixes: [String] = ["いる", "いな", "いた", "いて", "いま", "いよ", "ある", "あっ", "あり", "あれ", "あろ", "なる", "なっ", "なら", "なれ", "なり", "なろ"]
    // 活用エンジンが作れない活用形を seed で供給する読み(しすぎ: する 単独の 連用+すぎ)。a2 の seed ノードに
    // 活用派生フラグを付けて、格助詞直後の活用割引を受けさせる(に+しすぎ が にしすぎ(に+する の派生)に負けない。2823)
    // かけないで(3269): seed の 掛けないで を活用派生ノード(7200)として立て、かけない+で の分割(欠けない)に勝たせる
    static let multiClauseSeedInflectionDerivedReadings: Set<String> = ["しすぎ", "かけないで"]
    // 接続助詞 なら の直後も述語が続くのが自然(あるならさせて/行くなら教えて)。格助詞と同じ活用割引の対象にする。
    // 無いと ある+なら+させて(7200)が ある+鳴らさせて(派生床 7200 の 1 ノード)に負ける(ユーザ報告 2823)
    // する の否定かな形。word_costs の かな識別(しない 9493)が先着して活用派生(b2)の合流を阻むと
    // dictUnknown(8700)になる(適用箇所のコメント参照。2889)
    static let multiClauseKanaSuruNegativeIdentities: Set<String> = [
        "しない", "しなかった", "しなくて", "しなきゃ", "しなければ", "しません", "しないで", "しなくちゃ"
    ]
    // 副助詞 なんか/なんて の直後も述語が自然(保存なんかしてない/仕事なんてしない。2888)
    // 副助詞 のみ の直後も同じ(ワインにのみ使われ が ワインに飲み使われ: のみ→使われ が 7200 で、飲み→使われ 4200 に負けた。3693)
    static let multiClauseInflectionDiscountConjunctiveParticles: Set<String> = ["なら", "なんか", "なんて", "のみ"]
    // 名詞の直後の なんか/なんて は副助詞(保存なんかしてない→保存南下してない。ユーザ報告 2888)。
    // LM は 南下 6054 < なんか 6450 で、名詞+名詞の 保存南下 や 1 ノードのサ変派生 南下してない(定額 7200)が
    // かな+してない を常に下回る。かな以外の表層(南下/軟化/何か)を減点し、かなに加点する。
    // 助詞・述語の直後(軍は南下して)は対象外
    static let multiClauseNankaAdverbialReadings: Set<String> = ["なんか", "なんて"]
    static let multiClauseNankaKanjiAfterNounPenalty = 3500
    static let multiClauseNankaKanaAfterNounBonus = 2000
    // 文頭の接続詞 でも/では(かな)。Sudachi が で+も に分割するため LM unigram が無く、文頭では複合助詞クランプも
    // 掛からず素通り(7000/字)になり、でもふらんす が デモフランス になっていた。デモ(5547、BOS→デモ 5827)を
    // 下回る水準に置く(ユーザ報告 2823)
    static let multiClauseSentenceInitialKanaConjunctions: Set<String> = ["でも", "では"]
    static let multiClauseSentenceInitialKanaConjunctionCost = 4800
    // カタカナ名詞直後の 1 字 な(フランスな/大人な 型の口語連体・言いさし)。かな素通り(7000)のままだと
    // でも+振らん+砂 が でも+フランス+な を跨いだ(でもふらんすな、2823)
    static let multiClauseKatakanaNounNaCost = 2500
    // 連用形(活用派生)直後の すぎ は 過ぎ/すぎ(間違えられ過ぎ)。杉/椙 の名詞は文法として接続しないので減点(2823)
    static let multiClauseSugiSuffixSurfaces: Set<String> = ["過ぎ", "すぎ"]
    static let multiClauseSugiOtherAfterDerivedPenalty = 3000
    // 連用形の末尾に立つ受身・使役のかな助動詞(間違え+られ、し+させ)。この直後も連用形直後と同じ扱い
    static let multiClauseContinuativeAuxKanaSurfaces: Set<String> = ["れ", "られ", "せ", "させ", "され"]
    // 辞書形述語+活用派生の直接連結(ある鳴らさせて)の減点。例外は形式名詞化した連用形(できる限り/する度/行く通り)
    static let multiClausePredicateAdjacentDerivedPenalty = 2500
    static let multiClausePredicateAdjacentContinuativeNounReadings: Set<String> = ["かぎり", "しだい", "たび", "とおり", "かわり", "おき", "つもり", "ばかり"]
    // 準体助詞 の のクランプ対象になる連体詞表層(こういうの/そういうの 等の名詞化)。
    static let multiClausePrenominalAdjectivalSurfaces: Set<String> = [
        "こういう", "そういう", "ああいう", "どういう"
    ]
    static let multiClauseKanaAdverbCost = 4000
    // オノマトペ「〜っと」クランプの誤爆除外: かな副詞(もっと/ちょっと 等)が別語の後ろに
    // 続く区間(ふらんすはもっと/どいつはもっと 等)も「4文字以上の全かな+っと終わり」に
    // 合致して丸ごと4000化し、フランスは+もっと の正しい分割を潰していた(2529)。
    // 副詞そのもの(reading==副詞)は従来どおりクランプ対象のまま
    static let multiClauseGeminateToAdverbTails: [String] = ["もっと", "ちょっと", "きっと", "ずっと", "やっと"]
    // 口語の説明終止クラスタ(のだ縮約 ん + だ/です + 逆接/終助詞)。述語に付く正書かなで、
    // レア語・分割に負けやすい。全体1スパンのかな識別を安価にして 〜んだが/んだけど/んです…を
    // 通す(行ったんだが/食べたんです 等の一般ケース。名詞衝突する読みは個別 seed/clamp で補完)。
    // て形直後の くれる補助動詞(〜てくれる/てくれない)はかなが正書(使ってくれない)。
    // くれない 読みは 紅(名詞 LM5908)が最安の1ノードで居座り 使って紅 を作るため、て形直後の
    // かな識別を安価にして 使ってくれない を最上位にする。名詞直後(BOS/体言)は対象外。
    // て形直後の授受補助動詞(〜てくれる/〜てあげる)。かなが正書。あげ族は Wikipedia LM の
    // 基底頻度(挙げる5399<上げる5806<あげる6120=例を挙げる 等の百科事典バイアス)で
    // 挙げて が供給先頭になる(教えてあげて→教えて挙げて)のを是正する。
    // 活用列挙リストは くれてる(ている縮約)等の漏れが続いたため廃止し、
    // 「くれ/あげ 始まりの全ひらがな連鎖(≤8字)」の述語で一般判定する
    // (くれてた/くれてます/あげちゃう 等も自動で入る)。て/で 直後限定は各適用箇所が課す。
    // て形直後の補助動詞 ある(〜てある)の形。かなが正書(入れてあった。3572)。て/で 直後限定は適用箇所が課す
    static let multiClauseTeAruAuxiliaryReadings: Set<String> = [
        "ある", "あった", "あって", "あります", "ありました", "ありません", "あれば", "あり", "あるの", "あったの", "あるから", "あったから"
    ]
    // て形直後の補助動詞 くる(〜てくる)の形。かなが正書(出てきた。3573、ユーザ指定: でてきた が 出て来た/出て北/出て着た だった)
    static let multiClauseTeKuruAuxiliaryReadings: Set<String> = [
        "くる", "きた", "きて", "きます", "きました", "きません", "こない", "こなかった", "きたら", "くるの", "きたの", "くるから", "きたから", "きてる", "きている", "きてた"
    ]
    // て形直後の くる の漢字(来た/来て)は、かな より後ろへ(3798、ユーザ指定: やばいじたいになってきた が なって来た 先頭だった)。
    // かな側の上限(multiClauseKanaAdverbCost 4000)は、になって→来た の bigram(1500)より高く、かなを上限まで下げるだけでは
    // 負ける。漢字側を、かなの上限のすぐ後ろ(+本値)まで上げる。定額の減点だと、ほかの同音語の入れ替え(事態/字体 の差 549)より
    // 差が大きくなり、2 番めが なって来た でなく 字体になってきた になる(ユーザ指定は 2 番めに なって来た)。
    // 方角の 北 は て形の直後に続かないので、候補から落ちるだけ下げる(なって北。ユーザ指定)
    static let multiClauseTeKuruKanjiMargin = 300
    static let multiClauseTeKuruNorthPenalty = 8000
    // 地名・言語名の直後の なまり は 訛り(フランス訛り/東北訛り/英語訛り。3799、ユーザ指定: ふらんすなまりの が フランス鉛の だった。
    // LM は 鉛 が 訛り より安い)。訛り、なまり、鉛 の順になるよう、区間のノードへ加点・減点する(変種の許容差 4000 に収まる幅)。
    // 文頭の なまり(鉛の塊)と 鉛中毒 は変えない
    static let multiClauseAccentAfterPlaceBonusesBySurface: [String: Int] = ["訛り": 2000, "なまり": 2000, "鉛": -2500]
    // の の直後の ほうが は 方が を先に(3799、ユーザ指定: あけたてのほうが は 開けたての方が、開けたてのほうが の順)。かな と同点で、
    // 文末では かな が先、後ろに語が続くと 方が が先(こっちの方がいい)と揺れていた。同点を崩すだけの小さな加点
    static let multiClauseHouGaKanjiAfterNoBonus = 50
    // 〜化(安定化/複雑化)の直後の など。形容動詞語幹+かな の値付け(3725)で 安定+かな+どの が 安定化+など+の より安く、
    // しきそのあんていかなどの が 色素の安定かなどの だった(3800、一括検査 3767)
    static let multiClauseNadoAfterKaSuffixBonus = 1500
    // 接尾の 中(ちゅう)の直後の並立の や。醗酵+中+や が 醗酵+昼夜 に 293 負け、はっこうちゅうやちょぞうちゅうの が
    // 醗酵昼夜貯蔵中の だった(3800、一括検査 3767)
    static let multiClauseYaAfterChuuSuffixBonus = 800
    // 自体 は名詞・代名詞の後ろに付く語(それ自体/存在自体)。述語の直後と文頭では 事態 を先に(3798、ユーザ指定:
    // やばいじたい が やばい自体 だった。LM は 自体 が 事態 より安い)
    static let multiClauseJitaiAfterPredicatePenalty = 3000
    // 引用の と/とも/とは の直後の 言う は、いいます/いえば/いうか をかなに(learningBOX 検査 3693。教材は
    // といい 31:と言い 8、といわ 46:と言わ 34、といえ 14:と言え 5)。かな の活用ノードが無い形(いわれる/いえます)もあるので、
    // 言 だけでなく漢字の述語を同じだけ下げる(言 だけ下げると 癒えます/云われる に流れた)。かな が無ければ並びは変わらない。
    // 過去の いった は 3459 のユーザ指定(と言ったのに)で漢字のままなので、いっ で始まる形には掛けない
    static let multiClauseQuotativeToSurfaces: Set<String> = ["と", "とも", "とは"]
    static let multiClauseQuotativeIuKanaPrefixes: [String] = ["いい", "いわ", "いえ", "いう"]
    static let multiClauseQuotativeIuKanjiPenalty = 1500
    static func isTeBenefactiveAuxiliaryReading(_ reading: String) -> Bool {
        guard reading.count >= 2, reading.count <= 8,
            reading.hasPrefix("くれ") || reading.hasPrefix("あげ"),
            reading.unicodeScalars.allSatisfy({ (0x3041...0x3096).contains($0.value) }) else {
            return false
        }
        // 言い切った形(くれた/くれる/くれない/くれました 等)の後ろに続けてよいのは、かなで書く語だけ。
        // かってくれたひと が 買って+くれたひと(かなの 1 ノード)になり、人 にならなかった(4039、ユーザ報告)
        let body = reading.dropFirst(2)
        if let ending = multiClauseBenefactiveFiniteEndings.first(where: { body.hasPrefix($0) }) {
            return multiClauseBenefactiveKanaFollowers.contains(String(body.dropFirst(ending.count)))
        }
        return true
    }
    // くれ/あげ の後ろの言い切った形(長いものを先に)
    static let multiClauseBenefactiveFiniteEndings: [String] = [
        "なかった", "ました", "ません", "ます", "ない", "た", "る",
    ]
    // 言い切った形の後ろに続けてよい かなの語(くれたら/くれたり/くれるの/くれないから/くれますよね)
    static let multiClauseBenefactiveKanaFollowers: Set<String> = [
        "", "ら", "り", "の", "ので", "のに", "から", "けど", "けれど", "よ", "ね", "よね", "な", "か", "かな", "ん", "んだ", "んです", "って", "し",
    ]
    static let multiClauseColloquialExplanatoryTailReadings: Set<String> = [
        "んだが", "んだけど", "んだけれど", "んだけれども",
        "んですが", "んですけど", "んですけれど", "んですけれども",
        // 非縮約の のだ+逆接(のだけど/のだが/のですが)も同じクラスタ(2818)。無いと がでないのだけど が
        // 画+で+ないのだ+けど(ないのだ が安い)に割れ、が+出ない+のだけど(のだけど 素通り 28000)が負けていた
        "のだが", "のだけど", "のだけれど", "のだけれども",
        "のですが", "のですけど", "のですけれど", "のですけれども",
        "んだよ", "んだね", "んだよね", "んだな",
        "んですよ", "んですね", "んですよね",
        "んだもん", "んだもの", "んだっけ",
        // んだってば(強調の言い切り。3644、ユーザ報告: よまないんだってば→読まないんだって場。ば が 場 になっていた)
        "んだってば", "のだってば", "んですってば",
        // んだろう/んだろ(のだろう の縮約)。だったん(達陀/脱炭/韃靼)の丸ごと語に
        // 区切りを奪われるのを防ぐ(いつだったんだろう→いつ脱炭だろう 対策。2460)
        "んだろう", "んだろ",
        // でしょ(でしょう縮約)。で+初/諸 等の単漢字分割に勝たせる(単文節は dict rank0 かな が
        // 受け皿にあるため、エコー抑制で multi=[] になっても候補は全滅しない)
        "でしょ",
        // でした(丁寧コピュラ過去)。で+下(した)の分割に勝たせる
        // (いいほんでした→いい本で下 対策。2564)
        "でした",
        // かなー(詠嘆の終助詞クラスタ+長音)。素通り21000では 色香+なー 等の辞書語吸収に勝てない。
        // 単文節に かなー 受け皿あり。かなあ は misc の curated が受け皿(3081)
        "かなー", "かなあ"
        // ※コピュラ否定(じゃない/じゃなくて/じゃなかった)の追加は不可 — かな識別が単一ノード最良に
        // なると入力エコー抑制で multi=[] になり、single が空の じゃなくて は候補全滅する。
        // エンジンは元々かな最良を返しており、必要なのは提示層 keepKana のみ(2333)。
    ]
    // 直前ノードが数量(十/二十/漢数字/アラビア数字)で終わるか。三 の免除判定に使う。
    static let multiClauseNumericSurfaceTailCharacters: Set<Character> = [
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
        "〇", "一", "二", "三", "四", "五", "六", "七", "八", "九",
        "十", "百", "千", "万", "億", "兆", "零"
    ]
    // 数字がかな表記のまま(にじゅう/ひゃく…)の場合の免除。桁読みは名前末尾になりにくい。
    static let multiClauseNumericReadingTails: [String] = [
        "じゅう", "ひゃく", "びゃく", "ぴゃく", "せん", "ぜん", "まん", "おく", "ちょう"
    ]

    static func isNumericContextForHonorific(prevSurface: String, prevReading: String) -> Bool {
        if let last = prevSurface.last, multiClauseNumericSurfaceTailCharacters.contains(last) {
            return true
        }
        return multiClauseNumericReadingTails.contains { prevReading.hasSuffix($0) }
    }
    // 活用派生ノードの末尾助動詞トークン(長い順)。コーパスは A単位で 買わ+ない に分割する
    // ため、合成ノード「買わない」は出口 bigram(ない→よ/ない→EOS)を引けず、断片チェーン
    // (川+ない)に出口コストで逆転される。末尾トークンで bigram を代用して整合させる。
    static let multiClauseInflectionAuxTails: [String] = [
        // 受身・可能の られる/れる(A単位は 答え+られる)。答えられる(派生 7200)+よう が られる→よう(1326)を
        // 借りられず、応え+られる(応え→られる の観測 bigram)+よう の 3 分割に負けて こたえられるよう が
        // 応えられるよう になっていた(ユーザ報告 3246)。派生ノード限定(auxTailForBigramBorrow)
        "られる", "れる",
        "ました", "ません", "なかった", "ないで", "ない", "ます", "です", "った", "んだ", "いた",
        "えた", "した", "てる", "よう", "たい", "て", "た", "だ", "う",
        // 濁音のテ形(読んで/選んで/飲んで)。で が無いため 選んで(派生 7200)+ください が
        // で→ください(3915)を借りられず、エラン(人名)+で+ください の分割に負けていた
        // (えらんでください→エランでください。ユーザ報告 2720)
        "で"
    ]
    static let multiClauseFinalParticleKanjiPenalty = 3000
    // 文末の終助詞「な」は述語(用言・タ形)に付くもの。非述語(地名/名詞、例: 三田)の
    // 直後に文末「な」が来る区切りは不自然なので減点し、見た+な のような述語+終助詞の
    // 区切りを優先する(むかしみたな→昔見たな 対策)。連体詞「な」(きれいな花 等、な の
    // 後ろに語が続く)は node.end==n の文末限定で除外する。
    static let multiClauseSentenceFinalNaAfterNounPenalty = 3000
    // 述語(動詞連体形・活用派生)の直後に漢音の 人(にん/じん)は接続しない(描く人 は
    // かくひと のみ。にん/じん は 管理人/外国人 等の名詞接尾)。学習で かく→描く 等が
    // curated 化すると 触って+描く+人(にん) が 触って確認 を逆転するため、文法として遮断する
    // (さわってかくにん対策)。読み ひと は正当な接続なので対象外。
    static let multiClausePersonSuffixSinoReadings: Set<String> = ["にん", "じん"]
    // 読み跨ぎ bigram 借用の遮断対象。surface の LM 統計が別の主読みに支配される単漢字は、
    // bigram 借用(し→人 5902=ひと文脈、は→頭 4675=あたま文脈)が床上げを素通りして
    // 断片連結を過剰に安くするため、bigram を使わず unigram+短span床で評価する。
    // 人(にん/じん)=さわってかくにん/しにんからも対策、頭(ず)=にくいはず→にくいは頭対策。
    static let multiClauseBigramBorrowDeniedReadingsBySurface: [String: Set<String>] = [
        // 界(さかい)は 世界の/業界の の接辞 界(かい)の bigram(界→の 827)を借用する(3327。床上げ強制の表の注記)
        "界": ["さかい"],
        // 小中(おなか)は 小中→に 等を しょうちゅう の統計から借用する(3897。床上げ強制の表の注記)
        "小中": ["おなか"],
        // 勝(かち)は 3勝だ 等の しょう の bigram(勝→だ 3344)を借用する(3331)
        "勝": ["かち"],
        "人": ["にん", "じん"],
        "頭": ["ず"],
        // 日(び)=曜日の連濁読み収穫(wc6052、主読み ひ=5549)。あの→日 1272(あの日=
        // あのひ の実績)を借用して あのびじんの→あの日神野 の分断を作る
        "日": ["び"],
        // 化(か)は接辞用法のA単位分割(変化/文化 等)の bigram(色→化 3023 等)を借用して
        // 色化なー のような裸の接辞断片を作る。単独の 化(か)は文中に立たない
        "化": ["か"],
        // 四(よ)は数詞複合(十四/四人 等)のA単位 bigram(の→四 等)を借用して
        // のよねー→の四ねー のような終助詞クラスタの乗っ取りを作る。単独の 四(よ)は
        // 文中に立たない(四人/四時 等の複合は辞書丸ごと語が受け持つ)
        "四": ["よ"],
        // 麦酒(びーる)は歴史企業名(大日本麦酒 等)の bigram 日本→麦酒(3904)を借用して
        // 日本ビール(bigram未観測、ビール uni5354<麦酒6571)を逆転させる。unigram 評価なら ビール が勝つ
        "麦酒": ["びーる"],
        // 道(どう)は主読み みち の bigram(この→道/道→が 等)を借用して このどうがだと→
        // この道がだと の分断を作る。同(どう)も接頭用法のA単位分割(同社/同年)由来の
        // bigram を借用する同型。単独名詞として立つ 銅(どう)は正当なので触れない
        "道": ["どう"],
        "同": ["どう"],
        // 輪(わ)は複合語のA単位分割(二輪/三輪 等)の bigram(二→輪 2684)を借用して
        // 「にわにみず→二輪に水」のように 二+輪 の単漢字断片連結(計7125)を作り、
        // 正解の 庭(8203)を下回る。わ は 首輪/指輪 等の後部要素専用で単独では文中に立たない。
        // wc は わ(7630)< りん(8526)なので読み跨ぎの汎用ガード(コスト乖離)では捕まらない(2606)
        "輪": ["わ"],
        // 歯(ば)は連濁読み(入れ歯/前歯/奥歯)の収穫で、後部要素専用。単独では文中に立たない。
        // 医(い)も熟語専用(医学/名医)。医→歯 の bigram(1394=医歯薬 のA単位分割)を借用して
        // 「あおいばぶる→青+医+歯+ブル」のような単漢字断片連鎖を作り、青い+バブル に勝っていた
        // (wc は ば 7327 > 主読み は 5745。読み1字なので短span床(読み3字以上)では捕まらない。2859)
        "歯": ["ば"],
        "医": ["い"],
        // 的(まと)は接辞用法(〜的=てき)のA単位分割 bigram(致死→的 等)を借用して
        // ちしまと→致死+的(まと) のような乗っ取りを作る(千島と が負けていた。2534)。
        // 単独名詞の 的(まと)は正当なので候補からは消さず、bigram だけ遮断する
        "的": ["まと"]
    ]
    // 出側(prev)の読み跨ぎ bigram 借用の遮断。御(お)は文語・敬語コーパスの
    // 御(おん/ご/み)接頭 bigram(御→宿り2793/御→三2052 等)を借用して
    // 御宿り(おやどり)のような分断を実辞書語(親鳥)より安くしてしまう。
    // 該当ノードからの出遷移は bigram を引かず unigram+バックオフで評価する(2421)。
    static let multiClauseOutgoingBigramBorrowDeniedReadingsBySurface: [String: Set<String>] = [
        "御": ["お"]
    ]
    // 仮定の接続助詞「なら」は述語(動詞/形容詞の終止・連体形)直後ではかなが正書
    // (買うなら/するなら/食べるなら)。奈良/楢/ナラ への漢字・カタカナ化を EOS で減点する。
    // ただし体言+と直後(大阪と奈良)は正当な地名なので、直前が述語のときだけ発火させる。
    static let multiClauseConditionalParticleReadings: Set<String> = ["なら"]
    // かな正書の代名詞・指示語。この直後の なら も仮定(それなら/ここなら。3494)
    static let multiClauseConditionalNaraKanaPrevReadings: Set<String> = [
        "それ", "これ", "あれ", "どれ", "こいつ", "そいつ", "あいつ", "ここ", "そこ", "あそこ", "どこ"
    ]
    // 辞書形述語(終止形動詞/形容詞)の末尾かな。短spanレア読み床の免除判定で、
    // inflection_classes への問い合わせ対象を「漢字+この尾」の表層に絞る形状ゲート。
    static let multiClauseDictionaryFormTailCharacters: Set<Character> = [
        "う", "く", "ぐ", "す", "つ", "ぬ", "ぶ", "む", "る", "い"
    ]
    // 述語(動詞辞書形/形容詞/タ形)の末尾文字。なら の直前がこれで終わるか活用派生なら述語とみなす。
    static let multiClausePredicateTailCharacters: Set<Character> = [
        "う", "く", "ぐ", "す", "つ", "ぬ", "ぶ", "む", "る", "い", "た", "だ"
    ]
    // かな正書の代名詞(こいつ/そいつ/あいつ)。此奴/其奴/彼奴(旧表記)や コイツ 等の
    // カタカナは単文節の候補列には残す(単独入力では選択可)が、連文節の変種としては
    // 出さない(文中に旧表記が混じるのを防ぐ)。どいつ は ドイツ と正当に競合するため対象外。
    static let multiClauseKanaOrthodoxPronounReadings: Set<String> = ["こいつ", "そいつ", "あいつ"]
    // かな正書の指示代名詞語幹(これで/ここで 等の keepKana 判定に使う)。
    // かな/カタカナ表記が正書として使われる形容動詞語幹(ひらがなだと紛れるが漢字が馴染まない語)。
    // seed 側の並び指定と対で運用する(seed["いや"]=[イヤ,いや,嫌,否,厭])。
    // 動詞連用形+動詞 の複合動詞(取り忘れる/撮り忘れる/貼り忘れる)は生産的な語形成だが、
    // 同音の単漢字名詞(鳥)が1ノードで安いため 鳥忘れている のような非文法の無助詞連結が
    // 勝つことがある(単漢字名詞→動詞の減点600では届かない)。seed で連用形を供給した読みに
    // 限り、直後が動詞のときだけ連用形ノードを優遇する(2477)。
    // 対象ノードは「読みが下の集合 かつ 表層の末尾が読みの末尾かな(送り仮名)と一致する漢字表記」
    // =連用形(取り/乗せ。能勢/鳥 は末尾が漢字なので対象外)。
    // 同一スパンの連用形どうしには等しく効くので相対順(取り→撮り→捕り→採り)は変わらない。
    // のせ(一段 のせる の連用形 乗せ/載せ)を追加: のせわすれた が の+世話+擦れた に負けていた(2784)
    // のみ(飲み)を追加: のみはじめ が の+実+始め / 野見始め に負け 飲み始め が消えていた(ユーザ報告 3119)
    static let multiClauseCompoundVerbContinuativeStemReadings: Set<String> = ["とり", "はり", "のせ", "のみ"]

    static let multiClauseCompoundVerbContinuativeBonus = 3000
    // 上の連用形(取り/張り/乗せ/飲み)の後ろに来ても複合動詞にならない動詞の頭の字(取り買う/取り飼う/飲み勝つ は無い)。
    // 加点の代わりに同じ幅を減点する(とりかってきた が 取り+買ってきた だった。鳥買ってきた が正しい。3817、ユーザ報告)
    static let multiClauseNonCompoundingVerbHeads: Set<Character> = ["買", "飼", "勝"]
    // 後部要素が連用形名詞(飲み始め/取り忘れ/書き直し)のときも複合動詞として優遇する。辞書ではこれらは
    // 名詞ノード(始め rank1)で、動詞判定(派生/辞書形述語)に掛からなかった(3119)
    static let multiClauseCompoundVerbTailContinuativeNounSurfaces: Set<String> = ["始め", "終わり", "過ぎ", "忘れ", "直し", "込み"]

    static let kanaOrthographyNaAdjectiveStems: Set<String> = ["いや", "むら"]

    // 上の語幹に付く活用語尾・断定/丁寧の連なり。助詞の は/が 等は既存の剥がし規則が担当する。
    static let naAdjectiveInflectionTails: Set<String> = [
        "で", "だ", "な", "に", "なら", "だし", "だと", "だから",
        "だった", "だったら", "です", "でした", "じゃない", "ではない"
    ]

    // 上の指示代名詞に付く助詞。ここまで/そこから 等はかなが正書だが、助詞の一般剥がしは
    // 名詞+助詞(ずかんで)を巻き込むため語幹を指示代名詞に限定して照合する(2476)。
    static let kanaOrthographyDemonstrativeFollowingParticles: [String] = [
        "で", "まで", "から", "へ", "に", "は", "も", "と", "を", "より",
        "だけ", "でも", "では", "にも", "までは", "からは", "までに"
    ]

    // で の前に来る かな正書の副助詞(までで/ほどで/だけで/くらいで。3614)
    static let kanaOrthographyAdverbialParticlesBeforeDe: [String] = [
        "まで", "ほど", "だけ", "など", "くらい", "ぐらい", "ばかり", "ばっかり", "きり", "っきり"
    ]

    // 引用の という 連鎖(かなが正書)。末尾の 名詞化節(のは/のが)込みの形も並べる。
    static let kanaOrthographyQuotationTails: [String] = [
        "という", "といって", "といえば", "といった", "といっても", "というか",
        "というのは", "というのが", "というのを", "というのも", "ということ", "ということは"
    ]


    // 上の引用連鎖の前に立つ、かな正書の副助詞・並立助詞。名詞+という(図鑑という)は対象外。
    static let kanaOrthographyQuotationStems: Set<String> = [
        "など", "なんて", "とか", "だけ", "ばかり", "くらい", "ぐらい",
        "こそ", "しか", "まで", "でも", "かも", "のみ"
    ]

    // seed かな先頭語の直後に付いてもかな正書を保つ末尾助詞(keepKana の剥がし用。2557)。
    // のに 系(逆接+詠嘆)は あるのになあ 等で表示層がかな先頭を降格していたため追加(2560)
    static let kanaIdentityTrailingParticles: [String] = [
        "ならば", "なら", "には", "では", "とは", "から", "まで",
        "のになあ", "のにな", "のになー", "のにねえ", "のにね", "のに",
        "は", "が", "も", "に", "で", "と", "へ", "の", "を"
    ]

    static let kanaOrthographyDemonstrativePronounStems: Set<String> = [
        "これ", "それ", "あれ", "どれ", "ここ", "そこ", "あそこ", "どこ",
        "こっち", "そっち", "あっち", "どっち", "こちら", "そちら", "あちら", "どちら"
    ]
    // 連体詞(こんな/そんな/あんな/どんな)直後の かんじ は 感じ が自然(こんな感じ)。
    // bigram 未観測で unigram の Wikipediaバイアス(漢字4805<感じ5118)により 漢字 が
    // 313差で先頭化するため、漢字 表層にのみ小さく減点して 感じ を最良にする
    // (こんな漢字 は変種#2 に残り、幹事/寛治 等も温存される)。
    static let multiClauseDemonstrativeSurfaces: Set<String> = ["こんな", "そんな", "あんな", "どんな"]
    static let multiClauseDemonstrativeKanjiPenalty = 500
    // 連体詞の頭だけを名詞にする切り方(4227、ユーザ報告: はどんなのでしたっけ→はドンなのでしたっけ)。なので/なのです が 1 語として
    // 割安なので、ドン/案/来ん+なので が どんな+の+で に勝っていた。
    // この案なので/修正案なので/海鮮丼なので のように、手前が名詞を修飾するときは減点しない
    static let multiClauseDemonstrativeHeadReadings: Set<String> = ["こん", "そん", "あん", "どん"]
    static let multiClauseSplitDemonstrativePenalty = 6000
    // 形式名詞・副助詞: 連体形(活用派生ノード)や辞書形述語の直後ではかな表記が正書
    // (行ったとき/するとき/貸し出すだけ)。実質名詞(時は金なり/時を刻む)は前が BOS や
    // 名詞のため発火せず区別できる。LM は た→とき(2819<た→時2920)で僅かにかなを好むが、
    // 下流 時→の(903<とき→の1107)で僅差逆転するため、述語直後のみ漢字表記へペナルティを
    // 課してかなを優先する。だけ は 抱け(命令形は述語に接続しない)/竹(連濁だけ は複合語
    // 内でのみ生じ、連体修飾の後では連濁しない)の排除(かしだすだけ対策。EOS 未観測語の
    // フォールバックが観測済み だけ→EOS より安い逆転で僅差負けしていた)。
    // はず(筈 は現代ではほぼかな正書。弓の筈 は文語的レア用法)も形式名詞扱い —
    // もっとあるはず が提示層のかな退避で もっとある筈 に繰り上がるのを防ぐ
    // くせ(癖 は逆接の形式名詞用法(やらないくせに)ではかなが正書)も対象 — keepKana の
    // 助詞剥がし(に)+形式名詞照合で やらないくせに の提示層かな退避を防ぐ(2424)
    // もん は 物 の話し言葉(うまいもん/やすいもん)。LM は 門 5199 < もん 5938 で、い形容詞の後に bigram が無いと
    // 門 が勝っていた(うまいもん→うまい門。ユーザ報告 3108)
    // わけ(使えるわけがない)も述語直後はかなが正書(訳 は文語・翻訳の意で残す。3109)
    static let multiClauseFormalNounKanaReadings: Set<String> = ["とき", "こと", "もの", "もん", "ため", "だけ", "はず", "やつ", "くせ", "わけ"]
    static let multiClauseFormalNounKanjiPenalty = 1000
    static let multiClauseFormalNounKanaBonus = 800
    // 形式名詞 ため(ため/為/爲/溜め)の直後に する 活用のかなクラスタ(して/した/してみて 等)は
    // 立たない(ため は に/の/だ か読点に続く)。ためしてみて が かな ため(3867)+curated してみて
    // (床1500)の合成で 試してみて(活用OOV 6400)を undercut し、為してみて/溜めしてみて まで
    // 変種に並んでいた(2784)。ためし(試し)の1ノードは読みが違うので影響しない
    static let multiClauseTameSuruClusterPenalty = 3000
    // curated の名詞(香信: compenser、床 1500)の直後に助詞なしで する/される の付属部(された/した/して 等)が続くのは、
    // その語がサ変名詞(inflection_classes の suru)でない限り非文。派生 更新された(OOV 7200)が 香信(1500)+された の
    // 合成に負けて こうしんされた→香信された になっていた(ユーザ報告 3054)。有する 等 pos サ変の curated は対象外
    // 3000 では 香信+された が 更新された(7200)の直後の変種に残った(差 300 以内)。変種枠からも外す幅にする
    static let multiClauseCuratedNonSuruBeforeSuruClusterPenalty = 6000
    // 同じ読みにサ変名詞があるのに、サ変でない漢字名詞の直後に する/すると… のかなが続く分割への減点(3707)。
    // しんせいすると が 神聖(uni 5913)+すると(接続詞のかな 1500)で 申請する(派生)+と に 94 差で勝っていた(ユーザ報告)。
    // 神聖 は形容動詞で 神聖する は非文。読みに サ変の兄弟(申請)が無い語(メールする/ゲームする)は対象外
    static let multiClauseNonSuruSiblingBeforeSuruClusterPenalty = 3000
    // 単独の名詞の 酸(learningBOX 検査の確認表 4 回め、24 行。3773)。酸が高い/強烈な酸を持つ/生成した酸/ワインの酸 が
    // さん/サン だった(酸 は 1 字の語で 8994、敬称のかな さん は 5051)。敬称の さん は名詞の直後にしか立たないので、
    // 文頭・格助詞や な/た/する の直後・活用形の直後で、後ろが助詞か文末の さん は 酸 に寄せ、かな と サン は下げる
    static let multiClauseStandaloneAcidBonus = 4500
    static let multiClauseStandaloneSanKanaPenalty = 3500
    // に は入れない(3788): さんにあう(敬称の話)が 酸に会う になった。確認表の 酸 の行に 酸に〜 の形は無い
    static let multiClauseStandaloneAcidFollowers: Set<Character> = ["が", "を", "は", "と", "で", "も", "な", "の"]
    // の は入れない(3784): の で終わる名字+さん(庭野さん/大野さん)が 庭の酸/大の酸 になった。ワインの酸 は読みの手掛かりで差し替える
    static let multiClauseStandaloneAcidPrevKana: Set<String> = ["な", "た", "する", "もっとも"]

    static func standaloneAcidAdjustment(node: MultiClauseNode, prevNode: MultiClauseNode?, chars: [Character], n: Int) -> Int {
        guard node.readingID == SID.さん, node.end == n || multiClauseStandaloneAcidFollowers.contains(chars[node.end]) else {
            return 0
        }
        // 敬称そのものの話(さんを付ける/さんをつけて呼ぶ)は対象外(酸をつける になった。3774)
        if node.end + 2 < n, chars[node.end] == "を", chars[node.end + 1] == "つ", chars[node.end + 2] == "け" {
            return 0
        }
        if let prevNode {
            guard prevNode.isInflectionDerived
                || (prevNode.isKanaIdentity
                    && (multiClauseCaseParticleSurfaces.contains(prevNode.surface)
                        || multiClauseStandaloneAcidPrevKana.contains(prevNode.surface))) else {
                return 0
            }
        }
        if node.surface == "酸" {
            return -multiClauseStandaloneAcidBonus
        }
        return node.isKanaIdentity || node.surface == "サン" ? multiClauseStandaloneSanKanaPenalty : 0
    }

    // には の直後に格助詞の が/の は続かない(生育期間中に葉が変色し が 生育期間中にはが変色し、水平に葉が広がり が 水平にはが広がり
    // だった。3773)。に+は と 1 語の には の両方
    // カタカナの名詞+買いに(を が落ちた形。3788、ユーザ報告)。じゃいあんとかいに が ジャイアント会に だった
    // (会 11894+に < 買いに 14138)。買いに で終わるか 行く/来る が続くときだけ(テニス会に出る はそのまま)
    static let multiClauseKatakanaObjectKaiNiBonus = 3000
    // かいに を別に学習しているとき(会に)に足す幅(学習した語の 1500 と 買いに の差を越える)
    static let multiClauseKatakanaObjectKaiNiLearnedExtraBonus = 10000
    // 数量語+おきに(二日おきに/3時間おきに)の おき はかな(3800、ユーザ指定)。ふつかおきに が 二日沖に だった
    // (二日→沖 7295 < 二日→おき 9214)
    static let multiClauseOkiAfterNumericBonus = 2500
    // 八日(ようか)は、意向形の ようか(しようか/食べようか/やめようか)と同じ読み。登録語で安い(1500)ので、
    // しようかかんがえる が し+八日+考える になっていた(3800、ユーザ指定)。日付が来る位置(文頭、月/助詞/あと の後ろ)で
    // ないときは減点する
    static let multiClauseYoukaAfterStemPenalty = 4000
    static let multiClauseYoukaAllowedPrevTails: Set<Character> = [
        "月", "は", "が", "の", "に", "も", "で", "と", "ら", "り", "や", "を", "、", "。", "日", "年", "後"
    ]
    // 意向形(しよう/食べよう/行こう)+か への加点(3800)。八日 を減点しても ヨウ化/八鹿/養家 が し の後ろで勝つので
    // (し+ヨウ化+考える)、正しい区切り(しよう+か+考える)の側を上げる
    static let multiClauseKaAfterVolitionalBonus = 3000
    // 文頭の しよう+か は、上の加点だけでは入力の全体が しようか のとき し+ヨウ化(登録語 1500)に 453 負ける(3805)。
    // 意向形一般の加点を上げると えんのこうか が 縁+退こう+か になるので、文頭の しよう に限って足す
    static let multiClauseKaAfterInitialShiyouExtraBonus = 1000
    // 文頭の しよう+ね/ぜ は する の意向形(3805、ユーザ報告: しようね が 使用ね、しようぜ が 使用ぜ)。使用/仕様 は語の頻度で
    // かなの しよう より安く、終助詞とのつながりでは逆転しない。前に語があるとき(この仕様ね)は触らない
    static let multiClauseFinalParticleAfterShiyouBonus = 3000
    // 終助詞の ね に引用の と/って が続く形(〜しようねといった/〜だねって)への加点(3789、ユーザ報告: しようねといった が
    // 使用寝といった、やろうねといった が やろう寝といった、いこうねといった が 以降寝といった)。寝/根/値+といった のつながりが
    // かなの ね+と より安かった。寝 を下げると 根、根 を下げると 値 が出るので、正しい区切りの側を上げる。2 かな以上の語の直後だけ
    static let multiClauseNeBeforeQuotativeBonus = 3500
    static let multiClauseSayAfterNeToBonus = 1500
    // 地名+か+地名(大阪か京都か/東京か大阪)の か は選択の助詞(3797、ユーザ報告: おおさかかきょうとか が 大阪架橋とか)。
    // 国名+や/と+国名(3762)と同じ形で、2 字以上の地名どうしの間の か に加点する
    static let multiClausePlaceKaPlaceLeadBonus = 2500
    static let multiClausePlaceKaPlaceBonus = 2500
    // 夏 を 1 かな(か/げ)で読むノードは連文節では下げる(3796、ユーザ報告: おおさかか が 大坂夏)。LM は表記だけで数えるので、
    // 大坂→夏(大坂夏の陣 の なつ。点 1548)を音読みの か が借りて 大阪+か(助詞)に勝っていた。抑制語彙に入れると、
    // 単文節の か の候補(seed でユーザが並べた 12 番めの 夏)まで消えるので、連文節のノードだけ下げる。
    // 夏期/夏季/初夏/立夏 は 1 語で辞書にある
    static let multiClauseSingleKanaSummerPenalty = 6000
    // 動詞の終止形+からー(使うからー/行くからー)は 理由の から を伸ばした言い方(3793、ユーザ報告: つかうからー が 使うカラー)。
    // カラー は辞書の点が 979 と安い。文末で動詞の直後のときだけ、カラー を下げ かなの からー を上げる。
    // 形容詞の直後(赤いカラー)と文の途中(このカラーが好き)は変えない
    // 名詞+入り+の(そば粉入りの/牛乳入りの)の 入り への加点(3793、ユーザ報告: そばこいりの が そば粉+入野(姓・地名)。
    // 入り+の は 入野 に 200 ほど負けていた)。漢字・カタカナの語の直後で、後ろが の のときだけ(入野さん はそのまま)
    static let multiClauseIriNoAfterNounBonus = 2500
    static let multiClauseKaraLongAfterVerbPenalty = 6000
    static let multiClauseKaraLongAfterVerbBonus = 5000
    // 敬称の さん の直後の なくなって/なくなった は 亡くなる(3791、ユーザ指定: さんなくなって は断片で打つことを考えて
    // さん亡くなって を先頭に。無くなって/なくなって が先だった)
    static let multiClauseNakunaruAfterSanBonus = 3000
    static let multiClauseNakunaruAfterInitialSanBonus = 7500
    // カタカナの名詞+や+さん(カレー屋さん/クリーニング屋さん)の や は 屋(3791、ユーザ報告: かれーやさん が カレー爺さん。
    // 爺 の誤った読み や は抑制したが、残りは カレー+や(かな)+さん だった。ケーキ屋/パン屋 のように 1 語で辞書にある語は元から 屋)
    static let multiClauseKatakanaShopYaBonus = 3000
    // 述語+の+だし(いるのだし/あるのだし)は のだ+し。の→山車/出汁/出し の連接が安く 居るの山車 になっていた(3791、ユーザ報告)。
    // 述語(活用形・辞書形、かなの動詞)+の の直後の名詞 だし を下げる。名詞+の+だし(祭りの山車/鰹の出汁)はそのまま。
    // のだし を登録語にする案は、鰹のだし/祭りのだし が全部かなになったので採らない
    static let multiClauseDashiNounAfterPredicateNoPenalty = 5000
    static let multiClauseNeAfterVolitionalExtraBonus = 4000
    static let multiClauseQuotativeTteAfterNeBonus = 5000
    static func multiClauseTokuContractionFollows(_ chars: [Character], _ index: Int, _ n: Int) -> Bool {
        guard index < n else { return false }
        if chars[index] == "け" || chars[index] == "く" || chars[index] == "こ" { return true }
        return chars[index] == "い" && index + 1 < n && (chars[index + 1] == "た" || chars[index + 1] == "て")
    }
    static let multiClauseVolitionalOColumn: Set<Character> = ["こ", "ご", "そ", "と", "の", "ぼ", "も", "ろ", "お"]
    // 形容詞の終止・連体形(〜い)や連体詞(こんな/そんな/同じ)の直後の 目(め)への加点(3791、ユーザ案)。
    // いたいめにあった が 遺体目に遭った だった(遺体 5704 < 痛い 7302)。名詞+目(遺体目)より 形容詞+目(痛い目/ひどい目/つらい目/
    // 赤い目)のほうがふつうの形なので、個別の組でなく形で上げる
    static let multiClauseAdjectiveBeforeMeBonus = 2500
    // 数+助数詞(2本/1つ。活用派生と同じ定額 7200 のノード)の直後の 目(序数)への加点(2026-11-30)。にほんめのびーる が 日本目のビール、
    // ひとつめのかど が 人爪の角 だった。助数詞→目 は 日本→目 と同じ +4678 で、数のノードの定額が 日本(3039)より 4161 高いぶん負けていた。
    // 後ろが助詞か文末のときだけ(にほんめいし の 名刺 を跨がない)。前の語は 数+助数詞 だけでできた語(isOrdinalCounterBeforeMe)。
    // 越える差: 日本目のビール 4161(の まで 8423 対 12584)、人爪の角 679(全体 18672 対 19351)。
    // 越えてはいけない側: にほんめも は 日本メモ のまま(5000 で 2本目+も は も まで 9704 と 日本メモ の めも まで 9719 にほぼ並び、
    // 文末を足して 全体 11631 の 日本メモ が勝つ。この先の幅は 2本目も に倒れうる)。なんかめ/なにかめ/いっしょめ は前の語の条件で、
    // め+が(にほんめがね の 眼鏡)は後ろの字の条件で外れる
    static let multiClauseOrdinalCounterBeforeMeBonus = 5000
    // 序数の 目 の後ろに続いてよい語(4272、ユーザ報告)。ひとつめしかよめなかった が 人爪しか読めなかった、ひとつめがよめない が
    // 人爪が読めない だった(に/を/で/は/も/の だけを見ていた)。眼鏡(めがね)、メダカ/メダル/メダイ、目立つ/目立て/目立ち は除く
    static let multiClauseOrdinalMeFollowerPrefixes = [
        "しか", "だけ", "まで", "から", "より", "が", "と", "へ", "だ", "です", "って", "なの", "なら", "くらい", "ぐらい", "ばかり", "さえ", "すら", "かな", "かも"
    ]
    static let multiClauseOrdinalTsuMeExtraBonus = 3000
    static let multiClauseOrdinalMeBlockedFollowerPrefixes = ["がね", "だか", "だる", "だい", "だつ", "だて", "だち", "だま"]
    // 形容詞・連体詞+目+に の後ろの 遭う/遭った への加点(連語表の 〜に遭う と同じ 3000)
    static let multiClauseAdjectiveMeNiAuBonus = 3000
    // 序数(数+助数詞+目)+に の後ろの 会う/会った への加点(3792、ユーザ指定)。にかいめにあう が 2回目に合う、
    // さんにんめにあった が 三人目にあった だった。2回目に会う/3人目に会った/三日目に会う がふつうの読み
    static let multiClauseOrdinalNiAuBonus = 3000
    static let multiClauseOrdinalHeadCharacters: Set<Character> = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "何", "数"]
    static let multiClauseAdnominalBeforeMeSurfaces: Set<String> = ["こんな", "そんな", "あんな", "どんな", "同じ", "おなじ"]
    static let multiClauseAdjectiveBeforeMeFollowers: Set<Character> = ["に", "を", "で", "は", "も", "の"]
    static let multiClauseAdnominalBeforeMeSurfacesID = MultiClauseIDSet(multiClauseAdnominalBeforeMeSurfaces)
    static let multiClauseNiWaBeforeCaseParticlePenalty = 6000
    // 名詞+の+は+な で文が終わる分割(さくらのはな が 桜のはな、にわのはな が 庭野はな だった。3784、ユーザ指定)。
    // 文末の は+な(終助詞)が 花(の→花+文末)より 840 安かった。〜のはな、と言いさす形はまれで、の+花/鼻 のほうがふつう
    static let multiClauseNoWaSentenceFinalNaPenalty = 2500
    // 過去の連体形+と+し で文が終わる・です/も が続く分割(登録された年です が 登録されたとしです、ビン詰めした年も が
    // ビン詰めしたとしも だった。3773)。〜したとして/したとしても/したとしたら は し の後ろが て/た なので対象外
    static let multiClausePastAttributiveToShiSplitPenalty = 2600
    // 同じ区間が丸ごと 1 つの用言の活用形なのに、サ変でない漢字名詞+する の付属部のかな に分ける経路への減点(3768)。
    // はなしたい が 花(5287)+したい(かな 1500)で 話したい(派生 7200)に勝っていた(ユーザ報告)。花する は非文
    static let multiClauseNonSuruNounBeforeSuruClusterOverDerivedPenalty = 3000
    // サ変名詞の直後の 後(ご)。受諾後/終了後/確認後 は最も生産的な接尾で、語(ご) は 国名+語 以外では立たない。
    // 後(ご) の床免除(multiClauseRareReadingFloorExemptSurfacesByReading)だけでは 語→EOS 2114 < 後→EOS 2716 の文末統計で 46 差負ける(3054)
    static let multiClauseSuruNounGoSuffixBonus = 1000
    // 文の途中の から の直後の 手(袖口から手を入れる)。から の前の名詞と から の連接が LM に無いと、名詞+空手 に 700 ほど負けていた
    // (そでぐちからてをいれる が 袖口空手を入れる、みやつぐちからてをいれる が 身八つ口空手を入れる。窓から手を出す は出ていた)。
    // 文の頭の からて(からてをならう)は対象外(組の加点の表に入れると から手を習う になった)。3875、ユーザ指定
    static let multiClauseHandAfterMidSentenceKaraBonus = 1200
    // た/だ で終わる活用した形(移動させた/読んだ)の直後の、読み り の 1 字の漢字。〜たり/〜だり は助詞の たり がほとんどで、
    // 人名の 李 や 利/吏 が続くことはまず無い(にいどうさせたり が に移動させた李。移動させた+李 が 移動+させたり より 2800 安かった)。
    // 見た李さん のような文は候補から選べる。3880、ユーザ指定
    static let multiClauseSingleKanjiRiAfterPastFormPenalty = 6000
    // 人数の直後の いた は 居る の過去形で、板 が続くことはまず無い(ひとりいた が 一人板、1人板、一人いた、火取り板。
    // ふたりいた/さんにんいた/こどもがひとりいた も 板 だった)。3885、ユーザ指定
    static let multiClauseBoardAfterHeadcountPenalty = 6000
    // サ変名詞の直後の 時(じ)。再建時/更新時/変更時(3870)
    static let multiClauseSuruNounJiSuffixBonus = 1500
    // ラテン文字の語の直後の 側(がわ)の加点(iOS側。が+倭 との差 850 を越え、の が続く形でも勝つ幅。3865)
    static let multiClauseLatinWordSideSuffixBonus = 3000
    // 日・週・月・年を指す語+か+同じ仲間の語(明日か明後日/今日か明日/今週か来週)の 2 つめへの加点。
    // あしたかあさってに が アシタカ+明後日に、きょうかあした が 強化+明日、こんしゅうからいしゅう が 今週から+異臭 だった(3866、ユーザ指定)
    static let multiClauseRelativeDayAlternativeBonus = 8000
    static let multiClauseRelativeDayWords: Set<String> = [
        "一昨日", "昨日", "今日", "明日", "明後日", "明々後日",
        "先々週", "先週", "今週", "来週", "再来週",
        "先々月", "先月", "今月", "来月", "再来月",
        "一昨年", "去年", "昨年", "今年", "来年", "再来年",
        "月曜", "火曜", "水曜", "木曜", "金曜", "土曜", "日曜",
        "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日", "日曜日",
    ]
    // 助詞 1 字が動詞の頭を食う分割の是正(2797)。かいさつとおって が 改札と+追って(と→追っ の bigram 6040 が
    // 活用 OOV を 4500 に下げる)になり、1 動詞の 通って(改札→通っ の bigram 無し=7200)が負けていた。
    // 「助詞 1 字+活用派生」の遷移で、同じ読み幅を覆う活用派生ノード(通って)が存在し、その語幹 unigram
    // (通っ 5563)が分割側の語幹(追っ 6057)以下+マージンなら分割側に減点する。駅に会った(会っ≪似合っ)の
    // ように分割側の語幹が優勢な正当分割には発火しない。
    static let multiClauseParticleSwallowedVerbHeadParticles: Set<String> = ["と", "に", "が", "は", "を", "で", "も", "へ"]
    // 述語(活用派生)の直後に続く「の+助動詞/助詞」「ん+だ」の読み(かいてない+のだ/のに/ので…)。この読みの位置に
    // 学習語彙・追加語彙の漢字の名詞(のだ→野田)が curated の床で入ると、かいてないのだ→書いてない野田 になる(ユーザ報告 3687)。
    // 述語の直後では のだ 等の付属語の連なりが本筋なので、curated の漢字名詞を一律に下げる。学習そのものは残る(単文節の のだ では先頭)
    static let multiClausePredicateFollowingFunctionReadings: Set<String> = [
        "のだ", "のに", "ので", "のは", "のが", "のを", "のも", "のか", "のよ", "のね", "のです", "のでした", "のだろう", "のでしょう",
        "んだ", "んで", "んです", "んでした", "んだろう", "んでしょう"
    ]
    static let multiClausePredicateFollowingFunctionReadingsID = MultiClauseIDSet(multiClausePredicateFollowingFunctionReadings)
    static let multiClausePredicateFollowingCuratedNounPenalty = 6000
    // 裸の 1 字助詞(も/は/が…)の直後の の+終助詞クラスタ(も+のよね)の減点(適用箇所のコメント参照。3617)
    static let multiClauseNoClusterAfterBareParticlePenalty = 8000
    // 丁寧の終止(です/ます/でした/ました)の直後に、読み 1 字・漢字 1 字の語(具/愚/巣…)が助詞なしで続く減点(適用箇所のコメント参照。3630)
    static let multiClauseSingleKanjiAfterPoliteEndingPenalty = 3000
    static let multiClausePoliteEndingSuffixes: [String] = ["でした", "ました", "です", "ます"]
    // かなで書く言葉のうち、漢字を常に下げる仲間(副詞/接続詞/補助/指示語)を持つ読みか。形式名詞(述語の直後だけ)と
    // 副詞(漢字も残す)は含めない(適用箇所のコメント参照。3630)
    static func isKanaSpellingAlwaysKanaReading(_ reading: String) -> Bool {
        guard let entries = KanaSpellingTable.categoryByReadingAndSurface[reading] else {
            return false
        }
        return entries.values.contains { $0 != .formalNoun && $0 != .adverbKanaFirst }
    }
    static let multiClauseParticleSwallowedVerbHeadStemMargin = 500
    static let multiClauseParticleSwallowedVerbHeadPenalty = 2500
    // 名詞の直後に、格助詞 に を頭に飲み込んだ述語(似る/担う)が助詞なしで続く減点(3693、learningBOX 検査)。
    // ミルクティーにあいます→ミルクティー似合います、ワインにとって→ワイン似とって、気候になっています→気候担っています。
    // 似る は に/と を、担う は を を取るので、名詞+似〜/担〜 の無助詞は非文。文頭(にあいます→似合います)と
    // 名詞接尾の 似(母親似)は述語でないので対象外。逃げる/握る 等は 犯人逃げた のような が の省略があるので入れない
    // 荷 は 担う の異体(荷う/荷なう)。担 を減点したら 気候荷っています に流れた
    // 煮 は 煮付ける/煮込む。名詞+煮付けたい は を の省略より に+付けたい が普通(マダムにつけたい→マダム煮付けたい。ユーザ報告 3695)
    static let multiClauseNiSwallowingVerbHeads: Set<Character> = ["似", "担", "荷", "煮"]
    static let multiClauseNiSwallowingVerbHeadPenalty = 2000
    // 文頭の 担う/荷う(になっています)の減点(4058)。かな になって+います に負ける幅
    static let multiClauseNinauAtSentenceStartPenalty = 3000
    // て/で の直後の 増す/増し(になって増す)の減点。丁寧の ます(かな)に替える幅
    static let multiClauseMasuAfterTeFormPenalty = 4000
    // て形の直後の 他国 の加点(専念してたコクを→専念して他国を)。てた+コク の経路との差を越える幅
    static let multiClauseTakokuAfterTeFormBonus = 3000
    // 漢字の語+しょうがない の区切りで、その語の読み+しょう が辞書の語(損傷/外傷)なら しょうがない を下げる。そんしょうがない が
    // 損+しょうがない、がいしょうがない が 買い+しょうがない だった(4066、ユーザ報告)。かなの後(嫌でしょうがない/眠くてしょうがない)と、
    // 読み+しょう が語にならない語(以上+しょうがない)は変えない
    static let multiClauseShougaAfterShouCompoundPenalty = 4000
    // 補助動詞 ておく(2798)。さくじょしておきながら が 削除して置きながら になっていた: 補助動詞は
    // かなが正書だが、b2 の供給は「かなが第1候補のときだけ」のため かな おきながら ノード自体が無く、
    // 置き/擱き/於き しか立たなかった。おく に脱活用できる読みは かなも供給し、て/で 直後の
    // 漢字 置/擱/於 頭を減点する。本動詞(本を置く=を の後)には触れない
    // 文頭のかな助詞 で(2798): でないようにした が で(2597)+ない(bigram 2889)=5486 で、1 動詞の 出ない
    // (活用OOV 7200)に勝っていた(で+ない を減点したら で+内容 に流れたので、で 自体を減点する)。
    // 格助詞 で は名詞の後にしか立たず、文頭で で 始まりの活用派生(出ない/出た/できない/でかい)が立つときは
    // その語の頭とみるのが自然。名詞+でない(そうでない/学生でないと)や でも/では/です には触れない
    static let multiClauseSentenceInitialDeParticlePenalty = 3000
    // 文頭の かな助詞 と+かな し(2800): としによる が と(2099)+し(bigram 873)+による で 都市/年+による に勝っていた。
    // 文頭で と し と続く助詞列は日本語として立たない(として/としても は curated の1ノード、しない/して は
    // 1ノードなので対象外)。文中の 〜を目標とし、 には触れない(文頭限定)
    static let multiClauseSentenceInitialToShiPenalty = 3000
    // 人(ひと)の直後の 以内/以上/以下/未満(2814): 人→以内 の bigram 3835 は「3人以内」(にん)の統計で、
    // 人(ひと)の後に範囲接尾は立たない。いれているひといないかなあ が 入れている人以内かなあ になっていた
    // (人+いない は派生 OOV 7200+単漢字名詞→動詞 600)。予算以内/期限以内 等の名詞+接尾には触れない(ひと 限定)
    static let multiClauseRangeSuffixSurfaces: Set<String> = ["以内", "以上", "以下", "未満"]
    static let multiClauseRangeSuffixAfterHitoPenalty = 5000
    // 格助詞 に/と の直後のかな であっても(curated、コピュラ)は 出会っても(動詞)の場面(友達に出会っても)なので減点(2818)
    static let multiClauseDeattemoAfterCaseParticlePenalty = 7000
    // 当為の べき/べし/べく(2798): ふむべき が 踏む+冪 になっていた。述語(辞書形/活用派生)直後の
    // べき は助動詞でかなが正書。漢字表記(冪/可き)を減点
    static let multiClauseBekiReadings: Set<String> = ["べき", "べし", "べく", "べきだ", "べきです"]
    static let multiClauseBekiKanjiPenalty = 3000
    static let multiClauseOkuKanjiHeads: Set<Character> = ["置", "擱", "於"]
    static let multiClauseOkuAuxiliaryKanjiPenalty = 2500
    // 格助詞 に/と の直後の にる 系は 似る(〜に似ている/〜と似ています)。辞書 rank は 煮る が先で
    // 活用派生は両方 OOV 定額のため列挙順で 煮ている が勝っていた(2878、抜き取り検査 10 件)。
    // 本動詞の 煮る は を を取る(野菜を煮る)ので に/と 直後に限れば巻き込まない
    static let multiClauseResembleAfterParticleBonus = 800
    // を の直後の にる 系は 煮る(野菜を煮て/魚を煮た)。基底 seed を 似る 先頭にした(3460)ので、似た(辞書語)が
    // 煮た より 1200 安い分を割る幅。似る は を を取らない(〜に/と似る)ので大きめでも巻き込まない
    static let multiClauseSimmerAfterWoBonus = 2500
    // 受け身・尊敬の される が付かない サ変名詞+される の減点(3483。表は nonPassivizableSuruNouns)
    static let multiClauseNonPassivizableSuruPenalty = 4000
    // 国名+籍 の加点(3485)。〜国(米国/英国/外国)とカタカナ(フランス)は形で、それ以外の国・地域名はこの表で見る
    static let multiClauseNationalityPrefixSurfaces: Set<String> = ["日本", "台湾", "香港", "朝鮮", "中華民国"]
    static let multiClauseNationalitySuffixBonus = 4000
    // 国名でないカタカナの語+席(テーブル席/カウンター席/ソファー席)。籍 の加点が国名に限らずカタカナの語の全部に掛かっていて、
    // テイブル籍の だった(4260、ユーザ報告)。籍 の加点を国名だけにすると 関野(せきの、姓)が 席+の を飲み込むので、席 に加点する
    // 関野 との差は 60 ほど。大きくすると、連語で立つ 咳(コロナ咳が出る)まで 席 になる
    static let multiClauseSeatAfterKatakanaBonus = 1500
    // 列挙の といった(A、B といった C)。かな 4 字の素通り(28000)しかノードが無く、
    // と+行った/言った(7099)に勝てない。引用の と+言った(述語直後)以外はかなにクランプする
    // (2878、抜き取り検査 8 件)
    static let multiClauseEnumerationToIttaKanaCost = 2500

    static func isEnumerationToIttaKanaNode(surface: String, reading: String) -> Bool {
        reading == "といった" && surface == reading
    }

    // 列挙の といった は後ろに名詞が来る(A、B といった C)。のに/けど/から/よ 等が続くなら述語の 言った
    // (といったのに→と言ったのに)なので、文頭のクランプを掛けない(ユーザ指定 3459)
    static let multiClauseToIttaPredicateFollowers: [String] = [
        "のに", "のか", "のだ", "のです", "んだ", "んです", "けど", "けれど", "から", "ので", "でしょ", "だろ",
        "じゃ", "よ", "ね", "な", "か", "し", "が", "って", "ら"
    ]

    static func isToIttaFollowedByPredicateTail(chars: [Character], from start: Int, n: Int) -> Bool {
        guard start < n else {
            return false
        }
        let rest = String(chars[start..<n])
        return multiClauseToIttaPredicateFollowers.contains { rest.hasPrefix($0) }
    }

    // 補助動詞 おる の活用読み(2877、抜き取り検査で 39 件)。「乾燥しており」が 乾燥して折り に
    // なっていた。ておく と同型で、て/で の直後の おる 系はかなが正書(〜ており/〜ておりました)。
    // 本動詞の 折る/織る は を の後(紙を折る)に立つので、て/で 直後に限れば巻き込まない。
    // 行ベースの開いた判定にすると 降りた/折り曲げる まで巻き込む(おり+た、おり+まげる)ため、
    // 接続を閉じた集合で持つ
    static let multiClauseOruAuxiliaryReadings: Set<String> = [
        "おり", "おる", "おれ", "おら",
        "おります", "おりました", "おりまして", "おりません", "おりませんでした",
        "おりましょう", "おりましたら", "おりますが", "おりますね", "おりますよ",
        "おれば", "おらず", "おらぬ", "おらん", "おらない", "おらなかった"
    ]

    // て/で を取り込んで 1 ノードになった補助動詞(ており→手織り)。述語の連用形の直後に
    // 名詞 手織り は立たない
    static let multiClauseTeOruAuxiliaryReadings: Set<String> = Set(
        multiClauseOruAuxiliaryReadings.flatMap { ["て" + $0, "で" + $0] }
    )

    static func isOruAuxiliaryReading(_ reading: String) -> Bool {
        multiClauseOruAuxiliaryReadings.contains(reading)
    }

    static func isOkuAuxiliaryReading(_ reading: String) -> Bool {
        isTeAuxiliaryReading(reading, base: "おく")
    }

    // 補助動詞(ておく/ておる)の活用読みか。活用ルール表は 連用形 単独(おき/おり)を
    // 持たない(ます形などの接続込みでしか登録されていない)ので、語幹+行 で直接判定する。
    // 「おり」が判定できないと 乾燥しており の減点が効かなかった(2877)
    static func isTeAuxiliaryReading(_ reading: String, base: String) -> Bool {
        guard let baseLast = base.last, let row = multiClauseAuxiliaryConjugationRows[baseLast] else {
            return false
        }
        let stem = base.dropLast()
        guard reading.hasPrefix(stem), reading.count >= base.count else { return false }
        let head = reading[reading.index(reading.startIndex, offsetBy: stem.count)]
        return row.contains(head)
    }

    // 五段活用の語尾行(+音便)。おる 側は上の閉じた列挙で判定するのでここは か行だけ
    static let multiClauseAuxiliaryConjugationRows: [Character: Set<Character>] = [
        "く": ["か", "き", "く", "け", "こ", "い"]
    ]

    static let multiClauseSuruClusterKanaPrefixes: [String] = [
        "して", "した", "する", "しな", "しま", "しよ", "しろ", "しちゃ", "しと", "でき"
    ]
    // 残りの読み列が する/される/させる の付属部で始まるか(切り方に依らない判定。3067。させ は 3660 で追加: 仕様させて)
    static func readingStartsWithSuruCluster(_ rest: String) -> Bool {
        rest.hasPrefix("され") || rest.hasPrefix("させ") || multiClauseSuruClusterKanaPrefixes.contains(where: { rest.hasPrefix($0) })
    }
    // 形式名詞と同形の実質名詞(時は金なり/事の起こり/事あるごとに)。文頭に立つ とき/こと は
    // 「時間という概念」「事柄」そのものを指す実質名詞なので漢字が正書(ユーザー方針)。
    // 述語直後(〜したとき/〜すること)は上の逆向きペナルティでかなを優先しており、
    // 文頭限定なので衝突しない。値は seed 順ボーナス(とき800)を上回る必要がある(2459)
    static let multiClauseSubstantiveNounReadings: Set<String> = ["とき", "こと"]
    static let multiClauseSubstantiveNounKanaPenalty = 1500
    // 〜ったん を丸ごと1語とする名詞(脱炭/韃靼/達陀 等)は、直後が だろう/だろ/でしょう の
    // ときはコピュラ過去+準体助詞の分割(だった+ん)に道を譲る。「いつだったんだろう」が
    // いつ脱炭だろう に化けるのを防ぐ。文脈条件があるので 一旦(いったん)等の正当な語は無傷。
    // 脱炭 の読み だったん 自体 Sudachi の疑わしい収穫(通常は だつたん)(2461)
    static let multiClauseTanContractionSplitPenalty = 8000
    // 文頭のカ変(来た/来て)は同形の一段(着た/着て)より頻度が高い。どちらも LM 未収録の活用派生
    // (同点)で、活用ルールの定義順ではカ変が最後なので タイブレークで 着た が勝っていた
    // (きたんだが→着たんだが)。文頭限定なので 服を着て(を の直後)には影響しない(2504)
    static let multiClauseSentenceInitialKuruBonus = 800
    // seed で供給した表層のうち、語LM unigram が安すぎて連文節を歪めるものの床(読み→表層→コスト)。
    // 等 は読み など の word_cost が無いため床上げが効かず、unigram 4051 で これなど→これ等 /
    // などという→等という を作っていた。単文節では2番目に出したいので供給は残し、連文節だけ
    // 重くする(2508)
    static let multiClauseSeedSupplyCostFloors: [String: [String: Int]] = [
        "など": ["等": 9000],
        // サラ(人名)は Wikipedia LM バイアスで uni5852 と 皿(6338)より安く、
        // 白いサラ/サラの上 を作る。皿の実効コスト(6838)の直上へ(2642)
        "さら": ["サラ": 6950]
    ]
    // 比較の ほうが(方が)は連体形(買った/早い/する)・の・な の直後にしか立たない。curated の
    // ほうが(床1500)が名詞の直後にも立てると、方(かた)+ほうが が 片方+が に勝つ
    // (かたほうが→方ほうが。実機のみ=テストは misc を読まない。2514)
    static let multiClauseHougaAfterNonPredicatePenalty = 4000
    // 1字かな素通りノードが1字かなノードに続くときの減点(バブル連鎖の遮断。2642)
    static let multiClauseKanaMoraChainPenalty = 4000
    // て/で/ても/でも の直後の いる系(いない/いる/いた…)はかなが正書(かけてもいない)。居ない/射ない/以内 の漢字表層が
    // 変種枠(3)を食い、欠けてもいない(先頭文節の変種)が入れなかった(ユーザ報告 3086)。射ない は日常でほぼ言わない
    // も/は も含める(誰もいない/彼はいない)。かけてもいない の経路は かけ+て+も+いない と割れ、prev は も になる
    static let multiClauseTeFormConjunctiveReadings: Set<String> = ["て", "で", "ても", "でも", "ては", "では", "も", "は"]
    static let multiClauseIruAuxiliaryReadings: Set<String> = ["いない", "いる", "いた", "いて", "います", "いません", "いなかった", "いれば", "いよう"]
    static let multiClauseIruAuxiliaryKanjiAfterTePenalty = 2500
    // かな語幹の識別ノード かけ(名詞 かけ の LM unigram が安く、BOS 直後 4903 で 欠け 7582/掛け 7852 を
    // 大差で下す)を、目的語の格助詞(を/に/へ)直後以外で減点する。かけてもいない/もかけてるね/かけてるやつも
    // のかなが 欠けて/賭けて/書けて/描けて より前に立っていた(ユーザ指定 3091)。電話をかける/声をかけて/
    // 時間をかけて はかなが正書なので を 直後は対象外(bigram を→かけ が既に安く、そのまま勝つ)。
    // 助詞無しの名詞直後(でんわかけて)も対象外(文頭か、かな識別の助詞直後に限る)
    static let multiClauseKanaVerbStemDemotedReadings: Set<String> = ["かけ"]
    // 文頭の副助詞 のみ と裸の連体助詞 の は非文。のみはじめ が のみ(4322)+始め、次いで の(BOS 2135)+実+始め で
    // 飲み(派生 8469)+始め に勝ち、飲み始め が候補から消えていた(ユーザ報告 3119)。格助詞の文頭減点(3500、辞書語の
    // 跨ぎが条件)では届かないので別枠。ばかり/しか 等は入れない(ばかりだから のような文中からの打ち始めが実用で、
    // 既存テストも かな先頭を期待)。のに/ので/のは は curated の 1 ノードで対象外
    // て は入れない: てもある/てもいい/てから のような断片をよく打つ(3654 で入れて てもある が 手もある になった)
    static let multiClauseBOSAdverbialParticleReadings: Set<String> = ["のみ", "の"]
    static let multiClauseBOSAdverbialParticlePenalty = 5000
    // 行き先の格助詞 に/へ の直後の いく 族は本動詞の 行く が正書。LM は いく→予定 3361 を持ち 行く→予定 は未観測で、
    // ごごにいくよてい が 午後にいく予定 になっていた(ユーザ報告 3119)。〜ていく(補助動詞)は prev が て なので対象外
    static let multiClauseKanaIkuAfterDestinationParticleReadings: Set<String> = [
        "いく", "いった", "いって", "いき", "いこう", "いかない", "いける", "いけば", "いきます", "いきたい"
    ]
    static let multiClauseKanaIkuAfterDestinationParticlePenalty = 1500
    // 否定の ん(経ん/歴ん/食べん)で終わる活用派生の直後に格助詞・係助詞(に/を/へ/が/は)は続かない。派生コストは
    // 一律 5000 で 変(5277+500)より安く、たかさがへんになる が 高さが経んになる と 173 差の拮抗になっていた
    // (実機では逆転。ユーザ報告 3120)。飲ん+で(音便)は で なので対象外
    static let multiClauseNegativeNDerivedBeforeCaseParticlePenalty = 2500
    // 上の「直後」は 1 字の助詞ノードとは限らない。curated の になる が 1 ノードで立つと 経ん+になる になり
    // 減点を素通りしていた(たかさがへんになる。実機のみ=テストは misc を読まない。3122)。読みの先頭で見る
    static let multiClauseNegativeNFollowingParticleHeads: Set<Character> = ["に", "を", "へ", "が", "は"]
    static let multiClauseKanaVerbStemDemotedPenalty = 3500
    // 述語(辞書形/活用派生)の直後の引用・伝聞の って(違うって/行くって/食べたって)。LM に 違う→って が無く
    // unigram+backoff の約 6000 になり、血+が+売って(1303+1500)の断片連鎖に 2800 差で負けていた(ちがうってのが→血が売ってのが。3086)
    static let multiClauseQuotativeTteAfterPredicateCost = 1500
    // バブル遮断の対象外にする機能モーラ(助動詞・活用断片・接続の1字かな)。
    // 助詞・終助詞・名詞化は既存セットで除外済みなので、ここはそれ以外の文法1字
    // の は CaseParticleSurfaces に意図的に入っていない(名詞化は のが/のは 側)ため明記
    static let multiClauseFunctionalSingleKanaSurfaces: Set<String> = [
        "た", "だ", "か", "ん", "う", "て", "で", "ば", "ず", "ぬ",
        "れ", "せ", "き", "し", "え", "さ", "そ", "の"
    ]
    // 動詞て形直後の短い(≤2かな)カタカナ化ノードの減点(〜てるね→〜てルネ 対策。2642)
    static let multiClauseTeKatakanaShortNounPenalty = 6000
    // っぽい族(名詞接尾のかな正書)。連文節の常設ノード+名詞直後のコストクランプ対象(2650)
    static let multiClausePpoiFamilySurfaces: Set<String> = [
        "っぽい", "っぽく", "っぽくて", "っぽかった", "っぽくない", "っぽくなくて",
        "っぽければ", "っぽくなる", "っぽくなった", "っぽくなって", "っぽさ"
    ]
    static let multiClausePpoiAfterNounCost = 2200

    // 命令形(え段)+格助詞 込みの活用供給ノードの減点(嗅げに 対策。2644)。
    // と(引用: 読めと言った)は文法的なので含めない
    static let multiClauseImperativeBannedTailParticles: Set<Character> = ["に", "を", "が", "は", "へ", "も"]
    static let multiClauseERowKanaCharacters: Set<Character> = [
        "え", "け", "げ", "せ", "ぜ", "て", "で", "ね", "へ", "べ", "ぺ", "め", "れ"
    ]
    static let multiClauseImperativeParticlePenalty = 3000
    // 命令形の直後に来ない断定の だ/です(引用の だと/だって は含めない。4253)
    static let multiClauseCopulaSurfaces: Set<String> = [
        "だ", "だった", "だろう", "だろ", "だから", "だし", "だな", "だね", "だよ", "だよね", "です", "でした", "でしょう", "でしょ", "ですか", "ですね", "ですよ"
    ]
    // 指示語+って(それって/これって)を 剃れって/反れって(命令形+引用 って)の 1 ノードにしない(3568)
    static let multiClauseDemonstrativeTteReadings: Set<String> = ["それって", "これって", "あれって", "どれって"]
    // 終止形動詞の直後の 着る 活用形(着なくなる)。気 と取り違える(3566)
    static let multiClauseKiruAfterDictionaryFormVerbPenalty = 3000
    static let multiClauseKiAfterDictionaryFormVerbBonus = 1500
    // 名詞の直後の かな せい(所為)は非文(〜のせい と の が要る)。ヴェトナムせい が ヴェトナム製 を抜いていた(ユーザ報告 3269)
    static let multiClauseKanaSeiAfterNounPenalty = 2000
    // かなで書く言葉(KanaSpellingTable)を抑制しないときの、漢字表記ノードへの減点(かな を先に出す。3404)
    static let multiClauseKanaSpellingKanaFirstPenalty = 1500
    // 副詞(漢字も残す)を抑制しないとき、かな識別を同じ読みの漢字の unigram のすぐ上に置く余白(3552)。漢字側は下げない
    static let multiClauseKanaSpellingKanaFirstMargin = 200
    // 副詞(漢字も残す)のかなが LM に無いときの、連文節でのかなの置き場(読み→同じ読みの漢字の unigram からの差。負=上。3634-3636)。
    // ひさしぶり(久しぶり のみ収録)は漢字の 200 上=先頭、とうぶん(当分 のみ収録)は 50 下=当分の間 の次(ユーザ指定)。
    // 50 なのは、seed に並ぶ兄弟(糖分/等分)の変種が seed 順の刻み(multiClauseSeedOrderVariantStep 100)で並び、100 だと同点で後ろに回るため。
    // 表に無い読みは触らない(一律にかな先頭にすると とうぶんのあいだ が とうぶんの間 になった)
    static let multiClauseKanaSpellingNoUnigramKanaOffsetByReading: [String: Int] = ["ひさしぶり": -200, "とうぶん": 50]
    // 同じ減点を当てる かな 1 語(名詞の直後には単独で来ない接尾辞の読み)。こう は 港/工/高 の接尾で、七類こう/日本こう が
    // 七類港/日本港 を抜いていた(かな こう 4590 < 港 5079、地名→港 の bigram が無い。ユーザ報告 3397)
    static let multiClauseKanaSuffixAfterNounSurfaces: Set<String> = ["せい", "こう", "ばし"]
    // 名詞(漢字・カタカナ)の直後の接尾辞への加点。港 は地名の後ろに付く生産的な接尾辞だが、珍しい地名(七類 wc10000)では
    // 地名→港 の bigram が無く、し+散る+以降 のような分割に 404 差で負けていた(しちるいこう、ユーザ報告 3397)
    // 員 も同じ(げんこうゆそういんが が 原稿輸送因果、かんぱんいんに が 乾板韻に だった。4127)
    // 橋(4215): 地名+ばし(永代橋/塩浜橋)。加点は読み ばし のときだけ(読み はし の 橋 は対象外。transitionCost 側で読みを見る)
    static let multiClauseNounSuffixAfterNounBonusSurfaces: Set<String> = ["港", "員", "橋"]
    static let multiClauseNounSuffixAfterNounBonus = 1500
    // 述語の直後の人名(姓/名)で、読みが助詞で終わり、助詞を除いた読みに人名でない辞書語が立つもの(八束=やつ+か)。
    // 述語の連体形の後ろは普通の名詞(やつ/こと/もの)+助詞が自然で、人名が助詞を飲み込んだ形に 263 差で負けていた
    // (しゃべれるやつか→しゃべれる八束。ユーザ報告 3440)
    static let multiClausePersonNameSwallowedParticleTails: Set<Character> = Set("かがはもをにでとのや")
    static let multiClausePersonNameSwallowingParticlePenalty = 1500
    // 人名の直後に助詞なしで続く ください(大栗ください)の減点(適用箇所のコメント参照。3632)
    static let multiClauseKudasaiAfterPersonNamePenalty = 3000
    static let multiClauseKudasaiReadings: Set<String> = ["ください", "くださいませ", "くださいな"]
    static let multiClauseKudasaiReadingsID = MultiClauseIDSet(multiClauseKudasaiReadings)
    // 地名(place_names)の直後の りょう→領 の加点(適用箇所のコメント参照。3633)
    static let multiClausePlaceNameTerritoryBonus = 1500
    static let multiClausePlaceNameTerritoryReadings: Set<String> = ["りょう"]
    static let multiClausePlaceNameTerritoryReadingsID = MultiClauseIDSet(multiClausePlaceNameTerritoryReadings)
    // 国名を や で並べる形(タイや韓国/タイやチリ/チリやペルー)の加点(3762、ユーザ報告)。たいやかんこく は タイヤ+韓国(11704)が
    // タイ+や+韓国(11767)に 63 差で勝っていた。国名(place_names の 国)→や で や の先に国名が始まるときと、や→国名 で
    // 2 つ前が国名のときの 2 か所に付ける。1 字の国名(泰/米)は他の語を割りやすいので除く
    static let multiClauseCountryEnumerationBonus = 1000
    // 前半(国名→や/と)の加点。と にも広げた(3772、ユーザ指定)。たいとかんこく は文頭のかな たい(5168)+と が タイ+と に
    // 23 差で勝ち、と の前が国名でなくなって後半の加点が付かなかった(たいと韓国)。前半を厚くして タイ を と の前に残す
    static let multiClauseCountryEnumerationLeadBonus = 2000
    // 国名のカタカナ(チリ 5562)が、同じ読みの語(地理 5559)と LM で僅差で負けているだけのとき(3762)。
    // カタカナ強調の抑制で チリ が +100000 になり、たいやちり が タイや塵、ちりやぺるー が 塵やペルー だった。
    // 抑制を一律に外すと ちりがつもる が チリが積もる、ちりにくわしい が チリに詳しい になるので、消さずに後ろへ送り(+6000)、
    // 国名を や で並べる形のときだけその減点を打ち消す。単文節は候補に残すだけ(並びは変えない)。
    // 表には モシ/トウ/キバ/イタ のような国名らしくない行もあるので、差が小さいときに限る(モシ 7884 は もし に大差で負けるので対象外)
    static let katakanaCountryNameNearTieMargin = 500

    func isKatakanaCountryNameNearTie(reading: String, surface: String, katakanaUnigram: Int?, alternativeUnigram: Int?) -> Bool {
        guard let katakanaUnigram, let alternativeUnigram,
            katakanaUnigram - alternativeUnigram < Self.katakanaCountryNameNearTieMargin,
            surface.count >= 2 else {
            return false
        }
        return store.placeNameKinds(for: reading)[surface] == "国"
    }

    // 連用形+っぱなし(つきっぱなし/やりっぱなし/しっぱなし)の加点(ユーザ報告 3661)。つ+キッパ+なし/や+立派+なし/しっぱ+無し に
    // 割れていた。直前が用言の連用形(い段・え段で終わる読み)のときだけ
    static let multiClausePpanashiBonus = 3000
    // カタカナ語+しゅ/しゅう は 種/州(ラブルスカ種/マンチャ州)。酒/集 だった(learningBOX 検査 3662)。ラム酒 などは一語で辞書にある
    static let multiClauseKatakanaSuffixPreferenceBonus = 2000
    static let multiClauseKatakanaSuffixPreferredSurfaces: Set<String> = ["種", "州"]
    static let multiClauseKatakanaSuffixPreferredSurfacesID = MultiClauseIDSet(multiClauseKatakanaSuffixPreferredSurfaces)
    static let multiClauseKatakanaSuffixDemotedSurfaces: Set<String> = ["酒", "集", "衆", "朱", "主", "巣"]
    // 地名(place_names)の直後の 人(じん)/族/型/西部 等 は接尾(トラキア人/ケルト族/ブルゴーニュ型/ハンガリー西部)。陣/俗/方/西武 だった
    // (learningBOX 検査 3697 の [直す]、3715)。カタカナ語一般に広げると コーチ陣/キャスト陣 を壊すので地名の直後に限る。
    // 西武 は読みごと下げると 西武が勝った が 西部 になるので、地名の直後だけ
    // 手で補った地名(references/place_names_add.json、区分 登録。3806、ユーザ指定: 開南 に地名の属性を持たせ、かいなんてん を 開南店 に)。
    // Sudachi の地名でも LM に無い語は表を作るときに落とし、格子でも LM に無い語の定額(8700)で立つので、会+難点(12132)や
    // 海難(7308)に負ける。実在が確かな地名として定額から下げる(開南 5700+店 < 会+難点)
    static let registeredPlaceNameKind = "登録"
    static let multiClauseRegisteredPlaceNameBonus = 3000
    // 補った地名への加点は、後ろにこの読みが続くときだけ(3789、ユーザ指定: かいなんのじこ/かいなんにいく は 海難 が先のまま、
    // 開南店/開南小学校/開南バス停 は 開南)。地名だと分かる続き方に限る
    static let multiClausePlaceFacilitySuffixReadings: [[Character]] = [
        "てん", "しょうがっこう", "ちゅうがっこう", "こうこう", "えき", "ばすてい", "こうさてん", "どおり", "ほんどおり",
        "こうえん", "いりぐち", "ちく", "しょうてんがい", "こうみんかん", "ほいくえん", "ようちえん", "ゆうびんきょく", "こうばん",
        "ししょ", "してん", "えいぎょうしょ", "だんち", "いちば", "びょういん", "けいゆ",
        // 移動の言い方(開南に行く/開南へ向かう/開南まで/開南で降りる。ユーザ指定 3790: かいなんにいく は 開南に行く が先頭)
        "にいく", "にいき", "にいっ", "にいこ", "にいけ", "へいく", "へいき", "へいっ", "へいこ", "へいけ",
        "にくる", "にきた", "にきて", "にむか", "へむか", "につく", "につい", "にもど", "にかえ", "にすん", "にすむ",
        "まで", "でおり", "でのり", "でまち", "ゆき", "いき", "ほうめん"
    ].map(Array.init)
    static let multiClausePlaceNameSuffixPreferenceBonus = 2000
    // 地名+人(じん)の上乗せ(4238、ユーザ報告: はのいじん が 歯+の+偉人 だった)。フランス人/ローマ人/北京人 は辞書に 1 語であるが、
    // 1 語で無い都市名+人(ハノイ人/バンコク人/カイロ人/上海人/台北人)は 地名+人 に分かれ、接尾の 人(9182)が高くて上の加点だけでは
    // 1726 届かなかった(しゃんはいじん は シャン+俳人、たいぺいじん は たいぺいジン)。
    // 同じ読みに漢字の語がある都市名(バンコク=万国/カイロ=回路)は、カタカナ強調の抑制で格子から外れて ばん黒人/回路ジン だったので、
    // 直後が じん のときだけ抑制から外す(呼び出し側)。じん 以外が続く形(ばんこくにいく→万国に行く)は変えていない
    static let multiClausePlaceNamePersonSuffixBonus = 3000
    // 名詞の直後の 人名 じんの(仁乃/神乃/陣野/神野)の減点(3932、ユーザ報告: がりあじんの が ガリア仁乃、とうきょうじんの が 東京仁乃)。
    // フランス人/ローマ人 は辞書に 1 語であるので フランス人+の になるが、1 語で無い X人(ガリア/ゲルマン/フェニキア/東京)は
    // X+人+の に分かれ、LM に無い人名(定額 8700)の X+仁乃 に 1000〜2000 負けていた。カタカナか漢字の語の直後に
    // 助詞を挟まずに じんの の人名が来ることはまず無い(文の頭の 神野さん、助詞の後ろの 陣野 は変えない)
    static let multiClausePersonNameJinnoAfterNounPenalty = 3000
    // 民族・古い国の名(3932、ユーザ指定: ほかの X人 もうまくいくように)。地名の表に無いカタカナの語で、後ろの じん は 人。
    // 地名の直後の 人/族 の加点と ジン/Gin/陣 の減点(multiClausePlaceNameSuffix…)を、この語の直後にも当てる。
    // カタカナ語+じん は、表に無ければ ジン が先(クラフトジン/ヘンドリックスジン。酒の ジン を崩さないよう、語を名指しする)
    static let multiClauseEthnonymSurfaces: Set<String> = [
        "ゲルマン", "サクソン", "アングロサクソン", "アングロ・サクソン", "アングル", "ジュート", "ノルマン", "ノルド", "デーン",
        "フランク", "ゴート", "東ゴート", "西ゴート", "ヴァンダル", "バンダル", "ブルグント", "ランゴバルド", "フン", "スラブ", "スラヴ",
        "ケルト", "ゲール", "ブリトン", "ブルトン", "ピクト", "バスク", "ラテン", "サビニ", "サムニウム", "イリュリア", "ダキア",
        "スキタイ", "サルマタイ", "タタール", "チュルク", "テュルク", "クルド", "アーリア", "セム", "ヘブライ", "ユダヤ", "アラブ",
        "ベルベル", "ムーア", "バンツー", "マヤ", "アステカ", "インカ", "マオリ", "アイヌ", "ロマ", "ジプシー", "コサック", "ボーア",
    ]
    static let multiClauseEthnonymSurfacesID = MultiClauseIDSet(multiClauseEthnonymSurfaces)
    // 県/語 は 3774 で追加(正解はシエナ県です が シエナ件、ドイツ語 が ドイツ後 だった。一括検査の退行)
    // 店 は 3806 で追加(ユーザ指定: かいなんてん は 開南店。会+難点/海+難点 だった)
    static let multiClausePlaceNameSuffixPreferredSurfaces: Set<String> = ["人", "族", "型", "西部", "東部", "南部", "北部", "県", "語", "店"]
    static let multiClausePlaceNameSuffixPreferredSurfacesID = MultiClauseIDSet(multiClausePlaceNameSuffixPreferredSurfaces)
    // Gin/ジン/仁 も地名の直後には来ない(Gin を 陣 と同じ水準に上げたら トラキアGin/トラキアジン になった。3739)
    static let multiClausePlaceNameSuffixDemotedSurfaces: Set<String> = ["陣", "俗", "方", "西武", "東武", "頭部", "Gin", "ジン", "仁", "件", "後"]
    static let multiClausePlaceNameSuffixDemotedSurfacesID = MultiClauseIDSet(multiClausePlaceNameSuffixDemotedSurfaces)
    // 補助語彙(vin 等)に登録した漢数字入りの固有名(五百万石=酒米)は、同じ読みの 数+助数詞(500万石)より先に(ユーザ指定 3715)。
    // 数のノードは定額 7200、LM に無い補助語彙は 8700 なので、その差を越える幅
    static let multiClauseRegisteredNumeralNameBonus = 2000
    static let multiClauseKanjiNumeralCharacters: Set<Character> = Set("〇一二三四五六七八九十百千万")
    // 漢数字+重 で始まる 3 字以上の語(二重奏/三重唱/四重奏)。この形の辞書の語は、同じ読みの 数+助数詞(20層)より先に
    // (にじゅうそうをきいた が 20層を聞いた だった。数のノードは定額 7200 で、まれな辞書の語より安い。4218)。
    // 数のノードを立てないやり方だと、に+十層 に割れた
    static func startsWithKanjiNumeralFold(_ surface: String) -> Bool {
        var iterator = surface.makeIterator()
        guard let first = iterator.next(), let second = iterator.next(), iterator.next() != nil else {
            return false
        }
        return second == "重" && "二三四五六七八九".contains(first)
    }
    // 名詞の前の あやまった は 誤った(謝った と同点で 謝った説明/謝った組み合わせ だった。learningBOX 検査 3667)
    static let multiClauseErroneousAttributiveSurfaces: Set<String> = ["誤った", "誤っている", "誤っていた"]
    static let multiClauseErroneousAttributiveSurfacesID = MultiClauseIDSet(multiClauseErroneousAttributiveSurfaces)
    static let multiClauseErroneousAttributiveBonus = 1500
    // 理由の かな せい(所為)の直後に漢字・カタカナの語や敬称の さん は来ない(〜のせいで/のせいだ/のせいか)。
    // コルクのせいさん/赤ワインのせいさんが(生産)が せい+さん、せい+三 だった(learningBOX 検査 3667)
    static let multiClauseKanaSeiFollowedByContentPenalty = 6000
    // 〜のせいか(理由の せい+疑問の か)。の の後ろの せいか が、助詞を挟まずに次の語や 、 へ続くときは 成果 などの名詞でなく
    // せい+か と読む(つかれのせいかねむい が 疲れの成果眠い だった。ユーザ報告 3979)。助詞が続く(の成果が/の成果も)ときと
    // 文末(努力の成果)は名詞のまま。も は 気のせいかもしれない と 努力の成果も の両方があるので触らない
    static let multiClauseReasonSeiKaPenalty = 3000
    // カタカナの名詞の直後の いち は 位置(スクロール位置/マウス位置/カーソル位置)。文末と助詞の前だけで、数(一度/一番)は
    // 別の読みの範囲なので変わらない(すくろーるいち が スクロール一、まうすいち が マウス一 だった。ユーザ報告 3980)
    static let multiClauseKatakanaPositionBonus = 2500
    static let multiClauseKatakanaPositionFollowers: Set<Character> = ["が", "を", "に", "は", "も", "の", "で", "と", "へ", "や", "だ", "、"]
    static let multiClauseSeikaNounFollowers: Set<Character> = ["が", "を", "に", "は", "も", "の", "で", "と", "へ", "や", "だ", "す", "ま", "か", "ば", "よ", "じ", "ら", "こ", "そ", "っ"]
    static let multiClauseSeikaNounSurfaces: [String] = ["成果", "生家", "聖火", "聖歌", "製菓", "青果", "精華", "声価", "正課", "盛夏", "生花"]
    // 表外読みの活用形(喚ぶ/称ぶ/勁い/靭い/圧える)は、活用派生の下限に当たって LM の実績のある常用の字
    // (呼ばれ/強め/押さえ)より安くなる(クローンと喚ばれ、香りが勁め だった。learningBOX 検査 3668・3670)。
    // 字 → その表外読みの頭。連文節だけ下げ、単文節には残す
    // 抱: だけ は 抱ける(抱く の可能)の活用。限定の助詞 だけ のほうがずっと多い(いまだけやすい が 今抱けやすい。3942、ユーザ指定)。
    // 抱く/抱いて/抱かれ(だく)は読みの頭が だけ でないので変わらない。赤ちゃんを抱けない は を の後ろで 抱け のまま
    static let multiClauseRareReadingDerivedStems: [Character: String] = ["喚": "よ", "称": "よ", "勁": "つよ", "靭": "つよ", "圧": "おさ", "堕": "だ", "躍": "おど", "抱": "だけ"]
    // 2 字の語幹の当て字(高価い=たかい。硬度は高価め だった。3678)。抑制すると 高価そう(ユーザ指定 3611)まで消えるので連文節だけ下げる
    static let multiClauseRareReadingDerivedTwoCharStems: [String: String] = ["高価": "たか"]
    static let multiClauseRareReadingDerivedPenalty = 1500
    // 助詞 から の位置に立つ 1 字の 唐(南からの→南唐の、西側から吹く→西側唐服)。文頭(唐の都)は残す(3670)
    static let multiClauseKaraKanjiAfterWordPenalty = 2500
    // て形の後ろの補助の ない は かな(使ってなくて/していない。使って無くて だった。ユーザ報告 3672)。存在の 無い(お金が無い)は別
    static let multiClauseNaiKanjiAfterTeFormPenalty = 2500
    // カタカナ語の途中で切れた かな の長音の塊(メル+ろー+です。メルロー が先頭でなかった。ユーザ報告 3672)
    static let multiClauseKanaLongVowelAfterKatakanaPenalty = 5000
    // 終助詞の表の ろー(すごいだろー)は入力の末尾だけ述語の直後の 1200 に抑える。文中で効くと
    // 正解は+嵌める+ろー+です/メル+ろー+です のように述語(る で終わる読み)の後ろで断片を作っていた(ユーザ指摘 3674)
    static let multiClauseRoLongReadingID = MultiClauseSymbols.id("ろー")
    // わねえ は終止形(寒い/行く/だ)に付く。名詞の後ろ(伯わねえ/句わねえ/思いわねえ の 句)を下げる(4224)
    static let multiClauseWaNeeReadingID = MultiClauseSymbols.id("わねえ")
    static let multiClauseWaNeeAfterNonPredicatePenalty = 8000
    static let multiClauseKaraKanjiSurfaces: Set<String> = ["唐"]
    static let multiClauseKaraKanjiSurfacesID = MultiClauseIDSet(multiClauseKaraKanjiSurfaces)
    static let multiClauseKaraReadingID = MultiClauseSymbols.id("から")
    // 名詞の直後の かな たい(西部山岳帯→西部山岳たい)。願望の たい は連用形の後ろ(3670)
    static let multiClauseKanaTaiAfterNounPenalty = 2000
    // 恋/鯉/来い の直後に漢字・カタカナの語(濃い黄金色→恋黄金色、濃い果汁→恋果汁)。恋人/恋心 は 1 語(3670)
    static let multiClauseKoiFollowedByNounSurfaces: Set<String> = ["恋", "鯉", "来い"]
    static let multiClauseKoiFollowedByNounPenalty = 1500
    static let multiClauseKoiFollowedByNounSurfacesID = MultiClauseIDSet(multiClauseKoiFollowedByNounSurfaces)
    static let multiClauseKoiReadings: Set<String> = ["こい"]
    static let multiClauseKoiReadingsID = MultiClauseIDSet(multiClauseKoiReadings)
    static let multiClauseKatakanaSuffixDemotedSurfacesID = MultiClauseIDSet(multiClauseKatakanaSuffixDemotedSurfaces)
    static let multiClausePpanashiReadings: Set<String> = ["っぱなし", "っぱなしで", "っぱなしの", "っぱなしだ"]
    static let multiClausePpanashiReadingsID = MultiClauseIDSet(multiClausePpanashiReadings)
    static let multiClausePpanashiPrevTailCharacters: Set<Character> = Set("いきぎしじちにひびぴみりえけげせぜてでねへべぺめれ")
    // 文末の「る+終助詞」を飲み込む 2 字の語(ルネ 5922 等。名前の収穫)。直前+る に用言が立つ(つき+る=尽きる)なら、
    // 用言+終助詞(尽きる+ね)に勝たせる(ユーザ報告 3472: それにつきるね → それにつきルネ)
    static let multiClauseVerbEndingSwallowedFinalParticles: Set<Character> = ["ね", "よ", "な", "わ", "ぞ", "さ", "か"]
    static let multiClauseVerbEndingSwallowingPenalty = 3000
    // 入力の終わりを文末と見なさない接尾辞。〜的 は な/に が続く途中の形で、Wikipedia の「的。で文が終わらない」統計
    // (的→EOS が高い)が断片入力と食い違う。治療てき/興味てき/対症療法てき が 敵(→EOS が安い)に負けていた
    // (ユーザ報告 3419)。観測 EOS を fallback より重くしない(かな助詞の扱いと同じ)
    static let multiClauseEOSNotSentenceFinalSuffixSurfaces: Set<String> = ["的"]
    static let multiClauseKatakanaAfterTeFormPenalty = 2000
    // 名詞の直後で助詞を飲み込む一字漢字の活用形(テスト+派しなくて)の減点と、対象の読みの頭(3294)
    static let multiClauseParticleSwallowingKanjiVerbPenalty = 3000
    static let multiClauseParticleHeadCharacters: Set<Character> = ["は", "が", "を", "に", "も", "で", "と", "へ"]
    static let multiClauseSuruVerbSecondCharacters: Set<Character> = ["し", "さ", "す", "せ"]
    // 漢字の名詞の直後に助詞なしで立つ 話(はなし)+で の減点(さとうはなしで が 佐藤話で だった。佐藤+話+で が 佐藤+は+無し+で に
    // 2076 勝つ。ユーザ指定 3955)。名詞+話 の複合は連濁して ばなし(昔話/世間話/土産話)で 1 語になる。で が続く形だけ
    // (全然話にならない/今日話がある/直接話をする の 話 は変えない)。かなの語・連体詞・述語の後ろ(その話で/聞いた話で/という話で)も対象外
    static let multiClauseHanashiDirectlyAfterNounPenalty = 2500
    // 述語の直後の 県 の減点(うまくいかなかったけん が うまくいかなかった県 だった。県 は地名に付く接尾語で、述語の連体形を受けない。
    // 述語+件(〜した件/〜だった件)は普通の形。LM は 県 4404 が 件 5008 より安く、なかった+県 が 604 勝っていた。ユーザ指定 3961)。
    // 直前が活用派生・辞書形の述語か、漢字だけでない語で読みが述語の語尾で終わるとき。地名(神奈川県/青森県)は漢字の名詞なので対象外
    // の+件 の加点(さっきのけん が さっきの剣 だった。の→剣 4350/の→県 4319 が の→件 4771 より安い。ユーザ指定 3961)。
    // の の前が時・指示の語(さっき/この前/例/先日/昨日 など)のときだけ。それ以外(侍の剣/夢の剣)は言語モデルの並びのまま(3962)
    static let multiClauseMatterKenAfterNoBonus = 1500
    static let multiClauseMatterKenPrecedingReadings: [String] = [
        "さっき", "このまえ", "こないだ", "このあいだ", "れい", "せんじつ", "きのう", "おととい", "けさ", "ぜんかい", "こんかい", "せんしゅう",
        "こんしゅう", "らいしゅう", "せんげつ", "こんげつ", "らいげつ", "きょう", "あした", "あのとき", "まえ", "うち", "てんけん", "しごと",
        "けいやく", "そうだん", "かいぎ", "めーる", "でんわ", "れんらく", "みつもり", "せいきゅう", "しはらい", "へんこう", "けん",
    ]
    // LM で薄い名詞を文の中で上げる(読み → 表記, 加点)。上の文の中の並びの表は 4 字以上の読みだけなので、3 字以下の読みはここに。
    // さてつだったのだろうか が さ+手伝ったのだろうか だった(砂鉄 7406+500 に 砂鉄→だった の組が無く 7200、さ+手伝った が 2700 安い。ユーザ指定 3968)
    // 文頭の ご+はん の 語(ごはんだけ が 語版だけ だった。日本語版 の 語→版→だけ の組が強く、ご飯→だけ の組が無い。
    // 文頭の 語 単独は 日本語版 の断片。ユーザ報告 3973)
    static let multiClauseSentenceInitialGoBeforeHanPenalty = 3000
    static let multiClauseThinNounBonusesByReading: [String: (surface: String, bonus: Int)] = [
        "さてつ": ("砂鉄", 5000),
        // 辞書形の 疲れる(名詞ではないが同じ仕組みで上げる)。LM に辞書形の 疲れる で始まる組が 1 つも無く(疲れ/疲れた で数えられている)、
        // 助詞の直後の活用形の定額(突か+れる 5000)に 3149 負けて、きょうはつかれる が 今日は突かれる、めがつかれる が 目が突かれる、
        // あるくとつかれる が 歩くと突かれる だった(つかれた/つかれます は 疲れ… が先頭)。棒で突かれる/不意を突かれる は連語の表と
        // を+疲れる の減点で 突 のまま(バンコクの直しの確認で見つけた。4239)
        "つかれる": ("疲れる", 4500),
        // 妥当(ひかくてきだとう が 比較的打倒、かなりだとう が かなり打倒、ほぼだとう が ほぼ打倒 だった。語だけの だとう は 妥当 が先頭
        // なのに、LM は 打倒 5967 < 妥当 6203 で、組の無い語(副詞)の後ろは 打倒 が 236 勝っていた。政権→打倒 2715、を→打倒 4602、
        // の→打倒 5555 の組は残るので 政権打倒/打倒自民党 は変わらない。4240、ユーザ報告)
        "だとう": ("妥当", 400),
        // 二番(にばんに が に版に、にばんにきた が に版に来た だった。二番 は辞書に語の費用が無く 9500、文頭の に+版+に に 9 負けていた。
        // 追加語彙に登録すると定額 1500 になり、かわさきにばんぱー が 川崎二番パー に崩れたので、ここで少しだけ上げる。4240)
        "にばん": ("二番", 1500),
    ]
    // 文の中の学年の加点(こうこうにねんせいのとき が 高校に粘性のとき だった。数詞+年生 は合成の語で LM に無く、に+粘性 が勝つ。
    // ユーザ報告 3967)。に+かいせい は入れない(規則に改正 のような に+改正 が普通の言い方)
    static let multiClauseSchoolGradeBonus = 3000
    static let multiClauseSchoolGradeSurfacesByReading: [String: String] = [
        "いちねんせい": "一年生", "にねんせい": "二年生", "さんねんせい": "三年生", "よねんせい": "四年生", "ごねんせい": "五年生",
        "ろくねんせい": "六年生", "いっかいせい": "一回生", "さんかいせい": "三回生", "よんかいせい": "四回生",
    ]
    // むこう+で の後ろに中身が続くときの 向こう の加点(むこうでしゅぎょう が 無効で修行 だった。無効→で 1171 が 向こう→で 1787 より
    // 安く、無効 5852 も 向こう 6352 より安い。差 1116。は→無効 4626 も安く、私はむこうで暮らした は 3000 要る。ユーザ指定 3964)。
    // 後ろが判定詞の続き(無効です/無効でした/無効ではない/無効である/無効でしょう/無効でも)のときは 無効 のまま。むこうで で終わる形も変えない。
    // から/へ/まで の前と、に+移動の動詞(向こうに行く/向こうに着く)も 向こう。無効にする/無効になる は変えない
    static let multiClauseOverThereBeforePlaceParticleBonus = 3000
    static let multiClauseInvalidCopulaContinuations: [String] = ["す", "した", "しょ", "して", "しか", "は", "あ", "ござ", "も", "、", "。"]
    static let multiClauseOverTherePlaceParticles: [String] = ["から", "へ", "まで"]
    // 上の加点を掛けない主語(契約は無効で解除された/約束は無効で)。無効になりうるものの読み+は/が/も の直後
    static let multiClauseInvalidatableSubjectReadings: [String] = [
        "けいやく", "やくそく", "とうろく", "しんせい", "とうひょう", "とっきょ", "きやく", "ゆいごん", "せんきょ", "けってい", "ほうりつ",
        "じょうれい", "ちけっと", "くーぽん", "けん", "ぱすわーど", "せってい", "しかく", "めんきょ", "ほけん", "しょうめいしょ", "ほしょう",
        "じょうけん", "ごうい", "けつぎ", "しょぶん", "はんけつ", "さいよう", "にゅうりょく", "こうにゅう", "ちゅうもん", "よやく",
    ]
    static let multiClauseMotionVerbPrefixesAfterOverThere: [String] = [
        "いく", "いっ", "いき", "いか", "いこ", "くる", "き", "こな", "こい", "かえ", "わた", "むか", "つい", "つく", "つか", "すん", "すみ", "すま",
        "でか", "あそ", "とま", "のこ", "うつ", "もど", "おく", "とど",
        "いる", "いた", "いて", "いま", "ある", "あっ", "あり", "みえ",
    ]
    // (3962 で 2000 から 3000 に。新しい→県 は 3436 の記録があり、2000 では 新しい県 が残った)
    static let multiClausePrefectureAfterPredicatePenalty = 3000
    static let multiClausePredicateEndingsBeforeKen: [String] = ["った", "んだ", "いた", "いだ", "した", "かった", "ない", "なかった", "たい", "ます", "ました", "です", "でした", "る", "しい", "きい", "さい", "かい", "たかい", "よい", "いい"]
    // 上の減点を、かなの指示語と敬称の直後にも掛ける(それ話で/佐藤さん話で。3956)。その/この は連体詞(その話で)なので入れない
    static let multiClauseNounLikeKanaSurfacesBeforeHanashi: Set<String> = ["それ", "これ", "あれ", "さん", "くん", "ちゃん", "さま"]
    // 助動詞 たい の連用形のかな(全かなの結果を残す判定で使う。適用箇所のコメント参照。3955)
    static let multiClauseTaiContinuativeSurfaceID = MultiClauseSymbols.id("たく")
    // 〜出る の裸の連用形(抜き出/突き出/飛び出)の減点(わさびはぬきで が ワサビは抜き出、それはぬきで が それは抜き出 だった。助詞の直後の
    // 派生は定額 5000 で、は+抜き+で に 1800 勝つ。ユーザ指定 3958)。〜出る の連用形で文が切れることはまず無く、読みが で で終わる
    // 名詞+で(抜きで/付きで/向きで)の取り違え。辞書に名詞として載る 申し出/届け出/願い出 は対象外
    static let multiClauseBareDeruContinuativePenalty = 2500
    // 文頭の しないで は する の否定(しないで が 市内で、しないでください が 市内でください だった。文頭の 市内 5103+で が
    // 派生の しないで 7200 に 390 勝つ。ユーザ指定 3958)。後ろが終わりか、依頼・願望・補助動詞の決まった形のときだけ
    // (しないでかいものする=市内で買い物する/しないでおこなわれた=市内で行なわれた/しないではたらく=市内で働く は変えない)
    static let multiClauseSentenceInitialShinaideBonus = 1000
    // しないで の後ろがちょうどこの読みのとき(1〜2 字の ね/よ/いい/おく は、ねる/よく/いいみせ/おくった に当てないよう全体で見る)
    static let multiClauseShinaideExactFollowers: Set<String> = [
        "ね", "よ", "よね", "ねー", "よー", "おく", "おいて", "おいた", "おこう", "おきます", "おきたい", "いい", "いいよ", "いいです", "いいの",
        "いる", "いた", "いて",
    ]
    // しないで の後ろがこの読みで始まるとき
    static let multiClauseShinaideFollowerPrefixes: [String] = [
        "くださ", "くれ", "ほしい", "ほしく", "ほしか", "もらえま", "もらいた", "ちょうだい", "はいられ", "もいい", "もよい", "もかまわ",
        "すむ", "すんだ", "すみま",
    ]
    // 同じ形のとき下げる しない の名詞(しないでください は し+ない+で+ください が 市+内+で+ください に 244 負ける)と、
    // し の区間の 市(市+内 の 2 語の経路)、その減点
    static let multiClauseShinaiNounSurfaces: [String] = ["市内", "品居", "竹刀", "撓い"]
    static let multiClauseShiNounSurfacesBeforeNai: [String] = ["市"]
    static let multiClauseSentenceInitialShinaiNounPenalty = 1500
    // 否定の ないで と同じ読みの動詞の て形(凪いで/薙いで)の減点(3958)。凪ぐ/薙ぐ の前に立つ が/は/も/を/に/く の直後と文頭は対象外
    static let multiClauseNegativeTeFormHomophoneVerbPenalty = 2500
    // 〜てはいられない/〜ないではいられない の はいられ〜 と同じ読みの 入られ〜/出入られ〜 の減点(3958)。
    // て の直後、ないで の直後、で の直後の否定の形(ここではいられない。3959)だけ(土足で入られると困る/部屋に入られない は対象外)
    static let multiClauseHaIrareHomophoneVerbPenalty = 2500
    // 語の直後の にほん+を+(本に掛かる動詞)の 日本 の減点(つくえにほんをひろげておく が 机日本を広げておく、かばんにほんをいれる が
    // かばん日本を入れる だった。机+日本 9742 が 机+に+本 12251 に勝つ。に→本 が未観測。ユーザ指定 3959)。
    // 本に掛かる動詞が続くときだけ(首相日本を訪問/今日日本を発つ/大統領が日本を訪問した は変えない)。文頭と、助詞の直後の
    // にほん(彼は日本を…)は対象外。名詞の直後の 日本+を を一律に下げると 首相日本を訪問 が 首相に本を訪問 になった
    // (3960 で 3000 から 4500 に。かばん のようにかなが先頭の語は に への連接が高く、3000 では かばん+日本 が残った)
    static let multiClauseNihonBeforeBookVerbPenalty = 4500
    // 直前の 1 字がこの助詞のときは対象外(彼は日本を読む/地図に日本を載せる)。も/の/と/や は語の末尾にもなる(こども/もの/ひと/へや)ので入れない
    static let multiClauseParticleCharactersBeforeNihon: Set<Character> = ["は", "が", "で", "を", "へ", "に"]
    // 後ろがこの読みで始まるとき。日本 にも掛かる動詞と紛れる頭は入れない(たて=立て直す、のせ=載せる、わたし=私、
    // おい/おき=追い抜く/置き去り)。置く は下の表で読み全体を見る
    static let multiClauseBookObjectVerbPrefixes: [String] = [
        "いれ", "ならべ", "かりる", "かりて", "かりた", "かえす", "かえし", "かす", "かして", "かした", "しまう", "しまっ",
        "もどす", "もどし", "つむ", "つんで", "かさね", "おいてお", "おいてあ",
    ]
    // 後ろがちょうどこの読みのとき(置く/渡す の活用。わたした は 私たち に当てないよう全体で見る)
    static let multiClauseBookObjectVerbExactReadings: Set<String> = [
        "おく", "おいた", "おいて", "おきます", "おきました", "わたす", "わたした", "わたして", "わたします",
    ]
    // 本にしか掛からない動詞の読みの頭(読む/広げる/開く/閉じる)。この前では数の 2本/二本 も下げる(二本を読む とは言わない。3960)
    static let multiClauseBookOnlyVerbPrefixes: [String] = ["よむ", "よんで", "よんだ", "よみま", "ひろげ", "ひらく", "ひらいて", "とじ"]
    // 直後の にほん+を+置く/入れる で 2本/二本 を下げる入れ物・置き場所の読みの末尾(かばんにほんをいれる が 鞄二本を入れる だった。3960)
    static let multiClauseBookContainerReadingSuffixes: [String] = [
        "かばん", "ばっぐ", "りゅっく", "ふくろ", "はこ", "つくえ", "たな", "ほんだな", "ひきだし", "ろっかー", "へや", "としょかん",
    ]
    // 助詞と同じかなで終わる語の読み(母/兄)。直後の にほん は助詞の後ろと見なさない(3960)
    static let multiClauseNounReadingsEndingInParticleKana: [String] = ["はは", "あに"]
    // ないで の直後の 補助動詞 おく のかなのうち、辞書の語としても立つ読み(おいた)を派生の値まで下げる幅(8700→5000。3960)
    static let multiClauseOkuAuxiliaryKanaAfterNaideBonus = 3700
    // ないで の直後で 補助動詞 おく の活用に決まる読みの頭(おいて/おいた/おこう/おけば/おかない/おきます/おきたい。3959)。
    // おきて/おきた/おきる は 起きる の形(寝ないで起きている)、おく で始まる長い読みは 送る/遅れる なので入れない(おく はちょうど一致で見る)
    static let multiClauseOkuAuxiliaryFormReadingPrefixes: [String] = [
        "おいて", "おいた", "おこう", "おけば", "おかな", "おきま", "おきたい", "おきたく", "おきたか",
    ]
    // て/で の直後で全かなの結果に残す 補助動詞 おく の形(しないでおく。適用箇所のコメント参照。3958)
    static let multiClauseOkuAuxiliaryKanaEchoReadings: Set<String> = [
        "おく", "おいて", "おいた", "おこう", "おきます", "おきました", "おきたい", "おけば", "おかない", "おくね", "おくよ",
    ]
    // 読みが助詞と同じかなで始まる和語の 〜す の動詞の頭(話す/離す/放す/外す/戻す/催す/通す/灯す/濁す。主なもの)。
    // 文頭では上の減点の対象外(3954)。名詞の直後(砂糖+話しで/先生+通した)は元のまま減点する
    static let multiClauseNativeSuVerbHeads: Set<Character> = ["話", "離", "放", "外", "戻", "催", "通", "灯", "濁"]
    // 数+助数詞 ノードのボーナス(3274)。数門(数+門 の分割)に勝たせる
    static let multiClauseSuuCounterCompoundBonus = 1500
    // 到着の 着く が立つ直前の助詞(3270)
    static let multiClauseArrivalParticleSurfaces: Set<String> = ["に", "へ", "まで", "には", "へは", "にも"]
    static let multiClauseArrivalVerbWithoutDestinationPenalty = 300
    // 形式名詞(こと/もの/ところ/とき…)の直後の ある の活用は存在の意味でかなが正書(聞いたことあった/見たことある)。
    // 会った/合った/有った/在った と同点になり、列挙順で 会った が先頭だった(ユーザ報告 3262)。漢字表層を減点する
    static let multiClauseExistentialAruKanjiHeads: Set<Character> = ["会", "合", "有", "在", "遭", "逢"]
    static let multiClauseExistentialAruKanjiAfterFormalNounPenalty = 800
    // 命令形の直後に来ない疑問・詠嘆の終助詞 か のクラスタ(3262)
    static let multiClauseQuestionKaClusterSurfaces: Set<String> = ["か", "かー", "かあ", "かな", "かなー", "かなあ"]
    // 副助詞 くらい/ぐらい は体言・用言に付き文頭には立たない。文頭のかな識別 くらい は
    // 形容詞 暗い(uni6012)より安い(5614)ため くらいのはなぜだろう が 暗いのは… に勝っていた。
    // BOS 直後のかな くらい/ぐらい に減点して文頭では形容詞を優先する(2513)
    static let multiClauseSentenceInitialKuraiPenalty = 3000
    // 格助詞の直後の でも は副助詞(人に+でも/東京に+でも)。辞書には デモ(wc2537/uni5547)しか
    // 無いためカタカナ語が選ばれていた(ひとにでも→人にデモ)。この文脈のカタカナ/漢字表層に減点。
    // 名詞直後(反対+でも)は対象外なので 反対デモ は無傷。かな側を seed で供給する案は
    // ことでもなく→ことでも無く を壊したため採らない(2505)
    static let multiClauseParticleContextDemoPenalty = 4000
    // のだ縮約の準体助詞「ん」は述語直後で極めて頻出(来たんだが/見たんだけど)。丸ごと語の名詞
    // (奇譚/忌憚=きたん、三反田=みたんだ 等の収穫)+だが/だけど に負けるため、活用派生の直後に
    // 限ってボーナスを与える。名詞を減点する方式は 簡単だが(形容動詞+だ)を壊すので採らない(2504)
    static let multiClauseNominalizerNContractionBonus = 3000
    // ん→だ系(んだ/んだが/んだけど)の継続ボーナス。3000 だけでは実機で負けた: 追加語彙 だが
    // (かな識別 curated=床1500)があると 奇譚+だが(2ノード)が 来た+ん+だが(3ノード)より安い。
    // ん を一律 5000 にすると だったん+そば(韃靼そば)まで割れるため、のだ縮約の継続
    // (ん の直後の だ 始まりかな)に限って上乗せする(2511)
    static let multiClauseNominalizerNDaContinuationBonus = 2000
    // ん の直後に立つ終助詞(2873、ユーザ報告 いくんや→遺訓屋)。いくんだ は 行くんだ になるのに
    // いくんや が 遺訓屋 になっていたのは、継続ボーナスが だ 系にしか無かったため。
    // 準体助詞 ん の後ろに来るのはコピュラか終助詞だけなので、同じ扱いにする。
    // 2870 の「ん の直後の漢字を減点」は ん ノードが立った経路にしか効かず、
    // 遺訓+屋 のように ん が消える経路には届かない ─ 正しい経路を安くする側で対処する
    static let multiClauseNominalizerNFinalParticles: Set<String> = ["や", "よ", "ね", "か", "な", "の", "さ"]
    // 期間の直後の たつ は「経つ」(2873、ユーザ報告 2かげつたって→2か月立って)。
    // LM は 立っ が優勢(年→経っ 4795 は在るが か月→経っ は未観測)で、期間名詞の後でも
    // 立って が勝つ。期間+たって は時間の経過以外に読みようがないので加点する。
    // 連文節の読みは数字接頭を落とす(2かげつ→かげつ)ため、裸の助数詞も期間とみなす
    // 活用形は列挙でなく語幹の前方一致で見る(経って/経った/経っていない/経ってない/経てば/経つ/経ち)
    static let multiClauseElapsedTimeVerbStems: [String] = ["経っ", "経て", "経つ", "経ち"]
    static let multiClauseDurationCounterBareSurfaces: Set<String> = [
        "か月", "ヶ月", "カ月", "ケ月", "箇月", "ヵ月", "年", "日", "時間", "週間", "週", "分", "秒", "年間", "日間", "月"
    ]
    static let multiClauseElapsedTimeAfterDurationBonus = 2000
    // 期間の直後の かかる(1日掛かった/3年かかる)への加点(4249)
    static let multiClauseTakeTimeAfterDurationBonus = 2500
    // 数+年/日/週 の 1 つのノード(3年/三年)の直後の 経つ への上乗せ(4248、ユーザ指定)。さんねんたった は 三+年+経った の
    // 区切り(裸の 年 への上の加点)が 3年+経った に 534 の差で勝ち、三年経った で 3年経った が候補に無かった(ごねんたった は 5年経った)
    static let multiClauseElapsedTimeAfterCountCompoundExtraBonus = 1000
    // 数を言わない期間(何年/何日/数日/半年/しばらく)。年・日 は 3日(日付)と紛れるので isDurationNounSurface には無い。
    // なんねんたっても が 何年立っても、なんねんかたったとき が 何年語ったとき だった(3891、ユーザ指定)
    static let multiClauseIndefiniteDurationSurfaces: Set<String> = ["半年", "半月", "半日", "しばらく", "暫く"]
    static func isIndefiniteDurationSurface(_ surface: String) -> Bool {
        if multiClauseIndefiniteDurationSurfaces.contains(surface) { return true }
        guard let first = surface.first, "何数幾".contains(first), surface.count >= 2 else { return false }
        if surface.hasSuffix("年") || surface.hasSuffix("日") {
            return surface.dropLast().allSatisfy { multiClauseNumeralCharacters.contains($0) }
        }
        return isDurationNounSurface(surface)
    }
    // 期間+か/も/は/が を挟んだ 経つ への加点(何年か経った、何年も経った)
    static let multiClauseElapsedTimeAfterDurationParticleBonus = 2500
    // 辞書に 〜者(もの)の 1 語がある語の直後の 者(もの)への加点(人気+もの より 人気者。4247)
    static let multiClausePersonNounMonoAfterStemBonus = 2500
    // 何年/何日/何か月 の直後の かたる 族(何年語った)。何年か+経った と読むのが普通
    static let multiClauseNarrateAfterIndefiniteDurationPenalty = 4000
    // 裸の格助詞の直後に立てる文末の終助詞1字(のにな/からな/までね/のにさ)。2873
    static let multiClauseSentenceFinalKanaParticles: Set<String> = ["な", "ね", "よ", "さ", "か"]
    // 文頭の 事+助詞(ことさえ/ことも/ことは)は形式名詞の用法で、かな こと が正書(3713、ユーザ指定: ことさえわかってない)。
    // 文頭の 事 は実質名詞(事の起こり)として漢字を残す(2962 の規則)が、文の途中から打った断片では助詞が続けば形式名詞
    static let multiClauseSentenceInitialKotoParticleSurfaces: Set<String> = [
        "さえ", "すら", "まで", "だけ", "ばかり", "も", "は", "が", "を", "なんて", "など", "でも", "しか", "こそ"
    ]
    static let multiClauseSentenceInitialKotoKanjiPenalty = 1200
    // 比況の助動詞 みたい(〜までみたいよ/〜のみたいだ)。助詞のかなの直後の かな みたい* は 見たい(見る+たい) より先(3715、ユーザ指定:
    // までみたいよ→まで見たいよ だった)。を/が/も の後(映画を見たい)は対象外
    static let multiClauseMitaiAuxiliaryReadings: Set<String> = ["みたい", "みたいよ", "みたいだ", "みたいな", "みたいに", "みたいね", "みたいで", "みたいです", "みたいだね", "みたいだよ"]
    static let multiClauseMitaiPrecedingParticleSurfaces: Set<String> = ["まで", "で", "の", "と", "か", "や", "だ", "ない", "ん", "た", "て", "さ", "な", "から", "ます", "です"]
    static let multiClauseMitaiAuxiliaryCost = 1500
    // 形容詞の連体形(〜い)の直後の 方(ほう): 高い方/安い方/大きい方。高い→方 は LM にあって 1636 だが、安い→方 は 3941 で、
    // たかいほうやすいほう が 高い方+や+水泡(や→水泡 7396)に 1250 負けて 高い方や水泡 だった(やすいほうたかいほう は 安い方高い方 で、
    // 語の順で結果が違った)。形容詞の辞書形の直後の 方 を、よく観測される組と同じ水準に上限する(4102、ユーザ報告)
    static let multiClauseHouAfterAdjectiveCost = 1700
    // 述語の直後の かな の よう(垂らすように/行くようだ)。垂らす→よう は LM に無く 6453 で、はしからたらすように が 端からタラス+用+に、
    // タラス を下げると 端からたらす(かな)+用+に だった(述語の直後の 用 は 2910 で下げてある)。観測のある組(する→よう)と同じ水準に上限する(4112)
    static let multiClauseKanaYouAfterPredicateCost = 3000
    // 十日(とおか)が 名詞+と+おか(丘/岡)を跨ぐ(おかとおかのあいだ が 丘十日の間、やまとおか が 山十日。十日 は登録語の値 1500。4112)。
    // 日付は 月/年 の語・助詞・文頭の後ろに来る(3月十日/来月十日/毎月十日)。それ以外の漢字の名詞の直後は下げる
    static let multiClauseTenthDayAfterNounPenalty = 9000
    // よう(様態・比況)の直後の ななつ(7つ/七つ)は ような+夏/夏休み(かのじょのようななつのたびの が 彼女のよう7つの旅の。7つ は登録語の値で、
    // 組で下げると 様+七つ に移った。4112)
    static let multiClauseSevenAfterYouPenalty = 7000
    // 文の終わりの 説明の の+さ(行くのさ/なるのさ)の かな の さ。差 を下げるだけだと いくのさ が 生野さ/生乃さ(地名・人名+さ)に移った
    static let multiClauseFinalSaAfterExplanatoryNoBonus = 2500
    static let multiClauseTenthDayPrevTailCharacters: Set<Character> = ["月", "年", "旬", "翌", "来", "毎", "同", "明", "去", "日", "々", "る", "、"]
    // かな の語の直後は、助詞と下の副詞・連体詞のときだけ日付(まだ十日も経っていない/あと十日/この十日)
    static let multiClauseTenthDayKanaPrevSurfaces: Set<String> = [
        "の", "や", "まだ", "もう", "あと", "ほぼ", "やく", "たった", "ほんの", "この", "その", "あの", "ここ", "さらに", "ちょうど", "わずか", "また"
    ]
    // 一段の 連用形+まい(負けまい/忘れまい。4112)は活用の語の定額より高くする。定額のままだと おちこむまでのせまいへいたんな が
    // 落ち込むまで乗せまい平坦な になった(の+狭い に勝つ)。五段・サ変の 終止形+まい(行くまい/するまい)は今までどおり
    // 名詞の直後の 嵌まる/嵌る の活用の語(はまり/はまっ…)は、助詞の は+ま… の取り違え(でんぴょうはまりがはらった が 伝票嵌まりが払った、
    // ぼくはまりにつげた が ぼく嵌りに告げた。は+麻里。4113)。助詞の後ろ(罠に嵌まり/型にはまり)と文頭は変えない
    // 姓(〜田)が文の終わりの 名詞+だ を吸う(しののめばしだ が 東雲橋田、ためておいたおかねだ が 溜めておいたお金田、しまだから が 島田から、
    // ひろいかわらだ が 広い川原田、あついひだ が 厚い飛田。4113、ユーザ指定)。姓で、読みが だ で終わり、表記が 田 で終わり、だ を除いた読みに
    // 語があり、文の頭でなく、後ろが文の終わりか から/と/よ/ね/って/けど/な/ろう のとき下げる。島田さん/島田が は変えない
    static let multiClauseSurnameAbsorbingCopulaPenalty = 4500
    static let multiClauseCopulaFollowerCharacters: Set<Character> = ["か", "よ", "ね", "っ", "け", "な", "ろ"]
    // 文の終わりの て形+以降 は 行こう(つれていこう が 連れて以降。入社して以降は のように後ろに語が続く形は変えない。4113)
    static let multiClauseIkouAfterTeFormAtEndPenalty = 4000
    // 連用形+は+しない(ありはしない が あり派しない。行きはしない/見はしません。4113): 活用の語の直後で、後ろが しな/しませ の は
    static let multiClauseTopicBeforeSuruNegationAfterContinuativeBonus = 3500
    // 那覇(登録語の値)が、助詞でない語の直後で 〜ん+な+は/〜の+名+は を吸う(みんなは が みん那覇、くさばなは が 草場那覇。おんなは/あんなは は
    // 4112 で個別に直した)。地名は文の頭・助詞・県 の後ろに来る
    static let multiClauseNahaAfterNonParticlePenalty = 3500
    // 文の終わりの の+なは は 名+は(きみのなは が 君の那覇、あのおんなのこのなは が あの女の子の那覇。沖縄の那覇に行く は変えない)。
    // 名+は の組に加点すると ぞうのはなはながい が 像のは名は長い(3784)になったので、文の終わりの 那覇 を下げる
    static let multiClauseNahaAfterNoAtEndPenalty = 3500
    static let multiClauseHamaruAfterNounPenalty = 3000
    // かなで打った時刻(4118、ユーザ指定: 文脈で判断)。あさのはちじから が 朝の8次から だった(時 は数字を確定した直後だけ助数詞)。
    // 前後に時刻の手がかりがあるときだけ N時 のノードを足す: 後ろが から/まで/半/過ぎ/ごろ/ちょうど/前、または前が 朝の/夜の/午前/午後/
    // 明日の など(このときは後ろが に/の/は/文の終わりでも)。手がかりの無い じゅうじ(十字)/さんじ(惨事)/はちじ(八字)は変えない
    static let multiClauseKanaHourSurfacesByReading: [String: String] = [
        "れいじ": "0時", "いちじ": "1時", "にじ": "2時", "さんじ": "3時", "よじ": "4時", "ごじ": "5時", "ろくじ": "6時", "しちじ": "7時",
        "はちじ": "8時", "くじ": "9時", "きゅうじ": "9時", "じゅうじ": "10時", "じゅういちじ": "11時", "じゅうにじ": "12時",
        // 13〜24時(じゅうさんじ が 13次 だけだった。4253)
        "じゅうさんじ": "13時", "じゅうよじ": "14時", "じゅうごじ": "15時", "じゅうろくじ": "16時", "じゅうしちじ": "17時",
        "じゅうななじ": "17時", "じゅうはちじ": "18時", "じゅうくじ": "19時", "にじゅうじ": "20時", "にじゅういちじ": "21時",
        "にじゅうにじ": "22時", "にじゅうさんじ": "23時", "にじゅうよじ": "24時",
    ]
    // 13〜24時 は 次 と紛れない(13次 はまず使わない)ので、手がかりが無くても、後ろが助詞か文の終わりなら時刻
    static let multiClauseKanaLateHourFollowers: [String] = ["の", "に", "は", "で", "も", "だ", "と", "が", "を", "、", "。"]
    // かん(時間)は入れない: いちじかん/さんじかん は 1 語の 一時間/三時間(1時感 になった)
    // ぐらい/くらい/以降/以前 も時刻の目安(くじぐらいに が 9次ぐらいに だった。4240、ユーザ報告)
    // のおやつ は 3時のおやつ(さんじのおやつ が 参事の御やつ だった)
    static let multiClauseKanaHourAfterCues: [String] = ["から", "まで", "はん", "すぎ", "ごろ", "ころ", "ちょうど", "まえ", "ぐらい", "くらい", "いこう", "いぜん", "のおやつ"]
    // 時刻の直後に置く予定の語(じゅうじかいしです が 十字会士です だった。10時開始/9時集合/3時到着。4240、ユーザ報告)。
    // にじしけん(二次試験)/にじたいさく(二次対策)/にじひがい(二次被害)のような 次 の語は手がかりに入れない
    static let multiClauseKanaHourAfterEventCues: [String] = [
        "かいし", "しゅうりょう", "しゅうごう", "しゅっぱつ", "とうちゃく", "すたーと", "かいえん", "かいじょう", "きしょう", "しゅうしん",
    ]
    // に+移動・予定の動詞の頭(くじにいく が 9次に行く、じゅうじにあつまる が 十字に集まる だった)。に だけでは時刻にしない読み
    // (multiClauseKanaHourCollidingReadings: 十字に/虹に/籤に)も、この動詞が続けば時刻。にあた(くじに当たる)/にきる(十字に切る)は入れない
    static let multiClauseKanaHourAfterNiVerbCues: [String] = [
        "にいく", "にいき", "にいっ", "にいこ", "にいけ", "にくる", "にきて", "にきた", "にきま", "にこい", "にこな", "にかえ", "におき",
        "にねる", "にねま", "にねた", "にねて", "にでる", "にでま", "にでた", "にでて", "にでかけ", "につく", "につき", "につい",
        "にあつま", "にはじま", "におわ", "にもど", "にむか", "にまちあわせ", "にうかが",
        "にしゅうごう", "にしゅっぱつ", "にとうちゃく", "にかいし", "にしゅうりょう",
    ]
    // 上の動詞が続いても時刻にしない読み(きゅうじにでる は 給仕に出る。9時 は くじ と読むのが普通。4118 の決めごと)。
    // にあう(会う/遭う)は手がかりに入れない: さんじにあう は 惨事に遭う(4118 の決めごと)
    static let multiClauseKanaHourNiVerbExcludedReadings: Set<String> = ["きゅうじ"]
    // 時刻の直後の 分(じゅうじじゅうごふん が 十字15分 だった)。数の読みのかな+ふん/ぷん が続けば時刻
    static let multiClauseKanaMinuteNumeralCharacters: Set<Character> = Set("いちにさんよごろくしなはきゅうじっ")
    static func startsWithKanaMinutes(_ after: String) -> Bool {
        let characters = Array(after)
        guard characters.count >= 3 else { return false }
        for index in 1..<(characters.count - 1) where characters[index + 1] == "ん" && (characters[index] == "ふ" || characters[index] == "ぷ") {
            return characters[..<index].allSatisfy { multiClauseKanaMinuteNumeralCharacters.contains($0) }
        }
        return false
    }
    // かなで打った 数+次(2次試験 の次に 二次試験 を並べる。kanaHourNumeralStyleOrdered)
    static let multiClauseKanaOrdinalJiSurfacesByReading: [String: String] = ["にじ": "2次", "さんじ": "3次"]
    static let multiClauseKanaHourBeforeCues: [String] = [
        "あさの", "よるの", "ひるの", "ゆうがたの", "ごぜん", "ごご", "あしたの", "あすの", "きょうの", "まいあさ", "まいばん", "まいにち",
        "よなかの", "しんやの", "あさ", "よる", "ゆうがた", "けさ", "こんや",
        // 時刻から時刻まで(10時から8時)の 2 つめ
        "から",
    ]
    static let multiClauseKanaHourCost = 3000
    // 数字の直後の じ の後ろで、時刻と見る付属語(9+じに/9+じです/9+じか)。語が続く形(じ+しけん/たいさく/ひがい)は入れない
    static let digitHourFunctionTails: Set<String> = [
        "に", "には", "にも", "にね", "の", "は", "も", "で", "が", "を", "と", "より", "だ", "です", "でした", "だった", "か", "かな", "ね", "よ",
        "だよ", "だね", "ですね", "ですか", "なら", "でも", "では", "とか", "だから", "なので", "って",
    ]
    static let digitHourCueSurfaces: [(reading: String, surface: String)] = [
        ("はん", "半"), ("すぎ", "過ぎ"), ("まえ", "前"), ("ごろ", "ごろ"), ("ころ", "ころ"), ("ぐらい", "ぐらい"), ("くらい", "くらい"),
        ("から", "から"), ("まで", "まで"), ("ちょうど", "ちょうど"), ("いこう", "以降"), ("いぜん", "以前"),
    ]
    // じ の後ろの読みが時刻の続きか(何も無い/付属語だけ/時刻の手がかり)
    static func isHourTailReading(_ tail: String) -> Bool {
        if tail.isEmpty || digitHourFunctionTails.contains(tail) || multiClauseKanaHourAfterCues.contains(where: { tail.hasPrefix($0) })
            || multiClauseKanaHourAfterNiVerbCues.contains(where: { tail.hasPrefix($0) }) || startsWithKanaMinutes(tail) {
            return true
        }
        return multiClauseKanaHourAfterEventCues.contains { cue in
            tail.hasPrefix(cue) && (tail.dropFirst(cue.count).first.map { !"ゃゅょ".contains($0) } ?? true)
        }
    }
    // 数字の直後の じ(9+じ/9+じから/9+じぐらいに)は 時 を先頭にする。助数詞の 次/字 が前に出て、9+じ が 次、字、時、9+じから が 次から、
    // 9+じぐらいに が 次ぐらいに だった。後ろに語が続く形(2+じしけん の 次試験、2+じたいさくが の 次対策が、2+じひがい の 次被害)は
    // 今までどおり 次 が先。数字は最後の 1 字しか分からないので、400+じ も 時 が先頭になる(字 は 2〜3 番め)。4240、ユーザ報告
    static func digitContextHourOrdered(_ candidates: [String], reading: String, suppressedCandidates: Set<String>) -> [String] {
        guard reading.hasPrefix("じ") else { return candidates }
        let tail = String(reading.dropFirst())
        guard isHourTailReading(tail) else { return candidates }
        // 候補に 時 で始まる形が無いときは作る(7+じすぎ は 次すぎ、字すぎ だけだった)
        func composed() -> String? {
            if digitHourFunctionTails.contains(tail) { return "時" + tail }
            for (cueReading, cueSurface) in digitHourCueSurfaces where tail.hasPrefix(cueReading) {
                let rest = String(tail.dropFirst(cueReading.count))
                if rest.isEmpty || digitHourFunctionTails.contains(rest) { return "時" + cueSurface + rest }
            }
            return nil
        }
        let supplied: String? = tail.isEmpty ? "時" : candidates.first(where: { $0.hasPrefix("時") }) ?? composed()
        guard let hourForm = supplied, !suppressedCandidates.contains(hourForm) else { return candidates }
        return [hourForm] + candidates.filter { $0 != hourForm }
    }
    // かなで打った時刻(9時ぐらいに)には、漢数字の形(九時ぐらいに)も X.14 の順と有無で並べる(4240、ユーザ指定: 9時ぐらいに、九時ぐらいに)。
    // 上位 3 件まで。時刻のノードの表記(9時)の直前が数字のとき(19時 の 9時)は替えない
    static func kanaHourNumeralStyleOrdered(reading: String, candidates: [String], style: NumeralStylePreference) -> [String] {
        // 数+次(2次試験、二次試験)も同じ並べ方にする
        let hours = Set(multiClauseKanaHourSurfacesByReading.filter { reading.contains($0.key) }.map(\.value))
            .union(multiClauseKanaOrdinalJiSurfacesByReading.filter { reading.contains($0.key) }.map(\.value))
        guard !candidates.isEmpty, !hours.isEmpty else { return candidates }
        let pairs: [(arabic: [Character], kanji: [Character])] = hours.sorted { $0.count > $1.count }.compactMap { arabic in
            guard let value = Int(arabic.dropLast()), let unit = arabic.last else { return nil }
            return (Array(arabic), Array((value == 0 ? "零" : kanjiNumeralString(value)) + String(unit)))
        }
        func kanjiVariant(of candidate: String) -> String? {
            var characters = Array(candidate)
            var changed = false
            for pair in pairs {
                var index = 0
                while index + pair.arabic.count <= characters.count {
                    let end = index + pair.arabic.count
                    if Array(characters[index..<end]) == pair.arabic,
                        index == 0 || !multiClauseNumeralCharacters.contains(characters[index - 1]) {
                        characters.replaceSubrange(index..<end, with: pair.kanji)
                        changed = true
                        index += pair.kanji.count
                        // 時刻の直後の 分 も漢数字に揃える(10時15分 → 十時十五分。十時15分 は作らない)
                        var digitsEnd = index
                        while digitsEnd < characters.count, characters[digitsEnd].isASCII, characters[digitsEnd].isNumber { digitsEnd += 1 }
                        if pair.kanji.last == "時", digitsEnd > index, digitsEnd < characters.count, characters[digitsEnd] == "分",
                            let minutes = Int(String(characters[index..<digitsEnd])), minutes > 0 {
                            let kanjiMinutes = Array(kanjiNumeralString(minutes))
                            characters.replaceSubrange(index..<digitsEnd, with: kanjiMinutes)
                            index += kanjiMinutes.count
                        }
                    } else {
                        index += 1
                    }
                }
            }
            return changed ? String(characters) : nil
        }
        var result: [String] = []
        var seen = Set<String>()
        for (offset, candidate) in candidates.enumerated() {
            let variant = offset < 3 ? kanjiVariant(of: candidate) : nil
            let forms = variant.map {
                !style.includesKanji ? [candidate] : !style.includesArabic ? [$0] : style.kanjiBeforeArabic ? [$0, candidate] : [candidate, $0]
            } ?? [candidate]
            for surface in forms where seen.insert(surface).inserted {
                result.append(surface)
            }
        }
        return result
    }
    // 文の終わりの 連用形(中止法)の供給(4120)。小説の断片 かれはをふみ/こしをうかし/こいびとをすて が 負実/雨下し/ステ だった。
    // 連用形を単独で立てる一般の供給は以前に退行 19 件で撤回したので、を/に の直後で入力の終わりまでの区間に限る
    static let multiClauseSentenceFinalContinuativeTopK = 3
    static let multiClauseSingleKanaVariantDeltaPenalty = 4000
    static let multiClauseNaCopulaAsNamePenalty = 4000
    static let multiClauseKanaEchoExemptWordReadings: Set<String> = ["まし"]
    static let multiClauseAjoutSwallowedParticles: Set<Character> = Set("はがをも")
    static let multiClauseAjoutSwallowedStemMaxWordCost = 7000
    // この値より安い辞書の語(入り/おり/またがり)がある区間には足さない。高い語(人名の ふみ、まれな 捩り)は妨げにしない
    static let multiClauseSentenceFinalContinuativeBlockingWordCost = 8500
    // 引用の って で終わる前の語(て形+って/命令形+って/だって ではなく 〜ろって・〜よって・〜なって は除く 成って/因って)
    static let multiClauseQuotativeTteEndings: [String] = ["てって", "でって", "ろって", "れって"]
    static let multiClauseQuotativeTteSayBonus = 1500
    // い形容詞+だ の減点。語末が い の形容動詞・助動詞(綺麗だ/嫌いだ/みたいだ)は成り立つので除く
    static let multiClauseAdjectiveBeforeCopulaPenalty = 3000
    // 文頭の かな さ+漢字の語(さ+気を)。4124
    static let multiClauseSentenceInitialSaSplitPenalty = 3000
    // 仮定形(〜ば)+格助詞 を/が の減点(買えばを。4126)。〜ばの(行けばの話)は成り立つので入れない
    static let multiClauseCaseParticlesNotAfterConditional: Set<String> = ["を", "が"]
    static let multiClauseCaseParticleAfterConditionalPenalty = 3000
    // 意向形+か の直後に来ない格助詞(同じ減点を使う。4127。で は 4129: とちゅうのろうかで が 途中+載ろう+か+で だった)
    static let multiClauseCaseParticlesNotAfterVolitionalKa: Set<String> = ["を", "が", "に", "で"]
    // 助詞の直後の 以内 の減点(車の以内道路 → 車のいない道路。4127)
    static let multiClauseParticlesBeforeNonIinai: Set<String> = ["の", "が", "も", "は", "に"]
    static let multiClauseIinaiAfterParticlePenalty = 3000
    // あ+気 の減点。気が早い 等の句(追加語彙、床 1500)は安いので大きめに(4127)
    static let multiClauseKiAfterInterjectionAPenalty = 6000
    // 打つ の命令形 うて+漢字の語、過去の た+言え の減点(4129)
    static let multiClauseKanjiAfterImperativeUtePenalty = 4000
    static let multiClauseIeAfterPastPenalty = 3000
    static let multiClauseHairuAfterTeFormBonus = 4000
    // もう の直後で 数+助数詞 と取り違える語(もういちだい が もう一代。4134)
    static let multiClauseNonCounterIchiAfterMou: Set<String> = ["一代", "一大", "一第", "一題", "一枚岩"]
    // 副詞の あえて と取り違える 会えて/逢えて/和えて(和えて は 会えて を下げると次に出た。4133)
    static let multiClauseAeteVerbSurfaces: Set<String> = ["会えて", "逢えて", "和えて", "遇えて", "遭えて", "合えて"]
    // 方角の語+の の後ろの ほう は 方(ぼくのうしろのほうに が うしろの法 だった。4133)
    static let multiClauseDirectionNounsBeforeHou: Set<String> = [
        "うしろ", "後ろ", "まえ", "前", "よこ", "横", "みぎ", "右", "ひだり", "左", "うえ", "上", "した", "下", "おく", "奥", "むこう", "向こう",
        "そと", "外", "うち", "内", "なか", "中", "きた", "北", "みなみ", "南", "ひがし", "東", "にし", "西",
    ]
    // 会えて の後ろで 会う 意味に決まる語(会えてよかった/会えて嬉しい/会えて幸せ。4133)
    static let multiClauseAfterAeteMeetingTails: [String] = ["よかっ", "良かっ", "嬉し", "うれし", "幸せ", "しあわせ", "光栄", "本当", "ほんとう", "ほんと", "ホッと", "ほっと", "楽しかっ", "たのしかっ"]
    // 意向形+を の減点(4129)
    static let multiClauseWoAfterVolitionalPenalty = 3000
    static let multiClauseNaAdjectiveEndingInI: [String] = ["みたい", "嫌い", "きらい", "綺麗", "奇麗", "きれい", "幸い", "違い"]
    // 後ろが に だけでは時刻にしない読み(よく使う同音の語がある: 惨事に/十字に/虹に/一時に/二次に)。ほかの読み(はちじに/ろくじに/ごじに)は に でも時刻
    // くじ(籤)/れいじ(例示)も(4121 のレビュー)。ごじ(誤字)は入れない: 入れると ごじにおきる が ゴジに起きる(カタカナの語)になる
    static let multiClauseKanaHourCollidingReadings: Set<String> = ["さんじ", "じゅうじ", "にじ", "いちじ", "きゅうじ", "くじ", "れいじ"]
    // 動詞の辞書形+禁止の な(+よ/ー/あ)で終わる文(飛ばすなよ/走るな)。とばすなよ が と+バス+な+よ だった(飛ばす→な の組が LM に薄い。4118)
    static let multiClauseProhibitiveNaAfterDictionaryFormBonus = 2000
    // 彼は(1 語の seed、または 彼+は)の直後に 助詞 1 字 は来ない(かれはが/かれはは/かれはとの が 彼はが/彼はは/彼はとの だった。枯れ葉 の読み。
    // 小説の検査 4118)。彼はとても/彼はのんびり のように助詞で始まる語は 1 字でないので変えない
    static let multiClauseParticlesNotAfterTopicHa: Set<String> = ["が", "は", "を", "と", "の", "も", "に", "へ"]
    static let multiClauseParticleAfterKarehaPenalty = 5000
    static let multiClauseKanaPronounSurfaces: Set<String> = ["ぼく", "わたし", "あたし", "おれ", "きみ", "かれ", "あなた", "これ", "それ", "あれ"]
    static let multiClauseVowelStemNegativeConjecturePenalty = 2500
    static let multiClauseGodanDictionaryFormTails: Set<Character> = ["う", "く", "ぐ", "す", "つ", "ぬ", "ぶ", "む", "る"]
    // サ変動詞の 〜する(活用の 1 語)の直後の と(会話すると/確認すると)。条件の と として最もよくある形なのに、会話する→と が
    // 2599 で、でかい(登録語の床)+羽+すると(同)に 234 負けていた(定数は 形容詞+方 と同じ水準。4107、ユーザ報告)
    static let multiClauseToAfterSuruVerbCost = 1500
    // 述語(活用の語・辞書形)の直後の ママ は まま(わからないまま が わからないママ。この/その/あの+ママ は 4094 で組ごとに下げていた。4111)
    static let multiClauseMamaAfterPredicatePenalty = 4000
    // 連体詞の 小さな/大きな/おかしな/いろんな の直後に格助詞は来ない(ちいさなにわに が 小さな+に+ワニ。小さな→庭 の値が高く、
    // 小さな+に が安かった。小説の全文の検査 4112)。こんな/そんな(こんなに/そんなは)は副詞の形があるので入れない
    static let multiClauseAdnominalWithoutParticleSurfaces: Set<String> = ["小さな", "ちいさな", "大きな", "おおきな", "おかしな", "いろんな", "色んな"]
    static let multiClauseCaseParticleAfterAdnominalPenalty = 4000
    // て形の直後の イカれ…(おいていかれそうになる が 置いてイカれそうになる、つれていかれた が 連れてイカれた。活用の語の定額が同点で、
    // 辞書の イカれる が 行く の受け身より先に並んでいた。4112)。語だけの いかれてる(イカれてる)は変えない
    static let multiClauseIkareAfterTeFormPenalty = 3000
    // 文の終わりの さ は終助詞(そうなのさ が そうなの差、いくのさ が 行くの差、だってさ が だって差。4112)。説明の の(述語・かなの語の
    // 直後の の)と下の語の直後の 差 を下げる。名詞+の+差(身長の差)は変えない
    static let multiClauseFinalSaPrevSurfaces: Set<String> = ["だって", "って", "なの", "んだ", "のだ", "だ", "よ", "わ", "ね", "から", "けど"]
    static let multiClauseDifferenceAfterFinalFormPenalty = 3000
    static let multiClauseKanaPredicateTailsBeforeFinalSa: Set<Character> = ["な", "る", "た", "い", "う", "だ"]
    // 五段の意志形+っと(読もっと/書こっと/帰ろっと)の っと の直前のかな(お段)。この形の活用の語は文の終わりでだけ立てる
    // (MultiClause.swift の isMidSentenceVolitionalTto。4110)。一段の よっと(食べよっと。2534)は今までどおり
    static let multiClauseVolitionalTtoStemTails: Set<Character> = ["お", "こ", "ご", "そ", "と", "の", "ぼ", "も", "ろ"]
    // かな あった(ある の過去)は 会った/合った/遭った より先(3715、ユーザ指定: せっていあった→設定会った だった。一般則)。
    // 派生の た形は同点(供給順で 会った が先)なので、かな側に小さく加点して同点を割る。に→会った のような観測 bigram は残る
    static let multiClauseKanaAttaTieBreakBonus = 300
    // も+動詞 と読めるカタカナ語(モデル=も+出る)と、その直後で減点する長音の終助詞(3722、ユーザ指定: もでるよー→も出るよー)。
    // カタカナ語一般(メールよね/ルールよー)には掛けない(読みの る で述語扱いのクランプは正当な口語を支えている)
    static let multiClauseMoVerbLookalikeKatakanaNouns: Set<String> = ["モデル"]
    static let multiClauseLongFinalParticleReadings: Set<String> = ["よー", "ねー", "なー", "よね", "よねー", "かなー"]
    static let multiClauseMoVerbLookalikeBeforeLongFinalPenalty = 4000
    // 接続助詞(かな)の直後の文末「な」は言いさしの正当な言い回し(だけどな/けどな/のにな/しな。3555、ユーザ報告:
    // 300えんだけどな→円だけドナ)。文末 な の 2 つの減点(非述語直後 3000+形容動詞でない名詞直後 3000)が けど の後ろにも
    // 掛かり、だけ+ドナ(人名)の割れ 11951 に だ+けど+な 7491 が 13491 で負けていた
    static let multiClauseConjunctiveParticlesBeforeFinalNa: Set<String> = [
        "けど", "けれど", "けれども", "だけど", "ですけど", "し", "のに", "ので", "が", "から", "って", "とか"
    ]
    // 接尾の 屋 は「その語+屋」が語として実在するときだけ立つ(本屋/花屋/ラーメン屋)。
    // 実在する複合はたいてい辞書に 1 語で載るか、bigram(ラーメン→屋 1247)が観測されている。
    // 観測が無い相手に付く 屋 は分割の産物で、並立・終助詞の や を食う
    // (きりかきや→切り欠き屋。ユーザ報告 2873)。1 字の 屋 ノードに限って減点する
    static let multiClauseTradeSuffixKanjiWithoutEvidencePenalty = 2500
    // 接尾の 語(ご)も同じ扱い(3322)。単独の 語 は LM ではほぼ言語名の後ろ(英語/日本語/オック語 …、
    // bigram 432 通り)にしか立たず、語→版(英語版/日本語版)の bigram が 1619 と極端に安い。
    // そのため観測の無い相手に付いた 語 が はん→版 を連れて名詞を割る(しろごはんより→白+語+版+より。
    // ご飯→より の bigram が未観測なのも重なり、白+ご飯 が先頭どころか候補から消えた。ユーザ報告 2026-10-03)
    static let multiClauseLanguageSuffixKanjiWithoutEvidencePenalty = 2500
    // 隙(すき)の前に立つ語は LM では その/後/な/ない/た/の/いる/、/に/は の 10 通りだけで、名詞の直後は無い
    // (一瞬の隙/油断した隙/その隙)。名詞+隙 は 好き の同音の取り違えで、うどんすき→うどん隙 になっていた
    // (ユーザ報告 2026-10-03)。述語・助詞以外の直後で bigram 実績が無ければ減点する(3329)
    static let multiClauseGapNounWithoutEvidencePenalty = 2500
    // 助詞の読みを持つ 1 字漢字のガード(2876)。この読みのときは bigram が観測されていても
    // 読み別 word_cost を下限にする。は→波(wc 9103、主読み なみ)のような表層は、
    // 複合語(青海波)の統計で bigram だけ極端に安くなり、助詞の は を跨ぐ
    static let multiClauseParticleReadingsForKanjiGuard: Set<String> = ["は", "が", "を", "に", "へ", "と", "も", "の"]
    // 名詞直後の ほしい への減点(定義位置の транз コメント参照)
    static let multiClauseNounHoshiiPenalty = 2000
    static let multiClauseInflectionMaxSegmentReadingCount = 12  // 活用派生を試みる span 長上限
    // 活用ルールの readingSuffix 末尾文字。span がこのどれかで終わる時だけ活用派生を試みる
    // (ルール全走査の回数を抑える事前フィルタ)。
    // 1 字ずつ入れて作る(3491)。Set(配列) は配列の長さ(活用規則 約 1 万)ぶんの入れ物を確保するので、
    // 中身が数十字でも 278KB を占めていた(実機のメモリグラフ 2026-10-10)。順に入れれば中身の数に見合う大きさ(数 KB)で済む
    static let inflectionRuleSuffixLastCharacters: Set<Character> = {
        var characters = Set<Character>()
        for rule in KanaKanjiConverter.allInflectionRules {
            if let last = rule.readingSuffix.last {
                characters.insert(last)
            }
        }
        return characters
    }()
    static let multiClauseBOSMarker = "<BOS>"
    static let multiClauseEOSMarker = "<EOS>"
    // LM コスト定数(cost = -logP × scale, scale=500 で学習)。sim_lm.py で検証した値と一致させる。
    static let multiClauseBackoffCost = 500         // bigram 未観測・unigram 既知
    // 会話的時相名詞の unigram キャップ(表層→キャップ値)。Wikipedia コーパスは
    // 昨日(uni 6869)を 機能(4237)より、最近(5294)を 細菌(5259)より過小評価し、
    // 昨日→は1126/最近→は1138 の実 bigram 優位すら uni 差が飲み込む(きのうは→機能は、
    // さいきんは→細菌は)。値は同音競合との均衡で表層ごとに調整する:
    // - 昨日 4300: 機能+backoff(4737)より安く、機能→が1112(昨日→が未観測)よりは弱い
    //   → きのうが→機能が は保たれる
    // - 最近 5000: 細菌→は1097 には勝ち(cap+1138 < 5759+1097 ⇔ cap<5718)、
    //   細菌→が1334 には負ける(cap+2533 > 7093 ⇔ cap>4560)→ さいきんが→細菌が 維持
    // 検索機能 等の複合は bigram 分岐が勝つ。unigram 分岐限定のキャップ。
    // LM(Wikipedia/Sudachi A単位)がトークン分割していて unigram を持たない日常語(その他 は その/他)。
    // 辞書にも無く seed だけが供給するため連文節では dictUnknown(8700)になり、その+た+も
    // (3251+2602+5041=10894)に その他+も(8700+3172=11872)が負けて そのたも が先頭だった(2722)。
    // 日常頻出の名詞相当の値を unigram の代わりに置く(seed で人手選別済みの表層のみ)
    static let multiClauseLMSplitCompoundUnigramSubstitutes: [String: Int] = [
        "その他": 6000,
        // 何円(なんえん): 何+助数詞のうち LM に無いのはこれだけ(何人 6251/何回 6411/何日 6940/何時 6911/何個 7537)。
        // Sudachi wc 5000 の常用語なのに dictUnknown 8700 になり、なんえんさつ が 何円+札 でなく 何+円札(収穫底値の姓 円札)で
        // 成立していた。人名の断片減点(2845)で 円札 が沈むと 南苑札 に化けたため、何人/何回 と同じ水準を置く
        "何円": 6300,
        // とか(並立・例示の副助詞): LM 未収録(なんか 6450/なんて 6078 は有る)で、文頭や bigram の無い直後では dictUnknown
        // 8700 になり、とかきくんだろう が と+角く(かきい/角い の誤読み派生)+んだろう に負けていた(ユーザ報告 3238)。
        // 文中の bigram が期待される位置は複合助詞クランプ(multiClauseCompoundParticles)が担う
        "とか": 6300,
    ]
    // 補助語彙(vin)の語ごとの値段の上限(3738。learningBOX 確認表 3697 の [直す]、ユーザ判定「文脈で上げて
    // (multiClauseSupplementalFrameHeads)、それで直らなかった語は全体で上げる。既存のテストが落ちる語は除く」)。
    // vin の語の多くは LM に無く 8700 で、とパーク/後ブレ/とノート/離存/乗るて のように切れ端や同音語に負けた。
    // 値は 3695 で試した外来語の上限と同じ 7000(常用の漢字語の LM+500 より高く、同じ読みの日常語は追い越さない)。
    // タナ は 棚(6523+500)と僅差になるので 7500(固有名の並びの加点 3000 があるときだけ 棚 を越える)
    static let multiClauseSupplementalWordCostCaps: [String: Int] = [
        "Topaque": 7000, "トパーク": 7000, "Gobelet": 7000, "ゴブレ": 7000, "Tonneau": 7000, "トノー": 7000,
        "Lison": 7000, "リゾン": 7000, "Brun": 7000, "Dão": 7000, "Moll": 7000, "Syrah": 7000, "Gamay": 7000, "ガメイ": 7000,
        "Glera": 7000, "グレーラ": 7000, "Matakana": 7000, "マタカナ": 7000, "Kent": 7000,
        "ノルテ": 7000, "Norte": 7000, "動ビン": 7000,
        "タナ": 7500, "Tannat": 7500,
        // 確認表 3697 の 5 回めの回答(固有名詞の節の [直す]、3776)。語彙にあるのに LM に無く 8700 で、蹴るな+ー/江須賀/まで+ら/
        // くれ+多糖/外論/瑠江+だ/から+住み に負けていた語。同じ読みの日常語が無いものだけ(ソレラ=それら、コトナリ=異なり、
        // トカイ=都会、ドウロ=道路 などは読みの手掛かりで差し替える)
        "Kerner": 7000, "ケルナー": 7000, "esca": 7000, "エスカ": 7000, "Madeira": 7000, "マデラ": 7000, "Crete": 7000, "クレタ": 7000,
        "Cereza": 7000, "セレサ": 7000, "Sotolon": 7000, "ソトロン": 7000, "Rueda": 7000, "ルエダ": 7000, "カラスミ": 7000,
        // Gin は 陣(語コスト 6211)と同じ水準に(3739、ユーザ判定: 陣 はそう頻度が高くないので文脈に関係なく同じ水準。
        // Ginはビフィーター/製法はGinに似て が 陣 だった)。どれを採るかは前後の bigram で決まる。ジン(LM 6722)まで上げると
        // 接尾の 人(じん)を越えて トラキアジン/大阪ジン になったので Gin だけ(ラテン文字が先・カタカナが 2 番め)
        "Gin": 6200,
        // ソノマ/Sonoma は語コストが収穫底値(11000)で 9500 に床上げされ、その+間(ま)/その+まで+も に負けていた(3739)
        "ソノマ": 7000, "Sonoma": 7000,
        // 一般語でも、確認表 3697 の [直す] で文脈に関係なく上げると決めた語(3739、ユーザ判定)。
        // 貴腐 は 寄付 よりかなり優先(寄付 は サ変動詞の文脈で負けない)。仔牛 は seed 順の加点(2200、2880)があるので上限は置かず、
        // 孔子/光子 を同音の降格で下げる(上限 6600 と加点で 4400 になり こうしをつとめる が 仔牛を務める になった)
        "貴腐": 5500,
        // 確認表 3801 の [直す](3804): 同じ読みの日常語が無い語。Abricot は辞書の 炙子(8700)と同点、Taille は 耐油(8700)と同点
        "Abricot": 7000, "Taille": 7000, "Ambré": 7000, "Jurançon": 7000,
        // Trocken は カタカナの トロッケン と同点(8700)で後ろに並んでいた(ラテン文字が先。3806)
        "Trocken": 7000,
    ]
    static let multiClauseConversationalTemporalNounUnigramCaps: [String: Int] = [
        "昨日": 4300,
        // 今日(会話最頻)が 経(お経4660)/教派(6278)等に unigram(5041)で競り負ける
        // (きょうはなして→経話して/教派なして)。昨日と同水準へ
        "今日": 4300,
        "最近": 5000,
        // 警察犬(7537)が Wikipedia バイアスの 警察権(7334)に負ける(なはのけいさつけん→那覇の警察権。ユーザ指定 3649)
        "警察犬": 7200,
        // 来週(会話最頻)が Wikipedia バイアスの 来襲(6869)に unigram(7792)で負ける
        // (らいしゅうあたり→来襲当)。来襲 を下回る水準へキャップ
        "来週": 6000,
        // 上げる(会話最頻)が 挙げる(5399=例を挙げる のWikipediaバイアス)に unigram(5806)で
        // 負ける(彩度挙げる 等)。bigram実績のある 例を挙げる 等は bigram 優先で無傷
        "上げる": 5300,
        // 本気(会話最頻)が Wikipedia バイアスの 本機(6193=航空機・車両の記事の「本機は〜」)に unigram(6228)で 35 負ける。
        // ほんきになる は 本+気になる(床)の経路が 本気 に見えていただけで、床を外す(3634)と 本機になる が先頭になった
        "本気": 6100,
        // 支度(日常語)は LM で底値(7995)、前後の bigram も 1 つも無く、どこでも 8495 になる。する+たい の し+たく(7194)に負けて
        // したくをする が し宅をする、でかけるしたく が 出かけるしたく だった(ユーザ報告 3952)。掃除(6433+500)に近い水準に置く。
        // misc.plist への登録(床 1500)は したくない/したくなる/やすくしたくない が 支度ない… になるので使わない:
        // たく→ない 450/たく→て 882 の bigram が する+たい を守れるのは 支度 が 5600 より高い間だけ(したくて: 7194+882 対 値+2500)。
        // 6800 は したくはない(し+たく+は 9095)をかなのままにする値(6500 だと 支度はない になった)。支度はできた は 動詞で決まる名詞の表 で出す
        "支度": 6800,
        // 間抜け/マヌケ(日常語)は LM で 7590、前後の bigram も無い。わかってないのがまぬけすぎる が の+ガマ(の→ガマ 5955)+抜けすぎる
        // (派生 7200)に 463 負けて 分かってないのガマ抜けすぎる だった(ユーザ報告 3954)。2 つは同じ値にする(マヌケ を高くすると
        // じぶんがまぬけなこといった の 2 番めが 時分が間抜けな… になった。同じ値なら 間抜け、マヌケ の順に並ぶ)
        "間抜け": 6000, "マヌケ": 6000,
        // 暇(会話最頻)は LM で 7101、前後の bigram もほとんど無い。日(5549)/非(は→非 3750)+まだ(4000)に負けて
        // ひまだなあ が 日まだなあ、きょうはひまだ が 今日は非まだ、ひまだけど が 日まだけど だった(4102、言い回しの検査)
        "暇": 5000,
        // 富良野 は語コスト 9219 で、フラ(7505)+のに(登録語の床 1500)に負けて ふらのに が フラのに だった(4103、ユーザ報告)
        "富良野": 6000,
        // 小説の全文の検査(4105)。文の中だけ同音語に負けていた日常の語(語だけのときは先頭)。廊下(LM 7421)は 老化(6511)に
        // (うすぐらいろうかを が 薄暗い老化を)、信州(9094)は 真宗(7401)に(なつのしんしゅうの が 夏の真宗の)負けていた
        "廊下": 6300, "信州": 5800,
        // 視線(LM 6516)は 支線(5443)に(するどいしせん が 鋭い支線、しせんがあった が 支線があった)、全身 は 前身 に
        // (ぜんしんのかんかく が 前身の感覚)負けていた(小説の全文の検査 4106)
        "視線": 5300, "全身": 5600
    ]
    // 上の表の語のうち、語+助詞 の先頭を語だけの先頭にそろえる処理(singleTopLeadBeforeParticle)の対象に残す語。あの処理は時を表す語
    // (昨日/最近。助詞ごとに手で調整済み)を外すために上の表を見ているので、表に足しただけで ろうかが が 老化が、ろうかは が 狼火は に
    // 戻った(4105)
    static let multiClauseCappedNounsKeepingSingleTopLead: Set<String> = ["廊下", "信州", "視線", "全身"]
    // 単漢字名詞→動詞の無助詞接続の減点。日本語で名詞が動詞に直接続くには助詞が要る
    // (どうみせる→同見せる/道見せる の 同/道 は音読み接辞で、主語・目的語として裸で
    // 動詞の前に立たない)。A単位分割由来で接辞断片の unigram は安く(同4323 ≪ どう4771)、
    // 床上げ(wc)後も どう(かな識別の床 5271)を279差で下回るため、文法側から減点する。
    // 減点は「単漢字+動詞」の候補同士では等しく掛かり相対順を変えない(花咲く/腹減った 等の
    // 助詞落ち口語は競合もかな識別=床上げ済みのため逆転しない)。かな識別を wc で安くする
    // 案(どう=4200)は そうしん→そう+しん 等の語中分断を生むため不採用(2118検証)。
    static let multiClauseSingleKanjiNounBeforeVerbPenalty = 600
    // 辞書形動詞(終止形。描く/走る/見る 等)の直後に して/する/した は非文法(正しくは て形 描いて)。
    // 描くして/走るして のような誤合成を強く減点し、隠して(かくす て形)等の正しい経路に譲る。
    static let multiClauseDictionaryFormPlusSuruPenalty = 5000
    // コピュラ終止「だ」(単独ノード)の直後に動詞(活用派生/辞書形述語)が続くのは文中では
    // 非文法(災厄だ+蹴落として 等。正しくは だけ+落として)。引用(だと言った)は と を挟むので無傷。
    static let multiClauseCopulaDaBeforeVerbPenalty = 4000
    // コピュラ終止「だ」直後の漢字名詞(芯だ例/芯だ人)の減点。死んだ(派生 7200)+例 と 芯(6228)+だ+例(だ→例 3809)の差を埋める幅(2836)
    static let multiClauseCopulaDaBeforeNounPenalty = 3000
    // 並列助詞「や」(単独かなノード)の直後に敬称「さん」(読み)が続くのは 〜屋さん の誤分割
    // (くすりやさん→薬や+さん)。正当な並列(田中や佐藤さん)は間に名詞が挟まり直接遷移しない。
    static let multiClauseParallelYaBeforeSanPenalty = 4000
    // 辞書/変換にはあるがコーパス(LM)未収録の語。unigram 最大(8139)+バックオフ(500)より
    // 上に置き「どの既知語よりレア」として扱う。以前の 6000 は LM 中央値(7649)より安く、
    // 八津(OOV)が 奴(unigram 5963)に勝つ・ちゃ〜んと が ちゃんと に勝つ等の OOV 逆転を
    // 起こしていた。候補バー(単一経路)には引き続き全辞書候補が並ぶため、レア語は手動選択
    // +学習(curated 1500)で救済される。
    static let multiClauseDictUnknownCost = 8700
    // X.9 の書きかえを 本来の漢字 へ戻すのは語の終わりだけ(別の語にまたがる 未知能力→未智能力 を防ぐ)だが、決まった複合語の
    // 後ろの字はここに挙げて語の途中でも戻す(蒸溜酒 が 本来の漢字を先に でも 蒸留酒 だった。learningBOX 検査 3693 の [直す])
    static let kanjiRewriteCompoundTailsAllowingRewrite: [String: Set<Character>] = [
        "蒸留": ["酒", "所", "器", "水", "液", "塔", "釜", "法"]
    ]
    // 丁寧接頭辞合成(b3: お+宿り→御宿り 等)のノードは、同スパンに実辞書語(収穫底値未満)が
    // ある場合に小さく後置する。LM未収録同士だと双方 dictUnknown(8700)の同点になり、合成の
    // 御宿り が実辞書語 親鳥(おやどり)と先頭を争ってしまう(2421)。お店/お見せ のような
    // 「辞書語も合成も正当」なスパンでは、この差は bigram 実勢があれば覆る水準に留める。
    static let multiClausePoliteSupplementDemotion = 200
    // 丁寧接頭辞合成(b3)のノード(同区間に同じ表層の辞書語が無いもの)が、助詞を挟まず漢字・カタカナで終わる語の
    // 直後に立つときの減点。名詞の直後にいきなり ご/お が付く形(ワイン用ご優先/会議ご案内)はまず無い。
    // わいんようごゆうせん が ワイン+用+ご優先 で、ワイン+用語+優先 に 100 ほどの差で勝っていた(4031、ユーザ報告)。
    // 本日ご来場/後日ご連絡 のような時の名詞の後ろは正当なので、禁止でなく差を覆す程度に留める。
    // 助詞・かなの後ろ(皆様にご案内)と文頭(ご案内します)は対象外
    static let multiClausePolitePrefixAfterBareNounPenalty = 1000
    // 丁寧接頭辞の合成ノード(ご不明/お返事)から出る組を語幹(不明/返事)でも引くときの、語幹の語 LM の値段の上限(4096)。
    // 不明 4894/意見 4972/依頼 5094/面倒 6148/返事 6225/丁寧 6286/感想 6366 は通し、異形 6422/畏敬 7022 は通さない
    static let multiClausePolitePrefixStemMaxUnigram = 6400
    // 上の減点に足す分(読みが ご で始まるときだけ)。ご+サ変名詞+する(ご確認します)を作るようにした(4031)ので、名詞の後ろでは
    // 接尾の 後+確認します と競い、しょくじごれんらくします が 食事ご連絡します、みっかごれんらくします が 三日ご連絡します になった
    // (食事 の後ろで ご連絡します 15717 と 後+連絡します 16846 の差 1129)。名詞の直後に ご〜 が来るのは副詞のように使う語
    // (isAdverbialNounBeforeGoPolite)の後ろだけなので、それ以外は 後 と読ませる
    static let multiClauseGoPoliteAfterGoSuffixHostPenalty = 3000
    // 名詞のまま副詞のように使い、直後に ご〜 が来る語(本日ご来場/後日ご連絡/別途ご案内/早速ご連絡)。
    // 日/回/度 で終わる時の語は数を含まなければ対象(本日/先日/今回/再度)。数を含む 三日/2回 は 後 を取る(三日後)
    static let adverbialNounsBeforeGoPolite: Set<String> = [
        "別途", "早速", "直接", "随時", "至急", "早急", "順次", "個別", "事前", "今後", "一度", "先程", "後程",
        "是非", "何卒", "特別", "全員", "皆様", "各位",
    ]
    static func isAdverbialNounBeforeGoPolite(_ surface: String) -> Bool {
        if adverbialNounsBeforeGoPolite.contains(surface) {
            return true
        }
        // 頭の字は時を指すものに限る。末尾だけで判定すると 向日(こうじつ)まで通り、こうじつごれんらくします が
        // 向日ご連絡します になった(4034、ユーザ報告)。数を含む 三日/2回 は頭の字で外れる
        guard surface.count == 2, let first = surface.first, let last = surface.last,
            "日回度".contains(last) else {
            return false
        }
        return adverbialTimeNounHeads.contains(first)
    }
    static let adverbialTimeNounHeads: Set<Character> = [
        "本", "先", "後", "前", "翌", "当", "明", "昨", "今", "毎", "再", "初", "次", "同", "各", "例", "近", "過",
    ]
    // 呼びかけ+あいさつ(部長お疲れ様です)。あいさつの直前は人物・役職の名詞(multiClausePersonNounSurfaces/敬称の接尾)を上げる。
    // ぶちょうおつかれさまです が 不調お疲れ様です だった(文頭の 不調 6891 と 部長 7078 の差 187。4031、ユーザ報告の検査で発見)
    static let multiClauseGreetingAfterAddressPrefixes: [String] = ["お疲れ", "ご苦労", "お世話", "お久しぶり"]
    static let multiClauseAddressBeforeGreetingBonus = 1000
    // 助数詞の無い 第+数(第1/第一。4038)。X.14 の順の形への加点
    static let multiClauseBareOrdinalNumeralStyleBonus = 800
    static func isBareOrdinalNumeral(_ surface: String) -> Bool {
        guard surface.hasPrefix("第"), surface.count >= 2 else { return false }
        let body = surface.dropFirst()
        return body.allSatisfy { $0.isASCII && $0.isNumber } || body.allSatisfy { multiClauseKanjiNumeralCharacters.contains($0) }
    }
    static let multiClauseTaninAsHitoPenalty = 3000
    // 回数を問う語の直後の動詞(何回来たら/何度言ったら。4038)
    static let multiClauseCountQuestionSurfaces: Set<String> = ["何回", "何度", "何遍", "数回", "数度"]
    static let multiClauseVerbAfterCountQuestionBonus = 2500
    // 収穫底値(wc>=10000)の丸ごとエントリの連文節コスト。単文節の harvestTier 降格
    // (CandidateScore.harvestTierDictionary)の連文節版。レア名前収穫(廉梛/月叶 等)は
    // 正規の未知語(8700)や活用派生(7200)より信頼が低く、放置すると されんな→
    // 実用化さ+廉梛 のような名前断片が正規の派生+助詞を逆転する。
    static let multiClauseHarvestTierUnknownCost = 9500
    // 読み跨ぎ unigram 借用の一般遮断(2386): LM unigram は表層キーで読みを持たず、
    // レア読みが主読みの実績にタダ乗りする(後(うしろ)8932 が 後(あと系 min3995)の
    // uni3529 を借用、充て(みて)←あて 等)。「この読みの word_cost − 表層の全読み最安
    // word_cost ≥ 本閾値」なら unigram を信用せず word_cost を下限にする。読み≤2字は
    // 短span床(multiClauseRareReadingFloorMaxReadingCount)が既に適用済みのため、
    // 本規則は従来「解像度 保護」で床を免除していた読み3字以上の穴を埋める
    // (解像度 は単一読みで乖離0=無傷)。seed 掲載語は人手選別のため免除。
    static let multiClauseCrossReadingUnigramGapThreshold = 2500
    // 辞書ビルドの補助語彙既定コスト(tools/build_kana_kanji_sqlite.py の
    // DEFAULT_SUPPLEMENTAL_VOCAB_COST)。word_cost がこの値ちょうどの行は
    // 「その(読み,表層)のコスト実証が無く既定値を置いただけ」の印で、Sudachi が
    // 実コストを持つ行(和子(かずこ)8710 等)とはっきり区別できる。
    static let multiClauseGeneratedVocabDefaultWordCost = 7500
    // 生成既定コストのままの人名(名)読みが、表層の主読みが稼いだ unigram を借りるのを
    // 止める乖離。表層により安い別読みがある(=常用語としての実績はそちらの読み)なら
    // 借用させず dictUnknown に置く。いつおきたか → いつ興隆(興隆(おきたか)7500 が
    // こうりゅう(6518)用の unigram 6406 に乗って いつ+起きた+か を跨いでいた)。
    // 本閾値 500 で該当するのは実測 71 組(利用(としもち)/成立(しげたつ)/正月(まさつき)/
    // 通用(みちもち) 等)で、すべて生成人名読み。実コストを持つ 和子(かずこ)/一樹(かずき)/
    // 一夫(かずお) は word_cost が 7500 でないため無傷(2923)
    static let multiClauseGeneratedNameReadingCrossReadingGap = 500
    // カタカナ強調判定の比較対象から「別読みからの借用」を外す閾値(2987)。この読みでの word_cost が
    // 全読み最小より この幅以上 高い候補は、その読みの語ではない(でま→手間: 9327 対 最小 6955=差 2372)。
    // 主読みの語は差 0(きもち→気持ち 3592=最小)なので残る
    static let multiClauseKatakanaAlternativeCrossReadingGap = 1000
    // curated ノードの EOS 遷移上限。かな正書の口語語彙(でかい 等)は X→EOS bigram が
    // Wikipedia文語コーパスに無く、出口で dictUnknown(8700)を払わされて断片連結
    // (出+会: 会→EOS 1571)に逆転される。人手で正書登録した curated は文末利用も
    // 信頼できるため、EOS 遷移を接続コスト級に抑える。
    static let multiClauseCuratedEOSCost = 3000
    // 短spanレア読み床上げ: LM unigram は表層のみで読みを見ないため、頻出表層×レア読み
    // (見(み)8055/店(たな)11947/三田(みた)8247 等)が不当に安くなり断片連鎖を作る
    // (むかしみたな→昔見店 等)。bigram 未観測時、短spanの漢字表層は
    // max(unigram+バックオフ, word_costs) で評価する — Sudachi(読み別)と LM(表層のみ)の
    // 高い方を採る。両者が食い違う(=表層が別読みや語幹断片として頻出なだけ)の時だけ
    // 自動で効き、真に頻出の読み(目(め)wc4477<uni+bo 等)は max が no-op で無影響。
    // 閾値方式(8000)は み一族(身6730/実7722/見8055…)の繰り上がりに勝てず廃止した。
    // 条件の意図:
    // - 読み1〜2文字限定: 長い読みで wc だけ特異的に高い正読み(解像度(かいぞうど)14076)を
    //   巻き添えにしない。断片連鎖の部品は実質短spanのみ。
    // - 漢字表層に加え、かな識別(surface==reading)にも適用する: コーパスのA単位分割は
    //   補助動詞のかな(してみた→し/て/み/た)も断片化するため、み(み)wc9225 のような
    //   かな識別が uni+bigram(み→た 1010)で激安チェーンを作る(むかしみたな→昔みたな)。
    //   ただし助詞・助動詞類(下の除外リスト)は正当な高頻度かなであり、薄マージン経路
    //   (じょやのかね 71点差等)を動かさないため除外する。
    // - カタカナ断片は既存のカタカナ化ペナルティが受け持つ。
    // - bigram 観測時は文脈の実証があるので免除。レア語自体は単文節+学習で選択可能。
    static let multiClauseRareReadingFloorMaxReadingCount = 2
    static let multiClauseKanaIdentityFloorExemptReadings: Set<String> = [
        // 格助詞・係助詞(multiClauseCaseParticleSurfaces と同梱+複合の部品)
        "に", "を", "が", "へ", "と", "で", "は", "も", "の",
        "から", "まで", "より",
        // 終助詞・間投助詞(や は除外しない: multiClauseFinalParticleReadings にも無く、
        // 文頭の や(uni 2998)が 後世 等と組む接着剤ジャンクになる(やこうせいのどうぶつ→
        // や後世の動物)。並立助詞 AやB は bigram 観測で床上げ免除されるため実害なし)
        "ね", "よ", "な", "か", "わ", "さ", "ぞ", "ぜ", "し",
        // 助動詞・接続の頻出かな(A単位分割で正当に頻出するもの)
        "た", "て", "だ", "ん", "う", "ない", "ます", "です", "たい", "てる",
        // かな正書の超高頻度語。する(uni2658)が床上げで 擦る(7334)に負けて
        // するのね→擦るのね、あれ(wc7195床)が文語已然形 有れ(OOV7200)に負けて
        // あれがはじめて→有れが初めて になっていた(ユーザー報告 2618)
        "する", "あれ",
        // 形式名詞・副助詞(かなが正書。wc はず=6777/だけ=5947 の床上げで断片に負けていた。
        // しか は wc6838 の床上げで さん|しか|儲からない が さん|しかも|受からない に
        // 負けていた(大家さんしか儲からない 2529)
        "はず", "だけ", "しか",
        // 存在動詞 ある はかなが正書(uni ある2698≪有る6303)だが wc6465 の床上げで
        // 有る(bigram 有る→の1692)に負けていた(あるのね→有るのね)。頻出の自立語で
        // 断片ではないので床免除(なる/いる は LM 優劣が異なるため個別のまま)
        "ある",
        // 終助詞の長音形(のー は wc10379 の床上げで、外来語 ノー(wc2627)+EOS減点3000
        // を116差で下回れなかった。uni 6925 は実勢なので床免除で ノー に勝つ)
        "のー",
        // 複数接尾辞(彼ら/子供ら 等。A単位分割で 彼+ら と割れる正当な頻出かな)
        "ら",
        // うまい はかな正書(seed かな先頭済み)。床上げ(wc)で 上手い/旨い に負けて
        // 助詞直後(はうまいなあ→は上手いなあ)だけ漢字化していた(ユーザ報告 2647)
        "うまい",
        // なる(補助動詞・変化動詞、かな正書): LM は なる 3405 ≪ 成る 5822 なのに、かな識別の
        // 短span床(wc 8021)で 成る(7966)より重くなり なるといいなー→成るといいなー、
        // なるのか→成るのか になっていた。鐘が鳴る は が→鳴る bigram(4741 < なる 5110)で保たれる
        // (ユーザ報告 2673)
        "なる",
        // ほぼ(副詞、かな正書): LM は ほぼ 4604 ≪ 保母 7406 なのに、かな識別の短span床(wc 9044)で
        // 保母(7400)より重くなり ほぼかわらない→保母変わらない、ほぼかわんない→保母買わんない に
        // なっていた(ユーザ報告 2887)
        "ほぼ",
    ]
    // 接尾の がる を単独で活用したかな(がり/がっ/がら/がる/がれ/がろ で始まる活用派生のかな)の上乗せ(4001)
    static let multiClauseStandaloneGaruKanaPrefixes: [String] = ["がり", "がっ", "がら", "がる", "がれ", "がろ"]
    static let multiClauseStandaloneGaruKanaPenalty = 4000
    static let multiClausePassthroughPerCharCost = 7000 // 未変換かな 1文字あたり(点1: 余りを強く減点)
    static let multiClauseKatakanaNativeCost = 3000 // native 読みなのにカタカナ実体(何でもカタカナ化の抑止)
    // 追加語彙/学習語彙(sacoche/misc.plist 等のキュレーション or 学習)由来の語は強く優遇する。実コストは
    // min(通常コスト, この値)。強い bigram 並みに安くして分割・素通りに確実に勝たせる(=常に列挙も行う)。
    static let multiClauseCuratedWordCost = 1500
    // 語頭(文節頭)に来られない文字で始まる分割は日本語としてほぼあり得ないため強く減点。撥音ん・
    // 長音ー・促音っ・小書きかな等。「を」も現代仮名遣いでは目的格助詞専用なので語中に含めない。
    // 接続助詞・補助動詞の て(かな表層)は用言の連用形にしか付かない。名詞の直後に裸の て が
    // 立つと 上+て+あって のような断片チェーンが全span活用形(植えてあって)を逆転する
    // (植えて は LM 未収録=OOV 7200級、上 は unigram 3799 で激安)。
    // 連用形かどうかは「直前ノードの表層+て が、その1文字長いスパンの活用派生に在るか」で判定する
    // (話し→話して 在り=連用形、上→上て 無し=名詞)。述語末尾文字だけの判定では サ変の し・
    // 連用形の 話し・受身の され が漏れて5件退行した(検証済み)。
    // 判定は「直前ノードの表層+て」が派生集合に在るかで行い、漢字を含む表層に限って減点する。
    // 全かな表層(し=サ変連用形、され=受身、この=連体詞 等)は fail-open —
    // かなの連用形は派生集合に現れない(語幹なしの して/されて は導出できず集合が空になる)ため
    // 「集合が空なら連用形でない」とは判定できず、無理に減点すると して/公開されて を壊す
    // (検証で5件退行→ かな側の判定は諦めた)。派生集合が未計算のスパンも減点しない。
    // 対象ノードは surface==reading のかな表層に限る — 手/邸 のような名詞(reading て)は無関係。
    // で は格助詞(上で/東京で)として名詞に付くので対象外(2480)。
    static let multiClauseKanaTeAfterNonPredicatePenalty = 6000

    // 文頭(BOS 直後)の裸の格助詞/係助詞ノード。「はなにみず」が は+何+水(unigram 計 11133)で
    // 花+に+水(11248)を 115 差で押し切るように、助詞の unigram が極端に安いせいで
    // 「文頭の助詞」という非文が成立してしまう。日本語の入力断片としては ありえなくはない
    // (で飲む 等)ので禁止ではなく減点にとどめ、拮抗した勝負だけを覆す。
    // で は名詞に付く格助詞として断片継続(でのむ/でいく)が実用的なので対象外(2606)。
    // 副詞 却って(かえって)は文頭や読点の後に立つ語で、名詞の直後には来ない。
    // 帰って(活用派生 OOV 7200)より LM(6896)が安いため 本国却って になっていた
    // (2879、ユーザ報告)。名詞直後に限って減点する
    static let multiClauseAdverbKanjiAfterNounSurfaces: Set<String> = ["却って"]
    // 連体の の 直後の数詞 一(いち)は単独では名詞になりにくい(島の一はいいね。2880、ユーザ指定で
    // 3 番目以降)。の→一 2779 は 三分の一/四分の一 の統計なので、直前が 分 か数字のときは免除する。
    // 市(の→市 4287+4420)の後ろに回すには、出側 bigram(一→は は頻出)の差も跨ぐ必要がある
    static let multiClauseNoIchiNumeralPenalty = 4500
    static let multiClauseNoIchiNumeralExemptPrevPrevTailCharacters: Set<Character> = [
        "分", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "百", "千", "万",
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "０", "１", "２", "３", "４", "５", "６", "７", "８", "９"
    ]
    static let multiClauseAdverbKanjiAfterNounPenalty = 2500
    // 述語+と の直後の いった/いって/いう は引用の 言った(行くと言った後で。2881、ユーザ報告)。
    // 行った/言った は派生同士の同点で列挙順(行 が先)になっていた。名詞+と(マラガといった)は列挙で
    // かなにクランプ済み(2878)なので、述語直後に限る
    static let multiClauseQuotativeIuAfterPredicateBonus = 800
    // 副詞+と の直後も引用(なんといっても/そういった/そうはいっても。2882)。と の前の読みがこれらなら述語と同じ扱い
    static let multiClauseQuotativeAdverbReadings: Set<String> = ["なん", "なんと", "そう", "こう", "どう", "ああ"]
    // 指示副詞の読みの漢字表層(相/総/双)+と の減点(適用箇所のコメント参照。2889)。は→そう 3955 < は→相 4588 でも
    // 相→と の bigram が そう→と より安く 相 に逃げる
    static let multiClauseDemonstrativeAdverbKanjiBeforeToPenalty = 2000
    // 名詞直後の 帰って/帰る 系へのボーナス(適用箇所のコメント参照。2880)。派生同士の同点を割る幅
    static let multiClauseKaeruAfterNounBonus = 800
    static let multiClauseBOSParticlePenalty = 2000
    // の で始まる 3 かなの断片(のまえ/のなか/のうえ)の、頭の助詞 の への加点(4269)。文の頭の の は 文頭→の の記録が弱く(7135)、
    // 読み全体のまれな語(野前 9500、納衣、野多目)に負けて の前/の上/のため が出なかった。よく使う語(野原/農家/野村/望み)は抜かない幅
    static let multiClauseParticleLedFragmentLeadingNoBonus = 2500
    // の で始まる 3 かなの断片で、の+2 かなの語 でない切り方への減点(4270、ユーザ報告)。のなか が 野中、のあと が ノアと、のうみ が 能美、
    // のおと が ノオト、のいえ が ノイエ、のした が 伸した、のそと が の祖と、のはな が のはな(の+は+な)だった。頭の の の加点だけでは、
    // 姓(野中 6654 と の+中 7127)やカタカナの語(ノオト 8149 と の+音 8613)に数百点届かなかった。次の 3 つを下げる。
    // 1. 頭が の でない切り方(ノア+と)
    // 2. 読み全体が 1 語で、よく使う語でないもの(語のコストが Ceiling より高い 野中 8319/能見 9958/野上 9219、LM に無い 野風、
    //    カタカナの ノオト/ノイエ/ノマド、活用形の 伸した/退かず)。野原 7900/野山 7891/農地 7346/農家/野村/野口/残り/望み と、
    //    辞書形の動詞・形容詞(伸びる/残す/除く)は下げない
    // 3. 頭の の の後ろが 1 かなの語(の+祖+と、の+は+な)。の の後ろに続く助詞(のだよ/のかな/のでは/のには)は下げない
    static let multiClauseParticleLedFragmentOtherSplitPenalty = 2000
    static let multiClauseParticleLedFragmentCommonWordCostCeiling = 8000
    static let multiClauseParticleLedFragmentSecondParticles: Set<String> = ["で", "に", "だ", "か", "よ", "ね", "も", "が", "を", "と", "さ", "わ"]
    // は で始まる 3 かなの断片(4270、ユーザ報告)。はだめ が 肌目、はすき が 芙伎、はない が 花井、はいい が 廃位 だった。
    // は で始まる語は多い(話/速い/入る/袴/裸足)ので、の のように全部には当てず、は+よく続く語 の読みだけを挙げる。
    // 挙げた読みは 1 語の形を全部下げる(はむり/はある/はどこ/はだれ は前から は+語 で出ている)
    static let multiClauseListedParticleLedFragmentReadings: Set<String> = ["はだめ", "はすき", "はない", "はいい"]
    // 名詞の直後の 並べる や の値段の上限(4270、ユーザ報告)。名詞→や の記録が無い名詞では、や が辞書の語のコスト(6320)になり、
    // 別の切り方に負けていた。言語モデルの や の値(2998)+記録が無いときの上乗せ(1000)に近い 4000 までにする。
    // - いんふるや が 尹古谷(インフル+や 17078、尹+古谷 15897)
    // - ほんしゅうやきゅうしゅう が 本州野球集(本州+や+九州 19082、本州+野球+集 17375)。きゅうしゅうやほんしゅう は 九州→や の記録で出ていた
    // LM に記録のある 2 かな以上の名詞(漢字・カタカナの表記)の直後だけ。活用形の後ろには当てない。
    // 話題の って にも同じ上限(3500)を試したが、名詞+って が動詞の て形に勝つ読みが出たのでやめた(そういって が 相違って、
    // よくしっている が 抑止っている、なまえをもじって が 名前を文字って、3+はいって が 杯って。小説の検査と既存のテスト)
    static let multiClauseListingYaAfterNounCostCeiling = 4000
    // お と読む 1 字の漢字の名詞(麻/尾/苧/緒)の直後の た形・て形への減点(4270)。おやって は 親+って
    static let multiClauseVerbFormAfterSingleKanjiOReadingPenalty = 3000
    // 変種の枠に、言語モデルに無い収穫帯(語のコスト 10000 以上)の人名を出さない(4270、ユーザ報告: おやって の候補が 親って、小弥って、
    // 小矢って、尾屋って だった)。先頭の語が言語モデルにある語のときだけ。敬称が続くとき(〜さん/〜くん)は人名を残す。
    // 人名の表の 一般(ユーエスエー/バイ などの固有名)は人名でないので対象外(ゆーえすえーの の ユーエスエーの が消えた)
    // 地名+や+地名(本州や九州/東京や大阪)の後ろの地名への加点(4270)
    static let multiClausePlaceNameAfterListingYaBonus = 2000
    // 1 字のまれな姓(尹 7231)の直後の姓(古谷)への減点(4270、ユーザ報告: いんふるや の 尹古谷/尹古屋 は意味のない合成)。
    // 姓の後ろに続くのは名・敬称・助詞で、姓は続かない。語のコストが低い 1 字の語(森/林/原/東)は名詞でもあるので対象外
    static let multiClauseRareSingleKanjiSurnameWordCostFloor = 7000
    static let multiClauseSurnameAfterRareSingleKanjiSurnamePenalty = 3000
    // 形容動詞の語幹+すぎ への加点(4270、ユーザ報告)。ばかすぎ が バカ杉、あほすぎ が アホ杉 だった(杉 の語のコストが 2288 と安く、
    // 過ぎ 7441/すぎ 7483 に 700 ほど勝つ)。語幹かどうかは その語→な の記録で見る(形容動詞+そう と同じ見方)
    static let multiClauseSugiAfterNaAdjectiveStemBonus = 2000
    // 地名でない語の直後の 杉 への減点(4270)。語+杉 と続くのは産地の名前(秋田杉/吉野杉/屋久杉。辞書の 1 語か、地名+杉)で、
    // それ以外(バカ杉/アホ杉/きれい杉/静か杉)は 〜すぎ(過ぎ)の方。アホ は アホ→な の記録が無く、上の加点が付かない
    static let multiClauseSugiTreeAfterNonPlaceWordPenalty = 3000
    // 動詞の命令形・仮定形(言え/行け/読め)の直後の なんだろう/なんです/なんでしょう への減点(4270、ユーザ報告)。
    // いえなんだろう が 言えなんだろう、どういういえなんだろう が どういう言えなんだろう、いえなんです が 言えなんです だった
    // (活用形の 言え 5789 が 家 6087 より 298 安い)。なんだろう/なんです は名詞か形容動詞に付く(動詞には んだろう/んです)
    static let multiClauseNanCopulaReadings: Set<String> = ["なんだろう", "なんです", "なんでしょう", "なんだろうか", "なんでしょうか", "なんですか"]
    static let multiClauseERowKana: Set<Character> = ["え", "け", "げ", "せ", "ぜ", "て", "で", "ね", "へ", "べ", "ぺ", "め", "れ"]
    static let multiClauseNanCopulaAfterERowVerbFormPenalty = 2500
    // 形容動詞の語幹の直後の なの/なので/なのです/なんです… と です/でした への加点(4271、ユーザ報告)。だとうなのです が 打倒なのです、
    // だとうです が 打倒です、だとうなので が 打倒なので だった(打倒 5967 が 妥当 6203 より 236 安く、登録語の なのです は前の語を見ない)。
    // 語幹かどうかは その語→な の言語モデルの値で見る(multiClauseNaAdjectiveBigramThreshold。妥当→な 509、打倒→な は無い)。
    // 読みが 3 かな以上の語だけ(2 かなは同じ読みの語が多い)。だとうする(打倒する)/せいけんだとう(政権打倒)は変わらない
    static let multiClauseCopulaAfterNaAdjectiveStemReadings: Set<String> = [
        "なの", "なので", "なのです", "なのですが", "なのですか", "なのだ", "なのだろう", "なのでしょう", "なのでしょうか", "なのか", "なのに",
        "なのね", "なのよ", "なのよね", "なんです", "なんですか", "なんですが", "なんだ", "なんだろう", "なんでしょう", "なんだけど",
        "です", "ですか", "ですが", "ですね", "ですよ", "でした", "でしょう"
    ]
    static let multiClauseCopulaAfterNaAdjectiveStemBonus = 1000
    // 登録語の すべき/すべきだ/すべきで/すべきか は、手前から す まで届く辞書形の動詞(話す/手放す/渡す/直す)があるときは下げる
    // (4271、ユーザ報告)。てばなすべきだ が 手鼻すべきだ、はなすべきだ が 花すべきだ、かえすべきだ が 買えすべきだ、わたすべきだ が
    // 綿すべきだ、なおすべきだ が かなのまま だった。登録語は前の語を見ずに 1500 なので、花 5287+すべきだ 1500 が 話す 6233+べき 1500+
    // だ 1136 に勝つ(ため+すべきだ と 試す+べき+だ の差は 4849)。動詞は言語モデルにある語だけ。勉強すべき/注意すべき/がすべき は、
    // 手前から す まで届く動詞が無いので変わらない
    static let multiClauseSubekiAfterSuVerbStemPenalty = 6000
    // 連体修飾(どんな/どのような/この/〜の/いい)の直後の あんだ/あんです は 案だ/案です(4271、ユーザ報告)。どんなあんだ が どんな安打、
    // どのようなあんですか が どのようなアンデスか だった。数の後ろ(三安打/2安打)と 内野安打 は対象外
    static let multiClauseAdnominalBeforeProposalSurfaces: Set<String> = [
        "こんな", "そんな", "あんな", "どんな", "こういう", "そういう", "ああいう", "どういう", "この", "その", "あの", "どの",
        "な", "ような", "のような", "どのような", "このような", "そのような", "の", "同じ", "大きな", "小さな", "いろんな"
    ]
    static let multiClauseProposalHomophoneAfterAdnominalPenalty = 6000
    // 文の中の あつい は、手がかりが無ければ 暑い にする(4271、ユーザ決定)。2885 の『あつい 全体は動かさず後ろの語で判断する』を改めた。
    // 言語モデルは 厚い 6243 < 熱い 6467 < 暑い 6763 で、は/が→厚い の記録もあるため、表に無い語がどれも 厚い になっていた(台北は厚い、
    // 教室が厚い、来週は厚い)。天気・場所・時の語は開いた集合なので、閉じている 厚い/熱い の側の名詞を across_particle_bonuses.tsv で持つ。
    // 読みの頭の あつい(語だけ、あついきこう)は 熱い、厚い、暑い の順のまま。幅は消した 77 行と同じ。あつさ は の→暑さ の記録があるので入れない
    static let multiClauseKanaNounsAfterAdnominalReadings: Set<String> = ["ふう", "ところ", "ほう", "うち", "ふうに"]   // こんなふうに(連体詞の加点から除く)
    static let multiClauseHotWeatherReadingPrefixes: [String] = ["あつい", "あつく", "あつか", "あつす", "あつけ", "あつそ"]
    static let multiClauseHotWeatherInSentenceBonus = 2500
    // 登録語の て形(打って/売って/やって。1500)が、よく使う名詞+って の名詞に食い込むときは下げる(4271)。しりょうって が 思慮打って、
    // じょうほうって が 譲歩打って、こうこうって が 考古打って、ふつうって が 仏打って、ぶんやって が 分やって だった(よく使う名詞
    // 600 語+って のうち 約 90 語。名詞の直後の って は 5997、登録語は前の語を見ずに 1500)。下げるのは、同じ終わりの位置に って があり、
    // その手前で終わる 3 かな以上の名詞(言語モデルの値が下の上限まで)が、前の語の始まりから(助詞の の/と はその手前から)続くときだけ。
    // ほーむらんうって/ぼーるうって は、ほーむらんう という名詞が無いので変わらない。幅は 活用で作った語の定額(7200)の少し手前まで
    static let multiClauseCuratedTeFormCuttingTopicNounPenalty = 5500
    static let multiClauseTopicTteNounUnigramCeiling = 6500
    // 確定済みの名詞らしい語(漢字・カタカナ・ラテン文字で終わる)の直後に読みの頭で立つ格助詞(staging+に+出して)。LM の bigram は
    // 直前の語が分からないので、名詞→格助詞 の代わりに持ち上げる。1 語の活用語(煮出して 7200)に対し 助詞+活用語 の 2 語が負けていた(4138)。
    // の は staging+のだとわかるように が 野田と分かるように だった(4139、ユーザ報告)
    static let multiClauseCaseParticlesAfterCommittedNoun: Set<Character> = ["に", "を", "が", "で", "へ", "と", "の"]
    // 確定済みの語の直後の の を頭に呑む語(野茂/ノアン)への減点(4169。適用箇所のコメント参照)
    static let multiClauseLeadingNoSwallowedAfterCommittedPenalty = 6000
    // 上の減点を掛ける まれな語 の値段の下限(ノアン 7590 は掛かり、登り 6564/上り 5295 は掛からない)
    static let multiClauseLeadingNoSwallowedRareWordCost = 7000
    static let multiClauseCaseParticleAfterCommittedNounBonus = 2500
    // 2 字の格助詞(Mac+からだと が 体と だった。4144、ユーザ報告)
    static let multiClauseTwoCharCaseParticlesAfterCommittedNoun: Set<String> = ["から", "まで", "より"]
    // 名詞の直後でも へ を助詞と読まない読みの頭(部屋。4221、ユーザ報告)
    static let multiClauseRoomLedHeadsAfterCommittedNoun: [String] = ["へやじゅう", "へやから", "へやまで"]
    // かな だし(接続の 〜だし)の直後に立てない て/た 系のかな(適用箇所のコメント参照。3640)。だし+て/た/てる は だして/だした/だしてる
    // (出して/出した/出してる と、そのかな)の 1 ノードが担う。たぶん/たまに のような副詞の頭は含めない
    static let multiClauseDashiBannedFollowerReadings: Set<String> = [
        "て", "た", "てる", "てた", "てない", "ている", "ていた", "てて", "てから", "たら", "たり", "たい"
    ]
    // 助詞の読みを持つ 1 字漢字(歯=は/煮=に/都=と/二=に…)は、直後が助詞でない位置では
    // 助詞として読むのが正しい(2879、抜き取り検査 64 件)。文頭の「はメンドーサ州の」が
    // 歯メンドーサ州の、「にふくまれる」が 煮含まれる、述語直後の「〜だとされています」が
    // 〜だ賭されています になっていた。文頭の裸助詞には減点(2000)が掛かるぶん、
    // 1 字漢字(歯 wc5745)が素通りのかなより安くなるのが原因。
    // 直後が助詞なら本来の名詞用法(歯を磨く/歯が痛い/戸を開ける)なので免除する
    static let multiClauseParticleReadingKanjiAtClauseHeadPenalty = 4500
    static let multiClauseParticleReadingsForClauseHeadGuard: Set<String> = [
        "は", "が", "を", "に", "と", "も", "で", "へ"
    ]
    // 上の免除条件: 1 字漢字の直後にこの文字が来るなら名詞用法
    static let multiClauseParticleFollowerCharacters: Set<Character> = [
        "は", "が", "を", "に", "と", "も", "で", "へ", "の", "や", "か", "ね", "よ", "な"
    ]

    // 文頭の判定はノードで見る(2885): 文字で見ると後続のカタカナ語・複合語の頭文字(ハイブリッド/東部/長野県)を
    // 助詞と誤認し、ははいぶりっどひんしゅで→歯ハイブリッド品種で 等が素通りしていた(抜き取り検査 14 件)。
    // 直後のノードがこのかな助詞(表層==読み)のときだけ名詞用法(歯を磨く/歯が痛い)と見なす
    static let multiClauseParticleFollowerSurfaces: Set<String> = [
        "は", "が", "を", "に", "と", "も", "で", "へ", "の", "や", "か", "ね", "よ", "な",
        "には", "では", "とは", "から", "まで", "より", "でも", "って"
    ]
    // 述語(辞書形/た形)直後の形式名詞 とき(去るときに/帰ったとき)。さる の LM は 猿 5848 < 去る 6307 で、
    // 猿ときに(名詞+とき は の が要る非文)が 去るときに に勝っていた(ユーザ報告 2887)。連体修飾を受ける
    // とき/時 の読み頭で判定し、表層(とき/時)は問わない
    static let multiClauseTokiAfterPredicateBonus = 1500
    // 確定済み数字の直後(2 を確定して じしけんが)は文頭の助数詞読みを助数詞表(numericCounterSuffixCandidatesByReading 等)
    // の表層に寄せる(2887、ユーザ報告 2+じしけんが→時試験が)。単文節は提示層の digitContextCounterBoostedCandidates が
    // 同じ判定で 次 を先頭にするが、連文節は数字を知らず 時(3807)が 次(3982+短span床)に常勝していた。
    // 文頭 次 8051 vs 時 4307 の差 3744 を覆す幅
    static let multiClauseDigitContextCounterBonus = 4500
    // 数字直後の助数詞は、表の並び(人手の優先順: しゅ=種/首/朱)の後ろほど持ち上げを小さくする(3806)。同じ持ち上げだと LM の
    // 値段だけで決まり、27+しゅのやくそう が 首の薬草 だった
    static let multiClauseDigitContextCounterOrderStep = 700
    // 文頭の と の直後が名詞・数のとき(と+海+は、と+6件+は)。文頭の と は と思う/という のために安く(2599)、ほかの助詞
    // (が 8033)と違って 1 語(都会/Trocken)を割った経路が勝っていた(とかいは→と海は、とろっけんは→と6件は。3806、ユーザ報告)。
    // 活用する語・かな(と思う/という/とても)は対象外
    static let multiClauseSentenceInitialToNounPenalty = 2500
    // 補助語彙の外来の固有名の直後の、句の終わりの や(ラ・マンチャや が ラマン+茶屋 に 215 差で負けていた。固有名→や は
    // LM の実績が無く 6320。3806、ユーザ報告)
    static let multiClauseLoanwordThenFinalYaBonus = 2500
    // サ変の連用形(播種し/実施し)の直後の です は続かない(正解は種子です が 正解+播種し+です だった。3806、ユーザ指摘)。
    // 五段の連用形が名詞になった語(話しです/繰り返しです/見通しです)は サ変名詞+し でないので対象外
    static let multiClauseSuruContinuativeThenDesuPenalty = 4000
    // 形容詞の連用形(薄く/細かく)の直後の、漢字の活用形の動詞(切って)。活用派生は定額で、同じ読みの名詞(切手)に僅差で負けて
    // 薄く切って前菜にするか が 薄く切手前菜にするか だった(483 差。3809、ユーザ指摘: 薄く が手掛かり)
    static let multiClauseAdjectiveKuThenVerbBonus = 1000
    // を+下(した)。を の直後の した は する の過去形で、名詞の 下 が続くのは 〜を下に/下へ/下から/下まで/下の のときだけ
    // (白っぽい色をしたソーセージ が 色を下ソーセージ、赤い色をした花 が 色を下はな だった。3809、ユーザ指摘)
    static let multiClauseWoThenShitaNounPenalty = 3000
    static let multiClauseWoThenShitaNounAllowedNextCharacters: Set<Character> = ["に", "へ", "か", "ま", "の"]
    // 台(だい)は数の後ろの助数詞。数でない語の直後や、数字の直後でない文頭では高くする(国内栽培面積だい が 面積台 で、後ろに
    // 2位 を打つと 台2位 になった。第 が先。3809、ユーザ指摘)。高台/舞台/灯台 などは 1 語なので関係しない
    static let multiClauseDaiCounterWithoutNumberPenalty = 1500
    // 〜円分 の 円+分 は数の後ろの言い方。数の無い文頭では高くする(えんぶんおおい が 円分多い/縁分多い で 塩分多い が出なかった。
    // 円→分(〜円分)と 分→多い(その分多い)の bigram が両方あり、bigram の無い 塩分→多い に 260 差で勝っていた。4041、ユーザ報告)。
    // 千円分 は 千 の後ろの 円 なので、確定済みの数字の後ろ(1000+えんぶん)は digitPrefixed で対象外
    static let multiClauseEnBunWithoutNumberPenalty = 1500
    // 何でしょう/何だろう(misc。なんでしょう 単独で漢字も出すため 4043 で登録)は、ひらがなだけでない語(好き/大変/元気)の直後では
    // 名詞+なんでしょう(好きなんでしょう、元気なんだろう)の なん なので高くする。これは何でしょう のように助詞の後ろは対象外
    static let multiClauseNandeshouKanjiForms: Set<String> = ["何でしょう", "何ですか", "何だろう"]
    static let multiClauseNandeshouKanjiAfterWordPenalty = 3000
    // かなの でなく(misc。名詞+でなく=学生でなくなる)は、助詞の直後(水が/声が+でなくなる)では 出なく(出る の否定)の読みが本筋。
    // 1 語の でなく(床 1500)+なる が 活用の 出なくなる に勝っていた(4049、ユーザ報告)
    static let multiClauseKanaDenakuAfterParticlePenalty = 4000
    // サ変名詞の直後で読みの終わりの しま は、しました/しません を打っている途中(とうこうしま が 投稿島、べんきょうしま が 勉強島
    // だった。4052、ユーザ報告)。島 を高くして かなの しま に。読みの途中の 島(勉強島で 等の地名)は対象外
    static let multiClauseIslandAfterSuruNounAtEndPenalty = 4000
    static let multiClauseKanaShimaAfterSuruNounAtEndBonus = 2500
    // 数・何 の前の あと(あと何分/あと5分/あと一日)は残りの量なので かな。後(4029)が かな の あと(5638)より安く、
    // あとなんぷんかかりますか が 後何分掛かりますか だった(4054、ユーザ指定)
    static let multiClauseKanaAtoBeforeQuantityBonus = 2500
    // 時間の長さ(5分/1時間/30秒/3日)+で+つく は 到着の 着く(あとごふんでつきます が あと5分で付きます だった。4055、ユーザ指定)
    static let multiClauseDurationTailsBeforeArrive: [String] = ["分", "時間", "秒", "日"]
    static let multiClauseArriveAfterDurationBonus = 2500
    // 連語表で かな を先にする組(references/colloc_sweep/manual.json の kana)は、漢字の形が対抗として外れ候補から消える。
    // 先頭が 名詞+(助詞)+かなの頭 のとき、同じ形の漢字の頭の候補を 2 番めに置く(音楽をかけて→音楽を掛けて。4050、ユーザ指定)
    static let kanaFirstCollocationSecondForms: [(nouns: [String], particles: [String], kanaHead: String, kanjiHead: String)] = [
        (["音楽", "曲", "CD", "レコード"], ["を", ""], "かけ", "掛け"),
        (["何分", "何時間", "何日", "時間", "手間", "お金", "費用"], ["が", ""], "かか", "掛か"),
        // お餅をつく、お餅を搗く の順(4255、ユーザ指定)。つけ(醤油を付ける)は入れない
        (["餅"], ["を"], "つく", "搗く"), (["餅"], ["を"], "つい", "搗い"), (["餅"], ["を"], "つき", "搗き"),
    ]
    static func kanaFirstCollocationSecondFormPlaced(_ candidates: [String]) -> [String] {
        guard let top = candidates.first else {
            return candidates
        }
        var placed = candidates
        for entry in kanaFirstCollocationSecondForms {
            for noun in entry.nouns {
                for particle in entry.particles {
                    let kanaPhrase = noun + particle + entry.kanaHead
                    guard placed == candidates, let range = top.range(of: kanaPhrase) else { continue }
                    // 尻餅をつく は 搗く と書かない(4255)
                    if noun == "餅", top[..<range.lowerBound].last == "尻" { continue }
                    let second = top.replacingCharacters(in: range, with: noun + particle + entry.kanjiHead)
                    placed = [top, second] + candidates.dropFirst().filter { $0 != second }
                }
            }
        }
        // 欠ける を 掛ける/書ける/描ける/賭ける の後ろにしたので、連文節の変種の枠(4)から 欠け の形が落ちる
        // (もかけてるね に も欠けてるね が無かった)。候補に 掛け の形があり 欠け が無ければ、その 欠け の形を末尾に足す(4050、ユーザ指定)
        if !placed.contains(where: { $0.contains("欠け") }),
            let hang = placed.first(where: { $0.contains("掛け") }), let range = hang.range(of: "掛け") {
            placed.append(hang.replacingCharacters(in: range, with: "欠け"))
        }
        return placed
    }
    static let multiClauseNumberTailCharacters: Set<Character> = [
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "〇", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "百", "千", "万", "億", "兆", "何", "数",
    ]
    // 数字の直後の 大+名詞(3大貴腐ワイン/5大ウイスキー/3大品種)。数字の直後の だい は 台 を持ち上げるので、後ろが 3 かな以上の
    // 活用しない語のときは 大 をそれより安くする(3台貴腐ワイン だった。3809、ユーザ指摘)。3台売れた/2台持っている(活用する語)、
    // 3台の/3台目/3台分(短い語・助詞)、3台以上/3台程度(下の表の語)は 台 のまま
    static let multiClauseDigitThenDaiPrefixNounBonus = 7000
    static let multiClauseDaiCounterFollowingWords: Set<String> = [
        "以上", "以下", "以内", "未満", "程度", "前後", "同時", "限定", "全部", "連続", "体制", "合計", "目", "分", "ずつ",
    ]
    // 国内の地名を、同じ読みの外の地名より先に(甲州など が 広州など。ユーザ指定 3810)。地名の表(place_names)には国内・国外の
    // 区別が無いので、読みごとに下げる外の 〜州 を書く(地名の表で国内の旧国名の 〜州 と同じ読みになるもの全部。おうしゅう の 欧州 は
    // 奥州 より普通に使うので外す)。地名でない同音語(講習/公衆)には触れない(甲州 に一律の加点を付けると 講習を受ける が
    // 甲州を受ける になり、広州 も外せなかった)
    static let multiClauseForeignShuPlaceSiblingPenalty = 3000
    static let multiClauseForeignShuPlaceNamesByReading: [String: Set<String>] = [
        "こうしゅう": ["広州", "杭州", "光州", "公州"],  // 甲州/江州 を先に
        "きしゅう": ["貴州", "徽州"],  // 紀州
        "しんしゅう": ["新州"],  // 信州
        "じょうしゅう": ["常州"],  // 上州
        "ちょうしゅう": ["潮州"],  // 長州
    ]
    // 同じ読みで都道府県の違う市(ユーザ指定 3810)。前後 window かな以内に その市の都道府県の読み(〜けん/〜ふ/ほっかいどう)が
    // あれば加点し、同じ読みの別の市の都道府県があれば減点する。市 まで付いた 1 語と、市 を除いた語幹の両方に効かせる
    // (北杜市 は 1 語、北杜+市 にも割れる)。都道府県名が近くに無ければ今までどおり
    static let multiClauseHomophoneCityPrefectureBonus = 4000
    static let multiClauseHomophoneCityContextWindow = 12
    static let multiClauseHomophoneCities: [(reading: String, cities: [(surface: String, prefecture: String)])] = [
        ("ほくと", [("北杜", "やまなしけん"), ("北斗", "ほっかいどう")]),
        ("いずみ", [("出水", "かごしまけん"), ("和泉", "おおさかふ")]),
        ("かしま", [("鹿島", "さがけん"), ("鹿嶋", "いばらきけん")]),
        ("こうなん", [("江南", "あいちけん"), ("香南", "こうちけん")]),
        ("こが", [("古河", "いばらきけん"), ("古賀", "ふくおかけん")]),
        ("さかい", [("堺", "おおさかふ"), ("坂井", "ふくいけん")]),
        ("さくら", [("佐倉", "ちばけん"), ("さくら", "とちぎけん")]),
        ("つしま", [("津島", "あいちけん"), ("対馬", "ながさきけん")]),
        ("みよし", [("三次", "ひろしまけん"), ("三好", "とくしまけん"), ("みよし", "あいちけん")]),
        ("やまがた", [("山形", "やまがたけん"), ("山県", "ぎふけん")]),
    ]
    // 表層(語幹と 語幹+市)→ その市の都道府県の読み
    static let multiClauseHomophoneCityPrefectureReadings: [String: String] = {
        var table: [String: String] = [:]
        for group in multiClauseHomophoneCities {
            for city in group.cities {
                table[city.surface + "市"] = city.prefecture
                // かなの市名(さくら/みよし)の語幹は かな の素通りと区別できないので、市 付きだけ
                if city.surface.contains(where: { !("ぁ"..."ゖ").contains($0) }) {
                    table[city.surface] = city.prefecture
                }
            }
        }
        return table
    }()
    // 表層 → 同じ読みの別の市の都道府県の読み
    static let multiClauseHomophoneCityRivalPrefecturesBySurface: [String: [String]] = {
        var table: [String: [String]] = [:]
        for group in multiClauseHomophoneCities {
            for city in group.cities {
                let rivals = group.cities.filter { $0.surface != city.surface && $0.prefecture != city.prefecture }.map(\.prefecture)
                table[city.surface + "市"] = rivals
                if city.surface.contains(where: { !("ぁ"..."ゖ").contains($0) }) {
                    table[city.surface] = rivals
                }
            }
        }
        return table
    }()
    // み+に+行く/来る の 見 の加点・身 の減点(使う所のコメント参照。3810)
    static let multiClauseMiNiMotionVerbBonus = 2500
    // て形の直後の 這う の減点(使う所のコメント参照。3840)
    static let multiClauseCrawlVerbAfterTeFormPenalty = 3000
    // て形+入る がそのまま成り立つ、入り方を言う動詞のて形(走って入る/並んで入る)。これ以外のて形の後ろの 入る は下げ、
    // 〜ては+いる を先にする(3841)
    static let multiClauseEnterMannerTeForms: Set<String> = [
        "走って", "歩いて", "急いで", "並んで", "遅れて", "黙って", "続いて", "割って", "通って", "回って", "抜けて", "くぐって",
        "潜って", "持って", "連れて", "乗って", "脱いで", "泳いで", "飛んで", "駆けて", "這って", "押して", "間違って", "代わって",
        "替わって", "分かれて", "開けて", "破って", "壊して", "忍んで", "紛れて", "隠れて", "選んで", "払って", "買って", "予約して",
        "許可を得て", "断って", "跨いで", "登って", "降りて", "下りて", "渡って", "曲がって", "戻って", "帰って", "入れ替わって",
    ]
    // ワイン用語優先(デバッグ版専用)の文の中の上限(3000)を打ち消す幅(使う所のコメント参照。3809)
    static let multiClauseWineTermAfterSuruNounTopicPenalty = 5000
    // 登録語の 減酸 は連文節で安く、原産 に常勝していた(マディランが原産で/モルドヴァ公国原産で が 減酸で、Ouzoの原産国を が
    // 減酸+コクを。3809、ユーザ指摘)。原産 は地名などの名詞か が/は の後ろに来る語なので、その位置の 減酸 を高くする。文頭・
    // を/の の後ろ(減酸を行なう/ワインの減酸/減酸処理)はそのまま。減酸+こく…/ち…(原産国/原産地 を割った形)も高くする
    static let multiClauseGensanAfterNounPenalty = 3500
    static let multiClauseGensanSplitPenalty = 5000
    // 数字の直後の 助数詞+以内/以上…(19+どいないとなる が 土居+ない+となる だった。度+以内 が先。3809、ユーザ指摘)
    static let multiClauseDigitCounterThenRangeWordBonus = 2500
    static let multiClauseRangeWordsAfterCounter: Set<String> = ["以内", "以上", "以下", "未満", "前後", "程度", "以降", "以前"]
    // 数字の直後の 助数詞+おき(1行おき/5人おきに/3メートルおき)の おき はかな(3826、ユーザ報告)。1+ぎょうおき が 1行沖 だった
    // (行→沖 が 行→おき より安い)。距離の単位の後ろは 沖 がある(10キロ沖)ので除く
    static let multiClauseDigitCounterThenOkiBonus = 4000
    static let multiClauseOkiFollowingParticles: Set<Character> = ["に", "の", "で", "が", "は", "も", "を", "と", "、", "。"]
    static let multiClauseOffshoreDistanceUnits: Set<String> = ["キロ", "km", "キロメートル", "海里", "マイル", "カイリ"]
    // 関西方言の ている→とる 縮約(騙して→騙しとった)は活用派生の定額で標準形の複合(騙し取った)と同点になり、
    // 文字コード順(かな と < 漢字 取)で先頭に出ていた(ユーザ報告 2887 だましとった)。方言形は標準形の後ろに置く。
    // 連用形のかな+とる系の形だけ(取った 等の漢字表層は対象外)
    static let multiClauseKansaiTeOruContractionPenalty = 300
    static let multiClauseKansaiTeOruContractionSuffixes: [String] = [
        "とる", "とった", "とって", "とったら", "とらん", "とらない", "とります", "とりました",
        "どる", "どった", "どって", "どったら", "どらん", "どらない", "どります"
    ]
    static func isKansaiTeOruContractionSurface(_ surface: String) -> Bool {
        for suffix in multiClauseKansaiTeOruContractionSuffixes where surface.hasSuffix(suffix) {
            let stem = surface.dropLast(suffix.count)
            // 直前は連用形のかな(し/い/み/っ 等)。かな識別の全かな(だましとった)は対象外(surface != reading で除外済み)
            if let scalar = stem.last?.unicodeScalars.first, (0x3041...0x309F).contains(scalar.value) { return true }
        }
        return false
    }
    // 隣接ペアの表層接頭一致ボーナス(prev 完全一致 \t 現ノードの接頭)。活用派生ノード(変わんない/変わらなかった)は
    // 表層が形ごとに違うので next_word_bonuses.tsv(完全一致)では拾えない。
    // ほぼ+変わ(ほぼかわんない→ほぼ買わんない。ユーザ報告 2887): 買わん/飼わん/変わん は派生 OOV 定額で同点になり
    // 辞書順で 買 が勝つ。LM の ほぼ→変わら 2586 は ん 縮約形に届かない
    // 数で始まる語の直後の語の頭への減点(4209)。前の語の表記から頭の数字(0-9 と 〇一…千)を除いた残りで引く。
    // 16万+暗い/7つ+食らい/1つ+会った のように、数ごとに表記が変わる前の語は隣接の組の表で名指しできない
    static let multiClauseNumeralHeadFollowerPenaltiesByTail: [String: [(prefix: String, penalty: Int)]] = [
        "万": [("暗い", 5000), ("冥い", 5000), ("昏い", 5000)], "万円": [("担っ", 5000), ("荷っ", 5000), ("荷なっ", 5000)],
        "つ": [("食らい", 5000), ("会っ", 4000), ("合っ", 4000), ("遭っ", 4000), ("逢っ", 4000), ("晤っ", 4000), ("遇っ", 4000), ("有っ", 2000), ("在っ", 2000), ("鳥", 5000), ("有り", 3000), ("在り", 3000)],
        "杯": [("会っ", 4000), ("合っ", 4000), ("遭っ", 4000), ("逢っ", 4000), ("晤っ", 4000), ("遇っ", 4000), ("有っ", 2000), ("在っ", 2000), ("鳥", 5000)],
        // 人数+いる は かな(さんにんいる が 3人居る、よにんいて が 4人居て/4人射て だった。4211)。居酒屋/居間 を巻き込まないよう活用の形で書く
        "人": [("居る", 4000), ("居た", 4000), ("居て", 4000), ("居な", 4000), ("居ま", 4000), ("居れ", 4000), ("要る", 3000), ("射る", 6000), ("射た", 6000), ("射て", 6000), ("射な", 6000), ("射ま", 6000), ("射れ", 6000), ("射手", 6000), ("煎る", 6000), ("鋳る", 6000)],
        // 台/匹/頭/名/羽 も同じ(トラックが2台居る だった。4212)
        "台": [("居る", 4000), ("居た", 4000), ("居て", 4000), ("居な", 4000), ("居ま", 4000), ("居れ", 4000), ("要る", 3000)],
        "匹": [("居る", 4000), ("居た", 4000), ("居て", 4000), ("居な", 4000), ("居ま", 4000), ("居れ", 4000)],
        "頭": [("居る", 4000), ("居た", 4000), ("居て", 4000), ("居な", 4000), ("居ま", 4000), ("居れ", 4000)],
        "名": [("居る", 4000), ("居た", 4000), ("居て", 4000), ("居な", 4000), ("居ま", 4000), ("居れ", 4000)],
        "羽": [("居る", 4000), ("居た", 4000), ("居て", 4000), ("居な", 4000), ("居ま", 4000), ("居れ", 4000)],
    ]
    static func multiClauseNumeralHeadFollowerPenalty(prevSurface: String, nodeSurface: String) -> Int {
        // 頭の数字は 0-9 と 〇一…千(万 は残す。十六万 の残りは 万)
        let isHeadDigit: (Character) -> Bool = { ($0.isASCII && $0.isNumber) || "〇一二三四五六七八九十百千".contains($0) }
        // 先に頭の 1 字を数値で見分ける(語の組ごとに呼ぶので、字の比較を十数回していた分だけで変換の時間の 5% を占めていた。4274)
        switch prevSurface.unicodeScalars.first?.value ?? 0 {
        case 0x30...0x39, 0x3007, 0x4E00, 0x4E8C, 0x4E09, 0x56DB, 0x4E94, 0x516D, 0x4E03, 0x516B, 0x4E5D, 0x5341, 0x767E, 0x5343: break
        default: return 0
        }
        guard let first = prevSurface.first, isHeadDigit(first) else { return 0 }
        let tail = String(prevSurface.drop(while: isHeadDigit))
        guard let entries = multiClauseNumeralHeadFollowerPenaltiesByTail[tail] else { return 0 }
        return entries.reduce(0) { nodeSurface.hasPrefix($1.prefix) ? $0 + $1.penalty : $0 }
    }
    // 文語の形容動詞(タリ活用)の連体形 たる(猛然たる排気音/堂々たる態度/確固たる信念。4213、ユーザ指定)。もうぜんたるはいきおん が
    // 猛然樽排気音 だった。語幹(然 で終わる語と下の表の語)の直後の たる は かな を値引きし、樽/足る/タル/垂 を下げる。
    // 使う頻度は高くないので、語幹の直後に限る(たるをあける/ことたる などは変えない)
    static let multiClauseTaruAdjectiveStems: Set<String> = [
        "堂々", "確固", "断固", "断乎", "惨憺", "錚々", "滔々", "赫々", "颯爽", "微々", "揚々", "意気揚々", "洋々", "悠々", "脈々", "累々",
        "嬉々", "淡々", "粛々", "煌々", "朗々", "隆々", "遅々", "黙々", "寥々", "荒涼", "茫漠", "朦朧", "模糊", "曖昧模糊", "忸怩",
        "暗澹", "鬱蒼", "轟々", "囂々", "飄々", "軒昂", "意気軒昂", "威風堂々", "正々堂々", "確", "主", "最", "冠", "何", "純",
    ]
    static let multiClauseTaruAdjectiveRivalSurfaces: Set<String> = ["樽", "足る", "タル", "垂", "多留", "多畄"]
    static let multiClauseTaruAdjectiveKanaBonus = 3000
    static let multiClauseTaruAdjectiveRivalPenalty = 4000
    // 戻り値は足す値(かな の たる は負=値引き、樽 などは正=減点、ほかは 0)
    static func multiClauseTaruAdjectiveFollowerPenalty(prevSurface: String, nodeSurface: String) -> Int {
        guard nodeSurface == "たる" || multiClauseTaruAdjectiveRivalSurfaces.contains(nodeSurface) else { return 0 }
        let isKanjiStem = prevSurface.count >= 2 && prevSurface.hasSuffix("然") || multiClauseTaruAdjectiveStems.contains(prevSurface)
        // かな の語幹(もうぜん)の直後の 樽 なども下げる(もうぜんたるしふとと が もうぜん+樽+シフトと だった。猛然+樽 を下げたら かな の
        // 語幹に逃げた。4214)。ぜん で終わる 3 字以上の かな。かな の語幹+かな の たる は値引きしない(猛然たる を勝たせる)
        let isKanaStem = prevSurface.count >= 3 && prevSurface.hasSuffix("ぜん")
        guard isKanjiStem || isKanaStem else { return 0 }
        if nodeSurface == "たる" {
            return isKanjiStem ? -multiClauseTaruAdjectiveKanaBonus : 0
        }
        return multiClauseTaruAdjectiveRivalPenalty
    }
    // DP の遷移ごとに引く用に prev 表層でまとめた形(3038)。元の表を遷移ごとに全走査+split していたのが
    // 連文節 1 読みあたり約 30% の時間を食っていた(sample 実測。2887 以降の速度低下の主因)
    // objectVerb が true の組は 目的語で決まる動詞の表 の 助詞なしの組。動詞の形(送り仮名で終わる表記)にだけ加点する
    // (multiClauseObjectVerbAdjacentBonusApplies 参照。4237)
    static let multiClauseBigramPrefixPairBonusesByPrev: [String: [(prefix: String, bonus: Int, objectVerb: Bool)]] = {
        var byPrev: [String: [(prefix: String, bonus: Int, objectVerb: Bool)]] = [:]
        // 頭が空の組(TSV では *)は、後ろに何か語が続けば当たる(4068)
        for (prev, bonuses) in ConversionRuleTables.nextWordPrefixBonuses.rows {
            byPrev[prev] = bonuses.map { ($0.surface, $0.weight, false) }
        }
        // 目的語で決まる動詞の表の 助詞なしの組(時間計って/靴下履いて。3779)も同じ引きに合流する
        for (noun, bonuses) in ConversionRuleTables.objectVerbAdjacentBonuses.rows {
            byPrev[noun, default: []] += bonuses.map { ($0.surface, $0.weight, true) }
        }
        return byPrev
    }()
    // 目的語で決まる動詞の表の 助詞なしの組(金+貸/金+出/金+稼)は動詞に付ける加点なので、送り仮名で終わる表記
    // (貸して/貸し/出せ/稼いで)にだけ当てる。頭の字が同じ名詞(貸手/出し手/出手)、人名(稼勢)、送り仮名の無い形(返=かえし)にも
    // 付いて、かねかして の 2 番めが 金貸手、かねだして が 金出し手、かねかせ が 金稼勢、かねかえして が 金返て だった(4237、ユーザ報告)。
    // 頭が 2 字以上の語(名刺+交換 のサ変の名詞)は、その語そのものにも当てる(めいしこうかん が 名詞交換 に戻らないように)
    // 助詞と同じ読みの 1 字の名詞(手=て/歯=は)の 助詞なしの組(手+洗う/歯+磨く)は、名詞が文頭にあるときだけ当てる。
    // 文の途中では て/は は助詞がふつうで(食べて洗って/私は磨いた)、加点すると 食べ手洗って/私歯磨いた になる。
    // 文頭の て は助詞にならず、てあらって が て洗って、はみがいて が は磨いて だった(4238、ユーザ報告)
    static let multiClauseObjectVerbAdjacentSentenceStartOnlyNouns: Set<String> = ["手", "歯"]
    static func multiClauseObjectVerbAdjacentBonusApplies(surface: String, head: String) -> Bool {
        if head.count >= 2, surface == head { return true }
        guard let last = surface.unicodeScalars.last else { return false }
        return (0x3041...0x309F).contains(last.value)
    }
    // 目的語で決まる動詞の表の 助詞なしの組を名詞の表記で引く形(変種の並び用。3738)
    static let multiClauseObjectVerbAdjacentBonusesByNoun: [String: [(head: String, bonus: Int)]] = Dictionary(
        uniqueKeysWithValues: ConversionRuleTables.objectVerbAdjacentBonuses.rows.map { row in (row.key, row.weights.map { ($0.surface, $0.weight) }) }
    )
    // かな表記(読みそのもの)の降格(読み → 加算)。LM がかな表記だけを知り漢字表記を知らない語で、漢字を先に出すため。
    // しゃべれる: LM には かな の しゃべれる(7884)しか無く 喋れる は未収録で、しゃべれるやつか の先頭が かな だった
    // (ユーザ指定 3442。単文節は辞書順で 喋れる が先頭)。表示層は keepKana の根拠で かな を 2 位に保つ
    static let multiClauseKanaIdentityDemotionsByReading: [String: Int] = [
        // かな せんげつ を変種(せんげつ会った)から外す(ユーザ指定 3712)
        "せんげつ": 4000,
        "いいたい": 3000, "いいながら": 3000, "はいり": 3000, "すてさる": 3000, "どあ": 3000,  // 言いたい/言いながら/入り を先に(4207、ユーザ指定)
        "みょう": 2000,  // みょうに は単文節と同じく 妙に を先に(4206、ユーザ指定)
        // 覆わず/足らず(切り口はおおわずに、数百年たらず。教材は 覆わ 15:おおわ 0、足らず 3:たらず 0。learningBOX 検査 3693)
        "おおわず": 2000, "たらず": 1500,
        "しゃべれる": 1500,
        // あぶない: LM は かな(6844)が 危ない(7079)より安い(あぶない刑事 等の作品名の偏り)。どんだけあぶないか/あぶないよ の
        // 先頭が かな だった(ユーザ指定 3731。単文節は seed で 危ない が先頭)
        "あぶない": 2500,
        // ようします(要する/擁する の かな)はまず使わない(3739、ユーザ判定)。を+ようします が 要します/擁します と同点で、
        // 並びの順で かな が先頭だった(アレンテージョをようします。learningBOX 確認表 3697 の [直す])
        "ようします": 2000, "ようしました": 2000, "ようする": 2000, "ようした": 2000,
        // すった: 自分ですったの のかな(使わない。ユーザ指定 3629)。刷った/吸った/擦った の漢字を先に
        "すった": 3000, "すって": 3000
    ]
    // 上の表の活用形版(語幹の読み → 加算)。かなの活用形のノード(あぶなく/あぶなけれ/あぶなかっ)にも同じ降格を掛ける。
    // 単文節の derivedKanjiLeadBaseReadings と対(ユーザ指定 3733: あぶなければ/あぶなくなる が かな先頭だった)
    static let multiClauseKanaIdentityDemotionsByStem: [(stem: String, demotion: Int)] = [("あぶな", 2500)]
    // て形(なれて/なれてる/なれている…)では漢字を先頭、かなを 2 番めにする語幹(かなの語幹, 漢字の語幹)。なれる の かな は LM で
    // 慣れる より安い(なる の可能形 先生になれる を含むため)ので、活用形も かな が先頭だった。て形の可能形は に/く の後
    // (先生になれて/優しくなれて)に限られるので、連文節ではそこだけ かな を残す。単文節は文脈が無いので漢字を先頭に。
    // 単文節の候補がある読みは表示層が かな を後ろへ回していたが、ん で終わる読み(なれているん)は連文節だけになり、
    // けど で終わる読み(なれてるんだけどねー)は かな を残す根拠があるので、かな が先頭に見えていた(3748、ユーザ報告)
    static let teFormKanjiLeadStems: [(kanaStem: String, kanjiStem: String)] = [("なれ", "慣れ")]
    static let multiClauseTeFormKanaDemotion = 500
    // 漢字の名詞の直後(助詞なし)の 1 字+を の curated 部品(像+気を)への減点(3748)
    static let multiClauseNounBeforeCuratedObjectFragmentPenalty = 1500
    // 数の後ろでない 割(わり)への減点(炭酸水割→炭酸水割り。割合の 割 は 3割/何割 のように数の後ろ。3748)
    static let multiClauseNonNumeralWariPenalty = 1500
    // 文頭の の+漢字 2 字以上の名詞で終わる断片(の宣伝)への加点(3748)
    static let multiClauseSentenceInitialNoNounFragmentBonus = 1000
    // 収穫底値で LM にも無い語の直後(助詞なし)の漢字始まりの活用形への減点(袈裟尾+来た。3749)
    static let multiClauseHarvestedWordBeforePredicatePenalty = 3000
    // 述語の連体形の直後の せい(所為)+か/で/だ への加点(使ってるせいか。3751)
    static let multiClausePredicateBeforeSeiBonus = 1500
    // Wikipedia 偏りの同音語の降格(読み → [表層: 加算])。連文節でだけ、LM が百科事典寄りで前に出す表層を
    // 日常入力の頻度実感に合わせて後ろへ下げる(マニュアル検査でユーザ指定 2890)。単文節の並びは seed 側で揃える。
    // 官僚 4987 vs 完了 5182 / 呼称 4946 vs 故障 5654(胡椒 は触らない)/ 大気 5289 vs 待機 6086 /
    // 対比 5778 vs 退避 6485。人名(wc 11703 の収穫底値)は seed 掲載で床免除される。
    // 下線(かせん)は同音語が多い(河川/架線/歌仙/寡占/貸せん)ので個別降格でなく seed 順ボーナス側(かせん)で持ち上げる。
    // 以前は 耳下腺(収穫床 8700)が 時+下線 に割れたが、耳下腺 を misc の curated にして解消(2891)
    // 下の表の読みのうち、活用形(読み・表層の接頭一致)には減点を掛けない読み。名詞としての並びだけを直し、
    // サ変の活用形(若採りした)は対抗(若鶏+した)より先のままにする(3573)
    static let multiClauseHomophoneDemotionUnderivedOnlyReadings: Set<String> = ["わかどり", "ていしょく", "きょうよう"]
    // 下の表の読みのうち、活用形でも表記の完全一致(居た)だけを減点し、接頭一致(居たい/居たら)には掛けない読み(3576。
    // いた を前方一致で下げると ここにいたい が ここに遺体 に崩れた)
    // あげ/おえ/はり/まつり(4215): 連用形で止まる 挙げ/追え、送り仮名の無い 張/祭 だけを下げ、挙げて/追える/張ります/祭り上げる は下げない
    static let multiClauseHomophoneDemotionExactOnlyReadings: Set<String> = ["いた", "やめ", "まし", "かた", "あげ", "おえ", "はり", "まつり"]   // かた: 形 だけを下げ 形作る などは下げない(4182)
    // 稀な語幹の活用派生を同点の常用語より後ろへ(表層接頭 → 加算)。どうじように で 動じよう(動じる 7369)と
    // 同じよう(同じ 4186)が派生定額で同点になり、文字コード順で 動 が先頭だった(マニュアル検査 2890)
    static let multiClauseRareDerivedStemPenalties: [String: Int] = [
        "動じ": 500,
        // 用する(用します/用した)は使わない。を+ようします で 要します/擁します と同点だった(3739)
        "用し": 1500, "用す": 1500,
        // 悖る は文語的で、格助詞の直後(道理に悖る)のほかは使わない。すくりーんしょっともとってください が
        // スクリーンショット悖ってください だった(も+撮って に勝っていた。ユーザ指定 3968)
        "悖": 3000,
        // 兼ねとった/兼とった(兼ねておった の縮約)は 1 語の活用派生の定額(7200)で、金+取った(加点しても 9238)に勝ち、
        // かねとった/かねとって の連文節が空になって 単文節の 兼ねとった が出ていた(4237)
        "兼とっ": 3000, "兼ねとっ": 3000,
    ]
    // 述語の連体修飾(思う/思った+名詞)を受ける同音名詞の選好(ユーザ報告 2887 とおもうかんせい→と思う完成)。
    // 完成/慣性/管制 のような事象・術語名詞は動詞の連体形に修飾されにくく、感性(〜と思う感性)が自然。
    // 単文節や の/な の後(計画の完成)は動かさない
    // こうてい: 抜き取る工程/潰す工程(皇帝 だった。learningBOX 検査 3670)
    static let multiClausePrenominalVerbNounPreferences: [String: String] = ["かんせい": "感性", "こうてい": "工程"]
    static let multiClausePrenominalVerbNounBonus = 2500
    // 漢字の行政地名(〜市/町/村/区/郡/県)。Sudachi の市名は 4 かな読みでも収穫コスト(堺市 11165、上尾市 11548 …
    // 450 語)で床 8700 に落ち、稀な動詞の 連用形+に(境す→境しに、定額 7200)や断片連鎖に負ける
    // (さかいしにある→境しにある。ユーザ報告 2886)。収穫床の免除(2678)を地名なら読み 4 字から認め、
    // 直前の span に地名があるときは 連用形+に を立てない
    static let multiClauseKanjiPlaceNameSuffixCharacters: Set<Character> = ["市", "町", "村", "区", "郡", "県"]
    static func isKanjiPlaceNameSurface(_ surface: String) -> Bool {
        guard surface.count >= 2, let last = surface.last,
            multiClauseKanjiPlaceNameSuffixCharacters.contains(last) else { return false }
        return KanaKanjiConverter.isAllKanjiSurface(surface)
    }
    // 格助詞+いい を丸ごと飲む漢字語(はいい=廃位/配位/配意)は名詞の直後には立たない(和食廃位なー。ユーザ報告 2886)。
    // 廃位(6338)は 和食 の後で は(2483)+いい(4508)より 153 安く、な(1 字)は いい→な 2535 で救われるが
    // なー(2 字クラスタ)は述語直後クランプ(読み末尾 い)で両者 1200 に揃い 廃位 が勝つ。王の廃位 のように
    // 助詞の後は正当なので、直前がかな以外の体言のときだけ減点する
    static let multiClauseParticleIiSwallowingReadings: Set<String> = ["はいい", "がいい", "をいい", "にいい", "といい", "もいい"]
    static let multiClauseParticleIiSwallowingPenalty = 2500
    // 来た(misc curated。床 1500/文頭 700)は は/を の直前と の+文末では立たない(来たは/来たを は非文、
    // その来た/ベーズの来た は連体で後続が要る)。北 に譲る(2885、抜き取り検査 32 件)
    static let multiClauseKitaCuratedNonPredicatePenalty = 5000

    // 直後が助詞でない(=名詞用法として支えが無い)位置かどうか
    static func isParticleReadingKanjiWithoutNounSupport(
        surface: String,
        reading: String,
        end: Int,
        chars: [Character]
    ) -> Bool {
        guard surface.count == 1, surface != reading,
            multiClauseParticleReadingsForClauseHeadGuard.contains(reading) else {
            return false
        }
        guard end < chars.count else {
            return false
        }
        return !multiClauseParticleFollowerCharacters.contains(chars[end])
    }
    // かね(終助詞、seed でかな先頭)と 疑問の か も文頭には立たない: かねもってて が かね(5954)+持ってて、次いで
    // か(BOS bigram 4065)+ね(3177) の断片連鎖で 金持ってて(単漢字名詞→動詞の無助詞減点 600 込み)に勝っていた(2803)
    // て(接続助詞)も文頭には立たない(2806): てでやってた が て(BOS bigram 2591)+で で 手(6932)+で に勝ち、手で が候補に 1 つも出なかった
    // な(連体・終助詞)も文頭には立たない: なにするひと が な+にする(curated 床 1500)+人 で 何する人 を消していた(2840)
    static let multiClauseBOSPenalizedParticles: Set<String> = ["は", "が", "を", "へ", "も", "に", "か", "かね", "て", "な"]
    // 終助詞 ね も文頭には立たない: ねはえんぶん が ね(BOS 5530)+は で 根(7101)+は に勝っていた(learningBOX 検査 3693)。
    // 上の表に入れると文頭を助詞に割る別解(multiClauseBOSParticleSplitAlternativeHeads)にも加わるので、減点だけの別表にする
    static let multiClauseBOSPenalizedFinalParticles: Set<String> = ["ね"]
    // 文頭助詞の減点を、直後が活用派生の述語のときに打ち消す助詞(2818)。がでないのだけど(が+出ない)のように
    // 文の途中から打ち始めた入力では格助詞+述語が自然。か/かね/て(接続助詞・終助詞)は対象外
    static let multiClauseBOSParticleBeforePredicateExemptParticles: Set<String> = ["は", "が", "を", "も", "に"]
    // 語+助詞 の連文節を、語の seed の順に並べる opt-in(よもぎを。3753)。全 seed に掛けると あったが/きのうは/さいきんが の
    // 文脈での並び(助詞ごとに手調整済み)を崩す(全網 9 件)
    static let multiClauseSeedOrderParticleLeadReadings: Set<String> = ["よもぎ", "おみやげ"]  // おみやげ(3762)
    // かな先頭の seed 順の変種繰り上げを、文頭か直前がかなのときだけにする読み(5分以内に に いない/居ない を混ぜない。3752)。
    // なくし/よう 等は名詞・述語の直後でも seed 順が正しい(入る気なくした/出るようになった)ので対象外
    static let multiClauseSeedOrderNeedsKanaPrevReadings: Set<String> = ["いない"]
    // 句の登録語が跨ぐと床を外す常用語の unigram 上限(時期 4556 は対象、た+き の 滝 5874 は対象外=起きた気がする を守る。3765)
    static let multiClausePhraseCrossedCommonWordMaxUnigram = 5000
    // 句の登録語(気を遣う/気にかける)が、句の助詞の直前で終わる長い語(洗濯機/測定器/計算機)の最後の 1 字から始まるときも床を外す。
    // せんたくきをつかう が せんたく+気を遣う、そくていきをつかう が 測定+気を遣う、ふんさいきにかける が 粉砕+気にかける だった
    // (洗濯機 6049/測定器 6940 は上の上限 5000 を超える。4235)。上限を上げると 滝(た+き)で 起きた気がする が崩れるので、
    // 跨ぐ語の読みが 4 字以上で、句より 2 字以上手前から始まり、句の助詞の直前で終わるときに限る(LM にある語か、〜機/〜器 で終わる辞書の語)
    static let multiClausePhraseCrossedLongWordMinReadingCount = 4
    // 〜機/〜器 の登録語(翻訳機/学習器/分析器。misc の □ 〜器/〜機)の最後の き から、よく使う語が始まって先へ続くときの unigram の上限。
    // 床(1500)があると ほんやくきのう が 翻訳機+脳、がくしゅうきかん が 学習器+感、ぶんせききき が 分析器+機、ぶんるいきじゅん が
    // 分類器+順 になった(機能 4237/記録 4260/機関 4591/機器 4775/期間 4816/基準 4889/季節 5490 は対象、帰化 6406/記入 6183 は対象外)。
    // 跨ぐ語は読み 3 字以上か きき(機器/危機)。2 字の きた(北)/きみ(君)/きよ(清)は 分析器より/分析器みたい を巻き込むので見ない。
    // 語を全部 supplyOnly にする案は、へんかんき が 変換+機 の合成に負けて 変換器 が消え、せいぎょきをつける が 制御+気をつける に
    // なったので採らない(4235)
    static let multiClauseMachineSuffixCrossedCommonWordMaxUnigram = 5600
    // 活用形そのものの登録語(隠して)にも同じ床外しを掛ける、読みの長さの下限(4009。来た=きた 等の短い登録語は対象外)
    static let multiClauseInflectedCuratedCrossedCommonWordMinReadingCount = 4
    // 活用形のノード(読み 4 字以上・漢字あり)が、手前から続く常用語を 2 字以上ずつ跨ぐときの減点(4010、ユーザ報告)。
    // けいかくしてく が 系+隠してく(12225)、けいかくしていきたい が 系+隠していきたい で、計画 を割っていた
    // (計画してく という 1 ノードは無く、計画+し+て+く は 17901)。打っている途中で 計画 と 系隠 が入れ替わる
    static let multiClauseDerivedNodeCrossingCommonWordPenalty = 6500
    // 文末の活用形の同点を単文節の先頭にそろえるときの、読みの長さの下限(定義は使う側のコメント。4010)
    static let multiClauseFinalDerivedTieBreakMinReadingCount = 4
    static let multiClauseFinalDerivedTieBreakExcludedPrevSurfaces: Set<String> = ["が", "を", "に", "で", "へ"]
    // 同じ床外しを「跨ぐ常用語が直前の漢字ノードと同じ位置から始まる」ときだけ広げる上限(3634-3635)。びょうきになる が
    // 秒(4933)+気になる(床 1500)の 秒気になる、ゆうきがある が 言う+気がある の 言う気がある になっていた(ユーザ報告)。
    // 病気 5456/元気 5912/勇気 6037 を対象に、平気 6911 は外。上の上限を上げる案は 滝 5874 で 起きた気がする が崩れるため
    // 不採用。滝(た+き)は 起きた の途中から始まるので位置の一致で除外される
    static let multiClausePhraseCrossedCommonWordFromPrevStartMaxUnigram = 6500
    // 漢字 1 字+格助詞(が/を/に)で始まる 3 字以上の句(気がある/気を遣う/目が覚める。3765)
    static func isKanjiHeadParticlePhrase(_ surface: String) -> Bool {
        let chars = Array(surface)
        guard chars.count >= 3, let head = chars.first?.unicodeScalars.first,
            (0x4E00...0x9FFF).contains(head.value) else {
            return false
        }
        // の で始まる句(巳の日/寅の日/気のせい)も同じ(4016、Mac 版で見つかった崩れ: やすみのひ が やす+巳の日 の やす巳の日。
        // 休み を 1 字跨いで、床つきの 巳の日 が 休み+の+日 より安かった)
        return chars[1] == "が" || chars[1] == "を" || chars[1] == "に" || chars[1] == "の"
    }
    // の で始まる句の登録語が跨ぐと床を外す常用語の unigram 上限(休み 6601 を対象にする。該当する登録語は 13 語だけ)。
    // 跨ぐ語の手前の部分が助詞(は/が/を…)のときは数えない: それは+気のせい の は|き は 破棄 が跨ぐ形になるが、は は助詞で、
    // 手前の語を割っているのではない。が/を/に で始まる句は今までどおり 5000(起きた気がする を守る。3765)
    static let multiClauseNoPhraseCrossedCommonWordMaxUnigram = 7000
    // 数以外+両 の減点(3769)
    static let multiClauseRyouCounterAfterNounPenalty = 3000
    // 名詞+受身・可能の られる の減点(3695)
    static let multiClauseRareruAfterNounPenalty = 2000
    // 単文節の先頭(seed)に差し替えない 語の読み → 助詞(singleTopLeadBeforeParticle)。冬季には(季節の には)は
    // 連文節の 冬季 を残す(ユーザ指定 3696。とうき 単独・とうきは 等は seed 2963 の 陶器 先頭のまま)
    static let multiClauseSingleTopLeadKeptTails: [String: Set<String>] = [
        "とうき": ["には"],
        // らん/りん/ひそ は、語だけの並びを表示の表(presentation_orders)で決めていて、単文節の先頭(蘭/燐/砒素)と違う。
        // 欄がない/リンがない が 蘭がない/燐がない になっていた(4259)
        "らん": ["が", "は", "も"], "りん": ["が", "は", "も"], "ひそ": ["が", "は", "も"]
    ]
    // 述語+接続助詞 から+の(来たからの)は非文。同じ区間の名詞(北)で覆った経路を最良にする差の上限(3696)
    static let multiClausePredicateKaraNoNounAlternativeMaxDelta = 3000
    // ほう/方+が+です の減点(3696)
    static let multiClauseHouGaDesuPenalty = 2000
    // 数以外+杯(ばい/ぱい)の減点(3695)
    static let multiClauseSequentialVoicingHaiAfterNonNumeralPenalty = 3000
    // 複合語の中でだけ使う読みの語(表記 → その読み)。中身は Rules/compound_only_readings.tsv。前が文頭か かな(助詞等)のときは
    // 複合語の後ろ側でないので減点する。喧嘩(げんか)は 夫婦喧嘩/親子喧嘩 の連濁で、単独では けんか。当月のげんかを が 当月の喧嘩を だった
    // (喧嘩@げんか 5737 < 原価 7401。ユーザ指摘 3736)。夫婦+喧嘩 のように漢字の語の後ろは減点しない(辞書に 1 語で無い複合が
    // 崩れるので抑制はしない)。4261 で表にして、林(りん)・店(てん)・腕(わん)を足した(読みごとに どこでも下げる と、ブナ林/雑木林 が消えた)
    static let multiClauseCompoundOnlyReadingsBySurface: [String: Set<String>] = {
        var readingsBySurface: [String: Set<String>] = [:]
        for (reading, surfaces) in ReadingSurfaces(ConversionRuleTables.compoundOnlyReadings) {
            for surface in surfaces { readingsBySurface[surface, default: []].insert(reading) }
        }
        return readingsBySurface
    }()
    static let multiClauseCompoundOnlyReadingAfterNonNounPenalty = 3000
    // 超(ちょう)+述語/形容動詞の語幹(4263、ユーザ報告)。文頭の ちょう は 長 5023、町 5077、超 5227 とほぼ同じ値で、
    // ちょうかんたん が 長簡単/町簡単、ちょうたのしい が 長楽しい/町楽しい だった(超簡単 は 204 差の 3 番め)。後ろが述語
    // (楽しい/疲れた)か形容動詞の語幹(簡単/便利)なら 超 に加点する。名詞が続く形(長時間/町役場/超特急)は辞書の語のまま。
    // 形容動詞の語幹は、その語→な の言語モデルの値で見る(multiClauseNaAdjectiveBigramThreshold。地味 255、簡単 568、元気 1129。
    // 名詞も 〜なので で な が続くが値は高い: 子供 3050、問題 3121、人間 3327)
    // 動詞(超疲れた)は、ちょう から始まってもっと長い語(調整/調査)が無いときだけ。あると、その語のサ変の活用を割る
    // (ちょうせいしなければ が 超+制しなければ。小説の検査 4263)。形容詞と形容動詞は長い語があっても加点する(ちょうかんたん の 長官)
    static let multiClauseChouPrefixBeforePredicateBonus = 1500
    // 名詞+で+冴えない(4263、ユーザ報告)。りょうりでさえない が 料理で冴えない で、助詞の でさえ+ない(料理でさえない)が
    // 候補に無かった(で→冴えない 11955、で→さえ→ない 13262 の 1307 差)。で の前が名詞のときは 冴え で始まる語を下げる。
    // 形容動詞の語幹の後ろ(地味で冴えない)と、述語の後ろ(読んで冴えない)は下げない
    static let multiClauseSaeAfterNounDePenalty = 2500
    // 指示語(その/この/あの/どの)の直後の 間(ま)の減点(3739)。その間 は そのあいだ/そのかん と読み、そのま とは読まない
    // (ユーザ判定: その間 は vin の ソノマ と競合しない)。その+間(ま) が ソノマ(7995)より安く、そのまのかくかうんてぃと が
    // その間の各カウンティと、なぱでもそのまでも が その間でも だった(learningBOX 確認表 3697 の [直す])
    static let multiClauseDemonstrativeMaPenalty = 3000
    static let multiClauseDemonstrativeFollowingParticles: Set<String> = ["まで", "から", "より", "が", "を", "に", "で", "へ"]
    // 二(ふた)の直後の助詞(二も/二の)の減点(3740、ユーザ指定: ふたも→蓋も→フタも→布田も→二も)。数の ふた は 二つ/二回り の
    // ように後ろに語が付き、助詞は付かない。LM の 二(3941)は数の に の統計で、ふたも が 二も だった
    static let multiClauseFutaNumeralBeforeParticlePenalty = 3000
    // 二(ふた)で文が終わる形の減点(4258)。数の ふた は後ろに必ず語が付く。なべのふた が 鍋の二、びんのふた が ビンの二 だった
    static let multiClauseFutaNumeralAtEndPenalty = 8000
    // 名詞(漢字かカタカナで終わる語)の直後の ビン の減点(4258)。登録語(misc)の ビン は、びんにつめて が 便に詰めて にならないように
    // 1500 と安くしてあり、名詞に直接付く形(こうくうびん が 航空ビン、しんけいかびん が 神経科ビン)まで取っていた。
    // 牛乳瓶/ビール瓶/航空便 は 1 語として辞書にある。の・を などの助詞、い・な の形容詞の後ろは変えない。
    // かなのままの名詞(くうき)の後ろも同じに下げる(下げないと くうきビン だけが残る)
    static let multiClauseContainerBinAfterNounPenalty = 6000
    // 意向形 しよう(misc の curated かな にしよう を含む)の直後に する の活用(し/した/される/する)は続かない(3739、ユーザ判定:
    // 使用した は一般によく使う)。にしよう(curated の床 1500)+し+た が に+使用した より 1730 安く、食品にしようした/
    // 研究のためにしようしたい絵/チーズにしようされる菌 だった(learningBOX 確認表 3697 の [直す])
    static let multiClauseVolitionalBeforeSuruPenalty = 3000
    // 補助語彙の固有名(LM に無いか稀)の直後の は で始まる漢字の語(Arinto+破産)の減点(3739、ユーザ判定: 区切りが変)。
    // 固有名+は(助詞)+酸 が 破産 より 3688 高く、アリントは酸が が Arinto破産が だった。とパーク端の も同じ型
    static let multiClauseLoanwordThenHaWordPenalty = 4000
    // 補助語彙の固有名+を+擁する(アレンテージョを擁します。要します と同点で並びの順だった。3739、ユーザ判定: 擁します は一般の語)
    static let multiClauseLoanwordObjectYouBonus = 1000
    // の+かどこか の減点(3760)。上+の と 上野 の差 870 を越える幅
    static let multiClauseKadokokaAfterNoPenalty = 3000
    // だろう/でしょう の途中で漢字・カタカナの語へ区切る減点(3710)。いるだろうし で 居る+だ+労使 が 居る+だろう+し に 1707 差、
    // 労使 を外すと 居る+だろ+牛 が 164 差で勝っていた
    static let multiClauseSplitDarouPenalty = 3000
    // サ変名詞+の+旅(たび) の減点(3710)。変換の旅に が 変換のたびに/変換の度に に勝っていた(〜するごとに の たび)
    static let multiClauseSuruNounNoTabiTravelPenalty = 3000
    // 見てみ〜(見てみたい/見てみる)1 ノードの加点(3758)。み+て+みたい の割れ(6042)と 派生 7200 の差 1158 を越える幅
    static let multiClauseMiteMiruBonus = 2000
    // て形+漢字の述語の加点(3751)。切手(6717)と派生の 切って(7200)の差 483 を越える幅
    static let multiClauseTeFormBeforePredicateBonus = 800
    // 上の加点から外す補助動詞の読みの頭(ほしい/いる・いく/みる/しまう/あげる/くれる/もらう/いただく/おく/かれる(いかれる の縮約)/来る)
    static let multiClauseTeFormAuxiliaryReadingPrefixes: [String] = ["ほし", "い", "み", "しま", "ちゃ", "あげ", "くれ", "もら", "お", "かれ", "き", "く", "こ", "や"]
    // 連用形の後ろで かなのまま安くする補助動詞 まくる の形(3730)
    static let multiClauseMakuruAuxiliaryReadings: Set<String> = ["まくり", "まくる", "まくって", "まくった", "まくってる", "まくってた", "まくれ"]
    // 文頭の裸の助詞を跨いで LM 収録の辞書語が立つとき(もうまく=網膜、はなにみず=花に水)の追加減点(2819)。
    // も(BOS 減点込み 5172)+うまく(かな副詞ボーナスで -500)が 網膜(7579)を 2900 差で跨いでいた
    static let multiClauseSentenceInitialParticleOverlapPenalty = 3500
    // 文頭の単独の名詞 度(ど)の直後が の のとき(どのかでしょう が 度のかでしょう だった。疑問の どの を勝たせる。4213、ユーザ指定: 度 は
    // 単独の名詞ではほとんど使わない)。確定済みの数字の直後(3+どの=3度の)は助数詞なので掛けない。度の強い/度の過ぎた は登録語の
    // 1 語なので掛からない。読み ど の 度 を一律に下げると 度以内/度し難い/さらに二度 の並びが崩れた(全テストで 3 件)ので、文頭の 度+の だけ
    static let multiClauseSentenceInitialDegreeNounPenalty = 3000
    // 文語の形容動詞の連体形 たる の読み(遷移ごとの判定を整数の比較で済ませる。multiClauseTaruAdjectiveFollowerPenalty)
    static let multiClauseTaruReadingID = MultiClauseSymbols.id("たる")
    // 付属の語と同じ読みの名詞の加減点(multiClauseFunctionWordRivalCost。4215)。
    // 連体の形の直後の 時(じ)/地(じ)は下げ、字 を少し上げる(うすいじ は 薄い字。ユーザ報告)。薄い+時 は 薄い+字 より 2,100 ほど安かったので、
    // 上げ下げの合計(4,500)はそれを越える幅。この幅だと 時 は別の候補の枠(差 4,000 まで)からも外れる(大きな時で。4120 のテストを合わせた)
    static let multiClauseJiTimeAfterKanaModifierPenalty = 3500
    static let multiClauseJiGroundAfterKanaModifierPenalty = 3000
    static let multiClauseJiLetterAfterKanaModifierBonus = 1000
    // 述語の直後の 用(よう)。なった+用+に が なった+よう+に に勝っていた差(1,600 ほど)を越える幅
    static let multiClausePurposeNounAfterPredicatePenalty = 4000
    // 連体の形の末尾の字(彼の/きれいな/美しい/書いた/読んだ/走る/行く…)。この後ろの とこ は ところ のくだけた形
    static let multiClauseAdnominalTailCharacters: Set<Character> = ["の", "な", "い", "た", "だ", "る", "う", "く", "ぐ", "す", "つ", "ぬ", "ぶ", "む"]
    static let multiClauseSentenceFinalSuruStemBonus = 4500
    // 入力の終わりの し を する の連用形と見る、連用形の名詞の末尾の字(上書き/一回り/横向け)。し/い/て/に は別の語と紛れるので入れない
    static let multiClauseContinuativeNounTailCharacters: Set<Character> = ["き", "ぎ", "ち", "び", "み", "り", "け", "げ", "せ", "べ", "め", "れ", "え"]
    // に/を の直後の入力の終わりの名詞の し(詩/市/死)を下げる幅(かな の し の持ち上げと同じ)
    static let multiClauseSentenceFinalNounShiAfterCaseParticlePenalty = 4500
    // 連体の形の後ろの とこ(ところ のくだけた形)。かな を上げ、床 を同じだけ下げる
    static let multiClauseColloquialTokoAfterAdnominalBonus = 2500
    // 終助詞の かな+引用の と(なんでかなと が なんで叶人、どうしてかなと が どうして叶人 だった。名前の かなと(叶人/奏斗…)の
    // 1 ノードが かな+と より 230〜375 安い。いいかなと/そうかなと は元から かな。4216、ユーザ報告)。文頭の かな(仮名と漢字)には掛けない
    static let multiClauseFinalKanaQuotativeToBonus = 1500
    // 接尾の 中(じゅう。一日中/世界中/体中/町中)は読みが 2 字以上の語に付く。読みが かな 1 字の語の後ろ(文頭の し+中、市+中)に立って、
    // しじゅう が し中 だった(し 2,737+中 4,174 が、1 語の 四十 7,203/始終 7,599 より 300〜700 安い。4217)。差を越える幅
    static let multiClauseJuuSuffixAfterSingleKanaPenalty = 3000
    // 文頭の で/と+漢字 2 字以上の派生述語への加点(3502)。追加語彙のかな語の床(1500)に勝つ幅
    static let multiClauseBOSDeToKanjiPredicateBonus = 2500
    // 文頭助詞に割った代替経路(適用箇所のコメント参照。3142)を出す上限。はいったばかり で
    // は+行った は 入った より 1783 高い。桁違いに高い経路(助詞から始まる断片が成立しない読み)は出さない
    static let multiClauseBOSParticleSplitAlternativeMaxDelta = 4000
    // 文頭助詞の跨ぎ減点を払い戻す派生述語の後ろに続いてよい終助詞の連なり(3500)。終助詞の表+関西の やろ/やん/ねん
    static let multiClauseBOSRefundPredicateFollowers: Set<String> = multiClauseFinalParticleReadings.union([
        "やろ", "やろう", "やろな", "やん", "やんか", "やんな", "ねん", "やな", "やで", "やし", "で", "わ",
        // 述語の後ろに付く接続助詞(しないと/しないのに/したとか。3502)
        "と", "とか", "のに", "ので", "けど", "から", "し",
        // 接続助詞+終助詞(売らないとね/売らないとな。もうらないとね が 網羅ないとね で、も売らないとね が候補に無かった。ユーザ報告 3640)
        "とね", "とな"
    ])
    // 文頭を助詞に割った別解を出す助詞(3142/3493/3495)。減点の表(上)に で/と を足したもの。で は語頭にもなるので減点はしないが、
    // でかいししないと が でかい+四肢 だけで で+開始しないと が候補に無かった(ユーザ報告)。コストは動かさず別解として添える
    static let multiClauseBOSParticleSplitAlternativeHeads: Set<String> = multiClauseBOSPenalizedParticles.union(["で", "と"])
    // 上の重ね減点は 3 字以上の語に限っていた(這う=はう 7272/乳=にう 6054 を潰さないため)が、2 字でも LM unigram が
    // この値以下の常用語(何 4529)が文頭から立つなら同じく適用する。なにするひと→な+にする+人 で 何する人 が
    // 候補から消えていた(ユーザ報告 2840)。這う/乳 は閾値の外
    static let multiClauseBOSOverlapStrongTwoCharUnigramMax = 5000
    // 単独名詞になれない 1 字漢字(総/想/双/葬/曹 等。品詞表は無い)の LM 側の代理判定(2841): 格助詞・の・文末への
    // 連接が LM で観測されている数が閾値未満なら「単独で名詞の位置に立たない字」とみなし、直後が格助詞/の/文末のとき減点。
    // 実測(あぶらのそう): 層 7 件 / 相・僧 7 / 草・宋 4〜5 / 想 1(を のみ)/ 総・双・葬・曹・倉 0。
    // 油の総/脂の想 が変種に並んでいた(ユーザ報告)。倉(くら)のような低頻度の実名詞は巻き込むが、単独用法は稀
    static let multiClauseStandaloneNounEvidenceFollowers: [String] = ["が", "を", "は", "の", "に", "も", multiClauseEOSMarker]
    static let multiClauseStandaloneNounMinEvidence = 2
    static let multiClauseWeakStandaloneKanjiBeforeParticlePenalty = 2500
    // 動詞の終止形と同じ読みの名詞(かえる: 変える/帰る/買える と 蛙。4237)。読み → 名詞の表記
    // (1) その名詞は上の「単独で名詞の位置に立たない 1 字漢字」から外す。蛙 は LM に 蛙→の しか無く(生き物の名前は
    //     Wikipedia では カエル とカタカナで書く)、総/想 と同じ扱いで 2500 下げられていた
    // (2) その読みの終止形の直後の を/は/も は下げる。終止形に を/は/も は続かない。止むを得ない/言うは易く のような
    //     決まった言い方は同じ読みに名詞が無いので、この表に入れない。が/と/の は接続助詞・準体助詞として終止形に続く
    //     (帰るが/帰ると/帰るのが)ので下げず、連語(蛙が跳ぶ/蛙が鳴く)と の をまたぐ組(蛙の歌)で決める
    // かえるをつかまえる が 変えるを捕まえる、かえるはりょうせいるい が 変えるは両生類、かえるもいる が 変えるもいる だった(ユーザ報告)
    static let multiClauseNounHomophonesOfDictionaryFormVerbs: [String: Set<String>] = ["かえる": ["蛙"]]
    static let multiClauseNounHomophoneOfDictionaryFormVerbSurfaces: Set<String> =
        multiClauseNounHomophonesOfDictionaryFormVerbs.values.reduce(into: Set<String>()) { $0.formUnion($1) }
    static let multiClauseDictionaryFormVerbBeforeNounParticlePenalty = 3000
    // 連体修飾を受けない稀読み(読み→表層。2842): 他人(ひと) は Sudachi で たにん 2546 ≪ ひと 6548 と稀な読みで、
    // 使われるのは 他人の言うことは/他人に言われて のような裸の主題名詞の位置。赤の他人/死んだ他人 のように
    // 述語・の・な の連体修飾を受けた 他人 は たにん と読む(ユーザ指摘)。修飾直後は減点し、seed 順の変種繰り上げからも外す
    static let multiClauseUnmodifiableRareReadingSurfacesByReading: [String: Set<String>] = [
        "ひと": ["他人"]
    ]
    static let multiClauseUnmodifiableRareReadingAfterModifierPenalty = 3000

    // 人名(sqlite person_names: Sudachi の 名詞,固有名詞,人名,姓/名)を使う 2 規則(2845):
    // (1) かなの敬称(さん/さま/くん/ちゃん)の直前は人名を優先。きたがわさん は LM が 北側 5663 < 北川 6010 で
    //     北側さん が先頭だった(→さん の bigram はどちらも未観測)。差 350 を跨ぐ幅
    // (2) 収穫底値(wc≥10000)の人名は、漢字/カタカナの断片(非かな・非人名・非 curated)の直後には立たない。いつもまんせきな が
    //     マン+昔奈(姓 せきな、wc10000)で 満席+な を押し出していた(な の名詞直後減点 9394 より 昔奈 9500 が僅差で安い)
    // 目的語+助詞+動詞の連語(object_verb_collocations.tsv)で、助詞と動詞の間に挟まっても連語として扱う様子の副詞。
    // 写真も きれいに とれてますね が 取れて だった(写真+撮る の連語が隣接の形しか見ていなかった。ユーザ指定 3649)
    static let multiClauseObjectVerbSkippableAdverbs: [String] = [
        // もう は もうける/もうしこむ の頭と紛れるので入れない(3649)
        "きれいに", "うまく", "じょうずに", "ちゃんと", "しっかり", "すぐに", "すぐ", "よく"
    ]
    static let multiClausePersonNameHonorificReadings: Set<String> = ["さん", "さま", "くん", "ちゃん"]
    // 動詞の終止形と同じ読みの名(守/まもる と 守る、茂/しげる と 茂る、忍/しのぶ と 忍ぶ)。同じ区間に 名の表層+読みの末尾 1 字 の
    // 辞書語(送り仮名つきの動詞)があり、敬称が続かないときだけ名を下げる。しっかりまもるには が しっかり守には だった
    // (守→には 2636 が 守る→には 3144 より安い。ユーザ指定 3646)。敬称つき(まもるさん)と単文節の並びには効かない
    static let multiClauseVerbHomographGivenNamePenalty = 1200
    // 直後が敬称か が/を/は(動詞の終止形には付きにくい)なら逆に名を上げる。まもるさんがきた/まもるがきた が
    // 守るさん/守るが だった(ユーザ指定 3649)。も は 守るも攻めるも、に/と は 守るに値する/守ると があるので入れない
    static let multiClauseVerbHomographGivenNameContextBonus = 3000
    static let multiClauseVerbHomographGivenNameParticles: Set<Character> = ["が", "を", "は"]
    static let multiClauseVerbEndingKana: Set<Character> = ["う", "く", "ぐ", "す", "つ", "ぬ", "ぶ", "む", "る"]
    static let multiClausePersonNameBeforeHonorificBonus = 1500
    // の/姓 の直後で、敬称が続く かなの名(person_names に かなの表記で載る名)は かなのまま人名として読む(3610、ユーザ指定)。
    // らーめんのりんさん/いちのせりんさん が リン酸(1 語)に負けていた(一ノ瀬+リン酸 13977 < 一ノ瀬+りん+さん 約 19000)。
    // 単独の りんさん は従来どおり リン酸
    static let multiClauseKanaGivenNameAfterNoOrSurnameBonus = 10000
    // 上の規則は読みが 2 字以下の名(りん)だけ。3 字以上の名(けいこ/あきこ/ゆうこ)は 姓+名+さん でも漢字の名を先にする
    // (さとうけいこさん が 佐藤けいこさん だった。4108、ユーザ指定)。短い名は リン酸 のような別の語に取られやすいので、かなのまま
    static let multiClauseKanaGivenNameBeforeHonorificMaxReadingCount = 2
    // かなの名の加点を外しただけだと、名(語コストは収穫帯)が切れ端の鎖に負ける(さとうけいこさん が さ統計古参)。姓の直後で敬称が続く
    // 漢字の名(読み 3 字以上)を上げる。名どうしの並びは変わらない(圭子、恵子 の順のまま)
    static let multiClauseKanjiGivenNameAfterSurnameBeforeHonorificBonus = 5000
    // 読みが の で終わり、の を語の字に吸い込んだまれな語(マリノ、名の 万莉乃/丸乃)が、1 字の漢字の名詞(目/手/顔)やカタカナの語の
    // すぐ前に助詞なしで立つときは下げる。名詞に続くなら 語+の+名詞(麻里の目)が普通(まりのめは が マリノ目は、
    // なかはらまりのせりか が 中原マリノセリカ だった。4108、ユーザ指定)。語だけの変換の 4024(助詞を名前の字に吸った語より 語+助詞)の
    // 文の中の版。よく使う語(ピアノ教室/カジノ/ミラノ)を巻き込まないよう、カタカナの語と名のうち LM の値が高い(まれな)ものだけ。
    // の を除いた読み(まり)に語があるときだけ
    static let multiClauseParticleAbsorbingNameMinUnigram = 7000
    static let multiClauseParticleAbsorbingNameBeforeNounPenalty = 3000
    static let multiClauseKanaGivenNameFollowingParticles: Set<Character> = ["は", "が", "を", "に", "と", "の", "も", "や", "へ", "で", "か", "よ", "ね", "っ"]
    // 文頭の「名(名前)」1 ノードが一般語の分割を割るのを止める(いつおきた→五男来た。ユーザ報告 2917)。
    // 五男(いつお)は Sudachi の人名で word_cost 9123、しかも同表層 五男(ごなん)の LM unigram 6856 を読み跨ぎで借りるため
    // いつ(6386)+起きた(派生 6400)より安くなっていた。姓は文頭に立つのが普通(田中です)なので対象外、
    // Sudachi の実績が薄い(word_cost 8700 以上)名だけ、かつ入力全体がその名前でないときに減点する
    static let multiClauseSentenceInitialGivenNameWordCostFloor = 8700
    static let multiClauseSentenceInitialGivenNameSplitPenalty = 4500
    static let multiClauseHarvestedPersonNameAfterFragmentPenalty = 3000
    // 格助詞込みの副詞的 1 ノード(次に/一気に/まるで 等: 漢字+末尾かな に/で で、読みも同じ助詞で終わる)の直後は、
    // 助詞直後と同じく述語が続くのが自然なので活用派生の割引を許す(2818)。つぎにきたきゃく が
    // 次に(curated)+来た(OOV 7200)で 次に+北+客 に負けていた。かな識別(ついで 等)や 1 字は対象外
    static func isParticleTailedAdverbialSurface(_ surface: String, reading: String?) -> Bool {
        // 副詞(漢字も残す)のかな識別(とくに)は漢字(特に)で判定する(同じ語の別表記。とくにお願いします が 特に のままだった。3633)
        if let reading, surface == reading, let kanji = multiClauseAdverbKanaFirstKanjiByReading[reading] {
            return isParticleTailedAdverbialSurface(kanji, reading: reading)
        }
        guard surface.count >= 2, let last = surface.last, last == "に" || last == "で",
            let reading, reading.last == last, surface != reading else {
            return false
        }
        return surface.contains { !("ぁ"..."ゖ").contains($0) && $0 != "ー" }
    }
    // 接続助詞「し」は述語(動詞終止形/形容詞/だ)にしか付かない。ただし文中・文頭の し は
    // 「する」の連用形(して/した/しない/しまう の分割由来、サ変の 勉強し+まくり)なので、
    // 適用は「入力末尾の裸の し」に限る ─ 限定しないと してもらった→シテもらった、
    // べんきょうしまくり→ベン供しまくり 等を軒並み壊す(検証で8件退行)。名詞直後の裸の し は非文だが、
    // 姓の1ノード(前田 uni 5390)が 前(4035)+だし(6401)を大きく下回るため
    // 「しけんまえだし→試験前田し」のような誤分割が勝つ。非述語直後の し を減点して
    // 前+だし 経路を通す。名詞の し(詩/市/死)は surface != reading なので対象外(2606)。
    static let multiClauseKanaShiAfterNonPredicatePenalty = 6000
    // 文の途中の し は する の連用形なので、前の語はサ変名詞(開始し/勉強し)か、を/と などの助詞。サ変名詞でない名詞
    // (甲州/建物)の直後には続かない(甲州+し+勝沼町 が 甲州市勝沼町 に勝った: つながりの値段は文章中の実績だけで決まり、
    // 実績の無い組も禁止にはならず、し はどの語の後ろでも安い。3810、ユーザ指摘)。対象は、漢字・カタカナで終わる 2 字以上・
    // 読み 3 かな以上の辞書の名詞だけ。1 字の語幹(化し/達し/視し)、かなで終わる語、活用する語、助詞の後ろはそのまま
    static let multiClauseMidSentenceShiAfterNonSuruNounPenalty = 4000
    // 副助詞の しか は否定と組になる(〜しかいない/しかない/しかなかった)。いない の値段が高く(7200)、友達+しか+いない が
    // 友達+視界+ない に負けていた(私しかいない/先生しかいない も同じ。3811、ユーザ指摘)。かなで終わる否定の述語だけに加点する
    static let multiClauseShikaThenNegativeBonus = 6500
    // ラテン文字の語の直後の 側(Rhein+側 はドイツやスイス。ライン川 が正しい)。ラテン文字で書く固有名+がわ は川の名前で、
    // 側 は 右側/会社側 のように漢字・かなの語に付く(3812、ユーザ指摘)
    static let multiClauseGawaSideAfterLatinPenalty = 4000
    // 〜科+じゅう(中/十/重)。科 の後ろに 中(じゅう)は付かない(色素の+こいか+じゅう が コイ科+中/鯉科+中。濃い果汁 が正しい。
    // misc に足した コイ科 は安く立つので組の加点では足りなかった。3813、ユーザ報告)
    static let multiClauseKaThenJuuPenalty = 6000
    // 飼う動物の直後(を を省いた話し言葉)の 飼う の活用形に加点(犬飼いたい が 犬+解体、犬飼ってる が 犬+買ってる。3815、ユーザ指摘)。
    // 連語の表(犬を飼う/猫を飼う)は を の後ろだけなので、ここで補う。〜ってきた/〜ってくる は 買ってきた がふつうなので除く。
    // 魚 は食べ物として買う方が多いので表に入れない
    // 3500 では 鳥+飼いたい(10327)が 取り+買いたい(10305)に 22 だけ負けた(とりかいたい。3817)
    static let multiClauseKeptAnimalThenKauBonus = 4000
    // に+ついで は 次いで(ボルドーに次いで2位。継いで/ついで だった。継ぐ は を を取る: 家業を継いで。3815、ユーザ指定)。
    // 次いで に加点し、ほかの表記(継いで/ついで/接いで)に同じ幅で減点する
    static let multiClauseNiTsuideBonus = 3000
    // 助詞の直後の 単独のかな ら。複数の ら(彼ら/私たちら)は名詞の後ろにしか付かない(まで+ら+の が マデラの に勝った。3815、ユーザ指摘)
    static let multiClauseStrayRaAfterParticlePenalty = 4000
    static let multiClauseParticlesBeforeStrayRa: Set<String> = ["まで", "から", "に", "を", "が", "で", "と", "へ", "は", "も", "の", "より"]
    static let multiClauseKeptAnimalSurfaces: Set<String> = [
        "犬", "イヌ", "いぬ", "子犬", "猫", "ネコ", "ねこ", "子猫", "ペット", "ウサギ", "うさぎ", "兎", "ハムスター", "インコ", "小鳥", "鳥",
        "金魚", "メダカ", "めだか", "熱帯魚", "亀", "カメ", "牛", "馬", "豚", "羊", "ヤギ", "山羊", "鶏", "ニワトリ", "蚕",
        "カブトムシ", "クワガタ", "フェレット", "リス", "オウム", "文鳥", "トカゲ", "蛇", "ヘビ"
    ]
    // 文頭の 等(とう)。等 は名詞の後ろに付く語(AやB等)で、文頭には立たない(糖を分解する が 等を。3812、ユーザ指摘)
    static let multiClauseSentenceInitialToSuffixPenalty = 4000
    // ワイン用語優先(デバッグ版)で値段に上限を掛けた語を打ち消す幅。上限 3000 と一般語の差を埋める(3812、ユーザ指摘)。
    // 助詞でない 1 字のかなの直後(ごとに+さ+神蔵。酒蔵 が正しい)と、文脈で一般語に決まる読み(川の+果梗。河口 が正しい)
    static let multiClauseWineTermAfterStrayKanaPenalty = 5000
    static let multiClauseWineTermAllowedPrecedingKana: Set<String> = [
        "に", "を", "が", "へ", "と", "で", "は", "も", "の", "や", "か", "ね", "よ", "な"
    ]
    static let multiClauseWineTermGeneralContextCues: [String: [String]] = [
        // 仕上げ+加工(仕上げ果梗。3812、ユーザ指摘)
        "かこう": ["川", "河", "湾", "海", "港", "江", "仕上げ"],
        // ジロンド川+最下流 が 際+果粒(3812、ユーザ指摘)
        "かりゅう": ["川", "河", "江"]
    ]
    static let multiClauseNegativeTailsAfterShika: [String] = ["ない", "なかった", "ません", "ませんでした", "なく", "なくて"]
    // 動詞て形(活用派生)直後の いって は補助動詞連結「〜ていく」で 行って が正書。
    // 辞書の いって は名詞 一手(wc5771)だけで、行って/言って は派生OOV(7200)のため
    // 連れて一手/連れて言って が上位に出ていた(2628)。行って をクランプで勝たせ、
    // 一手 は て形直後の裸名詞連結として減点する(ここで一手(助詞で+一手)は
    // prev が派生でないため無傷)。
    static let multiClauseTeIkuAuxiliaryCost = 5000
    // 述語(い形容詞/活用派生/辞書形)直後の終助詞かなクラスタ(なあ/ねえ/かな 等)の
    // クランプ。終助詞の遷移は bigram 頼みで、未観測だと素通り(7000/字)に落ち、
    // かわいい+なあ(6967+14000)が 川+いい+なあ(いい→なあ の観測bigram 3372)に
    // 負けていた(2628)。名詞化節クランプ(のが/のは 1200)と同型の文法クランプ
    static let multiClauseFinalParticleAfterPredicateCost = 1200
    // 活用派生のうち、終助詞 よ/ね が付く終止の形の末尾(行った/読んだ/行こう/行きます。4096)。
    // 連用形・て形・仮定形は入れない(て形は別の規則)。〜たい/〜ない も入れない(いたいよ が 射たいよ になり、
    // 砥げない/研げない の決めた並び(3779)が入れ替わった)
    static let multiClauseTerminalFormTailsBeforeFinalParticle: [String] = ["ねえ", "た", "だ", "う", "ます"]
    // かなで書くのがふつうの動詞(いる/ある/なる/する/やる)の漢字表記の頭の字。かなの いる/ある は用言の印が無く上の規則に
    // 掛からないので、漢字の側だけ安くすると いるよ が 居るよ、いたいよ が 居たいよ、なったよ の変種に 成ったよ が出た(4096)
    static let multiClauseKanaPreferredVerbKanjiHeads: Set<Character> = ["居", "有", "在", "成", "為", "要", "遣"]
    // 終止の形の用言+入力の終わりの よ/ね(未観測の組)の値段。観測済みの組(痛い→よ)を追い越さないよう、2 字以上の
    // 終助詞のクランプ(1200)より控えめにする。行く→ね は未観測の 5530 で、名前の 郁音 に 200 ほど負けていた
    static let multiClauseSingleFinalParticleAfterTerminalFormCost = 3000
    // て形+よかった の かな識別への加点(良かった 定額との差 800 を越える)
    static let multiClauseKanaYokattaAfterTeBonus = 1200
    // 上のクランプのうち、終止形・た形にしか付かない接続助詞(連用形 〜し の後ろでは掛けない。3723)
    static let multiClauseTerminalConjunctiveParticleReadings: Set<String> = ["から", "ので", "けど", "けれど"]
    // 上のクランプを、述語でなくても掛ける かな正書の形式名詞・代名詞・副助詞の読み(ものよね/ことかな/これよね/だけかも。3617)
    static let multiClauseKanaNounReadingsBeforeFinalParticle: Set<String> = [
        "もの", "こと", "やつ", "とき", "ところ", "わけ", "はず", "つもり", "まま",
        "これ", "それ", "あれ", "どれ", "ここ", "そこ", "あそこ", "どこ", "こっち", "そっち", "あっち", "どっち", "こちら", "そちら", "あちら", "どちら",
        "だけ", "まで", "から", "ぐらい", "くらい", "ほど", "ばかり"
    ]
    // 〜っと のオノマトペ判定から外す、先頭の助詞 1 字(で+リゾット 等。3729)
    static let multiClauseOnomatopoeiaExcludedLeadingParticles: Set<Character> = ["で", "に", "を", "が", "は", "も", "と", "の"]
    // 学習語彙が跨ぐと床を外す常用語の unigram 上限(沖縄 5130。3723)
    static let multiClauseLearnedCrossedCommonWordMaxUnigram = 6000
    // 助詞・終助詞クラスタと同じ読み(学習語彙の文中優遇を外す判定。3723)
    static func isParticleLikeReading(_ reading: String) -> Bool {
        multiClauseCaseParticleSurfaces.contains(reading)
            || multiClauseCompoundParticles.contains(reading)
            || multiClauseFinalParticleReadings.contains(reading)
    }
    static let multiClauseTeNounItteAfterTeFormPenalty = 6000
    // 名詞直後の裸のかな「な」。連体の な は形容動詞語幹にしか付かないが、ラティスでは
    // どんな名詞にも な を継げてしまい「しきなそば→式な側」のような分割を作る
    // (識名 は収穫底値 wc10000 で 9500 に床上げされ、式4775+な3727=8502 に負ける)。
    // 形容動詞語幹の判定は既存の prev→な bigram 実績(multiClauseNaAdjectiveBigramThreshold)を
    // 流用する ─ 便利491/有名422/静か425/大切484/変1417 に対し 式3727 と綺麗に分かれる。
    // 述語直後の な(行くな/だな=終助詞)は対象外(ユーザ報告 2608)。
    static let multiClauseNaAfterNonNaAdjectivePenalty = 3000
    // 表外訓の漢字表層はかな正書が実勢。そば の 側/傍 は常用漢字表に訓が無く、しかも
    // 側 の unigram(4280)は主読み がわ(右側/向こう側)の統計に支配されているため、
    // 短span床(wc そば=5755)を通しても かな そば(5965)に勝ってしまい
    // 「そばをたべる→側を食べる」「しきなそば→識名側」を作る。単文節の候補列には残して
    // 明示選択できるようにし、連文節でだけ減点する(ユーザー報告 2608)。
    // ひらがな/かたかな も同型(2859)。文字種の呼び分けは [カタカナ]/[ひらがな] と書くのが
    // 一般の慣用で、écritu のマニュアル自身も カタカナ42/ひらがな14 に対し 片仮名0/平仮名0。
    // curated(misc の カタカナ/ひらがな)は除外条件で素通りするので、漢字表層だけが下がる。
    // せい(所為)も同型(2873、ユーザ報告 日本政府のせい→日本政府の姓)。理由の せい はかなが正書で、
    // LM の の→姓 4190 < の→せい 4761 は Wikipedia の人名記事の偏り。単文節の並びは動かさないので
    // 姓/性 は候補に残る
    // ぶどう も同型(2878、ユーザー指定)。LM は ブドウ 6075 < 葡萄 6625 < ぶどう 6808 で
    // 連文節が ブドウ産地です を先頭にしていた。かなを先頭に、以降は LM 順(ブドウ→葡萄)
    // もっとも もユーザー指定でかな正書(2879)。LM は 最も 4371 ≪ もっとも 5139 で
    // 連文節が 最も を先頭にしていた。単文節の並びは動かさないので 最も/尤も は候補に残る
    // すぐ/すぐに もユーザー指定でかな正書(3425)。単文節は seed で すぐ → 直ぐ、連文節は すぐにいく が 直ぐに行く だった
    static let multiClauseKanaOrthodoxReadings: Set<String> = [
        "そば", "ひらがな", "かたかな", "せい", "ぶどう", "もっとも", "すぐ", "すぐに"
    ]
    // 上の「読み全体」の枠から外す表層(3123)。せい の枠は理由の せい(所為)のためだが、生産的な接尾 製
    // (樹脂製/鉄製/ガラス製)まで巻き添えで 1500 減点+bigram 遮断になり、樹脂→製 の観測 bigram(1194)が
    // 使われず じゅしせい→樹脂せい になっていた(ユーザ報告)。枠を外すと 姓 が 正/聖 に埋もれる(2873 の回帰)ので
    // 表層だけを抜く
    static let multiClauseKanaOrthodoxExemptSurfacesByReading: [String: Set<String>] = [
        "せい": ["製"]
    ]
    // 表層を限定するかな正書(読み → 減点する表層)。かな(仮名)は écritu のマニュアルが かな/かなモード と書く
    // (仮名 は 0 件。マニュアル検査で かな→仮名 が 53 件と最多、ユーザ指定 2892)が、かな 読みには
    // 加奈/佳奈/香奈 の人名や 哉 もあり、読み全体を枠に入れると かなちゃん/かなさん の人名が潰れる。仮名 だけ下げる
    static let multiClauseKanaOrthodoxDemotedSurfacesByReading: [String: Set<String>] = [
        // 仮名 を下げると次は カナ(カタカナ収穫)が出る(かなモード→カナモード)ので両方
        "かな": ["仮名", "カナ"],
        // 旧字優先の同音語も同じ枠(2896): 日蝕/月蝕 を 食 より優先するには seed 順ボーナスだけでは足りず、
        // 金環→日食 272 のような強い bigram に負ける。食 側の bigram を遮断して unigram+バックオフで評価する
        "にっしょく": ["日食"],
        "げっしょく": ["月食"],
        // ナッタ は Sudachi の 名詞,固有名詞,人名,一般(外国人姓 Natta。wc5496)で、なった の辞書
        // エントリはこれ 1 件だけ。単文節は seed で 5 番目へ落としてある(3081)が、連文節は
        // なったな→ナッタな を先頭にしていた。連文節側だけ下げる(ユーザ報告 3205)
        "なった": ["ナッタ"],
        // 僕/後ろ/後 は かなを先頭に(4133、ユーザ指定。小説の検査の『原文はかな、変換は漢字』で ぼく→僕 が 503 件と最多)
        "ぼく": ["僕"], "うしろ": ["後ろ", "後"],
        // 後 だけ下げると 跡 が出る(夕食の跡/跡でいく)ので 跡/痕 も
        "あと": ["後", "跡", "痕"], "あとで": ["後で", "跡で"],
        // 名詞の 出来(出来がいい)が できた/できてる を 出来+た に割っていた(いんすとーるもできた が インストールも出来た。4134、ユーザ報告)
        "でき": ["出来"], "できて": ["出来て"], "できてる": ["出来てる"], "できている": ["出来ている"], "できてた": ["出来てた"], "なんで": ["何で"]
    ]
    static func isKanaOrthodoxDemotedSurface(surface: String, reading: String) -> Bool {
        guard surface != reading else { return false }
        if multiClauseKanaOrthodoxReadings.contains(reading) {
            return !(multiClauseKanaOrthodoxExemptSurfacesByReading[reading]?.contains(surface) ?? false)
        }
        return multiClauseKanaOrthodoxDemotedSurfacesByReading[reading]?.contains(surface) ?? false
    }
    static let multiClauseKanaOrthodoxKanjiPenalty = 1500

    // かなの母音(引き伸ばし判定用)。ねえ=ね(e)+え、なあ=な(a)+あ のような終助詞の
    // 引き伸ばしで、余った母音1字が同母音のまま漢字化(え→画/絵)して
    // いいねえ→いいね画 を作るのを防ぐ。この絵(の=o+え=e)のような異母音の正当な
    // 単漢字は対象外(ユーザー報告 2614)。
    static let multiClauseVowelByKana: [Character: Character] = {
        var map: [Character: Character] = [:]
        for (vowel, row) in [
            ("あ", "あぁかがさざただなはばぱまやゃらわゎ"),
            ("い", "いぃきぎしじちぢにひびぴみり"),
            ("う", "うぅゔくぐすずつづっぬふぶぷむゆゅる"),
            ("え", "えぇけげせぜてでねへべぺめれ"),
            ("お", "おぉこごそぞとどのほぼぽもよょろを")
        ] {
            for kana in row {
                map[kana] = Character(vowel)
            }
        }
        return map
    }()
    static let multiClauseProlongedVowelKanjiPenalty = 6000

    static let multiClauseForbiddenPenaltyCost = 100000
    static let multiClauseForbiddenInitials: Set<Character> = [
        "ん", "ー", "っ", "ぁ", "ぃ", "ぅ", "ぇ", "ぉ",
        "ゃ", "ゅ", "ょ", "ゎ", "ゕ", "ゖ", "ゝ", "ゞ", "・"
    ]
    // 語頭禁止の正当な例外。って/っていう は引用・話題の助詞(アプリって 等、wc実在の正当語)。
    // って を禁止したままだと 名詞+って が組めず、り を吸収して促音始まりを回避した活用合成ノード
    // (りって)が滑り込む(ふくすうあぷりって→複数アプ+りって)。
    // ※単独「ん」(準体助詞)は無条件ではなく「述語末尾直後のみ」条件付き免除に変更(transitionCost参照)。
    // ってば(強調の言い切り)は、手前の読みが 2 字以上のときだけ例外にする(使う所で判定。4243)
    static let multiClauseForbiddenInitialExemptReadings: Set<String> = ["って", "っていう"]
    // ローンワード的な読みの指標(長音・小書き母音)。これらを含む読みはカタカナ表記が
    // 妥当なので、カタカナ素通りを減点しない(例: らんてぃーゆ→ランティーユ は許容)。
    static let multiClauseLoanwordMarkers: Set<Character> = [
        "ー", "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "ゎ", "ゔ"
    ]

    // ラティスのノード(1 つの文節候補)。同じ span でも表層ごとに別ノードを立て、bigram の
    // 文脈(直前の表層)を DP でつなぐ。
    // 借用可能な末尾トークンを返す。活用派生ノードに加え、かな識別ノード(curated の
    // やって/にした や word_costs のかな語)も対象 — かな表層はコーパスのトークン列と
    // 表記が一致するため、末尾トークンの bigram 代用が意味的に成立する。
    static func auxTailForBigramBorrow(of node: MultiClauseNode) -> String? {
        guard node.isInflectionDerived || node.surface == node.reading else {
            return nil
        }
        // 副詞(漢字も残す)のかな識別(ぜひ/とくに)は同じ語の別表記なので、漢字(是非/特に)の bigram を代用する。
        // かな ぜひ には後続語との観測が無く、是非→お(是非お願いします)の実績に負けて、かな先頭の加点(3552)が
        // あっても ぜひお願いします だけ 是非 が先頭に残っていた(ユーザ報告 3633)。直接の観測があればそちらが先
        if !node.isInflectionDerived, let kanji = multiClauseAdverbKanaFirstKanjiByReading[node.reading] {
            return kanji
        }
        // seed がかな先頭で、seed 順をノードコストへ写す opt-in の読み(やめる)のかなも、seed 2 番めの漢字(止める)の出口 bigram を
        // 借りる。入口は seed の救済で 1 点勝つが、出口(文末 1817 対 1781、な 3394 対 1698)で負けて 会社を止める のままだった(3639)
        if !node.isInflectionDerived, node.surface == node.reading,
            let kanji = multiClauseSeedKanaLeadOverrideKanjiByReading[node.reading] {
            return kanji
        }
        guard let tail = inflectionAuxTail(of: node.surface) else {
            return nil
        }
        // で は派生ノード(濁音テ形: 選んで/読んで)限定。かな識別(かねひで/これで 等の名詞+で)に
        // 借用させると名詞側の評価が歪む(2720 の検証で かねひでが安い が 金秀が安い に反転)
        if tail == "で", !node.isInflectionDerived {
            return nil
        }
        // られる/れる も派生ノード限定。かな識別(ふれる/これる 等)に借用させると名詞・かな語の評価が歪む
        if tail == "られる" || tail == "れる", !node.isInflectionDerived {
            return nil
        }
        return tail
    }

    // 副詞(漢字でもよく書くもの、X.8 の 6 つめ)の例外。スイッチがオフ(初期設定)でも かな を先頭に回さず漢字のまま。
    // オンにしたときは仲間のほかの語と同じく漢字を出さない(4144、ユーザ指定: はじめてのむ は 初めて飲む)
    public static let kanaSpellingKanjiLeadExceptions: Set<String> = ["初めて"]

    // 副詞(漢字も残す)の読み→表(KanaSpellingTable)で最初の漢字表記(ぜひ→是非、とくに→特に)。上の bigram 代用に使う
    static let multiClauseAdverbKanaFirstKanjiByReading: [String: String] = {
        var map: [String: String] = [:]
        for entry in KanaSpellingTable.entries[.adverbKanaFirst] ?? [] where map[entry.reading] == nil {
            map[entry.reading] = entry.surface
        }
        return map
    }()

    static func inflectionAuxTail(of surface: String) -> String? {
        for tail in multiClauseInflectionAuxTails where surface.hasSuffix(tail) {
            return tail
        }
        return nil
    }

    // 派生ノードの入口 bigram 借用に使う語幹トークンを切り出すための、コーパス A単位の
    // 助動詞トークン(長い順)。上の multiClauseInflectionAuxTails と違い った/いた/した/んだ は
    // 含めない — それらは「語幹の末尾+た」で、A単位は 治っ+た / 読ん+だ と切れるため、
    // 借用に使う語幹は 治っ/読ん でなければ LM の統計に一致しない。
    // 連用形に付く ます/ました/ません/たい/です/てる/よう は入れない。連用形(下り/通り/帰り/なし)は
    // 名詞と同表層で、名詞用法の bigram(上りと下り の と→下り、問題はなし の は→なし)が動詞
    // 下ります/なして に流れ込む(ときどきとおります→ときどきと下ります、今日話して→今日はなして
    // に倒れた)。切り出した語幹の形も stemHeadForBigramBorrow で 音便形/未然形 に限定する
    static let multiClauseInflectionStemAuxTokens: [String] = [
        "なかった", "ないで", "ない", "て", "た", "で", "だ"
    ]
    // 音便形の末尾(五段: 治っ/読ん/書い)。た/て系の前でこの形になる語幹は名詞と衝突しない。
    // 一段・サ行の連用形(起き/食べ/話し/なし)は名詞化と同表層なので対象外
    static let multiClauseEuphonicStemTails: Set<Character> = ["っ", "ん", "い"]
    // 未然形の末尾(五段 あ段: 治ら/書か/読ま/買わ)。ない系の前でこの形になる語幹は名詞と衝突しない
    static let multiClauseIrrealisStemTails: Set<Character> = [
        "あ", "か", "が", "さ", "ざ", "た", "だ", "な", "ば", "ま", "ら", "わ"
    ]

    // 派生ノードの入口側 bigram 借用(2026-09-02)。auxTailForBigramBorrow の鏡像。
    //
    // 合成ノード「治った」は表層が LM に無く、入口 bigram(が→治った)を引けない。同じ読みの
    // 同族(直った)も同様なので、両者は文脈に関係なく一律の派生 OOV コストで並び、辞書順や seed 順
    // だけで決まっていた(なおった: 病気が でも 故障が でも同じ側が勝つ)。
    // コーパスは A単位で 治っ+た と切るので、語幹トークン 治っ には入口 bigram(が→治っ 5373)が
    // 在る。これを借用して派生ノードにも文脈を効かせる。使うのは「観測の有無」だけで、値は
    // 派生 OOV 上限から backoff 分を引くに留める(呼び出し側 — 生の値を通した版の退行はそちらのコメント)。
    static func stemHeadForBigramBorrow(of surface: String) -> String? {
        for token in multiClauseInflectionStemAuxTokens where surface.hasSuffix(token) {
            let stem = String(surface.dropLast(token.count))
            // 語幹が空、または助動詞だけの表層(ない 単体)は借用しない
            guard let tail = stem.last else {
                return nil
            }
            let allowedTails = token.hasPrefix("な") ? multiClauseIrrealisStemTails : multiClauseEuphonicStemTails
            guard allowedTails.contains(tail) else {
                return nil
            }
            return stem
        }
        return nil
    }

}

// MARK: - 記号表(表層・読みの整数 ID 化。3052)
// 非 ASCII の String は == も hash も正規化つきで高く(遷移内の合計で実行時間の約 2 割)、遷移ごとに文字列を
// 連結・比較・照合していた。規則が参照する全文字列(リテラル・集合の要素・辞書のキー・区切り・助動詞末尾)を
// 起動時に 1 回だけ ID 化し、ノードの表層/読みも変換ごとに 1 回だけ ID にして、遷移内は整数だけで回す。
// このブロックは scratchpad/gen_symbols.pl が MultiClause.swift の遷移内を走査して生成した(手で編集してよい)
extension KanaKanjiConverter {
    enum MultiClauseSymbols {
        // 登録簿(添字が ID)。順序は決定的(リテラル → 集合 → 辞書キー → 対キーの部品 → 助動詞末尾)
        static let registry: [String] = {
            var seen = Set<String>()
            var list: [String] = []
            func add(_ s: String) { if seen.insert(s).inserted { list.append(s) } }
            add("")
            add(KanaKanjiConverter.multiClauseBOSMarker)
            add(KanaKanjiConverter.multiClauseEOSMarker)
            // て形直後の補助動詞 くる の漢字の減点(3798)、述語の直後・文頭の 自体(3798)
            for s in KanaKanjiConverter.multiClauseTeKuruAuxiliaryReadings { add(s) }
            for s in ["北", "じたい", "自体"] { add(s) }
            // 地名・言語名+なまり(3799)
            add("なまり")
            // 文語の形容動詞の連体形 たる(multiClauseTaruReadingID。4213)
            add("たる")
            // 付属の語と同じ読みの名詞(multiClauseFunctionWordRivalCost。4215)
            for s in ["じ", "時", "地", "とこ", "床", "じゅう"] { add(s) }
            add("方が")
            add("など")
            add("中")
            // 名詞+欄/製/性 の接尾(3123、性 は 3570)
            for s in ["らん", "せい", "欄", "製", "性"] { add(s) }
            // 方角の直後の ら(3705)、形容詞の直後の 方(かた。3711)
            for s in ["ら", "かた", "方"] { add(s) }
            // 文頭の 事+助詞(3713)
            add("事")
            // 形容詞・連体詞+目(3791)
            add("目")
            // 述語の連体形+確率(3969)
            add("確率")
            add("おき")
            add("かな")
            add("ぜ")
            add("夏")
            add("入り")
            add("カラー")
            add("からー")
            add("って")
            add("八日")
            // 文の頭の いつ+つ で始まる動詞(4269)、時の名詞+動詞(4269)
            add("いつ")
            for s in KanaKanjiConverter.multiClauseTimeNounSurfacesBeforeVerb.sorted() { add(s) }
            // 店の話だと分かる前の語(4270)、の の断片で の の後ろに続く助詞(4270)
            for s in KanaKanjiConverter.multiClauseShopContextPlaceNouns.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseShopContextDeterminers.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseParticleLedFragmentSecondParticles.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseNanCopulaReadings.sorted() { add(s) }
            // 形容動詞の語幹の直後のコピュラ、連体詞(4271)
            for s in KanaKanjiConverter.multiClauseCopulaAfterNaAdjectiveStemReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseAdnominalWithoutParticleSurfaces.sorted() { add(s) }
            // 名詞+並み の接尾(3725)
            for s in ["なみ", "並み", "並"] { add(s) }
            // その分+形容動詞・形容詞(3726)
            for s in ["分", "ぶん"] { add(s) }
            // だろう/でしょう の途中で区切らない、サ変名詞+の+旅(3710)
            for s in ["だろ", "でしょ", "旅", "たび"] { add(s) }
            // 比況の みたい(3715)
            for s in KanaKanjiConverter.multiClauseMitaiAuxiliaryReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseMitaiPrecedingParticleSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseExistentialAttaReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSentenceInitialKotoParticleSurfaces.sorted() { add(s) }
            // 名詞+行き の接尾、コピュラ・クラスタの頭 です(3214)
            for s in ["いき", "行き", "です"] { add(s) }
            // 1 字漢字+家(か)の分割を抑える(3203)
            for s in ["家"] { add(s) }
            // 数詞+助数詞の複合(1問)の直後に 字 は立たない(3692)
            for s in ["字"] { add(s) }
            // 接尾の 語(ご)は言語名にしか付かない(3322)
            for s in ["語"] { add(s) }
            // 隙(すき)は名詞の直後に立たない(3329)
            for s in ["隙", "すき"] { add(s) }
            // 辞書形述語+気(3532)
            for s in ["気", "き"] { add(s) }
            // 漢字 2 字以上の名詞の直後の 木(き)(4235)
            add("木")
            // サ変名詞+きのう(昨日/機能)、形容詞+方(ほう)(4102)
            for s in ["昨日", "きのう", "ほう"] { add(s) }
            // 思い(おもい)+カタカナ語(4105)
            for s in ["おもい"] { add(s) }
            // 動詞の終止形と同じ読みの名詞(4237)
            for s in KanaKanjiConverter.multiClauseNounHomophonesOfDictionaryFormVerbs.keys.sorted() { add(s) }
            for s in ["ある", "いう", "いち", "いって", "う", "お", "おそい", "か", "かち", "かん", "かんじ", "が", "きた", "くらい", "ぐらい", "こと", "ご", "ごと", "さ", "さん", "し", "した", "して", "します", "じん", "すぎ", "する", "そい", "そう", "た", "たい", "ため", "だ", "っけ", "であっても", "でも", "と", "な", "ない", "ないで", "なん", "に", "にも", "の", "のか", "は", "ひと", "ほうが", "ほうがいい", "ほしい", "まだ", "まち", "も", "もう", "や", "よう", "を", "ん", "ー", "一", "一手", "人", "位置", "価値", "化", "屋", "待ち", "感", "来た", "漢字", "産", "用", "様", "行って"] { add(s) }
            for s in KanaKanjiConverter.multiClauseAdverbKanjiAfterNounSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePredicateFollowingFunctionReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseAuVerbReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseAuxiliaryAdjectiveKanaReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseBOSParticleBeforePredicateExemptParticles.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseBOSPenalizedParticles.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseBOSPenalizedFinalParticles.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseQuotativeToSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseBekiReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseBindingParticleSwallowedAfterCaseParticles.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseCaseParticleEndingPhrases.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseCaseParticleSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseClauseInitialKanaExistentialPasts.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseCollocationBridgeParticles.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseColloquialExplanatoryTailReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePluralSuffixKanaReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSentenceFinalYoReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseColorTintStemSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseCompoundParticles.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseDemonstrativeSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseDirectionalPrefixSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseDurationCounterBareSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseEventNounsForPrecursor.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseExistentialAttaReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseExplanatoryFinalSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseFinalKanaParticlesBeforeContentWord.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseFinalParticleAfterConditionalToReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseFinalParticleReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseTeFormConjunctiveReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseIruAuxiliaryReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKanaVerbStemDemotedReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseBOSAdverbialParticleReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKanaIkuAfterDestinationParticleReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseForbiddenInitialExemptReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseFormalNounKanaReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseFunctionalSingleKanaSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseHonorificSuffixReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseInflectionDiscountConjunctiveParticles.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseInstrumentNounSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKanaAdverbReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseOnomatopoeicTtoAdverbReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKanaIdentityFloorExemptReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKanaPredicateIdentities.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKanaSuruNegativeIdentities.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseNominalizerNFinalParticles.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseNominalizerSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKanaAuxiliaryPredicateSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseNounCopulaClusterReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseParticleFollowerSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseParticleIiSwallowingReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseParticleReadingsForClauseHeadGuard.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseParticleReadingsForKanjiGuard.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseParticleSwallowedVerbHeadParticles.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePersonNameHonorificReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePersonSuffixSinoReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePpoiFamilySurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePredicateAdjacentContinuativeNounReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePrenominalAdjectivalSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseQuotativeAdverbReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseRangeSuffixSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseContinuativeAuxKanaSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSeedFirstLMOverrideReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSeedKanaLeadReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSentenceFinalAllKanjiPenaltyReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSentenceFinalKanaParticles.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseConjunctiveParticlesBeforeFinalNa.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSentenceInitialKanaConjunctions.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSouCopulaFollowerReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSubstantiveNounReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKanaNounReadingsBeforeFinalParticle.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKudasaiReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePlaceNameTerritoryReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePpanashiReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSeedKanaLeadStrictReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKatakanaSuffixPreferredSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKatakanaSuffixDemotedSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePlaceNameSuffixPreferredSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseAdnominalBeforeMeSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePlaceNameSuffixDemotedSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseErroneousAttributiveSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKaraKanjiSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKoiFollowedByNounSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKoiReadings.sorted() { add(s) }
            add("から")
            // 名詞の直後の 人名 じんの の減点(3932)
            add("じんの")
            for s in KanaKanjiConverter.multiClauseEthnonymSurfaces.sorted() { add(s) }
            // 指示語(その/この/あの/どの)の直後の 間(ま)・助詞の減点(3739)
            for s in ["その", "この", "あの", "どの"] { add(s) }
            // 意向形 しよう の直後の する の活用の減点(3739)
            for s in ["しよう", "にしよう"] { add(s) }
            // 二(ふた)+助詞 の減点(3740)
            add("二")
            // 超(ちょう)+述語/形容動詞の語幹 の加点(4263)
            add("超")
            for s in KanaKanjiConverter.multiClauseSugiSuffixSurfaces.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseTeOruAuxiliaryReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKanaPassiveHeadReadings.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseTsukiSuffixSymbols.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseWariSymbols.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseBigramBorrowDeniedReadingsBySurface.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseBigramPrefixPairBonusesByPrev.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseConstellationStandardSurfacesByReading.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseConversationalTemporalNounUnigramCaps.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseDirectionalPrefixReadings.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseEventNounAfterSuruNounBonuses.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseKuruFormSurfaces.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseLMSplitCompoundUnigramSubstitutes.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSupplementalWordCostCaps.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseOutgoingBigramBorrowDeniedReadingsBySurface.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClausePrenominalVerbNounPreferences.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseRareReadingFloorExemptSurfacesByReading.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseRareReadingFloorForcedSurfacesByReading.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSeedOrderNounBonusesByReading.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseSeedSupplyCostFloors.keys.sorted() { add(s) }
            for s in KanaKanjiConverter.multiClauseUnmodifiableRareReadingSurfacesByReading.keys.sorted() { add(s) }
            for key in KanaKanjiConverter.multiClauseBigramPairDenied.sorted() { for part in key.split(separator: "\t") { add(String(part)) } }
            for (prev, bonuses) in ConversionRuleTables.nextWordBonuses.rows.sorted(by: { $0.key < $1.key }) {
                add(prev)
                for bonus in bonuses { add(bonus.surface) }
            }
            for s in KanaKanjiConverter.multiClauseInflectionAuxTails { add(s) }
            return list
        }()
        static let index: [String: Int32] = {
            var map: [String: Int32] = [:]
            map.reserveCapacity(registry.count)
            for (offset, s) in registry.enumerated() { map[s] = Int32(offset) }
            return map
        }()
        static let count = Int32(registry.count)
        static func id(_ s: String) -> Int32 {
            guard let id = index[s] else { preconditionFailure("記号表に無い文字列: \(s)") }
            return id
        }
        @inline(__always) static func pairKey(_ a: Int32, _ b: Int32) -> UInt64 {
            (UInt64(UInt32(bitPattern: a)) << 32) | UInt64(UInt32(bitPattern: b))
        }
        static func byID<V>(_ dict: [String: V]) -> [Int32: V] {
            var out: [Int32: V] = [:]
            out.reserveCapacity(dict.count)
            for (key, value) in dict { out[id(key)] = value }
            return out
        }
        static func pairSet(_ keys: Set<String>) -> Set<UInt64> {
            Set(keys.map { key in
                let parts = key.split(separator: "\t", maxSplits: 1).map(String.init)
                return pairKey(id(parts[0]), id(parts[1]))
            })
        }
        static func pairWeights(_ table: WeightedRuleTable) -> [UInt64: Int] {
            var out: [UInt64: Int] = [:]
            for (prev, weights) in table.rows {
                for (surface, weight) in weights {
                    out[pairKey(id(prev), id(surface))] = weight
                }
            }
            return out
        }
    }

    // 登録簿 ID のビット表。登録簿外の ID(変換内の一時 ID)は常に非該当
    struct MultiClauseIDSet {
        private let bits: [Bool]
        init(_ strings: Set<String>) {
            var bits = [Bool](repeating: false, count: Int(MultiClauseSymbols.count))
            for s in strings { bits[Int(MultiClauseSymbols.id(s))] = true }
            self.bits = bits
        }
        @inline(__always) func contains(_ id: Int32) -> Bool {
            id >= 0 && Int(id) < bits.count && bits[Int(id)]
        }
        @inline(__always) func contains(_ id: Int32?) -> Bool {
            guard let id else { return false }
            return contains(id)
        }
    }

    // 規則のリテラルの ID 定数(識別子はかな・漢字そのまま)
    enum SID {
        static let empty = MultiClauseSymbols.id("")
        static let BOS = MultiClauseSymbols.id(multiClauseBOSMarker)
        static let EOS = MultiClauseSymbols.id(multiClauseEOSMarker)
        static let ある = MultiClauseSymbols.id("ある")
        static let どの = MultiClauseSymbols.id("どの")
        static let その = MultiClauseSymbols.id("その")
        static let この = MultiClauseSymbols.id("この")
        static let あの = MultiClauseSymbols.id("あの")
        static let しよう = MultiClauseSymbols.id("しよう")
        static let にしよう = MultiClauseSymbols.id("にしよう")
        static let 二 = MultiClauseSymbols.id("二")
        static let なみ = MultiClauseSymbols.id("なみ")
        static let 並み = MultiClauseSymbols.id("並み")
        static let 並 = MultiClauseSymbols.id("並")
        static let 分 = MultiClauseSymbols.id("分")
        static let ぶん = MultiClauseSymbols.id("ぶん")
        static let いう = MultiClauseSymbols.id("いう")
        static let いち = MultiClauseSymbols.id("いち")
        static let き = MultiClauseSymbols.id("き")
        static let 気 = MultiClauseSymbols.id("気")
        static let 木 = MultiClauseSymbols.id("木")
        static let いって = MultiClauseSymbols.id("いって")
        static let う = MultiClauseSymbols.id("う")
        static let お = MultiClauseSymbols.id("お")
        static let おそい = MultiClauseSymbols.id("おそい")
        static let か = MultiClauseSymbols.id("か")
        static let かち = MultiClauseSymbols.id("かち")
        static let かん = MultiClauseSymbols.id("かん")
        static let かんじ = MultiClauseSymbols.id("かんじ")
        static let が = MultiClauseSymbols.id("が")
        static let きた = MultiClauseSymbols.id("きた")
        static let くらい = MultiClauseSymbols.id("くらい")
        static let ぐらい = MultiClauseSymbols.id("ぐらい")
        static let こと = MultiClauseSymbols.id("こと")
        static let ご = MultiClauseSymbols.id("ご")
        static let ごと = MultiClauseSymbols.id("ごと")
        static let さ = MultiClauseSymbols.id("さ")
        static let しか = MultiClauseSymbols.id("しか")
        static let さん = MultiClauseSymbols.id("さん")
        static let し = MultiClauseSymbols.id("し")
        static let した = MultiClauseSymbols.id("した")
        static let して = MultiClauseSymbols.id("して")
        static let します = MultiClauseSymbols.id("します")
        static let じん = MultiClauseSymbols.id("じん")
        static let じんの = MultiClauseSymbols.id("じんの")
        static let すぎ = MultiClauseSymbols.id("すぎ")
        static let する = MultiClauseSymbols.id("する")
        static let そい = MultiClauseSymbols.id("そい")
        static let そう = MultiClauseSymbols.id("そう")
        static let た = MultiClauseSymbols.id("た")
        static let だし = MultiClauseSymbols.id("だし")
        static let 付き = MultiClauseSymbols.id("付き")
        static let 割 = MultiClauseSymbols.id("割")
        static let わり = MultiClauseSymbols.id("わり")
        static let つき = MultiClauseSymbols.id("つき")
        static let たい = MultiClauseSymbols.id("たい")
        static let ため = MultiClauseSymbols.id("ため")
        static let 性 = MultiClauseSymbols.id("性")
        static let だ = MultiClauseSymbols.id("だ")
        static let だろ = MultiClauseSymbols.id("だろ")
        static let でしょ = MultiClauseSymbols.id("でしょ")
        static let 旅 = MultiClauseSymbols.id("旅")
        static let たび = MultiClauseSymbols.id("たび")
        static let っけ = MultiClauseSymbols.id("っけ")
        static let であっても = MultiClauseSymbols.id("であっても")
        static let でも = MultiClauseSymbols.id("でも")
        static let と = MultiClauseSymbols.id("と")
        static let で = MultiClauseSymbols.id("で")
        static let 超 = MultiClauseSymbols.id("超")
        static let な = MultiClauseSymbols.id("な")
        static let ない = MultiClauseSymbols.id("ない")
        static let ないで = MultiClauseSymbols.id("ないで")
        static let なん = MultiClauseSymbols.id("なん")
        static let に = MultiClauseSymbols.id("に")
        static let にも = MultiClauseSymbols.id("にも")
        static let の = MultiClauseSymbols.id("の")
        static let のか = MultiClauseSymbols.id("のか")
        static let は = MultiClauseSymbols.id("は")
        static let へ = MultiClauseSymbols.id("へ")
        static let ひと = MultiClauseSymbols.id("ひと")
        static let ほうが = MultiClauseSymbols.id("ほうが")
        static let ほうがいい = MultiClauseSymbols.id("ほうがいい")
        static let ほしい = MultiClauseSymbols.id("ほしい")
        static let まだ = MultiClauseSymbols.id("まだ")
        static let まち = MultiClauseSymbols.id("まち")
        static let ら = MultiClauseSymbols.id("ら")
        static let かた = MultiClauseSymbols.id("かた")
        static let 事 = MultiClauseSymbols.id("事")
        static let 昨日 = MultiClauseSymbols.id("昨日")
        static let きのう = MultiClauseSymbols.id("きのう")
        static let 方 = MultiClauseSymbols.id("方")
        static let ほう = MultiClauseSymbols.id("ほう")
        static let おもい = MultiClauseSymbols.id("おもい")
        static let 確率 = MultiClauseSymbols.id("確率")
        static let らん = MultiClauseSymbols.id("らん")
        static let せい = MultiClauseSymbols.id("せい")
        static let 欄 = MultiClauseSymbols.id("欄")
        static let 製 = MultiClauseSymbols.id("製")
        static let いき = MultiClauseSymbols.id("いき")
        static let 行き = MultiClauseSymbols.id("行き")
        static let です = MultiClauseSymbols.id("です")
        static let も = MultiClauseSymbols.id("も")
        static let もう = MultiClauseSymbols.id("もう")
        static let や = MultiClauseSymbols.id("や")
        static let 目 = MultiClauseSymbols.id("目")
        static let おき = MultiClauseSymbols.id("おき")
        static let かな = MultiClauseSymbols.id("かな")
        static let ぜ = MultiClauseSymbols.id("ぜ")
        static let 夏 = MultiClauseSymbols.id("夏")
        static let 入り = MultiClauseSymbols.id("入り")
        static let カラー = MultiClauseSymbols.id("カラー")
        static let からー = MultiClauseSymbols.id("からー")
        static let って = MultiClauseSymbols.id("って")
        static let 八日 = MultiClauseSymbols.id("八日")
        static let いつ = MultiClauseSymbols.id("いつ")
        static let よう = MultiClauseSymbols.id("よう")
        static let よ = MultiClauseSymbols.id("よ")
        static let ね = MultiClauseSymbols.id("ね")
        static let を = MultiClauseSymbols.id("を")
        static let ん = MultiClauseSymbols.id("ん")
        static let ー = MultiClauseSymbols.id("ー")
        static let 一 = MultiClauseSymbols.id("一")
        static let 一手 = MultiClauseSymbols.id("一手")
        static let 人 = MultiClauseSymbols.id("人")
        static let 位置 = MultiClauseSymbols.id("位置")
        static let 価値 = MultiClauseSymbols.id("価値")
        static let 化 = MultiClauseSymbols.id("化")
        static let 家 = MultiClauseSymbols.id("家")
        static let 字 = MultiClauseSymbols.id("字")
        static let 語 = MultiClauseSymbols.id("語")
        static let 隙 = MultiClauseSymbols.id("隙")
        static let すき = MultiClauseSymbols.id("すき")
        static let 屋 = MultiClauseSymbols.id("屋")
        static let 待ち = MultiClauseSymbols.id("待ち")
        static let 感 = MultiClauseSymbols.id("感")
        static let 来た = MultiClauseSymbols.id("来た")
        static let 北 = MultiClauseSymbols.id("北")
        static let なまり = MultiClauseSymbols.id("なまり")
        static let 方が = MultiClauseSymbols.id("方が")
        static let など = MultiClauseSymbols.id("など")
        static let 中 = MultiClauseSymbols.id("中")
        static let じたい = MultiClauseSymbols.id("じたい")
        static let 自体 = MultiClauseSymbols.id("自体")
        static let 漢字 = MultiClauseSymbols.id("漢字")
        static let 産 = MultiClauseSymbols.id("産")
        static let 様 = MultiClauseSymbols.id("様")
        static let 用 = MultiClauseSymbols.id("用")
        static let じ = MultiClauseSymbols.id("じ")
        static let 時 = MultiClauseSymbols.id("時")
        static let 地 = MultiClauseSymbols.id("地")
        static let とこ = MultiClauseSymbols.id("とこ")
        static let 床 = MultiClauseSymbols.id("床")
        static let じゅう = MultiClauseSymbols.id("じゅう")
        static let 行って = MultiClauseSymbols.id("行って")
    }

    static let multiClauseAdverbKanjiAfterNounSurfacesID = MultiClauseIDSet(multiClauseAdverbKanjiAfterNounSurfaces)
    static let multiClauseAuVerbReadingsID = MultiClauseIDSet(multiClauseAuVerbReadings)
    static let multiClauseAuxiliaryAdjectiveKanaReadingsID = MultiClauseIDSet(multiClauseAuxiliaryAdjectiveKanaReadings)
    static let multiClauseBOSParticleBeforePredicateExemptParticlesID = MultiClauseIDSet(multiClauseBOSParticleBeforePredicateExemptParticles)
    static let multiClauseBOSPenalizedParticlesID = MultiClauseIDSet(multiClauseBOSPenalizedParticles)
    static let multiClauseBOSPenalizedFinalParticlesID = MultiClauseIDSet(multiClauseBOSPenalizedFinalParticles)
    static let multiClauseQuotativeToSurfacesID = MultiClauseIDSet(multiClauseQuotativeToSurfaces)
    static let multiClauseBekiReadingsID = MultiClauseIDSet(multiClauseBekiReadings)
    static let multiClauseTimeNounSurfacesBeforeVerbID = MultiClauseIDSet(multiClauseTimeNounSurfacesBeforeVerb)
    static let multiClauseShopContextPlaceNounsID = MultiClauseIDSet(multiClauseShopContextPlaceNouns)
    static let multiClauseShopContextDeterminersID = MultiClauseIDSet(multiClauseShopContextDeterminers)
    static let multiClauseParticleLedFragmentSecondParticlesID = MultiClauseIDSet(multiClauseParticleLedFragmentSecondParticles)
    static let multiClauseNanCopulaReadingsID = MultiClauseIDSet(multiClauseNanCopulaReadings)
    static let multiClauseCopulaAfterNaAdjectiveStemReadingsID = MultiClauseIDSet(multiClauseCopulaAfterNaAdjectiveStemReadings)
    static let multiClauseAdnominalWithoutParticleSurfacesID = MultiClauseIDSet(multiClauseAdnominalWithoutParticleSurfaces)
    static let multiClauseBindingParticleSwallowedAfterCaseParticlesID = MultiClauseIDSet(multiClauseBindingParticleSwallowedAfterCaseParticles)
    static let multiClauseCaseParticleEndingPhrasesID = MultiClauseIDSet(multiClauseCaseParticleEndingPhrases)
    static let multiClauseCaseParticleSurfacesID = MultiClauseIDSet(multiClauseCaseParticleSurfaces)
    static let multiClauseEOSNotSentenceFinalSuffixSurfacesID = MultiClauseIDSet(multiClauseEOSNotSentenceFinalSuffixSurfaces)
    static let multiClauseClauseInitialKanaExistentialPastsID = MultiClauseIDSet(multiClauseClauseInitialKanaExistentialPasts)
    static let multiClauseCollocationBridgeParticlesID = MultiClauseIDSet(multiClauseCollocationBridgeParticles)
    static let multiClauseNounHomophoneDictionaryFormVerbReadingsID = MultiClauseIDSet(Set(multiClauseNounHomophonesOfDictionaryFormVerbs.keys))
    static let multiClauseColloquialExplanatoryTailReadingsID = MultiClauseIDSet(multiClauseColloquialExplanatoryTailReadings)
    static let multiClausePluralSuffixKanaReadingsID = MultiClauseIDSet(multiClausePluralSuffixKanaReadings)
    static let multiClauseSentenceFinalYoReadingsID = MultiClauseIDSet(multiClauseSentenceFinalYoReadings)
    static let multiClauseColorTintStemSurfacesID = MultiClauseIDSet(multiClauseColorTintStemSurfaces)
    static let multiClauseCompoundParticlesID = MultiClauseIDSet(multiClauseCompoundParticles)
    static let multiClauseDemonstrativeSurfacesID = MultiClauseIDSet(multiClauseDemonstrativeSurfaces)
    static let multiClauseDirectionalPrefixSurfacesID = MultiClauseIDSet(multiClauseDirectionalPrefixSurfaces)
    static let multiClauseDurationCounterBareSurfacesID = MultiClauseIDSet(multiClauseDurationCounterBareSurfaces)
    static let multiClauseEventNounsForPrecursorID = MultiClauseIDSet(multiClauseEventNounsForPrecursor)
    static let multiClauseExistentialAttaReadingsID = MultiClauseIDSet(multiClauseExistentialAttaReadings)
    static let multiClauseExplanatoryFinalSurfacesID = MultiClauseIDSet(multiClauseExplanatoryFinalSurfaces)
    static let multiClauseFinalKanaParticlesBeforeContentWordID = MultiClauseIDSet(multiClauseFinalKanaParticlesBeforeContentWord)
    static let multiClauseFinalParticleAfterConditionalToReadingsID = MultiClauseIDSet(multiClauseFinalParticleAfterConditionalToReadings)
    static let multiClauseFinalParticleReadingsID = MultiClauseIDSet(multiClauseFinalParticleReadings)
    static let multiClauseTeKuruAuxiliaryReadingsID = MultiClauseIDSet(multiClauseTeKuruAuxiliaryReadings)
    static let multiClauseTeFormConjunctiveReadingsID = MultiClauseIDSet(multiClauseTeFormConjunctiveReadings)
    static let multiClauseIruAuxiliaryReadingsID = MultiClauseIDSet(multiClauseIruAuxiliaryReadings)
    static let multiClauseKanaVerbStemDemotedReadingsID = MultiClauseIDSet(multiClauseKanaVerbStemDemotedReadings)
    static let multiClauseBOSAdverbialParticleReadingsID = MultiClauseIDSet(multiClauseBOSAdverbialParticleReadings)
    static let multiClauseKanaIkuAfterDestinationParticleReadingsID = MultiClauseIDSet(multiClauseKanaIkuAfterDestinationParticleReadings)
    static let multiClauseForbiddenInitialExemptReadingsID = MultiClauseIDSet(multiClauseForbiddenInitialExemptReadings)
    static let multiClauseFormalNounKanaReadingsID = MultiClauseIDSet(multiClauseFormalNounKanaReadings)
    static let multiClauseFunctionalSingleKanaSurfacesID = MultiClauseIDSet(multiClauseFunctionalSingleKanaSurfaces)
    static let multiClauseHonorificSuffixReadingsID = MultiClauseIDSet(multiClauseHonorificSuffixReadings)
    static let multiClauseInflectionDiscountConjunctiveParticlesID = MultiClauseIDSet(multiClauseInflectionDiscountConjunctiveParticles)
    static let multiClauseInstrumentNounSurfacesID = MultiClauseIDSet(multiClauseInstrumentNounSurfaces)
    static let multiClauseKanaAdverbReadingsID = MultiClauseIDSet(multiClauseKanaAdverbReadings)
    static let multiClauseOnomatopoeicTtoAdverbReadingsID = MultiClauseIDSet(multiClauseOnomatopoeicTtoAdverbReadings)
    static let multiClauseKanaIdentityFloorExemptReadingsID = MultiClauseIDSet(multiClauseKanaIdentityFloorExemptReadings)
    static let multiClauseKanaPredicateIdentitiesID = MultiClauseIDSet(multiClauseKanaPredicateIdentities)
    static let multiClauseKanaSuruNegativeIdentitiesID = MultiClauseIDSet(multiClauseKanaSuruNegativeIdentities)
    static let multiClauseNominalizerNFinalParticlesID = MultiClauseIDSet(multiClauseNominalizerNFinalParticles)
    static let multiClauseNominalizerSurfacesID = MultiClauseIDSet(multiClauseNominalizerSurfaces)
    static let multiClauseKanaAuxiliaryPredicateSurfacesID = MultiClauseIDSet(multiClauseKanaAuxiliaryPredicateSurfaces)
    static let multiClauseNounCopulaClusterReadingsID = MultiClauseIDSet(multiClauseNounCopulaClusterReadings)
    static let multiClauseParticleFollowerSurfacesID = MultiClauseIDSet(multiClauseParticleFollowerSurfaces)
    static let multiClauseParticleIiSwallowingReadingsID = MultiClauseIDSet(multiClauseParticleIiSwallowingReadings)
    static let multiClauseParticleReadingsForClauseHeadGuardID = MultiClauseIDSet(multiClauseParticleReadingsForClauseHeadGuard)
    static let multiClauseParticleReadingsForKanjiGuardID = MultiClauseIDSet(multiClauseParticleReadingsForKanjiGuard)
    static let multiClauseParticleSwallowedVerbHeadParticlesID = MultiClauseIDSet(multiClauseParticleSwallowedVerbHeadParticles)
    static let multiClausePersonNameHonorificReadingsID = MultiClauseIDSet(multiClausePersonNameHonorificReadings)
    static let multiClausePersonSuffixSinoReadingsID = MultiClauseIDSet(multiClausePersonSuffixSinoReadings)
    static let multiClausePpoiFamilySurfacesID = MultiClauseIDSet(multiClausePpoiFamilySurfaces)
    static let multiClausePredicateAdjacentContinuativeNounReadingsID = MultiClauseIDSet(multiClausePredicateAdjacentContinuativeNounReadings)
    static let multiClausePrenominalAdjectivalSurfacesID = MultiClauseIDSet(multiClausePrenominalAdjectivalSurfaces)
    static let multiClauseQuotativeAdverbReadingsID = MultiClauseIDSet(multiClauseQuotativeAdverbReadings)
    static let multiClauseRangeSuffixSurfacesID = MultiClauseIDSet(multiClauseRangeSuffixSurfaces)
    static let multiClauseContinuativeAuxKanaSurfacesID = MultiClauseIDSet(multiClauseContinuativeAuxKanaSurfaces)
    static let multiClauseSeedFirstLMOverrideReadingsID = MultiClauseIDSet(multiClauseSeedFirstLMOverrideReadings)
    static let multiClauseSeedKanaLeadReadingsID = MultiClauseIDSet(multiClauseSeedKanaLeadReadings)
    // seed 順をノードコストへ写す opt-in のうち、seed がかな先頭の読み → seed 2 番めの漢字(やめる → 止める)。かなの出口 bigram の借用先(3639)
    static let multiClauseSeedKanaLeadOverrideKanjiByReading: [String: String] = {
        var map: [String: String] = [:]
        for reading in multiClauseSeedFirstLMOverrideReadings {
            if let list = KanaKanjiSeedDictionary.seed[reading], list.first == reading, list.count >= 2 {
                map[reading] = list[1]
            }
        }
        return map
    }()
    static let multiClauseSentenceFinalAllKanjiPenaltyReadingsID = MultiClauseIDSet(multiClauseSentenceFinalAllKanjiPenaltyReadings)
    static let multiClauseSentenceFinalKanaParticlesID = MultiClauseIDSet(multiClauseSentenceFinalKanaParticles)
    static let multiClauseSentenceInitialKotoParticleSurfacesID = MultiClauseIDSet(multiClauseSentenceInitialKotoParticleSurfaces)
    static let multiClauseMitaiAuxiliaryReadingsID = MultiClauseIDSet(multiClauseMitaiAuxiliaryReadings)
    static let multiClauseMitaiPrecedingParticleSurfacesID = MultiClauseIDSet(multiClauseMitaiPrecedingParticleSurfaces)
    static let multiClauseConjunctiveParticlesBeforeFinalNaID = MultiClauseIDSet(multiClauseConjunctiveParticlesBeforeFinalNa)
    static let multiClauseSentenceInitialKanaConjunctionsID = MultiClauseIDSet(multiClauseSentenceInitialKanaConjunctions)
    static let multiClauseSouCopulaFollowerReadingsID = MultiClauseIDSet(multiClauseSouCopulaFollowerReadings)
    static let multiClauseSubstantiveNounReadingsID = MultiClauseIDSet(multiClauseSubstantiveNounReadings)
    static let multiClauseKanaNounReadingsBeforeFinalParticleID = MultiClauseIDSet(multiClauseKanaNounReadingsBeforeFinalParticle)
    static let multiClauseSugiSuffixSurfacesID = MultiClauseIDSet(multiClauseSugiSuffixSurfaces)
    static let multiClauseTeOruAuxiliaryReadingsID = MultiClauseIDSet(multiClauseTeOruAuxiliaryReadings)

    static let multiClauseBigramBorrowDeniedReadingsBySurfaceByID = MultiClauseSymbols.byID(multiClauseBigramBorrowDeniedReadingsBySurface)
    static let multiClauseBigramPrefixPairBonusesByPrevByID = MultiClauseSymbols.byID(multiClauseBigramPrefixPairBonusesByPrev)
    static let multiClauseConstellationStandardSurfacesByReadingByID = MultiClauseSymbols.byID(multiClauseConstellationStandardSurfacesByReading)
    static let multiClauseConversationalTemporalNounUnigramCapsByID = MultiClauseSymbols.byID(multiClauseConversationalTemporalNounUnigramCaps)
    static let multiClauseDirectionalPrefixReadingsByID = MultiClauseSymbols.byID(multiClauseDirectionalPrefixReadings)
    static let multiClauseEventNounAfterSuruNounBonusesByID = MultiClauseSymbols.byID(multiClauseEventNounAfterSuruNounBonuses)
    static let multiClauseKuruFormSurfacesByID = MultiClauseSymbols.byID(multiClauseKuruFormSurfaces)
    static let multiClauseLMSplitCompoundUnigramSubstitutesByID = MultiClauseSymbols.byID(multiClauseLMSplitCompoundUnigramSubstitutes)
    static let multiClauseSupplementalWordCostCapsByID = MultiClauseSymbols.byID(multiClauseSupplementalWordCostCaps)
    static let multiClauseOutgoingBigramBorrowDeniedReadingsBySurfaceByID = MultiClauseSymbols.byID(multiClauseOutgoingBigramBorrowDeniedReadingsBySurface)
    static let multiClausePrenominalVerbNounPreferencesByID = MultiClauseSymbols.byID(multiClausePrenominalVerbNounPreferences)
    static let multiClauseRareReadingFloorExemptSurfacesByReadingByID = MultiClauseSymbols.byID(multiClauseRareReadingFloorExemptSurfacesByReading)
    static let multiClauseRareReadingFloorForcedSurfacesByReadingByID = MultiClauseSymbols.byID(multiClauseRareReadingFloorForcedSurfacesByReading)
    static let multiClauseSeedOrderNounBonusesByReadingByID = MultiClauseSymbols.byID(multiClauseSeedOrderNounBonusesByReading)
    static let multiClauseSeedSupplyCostFloorsByID = MultiClauseSymbols.byID(multiClauseSeedSupplyCostFloors)
    static let multiClauseUnmodifiableRareReadingSurfacesByReadingByID = MultiClauseSymbols.byID(multiClauseUnmodifiableRareReadingSurfacesByReading)
    static let multiClauseBigramPairDeniedID = MultiClauseSymbols.pairSet(multiClauseBigramPairDenied)
    static let multiClauseBigramPairBonusesID = MultiClauseSymbols.pairWeights(ConversionRuleTables.nextWordBonuses)
}
