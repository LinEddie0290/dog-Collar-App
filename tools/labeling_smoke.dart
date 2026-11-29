// Standalone verification of the labeling core (pure Dart, relative imports — runs
// with just the Dart SDK, no pub get / Flutter). `dart run tools/labeling_smoke.dart`.
// The same assertions are in test/labeling_core_test.dart for `flutter test`.
import 'dart:io';

import '../lib/labeling/label_schema.dart';
import '../lib/labeling/labeling_session.dart';
import '../lib/labeling/labeling_store.dart';
import '../lib/labeling/labeling_export.dart';
import '../lib/labeling/collar_time.dart';

void check(bool ok, String msg) {
  if (!ok) {
    stderr.writeln('FAIL: $msg');
    exit(1);
  }
}

Future<void> main() async {
  // 1) schema integrity
  check(kLabelById.length == kLabels.length, 'duplicate label id');
  for (final LabelDef d in kLabels) {
    check(d.type7 == null || kType7.contains(d.type7), 'bad type7 for ${d.id}');
  }
  check(kLabelById['other_dog']!.source == LabelSource.otherDog, 'other_dog source');
  check(kLabelById['snore']!.isInterval, 'snore must be interval');
  check(!kLabelById['bark']!.isInterval, 'bark must be point');

  // 2) store round-trip: write, edit, delete, timesync, reboot -> reload
  final Directory tmp = await Directory.systemTemp.createTemp('labeling_smoke');
  final LabelingStore store = LabelingStore(baseDir: () async => tmp.path);
  final LabelingSession s = LabelingSession(
    sessionId: 'sess1', dogId: 'dogA', deviceId: 'collar-0001',
    appVersion: '1.0+1', startedUtcMs: 1764038400000, fwVersion: 'pet-fw 1.2.3',
    tzOffsetMin: 540);
  await store.writeHeader(s);

  final LabelEvent bark = LabelEvent(uid: 'u1', labelId: 'bark', phoneUtcMs: 1764038412345,
      collarRef: const CollarRef(tDevUs: 17200000, frameRxTsMs: 1764038412300, linkAgeMs: 45));
  await store.addLabel('sess1', bark);
  final LabelEvent snore = LabelEvent(uid: 'u2', labelId: 'snore', phoneUtcMs: 1764038500000);
  await store.addLabel('sess1', snore);
  final LabelEvent toDel = LabelEvent(uid: 'u3', labelId: 'yelp', phoneUtcMs: 1764038499000);
  await store.addLabel('sess1', toDel);

  // edit: nudge bark -5s and add a note
  bark.phoneUtcMs -= 5000;
  bark.note = 'delivery';
  await store.editLabel('sess1', bark);
  // close the snore interval
  snore.endPhoneUtcMs = 1764038560000;
  await store.editLabel('sess1', snore);
  // delete the yelp
  await store.deleteLabel('sess1', 'u3');

  await store.addTimeSync('sess1', const TimeSyncRecord(
      sentUtcMs: 1764038400000, hostUnixUs: 1764038400000000,
      recvUtcMs: 1764038400050, deviceRxUs: 5000000, deviceTxUs: 5000020));
  await store.addReboot('sess1', const RebootRecord(
      detectedUtcMs: 1764038600000, prevTDevUs: 200000000, newTDevUs: 1000));
  await store.endSession('sess1', 1764042000000);

  final LabelingSession? r = await store.load('sess1');
  check(r != null, 'reload null');
  check(r!.labels.length == 2, 'expected 2 surviving labels, got ${r.labels.length}');
  final LabelEvent? rb = r.labels.where((LabelEvent e) => e.uid == 'u1').firstOrNull;
  check(rb != null && rb.phoneUtcMs == 1764038407345, 'edit not replayed (nudge)');
  check(rb!.note == 'delivery', 'note not replayed');
  final LabelEvent rs = r.labels.firstWhere((LabelEvent e) => e.uid == 'u2');
  check(rs.endPhoneUtcMs == 1764038560000, 'interval end not replayed');
  check(r.labels.every((LabelEvent e) => e.uid != 'u3'), 'deleted label still present');
  check(r.timeSyncs.length == 1 && r.reboots.length == 1, 'logs not replayed');
  check(r.endedUtcMs == 1764042000000, 'session end not replayed');

  // 3) export: labels.jsonl + session.json
  final ExportFiles ex = buildExport(r);
  final List<String> lines = ex.labelsJsonl.trim().split('\n');
  check(lines.length == 2, 'export should have 2 lines');
  check(ex.labelsJsonl.contains('"type7":"snoring"'), 'snore -> snoring missing');
  check(ex.labelsJsonl.contains('"source":"self"'), 'source missing');
  check(ex.sessionJson.contains('collar.labels/0.1'), 'schema missing in session.json');
  check(ex.labelsName == 'sess1.labels.jsonl' && ex.sessionJsonName == 'sess1.session.json', 'names');

  // open interval auto-closed at session end
  final LabelEvent openIv = LabelEvent(uid: 'u4', labelId: 'quiet_negative', phoneUtcMs: 1764041000000);
  r.labels.add(openIv);
  final ExportFiles ex2 = buildExport(r);
  check(ex2.labelsJsonl.contains('"end_phone_utc_ms":1764042000000'), 'open interval not closed at end');

  // 4) collar_time: staleness -> null, reboot detection
  RebootRecord? reboot;
  final CollarClock clk = CollarClock(maxRefAgeMs: 3000, onReboot: (RebootRecord x) => reboot = x);
  clk.onFrame(tDevUs: 1000000, rxTsMs: 1764038400000);
  check(clk.refAt(1764038400500) != null, 'fresh ref should exist');
  check(clk.refAt(1764038400500)!.linkAgeMs == 500, 'link age');
  check(clk.refAt(1764038499999) == null, 'stale ref must be null, not faked');
  clk.onFrame(tDevUs: 500, rxTsMs: 1764038401000); // t_dev_us dropped -> reboot
  check(reboot != null && reboot!.newTDevUs == 500, 'reboot not detected');
  clk.onLinkDown();
  check(clk.refAt(1764038401100) == null, 'ref after link down must be null');

  await tmp.delete(recursive: true);
  stdout.writeln('labeling core smoke: ALL PASS (${kLabels.length} labels in schema)');
}
