/// Persistence for measurements: append-only JSONL in the app's documents
/// directory.
///
/// Why not SQLite: this needs no new dependency (`path_provider` is already
/// here), the volume is tiny — one line per measurement, a few hundred bytes —
/// and a plain text file can be copied off the phone and read by anyone,
/// including a vet's spreadsheet. The schema carries a version number so a move
/// to SQLite later is a migration rather than a rewrite.
///
/// Append-only matters: a measurement is a record of something that happened,
/// so editing history is not a feature. Notes are the exception and are applied
/// by rewriting the file.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'measurement_record.dart';

class MeasurementStore {
  MeasurementStore({this.fileName = 'measurements.jsonl'});

  final String fileName;
  File? _file;

  Future<File> _open() async {
    if (_file != null) return _file!;
    final Directory dir = await getApplicationDocumentsDirectory();
    final File f = File('${dir.path}/$fileName');
    if (!await f.exists()) {
      await f.create(recursive: true);
    }
    _file = f;
    return f;
  }

  /// Where the file lives, for a "share this with your vet" action.
  Future<String> get path async => (await _open()).path;

  Future<void> save(MeasurementRecord r) async {
    final File f = await _open();
    await f.writeAsString('${jsonEncode(r.toJson())}\n',
        mode: FileMode.append, flush: true);
  }

  /// 波形画像を置くサブフォルダ名。JSONL 本体とは別ファイルにする理由は
  /// クラス冒頭のコメント参照(1行を数百バイトに保つため)。
  static const String _rhythmStripsDirName = 'rhythm_strips';

