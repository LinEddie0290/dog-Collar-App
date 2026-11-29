/// Drives one labeling session: quick labels, time nudges, interval pairing, edit/
/// delete, calibration guide, collection-mode (STUB), optional collar time hooks,
/// and JSONL export via the share sheet. ChangeNotifier (same pattern as the app's
/// other controllers). Independent of collar_data — collar hooks are INJECTED and
/// optional, so labels still work (phone-UTC only) when nothing is wired.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'collar_time.dart';
import 'label_schema.dart';
import 'labeling_export.dart';
import 'labeling_session.dart';
import 'labeling_store.dart';

/// Optional hooks the app wires to the (existing) BLE link. All optional: when
/// null, the matching feature is a no-op / stub. We NEVER change collar_data.
class CollarHooks {
  const CollarHooks({this.frames, this.timeSync, this.fwVersion});

  /// Stream of received frames: collar monotonic µs + phone UTC ms at receipt.
  final Stream<({int tDevUs, int rxTsMs})>? frames;

  /// Perform a TIME_SYNC exchange and return the record (sends phone UTC to the
  /// collar — see docs). Null = unavailable; the toggle/button is then a stub.
  final Future<TimeSyncRecord?> Function()? timeSync;

  /// Collar firmware version from getCapabilities, if connected.
  final Future<String?> Function()? fwVersion;
}

/// Events that may auto-trigger a TIME_SYNC exchange. See [LabelingController.autoTimeSyncOn].
enum AutoTimeSyncTrigger { sessionStart, reconnect }

class LabelingController extends ChangeNotifier {
  LabelingController({
    required this.appVersion,
    this.hooks = const CollarHooks(),
    Future<String> Function()? baseDir,
    DateTime Function()? clock,
  })  : _now = clock ?? DateTime.now,
        store = LabelingStore(
            baseDir: baseDir ?? () async => (await getApplicationDocumentsDirectory()).path);

  final String appVersion;
  final CollarHooks hooks;
  final LabelingStore store;
  final DateTime Function() _now;

  LabelingSession? session;
  late CollarClock _clock;
  StreamSubscription<({int tDevUs, int rxTsMs})>? _frameSub;

  /// CONFIG: which events auto-run TIME_SYNC. **Default empty = opt-in only.**
  /// TIME_SYNC sends the phone's UTC to the collar (see docs), so it stays manual
  /// until hardware confirms the firmware behaviour. To switch later, just set this
  /// — no logic change:
  ///   controller.autoTimeSyncOn = {AutoTimeSyncTrigger.sessionStart, AutoTimeSyncTrigger.reconnect};
  Set<AutoTimeSyncTrigger> autoTimeSyncOn = <AutoTimeSyncTrigger>{};

  /// Whether a manual time-sync is even possible (BLE hook wired).
  bool get timeSyncAvailable => hooks.timeSync != null;

  bool get active => session != null && session!.endedUtcMs == null;
  List<LabelEvent> get labels =>
      session == null ? const <LabelEvent>[] : (List<LabelEvent>.of(session!.labels)
        ..sort((LabelEvent a, LabelEvent b) => a.phoneUtcMs.compareTo(b.phoneUtcMs)));

  int get _utcMs => _now().toUtc().millisecondsSinceEpoch;
  int _seq = 0;
  String _uid() => '${_utcMs}_${_seq++}';

  // ---- session lifecycle ---------------------------------------------------
  Future<void> start({
    required String dogId,
    required String deviceId,
    bool collectionMode = false,
  }) async {
    final DateTime now = _now();
    final String sid = '${_fmtDay(now)}-$deviceId-${(_utcMs % 0xFFFF).toRadixString(16)}';
    final LabelingSession s = LabelingSession(
      sessionId: sid,
      dogId: dogId,
      deviceId: deviceId,
      appVersion: appVersion,
      startedUtcMs: _utcMs,
      tzOffsetMin: now.timeZoneOffset.inMinutes,
      collectionMode: collectionMode,
    );
    s.fwVersion = await hooks.fwVersion?.call();
    session = s;
    _clock = CollarClock(onReboot: (RebootRecord r) {
      s.reboots.add(r);
      store.addReboot(s.sessionId, r);
      notifyListeners();
    });
    await _frameSub?.cancel();
    _frameSub = hooks.frames?.listen((({int tDevUs, int rxTsMs}) f) => _clock.onFrame(tDevUs: f.tDevUs, rxTsMs: f.rxTsMs));
    await store.writeHeader(s);
    await _maybeAutoSync(AutoTimeSyncTrigger.sessionStart);
    notifyListeners();
  }

  /// Call from the UI when the BLE link reconnects (auto-syncs iff configured).
  Future<void> onReconnect() => _maybeAutoSync(AutoTimeSyncTrigger.reconnect);

  Future<void> _maybeAutoSync(AutoTimeSyncTrigger t) async {
    if (autoTimeSyncOn.contains(t)) await timeSyncNow();
  }

  Future<void> stop() async {
    final LabelingSession? s = session;
    if (s == null) return;
    s.endedUtcMs = _utcMs;
    await store.endSession(s.sessionId, s.endedUtcMs!);
    notifyListeners();
  }

