import Foundation

// 送り仮名の許容形(終る/取扱う/届 …)の表示制御(2820)。
// 候補列の文字列に対する後段パスで、「漢字列が同じで、かなが片方の部分列」の組(終わる⇄終る)を見つけ、省かれた
// かなの位置から『送り仮名の付け方』(1973 年内閣告示)のどの許容か(語幹の中/複合語の前部要素/名詞化)を判定し、
// グループごとの設定(本則だけ/本則を先に/許容を先に)に従って並べ替え・除去する。
// 区切りを変えないので単文節・連文節・表示層のどの経路の文字列にも一様に効く。DP のコストは触らない。
// 学習済み・追加語彙(手動)の表層はユーザの選択なので対象外(位置を保つ)。行なう だけ使いたいなら 追加語彙 に登録する。
extension KanaKanjiConverter {
    // 通則1 の許容: 活用語尾の前の音節から送れる 6 語(表わす/著わす/現われる/行なう/断わる/賜わる)。
    // この 6 語だけは「長い方」が許容形(本則は 表す/行う …)。漢字+送り始めのかな で照合する
    static let inflectionalKanaTsusoku1LongVariantPairs: Set<String> = ["表わ", "著わ", "現わ", "行な", "断わ", "賜わ"]
    // 通則2 の許容: 送り仮名を省ける 12 語(浮かぶ/生まれる/押さえる/捕らえる/晴れやか/積もる/聞こえる/起こる/落とす/
    // 暮らす/当たる/終わる/変わる)。漢字+省かれるかな で照合し、活用形や派生名詞(当たり/変わり/終わって)にも効く。
    // 語幹の中の送り仮名のゆれはこの 2 つのリストにある語だけを対象にする。辞書には 困まる/謝まる/為め のような
    // 本則より長い誤表記・旧表記もあり、「長い方が本則」を一般則にすると誤表記を守ってしまうため
    static let inflectionalKanaTsusoku2ShortVariantPairs: Set<String> = [
        "浮か", "生ま", "押さ", "捕ら", "積も", "聞こ", "起こ", "落と", "暮ら", "当た", "終わ", "変わ",
        // 通則4 の許容のうち、語の中のかなを省く 代わり(代り)/向かい(向い) も同じ形なのでここに含める
        "代わ", "向か",
        // 告示の許容にはないが、辞書に同じ型の省略形がある語(荒す。荒らされまくり の次に 荒されまくり が並んでいた。3736、ユーザ報告)
        "荒ら",
        // 茹だる/茹る(茹った)も同じ型。らくしょうだった の候補に 楽所茹だった と 楽所茹った が並んでいた(3747、ユーザ指定:
        // 送り仮名が正しい方だけ。本則だけ の設定のときに 茹った を出さない)
        "茹だ"
    ]
    // 告示の許容の表には無いが、辞書に同じ型の組がある語(3805、ユーザ指定: 送り仮名が本則でない候補は抑制する)。
    // 辞書の全読みを走査し、漢字列が同じで語幹の中のかな 1 字だけが違う組(700 型余り)のうち、向きが確かなものを挙げる
    // (3785 は 2 つ以上の読みに現れる組、3789 は 1 つの読みだけの組と 籠もる/嵌まる/吊るす/跨がる/癒やす など両方使われる組)。上の 2 つの表と違い、省かれたかなの後ろにかなが続くときだけ照合する(語末の 1 字を省く形
    // (受け/受、分け/分)は名詞化や人名・部首名の供給と重なり、省かれたかなの後ろが漢字の形(振る舞う/振舞う)は複合語の
    // 前部要素の設定で扱うため)。
    // 平ら(平らか/平か)は 西平らさん/西平さん(姓)を巻き込むので入れない。
    // 短い方が本則でない(合す/上る(あがる)/掛る/過す/逃す(にがす)/立る/繋る)
    static let inflectionalKanaStemShortVariantExtraPairs: Set<String> = [
        "合わ", "上が", "掛か", "明か", "替わ", "曲が", "下が", "止ま", "分か", "詰ま", "下ろ", "溜ま", "泊ま", "向こ", "預か",
        "過ご", "締ま", "逃が", "込め", "住ま", "尽く", "計ら", "兼ね", "飛ば", "揺る", "晴ら", "焦が", "懸か", "延ば", "立て",
        "冷や", "交わ", "覚ま", "澄ま", "留ま", "伸ば", "慣ら", "馴ら", "集ま", "降ろ", "上げ", "決ま", "振る", "散ら", "換え",
        "混じ", "滅ぼ", "恐ろ", "損な", "鳴ら", "抜け", "剥が", "剝が", "醒ま", "透か", "果た", "結わ", "敢え", "聞か", "忌ま",
        "埋も", "悔や", "惜し", "及ぼ", "分け", "掛け", "恥ず", "少な", "済ま", "停ま", "楽し", "替え", "柔ら", "軟ら", "沸か",
        "揚が", "味わ", "暖か", "受け", "大き", "納ま", "関わ", "固ま", "汚ら", "加わ", "枯ら", "肥や", "逆ら", "定ま", "親し",
        "払え", "焦れ", "頼も", "過ぎ", "忙し", "費や", "囚わ", "情け", "懐か", "悩ま", "賑わ", "励ま", "始ま", "巡ら", "更か",
        "膨ら", "踏ま", "隔た", "笑ま", "紛ら", "纏ま", "揺ら", "宜し", "繋が", "摑ま", "掴ま", "転が", "籠も", "篭も", "吊る",
        "嵌ま", "跨が", "癒や", "煌め", "憐れ", "後ろ", "熟せ", "酸っ", "摘ま", "捩じ", "捻じ", "突つ", "腫れ", "蒸か", "仰の",
        "赧ら", "騰が", "挙が", "明ら", "彰ら", "鮮や", "温ま", "暖ま", "危な", "危う", "改ま", "革ま", "荒れ", "癒え",
        "厳め", "勇ま", "弄く", "愛お", "賤し", "訴え", "埋ま", "産ま", "羨ま", "麗ら", "嬉し", "植わ", "大い", "大っ", "冒せ",
        "補え", "置け", "収ま", "治ま", "怖じ", "悍ま", "穏や", "墜と", "躍ら", "夥し", "思え", "想え", "苦し", "映ゆ", "交ざ",
        "愚か", "堕ろ", "顧み", "架か", "係わ", "拘わ", "輝か", "畏ま", "拐か", "悲し", "枯れ", "辛う", "聴こ", "傷つ",
        "遣わ", "燦め", "喰え", "食え", "狂お", "険し", "漕げ", "試み", "異な", "好ま", "細か", "細け", "凝ら", "捜せ", "駈け",
        "魁け", "授か", "騒が", "爽や", "入れ", "鎮ま", "慕わ", "躾け", "淑や", "垂れ", "凌げ", "閉ま", "示せ", "広が", "据え",
        "凄ま", "涼し", "速や", "切な", "切ね", "聳や", "染ま", "逞し", "確か", "携わ", "佇ま", "正し", "愉し", "貯ま", "垂ら",
        "小さ", "小せ", "就い", "尽き", "慎ま", "繫が", "詳ら", "審ら", "冷た", "冷て", "捉ま", "照ら", "遠ざ", "梳か", "閉ざ",
        "鎖ざ", "跳ね", "飛べ", "跳べ", "乏し", "伴え", "行え", "鳴か", "亡く", "嘆か", "投げ", "染め", "名づ", "新し", "艶め",
        "滑ら", "惱ま", "憎ら", "逃げ", "拭え", "脱げ", "願わ", "妬ま", "嫉ま", "惚け", "望ま", "乗っ", "伸び", "飲ま", "呪わ",
        "纏わ", "端く", "羞じ", "恥じ", "働け", "果て", "甚だ", "塡ま", "填ま", "塡め", "晴れ", "化け", "緊ま", "久し", "犇め",
        "引っ", "等し", "均し", "斉し", "鄙び", "響か", "開け", "平た", "扁た", "平て", "扁て", "拡が", "増え", "膨よ", "脹よ",
        "脹ら", "塞が", "応し", "臥せ", "殖や", "増や", "慄わ", "拉げ", "距た", "朗ら", "誇ら", "欲し", "仄め", "亡ぼ", "混ざ",
        "雑ざ", "貧し", "待て", "構え", "定め", "満た", "充た", "見な", "噎せ", "咽せ", "睦ま", "空し", "虚し", "叢が", "珍し",
        "儲か", "若し", "持た", "基づ", "貰え", "洩ら", "和ら", "揺さ", "緩や", "横た", "喜ば", "悦ば", "忘れ", "煩わ", "侘し",
        "当て", "割れ", "降り", "下り", "落ち", "浴び", "滲み", "酬い", "重な", "合え", "少ね"
    ]
    static let inflectionalKanaVowelStemStemKana: Set<Character> = Set("えけげせぜてでねへべぺめれ")
    // 漢字+し で終わる副詞。後ろの語の送り仮名の省略を複合語の後部要素と取り違えない(少し曲っていた。4127)
    static let inflectionalKanaAdverbsBeforeStem: Set<String> = ["少し", "暫し"]
    static let inflectionalKanaStemLongVariantTriples: Set<String> = ["明かる"]
    static let inflectionalKanaListedStemPairs: Set<String> = inflectionalKanaTsusoku1LongVariantPairs.union(inflectionalKanaTsusoku2ShortVariantPairs)
        .union(inflectionalKanaStemShortVariantExtraPairs).union(inflectionalKanaStemLongVariantExtraPairs)
    // 長い方が本則でない(回わす/返えす/汚ない/輝やく/驚ろく/困まる/働らき)
    static let inflectionalKanaStemLongVariantExtraPairs: Set<String> = [
        "回わ", "廻わ", "返え", "帰え", "汚な", "汚ね", "汚た", "止ど", "輝や", "慎し", "労わ", "顕わ", "擽ぐ", "喋べ", "珍ら",
        "嘲け", "新ら", "誤ま", "訝か", "失な", "寛ろ", "陥い", "驚ろ", "難か", "困ま", "叫け", "触わ", "叱か", "湿め", "企ら",
        "呟や", "働ら", "開ら", "閃め", "辱し", "与か", "賢こ", "忝け", "落れ", "穢な", "穢ね", "耽け", "暈か", "出だ", "購な", "明き",
        "呆き", "憬が", "焦せ", "恰か", "謝ま", "併わ", "誘な", "坐わ", "座わ", "忙が", "痒ゆ", "偽わ", "営な", "戒し",
        "彩ど", "承わ", "蠢め", "喪な", "埋ず", "疑ぐ", "俯む", "促が", "呻め", "羨や", "潤お", "煩さ", "浮わ", "抉ぐ", "茂げ",
        "補な", "怠た", "遅そ", "訪ず", "夥だ", "脅や", "喚め", "趣む", "徐ろ", "省り", "顧り", "限ぎ", "掠す", "頑く", "傾む",
        "嘗つ", "必ら", "予ね", "愛い", "躱わ", "覆え", "配ば", "企だ", "決っ", "志ざ", "快よ", "拵ら", "拱ね", "遮ぎ", "逆か",
        "囁や", "寂び", "障わ", "角き", "角く", "暫ら", "示め", "退ぞ", "頗ぶ", "滑べ", "鋭ど", "狭ば", "迫ま", "忙わ", "唆か",
        "耕や", "逞ま", "蓄わ", "漂よ", "戯む", "司ど", "償な", "噤ぐ", "培か", "潰ぶ", "瞑む", "貫ぬ", "尖が", "留ど", "伴な",
        "捉ら", "慰さ", "殴ぐ", "倣ら", "習ら", "粘ば", "罵し", "育く", "運こ", "辱か", "憚か", "偏え", "翻え", "応わ", "葬む",
        "殆ん", "紛ぎ", "瞬た", "免か", "免が", "眩ゆ", "自か", "繕ろ", "漲ぎ", "醜き", "醜く", "群ら", "凭た", "催お", "緩る",
        "甦え", "下だ", "喜こ", "別か", "侘び", "悪る"
    ]
    // 通則4 の許容: 活用のある語から転じた名詞で末尾の送り仮名を省ける語(届け/願い/狩り/答え/問い/祭り/群れ。
    // 曇り/晴れ も告示にあるが天気の 曇/晴 が固定表記なので慣用語として触らない)。長い方(送った方)が本則。
    // 「末尾のかなが省かれた組」を機械的に拾うと 甘い/甘(部首名の供給)、勇む/勇・茂る/茂・渡り/渡(人名)、
    // 香り/香(別の名詞)を巻き込むので、名詞化はこのリストの語に限る
    // 付き/付け/向き/向け/入り/寄り は同じ型の名詞化(色付き/格付け/熟成向き/寒冷地向け/卵入り/軟水寄り。learningBOX 検査 3661 で
    // 色付/格付/向/入/寄 が先頭だった)。受付/日付/作付/番付 などの慣用の形は inflectionalKanaFixedShortForms が守る
    static let inflectionalKanaTsusoku4NominalizedPairs: Set<String> = ["届け", "願い", "狩り", "答え", "問い", "祭り", "群れ",
        "付き", "付け", "向き", "向け", "入り", "寄り"]

