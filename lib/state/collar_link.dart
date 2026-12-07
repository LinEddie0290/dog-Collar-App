/// Owns the BLE connection to the collar, independently of any measurement.
///
/// Split out from [VitalsSession] because connecting and measuring are
/// different things to the user: they expect to pair once and then measure
/// whenever, the way a phone's Bluetooth settings work. It also removes a
/// 15-second scan from the front of every measurement.
///
/// The firmware accepts **one client at a time**, so holding this connection
/// means the Mac's `pet_ble_client.py` cannot attach — which is exactly why
/// disconnecting has to be as easy as connecting.
library;

import 'dart:async';
import 'dart:io';

import 'package:collar_data/collar_data.dart';
import 'package:collar_geo/collar_geo.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../data/ble_collar_data_source.dart';
import '../data/known_device.dart';
import '../data/safe_zone.dart';
import '../data/temp_judge.dart';

enum LinkState {
  disconnected,

  /// Looking for a collar because no known id was given.
  scanning,

  /// Attaching to a specific collar.
  connecting,
  connected,

  /// Tearing down. Shown so the button does not look stuck.
  disconnecting,
  failed,
}

class CollarLink extends ChangeNotifier {
  CollarLink({KnownDeviceStore? deviceStore})
      : deviceStore = deviceStore ?? KnownDeviceStore();

  final KnownDeviceStore deviceStore;

  LinkState state = LinkState.disconnected;
  String? errorMessage;

  /// 最後の切断が「切断」ボタン（[disconnect]）によるもの。電波で切れたときは false。
  /// 記録中に切れたとき、つなぎ直すかどうかをこれで決める（12-07）。
  bool disconnectedByUser = false;

  /// Collars this phone has seen before.
  List<KnownDevice> known = const <KnownDevice>[];

  /// Collars visible right now, refreshed while [isScanning].
  List<CollarScanHit> discovered = const <CollarScanHit>[];

  BleCollarDataSource? _source;
  StreamSubscription<ConnStatus>? _statusSub;

  /// つないでいる間に届いた全フレームを残す（T21）。接続ごとに作り、切断で閉じる。
  FrameArchive? _archive;
  StreamSubscription<CapturedFrame>? _captureSub;

  /// 測定の開始・終了の印を書くために [VitalsSession] が使う。
  FrameArchive? get archive => _archive;

  /// テストや別の保存先のために差し替えられる。null ならアプリの Documents。
  Future<String> Function()? archiveDir;
  StreamSubscription<List<CollarScanHit>>? _scanSub;

  /// The collar we are attached to, or attempting to attach to.
  String? targetRemoteId;
  String? targetName;

  /// 次の測定で使う首輪。**選んだだけでは接続しない。**
  ///
  /// 接続の開始・停止は測定ボタンだけが行う。首輪画面にも接続ボタンを置くと、
  /// 片方でキャンセルしてももう片方の状態が残る不具合になるため、こちらは
  /// 「どれを使うか」の記録に留めている。null なら最初に見つかったものを使う。
  String? selectedRemoteId;
  String? selectedName;

  /// 前回つないだ首輪を既定の選択にする。
  void _restoreSelection() {
    if (selectedRemoteId != null) return;
    final Iterable<KnownDevice> used =
        known.where((KnownDevice d) => d.lastConnectedAt != null);
    if (used.isEmpty) return;
    final KnownDevice latest = used.reduce((KnownDevice a, KnownDevice b) =>
        a.lastConnectedAt!.isAfter(b.lastConnectedAt!) ? a : b);
    selectedRemoteId = latest.remoteId;
    selectedName = latest.displayName;
  }

  /// 使う首輪を選ぶ。接続はしない。
  void select(String remoteId, String name) {
    selectedRemoteId = remoteId;
    selectedName = name;
    notifyListeners();
  }

  void clearSelection() {
    selectedRemoteId = null;
    selectedName = null;
    notifyListeners();
  }

  BleCollarDataSource? get source => _source;
  bool get isConnected => state == LinkState.connected;
  bool get isBusy =>
      state == LinkState.scanning ||
      state == LinkState.connecting ||
      state == LinkState.disconnecting;
  bool get isScanning => _scanSub != null;

  /// Full-rate IMU samples, once connected. Null when there is no link.
  Stream<PetImuSample>? get imuSamples => _source?.imuSamples;

  /// T36：GPS の位置（WGS84）。つないでいないときは null。
  ///
  /// 首輪は位置を 250 ms ごとのまとめ（frames）に入れて送るので、同じ位置が何度も来る。
  /// 位置が変わったときか、前に出してから 1 秒たったときだけ出す（[fixesFromFrames]）。
  Stream<LocationFix>? get fixes {
    final BleCollarDataSource? s = _source;
    return s == null ? null : fixesFromFrames(s.frames);
  }

  /// T11：首輪の温度（物体・環境）。値が変わったときか、1 秒たったときだけ（[tempsFromFrames]）。
  Stream<TempReading>? get temps {
    final BleCollarDataSource? s = _source;
    return s == null ? null : tempsFromFrames(s.frames);
  }

