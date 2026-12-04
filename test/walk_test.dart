// 散歩記録：距離・速さの計算（跳んだ点・誤差の大きい点を除く）、保存、進行（にせの位置）、安全タブのカード。
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:collar_app/data/walk.dart';
import 'package:collar_app/state/walk_controller.dart';
import 'package:collar_app/ui/safety/walk_views.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const double _lat0 = 31.2, _lng0 = 121.47;
const double _mPerDegLat = 6371000 * math.pi / 180; // collar_geo の distanceMeters と同じ地球

/// 北へ [m] メートルの点。
WalkPoint _north(int tMs, double m, {double acc = 5}) =>
    WalkPoint(tMs: tMs, lat: _lat0 + m / _mPerDegLat, lng: _lng0, accM: acc);

/// 10 秒ごとに 10 m、[n] 区間（＝10n m、10n 秒）。
List<WalkPoint> _straight(int n, {int t0 = 0}) =>
    <WalkPoint>[for (int i = 0; i <= n; i++) _north(t0 + i * 10000, i * 10.0)];

class _FakeSource implements WalkLocationSource {
  String? refuse;
  StreamController<WalkPoint> ctrl = StreamController<WalkPoint>();

  @override
  Future<String?> prepare() async => refuse;

  @override
  Stream<WalkPoint> positions() {
    ctrl = StreamController<WalkPoint>();
    return ctrl.stream;
  }
}

class _MemStore extends WalkStore {
  final List<WalkRecord> saved = <WalkRecord>[];

  @override
  Future<List<WalkRecord>> loadAll() async => List<WalkRecord>.of(saved.reversed);

  @override
  Future<void> save(WalkRecord r) async => saved.add(r);

  @override
  Future<void> delete(String id) async => saved.removeWhere((WalkRecord r) => r.id == id);
}

void main() {
  group('計算', () {
    test('まっすぐ 600 m を 600 秒：距離・配速・速さ', () {
      final WalkStats s = summarizeWalk(_straight(60), startMs: 0, endMs: 600000);
      expect(s.distanceM, closeTo(600, 1));
      expect(s.durationS, 600);
      expect(s.route.length, 61);
      expect(s.paceSPerKm, closeTo(1000, 2));
      expect(s.avgKmh, closeTo(3.6, 0.01));
      expect(walkPaceText(s.paceSPerKm), '16\'40"/公里');
    });

    test('跳んだ点・誤差の大きい点は捨てる、止まっている間のふらつきは足さない', () {
      final List<WalkPoint> p = _straight(10); // 100 m
      p.insert(5, _north(45000, 2000)); // 5 秒で 2 km 跳ぶ
      p.insert(3, _north(25000, 25, acc: 50)); // 誤差 50 m
      // 最後に 1 m ずつ 5 回ふらつく
      for (int i = 1; i <= 5; i++) {
        p.add(_north(100000 + i * 10000, 100 + (i.isOdd ? 1.0 : 0.0)));
      }
      final WalkStats s = summarizeWalk(p, startMs: 0, endMs: 150000);
      expect(s.distanceM, closeTo(100, 1));
      expect(s.route.length, 16); // 11 ＋ ふらつき 5（地図には残す）
    });

    test('50 m 未満は配速を出さない', () {
      final WalkStats s = summarizeWalk(_straight(3), startMs: 0, endMs: 30000);
      expect(s.paceSPerKm, isNull);
      expect(walkPaceText(s.paceSPerKm), '--');
    });

    test('表示', () {
      expect(walkDistanceText(850.4), '850 米');
      expect(walkDistanceText(1234.5), '1.23 公里');
      expect(walkDurationText(65), '01:05');
      expect(walkDurationText(3725), '1:02:05');
      expect(walkSpeedText(null), '--');
      expect(walkSpeedText(4.26), '4.3 公里/时');
    });
  });

  test('保存：JSONL に書いて読む（新しいものが先）・消す', () async {
    final Directory dir = await Directory.systemTemp.createTemp('walk_test');
    addTearDown(() => dir.delete(recursive: true));
    final WalkStore store = WalkStore(dir: () async => dir);
    await store.save(WalkRecord(startMs: 1000, endMs: 601000, points: _straight(60, t0: 1000)));
    await store.save(WalkRecord(startMs: 900000, endMs: 960000, points: _straight(6, t0: 900000)));
    final List<WalkRecord> all = await WalkStore(dir: () async => dir).loadAll();
    expect(all.map((WalkRecord r) => r.id), <String>['900000', '1000']);
    expect(all[1].points.length, 61);
    expect(all[1].points.first.accM, 5);
    expect(all[1].stats.distanceM, closeTo(600, 1));
    await store.delete('900000');
    expect((await store.loadAll()).map((WalkRecord r) => r.id), <String>['1000']);
  });

  group('進行', () {
    late int now;
    late _FakeSource src;
    late _MemStore store;
    late WalkController c;
    setUp(() {
      now = DateTime(2026, 11, 29, 8).millisecondsSinceEpoch;
      src = _FakeSource();
      store = _MemStore();
      c = WalkController(store: store, source: src, nowMs: () => now, tick: null);
    });

    test('位置を使えないとき：理由を出して始めない', () async {
      src.refuse = '没有位置的权限';
      await c.start();
      expect(c.recording, isFalse);
      expect(c.error, '没有位置的权限');
    });

    test('始める → 位置 → 終わる：保存して一覧と今日に入る', () async {
      await c.start();
      expect(c.recording, isTrue);
      for (final WalkPoint p in _straight(60, t0: now)) {
        src.ctrl.add(p);
      }
      await Future<void>.delayed(Duration.zero);
      now += 600000;
      expect(c.live.distanceM, closeTo(600, 1));
      expect(c.elapsedS, 600);
      final WalkRecord? r = await c.stop();
      expect(r, isNotNull);
      expect(c.recording, isFalse);
      expect(store.saved.length, 1);
      expect(c.history.single.stats.distanceM, closeTo(600, 1));
      final ({int count, double distanceM}) t = c.today(DateTime(2026, 11, 29, 20));
      expect(t.count, 1);
      expect(t.distanceM, closeTo(600, 1));
    });

    test('すぐ止めた（1 分未満・ほとんど動いていない）：保存しない', () async {
      await c.start();
      now += 5000;
      expect(await c.stop(), isNull);
      expect(store.saved, isEmpty);
      expect(c.message, contains('太短'));
    });
  });

  testWidgets('安全タブのカード：开始 → 记录中 → 结束 で 1 回の散歩の画面（ルートは OpenStreetMap の地図）', (WidgetTester tester) async {
    int now = DateTime(2026, 11, 29, 8).millisecondsSinceEpoch;
    final _FakeSource src = _FakeSource();
    final WalkController c = WalkController(store: _MemStore(), source: src, nowMs: () => now, tick: null);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: WalkCard(controller: c, clock: () => DateTime(2026, 11, 29, 9)))),
    ));
    expect(find.text('今天还没有散步记录'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('walk-start')));
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('walk-stop')), findsOneWidget);
    for (final WalkPoint p in _straight(60, t0: now)) {
      src.ctrl.add(p);
    }
    now += 600000;
    await tester.pump();
    expect(find.text('10:00'), findsOneWidget);
    expect(find.text('600 米'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('walk-stop')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('walk-detail-page')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('walk-route-map')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('osm-map')), findsOneWidget);
    expect(find.text('16\'40"/公里'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('今天 1 次・600 米'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('walk-history')), findsOneWidget);
  });
}
