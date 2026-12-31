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

    // 前後の語の読みで決まる専門語の同音語(3696、learningBOX 検査 3684 の [直す])。読みに手掛かりの語があり、
    // 置き換える語の読みもあるときだけ、先頭の候補の表記を差し替える(造る と同じ作り。全体の順位は動かさない。
    // feedback: 専門語は前後の語で)。離れた語の組はラティスの組の加点(隣か 1 字助詞を挟むだけ)では届かない
    // (落下させる+病害、首席+として+析出、鮮明 と 船積みされた)
    static let contextCuedHomophoneRewrites: [(cue: String, targetReading: String, from: String, to: String)] = [
        ("びょうがい", "らっか", "落下", "落果"),
        // 人+の+身になる(あいてのみになる が 相手のみになる、おやのみになる が 親のみになる だった。の+み は助詞の のみ に負ける。
        // 赤のみになります/これのみになる のような 〜のみになる は変えないので、人の語を名指しする。4245、ユーザ指定)
        ("あいてのみにな", "のみ", "相手のみにな", "相手の身にな"), ("おやのみにな", "のみ", "親のみにな", "親の身にな"),
        ("ひとのみにな", "のみ", "人のみにな", "人の身にな"), ("たにんのみにな", "のみ", "他人のみにな", "他人の身にな"),
        ("こどものみにな", "のみ", "子供のみにな", "子供の身にな"), ("かんじゃのみにな", "のみ", "患者のみにな", "患者の身にな"),
        // こんなのでいいの?/どんなのでしたかね の文末に 飯野/金 が立つ(4227)
        ("んなのでいいの", "いいの", "飯野", "いいの"), ("でしたかね", "かね", "金$", "かね"),
        ("ごしょくをなく", "なく", "失く", "なく"),  // 誤植を失くす だった(4227)
        // おいしそうに+とれる は写真(おいしそうにとれない に 撮れない が無かった。4209、ユーザ指定)
        ("おいしそうにとれ", "とれ", "取れ", "撮れ"), ("おいしそうにとれ", "とれ", "採れ", "撮れ"),
        // 小説の検査 数字(4209): 十二名/二台/三車線・二車線/五階/三周/四日か五日/四分の四/十時
        ("じゅうにめい", "じゅうにめい", "中に名", "12名"), ("じゅうにめい", "じゅうにめい", "十に名", "12名"),
        // かな 1 字の後ろの 中(じゅう)を下げた(4217)ので、で+中+に+名 の崩れが消えて 十二+名 が先頭に出る。アラビア数字が先の方針のまま
        ("じゅうにめい", "じゅうにめい", "十二名", "12名"),
        ("くにだいの", "にだい", "に大の", "2台の"), ("くにだいと", "にだい", "に第と", "2台と"), ("たちにだいの", "にだい", "に大の", "2台の"),
        ("さんしゃせん", "さんしゃせん", "さん車線", "3車線"), ("にしゃせん", "にしゃせん", "に斜線", "2車線"),
        ("ごかいからした", "ごかい", "誤解から下", "5階から下"), ("ごかいへ", "ごかい", "誤解へ", "5階へ"), ("ごかいへ", "ごかい", "5回へ", "5階へ"),
        ("さんしゅうをおえ", "さんしゅう", "三州を追え", "3周を終え"), ("さんしゅうでき", "さんしゅう", "参集でき", "3周でき"),
        ("かかいつか", "かいつか", "貝柄", "か五日"), ("かかいつか", "かいつか", "4日か五日", "4日か5日"),
        ("ぶんのよん", "ぶんのよん", "分の読ん", "分の四"),
        ("じからじゅうじ", "じゅうじ", "から10次", "から10時"),
        ("ごかいへあが", "ごかい", "回経", "階へ"), ("ほんといって", "ほんと", "本と行って", "ほんと言って"),
        ("じゅうごてん", "じゅうごてん", "重御殿", "十五点"),
        ("じゅうごてん", "じゅうごてん", "十御殿", "十五点"), ("かれこれにじかん", "にじかん", "に時間", "2時間"),
        ("じをおえ", "おえ", "ステージを追え", "ステージを終え"),
        // 数+歩+かなの ん(24歩んの)、数+次+かなの ん(2次んだ)は語にならない
        ("ほん", "ほん", "歩ん", "本"), ("にじん", "にじん", "2次ん", "滲ん"),
        // ろくなの は 碌な+の(六+名 の 六名の だった。名 を な と読む語を下げると 君の名は/名を上げた が崩れるので、この言い回しだけ)
        ("ろくなの", "ろくな", "六名の", "ろくなの"),
        // 小説の検査 数字(4210): 二十四時間/二十代のぼく/二階の屋根/四角な・真四角な・四角い家/二十名/紙切れ/四つに畳み
        ("にじゅうよじかん", "にじゅうよじかん", "二重4時間", "24時間"), ("じゅうだいのぼく", "だい", "台のぼく", "代のぼく"),
        ("かいのやね", "かい", "回の屋根", "階の屋根"), ("ひろいしかくな", "しかくな", "広石描くな", "広い四角な"),
        ("ましかくな", "ましかくな", "増し描くな", "真四角な"), ("しかくいいえ", "しかくいいえ", "視覚いいえ", "四角い家"),
        ("しかくいいえ", "しかくいいえ", "資格いいえ", "四角い家"), ("にじゅうめい", "にじゅうめい", "二重名", "二十名"),
        ("とかみきれ", "かみきれ", "か3切れ", "紙切れ"), ("つにたたみ", "たたみ", "つに畳$", "つに畳み"),
        ("しかくなこうてい", "こうてい", "工程", "校庭"),
        // 小説の検査 別の切り方(4210)
        ("ならしつづけていたほーん", "ならし", "ならし続けていたホーン", "鳴らし続けていたホーン"), ("のざわけいこ", "のざわけいこ", "のざわ系こ", "野沢圭子"),
        ("でもやしつづけ", "もやし", "でも屋し続け", "で燃やし続け"), ("すこしはいった", "はいった", "少しは行った", "少し入った"),
        // 小説の検査 カタカナ等の割り込み(4210)
        ("ひとなの", "ひとなの", "人名の", "人なの"), ("しょぞくし", "しょぞく", "ショ属", "所属"),
        ("はおるがうん", "がうん", "が運", "ガウン"), ("のっていたやまはだ", "やまは", "山肌", "ヤマハだ"), ("やまとやまとの", "やまとやまと", "山とヤマト", "山と山と"),
        ("ぺこすぶーつ", "ぺこすぶーつ", "ペコスブーつ", "ペコスブーツ"),
        // 小説の検査 別の漢字(4210)
        ("ごうせんでこうふ", "こうふ", "交付", "甲府"), ("そうかいですらある", "そうかい", "総会", "爽快"), ("うすれかけたじで", "じで", "時で", "字で"),
        ("かみをよくかわかし", "かみ", "神を", "髪を"), ("してきたさわだ", "きたさわだ", "して北沢田", "してきた沢田"),
        ("じょうたいをひだりに", "じょうたい", "状態を左に", "上体を左に"), ("じょうたいをみぎ", "じょうたい", "状態を右", "上体を右"),
        ("じょうたいをおおきくまえに", "じょうたい", "状態を大きく前に", "上体を大きく前に"), ("じょうたいからこしまで", "じょうたい", "状態から腰", "上体から腰"),
        ("じょうたいがおもわずまえに", "じょうたい", "状態が思わず前に", "上体が思わず前に"), ("かーるさせたかみ", "かみ", "させた上", "させた髪"),
        ("はなのしたにくりーむ", "はな", "花の下", "鼻の下"), ("はくじんがよるのなかにいっせん", "はくじん", "白人", "白刃"), ("はくじんをぶんまわし", "はくじん", "白人", "白刃"),
        ("はいせんのようなたんかー", "はいせん", "配線", "廃船"), ("ようしのようなきぶん", "ようし", "陽子", "養子"),
        ("こうていにおおきくえん", "こうてい", "工程", "校庭"), ("ゆうがたのこうてい", "こうてい", "工程", "校庭"),
        ("かたまで", "かた", "^方まで", "肩まで"), ("かたからすこしした", "かた", "^方から", "肩から"), ("かたのすぐした", "かた", "^方の", "肩の"),
        ("のひとよんだほう", "よんだ", "日と読んだ", "日と呼んだ"), ("なかでしずかにいった", "いった", "行った", "言った"), ("むねのなかでいった", "いった", "行った", "言った"),
        ("どうがみごとにくびれ", "どう", "銅が見事に", "胴が見事に"), ("いってやがる", "いって", "行ってやがる", "言ってやがる"),
        ("からといって", "いって", "からと行って", "からと言って"), ("いっていたとおり", "いって", "行っていた通り", "言っていた通り"),
        ("くろかわのつなぎ", "くろかわのつなぎ", "黒川の繋ぎ", "黒革のつなぎ"), ("かみがやさしくふれ", "かみ", "神が", "髪が"), ("かみがちがって", "かみ", "神が違", "髪が違"),
        ("ぶれーきだってきく", "きく", "聞く", "効く"),
        ("こうほうでたてつづけになって", "こうほう", "工法で立て続けになって", "後方で立て続けに鳴って"), ("せなかをかるくつい", "つい", "軽く付い", "軽く突い"),
        ("ぎたーをいきなりひき", "ひき", "引き", "弾き"), ("はなさきをかすめ", "はなさき", "花さ気", "鼻先"), ("かいちょうさは", "かいちょう", "会長さは", "快調さは"),
        ("ともかんせいともつかない", "かんせい", "感性とも付かない", "歓声ともつかない"), ("もからむし", "からむし", "もから虫", "も絡むし"),
        ("まではっていき", "はって", "まで貼って", "まで這って"), ("そうかいにきえ", "そうかい", "総会", "爽快"),
        ("じんこうのおおきなこすい", "じんこう", "人口", "人工"), ("ひっそりときにかこまれ", "きに", "ときに囲まれ", "と木に囲まれ"), ("にしゅうした", "にしゅう", "二集した", "二周した"),
        ("きゅうしょくよりもたいしょく", "きゅうしょく", "給食", "休職"), ("ためのきゅうしょく", "きゅうしょく", "給食", "休職"), ("きゅうしょくついで", "きゅうしょく", "給食", "休職"),
        ("おしがけでしどう", "しどう", "指導", "始動"), ("しじょうをかんたんにゆるし", "しじょう", "市場", "試乗"), ("ひやけしてましてね", "まして", "して摩してね", "してましてね"),
        ("ぜんしんでたいよう", "ぜんしん", "前身", "全身"), ("ことをぜんしんで", "ぜんしん", "前進", "全身"),
        ("はがきれいなみどり", "はが", "歯が", "葉が"), ("になったはのさき", "はの", "はの先", "葉の先"),
        ("びにーるとたん", "とたん", "ビニールと端", "ビニールトタン"), ("びにーるとたん", "とたん", "ビニール途端", "ビニールトタン"),
        ("とうしょをした", "とうしょ", "島嶼をした", "投書をした"), ("とうしょをした", "とうしょ", "当初をした", "投書をした"),
        ("くてかなわない", "かなわない", "くて叶わない", "くてかなわない"), ("つみあげたへいのなか", "へい", "兵の中", "塀の中"),
        ("はんどるでさけ", "さけ", "で咲け", "で避け"), ("はんどるでさけ", "さけ", "で裂け", "で避け"),
        ("てをはなし", "はなし", "手を話$", "手を離し"), ("らいだーがおりたち", "おりたち", "おり立ち", "降り立ち"),
        ("きいてようと", "きいてよう", "いて葉と", "いてようと"),
        ("おがわはいっていた", "はいっていた", "小川這入っていた", "小川は言っていた"), ("おがわはいっていた", "はいっていた", "小川入っていた", "小川は言っていた"),
        ("ぐろりあのりあとふろんと", "のりあと", "のり後", "のリアと"),
        ("のこりびとらんぷ", "とらんぷ", "残火トランプ", "残り火とランプ"), ("のこりびとらんぷ", "とらんぷ", "残り火トランプ", "残り火とランプ"),
        ("ようにおもえた", "おもえた", "想えた", "思えた"), ("あかぐろいあざ", "あざ", "垢黒い字", "赤黒いあざ"), ("あかぐろいあざ", "あざ", "赤黒い字", "赤黒いあざ"),
        ("まえまできたやまは", "やまは", "前まで北山は", "前まで来たヤマハ"), ("すとがあけたら", "あけたら", "空けたら", "明けたら"),
        ("れこーどでもきいて", "きいて", "効いて", "聴いて"), ("なかごをひき", "なかご", "茎", "中子"),
        ("きのしたにとめた", "きのした", "木下に", "木の下に"), ("すみやよび", "すみ", "隅や予備", "炭や予備"),
        // 小説の検査 数字(4210 の続き)
        ("さんほうにのび", "さんほう", "さん法", "三方"), ("ろくさんせんち", "さんせんち", "さんセンチ", "三センチ"), ("ろうそくをたて", "たて", "を縦", "を立て"),
        ("さんねんかんのよてい", "さんねんかん", "さん年間", "三年間"), ("ところにりんにの", "にりん", "に輪", "二輪"), ("くらくをともに", "くらく", "暗く", "苦楽"),
        ("いっぱいきたのね", "いっぱいきた", "一把活きた", "いっぱい来た"), ("ふたつにおり", "おり", "つにおり$", "つに折り"),
        ("かもたっていない", "たって", "日も立っていない", "日も経っていない"),
        ("けいこがいない", "けいこ", "稽古が", "圭子が"), ("かっとてっ", "かっと", "|カット照っ", "かっと照っ"), ("かっとてっ", "かっと", "|カットてっ", "かっと照っ"),
        // かっとなる(語だけの かっとなった が カットなった、ついかっとなって が ついカットなって だった。4211)。語の頭の カット だけ(ノーカット は変えない)
        ("かっとなっ", "かっと", "|カットなっ", "かっとなっ"), ("かっとなっ", "かっと", "|カット鳴っ", "かっとなっ"), ("かっとなっ", "かっと", "|カット成っ", "かっとなっ"),
        ("かっとなる", "かっと", "|カットなる", "かっとなる"), ("かっとなる", "かっと", "|カッとなる", "かっとなる"), ("かっとなっ", "かっと", "|カッとなっ", "かっとなっ"),
        // 文の終わりの くうかい は 食うかい(なにかくうかい が 何か空海、めしでもくうかい が 飯でも空海 だった。4211)
        ("かくうかい", "くうかい", "か空海$", "か食うかい"), ("でもくうかい", "くうかい", "でも空海$", "でも食うかい"), ("をくうかい", "くうかい", "を空海$", "を食うかい"),
        // 時間・手間の語+かかる は助詞が無くても かな を先頭に(じかんかからない が 時間掛からない、じかんかかった が 時間掛かった だった。
        // 連語表の組の加点は かかる/かかります にしか届いていなかった。4211、ユーザ指定)。掛かる の形は 2 番めに残る
        ("じかんかか", "かか", "時間掛か", "時間かか"), ("てまかか", "かか", "手間掛か", "手間かか"), ("おかねかか", "かか", "お金掛か", "お金かか"),
        ("ひようかか", "かか", "費用掛か", "費用かか"), ("なんぷんかか", "かか", "何分掛か", "何分かか"), ("なんにちかか", "かか", "何日掛か", "何日かか"),
        // となりまで は 隣まで(かなの となりまで が先頭で 隣まで が候補に無かった。4211)。語の頭だけ(人となりまで は変えない)
        ("となりまで", "となり", "|となりまで", "隣まで"),
        // ふたり は かな が先(4120)だが、数える意味の語が続くときは 二人(ふたりとも/ふたりぶん/ふたりではいれる。小説の検査 4211、ユーザ指定)。
        // 語の頭だけ。語だけの ふたり と ふたりで は かな のまま
        ("ふたりとも", "ふたり", "|ふたりとも", "二人とも"), ("ふたりぶん", "ふたり", "|ふたり分", "二人分"), ("ふたりぶん", "ふたり", "|ふたりぶん", "二人分"),
        ("ふたりではいれる", "ふたり", "|ふたりでは入れる", "二人で入れる"), ("ふたりではいれる", "ふたり", "|ふたりで入れる", "二人で入れる"),
        // よにんい(る/た/て)は 4人(さんにんいる の 3人、ごにんいる の 5人 と揃える。よ+人 を作るようにして 四人いた が先頭になった。4211)
        ("よにんい", "よにん", "|四人い", "4人い"),
        // 4212: 小説の検査の続き(別の漢字・数字・カタカナ等の割り込み・別の切り方。ユーザ指示)
        ("ごうせんでこうふ", "こうふ", "号線で交付", "号線で甲府"), ("はやはな", "はな", "葉や鼻", "葉や花"), ("んものろうか", "ろうか", "本もの老化", "本もの廊下"),
        ("びるななかい", "ななかい", "ビル七回", "ビル七階"), ("びるななかい", "ななかい", "ビル7回", "ビル7階"),
        ("へたなじで", "じで", "へたな地で", "へたな字で"), ("へたなじで", "じで", "下手な地で", "下手な字で"),
        ("いしかわじまのこうじょう", "こうじょう", "石川島の向上", "石川島の工場"), ("うちのいちだい", "いちだい", "うちの一代", "うちの一台"),
        ("いちだいのよんりん", "いちだい", "一代の四輪", "一台の四輪"), ("とおりからこうそく", "こうそく", "通りから光速", "通りから高速"),
        ("にあわせてまって", "まって", "合わせて待って", "合わせて舞って"), ("くるくるとまって", "まって", "くるくると待って", "くるくると舞って"),
        ("かしをすこしかえ", "かし", "菓子を少し変え", "歌詞を少し変え"), ("かしにはじしん", "かし", "菓子には自信", "歌詞には自信"),
        ("れいがいのほうどう", "れいがい", "例外の報道", "冷害の報道"), ("ゆみなりにそら", "ゆみなり", "弓形に逸ら", "弓なりに反ら"),
        ("ゆみなりにそら", "ゆみなり", "弓なりに逸ら", "弓なりに反ら"), ("けいかんはそうい", "けいかん", "景観はそう", "警官はそう"),
        ("にんものけいかん", "けいかん", "人もの景観", "人もの警官"), ("がっこうのこうか", "こうか", "学校の効果", "学校の校歌"),
        ("としなんだ", "とし", "都市なんだ", "年なんだ"), ("せいてんのへきれき", "せいてん", "晴天の霹靂", "青天の霹靂"),
        ("かいちょうそのもの", "かいちょう", "会長そのもの", "快調そのもの"), ("いつでもかいちょう", "かいちょう", "いつでも会長", "いつでも快調"),
        ("のじでそとがわ", "じで", "の地で外側", "の字で外側"), ("よそのしゃ", "しゃ", "よその者", "よその社"), ("おわってしゃへ", "しゃ", "終わって車へ", "終わって社へ"),
        ("しゃきをたて", "しゃき", "車軌を立て", "社旗を立て"), ("しそうにいって", "いって", "そうに行って", "そうに言って"),
        ("にんちとかせき", "せき", "認知とか席", "認知とか籍"), ("ぼくにいった", "いった", "ぼくに行った", "ぼくに言った"), ("ぼくにいった", "いった", "僕に行った", "僕に言った"),
        ("をつかえるちゃんす", "つかえる", "を支えるチャンス", "を使えるチャンス"), ("やまをとった", "とった", "山を取った", "山を撮った"),
        ("ほんかくてきにふって", "ふって", "本格的に振って", "本格的に降って"), ("といってしま", "いって", "と行ってしま", "と言ってしま"),
        ("といっても", "いって", "と行っても", "と言っても"), ("ともいってくれ", "いって", "とも行ってくれ", "とも言ってくれ"),
        ("もくせいのおおきな", "もくせい", "木星の大きな", "木製の大きな"), ("あついでしょ", "あつい", "厚いでしょ", "暑いでしょ"),
        ("あつくはな", "あつく", "厚くはな", "暑くはな"), ("あついものが", "あつい", "厚いものが", "熱いものが"),
        ("かたをかるくおさえ", "おさえ", "軽く抑え", "軽く押さえ"), ("しんにゅうしてくるくるま", "しんにゅう", "侵入してくる車", "進入してくる車"),
        ("いろのよくあった", "あった", "色のよくあった", "色のよく合った"),
        // 数える 二本 が 日本、二台 が 荷台、二時間/二倍 が に+時間/に+倍 だった
        ("をにほんとも", "にほん", "を日本とも", "を二本とも"), ("をにほんくぐ", "にほん", "を日本くぐ", "を二本くぐ"), ("わいんはにほん", "にほん", "ワインは日本", "ワインは二本"),
        ("にほんのにほんとう", "にほん", "日本のに本当", "二本の日本刀"), ("にほんのぼうはてい", "にほん", "日本の防波堤", "二本の防波堤"),
        ("にほんのしゃせん", "にほん", "日本の車線", "二本の車線"), ("にほんのながいろーぷ", "にほん", "日本の長いロープ", "二本の長いロープ"),
        ("にほんのしんけん", "にほん", "日本の真剣", "二本の真剣"), ("ごにんをえらん", "ごにん", "誤認を選ん", "五人を選ん"),
        ("こうていをひとまわり", "こうてい", "工程を", "校庭を"), ("にじかんほど", "にじかん", "に時間ほど", "二時間ほど"), ("にばいいじょう", "にばい", "に倍以上", "二倍以上"),
        ("にだいのおーとばい", "にだい", "荷台のオートバイ", "二台のオートバイ"), ("はなのあな", "はな", "花の穴", "鼻の穴"),
        ("ふんとかから", "かから", "分と掛から", "分とかから"), ("ぬききり", "ぬききり", "抜き斬り", "抜ききり"), ("にたえられる", "たえられる", "に堪えられる", "に耐えられる"),
        ("ひいちにちと", "いちにち", "日1日と", "日一日と"), ("するというとき", "という", "すると言うとき", "するというとき"),
        ("くっきりとしてきて", "きて", "として来て", "としてきて"), ("しゅうかんあいてる", "あいて", "週間開いてる", "週間空いてる"),
        ("だいごきくまる", "だいご", "醍醐喜久丸", "第五喜久丸"),
        // 切り方の崩れ(月直した/でかい社平気/数越/なマナ反応/ている用だった/かお華道家/空きだった)
        ("つきなおし", "つきなおし", "月直し", "つき直し"), ("でかいしゃへ", "かいしゃ", "でかい社平気", "で会社へ行き"), ("ほどすごし", "すごし", "ほど数越", "ほど過ごし"),
        ("ちりはよくしって", "ちり", "チリはよく知って", "地理はよく知って"), ("なまなはんのう", "なま", "なマナ反応", "生な反応"),
        ("しられているようだった", "よう", "ている用だった", "ているようだった"), ("かおかどうか", "かお", "かお華道家", "顔かどうか"),
        ("ようなあきだった", "あき", "ような空きだった", "ような秋だった"), ("わかれるしかな", "わかれ", "分かれるしかな", "別れるしかな"),
        ("みたいにすかれて", "すかれ", "みたいにすかれて", "みたいに好かれて"),
        ("しんちょうは", "しんちょう", "|慎重は", "身長は"), ("なにかいって", "いって", "何か行って", "何か言って"),
        ("かたくまもら", "かたく", "硬く護ら", "固く守ら"), ("かたくまもら", "かたく", "硬く守ら", "固く守ら"), ("けんめいだった", "けんめい", "|県名だった", "懸命だった"),
        ("けんめいだった", "けんめい", "|件名だった", "懸命だった"), ("とてもあつい", "あつい", "とても厚い$", "とても暑い"), ("ひとつかみ", "ひとつかみ", "一掴$", "ひとつかみ"),
        ("げんこうだ", "げんこう", "現行だ$", "原稿だ"),
        // 文の頭の くれはじめ は 暮れ始め(くれはじめている が くれ始めている だった。小説の検査、ユーザ指摘 4213)。頭だけ(してくれはじめた は変えない)
        ("くれはじめ", "くれ", "^くれ始め", "暮れ始め"), ("くれはじめ", "くれ", "^くれはじめ", "暮れはじめ"),
        // 形容詞の連用形(細かく/小さく)の直後の おり は 折り(かなの おり は しており のように て の後ろ。かれえだをこまかくおり が
        // 枯枝を細かくおり だった。小説の検査、ユーザ指摘 4213)
        ("こまかくおり", "おり", "細かくおり", "細かく折り"), ("ちいさくおり", "おり", "小さくおり", "小さく折り"),
        // くさのなか は 草の中(てをつないでくさのなかにはいり が 手を繋いでくさの中に入り だった。くさ の先頭は 草。小説の検査、ユーザ指摘 4213)。語の頭だけ
        ("くさのなか", "くさ", "|くさの中", "草の中"), ("くさのなか", "くさ", "|くさのなか", "草のなか"),
        // 家具 と並ぶ ちょうど は 調度(かぐやちょうどがなく が 家具やちょうどが無く だった。小説の検査、ユーザ指摘 4213)
        ("かぐやちょうど", "ちょうど", "家具やちょうど", "家具や調度"), ("かぐとちょうど", "ちょうど", "家具とちょうど", "家具と調度"),
        ("かぐちょうど", "ちょうど", "家具ちょうど", "家具調度"),
        // 文の終わりの なにかをいい は 何かを言い(かのじょがなにかをいい が 彼女が何かをいい だった。小説の検査、ユーザ指摘 4213)。末尾だけ。
        // をいい の全部に広げると、定義の文の 〜をいい(国際法の一分野をいい。かな が正しい。3640b)まで を言い になった
        ("なにかをいい", "いい", "何かをいい$", "何かを言い"), ("なにかをいい", "いい", "なにかをいい$", "なにかを言い"),
        // 連用形+は+しない の は が 派/破 だった(とどきはしない が とどき派しない。小説の検査、ユーザ指摘 4213)。派しな の形は下の表で外す
        ("とどきはし", "とどき", "とどき派し", "届きはし"), ("とどきはし", "とどき", "とどき破し", "届きはし"), ("とどきはし", "とどき", "|とどきはし", "届きはし"),
        // に の直後の もたれ は もたれる(ろーぷにもたれ が ロープに持たれ/ロープに以たれ だった。持つ の受け身は 興味を持たれ のように を の後ろ。4213、ユーザ指摘)
        ("にもたれ", "もたれ", "に持たれ", "にもたれ"), ("にもたれ", "もたれ", "に以たれ", "にもたれ"),
        // で の直後の はら は 腹(みぎてではらをさすった が 右手+では+ら+を だった。4213)
        ("ではらを", "はら", "ではらを", "で腹を"), ("ではらが", "はら", "ではらが", "で腹が"),
        // なぜなくの は なぜ泣くの(全部かな の なぜなくのか が先頭だった。無くの という形は無い。小説の検査、ユーザ指摘 4213)
        ("なぜなくの", "なく", "|なぜなくの", "なぜ泣くの"),
        // みぎわきにい は 右脇にい(みぎわ+気に入る だった。渚+気に入る と同じ型。小説の検査、ユーザ指摘 4213)
        ("みぎわきにい", "みぎわき", "みぎわ気に入", "右脇にい"), ("ひだりわきにい", "ひだりわき", "左わ気に入", "左脇にい"),
        // くだん+場所の助詞 は 九段(くだんから が 件から だった。4213、ユーザ指定)。くだんの は 件の もあるので変えない
        ("くだんから", "くだん", "|件から", "九段から"), ("くだんまで", "くだん", "|件まで", "九段まで"), ("くだんへ", "くだん", "|件へ", "九段へ"),
        ("くだんで", "くだん", "|件で", "九段で"), ("くだんに", "くだん", "|件に", "九段に"),
        // ものおと は 物音(もの+音、もの+御供 の 2 語に割れていた。なんのものおとも が 何のもの音も/何のもの御供。小説の検査、ユーザ指摘 4213)
        ("ものおと", "ものおと", "もの音", "物音"), ("ものおとも", "ものおと", "もの御供", "物音も"), ("ものおとも", "ものおと", "ものお供", "物音も"),
        // 4214: 小説の検査 両方向 の一覧から(ユーザの指摘と同じ見方で洗った。かな のままや別の語に切れていたもの)
        ("にほぼそって", "そって", "にほぼそって", "にほぼ沿って"), ("へよってく", "よって", "へよってく", "へ寄ってく"),
        ("なくようなさけび", "なく", "なくような叫び", "泣くような叫び"), ("ていだき", "いだき", "ていだき$", "て抱き"),
        ("へたってい", "たって", "へたって", "へ立って"), ("がくどいた", "くどいた", "がくどいた", "が口説いた"), ("にくどかれ", "くどかれ", "にくどかれ", "に口説かれ"),
        ("いいつづけ", "いい", "いい続け", "言い続け"), ("あれたくらいはらっぱ", "くらい", "荒れたくらい原っぱ", "荒れた暗い原っぱ"),
        ("またのあいだに", "また", "|またの間に", "股の間に"), ("たからちょうのらんぷ", "たからちょう", "たから町のランプ", "宝町のランプ"),
        ("とっとけって", "とっとけ", "|とっとけって", "取っとけって"), ("そういい", "いい", "そういい$", "そう言い"),
        ("っていわれた", "いわれ", "っていわれた", "って言われた"), ("ちかくでばったりあ", "ばったり", "ちかく出張ったりあ", "近くでばったり会"),
        ("いこうといった", "いこう", "以降といった", "行こうと言った"), ("いこうといった", "いこう", "移行といった", "行こうと言った"),
        ("だしはとまった", "だし", "だしは止まった", "山車は止まった"), ("だしからのびている", "だし", "だしから伸びている", "山車から伸びている"),
        ("がすりあって", "すりあって", "が刷りあって", "がすり合って"), ("はげしくこい", "こい", "激しくこい$", "激しく来い"),
        ("たらこいと", "こい", "たらこいと", "たら来いと"), ("でんわがなりはじめ", "なり", "電話がなり始め", "電話が鳴り始め"),
        ("あごとかたに", "かた", "顎とかたに", "顎と肩に"), ("なとこよ", "とこ", "な床よ", "なとこよ"),
        ("れすとらんについた", "ついた", "レストランについた", "レストランに着いた"), ("おいこしかけ", "おいこしかけ", "おい腰掛け", "追い越しかけ"),
        ("あかつきばし", "あかつきばし", "暁ばし", "暁橋"), ("すこししたのあたり", "した", "少ししたの辺り", "少し下の辺り"),
        ("うしろでに", "うしろで", "うしろでに", "後ろ手に"), ("したのさきが", "した", "|したの先が", "舌の先が"),
        ("どうからしり", "どう", "どうから尻", "胴から尻"), ("ゆみなりにそり", "ゆみなり", "弓形にそり", "弓なりに反り"),
        ("どうにまわっている", "どう", "|どうに回っている", "胴に回っている"), ("がつっぱり", "つっぱり", "がつっぱり$", "が突っ張り"),
        ("したたかにうち", "うち", "したたかにうち$", "したたかに打ち"), ("こんでまっていられ", "まって", "込んでまっていられ", "込んで待っていられ"),
        ("よいもせずに", "よい", "よい模せずに", "酔いもせずに"), ("したからすくいあげ", "した", "|したから掬い上げ", "下から掬い上げ"),
        ("いいおえ", "いい", "いい終え", "言い終え"), ("をすこしはなし", "はなし", "を少しはなし$", "を少し離し"),
        ("さかんにちって", "ちって", "盛んにちって", "盛んに散って"), ("ひくいとちに", "とち", "低いと地に", "低い土地に"),
        ("はじめてきた", "はじめて", "^始めてきた", "初めて来た"), ("そういったじょうたい", "いった", "そう言った状態", "そういった状態"),
        ("たいくつをおぼえ", "たいくつ", "たいくつを覚え", "退屈を覚え"), ("におきっぱなし", "おきっぱなし", "におきっぱなし", "に置きっぱなし"),
        ("やくちびる", "くちびる", "やくちびる", "や唇"), ("さかをおりき", "おり", "坂をおり切", "坂を下り切"),
        // ひさしぶりに/つぎつぎに は かな が先頭のご指定(3634/小説の検査)なので入れない
        ("のあかりのなか", "あかり", "のあかりの中", "の明かりの中"), ("いまのうたみたい", "うた", "今のうたみたい", "今の歌みたい"),
        // 4214: 小説の検査 原文は漢字、変換はかな の一覧から(かな のままだと語が読み取りにくいもの、別の語に切れていたもの。
        // すてき/すばらしい/だめ/めったに/ひさしぶり/つぎつぎ/ひとしく のような かな 書きの好みは変えない)
        ("にしたをだし", "した", "にしたを出し", "に舌を出し"), ("ところばんち", "ところ", "ところ番地", "所番地"), ("あたまをたれ", "たれ", "頭をたれ", "頭を垂れ"),
        ("そのそこは", "そこ", "そのそこは", "その底は"), ("ちいさなしかくい", "ちいさな", "ちいさな四角い", "小さな四角い"), ("ちいさなくろい", "ちいさな", "ちいさな黒い", "小さな黒い"),
        ("ごくごくのみ", "のみ", "ごくごくのみ$", "ごくごく飲み"), ("すけべえ", "すけべえ", "助べい", "助平"), ("かおにあたる", "あたる", "顔にあたる", "顔に当たる"),
        ("もないてしまった", "ないて", "もないてしまった", "も泣いてしまった"), ("このやろう", "やろう", "|このやろう", "この野郎"), ("あのやろう", "やろう", "|あのやろう", "あの野郎"),
        ("のやろうが", "やろう", "のやろうが", "の野郎が"), ("ばかやろう", "やろう", "バカやろう", "バカ野郎"), ("でけられた", "けられ", "でけられた", "で蹴られた"),
        ("をぬいてぽけっとに", "ぬいて", "をぬいてぽけっとに", "を抜いてポケットに"), ("ほどうにわたり", "わたり", "歩道にわたり$", "歩道に渡り"),
        ("ちょーくでかいた", "かいた", "チョークでかいた", "チョークで書いた"), ("にいれ", "いれ", "にいれ$", "に入れ"), ("もいれ", "いれ", "もいれ$", "も入れ"),
        ("わかれりゃ", "わかれ", "|わかれりゃ", "別れりゃ"), ("だかしらない", "しらない", "だかしらない", "だか知らない"),
        ("ひはくれて", "くれて", "日はくれて", "日は暮れて"), ("くれていくそら", "くれて", "|くれていく空", "暮れていく空"), ("いいなりに", "いいなり", "|いいなりに", "言いなりに"),
        ("しののめはし", "はし", "東雲はし", "東雲橋"), ("ほどうによ", "よ", "歩道によ", "歩道に寄"), ("ひだりによって", "よって", "左によって$", "左に寄って"),
        ("じょうでき", "じょうでき", "上でき", "上出来"), ("できようにおこし", "きよう", "できように起こし", "で器用に起こし"), ("というなの", "な", "というなの", "という名の"),
        ("どうろのりめんや", "りめん", "道路のり面や", "道路の裏面や"), ("たからちょう", "たからちょう", "たから町", "宝町"), ("かわいけりゃ", "かわい", "かわいけりゃ", "可愛けりゃ"),
        ("くどきた", "くどき", "くどきた", "口説きた"), ("うまくでない", "でない", "うまくでない", "うまく出ない"), ("ぐらいいってくれ", "いって", "ぐらいいってくれ", "ぐらい言ってくれ"),
        ("くちびる", "くちびる", "くちびる", "唇"), ("といいかけ", "いい", "といいかけ", "と言いかけ"), ("のみをけず", "み", "のみを削", "の身を削"),
        ("わだという", "わだ", "|わだという", "和田という"), ("によってもら", "よって", "によってもら", "に寄ってもら"), ("うみについた", "ついた", "海についた", "海に着いた"),
        ("だしはせのたかい", "だし", "だしは背の高い", "山車は背の高い"), ("はやしかた", "はやしかた", "はやし方", "囃子方"), ("がらすとのそと", "がらすと", "ガラスとの外", "ガラス戸の外"),
        ("かぜをきるおと", "かぜ", "かぜを切る音", "風を切る音"), ("ごろはいい", "ごろ", "|ごろはいい", "語呂はいい"), ("およびでござい", "および", "|およびでござい", "お呼びでござい"),
        ("およびだよ", "および", "|およびだよ", "お呼びだよ"), ("からよなかの", "よなか", "からよなかの", "から夜中の"), ("しまのひと", "ひと", "島のひと", "島の人"),
        ("しろいはをみせ", "は", "白いはを見せ", "白い歯を見せ"), ("のなくこえ", "なく", "のなく声", "の鳴く声"), ("しょうこうようの", "しょうこう", "しょうこう用の", "昇降用の"),
        ("によくあっている", "あって", "によくあっている", "によく合っている"), ("あかりはない", "あかり", "|あかりはない", "明かりはない"), ("ときのながれ", "とき", "ときの流れ", "時の流れ"),
        ("かいているはだ", "はだ", "かいているはだ", "かいている肌"), ("はしりっぱなし", "はしり", "|はしりっぱなし", "走りっぱなし"), ("だれそれ", "だれ", "だれそれ", "誰それ"),
        ("いちもくおか", "おか", "一目おか", "一目置か"), ("くいなよ", "くい", "|くいなよ", "食いなよ"), ("かしにゃあ", "しにゃあ", "かしにゃあ", "か死にゃあ"),
        ("みんなでてしま", "でて", "みんなでてしま", "みんな出てしま"), ("がふれあい", "ふれあい", "がふれあい$", "が触れ合い"),
        ("がてからもぎ", "て", "がてからもぎ", "が手からもぎ"), ("いつみても", "みて", "|いつみても", "いつ見ても"), ("のせやしり", "せ", "のせや尻", "の背や尻"),
        ("くろぐろと", "くろぐろ", "くろぐろと", "黒々と"), ("いいきもち", "きもち", "いい気もち", "いい気持ち"), ("のばんだ", "ばん", "のばんだ", "の番だ"),
        ("ぶるーちにしろ", "ぶるー", "blue地にしろ", "ブルー地に白"), ("きづかな", "きづか", "|きづかな", "気づかな"), ("ちっていく", "ちって", "|ちっていく", "散っていく"),
        ("じつりはだ", "は", "実利はだ", "実利派だ"), ("おなじくつ", "くつ", "おなじくつ", "同じ靴"), ("ざっくりあんだ", "あんだ", "ざっくりあんだ", "ざっくり編んだ"),
        ("おおやまあつぎ", "おおやま", "おおやま厚木", "大山厚木"), ("おってく", "おって", "|おってく", "追ってく"), ("おってこな", "おって", "|おってこな", "追ってこな"),
        ("おれたあとをみ", "あと", "折れたあとを見", "折れた跡を見"), ("ねらいさだめ", "さだめ", "狙いさだめ", "狙い定め"), ("みらーおり", "おり", "ミラーおり", "ミラー折り"),
        ("とめでぼくは", "め", "とめでぼくは", "と目でぼくは"), ("おかえりです", "おかえり", "|おかえりです", "お帰りです"), ("どだいとな", "どだい", "どだいとな", "土台とな"),
        ("みんとのは", "は", "ミントのは", "ミントの葉"), ("ほぼになるため", "ほぼ", "|ほぼになるため", "保母になるため"), ("したのちゅうしゃじょう", "した", "|したの駐車場", "下の駐車場"),
        ("だいあるがあって", "あって", "ダイアルがあって", "ダイアルが合って"), ("またをひらい", "また", "|またを開い", "股を開い"), ("ようでもたして", "たして", "用でもたして", "用でも足して"),
        ("あかるいひだ", "ひ", "明るいひだ", "明るい日だ"), ("かたてであいず", "かたて", "かた手で合図", "片手で合図"), ("でえらびと", "えらび", "でえらびと", "で選びと"),
        ("ばいできたの", "きた", "バイできたの", "バイで来たの"), ("ばんだわ", "ばん", "ばんだわ$", "番だわ"), ("はいえをでて", "いえ", "はいえを出て", "は家を出て"),
        ("みんかがてんざい", "みんか", "みんかが点在", "民家が点在"), ("はたけのあと", "あと", "畑のあと", "畑の跡"), ("たいぷわけ", "わけ", "タイプわけ", "タイプ分け"),
        ("ぱあーんと", "ぱあーん", "ぱアーンと", "パアーンと"), ("ぽっとあかい", "ぽっと", "ポットあかい", "ぽっと赤い"), ("けはい", "けはい", "けはい", "気配"),
        ("あのうた", "うた", "|あのうた", "あの歌"), ("よっていく", "よって", "|よっていく", "寄っていく"), ("になりわたり", "なりわたり", "になりわたり", "に鳴り渡り"),
        ("もはをつけている", "は", "もはをつけている", "も葉をつけている"), ("ふとしたをみる", "した", "ふとしたを見る", "ふと下を見る"), ("いるじぶんに", "じぶん", "いるじぶんに", "いる自分に"),
        ("まりはまっていた", "まって", "麻里はまっていた", "麻里は待っていた"), ("あってないわね", "あって", "|あってないわね", "会ってないわね"),
        ("しせんがあって", "あって", "視線があって", "視線が合って"),
        // 助詞が名詞の漢字に化けていた行(機械で拾った。いつ似なく/小川屋ナミ/富士屋筑波/知らせて起きたかった)
        ("いつになく", "になく", "いつ似なく", "いつになく"), ("おがわやなみ", "おがわ", "小川屋ナミ", "小川やナミ"), ("ふじやつくば", "ふじ", "富士屋筑波", "富士や筑波"),
        ("せておきたかった", "おき", "せて起きたかった", "せておきたかった"),
        // お湯をかき分ける が 書き分ける、もみあげを長く伸ばす が 延ばす、なりかけている が 成り掛けている
        ("おゆをかきわけ", "かきわけ", "お湯を書き分け", "お湯をかき分け"), ("をながくのばして", "のばして", "を長く延ばして", "を長く伸ばして"),
        ("となりかけてい", "なりかけ", "と成り掛けてい", "となりかけてい"),
        // ころんだ は 転んだ(かな の ころんだ が先頭で、転んだ が 3 番めにも無かった。小説の検査 4214)
        ("ころんだ", "ころんだ", "|ころんだ", "転んだ"),
        // 4214: 小説の検査 かな/カタカナの違い の一覧から(連用形の り が落ちる、ラテン文字が文の中に出る、かな のままのカタカナ語)
        ("がひかり", "ひかり", "が光$", "が光り"), ("とひかり", "ひかり", "と光$", "と光り"),
        // ぶるー は ブルー が先(4120 の指定は語だけだった)。文の中でも blue にしない(そらのぶるーがうつくしい が 空のblueが美しい)
        ("ぶるー", "ぶるー", "blue", "ブルー"), ("ぶるーちにしろ", "ぶるー", "ブルー地にしろ", "ブルー地に白"),
        // 線の意味の らいん(白い/引く/そのまま)。語だけの らいん は LINE が先のまま(3721 の指定)
        ("しろいらいん", "らいん", "白いLINE", "白いライン"), ("らいんがひいて", "らいん", "LINEが引いて", "ラインが引いて"),
        ("らいんをそのまま", "らいん", "LINEをそのまま", "ラインをそのまま"), ("からいんについた", "いん", "かLINEについた", "からインについた"),
        ("あいすういんな", "ういんな", "アイスウインな", "アイスウインナ"), ("ろーにいれ", "ろー", "rawに入れ", "ローに入れ"),
        ("なよっとね", "よっと", "なよっとね", "なヨットね"), ("につかうばんを", "ばん", "に使うばんを", "に使うバンを"), ("のおはなし", "おはなし", "のお話し$", "のお話"),
        // 4214: 作者が一度も使わない漢字を変換が出している箇所を機械で拾い、語として誤っているものだけ直す
        // (で擦ってね/委員で擦って/鼓修理/な猿の/は羅明/引奪った/洞よ/狼火と/絵やあっ/無償に/か藁の/と漕がない/を冠/に為りたい/が銅の)
        ("ですって", "ですって", "で擦って", "ですって"), ("いいんですって", "いいん", "委員ですって", "いいんですって"), ("こすり", "こすり", "鼓修理", "こすり"),
        ("なさるの", "なさる", "な猿の", "なさるの"), ("へはらみ", "はらみ", "へは羅明", "へはらみ"), ("ひったく", "ひったく", "引奪", "ひったく"),
        ("ほらよ", "ほら", "|洞よ", "ほらよ"), ("だったろうかと", "ろうか", "だった狼火と", "だったろうかと"), ("えやあっ", "えやあ", "絵やあっ", "えやあっ"),
        ("むしょうに", "むしょう", "無償に", "無性に"), ("くろいかわら", "かわら", "黒いか藁", "黒い瓦"), ("とこがない", "とこ", "と漕がない", "とこがない"),
        ("をかむり", "かむり", "を冠$", "をかむり"), ("ようになりた", "なりた", "ように為りた", "ようになりた"), ("がどうの", "どうの", "が銅の", "がどうの"),
        // だった+ろうか(推量)の ろうか が名詞(狼火/弄火/廊下/老化)になる
        ("だったろうか", "ろうか", "だった弄火", "だったろうか"), ("だったろうか", "ろうか", "だった狼火", "だったろうか"),
        ("だったろうか", "ろうか", "だった廊下", "だったろうか"), ("だったろうか", "ろうか", "だった老化", "だったろうか"),
        ("あつくてかなわない", "あつくて", "厚くて", "暑くて"), ("あつくてかなわない", "あつくて", "熱くて", "暑くて"),
        ("れんずのいっぽうがわれ", "いっぽう", "一報が破れ", "一方が割れ"), ("れんずのいっぽうがわれ", "いっぽう", "一報が割れ", "一方が割れ"),
        ("そのやまなみにきざまれ", "やまなみ", "その山南", "その山並み"), ("かんこうちからやま", "かんこうち", "光力山", "光地から山"),
        ("くだけてちり", "ちり", "砕けてチリ", "砕けて散り"), ("ふたつきのにゅういん", "ふたつき", "弐月", "ふた月"), ("さかりのしなの", "しなの", "しな乃", "信濃"),
        ("いまじぶんのいる", "いまじぶん", "今時分", "今自分"), ("かんなだわ", "かんな", "管な", "カンナ"), ("いやないおん", "いおん", "イオン", "異音"),
        // たいてい+できる は 副詞の たいてい(Excelでできることはたいていできる が 退廷できる。サ変名詞+できる の 1 語が強い。
        // 退廷できる は 2 番めに残る。たいていする は 退廷する のまま。3933、ユーザ指定)
        ("たいていでき", "たいていでき", "退廷でき", "たいていでき"),
        // 下の階層/下のフォルダ/上の階層(したのかいそう が したのかいそう=し+た+のか+いそう、うえのかいそう が 上野かいそう。
        // 文の頭の した は する の過去(かな)が安く、下 が負ける。3934、ユーザ指定)
        // 文の頭と、1つ/2つ の直後だけ(そうしたのかいそうでないのか のような文の途中は替えない)
        ("したのかいそう", "したのかいそう", "^したのかいそう", "下の階層"), ("つしたのかいそう", "つしたのかいそう", "つしたのかいそう", "つ下の階層"),
        ("したのふぉるだ", "したのふぉるだ", "^したのフォルダ", "下のフォルダ"),
        ("うえのかいそう", "うえのかいそう", "上野かいそう", "上の階層"),
        // 下の階段/上の階段(したのかいだん が したの会談、うえのかいだん が 上の会談。助詞が続くと 階段 が先頭だが 下 が かな の した。
        // 文の頭と、1つ/2つ の直後だけ。3937、ユーザ指定)
        ("したのかいだん", "したのかいだん", "^したの会談", "下の階段"), ("したのかいだん", "したのかいだん", "^したの階段", "下の階段"),
        ("つしたのかいだん", "つしたのかいだん", "つしたの会談", "つ下の階段"), ("つしたのかいだん", "つしたのかいだん", "つしたの階段", "つ下の階段"),
        ("うえのかいだん", "うえのかいだん", "上の会談", "上の階段"),
        // て形+くれる/あげる/いただく の ついで は 注いで(ついでくれます が 次いでくれます。副詞の 次いで に くれる は付かない。
        // 注ぐ(つぐ)の て形 が候補に無かった。3935、ユーザ指定)。後を継いでくれます は 継いで のまま(先頭が 次いで のときだけ替える)
        ("ついでくれ", "ついでくれ", "次いでくれ", "注いでくれ"), ("ついであげ", "ついであげ", "次いであげ", "注いであげ"),
        ("ついでいただ", "ついでいただ", "次いでいただ", "注いでいただ"),
        // オンザロック は 中黒なしのカタカナ → 中黒つき → ラテン文字 の順(ユーザ指定 3929)。語彙のカタカナは中黒つきを先に、
        // ラテン文字はカタカナの次に、という一般の並び(3677 ほか)と逆なので、この語だけ先頭を中黒なしに替え、2・3 番めは下の表で置く
        ("おんざろっく", "おんざろっく", "オン・ザ・ロック", "オンザロック"),
        // 利益出た+ぶん は 分(りえきでたぶんをかえす が 利益出た文を返す。後ろが を返す/を払う だと 文+を が強く 分 が負けた。
        // 出た+分 の組を一律に強めると テストに出た文を読む まで 分 になったので、利益 の言い回しだけ。3927、ユーザ指定)
        ("りえきでたぶん", "りえきでたぶん", "利益出た文", "利益出た分"),
        // 文の頭の よぶんだ/よぶんです は 余分(よぶんだよね が 呼ぶんだよね だった。呼ぶんだ は 2 番め。名前を呼ぶんだよね のように
        // 前に語があれば 呼ぶ のまま。ラティスの加点では を の後ろまで 余分 になった。3850、ユーザ指定)
        ("よぶんだ", "よぶんだ", "^呼ぶんだ", "余分だ"), ("よぶんです", "よぶんです", "^呼ぶんです", "余分です"),
        // はなっとく+です/でした/だ は は納得(放っとく は動詞の辞書形で、です/だ は付かない。はなっとくです が 放っとくです だった。
        // 数字の直後の 1は納得です。放っとくよ/放っとくね はそのまま。3851、ユーザ指定)
        ("はなっとくです", "はなっとくです", "^放っとくです", "は納得です"), ("はなっとくでし", "はなっとくでし", "^放っとくでし", "は納得でし"),
        ("はなっとくだ", "はなっとくだ", "^放っとくだ", "は納得だ"),
        // 文の頭の そうはさせ… は かな(そうはさせない/そうはさせまい が 走破させない/走破させまい だった。走破 にサ変の させる が
        // 付いた 1 語が安い。走破させる は 2 番めに残る。3852、ユーザ指定)
        ("そうはさせ", "そうはさせ", "^走破させ", "そうはさせ"),
        // 文の終わりの 〜はなんだい は 何だい(それはなんだい が それは何台 だった。何台 は 2 番め。何+だい の組の加点では
        // なんだいもある/くるまはなんだいありますか まで 何だい になった。3852、ユーザ指定)
        ("はなんだい", "はなんだい", "は何台$", "は何だい"),
        // 文の頭の あさって+助詞 は 明後日(あさっての が 漁っての、あさってから が 漁ってから だった。漁る は目的語が前に要るので、
        // 文の頭では 明後日。ごみをあさっては は頭が 漁って でないので変えない。あさっている/あさってみる は対象外。3863、ユーザ指定)
        ("あさっての", "あさっての", "^漁っての", "明後日の"), ("あさっては", "あさっては", "^漁っては", "明後日は"), ("あさってから", "あさってから", "^漁ってから", "明後日から"), ("あさってに", "あさってに", "^漁ってに", "明後日に"), ("あさってが", "あさってが", "^漁ってが", "明後日が"), ("あさっても", "あさっても", "^漁っても", "明後日も"), ("あさってで", "あさってで", "^漁ってで", "明後日で"), ("あさってだ", "あさってだ", "^漁ってだ", "明後日だ"), ("あさってです", "あさってです", "^漁ってです", "明後日です"),
        // かといって は かと言って(かと行って が先頭だった)。またのきかい は またの機会(またの機械 が先頭だった)。3865、ユーザ指定
        // 文の頭の あしたから は 明日から(かなの あした→から の連接が 明日→から より 61 安く、あしたからいく が あしたから行く だった。
        // きょうから は 今日から が出ている。3867、ユーザ指定。当時「組の加点が辺の点数に届かない」と見たのは、加点を
        // 別の表(助詞をまたぐ連語の表)に書いていた私の間違いで、組の加点の仕組みは正常(3875 で判明))
        ("あしたから", "あしたから", "^あしたから", "明日から"),
        // 文の中の ほうすい は 放水(そとからほうすい が 外から豊水、外から放水 の順だった。語 LM では 豊水 が 放水 より 182 安い。
        // 1 語だけの ほうすい は辞書の順で 放水 が先頭。3870、ユーザ指定)
        // 文末の なの は断定+の でかな(10+ねんなの が 年ナノ だった。ナノ は単位の前に付く語で、文末には立たない。
        // ナノメートル/ナノです は末尾でないので変えない。3872、ユーザ指定)
        ("なの", "なの", "ナノ$", "なの"),
        // 梨の 豊水 は戻す(ほうすいのなし)
        ("ほうすい", "ほうすい", "豊水", "放水"), ("ほうすいのなし", "ほうすいのなし", "放水のなし", "豊水のなし"),
        // 文の中でも 振袖/留袖(送り仮名なし)を先に(ふりそでをきる が 振り袖を着る だった。ユーザ指定 3879)
        ("ふりそで", "ふりそで", "振り袖", "振袖"), ("とめそで", "とめそで", "留め袖", "留袖"),
        // 文の中でも 厄祓い を先に(やくばらいにいく が 厄払いに行く。ユーザ指定 3896)
        ("やくばらい", "やくばらい", "厄払い", "厄祓い"),
        // 〜の念 の前の語(いけいのねん が 異形の念、こうかいのねん が 公開の念 になる。念 と結び付くのは気持ちの語。ユーザ指定 3899)
        ("いけいのねん", "いけいのねん", "異形の念", "畏敬の念"), ("こうかいのねん", "こうかいのねん", "公開の念", "後悔の念"),
        ("けいいのねん", "けいいのねん", "経緯の念", "敬意の念"), ("ふしんのねん", "ふしんのねん", "不振の念", "不信の念"),
        ("けいぼのねん", "けいぼのねん", "継母の念", "敬慕の念"),
        // 気も+する(きもする が 肝する、胆する で 気もする が無かった。断片でよく打つ。ユーザ指定 3902)。肝+する の 2 語が 気+も+する の
        // 3 語より安い。連語表に 気+も+する を足すと、する は表記の頭が空なので 気 の後ろの語すべてに加点が掛かり、
        // ゆうきがある が 言う気がある、くうきを が 食う気を になった。肝吸い/肝試し/肝を冷やす は 肝す・肝し を含まないので変わらない
        // 肝 は語の頭だけ(鮟肝します が 鮟気もします になった。3903)
        ("きもす", "きもす", "|肝す", "気もす"), ("きもし", "きもし", "|肝し", "気もし"), ("きもせ", "きもせ", "|肝せ", "気もせ"),
        // 暗記も+する(あんきもします が アン肝します で 暗記もします が無かった。鮟肝+する はまず言わない。ユーザ指定 3903)
        ("あんきもす", "あんきもす", "鮟肝す", "暗記もす"), ("あんきもし", "あんきもし", "鮟肝し", "暗記もし"),
        ("あんきもせ", "あんきもせ", "鮟肝せ", "暗記もせ"),
        // 気は+する/しない/します(きはする が 木はする だった。木はしっかり 等を巻き込まないよう形を限る)
        ("きはする", "きはする", "木はする", "気はする"), ("きはしな", "きはしな", "木はしな", "気はしな"), ("きはしま", "きはしま", "木はしま", "気はしま"),
        // 念のため(ねんのため が 年のため だった。ユーザ指定 3899)。語の頭の 年 だけ(| の説明は適用箇所)。misc に 念のため を 1 語で
        // 登録すると さんねんのため が 三念のため に、念+の の組の加点は まいねんのこと が 毎念のこと になったので、ここで扱う
        ("ねんのため", "ねんのため", "|年のため", "念のため"),
        // でもねんのため は でも寝んのため(寝る の ん 形)が先頭だった
        ("ねんのため", "ねんのため", "寝んのため", "念のため"),
        // 年号の 天明 は戻す(てんめい の先頭を 店名 にしたので、天明の飢饉/天明年間/天明時代/天明3年 が 店名〜 になる。ユーザ指定 3898 の手当て)
        ("てんめいのききん", "てんめい", "店名", "天明"), ("てんめいのだいききん", "てんめい", "店名", "天明"), ("てんめいねんかん", "てんめい", "店名", "天明"),
        ("てんめいじだい", "てんめい", "店名", "天明"), ("てんめいがんねん", "てんめい", "店名", "天明"),
        // 天明は 9 年まで。数字を数字キーで打つと てんめい だけの変換になるので、ここでは扱えない(2 番めの 天明 を選ぶ)
        ("てんめいにねん", "てんめい", "店名", "天明"), ("てんめいさんねん", "てんめい", "店名", "天明"), ("てんめいよねん", "てんめい", "店名", "天明"), ("てんめいごねん", "てんめい", "店名", "天明"),
        ("てんめいろくねん", "てんめい", "店名", "天明"), ("てんめいしちねん", "てんめい", "店名", "天明"), ("てんめいななねん", "てんめい", "店名", "天明"), ("てんめいはちねん", "てんめい", "店名", "天明"),
        // いきたくなる は 行きたくなる(みんながいきたくなる が みんなが生きたくなる だった。いきたい は seed で 行きたい が先頭。ユーザ指定 3881)
        ("いきたくな", "いきたくな", "生きたくな", "行きたくな"),
        // 文の頭の よんだり は 読んだり、本を〜 も(友達を呼んだり はそのまま。ユーザ指定 3883)
        ("よんだり", "よんだり", "^呼んだり", "読んだり"), ("ほんをよんだり", "ほんをよんだり", "本を呼んだり", "本を読んだり"),
        // 切る の直後の はさみ は道具(かみをきるはさみ が 髪を切る挟み だった。ユーザ指定 3883)
        ("きるはさみ", "きるはさみ", "切る挟み", "切るハサミ"),
        // 人数の直後の いた はかな(さんにんいた が 3人板。板 を下げると 3人居た が先頭で、かなの 3人いた が無かった。ユーザ指定 3885)
        ("にんいた", "にんいた", "人居た", "人いた"), ("にんいた", "にんいた", "人板", "人いた"),
        // ごにん/じゅうにん/よにん は 誤認/住人/よ任意 が先に立つ(ごにんいた が 誤認板、じゅうにんいた が 住人いた、よにんいた が よ任意た。
        // 後ろに いた/いる が続くときは人数。ユーザ指定 3887)
        ("ごにんいた", "ごにんいた", "誤認板", "5人いた"), ("ごにんいた", "ごにんいた", "誤認いた", "5人いた"),
        ("ごにんいる", "ごにんいる", "誤認居る", "5人いる"), ("ごにんいる", "ごにんいる", "誤認いる", "5人いる"),
        ("じゅうにんいた", "じゅうにんいた", "住人いた", "10人いた"), ("じゅうにんいる", "じゅうにんいる", "住人居る", "10人いる"),
        ("じゅうにんいる", "じゅうにんいる", "住人いる", "10人いる"),
        ("よにんいた", "よにんいた", "よ任意た", "4人いた"),
        // 板の間(いたのまにすわる が いたの間に座る だった。3887)
        ("いたのま", "いたのま", "^いたの間", "板の間"),
        ("かといって", "かといって", "かと行って", "かと言って"), ("またのきかい", "またのきかい", "またの機械", "またの機会"),
        // 体や気持ちの具合が すぐれない はかな(文の途中でも。きょうはたいちょうがすぐれない。文の頭の並びは
        // leadingSurfaceOrdersByReadingPrefix で 3 つ並べる。3864、ユーザ指定)
        ("たいちょうがすぐれ", "たいちょうがすぐれ", "体調が優れ", "体調がすぐれ"), ("きぶんがすぐれ", "きぶんがすぐれ", "気分が優れ", "気分がすぐれ"),
        ("かおいろがすぐれ", "かおいろがすぐれ", "顔色が優れ", "顔色がすぐれ"), ("けんこうがすぐれ", "けんこうがすぐれ", "健康が優れ", "健康がすぐれ"),
        ("きげんがすぐれ", "きげんがすぐれ", "機嫌が優れ", "機嫌がすぐれ"), ("ぐあいがすぐれ", "ぐあいがすぐれ", "具合が優れ", "具合がすぐれ"),
        // 似る は状態の動詞で、勧める・命じる言い方には付かない(にるといいよ が 似るといいよ。煮る が先。3819、ユーザ指定)
        ("にるといい", "にるといい", "似るといい", "煮るといい"), ("にればいい", "にればいい", "似ればいい", "煮ればいい"),
        ("にたらいい", "にたらいい", "似たらいい", "煮たらいい"), ("になさい", "になさい", "似なさい", "煮なさい"),
        ("にるとよい", "にるとよい", "似るとよい", "煮るとよい"), ("にるほうがいい", "にるほうがいい", "似るほうがいい", "煮るほうがいい"),
        // なんでしたっけ/なんでしたか は 何 を先頭に(かなの なんでした が 1 語で安く立ち、何でしたっけ が候補に出なかった。
        // かなの形は 2 番め、ナンでしたっけ を 3 番め(contextCuedThirdCandidates)。なんでしたら(よろしければ)はかなのまま。3823、ユーザ指定)
        ("なんでしたっけ", "なんでしたっけ", "なんでしたっけ", "何でしたっけ"), ("なんでしたか", "なんでしたか", "なんでしたか", "何でしたか"),
        // よく似ている(欲+にている だった。3819)
        ("よくにている", "よくにている", "欲にている", "よく似ている"), ("よくにてる", "よくにてる", "欲にてる", "よく似てる"),
        // を+よく+にて… は 煮る(人参をよく煮ている。似る は を を取らない。上の差し替えの後に当てる。3820)
        ("をよくにてい", "をよくにてい", "似てい", "煮てい"), ("をよくにてる", "をよくにてる", "似てる", "煮てる"),
        // 押す+場所(雄+場所 だった。3819、ユーザ指定)
        ("おすばしょ", "おすばしょ", "雄場所", "押す場所"),
        // 先代+の+社長/当主 ほか(せんだい を 仙台 先頭にした副作用で 仙台の社長 だった。3817)
        ("せんだいのしゃちょう", "せんだい", "仙台", "先代"), ("せんだいのとうしゅ", "せんだい", "仙台", "先代"),
        ("せんだいのかいちょう", "せんだい", "仙台", "先代"), ("せんだいのいえもと", "せんだい", "仙台", "先代"),
        ("せんだいのおかみ", "せんだい", "仙台", "先代"), ("せんだいのしゅじん", "せんだい", "仙台", "先代"),
        ("せんだいからの", "せんだい", "仙台から", "先代から"), ("せんだいがきずいた", "せんだい", "仙台", "先代"),
        // 面積の話は 最小(面積・生産量最小 が 生産量+最少。生産量だけなら 最少 のまま。3812、ユーザ指摘)
        ("めんせき", "さいしょう", "最少", "最小"),
        // 一括検査 3801 の確認表の [直す](3804、ユーザ判定)。前後の語が決め手になる同音語と、区切りが崩れていた句
        ("こうちをたがや", "こうち", "高地", "耕地"),
        ("つけこむ", "かひ", "可否", "果皮"), ("るもんたーじゅ", "かひ", "可否", "果皮"), ("かにくかひ", "かひしゅくき", "か脾腫茎", "果皮種茎"),
        ("びんを", "ふる", "降る", "振る"),
        ("まっしろなきじ", "きじ", "記事", "生地"),
        ("こなじょうのほうし", "ほうし", "奉仕", "胞子"),
        ("かび", "きんは", "金は", "菌は"),
        ("さわやかなしゅしつ", "たんれい", "端麗", "淡麗"),
        ("ねずのみ", "ねずのみ", "寝ずの実", "杜松の実"),
        ("げんりょうとなるにゅうしゅ", "にゅうしゅ", "入手", "乳種"),
        ("そうしゅん", "しょとう", "初等", "初冬"), ("しょとうからしんねん", "しょとう", "諸島", "初冬"), ("しょとうからしんねん", "しんねん", "信念", "新年"),
        ("かつれつ", "こうしないし", "抗しないし", "仔牛ないし"), ("かつれつ", "こうしないしは", "こうしないしは", "仔牛ないしは"),
        ("ぱぷりか", "こうし", "行使", "仔牛"), ("こうしすねにく", "こうしすね", "こうしスネ", "仔牛すね"),
        ("たいようからのしょうしゃ", "しょうしゃ", "勝者", "照射"),
        ("きょうかいをさだめ", "きょうかい", "教会", "境界"),
        ("ぶんめいをはんえい", "はんえい", "反映", "繁栄"),
        ("ちほうでのこしょう", "こしょう", "故障", "呼称"),
        ("ていきてきにほしゅ", "ほしゅ", "保守", "補酒"),
        ("だんじょうにつみあげ", "だんじょう", "壇上", "段状"),
        ("ざんとうぶんや", "ざんとうぶんや", "残党分野", "残糖分や"),
        ("たいがいにはいしゅつ", "たいがい", "たい街", "体外"),
        ("ひきのばすせいほう", "せいほう", "西方", "製法"),
        ("こぶじょうのかたまり", "こぶじょう", "鼓舞上", "こぶ状"),
        ("ついたぼうで", "ついたぼう", "つい多忙", "ついた棒"),
        ("かじつをおかし", "おかし", "お菓子", "侵し"),
        ("なんぶとされ", "なんぶとされ", "何部賭され", "南部とされ"),
        ("さゆうとうがん", "さゆうとうがん", "左右東岸", "左右と右岸"),
        ("かじつこうやさん", "かじつこうやさん", "果実高野山", "果実香や酸"),
        ("かこうとそうかいなあじ", "かこうとそうかいなあじ", "加工賭そうか否味", "花香と爽快な味"),
        ("どじょうにもつよい", "どじょうにもつよい", "土壌荷物よい", "土壌にも強い"),
        ("つかむような", "つかむよう", "塚無用", "掴むよう"), ("かめるような", "かめるよう", "カメルよう", "噛めるよう"),
        ("していぎむはなし", "していぎむはなし", "指定義務話", "指定義務は無し"),
        ("みやみずはなだ", "みやみずはなだ", "宮水花田", "宮水は灘"),
        ("じょうぞうしゅるいにはせいしゅ", "にはせいしゅ", "に派生種", "には清酒"),
        ("みなみはたん", "みなみはたん", "南破綻", "南はタン"),
        ("きゃべつにはむ", "にはむ", "には無", "にハム"),
        ("におけるはぶ", "はぶ", "は部", "ハブ"),
        ("くしのはさん", "くしのはさん", "駆使のは酸", "クシノは酸"),
        ("なすのすらいす", "なす", "成す", "ナス"),
        ("ぱくちーやしょうが", "やしょうが", "弥正が", "やショウガ"),
        ("きれのよいさん", "きれのよいさん", "斬れのよ遺産", "キレのよい酸"),
        ("きなのきのかわ", "きなのきのかわ", "希なの紀ノ川", "キナの木の皮"),
        ("ちゃのはやくきから", "ちゃのはやくきから", "茶のは訳記から", "チャの葉や茎から"),
        ("ちーずのぱい", "ぱい", "牌", "パイ"),
        ("をようします", "どうろ", "道路", "ドウロ"), ("どうろをようします", "ようします", "要します", "擁します"), ("がいとうするわいん", "どうろ", "道路", "ドウロ"),
        ("さいとうにいち", "さいとう", "さいとう", "最東"), ("さいとうのちほう", "さいとう", "さいとう", "最東"), ("どいつさいとう", "さいとう", "斎藤", "最東"),
        ("えいこくのさいなん", "さいなん", "災難", "最南"), ("さいなんはまるごー", "さいなん", "災難", "最南"),
        ("しろっぽい", "しろ", "城っぽい", "白っぽい"),
        ("ぜんぶどうひんしゅ", "ぜんぶどう", "前ぶどう", "全ぶどう"),
        ("かつぬまちょうない", "ちょうない", "町ない", "町内"),
        ("あまみあるこーる", "あまみ", "奄美", "甘み"),
        ("かぶなんぶのいりえ", "かぶなんぶ", "株南部", "下部南部"),
        ("かいそううみのかおり", "かいそう", "階層", "海藻"),
        ("きってぜんさい", "きってぜんさい", "切手前妻", "切って前菜"),
        ("をふくんだ", "ふくんだ", "吹くんだ", "含んだ"),
        ("つかいかため", "つかいかため", "遣い方目", "使い固め"),
        ("ただしいないようです", "ないよう", "ないよう", "内容"),
        ("がなされ", "なされ", "為され", "なされ"),
        ("おさえておきたい", "おさえて", "抑えて", "押さえて"),
        ("したのち", "したのち", "したの地", "したのち"),
        ("ごなのか", "ごなのか", "語名のか", "語なのか"),
        ("のしやすさ", "のしやすさ", "伸しやすさ", "のしやすさ"),
        ("ひとごこちはながの", "ひとごこち", "人心地", "ひとごこち"),
        ("たるやたんく", "たるや", "樽屋", "樽や"),
        ("ぼなるだしゅや", "しゅや", "主夜", "種や"),
        ("いちばんちゃです", "いちばんちゃです", "1番チャデス", "一番茶です"),
        ("かっしょくはぶらんです", "ぶらんです", "ブランデス", "Brunです"),
        ("りょうりにかすれ", "かすれ", "掠れ", "Cassoulet"),
        ("りーすりんぐとうから", "とうから", "党から", "等から"),
        ("はたのかてごりー", "はたの", "はたの", "は他の"),
        ("せいいくにてきす", "にてきす", "にて記す", "に適す"),
        ("にあるぴこで", "にあるぴこ", "にアルピコ", "にあるピコ"),
        ("とすかーなたいこう", "たいこう", "対抗", "大公"),
        ("それぞれのこうはい", "こうはい", "後輩", "交配"),
        ("からちかく", "ちかく", "ちかく", "近く"),
        ("がめいぶつの", "がめいぶつ", "^Gamay物", "が名物"), ("がめいしょうに", "がめいしょう", "^Gamay省", "が名称"),
        ("あわもちをよくし", "よくし", "抑止", "良くし"),
        // 〜に+とみ で終わる句は 富み(変化に富み/芳香性に非常に富み。富 で止まっていた。に の後ろは動詞。ユーザ指定 3806)。
        // 富む の連用形 富み は格子に立たない(名詞 富 と同じ読みの連用形は作らない)ので、末尾だけ差し替える
        ("にとみ", "にとみ", "に富$", "に富み"),
        // 数字+年にかけて(1968年にかけて が 年に欠けて/年に掛けて。3806)
        ("ねんにかけて", "ねんにかけて", "年に欠けて", "年にかけて"), ("ねんにかけて", "ねんにかけて", "年に掛けて", "年にかけて"),
        ("きたがめどっく", "きたが", "^来たが", "北が"), ("きたがららんど", "きたが", "^来たが", "北が"), ("せんたくしはきたから", "きたから", "来たから", "北から"),
        ("しっとりしあがる", "しあがる", "し上がる", "仕上がる"),
        ("はじめのとしは", "とし", "都市", "年"),
        ("みずからがいったいを", "いったい", "一体", "一帯"),
        ("しょうちくのめいしょう", "しょうちく", "松竹", "小地区"),
        ("りょうしゅうにまたがる", "りょうしゅう", "領収", "両州"),
        ("わらがまいてある", "まいてある", "まいてある", "巻いてある"),
        ("ゔぁっはうにならって", "ならって", "習って", "倣って"),
        ("ゔぁれーとよんでいる", "よんでいる", "読んでいる", "呼んでいる"),
        ("しゅうとみらのはこうぎょう", "こうぎょう", "興行", "工業"),
        ("ぴーくのさんちのはたけ", "さんち", "産地", "山地"),
        ("つぎきしてしんしょく", "しんしょく", "侵蝕", "新植"), ("つぎきしてしんしょく", "しんしょく", "侵食", "新植"),
        ("せんようのほぞんし", "ほぞんし", "保存し", "保存紙"),
        ("おゆをかけて", "かけて", "欠けて", "かけて"), ("ねってひきのば", "ひきのば", "引き延ば", "引き伸ば"),
        ("ゔぇねとしゅうさん", "しゅうさん", "蓚酸", "州産"),
        ("がりあじん", "がりあじん", "ガリアジン", "ガリア人"),
        ("たんしょくであることがおおい", "たんしょく", "単色", "淡色"),
        ("しゅにちかいことがはんめい", "しゅに", "^酒に", "種に"),
        ("ざくせんさん", "ざくせんさん", "ザクセンさん", "ザクセン産"),
        ("せきしゅつ", "しゅせき", "首席", "酒石"), ("せきしゅつ", "しゅせき", "主席", "酒石"), ("せきしゅつ", "しゅせき", "酒席", "酒石"),
        ("ふなづみ", "せんめい", "鮮明", "船名"), ("ふなづみ", "せんめい", "宣明", "船名"),
        ("とくゆうな", "ほうこう", "方向", "芳香"),
        // しようがない の活用形(しようがなかった/しようがなく)。misc の登録語 しようがない は終止形だけ先頭になり、活用形は
        // 使用+が+なかった が先頭だった(ユーザ指定 3801)。使用がなかった は 2 番め
        ("しようがなか", "しようがなか", "使用がなか", "しようがなか"), ("しようがなく", "しようがなく", "使用がなく", "しようがなく"),
        ("かじゅう", "かひ", "可否", "果皮"), ("かじゅう", "かひ", "歌碑", "果皮"),
        // 北から+冷たい(風/空気)。来たから+冷たい はまれ(きたからつめたいかぜ が 来たから冷たい風 だった。ユーザ報告 3697)。
        // かぜ だけ(台風が来たから風が強い)は手掛かりにしない。の が続く形(来たからの)は連文節の規則(3697)で直る
        ("きたからつめたい", "きたから", "来たから", "北から"),
        // learningBOX 検査 3697 の確認表の [直す](3715)。展葉は英語で Leaf growth/Feuillaison(転用)、磁器で有名なマイセン(時期)、
        // マラリアに効用(紅葉)、耐病性が高いぶどう種(葡萄酒)、型に入れホエイ(方)、華吹雪は青森県(花吹雪)、商人によって交易(承認)、
        // ジュニパー/穀類 の ジン(陣)、酵母によって代謝(公募)、Bouchage は打栓(出せん)、内陸ほど暑く(厚く)、海流の寒流(環流)、
        // 黒海と接する東部(頭部)、pH の中性(中世)、越冬できる厳寒(玄関)、品種の改植(会食)、麦芽の糖化(投下)、人気が広まり(任期)、
        // ルーマニアと接する北(来た)
        ("りーふぐろーす", "てんよう", "転用", "展葉"), ("ふいえぞん", "てんよう", "転用", "展葉"),
        ("まいせん", "じきでゆうめい", "時期", "磁器"),
        ("まらりあ", "こうよう", "紅葉", "効用"),
        ("たいびょう", "ぶどうしゅ", "葡萄酒", "ぶどう種"),
        ("ほえい", "かたにいれ", "方に入れ", "型に入れ"),
        ("はなふぶきはあおもりけん", "はなふぶき", "花吹雪", "華吹雪"),
        ("こうえきされ", "しょうにん", "承認", "商人"),
        ("じゅにぱー", "じん", "陣", "ジン"), ("こくるい", "じん", "陣", "ジン"),
        ("たいしゃされ", "こうぼ", "公募", "酵母"),
        ("ぶしゃーじゅ", "だせん", "出せん", "打栓"),
        ("ないりくにはいるほど", "あつく", "厚く", "暑く"),
        ("かいりゅう", "かんりゅう", "環流", "寒流"),
        ("こっかい", "とうぶ", "頭部", "東部"),
        ("ぴーえいち", "ちゅうせい", "中世", "中性"), ("あるかり", "ちゅうせい", "中世", "中性"),
        ("えっとう", "げんかん", "玄関", "厳寒"),
        ("ひんしゅ", "かいしょく", "会食", "改植"),
        ("ばくが", "とうか", "投下", "糖化"),
        ("にんきはせかいじゅうにひろま", "にんき", "任期", "人気"),
        ("せっする", "きたが", "^来たが", "北が"),
        // 最東(さいとう)は 最+東 に割れ、人名 斎藤 に 6000 近く負ける(組の加点では届かない)。位置/産地 が続くときだけ。
        // 豪州ワイン: 江州(令制国の別称、compenser の curated 1500)が強い
        ("さいとうにいちし", "さいとう", "斎藤", "最東"), ("さいとうにいちし", "さいとう", "債等", "最東"),
        ("さいとうのさんち", "さいとう", "斎藤", "最東"), ("さいとうのさんち", "さいとう", "さいとう", "最東"),
        ("ごうしゅうわいん", "ごうしゅう", "江州", "豪州"),
        // カテキンやタンニン(勝て金)、麦芽や酵素剤(夜行素材)、殺菌や清掃(痩せいそう)。読みの区切りごと違うので組の加点が届かない
        ("たんにん", "かてきん", "勝て金", "カテキン"),
        ("ばくが", "やこうそざい", "夜行素材", "や酵素剤"),
        ("さっきん", "やせいそう", "痩せいそう", "や清掃"),
        // 生育に適し(敵視)、赤湯町(待ち。町名の後ろの 待ち)
        ("せいいくにてきし", "てきし", "敵視", "適し"),
        ("あかゆまち", "あかゆまち", "赤湯待ち", "赤湯町"),
        // 地方にある都市(とし。ある+都市 の組にすると ある年 が ある都市 になる)、しっかりと付き(月)
        ("ちほうにあるとし", "あるとし", "あるとし", "ある都市"),
        ("しっかりとつき", "しっかりとつき", "しっかりと月", "しっかりと付き"),
        // learningBOX 検査 3697 の確認表の 4 回めの回答の [直す](3773、2026-11-12)。教材の専門語が一般語の同音語に負ける行を、
        // 前後の読みを手掛かりに差し替える(手掛かりは狭く。定期的に保守を行なう のような一般の文と区別できない行は入れていない)
        // 栽培: 新梢(心象/心証/神将)・短梢(単勝)・長梢(嘲笑)・主幹(主管/主観)は、固定/伸ばす/剪定/針金 などが続くとき
        ("しんしょうのこてい", "しんしょう", "心象", "新梢"), ("しんしょうのこてい", "しんしょう", "心証", "新梢"), ("しんしょうをのばし", "しんしょう", "心象", "新梢"),
        ("しんしょうをはりがね", "しんしょう", "心象", "新梢"), ("ことしのしんしょう", "しんしょう", "心象", "新梢"), ("しんしょうやぼうのかんり", "しんしょうやぼう", "心象野望", "新梢や房"),
        ("しんしょうがかじょうにのび", "しんしょう", "心証", "新梢"), ("しんしょうがかじょうにのび", "しんしょう", "心象", "新梢"), ("しんしょうはことし", "しんしょう", "心象", "新梢"),
        ("しんしょうはことし", "しんしょう", "神将", "新梢"), ("はりがねやぼうにこてい", "やぼう", "野望", "や棒"), ("たんしょうにせんてい", "たんしょう", "単勝", "短梢"),
        ("たんしょうをすう", "たんしょう", "単勝", "短梢"), ("ちょうしょうをとり", "ちょうしょうをと", "嘲笑を取", "長梢をと"), ("しゅかんからさゆうにえだ", "しゅかん", "主管", "主幹"),
        ("しゅかんじょうぶ", "しゅかん", "主管", "主幹"), ("しゅかんにちかいじゅうじつしたえだ", "しゅかん", "主観", "主幹"), ("たんしょうをすうぽんのこし", "すうぽんのこし", "数歩んの腰", "数本残し"),
        // 原水(元帥)・溶解(妖怪)・口中(校注)・果粒(下流)・果房(果帽)・清澄(成長)・補酒(保守)・貴腐(寄付)・蒸きょう(状況)・雹(表)・酵母(公募)・過熟(家塾)・酸化(参加)
        ("げんすいがちかすい", "げんすい", "元帥", "原水"), ("げんすいをこんわ", "げんすい", "元帥", "原水"), ("ようかいがひかくてきすくないげんすい", "げんすい", "元帥", "原水"),
        ("むきえんるいのようかい", "ようかい", "妖怪", "溶解"), ("こうちゅうにのこる", "こうちゅう", "校注", "口中"), ("こうちゅうにのこる", "こうちゅう", "鋼中", "口中"),
        ("かりゅうのおおきさ", "かりゅう", "下流", "果粒"), ("かりゅうのひょうひ", "かりゅう", "下流", "果粒"), ("かりゅうのみいらか", "かりゅう", "下流", "果粒"),
        ("ぶどうのかりゅう", "かりゅう", "下流", "果粒"), ("こさやかりゅう", "やかりゅう", "屋嘉流", "や果粒"), ("かぼうにつくかりゅう", "かぼうにつくかりゅう", "果帽に就くか竜", "果房につく果粒"),
        ("かぼうにはいいろのかび", "かぼう", "果帽", "果房"), ("かびがしょうじ", "しょうじ", "が商事", "が生じ"), ("かびをしょうじ", "しょうじ", "を商事", "を生じ"),
        ("せいちょうはこらーじゅ", "せいちょうはこらーじゅ", "成長はコラージュ", "清澄はCollage"), ("ふぃにんぐはせいちょう", "せいちょう", "成長", "清澄"), ("せいちょうにしようされ", "せいちょう", "成長", "清澄"),
        ("ういやーじゅはほしゅ", "ほしゅ", "保守", "補酒"), ("せいかいはほしゅです", "ほしゅ", "保守", "補酒"), ("きふやたるこう", "きふ", "寄付", "貴腐"),
        ("きふきんをしょうじ", "きふきん", "寄付金", "貴腐菌"), ("きふきんであるぼとりてぃす", "きふきん", "寄付金", "貴腐菌"), ("じょうきょうはげんりょうまい", "じょうきょう", "状況", "蒸きょう"),
        ("ひょうによるひがい", "ひょう", "表", "雹"), ("ひょうのひがい", "ひょう", "表", "雹"), ("こうぼがせいせいするかおり", "こうぼ", "公募", "酵母"),
        ("でんとうてきなこうぼ", "こうぼ", "公募", "酵母"), ("ごとうはいずれも", "ごとう", "後藤", "誤答"), ("かじゅくまたはきふ", "かじゅく", "家塾", "過熟"),
        ("かじゅくによるあまくち", "かじゅく", "家塾", "過熟"), ("さんかじゅくせい", "さんか", "参加", "酸化"), ("もれやさんかのおそれ", "さんか", "参加", "酸化"),
        ("じゅうぶんにさんかさせ", "さんか", "参加", "酸化"),
        // 樹/木(気)・滓(おり/折/オリゴ)
        ("きがこし", "きがこし", "気が枯死", "樹が枯死"), ("きをこし", "きをこし", "気を枯死", "樹を枯死"), ("きのきずからかんせん", "きのきず", "気の傷", "樹の傷"),
        ("きのせいちょうをうながす", "きのせいちょう", "気のせい長", "樹の成長"), ("きかんにきのせいぶん", "きのせいぶん", "気のせい分", "木の成分"), ("しちゅうにきをからませ", "きをからませ", "気を絡ませ", "木を絡ませ"),
        ("きにつるをからませ", "きにつる", "気に鶴", "木につる"), ("しらーずのきがげんそん", "きがげんそん", "木が現存", "樹が現存"), ("はっせいしたおりを", "おりを", "したおりを", "した滓を"),
        ("ちんでんしたおりを", "おりを", "したおりを", "した滓を"), ("しょうじるおりをちんでん", "おりを", "生じるおりを", "生じる滓を"), ("おりをびんくちにあつめる", "おりを", "^おりを", "滓を"),
        ("おりのかくはん", "おりのかくはん", "おりの各藩", "滓の撹拌"), ("おりとははたらきおえたこうぼ", "おりとは", "^おりとは", "滓とは"), ("こうぼのしがい", "しがい", "市街", "死骸"),
        ("おりからうまみ", "おりから", "折から", "滓から"), ("おりからのうまみ", "おりから", "折から", "滓から"), ("たるのなかのおりをかくはん", "おりを", "の折を", "の滓を"),
        ("おりごとこおらせ", "おりごと", "オリゴと", "滓ごと"), ("こおらせばっせんし", "ばっせんし", "抜栓市", "抜栓し"),
        // 料理・醸造・地理のその他(確認表 4 回めの回答)
        ("しちょうそんめい", "しちょうそん", "視聴村", "市町村"), ("とにこんだ", "にこんだ", "2個んだ", "煮込んだ"), ("などでにこんだ", "にこんだ", "2個んだ", "煮込んだ"),
        ("くりーむにこみりょうり", "にこみ", "煮込料理", "煮込み料理"), ("しろわいんむしに", "むしに", "蒸しに", "蒸し煮"), ("しろわいんむしに", "むしに", "蒸し二", "蒸し煮"),
        ("こうがんさよう", "こうがん", "高岩", "抗ガン"), ("さしきのさいにねがで", "さしきのさいにね", "さ式の際に値", "挿し木の際に根"), ("おおうのはげんきん", "げんきん", "現金", "厳禁"),
        ("おおうのはげんきん", "おおう", "おおうのは", "覆うのは"), ("でぶーるまんはほうが", "ほうが", "はほうが", "は萌芽"), ("ばっどばーすとはほうが", "ほうが", "はほうが", "は萌芽"),
        ("たんれいでそふと", "たんれい", "端麗", "淡麗"), ("たんれいでおだやかなうまみ", "たんれい", "端麗", "淡麗"), ("そふとなのみくち", "なのみくち", "ソフト名飲み口", "ソフトな飲み口"),
        ("せいかいはてんようです", "てんよう", "転用", "展葉"), ("せいかいはしょうちくです", "しょうちく", "松竹", "小地区"), ("にっしょうのすくなかったとし", "とし", "都市", "年"),
        ("とくちょうてきなとし", "とし", "都市", "年"), ("かんそうしてあつい", "あつい", "厚い", "暑い"), ("くちにふくんだ", "ふくんだ", "吹くんだ", "含んだ"),
        ("えきたいをてんかし", "てんか", "転化", "添加"), ("ちをはうような", "ちをはう", "血を這う", "地を這う"), ("せっしょくをふやし", "ふやし", "不夜し", "増やし"),
        ("しゅうりょうはおおめ", "おおめ", "大眼", "多め"), ("ふぃろきせらのがいがなく", "がいがなく", "街が無く", "害がなく"), ("きびしいさむさ", "さむさ", "サムさ", "寒さ"),
        ("しだいにしじをえて", "しじ", "指示", "支持"), ("ほぞんりょうのらべる", "ほぞんりょう", "保存量", "保存料"), ("うまみやしおあじ", "うまみやしおあじ", "馬宮塩味", "旨味や塩味"),
        ("さんちやしゅんも", "しゅんもちゅうし", "駿も中止", "旬も注視"), ("どうこくさいほくとうぶ", "どうこくさい", "同国際", "同国最"), ("とうどのたかいかじゅう", "かじゅう", "か中", "果汁"),
        ("だせんはぶしゃーじゅ", "だせん", "打線", "打栓"), ("くりとともに", "くりと", "繰りと", "栗と"), ("くりのはにつつんで", "くりのは", "繰りのは", "栗の葉"),
        ("ねがあさめ", "ねが", "ネガ", "根が"), ("ねやはにきせいして", "ねやはにきせいして", "値や歯に規制して", "根や葉に寄生して"), ("じゅえきをすい", "すい", "樹液を水", "樹液を吸い"),
        ("りょうりのかくをさげ", "かく", "角", "格"), ("なしのじょうぞうしゅ", "なしの", "なしの醸造酒", "梨の醸造酒"), ("じてんがしゃすら", "じてん", "時点", "次点"),
        ("ただしいちめいをえら", "ただしいちめい", "ただし一命", "正しい地名"), ("ざいりょうをそそぎ", "そそぎ", "曽々木", "注ぎ"), ("さんぎょうがかっせいかしはじめ", "かっせいかし", "渇せ生かし", "活性化し"),
        ("かぼうぜんたいにえきを", "えきを", "駅を", "液を"), ("けいこくないにやかん", "けいこくない", "系国内", "渓谷内"), ("じゅえきのいっしゅつ", "いっしゅつ", "一種つ", "溢出"),
        ("たまねぎをいため", "いため", "痛め", "炒め"), ("むぎしょうちゅう", "むぎしょうちゅう", "麦小中", "麦焼酎"), ("えだをふゆのあいだにもやし", "もやし", "にもやし", "に燃やし"),
        ("かきのかせき", "かき", "下記", "牡蠣"), ("つちかったぎじゅつをいかし", "いかし", "異化し", "生かし"), ("あかわいんのみのせいさん", "せいさん", "せいサン", "生産"),
        ("げんりょうやさんちなどのしゅるい", "さんち", "山地", "産地"), ("しろっぽいいろをした", "しろっぽいいろをした", "城っぽい色を下", "白っぽい色をした"), ("れもんのかわでつくる", "かわ", "川", "皮"),
        ("さとうつけのあんず", "さとうつけ", "佐藤付け", "砂糖漬け"), ("てんちゃをいしうす", "てんちゃ", "甜茶", "碾茶"), ("いしうすなどでひく", "ひく", "弾く", "挽く"),
        ("はるとあきにあめ", "あき", "飽き", "秋"), ("いろをかじゅうにうつし", "うつし", "写し", "移し"), ("せかいだいなんいか", "だいなんい", "大南緯", "第何位"),
        ("しょうめいとうのじょうけん", "しょうめいとう", "照明塔", "照明等"), ("かるくあらいしゅしつ", "あらい", "新井", "粗い"), ("ざんとうがせっく", "ざんとう", "残党", "残糖"),
        ("こうぼがとうをえちる", "とうを", "唐を", "糖を"), ("ひだいせずこつぶ", "ひだい", "日題", "肥大"), ("まんぷくのいをしげき", "のいを", "の意を", "の胃を"),
        ("こうしののうみそ", "のうみそ", "能見そ", "脳みそ"), ("ふようど", "ふようど", "不要ど", "腐葉土"), ("かるきしゅう", "かるきしゅう", "カルキ州", "カルキ臭"),
        ("よごれおとし", "よごれ", "ヨゴレ", "汚れ"), ("かいかはえいごで", "かいかは", "開化派", "開花は"), ("かいかはふろれぞん", "かいかは", "開化派", "開花は"),
        ("ほうこうせいにひじょうにとみ", "ほうこうせい", "方向性", "芳香性"), ("めとめとのあいだ", "めとめと", "目と目と", "芽と芽と"), ("つばきかにぞくするのはちゃです", "ちゃです", "チャデス", "茶です"),
        ("あらちゃかこうでむしじかん", "むしじかん", "無視時間", "蒸し時間"), ("むしせいほう", "むしせいほう", "虫西方", "蒸し製法"), ("もくせいのそう", "もくせいのそう", "木星の層", "木製の槽"),
        ("やぎにゅうせいの", "やぎにゅうせいの", "山羊乳清野", "山羊乳製の"), ("いちけんあたりのめんせき", "いちけん", "一件", "一軒"), ("かんぜいりつのていげん", "ていげん", "低減", "逓減"),
        ("かくめぞん", "かくめぞん", "描くメゾン", "各メゾン"), ("かくせいさんしゃが", "かくせいさんしゃ", "核生産者", "各生産者"), ("おなじくぶんのさんち", "おなじくぶん", "おなじく分", "同じ区分"),
        ("きょうかいのみさよう", "きょうかいのみさよう", "協会のみ作用", "教会のミサ用"), ("かきまぜてかくはん", "かくはん", "書く反", "撹拌"), ("つぶえりつみ", "つみ", "積み", "摘み"),
        ("ところもつめるてん", "つめるてん", "積め流転", "摘める点"), ("つつじょうのあげたきじ", "あげたきじ", "上げた記事", "揚げた生地"), ("ぼんちにひらかれ", "ひらかれ", "開かれ", "拓かれ"),
        ("じょうぞうかたちが", "じょうぞうかたち", "醸造形", "醸造家たち"), ("じょうきゅうひんで", "じょうきゅうひん", "上級干ん", "上級品"), ("こうぎょうてきにしきをとおして", "しきをとおして", "し気を通して", "四季を通して"),
        ("じょうぞうをかのうにし", "かのうにし", "可能西", "可能にし"), ("とってつきのそこ", "とってつき", "とって付き", "取っ手付き"), ("しようりょうをさいしょうげん", "しようりょう", "使用料", "使用量"),
        ("おうしのち", "おうしのち", "牡牛の地", "雄牛の血"), ("こううをさけ", "をさけ", "を酒", "を避け"), ("みずぶくれをさけ", "をさけ", "を酒", "を避け"),
        ("しょくごしゅにてきし", "てきし", "敵視", "適し"), ("いせきとうから", "いせきとう", "い石塔", "遺跡等"), ("げんていはされていません", "げんていは", "弦停波", "限定は"),
        ("きりはあさひとともに", "きりは", "切り羽", "霧は"), ("こいかのさかな", "こいか", "来いか", "鯉科"), ("かものこんふぃ", "かもの", "化物", "鴨の"),
        ("かもやはとなど", "かもやはと", "加茂谷は徒", "鴨や鳩"), ("こうみやしきたく", "こうみや", "光宮", "香味や"), ("ちゃばをせいちし", "せいち", "整地", "静置"),
        ("さんがつよく", "さんがつよく", "三月よく", "酸が強く"),
        // 一括検査 3765 の再検査で見つかった退行(3774): 川の名+がわ が 側(ドナウ側/ラ・プラタ側/ロワール側)、ボルドー液 が 駅、
        // 緑の心臓 が ミドリ(リキュールの名)、ぶどう樹は が ぶどう入破、展示品 が 転じひん
        ("どなうがわ", "どなうがわ", "ドナウ側", "ドナウ川"), ("らぷらたがわ", "らぷらたがわ", "ラ・プラタ側", "ラ・プラタ川"),
        ("ろわーるがわ", "ろわーるがわ", "ロワール側", "ロワール川"), ("ぼるどーえき", "ぼるどーえき", "ボルドー駅", "ボルドー液"),
        ("みどりのしんぞう", "みどり", "ミドリの心臓", "緑の心臓"), ("ぶどうじゅは", "ぶどうじゅは", "ぶどう入破", "ぶどう樹は"),
        // 確認表 3697 の 5 回めの回答(固有名詞の節の [直す] 243 行。3776)のうち、語の上限や チリ の扱いで直らなかった行。
        // 行の読みそのものを手掛かりにして、カタカナで書くか原語で書くか以外の違い(区切り・同音語・かな/漢字)だけを差し替える
        // (tools/conversion_audit の near_match.py で『ほぼ一致』になることが目標。scratchpad の gen.py で生成)
        ("ねるそんのまちからないりくにはいり", "ねるそんのまちからないりくにはいり", "には入", "に入"), ("はぷすぶるくていこくのしはいかにはいり", "はぷすぶるくていこくのしはいかにはいり", "には入", "に入"),
        ("れまんこをけいゆしてふらんすにはいり", "れまんこをけいゆしてふらんすにはいり", "には入", "に入"), ("あーるはどいつせいぶにおけるさいほくのちいき", "あーるはどいつせいぶにおけるさいほくのちいき", "るさ以北", "る最北"),
        ("あいはゔぁれどらまるぬちく", "あいはゔぁれどらまるぬちく", "^愛は", "Aÿは"), ("あいはゔぁれどらまるぬちくです", "あいはゔぁれどらまるぬちくです", "^愛は", "Aÿは"),
        ("どーるはおなじくゔぁれーしゅうでつくられる", "どーるはおなじくゔぁれーしゅうでつくられる", "で作ら", "で造ら"), ("ぎずぼーんはきたじまのとうぶ", "ぎずぼーんはきたじまのとうぶ", "の頭部", "の東部"),
        ("ごぶれはみなみふらんす", "ごぶれはみなみふらんす", "^後ブレは", "Gobeletは"), ("こなはあめりかはわいとう", "こなはあめりかはわいとう", "はアメリカハワイ島", "はアメリカ・ハワイ島"),
        ("やまなしけんはこうしゅう", "やまなしけんはこうしゅう", "は甲州", "はKoshu"), ("こうしゅうはやまなしけん", "こうしゅうはやまなしけん", "^高周波山", "Koshuは山"),
        ("りぞんはたい", "りぞんはたい", "は体", "はタイ"), ("ねるそんはみなみじまほくぶのさんちです", "ねるそんはみなみじまほくぶのさんちです", "の山地", "の産地"),
        ("ぴあーゔぇはゔぇねとしゅうさんです", "ぴあーゔぇはゔぇねとしゅうさんです", "州さんで", "州産で"), ("ざくせんはどいつさいひがしにあり", "ざくせんはどいつさいひがしにあり", "ツ際東", "ツ最東"),
        ("どいつではとろっけん", "どいつではとろっけん", "はと6件", "はTrocken"), ("とりのけんはしゅうととりののあるけん", "とりのけんはしゅうととりののあるけん", "の歩けん", "のある県"),
        ("しゃんぱーにゅにせんさいさとしんせんあじをあたえ", "しゃんぱーにゅにせんさいさとしんせんあじをあたえ", "さ都心線味", "さと新鮮味"), ("のちのりゅうけん", "のちのりゅうけん", "^後の", "のちの"),
        ("のちのりゅうけん", "のちのりゅうけん", "龍拳", "龍憲"), ("あかねかにぞくするのはこーひーのきです", "あかねかにぞくするのはこーひーのきです", "ーノキで", "ーの木で"),
        ("ふんぼるとかいりゅうはちりおきのかんりゅうです", "ふんぼるとかいりゅうはちりおきのかんりゅうです", "流八LEO木の", "流はチリ沖の"), ("せいかいはまでらとうです", "せいかいはまでらとうです", "a等で", "a島で"),
        ("せいかいはしりべしちほうです", "せいかいはしりべしちほうです", "解走りべし地", "解は後志地"), ("にっぽんではかずすくない", "にっぽんではかずすくない", "で吐かず少", "では数少"),
        ("みやまにしきはたんれいですっきりしたあじわい", "みやまにしきはたんれいですっきりしたあじわい", "錦破綻例で", "錦は淡麗で"), ("やまがたはせいしゅでははじめてとどうふけんたんいで", "やまがたはせいしゅでははじめてとどうふけんたんいで", "形派生種で", "形は清酒で"),
        ("まいせんはじきでゆうめいなとしです", "まいせんはじきでゆうめいなとしです", "ン弾き出有", "ンは磁器で有"), ("さゔぉいあおうけのもととういつをとげ", "さゔぉいあおうけのもととういつをとげ", "の元統", "のもと統"),
        ("さゔぉいあおうけのもととういつをとげ", "さゔぉいあおうけのもととういつをとげ", "を研げ", "を遂げ"), ("こうしゅうやますかっとべいりーえいは", "こうしゅうやますかっとべいりーえいは", "州屋Muscat Bailey A", "州やマスカット・ベイリーA"),
        ("かるゔぁどすのげんりょうはりんごとなしで", "かるゔぁどすのげんりょうはりんごとなしで", "は林ご", "はりんご"), ("かるゔぁどすのげんりょうはりんごとなしで", "かるゔぁどすのげんりょうはりんごとなしで", "となしで", "と梨で"),
        ("じょーじあさいにしのさんちである", "じょーじあさいにしのさんちである", "ジ浅井西", "ジア最西"), ("うばはすりらんかとうぶさんがくたいでつくられ", "うばはすりらんかとうぶさんがくたいでつくられ", "^乳母は", "ウバは"),
        ("うばはすりらんかとうぶさんがくたいでつくられ", "うばはすりらんかとうぶさんがくたいでつくられ", "はスリランカ東", "はスリランカ・東"), ("うばはすりらんかとうぶさんがくたいでつくられ", "うばはすりらんかとうぶさんがくたいでつくられ", "で作ら", "で造ら"),
        ("えすかはかびのびょうがいのいっしゅで", "えすかはかびのびょうがいのいっしゅで", "^江須賀は", "エスカは"), ("えすかはかびゆらいのびょうがいです", "えすかはかびゆらいのびょうがいです", "^江須賀は", "エスカは"),
        ("せいかいはえすかです", "せいかいはえすかです", "は江須賀で", "はエスカで"), ("きなのじゅひ", "きなのじゅひ", "^規那の", "キナの"),
        ("きなのじゅひをつけこみ", "きなのじゅひをつけこみ", "^規那の", "キナの"), ("ぶるごーにゅのぶどうはたけとくりま", "ぶるごーにゅのぶどうはたけとくりま", "と来間", "とクリマ"),
        ("ぶるごーにゅのぶどうはたけのくりま", "ぶるごーにゅのぶどうはたけのくりま", "の来間", "のクリマ"), ("くりーむはきゅうしょうしぇりーにふくまれるとうきゅう", "くりーむはきゅうしょうしぇりーにふくまれるとうきゅう", "る東急", "る等級"),
        ("りゃてぃこでくれたとうのひんしゅです", "りゃてぃこでくれたとうのひんしゅです", "でくれたとうの", "でクレタ島の"), ("くれたとうでとうじのわいんつくりをしょうめいする", "くれたとうでとうじのわいんつくりをしょうめいする", "^くれ多糖で", "クレタ島で"),
        ("えーげかいからくれたとうへとせいりょくをかくだいし", "えーげかいからくれたとうへとせいりょくをかくだいし", "ら繰れ多糖へ", "らクレタ島へ"), ("せいかいはくれたとうです", "せいかいはくれたとうです", "は繰れ多糖で", "はクレタ島で"),
        ("だふねはくれたとう", "だふねはくれたとう", "は繰れ多糖", "はクレタ島"), ("けるなーのほか", "けるなーのほか", "のほか", "の他"),
        ("ことなりでさんするあまくちわいんがゆうめいです", "ことなりでさんするあまくちわいんがゆうめいです", "^異なりで", "コトナリで"), ("せいかいはことなりです", "せいかいはことなりです", "は異なりで", "はコトナリで"),
        ("しえなはとすかーなしゅうのとし", "しえなはとすかーなしゅうのとし", "^しえ那覇ト", "シエナはト"), ("おらんだじんともよばれるじゅねば", "おらんだじんともよばれるじゅねば", "ダ人と", "ダジンと"),
        ("おらんだじんともよばれるじゅねば", "おらんだじんともよばれるじゅねば", "も呼ば", "もよば"), ("すてぃるわいんにやくそう", "すてぃるわいんにやくそう", "に訳そう", "に薬草"),
        ("すれでぃしゅにゃ", "すれでぃしゅにゃ", "^すれデ", "スレデ"), ("すれでぃしゅにゃ", "すれでぃしゅにゃ", "ィ呪にゃ", "ィシュニャ"),
        ("せれさはえいごでちぇりーのいみで", "せれさはえいごでちぇりーのいみで", "でchellyの", "でチェリーの"), ("くりあでらとそれらのしすてむ", "くりあでらとそれらのしすてむ", "とそれらの", "とソレラの"),
        ("くりあでらとそれらのしすてむではなく", "くりあでらとそれらのしすてむではなく", "とそれらの", "とソレラの"), ("それらからわいんをしゅっかすることを", "それらからわいんをしゅっかすることを", "^それらか", "ソレラか"),
        ("それらはしぇりーのじゅくせいしすてむ", "それらはしぇりーのじゅくせいしすてむ", "^それらは", "ソレラは"), ("せいかいはそんだです", "せいかいはそんだです", "はそんだで", "はソンダで"),
        ("そんだというきょうふうがふく", "そんだというきょうふうがふく", "^損だと", "ソンダと"), ("そんだは", "そんだは", "^損だは", "ソンダは"),
        ("そんだはあるぜんちん", "そんだはあるぜんちん", "^損だは", "ソンダは"), ("しゅようひんしゅはたなです", "しゅようひんしゅはたなです", "は棚で", "はタナで"),
        ("せいさんかのうたいぷはたなしゅたいのあかのみ", "せいさんかのうたいぷはたなしゅたいのあかのみ", "は棚主", "はタナ主"), ("たなしゅたいです", "たなしゅたいです", "^棚主", "タナ主"),
        ("かきのちりのちずで", "かきのちりのちずで", "の塵の", "のチリの"), ("ふらんすからちりにしょうへいされ", "ふらんすからちりにしょうへいされ", "ら散りに", "らチリに"),
        ("ちりなどがあげられます", "ちりなどがあげられます", "が挙げ", "があげ"), ("ちりおきはふんぼるとかいりゅうがながれています", "ちりおきはふんぼるとかいりゅうがながれています", "^地LEO木は", "チリ沖は"),
        ("ふるゔぁつか", "ふるゔぁつか", "ァ塚", "ァツカ"), ("ふるゔぁつこ", "ふるゔぁつこ", "ァつこ", "ァツコ"),
        ("てるすは", "てるすは", "^て留守は", "テルスは"), ("とかいでは", "とかいでは", "^と嗅いで", "トカイで"),
        ("とかいのきふわいんつくり", "とかいのきふわいんつくり", "^都会の", "トカイの"), ("とかいのきふわいんを", "とかいのきふわいんを", "^都会の", "トカイの"),
        ("どうろはすてぃるわいんのこしょうです", "どうろはすてぃるわいんのこしょうです", "^道路は", "ドウロは"), ("どうろはすてぃるわいんのこしょうです", "どうろはすてぃるわいんのこしょうです", "の故障で", "の呼称で"),
        ("なんとしをちゅうしんとするさんちで", "なんとしをちゅうしんとするさんちで", "^何年を", "ナント市を"), ("なんとしをちゅうしんとするちくです", "なんとしをちゅうしんとするちくです", "^何年を", "ナント市を"),
        ("はんぎとはなんか", "はんぎとはなんか", "^版木と", "ハンギと"), ("はんぎりょうりはせんじゅうみんまおりぞくのでんとうしょくで", "はんぎりょうりはせんじゅうみんまおりぞくのでんとうしょくで", "^版木料", "ハンギ料"),
        ("はんせんはこうぼのじゅんすいばいようほう", "はんせんはこうぼのじゅんすいばいようほう", "^帆船は", "ハンセンは"), ("びんげんとぼんのあいだ", "びんげんとぼんのあいだ", "とぼんの", "とボンの"),
        ("ぽどぅなゔぃえ", "ぽどぅなゔぃえ", "^歩どぅナ", "ポドゥナ"), ("ぽどぅなゔぃえ", "ぽどぅなゔぃえ", "ィ画", "ィエ"),
        ("までらのさんちです", "までらのさんちです", "^までらの", "マデラの"), ("までらのじゅくせいにおいて", "までらのじゅくせいにおいて", "^までらの", "マデラの"),
        ("までらとう", "までらとう", "a等", "a島"), ("までらとうのほとんどのちいきでさいばいされ", "までらとうのほとんどのちいきでさいばいされ", "a等の", "a島の"),
        ("るいぱすとぅーるがようしょうきからすごし", "るいぱすとぅーるがようしょうきからすごし", "ら数越", "ら過ごし"), ("おもにだんちほうでさいばいされ", "おもにだんちほうでさいばいされ", "^おもに", "主に"),
        ("おもにだんちほうでさいばいされ", "おもにだんちほうでさいばいされ", "に段地", "にダン地"), ("さんとりーにないで", "さんとりーにないで", "ーニないで", "ー二内で"),
        ("すぺいんた", "すぺいんた", "ンた", "ン他"), ("じょうりゅうのさくしからかりゅうのなかのしにいちし", "じょうりゅうのさくしからかりゅうのなかのしにいちし", "の作詞か", "の佐久市か"),
        ("じょうりゅうのさくしからかりゅうのなかのしにいちし", "じょうりゅうのさくしからかりゅうのなかのしにいちし", "中の死に", "中野市に"), ("せいかいはさがです", "せいかいはさがです", "は差がで", "は佐賀で"),
        ("すぺいんをしんこうしていたいすらむきょうとが", "すぺいんをしんこうしていたいすらむきょうとが", "を進行し", "を侵攻し"), ("きたがららんどどぽむろーるです", "きたがららんどどぽむろーるです", "^来たが", "北が"),
        ("にーむはなんたんとされています", "にーむはなんたんとされています", "は何端", "は南端"), ("にーむはなんたんとされています", "にーむはなんたんとされています", "端賭さ", "端とさ"),
        ("かくひんしゅのしゅようさんちはこんこーどはながのけん", "かくひんしゅのしゅようさんちはこんこーどはながのけん", "^核品", "各品"), ("にっぽんのきこうにあったしたてほうとして", "にっぽんのきこうにあったしたてほうとして", "にあっ", "に合っ"),
        ("おなじくなんべいのちりです", "おなじくなんべいのちりです", "^おなじ", "同じ"), ("おなじくなんべいのちりです", "おなじくなんべいのちりです", "の地理で", "のチリで"),
        ("りおはのなは", "りおはのなは", "の那覇", "の名は"), ("さんみがかずらかくなる", "さんみがかずらかくなる", "が数等核な", "が和らかくな"),
        ("うぃーんしゅうをかこうようにそんざいする", "うぃーんしゅうをかこうようにそんざいする", "を加工用に", "を囲うように"), ("ひがしとみなみにうくらいなにかこまれたくに", "ひがしとみなみにうくらいなにかこまれたくに", "たくに", "た国"),
        ("せいかいはきゅうそれんけんです", "せいかいはきゅうそれんけんです", "連県で", "連圏で"), ("きゅうそれんけん", "きゅうそれんけん", "連県", "連圏"),
        ("かたからだしかしおをしたあと", "かたからだしかしおをしたあと", "^方体しか", "型か"), ("かたからだしかしおをしたあと", "かたからだしかしおをしたあと", "か塩", "から出し加塩"),
        ("こうふぼんちのほくとうにいちしえんざんちく", "こうふぼんちのほくとうにいちしえんざんちく", "し演算地", "し塩山地"), ("ほかのせんたくしであるいき", "ほかのせんたくしであるいき", "る息", "る壱岐"),
        ("ゆいいつめどっくちくがいからえらばれており", "ゆいいつめどっくちくがいからえらばれており", "区買いか", "区外か"), ("おーすとらりあだいぶんすいれい", "おーすとらりあだいぶんすいれい", "ア第分", "ア大分"),
        ("たくまのりひさ", "たくまのりひさ", "^詫間", "宅間"), ("かんせいしたしゃんぱーにゅをこうにゅうし", "かんせいしたしゃんぱーにゅをこうにゅうし", "^管制下シ", "完成したシ"),
        ("ほかにほくとしもかいようせいきこうにぶんるいされます", "ほかにほくとしもかいようせいきこうにぶんるいされます", "斗下海", "斗市も海"), ("ろーまのこくもつことよばれていた", "ろーまのこくもつことよばれていた", "物こと", "物庫と"),
        ("ろーまのこくもつこ", "ろーまのこくもつこ", "物子", "物庫"), ("あとのりゅうけん", "あとのりゅうけん", "龍拳", "龍憲"),
        ("くろあちあとせっし", "くろあちあとせっし", "と摂氏", "と接し"), ("ふらんすこっきょうにせっし", "ふらんすこっきょうにせっし", "に摂氏", "に接し"),
        ("ふらんすとこっきょうをせっし", "ふらんすとこっきょうをせっし", "を摂氏", "を接し"), ("おれんじのかひがしゅはらりょうです", "おれんじのかひがしゅはらりょうです", "原量で", "原料で"),
        ("しんぎりしゃわいんさばいばる", "しんぎりしゃわいんさばいばる", "^芯ギ", "新ギ"), ("しんぎりしゃわいんさばいばる", "しんぎりしゃわいんさばいばる", "ンサ", "ン・サ"),
        ("しんぎりしゃわいんりめいく", "しんぎりしゃわいんりめいく", "^芯ギ", "新ギ"), ("しんぎりしゃわいんりめいく", "しんぎりしゃわいんりめいく", "ンリ", "ン・リ"),
        ("しんぎりしゃわいんるねっさんす", "しんぎりしゃわいんるねっさんす", "^芯ギ", "新ギ"), ("しんぎりしゃわいんるねっさんす", "しんぎりしゃわいんるねっさんす", "ンル", "ン・ル"),
        ("むろまちじだいににっぽんとみん", "むろまちじだいににっぽんとみん", "本都民", "本と明"), ("せいかいはあけのです", "せいかいはあけのです", "は空けので", "は明野で"),
        ("じろんどがわさいかりゅうにいちします", "じろんどがわさいかりゅうにいちします", "川際下", "川最下"), ("じろんどがわのさいかりゅうにいちします", "じろんどがわのさいかりゅうにいちします", "の際下", "の最下"),
        ("ぷろゔぁんすちほうさいにしにいちします", "ぷろゔぁんすちほうさいにしにいちします", "方裁に死に", "方最西に"), ("いたりあさいにしのしゅうである", "いたりあさいにしのしゅうである", "ア際に死の", "ア最西の"),
        ("ほくべいだいぎにつぎきしてしんしょくすることもある", "ほくべいだいぎにつぎきしてしんしょくすることもある", "接ぎ木", "接木"), ("ほくべいだいぎにつぎきしてしんしょくすることもある", "ほくべいだいぎにつぎきしてしんしょくすることもある", "て侵蝕す", "て新植す"),
        ("じぇんしあんのね", "じぇんしあんのね", "のね", "の根"), ("すーずのげんりょうはじぇんしあんのね", "すーずのげんりょうはじぇんしあんのね", "のね", "の根"),
        ("ついでけるなーです", "ついでけるなーです", "^継い", "次い"), ("ついでけるなーです", "ついでけるなーです", "でけるなー", "でケルナー"),
        ("あらんさんどらんすし", "あらんさんどらんすし", "ス市", "ス氏"), ("すぺいんのわいんほうがはっこうされたとしを", "すぺいんのわいんほうがはっこうされたとしを", "ン方が", "ン法が"),
        ("すぺいんのわいんほうがはっこうされたとしを", "すぺいんのわいんほうがはっこうされたとしを", "発行さ", "発効さ"), ("すぺいんのわいんほうがはっこうされたとしを", "すぺいんのわいんほうがはっこうされたとしを", "た都市を", "た年を"),
        ("ぶどうのみなとぼるどー", "ぶどうのみなとぼるどー", "のみなとボ", "の港ボ"), ("ほしのみなとぼるどー", "ほしのみなとぼるどー", "のみなとボ", "の港ボ"),
        ("わいんのみなとぼるどー", "わいんのみなとぼるどー", "のみなとボ", "の港ボ"), ("かんそうこうていでぴーとをもやし", "かんそうこうていでぴーとをもやし", "をもや", "を燃や"),
        ("けいどをふくむねんどしつどじょうをもち", "けいどをふくむねんどしつどじょうをもち", "^経度を", "珪土を"), ("げんとみのおかわいなりー", "げんとみのおかわいなりー", "^弦登", "現登"),
        ("ざくせんさんがただしいくみあわせです", "ざくせんさんがただしいくみあわせです", "ンさんが", "ン産が"), ("にっぽんさんのちゃを", "にっぽんさんのちゃを", "本さんの", "本産の"),
        ("せいかいはとうきょうさんぶどうしようわいんです", "せいかいはとうきょうさんぶどうしようわいんです", "京三部ど", "京産ぶど"), ("せいかいはとうきょうさんぶどうしようわいんです", "せいかいはとうきょうさんぶどうしようわいんです", "うしようワ", "う使用ワ"),
        ("とうきょうさんぶどうしよう", "とうきょうさんぶどうしよう", "京三部ど", "京産ぶど"), ("とうきょうさんぶどうしよう", "とうきょうさんぶどうしよう", "うしよう", "う使用"),
        ("とうきょうさんぶどうしようは", "とうきょうさんぶどうしようは", "京三部ど", "京産ぶど"), ("とうきょうさんぶどうしようは", "とうきょうさんぶどうしようは", "うしようは", "う使用は"),
        ("とうきょうさんぶどうしようわいん", "とうきょうさんぶどうしようわいん", "京三部ど", "京産ぶど"), ("とうきょうさんぶどうしようわいん", "とうきょうさんぶどうしようわいん", "うしようワ", "う使用ワ"),
        ("うめださんぶどうしよう", "うめださんぶどうしよう", "田山武ど", "田産ぶど"), ("うめださんぶどうしよう", "うめださんぶどうしよう", "うしよう", "う使用"),
        ("せっこうしょうのしょうこうでじょうぞうされるほあんちゅう", "せっこうしょうのしょうこうでじょうぞうされるほあんちゅう", "の将校で", "の紹興で"), ("かこうとそうかいなあじをもちます", "かこうとそうかいなあじをもちます", "^書こうと", "花香と"),
        ("かこうとそうかいなあじをもちます", "かこうとそうかいなあじをもちます", "と総会な", "と爽快な"), ("かこうとそうかいなあじをもちます", "かこうとそうかいなあじをもちます", "なあ時を", "な味を"),
        ("かこうとそうかいなあじをもちます", "かこうとそうかいなあじをもちます", "を持ち", "をもち"), ("かこうとそうかいなあじをもつこうちゃです", "かこうとそうかいなあじをもつこうちゃです", "^書こうと", "花香と"),
        ("かこうとそうかいなあじをもつこうちゃです", "かこうとそうかいなあじをもつこうちゃです", "と総会な", "と爽快な"), ("かこうとそうかいなあじをもつこうちゃです", "かこうとそうかいなあじをもつこうちゃです", "なあ時を", "な味を"),
        ("かこうとそうかいなあじをもつこうちゃです", "かこうとそうかいなあじをもつこうちゃです", "を持つ", "をもつ"), ("へらくれすのち", "へらくれすのち", "の地", "の血"),
        ("やぎにゅうせいちーずのしぇーゔるは", "やぎにゅうせいちーずのしぇーゔるは", "乳清チ", "乳製チ"), ("ほうじゅんなあじわいのひょうごけんでうまれたこめです", "ほうじゅんなあじわいのひょうごけんでうまれたこめです", "^芳醇な", "豊潤な"),
        ("あすてぃをつくるけん", "あすてぃをつくるけん", "を作る", "を造る"), ("ろーぬけいこくちほうのみなみにあるとしです", "ろーぬけいこくちほうのみなみにあるとしです", "るとしで", "る都市で"),
        ("しずおかのしゅしつはそうじてさんがすくなく", "しずおかのしゅしつはそうじてさんがすくなく", "てさんが", "て酸が"), ("すずかおろし", "すずかおろし", "^スズカ下し", "鈴鹿おろし"),
        ("ごぜんちゅうのらせれなはきりにおおわれ", "ごぜんちゅうのらせれなはきりにおおわれ", "は切りに", "は霧に"), ("ごぜんちゅうのらせれなはきりにおおわれ", "ごぜんちゅうのらせれなはきりにおおわれ", "におおわ", "に覆わ"),
        ("こうじをつくるためににほんしゅづくりのこうていで", "こうじをつくるためににほんしゅづくりのこうていで", "^工事を", "麹を"), ("もるどゔぁなどをとおりこっかいへつづくかわです", "もるどゔぁなどをとおりこっかいへつづくかわです", "り国会へ", "り黒海へ"),
        // は+ルエダ が人名の 春枝(はるえだ)に割れる(番はRueda が ばん春枝 だった。3777、ユーザ指定: 瑠江/春枝 より ルエダ)
        ("ばんはるえだ", "はるえだ", "春枝", "はRueda"),  // 3846 からは最後のワインの語の並べ替えで はルエダ になる
        // ワインの酸(単独の 酸 の規則から の を外したぶん。3784)、象の鼻は長い
        ("わいんのさんを", "のさんを", "のサンを", "の酸を"), ("わいんのさんで", "のさんで", "のサンで", "の酸で"),
        ("わいんのさんを", "のさんを", "のさんを", "の酸を"), ("わいんのさんで", "のさんで", "のさんで", "の酸で"),
        ("ぞうのはなはなが", "ぞうのはなは", "像のは那覇長", "象の鼻は長"),
        // きげん は連文節でも 期限 を先にして(multiClauseSeedOrderNounBonusesByReading)、打っている途中で 期限/起源 が
        // 入れ替わらないようにした(3843、ユーザ指摘: あ・あっ で 起源、あった で 期限 と入れ替わっていた)。3840 で入れた
        // 「きげんがあった で終われば 期限、のか が続けば 起源」という名指しの規則は外した(入れ替わりの原因。文法上の根拠も無い)
        // 機嫌(きげんがわるい は 起源が悪い だった。期限 を先にしても 期限が悪い になるので、気分の言い回しは名指しで 機嫌 に。3843)
        ("きげんがわる", "きげんがわる", "期限が悪", "機嫌が悪"), ("きげんがいい", "きげんがいい", "期限がいい", "機嫌がいい"),
        ("きげんがよ", "きげんがよ", "期限が良", "機嫌が良"), ("きげんがよ", "きげんがよ", "期限がよ", "機嫌がよ"),
        ("きげんがなお", "きげんがなお", "期限が直", "機嫌が直"), ("きげんをなお", "きげんをなお", "期限を直", "機嫌を直"),
        ("きげんをそこ", "きげんをそこ", "期限を損", "機嫌を損"), ("きげんをと", "きげんをと", "期限を取", "機嫌を取"),
        ("きげんをうかが", "きげんをうかが", "期限を伺", "機嫌を伺"), ("きげんがななめ", "きげんがななめ", "期限が斜め", "機嫌が斜め"),
        // 店の開店(みせのかいてん が 店の回転 だった。ユーザ指定 3841)。店の回転率/回転数/回転寿司 はそのまま(文の終わりと、
        // 助詞・時・前・日 が続くときだけ)
        ("みせのかいてん", "みせのかいてん", "店の回転$", "店の開店"), ("みせのかいてんは", "みせのかいてん", "店の回転は", "店の開店は"),
        ("みせのかいてんが", "みせのかいてん", "店の回転が", "店の開店が"), ("みせのかいてんを", "みせのかいてん", "店の回転を", "店の開店を"),
        ("みせのかいてんに", "みせのかいてん", "店の回転に", "店の開店に"), ("みせのかいてんじ", "みせのかいてん", "店の回転時", "店の開店時"),
        ("みせのかいてんまえ", "みせのかいてん", "店の回転前", "店の開店前"), ("みせのかいてんび", "みせのかいてん", "店の回転日", "店の開店日"),
        // ひどい目に遭う(酷い目 でなく かな。単独の ひどい は かな が先頭。3788、ユーザ指定)
        ("ひどいめにあ", "ひどいめ", "酷い目", "ひどい目"),
        // チリ(国名)を連文節でも通常の語にした(3776)ので、塵/地理 の言い回しを守る
        ("ちりもつも", "ちりも", "チリも積も", "塵も積も"), ("ちりがつも", "ちりが", "チリが積も", "塵が積も"), ("ちりひとつ", "ちりひとつ", "チリ1つ", "塵一つ"),
        ("ちりひとつ", "ちりひとつ", "チリ一つ", "塵一つ"), ("ちりにくわし", "ちりに", "チリに詳", "地理に詳"), ("ちりのてすと", "ちりの", "チリのテスト", "地理のテスト"),
        ("ちりをしらべ", "ちりを", "チリを調べ", "地理を調べ"), ("れきしやちり", "やちり", "やチリ", "や地理"), ("ちりとれきし", "ちりと", "チリと歴史", "地理と歴史"),
        ("ちりとほこり", "ちりとほこり", "チリと誇り", "塵と埃"), ("ごみやちり", "やちり", "やチリ", "や塵"), ("ちりのじゅぎょう", "ちりの", "チリの授業", "地理の授業"),
        ("ちりのせんせい", "ちりの", "チリの先生", "地理の先生"), ("ちりをはらう", "ちりを", "チリを払", "塵を払"),
        ("てんじひんとして", "てんじひん", "転じひん", "展示品"), ("みってるらいん", "みってるらいん", "充ってるLINE", "Mittelrhein"),
        // 2 巡め: には+が の規則のあとに残る 歯(葉)、ビン詰めした都市(年)、雄町、杜松、早摘み など
        ("にはがへんしょく", "にはが", "に歯が", "に葉が"), ("にはのいろがへんしょく", "にはの", "に歯の", "に葉の"), ("すいへいにはがひろが", "にはが", "に歯が", "に葉が"),
        ("にはがようりょくそ", "にはが", "に歯が", "に葉が"), ("なまはにはほぞんせい", "なまはには", "生はには", "生葉には"), ("びんづめしたとし", "とし", "した都市", "した年"),
        ("とうろくされたとし", "とし", "された都市", "された年"), ("せいていされたとし", "とし", "された都市", "された年"),
        ("おまちはこんけつ", "おまちは", "お待ち歯", "雄町は"), ("おまちはひんしゅかいりょう", "おまちは", "お待ち歯", "雄町は"), ("おまちはふくよか", "おまちは", "お待ち歯", "雄町は"),
        ("そうがいによりげんしょう", "そうがいによりげんしょう", "窓外により現象", "霜害により減少"), ("さんとたんにんのばらんす", "たんにん", "担任", "タンニン"), ("ねずのみ", "ねずのみ", "寝ずのみ", "杜松の実"),
        ("せいかいはねず", "はねず", "正解跳ねず", "正解は杜松"), ("はやづみぶどう", "はやづみ", "早摘ぶ", "早摘みぶ"), ("はやづみをいみ", "はやづみ", "早摘を", "早摘みを"),
        ("かじゅくしたかりゅう", "かじゅくしたかりゅう", "か熟したか流", "過熟した果粒"), ("てきしたいどをえら", "てきしたいど", "敵視態度", "適した緯度"), ("みはっこうのぶどう", "みはっこう", "未発行", "未醗酵"),
        ("ぶどうのさとなんよう", "さとなんよう", "差と何葉", "里なんよう"), ("きりがながれるいち", "きりがながれるいち", "きりが流れる一", "霧が流れる位置"), ("とりこむせいほう", "せいほう", "西方", "製法"),
        ("かおりゆたかな", "かおり", "かおり豊か", "香り豊か"), ("せいかいはにゅうさんです", "せいかいはにゅうさん", "せいかい羽生さん", "正解は乳酸"), ("こまかいていれ", "ていれ", "ていれ", "手入れ"),
        ("かんするさだめ", "さだめ", "さだめ", "定め"), ("たいするさだめ", "さだめ", "さだめ", "定め"), ("じんりきでかいをつかい", "かいを", "かいを", "櫂を"),
        ("ほしすもものこうみ", "ほしすもものこうみ", "星李の子海", "干しスモモの香味"), ("めのあらいこしき", "あらいこしき", "洗い粉し気", "粗い漉し器"), ("せいなるかわぎし", "せいなるかわぎし", "せいなる河岸", "聖なる川岸"),
        ("ことしはえてきため", "はえてきため", "は得てきた目", "生えてきた芽"), ("しんしょうをのばし", "のばし", "延ばし", "伸ばし"), ("なんばんつけ", "なんばんつけ", "南蛮付け", "南蛮漬け"),
        ("かじゅうにつけたじょうたい", "つけた", "につけた", "に漬けた"),
        // 酔いが回る(4207、ユーザ指定)
        ("よいがまわ", "よいがまわ", "よいが回", "酔いが回"), ("よいがまわ", "よいがまわ", "良いが回", "酔いが回"), ("よいがまわ", "よいがまわ", "よいが廻", "酔いが廻"),
        // 次の 2 件は 4207 で行の途中に入れた注記の後ろになり、効いていなかった(4215 で戻す)
        ("あたためてじゅくせい", "あたためて", "暖めて", "温めて"), ("おおくてさぎょうがちゅうしん", "おおくてさぎょう", "多くて作業", "多く手作業"),
        // 4215: 小説の検査の残り全部を読んだ分。原文はかな・変換は漢字 の一覧に、語として誤りの形が隠れていた(かな→漢字 の対に集計して拾った)
        // 入力の終わりの付属の語(かい/なり)と、動詞の後ろの たびに
        ("てかい", "てかい", "て会$", "てかい"), ("ないかい", "ないかい", "ない会$", "ないかい"), ("ここかい", "ここかい", "ここ下位$", "ここかい"),
        ("くなり", "くなり", "く鳴り$", "くなり"), ("るなり", "るなり", "る鳴り$", "るなり"),
        ("つくなりたたくなり", "つくなりたたくなり", "突く鳴り叩く鳴り", "突くなり叩くなり"),
        ("るたびに", "るたびに", "る旅に", "るたびに"), ("うたびに", "うたびに", "う旅に", "うたびに"), ("くたびに", "くたびに", "く旅に", "くたびに"),
        ("すたびに", "すたびに", "す旅に", "すたびに"), ("つたびに", "つたびに", "つ旅に", "つたびに"), ("むたびに", "むたびに", "む旅に", "むたびに"),
        ("ぶたびに", "ぶたびに", "ぶ旅に", "ぶたびに"), ("ぐたびに", "ぐたびに", "ぐ旅に", "ぐたびに"), ("やすみのたびに", "やすみのたびに", "休みの旅に", "休みのたびに"),
        // 旅に出る は戻す(めぐるたびにでる は 巡る旅に出る)。見るたびに出てくる のような文を巻き込まないよう、旅に掛かる動詞だけ
        ("めぐるたびにで", "めぐるたびにで", "るたびに出", "る旅に出"), ("さがすたびにで", "さがすたびにで", "すたびに出", "す旅に出"),
        ("もとめるたびにで", "もとめるたびにで", "るたびに出", "る旅に出"), ("みつけるたびにで", "みつけるたびにで", "るたびに出", "る旅に出"),
        // 用だ の 1 ノードを下げた(multiClauseHomophoneDemotionsByReading)ので、何の用だ は戻す
        ("なんのようだ", "なんのようだ", "何のようだ", "何の用だ"), ("なんのようだ", "なんのようだ", "なんのようだ", "なんの用だ"),
        // 連用形で止まる おえ は 終え にした(同上)ので、命令の 追え は戻す
        ("はんにんをおえ", "はんにんをおえ", "犯人を終え$", "犯人を追え"), ("あとをおえ", "あとをおえ", "を終え$", "を追え"), ("ゆめをおえ", "ゆめをおえ", "夢を終え$", "夢を追え"),
        ("やつをおえ", "やつをおえ", "を終え$", "を追え"), ("くるまをおえ", "くるまをおえ", "車を終え$", "車を追え"), ("てきをおえ", "てきをおえ", "敵を終え$", "敵を追え"),
        // 場所を こえる は 越える(交差点を超え/明大通りを超え/勝鬨橋を超えた/朝潮運河を超え/田園都市線を超える/ガードレールを超えて だった)
        ("こうさてんをこえ", "こうさてんをこえ", "交差点を超え", "交差点を越え"), ("こうさてんをこえ", "こうさてんをこえ", "交叉点を超え", "交叉点を越え"),
        ("どおりをこえ", "どおりをこえ", "通りを超え", "通りを越え"), ("ばしをこえ", "ばしをこえ", "橋を超え", "橋を越え"), ("はしをこえ", "はしをこえ", "橋を超え", "橋を越え"),
        ("うんがをこえ", "うんがをこえ", "運河を超え", "運河を越え"), ("ほどうをこえ", "ほどうをこえ", "歩道を超え", "歩道を越え"), ("せんをこえ", "せんをこえ", "線を超え", "線を越え"),
        ("がーどれーるをこえ", "がーどれーるをこえ", "ガードレールを超え", "ガードレールを越え"), ("みずうみをこえ", "みずうみをこえ", "湖を超え", "湖を越え"),
        ("かわをこえ", "かわをこえ", "川を超え", "川を越え"), ("やまをこえ", "やまをこえ", "山を超え", "山を越え"), ("とうげをこえ", "とうげをこえ", "峠を超え", "峠を越え"),
        ("こっきょうをこえ", "こっきょうをこえ", "国境を超え", "国境を越え"), ("しーとをこえ", "しーとをこえ", "シートを超え", "シートを越え"), ("へいをこえ", "へいをこえ", "塀を超え", "塀を越え"),
        ("さくをこえ", "さくをこえ", "柵を超え", "柵を越え"), ("せんろをこえ", "せんろをこえ", "線路を超え", "線路を越え"), ("ふみきりをこえ", "ふみきりをこえ", "踏切を超え", "踏切を越え"),
        ("どうろをこえ", "どうろをこえ", "道路を超え", "道路を越え"), ("おかをこえ", "おかをこえ", "丘を超え", "丘を越え"), ("うみをこえ", "うみをこえ", "海を超え", "海を越え"),
        // 別の漢字 の一覧から(前後の語で決まるもの)
        // どこに泊まる/乗せてあげる は文の頭のときだけ(このバスはどこに止まるの/ブログに載せてあげる は変えない)
        ("とまりのとき", "とまりのとき", "止まりのとき", "泊まりのとき"), ("どこにとま", "どこにとま", "^どこに止ま", "どこに泊ま"), ("べっそう", "とまってい", "止まってい", "泊まってい"),
        ("かみんしつ", "とまる", "止まる", "泊まる"), ("のせてあげ", "のせてあげ", "^載せてあげ", "乗せてあげ"), ("のせてもら", "のせてもら", "^載せてもら", "乗せてもら"),
        ("のせてくれ", "のせてくれ", "^載せてくれ", "乗せてくれ"), ("かいせいだ", "かいせいだ", "^改正だ", "快晴だ"), ("てんとうせよ", "てんとうせよ", "転倒せよ", "点灯せよ"),
        ("なんだいも", "なんだいも", "^難題も", "何台も"), ("けいのおおきな", "けいのおおきな", "系の大きな", "径の大きな"), ("けいのちいさな", "けいのちいさな", "系の小さな", "径の小さな"),
        ("あいてい", "あいてい", "明いてい", "空いてい"), ("あいてる", "あいてる", "明いてる", "空いてる"), ("かげをうつし", "かげをうつし", "陰を移し", "影を映し"),
        ("みらーにうつ", "みらーにうつ", "ミラーに移", "ミラーに映"), ("ごうせんでこうふ", "ごうせんでこうふ", "交付", "甲府"), ("まいお", "まいお", "舞い下", "舞い降"),
        ("ながさにのば", "ながさにのば", "長さに延ば", "長さに伸ば"), ("あてのへんじ", "あてのへんじ", "当ての返事", "宛ての返事"), ("あてのてがみ", "あてのてがみ", "当ての手紙", "宛ての手紙"),
        ("をおろした", "をおろした", "を下した", "を下ろした"), ("くちをきく", "くちをきく", "口を聴く", "口を利く"), ("くちをきい", "くちをきい", "口を聴い", "口を利い"),
        // 道を生きな(がら/さい)だけ(我が道を生きる は変えない)
        ("くちをきか", "くちをきか", "口を聴か", "口を利か"), ("せつゆだけですみ", "せつゆだけですみ", "だけで住み", "だけで済み"), ("みちをいきな", "みちをいきな", "道を生きな", "道を行きな"),
        ("かいどうをいきな", "かいどうをいきな", "街道を生きな", "街道を行きな"), ("いでいき", "いでいき", "いで生き$", "いでいき"), ("んでいき", "んでいき", "んで生き$", "んでいき"),
        ("おだやかにのぞ", "おだやかにのぞ", "穏やかに除", "穏やかに覗"), ("ふぁいんだーをのぞ", "ふぁいんだーをのぞ", "Finderを", "ファインダーを"),
        // 両方向・原文は漢字 の一覧から(かな のまま、別の語に切れていたもの)
        ("るわけな", "るわけな", "る分けな", "るわけな"), ("たわけな", "たわけな", "た分けな", "たわけな"), ("いわけな", "いわけな", "い分けな", "いわけな"),
        ("につれていって", "につれていって", "につれて行って", "に連れて行って"), ("につれていって", "につれていって", "につれていって", "に連れていって"),
        ("ひっぱりだし", "ひっぱりだし", "引っ張りだし", "引っ張り出し"), ("ひっぱりだす", "ひっぱりだす", "引っ張りだす", "引っ張り出す"), ("ひっぱりださ", "ひっぱりださ", "引っ張りださ", "引っ張り出さ"),
        ("ひっぱりだせ", "ひっぱりだせ", "引っ張りだせ", "引っ張り出せ"), ("ざかをおりき", "ざかをおりき", "坂をおり切", "坂を下り切"),
        ("はじめてきた", "はじめてきた", "^始めてきた", "初めて来た"), ("はじめてきました", "はじめてきました", "^始めてきました", "初めて来ました"),
        ("といえばいい", "といえばいい", "といえばいい", "と言えばいい"), ("のうえにおいて", "のうえにおいて", "の上において", "の上に置いて"), ("だといった", "だといった", "だといった$", "だと言った"),
        ("といっただけ", "といっただけ", "といっただけ", "と言っただけ"), ("のうただった", "のうただった", "のうただった", "の歌だった"),
        ("おれは", "おれは", "^おれは", "俺は"), ("おれが", "おれが", "^おれが", "俺が"), ("おれの", "おれの", "^おれの", "俺の"), ("おれも", "おれも", "^おれも", "俺も"),
        ("おれたち", "おれたち", "^おれたち", "俺たち"), ("おれに", "おれに", "^おれに", "俺に"), ("おれを", "おれを", "^おれを", "俺を"),
        // カタカナ等の割り込み・数字 の一覧から
        ("かさねてなみ", "かさねてなみ", "重ねてな実", "重ねて波"), ("かねのかか", "かねのかか", "金の掛か", "金のかか"), ("ぱららん", "ぱららん", "パラ欄", "パララン"),
        // たくさん の意味の いっぱい(壁まで1杯に/ボトルに1杯あった/体に1杯詰まって だった)。帰りに1杯/最後に1杯 は変えないよう、後ろの動詞まで見る
        ("よっかかいつか", "よっかかいつか", "4日か五日", "4日か5日"), ("くさやはな", "くさやはな", "草や鼻", "草や花"), ("いっぱいに", "いっぱいに", "1杯に", "いっぱいに"),
        ("にいっぱいあ", "にいっぱいあ", "に1杯あ", "にいっぱいあ"), ("にいっぱいつま", "にいっぱいつま", "に1杯詰ま", "にいっぱい詰ま"), ("にいっぱいはい", "にいっぱいはい", "に1杯入", "にいっぱい入"),
        ("このふたつき", "このふたつき", "この二月", "このふた月"),
        // 原文はかな・変換は漢字 の一覧から(かな→漢字 の対が 1〜2 回しか出ないものを全部見た。付属の語が漢字になった形)
        ("てもくれな", "てもくれな", "ても暮れな", "てもくれな"), ("てくれな", "てくれな", "て暮れな", "てくれな"), ("してて", "してて", "して手$", "してて"),
        ("すぎず", "すぎず", "すぎ図$", "すぎず"), ("ついでだ", "ついでだ", "次いでだ", "ついでだ"), ("しきりに", "しきりに", "仕切りに", "しきりに"),
        ("ほんのちいさな", "ほんのちいさな", "本の小さな", "ほんの小さな"), ("もみあげ", "もみあげ", "^も見上げ", "もみあげ"), ("おとがし", "おとがし", "音貸し$", "音がし"),
        ("がちかちかし", "がちかちかし", "勝ち勝ち貸し", "がちかちかし"), ("へくねり", "へくねり", "区練り", "くねり"), ("にゅういんさき", "にゅういんさき", "入院さ気", "入院先"),
        ("やってき", "やってき", "やって機$", "やって来"), ("どうしてる", "どうしてる", "^同してる", "どうしてる"), ("してこいと", "してこいと", "して恋と", "して来いと"),
        ("さようでござ", "さようでござ", "作用でござ", "左様でござ"), ("がらすのはまった", "がらすのはまった", "のは待った", "の嵌まった"), ("ひかりかた", "ひかりかた", "光型", "光り方"),
        ("ばねをきかせ", "ばねをきかせ", "ばねを聞かせ", "バネを利かせ"), ("ぶんまわ", "ぶんまわ", "ぶン回", "ぶん回"), ("にーぐりっぷ", "にーぐりっぷ", "にーグリップ", "ニーグリップ"),
        ("かーぺっと", "かーぺっと", "かーペット", "カーペット"), ("ましーん", "ましーん", "まシーン", "マシーン"), ("ぞくぞくす", "ぞくぞくす", "続々す", "ぞくぞくす"),
        ("ぞくぞくし", "ぞくぞくし", "続々し", "ぞくぞくし"), ("おんなのこばかり", "おんなのこばかり", "女の小計", "女の子ばかり"), ("しがいがあ", "しがいがあ", "し害があ", "しがいがあ"),
        ("なんかとは", "なんかとは", "何かとは", "なんかとは"), ("あたまのなかまで", "あたまのなかまで", "頭の仲間で", "頭の中まで"), ("いつもなかに", "いつもなかに", "いつ最中に", "いつも中に"),
        ("こうしなさい", "こうしなさい", "^抗しなさい", "こうしなさい"), ("のてっぺん", "のてっぺん", "の鉄片", "のてっぺん"), ("みちをいくひと", "みちをいくひと", "道を幾人", "道を行く人"),
        ("しょうがねえ", "しょうがねえ", "省が姉", "しょうがねえ"), ("くほうの", "くほうの", "く法の", "く方の"), ("るほうの", "るほうの", "る法の", "る方の"),
        ("たほうの", "たほうの", "た法の", "た方の"), ("たたみにね", "たたみにね", "畳みに寝", "畳に寝"), ("をしにき", "をしにき", "を死に来", "をしに来"),
        ("をしにい", "をしにい", "を死に行", "をしに行"), ("にまたがり", "にまたがり", "に又借り$", "にまたがり"), ("ばつのわる", "ばつのわる", "罰の悪", "ばつの悪"),
        ("せやしない", "せやしない", "せ養い", "せやしない"), ("そこにすわ", "そこにすわ", "底に座", "そこに座"), ("そうにちがいな", "そうにちがいな", "^層に違いな", "そうに違いな"),
        ("のうらやぴ", "のうらやぴ", "裏谷ピ", "裏やピ"), ("ばかりしてい", "ばかりしてい", "ばか利してい", "ばかりしてい"), ("ばいになっ", "ばいになっ", "這いに鳴っ", "這いになっ"),
        ("がわりになっ", "がわりになっ", "が割りに鳴っ", "代わりになっ"), ("おまえんとこ", "おまえんとこ", "尾間円とこ", "お前んとこ"), ("ちがわねえ", "ちがわねえ", "地川姉", "違わねえ"),
        ("あまりいない", "あまりいない", "あまり以内", "あまりいない"), ("ばいでまわる", "ばいでまわる", "バイ出回る", "バイで回る"), ("ことさら", "ことさら", "事さら", "ことさら"),
        ("ちょうへいき", "ちょうへいき", "庁平気$", "庁へ行き"), ("めにつく", "めにつく", "目に就く", "目につく"), ("なかがいい", "なかがいい", "仲買い", "仲がいい"),
        ("ひっぱりこ", "ひっぱりこ", "引っ張り混", "引っ張り込"), ("ぐんとふか", "ぐんとふか", "軍と深", "ぐんと深"), ("めちゃめちゃ", "めちゃめちゃ", "目茶目茶", "めちゃめちゃ"),
        ("さーたちに", "さーたちに", "サー質に", "サーたちに"), ("おおいつく", "おおいつく", "大井尽", "覆い尽く"), ("でっくわ", "でっくわ", "出っ会", "出っくわ"),
        ("えんくらいはら", "えんくらいはら", "円蔵射払", "円くらい払"), ("はまともに", "はまともに", "浜ともに", "はまともに"), ("うたんびに", "うたんびに", "う耽美に", "うたんびに"),
        ("にしたにちがいな", "にしたにちがいな", "に下に違いな", "にしたに違いな"), ("もっていきかた", "もっていきかた", "持って活き方", "持っていき方"), ("あげどきが", "あげどきが", "上げ土器が", "上げ時が"),
        ("のですって", "のですって", "ので吸って", "のですって"), ("にもたれか", "にもたれか", "に凭れ掛", "にもたれか"), ("しあいながら", "しあいながら", "し会いながら", "し合いながら"),
        ("いるかってんだ", "いるかってんだ", "いる買ってんだ", "いるかってんだ"), ("ぶちあた", "ぶちあた", "打ち当た", "ぶち当た"), ("よかったら", "よかったら", "^よ買ったら", "よかったら"),
        ("あたりにひと", "あたりにひと", "^当たりに人", "あたりに人"), ("おじぎ", "おじぎ", "御辞儀", "お辞儀"),
        // 後ろに従う ついてくる/ついていく は 付(語だけのとき 着いてくる/着いていった が先頭だった。着いていた は変えない)
        ("ついてく", "ついてく", "^着いてく", "付いてく"), ("ついてき", "ついてき", "^着いてき", "付いてき"), ("ついてこ", "ついてこ", "^着いてこ", "付いてこ"),
        ("ついていっ", "ついていっ", "^着いていっ", "付いていっ"), ("ついていく", "ついていく", "^着いていく", "付いていく"), ("ついていき", "ついていき", "^着いていき", "付いていき"),
        ("ついていけ", "ついていけ", "^着いていけ", "付いていけ"), ("ついていこ", "ついていこ", "^着いていこ", "付いていこ"), ("ついていか", "ついていか", "^着いていか", "付いていか"),
        // 離し(連用形で止まる形)は辞書の読み はなし に無いので、手/目/レバー の後ろだけ差し替える
        ("てをはなし", "はなし", "手を話し$", "手を離し"), ("めをはなし", "はなし", "目を話し$", "目を離し"),
        // 無く は かな(遠慮無く/蛇口が無く/危なげ無く/頓着無く だった)。同音語の減点で 無く を下げると 泣く/鳴く に替わった(危なげ泣く/頓着鳴く)ので、
        // 入力の終わりの 無く と、よくある名詞の後ろだけ差し替える。無くなる/無くす/無くて は変えない
        ("なく", "なく", "無く$", "なく"), ("えんりょなく", "えんりょなく", "遠慮無く", "遠慮なく"), ("あぶなげなく", "あぶなげなく", "危なげ無く", "危なげなく"),
        ("しまりなく", "しまりなく", "締まり無く", "締まりなく"), ("ようしゃなく", "ようしゃなく", "容赦無く", "容赦なく"), ("まちがいなく", "まちがいなく", "間違い無く", "間違いなく"),
        ("かぎりなく", "かぎりなく", "限り無く", "限りなく"), ("しかたなく", "しかたなく", "仕方無く", "仕方なく"), ("もんだいなく", "もんだいなく", "問題無く", "問題なく"),
        ("とんちゃくなく", "とんちゃくなく", "頓着無く", "頓着なく"),
        // 居る を下げた(multiClauseHomophoneDemotionsByReading)ので、助詞 に で始まる断片が に射る にならないように
        // 4217: 小説の検査の残り(語の違い)。丸い実が(丸意味が だった)、明るい日の中(明るい火の中 だった)、ぼくを見て言った(見て行った だった)、
        // かっと陽が照りつけ(4211 の かっと照る と同じ)。動詞+ように言った(早く帰るように言った。入力の終わりだけ。いつものように行った は変えない)
        ("まるいみが", "まるいみが", "丸意味が", "丸い実が"), ("あかるいひのなか", "あかるいひのなか", "明るい火の", "明るい日の"),
        ("ぼくをみていった", "ぼくをみていった", "を見て行った", "を見て言った"), ("かっとひがて", "かっとひがて", "^カッと", "かっと"),
        ("るようにいった", "るようにいった", "るように行った$", "るように言った"), ("ないようにいった", "ないようにいった", "ないように行った$", "ないように言った"),
        // 階に住む(じゅうごかいにすんでいる が 15回に住んでいる だった。数+かい は 回 が先で、住む の前だけ 階 に。4218)
        ("かいにすん", "かいにすん", "回に住ん", "階に住ん"), ("かいにすむ", "かいにすむ", "回に住む", "階に住む"),
        ("ごかいにすん", "ごかいにすん", "誤解に住ん", "5階に住ん"), ("ごかいにすむ", "ごかいにすむ", "誤解に住む", "5階に住む"),
        // 階建ての山車(にかいだてのだし。かなの数詞+階建て を 1 語に組むようにしたら 2階建てのだし になった。4218)
        ("かいだてのだし", "だし", "階建てのだし", "階建ての山車"),
        // 発話の 言う(おおごえでいう が 大声でいう、おおごえでいった が 大声で行った、きらくにいうけれど が 気楽にいうけれど だった。
        // にほんでいうところの のような言い回しは手がかりに入れない。4220)
        ("こえでいう", "こえでいう", "声でいう", "声で言う"), ("ごえでいう", "ごえでいう", "声でいう", "声で言う"),
        ("こえでいっ", "こえでいっ", "声で行っ", "声で言っ"), ("ごえでいっ", "ごえでいっ", "声で行っ", "声で言っ"),
        ("くちでいう", "くちでいう", "口でいう", "口で言う"), ("きらくにいう", "きらくにいう", "気楽にいう", "気楽に言う"),
        ("かんたんにいう", "かんたんにいう", "簡単にいう", "簡単に言う"), ("しょうじきにいう", "しょうじきにいう", "正直にいう", "正直に言う"),
        // ひとことでいう/いえば も 言う(ひとことでいうと だけが 言う だった)、ほんのひとこと が 本の一言 だった(4221)
        ("ひとことでいう", "ひとことでいう", "一言でいう", "一言で言う"), ("ひとことでいえ", "ひとことでいえ", "一言でいえ", "一言で言え"),
        ("ほんのひとこと", "ほんのひとこと", "本の", "ほんの"),
        // 数字の無い まんぼん も 万本(万ボン/マンボン だけだった。4221、ユーザ報告)
        ("まんぼん", "まんぼん", "^万ボン", "万本"),
        // 抹茶+や の加点(4221)を まっちゃやだ には効かせない
        ("まっちゃやだ", "まっちゃやだ", "抹茶やだ", "待っちゃやだ"),
        // 約+万・億 の数(やくいちまんぼん が 役1万本。4221)
        ("やくいちまん", "やく", "^役1万", "約1万"), ("やくいちおく", "やく", "^役1億", "約1億"),
        // 距離をきろ は キロ(距離を着ろ だった。文の終わりだけ。4222、ユーザ指定)
        ("きょりをきろ", "きょりをきろ", "距離を着ろ$", "距離をキロ"),
        // 単位・範囲+きゅう は 級(3000メートル九/百トン九 だった。3メートル九十 のように数が続くときは変えない。4222、ユーザ指定)
        ("めーとるきゅう", "きゅう", "メートル九$", "メートル級"), ("めーとるきゅうの", "きゅうの", "メートル九の", "メートル級の"),
        ("めーとるきゅう", "きゅう", "メートル宮", "メートル級"),
        ("とんきゅう", "きゅう", "トン九$", "トン級"), ("とんきゅうの", "きゅうの", "トン九の", "トン級の"), ("とんきゅう", "きゅう", "トン宮", "トン級"),
        ("せかいきゅう", "きゅう", "世界九$", "世界級"), ("せかいきゅうの", "きゅうの", "世界九の", "世界級の"), ("せかいきゅう", "きゅう", "世界宮", "世界級"),
        // が+ふと(両足ガフと止まった だった。4222、ユーザ指定)
        ("がふと", "ふと", "ガフと", "がふと"),
        // 動詞の終止形に が好き/が嫌い/がいる は続かないので 蛙(私は帰るが好き だった。4222、ユーザ指定)
        ("かえるがすき", "かえる", "帰るが好き", "蛙が好き"), ("かえるがすき", "かえる", "変えるが好き", "蛙が好き"),
        ("かえるがきらい", "かえる", "帰るが嫌い", "蛙が嫌い"), ("かえるがきらい", "かえる", "変えるが嫌い", "蛙が嫌い"),
        ("かえるがいる", "かえる", "帰るがいる", "蛙がいる"), ("かえるがいる", "かえる", "変えるがいる", "蛙がいる"),
        ("かえるがいた", "かえる", "帰るがいた", "蛙がいた"), ("かえるがいた", "かえる", "変えるがいた", "蛙がいた"),
        ("かえるのこ", "かえる", "変えるの子", "蛙の子"), ("かえるのこ", "かえる", "帰るの子", "蛙の子"),
        ("かえるをみ", "かえる", "変えるを見", "蛙を見"), ("かえるをみ", "かえる", "帰るを見", "蛙を見"),
        // かえるもいる/もいた(もいる が 1 語で立つので、終止形+も の減点(4237)が届かない)
        ("かえるもいる", "かえる", "変えるもいる", "蛙もいる"), ("かえるもいる", "かえる", "帰るもいる", "蛙もいる"),
        ("かえるもいた", "かえる", "変えるもいた", "蛙もいた"), ("かえるもいた", "かえる", "帰るもいた", "蛙もいた"),
        // 〜ねえ の書き間違い(イカねえよ/行けねえ/省がねえ/思いわねえ だった。4224)
        ("いかねえ", "いかねえ", "イカねえ", "行かねえ"), ("いけねえ", "いけねえ", "^行けねえ", "いけねえ"), ("しょうがねえ", "しょうがねえ", "省がねえ", "しょうがねえ"),
        ("おもいわねえ", "おもいわねえ", "^思いわねえ", "重いわねえ"), ("わかんねえ", "わかんねえ", "湧かんねえ", "わかんねえ"), ("なんねえ", "なんねえ", "^何ねえ$", "なんねえ"),
        ("かわねえよ", "かわねえ", "^川ねえ", "買わねえ"), ("もたねえよ", "もたねえ", "^モタねえ", "持たねえ"), ("はなさねえよ", "はなさねえ", "^はなさねえ", "話さねえ"),
        ("かからねえよ", "かからねえ", "^課からねえ", "かからねえ"), ("ゆるさねえ", "ゆるさねえ", "緩さねえ", "許さねえ"), ("よめねえよ", "よめねえ", "^嫁ねえ", "読めねえ"),
        ("なってまして", "なってまして", "なって摩して", "なってまして"),
        // ラテン文字が先(単独の Android/Microsoft と同じ。4225)
        ("あんどろいどなんだ", "あんどろいど", "アンドロイド", "Android"), ("まいくろそふとだ", "まいくろそふと", "マイクロソフト", "Microsoft"),
        ("すまねえな", "すまねえな", "^住まねえな", "すまねえな"), ("にしばる", "にしばる", "西原$", "に縛る"),
        // し中 は無い語。市中 と続くのが普通の語の前は 市中、ほかは 支柱(し中の薬局/し中に引き回す/し中韓戦 だった。4224)
        ("しちゅうのやっきょく", "しちゅう", "^し中", "市中"), ("しちゅうのびょういん", "しちゅう", "^し中", "市中"), ("しちゅうのぎんこう", "しちゅう", "^し中", "市中"),
        ("しちゅうにひ", "しちゅう", "^し中", "市中"), ("しちゅうかんせん", "しちゅうかんせん", "し中韓戦", "市中感染"),
        ("しちゅうの", "しちゅう", "^し中", "支柱"), ("しちゅうに", "しちゅう", "^し中", "支柱"),
        // 宗教の名+との関係/との違い は 教+と(教徒の関係 だった。4224)
        ("きょうとのかんけい", "きょうとの", "教徒の", "教との"), ("きょうとのちがい", "きょうとの", "教徒の", "教との"),
        // 教徒 を 1 語で足したので、宗教の名を と で並べる形と 〜教という が 教徒キリスト教/教徒いう になった(4224)
        ("きょうという", "きょうという", "教徒いう", "教という"),
        ("きょうときりすと", "きょうときりすと", "教徒キリスト", "教とキリスト"),
        ("きょうといすら", "きょうといすら", "教徒イスラ", "教とイスラ"),
        ("きょうとぶっきょう", "きょうとぶっきょう", "教徒仏教", "教と仏教"),
        ("きょうとひん", "きょうとひん", "教徒ヒン", "教とヒン"),
        ("きょうとゆだや", "きょうとゆだや", "教徒ユダヤ", "教とユダヤ"),
        ("きょうとかとり", "きょうとかとり", "教徒カトリ", "教とカトリ"),
        ("きょうとしんとう", "きょうとしんとう", "教徒神道", "教と神道"),
        // 昔の刑の名の後ろの けい は 刑(磔の計/市中引き回しの計 だった。4224)
        ("はりつけのけい", "のけい", "の計", "の刑"), ("ひきまわしのけい", "のけい", "の計", "の刑"),
        // 手+と+体の部分(てと足/テト目/てとかお だった。4222、ユーザ指定)
        ("てとあし", "てとあし", "てと足", "手と足"), ("てとあし", "てとあし", "てと脚", "手と足"),
        ("てとかお", "てとかお", "^てとかお", "手と顔"),
        // 着ろ(はやくきろ が 早くキロ、さっさときろ が さっさとキロ だった。文の終わりだけ。4220)
        ("はやくきろ", "はやくきろ", "くキロ$", "く着ろ"), ("さっさときろ", "さっさときろ", "とキロ$", "と着ろ"), ("ちゃんときろ", "ちゃんときろ", "とキロ$", "と着ろ"),
        // 頭を乗せるのは 肩(かたにあたまをのせる が 方に頭を だった。4220 の確認中に見つけた)
        ("かたにあたま", "かたにあたま", "方に頭", "肩に頭"), ("かたにてを", "かたにてを", "方に手を", "肩に手を"),
        // 数+単位+超え(はちきろこえ が 8キロ声 だった。4220)
        ("きろこえ", "きろこえ", "キロ声", "キロ超え"), ("めーとるこえ", "めーとるこえ", "メートル声", "メートル超え"),
        ("ぐらむこえ", "ぐらむこえ", "グラム声", "グラム超え"), ("ぱーせんとこえ", "ぱーせんとこえ", "パーセント声", "パーセント超え"),
        // 未の刻(ひつじのこく が 羊の刻 だった。時刻の ひつじ は 未。4218)
        ("ひつじのこく", "ひつじのこく", "|羊の刻", "未の刻"),
        // 語幹をカタカナにした動詞の形(ぼやけている が ボヤけている、文の中の ふらつく が フラつく)。語だけの ぼやける/ふらつく は かな が先頭。
        // 同音語の減点だと かな の形が候補に残らなかったので、書き換えで。俗語の イカれてる はカタカナのまま(4112 のテストで守っている)
        ("ぼやけ", "ぼやけ", "ボヤけ", "ぼやけ"), ("ふらつ", "ふらつ", "フラつ", "ふらつ"),
        // 異音が出る/異音がする(いおんはでていない が イオンは出ていない だった)。語の頭だけ(マイナスイオンが出る は変えない)。
        // 出来た(イオンができた)を巻き込まないよう、出る/する の活用の形を並べる
        ("いおんがでる", "いおんがでる", "|イオンが出る", "異音が出る"), ("いおんがでて", "いおんがでて", "|イオンが出て", "異音が出て"),
        ("いおんがでた", "いおんがでた", "|イオンが出た", "異音が出た"), ("いおんはでて", "いおんはでて", "|イオンは出て", "異音は出て"),
        ("いおんがする", "いおんがする", "|イオンがする", "異音がする"), ("いおんがして", "いおんがして", "|イオンがして", "異音がして"),
        ("いおんがした", "いおんがした", "|イオンがした", "異音がした"),
        // 4216: 冗談はやめて が 冗談早めて(は を 早めて が取る。それ/タバコ/喧嘩+はやめて は元から正しい)、文頭の かな+と+漢字 は 仮名と漢字
        // (かなとかんじ が かなと感じ。文頭の かな は終助詞ではない。なんでかなと の確認で見つけた)
        ("じょうだんはやめ", "じょうだんはやめ", "冗談早め", "冗談はやめ"), ("じょうだんはやめ", "じょうだんはやめ", "冗談速め", "冗談はやめ"),
        ("かなとかんじ", "かなとかんじ", "^かなと感じ", "仮名と漢字"), ("かなとかんじ", "かなとかんじ", "^かなと漢字", "仮名と漢字"),
        // 連体の形の後ろの とこ を かな にした(multiClauseFunctionWordRivalCost)ので、の の後ろの 床の間 は戻す(部屋のとこの間 になった)
        ("とこのま", "とこのま", "とこの間", "床の間"),
        // においがし/感じがし の し(が の後ろは これが詩 もあるので規則にせず、よくある名詞だけ)
        ("においがし", "においがし", "が詩$", "がし"), ("かんじがし", "かんじがし", "が詩$", "がし"),
        ("にいる", "にいる", "^に射る", "にいる"), ("ふりむき", "ふりむき", "振りむき", "振り向き"), ("さんしゅうをおえ", "さんしゅうをおえ", "サン州を終え", "3周を終え"),
        ("ればーをはなし", "はなし", "レバーを話し$", "レバーを離し"), ("ゆびをはなし", "はなし", "指を話し$", "指を離し"), ("したはらをはなす", "したはらをはなす", "下腹を話す", "下腹を離す"),
        // 腕を…に伸ばす(みぎうでをおおきくひだりにのばした が 延ばした。腕 と のばす の間に語が挟まると連語の表が届かない)
        ("うでを", "にのば", "に延ば", "に伸ば"),
        // 走るコースの ライン(語だけの らいん は LINE が先。4214 の 白いライン/ラインが引いて の続き)
        ("らいんをえら", "らいんをえら", "LINEを選", "ラインを選"), ("らいんのとりかた", "らいんのとりかた", "LINEの取り方", "ラインの取り方"), ("はしるらいん", "はしるらいん", "走るLINE", "走るライン"),
        ("おなじらいん", "おなじらいん", "同じLINE", "同じライン"), ("にらいんをと", "にらいんをと", "にLINEを取", "にラインを取"), ("ただしいらいん", "ただしいらいん", "正しいLINE", "正しいライン"),
        ("というらいんから", "というらいんから", "というLINEから", "というラインから"), ("とおりのらいん", "とおりのらいん", "通りのLINE", "通りのライン"), ("せいかくならいん", "せいかくならいん", "正確なLINE", "正確なライン"),
    ] + kawasakiMotorcycleRewrites
    // かわさき+オートバイの語は カワサキ(メーカー名)に(4107、ユーザ指定)。かわさき は 川崎 が先頭で、型番(Z900RS)は後から打つので
    // 手がかりにできない。同じ未確定の中で オートバイの語がすぐ後ろに続くときだけ差し替える(川崎の駅で/川崎で乗り換える/川崎市 は
    // 変えない)。小説の全文の検査で カワサキ が 川崎 になった断片が 148
    static let kawasakiMotorcycleRewrites: [(cue: String, targetReading: String, from: String, to: String)] = {
        let parts: [(reading: String, surface: String)] = [
            ("おーとばい", "オートバイ"), ("ばいく", "バイク"), ("えんじん", "エンジン"), ("はいきおん", "排気音"), ("しゃたい", "車体"),
            ("みらー", "ミラー"), ("たんく", "タンク"), ("ねんりょうたんく", "燃料タンク"), ("あくせる", "アクセル"), ("はんどる", "ハンドル"),
            ("しーと", "シート"), ("まふらー", "マフラー"), ("ななはん", "ナナハン"), ("しんどう", "振動"), ("せいのう", "性能"),
        ]
        var rules: [(cue: String, targetReading: String, from: String, to: String)] = parts.map {
            (cue: "かわさきの" + $0.reading, targetReading: "かわさきの" + $0.reading, from: "川崎の" + $0.surface, to: "カワサキの" + $0.surface)
        }
        // またがる/乗る/とめる(かわさきにまたがり が 川崎に又借り、かわさきにのった が 川崎に乗った)
        for (reading, from, to) in [
            ("かわさきにまたが", "川崎に又借り", "カワサキにまたがり"), ("かわさきにまたが", "川崎にまたが", "カワサキにまたが"),
            ("かわさきにまたが", "川崎に跨", "カワサキに跨"),
            ("かわさきにの", "川崎に乗", "カワサキに乗"),
            ("かわさきをとめ", "川崎をとめ", "カワサキをとめ"), ("かわさきをとめ", "川崎を止め", "カワサキを止め"),
            ("かわさきをとめ", "川崎を停め", "カワサキを停め"),
            // 持つ/押す/走らせる/乗った/横倒し/全重量/で来た/で走る(小説の検査 カタカナ等の割り込み。4206、ユーザ指定)
            ("かわさきをもっ", "川崎を持っ", "カワサキを持っ"), ("かわさきをおさ", "川崎を押さ", "カワサキを押さ"),
            ("かわさきをおし", "川崎を押し", "カワサキを押し"), ("かわさきをはしらせ", "川崎を走らせ", "カワサキを走らせ"),
            ("のったかわさき", "乗った川崎", "乗ったカワサキ"), ("よこだおしになるかわさき", "横倒しになる川崎", "横倒しになるカワサキ"),
            ("かわさきのぜんじゅうりょう", "川崎の全重量", "カワサキの全重量"), ("かわさきできた", "川崎できた", "カワサキで来た"),
            ("かわさきできた", "川崎で来た", "カワサキで来た"), ("かわさきではし", "川崎で走", "カワサキで走"),
            // 始動/ホーン/タンデム/蛇行/点検/駐車場/歩道/ツーリング ほか(小説の検査の残り。4215)。倒れる/見る/移動させる は人の 川崎 と紛れるので入れない
            ("かわさきをしどう", "川崎を始動", "カワサキを始動"), ("かわさきのほーん", "川崎のホーン", "カワサキのホーン"),
            ("かわさきにたんでむ", "川崎にタンデム", "カワサキにタンデム"), ("かわさきをだこう", "川崎を蛇行", "カワサキを蛇行"),
            ("かわさきのてんけん", "川崎の点検", "カワサキの点検"), ("かわさきとやまは", "川崎とヤマハ", "カワサキとヤマハ"),
            ("ちゅうしゃじょうにかわさき", "駐車場に川崎", "駐車場にカワサキ"), ("かわさきをちゅうしゃじょう", "川崎を駐車場", "カワサキを駐車場"),
            ("つーりんぐにかわさき", "ツーリングに川崎", "ツーリングにカワサキ"), ("かわさきにとってはちょうていそく", "川崎にとっては超低速", "カワサキにとっては超低速"),
            // ぼくの/俺の+かわさき は自分のオートバイ(土地の 川崎 に ぼくの は付けにくい。オートバイの語が後ろに無い形だが、小説の検査で 11 行)
            ("かわさきにばんぱー", "川崎にバンパー", "カワサキにバンパー"), ("ぼくのかわさき", "ぼくの川崎", "ぼくのカワサキ"),
            ("おれのかわさき", "俺の川崎", "俺のカワサキ"), ("おれのかわさき", "おれの川崎", "おれのカワサキ"),
            ("ほどうにかわさきを", "歩道に川崎を", "歩道にカワサキを"), ("かわさきをほどうに", "川崎を歩道に", "カワサキを歩道に"),
            ("じょこうするかわさき", "徐行する川崎", "徐行するカワサキ"), ("はしっていくかわさき", "走っていく川崎", "走っていくカワサキ"),
            ("かわさきにしゃたい", "川崎に車体", "カワサキに車体"), ("かわさきのぜんぽう", "川崎の前方", "カワサキの前方"),
            // 乗り物としてしか読めない形(4217): かわさきで+行き先へ/に(川崎で会社へ行く は土地の文にならない)、一体、どの部分、大きさと重量、
            // 後部、うしろに積む、荷物を降ろす、寝かせる。倒れる/ひっくり返る/見る は人の 川崎 と紛れるので入れない
            ("かわさきでかいしゃへ", "川崎で会社へ", "カワサキで会社へ"), ("かわさきでがっこうへ", "川崎で学校へ", "カワサキで学校へ"),
            ("かわさきでとうきょうに", "川崎で東京に", "カワサキで東京に"), ("かわさきといったい", "川崎と一体", "カワサキと一体"),
            ("かわさきとぼくとがかんぺきにいったい", "川崎とぼくとが完璧に一体", "カワサキとぼくとが完璧に一体"),
            ("かわさきのどのぶぶん", "川崎のどの部分", "カワサキのどの部分"), ("かわさきのおおきさとじゅうりょう", "川崎の大きさと重量", "カワサキの大きさと重量"),
            ("かわさきのこうぶ", "川崎の後部", "カワサキの後部"), ("かわさきのうしろにつんで", "川崎のうしろにつんで", "カワサキのうしろにつんで"),
            ("かわさきのうしろにつんで", "川崎の後ろに積んで", "カワサキの後ろに積んで"), ("かわさきからにもつを", "川崎から荷物を", "カワサキから荷物を"),
            ("かわさきをねかせ", "川崎を寝かせ", "カワサキを寝かせ"),
            // 手に入れる(土地や人は手に入れない)。排気量の数字が付く形(かわさきの650)は、数字が読みに入らず かわさきの だけが渡るので手がかりにできない
            ("かわさきをてにいれ", "川崎を手に入れ", "カワサキを手に入れ"),
        ] {
            rules.append((cue: reading, targetReading: reading, from: from, to: to))
        }
        return rules
    }()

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

    // 文の頭の読みごとの、頭の表記の並び(3855、ユーザ指定)。先頭の候補の頭がこの表記のどれかなら、頭を並びの順に
    // 差し替えた形を先頭から並べる(後ろは先頭の候補のまま)。はしのほうがいいね が 橋の方がいいね、橋野ほうがいいね、
    // 橋のほうがいいね、端の方がいいね… だった(端/箸/橋 のどれか決められず、比べる ほう はかなが先)
    static let leadingSurfaceOrdersByReadingPrefix: [(readingPrefix: String, surfaces: [String])] = [
        // ちらつく は活用しても文末の語が付いても かな を先に(ちらつくよ/ちらつくようです/ちらついた が 散らつく… だった。4255、ユーザ指定)
        ("ちらつ", ["ちらつ", "散らつ"]),
        // きょうよう+する/できる は 共用/強要/供用 の順(4101、ユーザ指定)。きょうようできる が 供用できる、きょうようできますか が
        // 強要できますか 先頭で、形ごとに並びが違った(語だけの きょうよう は 教養 が先頭。教養 はサ変でないのでここには入れない)
        ("きょうようす", ["共用す", "強要す", "供用す"]),
        ("きょうようし", ["共用し", "強要し", "供用し"]),
        ("きょうようでき", ["共用でき", "強要でき", "供用でき"]),
        ("きょうようさ", ["共用さ", "強要さ", "供用さ"]),
        ("きょうようせ", ["共用せ", "強要せ", "供用せ"]),
        // わけでした(訳でした が先だった。わけです/わけだった は かな が先)、山分け(山わけ だった)(4253)
        ("わけでした", ["わけでした", "訳でした", "分けでした"]), ("わけだろう", ["わけだろう", "訳だろう", "分けだろう"]), ("わけでしょう", ["わけでしょう", "訳でしょう", "分けでしょう"]),
        ("やまわけ", ["山分け", "山わけ"]),
        // 人気(ひとけ)がない/のない(人怪我ない だった。4253)
        ("ひとけがな", ["人気がな", "人けがな"]), ("ひとけのな", ["人気のな", "人けのな"]), ("ひとけがあ", ["人気があ", "人けがあ"]),
        // 貼るだけ(春だけ が先だった。文の途中の 今年の春だけ は変えない。4251、ユーザ指定)
        ("はるだけ", ["貼るだけ", "春だけ", "張るだけ"]),
        ("はしのほう", ["端のほう", "箸のほう", "橋のほう", "端の方", "箸の方", "橋の方"]),
        // おみやげ+助詞 で始まる文は、語だけの並び(おみやげ、お土産)と同じ順に(おみやげでもってって は おみやげで持ってって、お土産で持ってって。
        // 文の頭では お土産 が先だった。4113、ユーザ指定)。お土産屋さん のような複合語は変えない
        ("おみやげで", ["おみやげで", "お土産で"]), ("おみやげを", ["おみやげを", "お土産を"]), ("おみやげに", ["おみやげに", "お土産に"]),
        ("おみやげが", ["おみやげが", "お土産が"]), ("おみやげは", ["おみやげは", "お土産は"]), ("おみやげも", ["おみやげも", "お土産も"]),
        ("おみやげの", ["おみやげの", "お土産の"]),
        // しかが/しかを… で始まる文は 鹿、歯科、市価 を先に(しかがたべた が しかが食べた だった。語だけの しかが は表示の並びで 鹿が が
        // 先頭(4103)なのに、文の頭では かなの し+か+が の鎖が勝っていた。かなの形は後ろに残る。しかで…(しかできない)は入れない。
        // 4110、ユーザ報告)
        ("しかが", ["鹿が", "歯科が", "市価が", "しかが"]), ("しかを", ["鹿を", "歯科を", "市価を", "しかを"]),
        ("しかは", ["鹿は", "歯科は", "市価は", "しかは"]), ("しかに", ["鹿に", "歯科に", "市価に", "しかに"]),
        ("しかの", ["鹿の", "歯科の", "市価の", "しかの"]),
        // 言い回しの検査(4103)。活用の形で並びが崩れていたもの:
        // あえない/あえなかった が 和えない/和えなかった、あえます が 逢えます 先頭(あう/あえば/あおう は 会う が先頭)。
        // あえなく(敢え無く)/あえて(敢えて)を巻き込まないよう、形ごとに書く。語だけの あえる は seed で 会える を先頭に(4106、ユーザ指定)
        ("あえない", ["会えない", "逢えない", "あえない", "和えない"]), ("あえなか", ["会えなか", "逢えなか", "あえなか", "和えなか"]),
        ("あえま", ["会えま", "逢えま", "あえま", "和えま"]), ("あえた", ["会えた", "逢えた", "和えた"]),
        // おこられる/おこられた が 起こられる/起こられた 先頭、おこられちゃった がかな先頭(受け身の おこられる は 怒られる)
        ("おこられ", ["怒られ", "おこられ", "起こられ"]),
        // こられなかった が こられなかった、凝られなかった… で 来られなかった が 5 番め(こられない は 来られない が先頭)
        ("こられ", ["来られ", "こられ"]),
        // いかなきゃ/いかなくちゃ がかな先頭(いかなくて は 行かなくて が先頭)
        ("いかなきゃ", ["行かなきゃ", "いかなきゃ"]), ("いかなくちゃ", ["行かなくちゃ", "いかなくちゃ"]),
        // いきなさい が 生きなさい 先頭(いきな は 行きな が先頭)
        ("いきなさ", ["行きなさ", "生きなさ"]), ("いきなよ", ["行きなよ", "生きなよ"]),
        // 言い+忘れる/づらい/にくい/やすい は 言い を先に(いい忘れました/いいにくい が先頭だった。語だけの いう はかなが先頭のまま)
        ("いいわすれ", ["言い忘れ", "いい忘れ"]),
        ("いいづらい", ["言いづらい", "いいづらい"]), ("いいづらく", ["言いづらく", "いいづらく"]), ("いいづらか", ["言いづらか", "いいづらか"]),
        ("いいにくい", ["言いにくい", "いいにくい"]), ("いいにくく", ["言いにくく", "いいにくく"]), ("いいにくか", ["言いにくか", "いいにくか"]),
        ("いいやすい", ["言いやすい", "いいやすい"]), ("いいやすく", ["言いやすく", "いいやすく"]), ("いいやすか", ["言いやすか", "いいやすか"]),
        // あえなく(敢え無く)はかなを先に(和えなく が先頭だった)
        ("あえなく", ["あえなく", "会えなく"]),
        // あついですね/あついね は 暑い を先に(語だけの あつい は 熱い、厚い、暑い の順のまま。4052)
        ("あついですね", ["暑いですね", "熱いですね", "厚いですね"]), ("あついね", ["暑いね", "熱いね", "厚いね"]),
        ("あついなあ", ["暑いなあ", "熱いなあ", "厚いなあ"]), ("あついよね", ["暑いよね", "熱いよね", "厚いよね"]),
        // はじめてなので がかな先頭(始めてなので は言わない)
        ("はじめてなの", ["初めてなの", "はじめてなの"]),
        // 体や気持ちの具合が すぐれない はかなが先(たいちょうがすぐれない が 体調が優れない、隊長が優れない、体調が勝れない の順だった。
        // 3864、ユーザ指定は 体調。同じ言い回しの 気分/顔色/健康/機嫌/具合 も揃える)。性能が優れない などはそのまま
        ("たいちょうがすぐれ", ["体調がすぐれ", "体調が優れ", "体調が勝れ"]),
        ("きぶんがすぐれ", ["気分がすぐれ", "気分が優れ", "気分が勝れ"]),
        ("かおいろがすぐれ", ["顔色がすぐれ", "顔色が優れ", "顔色が勝れ"]),
        ("けんこうがすぐれ", ["健康がすぐれ", "健康が優れ", "健康が勝れ"]),
        ("きげんがすぐれ", ["機嫌がすぐれ", "機嫌が優れ", "機嫌が勝れ"]),
        ("ぐあいがすぐれ", ["具合がすぐれ", "具合が優れ", "具合が勝れ"]),
        // ひとりいた は単独の ひとり の並び(1人、ひとり、一人)に合わせ、居た の形を続ける(一人板、1人板、一人いた、火取り板 だった。
        // ユーザ指定 3885)。いる/いて も頭の並びを揃える
        // おくれない(送れない が先頭)と同じ並びを なく の形にも(おくれなく、おくれなくなった が 遅れなく だった。ユーザ指定 3892)
        ("おくれなく", ["送れなく", "遅れなく"]), ("おくれなかった", ["送れなかった", "遅れなかった"]),
        // 単独の ひとり が かな 先頭になったので合わせる(4120、ユーザ指定)
        ("ひとりいた", ["ひとりいた", "1人いた", "一人いた", "ひとり居た", "1人居た", "一人居た"]),
        ("ひとりい", ["ひとりい", "1人い", "一人い"]),
        // かいろがあつい は 回路が熱い、懐炉が熱い、回路が厚い の順(回路が厚い、回路が熱い、回路が暑い だった。あつく/あつかった も同じ。
        // 4242、ユーザ指定)
        ("かいろがあつ", ["回路が熱", "懐炉が熱", "回路が厚"]),
        // 使い捨てカイロ は 熱い(カイロ+暑 の加点(4240、地名)で 使い捨てカイロが暑い になっていた。4242 の確認で見つけた)
        ("つかいすてかいろがあつ", ["使い捨てカイロが熱", "使い捨てカイロが暑", "使い捨てカイロが厚"]),
        ("つかいすてかいろはあつ", ["使い捨てカイロは熱", "使い捨てカイロは暑", "使い捨てカイロは厚"]),
        // みがなる は 実がなる を先に(見賀なる だった。4244、ユーザ指定)。実 を連語の表に載せると み の読みの文がどれも 実 に寄る
        // (みになる が 実になる、みがない が 実がない)ので、文の頭の なる の活用の形だけをここで決める(みがない/みがながい は 身 のまま)。
        // 文の中の 柿の実がなる/木に実がなる は 果樹+実 の組(multiClauseAcrossNoCollocationBonuses)で決まる
        ("みがなる", ["実がなる", "身がなる", "見賀なる"]), ("みがなっ", ["実がなっ", "身がなっ", "見賀なっ"]),
        ("みがなり", ["実がなり", "身がなり", "見賀なり"]), ("みがなら", ["実がなら", "身がなら", "見賀なら"]),
        ("みもなる", ["実もなる", "身もなる"]), ("みもなっ", ["実もなっ", "身もなっ"]),
        // 果樹+の+実+が+なる(かきのみがなる が 夏季のみが鳴る だった。の+み は助詞の のみ に負ける)
        ("かきのみがな", ["柿の実がな", "柿のみがな", "夏季のみがな"]), ("うめのみがな", ["梅の実がな", "梅のみがな"]),
        ("もものみがな", ["桃の実がな", "桃のみがな"]), ("くりのみがな", ["栗の実がな", "栗のみがな"]),
        // くろいかわら は 黒い瓦 を先頭に(4245、ユーザ指定。かわら の 川原 を文の中でも上げたら くろい川原 になり、4244 は
        // くろいかわらの だけ 黒い瓦の、ほかの形は 黒いかわら と揃っていなかった)。かな、川原 を後ろに並べる
        ("くろいかわら", ["黒い瓦", "黒いかわら", "黒い川原", "くろい川原"]),
        // 文の頭の たった は かな を先に(たったさんにん が 立った3人、たったこれだけ が 立ったこれだけ だった。語だけの たった は
        // 表示の並びで かな が先頭。文の途中の いすからたった/じかんがたった は 立った/経った のまま。4246、ユーザ指定)。
        // 後ろが用言に付く語(たったのに/たったまま/たったら)のときは動詞なので外す(leadingSurfaceOrderExcludedFollowers)
        ("たった", ["たった", "立った", "経った", "建った"]),
        // よねんがない/よねんなく は 余念(よねん を 4年 にも読むようにしたので、語+助詞 の合成が 4年がない を先頭にした。4249)
        ("よねんがな", ["余念がな", "余念が無"]), ("よねんもな", ["余念もな", "余念も無"]), ("よねんはな", ["余念はな", "余念は無"]),
        ("よねんなく", ["余念なく", "余念無く"]), ("よねんがあり", ["余念があり"]),
        // ことわざ・昔話の 三年(石の上にも3年、桃栗3年かき8年、三年ね太郎 だった。4250)
        ("いしのうえにもさんねん", ["石の上にも三年", "石の上にも3年"]), ("ももくりさんねんかきはちねん", ["桃栗三年柿八年", "桃栗3年かき8年"]),
        ("さんねんねたろう", ["三年寝太郎", "三年ね太郎"]),
        // 千年の都(専念の都 だった)、髪を梳きすぎる/紙を漉きすぎる(神をすきすぎて だった。4250)
        ("せんねんのみやこ", ["千年の都", "専念の都"]), ("かみをすきすぎ", ["髪を梳きすぎ", "紙を漉きすぎ", "神をすきすぎ"]),
        // としをとる は 年を取る の次に 歳をとる(年を取る、都市を取る、年をとる で 歳 が無かった。4247、ユーザ指定)。活用の形も揃える。
        // とり は ます/たい の形だけ(としをとりまく=都市を取り巻く、としをとりたてる、としをとりもどす は変えない)、
        // とら は とらえる(都市を捉える)を外す
        ("としをとる", ["年を取る", "歳をとる", "都市を取る", "年をとる"]), ("としをとっ", ["年を取っ", "歳をとっ", "都市を取っ", "年をとっ"]),
        ("としをとります", ["年を取ります", "歳をとります", "都市を取ります", "年をとります"]), ("としをとりまし", ["年を取りまし", "歳をとりまし", "都市を取りまし", "年をとりまし"]),
        ("としをとりませ", ["年を取りませ", "歳をとりませ", "都市を取りませ", "年をとりませ"]),
        ("としをとりたい", ["年を取りたい", "歳をとりたい", "都市を取りたい", "年をとりたい"]), ("としをとりたく", ["年を取りたく", "歳をとりたく", "都市を取りたく", "年をとりたく"]),
        ("としをとら", ["年を取ら", "歳をとら", "都市を取ら", "年をとら"]), ("としをとれ", ["年を取れ", "歳をとれ", "都市を取れ", "年をとれ"]),
        ("としをとろ", ["年を取ろ", "歳をとろ", "都市を取ろ", "年をとろ"]),
    ] + ["も", "を", "が", "は", "の"].map { particle in
        // 文の頭の さんま+助詞 は魚(さんまもつかうけどな が 三間も使うけどな、三摩も使うけどな で 秋刀魚 が出なかった。
        // 単独の さんま はかなが先頭のまま。ユーザ指定 3886)
        ("さんま" + particle, ["秋刀魚", "サンマ", "さんま", "三間", "三摩"].map { $0 + particle })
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

    // 文の頭の並びの表(leadingSurfaceOrdersByReadingPrefix)を掛けない続き方(見出しの読み→その直後の読みの頭)。
    // たった: 副詞(たった3人/たったこれだけ)のときだけ かな を先にする。動詞の 立った/経った の後ろに来る語が続くときは外す(4246)
    static let leadingSurfaceOrderExcludedFollowers: [String: [String]] = [
        "たった": ["のに", "ので", "のだ", "のです", "のは", "のが", "のを", "のか", "まま", "ら", "り", "とき", "あと", "こと", "から", "けど",
            "けれど", "ん", "よ", "ね", "な", "か", "が", "し", "って", "と", "ばかり", "ほう", "つもり", "はず", "そう", "らしい", "みたい"],
        "としをとら": ["え"],
    ]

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
        guard let rule = leadingSurfaceOrdersByReadingPrefix.first(where: { reading.hasPrefix($0.readingPrefix) }),
            !(leadingSurfaceOrderExcludedFollowers[rule.readingPrefix]?.contains(where: {
                reading.dropFirst(rule.readingPrefix.count).hasPrefix($0)
            }) ?? false),
            let top = candidates.first(where: { candidate in rule.surfaces.contains(where: { candidate.hasPrefix($0) }) }),
            let head = rule.surfaces.first(where: { top.hasPrefix($0) }) else {
            return candidates
        }
        let rest = top.dropFirst(head.count)
        let lead = rule.surfaces.map { $0 + rest }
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

    // from の先頭が ^ の規則は、先頭の候補の頭にあるときだけ差し替える(持って来たが の 来たが を巻き込まない)

    static func contextCuedHomophoneOrdered(reading: String, candidates rawCandidates: [String]) -> [String] {
        // 漢数字の並びの直後のアラビア数字を漢数字にそろえる(定義コメント参照。4218)
        var seenConsistent = Set<String>()
        let candidates = rawCandidates.map(kanjiDigitRunConsistent).filter { seenConsistent.insert($0).inserted }
        guard var rewritten = candidates.first else { return candidates }
        for rule in contextCuedHomophoneRewrites
        where reading.contains(rule.cue) && reading.contains(rule.targetReading) {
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
    // 先頭の 1 件だけを替える contextCuedHomophoneRewrites と違い、表記違い(バラバラ/ばらばら)の候補も揃えて前に出す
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
    static func kanaScriptVariantSecond(_ candidates: [String]) -> [String] {
        guard candidates.count >= 3, let top = candidates.first,
            !keepsSecondAgainstSingleBest(top, candidates[1]),
            let index = candidates.indices.dropFirst(2).prefix(8).first(where: { isKanaScriptVariantPair(top, candidates[$0]) })
        else { return candidates }
        var result = candidates
        let variant = result.remove(at: index)
        result.insert(variant, at: 1)
        return result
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