    // 慣用で送り仮名を付けない語(通則7)と、活用のある語から転じた名詞で送らない語(通則4 の例外)。
    // 短い形がそのまま本則なので、対になる長い形(受け付け/話し)は別の語(動詞の連用形など)とみなし、この組は触らない。
    // 2 字以上の語は送り仮名を持たない候補に含まれていれば適用(申込書/代金引換/受付係。取扱う/取扱い のように送り仮名が
    // 残る形は動詞の許容形なので対象)。1 字の語は省かれたかなの直前の漢字がその字のとき(話し/次ぎ/何割り/春慶塗りの)に適用。
    // 末尾の「慣用の拡張」は告示にないが一般に固定した表記(入口/締切/振込、天気の 晴/曇)で、初期設定(許容を出さない)
    // で消えると困る語。ここは運用で増減してよい
    static let inflectionalKanaFixedShortForms: Set<String> = [
        // 通則4 例外(送り仮名を付けない名詞)
        "謡", "虞", "趣", "氷", "印", "頂", "帯", "畳", "卸", "煙", "恋", "志", "次", "隣", "富", "恥", "話", "光", "舞",
        "折", "係", "掛", "組", "肥", "並", "巻", "割",
        // 通則7 (1) 特定の領域で慣用が固定した語(工芸品の 織/染/塗/彫/焼 を含む)
        "関取", "頭取", "取締役", "事務取扱", "織", "染", "塗", "彫", "焼",
        "書留", "気付", "切手", "消印", "小包", "振替", "切符", "踏切", "請負",
        "売値", "買値", "仲買", "歩合", "両替", "割引", "組合", "手当", "倉敷料", "作付", "売上", "貸付", "借入", "繰越",
        "小売", "積立", "取扱", "取次", "取引", "乗換", "乗組", "引受", "引換", "振出", "待合", "見積", "申込",
        // 通則7 (2) 一般に慣用が固定した語
        "奥書", "木立", "子守", "献立", "座敷", "試合", "字引", "場合", "羽織", "葉巻", "番組", "番付", "日付", "水引",
        "物置", "物語", "役割", "屋敷", "夕立", "割合", "合図", "合間", "植木", "置物", "織物", "貸家", "敷石", "敷地",
        "敷物", "立場", "建物", "並木", "巻紙", "受付", "受取", "浮世絵", "絵巻物", "仕立屋",
        // 慣用の拡張(告示外)
        "入口", "出口", "締切", "振込", "手続", "晴", "曇",
        // 和装で固定した語(告示外)。振り袖/留め袖/打ち掛け の許容形と見て、初期設定で 振袖/留袖/打掛 が出なかった
        // (references/kimono.plist に登録しても消えていた。3876、ユーザ指定)
        "振袖", "留袖", "打掛",
        // 料理名で固定した語(告示外)。刺し身 の許容形と見て、初期設定で 刺身 が消えていた(4120、ユーザ指定: 焼鳥 と同じく 刺身 を先に)
        "刺身"
    ]
    // 送り仮名を付けないのが普通の名詞(4258)。本則だけ の設定(初期設定)で 隙き間/迷い子/指し図/産ぶ声/流れ山 の許容形と見て、
    // 隙間/迷子/指図/産声/流山 が候補から消えていた(すきま の並びを直す途中で見つけた)。活用しないので助詞が続いても守る。
    // 告示と 公用文の表記の表(覚書/挿絵/貸方/売主/詰所/履物/払戻金/引込線 など)、一般の辞書の見出し、固有名から選んだ。
    // 落ち葉/入り江/押し入れ/貸し切り のように送るほうが普通の語は入れない
    static let inflectionalKanaFixedNounForms: [String] = [
        "隙間", "終値", "始値", "迷子", "指図", "合言葉", "産声", "境目", "続柄", "浮世", "有明", "生粋", "読売", "流山",
        "挿絵", "漬物", "引数", "覚書", "成金", "切妻", "山吹", "手甲", "切子", "生贄", "売主", "買主", "貸方", "借方",
        "履物", "詰所", "払戻金", "引込線", "取説", "釣鐘", "釣具", "貸金庫", "星取表", "詰碁", "呼子", "持分", "持株", "乗合",
        "入母屋", "両側", "化学", "飲料", "飼料", "本当", "濃口", "貸本",
        "咳止"  // 咳止め が 咳き止め の許容形と見られて消えていた(4260)
    ]
    // 振袖/留袖/打掛 も活用しない名詞。振袖を着る が 振り袖を着る の許容形と見られ、表示側の 2 回目の適用で
    // 振り袖を着る が前に出ていた(3884、ユーザ報告。設定が 名詞化=本則を先に の端末だけ)
    private static let inflectionalKanaNounOnlyFixedShortForms: [String] = ["入口", "出口", "振袖", "留袖", "打掛", "刺身"]
        + inflectionalKanaFixedNounForms
    private static let inflectionalKanaSuruConjugationHeads: [String] = [
        "する", "した", "して", "しな", "しま", "しよ", "しろ", "しそ", "しち", "しと", "すれ", "され", "させ", "せず"
    ]
    private static let inflectionalKanaFixedShortFormsMultiChar: [String] = inflectionalKanaFixedShortForms.filter { $0.count >= 2 }
    private static let inflectionalKanaFixedShortFormSingleChars: Set<Character> = Set(
        inflectionalKanaFixedShortForms.filter { $0.count == 1 }.compactMap(\.first)
    )