  int? get negotiatedMtu => _source?.negotiatedMtu;
  int? get activeImuRateHz => _source?.activeImuRateHz;
  PetCapabilities? get capabilities => _source?.capabilities;

  Future<void> loadKnown() async {
    known = await deviceStore.loadAll();
    _restoreSelection();
    notifyListeners();
  }

  /// The single entry point the UI needs: one tap connects, the next
  /// disconnects.
  ///
  /// Also cancels a connection *attempt*, which matters because the slow paths
  /// here are a 15-second scan and a 20-second connect timeout — without this,
  /// a mistaken tap would leave the user waiting with no way out.
  Future<void> toggle({String? remoteId}) async {
    if (isBusy || isConnected) {
      await disconnect();
      return;
    }
    await connect(remoteId: remoteId);
  }

  Future<void> connect({String? remoteId}) async {
    if (isBusy || isConnected) return;
    errorMessage = null;
    disconnectedByUser = false;
    targetRemoteId = remoteId;
    // 登録済みならその表示名。初回接続でまだ登録されていない首輪は、
    // 選択時に覚えた名前を使う(なければ接続後に firmware 側の名前で埋まる)。
    targetName = remoteId == null
        ? null
        : known
                .where((KnownDevice d) => d.remoteId == remoteId)
                .map((KnownDevice d) => d.displayName)
                .firstOrNull ??
            (selectedRemoteId == remoteId ? selectedName : null);
    state = remoteId == null ? LinkState.scanning : LinkState.connecting;
    notifyListeners();

    await stopScan();
    final BleCollarDataSource src = BleCollarDataSource();
    _source = src;
    await _openArchive(src);
    _statusSub = src.status.listen((ConnStatus s) {
      // A drop reported by the transport must move the UI out of "connected",
      // otherwise the button lies about the state.
      if (s == ConnStatus.disconnected && state == LinkState.connected) {
        state = LinkState.disconnected;
        targetRemoteId = null;
        notifyListeners();
      }
    });

    try {
      await src.connectTo(remoteId: remoteId);
      final String? id = src.deviceRemoteId;
      if (id != null) {
        await deviceStore.remember(id, src.deviceName ?? 'PET-Sense');
        await deviceStore.markConnected(id);
        targetRemoteId = id;
        targetName = src.deviceName;
        selectedRemoteId = id;
        selectedName = src.deviceName;
        await loadKnown();
      }
      state = LinkState.connected;
      notifyListeners();
    } on Exception catch (e) {
      errorMessage = friendlyError(e);
      await _teardown();
      // failed のまま留まらせない。ボタンはすぐ押し直せる状態に戻す。
      state = LinkState.disconnected;
      targetRemoteId = null;
      targetName = null;
      notifyListeners();
    }
  }

  Future<void> disconnect() async {
    disconnectedByUser = true;
    if (_source == null && !isScanning) {
      state = LinkState.disconnected;
      targetRemoteId = null;
      notifyListeners();
      return;
    }
    state = LinkState.disconnecting;
    notifyListeners();
    await stopScan();
    await _teardown();
    state = LinkState.disconnected;
    targetRemoteId = null;
    targetName = null;
    notifyListeners();
  }

  /// 生データの保存を始める。失敗しても接続そのものは続ける（保存は付加機能）。
  Future<void> _openArchive(BleCollarDataSource src) async {
    try {
      final String dir = archiveDir != null
          ? await archiveDir!()
          : (await getApplicationDocumentsDirectory()).path;
      final FrameArchive archive = FrameArchive(dir);
      _archive = archive;
      _captureSub = src.capturedFrames.listen(archive.add);
    } on Exception catch (e) {
      debugPrint('FrameArchive を開けなかった：$e');
      _archive = null;
    }
  }

  Future<void> _closeArchive() async {
    await _captureSub?.cancel();
    _captureSub = null;
    final FrameArchive? a = _archive;
    _archive = null;
    try {
      await a?.close();
    } on FileSystemException catch (e) {
      debugPrint('FrameArchive を閉じるときに失敗：$e');
    }
  }

  Future<void> _teardown() async {
    final BleCollarDataSource? src = _source;
    _source = null;
    await _statusSub?.cancel();
    _statusSub = null;
    if (src != null) {
      try {
        // Stop the collar collecting before letting go, so it is not left
        // streaming into nothing.
        if (src.isReady) await src.stopCollecting();
      } on Exception {
        // never started, or already gone
      }
      try {
        await src.disconnect();
      } on Exception {
        // already gone
      }
    }
    // STOP の応答まで残してから閉じる。
    await _closeArchive();
  }

