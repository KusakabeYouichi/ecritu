#!/usr/bin/env python3
"""Build a SQLite kana-kanji index from one or more JSON dictionaries.

This tool merges multiple reading->candidates JSON files and writes a compact
SQLite database for on-demand lookup on device.

Expected JSON inputs:
- vocab JSON: {"reading": ["candidate1", "candidate2", ...]}
- sources JSON: {"reading": {"candidate": ["normalized", "surface", "adjective-garu"]}}
- inflections JSON (either format):
  - {"reading": {"candidate": "inflection-class"}}
  - {"reading": [{"candidate": "...", "inflectionClass": "..."}, ...]}
"""

from __future__ import annotations

import argparse
import json
import sqlite3
from pathlib import Path
from typing import Dict, Iterable, List, Set, Tuple


ALLOWED_SOURCES = {"normalized", "surface", "adjective-garu"}

# 追加語彙(Sudachi コスト無し)に付与する既定 word_cost。連文節ラティスで
# 1 ノードとして戦える中程度の強さ(Sudachi は常用 2000〜/レア 10000)。
DEFAULT_SUPPLEMENTAL_VOCAB_COST = 7500
# 読み 3 文字以下は非常に弱く(レア固有名の 1 ノード hijack 再発防止)。
DEFAULT_SUPPLEMENTAL_VOCAB_COST_SHORT = 11000


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Build kana-kanji SQLite index")
    parser.add_argument(
        "--vocab-json",
        action="append",
        required=True,
        help="Path to reading->candidates JSON (repeatable)",
    )
    parser.add_argument(
        "--normalized-vocab-json",
        action="append",
        default=[],
        help="この語彙 JSON の候補には normalized/surface の両タグを付ける(補助語彙 plist。Sudachi が surface しか持たない うお座 等を正規化モードでも出す。2897)",
    )
    parser.add_argument(
        "--sources-json",
        action="append",
        default=[],
        help="Optional reading->candidate->sourceTags JSON (repeatable)",
    )
    parser.add_argument(
        "--inflections-json",
        action="append",
        default=[],
        help="Optional reading->candidate inflection JSON (repeatable)",
    )
    parser.add_argument(
        "--costs-json",
        action="append",
        default=[],
        help="Optional reading->candidate->SudachiWordCost JSON(連文節/案A用, repeatable)",
    )
    parser.add_argument(
        "--person-names-json",
        action="append",
        default=[],
        help="Optional reading->candidate->人名区分(姓/名) JSON (repeatable)",
    )
    parser.add_argument(
        "--person-names-add-json",
        action="append",
        default=[],
        help="Optional reading->candidate->人名区分 JSON kept even when the candidate is not in dictionary_entries (repeatable, 3831)",
    )
    parser.add_argument(
        "--place-names-json",
        action="append",
        default=[],
        help="Optional reading->candidate->地名区分(国/一般) JSON (repeatable, 3633)",
    )
    parser.add_argument(
        "--place-names-add-json",
        action="append",
        default=[],
        help="Optional reading->candidate->地名区分(国/一般) JSON (repeatable)。LM の収録で絞らずに入れる手書きの補い(3806)",
    )
    parser.add_argument(
        "--word-lm-json",
        help="Optional word n-gram LM JSON({unigram,bigram,params})(連文節/案1用)",
    )
    parser.add_argument(
        "--inflection-extra-vocab-json",
        action="append",
        default=[],
        help=(
            "Optional reading->candidates JSON whose candidates may carry inflection "
            "classes but are NOT added to dictionary_entries (e.g. 追加語彙/InitialAjout). "
            "Repeatable."
        ),
    )
    parser.add_argument(
        "--trailing-vocab-json",
        action="append",
        default=[],
        help=(
            "--vocab-json の後ろに足す語彙(病名 médicaux)。同じ読みでは先行語彙より後ろの rank に入り、"
            "Sudachi コストを持たない語には先行語彙の語より弱い既定コストを付ける(一般語を押しのけない)。Repeatable."
        ),
    )
    parser.add_argument(
        "--overflow-json",
        help=(
            "Optional reading->[[candidate, [sourceTag], 品詞の印]] JSON(build_sudachi_index.py --output-overflow)。"
            "上限を超えた分を dictionary_overflow に入れる(dictionary_entries には入れない。4099)"
        ),
    )
    parser.add_argument(
        "--kanji-readings-index",
        help=(
            "単漢字の面の表(KeyboardExtension/KanjiRadicalIndex.txt)。Sudachi に語として載っていない字の音読みを "
            "dictionary_overflow に足すのに使う(4100)"
        ),
    )
    parser.add_argument(
        "--overflow-max-rows",
        type=int,
        default=40,
        help="dictionary_overflow に 1 つの読みで残す件数",
    )
    parser.add_argument(
        "--output",
        required=True,
        help="Output SQLite file path",
    )
    return parser.parse_args()


