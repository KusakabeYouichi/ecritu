import Foundation

/// ライヴ変換の表示で、続きやすい語の途中の末尾をかなで止める判断(Mac 版だけ)。
/// してく が して区、してくだ が して管 のように、打ちかけの末尾が漢字 1 字ほどに化けて見えるのを防ぐ。
/// 表は表示だけに使い、変換と確定には使わない(確定は今までどおり変換の 1 位)
enum LiveTailHold {
    /// て・で の後にだけ続く、補助の語(考えて います、送って くれる、食べて みる)。
    /// て・で 以外の後では止めない(それは 今、部屋に 居る、映画を 見 を邪魔しない)。足し引きはまとまりごとに行なう
    static let auxiliaryContinuations: [String] = [
        // 授受(ください・くださる は continuations)
        "くれる", "くれた", "くれて", "もらう", "もらえる", "あげる",
        // 補助の動詞
        "しまう", "しまった", "しまいます", "おく", "おいて", "おきます", "みる", "みます", "みた",
        "いく", "いきます", "くる", "きます", "きた",
        // 進行
        "いる", "います", "いました", "いません", "いない", "いた", "いて", "おります", "おりました",
    ]

    /// どこにでも続く、活用語尾や助動詞などのかなの語(ありがとう ございます、横浜市に する、学生 でした、勉強 します)。
    /// ひらがなの後なら途中のどこでも止め、漢字・カタカナの後は途中が 2 字以上のときだけ止める(mayHold)。
    /// なかった・なければ・なくて は入れない(なか が 部屋の 中 を止めるため。本物の変換で確かめた 2026-12-04)
    static let continuations: [String] = [
        // 存在
        "ある", "あります", "ありました", "ありません",
        // 丁寧・断定
        "ございます", "ございました", "ます", "ました", "ません", "ましょう", "です", "でした", "でしょう",
        "だった", "だろう",
        // する・できる
        "する", "します", "しました", "しません", "した", "して", "しない", "される", "させる",
        "できる", "できます", "できない", "できた",
        // なる
        "なる", "なります", "なりました", "なった", "なって", "ならない",
        // 〜になる(にな が ニナ に化ける。2026-12-09)
        "になる", "になります", "になりました", "になった", "になって", "にならない",
        // 否定・願望
        "ない", "たい", "たかった", "たくない",
        // 接続など
        "から", "ので", "のに", "けれど", "けど", "ながら", "かもしれない", "かもしれません",
        // 依頼(て・で の後に限らない: お待ち ください、お知らせ ください、確認 ください、ご覧 ください)
        "ください", "くださる",
    ]

    /// 語の真の接頭辞(語そのものより短いもの)の集まり
    private static func properPrefixes(of words: [String]) -> Set<String> {
        var prefixes = Set<String>()
        for word in words {
            for length in stride(from: 1, to: word.count, by: 1) {
                prefixes.insert(String(word.prefix(length)))
            }
        }
        return prefixes
    }

    private static let generalPrefixes = properPrefixes(of: continuations)
    private static let auxiliaryPrefixes = properPrefixes(of: auxiliaryContinuations)

    /// 止める末尾の長さの上限(表の最長の語の長さ − 1)
    private static let longestHeldLength = ((continuations + auxiliaryContinuations).map(\.count).max() ?? 1) - 1

    /// 漢字・カタカナの後で止める末尾の長さの下限。1 字は止めない(日本 語、横浜 市、新宿 区、文 化 を止めてしまう)
    private static let shortestHeldLengthAfterNonHiragana = 2

    /// 未確定の頭から続く語を打っているときに止める長さの下限。1 字(で、し、く)は止めない
    private static let shortestHeldLengthAtStart = 2

    /// 読みの末尾 k 字がどちらかの表の語の真の接頭辞になる k を、長い順に返す
    static func heldTailLengths(of reading: String) -> [Int] {
        let upper = min(longestHeldLength, reading.count)
        guard upper >= 1 else { return [] }
        return stride(from: upper, through: 1, by: -1).filter {
            let tail = String(reading.suffix($0))
            return generalPrefixes.contains(tail) || auxiliaryPrefixes.contains(tail)
        }
    }

