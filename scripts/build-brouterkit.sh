#!/bin/bash
# 端末内の経路探索（BRouter を J2ObjC で変換）を xcframework にする。
#
# 入力: Vendor/brouter/upstream（BRouter の必要部分・未変更）、patches、bridge、shim
#       .tools/j2objc（J2ObjC。scripts/setup-j2objc.sh で用意）
# 出力: Packages/BRouterKit/Artifacts/{BRouterKitC,JRE}.xcframework（Git 管理外）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
J2OBJC="$ROOT/.tools/j2objc"
OUT="$ROOT/Packages/BRouterKit/Artifacts"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
[ -x "$J2OBJC/j2objc" ] || { echo "J2ObjC がありません。scripts/setup-j2objc.sh を実行してください" >&2; exit 1; }
export JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home -v 21 2>/dev/null || echo /opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home)}"
export PATH="$JAVA_HOME/bin:$PATH"
IOS_MIN=18.0
MAC_MIN=15.0

echo "== 1. BRouter のソースを用意してパッチを当てる"
cp -R "$ROOT/Vendor/brouter/upstream" "$WORK/src"
(cd "$WORK/src" && patch -s -p1 < "$ROOT/Vendor/brouter/patches/watashi-j2objc.patch")
SP="$ROOT/Vendor/brouter/bridge"
for m in brouter-codec brouter-mapaccess brouter-expressions brouter-core brouter-util; do SP="$SP:$WORK/src/$m/src/main/java"; done

echo "== 2. Java → Objective-C に変換"
"$J2OBJC/j2objc" -d "$WORK/objc" -classpath "$J2OBJC/lib/j2objc_annotations.jar" -sourcepath "$SP" \
  --build-closure -q "$ROOT/Vendor/brouter/bridge/watashi/WatashiRouter.java"
cp "$ROOT/Vendor/brouter/shim/BRouterKit.m" "$ROOT/Vendor/brouter/shim/BRouterKit.h" "$WORK/objc/"
echo "   変換したクラス: $(find "$WORK/objc" -name '*.m' | wc -l | tr -d ' ')"

build_slice() { # name sdk target
  local name=$1 sdk=$2 target=$3 dir="$WORK/build/$1"
  mkdir -p "$dir/obj"
  local sysroot; sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
  find "$WORK/objc" -name '*.m' | while read -r f; do
    o="$dir/obj/$(echo "${f#"$WORK/objc/"}" | tr '/' '_').o"
    echo "$f $o"
  done | xargs -P 8 -n 2 sh -c 'xcrun clang -c -x objective-c -std=c17 -fobjc-weak -O2 \
      -target '"$target"' -isysroot '"$sysroot"' -I "'"$J2OBJC/include"'" -I "'"$WORK/objc"'" \
      -Wno-nullability-completeness -w "$0" -o "$1"'
  libtool -static -o "$dir/libBRouterKitC.a" "$dir"/obj/*.o 2>/dev/null
  mkdir -p "$dir/Headers"
  cp "$ROOT/Vendor/brouter/shim/BRouterKit.h" "$ROOT/Vendor/brouter/shim/module.modulemap" "$dir/Headers/"
  echo "   $name: $(du -h "$dir/libBRouterKitC.a" | cut -f1)"
}

echo "== 3. コンパイル（iPhone / シミュレータ / Mac）"
build_slice ios iphoneos "arm64-apple-ios$IOS_MIN"
build_slice ios-sim iphonesimulator "arm64-apple-ios$IOS_MIN-simulator"
build_slice macos macosx "arm64-apple-macos$MAC_MIN"

echo "== 4. xcframework を作成"
rm -rf "$OUT/BRouterKitC.xcframework" && mkdir -p "$OUT"
xcodebuild -create-xcframework -output "$OUT/BRouterKitC.xcframework" \
  -library "$WORK/build/ios/libBRouterKitC.a" -headers "$WORK/build/ios/Headers" \
  -library "$WORK/build/ios-sim/libBRouterKitC.a" -headers "$WORK/build/ios-sim/Headers" \
  -library "$WORK/build/macos/libBRouterKitC.a" -headers "$WORK/build/macos/Headers" >/dev/null
# J2ObjC の Java 実行環境
rm -rf "$OUT/JRE.xcframework"
rsync -a "$J2OBJC/frameworks/JRE.xcframework/" "$OUT/JRE.xcframework/"
echo "== 完了: $OUT"
