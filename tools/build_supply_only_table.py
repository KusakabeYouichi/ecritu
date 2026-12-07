#!/usr/bin/env python3
"""references/misc.plist と references/compenser.plist の <key>supplyOnly</key><true/> の行から
Packages/EcrituConversion/Sources/EcrituConversionBase/SupplyOnlyVocabularyTable.swift を作る。

supplyOnly は『辞書に無い語を補うためだけの登録』の印。連文節では登録語の床(1500)を与えず、
辞書語として LM で競わせる(香信=こうしん が 契約の更新 を 契約の香信 にしていた)。
単文節の候補には今までどおり出る。

plist を直したらこれを流してコミットする。コメントアウトした行は plistlib が読まないので載らない。

使い方: python3 tools/build_supply_only_table.py
"""
import plistlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRCS = [ROOT / "references" / "misc.plist", ROOT / "references" / "compenser.plist"]
DST = ROOT / "Packages" / "EcrituConversion" / "Sources" / "EcrituConversionBase" / "SupplyOnlyVocabularyTable.swift"


def swift_string(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main() -> int:
    by_reading = {}  # 読み → [表記](plist の順)
    for src in SRCS:
        with src.open("rb") as f:
            for entry in plistlib.load(f):
                if not isinstance(entry, dict) or entry.get("supplyOnly") is not True:
                    continue
                reading = str(entry["shortcut"]).strip()
                surface = str(entry["phrase"]).strip()
                surfaces = by_reading.setdefault(reading, [])
                if surface not in surfaces:
                    surfaces.append(surface)
    out = [
        "import Foundation",
        "",
        "// 生成ファイル。tools/build_supply_only_table.py が references/misc.plist と references/compenser.plist の",
        "// <key>supplyOnly</key><true/> の行から作る。手で直さない",
        "// 辞書に無い語を補うためだけに登録した語。連文節では登録語の床を与えず、辞書語として LM で競わせる",
        "public enum SupplyOnlyVocabularyTable {",
        "    public static let surfacesByReading: [String: Set<String>] = [",
    ]
    for reading in sorted(by_reading):
        surfaces = ", ".join(swift_string(s) for s in by_reading[reading])
        out.append(f"        {swift_string(reading)}: [{surfaces}],")
    out += [
        "    ]",
        "",
        "    public static func contains(reading: String, surface: String) -> Bool {",
        "        surfacesByReading[reading]?.contains(surface) == true",
        "    }",
        "}",
        "",
    ]
    text = "\n".join(out)
    if DST.exists() and DST.read_text(encoding="utf-8") == text:
        print(f"up-to-date: {DST}")
    else:
        DST.write_text(text, encoding="utf-8")
        print(f"wrote: {DST} ({sum(len(v) for v in by_reading.values())} 語)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