    /// tail の手前(base の最後の字)がこの字のとき、tail で止めてよいか。
    /// - ひらがなの後: どこにでも続く語の途中ならどこでも。補助の語の途中だけなら て・で の後
    /// - 漢字・カタカナの後: どこにでも続く語の途中で、2 字以上のとき(学生 でし、勉強 しま、確認 くだ)
    ///   (漢字には、繰り返しの 々 と漢数字を含む: 人々 でし、三人 でし)
    /// - そのほか(算用数字・記号・ラテン文字)の後: 止めない
    private static func mayHold(tail: String, after last: Character) -> Bool {
        if last.isHiragana {
            return generalPrefixes.contains(tail)
                || (auxiliaryPrefixes.contains(tail) && (last == "て" || last == "で"))
        }
        guard last.isIdeograph || last == "々" || last.isKatakana else { return false }
        return tail.count >= shortestHeldLengthAfterNonHiragana && generalPrefixes.contains(tail)
    }

    /// 止める形の候補: best = base + X、読み = readingBefore + tail
    struct Candidate: Equatable {
        var base: String
        var tail: String
        var readingBefore: String

        var baseIsAllHiragana: Bool { base.allSatisfy(\.isHiragana) }
    }

    /// 変換を呼ばずに決められる条件を通る組を、試す順(k の長い順、その中で j の短い順)に返す。
    /// R の末尾 k 字(tail)が表の語の真の接頭辞で、best が base + X(X は j 字、j <= k)の形。
    /// R から tail を除いた R' が空のとき(未確定の頭から続く語を打っているとき: でし → 弟子、にな → ニナ)は、
    /// R がどこにでも続く語の途中で 2 字以上なら、R 全体をかなで止める(base は空。1 字の で・し は止めない。ユーザ指定 2026-12-09)。
    /// それ以外で base が空になる形は除く。
    /// base の最後の字と tail の組は mayHold で絞る(漢字・カタカナの後の 1 字=日本 ご、横浜 し は除く。
    /// 補助の語の途中にしか当たらない tail は、base が て・で で終わるときだけ)。
    /// X の最後の字は漢字かカタカナ(学校に 行き は除く。tail はかななので、X が tail のままの形もこれで除かれる。
    /// カタカナは 学生にな → 学生ニナ のような化け方。2026-12-09)
    static func candidates(reading: String, best: String) -> [Candidate] {
        var found: [Candidate] = []
        for k in heldTailLengths(of: reading) {
            let tail = String(reading.suffix(k))
            let readingBefore = String(reading.dropLast(k))
            guard !readingBefore.isEmpty else {
                if k >= shortestHeldLengthAtStart, generalPrefixes.contains(tail), best != reading,
                   let bestLast = best.last, bestLast.isIdeograph || bestLast.isKatakana {
                    found.append(Candidate(base: "", tail: tail, readingBefore: ""))
                }
                continue
            }
            for j in 1...k {
                guard best.count > j else { break }
                let base = String(best.dropLast(j))
                let converted = String(best.suffix(j))
                guard let last = base.last, mayHold(tail: tail, after: last),
                      let convertedLast = converted.last, convertedLast.isIdeograph || convertedLast.isKatakana else {
                    continue
                }
                found.append(Candidate(base: base, tail: tail, readingBefore: readingBefore))
            }
        }
        return found
    }

    /// 読み R の 1 位 best を、変換済みに見せる base と、かなのまま見せる tail に分ける。止めないなら nil。
    /// candidates の組を順に、base が R' の 1 位かを確かめる: base が全部ひらがななら R' と同じか、
    /// そうでなければ baseBest(R') と同じか。baseBest は 1 位を返す(待たずに取れなければ nil で、その組は不成立)
    static func split(reading: String, best: String, baseBest: (String) -> String?) -> (base: String, tail: String)? {
        for candidate in candidates(reading: reading, best: best) {
            let matches = candidate.baseIsAllHiragana
                ? candidate.base == candidate.readingBefore
                : baseBest(candidate.readingBefore) == candidate.base
            if matches {
                return (candidate.base, candidate.tail)
            }
        }
        return nil
    }

    /// 裏の変換で、読みの変換に続けて求めておく R'(base が全部ひらがなでない組の R'。重ねない)
    static func readingsNeedingBase(reading: String, best: String) -> [String] {
        var readings: [String] = []
        for candidate in candidates(reading: reading, best: best)
        where !candidate.baseIsAllHiragana && !readings.contains(candidate.readingBefore) {
            readings.append(candidate.readingBefore)
        }
        return readings
    }
}

private extension Character {
    var isHiragana: Bool {
        unicodeScalars.allSatisfy { (0x3041...0x309F).contains($0.value) }
    }

    var isIdeograph: Bool {
        unicodeScalars.contains { $0.properties.isIdeographic }
    }

    /// カタカナ(ァ〜ヺ と 長音の ー)。中黒は入れない
    var isKatakana: Bool {
        unicodeScalars.allSatisfy { (0x30A1...0x30FA).contains($0.value) || $0.value == 0x30FC }
    }
}
