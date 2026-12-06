// T48：和狗聊天。自分の普段（前の 14 日の中央値、3 日以上）と比べて、決まりの文＋数字で話す。
import 'package:collar_app/data/daily_summary.dart';
import 'package:collar_app/data/dog_talk.dart';
import 'package:collar_app/data/walk.dart';
import 'package:collar_app/ui/dog_chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

HistoryDay _h(String d, double active, double sleep, [double itch = 0]) =>
    HistoryDay(date: d, validDay: true, activeMin: active, sleepMin: sleep, itchCount: itch);

/// 12-01〜12-04：普段は運動 30 分・睡眠 12 時間、今日（12-04）は運動 50 分・挠 9 回（普段 2 回）。
SummaryBundle _bundle() => SummaryBundle(dogId: 'd', days: const <DayEntry>[], history: <HistoryDay>[
      _h('2026-11-30', 30, 720, 2),
      _h('2026-12-01', 28, 700, 2),
      _h('2026-12-02', 32, 740, 2),
      _h('2026-12-03', 30, 720, 2),
      _h('2026-12-04', 50, 600, 9),
    ]);

class _Src implements SummarySource {
  @override
  Listenable? get changes => null;
  @override
  Future<SummaryBundle> load() async => _bundle();
}

void main() {
  test('比べ方：±15% で少し、±40% でとても。普段は 3 日以上', () {
    expect(compareTo(50, 30), Change.muchMore);
    expect(compareTo(36, 30), Change.more);
    expect(compareTo(31, 30), Change.same);
    expect(compareTo(24, 30), Change.less);
    expect(compareTo(10, 30), Change.muchLess);
    expect(compareTo(10, null), isNull);
    final List<DayStats> days = dayStatsFrom(_bundle(), const <WalkRecord>[]);
    expect(baseline(days, '2026-12-04', (DayStats d) => d.activeMin).value, 30);
    expect(baseline(days, '2026-12-02', (DayStats d) => d.activeMin).need, 1); // 前は 2 日だけ
  });

  test('今天：運動は普段よりとても多い、睡眠は少し少ない、挠は多い（主人に見てもらう）', () {
    final List<String> r = dogReply(TalkTopic.today, dayStatsFrom(_bundle(), const <WalkRecord>[]), '2026-12-04');
    expect(r[0], startsWith('今天我运动了 50 分钟，比平时多'));
    expect(r[1], contains('昨晚我睡了 10 小时 0 分钟'));
    expect(r[1], contains('比平时'));
    expect(r.any((String s) => s.contains('今天挠痒痒 9 次') && s.contains('主人帮我看看')), isTrue);
  });

  test('和昨天比・散歩（スマホの散歩記録も入る）・データがないとき', () {
    final WalkRecord w = WalkRecord(
      startMs: DateTime.utc(2026, 12, 4, 2).millisecondsSinceEpoch,
      endMs: DateTime.utc(2026, 12, 4, 2, 30).millisecondsSinceEpoch,
      points: <WalkPoint>[
        for (int i = 0; i <= 30; i++)
          WalkPoint(tMs: DateTime.utc(2026, 12, 4, 2, i).millisecondsSinceEpoch, lat: 31.2 + i * 0.0003, lng: 121.47),
      ],
    );
    final List<DayStats> days = dayStatsFrom(_bundle(), <WalkRecord>[w]);
    final List<String> y = dogReply(TalkTopic.yesterday, days, '2026-12-04');
    expect(y.first, '运动：今天 50 分钟，12-03 30 分钟，多了 20 分钟。');
    final List<String> walk = dogReply(TalkTopic.walk, days, '2026-12-04');
    expect(walk.first, startsWith('今天散步了 1 次，一共 1.0 公里，30 分钟'));
    expect(dogReply(TalkTopic.today, const <DayStats>[], '2026-12-04').single, contains('还没有数据'));
  });

  testWidgets('和狗聊天：最初のあいさつ → 「今天过得怎么样？」を押すと犬が答える', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.pumpWidget(MaterialApp(
      home: DogChatPage(source: _Src(), dogName: '小白', clock: () => DateTime.utc(2026, 12, 4, 6)),
    ));
    await tester.pumpAndSettle();
    expect(find.text('和小白聊天'), findsOneWidget);
    expect(find.textContaining('我是小白'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('ask-today')));
    await tester.pumpAndSettle();
    expect(find.text('今天过得怎么样？'), findsNWidgets(2)); // 質問のボタンと、主人の吹き出し
    expect(find.textContaining('今天我运动了 50 分钟'), findsOneWidget);
  });
}