def load_json(path: Path):
    with path.open("r", encoding="utf-8") as f:
        return json.load(f)


def merge_vocab(paths: Iterable[Path]) -> Dict[str, List[str]]:
    merged: Dict[str, List[str]] = {}

    for path in paths:
        obj = load_json(path)
        if not isinstance(obj, dict):
            raise ValueError(f"{path} must be an object")

        for reading, raw_candidates in obj.items():
            if not isinstance(reading, str):
                continue
            if not isinstance(raw_candidates, list):
                continue

            existing = merged.get(reading, [])
            seen = set(existing)

            for raw_candidate in raw_candidates:
                if not isinstance(raw_candidate, str):
                    continue
                candidate = raw_candidate.strip()
                if not candidate or candidate in seen:
                    continue
                existing.append(candidate)
                seen.add(candidate)

            if existing:
                merged[reading] = existing

    return merged


# 候補の出どころ名 → dictionary_entries.sources のビット。Swift 側(KanaKanjiSQLiteIndex.sourceBit)と一致させる
SOURCE_BITS = {"surface": 1, "normalized": 2, "adjective-garu": 4}


def merge_sources(paths: Iterable[Path]) -> Dict[str, Dict[str, Set[str]]]:
    merged: Dict[str, Dict[str, Set[str]]] = {}

    for path in paths:
        obj = load_json(path)
        if not isinstance(obj, dict):
            raise ValueError(f"{path} must be an object")

        for reading, raw_candidate_map in obj.items():
            if not isinstance(reading, str):
                continue
            if not isinstance(raw_candidate_map, dict):
                continue

            candidate_map = merged.setdefault(reading, {})

            for candidate, raw_sources in raw_candidate_map.items():
                if not isinstance(candidate, str):
                    continue
                if not isinstance(raw_sources, list):
                    continue

                sources = candidate_map.setdefault(candidate.strip(), set())

                for raw_source in raw_sources:
                    if isinstance(raw_source, str) and raw_source in ALLOWED_SOURCES:
                        sources.add(raw_source)

                if not sources:
                    candidate_map.pop(candidate.strip(), None)

            if not candidate_map:
                merged.pop(reading, None)

    return merged


def parse_inflection_entries(raw_value) -> Iterable[Tuple[str, str]]:
    if isinstance(raw_value, dict):
        for candidate, inflection_class in raw_value.items():
            if not isinstance(candidate, str):
                continue
            if not isinstance(inflection_class, str):
                continue
            yield candidate.strip(), inflection_class.strip()
        return

    if isinstance(raw_value, list):
        for entry in raw_value:
            if not isinstance(entry, dict):
                continue

            raw_candidate = entry.get("candidate")
            raw_class = entry.get("inflectionClass")
            if raw_class is None:
                raw_class = entry.get("inflection_class")

            if not isinstance(raw_candidate, str):
                continue
            if not isinstance(raw_class, str):
                continue

            yield raw_candidate.strip(), raw_class.strip()


def merge_inflections(paths: Iterable[Path]) -> Dict[str, Dict[str, str]]:
    merged: Dict[str, Dict[str, str]] = {}

    for path in paths:
        obj = load_json(path)
        if not isinstance(obj, dict):
            raise ValueError(f"{path} must be an object")

        for reading, raw_entries in obj.items():
            if not isinstance(reading, str):
                continue

            candidate_map = merged.setdefault(reading, {})

            for candidate, inflection_class in parse_inflection_entries(raw_entries):
                if not candidate or not inflection_class:
                    continue
                candidate_map[candidate] = inflection_class

    return merged


def merge_costs(paths: Iterable[Path]) -> Dict[str, Dict[str, int]]:
    merged: Dict[str, Dict[str, int]] = {}

    for path in paths:
        obj = load_json(path)
        if not isinstance(obj, dict):
            raise ValueError(f"{path} must be an object")

        for reading, raw_map in obj.items():
            if not isinstance(reading, str) or not isinstance(raw_map, dict):
                continue

            candidate_map = merged.setdefault(reading, {})
            for candidate, raw_cost in raw_map.items():
                if not isinstance(candidate, str) or not isinstance(raw_cost, int):
                    continue
                cand = candidate.strip()
                if not cand:
                    continue
                # 重複時は小さいコスト(より高頻度)を採用。
                if cand in candidate_map:
                    candidate_map[cand] = min(candidate_map[cand], raw_cost)
                else:
                    candidate_map[cand] = raw_cost

            if not candidate_map:
                merged.pop(reading, None)

    return merged


