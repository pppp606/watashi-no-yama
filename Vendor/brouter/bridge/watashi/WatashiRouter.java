package watashi;

import java.io.File;
import java.util.ArrayList;
import java.util.List;

import btools.mapaccess.NodesCache;
import btools.mapaccess.OsmLink;
import btools.mapaccess.OsmNode;
import btools.mapaccess.OsmTransferNode;
import btools.router.OsmPathElement;
import btools.router.ProfileCache;
import btools.router.FormatJson;
import btools.router.OsmNodeNamed;
import btools.router.OsmTrack;
import btools.router.RoutingContext;
import btools.router.RoutingEngine;

/**
 * 私の山から BRouter を呼ぶ最小の入口（iOS では J2ObjC で変換して使う）。
 * 結果は BRouter 公開サーバーの format=geojson と同じ GeoJSON。失敗時は "ERROR " で始まる文字列。
 * 同時に一つだけ呼ぶこと（メモリ解放の記録がスレッド間で共有されるため）。
 */
public final class WatashiRouter {
  private WatashiRouter() {}

  /** 直前の route() で求めた、経路上の分岐から延びる道（JSON 配列）。route() と同じロックの中で呼ぶこと */
  private static String lastNetwork = "[]";

  public static synchronized String lastNetwork() {
    return lastNetwork;
  }

  /** lonlats は "lon,lat|lon,lat|..."（公開サーバーの lonlats と同じ形式） */
  public static synchronized String route(String segmentDir, String profileDir, String profileName,
                                          String lonlats, long maxRunningTimeMillis) {
    OsmLink.watashiBeginTracking();
    lastNetwork = "[]";
    try {
      System.setProperty("profileBaseDir", profileDir);
      RoutingContext rc = new RoutingContext();
      rc.localFunction = profileName;
      List<OsmNodeNamed> wps = new ArrayList<>();
      String[] pts = lonlats.split("\\|");
      for (int i = 0; i < pts.length; i++) {
        String[] c = pts[i].split(",");
        if (c.length != 2) return "ERROR invalid lonlats";
        OsmNodeNamed n = new OsmNodeNamed();
        n.name = i == 0 ? "from" : (i == pts.length - 1 ? "to" : "via" + i);
        n.ilon = (int) ((Double.parseDouble(c[0]) + 180.) * 1000000. + 0.5);
        n.ilat = (int) ((Double.parseDouble(c[1]) + 90.) * 1000000. + 0.5);
        wps.add(n);
      }
      if (wps.size() < 2) return "ERROR need at least 2 points";
      RoutingEngine re = new RoutingEngine(null, null, new File(segmentDir), wps, rc,
          RoutingEngine.BROUTER_ENGINEMODE_ROUTING);
      re.quite = true;
      re.doRun(maxRunningTimeMillis);
      OsmTrack t = re.getFoundTrack();
      if (t == null || t.nodes.isEmpty()) {
        // 地図データが無い範囲では、エラーにならず空の経路が返ることがある
        String e = re.getErrorMessage();
        return "ERROR " + (e == null ? "no track found (map data missing?)" : e);
      }
      String json = new FormatJson(rc).format(t);
      try {
        lastNetwork = network(new File(segmentDir), rc, t);
      } catch (Throwable e) {
        lastNetwork = "[]"; // 分岐の抽出に失敗しても経路は返す
        if (System.getProperty("watashiDebug") != null) e.printStackTrace();
      }
      return json;
    } catch (Throwable e) {
      return "ERROR " + e;
    } finally {
      OsmLink.watashiReleaseTracked();
    }
  }

