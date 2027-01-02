#!/usr/bin/env python3
"""変換の規則の表(Rules/*.tsv)を調べて、1 つのバイナリ ConversionRules.bin と、表の一覧 ConversionRuleTables.swift を作る。

使い方: build_conversion_rules.py <Rules のフォルダー> <出力フォルダー>
Swift Package の plugin(Plugins/BuildConversionRules)がビルドのたびに呼ぶ。書き間違いは
「ファイル:行: error: 説明」の形で出して終了コード 1 で終わる(Xcode がその行に赤く出して、ビルドが止まる)。

TSV の書き方: 1 行 1 項目、区切りはタブ、# で始まる行は説明、空行は読み飛ばす。
そのまま書くと編集で消えやすい字(りんごマークなど)は U+F8FF なら バックスラッシュ+u{F8FF} と書く。

バイナリの形(数はすべてリトルエンディアン):
  全体: 表ごとの [区画 × 区画の数][文字の並び] を 4 バイト境界で並べたもの。位置と区画の数は ConversionRuleTables.swift に書く
  区画(16 バイト): キーの位置 u32、キーの長さ u16、値の数 u16、値の位置 u32、行の順 u32。キーの長さが 0 なら空き
  区画の番号は キー(UTF-8)の FNV-1a(64 ビット)の下位で決め、ふさがっていれば次を使う
  値: 長さ u16 + UTF-8 の並び
"""
import pathlib
import re
import struct
import sys

READING = re.compile(r"[ぁ-ゖー]+")
# 編集で消えやすい字(りんごマーク U+F8FF など)は \u{F8FF} と書く
ESCAPE = re.compile(r"\\u\{([0-9A-F]{4,6})\}")
PRIVATE_USE = re.compile("[\ue000-\uf8ff]")
FORBIDDEN = re.compile("[\uff00-\uffef\u3000]")


class Rules:
    def __init__(self):
        self.errors = []

    def error(self, path, line, message):
        self.errors.append(f"{path}:{line}: error: {message}")

    def read(self, path, key_columns=1):
        """[(行番号, [列…])] を返す。どの表にも共通の検査はここで行なう"""
        rows = []
        first_line = {}
        for number, line in enumerate(path.read_text(encoding="utf-8").split("\n"), 1):
            if not line or line.startswith("#"):
                continue
            fields = [ESCAPE.sub(lambda match: chr(int(match[1], 16)), field) for field in line.split("\t")]
            if any(field == "" or field != field.strip() for field in fields):
                self.error(path, number, "空の列か、前後に空白のある列があります(区切りはタブ 1 つ)")
                continue
            if PRIVATE_USE.search(line):
                self.error(path, number, "私用領域の字がそのまま書いてあります(バックスラッシュ+u{F8FF} の形で書く)")
            if FORBIDDEN.search(line):
                self.error(path, number, "U+FF00〜U+FFEF か U+3000 の文字があります")
            key = "+".join(fields[:key_columns])
            if key in first_line:
                self.error(path, number, f"[{key}] は {first_line[key]} 行めにもあります")
                continue
            first_line[key] = number
            rows.append((number, fields))
        if not rows:
            self.error(path, 1, "項目が 1 つもありません")
        return rows


def check_reading_lists(rules, path, rows, minimum_values):
    for number, (reading, *values) in rows:
        if not READING.fullmatch(reading):
            rules.error(path, number, f"読み [{reading}] にひらがな以外の文字があります")
        if len(values) < minimum_values:
            rules.error(path, number, f"[{reading}] の値が {minimum_values} つより少ないです")
        if len(set(values)) != len(values):
            rules.error(path, number, f"[{reading}] に同じ値が 2 回あります")


def leading_surface_orders(rules, path):
    rows = rules.read(path)
    check_reading_lists(rules, path, rows, 1)
    # 上の行が読みの頭で先に当たる行は、いつまでも使われない
    for index, (number, fields) in enumerate(rows):
        for earlier_number, earlier in rows[:index]:
            if fields[0].startswith(earlier[0]):
                rules.error(path, number, f"[{fields[0]}] は {earlier_number} 行めの [{earlier[0]}] が先に当たるので使われません(上へ移す)")
    return rows


def leading_surface_order_exclusions(rules, path):
    rows = rules.read(path)
    check_reading_lists(rules, path, rows, 1)
    known = {fields[0] for _, fields in rules.read(path.with_name("leading_surface_orders.tsv"))}
    for number, fields in rows:
        if fields[0] not in known:
            rules.error(path, number, f"[{fields[0]}] は leading_surface_orders.tsv にありません")
    return rows


def reading_surfaces(rules, path):
    rows = rules.read(path)
    check_reading_lists(rules, path, rows, 1)
    return rows


