/// T48（12-02 会議・先生「検出は土台、価値はその先」）：和狗聊天の犬の返事。
///
/// 1 日の数字（運動・睡眠・挠痒痒・散歩・叫）を **自分の普段と比べて**、犬の一人称の決まりの文にする（AI は使わない、
/// 数字を間違えない）。普段＝今日より前の 14 日のうち、使える日の中央値（3 日以上ないと比べない）。
/// しきい値（±15% で「少し」、±40% で「とても」）は仮。診断はしない。
library;

import 'daily_summary.dart';
import 'home_snapshot.dart' show todayKey;
import 'walk.dart';

/// 1 日分の数字（なければ null）。
class DayStats {
  const DayStats({
    required this.date,
    this.activeMin,
    this.sleepMin,
    this.itchCount,
    this.walkMin,
    this.walkKm,
    this.walkCount = 0,
    this.barkCount,
  });

  final String date; // YYYY-MM-DD
  final double? activeMin;
  final double? sleepMin;
  final double? itchCount;
  final double? walkMin;
  final double? walkKm;
  final int walkCount;
  final double? barkCount;

  bool get hasCollar => activeMin != null || sleepMin != null || itchCount != null;
  bool get hasAny => hasCollar || walkCount > 0 || barkCount != null;
}

/// 1 日まとめ（首輪）と散歩記録（スマホ）→ 日ごとの数字（古い順）。
List<DayStats> dayStatsFrom(SummaryBundle? b, List<WalkRecord> walks) {
  final Map<String, HistoryDay> hist = <String, HistoryDay>{
    for (final HistoryDay h in b?.history ?? const <HistoryDay>[])
      if (h.validDay) h.date: h,
  };
  final Map<String, ({double min, double km, int n})> w = <String, ({double min, double km, int n})>{};
  for (final WalkRecord r in walks) {
    final String d = todayKey(r.start);
    final ({double min, double km, int n}) o = w[d] ?? (min: 0, km: 0, n: 0);
    w[d] = (min: o.min + r.stats.durationS / 60, km: o.km + r.stats.distanceM / 1000, n: o.n + 1);
  }
  final Set<String> dates = <String>{...hist.keys, ...w.keys, ...?b?.raw.keys};
  final List<String> sorted = dates.toList()..sort();
  return <DayStats>[
    for (final String d in sorted)
      DayStats(
        date: d,
        activeMin: hist[d]?.activeMin,
        sleepMin: hist[d]?.sleepMin,
        itchCount: hist[d]?.itchCount,
        walkMin: w[d]?.min,
        walkKm: w[d]?.km,
        walkCount: w[d]?.n ?? 0,
        barkCount: b?.raw[d]?['sound_bark'],
      ),
  ];
}

enum Change { muchMore, more, same, less, muchLess }

const double smallChange = 0.15; // 仮
const double bigChange = 0.40; // 仮
const int baselineMinDays = 3;
const int baselineDays = 14;

Change? compareTo(double? now, double? base) {
  if (now == null || base == null || base <= 0) return null;
  final double r = now / base - 1;
  if (r >= bigChange) return Change.muchMore;
  if (r >= smallChange) return Change.more;
  if (r <= -bigChange) return Change.muchLess;
  if (r <= -smallChange) return Change.less;
  return Change.same;
}

double? _median(List<double> v) {
  if (v.isEmpty) return null;
  final List<double> s = List<double>.of(v)..sort();
  final int m = s.length ~/ 2;
  return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
}

/// 普段（[today] より前の 14 日の中央値）と、比べるのに足りない日数。
({double? value, int need}) baseline(List<DayStats> days, String today, double? Function(DayStats) f) {
  final List<double> v = <double>[
    for (final DayStats d in days.reversed)
      if (d.date.compareTo(today) < 0) ?f(d),
  ].take(baselineDays).toList();
  if (v.length < baselineMinDays) return (value: null, need: baselineMinDays - v.length);
  return (value: _median(v), need: 0);
}

double? _mean(Iterable<double?> v) {
  final List<double> x = <double>[for (final double? a in v) ?a];
  return x.isEmpty ? null : x.reduce((double a, double b) => a + b) / x.length;
}

enum TalkTopic { today, yesterday, week, sleep, exercise, walk }