  /// Starts a discovery scan for the device list. Independent of connecting.
  Future<void> startScan() async {
    if (isScanning || isConnected) return;
    discovered = const <CollarScanHit>[];
    notifyListeners();
    _scanSub = scanForCollars().listen(
      (List<CollarScanHit> hits) async {
        discovered = hits;
        // Remember every collar we see, not only the ones we connect to, so the
        // list is useful before the first successful connection.
        for (final CollarScanHit h in hits) {
          await deviceStore.remember(h.remoteId, h.name);
        }
        known = await deviceStore.loadAll();
        notifyListeners();
      },
      onError: (Object e) {
        errorMessage = friendlyError(e);
        notifyListeners();
      },
      onDone: () {
        _scanSub = null;
        notifyListeners();
      },
      cancelOnError: true,
    );
    notifyListeners();
  }

  Future<void> stopScan() async {
    await _scanSub?.cancel();
    _scanSub = null;
    notifyListeners();
  }

  Future<void> rename(String remoteId, String? nickname) async {
    await deviceStore.rename(remoteId, nickname);
    await loadKnown();
  }

  Future<void> forget(String remoteId) async {
    if (targetRemoteId == remoteId && (isConnected || isBusy)) {
      await disconnect();
    }
    if (selectedRemoteId == remoteId) {
      selectedRemoteId = null;
      selectedName = null;
    }
    await deviceStore.forget(remoteId);
    await loadKnown();
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _statusSub?.cancel();
    _source?.disconnect();
    super.dispose();
  }
}

/// プラットフォームの生の例外を、言語に依存しない「原因コード」に変える。
///
/// 生の `PlatformException(startScan, bluetooth must be turned on.
/// (CBManagerStateUnknown), null, null)` を画面に出してしまっていたので、
/// 実際に出た文言に合わせて判定を足した。
///
/// 文言そのものはここでは決めない。日本語・英語・中国語の3言語があるので、
/// 表示する言葉は UI 側 (`errorText` + `AppStrings`) で選ぶ。
String friendlyError(Object e) {
  if (e is BluetoothUnavailable) {
    return switch (e.reason) {
      BluetoothUnavailableReason.off => 'bt_off',
      BluetoothUnavailableReason.unauthorized => 'bt_denied',
    };
  }
  final String s = e.toString();
  final String lower = s.toLowerCase();

  // iOS/Android が返す「オフ」系の言い回しを一括で拾う。
  if (lower.contains('must be turned on') ||
      lower.contains('bluetooth must be') ||
      lower.contains('cbmanagerstateunknown') ||
      lower.contains('cbmanagerstatepoweredoff') ||
      lower.contains('adapter is off') ||
      (lower.contains('bluetooth') && lower.contains('off'))) {
    return 'bt_off';
  }
  if (lower.contains('unauthorized') ||
      lower.contains('cbmanagerstateunauthorized') ||
      lower.contains('permission')) {
    return 'bt_denied';
  }
  if (e is TimeoutException || s.contains('no PET-Sense')) {
    return 'not_found';
  }
  if (s.contains('PET service not found')) {
    return 'wrong_device';
  }
  if (s.contains('characteristic')) {
    return 'old_firmware';
  }
  if (lower.contains('already connected') || lower.contains('busy')) {
    return 'busy';
  }
  return 'connect_failed';
}

/// T36：250 ms ごとのまとめ（[RawFrame]）から位置だけを取り出す。
/// 測位していない（品質 0）まとめは出さない。同じ位置は 1 秒に 1 回まで。
Stream<LocationFix> fixesFromFrames(Stream<RawFrame> frames, {int minGapMs = 1000}) {
  double? lastLat, lastLng;
  int lastMs = 0;
  return frames.map(SensorSample.fromRaw).where((SensorSample s) {
    if (!s.hasLocation) return false;
    final bool moved = s.lat != lastLat || s.lng != lastLng;
    if (!moved && s.rxTs - lastMs < minGapMs) return false;
    lastLat = s.lat;
    lastLng = s.lng;
    lastMs = s.rxTs;
    return true;
  }).map((SensorSample s) => LocationFix(
        point: GeoPoint(s.lat!, s.lng!),
        tMs: s.rxTs,
        accuracyM: s.estimatedAccuracyM?.round(),
        source: 'collar',
      ));
}

/// T11：250 ms ごとのまとめ（RawFrame）→ 温度。両方の値がある・値が変わったか 1 秒たったときだけ。
Stream<TempReading> tempsFromFrames(Stream<RawFrame> frames, {int minGapMs = 1000}) {
  double? lastObj, lastAmb;
  int lastMs = 0;
  return frames.map(SensorSample.fromRaw).where((SensorSample s) {
    final double? o = s.bodyTempC, a = s.ambientTempC;
    if (o == null || a == null) return false;
    final bool changed = o != lastObj || a != lastAmb;
    if (!changed && s.rxTs - lastMs < minGapMs) return false;
    lastObj = o;
    lastAmb = a;
    lastMs = s.rxTs;
    return true;
  }).map((SensorSample s) => TempReading(tMs: s.rxTs, objC: s.bodyTempC!, ambC: s.ambientTempC!, source: 'collar'));
}
