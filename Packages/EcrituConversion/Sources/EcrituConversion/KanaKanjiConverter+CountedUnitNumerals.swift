import EcrituConversionBase
import Foundation

// 数+単位(3年生/3日ぶり/3か月前/1時間前/10分後)の表記を、文の中でも X.14(数の表記)と X.13(め/目)の順に揃える(4251、ユーザ指定)。
// 格子は 3か月 のノードのほかに、三ヶ月+前 や に+か月+前 の経路を持ち、LM の組(月→前、日→ぶり、年生→の)で後者が勝つので、
// さんかげつまえ が 三ヶ月前、にかげつまえ が にか月前、いちじかんまえ が 一時間前 だった。区切りが決まった後の表記だけを差し替える。
// 数+年(3年前)は yearNumeralVariant、日付の和語+助詞(三日に)は nativeWordDayNumeralStyleOrdered が先に揃えている
extension KanaKanjiConverter {
    struct CountedUnit {
        let reading: String
        // 候補の中の単位の字。先頭が算用数字・漢数字の形を作るときの表記
        let surfaces: [String]
        // 後ろに続く語が何でもよいか(3年生が/3か月の)。false なら countedUnitTails の語のときだけ
        let allowsAnyTail: Bool
    }
    static let countedUnits: [CountedUnit] = [
        CountedUnit(reading: "ねんせい", surfaces: ["年生"], allowsAnyTail: true),
        CountedUnit(reading: "ねん", surfaces: ["年"], allowsAnyTail: false),
        CountedUnit(reading: "かげつ", surfaces: ["か月", "ヶ月", "カ月", "ヵ月", "ケ月", "箇月"], allowsAnyTail: true),
        CountedUnit(reading: "しゅうかん", surfaces: ["週間"], allowsAnyTail: false),
        CountedUnit(reading: "じかん", surfaces: ["時間"], allowsAnyTail: false),
        CountedUnit(reading: "ふん", surfaces: ["分"], allowsAnyTail: false),
        CountedUnit(reading: "ぷん", surfaces: ["分"], allowsAnyTail: false),
        CountedUnit(reading: "びょう", surfaces: ["秒"], allowsAnyTail: false),
        CountedUnit(reading: "にち", surfaces: ["日"], allowsAnyTail: false),
        // 番 は 〜目(3番め)だけ。三度目 は漢数字のまま(三度目の正直/二度目の手紙)なので入れない
        CountedUnit(reading: "ばん", surfaces: ["番"], allowsAnyTail: false),
    ]
    // 読みの全体がこの読みのときだけ足す形(10人前 が 住人前、11次元 が 11時弦 だった。4253)
    static let wholeReadingNumeralForms: [String: (value: Int, unit: String)] = [
        "じゅうにんまえ": (10, "人前"), "じゅうじげん": (10, "次元"), "じゅういちじげん": (11, "次元"), "じゅうさんじげん": (13, "次元"),
    ]
    // かなの数詞から作る表に無い助数詞は、同じ数の読みの別の助数詞で数を読む(さんばん→さんまい=3枚、さんしゅう→3週間)
    static let countedUnitProxies: [String: (reading: String, surface: String)] = [
        "ばん": ("まい", "枚"), "ど": ("まい", "枚"), "しゅう": ("しゅうかん", "週間"),
    ]
    static let countedUnitOrdinalOnlyReadings: Set<String> = ["ばん"]
    // 数+単位 の後ろの語。一日中/三日坊主/三年寝太郎 のような語は含めない
    static let countedUnitTails: [(reading: String, surface: String)] = [
        ("まえ", "前"), ("ご", "後"), ("いない", "以内"), ("いじょう", "以上"), ("ぶり", "ぶり"), ("ごと", "ごと"), ("おき", "おき"),
        ("ごし", "越し"), ("め", "目"),
    ]
    static let countedUnitTailVariants = ["振り", "毎", "置き", "間"]
    // 読みの全体が 数+単位+後ろの語(+助詞)のときに、候補に無くても作る形の助詞
    static let countedUnitClosingParticles = ["", "に", "の", "は", "で", "も", "から", "まで", "だ"]
    // いつか(何時か)/なのか(…なのか)は、かなの言い回しと紛れない後ろの語のときだけ作る
    static let countedUnitAmbiguousDayTails: Set<String> = ["まえ", "ご", "ぶり", "ごと", "おき", "め"]

