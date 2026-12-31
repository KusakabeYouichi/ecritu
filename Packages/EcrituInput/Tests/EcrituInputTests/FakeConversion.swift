import XCTest
@testable import EcrituInput

/// 設計 5 章の偽の変換。呼び出し(reading, precedingText)と learn を記録する
final class FakeConversion: ConversionProviding {
    struct Call: Equatable {
        var reading: String
        var precedingText: String
    }

    struct Learned: Equatable {
        var reading: String
        var candidate: String
    }

    private(set) var calls: [Call] = []
    private(set) var learned: [Learned] = []
    /// learned と同じ順の、自分で選んだ確定かどうか
    private(set) var chosenFlags: [Bool] = []
    private(set) var undoCount = 0
    /// 表に足す規則(S55・S56)。nil を返したら表を引く
    var additionalRule: ((String) -> [String]?)?

    private let table: [String: [String]] = [
        "かんじ": ["漢字", "感じ", "幹事"],
        "かん": ["缶", "感"],
        "じ": ["字", "時"],
        "こ": ["子", "個"],
        "あ": ["亜"],
        "えー": ["\u{FF21}", "ええ"],
        "だめ": ["\u{FF21}"],
        "そら": ["", "空"],
        "に": ["2"],
        "さ": ["差", "左", "佐", "砂", "鎖", "詐", "査", "沙", "些", "嵯", "瑳", "作"],
        // 末尾をかなで止める表示(LiveTailHoldTests)。本物の変換で 1 字ずつ伸ばした読みの 1 位に倣う
        "して": ["して"],
        "してく": ["して区", "してく", "四手区"],
        "してくだ": ["して管", "してくだ"],
        "してくださ": ["してくださ"],
        "してください": ["してください"],
        "ありがとう": ["ありがとう"],
        "ありがとうご": ["ありがとう後"],
        "ありがとうござ": ["ありがとう後座"],
        "ありがとうござい": ["ありがとうご材"],
        "きょうは": ["今日は"],
        "きょうはあめ": ["今日は雨"],
        "おねが": ["尾根が"],
        "おねがい": ["お願い"],
        "よこはま": ["横浜"],
        "よこはまし": ["横浜市"],
        "く": ["区"],
        "よんで": ["読んで"],
        "よんでく": ["読んで区"],
        "いえの": ["家の"],
        "いえのな": ["家の名"],
        "いえのなか": ["家の中"],
        "かくにんして": ["確認して"],
        "かくにんしてく": ["確認して区"],
        "ほんを": ["本を"],
        "ほんをみ": ["本を見"],
        "がっこうに": ["学校に"],
        "がっこうにいき": ["学校に行き"],
        "へやの": ["部屋野"],
        "へやのし": ["部屋の市"],
        // 未確定の頭から続く語(でし → 弟子、にな → ニナ)と、カタカナに化けた末尾(学生ニナ)。2026-12-09
        "で": ["で"],
        "でし": ["弟子"],
        "でした": ["でした"],
        "にな": ["ニナ"],
        "になる": ["になる"],
        "しま": ["島"],
        "がくせいに": ["学生に"],
        "がくせいにな": ["学生ニナ"],
        "がくせいになっ": ["学生になっ"],
        "がくせいになった": ["学生になった"],
        // 漢字・カタカナの後(c18)
        "がくせい": ["学生"],
        "がくせいで": ["学生で"],
        "がくせいでし": ["学生弟子"],
        "がくせいでした": ["学生でした"],
        "べんきょう": ["勉強"],
        "べんきょうし": ["勉強市"],
        "べんきょうしま": ["勉強島"],
        "てすと": ["テスト"],
        "てすとでし": ["テスト弟子"],
        "ひとびと": ["人々"],
        "ひとびとでし": ["人々弟子"],
        "かくにん": ["確認"],
        "かくにんく": ["確認句"],
        "かくにんくだ": ["確認管"],
        "おまち": ["お待ち"],
        "おまちく": ["お待ち句"],
        "ひろ": ["ひろ", "広"],
        "ひろしま": ["広島"],
        "ふく": ["福"],
        "ふくしま": ["福島"],
        "かいしゃ": ["会社"],
        "かいしゃいま": ["会社今"],
        "さん": ["3"],
        "さんでし": ["3弟子"],
        "さーばー": ["サーバー"],
        "さーばーでし": ["サーバー弟子"],
        "かんがえて": ["考えて"],
        "かんがえてい": ["考えて胃"],
        "よんでみ": ["読んで見"],
    ]

    func candidates(reading: String, precedingText: String) -> [String] {
        calls.append(Call(reading: reading, precedingText: precedingText))
        if let rule = additionalRule, let result = rule(reading) {
            return result
        }
        if reading == "こ", precedingText.hasSuffix("3") {
            return ["個", "子"]
        }
        return table[reading] ?? []
    }

    func learn(reading: String, candidate: String, chosen: Bool) {
        learned.append(Learned(reading: reading, candidate: candidate))
        chosenFlags.append(chosen)
    }

    func undoLastLearning() {
        undoCount += 1
    }
}

/// 求め終わった変換だけを待たずに返す偽の変換。candidates は「待って求める」呼び出しとして記録する
final class DeferredFakeConversion: ConversionProviding {
    private struct Key: Hashable {
        var reading: String
        var precedingText: String
    }

    let inner = FakeConversion()
    private var cache: [Key: [String]] = [:]

    func candidates(reading: String, precedingText: String) -> [String] {
        let key = Key(reading: reading, precedingText: precedingText)
        if let cached = cache[key] {
            return cached
        }
        let result = inner.candidates(reading: reading, precedingText: precedingText)
        cache[key] = result
        return result
    }

    func cachedCandidates(reading: String, precedingText: String) -> [String]? {
        cache[Key(reading: reading, precedingText: precedingText)]
    }

    func learn(reading: String, candidate: String, chosen: Bool) {
        inner.learn(reading: reading, candidate: candidate, chosen: chosen)
    }

    func undoLastLearning() {
        inner.undoLastLearning()
    }

    /// 待って求めた回数
    var blockingCallCount: Int { inner.calls.count }
}

extension InputSession {
    /// 文字列の各字を .character で順に送り、最後の結果を返す
    @discardableResult
    func type(_ text: String) -> InputResult {
        var last: InputResult?
        for character in text {
            last = handle(.character(character))
        }
        return last!
    }

    /// 結果を見ないで送るとき用(準備の手順)
    @discardableResult
    func press(_ key: KeyInput) -> InputResult {
        handle(key)
    }
}

extension InputResult {
    /// 未確定の表示を 1 本の文字列にしたもの(未確定なしは nil)
    var markedString: String? {
        marked?.segments.map(\.text).joined()
    }
}

func segment(_ text: String, _ style: MarkedText.Style) -> MarkedText.Segment {
    MarkedText.Segment(text: text, style: style)
}
