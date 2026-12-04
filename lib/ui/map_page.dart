import 'dart:async';

import 'package:collar_geo/collar_geo.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/safe_zone.dart';
import '../l10n/app_strings.dart';
import '../pipeline/imu_input.dart' show fakeDefaultHome;
import '../state/location_controller.dart';
import '../state/my_location_controller.dart';
import 'active_map.dart';
import 'app_colors.dart';

/// 安全タブの小さい地図（12-04）：**自分（スマホ）の位置を真ん中に青い丸**で出す。犬の位置・家の円も重ねる。
/// 押すと大きい地図（[MapFullPage]）が開き、そこで自分の位置／犬の位置を切り替えたり、長押しで家を決めたりする。
/// 位置がまだなくても地図は出す（中心は 自分 → 犬 → 家 → 上海の既定）。
class MapPage extends StatelessWidget {
  const MapPage({super.key, required this.locationController, this.myLocation});

  final LocationController locationController;

  /// 自分（スマホ）の位置。null ならスマホの位置は出さない（テストなど）。
  final MyLocationController? myLocation;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[locationController, ?myLocation]),
      builder: (BuildContext context, Widget? _) {
        final LocationController lc = locationController;
        final MyLocationController? me = myLocation;
        final GeoPoint? mine = me?.position;
        final GeoPoint? dog = lc.latestPosition;
        final GeoPoint center = mine ?? dog ?? lc.zone?.center ?? fakeDefaultHome;
        final ZoneEvent? ev = lc.lastEvent;
        final String? msg = me == null || mine != null ? null : (me.error ?? '正在获取手机的位置…');
        return GestureDetector(
          key: const ValueKey<String>('mini-map'),
          behavior: HitTestBehavior.opaque,
          onTap: () => openFullMap(context, lc, me),
          child: Stack(
            children: <Widget>[
              // 小さい地図は動かさない（ページのスクロールとぶつかるので）。押したら大きい地図
              Positioned.fill(
                child: AbsorbPointer(
                  child: activeMapProvider.buildMapView(
                    initialCenter: center,
                    myPosition: mine,
                    dogPosition: dog,
                    dogPositionIsStale: lc.isOffline,
                    fence: lc.homeFence,
                    // 約 10 m 動いたら真ん中に戻す
                    cameraKey: '${center.lat.toStringAsFixed(4)},${center.lng.toStringAsFixed(4)}',
                  ),
                ),
              ),
              Positioned(
                left: 10,
                right: 10,
                top: 8,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    if (ev != null && lc.state != ZoneState.inside) _ZoneBanner(event: ev),
                    if (msg != null) _HintBanner(text: msg),
                  ],
                ),
              ),
              const Positioned(right: 10, bottom: 10, child: _Pill(icon: Icons.open_in_full, text: '点开看大地图')),
            ],
          ),
        );
      },
    );
  }
}

Future<void> openFullMap(BuildContext context, LocationController lc, MyLocationController? me) =>
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (BuildContext _) => MapFullPage(locationController: lc, myLocation: me),
    ));

enum MapTarget { me, dog }

/// 大きい地図：自分の位置／犬（首輪）の位置を切り替える。長押しで家を決める（D-059 M2）。
class MapFullPage extends StatefulWidget {
  const MapFullPage({super.key, required this.locationController, this.myLocation});

  final LocationController locationController;
  final MyLocationController? myLocation;

  @override
  State<MapFullPage> createState() => _MapFullPageState();
}