    private struct CountedUnitReading {
        let unit: CountedUnit
        let value: Int
        let start: Int
        let end: Int
    }

    // 読みの中の 数+単位。数の読みの始まりは 1 つに決まらない(じゅうに/に)ので、作れるものを全部返す
    private func countedUnitReadings(in characters: [Character]) -> [CountedUnitReading] {
        var found: [CountedUnitReading] = []
        for unit in Self.countedUnits {
            let unitCharacters = Array(unit.reading)
            guard characters.count > unitCharacters.count else { continue }
            for position in 1...(characters.count - unitCharacters.count) where Array(characters[position..<(position + unitCharacters.count)]) == unitCharacters {
                let end = position + unitCharacters.count
                // ねん は ねんせい を除く(三年生 は 年生 の側で見る)
                if unit.reading == "ねん", end + 1 < characters.count, characters[end] == "せ", characters[end + 1] == "い" { continue }
                if Self.countedUnitOrdinalOnlyReadings.contains(unit.reading), end >= characters.count || characters[end] != "め" { continue }
                let proxy = Self.countedUnitProxies[unit.reading]
                for start in max(0, position - 9)..<position {
                    let compounds = arabicNumericCompoundCandidates(for: String(characters[start..<position]) + (proxy?.reading ?? unit.reading))
                    for compound in compounds {
                        guard let surface = (proxy.map { [$0.surface] } ?? unit.surfaces).first(where: { compound.hasSuffix($0) }),
                            let value = Int(compound.dropLast(surface.count)), (1...9999).contains(value) else { continue }
                        found.append(CountedUnitReading(unit: unit, value: value, start: start, end: end))
                        break
                    }
                }
            }
        }
        // 日数の和語(みっか/とおか)
        let reading = String(characters)
        for (dayReading, value) in Self.arabicNativeWordDayReadings {
            guard let range = reading.range(of: dayReading) else { continue }
            let start = reading.distance(from: reading.startIndex, to: range.lowerBound)
            found.append(CountedUnitReading(
                unit: CountedUnit(reading: dayReading, surfaces: ["日"], allowsAnyTail: false), value: value, start: start, end: start + dayReading.count))
        }
        return found
    }

    private static func isCountedUnitTail(_ rest: String, unit: CountedUnit) -> Bool {
        if unit.reading == "かげつ" { return true }
        if unit.reading == "ねんせい" {
            // 三年生存率/一年生植物 は別の語
            guard let first = rest.first else { return true }
            return !containsKanjiCandidate(String(first)) || "時達用向以同全".contains(first)
        }
        if rest.hasPrefix("目") {
            // 三年目線 は別の語
            return rest.dropFirst().first.map { !containsKanjiCandidate(String($0)) || $0 == "以" } ?? true
        }
        if rest.hasPrefix("め") {
            return rest.dropFirst().first.map { "にのはがもをでとだか、。".contains($0) } ?? true
        }
        if countedUnitOrdinalOnlyReadings.contains(unit.reading) { return false }
        // 数+年 の 前/後/ぶり などは yearNumeralVariant(漢数字のまま残す言い回しの例外もそこにある)
        if unit.reading == "ねん" { return false }
        return countedUnitTails.contains(where: { rest.hasPrefix($0.surface) }) || countedUnitTailVariants.contains(where: { rest.hasPrefix($0) })
            || (rest.hasPrefix("ごし") && rest.count == 2)
    }

    private static let countedUnitKanaNumerals: [Int: [String]] = [
        1: ["いち", "いっ"], 2: ["に", "ニ"], 3: ["さん", "サン"], 4: ["よん", "よ"], 5: ["ご", "ゴ"], 6: ["ろく", "ろっ"], 7: ["なな", "しち"],
        8: ["はち", "はっ"], 9: ["きゅう", "く"], 10: ["じゅう", "じゅっ", "じっ"],
    ]