# 単漢字の面の表(KanjiRadicalIndex.txt)から足す字の条件(4100)
KANJI_USAGE_MINIMUM = 1.0
KANJI_TABLE_MAX_READING_LEN = 3
# 熟語 1 語の重み: 単語 LM の unigram コストがこの値より安いぶんを 1000 で割る(購入 5,500 → 2.5、まれな語 7,800 → 0.2)
KANJI_USAGE_COST_CEILING = 8000


def load_kanji_on_readings(path: Path) -> Tuple[Dict[str, List[str]], Set[str]]:
    """単漢字の面の表から、字 → 音読み(ひらがな)と、JIS 第 1 水準の字の集合を読む。

    1 行 = 部首番号 TAB 部首内画数 TAB 字 TAB 区点 TAB 読み TAB 総画数。読みはカタカナが音、ひらがなが訓。
    ッ で終わる音(合 の ガッ)は熟語の中の形なので除く
    """
    on_readings: Dict[str, List[str]] = {}
    level1: Set[str] = set()
    with path.open(encoding="utf-8") as handle:
        for line in handle:
            fields = line.rstrip("\n").split("\t")
            if len(fields) < 5:
                continue
            kanji, kuten = fields[2], fields[3]
            readings = []
            for token in fields[4].split(" "):
                if token and all("ァ" <= ch <= "ヶ" for ch in token) and not token.endswith("ッ"):
                    readings.append("".join(chr(ord(ch) - 0x60) for ch in token))
            if readings:
                on_readings[kanji] = readings
            if kuten[:1].isdigit() and int(kuten.split("-")[0]) <= 47:
                level1.add(kanji)
    return on_readings, level1


_VOICED = dict(zip("かきくけこさしすせそたちつてとはひふへほ", "がぎぐげござじずぜぞだぢづでどばびぶべぼ"))
_SEMI_VOICED = dict(zip("はひふへほ", "ぱぴぷぺぽ"))


def kanji_on_reading_usage(
    vocab: Dict[str, List[str]], on_readings: Dict[str, List[str]], lm_unigram: Dict[str, int]
) -> Dict[Tuple[str, str], float]:
    """(字, 音読み) → その字をその音読みで読む 2 字の熟語の、頻度の重みつきの数。

    辞書の 2 字の語(単語 LM に載っているもの)の読みを、前の字の音+後ろの字の音 に割れるかで見る。
    前の字は促音化(がく+こう→がっこう)、後ろの字は連濁・半濁音化(かい+しゃ→がいしゃ、はつ→ぱつ)も認めるが、
    変化しない形で割れるときはそちらだけを数える(号 は ごう と こう の両方を持ち、番号 を こう の連濁に数えない)
    """
    usage: Dict[Tuple[str, str], float] = {}
    if not on_readings:
        return usage

    def tail_forms(reading: str) -> List[Tuple[str, bool]]:
        forms = [(reading, True)]
        if len(reading) >= 2 and reading[-1] in "つくちき":
            forms.append((reading[:-1] + "っ", False))
        return forms

    def head_forms(reading: str) -> List[Tuple[str, bool]]:
        forms = [(reading, True)]
        if reading[0] in _VOICED:
            forms.append((_VOICED[reading[0]] + reading[1:], False))
        if reading[0] in _SEMI_VOICED:
            forms.append((_SEMI_VOICED[reading[0]] + reading[1:], False))
        return forms

    for word_reading, candidates in vocab.items():
        for word in candidates:
            if len(word) != 2:
                continue
            first, second = word[0], word[1]
            if first not in on_readings or second not in on_readings:
                continue
            cost = lm_unigram.get(word)
            if cost is None:
                continue
            weight = max(0, KANJI_USAGE_COST_CEILING - int(cost)) / 1000.0
            if weight <= 0:
                continue
            matches: List[Tuple[int, str, str]] = []
            for first_reading in on_readings[first]:
                for first_form, first_exact in tail_forms(first_reading):
                    if not word_reading.startswith(first_form):
                        continue
                    rest = word_reading[len(first_form):]
                    for second_reading in on_readings[second]:
                        for second_form, second_exact in head_forms(second_reading):
                            if second_form == rest:
                                matches.append((int(first_exact) + int(second_exact), first_reading, second_reading))
            if not matches:
                continue
            best = max(match[0] for match in matches)
            credited: Set[Tuple[str, str]] = set()
            for exactness, first_reading, second_reading in matches:
                if exactness == best:
                    credited.add((first, first_reading))
                    credited.add((second, second_reading))
            for key in credited:
                usage[key] = usage.get(key, 0.0) + weight
    return usage



