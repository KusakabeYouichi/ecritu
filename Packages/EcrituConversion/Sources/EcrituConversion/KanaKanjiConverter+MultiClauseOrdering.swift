import Foundation

// 連文節の候補の並べ替えの後処理(ラテン文字とカタカナの対、文脈で決まる同音語の差し替え、かなの 2 番め、
// め/目、書きかえ など)。変換の本体(ラティスと最良経路)が返した候補の列に、順に当てる。
// KanaKanjiConverter+MultiClause.swift の前半にあったものを分けた(3843。中身は変えていない)
extension KanaKanjiConverter {
    // 先頭にラテン文字の表記があるとき、そのラテン文字を全部カタカナにした形を 2 番目へ(ユーザ指定 3658:
    // ラテン文字とカタカナの両方があればラテン文字が先、カタカナが 2 位)。かーねろすはなぱ で CarnerosはNapa の次が
    // カーネロスはNapa/Carnerosはナパ の混ぜ書きで、カーネロスはナパ は 4 番目だった。
    // 対応の判定は、ラテン文字もカタカナも除いた残り(助詞・漢字)が先頭と同じで、ラテン文字を含まない候補
    // 読み全体が「ラテン文字の表記を持つ登録語+助詞」のとき(てすとふらいと+に)は、ラテン文字の形を先頭にする
    // (ユーザ指定 3845)。読みだけなら TestFlight が先頭なのに、助詞を付けると テストフライトに が先頭で、TestFlightに は
    // 2 番めだった(連文節は テスト+フライト の 2 語が安く、ラテン文字は latinCounterpartOfKatakanaTop が 2 番めに足すだけ)。
    // 文の途中のカタカナ語(正解はバーデンです)は今までどおり 2 番め。先頭の候補が カタカナの語+助詞 で始まるときだけ動かす
    // (助詞の後ろに語が続いてもよい: てすとふらいとにあげる→TestFlightに挙げる)
    static let registeredWordTrailingParticles: [String] = [
        "には", "では", "から", "まで", "より", "とは", "は", "が", "を", "に", "の", "も", "で", "と", "へ", "や",
    ]
    func latinFirstForRegisteredWordPlusParticle(reading: String, candidates: [String]) -> [String] {
        guard let top = candidates.first else { return candidates }
        // 先頭の候補の頭の カタカナ(と ー・中黒)の語
        let characters = Array(top)
        var end = 0
        while end < characters.count, ("ァ"..."ヺ").contains(characters[end]) || characters[end] == "ー" || characters[end] == "・" {
            end += 1
        }
        guard end >= 2, end < characters.count else { return candidates }
        // その語の読み(カタカナをひらがなに。ー はそのまま、中黒は読まない)
        let stem = String(characters[..<end].filter { $0 != "・" }.map { character -> Character in
            guard character != "ー", let scalar = character.unicodeScalars.first, let hiragana = Unicode.Scalar(scalar.value - 0x60) else {
                return character
            }
            return Character(hiragana)
        })
        // 語の直後が助詞であること(文の頭の 登録語+助詞。後ろに語が続いてもよい: てすとふらいとにあげる。ユーザ指定 3845)。
        // 読みもその形で始まること(カタカナの語が読みの頭と対応していることの確認)
        let rest = String(characters[end...])
        let normalized = KanaTextNormalizer.normalizedReading(reading)
        guard Self.registeredWordTrailingParticles.contains(where: { rest.hasPrefix($0) && normalized.hasPrefix(stem + $0) }),
            let latin = scriptCounterpartSurface(for: stem, wantsLatin: true, plainKatakana: nil),
            // IT の語(references/it.plist。TestFlight/iPhone)に限る(ユーザ指定 3846)。ワインの語(Merlot/Riesling/Málaga)は
            // 文の中ではカタカナを先にする以前の指定(3661 ほか)があり、ワインを飲む/フランスのワイン も動かさない
            ITTermTable.readingAndLatinSurfaces.contains(stem + "\t" + latin) else {
            return candidates
        }
        // ラテン文字の形を先頭、元の先頭(カタカナの形)を 2 番めに
        let latinForm = latin + rest
        return [latinForm, top] + candidates.filter { $0 != latinForm && $0 != top }
    }

    // 〜もの の読みの語で、先頭が 語+かなの もの(人気もの/働きもの)か読みそのままのかな(うわきもの)のとき、辞書に 1 語である
    // 〜者 を先頭にする(にんきもの が 人気もの、人気者、なまけもの が 怠けもの、懶け者、ナマケモノ、怠け者、うわきもの が
    // うわきもの、浮気者 だった。4247、ユーザ指定)。語+もの は単文節の合成で、辞書の 1 語(頻度の低い行)より上に来ていた。
    // 先頭と頭が同じ 〜者(怠けもの→怠け者)を優先し、無ければ候補のうち辞書にある最初の 〜者。先頭が漢字で終わる読み
    // (こまりもの の 困り物、にせもの の 偽物、たてもの の 建物)は動かさない
    func personNounOverKanaMonoTop(reading: String, candidates: [String]) -> [String] {
        guard reading.count >= 4, reading.hasSuffix("もの"), let top = candidates.first, top.hasSuffix("もの") else {
            return candidates
        }
        let dictionaryWords = store.wordCosts(for: reading)
        let sameHead = String(top.dropLast(2)) + "者"
        let person: String
        if top != reading, dictionaryWords[sameHead] != nil {
            person = sameHead
        } else if let found = candidates.first(where: { $0.hasSuffix("者") && dictionaryWords[$0] != nil }) {
            person = found
        } else {
            return candidates
        }
        return [person] + candidates.filter { $0 != person }
    }

    // 文の頭の登録語にラテン文字の表記が 2 つ以上あるとき(US/U.S.、USA/U.S.A.、ZigBee/Zigbee)は、登録した順に全部先に並べる
    // (4246、ユーザ指定: ラテン文字が複数なら全部先、カタカナはその後ろ)。語だけの ゆーえす は US、U.S.、ユーエス なのに、
    // 助詞が付くと ゆーえすの が USの、ユーエスの、U.S.の、ゆーえすのだいとうりょう が U.S.の大統領、ユーエスの大統領、USの大統領 だった。
    // 読みごとの表は作らない(語が増えるたびに項目が増える)。先頭の候補がすでにラテン文字の表記で始まるときだけ働き、
    // 候補にある形を並べ替えるだけで新しい形は作らない(文の中ではカタカナを先にするワインの語の指定や、
    // US で始まる別の語 USB は動かさない)
    func registeredLatinVariantsFirst(reading: String, candidates: [String]) -> [String] {
        guard candidates.count >= 2, let first = candidates[0].unicodeScalars.first, Self.isLatinLetterScalar(first) else {
            return candidates
        }
        let chars = Array(KanaTextNormalizer.normalizedReading(reading))
        guard chars.count >= 3 else { return candidates }
        func isLatinSurface(_ surface: String) -> Bool {
            !Self.isSymbolOnlySurface(surface)
                && surface.unicodeScalars.contains(where: Self.isLatinLetterScalar)
                && !surface.contains(where: { ("ぁ"..."ゖ").contains($0) || ("ァ"..."ヺ").contains($0) || Self.isKanjiCharacter($0) })
        }
        let top = candidates[0]
        // 読みの頭を長い順に試す(ゆーえすえー を ゆーえす より先に)
        for length in stride(from: min(chars.count - 1, 12), through: 2, by: -1) {
            let head = String(chars[0..<length])
            // 並びを決めて登録した語(追加語彙・出荷の語彙)は登録の順。補助語彙(ワインの Crus/Cru など。一覧の順に意味は無い)は
            // 先頭の候補をそのまま先頭に残し、ほかのラテン文字の形をその後ろへ(くりゅがそんざいします の 2 番めが Cru から Crus に替わった)
            let ordered = (store.ajoutVocabulary()[head] ?? []) + (store.initialAjoutVocabulary()[head] ?? [])
            let registered = ordered + store.loadSupplementalSystemDictionary().candidates(for: head)
            var seen = Set<String>()
            let latin = registered.filter { isLatinSurface($0) && seen.insert($0).inserted }
            guard latin.count >= 2, let topHead = latin.filter({ top.hasPrefix($0) }).max(by: { $0.count < $1.count }) else {
                continue
            }
            let rest = top.dropFirst(topHead.count)
            var lead = latin.map { $0 + rest }.filter { candidates.contains($0) }
            if !ordered.contains(topHead) {
                lead = [top] + lead.filter { $0 != top }
            }
            guard lead.count >= 2 else { return candidates }
            return lead + candidates.filter { !lead.contains($0) }
        }
        return candidates
    }

    // 読みに対する ラテン文字だけ/カタカナだけ の表記(seed → 補助語彙 → 辞書 の順)。カタカナは語彙の表記(グラン・クリュ の中黒)を優先し、
    // 無ければ plainKatakana(かなをそのままカタカナにしたもの)が辞書・seed にあるときだけそれを返す(3677)
    func scriptCounterpartSurface(for reading: String, wantsLatin: Bool, plainKatakana: String?) -> String? {
        func matches(_ surface: String) -> Bool {
            if wantsLatin {
                // 記号として登録した字(ライトコイン Ł、ドージコイン Ð)はラテン文字の表記に数えない
                // (ライトコインだけ の 2 番めに Łだけ が出ていた。ユーザ報告 2026-11-30)
                return !Self.isSymbolOnlySurface(surface)
                    && surface.unicodeScalars.contains(where: Self.isLatinLetterScalar)
                    && !surface.contains(where: { ("ぁ"..."ゖ").contains($0) || ("ァ"..."ヺ").contains($0) || Self.isKanjiCharacter($0) })
            }
            return !surface.isEmpty && surface.allSatisfy { ("ァ"..."ヺ").contains($0) || $0 == "ー" || $0 == "・" }
        }
        let pools: [[String]] = [
            KanaKanjiSeedDictionary.seed[reading] ?? [],
            store.loadSupplementalSystemDictionary().candidates(for: reading),
            store.wordCosts(for: reading).sorted { $0.value < $1.value }.map(\.key)
        ]
        // カタカナは中黒つきの語彙の表記(グラン・クリュ)を中黒なし(グランクリュ)より先に
        if !wantsLatin, let dotted = pools.lazy.compactMap({ $0.first(where: { matches($0) && $0.contains("・") }) }).first {
            return dotted
        }
        for pool in pools {
            if let hit = pool.first(where: matches) { return hit }
        }
        return nil
    }

    // 先頭の候補のカタカナの語に語彙でラテン文字の表記があれば、ラテン文字に替えた形を 2 番目に(ユーザ指定 3677:
    // 正解はバーデンです → 正解はBadenです を 2 番目に)。既に 2 番目までにラテン文字の形があれば触らない
    static func latinCounterpartOfKatakanaTop(_ candidates: [String], latinFor: (_ reading: String) -> String?) -> [String] {
        guard let top = candidates.first, top.contains(where: { ("ァ"..."ヺ").contains($0) }) else { return candidates }
        if candidates.prefix(2).contains(where: { $0.unicodeScalars.contains(where: isLatinLetterScalar) }) { return candidates }
        let characters = Array(top)
        var index = 0
        while index < characters.count {
            guard ("ァ"..."ヺ").contains(characters[index]) else { index += 1; continue }
            var end = index
            while end < characters.count, ("ァ"..."ヺ").contains(characters[end]) || characters[end] == "ー" || characters[end] == "・" { end += 1 }
            let run = characters[index..<end].filter { $0 != "・" }
            // 前後が漢字の語の中のカタカナ(赤ワイン用/タイ料理)は 1 語の一部なので作らない(赤Wine用/Tai料理 になっていた)
            let kanjiBefore = index > 0 && isKanjiCharacter(characters[index - 1])
            // 後ろの漢字が 等/種/地方/地区/地域 なら語の切れ目(ソーヴィニヨン等/ミッション種/プロヴァンス地方)なので作る
            let rest = String(characters[end...])
            let kanjiAfter = end < characters.count && isKanjiCharacter(characters[end])
                && !Self.latinCounterpartAllowedKanjiFollowers.contains(where: { rest.hasPrefix($0) })
            if run.count >= 2, !kanjiBefore, !kanjiAfter {
                let reading = String(run.map { character -> Character in
                    guard character != "ー", let scalar = character.unicodeScalars.first, let hiragana = Unicode.Scalar(scalar.value - 0x60) else {
                        return character
                    }
                    return Character(hiragana)
                })
                if let latin = latinFor(reading) {
                    let variant = String(characters[..<index]) + latin + String(characters[end...])
                    var result = candidates.filter { $0 != variant }
                    result.insert(variant, at: min(1, result.count))
                    return result
                }
            }
            index = end
        }
        return candidates
    }

    static let latinCounterpartAllowedKanjiFollowers: [String] = ["等", "種", "地方", "地区", "地域"]

    // 先頭がラテン文字の語で始まり(Appleの株)、2 番目がそのカタカナの形でないとき、読みの頭からその語を引いて
    // カタカナの表記に替えた形(アップルの株)を 2 番目に置く(ユーザ報告 3687: あっぷるのかぶ が Appleの株、Appleのカブ で、
    // アップルの株 は別解の上位に入っていなかった)。カタカナは語彙の表記(scriptCounterpartSurface)だけを使う
    func leadingLatinKatakanaCounterpart(reading: String, candidates: [String]) -> [String] {
        guard let top = candidates.first,
            top.unicodeScalars.first.map(Self.isLatinLetterScalar) == true else { return candidates }
        if candidates.count >= 2, Self.isScriptCounterpartPair(top, candidates[1]) { return candidates }
        let characters = Array(top)
        var end = 0
        while end < characters.count,
            characters[end].unicodeScalars.allSatisfy({ Self.isLatinLetterScalar($0) || " '’-.&".unicodeScalars.contains($0) }) {
            end += 1
        }
        guard end < characters.count else { return candidates }
        let latin = String(characters[..<end]).trimmingCharacters(in: .whitespaces)
        let normalized = Array(KanaTextNormalizer.normalizedReading(reading))
        let supplemental = store.loadSupplementalSystemDictionary()
        for length in stride(from: min(normalized.count - 1, 24), through: 2, by: -1) {
            let prefix = String(normalized[..<length])
            guard supplemental.candidates(for: prefix).contains(latin)
                || (KanaKanjiSeedDictionary.seed[prefix]?.contains(latin) ?? false) else { continue }
            // 抑制した表記(まっくおーえす→マックオーエス)は作らない
            guard let katakana = scriptCounterpartSurface(for: prefix, wantsLatin: false, plainKatakana: nil),
                !(store.suppressedCandidatesByReading()[prefix]?.contains(katakana) ?? false) else {
                return candidates
            }
            let variant = katakana + String(characters[end...])
            var result = candidates.filter { $0 != variant }
            result.insert(variant, at: min(1, result.count))
            return result
        }
        return candidates
    }