const Map<TalkTopic, String> talkQuestions = <TalkTopic, String>{
  TalkTopic.today: '今天过得怎么样？',
  TalkTopic.yesterday: '和昨天比呢？',
  TalkTopic.week: '这一周怎么样？',
  TalkTopic.sleep: '睡得好吗？',
  TalkTopic.exercise: '运动够吗？',
  TalkTopic.walk: '散步开心吗？',
};

String _min(double m) => m >= 60 ? '${m ~/ 60} 小时 ${(m % 60).round()} 分钟' : '${m.round()} 分钟';
String _km(double k) => k < 1 ? '${(k * 1000).round()} 米' : '${k.toStringAsFixed(1)} 公里';

/// 同じ日・同じ話題なら同じ言い方（毎日少し変わる）。
String _pick(List<String> v, String seed) => v[seed.codeUnits.fold<int>(7, (int a, int c) => (a * 31 + c) & 0x7fffffff) % v.length];

/// 普段と比べた言い方。[good]：多いほうが良いもの（運動・散歩・睡眠）か。
String _cmpText(Change? c, int need, String seed, {bool good = true}) {
  switch (c) {
    case null:
      return need > 0 ? '（再过 $need 天就能和平时比了）' : '';
    case Change.muchMore:
      return good ? _pick(<String>['比平时多很多，好开心！', '比平时多好多呢！'], seed) : '比平时多很多，主人帮我看看吧。';
    case Change.more:
      return _pick(<String>['比平时多一点。', '比平时稍微多一些。'], seed);
    case Change.same:
      return _pick(<String>['和平时差不多。', '跟平常一样哦。'], seed);
    case Change.less:
      return _pick(<String>['比平时少一点。', '比平时稍微少一些。'], seed);
    case Change.muchLess:
      return good ? _pick(<String>['比平时少很多，主人多陪陪我好吗？', '比平时少好多，我是不是有点累了？'], seed) : '比平时少很多。';
  }
}

String _line(String what, double? now, List<DayStats> days, String today, double? Function(DayStats) f,
    {required String Function(double) fmt, bool good = true}) {
  if (now == null) return '';
  final ({double? value, int need}) b = baseline(days, today, f);
  final String c = _cmpText(compareTo(now, b.value), b.need, '$today$what', good: good);
  return c.isEmpty ? '$what${fmt(now)}。' : (c.startsWith('（') ? '$what${fmt(now)}$c' : '$what${fmt(now)}，$c');
}

