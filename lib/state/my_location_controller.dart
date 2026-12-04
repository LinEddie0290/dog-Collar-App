/// 地図に出す「自分（スマホ）の位置」。安全タブを開いている間だけ GPS を使う（App が裏に回ったら止める）。
///
/// 散歩の記録中は、散歩のほう（画面ロック中も取る設定）が GPS を使う。geolocator は同時に 1 つの設定しか
/// 持てないので、そのあいだはこちらの GPS を止めて、散歩の最後の点を自分の位置にする。
library;

import 'dart:async';

import 'package:collar_geo/collar_geo.dart';
import 'package:flutter/widgets.dart';

import '../data/walk.dart';
import 'walk_controller.dart';

class MyLocationController extends ChangeNotifier with WidgetsBindingObserver {
  MyLocationController({required this.source, this.walk}) {
    walk?.addListener(_onWalk);
  }

  final WalkLocationSource source;
  final WalkController? walk;

  GeoPoint? position;
  double? accuracyM;

  /// 位置が使えない理由（許可がない・定位サービスが切れている）。
  String? error;

  bool _wanted = false;
  bool _foreground = true;
  bool _opening = false;
  bool _observing = false;
  StreamSubscription<WalkPoint>? _sub;

  bool get running => _sub != null;
  bool get _walkBusy => walk != null && (walk!.recording || walk!.starting);

  /// 安全タブに入ったとき。
  void start() {
    if (_wanted) return;
    _wanted = true;
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    unawaited(_sync());
  }

  /// 安全タブから出たとき。
  void stop() {
    _wanted = false;
    unawaited(_sync());
  }

  void _take(WalkPoint p) {
    position = p.point;
    accuracyM = p.accM;
    notifyListeners();
  }

  void _onWalk() {
    final WalkController w = walk!;
    if (w.recording && w.points.isNotEmpty) _take(w.points.last);
    unawaited(_sync());
  }

  void _cancel() {
    final StreamSubscription<WalkPoint>? s = _sub;
    _sub = null;
    if (s != null) unawaited(s.cancel());
  }

  bool get _should => _wanted && _foreground && !_walkBusy;

  Future<void> _sync() async {
    if (!_should) {
      _cancel(); // await より前に止める（散歩が GPS を開く前に）
      return;
    }
    if (_sub != null || _opening) return;
    _opening = true;
    final String? why = await source.prepare();
    _opening = false;
    if (why != null) {
      error = why;
      notifyListeners();
      return;
    }
    if (!_should || _sub != null) return;
    error = null;
    _sub = source.positions().listen(_take, onError: (Object e) {
      error = '定位出错了：$e';
      notifyListeners();
    });
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    unawaited(_sync());
  }

  @override
  void dispose() {
    walk?.removeListener(_onWalk);
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    _cancel();
    super.dispose();
  }
}
