/// Phone-UTC ↔ collar-clock capture for labels. Pure Dart (no Flutter, no
/// collar_data import) so it is unit-testable and does not touch the data layer.
///
/// The UI feeds it the latest frame's (collar monotonic µs, phone rx UTC ms) as
/// frames arrive — READ ONLY; it never changes collar_data. See docs time-alignment.
library;

import 'labeling_session.dart';

class CollarClock {
  CollarClock({this.maxRefAgeMs = 3000, this.onReboot});

  /// A collar_ref older than this is considered stale -> refAt returns null
  /// (we never pass a stale value off as fresh).
  final int maxRefAgeMs;

  /// Called when a reboot is detected (a frame's t_dev_us drops below the last).
  final void Function(RebootRecord)? onReboot;

  int? _lastTDevUs;
  int? _lastRxTsMs;

  /// Feed every received frame (collar monotonic µs + phone UTC ms when received).
  void onFrame({required int tDevUs, required int rxTsMs}) {
    final int? prev = _lastTDevUs;
    if (prev != null && tDevUs < prev) {
      onReboot?.call(RebootRecord(detectedUtcMs: rxTsMs, prevTDevUs: prev, newTDevUs: tDevUs));
    }
    _lastTDevUs = tDevUs;
    _lastRxTsMs = rxTsMs;
  }

  /// Call when the BLE link drops so a later label does not reuse a stale frame.
  void onLinkDown() {
    _lastTDevUs = null;
    _lastRxTsMs = null;
  }

  /// Best collar reference for a label stamped at [phoneUtcMs]; null if the link
  /// is down or the last frame is older than [maxRefAgeMs].
  CollarRef? refAt(int phoneUtcMs) {
    final int? t = _lastTDevUs;
    final int? rx = _lastRxTsMs;
    if (t == null || rx == null) return null;
    final int age = phoneUtcMs - rx;
    if (age < 0 || age > maxRefAgeMs) return null;
    return CollarRef(tDevUs: t, frameRxTsMs: rx, linkAgeMs: age);
  }
}
