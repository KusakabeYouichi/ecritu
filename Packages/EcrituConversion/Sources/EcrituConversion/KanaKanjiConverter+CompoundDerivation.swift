import Foundation

// 複合語派生: 数詞+助数詞・大数位・分数・序数(〜つ目)・名詞+漢字接辞(課/可/別 等)。
extension KanaKanjiConverter {
    static let numericUnitFallbackCandidatesByReading: [String: [String]] = [
        "せんえん": ["千円"],
        "まんえん": ["万円"],
        "おくえん": ["億円"],
        "ちょうえん": ["兆円"]
    ]

    static let counterTableOrderAuthoritativeReadings: Set<String> = ["もん"]

    // 数/何+助数詞 の並び(3274)。数+助数詞 は先頭(top+1)、何+助数詞 は 2 番目(top と同点にして top を +1)。
    // 何 は 難問/何度 のように読み全体の辞書語が先頭で自然なことがあるので 2 番目に留める
    func applyInterrogativeCounterCompoundPlacement(
        for reading: String,
        compounds: [String],
        to scores: inout [String: Int]
    ) {
        let rule: (readingPrefix: String, surfacePrefix: Character, leads: Bool)
        if reading.hasPrefix("すう") {
            rule = ("すう", "数", true)
        } else if reading.hasPrefix("なん") {
            rule = ("なん", "何", false)
        } else {
            return
        }
        let counterReading = String(reading.dropFirst(rule.readingPrefix.count))
        guard Self.numericCompoundCounterReadings.contains(counterReading),
            let compound = compounds.first(where: { $0.first == rule.surfacePrefix }) else {
            return
        }
        let compoundSet = Set(compounds)
        guard let top = scores.filter({ !compoundSet.contains($0.key) }).max(by: { $0.value < $1.value }) else {
            scores[compound] = max(scores[compound] ?? 0, CandidateScore.systemDictionary)
            return
        }
        if rule.leads {
            scores[compound] = max(scores[compound] ?? 0, top.value + 1)
        } else {
            scores[top.key] = top.value + 1
            scores[compound] = max(scores[compound] ?? 0, top.value)
        }
    }

    static let numericCounterPrefixCandidatesByReading: [String: [String]] = [
        "いっ": ["一"],
        "きゅう": ["九"],
        "ご": ["五"],
        "さん": ["三"],
        "しち": ["七"],
        "じっ": ["十"],
        "じゅっ": ["十"],
        "に": ["二"],
        "なな": ["七"],
        "なん": ["何"],
        "はっ": ["八"],
        "よん": ["四"],
        "ろっ": ["六"],
        "すう": ["数"],
        // 学年だけ(下の許可リストで ねんせい に限る。3967)
        "いち": ["一"],
        "はち": ["八"],
        "よ": ["四"],
        "ろく": ["六"]
    ]

    static let numericCounterSuffixCandidatesByReading: [String: [String]] = [
        // もん: 3つとも助数詞なので順序まで明示する(ユーザー指定 2600)。
        //   問 = 問題数 / 門 = 大砲を数える(2門) / 文 = 昔の通貨単位(一文銭)・足袋のサイズ
        // 2を確定してから もん を打つと {もん, 門, 物, 紋, 者, 文, 問, 悶} で問が7位、
        // 第2問/何問 も出なかった。Sudachi は 問 を助数詞可能と付けていない
        // (もん の助数詞は 文 だけ)ので、機械的な洗い出しでも拾えない(2596)
        "もん": ["問", "門", "文"],
        // とう(頭)は短いが かな数詞からも作る(にとう/よんとう/ごとう→二頭/四頭/五頭 が無かった。ユーザ指定 3649)。
        // 数詞複合の帯なので 後藤/山東 等の辞書語の先頭は動かさない。等 は数字文脈の表だけに残す
        // 棟 は 4267 で足した(にとうのたてもの が 二頭の建物 だった。ユーザ報告)。4265 で足したときは じっとうごかずに が
        // 10棟後数に、はせんとう が は千棟 になって戻している
        "とう": ["頭", "棟"],
        // 列(2列/3列め)。表に無く、連文節の 目→め の並べ替え(X.13)が 列目 を助数詞と見なかった
        // (2+れつめを が 列目を だった。ユーザ報告 3655)
        "れつ": ["列"],
        // 戸(30戸。家の数)。ユーザ指定 3990
        "こ": ["個", "戸"],
        "えん": ["円"],
        "えんだま": ["円玉"],
        "えんさつ": ["円札"],
        "かい": ["回"],
        // 店舗(30店舗)。表に無く、数字の直後は 手(て)+んぽ の合成が先頭だった(3723、ユーザ報告)
        "てんぽ": ["店舗"],
        "ごう": ["号"],
        "ごうしゃ": ["号車"],
        // 道路・鉄道の 号線(141号線/1号線)。表に無く、141+ごうせんだ が 号千田 だった(小説の検査 4120、ユーザ指摘)
        "ごうせん": ["号線"],
        "せだい": ["世代"],
        // 段階(2段階認証)。表に無く、にだんかい が に+段階/団塊 だった(ユーザ報告 3755)
        "だんかい": ["段階"],
        // 種類(25種類/何種類/数種類)。数字の直後に しゅるい で 酒類 が先頭にならないよう助数詞として扱う(ユーザ指定 4057)
        "しゅるい": ["種類"],
        "じ": ["次"],
        "かげつ": ["か月", "カ月", "ヶ月", "ヵ月", "箇月"],
        "かこく": ["か国", "カ国", "ヶ国", "ヵ国", "箇国", "ケ国"],
        "かしょ": ["か所", "箇所", "カ所", "ヶ所", "ヵ所"],
        // 件 を先に(ユーザ指定 3224: 数百件 > 数百軒。間(けん)は旧単位で頻度が低く、そもそも助数詞表に無い)
        "けん": ["件", "軒"],
        "しゅうかん": ["週間"],
        "じかん": ["時間"],
        // じつ→日 は本表から数字文脈限定表へ移動(2647): 助数詞単独の 日 は にち 読みが正で、
        // 本表に居ると かな数詞合成が せん+じつ→1000日 を作る。数日(すうじつ)は
        // 数字文脈限定表も引くため健在
        "にち": ["日"],
        "だい": ["台"],
        "にん": ["人"],
        "ねん": ["年"],
        // 年間/日間(にねんかん が に年間、ごねんかん が ご年間、にねんかんすんだ が 2年冠すんだ、ににちかん が に日間 だった。数字文脈限定の
        // 表にしか無く、かなの数詞からは作れなかった。4249 の確認で見つけた)
        "ねんかん": ["年間"],
        "にちかん": ["日間"],
        "ほん": ["本"],
        "びょう": ["秒"],
        "ふん": ["分"],
        "ぷん": ["分"],
        "ひき": ["匹"],
        "ぼん": ["本"],
        "びき": ["匹"],
        "まい": ["枚"],
        "さつ": ["冊"],
        // 斤(食パン)。にきん/さんきん→2斤/3斤(ユーザ指定 3914)。数字の直後だけの表にいて かな数詞から組めなかった。
        // 听 は数字文脈限定表のまま。参勤/白金/資金 などの辞書語の先頭は動かさない
        "きん": ["斤"],
        "そう": ["層"],   // よんそう→4層(ユーザ報告 3694)。艘/槽 は数字文脈限定表のまま
        "ぽん": ["本"],
        "ぴき": ["匹"],
        // 倍 は ばい としか読まない(はい に入っていて 2はいと→2倍と になっていた。ユーザ報告 3398)。杯 は 3杯(さんばい)で ばい にもなる
        "はい": ["杯"],
        "ばい": ["倍", "杯"],
        "はつ": ["発"],
        "ぱつ": ["発"],
        // 泊(宿泊数)。いっぱく/さんぱく/ろっぱく/はっぱく/じゅっぱく と にはく/ごはく/よんはく…。
        // 数字直後の供給だけだった(1ぱく→泊)ため、いっぱくめ が 一白め、1+ぱくめ が パク目 になり 一泊め/泊め が出なかった(3562)
        "はく": ["泊"],
        "ぱく": ["泊"],
        // 親等(親族の距離)。しんとう は辞書に 親等 が未収録(浸透/新党/神道 のみ)で、
        // 何親等/2親等 が組めなかった
        "しんとう": ["親等"],
        // 席(座席)/隻(船舶)。6確定→せき で 席 を先頭に(6せき→6席 の複合も有効化)
        "せき": ["席", "隻"],
        // 万円(金額)。直前が数字のとき 万円 を先頭へ(5確定→まんえん→万円)。
        // 何万円/数万円 は大数位(まん=万)+えん の複合で既に対応済み
        "まんえん": ["万円"],
        // 万石(石高)。62確定→まんごく→62万石(仙台六十二万石 等。ユーザー文脈 2613)
        "まんごく": ["万石"],
        // 学年(1年生/一年生/何年生。にねんせい が出ず、1+ねんせい が 1粘性 だった。ユーザ報告 3967)。
        // 大学の学年(1回生/一回生。ユーザ指定 3967)。かなの数詞からの合成は下の許可リストで数詞ごとに有効にする
        "ねんせい": ["年生"],
        "かいせい": ["回生"],
        // 平米(にじゅうへいべい が 二重平米 だった。12-27)
        "へいべい": ["平米"],
        // 歩(いっぽ で 一歩 と 1歩、2+ほ で 2歩。ユーザ指定 3999)。かなの数詞から算用の複合を作るのはこの表なのでここに置く
        "ほ": ["歩"],
        "ぽ": ["歩"]
    ]

    static let numericCounterAllowedSuffixReadingsByPrefixReading: [String: Set<String>] = [
        // 片(1片=いっぺん/2片=にへん/3片=さんぺん/6片=ろっぺん)も 本/匹 と同じ音便系列
        // 学年の 年生/回生 も(にねんせい が に粘性、いっかいせい が 一家以西 だった。ユーザ報告 3967)
        // 歩(いっぽ/にほ/ごほ。ユーザ指定 3999: いっぽ で 一歩 だけでなく 1歩 も)。さんぽ は 散歩 とぶつかるので入れない
        // 種類(いっしゅるい/にしゅるい/さんしゅるい/ろくしゅるい/はっしゅるい・はちしゅるい/じゅっしゅるい。ユーザ指定 4057)
        "いっ": ["ぽん", "ぴき", "ぺん", "ぱく", "かいせい", "ぽ", "ぱ", "しゅるい"],
        // 把(いちわ/にわ/さんぱ・さんわ/よんぱ・よんわ/ごは・ごわ/ろっぱ/ななぱ・ななわ/しちは・しちわ/はっぱ/きゅうぱ・きゅうわ/じっぱ。
        // ユーザが貼った読みの表 3999)。わ は 羽/話 も出る。じゅう+わ は じゅう に許可リストが無い(足すと他の助数詞を全部止める)ので入れない
        "いち": ["ねんせい", "わ"],
        "きゅう": ["ほん", "ひき", "へん", "はく", "ねんせい", "かいせい", "ほ", "ぱ", "わ", "しゅるい"],
        "ご": ["ほん", "ひき", "へん", "はく", "ねんせい", "かいせい", "ほ", "は", "わ", "しゅるい"],
        "さん": ["ぼん", "びき", "ぺん", "ぱく", "ねんせい", "かいせい", "ぱ", "わ", "しゅるい"],
        "しち": ["にん", "はく", "ねんせい", "かいせい", "は", "わ"],
        "じっ": ["ぽん", "ぴき", "ぺん", "ぱく", "ぽ", "ぱ", "しゅるい"],
        "じゅっ": ["ぽん", "ぴき", "ぺん", "ぱく", "ぽ", "ぱ", "しゅるい"],
        "に": ["ほん", "ひき", "へん", "はく", "ねんせい", "かいせい", "ほ", "わ", "しゅるい"],
        "なな": ["ほん", "ひき", "へん", "はく", "ねんせい", "かいせい", "ほ", "ぱ", "わ", "しゅるい"],
        "はち": ["ねんせい", "しゅるい"],
        // よにん(四人)。無いと よにん の先頭が 余人(普通は よじん)だった(4211、ユーザ指摘)。
        // よねん(4年/四年)。よねん が 余念、予燃 だけ、よねんたった が 四年経った で 4年 が無かった(4249、ユーザ指定)
        "よ": ["ねんせい", "にん", "ねん", "ねんかん"],
        "ろく": ["ねんせい", "しゅるい"],
        // 数詞に付く助数詞は大抵「何」にも付く(ユーザ指摘 2597)。もん を足して 何問 を生成する
        // (辞書に 何N があるのは 何階/何月/何度 だけで、それ以外は生成しないと出ない)
        "なん": [
            "こ", "かい", "かげつ", "かこく", "かしょ", "けん", "ごう", "ごうしゃ", "しゅうかん", "じかん", "にち", "だい", "にん", "ねん", "ねんせい", "かいせい",
            "はい", "ばい", "はつ", "ぱつ", "びょう", "ぷん", "ぼん", "びき", "まい", "しんとう", "ぺん", "もん", "だんかい", "しゅるい",
            // 機械洗い出しぶん(数字文脈限定の表に入れた助数詞。何N はここで有効化する)。
            // だ(駄)は外す: なんだか→何駄か/すうだ→数駄 のように断定の だ を乗っ取る(ユーザ指定 3288)
            // か(課)も外す: なんかきた が 何課来た になり 何か を乗っ取る(ユーザ指定 3919)
            "あた", "いんかん", "かいき", "かいり", "かうら", "かかん", "かく", "かごう", "かさね", "かじ", "かじょう", "かそう", "かそん", "かた", "かちょう", "かにち", "かねん", "かぶ", "かよ", "かり", "かん", "かんめ", "がい", "がうら", "がさね", "がた", "がっ", "がつ", "がん", "きゃく", "きょく", "きれ", "きろぐらむ", "きん", "ぎょう", "ぎれ", "くみ", "ぐ", "ぐみ", "けた", "げた", "げっ", "げつ", "げん", "こうじ", "こうにち", "こうねん", "こく", "こま", "ごく", "さお", "さら", "ざお", "ざら", "しな", "しめ", "しゃ", "しゃく", "しゅ", "しゅう", "しゅうき", "しゅうねん", "しょう", "しょく", "しりんぐ", "じつかん", "じめ", "じゃく", "じゅう", "じょう", "じん", "すじ", "すん", "ずん", "せ", "せつ", "せん", "そうばい", "ぞく", "たい", "たく", "たて", "たば", "たび", "たま", "たん", "だて", "だま", "だん", "ちゃく", "ちょう", "ちょうぶ", "ちょうめ", "つい", "つか", "つがい", "つき", "つぼ", "づき", "てい", "てん", "とう", "とおり", "とん", "ど", "どおり", "なのびょう", "にちかん", "ねんかん", "ねんじ", "はり", "はん", "ばしん", "ばり", "ばりき", "ぱく", "ぱり", "ぱん", "ひょう", "ひろ", "びょうかん", "ぴょう", "ふくろ", "ふり", "ふんかん", "ぶ", "ぶくろ", "ぶり", "ぶん", "ぷり", "ぷんかん", "へいべい", "ぺーじ", "ほ", "ぽ", "ま", "まき", "まわり", "むね", "めい", "めん", "めーとる", "もう", "もく", "もんめ", "よう", "より", "り", "りょう", "りん", "れん", "ろり", "わけ", "わり"
        ],
        "はっ": ["ぽん", "ぴき", "ぺん", "ぱく", "かいせい", "ぽ", "ぱ", "しゅるい"],
        "よん": ["ほん", "ひき", "へん", "はく", "かいせい", "ほ", "ぱ", "わ", "しゅるい"],
        "ろっ": ["ぽん", "ぴき", "ぺん", "ぱく", "かいせい", "ぽ", "ぱ"],
        // 数 も 何 と同じく、もん(問)と機械洗い出しの助数詞を許す(3274: すうもん→数問 がそもそも作られていなかった)
        "すう": [
            "こ", "かい", "かげつ", "かこく", "かしょ", "けん", "しゅうかん", "じかん", "じつ", "だい", "にん", "ねん",
            "はい", "ばい", "はつ", "ぱつ", "はく", "びょう", "ふん", "ひき", "ほん", "まい", "もん", "ごう", "しんとう", "だんかい", "しゅるい", "てき",
            "あた", "いんかん", "か", "かいき", "かいり", "かうら", "かかん", "かく", "かごう", "かさね", "かじ", "かじょう", "かそう", "かそん", "かた", "かちょう", "かにち", "かねん", "かぶ", "かよ", "かり", "かん", "かんめ", "がい", "がうら", "がさね", "がた", "がっ", "がつ", "がん", "きゃく", "きょく", "きれ", "きろぐらむ", "きん", "ぎょう", "ぎれ", "くみ", "ぐ", "ぐみ", "けた", "げた", "げっ", "げつ", "げん", "こうじ", "こうにち", "こうねん", "こく", "こま", "ごく", "さお", "さら", "ざお", "ざら", "しな", "しめ", "しゃ", "しゃく", "しゅ", "しゅう", "しゅうき", "しゅうねん", "しょう", "しょく", "しりんぐ", "じつかん", "じめ", "じゃく", "じゅう", "じょう", "じん", "すじ", "すん", "ずん", "せ", "せつ", "せん", "そうばい", "ぞく", "たい", "たく", "たて", "たば", "たび", "たま", "たん", "だて", "だま", "だん", "ちゃく", "ちょう", "ちょうぶ", "ちょうめ", "つい", "つか", "つがい", "つき", "つぼ", "づき", "てい", "てん", "とう", "とおり", "とん", "ど", "どおり", "なのびょう", "にちかん", "ねんかん", "ねんじ", "はり", "はん", "ばしん", "ばり", "ばりき", "ぱく", "ぱり", "ぱん", "ひょう", "ひろ", "びょうかん", "ぴょう", "ふくろ", "ふり", "ふんかん", "ぶ", "ぶくろ", "ぶり", "ぶん", "ぷり", "ぷんかん", "へいべい", "ぺーじ", "ほ", "ぽ", "ま", "まき", "まわり", "むね", "めい", "めん", "めーとる", "もう", "もく", "もんめ", "よう", "より", "り", "りょう", "りん", "れん", "ろり", "わけ", "わり"
        ]
    ]

    // 大数位(桁). 接頭(数/何/数字)と助数詞の間に挟まる「千・百・万…」を表す。
    // 連濁・促音の読み(ぜん/びゃく/ぴゃく等)も含め、読み一致で正しい組のみ生成する。
    static let numericMagnitudeCandidatesByReading: [(reading: String, candidate: String)] = [
        ("せん", "千"), ("ぜん", "千"),
        ("ひゃく", "百"), ("びゃく", "百"), ("ぴゃく", "百"),
        // 促音形(百件=ひゃっけん/三百個=さんびゃっこ/六百軒=ろっぴゃっけん)。無いと すうひゃっけん が
        // 数+百間(辞書語)にしか組めず 数百件 が出なかった(ユーザ報告 3224)
        ("ひゃっ", "百"), ("びゃっ", "百"), ("ぴゃっ", "百"),
        ("まん", "万"),
        ("おく", "億"),
        ("ちょう", "兆"),
        ("じゅう", "十")
    ]

    // 「分の一」等の分数末尾。助数詞の「分(ふん/ぷん)」とは読み(ぶん)で区別される。
    static let numericFractionSuffixCandidatesByReading: [String: [String]] = [
        "ぶんのいち": ["分の一"]
    ]

    // 名詞に付く生産的な漢字接尾辞(種類別・色別・国別…)。語幹(名詞)+接尾辞漢字。
    // か: 予約課/入場可/自動化/情報科/管理下 のような複合は SudachiDict に単語として
    //     載らないことが多いため、ここで派生させる(家/歌/価 は既存語が辞書にあり非生産的)。
    // 接尾辞ごとの、語幹の読みの長さの下限(書いていない接尾辞は 2 かな)。使う所のコメント参照(3845)
    static let nounKanjiSuffixMinimumStemReadingCount: [String: Int] = ["車": 3]
    static let nounKanjiSuffixAffixCandidatesByReading: [(reading: String, candidate: String)] = [
        ("べつ", "別"),
        ("か", "課"),
        ("か", "可"),
        ("か", "化"),
        ("か", "科"),
        ("か", "下"),
        // 産地表記(愛知県産/フランス産 等)。地名に限らず名詞+産 は生産的(2409)
        ("さん", "産"),
        // 住人・出身(京都人/現代人/社会人 等)。名詞+人 は生産的(2434)
        ("じん", "人"),
        // 産地・所属の車(フランス車/日本車/英国車 等)。名詞+車 は生産的(2520)
        ("しゃ", "車"),
        // 神格(太陽神/軍神/海神/戦神 等)。名詞+神(しん)は生産的で、辞書は 守護神/軍神 程度しか持たない。
        // 神(しん)単独は辞書 rank10 で postfix 合成の上位 6 件に入らず、太陽シン/太陽芯/太陽新 しか出なかった(3119)
        ("しん", "神")
    ]

