import EcrituConversion
import SwiftUI

// 設定画面の中身(X.1〜X.15)。見出し・選択肢・説明は iPhone のアプリ(App/SettingsSectionViews+Conversion.swift の
// 各カード)と同じ文。数字と日本語の間の空白だけ詰めた。変えるとすぐ ConversionSettingsModel が ConversionService へ渡す

struct ConversionSettingsView: View {
    @ObservedObject var model: ConversionSettingsModel

    var body: some View {
        Form {
            headerSection
            // 説明文は iPhone 版と同じく 3 つの初期設定の値に触れるが、Mac 版には初期設定の切り替えがまだ無い
            Section {
                Text("Mac 版は現代的初期設定の値で始まります。各項目の説明にある戦略的初期設定・保守的初期設定は、iPhone 版で選べる初期設定です。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            registeredWordsSection
            deleteKeySection
            candidateSourceModeSection
            historicalKanaSection
            iterationMarkSection
            scriptVariantModeSection(
                title: "X.4 カタカナ強調表記の候補",
                selection: $model.settings.katakanaEmphasisMode,
                footnote: "辞書が収穫した『ウマイ/コレ/ばかリ』のような読みのカタカナ化表記の扱いです。抑制=候補に出さない(3つの初期設定とも)、リスト後方=候補の末尾に回す、同列に使う=通常の順位。パンやアンケートのような外来語のカタカナは対象外です。"
            )
            scriptVariantModeSection(
                title: "X.5 交ぜ書きの候補",
                selection: $model.settings.mixedScriptMode,
                footnote: "『まん延(蔓延)』『作ひん(作品)』のような、漢字の一部をかなに開いた交ぜ書き表記の扱いです。抑制=候補に出さない(3つの初期設定とも)、リスト後方=候補の末尾に回す、同列に使う=通常の順位。『子ども』など定着した表記は対象外です。"
            )
            scriptVariantSuppressionSection
            compoundReadingSection
            kanaSpellingSection
            kanjiRewriteSection
            lateStandardizedRewriteSection
            kaCounterVariantSection
            inflectionalKanaVariantSection
            meSuffixSection
            numeralStyleSection
            katakanaMiddleDotSection
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 360)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            model.reloadRegisteredWords()
        }
    }

    // MARK: - 見出し

    /// iPhone のアプリの見出し(App/ContentView.swift の AppLogoDisplay と édition n°)と同じ画像と版。
    /// テスターが不具合を知らせるときに版を書き写せるよう、文字は選べるようにする
    private var headerSection: some View {
        Section {
            VStack(spacing: 8) {
                if let image = Self.headerImage {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 92, height: 92)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: Color.black.opacity(0.12), radius: 5, y: 2)
                        .accessibilityLabel("écritu")
                }
                Text(Self.versionText)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
    }

    private static let headerImage: NSImage? = Bundle.main.image(forResource: "logo")

    /// 例: version 0.1 – édition n°3960 (2026-11-30)
    static func makeVersionText(infoDictionary info: [String: Any]) -> String {
        let version = (info["CFBundleShortVersionString"] as? String) ?? "?"
        let edition = (info["CFBundleVersion"] as? String) ?? "?"
        var text = "version \(version) – édition n°\(edition)"
        if let date = editionDateText(from: info["EcrituEditionUpdatedAt"] as? String) {
            text += " (\(date))"
        }
        return text
    }

    private static let versionText = makeVersionText(infoDictionary: Bundle.main.infoDictionary ?? [:])

    /// 20261130083228 → 2026-11-30。月日はゼロ詰めのまま(iPhone 版の editionDateText は 2026-12-5 のように詰めない)
    static func editionDateText(from rawValue: String?) -> String? {
        guard let rawValue, rawValue.count >= 8, rawValue.allSatisfy(\.isASCII),
              Int(rawValue.prefix(8)) != nil else {
            return nil
        }
        let year = rawValue.prefix(4)
        let month = rawValue.dropFirst(4).prefix(2)
        let day = rawValue.dropFirst(6).prefix(2)
        return "\(year)-\(month)-\(day)"
    }

    // MARK: - 自分で登録した語

    private var registeredWordsSection: some View {
        Section {
            if model.registeredWords.isEmpty {
                Text("自分で登録した語はありません。")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.registeredWords) { word in
                HStack {
                    Text(word.surface)
                        .textSelection(.enabled)
                    Text(word.reading)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("削除", role: .destructive) {
                        model.removeRegisteredWord(word)
                    }
                    .accessibilityLabel("\(word.surface)を削除")
                }
            }
        } header: {
            SettingsSectionHeader(title: "自分で登録した語")
        } footer: {
            Footnote("候補の最後に出るカタカナ(ほし の ホシ など)を選んで確定すると、ここに登録され、次からは先に出ます。[学習をリセット…]では消えません。[削除]を押すと、登録とその語の学習をすぐに消します。")
        }
    }

    // MARK: - M.1(Mac 版だけの項目)

    private var deleteKeySection: some View {
        Section {
            Toggle("最初の削除で全体をひらがなに戻す", isOn: $model.deleteRevertsToKanaFirst)
                .toggleStyle(.switch)
        } header: {
            SettingsSectionHeader(title: "M.1 変換中の削除キー")
        } footer: {
            Footnote("未確定の文字が変換されているときに削除キー(delete)を押した場合の動きです。オンにすると、1回めは文字を消さずに全体をひらがなに戻し、2回めからひらがなを1文字ずつ消します。続けて文字を打つと、また変換されます。オフにすると、1回めから1文字ずつ消して、残りを変換し直します。初期設定はオフです。Mac 版だけの項目です。")
        }
    }

    // MARK: - X.1〜X.5

    /// X.1 の選択肢の並びと表示名(iOS: App/SettingsModels.swift の KanaKanjiCandidateSourceModeOption)
    private static let candidateSourceModes: [(mode: KanaKanjiCandidateSourceMode, title: String)] = [
        (.normalise, "normalisé"), (.surface, "surface"), (.lesDeux, "les deux"),
    ]

    private var candidateSourceModeSection: some View {
        Section {
            Picker("かな漢字候補モード", selection: $model.settings.candidateSourceMode) {
                ForEach(Self.candidateSourceModes, id: \.mode) { option in
                    Text(option.title).tag(option.mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        } header: {
            SettingsSectionHeader(title: "X.1 かな漢字候補モード")
        } footer: {
            Footnote("システム辞書候補の採用基準を切り替えます。surface / normalisé / les deux を選べます。初期設定は3つとも surface です。")
        }
    }

    private var historicalKanaSection: some View {
        Section {
            Toggle("旧仮名遣いの候補を含める", isOn: $model.settings.historicalKanaAllowed)
                .toggleStyle(.switch)
        } header: {
            SettingsSectionHeader(title: "X.2 旧仮名遣い候補")
        } footer: {
            Footnote("『かえる→変へる』『なおさら→なほ更』のような歴史的仮名遣いの表記を変換結果に含めるかを切り替えます。人名と、都をどり のような固有名詞はオフでも出します。初期設定は3つともオフ(現代仮名遣いのみ)です。")
        }
    }

    private var iterationMarkSection: some View {
        Section {
            Toggle("仮名の踊り字の候補を含める", isOn: $model.settings.iterationMarkAllowed)
                .toggleStyle(.switch)
        } header: {
            SettingsSectionHeader(title: "X.3 仮名の踊り字候補")
        } footer: {
            Footnote("かな踊り字(繰り返し記号 ゝ/ゞ/ヽ/ヾ。いゝ/こゝ/バナヽ 等)を含む表記を変換結果に含めるかを切り替えます。初期設定は3つともオフです。追加語彙・学習語彙の語(祇園 さゝ木 等)は設定に関わらず出ます。※漢字の々(人々/時々 等)は常に有効です。")
        }
    }

    /// X.4・X.5 の選択肢の並びと表示名(iOS: App/SettingsModels.swift の ScriptVariantModeOption)
    private static let scriptVariantModes: [(mode: ScriptVariantCandidateMode, title: String)] = [
        (.suppress, "抑制"), (.demote, "リスト後方"), (.normal, "同列に使う"),
    ]

    private func scriptVariantModeSection(
        title: String,
        selection: Binding<ScriptVariantCandidateMode>,
        footnote: String
    ) -> some View {
        Section {
            Picker(title, selection: selection) {
                ForEach(Self.scriptVariantModes, id: \.mode) { option in
                    Text(option.title).tag(option.mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        } header: {
            SettingsSectionHeader(title: title)
        } footer: {
            Footnote(footnote)
        }
    }

    // MARK: - X.6・X.7・X.8

    private var scriptVariantSuppressionSection: some View {
        Section {
            Toggle("旧字体を抑制\n(氣持→気持、會社→会社)", isOn: membership(\.suppressedScriptVariants, .kyujitai))
            Toggle("異体字を抑制\n(飜訳→翻訳、每日→毎日)", isOn: membership(\.suppressedScriptVariants, .itaiji))
            Toggle("見分けにくい字形を抑制\n(嚙む→噛む、吞む→呑む、讚歌→讃歌)", isOn: membership(\.suppressedScriptVariants, .lookalike))
            Toggle("略字を抑制\n(仝じ→同じ、卆→卒)", isOn: membership(\.suppressedScriptVariants, .ryakuji))
            Toggle("紛らわしい別字を抑制\n(聯合→連合)", isOn: membership(\.suppressedScriptVariants, .confusable))
            Toggle("人名で生きている異体字も抑制\n(邊→辺、龍→竜、嶋→島)", isOn: membership(\.suppressedScriptVariants, .personNameVariant))
        } header: {
            SettingsSectionHeader(title: "X.6 旧字体・異体字の候補")
        } footer: {
            Footnote("同じ読みに現代の標準字体の候補があるときだけ、古い字体の候補を出さないようにします。標準字体の候補が無い語(和氣あず未、國場組、守禮門、魚香肉絲 など)はそのまま出ます。人名の姓・名(小野澤、千惠、眞子)は設定に関わらず常に出ます。追加語彙に登録した語も対象外です。[見分けにくい字形]は旧字体・異体字のうち候補欄で標準字体と見分けられない字で、旧字体や異体字を出す設定にしても、これをオンにしておけば選び間違いを防げます。最後の項目は初期設定は3つともオフで、辺/邊 のように人名表記として生きている字を残します。")
        }
        .toggleStyle(.switch)
    }

    /// X.7・X.8 の例として並べる語の数(超えたら「など」。iOS の KanaSpellingSettingsSection.exampleLimit と同じ)
    private static let exampleLimit = 12

    /// 表記を、同じものを除いて先頭から exampleLimit 個まで並べる(iOS と同じ作り方)
    private static func examples(_ surfaces: [String]) -> String {
        var seen = Set<String>()
        let unique = surfaces.filter { seen.insert($0).inserted }
        let shown = unique.prefix(exampleLimit).joined(separator: "、")
        return unique.count > exampleLimit ? shown + " など" : shown
    }

    /// X.7 の仲間ごとの例(CompoundReadingTable の各仲間の先頭から)
    private static let compoundReadingExamples: [CompoundReadingCategory: String] = Dictionary(
        uniqueKeysWithValues: CompoundReadingCategory.allCases.map { category in
            (category, examples((CompoundReadingTable.entries[category] ?? []).map(\.surface)))
        }
    )

    /// X.7 の例外の組ごとの例(仲間の順に、よく使う語の組 1・2 の語を拾う。iOS と同じ)
    private static let compoundReadingCommonExamples: [Int: String] = Dictionary(
        uniqueKeysWithValues: [1, 2].map { group in
            (group, examples(CompoundReadingCategory.allCases.flatMap { category in
                (CompoundReadingTable.entries[category] ?? []).filter { $0.commonGroup == group }.map(\.surface)
            }))
        }
    )

    /// X.8 の仲間ごとの例(KanaSpellingTable の各仲間の先頭から)
    private static let kanaSpellingExamples: [KanaSpellingCategory: String] = Dictionary(
        uniqueKeysWithValues: KanaSpellingCategory.allCases.map { category in
            (category, examples((KanaSpellingTable.entries[category] ?? []).map(\.surface)))
        }
    )

    private var compoundReadingSection: some View {
        Section {
            ForEach(CompoundReadingCategory.allCases, id: \.self) { category in
                Toggle(
                    "\(category.title)を抑制\n(\(Self.compoundReadingExamples[category] ?? ""))",
                    isOn: membership(\.suppressedCompoundReadings, category)
                )
                .toggleStyle(.switch)
            }
            ForEach([1, 2], id: \.self) { group in
                Toggle(
                    "よく使うので例外にする(\(group))\n(\(Self.compoundReadingCommonExamples[group] ?? ""))",
                    isOn: membership(\.keptCommonCompoundReadingGroups, group)
                )
                .toggleStyle(.checkbox)
            }
        } header: {
            SettingsSectionHeader(title: "X.7 名詞以外の熟字訓など")
        } footer: {
            Footnote("漢字2字以上をまとめて訓で読む語(名詞以外の熟字訓)、当て字、踊り字で書く重ね言葉などです。オンにした仲間は漢字の候補を出さず、かなを出します。活用する語(美味しい・躊躇う など)は活用形もまとめて抑制し、追加語彙に登録してあっても抑制します。活用しない語は、追加語彙に登録した語と学習した語は対象外です。オフにした仲間には何もしません(辞書の順のまま)。[よく使うので例外にする(1)][よく使うので例外にする(2)]をオンにすると、それぞれ括弧の中の語のようによく使うものは、仲間をオンにしていても抑制しません。(2)は 美味しい・上手い・素敵 のような評価の言葉で、(1)はそれ以外のよく使う語です。[抑制語彙]に入っている語は、ここの設定に関わらず抑制します。現代的初期設定は4つともオンで例外は(1)だけオン、戦略的初期設定は4つともオンで例外は2つともオフ、保守的初期設定は4つともオフで例外は2つともオンです。")
        }
    }

    private var kanaSpellingSection: some View {
        Section {
            ForEach(KanaSpellingCategory.allCases, id: \.self) { category in
                // 『漢字の〜を抑制』(語そのものでなく漢字表記を抑制する、と分かるように。iOS 4074 と同じ)
                Toggle(
                    category == .adverbKanaFirst
                        ? "漢字の副詞を抑制(漢字でもよく書くもの)\n(\(Self.kanaSpellingExamples[category] ?? ""))"
                        : "漢字の\(category.title)を抑制\n(\(Self.kanaSpellingExamples[category] ?? ""))",
                    isOn: membership(\.suppressedKanaSpellings, category)
                )
            }
        } header: {
            SettingsSectionHeader(title: "X.8 その他かな書きすべき言葉")
        } footer: {
            Footnote("漢字で書けるけれど、今の文章ではかなで書くことが多い言葉です。オンにした仲間は漢字の候補を出さず、かなだけを出します。オフにした仲間も、かなを先頭にして漢字はその後ろに並べます。[漢字の副詞を抑制(漢字でもよく書くもの)]は、一層・決して・丁度 のように漢字でもよく書く副詞で、オフのときはかなを先頭にして漢字も出します。『恐らく雨』『して下さい』のような続きの中の漢字もかなにします(1字の語は 事件・為替・時計 などを巻き込まないよう、その語だけを打ったときに限ります)。追加語彙に登録した語と、学習した語は対象外です。所謂・流石・沢山 のような名詞以外の熟字訓・当て字などは X.7 で切り替えます。現代的初期設定と戦略的初期設定は[漢字の副詞を抑制(漢字でもよく書くもの)]だけがオフで、ほかの5つはオンです。保守的初期設定は6つともオフです。")
        }
        .toggleStyle(.switch)
    }

    // MARK: - X.9・X.10

    /// X.9 の例に並べる書きかえ前の語(iOS の KanjiRewriteSettingsSection.exampleBefores と同じ)。表に無い語は落とす
    private static let kanjiRewriteExampleBefores = [
        "醗酵", "廻転", "衣裳", "暗誦", "編輯", "叡智", "蒸溜", "交叉", "奇蹟", "註釈", "根柢", "洗滌", "刺戟", "綜合", "抒情",
        "障碍", "稀少", "史蹟", "防禦", "颱風", "煽情", "弘報", "熔接", "蒐集", "古稀", "下剋上", "掩護", "恩誼", "遺蹟",
    ].filter { KanjiRewriteTable.afterByBefore[$0] != nil }

    private static func kanjiRewriteSubtitle(for option: KanjiRewritePreference) -> String {
        switch option {
        case .beforeOnly:
            return kanjiRewriteExampleBefores.joined(separator: "、") + " など"
        case .afterOnly:
            return kanjiRewriteExampleBefores.compactMap { KanjiRewriteTable.afterByBefore[$0] }.joined(separator: "、") + " など"
        case .bothBeforeFirst:
            return "両方を出し、本来の漢字を先に(醗酵 → 発酵)"
        case .bothAfterFirst:
            return "両方を出し、常用漢字を先に(発酵 → 醗酵)"
        }
    }

    private var kanjiRewriteSection: some View {
        Section {
            KanjiRewriteOptionList(selection: $model.settings.kanjiRewrite, subtitle: Self.kanjiRewriteSubtitle(for:))
            Footnote("表外字を同じ音の常用漢字に置き換えた書き方(1956年 国語審議会報告『同音の漢字による書きかえ』の\(KanjiRewriteTable.switchablePairs.count)語)の扱いを選びます。『醗酵前』『蒸溜所』のような、その語を含む語にも効きます。1字単位の書きかえ(廻→回、智→知 など)は人名・地名を巻き込むので対象外です。報告にある 智慧→知恵 も対象外です(智慧 は仏教の語でもあり、字を替えただけの組ではないため)。報告の後に常用漢字に加わった字の組(臆測⇄憶測、肝腎⇄肝心、研磨⇄研摩 など)は X.10 で選びます。追加語彙に登録した語と、学習した語は対象外です。現代的初期設定は[両方(本来の漢字を先に)]、戦略的初期設定は[本来の漢字だけ]、保守的初期設定は[両方(常用漢字を先に)]です。")
            Toggle("日常語は常用漢字を先に(例外)", isOn: $model.settings.kanjiRewriteEverydayException)
                .toggleStyle(.switch)
            Footnote("了解・了承・回復・連想・制御 のように、日常では常用漢字側ばかりを使う語(\(KanjiRewritePreference.everydayAfterFirstPairs.sorted().joined(separator: "・")))は、上の設定が『本来の漢字だけ』や『本来の漢字を先に』でも、常用漢字を先に出し、本来の漢字は後ろに出します。オフにすると、これらの語も上の設定どおりになります。現代的初期設定と保守的初期設定はオン、戦略的初期設定はオフです。")
        } header: {
            SettingsSectionHeader(title: "X.9 常用漢字による書きかえ")
        }
    }

    /// X.10 の例に並べる書きかえ前の語(iOS の LateStandardizedRewriteSettingsSection.exampleBefores と同じ)。表に無い語は落とす
    private static let lateStandardizedExampleBefores = ["臆測", "肝腎", "研磨"].filter { before in
        KanjiRewriteTable.lateStandardizedPairs.contains { $0.before == before }
    }

    private static func lateStandardizedSubtitle(for option: KanjiRewritePreference) -> String {
        switch option {
        case .beforeOnly:
            return lateStandardizedExampleBefores.joined(separator: "、") + " など"
        case .afterOnly:
            return lateStandardizedExampleBefores.compactMap { before in
                KanjiRewriteTable.lateStandardizedPairs.first { $0.before == before }?.after
            }.joined(separator: "、") + " など"
        case .bothBeforeFirst:
            return "両方を出し、本来の漢字を先に(臆測 → 憶測)"
        case .bothAfterFirst:
            return "両方を出し、常用漢字を先に(憶測 → 臆測)"
        }
    }

    private var lateStandardizedRewriteSection: some View {
        Section {
            KanjiRewriteOptionList(selection: $model.settings.lateStandardizedRewrite, subtitle: Self.lateStandardizedSubtitle(for:))
        } header: {
            SettingsSectionHeader(title: "X.10 常用漢字による書きかえ(後に追加)")
        } footer: {
            Footnote("1956年の報告『同音の漢字による書きかえ』の語のうち、報告の後に本来の漢字が常用漢字表に加わった組(甚・磨・妄は1981年、闇・臆・潰・毀・窟・腎・汎は2010年。\(KanjiRewriteTable.lateStandardizedPairs.count)組)の扱いを選びます。臆測⇄憶測、肝腎⇄肝心、研磨⇄研摩 のような組です。今はどちらの字も常用漢字なので、その字を含む別の語(肝腎症候群、研磨材 など)は書きかえません。追加語彙に登録した語と、学習した語は対象外です。現代的初期設定は[両方(本来の漢字を先に)]、戦略的初期設定は[本来の漢字だけ]、保守的初期設定は[両方(常用漢字を先に)]です。")
        }
    }

    // MARK: - X.11・X.12

    private var kaCounterVariantSection: some View {
        Section {
            ForEach(Array(model.settings.kaCounterVariants.order.enumerated()), id: \.element) { index, variant in
                kaCounterVariantRow(variant, index: index)
            }
        } header: {
            SettingsSectionHeader(title: "X.11 助数詞型suffixe / 数詞類別suffixe – ka", subtitle: "un endroit, deux endroits, …")
        } footer: {
            Footnote("数を数える言い方の『か』(1か所、数か月、何か国 など)を、どの表記で、どの順に出すかを決めます。行の右の上下のボタンで順序が変わり、スイッチを切った表記は候補に出しません。現代的初期設定と保守的初期設定は か・箇・ヶ・カ を出し、戦略的初期設定は か だけを出します。並びの初期値は か → 箇 → ヶ → カ → ヵ → 個 → ケ です。\n\n公用文では『か所・か月』または『箇所・箇月』と書くのが標準で、新聞は『か所・か月』です。ここで決めた順は変換候補の並びの初期状態で、いつも選ぶ表記は学習によってその上に出ます。")
        }
    }

    /// 1行: 表記・上下へ移すボタン・出す/出さないのスイッチ。並べ替えはボタンで行なう
    /// (Form の中では行のドラッグで並べ替えられないため)
    private func kaCounterVariantRow(_ variant: KaCounterVariant, index: Int) -> some View {
        let preference = model.settings.kaCounterVariants
        let isEnabled = preference.enabled.contains(variant)
        return HStack(spacing: 8) {
            Text(variant.title)
                .foregroundStyle(isEnabled ? .primary : .secondary)
            Spacer(minLength: 0)
            Button {
                moveKaCounterVariant(at: index, by: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(index == 0)
            .help("上へ")
            Button {
                moveKaCounterVariant(at: index, by: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(index == preference.order.count - 1)
            .help("下へ")
            Toggle("", isOn: membership(\.kaCounterVariants.enabled, variant))
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }

    private func moveKaCounterVariant(at index: Int, by offset: Int) {
        var preference = model.settings.kaCounterVariants
        let target = index + offset
        guard preference.order.indices.contains(index), preference.order.indices.contains(target) else {
            return
        }
        preference.order.swapAt(index, target)
        model.settings.kaCounterVariants = preference
    }

    private var inflectionalKanaVariantSection: some View {
        Section {
            ForEach(InflectionalKanaVariantGroup.allCases) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.title)
                        .font(.subheadline.weight(.semibold))
                    Text(group.examples)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Picker(group.title, selection: inflectionalModeBinding(for: group)) {
                        ForEach(InflectionalKanaVariantMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
        } header: {
            SettingsSectionHeader(title: "X.12 送り仮名の許容形 – orthographe", subtitle: "送り仮名の付け方(1973年内閣告示)の許容")
        } footer: {
            Footnote("送り仮名には本則のほかに許容された書き方があります(終わる⇄終る、取り扱う⇄取扱う、届け⇄届)。許容形を候補に出すか、出すならどちらを先にするかをグループごとに決めます。現代的初期設定は語幹の中だけ本則だけで、ほかの2つは本則を先に許容形も出します。戦略的初期設定はどのグループも本則だけ、保守的初期設定はどのグループも本則を先に許容形も出します。\n\n慣用で送り仮名を付けない語(受付、取引、割引、申込、日付、番組、入口、締切 など)と、名詞として送らない語(話、光、係、組、次、隣 など)はここでの対象外で、常にそのまま出ます。学習した表記と追加語彙に登録した表記は、この設定に関わらず候補に出ます。出荷時の追加語彙には 行なう がこの例外として登録してあります。")
        }
    }

    private func inflectionalModeBinding(for group: InflectionalKanaVariantGroup) -> Binding<InflectionalKanaVariantMode> {
        Binding(
            get: { model.settings.inflectionalKanaVariants.mode(for: group) },
            set: { model.settings.inflectionalKanaVariants.modes[group] = $0 }
        )
    }

    // MARK: - X.13〜X.15

    /// X.13 序数化の2択(iOS: App/SettingsSectionViews+Conversion.swift の OrdinalMePreferenceOption)
    private enum OrdinalMeOrder: Hashable {
        case kanji
        case kana
    }

    private var ordinalMeOrder: Binding<OrdinalMeOrder> {
        Binding(
            get: { model.settings.ordinalMeKanjiPreferred ? .kanji : .kana },
            set: { model.settings.ordinalMeKanjiPreferred = ($0 == .kanji) }
        )
    }

    private var meSuffixSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                SubsectionTitle("序数化 – première、deuxième、troisième、…")
                Picker("順序の『め/目』", selection: ordinalMeOrder) {
                    Text("目(漢字)が先").tag(OrdinalMeOrder.kanji)
                    Text("め(ひらがな)が先").tag(OrdinalMeOrder.kana)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Footnote("助数詞の後に付いて順序を表す『〜目』(二日目/三番目/7回目 など)で、漢字の『目』とひらがなの『め』のどちらを先に出すかを選びます。戦略的初期設定は『目(漢字)が先』、現代的初期設定と保守的初期設定は『め(ひらがな)が先』です。\n\n1973年の内閣告示第2号『送り仮名の付け方』の【通則4】の中に、助数詞の後に付いて順序を表す『二日目』、『三番目』などの言葉の例が挙げられ、『目』と漢字で書かれています。")
            }
            VStack(alignment: .leading, spacing: 8) {
                SubsectionTitle("形式名詞化 – nom vide")
                Toggle("形式名詞の『目』にひらがな『め』の候補も出す", isOn: $model.settings.formalNounMeKanaEnabled)
                    .toggleStyle(.switch)
                Footnote("経験や境遇を表す形式名詞の『目』(ひどい目に遭う/痛い目を見る/こんな目に など)で、ひらがなの『め』の候補(ひどいめ など)も出します。その場合も漢字の候補のほうが先です。オフにすると『め』の候補は出しません(読みをそのままひらがなにした候補は出ます)。現代的初期設定と戦略的初期設定はオン、保守的初期設定はオフです。")
            }
            VStack(alignment: .leading, spacing: 8) {
                SubsectionTitle("形状名詞化 / 傾向派生 – un peu …")
                Toggle("程度の『め』に漢字『目』の候補も出す", isOn: $model.settings.adjectiveMeKanjiEnabled)
                    .toggleStyle(.switch)
                Footnote("形容詞の語幹に付いて程度や傾向を表す『〜め』(多め/少なめ/固め など)で、漢字の『目』の候補(多目 など)も出します。その場合もひらがなの候補のほうが先です。オフにすると『目』の候補は出しません。現代的初期設定と保守的初期設定はオン、戦略的初期設定はオフです。\n\n1973年の内閣告示第2号『送り仮名の付け方』の【付表の語1(送り仮名を付ける語に関するもの)】の中に、形容詞の語幹に付いて程度や傾向を表す場合の『多め』、『少なめ』という言葉の例があげられ、そこでは『め』とひらがなになっています。")
            }
        } header: {
            SettingsSectionHeader(title: "X.13 suffixe – me (め/目)", subtitle: "序数化 / 形式名詞化 / 形状名詞化・傾向派生")
        }
    }

    private var numeralStyleSection: some View {
        Section {
            Picker("数詞の表記", selection: $model.settings.numeralStyle) {
                ForEach(NumeralStylePreference.allCases, id: \.self) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        } header: {
            SettingsSectionHeader(title: "X.14 数詞の表記 – chiffres", subtitle: "2枚 / 二枚")
        } footer: {
            Footnote("にまい・ひとけた・だいにかい のように数と助数詞を続けて打ったとき、アラビア数字の表記(2枚・1桁・第2回)と漢数字の表記(二枚・一桁・第二回)をどの順で出すか、片方だけにするかを決めます。漢数字で書く別の語(一杯・一層 など)と紙幣の通称(千円札 など)は、この設定に関わらず出ます。\n\n助数詞の『か』の字(1か所 / 1箇所 / 1ヶ所)は X.11 で選びます。現代的初期設定は アラビア数字が先、戦略的初期設定は アラビア数字だけ、保守的初期設定は 漢数字が先 です。")
        }
    }

    private var katakanaMiddleDotSection: some View {
        Section {
            Toggle("ナカグロ付きを先に(ロー・ギア)", isOn: $model.settings.katakanaMiddleDotPreferred)
                .toggleStyle(.switch)
        } header: {
            SettingsSectionHeader(title: "X.15 カタカナ言葉のナカグロ")
        } footer: {
            Footnote("2つ以上の言葉をつないだカタカナ言葉のうち、écritu が用意した\(KatakanaMiddleDotTable.dottedByReading.count)語(ロー・ギア、ガソリン・タンク、コーヒー・ショップ など)の書き方です。オンにすると『ロー・ギア』のようなナカグロ付きを、オフにすると『ローギア』のようなナカグロ無しを先に出し、もう一方はその次に出します。文の中の語にも効きます。どちらかを選んで確定すると、その語は設定に関わらず、次から選んだほうが先になります。用意した語のほかは変わりません。現代的初期設定と戦略的初期設定はオン、保守的初期設定はオフです。")
        }
    }

    // MARK: - 部品

    /// 集合に要素が入っているかを切り替えるスイッチ用(X.6・X.7・X.8 の小分類と X.7 の例外、X.11 の表記)
    private func membership<Element: Hashable>(
        _ keyPath: WritableKeyPath<ConversionSettings, Set<Element>>,
        _ element: Element
    ) -> Binding<Bool> {
        Binding(
            get: { model.settings[keyPath: keyPath].contains(element) },
            set: { isOn in
                if isOn {
                    model.settings[keyPath: keyPath].insert(element)
                } else {
                    model.settings[keyPath: keyPath].remove(element)
                }
            }
        )
    }
}

/// 項目の見出し(番号つきの題と、あれば副題)
private struct SettingsSectionHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// X.13 の中の小見出し
private struct SubsectionTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
    }
}

/// 項目の説明文
private struct Footnote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 書きかえの4択(X.9 と X.10 で共通)。iOS と同じく、選択肢と出る語を全部見せる
private struct KanjiRewriteOptionList: View {
    @Binding var selection: KanjiRewritePreference
    let subtitle: (KanjiRewritePreference) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(KanjiRewritePreference.allCases) { option in
                Button {
                    selection = option
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: selection == option ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(selection == option ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.title)
                            Text(subtitle(option))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
    }
}