    // 候補の中の 数+単位 を算用数字・漢数字の両方の形にしたもの。isBroken は数の所がかなや別の字(にか月前/後か月前/位置時間前)だったか
    private func countedUnitForms(of candidate: String, readings: [CountedUnitReading], reading: String) -> (arabic: String, kanji: String, isBroken: Bool)? {
        var arabic = candidate
        var kanji = candidate
        var changed = false
        var isBroken = false
        for item in readings {
            func replaced(_ text: String, numeral: String) -> (text: String, isBroken: Bool)? {
                for surface in item.unit.surfaces {
                    var searchStart = text.startIndex
                    while let range = text.range(of: surface, range: searchStart..<text.endIndex) {
                        searchStart = range.upperBound
                        var rest = String(text[range.upperBound...])
                        guard Self.isCountedUnitTail(rest, unit: item.unit) else { continue }
                        // 一番目につく/一番目が大きい は 一番+目
                        if item.value == 1, Self.countedUnitOrdinalOnlyReadings.contains(item.unit.reading) {
                            let following = rest.dropFirst()
                            guard following.isEmpty || following.hasPrefix("の") || ["に", "は", "で", "も", "だ"].contains(String(following)) else { continue }
                        }
                        let head = text[..<range.lowerBound]
                        let run = String(head.reversed().prefix(while: { Self.multiClauseNumeralCharacters.contains($0) }).reversed())
                        let before = head.dropLast(run.count)
                        // 二、三日前/五月三日前/第三日 の一部だけを替えない
                        if let last = before.last, "、・月第数何幾".contains(last) { continue }
                        var start: String.Index?
                        var broken = false
                        if !run.isEmpty {
                            if Self.kanjiNumeralValue(Array(run)[...]) == item.value || Int(run) == item.value { start = before.endIndex }
                        } else if item.start == 0, Self.countedUnits.contains(where: { $0.reading == item.unit.reading }), !head.isEmpty, head.count <= 4 {
                            // 読みが数から始まるので、単位の前は全部が数
                            start = text.startIndex
                            broken = true
                        } else if item.unit.reading == "かげつ",
                            let kana = Self.countedUnitKanaNumerals[item.value]?.first(where: { head.hasSuffix($0) }) {
                            start = head.index(head.endIndex, offsetBy: -kana.count)
                            broken = true
                        }
                        guard let start else { continue }
                        // 3か月官 → 3か月間
                        if item.unit.reading == "かげつ", reading.contains("かげつかん"), let first = rest.first, "官管缶感巻漢".contains(first),
                            rest.dropFirst().first.map({ "にのはがもをでとだ、。".contains($0) }) ?? true {
                            rest = "間" + rest.dropFirst()
                        }
                        if rest == "ごし" { rest = "越し" }
                        let unitSurface = item.unit.reading == "かげつ" ? "か月" : surface
                        return (String(text[..<start]) + numeral + unitSurface + rest, broken)
                    }
                }
                return nil
            }
            guard let newArabic = replaced(arabic, numeral: String(item.value)),
                let newKanji = replaced(kanji, numeral: Self.kanjiNumeralString(item.value)) else { continue }
            arabic = newArabic.text
            kanji = newKanji.text
            changed = true
            isBroken = isBroken || newArabic.isBroken
        }
        return changed ? (arabic, kanji, isBroken) : nil
    }