class _MapFullPageState extends State<MapFullPage> {
  MapTarget _target = MapTarget.me;
  int _recenter = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey<String>('full-map'),
      body: AnimatedBuilder(
        animation: Listenable.merge(<Listenable>[widget.locationController, ?widget.myLocation]),
        builder: (BuildContext context, Widget? _) {
          final AppStrings strings = AppStringsScope.of(context);
          final LocationController lc = widget.locationController;
          final MyLocationController? me = widget.myLocation;
          final GeoPoint? mine = me?.position;
          final GeoPoint? dog = lc.latestPosition;
          final GeoPoint? want = _target == MapTarget.me ? mine : dog;
          final GeoPoint center = want ?? mine ?? dog ?? lc.zone?.center ?? fakeDefaultHome;
          final ZoneEvent? ev = lc.lastEvent;
          return Stack(
            children: <Widget>[
              Positioned.fill(
                child: activeMapProvider.buildMapView(
                  initialCenter: center,
                  zoom: 17,
                  myPosition: mine,
                  dogPosition: dog,
                  dogPositionIsStale: lc.isOffline,
                  fence: lc.homeFence,
                  onLongPress: (GeoPoint p) => showSetHomeSheet(context, lc, p),
                  // 切り替え・「回到中心」・位置がはじめて来たとき、真ん中に動かす
                  cameraKey: '${_target.name}-$_recenter-${want != null}',
                ),
              ),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(children: <Widget>[
                        _RoundButton(
                          key: const ValueKey<String>('full-map-close'),
                          icon: Icons.arrow_back,
                          onTap: () => Navigator.of(context).pop(),
                        ),
                      ]),
                      const SizedBox(height: 8),
                      if (lc.zone == null) const _HintBanner(text: '长按地图，把那里设为家（安全区）'),
                      if (ev != null && lc.state != ZoneState.inside) _ZoneBanner(event: ev),
                      if (_target == MapTarget.me && mine == null)
                        _HintBanner(text: me?.error ?? '正在获取手机的位置…'),
                      if (_target == MapTarget.dog && dog == null)
                        const _HintBanner(key: ValueKey<String>('no-dog-position'), text: '还没有狗的位置（项圈的 GPS 还没定位）')
                      else if (_target == MapTarget.dog && lc.isOffline)
                        _OfflineBanner(sinceLastFix: lc.sinceLastFix, strings: strings),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 12,
                right: 12,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: <Widget>[
                        if (_target == MapTarget.dog && dog != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: PositionChip(
                              position: dog,
                              accuracyM: lc.latestAccuracyM,
                              stale: lc.isOffline,
                              strings: strings,
                            ),
                          ),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(24),
                                  boxShadow: const <BoxShadow>[BoxShadow(color: Color(0x26000000), blurRadius: 8)],
                                ),
                                child: SegmentedButton<MapTarget>(
                                  key: const ValueKey<String>('map-target'),
                                  showSelectedIcon: false,
                                  segments: const <ButtonSegment<MapTarget>>[
                                    ButtonSegment<MapTarget>(
                                        value: MapTarget.me, icon: Icon(Icons.my_location), label: Text('我的位置')),
                                    ButtonSegment<MapTarget>(
                                        value: MapTarget.dog, icon: Icon(Icons.pets), label: Text('狗的位置')),
                                  ],
                                  selected: <MapTarget>{_target},
                                  onSelectionChanged: (Set<MapTarget> s) => setState(() {
                                    _target = s.first;
                                    _recenter++;
                                  }),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            _RoundButton(
                              key: const ValueKey<String>('map-recenter'),
                              icon: Icons.center_focus_strong,
                              onTap: () => setState(() => _recenter++),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({super.key, required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.white,
        shape: const CircleBorder(),
        elevation: 3,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(padding: const EdgeInsets.all(10), child: Icon(icon, color: AppColors.textPrimary)),
        ),
      );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(color: const Color(0xE6FFFFFF), borderRadius: BorderRadius.circular(14)),
        child: Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
          Icon(icon, size: 13, color: AppColors.textSecondary),
          const SizedBox(width: 4),
          Text(text, style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary)),
        ]),
      );
}

/// 長押ししたところを家にするか聞く（半径を選ぶ）。
Future<void> showSetHomeSheet(BuildContext context, LocationController lc, GeoPoint p) {
  double radius = lc.zone?.radiusM ?? 150;
  if (!SafeZone.radiusChoices.contains(radius)) radius = 150;
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (BuildContext ctx) => StatefulBuilder(
      builder: (BuildContext ctx, StateSetter set) => SafeArea(
        top: false,
        child: Padding(
          key: const ValueKey<String>('set-home-sheet'),
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text('把这里设为家？',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
              const SizedBox(height: 4),
              Text(formatLatLng(p), style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
              const SizedBox(height: 14),
              const Text('安全区的半径', style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  for (final double r in SafeZone.radiusChoices)
                    ChoiceChip(
                      key: ValueKey<String>('home-radius-${r.round()}'),
                      label: Text('${r.round()} m'),
                      selected: radius == r,
                      onSelected: (_) => set(() => radius = r),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey<String>('set-home-ok'),
                onPressed: () {
                  unawaited(lc.setHome(p, radius));
                  Navigator.of(ctx).pop();
                },
                child: const Text('设为家'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// 出た・可能走失・戻った。可能走失だけ橙。
class _ZoneBanner extends StatelessWidget {
  const _ZoneBanner({required this.event});

  final ZoneEvent event;

  @override
  Widget build(BuildContext context) {
    final bool lost = event.kind == ZoneEventKind.lost;
    return Container(
      key: const ValueKey<String>('map-zone-banner'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: lost ? AppColors.warn : AppColors.accent,
        borderRadius: BorderRadius.circular(12),
        boxShadow: <BoxShadow>[
          BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 10, offset: const Offset(0, 4)),
        ],
      ),
      child: Row(
        children: <Widget>[
          Icon(lost ? Icons.warning_amber_rounded : Icons.directions_walk, color: Colors.white, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${event.title}（离家 ${distanceText(event.distanceM)}）',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

class _HintBanner extends StatelessWidget {
  const _HintBanner({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.9),
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
    );
  }
}

class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({required this.sinceLastFix, required this.strings});

  final Duration? sinceLastFix;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final int minutes = sinceLastFix == null ? 0 : sinceLastFix!.inMinutes;
    final String relative = minutes < 1 ? strings.justNow : strings.minutesAgoLabel(minutes);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: AppColors.textSecondary,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Icon(Icons.history_toggle_off, color: Colors.white, size: 16),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              '${strings.lastKnownLocationPrefix} · $relative',
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// 緯度・経度の表示（T19）。小数 5 桁 ≈ 1 m。GPS の誤差は数 m 以上なので、それ以上は出さない。
String formatLatLng(GeoPoint p) => '${p.lat.toStringAsFixed(5)}, ${p.lng.toStringAsFixed(5)}';

/// 右下のチップ：精度（あれば）と、その下に緯度・経度（T19）。
///
/// 数字は幅のそろう字体（等幅数字）にして、更新のたびにチップががたつかないようにする。
/// 位置が古い（オフライン）ときは数字を薄くする。「何分前」は上の帯に出るので繰り返さない。
/// 長押しで「緯度, 経度」をコピーする（WGS84。高德地図に貼るとずれることを知らせる、Q16）。
class PositionChip extends StatelessWidget {
  const PositionChip({
    super.key,
    required this.position,
    required this.accuracyM,
    required this.stale,
    required this.strings,
  });

  final GeoPoint position;
  final int? accuracyM;
  final bool stale;
  final AppStrings strings;

  static const Key coordsKey = ValueKey<String>('position-chip-coords');

  @override
  Widget build(BuildContext context) {
    const List<FontFeature> tabular = <FontFeature>[FontFeature.tabularFigures()];
    return GestureDetector(
      onLongPress: () async {
        await Clipboard.setData(ClipboardData(text: formatLatLng(position)));
        if (!context.mounted) return;
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(strings.coordsCopied)));
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border.all(color: AppColors.border),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: <Widget>[
            if (accuracyM != null)
              Text(
                strings.gpsAccuracyLabel(accuracyM!),
                style: const TextStyle(
                    fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textSecondary),
              ),
            Text(
              formatLatLng(position),
              key: coordsKey,
              style: TextStyle(
                fontSize: 11,
                fontFeatures: tabular,
                color: stale ? AppColors.textFaint : AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