/// 犬の返事（1〜4 つの吹き出し）。[days] は古い順、[today] は YYYY-MM-DD。
List<String> dogReply(TalkTopic topic, List<DayStats> days, String today) {
  final DayStats? t = days.where((DayStats d) => d.date == today).firstOrNull;
  final DayStats? y = days.where((DayStats d) => d.date.compareTo(today) < 0).lastOrNull;
  final List<String> out = <String>[];
  void add(String s) {
    if (s.isNotEmpty) out.add(s);
  }

  switch (topic) {
    case TalkTopic.today:
      if (t == null || !t.hasAny) {
        return <String>['今天我还没有数据呢。戴上项圈、或者一起去散步，我就能告诉你我过得怎么样～'];
      }
      add(_line('今天我运动了 ', t.activeMin, days, today, (DayStats d) => d.activeMin, fmt: _min));
      add(_line('昨晚我睡了 ', t.sleepMin, days, today, (DayStats d) => d.sleepMin, fmt: _min));
      if (t.walkCount > 0) {
        add('今天和主人散步了 ${t.walkCount} 次，一共 ${_km(t.walkKm ?? 0)}，好开心！');
        add(_line('散步的时间是 ', t.walkMin, days, today, (DayStats d) => d.walkMin, fmt: _min));
      }
      if ((t.itchCount ?? 0) > 0) {
        add(_line('今天挠痒痒 ', t.itchCount, days, today, (DayStats d) => d.itchCount,
            fmt: (double v) => '${v.round()} 次', good: false));
      }
      if ((t.barkCount ?? 0) > 0) {
        add(_line('今天我叫了 ', t.barkCount, days, today, (DayStats d) => d.barkCount,
            fmt: (double v) => '${v.round()} 次', good: false));
      }
      if (out.isEmpty) out.add('今天还在收集我的数据，晚一点再问我吧～');
      return out;

    case TalkTopic.yesterday:
      if (t == null || y == null) return <String>['还没有昨天的数据，明天就能比较了～'];
      String diff(String what, double? a, double? b, String Function(double) fmt) {
        if (a == null || b == null) return '';
        final double d = a - b;
        final String how = d.abs() < 1 ? '差不多' : (d > 0 ? '多了 ${fmt(d)}' : '少了 ${fmt(-d)}');
        return '$what：今天 ${fmt(a)}，${y.date.substring(5)} ${fmt(b)}，$how。';
      }
      add(diff('运动', t.activeMin, y.activeMin, _min));
      add(diff('睡觉', t.sleepMin, y.sleepMin, _min));
      if (t.walkCount > 0 || y.walkCount > 0) add(diff('散步', t.walkMin ?? 0, y.walkMin ?? 0, _min));
      add(diff('挠痒痒', t.itchCount, y.itchCount, (double v) => '${v.round()} 次'));
      if (out.isEmpty) out.add('今天和昨天能比的数据还不够呢～');
      return out;

    case TalkTopic.week:
      final List<DayStats> thisWeek = days.where((DayStats d) => d.date.compareTo(today) <= 0).toList().reversed.take(7).toList();
      final List<DayStats> lastWeek =
          days.where((DayStats d) => d.date.compareTo(today) <= 0).toList().reversed.skip(7).take(7).toList();
      if (thisWeek.where((DayStats d) => d.hasAny).length < 2) return <String>['这一周的数据还不多，再过几天告诉你～'];
      String wk(String what, double? Function(DayStats) f, {bool good = true}) {
        final double? a = _mean(thisWeek.map(f)), b = _mean(lastWeek.map(f));
        if (a == null) return '';
        final String c = b == null ? '' : _cmpText(compareTo(a, b), 0, '${today}w$what', good: good).replaceAll('平时', '上周');
        return '这一周我平均每天$what ${_min(a)}${c.isEmpty ? '。' : '，$c'}';
      }
      add(wk('运动', (DayStats d) => d.activeMin));
      add(wk('睡觉', (DayStats d) => d.sleepMin));
      final int walksNow = thisWeek.fold<int>(0, (int s, DayStats d) => s + d.walkCount);
      final int walksBefore = lastWeek.fold<int>(0, (int s, DayStats d) => s + d.walkCount);
      if (walksNow > 0 || walksBefore > 0) {
        add('这一周一起散步了 $walksNow 次${lastWeek.isEmpty ? '' : '（上周 $walksBefore 次）'}。'
            '${walksNow >= walksBefore ? '谢谢主人陪我！' : '想多出去走走～'}');
      }
      if (out.isEmpty) out.add('这一周的数据还不够比较呢～');
      return out;

    case TalkTopic.sleep:
      if (t?.sleepMin == null) return <String>['昨晚的睡眠还没有数据（要戴着项圈睡觉才知道哦）。'];
      add(_line('昨晚我睡了 ', t!.sleepMin, days, today, (DayStats d) => d.sleepMin, fmt: _min));
      final double? avg = _mean(days.reversed.take(7).map((DayStats d) => d.sleepMin));
      if (avg != null) add('最近 7 天平均每天睡 ${_min(avg)}。');
      return out;

    case TalkTopic.exercise:
      if (t?.activeMin == null) return <String>['今天的运动还没有数据（戴上项圈就知道了）。'];
      add(_line('今天我运动了 ', t!.activeMin, days, today, (DayStats d) => d.activeMin, fmt: _min));
      final double? avg = _mean(days.reversed.take(7).map((DayStats d) => d.activeMin));
      if (avg != null) add('最近 7 天平均每天运动 ${_min(avg)}。');
      return out;

    case TalkTopic.walk:
      if (t == null || t.walkCount == 0) {
        final DayStats? last = days.where((DayStats d) => d.walkCount > 0).lastOrNull;
        return <String>[
          last == null ? '我们还没有一起散步的记录呢，去安全页按「开始散步」吧！' : '今天还没散步哦。上次是 ${last.date.substring(5)}，走了 ${_km(last.walkKm ?? 0)}。想出去玩～',
        ];
      }
      add('今天散步了 ${t.walkCount} 次，一共 ${_km(t.walkKm ?? 0)}，${_min(t.walkMin ?? 0)}。好开心！');
      add(_line('散步的时间是 ', t.walkMin, days, today, (DayStats d) => d.walkMin, fmt: _min));
      return out;
  }
}