  Future<Directory> _rhythmStripsDir() async {
    final Directory docs = await getApplicationDocumentsDirectory();
    final Directory dir = Directory('${docs.path}/$_rhythmStripsDirName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// 波形画像を保存し、レコードに書く相対パス('rhythm_strips/xxx.png')を
  /// 返す。
  Future<String> saveRhythmStripPng(String id, Uint8List bytes) async {
    final Directory dir = await _rhythmStripsDir();
    final File f = File('${dir.path}/$id.png');
    await f.writeAsBytes(bytes, flush: true);
    return '$_rhythmStripsDirName/$id.png';
  }

  /// [MeasurementRecord.rhythmStripFile] が指すファイルを開く。無い、
  /// または消えていれば null(古い記録、または書き出しに失敗した記録)。
  Future<File?> resolveRhythmStrip(MeasurementRecord r) async {
    final String? rel = r.rhythmStripFile;
    if (rel == null) return null;
    final Directory docs = await getApplicationDocumentsDirectory();
    final File f = File('${docs.path}/$rel');
    return await f.exists() ? f : null;
  }

  /// レコード削除にあわせて画像も消す。JSONL 側だけ消すと、消したはずの
  /// 記録の画像だけがディスクに残り続ける。
  Future<void> _deleteRhythmStrip(MeasurementRecord r) async {
    final File? f = await resolveRhythmStrip(r);
    if (f == null) return;
    try {
      await f.delete();
    } on Exception {
      // 消せなくても致命的ではない。JSONL からは消えているので一覧には
      // 出ない。
    }
  }

  /// Newest first. A corrupt line is skipped rather than failing the whole
  /// read — one bad write should not cost the user their history.
  Future<List<MeasurementRecord>> loadAll() async {
    final File f = await _open();
    final List<String> lines = await f.readAsLines();
    final List<MeasurementRecord> out = <MeasurementRecord>[];
    for (final String line in lines) {
      if (line.trim().isEmpty) continue;
      try {
        final Object? j = jsonDecode(line);
        if (j is Map<String, dynamic>) {
          out.add(MeasurementRecord.fromJson(j));
        }
      } on FormatException {
        continue;
      }
    }
    out.sort((MeasurementRecord a, MeasurementRecord b) =>
        b.startedAt.compareTo(a.startedAt));
    return out;
  }

  /// Adds or replaces the recorded conditions on an existing record.
  /// Each parameter left null keeps the record's current value — this is an
  /// update, not a reset, since the dialog may be reopened to fill in only
  /// what was missing (e.g. the hand-counted reference added after the fact).
  Future<void> annotate(
    String id, {
    String? note,
    String? posture,
    String? position,
    String? pressure,
    bool? panting,
    String? recentActivity,
    double? referenceBpm,
  }) async {
    final List<MeasurementRecord> all = await loadAll();
    final File f = await _open();
    final StringBuffer sb = StringBuffer();
    for (final MeasurementRecord r in all.reversed) {
      final MeasurementRecord out = r.id == id
          ? MeasurementRecord(
              id: r.id,
              startedAt: r.startedAt,
              durationSeconds: r.durationSeconds,
              quality: r.quality,
              heartRateBpm: r.heartRateBpm,
              heartRateConfidence: r.heartRateConfidence,
              respirationPerMin: r.respirationPerMin,
              bodyTempC: r.bodyTempC,
              sdnnMs: r.sdnnMs,
              rmssdMs: r.rmssdMs,
              beatIntervalCvPercent: r.beatIntervalCvPercent,
              beatCount: r.beatCount,
              sampleCount: r.sampleCount,
              gapCount: r.gapCount,
              receiveErrors: r.receiveErrors,
              imuRateHz: r.imuRateHz,
              note: note ?? r.note,
              posture: posture ?? r.posture,
              position: position ?? r.position,
              pressure: pressure ?? r.pressure,
              panting: panting ?? r.panting,
              recentActivity: recentActivity ?? r.recentActivity,
              referenceBpm: referenceBpm ?? r.referenceBpm,
              beatIntervalsMs: r.beatIntervalsMs,
              rhythmStripFile: r.rhythmStripFile,
              ecgTrialHrBpm: r.ecgTrialHrBpm,
              bpTrialSbp: r.bpTrialSbp,
              bpTrialDbp: r.bpTrialDbp,
            )
          : r;
      sb.writeln(jsonEncode(out.toJson()));
    }
    await f.writeAsString(sb.toString(), flush: true);
  }

  /// T44：測定のあとに計算した心電図・血圧（试用）を記録に書き足す。NaN は null にする（JSON に書けないため）。
  Future<void> setEcgBpTrial(String id, {double? ecgHrBpm, double? sbp, double? dbp}) async {
    double? ok(double? v) => v == null || !v.isFinite ? null : v;
    final List<MeasurementRecord> all = await loadAll();
    final File f = await _open();
    final StringBuffer sb = StringBuffer();
    for (final MeasurementRecord r in all.reversed) {
      final MeasurementRecord out =
          r.id == id ? r.withEcgBpTrial(ecgHrBpm: ok(ecgHrBpm), sbp: ok(sbp), dbp: ok(dbp)) : r;
      sb.writeln(jsonEncode(out.toJson()));
    }
    await f.writeAsString(sb.toString(), flush: true);
  }

  Future<void> delete(String id) async {
    final List<MeasurementRecord> all = await loadAll();
    final File f = await _open();
    final StringBuffer sb = StringBuffer();
    for (final MeasurementRecord r in all.reversed) {
      if (r.id == id) {
        await _deleteRhythmStrip(r);
        continue;
      }
      sb.writeln(jsonEncode(r.toJson()));
    }
    await f.writeAsString(sb.toString(), flush: true);
  }

  /// CSV for a vet or a spreadsheet.
  ///
  /// The quality columns are not optional extras — they are what lets a reader
  /// tell a solid 120 bpm from a guess, so they sit right next to the value.
  Future<String> exportCsv({String? petName}) async {
    final List<MeasurementRecord> all = await loadAll();
    final StringBuffer sb = StringBuffer();
    if (petName != null && petName.isNotEmpty) {
      sb.writeln('# pet,$petName');
    }
    sb.writeln('# 測定方法: 首輪の加速度センサーによる心弾動（心臓の機械的な'
        '振動）。心電図ではありません。不整脈の診断には使えません。');
    sb.writeln('# 品質: good=信頼できる / fair=参考値 / unusable=算出不可');
    sb.writeln('# SDNN・RMSSD は機械振動由来のため、心電図の基準値とは'
        '比較できません。同一個体の履歴比較にのみ使用してください。');
    sb.writeln([
      '日時',
      '測定秒数',
      '心拍(bpm)',
      '呼吸(回/分)',
      '体温(C)',
      '品質',
      '信頼度',
      '検出拍数',
      '拍間隔ばらつき(%)',
      'SDNN(ms)',
      'RMSSD(ms)',
      '取りこぼし',
      '受信エラー',
      'サンプリング(Hz)',
      '姿勢',
      'パンティング',
      '直前1分の活動',
      '位置',
      '押し当て',
      '手動計数(bpm)',
      '手動計数との差(%)',
      'メモ',
    ].join(','));
    String q(Object? v) {
      if (v == null) return '';
      final String s = v.toString();
      return s.contains(',') || s.contains('"')
          ? '"${s.replaceAll('"', '""')}"'
          : s;
    }
    String n(double? v, [int digits = 1]) =>
        v == null ? '' : v.toStringAsFixed(digits);

    for (final MeasurementRecord r in all) {
      sb.writeln([
        q(r.startedAt.toIso8601String()),
        n(r.durationSeconds, 0),
        n(r.heartRateBpm),
        n(r.respirationPerMin),
        n(r.bodyTempC),
        r.quality,
        n(r.heartRateConfidence, 2),
        r.beatCount,
        n(r.beatIntervalCvPercent),
        n(r.sdnnMs),
        n(r.rmssdMs),
        r.gapCount,
        r.receiveErrors,
        r.imuRateHz ?? '',
        q(r.posture),
        r.panting == null ? '' : (r.panting! ? '有' : '無'),
        q(r.recentActivity),
        q(r.position),
        q(r.pressure),
        n(r.referenceBpm, 0),
        n(r.referenceDeltaPercent),
        q(r.note),
      ].join(','));
    }
    return sb.toString();
  }

  /// Simple aggregate for a trend line: daily mean heart rate, oldest first.
  /// Unusable measurements are excluded — averaging in a non-measurement would
  /// be worse than having a gap in the chart.
  Future<List<({DateTime day, double meanBpm, int count})>> dailyMeans() async {
    final List<MeasurementRecord> all = await loadAll();
    final Map<String, List<double>> byDay = <String, List<double>>{};
    for (final MeasurementRecord r in all) {
      if (!r.isUsable) continue;
      final DateTime d = r.startedAt;
      final String key =
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      byDay.putIfAbsent(key, () => <double>[]).add(r.heartRateBpm!);
    }
    final List<({DateTime day, double meanBpm, int count})> out = <({DateTime day, double meanBpm, int count})>[];
    final List<String> keys = byDay.keys.toList()..sort();
    for (final String k in keys) {
      final List<double> vs = byDay[k]!;
      out.add((
        day: DateTime.parse(k),
        meanBpm: vs.reduce((a, b) => a + b) / vs.length,
        count: vs.length,
      ));
    }
    return out;
  }
}
