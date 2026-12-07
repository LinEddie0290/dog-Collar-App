/// 12-07：スマホの空き容量（記録を何時間続けられるかの目安）。
///
/// 首輪は今のファームでは中に記録をためない（届いたものを BLE で流すだけ）ので、
/// 記録はぜんぶスマホに入る。だから見るのはスマホの空き容量。
/// iOS：AppDelegate.swift、Android：MainActivity.kt の「collar_app/storage」。
library;

import 'package:flutter/services.dart';

const MethodChannel _channel = MethodChannel('collar_app/storage');

/// 空いているバイト数。分からない（テスト・古いビルド）ときは null。
Future<int?> phoneFreeBytes() async {
  try {
    final Object? v = await _channel.invokeMethod<Object?>('freeBytes');
    return v is num ? v.toInt() : null;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

/// 1.2 GB・350 MB・80 KB の形。
String formatBytes(int b) {
  if (b >= 1 << 30) return '${(b / (1 << 30)).toStringAsFixed(1)} GB';
  if (b >= 1 << 20) return '${(b / (1 << 20)).toStringAsFixed(1)} MB';
  return '${(b / 1024).toStringAsFixed(0)} KB';
}

/// 今の速さで、あと何時間記録できるか。速さが分からないときは null。
double? hoursLeft({required int freeBytes, required int recordedBytes, required Duration elapsed, int reserveBytes = 1 << 30}) {
  if (recordedBytes <= 0 || elapsed.inSeconds < 30) return null;
  final double perHour = recordedBytes / (elapsed.inMilliseconds / 3600000);
  final int usable = freeBytes - reserveBytes; // 1 GB は iPhone のために残す
  return usable <= 0 ? 0 : usable / perHour;
}
