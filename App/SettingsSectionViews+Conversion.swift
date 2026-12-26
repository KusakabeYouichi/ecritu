import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 変換・候補まわりの設定セクション(後置修飾/確定/候補ソース/連絡先/ユーザ辞書/部首/め接尾/絵文字顔文字/欧文/旧仮名/踊り字/表記変種)。SettingsSectionViews.swift(1737 行)から分割(2805 リファクタ)

struct KanaPostModifierFlickDakutenSettingsSection: View {
    @Binding var isEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $isEnabled) {
                SettingsCardHeadline("T.3 後置修飾キーのフリックで濁点・半濁点")
            }

            Text("オンの場合、後置修飾キーを上フリックで濁点(゛)、右フリックで半濁点(゜)を強制します。オフにすると上/右フリックは中央タップと同じ扱いになり、誤って『つ→づ』になるのを抑止できます(2タップで『つ→っ→づ』は引き続き可能)。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

struct DelimiterAutoCommitCandidateSettingsSection: View {
    @Binding var selection: DelimiterAutoCommitCandidateOption

    var body: some View {
        SegmentedSettingsCard(
            title: "E.4 句読点入力時の自動確定候補",
            pickerTitle: "句読点入力時の自動確定候補",
            selection: $selection,
            options: Array(DelimiterAutoCommitCandidateOption.allCases),
            optionTitle: { $0.title },
            footnote: "未確定状態で句読点・記号を入力して自動確定するときに、どの候補を確定するかです。現代的初期設定と戦略的初期設定は『先頭の変換候補』、保守的初期設定は『未変換かな』です。『未変換かな』は入力したひらがなをそのまま確定します(確定キーは設定に関わらず常に未変換かなを確定します)。"
        )
    }
}

struct KanaKanjiCandidateSourceModeSettingsSection: View {
    @Binding var selection: KanaKanjiCandidateSourceModeOption

    var body: some View {
        SegmentedSettingsCard(
            title: "X.1 かな漢字候補モード",
            pickerTitle: "かな漢字候補モード",
            selection: $selection,
            options: Array(KanaKanjiCandidateSourceModeOption.allCases),
            optionTitle: { $0.title },
            footnote: "システム辞書候補の採用基準を切り替えます。surface / normalisé / les deux を選べます。初期設定は3つとも surface です。"
        )
    }
}

struct ContactCandidateDisplaySettingsSection: View {
    @Binding var selection: ContactCandidateDisplayModeOption

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("C.2 iOSの連絡先の姓、名、会社名")

            VStack(spacing: 8) {
                ForEach(ContactCandidateDisplayModeOption.allCases) { option in
                    RadioOptionRow(
                        title: option.title,
                        subtitle: option.subtitle,
                        isSelected: selection == option
                    ) {
                        selection = option
                    }
                }
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.cardInnerBackground)
            )
        }
        .settingsCardStyle()
    }
}

struct UserDictionaryCandidateDisplaySettingsSection: View {
    @Binding var selection: UserDictionaryCandidateDisplayModeOption

    var body: some View {
        SegmentedSettingsCard(
            title: "C.3 iOSのユーザ辞書の単語",
            pickerTitle: "iOSのユーザ辞書の単語",
            selection: $selection,
            options: Array(UserDictionaryCandidateDisplayModeOption.allCases),
            optionTitle: { $0.title },
            footnote: "iOSの[設定]-[一般]-[キーボード]-[ユーザ辞書]に登録された候補を使うかどうかを切り替えます。"
        )
    }
}

struct RadicalStrokeCountSettingsSection: View {
    // 共有 defaults に入る1本の文字列("140:4,162:3" 形式)。旧設定 modern/traditional も読める
    @Binding var rawValue: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCardHeadline("R.1 部首の画数の数え方")

