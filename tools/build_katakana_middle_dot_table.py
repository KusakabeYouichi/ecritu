#!/usr/bin/env python3
"""references/katakana-middle-dot.plist から
Packages/EcrituConversion/Sources/EcrituConversionBase/KatakanaMiddleDotTable.swift を作る(設定 X.15)。

plist を直したらこれを流してコミットする。コメントアウトした行は plistlib が読まないので載らない。
読みが『phrase からナカグロを除いてひらがなにしたもの』と違う行、ナカグロの無い行、重複があれば止まる。

使い方: python3 tools/build_katakana_middle_dot_table.py
"""
import plistlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "references" / "katakana-middle-dot.plist"
DST = ROOT / "Packages" / "EcrituConversion" / "Sources" / "EcrituConversionBase" / "KatakanaMiddleDotTable.swift"


def hiragana(text: str) -> str:
    return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)


def main() -> int:
    words = {}  # 読み → ナカグロ付きの表記
    for entry in plistlib.loads(SRC.read_bytes()):
        dotted, reading = entry["phrase"], entry["shortcut"]
        if not re.fullmatch(r"[ァ-ヶー]+(・[ァ-ヶー]+)+", dotted):
            raise SystemExit(f"カタカナをナカグロでつないだ形でない: {dotted}")
        if hiragana(dotted.replace("・", "")) != reading:
            raise SystemExit(f"読みが表記と合わない: {dotted} / {reading}")
        if reading in words:
            raise SystemExit(f"読みが重複: {reading}")
        words[reading] = dotted
    lines = [
        "import Foundation",
        "",
        "// 生成ファイル。tools/build_katakana_middle_dot_table.py が references/katakana-middle-dot.plist から作る。手で直さない",
        "public enum KatakanaMiddleDotTable {",
        "    /// 読み → ナカグロ付きの表記",
        "    public static let dottedByReading: [String: String] = [",
    ]
    lines += [f'        "{reading}": "{words[reading]}",' for reading in sorted(words)]
    lines += ["    ]", "}", ""]
    text = "\n".join(lines)
    if DST.exists() and DST.read_text(encoding="utf-8") == text:
        print(f"up-to-date: {DST}")
    else:
        DST.write_text(text, encoding="utf-8")
        print(f"wrote: {DST} ({len(words)} 語)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
