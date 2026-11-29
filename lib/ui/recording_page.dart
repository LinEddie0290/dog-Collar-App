import 'package:flutter/material.dart';

import '../labeling/labeling_controller.dart';
import '../state/continuous_monitor.dart';
import 'app_colors.dart';
import 'labeling_page.dart';
import 'widgets/monitor_bar.dart';

/// 记录・测试：記録の開始・停止のバー（入力の選び方つき）。📊 でテスト画面を開く。
/// 前は「每天」のページの上にあった（T35 で开发に移した）。
///
/// feature/labeling: 这里多了一个「录音标注」入口（给项圈音频模型做真值）。标注本身
/// 完全独立在 lib/labeling/ + LabelingPage 里，这里只持有一个 controller 并打开它，
/// 这样进出页面不会丢失进行中的会话。其余逻辑未改。
class RecordingPage extends StatefulWidget {
  const RecordingPage({super.key, required this.monitor});

  final ContinuousMonitor monitor;

  @override
  State<RecordingPage> createState() => _RecordingPageState();
}

class _RecordingPageState extends State<RecordingPage> {
  // TODO(app dev): pass the real app version (e.g. package_info_plus) if desired.
  late final LabelingController _labeling = LabelingController(appVersion: 'dog-collar-app');

  @override
  void dispose() {
    _labeling.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('记录・测试')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: <Widget>[
          MonitorBar(monitor: widget.monitor),
          const SizedBox(height: 12),
          const Text(
            '记录中的结果在「今天」和「健康」里看（原始数字在「我的 → 开发 → 每天（旧）」）。📊 打开测试画面（正确答案的按钮・导出等）。',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 20),
          const Divider(),
          const SizedBox(height: 8),
          const Text('录音标注（给项圈音频模型做真值）',
              style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          const Text('录音时顺手在时间轴上打标签（叫声/环境/出门回来）。导出 JSONL 给评测用。',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          const SizedBox(height: 8),
          FilledButton.icon(
            icon: const Icon(Icons.label_important_outline),
            label: const Text('打开录音标注'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => LabelingPage(controller: _labeling),
            )),
          ),
        ],
      ),
    );
  }
}
