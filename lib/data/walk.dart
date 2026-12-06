/// 散歩記録：飼い主のスマホの GPS で取ったルートと、距離・時間・速さ。
///
/// 陪伴モード（首輪とスマホがつながっている）では首輪の GPS は切って、スマホの位置を使う（D-072）。
/// 始め・終わりはボタン（自動はあとで）。座標は WGS84 のまま持つ（地図に描く直前に GCJ-02 にする、collar_geo の約束）。
/// 数字（精度・速さのしきい値）は仮。
library;

import 'dart:convert';
import 'dart:io';

import 'package:collar_geo/collar_geo.dart';
import 'package:path_provider/path_provider.dart';

const double walkMaxAccuracyM = 30; // 誤差がこれより大きい点は捨てる
const double walkMaxSpeedMps = 10; // これより速い移動は跳んだ点（人が走っても 10 m/s は超えない）
const double walkMinStepM = 3; // 前の点から 3 m 未満は距離に足さない（止まっている間のふらつき）
const int walkMinSaveSeconds = 60; // これより短く、ほとんど動いていない散歩は保存しない
const double walkMinSaveDistanceM = 20;

class WalkPoint {
  const WalkPoint({required this.tMs, required this.lat, required this.lng, this.accM});

  final int tMs;
  final double lat;
  final double lng;
  final double? accM; // 誤差（m）。分からなければ null

  GeoPoint get point => GeoPoint(lat, lng);

  bool get usable => lat.isFinite && lng.isFinite && (accM == null || accM! <= walkMaxAccuracyM);

  /// JSON は短く：[t, lat, lng, acc]
  List<Object?> toJson() => <Object?>[tMs, lat, lng, accM == null ? null : (accM! * 10).round() / 10];

  static WalkPoint? fromJson(Object? j) {
    if (j is! List || j.length < 3 || j[0] is! num || j[1] is! num || j[2] is! num) return null;
    return WalkPoint(
      tMs: (j[0] as num).toInt(),
      lat: (j[1] as num).toDouble(),
      lng: (j[2] as num).toDouble(),
      accM: j.length > 3 && j[3] is num ? (j[3] as num).toDouble() : null,
    );
  }
}

class WalkStats {
  const WalkStats({required this.distanceM, required this.durationS, required this.route});

  final double distanceM;
  final int durationS;

  /// 地図に描く点（捨てた点を除いたもの）。
  final List<GeoPoint> route;

  /// 平均の速さ（km/h）。距離か時間がなければ null。
  double? get avgKmh => durationS <= 0 || distanceM < 1 ? null : distanceM / durationS * 3.6;

  /// ペース（1 km あたりの秒）。50 m 歩くまでは出さない（数字が暴れるので）。
  double? get paceSPerKm => distanceM < 50 || durationS <= 0 ? null : durationS / (distanceM / 1000);
}

/// 点 → 距離・ルート。時間は始め〜終わり（[startMs]〜[endMs]）。
WalkStats summarizeWalk(List<WalkPoint> points, {required int startMs, required int endMs}) {
  final List<GeoPoint> route = <GeoPoint>[];
  double dist = 0;
  WalkPoint? prev; // 最後に残した点
  WalkPoint? anchor; // 距離を測る起点（3 m 動くまで動かさない）
  for (final WalkPoint p in points) {
    if (!p.usable) continue;
    if (prev != null) {
      final double dt = (p.tMs - prev.tMs) / 1000;
      if (dt <= 0) continue;
      if (distanceMeters(prev.point, p.point) / dt > walkMaxSpeedMps) continue; // 跳んだ点
    }
    prev = p;
    route.add(p.point);
    if (anchor == null) {
      anchor = p;
      continue;
    }
    final double d = distanceMeters(anchor.point, p.point);
    if (d >= walkMinStepM) {
      dist += d;
      anchor = p;
    }
  }
  final int dur = endMs > startMs ? ((endMs - startMs) / 1000).round() : 0;
  return WalkStats(distanceM: dist, durationS: dur, route: route);
}