    // 先頭でカタカナの直後にラテン文字が続く(スタートLINE)とき、ラテン文字を含まない同じ形(スタートライン)が上位にあれば
    // 先頭へ(3720: らいん に LINE を足したら すたーとらいん が スタートLINE になった)。カタカナの語に続けて書くのは
    // カタカナの語(複合語)。ラテン文字が先の形(iPhoneケース)と、助詞などを挟む形(ゼミはLINEで)は対象外
    static func katakanaCompoundOverKatakanaLatinTop(_ candidates: [String]) -> [String] {
        guard candidates.count >= 2, let top = candidates.first else { return candidates }
        func isKatakana(_ c: Character) -> Bool { ("ァ"..."ヺ").contains(c) || c == "ー" }
        let characters = Array(top)
        guard characters.indices.dropFirst().contains(where: { index in
            isKatakana(characters[index - 1]) && characters[index].unicodeScalars.contains(where: isLatinLetterScalar)
        }) else { return candidates }
        func skeleton(_ text: String) -> String {
            String(text.filter { !isKatakana($0) && $0 != "・" && !$0.unicodeScalars.contains(where: isLatinLetterScalar) && $0 != " " })
        }
        let topSkeleton = skeleton(top)
        guard let index = candidates.indices.dropFirst().prefix(5).first(where: { index in
            let candidate = candidates[index]
            return !candidate.unicodeScalars.contains(where: isLatinLetterScalar) && skeleton(candidate) == topSkeleton
        }) else { return candidates }
        var result = candidates
        let katakana = result.remove(at: index)
        result.insert(katakana, at: 0)
        return result
    }

    // 先頭がカタカナとラテン文字の混ぜ書き(シェリーがApera/ビンゲンはRheinhessen)で、候補に全部ラテン文字の形があれば先頭へ
    // (このあと promoteKatakanaCounterpartOfLatinTop が全部カタカナの形を 2 番目に置く。learningBOX 検査 3684、ユーザ指定:
    // ラテン文字が先、カタカナが 2 番目)。漢字に続くカタカナ(赤ワイン/タイ料理)は語の一部なので、それがあれば触らない
    static func allLatinOverMixedTop(_ candidates: [String]) -> [String] {
        guard candidates.count >= 2, let top = candidates.first,
            top.unicodeScalars.contains(where: isLatinLetterScalar) else { return candidates }
        func isKatakana(_ c: Character) -> Bool { ("ァ"..."ヺ").contains(c) || c == "ー" || c == "・" }
        func isLatin(_ c: Character) -> Bool {
            c.unicodeScalars.allSatisfy { isLatinLetterScalar($0) || " '’-.&®!".unicodeScalars.contains($0) }
        }
        let characters = Array(top)
        guard characters.contains(where: { ("ァ"..."ヺ").contains($0) }) else { return candidates }
        for (index, character) in characters.enumerated() where isKatakana(character) {
            if index > 0, isKanjiCharacter(characters[index - 1]) { return candidates }
            if index + 1 < characters.count, isKanjiCharacter(characters[index + 1]) { return candidates }
        }
        let rest = String(top.filter { !isLatin($0) && !isKatakana($0) })
        guard let index = candidates.indices.dropFirst().first(where: { index in
            let candidate = candidates[index]
            return !candidate.contains(where: isKatakana)
                && candidate.unicodeScalars.contains(where: isLatinLetterScalar)
                && String(candidate.filter { !isLatin($0) }) == rest
        }) else { return candidates }
        var result = candidates
        let latin = result.remove(at: index)
        result.insert(latin, at: 0)
        return result
    }

    // 先頭と 2 番目がラテン文字とカタカナの表記違い(Portは/ポートは)か。候補欄で単文節の 1 位を連文節の 2 番目に
    // 差し込むとき、この組なら 3 番目にする(learningBOX 検査 3684: ぽーとは の Portは が ポーとは に押されて 3 番目だった)
    static func isScriptCounterpartPair(_ first: String, _ second: String) -> Bool {
        func isKatakana(_ c: Character) -> Bool { ("ァ"..."ヺ").contains(c) || c == "ー" || c == "・" }
        func isLatin(_ c: Character) -> Bool {
            c.unicodeScalars.allSatisfy { isLatinLetterScalar($0) || " '’-.&®!".unicodeScalars.contains($0) }
        }
        let firstHasLatin = first.contains(where: { $0.unicodeScalars.contains(where: isLatinLetterScalar) })
        let secondHasLatin = second.contains(where: { $0.unicodeScalars.contains(where: isLatinLetterScalar) })
        guard firstHasLatin != secondHasLatin else { return false }
        let (latinSide, katakanaSide) = firstHasLatin ? (first, second) : (second, first)
        guard katakanaSide.contains(where: isKatakana) else { return false }
        return String(latinSide.filter { !isLatin($0) && !isKatakana($0) }) == String(katakanaSide.filter { !isKatakana($0) })
    }

    // 連文節の後処理が 2 番目に置いた表記違い(何か/なんか・のたれ/のタレ・のたびに/の度に。どれもユーザ指定 3710)。
    // 候補欄で単文節の 1 位を差し込むときは、この組も 3 番目にする(3711、ユーザ報告: なんかいってや で 単文節の 1 位
    // 何回ってや が 2 番目に入り、なんか言ってや が 3 番目だった)
    static let pinnedSecondSubstitutions: [(String, String)] = [("何か", "なんか"), ("のたれ", "のタレ"), ("のたびに", "の度に")]
    public static func keepsSecondAgainstSingleBest(_ first: String, _ second: String) -> Bool {
        isScriptCounterpartPair(first, second) || isKanaScriptVariantPair(first, second) || pinnedSecondSubstitutions.contains {
            first.contains($0.0) && first.replacingOccurrences(of: $0.0, with: $0.1) == second
        }
    }

    // 単文節: 先頭がカタカナだけならラテン文字だけの候補を、ラテン文字だけならカタカナだけの候補を 2 番目に(3677)
    static func scriptCounterpartSecond(_ candidates: [String]) -> [String] {
        guard candidates.count >= 3, let top = candidates.first else { return candidates }
        func isKatakanaOnly(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { ("ァ"..."ヺ").contains($0) || $0 == "ー" || $0 == "・" } }
        func isLatinOnly(_ s: String) -> Bool {
            s.unicodeScalars.contains(where: isLatinLetterScalar)
                && s.unicodeScalars.allSatisfy { isLatinLetterScalar($0) || " '’-.&".unicodeScalars.contains($0) || ("0"..."9").contains(Character($0)) }
        }
        let wanted: (String) -> Bool
        let alreadyMixed: (String) -> Bool
        if isKatakanaOnly(top) {
            wanted = isLatinOnly
            alreadyMixed = { $0.unicodeScalars.contains(where: isLatinLetterScalar) }
        } else if isLatinOnly(top) {
            wanted = isKatakanaOnly
            alreadyMixed = { $0.contains(where: { ("ァ"..."ヺ").contains($0) }) }
        } else {
            return candidates
        }
        // 2 番目がもう一方の文字を含んでいれば触らない(ベライヒSaar/マスカット・ベイリーA を別の書き方で押し出さない)。
        // 2 番目が先頭の大文字・®/™ 違いだけ(VINOTERAS/ジップロック®)のときも、指定の並び(3289/2698)を守る
        // ラテン文字の形が先頭から複数続くとき(Beaujolais-Villages/Beaujolais Villages)は、それを全部先に残し、カタカナを
        // その直後に入れる(3816、ユーザ指定。3677 の『ラテン文字が先・カタカナが 2 番め』をラテン文字が複数の場合に広げた)
        if isLatinOnly(top) {
            // 大文字・小文字だけの違い(Seasoning/seasoning)は別の形と数えない(3661 の指定: Seasoning の次は シーズニング)
            let latinRunEnd = candidates.indices.dropFirst().first(where: {
                !isLatinOnly(candidates[$0]) || candidates[$0].lowercased() == top.lowercased()
            }) ?? candidates.endIndex
            if latinRunEnd > 1 {
                guard latinRunEnd < candidates.endIndex, !wanted(candidates[latinRunEnd]), !alreadyMixed(candidates[latinRunEnd]),
                    let index = candidates.indices.dropFirst(latinRunEnd + 1).first(where: { wanted(candidates[$0]) }) else {
                    return candidates
                }
                var result = candidates
                let moved = result.remove(at: index)
                result.insert(moved, at: latinRunEnd)
                return result
            }
        }
        let second = candidates[1]
        let strippedSecond = second.replacingOccurrences(of: "®", with: "").replacingOccurrences(of: "™", with: "")
        // 大文字・小文字の違いは、全部大文字の商標の書き方(VINOTERAS)だけ同じ語とみなす(Méthode ancestrale/seasoning は別扱い)
        let isAllCapsVariant = second == second.uppercased() && second != top && second.uppercased() == top.uppercased()
        if wanted(second) || alreadyMixed(second) || strippedSecond == top || isAllCapsVariant {
            return candidates
        }
        guard let index = candidates.indices.dropFirst(2).first(where: { wanted(candidates[$0]) }) else { return candidates }
        var result = candidates
        let moved = result.remove(at: index)
        result.insert(moved, at: 1)
        return result
    }

    static func promoteKatakanaCounterpartOfLatinTop(
        _ candidates: [String], isKnownKatakana: (_ reading: String, _ katakana: String) -> String? = { _, _ in nil }
    ) -> [String] {
        guard candidates.count > 2, let top = candidates.first,
            top.unicodeScalars.contains(where: isLatinLetterScalar) else {
            return candidates
        }
        func isKatakana(_ c: Character) -> Bool { ("ァ"..."ヺ").contains(c) || c == "ー" || c == "・" }
        func isLatinRunCharacter(_ c: Character) -> Bool {
            c.unicodeScalars.allSatisfy { isLatinLetterScalar($0) || " '’-.&®!".unicodeScalars.contains($0) }
        }
        let topRest = String(top.filter { !isLatinRunCharacter($0) && !isKatakana($0) })
        func isCounterpart(_ candidate: String) -> Bool {
            !candidate.unicodeScalars.contains(where: isLatinLetterScalar)
                && candidate.contains(where: isKatakana)
                && String(candidate.filter { !isKatakana($0) }) == topRest
        }
        // 中黒つき(グラン・クリュは)が候補にあれば中黒なし(グランクリュは)より先に選ぶ(3677)
        let dottedIndices = candidates.indices.dropFirst(1).filter { isCounterpart(candidates[$0]) && candidates[$0].contains("・") }
        // 中黒つきが 2 つ以上あれば、カタカナの部分が語彙の表記と同じものを先に(learningBOX 検査 3684: Cinque Terreとは の
        // 2 番目が辞書の チンクェ・テッレとは で、語彙の チンクエ・テッレとは は 3 番目だった)
        func isVocabularySpelling(_ candidate: String) -> Bool {
            let run = String(candidate.filter(isKatakana))
            let reading = String(run.filter { $0 != "・" }.map { character -> Character in
                guard character != "ー", let scalar = character.unicodeScalars.first, let hiragana = Unicode.Scalar(scalar.value - 0x60) else {
                    return character
                }
                return Character(hiragana)
            })
            return isKnownKatakana(reading, run) == run
        }
        let dottedIndex = dottedIndices.count >= 2
            ? (dottedIndices.first(where: { isVocabularySpelling(candidates[$0]) }) ?? dottedIndices.first)
            : dottedIndices.first
        if dottedIndex == 1 {
            return candidates
        }
        guard let index = dottedIndex ?? candidates.dropFirst(2).firstIndex(where: isCounterpart) else {
            return synthesizedKatakanaCounterpartOfLatinTop(
                candidates, isKatakana: isKatakana, isLatinRunCharacter: isLatinRunCharacter, isKnownKatakana: isKnownKatakana)
        }
        var result = candidates
        let katakana = result.remove(at: index)
        result.insert(katakana, at: 1)
        return result
    }

    // カタカナの形が候補に無いとき、ラテン文字の部分だけがひらがなの候補(Cruが集中している ⇔ くりゅが集中している)から
    // カタカナの形(クリュが集中している)を作って 2 番目に置く(learningBOX 検査 3667。Crus が 2 番目で クリュ が無かった)
    private static func synthesizedKatakanaCounterpartOfLatinTop(
        _ candidates: [String], isKatakana: (Character) -> Bool, isLatinRunCharacter: (Character) -> Bool,
        isKnownKatakana: (_ reading: String, _ katakana: String) -> String?
    ) -> [String] {
        guard let top = candidates.first else { return candidates }
        let topCharacters = Array(top)
        for candidate in candidates.dropFirst() where !candidate.unicodeScalars.contains(where: isLatinLetterScalar) {
            let other = Array(candidate)
            var prefix = 0
            while prefix < min(topCharacters.count, other.count), topCharacters[prefix] == other[prefix] { prefix += 1 }
            var suffix = 0
            while suffix < min(topCharacters.count, other.count) - prefix,
                topCharacters[topCharacters.count - 1 - suffix] == other[other.count - 1 - suffix] { suffix += 1 }
            let latinPart = topCharacters[prefix..<(topCharacters.count - suffix)]
            let kanaPart = other[prefix..<(other.count - suffix)]
            guard !latinPart.isEmpty, !kanaPart.isEmpty, latinPart.allSatisfy(isLatinRunCharacter),
                kanaPart.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" }) else { continue }
            let katakanaPart = kanaPart.map { character -> Character in
                guard let scalar = character.unicodeScalars.first, ("ぁ"..."ゖ").contains(character),
                    let converted = Unicode.Scalar(scalar.value + 0x60) else { return character }
                return Character(converted)
            }
            // 辞書・seed・補助語彙にあるカタカナ語だけ(macOS⇔まっくおーえす から マックオーエス を作らない)。語彙の表記(グラン・クリュ)を使う
            guard let known = isKnownKatakana(String(kanaPart), String(katakanaPart)) else { continue }
            let synthesized = String(topCharacters[..<prefix]) + known + String(topCharacters[(topCharacters.count - suffix)...])
            var result = candidates.filter { $0 != synthesized }
            result.insert(synthesized, at: 1)
            return result
        }
        return candidates
    }

