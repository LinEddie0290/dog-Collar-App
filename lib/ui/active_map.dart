import 'amap_init.dart';
import 'amap_provider.dart';
import 'map_provider.dart';
import 'osm_map_provider.dart';
import 'tianditu_config.dart';

/// 今使う地図（D-079・D-082）：高德のキーがあれば高德、天地図のキーがあれば天地図、どちらもなければ OpenStreetMap。
/// 呼ぶ側は WGS84 を渡すだけ（座標の変換は各 Provider の中）。
MapProvider get activeMapProvider => isAmapConfigured
    ? const AmapMapProvider()
    : isTiandituConfigured
        ? OsmMapProvider(source: TileSource.tianditu(tiandituKey, reviewNo: tiandituReviewNo))
        : const OsmMapProvider();
