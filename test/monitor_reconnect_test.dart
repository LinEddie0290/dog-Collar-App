// 12-07：記録中に首輪が切れても記録を止めず、つなぎ直して同じ記録に続ける。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collar_app/data/storage_info.dart';
import 'package:collar_app/pipeline/imu_input.dart';
import 'package:collar_app/pipeline/pipeline_runner.dart';
import 'package:collar_app/pipeline/pipeline_store.dart';
import 'package:collar_app/state/collar_link.dart';
import 'package:collar_app/state/continuous_monitor.dart';
import 'package:collar_app/ui/widgets/record_health.dart';
import 'package:collar_data/collar_data.dart';
import 'package:collar_pipeline/collar_pipeline.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final WindowClassifier _clf = WindowClassifier.fromJson(
    jsonDecode(File('assets/models/cnn_imu_v1.json').readAsStringSync()) as Map<String, dynamic>);

/// 電波で切れる・つながるを手で起こせる首輪の接続。
class _FakeLink extends CollarLink {
  void up() {
    state = LinkState.connected;
    notifyListeners();
  }

  void drop() {
    state = LinkState.disconnected;
    notifyListeners();
  }
}

PetImuSample _s(int us) => PetImuSample(
    configId: 1, sensor: PetSensor.onboardImu, sequence: us ~/ 10000, monotonicUs: us,
    ax: 0, ay: 0, az: 9.8, gx: 0, gy: 0, gz: 0);

