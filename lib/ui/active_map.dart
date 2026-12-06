import 'amap_init.dart';
import 'amap_provider.dart';
import 'map_provider.dart';
import 'osm_map_provider.dart';

/// 今使う地図（D-079）：高德のキーが入っていれば高德、なければ OpenStreetMap。
/// 呼ぶ側は WGS84 を渡すだけ（座標の変換は各 Provider の中）。
MapProvider get activeMapProvider => isAmapConfigured ? const AmapMapProvider() : const OsmMapProvider();