    // 酒税の分類の話(発泡性酒類/醸造酒類/酒税法による酒類/酒類ごとのアルコール分)では しゅるい を 酒類 に(ユーザ指定 3669)。
    // 一般の文は 種類 が先(ワインの種類 は 種類 のまま。酒類 は元から 2 番目)。読みに分類の語があるときだけ、
    // 先頭の候補の 種類 を 酒類 に替えた形を先頭に置く
    static let liquorCategoryContextReadings: [String] = [
        "しゅぜい", "はっぽうせい", "じょうぞうしゅ", "じょうりゅうしゅ", "こんせいしゅ", "あるこーるぶん"
    ]
    static func liquorCategoryOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.contains("しゅるい"), let top = candidates.first, top.contains("種類"),
            liquorCategoryContextReadings.contains(where: { reading.contains($0) }) else {
            return candidates
        }
        let replaced = top.replacingOccurrences(of: "種類", with: "酒類")
        return [replaced] + candidates.filter { $0 != replaced }
    }

    // 醸造の工程・原料の話の つくる も 造る(learningBOX 検査 3693 の [直す] 約 40 行。教材は 造ら 727:作ら 63)。
    // 酒の語がある文は下の brewingMakeOrthographyOrdered(3675)が受け持つ。ここはそれに無い語を補う:
    // 蒸溜/醗酵/混醸 は工程そのものなのでどの つくる でも。乳・チーズ・熟成 等は一般の料理(牛乳でプリンを作る/
    // チーズケーキを作る)があるので、受身(つくられ)か が/で/から/も/は の直後に限る。小麦/果物/ハーブ は
    // パンやジャム(小麦から作られる)と区別できないので入れない。カクテルは混ぜて作るものなので 作る のまま(ユーザ指定 3716。
    // 3695 は かくてる を手掛かりにしていた)。ワインの語があっても カクテル の文は 造 にしない(brewingCocktailReading)
    static let brewingProcessContextReadings: [String] = [
        "じょうりゅう", "はっこう", "こんじょう"
    ]
    static let brewingCocktailReading = "かくてる"
    static let brewingProductContextReadings: [String] = [
        "じゅくせい", "ぎゅうにゅう", "ようにゅう", "やぎにゅう", "ばくが", "ちーず", "しーどる", "ろぜ",
        "あまくち", "からくち", "しゃるどね"
    ]
    static func brewingTsukuruOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.contains("つく"), !reading.contains(brewingCocktailReading), let top = candidates.first, top.contains("作") else {
            return candidates
        }
        let readingChars = Array(reading)
        let conjugationTails: Set<Character> = ["ら", "り", "る", "れ", "ろ", "っ"]
        let strong = brewingProcessContextReadings.contains(where: { reading.contains($0) })
        let product = brewingProductContextReadings.contains(where: { reading.contains($0) })
        guard strong || product else { return candidates }
        var qualifies = strong
        if !qualifies {
            var index = 0
            while index + 2 < readingChars.count {
                if readingChars[index] == "つ", readingChars[index + 1] == "く", conjugationTails.contains(readingChars[index + 2]) {
                    let passive = index + 3 < readingChars.count && readingChars[index + 2] == "ら" && readingChars[index + 3] == "れ"
                    let before = String(readingChars[max(0, index - 2)..<index])
                    if passive || ["が", "で", "も", "は"].contains(where: { before.hasSuffix($0) }) || before == "から" {
                        qualifies = true
                        break
                    }
                }
                index += 1
            }
        }
        guard qualifies else { return candidates }
        var characters = Array(top)
        var changed = false
        for index in characters.indices.dropLast() where characters[index] == "作" && conjugationTails.contains(characters[index + 1]) {
            characters[index] = "造"
            changed = true
        }
        guard changed else { return candidates }
        let rewritten = String(characters)
        return [rewritten] + candidates.filter { $0 != rewritten }
    }

    // 読みそのままのかなの候補を末尾に置く読みの頭(よぶんだよね は 余分だよね、呼ぶんだよね… の後ろ。かなが 2〜3 番めだった。
    // 3850、ユーザ指定)
    static let kanaLastReadingPrefixes: [String] = ["よぶんだ", "よぶんです"]

    // かなを 2 番めに置く並べ替え(kanaSecondVariantOrdered)の後に呼ぶ。単文節では末尾へ移す。連文節では外す
    // (画面は連文節の候補の後ろに単文節の候補を並べるので、連文節の中の末尾では 3 番めに残る)
    static func kanaLastOrdered(reading: String, candidates: [String], removes: Bool = false) -> [String] {
        guard candidates.count >= 2, kanaLastReadingPrefixes.contains(where: { reading.hasPrefix($0) }),
            candidates.contains(reading) else {
            return candidates
        }
        return candidates.filter { $0 != reading } + (removes ? [] : [reading])
    }

    // になっ〜(になっています/になってる/になっていた)は に+なる の かな を先頭に。担う の活用(担っています)は を の後ろで
    // 使う語で、単語だけ打つ になっ〜 は ○○になっています の続きがふつう(4059、ユーザ指定)。になう/にない/になわ は
    // 担う にしか無い形なので触らない。かなが候補に無ければそのまま
    static func niNatteKanaFirstOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.hasPrefix("になっ"), let index = candidates.firstIndex(of: reading), index > 0 else {
            return candidates
        }
        var result = candidates
        result.remove(at: index)
        result.insert(reading, at: 0)
        return result
    }

    // て形の後ろの ほしい は補助の用法でかなが先(してほしかった/教えてほしいです/やめてほしくない。して欲しかった が先頭だった。
    // 3859、ユーザ指定)。それが欲しかった/水が欲しい のように動詞に付かない 欲しい は漢字のまま。活用したかなの ほしかった は
    // ラティスに語が無く(ほしい だけ)、全部かなの最良(してほしい)は捨てられて 欲しい への差し替えが先頭になるので、
    // 並びの最後で 先頭の候補の て欲し/で欲し を かなに替えた形を先頭に置き、元の先頭を 2 番めに残す
    static func teHoshiiKanaFirstOrdered(_ candidates: [String]) -> [String] {
        guard let top = candidates.first, top.contains("て欲し") || top.contains("で欲し") else {
            return candidates
        }
        let kana = top.replacingOccurrences(of: "て欲し", with: "てほし").replacingOccurrences(of: "で欲し", with: "でほし")
        return [kana, top] + candidates.filter { $0 != kana && $0 != top }
    }

    // 上の階/下の階(3936、ユーザ指定)。したのかい+助詞(の/で/では/に…)は 下の階+助詞、うえのかい は 上の階。
    // の の後ろの かい は 会/海/回 が安く、階 は候補の語にも入らない(したのかいに が したの会に、うえのかいに が 上の会に)。
    // 文の頭の した は する の過去のかなが安く 下 も負けるので、点数でなく、候補の かな の した+の/上+の の後ろを差し替える。
    // したのかい で終わるとき(〜したのかい? の問いかけ)は かな の かい を先頭にする(ユーザ指定: 区切られるときはひらがなでよい)
    static let floorFollowingParticles: [String] = [
        "では", "には", "から", "まで", "へは", "とは", "の", "で", "に", "へ", "を", "が", "は", "も", "と",
    ]
    static func upperLowerFloorOrdered(reading: String, candidates: [String]) -> [String] {
        // (読み, 候補の中の頭の表記, 差し替える表記, 助詞が続かないときも 階 にするか)
        let rules: [(reading: String, head: String, floor: String, alsoWhenBare: Bool)] = [
            ("したのかい", "したの", "下の階", false), ("うえのかい", "上の", "上の階", true),
        ]
        for rule in rules {
            guard let readingRange = reading.range(of: rule.reading) else { continue }
            let rest = reading[readingRange.upperBound...]
            let particle = floorFollowingParticles.first { rest.hasPrefix($0) }
            // 見るのは先頭の候補だけ(後ろの候補まで見ると、したのかいもの=したの買い物 の かな の候補 したのかいもの の も を
            // 助詞と取り違え、下の階もの を作った)
            guard particle != nil || rest.isEmpty, let candidate = candidates.first,
                let headRange = candidate.range(of: rule.head), headRange.upperBound < candidate.endIndex else { continue }
            let lead = candidate[..<headRange.lowerBound]
            let after = candidate[headRange.upperBound...]
            var replaced: String?
            if let particle {
                // かい の表記(1 字以上)の後ろの助詞を探し、そこから後ろは候補のまま使う
                let searchStart = after.index(after: after.startIndex)
                if let particleRange = after.range(of: particle, range: searchStart..<after.endIndex) {
                    replaced = lead + rule.floor + after[particleRange.lowerBound...]
                } else if rest == Substring(particle) {
                    // かいが=絵画 のように助詞ごと 1 語になっている
                    replaced = lead + rule.floor + particle
                }
            } else if rule.alsoWhenBare {
                replaced = lead + rule.floor
            } else {
                replaced = lead + rule.head + "かい"
            }
            if let replaced {
                return [replaced] + candidates.filter { $0 != replaced }
            }
        }
        return candidates
    }

    // 文の頭の読みごとの、頭の表記の並び(3855、ユーザ指定)。表は Rules/leading_surface_orders.tsv、掛けない続き方は
    // Rules/leading_surface_order_exclusions.tsv(4256 で Swift の表から移した)
    static func leadingSurfaceOrdered(reading: String, candidates: [String]) -> [String] {
        // 擬態語の 〜っと+する が読みの全体のとき(はっとする/ぱっとしない/とろっとした)は かな を先頭にする(4111)。1 語の読みは
        // 単文節の並びで出るので、法度する/パットしない/トロットした が先頭だった
        // 語だけの 〜っと(ぐっと/ぱっと/ふっと/わっと/ほっと/ふらっと)も かな を先頭にして、カタカナ(グット/パット/フット)は
        // その後ろ(4112、ユーザ指定。文の中だけ かな で、語だけで打つと カタカナ が先頭だった)
        if isOnomatopoeicTtoSuruReading(reading) || multiClauseOnomatopoeicTtoAdverbReadings.contains(reading) {
            return [reading] + candidates.filter { $0 != reading }
        }
        // 手がかりは、頭が表の表記の最初の候補(単文節は 橋野ほうがいいね が先頭で、表の表記で始まる候補はその後ろにある。
        // 画面は単文節の先頭を連文節の 2 番めに差し込むので、単文節の先頭も揃えておく)
        guard let (readingPrefix, row) = ConversionRuleTables.leadingSurfaceOrders.firstRow(prefixing: reading),
            !(ConversionRuleTables.leadingSurfaceOrderExclusions[readingPrefix]?.contains(where: {
                reading.dropFirst(readingPrefix.count).hasPrefix($0)
            }) ?? false) else {
            return candidates
        }
        let surfaces = row.strings
        guard let top = candidates.first(where: { candidate in surfaces.contains(where: { candidate.hasPrefix($0) }) }),
            let head = surfaces.first(where: { top.hasPrefix($0) }) else {
            return candidates
        }
        let rest = top.dropFirst(head.count)
        let lead = surfaces.map { $0 + rest }
        return lead + candidates.filter { !lead.contains($0) }
    }

    // 動詞の終止形+終助詞の かい を 2 番めに足す(たべるかい が 食べる会/食べる貝/食べる下位/食べる階 で 食べるかい が無かった。
    // 4211、ユーザ指摘: 活用形が足りない)。先頭が 会 で終わり、その前がひらがなの う段(動詞の終止形)のときだけ。
    // 見る会/考える会/飲む会 があるので先頭は変えない
    static func verbPlainFormKaiSecond(reading: String, candidates: [String]) -> [String] {
        guard reading.hasSuffix("かい"), let top = candidates.first, top.hasSuffix("会"),
            let before = top.dropLast().last, "うくぐすつぬぶむる".contains(before) else {
            return candidates
        }
        let second = String(top.dropLast()) + "かい"
        return [top, second] + candidates.dropFirst().filter { $0 != second }
    }

    // 動詞の 隣る(となる)の活用の形は候補の末尾へ(となる の先頭が 隣る、となって が 隣って だった。4211、ユーザ指定:
    // 極端に頻度が低く、もはや語源的)。名詞の 隣/隣り は触らない(隣りまで は 隣り+まで なので、連用形は ます の形だけ)。
    // 末尾へ回した結果 かな(となって)が先頭になる読みは、表示の層が連文節のかな先頭として残す
    static func rareTonaruVerbLast(reading: String, candidates: [String]) -> [String] {
        guard reading.contains("とな"), candidates.contains(where: { $0.contains("隣") }) else {
            return candidates
        }
        func isTonaruVerb(_ candidate: String) -> Bool {
            var searchStart = candidate.startIndex
            while let range = candidate.range(of: "隣", range: searchStart..<candidate.endIndex) {
                let rest = candidate[range.upperBound...]
                if let next = rest.first, "るっられろ".contains(next) {
                    return true
                }
                if ["ります", "りまし", "りませ"].contains(where: { rest.hasPrefix($0) }) {
                    return true
                }
                searchStart = range.upperBound
            }
            return false
        }
        let rare = candidates.filter(isTonaruVerb)
        guard !rare.isEmpty, rare.count < candidates.count else {
            return candidates
        }
        return candidates.filter { !isTonaruVerb($0) } + rare
    }

    // 帰る の言い回し(早く帰る/もう帰る/先に帰る/そろそろ帰る/私は帰る/帰る時間だ。4218)。文の中の かえる は LM の 変える が先で、
    // 早く変える/もう変える/先に変える/私は変える になっていた(語だけの かえる は 帰る が先頭。かえろう/かえらない/かえれ は 帰)。
    // 読みに cue があり、先頭の候補に from があるとき to に差し替える。from の直前が を のとき(設定を早く変える)は変えない。
    // 目的語が離れている文(設定は早く変える)までは見分けられないので、帰る と組むことが多い語だけを並べる。
    // ^ で始まる from は候補の頭だけ(かえるじかんだ→帰る時間だ。色を変える時間/入れ替える時間 は変えない)
    static let goHomeKaeruRewrites: [(cue: String, from: String, to: String)] = [
        ("はやくかえる", "早く変える", "早く帰る"), ("もうかえる", "もう変える", "もう帰る"), ("すぐかえる", "すぐ変える", "すぐ帰る"),
        ("まっすぐかえる", "真っ直ぐ変える", "真っ直ぐ帰る"), ("さきにかえる", "先に変える", "先に帰る"),
        ("そろそろかえる", "そろそろ変える", "そろそろ帰る"), ("いっしょにかえる", "いっしょに変える", "いっしょに帰る"),
        ("いっしょにかえる", "一緒に変える", "一緒に帰る"), ("きょうはかえる", "今日は変える", "今日は帰る"),
        ("にほんにかえる", "日本に変える", "日本に帰る"),
        ("わたしはかえる", "は変える", "は帰る"), ("わたしもかえる", "も変える", "も帰る"), ("ぼくはかえる", "は変える", "は帰る"),
        ("ぼくもかえる", "も変える", "も帰る"), ("おれはかえる", "は変える", "は帰る"), ("おれもかえる", "も変える", "も帰る"),
        ("かえるじかん", "^変える時間", "帰る時間"),
        // 帰るのが遅い/早い(かえるのがおそい が 変えるのが遅い、かえるがおそい が 変えるが遅い だった。文の頭だけ。
        // 色を変えるのが遅い は変えない。4238、ユーザ指定)
        ("かえるのがおそ", "^変えるのが遅", "帰るのが遅"), ("かえるがおそ", "^変えるが遅", "帰るが遅"),
        ("かえるのがはや", "^変えるのが早", "帰るのが早"), ("かえるがはや", "^変えるが早", "帰るが早"),
        ("かえるのおそ", "^変えるの遅", "帰るの遅"), ("かえるのはや", "^変えるの早", "帰るの早"),
    ]

    // 足/脚 の書き分け(4218、ユーザ指定)。手がかりが無ければ 足(両足/片足/右足/左足 も)。脚の全体の形や姿勢を言う語が前後にあるときだけ
    // 脚 に差し替える。小説の検査の原文では 両足 11 か所/両脚 13 か所で、踏んばる/ステップ/つく/蹴る(足先・接地)は 足、
    // 開く/組む/投げ出す/つけ根/自由がきかない/すくむ/太い/腰(脚の全体)は 脚 と分かれていた。
    // あし の直後に続く読みと、その表記(裸の 足 は表記まで一致したときだけ差し替える。両足/片足/右足/左足 は語ごと)。
    // 入れないもの: をのば(足を延ばす=遠出)、をくじ(足首)。がもつれ/をひきず は 足 と書くことも多いが、ユーザ指定で 脚 に。
    // をのせ は りょうあし だけ 脚(椅子に両脚を乗せる)。裸の あし と 片足/右足/左足 は足先を乗せる言い方なので 足 のまま(4219、ユーザ指定)
    static let legSenseAshiFollowers: [(reading: String, surfaces: [String])] = [
        ("がもつれ", ["がもつれ", "が縺れ"]), ("をひきず", ["を引きず", "を引き摺", "をひきず"]),
        ("をくむ", ["を組む"]), ("をくみ", ["を組み"]), ("をくん", ["を組ん"]), ("をくま", ["を組ま"]), ("をくめ", ["を組め"]), ("をくも", ["を組も"]),
        ("をひら", ["を開"]), ("をおおきくひら", ["を大きく開"]), ("をひろげ", ["を広げ", "を拡げ"]), ("をおおきくひろげ", ["を大きく広げ"]),
        ("をとじ", ["を閉じ"]), ("をまげ", ["を曲げ"]), ("をなげだ", ["を投げ出", "を投げだ"]), ("をつっぱ", ["を突っ張", "を突っぱ", "をつっぱ"]),
        ("をかつ", ["を担", "をかつ"]), ("をもちあげ", ["を持ち上げ"]), ("をかかえ", ["を抱え"]), ("をからめ", ["を絡め"]), ("をからま", ["を絡ま"]),
        ("のつけね", ["の付け根", "のつけ根", "の付根"]), ("のじゆう", ["の自由"]), ("のあいだ", ["の間"]), ("のきんにく", ["の筋肉"]),
        ("のながさ", ["の長さ"]), ("のふとさ", ["の太さ"]),
        // がふと だけだと 両足がふと止まった(副詞の ふと)を巻き込むので、形容詞の形まで書く
        ("がすく", ["が竦", "がすく"]), ("がながい", ["が長い"]), ("がながく", ["が長く"]), ("がほそい", ["が細い"]), ("がほそく", ["が細く"]),
        ("がふとい", ["が太い"]), ("がふとく", ["が太く"]), ("がみじかい", ["が短い"]),
        ("とこし", ["と腰"]), ("やこし", ["や腰"]), ("とうで", ["と腕"]), ("やうで", ["や腕"]),
        ("につたわ", ["に伝わ"]), ("からはぎと", ["からはぎ取", "から剥ぎ取", "からはぎと"]), ("ではさ", ["で挟", "ではさ"]),
    ]
    // あし の直前に付く読みと、その表記(太い脚/長い脚/伸びた脚/ストッキングに包まれた脚/腕と脚/腰と脚)。手と足 は 足 のまま
    static let legSenseAshiPrecedents: [(reading: String, surfaces: [String])] = [
        ("ふとい", ["太い"]), ("ほそい", ["細い"]), ("ながい", ["長い"]), ("みじかい", ["短い"]), ("すらりとした", ["すらりとした"]),
        ("のびた", ["伸びた", "のびた"]), ("のびている", ["伸びている", "のびている"]), ("つつまれた", ["包まれた", "つつまれた"]),
        ("うでと", ["腕と"]), ("うでや", ["腕や"]), ("こしと", ["腰と"]), ("こしや", ["腰や"]),
    ]
    static let legSenseAshiPrefixedWords: [(reading: String, foot: String, leg: String)] = [
        ("りょうあし", "両足", "両脚"), ("かたあし", "片足", "片脚"), ("みぎあし", "右足", "右脚"), ("ひだりあし", "左足", "左脚"),
    ]
    static func legSenseAshiRewritten(reading: String, top: String) -> String {
        guard reading.contains("あし"), top.contains("足") else {
            return top
        }
        var result = top
        for word in legSenseAshiPrefixedWords where reading.contains(word.reading) && result.contains(word.foot) {
            let hit = legSenseAshiFollowers.contains { reading.contains(word.reading + $0.reading) }
                || (word.reading == "りょうあし" && reading.contains("りょうあしをのせ"))
                || legSenseAshiPrecedents.contains { reading.contains($0.reading + word.reading) }
            if hit, let range = result.range(of: word.foot) {
                result.replaceSubrange(range, with: word.leg)
            }
        }
        // 裸の 足(語の頭にあるものだけ: 文頭か、ひらがなの直後。満足/両足/土足 の 足 は別の語)
        func replacingBareFoot(_ text: String, before tail: String) -> String {
            var text = text
            var searchStart = text.startIndex
            while let range = text.range(of: "足" + tail, range: searchStart..<text.endIndex) {
                let isWordStart = range.lowerBound == text.startIndex
                    || text[text.index(before: range.lowerBound)].unicodeScalars.allSatisfy { (0x3041...0x309F).contains($0.value) }
                guard isWordStart else {
                    searchStart = range.upperBound
                    continue
                }
                let offset = text.distance(from: text.startIndex, to: range.lowerBound) + 1 + tail.count
                text.replaceSubrange(range, with: "脚" + tail)
                searchStart = text.index(text.startIndex, offsetBy: offset)
            }
            return text
        }
        for follower in legSenseAshiFollowers where reading.contains("あし" + follower.reading) {
            for surface in follower.surfaces {
                result = replacingBareFoot(result, before: surface)
            }
        }
        // 前に付く語: 表記+足 を 表記+脚 に。足 の後ろが漢字(長い足取り/腕と足首)なら別の語なので変えない
        for precedent in legSenseAshiPrecedents where reading.contains(precedent.reading + "あし") {
            for surface in precedent.surfaces {
                guard let range = result.range(of: surface + "足") else {
                    continue
                }
                if range.upperBound < result.endIndex,
                    result[range.upperBound].unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
                    continue
                }
                result.replaceSubrange(range, with: surface + "脚")
            }
        }
        return result
    }

    // 漢数字を 1 字ずつ並べた数(一六三/二一五)の直後のアラビア数字は漢数字にそろえる(いちろくさんせんち が 一六3センチ になった。
    // 最後の 1 字+単位 だけが 数+単位 の 1 語に組まれる。4218)
    static func kanjiDigitRunConsistent(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0x30...0x39).contains($0.value) }) else {
            return text
        }
        let kanjiDigits: [Character] = ["〇", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        var result = ""
        var previousIsKanjiDigit = false
        for character in text {
            if previousIsKanjiDigit, let value = character.wholeNumberValue, character.isASCII {
                result.append(kanjiDigits[value])
                continue
            }
            result.append(character)
            previousIsKanjiDigit = kanjiDigits.contains(character)
        }
        return result
    }

    // 副詞の あえて(敢えて)と、会う の可能の て形の 会えて の取り違えを、前後の語で直す(4248、ユーザ指定: うちではあえて が
    // うちでは会えて だった)。格子は は→会えて の組が強く、後ろに動詞が続く形(うちではあえて使わない)だけ かな になっていた。
    // 1) は/も の直後(には/にも/とは/とも は人が相手なので除く)の 会えて は、後ろが文の終わりか、会う の続きでない語のとき あえて
    //    (うちではあえて/私はあえて/彼はあえて黙っていた)。会えてよかった/会えていない/会えてうれしい は 会えて のまま
    // 2) に/と(+は/も)の直後の あえて は、後ろが 会う の続き(いない/いる/ない/よかった)のとき 会えて(彼にはあえていない だった)
    static let aeteMeetingContinuations = ["よかっ", "良かっ", "うれし", "嬉し", "光栄", "幸せ", "ほっと", "安心", "感", "い", "な", "る", "た"]
    static func adverbAeteOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.contains("あえて"), let top = candidates.first else { return candidates }
        func continuesMeeting(_ tail: Substring) -> Bool {
            aeteMeetingContinuations.contains(where: { tail.hasPrefix($0) })
        }
        var rewritten: String?
        if let range = top.range(of: "会えて") {
            let head = top[..<range.lowerBound]
            let tail = top[range.upperBound...]
            if let last = head.last, last == "は" || last == "も", let before = head.dropLast().last, before != "に", before != "と",
                !continuesMeeting(tail) {
                rewritten = head + "あえて" + tail
            }
        } else if let range = top.range(of: "あえて") {
            let head = top[..<range.lowerBound]
            let tail = top[range.upperBound...]
            if ["には", "にも", "とは", "とも", "に", "と"].contains(where: { head.hasSuffix($0) }), head.count >= 2, continuesMeeting(tail) {
                rewritten = head + "会えて" + tail
            }
        }
        guard let rewritten else { return candidates }
        return [rewritten] + candidates.filter { $0 != rewritten }
    }

    // すきすぎる は 好き過ぎる、好きすぎる の順(すきすぎて が すきすぎて、漉きすぎて、透きすぎて… で 好きすぎて は 8 番め、
    // 好き過ぎて は無かった。4250、ユーザ指定)。すく の活用(漉き/透き/空き/梳き)と同じ読みになるので、格子の順では決まらない。
    // お腹/電車/道 などが すく 文脈は すきすぎ、空きすぎ の順、髪/紙/海苔 を すく 文脈はそのまま
    static let sukiSugiForms = ["好き", "すき", "漉き", "透き", "抄き", "空き", "梳き", "鋤き"]
    static let sukiSugiEmptyContexts = ["お腹", "おなか", "腹", "電車", "道", "席"]
    static let sukiSugiCombingReadings = ["かみを", "かみのけを", "のりを", "わしを"]
    static func sukiSugiOrdered(reading: String, candidates: [String]) -> [String] {
        guard let position = reading.range(of: "すきすぎ"),
            !sukiSugiCombingReadings.contains(where: { reading[..<position.lowerBound].hasSuffix($0) }),
            let top = candidates.first,
            let range = sukiSugiForms.lazy.compactMap({ top.range(of: $0 + "すぎ") ?? top.range(of: $0 + "過ぎ") }).first else {
            return candidates
        }
        let head = String(top[..<range.lowerBound])
        let tail = String(top[range.upperBound...])
        let noun = head.last.map { "がもは".contains($0) } ?? false ? String(head.dropLast()) : head
        let middles = sukiSugiEmptyContexts.contains(where: { noun.hasSuffix($0) }) ? ["すきすぎ", "空きすぎ"] : ["好き過ぎ", "好きすぎ"]
        let lead = middles.map { head + $0 + tail }
        return lead + candidates.filter { !lead.contains($0) }
    }

    // ベトナムの地名(ハノイ/ホーチミン/ダナン/ホイアン/ベトナム)が読みにあるとき、地名をつなぐ言葉の隣の ふえ は フエ(都市。
    // はのいからふえへ が ハノイから増えへ、はのいとふえ が ハノイと笛 だった。4248、ユーザ指定)。フエ は語だけでは 4 番め
    // (seed の ふえ)で、格子でも 笛/増え より高い。離れた語は格子の組の加点が届かないので、先頭の候補の表記を差し替える。
    // の でつながる形(ベトナムの笛=楽器)と、動詞の 増える の活用(ハノイで人が増えた)は変えない
    static let hueCityCueReadings = ["はのい", "ほーちみん", "だなん", "ほいあん", "べとなむ"]
    static let hueCityLinkingHeads = ["から", "と", "や", "も", "、", "・"]
    static let hueCityDestinationTails = ["へ", "まで", "から", "経由", "行き"]
    static let hueCityParticleTails = ["へ", "まで", "から", "経由", "行き", "と", "や", "も", "に", "は", "が", "を", "で", "、", "・"]

    static func hueCityRewritten(reading: String, top: String) -> String {
        guard reading.contains("ふえ"), !top.contains("フエ"), hueCityCueReadings.contains(where: { reading.contains($0) }) else {
            return top
        }
        var rewritten = top
        for word in ["笛", "増え", "ふえ"] {
            var searchStart = rewritten.startIndex
            while let range = rewritten.range(of: word, range: searchStart..<rewritten.endIndex) {
                let head = rewritten[..<range.lowerBound]
                let tail = rewritten[range.upperBound...]
                let linked = hueCityLinkingHeads.contains(where: { head.hasSuffix($0) })
                    || hueCityDestinationTails.contains(where: { tail.hasPrefix($0) })
                // 増え/ふえ は後ろが助詞か文の終わりのときだけ(増えた/増える/増えて は動詞)
                let standsAsNoun = word == "笛" || tail.isEmpty || hueCityParticleTails.contains(where: { tail.hasPrefix($0) })
                guard linked, standsAsNoun, !head.hasSuffix("の") else {
                    searchStart = range.upperBound
                    continue
                }
                let offset = rewritten.distance(from: rewritten.startIndex, to: range.lowerBound) + 2
                rewritten.replaceSubrange(range, with: "フエ")
                searchStart = rewritten.index(rewritten.startIndex, offsetBy: offset)
            }
        }
        return rewritten
    }

    // 前後の語の読みで決まる差し替え(Rules/homophone_rewrites.tsv)。印(^ $ |)の意味もそこに書いてある
    static func contextCuedHomophoneOrdered(reading: String, candidates rawCandidates: [String]) -> [String] {
        // 漢数字の並びの直後のアラビア数字を漢数字にそろえる(定義コメント参照。4218)
        var seenConsistent = Set<String>()
        let candidates = rawCandidates.map(kanjiDigitRunConsistent).filter { seenConsistent.insert($0).inserted }
        guard var rewritten = candidates.first else { return candidates }
        for rule in ConversionRuleTables.homophoneRewrites.rules(in: reading) where reading.contains(rule.targetReading) {
            if rule.from.hasPrefix("^") {
                let head = rule.from.dropFirst()
                if rewritten.hasPrefix(head) {
                    rewritten = rule.to + rewritten.dropFirst(head.count)
                }
            } else if rule.from.hasSuffix("$") {
                // 末尾だけを差し替える($ で終わる from。3806)
                let tail = rule.from.dropLast()
                if rewritten.hasSuffix(tail) {
                    rewritten = rewritten.dropLast(tail.count) + rule.to
                }
            } else if rule.from.hasPrefix("|") {
                // 語の頭だけを差し替える(| で始まる from。3899)。文頭か、ひらがなの直後にあるときだけ。
                // 数字や漢字の直後(三年のため/昨年のため)は別の語の一部なので変えない
                let body = String(rule.from.dropFirst())
                var searchStart = rewritten.startIndex
                while let range = rewritten.range(of: body, range: searchStart..<rewritten.endIndex) {
                    let isWordStart = range.lowerBound == rewritten.startIndex
                        || rewritten[rewritten.index(before: range.lowerBound)].unicodeScalars.allSatisfy { (0x3041...0x309F).contains($0.value) }
                    guard isWordStart else {
                        searchStart = range.upperBound
                        continue
                    }
                    // 置き換えた後ろから続ける(同じ言い回しが 2 回あれば両方)
                    let offset = rewritten.distance(from: rewritten.startIndex, to: range.lowerBound) + rule.to.count
                    rewritten.replaceSubrange(range, with: rule.to)
                    searchStart = rewritten.index(rewritten.startIndex, offsetBy: offset)
                }
            } else if let range = rewritten.range(of: rule.from) {
                rewritten.replaceSubrange(range, with: rule.to)
            }
        }
        // 帰る の言い回し(定義コメント参照。4218)。直前が を のときは変えない
        for rule in goHomeKaeruRewrites where reading.contains(rule.cue) {
            if rule.from.hasPrefix("^") {
                let head = rule.from.dropFirst()
                if rewritten.hasPrefix(head) {
                    rewritten = rule.to + rewritten.dropFirst(head.count)
                }
                continue
            }
            guard let range = rewritten.range(of: rule.from),
                range.lowerBound == rewritten.startIndex || rewritten[rewritten.index(before: range.lowerBound)] != "を" else {
                continue
            }
            rewritten.replaceSubrange(range, with: rule.to)
        }
        // 足/脚 の書き分け(定義コメント参照。4218)
        rewritten = legSenseAshiRewritten(reading: reading, top: rewritten)
        // ベトナムの地名と並ぶ ふえ は フエ(定義コメント参照。4248)
        rewritten = hueCityRewritten(reading: reading, top: rewritten)
        var ordered = candidates
        if rewritten != candidates.first {
            ordered = [rewritten] + candidates.filter { $0 != rewritten }
        }
        // 2 番めの指定(その読みの文だけ。3783): 先頭の一部を置き換えた形を 2 番めに置く
        for rule in contextCuedSecondCandidates where reading.contains(rule.cue) {
            guard let top = ordered.first, let range = top.range(of: rule.from) else { continue }
            let second = top.replacingCharacters(in: range, with: rule.to)
            ordered = [top, second] + ordered.dropFirst().filter { $0 != second }
        }
        // 3 番めの指定(その読みの文だけ。3823): 先頭の一部を置き換えた形を 3 番めに置く
        for rule in contextCuedThirdCandidates where reading.contains(rule.cue) {
            guard let top = ordered.first, let range = top.range(of: rule.from) else { continue }
            let third = top.replacingCharacters(in: range, with: rule.to)
            var rest = ordered.filter { $0 != third }
            rest.insert(third, at: min(2, rest.count))
            ordered = rest
        }
        // その読みの文では意味をなさない候補を外す(3820)
        for rule in contextCuedDroppedSurfaces where reading.contains(rule.cue) {
            ordered.removeAll { $0.contains(rule.surface) }
        }
        // 手がかりの語があるとき、from を含む候補すべてを to に替えた形を(並びを保って)先頭にまとめて置く(4109)。元の形は後ろに残る
        for rule in contextCuedAllCandidateRewrites where reading.contains(rule.cue) && reading.contains(rule.targetReading) {
            var lead: [String] = []
            for candidate in ordered {
                guard let range = candidate.range(of: rule.from) else { continue }
                let rewritten = candidate.replacingCharacters(in: range, with: rule.to)
                if !lead.contains(rewritten) {
                    lead.append(rewritten)
                }
            }
            if !lead.isEmpty {
                ordered = lead + ordered.filter { !lead.contains($0) }
            }
        }
        return ordered
    }

    // 読みに cue と targetReading があるとき、from を含む候補すべてを to に替えた形を先頭に並べる(4109、ユーザ指定)。
    // ばらばらにさいだんされた は バラバラに細断された、ばらばらに細断された… の順(ばらばら/細かく は 細断。語だけの さいだん は 裁断 が先頭)。
    // 先頭の 1 件だけを替える homophone_rewrites.tsv と違い、表記違い(バラバラ/ばらばら)の候補も揃えて前に出す
    static let contextCuedAllCandidateRewrites: [(cue: String, targetReading: String, from: String, to: String)] = [
        ("ばらばら", "さいだん", "裁断", "細断"), ("こまかく", "さいだん", "裁断", "細断"), ("こまかに", "さいだん", "裁断", "細断"),
        ("こなごな", "さいだん", "裁断", "細断"), ("しゅれっだー", "さいだん", "裁断", "細断"), ("みじん", "さいだん", "裁断", "細断"),
    ]

    // 読みに cue を含む文では、surface を含む候補を出さない(よくにている の 欲にている: 欲+かなの にている は意味をなさない。
    // 3820、ユーザ指定)
    // 読みに cue を含む文で、先頭の from を to に置き換えた形を 3 番めに置く(何でしたっけ/なんでしたっけ/ナンでしたっけ。3823、ユーザ指定)
    static let contextCuedThirdCandidates: [(cue: String, from: String, to: String)] = [
        ("なんでしたっけ", "何でしたっけ", "ナンでしたっけ"),
        // 利益出た分 の 3 番めは 利益で多分(上の 2 番めの表と組。ユーザ指定 3925)
        ("りえきでたぶん", "利益出た分", "利益で多分"),
        // オンザロック の 3 番めは On The Rock(ユーザ指定 3929)
        ("おんざろっく", "オンザロック", "On The Rock"),
        // 目を醒まして の 3 番めは 目をさまして(3840、ユーザ指定)
        ("めをさま", "を醒ま", "をさま"),
    ]

    static let contextCuedDroppedSurfaces: [(cue: String, surface: String)] = [
        ("よくにてい", "欲にてい"), ("よくにてる", "欲にてる"),
        // 生活習慣病 は 1 語で登録(misc)。生活習慣+びょう の組み合わせ(秒/廟/渺/鋲/猫/屛)は要らない(4215、ユーザ指定)
        ("せいかつしゅうかんびょう", "生活習慣秒"), ("せいかつしゅうかんびょう", "生活習慣廟"), ("せいかつしゅうかんびょう", "生活習慣渺"),
        ("せいかつしゅうかんびょう", "生活習慣鋲"), ("せいかつしゅうかんびょう", "生活習慣猫"), ("せいかつしゅうかんびょう", "生活習慣屛"),
        ("せいかつしゅうかんびょう", "生活習慣屏"), ("せいかつしゅうかんびょう", "生活習慣びょう"),
        // らくてん の ら句点/ら区点 は使われない(3865、ユーザ指定)
        ("らくてん", "ら句点"), ("らくてん", "ら区点"),
        // どうしか の 度ウシ科/どウシ科/土ウシ科/戸ウシ科 は要らない(先頭が 度ウシ科 だった。4211、ユーザ指定)
        ("どうしか", "ウシ科"),
        // 派 に しない/しません は続かない(とどきはしない の候補に とどき派しない/とどき破しない。4213)
        ("はしな", "派しな"), ("はしな", "破しな"), ("はしませ", "派しませ"), ("はしませ", "破しませ"),
        // 名詞の 明々後日 に る は付かない(しあさってる が 明々後日る だった。3867、ユーザ指定)
        ("しあさってる", "明々後日る"), ("しあさってる", "明明後日る"),
        // 髪を切る の次の かみを切る(名詞だけかな)は要らない(ユーザ指定 3883)
        ("かみをき", "かみを切"),
        // 人数の直後の 板 は出さない(ひとりいた が 一人板、1人板、火取り板 と 板 ばかりだった。ユーザ指定 3885)
        ("ひとりいた", "板"), ("ふたりいた", "板"), ("にんいた", "人板"), ("ごにんいた", "誤認板"),
        // 熟語訓 の後ろの 熟語君、熟語勲、熟語くん は要らない(ユーザ指定 3890)
        ("じゅくごくん", "熟語君"), ("じゅくごくん", "熟語勲"), ("じゅくごくん", "熟語くん"),
        // 板を切る の次の いたを切る、板に書く の前の いたに描く(名詞だけかな)は要らない。居た に を は続かない。
        // いたに は そこにいたに違いない があるので 書く/描く の形だけ(ユーザ指定 3889)
        ("いたを", "いたを"), ("いたにか", "いたに描"), ("いたにか", "いたに書"),
    ]

    // 読みの手掛かりがあるとき、先頭の from を to に替えた形を 2 番めに置く(ユーザ指定 3783)。
    // ふくすうかいつけられる は 複数回付けられる の次に、同音の字(浸けられる/漬けられる)でなく かなの 複数回つけられる。
    // 付ける の仲間の並び全体は変えない(この文だけ)
    static let contextCuedSecondCandidates: [(cue: String, from: String, to: String)] = [
        ("ふくすうかいつけられる", "複数回付けられる", "複数回つけられる"),
        // 利益出た分 の 2 番めは 利益でたぶん(3924 で 利益出た分 を先頭にしたら、前の先頭の 利益でたぶん/利益で多分 が
        // 候補から消えた。3 番めは下の表。ユーザ指定 3925)
        ("りえきでたぶん", "利益出た分", "利益でたぶん"),
        // ついでください/ついでもらう の 2 番めは 注いで(先頭は 継いで のまま。跡を継ぐ と 飲み物を注ぐ のどちらもある。3935)
        ("ついでくださ", "継いでくださ", "注いでくださ"), ("ついでもら", "継いでもら", "注いでもら"),
        // オンザロック の 2 番めは オン・ザ・ロック(3 番めの On The Rock は下の表。ユーザ指定 3929)
        ("おんざろっく", "オンザロック", "オン・ザ・ロック"),
        // よく似ている の 2 番めは よく煮ている(3820、ユーザ指定)
        ("よくにてい", "似てい", "煮てい"), ("よくにてる", "似てる", "煮てる"),
        // 覚えて〜 の 2 番めは 憶えて〜(おぼえておきなさい の 2 番めが 覚えて起きなさい で 憶えて が出なかった。3819、ユーザ指定)
        ("おぼえて", "覚えて", "憶えて"),
        // 〜に晴れる の 2 番めは 〜に貼れる(貼る の可能 貼れる が辞書に無く、Facebookにはれる に 貼れる が無かった。腫れる より前に。
        // 先頭は きれいに晴れる/見事に晴れた があるので 晴れる のまま。登録すると はれる/はれた の先頭まで 貼れ〜 になった。3908、ユーザ指定)
        ("にはれ", "に晴れ", "に貼れ"),
        // 目を醒まして の 2 番めは 目を覚まして(3840、ユーザ指定)
        ("めをさま", "を醒ま", "を覚ま"),
        // 明後日〜 の 2 番めは あさって〜(かな。3863、ユーザ指定)
        ("あさって", "明後日", "あさって"),
        // 明日から〜 の 2 番めは あしたから〜(かな。3867)
        ("あしたから", "明日から", "あしたから"),
        // 放水 の 2 番めは 豊水(3870)
        ("ほうすい", "放水", "豊水"),
        // 振袖/留袖 の 2 番めは送り仮名つき(3879)
        ("ふりそで", "振袖", "振り袖"), ("とめそで", "留袖", "留め袖"),
        // 入れ替え〜 の 2 番めは 入れ換え〜(いれかえた だけなら 入れ替えた、入れ換えた の順なのに、ずいぶんいれかえた は
        // 入れ換えた が出なかった。文の途中の活用形は辞書の順に 3 つだけ取る。ユーザ指摘 3901)
        ("いれかえ", "入れ替え", "入れ換え"),
        // 厄祓い の 2 番めは 厄払い(3896)
        ("やくばらい", "厄祓い", "厄払い"),
        // 行きたくなる の 2 番めは 生きたくなる(3881)
        ("いきたくな", "行きたくな", "生きたくな"),
        // 読んだり の 2 番めは 呼んだり、切るハサミ の 2 番めは 切る鋏(3883)
        ("よんだり", "読んだり", "呼んだり"), ("きるはさみ", "切るハサミ", "切る鋏"),
        // 3人いた の次に 3人居た(3885)
        ("にんいた", "人いた", "人居た"),
    ]

    // サ変名詞+の+たびに(3710): 先頭が 〜のたびに/〜の度に で 〜の旅に の変種も並ぶとき(DP がサ変名詞の後ろの たび と判断した。
    // multiClauseSuruNounNoTabiTravelPenalty)、〜のたびに・〜の度に を 1・2 番めに置き、旅 はその後ろへ(ユーザ指定)。
    // 変種の評価は DP の辺の規則を見ないので LM の の→旅 の強さで 旅 が前に来て、変種の枠(3 件、1 巡めは文節の位置ごとに 1 件)の
    // たびの位置を 旅 が取り、変換のたびに が枠から落ちていた
    static func suruNounTabiOrdered(_ candidates: [String]) -> [String] {
        // のたびに と の度に が両方ある先頭(〜のたびに…の度に)は、どちらに揃えても先頭と一致せず先頭が消えるので触らない
        guard let top = candidates.first, !top.contains("の旅に"),
            top.contains("のたびに") != top.contains("の度に"),
            candidates.contains(where: { $0.contains("の旅に") }) else {
            return candidates
        }
        let kana = top.replacingOccurrences(of: "の度に", with: "のたびに")
        let kanji = top.replacingOccurrences(of: "のたびに", with: "の度に")
        var rest = candidates.filter { $0 != kana && $0 != kanji }
        let travel = rest.filter { $0.contains("の旅に") }
        rest.removeAll { $0.contains("の旅に") }
        let lastTabi = rest.lastIndex(where: { $0.contains("のたびに") || $0.contains("の度に") }).map { $0 + 1 } ?? 0
        rest.insert(contentsOf: travel, at: lastTabi)
        return [kana, kanji] + rest
    }

    // 調味料の たれ(3710): 先頭に 名詞+の+たれ(助詞か文末が続く)があれば、タレ の形を 2 番めに置く(ユーザ指定: 焼鳥のたれがない・
    // 焼鳥のタレがない の順。変種は 焼き鳥 の形と同点で並びが定まらない)。動詞 垂れる の活用(水のたれる音/目のたれた犬)は
    // たれ の直後が助詞でないので触らない
    static let tareSauceFollowers: Set<Character> = ["が", "を", "は", "も", "に", "で", "と", "の", "や", "、", "。"]
    static func tareSauceSecondOrdered(_ candidates: [String]) -> [String] {
        guard let top = candidates.first, let range = top.range(of: "のたれ") else {
            return candidates
        }
        let after = top[range.upperBound...].first
        guard after == nil || tareSauceFollowers.contains(after!) else {
            return candidates
        }
        let sauce = top.replacingCharacters(in: range, with: "のタレ")
        var result = candidates.filter { $0 != sauce }
        result.insert(sauce, at: min(1, result.count))
        return result
    }

    // なんか と読んだ 何か(3710): 先頭が 何か なら、なんか の形を 2 番めに置く(ユーザ指定: なんかいってや は 何か言ってや・なんか言ってや)。
    // 変種は seed {なんか, 何か, 南下, 軟化} の順(差 100 刻み)で 南下言ってや が先に並び、かなの なんか は seed 順の対象外で後ろだった。
    // 読みに なにか があるときは 何か がどちらの読みか分からないので触らない
    static func nankaKanaSecondOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.contains("なんか"), !reading.contains("なにか"), let top = candidates.first,
            top.components(separatedBy: "何か").count == 2 else {
            return candidates
        }
        let kana = top.replacingOccurrences(of: "何か", with: "なんか")
        var result = candidates.filter { $0 != kana }
        result.insert(kana, at: min(1, result.count))
        return result
    }

    // 良く/よく(ユーザ指定 3670): 「悪く」に置き換えられる所は 良く、それ以外(よく知られている/よく見る)は よく。
    // 置き換えられるかは前後の字で近似する: 直後が する/なる/ない の類(良くする/良くなる/良くない)、
    // または直前が が/は/も で直後が文の終わりか て/、(日当たりが良く/相性が良く、)。
    // 直前が助詞(が/は/も/を)か文頭のときだけ見る(程よく/仲良く/心地よく/バランスよく は触らない)
    static let yokuGoodFollowers: [String] = [
        "する", "して", "した", "しま", "しな", "しよ", "すれ", "させ", "され", "さな",
        "なる", "なり", "なっ", "なれ", "なろ", "ない", "なかっ", "なく", "なけ"
    ]
    static func yokuOrthographyOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.contains("よく"), let top = candidates.first, top.contains("よく") || top.contains("良く") else {
            return candidates
        }
        var characters = Array(top)
        var index = 0
        var changed = false
        while index + 1 < characters.count {
            let isKana = characters[index] == "よ" && characters[index + 1] == "く"
            let isKanji = characters[index] == "良" && characters[index + 1] == "く"
            guard isKana || isKanji else { index += 1; continue }
            let previous: Character? = index > 0 ? characters[index - 1] : nil
            let after = String(characters[(index + 2)...])
            guard previous == nil || "がはもを".contains(previous!), !after.hasPrefix("よく"),
                !(index >= 2 && characters[index - 2] == "よ" && characters[index - 1] == "く") else {
                index += 2
                continue
            }
            let good = yokuGoodFollowers.contains(where: { after.hasPrefix($0) })
                || (previous.map { "がはも".contains($0) } ?? false
                    && (after.isEmpty || after.hasPrefix("て") || after.hasPrefix("、") || after.hasPrefix("。")))
            if good != isKanji {
                characters[index] = good ? "良" : "よ"
                changed = true
            }
            index += 2
        }
        guard changed else { return candidates }
        let rewritten = String(characters)
        return [rewritten] + candidates.filter { $0 != rewritten }
    }

    // 甘味/甘み(ユーザ指定 3670): テイスティング用語やスイーツの話では 甘味、それ以外は 甘み。
    // 読みに味わい・ワイン・菓子の語があれば先頭の候補の 甘み/奄美 を 甘味 に、無ければ 甘味 を 甘み に替える。
    // 甘味料/甘味処(かんみ)は触らない
    static let sweetnessTastingContextReadings: [String] = [
        "さんみ", "にがみ", "しぶみ", "うまみ", "えぐみ", "わいん", "てーすてぃんぐ", "あじわい", "ざんとう", "かじつみ",
        "ぼでぃ", "すいーつ", "わがし", "ようがし", "でざーと", "けーき", "あつみ"
    ]
    static func sweetnessOrthographyOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.contains("あまみ"), let top = candidates.first else { return candidates }
        let tasting = sweetnessTastingContextReadings.contains(where: { reading.contains($0) })
        var rewritten = top
        if tasting {
            rewritten = rewritten.replacingOccurrences(of: "甘み", with: "甘味")
            // 地名の 奄美(奄美大島/奄美群島/奄美市)は残す
            if !["奄美大島", "奄美群島", "奄美諸島", "奄美市"].contains(where: { rewritten.contains($0) }) {
                rewritten = rewritten.replacingOccurrences(of: "奄美", with: "甘味")
            }
        } else {
            var result = ""
            var rest = Substring(rewritten)
            while let range = rest.range(of: "甘味") {
                result += rest[..<range.lowerBound]
                let tail = rest[range.upperBound...]
                result += (tail.hasPrefix("料") || tail.hasPrefix("処")) ? "甘味" : "甘み"
                rest = tail
            }
            rewritten = result + rest
        }
        guard rewritten != top else { return candidates }
        return [rewritten] + candidates.filter { $0 != rewritten }
    }

    // ひとこと は ひと言、一言 の順(ユーザ指定 4221)。言葉の統計は 一言 が大きく安く(で/も/を などの後続の組も 一言 だけ)、
    // 文の中では重みの調整で ひと言 を先頭にできないため、先頭の候補を書き換える。語だけの並びは seed。
    // 一言葉(ひとことば)と神名の 一言主(ひとことぬし)は触らない
    static func hitokotoOrthographyOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.contains("ひとこと"), !reading.contains("ひとことぬし"),
            !reading.contains("いちげん"), !reading.contains("いちごん"),
            let top = candidates.first, !top.contains("一言葉"), !top.contains("ひと言葉"),
