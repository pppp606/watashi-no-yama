# 端末内 BRouter

[BRouter](https://github.com/abrensch/brouter)（MIT）の経路探索部分を、[J2ObjC](https://github.com/google/j2objc) で Objective-C に変換して iPhone 上で動かす。

| フォルダ | 内容 |
|---|---|
| `upstream/` | BRouter の必要なモジュール（codec, mapaccess, expressions, core, util）の `src/main/java`。**未変更**。commit `ddceb13809a78ed8e0305f6ccf7b9dfa9bef2b68`（2026-12-18） |
| `patches/watashi-j2objc.patch` | J2ObjC（参照カウント）で循環参照が残らないようにする変更。Java 版の動作・結果は変わらない |
| `bridge/watashi/WatashiRouter.java` | アプリから呼ぶ入口。公開サーバーの `format=geojson` と同じ GeoJSON を返す。`lastNetwork()` で、直前の経路上の分岐（3本以上の道が集まる節点）から延びる道を約80mずつ返す（分岐の検出用） |
| `shim/` | Swift から呼ぶ C 関数 `BRouterKitRoute()`（J2ObjC の型を外に出さない） |
| `../j2objc-build-fixes.patch` | 新しい Xcode で J2ObjC をビルドするための警告設定 |

評価ルール（`hiking-mountain.brf`・`lookups.dat`）と LICENSE は `Packages/BRouterKit/Sources/BRouterKit/Profiles/` に同梱。

## パッチの内容

- `OsmLink`：探索中に作ったノード・リンクを記録し、探索後にまとめて相互参照を切る（`watashiBeginTracking` / `watashiReleaseTracked`）。記録は入口クラスが有効にしたときだけ行い、Java 版では何もしない
- `SortedHeap.SortedBin.parent`：J2ObjC の `@Weak`（親のヒープが所有するため）

効果（Mac、陣馬山〜高尾山 20km を繰り返し探索）：パッチ前は1回あたり約5.5MB増加 → パッチ後は約0.1MB（`leaks` で検出されるのはプロセスで1回だけの24KB）。

## 手順

```sh
scripts/setup-j2objc.sh      # J2ObjC をソースからビルド（初回のみ・約10分）
scripts/build-brouterkit.sh  # 変換・コンパイルして Packages/BRouterKit/Artifacts に xcframework を作る（約1分）
scripts/verify-brouterkit.sh # 未変更の Java 版と結果が一文字違わず一致するか確認（地図データ約100MBを取得）
```

## BRouter を更新するとき

1. `upstream/` を新しい版の同じフォルダで置き換え、commit を上の表に記録する
2. `patches/watashi-j2objc.patch` が当たるか確認する（`build-brouterkit.sh` が失敗したら修正）
3. `build-brouterkit.sh` → `verify-brouterkit.sh` を実行する。`hiking-mountain.brf`・`lookups.dat` も新しい版に合わせる（地図データの形式と対応しているため）
