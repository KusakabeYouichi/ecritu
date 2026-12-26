# Third-Party Licenses

The canonical, user-facing notice document bundled with the app is
`third_party/APP_STORE_OPEN_SOURCE_NOTICES.md` (shown in the in-app
license screen). This file is the repository-side index of the same
information. Keep the two in sync.

## SudachiDict (kana-kanji dictionary source)

- Project: https://github.com/WorksApplications/SudachiDict
- Sources used: core + small CSVs under `tmp/sudachi_raw` (not committed)
- License: Apache License, Version 2.0 (`third_party/sudachidict/LICENSE-2.0.txt`)
- Additional notices: `third_party/sudachidict/LEGAL` (includes UniDic BSD terms and NEologd Apache terms)
- The bundled databases are modified, derived works (converted, filtered, merged, re-indexed)

## wordfreq (Latin suggestion frequencies: en / de / it)

- Project: https://github.com/rspeer/wordfreq
- Data license: CC BY-SA 4.0 (code: Apache-2.0). Credit the SUBTLEX authors
  (Marc Brysbaert et al.), OpenSubtitles/OPUS, Wikipedia, Google Books Ngrams
  and the other corpora listed in the wordfreq documentation

## Tatoeba (German display-form restoration)

- https://tatoeba.org/ — CC BY 2.0 FR
  (https://creativecommons.org/licenses/by/2.0/fr/). Used only to restore German
  capitalization and ß spellings in the bundled German list
- Source: https://downloads.tatoeba.org/exports/per_language/deu/deu_sentences.tsv.bz2

## Wiktionary (German display-form fallback)

- https://de.wiktionary.org/ — CC BY-SA 4.0
  (https://creativecommons.org/licenses/by-sa/4.0/). Entry titles only
- Source: https://dumps.wikimedia.org/dewiktionary/latest/dewiktionary-latest-all-titles-in-ns0.gz

## Lexique 3.83 (French suggestion frequencies)

- http://www.lexique.org/ — CC BY-SA 4.0 (license confirmed in the
  distribution README, 2026-08-31). Authors: B. New, C. Pallier

## Unihan Database (kanji radical index)

- https://www.unicode.org/charts/unihan.html — Unicode License
  (https://www.unicode.org/license.txt)

## Japanese Wikipedia (word n-gram language model)

- https://ja.wikipedia.org/ — CC BY-SA 4.0 / GFDL. Bundled tables are
  aggregated frequency statistics only (no article text); to the extent
  they are considered an adaptation they are provided under CC BY-SA 4.0
- Source: Wikimedia database dump of Japanese Wikipedia, jawiki 2026-06-01
  (pages-articles, first part "p1"; newest revision in the file 2026-06-01T09:58Z),
  https://dumps.wikimedia.org/jawiki/ — downloaded 2026-07-02. The file holds
  80,591 pages: 79,122 articles and 1,469 project/category/template pages
  (no talk or user pages)

## Japanese Wikipedia — sake brand names

- Article "日本酒の銘柄一覧" (https://ja.wikipedia.org/wiki/日本酒の銘柄一覧),
  retrieved 2026-10-15 — CC BY-SA 4.0. About 1,700 brand names and their
  readings only (`references/sake.plist`, bundled in ÉcrituSecondVocab.eccs);
  no descriptions or article structure. Readings the article does not give
  were derived mechanically (kana/katakana names) or supplied by the author.
  Credited in-app under "Sake brand names (Japanese Wikipedia)".

## Japanese Wikipedia — gagaku terms

- Articles in the categories "雅楽" and "舞楽"
  (https://ja.wikipedia.org/wiki/Category:雅楽,
  https://ja.wikipedia.org/wiki/Category:舞楽), retrieved 2026-11-09 —
  CC BY-SA 4.0. About 220 terms and their readings only
  (`references/musique.plist`, bundled in ÉcrituSecondVocab.eccs); no
  descriptions or article structure. The twelve pitch names were checked
  against https://www.eastvalley.or.jp/onritsuhyo.html. Terms whose readings
  the articles do not give are left commented out. Credited in-app under
  "Gagaku terms (Japanese Wikipedia)".

## Wikipedia — Japanese ceramics and lacquerware names

- Japanese Wikipedia "経済産業大臣指定伝統的工芸品", "日本の陶磁器産地一覧",
  "日本の漆器" and the articles they link to, and English Wikipedia "List of
  Japanese ceramics sites", retrieved 2026-12-26 — CC BY-SA 4.0. About 260
  names and their readings only (`references/artisanat.plist`, bundled in
  ÉcrituSecondVocab.eccs); no descriptions or article structure. Credited
  in-app under "Japanese ceramics and lacquerware names (Wikipedia)".

## Unicode CLDR (emoji readings)

- https://cldr.unicode.org/ — Unicode License. Japanese emoji annotations,
  reading-normalized (provenance verified against CLDR ja, 2026-08-31)

## Menu icons (Tabler Icons, Lucide)

- Path data for the three initial-settings icons in the container app's
  logo menu is embedded in `App/SVGPathShape.swift`:
  chess-knight from Tabler Icons (https://github.com/tabler/tabler-icons,
  MIT, Copyright (c) 2020-2024 Paweł Kuna); sparkles and shield from Lucide
  (https://lucide.dev/, ISC, Copyright (c) Cole Bemis 2013-2022 / Lucide
  Contributors 2022). Full license texts are in the in-app notices.

## Derived word lists (ShareAlike)

The bundled Latin suggestion lists `LatinSuggestionLexicon_{en,fr,de,it}.txt`
are provided under CC BY-SA 4.0 (several sources are ShareAlike-licensed).
Position taken (2026-09-04): the CC BY-SA files are unencrypted plain data
inside the .ipa and may be extracted and redistributed under CC BY-SA 4.0;
the app's sale terms impose no additional restriction on them (CC BY-SA
4.0 §2(a)(5)(B)). Stated in the in-app notices.

SUBTLEX (one of wordfreq's inputs) is distributed for research use by its
authors; wordfreq redistributes the derived frequencies under CC BY-SA 4.0
and we bundle only word forms with wordfreq's ordinal ranks (no SUBTLEX
counts). Determination (2026-09-04): use is covered by wordfreq's license;
the SUBTLEX authors are credited as wordfreq requires.

Profanity/slur filtering: `tools/latin_suggestion_blocklist.txt` removes a
small set of words from the *suggestion* lists only (2026-09-04).

Vocabulary plists under `references/` (vin / vin-acronyme / ryukyu / it /
personnalités / drapeaux / monnaies / sacoche / misc / suppr / poubelle)
are the author's original compilations (the exceptions are sake.plist,
artisanat.plist and the gagaku section of musique.plist; see their sections above), not imports from external
dictionaries (confirmed 2026-08-31; drapeaux readings re-confirmed
2026-09-04). `LatinSuggestionSupplemental.txt` is generated from those
files (tools/build_latin_suggestion_supplemental.swift).

`references/bushu.plist` (radical position table used by the kanji picker)
was compiled from general knowledge, not imported from KANJIDIC2/RADKFILE
or any other database (confirmed 2026-09-04): the radical names are the
customary Japanese names in public use, the position classes (偏/旁/冠/
脚/垂/繞/構/独立) follow from the glyph shapes and were checked entry by
entry by the author, and the stroke counts are facts. Only the Kangxi
radical numbers are cross-checked against Unihan kRSKangxi (Unicode
License, bundled).

Flag names shown on long-press are generated at runtime from Foundation's
`Locale(identifier: "fr_FR")` region names (no bundled table; 2026-09-04).

## Mozc (Google Japanese Input) — kaomoji dictionary

- https://github.com/google/mozc — BSD 3-Clause, Copyright 2010-2018 Google Inc.
- About 440 emoticons with readings (categories SMILE/SADNESS/SWEAT/DISPLEASURE/
  OTHER mapped to this app's 17 categories) are taken from Mozc's emoticon
  dictionary; `third_party/mozc/MOZC-LICENSE` is bundled and shown in-app.
- The panel holds about 1,450 emoticons in total (1,454 as of 3724, 2026-11-08;
  748 as of 3678): those that also appear in public kaomoji collection sites
  (kaomojis.jp, kaomoji.tokyo) or in Mozc, plus about 190 sparkle/heart
  emoticons entered or adjusted by hand by the developer in 3724 (the new
  Étincelles category and Amour, hand-sorted from the most popular;
  tools/import_kaomoji_lists.py from tmp/kaomoji_kirakira.txt and
  tmp/kaomoji_heart.txt). The strings are widely
  circulated character sequences; readings and category assignments were
  authored for this app (2026-09-04, tools/build_kaomoji_catalog.py from
  tmp/kaomoji_merged.json). An earlier build had used readings/categories
  scraped from a third-party keyboard's website; those were removed and
  re-authored, and the emoticons found only in that keyboard's list were
  removed in 3678.

## pokemon-ime-dic — Pokémon species names

- https://github.com/Umichang/pokemon-ime-dic — MIT License, Copyright (c) 2020 Kai Kuchiki.
- 888 entries (reading + name, up to Pokédex No. 890) are converted into
  `references/poké.plist` (2026-10-13) and loaded as supplementary vocabulary
  (SecondVocab: does not outrank general words that share a reading).
- The MIT license text is included in `APP_STORE_OPEN_SOURCE_NOTICES.md`
  (shown in-app). Pokémon and the names of the Pokémon are trademarks of
  Nintendo, Creatures Inc. and GAME FREAK inc.
- 130 further names (8th-generation No. 893-905 and the 9th generation, up to
  No. 1025) come from PokéAPI (https://github.com/PokeAPI/pokeapi, BSD 3-Clause,
  Copyright (c) 2013-2023 Paul Hallett and PokéAPI contributors; species names
  `ja-Hrkt`). Its license text is also included in `APP_STORE_OPEN_SOURCE_NOTICES.md`.

## Unicode License text

`third_party/unicode/UNICODE-LICENSE.txt` (Unicode License v3) is bundled
and shown in the in-app license screen, as required for the Unihan and
CLDR derived data.

Re-verify upstream LICENSE/notice documents before each release.
