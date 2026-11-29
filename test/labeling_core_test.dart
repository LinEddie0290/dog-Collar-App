// Labeling core (pure-Dart logic). Run with `flutter test`. These mirror
// tools/labeling_smoke.dart (which runs under the bare Dart SDK).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:collar_app/labeling/collar_time.dart';
import 'package:collar_app/labeling/label_schema.dart';
import 'package:collar_app/labeling/labeling_export.dart';
import 'package:collar_app/labeling/labeling_session.dart';
import 'package:collar_app/labeling/labeling_store.dart';

void main() {
  test('schema is internally consistent and frozen-shaped', () {
    expect(kLabelById.length, kLabels.length, reason: 'duplicate label id');
    for (final LabelDef d in kLabels) {
      if (d.type7 != null) expect(kType7, contains(d.type7));
    }
    expect(kLabelById['snore']!.isInterval, isTrue);
    expect(kLabelById['bark']!.isInterval, isFalse);
    expect(kLabelById['other_dog']!.source, LabelSource.otherDog);
  });

  test('store round-trips add/edit/delete/timesync/reboot and survives reload', () async {
    final Directory tmp = await Directory.systemTemp.createTemp('labeling_test');
    addTearDown(() => tmp.delete(recursive: true));
    final LabelingStore store = LabelingStore(baseDir: () async => tmp.path);
    final LabelingSession s = LabelingSession(
        sessionId: 'sess1', dogId: 'dogA', deviceId: 'collar-0001',
        appVersion: '1.0+1', startedUtcMs: 1764038400000);
    await store.writeHeader(s);

    final LabelEvent bark = LabelEvent(uid: 'u1', labelId: 'bark', phoneUtcMs: 1764038412345);
    await store.addLabel('sess1', bark);
    final LabelEvent snore = LabelEvent(uid: 'u2', labelId: 'snore', phoneUtcMs: 1764038500000);
    await store.addLabel('sess1', snore);
    await store.addLabel('sess1', LabelEvent(uid: 'u3', labelId: 'yelp', phoneUtcMs: 1764038499000));

    bark.phoneUtcMs -= 5000;
    bark.note = 'delivery';
    await store.editLabel('sess1', bark);
    snore.endPhoneUtcMs = 1764038560000;
    await store.editLabel('sess1', snore);
    await store.deleteLabel('sess1', 'u3');
    await store.addReboot('sess1', const RebootRecord(detectedUtcMs: 1, prevTDevUs: 9, newTDevUs: 1));
    await store.endSession('sess1', 1764042000000);

    final LabelingSession? r = await store.load('sess1');
    expect(r, isNotNull);
    expect(r!.labels.length, 2);
    expect(r.labels.firstWhere((LabelEvent e) => e.uid == 'u1').phoneUtcMs, 1764038407345);
    expect(r.labels.firstWhere((LabelEvent e) => e.uid == 'u1').note, 'delivery');
    expect(r.labels.firstWhere((LabelEvent e) => e.uid == 'u2').endPhoneUtcMs, 1764038560000);
    expect(r.labels.any((LabelEvent e) => e.uid == 'u3'), isFalse);
    expect(r.reboots.length, 1);
    expect(r.endedUtcMs, 1764042000000);
  });

  test('export closes open intervals at session end and maps type7/source', () async {
    final LabelingSession s = LabelingSession(
        sessionId: 'x', dogId: 'd', deviceId: 'v', appVersion: '1', startedUtcMs: 1000)
      ..endedUtcMs = 2000;
    s.labels.add(LabelEvent(uid: 'a', labelId: 'quiet_negative', phoneUtcMs: 1500)); // open interval
    s.labels.add(LabelEvent(uid: 'b', labelId: 'bark', phoneUtcMs: 1600));
    final ExportFiles ex = buildExport(s);
    expect(ex.labelsJsonl, contains('"end_phone_utc_ms":2000'));
    expect(ex.labelsJsonl, contains('"type7":"dog"'));
    expect(ex.labelsJsonl, contains('"source":"self"'));
    expect(ex.sessionJson, contains('collar.labels/0.1'));
  });

  test('collar clock: stale ref -> null (never faked), reboot detected', () {
    RebootRecord? reboot;
    final CollarClock clk = CollarClock(maxRefAgeMs: 3000, onReboot: (RebootRecord r) => reboot = r);
    clk.onFrame(tDevUs: 1000000, rxTsMs: 1764038400000);
    expect(clk.refAt(1764038400500)!.linkAgeMs, 500);
    expect(clk.refAt(1764038499999), isNull); // too stale
    clk.onFrame(tDevUs: 500, rxTsMs: 1764038401000); // t_dev_us dropped -> reboot
    expect(reboot, isNotNull);
    clk.onLinkDown();
    expect(clk.refAt(1764038401100), isNull);
  });
}
