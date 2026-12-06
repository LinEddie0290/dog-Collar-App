// T44（D-066）：测定画面の心電図・血圧（试用）。カードの表示と、記録に書き足す値（JSON）。
import 'dart:convert';
import 'dart:typed_data';

import 'package:collar_app/data/measurement_record.dart';
import 'package:collar_app/ecg_bp/ecg_bp_runner.dart';
import 'package:collar_app/l10n/app_language.dart';
import 'package:collar_app/l10n/app_strings.dart';
import 'package:collar_app/ui/measure_page.dart';
import 'package:collar_ecg_bp/collar_ecg_bp.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

EcgBpOutcome _outcome({required bool withBp}) {
  final ({Float64List ax, Float64List ay, Float64List az}) s = synthCollarAcc(n: 400 * (withBp ? 60 : 20));
  final EcgInput ein = ecgModelInput(s.ax, s.ay, s.az, 400.0, const EcgSettings());
  final Float64List ecg = Float64List.fromList(<double>[for (int i = 0; i < 1500; i++) (i % 100 == 0) ? 1.0 : 0.0]);
  return EcgBpOutcome(
    ecg: EcgResult(settings: const EcgSettings(), input: ein, ecg: ecg, rPeaks: <int>[for (int i = 0; i < 1500; i += 100) i], heartRateBpm: 90.0),
    bp: withBp
        ? BpResult(
            input: bpModelInput(s.ax, s.ay, s.az, 400.0),
            sbp: 121.4,
            dbp: 70.6,
            sbpPerModel: const <double>[],
            dbpPerModel: const <double>[])
        : null,
    bpError: withBp ? null : '45',
    prepMs: 0,
    modelMs: 0,
  );
}

Future<void> _show(WidgetTester tester, {required bool busy, EcgBpOutcome? outcome}) async {
  final AppStrings s = AppStrings.forLanguage(AppLanguage.zh);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: EcgBpTrialCard(busy: busy, outcome: outcome, s: s))),
  ));
}

void main() {
  final AppStrings zh = AppStrings.forLanguage(AppLanguage.zh);

  testWidgets('计算中：出している途中の文と注意书き', (WidgetTester tester) async {
    await _show(tester, busy: true);
    expect(find.text(zh.ecgBpTrialTitle), findsOneWidget);
    expect(find.text(zh.ecgBpTrialBusy), findsOneWidget);
    expect(find.text(zh.ecgBpTrialCaveat), findsOneWidget);
  });

  testWidgets('出た：心率・R 波・血压と波形', (WidgetTester tester) async {
    await _show(tester, busy: false, outcome: _outcome(withBp: true));
    expect(find.text('90 bpm'), findsOneWidget);
    expect(find.text('15'), findsOneWidget);
    expect(find.text('121 / 71 mmHg'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('ecg-bp-trial-bp-none')), findsNothing);
    expect(find.text(zh.ecgBpTrialCaveat), findsOneWidget);
  });

  testWidgets('血压だけ出ない（45 秒に足りない）', (WidgetTester tester) async {
    await _show(tester, busy: false, outcome: _outcome(withBp: false));
    expect(find.text('90 bpm'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('ecg-bp-trial-bp-none')), findsOneWidget);
    expect(find.textContaining('mmHg'), findsNothing);
  });

  testWidgets('算不了', (WidgetTester tester) async {
    await _show(tester, busy: false);
    expect(find.byKey(const ValueKey<String>('ecg-bp-trial-error')), findsOneWidget);
    expect(find.text(zh.ecgBpTrialCaveat), findsOneWidget);
  });

  test('记录：试用的值が JSON で往復する／古い記録は null', () {
    final MeasurementRecord r = MeasurementRecord(
      id: '1',
      startedAt: DateTime.utc(2026, 11, 28),
      durationSeconds: 60,
      quality: 'good',
      heartRateBpm: 88,
    ).withEcgBpTrial(ecgHrBpm: 90.0, sbp: 121.4, dbp: 70.6);
    final MeasurementRecord back =
        MeasurementRecord.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);
    expect(back.ecgTrialHrBpm, 90.0);
    expect(back.bpTrialSbp, 121.4);
    expect(back.bpTrialDbp, 70.6);
    expect(back.heartRateBpm, 88);

    final Map<String, dynamic> old = r.toJson()
      ..remove('ecg_trial_hr_bpm')
      ..remove('bp_trial_sbp')
      ..remove('bp_trial_dbp');
    final MeasurementRecord o = MeasurementRecord.fromJson(old);
    expect(o.ecgTrialHrBpm, isNull);
    expect(o.bpTrialSbp, isNull);
  });
}
