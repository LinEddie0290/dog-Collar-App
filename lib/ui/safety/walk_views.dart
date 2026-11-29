/// 散歩記録の画面：安全タブのカード・過去の散歩の一覧・1 回の散歩（ルート・距離・時間・速さ）。文言は中国語だけ。
library;

import 'dart:math' as math;

import 'package:collar_geo/collar_geo.dart';
import 'package:flutter/material.dart';

import '../../data/walk.dart';
import '../../state/walk_controller.dart';
import '../amap_init.dart';
import '../amap_provider.dart';
import '../home/water_background.dart';
import '../home/water_style.dart';

const List<String> _weekday = <String>['一', '二', '三', '四', '五', '六', '日'];
String _two(int v) => v.toString().padLeft(2, '0');
String _hm(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';
String _md(DateTime t) => '${_two(t.month)}/${_two(t.day)}（周${_weekday[t.weekday - 1]}）';

/// 安全タブのカード：開始・記録中（時間・距離・速さ）・終了。
class WalkCard extends StatelessWidget {
  const WalkCard({super.key, required this.controller, this.clock = DateTime.now});

  final WalkController controller;
  final DateTime Function() clock;

  Future<void> _stop(BuildContext context) async {
    final WalkRecord? r = await controller.stop();
    if (r != null && context.mounted) {
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (BuildContext _) => WalkDetailPage(controller: controller, record: r),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, Widget? _) {
        final WalkController c = controller;
        final List<Widget> children = <Widget>[];
        if (c.recording) {
          final WalkStats st = c.live;
          children.addAll(<Widget>[
            Row(children: <Widget>[
              const Icon(Icons.directions_walk, color: WaterColors.aqua),
              const SizedBox(width: 6),
              const Text('散步中', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: WaterColors.text)),
              const Spacer(),
              Text(walkDurationText(c.elapsedS),
                  key: const ValueKey<String>('walk-elapsed'),
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: WaterColors.text)),
            ]),
            const SizedBox(height: 10),
            Row(children: <Widget>[
              Expanded(child: _Stat('距离', walkDistanceText(st.distanceM), key: const ValueKey<String>('walk-live-distance'))),
              Expanded(child: _Stat('配速', walkPaceText(st.paceSPerKm))),
              Expanded(child: _Stat('速度', walkSpeedText(st.avgKmh))),
            ]),
            const SizedBox(height: 6),
            Text(c.points.isEmpty ? '在等手机的位置…' : '收到位置 ${c.points.length} 次（锁屏也继续记录）',
                style: const TextStyle(fontSize: 11, color: WaterColors.sub)),
            const SizedBox(height: 10),
            FilledButton.icon(
              key: const ValueKey<String>('walk-stop'),
              onPressed: () => _stop(context),
              style: FilledButton.styleFrom(backgroundColor: WaterColors.alert),
              icon: const Icon(Icons.stop),
              label: const Text('结束散步'),
            ),
          ]);
        } else {
          final ({int count, double distanceM}) t = c.today(clock());
          children.addAll(<Widget>[
            Row(children: <Widget>[
              const Icon(Icons.directions_walk, color: WaterColors.aqua),
              const SizedBox(width: 6),
              const Text('散步', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: WaterColors.text)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                    t.count == 0 ? '今天还没有散步记录' : '今天 ${t.count} 次・${walkDistanceText(t.distanceM)}',
                    key: const ValueKey<String>('walk-today'),
                    style: const TextStyle(fontSize: 12, color: WaterColors.sub)),
              ),
            ]),
            const SizedBox(height: 10),
            FilledButton.icon(
              key: const ValueKey<String>('walk-start'),
              onPressed: c.starting ? null : c.start,
              icon: const Icon(Icons.play_arrow),
              label: Text(c.starting ? '准备中…' : '开始散步'),
            ),
            if (c.history.isNotEmpty)
              TextButton(
                key: const ValueKey<String>('walk-history'),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (BuildContext _) => WalkHistoryPage(controller: c),
                )),
                child: Text('以前的散步（${c.history.length} 次）'),
              ),
          ]);
        }
        if (c.error != null) {
          children.add(Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(c.error!, key: const ValueKey<String>('walk-error'), style: const TextStyle(fontSize: 12, color: WaterColors.alert)),
          ));
        }
        if (c.message != null && !c.recording) {
          children.add(Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(c.message!, key: const ValueKey<String>('walk-message'), style: const TextStyle(fontSize: 12, color: WaterColors.sub)),
          ));
        }
        return Container(
          key: const ValueKey<String>('walk-card'),
          padding: const EdgeInsets.all(14),
          decoration: glassCard(),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        );
      },
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.label, this.value, {super.key});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: const TextStyle(fontSize: 11, color: WaterColors.sub)),
          const SizedBox(height: 2),
          Text(value, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: WaterColors.text)),
        ],
      );
}