    // 読みの全体が 数+単位+後ろの語(+助詞)なら、その形(さんかいぶり→3回ぶり、はつかぶり→20日ぶり、さんしゅうめ→3週目)
    private func wholeCountedUnitForms(for reading: String) -> [(arabic: String, kanji: String)] {
        for particle in Self.countedUnitClosingParticles where reading.hasSuffix(particle) {
            let body = String(reading.dropLast(particle.count))
            for tail in Self.countedUnitTails where body.hasSuffix(tail.reading) {
                let counted = String(body.dropLast(tail.reading.count))
                guard counted.count >= 2 else { continue }
                if let day = Self.arabicNativeWordDayReadings.first(where: { $0.reading == counted }) {
                    guard !["いつか", "なのか"].contains(counted) || Self.countedUnitAmbiguousDayTails.contains(tail.reading) else { return [] }
                    return [("\(day.value)日\(tail.surface)\(particle)", "\(Self.kanjiNumeralString(day.value))日\(tail.surface)\(particle)")]
                }
                var units: [String] = []
                if counted.hasSuffix("しゅう"), tail.reading == "め" { units = ["週", "周"] }
                if counted.hasSuffix("かい"), tail.reading == "ぶり" { units = ["回"] }
                if counted.hasSuffix("ど"), tail.reading == "ぶり" { units = ["度"] }
                if counted.hasSuffix("ばん"), tail.reading == "め" { units = ["番"] }
                if let unit = Self.countedUnits.first(where: {
                    counted.hasSuffix($0.reading) && !["ねん", "ねんせい", "ばん"].contains($0.reading)
                }) {
                    units = [unit.surfaces[0]]
                }
                guard !units.isEmpty else { continue }
                let proxied = ["週": "しゅう", "度": "ど", "番": "ばん"][units[0]]
                let proxy = proxied.flatMap { Self.countedUnitProxies[$0] }
                let compounds = arabicNumericCompoundCandidates(for: String(counted.dropLast(proxied?.count ?? 0)) + (proxy?.reading ?? ""))
                let forms = units.compactMap { unit -> (arabic: String, kanji: String)? in
                    let suffix = proxy?.surface ?? unit
                    guard let compound = compounds.first(where: { $0.hasSuffix(suffix) }), let value = Int(compound.dropLast(suffix.count)), value > 0 else { return nil }
                    return ("\(value)\(unit)\(tail.surface)\(particle)", "\(Self.kanjiNumeralString(value))\(unit)\(tail.surface)\(particle)")
                }
                if !forms.isEmpty { return forms }
            }
        }
        return []
    }

