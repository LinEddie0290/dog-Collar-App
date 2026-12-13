import 'dart:io' show Platform;

import 'package:collar_geo/collar_geo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'map_provider.dart';

/// 地図の画像（タイル）の取り先。どれも WGS84 そのまま（GPS の座標をずらさない）。
class TileSource {
  const TileSource({
    required this.id,
    required this.layers,
    required this.attribution,
    this.maxNativeZoom = 19,
    this.subdomains = const <String>[],
  });

  final String id;

  /// 下から順に重ねる（天地図は 底図 → 文字）。
  final List<String> layers;
  final String attribution;
  final int maxNativeZoom;
  final List<String> subdomains;

  /// OpenStreetMap 公式（キーなし）。中国本土では openstreetmap.org が見られない（2022-10 から）。試験・海外向け。
  static const TileSource osm = TileSource(
    id: 'osm',
    layers: <String>['https://tile.openstreetmap.org/{z}/{x}/{y}.png'],
    attribution: '© OpenStreetMap',
  );

  /// 天地図（D-082）：WMTS の球面メルカトル（_w）。底図 vec ＋ 中国語の文字 cva。座標は CGCS2000（≒WGS84）。
  static TileSource tianditu(String key, {String reviewNo = ''}) => TileSource(
        id: 'tianditu',
        layers: <String>[_tdt('vec', key), _tdt('cva', key)],
        attribution: reviewNo.isEmpty ? '© 天地图' : '© 天地图　审图号：$reviewNo',
        maxNativeZoom: 18,
        subdomains: const <String>['0', '1', '2', '3', '4', '5', '6', '7'],
      );

  static String _tdt(String layer, String key) => 'https://t{s}.tianditu.gov.cn/${layer}_w/wmts?SERVICE=WMTS'
      '&REQUEST=GetTile&VERSION=1.0.0&LAYER=$layer&STYLE=default&TILEMATRIXSET=w&FORMAT=tiles'
      '&TILEMATRIX={z}&TILEROW={y}&TILECOL={x}&tk=$key';
}

/// flutter_map を使った [MapProvider]（D-079・D-082）。Android と iPhone で同じコード。
///
/// 地図の画像は [source]（天地図か OpenStreetMap）。どちらも GPS と同じ WGS84 なので、
/// 高德のような GCJ-02 への変換はしない（座標をそのまま使う）。
/// 中国で一般向けに出すときは審図号のある地図（天地図など）にする（2024-05 の自然資源部・工信部の通知）。
class OsmMapProvider implements MapProvider {
  const OsmMapProvider({this.source = TileSource.osm});

  final TileSource source;

  /// テスト（flutter test）ではネットにつながないので地図の画像は読まない。
  static final bool _loadTiles = !Platform.environment.containsKey('FLUTTER_TEST');

  static const String userAgentPackage = 'com.chenzhiyuan.collarApp';
  static const Color _blue = Color(0xFF0A93BE);

  @override
  String get name => source.id;

  static LatLng _ll(GeoPoint p) => LatLng(p.lat, p.lng);

  @override
  Widget buildMapView({
    required GeoPoint initialCenter,
    GeoPoint? dogPosition,
    bool dogPositionIsStale = false,
    GeofenceConfig? fence,
    ValueChanged<GeoPoint>? onLongPress,
    List<GeoPoint> route = const <GeoPoint>[],
    double zoom = 16,
    GeoPoint? myPosition,
    Object? cameraKey,
  }) {
    return KeyedSubtree(key: ValueKey<Object?>(cameraKey), child: FlutterMap(
      key: const ValueKey<String>('osm-map'),
      options: MapOptions(
        initialCenter: _ll(initialCenter),
        initialZoom: zoom,
        minZoom: 3,
        maxZoom: 19,
        onLongPress: onLongPress == null
            ? null
            : (TapPosition _, LatLng p) => onLongPress(GeoPoint(p.latitude, p.longitude)),
      ),
      children: <Widget>[
        if (_loadTiles)
          for (final String url in source.layers)
            TileLayer(
              urlTemplate: url,
              subdomains: source.subdomains,
              userAgentPackageName: userAgentPackage,
              maxNativeZoom: source.maxNativeZoom,
              maxZoom: 19,
              // 読めなかったタイルは、画面の外に出たら捨てて、次に見えたとき読み直す（標準は捨てない＝一度白いとずっと白い）。
              evictErrorTileStrategy: EvictErrorTileStrategy.notVisibleRespectMargin,
            ),
        if (fence != null)
          CircleLayer(circles: <CircleMarker>[
            CircleMarker(
              point: _ll(fence.center),
              radius: fence.radiusM,
              useRadiusInMeter: true,
              color: const Color(0x260A93BE),
              borderColor: _blue,
              borderStrokeWidth: 2,
            ),
          ]),
        if (route.length >= 2)
          PolylineLayer(polylines: <Polyline>[
            Polyline(points: <LatLng>[for (final GeoPoint p in route) _ll(p)], strokeWidth: 5, color: _blue),
          ]),
        if (route.isNotEmpty)
          MarkerLayer(markers: <Marker>[
            Marker(point: _ll(route.first), width: 14, height: 14, child: const _Dot(color: Color(0xFF1FB57F))),
            Marker(point: _ll(route.last), width: 14, height: 14, child: const _Dot(color: Color(0xFFFF9A3C))),
          ]),
        if (myPosition != null)
          MarkerLayer(markers: <Marker>[
            Marker(point: _ll(myPosition), width: 24, height: 24, child: const _MyDot()),
          ]),
        if (dogPosition != null)
          MarkerLayer(markers: <Marker>[
            Marker(
              point: _ll(dogPosition),
              width: 36,
              height: 36,
              child: Opacity(
                opacity: dogPositionIsStale ? 0.55 : 1.0,
                child: Container(
                  decoration: BoxDecoration(
                    color: _blue,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                  child: const Icon(Icons.pets, color: Colors.white, size: 18),
                ),
              ),
            ),
          ]),
        // 出どころ（OSM の決まり）・審図号（中国の決まり：地図の左下）を地図の上に出す
        Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: DecoratedBox(
              decoration: const BoxDecoration(color: Color(0xB3FFFFFF)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                child: Text(source.attribution, style: const TextStyle(fontSize: 9, color: Color(0xFF46677A))),
              ),
            ),
          ),
        ),
      ],
    ));
  }
}

/// 自分の位置：青い丸（白いふち・まわりに薄い青）。
class _MyDot extends StatelessWidget {
  const _MyDot();

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey<String>('my-dot'),
        decoration: const BoxDecoration(color: Color(0x332F80ED), shape: BoxShape.circle),
        alignment: Alignment.center,
        child: Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: const Color(0xFF2F80ED),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: const <BoxShadow>[BoxShadow(color: Color(0x40000000), blurRadius: 3)],
          ),
        ),
      );
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(color: color, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2)),
      );
}
