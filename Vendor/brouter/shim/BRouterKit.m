// J2ObjC の既定（手動の参照カウント）でコンパイルする。戻り値は autorelease 済み。
#import "BRouterKit.h"
#include "watashi/WatashiRouter.h"

NSString *BRouterKitRoute(NSString *segmentDir, NSString *profileDir, NSString *profileName,
                          NSString *lonlats, int64_t maxRunningTimeMillis) {
  NSString *r = WatashiWatashiRouter_routeWithNSString_withNSString_withNSString_withNSString_withLong_(
      segmentDir, profileDir, profileName, lonlats, maxRunningTimeMillis);
  return r ?: @"ERROR no result";
}

NSString *BRouterKitLastNetwork(void) {
  NSString *r = WatashiWatashiRouter_lastNetwork();
  return r ?: @"[]";
}