class WalkRecord {
  WalkRecord({required this.startMs, required this.endMs, required this.points, String? id})
      : id = id ?? startMs.toString();

  final String id;
  final int startMs;
  final int endMs;
  final List<WalkPoint> points;

  late final WalkStats stats = summarizeWalk(points, startMs: startMs, endMs: endMs);

  DateTime get start => DateTime.fromMillisecondsSinceEpoch(startMs);

  /// 短すぎ・ほとんど動いていない（押し間違いなど）。
  bool get tooShort => stats.durationS < walkMinSaveSeconds && stats.distanceM < walkMinSaveDistanceM;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schema': 1,
        'id': id,
        'start_ms': startMs,
        'end_ms': endMs,
        'distance_m': (stats.distanceM * 10).round() / 10, // 一覧を開くたびに計算し直さなくても読めるように
        'points': <Object?>[for (final WalkPoint p in points) p.toJson()],
      };

  static WalkRecord? fromJson(Map<String, dynamic> j) {
    final Object? s = j['start_ms'], e = j['end_ms'];
    if (s is! num || e is! num) return null;
    final Object? pts = j['points'];
    return WalkRecord(
      id: j['id']?.toString(),
      startMs: s.toInt(),
      endMs: e.toInt(),
      points: <WalkPoint>[
        if (pts is List)
          for (final Object? p in pts)
            if (WalkPoint.fromJson(p) case final WalkPoint w) w,
      ],
    );
  }
}

/// 1 行 1 散歩の JSONL（Documents/walks.jsonl）。
class WalkStore {
  WalkStore({this.fileName = 'walks.jsonl', Future<Directory> Function()? dir})
      : _dir = dir ?? getApplicationDocumentsDirectory;

  final String fileName;
  final Future<Directory> Function() _dir;
  File? _file;

  Future<File> _open() async {
    if (_file != null) return _file!;
    final File f = File('${(await _dir()).path}/$fileName');
    if (!await f.exists()) await f.create(recursive: true);
    return _file = f;
  }

  /// 新しいものが先。
  Future<List<WalkRecord>> loadAll() async {
    final File f = await _open();
    final List<WalkRecord> out = <WalkRecord>[];
    for (final String line in await f.readAsLines()) {
      if (line.trim().isEmpty) continue;
      try {
        final Object? j = jsonDecode(line);
        if (j is Map<String, dynamic>) {
          if (WalkRecord.fromJson(j) case final WalkRecord r) out.add(r);
        }
      } on FormatException {
        continue;
      }
    }
    out.sort((WalkRecord a, WalkRecord b) => b.startMs.compareTo(a.startMs));
    return out;
  }

  Future<void> save(WalkRecord r) async {
    final File f = await _open();
    await f.writeAsString('${jsonEncode(r.toJson())}\n', mode: FileMode.append, flush: true);
  }

  Future<void> delete(String id) async {
    final List<WalkRecord> all = await loadAll();
    final File f = await _open();
    final StringBuffer sb = StringBuffer();
    for (final WalkRecord r in all.reversed) {
      if (r.id != id) sb.writeln(jsonEncode(r.toJson()));
    }
    await f.writeAsString(sb.toString(), flush: true);
  }
}

// ---- 表示（安全タブは中国語だけ）

String walkDistanceText(double m) => m < 1000 ? '${m.round()} 米' : '${(m / 1000).toStringAsFixed(2)} 公里';

String walkDurationText(int s) {
  final int h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// 例：12'30"/公里。出せなければ --。
String walkPaceText(double? sPerKm) {
  if (sPerKm == null || !sPerKm.isFinite) return '--';
  final int s = sPerKm.round();
  return '${s ~/ 60}\'${(s % 60).toString().padLeft(2, '0')}"/公里';
}

String walkSpeedText(double? kmh) => kmh == null ? '--' : '${kmh.toStringAsFixed(1)} 公里/时';