    // 複合語の前部要素として省かれる送り仮名は 取(り)扱う/打(ち)合わせ/引(っ)越し のような活用語尾の断片で、
    // 助詞ではない。山に登る⇄山登る のような組を送り仮名のゆれと誤認しないための除外
    private static let inflectionalKanaNeverOmittedKana: Set<Character> = Set("にをがはのとでへもやかてね")
    private static let inflectionalKanaNumeralKanji: Set<Character> = Set("一二三四五六七八九十百千万")

    private static func isHiragana(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        return (0x3041...0x309F).contains(scalar.value)
    }

    private static func isKanji(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
            || scalar.value == 0x3005  // 々
    }

    struct InflectionalKanaVariantRelation {
        let standard: String
        let variant: String
        let group: InflectionalKanaVariantGroup
    }

    // short の omittedAt(省かれたかなが入る位置)が、送らないのが普通の名詞(入口/隙間)の中か末尾にあるか
    private static func isInsideFixedNoun(short: [Character], shortString: String, omittedAt position: Int) -> Bool {
        inflectionalKanaNounOnlyFixedShortForms.contains { form in
            guard shortString.contains(form) else { return false }
            let characters = Array(form)
            return (max(0, position - characters.count)..<max(0, position)).contains { start in
                start + characters.count <= short.count && Array(short[start..<(start + characters.count)]) == characters
            }
        }
    }

