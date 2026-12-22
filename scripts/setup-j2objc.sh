#!/bin/bash
# J2ObjC（Java → Objective-C 変換）を用意する。配布済みのバイナリが無いためソースからビルドする（10分程度）。
# 必要なもの: Xcode、JDK 21（brew install openjdk@21）、Maven（brew install maven）
# 出力: .tools/j2objc（Git 管理外）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
COMMIT="e8dcaceb23d5dc74f74d7c204b9a444942cbb801"   # 動作確認した版
DEST="$ROOT/.tools/j2objc"
SRC="$ROOT/.tools/j2objc-src"
export JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home -v 21 2>/dev/null || echo /opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home)}"
export PATH="$JAVA_HOME/bin:$PATH"
# このアプリで必要な分だけ（Mac・iPhone・Apple Silicon のシミュレータ）
export J2OBJC_ARCHS="macosx64 iphone64 simulator64"

command -v mvn >/dev/null || { echo "Maven がありません（brew install maven）" >&2; exit 1; }
[ -x "$JAVA_HOME/bin/javac" ] || { echo "JDK 21 がありません（brew install openjdk@21）" >&2; exit 1; }

if [ ! -d "$SRC/.git" ]; then
  git clone https://github.com/google/j2objc.git "$SRC"
fi
cd "$SRC"
git fetch -q origin "$COMMIT" 2>/dev/null || true
git checkout -q "$COMMIT"
git checkout -q -- make/common.mk
# 新しい Xcode では警告がエラーになるため、2種類の警告を緩める
patch -s -p1 < "$ROOT/Vendor/j2objc-build-fixes.patch"
# 並列ビルドで失敗することがあるため、翻訳器は直列で、JRE は並列でビルドする
make translator_dist
make -j8 jre_emul_dist
rm -rf "$DEST" && mkdir -p "$DEST"
rsync -a dist/ "$DEST/"
echo "$COMMIT" > "$DEST/SOURCE_COMMIT"
echo "== 完了: $DEST"
