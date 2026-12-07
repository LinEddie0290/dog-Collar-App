import 'dart:async';
import 'dart:io';

import 'package:collar_data/collar_data.dart';
import 'package:flutter/material.dart';

import '../../data/storage_info.dart';
import '../../pipeline/imu_input.dart';
import '../../pipeline/pipeline_runner.dart';
import '../../pipeline/pipeline_store.dart';
import '../../state/continuous_monitor.dart';
import '../app_colors.dart';

/// 12-07：長い記録のための見張り。つながり・最後に受けた時刻・保存の様子・スマホの空き容量。
/// 首輪の電池は PET v1 に値がないので出せない（ファームで足すまで、「最后收到」で代わりに見る）。
class RecordHealthCard extends StatefulWidget {
  const RecordHealthCard({super.key, required this.monitor, this.freeBytes = phoneFreeBytes, this.every = const Duration(seconds: 5)});

  final ContinuousMonitor monitor;
  final Future<int?> Function() freeBytes;
  final Duration every;

  @override
  State<RecordHealthCard> createState() => _RecordHealthCardState();
}

class _RecordHealthCardState extends State<RecordHealthCard> {
  Timer? _timer;
  int? _free;
  int? _sessionBytes;
  int? _frameFileBytes;

  @override
  void initState() {
    super.initState();
    widget.monitor.addListener(_changed);
    widget.monitor.runner.addListener(_changed);
    _refresh();
    _timer = Timer.periodic(widget.every, (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.monitor.removeListener(_changed);
    widget.monitor.runner.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    final int? free = await widget.freeBytes();
    int? sb, fb;
    final PipelineStore? store = widget.monitor.runner.store;
    final String? id = widget.monitor.runner.session?.id;
    try {
      if (store != null && id != null) {
        sb = await store.sessionBytes(id);
        final Directory d = await store.dir();
        final DateTime t = DateTime.now();
        final String day = '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
        final File f = File('${d.parent.path}/collar-ble-$day.jsonl');
        fb = f.existsSync() ? f.lengthSync() : null;
      }
    } on Object {
      // 読めなくても表示は続ける
    }
    if (!mounted) return;
    setState(() {
      _free = free;
      _sessionBytes = sb;
      _frameFileBytes = fb;
    });
  }

  static String _clock(int ms) {
    final DateTime t = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final ContinuousMonitor m = widget.monitor;
    final PipelineRunner r = m.runner;
    final int now = DateTime.now().millisecondsSinceEpoch;
    final List<(String, bool)> lines = <(String, bool)>[];

    if (m.running && m.runningKind == InputKind.collar) {
      if (m.reconnecting) {
        final int s = m.linkLostAt == null ? 0 : DateTime.now().difference(m.linkLostAt!).inSeconds;
        lines.add(('项圈断开了，正在重新连接（$s 秒）。记录没有停', true));
      } else {
        lines.add(('项圈：已连接${m.linkDrops > 0 ? '（这次记录断开过 ${m.linkDrops} 次）' : ''}', false));
      }
    }
    final int? last = r.lastReceivedMs;
    if (last != null) {
      final int ago = ((now - last) / 1000).round();
      lines.add(('最后收到数据：${_clock(last)}（$ago 秒前）', m.running && ago >= 10));
    } else if (m.running) {
      lines.add(('还没有收到数据', false));
    }

    final List<String> save = <String>[
      if (_sessionBytes != null) '这次记录 ${formatBytes(_sessionBytes!)}',
      if (m.link.archive != null) '首轮原始帧 ${m.link.archive!.written} 行',
      if (_frameFileBytes != null) '（今天的文件 ${formatBytes(_frameFileBytes!)}）',
    ];
    if (save.isNotEmpty) lines.add(('保存：${save.join('　')}', false));
    final int storeErr = r.store?.writeErrors ?? 0;
    final FrameArchive? arch = m.link.archive;
    final int frameErr = arch?.writeErrors ?? 0;
    if (storeErr > 0 || frameErr > 0) {
      lines.add(('写入失败：记录 $storeErr 次・原始帧 $frameErr 次（${r.store?.lastWriteError ?? arch?.lastError ?? ''}）', true));
    }

    final int? free = _free;
    if (free != null) {
      final DateTime? st = m.startedAt;
      final double? h = (m.running && st != null && _sessionBytes != null)
          ? hoursLeft(
              freeBytes: free,
              recordedBytes: _sessionBytes! + (_frameFileBytes ?? 0),
              elapsed: DateTime.now().difference(st))
          : null;
      lines.add(('手机剩余空间：${formatBytes(free)}${h == null ? '' : '（按现在的速度还能记录约 ${h.toStringAsFixed(h < 10 ? 1 : 0)} 小时）'}',
          free < (1 << 30)));
    }
    lines.add(('项圈的电量：现在的项圈不发电量（固件加上以前，看「最后收到数据」）', false));

    return Container(
      key: const ValueKey<String>('record-health'),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: m.reconnecting ? AppColors.warn : AppColors.border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text('长时间记录的状态',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
          const SizedBox(height: 4),
          for (final (String t, bool bad) in lines)
            Text(t, style: TextStyle(fontSize: 12, color: bad ? AppColors.warn : AppColors.textSecondary)),
        ],
      ),
    );
  }
}
