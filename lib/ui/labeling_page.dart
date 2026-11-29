/// 录音标注：在时间轴上打点，给项圈音频模型提供真值。录音本身是连续的（项圈侧），
/// 这里只负责"什么时间发生了什么"。独立于其他页面，只通过 LabelingController 工作。
///
/// Flutter UI (compiled on the app dev's machine). The logic/persistence live in
/// lib/labeling/ (pure Dart, unit-tested); this file is presentation only.
library;

import 'package:flutter/material.dart';

import '../labeling/label_schema.dart';
import '../labeling/labeling_controller.dart';
import '../labeling/labeling_session.dart';

class LabelingPage extends StatefulWidget {
  const LabelingPage({super.key, required this.controller});
  final LabelingController controller;

  @override
  State<LabelingPage> createState() => _LabelingPageState();
}

class _LabelingPageState extends State<LabelingPage> {
  LabelingController get c => widget.controller;
  final TextEditingController _dog = TextEditingController(text: 'dogA');
  final TextEditingController _dev = TextEditingController(text: 'collar-0001');

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('录音标注'), actions: <Widget>[
        ListenableBuilder(
          listenable: c,
          builder: (_, __) => c.active
              ? IconButton(
                  tooltip: '导出(JSONL)分享',
                  icon: const Icon(Icons.ios_share),
                  onPressed: c.exportAndShare)
              : const SizedBox.shrink(),
        ),
      ]),
      body: ListenableBuilder(
        listenable: c,
        builder: (BuildContext context, _) => c.active ? _activeBody(context) : _startBody(context),
      ),
    );
  }

  // ---- start panel ----------------------------------------------------------
  Widget _startBody(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(16), children: <Widget>[
      const Text('开始一次标注会话。录音在项圈侧连续进行，这里只在时间轴上打标签。',
          style: TextStyle(fontSize: 13)),
      const SizedBox(height: 16),
      TextField(controller: _dog, decoration: const InputDecoration(labelText: 'dog_id')),
      const SizedBox(height: 8),
      TextField(controller: _dev, decoration: const InputDecoration(labelText: 'device_id')),
      const SizedBox(height: 20),
      FilledButton.icon(
        icon: const Icon(Icons.fiber_manual_record),
        label: const Text('开始会话'),
        onPressed: () async {
          await c.start(dogId: _dog.text.trim(), deviceId: _dev.text.trim());
          if (mounted) _calibrationGuide(context);
        },
      ),
    ]);
  }

  // ---- active session -------------------------------------------------------
  Widget _activeBody(BuildContext context) {
    final List<LabelDef> quick = kLabels.where((LabelDef d) => d.quick).toList();
    final List<LabelEvent> openIntervals =
        c.labels.where((LabelEvent e) => e.intervalOpen).toList();
    return Column(children: <Widget>[
      _modeBar(context),
      if (openIntervals.isNotEmpty) _openIntervalsBar(openIntervals),
      Padding(
        padding: const EdgeInsets.all(8),
        child: Wrap(spacing: 8, runSpacing: 8, children: <Widget>[
          for (final LabelDef d in quick) _labelButton(d),
          OutlinedButton.icon(
              icon: const Icon(Icons.more_horiz), label: const Text('更多'),
              onPressed: () => _moreSheet(context)),
        ]),
      ),
      const Divider(height: 1),
      Expanded(child: _labelList(context)),
    ]);
  }

  Widget _modeBar(BuildContext context) {
    final LabelingSession s = c.session!;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(children: <Widget>[
          Expanded(child: Text('会话 ${s.sessionId}\n${s.dogId} · ${c.labels.length} 个标签',
              style: const TextStyle(fontSize: 11))),
          Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
            Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
              const Text('采集模式', style: TextStyle(fontSize: 11)),
              Switch(value: s.collectionMode, onChanged: (bool v) => c.setCollectionMode(v)),
            ]),
            const Text('(stub：仅本地置位，不发命令给项圈)', style: TextStyle(fontSize: 9, color: Colors.grey)),
          ]),
          if (c.timeSyncAvailable)
            IconButton(
              tooltip: '时间同步(手动，会向项圈发手机UTC)',
              icon: const Icon(Icons.sync, size: 20),
              onPressed: c.timeSyncNow,
            ),
          TextButton(onPressed: () => _confirmStop(context), child: const Text('结束')),
        ]),
      ),
    );
  }

  Widget _openIntervalsBar(List<LabelEvent> open) {
    return Container(
      width: double.infinity,
      color: Colors.amber.withValues(alpha: 0.2),
      padding: const EdgeInsets.all(8),
      child: Wrap(spacing: 8, children: <Widget>[
        const Text('进行中的区间：', style: TextStyle(fontSize: 12)),
        for (final LabelEvent e in open)
          ActionChip(label: Text('结束 ${e.def.zh}'), onPressed: () => c.closeInterval(e)),
      ]),
    );
  }

  Widget _labelButton(LabelDef d) {
    return FilledButton.tonal(
      onPressed: () async {
        final LabelEvent e = await c.add(d.id);
        if (d.source == LabelSource.otherDog && mounted) _askDistance(e);
      },
      child: Text(d.isInterval ? '${d.zh}▶' : d.zh),
    );
  }

  Widget _labelList(BuildContext context) {
    final List<LabelEvent> items = c.labels;
    if (items.isEmpty) {
      return const Center(child: Text('还没有标签。主人经常按晚——按下后可用 −5/−10/−30s 往前调。'));
    }
    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (BuildContext ctx, int i) {
        final LabelEvent e = items[i];
        return ListTile(
          dense: true,
          title: Text('${e.def.zh}${e.isInterval ? (e.endPhoneUtcMs == null ? "（未结束）" : "（区间）") : ""}'
              '${e.distanceM != null ? " · ${e.distanceM}m" : ""}'),
          subtitle: Text('${_hms(e.phoneUtcMs)}${e.endPhoneUtcMs != null ? " → ${_hms(e.endPhoneUtcMs!)}" : ""}'
              '${e.collarRef == null ? "  · 无项圈时钟" : "  · link ${e.collarRef!.linkAgeMs}ms"}'
              '${e.note.isNotEmpty ? "  · ${e.note}" : ""}',
              style: const TextStyle(fontSize: 11)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
            _nudge(e, -5), _nudge(e, -10), _nudge(e, -30),
            IconButton(icon: const Icon(Icons.edit, size: 18), onPressed: () => _editSheet(ctx, e)),
          ]),
        );
      },
    );
  }

  Widget _nudge(LabelEvent e, int sec) => TextButton(
        style: TextButton.styleFrom(minimumSize: const Size(36, 32), padding: EdgeInsets.zero),
        onPressed: () => c.nudge(e, sec * 1000),
        child: Text('${sec}s', style: const TextStyle(fontSize: 11)),
      );

  // ---- dialogs/sheets -------------------------------------------------------
  void _calibrationGuide(BuildContext context) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('开始标定'),
        content: const Text('请对着项圈 拍一下手，然后 静默 5 秒。\n拍手声用作手机与项圈的时间对齐锚点。'),
        actions: <Widget>[
          TextButton(
            onPressed: () async {
              await c.runCalibration();
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('我拍了手，开始静默'),
          ),
        ],
      ),
    );
  }

  void _moreSheet(BuildContext context) {
    final List<LabelDef> rest = kLabels.where((LabelDef d) => !d.quick).toList();
    showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext ctx) => SafeArea(
        child: Wrap(children: <Widget>[
          for (final LabelDef d in rest)
            ListTile(
              title: Text('${d.zh}  ${d.isInterval ? "（区间）" : ""}'),
              subtitle: Text('${d.category} · ${d.type7 ?? "—"}', style: const TextStyle(fontSize: 11)),
              onTap: () async {
                Navigator.pop(ctx);
                final LabelEvent e = await c.add(d.id);
                if (d.source == LabelSource.otherDog && mounted) _askDistance(e);
              },
            ),
        ]),
      ),
    );
  }

  void _askDistance(LabelEvent e) {
    showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('别的狗离项圈多远？'),
        content: Wrap(spacing: 8, children: <Widget>[
          for (final int m in <int>[1, 2, 4])
            FilledButton(
                onPressed: () {
                  c.edit(e, distanceM: m);
                  Navigator.pop(ctx);
                },
                child: Text('$m 米')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('不填')),
        ]),
      ),
    );
  }

  void _editSheet(BuildContext context, LabelEvent e) {
    final TextEditingController note = TextEditingController(text: e.note);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom, left: 16, right: 16, top: 16),
        child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
          Text('编辑 ${e.def.zh}', style: Theme.of(ctx).textTheme.titleMedium),
          DropdownButton<String>(
            value: e.labelId,
            isExpanded: true,
            items: <DropdownMenuItem<String>>[
              for (final LabelDef d in kLabels)
                DropdownMenuItem<String>(value: d.id, child: Text(d.zh)),
            ],
            onChanged: (String? v) {
              if (v != null) c.edit(e, labelId: v);
            },
          ),
          Wrap(spacing: 8, children: <Widget>[
            for (final int s in <int>[-30, -10, -5, 5, 10, 30])
              OutlinedButton(onPressed: () => c.nudge(e, s * 1000), child: Text('${s > 0 ? "+" : ""}${s}s')),
          ]),
          TextField(controller: note, decoration: const InputDecoration(labelText: '备注')),
          const SizedBox(height: 8),
          Row(children: <Widget>[
            TextButton.icon(
                icon: const Icon(Icons.delete, color: Colors.red),
                label: const Text('删除', style: TextStyle(color: Colors.red)),
                onPressed: () {
                  c.delete(e);
                  Navigator.pop(ctx);
                }),
            const Spacer(),
            FilledButton(
                onPressed: () {
                  c.edit(e, note: note.text);
                  Navigator.pop(ctx);
                },
                child: const Text('保存')),
          ]),
          const SizedBox(height: 12),
        ]),
      ),
    );
  }

  void _confirmStop(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('结束会话？'),
        content: const Text('结束后可用右上角导出 JSONL 分享。'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
              onPressed: () async {
                await c.stop();
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) await c.exportAndShare();
              },
              child: const Text('结束并导出')),
        ],
      ),
    );
  }

  static String _hms(int utcMs) {
    final DateTime d = DateTime.fromMillisecondsSinceEpoch(utcMs);
    String two(int x) => x.toString().padLeft(2, '0');
    return '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
  }
}
