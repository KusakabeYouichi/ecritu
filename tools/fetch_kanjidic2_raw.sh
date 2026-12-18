#!/usr/bin/env bash
# KANJIDIC2(EDRDG、CC BY-SA 4.0)を tmp/kanjidic2_raw へ取得する。
# 単漢字入力の読みの絞り込みで、訓読みの送り仮名の境目(たか.い)を取るための元データ(4185)。
# Unihan の kJapanese には境目が無い。Unihan と同じく非コミット(tmp/ 配下)。
#
# KANJIDIC2 は版番号を持たず日ごとに更新されるので、取り込んだ時点の実測ハッシュを tools/dictionary_sources.sha256 に記録し、
# 取り直すときは照合する。合わなければ tmp/ には置かない。取り込み直す意図なら --print-hashes の実測で manifest を同じコミットで更新する。
#   使い方: bash tools/fetch_kanjidic2_raw.sh [--force] [--print-hashes]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DEST_DIR="$ROOT_DIR/tmp/kanjidic2_raw"
URL="https://www.edrdg.org/kanjidic/kanjidic2.xml.gz"
MANIFEST_PATH="$ROOT_DIR/tools/dictionary_sources.sha256"
REL_PATH="kanjidic2_raw/kanjidic2.xml"
FORCE=false
PRINT_HASHES=false

while (($# > 0)); do
  case "$1" in
    --force) FORCE=true; shift ;;
    --print-hashes) PRINT_HASHES=true; shift ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "[kanjidic2] Unknown option: $1" >&2; exit 1 ;;
  esac
done

mkdir -p "$DEST_DIR"
if [[ -f "$DEST_DIR/kanjidic2.xml" && "$FORCE" != "true" ]]; then
  echo "[kanjidic2] 既に取得済み: $DEST_DIR (再取得は --force)"
  exit 0
fi

tmp_dir="$(mktemp -d)"
cleanup() { rm -rf "$tmp_dir"; }
trap cleanup EXIT

echo "[kanjidic2] downloading $URL"
curl -fsSL --max-time 300 -o "$tmp_dir/kanjidic2.xml.gz" "$URL"
gunzip -c "$tmp_dir/kanjidic2.xml.gz" > "$tmp_dir/kanjidic2.xml"
actual_hash="$(shasum -a 256 "$tmp_dir/kanjidic2.xml" | cut -d' ' -f1)"

if [[ "$PRINT_HASHES" == "true" ]]; then
  echo "[kanjidic2] 実測ハッシュ(manifest 形式):"
  echo "$actual_hash  $REL_PATH"
  exit 0
fi

expected_hash="$(grep -E "^[0-9a-f]{64}  ${REL_PATH}$" "$MANIFEST_PATH" | cut -d' ' -f1 || true)"
if [[ "$expected_hash" != "$actual_hash" ]]; then
  echo "[kanjidic2][error] 取得したファイルが manifest と一致しません(期待 ${expected_hash:-なし} / 実測 $actual_hash)。tmp/ には置きません。" >&2
  echo "[kanjidic2][error] 取り込み直す意図なら --print-hashes の実測で manifest を更新してください" >&2
  exit 1
fi
mv -f "$tmp_dir/kanjidic2.xml" "$DEST_DIR/"
echo "[kanjidic2] manifest と一致。done: $DEST_DIR/kanjidic2.xml"
