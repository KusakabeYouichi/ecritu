import Foundation

// 表(KatakanaMiddleDotTable)の語の、ナカグロ付き(ロー・ギア)とナカグロ無し(ローギア)の並び(設定 X.15。4229、ユーザ指定)。
// 設定で選んだ形を先に、もう一方をそのすぐ後ろに置く。読み全体の候補にも、文の中の語にも同じように効く。
// 一度選んで学習した語は、設定より学習した形を優先する
public enum KatakanaMiddleDotOrdering {
    struct Word {
        let reading: String
        let dotted: String
        let plain: String
    }

    static let words: [Word] = KatakanaMiddleDotTable.dottedByReading.keys.sorted().compactMap { reading in
        KatakanaMiddleDotTable.dottedByReading[reading].map {
            Word(reading: reading, dotted: $0, plain: $0.replacingOccurrences(of: "・", with: ""))
        }
    }

    static let wordByEitherForm: [String: Word] = {
        var result: [String: Word] = [:]
        for word in words {
            result[word.dotted] = word
            result[word.plain] = word
        }
        return result
    }()

    /// 読み → つないだ最後の言葉の読み(すとっぷらんぷ → らんぷ)。連文節の連語の表を引くのに使う
    public static let lastPartReadingByReading: [String: String] = Dictionary(uniqueKeysWithValues: words.map { word in
        let lastPart = word.dotted.split(separator: "・").last ?? ""
        return (word.reading, String(word.reading.suffix(lastPart.count)))
    })

    static func isKatakanaRunCharacter(_ character: Character) -> Bool {
        ("ァ"..."ヺ").contains(character) || character == "ー" || character == "・"
    }

    /// 候補の中のカタカナの続きを、表の語とぴったり合うものだけ form の形に替える。表の語にほかのカタカナが直に付いた
    /// 続き(ス+ロー・ギア)は別の語なので、ナカグロ無しに戻す
    static func rewritten(_ candidate: String, form: (Word) -> String) -> String {
        var result = ""
        var run = ""
        func flush() {
            guard !run.isEmpty else { return }
            if let word = wordByEitherForm[run] {
                result += form(word)
            } else if run.contains("・") {
                var text = run
                for word in words where text.contains(word.dotted) {
                    text = undottedWhereAttached(text, word: word)
                }
                result += text
            } else {
                result += run
            }
            run = ""
        }
        for character in candidate {
            if isKatakanaRunCharacter(character) {
                run.append(character)
            } else {
                flush()
                result.append(character)
            }
        }
        flush()
        return result
    }

    private static func undottedWhereAttached(_ text: String, word: Word) -> String {
        guard let range = text.range(of: word.dotted) else { return text }
        let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : "・"
        let after = range.upperBound < text.endIndex ? text[range.upperBound] : "・"
        guard before != "・" || after != "・" else { return text }
        return text.replacingCharacters(in: range, with: word.plain)
    }

    /// learned は読み → 学習した表記(新しい順)
    public static func ordered(
        reading: String, candidates: [String], dottedFirst: Bool, learned: [String: [String]]
    ) -> [String] {
        guard candidates.contains(where: { $0.contains(where: isKatakanaRunCharacter) }) else {
            return candidates
        }
        func prefersDotted(_ word: Word) -> Bool {
            guard let choice = learned[word.reading]?.first(where: { $0 == word.dotted || $0 == word.plain }) else {
                return dottedFirst
            }
            return choice == word.dotted
        }
        let learnedForReading = learned[reading] ?? []
        var output: [String] = []
        var seen = Set<String>()
        for candidate in candidates {
            var pair = [
                rewritten(candidate) { prefersDotted($0) ? $0.dotted : $0.plain },
                rewritten(candidate) { prefersDotted($0) ? $0.plain : $0.dotted }
            ]
            // 文ごと学習した形(ローギアで)があれば、その形を先に
            if let choice = learnedForReading.first(where: { pair.contains($0) }), choice == pair[1] {
                pair.reverse()
            }
            for text in pair where seen.insert(text).inserted {
                output.append(text)
            }
        }
        return output
    }
}
