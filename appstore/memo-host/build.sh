#!/bin/bash
# 撮影用の入力欄だけのアプリ(MemoHost.app)をシミュレーター向けに組み立てる。Xcode のプロジェクトは使わない。
# 使い方: appstore/memo-host/build.sh <出力先のフォルダー>   → <出力先>/MemoHost.app
#   入れる: xcrun simctl install <UDID> <出力先>/MemoHost.app
#   開く:   xcrun simctl launch <UDID> local.screenshot.memohost
set -euo pipefail
OUT=${1:?出力先のフォルダーを指定する}
HERE=$(cd "$(dirname "$0")" && pwd)
APP="$OUT/MemoHost.app"
rm -rf "$APP"
mkdir -p "$APP"
xcrun -sdk iphonesimulator swiftc \
  -target "$(uname -m)-apple-ios17.0-simulator" \
  -O "$HERE/main.swift" -o "$APP/MemoHost"
cp "$HERE/Info.plist" "$APP/Info.plist"
codesign --force --sign - "$APP" >/dev/null 2>&1
echo "$APP"
