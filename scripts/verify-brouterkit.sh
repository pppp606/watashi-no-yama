#!/bin/bash
# 端末内 BRouter（J2ObjC 変換版）が、未変更の Java 版 BRouter と同じ結果を返すか確認する。
#  1. Vendor/brouter/upstream（パッチなし）を javac でビルドし、日本の実ルートを探索して正解の GeoJSON を作る
#  2. Packages/BRouterKit のテストで、変換版の結果が一文字違わず一致するか比べる
# 地図データ（E135_N35.rd5 約100MB）は .tools/brouter-segments に無ければ brouter.de から取得する
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SEG="${WATASHI_BROUTER_SEGMENTS:-$ROOT/.tools/brouter-segments}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home -v 21 2>/dev/null || echo /opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home)}"
export PATH="$JAVA_HOME/bin:$PATH"

mkdir -p "$SEG"
for f in E135_N35.rd5; do
  [ -s "$SEG/$f" ] || { echo "地図データを取得: $f"; curl -fsS -o "$SEG/$f" "https://brouter.de/brouter/segments4/$f"; }
done

echo "== Java 版（未変更の BRouter）をビルド"
mkdir -p "$WORK/bridge/watashi" "$WORK/classes"
# 入口クラスから、パッチで追加したメソッドの呼び出しだけを除いたもの
grep -vE 'watashiBeginTracking|watashiReleaseTracked' \
  "$ROOT/Vendor/brouter/bridge/watashi/WatashiRouter.java" > "$WORK/bridge/watashi/WatashiRouter.java"
find "$ROOT/Vendor/brouter/upstream" -name '*.java' > "$WORK/srcs.txt"
javac -nowarn -encoding UTF-8 -d "$WORK/classes" @"$WORK/srcs.txt" "$WORK/bridge/watashi/WatashiRouter.java" 2>&1 | grep -v '^注意' || true

echo "== 正解の GeoJSON を作成"
GOLD="$WORK/golden"; mkdir -p "$GOLD"
PROFILES="$ROOT/Packages/BRouterKit/Sources/BRouterKit/Profiles"
while read -r name ll; do
  [ -z "$name" ] && continue
  echo "$ll" > "$GOLD/$name.lonlats"
  java -cp "$WORK/classes" watashi.WatashiRouter "$SEG" "$PROFILES" hiking-mountain "$ll" network > "$GOLD/$name.json" 2>"$GOLD/$name.err"
  sed -n 's/^network //p' "$GOLD/$name.err" > "$GOLD/$name.network"
  echo "   $name: $(grep -m1 track-length "$GOLD/$name.json" | tr -d ' ,') network=$(wc -c < "$GOLD/$name.network" | tr -d " ")B"
done <<'ROUTES'
jinba 139.2087,35.6413|139.1665,35.6521|139.2017,35.6375|139.2190,35.6331|139.2436,35.6251|139.2700,35.6325
takao 139.2700,35.6325|139.2587,35.6289|139.2436,35.6251
tanzawa 139.1633,35.4542|139.1626,35.4744|139.1389,35.4863
ROUTES

echo "== 変換版と比較"
cd "$ROOT/Packages/BRouterKit"
WATASHI_BROUTER_SEGMENTS="$SEG" WATASHI_BROUTER_GOLDEN="$GOLD" swift test --filter matchesJava 2>&1 | grep -E 'passed|failed|一致しない' | tail -3
