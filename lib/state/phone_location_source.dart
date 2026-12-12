/// スマホの GPS（geolocator）。
/// background：散歩記録は true（画面がロックされていても取る。iPhone は Info.plist の UIBackgroundModes に location・
/// 上に青い表示、Android は前面サービス＝通知欄に「正在记录散步」）。
/// 地図の「自分の位置」は false（App を開いている間だけ）。
library;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../data/walk.dart';
import 'walk_controller.dart';

class PhoneLocationSource implements WalkLocationSource {
  const PhoneLocationSource({this.background = true});

  final bool background;

  @override
  Future<String?> prepare() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      return '手机的定位服务关着（设置 → 位置／定位服务）';
    }
    LocationPermission p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
      return '没有位置的权限（设置 → 应用 → 这个 App → 位置 → 使用期间允许）';
    }
    return null;
  }

  @override
  Stream<WalkPoint> positions() {
    final LocationSettings settings = defaultTargetPlatform == TargetPlatform.iOS
        ? AppleSettings(
            accuracy: LocationAccuracy.best,
            activityType: background ? ActivityType.fitness : ActivityType.other,
            distanceFilter: background ? 3 : 5,
            pauseLocationUpdatesAutomatically: false,
            allowBackgroundLocationUpdates: background,
            showBackgroundLocationIndicator: background,
          )
        : defaultTargetPlatform != TargetPlatform.android
            ? LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: background ? 3 : 5) // Mac など
            : AndroidSettings(
            accuracy: LocationAccuracy.best,
            distanceFilter: background ? 3 : 5,
            intervalDuration: const Duration(seconds: 1),
            // 中国の Android（華為・小米など）は Google の位置サービスがないことが多い →
            // 端末そのものの GPS（LocationManager）を使う（T50、12-09）
            forceLocationManager: true,
            // 散歩：画面を閉じても取り続けるため、通知欄に出して「前面サービス」にする
            foregroundNotificationConfig: background
                ? const ForegroundNotificationConfig(
                    notificationTitle: '正在记录散步',
                    notificationText: '锁屏也在记录路线。结束散步后这个通知会消失',
                    notificationChannelName: '散步记录',
                    enableWakeLock: true,
                    setOngoing: true,
                  )
                : null,
          );
    return Geolocator.getPositionStream(locationSettings: settings).map((Position p) => WalkPoint(
          tMs: p.timestamp.millisecondsSinceEpoch,
          lat: p.latitude,
          lng: p.longitude,
          accM: p.accuracy,
        ));
  }
}