    // 2 候補が送り仮名のゆれの組なら(本則, 許容形, グループ)を返す。漢字列(ひらがな以外の文字列)が同じで
    // 短い方が長い方の部分列、省かれた文字がすべてひらがな、各省略字の直前が漢字か省略字であること。
    // 本則の向き: 通則1 の 6 語は短い方、通則2/4 のリスト語と複合語の前部要素は長い方(送った方)が本則
    static func inflectionalKanaVariantRelation(_ a: String, _ b: String) -> InflectionalKanaVariantRelation? {
        guard a != b else { return nil }
        let (long, short) = a.count >= b.count ? (Array(a), Array(b)) : (Array(b), Array(a))
        guard long.count > short.count, long.contains(where: isKanji) else { return nil }
        // 部分列照合(左から貪欲)。省略位置を集める
        var removed: [Int] = []
        var shortIndex = 0
        for (index, character) in long.enumerated() {
            if shortIndex < short.count, short[shortIndex] == character {
                shortIndex += 1
            } else {
                guard isHiragana(character) else { return nil }
                removed.append(index)
            }
        }
        guard shortIndex == short.count, !removed.isEmpty, removed.count <= 3 else { return nil }
        // 省略字は漢字の直後(または省略字の連続)に限る。助詞は送り仮名として省かれない。
        // 直前の漢字が 1 字の慣用語(話/次/割/塗 …)なら対象外
        var previousRemoved = -2
        for index in removed {
            let precededByKanji = index > 0 && isKanji(long[index - 1])
            guard precededByKanji || previousRemoved == index - 1 else { return nil }
            if precededByKanji {
                // 数詞+つ(三つ井→三井)は活用語尾の送り仮名ではない。三井 の側を許容形として落としていた(3563)
                if long[index] == "つ", inflectionalKanaNumeralKanji.contains(long[index - 1]) {
                    return nil
                }
                // 助詞と同じかな(か/が/も/て/ね)でも、語幹の中の組として表にある語(上がる/上る、分かる/分る、籠もる/籠る)は照合する
                // (3789。表に載せても、この門番で落ちて効いていなかった)。後ろにかなが続くときだけ
                let listedStemPair = removed.count == 1 && index + 1 < long.count && isHiragana(long[index + 1])
                    && inflectionalKanaListedStemPairs.contains(String(long[(index - 1)...index]))
                    // 名詞の 向かい/向い は seed で 向い を先頭にしてあるので触らない(むかい)。向かう/向う は対象
                    && !(long[index - 1] == "向" && long[index] == "か" && long[index + 1] == "い")
                if (inflectionalKanaNeverOmittedKana.contains(long[index]) && !listedStemPair)
                    || inflectionalKanaFixedShortFormSingleChars.contains(long[index - 1]) {
                    return nil
                }
            }
            previousRemoved = index
        }
        let shortString = String(short)
        let longString = String(long)
        // 入口/出口 は活用しない名詞なので、助詞が続いても(入口に/出口から)固定表記。下の判定は 全漢字の短い形だけが対象で、
        // 入口に の に で外れ 入口に が許容形として落ち 入り口に だけになっていた(3617、ユーザ報告: いりぐちに)
        // 外すのは、省かれたかなが その語の中にあるときだけ。文のどこかに語があるだけで外すと、両側から取囲んで の 取囲んで まで
        // 本則だけ の設定で残った(4258)
        if removed.enumerated().allSatisfy({ isInsideFixedNoun(short: short, shortString: shortString, omittedAt: $0.element - $0.offset) }) {
            return nil
        }
        if !short.contains(where: isHiragana), inflectionalKanaFixedShortFormsMultiChar.contains(where: { shortString.contains($0) }) {
            return nil
        }
        // 慣用で送らない名詞+サ変(受付する/取引しない)も名詞の固定表記。受け付けする の許容形とみなして
        // 本則だけ で消していた(3772、ユーザ判定で 受付する を並べても出なかった)。取扱う のような動詞は対象のまま
        if inflectionalKanaFixedShortFormsMultiChar.contains(where: { form in
            guard let range = shortString.range(of: form) else { return false }
            let rest = shortString[range.upperBound...]
            return inflectionalKanaSuruConjugationHeads.contains(where: { rest.hasPrefix($0) })
        }) {
            return nil
        }
        // 通則1 の 6 語(表わす 等)は長い方が許容形
        if removed.count == 1, removed[0] > 0,
            inflectionalKanaTsusoku1LongVariantPairs.contains(String(long[(removed[0] - 1)...removed[0]])) {
            return InflectionalKanaVariantRelation(standard: shortString, variant: longString, group: .stemInternal)
        }
        // 通則2 の 12 語(終わる 等)は短い方が許容形
        if removed.count == 1, removed[0] > 0,
            inflectionalKanaTsusoku2ShortVariantPairs.contains(String(long[(removed[0] - 1)...removed[0]])) {
            return InflectionalKanaVariantRelation(standard: longString, variant: shortString, group: .stemInternal)
        }
        // 告示の表に無い、語幹の中の組(定数コメント参照。3805)。省かれたかなの後ろにかなが続くときだけ
        if removed.count == 1, removed[0] > 0, removed[0] + 1 < long.count, isHiragana(long[removed[0] + 1]) {
            let key = String(long[(removed[0] - 1)...removed[0]])
            // 同じ 2 字で向きが逆の語(明かす/明す は長い方が本則、明かるい/明るい は短い方が本則)は 3 字で見分ける
            if removed[0] + 1 < long.count,
                inflectionalKanaStemLongVariantTriples.contains(String(long[(removed[0] - 1)...(removed[0] + 1)])) {
                return InflectionalKanaVariantRelation(standard: shortString, variant: longString, group: .stemInternal)
            }
            if inflectionalKanaStemShortVariantExtraPairs.contains(key) {
                // 複合語の後部要素(組み合わせ/組み合せ、打ち合わせ/打ち合せ、待ち合わせ/待合せ)は、複合語の送り仮名の省略として
                // 複合語の設定で扱う(3789、ユーザ指定: 慣用の表に 1 語ずつ足すより 複合語 の括りで。語幹の中=本則だけ の設定で
                // 組み合せ/組合せ が消えていた)。省かれたかなの漢字の前に、同じ語の別の漢字(送り仮名 1 字を挟んでもよい)があるとき
                let kanjiIndex = removed[0] - 1
                // 下一段の語幹のかな(取り上げる/取り上る、押し込める/押し込る)を省いた形は許容でなく誤りなので、複合語でも出さない
                // 前が副詞(少し/暫し)や形容詞の連用形(早く/よく)のときは別の語なので複合語でない(少し曲っていた が 複合語の
                // 設定で 2 番めに出ていた。4127、ユーザ報告)
                let isAdverbBefore = kanjiIndex >= 2 && isHiragana(long[kanjiIndex - 1])
                    && (long[kanjiIndex - 1] == "く"
                        || inflectionalKanaAdverbsBeforeStem.contains(String(long[(kanjiIndex - 2)..<kanjiIndex])))
                let isCompoundRear = !inflectionalKanaVowelStemStemKana.contains(long[removed[0]])
                    && kanjiIndex >= 1 && !isAdverbBefore && (isKanji(long[kanjiIndex - 1])
                    || (kanjiIndex >= 2 && isHiragana(long[kanjiIndex - 1]) && isKanji(long[kanjiIndex - 2])))
                return InflectionalKanaVariantRelation(
                    standard: longString, variant: shortString, group: isCompoundRear ? .compoundFront : .stemInternal)
            }
            if inflectionalKanaStemLongVariantExtraPairs.contains(key) {
                return InflectionalKanaVariantRelation(standard: shortString, variant: longString, group: .stemInternal)
            }
        }
        // 複合語の前部要素: 省略字の直後に漢字が続く(取り|扱う、打ち|合わせ)。長い方が本則
        if removed.contains(where: { index in index + 1 < long.count && isKanji(long[index + 1]) }) {
            return InflectionalKanaVariantRelation(standard: longString, variant: shortString, group: .compoundFront)
        }
        // 名詞化の省略: 通則4 のリスト語の末尾のかなが省かれる(届け/届、お届け/お届)
        if removed.count == 1, removed[0] == long.count - 1, removed[0] > 0,
            inflectionalKanaTsusoku4NominalizedPairs.contains(String(long[(removed[0] - 1)...removed[0]])) {
            return InflectionalKanaVariantRelation(standard: longString, variant: shortString, group: .nominalized)
        }
        // それ以外(困った/困まった、甘い/甘、茂る/茂、香り/香 …)はリスト外なので触らない
        return nil
    }

