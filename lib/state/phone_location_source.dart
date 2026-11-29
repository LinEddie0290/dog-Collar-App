/// 散歩記録の位置：スマホの GPS（geolocator）。
/// iOS：画面がロックされていても取る（Info.plist の UIBackgroundModes に location。記録中は上に青い表示が出る）。
library;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../data/walk.dart';
import 'walk_controller.dart';

class PhoneLocationSource implements WalkLocationSource {
  const PhoneLocationSource();

  @override
  Future<String?> prepare() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      return '手机的定位服务关着（设置 → 隐私与安全性 → 定位服务）';
    }
    LocationPermission p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
      return '没有位置的权限（设置 → 这个 App → 位置 → 使用期间）';
    }
    return null;
  }

  @override
  Stream<WalkPoint> positions() {
    final LocationSettings settings = defaultTargetPlatform == TargetPlatform.iOS
        ? AppleSettings(
            accuracy: LocationAccuracy.best,
            activityType: ActivityType.fitness,
            distanceFilter: 3,
            pauseLocationUpdatesAutomatically: false,
            allowBackgroundLocationUpdates: true,
            showBackgroundLocationIndicator: true,
          )
        : const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 3);
    return Geolocator.getPositionStream(locationSettings: settings).map((Position p) => WalkPoint(
          tMs: p.timestamp.millisecondsSinceEpoch,
          lat: p.latitude,
          lng: p.longitude,
          accM: p.accuracy,
        ));
  }
}