PreferredSizeWidget _bar(String title, {List<Widget>? actions}) => AppBar(
      title: Text(title, style: const TextStyle(fontSize: 17, color: WaterColors.text)),
      backgroundColor: WaterColors.bgTop,
      surfaceTintColor: Colors.transparent,
      foregroundColor: WaterColors.text,
      actions: actions,
    );

/// 過去の散歩（日ごと）。
class WalkHistoryPage extends StatelessWidget {
  const WalkHistoryPage({super.key, required this.controller});
  final WalkController controller;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: WaterColors.bgTop,
      appBar: _bar('以前的散步'),
      body: WaterBackground(
        child: AnimatedBuilder(
          animation: controller,
          builder: (BuildContext context, Widget? _) {
            final Map<String, List<WalkRecord>> byDay = <String, List<WalkRecord>>{};
            for (final WalkRecord r in controller.history) {
              byDay.putIfAbsent(_md(r.start), () => <WalkRecord>[]).add(r);
            }
            if (byDay.isEmpty) {
              return const Center(child: Text('还没有散步记录', style: TextStyle(color: WaterColors.sub)));
            }
            return ListView(
              key: const ValueKey<String>('walk-history-page'),
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
              children: <Widget>[
                for (final MapEntry<String, List<WalkRecord>> day in byDay.entries) ...<Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 6),
                    child: Text(
                      '${day.key}  ${day.value.length} 次・'
                      '${walkDistanceText(day.value.fold<double>(0, (double a, WalkRecord r) => a + r.stats.distanceM))}',
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: WaterColors.sub),
                    ),
                  ),
                  Container(
                    decoration: glassCard(radius: 16),
                    child: Column(children: <Widget>[
                      for (final WalkRecord r in day.value)
                        ListTile(
                          key: ValueKey<String>('walk-row-${r.id}'),
                          title: Text(
                              '${_hm(r.start)}–${_hm(DateTime.fromMillisecondsSinceEpoch(r.endMs))}　${walkDistanceText(r.stats.distanceM)}',
                              style: const TextStyle(fontSize: 14, color: WaterColors.text)),
                          subtitle: Text('${walkDurationText(r.stats.durationS)}　配速 ${walkPaceText(r.stats.paceSPerKm)}',
                              style: const TextStyle(fontSize: 12, color: WaterColors.sub)),
                          trailing: const Icon(Icons.chevron_right, color: WaterColors.sub),
                          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (BuildContext _) => WalkDetailPage(controller: controller, record: r),
                          )),
                        ),
                    ]),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 1 回の散歩：ルート・距離・時間・速さ。
class WalkDetailPage extends StatelessWidget {
  const WalkDetailPage({super.key, required this.controller, required this.record});
  final WalkController controller;
  final WalkRecord record;

  Future<void> _delete(BuildContext context) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext c) => AlertDialog(
        content: const Text('删除这次散步的记录？删除后不能恢复。'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          TextButton(
              key: const ValueKey<String>('walk-delete-ok'),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('删除', style: TextStyle(color: WaterColors.alert))),
        ],
      ),
    );
    if (ok != true) return;
    await controller.delete(record.id);
    if (context.mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final WalkStats st = record.stats;
    return Scaffold(
      backgroundColor: WaterColors.bgTop,
      appBar: _bar('${_md(record.start)} ${_hm(record.start)} 的散步', actions: <Widget>[
        IconButton(
            key: const ValueKey<String>('walk-delete'),
            onPressed: () => _delete(context),
            icon: const Icon(Icons.delete_outline)),
      ]),
      body: WaterBackground(
        child: ListView(
          key: const ValueKey<String>('walk-detail-page'),
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: SizedBox(height: 280, child: WalkRouteView(route: st.route)),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: glassCard(),
              child: Column(children: <Widget>[
                Row(children: <Widget>[
                  Expanded(child: _Stat('距离', walkDistanceText(st.distanceM), key: const ValueKey<String>('walk-detail-distance'))),
                  Expanded(child: _Stat('时间', walkDurationText(st.durationS))),
                ]),
                const SizedBox(height: 10),
                Row(children: <Widget>[
                  Expanded(child: _Stat('配速', walkPaceText(st.paceSPerKm), key: const ValueKey<String>('walk-detail-pace'))),
                  Expanded(child: _Stat('平均速度', walkSpeedText(st.avgKmh))),
                ]),
              ]),
            ),
            const SizedBox(height: 10),
            Text(
                '${_hm(record.start)} 开始 → ${_hm(DateTime.fromMillisecondsSinceEpoch(record.endMs))} 结束・'
                '位置 ${record.points.length} 个（用了 ${st.route.length} 个，误差大的和跳的去掉了）',
                style: const TextStyle(fontSize: 11, color: WaterColors.sub)),
          ],
        ),
      ),
    );
  }
}

