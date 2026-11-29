/// Append-only persistence for labeling sessions. One `<session_id>.jsonl` per
/// session, one row per event, flushed per line so an app kill cannot lose data
/// (same approach as lib/pipeline/pipeline_store.dart). Load = replay the rows.
///
/// Pure Dart (dart:io) — no Flutter — so it is unit-testable with a temp dir.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'labeling_session.dart';

class LabelingStore {
  LabelingStore({required this.baseDir});

  /// Resolves the directory to write into (the UI passes the app documents dir).
  final Future<String> Function() baseDir;

  Future<void> _chain = Future<void>.value();

  Future<Directory> dir() async {
    final Directory d = Directory('${await baseDir()}/labeling_sessions');
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  Future<File> _file(String sessionId) async => File('${(await dir()).path}/$sessionId.jsonl');

  /// Append one row; never throws into the caller (persistence is best-effort but
  /// serialized so rows can't interleave). Returns when the write settles.
  Future<void> _append(String sessionId, Map<String, Object?> row) {
    final Future<void> job = _chain.then((_) async {
      final File f = await _file(sessionId);
      await f.writeAsString('${jsonEncode(row)}\n', mode: FileMode.append, flush: true);
    });
    _chain = job.catchError((Object _) {});
    return _chain;
  }

  Future<void> writeHeader(LabelingSession s) => _append(s.sessionId, s.headerRow());
  Future<void> addLabel(String sessionId, LabelEvent e) => _append(sessionId, e.toStoreRow('label'));
  Future<void> editLabel(String sessionId, LabelEvent e) => _append(sessionId, e.toStoreRow('label_edit'));
  Future<void> deleteLabel(String sessionId, String uid) =>
      _append(sessionId, <String, Object?>{'rec': 'label_delete', 'label_uid': uid});
  Future<void> addTimeSync(String sessionId, TimeSyncRecord t) =>
      _append(sessionId, <String, Object?>{'rec': 'timesync', ...t.toJson()});
  Future<void> addReboot(String sessionId, RebootRecord r) =>
      _append(sessionId, <String, Object?>{'rec': 'collar_reboot', ...r.toJson()});
  Future<void> endSession(String sessionId, int endedUtcMs) =>
      _append(sessionId, <String, Object?>{'rec': 'session_end', 'ended_utc_ms': endedUtcMs});

  /// Replay a session file into a LabelingSession. Returns null if absent/empty.
  Future<LabelingSession?> load(String sessionId) async {
    final File f = await _file(sessionId);
    if (!f.existsSync()) return null;
    return _replay(const LineSplitter().convert(await f.readAsString()));
  }

  Future<List<String>> listSessionIds() async {
    final Directory d = await dir();
    return d
        .listSync()
        .whereType<File>()
        .where((File f) => f.path.endsWith('.jsonl'))
        .map((File f) => f.uri.pathSegments.last.replaceAll('.jsonl', ''))
        .toList()
      ..sort();
  }

  static LabelingSession? _replay(List<String> lines) {
    LabelingSession? s;
    final Map<String, LabelEvent> byUid = <String, LabelEvent>{};
    for (final String line in lines) {
      if (line.trim().isEmpty) continue;
      final Map<String, Object?> m = jsonDecode(line) as Map<String, Object?>;
      switch (m['rec']) {
        case 'session':
          s = LabelingSession(
            sessionId: m['session_id'] as String,
            dogId: (m['dog_id'] as String?) ?? '',
            deviceId: (m['device_id'] as String?) ?? '',
            appVersion: (m['app_version'] as String?) ?? '',
            startedUtcMs: (m['started_utc_ms'] as num).toInt(),
            fwVersion: m['fw_version'] as String?,
            tzOffsetMin: (m['tz_offset_min'] as num?)?.toInt() ?? 0,
            collectionMode: (m['collection_mode'] as bool?) ?? false,
          );
        case 'label':
          final LabelEvent e = LabelEvent.fromStoreRow(m);
          byUid[e.uid] = e;
          s?.labels.add(e);
        case 'label_edit':
          final LabelEvent? e = byUid[m['label_uid']];
          if (e != null) {
            e.labelId = m['label_id'] as String;
            e.phoneUtcMs = (m['phone_utc_ms'] as num).toInt();
            e.endPhoneUtcMs = (m['end_phone_utc_ms'] as num?)?.toInt();
            e.distanceM = (m['distance_m'] as num?)?.toInt();
            e.collarRef = CollarRef.fromJson(m['collar_ref'] as Map<String, Object?>?);
            e.note = (m['note'] as String?) ?? '';
          }
        case 'label_delete':
          final String uid = m['label_uid'] as String;
          byUid.remove(uid);
          s?.labels.removeWhere((LabelEvent x) => x.uid == uid);
        case 'timesync':
          s?.timeSyncs.add(TimeSyncRecord.fromJson(m));
        case 'collar_reboot':
          s?.reboots.add(RebootRecord.fromJson(m));
        case 'session_end':
          s?.endedUtcMs = (m['ended_utc_ms'] as num).toInt();
      }
    }
    return s;
  }
}
