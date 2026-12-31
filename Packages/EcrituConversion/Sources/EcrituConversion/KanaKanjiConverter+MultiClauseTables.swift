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
    // 生産的な接頭辞で、Sudachi の読み別 wc が高く連文節の辞書ノード TopK(14)から漏れるもの(読み→表層)。
    // 両(りょう)=wc 8073 で 15 位(りょうじんえい→量陣営、ユーザ報告 2836)。足すときは word_costs で順位を確かめる
    static let multiClauseAlwaysSuppliedPrefixSurfacesByReading: [String: Set<String>] = [
        "りょう": ["両"],
        // 最(さい)=wc 8884 で 18 位(くろあちあさいとうぶ→クロアチア際東部、ユーザ報告 2880)。
        // 最+方位 の隣接ボーナス(multiClauseBigramPairBonuses)はノードが立たないと効かない
        "さい": ["最"],
        // 接尾辞も同じ扱い(名前は接頭辞のままだが、TopK から漏れる生産的な語を立てる表)。港(こう)は Sudachi core に読みが無く
        // references/suffixes.plist で辞書の後ろに足したため wc が弱く TopK に入らない。ノードが立てば LM(港 5079、
        // 横浜→港 1978)が効く(よこはまこう→横浜こう、ユーザ報告 3397)
        "こう": ["港"],
        // 橋(ばし)も同じ(えいたいばし が 永代ばし、しおはまばし が 塩浜ばし だった。日本橋/神田橋 のように 1 語で辞書にある橋だけ出ていた。4215)
        "ばし": ["橋"]
    ]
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
        "せんとう": [("先頭", 2500), ("戦闘", 2500), ("銭湯", 2500), ("尖塔", 2500), ("1000頭", -3500), ("千頭", -3500)],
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
    // 助詞を挟む連語の加点表 - (A+助詞+B の B に加点。甲州の果皮/北から南へ。動詞の字は目的語で決まる動詞の表が受け持つ)
    // 名詞+助詞+動詞の頭(履く/打つ/占める 等、約 290 組)は 3777 で目的語+同音動詞の連語表
    // (KanaKanjiConverter+ObjectVerbCollocations.swift、元は references/colloc_sweep/manual.json)へ移した。
    // ここに残すのは名詞どうし・形容詞・2 番めの並びの調整だけ
    static let multiClauseAcrossNoCollocationBonuses: [String: Int] = [
        // 食材+の+はさみ焼き(波佐見焼 を足したら れんこんのはさみやき が 蓮根の波佐見焼 になった。4231)
        // 以下+に+ある(いかにある が いかにある/いかに有る だけで 以下にある が出なかった。副詞の いかに が 以下+に より安い。
        // 示す/述べる などの動詞は連語表 manual.json の 以下 の組。4234、ユーザ報告)
        "以下\tある": 4000, "以下\tあり": 4000, "以下\tあっ": 4000,
        // 漆器の名前(artisanat.plist)+の+椀/箸/盆(わじまぬりのわん が 輪島塗の湾 だった。4232)
        "輪島塗\t椀": 5000, "輪島塗\t箸": 5000, "輪島塗\t盆": 5000,
        "会津塗\t椀": 5000, "会津塗\t箸": 5000, "会津塗\t盆": 5000,
        "津軽塗\t椀": 5000, "津軽塗\t箸": 5000, "津軽塗\t盆": 5000,
        "若狭塗\t椀": 5000, "若狭塗\t箸": 5000, "若狭塗\t盆": 5000,
        "山中塗\t椀": 5000, "山中塗\t箸": 5000, "山中塗\t盆": 5000,
        "根来塗\t椀": 5000, "根来塗\t箸": 5000, "根来塗\t盆": 5000,
        "春慶塗\t椀": 5000, "春慶塗\t盆": 5000,
        "飛騨春慶\t椀": 5000, "飛騨春慶\t箸": 5000, "飛騨春慶\t盆": 5000,  // 春慶(漆器)の名前。飛騨春慶のボン が先頭だった(4233)
        "能代春慶\t椀": 5000, "能代春慶\t箸": 5000, "能代春慶\t盆": 5000,
        "伊勢春慶\t椀": 5000, "伊勢春慶\t箸": 5000, "伊勢春慶\t盆": 5000,
        "粟野春慶\t椀": 5000, "粟野春慶\t箸": 5000, "粟野春慶\t盆": 5000,
        "秀衡塗\t椀": 5000, "秀衡塗\t箸": 5000, "秀衡塗\t盆": 5000,
        "浄法寺塗\t椀": 5000, "浄法寺塗\t箸": 5000, "浄法寺塗\t盆": 5000,
        "大内塗\t椀": 5000, "大内塗\t箸": 5000, "大内塗\t盆": 5000,
        "鎌倉彫\t椀": 5000, "鎌倉彫\t箸": 5000, "鎌倉彫\t盆": 5000,
        "蓮根\tはさみ焼き": 5000, "蓮根\t挟み焼き": 5000, "れんこん\tはさみ焼き": 5000, "れんこん\t挟み焼き": 5000, "レンコン\tはさみ焼き": 5000, "レンコン\t挟み焼き": 5000,
        "ナス\tはさみ焼き": 5000, "ナス\t挟み焼き": 5000, "なす\tはさみ焼き": 5000, "なす\t挟み焼き": 5000, "茄子\tはさみ焼き": 5000, "茄子\t挟み焼き": 5000,
        "ピーマン\tはさみ焼き": 5000, "ピーマン\t挟み焼き": 5000, "椎茸\tはさみ焼き": 5000, "椎茸\t挟み焼き": 5000, "しいたけ\tはさみ焼き": 5000, "しいたけ\t挟み焼き": 5000,
        "シイタケ\tはさみ焼き": 5000, "シイタケ\t挟み焼き": 5000, "豆腐\tはさみ焼き": 5000, "豆腐\t挟み焼き": 5000, "大根\tはさみ焼き": 5000, "大根\t挟み焼き": 5000,
        "長芋\tはさみ焼き": 5000, "長芋\t挟み焼き": 5000, "鶏肉\tはさみ焼き": 5000, "鶏肉\t挟み焼き": 5000, "ささみ\tはさみ焼き": 5000, "ささみ\t挟み焼き": 5000,
        // 食材を足す(にくのはさみやき が 肉の波佐見焼 だった。の を挟まない形は multiClauseBigramPairBonuses の同じ食材の組。4240)
        "肉\tはさみ焼き": 5000, "肉\t挟み焼き": 5000, "豚肉\tはさみ焼き": 5000, "豚肉\t挟み焼き": 5000, "ひき肉\tはさみ焼き": 5000, "ひき肉\t挟み焼き": 5000,
        "挽肉\tはさみ焼き": 5000, "挽肉\t挟み焼き": 5000, "はんぺん\tはさみ焼き": 5000, "はんぺん\t挟み焼き": 5000, "油揚げ\tはさみ焼き": 5000, "油揚げ\t挟み焼き": 5000,
        "厚揚げ\tはさみ焼き": 5000, "厚揚げ\t挟み焼き": 5000, "チーズ\tはさみ焼き": 5000, "チーズ\t挟み焼き": 5000, "大葉\tはさみ焼き": 5000, "大葉\t挟み焼き": 5000,
        "明太子\tはさみ焼き": 5000, "明太子\t挟み焼き": 5000, "かぼちゃ\tはさみ焼き": 5000, "かぼちゃ\t挟み焼き": 5000, "ズッキーニ\tはさみ焼き": 5000, "ズッキーニ\t挟み焼き": 5000,
        "海老\tはさみ焼き": 5000, "海老\t挟み焼き": 5000, "エビ\tはさみ焼き": 5000, "エビ\t挟み焼き": 5000, "玉ねぎ\tはさみ焼き": 5000, "玉ねぎ\t挟み焼き": 5000,
        // 親鸞+と/の+善鸞(ぜんらん の先頭を 全卵 にした(seed)ので、しんらんとぜんらん が 親鸞と全卵 にならないよう組で守る。4240)
        "親鸞\t善鸞": 3000,
        // 碁盤+の+目(五→番 を上げたので、ごばんのめ が 五番の目 にならないよう組で守る。4240)
        "碁盤\t目": 4000,
        // かなで打った時刻+に+帰る/会う(いちじにかえる が 1時に変える、時刻+に+あう が 遭う だった。に→変える 4367 < に→帰る 4676、
        // に→遭う 4801 < に→会う 4956。時刻のノードの表記は 0時〜12時。さんじにあう は時刻にしない(惨事に遭う。4118)。4240)
        "0時\t帰": 2000, "0時\t会": 2000, "1時\t帰": 2000, "1時\t会": 2000, "2時\t帰": 2000, "2時\t会": 2000, "3時\t帰": 2000, "3時\t会": 2000, "4時\t帰": 2000, "4時\t会": 2000, "5時\t帰": 2000, "5時\t会": 2000, "6時\t帰": 2000, "6時\t会": 2000, "7時\t帰": 2000, "7時\t会": 2000, "8時\t帰": 2000, "8時\t会": 2000, "9時\t帰": 2000, "9時\t会": 2000, "10時\t帰": 2000, "10時\t会": 2000, "11時\t帰": 2000, "11時\t会": 2000, "12時\t帰": 2000, "12時\t会": 2000,
        "甲州\t果皮": 2500,
        // 名前/地名+の+漢字(なまえのかんじ)。の+感じ を上げた(4105)ので、漢字 としか組まない語は組で守る
        "名前\t漢字": 3000, "名字\t漢字": 3000, "苗字\t漢字": 3000, "氏名\t漢字": 3000, "人名\t漢字": 3000, "地名\t漢字": 3000,
        "住所\t漢字": 3000, "この字\t漢字": 3000,
        // 材料・書き方+の+字(しろいぷらすちっくのじで が プラスチックの地で だった。4120、ユーザ指摘)
        "プラスチック\t字": 3000, "金\t字": 3000, "銀\t字": 3000, "金色\t字": 3000, "銀色\t字": 3000, "ペンキ\t字": 3000, "手書き\t字": 3000, "毛筆\t字": 3000, "墨\t字": 3000, "ネオン\t字": 3000, "看板\t字": 3000, "黒板\t字": 3000, "白抜き\t字": 3000,
        // 唐代+の+詩/文化(文の中で 唐代 を下げた(4106)ので、唐代 としか組まない語は組で守る)
        "唐代\t詩": 4000, "唐代\t詩人": 4000, "唐代\t文化": 4000, "唐代\t中国": 4000, "唐代\t都": 4000, "唐代\t文学": 4000,
        // オートバイのメーカー名+の+オートバイの語(ほんだのえんじん が 本田のエンジン。ほんだ は 本田 が先頭のままで、エンジン/排気音/車体 など
        // オートバイの語と組むときだけカタカナに。カワサキ はカタカナの強調の抑制で格子に立たないので、後段の差し替えの表
        // (contextCuedHomophoneRewrites)で。ユーザ指定 4107)
        "ホンダ\tオートバイ": 6000, "ホンダ\tバイク": 6000, "ホンダ\tエンジン": 6000, "ホンダ\tミラー": 6000, "ホンダ\tタンク": 6000, "ホンダ\t燃料タンク": 6000, "ホンダ\t排気音": 6000, "ホンダ\t車体": 6000, "ホンダ\t振動": 6000, "ホンダ\t性能": 6000, "ホンダ\tシート": 6000, "ホンダ\tハンドル": 6000, "ホンダ\tアクセル": 6000, "ホンダ\tマフラー": 6000, "ホンダ\tタイヤ": 6000, "ホンダ\tナナハン": 6000, "ホンダ\t単車": 6000, "ホンダ\t新車": 6000, "ホンダ\t中古": 6000,
        "ヤマハ\tオートバイ": 6000, "ヤマハ\tバイク": 6000, "ヤマハ\tエンジン": 6000, "ヤマハ\tミラー": 6000, "ヤマハ\tタンク": 6000, "ヤマハ\t燃料タンク": 6000, "ヤマハ\t排気音": 6000, "ヤマハ\t車体": 6000, "ヤマハ\t振動": 6000, "ヤマハ\t性能": 6000, "ヤマハ\tシート": 6000, "ヤマハ\tハンドル": 6000, "ヤマハ\tアクセル": 6000, "ヤマハ\tマフラー": 6000, "ヤマハ\tタイヤ": 6000, "ヤマハ\tナナハン": 6000, "ヤマハ\t単車": 6000, "ヤマハ\t新車": 6000, "ヤマハ\t中古": 6000,
        "スズキ\tオートバイ": 6000, "スズキ\tバイク": 6000, "スズキ\tエンジン": 6000, "スズキ\tミラー": 6000, "スズキ\tタンク": 6000, "スズキ\t燃料タンク": 6000, "スズキ\t排気音": 6000, "スズキ\t車体": 6000, "スズキ\t振動": 6000, "スズキ\t性能": 6000, "スズキ\tシート": 6000, "スズキ\tハンドル": 6000, "スズキ\tアクセル": 6000, "スズキ\tマフラー": 6000, "スズキ\tタイヤ": 6000, "スズキ\tナナハン": 6000, "スズキ\t単車": 6000, "スズキ\t新車": 6000, "スズキ\t中古": 6000,
        // メーカー名/乗り物+に+またがる(かわさきにまたがり が 川崎に又借り だった。またがる はかなが先頭で、連語表は漢字の動詞しか扱えない)
        "ホンダ\tまたが": 6000, "ヤマハ\tまたが": 6000, "スズキ\tまたが": 6000,
        "オートバイ\tまたが": 3000, "バイク\tまたが": 3000, "自転車\tまたが": 3000, "馬\tまたが": 3000, "シート\tまたが": 3000,
        // 視界の中/端(司会の中に だった。4106)
        "視界\t中": 2500, "視界\t端": 2500, "視界\t隅": 2500,
        // 人+の+髪(かのじょのかみが が 彼女の神が)、運転席の警官、校舎と校庭、音量で鳴る(小説の全文の検査 4111)
        "彼女\t髪": 3000, "彼\t髪": 3000, "自分\t髪": 3000, "私\t髪": 3000, "僕\t髪": 3000, "あなた\t髪": 3000, "君\t髪": 3000,
        "娘\t髪": 3000, "母\t髪": 3000, "妻\t髪": 3000, "子供\t髪": 3000, "長さ\t髪": 3000,
        "運転席\t警官": 3000, "助手席\t警官": 3000, "パトカー\t警官": 3000, "交番\t警官": 3000, "制服\t警官": 3000,
        "校舎\t校庭": 5000, "学校\t校庭": 5000, "小学校\t校庭": 5000, "音量\t鳴": 3000,
        // 鼻+が+高い、鼻+の+トナカイ(はながたかい が 花が高い、あかいはなのとなかい が 赤い花のトナカイ だった。花が咲く は連語の表。4112)
        "鼻\t高": 3000, "鼻\tトナカイ": 3000,
        // 木+に+実(きにみがなる が 気に身が鳴る だった。4244)。果樹+の+実(柿の実)はここで上げると かきのみ(下記のみ/柿のみ)まで
        // 柿の実 になるので、文の頭の かきのみがなる の形だけを leadingSurfaceOrdersByReadingPrefix で決める
        "木\t実": 3000,
        // 屋根+の+瓦、瓦+を+葺く、瓦+が+割れる/落ちる(やねのかわら が 屋根の河原、かわらをふく が 河原を吹く、かわらがわれる が
        // 河原が割れる だった。4244 の確認で見つけた)
        "屋根\t瓦": 6000, "瓦\t葺": 6000, "瓦\t割": 6000, "瓦\t落": 6000,
        // 梨(なし)は 無し とぶつかるので連語の表に載せず、後ろの かな の なる の形だけ上げる(なしがなる が なしが鳴る だった)
        "梨\tなる": 4000, "梨\tなっ": 4000, "梨\tなり": 4000, "梨\tなら": 4000,
        // 実+が+鳴る/成る とは言わない(柿の実がなる/木に実がなる の動詞を かな にする。実 を連語の表に載せると み の読みの文が
        // どれも 実 に寄るので、後ろの 鳴/成 を下げるだけにする。4244)
        "実\t鳴": -4000, "実\t成": -4000,
        // 雨/雪/風/音+が+止む(熄む を抑制したら あめがやんだ の 2 番めが 雨が病んだ になった。4116)
        "雨\t止": 800, "雪\t止": 800, "風\t止": 800, "嵐\t止": 800, "音\t止": 800, "声\t止": 800, "揺れ\t止": 800,
        // 小説の検査(4118): 潮の香り、視界全体、期待に胸、自信たっぷり、エンジン/喉が熱い、京都は暑い
        "潮\t香": 2500, "潮\tにおい": 2500, "潮\t匂": 2500, "期待\t胸": 3000,
        "エンジン\t熱": 3000, "喉\t熱": 2000, "京都\t暑": 2500,
        "契約\t無効": 4000, "選挙\t無効": 4000, "投票\t無効": 4000, "特許\t無効": 4000, "婚姻\t無効": 4000, "登録\t無効": 4000,
        "処分\t無効": 4000, "行為\t無効": 4000, "決議\t無効": 4000, "遺言\t無効": 4000,
        // マリ(国名)+の+首都/共和国(まり は 麻里 を先にした(4107)ので、国の語と組むときはカタカナに)
        "マリ\t首都": 6000, "マリ\t共和国": 6000, "マリ\t大統領": 6000, "マリ\t国": 6000,
        // 日本国憲法前文の組(普遍の原理/恒久の平和/公正と信義/専制と隷従。それぞれ 不変/高級/構成と審議/先生 だった。4064、ユーザ指定)
        "普遍\t原理": 3000, "恒久\t平和": 3000, "専制\t隷従": 3000,
        // 公正と信義 は 2 語とも入れ替わる(信義 は語の値段が 審議 より約 4600 高く、公正 も 構成 より約 1700 高い)ので幅を大きく
        "公正\t信義": 7000,
        // 前文の 44 字・48 字の区切り(上限 50 で変換できるようになった)の組。戦争の惨禍/ことのないように/圧迫と偏狭/しようと努める が
        // 参加/内容に/辺境/務める だった(4066、ユーザ指定)。単独の さんか/へんきょう/つとめる/ないようにする は変えない
        "戦争\t惨禍": 9000, "こと\tない": 3000, "圧迫\t偏狭": 3000, "しよう\t努め": 3000,
        // 字を間違える(じをまちがえてた が 時を間違えてた だった。4066、ユーザ報告)
        "字\t間違": 3000,
        // がいしょう+が+ない。外相/街娼 に ない は付かない(負の値は減点。がいしょうがなく が 外相が無く だった。4066、ユーザ指定)。
        // 付く語は かなの ない に加点して 無く より先に
        "外相\tない": -8000, "外相\tなく": -8000, "外相\tなけ": -8000, "外相\t無い": -8000, "外相\t無く": -8000, "外相\t無け": -8000,
        "街娼\tない": -8000, "街娼\tなく": -8000, "街娼\tなけ": -8000, "街娼\t無い": -8000, "街娼\t無く": -8000, "街娼\t無け": -8000,
        "外傷\tない": 3000, "外傷\tなく": 3000, "外傷\tなけ": 3000, "外商\tない": 3000, "外商\tなく": 3000, "外商\tなけ": 3000,
        // 損傷+が+ない(そんしょうがない が 損+しょうがない だった。4066、ユーザ報告)
        "損傷\tな": 3000,
        // 化粧+が+ない(けしょうがない が かなの け+しょうがない だった)、暇+で+しょうがない・仕方ない(ひまでしょうがない が 日まで+しょうがない だった。化粧 は 3000 では届かない。4067)
        "化粧\tな": 5000, "暇\tしょうが": 3000, "暇\t仕方": 3000, "暇\tしかた": 3000,
        // 手+が+痛い(てがいたい が て買いたい だった。文頭の助詞 て のかなが安い。手 全体への加点は から手が好き(空手)を崩した
        // ので、痛い/冷たい に限る。4079、ユーザ指定)
        "手\t痛": 3000, "手\t冷た": 3000,
        // 法+の+もと/下(こっかのほうのもとで が 国家の方のもとで だった。法の下の平等。国の方が は そのまま。4079、ユーザ指定)
        "法\tもと": 2500, "法\t下": 2500,
        // 家+に+いらした/いらっしゃる(せんせいがうちにいらした が 先生が打ちにいらした だった。打ちに は 打ちに行く の目的の形。4080)
        "家\tいら": 3000,
        // 回収/改修 を前の語で決める(4077、ユーザ指定)。〜の改修 は LM の の→改修 が強く、ごみの回収/資金の回収/製品の回収 まで 改修 だった。
        // 集めて取り戻すものは 回収、作り直すもの(版/アプリ/建物)は 改修
        "ゴミ\t回収": 4000, "ごみ\t回収": 4000, "資金\t回収": 4000, "製品\t回収": 4000, "商品\t回収": 4000, "代金\t回収": 4000,
        "債権\t回収": 4000, "費用\t回収": 4000, "投資\t回収": 4000, "資源\t回収": 4000, "廃品\t回収": 4000, "古紙\t回収": 4000,
        "不用品\t回収": 4000, "伏線\t回収": 4000, "アンケート\t回収": 4000, "答案\t回収": 4000, "書類\t回収": 4000, "用紙\t回収": 4000,
        // 版+の+方(Mac 版のほうの改修 が 版の法の改修 だった。の+方 全体に加点すると 法の整備 が 方の整備 になるので 版 に限る)
        "版\t方": 2000, "どこ\t来": 3000, "何処\t来": 3000, "雪\t積も": 3000, "道\t混": 3000, "手\t空い": 3000, "予定\t空い": 3000, "医者\t診": 3000, "風呂\t沸": 3000, "何時\t帰": 3000, "手\t離せ": 3000, "家\t着い": 3000, "胸\t痛": 3000, "胸\t苦し": 3000, "聖者\t行進": 3000,
        "版\t改修": 3000, "方\t改修": 1500, "プログラム\t改修": 3000, "ソフト\t改修": 3000, "堤防\t改修": 3000, "河川\t改修": 3000,
        "校舎\t改修": 3000, "庁舎\t改修": 3000, "住宅\t改修": 3000,
        // 字+の+色(じのいろ が 時の色 だった。4074、ユーザ指定。地の色 は格子に 地(じ)が立たないので seed で並べる)
        "字\t色": 3000,
        // 全力をあげて はかな書き(新聞の表記の決まり。ほかの 挙げて はそのまま。4069、ユーザ指定)
        "全力\tあげ": 8000, "全力\t挙げ": -8000, "全力\t上げ": -8000,
        // 動詞+の+活用形・活用(どうしのれんようけい が 同士の連用形 だった。4069、ユーザ指定)
        "動詞\t連用": 5000, "動詞\t終止": 5000, "動詞\t已然": 5000, "動詞\t未然": 5000, "動詞\t連体": 5000,
        "動詞\t命令": 5000, "動詞\t仮定": 5000, "動詞\t意志": 5000, "動詞\t意向": 5000, "動詞\t活用": 5000,
        "動詞\t語幹": 5000, "動詞\t語尾": 5000, "動詞\t音便": 5000, "動詞\t可能形": 5000, "動詞\t受身": 5000, "動詞\t使役": 5000,
        // 眺めのいい(部屋/景色)。ながめのいいへや が 長めのいい部屋 だった(4022、おおきめな を直す途中で見つけた)
        "眺め\tいい": 2500,
        // 魚の 赤身(まぐろのあかみ が まぐろの赤み だった。赤み は色の度合い。4018、まぐろ の並びを直す途中で見つけた)
        "まぐろ\t赤身": 2500, "マグロ\t赤身": 2500, "鮪\t赤身": 2500,
        // 一括検査 3767 の確認表の [直す](の などを挟んだ組。3800、ユーザ判定)
        "ワイン\t清澄": 3000, "当月\t原価": 3000, "ピンク色\t果皮": 3000, "Cereza\t果皮": 3000, "粉状\t胞子": 3000, "Topaque\t等級": 3000, "トパーク\t等級": 3000, "ガラス栓\t一例": 3000,
        // 2芽の短梢(剪定。単勝 だった。一括検査 3801 の確認表、3804)
        "芽\t短梢": 3000,
        // ぱい は パイ を先にした(3806)ので、麻雀の文では 牌 を組で先に
        "麻雀\t牌": 3000, "マージャン\t牌": 3000,
        // 毎日の日課(まいにちのにっか が 毎日のニッカ。連文節の先頭は ニッカ だが 毎日の の後は 日課。3770、ユーザ指定)
        "毎日\t日課": 3000, "毎朝\t日課": 3000, "朝\t日課": 3000, "一日\t日課": 3000,
        // 庭の花(にわのはな が 人名の 庭野+はな)、象の鼻(ぞうのはな が 像の花)。3784、ユーザ指定
        "庭\t花": 3000, "象\t鼻": 3500,
        // 夕食の支度/旅の支度(ゆうしょくのしたく が 有色の支度、たびのしたく が 度の支度。有色→の 616/度→の 904 が
        // 夕食→の 1151/旅→の 1080 より安い。支度 の前だけ。3952)
        // 夕飯の支度 も(ゆうはんのしたく が 雄藩の支度。3953)
        "夕食\t支度": 3000, "旅\t支度": 3000, "夕飯\t支度": 3000,
        // 〜への階段(てんごくへのかいだん が 天国への会談。階段 と 会談 は 230 差で、句末の点数で 会談 が勝っていた。
        // 行き先の へ+の の後ろは 階段(天国への階段/屋上への階段/大人への階段)。首脳との会談 は と なので変わらない。3938、ユーザ指定)
        // 線香の香り/匂い/煙(せんこう の先頭を 専攻 にした 3941 の後も 線香 が出るように。専攻の香り になった)
        "線香\t香り": 3500, "線香\t匂い": 3500, "線香\t煙": 3500, "線香\t火": 3000,
        "へ\t階段": 2000,
        // 〜への期待(かいだんへのきたい が 会談へ退きたい、しんせいひんへのきたいがたかまる が 新製品への機体が高まる。
        // へ+退きたい(のく の活用)が へ+の+期待 に 150 勝ち、の の後ろでも 機体/気体 が 期待 より先だった。
        // そこを退きたい は を なので変わらない。3940、ユーザ指定)
        "へ\t期待": 2500,
        // 土壌・地質の 粘土(learningBOX 検査 3658、ユーザ指定: 普段の文章では 年度 が先なので 土壌/岩盤 と呼応したときだけ)。
        // 赤い粘土の土壌/硬い粘土の岩盤/粘土を含む が 年度 だった。最南+に+位置する(災難に位置する だった)。
        // 沈澱した滓を取り除く(おりを だった)
        "粘土\t土壌": 3000, "粘土\t岩盤": 3000, "粘土\t層": 3000, "粘土\t含": 3000,
        // learningBOX 検査 3693 の確認表(2 回目の回答)の [直す]: 輝きは酸度と(サンド)、原料と麹(工事)、産地の境界/習慣(山地)、
        // 流れが速い(早い)、貴腐の割合(寄付)、日本酒の醪、軟水の硬度(高度)、ぶどうを他者から(他社)、高地で栽培(耕地)、
        // 高山の少ない(鉱山)、ワイン/魚介類との相性(愛称)、ぶどうの種子(趣旨)、ぶどうを糖化(透過)、
        // 使用量の割合(使用料)、蜜蜂のロゴマーク
        "輝き\t酸度": 3000, "原料\t麹": 3000, "産地\t境界": 3000, "産地\t習慣": 3000, "流れ\t速": 3000, "貴腐\t割合": 3000,
        // 高地で栽培: 耕地 は misc の curated(床 1500)で 5000 近く安いので厚め(栽培 が続くときだけ)
        "日本酒\t醪": 3000, "軟水\t硬度": 3000, "ぶどう\t他者": 3000, "高地\t栽培": 6000, "高山\t少": 3000,
        "ワイン\t相性": 3000, "魚介類\t相性": 3000, "ぶどう\t種子": 3000, "種子\t混合物": 3000, "ぶどう\t糖化": 3000,
        "使用量\t割合": 3000, "蜜蜂\tロゴマーク": 3000,
        // 料理名の 〜の赤ワイン煮(雄鶏の赤ワイン煮/ヤツメウナギの赤ワイン煮。learningBOX 検査 3693)。連文節では 赤ワイン煮 を
        // 下げた(貯蔵中の赤ワインに/赤ワインに多く が 煮 だった)ので、料理の材料の語+の の後ろだけ戻す
        "雄鶏\t赤ワイン煮": 5000, "ヤツメウナギ\t赤ワイン煮": 5000, "ウナギ\t赤ワイン煮": 5000, "牛肉\t赤ワイン煮": 5000, "牛\t赤ワイン煮": 5000,
        "鶏肉\t赤ワイン煮": 5000, "鶏\t赤ワイン煮": 5000, "豚肉\t赤ワイン煮": 5000, "鴨\t赤ワイン煮": 5000, "子羊\t赤ワイン煮": 5000,
        "ウサギ\t赤ワイン煮": 5000, "洋梨\t赤ワイン煮": 5000, "牛タン\t赤ワイン煮": 5000, "イチジク\t赤ワイン煮": 5000,
        // 街の中(まちのなかの が 町の中の だった。3661、ユーザ指定)
        "街\t中": 3000,
        // 辛口の白/ぶどうの果皮(城/可否 だった。learningBOX 検査 3661)
        "辛口\t白": 3000, "甘口\t白": 3000, "半甘口\t白": 3000, "中辛口\t白": 3000, "極辛口\t白": 3000,
        // 胡椒の香り/ぶどうの虫害/色が濃い・色の濃さ(故障/中外/恋/こさ だった。同じ検査)
        "胡椒\t香り": 5000, "ぶどう\t虫害": 3000, "色\t濃": 3000, "発泡性\t白": 3000, "色\t白": 3000,
        "ぶどう\t果皮": 3000, "ブドウ\t果皮": 3000, "葡萄\t果皮": 3000, "オレンジ\t果皮": 3000, "色\t果皮": 3000,
        "最南\t位置": 5000, "滓\t取り除": 5000, "澱\t取り除": 5000,
        // 節間が広がる/多品種の混植/糖蜜はラム/酵母による(同じ検査。石棺/混色/東密/公募 だった)
        "節間\t広": 3000, "品種\t混植": 3000, "糖蜜\tラム": 3000, "酵母\tよる": 3000,
        // 酒の文脈の 補酒(樽に補酒/ワインの補酒。ユーザ指定 3659)。普段の ほしゅ は 保守 のまま
        "樽\t補酒": 8000, "ワイン\t補酒": 8000, "酒\t補酒": 8000, "原酒\t補酒": 8000, "タンク\t補酒": 8000,
        "熟成\t補酒": 8000, "ウイスキー\t補酒": 8000, "シェリー\t補酒": 8000,
        // アプリの+招待(3610、ユーザ指定)。3602 は句で登録したが、アプリの正体 が候補から消えたので連語にした
        "アプリ\t招待": 3000,
        // 連語表の 2 番め以降の並びの調整(連語表は先頭だけを決め、対抗は一律に下げる)。
        // 自分で+刷った の次に 吸った(3629)、温度を+計る の次に 測る(2801)
        "自分\t吸": 1000, "温度\t測": 1500,
        // 漢字+覚える(3361。書く/読む は連語表)
        "漢字\t覚え": 2000,
        // 人の+心理(3573、ユーザ指定 ひとのしんり→人の心理)。宇宙の真理 等は 真理 のまま
        "人\t心理": 1000,
        // 昨日+の+時間帯・食事(きのうのおひるは。3778、ユーザ報告: 機能 を 1 回確定すると 機能のお昼は が先頭になった)。
        // 学習した 機能 は床 1500 で入り、昨日(6869)との差は bigram 込みで約 4900。その差を越える幅にする
        "昨日\tお昼": 5500, "昨日\t昼": 5500, "昨日\t朝": 5500, "昨日\t夜": 5500, "昨日\t晩": 5500, "昨日\t夕方": 5500,
        "昨日\t午前": 5500, "昨日\t午後": 5500, "昨日\t夕飯": 5500, "昨日\t夕食": 5500, "昨日\t昼食": 5500, "昨日\t朝食": 5500,
        "昨日\t晩ご飯": 5500, "昨日\t昼ご飯": 5500, "昨日\t朝ご飯": 5500, "昨日\t夜中": 5500,
        // 昨日+と/や/から+今日/明日(きのうときょうで が 機能と今日で だった。機能 4237+機能→と 1656 の実績に 昨日 が負ける。
        // ユーザ報告 3736)。幅は 506〜2090: 下端=きのうときょうで(加点なしで 昨日 が 506 負け)、上端=このきのうときょうで
        // (この→機能 の文脈で 機能 が 2090 勝つのが正しい)。5500 だと この昨日と今日で/新しい昨日と明日 になった
        "昨日\t今日": 1200, "昨日\t明日": 1200,
        // 初冬+から+早春/新年(しょとうからそうしゅん が 諸島から相駿 だった。諸島 5053 と 初冬 7489 の差 2436 を越える幅。
        // 確認表 3697 の [直す]、3736。しょとう 単独の並びは seed の指定どおり 諸島 が先頭)
        "初冬\t早春": 3000, "初冬\t新年": 3000,
        // 日・週・月・年+の+分(きょうのぶんは。3570、ユーザ指定: 今日の文は が 241 差で先頭だった)
        "今日\t分": 1500, "明日\t分": 1500, "昨日\t分": 1500, "今週\t分": 1500, "来週\t分": 1500, "先週\t分": 1500,
        "今月\t分": 1500, "来月\t分": 1500, "先月\t分": 1500, "今年\t分": 1500, "来年\t分": 1500, "去年\t分": 1500,
        // normalisé は活用形を正規の字に寄せ 架けてる が出ないので、橋 の後は 掛 を残す(端を欠けてる に崩れないよう。3776)
        "橋\t掛": 3000,
        // もの+の+見方(もののみかた→もの飲み方 だった。ユーザ報告 3713)。もの→飲み方(派生 5000)が の+見方(4872+4643)に 692 差で勝っていた
        "もの\t見方": 2500,
        // 感じ/漢字 の連語(3361)。漢字 を連文節で降格したので、漢字 が自然な 書く/読む/覚える を守る(かんじをかく が
        // 漢字を描く だったのも 書く に寄る)。感じのいい/感じの良い は 漢字のいい が先頭だった
        "感じ\tいい": 1500, "感じ\t良": 1500,
        // 換気のよくない/換気の良くない(3391、ユーザ報告)。歓喜→の 759 < 換気→の 1360 の差 491 で 歓喜の良くない が先頭だった。
        // かな の よくない を先に(ユーザ指定)するため よ を少し厚く
        "換気\tよ": 2000, "換気\t良": 1000,
        // お城の天守(3402)。てんしゅ を 店主 先頭にした(ユーザ指定)ので、城 の後だけ 天守 を戻す
        "城\t天守": 2000, "お城\t天守": 2000,
        // 火+が+強/弱(火が強すぎた/火を弱める。3732、ユーザ報告: ひがつよすぎた→日が強すぎた)。料理の火加減
        "火\t強": 2500, "火\t弱": 2500,
        // 気+を/が+なくし/失くし/無くし(3532。上の隣接ボーナスと対)。漢字 2 つは seed なくし のかな(3537)より厚く、
        // 無くし は活用 OOV の 失くし(助詞後 5000 の定額)より厚くして先頭に。変種に なくし/失くし(seed 順)が並ぶ
        "気\tなくし": 2000, "気\t失くし": 2600, "気\t無くし": 3200,
        "やる気\tなくし": 2000, "やる気\t失くし": 2600, "やる気\t無くし": 3200,
        // 方位の 北+方位・順序の語(きたからみなみへ→来たから南へ、きたとひがし→来たと東。2885、抜き取り検査 32 件)。
        // 来た は misc の curated(床 1500、文頭 700)で 北(4646)に常勝する(文頭 700 vs 北 5146 の差 4400 を覆す幅)。から/と は 来たから(理由)が一般文では
        // 普通なので、方位語が続くときだけ 北 に寄せる(は/を の前と の+文末 は DP 側で 来た を減点)
        "北\t南": 5500,
        "北\t東": 5500,
        "北\t西": 5500,
        "北\t北": 5500,
        "北\t順": 5500,
        // 季節・気候の語+暑(なつはあついきこう→夏は厚い気候。ユーザ指定 2885。隣接側は 暑い\t気候 参照)
        "夏\t暑": 2500,
        "気候\t暑": 2500,
        "生育期\t暑": 2500,
        // 天候・季節・場所の語+暑(きょうはあつい/へやがあつすぎる。あつい は 熱い を先にしたので天候の文脈を守る。4051、ユーザ指定)
        "今日\t暑": 2500, "昨日\t暑": 2500, "明日\t暑": 2500, "毎日\t暑": 2500, "今年\t暑": 2500, "最近\t暑": 2500,
        "部屋\t暑": 2500, "外\t暑": 2500, "室内\t暑": 2500, "車内\t暑": 2500, "真夏\t暑": 2500, "天気\t暑": 2500, "日差し\t暑": 2500,
        // 地名・場所の語+暑(とうきょうはあつい が 東京は厚い、ばんこくはあつい が バンコクは厚い だった。は→厚い 5554 < は→暑い 5809。
        // 地名は開いた集合だが、この加点は 名詞の表記+助詞+頭の字 の表引きで、地名の表(sqlite)を引く形にすると変種の計算まで
        // 5 か所を直すことになるので、よく話題にする地名を名指しする。4239 の確認で見つけた。4240)
        "東京\t暑": 2500, "大阪\t暑": 2500, "名古屋\t暑": 2500, "福岡\t暑": 2500, "沖縄\t暑": 2500, "那覇\t暑": 2500, "九州\t暑": 2500, "四国\t暑": 2500,
        "北海道\t暑": 2500, "札幌\t暑": 2500, "仙台\t暑": 2500, "横浜\t暑": 2500, "埼玉\t暑": 2500, "熊谷\t暑": 2500, "神戸\t暑": 2500, "広島\t暑": 2500,
        "関東\t暑": 2500, "関西\t暑": 2500, "日本\t暑": 2500, "東南アジア\t暑": 2500, "タイ\t暑": 2500, "バンコク\t暑": 2500, "ベトナム\t暑": 2500,
        "ハノイ\t暑": 2500, "ホーチミン\t暑": 2500, "シンガポール\t暑": 2500, "マレーシア\t暑": 2500, "インド\t暑": 2500, "インドネシア\t暑": 2500,
        "フィリピン\t暑": 2500, "台湾\t暑": 2500, "香港\t暑": 2500, "ハワイ\t暑": 2500, "グアム\t暑": 2500, "エジプト\t暑": 2500, "カイロ\t暑": 2500,
        // フエ は 笛+が/も+厚い に負けるので幅を広げる(ふえがあつい/ふえもあつい が 笛が厚い のままだった。4248)
        "フエ\t暑": 4500, "ダナン\t暑": 2500,
        "ドバイ\t暑": 2500, "アフリカ\t暑": 2500, "南国\t暑": 2500, "熱帯\t暑": 2500, "現地\t暑": 2500,
        "ここ\t暑": 2500, "そこ\t暑": 2500, "こっち\t暑": 2500, "そっち\t暑": 2500, "あっち\t暑": 2500, "こちら\t暑": 2500, "そちら\t暑": 2500, "向こう\t暑": 2500,
        "今夜\t暑": 2500, "今晩\t暑": 2500, "今朝\t暑": 2500, "昼間\t暑": 2500, "日中\t暑": 2500, "午後\t暑": 2500, "夜\t暑": 2500, "今週\t暑": 2500,
        // 飲み物・湯の語+熱(おちゃがあつい が お茶が厚い だった。LM は 厚い 6243 < 熱い 6467。4051、ユーザ指定)
        "お茶\t熱": 2500, "茶\t熱": 2500, "コーヒー\t熱": 2500, "紅茶\t熱": 2500, "お湯\t熱": 2500, "湯\t熱": 2500,
        "スープ\t熱": 2500, "風呂\t熱": 2500, "お風呂\t熱": 2500, "鍋\t熱": 2500, "味噌汁\t熱": 2500,
        // 回路/懐炉+熱(かいろがあつい が 回路が厚い、回路が熱い、回路が暑い で、懐炉 が出なかった。加点を 5000 にすると
        // かいろはあつい が 回路は熱い になり カイロは暑い(4240)が崩れるので 2500 のまま。が の形の 3 つの並びは
        // leadingSurfaceOrdersByReadingPrefix で決める。4242、ユーザ指定)
        "回路\t熱": 2500, "懐炉\t熱": 2500,
        // 列や並びの語+先頭(こうほのせんとう→候補の戦闘。マニュアル検査 2890)。の→戦闘 4074 < の→先頭 4404
        "候補\t先頭": 2500, "行\t先頭": 2500, "文\t先頭": 2500, "リスト\t先頭": 2500, "配列\t先頭": 2500,
        "文字列\t先頭": 2500, "単語\t先頭": 2500, "列\t先頭": 2500, "語\t先頭": 2500,
        // 入力欄の語+欄(なまえのらんに→名前の乱に。同上)。の→乱 3611(応仁の乱)≪ の→欄 4832
        "名前\t欄": 2500, "氏名\t欄": 2500, "備考\t欄": 2500, "入力\t欄": 2500, "住所\t欄": 2500, "検索\t欄": 2500,
        "コメント\t欄": 2500, "メモ\t欄": 2500, "上\t欄": 2500, "下\t欄": 2500, "右\t欄": 2500, "左\t欄": 2500,
        // 〜の政策(2873、ユーザ報告 えんやすせいさく→円安制作)。せいさく の LM は
        // 制作 4410 < 製作 4643 < 政策 4746 で 政策 が 3 番手。政治・経済の語の後に続くときだけ
        // 政策 を持ち上げる(せいさく 全体を上げると 映像の制作 まで壊れる)
        "政府\t政策": 2000,
        "大統領\t政策": 2000,
        "内閣\t政策": 2000,
        "国\t政策": 2000,
        // 凍りが解けて: 凍り の後は 溶ける より 解ける(凍結が解ける)。LM は が→溶け 5007/が→解け 4799、溶け 6210/解け 6450 で
        // 溶けて が約30差で勝つため、先頭差し替え経路(凍り)の末尾が 溶けて になっていた(ユーザ指定 2739)
        "凍り\t解け": 800,
        // 春慶塗の箸(ユーザ指定 2808): の→橋 4532 < の→箸 6360 で 橋 が先頭。漆器の後は 箸
        "春慶塗\t箸": 2500,
        // 紙に印刷(ユーザ報告 2836): 連文節は LM で 神(4401、神→に 1415)が 紙(5086、紙→に 1034)に 300 差で勝ち、
        // かみにいんさつ が 神に印刷 になっていた(単文節 かみに は seed 順で 紙に が先頭)。印刷 が続くなら 紙
        "紙\t印刷": 1500,
        // 頻繁に起きる: おきます の活用族は 置く 側が族選好(上の
        // multiClauseInflectionFamilyPreferenceBaseReadings)で 800 先行するため、
        // 置きます(12042)が 起きます(12842)に勝つ。単語単位では 起き5006<置き5634、
        // に→起き4160<に→置き4526 と 起き が有利なのに逆転していた。頻繁に は副詞なので
        // 置く の目的語にならない(棚に置きます 型は無傷。ユーザ報告 2973)。
        // surface モードは未解決(起きます が 1 語で供給されず 起き+ます に割れ、
        // ます 4633 の分だけ 置きます(1 語 12042)に届かない)
        "頻繁\t起き": 2400,
        // 細菌+に/が+感染/増殖/繁殖(さいきんにかんせんする→最近に感染する。3335 で気づいた既存の誤り)
        "細菌\t感染": 2000,
        "細菌\t増殖": 2000,
        "細菌\t繁殖": 2000,
        // 〜ないと+危険(しないと危険/忘れないようにしないと危険。3769、ユーザ報告: しないとき+県 だった)
        "ない\t危険": 2500,
        // 序数の 目/め+の+今日(10日目の今日。3750、ユーザ報告)。LM は の→鏡 4881 < の→今日 5464 で 日目の鏡 だった
        "目\t今日": 1500, "め\t今日": 1500,
        // 空き+ある/ない(まだあきもあるから。3496、ユーザ指定)。秋(5103)が 空き(6254)より安く まだ秋もあるから だった
        // 幅は まだ→秋 の bigram ぶん(3,404)を越える値
        // ワインの専門語を前後の語で上げる(learningBOX 検査 3669、ユーザ指定: 全体の順位は変えず、前後の語で決まる場合だけ組で)
        "タンク\t静置": 3000, "樽\t静置": 3000, "ぶどう\t選果": 3000, "ブドウ\t選果": 3000,
        "酵母\t増殖": 3000, "酵母\t付着": 3000, "酵母\t働": 3000, "ワイン\t呼称": 3000, "樽\t呼称": 3000, "名\t呼称": 2000,
        "酸度\t引き下": 3000, "酸度\t引き上": 3000, "酸度\t高": 2000, "酸度\t低": 2000, "タンニン\t抽出": 3000, "タンニン\t量": 3000,
        "酒石\t析出": 3000, "霜害\t防": 3000, "霜害\t起こ": 3000, "高温\t乾燥": 3000, "風\t乾燥": 2000, "コルク\t乾燥": 3000,
        "ボラ\t卵巣": 3000, "緯度\t割": 3000, "緯度\t高": 3000, "黒海\t影響": 3000, "ワイン\t粘性": 3000,
        "果皮\t持": 3000, "ぶどう\t萌芽": 3000, "萌芽\t時期": 5000, "亜硫酸\t添加": 3000, "スピリッツ\t添加": 3000,
        "アルコール\t添加": 3000, "豚\t血": 3000, "自分\t嗅覚": 8000, "特有\t芳香": 3000, "冷気\t塊": 3000, "原価\t計算": 3000, "乾杯\t発声": 3000, "水深\t深": 3000, "オレンジ\t皮": 3000, "関税\t逓減": 3000, "麹菌\t菌糸": 5000, "樹勢\t強": 3000, "樹勢\t弱": 3000, "禁酒法\t施行": 3000, "可能色\t白": 3000, "生産可能色\t白": 3000, "山羊\t乳": 3000, "ヤギ\t乳": 3000, "羊\t乳": 3000, "牛\t乳": 3000, "使用量\t多": 2000, "ぶどう樹\t剪定": 3000, "樹\t剪定": 2000, "胡椒\tソース": 3000, "低温\t多雨": 3000,
        // はっこう/さいはっこう(ユーザ指定 3681): カード・証明書・書類の話は 発行、ぶどう・米・酒など醸すものは 醗酵。
        // 書きかえ(X.9)で 発酵 にする設定でも、表記の差し替えは区切りの後なので この表は 醗酵 のままでよい
        "カード\t再発行": 3000, "カード\t発行": 3000, "キャッシュカード\t再発行": 3000, "キャッシュカード\t発行": 3000, "クレジットカード\t再発行": 3000, "クレジットカード\t発行": 3000,
        "ポイントカード\t再発行": 3000, "ポイントカード\t発行": 3000, "会員カード\t再発行": 3000, "会員カード\t発行": 3000, "マイナンバーカード\t再発行": 3000, "マイナンバーカード\t発行": 3000,
        "通帳\t再発行": 3000, "通帳\t発行": 3000, "証明書\t再発行": 3000, "証明書\t発行": 3000, "保険証\t再発行": 3000, "保険証\t発行": 3000,
        "免許証\t再発行": 3000, "免許証\t発行": 3000, "会員証\t再発行": 3000, "会員証\t発行": 3000, "学生証\t再発行": 3000, "学生証\t発行": 3000,
        "社員証\t再発行": 3000, "社員証\t発行": 3000, "身分証\t再発行": 3000, "身分証\t発行": 3000, "書類\t再発行": 3000, "書類\t発行": 3000,
        "請求書\t再発行": 3000, "請求書\t発行": 3000, "領収書\t再発行": 3000, "領収書\t発行": 3000, "納品書\t再発行": 3000, "納品書\t発行": 3000,
        "明細書\t再発行": 3000, "明細書\t発行": 3000, "診断書\t再発行": 3000, "診断書\t発行": 3000, "住民票\t再発行": 3000, "住民票\t発行": 3000,
        "謄本\t再発行": 3000, "謄本\t発行": 3000, "証書\t再発行": 3000, "証書\t発行": 3000, "許可証\t再発行": 3000, "許可証\t発行": 3000,
        "定期券\t再発行": 3000, "定期券\t発行": 3000, "乗車券\t再発行": 3000, "乗車券\t発行": 3000, "チケット\t再発行": 3000, "チケット\t発行": 3000,
        "切符\t再発行": 3000, "切符\t発行": 3000, "パスワード\t再発行": 3000, "パスワード\t発行": 3000, "暗証番号\t再発行": 3000, "暗証番号\t発行": 3000,
        "ID\t再発行": 3000, "ID\t発行": 3000, "ワイン\t再醗酵": 3000, "ワイン\t醗酵": 3000, "ぶどう\t再醗酵": 3000, "ぶどう\t醗酵": 3000,
        "ブドウ\t再醗酵": 3000, "ブドウ\t醗酵": 3000, "葡萄\t再醗酵": 3000, "葡萄\t醗酵": 3000, "果汁\t再醗酵": 3000, "果汁\t醗酵": 3000,
        "米\t再醗酵": 3000, "米\t醗酵": 3000, "コメ\t再醗酵": 3000, "コメ\t醗酵": 3000, "酒\t再醗酵": 3000, "酒\t醗酵": 3000,
        "日本酒\t再醗酵": 3000, "日本酒\t醗酵": 3000, "もろみ\t再醗酵": 3000, "もろみ\t醗酵": 3000, "醪\t再醗酵": 3000, "醪\t醗酵": 3000,
        "瓶内\t再醗酵": 3000, "瓶内\t醗酵": 3000, "ビン内\t再醗酵": 3000, "ビン内\t醗酵": 3000, "樽\t再醗酵": 3000, "樽\t醗酵": 3000,
        "タンク\t再醗酵": 3000, "タンク\t醗酵": 3000, "麹\t再醗酵": 5000, "麹\t醗酵": 5000, "生地\t再醗酵": 3000, "生地\t醗酵": 3000,
        "パン生地\t再醗酵": 3000, "パン生地\t醗酵": 3000,
        // カード(凝乳)を+はっこうさせる は 醗酵(堆積したカードを醗酵させた後 が 発行 だった。発行させる は 1 語のノードで
        // 上の カード→発行 が乗る。前方一致の加点は大きい方を採るので、させる の形だけ 醗酵 を上回らせる。learningBOX 検査 3684)
        "カード\t醗酵させ": 3500,
        // learningBOX 検査 3684 の [直す](ユーザ指定)。助詞をはさんだ前後の語で決まる同音語
        "酸\t高": 5000, "酸\t低": 5000, "酸\t量": 5000, "酸\t豊か": 5000, "酸\t活性": 5000, "酸\t減": 5000,
        "夏季\t夜温": 5000, "輸入者\t住所": 5000, "葉\t水平": 5000, "専用\t保存紙": 5000, "オリジナル\t仔牛": 5000, "正解\t甘み": 5000, "ガラス製\t栓": 5000, "製\t栓": 3000, "再栓\t容易": 5000, "Reserva\t白": 5000,
        "ぶどう\t収量": 5000, "ブドウ\t収量": 5000, "葡萄\t収量": 5000, "甕\t保管": 5000, "甲斐ブラン\t交配": 5000,
        "ワイン\t薬草": 5000, "表面\t塩水": 5000, "粕\t割合": 5000, "緑\t地": 5000, "Bereich\t地区": 5000,
        // 名\t中(なのなかの→名の中の)は 3692 で撤去: そんめいのなかから が そん+名+の+中 に漏れて 村名 を押しのけた。
        // 単独の 名 の直後にしか効かない加点で、助けるのは そん+名 のような分断ばかりだった(なのなかの は なの中の に戻る)
        "泡立ち\t輪": 5000, "軽快\t華やか": 5000, "下\t段": 5000, "時間\t要し": 5000, "石\t上": 5000, "種子\t間": 5000, "北\tの": 3000, "月\t港": 5000,
        "色\t焦げ茶": 5000, "底\t広が": 5000, "コルク\t左端": 5000, "糖度\t計る": 5000, "板\t取る": 5000,
        "正解\t萌芽": 5000, "正解\t買い手": 5000, "正解\t胡椒": 5000, "正解\t酸度": 5000, "上位\t呼称": 5000, "新酒\tひと夏": 5000,
        // 確認表 3697 の [直す](3736、ユーザ判定): 正解は+答えの語(問題文の答え。vin の語は LM に無く 8700 で、道路/都会/棚/陣 等に負ける)
        // 一括検査 3801 の確認表の [直す](3804)
        "正解\t三重": 5000, "正解\t黒海": 5000, "正解\t初冬": 5000, "正解\t清酒": 5000, "正解\t種子": 5000, "正解\t酢酸": 5000, "正解\t一番茶": 5000,
        "正解\tTai": 5000, "正解\t動ビン": 5000, "正解\tAszú": 5000, "正解\tAÿ": 5000, "正解\tBeaune": 5000,
        "正解\tCatarratto": 5000, "正解\tCanelé": 5000, "正解\tCereza": 5000, "正解\tChenin": 5000, "正解\tChinon": 5000,
        "正解\tDouro": 5000, "正解\tFendant": 5000, "正解\tGeelong": 5000, "正解\tGobelet": 5000, "正解\tHangi": 5000,
        "正解\tJurançon": 5000, "正解\tMatakana": 5000, "正解\tSalta": 5000, "正解\tShokoshi": 5000, "正解\tTannat": 5000,
        "正解\tTokaj": 5000, "正解\tTrepat": 5000, "正解\tBaga": 5000, "正解\tDão": 5000, "正解\tGin": 5000,
        "正解\tKent": 5000, "正解\tKerner": 5000, "正解\tテロワール": 5000, "正解\tルプリン": 5000, "正解\t海藻": 5000,
        "正解\t滓": 5000, "正解\tアルト": 5000, "正解\tVitis": 5000, "正解\tでんぷん": 5000, "正解\tもち米": 5000,
        // 確認表 3697 の [直す](3738、ユーザ判定): vin の文の一般語(Collageは成長/主体の城/ソーヴィニヨンの城/木星の層/
        // 栽培画像家中/おりの除去/寄付金 だった)。問題文の型だけで、普段の文(成長は/城の/層の)は変えない
        "Collage\t清澄": 3000, "コラージュ\t清澄": 3000, "主体\t白": 3000, "Sauvignon\t白": 3000, "ソーヴィニヨン\t白": 3000,
        "木製\t槽": 3000, "栽培\t増加": 3000, "滓\t除去": 3000,
        "Botrytis cinerea\t貴腐菌": 3000, "ボトリティス・シネレア\t貴腐菌": 3000,
        // 新梢 は語ごとの上限(7000)だと しんしょうがわるい が 新梢が悪い になった(心証 7995)ので、Tying は+新梢 の組だけ
        "Tying\t新梢": 3000, "タイイング\t新梢": 3000,
        // 大阪の陣/夏の陣/冬の陣(陣 を Gin と同じ水準に下げたら 大阪のじん/夏のじん になった。3739)
        "大阪\t陣": 3000, "大坂\t陣": 3000, "夏\t陣": 3000, "冬\t陣": 3000,
        // 孔子+の+言葉/教え/思想/弟子(孔子/光子 を下げたら こうしのことば が 仔牛の言葉 になった。3740、ユーザ判定: ある程度は仕方ない)
        "孔子\t言葉": 3000, "孔子\t教え": 3000, "孔子\t思想": 3000, "孔子\t弟子": 3000,
        "天\t来": 2000,
        // 法律・条約が はっこうする は 発効(上の 発行/醗酵 と同じ報告で確かめた)
        "法律\t発効": 3000, "法令\t発効": 3000, "条約\t発効": 3000, "協定\t発効": 3000, "規則\t発効": 3000, "改正法\t発効": 3000, "契約\t発効": 3000,
        // 井の中の蛙(ユーザ指定 3686)
        "井の中\t蛙": 8000,
        // 蛙+の+歌/鳴き声/卵/合唱(かえるのうた が 変えるの歌、かえるのなきごえ が 変えるの鳴き声 だった。の は準体助詞として
        // 終止形にも続く(帰るのが)ので、後ろの語で決める。4237、ユーザ報告)
        "蛙\t歌": 3000, "蛙\t鳴き声": 3000, "蛙\t卵": 3000, "蛙\t合唱": 3000, "蛙\t蛇": 3000,
        // 非常+に+暑く(隣の組 非常に\t暑く は 非常+に に割れた経路に届かず、厚く/熱く と同点で 厚く だった。
        // learningBOX 検査 3684 の [直す]、3696)
        "非常\t暑": 3000,
        "空き\tある": 3600, "空き\tあり": 3600, "空き\tあっ": 3600, "空き\tない": 3600, "空き\tなし": 3600, "空き\t無": 3600,
        // learningBOX 検査 3697 の確認表の [直す](3715)。前後の語で決まる同音語: 黒海に面し/接し・黒海の東(国会)、
        // 産地の範囲/酒米/名前・西部の産地(山地)、マウンテンの山地(産地)、全体の白/リオハの白/品種の白(城)、合衆国の東部(頭部)、
        // 白ワインの呼称(故障)、北部の県/州の県・州の県名(剣/件名)、アオスタの渓谷(警告)、国境と接する(国教)、市の緯度(井戸)、
        // 非公式の小地区(松竹)、島の西岸(請願)、カバの主要(墓場)、英語のテラス(照らす)、千の丘(線)、
        // 棚の天面(刀)、国王の政策(制作)、温暖で乾燥(完走)、文化を謳歌(押下)、果皮の厚さ(暑さ)、仔牛のカツレツ(孔子)、
        // ぶどうの新芽/皮(神馬/川)、シャンパーニュの丘陵(給料)、英国の州名(襲名)、製法を変化(西方)、沿いの古城(湖上)、
        // 市場の嗜好(施行)、石灰岩の小石(恋し)、国内のチーズ(濃くない)、政令で定める(精霊)、最南の産地(災難)、
        // 朝霧が発生(あさぎり)、酒の神(上)、抹茶の特徴(待っちゃ)、広域を内包(高域)、春から夏(貼る)、川の中流(駐留)、
        // 中庸のヴォリューム(中葉)、ジンの原料/タイプ(陣)、との国境(国教)、香りの果汁/成分(香)、最小の栽培(宰相)、
        // Albariño はガリシア州(葉刈りし阿州)
        "黒海\t面": 3000, "黒海\t接": 3000, "黒海\t東": 3000, "黒海\tバルカン": 3000, "黒海\tより": 3000,
        "産地\t範囲": 3000, "産地\t酒米": 3000, "産地\t名前": 3000, "西部\t産地": 3000,
        "Howell Mountain\t山地": 3000, "ハウエル・マウンテン\t山地": 3000, "Mount Veeder\t山地": 3000, "マウント・ヴィーダー\t山地": 3000,
        "全体\t白": 3000, "リオハ\t白": 3000, "Albariño\t白": 3000, "アルバリーニョ\t白": 3000, "Godello\t白": 3000, "ゴデーリョ\t白": 3000,
        "合衆国\t東部": 3000, "白ワイン\t呼称": 3000, "北部\t県": 3000, "州\t県": 3000, "カタルーニャ州\t県": 3000,
        "州\t県名": 5000, "ピエモンテ州\t県名": 5000, "アオスタ\t渓谷": 3000, "国境\t接": 3000, "市\t緯度": 3000, "ボルドー市\t緯度": 3000,
        "非公式\t小地区": 5000, "島\t西岸": 3000, "コルシカ島\t西岸": 3000, "カバ\t主要": 3000,
        "英語\tテラス": 3000, "千\t丘": 3000, "棚\t天面": 3000, "国王\t政策": 3000, "温暖\t乾燥": 3000, "文化\t謳歌": 3000,
        "果皮\t厚": 3000, "仔牛\tカツレツ": 3000, "ぶどう\t新芽": 3000, "ぶどう\t皮": 3000, "シャンパーニュ\t丘陵": 3000,
        "英国\t州名": 3000, "製法\t変化": 3000, "沿い\t古城": 3000, "市場\t嗜好": 3000, "石灰岩\t小石": 3000, "国内\tチーズ": 3000,
        "政令\t定": 3000, "最南\t産地": 3000, "朝霧\t発生": 3000, "酒\t神": 2000, "と\t国境": 3000, "香り\t果汁": 2000, "香り\t成分": 2000,
        "抹茶\t特徴": 3000, "広域\t内包": 3000, "春\t夏": 3000, "川\t中流": 3000, "中庸\tヴォリューム": 3000,
        "ジン\t原料": 3000, "ジン\tタイプ": 3000, "Albariño\tガリシア": 3000, "最小\t栽培": 3000,
        // なんねんせい は seed で 何年生 を先頭にした(ユーザ報告 3715)。素材の話(難燃性の素材/難燃性が高い/難燃性に優れる)は 難燃性
        "難燃性\t素材": 3000, "難燃性\t材": 3000, "難燃性\t樹脂": 3000, "難燃性\t繊維": 3000, "難燃性\t塗料": 3000,
        "難燃性\t建材": 3000, "難燃性\t高": 3000, "難燃性\t優": 3000, "難燃性\t試験": 3000,
        // 小説の検査の『別の漢字』その1(4154)。名詞の取り違えを後ろの語で直す。皮/革+の+つなぎ/手袋(川のつなぎ)、鼻+の+頭、
        // 陽+の+光/暑さ、障子+の+外/前、白バイ/警備+の+警官(景観)、フェリー+の+船首(選手)、校庭、歓声+と+拍手(感性)、
        // 街灯+の+光(該当)、視界+の+右/左、歌詞+は+言葉(下賜)、全身+の+感覚(間隔)、貨物船+の+霧笛(無敵)、封/礼+を+し(風/例)、
        // 自信+に+満ちる(自身)、肩+に+片手/両手(方)
        "皮\tつなぎ": 3000, "皮\t手袋": 3000, "皮\tグラブ": 3000, "皮\tグローブ": 3000, "皮\t名刺": 3000, "皮\tジャンパー": 3000,
        "皮\tジャケット": 3000, "皮\tコート": 3000, "皮\tオートバイ": 3000, "皮\tブーツ": 3000, "皮\t財布": 3000, "皮\tベルト": 3000,
        "皮\tカバン": 3000, "皮\t鞄": 3000, "皮\tパンツ": 3000, "皮\tズボン": 3000, "皮\t靴": 3000, "皮\tスーツ": 3000,
        "革\tつなぎ": 3000, "革\t手袋": 3000, "革\tグラブ": 3000, "革\tグローブ": 3000, "革\t名刺": 3000, "革\tジャンパー": 3000,
        "革\tジャケット": 3000, "革\tコート": 3000, "革\tオートバイ": 3000, "革\tブーツ": 3000, "革\t財布": 3000, "革\tベルト": 3000,
        "革\tカバン": 3000, "革\t鞄": 3000, "革\tパンツ": 3000, "革\tズボン": 3000, "革\t靴": 3000, "革\tスーツ": 3000,
        "鼻\t頭": 3000, "彼\t鼻": 2000, "彼女\t鼻": 2000,
        "陽\t光": 3000, "陽\t暑さ": 3000, "陽\t強": 3000, "陽\t高": 3000, "陽\t明るさ": 3000,
        "障子\t外": 3000, "障子\t前": 3000, "障子\tむこう": 3000, "障子\t向こう": 3000, "障子\t両側": 3000, "障子\t隙間": 3000,
        "白バイ\t警官": 4000, "警備\t警官": 4000, "現場\t警官": 3000, "私服\t警官": 4000,
        "フェリー\t船首": 4000, "船\t船首": 4000, "ボート\t船首": 4000, "ヨット\t船首": 4000,
        "中学校\t校庭": 5000, "高校\t校庭": 5000, "夕方\t校庭": 3000,
        "歓声\t拍手": 3000, "街灯\t光": 3000, "視界\t右": 2500, "視界\t左": 2500, "視界\t両": 2500, "歌詞\t言葉": 3000,
        "全身\t感覚": 3000, "貨物船\t霧笛": 4000, "船\t霧笛": 3000, "封\tし": 3000, "礼\tし": 3000, "自信\t満ち": 3000,
        // 肩+から+外す(連語表の助詞は 1 字だけなので から はこちら)
        "肩\t片手": 3000, "肩\t両手": 3000, "肩\t脱臼": 3000, "肩\t外": 3000, "肩\tはず": 3000, "肩\tかか": 3000,
        // 『別の漢字』その2(4159)。丈+の+高い/長い(竹)、髪+に+ウエーブ/ポマード(神/紙)、試乗+を+させる(市場)、離陸+の+感覚(間隔)、
        // 葉+に+宿る(歯)、カーブ+に+進入(侵入)、防波堤/壁+の+端(橋)、人+を+呼ぶ(読む)、白バイ+を+追う(折る)、腰/太腿+が+張る(貼る)、
        // 胴+が+くびれる(銅)、ボールペン+の+字(地)、フェリー+は+出港(出向)
        "丈\t高": 3000, "丈\t低": 3000, "丈\t長": 3000, "丈\tなが": 3000, "丈\t短": 3000, "丈\tみじか": 3000,
        "髪\tウエーブ": 5000, "髪\tポマード": 3000, "髪\tポニー": 3000, "髪\tリーゼント": 3000, "髪\tパーマ": 3000, "髪\tカール": 3000,
        "試乗\tさせ": 5000, "試乗\t許": 5000, "離陸\t感覚": 3000, "感覚\t面積": 3000, "葉\t宿": 3000,
        "カーブ\t進入": 3000, "防波堤\t端": 3000, "壁\t端": 3000, "板壁\t端": 3000, "道\t端": 2000,
        "ぼく\t呼": 2000, "僕\t呼": 2000, "私\t呼": 2000, "彼\t呼": 2000, "彼女\t呼": 2000, "名前\t呼": 3000,
        "白バイ\t追": 3000, "パトカー\t追": 3000, "腰\t張": 3000, "太腿\t張": 3000, "ロープ\t張": 3000, "胴\tくびれ": 7000,
        "ボールペン\t字": 3000, "鉛筆\t字": 3000, "フェリー\t出港": 4000, "船\t出港": 3000,
        // 『別の漢字』その3(4163)。人工+の+湖(人口)、投書+の+ページ(当初)、泊まり+の+とき/シフト(止まり)、山道+に+入る(賛同)
        "人工\t湖": 3000, "投書\tページ": 3000, "泊まり\tとき": 2000, "泊まり\t時": 2000, "泊まり\tシフト": 3000, "山道\t入": 2000,
        // 『別の漢字』その4(4164)。前後の語で決める。坂+を+降りる(酒)、腹/胸+の+底(原)、旅+の+話(度)、光+の+輪(和)、麻+の+ロープ(朝)、
        // 呼吸+が+荒い、香水+の+かおり(降水)、体臭+が+残る(大衆)、ランプ+が+点灯(転倒)、学校+の+校歌(効果)、頭/首+を+振る(降る)、
        // 雨+に+濡れる(塗る)、お湯+に+沈める(鎮める)、週+に+一度(州)、正規+の+社員(世紀)、テーブル+の+隅(角)、左右+に+振れる、
        // 排気+と+騒音(廃棄)、腰+に+当てる(宛てる)、潮+が+満ちる(塩)、日+は+暮れる(火)、竹+の+皮(川)、喉の奥+の+熱い(厚い)。
        // 警官 の後ろに人の動作(降りる/負ける/からかう/飛び出す)が来れば 警官 を持ち上げる(景観 を下げる減点は、助詞の節点を共有する
        // 別の経路が残って効かなかったので 4180 で持ち上げる形に。日+は+暮れる も同じ)、白刃+を+握る(白人)
        "坂\t降": 3000, "坂\t下": 3000, "坂\t登": 3000, "坂\t上": 3000, "腹\t底": 3000, "胸\t底": 3000, "旅\t話": 3000,
        "体\t丸": 3000, "光\t輪": 5000, "麻\tロープ": 3000, "呼吸\t荒": 3000, "香水\tかおり": 3000, "香水\t香り": 3000, "体臭\t残": 3000,
        "ランプ\t点灯": 3000, "ライト\t点灯": 3000, "小学校\t校歌": 5000, "学校\t校歌": 3000, "中学校\t校歌": 3000, "高校\t校歌": 3000,
        "頭\t振": 3000, "首\t振": 3000, "雨\t濡": 3000, "湯\t沈": 3000, "お湯\t沈": 3000, "木戸\t外": 3000, "週\t一度": 3000,
        "正規\t社員": 3000, "テーブル\t隅": 3000, "詞\tつけ": 3000, "左右\t振": 3000, "排気\t騒音": 3000, "腰\t当": 3000, "潮\t満": 3000,
        "家\t数軒": 3000, "一軒\t建物": 3000, "日\t暮": 3000, "日\tくれ": 3000, "竹\t皮": 3000, "奥\t熱": 2000,
        "警官\t降り": 3000, "警官\t下り": 3000, "警官\t負け": 3000, "警官\tからか": 3000, "警官\t飛び": 3000, "警官\t追": 3000, "警官\t言っ": 5000,
        "白刃\t握": 3000, "白刃\t右手": 3000, "白刃\t一閃": 3000,
        // でまかせ/冗談/文句 など+を+言った/言って(でまかせをいった が 出任せを行った だった)。連語の表に入れると かな と決めてある
        // いう(冗談をいう/お礼をいう)まで 言う になったので、言っ の形だけ
        "でまかせ\t言っ": 3000, "出任せ\t言っ": 3000, "思ったまま\t言っ": 3000, "冗談\t言っ": 3000, "文句\t言っ": 3000, "悪口\t言っ": 3000,
        "皮肉\t言っ": 3000, "愚痴\t言っ": 3000, "お礼\t言っ": 3000, "礼\t言っ": 3000, "お世辞\t言っ": 3000, "本音\t言っ": 3000,
        "嘘\t言っ": 3000, "意見\t言っ": 3000, "感想\t言っ": 3000, "わがまま\t言っ": 3000, "まま\t言っ": 3000,
        // 胸/全身/階段 を先にした(降格の表)ので、建物+の+棟、前身+の+会社/組織、〜と+の+会談(首脳との会談。3937)は組で守る
        "ビル\t棟": 3000, "建物\t棟": 3000, "病院\t棟": 3000, "校舎\t棟": 3000, "と\t会談": 3000,
        "前身\t会社": 3000, "前身\t組織": 3000, "前身\t団体": 3000, "前身\t学校": 3000, "前身\t機関": 3000,
        // 問題+は+置く(もんだいはおくとして が 問題は億として になった。億+として は 十億として で使うので下げない。4158)
        "問題\t置": 3000,
        // 人+が+底(みんながそこをにゅうりょく が みんなが底を入力 だった。指示語の そこ。底+を+入力 の組は を の節点を そこ と共有して効かない。
        // 株価が底を打つ は人の語ではないので変わらない。4173、ユーザ報告)
        "みんな\t底": -4000, "皆\t底": -4000, "誰か\t底": -4000, "全員\t底": -4000, "利用者\t底": -4000, "ユーザー\t底": -4000,
        // 『別の漢字』その5(4180)。前後の語で正しい側を持ち上げる(誤った側を下げる減点は、助詞の節点を共有する別の経路が残って効かない)。
        // 社+に+帰る、一台+の+車/四輪/セリカ、手/体+を+離す、先生+の+剣/剣+を+止める、衣食+は+足りる、温泉/ひらけた+の+高原、片手+に+水筒、
        // 肺+の+気泡、時+を+過ぎる/字+に+曲げる、樹+が+鬱蒼、肩+を+湯、男/ぼく+の+視線、泊まり+が+ある、進行+を+書き取る、圭子+が+いない、
        // 灯台+の+煉瓦、坂+を+降りる、胴+が+くびれる、自己+の+形成、胸+を+押す、船名+が+読める、ミラー+で+警戒、背中+を+突く、電灯+の+設備、
        // 三枚+の+金属、製作+と+販売、テーブル+に+伏せる、意地+が+ある、車間+を+詰める、週+の+うち、有料+で+開放、右端+の+下方、
        // コンクリート+の+断崖、道+の+片側、ボックス+の+下部、裏+の+出店、ビル+の+火事、年+が+明ける、好感+の+持てる、路面+を+吹く、
        // 落葉+を+追う、調停+の+動き、スト+が+明ける、要領+を+得る、建材+を+下ろす
        "社\t帰": 3000, "一台\t車": 3000, "一台\t四輪": 3000, "一台\tセリカ": 3000, "一台\t来": 3000, "手\t離": 3000, "体\t離": 3000,
        "先生\t剣": 3000, "剣\t止め": 3000, "剣\tとめ": 3000, "衣食\t足り": 5000, "温泉\t高原": 3000, "片手\t水筒": 3000, "肺\t気泡": 3000,
        "時\t過ぎ": 3000, "時\tすぎ": 3000, "字\t曲げ": 3000, "樹\t鬱蒼": 3000, "樹\tうっそう": 3000, "肩\t湯": 3000, "男\t視線": 3000, "ぼく\t視線": 3000,
        "泊まり\tある": 3000, "進行\t書き": 3000, "圭子\tいない": 3000, "灯台\t煉瓦": 3000, "ベッド\t置": 3000, "中\t鎮め": -4000, "自由\t聞か": -4000, "坂\tおり": 3000, "胴\t縊れ": 3000, "自己\t形成": 3000, "陽ざし\t熱": 3000, "日差し\t熱": 2000, "内部\t洗われ": 4000, "陽\t照り": 5000, "木\t桟": 6000, "酔い\t回": 4000, "酔い\t廻": 4000, "叫び声\t挙げ": -4000, "声\t挙げ": -4000, "木\t山河": -4000, "ススキ\t生え": 3000, "すすき野\t得": -5000, "薄野\t得": -5000, "すすき野\t獲": -5000, "薄野\t獲": -5000,  // 4205 小説の検査(陽ざしの熱い、内部が洗われ、陽が照りつけ)
        "官庁\t回": 4000, "官庁\tまわ": 4000, "ヨット\t1席": -4000, "ヨット\t一席": -4000, "ビル\t1回": -4000, "ビル\t一回": -4000, "荷台\tオートバイ": -4000,  // 小説の検査 数字(4210)
        "誤認\t漁夫": -5000, "改軌\t延長": -5000, "会期\t延長": 4000, "マシーン\t降り": 3000, "オートバイ\t降り": 3000, "スカイライン\t降り": 3000, "セリカ\t降り": 3000,
        "一報\t割れ": -5000,
        "該当\t仲": -5000, "街灯\tなか": 3000, "街灯\t中": 3000, "レコード\t効い": -4000, "レコード\t聴い": 3000, "隅\t予備": -4000, "炭\t予備": 3000,
        "一帯\tなり": -4000, "一帯\tなっ": -4000, "木下\t留め": -5000,
        // 小説の検査 別の切り方・別の漢字・カタカナ等の割り込み(4210)
        "ビル\t一介": -5000, "ビル\t1階": 3000, "ビル\t一階": 3000, "髪\tカット": 5000,
        "山道\tこなし": 4000, "賛同\t熟し": -5000, "葉\t鼻": -4000, "量\t頬": -5000, "両\t頬": 4000,
        "感性\tとも": -3000, "歓声\tとも": 3000, "歓声\t共": 3000, "無敵\tとも": -3000, "霧笛\tとも": 3000, "霧笛\t共": 3000, "状態\t倒": -4000, "上体\t倒": 3000,
        "木\t何本": 3000, "校庭\t向こう": 3000, "東大\t体": -4000, "灯台\t体": 3000,
        "ハンドル\t裂け": -5000, "急ハンドル\t裂け": -5000, "ハンドル\t避け": 3000, "急ハンドル\t避け": 3000, "小川\t折": -4000, "小川\t追": 3000, "うち\t一代": -4000,
        "高速\t大槻": -4000, "高速\t大月": 3000, "鐘\t掛": -5000, "鐘\tかか": -5000, "金\tかか": 3000,
        "スズカ\tサーキット": -4000, "鈴鹿\tサーキット": 3000, "木下\t止め": -5000, "木下\tとめ": -5000, "マシーン\t押さえ": 3000, "マシーン\t抑え": -3000,
        "掌\t抑え": -3000, "掌\t押さえ": 3000, "路面\t並行": -3000, "路面\t平行": 3000, "体\t逸ら": -4000, "体\t反ら": 3000, "景観\t言": -5000, "警官\t言": 3000,
        "一代\t四輪": -5000, "声\t行っ": -4000, "声\t言っ": 3000, "効用\t濃い": -5000, "紅葉\t濃い": 3000,
        "露呈\t公判": -6000, "路程\t後半": 4000, "透明\t疾": -5000, "東名\t走": 4000, "日\t挿し": -5000, "陽\t挿し": -5000, "日\t差し": 3000,
        "該当\t白い": -4000, "該当\t光": -5000, "該当\tあかり": -5000, "該当\t明かり": -5000, "該当\tなか": -4000,
        "街灯\t明かり": 3000, "街灯\tあかり": 3000, "街灯\t白い": 3000, "公開\tしない": -3000, "後悔\tしない": 4000,
        "胸\t押": 3000, "船名\t読め": 3000, "ミラー\t警戒": 3000, "背中\t突い": 3000, "電灯\t設備": 3000, "三枚\t金属": 3000, "製作\t販売": 3000,
        "テーブル\t伏せ": 3000, "意地\tある": 3000, "意地\tあっ": 3000, "車間\t詰め": 3000, "車間\tつめ": 3000, "週\tうち": 3000,
        "有料\t開放": 3000, "右端\t下方": 3000, "コンクリート\t断崖": 3000, "道\t片側": 3000, "ボックス\t下部": 3000, "裏\t出店": 3000,
        // 食べ物・物+が/は+傷む(りんごがいたんだ が りんごが痛んだ だった。4186、ユーザ指定)
        "鯖\t傷ん": 5000, "サバ\t傷ん": 5000, "魚\t傷ん": 5000, "肉\t傷ん": 5000, "野菜\t傷ん": 5000, "果物\t傷ん": 5000,
        "りんご\t傷ん": 5000, "リンゴ\t傷ん": 5000, "林檎\t傷ん": 5000, "みかん\t傷ん": 5000, "バナナ\t傷ん": 5000, "桃\t傷ん": 5000,
        "卵\t傷ん": 5000, "牛乳\t傷ん": 5000, "食べ物\t傷ん": 5000, "食材\t傷ん": 5000, "髪\t傷ん": 5000, "床\t傷ん": 5000,
        "畳\t傷ん": 5000, "屋根\t傷ん": 5000, "壁\t傷ん": 5000, "柱\t傷ん": 5000, "豆腐\t傷ん": 5000, "刺身\t傷ん": 5000, "弁当\t傷ん": 5000,
        // 体の部位+が+痛む(いたんだ の seed を文の中で下げたので、こころがいたんだ が 心がいたんだ に戻らないように。4186)
        "心\t痛ん": 5000, "足\t痛ん": 5000, "頭\t痛ん": 5000, "腰\t痛ん": 5000, "歯\t痛ん": 5000, "腹\t痛ん": 5000, "傷\t痛ん": 5000,
        "膝\t痛ん": 5000, "肩\t痛ん": 5000, "目\t痛ん": 5000, "喉\t痛ん": 5000, "背中\t痛ん": 5000, "胃\t痛ん": 5000, "関節\t痛ん": 5000,
        "指\t痛ん": 5000, "腕\t痛ん": 5000, "首\t痛ん": 5000, "耳\t痛ん": 5000,
        // 夜+が+明け(よがあけた が 世が開けた だった。4186)
        "夜\t明け": 7000,
        // 小説の検査 その7(4188)。木+と+木(樹と樹のあいだ)、岩+で+打ち(家)、裏+へ+行き、伊豆+も+紅葉
        "ギア\t一速": 6000, "一速\t加速": 5000, "ギア\t二速": 6000, "加速\t二速": 5000,  // ギアを一速に/一速から加速/ギアは二速のまま(4189)
        // 小説の検査 その8(4190)。オイル/液+の+減り、シャドウ+に+不利(車道に降り)、腰/荷物+を+下ろし、サラダ+の+大盛り、目+を+補足(細くした)、山+の+中腹
        "オイル\t減り": 5000, "液\t減り": 5000, "シャドウ\t不利": -5000, "車道\t降り": 5000, "腰\t下ろ": 5000, "荷物\t下ろ": 5000,
        "サラダ\t大盛り": 5000, "目\t補足": -6000, "山\t中腹": 5000,
        // 積み上げた塀、ブレーキ+が/だって+利く、ギター+を+弾き、驚き+とも+歓声、髪+を+乾かし、慣性+を+利用、樹/木+が+鬱蒼、休職+より+退職
        "ブレーキ\t聞く": -5000, "ブレーキ\t利く": 5000, "ギター\t引": -5000, "ギター\t弾": 5000, "驚き\t感性": -5000, "驚き\t歓声": 5000,
        "神\t乾か": -5000, "髪\t乾か": 5000, "完成\t利用": -4000, "慣性\t利用": 4000, "気\t鬱蒼": -5000, "木\t鬱蒼": 5000, "気\t何本": -5000,
        "給食\t退職": -5000, "休職\t退職": 5000,
        // 校庭+に+円、校庭+の+向こう、後方+で+立て続け、クリーム+が+厚く、違和感+の+総体、障子+を+嵌め、上体+を+ねじり、人工+の+湖水
        "工程\t円": -5000, "校庭\t円": 4000, "工程\t向こう": -5000, "工法\t立て続け": -5000, "クリーム\t熱く": -4000, "クリーム\t厚く": 4000,
        "違和感\t相対": -5000, "商事\t嵌め": -5000, "障子\t嵌め": 5000, "状態\tねじ": -5000, "状態\t捩": -5000, "状態\t傾": -5000,
        "上体\tねじ": 5000, "上体\t捩": 5000, "人口\t湖": -5000,
        // バンパー+を+触れ、スト+が+明け、校歌+を+作曲、コーヒー+に+沈め、葉+が+緑、白刃+が/を、手+を+離し、水+が+漏り、陽/日+が+射し、山道+を+こなし、路程+の+後半
        "バンパー\t降れ": -5000, "スト\t開け": -5000, "効果\t作曲": -5000, "校歌\t作曲": 5000, "コーヒー\t鎮め": -5000, "歯\t緑": -5000,
        "白人\t一閃": -5000, "白人\tぶん回": -5000, "手\t話し": -5000, "水\t森": -5000, "日\t指し": -5000, "日\t射し": 5000, "陽\t射し": 5000,
        "火\t受け": -4000, "賛同\tこなし": -5000, "露呈\t後半": -5000, "透明\t下り": -5000, "透明\t降り": -5000, "透明\t走": -5000, "東名\t降り": 5000,
        "黒川\tつなぎ": -5000, "該当\t中": -5000, "水銀灯\t街頭": -5000, "日\t溶鋼": -5000, "日\t要綱": -5000, "日\t要項": -5000, "日\t陽光": 3000,
        "腰\t下し": -5000, "先\t就く": -5000, "水\t漏": 4000,
        "グリーン\t天界": -5000, "三角形\t車軌": -5000, "名士\t押し": -5000, "県道\tお出来": -5000, "剣道\tお出来": 4000, "暴走\t棒": -5000, "急ハンドル\t酒": -5000,
        "原\t減": -6000, "胎\t減": -6000, "肚\t減": -6000,  // はらがへった が 原が減った も出ていた(4192)
        "上体\t傾": 5000, "上体\tかし": 5000, "名刺\t押": 4000, "急ハンドル\t避": 5000, "ギアボックス\t下部": 5000, "目\t細": 4000, "木目\t細": 5000, "肌理\t細": 5000,  // 小説の検査 その11・その12(4193)
        "塩\t胡椒": 5000, "塩\tコショウ": 4000,  // しおとこしょう が し男生 だった(4195)
        "かき揚げ\t食": 5000, "掻き揚げ\t食": 4000, "書き上げ\t食": -6000, "書き上げ\t喰": -6000, "紙\t書き上げ": -5000, "神\t書き上げ": -5000,  // かきあげをたべた が 書き上げを食べた だった(4191)
        "髪\t掻き上げ": 6000, "髪\tかき上げ": 6000, "前髪\t掻き上げ": 6000, "前髪\tかき上げ": 6000, "片手\t掻き上げ": 5000, "片手\tかき上げ": 5000,  // 髪をかきあげ が 紙を書上 だった(4189)
        "木\t木": 5000, "岩\t打": 5000, "裏\t行": 5000, "伊豆\t紅葉": 5000, "三昧\t簾": -5000, "三昧\tすだれ": -5000, "足\t竦": 5000, "脚\t竦": 5000, "音\t詩": -5000, "音\t市": -5000,
        "ビル\t火事": 3000, "年\t明け": 7000, "好感\t持て": 3000, "路面\t吹": 3000, "落葉\t追": 3000, "調停\t動き": 3000, "スト\t明け": 3000,
        "要領\t得": 3000, "建材\tおろ": 3000, "建材\t下ろ": 3000,
        // 『別の漢字』その6(4182)。3000 では の+和 のような安い bigram(の→和)に届かないので 5000(光+の+輪 などその4 の組も上げた)。
        // 青天+の+霹靂、葉+や+花、気泡+から+血管/血管+の+血、年+の+夏(都市)、要領+は+分かる(容量)、自信+は+ある(自身)、
        // ぼく/彼女+の+肩(形/方)、厳重+に+封(風)、くるくる+と+舞う(待つ)、膝+の+閉じる(綴じる)、首+の+立て方(建て方)、
        // 蚊+が+いる(課)、ここ+へ+着く(付く)、星+から+来た(着た)、ずしり+と+重い(思い)、交番+の+爆破(降板)、濡れ縁+に+立つ(経つ)、
        // 減速+を+完了(原則)、詩+の+文句(市)、何本+の+廊下(老化)
        "青天\t霹靂": 5000, "葉\t花": 5000, "気泡\t血管": 5000, "血管\t血": 5000, "年\t夏": 5000, "要領\t分か": 5000, "要領\tわか": 5000,
        "自信\tある": 5000, "自信\tあっ": 5000, "ぼく\t肩": 5000, "僕\t肩": 5000, "私\t肩": 5000, "彼\t肩": 5000, "彼女\t肩": 5000, "君\t肩": 5000,
        "厳重\t封": 5000, "くるくる\t舞": 5000, "膝\t閉じ": 5000, "首\t立て": 5000, "蚊\tい": 5000, "ここ\t着く": 5000, "ここ\t着い": 5000, "星\t来": 5000,
        "ずしり\t重": 5000, "交番\t爆破": 5000, "濡れ縁\t立": 5000, "減速\t完了": 5000, "詩\t文句": 5000, "何本\t廊下": 5000, "何本も\t廊下": 5000, "何人も\t警官": 5000,
        // 老化+が+進む(廊下 を下げても 老化が進む は残す。3880)
        "老化\t進": 3000,
    ]
    // 連語の後段は表層の前方一致で引く(解けて/解けてきます 等の活用派生ノードにも効かせる。2739)
    // 後段は丁寧接頭辞 お/ご を剥がした表層でも照合する(春慶塗の お箸。2809)
    // prevPrev 表層でまとめた形(3038)。遷移ごとに表を全走査+split していたのを O(1) の引きに
    static let multiClauseAcrossNoCollocationBonusesByPrevPrev: [String: [(prefix: String, bonus: Int)]] = {
        var byPrevPrev: [String: [(prefix: String, bonus: Int)]] = [:]
        for (key, bonus) in multiClauseAcrossNoCollocationBonuses {
            let parts = key.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { continue }
            byPrevPrev[String(parts[0]), default: []].append((String(parts[1]), bonus))
        }
        // 目的語+同音動詞の連語表の 名詞の表記→動詞の頭 も同じ引きに合流する(名詞側の取り違えを防ぐ。3777)
        for entries in multiClauseObjectVerbCollocations.values {
            for entry in entries where entry.nounBonus > 0 {
                for noun in entry.nouns {
                    for head in entry.heads where !(byPrevPrev[noun]?.contains { $0.prefix == head && $0.bonus >= entry.nounBonus } ?? false) {
                        byPrevPrev[noun, default: []].append((head, entry.nounBonus))
                    }
                }
            }
        }
        return byPrevPrev
    }()

    static func acrossParticleCollocationBonus(prevPrev: String, surface: String) -> Int? {
        guard let entries = multiClauseAcrossNoCollocationBonusesByPrevPrev[prevPrev] else {
            return nil
        }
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
    // 普段の文(来たから帰る/正解は二つ)は変わらない。3736 の 正解\tX の組(multiClauseAcrossNoCollocationBonuses)を型にしたもの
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
    static let multiClauseSeedOrderVariantKanaLeadReadings: Set<String> = ["かかる", "さとう", "いない", "いまだ", "さすが", "たいして", "いそう", "とか", "えー", "うーむ", "あとあと", "たとえて", "であっても", "すみません", "おしい", "みずみずしさ", "みずみずしい", "おすすめ", "かけないで", "こつ", "なくし", "にんにく", "やめとけ", "にんじん", "やめる", "こなす", "こなした", "こなして", "こなし", "できて", "できた", "できる", "いる"]  // いる(3994、ユーザ指定: いるのは の 2 番め以降も seed の 居る→要る→煎る→炒る の順に。かな先頭にしたら 射る が 要る より前に出た)、こなす(3661)、やめとけ/にんじん(3638。にんじん は 任じん を 人参 の後ろに)、やめる(3639)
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
    static let multiClauseSeedOrderVariantStrictReadings: Set<String> = ["いっしゅう", "いちょうのき", "いない", "たとえて", "おしい", "みずみずしさ", "みずみずしい", "へり", "おすすめ", "かけないで", "こつ", "とった", "しめ"]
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
    // bigram 未観測ペアの補完。LM に両方の観測が無いと unigram 差だけで決まり、
    // Wikipedia の頻度がそのまま出る(やわらかくてのうこう→柔らかくて農耕: 農耕5874 <
    // 濃厚6427)。文として成立しない組み合わせを避けるため、正しいペアに割引を与える。
    // 値は bigram コストからの減算。同読みの対抗馬との unigram 差を跨げる幅にする(2564)
    static let multiClauseBigramPairBonuses: [String: Int] = [
        // 数+年 を割った形(昭和さん年の夏/さん年前/に年ぶり だった。4250)
        "さん\t年": -4000, "サン\t年": -4000, "に\t年": -4000,
        // 大好き+すぎる(ダイス来すぎて だった。4250)
        "大好き\tすぎ": 5000, "大好き\tすぎて": 5000, "大好き\tすぎる": 5000, "大好き\tすぎた": 5000,
        // 初めて+見る(はじめてみる/はじめてみるな が 始めてみる だけで 初めて見る が無かった。3850、ユーザ指定)
        // 幅は、を の後ろ(仕事を始めてみる)で 始めてみる を抜かない値(2200 では 仕事を初めて見る になった)
        "初めて\t見る": 1500, "初めて\t見るな": 1500,
        // どういう+意図(どういういとで が どういう糸で だった。こういう/そういう/何の は LM の組で 意図 が先。4248、ユーザ指定)。
        // どんな も 意図 を先に(4249、ユーザ指定: 頻度の高いほうを先頭に。BCCWJ は 意図 3,071、糸 2,699、LM の語の値段も 意図 が安い。
        // どんな との組は LM に無い)。どんないとでぬう は連語の表の 糸+で+縫う(4248)で どんな糸で縫う のまま
        "どういう\t意図": 2500, "どんな\t意図": 2500,
        // 〜に事欠く(かねにことかく が 兼ねにこと描く、しょくりょうにもことかくありさま が 食糧にもこと描く有様 だった。
        // 辞書形の 事欠く は 7,792 で こと+書く より高い。4218)
        "に\t事欠く": 3000, "にも\t事欠く": 3000, "には\t事欠く": 3000,
        // が+飛ぶ(とりがとぶ が 鳥が跳ぶ、ひこうきがとぶ が 飛行機が跳ぶ だった。飛ぶ は 跳ぶ より 693 安いのに、文末への
        // つながりで 17 負けていた。蛍の光 の指定で見つけた。4235)
        "が\t飛ぶ": 300,
        // を+疲れる は立てない(疲れる は自動詞。辞書形の 疲れる を上げたので(multiClauseThinNounBonusesByReading)、
        // せなかをつかれる/ふいをつかれる が 背中を疲れる にならないよう を の後ろは 突かれる に戻す。4239)
        "を\t疲れる": -4500,
        // 食材+はさみ焼き(れんこんはさみやき が 蓮根波佐見焼、なすはさみやき が 成す波佐見焼 だった。の を挟む形は
        // multiClauseAcrossNoCollocationBonuses の同じ食材の組。登録語の 波佐見焼 は はさみ焼き より 2000 安い。4240、ユーザ報告)
        "蓮根\tはさみ焼き": 3500, "蓮根\t挟み焼き": 3500, "れんこん\tはさみ焼き": 3500, "れんこん\t挟み焼き": 3500, "レンコン\tはさみ焼き": 3500, "レンコン\t挟み焼き": 3500,
        "ナス\tはさみ焼き": 3500, "ナス\t挟み焼き": 3500, "なす\tはさみ焼き": 3500, "なす\t挟み焼き": 3500, "茄子\tはさみ焼き": 3500, "茄子\t挟み焼き": 3500,
        "ピーマン\tはさみ焼き": 3500, "ピーマン\t挟み焼き": 3500, "椎茸\tはさみ焼き": 3500, "椎茸\t挟み焼き": 3500, "しいたけ\tはさみ焼き": 3500, "しいたけ\t挟み焼き": 3500,
        "シイタケ\tはさみ焼き": 3500, "シイタケ\t挟み焼き": 3500, "豆腐\tはさみ焼き": 3500, "豆腐\t挟み焼き": 3500, "大根\tはさみ焼き": 3500, "大根\t挟み焼き": 3500,
        "長芋\tはさみ焼き": 3500, "長芋\t挟み焼き": 3500, "鶏肉\tはさみ焼き": 3500, "鶏肉\t挟み焼き": 3500, "ささみ\tはさみ焼き": 3500, "ささみ\t挟み焼き": 3500,
        "肉\tはさみ焼き": 3500, "肉\t挟み焼き": 3500, "豚肉\tはさみ焼き": 3500, "豚肉\t挟み焼き": 3500, "ひき肉\tはさみ焼き": 3500, "ひき肉\t挟み焼き": 3500,
        "挽肉\tはさみ焼き": 3500, "挽肉\t挟み焼き": 3500, "はんぺん\tはさみ焼き": 3500, "はんぺん\t挟み焼き": 3500, "油揚げ\tはさみ焼き": 3500, "油揚げ\t挟み焼き": 3500,
        "厚揚げ\tはさみ焼き": 3500, "厚揚げ\t挟み焼き": 3500, "チーズ\tはさみ焼き": 3500, "チーズ\t挟み焼き": 3500, "大葉\tはさみ焼き": 3500, "大葉\t挟み焼き": 3500,
        "明太子\tはさみ焼き": 3500, "明太子\t挟み焼き": 3500, "かぼちゃ\tはさみ焼き": 3500, "かぼちゃ\t挟み焼き": 3500, "ズッキーニ\tはさみ焼き": 3500, "ズッキーニ\t挟み焼き": 3500,
        "海老\tはさみ焼き": 3500, "海老\t挟み焼き": 3500, "エビ\tはさみ焼き": 3500, "エビ\t挟み焼き": 3500, "玉ねぎ\tはさみ焼き": 3500, "玉ねぎ\t挟み焼き": 3500,
        // 数+番(さんばん が 三版、よんばんに が 四版に、ろくばん が 六版、きゅうばん が 九版 だった。数の直後の 版 は はん/ぱん と読み
        // (第三版=だいさんはん)、ばん と読むのは 番。LM は 三→版 2650 < 三→番 2702、六→版 1782 < 六→番 2629、九→版 1863 < 九→番 2716。
        // 番 の読みは ばん だけなので、番 を上げても さんはん の 三版 は動かない。文末と に へのつながりも 版 のほうが安いので、
        // 組の差より大きく上げる。4239 の確認で見つけた。4240)
        "二\t番": 1500, "三\t番": 1500, "四\t番": 1500, "五\t番": 2500, "六\t番": 2300, "七\t番": 1500, "九\t番": 2300,
        // 子+善鸞(しんらんのこぜんらん。ぜんらん の先頭を 全卵 にしたので組で守る。の/と を挟む形は 親鸞\t善鸞)
        "子\t善鸞": 3000,
        // 御+やつ は無い(きょうのおやつ が 今日の御やつ、さんじのおやつ が 3時の御やつ だった。かな の おやつ に 39 勝っていた。時刻の確認で見つけた)
        "御\tやつ": -3000,
        // かなで打った 2次/二次/3次/三次+名詞(にじしけん が 虹試験、にじたいさくが が 虹対策が、にじひがい が 虹被害 だった。数+次 の合成は
        // 定額 7200 で 虹 6418 より高い。数+次 の直後の名詞を一律に上げると さんじかんちかく(3時間近く)が 3次完治書く になったので、
        // 続く語を名指しする。4240、ユーザ指定: 2次試験/2次対策/二次被害 は出したい)
        "2次\t試験": 1500, "2次\t対策": 1500, "2次\t被害": 1500, "2次\t災害": 1500, "2次\t関数": 1500, "2次\t方程式": 1500, "2次\t募集": 1500, "2次\t選考": 1500, "2次\t審査": 1500, "2次\t面接": 1500, "2次\t予選": 1500, "2次\t感染": 1500, "2次\t利用": 1500, "2次\t創作": 1500, "2次\t電池": 1500, "2次\t産業": 1500, "2次\t請求": 1500, "2次\t加工": 1500, "2次\t情報": 1500, "2次\t資料": 1500, "2次\t評価": 1500, "2次\t検査": 1500, "2次\t検定": 1500, "2次\t避難": 1500, "2次\t曲線": 1500, "2次\t救命": 1500, "2次\t使用": 1500, "2次\t出願": 1500, "2次\t試": 1500, "2次\t会": 1500,
        "二次\t試験": 1500, "二次\t対策": 1500, "二次\t被害": 1500, "二次\t災害": 1500, "二次\t関数": 1500, "二次\t方程式": 1500, "二次\t募集": 1500, "二次\t選考": 1500, "二次\t審査": 1500, "二次\t面接": 1500, "二次\t予選": 1500, "二次\t感染": 1500, "二次\t利用": 1500, "二次\t創作": 1500, "二次\t電池": 1500, "二次\t産業": 1500, "二次\t請求": 1500, "二次\t加工": 1500, "二次\t情報": 1500, "二次\t資料": 1500, "二次\t評価": 1500, "二次\t検査": 1500, "二次\t検定": 1500, "二次\t避難": 1500, "二次\t曲線": 1500, "二次\t救命": 1500, "二次\t使用": 1500, "二次\t出願": 1500, "二次\t試": 1500, "二次\t会": 1500,
        "3次\t試験": 1500, "3次\t関数": 1500, "3次\t方程式": 1500, "3次\t募集": 1500, "3次\t選考": 1500, "3次\t審査": 1500, "3次\t面接": 1500, "3次\t予選": 1500, "3次\t産業": 1500, "3次\t曲線": 1500, "3次\t救急": 1500, "3次\t会": 1500,
        "三次\t試験": 1500, "三次\t関数": 1500, "三次\t方程式": 1500, "三次\t募集": 1500, "三次\t選考": 1500, "三次\t審査": 1500, "三次\t面接": 1500, "三次\t予選": 1500, "三次\t産業": 1500, "三次\t曲線": 1500, "三次\t救急": 1500, "三次\t会": 1500,
        // に+妥当(ひじょうにだとう が 非常にだとう だった。活用で作った かな の だとう が に の直後の定額 5000 で、に→妥当 より 643 安い)
        "に\t妥当": 1000,
        // 文頭の 打倒(だとうじみんとう は 打倒自民党。妥当 を 400 上げた(multiClauseThinNounBonusesByReading)ので、文頭は 打倒 に戻す)
        "<BOS>\t打倒": 500,
        // かなの うち+と/を/が/へ(うちとちがうな が 家と違うな、うちをでる が 家を出る、うちがいい が 家がいい だった。語だけの うち は
        // かな が先頭(seed)で、うちの/うちに/うちは/うちで/うちも/うちから も かな。LM に うち→と/を/へ の組が無く、うち→が 3676 は
        // 家→が 1702 より高い。4240、ユーザ報告)
        "うち\tと": 2500, "うち\tを": 2500, "うち\tが": 1600, "うち\tへ": 2500,
        // 接続助詞の て の直後に 格助詞 で/が/を/に は来ない(すでにてでいれて が すでに+て+で+入れて で、手で入れて にならなかった。
        // 文頭の てでいれて は 文頭の裸の助詞の減点で 手 が勝つが、副詞の後ろ(すでに/ちゃんと/いつも/ぜんぶ)では かな の て が安い。
        // すでにてにいれた/すでにてがとどく も同じ。ては/ても/ての は正しい形なので入れない。4214、ユーザ報告)
        "て\tで": -4000, "て\tが": -4000, "て\tを": -4000, "て\tに": -4000,
        // 命令形(うて=打て/撃て/伐て)の直後の で も同じ(もうてでいれて が も+伐て+で+入れて だった。4214)
        "伐て\tで": -4000, "打て\tで": -4000, "撃て\tで": -4000, "討て\tで": -4000, "搏て\tで": -4000,
        // にて(格助詞)の直後の で も同じ(さきにてでいれて が 先+にて+で+入れて)。もう+手 は も+うて(命令形)に割れるので 手 を上げる
        "にて\tで": -4000, "もう\t手": 3000,
        // 形容動詞+な の後ろの 1 字の ひ は 日(すてきなひだ/しずかなひだ/きれいなひだ が すてきな非だ/静かな非だ だった。
        // な→非 の bigram が な→日 より安い。非 を下げると 飛田(地名の 1 語)が出たので 日 にも加点。4074、ユーザ指定)
        "な\t非": -1500, "な\t日": 1500,
        // 〜も+し(する)(いままでもしましたか が 今まで燃しましたか だった。も→し のかなが高く、今まで+も+し+まし+た+か が
        // 負けた。4074、ユーザ指定)。上げすぎると 雨もしとしと が 雨もし都市と になる
        "も\tし": 1500,
        // よく使う言い回しの一括チェック(4094): 形容詞+荷物/靴、連用形+次第、来た+のに
        "大きい\t荷物": 3000, "重い\t荷物": 3000, "軽い\t荷物": 3000, "多い\t荷物": 3000, "小さい\t荷物": 3000,
        "軽い\t靴": 3000, "来た\tのに": 3000,
        "分かり\t次第": 3000, "届き\t次第": 3000, "着き\t次第": 3000, "終わり\t次第": 3000, "決まり\t次第": 3000, "入り\t次第": 3000,
        // 忙しい+よう(おいそがしいようでしたら が お磯が強いようでしたら だった。4092、ユーザ指定)
        "忙しい\tよう": 3000,
        // 下取り+助詞(したどりに が した鳥に/し辿りに だった。4092、ユーザ指定)
        "下取り\tに": 3000, "下取り\tで": 3000, "下取り\tを": 3000, "下取り\tは": 3000, "下取り\tが": 3000, "下取り\tの": 3000, "下取り\tも": 3000,
        // でしょう+か(えいきょうでしょうか/だいじょうぶでしょうか が 影響で消化/大丈夫で消化 だった。4090、ユーザ報告)
        "でしょう\tか": 2500,
        // 文末の よねえ/よねぇ(よね を伸ばした形)。わかりにくいよねえ が 分かりに悔いよねえ だった(よね+え は文末の点で負けていた。4089、ユーザ報告)
        "よね\tえ": 3000, "よね\tぇ": 3000,
        // 初めて+見た(はじめてみた/はじめてみたとき も 始めてみた だけだった。見た は活用で作る語で組の値段が高いので幅が大きい。
        // 仕事を始めてみた は そのまま。3851、ユーザ指定)
        "初めて\t見た": 5400,
        // 学年一/クラス一(いちばんの意味の 一)。位置 の加点(いち 1500。4009)で 学年位置 になるのを戻す。クラス位置 は前からだった
        "学年\t一": 2500, "クラス\t一": 2500,
        // なん+だい(どうなんだい が どう何台 だった。かなの なんだい の語が無く、なん+だい は 何台/難題 に負けていた。3851、ユーザ指定)
        "なん\tだい": 7000,
        // 禁止+令(がめいきんしれい は ガメイ禁止令。ワイン用語優先で きんし が 菌糸 に寄ると、菌糸+例 との差が 860 しか
        // なく、実機で ガメイ菌糸例 が先頭になることがあった。3853、ユーザ指定)
        "禁止\t令": 2000,
        // 文の頭のかなの ら+句点/区点 は言わない(らくてん が ら句点、らくてんでかう が ら句点で買う。misc 登録の 句点 が安く、
        // 楽天 に 600 勝っていた。3865、ユーザ指定)
        "ら\t句点": -6000, "ら\t区点": -6000,
        // に/へ/まで+行ってた(いってた は seed で 言ってた が先。行き先の助詞の後ろは 行ってた。学校に行ってた/東京へ行ってた。
        // 3852、ユーザ指定: 行く か 言う か決められない場面だけ 言ってた)
        "に\t行ってた": 2500, "へ\t行ってた": 3000, "まで\t行ってた": 3000,
        // どう+なん…(どうなんだろう が 同なんだろう、くらべてどうなんだろう が 比べて銅なんだろう だった。3850、ユーザ指定)
        "どう\tなんだろう": 2500, "どう\tなんだろ": 2500, "どう\tなんでしょう": 2500, "どう\tなんでしょ": 2500,
        "どう\tなんですか": 2500, "どう\tなんです": 2500, "どう\tなん": 2500, "どう\tなんだ": 2500,
        // 隠れ+が は言わない(きほんてきにかくれが が 基本的に隠れが、やまにかくれが が 山に隠れが。に の後ろの 隠れ+が が
        // 隠れ家 に 356 勝っていた。動詞の連用形に格助詞の が は付かない。隠れがち は がち の語で別。3924、ユーザ指定)
        "隠れ\tが": -3000,
        // どんだけ+は は言わない(どんだけはやく が どんだけは約 だった。どんだけ は副詞で、話題の は を取らない。
        // どんだけ は LM に無い登録語で、後ろの 早く に組の値が無く、は+約 の経路が 早く に勝っていた。ユーザ報告 2026-11-30)
        "どんだけ\tは": -3000,
        // かなの し+目 は言わない(しめのらーめん が し目のラーメン、しめのあいさつ が し目の挨拶 だった。文の頭のかなの し が 2737 と安く、
        // し→目 +4678 → の が 8121 で、締め→の 9320 に 1199 勝っていた。動詞の連用形に付く 目 は 見た目/結び目 のように 1 語で引ける。
        // 2026-11-30)
        "し\t目": -3000,
        // 冷たい+もの(つめたいもの が 詰めたいもの だった。LM の 冷たい→もの 3023 が、活用で作る 詰めたい→もの 1591 より
        // 高かった。幅は文の頭で 1084 差を越え、に/を の後ろ(箱に詰めたいもの。2307 差)は越えない値。ユーザ報告 2026-11-30)
        "冷たい\tもの": 1700,
        // 冷たい+人(つめたいひと も 詰めたい人 だった。冷たい→人 +3999 対 詰めたい→人 +2372 で、文の頭は 1279 差、
        // に の後ろ(椅子に詰めたい人)は 2502 差。調べていて見つけた同じ型の崩れ。2026-11-30)
        "冷たい\t人": 1900,
        // だけ+安い(これだけやすい/きょうだけやすい が かなの やすい。動詞に付く 〜やすい のかなが、助詞 だけ の後ろでも先だった。
        // 3942、ユーザ指定)
        "だけ\t安い": 4000, "だけ\t安く": 4000, "だけ\t安かった": 4000,
        // 〜厳禁 の決まった組(どそくげんきん が 土足現金、かきげんきん が 火器現金 だった。げんきん は 現金 が先。3941)。
        // 名詞の直後の 厳禁 を一律に上げると 手持ち現金/売上現金 まで 厳禁 になるので、組を名指しする。
        // デバッグ版では ワイン用語優先 の表の 厳禁(語彙にあるため)が先頭だったが、表から外した
        "土足\t厳禁": 3000, "火気\t厳禁": 4500, "飲食\t厳禁": 3000, "撮影\t厳禁": 3000, "喫煙\t厳禁": 3000, "駐車\t厳禁": 4500,
        "私語\t厳禁": 3000, "遅刻\t厳禁": 3000, "転載\t厳禁": 3000, "立入\t厳禁": 3000, "立ち入り\t厳禁": 3000, "持込\t厳禁": 3000,
        "持ち込み\t厳禁": 3000, "水濡れ\t厳禁": 3000, "横積み\t厳禁": 3000, "下積み\t厳禁": 3000, "天地無用\t厳禁": 3000,
        "飲酒\t厳禁": 3000, "投げ込み\t厳禁": 3000, "触れる\t厳禁": 3000, "無断\t厳禁": 3000, "口外\t厳禁": 3000, "他言\t厳禁": 3000,
        // 割り+だけ(そーだわりだけ が ソーダ割竹。1 語の 割竹(わりだけ)が 割り+だけ に 3200 勝っていた。水割りだけ は
        // 水割り が 1 語なので前から正しい。3929、ユーザ指定)
        "割り\tだけ": 4000,
        // を+やく は 焼く(魚を焼く/ナスを焼く/パイを焼く が 〜を約 だった。約 は後ろに数が要る語で を の直後の句末には来ない。3806)
        "を\t焼く": 1500,
        // ぶどう+果房(収穫したぶどう果房を が ブドウ科+棒を だった。果房 は ぶどう と強く結びつく語。3809、ユーザ指摘)。
        // ぶどう\t果房 は下にある(3000 では ワイン用語優先の ブドウ科+棒 に届かず 5000 に)
        "ブドウ\t果房": 5000, "葡萄\t果房": 5000,
        // 並列の や+房(新梢や房の管理 が 新梢+八房(やふさ。固有名)の管理 だった。3809、ユーザ報告)
        "や\t房": 3000,
        // に+入り(はいり)。建物にはいり が 建物+には+入り(いり)だった(〜に入り が普通。3810、ユーザ報告)。入り(いり)の前は
        // には になるので、に の直後の 入り は はいり の側だけ
        "に\t入り": 2500,
        // 新規+機能(しんききのうの が 新規昨日の。新規→機能/昨日 とも LM に無く 100 差。3748、ユーザ指定)
        "新規\t機能": 1000,
        // 一括検査 3767 の確認表の [直す](ワイン教材の文で専門語が一般の語に負けていた組。3800、ユーザ判定)
        "真っ白な\t生地": 2500, "導入された\t年": 2500, "足した\t費用": 3000, "または\t混醸": 3000, "集中して\t降り": 3000, "使用される\t菌": 2500, "応じて\t清澄剤": 3000, "一例\tです": 2500, "生産される\t州": 2000,
        // コク+を/の/が(あじにこくをもたせ が 味に濃くを持たせ、こくのある が 濃くのある。濃く+を/の は非文。3800、一括検査 3767)
        "コク\tを": 3500, "コク\tの": 3500, "コク\tが": 3500,
        // 自動+アップデイト(じどうあっぷでいと が 児童アップデイト。LM の 自動→アップデート(2745)は アップデイト の表記に効かず、
        // 児童 の unigram が 31 安かった。3748、ユーザ指定)
        "自動\tアップデイト": 1000,
        // サラダ+が(さらだがすき が 皿だが好き。皿+だが+好き が 301 安かった。3752、ユーザ指定)
        "サラダ\tが": 1000,
        // 悪寒+がした/がして(おかんがした が 置かん賀した。置かん+賀した が 1589 安かった。が→した の LM が高い。3754、ユーザ報告)
        "悪寒\tがした": 2000,
        "悪寒\tがして": 2000,
        // やって+ない(やってないようだ が やって内容だ。やって+内容+だ が 869 安かった。3758、ユーザ指定)
        "やって\tない": 1000,
        // 使って+何(つかってなにかするのかな が 使って+な+二化する。二化 は専門語なので抑制せず組で上げる。差 267。3760、ユーザ指定)
        "使って\t何": 1000,
        // さらにかせんつき が さらに河川付き だった(3763、ユーザ報告)。かせんつき だけなら 下線付き だが、さらに の後は
        // 河川(8639)が 下線(9601)より 962 安く、付き への連接はどちらも未観測で同じ
        "下線\t付き": 1500,
        // ほしょうきかん が 保証機関 だった(3778、ユーザ報告)。LM は 保証期間 を 1 語(7446)で数えていて 保証→期間 の連接が無く、
        // 保証→機関(2493)だけが観測されている。ふつうの文で多いのは 保証期間
        "保証\t期間": 4000,
        // の+名産(3739、ユーザ判定: 名産 は一般の語、明さん はまず使わない)。名産→です が さん→です より 4000 近く高く、
        // サルデーニャの名産です/ウンブリアの名産は が 明さん だった(learningBOX 確認表 3697 の [直す])
        "の\t名産": 2000,
        // 心証+が/を(しんしょうがわるい が 神将/信証 を下げたら 心象が悪い だった。心象 7406 < 心証 7995。3739、ユーザ判定)
        "心証\tが": 1500, "心証\tを": 1500,
        // 酸+が(アリントは酸がとても高い が は+サン+が だった。は→酸 の bigram が 8607 と高い。3739、ユーザ判定)
        "酸\tが": 1500, "は\t酸": 2500,
        // くろっぽくしたぜ→黒っぽく下ぜ(ユーザ報告 3719)。し+た+ぜ の た→ぜ が 9435 と高く、名詞 下→ぜ(6690)に 1197 差で負けた。
        // 書き言葉の LM に 〜たぜ が少ないため。過去の た の後ろの終助詞 ぜ を補う
        "た\tぜ": 2500,
        // 副詞の そんなに/こんなに/あんなに/どんなに は辞書に 1 語で無く そんな+に の組み立て。そんなにへんかな が
        // そんな+2片(数+助数詞)+かな に 21 差で負けた(3725、ユーザ報告)
        "そんな\tに": 1000, "こんな\tに": 1000, "あんな\tに": 1000, "どんな\tに": 1000,
        // ユーザ報告 3602: つうしんするきのう→通信する昨日、おかしなこという→おかしな湖という、おるてまが→居る手間が、
        // みおぼえあるかもなていど→見覚えあるかも名程度。どれも LM に連接が無く、単語の頻度(昨日/湖/居る/名)で決まっていた
        "する\t機能": 3000, "こと\t言う": 3000, "折る\t手間": 2000, "な\t程度": 6000,
        // たのしみですね→たのしみですね(かな先頭)、あるきって→ある切手(ユーザ報告 3602)。たのしみ→です/ある→切手 の連接が安い
        "楽しみ\tです": 4000, "歩き\tって": 3000, "枚\t挿し": 6000,
        // もってるかねのわりにはしょうがく→持ってるかねのわりには小学(持ってる+か+ね の疑問、わり+に+は、は→小学 が安い。ユーザ報告 3602)
        "持ってる\t金": 4000, "割\tには": 1500, "には\t少額": 3000,
        // かれしになったり→彼しになったり(彼+し が 彼氏 と 1 差で勝つ。ユーザ報告 3604)
        "彼氏\tに": 2000, "彼氏\tになったり": 2000,
        // だめなら→だめなら の次に ダメなら(ユーザ指定 3610。駄目なら/だめ奈良 が先だった)
        "ダメ\tなら": 400,
        // ユーザ報告 3611: ふらんすごのとこだけ→フランス語の床だけ(とこ=ところ のぞんざいな言い方を もう少しだけ優先。の→床 と 1282 差)、
        // さんしんの→三絃の を 2 番め(山神 と 733 差、三振 と 2126 差)、はまだなれない→はまだ慣れない(浜田 が 1 語で勝っていた)
        "の\tとこ": 1800,
        "三絃\tの": 1200, "三絃\tを": 1200, "三絃\tが": 1200, "三絃\tは": 1200, "三絃\tで": 1200, "三絃\tと": 1200, "三絃\tも": 1200,
        "まだ\t慣れない": 3000, "は\tまだ": 2500,
        // いつくうの→いつ空の(空 5055 < 食う 6911 の unigram だけで決まり、LM に いつ→食う/空 の連接が無い。ユーザ報告 3630)。
        // 疑問詞 いつ の後ろは動詞。喰う も 空 より前に(ユーザ指定の並び いつ食うの/いつ喰うの)
        "いつ\t食う": 2000, "いつ\t喰う": 2500,
        // の/その/あの/この+ころ は かな(〜のころ。頃 は の→頃 3726 < の→ころ 4234 で 508 差。ユーザ報告 3630)。単文節は seed で ころ 先頭
        "の\tころ": 1000, "その\tころ": 1000, "あの\tころ": 1000, "この\tころ": 1000,
        // の+は+知ら*(ユーザ報告: はいにえいきょうでるのはしらなかった→肺に影響出るの柱なかった/の走らなかった)。のは→知らなかった は
        // 活用派生の定額(+7200)で、の→柱(5428)+柱→なかった の区切りと 50 差しかなく負けていた。のは知らない 型の定型を加点する
        "のは\t知らなかった": 1500, "のは\t知らない": 1500, "のは\t知らなくて": 1500, "のは\t知りませんでした": 1500,
        // サ変名詞+しない/しないの(3593、ユーザ報告: がいかつみたてしないの→外貨積みたて市内の)。しない は かな識別(wc 9493)で、
        // 市内(wc 6423)が 名詞の直後で安く、の が続くと 積みたて+市内+の が 積立+しない+の に勝っていた。
        // 名詞(動作)+しない の定型を加点する。市内 が続く語(東京市内)は対象外なので、動作名詞だけ列挙
        "積立\tしない": 3000, "積み立て\tしない": 3000, "貯金\tしない": 3000, "投資\tしない": 3000, "運動\tしない": 3000,
        "勉強\tしない": 3000, "節約\tしない": 3000, "結婚\tしない": 3000, "転職\tしない": 3000, "購入\tしない": 3000,
        // 地名・社名+味噌(3592、ユーザ報告: しんしゅうみそ→真宗味噌、ほんだみその→本田実その)。信州味噌/本田味噌 は 味噌 との連接が
        // LM に無く、単語の頻度だけで 真宗(6203)が 信州(6325)に、実+その が 味噌+の に勝っていた
        "信州\t味噌": 1000, "本田\t味噌": 4500,
        // 拭く+とき(3570、ユーザ指定: ふくとき が 吹くとき/副とき/服とき で 拭くとき が出なかった)。吹く 6106<拭く 7406 に加え
        // 吹く→とき(2033)だけが LM にあり、拭く→とき は未観測
        "拭く\tとき": 6000, "拭く\t時": 6000,
        // にんにく+や(3570、ユーザ指定: にんにくや が ニンニクや の後ろだった)。ニンニク→や(1498)だけが LM にある
        "にんにく\tや": 3500,
        // 肝腎+な(3572、ユーザ指定 肝腎な→肝心な の順)。肝心→な だけが LM にあり、肝腎+な は 肝心な に負けていた
        "肝腎\tな": 6000,
        // 多め+な(3572、ユーザ指定 多めなだけ)。多め→な が LM に無く 名(な)に負けていた
        "多め\tな": 4000,
        // 何人+いるか(3573、ユーザ指定: なんにんいるかを→何人いるかを)。いる+か の区切りが無く、いるか 1 語の中で
        // イルカ(13337)が かな(15451)に勝っていた。人数を問う 何人 の後ろは 居るか の意
        "何人\tいるか": 3000,
        // 馬鹿+みたい(3573、ユーザ指定 馬鹿みたい→バカみたい→莫迦みたい)。場+か+みたい の分割に負けていた
        "馬鹿\tみたい": 5000, "バカ\tみたい": 4500, "莫迦\tみたい": 4000,
        // 注文+や(3573、ユーザ指定 ちゅうもんやのうひん→注文や納品)。中+もん+や の分割に負けていた
        "注文\tや": 4000, "註文\tや": 4000,
        // とも+でしょう(3つともでしょう。3570、ユーザ報告: みっつともでしょう→3つとも出章)。とも→でしょう が LM に無く、
        // 出(で)+章(しょう)の分割に負けていた
        "とも\tでしょう": 3000,
        // 日出ずる+処(3583、ユーザ指定: 日出ずる処 の出典の表記。ひいずるところ の先頭を 処 に)。一般の ところ は かな優先のまま、
        // この組だけ かな ところ(3000)と 所 より 処(8417)を前に出す
        "日出ずる\t処": 6000,
        // 名詞+更新(3581、ユーザ報告: きろくこうしん→記録香信)。curated の 香信(compenser、床 1500)が 記録→更新(bigram 3042)より
        // 1542 安く先頭に出ていた。助詞なしで続く 〜更新 の定型(記録/ブログ/サイト/契約/免許/データ/ソフト/情報)を加点
        "記録\t更新": 2500, "ブログ\t更新": 2500, "サイト\t更新": 2500, "契約\t更新": 2500, "免許\t更新": 2500, "データ\t更新": 2500, "ソフト\t更新": 2500, "情報\t更新": 2500,
        // 動画+撮る(3580、ユーザ報告: どうがとってない→銅がとってない/道が撮ってない)。助詞なしの 動画 撮ってない は動画→撮る系が未観測で、
        // 助詞つきの 銅/道 が が+とって で先に立っていた。動画→が の連接を経ない口語の語順を補う
        "動画\t撮ってない": 2500, "動画\t撮って": 2500, "動画\t撮った": 2500, "動画\t撮る": 2500, "動画\t撮り": 2500, "動画\t撮ってる": 2500, "動画\t撮ろう": 2500,
        // この+方(3577、ユーザ報告: むしろこのほうが→むしろこの法が)。この→法 3916 が この→方 4374 より 458 安く、法 が先頭に出ていた。
        // 比較・方向の 方(〜の方が)が一般的で、法 は法律など文脈があるときだけ。連接の差を上回る加点で 方 を先頭にする
        "この\t方": 2500,   // 2500: 形(かた)を下げたら このかたは が 子野方は になった(4182)
        // 助詞+首都高(3609、ユーザ報告: よなかのしゅとこう→夜中の首都港)。首都高 は 1 語で登録(辞書 11943/LM 7590)だが、首都(4906)+港(5079、
        // 首都→港 の連接は無く unigram 並び)の 2 語が 200 だけ安く勝っていた。の/を/に 等の直後で 首都高 を加点して 1 語を先頭にする
        "の\t首都高": 1500, "を\t首都高": 1500, "に\t首都高": 1500, "は\t首都高": 1500, "が\t首都高": 1500, "で\t首都高": 1500,
        "へ\t首都高": 1500, "も\t首都高": 1500, "と\t首都高": 1500, "から\t首都高": 1500, "まで\t首都高": 1500,
        // 〜だ+なんて(3609、ユーザ報告: いどうだなんて→伊藤田なんて)。いどうだ の 1 語(収穫の人名 伊藤田 8700)が 移動+だ(4180)の 2 語に勝ち、
        // なんて の直前の だ(断定)→なんて の連接が LM に薄かった。〜だなんて は定型の言い回しなので、だ→なんて を加点する
        "だ\tなんて": 3000,
        // 接頭 ご+自宅(3608、ユーザ報告: ごじたくには→後自宅には)。後(時間の「あと」)→自宅 の連接がLMにあり、ご(敬語接頭)+自宅 が負けていた
        "ご\t自宅": 6000, "御\t自宅": 6000,
        // 赤坂+御用地(3607、ユーザ報告: あかさかごようち→赤坂ご幼稚)。御用地 の bigram が LM に無く、ご+幼稚 の接頭合成が勝っていた。
        // 御用地 は皇室用財産の語で、地名+御用地(赤坂/京都/那須/葉山/須崎)の定型
        "赤坂\t御用地": 6000, "京都\t御用地": 6000, "那須\t御用地": 6000, "葉山\t御用地": 6000, "須崎\t御用地": 6000,
        // 大した+こと/もの(3603、ユーザ報告: たいしたことない→対したことない)。連体詞 大した は 大した→こと の連接が LM に薄く、
        // 対し+た(対する)の合成が勝っていた。たいしたことなかった/は では 大した が先。ない/もの 系の定型を加点する
        "大した\tこと": 4000, "大した\tことない": 4000, "大した\tもの": 4000, "大した\t事": 4000, "大した\t物": 4000, "大した\t違い": 4000, "大した\t問題": 4000,
        // スタバ+助詞(3602、ユーザ報告: すたばで→スタ場で)。スタバ(rank 先頭の 1 語)は LM に助詞との連接が無く、スタ(6807)+場+で の
        // 合成が 5000 近く安かった。スタバ の 語は 助詞 しか続かない略称なので、主な助詞への連接を加点する
        "スタバ\tで": 4000, "スタバ\tに": 4000, "スタバ\tの": 4000, "スタバ\tは": 4000, "スタバ\tが": 4000, "スタバ\tを": 4000,
        "スタバ\tへ": 4000, "スタバ\tも": 4000, "スタバ\tと": 4000, "スタバ\tから": 4000, "スタバ\tまで": 4000,
        // この+手(3596、ユーザ報告: このての→このての/此ての。この手の が先頭に出ない)。この→手 は この→て(かな 6366 < 手 7456)に
        // 1090 負けていた。この手の/この手を の 手 を 1500 加点して先頭にする(手順/手紙 などの複合は別ノードで影響しない)
        "この\t手": 1500,
        // 皮+を+剥く(3645、ユーザ報告: かわをむく→川を向く が先頭)。を の最良の前ノードは 川(皮 より 1249 安い)になり、
        // 連語ボーナス(皮\t剥)は を の前ノードが 皮 のときにしか効かない。皮→を / を→剥 を加点して 皮を剥く を通す
        "皮\tを": 1500, "を\t剥": 1500,
        // ネット+ない(3636、ユーザ報告: ネットないのか→ネット内のか が先頭)。ネット内 は連語として稀(ネット内で 等は別)。
        // 無い(存在しない)を先頭、かな ない を 2 番め、内 を下げる
        "ネット\t無い": 3500, "ネット\t内": -2500,
        // 仕様/私用 は サ変名詞でない(仕様する/私用する とは言わない)。しようさせて が 使用させて の次に 仕様+さ+せて で
        // 出て、試用させて より上だった(ユーザ指摘 3660)。さ(させ の頭)への連接だけ減点
        "仕様\tさ": -12000, "私用\tさ": -12000,
        // 白ぶどう品種(土着の城ぶどう品種 だった。learningBOX 検査 3667)。白ぶどう/黒ぶどう は追加語彙(vin)
        "白ぶどう\t品種": 3000, "黒ぶどう\t品種": 3000, "白\tぶどう品種": 3000, "黒\tぶどう品種": 3000,
        // じちくに→自治国(自治+国)、カードさいはっこう→カード再醗酵、なれのもんだい→成れの問題(ユーザ指摘 3662)。
        // 自治区+に / カード+再発行 / 慣れ+の の隣接が LM に薄く、希少表記・別分割に負けていた
        "自治区\tに": 3000, "カード\t再発行": 3500, "慣れ\tの": 3000,
        // 宅急便/荷物/商品+発送(たっきゅうびんはっそうよう→宅急便発想用 だった。ユーザ指定 3695)
        "宅急便\t発送": 3000, "荷物\t発送": 3000, "商品\t発送": 3000, "宅配便\t発送": 3000,
        // 管理人+か(問い)。文末の か→EOS が弱く、管理+認可 の 2 語に 1,850 差で負けていた(ユーザ指定 3697)
        "管理人\tか": 2500,
        "カード\t再発行する": 3500, "カード\t再発行した": 3500, "カード\t再発行して": 3500, "カード\t再発行します": 3500,
        "カード\t再発行しました": 3500, "カード\t再発行しない": 3500, "カード\t再発行できる": 3500,
        // 当然+する(3636、ユーザ報告: とうぜんするでしょ→東漸するでしょ)。東漸 はサ変名詞で 東漸する が 1 ノード(派生 7200)に
        // なるが、当然 は形容動詞/副詞でサ変名詞ではないため 当然する の派生ノードが無く、当然→する は LM 未観測で 9304 と割高だった。
        // 口語の 当然する(当然するでしょ/当然するよ)を加点する
        "当然\tする": 3000, "当然\tした": 3000, "当然\tして": 3000, "当然\tしない": 3000, "当然\tしている": 3000,
        // 文頭の 二+も(3626、ユーザ報告: にもかいてなかった→二も書いてなかった)。文の途中から打つ断片は 助詞 に+も が正。
        // 二(数詞)は BOS→二 が 3400 安く、二も が先頭だった。二も の連接を減点して に+も を先にする(二も三も/二も 等は別ノードで残る)
        "二\tも": -3600,
        // 語尾+や(4011): ごびやごかん が 御+鼻+や+互換 だった。語尾→や の連接が言語モデルに無く、御→鼻→や(鼻→や 1818)に負けていた
        "語尾\tや": 3500,
        // 以下+も(以下もやってください/以下も同様。4016、ユーザ報告: いかもやってください が 衣+かも+やってください)。以下→も は
        // 言語モデルで 3204 と高く、衣→かも(1200)に 1831 負けていた。衣(い)を単独の名詞に読む文はまず無い
        "以下\tも": 2500,
        // まぐろ+の(まぐろの刺し身/まぐろの赤身。4018、ユーザ指定: かな を先に)。マグロ→の の連接が強く、文の中の加点(1500)だけでは
        // マグロの刺し身 が先頭のままだった
        "まぐろ\tの": 2500, "じゃこ\tの": 2500,
        // ぶどう+の(ぶどうのかおり が ブドウの香り。ぶどう 単独は かな が先。4021、ユーザ報告)
        "ぶどう\tの": 2500,
        // 合成+洗剤(ごうせいせんざい が 合成宣材。登録語の 宣材 は床(1500)つきで、合成→洗剤 の連接に勝っていた。4024、ユーザ報告)
        "合成\t洗剤": 2500, "中性\t洗剤": 2500, "台所用\t洗剤": 2500, "衣料用\t洗剤": 2500,
        // そこ+と(3626、ユーザ指定: そことなにかがちがう→底と何かが違う でなく そこと何かが違う)。底(6564)が そこ(5460 のかな)
        // より高いが、そこ→と の連接が無く 底→と が勝つ。そこ(場所の指示語)を先に
        "そこ\tと": 2500,
        // を+先(3619、ユーザ報告: をさきにやるべき→を裂きにやるべき)。動詞の連用形 裂き+に(派生 3000)が を→先(4557)に勝っていた。
        // を の直後に 先 が来ても不思議はない(を先にやる/を先に送る)ので を→先 を加点する。先生/先頭 等は別ノードで影響しない
        "を\t先": 3000,
        // ずっと+下(3619、ユーザ報告: ずっとしたのほう→ずっとしたの方)。し+た(する過去、9552)が ずっと→下(11100)より安く、
        // 下 が候補に出なかった。ずっと下の方/ずっと下に は定型。ずっとしたかった 等の し+た は 下 でないので影響しない
        "ずっと\t下": 4000,
        // まかない+料理(3617、ユーザ報告: まかないりょうり→巻かない料理)。まかない(かな)/賄い→料理 の連接が LM に無く、
        // 巻かない→料理 が先頭だった。まかない料理 を先頭、賄い料理 を 2 番めにする
        "まかない\t料理": 6000, "賄い\t料理": 5000,
        // こんな/そんな/あんな/どんな+感じ(3337、ユーザ報告: こんなかんじで→こんな漢字で)。こんな→感じ/漢字 はどちらも未観測で、
        // unigram(漢字 4805 < 感じ 5118)と 漢字→で 1497 < 感じ→で 1765 の差 581 で 漢字 が勝っていた。定型の言い回し
        "こんな\t感じ": 1000, "そんな\t感じ": 1000, "あんな\t感じ": 1000, "どんな\t感じ": 1000,
        // 形式名詞 こと+だ(3384、ユーザ報告: ことだと/ことだとおもってる→事だと)。事→だ 2890 < こと→だ 3027 の差で
        // 事 が勝っていた(差 249)。ことです/ことだった は もとから かな が先。単文節は ことだ/ことだと とも かな が先
        "こと\tだ": 800,
        // を+古く(3568、ユーザ報告: をふるくは→を旧くは)。を→古く は未観測で、旧く(LM 未収録の派生 OOV 定額 7200)より
        // 2605 高く、を が付くだけで 古くは と 旧くは が入れ替わった。を は助詞で、付いても順位は変わらない
        "を\t古く": 2650,
        // 日+が(3527、ユーザ報告: ひがくれて→比がくれて)。日→が 2959 は日付の記事(〜日に/〜日-)に埋もれて高く、比→が 1076
        // (〜の比が)に負けていた。日が暮れる/日が差す/日が沈む は日常の言い回し。差 1883 を埋める
        // 円+だ(コピュラ。3555、ユーザ報告: 300えんだけどな)。数字が確定済みなら文頭の助数詞ボーナスで 円 が立つが、
        // 裸の えんだけどな は 円(5137)→だ 3547 が 笑む(wc 9324 の文語寄り)の派生 笑んだ(定額 7200)に 1484 差で負ける
        "円\tだ": 2000,
        "日\tが": 2000,
        // あの+手帳/手帖(3396、ユーザ報告: あのてちょうを→あの手長を)。あの→手 2245 は あの手この手 の統計で強く、
        // あの→手帳/手帖 は未観測なので、あの+手+長+を が あの+手帖+を より 622 安かった。あの→手 を下げると
        // あの手この手 が崩れる(あのてこの手で)ので、手帳/手帖 の側を上げる
        "あの\t手帳": 1000, "あの\t手帖": 1000,
        // いわゆる+風邪(3386)。いわゆる→風(風 5398)の方が安く いわゆる風や になっていた。いわゆる風邪 が定型
        "いわゆる\t風邪": 1000,
        // 実際+そう(3340、ユーザ報告: じっさいそうなのよ→実査いそうなのよ)。実査(LM 未収録 8700)+かな いそうな の経路が
        // 実際+そう+な+の+よ に僅差で勝っていた。実際そう は定型の言い回し
        "実際\tそう": 1500,
        // て/で+います/いない(補助動詞 いる。3365)。LM は い+ます で数えていて います/いない は 1 語で無く、て→います が 7200 と
        // 高い。前の語と切って打つ(勉強 を確定してから しています)と、文頭の して が未知語扱いで、しています→指定ます・
        // していない→子弟ない になっていた。表層が かなの て/で と います/いない のときだけ効く
        // いない は 子弟/指定+ない(名詞+ない の加点で安い。8213)にも勝つ必要があるので強め
        "て\tいます": 1500, "て\tいない": 4000, "で\tいます": 1500, "で\tいない": 4000,
        // の+でしょ(う)(3341、ユーザ報告: とかなのでしょう→とかなので章、とかなのでしょうね→とかナノでしょうね)。
        // の→でしょう が 4803 と高く、ナノ→でしょう(1200)や なので+章 の経路に負けていた。なのでしょう/するのでしょう は定型。
        // ナノ(接頭的な外来語)+でしょ(う) は非文なので逆に減点する
        "の\tでしょ": 4000, "の\tでしょう": 4000,
        "ナノ\tでしょ": -4000, "ナノ\tでしょう": -4000,
        // じゃ+ない の活用形(じゃなきゃ/じゃなければ/じゃなかった…)。言語モデルは じゃ→なかっ 等を語幹で持つが、
        // 変換では なかった/なきゃ が 1 ノードになり観測が効かない。そうじゃなきゃ が 総社+なきゃ に負けていた
        // (じゃない は じゃ→ない が観測済みで無事。ユーザ指定 3292)
        "じゃ\tなきゃ": 3000,
        "じゃ\tなければ": 3000,
        "じゃ\tなけりゃ": 3000,
        "じゃ\tなかった": 3000,
        "じゃ\tなかったら": 3000,
        "じゃ\tなくちゃ": 3000,
        "じゃ\tなくても": 3000,
        // どうにでも+なれ(投げやりの命令。なる はかな。3293)
        "どうにでも\tなれ": 3000,
        // 掛けない+で: 否定の依頼(心配を掛けないで/電話を掛けないで)。かけないでよ が かけない+で+よ に割れ、かけない の
        // 並び(基底 seed の 欠ける 先頭)で 欠けないでよ になっていた(ユーザ報告 3269)
        "掛けない\tで": 300,
        // 掛けないで+よ(3272): かけないで を 1 ノードで立て、変種を かけないで の seed 順(かな/賭け/欠け…)で並べる。
        // かけない+で+よ の分割のままだと変種が かけない の並び(欠けない が 2 番目)になっていた(ユーザ指定)
        "掛けないで\tよ": 3000,
        // 金+払って(かねはらって): 人名 金原+って が僅差で勝っていた(ユーザ報告 2645)
        "金\t払って": 2500,
        // 金が は 鐘が より日常的。LM は 鐘→が 1580 < 金→が 1780 で かねがなくて が 鐘がなくて だった(ユーザ報告 3723)
        "金\tが": 600,
        // 参加+の: Wikipedia の「〜の傘下の子会社」偏りで 傘下→の 469 ≪ 参加→の 2086。unigram の
        // 差(参加 4500 < 傘下 5560)を食い潰して さんかのしかた→傘下の仕方 が 557 差で勝っていた
        // (ユーザ指定 3203)
        "参加\tの": 800,
        // 言わん+こっちゃ: 慣用句 言わんこっちゃない は misc で 1 ノードだが、打っている途中(いわんこっちゃ/いわんこっちゃな)は
        // イワン(Wikipedia の人名 unigram 6361)+こっちゃ が 言わん(派生 7200)+こっちゃ に 339 差で勝っていた(ユーザ報告 3215)
        "言わん\tこっちゃ": 1000,
        // に+使える: LM は に→仕える 4426 < に→使える 4467(Wikipedia の「神に仕える」偏り)で、文末でない位置
        // (ふつうにつかえるわけ)では 仕える が 41 差で勝っていた。日常語は 使える(ユーザ報告 3109)
        "に\t使える": 400,
        // ぶどう樹の仕立て(垣根仕立て/株仕立て/棒仕立て/一本仕立て。2884、抜き取り検査)。
        // 仕立て 6450 は LM 未観測の連接で 垣根+し(2737)+縦(3630) の断片連鎖に負けていた
        // 暑い+気候・季節の語(かんそうしてあついきこう→乾燥して厚い気候。ユーザ指定 2885)。あつい の LM は
        // 厚い 6243 < 熱い 6467 < 暑い 6763 で無文脈では 厚い。あつい 全体は動かさず後続の語で判断する
        "暑い\t気候": 1500,
        "暑い\t夏": 1500,
        "暑い\t日": 1500,
        "暑い\t季節": 1500,
        "暑い\t時期": 1500,
        "暑い\t地域": 1500,
        "暑い\t地方": 1500,
        "暑い\t国": 1500,
        "垣根\t仕立て": 1200,
        // 株 は Sudachi サ変の 歌舞する の派生 歌舞した(定額 7200)+て(2591)=9791 に 株(6489)+仕立て(6950) が
        // 3650 差で負けるので、この隣接だけ大きく寄せる
        "株\t仕立て": 3800,
        "棒\t仕立て": 1200,
        "一本\t仕立て": 1200,
        // 経済・政治の語+政策(2873、ユーザ報告 えんやすせいさく→円安制作)。助詞を挟まない隣接
        "円安\t政策": 2000,
        "円高\t政策": 2000,
        "金融\t政策": 2000,
        "経済\t政策": 2000,
        "財政\t政策": 2000,
        "外交\t政策": 2000,
        "移民\t政策": 2000,
        "産業\t政策": 2000,
        "環境\t政策": 2000,
        "農業\t政策": 2000,
        "エネルギー\t政策": 2000,
        // 最+方位(最東部/最東端 等。2880、ユーザ報告 クロアチア最東部→際東部)。最→北部/南部/西部 は
        // 観測済み(2083〜2555)だが 東部 と 〜端 が無く、最 は wc 8884 の常設供給なので 際(4166)との
        // 差 4700 を跨ぐ幅が要る
        "最\t東部": 5500, "最\t東端": 5500, "最\t西端": 5500, "最\t南端": 5500, "最\t北端": 5500,
        // サ変名詞+策(対処策/解決策 等。2880、ユーザ報告 対処策→対処柵)。打開→策 748 は観測済みだが
        // 対処 等が無く 柵(5936)と 策(5709)の僅差を bigram 未観測で落とす
        "対処\t策": 2000, "解決\t策": 2000, "改善\t策": 2000, "対応\t策": 2000, "防止\t策": 2000, "善後\t策": 2000,
        // かき+を は 柿/牡蠣(食べ物)。かき 単独と かきの は 下記 のまま(seed 順)、を が続くときだけ
        // 食べ物側へ。火器→を 821 が観測済みで 柿(6641)/牡蠣(7099)が 火器(6625)に負けていた(2881、ユーザ指定)
        "柿\tを": 2600, "牡蠣\tを": 2300,
        // 山地+気候(ワイン用語の気候区分。さんち の seed 順は 産地 が先なので、
        // 気候 が続くときだけ 山地 に戻す。bigram は未観測。2878)
        "山地\t気候": 2000,
        // 保険+効く(ほけんきくのかな。助詞を挟まない隣接。2850)。隣接表は完全一致なので活用形は別に並べる
        "保険\t効く": 2000,
        "保険\t効いた": 2000,
        "薬\t効く": 2000,
        "薬\t効いた": 2000,
        // 拭く+手間(ふくてまも): →手間 の bigram は 副/服/吹く/拭く とも未観測で遷移が同額(6955)、ふく の語コストだけで
        // 副 6026 < 吹く 6606 < 服 6681 < 拭く 7906 と並び 副手間も が先頭だった(ユーザ報告 2837)。差 1880 を跨ぐ幅
        "拭く\t手間": 2500,
        // の+層(あぶらのそう): 層 は Sudachi に そう 読みの行が無く seed 供給のみ。LM は の→僧 4132 / の→総 4137 /
        // の→相 4579 / の→層 4631 で、寺の僧・総〜・相〜 の Wikipedia 偏りが「Xの層」に勝つ(ユーザ報告 2840)。
        // 僧→EOS 2118 と 層→EOS 2489 の差も含めて跨ぐ幅
        "の\t層": 1500,
        // の+支度(ちゅうしょくのしたく/たびのしたく): の(1259)+支度 が、名詞の直後の 伸したく(のす の派生 7200)に負けて
        // 昼食伸したく だった(ユーザ報告 3952)。支度 の上限 6800 だけでは 859 足りない(8384+6800 対 14325)。の の後ろを の→準備 4252/の→用意 5209 の間の水準(4800)にする幅
        "の\t支度": 2000,
        // 支度+に(したくにじかんがかかる が した国時間がかかる だった。ユーザ報告 3953)。支度 は後ろの連接の記録も無く、に が 2340 に
        // なる。した+国(た→国 3828)に 1483 負けていた。準備→に 1630 より低くなるが、支度 の値(6800)が高い分まで含めて越える幅。
        // は/も は する+たい(したくはない/したくもない)とぶつかるので足さない
        "支度\tに": 2000,
        // 支度+し/する(したくしなさい が し託しなさい だった。3953)。し が 2737、する が 3158 になるのを 準備→し 1277/準備→する 1644 級に下げる幅
        "支度\tし": 1500, "支度\tする": 1500,
        // し+なさい(する の命令の丁寧な形): LM は命令の文が少なく し→なさい 4688。はやくしなさい が は+訳しなさい(派生の定額)、
        // はやくしたくしなさい が 破約し+託しなさい だった(早く+支度+し+なさい に 1369 足りない。3953)。やり→なさい 2237 級の値にする幅
        "し\tなさい": 2500,
        // 中+も(なかもくらい が 仲も暗い、なかもみたい が 仲も見たい だった。仲→も 2375/中→も 3058 で文頭は 592 の負け。3954)。
        // 中 のノードに足すと 中+揉みたい が先に出る(中+も+見たい より 258 安い)ので、も への連接に足す。
        // 間柄の述語が続く なか+も(ふたりのなかもいい)は 仲 のノードへの加点(2800)が上回る
        "中\tも": 1000,
        // たく+も(したくもなる が した雲なる だった。し+たく+も+なる が し+た+雲+なる に 110 負けていた。たく→も 2195。ユーザ指定 3955)。
        // したくもない/行きたくもない と同じ向き。支度+も+できる は 支度 への加点(2800)が上回る
        "たく\tも": 600,
        // 抜き+で(さとうぬきで が 砂糖抜き出 だった。抜き出る の連用形 抜き出(派生の定額)に 197 負けていた。わさび抜きで/冗談抜きで も同じ形。
        // ユーザ指定 3956)
        "抜き\tで": 600,
        // は+抜き(あいさつはぬきにして が 挨拶歯抜きにして だった。は→抜き が未観測で、辞書語の 歯抜き に 293 負けていた。
        // 挨拶は抜きにして/冗談は抜きで/それは抜きで。ユーザ指定 3958)
        "は\t抜き": 800,
        // の+席(となりのせき/まどがわのせき): Wikipedia LM は数学の 積 を優遇し
        // (unigram 積5090<席5494、bigram の→積4238<の→席4776)、日常語の 席 が3例とも
        // 2位だった。Sudachi word_costs は 席6983<積8131 で語感どおり。差 約540+400 を
        // 跨ぐ幅(ユーザ報告 2656)。行列の積 は 行列の席 に譲る(手動選択+学習で救済)
        "の\t席": 1200,
        // せいほうの(ユーザ指定 2729): 西方→の 816 が 製法→の 1128 より強く、unigram(西方 5793<製法 6278)と
        // 合わせて 語+助詞1字 のボーナス 700 でも約100残って 西方の が先頭だった。西方 は2番目で十分
        "製法\tの": 600,
        // かかくをやすくした(ユーザ報告 2741): やすく→し 1817(分かりやすくし 等の 〜やすく 用法の観測)がかな側を押し上げ、
        // を→安く 5209 の優位を下流で覆して 価格をやすくした になっていた。安くし(て/た)の定型を通す
        "安く\tし": 1200,
        // そうは(副詞 そう+は。そうはならない/そうはいかない)。層→は の組が強く 層はならない が先頭だった(ユーザ指定 3996)。
        // そうに(層にならない)は触らない
        "そう\tは": 1500,
        // 以下を が基本(いかをぜんぶしょりする/いかをやっておく。ユーザ指定 4001)。食べ物の イカ は後ろの語で決める(NounBeforeVerb の いか)
        "以下\tを": 2500,
        // に+はれる は 貼れる(テキストエディターに貼れる)。晴れる/腫れる は に を取らない。貼れる は活用で作る語で値段が定額のため
        // 辞書語の 晴れる に負けていた(ユーザ指定 4000)
        // 貼れ(連用)は付けない: かおにはれもの が 顔に貼れもの になった
        "に\t貼れる": 2500,
        // 貼れるような: 貼れる→よう の組が無く、に+は+れる+よう+な(助詞 は の後ろの れる)の全かなに負けた(4000)
        "貼れる\tよう": 2500,
        // 安く買える(ユーザ指定 3995): やすくかえる が 安く変える だった。安く の後の かえる は 買える
        // 幅: 1500 では 安く変える との差が 16 残った
        "安く\t買える": 2000, "安く\t買えた": 2000, "安く\t買えて": 2000, "安く\t買えます": 2000, "安く\t買えれば": 2000, "安く\t買えない": 2000,
        // 高く買える(ユーザ指定 3995。あまり言わないが 安く と揃える)
        "高く\t買える": 2000, "高く\t買えた": 2000, "高く\t買えて": 2000, "高く\t買えます": 2000, "高く\t買えれば": 2000, "高く\t買えない": 2000,
        // たいりょうり(ユーザ報告 2738): タイ→料理 2538 の観測に対し 鯛→料理 は未観測で、変種の許容差を超えて
        // 鯛料理 が出ず 対料理/たい料理 が並んでいた。タイ料理 は最良のまま、鯛料理 を seed 順変種(2位)に届かせる
        "鯛\t料理": 2500,
        // からくちから(ユーザ報告 2735): から(2848)+口(から→口 4801)+から(口→から 1381)=9530 が
        // 辛口(7040)+から(未観測 500+2848)=10888 に約1350差で勝っていた。辛口から甘口まで の定型を通す
        "辛口\tから": 1600,
        // がいとうするごく(ユーザ報告 2723): する→極 4831+極 5428 が する→語句 5337+語句 6376 を 1454 上回り
        // 該当する極 が先頭だった(を が続けば 語句→を 703 で覆るが、文末では覆らない)。
        // 動詞 する の直後に 極(名詞)が続く文は稀で、〜する語句 は定型
        "する\t語句": 1700,
        // くうしかない(ユーザ報告 2722): 空 5055 < 食う 6911 の unigram 差で 空しかない が先頭だった
        // (食う→しか/空→しか とも未観測)。〜しかない は動詞終止形に付く慣用が主で、空しかない は
        // 手動選択+学習で救済
        "食う\tしか": 2200,
        // せきをたつ(ユーザ報告 2663): を→絶つ 4890 < を→立つ 5988(命を絶つ/消息を絶つ の
        // Wikipedia 統計)で 立つ が不在だった。辞書形 立つ は seed順活用機構(たつ allowlist)の
        // 対象外なのでペアで補う。席/籍 の選択は連語表(席…立つ)側で行う — 席→を のペア重みは
        // せきをする→咳をする(咳 7996 vs 席 7539)を壊すため不可
        "を\t立つ": 1200,
        // 今だ+と(仮定の「今だと」): bigram 未観測でノード単体では 今だ(5774)が かな いまだ
        // (6498)より安いのに、遷移側で かな経路が勝っていた。ユーザ指定の並び
        // {今だとまだ, いまだとまだ} にするため補う(2684)
        "今だ\tと": 4200,
        // と+呼んでた(引用の と。そう呼んでた/○○と呼んでた): 読んでた と同点(共に 7599)に
        // なるため引用文脈では 呼 を先に。を/が 文脈(本を読んでた)は無関係(2679)
        "と\t呼んでた": 300,
        "と\t呼んでる": 300,
        "と\t呼んで": 300,
        // 形容詞連用形+て に続く のうこう は食感の 濃厚(農耕/農高/脳溝/農工 ではない)
        "柔らかくて\t濃厚": 1200,
        "軟らかくて\t濃厚": 1200,
        "甘くて\t濃厚": 1200,
        "苦くて\t濃厚": 1200,
        "濃くて\t濃厚": 1200,
        // いたみが: 傷み→が の bigram が 424 と極端に安く(傷みが激しい 等)、unigram 差
        // (痛み6254 < 傷み7022)を逆転して 傷みが が先頭になる。単文節は bigram を見ないので
        // 痛み が先頭で、単文節と連文節で並びが食い違っていた。日常語は 痛みが(2564)
        "痛み\tが": 700,
        // おいしい: お(助詞的接頭辞 LM4363)+石井(姓 LM5382)の分割が おいしい(LM6491)に
        // 勝ってしまう。石井 は姓として残すので、接頭辞 お の直後に 石井 が来る組み合わせを
        // 重くする(お石井 という語は無い)。おいしいよね/おいしいね 等に効く(2564)
        "お\t石井": -1500,
        // お待ち(misc curated、2818)と 雄町(酒米・地名、おまち)の使い分け: 目的語・主語の格助詞(を/が/は)が続くなら
        // 名詞 雄町(雄町を使った酒)。お待ちに/お待ちください/お待ちの方 は従来どおり お待ち。curated 床 1500 と dictUnknown 8700 の差を跨ぐ幅
        // ください+ませ の ませ は丁寧の助動詞(かな)。稀な語の 籬/馬柵/真瀬(ませ)が 1,300 安く、くださいませ が ください籬、
        // 素の値は 増す の命令形 増せ がさらに安く、先頭は ください増せ だった(3839)。かなの ませ を上げ、増せ を下げる
        "ください\tませ": 2500,
        "ください\t増せ": -5000,
        // お待ち+し(お待ちしております/お待ちしています)。お待ち の後ろの し が重く、雄町+し+て に負けて 雄町しております だった(3839)
        "お待ち\tし": 4000,
        // 過大+電流/電圧(かだいでんりゅう が 課題電流 だった。3840)
        "過大\t電流": 3000, "過大\t電圧": 3000,
        // 称号+殿下(親王殿下/内親王殿下/妃殿下。ひさひとしんのうでんか が 悠仁親王電化 だった。人名の直後は遷移の規則。3843)
        "親王\t殿下": 4000, "内親王\t殿下": 4000, "妃\t殿下": 4000, "皇太子\t殿下": 4000, "皇嗣\t殿下": 4000,
        // 妃殿下 が続く形(こうたいしひでんか が直っていなかった。3845、ユーザ指摘)。皇太子妃+殿下 と 皇太子+妃殿下 のどちらの
        // 区切りでも 殿下 になるよう両方に付ける
        "皇太子妃\t殿下": 4000, "親王妃\t殿下": 4000, "王妃\t殿下": 4000,
        "皇太子\t妃殿下": 4000, "親王\t妃殿下": 4000, "皇嗣\t妃殿下": 4000, "宮\t妃殿下": 4000, "王\t妃殿下": 4000,
        "皇嗣妃\t殿下": 4000, "王\t殿下": 4000, "女王\t殿下": 4000, "皇子\t殿下": 4000, "皇女\t殿下": 4000, "宮\t殿下": 4000,
        // 店の話の 開店(3840)。時刻の直後(8時開店)と、前/休業/時間/祝い/準備 の前
        "時\t開店": 3000, "時半\t開店": 3000, "開店\t前": 3000, "開店\t休業": 3000, "開店\t時間": 3000, "開店\t祝い": 3000, "開店\t準備": 3000,
        // 同じ/大きな/小さな+皿(おなじさらに が 同じさらに だった。かなの さらに に 2,000 負けていた。3840)
        "同じ\t皿": 4000, "大きな\t皿": 4000, "小さな\t皿": 4000,
        "お待ち\tして": 4000,
        "お待ち\tを": -7500,
        "お待ち\tが": -7500,
        "お待ち\tは": -7500,
        // 同じ理由で かな お+待ち の 2 ノード分割(待ち→を の bigram で安い)も抑える。お待ち は curated 1 ノードが受け皿
        "お\t待ち": -3000,
        // もうまくも(2819): かな副詞 もう(5463)+膜(遷移 1980)が 網膜(7579)+も と 136 差で並び、もう膜も が勝つことがある。
        // 副詞 もう の直後に 膜 が来る文は無いので、この組だけ重くして 網膜も に固定する
        "もう\t膜": -2000,
        // ばんしゅうはりま(2820): 播州播磨 が 晩秋播磨 に負ける。播州 の直後の 播磨 は定型なので加点
        "播州\t播磨": 3000,
        // 2ぎょうかえるはず(2820): 行(ぎょう)の直後の 返る(7537)を 帰る(6180)より前、変える(5524)より後ろの 2 位に
        "行\t返る": 1500,
        // しゃしんとって(2828): を落ちの 写真+動詞 で 取って/撮って が同点になり列挙順で 取って が先頭になる。
        // 写真 の動詞は 撮る(Sudachi は 撮っ+て に分割し bigram が無い)
        "写真\t撮って": 800,
        "写真\t撮った": 800,
        "写真\t撮る": 1500,
        // 小説+書く(助詞なし。しょうせつかいて が 小説家射手 だった。3759、ユーザ報告)
        // 場所の で+置いてる(でおいてる が で老いてる だった。で→老いてる 5000 < で→置いてる 6700。3769、ユーザ報告)
        "で\t置いてる": 2000, "で\t置いてた": 2000, "で\t置いて": 2000,
        "小説\t書いて": 1500, "小説\t書いた": 1500, "小説\t書く": 1500, "小説\t書き": 1500, "小説\t書こう": 1500, "小説\t書ける": 1500, "小説\t書かない": 1500,
        // 撮る(1500)と活用形 1 ノード(撮ると/撮れる 等)。しゃしんとると が 写真取ると だった(撮る が 450 差。3740、ユーザ報告)
        "写真\t撮ると": 1500, "写真\t撮れば": 1500, "写真\t撮れる": 1500, "写真\t撮れない": 1500, "写真\t撮ろう": 1500,
        "写真\t撮りたい": 1500, "写真\t撮ります": 1500, "写真\t撮ってる": 1500, "写真\t撮らない": 1500, "写真\t撮れた": 1500, "写真\t撮りに": 1500,
        // 本気を(出す)が 本機を(Wikipedia の「本機を〜」973 < 本気を 1655)に 89 差で負けていた(ほんきをだす→本機を出す。3634)
        "本気\tを": 1000,
        // ゆうきがある: 句の登録語 気がある の床を外しても、言う+気+が(言う→気 の bigram)が 勇気+が に 63 差で勝つ(3635、ユーザ報告)
        "勇気\tが": 800, "勇気\tは": 800, "勇気\tも": 800,
        // とうぶんは(忙しい): seed 先頭の 糖分(LM 置き換えで 6762)が 当分(7488)に 726 勝ち、当分→は/糖分→は とも bigram が無い
        // (当分→の 228 のある 当分の間 だけ正しかった。3637、ユーザ報告)
        "当分\tは": 1000,
        // かいてんじこく→回転時刻(seed 先頭の 回転 が 開店 より安く、回転→時刻/開店→時刻 とも bigram が無い。3640、ユーザ指定)
        "開店\t時刻": 1500,
        // 名詞+局(環境政策局/行財政局/産業観光局/総合企画局/文化市民局 が 〜曲 だった。きょく は 曲 4360<局 の unigram で、
        // 組織名の末尾に bigram が無いと 曲 が勝つ。一括検査 3640、ユーザ指定 3643)
        "政策\t局": 1500,
        "財政\t局": 1500,
        "観光\t局": 1500,
        "企画\t局": 1500,
        "市民\t局": 1500,
        "総務\t局": 1500,
        "経済\t局": 1500,
        "環境\t局": 1500,
        "福祉\t局": 1500,
        "都市\t局": 1500,
        "建設\t局": 1500,
        "教育\t局": 1500,
        "文化\t局": 1500,
        "産業\t局": 1500,
        "交通\t局": 1500,
        "水道\t局": 1500,
        "消防\t局": 1500,
        "警察\t局": 1500,
        "事務\t局": 1500,
        "支\t局": 1500,
        "本\t局": 1500,
        "薬\t局": 1500,
        "郵便\t局": 1500,
        "放送\t局": 1500,
        "医務\t局": 1500,
        "人事\t局": 1500,
        "財務\t局": 1500,
        "税務\t局": 1500,
        "労働\t局": 1500,
        "保健\t局": 1500,
        "防災\t局": 1500,
        "広報\t局": 1500,
        "情報\t局": 1500,
        "技術\t局": 1500,
        "営業\t局": 1500,
        "管理\t局": 1500,
        "開発\t局": 1500,
        "調査\t局": 1500,
        "統計\t局": 1500,
        "衛生\t局": 1500,
        "港湾\t局": 1500,
        "海事\t局": 1500,
        "航空\t局": 1500,
        "鉄道\t局": 1500,
        "電気\t局": 1500,
        "通信\t局": 1500,
        "出版\t局": 1500,
        "編集\t局": 1500,
        "報道\t局": 1500,
        "監督\t局": 1500,
        "規制\t局": 1500,
        "審査\t局": 1500,
        "国税\t局": 1500,
        "法務\t局": 1500,
        "外務\t局": 1500,
        "内務\t局": 1500,
        "文書\t局": 1500,
        "会計\t局": 1500,
        "印刷\t局": 1500,
        "造幣\t局": 1500,
        "気象\t局": 1500,
        "地方\t局": 1500,
        // と+対峙(過去と逃げずに対峙し/プルートゥと対峙し が 退治し だった。を なら 退治、と なら 対峙。同上)
        "と\t対峙": 2500, "と\t対峙し": 2500, "と\t対峙する": 2500, "と\t対峙した": 2500, "と\t対峙して": 2500,
        // 一説には(一節には だった。同上)
        "一説\tには": 2000,
        // 中には知らない曲も(中+に+走らない に 1400 差で負けていた。ユーザ報告 3695)。中\tには は なかにはいって(中に入って)と
        // 1400 差しか無いので には の後ろの 知らない に付ける
        "には\t知らない": 2000,
        // ほうが/方が の直後に です は来ない(正解はほうがです が 正解は萌芽です にならなかった。learningBOX 検査 3684 の [直す]、3696)
        "ほうが\tです": -2000, "方が\tです": -2000,
        // どんなじ が どんな時 だった(時 は どんな の後では とき と読む。ユーザ指定 3649)
        "どんな\t字": 3000,
        // かおうね が 花王ね だった(ユーザ指定 3649)
        "買おう\tね": 2000,
        // あまりおさないなあ が あまり幼いなあ(あまり→幼い が 733 安い。あまり は打ち消しと結ぶ。ユーザ指定 3649)
        "あまり\t押さない": 1500,
        // (どの+名詞 は組でなく一般の規則 multiClauseDonoNounBonus で支える。3720)
        // かた の seed を 型/形/方 の順にしたら そのかたに が その形に になった。指示の連体詞+方(人)を支える(3654)
        "その\t方": 1500, "あの\t方": 1500, "どの\t方": 1500,
        // てまだな が て+まだ+な(11985)で 手間+だ+な(13952)に勝っていた(ユーザ指定 3654)
        "手間\tだ": 2500,
        // すこしふりだ が 少し振りだ(ユーザ指定 3655)
        "少し\t不利": 2000,
        // あっぱくかんのあるせき が 圧迫感のアル籍(アル→籍 17596 が ある→席 17965 に勝つ。ユーザ指定 3656)
        "ある\t席": 1500,
        // ですませる が で住ませる(ユーザ指定 3661)。で の後は 済ませる(に の後は 住ませる のまま)
        "で\t済ませる": 6000, "で\t済ませ": 6000, "で\t済ませた": 6000, "で\t済ませて": 6000, "で\t済ます": 6000, "で\t済まし": 6000,
        // 傾向あり(傾向有り が先頭だった。3661)
        "傾向\tあり": 2000,
        // とんかつ定食(とんかつ抵触 だった。3661)。料理名+定食
        "とんかつ\t定食": 4000, "トンカツ\t定食": 4000, "豚カツ\t定食": 4000, "カツ\t定食": 4000, "唐揚げ\t定食": 4000,
        "からあげ\t定食": 4000, "唐揚\t定食": 4000, "焼き魚\t定食": 4000, "刺身\t定食": 4000, "生姜焼き\t定食": 4000,
        "ハンバーグ\t定食": 4000, "天ぷら\t定食": 4000, "日替わり\t定食": 4000, "焼肉\t定食": 4000, "焼き肉\t定食": 4000,
        "サバ\t定食": 4000, "鯖\t定食": 4000, "エビフライ\t定食": 4000, "コロッケ\t定食": 4000, "餃子\t定食": 4000,
        // ひれかつていしょく が ひれ+かつて+移植 だった(4134、ユーザ報告)。言語モデルに無いカツ類は misc に登録した
        "ヒレカツ\t定食": 4000, "ロースカツ\t定食": 4000, "チキンカツ\t定食": 4000, "メンチカツ\t定食": 4000, "ハムカツ\t定食": 4000,
        "牛カツ\t定食": 4000, "串カツ\t定食": 4000, "しょうが焼き\t定食": 4000, "ミックスフライ\t定食": 4000,
        // ラーメン二郎三田本店(見た本店 だった。3661)
        "三田\t本店": 3000, "二郎\t三田": 3000,
        // お湯ためながら(オユ は抑制。ため はかなを先に、2 番目は 溜め。3661)
        "お湯\tため": 2500, "お湯\tためる": 2500, "お湯\tためて": 2500,
        // やくよりも は 役よりも の次に 焼くよりも(ユーザ指定 3661)
        "焼く\tよりも": 800,
        // learningBOX 検査 3661 の備考なしの指摘: 樽+助詞(足るから だった)、が/で+占め(閉めています だった)、述語+香り(薫 だった)
        "樽\tから": 2500, "樽\tが": 2500, "樽\tまたは": 2500, "樽\tで": 2500, "樽\tに": 2500, "樽\tの": 2500, "樽\tを": 2500,
        "が\t占め": 2500, "で\t占め": 2500, "が\t占める": 2500, "で\t占める": 2500, "が\t占めて": 2500, "が\t占めます": 2500,
        "が\t占めています": 2500, "が\t占めており": 2500, "で\t占められ": 2500, "で\t占めて": 2500, "が\t占めた": 2500,
        // とともに(と共に だった)、Cru/クリュ+助詞(くりゅが だった。learningBOX 検査 3661)
        // とともに は と+とも+に に分かれ 共+に が勝っていた(ともに のノードが無い。3667)。かな とも+に だけ加点
        "とも\tに": 2000,
        // 由来のかおりです が 由来+のか+おり+です だった(香り→です の bigram が無い。learningBOX 検査 3668)
        "香り\tです": 1500, "のか\tおり": -3000,
        // 〜か選んでください(団体+帰らん+で+ください だった)、樽熟成による香り(薫)、問いの条件(刀伊)、
        // 生産量最少/人口最少(最小)、柾目取り(柾目鳥)。learningBOX 検査 3670
        "か\t選んで": 2000, "か\t選ん": 2000, "か\t選び": 2000, "選んで\tください": 2000, "による\t香り": 1500, "問い\tの": 1500,
        // 助詞+動詞の連用形(アロマを多持/能力を尻/湾に綿糸/ビンに積め/エッセンスなどを桑江 だった)、
        // 丸い石(丸井医師)、低亜硫酸(貞)。learningBOX 検査 3671
        "を\t保ち": 3000, "を\t知り": 3000, "に\t面し": 3000, "に\t詰め": 3000, "を\t加え": 3000,
        "丸い\t石": 3000, "低\t亜硫酸": 3000,
        // 筋肉食っても(菌+に+括っても だった。助詞直後の派生の定額に負ける。ユーザ報告 3672)
        "筋肉\t食って": 2500, "筋肉\t食っ": 2500,
        // learningBOX 検査 3678 の確認表(ユーザ判定): 高貴品種/細かく裁断/煮て調理/遅くまで待ち/特有な芳香/〜川左岸/〜海/貴腐+神 を下げる
        "高貴\t品種": 3000, "細かく\t裁断": 3000, "細かく\t裁断し": 3000, "煮て\t調理": 3000, "まで\t待ち": 4000, "特有な\t芳香": 4000, "川\t左岸": 3000,
        "リグーリア\t海": 3000, "アドリア\t海": 3000, "エーゲ\t海": 3000, "ティレニア\t海": 3000, "イオニア\t海": 3000, "カスピ\t海": 3000,
        "バルト\t海": 3000, "カリブ\t海": 3000, "貴腐\t神": -5000,
        // では/じゃ+無い は かな(有る に言い換えられない否定。では無い が先頭だった。ユーザ指定 3678)
        "では\t無い": -5000, "では\t無く": -5000, "では\t無かった": -5000, "では\t無くて": -5000, "では\t無ければ": -5000,
        "じゃ\t無い": -5000, "じゃ\t無く": -5000, "じゃ\t無かった": -5000,
        // 山岳帯(山岳対/山岳タイ)、クリュに/クリュ名(かな)。learningBOX 検査 3674
        "山岳\t帯": 3000, "Cru\tに": 3000, "Cru\t名": 3000,
        // 晴天率(聖典率 だった)、文頭の 日+で(比でもあります だった。比→で だけ LM の実績がある)。ユーザ報告 3680
        "晴天\t率": 2000, "日\tで": 1500,
        // learningBOX 検査 3684 の [直す](ユーザ指定): 北から(来たから)、天から(点から)、中央台地、非常に暑く、触感および、
        // 海風や霧(斬り)、〜に面する州で(集で)、麹で(工事で)、伝わる飲み方(伝わるの見方)、萌芽の(方がの)
        "北\tから": 1500, "天\tから": 1000, "中央\t台地": 2000, "非常に\t暑く": 3000, "触感\tおよび": 4000, "や\t霧": 1500,
        "州\tで": 1000, "伝わる\t飲み方": 4000, "萌芽\tの": 2000, "出荷した\t年": 3000, "指定された\t年": 3000, "された\t年": 2500, "酸度\tや": 3000, "堆積した\t生地": 3000, "やや\t酸": 3000, "された\t船名": 3000, "字\t型": 3000, "認証\tは": 2000,
        // H字(えいちじ)は辞書の 1 語なので 字\t型 の加点が届かず、叡智+字+型 に負けていた(えいちじがたたんしょうせんていは が
        // 叡智字型短梢剪定は。learningBOX 検査 3684 の [直す]、3692 で判明)
        "H字\t型": 3000, "と\tCalamin": 3000, "な\t赤": 2000, "な\t貴腐": 2000,
        // learningBOX 検査 3693 の [直す]: 規定はありませんが(有馬線が)、全ぶどう中(全部道中)、粒ごと(粒子と)、圧搾後に主醗酵(二種醗酵)、
        // ふくよかさが(ふくよか差が)、地理的表示なしワイン(梨ワイン)、ぶどうそのものに(ぶどう園ものに。その+もの と同点だった)
        "ありません\tが": 1000, "全\tぶどう": 4000, "粒\tごと": 1000, "主\t醗酵": 1500, "主\t発酵": 1500, "ふくよか\tさ": 1000,
        "表示\tなし": 2000, "地理的表示\tなし": 2000, "その\tもの": 1500,
        // 赤ワインのみを(赤ワインの身を。差 242。のみ\tを にすると 自分の身を守る が 自分のみを守る に崩れたので、ワインの語の直後だけ)、
        // ワインにとって(ワイン似とって→似 を減点したら ワイン煮とって)、他のぶどうにも(他の不どうにも/無どうにも: どうにも の curated 床)
        "赤ワイン\tのみ": 500, "白ワイン\tのみ": 500, "ワイン\tのみ": 500, "に\tとって": 1500, "の\tぶどう": 1500,
        // 運搬をしていました(を+指定+増した。し+て+いました は文末で た に負けた)。1 字の接頭 不 の後ろに かな の副詞は立たない
        "て\tいました": 1000, "不\tどうにも": -3000,
        // 熟成するにつれて(に連れて)、広範囲にわたって(に渡って)。範囲・推移の複合助詞はかな(教材 にわたっ 5:に渡っ 2)
        // につれて は 連れて の 1500(て形のクランプ)に 2500 負けるので厚め。母に連れて行かれた も につれて になるが、かなは誤りではない
        "に\tつれて": 3000, "に\tわたって": 1000, "に\tわたり": 1000, "に\t連れて": -1000,
        // learningBOX 検査 3693 の確認表(2 回目の回答、ロジックの節)の [直す]。前後の語で決まる同音語(白/城、硬度/高度、
        // 期間/機関、飲用/引用、生地/記事、落果/落下、臨む/望む、香り/薫、電灯/伝統、辛い/つらい、果房/果帽 等)
        "な\t白": 2000, "白\tのみ": 2000, "用いた\t白": 2000, "硬度\tによる": 2000, "待つ\t期間": 2000,
        "飲用される\tべく": 3000, "付着して\t軟化し": 2000, "落果させる\tカビ由来": 2000, "持って\t臨む": 2000,
        "生まれる\t香り": 2000, "白熱\t電灯": 3000, "買い手\tは": 2000, "辛い\t料理": 3000, "理想\t都市": 2000,
        // 雄町(酒米)は お待ち(misc の curated、2818)に 3200 負けるので厚め。お待ちに/お待ちください は です が続かない
        "雄町\tです": 6000, "フィロキセラ\t耐性": 3000, "漉した\tもの": 1500, "多く\t降ります": 2000, "萌芽\tは": 2000,
        "相性\tが": 800, "誤っている\tもの": 2000, "ぶどう\t果房": 5000, "醸造アルコール\t使用量": 3000, "貴腐菌\tが": 3000,
        "数時間\t静置し": 3000, "萎凋\tとは": 3000,
        // 果皮やもろみ: 教材の もろみ 4 回はすべて や の直後(や醪 は 1 回)。もろみ の seed は 醪 先頭(醪 85 回)
        "や\tもろみ": 3000,
        // ことよね(事よね だった。文頭の 事/こと の差 112 を よね が埋めない)。ユーザ報告 3681
        "こと\tよね": 600, "こと\tよねー": 600,
        // たちばなのはず(立花のはず だった。立花→の は人名で LM の実績が強い)。橘 を先頭、橘花 を 2 番目に(ユーザ指定 3682)
        "橘\tの": 3000, "橘花\tの": 2500,
        // まとも+な(もっとまともな が もっと的もな だった。まとも は形容動詞。ユーザ報告 3686)
        "まとも\tな": 3000, "もっと\tまとも": 1500,
        // 程度の副詞+くらい は 暗い(ずいぶんくらいのかな が かな だった。助詞の くらい は名詞・指示語に付く。ユーザ報告 3683)
        "ずいぶん\tくらい": -1500, "随分\tくらい": -1500, "とても\tくらい": -1500, "かなり\tくらい": -1500, "すごく\tくらい": -1500, "非常に\tくらい": -1500, "大変\tくらい": -1500, "たいへん\tくらい": -1500, "実に\tくらい": -1500, "やけに\tくらい": -1500, "妙に\tくらい": -1500, "相当\tくらい": -1500,
        // 仕上げ+加工(仕上げ果梗。ワイン用語優先オフでも 果梗 だった。3812、ユーザ指摘)
        "仕上げ\t加工": 4000,
        // ぶどう+果実(カビが+ぶどうかじつ が ブドウ科+実。3812、ユーザ指摘)
        "ぶどう\t果実": 4000, "ブドウ\t果実": 4000, "葡萄\t果実": 4000,
        "生産量\t最少": 3000, "人口\t最少": 3000, "柾目\t取り": 3000, "板目\t取り": 3000,
        // ワインの専門語の隣接の組(learningBOX 検査 3669。前後の語で決まる場合だけ)
        "数時間\t静置": 3000, "交配\t品種": 3000, "呼ばれる\t呼称": 3000, "還元\tによる": 2000, "暑く\t乾燥": 2000,
        "ぶどう\t果粒": 5000, "ブドウ\t果粒": 3000, "による\t虫害": 2000, "リキュール\t添加": 3000,
        "つぶす\t工程": 3000, "潰す\t工程": 3000, "果皮\tから": 1500,
        // Cru+です/と/数(くりゅです/くりゅとぷるみえ/くりゅすう が かな だった。3667)
        "Cru\tです": 3000, "Cru\tと": 3000, "Cru\t数": 3000,
        "と\tともに": 3000, "Cru\tが": 3000, "Cru\tで": 3000, "Cru\tの": 3000, "Cru\tは": 3000, "Cru\tを": 3000,
        "よる\t香り": 2000, "広がる\t香り": 2000, "現れる\t香り": 2000, "する\t香り": 2000, "立つ\t香り": 2000,
        // ワインの語彙(vin)にあるが連文節で LM の一般語に負ける語+助詞(浦東/自今/根性/戦果/原産/終了/寄付/整地 だった。learningBOX 検査 3662)
        "補糖\tが": 3000, "補糖\tの": 3000, "補糖\tは": 3000, "補糖\tを": 3000, "補糖\tです": 3000,
        "自根\tで": 3000, "自根\tの": 3000, "自根\tが": 3000,
        "混醸\tが": 3000, "混醸\tは": 3000, "混醸\tし": 3000, "混醸\tを": 3000, "混醸\tで": 3000, "混植\t混醸": 3000,
        "選果\tが": 3000, "選果\tを": 3000, "選果\tは": 3000,
        "減酸\tは": 3000, "減酸\tが": 3000, "減酸\tを": 3000, "減酸\t不可": 3000, "減酸\t以外": 3000,
        "収量\tが": 3000, "収量\tは": 3000, "収量\tを": 3000, "収量\t多め": 3000, "収量\t少なめ": 3000,
        "貴腐\tぶどう": 3000, "貴腐\tワイン": 3000, "貴腐\tの": 3000, "貴腐\tと": 3000,
        "時間\t静置": 3000, "静置\tし": 3000, "静置\tする": 3000,
        // と呼ばれ が と喚ばれ だった(同じ検査)。生産地域名呼称/産地呼称
        // 5000もこなした(も熟した/モコナした だった。ユーザ報告 3663)
        // 写真は向きを(写真は+無+気を だった。ユーザ報告 3664)
        "向き\tを": 2000, "は\t向き": 1500, "が\t向き": 1500, "も\t向き": 1500,
        "も\tこなした": 3000, "も\tこなし": 3000, "も\tこなして": 3000, "も\tこなす": 3000,
        "と\t呼ばれ": 3000, "とも\t呼ばれ": 3000, "と\t呼ばれる": 3000, "名\t呼称": 3000, "産地\t呼称": 3000,
        // なはのけいさつけん が 那覇の警察権(の→警察権 6157 の Wikipedia 実績。ユーザ指定 3649)
        "の\t警察犬": 1500,
        // いっとう の seed 先頭を 一頭 にしたので文中の 一等になった/一頭の牛 を対で支える(3649)
        "一等\tに": 1200, "一頭\tの": 1200,
        // 砂糖なし(佐藤なし だった。同上)
        "砂糖\tなし": 2000, "砂糖\t無し": 2000,
        // 催促が(さいそくがきていた→最速が来ていた だった。来る はカ変で連語表が扱えないので助詞との対で。同上)
        "催促\tが": 1500, "催促\tを": 1500, "催促\tの": 1500, "催促\tに": 1500, "催促\tも": 1500,
        // 非+変成岩(日変成岩 だった。1 字の 日 が 非 より安い。同上)
        "非\t変成岩": 2000,
        // learningBOX 検査 3697 の確認表の [直す](3715)。長野の(永野 の。語は 長野 5353 < 永野 6052 だが、姓の後ろの の の
        // 実績 永野→の 1354 < 長野→の 2136 で逆転していた)、北半分(来た)、低温や多雨(タウ)、開発年/認定年(念)、
        // フランス語で+Buttage(フランス語+Débuttage)、各ワイナリー/各スピリッツ(核)、カヌレ型(方)、
        // 位置する緯度(井戸。位置+する に割れる)、県内初(発。ユーザ指摘: 県内 なら 初 の見込みが高い)、地理的構成(後世)、モルです(漏る)、
        // 全麹仕込み/段仕込み(ダン は ダン+仕込み が 3100 安い)、熊本県球磨川(熊川)、搾った酒(絞った)、川の上流/上流から(蒸溜)、
        // 中流から(駐留)、流れ出る川(皮)、湧き出る名水(ルメイ水)、広める中で(仲)、
        // 広がる街(待ち)、豊満かつ(放漫)、Pais種/パイス種(酒)、
        // 台木として(代議)、使われる樽です(足る を下げると 樽で素)、足るを知る(足る を下げた分を戻す)、氷見の(日見 を下げると 氷見野)、またがる呼称(故障)、
        // 冷たい海流(詰めたい)、香り成分(香成分)
        "長野\tの": 1500, "北\t半分": 3000, "や\t多雨": 2000, "開発\t年": 2000, "認定\t年": 2000, "フランス語\tで": 1500,
        "各\tワイナリー": 3000, "各\tスピリッツ": 3000, "カヌレ\t型": 3000, "cannelé\t型": 3000,
        "する\t緯度": 2000, "県内\t初": 2000, "地理的\t構成": 3000, "モル\tです": 2000,
        "全麹\t仕込み": 3000, "段\t仕込み": 5000, "熊本県\t球磨川": 3000, "搾った\t酒": 3000,
        "川\t上流": 3000, "ロワール川\t上流": 3000, "上流\tから": 1500, "中流\tから": 1500, "流れ出る\t川": 3000,
        "湧き出る\t名水": 3000, "広める\t中": 2000, "広がる\t街": 2000,
        "豊満\tかつ": 2000, "Pais\t種": 3000, "パイス\t種": 3000,
        "台木\tとして": 2000, "樽\tです": 2000, "足る\tを": 3000, "氷見\tの": 1500, "またがる\t呼称": 2000, "冷たい\t海流": 2000,
        "香り\t成分": 2000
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
    // 表層が形ごとに違うので multiClauseBigramPairBonuses(完全一致)では拾えない。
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
        for (key, bonus) in multiClauseBigramPrefixPairBonuses {
            // 後ろが空の組(等しく\t = 後ろに何か語が続けば)を捨てないよう空の部分も残す(4068)
            let parts = key.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            byPrev[String(parts[0]), default: []].append((String(parts[1]), bonus, false))
        }
        // 目的語で決まる動詞の表の 助詞なしの組(時間計って/靴下履いて。3779)も同じ引きに合流する
        for entry in multiClauseObjectVerbAdjacentBonuses {
            byPrev[entry.noun, default: []].append((entry.head, entry.bonus, true))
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
    static let multiClauseObjectVerbAdjacentBonusesByNoun: [String: [(head: String, bonus: Int)]] = {
        var byNoun: [String: [(head: String, bonus: Int)]] = [:]
        for entry in multiClauseObjectVerbAdjacentBonuses {
            byNoun[entry.noun, default: []].append((entry.head, entry.bonus))
        }
        return byNoun
    }()
    // 隣り合う語の加点表 - (前の語の表記→次の語の表記の頭 に加点。副詞+動詞・助詞+動詞・複合語 等。助詞なしの 名詞+動詞
    // (時間計って/靴下履いて/この道通ってて)は目的語で決まる動詞の表(manual.json の particles に "")へ移した。3779)
    static let multiClauseBigramPrefixPairBonuses: [String: Int] = [
        // 何と+書く(なんとかく が なんとか句、なんとか区。書き は なんとか来ます と読みが同じなので入れない。4255、ユーザ報告)
        "なんとか\t句": -6000, "なんとか\t区": -6000, "なんとか\t九": -6000, "なんとか\t苦": -6000, "なんとか\t板": -6000, "なんとか\t射手": -6000, "なんとか\t毳": -6000, "なんとか\t毛羽": -6000,
        "なんとか\t枯れ": -6000, "なんとか\t涸れ": -6000, "なんとか\t嗄れ": -6000, "何とか\t句": -6000, "何とか\t区": -6000, "何とか\t九": -6000, "何とか\t苦": -6000,
        "何とか\t板": -6000, "何とか\t射手": -6000, "何とか\t毳": -6000, "何とか\t毛羽": -6000, "何とか\t枯れ": -6000, "何とか\t涸れ": -6000, "何とか\t嗄れ": -6000,
        "何と\t書く": 4000, "何と\t書け": 4000, "何と\t書こ": 4000, "何と\t書か": 4000, "何と\t書い": 8000, "なんと\t書く": 4000, "なんと\t書け": 4000, "なんと\t書こ": 4000,
        "なんと\t書か": 4000, "なんと\t書い": 8000,
        // 雪道 を先にするため 幸道 を下げた(multiClauseHomophoneDemotionsByReading)ので、敬称の前は人名に戻す(4230)
        // 体感+気温/時間/速度(たいかんきおん が Taycan気温 だった。体感温度 と同じ。車の Taycanに乗る は変えない。4231、ユーザ報告)
        "丹波\t焼き栗": 6000, "大内\t塗り絵": 6000,  // 丹波焼・大内塗 の登録で 丹波焼ぐり・大内塗画 になった(4232)
        "体感\t気温": 6000, "体感\t時間": 6000, "体感\t速度": 6000, "体感\t湿度": 6000, "体感\tゲーム": 6000, "体感\t的": 6000,
        "幸道\tさん": 400, "幸道\t君": 400, "幸道\tくん": 400, "幸道\t様": 400, "幸道\tさま": 400, "幸道\tちゃん": 400,
        // 空+よう/用/様(くうように が 空用に だった。食うように を先に。4066、ユーザ報告)
        "空\tよう": -6000, "空\t用": -6000, "空\t様": -6000,
        // 抹茶+助詞・味/色 など(まっちゃが が 待っちゃが だった。待っちゃ の後ろに来るのは だめ/いけない/いや の類だけ。4221、ユーザ報告)
        "抹茶\tが": 2500, "抹茶\tを": 2500, "抹茶\tに": 2500, "抹茶\tは": 2500, "抹茶\tも": 2500, "抹茶\tの": 2500, "抹茶\tで": 2500,
        "抹茶\tと": 2500, "抹茶\tや": 2500, "抹茶\tから": 4000, "抹茶\t味": 2500, "抹茶\t色": 2500, "抹茶\t系": 2500, "抹茶\t風味": 2500,
        "抹茶\tラテ": 4000, "抹茶\tアイス": 2500, "抹茶\tケーキ": 2500, "抹茶\tプリン": 2500, "抹茶\tチョコ": 2500,
        // と+仲(となかがいい。4083、ユーザ報告)
        "と\t仲": 1500,
        // の+綴じ(本の綴じ/書類の綴じ方。閉じ は の の後ろに来ない。4089)
        "の\t綴じ": 2000,
        // しまう/ちゃう/じゃう+県(しまうけん が しまう県 だった。動詞に続く けん は 件。4090、ユーザ指定)
        "しまう\t県": -3000, "ちゃう\t県": -3000, "じゃう\t県": -3000,
        // 名(な)+等(ら)の読みの合成(ふるいきしゅなら が 古い機種名等 だった。4092、ユーザ指定)
        "名\t等": -4000,
        // し(する)+辿り(したどりに が し辿りに だった。下取りに を先頭に。4092、ユーザ指定)
        "し\t辿": -4000,
        // あげる+予算(かってあげるよさん が 買ってあげるよさん だった。4092、ユーザ指定)
        "あげる\t予算": 2000,
        // 発行+機能/日/元/者 など(はっこうきのう が 醗酵昨日/醗酵機能 だった。はっこう は 醗酵 が先頭の指定(2880、加点 5500)なので、
        // 発行 としか組まない語は組で上げる。4102、ユーザ報告)
        "発行\t機能": 3500, "発行\t日": 3500, "発行\t元": 3500, "発行\t者": 3500, "発行\t部数": 3500, "発行\t済": 3500,
        "発行\t手数料": 3500, "発行\t枚数": 3500, "発行\t所": 3500,
        // 聖者/生者/正邪+ない(せいじゃない/きみのせいじゃない が 聖者ない だった。せい(所為)+じゃない を先に。4093、ユーザ指定)
        "聖者\tな": -5000, "聖者\t無": -5000, "生者\tな": -5000, "生者\t無": -5000, "正邪\tな": -5000, "正邪\t無": -5000,
        // この/その/あの+ママ(このまま が このママ だった。一括チェック 4094)
        "この\tママ": -4000, "その\tママ": -4000, "あの\tママ": -4000,
        // よく使う言い回しの一括チェック(4094)
        "招致\tいた": -3000, "招致\t致": -3000, "置き\t聞か": -4000, "あり\t増せ": -5000, "編者\tな": -5000, "編者\t無": -5000, "月\t次第": -3000,
        "お\t聞か": 3000, "得意\tな": 2000,
        // よく使う言い回しの一括チェック 2 回め(4095)
        "後\t面倒": -4000, "後\t不明": -4000, "後\t以来": -4000, "後\t依頼": -4000,
        "置き\t課せ": -5000, "置き\t利かせ": -4000, "置き\tかせ": -4000, "語\t不明": -4000, "移行\tね": -3000, "何\t罹": -4000, "持って\t粋": -4000,
        "雨\tフル": -4000, "雨\t振": -3000, "雨\t降": 2000,
        "件\tなん": 3000, "以降\tね": -3000, "何\t掛か": -4000, "傘\t持": 3000,
        "今井\t道中": -5000, "今\t移動": 2500, "雪\t月": -5000, "が\tコム": -3000,
        // 言い回しの検査(4103)。副詞+着く(もうすぐつくよ/もうついた/やっとついた/そろそろつくよ が 付く だった。語だけの つく は 着く が先頭)
        "すぐ\t着": 1500, "もう\t着": 1500, "やっと\t着": 1500, "そろそろ\t着": 1500,
        // に+会おう(ひさしぶりにあおうよ が 合おうよ)、何+係って(なにかかってくるものある が 何係ってくる…。何か+買って を先に)
        "に\t会お": 1500, "何\t係": -4000,
        // 助詞なしの 風呂+沸く、予定+空く(おふろわいたよ が お風呂湧いたよ、よていあいてる が 予定開いてる)
        "風呂\t沸": 2000, "お風呂\t沸": 2000, "湯\t沸": 2000, "お湯\t沸": 2000, "予定\t空": 2000,
        // 小説の全文の検査(4105)。の+感じ(はんどるのかんじが が ハンドルの漢字が。の→漢字 は Wikipedia の記事で強い。語だけの かんじ は 感じ が先頭)、
        // いい+気分(いいきぶんだ が いい紀文だ)、熱い+湯/茶(あついゆ が 厚い湯)
        "の\t感じ": 1500, "な\t感じ": 1500, "いい\t気分": 3000,
        "熱い\t湯": 2500, "熱い\tお湯": 2500, "熱い\t風呂": 2500, "熱い\tお茶": 2500, "熱い\t茶": 2500, "熱い\tコーヒー": 2500,
        "熱い\tシャワー": 2500, "熱い\tスープ": 2500,
        // 小説の全文の検査 2 回め(4106)。熱い+日差し/太陽/鉄板(厚い日差し だった)、色+塗る(しろくぬった が 白く縫った)、
        // 視界+いっぱい(司会いっぱいに)
        "熱い\t日差し": 2500, "熱い\t陽": 2500, "熱い\t太陽": 2500, "熱い\t鉄板": 2500, "熱い\t砂": 2500, "熱い\t風": 2500,
        "熱い\t空気": 2500, "熱く\t焼け": 2500,
        "白く\t塗": 2500, "黒く\t塗": 2500, "赤く\t塗": 2500, "青く\t塗": 2500, "黄色く\t塗": 2500, "薄く\t塗": 2500, "厚く\t塗": 2500,
        "視界\tいっぱい": 3000,
        // でかい(登録語の床 1500)+わ+すると(同)が で+会話する+と に勝っていた(でかいわすると がかなのまま。でかいわする は で会話する。
        // 4107、ユーザ報告)。終助詞の わ の直後に接続詞の すると は続かない。これだけだと でかい+和/羽+すると に替わるので、
        // サ変の 〜する の直後の と(multiClauseToAfterSuruVerbCost)と対で
        "わ\tすると": -3000,
        // 小説のひらがなだけの断片の検査(4111)。おなかすいた が お腹吹田、どういくの が 同生野、さきへいきなさい が 先平気な差異、
        // ついこないだ が 追呼凪いだ だった
        "お腹\t吹田": -5000, "おなか\t吹田": -5000, "腹\t吹田": -5000, "お腹\tすい": 1500,
        "ぱっと\t見": 3000, "どっと\t疲れ": 3000, "ふらっと\t出かけ": 3000, "ふらっと\t出掛け": 3000,
        "どう\t行": 3000, "わっと\t泣": 3000, "ざっと\t洗": 5000, "ざっと\t荒": -3000, "ざっと\t粗": -3000,
        // 地名の Sonoma(そのま)が そのまま を跨いでいた(そのままじっとしていた が Sonomaまじっとしていた。4111)。ま で始まる語の前だけ
        // 下げる(ソノマの各カウンティ/ナパでもソノマでも は変えない)
        "Sonoma\tま": -5000, "ソノマ\tま": -5000, "ワット\t数": 4000, "へ\t行": 1500, "つい\tこないだ": 3000,
        // 視界 と同じ形の残り(4111): 洗った髪、音量で鳴る
        "洗った\t髪": 3000, "濡れた\t髪": 3000, "長い\t髪": 1500,
        // 小説の全文の検査の残り(4112)。あのおんなは が あのオン那覇(オン+那覇 に 110 負け)、あんまりね が 案マリネ、
        // いこうとした が 以降とした、あっというまにこうなってしまった が あっという間2個耕ってしまった、
        // あるいてもごふんとかかりません が 歩いても5分とか借りません(N分とかからない は決まった言い方。否定の形だけ)、
        // びんせんさんまいに が ビン1003枚に(びん+せんさんまい。ビン/便/瓶 の直後の 100x/千x を下げる)
        "女\tは": 1500, "あんまり\tね": 3000, "行こう\tと": 2500, "行こう\tとして": 4000, "あっという間\tに": 3000,
        "と\tかかりません": 3000, "と\tかからな": 3000, "と\t掛かりません": 3000, "と\t掛からな": 3000,
        "ビン\t100": -4000, "便\t100": -4000, "瓶\t100": -4000, "びん\t100": -4000,
        "ビン\t千": -4000, "便\t千": -4000, "瓶\t千": -4000, "びん\t千": -4000,
        "便箋\t1": 2500, "便箋\t2": 2500, "便箋\t3": 2500, "便箋\t4": 2500, "便箋\t5": 2500, "便箋\t6": 2500, "便箋\t7": 2500,
        "便箋\t8": 2500, "便箋\t9": 2500, "便箋\t何": 2500,
        // してたとこなんだ が してたとコナンだ(と を下げると 田堵+コナン。田堵 は同音の引き下げで)
        "と\tコナン": -3000, "とこ\tな": 2000,
        // 名詞の やめ+だ(もうやめだ が 毛+や+目+だ に 200 負けていた。4116)
        "やめ\tだ": 1500, "もう\tやめ": 2500,
        // 小説の検査(4118): 視界全体、自信たっぷり
        "視界\t全体": 3000, "自信\tたっぷり": 3000,
        // 引用の後ろの いった/いって は 言う(なんていってる が なんて行ってる だった。小説の検査 4120)。と は 友達と行った があるので入れない
        // こう/ああ+いった は こういった場所(連体の かな)と ぶつかるので入れない
        "なんて\t言っ": 3000, "って\t言っ": 4500,
        // 比較の まし+です/だ(ずいぶんましですよ が ずいぶんマシですよ。かな+かなの区間の値上げで マシ に回っていた。4120)
        "まし\tです": 4500, "まし\tだ": 3000,
        // 形容詞+字(おおきなじで が 大きな時で、しろいじ が 白い時 だった。LM は 時 を とき の使い方の分まで数える。4120、ユーザ指摘)
        "大きな\t字": 3000, "小さな\t字": 3000, "白い\t字": 3000, "黒い\t字": 3000, "赤い\t字": 3000, "青い\t字": 3000, "太い\t字": 3000, "細い\t字": 3000, "汚い\t字": 3000, "綺麗な\t字": 3000, "きれいな\t字": 3000, "丁寧な\t字": 3000, "下手な\t字": 3000, "上手な\t字": 3000,
        // 人を数える ひとり/ふたり の前は人(なみひとりが が 波一人が だった。波/並み は人でない。4120、ユーザ指摘)
        "波\tひとり": -4000, "波\tふたり": -4000, "波\t一人": -4000, "波\t二人": -4000, "並み\tひとり": -4000, "並み\tふたり": -4000,
        "波\t1人": -4000, "波\t2人": -4000, "並み\t1人": -4000, "並み\t2人": -4000, "波\t独り": -4000,
        // 系+位置/一/市(けいいち の切り違い。圭市 を下げると語だけの けいいち で表に出た。4120)
        "系\t位置": -4000, "系\t一": -4000, "系\t市": -4000,
        "ナミ\tひとり": 4000, "ナミ\tふたり": 4000, "ナミ\t1人": 4000, "ナミ\t2人": 4000, "ナミ\t一人": 4000, "ナミ\t二人": 4000,
        // 数の並びの じゅう は 十(にじゅうなな が 二重七 だった。4120)
        "二重\t一": -4000, "二重\t二": -4000, "二重\t三": -4000, "二重\t四": -4000, "二重\t五": -4000, "二重\t六": -4000, "二重\t七": -4000, "二重\t八": -4000, "二重\t九": -4000, "三重\t一": -4000, "三重\t二": -4000, "三重\t三": -4000, "三重\t四": -4000, "三重\t五": -4000, "三重\t六": -4000, "三重\t七": -4000, "三重\t八": -4000, "三重\t九": -4000,
        // 濃い+色のカタカナ(こいぶるー が 恋blue だった。4120、ユーザ報告)
        "濃い\tブルー": 4000, "濃い\tグリーン": 4000, "濃い\tピンク": 4000, "濃い\tグレー": 4000, "濃い\tオレンジ": 4000, "濃い\tブラウン": 4000,
        "濃い\tパープル": 4000, "濃い\tネイビー": 4000, "濃い\tベージュ": 4000, "濃い\tレッド": 4000, "濃い\tイエロー": 4000,
        // のうちわけが が 農地訳が だった(のうちわけ/のうちわけは は の内訳。4117、ユーザ報告)
        "の\t内訳": 2500, "農地\t訳": -4000, "農地\tわけ": -4000, "農地\t分け": -4000,
        // 事故/災害+による/の+さんじ は 惨事(じこによるさんじは が 事故による参事は だった。単文節の並びは 参事 先頭のまま。4123、ユーザ指摘)
        "による\t惨事": 3000, "よる\t惨事": 3000, "事故\t惨事": 3000, "災害\t惨事": 3000, "大\t惨事": 3000,
        // 区切りの誤り(小説の検査。4124): ことしはいやよ が 事支配やよ、はがきにかき が 葉書に下記(下記 は 下記に/下記の の形で使う)
        "事\t支配": -4000, "こと\t支配": -4000, "に\t下記": -3000,
        "松\tうち": -3000, "松\t家": -3000, "さあ\t行こ": 3000,
        // 区切りの誤り(小説の検査。4125): なつはやがておわり が 夏はやがて尾張、ひがさしている が 日傘している
        "やがて\t尾張": -3000, "て\t尾張": -3000, "日傘\tし": -3000,
        // きれいなこえだ が きれいな子+枝(→小枝)。子枝 は語でない
        "子\t枝": -3000,
        // ごろはいい が ごろ廃位(王の廃位 は変えない。2886 の指定)
        "ごろ\t廃位": -4000,
        // さわだが が 沢だが(姓の 沢田 を割る。4127)
        "沢\tだ": -2500,
        // おすすめで/おすすめも が お+勧め+で に割れ、おすすめ の seed の順(お薦め が先頭)を外れていた(4128、ユーザ報告: 振動)
        "お\t勧め": -3000, "お\t薦め": -3000, "お\t奨め": -3000,
        // 小説の検査の『区切りが違う』から(4129)。前の語と組んでは使わない並び
        // しりへの/しりが が 知り+へ/が(尻)、まるでしの が 丸+弟子、まるいうきが が 丸+言う気、じこのときに が 時+この(事故の)、
        // きっておとされた が 切手+落とされ、ぶろっくへいで が ブロック+折いで、あいだならしつづけ が 間+奈良市、
        // でていたかった が で+手痛かった、ゆうぐれがちかいせい が 勝ち+改正、ぼくとふゆみ が 僕+都、でんわして が 出ん+和、
        // めもとや が 目+本谷、もうふはかして が 毛布+穿かし、まるいうき が 丸い+雨季、
        // たきびの が た+吉備、ろうかのおくに が の+置く、おまえにいわれ が お前+兄+割れ
        "知り\tへ": -3000, "知り\tが": -3000, "丸\t弟子": -4000, "まる\t弟子": -4000, "丸\t言う": -3000, "まる\t言う": -3000,
        "時\tこの": -3000, "字\tこの": -3000, "地\tこの": -3000, "切手\t落": -3000, "切手\t墜": -3000, "切手\t殞": -3000,
        "ブロック\t折": -3000, "間\t奈良": -3000, "で\t手痛": -6000, "勝ち\t改正": -4000, "がち\t改正": -4000,
        "僕\t都": -3000, "ぼく\t都": -3000, "出ん\t和": -4000, "でん\t和": -4000, "目\t本": -3000,
        "毛布\t穿": -3000, "毛布\t捌": -3000,
        "丸い\t雨季": -3000, "丸い\t雨期": -3000, "丸い\t右記": -3000, "た\t吉備": -4000,
        "丸\tいう": -3000, "丸\t云う": -3000, "丸\t謂う": -3000, "まる\tいう": -3000, "の\t置く": -3000,
        "お前\t兄": -3000, "御前\t兄": -3000,
        // 小説の検査の『区切りが違う』その5(4131)
        // とうわくぎみにいう が 当惑気味+兄+埋まり、みちにまよった が 満ち+に、かこまれたたかい が 囲まれ+戦い、
        // みしらぬまち が 見知らぬ+待ち、ないすずしさ が 内+涼しさ、ふとかなしく が 府+と、あるかれの が 歩かれ+の、うえへ が 植え+経、
        // がっこうって が がっこ+打って、はるさきにはきけるな が 吐き気+ルナ、ふるいみんか が 古+移民、むこうまであるき が ある+気
        "気味\t兄": -3000, "満ち\tに": -3000, "囲まれ\t戦": -3000, "見知らぬ\t待ち": -3000, "内\t涼": -3000, "内\t凉": -3000,
        "府\tと": -3000, "負\tと": -3000, "歩かれ\tの": -3000, "植え\t経": -4000, "上\t経": -4000, "飢え\t経": -4000, "うえ\t経": -4000, "がっこ\t打っ": -3000, "がっこ\t売っ": -3000, "がっこ\t撃っ": -3000, "吐き気\tルナ": -4000, "吐き気\tる": -4000, "古\t移民": -4000,
        "ある\t気": -3000,
        // 小説の検査の『区切りが違う』その6(4132)
        // そういいきれる が 相違+生きれる、ひとなつ が 人+夏
        "相違\t生": -3000, "人\t夏": -3000,
        // よこへまわり が 横へ周り(4133、ユーザ指摘)
        "へ\t周り": -2000,
        // 小説の検査の『区切りが違う』その7(4134)。そのひとこと が その+人+こと
        "人\tこと": -3000,
        // 小説の検査の『区切りが違う』その8(4136)。色気が が 色+怪我、ひくいだい が 低い+代、ひとがきれる が 人垣+れる、みのかるさ が 美濃+軽さ、
        // きたあき が 北+秋、いぶくろ が 外部+黒、あらいこきゅう が 新井/荒井+呼吸、もろにてんとう が もろに+店頭/点灯、なくような が 無く+よう
        "色\t怪我": -3000, "低い\t代": -3000, "人垣\tれ": -3000, "美濃\t軽": -3000, "北\t秋": -3000, "外部\t黒": -3000,
        "新井\t呼吸": -3000, "荒井\t呼吸": -3000, "もろに\t店頭": -3000, "もろに\t点灯": -3000, "無く\tよう": -2000,
        // その9(4137)。場所+へいき が 場所+平気、お菓子+な、と+漕がない(行くとこがない)、つなぎ/越え/位置 などの割り込み
        "会社\t平気": -4000, "銀行\t平気": -4000, "現場\t平気": -4000, "外務省\t平気": -7000, "ところ\t平気": -4000, "所\t平気": -4000,
        "裏\t平気": -4000, "駅\t平気": -4000, "学校\t平気": -4000, "病院\t平気": -4000, "部屋\t平気": -4000, "店\t平気": -4000,
        "お菓子\tな": -4000, "御菓子\tな": -4000, "と\t漕": -3000, "と\t駒": -3000, "酸度\t渡": -3000, "オフ\t西": -4000, "オン\t西": -4000,
        "両肩\t唐": -3000, "頬\t唐": -3000, "音\t菓子": -4000, "死ぬ\t思い出": -3000, "二話\tへ": -3000, "陸\t経": -4000, "誤解\t経": -4000, "とか\t棚": -3000, "とか\t縦": -3000,
        "太い\t越え": -3000, "考え\t治": -3000, "出し\tテカ": -4000, "木刀\t誤": -3000, "近く\t出張": -3000, "だった\t廊下": -3000,
        "門\t組": -3000, "何より\t揉": -3000, "向け\t西": -4000, "ばか\t利": -3000, "遅く\t慕": -3000, "間合い\t伊佐": -3000,
        "死ぬ\t想い出": -3000, "死ぬ\t憶い出": -3000, "と\t扱": -3000, "いくつ\t代": -3000, "いくつ\t大": -3000, "二羽\tへ": -3000, "二把\tへ": -3000,
        "とか\t建": -3000, "太い\t超え": -3000, "次\t次": -4000, "空き\t感": -4000, "墨東\t誤": -3000, "近く\t出": -2000,
        "だった\t老化": -3000, "だった\t弄花": -3000, "門\t汲": -3000, "横向け\t西": -4000, "馬鹿\t利": -3000,
        // その10(4138)。その子+動画、伝わる+波だが、突く+成田、冬美+外野、すんなり+下コード、とか+見切れ、やって+気、よく+猶予、甥+で、
        // 先生+覇権、と+土器、日+ところ、出雲+紅葉、おい+腰掛け、いる+買って、瀬谷+尻、オルガ+運、生姜+姉、を+死に来た、ざっくり+安打、
        // 響く+か湧いた、秋の+北+女、やらせ+養い、飯尾+得た、大和+大和、いたい+枝、一走り+使用、小川+二+化した、も+規定ない、さらに+に+執し、
        // ポット+赤い、また+は知る、いっぱい+北の、持って+生き方、いれ+渡航、本社/気象庁/キチン+平気、さらに+酸度、よう+中前田、ある+該当、
        // 走る/行く/下ろす+と+子
        "子\t動画": -3000, "伝わる\t波": -6000, "突く\t成田": -4000, "冬美\t外野": -4000, "すんなり\t下": -3000, "とか\t見切れ": -4000,
        "やって\t気": -4000, "よく\t猶予": -4000, "甥\tで": -2500, "先生\t覇権": -4000, "先生\t派遣": -4000, "と\t土器": -3000,
        "日\tところ": -3000, "火\tところ": -3000, "出雲\t紅葉": -3000, "おい\t腰": -4000, "いる\t買っ": -3000, "いる\t勝手": -3000, "いる\t飼っ": -3000,
        "瀬谷\t尻": -4000, "オルガ\t運": -4000, "生姜\t姉": -4000, "生薑\t姉": -4000, "を\t死に": -4000, "ざっくり\t安打": -4000, "響く\tか": -3000,
        "北\t女": -4000, "やらせ\t養": -4000, "遣らせ\t養": -4000, "飯尾\t得": -4000, "大和\t大和": -4000, "遠く\t大和": -3000, "たい\t枝": -4000,
        "一走り\t使用": -4000, "一走り\t仕様": -4000, "小川\t二": -4000, "も\t規定": -3000, "に\t執し": -4000, "ポット\t赤": -3000, "または\t知": -4000,
        "いっぱい\t北": -4000, "一杯\t北": -4000, "持って\t生き方": -4000, "いれ\t渡航": -4000, "本社\t平気": -4000, "気象庁\t平気": -4000, "キチン\t平気": -4000,
        "さらに\t酸度": -3000, "酸度\t繰": -4000, "よう\t中": -3000, "ある\t該当": -3000,
        // 2 語に分かれた誤り(降格の表は 1 語の表記にしか効かない): 説+ない、解雇+的、北+法/方、お+側、川+草履、方+屋、者/社+気、中+前田、空く+んだ、
        // 差+借り、縦/建て+型、拍子+木、地下+道、回/会/下位+調査、動画+見事、ねじ+利、句+練り、和歌+れ、付く/着く+成田、やって+木、とどき+派、
        // 緋+ところ、出雲+高揚、臭い/匂い+腰、いる+勝って、オルガ+うん、庁/木賃+平気、岩+ぬ、走り+使用、に+繡し、ポット+紅い、または+汁、
        // 1杯+北、渚/汀+気、かお+華道家
        "説\tない": -5000, "解雇\t的": -3000, "北\t法": -4000, "北\t方": -3000, "お\t側": -4000, "川\t草履": -4000, "方\t屋": -4000,
        "者\t気": -4000, "社\t気": -4000, "中\t前田": -4000, "空く\tん": -4000, "差\t借": -5000, "縦\t型": -4000, "建て\t型": -4000,
        "拍子\t木": -4000, "地下\t道": -4000, "回\t調査": -4000, "会\t調査": -4000, "下位\t調査": -4000, "動画\t見事": -4000, "童画\t見事": -4000,
        "ねじ\t利": -5000, "ネジ\t利": -5000, "句\t練": -5000, "句\t煉": -5000, "句\t根": -5000, "和歌\tれ": -5000, "倭加\tれ": -5000,
        "付く\t成田": -4000, "着く\t成田": -4000, "やって\t木": -4000, "とどき\t派": -4000, "とどき\t破": -4000, "緋\tところ": -4000, "緋\t所": -4000, "緋\t処": -4000,
        "出雲\t高揚": -3000, "臭い\t腰": -4000, "匂い\t腰": -4000, "いる\t勝っ": -3000, "オルガ\tうん": -4000, "庁\t平気": -4000, "木賃\t平気": -4000,
        "岩\tぬ": -4000, "走り\t使用": -4000, "走り\t仕様": -4000, "に\t繡": -4000, "に\t修し": -4000, "ポット\t紅": -3000, "ポット\t朱": -3000,
        "または\t汁": -4000, "または\t識": -4000, "1杯\t北": -4000, "渚\t気": -4000, "汀\t気": -4000, "みぎわ\t気": -4000, "かお\t華道家": -5000,
        // わかる/わかるで/わかるでしょうし は 分かる なのに、わかるでしょ/わかるでしょう/わかるだろう だけ かな が先頭で並びが揺れた
        // (LM の わかる→でしょ が安い。4139、ユーザ指摘)
        "分かる\tでしょ": 2500, "分かる\tだろ": 2500, "分かる\tだろう": 2000,
        // ぜんぶかいてください が 全部描いて/前部書いて/前部描いて の後に 全部書いて(4139、ユーザ指定)。全部+書く を先に、前部 は動詞の前で下げる
        "全部\t書": 2500, "全部\t描": 1500, "前部\t書": -3000, "前部\t描": -3000, "前部\t掻": -3000,
        // あとなんぷんぐらいかかりますか が ぐらい+か+借りますか(4139、ユーザ指定)。程度の ぐらい/くらい の後は かかる(か+借りる は下げない: 何か借りますか)
        "ぐらい\tかか": 2500, "ぐらい\t掛か": 2000, "くらい\tかか": 2500, "くらい\t掛か": 2000,
        // はるやつを が 春+やつ(4141、ユーザ指摘)。季節の 春 の直後に やつ/奴 は続かない
        "春\tやつ": -5000, "春\t奴": -5000, "貼る\tやつ": 1500, "貼る\t奴": 1500,
        // かつのが/かつのは が かな のまま(接続詞の かつ+のが。4141、ユーザ報告)。接続詞の かつ の後ろに の は続かない
        "かつ\tの": -4000,
        // ふくようにする が 服用にする(4142、ユーザ指定)。拭く+ように を持ち上げる。ふくようする は 服用する のまま
        "拭く\tように": 5000,
        // ふくようにする/ふくようにして は 服用+にする(にする はひとまとまりの助詞)。服用 の直後の にす/にし を下げる(服用に際して は に+際して で掛からない)
        "服用\tにす": -3000, "服用\tにし": -3000,
        "複葉\tにす": -3000, "複葉\tにし": -3000, "服膺\tにす": -3000, "服膺\tにし": -3000,
        // あとあとらく が 後+アトラク(4142、ユーザ指定: あとあと楽)
        "あとあと\t楽": 4000,
        // ご報告(4144)。どんなけんでしたっけ は 件、休みの申請+出した、したが+気を(下書きを)
        // ご報告(4145)。じょーじあしきに が 式+二、ないそうこうじちゅう が ない+走行+時+中
        "式\t二": -4000, "内装\t工事": 4000,
        "どんな\t件": 2500, "申請\t出": 3000, "申請\tだ": 1500, "したが\t気": -5000, "下書き\tを": 3000,
        // 小説の検査の『別の切り方』その13(4152)。2 語に分かれた割り込みを組の表で下げる(壁づたい+新浦+平気、破棄+終えた、砕けて+地理、
        // 就く+成田、着よう+に、口+留本、異+塡まり、繋がった+は+慣れ、と+お+と+菓子、とか+た+名、不+見下げた、素早くて+企画、縦+方、工程+間、
        // 切り出したい+旨、湧き出て+を、こえ出そう、物凄く+遺体、旧+ハンドル、外務相+平気、補+お唐草、備えられ+炊かれた、カットした+か+見、副+減って、
        // 野沢+系、北+オン+何、山+と+大和、まだ+た+押し、川+ズボン、バッテリー+駅、怠って+な、で+持たし、と+磐+ぬ、とか+立て、少し+話、よう+仲間+枝、
        // 浪花+角、住んでいたい+枝、反応+詩、彼+樹、タイプ+訳+市、愛し合い+さ、付記+渡る、うんともすんとも+家、出て+痛かった)
        "づたい\t新浦": -5000, "浦\t平気": -7000, "破棄\t終え": -5000, "砕けて\t地理": -5000, "就く\t成田": -5000, "成田\tたく": -5000, "着よう\tに": -5000, "口\t留本": -5000,
        "異\t塡": -5000, "繋がった\tは": -4000, "つながった\tは": -4000, "お\tと": -4000, "た\t名": -5000, "不\t見下げ": -5000, "素早くて\t企画": -5000, "縦\t方": -5000,
        "工程\t間": -5000, "切り出したい\t旨": -5000, "湧き出て\tを": -5000, "太い\tこえ出": -5000, "物凄く\t遺体": -5000, "ものすごく\t遺体": -5000, "旧\tハンドル": -4000,
        "外務相\t平気": -4000, "補\tお唐草": -5000, "備えられ\t炊か": -5000, "カットした\tか": -4000, "副\t減っ": -5000, "野沢\t系": -5000, "北\tオン": -5000, "オン\t何": -5000,
        "と\t大和": -3000, "まだ\tた": -5000, "川\tズボン": -5000, "バッテリー\t駅": -5000, "怠って\tな": -5000, "で\t持たし": -4000, "と\t磐": -5000, "磐\tぬ": -5000,
        "とか\t立て": -4000, "少し\t話": -4000, "よう\t仲間": -4000, "仲間\t枝": -5000, "浪花\t角": -5000, "住んでいたい\t枝": -5000, "反応\t詩": -5000, "彼\t樹": -5000,
        "タイプ\t訳": -5000, "訳\t市": -5000, "愛し合い\tさ": -5000, "付記\t渡る": -5000, "うんともすんとも\t家": -5000, "出て\t痛かっ": -3000,
        // その13 の続き。上の組で下げた語の代わりに出た同じ読みの別の字(負え/意/越え/旧版+ドル/供えられ/神/空って/野澤/On/巌/盾/済んで ほか)
        "破棄\t負え": -5000, "意\t埋": -5000, "意\t塡": -5000, "か\t河池": -6000, "とか\tタナ": -5000, "不\t見さげ": -5000, "素速くて\t企画": -5000, "湧きでて\tを": -5000,
        "ふとい\t越え": -5000, "物すごく\t遺体": -5000, "旧版\tドル": -5000, "供えられ\t炊か": -5000, "カットした\t神": -4000, "副\t空っ": -5000, "野澤\t系": -5000, "北\tOn": -5000,
        "On\t何": -5000, "遠く\tやまと": -5000, "買わず\tボン": -5000, "下りた\t地": -5000, "怠たって\tな": -5000, "で\t持し": -4000, "と\t巌": -5000, "巌\tぬ": -5000,
        "とか\t盾": -5000, "済んでいたい\t枝": -5000, "刈れ\t樹": -5000, "わけ\t市内": -5000, "訳\t市内": -5000, "愛しあい\tさ": -5000, "み\t義和": -5000, "義和\t気": -5000,
        "付記\tわたる": -5000, "ウンともスンとも\t家": -5000,
        "二浦\t平気": -7000, "破棄\t卒え": -5000, "な\tリタ": -5000, "で\t起用": -4000, "池\tりゃ": -6000, "衣\t埋": -5000, "とか\tTannat": -6000, "負\t見下げ": -5000,
        "素ばやくて\t企画": -5000, "沸き出て\tを": -5000, "ふとい\t超え": -5000, "もの凄く\t遺体": -5000, "旧藩\tドル": -5000, "外務省\t兵器": -6000, "具えられ\t炊か": -5000,
        "副\t耗っ": -5000, "野沢\t計": -5000, "山門\t大和": -5000, "飼わず\tボン": -5000, "降りた\t地": -5000, "おこたって\tな": -5000, "と\t頤和": -5000, "澄んでいたい\t枝": -5000,
        "駆れ\t樹": -5000, "わけ\t市": -5000, "渚\t気に入る": -5000, "不軌\t渡る": -5000,
        "物凄く\t居": -5000, "備えられ\t焚か": -5000, "は\t気負え": -5000, "素早くて\t規格": -5000, "衣\t塡": -5000,
        "負\t見さげ": -5000, "と\t伊和": -5000, "彼\t需": -5000, "わ\t気に入る": -5000, "おり\t質": -5000, "買わず\t盆": -5000, "ヤマト\t大和": -5000,
        // 小説の検査の『別の漢字』その1(4154)。黒い+皮(川)、あめ+で(亜+愛で+なけれ)、駐車違反(注射)、澄んだ+空気(済んだ/住んだ)
        "黒い\t川": -3000, "黒い\t河": -3000, "愛で\tなけれ": -6000, "注射\t違反": -5000,
        // 何本も+の+廊下(老化 を少し下げたら 何本も+乗ろう+か になった)
        "も\t乗ろう": -2000, "も\t載ろう": -2000,
        // きていない が 規定+ない だった(こたえがきていない/まだきていない。名詞の直後の ない は 規定ない の形にならない。4155、ユーザ報告)
        "規定\tない": -8000, "基底\tない": -8000, "既定\tない": -8000, "規程\tない": -8000,
        // 怪我+ある(が を挟まない形)。なにかしかけがあるのかな が 何か+しか+怪我+ある だった(仕掛け+が+ある が正しい。4157、ユーザ報告)。
        // か+しか は いくつかしかない/どれかしか選べない で使うので下げない
        "怪我\tある": -4000, "怪我\tあっ": -4000, "怪我\tあり": -4000, "怪我\tあれ": -4000, "怪我\t有": -4000, "怪我\t在": -4000, "怪我\t或": -4000,
        // 奥+として(もんだいはおくとして が 問題は奥として だった。置くとして が正しい。4158 の確認中に見つけた)
        "奥\tとして": -3000, "邑久\tとして": -3000,
        // を+まずさ(をまずさきにしらべて が を+まずさ+気+に だった。まず+先に が正しい。まずさ を降格の表で下げても活用の形なので効かない。4172、ユーザ報告)
        "を\tまずさ": -4000, "を\t拙さ": -4000,
        // 『別の漢字』その5(4180)。隣り合う語で下げる。風圧との+第+格闘、殺陣+ツーリング、深川+牙(木場)、共立+行動(講堂)、命題+通り(明大)、
        // 二極+だけ(二曲)、小さな+木星(木製)、関西+日本(関西に本社)、信号+虫(無視)、まで+貼っ(這っ)、ついに+掘れ(惚れ)、
        // から+着た(来た)、法廷+スピード(法定)、天下+タイミング(点火)、合う+旅(会うたび)、さっと+織り(降り)、
        // 重い+店頭(転倒)、更かし+ながら(吹かし)、が+憂く(浮く)、思い+ので(重いので)、階層+中(改装中)、折り返し+出向(出港)、遷移+会社(繊維)、
        // 野棚+と(のだなと)。下げたら出た 共立+黄道、信号+無私、出稿 も
        "第\t格闘": -3000, "殺陣\tツーリング": -3000, "深川\t牙": -3000, "共立\t行動": -3000, "命題\t通り": -3000, "二極\tだけ": -3000,
        "小さな\t木星": -3000, "関西\t日本": -3000, "信号\t虫": -4000,
        "まで\t貼っ": -3000, "ついに\t掘れ": -3000, "から\t着た": -3000, "法廷\tスピード": -3000, "天下\tタイミング": -3000,
        "合う\t旅": -3000, "さっと\t織り": -3000, "重い\t店頭": -3000, "更かし\tながら": -3000, "が\t憂く": -3000, "思い\tので": -3000,
        "階層\t中": -3000, "折り返し\t出向": -3000, "折り返し\t出稿": -3000, "遷移\t会社": -3000, "野棚\tと": -4000,
        "共立\t黄道": -3000, "信号\t無私": -4000,
        // 『別の漢字』その6(4182)。隣り合う語で決める。天井+の(点+上 の 2 語に負けていた)、半畳+ほど(繁盛)、出して+買った(勝った)、
        // ある+街灯(該当)、は/が+意外に(以外に。以外 は名詞の直後にしか来ない)、黒い+髪(紙)、痴呆+状態(地方)、点火+タイミング(添加)、
        // 近い+盛況(正教)、詰め寄る+口調(区長)、薄い+生地(記事)、着ている+服、夏/とき+以来(依頼)、総和+口(送話口)、合う+度(会うたびに)、
        // まったく/いつでも+快調(会長)、多い+尽くし(覆い尽くし)、共立+講堂(経律行動)、転倒+恩(転倒音)
        "天井\tの": 2000, "半畳\tほど": 3000, "繁盛\tほど": -3000, "出して\t買っ": 3000, "ある\t街灯": 3000, "は\t意外": 3000, "が\t意外": 3000,
        "黒い\t髪": 3000, "痴呆\t状態": 3000, "点火\tタイミング": 3000, "近い\t盛況": 3000, "詰め寄る\t口調": 3000, "薄い\t生地": 3000,
        "着ている\t服": 3000, "夏\t以来": 3000, "とき\t以来": 3000, "時\t以来": 3000, "総和\t口": -4000, "挿話\t口": -4000, "合う\t度": -3000, "会う\t旅": -3000, "くるくると\t舞": 3000,
        "まったく\t快調": 5000, "いつでも\t快調": 5000, "多い\tつくし": -4000, "多い\t尽くし": -4000, "共立\t講堂": 4000, "転倒\t恩": -4000,
        // 明ける+と(年が明けると/夜が明けると)。明ける→と の実績が薄く、年+明け の組で 明ける を選んでも と で 開けると に戻っていた(4186、ユーザ指摘)
        "明ける\tと": 2000,
        // 傷んだ+食べ物・物(いたんださば/いたんだりんご が いたんだサバ/いたんだりんご だった。4186、ユーザ指定)
        "傷んだ\t鯖": 4000, "傷んだ\tサバ": 3500, "傷んだ\t魚": 4000, "傷んだ\t肉": 4000, "傷んだ\t野菜": 4000, "傷んだ\t果物": 4000,
        "傷んだ\tりんご": 4000, "傷んだ\tリンゴ": 3500, "傷んだ\t林檎": 3500, "傷んだ\tみかん": 4000, "傷んだ\tバナナ": 4000, "傷んだ\t桃": 4000,
        "傷んだ\t卵": 4000, "傷んだ\t牛乳": 4000, "傷んだ\t食べ物": 4000, "傷んだ\t食材": 4000, "傷んだ\t髪": 4000, "傷んだ\t家": 3000,
        "傷んだ\t床": 4000, "傷んだ\t畳": 4000, "傷んだ\t屋根": 4000, "傷んだ\t壁": 4000, "傷んだ\t柱": 4000, "傷んだ\t服": 4000,
        "傷んだ\t靴": 4000, "傷んだ\t本": 3000, "傷んだ\t豆腐": 4000, "傷んだ\t刺身": 4000, "傷んだ\t弁当": 4000, "傷んだ\t建物": 4000,
        // 場所+に+いたんだ は 居た(ここにいたんだ が ここに傷んだ だった。4186)
        "に\t傷んだ": -4000, "に\t痛んだ": -4000, "に\t悼んだ": -4000, "みんな\t傷んだ": -4000, "みんな\t痛んだ": -4000, "みんな\t悼んだ": -4000,
        // 程度の語+異端(完全ないたんだと が 完全泣いたんだと だった。かなり は 傷んだ/痛んだ/いたんだ/異端だ のどれにも同じぐらい付くので寄せない。悼んだ には付かない。4186、ユーザ指定)
        "完全な\t異端": 5000, "な\t異端": 4000, "かなり\t悼ん": -3000, "まったくの\t異端": 5000, "全くの\t異端": 5000,
        // 小説の検査 その7(4188)。素速く+て+規格に(すばやく的確に)、こえ+出そう(太い声でそう言い)、出雲+公用(伊豆も紅葉が)、
        // 三昧+すだれ(三枚のすだれ)、下りた/降りた+血(降り立ち)、胃/伊+埋まり(言う麻里に)、うら+平気(裏へ行き)、ような+空き(秋)、
        // コンクリート+式(敷き)、供えられ+焚かれ(枯れた)、かつて+走った、違和+ぬ(言わぬ)、住んでいた+い枝(家だ)、面した+都会、
        // 会い+試合(愛し愛され)、容赦なく+冷たい、行った+言葉(言った)、枯れ葉+と/目がけ/に(彼は)、言う+まり(胃埋まり)
        "素速くて\t規格": -5000, "素ばやくて\t規格": -5000, "こえ\t出": -4000, "太い\t声": 3000, "出雲\t公用": -5000,
        "下りた\t血": -5000, "降りた\t血": -5000, "胃\t埋": -5000, "伊\t埋": -5000, "胃\t塡": -5000, "伊\t塡": -5000, "うら\t平気": -5000, "ような\t空き": -6000, "様な\t空き": -6000, "ような\t秋": 3000,
        "コンクリート\t式": -4000, "コンクリート\t敷き": 3000, "供えられ\t焚か": -5000, "具えられ\t焚か": -5000, "備えられ\t炷か": -5000, "供えられ\t炷か": -5000, "具えられ\t炷か": -5000, "備えられた\t枯れ": 3000, "供えられた\t枯れ": 3000, "かつて\t走": 4000, "違和\tぬ": -6000, "異和\tぬ": -6000, "惟和\tぬ": -6000, "維和\tぬ": -6000, "伊輪\tぬ": -6000,
        "いたい\t枝": -5000, "面した\t都会": 3000, "会い\t試合": -5000, "会い\t仕合": -5000, "愛\t仕合": -5000, "藍\t試合": -5000, "愛\t試合": -5000, "藍\t仕合": -5000, "容赦なく\t冷た": 6000, "なく\t詰めたい": -3000, "なく\t積めたい": -3000, "言う\tまり": 4000, "行った\t言葉": -4000,
        "枯れ葉\tと": 4000, "枯れ葉\tめがけ": 4000, "枯れ葉\t目掛け": 4000, "枯れ葉\t目がけ": 4000, "枯れ葉\tに": 4000, "その\t枯れ葉": 3000, "住んでいた\t家": 3000,
        // そうたかくはない が そうた各派ない、ヨーロッパのはむに が ヨーロッパのは無に だった(4189、ユーザ報告)
        "た\t各派": -6000, "の\tハム": 3000,
        // ひとつもっていきますよ が 人積もっていきますよ だった(4189)
        "人\t積も": -5000, "ヒト\t積も": -5000, "他人\t積も": -5000, "人\t積っ": -5000,
        // 四速までかきあげ(ギアを上げる)。きあげ の 生揚げ は連文節で下げた(か生揚げ/家生揚げ だった)
        "まで\tかき上げ": 4000,
        // 小説の検査 その8(4190)。まず使わない隣りあわせを下げる(あんなに隙/形見狭そう/カット日/深い濠/すごく居たい/に背理/感情8号/缶8/服減って/砕けて塵/激しく恋/名カハラ 等)
        "あんなに\t隙": -5000, "こんなに\t隙": -5000, "そんなに\t隙": -5000, "形見\t狭": -5000, "肩身\t狭": 3000, "カット\t日": -4000, "深い\t濠": -4000,
        "すごく\t居たい": -5000, "に\t背理": -6000, "感情\t7": -5000, "感情\t8": -5000, "缶\t8": -5000, "服\t減っ": -5000, "砕けて\t塵": -5000,
        "に\t縦": -3000, "激しく\t恋": -5000, "名\tカハラ": -6000, "強い\t要綱": -5000, "積み上げた\t兵": -5000,
        "四角い\t針": -4000, "四角い\t梁": 3000, "カットした\t上": -5000, "カットした\t髪": 3000,
        "大井\t尽くし": -6000, "紅葉した\t気": -5000, "低い\t気": -4000, "切り取られた\t司会": -5000, "先に\t就く": -5000,
        "強い\t要項": -5000, "積みあげた\t兵": -5000, "カット\t火": -4000, "かかる\t神": -5000, "物すごく\t居たい": -5000, "ものすごく\t居たい": -5000,
        "高揚した\t気": -5000, "切取られた\t司会": -5000, "スト\t空け": -5000, "水\t杜": -5000, "日\t挿し": -5000, "服\t空っ": -5000, "砕けて\tチリ": -5000,
        "賛同\t熟し": -5000, "短い\t禅僧": -5000, "目\t捕捉": -6000, "激しく\t濃い": -5000, "露呈\t公判": -5000, "透明\t疾": -5000,
        "強い\t溶鋼": -5000, "強い\t陽光": 3000, "凄く\t居たい": -5000, "係る\t神": -5000, "服\t耗": -5000, "腹\tへっ": 3000, "腹\t減っ": 3000, "胎\t減": -6000, "原賀\t減": -6000, "相\t京都": -6000, "身\t感": -5000, "と\t浮こ": -6000, "と\t泛こ": -6000, "数滴\t処理": -5000, "相\t今日": -6000, "京都\tなっ": -6000, "原賀\t空": -6000, "原賀\t耗": -6000, "肚\t減": -6000, "原\t減": -6000, "胎\tへっ": -6000, "肚\tへっ": -6000,
        // 小説の検査 別の切り方(4199)。大和海岸、切りだしたい旨、センターライン悪、とおがわ
        "切出したい\t旨": -5000, "大和\t海岸": -3000, "切りだしたい\t旨": -5000, "LINE\t悪": -6000, "ライン\t悪": -6000, "センターライン\t悪": -6000, "センター・ライン\t悪": -6000, "と\tおがわ": -4000,
        "一把\t居合": -6000, "誤認\tは": -4000, "誤認\tも": -4000, "たち\t誤認": -5000, "誤解\tへ": -5000, "ステージ\t追え": -5000, "ステージ\t負え": -5000, "九十\t御殿": -6000, "九十\t碁": -6000, "彼\tこれ": -5000, "妙\t二": -6000, "万円\t担っ": -5000, "悪\t寸前": -5000, "一回り\t詩": -5000, "ひとまわり\t詩": -5000, "意\t一部": -5000, "2次\tんだ": -6000, "参事\t完治": -6000, "完治\t描く": -6000, "さらに\t参事": -6000, "二重\t翼下": -6000, "伊波\tさん": 5000, "な\t官職": -4000, "中\t翼下": -6000,  // 小説の検査 数字(4203)
        "もの\tる": -6000, "ツーリング\t二": -4000, "二\t酸度": -6000, "厚い\tブラック": -5000,  // 小説の検査 数字(4210)
        "真空\t港": -5000, "出っぱった\t間接": -4000,
        "真\t空港": -5000, "出っ張った\t間接": -4000, "でっぱった\t間接": -4000, "赤井\tスーツ": -5000, "刊行\t力": -6000, "住人\tちょっと": -4000,
        "この\t賛同": -5000, "かっと\t照": 3000, "厚くて\t叶わ": -5000, "小川\t這": -5000, "小川\t侵": -5000, "小川\tは": 1500, "厚くて\tかなわ": -4000, "残火\tトランプ": -5000, "美しく\t一帯": -4000,
        // 小説の検査 別の切り方・別の漢字・カタカナ等の割り込み(4210)
        "ガンガン\tホテル": -5000, "がんがん\tホテル": -5000, "再度\tブレーキ": -5000, "再度\tカバー": -3000, "ビニール\t途端": -6000, "ビニール\tトタン": 3000,
        "赤黒い\t字": -5000, "羽織る\tガウン": 4000, "グロリア\t乗り": -5000, "突き出た\tいわ": -4000, "突き出た\t岩": 3000,
        "残り火\tトランプ": -5000, "いやな\tイオン": -4000, "小川\t入っ": -4000, "この\t山東": -5000, "ビル\t七回": -4000, "ビル\t7回": -4000, "ビル\t七階": 3000, "ビル\t7階": 3000,
        "へたな\t字": 3000, "当初\tを": -4000, "小さな\t貨物船": 3000,
        "光速\t1号": -5000, "光速\t一号": -5000, "高速\t1号": 3000, "熱くて\t叶わ": -5000, "暑くて\t叶わ": -5000, "暑くて\tかなわ": 3000, "つみ上げた\t兵": -5000,
        "あれこれ\t創造": -3000, "あれこれ\t想像": 3000, "黒い\t紙": -2000, "本格的に\t振って": -3000, "本格的に\t降って": 3000, "その\t古道": -3000,
        "もの\t老化": -4000, "血糖\tだ": -3000, "慎重\tは": -3000, "力強く\t貼": -4000, "力強く\t張": 3000, "何か\t行って": -3000, "何か\t言って": 3000,
        // 4212: 小説の検査の続き(慎重が→身長が、なにか行っている→なにか言っている、
        // 誤認の→五人の、誤解まで→五回まで、さらに誤解→さらに5回)。件名だった/現行だ/硬く守られ/とても厚い は書き換えの表で
        "慎重\tが": -3000, "なにか\t行って": -2500,
        "誤認\tの": -2500, "誤解\tまで": -3000, "さらに\t誤解": -3000,
        // もの+音 の 2 語が 1 語の 物音 に勝っていた(ものおとがした が もの音がした、なんのものおとも が 何のもの音も。小説の検査、ユーザ指摘 4213)。
        // みよこのいえ が 見よ+この+家(三代 を下げた後)
        "もの\t音": -3000, "見よ\tこの": -4000, "観よ\tこの": -4000, "診よ\tこの": -4000,
        "聞いて\t葉": -6000, "聴いて\t葉": -6000, "野沢\t稽古": -5000, "野沢\t圭子": 4000, 
        "速く\t言": -4000, "早く\t言": 3000, "件名\tだった": -4000, "細かく\t監察": -4000, "偉い\t目": -3000, "えらい\t目": 3000, "露呈\tの": -3000,
        "会長\tそのもの": -4000, "快調\tそのもの": 3000, "いつでも\t会長": -4000, "よその\t者": -4000, "よその\t社": 3000, "帽\tや": -5000,
        "透明\tへ": -4000, "東名\tへ": 2000, "切りとられた\t司会": -5000, "昂揚した\t気": -5000, "紅葉した\t木": 3000, "失踪して\t去": -5000, "疾走して\t去": 3000,
        "否決\tなんて": -4000, "秘訣\tなんて": 3000, "もの\t景観": -4000,
        "変わった\t利": -6000, "代わった\t利": -6000, "替わった\t利": -6000, "が\t名": -4000, "どんな\t画面": 3000, "から\t一速": 4000, "から\t二速": 4000, "二速\tから": 3000, "から\t三速": 4000, "から\t四速": 4000, "から\t五速": 4000, "から\t算測": -5000, "大和\t川": -2000, "うち\tは": 2000, "値\tうち": -4000, "を\tだそう": -5000, "が\tだそう": -3000, "大和\t皮": -3000, "何\t県": 4000, "規約\t仮名": -5000, "既約\t仮名": -5000, "か\t変わっ": 2500, "を\t起き": -4000, "行\t起き": -4000,  // 4197、ユーザ報告
        "出て\tいたかった": 3000, "に\tでて": -3000, "出し\tが": -3000, "カット\t緋": -5000, "カット\t陽": -4000, "すすき野\t生え": -5000, "薄野\t生え": -5000, "タンク\t二": -4000, "面した\tと": -4000, "は\t居る": -3000, "かー\t撫": -6000, "でて\t雇用": -5000, "出て\t来よう": 3000, "て\tの": -3000, "すて\t去": -5000, "です\tて": -5000, "に\t度": -3000, "て\t去": -4000, "に\t小騙し": -5000, "た\t都会": 3000, "桟\tが": 3000, "すすき野\t映え": -5000, "薄野\t映え": -5000,  // 4205 小説の検査(出ていたかった、山車が、かっと陽が、ススキの生えた)
        "凄く\t痛": 4000, "すごく\t痛": 4000, "もの凄く\t痛": 4000, "物凄く\t痛": 4000, "ものすごく\t痛": 4000, "かかる\t髪": 3000, "かかる\t紙": -3000,
        // 小説の検査 その9・その10(4190)。天界(天蓋)、二集(二周)、光速1号(高速)、白銀等(灯)、張って(這って)、くるくると待って(舞って)、ヘルメットを酸度(三度)、誤認(五人)、発覚(八角)
        "さらに\t二集": -5000, "光速\t1": -5000, "白銀\t等": -5000, "まで\t張っ": -4000, "くるくると\t待": -5000, "を\t酸度": -5000, "に\t酸度": -5000, "大きな\t四角": 4000, "ぼくたち\t誤認": -5000, "発覚\t三": -5000,
        "時\t交差": -5000, "時\t交叉": -5000, "かかる\t上": -5000, "短い\t前走": -5000, "総会\tですら": -4000,
        // 対になる語+とも(縦横とも/両方とも)。かなの とも(7424)が高く、たてよことも が 立てよ+こと+も だった。ともに は元から勝つ(4179、ユーザ報告)
        "縦横\tとも": 5000, "上下\tとも": 5000, "前後\tとも": 5000, "左右\tとも": 5000, "両方\tとも": 5000, "双方\tとも": 5000,
        "男女\tとも": 5000, "両者\tとも": 5000, "公私\tとも": 5000, "名実\tとも": 5000, "心身\tとも": 5000, "内外\tとも": 5000,
        // 飲もう+マイ/枚(のもうまいけど が 野母 を下げたら 飲もうマイけど になった。4169)
        "飲もう\tマイ": -4000, "飲もう\t枚": -4000, "吞もう\tマイ": -4000, "吞もう\t枚": -4000, "喫もう\tマイ": -4000, "喫もう\t枚": -4000,
        // 『別の漢字』その2(4159)。取った+写真(撮った)、振っていた+雨(降っていた)、給食+扱い(休職)、カーブ+侵入(進入)、回転+系(回転計)、
        // 都市+かな(年かな)、急な+会談(階段)、高い+点上(天井)、へたな+地(字)
        "取った\t写真": -3000, "振っていた\t雨": -3000, "振った\t雨": -3000, "給食\t扱い": -3000, "カーブ\t侵入": -3000, "回転\t系": -6000,
        "都市\tかな": -2000, "急な\t会談": -3000, "高い\t点上": -4000, "へたな\t地": -3000, "下手な\t地": -3000,
        // 『別の漢字』その3(4163)。いろんな+当初(投書。当初 を下げたら 島嶼 が出たのでそれも)
        "いろんな\t当初": -3000, "いろんな\t島嶼": -3000,
        // 『別の漢字』その4(4164)。隣り合う語で決める。来ている+服(着ている)、薄い+記事(生地)、構想+ホテル/ビル(高層)、合う+たび(会う)、
        // 日曜+出金(出勤)、先頭+ズボン(戦闘)、白い+神(紙)、地方+状態(痴呆)、ずしりと+思い(重い)、将校/商工+用(昇降)、
        // 月齢+ツーリング(月例)、必至+になっ(必死)、載せて+って/あげ(乗せて。人を乗せる)、くるくると/合わせて+待っ(舞っ)、抗争+ホテル(高層)
        "来ている\t服": -3000, "薄い\t記事": -3000, "構想\tホテル": -3000, "構想\tビル": -3000, "構想\tマンション": -3000, "抗争\tホテル": -3000, "合う\tたび": -3000,
        "日曜\t出金": -3000, "先頭\tズボン": -3000, "白い\t神": -3000, "小さな\t貨物線": -3000, "地方\t状態": -3000,
        "ずしりと\t思い": -3000, "将校\t用": -3000, "商工\t用": -3000, "月齢\tツーリング": -3000, "必至\tになっ": -3000, "載せて\tって": -3000, "載せて\tあげ": -2000,
        "くるくると\t待っ": -3000, "合わせて\t待っ": -2000, "あわせて\t待っ": -2000,
        // こう/ああ/なにか+言う(こういっていた が こう行っていた、なにかいっている が なにか行っている だった。そう/何か+言う と同じ)
        "こう\t言っ": 3000, "こう\t言わ": 3000, "ああ\t言っ": 3000, "ああ\t言わ": 3000,
        "なにか\t言っ": 6000, "なにか\t言わ": 6000, "なにか\t言い": 6000, "なにか\t言う": 6000, "なにか\t言え": 6000,
        // ながめ+な は 長め(永め は稀。4156 で 大きめ+な の上限を区間の値段に直したら、同点で並び順に頼っていた 長めな が 永めな になった)
        "永め\tな": -3000,
        "済んだ\t空気": -4000, "済んだ\t冷た": -4000, "済んだ\t水": -4000, "済んだ\t声": -4000, "済んだ\t瞳": -4000, "済んだ\t目": -4000, "済んだ\t空": -4000, "済んだ\t青": -4000,
        "住んだ\t空気": -4000, "住んだ\t冷た": -4000, "住んだ\t水": -4000, "住んだ\t声": -4000, "住んだ\t瞳": -4000,
        // 小説の検査の『別の切り方』その12(4142)。古希+美濃、稗田+空気、菓子/歌詞+コース(貸しコース)、篩+民家
        "古希\t美濃": -5000, "稗田\t空気": -5000, "菓子\tコース": -4000, "歌詞\tコース": -4000, "貸し\tコース": 2000, "篩\t民家": -5000,
        // おかしるい が 版ごとに お菓子類/お菓子ルイ と揺れた(文末の 類 と ルイ の差がわずか。4141、ユーザ報告)。お菓子+類 を持ち上げる
        "お菓子\t類": 2500, "御菓子\t類": 2500, "菓子\t類": 2500,
        "一把\t生": -4000, "膠\t草履": -4000, "会長\t差": -4000, "出雲\t効用": -3000,
        // その11(4140)。言う麻里 が 異+埋まり、も的確 が 持て+企画、て言って が 手+行って、家に が 言え+に、着くなり が 就く+鳴り、
        // 転倒音 が 点灯+恩、立てなかった が 縦+なかった、空港機能 が 空港+昨日、散り が て+地理、後続車 が 皇族+社、葉や花 が 派+や、
        // 二十四歳 が 二十四+際(数字の直後の 際)
        "異\t埋": -5000, "持て\t企画": -5000, "手\t行っ": -3000, "言え\tに": -3000, "就く\t鳴り": -5000, "点灯\t恩": -5000,
        "縦\tなかっ": -5000, "空港\t昨日": -4000, "て\t地理": -3000, "皇族\t社": -4000, "皇族\t者": -4000, "派\tや": -3000,
        "一\t際": -3000, "二\t際": -3000, "三\t際": -3000, "四\t際": -3000, "五\t際": -3000, "六\t際": -3000, "七\t際": -3000, "八\t際": -3000, "九\t際": -3000, "十\t際": -3000,
        "食べ\tお得": -3000, "いくつ\t第": -3000, "ない\t会": -3000, "ここ\t会": -3000, "て\t会": -2000, "と\t模": -3000, "も\t六": -3000,
        // 漢字+書 は 7000: かんじかけた は 感じ掛ける の活用の 1 語(定額 7200)が 漢字+書けた(6505+7200)に勝ち、4000 では
        // 感じ掛けた のままだった(4249、ユーザ指定)
        "やっと\t会え": 3000, "ようやく\t会え": 3000, "ついに\t会え": 3000,  // やっとあえて が やっとあえて(副詞の あえて)だった(4248 で見つけた)
        // 言葉・文字+書く/書ける(助詞なし。にほんごかける が 日本語かける、にほんごかけます が 日本語掛けます、かんじかける が
        // 感じ掛ける だった。4248、ユーザ指定)
        "日本語\t書": 2500, "英語\t書": 2500, "中国語\t書": 2500, "韓国語\t書": 2500, "フランス語\t書": 2500, "ドイツ語\t書": 2500,
        "外国語\t書": 2500, "文字\t書": 2500, "漢字\t書": 7000, "ひらがな\t書": 2500, "カタカナ\t書": 2500, "文章\t書": 2500, "字\t書": 2500,
        "想定\tの": 2000, "マニュアル\t書": 2500, "原稿\t書": 2500, "記事\t書": 2500, "出来\t得": 3000, "側\tさん": -3000, "北側\tさん": -3000, "損\tなので": -3000, "孫\tなので": -3000, "村\tなので": -3000, "尊\tなので": -3000, "存\tなので": -3000, "遜\tなので": -3000,
        // かれらしい は 彼+らしい(彼ら+思惟/恣意 だった)
        "彼\tらしい": 3000,
        // もうてちょう は もう+手帳(も+伐て長/もうて+長 だった)
        "もう\t手帳": 3000,
        // 感じ+助詞 は 漢字+助詞 の bigram(Wikipedia の 漢字の/漢字を)に負けていた(かんじをだして、なつかしいかんじのする。4127)
        "感じ\tの": 1500, "感じ\tを": 1500, "感じ\tが": 1500, "感じ\tに": 1000, "感じ\tか": 1000,
        // よく+よん… は 読ん…(よくよんだら が よく呼んだら だった。4126、ユーザ指定)
        "よく\t読": 2500, "良く\t読": 2500,
        // 名詞の後の かえば+いい は 買えば(〜ばいい)。ほれいざいかえばいいだけ が 保冷剤替え刃いいだけ だった(4126、ユーザ指定)
        "替え刃\tいい": -4000, "替刃\tいい": -4000,
        // は/と+名(でんぴょうはまりがはらった が 伝票はまりが払った、ぼくとまりも が 僕とまりも。4113)
        "と\t麻里": 3500, "は\t麻里": 2500,
        // 4113(同上の一覧から): さんぽにいこう が 散歩に移行、なんどもならし が 何度も奈良市(ならしにすんでいる の 奈良市 は変えない。3781)、こだまする が 児玉する、
        // こしをうかし が 腰を羽化し、こぶしににぎった が 鼓舞しに握った、いみでなら が 意味で奈良、でてこようとした が 出て雇用とした
        "に\t行こう": 1500, "も\t奈良市": -3000, "児玉\tす": -4000, "児玉\tし": -4000, "を\t羽化": -3000, "鼓舞\tしに": -4000, "で\t奈良": -3000,
        "出て\t雇用": -4000,
        // もっとむこう が もっと無効、ふんすいのむこうを が 噴水の無効を(無効 は LM で安い)。の/もっと/さらに/その の直後は 向こう を上げ、
        // 無効 とよく組む語(契約の無効/選挙の無効)は 助詞を挟む連語の表で守る
        "川原\tだ": 2500, "河原\tだ": 2500, "その他\t日": -4000, "草野\t生え": -4000,
        // しつないだ が し+繋いだ、しつないだけど が し繋いだけど で 室内だけど が候補に無かった(室内+だ は し+繋いだ に 687 負け。
        // しつないです/しつないで/しつないだった は 室内。4245、ユーザ報告)
        "室内\tだ": 2500, "室内\tだけど": 2500,
        // 挨拶(4246、ユーザ報告)。しんねんおめでとうございます が 信念おめでとうございます、つつしんでおくやみもうしあげます が
        // 慎んでおく闇申し上げます、しょちゅうおみまい が 書中お見舞い、かんちゅうおみまい が 関中お見舞い だった
        "新年\tおめでとう": 3000, "謹んで\tお悔やみ": 5000, "謹んで\tお祝い": 5000, "謹んで\t新年": 4000, "謹んで\tご冥福": 4000,
        "謹んで\t哀悼": 4000, "暑中\tお見舞い": 4000, "暑中\tお見舞": 4000, "寒中\tお見舞い": 4000, "寒中\tお見舞": 4000,
        "の\t向こう": 2500, "もっと\t向こう": 3000, "さらに\t向こう": 3000, "その\t向こう": 2500,
        // まるでまるただ が まるで丸+ただ、いかついかおでにこにこしていた が 顔で2個に越していた(にこにこ+し+て+いた が 1500 負け)。
        // マテ茶 は 待てちゃ(活用の定額)に 53 負けていた(マテ を下げる前から)
        "まるで\t丸太": 2500, "にこにこ\tし": 3000, "にこにこ\tす": 3000, "マテ\t茶": 3000,
        // 電源+入る(でんげんはいれば が 電源はいれば。は+いれば(居る の仮定形のかな)に 510 負けていた。でんげんはいる は 電源入る。
        // 4108、ユーザ報告)
        // 入る の形だけ(入れば/入る/入っ/入ら/入り)。入れる の形(でんげんはいれてある=電源は入れてある)は は+入れて のまま
        "電源\t入れば": 1500, "電源\t入る": 1500, "電源\t入っ": 1500, "電源\t入ら": 1500, "電源\t入り": 1500,
        "スイッチ\t入れば": 1500, "スイッチ\t入る": 1500, "スイッチ\t入っ": 1500, "スイッチ\t入ら": 1500, "スイッチ\t入り": 1500,
        // ちょい+待ち(ちょいまち が ちょい町)
        "ちょい\t待ち": 3000,
        // どんな/そんな/こんな/同じ+内容(どんなないようでしたか がかなのまま: どんな+ない+よう+でし+た の かなの鎖が 内容+でした に勝っていた。
        // どんなないようで は 内容。漢字の名詞の直後の でした/ですか は辞書の語でなく値が高い。4107、ユーザ報告)
        "どんな\t内容": 2500, "そんな\t内容": 2500, "こんな\t内容": 2500, "あんな\t内容": 2500, "同じ\t内容": 2500, "詳しい\t内容": 2500,
        "という\t内容": 2500,
        // 長生き+な/だ/で(ながいきなのに が 長い気なのに。長い+気+なのに(登録語の床)に 263 負けていた。ながいきがする の 長い気がする は
        // 変えない。4107、ユーザ報告)
        "長生き\tな": 1500, "長生き\tだ": 1500, "長生き\tで": 1500,
        // カタカナの名+敬称(なみさん が 奈美さん、なみちゃん が 波ちゃん。ナミ を名の先頭に。4107、ユーザ指定)
        "ナミ\tさん": 4000, "ナミ\tちゃん": 4000, "ナミ\tくん": 4000, "ナミ\t君": 4000, "ナミ\tさま": 4000, "ナミ\t様": 4000,
        // メーカー名のカタカナ+さん は姓(ほんださんのばいく が ホンダさんのバイク になった。オートバイの語との組の加点(4107)が さん を越えて効く)
        "ホンダ\tさん": -6000, "スズキ\tさん": -6000, "ヤマハ\tさん": -6000,
        "ホンダ\tくん": -6000, "スズキ\tくん": -6000,
        "ホンダ\t君": -6000, "スズキ\t君": -6000,
        // に+又借り(またがり を 又借り に取る。川崎に又借り/晴天のもとで川崎に又借り)
        "に\t又借り": -3000,
        "駆る\tいくつ": -4000, "狩る\tいくつ": -4000, "刈る\tいくつ": -4000, "駈る\tいくつ": -4000,
        "思い\tけど": -3000,
        // に+抵触(法律に抵触。ていしょく の 抵触 を文の中で下げたぶんを戻す。4085)
        "に\t抵触": 3000, "にも\t抵触": 3000,
        // 誤植+を/に は言語モデルに無く、後+蜀 の合成に負けていた(ごしょくを が 後蜀を だった。4227、ユーザ報告)
        "誤植\tを": 3000, "誤植\tに": 3000, "誤植\tと": 3000, "誤植\tや": 3000, "誤植\tへ": 3000, "誤植\tから": 3000,
        // 売ってる/売ってた+店(うってるみせ。重なる活用形を 打つ 先にした 4081 で 打ってる店 になったので、店 の前は 売る を守る。3330)
        "売ってる\t店": 3000, "売ってた\t店": 3000, "売ってる\tお店": 3000,
        // ママ+ですが(ほんのままですが が 本のママですが だった。ほんのまま/ほんのままです は まま。が を打つと ママ→ですが の組が勝った。4081、ユーザ報告)
        "ママ\tですが": -2000, "ママ\tですね": -2000,
        // 買う+なら(いまかうなら が 今かうなら だった。今+か+うなら(かなの断片)が 今+買う+なら より安かった。4079、ユーザ報告)
        "買う\tなら": 2500,
        // 〜まで+も+して…(いままでもしてきた が 今まで模してきた だった。模す は を を取る動詞で、今まで/これまで/それまで の直後には来ない。
        // も+して のかなは値段が高く加点では届かないので、こちらを下げる。4079、ユーザ指定)
        "今まで\t模し": -6000, "今まで\t燃し": -6000, "今まで\t摸し": -6000,
        "これまで\t模し": -6000, "これまで\t燃し": -6000, "これまで\t摸し": -6000,
        "それまで\t模し": -6000, "それまで\t燃し": -6000, "それまで\t摸し": -6000,
        "いままで\t模し": -6000, "いままで\t燃し": -6000, "いままで\t摸し": -6000,
        "まで\t模し": -6000, "まで\t燃し": -6000, "まで\t摸し": -6000,
        // 今まで+も(いままでもしてた が いま+までも+してた の全部かなになり、候補が空だった。4079)
        "今まで\tも": 1500, "これまで\tも": 1500, "それまで\tも": 1500,
        // に+合わせ(にあわせて が に併せて だった。時間に合わせて は今も 合わせて。4074、ユーザ報告)
        "に\t合わせ": 1500,
        // 食う/吸う+よう(LM に 食う→よう が無く、くうように が 空用に、すうように が 数葉に だった。食べる/飲む は観測済み。4066、ユーザ報告)。
        // 打ちかけの よ(めもりーもくうよ が メモリー木紆余)と 終助詞の よ(食うよ)も同じ組で引くため、後ろは よ で始まる語。めもりーもくうよう は 木+羽陽(稀な語の床 11000)に 3000 では届かなかったので、よう で始まる語には 3000 を上乗せ(組は足し合わせる。よ 全体を 6000 にすると くうよてい が 食うよてい になった。4067、ユーザ報告)
        // 気+になる(きになって が 木になって だった。きになってしょうがない も。4067)
        "気\tにな": 3000,
        // 活用の種類+動詞(ごだんどうし が 五段同士 だった。4069、ユーザ指定)
        "五段\t動詞": 6000, "サ変\t動詞": 6000, "カ変\t動詞": 6000, "一段\t動詞": 6000, "上一段\t動詞": 6000, "下一段\t動詞": 6000,
        "上二段\t動詞": 6000, "下二段\t動詞": 6000, "四段\t動詞": 6000, "ラ変\t動詞": 6000, "ナ変\t動詞": 6000,
        // 等しく/ひとしく(4068、ユーザ指定)。形容詞の 等しく は後ろが なる/ない/する/分ける/割る など量に関わる語のとき
        // (等しく分ける/長さは等しくなる)。それ以外の語が続くときは副詞(本来は 斉しく)でかな書き(全員がひとしく賛成した/
        // ひとしく教育を受ける)。後ろが無い 等しく は漢字のまま(この組は後ろの語があるときだけ効く)
        "等しく\t": -6000, "均しく\t": -6000, "斉しく\t": -6000,
        "等しく\tな": 6000, "等しく\t無": 6000, "等しく\tす": 6000, "等しく\tし": 6000, "等しく\tさ": 6000,
        "等しく\t分": 6000, "等しく\t割": 6000, "等しく\tわ": 6000, "等しく\t配": 6000,
        "食う\tよ": 3000, "吸う\tよ": 3000, "食う\tよう": 3000, "吸う\tよう": 3000,
        "ほぼ\t変わ": 2000,
        // 何か+言う(何か言ってや/何か言った)。LM は 何か→言っ が なんか→言っ より 2200 高く、何か言ってや が 南海ってや に
        // 4229 差で負けて候補に無かった(ユーザ指定 3710: 何か言ってや を先頭、なんか言ってや を 2 番めに)。
        // なんか にも少し足して、助詞の無い 南下言ってや/軟化言ってや より前に出す(何か との差は 550 残る)
        "何か\t言っ": 6000, "何か\t言わ": 6000, "何か\t言い": 6000, "何か\t言う": 6000, "何か\t言え": 6000,
        "なんか\t言っ": 1500, "なんか\t言わ": 1500, "なんか\t言い": 1500, "なんか\t言う": 1500, "なんか\t言え": 1500,
        // を+保護する(品種を保護します が かなの ほごします と同点で、並びの順で かな が先だった。learningBOX 検査 3684 の [直す]、3696)。
        // 名詞の 保護 には付けない(仕事をほごにする が 仕事を保護にする になった)
        "を\t保護し": 500, "を\t保護す": 500, "を\t保護さ": 500,
        // する の連用形 し+直す(にしなおす が 西直す だった。に+し+直す の し は かな、西 は 地名・方角で 直す は付かない。4060、ユーザ指定)
        "し\t直": 3000,
        // 崇高+な(すうこうなりそう が 数個唸りそう だった。崇高な理想。4061、ユーザ指定)
        "崇高\tな": 3000,
        // 人類+普遍(じんるいふへん が 人類不変 だった。日本国憲法前文の 人類普遍の原理。4064、ユーザ指定)
        "人類\t普遍": 3000,
        // 国勢+調査(こくせい の 国勢 を下げた分を戻す。国勢調査 は 2 語に分かれる。4062)
        "国勢\t調査": 3000,
        // 我+ら/等 の 2 ノード(われらは が 我らは だった。われら は かなの 1 ノードを先に。4061、ユーザ指定)
        "我\tら": -3000, "我\t等": -3000,
        // 協和+助詞。協和 は LM で 共和 より高く助詞への bigram も無いので、共和 を下げると きょう+わ+に のかなが先頭になった(4061)
        "協和\tに": 3000, "協和\tの": 3000, "協和\tを": 3000, "協和\tが": 3000, "協和\tは": 3000, "協和\tと": 3000, "協和\tで": 3000,
        // が+挙げられる(例として挙げられる)。上げられる と同点で、ノードの並び順だけで決まっていた
        // (リナロールやゲラニオールが挙げられ が 3697 で 上げられ に入れ替わった。learningBOX 検査 3697 の退行)
        "が\t挙げられ": 300,
        // にんにく+食った(にんにくくった が 任に括った だった。ユーザ報告 3686)。にんにく→ニンニク→大蒜 の順(ユーザ指定)
        "にんにく\t食": 2500, "ニンニク\t食": 3000, "大蒜\t食": 2400,
        // そう+書く/言う(そう書いてあった/そう言ってた)。なふだにそうかいてあったら が 名札2層書いてあったら だった(ユーザ報告 3615)
        "そう\t書い": 3000, "そう\t書か": 3000, "そう\t書け": 3000, "そう\t言っ": 3000, "そう\t言わ": 3000,
        // 引用の とか+言う(とか言いそう/とか言ってた)。とか→言いそう は派生 OOV で文末も割高なので、都会+いそう(1 語+かな)に
        // 2500 では届かなかった(ユーザ報告 3721)
        "とか\t言い": 4500, "とか\t言っ": 4500, "とか\t言わ": 4500,   // 言う そのもの(とかいう)はかなのまま
        // 例示の とか+する(やりとりとかしてない が やりとりと課してない だった。と+課し/貸し に割れていた。4053、ユーザ指定)
        "とか\tし": 3000,
        // やり取り+とか(かなの やりとり→とか の組の値が安く、やりとりとかしてない が かな の やりとり 先頭だった。4053)
        "やり取り\tとか": 4500,
        // 係助詞 も+出る(も出るよー/も出た。3722)
        "も\t出": 3500,
        // 遅い+ね(ちょっとおそいね が ちょっとお添い寝 だけで、遅いね が候補に無かった。ユーザ指定 3897)。遅い→ね は LM に無く 5530 掛かり、
        // お+添い寝 に 30 ほど負けていた。お添い寝 は後ろに残す
        "遅い\tね": 800,   // 大きくすると おそいねする が 遅いねする になる
        // 語彙+系(ごいけい が ご異形、ご畏敬 だけで 語彙系 が候補に無かった。ユーザ指定 3899)。敬語の ご+異形 の合成は定額 8700 で、
        // 語彙(7403)+系(語彙→系 は LM に無く 4425)の 11828 に勝っていた
        "語彙\t系": 3500,
        // の+念(いけいのねん が 異形の年、かんしゃのねん が 感謝の年 だった。ユーザ指定 3899)。の の後ろの ねん は 念 で、
        // 年 は とし と読む(次の年/その年)。の→年 が の→念 より 691 安かった。同音語の組(畏敬/後悔 など)は読みの手掛かりの表で
        "の\t念": 1000,
        // 田舎+ほど/程(いなかほど→否か程 だった。否+か の分割が 田舎→ほど の未観測 bigram に勝つ。ユーザ指定 3778: ほど を先、程 を次)
        "田舎\tほど": 3000, "田舎\t程": 2500,
        // を+速く(を速くしても を先、を早くしても を次に。目的語を取るのは速度を上げる 速く。ユーザ指定 3778)
        "を\t速く": 600,
        // 程度の副詞+後悔中(すこしこうかいちゅう→すこし航海中 だった。ユーザ指定 3778)。程度を言うのは気持ちの 後悔
        "少し\t後悔": 3000, "すこし\t後悔": 3000, "とても\t後悔": 3000, "かなり\t後悔": 3000, "ちょっと\t後悔": 3000,
        "すごく\t後悔": 3000, "めっちゃ\t後悔": 3000, "結構\t後悔": 3000, "けっこう\t後悔": 3000, "非常に\t後悔": 3000,
        "大変\t後悔": 3000, "たいへん\t後悔": 3000, "相当\t後悔": 3000, "やや\t後悔": 3000, "だいぶ\t後悔": 3000,
        // を/が+更新(をこうしんした→を香信した。マニュアル検査 2890)。香信(compenser の curated、床 1500)は Sudachi に無く
        // 単文節では seed で先頭(ユーザ指定)のまま、を/が の後の動作(更新した/更新する)だけ 更新 に寄せる
        "を\t更新": 2500,
        // を+来る族(服を来た/を来て)は非文(来る は自動詞)。くる 族を派生の先頭にした(2910)ので負のボーナスで目的語の後の
        // 着る 族を守る(を→来た は curated 来た が床 1500 で立ち、派生 着た 5000 より安い。3000 では足りない)
        "を\t来": -4500,
        "が\t更新": 2500,
        // 気+なくし/失くし/無くし(3532、ユーザ報告: はいるきなくした)。亡くした は LM に表層があり 気亡くした が先頭になるが、
        // 気を亡くす は誤り。を 落としの直後(気なくした)と、を/が を挟む形(気を失くした)は下の連語表で
        "気\tなくし": 2000, "気\t失くし": 2600, "気\t無くし": 3200,
        // やる気 は 1 語なので 気 の表に掛からず やる気亡くした だった(3537)
        "やる気\tなくし": 2000, "やる気\t失くし": 2600, "やる気\t無くし": 3200,
        // に+指示(えいあいにしじ→AIに師事。ユーザ報告 2910)。bigram は に→支持 4370 / 師事 4410 / 指示 4604 で Wikipedia の
        // 人物記事(〜に師事)寄り。フリック入力では 〜に指示(する) が日常
        "に\t指示": 800,
        // 来た+道(かれのきたみち→彼の北道。ユーザ指定のスポット対処 2892)。来た(misc curated)は短い断片の床外し
        // (北見 が長語にある)で派生定額 7200 に落ち、の→北 4326+道 に負ける。北 を下げると 北未知/北道 に逃げるので
        // 来た+道 の隣接を直接持ち上げる
        "来た\t道": 3500,
        // 格助詞+痛(はがいたい→歯が居たい。2893)。痛い の unigram は 7302 と高く、居たい/射たい/鋳たい(派生、助詞直後
        // 5000)に負ける。が/は/も の直後の いたい は 痛い(居たい は に の後: ここにいたい)
        "が\t痛": 3500,
        "は\t痛": 3500,
        "も\t痛": 3500,
        // 自動+サ変名詞(じどうかくてい→児童確定。同上)。児童 5016 と 自動 5047 は unigram 差 31 で bigram 未観測
        "自動\t確定": 1000, "自動\t変換": 1000, "自動\t更新": 1000, "自動\t保存": 1000, "自動\t入力": 1000,
        "自動\t再生": 1000, "自動\t調整": 1000, "自動\t補完": 1000, "自動\t削除": 1000, "自動\t設定": 1000,
        "自動\t送信": 1000, "自動\t検出": 1000, "自動\t運転": 1000, "自動\t切り替": 1000, "自動\t修正": 1000
    ]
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
    static let multiClauseHomophoneDemotionsByReading: [String: [String: Int]] = [
        // 地名・まれな語が助詞ごと読みを取る(きょうのおひるは が 京尾昼は、めもりーもくうように が メモリー沐雨用に、すうように が 数葉に だった。4066、ユーザ報告)
        "きょうのお": ["京尾": 6000], "もくう": ["沐雨": 6000], "すうよう": ["数葉": 6000],
        // 人名の ジル が名詞の後ろの 汁 を取る(れもんじる が レモンジル だった。4195、ユーザ報告)
        "じる": ["ジル": 4000],
        "あたため": ["暖め": 2000, "煖め": 4000],  // 温める を先に(あたたかい は 暖かい が先のまま)。部屋・空気などは連語表で 暖める(4231、ユーザ指定)
        "ゆきみち": ["幸道": 200],  // 人名の 幸道 が 雪道 より 61 だけ安い(ゆきみちでころんだ が 幸道で転んだ だった)。敬称の前は組の加点で人名に戻す(4230)
        "あかり": ["灯": 2500, "明": 4000, "灯り": 1500],  // 明かり を先に(小説の検査で 明かり が 灯 だった。4199)
        "ひろさ": ["寛さ": 3000, "弘さ": 3000],  // 広さ を先に(小説の検査 4204)
        "ひざし": ["日差し": 1500], "すごみ": ["凄み": 1500], "すすきの": ["すすき野": 4000, "薄野": 4000], "もみじ": ["紅葉": 1500], "ど": ["戸": 4000], "さんじかん": ["参事官": 5000], "さんど": ["サンド": 4000], "いって": ["一手": 5000], "みえ": ["三重": 3000], "よにん": ["余人": 3000], "にいさん": ["二三": 4000], "じっとう": ["10頭": 6000, "十頭": 6000], "はいりこみ": ["はいり込み": 3000], "ゆるやか": ["緩やか": 3500],  // もみじ/ゆるやか はかなを先に(4206、ユーザ指定)  // 単文節と同じく 陽ざし を先に(4205)  // 戸 を ど と読むのは 井戸/木戸 の後ろだけ(さらににど が さらに二戸 になりうる。4208、ユーザ指摘)
        "とみさと": ["十三里": 4000], "ばんく": ["万句": 5000], "たえられる": ["絶えられる": 3000],
        // 未(ひつじ=干支)は接頭の 未(み: 未解決)と同じ字なので LM の値段が安く(未 5,063/羊 6,034)、後ろの語との組が LM に無いと 羊 に勝つ
        // (ひつじりょうり が 未料理 だった。ひつじのにく/ひつじがいる は 羊→の/が の組があって元から 羊。4218、ユーザ報告)。
        // 未年(ひつじどし)は 1 語なので変わらない
        "ひつじ": ["未": 3000],
        // 小説の検査 別の切り方・別の漢字・カタカナ等の割り込み(4210)
        "いまじぶん": ["今時分": 3000], "たきのみず": ["滝ノ水": 4000], "てんと": ["奠都": 5000], "にゅうじゃく": ["入寂": 3000],
        "てんがい": ["天外": 3000, "天界": 3000], "せんたい": ["戦隊": 3500], "こうさ": ["交叉": 3000], "あつくるしい": ["熱苦しい": 2000],
        "いかり": ["碇": 2000], "くびれ": ["縊れ": 3000, "括れ": 2000], "かんさつ": ["監察": 2000], "なかご": ["仲子": 3000],
        // 1字で単独の名詞としてはまず使わない(〜観・海〜・サン)。タンクに観/と海に/木のサン だった(4205、ユーザ指摘)
        "かん": ["観": 4000], "かい": ["海": 4000],
        // の+リスト(のりすとに が ノリスとに だった。人名の ノリス が読みの頭を取る。4074、ユーザ報告)
        "のりす": ["ノリス": 6000],
        // 悔いよ(悔いる の文語寄りの命令形)。にくいよねえ/にくいよ が に悔いよねえ/に悔いよ だった(4089、ユーザ指定。に悔いよねえ は 4 番めに)
        "くいよ": ["悔いよ": 1500],
        // しょう の 賞 は seed で文の部品に足した(4099。しょうをとる が 省をとる だった)。語の頻度が高い(4212)ので、そのままだと
        // ともでしょう が とも出賞、このしょう が この賞(この章 の指定を崩す)になる。賞+を+取る などの連語(加点 3000)で立てる
        "しょう": ["賞": 2500],
        // きょうよう: 文の中で名詞として使うときは 教養 を先に(きょうようをみにつける/きょうようがある が 供用を身につける/供用がある だった。
        // 語の頻度は 供用 6328 < 共用 6341 < 教養 6391 でほぼ横並び)。供用 は土木・行政の語なので大きく、共用 は僅差なので小さく下げる。
        // 共用部分/共用する のように組や活用で決まる形はそのまま(4101)
        "きょうよう": ["供用": 1500, "共用": 300],
        // 〜する/〜できる の形は文の途中でも 共用、強要、供用 の順(できょうようできる が で強要できる だった。名詞の 共用 の減点 300 が
        // 活用形にも掛かっていた。名詞の減点は活用形に掛けず(multiClauseHomophoneDemotionUnderivedOnlyReadings)、活用形はここで並べる。
        // 文の頭は leadingSurfaceOrdersByReadingPrefix。4102、ユーザ報告)
        "きょうようす": ["強要": 200, "供用": 400], "きょうようし": ["強要": 200, "供用": 400], "きょうようでき": ["強要": 200, "供用": 400],
        "きょうようさ": ["強要": 200, "供用": 400], "きょうようせ": ["強要": 200, "供用": 400],
        // 今日+暇だ(きょうひまだ)が 共匪/強皮+まだ、車+だ(これはくるまだ)が 車田(姓)になっていた(4102、暇 の値を直す途中で見つけた)
        "きょうひ": ["共匪": 3000, "強皮": 3000], "くるまだ": ["車田": 2500],
        // 朝間(まれな語)が文の中で 浅間 に勝っていた(あさまのむこうに が 朝間の向こうに。語だけの あさま は 浅間 が先頭。小説の全文の検査 4105)
        "あさま": ["朝間": 2500],
        // 唐代 が文の中で 灯台 に勝っていた(とうだいのある が 唐代のある。語だけの とうだい は 灯台、東大、当代、唐代 の順。
        // 唐代の時代 とはあまり言わないので、文の中でも 灯台 を先に。4106、ユーザ指定)
        "とうだい": ["唐代": 1500],
        // ちょい+前/後(ちょいまえ が チョイ前。語だけの ちょい は ちょい、チョイ の順なのに、文の中は LM の値で チョイ が先だった。
        // 4108、ユーザ報告)
        "ちょい": ["チョイ": 1500],
        // 久留里(地名)+と が くるりと を取っていた(くるりとまわる が 久留里と回る。4111)
        "くるり": ["久留里": 3000, "久留利": 3000],
        // まれなカタカナの語・固有名が日常の語を取っていた(小説の全文の検査の残り 4112)。まっかだ が マッカだ、ちょっとまて が ちょっとマテ、
        // あてなをかいた が アテナを書いた、あれるにまかせた が アレルに任せた、まるでまるただ が まるでマルタだ、ぎんいろにひかる が 銀色にヒカル、
        // はしからたらすように が 端からタラス用に、かぜにふかれたくさばなが が 風に吹かれたくサバナが、からだのつくりが が 体の旁が、
        // びんせんとふうとうが が ビンセント封筒が、こうなってしまった が 耕ってしまった(耕う はまれ)
        "まっか": ["マッカ": 2000], "まて": ["マテ": 2000], "あてな": ["アテナ": 4000], "あれる": ["アレル": 2500],
        "まるた": ["マルタ": 1500], "ひかる": ["ヒカル": 2500], "たらす": ["タラス": 3000], "さばな": ["サバナ": 3000],
        "つくり": ["旁": 3000], "びんせんと": ["ビンセント": 4500], "まるく": ["マルク": 1500], "うなっ": ["耕っ": 3000],
        // 活用の語の同点(定額)が、強調のカタカナの表記・まれな字に倒れていた(4112)。つったっていた が ツッ立っていた、すっぱだかだ が スッ裸だ、
        // かおをねじまげる が 顔をネジ曲げる、おなかをけっとばす が お腹をケッ飛ばす、いたまなくなった が 悼まなくなった
        "つった": ["ツッ立": 600, "尖っ立": 600, "突った": 300], "すっぱだか": ["スッ裸": 600],
        "ねじまげ": ["ネジ曲げ": 1500, "捩じ曲げ": 1500, "捻じまげ": 1500, "捻じ曲げ": 1000],
        "ねじまげる": ["ネジ曲げる": 1500, "捩じ曲げる": 1500, "捻じまげる": 1500, "捻じ曲げる": 1000],
        "けっとば": ["ケッ飛ば": 1500, "蹴っとば": 500], "けっとばす": ["ケッ飛ばす": 1500, "蹴っとばす": 500],
        "いたま": ["悼ま": 400], "いたん": ["悼ん": 400],
        // いたんだ の seed(痛んだ が先頭。4186)を文の中では効かせない(ここにいたんだ/犬がいたんだ が ここに痛んだ/犬が痛んだ になった)
        "いたんだ": ["痛んだ": 3500],
        // 連用形+つつ を足したら、はなれていきつつあった が 離れて生きつつあった になった(生きつつ と 行きつつ は同点で 生き が先)
        "いきつつ": ["生きつつ": 500, "活きつつ": 500, "逝きつつ": 500],
        // 文の終わりの さ を 差 から外すと、いくのさ が 生野さ(地名)になった。生野区/生野銀山 は 1 語で出る
        "いくの": ["生野": 3000, "幾野": 3000], "たと": ["田堵": 4000],
        // 姓の 花墻/花垣(はながき)が 花+が+き… を跨いでいた(はながきれい が 花墻例。4112)
        "はながき": ["花墻": 5000, "花垣": 4000],
        // ユーザ報告 4113: おみやげでもってって が お土産デモってって(デモる の活用)、くるまやめなよ が 車已めなよ(已める は現代文で使わない。
        // 已める ほかは suppr に入れ、やめる 単独のときだけ末尾に出す)、はすべて が は統べて
        // (すべて は かな が先頭。統べて は 統べる の活用で、助詞の直後の値引きで かな に勝っていた)、ありはしない が 有りはしない
        "でもっ": ["デモっ": 5000],
        // 文の終わりの連用形(4120)で、まれな表記が先頭に来た: 腰を雨下し(雨下=うか)、手に以ち(以つ)、飯を喰い
        "うかし": ["雨下し": 5000], "もち": ["以ち": 5000], "くい": ["喰い": 1500], "たおし": ["仆し": 5000, "斃し": 5000], "あてがい": ["宛てがい": 3000, "宛行い": 5000],
        // 打つ が先(じっきでうつとでます が 実機で撃つと出ます だった。撃つ→と の組が LM で少し強い。銃を撃つ は連語の表。4120、ユーザ報告)
        "うつ": ["撃つ": 800, "討つ": 800],
        // くう の 空/腔 は名詞の読みとしてまれ(ひるまくうの が 昼間空の、くうのと が 空のと だった。食う が先。4120、ユーザ報告)
        "くう": ["空": 4500, "腔": 4500],
        // まし の 麻紙 はまれ(ずいぶんましですよ の 2 番めだった。4120)。増し は 力を増し の連用形があるので下げない(比較の まし は まし+です/だ の組)
        "まし": ["麻紙": 5000, "マシ": 2000],
        // ぶるー は ブルー が先(4120、ユーザ指定)。blue は肉の焼き具合の語(compenser)で、ラテン文字が先の規則の例外にする。
        // ぶるーの は ブルーの(人名 ブルーノ を下げる)
        "ぶるー": ["blue": 3000], "ぶるーの": ["ブルーノ": 4000, "blueの": 3000],
        // 名の けいいち は 敬一(単文節の先頭)。姓の後ろで LM の組がある 圭市/恵市、旧字体の 惠市 が勝っていた(おがわけいいち が 小川惠市。4120、ユーザ指摘)
        // 慶一/圭一 は LM に 名→の の組があり、おがわけいいちのは で 敬一 に勝った
        "けいいち": ["圭市": 3000, "惠市": 4000, "恵市": 3000, "慶一": 2000, "圭一": 2000, "恵一": 1500, "啓一": 1500],
        // ひとり/ふたり は かな が先(4120、ユーザ指定)。数の 1人/2人 は LM で安く、うちふたりが が うち2人が だった
        "ひとり": ["1人": 3000, "一人": 3000], "ふたり": ["2人": 3000, "二人": 3000], "いっしょ": ["一緒": 3000],
        // 数の古い書き方 廿/卅/卌(二十/三十/四十)は下げる(にじゅうなな が 廿七 だった。小説の検査 4120、ユーザ指定)
        "にじゅう": ["廿": 5000], "にじっ": ["廿": 5000], "にじゅっ": ["廿": 5000], "さんじゅう": ["卅": 5000], "さんじっ": ["卅": 5000],
        "さんじゅっ": ["卅": 5000], "よんじゅう": ["卌": 5000], "しじゅう": ["卌": 5000],
        // 名詞の やめ(もうやめだ/やめにした)は かな が先(語だけの やめ と同じ)。已む/熄む を抑制すると、やむ の動詞の命令形・仮定形の
        // 病め や辞書の 止め が立った(もうやめだ が もう已めだ → もう熄めだ。4116)。表記が やめ ちょうどのものだけ下げる
        // (病める時も のような活用の形は変えない: multiClauseHomophoneDemotionExactOnlyReadings)
        // 地名の 八女/矢目 も同じ読みで、かな の やめ より安い(もうやめだ が もう八女だ)。八女市/八女茶 は 1 語で出る
        "やめ": ["病め": 3000, "止め": 500, "八女": 3500, "矢目": 3500],
        // 区切りの誤り(小説の検査。4124): 稀な語・人名が かな の語の並びを 1 ノードで呑む
        // (まっしろだ が 抹しろだ、よくゆうよ が 欲有余、ぼくのうでは が 牧農では、ふくのうえから が 福之上から、
        // まつうちに が 松内に、おくるわ が お郭、とくちょうだ が 得長蛇、かんかんてりだ が カンカンて李だ、
        // ほおだけが が 朴田怪我、かささして が 笠沙して、こくびをかしげ が 黒尾を傾げ)
        "まっしろ": ["抹しろ": 5000], "よくゆうよ": ["欲有余": 5000], "ぼくのう": ["牧農": 4000],
        "ふくのうえ": ["福之上": 5000], "まつうち": ["松内": 3000], "おくるわ": ["お郭": 6000],
        "ちょうだ": ["長蛇": 3000], "り": ["李": 4000], "ほおだ": ["朴田": 4000], "かささ": ["笠沙": 5000, "笠佐": 5000],
        "くろお": ["黒尾": 3000], "こくび": ["黒尾": 4000],
        // のせてって が 載せ照って(て形+って=ていって。照る の派生が安い)
        "てって": ["照って": 4000, "輝って": 4000],
        // 区切りの誤り(小説の検査。4125): きれいなこえだ が きれいな小枝、いたみのなかで が 伊丹の中で、
        // ぼくのりょうめに が 僕の量目に、やりえじゃねえか が 鎗柄じゃねえか、すこしまがっていた が 少し紛っていた、
        // ゆうしょくのあと が 有色の後、きゅうなかいだん が 喜友名会談、かれはとの が 彼は徒の、
        // かきおえると が 火器終えると
        // 4127: 小枝 を下げたら させるこえだ が させる子枝 になったので 子枝 も。げんこうのゆそう が 現行の輸送、
        // せいもんのまえに が 誓文の前に、ゆそういんが が 輸送因果(現行の/誓文の/因果 は Wikipedia の bigram で強い)、
        // かんぱんいん が 乾板韻(乾板 は写真の古い感材でまれ)、こうさてんを が 交叉点を(追加語彙の 交叉点 が連文節で勝つ。
        // 単文節は seed で 交差点 が先頭)
        "げんこう": ["現行": 1200], "かんぱん": ["乾板": 500], "こうさてん": ["交叉点": 4500], "せいもん": ["誓文": 1500],
        "いんが": ["因果": 1000],
        // あらいばに が 新井場に(人名・地名の 新井場 が 洗い場 より安い。4127)
        "あらいば": ["新井場": 3000],
        // したごころが が した心が(心 の連濁の読み ごころ が かなの後ろに単独で立っていた。真心 等は別の語)、
        // やせんじゃけっと が 痩せんジャケット(痩せん=痩せない のくだけた形はまれ。4127)
        "ごころ": ["心": 3000], "やせん": ["痩せん": 3000],
        "こえだ": ["小枝": 2000, "子枝": 3000], "いたみ": ["伊丹": 2500], "りょうめ": ["量目": 4000],
        "やりえ": ["鎗柄": 5000, "槍柄": 5000], "まがっ": ["紛っ": 4000], "ゆうしょく": ["有色": 3000],
        "きゅうな": ["喜友名": 5000], "と": ["徒": 3000], "かき": ["火器": 2500],
        // ちょうこう+する/できる は seed の順(調光 → 聴講 → 長考 → 朝貢 → 調香 → 釣行)。調光 は語 LM に無く、こべつにちょうこうできます が
        // 個別に聴講できます だった(4126、ユーザ報告)
        "ちょうこう": ["聴講": 1500, "長考": 1700, "朝貢": 1900, "調香": 2100, "釣行": 2300],
        "すべて": ["統べて": 3500, "総べて": 3000, "総て": 2500, "凡て": 3500, "渾て": 3500],
        // 小説の検査の『区切りが違う』その5(4131)。読みの頭を取るまれな語・人名・活用形
        // きのさんが が 紀埜さん、とゆう が 都邑、ふといこえ が 太藺+越え、いわでうち が 岩出+うち、みちをいくひと が 幾人、おれのだ が 居れ+の、
        // いっぽんのきに が 一本+退き
        "きの": ["紀埜": 4000], "とゆう": ["都邑": 4000], "ふとい": ["太藺": 4000, "莞": 4000, "太井": 4000], "いわで": ["岩出": 3000],
        "いくひと": ["幾人": 5000], "おれ": ["居れ": 4000], "のき": ["退き": 4000],
        // いかのご が 以下の子 だった(ご と読む 子 は名前の中だけ。4131、ユーザ指定: 以下の語)
        "ご": ["子": 3000],
        // しゅりにいくときも が シュリに行く だった(言語モデルの シュリ が安い。映画の題名などで Wikipedia に多い。4130、ユーザ報告: 首里 を先に)
        "しゅり": ["シュリ": 3000],
        // 小説の検査の『区切りが違う』その6(4132)。こしにあて が 越しに、たたみに が 畳みに
        "こし": ["越し": 2000, "漉し": 2000, "超し": 2000, "越": 3000], "たたみ": ["畳み": 3000],
        // その8(4136)。かたをゆする が 輸する、せなかのうしろ が セナ+嘉納/化膿+しろ、げんき が 原器、ふゆのひと が 冬の+妃+と、ひはくれて が 比は
        "ゆする": ["輸する": 4000], "かのう": ["嘉納": 3000], "せな": ["セナ": 3000], "げんき": ["原器": 3000], "ひ": ["比": 2000, "妃": 3000],
        // あるかれの が 歩行かれ
        "あるかれ": ["歩行かれ": 4000],
        // その9(4137)。りくへ/ごかいへ が 陸経/誤解経、ごにん が 誤認、こぶしに が 鼓舞しに、こうしなさい が 抗し、いっぱいあった が 一把居合った、
        // あのうたなの が 安濃棚の、すてきなとこよ が 常世、みたよ が 三田よ、しずめ が 沈透め、すぐうしろ が 素寓しろ、いちだいは が 位置大芭
        "こぶし": ["鼓舞し": 3000],
        "いっぱい": ["一把": 4000], "あのう": ["安濃": 4000, "安能": 4000], "とこよ": ["常世": 3000],
        "しずめ": ["沈透め": 5000], "すぐう": ["素寓": 5000, "素遇": 5000], "だいは": ["大芭": 5000], "いさ": ["伊佐": 2000],
        "つぎつぎ": ["次次": 4000], "かもつせん": ["貨物線": 1500], "いちだい": ["一大": 2000], "なんせん": ["何銭": 4000],
        // その10(4138)。はきおえた が は+気負えた、うるせえっ が 漆瀬、わかれりゃあ が 和歌れ、うしろへずれ が うしろ+剥れ、へはらみ が へは+ラミ、
        // りめんやはしら が 裏面+八柱、くねり が 句練り、かわいけりゃ が 川池、かんなだわ が カンナダ、ねじり が ねじ利、すくんだ が 空くんだ、
        // さかりだし が 差借り、みっかかん が 三日+上秋、あわれっぽく が 会われっぽく、たてかた が 縦型、ごーんと が ゴーント、どうがみごと が 堂神、
        // すこし が 須古+し、ひょうしき が 拍子木、せつない が 説ない、かいこてき が 解雇的、とおがわ が と+お側、きたほう が 北法、とめで が と+愛で、
        // いいおえた が 飯尾+得た、おりて が 織り手、ちかみち が 地下道、かいちょうさ が 回調査、いきなかたち が 生中+たち、からむし が から+無死、
        // しゃき が 者気、いわぬばかりの が 岩+ヌバ+狩野、ようなかまえ が 中前田、かたや が 方屋、はんのうし が 飯能市、かわぞうり が 川草履、
        // よっかかいつか が 四日+海塚、かおかどうか が かお+華道家、くちとめもと が 口留+本
        "きおえ": ["気負え": 4000, "気勢え": 5000, "競え": 5000], "うるせ": ["漆瀬": 5000], "わかれ": ["和歌れ": 5000, "倭加れ": 5000], "ずれ": ["剥れ": 4000],
        "らみ": ["ラミ": 4000, "徠未": 5000, "楽未": 5000], "やはしら": ["八柱": 4000], "くねり": ["句練り": 5000, "句煉り": 5000, "句根利": 5000],
        "かわいけ": ["川池": 6000, "河池": 6000], "かんなだ": ["カンナダ": 4000], "ねじり": ["ねじ利": 5000, "ネジ利": 5000], "すくんだ": ["空くんだ": 4000],
        "さかり": ["差借り": 5000], "かんだけ": ["上秋": 5000], "あわれっぽく": ["会われっぽく": 5000, "合われっぽく": 5000, "遭われっぽく": 5000],
        "たてかた": ["縦型": 3000, "建て型": 4000, "縦方": 4000], "ごーんと": ["ゴーント": 4000], "どうがみ": ["堂神": 5000], "すこ": ["須古": 4000, "須子": 4000, "須小": 4000],
        "ひょうしき": ["拍子木": 4000], "せつない": ["説ない": 5000], "かいこてき": ["解雇的": 4000, "解雇敵": 5000], "おがわ": ["お側": 3000],
        "きたほう": ["北法": 5000, "北方": 2500], "めで": ["愛で": 3000], "いいお": ["飯尾": 3000], "おりて": ["織り手": 3000], "ちかみち": ["地下道": 5000],
        "かいちょうさ": ["回調査": 5000, "会調査": 5000, "下位調査": 5000], "いきなか": ["生中": 4000], "むし": ["無死": 4000],
        "しゃき": ["者気": 5000, "社気": 5000, "車軌": 4000], "ぬば": ["ヌバ": 5000], "かりの": ["狩野": 3000], "なかまえだ": ["中前田": 5000], "かたや": ["方屋": 4000],
        "はんのうし": ["飯能市": 3000], "かわぞうり": ["川草履": 4000], "かいつか": ["海塚": 4000, "皆塚": 4000], "かどうか": ["華道家": 5000],
        "くちとめ": ["口留": 4000], "へずれ": ["剥れ": 5000], "こだまし": ["小騙し": 4000, "小だまし": 4000],
        "せや": ["勢屋": 4000, "瀬屋": 4000, "瀬谷": 3000], "おるが": ["オルガ": 4000], "つるが": ["敦賀": 3000, "鶴賀": 4000],
        // その11(4140)。ありあけ が 有り明け、ずじょう が 図上、すいとう が 水稲、てんじょう が 天上、たけのかわ が 岳の川
        // おかいどくに が お解読に(辞書の 1 語。解読 に お は付かない。4142、ユーザ報告)
        "おかいどく": ["お解読": 5000],
        // ふくようにしましょう が 拭くようにし+魔性、あとあとらく が 後+アトラク(4142)
        "ましょう": ["魔性": 4000, "魔障": 4000], "あとらく": ["アトラク": 6000],
        // その13(4152)。壁づたいに裏 が 新浦、可愛けりゃ が 河池、口と目もと が 留本、松の木 が 松木、頬から草 が お唐草、鼻先 が 花咲、
        // 降り立ち が 折立、裏や が 宇良家、右わき が 身際、家に が 言えに、富士や が 藤谷
        "しんうら": ["新浦": 5000], "にうら": ["二浦": 6000, "仁浦": 6000], "さんまい": ["三昧": 3000], "きあげ": ["生揚げ": 6000], "つきやま": ["月山": 4000], "とがし": ["富堅": 6000, "富樫": 4000, "戸柏": 4000, "戸樫": 4000, "冨樫": 4000, "藤樫": 4000], "とめもと": ["留本": 6000], "まつのき": ["松木": 5000, "松ノ木": 3000], "おからくさ": ["お唐草": 6000], "はなさき": ["花咲": 5000, "花崎": 5000], "おりたち": ["折立": 5000], "うらや": ["宇良家": 6000, "浦屋": 6000, "浦矢": 6000, "裏家": 6000], "みぎわ": ["身際": 5000], "いえに": ["言えに": 6000], "ふじや": ["藤谷": 3000, "富士屋": 3000],
        // 『別の漢字』その1(4154)。月給 が 月弓、車間 が 写巻、路地 が 露地、後輪 が 降臨、廊下 が 老化(BCCWJ で 路地 959/露地 174、
        // 後輪 176/降臨 150、廊下 2998/老化 587。話し言葉・書き言葉の頻度で先にする。降臨/老化 は前後の語があれば勝てる幅)
        "げっきゅう": ["月弓": 6000], "しゃかん": ["写巻": 6000], "ろじ": ["露地": 1500], "こうりん": ["降臨": 1500], "ろうか": ["老化": 800, "狼火": 5000],
        // うた は 歌(その歌が/ナミの歌 が 詩 だった。詩 は ふつう し と読む。単文節は 歌 が先頭。4159)
        "うた": ["詩": 1500],
        // 『別の漢字』その3(4163)。BCCWJ で多いほうを先に(胸 9637/棟 1317、全身 3434/前身 375、微笑 1253/微小 339、
        // 感触 1140/官職 189、階段 4182/会談 1591、山道 573/賛同 490)。前後の語があれば少ないほうも勝てる幅
        "むね": ["棟": 1500], "ぜんしん": ["前身": 1500], "びしょう": ["微小": 1000], "かんしょく": ["官職": 2000],
        "かいだん": ["会談": 1000], "さんどう": ["賛同": 800],
        // その4(4164)。筐/新名/点棒 はまず使わない(BCCWJ で 0〜8)。寝る 10679/練る 893、光景 2414/後継 1228
        // その5(4180)。門酌(もんく)はまず使わない(詩の文句 が 市の門酌 だった)、回転計 の 回転系
        "もんく": ["門酌": 5000], "かいてんけい": ["回転系": 3000],
        // その6(4182)。まず使わない読み・表記(樹立 を こだち、載り方、炊ぐ、寓する、筐、酌み、適わない/称わない、後続社)と、
        // BCCWJ で少ないほう(抗原 475/高原 1237、球形 140/休憩 1783)。着られた は 切られた の後ろへ、掻き取る は 書き取る の後ろへ。
        // 形(かた)は 型/方/肩 の後ろへ(かた と読むのは 形見/手形 などの語の中。ぼくのかたを が ぼくの形を だった)
        "こだち": ["樹立": 4000], "のりかた": ["載り方": 3000], "かきと": ["掻き取": 1500],
        "こうぞくしゃ": ["後続社": 4000, "航続社": 4000], "かしぐ": ["炊ぐ": 3000], "ぐう": ["寓": 4000, "遇": 4000], "ばこ": ["筐": 3000, "筺": 3000],
        "こうげん": ["抗原": 1000], "きられ": ["着られ": 2000], "かなわ": ["適わ": 3000, "称わ": 3000], "くみ": ["酌み": 2500],
        "きゅうけい": ["球形": 1500], "かた": ["形": 1500],
        // 遭いたい(会いたいときに会う が 遭いたいときに遭う だった。遭う は望まないことなので たい と結ばない。4182 の確認中に見つけた)
        "あいたい": ["遭いたい": 3000],
        // 等価 は 糖化 の後ろ(ユーザ指定 4184。とうかに が 透過に→投下に→等価に→糖化に だった)
        "とうか": ["等価": 600, "灯火": 700, "桃花": 800],
        // まれな語が 連体詞 こんな/丼 の頭を取る(はこんなので→破婚なので、にくどんなので→に瞿曇なので。4227)
        "はこん": ["破婚": 6000], "くどん": ["瞿曇": 6000],
        "はこ": ["筐": 3000], "しんみょう": ["新名": 3000, "新明": 3000], "てんぼう": ["点棒": 3000], "ねる": ["練": 1500], "こうけい": ["後継": 1000, "公卿": 3000],
        // けして は 消して(けしてかまいません が 決して構いません だった。決して の読みは けっして。4160、ユーザ指定)
        "けして": ["決して": 3500],
        // その12(4142)。ぼくとうごと が 濹東+誤倒、深い息 が 桴海、旧道は終り が 尾張
        // こくさんだいず が 国産ダイズ(生物の名前のカタカナ。文の中では 大豆 を先に。4144、ユーザ報告)
        "だいず": ["ダイズ": 3000],
        // こみっとはされてない が コミット+派されてない(派する の活用。強調の は+されてない。4145、ユーザ報告)
        "はされ": ["派され": 6000, "破され": 6000],
        "ごとう": ["誤倒": 5000], "ぼくとう": ["濹東": 3000], "ふかい": ["桴海": 5000], "おわり": ["尾張": 2500],
        "ありあけ": ["有り明け": 3000], "ずじょう": ["図上": 3000], "すいとう": ["水稲": 2500],
        "てんじょう": ["天上": 2500], "たけ": ["岳": 2500],
        // とりあえず が 取り合えず(とりあえ+ず の形で出る。4133、ユーザ指摘)。うしろ/そのあと は かなを先頭に(4133、ユーザ指定。
        // かな正書の表だけでは 後 の方が安かった)
        "とりあえず": ["取り合えず": 4000], "とりあえ": ["取り合え": 4000, "取りあえ": 4000, "取合え": 4000],
        "うしろ": ["後": 4000, "後ろ": 3000], "そのあと": ["その後": 3000], "うしろで": ["後ろ手": 2000, "後手": 4000],
        // 小説の検査の『区切りが違う』その7(4134)。くろいいた が 黒井+板、ひとがき が 人が+帰臥
        "くろい": ["黒井": 3000], "きが": ["帰臥": 4000],
        // なんできたがわさん が 何+できた+が+和算、そんなのでるのか が 損+なので+る+の+か(4134、ユーザ報告)
        "わさん": ["和算": 3000, "和讃": 3000],
        // かな正書の表(できてる)だけでは かな の できてる の方が高かった(インストールも出来てるって。4134、ユーザ報告)
        "できてる": ["出来てる": 3000], "できてるって": ["出来てるって": 3000],
        // しけんうかった が 4件受かった(かなの数詞 し=4 と 件/軒。よんけん と読むのがふつう。4135、ユーザ報告)
        "しけん": ["4件": 4000, "4軒": 4000],
        // 小説の検査の『区切りが違う』から(4129)。読みの頭や切れ端を取るまれな語・活用形
        // のじに が 野路に(の字に)、なにかもって が 何あに+鴨って、すりあって が 刷+あって、みなとがめ が みなと+亀、はめたてに が 食め+縦に、
        // みょうにちからの が 明日+からの(妙に力の)、たたみに が た+民に、
        // ふともも が 歩+ともも(ふ で始まる活用形の 附属して 等に効かないよう 歩 だけ)、ちりょうてき が 遅慮+雨滴(雨滴 の登録で)、もうてちょう が もう+手帖(手帳 を先に)、きいたなみの が 木板+並みの、なぜかまけて が なぜ+感けて、
        // みなとについた が みなと+似付いた
        "のじ": ["野路": 3000, "能治": 3000, "野事": 3000, "野子": 3000, "野治": 3000, "野地": 3000], "かもっ": ["鴨っ": 5000], "すり": ["刷": 4000], "がすり": ["絣": 4000, "飛白": 4000], "がめ": ["亀": 3000],
        "はめ": ["食め": 5000, "喰め": 5000], "みょうにち": ["明日": 3000],
        "たみ": ["民": 3000], "てちょう": ["手帖": 1500], "きいた": ["木板": 5000], "かまけ": ["感け": 4000], "につ": ["似付": 4000, "似つ": 4000], "ふ": ["歩": 4000], "ちりょ": ["遅慮": 3000, "知慮": 3000, "智慮": 3000],
        // かな の語が、まれな語・固有名の漢字になっていた(小説の検査の『原文はかな、変換は漢字』の一覧から。4113、ユーザ指定)。
        // 両手を海路に回した(うなじ)、しんとして が 親睹して、ことしのあきは が 今年の秋葉、ありはしない が 有橋ない、なにをしたんだ が 何を湑んだ、
        // あごをしゃくった が 顎を杓った、ひだりにはらみ が 左に腹身、すごあじ が 巣子味、ひどくしびれ が 披読し鰭、そのたび が その他日、
        // このちかくで が この地殻で、あるもんか が ある門下、ここへきて が ここ経来て、でぬけた が 出抜けた、みえたようだった が 見えた用立った、
        // あやしげな が 愛子げな、ふたつしか が 布達しか、ねつがこもり が 熱が小森、なんどもならし が 何度も奈良市、みんなしまへ が 水納島へ、
        "うなじ": ["海路": 5000], "しんと": ["親睹": 5000], "あきは": ["秋葉": 3000], "ありはし": ["有橋": 5000], "したん": ["湑ん": 5000],
        "しゃくっ": ["杓っ": 3000], "はらみ": ["腹身": 3000, "原見": 3000], "すご": ["巣子": 4000], "ひどく": ["披読": 5000], "たび": ["他日": 4000],
        "ちかく": ["地殻": 2000], "もんか": ["門下": 2500], "へき": ["経来": 5000], "へく": ["経来": 5000], "でぬけ": ["出抜け": 5000],
        "ようだっ": ["用立っ": 5000], "あやし": ["愛子": 4000], "ふたつ": ["布達": 4000], "こもり": ["小森": 2000],
        "みんなしま": ["水納島": 3000],
        // 名の まり(麻里)+は が別の名に取られていた(なかはらまりは が 中原鞠葉。4113、ユーザ指定: 文脈で判断)。まりの+名詞 は
        // の を吸った語の規則(multiClauseParticleAbsorbingNameBeforeNounPenalty)を広げた。マリノさん(4108)は変えない
        "まりは": ["鞠葉": 3500],
        "まりも": ["麻里茂": 4000, "真理茂": 4000, "真里茂": 4000, "真理萌": 4000, "毬裳": 4000],
        // 有(う。仏教の語)+なる が 唸る を跨いでいた(いぬがうなる が 犬が有なる。4112)
        "う": ["有": 3000],
        // いかれそう は 辞書の イカれる の活用しか立たず、置いて の後ろを下げると 追い手+イカれそう に移った(おいていかれそうになる)
        "いかれそう": ["イカれそう": 5500, "イカレそう": 5500],
        // キモそう(キモい の活用の 1 語。助詞の直後の派生の定額 5000)が とき+も+そう に勝っていた(かいてるときもそうで が
        // 書いてるとキモそうで。4109、ユーザ報告)。キモそう は候補に残る
        "きもそう": ["キモそう": 4500],
        // 人名の並び(4107、ユーザ指定)を文の中でも: けいこ は 圭子、恵子、景子、慶子、桂子 の順(のざわけいこ が 野沢恵子 だった。
        // 姓の後ろで 稽古 が 圭子 を越えないよう 圭子 を少し上げる)。まり は 麻里 を マリ より先に(なかはらまり が 中原マリ)
        "けいこ": ["圭子": -200, "恵子": 600, "慶子": 250, "桂子": 100],
        "まり": ["マリ": 3200],
        // 湖(こ)は 湖畔/湖水 などの部品の読み。このままで が 湖のままで だった(一括チェック 4094)
        "こ": ["湖": 4000],
        // よく使う言い回しの一括チェック(4094): まれな語・読みが先頭だった
        "おさき": ["尾裂き": 6000, "尾埼": 6000, "小先": 6000, "尾先": 4000],
        "なんじ": ["汝": 4000, "爾": 4000, "儞": 4000],
        "しだい": ["氏第": 6000, "氏台": 6000, "四大": 4000],
        "とどき": ["塗々木": 6000, "届木": 6000, "藤々木": 6000, "十時": 6000],
        "つかれ": ["着かれ": 3000, "付かれ": 3000, "就かれ": 3000],
        "いや": ["否": 4000],
        "うねる": ["迂ねる": 4000],
        // 丁寧の お/ご の付いた形どうしの並び(お返事/お変じ、ご依頼/ご以来、ご都合/御都合。4096)
        "おへんじ": ["お変じ": 3000],
        "ごいらい": ["ご以来": 3000],
        "ごつごう": ["御都合": 500],
        // よく使う言い回しの一括チェック 2 回め(4095)
        "へんじ": ["変じ": 6000],
        "もうしおくれ": ["申し送れ": 3000],
        "いくね": ["生根": 6000, "育根": 6000],
        "もうね": ["舞根": 6000],
        "あえな": ["和えな": 3000],
        "ふり": ["古": 4000],
        "かし": ["課し": 2500],
        "おこられ": ["起こられ": 2500],
        "ら": ["等": 4000],
        "つくよ": ["月泳": 6000, "月詠": 6000],
        "いきな": ["生名": 6000],
        "よろしく": ["良ろしく": 6000],
        // お磯(おいそ)は名前などのまれな語。おいそがしいようでしたら が お磯が強いようでしたら だった(4092、ユーザ指定)
        "おいそ": ["お磯": 6000],
        // 途次/徒事/徒爾/都司 は文の中ではまず使わない。ほんのとじ が 本の途次 だった(4089)
        "とじ": ["途次": 4000, "徒事": 4000, "徒爾": 4000, "都司": 4000],
        // まーぼーどうふていしょく が 麻婆豆腐抵触 だった(抵触/牴触 は ほぼ に の後ろだけ。に+抵触 は加点で守る。抵触する/抵触して は下げない(UnderivedOnly)。4085、ユーザ指定)
        "ていしょく": ["抵触": 3000, "牴触": 6000, "牴觸": 6000, "觝触": 6000],
        // となかがいい が 門中がいい だった(読み となか の 門中/兎中/戸仲/渡中/渡仲 は名前などのまれな語。と+仲 の断片を勝たせる。4083、ユーザ報告)
        "となか": ["門中": 6000, "兎中": 6000, "戸仲": 6000, "渡中": 6000, "渡仲": 6000],
        // 燃す/模す/摸す(もす)は稀な動詞。いままでもしましたか/それもしましたか が 今まで模しましたか/それ模しましたか だった
        // (〜も+しましたか)。丁寧の形(もしまし…)だけ下げる。城を模した/動物を模した形 は そのまま(4074、ユーザ指定)
        "もし": ["燃し": 3000, "摸し": 3000],
        "もしまし": ["燃し": 6000, "模し": 6000, "摸し": 6000],
        "もして": ["燃し": 3000, "摸し": 3000],
        // そうでもしないと が そうで+模しない(その10、4138)。もし 全体を下げると 白を模した まで下がるので 否定の形だけ
        "もしない": ["燃し": 4000, "模し": 4000, "摸し": 4000],
        // ひま の まれな語(4068、ユーザ指定)
        "ひま": ["蓖麻": 6000, "妃茉": 6000, "日真": 6000, "隙": 2000],
        // 惨禍 は戦争の惨禍のために misc に登録した(4066)。登録語の優遇で 参加の仕方/酸化を防ぐ/デモに参加 まで 惨禍 になったので、
        // 文の中では大きく下げ、戦争+の の後(上の助詞越しの組 9000)だけ上げる
        "さんか": ["惨禍": 7000],
        "かんりょう": ["官僚": 800],
        // いき+ます系(行きませんか/行きます/行きました)。活用派生は定額で 行き/生き/活き が同点になり、並びが表の順で決まって
        // いっしょにいきませんか が 一緒に生きませんか だった(4041、ユーザ報告)。同点を割るだけの幅
        "いきま": ["生き": 300, "活き": 400],
        // 御願い は LM に無く(お願い 6411)、単独の おねがいします は お願いします が先頭なのに、助詞の後ろ(でおねがいします)では
        // 活用の 御願いします が 2500 差で先頭だった(4048、ユーザ報告)。活用した形にも掛かる
        "おねがい": ["御願い": 3000],
        // 礼文 の LM は地名 れぶん の分で安い。れいぶん の連文節では 例文 を先に(4058、ユーザ指定)
        "れいぶん": ["礼文": 3000, "禮文": 3000],
        // せいとう は文脈によらず 正当、きょうわ は 協和 を先に(日本国憲法前文の 正当に選挙された/諸国民との協和。4061、ユーザ指定)
        "せいとう": ["政党": 3000, "征討": 3000, "正統": 3000],
        "きょうわ": ["共和": 1000, "享和": 1000],
        "われら": ["我ら": 3000, "我等": 3000],
        "わがくに": ["我が国": 3000],
        // 送り仮名の無い 旧仮名遣 は 旧仮名遣い の後ろ(きゅうかなづかいで が 旧仮名遣で だった。4063、ユーザ指定)
        "きゅうかなづかい": ["旧仮名遣": 3000],
        "かなづかい": ["仮名遣": 3000],
        // こくせい は 国政 を文脈によらず先に(日本国憲法前文の そもそも国政は。4062、ユーザ指定)。国勢調査 は 国勢+調査 の組で戻す
        "こくせい": ["国勢": 3000, "国制": 1000],
        // たとう は 立とう を文脈によらず先に(日本国憲法前文の 対等関係に立とうとする。4062、ユーザ指定)。多党制 は別の語なので変わらない
        "たとう": ["多糖": 6000],
        // とうこう+し の活用(しました/しまし)は 投稿 を先に(3772 の する の形の判定。活用派生は同点で 登校 が先だった。4052)
        "とうこうし": ["登校": 50, "投降": 100, "登行": 150, "登降": 200],
        // あつい の活用(あつすぎる/あつく/あつかった)は 熱 を 厚 より先に(LM は 厚い 6243 < 熱い 6467)。篤/敦 は 〜すぎる 等で
        // 使わない(敦い は辞書の古い形容詞)。篤 は連文節の変種の枠(4000)を超える 5000 で別候補にも出さない(4052)。あつすぎることもないだろう が 厚すぎる…/篤すぎる…/敦すぎる… だった(4051、ユーザ指定)
        "あつい": ["厚": 300, "暑": 600, "篤": 5000, "敦": 5000], "あつく": ["厚": 300, "暑": 600, "篤": 5000, "敦": 5000],
        "あつす": ["厚": 300, "暑": 600, "篤": 5000, "敦": 5000], "あつか": ["厚": 300, "暑": 600, "篤": 5000, "敦": 5000],
        // 青土(あおに=顔料の土。稀)。あおになってる が 青土+なってる(8290)で 青+に+なってる(9120)に勝っていた(4010、ユーザ報告)。
        // あおになる/あおになった は 青に〜 で正しく、縮約の なってる だけ崩れていた。同じ語の 青丹(8700)は元から届かないので触らない
        "あおに": ["青土": 2500],
        // 卑め(ひくめ。卑める の連用形で、まず使わない)。活用派生の定額(7200)が 辞書の 低め(7620)より安く、ひくめにして が
        // 卑めにして、ひくめにし が 卑め西 だった(4013、ユーザ報告)。単文節の ひくめ は 低め が先頭
        "ひくめ": ["卑め": 1500],
        // 単糖(化学の語)。単糖→に の連接が強く(化学の文章の 単糖に分解)、わたしのたんとうにかえる が 私の単糖に変える だった。
        // わたしのたんとう 単独は 私の担当(4021、ユーザ報告)
        "たんとう": ["単糖": 2500],
        // しらべ の別表記(別の字を当てた書き方。異体字ではない)査べ/検べ/診べ(しらべる の活用派生。定額 7200 が辞書の 調べ方(8037)より安く、
        // しらべかたを が 査べ方を だった。読みの頭が しらべ の派生の全部に効く(4021、ユーザ報告)
        "しらべ": ["査べ": 3000, "検べ": 3000, "診べ": 3000, "検らべ": 3000],
        // おおき の別表記 巨き(巨きい=大きい の当て字)。おおきめな が 巨きめな だった(おおきめ/おおきめの は 大きめ。4022、ユーザ報告)
        "おおき": ["巨き": 3000],
        // 上段(百科事典の文章で多い)。冗談 6736 に 73 差で勝ち、じょうだんかと が 上段かと だった。じょうだん/じょうだんか は
        // 単文節の 冗談 が出て、かと で連文節の 上段 に入れ替わっていた(4040、ユーザ報告)。上段の/上段に など連接の強い所は残る
        "じょうだん": ["上段": 500],
        // 使用料 6762 / 使用量 6871。日常は 使用量 を先に(4040、ユーザ指定)。単文節は seed。差 109 をわずかに越える 150 に留め、
        // しようりょうをはらう は 使用料を払う のまま(使用料→を が 使用量→を より安い。500 だと 使用量を払う になった)
        "しようりょう": ["使用料": 150],
        // 捩る(もじる。かなで書くのがふつう)の活用派生。文字→って が未観測で高く(約 6000)、がいどもじってのは が
        // ガイド捩ってのは、もじってむずかしい が 捩って難しい(差 449)だった(4040、ユーザ報告)。読みの頭 もじ の派生の全部に効く。
        // なまえをもじって は を+動詞 の連接で 名前を捩って のまま(名前をもじる の意味なので正しい)
        "もじ": ["捩": 5000],
        // へら の別表記 空ら/耗ら(空らす/耗らす=減らす の別の字。活用で作る定額 7200 が辞書の 減らせる(7772)より安く、
        // へらせるね/よ/か が 空らせるね だった。へらせる 単独は 減らせる。4024、ユーザ報告)
        "へら": ["空ら": 3000, "耗ら": 3000],
        // 頭(とう)は助数詞(3頭)だけ。数字の後ろは助数詞の別の経路で組む(糖を が 頭を。3812、ユーザ指摘)
        "とう": ["頭": 5000],
        // 勝(かち): 主読み しょう(3勝/勝率)の LM 統計(勝 4795、勝→だ 3344)を借りて 勝ちだな/価値だな に勝っていた。
        // 単独の 勝(かち) は稀(ユーザ指定 3331: 勝ちだな/価値だな の後ろ)。bigram の借用も下で止める
        // カチ(擬音)は LM 2797 と極端に安く、勝 の借用を止めると かちだな の先頭を取った(擬音は かちかち/カチッ が主で、
        // 単独の カチ+だな は稀)。かちかち は別の読みなので影響しない
        "かち": ["勝": 1500, "カチ": 3000],
        // 憂+すぎる(形容詞 憂い(うい) の語幹)はまず使わない。むりょうのはむのうすぎる で 無料のハムの憂すぎる が
        // 無料のは無能すぎる に 215 差で勝っていた(ユーザ報告 3710)
        "うすぎる": ["憂すぎる": 2000],
        // learningBOX 検査 3693 の [直す]。単文節の候補には残し、連文節でだけ後ろへ:
        // 赤ワイン煮(vin の料理名。赤ワインに多く→赤ワイン煮多く)、アルビール(清涼感のあるビール→のアルビール)、
        // 根波(ryukyu の地名。根は塩分→根波塩分)、属司/賊子・発止/発師(連用中止の 属し/発し。属し/発し は seed で供給)、
        // 言え/結え(ゆえ の 言う/結う 由来。時代ゆえ→時代言え)、諸見(地名。果皮やもろみ)、
        // 値(ち 単独。発祥のちで→発祥の値で)、
        // 隣る の活用(となっています→盆地気候隣っています、赤のみとなります→赤のみ隣ります。隣る は古語。
        // 名詞 隣/隣り は 隣りま 等の活用の形だけ下げるので触れない)
        "あかわいんに": ["赤ワイン煮": 4000],
        "あるびーる": ["アルビール": 3000],
        "ねは": ["根波": 3000],
        "ぞくし": ["属司": 3000, "賊子": 3000],
        "はっし": ["発止": 3000, "発師": 3000],
        "ゆえ": ["言え": 4000, "結え": 4000],
        "もろみ": ["諸見": 3000],
        // 3693 の 2 回目の回答: お避け(有名なお酒です)、陶文(天然の糖分)、欠課し(結果枝)、楼主(老酒)、干よう(費用)、
        // 伐期(曝気)、交じり合う(混じり合う)
        "おさけ": ["お避け": 5000],
        "とうぶん": ["陶文": 4000],
        "けっかし": ["欠課し": 4000],
        "ろうしゅ": ["楼主": 3000],
        "ひよう": ["干よう": 5000, "簸よう": 5000],
        "ばっき": ["伐期": 2500],
        "まじりあ": ["交じり": 2000],
        "ち": ["値": 3000],
        "となる": ["隣る": 6000],
        "となっ": ["隣っ": 6000],
        "となら": ["隣ら": 6000],
        "となり": ["隣りま": 6000],
        "となれ": ["隣れ": 6000],
        // 保つ(もつ)の使役 保たせる(熟成感をもたせる→熟成感を保たせる)。保つ を もつ と読むのは稀
        "もた": ["保た": 3000],
        "もたせる": ["保たせる": 4000],
        // 浸けたり は 付けたり より 3700 安く、付加価値をつけたり が 浸けたり だった
        "つけたり": ["浸けたり": 4000, "附": 3000],
        // learningBOX 検査 3693 の [直す](表記の揺れ)のうち、教材でかなが多い語。単文節は seed で同じ並びに。
        // 教材でも漢字の行があるもの(和らげ 1:やわらげ 4)はかなが多い側に寄せた。活用形は接頭一致で効く。
        // つぶす(潰す 1:つぶす 2)は 潰す を下げても かな が後ろの 工程 との連接で負けて変わらなかったので入れない
        "なめらか": ["滑らか": 2500, "滑か": 2500],
        "もろ": ["脆": 3000],
        "もろい": ["脆い": 3000],
        "やわらげ": ["和らげ": 2500],
        "やわらぎ": ["和らぎ": 2500],
        "やわらぐ": ["和らぐ": 2500],
        "かかと": ["踵": 3000],
        "しっぽ": ["尻尾": 3000],
        "みずはけ": ["水捌け": 3000],
        "みずぶくれ": ["水膨れ": 3000, "水脹れ": 3000],
        "おおぶり": ["大振り": 2500],
        "ひきにく": ["挽き肉": 2500, "挽肉": 2500],
        "あまよけ": ["雨除け": 2500, "雨避け": 2500],
        "いろあせ": ["色褪せ": 3000],
        "いろあせる": ["色褪せる": 3000],
        "ねづ": ["根付": 2500],
        "ねづく": ["根付く": 2500],
        "むすびつ": ["結び付": 2500],
        "むすびつく": ["結び付く": 2500],
        "なじ": ["馴染": 3000],
        "なじむ": ["馴染む": 3000],
        "なじみ": ["馴染み": 3000],
        "まぶ": ["塗": 3000],
        "まぶす": ["塗す": 3000],
        "もともと": ["元々": 2500, "元元": 2500],
        "ほどよく": ["程良く": 2500],
        "かまわ": ["構わ": 2000],
        // きゃしゃ/つま先/みずから/もち米/うるち米 は、漢字を下げても別の漢字やカタカナ(ツマ先/モチ米/餅米)や分割(政府+水+から)に
        // 移るだけだったので入れない(連文節で かな・交ぜ書きのノードが安くならない。単文節の seed だけ)
        // 果物の りんご(教材の リンゴ はほぼ リンゴ酸 で別の読み)
        "りんご": ["林檎": 3000, "リンゴ": 3000],
        // 扈従/誇称 は派生定額で 故障する と同点になり文字コード順で 扈従する が先頭に出る(2892)
        "こしょう": ["呼称": 1200, "扈従": 1200, "誇称": 1200],
        "たいき": ["大気": 1200],
        // ほど: 歩度/保土 は日常入力ではまず無い(ほど回復した→歩度回復した が 快復の前に出ていた。3600、ユーザ指定)
        // 名詞の後の 程 も副助詞で、かなが今の書き方(西の産地ほど雨が→産地程雨が。learningBOX 検査 3693)。述語の後は X.8 の形式名詞
        "ほど": ["歩度": 3000, "保土": 3000, "程": 1500],
        // すくなめ: 寡い/尠ない/鮮ない/僅い(LM 未収録)からの派生が 少なめ(LM 7166)より 1012 安く、
        // ぱすたよりはすくなめ→パスタよりは寡め だった。日常ではまず使わない(3570、ユーザ指定)
        "すくなめ": ["寡め": 3000, "寡目": 3000, "尠なめ": 3000, "鮮なめ": 3000, "僅め": 3000],
        // あがりかた: 東方(あがりかた)は稀な読み。あがりかたは→東方は だった(3570、ユーザ指定)
        "あがりかた": ["東方": 3000],
        // かんじん: 感じん(感じる の撥音化)が 肝腎(差 357)に勝ち、かんじんな→感じんな だった(3572、ユーザ指定)
        "かんじん": ["感じん": 6000],
        // こめ: コメ→だから の bigram で コメだから が 米だから より先だった(3572、ユーザ指定 米→コメ→こめ)
        "こめ": ["コメ": 3000],
        // いっかい: 1回 を 一回 より先に(3572、ユーザ指定。もういっかい→もう1回)
        "いっかい": ["一回": 5000],
        // おおめ: 大目+名(だけ) の合成が 多めなだけ より先だった(3572、ユーザ指定)
        "おおめ": ["大目": 2500, "大眼": 3000, "多目": 2500],
        // こつがい: 乞丐/小番 は稀な語。こつがいるのは→乞丐るのは だった(3572、ユーザ指定 コツがいるのは)
        "こつがい": ["乞丐": 6000, "小番": 6000],
        // ば: 歯/刃/羽/葉 の ば は連濁(入れ歯)の読みで、単独の語としては読まない。ばかみたい→場かみたい の対抗に並んでいた(3573、ユーザ指摘)
        "ば": ["歯": 6000, "刃": 6000, "羽": 6000, "葉": 6000],
        // わかどり: 若採り(misc curated、床 1500)が 若鶏(約 8000)より先だった。若鶏→若鳥→若採り の順(3573、ユーザ指定)
        // 活用形(若採りした/若採りする)は減点しない(multiClauseHomophoneDemotionUnderivedOnlyReadings)
        "わかどり": ["若採り": 7000, "若鳥": 600],
        // いた: 存在の いる の過去はかなが正書(ここにいたよ。3576、ユーザ指定)。居た/射た/鋳た を かな いた より後ろへ。
        // 居たい/居たら には掛けない(multiClauseHomophoneDemotionExactOnlyReadings)
        "いた": ["居た": 2500, "射た": 4000, "鋳た": 4000],
        // しじ: 連文節は 支持/師事 が 指示 より前に出ていた(しじする→支持する、しじしたとおり→師事した通り)。
        // 指示 → 支持 → 師事 の順(単文節の並びに揃える。ユーザ指定 3645)
        "しじ": ["支持": 1200, "師事": 3000],
        // Back to the Future(英題)はカタカナの バックトゥーザフューチャー の後ろ(3644)
        "ばっくとぅーざふゅーちゃー": ["Back to the Future": 2500],
        // のより: 野依/野寄/野頼(稀な姓)が の+より(かな断片)より安く、のよりも→野依も が先頭だった(3643)。断片は かな を先に
        "のより": ["野依": 3000, "野寄": 3000, "野頼": 3000],
        // そん: 村/樽(そん 読みの 1 字名詞)+してる が 損してる の前に出ていた(そんしてる→村してる。ユーザ報告 3639)
        "そん": ["村": 3000, "樽": 3500],
        // らいい: 来意/頼衣 は日常入力ではまず無い稀語(収穫の床 8700)。〜ならいい+のだけど が 頑固な+来意+のだけど に 140 負けていた
        // (がんこならいいのだけど。ユーザ報告 3628。のだけど の 1 語クランプ 4000 が 来意 の後でも いい の後でも同額で、
        // 来意 の床 8700 が いい(3611)+なら(5847)の合計より僅差で安かった)
        "らいい": ["来意": 3000, "頼衣": 3000],
        // ヌメロ記号(№/Nº/N°。misc の curated、3623)は連文節では弱め: ナンバー/ノンブル を勝たせる(ユーザ指定)
        // 並びは № → Nº → N°。№ は LM に無く未知語の床で元から高いので、降格は Nº/N° より小さくして順を揃える
        "なんばー": ["\u{2116}": 3500, "N\u{00BA}": 6000, "N\u{00B0}": 6300],
        "のんぶる": ["\u{2116}": 6500, "N\u{00BA}": 9000, "N\u{00B0}": 9300],
        "ぬめろ": ["N\u{00BA}": 2500, "N\u{00B0}": 2800],
        // たいぽ: ラテン文字 typo(LM 実在で安い)がカタカナ タイポ の前に出ていた。タイポ を先、typo は 2 番め(ユーザ指定 3622)
        "たいぽ": ["typo": 3500],
        // へんな: 平安名(沖縄の姓)/指甲花 は日常入力ではまず無い(そんなへんな→そんな平安名 が変なの前に出ていた。3619)
        "へんな": ["平安名": 3000, "指甲花": 3000],
        // いりぐち: 入口 を先に(ユーザ指定 3617)。入口に/入口を は最良経路が 入口 だが、から/まで 等は 入り口 の連接が先だった
        "いりぐち": ["入り口": 1500],
        // なおった/なおって/なおる: 単文節は 直 が先(直った/治った)だが、連文節は LM で 治 が先頭になり、ついでになおった→ついでに治った
        // と逆転していた(ユーザ指定 3617。他の語との接続でも 直 を先に)。癒 は稀
        "なおった": ["治った": 1500, "癒った": 3000], "なおって": ["治って": 1500, "癒って": 3000], "なおる": ["治る": 2500, "癒る": 3000],   // 治る 1500→2500: それだけでなおる→それだけで治る が LM(で→治る)で 直る に勝っていた(ユーザ指定 3676)
        "たいてい": ["大抵": 300, "大帝": 4000],
        // にんにく: 単文節は seed でかなが先頭だが、連文節(にんにくは)は ニンニク が先頭だった(ユーザ指定 3687)
        // にんにくや は ニンニク→や(1498)が LM にあり 2500 では足りなかった(3570、ユーザ指定 にんにく→ニンニク→大蒜→葫→忍辱。
        // にんにく→や の加点と併用)
        "にんにく": ["ニンニク": 4500, "大蒜": 2500, "葫": 2800, "忍辱": 3000],
        // みんな: seed はかなが先頭だが、連文節は 皆→に の bigram(374 差)で 皆に知れ渡り が先頭だった(ユーザ指定 3696)
        "みんな": ["皆": 800, "皆んな": 2500, "水納": 2500],   // かな(seed 先頭)を連文節でも先に: たいていそれだけでなおる(ユーザ指定 3676)
        // 3711(ユーザ指定): 繊月会った/符丁は/画聖会 が 先月/不調/が+正解 に勝っていた。レア語を連文節で下げる
        "せんげつ": ["繊月": 6000, "仙月": 6000],
        "しょうが": ["唱歌": 3000],   // 唱歌 は しょうか が主で、しょうが の 2 番目に出る頻度は無い(3712)
        "ふちょう": ["符丁": 2500, "符牒": 2500],
        "がせい": ["画聖": 3000, "鵞静": 3000],
        "もう": ["網": 3000, "蒙": 3000],   // 網(もう)は 網羅 の読みで、単独の もう は副詞のかな(もうなくなってる→網なくなっている だった。3716)
        // 新社(しんしゃ): Wikipedia の社名(河出書房新社 等)で LM 5815 と 新車 7030 より安く、後ろに bigram の無い語が
        // 来ると差がそのまま出て しんしゃかった→新社買った・しんしゃを→新社を が先頭だった(ユーザ報告 3360)。
        // 新社屋/新社長/新社会人 は読みが別なので影響しない
        "しんしゃ": ["新社": 1500],
        // 風屋(かぜや、辞書 8000): 入力の末尾では 風+や(文末の減点)より安く、いわゆるかぜや→いわゆる風屋 になっていた(ユーザ報告 3386)
        "かぜや": ["風屋": 3000],
        // ラテン文字の on(LM 5018)が オン(5893)より安く、おんにして→onにして だった(ユーザ報告 3399)
        "おん": ["on": 1500, "ON": 800],
        // 出やすい の活用派生(3394、ユーザ報告: こんゔぃにでやすかったよ→コンヴィニ出やすかったよ)。派生 1 ノードが
        // で+安かった の 2 ノードより 397 安かった(こんびに… は コンビ+に+出やすかった まで崩れていた)。活用形全体に効く
        "でやす": ["出や": 1500, "出易": 1500],
        // 漢字(かんじ): Wikipedia の記事(漢字の解説)で LM 4805 と 感じ 5118 より安く、こんな(3337)以外の前置き(という/いい/
        // この/っていう)や かんじがする でも 漢字 が先頭だった(ユーザ報告 3361)。単文節(感じ 先頭、3337)と揃える。
        // 600 では いいかんじに/かんじをだして/かんじのする が 漢字 のままだったので 1200 に(小説の検査。4127)
        // 漢字 が自然な 書く/読む/読み/覚える は multiClauseAcrossNoCollocationBonuses で守る
        "かんじ": ["漢字": 1200],
        // 描く(かく): Sudachi に かく 読みが無く misc の curated(床 1500)で供給しているため、辞書形の かく が LM の 書く
        // (遷移 3660 前後)に常勝し、手紙を描く/日記を描く/メールを描く になっていた(3362)。床の差 2160 を越える幅で下げ、
        // 描く が自然な 絵/図/漫画/イラスト/線/円/夢 等は multiClauseAcrossNoCollocationBonuses で戻す。
        // 2500 では、手前の語との組が LM に無い 書く(こと/に/で の後ろで 5,700 前後)に 描く(床 1500+2500)が勝ち、へんなことかくな が
        // 変なこと描くな、ここにかく が ここに描く、あとでかく が あとで描く だった。4500 に(4218)
        "かく": ["描く": 4500],
        "たいひ": ["対比": 1000],
        // 英城: LM の 7995 は ひでき/えいじょう 等の別読みの統計で、はなしろ と読む人は全国で 10 人ほど。表層だけの LM で
        // はなしろさん の先頭を取っていた(ユーザ指定 3463。単文節は seed で末尾)
        "はなしろ": ["英城": 3000],
        // 南湖(LM 7272)は Wikipedia の地名・湖名で 何個(7537)より安く、なんこも/なんこか の先頭を取っていた。
        // 日常は 何個 が圧倒的(ユーザ指定 3469。単文節は seed で 何個 先頭)
        // 何戸 は 3990 で 戸 を助数詞の表に足してから 何個 より先に出た。何個 の次に置く
        "なんこ": ["南湖": 2000, "南子": 2000, "南古": 2000, "何戸": 1000],
        // 茹だる の うだる 読み(ゆだる が普通)。うだろう の 茹だろう が たくさんかうだろうに を たくさんか+茹だろうに に割った
        // (ユーザ報告 3995)。らくしょうだった の 楽所茹だった(3747)と同じ型。活用派生は読み・表記の接頭一致で効く
        // 長州(地名・藩)。つうじょうちょうしゅう が 通常長州 だった(単文節は 徴収 が先頭。ユーザ指定 4003)。長州藩 等は辞書の語
        "ちょうしゅう": ["長州": 1500],
        // 凧(いか、方言読み)。いかをさんこうに が 凧を参考に だった(凧→を の組。単文節は seed で 以下 が先頭。ユーザ報告 4000)
        "いか": ["凧": 2500],
        // 茹る(茹ろう)も同じ読みで出るので表記は 茹 の接頭で見る
        "うだ": ["茹": 3000],
        "うだる": ["茹だる": 3000, "茹る": 3000],
        // 骨(こつ): LM 5603 は ほね/こつ の両読みの統計で、コツ(7334)より安く ちょっとしたこつ の先頭を取っていた。
        // 単独の こつ=骨 は お骨 くらい(ユーザ指定 3476。単文節は seed で コツ→こつ→骨)
        "こつ": ["骨": 2500],
        // 焚きたて/炷きたて: 活用から組んだ 焚き+たて が 炊きたて と並んで 2 位に出ていた。たきたて は ご飯 の 炊く が
        // ほとんどで、焚く(火を焚く)の たて は滅多に無い(ユーザ指定 3478)
        "たきたて": ["焚きたて": 3000, "炷きたて": 3000],
        // 誤判(ごはん、判断の誤り)は稀で、炊きたて誤判 のような変種に出ていた(3478)
        "ごはん": ["誤判": 3000],
        // 籍: 文頭の点数で 席 より 158 安く、せきだけ が 籍だけ になっていた(席だけ予約 が普通。ユーザ指定 3484)。
        // 単文節の seed(3389)は 席→咳→堰→積→責→関→籍 で、籍 は後ろ
        // 積: 積→の(積の法則 等の数学の文)が安く、そのせきの が その積の だった(ユーザ指定 3486)。単独の 積 は日常ではまれ
        "せき": ["籍": 1500, "積": 1500],
        "じんめい": ["人命": 600],
        // 留まる(とまる): 主読み とどまる の LM 統計(6207、に→留まる 4399)を借りて 泊まる/止まる より安く立っていた(3285)。
        // 読み とまる の 留まる は稀。活用派生(留まった/留まって)は とま の接頭で拾う
        "とまる": ["留まる": 1500],
        "とま": ["留ま": 1500],
        // 依倚(いい、寄りかかる)のサ変 依倚し と 飯石(地名・姓)が、形容詞 いい+接続助詞 し より安く、
        // できてもいいし が できても依倚し/できても飯石 だった(ユーザ報告 3695)。どちらも日常ではまれ
        // 唯々(唯々諾々 の いい)も同じ(すっきりしていいのですが が すっきりして唯々のですが だった。4212、ユーザ報告)
        "いい": ["依倚": 3000, "唯々": 4000, "唯唯": 4000, "易々": 4000],
        "いいし": ["飯石": 3000],
        // 憂く(憂い の連用形。うく)は日常ではまれ(とちゅうにうく が 途中に憂く だった。4213)
        "うく": ["憂く": 3000],
        // 同じ(まれな動詞 同じる の連用形。どうじ)は 同時 の邪魔(どうじにきた が 同じに来た だった。4213、ユーザ指摘)。抑制語彙にも入れてある
        "どうじ": ["同じ": 6000],
        // 三代 を みよ と読むのはまれ(辞書の値段が 2000 と安く、みよこのいえがあった が 三代+この+家 だった。美代子 を勝たせる。4213、ユーザ指摘)
        "みよ": ["三代": 6000],
        // 出入れ(でいれ。出し入れ のまれな形)+て が、で+入れて を取っていた(すでにてでいれて が すでにて出入れて。4214、ユーザ報告の続き)
        "でいれて": ["出入れて": 5000], "でいれ": ["出入れ": 4000],
        // ほら(間投詞)が 洞(ほらよ が 洞よ。4214)。です+って を取る 擦って(すって)は下げない(下げると 吸って に替わるだけで、
        // まっちをすって も マッチを吸って になった)。ですって は書き換えの表で
        "ほら": ["洞": 4000],
        // 小説の検査の残り(4215)。原文はかな・変換は漢字 の一覧に隠れていた、語として誤りの形:
        // 用だった(見えたようだった が 見えた用だった。活用形の 1 ノードが かな の よう+だった より安い。何の用だ は書き換えの表で戻す)
        "ようだ": ["用だ": 4000],
        // 連用形で止まる あげ は 上げ(顔を挙げ/スピードを挙げ/悲鳴を挙げ だった。上げて は元から 上げ)。挙げ(手・例・候補)は連語の表で
        "あげ": ["挙げ": 2500],
        // 連用形で止まる おえ は 終え(仕事を追え/ターンを追え だった)。命令の 追え(犯人を追え)は書き換えの表で戻す
        "おえ": ["追え": 3000, "負え": 3000],
        // 主屋 はまれ(おもやとははんたいに が 主屋とは反対に。語だけなら 母屋 が先頭)。祭/張 は送り仮名の無い形(祭のため/腰の張 だった)
        "おもや": ["主屋": 3000], "まつり": ["祭": 2500], "はり": ["張": 3000],
        // 床(とこ)/無く は この表で下げない: 下げると別の漢字に替わった(裸になったと子/すてきな常世、危なげ泣く/頓着鳴く)。
        // とこ は連体の形の後ろの かな を持ち上げ(multiClauseFunctionWordRivalCost)、無く は書き換えの表で かな に
        // 送り仮名の無い形・古い字の形・まれな字(傍のギター/振向き/手拭/片附け/膨脛/飛切り/上目使い/追付けない だった)
        "かたわら": ["傍": 3000], "ふりむき": ["振向き": 3000], "てぬぐい": ["手拭": 2500], "かたづけ": ["片附け": 4000],
        "ふくらはぎ": ["膨脛": 4000, "脹ら脛": 3000, "ふくら脛": 3000, "脹脛": 3000], "とびきり": ["飛切り": 3000], "うわめづかい": ["上目使い": 3000, "上目使": 3000],
        "おいつけ": ["追付け": 3000],
        // お の付く語の 御(御前でも/御上手なのね/御陀仏だと/御辞儀しろ だった)
        "おまえ": ["御前": 3500], "おじょうず": ["御上手": 3000], "おだぶつ": ["御陀仏": 3000], "おじぎ": ["御辞儀": 3000],
        // 居る は かな(どこに居るんだ/誰か人が居る/うじゃうじゃ居る/東京に居るんだい だった。文頭は 3994 の規則で かな)
        "いる": ["居る": 3000],
        // learningBOX 検査 3684 の [直す] で残っていた行(3696)。まれな語・人名が連文節で先頭になっていた:
        // 歌碑(果汁とともに果皮。seed は 果皮 先頭)、記譜(わずかな貴腐)、秀明(州名ではありません。seed は 州名 先頭)、
        // 薄伽(Baga は黒ぶどう品種です。seed は Baga 先頭)、絡まん/搦まん(デザレーとCalamin)
        "かひ": ["歌碑": 2000],
        // 寄付/寄附 も下げる(3739、ユーザ判定: 貴腐 をかなり優先)。レゼルヴェ共に貴腐があっては が 寄付が だった。
        // 活用した形(寄付し/寄付してた…)も読みと表層の先頭で一致して下がるので、帰府 も入れ、同点のときは 3772 のユーザ判定
        // 寄附/寄付/記譜/帰府 の順になる差を付ける(帰府 だけ外れていて きふしてた/きふしてたぞ の先頭が 帰府 だった。4044、ユーザ報告)。
        // 名詞どうしの差(1000 以上)は変えない
        "きふ": ["寄附": 2000, "寄付": 2010, "記譜": 2020, "帰府": 2030],
        "しゅうめい": ["秀明": 2000],
        "ばが": ["薄伽": 3000],
        "からまん": ["絡まん": 1500, "搦まん": 1500],
        // learningBOX 検査 3697 の確認表の [直す](3715): 使用される 足る(樽。足る は文語。足るを知る は 足る+を の組で守る)、
        // ルメイ(湧き出る名水)、日見(氷見)、代議(台木)
        "たる": ["足る": 2000],
        "るめい": ["ルメイ": 3000],
        "ひみ": ["日見": 3000],
        "だいぎ": ["代議": 2000],
        // 利する(1 語 7649)が 〜かった+利する で 〜かったりする(派生 7200)に勝ち、じゃなかったりする が じゃなかった利する だった
        // (ユーザ報告 3715)。敵を利する のように、ほかに競う語の無い所は崩れない
        "りする": ["利する": 2000],
        // 撚れる(茶葉が よく撚れている。補助語彙に足した 3716)は 縒れる の後ろ。連文節では辞書形の 縒れる が立たず 撚れる が かな より安く、
        // しわがよれる が しわが撚れる になったので辞書形だけ下げる。活用形(撚れている)は 縒れている の後ろに並ぶので下げない
        "よれる": ["撚れる": 2500],
        // 二十日 は日付を出すために misc に登録した語(3612)で、連文節では登録語の固定 1500 になり、はつかうなと が 二十日ウナと
        // (は+使う+な より 5000 以上安い)だった(ユーザ報告 3720)。普通の語の点数(7500)に戻す。はつかに の 二十日に は
        // ハツカ(7989)/廿日(8495)より安いまま
        "はつか": ["二十日": 6000],
        // 辞書の穴埋めで misc に足した一般語(耕地/胃腸)と片仮名語(ブレ/ランソン)は、連文節では登録語の固定 1500 になり、
        // 同じ読みの LM の語(高地 5936)や補助語彙の 1 語を割った経路に常勝していた(高地でぶどう栽培→耕地で、
        // Gobeletは→後+ブレは、Ambréは→案+ブレは、Jurançonは→樹+ランソンは。一括検査 3801 の確認表、3804)。普通の語の水準に戻す
        "こうち": ["耕地": 5000],
        "いちょう": ["胃腸": 5000],
        "ぶれ": ["ブレ": 4500],
        "らんそん": ["ランソン": 4500],
        // 受け身の しこうされ… は 施行(法が施行された)。活用派生は定額で 思考された と同点になり、思考 が先頭だった
        // (施行されたのは2018年からです が 思考されたのは。思考された/嗜好された はまず言わない。3809、ユーザ指摘)
        "しこうされ": ["思考され": 500, "嗜好され": 500, "伺候され": 500, "施工され": 300],
        // 熟成 を 塾生 より先に(6年熟成は が 6年塾生は。塾生→は の実績が安く逆転していた。一般語でも 熟成 が先。3809、ユーザ指定)
        "じゅくせい": ["塾生": 1500],
        // 補助語彙の 3芽(さんが)が 酸+が より安く、果実香や酸がしっかりとしており が 3芽しっかりと だった(3809、ユーザ指定: さんが は 酸が を先に)
        "さんが": ["3芽": 5000],
        // くいに… は 食いに(食いに行く)。活用派生は定額で 悔いに と同点になり 悔いに行く が先頭だった(3810、ユーザ指定)
        "くいに": ["悔いに": 500],
        // あげだ: 姓の 安慶田 が から+安慶田 で 唐揚げ+だ に勝っていた(からあげだ が から安慶田。3810、ユーザ報告)
        "あげだ": ["安慶田": 4000, "案慶田": 4000],
        // 清酒の銘柄 福無量(sake の 1 語)が 含む+量 に勝ち、口に含む量は が 口に福無量は だった(3810、ユーザ報告)
        "ふくむりょう": ["福無量": 5000],
        // 経ん/歴ん(経る の文語の打ち消し)は へん と打って求められることがまず無い。に→経ん が に→変 より 952 安く、
        // そんなにへんかな が そんなに経んかな だった(3725、ユーザ報告)。でないとへんよね が 出ないと経んよね だったので 12000 に(4085、ユーザ指定)
        "へん": ["経ん": 12000, "歴ん": 12000],
        // 確認表 3697 の [直す](3736、ユーザ判定): 励起(物理の語、6109)が 冷気(7079)より安く 高原の励起 だった。
        // 唐服(からふく)は 西側から吹く を 西側唐服 にしていた
        "れいき": ["励起": 1500],
        "からふく": ["唐服": 4000],
        // 確認表 3697 の [直す](3738、ユーザ判定): 無(ぶ)を 1 字で立てる読みは まず無い(無事/無礼 の中だけ)。研究におけるハブ/
        // キャベツにハム が は+無 だった。牌(ぱい、6117)は パイ(6485)より安く チーズの牌/仔牛の牌堤焼 だった
        "ぶ": ["無": 3000],
        // 孔子/光子 より 仔牛 の方が一般にも文脈でも頻度が高い(3739、ユーザ判定)。仔牛 の seed 順の加点(2200)と合わせて
        "こうし": ["孔子": 1500, "光子": 1500, "抗し": 3000, "薨し": 4000, "効し": 4000],  // 抗し/薨し は こうしなさい が 抗しなさい だった(4137)
        // 明(めい)+さん はまず使わない(3739、ユーザ判定)。の+名産 の加点と合わせて 明さん を名産の後ろへ
        "めい": ["明": 1500],
        // 陣 は Gin/ジン と同じ水準に(3739、ユーザ判定: 陣 はそう頻度が高くないので文脈に関係なく同じ水準)。陣→は/が/を の
        // bigram で 約 1350 安く、Ginはビフィーター/製法はGinに似て が 陣 だった。陣を張る/敷く は連語表(manual.json)で守る。
        // 仁(単独の語としてはまれ)も同じだけ下げる(陣 だけ下げると 大阪の仁/夏の仁 になった)
        "じん": ["陣": 1500, "仁": 1500],
        // 神将(7166)/信証(7216)は 心証(7995)より LM で安いが、日常の会話にはまず出ない(3739、ユーザ判定)。しんしょうがわるい が
        // 神将が悪い、神将 を下げると 信証が悪い だった
        "しんしょう": ["神将": 2000, "信証": 2000],
        // アル(読み ある): でしょ は カタカナ語の直後に安く付く(アル→でしょ 1200)ので、動詞 ある+でしょ(4000)を 161 差で
        // 上回り あるでしょ が アルでしょ だった(ユーザ報告 3739)。アル・パチーノ 等の人名は 1 語で別に立つ
        "ある": ["アル": 1500],
        // 二面(ふたも): ふたも が 二面 だった(ユーザ指定 3740: ふたも→蓋も→フタも→布田も→二も→二面)
        "ふたも": ["二面": 3000],
        "ぱい": ["牌": 1500]
    ]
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
    static let multiClauseSingleTopLeadKeptTails: [String: Set<String>] = ["とうき": ["には"]]
    // 述語+接続助詞 から+の(来たからの)は非文。同じ区間の名詞(北)で覆った経路を最良にする差の上限(3696)
    static let multiClausePredicateKaraNoNounAlternativeMaxDelta = 3000
    // ほう/方+が+です の減点(3696)
    static let multiClauseHouGaDesuPenalty = 2000
    // 数以外+杯(ばい/ぱい)の減点(3695)
    static let multiClauseSequentialVoicingHaiAfterNonNumeralPenalty = 3000
    // 連濁した読みでだけ立つ語(表記 → 連濁の読み)。前が文頭か かな(助詞等)のときは複合語の後ろ側でないので減点する。
    // 喧嘩(げんか)は 夫婦喧嘩/親子喧嘩 の連濁で、単独では けんか。当月のげんかを が 当月の喧嘩を だった(喧嘩@げんか 5737 <
    // 原価 7401。ユーザ指摘 3736)。夫婦+喧嘩 のように漢字の語の後ろは減点しない(辞書に 1 語で無い複合が崩れるので抑制はしない)
    static let multiClauseSequentialVoicingOnlyReadingsBySurface: [String: String] = ["喧嘩": "げんか"]
    static let multiClauseSequentialVoicingOnlyAfterNonNounPenalty = 3000
    // 指示語(その/この/あの/どの)の直後の 間(ま)の減点(3739)。その間 は そのあいだ/そのかん と読み、そのま とは読まない
    // (ユーザ判定: その間 は vin の ソノマ と競合しない)。その+間(ま) が ソノマ(7995)より安く、そのまのかくかうんてぃと が
    // その間の各カウンティと、なぱでもそのまでも が その間でも だった(learningBOX 確認表 3697 の [直す])
    static let multiClauseDemonstrativeMaPenalty = 3000
    static let multiClauseDemonstrativeFollowingParticles: Set<String> = ["まで", "から", "より", "が", "を", "に", "で", "へ"]
    // 二(ふた)の直後の助詞(二も/二の)の減点(3740、ユーザ指定: ふたも→蓋も→フタも→布田も→二も)。数の ふた は 二つ/二回り の
    // ように後ろに語が付き、助詞は付かない。LM の 二(3941)は数の に の統計で、ふたも が 二も だった
    static let multiClauseFutaNumeralBeforeParticlePenalty = 3000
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
    // 目的語+助詞+動詞の連語(+ObjectVerbCollocations)で、助詞と動詞の間に挟まっても連語として扱う様子の副詞。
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
        "ー", "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "ゎ"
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
            for key in KanaKanjiConverter.multiClauseBigramPairBonuses.keys.sorted() { for part in key.split(separator: "\t") { add(String(part)) } }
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
        static func pairDict(_ dict: [String: Int]) -> [UInt64: Int] {
            var out: [UInt64: Int] = [:]
            for (key, value) in dict {
                let parts = key.split(separator: "\t", maxSplits: 1).map(String.init)
                out[pairKey(id(parts[0]), id(parts[1]))] = value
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
    static let multiClauseBigramPairBonusesID = MultiClauseSymbols.pairDict(multiClauseBigramPairBonuses)
}
