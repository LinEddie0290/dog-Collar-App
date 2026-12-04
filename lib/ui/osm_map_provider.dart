import 'dart:io' show Platform;

import 'package:collar_geo/collar_geo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'map_provider.dart';

/// OpenStreetMap（flutter_map）を使った [MapProvider]（D-079）。キーなし・Android と iPhone で同じコード。
///
/// OSM は GPS と同じ WGS84 なので、高德のような GCJ-02 への変換はしない（座標をそのまま使う）。
/// 注意：OSM 公式のタイルサーバーは開発・試験向け（大勢が使う製品版では地図の配信サービスに替える）。
/// 中国で一般向けに出すときは高德・天地图など正式な地図に替える（[AmapMapProvider] は残してある）。
class OsmMapProvider implements MapProvider {
  const OsmMapProvider();

  /// テスト（flutter test）ではネットにつながないので地図の画像は読まない。
  static final bool _loadTiles = !Platform.environment.containsKey('FLUTTER_TEST');

  static const String tileUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
  static const String userAgentPackage = 'com.chenzhiyuan.collarApp';
  static const Color _blue = Color(0xFF0A93BE);

  @override
  String get name => 'osm';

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
        if (_loadTiles) TileLayer(urlTemplate: tileUrl, userAgentPackageName: userAgentPackage, maxZoom: 19),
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
        // OSM の決まり：出どころを地図の上に出す
        const Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: EdgeInsets.all(4),
            child: DecoratedBox(
              decoration: BoxDecoration(color: Color(0xB3FFFFFF)),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                child: Text('© OpenStreetMap', style: TextStyle(fontSize: 9, color: Color(0xFF46677A))),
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