            Text("単漢字入力(モード切替キーの下フリック)の部首一覧を並べる画数です。流儀が分かれる部首だけ個別に選べます(艸/辵/食 は単独では6画/7画/9画で、ここの数字はその部首として数えるときの画数です)。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            ForEach(AppRadicalStrokeChoices.orderedRadicals, id: \.self) { radical in
                VStack(alignment: .leading, spacing: 4) {
                    Text(AppRadicalStrokeChoices.name(forRadical: radical))
                        .font(.subheadline)
                    Picker(
                        AppRadicalStrokeChoices.name(forRadical: radical),
                        selection: strokeBinding(forRadical: radical)
                    ) {
                        ForEach(AppRadicalStrokeChoices.options(forRadical: radical)) { option in
                            Text(option.title).tag(option.strokes)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            Text("字の一覧に挟む総画数は Unihan の値をそのまま表示するので、ここの選択では変わりません(部首名の横に『総画数は3画で計算』のように基準を示します)。部首以外の部分は康熙字典の数え方なので、新字体で画数が減った字は日本の辞典より1画多くなることがあります(海=10画、漢=14画)。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Text("戦略的初期設定はいずれも左端(Unihan と同じ数え方)です。現代的初期設定と保守的初期設定は、くさかんむり 4画、しめすへん 5画、しょくへん 8画 で、しんにょうだけ左端です。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }

    private func strokeBinding(forRadical radical: Int) -> Binding<Int> {
        Binding(
            get: { AppRadicalStrokeChoices.strokes(forRadical: radical, in: rawValue) },
            set: { newValue in
                rawValue = AppRadicalStrokeChoices.updating(
                    rawValue,
                    radical: radical,
                    strokes: newValue
                )
            }
        )
    }
}

enum OrdinalMePreferenceOption: String, CaseIterable {
    case kanji
    case kana

    var title: String {
        switch self {
        case .kanji: return "目(漢字)が先"
        case .kana: return "め(ひらがな)が先"
        }
    }
}

// X.13 suffixe – me(め/目)。3 つのサブ項目を 1 枚のカードにまとめる(3790、ユーザ指定。それまでは 序数化 と 形状名詞化 の 2 枚)
struct MeSuffixCandidateSettingsSection: View {
    @Binding var ordinalKanjiPreferred: Bool
    @Binding var formalNounKanaEnabled: Bool
    @Binding var adjectiveKanjiEnabled: Bool

    private var ordinalSelection: Binding<OrdinalMePreferenceOption> {
        Binding(
            get: { ordinalKanjiPreferred ? .kanji : .kana },
            set: { ordinalKanjiPreferred = ($0 == .kanji) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCardTitle(title: "X.13 suffixe – me (め/目)", subtitle: "序数化 / 形式名詞化 / 形状名詞化・傾向派生")

            subsectionTitle("序数化 – première、deuxième、troisième、…")
            Picker("順序の『め/目』", selection: ordinalSelection) {
                ForEach(OrdinalMePreferenceOption.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            footnote("助数詞の後に付いて順序を表す『〜目』(二日目/三番目/7回目 など)で、漢字の『目』とひらがなの『め』のどちらを先に出すかを選びます。戦略的初期設定は『目(漢字)が先』、現代的初期設定と保守的初期設定は『め(ひらがな)が先』です。\n\n1973年の内閣告示第2号『送り仮名の付け方』の【通則4】の中に、助数詞の後に付いて順序を表す『二日目』、『三番目』などの言葉の例が挙げられ、『目』と漢字で書かれています。")

            Divider()

            subsectionTitle("形式名詞化 – nom vide")
            Toggle("形式名詞の『目』にひらがな『め』の候補も出す", isOn: $formalNounKanaEnabled)
                .toggleStyle(.switch)
            footnote("経験や境遇を表す形式名詞の『目』(ひどい目に遭う/痛い目を見る/こんな目に など)で、ひらがなの『め』の候補(ひどいめ など)も出します。その場合も漢字の候補のほうが先です。オフにすると『め』の候補は出しません(読みをそのままひらがなにした候補は出ます)。現代的初期設定と戦略的初期設定はオン、保守的初期設定はオフです。")

            Divider()

            subsectionTitle("形状名詞化 / 傾向派生 – un peu …")
            Toggle("程度の『め』に漢字『目』の候補も出す", isOn: $adjectiveKanjiEnabled)
                .toggleStyle(.switch)
            footnote("形容詞の語幹に付いて程度や傾向を表す『〜め』(多め/少なめ/固め など)で、漢字の『目』の候補(多目 など)も出します。その場合もひらがなの候補のほうが先です。オフにすると『目』の候補は出しません。現代的初期設定と保守的初期設定はオン、戦略的初期設定はオフです。\n\n1973年の内閣告示第2号『送り仮名の付け方』の【付表の語1(送り仮名を付ける語に関するもの)】の中に、形容詞の語幹に付いて程度や傾向を表す場合の『多め』、『少なめ』という言葉の例があげられ、そこでは『め』とひらがなになっています。")
        }
        .settingsCardStyle()
    }

    private func subsectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

struct EmojiKaomojiCandidateSettingsSection: View {
    @Binding var enablesEmojiCandidates: Bool
    @Binding var enablesKaomojiCandidates: Bool
    @Binding var suppressesLookalikeSymbolEmojis: Bool
    @Binding var suppressesButtonCharacterEmojis: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("C.1 emojis & les émoticônes")

            VStack(spacing: 10) {
                Toggle("emoji 😀", isOn: $enablesEmojiCandidates)
                Toggle("émoticône (^_^)", isOn: $enablesKaomojiCandidates)
            }
            .toggleStyle(.switch)

            Text("かな漢字変換の候補に絵文字を出すかどうか、顔文字を出すかどうかを切り替えます。emoji をオフにすると、『ねこ→🐱』のような絵文字も、『たいわん→🇹🇼』のような国旗も、以前に選んで学習した絵文字も候補に出なくなります。追加語彙(ショートカット)に登録した絵文字だけは出ます。絵文字画面はこの設定に関わらず使えます。3つの初期設定とも、どちらもオンです。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            VStack(spacing: 10) {
                Toggle("記号に似た絵文字を出さない ➕❗", isOn: $suppressesLookalikeSymbolEmojis)
                Toggle("文字や矢印のボタンの絵文字を出さない 🅰️⬆️", isOn: $suppressesButtonCharacterEmojis)
            }
            .toggleStyle(.switch)

            Text("ふつうの文字や記号に紛れ込みやすい絵文字を出さないようにします。オンにすると、読みで変換したときの候補にも、絵文字の一覧にも出ません。『記号に似た絵文字』は ➕ ➖ ✖️ ▪️ 〰️ ©️ ⭕ ❌ ✔️ ❗ ❓ ‼️ ✳️ など、『文字や矢印のボタンの絵文字』は ▶️ ⏩ ℹ️ 🅰️ 🆗 1️⃣ #️⃣ 🔠 ㊗️ 🈁 ⬆️ ↩️ 🔄 などです。絵文字として表示する印の付かない記号(▶ © ✖ など)は出ます。追加語彙(ショートカット)に登録した絵文字は、どちらの設定でも出ます。現代的初期設定と戦略的初期設定はどちらもオン、保守的初期設定はどちらもオフです。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

struct LatinLexiconSettingsSection: View {
    @Binding var enablesEnglish: Bool
    @Binding var enablesFrench: Bool
    @Binding var enablesGerman: Bool
    @Binding var enablesItalian: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("C.4 欧文サジェスチョンの言語")

            VStack(spacing: 10) {
                Toggle("français (フランス語・15,000語)", isOn: $enablesFrench)
                Toggle("italiano (イタリア語・15,000語)", isOn: $enablesItalian)
                Toggle("Deutsch (ドイツ語・60,000語)", isOn: $enablesGerman)
                Toggle("anglais (英語・15,000語)", isOn: $enablesEnglish)
            }
            .toggleStyle(.switch)

            Text("欧文入力中のサジェスチョンに、同梱の頻度順語彙を使うかを言語別に切り替えます。ドイツ語は複合語が多いため深く収録しています。追加語彙・学習した語は常に優先して表示されます。現代的初期設定と保守的初期設定はすべてオン、戦略的初期設定はすべてオフです。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

// 旧字体・異体字の抑制(小分類ごと。2991、ユーザ指定)。人名(Sudachi の姓/名)は
// 分類に関わらず常に残すため設定項目にしない
struct ScriptVariantSuppressionSettingsSection: View {
    @Binding var kyujitai: Bool
    @Binding var itaiji: Bool
    @Binding var ryakuji: Bool
    @Binding var confusable: Bool
    @Binding var lookalike: Bool
    @Binding var personNameVariant: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("X.6 旧字体・異体字の候補")

            // 例の括弧の前で必ず改行する(端末幅で中途半端に折り返すと読みにくい。ユーザ指定 3001)
            Toggle(isOn: $kyujitai) {
                Text("旧字体を抑制\n(氣持→気持、會社→会社)")
            }
            .toggleStyle(.switch)
            Toggle(isOn: $itaiji) {
                Text("異体字を抑制\n(飜訳→翻訳、每日→毎日)")
            }
            .toggleStyle(.switch)
            Toggle(isOn: $lookalike) {
                Text("見分けにくい字形を抑制\n(嚙む→噛む、吞む→呑む、讚歌→讃歌)")
            }
            .toggleStyle(.switch)
            Toggle(isOn: $ryakuji) {
                Text("略字を抑制\n(仝じ→同じ、卆→卒)")
            }
            .toggleStyle(.switch)
            Toggle(isOn: $confusable) {
                Text("紛らわしい別字を抑制\n(聯合→連合)")
            }
            .toggleStyle(.switch)
            Toggle(isOn: $personNameVariant) {
                Text("人名で生きている異体字も抑制\n(邊→辺、龍→竜、嶋→島)")
            }
            .toggleStyle(.switch)

            Text("同じ読みに現代の標準字体の候補があるときだけ、古い字体の候補を出さないようにします。標準字体の候補が無い語(和氣あず未、國場組、守禮門、魚香肉絲 など)はそのまま出ます。人名の姓・名(小野澤、千惠、眞子)は設定に関わらず常に出ます。追加語彙に登録した語も対象外です。[見分けにくい字形]は旧字体・異体字のうち候補欄で標準字体と見分けられない字で、旧字体や異体字を出す設定にしても、これをオンにしておけば選び間違いを防げます。最後の項目は初期設定は3つともオフで、辺/邊 のように人名表記として生きている字を残します。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

// 名詞以外の熟字訓など(X.7。4073。見出しは 4074 で短くした)。例は CompoundReadingTable(references/compound_reading.plist から生成)の
// 各仲間の先頭から、例外の例はよく使う語の先頭から並べる(KanaSpellingSettingsSection と同じ作り)
struct CompoundReadingSettingsSection: View {
    @Binding var compoundReading: Bool
    @Binding var phoneticKanji: Bool
    @Binding var reduplication: Bool
    @Binding var other: Bool
    // よく使うので例外にする(1): 評価の言葉以外のよく使う語(現代的・保守的はオン、戦略的はオフ)
    @Binding var keepCommon: Bool
    // よく使うので例外にする(2): 美味しい・上手い・素敵 などの評価の言葉(保守的だけオン)
    @Binding var keepCommon2: Bool

    private static let examplesByCategory: [CompoundReadingCategory: String] = Dictionary(
        uniqueKeysWithValues: CompoundReadingCategory.allCases.map { category in
            (category, makeExamples((CompoundReadingTable.entries[category] ?? []).map(\.surface)))
        }
    )

    // 仲間の順(表の順)に、よく使う語の組(1)(2)ごとに拾う
    private static let commonExamplesByGroup: [Int: String] = Dictionary(
        uniqueKeysWithValues: [1, 2].map { group in
            (group, makeExamples(CompoundReadingCategory.allCases.flatMap { category in
                (CompoundReadingTable.entries[category] ?? []).filter { $0.commonGroup == group }.map(\.surface)
            }))
        }
    )

    private static func makeExamples(_ surfaces: [String]) -> String {
        var seen = Set<String>()
        let unique = surfaces.filter { seen.insert($0).inserted }
        let limit = KanaSpellingSettingsSection.exampleLimit
        let shown = unique.prefix(limit).joined(separator: "、")
        return unique.count > limit ? shown + " など" : shown
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("X.7 名詞以外の熟字訓など")

            // 例の括弧の前で必ず改行する(X.6・X.8 と同じ)
            toggle($compoundReading, .compoundReading)
            toggle($phoneticKanji, .phoneticKanji)
            toggle($reduplication, .reduplication)
            toggle($other, .other)

            checkbox($keepCommon, title: "よく使うので例外にする(1)", group: 1)
            checkbox($keepCommon2, title: "よく使うので例外にする(2)", group: 2)

            Text("漢字2字以上をまとめて訓で読む語(名詞以外の熟字訓)、当て字、踊り字で書く重ね言葉などです。オンにした仲間は漢字の候補を出さず、かなを出します。活用する語(美味しい・躊躇う など)は活用形もまとめて抑制し、追加語彙に登録してあっても抑制します。活用しない語は、追加語彙に登録した語と学習した語は対象外です。オフにした仲間には何もしません(辞書の順のまま)。[よく使うので例外にする(1)][よく使うので例外にする(2)]をオンにすると、それぞれ括弧の中の語のようによく使うものは、仲間をオンにしていても抑制しません。(2)は 美味しい・上手い・素敵 のような評価の言葉で、(1)はそれ以外のよく使う語です。[抑制語彙]に入っている語は、ここの設定に関わらず抑制します。現代的初期設定は4つともオンで例外は(1)だけオン、戦略的初期設定は4つともオンで例外は2つともオフ、保守的初期設定は4つともオフで例外は2つともオンです。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .settingsCardStyle()
    }

    private func toggle(_ isOn: Binding<Bool>, _ category: CompoundReadingCategory) -> some View {
        Toggle(isOn: isOn) {
            SettingsSubitemLabel(title: "\(category.title)を抑制", examples: Self.examplesByCategory[category] ?? "")
        }
        .toggleStyle(.switch)
    }

    // チェックボックス(L.5 と同じ □/☑ の描き方)。例は CompoundReadingTable.Entry.commonGroup がその組の語
    private func checkbox(_ isOn: Binding<Bool>, title: String, group: Int) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: isOn.wrappedValue ? "checkmark.square.fill" : "square")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isOn.wrappedValue ? Color.accentColor : .secondary)

                SettingsSubitemLabel(title: title, examples: Self.commonExamplesByGroup[group] ?? "")

                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn.wrappedValue ? "オン" : "オフ")
    }
}

// スイッチ・チェックボックスの項目名と例。項目名はカードの見出し(headline)より一回り小さい太字(ほかのカードの小見出しと同じ
// subheadline の太字)、例は小さく薄く(説明文と見分けがつくように。X.7/X.8、4075・4076、ユーザ指定)
struct SettingsSubitemLabel: View {
    let title: String
    let examples: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            if !examples.isEmpty {
                Text("(\(examples))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// かなで書く言葉(3404)。例は KanaSpellingTable(references/kanagaki.plist から生成)の各仲間の先頭から並べる
struct KanaSpellingSettingsSection: View {
    @Binding var adverb: Bool
    @Binding var conjunction: Bool
    @Binding var auxiliary: Bool
    @Binding var formalNoun: Bool
    @Binding var demonstrative: Bool
    // 副詞(漢字でもよく書くもの。4074 までは 副詞(漢字も残す)): 初期設定オフ(かなを先頭に、漢字も残す。3552)
    @Binding var adverbKanaFirst: Bool

    // 例として並べる語の数(超えたら「など」)
    static let exampleLimit = 12

    // body のたびに表を走査していたのを、仲間ごとに 1 回だけ作って持つ(3829。結果と並びは同じ)
    private static let examplesByCategory: [KanaSpellingCategory: String] = Dictionary(
        uniqueKeysWithValues: KanaSpellingCategory.allCases.map { ($0, makeExamples(for: $0)) }
    )

    static func examples(for category: KanaSpellingCategory) -> String {
        examplesByCategory[category] ?? makeExamples(for: category)
    }

    private static func makeExamples(for category: KanaSpellingCategory) -> String {
        var seen = Set<String>()
        let surfaces = (KanaSpellingTable.entries[category] ?? []).map(\.surface).filter { seen.insert($0).inserted }
        let shown = surfaces.prefix(exampleLimit).joined(separator: "、")
        return surfaces.count > exampleLimit ? shown + " など" : shown
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("X.8 その他かな書きすべき言葉")

            // 例の括弧の前で必ず改行する(X.6 と同じ。ユーザ指定 3001)
            toggle($adverb, .adverb)
            toggle($conjunction, .conjunction)
            toggle($auxiliary, .auxiliary)
            toggle($formalNoun, .formalNoun)
            toggle($demonstrative, .demonstrative)
            toggle($adverbKanaFirst, .adverbKanaFirst)

            Text("漢字で書けるけれど、今の文章ではかなで書くことが多い言葉です。オンにした仲間は漢字の候補を出さず、かなだけを出します。オフにした仲間も、かなを先頭にして漢字はその後ろに並べます。[漢字の副詞を抑制(漢字でもよく書くもの)]は、一層・決して・丁度 のように漢字でもよく書く副詞で、オフのときはかなを先頭にして漢字も出します。『恐らく雨』『して下さい』のような続きの中の漢字もかなにします(1字の語は 事件・為替・時計 などを巻き込まないよう、その語だけを打ったときに限ります)。追加語彙に登録した語と、学習した語は対象外です。所謂・流石・沢山 のような名詞以外の熟字訓・当て字などは X.7 で切り替えます。現代的初期設定と戦略的初期設定は[漢字の副詞を抑制(漢字でもよく書くもの)]だけがオフで、ほかの5つはオンです。保守的初期設定は6つともオフです。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }

    private func toggle(_ isOn: Binding<Bool>, _ category: KanaSpellingCategory) -> some View {
        Toggle(isOn: isOn) {
            // 『漢字の〜を抑制』(語そのものでなく漢字表記を抑制する、と分かるように。4074、ユーザ指定)。副詞(漢字でもよく書くもの)は
            // [漢字の副詞を抑制(漢字でもよく書くもの)]として、かな書きの多い副詞と括弧で区別する
            SettingsSubitemLabel(
                title: category == .adverbKanaFirst ? "漢字の副詞を抑制(漢字でもよく書くもの)" : "漢字の\(category.title)を抑制",
                examples: Self.examples(for: category)
            )
        }
        .toggleStyle(.switch)
    }
}

// 常用漢字による書きかえ(3422。見出しは 3429 で変更)。選択肢はラジオボタン式で全部見せ、前だけ/後だけ には
// 出る語を同じ順に並べて対応が分かるようにする(ユーザ指定 3429)
struct KanjiRewriteSettingsSection: View {
    @Binding var rawValue: String
    // 日常語の例外グループ(了解・了承・回復・連想 等)は設定にかかわらず常用漢字を先に(3644)
    @Binding var everydayException: Bool

    // 例に並べる書きかえ前の語(よく見る語を選んだ。表の先頭からだと 愛慾/安佚 のような見慣れない語になる)。
    // 表に無い語は落とす
    static let exampleBefores = [
        "醗酵", "廻転", "衣裳", "暗誦", "編輯", "叡智", "蒸溜", "交叉", "奇蹟", "註釈", "根柢", "洗滌", "刺戟", "綜合", "抒情",
        "障碍", "稀少", "史蹟", "防禦", "颱風", "煽情", "弘報", "熔接", "蒐集", "古稀", "下剋上", "掩護", "恩誼", "遺蹟"
    ].filter { KanjiRewriteTable.afterByBefore[$0] != nil }

    static var beforeExamples: String {
        exampleBefores.joined(separator: "、") + " など"
    }

    static var afterExamples: String {
        exampleBefores.compactMap { KanjiRewriteTable.afterByBefore[$0] }.joined(separator: "、") + " など"
    }

    private func subtitle(for option: KanjiRewritePreference) -> String {
        switch option {
        case .beforeOnly: return Self.beforeExamples
        case .afterOnly: return Self.afterExamples
        case .bothBeforeFirst: return "両方を出し、本来の漢字を先に(醗酵 → 発酵)"
        case .bothAfterFirst: return "両方を出し、常用漢字を先に(発酵 → 醗酵)"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("X.9 常用漢字による書きかえ")

            KanjiRewriteOptionList(rawValue: $rawValue, subtitle: subtitle(for:))

            Text("表外字を同じ音の常用漢字に置き換えた書き方(1956年 国語審議会報告『同音の漢字による書きかえ』の\(KanjiRewriteTable.switchablePairs.count)語)の扱いを選びます。『醗酵前』『蒸溜所』のような、その語を含む語にも効きます。1字単位の書きかえ(廻→回、智→知 など)は人名・地名を巻き込むので対象外です。報告にある 智慧→知恵 も対象外です(智慧 は仏教の語でもあり、字を替えただけの組ではないため)。報告の後に常用漢字に加わった字の組(臆測⇄憶測、肝腎⇄肝心、研磨⇄研摩 など)は X.10 で選びます。追加語彙に登録した語と、学習した語は対象外です。現代的初期設定は[両方(本来の漢字を先に)]、戦略的初期設定は[本来の漢字だけ]、保守的初期設定は[両方(常用漢字を先に)]です。この設定ができる前から使っている端末は、以前から本来の漢字を先頭にしていた語(醗酵・日蝕・棲息)を変えないよう[両方(本来の漢字を先に)]にしてあります。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("日常語は常用漢字を先に(例外)", isOn: $everydayException)
                .toggleStyle(.switch)

            Text("了解・了承・回復・連想・制御 のように、日常では常用漢字側ばかりを使う語(\(KanjiRewritePreference.everydayAfterFirstPairs.sorted().joined(separator: "・")))は、上の設定が『本来の漢字だけ』や『本来の漢字を先に』でも、常用漢字を先に出し、本来の漢字は後ろに出します。オフにすると、これらの語も上の設定どおりになります。現代的初期設定と保守的初期設定はオン、戦略的初期設定はオフです。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .settingsCardStyle()
    }
}

// 報告の後に書きかえ前の字が常用漢字に加わった組(臆測⇄憶測、肝腎⇄肝心。KanjiRewriteTable.lateStandardizedPairs)の書きかえ(3570)。
// 選択肢は X.9 と同じ 4 択
struct LateStandardizedRewriteSettingsSection: View {
    @Binding var rawValue: String

    // 例に並べる書きかえ前の語(ユーザ指定 3570)。表に無い語は落とす
    static let exampleBefores = ["臆測", "肝腎", "研磨"].filter { before in
        KanjiRewriteTable.lateStandardizedPairs.contains { $0.before == before }
    }

    static var beforeExamples: String {
        exampleBefores.joined(separator: "、") + " など"
    }

    static var afterExamples: String {
        exampleBefores.compactMap { before in KanjiRewriteTable.lateStandardizedPairs.first { $0.before == before }?.after }
            .joined(separator: "、") + " など"
    }

    private func subtitle(for option: KanjiRewritePreference) -> String {
        switch option {
        case .beforeOnly: return Self.beforeExamples
        case .afterOnly: return Self.afterExamples
        case .bothBeforeFirst: return "両方を出し、本来の漢字を先に(臆測 → 憶測)"
        case .bothAfterFirst: return "両方を出し、常用漢字を先に(憶測 → 臆測)"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("X.10 常用漢字による書きかえ(後に追加)")

            KanjiRewriteOptionList(rawValue: $rawValue, subtitle: subtitle(for:))

            Text("1956年の報告『同音の漢字による書きかえ』の語のうち、報告の後に本来の漢字が常用漢字表に加わった組(甚・磨・妄は1981年、闇・臆・潰・毀・窟・腎・汎は2010年。\(KanjiRewriteTable.lateStandardizedPairs.count)組)の扱いを選びます。臆測⇄憶測、肝腎⇄肝心、研磨⇄研摩 のような組です。今はどちらの字も常用漢字なので、その字を含む別の語(肝腎症候群、研磨材 など)は書きかえません。追加語彙に登録した語と、学習した語は対象外です。現代的初期設定は[両方(本来の漢字を先に)]、戦略的初期設定は[本来の漢字だけ]、保守的初期設定は[両方(常用漢字を先に)]です。この設定ができる前から使っている端末は、以前と同じく両方を出すよう[両方(本来の漢字を先に)]にしてあります。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .settingsCardStyle()
    }
}

// 書きかえの 4 択(X.9 と X.10 で共通。3570 で KanjiRewriteSettingsSection から切り出し)。選択肢はラジオボタン式で全部見せる
struct KanjiRewriteOptionList: View {
    @Binding var rawValue: String
    let subtitle: (KanjiRewritePreference) -> String

    private var preference: KanjiRewritePreference {
        KanjiRewritePreference(rawValue: rawValue) ?? .strategicDefault
    }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(KanjiRewritePreference.allCases) { option in
                RadioOptionRow(
                    title: option.title,
                    subtitle: subtitle(option),
                    isSelected: preference == option
                ) {
                    rawValue = option.rawValue
                }
            }
        }
    }
}

// ラジオボタン式の 1 行(見出し・説明・丸印、選択中は 1.2pt の枠)。C.2 と書きかえの 4 択の写しを 1 つに(3829)
private struct RadioOptionRow: View {
    let title: String
    let subtitle: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            HStack(alignment: .top, spacing: 9) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(
                        isSelected
                            ? Color.accentColor
                            : AppTheme.subduedIcon
                    )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? AppTheme.selectedControlBackground
                            : AppTheme.controlBackground
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        isSelected
                            ? AppTheme.emphasisBorder
                            : AppTheme.subtleBorder,
                        lineWidth: isSelected ? 1.2 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

struct HistoricalKanaCandidatesSettingsSection: View {
    @Binding var isEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("X.2 旧仮名遣い候補")

            Toggle("旧仮名遣いの候補を含める", isOn: $isEnabled)
                .toggleStyle(.switch)

            Text("『かえる→変へる』『なおさら→なほ更』のような歴史的仮名遣いの表記を変換結果に含めるかを切り替えます。人名と、都をどり のような固有名詞はオフでも出します。初期設定は3つともオフ(現代仮名遣いのみ)です。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

struct IterationMarkCandidatesSettingsSection: View {
    @Binding var isEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("X.3 仮名の踊り字候補")

            Toggle("仮名の踊り字の候補を含める", isOn: $isEnabled)
                .toggleStyle(.switch)

            Text("かな踊り字(繰り返し記号 ゝ/ゞ/ヽ/ヾ。いゝ/こゝ/バナヽ 等)を含む表記を変換結果に含めるかを切り替えます。初期設定は3つともオフです。追加語彙・学習語彙の語(祇園 さゝ木 等)は設定に関わらず出ます。※漢字の々(人々/時々 等)は常に有効です。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

struct ScriptVariantModeSettingsSection: View {
    let title: String
    @Binding var selectionRawValue: String
    let footnote: String

    private var selection: Binding<ScriptVariantModeOption> {
        Binding(
            get: { ScriptVariantModeOption(rawValue: selectionRawValue) ?? .suppress },
            set: { selectionRawValue = $0.rawValue }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline(title)

            Picker(title, selection: selection) {
                ForEach(ScriptVariantModeOption.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)

            Text(footnote)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

// 助数詞の「か」の表記(1か所/数か月/何か国 の か・箇・ヶ・カ・ヵ・個・ケ)。行をドラッグして順序を、
// トグルで出す/出さないを決める。値は "か,箇,ヶ,カ,ヵ,-個,-ケ" の文字列で共有 UserDefaults に保存(2816)
struct KaCounterVariantSettingsSection: View {
    @Binding var rawValue: String

    @State private var draggingVariant: KaCounterVariant?
    // 指が今どの行の上にあるか。行の外で指を離しても枠が残らないよう、強調はこちらも見る(4031)
    @State private var hoveringVariant: KaCounterVariant?

    private func isHighlighted(_ variant: KaCounterVariant) -> Bool {
        draggingVariant == variant && hoveringVariant != nil
    }

    private var preference: KaCounterVariantPreference {
        KaCounterVariantPreference.decode(rawValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardTitle(title: "X.11 助数詞型suffixe / 数詞類別suffixe – ka", subtitle: "un endroit, deux endroits, …")

            VStack(spacing: 8) {
                ForEach(preference.order) { variant in
                    variantRow(variant)
                }
            }

            Text("数を数える言い方の『か』(1か所、数か月、何か国 など)を、どの表記で、どの順に出すかを決めます。行を長押しして動かすと順序が変わり、スイッチを切った表記は候補に出しません。現代的初期設定と保守的初期設定は か・箇・ヶ・カ を出し、戦略的初期設定は か だけを出します。並びの初期値は か → 箇 → ヶ → カ → ヵ → 個 → ケ です。\n\n公用文では『か所・か月』または『箇所・箇月』と書くのが標準で、新聞は『か所・か月』です。ここで決めた順は変換候補の並びの初期状態で、いつも選ぶ表記は学習によってその上に出ます。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .settingsCardStyle()
    }

    private func variantRow(_ variant: KaCounterVariant) -> some View {
        let isEnabled = preference.enabled.contains(variant)
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(variant.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isEnabled ? .primary : .secondary)
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(
                get: { isEnabled },
                set: { newValue in
                    var next = preference
                    if newValue {
                        next.enabled.insert(variant)
                    } else {
                        next.enabled.remove(variant)
                    }
                    rawValue = next.encoded
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AppTheme.controlBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    isHighlighted(variant) ? Color.accentColor.opacity(0.55) : AppTheme.subtleBorder,
                    lineWidth: isHighlighted(variant) ? 1.4 : 1
                )
        )
        .onDrag {
            // 強調は dropEntered で始める(長押しして動かさずに離すと消す知らせが来ない。4032、ユーザ報告)
            draggingVariant = variant
            hoveringVariant = nil
            return NSItemProvider(object: NSString(string: variant.rawValue))
        }
        .onDrop(
            of: [UTType.text],
            delegate: PanePairSwapDropDelegate(
                targetItem: variant,
                orderedItems: preference.order,
                draggingItem: $draggingVariant,
                hoveringItem: $hoveringVariant,
                onReorder: { newOrder in
                    var next = preference
                    next.order = newOrder
                    rawValue = next.encoded
                }
            )
        )
    }
}

// 送り仮名の許容形(終る/取扱う/届)。『送り仮名の付け方』(1973 年内閣告示)の許容を 3 グループに分け、
// グループごとに 本則だけ/本則を先に/許容を先に を選ぶ。値は "stem:standardOnly,compound:…,noun:…" で共有 UserDefaults に保存(2820)
struct InflectionalKanaVariantSettingsSection: View {
    @Binding var rawValue: String

    private var preference: InflectionalKanaVariantPreference {
        InflectionalKanaVariantPreference.decode(rawValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardTitle(title: "X.12 送り仮名の許容形 – orthographe", subtitle: "送り仮名の付け方(1973 年内閣告示)の許容")

            VStack(alignment: .leading, spacing: 12) {
                ForEach(InflectionalKanaVariantGroup.allCases) { group in
                    groupRow(group)
                }
            }

            Text("送り仮名には本則のほかに許容された書き方があります(終わる⇄終る、取り扱う⇄取扱う、届け⇄届)。許容形を候補に出すか、出すならどちらを先にするかをグループごとに決めます。現代的初期設定は語幹の中だけ本則だけで、ほかの 2 つは本則を先に許容形も出します。戦略的初期設定はどのグループも本則だけ、保守的初期設定はどのグループも本則を先に許容形も出します。\n\n慣用で送り仮名を付けない語(受付、取引、割引、申込、日付、番組、入口、締切 など)と、名詞として送らない語(話、光、係、組、次、隣 など)はここでの対象外で、常にそのまま出ます。学習した表記と追加語彙に登録した表記は、この設定に関わらず候補に出ます。出荷時の追加語彙には 行なう がこの例外として登録してあります(不要なら追加語彙から削除してください)。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .settingsCardStyle()
    }

    private func groupRow(_ group: InflectionalKanaVariantGroup) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(group.title)
                .font(.subheadline.weight(.semibold))
            Text(group.examples)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker(group.title, selection: Binding(
                get: { preference.mode(for: group) },
                set: { newValue in
                    var next = preference
                    next.modes[group] = newValue
                    rawValue = next.encoded
                }
            )) {
                ForEach(InflectionalKanaVariantMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
    }
}

// ナカグロでつなぐカタカナ言葉の表記(X.15。4229): ナカグロ付き(ロー・ギア)と無し(ローギア)のどちらを先に出すか
struct KatakanaMiddleDotSettingsSection: View {
    @Binding var dottedFirst: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCardHeadline("X.15 カタカナ言葉のナカグロ")

            Toggle("ナカグロ付きを先に(ロー・ギア)", isOn: $dottedFirst)
                .toggleStyle(.switch)

            Text("2つ以上の言葉をつないだカタカナ言葉のうち、écritu が用意した\(KatakanaMiddleDotTable.dottedByReading.count)語(ロー・ギア、ガソリン・タンク、コーヒー・ショップ など)の書き方です。オンにすると『ロー・ギア』のようなナカグロ付きを、オフにすると『ローギア』のようなナカグロ無しを先に出し、もう一方はその次に出します。文の中の語にも効きます。どちらかを選んで確定すると、その語は設定に関わらず、次から選んだほうが先になります。用意した語のほかは変わりません。現代的初期設定と戦略的初期設定はオン、保守的初期設定はオフです。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .settingsCardStyle()
    }
}

// 数詞+助数詞の表記(X.14。3702): アラビア数字(2枚)と漢数字(二枚)のどちらを先に出すか、片方だけにするか
struct NumeralStyleSettingsSection: View {
    @Binding var selection: NumeralStylePreference

    var body: some View {
        SegmentedSettingsCard(
            title: "X.14 数詞の表記 – chiffres",
            subtitle: "2枚 / 二枚",
            pickerTitle: "数詞の表記",
            selection: $selection,
            options: Array(NumeralStylePreference.allCases),
            optionTitle: { $0.title },
            footnote: """
            にまい・ひとけた・だいにかい のように数と助数詞を続けて打ったとき、アラビア数字の表記(2枚・1桁・第2回)と漢数字の表記(二枚・一桁・第二回)をどの順で出すか、片方だけにするかを決めます。漢数字で書く別の語(一杯・一層 など)と紙幣の通称(千円札 など)は、この設定に関わらず出ます。

            助数詞の『か』の字(1か所 / 1箇所 / 1ヶ所)は X.11 で選びます。arabe はアラビア数字のことです。現代的初期設定は arabe が先、戦略的初期設定は arabe だけ、保守的初期設定は 漢数字が先 です。
            """
        )
    }
}