def weights(rules, path, any_surface=False):
    """キー、表記、整数 の表。キーごとに 1 行にまとめて返す"""
    grouped = {}
    for number, fields in rules.read(path, key_columns=2):
        if len(fields) != 3 or not re.fullmatch(r"-?[1-9][0-9]*", fields[2]):
            rules.error(path, number, f"[{fields[0]}] の行は 3 列(3 列めは 0 でない整数)で書きます")
            continue
        key, surface, weight = fields
        if surface == "*":
            if not any_surface:
                rules.error(path, number, "* はこの表では使えません")
            surface = ""
        grouped.setdefault(key, (number, [key]))[1].append((surface, int(weight)))
    return list(grouped.values())


def next_word_prefix_bonuses(rules, path):
    return weights(rules, path, any_surface=True)


def homophone_demotions(rules, path):
    rows = weights(rules, path)
    for number, (reading, *_) in rows:
        if not READING.fullmatch(reading):
            rules.error(path, number, f"読み [{reading}] にひらがな以外の文字があります")
    return rows


# noun_suffix_bonuses.tsv のキーの頭に付ける、前の語の条件(これ以外は noun_classes.tsv の組の名前)
NOUN_SUFFIX_CONDITIONS = {"姓", "かな", "かな語", "カタカナ", "数"}


def noun_suffix_bonuses(rules, path):
    """キーは読み。前の語を限る行は 条件:読み と書く(条件は 姓、かな、かな語、カタカナ、数 か、noun_classes.tsv の組の名前)"""
    rows = weights(rules, path)
    classes = {fields[0] for _, fields in rules.read(path.with_name("noun_classes.tsv"))}
    for number, (key, *_) in rows:
        condition, _, reading = key.rpartition(":")
        if not READING.fullmatch(reading):
            rules.error(path, number, f"読み [{key}] は ひらがな(条件:ひらがな も可)で書きます")
        if condition and condition not in NOUN_SUFFIX_CONDITIONS | classes:
            rules.error(path, number, f"条件 [{condition}] は 姓、かな、かな語、カタカナ、数 でも、noun_classes.tsv の組の名前でもありません")
    return rows


def noun_classes(rules, path):
    """組の名前、その組の名詞…。noun_suffix_bonuses.tsv の 組の名前:読み の行から引く"""
    rows = rules.read(path)
    used = {fields[0].rpartition(":")[0] for _, fields in rules.read(path.with_name("noun_suffix_bonuses.tsv"), key_columns=2)}
    for number, (name, *members) in rows:
        if ":" in name or name in NOUN_SUFFIX_CONDITIONS:
            rules.error(path, number, f"組の名前 [{name}] は使えません(: を含む名前と、姓、かな、かな語、カタカナ、数 は不可)")
        if not members or len(set(members)) != len(members):
            rules.error(path, number, f"組 [{name}] に名詞が無いか、同じ名詞が 2 回あります")
        if name not in used:
            rules.error(path, number, f"組 [{name}] は noun_suffix_bonuses.tsv で使われていません")
    return rows


def homophone_rewrites(rules, path):
    """手がかりの読みごとに 1 行にまとめ、値は 行の順、差し替える語の読み、前の表記、後の表記 の繰り返し"""
    grouped = {}
    for order, (number, fields) in enumerate(rules.read(path, key_columns=3)):
        if len(fields) != 4:
            rules.error(path, number, f"[{fields[0]}] の行は 4 列で書きます")
            continue
        cue, target, before, after = fields
        for reading in {cue, target}:
            if not READING.fullmatch(reading):
                rules.error(path, number, f"読み [{reading}] にひらがな以外の文字があります")
        if before.strip("^$|") in ("", after):
            rules.error(path, number, f"[{cue}] の行は差し替えても変わりません")
        grouped.setdefault(cue, (number, [cue]))[1].extend([str(order), target, before, after])
    return list(grouped.values())


def object_verb_forms(rules, path):
    rows = rules.read(path)
    used = {fields[2] for _, fields in rules.read(path.with_name("object_verb_collocations.tsv"), key_columns=5) if len(fields) > 2}
    for number, (name, *prefixes) in rows:
        if not prefixes or any(not READING.fullmatch(prefix) for prefix in prefixes):
            rules.error(path, number, f"[{name}] の読みの頭が無いか、ひらがな以外の文字があります")
        if len(set(prefixes)) != len(prefixes):
            rules.error(path, number, f"[{name}] に同じ読みの頭が 2 回あります")
        if name not in used:
            rules.error(path, number, f"[{name}] は object_verb_collocations.tsv で使われていません")
    return rows


def object_verb_collocations(rules, path):
    """名詞の読みごとに 1 行にまとめ、値は 助詞、動詞の形、動詞の表記の頭、名詞の表記、加点 の繰り返し(出どころの列は入れない)"""
    forms = {fields[0] for _, fields in rules.read(path.with_name("object_verb_forms.tsv"))}
    grouped = {}
    for number, fields in rules.read(path, key_columns=5):
        if len(fields) != 7 or not re.fullmatch(r"[0-9]+", fields[5]):
            rules.error(path, number, f"[{fields[0]}] の行は 7 列(6 列めは 0 以上の整数)で書きます")
            continue
        reading, particle, form, heads, nouns, bonus, _ = fields
        if not READING.fullmatch(reading) or not READING.fullmatch(particle) or len(particle) != 1:
            rules.error(path, number, f"[{reading}] の読みか助詞 [{particle}] が正しくありません")
        if form not in forms:
            rules.error(path, number, f"動詞の形 [{form}] は object_verb_forms.tsv にありません")
        if "" in heads.split(",") + nouns.split(","):
            rules.error(path, number, f"[{reading}] の行に空の表記があります")
        grouped.setdefault(reading, (number, [reading]))[1].extend([particle, form, heads, nouns, bonus])
    return list(grouped.values())


