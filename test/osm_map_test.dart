// 地図（D-079・D-082）：高德・天地図のキーがないときは OpenStreetMap。天地図のキーがあれば天地図。犬の位置・安全区・散歩のルートを渡しても描ける（テストでは地図の画像は読まない）。
import 'package:collar_app/ui/active_map.dart';
import 'package:collar_app/ui/osm_map_provider.dart';
import 'package:collar_geo/collar_geo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('高德のキーがないので OpenStreetMap を使う', () {
    expect(activeMapProvider, isA<OsmMapProvider>());
    expect(activeMapProvider.name, 'osm');
  });

  testWidgets('犬の位置・安全区・ルートつきで描ける', (WidgetTester tester) async {
    const GeoPoint home = GeoPoint(31.2304, 121.4737);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 360,
          height: 300,
          child: const OsmMapProvider().buildMapView(
            initialCenter: home,
            dogPosition: const GeoPoint(31.2310, 121.4740),
            fence: const GeofenceConfig(id: 'home', name: '家', center: home, radiusM: 100),
            route: const <GeoPoint>[home, GeoPoint(31.2320, 121.4750), GeoPoint(31.2330, 121.4745)],
            onLongPress: (GeoPoint _) {},
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('osm-map')), findsOneWidget);
    expect(find.byIcon(Icons.pets), findsOneWidget);
    expect(find.text('© OpenStreetMap'), findsOneWidget);
  });

  test('天地図（D-082）：底図と文字の 2 枚・キーつき・球面メルカトル・審図号', () {
    final TileSource t = TileSource.tianditu('abc123', reviewNo: 'GS(2026)0001号');
    expect(t.id, 'tianditu');
    expect(t.layers.length, 2);
    expect(t.layers[0], contains('/vec_w/wmts?'));
    expect(t.layers[1], contains('/cva_w/wmts?'));
    for (final String u in t.layers) {
      expect(u, startsWith('https://t{s}.tianditu.gov.cn/'));
      expect(u, contains('TILEMATRIXSET=w'));
      expect(u, contains('TILEMATRIX={z}&TILEROW={y}&TILECOL={x}'));
      expect(u, endsWith('&tk=abc123'));
    }
    expect(t.subdomains.length, 8);
    expect(t.maxNativeZoom, 18);
    expect(t.attribution, '© 天地图　审图号：GS(2026)0001号');
    expect(TileSource.tianditu('k').attribution, '© 天地图', reason: '審図号が空なら出さない');
  });

  testWidgets('天地図でも同じように描けて、左下に天地図と審図号', (WidgetTester tester) async {
    const GeoPoint home = GeoPoint(31.2304, 121.4737);
    final OsmMapProvider p = OsmMapProvider(source: TileSource.tianditu('k', reviewNo: 'GS(2026)0001号'));
    expect(p.name, 'tianditu');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 360,
          height: 300,
          child: p.buildMapView(initialCenter: home, dogPosition: const GeoPoint(31.2310, 121.4740), myPosition: home),
        ),
      ),
    ));
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('osm-map')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('my-dot')), findsOneWidget);
    expect(find.text('© 天地图　审图号：GS(2026)0001号'), findsOneWidget);
  });
}