/// ルート。高德の key があれば地図の上に、なければ線だけ描く。
class WalkRouteView extends StatelessWidget {
  const WalkRouteView({super.key, required this.route});
  final List<GeoPoint> route;

  @override
  Widget build(BuildContext context) {
    if (route.isEmpty) {
      return Container(
        decoration: glassCard(),
        alignment: Alignment.center,
        child: const Text('没有收到位置', style: TextStyle(fontSize: 12, color: WaterColors.sub)),
      );
    }
    final _Box b = _Box.of(route);
    if (isAmapConfigured) {
      return const AmapMapProvider().buildMapView(initialCenter: b.center, route: route, zoom: b.zoom);
    }
    return Container(
      decoration: glassCard(),
      child: Stack(children: <Widget>[
        Positioned.fill(child: CustomPaint(key: const ValueKey<String>('walk-route-sketch'), painter: _RoutePainter(route))),
        const Positioned(
          left: 12,
          bottom: 8,
          child: Text('只有路线（高德地图的 key 还没设）', style: TextStyle(fontSize: 10.5, color: WaterColors.sub)),
        ),
      ]),
    );
  }
}

/// ルートの範囲（中心・地図のズーム）。
class _Box {
  _Box(this.center, this.spanM);
  final GeoPoint center;
  final double spanM;

  static _Box of(List<GeoPoint> r) {
    double la0 = r.first.lat, la1 = la0, lo0 = r.first.lng, lo1 = lo0;
    for (final GeoPoint p in r) {
      la0 = math.min(la0, p.lat);
      la1 = math.max(la1, p.lat);
      lo0 = math.min(lo0, p.lng);
      lo1 = math.max(lo1, p.lng);
    }
    final GeoPoint c = GeoPoint((la0 + la1) / 2, (lo0 + lo1) / 2);
    final double span = math.max(
        distanceMeters(GeoPoint(la0, c.lng), GeoPoint(la1, c.lng)), distanceMeters(GeoPoint(c.lat, lo0), GeoPoint(c.lat, lo1)));
    return _Box(c, span);
  }

  /// 幅 360 くらいの地図にルートが収まるズーム（12〜18）。
  double get zoom {
    final double mpp = 156543.0 * math.cos(center.lat * math.pi / 180);
    final double z = math.log(mpp * 360 / math.max(spanM * 1.5, 50)) / math.ln2;
    return z.clamp(12.0, 18.0);
  }
}

class _RoutePainter extends CustomPainter {
  _RoutePainter(this.route);
  final List<GeoPoint> route;

  @override
  void paint(Canvas canvas, Size size) {
    final double lat0 = route.first.lat * math.pi / 180;
    // 経度・緯度 → m（狭い範囲なので平面で十分）
    final List<Offset> m = <Offset>[
      for (final GeoPoint p in route)
        Offset((p.lng - route.first.lng) * 111320 * math.cos(lat0), (p.lat - route.first.lat) * 110540),
    ];
    double x0 = m.first.dx, x1 = x0, y0 = m.first.dy, y1 = y0;
    for (final Offset o in m) {
      x0 = math.min(x0, o.dx);
      x1 = math.max(x1, o.dx);
      y0 = math.min(y0, o.dy);
      y1 = math.max(y1, o.dy);
    }
    const double pad = 24;
    final double w = size.width - 2 * pad, h = size.height - 2 * pad - 14;
    final double scale = math.min(w / math.max(x1 - x0, 1), h / math.max(y1 - y0, 1));
    final double ox = pad + (w - (x1 - x0) * scale) / 2, oy = pad + (h - (y1 - y0) * scale) / 2;
    Offset at(Offset o) => Offset(ox + (o.dx - x0) * scale, oy + (y1 - o.dy) * scale); // 北が上
    final Path path = Path()..moveTo(at(m.first).dx, at(m.first).dy);
    for (final Offset o in m.skip(1)) {
      final Offset p = at(o);
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = WaterColors.aqua
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
    canvas.drawCircle(at(m.first), 6, Paint()..color = const Color(0xFF1FB57F)); // 始め
    canvas.drawCircle(at(m.last), 6, Paint()..color = WaterColors.alert); // 終わり
  }

  @override
  bool shouldRepaint(_RoutePainter old) => old.route != route;
}
