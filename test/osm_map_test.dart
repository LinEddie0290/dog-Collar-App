// 地図（D-079）：高德のキーがないときは OpenStreetMap。犬の位置・安全区・散歩のルートを渡しても描ける（テストでは地図の画像は読まない）。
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
}