def build_sqlite(
    output_path: Path,
    vocab: Dict[str, List[str]],
    sources: Dict[str, Dict[str, Set[str]]],
    inflections: Dict[str, Dict[str, str]],
    inflection_extra_vocab: Dict[str, Set[str]] = {},
    costs: Dict[str, Dict[str, int]] = {},
    word_lm=None,
    person_names: Dict[str, Dict[str, str]] = {},
    place_names: Dict[str, Dict[str, str]] = {},
    place_names_add: Dict[str, Dict[str, str]] = {},
    person_names_add: Dict[str, Dict[str, str]] = {},
    trailing_pairs: Set[Tuple[str, str]] = set(),
    overflow: Dict[str, List[Tuple[str, List[str], str]]] = {},
    overflow_max_rows: int = 40,
    kanji_on_readings: Dict[str, List[str]] = {},
    kanji_level1: Set[str] = set(),
) -> None:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    if output_path.exists():
        output_path.unlink()

    conn = sqlite3.connect(str(output_path))
    try:
        conn.execute("PRAGMA journal_mode=OFF")
        conn.execute("PRAGMA synchronous=OFF")
        conn.execute("PRAGMA temp_store=MEMORY")

        conn.executescript(
            """
            -- 表はすべて WITHOUT ROWID(3303): 主キーの b-tree が表そのものになり、rowid 表+主キーの自動索引の
            -- 二重持ちが消える。引き方は全部「主キーの前方一致」なので検索用の索引も要らない。
            -- (以前は dictionary_entries だけで rowid 表 27MB+自動索引 29MB+読み順索引 21MB だった)
            CREATE TABLE dictionary_entries (
                reading TEXT NOT NULL,
                rank INTEGER NOT NULL,
                candidate TEXT NOT NULL,
                -- 候補の出どころのビット集合(SOURCE_BITS)。0 = 記録なし。以前は別表 candidate_sources
                -- (読み+候補+出どころ名の行×133 万、索引 2 本で 173MB)だった(3302)
                sources INTEGER NOT NULL DEFAULT 0,
                -- 語コスト(案A ビタビ用、Sudachi 連接エントリ由来か補助語彙の既定値)。以前は別表 word_costs
                -- (索引 2 本と合わせて 81MB)だった(3303)。NULL = コストなし
                cost INTEGER,
                PRIMARY KEY (reading, rank)
            ) WITHOUT ROWID;

            -- 短い読み(3 かな以下)で、辞書を作る段の上限(1 つの読みに 24 件、1 字の読みは 21 件)を超えた分(4099)。
            -- こう の 抗、かん の 艦/館 など、接頭辞・接尾辞で使う字が上限で落ちて候補に出なかった。
            -- dictionary_entries と分けてあるので、文の変換の部品・語コスト・活用・人名の表には入らない。
            -- 読み全体がその読みのときの候補の末尾にだけ出す(KanaKanjiConverter.overflowCandidates)
            CREATE TABLE dictionary_overflow (
                reading TEXT NOT NULL,
                rank INTEGER NOT NULL,
                candidate TEXT NOT NULL,
                sources INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (reading, rank)
            ) WITHOUT ROWID;

            CREATE TABLE inflection_classes (
                reading TEXT NOT NULL,
                candidate TEXT NOT NULL,
                inflection_class TEXT NOT NULL,
                PRIMARY KEY (reading, candidate)
            ) WITHOUT ROWID;

            CREATE TABLE person_names (
                reading TEXT NOT NULL,
                candidate TEXT NOT NULL,
                kind TEXT NOT NULL,
                PRIMARY KEY (reading, candidate)
            ) WITHOUT ROWID;

            CREATE TABLE place_names (
                reading TEXT NOT NULL,
                candidate TEXT NOT NULL,
                kind TEXT NOT NULL,
                PRIMARY KEY (reading, candidate)
            ) WITHOUT ROWID;

            CREATE TABLE candidate_min_word_costs (
                candidate TEXT PRIMARY KEY,
                min_cost INTEGER NOT NULL
            ) WITHOUT ROWID;

            CREATE TABLE word_lm_unigram (
                surface TEXT PRIMARY KEY,
                cost INTEGER NOT NULL
            ) WITHOUT ROWID;

            CREATE TABLE word_lm_bigram (
                prev TEXT NOT NULL,
                cur TEXT NOT NULL,
                cost INTEGER NOT NULL,
                PRIMARY KEY (prev, cur)
            ) WITHOUT ROWID;

            CREATE TABLE word_lm_params (
                key TEXT PRIMARY KEY,
                value INTEGER NOT NULL
            ) WITHOUT ROWID;
            """
        )

        # (読み, rank, 候補, 出どころビット)。語コストは下で決めてから一緒に INSERT する(3303)
        dictionary_rows: List[Tuple[str, int, str, int]] = []
        dictionary_candidate_set: Dict[str, Set[str]] = {}

        for reading in sorted(vocab.keys()):
            candidates = vocab[reading]
            if len(set(candidates)) != len(candidates):
                raise SystemExit(f"duplicate candidate for reading {reading!r}: {candidates}")
            dictionary_candidate_set[reading] = set(candidates)
            candidate_sources = sources.get(reading, {})
            for rank, candidate in enumerate(candidates):
                bits = 0
                for source in candidate_sources.get(candidate, ()):
                    if source not in SOURCE_BITS:
                        raise SystemExit(
                            f"unknown candidate source {source!r} for {reading}/{candidate}: "
                            "add it to SOURCE_BITS here and KanaKanjiSQLiteIndex.sourceBit"
                        )
                    bits |= SOURCE_BITS[source]
                dictionary_rows.append((reading, rank, candidate, bits))

        # 短い読みの候補の続き(dictionary_overflow)。入れる語は 2 つの出どころから集める:
        #   - Sudachi で上限(24 件、1 字の読みは 21 件)を超えた分(overflow。build_sudachi_index.py --output-overflow)
        #   - 単漢字の面の表(KanjiRadicalIndex.txt、Unihan の音読み)。Sudachi に語として載っていない字
        #     (こう の 厚/構/購/酵)はここからしか出ない(4100、ユーザ指定: 表は単漢字の面と共用する)
        # 同じ読みで dictionary_entries にもう載っている語は入れない。残すのは 1 つの読みに overflow_max_rows 件まで。
        # 並びと選び方は、その読みでの使われ方(kanji_usage: その字をその音読みで読む 2 字の熟語の、頻度の重みつきの数)で決める。
        # 語の頻度(単語 LM)は表記ごとで読みを区別しないので、それだけだと こう で 神(かみ)/岡(おか)/尻(しり)が 光/校 より前に来る
        #   0. その読みで熟語に使われている 1 字の漢字(使われ方の多い順)
        #   1. そのほかの語で単語 LM に載っているもの(頻度の高い順)。固有名詞の行しか無い語はその後ろ
        # 接頭辞・接尾辞の行がある字は、枠からあふれても必ず残す(こう の 抗、かん の 艦。これが候補に出ないという報告が発端)。
        # 表から足すのは JIS 第 1 水準の字で、使われ方が KANJI_USAGE_MINIMUM 以上のものだけ(第 2 水準は旧字体が多い)。
        # LM が無いビルドでは使われ方を測れないので、Sudachi の分を元の順のまま先頭から入れる
        lm_unigram = (word_lm or {}).get("unigram", {})
        kanji_usage = kanji_on_reading_usage(vocab, kanji_on_readings, lm_unigram) if lm_unigram else {}
        table_pool: Dict[str, List[str]] = {}
        for (kanji, reading), usage in sorted(kanji_usage.items(), key=lambda item: (-item[1], item[0])):
            if usage >= KANJI_USAGE_MINIMUM and kanji in kanji_level1 and len(reading) <= KANJI_TABLE_MAX_READING_LEN:
                table_pool.setdefault(reading, []).append(kanji)

        overflow_rows: List[Tuple[str, int, str, int]] = []
        for reading in sorted(set(overflow.keys()) | set(table_pool.keys())):
            present = dictionary_candidate_set.get(reading, set())
            pool: List[Tuple[str, List[str], str]] = []
            seen: Set[str] = set()
            for candidate, candidate_sources, mark in overflow.get(reading, []):
                if candidate in present or candidate in seen:
                    continue
                seen.add(candidate)
                pool.append((candidate, candidate_sources, mark))
            for kanji in table_pool.get(reading, []):
                if kanji in present or kanji in seen:
                    continue
                seen.add(kanji)
                pool.append((kanji, [], "table"))

            if lm_unigram:
                def overflow_order(entry: Tuple[str, List[str], str]) -> Tuple[int, float]:
                    usage = kanji_usage.get((entry[0], reading), 0.0)
                    if usage >= KANJI_USAGE_MINIMUM:
                        return (0, -usage)
                    return (2 if entry[2] == "proper" else 1, float(lm_unigram.get(entry[0], 1 << 30)))

                def is_eligible(entry: Tuple[str, List[str], str]) -> bool:
                    return entry[0] in lm_unigram or kanji_usage.get((entry[0], reading), 0.0) >= KANJI_USAGE_MINIMUM

                affixes = [entry for entry in pool if entry[2] == "affix"][:overflow_max_rows]
                others = sorted(
                    (entry for entry in pool if entry[2] != "affix" and is_eligible(entry)),
                    key=overflow_order,  # 安定な並べ替え(同じ順位なら元の順)
                )[: max(0, overflow_max_rows - len(affixes))]
                kept = sorted(affixes + others, key=overflow_order)
            else:
                kept = pool[:overflow_max_rows]

            for rank, (candidate, candidate_sources, _) in enumerate(kept):
                bits = 0
                for source in candidate_sources:
                    if source not in SOURCE_BITS:
                        raise SystemExit(f"unknown candidate source {source!r} for overflow {reading}/{candidate}")
                    bits |= SOURCE_BITS[source]
                overflow_rows.append((reading, rank, candidate, bits))
        if overflow_rows:
            conn.executemany(
                "INSERT INTO dictionary_overflow(reading, rank, candidate, sources) VALUES (?, ?, ?, ?)",
                overflow_rows,
            )
        print(f"overflow_rows={len(overflow_rows)}")

        inflection_rows: List[Tuple[str, str, str]] = []
        for reading, candidate_map in inflections.items():
            # dictionary_entries の候補に加え、追加語彙(InitialAjout)の候補も活用クラス
            # 保持を許可する。これにより追加語彙のサ変名詞も基本する形が生成できる。
            allowed_candidates = set(dictionary_candidate_set.get(reading, set()))
            allowed_candidates |= inflection_extra_vocab.get(reading, set())
            if not allowed_candidates:
                continue

            for candidate, inflection_class in candidate_map.items():
                if candidate not in allowed_candidates:
                    continue
                inflection_rows.append((reading, candidate, inflection_class))

        if inflection_rows:
            conn.executemany(
                "INSERT INTO inflection_classes(reading, candidate, inflection_class) VALUES (?, ?, ?)",
                inflection_rows,
            )

        # 人名区分(姓/名)。dictionary_entries に載る候補のみ保持(2845)
        person_rows: List[Tuple[str, str, str]] = []
        for reading, candidate_map in person_names.items():
            allowed_candidates = dictionary_candidate_set.get(reading)
            if not allowed_candidates:
                continue
            for candidate, kind in candidate_map.items():
                if candidate in allowed_candidates:
                    person_rows.append((reading, candidate, kind))
        # 手で補った人名(references/person_names_add.json)は dictionary_entries に無くても入れる。misc.plist で登録した語
        # (佳子(かこ)、悠仁(ひさひと))は実行時に足されるので sqlite には載らず、上の絞り込みで人名の印が落ちていた(3831)
        seen_persons = {(reading, candidate) for reading, candidate, _ in person_rows}
        for reading, candidate_map in person_names_add.items():
            for candidate, kind in candidate_map.items():
                if (reading, candidate) not in seen_persons:
                    person_rows.append((reading, candidate, kind))
        if person_rows:
            conn.executemany(
                "INSERT INTO person_names(reading, candidate, kind) VALUES (?, ?, ?)",
                person_rows,
            )

        # 地名区分(国/一般)。dictionary_entries に載る候補のみ保持(3633)。LM があるときは LM 収録の表層に絞る
        # (210,026 行 11MB → 約 22,000 行。レア地名は収穫底値で格子に立たないので判定に要らない)
        lm_surfaces = set(word_lm.get("unigram", {}).keys()) if word_lm else None
        place_rows: List[Tuple[str, str, str]] = []
        for reading, candidate_map in place_names.items():
            allowed_candidates = dictionary_candidate_set.get(reading)
            if not allowed_candidates:
                continue
            for candidate, kind in candidate_map.items():
                if candidate in allowed_candidates and (lm_surfaces is None or candidate in lm_surfaces):
                    place_rows.append((reading, candidate, kind))
        # 手で補った地名(references/place_names_add.json)は LM に無くても入れる(開南 は Sudachi の地名だが LM に無く、上の絞り込みで
        # 落ちていた。3806)
        seen_places = {(reading, candidate) for reading, candidate, _ in place_rows}
        for reading, candidate_map in place_names_add.items():
            allowed_candidates = dictionary_candidate_set.get(reading) or ()
            for candidate, kind in candidate_map.items():
                if candidate in allowed_candidates and (reading, candidate) not in seen_places:
                    place_rows.append((reading, candidate, kind))
        if place_rows:
            conn.executemany(
                "INSERT INTO place_names(reading, candidate, kind) VALUES (?, ?, ?)",
                place_rows,
            )

        # 語コスト(案A ビタビ用)。dictionary_entries に載る候補のみ保持。
        cost_rows: List[Tuple[str, str, int]] = []
        seen_cost_keys: Set[Tuple[str, str]] = set()
        for reading, candidate_map in costs.items():
            allowed_candidates = dictionary_candidate_set.get(reading)
            if not allowed_candidates:
                continue
            for candidate, cost in candidate_map.items():
                if candidate not in allowed_candidates:
                    continue
                cost_rows.append((reading, candidate, int(cost)))
                seen_cost_keys.add((reading, candidate))

        # 追加語彙(vin/it/ryukyu/personnalités 等)で Sudachi コストを持たない候補は、
        # ここまでで word_costs に載らず連文節(multiClause)のラティスに現れない
        # (=単文節では出るが「〜の解像度が」型の合成には参加できず 2ノード分割に負ける)。
        # 既定コストを付与して連文節でも 1 ノードとして戦えるようにする。
        # ただし読み 3 文字以下のレア固有名(喜多代/辰斗 型)は 2 ノード分割を破って
        # 一般句を潰す hijack を再発させやすいため、あえて非常に弱いコストにする。
        for reading, candidate_set in dictionary_candidate_set.items():
            default_cost = (
                DEFAULT_SUPPLEMENTAL_VOCAB_COST
                if len(reading) >= 4
                else DEFAULT_SUPPLEMENTAL_VOCAB_COST_SHORT
            )
            for candidate in candidate_set:
                if (reading, candidate) in seen_cost_keys or (reading, candidate) in trailing_pairs:
                    continue
                cost_rows.append((reading, candidate, default_cost))
                seen_cost_keys.add((reading, candidate))

        # 後置き語彙(病名 médicaux)は、同じ読みに先行語彙の語があればそのどれよりも 1 だけ弱くする。
        # 既定 7500 のままだと 抗菌性(11850)/水溶性(10874) より強くなり、拘禁性/水様性 が先頭に出た
        cost_of = {(r, c): cost for r, c, cost in cost_rows}
        for reading, candidate in sorted(trailing_pairs):
            if (reading, candidate) in seen_cost_keys:
                continue
            default_cost = (
                DEFAULT_SUPPLEMENTAL_VOCAB_COST
                if len(reading) >= 4
                else DEFAULT_SUPPLEMENTAL_VOCAB_COST_SHORT
            )
            rival_costs = [
                cost_of[(reading, other)]
                for other in dictionary_candidate_set.get(reading, set())
                if (reading, other) not in trailing_pairs and (reading, other) in cost_of
            ]
            cost = max([default_cost] + [c + 1 for c in rival_costs])
            cost_rows.append((reading, candidate, cost))
            seen_cost_keys.add((reading, candidate))

        cost_by_key: Dict[Tuple[str, str], int] = {(r, c): cost for r, c, cost in cost_rows}
        conn.executemany(
            "INSERT INTO dictionary_entries(reading, rank, candidate, sources, cost) VALUES (?, ?, ?, ?, ?)",
            [
                (reading, rank, candidate, bits, cost_by_key.get((reading, candidate)))
                for reading, rank, candidate, bits in dictionary_rows
            ],
        )

        if cost_rows:
            # 表層ごとの全読み最安 word_cost。読み跨ぎコスト借用の遮断
            # (表層キーの LM unigram が主読みの実績なのに、レア読みの同表層が
            # タダ乗りして浮上する: 充て(みて)←あて、田中(でんちゅう)←たなか 等)
            # に使う。エンジン側は「この読みの word_cost が min_cost より大きく
            # 乖離していたら unigram を信用しない」で判定する。
            min_cost_by_candidate: Dict[str, int] = {}
            for _, candidate, cost in cost_rows:
                current = min_cost_by_candidate.get(candidate)
                if current is None or cost < current:
                    min_cost_by_candidate[candidate] = cost
            conn.executemany(
                "INSERT INTO candidate_min_word_costs(candidate, min_cost) VALUES (?, ?)",
                sorted(min_cost_by_candidate.items()),
            )

        # 単語 n-gram LM(案1・連文節)
        if word_lm:
            unigram = word_lm.get("unigram", {})
            bigram = word_lm.get("bigram", {})
            params = word_lm.get("params", {})
            conn.executemany(
                "INSERT OR REPLACE INTO word_lm_unigram(surface, cost) VALUES (?, ?)",
                [(s, int(c)) for s, c in unigram.items()],
            )
            bigram_rows = []
            for key, c in bigram.items():
                prev, _, cur = key.partition("\t")
                if prev and cur:
                    bigram_rows.append((prev, cur, int(c)))
            conn.executemany(
                "INSERT OR REPLACE INTO word_lm_bigram(prev, cur, cost) VALUES (?, ?, ?)",
                bigram_rows,
            )
            for k in ("oovCost", "backoffPenalty", "scale"):
                if k in params:
                    conn.execute(
                        "INSERT OR REPLACE INTO word_lm_params(key, value) VALUES (?, ?)",
                        (k, int(params[k])),
                    )
            print(f"word_lm: unigram={len(unigram)} bigram={len(bigram_rows)}")

        conn.commit()

        print(f"wrote sqlite: {output_path}")
        print(f"readings={len(vocab)}")
        print(f"dictionary_rows={len(dictionary_rows)}")
        print(f"sourced_rows={sum(1 for row in dictionary_rows if row[3])}")
        print(f"inflection_rows={len(inflection_rows)}")
    finally:
        conn.close()