    // 続いた 2 つの数+助数詞(2、3日前/五、六人)。にさんにちまえ が に3日前、ごろくにん が 後6人、にさんにん が に3人 だった(4252、ユーザ指定)。
    // 文の頭か、数を後ろに取る語(あと/もう/この)の後ろだけ。ここにさんにん は ここに3人 なので変えない。
    // 先頭の候補が後ろの数+助数詞(3日)を持つとき、その前を 2、3 に替える。読みが助数詞(+前/後 など+助詞)で終わるときは 3 番めまで見る
    static let approximateFirstNumerals: [(reading: String, value: Int, nextHeads: [String])] = [
        ("いち", 1, ["に"]), ("に", 2, ["さん"]), ("さん", 3, ["よ"]), ("し", 4, ["ご"]), ("よん", 4, ["ご"]), ("ご", 5, ["ろく", "ろっ"]),
        ("ろく", 6, ["しち", "なな"]), ("しち", 7, ["はち", "はっ"]), ("はち", 8, ["きゅう", "く"]),
    ]
    static let approximateLeadingWords: [(reading: String, surfaces: [String])] = [
        ("", [""]), ("あと", ["あと", "後"]), ("もう", ["もう"]), ("この", ["この"]), ("まだ", ["まだ"]), ("ほんの", ["ほんの"]), ("わずか", ["わずか", "僅か"]),
    ]
    // 12、3日/25、6人 の十の位(じゅうにさんにち が 重に3日 だった。4253、ユーザ指定)
    static let approximateTens: [(reading: String, value: Int)] = [
        ("", 0), ("じゅう", 10), ("にじゅう", 20), ("さんじゅう", 30), ("よんじゅう", 40), ("ごじゅう", 50), ("ろくじゅう", 60), ("ななじゅう", 70),
        ("しちじゅう", 70), ("はちじゅう", 80), ("きゅうじゅう", 90),
    ]
    static let approximateSecondReadings: [Int: [String]] = [
        2: ["に"], 3: ["さん"], 4: ["よん", "よっ", "よ"], 5: ["ご"], 6: ["ろく", "ろっ"], 7: ["なな", "しち"], 8: ["はち", "はっ"], 9: ["きゅう", "く"],
    ]
    // かなの数詞から作る表に無い助数詞のうち、続いた 2 つの数の後ろなら助数詞と決まるもの(にさんさい が に山菜、にさんじ が 2、3次 だった。
    // 4253、ユーザ指定)。か(に参加)/と(仕事)/ほ(に散歩)のような紛れるものは入れない
    static let approximateExtraUnits: [String: String] = [
        "さい": "歳", "じ": "時", "じかん": "時間", "めい": "名", "てん": "点", "つう": "通", "きょく": "曲", "ちゃく": "着", "ぎょう": "行",
        "わ": "話", "しゃ": "社", "ばん": "番", "まんえん": "万円", "まんにん": "万人",
    ]
    // 2、3歳 の後ろに文が続くとき(2、3歳の子供)に見る語。を/が は に山菜を採る があるので見ない
    static let approximateAgeFollowers: [(reading: String, surfaces: [String])] = [
        ("の", ["の"]), ("くらい", ["くらい", "位"]), ("ぐらい", ["ぐらい", "位"]), ("ころ", ["ころ", "頃"]), ("ごろ", ["ごろ", "頃"]),
        ("まで", ["まで"]), ("から", ["から"]), ("だ", ["だ"]), ("で", ["で"]),
    ]
    // 何年か前/何か月か前。何年+構え(蒲江)に割れて 何年構えに が先頭だった(4255、ユーザ報告)。何日か前/何回か前 は 何日→か の組が
    // 言語モデルにあるので正しく出る。何+単位 の直後の 構え/蒲江 を か前 に読み替え、かまえ の読みの候補は外す
    static func countBeforeOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.hasPrefix("なん"), reading.contains("かまえ"), let top = candidates.first, top.hasPrefix("何") else { return candidates }
        let misreadings = ["構え", "構", "蒲江"]
        for misreading in misreadings {
            guard let range = top.range(of: misreading), (2...5).contains(top.distance(from: top.startIndex, to: range.lowerBound)) else { continue }
            let lead = ["か前", "かまえ"].map { String(top[..<range.lowerBound] + $0 + top[range.upperBound...]) }
            return lead + candidates.filter { candidate in !lead.contains(candidate) && !misreadings.contains(where: { candidate.contains($0) }) }
        }
        return candidates
    }
    func approximateCountOrdered(reading: String, candidates: [String]) -> [String] {
        let style = withStateLock { numeralStylePreference }
        func ordered(lead leadSurface: String, value: Int, tail: String) -> [String] {
            let next = value % 10 + 1
            let arabic = "\(leadSurface)\(value)、\(next)\(tail)"
            let kanji = "\(leadSurface)\(Self.kanjiNumeralString(value))、\(Self.kanjiNumeralString(next))\(tail)"
            let lead = !style.includesKanji ? [arabic] : !style.includesArabic ? [kanji] : style.kanjiBeforeArabic ? [kanji, arabic] : [arabic, kanji]
            return lead + candidates.filter { !lead.contains($0) }
        }
        for (leadReading, leadSurfaces) in Self.approximateLeadingWords where reading.hasPrefix(leadReading) {
            let body = String(reading.dropFirst(leadReading.count))
            for tens in Self.approximateTens where body.hasPrefix(tens.reading) {
                let ones = String(body.dropFirst(tens.reading.count))
                for first in Self.approximateFirstNumerals where ones.hasPrefix(first.reading) {
                    let second = Array(ones.dropFirst(first.reading.count))
                    guard second.count >= 2, first.nextHeads.contains(where: { String(second).hasPrefix($0) }) else { continue }
                    let value = tens.value + first.value
                    let next = first.value + 1
                    let numeralReadingCount = tens.reading.count + first.reading.count
                    func isWhole(_ rest: String) -> Bool {
                        Self.countedUnitClosingParticles.contains(where: { particle in
                            rest == particle || Self.countedUnitTails.contains(where: { rest == $0.reading + particle })
                        })
                    }
                    for length in stride(from: min(second.count, 9), through: 2, by: -1) {
                        let counted = String(second[..<length])
                        let rest = String(second[length...])
                        // 表の助数詞(歳/時/名)は、読みの全体が 数+助数詞(+前/後 など+助詞)のときに組み立てる
                        let extra = (Self.approximateSecondReadings[next] ?? []).lazy
                            .filter { counted.hasPrefix($0) }.compactMap { Self.approximateExtraUnits[String(counted.dropFirst($0.count))] }.first
                        if let extra {
                            if let particle = Self.countedUnitClosingParticles.first(where: { rest == $0 }) {
                                return ordered(lead: leadSurfaces[0], value: value, tail: extra + particle)
                            }
                            for tail in Self.countedUnitTails {
                                if let particle = Self.countedUnitClosingParticles.first(where: { rest == tail.reading + $0 }) {
                                    return ordered(lead: leadSurfaces[0], value: value, tail: extra + tail.surface + particle)
                                }
                            }
                            if extra == "歳" || extra == "時", let follower = Self.approximateAgeFollowers.first(where: { rest.hasPrefix($0.reading) }), let top = candidates.first {
                                if rest == follower.reading { return ordered(lead: leadSurfaces[0], value: value, tail: extra + rest) }
                                let skipped = top.index(top.startIndex, offsetBy: min(leadReading.count + 1, top.count))
                                for surface in follower.surfaces {
                                    if let range = top.range(of: surface, range: skipped..<top.endIndex),
                                        top.distance(from: top.startIndex, to: range.lowerBound) <= leadReading.count + numeralReadingCount + length {
                                        return ordered(lead: leadSurfaces[0], value: value, tail: extra + top[range.lowerBound...])
                                    }
                                }
                            }
                        }
                        var units = arabicNumericCompoundCandidates(for: counted).compactMap { compound -> String? in
                            let digits = compound.prefix(while: { $0.isNumber })
                            // 歩 は 散歩 と紛れる(に散歩 が 2、3歩 になった)
                            return Int(digits) == next && digits.count < compound.count && !compound.hasSuffix("歩") ? String(compound.dropFirst(digits.count)) : nil
                        }
                        if counted.hasSuffix("ど"),
                            arabicNumericCompoundCandidates(for: String(counted.dropLast()) + "まい").contains("\(next)枚") { units.append("度") }
                        if let extra { units.append(extra) }
                        guard !units.isEmpty else { continue }
                        func normalized(_ unit: String) -> String {
                            unit.hasPrefix("か月") || unit.dropFirst().hasPrefix("月") ? "か" + unit.dropFirst() : unit
                        }
                        let numerals = [String(next), Self.kanjiNumeralString(next)]
                        for candidate in candidates.prefix(isWhole(rest) ? 3 : 1) {
                            for leadSurface in leadSurfaces where candidate.hasPrefix(leadSurface) {
                                let text = candidate.dropFirst(leadSurface.count)
                                for unit in units {
                                    for numeral in numerals {
                                        guard let range = text.range(of: numeral + unit) else { continue }
                                        // 数の前は、前の数の読みに当たる字だけ(に/後/五/2・/重に/十五)
                                        let count = text.distance(from: text.startIndex, to: range.lowerBound)
                                        guard (1...max(2, numeralReadingCount)).contains(count) else { continue }
                                        return ordered(lead: leadSurface, value: value, tail: normalized(unit) + text[range.upperBound...])
                                    }
                                }
                            }
                        }
                        // 十の位が付けば数と決まるので、候補に無くても組み立てる
                        if tens.value > 0, let particle = Self.countedUnitClosingParticles.first(where: { rest == $0 }) {
                            return ordered(lead: leadSurfaces[0], value: value, tail: normalized(units[0]) + particle)
                        }
                    }
                }
            }
        }
        // 助数詞の無い 二、三の(にさんのしつもん)も X.14 の順に 2、3の と並べる(Sudachi の 2・3 は抑制した。4255)
        if reading.hasPrefix("にさん"), let top = candidates.first, top.hasPrefix("二、三") {
            let rest = top.dropFirst(3)
            if let next = rest.first, ("ぁ"..."ん").contains(next) { return ordered(lead: "", value: 2, tail: String(rest)) }
        }
        return candidates
    }

    func countedUnitNumeralOrdered(reading: String, candidates: [String], precedingCharacter: Character? = nil, limit: Int? = nil) -> [String] {
        guard !candidates.isEmpty, !(precedingCharacter.map(Self.isCounterBoostDigit) ?? false) else {
            return candidates
        }
        var candidates = candidates
        if store.learnedDictionary()[reading]?.isEmpty ?? true {
            candidates = approximateCountOrdered(reading: reading, candidates: candidates)
            // 13〜24時(じゅうさんじ が 13次 だけだった。seed に置くと 13次元 が 13時弦 になるので、読みの全体のときだけ足す。4253)
            var form = Self.wholeReadingNumeralForms[reading]
            if form == nil, let hour = Self.multiClauseKanaHourSurfacesByReading[reading], let value = Int(hour.dropLast()), value >= 13 {
                form = (value, "時")
            }
            if let form {
                let style = withStateLock { numeralStylePreference }
                let arabic = String(form.value) + form.unit
                let kanji = Self.kanjiNumeralString(form.value) + form.unit
                let lead = !style.includesKanji ? [arabic] : !style.includesArabic ? [kanji] : style.kanjiBeforeArabic ? [kanji, arabic] : [arabic, kanji]
                candidates = lead + candidates.filter { !lead.contains($0) }
            }
            if let limit { candidates = Array(candidates.prefix(limit)) }
        }
        guard Self.countedUnits.contains(where: { reading.contains($0.reading) })
                || ["しゅうめ", "かいぶり", "どぶり", "ばんめ"].contains(where: { reading.contains($0) })
                || Self.arabicNativeWordDayReadings.contains(where: { reading.contains($0.reading) }) else {
            return candidates
        }
        let characters = Array(reading)
        let readings = countedUnitReadings(in: characters)
        let whole = wholeCountedUnitForms(for: reading)
        guard !readings.isEmpty || !whole.isEmpty else { return candidates }
        let (style, kanjiMePreferred) = withStateLock { (numeralStylePreference, ordinalMeKanjiPreferred) }
        let learned = Set(store.learnedDictionary()[reading] ?? [])
        // 抑制した表記(じゅうねん の 10年)は、作った形にも足し戻さない(4250)
        let suppressedByReading = store.suppressedCandidatesByReading()
        var blocked = suppressedByReading[reading] ?? []
        for item in readings { blocked.formUnion(suppressedByReading[String(characters[item.start..<item.end])] ?? []) }
        let existing = Set(candidates)

        // め/目 の形も合わせて並べる(1年め、1年目、一年め、一年目)。『目が先』では め の形は元の候補にあるときだけ
        func expanded(_ forms: (arabic: String, kanji: String)) -> [String] {
            func meForms(_ text: String) -> [String] {
                for unit in ["年", "か月", "週間", "週", "周", "時間", "分", "秒", "日", "番"] {
                    for mark in ["目", "め"] {
                        guard let range = text.range(of: unit + mark),
                            text[..<range.lowerBound].last.map({ Self.multiClauseNumeralCharacters.contains($0) }) ?? false,
                            Self.isCountedUnitTail(mark + text[range.upperBound...], unit: Self.countedUnits[1]) else { continue }
                        let kanjiForm = text.replacingCharacters(in: range, with: unit + "目")
                        let kanaForm = text.replacingCharacters(in: range, with: unit + "め")
                        return kanjiMePreferred ? [kanjiForm, kanaForm] : [kanaForm, kanjiForm]
                    }
                }
                return [text]
            }
            var arabic = meForms(forms.arabic)
            var kanji = meForms(forms.kanji)
            if kanjiMePreferred, arabic.count == 2, !(arabic + kanji).contains(where: { $0.contains("め") && existing.contains($0) }) {
                arabic = [arabic[0]]
                kanji = [kanji[0]]
            }
            let ordered = style.kanjiBeforeArabic ? kanji + arabic : arabic + kanji
            return ordered.filter { form in
                let isArabic = arabic.contains(form)
                return (isArabic ? style.includesArabic : style.includesKanji) && !(blocked.contains { form.contains($0) } && !existing.contains(form))
            }
        }

        var result: [String] = []
        var seen = Set<String>()
        func append(_ surfaces: [String]) {
            for surface in surfaces where seen.insert(surface).inserted { result.append(surface) }
        }
        let learnedLead = candidates.prefix(while: { learned.contains($0) })
        append(Array(learnedLead))
        for forms in whole { append(expanded(forms)) }
        for (offset, candidate) in candidates.enumerated() {
            guard !learned.contains(candidate), let forms = countedUnitForms(of: candidate, readings: readings, reading: reading),
                offset < 3 || forms.isBroken else {
                append([candidate])
                continue
            }
            let surfaces = expanded((forms.arabic, forms.kanji))
            append(surfaces.isEmpty ? [candidate] : surfaces)
            // 三ヶ月前 のように か の字だけが違う漢数字の形は後ろに残す
            if !forms.isBroken, style.includesKanji, candidate != forms.arabic, candidate != forms.kanji, !candidate.contains(where: \.isNumber), !blocked.contains(candidate) {
                append([candidate])
            }
        }
        return limit.map { Array(result.prefix(max($0, candidates.count))) } ?? result
    }
}
