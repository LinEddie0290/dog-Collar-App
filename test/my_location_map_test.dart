// 地図（12-04）：安全タブの小さい地図は自分（スマホ）の位置を真ん中に青い丸。押すと大きい地図、自分の位置／犬の位置を切り替え。
// 散歩の記録中は散歩のほうが GPS を使う（地図の GPS は止めて、散歩の最後の点を自分の位置にする）。
import 'dart:async';

import 'package:collar_app/data/walk.dart';
import 'package:collar_app/l10n/app_language.dart';
import 'package:collar_app/l10n/app_strings.dart';
import 'package:collar_app/state/location_controller.dart';
import 'package:collar_app/state/my_location_controller.dart';
import 'package:collar_app/state/walk_controller.dart';
import 'package:collar_app/ui/map_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSource implements WalkLocationSource {
  int opened = 0;
  StreamController<WalkPoint>? ctrl;
  bool get listening => ctrl != null && ctrl!.hasListener;

  @override
  Future<String?> prepare() async => null;

  @override
  Stream<WalkPoint> positions() {
    opened++;
    ctrl = StreamController<WalkPoint>();
    return ctrl!.stream;
  }
}

class _MemStore extends WalkStore {
  @override
  Future<List<WalkRecord>> loadAll() async => <WalkRecord>[];
  @override
  Future<void> save(WalkRecord r) async {}
}

const WalkPoint _p = WalkPoint(tMs: 0, lat: 31.2304, lng: 121.4737, accM: 5);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('安全タブに入ったら GPS、出たら止める。散歩中は散歩の点を使い、地図の GPS は止める', () async {
    final _FakeSource mapSrc = _FakeSource(), walkSrc = _FakeSource();
    final WalkController walk = WalkController(store: _MemStore(), source: walkSrc, tick: null);
    final MyLocationController me = MyLocationController(source: mapSrc, walk: walk);
    me.start();
    await Future<void>.delayed(Duration.zero);
    expect(mapSrc.listening, isTrue);
    mapSrc.ctrl!.add(_p);
    await Future<void>.delayed(Duration.zero);
    expect(me.position!.lat, closeTo(31.2304, 1e-9));

    await walk.start();
    expect(mapSrc.listening, isFalse); // 散歩が GPS を開く前に止めた
    walkSrc.ctrl!.add(const WalkPoint(tMs: 1000, lat: 31.2310, lng: 121.4740, accM: 4));
    await Future<void>.delayed(Duration.zero);
    expect(me.position!.lat, closeTo(31.2310, 1e-9));

    await walk.stop();
    await Future<void>.delayed(Duration.zero);
    expect(mapSrc.listening, isTrue); // 散歩が終わったら地図の GPS に戻る
    expect(mapSrc.opened, 2);

    me.stop();
    expect(mapSrc.listening, isFalse);
    me.dispose();
    walk.dispose();
  });

  testWidgets('小さい地図：自分の位置の青い丸 → 押すと大きい地図 → 犬の位置に切り替え', (WidgetTester tester) async {
    final _FakeSource src = _FakeSource();
    final MyLocationController me = MyLocationController(source: src);
    final LocationController lc = LocationController(tick: null);
    await tester.pumpWidget(MaterialApp(
      // 本物の App と同じく、文言（AppStringsScope）は MaterialApp の builder で包む（開いた大きい地図も使う）
      builder: (BuildContext context, Widget? child) => AppStringsScope(language: AppLanguage.zh, child: child!),
      home: Scaffold(body: SizedBox(height: 200, child: MapPage(locationController: lc, myLocation: me))),
    ));
    expect(find.text('正在获取手机的位置…'), findsOneWidget);
    me.start();
    await tester.pump();
    src.ctrl!.add(_p);
    // 1 回目の pump：届いた位置を受け取る（最後に microtask が流れる）→ 2 回目：画面を描き直す
    await tester.pump();
    await tester.pump();
    expect(find.text('正在获取手机的位置…'), findsNothing);
    // 位置が来ると地図を真ん中に作り直す。flutter_map は大きさが決まった次のフレームで印を描く
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('my-dot')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('mini-map')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('full-map')), findsOneWidget);
    expect(find.text('我的位置'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('no-dog-position')), findsNothing);

    await tester.tap(find.text('狗的位置'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('no-dog-position')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('full-map-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('full-map')), findsNothing);
    me.stop();
    me.dispose();
    lc.dispose();
  });
}
