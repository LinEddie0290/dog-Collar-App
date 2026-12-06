/// スマホの GPS（geolocator）。
/// background：散歩記録は true（画面がロックされていても取る。Info.plist の UIBackgroundModes に location、上に青い表示）。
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
            activityType: background ? ActivityType.fitness : ActivityType.other,
            distanceFilter: background ? 3 : 5,
            pauseLocationUpdatesAutomatically: false,
            allowBackgroundLocationUpdates: background,
            showBackgroundLocationIndicator: background,
          )
        : LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: background ? 3 : 5);
    return Geolocator.getPositionStream(locationSettings: settings).map((Position p) => WalkPoint(
          tMs: p.timestamp.millisecondsSinceEpoch,
          lat: p.latitude,
          lng: p.longitude,
          accM: p.accuracy,
        ));
  }
}
