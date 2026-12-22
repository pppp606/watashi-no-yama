// 私の山: 端末内の BRouter（J2ObjC で変換）を Swift から呼ぶための窓口。J2ObjC の型は外に出さない。
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 経路を探索し、BRouter 公開サーバーの format=geojson と同じ GeoJSON を返す。
/// 失敗時は "ERROR " で始まる文字列を返す。同時に一つだけ呼ぶこと（内部で直列化している）。
/// @param lonlats "lon,lat|lon,lat|..."
FOUNDATION_EXPORT NSString *BRouterKitRoute(NSString *segmentDir, NSString *profileDir, NSString *profileName,
                                            NSString *lonlats, int64_t maxRunningTimeMillis);

/// 直前の BRouterKitRoute で求めた、経路上の分岐から延びる道（JSON 配列）。BRouterKitRoute と同じロックの中で呼ぶこと。
/// 形式：[{"tags":"highway=path ...","c":[[lon,lat],...]}, ...]
FOUNDATION_EXPORT NSString *BRouterKitLastNetwork(void);

NS_ASSUME_NONNULL_END
