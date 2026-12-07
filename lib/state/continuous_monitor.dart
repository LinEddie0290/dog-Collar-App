/// T34-A・F：入力（首輪・Unity・偽のデータ）から IMU を流し続けて、スマホの中の処理
/// （[PipelineRunner]）に入れる。
///
/// 心拍の手動測定（[VitalsSession]）は「測って終わり」で、終わると接続も切る。
/// 毎日のまとめには一日中のデータが要るので、こちらは「記録を始める／止める」だけを持つ。
/// 首輪の生のフレームは今までどおり [CollarLink] の FrameArchive に残る（T21）。
///
/// 今の制限（B で直す）：首輪で記録中に手動測定をすると、測定の終わりで接続が切れて記録も止まる。
///
/// 12-07：記録中に首輪が切れても記録は止めない。[reconnectEvery] ごとにつなぎ直し、同じ記録に続けて書く。
/// 切れた・戻ったは記録に event の行で残す（link_lost・link_back）。止めるのは「停止」を押したときだけ。
library;

import 'dart:async';
import 'dart:convert';

import 'package:collar_data/collar_data.dart';
import 'package:collar_pipeline/collar_pipeline.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/ble_collar_data_source.dart';
import '../data/safe_zone.dart';
import '../data/temp_judge.dart';
import '../pipeline/auto_vitals.dart';
import '../pipeline/cnn_models.dart';
import '../pipeline/imu_input.dart';
import '../pipeline/pipeline_runner.dart';
import '../pipeline/test_subject.dart';
import 'collar_link.dart';
import 'emergency_controller.dart';
import 'location_controller.dart';
import 'vitals_session.dart';

typedef ImuInputFactory = ImuInput Function(InputKind kind, ContinuousMonitor m);

/// 首輪から流れてくるもの（IMU・位置・温度）。
class CollarFeed {
  const CollarFeed(this.imu, {this.fixes, this.temps});
  final Stream<PetImuSample> imu;
  final Stream<LocationFix>? fixes;
  final Stream<TempReading>? temps;
}

/// 首輪につないで流し始める。失敗したら null（理由は [ContinuousMonitor.errorMessage]）。テストで差し替える。
typedef CollarOpener = Future<CollarFeed?> Function(ContinuousMonitor m);

Future<CollarFeed?> _defaultOpener(ContinuousMonitor m) async {
  final CollarLink link = m.link;
  if (!link.isConnected) {
    await link.connect(remoteId: link.selectedRemoteId);
    if (!link.isConnected) {
      m.errorMessage = link.errorMessage ?? 'connect_failed';
      return null;
    }
  }
  final BleCollarDataSource? src = link.source;
  final Stream<PetImuSample>? imu = link.imuSamples;
  if (src == null || imu == null) {
    m.errorMessage = 'link_lost';
    return null;
  }
  try {
    await src.startStreaming();
  } on Exception catch (e) {
    m.errorMessage = 'start_failed|$e';
    return null;
  }
  return CollarFeed(imu, fixes: link.fixes, temps: link.temps);
}

ImuInput _defaultFactory(InputKind kind, ContinuousMonitor m) => kind == InputKind.unity
    ? UnityImuInput(m.unityUrl)
    // T36：模拟の GPS は家から出発する（家がなければ上海の既定）
    : FakeImuInput(speed: m.fakeSpeed, home: m.location?.zone?.center);

class ContinuousMonitor extends ChangeNotifier {
  ContinuousMonitor(
      {required this.link,
      required this.runner,
      this.vitals,
      this.location,
      this.emergency,
      ImuInputFactory? inputFactory,
      CollarOpener? collarOpener,
      this.reconnectEvery = const Duration(seconds: 5)})
      : _factory = inputFactory ?? _defaultFactory,
        _opener = collarOpener ?? _defaultOpener {
    emergency?.attachTo(runner);
  }

  /// T34-G：緊急の見張り（冲击・倒下・心率异常）。null なら見ない。
  final EmergencyController? emergency;

