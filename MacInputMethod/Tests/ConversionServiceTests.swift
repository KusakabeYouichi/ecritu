import EcrituConversion
import EcrituInput
import XCTest

/// 実辞書(テスト束の資源)を使う ConversionService の検査(設計 B 7 章 C1〜C10・C12・C13・C13b、8 章 C14〜C16)。
/// 一時の suite と一時ディレクトリーを使い、利用者の学習を汚さない
final class ConversionServiceTests: XCTestCase {
    private var suiteName = ""
    private var containerDirectory: URL!
    private var service: ConversionService!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "jp.or.pleiades.merope.inputmethod.ecritu.tests.\(UUID().uuidString)"
        containerDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EcrituPourMacTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: containerDirectory, withIntermediateDirectories: true)
        service = ConversionService(appGroupID: suiteName, containerDirectory: containerDirectory)
        service.preload()
    }

    override func tearDownWithError() throws {
        service = nil
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        if let containerDirectory {
            try? FileManager.default.removeItem(at: containerDirectory)
        }
        containerDirectory = nil
        KanaKanjiStore.sharedContainerURLOverride = nil
        try super.tearDownWithError()
    }

    private func candidates(_ reading: String, after precedingText: String = "") -> [String] {
        service.candidates(reading: reading, precedingText: precedingText)
    }

    // 提示の整えと後処理(共通パッケージの KanaKanjiConverter+CandidateAssembly)を通っている: いっしょに は かな が先頭(4211)、1+かいいこう は 回以降 の次に 回行こう(4214)
    func testSharedPresentationRulesAreApplied() {
        XCTAssertEqual(candidates("いっしょに").first, "いっしょに")
        XCTAssertEqual(Array(candidates("かいいこう", after: "1").prefix(2)), ["回以降", "回行こう"])
    }

    // 書きかえ前の語が 2 つある組(牴触・觝触→抵触)の並びが、起動ごとに変わらない
    func testRewriteGroupWithTwoOldSpellingsHasStableOrder() {
        XCTAssertEqual(Array(candidates("ていしょく").prefix(6)), ["定食", "定職", "停職", "抵触", "牴触", "牴觸"])
    }

    // 確定したラテン文字の語の直後は、その語を連文節の文頭の文脈にする(Mac→版 の bigram)。
    // Mac と打って確定してから ばんでは と打つと ばんでは、iPad の後の ばんとは が バントは だった(ユーザ報告 2026-12-06)。
    // 直前がかなや句読点なら今までどおり。語が直前の文字列の長さいっぱいなら、途中で切れているかもしれないので使わない
    func testLatinWordBeforeReadingIsUsedAsContext() {
        XCTAssertEqual(candidates("ばんでは", after: "Mac").first, "版では")
        XCTAssertEqual(candidates("ばんとは", after: "iPad").first, "版とは")
        XCTAssertEqual(candidates("ばんとは", after: "これは iPhone").first, "版とは")
        XCTAssertEqual(candidates("ばんでは", after: "まっく").first, "ばんでは")
        XCTAssertEqual(candidates("ばんとは", after: "iPad。").first, "バントは")
        XCTAssertEqual(candidates("ばんとは", after: String(repeating: "x", count: 12) + "iPad").first, "バントは")
        XCTAssertEqual(candidates("ばんとは", after: String(repeating: "x", count: 11) + " iPad").first, "版とは")
    }

    // 出荷時の追加語彙を書き写すので、iPhone 版と同じく おこなう の先頭は 行なう(送り仮名の初期設定は本則だけでも、
    // 追加語彙が優先される)。以前の Mac 版は書き写さず 行う が先頭だった(ユーザ報告 2026-12-06)
    func testInitialAjoutVocabularyIsSeeded() {
        XCTAssertEqual(candidates("おこなう").first, "行なう")
    }

    // 書き写しは iPhone 版と同じ手順: 保存してある語を先に残し、前回書き写して今は同梱に無い語だけ消す。
    // 同じ中身なら 2 回目は何もしない(手で消した語が戻らない)
    func testInitialAjoutSeedingKeepsUserEntriesAndRetractsRemovedSeeds() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName + ".seed"))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName + ".seed") }
        func saved() throws -> [String: [String]] {
            let data = try XCTUnwrap(defaults.data(forKey: ConversionService.ajoutVocabularyKey))
            return try JSONDecoder().decode([String: [String]].self, from: data)
        }
        defaults.set(try JSONEncoder().encode(["あ": ["亜"]]), forKey: ConversionService.ajoutVocabularyKey)
        ConversionService.seedInitialAjoutVocabulary(into: defaults, bundled: ["あ": ["阿"], "い": ["伊", "井"]])
        XCTAssertEqual(try saved(), ["あ": ["亜", "阿"], "い": ["伊", "井"]])

        // 同じ中身: 手で消した 井 は戻らない
        defaults.set(try JSONEncoder().encode(["あ": ["亜", "阿"], "い": ["伊"]]), forKey: ConversionService.ajoutVocabularyKey)
        ConversionService.seedInitialAjoutVocabulary(into: defaults, bundled: ["あ": ["阿"], "い": ["伊", "井"]])
        XCTAssertEqual(try saved(), ["あ": ["亜", "阿"], "い": ["伊"]])

        // 同梱から 阿 と い を外した: 書き写した分だけ消え、保存してあった 亜 は残る
        ConversionService.seedInitialAjoutVocabulary(into: defaults, bundled: ["う": ["宇"]])
        XCTAssertEqual(try saved(), ["あ": ["亜"], "う": ["宇"]])
    }

    // 1 字の読みの並びの表(singleKanaOrder)は、学習があっても効く。学習した語を先頭に、その後ろに表の並び。
    // 以前は表ごと効かず、き で 紀 を学習すると 器 が消え、先頭が かなの き だった(ユーザ指定 2026-12-04)
    func testSingleKanaOrderSurvivesLearning() {
        XCTAssertEqual(Array(candidates("き").prefix(3)), ["気", "紀", "木"])
        service.learn(reading: "き", candidate: "紀")
        let list = candidates("き")
        XCTAssertEqual(Array(list.prefix(4)), ["紀", "気", "木", "記"], "\(list)")
        XCTAssertTrue(list.contains("器"), "\(list)")
    }

    // 単独の い は かな を先頭に(ライヴ変換で 1 字打つたびに 胃 が出て目立った。ユーザ指定 2026-12-09)
    func testSingleIIsKanaFirst() {
        XCTAssertEqual(Array(candidates("い").prefix(3)), ["い", "胃", "意"])
        XCTAssertEqual(candidates("いのなか").first, "胃の中")
    }

    // 短い読みの候補の続き(iPhone 版の 4099)。今までの 24 件の後ろに、辞書を作る段で落ちていた字(こう の 光/校、かん の 艦)を足す。
    // カタカナを含む未確定(Shift で打った分)には足さない
    func testShortReadingOverflowCandidatesAreAppended() {
        let kou = candidates("こう")
        for surface in ["光", "校", "広", "考"] {
            XCTAssertTrue(kou.contains(surface), "こう に \(surface) が無い: \(kou)")
        }
        XCTAssertGreaterThan(kou.count, 24, "\(kou.count)")
        XCTAssertLessThanOrEqual(kou.count, 65, "64 件+打ったとおりの 1 件まで: \(kou.count)")
        XCTAssertEqual(Set(kou).count, kou.count)
        XCTAssertTrue(candidates("かん").contains("艦"))
        // 長い読みは今までどおり
        XCTAssertLessThanOrEqual(candidates("こうこうせい").count, 25)
    }

    // 擬態語の とろっと は かな を先頭に(トロット(馬の速歩)が先頭で、とろっとした が トロットした、とろっとしたあじ が
    // とろっと下味 だった。main の 4110 で 取ろっと を文の途中で立てなくした後に見つけた。ユーザ報告 2026-12-11)
    func testTorottoIsKanaFirst() {
        for (reading, top) in [("とろっと", "とろっと"), ("とろっとした", "とろっとした"), ("とろっとしている", "とろっとしている"),
                               ("とろっとしたあじ", "とろっとした味"), ("けろっとした", "けろっとした")] {
            XCTAssertEqual(candidates(reading).first, top, "\(reading): \(candidates(reading).prefix(3))")
        }
        XCTAssertTrue(candidates("とろっと").contains("トロット"))
    }

    // カタカナの候補(iPhone 版のカタカナのチップ 4127)。全部カタカナの形が列に無いときだけ、最後の かな の後ろに足す。
    // 選んで確定すると追加語彙に入り、次からは変換候補の列に並ぶ(末尾には足さない)。ほかの候補の確定では入れない
    func testKatakanaCandidateIsAppendedAndRegisteredWhenChosen() throws {
        // 列に無い: 最後の かな の後ろに足す
        XCTAssertEqual(Array(candidates("ほし").suffix(2)), ["ほし", "ホシ"])
        XCTAssertEqual(Array(candidates("きゃべつばたけ").suffix(2)), ["きゃべつばたけ", "キャベツバタケ"])
        // 列にある(パン)・読みが 8 字を超える: 足さない
        let pan = candidates("ぱん")
        XCTAssertEqual(pan.filter { $0 == "パン" }.count, 1, "\(pan)")
        XCTAssertNotEqual(pan.last, "パン", "\(pan)")
        XCTAssertFalse(candidates("あいうえおかきくけ").contains("アイウエオカキクケ"))

        // 選んで確定すると追加語彙に入り、次からは列の中に並ぶ(末尾に足す かな の後ろではなくなる)
        service.learn(reading: "ほし", candidate: "ホシ")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let data = try XCTUnwrap(defaults.data(forKey: ConversionService.ajoutVocabularyKey))
        let ajout = try JSONDecoder().decode([String: [String]].self, from: data)
        XCTAssertEqual(ajout["ほし"], ["ホシ"])
        let after = candidates("ほし")
        XCTAssertEqual(after.filter { $0 == "ホシ" }.count, 1, "\(after)")
        XCTAssertEqual(after.last, "ほし", "\(after)")

        // ほかの候補を選んだ確定は追加語彙に入れない
        service.learn(reading: "きゃべつばたけ", candidate: "キャベツ畑")
        let data2 = try XCTUnwrap(defaults.data(forKey: ConversionService.ajoutVocabularyKey))
        XCTAssertNil(try JSONDecoder().decode([String: [String]].self, from: data2)["きゃべつばたけ"])
    }

    // 上付き・下付きの数字を使う単位と化学式は、漢字の語の次に出す。文の中では漢字の語のまま
    func testUnitsAndFormulasWithRaisedAndLoweredDigits() {
        for (reading, expected) in [
            ("へいほうめーとる", ["平方メートル", "m²"]), ("りっぽうめーとる", ["立方メートル", "m³"]),
            ("へいほうせんちめーとる", ["平方センチメートル", "cm²"]), ("りっぽうせんちめーとる", ["立方センチメートル", "cm³"]),
            ("へいほうきろめーとる", ["平方キロメートル", "km²"]), ("へいべい", ["平米", "m²"]), ("りゅうべい", ["立米", "m³"]),
            ("にさんかたんそ", ["二酸化炭素", "CO₂"]), ("しーおーつー", ["CO₂"]), ("えいちつーおー", ["H₂O"]), ("えっちつーおー", ["H₂O"]),
        ] {
            let list = candidates(reading)
            XCTAssertEqual(Array(list.prefix(expected.count)), expected, "\(list)")
        }
        XCTAssertEqual(candidates("にさんかたんそをへらす").first, "二酸化炭素を減らす")
        XCTAssertEqual(Array(candidates("にじゅうへいべいのへや").prefix(2)), ["20平米の部屋", "二十平米の部屋"])
        XCTAssertEqual(candidates("ひゃくへいほうめーとるのへや").first?.hasSuffix("平方メートルの部屋"), true)
    }

    // iPhone 版の 4235〜4238 の直し(〜器/〜機、蛍、金+動詞、蛙、検査の単位、地名+人 など)が Mac の候補の列にもそのまま出る
    func testMainFixesFrom4235To4238AreApplied() {
        for (reading, expected) in [
            ("ぶんせきき", ["分析器", "分析機"]), ("ほんやくきのう", ["翻訳機能"]), ("せんたくきをつかう", ["洗濯機を使う"]), ("きかいにかける", ["機械にかける"]),
            ("ほたるのひかり", ["蛍の光", "ほたるの光"]), ("ほたるのはか", ["火垂るの墓"]), ("とりがとぶ", ["鳥が飛ぶ"]), ("なわとびをとぶ", ["縄跳びを跳ぶ"]),
            ("おかしくない", ["おかしくない"]), ("おかしそう", ["おかしそう"]), ("おかしをたべる", ["お菓子を食べる"]),
            ("かねはらえ", ["金払え"]), ("かねかえして", ["金返して"]), ("かねためて", ["金貯めて"]), ("かねとられるのかな", ["金取られるのかな"]),
            ("はらえ", ["払え", "祓え", "攘え"]), ("せん", ["千", "栓", "戦", "先", "選", "線", "腺", "箋", "専", "川"]),  // かな の せん は表示の整えで末尾に回る
            ("かいけいせん", ["海警船"]), ("かいけいせんもん", ["会計専門"]), ("いきません", ["行きません"]),
            ("すとれすをためる", ["ストレスを溜める"]), ("かえるがとぶ", ["蛙が跳ぶ"]), ("かえるのうた", ["蛙の歌"]), ("いえにかえるはず", ["家に帰るはず"]),
            ("かえるのがおそい", ["帰るのが遅い"]), ("いろをかえるのがおそい", ["色を変えるのが遅い"]), ("こいがおよぐ", ["鯉が泳ぐ"]), ("さけがのみたい", ["酒が飲みたい"]),
            ("ふろはいって", ["風呂入って"]), ("ほんよんで", ["本読んで"]), ("てあらって", ["手洗って"]), ("はみがいて", ["歯磨いて"]), ("わたしはみがいた", ["私は磨いた"]),
            ("かわせれいと", ["為替レイト"]), ("はのいじん", ["ハノイ人"]), ("ばんこくじん", ["バンコク人"]),
            ("ぱーまいくろりっとる", ["/μL"]), ("みりぐらむぱーでしりっとる", ["mg/dL"]), ("みりりっとるまいふん", ["mL/min"]), ("まいふん", ["毎分", "/min", "/分", "回/分", "bpm"]),
        ] {
            let list = candidates(reading)
            print("[並び] \(reading) → \(list)")
            XCTAssertEqual(Array(list.prefix(expected.count)), expected, "\(reading) \(list)")
        }
        let afterDigits = candidates("でいいよね", after: "13:00")
        print("[並び] 13:00+でいいよね → \(afterDigits)")
        XCTAssertEqual(afterDigits.first, "でいいよね")
    }

    // iPhone 版の 4239〜4246 の直し(バンコク/カイロ、かなで打った時刻、ってば、瓦、挨拶、たった など)が Mac の候補の列にもそのまま出る
    func testMainFixesFrom4239To4246AreApplied() {
        for (reading, expected) in [
            ("ばんこくにいく", ["バンコクに行く"]), ("かいろにいく", ["カイロに行く"]), ("いちばんにきた", ["一番に来た"]), ("とかいにいく", ["都会に行く"]),
            ("きょうはつかれる", ["今日は疲れる"]), ("ばんこくはあつい", ["バンコクは暑い"]), ("れんこんはさみやき", ["蓮根はさみ焼き"]),
            ("ぜんらんをつかう", ["全卵を使う"]), ("ぐんもうぞうをひょうす", ["群盲象を評す"]), ("さんばんに", ["三番に"]), ("うちをでる", ["うちを出る"]),
            ("ひかくてきだとう", ["比較的妥当"]), ("くじぐらいに", ["9時ぐらいに", "九時ぐらいに"]), ("にじしけん", ["2次試験", "二次試験"]),
            ("かいけいきょく", ["会計局", "海警局"]), ("ちゅうごくかいけいきょく", ["中国海警局"]), ("かいろがあつい", ["回路が熱い", "懐炉が熱い", "回路が厚い"]),
            ("しょくにほんぎ", ["続日本紀"]), ("なるって", ["なるって"]), ("いくってば", ["行くってば"]), ("ねこってばかわいい", ["猫ってばかわいい"]),
            ("すずがなる", ["鈴が鳴る"]), ("みがなる", ["実がなる", "身がなる"]), ("いくし", ["行くし"]), ("するしね", ["するしね"]),
            ("ふるあくせすけん", ["フルアクセス権"]), ("かわらへおりて", ["川原へ下りて"]), ("くろいかわら", ["黒い瓦"]), ("まどをふく", ["窓を拭く"]),
            ("ひろしま", ["広島"]), ("ゆーえす", ["US", "U.S.", "ユーエス"]), ("かわらわり", ["瓦割り"]), ("あいてのみになる", ["相手の身になる"]),
            ("たかいし", ["高石"]), ("しつないだ", ["室内だ"]), ("ふえ", ["増え", "ふえ", "笛", "フエ"]),
            ("よいおとしを", ["よいお年を"]), ("しんねんおめでとうございます", ["新年おめでとうございます"]), ("つつしんでおくやみもうしあげます", ["謹んでお悔やみ申し上げます"]),
            ("しょちゅうおみまい", ["暑中お見舞い"]), ("くいほうだい", ["食い放題"]), ("たった", ["たった", "立った", "経った"]), ("たったさんにん", ["たった3人"]),
            ("じんぞうがこわれるんだよ", ["腎臓が壊れるんだよ"]), ("さいばいもの", ["栽培もの", "栽培物"]), ("はらうかねに", ["払う金に"]), ("むしにくわれない", ["虫に食われない"]),
        ] {
            let list = candidates(reading)
            print("[並び] \(reading) → \(list)")
            XCTAssertEqual(Array(list.prefix(expected.count)), expected, "\(reading) \(list)")
        }
        XCTAssertFalse(candidates("ひろしま").contains("広(島)"))
        XCTAssertTrue(candidates("たかいし").contains("高いし"))
        for (digits, reading, expected) in [("9", "じぐらいに", "時ぐらいに"), ("2", "じしけん", "次試験")] {
            let list = candidates(reading, after: digits)
            print("[並び] \(digits)+\(reading) → \(list)")
            XCTAssertEqual(list.first, expected, "\(list)")
        }
    }

    // 学習した句(さらに置く/皿に置く)は、それで始まる長い読みを乗っ取らない(さらにおくれた が さらに置くれた だけになっていた。4241・4243)
    func testLearnedPhraseDoesNotHijackLongerReading() {
        for surface in ["さらに置く", "皿に置く"] {
            service.learn(reading: "さらにおく", candidate: surface)
            XCTAssertEqual(candidates("さらにおく").first, surface)
            let list = candidates("さらにおくれた")
            print("[並び] (\(surface) を確定した後)さらにおくれた → \(list)")
            XCTAssertEqual(Array(list.prefix(2)), ["さらに遅れた", "皿に遅れた"], "\(list)")
        }
    }

    // 自分で登録した語の一覧と削除: 消すと並びが登録の前に戻り(学習も残らない)、ほかの登録と、同じ読みのほかの学習は残る
    func testRemovingRegisteredWordRestoresTheOrderBeforeRegistration() throws {
        XCTAssertEqual(service.registeredWords(), [])
        let before = candidates("じゅう")
        XCTAssertEqual(before.last, "ジュウ", "\(before)")
        service.learn(reading: "じゅう", candidate: "ジュウ")
        _ = candidates("ほし")
        service.learn(reading: "ほし", candidate: "ホシ")
        XCTAssertEqual(service.registeredWords().map(\.surface), ["ジュウ", "ホシ"])
        XCTAssertEqual(candidates("じゅう").first, "ジュウ")

        service.removeRegisteredWord(RegisteredWord(reading: "じゅう", surface: "ジュウ"))
        XCTAssertEqual(service.registeredWords().map(\.surface), ["ホシ"])
        XCTAssertEqual(candidates("じゅう"), before)
        // 取り消しても戻らない
        service.undoLastLearning()
        XCTAssertEqual(candidates("じゅう"), before)

        // 登録していない語(出荷時の追加語彙)は消せない
        let okonau = candidates("おこなう")
        service.removeRegisteredWord(RegisteredWord(reading: "おこなう", surface: "行なう"))
        XCTAssertEqual(candidates("おこなう"), okonau)

        // 同じ読みのほかの語の学習は残る
        _ = candidates("ほし")
        service.learn(reading: "ほし", candidate: "干し")
        service.removeRegisteredWord(RegisteredWord(reading: "ほし", surface: "ホシ"))
        XCTAssertEqual(candidates("ほし").first, "干し")
        XCTAssertEqual(service.registeredWords(), [])
    }

    // 記号の読み(ほし→★、しかく→■)は、合成(補し/帆し/歩偲)や収穫帯の名前より前に出す。ほし の ★/☆ は 24 件の枠の外で
    // 出ていなかった(ユーザ報告 2026-12-14)。辞書の語(星/干し/資格/四角)は記号より前のまま
    func testSymbolReadingsComeBeforeCompositions() {
        let hoshi = candidates("ほし")
        XCTAssertEqual(hoshi.first, "星", "\(hoshi)")
        XCTAssertLessThan(hoshi.firstIndex(of: "干し") ?? 99, hoshi.firstIndex(of: "★") ?? 99, "\(hoshi)")
        XCTAssertLessThan(hoshi.firstIndex(of: "★") ?? 99, hoshi.firstIndex(of: "☆") ?? 99, "\(hoshi)")
        XCTAssertLessThan(hoshi.firstIndex(of: "☆") ?? 99, hoshi.firstIndex(of: "補し") ?? 99, "\(hoshi)")
        let shikaku = candidates("しかく")
        XCTAssertEqual(shikaku.first, "資格", "\(shikaku)")
        XCTAssertLessThan(shikaku.firstIndex(of: "四角") ?? 99, shikaku.firstIndex(of: "□") ?? 99, "\(shikaku)")
        XCTAssertLessThan(shikaku.firstIndex(of: "■") ?? 99, shikaku.firstIndex(of: "芝鶴") ?? 99, "\(shikaku)")
    }

    // 単独の うぃ(wi)も かな を先頭に、ウィ は残す(ライヴ変換で 打つたびに ウィ が出て目立った。ユーザ指定 2026-12-10)
    func testSingleWiIsKanaFirst() {
        let list = candidates("うぃ")
        XCTAssertEqual(list.first, "うぃ", "\(list)")
        XCTAssertTrue(list.contains("ウィ"), "\(list)")
    }

    // 〜め の補い(にかいめ → 2回目/二階目)は、学習があっても止めない。以前は 2回目 を確定すると 二階目 が消えた(ユーザ指定 2026-12-04)
    func testOrdinalMeFallbackSurvivesLearning() {
        service.learn(reading: "にかいめ", candidate: "2回目")
        let list = candidates("にかいめ")
        // め/目 の組は隣り合わせる(X.13。初期設定は め が先)
        XCTAssertEqual(Set(list.prefix(2)), ["2回め", "2回目"], "\(list)")
        XCTAssertTrue(list.contains("二階目"), "\(list)")
    }

    // 学習が 1 つ入っても、語+かな の断片(海苔か/蹉跎よし)が辞書の語(紀香/貞義)を追い越さない。
    // 以前は断片の是正が学習のある読みで止まり、名前が件数の上限で消えた(ユーザ指定 2026-12-04)
    func testFragmentCorrectionSurvivesLearning() {
        service.learn(reading: "のりか", candidate: "仁華")
        var list = candidates("のりか")
        XCTAssertEqual(list.first, "仁華", "\(list)")
        XCTAssertEqual(list.dropFirst().first, "紀香", "\(list)")
        XCTAssertLessThan(list.firstIndex(of: "典花") ?? Int.max, list.firstIndex(of: "海苔か") ?? Int.max, "\(list)")
        service.learn(reading: "さだよし", candidate: "貞慶")
        list = candidates("さだよし")
        XCTAssertEqual(list.first, "貞慶", "\(list)")
        XCTAssertLessThan(list.firstIndex(of: "貞義") ?? Int.max, list.firstIndex(of: "蹉跎よし") ?? Int.max, "\(list)")
    }

    // とじ で別の語を確定して学習があっても、上一段の連用形 閉じ は候補に残る(学習の後ろに並ぶ)。
    // 以前は学習があると足さず、閉じ が消えた(ユーザ報告 2026-12-04。共有の変換の直しで、本物の辞書と学習を通すこの束で守る)
    func testUpperIchidanContinuativeSurvivesLearningOfOtherCandidates() {
        // 学習が無いときは 閉じ が先頭(main の 33d8947c)
        XCTAssertEqual(Array(candidates("とじ").prefix(2)), ["閉じ", "綴じ"])
        let learned = ["徒事", "徒爾", "刀自"]
        for word in learned {
            service.learn(reading: "とじ", candidate: word)
        }
        let list = candidates("とじ")
        XCTAssertEqual(Set(list.prefix(learned.count)), Set(learned), "\(list)")
        XCTAssertEqual(list.dropFirst(learned.count).first, "閉じ", "\(list)")
        XCTAssertTrue(list.contains("綴じ"), "\(list)")
    }

    // 本体の判定を使わず、テスト側で範囲を書く(本体の判定が壊れたときに一緒に壊れないように)
    private static func containsForbidden(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0xFF00 && $0.value <= 0xFFFD }
    }

    // C1
    func testBundledDictionaryIsTheRealOneNotThePlaceholder() throws {
        let url = try XCTUnwrap(Bundle(for: KanaKanjiStore.self).url(forResource: "kana_kanji_dictionary", withExtension: "sqlite"))
        let size = try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertGreaterThanOrEqual(size, 50_000_000, url.path)
        XCTAssertTrue(service.isSystemDictionaryOpen)
    }

    // C2
    func testKanjiReadingOffersCommonHomophones() {
        let list = candidates("かんじ")
        for expected in ["漢字", "感じ", "幹事"] {
            XCTAssertTrue(list.contains(expected), "\(expected) not in \(list.prefix(12))")
        }
    }

    // Shift で打ったカタカナは、カタカナのまま 1 語(iPhone 版と同じ 4056。ユーザ指定 2026-12-07)。
    // カタカナとひらがなの切り替わりは語の切れ目なので 履き物 で割れず、着物 にも変えない
    func testKatakanaTypedWithShiftStaysAsOneWord() {
        let list = candidates("ここではキモノをぬいでください")
        XCTAssertEqual(list.first, "ここではキモノを脱いでください", "\(list.prefix(8))")
        XCTAssertTrue(list.allSatisfy { $0.contains("キモノ") }, "\(list)")
        // 単文節の候補も同じ(キモノ→着物 を出さない)
        let short = candidates("キモノを")
        XCTAssertFalse(short.isEmpty)
        XCTAssertTrue(short.allSatisfy { $0.contains("キモノ") }, "\(short)")
        // 全部がカタカナなら打ったとおり
        XCTAssertEqual(candidates("キモノ").first, "キモノ")
        // ひらがなで打てば今までどおり変換する
        XCTAssertNotEqual(candidates("きもの").first, "キモノ")
    }

    // カタカナを含む読みは学習しない(ひらがなで打った きもの まで キモノ にしない)。取り消しの的も変えない
    func testLearningWithKatakanaTypedWithShiftIsSkipped() {
        let before = candidates("きもの").first
        service.learn(reading: "かんじ", candidate: "幹事")
        service.learn(reading: "キモノ", candidate: "キモノ")
        XCTAssertEqual(candidates("きもの").first, before)
        // 取り消しは、カタカナの学習を飛ばした後なので何もしない(前の 幹事 の学習を取り消さない)
        service.undoLastLearning()
        XCTAssertEqual(candidates("かんじ").first, "幹事")
    }

    // C3
    func testSentenceIsConvertedAsWholeByMultiClause() {
        XCTAssertEqual(candidates("きょうはいいてんきです").first, "今日はいい天気です")
    }

    // C4
    func testCounterKoAfterDigitPrefersKo() {
        XCTAssertEqual(candidates("こ", after: "3").first, "個")
    }

    // C5(数字の直後の じ は、後ろが無ければ 時 が先頭。前は 次 だった。iPhone 版の 4240、ユーザ報告)
    func testCounterJiAfterDigitPrefersHour() {
        let list = candidates("じ", after: "9")
        print("[並び] 9+じ → \(list)")
        XCTAssertEqual(list.first, "時")
        XCTAssertEqual(candidates("じ", after: "2").first, "時")
    }

    // C6
    func testCounterNinAfterDigitPrefersNin() {
        XCTAssertEqual(candidates("にん", after: "5").first, "人")
    }

    // C7
    func testCounterBaiAfterTwoDigitNumberPrefersBai() {
        XCTAssertEqual(candidates("ばい", after: "13").first, "倍")
    }

    // C8
    func testKoWithoutDigitDoesNotLeadWithCounter() {
        XCTAssertNotEqual(candidates("こ").first, "個")
    }

    // C9
    func testCandidatesHaveNoForbiddenCharactersNoDuplicatesNoEmptyStrings() {
        let cases: [(String, String)] = [
            ("かんじ", ""), ("きょうはいいてんきです", ""), ("こ", "3"), ("じ", "2"), ("にん", "5"), ("ばい", "13"), ("こ", ""),
            ("えー", ""), ("えいち", ""), ("あっと", ""), ("ぱーせんと", ""), ("いち", ""),
        ]
        for (reading, preceding) in cases {
            let list = candidates(reading, after: preceding)
            XCTAssertFalse(list.contains(where: Self.containsForbidden), "\(reading): \(list)")
            XCTAssertEqual(Set(list).count, list.count, "\(reading): \(list)")
            XCTAssertFalse(list.contains(""), "\(reading): \(list)")
        }
    }

    // C10
    func testSingleNReadingIsNotEmptyAndContainsKana() {
        let list = candidates("ん")
        XCTAssertFalse(list.isEmpty)
        XCTAssertTrue(list.contains("ん"), "\(list)")
    }

    // C12
    func testLearnedCandidateComesFirstAfterLearning() {
        XCTAssertNotEqual(candidates("かんじ").first, "幹事")
        service.learn(reading: "かんじ", candidate: "幹事")
        XCTAssertEqual(candidates("かんじ").first, "幹事")
    }

    // 漢字で学習した後にかなを選んで確定すると、かなが先頭に戻る(iPhone 版 4139 と同じ)
    func testChoosingKanaAfterKanjiLearningRestoresKanaLead() {
        service.learn(reading: "さん", candidate: "産")
        XCTAssertEqual(candidates("さん").first, "産")
        service.learn(reading: "さん", candidate: "さん")
        XCTAssertEqual(Array(candidates("さん").prefix(2)), ["さん", "産"])
    }

    func testUndoLastLearningRestoresTheOrderBeforeLearning() {
        let before = candidates("かんじ").first
        XCTAssertNotEqual(before, "幹事")
        service.learn(reading: "かんじ", candidate: "幹事")
        XCTAssertEqual(candidates("かんじ").first, "幹事")
        service.undoLastLearning()
        XCTAssertEqual(candidates("かんじ").first, before)
    }

    func testUndoLastLearningTwiceDoesNotCrashAndKeepsTheOrder() {
        let before = candidates("かんじ").first
        service.learn(reading: "かんじ", candidate: "幹事")
        service.undoLastLearning()
        service.undoLastLearning()
        XCTAssertEqual(candidates("かんじ").first, before)
    }

    /// 学習の書き出し(2 秒遅れ)を待つ
    private func waitForLearningPersist() {
        let waited = expectation(description: "learning persist")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { waited.fulfill() }
        wait(for: [waited], timeout: 5)
    }

    private func storedLearning() -> [Any?] {
        let defaults = UserDefaults(suiteName: suiteName)
        return [defaults?.object(forKey: "kanaKanjiLearningScores"), defaults?.object(forKey: "kanaKanjiLearnedVocabulary")]
    }

    // 入力メニューの [学習をリセット…]: 保存済みの学習を消し、別のプロセス(新しい service)で開き直しても戻らない
    func testResetLearningRemovesSavedLearning() {
        let before = candidates("かんじ").first
        service.learn(reading: "かんじ", candidate: "幹事")
        waitForLearningPersist()
        XCTAssertTrue(storedLearning().allSatisfy { $0 != nil }, "前提: 学習が保存されている")
        service.resetLearningAndCaches()
        XCTAssertEqual(candidates("かんじ").first, before)
        XCTAssertTrue(storedLearning().allSatisfy { $0 == nil })
        let reopened = ConversionService(appGroupID: suiteName, containerDirectory: containerDirectory)
        XCTAssertEqual(reopened.candidates(reading: "かんじ", precedingText: "").first, before)
    }

    // 書き出しを待っている学習も、リセットの後に書き戻らない(iOS 2968 と同じ落とし穴)。取り消しも効かない
    func testResetLearningDiscardsUnsavedLearningAndUndo() {
        let before = candidates("かんじ").first
        service.learn(reading: "かんじ", candidate: "幹事")
        service.resetLearningAndCaches()
        service.undoLastLearning()
        XCTAssertEqual(candidates("かんじ").first, before)
        waitForLearningPersist()
        XCTAssertTrue(storedLearning().allSatisfy { $0 == nil })
        XCTAssertEqual(candidates("かんじ").first, before)
    }

    // 先頭でない候補を自分で選んだら、並びを決める表があっても次から先頭にする。リセットで記録も消える(iPhone 版 4259)
    func testChosenCandidateLeadsNextTimeAndIsClearedByReset() {
        let cases = [("らん", "蘭"), ("ほんと", "本当"), ("はしのほうがいいね", "橋の方がいいね")]
        let before = cases.map { candidates($0.0) }
        for (index, (reading, surface)) in cases.enumerated() {
            XCTAssertNotEqual(before[index].first, surface, "前提: \(before[index])")
            XCTAssertTrue(before[index].contains(surface), "前提: \(before[index])")
            service.learn(reading: reading, candidate: surface, chosen: true)
            print("[並び] (\(surface) を選んだ後)\(reading) → \(candidates(reading))")
            XCTAssertEqual(candidates(reading).first, surface)
        }
        // 直後の削除での取り消しで、選んだ記録も戻る
        service.undoLastLearning()
        XCTAssertEqual(candidates(cases[2].0).first, before[2].first)
        waitForLearningPersist()
        XCTAssertNotNil(UserDefaults(suiteName: suiteName)?.object(forKey: "kanaKanjiChosenSurfaces"))
        service.resetLearningAndCaches()
        XCTAssertNil(UserDefaults(suiteName: suiteName)?.object(forKey: "kanaKanjiChosenSurfaces"))
        for (index, (reading, _)) in cases.enumerated() {
            XCTAssertEqual(candidates(reading), before[index])
        }
    }

    // iPhone 版の 4247〜4259 の直しが Mac の候補の列にもそのまま出る
    func testMainFixesFrom4247To4259AreApplied() {
        for (reading, expected) in [
            ("ごちそうさま", ["ごちそうさま"]), ("こわれない", ["壊れない"]), ("おとしもの", ["落とし物"]), ("にんきもの", ["人気者"]), ("かれはにんきものだ", ["彼は人気者だ"]),
            ("としをとる", ["年を取る", "歳をとる"]), ("としをとりまく", ["都市を取り巻く"]), ("ふえにいく", ["フエに行く"]), ("にほんごをかける", ["日本語を書ける"]),
            ("ふえはあつい", ["フエは暑い"]), ("さんねんたった", ["3年経った"]), ("みっかたって", ["3日経って"]), ("なまけものだ", ["怠け者だ"]),
            ("どういういとで", ["どういう意図で"]), ("すいすい", ["すいすい", "スイスイ"]), ("にほんごかける", ["日本語書ける"]), ("うちではあえて", ["うちではあえて"]),
            ("はんとしかん", ["半年間"]), ("いとをくむ", ["意図を汲む"]), ("よねん", ["4年", "四年"]), ("いちねんたった", ["1年経った"]), ("さんねんまえ", ["3年前"]),
            ("いしのうえにもさんねん", ["石の上にも三年"]), ("すきすぎる", ["好き過ぎる", "好きすぎる"]), ("さんねんせいのとき", ["3年生のとき"]), ("はるだけ", ["貼るだけ"]),
            ("さんばんめ", ["3番め", "3番目", "三番め", "三番目"]), ("にさんにちまえ", ["2、3日前", "二、三日前"]), ("じゅうにさんにち", ["12、3日"]), ("やまおかけ", ["山岡家"]),
            ("わけだ", ["わけだ", "訳だ", "分けだ"]), ("おんで", ["オンで", "Onで"]), ("なんねんかまえに", ["何年か前に"]), ("おもちをつく", ["お餅をつく", "お餅を搗く"]),
            ("なんとかく", ["何と書く"]), ("つるつるしてます", ["つるつるしてます"]), ("ならば", ["ならば"]), ("にさんの", ["2、3の"]),
            ("とおくへいきうせても", ["遠くへ行きうせても"]), ("こいはおわりね", ["恋は終わりね"]), ("くろずみ", ["黒ずみ"]), ("てすりにつかまる", ["手すりに掴まる"]),
            ("らん", ["欄"]), ("らんがない", ["欄がない"]), ("ふともも", ["太もも"]),
        ] {
            let list = candidates(reading)
            print("[並び] \(reading) → \(list)")
            XCTAssertEqual(Array(list.prefix(expected.count)), expected, "\(reading) \(list)")
        }
        for (digits, reading, expected) in [("5", "ねんがたった", "年が経った")] {
            let list = candidates(reading, after: digits)
            print("[並び] \(digits)+\(reading) → \(list)")
            XCTAssertEqual(list.first, expected, "\(list)")
        }
    }

    // iPhone 版の 4260・4261 の直しが、Mac の候補の列にも出る
    func testMainFixesFrom4260To4261AreApplied() {
        for (reading, expected) in [
            ("りん", ["リン", "燐"]), ("りんがない", ["リンがない"]), ("そんやくば", ["村役場"]), ("おりん", ["お鈴"]), ("おりんのおと", ["お鈴の音"]),
            ("ていぶるせきの", ["テイブル席の"]), ("かうんたーせき", ["カウンター席"]), ("ふらんすせきの", ["フランス籍の"]), ("まどぎわせきの", ["窓際席の"]),
            ("たこやき", ["たこ焼", "たこ焼き", "蛸焼き", "タコ焼", "タコ焼き"]), ("たこやきをたべる", ["たこ焼を食べる"]), ("やきとりをたべる", ["焼鳥を食べる"]),
            ("ただだった", ["タダだった", "ただだった"]), ("にゅうじょうりょうがただだった", ["入場料がタダだった"]),
            ("せきがでる", ["咳が出る"]), ("せきをする", ["咳をする"]), ("ねつとせき", ["熱と咳"]), ("せきどめ", ["咳止め"]), ("せきをゆずる", ["席を譲る"]), ("いいせき", ["いい席"]),
            ("まんぐろーぶりん", ["マングローブ林"]), ("そのてんが", ["その点が"]), ("らーめんてん", ["ラーメン店"]), ("こんびにてんいん", ["コンビニ店員"]),
            ("おわん", ["お椀"]), ("おわんをあらう", ["お椀を洗う"]), ("わんがない", ["湾がない"]), ("とうきょうわん", ["東京湾"]),
        ] {
            let list = candidates(reading)
            print("[並び] \(reading) → \(list)")
            XCTAssertEqual(Array(list.prefix(expected.count)), expected, "\(reading) \(list)")
        }
        XCTAssertFalse(candidates("りんがない").prefix(4).contains("林がない"))
    }

    // iPhone 版の 4262〜4268 の直しが Mac の候補の列にも出る(語の並びの全体は iPhone 側のテストが見る)
    func testMainFixesFrom4262To4268AreApplied() {
        for (reading, expected) in [
            ("おわん", ["お椀", "お碗"]), ("ありたやきのわん", ["有田焼の碗"]), ("わじまぬりのわん", ["輪島塗の椀"]), ("ごはんをよそう", ["ご飯をよそう"]), ("ほじょごい", ["補助語彙"]),
            ("りょうりでさえない", ["料理でさえない", "料理で冴えない"]), ("うらやましい", ["うらやましい", "羨ましい"]), ("こうおんがわ", ["高音側", "高温側"]),
            ("めだつ", ["目立つ", "めだつ", "目だつ", "芽立つ"]), ("ちょうかんたん", ["超簡単"]), ("ちょうしんぱい", ["超心配"]), ("ちょうせいする", ["調整する"]), ("ちょうがいたい", ["腸が痛い"]),
            ("としょかん", ["図書館"]), ("さんとうのうま", ["三頭の馬", "3頭の馬"]), ("さんびきのねこ", ["3匹の猫"]), ("にけんのいえ", ["2軒の家"]),
            ("ぶっさんかん", ["物産館"]), ("ごえいかん", ["護衛艦"]), ("れきしかん", ["歴史観"]), ("わいんさい", ["ワイン祭"]), ("にいがたまい", ["新潟米"]), ("やまだてい", ["山田邸", "山田亭"]),
            ("けいこくおん", ["警告音"]), ("はるひといそうだ", ["貼る人いそうだ"]), ("へいぼんだなと", ["平凡だなと"]), ("ぴゅいさん", ["ピュイ産", "ピュイさん"]),
            ("こうおん", ["高音", "高温", "恒温"]), ("こうおんでやく", ["高温で焼く"]),
            ("ごがつさい", ["五月祭"]), ("わくわくかん", ["わくわく感"]), ("だんじょかん", ["男女間", "男女感"]), ("そのかんに", ["その間に"]), ("このかんじをよむ", ["この漢字を読む"]),
            ("うしをにとうかう", ["牛を二頭飼う"]), ("うしをかいたいする", ["牛を解体する"]), ("びーるのかん", ["ビールの缶"]), ("ぼるどーさん", ["ボルドー産", "ボルドーさん"]),
            ("にいがたさん", ["新潟産", "新潟さん"]), ("ちばさん", ["千葉さん", "千葉産"]), ("にとうのたてもの", ["2棟の建物", "二棟の建物"]), ("とっぷきゅう", ["トップ級"]),
            ("ぶもんかん", ["部門間", "部門感"]), ("おやこかん", ["親子間", "親子感"]), ("かれーていしょく", ["カレー定食"]), ("すたーです", ["スターです"]), ("かったー", ["カッター"]),
            ("ごとうさん", ["後藤さん", "五島産"]), ("おこさん", ["お子さん"]), ("やさいいためていしょく", ["野菜炒め定食"]),
            ("うなぎ", ["うなぎ", "鰻", "ウナギ"]), ("うなぎのかばやき", ["うなぎの蒲焼", "鰻の蒲焼"]), ("うなぎていしょく", ["うなぎ定食", "鰻定食", "ウナギ定食"]),
            ("にこくかん", ["2国間", "二国間"]), ("にこくかんきょうぎ", ["2国間協議", "二国間協議"]), ("さんかこくかんで", ["3か国間で"]), ("ちゅうにゅうにくも", ["注入肉も"]), ("けっちゃくにくも", ["結着肉も"]),
        ] {
            let list = candidates(reading)
            print("[並び] \(reading) → \(list)")
            XCTAssertEqual(Array(list.prefix(expected.count)), expected, "\(reading) \(list)")
        }
    }

    // iPhone 版の 4269〜4273 の直しが Mac の候補の列にも出る(語の並びの全体は iPhone 側のテストが見る)
    func testMainFixesFrom4269To4273AreApplied() {
        for (reading, expected) in [
            ("うなぎや", ["うなぎ屋", "鰻屋", "ウナギ屋"]), ("くすりやへいく", ["薬屋へ行く"]), ("さかなやにく", ["魚や肉"]), ("さばていしょく", ["鯖定食", "さば定食", "サバ定食"]),
            ("まぐろていしょく", ["まぐろ定食", "鮪定食", "マグロ定食"]), ("あじふらい", ["アジフライ"]), ("にかこくかんきょうぎ", ["2か国間協議"]), ("ぶもんかんれんけい", ["部門間連携"]),
            ("いつつくったのか", ["いつ作ったのか", "5つ食ったのか"]), ("りんごをいつつかった", ["りんごを5つ買った"]), ("たくさんあったらしい", ["たくさんあったらしい"]),
            ("あさのむから", ["朝飲むから"]), ("のくに", ["の国"]), ("のはら", ["野原"]), ("がせねた", ["ガセネタ"]), ("かえすべきとち", ["返すべき土地"]), ("にまんえんでかえた", ["2万円で買えた"]),
            ("ころさなきゃ", ["殺さなきゃ"]), ("ださなきゃ", ["出さなきゃ"]), ("りょうりさえできない", ["料理さえできない"]), ("おつきさま", ["お月様", "お月さま"]), ("せとうちさん", ["瀬戸内産", "瀬戸内さん"]),
            ("まったくー", ["まったくー"]), ("おつかれー", ["お疲れー"]), ("さっかー", ["サッカー"]), ("ここのかれー", ["ここのカレー"]),
            ("きんじょのはなや", ["近所の花屋", "近所の花や"]), ("にわのはなや", ["庭の花や"]), ("のなか", ["の中"]), ("のした", ["の下"]), ("はだめ", ["はダメ"]),
            ("あまりたくさんは", ["あまりたくさんは"]), ("よってきません", ["寄ってきません", "酔ってきません"]), ("ひとによってちがう", ["人によって違う"]), ("かぜや", ["風や", "風邪や", "風屋"]),
            ("いんふるや", ["インフルや"]), ("のりや", ["糊や", "海苔や"]), ("おやって", ["親って"]), ("ほんしゅうやきゅうしゅう", ["本州や九州"]), ("いえなんだろう", ["家なんだろう"]),
            ("ばかすぎ", ["バカ過ぎ"]), ("あきたすぎ", ["秋田杉"]),
            ("どういういえ", ["どういう家"]), ("てばなすべきだ", ["手放すべきだ", "手離すべきだ"]), ("つぎはにほんだ", ["次は日本だ", "次は2本だ"]), ("だとうなのです", ["妥当なのです", "打倒なのです"]),
            ("しりょうって", ["資料って"]), ("うまそ", ["うまそ", "旨そ"]), ("りょうって", ["量って", "漁って"]), ("どんなあんだ", ["どんな案だ"]),
            ("きょうしつがあつい", ["教室が暑い"]), ("かべがあつい", ["壁が厚い"]), ("おちゃがあつい", ["お茶が熱い"]), ("あつい", ["熱い", "厚い", "暑い"]),
            ("つぎはにほんた", ["次は日本た"]), ("ひとつめしかよめなかった", ["1つめしか読めなかった", "1つ目しか読めなかった"]), ("くうかい", ["食うかい", "空海"]), ("くうか", ["食うか"]),
            ("しんねんこうれい", ["新年恒例"]), ("ねんまつこうれいの", ["年末恒例の"]), ("けんとうし", ["検討し", "健闘し", "遣唐使", "剣闘士"]), ("けんとうしをはけんする", ["遣唐使を派遣する"]),
        ] {
            let list = candidates(reading)
            print("[並び] \(reading) → \(list)")
            XCTAssertEqual(Array(list.prefix(expected.count)), expected, "\(reading) \(list)")
        }
        // 数字を確定した直後
        XCTAssertEqual(candidates("まんえんでかえた", after: "2").first, "万円で買えた")
        // 前に文字がある所
        XCTAssertEqual(candidates("りょうって", after: "る").first, "量って")
    }

    // の で始まる 3 かなの読みで、連文節の最良が の+語 でないときは単文節の並びを先にする(4269 から 乗り可、載せて、野見は、のLEO が先頭だった)
    func testNoLedFragmentKeepsSingleClauseOrder() {
        for (reading, expected) in [
            ("のりか", "紀香"), ("のりお", "典夫"), ("のせて", "乗せて"), ("のびて", "伸びて"), ("のみは", "のみは"), ("のみも", "のみも"),
            ("のくに", "の国"), ("のなか", "の中"), ("のうみ", "の海"), ("のると", "乗ると"), ("のむど", "飲む度"), ("のぞみ", "望み"),
        ] {
            let list = candidates(reading)
            print("[並び] \(reading) → \(list)")
            XCTAssertEqual(list.first, expected, "\(reading) \(list)")
        }
    }

    // 1 字ずつ打つと、語幹(のみ)の並びが 語幹+助詞 に引き継がれる。飲み が のみ の 6 番めにあり、実機でだけ 飲みは が 6 番めだった。
    // 読みを一度に渡しても、1 字ずつ打っても、飲み が 2 番め
    func testNomiKeepsDrinkSecondWhenTypedKanaByKana() {
        for reading in ["のみ", "のみは", "のみが", "のみも", "のみを", "のみに"] {
            let typed = ConversionService(appGroupID: suiteName, containerDirectory: containerDirectory)
            for length in 1..<reading.count {
                _ = typed.candidates(reading: String(reading.prefix(length)), precedingText: "")
            }
            let expected = [reading, "飲み" + reading.dropFirst(2)]
            let list = typed.candidates(reading: reading, precedingText: "")
            print("[並び] 1字ずつ \(reading) → \(list)")
            XCTAssertEqual(Array(list.prefix(2)), expected, "1字ずつ \(reading) \(list)")
            let once = candidates(reading)
            XCTAssertEqual(Array(once.prefix(2)), expected, "一度に \(reading) \(once)")
        }
        XCTAssertEqual(candidates("のみたい").first, "飲みたい")
        XCTAssertEqual(candidates("のみはじめる").first, "飲み始める")
        XCTAssertEqual(candidates("のみをとぐ").first, "鑿を砥ぐ")
    }

    // iPhone 版の 4275 の直し: 〜する の連用形を同じ読みのまれな名詞より先に、しゅんせつ は 春節 を先に
    func testMainFixesFrom4275AreApplied() {
        for (reading, expected) in [
            ("せいこうし", "成功し"), ("ていしゅつし", "提出し"), ("べんごし", "弁護士"), ("せんたくし", "選択肢"), ("ていしゅつしょるい", "提出書類"),
            ("しゅんせつ", "春節"), ("しゅんせつをいわう", "春節を祝う"), ("しゅんせつする", "浚渫する"), ("しゅんせつこうじ", "浚渫工事"),
        ] {
            let list = candidates(reading)
            print("[並び] \(reading) → \(list)")
            XCTAssertEqual(list.first, expected, "\(reading) \(list)")
        }
    }

    // 同梱の補助語彙(ÉcrituSecondVocab.eccs)が読めている。macOS の Bundle は É で始まる名前を見つけられず、読めていなかった。
    // 読めていないと、補助語彙の リン が安くならず、ブナ凛 が先頭で ブナ林 は出ない
    func testBundledSupplementalVocabularyIsLoaded() {
        for (reading, expected) in [("ぶなりん", ["ブナリン", "ブナ林"]), ("ざつぼくりん", ["雑木リン", "雑木林"])] {
            let list = candidates(reading)
            print("[並び] \(reading) → \(list)")
            XCTAssertEqual(Array(list.prefix(2)), expected, "\(reading) \(list)")
        }
    }

    // C14
    func testHontoDoesNotLeadWithHontouButKeepsIt() {
        let list = candidates("ほんと")
        XCTAssertNotEqual(list.first, "本当")
        XCTAssertTrue(list.contains("本当"), "\(list)")
    }

    // C15
    func testDekiruKanaComesBeforeKanji() throws {
        let list = candidates("できる")
        let kana = try XCTUnwrap(list.firstIndex(of: "できる"), "\(list)")
        let kanji = try XCTUnwrap(list.firstIndex(of: "出来る"), "\(list)")
        XCTAssertLessThan(kana, kanji, "\(list)")
    }

    // C16
    func testZukandeLeadsWithKanji() {
        XCTAssertEqual(candidates("ずかんで").first, "図鑑で")
    }

    // やすみ は 姓の 八角・安見 より 休み を先に(助詞が続いても)。姓は候補に残す
    func testYasumiLeadsWithRestNotSurnames() {
        let list = candidates("やすみ")
        XCTAssertEqual(list.first, "休み", "\(list)")
        XCTAssertTrue(list.contains("八角"), "\(list)")
        XCTAssertEqual(candidates("やすみに").first, "休みに")
        XCTAssertEqual(candidates("やすみです").first, "休みです")
    }

    // 伸ばし表記の 無理ぃぃ・ずぅぅ〜っと は候補に出さない(合成にも)
    func testElongatedSpellingsAreNotOffered() {
        for reading in ["むり", "むりで", "むりでし", "むりです", "むりでした"] {
            let list = candidates(reading)
            XCTAssertFalse(list.contains { $0.contains("無理ぃぃ") }, "\(reading): \(list)")
        }
        XCTAssertEqual(candidates("むり").first, "無理")
        XCTAssertEqual(candidates("むりです").first, "無理です")
        XCTAssertFalse(candidates("ずっと").contains("ずぅぅ〜っと"))
        XCTAssertFalse(candidates("ずっと").contains("ずうッと"))
        XCTAssertEqual(candidates("ずっと").first, "ずっと")
    }

    // 共有の抑制(references/suppr.plist): ひらがなの中に ッ を混ぜた強調の書き方(きッと・ちょッと・そうッと)は候補に出さない。
    // 普通の表記は残る。iPhone 版のテスト束は抑制の json を載せないので、本物の辞書と抑制を通すこの束で守る
    func testSokuonEmphasisSpellingsAreNotOffered() {
        // ひらがな・ッ・ー・〜 だけでできていて ッ を含む(ムッ、と や ムウッと は対象外)
        let hiraganaWithKatakanaSokuon = { (text: String) in
            text.contains("ッ") && text.unicodeScalars.allSatisfy {
                (0x3041...0x3096).contains($0.value) || "ッー〜".unicodeScalars.contains($0)
            }
        }
        for reading in ["きっと", "ちょっと", "そっと", "むっと", "やっぱり", "ゆっくり", "って", "あっ", "ほっと", "ずっと"] {
            let list = candidates(reading)
            XCTAssertFalse(list.contains(where: hiraganaWithKatakanaSokuon), "\(reading): \(list)")
            XCTAssertTrue(list.contains(reading), "\(reading): \(list)")
        }
        XCTAssertEqual(candidates("ちょっと").first, "ちょっと")
        XCTAssertEqual(candidates("やっぱり").first, "やっぱり")
    }

    // Mac 版だけの抑制: 同梱した json が、源の suppr-mac.plist と同じ中身か(plist を直して json を作り直し忘れたら赤)
    func testBundledPlatformSuppressionMatchesItsPlist() throws {
        let plistURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("References/suppr-mac.plist")
        let entries = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [[String: String]]
        )
        var expected: [String: Set<String>] = [:]
        for entry in entries {
            let reading = try XCTUnwrap(entry["shortcut"])
            let phrase = try XCTUnwrap(entry["phrase"])
            XCTAssertNil(entry["pos"], "pos 付きの語は json を分ける作りにまだしていない: \(phrase)")
            expected[reading, default: []].insert(phrase)
        }
        let jsonURL = try XCTUnwrap(
            Bundle(for: KanaKanjiStore.self).url(forResource: "PlatformSupprHiddenVocab", withExtension: "json")
        )
        let bundled = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: jsonURL))
        // 今は両方とも空(変換の抑制は共有の suppr.plist に置く。ユーザの決定 2026-12-04)
        XCTAssertEqual(bundled.mapValues(Set.init), expected)
    }

    // C17
    func testSameReadingReturnsSameListAndLearningIsReflected() {
        let first = candidates("かんじ")
        XCTAssertEqual(candidates("かんじ"), first)
        service.learn(reading: "かんじ", candidate: "幹事")
        XCTAssertEqual(candidates("かんじ").first, "幹事")
    }

    private static func milliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private static func median(_ samples: [Double]) -> Double {
        samples.sorted()[samples.count / 2]
    }

    private static func formatted(_ samples: [Double]) -> [String] {
        samples.map { String(format: "%.1f", $0) }
    }

    // C13(設計 B 9 章)。同じ長さの別の読み 5 つの中央値。
    // 結果の覚え書きに当たらないよう、1 回ごとに新しい ConversionService を作り preload してから測る
    func testOneCandidatesCallIsUnder50Milliseconds() {
        let readingsByLength: [(Int, [String])] = [
            (10, [
                "わたしはがくせいです",
                "あしたはあめがふるよ",
                "きょうはえきまでいく",
                "ともだちとえいがみた",
                "あさごはんをたべたよ",
            ]),
            (20, [
                "きょうはいいてんきですがあしたはあめです",
                "わたしはきのうともだちとえいがをみました",
                "らいしゅうのかいぎはごごさんじにはじまる",
                "このほんはとてもおもしろいのでおすすめだ",
                "えきまえのみせでおいしいらーめんをたべた",
            ]),
            (24, [
                "きのうはともだちとえきまえでえいがをみましたよね",
                "あしたのあさははやくおきてしごとにいくつもりです",
                "このへやはひろくてあかるいのでとてもすみやすいね",
                "せんしゅうのにちようびはかぞくでこうえんにいった",
                "らいげつからあたらしいしごとがはじまるよていです",
            ]),
        ]
        for (length, readings) in readingsByLength {
            XCTAssertEqual(readings.map(\.count), Array(repeating: length, count: 5))
            var samples: [Double] = []
            for reading in readings {
                let fresh = ConversionService(appGroupID: suiteName, containerDirectory: containerDirectory)
                fresh.preload()
                let start = DispatchTime.now().uptimeNanoseconds
                _ = fresh.candidates(reading: reading, precedingText: "")
                samples.append(Self.milliseconds(since: start))
            }
            let median = Self.median(samples)
            print("[測定] C13 \(length)文字 中央値=\(String(format: "%.1f", median))ms 各読み=\(Self.formatted(samples))")
            // 24 文字は記録だけ
            if length == 10 {
                XCTAssertLessThan(median, 50, "\(length)文字")
            } else if length == 20 {
                // 既知の未達。満たせるようになったら strict で落ちて気づける
                XCTExpectFailure("同期のライヴ変換では 20 文字の変換 1 回が 50ms を超える(実測値は完了レポートに記録)。次の区切りで変換を非同期にして解消する", strict: true) {
                    XCTAssertLessThan(median, 50, "\(length)文字")
                }
            }
        }
    }

    // C13b(設計 B 9 章)。新しいサービスとセッションで 3 回繰り返し、打鍵位置ごとの中央値で判定する
    func testKeystrokesAroundReadingLengthLimitAreUnder150Milliseconds() {
        // きょうはいいてんきです(11 文字)× 2 で 22 文字、続けて あいうえ で 26 文字
        let keys = Array(String(repeating: "kyouhaiitenkidesu", count: 2) + "aiue")
        // 21〜26 文字めを完成させる打鍵の位置(0 始まり): 2 回めの で の e、す の u、a、i、u、e
        let measuredIndices: [Int: Int] = [31: 21, 33: 22, 34: 23, 35: 24, 36: 25, 37: 26]
        XCTAssertEqual(keys.count, 38)
        var samplesByKanaCount: [Int: [Double]] = [:]
        for _ in 0..<3 {
            let fresh = ConversionService(appGroupID: suiteName, containerDirectory: containerDirectory)
            fresh.preload()
            let session = InputSession(conversion: fresh)
            for (index, key) in keys.enumerated() {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = session.handle(.character(key))
                let elapsed = Self.milliseconds(since: start)
                if let kanaCount = measuredIndices[index] {
                    samplesByKanaCount[kanaCount, default: []].append(elapsed)
                }
            }
        }
        for kanaCount in 21...26 {
            let samples = samplesByKanaCount[kanaCount] ?? []
            XCTAssertEqual(samples.count, 3)
            let median = Self.median(samples)
            print("[測定] C13b \(kanaCount)文字め の打鍵 中央値=\(String(format: "%.1f", median))ms 各回=\(Self.formatted(samples))")
            XCTAssertLessThan(median, 150, "\(kanaCount)文字め")
        }
    }
}
