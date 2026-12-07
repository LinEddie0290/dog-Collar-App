import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../l10n/error_text.dart';
import '../../pipeline/imu_input.dart';
import '../../pipeline/pipeline_runner.dart';
import '../../state/continuous_monitor.dart';
import '../app_colors.dart';
import '../test_page.dart';

/// T34-A・F：記録バー（「我的 → 开发 → 记录・测试」の画面に出す。前は「每天」の上）。入力の選び方（项圈／Unity／模拟）、開始・停止、
/// 今の処理の様子。文言は暫定で中国語直書き（デザインと 3 言語はあとで）。
/// 詳しい数字は C のテスト画面に出す。
class MonitorBar extends StatelessWidget {
  const MonitorBar({super.key, required this.monitor});

  final ContinuousMonitor monitor;

  static const Map<InputKind, String> _names = <InputKind, String>{
    InputKind.collar: '项圈',
    InputKind.unity: 'Unity',
    InputKind.fake: '模拟',
  };

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[monitor, monitor.runner]),
      builder: (BuildContext context, Widget? _) {
        final PipelineRunner r = monitor.runner;
        final bool locked = monitor.running || monitor.starting;
        final String state;
        if (monitor.starting) {
          state = '连接中…';
        } else if (monitor.running) {
          final WindowResult? last = r.recent.isEmpty ? null : r.recent.last;
          final String now = last == null
              ? '等待数据（约 40 秒后出第一个结果）'
              : '${r.lastState?.rest ?? false ? '安静' : '在动'}・${last.label} ${(last.prob * 100).round()}%';
          state = monitor.reconnecting
              ? '记录中（${_names[monitor.runningKind]}）：项圈断开了，正在重新连接…（记录没有停）'
              : '记录中（${_names[monitor.runningKind]}）：${r.windowsTotal} 秒　$now';
        } else {
          state = r.windowsTotal > 0 ? '已停止（这次 ${r.windowsTotal} 秒）' : '没有在记录';
        }
        final String? inputLine = monitor.input?.statusLine;
        final String? err = errorText(AppStringsScope.of(context), monitor.errorMessage);
        return Container(
          key: const ValueKey<String>('monitor-bar'),
          padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(color: monitor.running ? AppColors.connected : AppColors.border),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(monitor.running ? Icons.fiber_manual_record : Icons.radio_button_unchecked,
                      size: 16, color: monitor.running ? AppColors.accent : AppColors.textFaint),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(state, style: const TextStyle(fontSize: 13, color: AppColors.textPrimary)),
                        if (inputLine != null)
                          Text(inputLine, style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                        if (err != null) Text(err, style: const TextStyle(fontSize: 12, color: AppColors.warn)),
                        if (r.lastError != null && monitor.running)
                          Text('处理：${r.lastError}',
                              style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const ValueKey<String>('open-test-page'),
                    tooltip: '测试画面',
                    icon: const Icon(Icons.analytics_outlined),
                    onPressed: () => Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => TestPage(monitor: monitor))),
                  ),
                  FilledButton.tonal(
                    key: const ValueKey<String>('monitor-toggle'),
                    onPressed: monitor.starting ? null : monitor.toggle,
                    child: Text(monitor.running ? '停止记录' : '开始记录'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  for (final InputKind k in InputKind.values)
                    ChoiceChip(
                      key: ValueKey<String>('input-${k.name}'),
                      label: Text(_names[k]!),
                      selected: monitor.kind == k,
                      onSelected: locked ? null : (_) => monitor.setInput(kind: k),
                      visualDensity: VisualDensity.compact,
                    ),
                  if (monitor.kind == InputKind.unity)
                    ActionChip(
                      key: const ValueKey<String>('unity-url'),
                      avatar: const Icon(Icons.edit, size: 14),
                      label: Text(monitor.unityUrl, style: const TextStyle(fontSize: 11)),
                      onPressed: locked ? null : () => _editUrl(context),
                      visualDensity: VisualDensity.compact,
                    ),
                  if (monitor.kind == InputKind.fake)
                    for (final double s in const <double>[1, 10, 60])
                      ChoiceChip(
                        key: ValueKey<String>('fake-speed-${s.round()}'),
                        label: Text('×${s.round()}'),
                        selected: monitor.fakeSpeed == s,
                        onSelected: locked ? null : (_) => monitor.setInput(fakeSpeed: s),
                        visualDensity: VisualDensity.compact,
                      ),
                  // T36：模拟の「BLE が切れた」（安全区の外で切れると「可能走失」）。記録中だけ
                  if (monitor.input case final FakeImuInput f)
                    FilterChip(
                      key: const ValueKey<String>('fake-disconnect'),
                      label: const Text('模拟断开'),
                      selected: !f.linked,
                      onSelected: (bool on) => f.setLinked(!on),
                      visualDensity: VisualDensity.compact,
                    ),
                  // T11：模拟の「发烧」（皮膚の温度 +1.5℃）
                  if (monitor.input case final FakeImuInput f)
                    FilterChip(
                      key: const ValueKey<String>('fake-fever'),
                      label: const Text('模拟发烧'),
                      selected: f.fever,
                      onSelected: f.setFever,
                      visualDensity: VisualDensity.compact,
                    ),
                  // T34-G：模拟の緊急（模拟のときだけ）。摔倒は IMU の波形を入れる → 2 分後に「可能倒下了」
                  if (monitor.input case final FakeImuInput f)
                    ActionChip(
                      key: const ValueKey<String>('fake-fall'),
                      label: const Text('模拟摔倒'),
                      onPressed: f.injectFall,
                      visualDensity: VisualDensity.compact,
                    ),
                  if (monitor.input is FakeImuInput && monitor.emergency != null)
                    ActionChip(
                      key: const ValueKey<String>('fake-heart'),
                      label: const Text('模拟心率高'),
                      onPressed: () {
                        // 安全線の外が 2 回続いた、と同じ（1 分おき）
                        final int now = DateTime.now().millisecondsSinceEpoch;
                        monitor.emergency!.addHeart(tMs: now - 60000, bpm: 190, good: true, fake: true);
                        monitor.emergency!.addHeart(tMs: now, bpm: 195, good: true, fake: true);
                      },
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _editUrl(BuildContext context) async {
    final TextEditingController c = TextEditingController(text: monitor.unityUrl);
    final String? url = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Unity 的地址'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(hintText: 'ws://192.168.1.96:8765/imu'),
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('好')),
        ],
      ),
    );
    c.dispose();
    if (url != null && url.isNotEmpty) await monitor.setInput(unityUrl: url);
  }
}