top.contains("一言") || top.contains("ひとこと") || top.contains("ひと言") else {
            return candidates
        }
        func form(_ one: String, _ two: String) -> String {
            var result = top
            for surface in ["一言", "ひとこと"] {
                result = result.replacingOccurrences(of: surface, with: "ひと言")
            }
            // ひとことふたこと は 2 つの表記をそろえる(一言ふたこと だった)
            if reading.contains("ひとことふたこと") {
                for surface in ["ふたこと", "二言", "ふた言"] {
                    result = result.replacingOccurrences(of: "ひと言" + surface, with: "ひと言" + two)
                }
            }
            return result.replacingOccurrences(of: "ひと言", with: one)
        }
        let leading = [form("ひと言", "ふた言"), form("一言", "二言")]
        return leading + candidates.filter { !leading.contains($0) }
    }

    // ワインや酒の話では つくる を 造る に(ユーザ指定 3675)。目的語の名詞が無い文(ブランから作るアイス/から作られます)は
    // 連語表(酒の目的語+造る)が効かないので、読みに酒の語があれば先頭の候補の 作+活用語尾 を 造 に替える。
    // 作品/作業/作家 のように 作 の後ろが漢字の語は触らない
    static let brewingContextReadings: [String] = [
        "わいん", "さけ", "にほんしゅ", "せいしゅ", "しゅぞう", "じょうぞう", "びーる", "しょうちゅう", "ういすきー",
        "ぶらんでー", "りきゅーる", "すぴりっつ", "しぇりー", "しゃんぱーにゅ", "ぶどう", "もろみ", "しゅぼ"
    ]
    static func brewingMakeOrthographyOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.contains("つく"), !reading.contains(brewingCocktailReading), let top = candidates.first, top.contains("作"),
            brewingContextReadings.contains(where: { reading.contains($0) }) else {
            return candidates
        }
        var characters = Array(top)
        var changed = false
        for index in characters.indices where characters[index] == "作" && index + 1 < characters.count
            && "らりるれろっ".contains(characters[index + 1]) {
            characters[index] = "造"
            changed = true
        }
        guard changed else { return candidates }
        let rewritten = String(characters)
        return [rewritten] + candidates.filter { $0 != rewritten }
    }

    // カクテルの話の つくる は 作る(ユーザ指定 3716)。ワイン+で+造る の連語表が連文節の中で 造る を選ぶので(ワインで造るカクテル)、
    // 読みに かくてる があれば先頭の候補の 造+活用語尾 を 作 に戻す
    static func cocktailMakeOrthographyOrdered(reading: String, candidates: [String]) -> [String] {
        guard reading.contains("つく"), reading.contains(brewingCocktailReading), let top = candidates.first, top.contains("造") else {
            return candidates
        }
        var characters = Array(top)
        var changed = false
        for index in characters.indices where characters[index] == "造" && index + 1 < characters.count
            && "らりるれろっ".contains(characters[index + 1]) {
            characters[index] = "作"
            changed = true
        }
        guard changed else { return candidates }
        let rewritten = String(characters)
        return [rewritten] + candidates.filter { $0 != rewritten }
    }

    // 先頭の候補の語をかなに替えた形を 2 番目に置く語(先ほどの設定が → さきほどの設定が を 2 番目、先程 は 3 番目。
    // ユーザ指定 3672)。変種の並びは LM 順(先程 7649 < さきほど 7792)で、seed の順の表は漢字先頭の seed に効かない
    // 薦め→勧め: 人+に+すすめる は 薦める→勧める→進める の順(ユーザ指定 3679)。連語表は同じ読みの動詞を 1 つしか上げられず、
    // 勧める は対抗として 進める と一緒に下がるので、先頭に 薦め があれば 勧め に替えた形を 2 番目に置く
    static let kanaSecondVariantSurfaces: [String: String] = ["先ほど": "さきほど", "薦め": "勧め"]
    // 連文節のラティスで使う seed。単文節の並びだけを決める短い読み(い の 胃/意/威…。ユーザ指定 3686)は除く:
    // 連文節で seed を使うと 居た/いた のような動詞の い の並びまで変わる(そこにいたね が そこに居たね になった)
    // こう も(4030): seed の 高 を連文節に使うと しょくぶつがこうごうせいをし が 植物が高剛性をし になった
    // いくし/なるし/なるか(4244): 語だけの並びを決める seed。連文節の節点にすると いくしかない/なるかもしれない を割りかねない
    // ふえ(4245): 語だけの並びに フエ を足すための seed
    // おとし(4246): 語だけの並びのための seed
    static let singleClauseOnlySeedReadings: Set<String> = ["い", "こう", "いくし", "なるし", "なるか", "ふえ", "おとし", "よねん"]
    static func multiClauseSeed(_ reading: String) -> [String]? {
        singleClauseOnlySeedReadings.contains(reading) ? nil : KanaKanjiSeedDictionary.seed[reading]
    }

    // サ変名詞+する の活用形の読み(ちょうこう+できます)なら、語幹の読みの長さと語幹の seed を返す(4126)。
    // 語幹の読みにサ変の語が辞書にあるときだけ。長い語幹を先に試す
    static let suruInflectionTailHeads: [String] = ["でき", "し", "さ", "す", "せ"]
    func suruBaseSeed(of reading: String) -> (Int, [String])? {
        guard reading.count >= 4 else { return nil }
        for baseLength in stride(from: reading.count - 1, through: 2, by: -1) {
            let base = String(reading.prefix(baseLength))
            let tail = reading.dropFirst(baseLength)
            guard Self.suruInflectionTailHeads.contains(where: { tail.hasPrefix($0) }),
                let seed = Self.multiClauseSeed(base),
                inflectionMetadata(for: base).classMap.values.contains(InflectionClass.suru) else { continue }
            return (baseLength, seed)
        }
        return nil
    }

    // 先頭と表記だけが違う候補(ひらがな↔カタカナ。正解はまるき葡萄酒です/正解はマルキ葡萄酒です)を 2 番目に上げる。
    // 別の語に替えた候補(政界は…/静海は…)より、同じ語の別の書き方の方が欲しいはず(ユーザ指定 3716)。
    // 違う所が先頭ではひらがな、候補では 3 字以上のカタカナのときだけ。2 番目がすでに表記違いや固定の組なら触らない
    // seed でカタカナを 3 番め以降に決めてある読み(うなぎ: うなぎ、鰻、ウナギ。まぐろ: まぐろ、鮪、マグロ)では上げない(4268、ユーザ指定:
    // うなぎていしょく は うなぎ定食、鰻定食 が ウナギ定食 より先)
    static func kanaScriptVariantSecond(_ candidates: [String]) -> [String] {
        guard candidates.count >= 3, let top = candidates.first,
            !keepsSecondAgainstSingleBest(top, candidates[1]),
            let index = candidates.indices.dropFirst(2).prefix(8).first(where: { isKanaScriptVariantPair(top, candidates[$0]) }),
            !seedPlacesKatakanaThirdOrLater(top: top, katakanaVariant: candidates[index])
        else { return candidates }
        var result = candidates
        let variant = result.remove(at: index)
        result.insert(variant, at: 1)
        return result
    }

    // 字種が違う所(うなぎ/ウナギ)の読みに seed があり、そのカタカナが seed の 3 番め以降か
    static func seedPlacesKatakanaThirdOrLater(top: String, katakanaVariant: String) -> Bool {
        let topCharacters = Array(top)
        let characters = Array(katakanaVariant)
        guard characters.count == topCharacters.count,
            let first = characters.indices.first(where: { characters[$0] != topCharacters[$0] }),
            let last = characters.indices.last(where: { characters[$0] != topCharacters[$0] }),
            let seed = multiClauseSeed(String(topCharacters[first...last])),
            let position = seed.firstIndex(of: String(characters[first...last])) else { return false }
        return position >= 2
    }

    // top のひらがなの所を 3 字以上カタカナにしただけの候補か(まるき葡萄酒/マルキ葡萄酒)。2 字(柚花さん/柚花サン)は
    // 敬称や助詞のカタカナ化を拾うので除く(ゆずかさん の 2 番めが 柚花サン になった)
    static func isKanaScriptVariantPair(_ top: String, _ candidate: String) -> Bool {
        let topCharacters = Array(top)
        let characters = Array(candidate)
        guard characters.count == topCharacters.count, candidate != top else { return false }
        var differing = 0
        for index in characters.indices where characters[index] != topCharacters[index] {
            guard ("ァ"..."ヶ").contains(characters[index]), ("ぁ"..."ゖ").contains(topCharacters[index]),
                characters[index].unicodeScalars.first!.value - 0x60 == topCharacters[index].unicodeScalars.first!.value else {
                return false
            }
            differing += 1
        }
        return differing >= 3
    }

    static func kanaSecondVariantOrdered(_ candidates: [String]) -> [String] {
        guard candidates.count >= 2, let top = candidates.first else { return candidates }
        for (kanji, kana) in kanaSecondVariantSurfaces where top.contains(kanji) {
            let variant = top.replacingOccurrences(of: kanji, with: kana)
            guard variant != top else { continue }
            var result = candidates.filter { $0 != variant }
            result.insert(variant, at: 1)
            return result
        }
        return candidates
    }

    // 地名の読み+さん の連文節の並び(単文節の applyPlaceNameSanPreference と同じ方針。3661、ユーザ指定)。
    // おかやまさん が 丘やまさん、おおさかさん に 大坂サン が出て、地名+産 は単文節の後ろにしか無かった
    func placeNameSanOrdered(reading: String, candidates: [String], systemCandidateMode: KanaKanjiCandidateSourceMode) -> [String] {
        let normalized = KanaTextNormalizer.normalizedReading(reading)
        // seed で並びを決めた読み(いしきさん: 人名を先に、地名でもある 一色 は後ろ。3853)は、その並びのまま
        guard candidates.count >= 2, normalized.count >= 4, normalized.hasSuffix("さん"),
            Self.multiClauseSeed(normalized) == nil else {
            return candidates
        }
        // 補った地名(区分 登録。琉球の地名など)は名字と同じ表記が多いので、地名+さん の並べ替えには使わない
        // (はなしろさん が 玻名城さん になり 花城さん が後ろへ回った。3789)
        let places = Set(store.placeNameKinds(for: String(normalized.dropLast(2)))
            .filter { $0.value != Self.registeredPlaceNameKind }.keys
            .filter { containsKanji($0) || Self.isKatakanaString($0) })
        guard places.contains(where: { containsKanji($0) }),
            // 読み全体が辞書の一語(たくさん=沢山/けいさん=計算)なら触らない
            !store.wordCosts(for: normalized).keys.contains(where: { !$0.hasSuffix("さん") && !$0.hasSuffix("産") && !$0.hasSuffix("サン") }) else {
            return candidates
        }
        let learned = Set(store.learnedDictionary()[normalized] ?? [])
        func stem(of candidate: String) -> String? {
            if candidate.hasSuffix("さん") { return String(candidate.dropLast(2)) }
            if candidate.hasSuffix("産") { return String(candidate.dropLast()) }
            return nil
        }
        func isRemoved(_ candidate: String) -> Bool {
            guard !learned.contains(candidate) else { return false }
            if candidate.hasSuffix("サン"), containsKanji(String(candidate.dropLast(2))) { return true }
            return candidate.hasSuffix("産") && Self.isKatakanaString(String(candidate.dropLast()))
                && !places.contains(String(candidate.dropLast()))
        }
        func isJunk(_ candidate: String) -> Bool {
            guard !learned.contains(candidate), let stem = stem(of: candidate) else { return false }
            return !places.contains(stem) && containsKanji(stem) && stem.contains(where: { ("ぁ"..."ゖ").contains($0) })
        }
        let kept = candidates.filter { !isRemoved($0) }
        var result = kept.filter { !isJunk($0) } + kept.filter(isJunk)
        var singleCache: [String]?
        func single() -> [String] {
            if let singleCache { return singleCache }
            let list = self.candidates(for: reading, limit: 10, systemCandidateMode: systemCandidateMode)
            singleCache = list
            return list
        }
        // 先頭の語幹が地名でなく(丘山さん)、地名+さん(岡山さん)が後ろか単文節にあれば先頭へ
        let isPlaceSan: (String) -> Bool = { $0.hasSuffix("さん") && places.contains(String($0.dropLast(2))) && self.containsKanji($0) }
        if let top = result.first, !learned.contains(top), let topStem = stem(of: top), containsKanji(topStem), !places.contains(topStem),
            let placeSan = result.first(where: isPlaceSan) ?? single().first(where: isPlaceSan) {
            result.removeAll { $0 == placeSan }
            result.insert(placeSan, at: 0)
        }
        guard let top = result.first, !top.hasSuffix("産") else {
            return result
        }
        let isPlaceProduce: (String) -> Bool = { $0.hasSuffix("産") && places.contains(String($0.dropLast())) }
        let produce = result.first(where: isPlaceProduce) ?? single().first(where: isPlaceProduce)
        guard let produce else {
            return result
        }
        // 姓として さん が続く実績のある語幹(田中)は 4 番目、それ以外は 2 番目(単文節と同じ)
        let rank = store.wordLMBigramCost(prev: String(produce.dropLast()), cur: "さん") == nil ? 1 : 3
        if let current = result.firstIndex(of: produce), current <= rank {
            return result
        }
        result.removeAll { $0 == produce }
        result.insert(produce, at: min(rank, result.count))
        return result
    }

    // 外来の固有名の表層か: カタカナ(中黒・長音を含む)だけ、またはラテン文字(語の中の空白・ハイフン・アポストロフィ・ピリオド
    // を含む)だけ(問題文の型の加点の対象。3738)
    static func isLoanwordProperNounSurface(_ surface: String) -> Bool {
        guard let first = surface.unicodeScalars.first else {
            return false
        }
        if (0x30A1...0x30FA).contains(first.value) {
            return surface.unicodeScalars.allSatisfy { (0x30A1...0x30FC).contains($0.value) }
        }
        return isLatinLetterScalar(first)
            && surface.unicodeScalars.allSatisfy { isLatinLetterScalar($0) || " -'.’".unicodeScalars.contains($0) }
    }

    static func isLatinLetterScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F:
            return scalar.value != 0xD7 && scalar.value != 0xF7
        default:
            return false
        }
    }

    // X.13 のサブ項目 形式名詞化(3790、ユーザ指定)。経験や境遇を表す形式名詞の 目(ひどい目に遭う/痛い目を見る/憂き目)。
    // オン: 目 の形の直後に、目 を め にした形(ひどいめに遭う)を足す(目 が先。上位 2 つの 目 の形まで)。
    // オフ: 目 の形と対になっている め の形を出さない(読みそのままの全部かなは残す)。
    // 体の 目(そんな目で見る/悲しい目をして)と 語が続く 目(目つき)、めでたい の め を巻き込まないよう、
    // 前は下の表の言い回し、後ろは に遭う/を見る の形か候補の末尾だけ。読みに 言い回しの読み+め が無ければ何もしない
    static let formalNounMeHeads: [(surface: String, reading: String)] = [
        ("ひどい", "ひどい"), ("酷い", "ひどい"), ("痛い", "いたい"), ("いたい", "いたい"), ("つらい", "つらい"), ("辛い", "つらい"),
        ("怖い", "こわい"), ("こわい", "こわい"), ("恐ろしい", "おそろしい"), ("危ない", "あぶない"), ("えらい", "えらい"),
        ("苦しい", "くるしい"), ("悲しい", "かなしい"), ("恥ずかしい", "はずかしい"), ("嫌な", "いやな"), ("いやな", "いやな"),
        ("散々な", "さんざんな"), ("さんざんな", "さんざんな"), ("大変な", "たいへんな"), ("惨めな", "みじめな"), ("みじめな", "みじめな"),
        ("こんな", "こんな"), ("そんな", "そんな"), ("あんな", "あんな"), ("どんな", "どんな"), ("同じ", "おなじ"), ("憂き", "うき"),
        ("いい", "いい"), ("良い", "いい"), ("良い", "よい"), ("おいしい", "おいしい"), ("美味しい", "おいしい"),
    ]
    // 読みの門(言い回しの読み+め)。変換のたびに通るので、候補を見る前にここで落とす(変換速度の予算)
    static let formalNounMeGateReadings: [String] = Array(Set(formalNounMeHeads.map { $0.reading + "め" })).sorted()
    // 目/め の後ろに続いてよい形(に遭う/に会う/に合う/を見る と、その かな)。これ以外は体の 目 や別の語
    static let formalNounMeTails: [String] = ["に遭", "に会", "に合", "に逢", "にあ", "にも遭", "にも会", "にもあ", "を見", "をみ"]
    // 語の途中にも現れる かなの言い回し(かわいい の いい、いたい)は、候補の先頭か、直前がひらがなでないときだけ
    static let formalNounMeBoundaryHeads: Set<String> = ["いい", "いたい", "えらい", "こわい", "つらい"]

    // 候補の中の 形式名詞の 目/め の位置を探す。見つからなければ nil
    static func formalNounMeRange(in text: String, me: Character) -> Range<String.Index>? {
        guard text.contains(me) else { return nil }
        for (head, _) in formalNounMeHeads {
            var searchStart = text.startIndex
            while let headRange = text.range(of: head, range: searchStart..<text.endIndex) {
                searchStart = text.index(after: headRange.lowerBound)
                let meIndex = headRange.upperBound
                guard meIndex < text.endIndex, text[meIndex] == me else { continue }
                if formalNounMeBoundaryHeads.contains(head), headRange.lowerBound > text.startIndex {
                    let before = text[text.index(before: headRange.lowerBound)]
                    if ("ぁ"..."ゖ").contains(before) { continue }
                }
                let after = text.index(after: meIndex)
                if after == text.endIndex || formalNounMeTails.contains(where: { text[after...].hasPrefix($0) }) {
                    return meIndex..<after
                }
            }
        }
        return nil
    }

    static func applyFormalNounMeKana(to candidates: [String], reading: String, enabled: Bool) -> [String] {
        guard reading.contains("め"), formalNounMeGateReadings.contains(where: { reading.contains($0) }) else {
            return candidates
        }
        // 目 の形と、その 目 を め にした形の対(上位 2 つまで)
        var kanaFormByKanjiForm: [String: String] = [:]
        var kanaForms = Set<String>()
        for candidate in candidates {
            guard kanaFormByKanjiForm.count < 2, let range = formalNounMeRange(in: candidate, me: "目") else { continue }
            let kanaForm = candidate.replacingCharacters(in: range, with: "め")
            kanaFormByKanjiForm[candidate] = kanaForm
            kanaForms.insert(kanaForm)
        }
        guard !kanaForms.isEmpty else { return candidates }
        var output: [String] = []
        for candidate in candidates {
            // 対になっている め の形は、オンなら 目 の形の直後に置き直し、オフなら出さない。読みそのままは触らない
            if kanaForms.contains(candidate), candidate != reading {
                continue
            }
            output.append(candidate)
            if enabled, let kanaForm = kanaFormByKanjiForm[candidate], kanaForm != reading {
                output.append(kanaForm)
            }
        }
        return output
    }

    // X.13(序数の め)が『ひらがなが先』のとき、連文節の 助数詞+目(10日目の)を 日め に差し替え、目 の形をその後ろに並べる(3750)。
    // 単文節は applyMeSuffixPreferences が並べるが、連文節の結果には効いておらず 10+にちめのきょう が 日目の… だった(ユーザ報告)。
    // 人目/役目 のような語を巻き込まないよう、数字の直後(文頭)か、候補の中で数字の後ろにある 助数詞+目 だけ。
    // 序数として定着した語(番目/代目/丁目 等。ordinalMeEstablishedStemTailCharacters)は触らない
    static let ordinalMeCounterSurfaces: Set<String> = Set(numericCounterSuffixCandidatesByReading.values.joined())
        .filter { surface in surface.last.map { !ordinalMeEstablishedStemTailCharacters.contains($0) } ?? false }
        // つ(4つ目)は助数詞の表に無いので足す(連文節の結果に つ目 が出たときのため。3789)
        .union(["つ"])
    static func applyOrdinalMeKanaFirst(to candidates: [String], digitPrefixed: Bool) -> [String] {
        func rewritten(_ text: String) -> String {
            let chars = Array(text)
            var result = ""
            var index = 0
            while index < chars.count {
                if chars[index] == "目", index > 0 {
                    // 目 の直前の助数詞(1〜3 字)と、その手前が数字か文頭(数字の直後の入力)か
                    var matched = false
                    for length in 1...min(3, index) {
                        let counter = String(chars[(index - length)..<index])
                        // 番(2番目)も含める。定着語として表から外していたが、X.13 が『め が先』なのに 2+ばんめに が 番目に、番めに の順で、
                        // ばんめ 単独(番め が先)と食い違っていた(4017、ユーザ報告)
                        guard ordinalMeCounterSurfaces.contains(counter) || counter == "番" else { continue }
                        let before = index - length
                        // 一番目立つ/一番目につく/一番目が大きい は 一番+目(一番め立つ だった。4252)。一番目の人/一番目に(文の終わり)は序数
                        if counter == "番", before > 0, "一1".contains(chars[before - 1]), before == 1 || !chars[before - 2].isNumber, index + 1 < chars.count {
                            let rest = String(chars[(index + 1)...])
                            guard rest.hasPrefix("の") || ["に", "は", "で", "も", "だ"].contains(rest) else { continue }
                        }
                        let afterNumber = before == 0 ? digitPrefixed
                            : (chars[before - 1].isNumber || "一二三四五六七八九十百千何".contains(chars[before - 1]))
                        if afterNumber { matched = true; break }
                    }
                    result.append(matched ? "め" : "目")
                } else {
                    result.append(chars[index])
                }
                index += 1
            }
            return result
        }
        var output: [String] = []
        var seen = Set<String>()
        for candidate in candidates {
            for text in [rewritten(candidate), candidate] where seen.insert(text).inserted {
                output.append(text)
            }
        }
        return output
    }

    // 述語の辞書形+終助詞・接続助詞(いたいよ/まつけど/ひろうね/やとうね)の先頭を、述語だけ(いたい/まつ)の単文節の先頭にそろえる(4025、
    // 動詞・形容詞 2500 語の洗い出し)。単文節は 痛い/待つ/拾う/雇う が先頭なのに、連文節は LM の 名詞→よ/けど/ね(遺体よ/松けど/披露ね/野党ね)が
    // 勝っていた。単文節の先頭が辞書の動詞・形容詞(活用の種類を持つ語)で、その形+続き が連文節の候補にあるときだけ先頭へ。
    // 単文節の先頭が名詞(すすむ=晋、おく=奥、おもい=思い)の読みは触らない。同音の述語どうし(帰る/変える、会う/合う)は単文節の先頭にそろう
    static let finalParticleTailsForPredicateLead: [String] = ["けど", "ね", "よ", "か", "し", "な", "わ"]
    func singlePredicateLeadBeforeFinalParticle(reading: String, candidates: [String], systemCandidateMode: KanaKanjiCandidateSourceMode) -> [String] {
        guard let top = candidates.first,
            let tail = Self.finalParticleTailsForPredicateLead.first(where: { reading.hasSuffix($0) }) else {
            return candidates
        }
        let base = String(reading.dropLast(tail.count))
        // 単文節の先頭は limit を表示と同じ幅で引く(1 件だけ引くと並べ替えの前で切れ、かしこい が 賢こい になった)。
        // サ変名詞(使用=しよう)は述語でないので対象外(しようか/しようね は かな のまま。3805)
        guard base.count >= 2,
            let singleTop = self.candidates(for: base, limit: 12, systemCandidateMode: systemCandidateMode).first,
            singleTop != base,
            let inflectionClass = inflectionMetadata(for: base).classMap[singleTop],
            inflectionClass != InflectionClass.suru else {
            return candidates
        }
        let lead = singleTop + tail
        guard lead != top else {
            return candidates
        }
        if candidates.contains(lead) {
            return [lead] + candidates.filter { $0 != lead }
        }
        // 候補に無いのは、続きの頭を語に吸って区切り直したとき(にくむね=肉+棟、きよいね=寄与+イネ、かしこいか=菓子+コイ科)。
        // 先頭が 述語の読みのどの候補でも始まらないときだけ足す(あけるね の 開けるね のような同音の別の述語は残す)
        let baseCandidates = self.candidates(for: base, limit: 20, systemCandidateMode: systemCandidateMode)
        guard !baseCandidates.contains(where: { top.hasPrefix($0) }) else {
            return candidates
        }
        return [lead] + candidates
    }

    // 語+助詞 1 字(しゅうまつが)の先頭を、語だけ(しゅうまつ)の単文節の先頭にそろえる(3726、ユーザ報告)。
    // 単文節=辞書順+補正、連文節=LM で並べるため、週末(BOS 7108)/終末(5419)のように 1 字足しただけで先頭が入れ替わっていた
    // (調査で 2993 読み中 1087 読み)。加点(2720、700)は 語→助詞 の bigram が観測済みのときだけで、週末→が は未観測。
    // 連文節の先頭が「語の読みの別表記+助詞」のときだけ差し替える(区切りが違う 秋葉/青砥 は触らない)。
    // ひらがなを含む表記(青い/会う=述語、彼ら)と、時相名詞(昨日/最近。助詞ごとに手調整済み)は対象外
    func singleTopLeadBeforeParticle(reading: String, candidates: [String], systemCandidateMode: KanaKanjiCandidateSourceMode) -> [String] {
        let normalized = KanaTextNormalizer.normalizedReading(reading)
        // 複合助詞 2 字(とは/には/でも 等)も同じ(いぜんとは→以前とは。3734)
        let tail: String
        // 決まった組(下の multiClauseSingleTopLeadKeptTails)を引く助詞。述語が続く形では頭の格助詞 1 字
        let particle: String
        if normalized.count >= 4, Self.multiClauseCompoundParticles.contains(String(normalized.suffix(2))) {
            tail = String(normalized.suffix(2))
            particle = tail
        } else if let last = normalized.last, Self.multiClauseSingleTopLeadParticleTails.contains(last) {
            tail = String(last)
            particle = tail
        } else if let predicateTail = Self.caseParticlePredicateTail(of: candidates.first, reading: normalized) {
            // 語+が/は/も+ない(ようじがない)も同じ(4030、ユーザ報告)。ようじが は 用事が が先頭なのに、ない が付くと
            // LM の 幼児→が が勝って 幼児がない になっていた
            tail = predicateTail
            particle = String(predicateTail.prefix(1))
        } else {
            return candidates
        }
        guard normalized.count >= tail.count + 2,
            let first = candidates.first, first.hasSuffix(tail) else {
            return candidates
        }
        let lead = String(normalized.dropLast(tail.count))
        let firstLead = String(first.dropLast(tail.count))
        // 決まった 語+助詞 では連文節の先頭を残す(とうき+には は 冬季には。単文節の seed 2963 は 陶器 先頭。ユーザ指定 3696)
        if Self.multiClauseSingleTopLeadKeptTails[lead]?.contains(particle) ?? false {
            return candidates
        }
        // 語の読みに seed(人手で決めた並び)があり、連文節の先頭がその seed の表記+助詞なら、ひらがなを含んでも seed の順に
        // 語+助詞 を並べる(よもぎを が 蓬生を 先頭だった。3753、ユーザ指定)。区切りが違う候補はその後ろに残す
        if Self.multiClauseSeedOrderParticleLeadReadings.contains(lead), let seedList = KanaKanjiSeedDictionary.seed[lead], seedList.contains(firstLead) {
            let ordered = seedList.map { $0 + tail }
            return ordered + candidates.filter { !ordered.contains($0) }
        }
        // 助詞越しの表で減点した組(外相+ない。4066、ユーザ指定)の語は、そろえる先にしない
        let predicate = String(tail.dropFirst(particle.count))
        let singles = self.candidates(for: lead, limit: 12, systemCandidateMode: systemCandidateMode)
            .filter { predicate.isEmpty || (Self.acrossParticleCollocationBonus(prevPrev: $0, surface: predicate) ?? 0) >= 0 }
        guard let singleTop = singles.first, singleTop != firstLead, singleTop != lead,
            singles.contains(firstLead),
            // 両方ともひらがなを含まない 1 語に限る。かなを含むと 聞くか+も(きく+かも の区切り)を キク科も に、
            // 彼ら(連文節が正しい)を単文節の カレラ に、いいの+に を 飯野に に差し替えてしまう
            !singleTop.unicodeScalars.contains(where: { (0x3041...0x3096).contains($0.value) }),
            !firstLead.unicodeScalars.contains(where: { (0x3041...0x3096).contains($0.value) }),
            Self.multiClauseConversationalTemporalNounUnigramCaps[singleTop] == nil
                || Self.multiClauseCappedNounsKeepingSingleTopLead.contains(singleTop),
            Self.multiClauseConversationalTemporalNounUnigramCaps[firstLead] == nil else {
            return candidates
        }
        let promoted = singleTop + tail
        return [promoted] + candidates.filter { $0 != promoted }
    }

    // 先頭の候補の末尾のひらがなの続きが が/は/も+ない(がない/はなかった)なら、その続きを返す(4030、ユーザ報告)。
    // 読みの末尾と一致するときだけ(語の側はひらがなで終わらない)。無いことは語の意味を選ばないので語だけの先頭にそろえる。
    // ある/いる/いい 等は述語が語を選ぶので対象外(幼児がいる/用事がある、仲がいい、何台もある、機会があれば はどれも指定の先頭)
    // な/なか/なく は打っている途中の形(ようじがな が 幼児がな で、前後の ようじが/ようじがない の 用事 と振動した。4038、ユーザ指定)
    static let caseParticleNegativeExistenceTails: Set<String> = ["ない", "なかった", "なくて", "な", "なか", "なく"]
    static func caseParticlePredicateTail(of top: String?, reading: String) -> String? {
        guard let top else { return nil }
        let rest = String(top.reversed().prefix { $0.unicodeScalars.allSatisfy { (0x3041...0x3096).contains($0.value) } }.reversed())
        guard rest.count < top.count, let head = rest.first, "がはも".contains(head),
            caseParticleNegativeExistenceTails.contains(String(rest.dropFirst())),
            reading.hasSuffix(rest) else {
            return nil
        }
        return rest
    }

    // 2 番めが 先頭の漢字の 1 か所をひらがなに開いただけの形(普通に遅れました/普通におくれました)なら、同じ所を別の漢字にした
    // 同音の候補(普通に送れました)を 2 番めに上げる(4030、ユーザ報告)。開いた形は同じ語なので、別の語を選べる候補を先に。
    // 前後の字が先頭と同じで、違う所が先頭では漢字だけ・2 番めではひらがなだけのとき。同音の候補は 10 番めまでから、
    // 前後が先頭と同じで違う所が漢字だけのものを探す。表記違いの固定の組(keepsSecondAgainstSingleBest)は触らない。
    // かなで書くことが多い語(なくした/つけられる/たとえて/あしたから/いまだ。どれも かなの形が 2 番めの指定)は残し、
    // LM の unigram で かなの形が漢字の形より multiClauseRareKanaOpeningMinUnigramGap 以上重い語(おくれ 7995/遅れ 5225)だけ
    static let multiClauseRareKanaOpeningMinUnigramGap = 1500
    func kanaOpenedSecondYieldsToHomophone(_ candidates: [String]) -> [String] {
        guard candidates.count >= 3, !Self.keepsSecondAgainstSingleBest(candidates[0], candidates[1]) else {
            return candidates
        }
        let top = Array(candidates[0])
        let second = Array(candidates[1])
        var prefixCount = 0
        while prefixCount < min(top.count, second.count), top[prefixCount] == second[prefixCount] {
            prefixCount += 1
        }
        var suffixCount = 0
        while suffixCount < min(top.count, second.count) - prefixCount,
            top[top.count - 1 - suffixCount] == second[second.count - 1 - suffixCount] {
            suffixCount += 1
        }
        let topSpan = top[prefixCount..<(top.count - suffixCount)]
        let secondSpan = second[prefixCount..<(second.count - suffixCount)]
        guard !topSpan.isEmpty, !secondSpan.isEmpty,
            topSpan.allSatisfy(Self.isKanjiCharacter),
            secondSpan.allSatisfy(Self.isHiraganaCharacter) else {
            return candidates
        }
        let prefix = top[..<prefixCount]
        let suffix = top[(top.count - suffixCount)...]
        guard let costs = kanaAndKanjiWordUnigramCosts(kana: String(secondSpan), kanji: String(topSpan), following: Array(suffix)),
            costs.kana - costs.kanji >= Self.multiClauseRareKanaOpeningMinUnigramGap else {
            return candidates
        }
        guard let index = candidates.indices.dropFirst(2).prefix(8).first(where: { index in
            let characters = Array(candidates[index])
            guard characters.count > prefixCount + suffixCount,
                characters[..<prefixCount] == prefix,
                characters[(characters.count - suffixCount)...] == suffix else {
                return false
            }
            let span = characters[prefixCount..<(characters.count - suffixCount)]
            return span != topSpan && span.allSatisfy(Self.isKanjiCharacter)
        }) else {
            return candidates
        }
        var result = candidates
        let homophone = result.remove(at: index)
        result.insert(homophone, at: 1)
        return result
    }

    static func isHiraganaCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0x3041...0x3096).contains($0.value) }
    }

    // かなの形と漢字の形(違う所+直後の送り仮名)の LM unigram を返す(4030)。語の切れ目は分からないので、直後のひらがなを
    // 長いほうから付けて、両方とも LM にある最長の形で比べる(おく/遅 でなく おくれ/遅れ)。どの長さでも片方が無ければ nil
    func kanaAndKanjiWordUnigramCosts(kana: String, kanji: String, following: [Character]) -> (kana: Int, kanji: Int)? {
        let run = following.prefix(while: Self.isHiraganaCharacter).prefix(4)
        for length in stride(from: run.count, through: 0, by: -1) {
            let okurigana = String(run.prefix(length))
            let costs = store.wordLMUnigramCosts(for: [kana + okurigana, kanji + okurigana])
            if let kanaCost = costs[kana + okurigana], let kanjiCost = costs[kanji + okurigana] {
                return (kanaCost, kanjiCost)
            }
        }
        return nil
    }

    // て/で の後ろに付く補助の続き(いた/いる/てる の る 等)。長いものから引く。
    // 打っている途中の形(いただ/いな/いまし)も入れる(りくえすとかけていただ が リクエスト欠けていただ だった。4030、ユーザ報告)
    static let teFormAuxiliaryTails: [String] = {
        let words = [
            "いただきました", "いただきます", "いなかった", "いただいて", "いただいた", "いました", "いません",
            "いただき", "いただく", "います", "いない", "いて", "いた", "いる", "る", "た",
        ]
        var tails = Set<String>()
        for word in words {
            for length in 1...word.count {
                let prefix = String(word.prefix(length))
                tails.insert(prefix)
                // 濁点を後から付ける打ち方の途中(いただ の前の いたた。4031、ユーザ報告: りくえすとかけていたた が リクエスト欠けていたた)
                // 濁音・半濁音は正準分解で 清音+結合用の濁点(U+3099/U+309A)になる
                if let last = prefix.last {
                    let scalars = Array(String(last).decomposedStringWithCanonicalMapping.unicodeScalars)
                    if scalars.count == 2, scalars[1].value == 0x3099 || scalars[1].value == 0x309A {
                        tails.insert(String(prefix.dropLast()) + String(Character(scalars[0])))
                    }
                }
            }
        }
        return tails.sorted { $0.count > $1.count }
    }()

    // 読みが ……て+補助の続き(いた/いる/てる)なら、て までの読みの連文節の先頭に続きを付けた形を先頭に(4030、ユーザ報告)。
    // で は 否定の ないで と紛れる(うみがないで は 海がないで、うみがないでいる は 海が凪いでいる)ので対象外。
    // りくえすとかけて は リクエストかけて なのに、りくえすとかけていた は 活用形の語 欠けていた(派生の一定コスト)が
    // かけ+て+い+た に勝って リクエスト欠けていた になっていた。違いが て/で の前の動詞の所だけで、て までの先頭ではかな・
    // 先頭では漢字のときに限る(前の名詞が入れ替わる 紙を切って/髪を切っていた、漢字どうしの 行って/言ってた、
    // て までが崩れた 弛れ方って/誰か立っている は触らない)。1 語の読み(かけていた)は連文節が候補を返さないので変わらない
    func teFormLeadConsistentWithStem(
        reading: String,
        candidates: [String],
        systemCandidateMode: KanaKanjiCandidateSourceMode,
        minReadingCountOverride: Int?,
        precedingCharacter: Character?
    ) -> [String] {
        let normalized = KanaTextNormalizer.normalizedReading(reading)
        guard let top = candidates.first,
            let tail = Self.teFormAuxiliaryTails.first(where: { tail in
                normalized.count >= tail.count + 3 && normalized.hasSuffix(tail)
                    && normalized.dropLast(tail.count).last == "て"
            }),
            top.hasSuffix(tail) else {
            return candidates
        }
        let stem = String(normalized.dropLast(tail.count))
        let lead = Array(top.dropLast(tail.count))
        // 先頭の て の前が 漢字+ひらがな(欠け+て)でなければ、て までの読みは変換しない
        guard let kanaStart = lead.lastIndex(where: { !Self.isHiraganaCharacter($0) }), Self.isKanjiCharacter(lead[kanaStart]),
            let stemTop = multiClauseCandidates(
            for: stem, systemCandidateMode: systemCandidateMode,
            minReadingCountOverride: minReadingCountOverride, precedingCharacter: precedingCharacter
        ).first else {
            return candidates
        }
        let stemCharacters = Array(stemTop)
        guard stemCharacters != lead, lead.last == stem.last, stemCharacters.last == stem.last else {
            return candidates
        }
        var prefixCount = 0
        while prefixCount < min(lead.count, stemCharacters.count), lead[prefixCount] == stemCharacters[prefixCount] {
            prefixCount += 1
        }
        var suffixCount = 0
        while suffixCount < min(lead.count, stemCharacters.count) - prefixCount,
            lead[lead.count - 1 - suffixCount] == stemCharacters[stemCharacters.count - 1 - suffixCount] {
            suffixCount += 1
        }
        let suffix = lead[(lead.count - suffixCount)...]
        let leadSpan = lead[prefixCount..<(lead.count - suffixCount)]
        let stemSpan = stemCharacters[prefixCount..<(stemCharacters.count - suffixCount)]
        // 送り仮名+て(けて)は共通、違う所は 先頭では漢字だけ(欠)・て までの先頭ではひらがなだけ(か)。かなの所(かけ)は 2 字以上
        // (に+て の 形がにて を 形が似てる に当てない)。否定の ない と同じ字(こどもがないて=子供がないて)は、続きで 泣いている と
        // 決まるので対象外
        let kanaChunk = String(stemSpan) + String(suffix.dropLast())
        guard suffix.allSatisfy(Self.isHiraganaCharacter),
            (1...3).contains(leadSpan.count), (1...3).contains(stemSpan.count),
            leadSpan.allSatisfy(Self.isKanjiCharacter), stemSpan.allSatisfy(Self.isHiraganaCharacter),
            kanaChunk.count >= 2, kanaChunk != "ない",
            // かなで書くことが多い語(かけ 4403/欠け 6138)のときだけ。漢字で書く語は続きの文脈で選んだ漢字を残す
            let costs = kanaAndKanjiWordUnigramCosts(kana: String(stemSpan), kanji: String(leadSpan), following: Array(suffix.dropLast())),
            costs.kana <= costs.kanji else {
            return candidates
        }
        let promoted = stemTop + tail
        return [promoted] + candidates.filter { $0 != promoted }
    }

    // 同音の漢字による書きかえ(KanjiRewriteTable、3422)を連文節の結果に当てる。ラティスでノードを下げると区切りごと
    // 変わる(颱風 は語コストが高く、台風 を禁止すると たいふうのぜんちょう が 大風の全長 になる)ので、区切りは
    // そのままにして表記だけ差し替える。書きかえ前→後(醗酵→発酵)はどこでも、後→前(回転→廻転)は語の終わり
    // (直後が漢字でない)ときだけ(一丁目→一挺目 のような語の中を巻き込まない)。両方を出すときは好む側を先に並べる。
    // X.9 の組は preference、X.10 の組(臆測/憶測)は lateStandardized で選ぶ(nil のグループは触らない。3570)。
    // 先に『だけ』のグループを全部書きかえ、その結果を基準に『両方』のグループの好む形→他方を並べる(出さない表記を漏らさない)
    static func applyKanjiRewrite(
        _ preference: KanjiRewritePreference?,
        lateStandardized: KanjiRewritePreference? = nil,
        toMultiClauseCandidates candidates: [String],
        everydayException: Bool = true,
        reading: String? = nil
    ) -> [String] {
        // 後→前(日食→日蝕)は、入力の読みに書きかえ後の語の読みがあるときだけ(語の切れ目に合わせる)。毎日食ってる の 日食 は
        // 毎日+食って の字の並びで、にっしょく を含まないので 日蝕 にしない(3967、ユーザ指定)。読みが辞書に無い組と、読みを
        // 渡さない呼び出しは従来どおり
        func spansWholeWord(_ after: String) -> Bool {
            guard let reading, let readings = KanjiRewriteTable.readingsByAfter[after] else {
                return true
            }
            return readings.contains { reading.contains($0) }
        }
        func rewritten(_ text: String, toBefore: Bool, late: Bool) -> String {
            let index = late
                ? (toBefore ? KanjiRewriteTable.lateStandardizedPairsByAfterHead : KanjiRewriteTable.lateStandardizedPairsByBeforeHead)
                : (toBefore ? KanjiRewriteTable.switchablePairsByAfterHead : KanjiRewriteTable.switchablePairsByBeforeHead)
            var result = ""
            var rest = Substring(text)
            while let head = rest.first {
                if let pairs = index[head],
                    let pair = pairs.first(where: { rest.hasPrefix(toBefore ? $0.after : $0.before) }) {
                    let from = toBefore ? pair.after : pair.before
                    let to = toBefore ? pair.before : pair.after
                    let following = rest.dropFirst(from.count).first
                    // X.10 の組は前→後も語の終わりだけ(肝腎症候群→肝心症候群 にしない。3570)。
                    // 決まった複合語の後ろの字(蒸留酒/蒸留所)だけは語の途中でも戻す(定数コメント参照。3695)
                    if (!toBefore || spansWholeWord(pair.after)),
                        (!toBefore && !late) || following.map({ !isKanjiCharacter($0) }) ?? true
                        || (toBefore && !late && following.map({ kanjiRewriteCompoundTailsAllowingRewrite[from]?.contains($0) ?? false }) ?? false) {
                        result += to
                        rest = rest.dropFirst(from.count)
                        continue
                    }
                }
                result.append(head)
                rest = rest.dropFirst()
            }
            return result
        }
        var output: [String] = []
        var seen = Set<String>()
        func append(_ text: String) {
            if seen.insert(text).inserted {
                output.append(text)
            }
        }
        for candidate in candidates {
            // 日常語の例外(了解/回復)。X.10 の組も例外の表に載る語(理屈/理窟。3739)だけ同じに扱う
            let groups = [
                (preference: preference?.demotingEverydayPair(for: candidate, enabled: everydayException), late: false),
                (preference: lateStandardized?.demotingEverydayPair(for: candidate, enabled: everydayException), late: true),
            ].compactMap { group in group.preference.map { (preference: $0, late: group.late) } }
            let showsBoth: (KanjiRewritePreference) -> Bool = { $0 == .bothBeforeFirst || $0 == .bothAfterFirst }
            var base = candidate
            for group in groups where !showsBoth(group.preference) {
                base = rewritten(base, toBefore: group.preference.prefersBefore, late: group.late)
            }
            var preferred = base
            for group in groups where showsBoth(group.preference) {
                preferred = rewritten(preferred, toBefore: group.preference.prefersBefore, late: group.late)
            }
            append(preferred)
            if groups.contains(where: { showsBoth($0.preference) }) {
                append(base)
            }
        }
        return output
    }

    // 変換の本体(KanaKanjiConverter+MultiClause.swift)からも使う
    static func isKanjiCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) || $0.value == 0x3005 }
    }
}