    // 名詞化のリスト語(付き/向け/寄り/狩り …)の読みのかなを省いた表記に、送り仮名を補った形。
    // 色付/軟水寄/寒冷地向/鷹狩/レーズン入 は辞書の 1 語(または連文節の 1 ノード)で、本則の形が候補に無いため
    // 下の組分けでは並べ替えられなかった(learningBOX 検査 3666)。候補の漢字・カタカナの塊を読みに対応づけ、
    // 塊の末尾の字がリスト語の漢字で、その塊の読みがリスト語の読み(つき/むけ …)で終わり、後ろに送り仮名が続かないときだけ補う。
    // 受付/気付/番付 などの固定の形は補わない
    private static let inflectionalKanaNominalizedKanaReadings: [Character: [(kana: Character, readings: [String])]] = [
        "付": [("き", ["つき", "づき"]), ("け", ["つけ", "づけ"])],
        "向": [("き", ["むき"]), ("け", ["むけ"])],
        "入": [("り", ["いり"])],
        "寄": [("り", ["より"])],
        "狩": [("り", ["かり", "がり"])],
        "届": [("け", ["とどけ"])],
        "願": [("い", ["ねがい"])],
        "答": [("え", ["こたえ"])],
        "問": [("い", ["とい"])],
        "祭": [("り", ["まつり"])],
        "群": [("れ", ["むれ"])],
        // 和え(レモン果汁和/胡麻和 だった。learningBOX 検査 3671)
        "和": [("え", ["あえ"])],
        // 木桶仕込み/生産者直詰め/蔵出し/抽出度合い/花振い(learningBOX 検査 3677、ユーザ判定)
        "込": [("み", ["こみ", "ごみ"])],
        "詰": [("め", ["つめ", "づめ"])],
        "出": [("し", ["だし"])],
        "合": [("い", ["あい"])],
        "振": [("い", ["ふるい", "ぶるい"])],
        "取": [("り", ["とり", "どり"])]
    ]
    // 補わない語(本則が送らない形、地名)。字ごとの条件は inflectionalKanaNominalizedRestrictedHeads
    private static let inflectionalKanaNominalizedExcludedHeads: [String] = ["具合", "缶詰", "鳥取", "橋詰", "手合"]
    // 字によっては補う語を限る(取 は 板目取/柾目取/木取 だけ。名取/香取 などの地名・人名を巻き込まない)
    private static let inflectionalKanaNominalizedRestrictedHeads: [Character: [String]] = ["取": ["板目取", "柾目取", "木取"]]
    // 語の途中で送り仮名が省かれる複合語(運送人渡条件/運賃込条件)。読みにその部分の読みがあるときだけ補う
    private static let inflectionalKanaInnerRestorations: [(short: String, long: String, reading: String)] = [
        ("渡条件", "渡し条件", "わたしじょうけん"), ("込条件", "込み条件", "こみじょうけん")
    ]