  /**
   * 経路が通る地図上の節点のうち、3本以上の道が集まるもの（分岐）について、そこから延びる各道を
   * 約 maxLength メートル（途中に分岐のない区間だけ）たどった折れ線にする。
   * 形式：[{"tags":"highway=path ...","c":[[lon,lat],...]}, ...]。経路そのものの道も含む（Swift 側で除く）
   */
  static String network(File segmentDir, RoutingContext rc, OsmTrack t) {
    // 探索の終わりにプロファイル（道の属性の読み方）が解放されるので、読み直す（キャッシュ済みで軽い）
    ProfileCache.parseProfile(rc);
    NodesCache nc = new NodesCache(segmentDir, rc.expctxWay, rc.forceSecondaryData, rc.memoryclass * 1024L * 1024L, null, true);
    try {
      StringBuilder sb = new StringBuilder(4096).append('[');
      // 地図データは「読み込む前に登録した節点」だけを中身のある節点にするので、先に経路上の点をすべて登録する
      nc.nodesMap.cleanupMode = 0; // 行き止まりの枝道を消さない
      java.util.ArrayList<OsmNode> onTrack = new java.util.ArrayList<>();
      java.util.HashSet<Long> seen = new java.util.HashSet<>();
      for (OsmPathElement pe : t.nodes) {
        OsmNode n = nc.getGraphNode(new OsmNode(pe.getILon(), pe.getILat()));
        if (seen.add(n.getIdFromPos())) onTrack.add(n);
      }
      boolean first = true;
      for (OsmNode n : onTrack) {
        if (!nc.obtainNonHollowNode(n)) continue; // 形状点（節点ではない）
        if (degree(n) < 3) continue;
        for (OsmLink l = n.firstlink; l != null; l = l.getNext(n)) {
          String w = trace(nc, rc, n, l, 80.);
          if (w == null) continue;
          if (!first) sb.append(',');
          first = false;
          sb.append(w);
        }
      }
      return sb.append(']').toString();
    } finally {
      nc.close();
      ProfileCache.releaseProfile(rc);
    }
  }

  private static int degree(OsmNode n) {
    int d = 0;
    for (OsmLink l = n.firstlink; l != null; l = l.getNext(n)) d++;
    return d;
  }

  private static String trace(NodesCache nc, RoutingContext rc, OsmNode start, OsmLink link, double maxLength) {
    String tags = link.descriptionBitmap == null ? "" : rc.expctxWay.getKeyValueDescription(link.isReverse(start), link.descriptionBitmap);
    StringBuilder c = new StringBuilder(256);
    point(c, start.ilon, start.ilat);
    int plon = start.ilon, plat = start.ilat;
    double len = 0;
    OsmNode src = start;
    OsmLink l = link;
    for (int hop = 0; hop < 30; hop++) {
      OsmNode tgt = l.getTarget(src);
      if (tgt == null) break;
      OsmTransferNode tn = l.geometry == null ? null : rc.geometryDecoder.decodeGeometry(l.geometry, src, tgt, l.isReverse(src));
      for (; tn != null; tn = tn.next) {
        len += meters(plon, plat, tn.ilon, tn.ilat);
        plon = tn.ilon;
        plat = tn.ilat;
        c.append(',');
        point(c, plon, plat);
        if (len >= maxLength) return way(tags, c);
      }
      len += meters(plon, plat, tgt.ilon, tgt.ilat);
      plon = tgt.ilon;
      plat = tgt.ilat;
      c.append(',');
      point(c, plon, plat);
      if (len >= maxLength) break;
      // 途中に分岐のない節点（道が2本）だけ先へ進む
      if (!nc.obtainNonHollowNode(tgt) || degree(tgt) != 2) break;
      OsmLink next = null;
      for (OsmLink x = tgt.firstlink; x != null; x = x.getNext(tgt)) if (x != l) next = x;
      if (next == null) break;
      src = tgt;
      l = next;
    }
    return way(tags, c);
  }

  private static String way(String tags, StringBuilder c) {
    return "{\"tags\":\"" + tags.replace("\\", "").replace("\"", "") + "\",\"c\":[" + c + "]}";
  }

  private static void point(StringBuilder sb, int ilon, int ilat) {
    sb.append('[').append((ilon - 180000000) / 1e6).append(',').append((ilat - 90000000) / 1e6).append(']');
  }

  private static double meters(int lon1, int lat1, int lon2, int lat2) {
    double lat = ((lat1 + lat2) / 2. - 90000000.) / 1e6 * Math.PI / 180.;
    double dx = (lon2 - lon1) / 1e6 * 111320. * Math.cos(lat);
    double dy = (lat2 - lat1) / 1e6 * 110574.;
    return Math.sqrt(dx * dx + dy * dy);
  }

  public static void main(String[] args) {
    long t0 = System.currentTimeMillis();
    String r = route(args[0], args[1], args[2], args[3], 0);
    System.err.println("elapsed ms " + (System.currentTimeMillis() - t0));
    System.out.print(r);
    if (args.length > 4 && args[4].equals("network")) System.err.println("network " + lastNetwork());
  }
}
