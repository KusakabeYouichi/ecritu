# -*- coding: utf-8 -*-
"""単漢字入力の読みの絞り込み用の索引を作る(4185)。

入力: KeyboardExtension/KanjiRadicalIndex.txt(字→部首番号・総画数。build_kanji_radical_index.py の出力)
      tmp/unihan_raw/Unihan_Readings.txt(kJapanese。音はカタカナ、訓はひらがな、送り仮名の境目なし)
      tmp/kanjidic2_raw/kanjidic2.xml(KANJIDIC2。訓の送り仮名の境目 たか.い を取る。bash tools/fetch_kanjidic2_raw.sh)
出力: KeyboardExtension/KanjiReadingIndex.txt
  音: "o" TAB 読み(ひらがな) TAB 字 TAB 部首番号(3桁) TAB 総画数(2桁)
  訓: "k" TAB 語幹 TAB 訓の全体 TAB 字 TAB 部首番号(3桁) TAB 総画数(2桁)
  バイト順にソート。実行時は mmap のまま行頭の前方一致で引く(音は 読み+TAB の完全一致、訓は語幹の前方一致)。
  訓の語幹は KANJIDIC2 の . の前(たか.い→たか)。KANJIDIC2 に無い字は Unihan の訓を全体で語幹とする。
  接頭・接尾の印(-)は外す。名乗りは入れない。
"""
import pathlib
import sys
import xml.etree.ElementTree as ET

RADICAL_INDEX = pathlib.Path("KeyboardExtension/KanjiRadicalIndex.txt")
UNIHAN = pathlib.Path("tmp/unihan_raw/Unihan_Readings.txt")
KANJIDIC = pathlib.Path("tmp/kanjidic2_raw/kanjidic2.xml")
OUT = pathlib.Path("KeyboardExtension/KanjiReadingIndex.txt")


def to_hiragana(text):
    return "".join(chr(ord(ch) - 0x60) if "ァ" <= ch <= "ヶ" else ch for ch in text)


def is_katakana(text):
    return all("ァ" <= ch <= "ヶ" or ch == "ー" for ch in text)


def is_hiragana(text):
    return all("ぁ" <= ch <= "ゖ" or ch == "ー" for ch in text)


def main():
    for path in (RADICAL_INDEX, UNIHAN, KANJIDIC):
        if not path.exists():
            sys.exit(f"missing {path}")
    info = {}
    for line in RADICAL_INDEX.open(encoding="utf-8"):
        fields = line.rstrip("\n").split("\t")
        if len(fields) >= 6:
            info[fields[2]] = (fields[0], fields[5])

    on = {ch: set() for ch in info}
    kun = {ch: set() for ch in info}   # (語幹, 全体)
    dic_kun_chars = set()
    for character in ET.parse(KANJIDIC).getroot().iter("character"):
        literal = character.findtext("literal")
        if literal not in info:
            continue
        for reading in character.iter("reading"):
            kind, text = reading.get("r_type"), (reading.text or "").strip("-")
            if not text:
                continue
            if kind == "ja_on":
                on[literal].add(to_hiragana(text.replace("-", "")))
            elif kind == "ja_kun":
                stem, _, okurigana = text.partition(".")
                stem, okurigana = stem.strip("-"), okurigana.strip("-")
                if stem and is_hiragana(stem + okurigana):
                    kun[literal].add((stem, stem + okurigana))
                    dic_kun_chars.add(literal)

    for line in UNIHAN.open(encoding="utf-8"):
        if line.startswith("#") or "\tkJapanese\t" not in line:
            continue
        code, _, value = line.rstrip("\n").split("\t", 2)
        ch = chr(int(code[2:], 16))
        if ch not in info:
            continue
        for token in value.split():
            if is_katakana(token):
                on[ch].add(to_hiragana(token))
            elif is_hiragana(token) and ch not in dic_kun_chars:
                kun[ch].add((token, token))

    lines = []
    for ch, (radical, strokes) in info.items():
        for reading in on[ch]:
            if reading and is_hiragana(reading):
                lines.append(f"o\t{reading}\t{ch}\t{radical}\t{strokes}")
        for stem, whole in kun[ch]:
            lines.append(f"k\t{stem}\t{whole}\t{ch}\t{radical}\t{strokes}")
    lines = sorted(set(lines), key=lambda s: s.encode("utf-8"))
    OUT.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"wrote {OUT}: {len(lines)} lines, on={sum(1 for l in lines if l[0] == 'o')} kun={sum(1 for l in lines if l[0] == 'k')}")


if __name__ == "__main__":
    main()