    static func nominalizedInflectionalKanaRestored(_ candidate: String, reading: String) -> String? {
        var innerRestored = candidate
        for entry in inflectionalKanaInnerRestorations where innerRestored.contains(entry.short) && reading.contains(entry.reading) {
            innerRestored = innerRestored.replacingOccurrences(of: entry.short, with: entry.long)
        }
        if innerRestored != candidate {
            return nominalizedInflectionalKanaRestored(innerRestored, reading: reading) ?? innerRestored
        }
        let characters = Array(candidate)
        guard characters.contains(where: { inflectionalKanaNominalizedKanaReadings[$0] != nil }) else { return nil }
        // 塊(ひらがなの連続/それ以外の連続)に分ける
        // 漢字とカタカナの境目でも分ける(表記付テーブルワイン/レーズン入ブリオッシュ の 付・入 を塊の末尾にする)
        var runs: [(isHiragana: Bool, start: Int, end: Int)] = []
        var lastClass = -1
        for (index, character) in characters.enumerated() {
            let hiragana = isHiragana(character)
            let characterClass = hiragana ? 0 : (isKanji(character) ? 1 : 2)
            defer { lastClass = characterClass }
            if let last = runs.last, last.isHiragana == hiragana, hiragana || lastClass != 1 || characterClass == 1 {
                runs[runs.count - 1].end = index + 1
            } else {
                runs.append((hiragana, index, index + 1))
            }
        }
        let readingCharacters = Array(reading)
        // ひらがなの塊とカタカナだけの塊は読みと一字一字一致させる(カタカナはひらがなに直す)。それ以外は 1 字以上
        let literals: [[Character]?] = runs.map { run in
            let slice = characters[run.start..<run.end]
            if run.isHiragana { return Array(slice) }
            var converted: [Character] = []
            for character in slice {
                guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else { return nil }
                if (0x30A1...0x30F6).contains(scalar.value), let hiragana = Unicode.Scalar(scalar.value - 0x60) {
                    converted.append(Character(hiragana))
                } else if scalar.value == 0x30FC {
                    converted.append(character)
                } else {
                    return nil
                }
            }
            return converted
        }
        // 各塊が読みのどこからどこまでかを求める
        var failed = Set<Int>()
        var spans: [Range<Int>] = []
        func align(_ runIndex: Int, _ position: Int) -> Bool {
            if runIndex == runs.count { return position == readingCharacters.count }
            let key = runIndex * 1024 + position
            if failed.contains(key) { return false }
            if let literal = literals[runIndex] {
                let length = literal.count
                if position + length <= readingCharacters.count,
                    Array(readingCharacters[position..<(position + length)]) == literal {
                    spans.append(position..<(position + length))
                    if align(runIndex + 1, position + length) { return true }
                    spans.removeLast()
                }
            } else if position < readingCharacters.count {
                for end in (position + 1)...readingCharacters.count {
                    spans.append(position..<end)
                    if align(runIndex + 1, end) { return true }
                    spans.removeLast()
                }
            }
            failed.insert(key)
            return false
        }
        guard readingCharacters.count < 1024, align(0, 0) else { return nil }
        var result = characters
        var inserted = 0
        for (runIndex, run) in runs.enumerated() where !run.isHiragana && run.end - run.start >= 2 {
            let last = characters[run.end - 1]
            guard let options = inflectionalKanaNominalizedKanaReadings[last] else { continue }
            let runReading = String(readingCharacters[spans[runIndex]])
            let matches = options.filter { option in option.readings.contains(where: { runReading.hasSuffix($0) }) }
            guard matches.count == 1, let kana = matches.first?.kana else { continue }
            if runIndex + 1 < runs.count, characters[runs[runIndex + 1].start] == kana { continue }
            let head = String(characters[run.start..<run.end])
            if inflectionalKanaFixedShortForms.contains(where: { head.hasSuffix($0) }) { continue }
            if inflectionalKanaNominalizedExcludedHeads.contains(where: { head.hasSuffix($0) }) { continue }
            if let allowed = inflectionalKanaNominalizedRestrictedHeads[last], !allowed.contains(where: { head.hasSuffix($0) }) { continue }
            result.insert(kana, at: run.end + inserted)
            inserted += 1
        }
        return inserted > 0 ? String(result) : nil
    }