  // ---- labeling ------------------------------------------------------------
  /// Add a point label (or open an interval) now, with the collar ref if fresh.
  Future<LabelEvent> add(String labelId, {int? distanceM, String note = ''}) async {
    final LabelingSession s = session!;
    final int t = _utcMs;
    final LabelEvent e = LabelEvent(
      uid: _uid(),
      labelId: labelId,
      phoneUtcMs: t,
      distanceM: distanceM,
      collarRef: _clock.refAt(t),
      note: note,
    );
    s.labels.add(e);
    await store.addLabel(s.sessionId, e);
    notifyListeners();
    return e;
  }

  /// Close an open interval label at the current time.
  Future<void> closeInterval(LabelEvent e) async {
    if (!e.isInterval || e.endPhoneUtcMs != null) return;
    e.endPhoneUtcMs = _utcMs;
    await store.editLabel(session!.sessionId, e);
    notifyListeners();
  }

  /// Nudge a label's time by [deltaMs] (negative = earlier). Shifts the interval
  /// end with the start so the duration is preserved.
  Future<void> nudge(LabelEvent e, int deltaMs) async {
    e.phoneUtcMs += deltaMs;
    if (e.endPhoneUtcMs != null) e.endPhoneUtcMs = e.endPhoneUtcMs! + deltaMs;
    await store.editLabel(session!.sessionId, e);
    notifyListeners();
  }

  Future<void> edit(LabelEvent e, {String? labelId, int? phoneUtcMs, int? endPhoneUtcMs, int? distanceM, String? note}) async {
    if (labelId != null) e.labelId = labelId;
    if (phoneUtcMs != null) e.phoneUtcMs = phoneUtcMs;
    if (endPhoneUtcMs != null) e.endPhoneUtcMs = endPhoneUtcMs;
    if (distanceM != null) e.distanceM = distanceM;
    if (note != null) e.note = note;
    await store.editLabel(session!.sessionId, e);
    notifyListeners();
  }

  Future<void> delete(LabelEvent e) async {
    session!.labels.remove(e);
    await store.deleteLabel(session!.sessionId, e.uid);
    notifyListeners();
  }

  // ---- calibration guide ---------------------------------------------------
  /// Emit the two calibration labels at session start: a clap point, then a 5 s
  /// silence interval. The UI shows the "拍手 → 静默5秒" prompt around this.
  Future<void> runCalibration() async {
    await add(kCalibClap);
    final LabelEvent sil = await add(kCalibSilence);
    sil.endPhoneUtcMs = sil.phoneUtcMs + (kCalibSilenceSeconds * 1000).round();
    await store.editLabel(session!.sessionId, sil);
    notifyListeners();
  }

  // ---- collection mode (STUB) ----------------------------------------------
  /// Toggle "collection mode" (collar writes raw audio to its TF card). STUB:
  /// only flips a LOCAL flag and records it in the session. It deliberately does
  /// NOT send any command to the collar — the firmware record opcode is not
  /// defined yet (TODO: wire to a real PET opcode once firmware defines one; do
  /// not reuse setConfig, which would change unrelated collar state).
  Future<void> setCollectionMode(bool on) async {
    final LabelingSession? s = session;
    if (s == null) return;
    s.collectionMode = on;
    await store.writeHeader(s); // re-stamp header with the new flag
    notifyListeners();
  }

  // ---- time sync (opt-in; sends phone UTC to collar) -----------------------
  /// Manual time-sync (the opt-in button). Sends phone UTC to the collar (see docs).
  Future<void> timeSyncNow() async {
    if (hooks.timeSync == null || session == null) return;
    final TimeSyncRecord? r = await hooks.timeSync!();
    if (r != null) {
      session!.timeSyncs.add(r);
      await store.addTimeSync(session!.sessionId, r);
      notifyListeners();
    }
  }

  // ---- export --------------------------------------------------------------
  /// Write the two export files to a temp dir and open the system share sheet.
  Future<void> exportAndShare() async {
    final LabelingSession? s = session;
    if (s == null) return;
    final ExportFiles ex = buildExport(s);
    final Directory tmp = await getTemporaryDirectory();
    final File a = File('${tmp.path}/${ex.sessionJsonName}');
    final File b = File('${tmp.path}/${ex.labelsName}');
    await a.writeAsString(ex.sessionJson);
    await b.writeAsString(ex.labelsJsonl);
    await Share.shareXFiles(<XFile>[XFile(a.path), XFile(b.path)],
        subject: '${s.sessionId} labels (${s.labels.length})');
  }

  static String _fmtDay(DateTime d) {
    final DateTime u = d.toUtc();
    String two(int x) => x.toString().padLeft(2, '0');
    return '${u.year}${two(u.month)}${two(u.day)}';
  }

  /// JSON preview (used by the UI's "导出预览" + debugging).
  String labelsPreview() => session == null ? '' : buildExport(session!).labelsJsonl;
  String debugJson() => session == null ? '{}' : jsonEncode(session!.toSessionJson());

  @override
  void dispose() {
    _frameSub?.cancel();
    super.dispose();
  }
}
