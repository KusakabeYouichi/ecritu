#!/usr/bin/env python3
"""references/compound_reading.plist(名詞以外の熟字訓やそれに類するもの)から
Packages/EcrituConversion/Sources/EcrituConversionBase/CompoundReadingTable.swift を作る(4073)。

節の見出しは「<!-- ■ 英名 日本語名 -->」。英名が CompoundReadingCategory の case 名になる。
行頭がコメントの行(<!--<dict>…)は外した語なので読まない。
アプリ(設定画面の例)とキーボード(変換)の両方がこの表を使う。plist を直したらこれを流してコミットする。

使い方: python3 tools/build_compound_reading_table.py
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "references" / "compound_reading.plist"
DST = ROOT / "Packages" / "EcrituConversion" / "Sources" / "EcrituConversionBase" / "CompoundReadingTable.swift"

HEADER = re.compile(r"<!--\s*■\s*(\w+)\s+(.+?)\s*-->")
ENTRY = re.compile(
    r"<key>phrase</key><string>([^<]+)</string><key>shortcut</key><string>([^<]+)</string>"
    r"<key>pos</key><string>([^<]+)</string>"
)
# 活用する語(活用形もまとめて抑制する)の品詞
INFLECTING = {"動詞", "形容詞"}
# 合成の中で、語の後ろがひらがなのときだけ かな に置き換える品詞(無駄遣い/野暮用 を むだ遣い/やぼ用 にしない)
NOMINAL = {"形容動詞", "名詞"}
KNOWN_POS = INFLECTING | NOMINAL | {"副詞", "接続詞", "連体詞", "感動詞", "連語"}


def swift_string(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main() -> int:
    groups = []  # [(id, title, [(surface, reading, pos, common, anywhere)])]
    seen = set()
    for number, line in enumerate(SRC.read_text(encoding="utf-8").splitlines(), 1):
        stripped = line.lstrip()
        header = HEADER.search(line)
        if header and "<dict>" not in line:
            groups.append((header.group(1), header.group(2), []))
            continue
        if stripped.startswith("<!--"):
            continue
        if "<dict>" not in line:
            continue
        entry = ENTRY.search(line)
        if not entry or not groups:
            raise SystemExit(f"{SRC.name}:{number}: phrase/shortcut/pos の形になっていない行")
        surface, reading, pos = entry.groups()
        if pos not in KNOWN_POS:
            raise SystemExit(f"{SRC.name}:{number}: 知らない品詞 {pos}")
        if (surface, reading) in seen:
            raise SystemExit(f"{SRC.name}:{number}: {surface}({reading})が 2 回ある")
        seen.add((surface, reading))
        # よく使う語の組: <true/> = 1 組め、<integer>2</integer> = 2 組め(設定の[よく使うので例外にする(1)/(2)])
        common_group = 2 if "<key>common</key><integer>2</integer>" in line else (1 if "<key>common</key><true/>" in line else 0)
        groups[-1][2].append((
            surface, reading, pos,
            common_group,
            "<key>replacesAnywhere</key><true/>" in line,
        ))

    out = [
        "import Foundation",
        "",
        "// 生成ファイル。tools/build_compound_reading_table.py が references/compound_reading.plist から作る。手で直さない(4073)",
        "// 名詞以外の熟字訓やそれに類するもの: 漢字 2 字以上をまとめて訓で読む語(美味しい/流石)、当て字(素敵/沢山)、踊り字の重ね言葉(態々)など。",
        "// コンテナー設定 X.7 で仲間ごとに抑制(漢字を出さない)を選ぶ。抑制しない仲間の語と、[よく使うので例外にする(1)/(2)]がオンのときの",
        "// よく使う語には何もしない(辞書の順のまま)",
        "public enum CompoundReadingCategory: String, CaseIterable {",
    ]
    out += [f"    case {gid}" for gid, _, _ in groups]
    out += [
        "",
        "    public var title: String {",
        "        switch self {",
    ]
    out += [f"        case .{gid}: return {swift_string(title)}" for gid, title, _ in groups]
    out += [
        "        }",
        "    }",
        "",
        "    public var settingsKey: String {",
        '        "compoundReadingSuppress" + rawValue.prefix(1).uppercased() + rawValue.dropFirst()',
        "    }",
        "}",
        "",
        "public enum CompoundReadingTable {",
        "    // [よく使うので例外にする(1)][よく使うので例外にする(2)]の設定キー(添字 0 が (1))",
        '    public static let keepCommonSettingsKeys = ["compoundReadingKeepCommon", "compoundReadingKeepCommon2"]',
        "",
        "    public struct Entry {",
        "        public let surface: String",
        "        public let reading: String",
        "        // 活用する語(動詞・形容詞)。活用形もまとめて抑制する(抑制語彙と同じ経路)",
        "        public let inflects: Bool",
        "        // よく使う語の組(0 = よく使う語でない、1 / 2 = [よく使うので例外にする(1)/(2)]がオンのとき抑制しない)",
        "        public let commonGroup: Int",
        "        // X.8(かなで書く言葉)から移した語。合成の途中にあっても かな に置き換える(X.8 にあったときと同じ動き)",
        "        public let replacesAnywhere: Bool",
        "        // 形容動詞・名詞。合成の中では、語の後ろがひらがなだけのとき(素敵な/上手に)だけ かな に置き換える(無駄遣い は触らない)",
        "        public let isNominal: Bool",
        "    }",
        "",
        "    // 仲間 → 語(plist の順。設定画面の例はこの順に先頭から並べる)",
        "    public static let entries: [CompoundReadingCategory: [Entry]] = [",
    ]

    def flag(value: bool) -> str:
        return "true" if value else "false"

    for gid, _, items in groups:
        out.append(f"        .{gid}: [")
        for surface, reading, pos, common, anywhere in items:
            out.append(
                f"            Entry(surface: {swift_string(surface)}, reading: {swift_string(reading)}, "
                f"inflects: {flag(pos in INFLECTING)}, commonGroup: {common}, "
                f"replacesAnywhere: {flag(anywhere)}, isNominal: {flag(pos in NOMINAL)}),"
            )
        out.append("        ],")
    out += [
        "    ]",
        "}",
        "",
    ]
    DST.write_text("\n".join(out), encoding="utf-8")
    total = sum(len(g[2]) for g in groups)
    common = "/".join(str(sum(1 for g in groups for item in g[2] if item[3] == k)) for k in (1, 2))
    print(f"wrote {DST.relative_to(ROOT)}: {total} 語 / {len(groups)} 仲間(よく使う (1)/(2) {common}、X.8 から移した {sum(1 for g in groups for i in g[2] if i[4])})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