    // 名詞化の省略形に本則の形を補う。並びは 名詞化 の設定に従う(本則だけ=置き換え、本則を先に/許容を先に=両方)。
    // 学習済みの表記は補わない(ユーザが選んだ形)
    private func restoringNominalizedInflectionalKana(reading: String, in candidates: [String]) -> [String] {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)
        let learned = Set(store.learnedDictionary()[normalizedReading] ?? [])
        let mode = inflectionalKanaVariantPreference.mode(for: .nominalized)
        var result: [String] = []
        var changed = false
        for candidate in candidates {
            guard !learned.contains(candidate),
                let restored = Self.nominalizedInflectionalKanaRestored(candidate, reading: normalizedReading) else {
                result.append(candidate)
                continue
            }
            changed = true
            switch mode {
            case .standardOnly: result.append(restored)
            case .standardFirst: result.append(contentsOf: [restored, candidate])
            case .permittedFirst: result.append(contentsOf: [candidate, restored])
            }
        }
        return changed ? uniqueCandidates(from: result) : candidates
    }

    // 候補を、漢字列(ひらがなを除いた文字列)が同じものどうしの組に分ける。値は候補の位置(並び順)。
    // ひらがなだけの候補は組に入れない。applyInflectionalKanaVariantPreference が 2 回同じループを書いていた(3842)
    private static func kanjiSkeletonBuckets(of candidates: [String]) -> [String: [Int]] {
        var buckets: [String: [Int]] = [:]
        for (index, candidate) in candidates.enumerated() {
            let skeleton = String(candidate.filter { !Self.isHiragana($0) })
            guard !skeleton.isEmpty else { continue }
            buckets[skeleton, default: []].append(index)
        }
        return buckets
    }

    public func applyInflectionalKanaVariantPreference(reading: String, to inputCandidates: [String]) -> [String] {
        var candidates = restoringNominalizedInflectionalKana(reading: reading, in: inputCandidates)
        guard candidates.count >= 2 else {
            return candidates
        }
        let preference = inflectionalKanaVariantPreference
        // 漢字列(ひらがなを除いた文字列)で組分け。2 つ以上の候補が集まった組だけ調べる
        var buckets = Self.kanjiSkeletonBuckets(of: candidates)
        var candidateBuckets = buckets.values.filter { $0.count >= 2 }
        guard !candidateBuckets.isEmpty else {
            return candidates
        }
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)
        // 学習済みと追加語彙(手動)の表記はユーザの選択なので設定に関わらず守る。追加語彙の動詞は活用形も
        // 派生される(行なう→行なって)ので、読みと表記の語幹(末尾 1 字を落としたもの)が一致する候補も守る
        // 連文節の結合結果(醗酵を行なう)では登録語が文中に来るので、読みの接頭一致ではなく
        // 「読みのどこかに登録読みの語幹が含まれ、候補表層にその語幹が含まれる」で守る(2881、ユーザ報告)。
        // 以前は読みが登録読みで始まる場合しか守らず、追加語彙の 行なう が本則 行う の後ろへ動かされていた
        var protected = Set(store.learnedDictionary()[normalizedReading] ?? [])
        var protectedStems: [String] = []
        for (ajoutReading, surfaces) in store.ajoutVocabulary() {
            if ajoutReading == normalizedReading {
                protected.formUnion(surfaces)
                continue
            }
            guard ajoutReading.count >= 3, normalizedReading.contains(ajoutReading.dropLast()) else { continue }
            // 語幹に漢字が残るものだけ。しな乃(しなの)の語幹 しな が 〜しない の全候補を守り、取引きしない 等の
            // 許容形が 本則だけ でも残っていた(3772)
            // 末尾を落とすのは かな で終わる語(活用する語)だけ。漢字で終わる語(裁断機=さいだんき)の末尾を落とすと 裁断 を含む
            // 候補が全部守られ、こまかくさいだんされた に 細く裁断された(細かく の送り仮名違い)が残った(4235)。
            // 漢字で終わる語は、読みも表記も丸ごと含むときだけ守る
            let containsWholeReading = normalizedReading.contains(ajoutReading)
            for surface in surfaces where surface.count >= 2 {
                let endsWithKana = surface.last.map { ("ぁ"..."ゖ").contains($0) } ?? false
                guard endsWithKana || containsWholeReading else { continue }
                let stem = endsWithKana ? String(surface.dropLast()) : surface
                if stem.contains(where: Self.isKanji) {
                    protectedStems.append(stem)
                }
            }
        }
        func isProtected(_ candidate: String) -> Bool {
            protected.contains(candidate) || protectedStems.contains(where: { candidate.contains($0) })
        }
        // 守る表記(追加語彙の 行なう 等)と送り仮名だけが違う候補が前にあれば、守る表記をその位置へ上げる(3658、ユーザ指定)。
        // 守るだけでは順位は変わらず、圧搾を行ない が 圧搾を行い(連文節の最良)の 4 番目だった。単文節は seed で 行ない が先
        // (candidates は先頭で var にした)
        let bucketMembers = candidateBuckets.map { $0.map { candidates[$0] } }
        for members in bucketMembers {
            for i in members.indices {
                for j in members.indices where j > i {
                    let earlier = members[i], later = members[j]
                    guard isProtected(later), !isProtected(earlier),
                        Self.inflectionalKanaVariantRelation(earlier, later) != nil,
                        let from = candidates.firstIndex(of: later), let to = candidates.firstIndex(of: earlier), from > to else {
                        continue
                    }
                    candidates.remove(at: from)
                    candidates.insert(later, at: to)
                }
            }
        }
        if candidates.count != Set(candidates).count {
            candidates = uniqueCandidates(from: candidates)
        }
        buckets = Self.kanjiSkeletonBuckets(of: candidates)
        candidateBuckets = buckets.values.filter { $0.count >= 2 }

        // 許容形 → (本則, グループ)。本則は連鎖(取り扱い→取扱い→取扱)の根へ辿る
        var relationByVariant: [String: InflectionalKanaVariantRelation] = [:]
        for bucket in candidateBuckets {
            for i in bucket.indices {
                for j in bucket.indices where j > i {
                    let a = candidates[bucket[i]], b = candidates[bucket[j]]
                    guard !isProtected(a), !isProtected(b),
                        let relation = Self.inflectionalKanaVariantRelation(a, b) else { continue }
                    if let existing = relationByVariant[relation.variant], existing.standard.count >= relation.standard.count {
                        continue
                    }
                    relationByVariant[relation.variant] = relation
                }
            }
        }
        guard !relationByVariant.isEmpty else {
            return candidates
        }
        func root(of surface: String) -> String {
            var current = surface
            var hops = 0
            while let relation = relationByVariant[current], hops < 4 {
                current = relation.standard
                hops += 1
            }
            return current
        }

        var result: [String] = []
        var inserted = Set<String>()
        // 本則の前に置く許容形(許容を先に)
        var variantsBefore: [String: [String]] = [:]
        // 本則の直後に置く許容形(本則を先に)
        var variantsAfter: [String: [String]] = [:]
        for candidate in candidates {
            guard let relation = relationByVariant[candidate] else { continue }
            let standard = root(of: candidate)
            switch preference.mode(for: relation.group) {
            case .standardOnly:
                continue
            case .standardFirst:
                variantsAfter[standard, default: []].append(candidate)
            case .permittedFirst:
                variantsBefore[standard, default: []].append(candidate)
            }
        }
        // 組(本則+許容形)は、その組の最初のメンバーが現れた位置にまとめて出す。以前は許容形を飛ばして
        // 本則の位置で出していたため、最良候補が許容形(醗酵を行なう)だと組ごと本則(3 位)の位置まで
        // 落ち、無関係な 2 位(発行を行なう)が先頭に繰り上がっていた(2880)
        func emitGroup(standard: String) {
            for variant in variantsBefore[standard] ?? [] where inserted.insert(variant).inserted {
                result.append(variant)
            }
            if inserted.insert(standard).inserted {
                result.append(standard)
            }
            for variant in variantsAfter[standard] ?? [] where inserted.insert(variant).inserted {
                result.append(variant)
            }
        }
        for candidate in candidates {
            if inserted.contains(candidate) {
                continue
            }
            if relationByVariant[candidate] != nil {
                // 本則のみの設定でも、許容形が現れた位置に本則を出す(順位を保つ)。許容形だけを捨てると
                // 最良候補(醗酵を行なう)が消えて本則が 3 位の位置に落ち、無関係な 2 位が先頭になる
                emitGroup(standard: root(of: candidate))
                continue
            }
            emitGroup(standard: candidate)
        }
        return result
    }
}
