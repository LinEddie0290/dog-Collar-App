import 'package:amap_map/amap_map.dart';
import 'package:collar_geo/collar_geo.dart';
import 'package:flutter/material.dart';
// LatLng は amap_map 本体ではなく、その土台パッケージ x_amap_base 側にある
// (Marker / Polygon / CameraPosition は amap_map が独自に持っているので、
// show で LatLng だけ取り込んで名前衝突を避ける)。
import 'package:x_amap_base/x_amap_base.dart' show LatLng;

import 'map_provider.dart';

/// 高德地図(Amap)を使った国内版 [MapProvider] 実装。
///
/// `packages/collar_geo` の [wgs84ToGcj02] は「これから高德地図に描画する」
/// ときだけ呼ぶ、というルールがこのファイルの中で完結している。呼び出す
/// 側(MapPage)からは常に WGS84 の座標を渡すだけでよい。
///
/// 円形の地理围栏(囲い)は、`amap_map` の現行バージョンで Circle
/// オーバーレイが確実に使えるか検証できなかったため、[circleToPolygon] で
/// 多角形に近似して Polygon として描画している(詳しい理由は
/// `packages/collar_geo/README.md` 参照)。
class AmapMapProvider implements MapProvider {
  const AmapMapProvider();

  @override
  String get name => 'amap';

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
    final GeoPoint centerGcj02 = wgs84ToGcj02(initialCenter);

    final Set<Marker> markers = <Marker>{};
    if (dogPosition != null) {
      final GeoPoint gcj02 = wgs84ToGcj02(dogPosition);
      markers.add(Marker(
        position: LatLng(gcj02.lat, gcj02.lng),
        alpha: dogPositionIsStale ? 0.55 : 1.0,
      ));
    }

    if (myPosition != null) {
      final GeoPoint me = wgs84ToGcj02(myPosition);
      markers.add(Marker(position: LatLng(me.lat, me.lng))); // 高德のときは普通の印（今は OSM を使う、D-079）
    }

    final Set<Polygon> polygons = <Polygon>{};
    if (fence != null) {
      final List<LatLng> points = circleToPolygon(fence.center, fence.radiusM)
          .map(wgs84ToGcj02)
          .map((GeoPoint p) => LatLng(p.lat, p.lng))
          .toList();
      polygons.add(Polygon(
        points: points,
        strokeWidth: 2,
        strokeColor: const Color(0xFF0A93BE),
        fillColor: const Color(0x260A93BE), // 主役の水色を薄く（T35 の色）
      ));
    }

    final Set<Polyline> polylines = <Polyline>{
      if (route.length >= 2)
        Polyline(
          points: <LatLng>[
            for (final GeoPoint p in route.map(wgs84ToGcj02)) LatLng(p.lat, p.lng),
          ],
          width: 6,
          color: const Color(0xFF0A93BE),
        ),
    };

    return KeyedSubtree(key: ValueKey<Object?>(cameraKey), child: AMapWidget(
      initialCameraPosition: CameraPosition(
        target: LatLng(centerGcj02.lat, centerGcj02.lng),
        zoom: zoom,
      ),
      markers: markers,
      polygons: polygons,
      polylines: polylines,
      // 高德から来る座標は GCJ-02。外には WGS84 で渡す（collar_geo の約束）
      onLongPress: onLongPress == null
          ? null
          : (LatLng p) => onLongPress(gcj02ToWgs84(GeoPoint(p.latitude, p.longitude))),
    ));
  }
}
