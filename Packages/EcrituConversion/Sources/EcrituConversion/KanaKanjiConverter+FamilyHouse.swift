import EcrituConversionBase
import Foundation

// 名字+家(け)。やまおかけ が 山おかけ、すずきけ が スズ訊け、たなかけ が 田中け で、家 の形が 1 つも出なかった(4253、ユーザ報告)。
// 家(け)は 1 かなの接尾語で、格子では常用のかなの け に負ける。名字の表(person_names)にある読み+け に、1 つのノードを足す
extension KanaKanjiConverter {
    static let familyHouseLeadingCharacters: Set<Character> = ["の", "は", "が", "に", "と", "も", "を", "で", "や", "、", "。"]
    static let familyHouseFollowingCharacters: Set<Character> = ["の", "は", "が", "に", "を", "と", "も", "で", "へ", "や", "か", "だ", "ま", "、", "。"]
    static let familyHouseCost = 4000
    // 同じ読みの名字のうち、よく使う順に出す数(伊藤家/伊東家)
    static let familyHouseSurfaceLimit = 2
    // この頻度までの名字(日下部 7022)。珍しい名字(天納=てんのう、野津=のつ)は 天皇家/の付け方 とぶつかるので、
    // 4 かな以上で、同じ読みにもっとよく使う語が無いときだけ
    static let familyHouseCommonSurnameCost = 7200
    // 名字の表にあるが、頻度は別の読みの普通の語のもの(豊富=ほうふ が 豊臣 より前、境 が 酒井 より前に来る)
    static let familyHouseExcludedSurnames: Set<String> = ["豊富", "境", "高", "間", "富士山", "家内", "笛", "天地", "深海"]

    // 先頭は別の語に譲り、2 番めに出す読み。〜だけ(山だけ/山田家)と、〜とけ(見とけ/水戸家、書いとけ/海渡家)
    static func familyHouseYieldsFirst(_ reading: String) -> Bool {
        reading.hasSuffix("だけ") || reading.count == 3 && (reading.hasSuffix("とけ") || reading.hasSuffix("どけ"))
            || reading.hasSuffix("いとけ") || reading.hasSuffix("っとけ") || reading.hasSuffix("んどけ")
    }

    // 名字+家 の直後。か は から と文末(付け方 の か を除く)、は は はん(半島)を除く、ま は まで/まえ
    static func familyHouseCanEnd(before after: String) -> Bool {
        guard let first = after.first else { return true }
        guard familyHouseFollowingCharacters.contains(first) else { return false }
        let second = after.dropFirst().first
        switch first {
        case "か": return second == nil || second == "ら" || second == "、" || second == "。"
        case "は": return second != "ん"
        case "ま": return second == "で" || second == "え"
        default: return true
        }
    }

    // 読み(やまおかけ)の 名字+家。別の語になる読み(みつけ=見つけ、かわけ=乾け、みやけ=三宅)は空
    // 〜だけ(おだけ=雄竹/織田家)は先頭を譲るので、別の語があっても作る
    func familyHouseSurfaces(for reading: String) -> [String] {
        guard reading.count >= 3, reading.hasSuffix("け") else { return [] }
        let stem = String(reading.dropLast())
        let surnames = store.personNameKinds(for: stem).filter { $0.value == "姓" && containsKanji($0.key) }.map(\.key)
            // 数字だけの名字(二万=にま)は に負けの とぶつかる
            .filter { !Self.familyHouseExcludedSurnames.contains($0) && !$0.allSatisfy { "一二三四五六七八九十百千万".contains($0) } }
        guard !surnames.isEmpty else { return [] }
        let costs = store.wordLMUnigramCosts(for: surnames)
        let common = surnames.filter { costs[$0] != nil }.sorted { (costs[$0]!, $0) < (costs[$1]!, $1) }
        guard let best = common.first, let bestCost = costs[best],
            bestCost <= Self.familyHouseCommonSurnameCost || stem.count >= 4 && !hasMoreCommonWord(than: bestCost, for: stem),
            Self.familyHouseYieldsFirst(reading) || !store.wordCosts(for: reading).contains(where: { $0.key != reading && $0.value < CandidateScore.harvestTierWordCostFloor }),
            systemCandidates(for: reading + "る", mode: .lesDeux).isEmpty,
            !inflectionMetadata(for: stem + "く").classMap.values.contains(where: { $0.hasPrefix("godan-") }) else {
            return []
        }
        return common.prefix(Self.familyHouseSurfaceLimit).map { $0 + "家" }
    }

    private func hasMoreCommonWord(than cost: Int, for reading: String) -> Bool {
        let words = store.wordCosts(for: reading).keys.filter { containsKanji($0) }
        return store.wordLMUnigramCosts(for: Array(words)).values.contains { $0 < cost }
    }

    // 単文節の側。読みの全体が 名字+家 のときに先頭へ(連文節は 1 語だけの道筋を返さないので、ここで足さないと候補が無くなる)
    func familyHouseOrdered(reading: String, candidates: [String]) -> [String] {
        if Self.familyHouseYieldsFirst(reading) { return familyHouseSecondOrdered(reading: reading, candidates: candidates) }
        let houses = familyHouseSurfaces(for: reading)
        return houses.isEmpty ? candidates : houses + candidates.filter { !houses.contains($0) }
    }

    // やまだけ/まえだけ/よしだけ は 山だけ/前だけ と同じ読みなので、先頭は変えずに 2 番めへ(山田家/前田家)
    func familyHouseSecondOrdered(reading: String, candidates: [String]) -> [String] {
        guard Self.familyHouseYieldsFirst(reading), !candidates.isEmpty else { return candidates }
        let houses = familyHouseSurfaces(for: reading).prefix(1).filter { $0 != candidates[0] }
        guard !houses.isEmpty else { return candidates }
        return [candidates[0]] + houses + candidates.dropFirst().filter { !houses.contains($0) }
    }
}