  final CollarLink link;
  final PipelineRunner runner;
  final VitalsSession? vitals;

  /// T36：位置と安全区。記録の入力から GPS を渡す。null なら位置は扱わない。
  final LocationController? location;
  StreamSubscription<LocationFix>? _gpsSub;
  StreamSubscription<TempReading>? _tempSub; // T11
  final ImuInputFactory _factory;
  final CollarOpener _opener;

  /// 首輪が切れたとき、つなぎ直しを試す間隔。
  final Duration reconnectEvery;

  /// 記録中に首輪が切れて、つなぎ直しているところ。
  bool reconnecting = false;

  /// 今の記録で切れた回数と、今回切れた時刻（スマホの時計）。
  int linkDrops = 0;
  DateTime? linkLostAt;

  static const String _kKind = 'monitor.input';
  static const String _kUrl = 'monitor.unity_url';
  static const String _kSpeed = 'monitor.fake_speed';
  static const String _kSubject = 'monitor.subject';
  static const String _kVSensor = 'monitor.vitals_sensor';
  static const String _kVAuto = 'monitor.auto_vitals';
  static const String _kCnn = 'monitor.cnn_version';

  /// 入力の選び方（F）。止めているときだけ変えられる。
  InputKind kind = InputKind.collar;
  String unityUrl = 'ws://192.168.1.96:8765/imu'; // 10/26 に正轩とつないだときのアドレス
  double fakeSpeed = 1;

  /// E：試験の犬の情報。記録の頭に入れる。
  TestSubject subject = const TestSubject();

  bool running = false;
  bool starting = false;
  String? errorMessage;
  DateTime? startedAt;
  InputKind? runningKind;
  StreamSubscription<PetImuSample>? _sub;
  ImuInput? _input;
  StreamSubscription<ImuSample>? _inSub;
  StreamSubscription<TruthMark>? _markSub;

  /// 今動いている BLE 以外の入力（テスト画面・バー用）。
  ImuInput? get input => _input;

