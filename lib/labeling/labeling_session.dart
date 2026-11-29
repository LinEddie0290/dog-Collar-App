/// In-memory models for a labeling session + their JSON wire form (collar.labels/0.1).
/// Pure Dart (no Flutter) — unit-testable. See docs/LABELS_SCHEMA.md.
library;

import 'label_schema.dart';

/// Collar time reference captured with a label (null when BLE link was down —
/// NEVER a stale value passed off as fresh).
class CollarRef {
  const CollarRef({required this.tDevUs, required this.frameRxTsMs, required this.linkAgeMs});

  final int tDevUs; // collar monotonic µs of the last frame before the label
  final int frameRxTsMs; // phone UTC ms when that frame was received
  final int linkAgeMs; // phoneUtcMs - frameRxTsMs

  Map<String, Object?> toJson() =>
      <String, Object?>{'t_dev_us': tDevUs, 'frame_rx_ts_ms': frameRxTsMs, 'link_age_ms': linkAgeMs};

  static CollarRef? fromJson(Map<String, Object?>? j) => j == null
      ? null
      : CollarRef(
          tDevUs: (j['t_dev_us'] as num).toInt(),
          frameRxTsMs: (j['frame_rx_ts_ms'] as num).toInt(),
          linkAgeMs: (j['link_age_ms'] as num).toInt());
}

/// One label. `uid` is app-local (for edit/delete), not exported.
class LabelEvent {
  LabelEvent({
    required this.uid,
    required this.labelId,
    required this.phoneUtcMs,
    this.endPhoneUtcMs,
    this.distanceM,
    this.collarRef,
    this.note = '',
  });

  final String uid;
  String labelId;
  int phoneUtcMs; // point: instant; interval: start
  int? endPhoneUtcMs; // interval only
  int? distanceM; // other_dog distance
  CollarRef? collarRef;
  String note;

  LabelDef get def => kLabelById[labelId]!;
  bool get isInterval => def.isInterval;
  bool get intervalOpen => isInterval && endPhoneUtcMs == null;

  /// Exported form (labels.jsonl). type7/source/kind are derived from the frozen schema.
  Map<String, Object?> toExportJson() => <String, Object?>{
        'label_id': labelId,
        'kind': def.isInterval ? 'interval' : 'point',
        'phone_utc_ms': phoneUtcMs,
        'end_phone_utc_ms': endPhoneUtcMs,
        'type7': def.type7,
        'source': sourceWire(def.source),
        'distance_m': distanceM,
        'collar_ref': collarRef?.toJson(),
        'note': note,
      };

  /// Internal persistence row (append-only store).
  Map<String, Object?> toStoreRow(String rec) => <String, Object?>{
        'rec': rec,
        'label_uid': uid,
        'label_id': labelId,
        'phone_utc_ms': phoneUtcMs,
        'end_phone_utc_ms': endPhoneUtcMs,
        'distance_m': distanceM,
        'collar_ref': collarRef?.toJson(),
        'note': note,
      };

  static LabelEvent fromStoreRow(Map<String, Object?> m) => LabelEvent(
        uid: m['label_uid'] as String,
        labelId: m['label_id'] as String,
        phoneUtcMs: (m['phone_utc_ms'] as num).toInt(),
        endPhoneUtcMs: (m['end_phone_utc_ms'] as num?)?.toInt(),
        distanceM: (m['distance_m'] as num?)?.toInt(),
        collarRef: CollarRef.fromJson(m['collar_ref'] as Map<String, Object?>?),
        note: (m['note'] as String?) ?? '',
      );
}

class TimeSyncRecord {
  const TimeSyncRecord({
    required this.sentUtcMs,
    required this.hostUnixUs,
    required this.recvUtcMs,
    required this.deviceRxUs,
    required this.deviceTxUs,
  });
  final int sentUtcMs, hostUnixUs, recvUtcMs, deviceRxUs, deviceTxUs;

  Map<String, Object?> toJson() => <String, Object?>{
        'sent_utc_ms': sentUtcMs,
        'host_unix_us': hostUnixUs,
        'recv_utc_ms': recvUtcMs,
        'device_rx_us': deviceRxUs,
        'device_tx_us': deviceTxUs,
      };
  static TimeSyncRecord fromJson(Map<String, Object?> j) => TimeSyncRecord(
        sentUtcMs: (j['sent_utc_ms'] as num).toInt(),
        hostUnixUs: (j['host_unix_us'] as num).toInt(),
        recvUtcMs: (j['recv_utc_ms'] as num).toInt(),
        deviceRxUs: (j['device_rx_us'] as num).toInt(),
        deviceTxUs: (j['device_tx_us'] as num).toInt(),
      );
}

class RebootRecord {
  const RebootRecord({required this.detectedUtcMs, required this.prevTDevUs, required this.newTDevUs});
  final int detectedUtcMs, prevTDevUs, newTDevUs;
  Map<String, Object?> toJson() => <String, Object?>{
        'detected_utc_ms': detectedUtcMs,
        'prev_t_dev_us': prevTDevUs,
        'new_t_dev_us': newTDevUs,
      };
  static RebootRecord fromJson(Map<String, Object?> j) => RebootRecord(
        detectedUtcMs: (j['detected_utc_ms'] as num).toInt(),
        prevTDevUs: (j['prev_t_dev_us'] as num).toInt(),
        newTDevUs: (j['new_t_dev_us'] as num).toInt(),
      );
}

class LabelingSession {
  LabelingSession({
    required this.sessionId,
    required this.dogId,
    required this.deviceId,
    required this.appVersion,
    required this.startedUtcMs,
    this.fwVersion,
    this.tzOffsetMin = 0,
    this.collectionMode = false,
  });

  final String sessionId;
  final String dogId;
  final String deviceId;
  final String appVersion;
  final int startedUtcMs;
  String? fwVersion;
  int tzOffsetMin;
  bool collectionMode;
  int? endedUtcMs;

  final List<LabelEvent> labels = <LabelEvent>[];
  final List<TimeSyncRecord> timeSyncs = <TimeSyncRecord>[];
  final List<RebootRecord> reboots = <RebootRecord>[];

  Map<String, Object?> headerRow() => <String, Object?>{
        'rec': 'session',
        'schema': kLabelSchema,
        'app_version': appVersion,
        'session_id': sessionId,
        'dog_id': dogId,
        'device_id': deviceId,
        'fw_version': fwVersion,
        'started_utc_ms': startedUtcMs,
        'tz_offset_min': tzOffsetMin,
        'collection_mode': collectionMode,
      };

  /// session.json export (header + logs).
  Map<String, Object?> toSessionJson() => <String, Object?>{
        'schema': kLabelSchema,
        'app_version': appVersion,
        'session_id': sessionId,
        'dog_id': dogId,
        'device_id': deviceId,
        'fw_version': fwVersion,
        'started_utc_ms': startedUtcMs,
        'ended_utc_ms': endedUtcMs,
        'collection_mode': collectionMode,
        'tz_offset_min': tzOffsetMin,
        'time_syncs': <Map<String, Object?>>[for (final TimeSyncRecord t in timeSyncs) t.toJson()],
        'collar_reboots': <Map<String, Object?>>[for (final RebootRecord r in reboots) r.toJson()],
      };
}
