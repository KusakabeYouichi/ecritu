import EcrituConversionBase
import Foundation

// 2 字を重ねた擬態語+する(つるつるしてます/ふわふわしてます)。後ろの半分+し を動詞と読んで つる吊るしてます、不和付和してます に
// 割れていた(4255、ユーザ報告)。重ねた語が辞書にあるのに先頭の候補がその語で始まらないとき、その語に差し替えた形を先頭へ
extension KanaKanjiConverter {
    func reduplicatedMimeticSuruOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.count >= 6, let top = candidates.first,
            reading.prefix(2) == reading.dropFirst(2).prefix(2) else {
            return candidates
        }
        let head = String(reading.prefix(4))
        let tail = String(reading.dropFirst(4))
        guard Self.isKanaSuruForm(tail) else { return candidates }
        let words = systemCandidates(for: head, mode: .lesDeux)
        // 生き生き/色々/堂々 のような漢字の語は、辞書の語がそのまま先頭にいる
        guard !words.contains(where: { top.hasPrefix($0) }) else { return candidates }
        let katakana = Self.hiraganaToKatakana(head)
        let mimetics = [head, katakana].filter { words.contains($0) }
        guard mimetics.contains(head) else { return candidates }
        // する の形より後ろは先頭の候補のまま使う(つる吊るしてる肌→つるつるしてる肌)
        for length in stride(from: tail.count, through: 2, by: -1) {
            guard let range = top.range(of: tail.prefix(length), options: .backwards) else { continue }
            let lead = mimetics.map { $0 + top[range.lowerBound...] }
            return lead + candidates.filter { !lead.contains($0) }
        }
        return candidates
    }
}