  Future<void> loadSaved() async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      final String? k = p.getString(_kKind);
      kind = InputKind.values.firstWhere((InputKind x) => x.name == k, orElse: () => InputKind.collar);
      unityUrl = p.getString(_kUrl) ?? unityUrl;
      fakeSpeed = p.getDouble(_kSpeed) ?? fakeSpeed;
      final String? sj = p.getString(_kSubject);
      if (sj != null) subject = TestSubject.fromJson(jsonDecode(sj) as Map<String, dynamic>);
      final AutoVitals? av = runner.autoVitals;
      if (av != null) {
        av.sensor = p.getString(_kVSensor) ?? av.sensor;
        av.enabled = p.getBool(_kVAuto) ?? av.enabled;
      }
      runner.setCnnVersion(cnnVersionFromName(p.getString(_kCnn)));
      notifyListeners();
    } catch (_) {
      // 読めなくても既定のまま使える
    }
  }

  Future<void> setInput({InputKind? kind, String? unityUrl, double? fakeSpeed}) async {
    if (running || starting) return;
    this.kind = kind ?? this.kind;
    this.unityUrl = unityUrl ?? this.unityUrl;
    this.fakeSpeed = fakeSpeed ?? this.fakeSpeed;
    notifyListeners();
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      await p.setString(_kKind, this.kind.name);
      await p.setString(_kUrl, this.unityUrl);
      await p.setDouble(_kSpeed, this.fakeSpeed);
    } catch (_) {
      // 保存できなくても今回は使える
    }
  }

  /// B：心拍を測るセンサー（front＝基板の IMU／side＝BMI088）と、自動のオン・オフ。
  Future<void> setVitals({String? sensor, bool? enabled}) async {
    final AutoVitals? av = runner.autoVitals;
    if (av == null) return;
    if (sensor != null && av.current == null) av.sensor = sensor;
    if (enabled != null) av.enabled = enabled;
    notifyListeners();
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      await p.setString(_kVSensor, av.sensor);
      await p.setBool(_kVAuto, av.enabled);
    } catch (_) {
      // 保存できなくても今回は使える
    }
  }

  /// T35：CNN の版（v2 標準・v1）。記録中は変えない → false。
  Future<bool> setCnnVersion(CnnVersion v) async {
    if (running || starting) return false;
    if (!runner.setCnnVersion(v)) return false;
    notifyListeners();
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      await p.setString(_kCnn, v.name);
    } catch (_) {
      // 保存できなくても今回は使える
    }
    return true;
  }

  /// E：犬の情報を変える。記録中なら今の記録にも書き足す。
  Future<void> setSubject(TestSubject s) async {
    subject = s;
    runner.sessionInfo = <String, Object?>{...runner.sessionInfo, 'subject': s.toJson()};
    if (running) runner.updateInfo();
    notifyListeners();
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      await p.setString(_kSubject, jsonEncode(s.toJson()));
    } catch (_) {
      // 保存できなくても今回は使える
    }
  }

  Future<void> toggle() => running ? stop() : start();

  Future<void> start() async {
    if (running || starting) return;
    starting = true;
    errorMessage = null;
    reconnecting = false;
    linkDrops = 0;
    linkLostAt = null;
    emergency?.resetWatch();
    runner.sessionInfo = <String, Object?>{
      'input': kind.name,
      'subject': subject.toJson(),
      'cnn': runner.cnnVersion.name,
      if (kind == InputKind.unity) 'unity_url': unityUrl,
      if (kind == InputKind.fake) 'fake_speed': fakeSpeed,
    };
    notifyListeners();
    try {
      if (kind == InputKind.collar) {
        await _startCollar();
      } else {
        await _startInput();
      }
      if (errorMessage == null) {
        running = true;
        runningKind = kind;
        startedAt = DateTime.now();
      }
    } finally {
      starting = false;
      notifyListeners();
    }
  }

  Future<void> _startCollar() async {
    if (vitals?.isBusy ?? false) {
      errorMessage = 'busy';
      return;
    }
    final CollarFeed? feed = await _opener(this);
    if (feed == null) return;
    _attachFeed(feed);
    link.archive?.event('monitor_start', <String, Object?>{
      'started_at_ms': DateTime.now().millisecondsSinceEpoch,
      'imu_rate_hz': link.activeImuRateHz,
    });
    link.addListener(_onLink);
  }

  void _attachFeed(CollarFeed feed) {
    _sub = feed.imu.listen(runner.addPet);
    final Stream<LocationFix>? fx = feed.fixes;
    if (fx != null) _attachGps(fx);
    final Stream<TempReading>? tp = feed.temps;
    if (tp != null) _tempSub = tp.listen(runner.addTemp);
  }

  /// 首輪が切れた：記録は止めずに、つなぎ直しを始める。
  Future<void> _linkLost() async {
    reconnecting = true;
    linkDrops++;
    linkLostAt = DateTime.now();
    location?.setLinked(false); // 外にいたら「可能走失」（T36）
    runner.addEvent('link_lost', <String, Object?>{'drops': linkDrops});
    final StreamSubscription<PetImuSample>? sub = _sub;
    _sub = null;
    unawaited(sub?.cancel()); // 切れた接続の購読。待たない（終わらないことがある）
    await _gpsSub?.cancel();
    _gpsSub = null;
    await _tempSub?.cancel();
    _tempSub = null;
    notifyListeners();
    unawaited(_reconnectLoop());
  }

  Future<void> _reconnectLoop() async {
    while (running && reconnecting) {
      await Future<void>.delayed(reconnectEvery);
      if (!running || !reconnecting) return;
      if (link.disconnectedByUser) {
        // つなぎ直し中に「切断」を押した：記録を終える
        await _end(stopDevice: false);
        return;
      }
      if (link.isBusy) continue;
      final CollarFeed? feed = await _opener(this);
      if (!running || !reconnecting) return; // 待っている間に止められた
      if (feed == null) {
        notifyListeners();
        continue;
      }
      _attachFeed(feed);
      reconnecting = false;
      errorMessage = null;
      final DateTime? lost = linkLostAt;
      final double gapS = lost == null ? 0 : DateTime.now().difference(lost).inMilliseconds / 1000;
      runner.addEvent('link_back', <String, Object?>{'gap_s': double.parse(gapS.toStringAsFixed(1))});
      link.archive?.event('monitor_resume', <String, Object?>{'gap_s': gapS, 'imu_rate_hz': link.activeImuRateHz});
      location?.setLinked(true);
      notifyListeners();
      return;
    }
  }

  Future<void> _startInput() async {
    final ImuInput input = _factory(kind, this);
    _input = input;
    _inSub = input.samples.listen(runner.add);
    _markSub = input.marks.listen(runner.addTruth);
    _attachGps(input.fixes);
    _tempSub = input.temps.listen(runner.addTemp);
    input.addListener(_onInput);
    try {
      await input.start();
    } on Object catch (e) {
      errorMessage = input.error ?? 'start_failed|$e';
      await _detachGps();
      await _closeInput();
    }
  }

  Future<void> _closeInput() async {
    final ImuInput? input = _input;
    _input = null;
    if (input == null) return;
    await input.stop(); // 偽のデータは止めるときに残りを出す → 下の購読を外す前に
    await Future<void>.delayed(Duration.zero); // 出した分が runner に届くまで待つ
    await _inSub?.cancel();
    await _markSub?.cancel();
    _inSub = null;
    _markSub = null;
    input.removeListener(_onInput);
    input.dispose();
  }

  /// T36：GPS を位置の管理と記録の両方へ。
  void _attachGps(Stream<LocationFix> fixes) {
    final Stream<LocationFix> b = fixes.isBroadcast ? fixes : fixes.asBroadcastStream();
    unawaited(_gpsSub?.cancel());
    _gpsSub = b.listen(runner.addGps);
    location?.attach(b);
  }

  Future<void> _detachGps() async {
    await _gpsSub?.cancel();
    _gpsSub = null;
    await _tempSub?.cancel();
    _tempSub = null;
    location?.detach();
  }

  void _onInput() {
    // 模拟の「模拟断开」：BLE が切れたのと同じに扱う（記録は続ける）
    final ImuInput? i = _input;
    if (i != null) location?.setLinked(i.linked);
    notifyListeners();
  }

  void _onLink() {
    // 首輪が離れた：記録は続けて、つなぎ直す（12-07）。つなぎ直し中の失敗はここでは何もしない
    if (running && runningKind == InputKind.collar && !reconnecting && !link.isConnected && !link.isBusy) {
      if (link.disconnectedByUser) {
        // 「切断」を押した：前と同じく、取れた分を計算して記録を終える
        location?.setLinked(false);
        unawaited(_end(stopDevice: false));
      } else {
        unawaited(_linkLost());
      }
    }
  }

  Future<void> stop() => _end(stopDevice: true);

  Future<void> _end({required bool stopDevice}) async {
    if (!running) return;
    running = false;
    final bool wasReconnecting = reconnecting;
    reconnecting = false;
    final InputKind? k = runningKind;
    runningKind = null;
    await _detachGps();
    emergency?.resetWatch();
    if (k == InputKind.collar) {
      link.removeListener(_onLink);
      await _sub?.cancel();
      _sub = null;
      link.archive?.event('monitor_stop', <String, Object?>{
        'started_at_ms': startedAt?.millisecondsSinceEpoch,
        'windows': runner.windowsTotal,
      });
    } else {
      await _closeInput();
    }
    notifyListeners();
    await runner.flush();
    if (stopDevice && k == InputKind.collar && !wasReconnecting && link.isConnected) {
      try {
        await link.source?.stopCollecting();
      } on Exception {
        // もう切れている
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    link.removeListener(_onLink);
    _sub?.cancel();
    _inSub?.cancel();
    _markSub?.cancel();
    _gpsSub?.cancel();
    _tempSub?.cancel();
    _input?.dispose();
    super.dispose();
  }
}