Future<void> _settle() async {
  for (int i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('電波で切れる → 記録は続く → つなぎ直して同じ記録に書く。切れた・戻ったが記録に残る', () async {
    final Directory tmp = Directory.systemTemp.createTempSync('reconnect_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final PipelineStore store = PipelineStore(baseDir: () async => tmp.path);
    final PipelineRunner runner = PipelineRunner(
        loadClassifier: () async => _clf, compute: (ChunkInput i) async => processChunk(i), store: store);
    final _FakeLink link = _FakeLink();
    StreamController<PetImuSample>? imu;
    int opens = 0;
    bool canConnect = true;
    final ContinuousMonitor m = ContinuousMonitor(
      link: link,
      runner: runner,
      reconnectEvery: const Duration(milliseconds: 20),
      collarOpener: (ContinuousMonitor _) async {
        opens++;
        if (!canConnect) return null;
        imu = StreamController<PetImuSample>.broadcast();
        link.up();
        return CollarFeed(imu!.stream);
      },
    );
    m.kind = InputKind.collar;
    await m.start();
    expect(m.running, isTrue);
    expect(opens, 1);

    for (int i = 0; i < 100; i++) {
      imu!.add(_s(i * 10000));
    }
    await _settle();
    final String id = runner.session!.id;

    canConnect = false; // 犬が遠くへ：しばらくつながらない
    link.drop();
    await _settle();
    expect(m.running, isTrue, reason: '切れても記録は止めない');
    expect(m.reconnecting, isTrue);
    expect(m.linkDrops, 1);
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(opens, greaterThan(2), reason: '何度もつなぎ直しを試す');
    expect(m.reconnecting, isTrue);

    canConnect = true; // 戻ってきた
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(m.reconnecting, isFalse);
    expect(m.running, isTrue);
    for (int i = 100; i < 200; i++) {
      imu!.add(_s(5000000 + i * 10000)); // 首輪の時計は進んでいる
    }
    await _settle();
    expect(runner.session!.id, id, reason: '同じ記録に続けて書く');

    await m.stop();
    await store.idle();
    final List<Map<String, dynamic>> rows = File('${tmp.path}/pipeline_sessions/$id.jsonl')
        .readAsLinesSync()
        .map((String l) => jsonDecode(l) as Map<String, dynamic>)
        .toList();
    final List<String> events = <String>[for (final Map<String, dynamic> r in rows) if (r['rec'] == 'event') r['event'] as String];
    expect(events, <String>['link_lost', 'link_back']);
    final List<String> raw = File('${tmp.path}/pipeline_sessions/$id.imu.csv').readAsLinesSync();
    expect(raw.length, 1 + 200, reason: '切れる前と後の両方の生の IMU');
    expect(store.writeErrors, 0);
  });

  test('「切断」を押したときは、前と同じく記録を終える（つなぎ直さない）', () async {
    final PipelineRunner runner =
        PipelineRunner(loadClassifier: () async => _clf, compute: (ChunkInput i) async => processChunk(i));
    final _FakeLink link = _FakeLink();
    int opens = 0;
    final ContinuousMonitor m = ContinuousMonitor(
      link: link,
      runner: runner,
      reconnectEvery: const Duration(milliseconds: 20),
      collarOpener: (ContinuousMonitor _) async {
        opens++;
        link.up();
        return CollarFeed(const Stream<PetImuSample>.empty());
      },
    );
    m.kind = InputKind.collar;
    await m.start();
    link.disconnectedByUser = true;
    link.drop();
    await _settle();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(m.running, isFalse);
    expect(m.reconnecting, isFalse);
    expect(opens, 1);
  });

  test('つなぎ直している間に停止を押す → すぐ止まる', () async {
    final PipelineRunner runner =
        PipelineRunner(loadClassifier: () async => _clf, compute: (ChunkInput i) async => processChunk(i));
    final _FakeLink link = _FakeLink();
    int opens = 0;
    final ContinuousMonitor m = ContinuousMonitor(
      link: link,
      runner: runner,
      reconnectEvery: const Duration(milliseconds: 20),
      collarOpener: (ContinuousMonitor _) async {
        opens++;
        if (opens > 1) return null;
        link.up();
        return CollarFeed(const Stream<PetImuSample>.empty());
      },
    );
    m.kind = InputKind.collar;
    await m.start();
    link.drop();
    await _settle();
    expect(m.reconnecting, isTrue);
    await m.stop();
    final int after = opens;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(m.running, isFalse);
    expect(m.reconnecting, isFalse);
    expect(opens, after, reason: '止めたあとはつなぎ直さない');
  });

  test('空き容量：あと何時間（1 GB は残す）', () {
    expect(formatBytes(3 * (1 << 30)), '3.0 GB');
    expect(formatBytes(5 * (1 << 20) + 1), '5.0 MB');
    expect(hoursLeft(freeBytes: 11 << 30, recordedBytes: 1 << 30, elapsed: const Duration(hours: 2)), closeTo(20, 1e-9));
    expect(hoursLeft(freeBytes: 1 << 29, recordedBytes: 1 << 20, elapsed: const Duration(hours: 1)), 0);
    expect(hoursLeft(freeBytes: 1 << 33, recordedBytes: 1 << 20, elapsed: const Duration(seconds: 10)), isNull,
        reason: '始めたばかりは速さが分からない');
  });

  testWidgets('記録の画面：切れてつなぎ直し中・最後に受けた時刻・空き容量・電池は出せないこと', (WidgetTester tester) async {
    // 記録の動き（つなぎ直し）は上の試験で見た。ここは画面だけ：状態を直接入れる（タイマーを動かさない）
    final PipelineRunner runner =
        PipelineRunner(loadClassifier: () async => _clf, compute: (ChunkInput i) async => processChunk(i));
    final ContinuousMonitor m = ContinuousMonitor(link: _FakeLink(), runner: runner);
    runner.addPet(_s(0));
    m
      ..running = true
      ..runningKind = InputKind.collar
      ..startedAt = DateTime.now()
      ..reconnecting = true
      ..linkDrops = 1
      ..linkLostAt = DateTime.now();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: RecordHealthCard(monitor: m, freeBytes: () async => 5 << 30, every: const Duration(hours: 1)),
      ),
    ));
    await tester.pump();
    expect(find.textContaining('正在重新连接'), findsOneWidget);
    expect(find.textContaining('最后收到数据：'), findsOneWidget);
    expect(find.textContaining('手机剩余空间：5.0 GB'), findsOneWidget);
    expect(find.textContaining('不发电量'), findsOneWidget);
    await tester.pumpWidget(const SizedBox()); // カードを外してタイマーを止める
  });
}