# 値が 表記と整数の組 の表(Swift では WeightedRuleTable)
WEIGHTED_TABLES = {
    "next_word_prefix_bonuses", "next_word_bonuses", "across_particle_bonuses", "homophone_demotions", "object_verb_adjacent_bonuses",
    "noun_suffix_bonuses",
}

# 表のファイル名(拡張子なし) → 読み込みと検査。Swift での名前はこれを lowerCamelCase にしたもの
TABLES = {
    "seed": reading_surfaces,
    "standalone_orders": reading_surfaces,
    "presentation_orders": reading_surfaces,
    "presentation_tail": reading_surfaces,
    "exact_reading_surfaces": reading_surfaces,
    "compound_only_readings": reading_surfaces,
    "productive_affix_readings": reading_surfaces,
    "noun_suffix_bonuses": noun_suffix_bonuses,
    "noun_classes": noun_classes,
    "produce_origin_places": reading_surfaces,
    "leading_surface_orders": leading_surface_orders,
    "leading_surface_order_exclusions": leading_surface_order_exclusions,
    "next_word_bonuses": weights,
    "next_word_prefix_bonuses": next_word_prefix_bonuses,
    "across_particle_bonuses": weights,
    "homophone_demotions": homophone_demotions,
    "homophone_rewrites": homophone_rewrites,
    "object_verb_forms": object_verb_forms,
    "object_verb_collocations": object_verb_collocations,
    "object_verb_adjacent_bonuses": weights,
}


def key_hash(key):
    value = 0xCBF29CE484222325
    for byte in key:
        value = ((value ^ byte) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return value


def pack(rows):
    slot_count = 1
    while slot_count < len(rows) * 2:
        slot_count *= 2
    slots = [None] * slot_count
    text = bytearray()
    for order, (_, (key, *values)) in enumerate(rows):
        key = key.encode("utf-8")
        key_offset = len(text)
        text += key
        value_offset = len(text)
        for value in values:
            value, *weight = value if isinstance(value, tuple) else (value,)
            value = value.encode("utf-8")
            text += struct.pack("<H", len(value)) + value + b"".join(struct.pack("<i", number) for number in weight)
        index = key_hash(key) & (slot_count - 1)
        while slots[index]:
            index = (index + 1) & (slot_count - 1)
        slots[index] = struct.pack("<IHHII", key_offset, len(key), len(values), value_offset, order)
    body = b"".join(slot or bytes(16) for slot in slots) + bytes(text)
    return slot_count, body + bytes(-len(body) % 4)


def camel_case(name):
    head, *rest = name.split("_")
    return head + "".join(word.capitalize() for word in rest)


def main():
    source, output = (pathlib.Path(argument) for argument in sys.argv[1:3])
    rules = Rules()
    for path in sorted(source.iterdir()):
        if path.suffix != ".tsv" or path.stem not in TABLES:
            rules.error(path, 1, "表の一覧(Tools/build_conversion_rules.py の TABLES)に無いファイルです")
    blob = bytearray()
    lines = []
    for name, load in TABLES.items():
        path = source / f"{name}.tsv"
        if not path.exists():
            rules.error(path, 1, "表のファイルがありません")
            continue
        rows = load(rules, path)
        slot_count, body = pack(rows)
        longest = max((len(fields[0]) for _, fields in rows), default=0)
        table = f"ConversionRuleTable(offset: {len(blob)}, slotCount: {slot_count}, rowCount: {len(rows)}, longestKeyLength: {longest})"
        if name in WEIGHTED_TABLES:
            table = f"WeightedRuleTable(table: {table})"
        if name == "homophone_rewrites":
            table = f"RewriteRuleTable(table: {table})"
        if name == "object_verb_collocations":
            table = f"CollocationRuleTable(table: {table})"
        lines.append(f"    static let {camel_case(name)} = {table}")
        blob += body
    if rules.errors:
        print("\n".join(dict.fromkeys(rules.errors)))
        return 1
    output.mkdir(parents=True, exist_ok=True)
    (output / "ConversionRules.bin").write_bytes(blob)
    (output / "ConversionRuleTables.swift").write_text(
        "// Tools/build_conversion_rules.py がビルドのたびに Rules/*.tsv から作る。手で直さない\n"
        "enum ConversionRuleTables {\n"
        f"    static let byteCount = {len(blob)}\n" + "\n".join(lines) + "\n}\n",
        encoding="utf-8",
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
