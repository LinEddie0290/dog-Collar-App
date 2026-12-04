import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'l10n/app_language.dart';
import 'l10n/app_strings.dart';
import 'state/app_notifier.dart';
import 'state/emergency_controller.dart';
import 'state/locale_controller.dart';
import 'data/measurement_store.dart';
import 'data/walk.dart';
import 'state/location_controller.dart';
import 'state/my_location_controller.dart';
import 'state/collar_link.dart';
import 'state/vitals_session.dart';
import 'state/continuous_monitor.dart';
import 'state/phone_location_source.dart';
import 'state/walk_controller.dart';
import 'pipeline/auto_vitals.dart';
import 'pipeline/pipeline_runner.dart';
import 'pipeline/auto_vitals_history.dart';
import 'pipeline/pipeline_store.dart';
import 'pipeline/pipeline_summary_repository.dart';
import 'ui/amap_init.dart';
import 'ui/root_shell.dart';
import 'ui/theme.dart';

void main() {
  runApp(const CollarApp());
}

class CollarApp extends StatefulWidget {
  const CollarApp({super.key});

  @override
  State<CollarApp> createState() => _CollarAppState();
}

class _CollarAppState extends State<CollarApp> {
  final LocaleController _localeController = LocaleController();
  late final LocationController _locationController;
  final MeasurementStore _measurementStore = MeasurementStore();
  final CollarLink _collarLink = CollarLink();
  late final VitalsSession _vitalsSession;
  // T34-A：スマホの中の処理の流れ（受けた IMU → 毎日のまとめ）
  final PipelineStore _pipelineStore = PipelineStore();
  // T34-B：記録の中のデータから心拍を測る（自動・記録中の手動）
  final AutoVitals _autoVitals = AutoVitals();
  late final PipelineRunner _pipelineRunner = PipelineRunner(store: _pipelineStore, autoVitals: _autoVitals);
  late final ContinuousMonitor _monitor;
  late final EmergencyController _emergency;
  late final PipelineSummaryRepository _liveSummary;
  // 散歩記録（スマホの GPS、安全タブ）
  final WalkController _walk = WalkController(store: WalkStore(), source: const PhoneLocationSource());
  // 地図の自分の位置（App を開いている間だけ・散歩中は散歩の位置を使う）
  late final MyLocationController _myLocation =
      MyLocationController(source: const PhoneLocationSource(background: false), walk: _walk);
  bool _amapInitialized = false;

  @override
  void initState() {
    super.initState();
    // T36：位置は記録の入力から受け取る（古い CollarController はもう使わない）。通知は可能走失・回到安全区だけ
    final LocalAppNotifier notifier = LocalAppNotifier();
    unawaited(notifier.init()); // 通知の許可を最初に聞く（断られても画面の表示は出る）
    _locationController = LocationController(notifier: notifier);
    // T34-G：冲击・倒下・心率异常（記録の IMU と自動の心拍から。通知は倒下・心率だけ）
    _emergency = EmergencyController(notifier: notifier);
    _vitalsSession =
        VitalsSession(
      store: _measurementStore,
      link: _collarLink,
      blockedReason: () => _monitor.running ? '正在记录：请在「我的 → 开发 → 记录・测试」的测试画面（📊）按「现在测」，不会断开' : null,
    );
    // 測れた（品質が悪いのも含む）ら、今の測定の履歴にも入れる（D-050 B3）。波形の画像つき
    final AttemptHistorySaver saver = AttemptHistorySaver(
      saveStrip: _measurementStore.saveRhythmStripPng,
      saveRecord: _measurementStore.save,
    );
    _autoVitals.finishedListeners.add((VitalAttempt a) => unawaited(saver.save(a)));
    _monitor = ContinuousMonitor(
        link: _collarLink,
        runner: _pipelineRunner,
        vitals: _vitalsSession,
        location: _locationController,
        emergency: _emergency);
    _liveSummary = PipelineSummaryRepository(store: _pipelineStore, changes: _pipelineRunner.dataVersion);
    unawaited(_collarLink.loadKnown());
    unawaited(_localeController.loadSaved());
    unawaited(_monitor.loadSaved());
    unawaited(_locationController.loadSaved());
    unawaited(_walk.loadHistory());
  }

  @override
  void dispose() {
    _localeController.dispose();
    _locationController.dispose();
    _myLocation.dispose();
    _walk.dispose();
    _emergency.dispose();
    _monitor.dispose();
    _pipelineRunner.dispose();
    _autoVitals.dispose();
    _vitalsSession.dispose();
    _collarLink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 高徳地図 SDK の初期化は BuildContext が要るので、ここで一度だけ呼ぶ。
    // API キーが未設定 (isAmapConfigured == false) の間は呼ばない —
    // amap_init.dart の説明どおり、プレースホルダーキーで SDK を呼ぶと
    // エラーになる可能性があるため。
    if (!_amapInitialized && isAmapConfigured) {
      _amapInitialized = true;
      initAmap(context);
    }

    return AnimatedBuilder(
      animation: _localeController,
      builder: (BuildContext context, Widget? _) {
        final AppStrings strings = AppStrings.forLanguage(_localeController.language);
        return MaterialApp(
          title: strings.appTitle,
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(),
          locale: Locale(_localeController.language.code),
          supportedLocales: const <Locale>[
            Locale('ja'),
            Locale('en'),
            Locale('zh'),
          ],
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          builder: (BuildContext context, Widget? child) {
            return AppStringsScope(
              language: _localeController.language,
              child: child!,
            );
          },
          home: RootShell(
            localeController: _localeController,
            locationController: _locationController,
            vitalsSession: _vitalsSession,
            collarLink: _collarLink,
            monitor: _monitor,
            liveSummary: _liveSummary,
            walkController: _walk,
            myLocationController: _myLocation,
          ),
        );
      },
    );
  }
}