def main() -> int:
    args = parse_args()

    vocab_paths = [Path(path) for path in args.vocab_json]
    source_paths = [Path(path) for path in args.sources_json]
    inflection_paths = [Path(path) for path in args.inflections_json]
    extra_vocab_paths = [Path(path) for path in args.inflection_extra_vocab_json]
    cost_paths = [Path(path) for path in args.costs_json]
    person_name_paths = [Path(path) for path in args.person_names_json]
    place_name_paths = [Path(path) for path in args.place_names_json]

    for path in vocab_paths + source_paths + inflection_paths + extra_vocab_paths + cost_paths + person_name_paths + place_name_paths:
        if not path.exists():
            raise FileNotFoundError(path)

    vocab = merge_vocab(vocab_paths)
    trailing_paths = [Path(path) for path in args.trailing_vocab_json]
    trailing_pairs: Set[Tuple[str, str]] = set()
    if trailing_paths:
        leading = {reading: set(candidates) for reading, candidates in vocab.items()}
        vocab = merge_vocab(vocab_paths + trailing_paths)
        for reading, candidates in merge_vocab(trailing_paths).items():
            for candidate in candidates:
                if candidate not in leading.get(reading, set()):
                    trailing_pairs.add((reading, candidate))
    sources = merge_sources(source_paths)
    # 補助語彙(plist)の候補は作者が選んだ表記なので、Sudachi 側のタグに依らず正規化モードでも出す(2897)。
    # うお座 は Sudachi では 魚座 の surface 異表記(surface タグのみ)で、normalise モードでは候補から消えていた
    for path in args.normalized_vocab_json:
        for reading, candidates in merge_vocab([Path(path)]).items():
            candidate_map = sources.setdefault(reading, {})
            for candidate in candidates:
                candidate_map.setdefault(candidate, set()).update({"normalized", "surface"})
    inflections = merge_inflections(inflection_paths)
    costs = merge_costs(cost_paths)
    # 形が inflections(reading->candidate->str)と同じなので merge_inflections を流用
    person_names = merge_inflections(person_name_paths)
    place_names = merge_inflections(place_name_paths)
    place_names_add = merge_inflections([Path(path) for path in args.place_names_add_json])
    person_names_add = merge_inflections([Path(path) for path in args.person_names_add_json])

    word_lm = None
    if args.word_lm_json:
        lm_path = Path(args.word_lm_json)
        if not lm_path.exists():
            raise FileNotFoundError(lm_path)
        word_lm = load_json(lm_path)
    extra_vocab = {
        reading: set(candidates)
        for reading, candidates in merge_vocab(extra_vocab_paths).items()
    }

    kanji_on_readings: Dict[str, List[str]] = {}
    kanji_level1: Set[str] = set()
    if args.kanji_readings_index:
        kanji_index_path = Path(args.kanji_readings_index)
        if not kanji_index_path.exists():
            raise FileNotFoundError(kanji_index_path)
        kanji_on_readings, kanji_level1 = load_kanji_on_readings(kanji_index_path)

    overflow: Dict[str, List[Tuple[str, List[str], str]]] = {}
    if args.overflow_json:
        overflow_path = Path(args.overflow_json)
        if not overflow_path.exists():
            raise FileNotFoundError(overflow_path)
        raw_overflow = load_json(overflow_path)
        if not isinstance(raw_overflow, dict):
            raise ValueError(f"{overflow_path} must be an object")
        for reading, raw_entries in raw_overflow.items():
            entries: List[Tuple[str, List[str], str]] = []
            for raw_entry in raw_entries:
                candidate, candidate_sources, mark = raw_entry
                if isinstance(candidate, str) and candidate.strip():
                    entries.append((candidate.strip(), [s for s in candidate_sources if isinstance(s, str)], str(mark)))
            if entries:
                overflow[reading] = entries

    build_sqlite(
        output_path=Path(args.output),
        vocab=vocab,
        sources=sources,
        inflections=inflections,
        inflection_extra_vocab=extra_vocab,
        costs=costs,
        word_lm=word_lm,
        person_names=person_names,
        place_names=place_names,
        place_names_add=place_names_add,
        person_names_add=person_names_add,
        trailing_pairs=trailing_pairs,
        overflow=overflow,
        overflow_max_rows=max(0, args.overflow_max_rows),
        kanji_on_readings=kanji_on_readings,
        kanji_level1=kanji_level1,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