    // 名詞に付く生産的な漢字接頭辞(別会社・別人物・別商品…)。接頭辞漢字+語幹(名詞)。
    static let nounKanjiPrefixAffixCandidatesByReading: [(reading: String, candidate: String)] = [
        ("べつ", "別")
    ]

    // 桁の前に来る数字(1..9)の読み。促音形(いっ/はっ/ろっ)含む。長い順に並べる(貪欲一致)。
    static let arabicPlaceDigitReadings: [(reading: String, value: Int)] = [
        ("きゅう", 9), ("はっ", 8), ("はち", 8), ("なな", 7), ("ろっ", 6), ("ろく", 6),
        ("ご", 5), ("よん", 4), ("さん", 3), ("に", 2), ("いっ", 1), ("いち", 1)
    ]
    // 一の位(1..9)の読み。し/しち/く や 助数詞前の促音形(いっ/ろっ/はっ=1本/6本/8本)も含む。
    static let arabicUnitDigitReadings: [(reading: String, value: Int)] = [
        ("きゅう", 9), ("く", 9), ("はち", 8), ("はっ", 8), ("なな", 7), ("しち", 7),
        ("ろく", 6), ("ろっ", 6), ("ご", 5), ("よん", 4), ("し", 4), ("さん", 3),
        ("に", 2), ("いち", 1), ("いっ", 1)
    ]
    // 桁(降順)。連濁マーカ(ぜん/びゃく/ぴゃく)含む。
    static let arabicPlaceMarkers: [(markers: [String], value: Int)] = [
        (["せん", "ぜん"], 1000),
        (["ひゃく", "びゃく", "ぴゃく", "ひゃっ", "びゃっ", "ぴゃっ"], 100),
        (["じゅう", "じゅっ", "じっ"], 10)
    ]
    // 連濁・半濁の桁読みは先行数字が固定(さんぜん/さんびゃく/ろっぴゃく/はっぴゃく)。
    // 単独や他の数字では成立しない(ぜんかい→1000回/びゃくにん→100人 等の誤生成を防ぐ)。
    static let sequentialVoicingPlaceMarkerAllowedDigits: [String: Set<Int>] = [
        "ぜん": [3], "びゃく": [3], "ぴゃく": [6, 8], "びゃっ": [3], "ぴゃっ": [6, 8]
    ]
    // 和語数詞(〜つ)。ひとつ→1つ 等。
    static let arabicNativeWordTsuReadings: [String: Int] = [
        "ひとつ": 1, "ふたつ": 2, "みっつ": 3, "よっつ": 4, "いつつ": 5,
        "むっつ": 6, "ななつ": 7, "やっつ": 8, "ここのつ": 9
    ]
    // 和語数詞+助数詞(ひとけた→一桁/1桁、ふたくみ→二組/2組。3687)。長い読みを先に(貪欲一致)。
    // 助数詞は和語数詞で数えるのが普通のものに限る(けた/くみ/つぶ/きれ/ふくろ/はこ/たば/やま/へや/いろ/ばん/かぶ/ふさ/さら/つつみ/つぼ)。
    // 漢数字(一桁)を先、算用(1桁)を次に出す。いちけた 等の漢語数詞側は従来の算用複合(japaneseNumberReadingValue)が担う
    static let arabicNativeWordNumeralReadings: [(reading: String, value: Int)] = [
        ("ここの", 9), ("なな", 7), ("ひと", 1), ("ふた", 2), ("いつ", 5), ("とお", 10),
        // や(8)は載せない: 助詞の や と同じ読みで、新梢や房の管理 が 新梢8房の管理 だった(や+ふさ=8房。3809、ユーザ報告)。
        // 今は や で数えることはまず無い(八つ/八重 は 1 語として辞書にある)
        ("み", 3), ("よ", 4), ("む", 6)
    ]
    static let arabicNativeWordCounterSurfacesByReading: [String: String] = [
        "けた": "桁", "くみ": "組", "つぶ": "粒", "きれ": "切れ", "ふくろ": "袋", "はこ": "箱", "たば": "束",
        "やま": "山", "へや": "部屋", "いろ": "色", "ばん": "晩", "かぶ": "株", "ふさ": "房", "さら": "皿",
        "つつみ": "包み", "つぼ": "坪"
    ]
    // 日付・日数の和語の読み(ふつか→二日/2日。3793、ユーザ指定: 単語を登録せずにアラビア数字の形も出す)。
    // いつか(五日)も入れる: アラビア数字の形は漢数字の形(五日)の隣に並ぶだけで、かなの いつか(何時か)の位置は変わらない
    // (ユーザ指摘で確認)。後ろに続いてよい語は下の表だけ(ふつかめ→2日目、ふつかかん→2日間)
    static let arabicNativeWordDayReadings: [(reading: String, value: Int)] = [
        ("ついたち", 1), ("ふつか", 2), ("みっか", 3), ("よっか", 4), ("いつか", 5), ("むいか", 6), ("なのか", 7), ("ようか", 8),
        ("ここのか", 9), ("とおか", 10), ("はつか", 20), ("じゅうよっか", 14), ("にじゅうよっか", 24)  // 14/24 は よっか(4204、ユーザ報告: 十四日から16日まで と混ざった)
    ]
    // 月名の読み(いちがつ→一月/1月。3804、ユーザ指定: 12 しかないのでどれもアラビア数字の形も出す)。短い助数詞 がつ は
    // 数字の直後だけの表にあり(さんま→3間 の防止)、かなの数詞からは作られないので、月名は読みごとに持つ。
    // 長い読み(じゅういちがつ)を先に(いちがつ が じゅういちがつ の接尾に当たらないよう、判定は読み全体の一致)
    static let arabicMonthReadings: [(reading: String, value: Int)] = [
        ("いちがつ", 1), ("にがつ", 2), ("さんがつ", 3), ("しがつ", 4), ("ごがつ", 5), ("ろくがつ", 6), ("しちがつ", 7), ("はちがつ", 8),
        ("くがつ", 9), ("じゅうがつ", 10), ("じゅういちがつ", 11), ("じゅうにがつ", 12)
    ]
    static let arabicNativeWordDayTailSurfacesByReading: [String: String] = [
        "": "", "め": "目", "かん": "間", "まえ": "前", "ご": "後", "ぶん": "分", "いない": "以内", "いじょう": "以上"
    ]
    // 読みが 日付の読み(+続く語)なら (数, 単位の字, 続く語の表記)。月名は読み全体が一致するときだけ(続く語なし)
    static func nativeWordDayComposition(for reading: String) -> (value: Int, unit: String, tail: String)? {
        for (monthReading, value) in arabicMonthReadings where reading == monthReading {
            return (value, "月", "")
        }
        for (dayReading, value) in arabicNativeWordDayReadings where reading.hasPrefix(dayReading) {
            if let tail = arabicNativeWordDayTailSurfacesByReading[String(reading.dropFirst(dayReading.count))] {
                return (value, "日", tail)
            }
        }
        return nil
    }
    static let kanjiNumerals = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]

    // 1..9999 を漢数字(二十三/百五/三千)に。十/百/千 の 1 は書かない(十枚、百回)
    static func kanjiNumeralString(_ value: Int) -> String {
        guard value > 0, value < 10000 else {
            return String(value)
        }
        var text = ""
        var rest = value
        for (unit, name) in [(1000, "千"), (100, "百"), (10, "十")] {
            let digit = rest / unit
            if digit > 0 {
                if digit > 1 { text += kanjiNumerals[digit] }
                text += name
            }
            rest %= unit
        }
        if rest > 0 {
            text += kanjiNumerals[rest]
        }
        return text
    }

    // 漢数字の読み(いち/にじゅう/ごひゃく/さんぜん…)を算用数字値へ。1..9999。純粋な数の読みで
    // なければ nil(末尾に余りが残る=助数詞等が混じる読みは呼び出し側で分離済みが前提)。
    static func japaneseNumberReadingValue(_ reading: String) -> Int? {
        guard !reading.isEmpty else {
            return nil
        }
        var rest = Substring(reading)
        var total = 0
        var matchedAnything = false
        for place in arabicPlaceMarkers {
            var digit = 1
            var digitMatched = false
            for (dr, dv) in arabicPlaceDigitReadings where rest.hasPrefix(dr) {
                let after = rest.dropFirst(dr.count)
                if place.markers.contains(where: { after.hasPrefix($0) }) {
                    digit = dv
                    digitMatched = true
                    rest = after
                    break
                }
            }
            for marker in place.markers where rest.hasPrefix(marker) {
                if let allowed = sequentialVoicingPlaceMarkerAllowedDigits[marker],
                    !digitMatched || !allowed.contains(digit) {
                    continue
                }
                total += digit * place.value
                matchedAnything = true
                rest = rest.dropFirst(marker.count)
                break
            }
        }
        if !rest.isEmpty {
            for (dr, dv) in arabicUnitDigitReadings where rest == dr {
                total += dv
                matchedAnything = true
                rest = ""
                break
            }
        }
        guard matchedAnything, rest.isEmpty, total > 0 else {
            return nil
        }
        return total
    }

    // よ で終わる数詞(4)は 年生・人・年・年間 の前だけ(よねんせい→4年生 3967、よにん→4人/じゅうよにん→14人 4211、よねん→4年 4249、
    // にじゅうよじかん→24時間 4253: にじゅうよじかんえいぎょう が 二重よ時間営業 だった)。
    // 一般の数詞の読みに足すと よかん→4巻 のように崩れる。2 桁以上(じゅうよ/にじゅうよ)は 人・年・年間・時間 の前だけ
    static let yoEndingNumberCounterReadings: Set<String> = ["ねんせい", "にん", "ねん", "ねんかん", "じかん"]
    static func yoEndingNumberValue(numberReading: String, counterReading: String) -> Int? {
        guard numberReading.hasSuffix("よ"), yoEndingNumberCounterReadings.contains(counterReading) else {
            return nil
        }
        let head = String(numberReading.dropLast())
        if head.isEmpty {
            return 4
        }
        guard counterReading != "ねんせい", head.hasSuffix("じゅう"), let tens = japaneseNumberReadingValue(head) else {
            return nil
        }
        return tens + 4
    }

    // 漢語数詞+助数詞の漢数字表記(にまい→二枚、だいにかい→第二回、にじゅうさんぼん→二十三本。3694)。
    // 算用(arabicNumericCompoundCandidates)と同じ切り方で、呼び出し側が辞書に無いものだけ漢数字複合の帯に足す
    // (辞書にある 一枚/三本 は辞書の点数のまま。算用の帯に混ぜると点数が重なって 二百個 が 200個 を抜く。
    // 辞書・seed の語の並びと有無は、整形の段で numeralStyleOrdered が X.14 に揃える)。
    // し(4)/く(9)の 1 音の数詞は除く(しけん→四軒 が 試験 の数字文脈ブーストを奪う)
    func kanjiNumeralCompoundCandidates(for reading: String) -> [String] {
        guard reading.count >= 2 else {
            return []
        }
        var results: [String] = []
        var seen = Set<String>()
        let bodies: [(prefix: String, body: String)]
        if reading.hasPrefix("だい"), reading.count >= 3 {  // 3 字は 第+1 字の数(だいに→第2。4038)
            bodies = [("第", String(reading.dropFirst(2))), ("", reading)]
        } else {
            bodies = [("", reading)]
        }
        for (ordinalPrefix, body) in bodies {
            // 月名+日付の和語(ごがついつか→五月五日。3805)
            if ordinalPrefix.isEmpty, let monthDay = Self.monthNativeWordDayByReading[body] {
                if seen.insert(monthDay.surface).inserted {
                    results.append(monthDay.surface)
                }
                continue
            }
            // 日付・日数の和語の読み(ふつか→二日。定義コメント参照。3793)
            if ordinalPrefix.isEmpty, let day = Self.nativeWordDayComposition(for: body) {
                let text = "\(Self.kanjiNumeralString(day.value))\(day.unit)\(day.tail)"
                if seen.insert(text).inserted {
                    results.append(text)
                }
                continue
            }
            // 和語数詞+助数詞の漢数字(ひとけた→一桁。算用 1桁 は arabicNumericCompoundCandidates)
            if ordinalPrefix.isEmpty {
                for (numeralReading, value) in Self.arabicNativeWordNumeralReadings where body.hasPrefix(numeralReading) {
                    let counterReading = String(body.dropFirst(numeralReading.count))
                    if let counter = Self.arabicNativeWordCounterSurfacesByReading[counterReading] {
                        let text = "\(Self.kanjiNumerals[value])\(counter)"
                        if seen.insert(text).inserted {
                            results.append(text)
                        }
                    }
                    break
                }
            }
            let counterReadings = ordinalPrefix.isEmpty
                ? Self.numericCompoundCounterReadings
                : Self.numericCompoundCounterReadings.union(Self.ordinalPrefixCounterSurfacesByReading.keys)
            for counterReading in counterReadings
            where body.count > counterReading.count && body.hasSuffix(counterReading) {
                let numberReading = String(body.dropLast(counterReading.count))
                guard numberReading != "し", numberReading != "く",
                    let value = Self.japaneseNumberReadingValue(numberReading)
                        ?? Self.yoEndingNumberValue(numberReading: numberReading, counterReading: counterReading) else {
                    continue
                }
                let ordinalSurfaces = ordinalPrefix.isEmpty ? [] : Self.ordinalPrefixCounterSurfacesByReading[counterReading] ?? []
                let baseSurfaces = Self.numericCompoundCounterSurfaces(for: counterReading) ?? []
                for surface in ordinalSurfaces + baseSurfaces.filter({ !ordinalSurfaces.contains($0) }) {
                    guard Self.isKanaNumeralCounterVoicingAllowed(numberReading: numberReading, counterReading: counterReading, counterSurface: surface) else { continue }
                    let text = "\(ordinalPrefix)\(Self.kanjiNumeralString(value))\(surface)"
                    if seen.insert(text).inserted {
                        results.append(text)
                    }
                }
            }
            // 助数詞の無い 第+数(だいいち→第一、だいに→第二)。後ろに語が続く 第1候補 の区切りにも使う(4038、ユーザ指定)
            if !ordinalPrefix.isEmpty, body != "し", body != "く", let value = Self.japaneseNumberReadingValue(body) {
                let text = "第\(Self.kanjiNumeralString(value))"
                if seen.insert(text).inserted {
                    results.append(text)
                }
            }
            // じゅっさい/にじゅっさい の 歳(sokuonTensAgeValue。3982)
            if ordinalPrefix.isEmpty, let value = Self.sokuonTensAgeValue(body) {
                let text = "\(Self.kanjiNumeralString(value))歳"
                if seen.insert(text).inserted {
                    results.append(text)
                }
            }
            // 万・億 の数+助数詞(一万本/十億円。定義コメント参照。4221)
            for composition in Self.largeUnitNumeralCompositions(for: body) {
                let text = "\(ordinalPrefix)\(composition.kanji)"
                if seen.insert(text).inserted {
                    results.append(text)
                }
            }
            // 数+単位(二百十五キロ)、2 つ以上の数詞の数+番/名/度…(十五番)。算用の側と同じ切り方(4218)
            if ordinalPrefix.isEmpty {
                for composition in Self.kanaNumeralExtendedCompositions(for: body) {
                    let text = "\(Self.kanjiNumeralString(composition.value))\(composition.tail)"
                    if seen.insert(text).inserted {
                        results.append(text)
                    }
                }
            }
        }
        return results
    }

    // 数詞+助数詞の 2 つの形の組(1枚/一枚)。X.14 の順と有無を、生成した形だけでなく辞書・seed の語(一枚/三人)にも効かせるのに使う
    struct NumeralStylePair: Equatable {
        let arabic: String
        let kanji: String
    }
    // 単文節の生成の段で求めた組と、そのとき読んだ X.14 の設定(整形の段へ渡す)
    struct NumeralStyleArrangement {
        let pairs: [NumeralStylePair]
        let style: NumeralStylePreference
    }
    // 数詞+助数詞と同じ字でも、数える意味でない語として使うことが多い漢数字の形(一層 努力する/一杯 ある/一門 の名誉/一文 無し/
    // 三文 判/一席 設ける/七色/三山・七山/三房/一山 いくら/二山)。組にしない(辞書の点のまま並べ、…だけ の設定でも消さない)。
    // 紙幣の通称(千円札/二千円札/五千円札)も組にしない(漢数字の通称を seed で先頭に置く方針。testRegressionRealLMEnsatsuCounter)。
    // 五百万石 は酒米の品種名。一晩/一斤 はユーザ指定(2026-11-27)
    static let numeralStyleExcludedKanjiForms: Set<String> = [
        "一層", "一杯", "一門", "一文", "三文", "一席", "七色", "三山", "七山", "三房", "一山", "二山", "千円札", "二千円札", "五千円札",
        "五百万石", "一晩", "一斤",
        // 一歩(一歩前へ/一歩ずつ)。歩 を助数詞にしたら(3999)、arabe が先 の設定で いっぽ の先頭が 1歩 になった
        "一歩"
    ]
    // 生成器が数詞+助数詞と認めた形から、(アラビア数字の形, 漢数字の形)の組を作る。漢数字の形の数詞をアラビア数字に直した形が
    // アラビア数字の側の生成にあるときだけ組にする(五月五日→5月5日、第二回→第2回)。数詞だけの語(二十/五百)は組にならない
    static func numeralStylePairs(arabic: [String], kanji: [String]) -> [NumeralStylePair] {
        guard !arabic.isEmpty, !kanji.isEmpty else {
            return []
        }
        let arabicSet = Set(arabic)
        var pairs: [NumeralStylePair] = []
        var seen = Set<String>()
        for form in kanji where !numeralStyleExcludedKanjiForms.contains(form) && seen.insert(form).inserted {
            if let rewritten = kanjiNumeralsRewrittenAsArabic(form), arabicSet.contains(rewritten) {
                pairs.append(NumeralStylePair(arabic: rewritten, kanji: form))
                // 〜目 の組(2日目/二日目)には め の形の組(2日め/二日め)も添える。生成は 目 の形だけだが、め の形が合成で入ると
                // 後ろの め/目 の段がその 目 の形を補って、…だけ の設定でも 二日目 が残った(ふつか の後に め を打ったとき)
                if form.hasSuffix("目"), rewritten.hasSuffix("目") {
                    pairs.append(NumeralStylePair(arabic: rewritten.dropLast() + "め", kanji: form.dropLast() + "め"))
                }
            }
        }
        return pairs
    }
    // 表記の中の漢数字の並び(二十三/百)をアラビア数字(23/100)に直す。漢数字が無い・数として読めない並び(十百)なら nil
    static func kanjiNumeralsRewrittenAsArabic(_ text: String) -> String? {
        var result = ""
        var run = ""
        var changed = false
        func flush() -> Bool {
            guard !run.isEmpty else {
                return true
            }
            guard let value = kanjiNumeralRunValue(run) else {
                return false
            }
            result += String(value)
            run = ""
            changed = true
            return true
        }
        for character in text {
            if "一二三四五六七八九十百千".contains(character) {
                run.append(character)
            } else {
                guard flush() else {
                    return nil
                }
                result.append(character)
            }
        }
        guard flush(), changed else {
            return nil
        }
        return result
    }
    // 漢数字の並び(二十三)の値。kanjiNumeralString で書き戻して同じ並びになるものだけ(十百/一十 は nil)
    static func kanjiNumeralRunValue(_ run: String) -> Int? {
        var total = 0
        var pending = 0
        for character in run {
            if let digit = kanjiNumerals.firstIndex(of: String(character)), (1...9).contains(digit) {
                pending = digit
            } else {
                let unit = character == "十" ? 10 : character == "百" ? 100 : 1000
                total += max(pending, 1) * unit
                pending = 0
            }
        }
        let value = total + pending
        return kanjiNumeralString(value) == run ? value : nil
    }
    // 読み全体の数詞+助数詞の組(連文節の最後の段で使う。単文節は生成の段で求めた組を使い回す)。
    // アラビア数字の形が作れない読み(ほとんどの読み)では、ほかの生成を走らせない
    func numeralStylePairs(forWholeReading reading: String, systemCandidateMode: KanaKanjiCandidateSourceMode) -> [NumeralStylePair] {
        let arabic = arabicNumericCompoundCandidates(for: reading)
        guard !arabic.isEmpty else {
            return []
        }
        let counter = numericCounterCompoundCandidates(
            for: reading,
            ajoutVocabulary: store.ajoutVocabulary(),
            initialAjoutVocabulary: store.initialAjoutVocabulary(),
            systemCandidateMode: systemCandidateMode,
            // 読み 1 つから作る形は数件(数詞 1 つ×助数詞の表記の数)なので、切らないための上限。単文節は候補数×2 で切るが、
            // 連文節には候補数が無い。単文節の候補数(8 以上)×2 より大きくし、単文節で組になる形が連文節で欠けないようにする
            limit: 32
        )
        return Self.numeralStylePairs(arabic: arabic, kanji: kanjiNumeralCompoundCandidates(for: reading) + counter)
    }
    // 数詞+助数詞の組を X.14 の順と有無に揃える(単文節と連文節で共用)。組ごとに:
    // 〜が先: 両方あれば、先にしたい形を 2 つのうち前のほうの位置に置き、もう一方をそのすぐ後ろに。片方だけなら、無いほうを隣に足す。
    // 〜だけ: 出さない形を除き、出す形を 2 つのうち前のほうの位置に置く。出す形が無ければ、出さない形の位置に置き換える。
    // 組のどちらかを学習していれば、その組は並べ替えない(学習を優先)。無いほうの形は、ある形のすぐ後ろに足す
    // (連文節で 十年 を学習しても 10年 は出す)。除くのは〜だけ の設定のとき同じ
    static func numeralStyleOrdered(
        _ candidates: [String], pairs: [NumeralStylePair], style: NumeralStylePreference, learned: Set<String>
    ) -> [String] {
        var result = candidates
        for pair in pairs {
            let arabicIndex = result.firstIndex(of: pair.arabic)
            let kanjiIndex = result.firstIndex(of: pair.kanji)
            guard arabicIndex != nil || kanjiIndex != nil else {
                continue
            }
            if !style.includesKanji || !style.includesArabic {
                let (kept, dropped) = style.includesArabic ? (pair.arabic, pair.kanji) : (pair.kanji, pair.arabic)
                if let droppedIndex = result.firstIndex(of: dropped) {
                    if let keptIndex = result.firstIndex(of: kept) {
                        // 残す形は 2 つのうち前のほうの位置に
                        result.removeAll { $0 == kept || $0 == dropped }
                        result.insert(kept, at: min(keptIndex, droppedIndex))
                    } else {
                        result[droppedIndex] = kept
                    }
                }
                continue
            }
            if learned.contains(pair.arabic) || learned.contains(pair.kanji) {
                if let arabicIndex, kanjiIndex == nil {
                    result.insert(pair.kanji, at: arabicIndex + 1)
                } else if let kanjiIndex, arabicIndex == nil {
                    result.insert(pair.arabic, at: kanjiIndex + 1)
                }
                continue
            }
            let ordered = style.kanjiBeforeArabic ? [pair.kanji, pair.arabic] : [pair.arabic, pair.kanji]
            let position = min(arabicIndex ?? .max, kanjiIndex ?? .max)
            result.removeAll { ordered.contains($0) }
            result.insert(contentsOf: ordered, at: position)
        }
        return result
    }

    // 連文節の格子に載せる数詞+助数詞(設定 X.14 に従い、アラビア数字と漢数字を先の方から。3702)
    func numeralCompoundCandidatesForLattice(for reading: String) -> [String] {
        let style = withStateLock { numeralStylePreference }
        let arabic = style.includesArabic ? arabicNumericCompoundCandidates(for: reading) : []
        let kanji = style.includesKanji ? kanjiNumeralCompoundCandidates(for: reading) : []
        return style.kanjiBeforeArabic ? kanji + arabic : arabic + kanji
    }

    // 算用数字+助数詞(2本/3週間/500円玉)と、序数(第1回/第2世代)をロジックで生成する。
    // 追加語彙に個別登録せずに任意の数×助数詞を出せる。算用は漢数字より前に置きたいので
    // 呼び出し側で漢数字複合より先に挿入する。
    func arabicNumericCompoundCandidates(for reading: String) -> [String] {
        guard reading.count >= 2 else {
            return []
        }
        var results: [String] = []
        var seen = Set<String>()
        func emit(_ s: String) {
            if seen.insert(s).inserted {
                results.append(s)
            }
        }
        // 序数接頭「第」(だい)。付き/無し両方を試す。
        let bodies: [(prefix: String, body: String)]
        if reading.hasPrefix("だい"), reading.count >= 3 {  // 3 字は 第+1 字の数(だいに→第2。4038)
            bodies = [("第", String(reading.dropFirst(2))), ("", reading)]
        } else {
            bodies = [("", reading)]
        }
        for (ordinalPrefix, body) in bodies {
            // 月名+日付の和語(ごがついつか→5月5日。3805)
            if ordinalPrefix.isEmpty, let monthDay = Self.monthNativeWordDayByReading[body] {
                emit(monthDay.arabic)
                continue
            }
            // 日付・日数の和語の読み(ふつか→2日、ふつかめ→2日目。定義コメント参照。3793)
            if ordinalPrefix.isEmpty, let day = Self.nativeWordDayComposition(for: body) {
                emit("\(day.value)\(day.unit)\(day.tail)")
                continue
            }
            // 和語数詞+つ(ひとつ→1つ 等)。第 は付かない。
            if ordinalPrefix.isEmpty, let value = Self.arabicNativeWordTsuReadings[body] {
                emit("\(value)つ")
                continue
            }
            // 和語数詞+助数詞(ひとけた→一桁/1桁。定義コメント参照。3687)。第 は付かない
            if ordinalPrefix.isEmpty {
                for (numeralReading, value) in Self.arabicNativeWordNumeralReadings where body.hasPrefix(numeralReading) {
                    let counterReading = String(body.dropFirst(numeralReading.count))
                    if let counter = Self.arabicNativeWordCounterSurfacesByReading[counterReading] {
                        emit("\(value)\(counter)")
                    }
                    break
                }
            }
            let counterReadings = ordinalPrefix.isEmpty
                ? Self.numericCompoundCounterReadings
                : Self.numericCompoundCounterReadings.union(Self.ordinalPrefixCounterSurfacesByReading.keys)
            for counterReading in counterReadings
            where body.count > counterReading.count && body.hasSuffix(counterReading) {
                let ordinalSurfaces = ordinalPrefix.isEmpty ? [] : Self.ordinalPrefixCounterSurfacesByReading[counterReading] ?? []
                let baseSurfaces = Self.numericCompoundCounterSurfaces(for: counterReading) ?? []
                let counterSurfaces = ordinalSurfaces + baseSurfaces.filter { !ordinalSurfaces.contains($0) }
                let numberReading = String(body.dropLast(counterReading.count))
                // よ(4)は 年生 の前だけ(よねんせい→4年生。3967)。一般の数詞の読みに足すと よかん→4巻 のように崩れる。
                // し(4)の 1 音の数詞からは組まない(漢数字の側と同じ。4 台は よんだい で、しだい は 次第:
                // こととしだいによっては が ことと4台によっては、あなたしだいです の 2 番めが あなた4台です だった。4218)
                guard numberReading != "し", let value = Self.japaneseNumberReadingValue(numberReading)
                    ?? Self.yoEndingNumberValue(numberReading: numberReading, counterReading: counterReading) else {
                    continue
                }
                for surface in counterSurfaces {
                    guard Self.isKanaNumeralCounterVoicingAllowed(numberReading: numberReading, counterReading: counterReading, counterSurface: surface) else { continue }
                    emit("\(ordinalPrefix)\(value)\(surface)")
                }
            }
            // 助数詞の無い 第+数(だいいち→第1。4038、ユーザ指定)
            if !ordinalPrefix.isEmpty, body != "し", body != "く", let value = Self.japaneseNumberReadingValue(body) {
                emit("第\(value)")
            }
            if ordinalPrefix.isEmpty, let value = Self.sokuonTensAgeValue(body) {
                emit("\(value)歳")
            }
            for composition in Self.largeUnitNumeralCompositions(for: body) {
                emit("\(ordinalPrefix)\(composition.arabic)")
            }
            // 数+単位(215キロ)、2 つ以上の数詞の数+番/名/度…(15番)。定義コメント参照(4218)
            if ordinalPrefix.isEmpty {
                for composition in Self.kanaNumeralExtendedCompositions(for: body) {
                    emit("\(composition.value)\(composition.tail)")
                }
            }
        }
        return results
    }

    // 年齢の 歳 は、かなの数詞のうち じゅっ/じっ で終わるもの(じゅっさい/にじゅっさい/にじっさい)の後ろでだけ作る(3982、ユーザ指定)。
    // さい は数字文脈限定の表にある短い助数詞(かなの数詞に付けると さんさい→3歳 が 三菜/山菜 を押しのける)。にじゅうさい は使わない読み
    // (ユーザ指定)なので作らない。いっさい(一切)/はっさい は じゅっ/じっ で終わらないので触らない。
    // 十の位の後ろに一の位が付く数(にじゅうよんさい/さんじゅうごさい。11〜99 で一の位が 0 でないもの)も 歳 を作る
    // (にじゅうよんさい が 二十四際 だった。小説の検査 4154)。1 桁(さんさい/よんさい)は 山菜/四菜 と競るので今までどおり作らない
    static func sokuonTensAgeValue(_ body: String) -> Int? {
        guard body.hasSuffix("さい") else {
            return nil
        }
        let numberReading = String(body.dropLast(2))
        if numberReading.hasSuffix("じゅっ") || numberReading.hasSuffix("じっ") {
            return japaneseNumberReadingValue(numberReading)
        }
        guard numberReading.contains("じゅう"), !numberReading.hasSuffix("じゅう"),
              let value = japaneseNumberReadingValue(numberReading), (11...99).contains(value), value % 10 != 0 else {
            return nil
        }
        return value
    }

    // 直前確定が数字(半角0-9/全角０-９)のとき、現在の読みが助数詞そのものなら、その助数詞表層を
    // 候補の先頭へ前置する(90確定→びょう→秒 を先頭)。数量詞マップ(全助数詞)を対象にする。
    public static func isCounterBoostDigit(_ character: Character) -> Bool {
        let scalars = Array(character.unicodeScalars)
        guard scalars.count == 1, let value = scalars.first?.value else {
            return false
        }
        return (0x30...0x39).contains(value) || (0xFF10...0xFF19).contains(value)
    }

    // 助数詞+付属語かな末尾(かい+しか 等)の合成は、数字文脈が無くても 芥子か/怪死か の
    // ようなレア語合成より前に置きたい。先頭候補(開始か 等の最良解)は保ち、その直後へ
    // 繰り上げる(2417)。末尾は付属語の許可リストに限定して誤発火を防ぐ。
    static let counterPromotableKanaTails: Set<String> = [
        "しか", "だけ", "ずつ", "ごと", "ごとに", "ぐらい", "くらい", "ほど", "など",
        "まで", "でも", "かも", "こそ", "さえ", "すら", "ばかり",
        // 間隔の おき(1行おき/3メートルおきに。1+ぎょうおき が 1行沖 だった。3826、ユーザ報告)
        "おき", "おきに", "おきの", "おきで",
    ]

    public static func counterKanaTailPromotedCandidates(
        _ candidates: [String],
        reading: String
    ) -> [String] {
        guard candidates.count > 2 else { return candidates }
        for (counterReading, surfaces) in numericCounterSuffixCandidatesByReading
            .sorted(by: { $0.key.count > $1.key.count })
        where reading.count > counterReading.count && reading.hasPrefix(counterReading) {
            let tail = String(reading.dropFirst(counterReading.count))
            guard counterPromotableKanaTails.contains(tail) else { continue }
            let present = Set(candidates)
            let promoted = surfaces.map { $0 + tail }.filter { present.contains($0) }
            guard !promoted.isEmpty else { continue }
            let promotedSet = Set(promoted)
            if let firstIndex = candidates.firstIndex(where: { promotedSet.contains($0) }),
                firstIndex <= promoted.count {
                return candidates
            }
            let rest = candidates.filter { !promotedSet.contains($0) }
            return [rest[0]] + promoted + Array(rest.dropFirst())
        }
        return candidates
    }

    // 数字直後ブースト専用の追加助数詞表層。numericCounterSuffixCandidatesByReading に
    // 足すと複合生成(第N/何N)にも波及して 第1階 等の誤生成が出るため分離する(2426)。
    static let digitContextAdditionalCounterSurfacesByReading: [String: [String]] = [
        // 助詞と同音の 1 かな助数詞(と=斗、て=手)。本表に置くと 何と/なんて の助詞を 何斗/何手 の合成
        // (派生床で安い)が乗っ取る(でなんとでるか→で何斗出るか。2820)。数字の直後(3と→3斗、5て→5手)だけで作る
        // で=手 は 4237 で外した: 助数詞の 手 は て だけ(一手/三手/五手。数の後ろでは濁らない)で、数字の直後の で は助詞。
        // 13:00+でいいよね が 手いいよね だった(ユーザ報告)
        "と": ["斗"],
        "て": ["手"],
        // 2こうほ→2候補(選択肢の数。ユーザ指定 3649)
        "こうほ": ["候補"],
        // 2め→2芽(剪定で残す芽の数。2芽の短梢/3芽以上。一括検査 3801 の確認表、ユーザ指定 3804)。数字の直後だけ
        "め": ["芽"],
        // かな助数詞 つ(1つ/2つ)。1つ 単独はかな識別が先頭で足りるが、つ+付属語(1つも/1つの/1つしか)は
        // 表に つ が無いため「助数詞読み+かな末尾」の合成が組めず、辞書語 ツモ(wc 2148)が先頭に出ていた
        // (1+つも→1ツモ。ユーザ報告 2892)。本表に置くと 何つ/第1つ の複合生成に波及するのでこちらに置く
        "つ": ["つ"],
        // 駄(荷物の古い単位: 一駄)。本表に置くと 駄 が「序数の語幹になれる字」に入り、
        // 駄目 を N駄目 の序数と誤解して 駄め を補生成していた(だめ→駄め が先頭。ユーザ報告 2851)。
        // 読み だ はコピュラと同音の 1 かななので、と/て/で と同じく数字直後だけで作る
        "だ": ["駄"],
        // 2気筒(エンジン。小説の検査で 直立2機等 だった。4203)。数字の直後だけ
        "きとう": ["気筒"],
        // 250クラス(排気量などの区分。小説の検査で 250区らす だった。4205 ユーザ指定)。数字の直後だけ
        "くらす": ["クラス"],
        "かい": ["階"],
        // 歳/才(年齢)と 菜(品数: 一汁三菜)。本表(numericCounter…)に足すと 第2歳 等の
        // 序数誤生成に波及するため数字直後ブースト専用にする(2さい→2歳。2535)
        "さい": ["歳", "才", "菜"],
        // 番(順番)と 晩(夜数)。1ばん→{版, バン, 蛮, 房} と助数詞が出なかった
        // (ユーザ指定 2562)
        // 判(フィルムの判型: 135判/120判。ユーザ指定 3286)を 4 番目以内に
        "ばん": ["番", "晩", "版", "判"],
        // 助数詞監査(testDiagnosticNumericCounterAudit)で検出した供給漏れ10種(2563)
        "そく": ["足"],
        "こう": ["校"],
        "てき": ["滴"],
        "そう": ["艘", "槽"],
        "き": ["機", "基"],
        "きゅう": ["級", "球"],  // 3級 を先に(3球 が先だった。ユーザ指定 3806)
        "い": ["位"],
        "だんめ": ["段目"],
        "こめ": ["個目"],
        // ここから: SudachiDict の品詞「助数詞可能」から機械的に洗い出した助数詞
        // (tools/audit_numeric_counters.py)。本表ではなくこちらへ入れる — 本表はかなの
        // 数詞読みからも算用数字の複合を作るため、短い助数詞を入れると さんま→3間 /
        // さんか→3課 / さんぽ→3歩 のような無用な候補が付く(実測で確認)。数字確定直後の
        // 昇格に限れば普通の語を汚さない。「何」複合は なん 許可リスト側で別途有効化する。
        // 表層の並びは LM unigram の頻度順。除外: じゅうの=重(〜重の の連体形が助数詞扱いで
        // 収穫されたノイズ)/ えこ=会古(正体不明)/ 手ぇ・手ェ(方言表記)。2597
        "あた": ["咫"],
        "いんかん": ["員環"],
        "か": ["課"],
        "かいき": ["回忌"],
        "かいり": ["海里", "浬"],
        "かうら": ["カ浦", "箇浦"],
        "かかん": ["日間"],
        "かく": ["画"],
        "かごう": ["か郷", "箇郷"],
        "かさね": ["重", "重ね", "襲", "襲ね"],
        "かじ": ["ヶ寺", "箇寺", "ヵ寺"],
        "かじょう": ["箇条", "か条", "ヶ条", "カ条", "ヵ条", "ケ条", "ヶ條", "個条"],
        "かそう": ["ヵ荘", "箇荘"],
        "かそん": ["か村", "ヶ村", "ヵ村", "カ村", "箇村"],  // か を先に(か月/か国 と同じ並び。17ヶ村 が先頭だった。3806)
        "かた": ["方"],
        "かちょう": ["ヵ町", "箇町"],
        "かにち": ["か日", "箇日"],
        "かねん": ["カ年", "ヵ年", "か年", "ヶ年", "箇年", "ケ年", "個年"],
        "かぶ": ["株"],
        "かよ": ["箇夜"],
        "かり": ["ヶ里", "箇里"],
        "かん": ["巻", "缶", "貫", "卷", "罐", "鑵"],
        "かんめ": ["貫目"],
        "がい": ["階"],
        "がうら": ["ガ浦", "箇浦"],
        "がさね": ["重", "重ね", "襲", "襲ね"],
        "がた": ["方"],
        "がっ": ["月"],
        "がつ": ["月"],
        "がん": ["貫"],
        "きゃく": ["脚"],
        "きょく": ["曲", "局"],  // 1曲(楽曲)を先に、1局(対局)は後ろ(ユーザ指定 3051)
        "きれ": ["切れ", "切", "帛"],
        "きろぐらむ": ["瓩"],
        "きん": ["斤", "听"],
        "ぎょう": ["行"],
        "ぎれ": ["切れ", "切", "帛"],
        "くみ": ["組", "組み"],
        // ぐ(具)は外した: 13:00+ぐらいかな が 具らいかな になった(4144、ユーザ報告)
        "ぐみ": ["組", "組み"],
        "けた": ["桁"],
        "げた": ["桁"],
        "げっ": ["月"],
        "げつ": ["月"],
        "げん": ["元", "間"],  // 件 は げん と読まない(4144、ユーザ指摘)
        "げんご": ["言語"],  // 5言語分(4144、ユーザ報告)
        // 尺貫法の体積単位 合。本表の ごう=[号] とマージされ、数字文脈で {2号, 2合} になる
        // (本表に足すと さんごう→3合 のかな複合まで生成して 山号/三郷 と衝突するため
        //  digit 限定に置く。何合 は なん 分岐が digit 表も引くので出る。ユーザー指摘 2612)
        "ごう": ["合"],
        "こうじ": ["講時"],
        "こうにち": ["光日"],
        "こうねん": ["光年"],
        "こく": ["石", "斛"],
        "こま": ["齣"],
        "ごく": ["石", "斛"],
        "さお": ["棹", "竿"],
        "さら": ["皿"],
        "ざお": ["棹", "竿"],
        "ざら": ["皿"],
        "しな": ["品"],
        "しめ": ["締め", "締"],
        "しゃ": ["社"],
        // 尺貫法の体積単位 勺(1合の1/10)。2確定→しゃく で 2勺 を出す(ユーザー指摘 2612)。
        // 連濁形 じゃく(三尺=さんじゃく)は 尺 のみ ─ 勺 は連濁しない
        "しゃく": ["尺", "勺"],
        "しゅ": ["種", "首", "朱"],
        "しゅう": ["周", "週"],
        "しゅうき": ["周忌"],
        "しゅうねん": ["周年"],
        "しょう": ["勝", "升"],
        "しょく": ["色", "食"],  // 4色 を先に(色 が無かった。4079、ユーザ報告)
        "しりんぐ": ["志"],
        "じつ": ["日"],
        "じつかん": ["日間"],
        "じめ": ["締め", "締"],
        "じゃく": ["尺"],
        "じゅう": ["重"],
        "じょう": ["条", "乗", "畳", "帖", "丈", "疊"],
        "じん": ["仞", "仭"],
        "すじ": ["筋"],
        "すん": ["寸"],
        "ずん": ["寸"],
        "せ": ["畝"],
        "せつ": ["節"],
        "せん": ["銭"],
        "そうばい": ["層倍"],
        "ぞく": ["足"],
        "たい": ["体"],
        "たく": ["卓", "択"],
        "たて": ["立", "立て"],
        "たば": ["束"],
        "たび": ["度"],
        "たま": ["球", "玉", "珠"],
        "たん": ["段", "反", "端"],
        "だて": ["立", "立て"],
        "だま": ["球", "玉", "珠"],
        "だん": ["段"],
        "だんらく": ["段落"],  // 1段落で が 段楽で だった(4144、ユーザ報告)
        "ちゃく": ["着"],
        "ちょう": ["町", "丁", "挺", "梃"],
        "ちょうぶ": ["町歩"],
        "ちょうめ": ["丁目"],
        "つい": ["対"],
        "つか": ["束"],
        "つがい": ["番", "番い"],
        "つき": ["月"],
        "つぼ": ["坪"],
        "づき": ["月"],
        "てい": ["艇"],
        "てん": ["点", "點"],
        // 頭(動物)を先頭に。順位の 等 は今は使用が減ったので最後(ユーザ指定 3645: いっとう→一頭 が出なかった)
        // 灯(街灯・照明の数。3810、ユーザ指定で追加)
        // 島(4島のうち。島 が表に無く 4頭の家 だった。3815、ユーザ指定)
        "とう": ["頭", "棟", "島", "灯", "等"],
        "とおり": ["通り", "通"],
        "とん": ["トン", "瓲", "噸"],
        // 温度(36ど→36度/36°C/36°F)。字形(°C/℃)は提示層の設定 degré で置換(2773)
        "ど": ["度", "\u{00B0}C", "\u{00B0}F"],
        "どおり": ["通り", "通"],
        "なのびょう": ["ナノ秒"],
        "にちかん": ["日間"],
        "ねんかん": ["年間"],
        "ねんじ": ["年次"],
        "はり": ["張", "針", "張り", "鉤", "鈎"],
        "はん": ["版"],
        "ばしん": ["馬身"],
        "ばり": ["張", "針", "張り", "鉤", "鈎"],
        "ばりき": ["馬力"],
        "ぱり": ["張", "張り"],
        "ぱん": ["版"],
        "ひょう": ["票", "俵"],
        "ひろ": ["尋"],
        "びょうかん": ["秒間"],
        "ぴょう": ["票", "俵"],
        "ふくろ": ["袋"],
        "ふり": ["振り"],
        "ふんかん": ["分間"],
        "ぶ": ["部", "分", "歩"],
        "ぶくろ": ["袋"],
        "ぶり": ["振り"],
        "ぶん": ["分"],
        "ぷり": ["振り"],
        "ぷんかん": ["分間"],
        "ぺーじ": ["ページ", "頁"],   // 3ページ を先に(3980)
        // 把(2把/1把/3把。ユーザ指定 3999)。数字の後だけ。かなの数詞は いっぱ/はっぱ 等の促音の形だけ許可リストで足す
        // (に+は は助詞 には とぶつかる)。数字+は(1は/2は)は助詞の は なので 把 を出さない(4074、ユーザ指定)。1把 は いちわ で出る
        "ぱ": ["把"],
        "ば": ["把"],
        "ま": ["間"],
        "まき": ["巻", "卷"],
        "まわり": ["回り", "廻り"],
        "むね": ["棟"],
        "めい": ["名"],
        "めん": ["面"],
        // 米 はメートルの古い当て字。メートル を先に(ユーザ指定 3576)
        "めーとる": ["メートル", "米"],
        "もう": ["毛"],
        "もく": ["目"],
        "もんめ": ["匁"],
        "よう": ["葉"],
        // 2要素認証/3要素(ユーザ報告 2026-10-03)。よう(葉)の前方一致より長いので先に当たり、2葉祖認証 を作らない(3324)
        "ようそ": ["要素"],
        "より": ["寄り"],
        "り": ["里"],
        "りょう": ["両", "輌", "輛"],
        "りん": ["厘"],
        "れん": ["連"],
        "ろり": ["露里"],
        "わけ": ["分", "分け"],
        "わり": ["割", "割り"],
        // 助数詞の供給漏れ(ユーザ指摘 2814: 魚の 2尾 等)。数字直後の監査で表層が 4 位以下 or 無かったもの
        "び": ["尾"],
        "わ": ["羽", "話", "把"],
        "はい": ["敗"],
        "せい": ["世"],
        "つう": ["通"],
        "ふう": ["封"],
        "びん": ["便"],
        "ぜん": ["膳"],
        "ふく": ["服", "幅"],
        "く": ["区", "句"],  // 区 を先に(9+く が 句、区 の順だった。4136、ユーザ指定)
        "はち": ["鉢"],
        "じゅん": ["巡"],
        "るい": ["塁"],
        "あんだ": ["安打"],
        "じげん": ["次元", "時限"],
        "ご": ["語"],
        "じ": ["字"],
        "かいせん": ["回戦"],
        "さいじ": ["歳児"],
        "ぐらむ": ["グラム"],
        "せんち": ["センチ"],
        // 9+いんち が 位んち(位+口語の んち)だった(ユーザ報告 3574)
        "いんち": ["インチ"],
        // 単位の供給漏れ(ユーザ指定 3575)
        "みり": ["ミリ"],
        "きろ": ["キロ"],
        "ふぃーと": ["フィート"],
        "やーど": ["ヤード"],
        "まいる": ["マイル"],
        "ぽんど": ["ポンド"],
        "りっとる": ["リットル"]
        // 〜目 の序数はここに載せない: め/目 の先後はコンテナー設定(applyMeSuffixPreferences)が決めるため、
        // 目形だけを前置すると設定を無視する。助数詞本表に基底(かい/まい 等)があれば 回目/回め が設定順で先頭に補生成される
    ]

    // 助数詞として使うが numericCounterSuffixCandidatesByReading には入れられない表層。
    // あの表は ordinalMeStemTailCharacters(『〜め/〜目』の序数判定ゲート)にも流れるため、
    // 片 を入れると 片目/跡目 等の一般名詞を序数と誤判定してしまう(定義コメント参照)。
    // 使いどころは2つ: (a) 数字確定後に助数詞だけを打つ形の供給(6+ぺん→片。連濁収穫
    // フィルタで落ちる分の復活。2469)、(b) 数詞複合の照合(ろっぺん→6片/六片。2474)。
    static let supplementalCounterSurfacesByReading: [String: [String]] = [
        "ぺん": ["片"],
        "へん": ["片"],
        // 同じ構造で落ちていた助数詞の促音便・連濁読み(6ぽん/3ぼん/6ぴき/3びき/6ぷん/
        // 6ぱつ/6ぱい)。数詞込みの読み(ろっぽん/いっぴき)は数詞合成の別経路で出るが、
        // 数字を確定してから助数詞だけ打つ形では供給が無かった(2471)
        "ぽん": ["本"],
        "ぼん": ["本"],
        "ぴき": ["匹"],
        "びき": ["匹"],
        "ぷん": ["分"],
        "ぱつ": ["発"],
        "ぱい": ["杯"]
    ]

    // 数詞複合の照合に使う助数詞表層(本表 + 上の補助表)。
    static func numericCompoundCounterSurfaces(for reading: String) -> [String]? {
        let base = numericCounterSuffixCandidatesByReading[reading]
        let supplemental = supplementalCounterSurfacesByReading[reading]
        switch (base, supplemental) {
        case (nil, nil):
            return nil
        case let (base?, nil):
            return base
        case let (nil, supplemental?):
            return supplemental
        case let (base?, supplemental?):
            return base + supplemental.filter { !base.contains($0) }
        }
    }

    // 2 つの表はどちらも固定なので 1 回だけ作る(呼ぶたびに集合を作り直していて、連文節の 2.5% を占めた。3828)
    static let numericCompoundCounterReadings: Set<String> = Set(numericCounterSuffixCandidatesByReading.keys)
        .union(supplementalCounterSurfacesByReading.keys)

    // かなの数詞の後ろでも組む単位(にひゃくじゅうごきろ→215キロ、ごじゅっきろ→50キロ、ひゃくごじゅうめーとる→150メートル。4218)。
    // きろ/めーとる などは数字の直後だけの表にあり、かなの数詞からは 二百十後キロ/十輝露/百五中メートル だった。パーセント/ドル は表に無く、
    // にじゅっぱーせんと が にジュッパー遷都 だった。カタカナの単位は読みが普通の語とぶつからないので、1 つの数詞(さんきろ→3キロ)からも組む。
    // 本表(numericCounterSuffixCandidatesByReading)に足すと 何N/第N/序数の判定にも流れるので、数+単位 を作る所だけで引く。
    // とん/めが/ぎが は入れない(ごとん は音、にめがない は 目がない)
    static let kanaNumeralUnitSurfacesByReading: [(reading: String, surfaces: [String])] = [
        ("きろめーとる", ["キロメートル"]), ("せんちめーとる", ["センチメートル"]), ("みりめーとる", ["ミリメートル"]),
        ("きろぐらむ", ["キログラム"]), ("みりりっとる", ["ミリリットル"]), ("きろかろりー", ["キロカロリー"]),
        ("きろ", ["キロ"]), ("めーとる", ["メートル"]), ("せんち", ["センチ"]), ("みり", ["ミリ"]), ("ぐらむ", ["グラム"]),
        ("りっとる", ["リットル"]), ("ぺーじ", ["ページ"]), ("いんち", ["インチ"]), ("まいる", ["マイル"]), ("ふぃーと", ["フィート"]),
        ("やーど", ["ヤード"]), ("ぽんど", ["ポンド"]), ("ぱーせんと", ["パーセント"]), ("どる", ["ドル"]), ("ゆーろ", ["ユーロ"]),
        ("かろりー", ["カロリー"]),
        // 階建て(にじゅうかいだて が 20回+盾、じゅっかいだて が 述懐+盾、さんがいだて が 酸が井立 だった)。読みがほかの語とぶつからない
        ("かいだて", ["階建て"]), ("がいだて", ["階建て"])
    ]
    // 2 つ以上の数詞からなる数(じゅうご/にじゅうご/ひゃくにじゅう)の後ろでだけ組む助数詞(じゅうごばん→15番 が 獣語版、
    // にじゅうごめい→25名 が 二重五明、じゅうごど→15度 が 獣語度 だった。4218)。どれも数字の直後だけの表にある短い助数詞で、
    // 1 つの数詞(さんばん/さんめい/じゅうど)からは今までどおり組まない(三番/山名/重度 などの語とぶつかる)。
    // かい は本表の 回 の後ろに 階 を足す。数詞と同じ読みの助数詞(はち=鉢、きゅう=級、じゅう=重、せん=銭)は入れない(にじゅうはち が 20鉢 になる)
    static let compoundNumeralCounterSurfacesByReading: [(reading: String, surfaces: [String])] = [
        ("ばん", ["番"]), ("めい", ["名"]), ("ど", ["度"]), ("てん", ["点"]), ("かい", ["階"]), ("だん", ["段"]),
        ("ぎょう", ["行"]), ("きょく", ["曲"]), ("しゅうねん", ["周年"])
    ]
    // 数詞の読みの頭になる字(いち/に/さん/よん/ご/ろく/なな/はち/きゅう/し/く と、じゅう/ひゃく/せん)。ぜん/びゃく/ぴゃく は数字の後ろにしか来ない
    static let numeralLeadingCharacters: Set<Character> = ["い", "に", "さ", "よ", "ご", "ろ", "な", "は", "き", "し", "く", "じ", "ひ", "せ"]
    // 数詞の数(215=に/ひゃく/じゅう/ご の 4 つ、25=3 つ、15/20/110=2 つ、5/10/100=1 つ)
    static func numeralTokenCount(_ value: Int) -> Int {
        var count = 0
        var rest = value
        for unit in [1000, 100, 10] {
            let digit = rest / unit
            if digit > 0 {
                count += digit > 1 ? 2 : 1
            }
            rest %= unit
        }
        return count + (rest > 0 ? 1 : 0)
    }
    // 読みが 数+単位、2 つ以上の数詞の数+助数詞 なら (数, 後ろの表記)
    static func kanaNumeralExtendedCompositions(for body: String) -> [(value: Int, tail: String)] {
        // 数詞で始まらない読みは先に外す(連文節の格子の全区間で呼ばれる)
        guard let first = body.first, numeralLeadingCharacters.contains(first) else {
            return []
        }
        var results: [(value: Int, tail: String)] = []
        for (counterReading, surfaces) in kanaNumeralUnitSurfacesByReading
        where body.count > counterReading.count && body.hasSuffix(counterReading) {
            let numberReading = String(body.dropLast(counterReading.count))
            guard numberReading != "し", numberReading != "く", let value = japaneseNumberReadingValue(numberReading) else {
                continue
            }
            results.append(contentsOf: surfaces.map { (value, $0) })
            break
        }
        for (counterReading, surfaces) in compoundNumeralCounterSurfacesByReading
        where body.count > counterReading.count && body.hasSuffix(counterReading) {
            let numberReading = String(body.dropLast(counterReading.count))
            guard let value = japaneseNumberReadingValue(numberReading), numeralTokenCount(value) >= 2 else {
                continue
            }
            results.append(contentsOf: surfaces.map { (value, $0) })
        }
        return results
    }
    // 万・億 の数+助数詞(いちまんぼん→1万本/一万本、いちまんにせんぼん→1万2000本、じゅうおくえん→10億円。4221、ユーザ報告)。
    // japaneseNumberReadingValue は 9999 までで、一万本 は出るのに 1万本 が無かった(1億円/10億円/5万人 も同じ)。
    // 万・億 は字のまま残す(10000本 にはしない)。数だけの読み(いちまん)は組まない
    static let largeUnitNumeralMarkers: [(reading: String, surface: String)] = [("おく", "億"), ("まん", "万")]
    // 普通の語とぶつかる読み(ご満足/ご満悦/ごまんと)
    static let largeUnitNumeralExcludedPrefixes: [String] = ["ごまんぞく", "ごまんえつ", "ごまんと"]
    // 1 字の助数詞は助詞や語尾(いちまんと/いちまんか)と紛れるので、この読みだけ
    static let largeUnitSingleCharacterCounterReadings: Set<String> = ["こ", "ほ", "ぽ"]
    static func largeUnitNumeralCompositions(for body: String) -> [(arabic: String, kanji: String)] {
        // 数詞で始まらない読み・万/億 の無い読みは先に外す(連文節の格子の全区間で呼ばれる)
        guard let first = body.first, numeralLeadingCharacters.contains(first), body.count >= 4,
            body.contains("まん") || body.contains("おく"),
            !largeUnitNumeralExcludedPrefixes.contains(where: { body.hasPrefix($0) }) else {
            return []
        }
        var results: [(arabic: String, kanji: String)] = []
        for length in 1..<(body.count - 2) {
            let counterReading = String(body.suffix(length))
            // 円札 は漢数字の通称(一万円札)のまま
            guard counterReading != "えんさつ",
                length >= 2 || largeUnitSingleCharacterCounterReadings.contains(counterReading) else {
                continue
            }
            let surfaces = (digitBoostCounterSurfaces(for: counterReading) ?? [])
                + (kanaNumeralUnitSurfacesByReading.first(where: { $0.reading == counterReading })?.surfaces ?? [])
            guard !surfaces.isEmpty else { continue }
            let numberReading = String(body.dropLast(length))
            guard let number = largeUnitNumber(for: numberReading) else { continue }
            var seen = Set<String>()
            for surface in surfaces where seen.insert(surface).inserted {
                guard isKanaNumeralCounterVoicingAllowed(numberReading: numberReading, counterReading: counterReading, counterSurface: surface) else {
                    continue
                }
                results.append((number.arabic + surface, number.kanji + surface))
            }
        }
        return results
    }
    // 万・億 を含む数の読み(いちまんにせん)の 2 つの表記(1万2000/一万二千)。含まない・数として読めないなら nil
    static func largeUnitNumber(for reading: String) -> (arabic: String, kanji: String)? {
        var rest = Substring(reading)
        var arabic = ""
        var kanji = ""
        for (marker, surface) in largeUnitNumeralMarkers {
            guard let range = rest.range(of: marker) else { continue }
            let head = String(rest[..<range.lowerBound])
            guard head != "し", head != "く", let value = japaneseNumberReadingValue(head) else {
                return nil
            }
            arabic += "\(value)\(surface)"
            kanji += kanjiNumeralString(value) + surface
            rest = rest[range.upperBound...]
        }
        guard !arabic.isEmpty else {
            return nil
        }
        if !rest.isEmpty {
            let tail = String(rest)
            guard tail != "し", tail != "く", let value = japaneseNumberReadingValue(tail) else {
                return nil
            }
            arabic += String(value)
            kanji += kanjiNumeralString(value)
        }
        return (arabic, kanji)
    }

    // 助数詞の無い数(3 つ以上の数詞。にじゅうご→二十五、にひゃくじゅうご→二百十五、せんきゅうひゃく→千九百)の漢数字(4218)。
    // にじゅうご が 二重後、ひゃくにじゅう が 百二重、せんきゅうひゃく が 線きゅうひゃく だった(さんじゅうご は 三十+五 で元から 三十五)。
    // 数だけの語は X.14 の組にしない(二十/十五 と同じく漢数字。4120 のユーザ指摘: にじゅうなな は 二十七)。2 つの数詞
    // (じゅうご/にじゅう/ひゃくじゅう)は辞書の語(十五/二十/二重/百獣/始終)に任せる。し(4)/く(9)で終わる読みも作らない(さんじゅうし=三銃士、にじゅうく=二重苦)
    static func bareKanaNumeralKanji(for reading: String) -> String? {
        guard reading.count >= 4, let first = reading.first, numeralLeadingCharacters.contains(first), !reading.hasSuffix("っ"),
            let value = japaneseNumberReadingValue(reading), numeralTokenCount(value) >= 3,
            !(value % 10 == 4 && reading.hasSuffix("し")), !(value % 10 == 9 && reading.hasSuffix("く")) else {
            return nil
        }
        return kanjiNumeralString(value)
    }
    // 読みの先頭から数詞の読み(に/ひゃく/じゅう…)が何字続くか。1 区間の上限(12 字)を超える数(せんきゅうひゃくはちじゅうねん)を
    // 連文節の格子に立てる前の足切りに使う(4218)
    static let numeralTokenReadingCharacters: [[Character]] = {
        var seen = Set<String>()
        let readings = arabicPlaceDigitReadings.map(\.reading) + arabicUnitDigitReadings.map(\.reading) + arabicPlaceMarkers.flatMap(\.markers)
        return readings.filter { seen.insert($0).inserted }.sorted { $0.count > $1.count }.map(Array.init)
    }()
    static func numeralTokenPrefixLength(_ chars: [Character], from start: Int) -> Int {
        var position = start
        while position < chars.count {
            guard let token = numeralTokenReadingCharacters.first(where: { token in
                position + token.count <= chars.count && !token.indices.contains(where: { chars[position + $0] != token[$0] })
            }) else {
                break
            }
            position += token.count
        }
        return position - start
    }
    // 長い数の区間で、数詞の後ろに続く助数詞・単位の読みの長さの上限(きろめーとる/せんちめーとる の 6〜7 字まで)
    static let longNumeralSpanCounterMaxReadingCount = 7

    // 第 が付くときだけ使う助数詞(第3章/第2話/第1部 等。ユーザ報告 3342: だいさんしょう→台参照)。
    // 本表に置くと 3しょう→3章 や 何章/数章 以外の合成(さんわ→3話 等)に波及するので、序数接頭のときに限る
    static let ordinalPrefixCounterSurfacesByReading: [String: [String]] = [
        "しょう": ["章"], "わ": ["話"], "ぶ": ["部"], "かん": ["巻"], "じょう": ["条"], "せつ": ["節"],
        "こう": ["項"], "はん": ["版"], "ぱん": ["版"], "き": ["期"], "だん": ["弾", "段"], "い": ["位"],
        "まく": ["幕"], "しゅう": ["集", "週"], "へん": ["編"], "しゅ": ["種"]
    ]

    // 助数詞ではないが、数字の直後では先頭に来るべき語(ユーザー指定 3185)。
    // 1かいそう→1階層(既定では 回想 が先頭)。助数詞の表に入れると 第1階層/何階層 の複合生成に
    // 波及するので別表にする
    // 数量+中(10件中/10本中)の 中 の読み(4126)
    static let digitContextCounterAmongSuffix = "ちゅう"
    // 数量+後(1年後)の直後に付く助詞(1年後に/3日後には)。この組だけ かなのまま足す
    static let counterAfterParticleTails: Set<String> = [
        "に", "は", "も", "の", "で", "と", "が", "を", "から", "まで", "より", "には", "でも", "とは", "にも", "では", "には",
    ]

    static let digitContextPreferredSurfacesByReading: [String: [String]] = [
        "かいそう": ["階層"],
        // 2+どあ は 2ドア(車の扉の数。2度あだ だった。小説の検査 4210)
        "どあ": ["ドア"], "どあだ": ["ドアだ"], "どあの": ["ドアの"],
        // 5+のうち は 5のうち3 の のうち(農地 が先頭だった。4169 の確認中に見つけた、ユーザ指示で直す)
        "のうち": ["のうち", "の内"],
        // 100+だけん は 打鍵(100駄犬 だった。数える単位として使う。ユーザ指定 3859)
        "だけん": ["打鍵"],
        // 8+じかいてん は 時開店(次かいてん/字かいてん が先頭だった。助数詞 次/字+かな末尾 の合成が前に出ていた)。
        // 時刻の直後の かいてん/へいてん は店の話(ユーザ指定 3841)
        "じかいてん": ["時開店"],
        "じはんかいてん": ["時半開店"],
        "じへいてん": ["時閉店"],
        "じはんへいてん": ["時半閉店"],
        // 8+じかいし は 時開始(次回し が先頭だった)。時刻の直後の かいし/しゅうりょう は予定の話(ユーザ指定 3842)
        "じかいし": ["時開始"],
        // 400+じいない は 字以内(次いない が先頭だった。助数詞 次+かな末尾 の合成が前に出ていた。4240)
        "じいない": ["字以内", "時以内"],
        "じはんかいし": ["時半開始"],
        "じしゅうりょう": ["時終了"],
        "じはんしゅうりょう": ["時半終了"],
        // 2かいから は 階から(ユーザ指定 3537)。seed かいから(回から/会から/貝殻)が助数詞+かな末尾の合成を止めるので
        // 数字文脈ではここで前置する(seed にも 階から を足して候補自体を供給)
        "かいから": ["階から", "回から"],
        // 1+まんかい は 万回(満開 だった)、3+めいじょう は 芽以上(名城 だった。一括検査 3801 の確認表、ユーザ指定 3804)
        "まんかい": ["万回"],
        "めいじょう": ["芽以上"],
        // 3+ぶんの(1)は 分の(文の だった)、3+げんしゅ は 原種(元首 だった。台木の3原種)。数字の直後に 文の/元首 はまず来ない
        // (一括検査 3801 の確認表、ユーザ指定 3806)
        "ぶんの": ["分の"],
        "げんしゅ": ["原種"],
        // 2+きあつ(いじょう)は 気圧(機+あつ… の 2機圧以上 だった。機圧 という語は無い。3809、ユーザ指摘)
        "きあつ": ["気圧"],
        // 数+ごう+弱/強 は量の 合(約1合弱 が 1号弱 だった。号 に 弱/強 は付かない。3815、ユーザ指摘)
        "ごうじゃく": ["合弱"], "ごうきょう": ["合強"],
        // 数の直後の を+しめ は 占め(約2割を占めています/3分の2を占め が 閉め/染め/しめ だった。数量を 閉める/締める はまず無い。
        // 3809、ユーザ指摘)。2割を… のように助数詞が前に付く読みは、助数詞ごと変換した形を使う(下の合成)
        "をしめ": ["を占め"],
        "をしめる": ["を占める"],
        "をしめて": ["を占めて"],
        "をしめた": ["を占めた"],
        "をしめます": ["を占めます"],
        // 3+つのうち は つのうち、つの内 の順(連文節は つの家 を 2 番めに置く。ユーザ指定 3640)
        "つのうち": ["つのうち", "つの内"],
        // 数量+後(1年後/2週間後/3か月後/5日後/2時間後/10分後/30秒後。ユーザ報告 3589)。1ねんご が 年呉、2しゅうかんご が
        // 周かんご になっていた。助数詞の表に ねんご を足すと 年ごとに(ねんご+とに)のような ごと 系の合成が 年後とに になり、
        // 序数の語幹の字(後)も増えるので、数字直後の別表にする。か月は表記の設定(か/カ/ヶ/ヵ/箇)の順に合わせる
        "ねんご": ["年後"],
        "しゅうかんご": ["週間後"],
        "かげつご": ["か月後", "カ月後", "ヶ月後", "ヵ月後", "箇月後"],
        "にちご": ["日後"],
        "じかんご": ["時間後"],
        "ふんご": ["分後"],
        "ぷんご": ["分後"],
        "びょうご": ["秒後"],
        // 数量+前(1年前/2週間前/3か月前)と 数量+ごと(1年ごと/3か月ごとに。3590)。〜前 は助詞が付くと 年まえに のように前がかなのまま、
        // 〜ごと は 年呉とに になっていた。接尾の 毎 はかなの ごと(行なう の流儀と同じく、毎回・毎日は対象外)
        "ねんまえ": ["年前"],
        "しゅうかんまえ": ["週間前"],
        "かげつまえ": ["か月前", "カ月前", "ヶ月前", "ヵ月前", "箇月前"],
        "にちまえ": ["日前"],
        "じかんまえ": ["時間前"],
        "ふんまえ": ["分前"],
        "ぷんまえ": ["分前"],
        "びょうまえ": ["秒前"],
        "ねんごと": ["年ごと"],
        "しゅうかんごと": ["週間ごと"],
        "かげつごと": ["か月ごと", "カ月ごと", "ヶ月ごと", "ヵ月ごと", "箇月ごと"],
        "にちごと": ["日ごと"],
        "じかんごと": ["時間ごと"],
        "ふんごと": ["分ごと"],
        "ぷんごと": ["分ごと"],
        "びょうごと": ["秒ごと"],
        "かいごと": ["回ごと"]
    ]

    // 数の単位(十/百/千/万/億/兆)の読み。数字の直後の まんぼん/せんえん/おくえん は 単位+助数詞(3万本/5千円/1億円)として
    // 組む(ユーザ指定 3492)。以前は 万 が助数詞の表に無く、ま+んぼん(間んぼん)や マンボン の合成ばかりだった
    static let numeralUnitSurfacesByReading: [String: String] = [
        "じゅう": "十", "ひゃく": "百", "びゃく": "百", "ぴゃく": "百", "せん": "千", "ぜん": "千",
        "まん": "万", "おく": "億", "ちょう": "兆"
    ]

    // 読みの先頭から単位の読みを剥がし(せんまん→千万)、残りが助数詞の読み(ぼん/えん/にん。助詞 1 字が付いた
    // ぼんの/えんを も可)なら 単位+助数詞(+助詞)を、残りが空なら単位だけを返す。単位で始まらない読み、残りが助数詞でない
    // 読み(せんち/まんげつ 等)は nil
    static func numeralUnitCompositions(for reading: String) -> [String]? {
        var rest = Substring(reading)
        var units = ""
        while let (unitReading, unitSurface) = numeralUnitSurfacesByReading.first(where: { rest.hasPrefix($0.key) }) {
            rest = rest.dropFirst(unitReading.count)
            units += unitSurface
        }
        guard !units.isEmpty else {
            return nil
        }
        if rest.isEmpty {
            // 単位だけの読みは 万/億/兆(3万/1億 と書く)に限る。十/百/千 は 30/300/3000 と書くので組まず、
            // 3+ぜん は従来どおり助数詞の 膳 が先頭(回帰テスト testRegressionRealLMCounterGapsAndHitoInai)
            return units.last.map { "万億兆".contains($0) } == true ? [units] : nil
        }
        if let counterSurfaces = digitBoostCounterSurfaces(for: String(rest)) {
            return counterSurfaces.map { units + $0 }
        }
        if rest.count >= 2, let particle = rest.last, "のにをがはもでとへ".contains(particle),
            let counterSurfaces = digitBoostCounterSurfaces(for: String(rest.dropLast())) {
            return counterSurfaces.map { units + $0 + String(particle) }
        }
        return nil
    }

    // ラテン文字の直後で先頭に来るべき語(ユーザー指定 3390)。A確定→がた→A型(既定は がた/ガタ/方/型 の順で 型 が出なかった)
    static let latinContextPreferredSurfacesByReading: [String: [String]] = [
        "がた": ["型"]
    ]

    public static func latinContextPreferredCandidates(
        _ candidates: [String],
        reading: String,
        precedingCharacter: Character?
    ) -> [String] {
        guard let precedingCharacter, precedingCharacter.isASCII, precedingCharacter.isLetter,
            let preferred = latinContextPreferredSurfacesByReading[reading] else {
            return candidates
        }
        return preferred + candidates.filter { !preferred.contains($0) }
    }

    // 数字の直後の助数詞のうち、序数の 〜め(段め/個め)として X.13 に従わせる読み(3840)
    static let digitContextOrdinalMeCounterReadings: Set<String> = ["だんめ", "こめ"]

    static func digitBoostCounterSurfaces(for reading: String) -> [String]? {
        let base = numericCounterSuffixCandidatesByReading[reading]
        let extra = digitContextAdditionalCounterSurfacesByReading[reading]
        switch (base, extra) {
        case (nil, nil):
            return nil
        case let (base?, nil):
            return base
        case let (nil, extra?):
            return extra
        case let (base?, extra?):
            return base + extra
        }
    }

    // tailConversion: 助数詞+かな末尾の合成供給時に、末尾を変換して漢字形も併せて
    // 供給するためのフック(2確定→じしけん→次試験。static のため呼び出し側が
    // converter.candidates を閉じ込めて渡す。2645)
    // 数字文脈の助数詞合成で、助数詞の後ろの読み(しけん→試験、まえの→前の)を変換する(提示層の tailConversion 用)。
    // 4 かな以上は連文節の最良(もおしたことない→も押したことない、2700)。短い末尾は単文節だが、末尾が助詞なら
    // 助詞を残した形を優先する(まえの の先頭は姓 前野(rank0)で 年前野 を作ってしまう。2820)
    static let counterTailParticleCharacters: Set<Character> = Set("のにでをがはもとへ")
    // 助数詞+末尾の変換形で、漢字の語の後ろに付いてよい付属語(1杯+分です。3815)
    static let counterTailFunctionWordSuffixes: [String] = [
        "です", "でした", "だ", "だった", "の", "に", "を", "が", "は", "も", "で", "と", "まで", "から", "ほど", "くらい", "ぐらい"
    ]
    // 数字直後の合成を止める「常用の語」の判定(語 LM の値段がこの値以下。世紀 4000 台/以上 3000 台/木曜日 6000 前後)
    static let counterBlockingCommonWordMaxUnigram = 6500
    public func isCommonWordForCounterBlock(_ surface: String) -> Bool {
        (store.wordLMUnigramCosts(for: [surface])[surface] ?? Int.max) <= Self.counterBlockingCommonWordMaxUnigram
    }

    // 結果を読みごとに覚えておく(3845)。数字の直後の候補を組み立てるとき、画面側(main)がここで変換そのものを
    // 最大 2 回やり直していて、仕上げが 18〜59ms かかる束があった(実機の計測)。変換のキューが同じ問い合わせを先に
    // 済ませておけば、main は覚えた結果を引くだけで済む。候補のキャッシュと同じ時に捨てる(invalidateCandidateCache)
    public func counterTailConversion(_ tail: String) -> String? {
        if let cached = withStateLock({ counterTailConversionCache[tail] }) {
            return cached
        }
        let converted = computeCounterTailConversion(tail)
        withStateLock {
            if counterTailConversionCache.count >= 64 {
                counterTailConversionCache.removeAll(keepingCapacity: true)
            }
            counterTailConversionCache[tail] = .some(converted)
        }
        return converted
    }

    // 数字の直後の 助数詞+動詞(1+かいいこう→1回行こう、1+かいいく→1回行く。4214、ユーザ報告)の、動詞の活用形。
    // 末尾の変換形(counterTailConversion)は先頭の 1 つだけで、合成に使うのは全部漢字の形に絞っている(いこう は 以降。
    // 分+いき の 分行き を作らないため)ので、回行こう が候補に無かった。こちらは末尾の候補から、よく使う動詞の
    // 漢字 1 字+送り仮名 の形だけを 1 つ返す(送り仮名は読みの末尾と同じこと。勢い/幾つ のような語は字で外れる)
    static let counterVerbTailStemCharacters: Set<Character> = Set(
        "行来見会食飲買言聞読書乗使寝泊通走歩遊勝負撮打持待作休呼試続回出入帰落起押引送届受払当鳴吸泣笑転倒飛着売住働泳登降釣焼洗切貼塗訪観聴歌踊弾投抜追逃探取置付開閉始終変替選決頼"
    )
    public func counterVerbTailConversion(_ tail: String) -> String? {
        let cacheKey = "動:" + tail
        if let cached = withStateLock({ counterTailConversionCache[cacheKey] }) {
            return cached
        }
        let converted = computeCounterVerbTailConversion(tail)
        withStateLock {
            if counterTailConversionCache.count >= 64 {
                counterTailConversionCache.removeAll(keepingCapacity: true)
            }
            counterTailConversionCache[cacheKey] = .some(converted)
        }
        return converted
    }

    private func computeCounterVerbTailConversion(_ tail: String) -> String? {
        guard tail.count >= 2, tail.count <= 8 else {
            return nil
        }
        return candidates(for: tail, limit: 8, systemCandidateMode: .surface).first { candidate in
            guard candidate != tail, let stem = candidate.first, Self.counterVerbTailStemCharacters.contains(stem) else {
                return false
            }
            let okurigana = candidate.dropFirst()
            return !okurigana.isEmpty && okurigana.allSatisfy { ("ぁ"..."ゖ").contains($0) } && tail.hasSuffix(String(okurigana))
        }
    }

    private func computeCounterTailConversion(_ tail: String) -> String? {
        // 助詞で始まる長い末尾(をきそい)は、助詞の後ろだけを変換して助詞を付け直す(3806)。助詞ごと連文節に掛けると、
        // 文頭の助詞として割られた形(を機沿い)が返り、2+いをきそい が 位を機沿い だった
        // 次の字が ん・小書き・長音 なら先頭の 1 字は助詞ではない(にんていです=認定です。に+んていです と見て 年にんて胃です
        // だった。2011+ねんにんていです。3810、ユーザ報告)
        // 数量+のうち(4島のうちのひとつ)の うち は範囲でかな。家 にしない(4頭の家のひとつ だった。3815、ユーザ報告)
        // 数量+なの/なん(10年なの/3回なんだ)の な は断定で、かなのまま。名の/何 にしない(10+ねんなの が 年名の だった。
        // なの の候補から の で終わる 名の を拾っていた。3869、ユーザ報告)。長い末尾(なのです)は連文節がかなで返す
        // 数量+だそう(です) の だ は断定の伝聞で、かなのまま(4196+だそうです が 駄そうです だった。4201、ユーザ指定)
        if tail.hasPrefix("だそう") {
            return tail
        }
        if tail.count <= 3, tail.hasPrefix("なの") || tail.hasPrefix("なん") {
            return tail
        }
        if tail.hasPrefix("のうち") {
            let rest = String(tail.dropFirst(3))
            if rest.isEmpty {
                return "のうち"
            }
            let converted = multiClauseCandidates(for: rest, systemCandidateMode: .surface, minReadingCountOverride: 2).first
                ?? candidates(for: rest, limit: 6, systemCandidateMode: .surface).first
            return "のうち" + (converted ?? rest)
        }
        // 3 字の末尾(のさと)も同じ(5つ+のさと が 乃さと だった。の を 1 字の漢字 乃 にした合成。3815、ユーザ報告)
        if tail.count >= 3, let particle = tail.first, Self.counterTailParticleCharacters.contains(particle),
            !"んぁぃぅぇぉゃゅょゎっー".contains(tail[tail.index(after: tail.startIndex)]) {
            let rest = String(tail.dropFirst())
            // 短い活用形(きそい=競い)は単文節に無いことがあるので、連文節を短い読みでも試す
            let converted = multiClauseCandidates(for: rest, systemCandidateMode: .surface, minReadingCountOverride: 2).first
                ?? candidates(for: rest, limit: 6, systemCandidateMode: .surface).first
            // 変換の先頭がカタカナだけ(まま→ママ)で、かな の形が辞書の語なら かな のまま(9+けんのまま が 件のママ だった。4117、
            // ユーザ報告)。カタカナの語しか無い読み(2+いはせれさ=位はセレサ。3810)は変換した形のまま
            if let converted, converted != rest {
                let isKatakanaOnly = converted.allSatisfy({ ("ァ"..."ヺ").contains($0) || $0 == "ー" })
                if isKatakanaOnly, store.wordCosts(for: rest)[rest] != nil {
                    return String(particle) + rest
                }
                return String(particle) + converted
            }
        }
        if tail.count >= 4, let multi = multiClauseCandidates(for: tail, systemCandidateMode: .surface).first {
            return multi
        }
        let singles = candidates(for: tail, limit: 6, systemCandidateMode: .surface)
        // 付属語で始まる末尾(だと/だね/ですか)で、変換の先頭がかなそのものなら、かなのまま(8+さいだと が 歳打と だった。
        // 下の「末尾が助詞の漢字の候補」が だと の候補の 打と を拾っていた。4092、ユーザ報告)
        if singles.first == tail, Self.counterTailFunctionWordSuffixes.contains(where: { tail.hasPrefix($0) }) {
            return tail
        }
        if tail.count >= 2, let particle = tail.last, Self.counterTailParticleCharacters.contains(particle),
            let kept = singles.first(where: { $0.last == particle && $0 != tail }) {
            return kept
        }
        return singles.first
    }

    public static func digitContextCounterBoostedCandidates(
        _ candidates: [String],
        reading: String,
        precedingCharacter: Character?,
        suppressedCandidates: Set<String> = [],
        ordinalMeKanaFirst: Bool = false,
        tailConversion: ((String) -> String?)? = nil,
        // 語が常用か(語 LM の値段が低いか)。読み全体の本来の語より 助数詞+かな の合成を前に出さない判定に使う(3807)
        isCommonWord: ((String) -> Bool)? = nil,
        // 助数詞の後ろの動詞の活用形(counterVerbTailConversion。渡したときだけ 回行こう/回行く の形を足す。4214)
        verbTailConversion: ((String) -> String?)? = nil
    ) -> [String] {
        var boosted = digitContextCounterBoostedCandidatesBody(
            candidates, reading: reading, precedingCharacter: precedingCharacter, suppressedCandidates: suppressedCandidates,
            ordinalMeKanaFirst: ordinalMeKanaFirst, tailConversion: tailConversion, isCommonWord: isCommonWord,
            verbTailConversion: verbTailConversion
        )
        if let precedingCharacter, isCounterBoostDigit(precedingCharacter) {
            boosted = digitContextToCounterOrdered(boosted, reading: reading, suppressedCandidates: suppressedCandidates)
            boosted = digitContextHourOrdered(boosted, reading: reading, suppressedCandidates: suppressedCandidates)
            boosted = digitContextElapsedTatsuOrdered(boosted, suppressedCandidates: suppressedCandidates)
        }
        // X.13 が『ひらがなが先』のとき、数字の直後の 助数詞+目+かな(4+かいめに の 回目に)も め の形を先に(3982、ユーザ報告)。
        // 読みが め で終わる形(回目/回め)は単文節の段で並んでいるので、め を含みそれで終わらない読みだけ
        guard ordinalMeKanaFirst, let precedingCharacter, isCounterBoostDigit(precedingCharacter),
            reading.contains("め"), !reading.hasSuffix("め") else {
            return boosted
        }
        return applyOrdinalMeKanaFirst(to: boosted, digitPrefixed: true)
    }

    // 数字の直後の 期間の助数詞+が/も/は/か+たつ は 経つ(5+ねんがたった が 年が立った だった。4248、ユーザ指定)。この段は
    // 助数詞+末尾の変換(がたった→が立った)を先頭に足すので、連文節が 年が経った を先頭にしていても 立った が前に出ていた。
    // 助詞なしの 5+ねんたった は連文節の 年経った がそのまま先頭。先頭が 期間の助数詞+(助詞)+立… のときだけ 経 の形を前に置く
    static func digitContextElapsedTatsuOrdered(_ candidates: [String], suppressedCandidates: Set<String>) -> [String] {
        guard let top = candidates.first,
            let counter = multiClauseDurationCounterBareSurfaces.filter({ top.hasPrefix($0) }).max(by: { $0.count < $1.count }) else {
            return candidates
        }
        var rest = top.dropFirst(counter.count)
        var particle = ""
        if let first = rest.first, "がもはか".contains(first) {
            particle = String(first)
            rest = rest.dropFirst()
        }
        guard rest.first == "立", let next = rest.dropFirst().first, "っつちてた".contains(next) else {
            return candidates
        }
        let elapsed = counter + particle + "経" + rest.dropFirst()
        guard !suppressedCandidates.contains(elapsed) else { return candidates }
        return [elapsed] + candidates.filter { $0 != elapsed }
    }

    // 数字の直後の と(4069、ユーザ指定)。2と3と4を が 2斗3斗4を になっていたので、と だけなら かな の と を先頭、斗 を 2 番めに。
    // 斗 は酒などの液体や米を量る単位なので、後ろに の+液体・米 の語が続くとき(2+とのさけ/2+とのこめ)だけ 斗の… を先頭に作る
    static let digitContextToCounterLiquidOrRiceReadings: [String] = [
        // 短い読み(す=酢/もち/あわ)は すうじ/もちろん/あわせ の頭と紛れるので入れない
        "さけ", "こめ", "みず", "あぶら", "しょうゆ", "みりん", "むぎ", "まめ", "みそ",
    ]
    static func digitContextToCounterOrdered(_ candidates: [String], reading: String, suppressedCandidates: Set<String>) -> [String] {
        if reading == "と" {
            var list = candidates.filter { $0 != "と" && $0 != "斗" }
            if candidates.contains("斗") || !suppressedCandidates.contains("斗") {
                list.insert("斗", at: 0)
            }
            list.insert("と", at: 0)
            return list
        }
        guard reading.hasPrefix("との"),
            digitContextToCounterLiquidOrRiceReadings.contains(where: { reading.dropFirst(2).hasPrefix($0) }),
            let kanaHead = candidates.first(where: { $0.hasPrefix("との") }) else {
            return candidates
        }
        let counterForm = "斗" + kanaHead.dropFirst()
        guard !suppressedCandidates.contains(counterForm) else {
            return candidates
        }
        return [counterForm] + candidates.filter { $0 != counterForm }
    }

    private static func digitContextCounterBoostedCandidatesBody(
        _ candidates: [String],
        reading: String,
        precedingCharacter: Character?,
        suppressedCandidates: Set<String>,
        ordinalMeKanaFirst: Bool,
        tailConversion: ((String) -> String?)?,
        isCommonWord: ((String) -> Bool)?,
        verbTailConversion: ((String) -> String?)?
    ) -> [String] {
        guard let precedingCharacter,
            isCounterBoostDigit(precedingCharacter) else {
            return candidates
        }
        let present = Set(candidates)
        // 数えの つ(4つ/9つ)は 1 桁の数だけ。数字の最後の字しか分からないので、0 で終わる数(10 以上。3,000+つぼです が
        // 3,000つ戊です だった。3815、ユーザ指摘)では つ を助数詞と見ない。12つ のような 0 で終わらない 2 桁は見分けられない
        let tsuCounterAllowed = precedingCharacter != "0" && precedingCharacter != "０"
        // 数の単位+助数詞(3+まんぼん→万本。定数コメント参照。3492)。組めたら最優先で前置し、下の 助数詞+かな末尾 の
        // 合成(ま+んぼん→間んぼん)は作らない
        let unitCompositions = Self.numeralUnitCompositions(for: reading) ?? []
        var boosted: [String] = unitCompositions.filter { !suppressedCandidates.contains($0) }
        // 数字文脈限定の助数詞供給(定数コメント参照)。抑制済み表層は復活させない。
        boosted += (Self.supplementalCounterSurfacesByReading[reading] ?? [])
            .filter { !present.contains($0) && !suppressedCandidates.contains($0) && !boosted.contains($0) }
        // 助数詞ではないが数字の直後なら先頭に来るべき語(定数コメント参照。3185)
        boosted += (Self.digitContextPreferredSurfacesByReading[reading] ?? [])
            .filter { !boosted.contains($0) && !suppressedCandidates.contains($0) }
        // 序数の つめ(3+つめ)。助詞が付いた形(4+つめにしか。3789)は下で作るが、つめ だけのときは 爪/詰め が先頭だった(4113、ユーザ報告)。
        // X.13(め/目 の先後)に従い、『ひらがなが先』なら つめ、つ目 の順
        // 助詞が付いた形(3+つめは/つめが/つめの)も同じ。爪は/詰めは が先頭だった(読みが 3 字で、下の つ+末尾 の供給は 4 字から。4117、ユーザ報告)
        if reading.hasPrefix("つめ"), tsuCounterAllowed, reading.count <= 4,
            reading.dropFirst(2).allSatisfy({ Self.counterTailParticleCharacters.contains($0) }) {
            let particles = String(reading.dropFirst(2))
            boosted += (ordinalMeKanaFirst ? ["つめ", "つ目"] : ["つ目", "つめ"]).map { $0 + particles }
                .filter { !boosted.contains($0) && !suppressedCandidates.contains($0) }
        }
        // 〜つ(数え)+動詞(4+つかうか→4つ買うか/4つ買うだけで。3604、ユーザ報告)。読みの先頭 つか が助数詞 束(つか)や
        // 使う/遣う の語として先に立つので、数字直後では つ+末尾の変換形(買うか)を先頭に供給する。末尾は 3 かな以上・
        // 変換形が漢字で始まるものだけ(つ+くる 等の短い末尾や、つ+かな のままの形は対象外)
        // 変換形は送りがな(かな)を含むこと。全部漢字の変換形は動詞でなく名詞(3+つのうち で のうち→農地 が つ農地 を先頭に
        // 供給していた。ユーザ報告 3640)
        if reading.hasPrefix("つ"), reading.count >= 4, tsuCounterAllowed, let tailConversion {
            let tail = String(reading.dropFirst())
            // 末尾が助詞で始まり(つ+もない/つ+のもの)、候補の上位に つ+助詞 のまま始まる形(つも無い/つの者)があるときは、
            // その助詞を漢字にした変換形(藻ない/野茂の)を使わない(2+つもない が つ藻ない、2+つのもの が つ野茂の だった。4011)。
            // つ+もって(持って)のように つ+助詞 の形が上位に無い読みは今までどおり。つ+かうか の か は助詞に数えない
            // 助詞の次が っ・ん・小書き・長音 なら助詞ではなく(もって=持って)、読みそのもののかな(つもっていきますよ)も
            // 助詞を残した形に数えない(1+つもっていきますよ が つ持って… を出せず 積もって… とかなだけだった。4189、ユーザ報告)
            let particleKeptByLeadingCandidate: Bool = {
                guard let particle = tail.first, Self.counterTailParticleCharacters.contains(particle),
                    tail.count >= 2, !"んぁぃぅぇぉゃゅょゎっー".contains(tail[tail.index(after: tail.startIndex)]) else {
                    return false
                }
                let head = "つ" + String(particle)
                return candidates.prefix(3).contains { $0.hasPrefix(head) && $0 != reading }
            }()
            if !particleKeptByLeadingCandidate, let converted = tailConversion(tail), converted != tail,
                let first = converted.first, containsKanjiCandidate(String(first)),
                converted.contains(where: { ("ぁ"..."ゖ").contains($0) }),
                !suppressedCandidates.contains("つ" + converted) {
                // 序数の つめ(4つめにしか)は つ+目にしか でなく X.13(め/目 の先後)に従う。『ひらがなが先』なら つめ… を先に
                // (4+つめにしか の先頭が つ目にしか だった。つめに だけなら かな が先頭。3789、ユーザ報告)
                if ordinalMeKanaFirst, tail.hasPrefix("め"), converted.hasPrefix("目") {
                    boosted.append("つめ" + converted.dropFirst())
                }
                boosted.append("つ" + converted)
            }
        }
        // 数量+後/前/ごと に助詞が付いた形(1年後に/3か月後には/1年前に/1年ごとに。3589/3590)。読み全体が 〜後+助詞 のときだけ、助詞をかなのまま足す
        // 長い読みを先に(ねんごと+に が ねんご+とに より先)
        for (afterReading, afterSurfaces) in Self.digitContextPreferredSurfacesByReading
            .sorted(by: { $0.key.count != $1.key.count ? $0.key.count > $1.key.count : $0.key < $1.key })
        where (afterReading.hasSuffix("ご") || afterReading.hasSuffix("まえ") || afterReading.hasSuffix("ごと"))
            && reading.count > afterReading.count && reading.hasPrefix(afterReading) {
            let tail = String(reading.dropFirst(afterReading.count))
            guard Self.counterAfterParticleTails.contains(tail) else { continue }
            boosted += afterSurfaces.map { $0 + tail }
                .filter { !boosted.contains($0) && !suppressedCandidates.contains($0) }
        }
        // 数量+中(10件中/10本中/10軒中/10枚中。4126、ユーザ指定)。助数詞の読み+ちゅう(+助詞)なら、助数詞+中 を前に置く。
        // 10+けんちゅう が 建中/絹紬/検注… で、件 だけなら先頭なのに 中 が付くと出なかった。長い助数詞の読みを先に
        // と(斗)は助詞と同音なので対象外(上の 斗 の扱いと同じ)
        if let chuRange = reading.range(of: Self.digitContextCounterAmongSuffix) {
            let counterReading = String(reading[..<chuRange.lowerBound])
            let rest = String(reading[chuRange.upperBound...])
            if !counterReading.isEmpty, counterReading != "と", counterReading != "つ" || tsuCounterAllowed,
                rest.isEmpty || Self.counterAfterParticleTails.contains(rest) {
                let surfaces = (Self.digitBoostCounterSurfaces(for: counterReading) ?? [])
                    + (Self.supplementalCounterSurfacesByReading[counterReading] ?? [])
                boosted += surfaces.map { $0 + "中" + rest }
                    .filter { !boosted.contains($0) && !suppressedCandidates.contains($0) }
            }
        }
        if var counterSurfaces = Self.digitBoostCounterSurfaces(for: reading) {
            // 序数の 〜め(1段め/3個め)は X.13(め/目 の先後)に従う。『ひらがなが先』なら 〜目 の前に 〜め を置く
            // (1+だんめ の 段め が 6 番めだった。表は 段目/個目 だけを持つ。ユーザ指定 3840)。丁目/貫目 は序数ではないので対象外
            if ordinalMeKanaFirst, Self.digitContextOrdinalMeCounterReadings.contains(reading) {
                counterSurfaces = counterSurfaces.flatMap { $0.hasSuffix("目") ? [String($0.dropLast()) + "め", $0] : [$0] }
            }
            // 助数詞マップの順(か国,箇国,…)で前置する(候補列の順ではなく人手の優先順を採用)。
            // 候補列に無い助数詞も数字文脈なら供給する(抑制済みは復活させない)。
            boosted += counterSurfaces.filter {
                !boosted.contains($0) && (present.contains($0) || !suppressedCandidates.contains($0))
            }
        } else {
            // 読みが「助数詞読み+かな末尾」(かい+しか/まい+ちゅう 等)なら、助数詞表層で
            // 始まる合成候補(回しか/枚中。末尾はかな素通りでも変換済みでも可)を前置する
            // (1確定→かいしか→1回しか、17確定→まいちゅう→17枚中。2416/2421)。複数の
            // 助数詞読みが前方一致する場合は最長を優先し、末尾は短いかなに限定する。
            // 読み全体が seed 宣言のある語(号店/回転 等)なら、助数詞+かな末尾の合成は前置
            // しない(2681)。2確定→ごうてん で 号+てん の合成(号点/号てん/合点/合てん)が
            // 本来の 号店 を押しのけていた。合成は語が無いときの受け皿なので、人手宣言のある
            // 読みでは出番がない
            // 単位+助数詞(万本)が組めた読みでは、助数詞+かな末尾の合成(間んぼん)は要らない(3492)
            let hasUnitComposition = !unitCompositions.isEmpty
            // 読み全体が助詞(まで/から/など)なら、助数詞+助詞の合成(間+で)は作らない。23:00+まで が 間で 先頭だった(3746、ユーザ報告)
            let readingIsParticle = Self.isParticleLikeReading(reading)
            let readingHasSeedWord = KanaKanjiSeedDictionary.seed[reading] != nil
            // 読み全体がカタカナの語(シャトー/ドリンク)なら、助数詞+かな末尾の合成(社+とー、度+りんく)は作らない。
            // 14+しゃとー が 14社とー、1+どりんく が 1度リンク だった(一括検査 3801、3806)
            // カタカナの語+助詞(パターンとも)も同じ。6+ぱたーんとも が 把たーんとも だった(4070、ユーザ報告)
            let readingHasKatakanaWord = candidates.contains { candidate in
                let head = candidate.prefix { KanaKanjiConverter.isKatakanaString(String($0)) }
                return head.count >= 3 && (head.count == candidate.count
                    || candidate.dropFirst(head.count).allSatisfy { ("ぁ"..."ゖ").contains($0) })
            }
            // 末尾に助詞 1 字が付いた形(いがい+に)も同じ。ただし助数詞の読みが seed 語の途中で切るとき
            // (い|がいに → 位がいに)だけ止める。助数詞の読みが seed 語そのもの(かい+に → 回に)は残す(ユーザ報告 3455)
            let seedStemBeforeParticle: String? = {
                guard reading.count >= 3, let last = reading.last, "にでをがはもとへのや".contains(last) else {
                    return nil
                }
                let stem = String(reading.dropLast())
                return KanaKanjiSeedDictionary.seed[stem] != nil ? stem : nil
            }()
            // 序数(助数詞読み+め: かいめ/まいめ 等)は applyMeSuffixPreferences が 回目/回め を設定順で先頭に
            // 置いている。ここで短い助数詞の前方一致(か+いめ→課いめ)を合成して前置すると序数を押し下げるので
            // 合成しない(2814)
            // 数字の後だけの補助の表の助数詞(周/週 = しゅう)も同じ。2+しゅうめ が しゅ(種)+うめ(梅)の 種梅 だった(4161、ユーザ報告)
            let isOrdinalMeReading = reading.hasSuffix("め")
                && Self.digitBoostCounterSurfaces(for: String(reading.dropLast())) != nil
            // 補助表(ぱい/ぽん/ぴき。半濁音の形)も合成の対象(1+ぱいぶんです が パイ分です、1+ぱいの が パイの だった。3815、ユーザ報告)
            for counterReading in Set(numericCounterSuffixCandidatesByReading.keys)
                .union(digitContextAdditionalCounterSurfacesByReading.keys)
                .union(supplementalCounterSurfacesByReading.keys)
                .sorted(by: { $0.count != $1.count ? $0.count > $1.count : $0 < $1 })
            where !readingHasSeedWord && !isOrdinalMeReading && !hasUnitComposition && !readingIsParticle
                && reading.count > counterReading.count && reading.hasPrefix(counterReading)
                && !(seedStemBeforeParticle.map { counterReading.count < $0.count } ?? false) {
                // 斗(と)は助詞 と(とか/とも/とは)と同音で、後ろにかなが続く形はまず助詞。10+とかなら が 10斗かなら になっていた
                // (ユーザ報告 3602)。斗 は読み全体が と のときだけ(上の digitBoostCounterSurfaces)出す
                if counterReading == "と" {
                    continue
                }
                // 駄(だ)+そう は伝聞の だそう(4196+だそうです が 駄そうです だった。4201、ユーザ指定)
                if counterReading == "だ", reading.hasPrefix("だそう") {
                    continue
                }
                if counterReading == "つ", !tsuCounterAllowed {
                    continue
                }
                let surfaces = (Self.digitBoostCounterSurfaces(for: counterReading) ?? [])
                    + (Self.supplementalCounterSurfacesByReading[counterReading] ?? [])
                let tail = String(reading.dropFirst(counterReading.count))
                // 末尾の長さでは制限しない(ユーザ指定 2700)。数字につながる1文節め(助数詞読み)が
                // 表に一致することが条件で、その後ろは全かななら何文字でもよい。以前は末尾6かなの
                // 上限があり、かいもおしたこと(6)は通るのに かいもおしたことない(8)が漏れていた
                // (4→6 は ふんぐらいかな 対策 2643。上限を上げ続ける設計をやめる)
                guard tail.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" }) else {
                    continue
                }
                // 読み全体がカタカナの語のときは、助詞 1 字の末尾(はい+と→杯と、えん+で→円で)と、助詞で始まる末尾
                // (い+である→位である)だけ合成する。語の途中で切る形(ど+りんく、しゃ+とー)は作らない
                if readingHasKatakanaWord, tail.count >= 2,
                    tail.contains("ー") || !(tail.first.map { "もはがをにでとへのやか".contains($0) } ?? false) {
                    continue
                }
                // 読み全体の本来の語が候補の先頭にあるとき、助数詞+かな末尾の合成をその前に出さない(3807)。14+せいき が 畝いき、
                // 4+いじょう が 位じょう、3+もくようび が 目ようび/目曜日、7つ+にんていされています が 人ていされています だった。
                // 付属語・助詞で始まる末尾(かい+しか→回しか、えん+だけどな→円だけどな、かい+も…)は語の切れ目なので今までどおり。
                // 先頭がこの助数詞の字で始まる語(時試験 に対する 次試験)も今までどおり
                // 助詞の字+1 字(も+く、は+い)は助詞+語でなく語の途中。5+こうもく が 校もく/校木 で 項目 より前だった(4048、ユーザ報告)。
                // 1 字(も)、3 字以上(もおしたこと)、2 字とも助詞の字(では/にも)は今までどおり助詞の形とみなす
                let boundParticleHeads = "もはがをにでとへのやかだ"
                let tailIsBound = (tail.first.map { boundParticleHeads.contains($0) } ?? false)
                    && (tail.count != 2 || tail.dropFirst().allSatisfy { boundParticleHeads.contains($0) })
                    || counterPromotableKanaTails.contains(where: { tail.hasPrefix($0) })
                let topIsOtherWord: Bool = {
                    guard let top = candidates.first, top != reading, let head = top.first,
                        containsKanjiCandidate(String(head)) else { return false }
                    return !surfaces.contains(where: { top.hasPrefix($0) })
                }()
                // (1) 先頭が全部漢字の常用の語(世紀/以上/木曜日。語 LM の値段で判定)なら、合成(変換形も)を作らない。
                //     常用でない語(米中/開始か/時試験)は対象外(枚中/回しか/次試験 を先に出す)
                if topIsOtherWord, !tailIsBound, let top = candidates.first, top.count >= 2,
                    KanaKanjiConverter.isAllKanjiSurface(top), isCommonWord?(top) ?? false {
                    continue
                }
                // (1b) 先頭が 常用の漢字の語+かな(項目とも)で、その語の読みが助数詞の読みより長い(こうもく > こう)なら、
                //      助数詞はその語の途中を切っている。末尾が助詞の字で始まっても合成しない(4+こうもくとも が 校も句とも/校もくとも
                //      だった。4050、ユーザ報告)
                if topIsOtherWord, let top = candidates.first {
                    let kanjiHead = String(top.prefix { KanaKanjiConverter.isAllKanjiSurface(String($0)) })
                    if kanjiHead.count >= 2, kanjiHead.count < top.count, isCommonWord?(kanjiHead) ?? false,
                        reading.count - (top.count - kanjiHead.count) > counterReading.count {
                        continue
                    }
                }
                // (2) 先頭が漢字で始まる別の語で、末尾が 3 かな以上の付属語でないかな(あついじょう/ていされています)なら、
                //     かなのままの合成(機あついじょう/人ていされています)は作らない
                let skipsRawKanaComposition = topIsOtherWord && !tailIsBound && tail.count >= 3
                // 数字の直後の 大+名詞(3大貴腐ワイン)は連文節が 大 で始まる形を先頭にしている。台+末尾 の合成をその前に出さない(3809)
                if counterReading == "だい", candidates.first?.hasPrefix("大") ?? false {
                    break
                }
                // 数字の直後に先頭へ置く語(気圧)で始まる読みは、その語を割る合成(機+圧以上)を作らない(3809)
                if digitContextPreferredSurfacesByReading.contains(where: { key, preferred in
                    key.count > counterReading.count && reading.hasPrefix(key) && preferred.contains(where: { candidates.first?.hasPrefix($0) ?? false })
                }) {
                    break
                }
                // 末尾が小書きのかな・長音・ん で始まる切り方は語の途中(ねんじ+ゅくせい→年次ゅくせい。3806。
                // 2+ばんめ が 把+んめ の 把んめ だった。4017、ユーザ報告)
                if let head = tail.first, "ぁぃぅぇぉゃゅょゎっーん".contains(head) {
                    continue
                }
                // 数の直後の では/でも は助詞の連なり(650+ではひっしの が 手は必死の だった。で を助数詞の 手 と見ていた。
                // 小説の検査 4210)。助数詞の 手 に は/も が付く形(3手は)は て のほうで作れる
                if counterReading == "で", let head = tail.first, "はも".contains(head) {
                    continue
                }
                // 1字のかな末尾は助詞(で/に/も…)か付属語の頭だけ許す。それ以外の1字(る/す/ら 等)は
                // 助数詞+活用語尾の断片(1どる→度る/°Cる)を作るだけで、読み全体の語(ドル/$)を
                // 数字直後に押し下げていた(ユーザ報告 2778)
                // 終助詞 よ も許す(3+かこくよ が 課こくよ だった。か国 を飛ばして短い助数詞 か(課)+こくよ に落ちていた。ユーザ報告 3695)
                // 断定の だ も許す(141+ごうせんだ が 号千田、2+かいだ が 課胃だ だった。号線/回 を飛ばして短い助数詞 号/か+続き に落ちていた。4120)
                if tail.count == 1, !(tail.first.map { "もはがをにでとへのやかねよだ".contains($0) } ?? false) {
                    continue
                }
                // 助詞で始まる末尾(も/は/が/を/に/で/と…+述語)は「助数詞+助詞+文」の形。
                // 末尾の変換形は 交ぜ書き(も押したことない)が正解なので全漢字制限を外す
                let particleLedTail = tail.count >= 3
                    && (tail.first.map { "もはがをにでとへのやか".contains($0) } ?? false)
                // 末尾が 助詞+助詞 の 2 字(には/にも/とも/でも/では)なら変換形を作らない。末尾だけを変換すると 二は/二も が返り、
                // 2+つには が つ二は、2+かいには が 回二は になる(4011)。助数詞+かな の形(つには/回には)は下で供給される
                let tailIsParticlePair = tail.count == 2 && tail.allSatisfy { Self.counterTailParticleCharacters.contains($0) }
                // 数えの つ で、読み全体がかなの語として先頭にあるとき(つもり)は、つ+変換形(つ森)を作らない(4011)
                let tsuReadingIsKanaWord = counterReading == "つ" && candidates.first == reading
                var matched: [String] = []
                for surface in surfaces {
                    // 末尾の変換形(しけん→試験)も供給する(2次試験。かな形より先)。
                    // 付属語末尾(しか/だけ 等)は変換しない(回鹿 の誤供給防止)。
                    // 変換形は全漢字のみ(分行き 等の交ぜ形は供給しない)。助詞始まりの末尾は
                    // 漢字を含めば可(2700)
                    // 助詞始まりの末尾は、変換形でも先頭の助詞がかなのまま残ること。末尾だけを
                    // 単独で変換すると先頭の助詞が動詞語幹に化ける(にはじめたのか→煮始めたのか、
                    // 煮始める は実在の複合動詞なので単独では妥当)。助数詞の直後の に/で/が は
                    // 助詞なので、その形を助数詞に足すと 17日煮始めたのか になる(ユーザ報告 2926)。
                    // かな形(日にはじめたのか)は下の既存経路で供給されるので候補は失われない
                    let keepsLeadingParticle: (String) -> Bool = { converted in
                        !particleLedTail || converted.first == tail.first
                    }
                    // 読み全体に 助数詞の字で始まる漢字の辞書語(だんかい→段階)があるときは、末尾だけを変換した
                    // 合成(段+回=段回)を作らない。辞書語が正しい語で、合成は誤字になる(ユーザ報告 3439)
                    let hasDictionaryCompoundWithSurface = candidates.contains {
                        $0.count > surface.count && $0.hasPrefix(surface) && KanaKanjiConverter.isAllKanjiSurface($0)
                    }
                    // 助詞で始まる末尾は、まず助数詞ごと変換して助数詞の字で始まる形を使う(わり+をしめる→割を占める。末尾だけを
                    // 変換すると 割 が手掛かりにならず を閉める/を染め だった。3809、ユーザ指摘)。助数詞の字で始まらなければ今までどおり
                    let contextualTail: String? = {
                        guard particleLedTail, let whole = tailConversion?(counterReading + tail),
                            whole.hasPrefix(surface), whole.dropFirst(surface.count).first == tail.first else { return nil }
                        let converted = String(whole.dropFirst(surface.count))
                        // 数量+を+しめ… は 占め(2割を染め/8割を閉める だった。上の表の をしめ と同じ理由)
                        if tail.hasPrefix("をしめ"), converted.count >= 3, converted.hasPrefix("を"),
                            converted.dropFirst(2).first == "め", "閉染締絞〆しシ".contains(converted.dropFirst().first ?? " ") {
                            return "を占" + converted.dropFirst(2)
                        }
                        return converted
                    }()
                    if !hasDictionaryCompoundWithSurface,
                        !tailIsParticlePair, !tsuReadingIsKanaWord,
                        !counterPromotableKanaTails.contains(tail),
                        let convertedTail = contextualTail ?? tailConversion?(tail),
                        convertedTail != tail,
                        keepsLeadingParticle(convertedTail),
                        KanaKanjiConverter.isAllKanjiSurface(convertedTail)
                            || (particleLedTail && containsKanjiCandidate(convertedTail))
                            // 漢字の語+助詞・助動詞(ぶんです→分です)。後ろのかなが読みの末尾と同じ付属語のときだけ(1杯ぶんです だった。3815)
                            || Self.counterTailFunctionWordSuffixes.contains(where: { suffix in
                                tail.hasSuffix(suffix) && convertedTail.hasSuffix(suffix)
                                    && KanaKanjiConverter.isAllKanjiSurface(String(convertedTail.dropLast(suffix.count)))
                            })
                            // 助詞の後ろがラテン文字の語(2+いはせれさ→位はCereza。かなのまま 位はせれさ だった。3810、ユーザ報告)
                            || (particleLedTail && convertedTail.dropFirst().contains(where: { $0.isASCII && $0.isLetter }))
                            // カタカナの語も同じ(ワインの語はカタカナを先にした: 2+いはせれさ→位はセレサ。3846)
                            || (particleLedTail && convertedTail.count >= 3
                                && convertedTail.dropFirst().allSatisfy({ ("ァ"..."ヺ").contains($0) || $0 == "ー" || $0 == "・" })) {
                        let convertedForm = surface + convertedTail
                        if !suppressedCandidates.contains(convertedForm),
                            !matched.contains(convertedForm) {
                            matched.append(convertedForm)
                        }
                    }
                    // 助数詞+動詞の活用形(1+かいいこう→回行こう、1+かいいく→回行く。counterVerbTailConversion のコメント参照。4214、
                    // ユーザ報告)。全部漢字の変換形(回以降)の次、かな のままの形(回いく)より前に足す
                    // 読み全体が 助数詞の字+漢字 1 字 の辞書語(だんかい→段階、じかん→時間)のときは作らない(段+買い を作らない)。
                    // 回以降/回移行 のような 助数詞+2 字以上 の合成は辞書語ではないので、止めない(回行こう が止まっていた)
                    let hasShortDictionaryCompound = candidates.contains {
                        $0.count == surface.count + 1 && $0.hasPrefix(surface) && KanaKanjiConverter.isAllKanjiSurface($0)
                    }
                    var verbForm: String?
                    if !particleLedTail, !hasShortDictionaryCompound, !tsuReadingIsKanaWord, tail.count >= 2,
                        let verbTail = verbTailConversion?(tail), verbTail != tail,
                        !suppressedCandidates.contains(surface + verbTail) {
                        verbForm = surface + verbTail
                    }
                    // 末尾が助詞 1 字(に/が/で…)のときは 助数詞+助詞 のかな形だけを前置する。助数詞の字で始まるだけの
                    // 辞書語(円爾=えんに の僧名、円賀=えんが)は助詞を漢字に当てた別語で、84円に で 円に より前に出ていた
                    // (ユーザ報告 2825)。長い末尾(まえの→前の)の漢字残りは従来どおり合成として扱う
                    let existing = candidates.filter {
                        $0.count > surface.count && $0.hasPrefix(surface) && !matched.contains($0)
                            && (tail.count > 1 || $0.dropFirst(surface.count).allSatisfy({ ("ぁ"..."ゖ").contains($0) }))
                    }
                    if existing.isEmpty {
                        // 動詞の形(回行く)は かな のままの形(回いく)より前
                        if let verbForm, !matched.contains(verbForm) {
                            matched.append(verbForm)
                        }
                        // 助数詞が辞書 rank 圏外だと合成候補自体が立たない(回ぐらい 等)。
                        // 数字文脈なら 助数詞+かな末尾 を合成供給する(抑制済みは復活させない)
                        let synthesized = surface + tail
                        if !skipsRawKanaComposition, !candidates.contains(synthesized),
                            !suppressedCandidates.contains(synthesized),
                            !matched.contains(synthesized) {
                            matched.append(synthesized)
                        }
                    } else {
                        matched.append(contentsOf: existing)
                        // この助数詞で始まる候補が既にあるとき(回以降/回移行)は、その先頭の次に動詞の形(回行こう)を置く
                        if let verbForm, !matched.contains(verbForm) {
                            matched.insert(verbForm, at: min(1, matched.count))
                        }
                    }
                }
                if !matched.isEmpty {
                    boosted += matched
                    break
                }
            }
        }
        guard !boosted.isEmpty else {
            return counterSequentialVoicingFiltered(candidates, reading: reading, digit: precedingCharacter)
        }
        // 供給元が複数(助数詞表・追加表・合成)なので同じ表層が二度入り得る(3185)。先勝ちで畳む
        var seenBoost = Set<String>()
        boosted = boosted.filter { seenBoost.insert($0).inserted }
        let boostSet = seenBoost
        var rest = candidates.filter { !boostSet.contains($0) }
        // 数字直後で助数詞が立つ文脈では、読みそのもの(かなエコー)を助数詞より前に
        // 出したい状況が無い(2さい で さい が先頭に居座る対策)。末尾へ送る。
        if let echoIndex = rest.firstIndex(of: reading) {
            rest.remove(at: echoIndex)
            rest.append(reading)
        }
        return counterSequentialVoicingFiltered(boosted + rest, reading: reading, digit: precedingCharacter)
    }

    // 数字の直後の助数詞の連濁(1杯=いっぱい/2杯=にはい/3杯=さんばい。3778、ユーザ指定: 2+ばいはいって に 杯 が出ていた)。
    // 直前の数字の 1 の位で決まる読みの頭(は行/ぱ行/ば行)と合わない濁音・半濁音の読みで、その助数詞から始まる候補を外す。
    // 清音(3ほん/3はく)は基の読みをそのまま打つ人が多いので常に通す。0 は 10/100/1000(じゅっ/ひゃっ/せん)で変わるので見ない。
    // 8 は はっ/はち の両方がある
    private static let counterSequentialVoicingRowsByDigit: [String: [Int: Set<Character>]] = {
        let honLike: [Int: Set<Character>] = [1: ["p"], 2: ["h"], 3: ["b"], 4: ["h"], 5: ["h"], 6: ["p"], 7: ["h"], 8: ["p", "h"], 9: ["h"]]
        let hatsuLike: [Int: Set<Character>] = [1: ["p"], 2: ["h"], 3: ["p"], 4: ["h", "p"], 5: ["h"], 6: ["p"], 7: ["h"], 8: ["p", "h"], 9: ["h"]]
        let fun: [Int: Set<Character>] = [1: ["p"], 2: ["h"], 3: ["p"], 4: ["p"], 5: ["h"], 6: ["p"], 7: ["h"], 8: ["p", "h"], 9: ["h"]]
        return ["杯": honLike, "本": honLike, "匹": honLike, "発": hatsuLike, "泊": hatsuLike, "分": fun]
    }()

    // かなの数詞+助数詞(せんぱい→1000杯)の連濁。数詞の読みの末尾の音で、助数詞の頭が ぱ行/ば行 になれるかを決める。
    // 1000杯 は せんばい、1000本 は せんぼん、1000分 は せんぷん、1000発 は せんぱつ。せんぱい は 先輩 で、1000杯/千杯 を出さない
    // (4063、ユーザ指摘)。は行(清音)の読みは数字の後ろの判定と同じく常に通す
    private static let kanaNumeralCounterVoicingRowsByEnding: [String: [String: Set<Character>]] = {
        let honLike: [String: Set<Character>] = ["っ": ["p"], "さん": ["b"], "よん": [], "せん": ["b"], "まん": ["b"], "": []]
        let hatsuLike: [String: Set<Character>] = ["っ": ["p"], "さん": ["p"], "よん": ["p"], "せん": ["p"], "まん": ["p"], "": []]
        let fun: [String: Set<Character>] = ["っ": ["p"], "さん": ["p"], "よん": ["p"], "せん": ["p"], "まん": ["p"], "": []]
        return ["杯": honLike, "本": honLike, "匹": honLike, "発": hatsuLike, "泊": hatsuLike, "分": fun]
    }()

    static func isKanaNumeralCounterVoicingAllowed(numberReading: String, counterReading: String, counterSurface: String) -> Bool {
        guard let first = counterSurface.first,
            let rowsByEnding = kanaNumeralCounterVoicingRowsByEnding[String(first)],
            let head = counterReading.first else {
            return true
        }
        let row: Character
        switch head {
        case "ぱ", "ぴ", "ぷ", "ぺ", "ぽ": row = "p"
        case "ば", "び", "ぶ", "べ", "ぼ": row = "b"
        default: return true
        }
        // 分数・分量の 分(ぶん)は連濁の規則に掛からない(counterSequentialVoicingFiltered と同じ。3806)
        if first == "分", counterReading.hasPrefix("ぶん") {
            return true
        }
        let ending = ["っ", "さん", "よん", "せん", "まん"].first(where: { numberReading.hasSuffix($0) }) ?? ""
        return rowsByEnding[ending]?.contains(row) ?? true
    }

    static func counterSequentialVoicingFiltered(_ candidates: [String], reading: String, digit: Character?) -> [String] {
        guard let value = digit?.wholeNumberValue, value != 0, let head = reading.first else {
            return candidates
        }
        let row: Character
        switch head {
        case "は", "ひ", "ふ", "へ", "ほ": row = "h"
        case "ぱ", "ぴ", "ぷ", "ぺ", "ぽ": row = "p"
        case "ば", "び", "ぶ", "べ", "ぼ": row = "b"
        default: return candidates
        }
        // 分数・分量の 分(ぶん: 3分の1/3人分)は 時間の 分(ふん/ぷん)とは別の語で、連濁の規則に掛からない(3806)。
        // 3+ぶんの が 3 に合う読み(ぷん)でないとして 分の を外され、3文の1 になっていた
        let isFractionBun = reading.hasPrefix("ぶん")
        return candidates.filter { candidate in
            guard let first = candidate.first, let rows = counterSequentialVoicingRowsByDigit[String(first)]?[value] else {
                return true
            }
            if isFractionBun, first == "分" {
                return true
            }
            return row == "h" || rows.contains(row)
        }
    }

    // 順序の『目』が付く語幹の末尾文字(助数詞表層の末字+番/代/丁/つ/行 等)。
    // め/目 選好の序数判定に使う — 跡目/片目 等の一般名詞を巻き込まないためのゲート。
    // 辞書に序数として定着している非助数詞の語幹末尾(番目/代目/丁目/つ目/行目/駅目)。
    // この語幹の候補が在る読みでは、助数詞表からの 目/め 補生成を前置しない
    static let ordinalMeEstablishedStemTailCharacters: Set<Character> = ["番", "代", "丁", "つ", "行", "駅"]
    // 助数詞表に居るが序数の語幹にはならない 1 字(ユーザ報告 2851)。駄 は荷物の古い単位(一駄)で、
    // 駄目 を「N 駄目」の序数と誤解して 駄め を補生成し、だめ の候補上位に出ていた。
    // 数字が付く形(3駄目)は下の stem.contains(isNumber) 側で通るので、ここで除くのは裸の 1 字だけ
    static let ordinalMeExcludedBareStems: Set<String> = ["駄"]
    // 序数(〜目)にならない助数詞。末尾の字(生)を序数の語幹の末尾に数えると うめ が 生目 を差し込んだ(3967)
    static let ordinalMeNonOrdinalCounterSurfaces: Set<String> = ["年生", "回生"]
    static let ordinalMeStemTailCharacters: Set<Character> = {
        var characters = Set<Character>()
        for surfaces in numericCounterSuffixCandidatesByReading.values {
            for surface in surfaces where !ordinalMeNonOrdinalCounterSurfaces.contains(surface) {
                if let last = surface.last {
                    characters.insert(last)
                }
            }
        }
        for surfaces in digitContextAdditionalCounterSurfacesByReading.values {
            for surface in surfaces {
                if let last = surface.last {
                    characters.insert(last)
                }
            }
        }
        for extra in ordinalMeEstablishedStemTailCharacters {
            characters.insert(extra)
        }
        return characters
    }()

    // め終わり読みの『め/目』選好(コンテナー設定 première…/un peu …)。
    // - 形容詞語幹+め(多め/少なめ): 語幹+い が同読みのい形容詞に実在する組が対象。
    //   OFF: 漢字『目』形(多目/薄目 等の Sudachi 収穫)を候補から除く。
    //   ON: かな『め』形を先に(無ければ 目形の位置へ補生成)、め形しか無い先頭組(狭め)には
    //   目形を直後に補生成する(1973年内閣告示第2号 付表の語1 は『め』)。
    // - 序数(N回目/二日目 等): 語幹末尾が助数詞的な組が対象。スイッチで め/目 の先後を決め、
    //   欠けている側は補生成する(番目⇄番め。同 通則4 は『目』)。
    // 供給源(辞書/フォールバック/活用)を問わず最終列で整えるので、辞書側の並び
    // (薄目 rank0<薄め rank1 等)にも一様に効く。
    // 序数+め のあとに助詞などのかなが付く読み(かいめに/まいめを)。め で終わらないので下の整列が効かず、X.13 で め を選んでいても
    // 回目に が先頭で、同じ 回目に が 2 つ並んでいた(ユーザ報告 3982)。助数詞の字+目+かな の候補を、め の形と組にして X.13 の順に並べ、
    // 重なりを除く
    func orderedOrdinalMeWithKanaTail(reading: String, candidates: [String]) -> [String] {
        guard let meIndex = reading.lastIndex(of: "め"), meIndex != reading.startIndex else {
            return candidates
        }
        let tail = reading[reading.index(after: meIndex)...]
        guard (1...3).contains(tail.count), tail.allSatisfy({ ("ぁ"..."ゖ").contains($0) }) else {
            return candidates
        }
        let kanjiPreferred = ordinalMeKanjiPreferred
        // 数の直後の助数詞だけ(人目に/節目に は序数でない)。候補が助数詞から始まるのは、め の前の読みが助数詞そのもの
        // (数字を先に確定して かいめに と打った)ときだけ
        let stemIsCounter = Self.numericCounterSuffixCandidatesByReading[String(reading[..<meIndex])] != nil
        let numeralCharacters: Set<Character> = Set("0123456789一二三四五六七八九十百千何数")
        var result: [String] = []
        var seen = Set<String>()
        for candidate in candidates {
            var pair: [String] = [candidate]
            let characters = Array(candidate)
            let tailCount = tail.count
            if characters.count >= tailCount + 2, String(characters.suffix(tailCount)) == tail {
                let markIndex = characters.count - tailCount - 1
                let mark = characters[markIndex]
                let afterNumber = markIndex >= 2 ? numeralCharacters.contains(characters[markIndex - 2]) : stemIsCounter
                if (mark == "目" || mark == "め"), afterNumber, Self.ordinalMeStemTailCharacters.contains(characters[markIndex - 1]) {
                    var kanjiForm = characters
                    kanjiForm[markIndex] = "目"
                    var meForm = characters
                    meForm[markIndex] = "め"
                    pair = kanjiPreferred ? [String(kanjiForm), String(meForm)] : [String(meForm), String(kanjiForm)]
                }
            }
            for form in pair where seen.insert(form).inserted {
                result.append(form)
            }
        }
        return result
    }

    public func applyMeSuffixPreferences(reading: String, to candidates: [String]) -> [String] {
        if !reading.hasSuffix("め") {
            return orderedOrdinalMeWithKanaTail(reading: reading, candidates: candidates)
        }
        // 候補が空でも助数詞+め(ぱくめ→泊目)は補生成する(辞書語が無い読みで 泊め/泊目 が出なかった。3562)
        guard reading.count >= 2, reading.hasSuffix("め"),
            !candidates.isEmpty || Self.numericCounterSuffixCandidatesByReading[String(reading.dropLast())] != nil else {
            return candidates
        }
        let stemReading = String(reading.dropLast())
        let adjectiveSurfaces = Set(systemCandidates(for: stemReading + "い", mode: .lesDeux))
        var result = candidates
        // 語幹読みが助数詞そのもの(さつめ=さつ+め 等)なら、助数詞+目/め を先頭へ補生成
        // する。辞書に地名等の直接ヒット(佐津目)しか無く、序数フォールバックが走らない
        // 読みでも 冊目/冊め を供給する(3さつめ 対策。数字直後はさらに digit boost が前置)
        // 誤爆ガード: 1字の助数詞読み(こ=米/じ=字 等の実語と衝突)は対象外。辞書に序数の定着語
        // (語幹末尾が 番/代/丁/つ/行/駅 の 〜目/〜め: 代目 等)が居るなら辞書の並びを尊重して触らない
        // (だいめ は 台目 でなく 代目)。それ以外は 助数詞+目/め を既存位置から外して先頭へ置き直す
        // (回目 は かいめ の 18 位で 買い目/櫂め/階目 の後ろだった。2814)
        if stemReading.count >= 2,
            let counterSurfaces = Self.numericCounterSuffixCandidatesByReading[stemReading],
            let counter = counterSurfaces.first,
            !result.contains(where: { candidate in
                guard candidate.count >= 2,
                    let last = candidate.last, last == "目" || last == "め",
                    let stemTail = candidate.dropLast().last else {
                    return false
                }
                return Self.ordinalMeEstablishedStemTailCharacters.contains(stemTail)
            }) {
            let pair = ordinalMeKanjiPreferred
                ? [counter + "目", counter + "め"]
                : [counter + "め", counter + "目"]
            result.removeAll { pair.contains($0) }
            for (offset, form) in pair.enumerated() {
                result.insert(form, at: min(offset, result.count))
            }
        }
        // 漢字を含まない語幹(AI/カタカナ語)+め は、目 が序数・熟語(人目/節目)を作らないので め を先に
        // (えいあいめ→英愛め/AI目。ユーザ指定 2910: 他につながらない語尾の め は 目 より め)。列の先頭が め/目 形なら
        // 非漢字語幹の め形をまとめて先頭へ、そうでなければ対応する 目 形の直前へ
        let nonKanjiMeForms = result.filter { candidate in
            guard candidate.count >= 2, candidate.hasSuffix("め") else { return false }
            let stem = String(candidate.dropLast())
            return !Self.containsKanjiCandidate(stem)
                && stem.contains(where: { ($0.isASCII && $0.isLetter) || ("ァ"..."ヶ").contains($0) })
        }
        if !nonKanjiMeForms.isEmpty {
            if let first = result.first, first.hasSuffix("め") || first.hasSuffix("目") {
                result.removeAll { nonKanjiMeForms.contains($0) }
                result.insert(contentsOf: nonKanjiMeForms, at: 0)
            } else {
                for meForm in nonKanjiMeForms {
                    let kanjiForm = String(meForm.dropLast()) + "目"
                    if let kanjiIndex = result.firstIndex(of: kanjiForm), let meIndex = result.firstIndex(of: meForm), kanjiIndex < meIndex {
                        result.remove(at: meIndex)
                        result.insert(meForm, at: kanjiIndex)
                    }
                }
            }
        }
        var stems: [String] = []
        var seenStems = Set<String>()
        for candidate in result where candidate.count >= 2 && candidate != reading {
            guard let last = candidate.last, last == "め" || last == "目" else {
                continue
            }
            let stem = String(candidate.dropLast())
            // かなだけの語幹(かな識別 等)は対象外
            guard stem.contains(where: { !("ぁ"..."ゖ").contains($0) && $0 != "ー" }) else {
                continue
            }
            if seenStems.insert(stem).inserted {
                stems.append(stem)
            }
        }
        var appendedAdjectiveKanji = false
        for stem in stems {
            let meForm = stem + "め"
            let kanjiForm = stem + "目"
            if adjectiveSurfaces.contains(stem + "い") {
                if !adjectiveMeKanjiCandidatesEnabled {
                    result.removeAll { $0 == kanjiForm }
                    continue
                }
                let meIndex = result.firstIndex(of: meForm)
                let kanjiIndex = result.firstIndex(of: kanjiForm)
                switch (meIndex, kanjiIndex) {
                case let (me?, kanji?) where kanji < me:
                    result.remove(at: me)
                    result.insert(meForm, at: kanji)
                case let (nil, kanji?):
                    result.insert(meForm, at: kanji)
                case let (me?, nil) where !appendedAdjectiveKanji:
                    result.insert(kanjiForm, at: min(me + 1, result.count))
                    appendedAdjectiveKanji = true
                default:
                    break
                }
                continue
            }
            guard let tail = stem.last,
                Self.ordinalMeStemTailCharacters.contains(tail)
                    || stem.contains(where: \.isNumber) else {
                continue
            }
            // 裸の 1 字で序数にならない語幹(駄目→駄め。定数コメント参照。2851)
            if Self.ordinalMeExcludedBareStems.contains(stem) {
                continue
            }
            // 両形とも常に出す(スイッチは順序のみ)。辞書に片方しか無い語
            // (番目/丁目/本目/代目/分目 等)でも欠け側を補生成する。
            let meIndex = result.firstIndex(of: meForm)
            let kanjiIndex = result.firstIndex(of: kanjiForm)
            if ordinalMeKanjiPreferred {
                switch (meIndex, kanjiIndex) {
                case let (me?, kanji?) where me < kanji:
                    result.remove(at: kanji)
                    result.insert(kanjiForm, at: me)
                // 順は合っているが間に別の語幹の形が挟まっているとき(二日目、仏貨目、二日め)は、組を隣り合わせにする
                // (ふつかめ が 2日め、2日目、二日め、仏貨め、二日目 だった。ユーザ報告 3803)
                case let (me?, kanji?) where me > kanji + 1:
                    result.remove(at: me)
                    result.insert(meForm, at: kanji + 1)
                case let (me?, nil):
                    result.insert(kanjiForm, at: me)
                case let (nil, kanji?):
                    result.insert(meForm, at: min(kanji + 1, result.count))
                default:
                    break
                }
            } else {
                switch (meIndex, kanjiIndex) {
                case let (me?, kanji?) where kanji < me:
                    result.remove(at: me)
                    result.insert(meForm, at: kanji)
                case let (me?, kanji?) where kanji > me + 1:
                    result.remove(at: kanji)
                    result.insert(kanjiForm, at: me + 1)
                case let (nil, kanji?):
                    result.insert(meForm, at: kanji)
                case let (me?, nil):
                    result.insert(kanjiForm, at: min(me + 1, result.count))
                default:
                    break
                }
            }
        }
        // 補生成した 〜目/〜め が抑制済み表層を復活させないように、読み単位の抑制を
        // 出口で適用する(締目@しめ が suppr を素通りしていた。2643)
        if let suppressed = store.suppressedCandidatesByReading()[reading], !suppressed.isEmpty {
            result.removeAll { suppressed.contains($0) }
        }
        return result
    }

    func ordinalMeFallbackCandidates(
        for reading: String,
        hasDirectCandidates: Bool,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        limit: Int
    ) -> [String] {
        guard !hasDirectCandidates,
            reading.count >= 2,
            reading.hasSuffix("め"),
            limit > 0 else {
            return []
        }

        let stem = String(reading.dropLast(1))

        guard !stem.isEmpty else {
            return []
        }

        // 語幹側の抑制を合成前に効かせる(postfix 合成と同じ規則。にち→日圧 を抑制しても
        // 日圧目 は読み末尾(め)と表層末尾(目)が異なり合成後フィルタで拾えないため必須)
        let suppressedStemSurfaces = store.suppressedCandidatesByReading()

        var stemCandidates = uniqueCandidates(
            from: candidatesForReading(
                stem,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode
            ) + inflectionCandidates(
                for: stem,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: systemCandidateMode,
                limit: limit
            )
        ).filter { !(suppressedStemSurfaces[stem]?.contains($0) ?? false) }

        if stemCandidates.isEmpty {
            let trimmedStem = trimmingLeadingNumberPrefix(from: stem)

            if !trimmedStem.isEmpty,
                trimmedStem != stem {
                stemCandidates = uniqueCandidates(
                    from: candidatesForReading(
                        trimmedStem,
                        ajoutVocabulary: ajoutVocabulary,
                        initialAjoutVocabulary: initialAjoutVocabulary,
                        systemCandidateMode: systemCandidateMode
                    ) + inflectionCandidates(
                        for: trimmedStem,
                        ajoutVocabulary: ajoutVocabulary,
                        initialAjoutVocabulary: initialAjoutVocabulary,
                        systemCandidateMode: systemCandidateMode,
                        limit: limit
                    )
                ).filter { !(suppressedStemSurfaces[trimmedStem]?.contains($0) ?? false) }
            }
        }

        guard !stemCandidates.isEmpty else {
            return []
        }

        let kanjiStemCandidates = stemCandidates.filter(containsKanji)
        let nonKanjiStemCandidates = stemCandidates.filter { !containsKanji($0) }

        guard !kanjiStemCandidates.isEmpty else {
            return []
        }

        var derived: [String] = []

        for candidate in kanjiStemCandidates {
            derived.append(candidate + "め")
        }

        for candidate in nonKanjiStemCandidates {
            derived.append(candidate + "め")
        }

        // Keep kanji+"目" candidates available, but behind kanji+"め".
        for candidate in kanjiStemCandidates {
            derived.append(candidate + "目")
        }

        return Array(uniqueCandidates(from: derived).prefix(limit))
    }

    func numericUnitFallbackCandidates(
        for reading: String,
        limit: Int
    ) -> [String] {
        guard limit > 0 else {
            return []
        }

        var lookupKeys = [reading]
        let trimmedReading = trimmingLeadingNumberPrefix(from: reading)

        if !trimmedReading.isEmpty,
            trimmedReading != reading {
            lookupKeys.append(trimmedReading)
        }

        var derived: [String] = []

        for key in lookupKeys {
            if let fallbackCandidates = Self.numericUnitFallbackCandidatesByReading[key] {
                derived.append(contentsOf: fallbackCandidates)
            }
        }

        return Array(uniqueCandidates(from: derived).prefix(limit))
    }

    func numericCounterCompoundCandidates(
        for reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        limit: Int
    ) -> [String] {
        guard limit > 0 else {
            return []
        }

        var derived: [String] = []

        for (prefixReading, allowedPrefixes) in Self.numericCounterPrefixCandidatesByReading {
            guard reading.hasPrefix(prefixReading) else {
                continue
            }

            let suffixReading = String(reading.dropFirst(prefixReading.count))

            guard !suffixReading.isEmpty else {
                continue
            }

            if let allowedSuffixReadings = Self.numericCounterAllowedSuffixReadingsByPrefixReading[prefixReading],
                !allowedSuffixReadings.contains(suffixReading) {
                continue
            }

            // 「何」だけは数字文脈限定の助数詞からも表層を引く。本表はかなの数詞読みからも
            // 算用数字の複合を作るため(実測: さんこ→3個、にほん→2本)、短い助数詞を本表へ
            // 入れると さんま→3間 / さんか→3課 のような無用な候補が付く。一方「何」は
            // なん+助数詞 の形しか作らず、許可リストでゲートもされるので普通の語を汚さない。
            let allowedSuffixes: [String]
            // すう も同様(じつ→日 を本表から数字文脈限定表へ移した後の 数日 供給。2647)
            // かなの数詞でも、許可リストで名指しした助数詞(いっ+ぽ=1歩。3999)は数字文脈限定の表から引く
            if prefixReading == "なん" || prefixReading == "すう"
                || (Self.numericCounterAllowedSuffixReadingsByPrefixReading[prefixReading]?.contains(suffixReading) ?? false),
                let digitOnly = Self.digitContextAdditionalCounterSurfacesByReading[suffixReading] {
                let compound = Self.numericCompoundCounterSurfaces(for: suffixReading) ?? []
                allowedSuffixes = compound + digitOnly.filter { !compound.contains($0) }
            } else if let compound = Self.numericCompoundCounterSurfaces(for: suffixReading) {
                allowedSuffixes = compound
            } else {
                continue
            }

            let prefixCandidates = uniqueCandidates(
                from: candidatesForReading(
                    prefixReading,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            ).filter { allowedPrefixes.contains($0) }

            let resolvedPrefixCandidates = prefixCandidates.isEmpty
                ? allowedPrefixes
                : prefixCandidates

            // 助数詞表層は辞書順のままだと 箇月(rank0)が か月(rank7)に先行する。
            // seed の並び矯正(かげつ=[か月,…] 等)を反映するため seed 順整列を通す。
            let suffixCandidates = orderedDerivationBaseCandidates(
                uniqueCandidates(
                    from: candidatesForReading(
                        suffixReading,
                        ajoutVocabulary: ajoutVocabulary,
                        initialAjoutVocabulary: initialAjoutVocabulary,
                        systemCandidateMode: systemCandidateMode
                    )
                ).filter { allowedSuffixes.contains($0) },
                reading: suffixReading
            )

            // 表で順序まで明示した助数詞(もん=問/門/文。2600)は、辞書・seed の並び(もん の seed は 門 先頭)でなく
            // 表の順にする(3274: 何問 が 何門/何文 の後ろだった)
            let orderedSuffixCandidates = Self.counterTableOrderAuthoritativeReadings.contains(suffixReading)
                ? suffixCandidates.sorted { (allowedSuffixes.firstIndex(of: $0) ?? .max) < (allowedSuffixes.firstIndex(of: $1) ?? .max) }
                : suffixCandidates
            let resolvedSuffixCandidates = orderedSuffixCandidates.isEmpty
                ? allowedSuffixes
                : orderedSuffixCandidates

            for prefixCandidate in resolvedPrefixCandidates {
                for suffixCandidate in resolvedSuffixCandidates {
                    derived.append(prefixCandidate + suffixCandidate)
                }
            }
        }

        // 桁(千/百/万…)を挟む汎用パス: 接頭 + 桁+ + (助数詞 | 分の一 | ∅)。
        // 例: すうせんねん→数千年, なんびゃくねん→何百年, すうせんぶんのいち→数千分の一。
        // 接頭直結の助数詞(数年・三本等)は上の既存パスが拗音・連濁制約付きで担当し、
        // ここは必ず桁を1つ以上含む組(または接頭+分の一)のみを生成する。
        for (prefixReading, allowedPrefixes) in Self.numericCounterPrefixCandidatesByReading {
            guard reading.hasPrefix(prefixReading) else {
                continue
            }

            let afterPrefix = String(reading.dropFirst(prefixReading.count))

            guard !afterPrefix.isEmpty else {
                continue
            }

            let prefixCandidates = uniqueCandidates(
                from: candidatesForReading(
                    prefixReading,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            ).filter { allowedPrefixes.contains($0) }

            let resolvedPrefixCandidates = prefixCandidates.isEmpty
                ? allowedPrefixes
                : prefixCandidates

            var tailCandidates: [String] = []

            // 桁始まり: 桁+ (助数詞 | 分の一 | ∅)
            for magnitude in Self.numericMagnitudeCandidatesByReading
                where afterPrefix.hasPrefix(magnitude.reading) {
                let afterMagnitude = String(afterPrefix.dropFirst(magnitude.reading.count))

                for tail in numericMagnitudeTailCandidates(for: afterMagnitude) {
                    tailCandidates.append(magnitude.candidate + tail)
                }
            }

            // 桁なしの分数: 接頭 + 分の一 (例: すうぶんのいち→数分の一)
            if let fractions = Self.numericFractionSuffixCandidatesByReading[afterPrefix] {
                tailCandidates.append(contentsOf: fractions)
            }

            for prefixCandidate in resolvedPrefixCandidates {
                for tail in tailCandidates {
                    derived.append(prefixCandidate + tail)
                }
            }
        }

        return Array(uniqueCandidates(from: derived).prefix(limit))
    }

    // 桁の連なりと末尾(助数詞 | 分の一 | ∅)を読みから分解し、漢字列候補を返す。
    // ∅(空文字)は桁を1つ以上消費済みの場合のみ許可し、「数千」等の助数詞なしを表す。
    func numericMagnitudeTailCandidates(
        for reading: String,
        magnitudeConsumed: Bool = true
    ) -> [String] {
        if reading.isEmpty {
            return magnitudeConsumed ? [""] : []
        }

        var results: [String] = []

        if let counters = Self.numericCounterSuffixCandidatesByReading[reading] {
            results.append(contentsOf: counters)
        }

        if let fractions = Self.numericFractionSuffixCandidatesByReading[reading] {
            results.append(contentsOf: fractions)
        }

        for magnitude in Self.numericMagnitudeCandidatesByReading
            where reading.hasPrefix(magnitude.reading) {
            let rest = String(reading.dropFirst(magnitude.reading.count))

            for tail in numericMagnitudeTailCandidates(for: rest, magnitudeConsumed: true) {
                results.append(magnitude.candidate + tail)
            }
        }

        return results
    }

    // 単文節#1を連文節より前に出す全読み接辞(2522): 読み末尾がreadingSuffixかつ
    // 単文節#1がsurfaceSuffixで終わるとき、連文節のLM合成(フランス+社 等)より
    // 接辞複合/辞書語(フランス車)を優先する。さん→産 は敬称さん(田中さん)と
    // 衝突するため入れない。
    static let multiClausePromotedWholeReadingAffixes: [(readingSuffix: String, surfaceSuffix: String)] = [
        ("しゃ", "車")
    ]

    public func shouldPromoteSingleBestAboveMultiClause(reading: String, singleBest: String) -> Bool {
        guard reading.count >= 4 else {
            return false
        }
        if Self.multiClausePromotedWholeReadingAffixes.contains(where: { affix in
            reading.hasSuffix(affix.readingSuffix) && singleBest.hasSuffix(affix.surfaceSuffix)
        }) {
            return true
        }
        // 読み全体と一致する辞書語が連文節の 1 区間の上限(12 字)を超えるときは、連文節がその語を 1 ノードに
        // できず必ず分割に負ける(大動脈弁閉鎖不全症 → 大動脈便閉鎖府全焼。3367)。全読み一致の語を先頭に置く
        if reading.count > Self.multiClauseMaxSegmentReadingCount,
            store.systemCandidates(for: reading, mode: .lesDeux).contains(singleBest) {
            return true
        }
        return isPolitePrefixDerivationOfTopStem(reading: reading, singleBest: singleBest)
    }

    // 丁寧接頭辞派生(お+語幹最良: お近く/お名前)が単文節最良のとき、連文節の断片分割
    // (オチ+描く 等)より先頭に置く。全読みを1語で覆う派生ノードは連文節では
    // dictUnknown(8700)+EOS で分割(オチ 7109+描く 1483)に僅差で負けるが、単文節側は
    // 派生として正しく供給できている。語幹表層が語幹読みの最良候補(seed/LM 整列後)で
    // ある場合に限る = お+2位以下の語幹(お地殻)は昇格しない(ユーザ報告 2667)
    func isPolitePrefixDerivationOfTopStem(reading: String, singleBest: String) -> Bool {
        guard singleBest != reading,
            let prefix = Self.politePrefixPassthroughPrefixes.first(where: {
                reading.hasPrefix($0) && singleBest.hasPrefix($0)
            }) else {
            return false
        }
        let stemReading = String(reading.dropFirst(prefix.count))
        let stemSurface = String(singleBest.dropFirst(prefix.count))
        guard stemReading.count >= 2, containsKanji(stemSurface) else {
            return false
        }
        // 読み(終助詞を 1 字除いた読みも)が用言の終止形なら、お は接頭辞でなく用言の頭(おくるわ は 送るわ。
        // 単文節の お郭 が先頭に上がっていた。4125、ユーザ報告)
        var predicateReadings = [reading]
        if let last = reading.last, Self.politePrefixSentenceFinalParticles.contains(last) {
            predicateReadings.append(String(reading.dropLast()))
        }
        if predicateReadings.contains(where: { candidateReading in
            inflectionMetadata(for: candidateReading).classMap.values.contains { $0 != InflectionClass.suru }
        }) {
            return false
        }
        let ajoutVocabulary = store.ajoutVocabulary()
        let initialAjoutVocabulary = store.initialAjoutVocabulary()
        // 全読みが辞書語(お土産 等)なら派生ではなく通常の辞書語同士の勝負に任せる
        let wholeCandidates = candidatesForReading(
            reading,
            ajoutVocabulary: ajoutVocabulary,
            initialAjoutVocabulary: initialAjoutVocabulary,
            systemCandidateMode: .surface
        )
        if wholeCandidates.contains(singleBest) {
            return false
        }
        let stemCandidates = orderedDerivationBaseCandidates(
            candidatesForReading(
                stemReading,
                ajoutVocabulary: ajoutVocabulary,
                initialAjoutVocabulary: initialAjoutVocabulary,
                systemCandidateMode: .surface
            ),
            reading: stemReading
        )
        return stemCandidates.first == stemSurface
    }

    // 名詞に付く生産的な漢字接辞を組み合わせる: 語幹(名詞)+別(種類別)、別+語幹(別会社)。
    // 語幹は漢字を含む候補に限り、1モーラ語幹(区別/差別等の誤分割)は除外する。
    // 辞書語(餞別等)は system 候補が上位に来るため、補完として低めのスコアで併置する。
    func nounKanjiAffixCandidates(
        for reading: String,
        ajoutVocabulary: [String: [String]],
        initialAjoutVocabulary: [String: [String]],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        limit: Int
    ) -> [String] {
        guard reading.count >= 4,
            limit > 0 else {
            return []
        }

        func kanjiStemCandidates(for stemReading: String) -> [String] {
            // 語幹が用言(動詞・形容詞。inflection_classes に登録)なら名詞接辞は付かない
            // (来れる+か→来れる課/可/化/科/下 の無用な合成。ユーザ報告 2700)。
            // サ変名詞(suru)は名詞なので許す(情報+化 等)。
            let classMap = inflectionMetadata(for: stemReading).classMap
            return uniqueCandidates(
                from: candidatesForReading(
                    stemReading,
                    ajoutVocabulary: ajoutVocabulary,
                    initialAjoutVocabulary: initialAjoutVocabulary,
                    systemCandidateMode: systemCandidateMode
                )
            ).filter { candidate in
                guard containsKanjiOrKatakana(candidate) else { return false }
                if let cls = classMap[candidate], cls != "suru" { return false }
                return true
            }
        }

        var derived: [String] = []

        for affix in Self.nounKanjiSuffixAffixCandidatesByReading
            where reading.hasSuffix(affix.reading) {
            let stem = String(reading.dropLast(affix.reading.count))

            // 車 は語幹の読みが 3 かな以上のときだけ(フランス車/日本車/ドイツ車)。2 かなの語幹(ぜん)では 1 字の漢字や
            // カタカナに 車 を付けた意味のない合成(ゼン車/膳車/善車/禅車/然車)ばかりになる(ぜんしゃ の候補に並んでいた。
            // ユーザ指摘 3845)。新車/外車/全車 のような 2 かなの語は辞書にある
            guard stem.count >= (Self.nounKanjiSuffixMinimumStemReadingCount[affix.candidate] ?? 2) else {
                continue
            }

            for candidate in kanjiStemCandidates(for: stem).prefix(6) {
                derived.append(candidate + affix.candidate)
            }
        }

        for affix in Self.nounKanjiPrefixAffixCandidatesByReading
            where reading.hasPrefix(affix.reading) {
            let stem = String(reading.dropFirst(affix.reading.count))

            guard stem.count >= 2 else {
                continue
            }

            for candidate in kanjiStemCandidates(for: stem).prefix(6) {
                derived.append(affix.candidate + candidate)
            }
        }

        return Array(uniqueCandidates(from: derived).prefix(limit))
    }

    func trimmingLeadingNumberPrefix(from text: String) -> String {
        String(text.drop(while: { $0.isNumber }))
    }
}
