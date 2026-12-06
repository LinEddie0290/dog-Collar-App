/// T48：和狗聊天。犬が自分の 1 日を、自分の普段と比べて話す（決まりの文＋数字、lib/data/dog_talk.dart）。
/// 下の質問を押すと答える。犬のアイコンは最初は 🐶、右上で変えられる（スマホに保存）。文言は中国語だけ。
library;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/daily_summary.dart';
import '../data/dog_talk.dart';
import '../data/home_snapshot.dart' show todayKey;
import '../data/walk.dart';
import '../state/walk_controller.dart';
import 'home/water_background.dart';
import 'home/water_style.dart';

const List<String> dogAvatars = <String>['🐶', '🐕', '🦮', '🐩', '🐕‍🦺', '🐾'];
const String _kAvatar = 'dog_chat.avatar';

class _Msg {
  const _Msg(this.text, {required this.fromDog});
  final String text;
  final bool fromDog;
}

class DogChatPage extends StatefulWidget {
  const DogChatPage({super.key, this.source, this.walk, this.dogName = '', this.clock = DateTime.now});

  /// 首輪の 1 日まとめ（本物）。null なら散歩記録だけ。
  final SummarySource? source;

  /// 散歩記録（スマホの GPS）。
  final WalkController? walk;
  final String dogName;
  final DateTime Function() clock;

  @override
  State<DogChatPage> createState() => _DogChatPageState();
}

class _DogChatPageState extends State<DogChatPage> {
  final List<_Msg> _msgs = <_Msg>[];
  final ScrollController _scroll = ScrollController();
  List<DayStats> _days = const <DayStats>[];
  bool _loading = true;
  int _avatar = 0;

  String get _name => widget.dogName.isEmpty ? '狗狗' : widget.dogName;

  @override
  void initState() {
    super.initState();
    _msgs.add(_Msg('主人好！我是$_name～ 想知道我今天过得怎么样吗？点下面的问题问我吧。', fromDog: true));
    _load();
  }

  Future<void> _load() async {
    SummaryBundle? b;
    try {
      b = await widget.source?.load();
    } catch (_) {
      b = null;
    }
    final List<WalkRecord> walks = widget.walk?.history ?? const <WalkRecord>[];
    if (!mounted) return;
    setState(() {
      _days = dayStatsFrom(b, walks);
      _loading = false;
    });
    // アイコンはあとで（読めなくても質問は先に出す）
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      final int a = (p.getInt(_kAvatar) ?? 0).clamp(0, dogAvatars.length - 1);
      if (mounted && a != _avatar) setState(() => _avatar = a);
    } catch (_) {
      // 保存できない所では最初のアイコン
    }
  }

  void _ask(TalkTopic t) {
    setState(() {
      _msgs.add(_Msg(talkQuestions[t]!, fromDog: false));
      for (final String s in dogReply(t, _days, todayKey(widget.clock()))) {
        _msgs.add(_Msg(s, fromDog: true));
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _pickAvatar() async {
    final int? i = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            const Text('选一个头像', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: WaterColors.text)),
            const SizedBox(height: 12),
            Wrap(spacing: 12, runSpacing: 12, children: <Widget>[
              for (int k = 0; k < dogAvatars.length; k++)
                InkWell(
                  key: ValueKey<String>('avatar-$k'),
                  borderRadius: BorderRadius.circular(28),
                  onTap: () => Navigator.of(ctx).pop(k),
                  child: _Avatar(emoji: dogAvatars[k], size: 52, selected: k == _avatar),
                ),
            ]),
          ]),
        ),
      ),
    );
    if (i == null || !mounted) return;
    setState(() => _avatar = i);
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      await p.setInt(_kAvatar, i);
    } catch (_) {}
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String emoji = dogAvatars[_avatar];
    return Scaffold(
      key: const ValueKey<String>('dog-chat'),
      backgroundColor: WaterColors.bgTop,
      appBar: AppBar(
        title: Text('和$_name聊天', style: const TextStyle(fontSize: 17, color: WaterColors.text)),
        backgroundColor: WaterColors.bgTop,
        surfaceTintColor: Colors.transparent,
        foregroundColor: WaterColors.text,
        actions: <Widget>[
          IconButton(
            key: const ValueKey<String>('dog-chat-avatar'),
            tooltip: '换头像',
            onPressed: _pickAvatar,
            icon: Text(emoji, style: const TextStyle(fontSize: 22)),
          ),
        ],
      ),
      body: WaterBackground(
        child: Column(children: <Widget>[
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              itemCount: _msgs.length,
              itemBuilder: (BuildContext _, int i) => _Bubble(msg: _msgs[i], emoji: emoji),
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: const BoxDecoration(
              color: Color(0xE6FFFFFF),
              border: Border(top: BorderSide(color: WaterColors.line)),
            ),
            child: SafeArea(
              top: false,
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(8),
                      child: Text('正在看今天的数据…', style: TextStyle(fontSize: 12, color: WaterColors.sub)),
                    )
                  : Wrap(spacing: 8, runSpacing: 8, children: <Widget>[
                      for (final TalkTopic t in TalkTopic.values)
                        ActionChip(
                          key: ValueKey<String>('ask-${t.name}'),
                          label: Text(talkQuestions[t]!, style: const TextStyle(fontSize: 13)),
                          onPressed: () => _ask(t),
                        ),
                    ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.emoji, this.size = 34, this.selected = false});
  final String emoji;
  final double size;
  final bool selected;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: const LinearGradient(colors: <Color>[Color(0xFFBFF4FF), Color(0xFF49B6E0)]),
          border: selected ? Border.all(color: WaterColors.alert, width: 3) : null,
        ),
        child: Text(emoji, style: TextStyle(fontSize: size * 0.55)),
      );
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.msg, required this.emoji});
  final _Msg msg;
  final String emoji;

  @override
  Widget build(BuildContext context) {
    final Widget bubble = Flexible(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: msg.fromDog ? Colors.white : const Color(0xFF14BFE0),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(msg.fromDog ? 4 : 16),
            bottomRight: Radius.circular(msg.fromDog ? 16 : 4),
          ),
          boxShadow: const <BoxShadow>[BoxShadow(color: Color(0x14000000), blurRadius: 4, offset: Offset(0, 1))],
        ),
        child: Text(msg.text,
            style: TextStyle(fontSize: 14.5, height: 1.45, color: msg.fromDog ? WaterColors.text : Colors.white)),
      ),
    );
    return Row(
      mainAxisAlignment: msg.fromDog ? MainAxisAlignment.start : MainAxisAlignment.end,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: msg.fromDog
          ? <Widget>[_Avatar(emoji: emoji), const SizedBox(width: 8), bubble, const SizedBox(width: 40)]
          : <Widget>[const SizedBox(width: 60), bubble],
    );
  }
}
