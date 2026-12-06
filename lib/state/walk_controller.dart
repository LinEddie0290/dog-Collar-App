/// 散歩記録の進行：ボタンで始める → スマホの位置を集める → 終わる → 保存。
/// 位置の取り方は [WalkLocationSource]（本物は geolocator、テストはにせもの）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/walk.dart';

abstract class WalkLocationSource {
  /// 位置を使えるか確かめる（必要なら許可を聞く）。使えなければ理由の文、使えれば null。
  Future<String?> prepare();

  /// 位置の流れ。画面がロックされていても届くようにする（iOS のバックグラウンド位置情報）。
  Stream<WalkPoint> positions();
}

class WalkController extends ChangeNotifier {
  WalkController({required this.store, required this.source, int Function()? nowMs, this.tick = const Duration(seconds: 1)})
      : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final WalkStore store;
  final WalkLocationSource source;
  final int Function() _nowMs;
  final Duration? tick;

  bool starting = false;
  int? startMs;
  final List<WalkPoint> points = <WalkPoint>[];
  String? error;

  /// 終わったときの知らせ（短すぎて保存しなかった、など）。
  String? message;

  /// 保存した散歩（新しいものが先）。
  List<WalkRecord> history = <WalkRecord>[];

  StreamSubscription<WalkPoint>? _sub;
  Timer? _timer;

  bool get recording => startMs != null;

  int get elapsedS => startMs == null ? 0 : ((_nowMs() - startMs!) / 1000).floor();

  /// 今の散歩の距離など（記録中だけ意味がある）。
  WalkStats get live => summarizeWalk(points, startMs: startMs ?? 0, endMs: _nowMs());

  Future<void> loadHistory() async {
    try {
      history = await store.loadAll();
    } on Exception {
      history = <WalkRecord>[];
    }
    notifyListeners();
  }

  Future<void> start() async {
    if (recording || starting) return;
    starting = true;
    error = null;
    message = null;
    notifyListeners();
    final String? why = await source.prepare();
    starting = false;
    if (why != null) {
      error = why;
      notifyListeners();
      return;
    }
    points.clear();
    startMs = _nowMs();
    _sub = source.positions().listen(
      (WalkPoint p) {
        points.add(p);
        notifyListeners();
      },
      onError: (Object e) {
        error = '定位出错了：$e';
        notifyListeners();
      },
    );
    if (tick != null) _timer = Timer.periodic(tick!, (_) => notifyListeners());
    notifyListeners();
  }

  /// 終わって保存する。保存した散歩を返す（短すぎて保存しなかったら null）。
  Future<WalkRecord?> stop() async {
    final int? s = startMs;
    if (s == null) return null;
    _timer?.cancel();
    _timer = null;
    // 止めるのは待たない（終わりを待つ必要がなく、テストの偽の時計では待つと進まない）
    final StreamSubscription<WalkPoint>? sub = _sub;
    _sub = null;
    if (sub != null) unawaited(sub.cancel());
    final WalkRecord r = WalkRecord(startMs: s, endMs: _nowMs(), points: List<WalkPoint>.of(points));
    startMs = null;
    points.clear();
    if (r.tooShort) {
      message = '时间太短，没有保存';
      notifyListeners();
      return null;
    }
    try {
      await store.save(r);
      history = <WalkRecord>[r, ...history];
    } on Exception catch (e) {
      error = '保存失败：$e';
    }
    notifyListeners();
    return r;
  }

  Future<void> delete(String id) async {
    await store.delete(id);
    history = history.where((WalkRecord r) => r.id != id).toList();
    notifyListeners();
  }

  /// 今日の散歩（回数・距離）。
  ({int count, double distanceM}) today(DateTime now) {
    int n = 0;
    double d = 0;
    for (final WalkRecord r in history) {
      final DateTime t = r.start;
      if (t.year == now.year && t.month == now.month && t.day == now.day) {
        n++;
        d += r.stats.distanceM;
      }
    }
    return (count: n, distanceM: d);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _sub?.cancel();
    super.dispose();
  }
}
