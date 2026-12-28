"""Multimodal projection over collar.personal/1. Input records remain immutable."""

from engine import (
    Ledger,
    estimate,
    ts,
    span,
    check,
    unique,
    union,
    length,
    intersect,
    subtract,
    DAY,
    digest,
)
from datetime import datetime, date, timezone
from collections import defaultdict, Counter
import statistics as st, math
from copy import deepcopy
from zoneinfo import ZoneInfo

LABELS = ("still", "walk", "run", "lick", "shake", "scratch", "other")
BLOCKS = {
    "凌晨": range(6),
    "早晨": range(6, 9),
    "上午": range(9, 12),
    "下午": range(12, 17),
    "傍晚": range(17, 22),
    "晚间": range(22, 24),
    "夜间": [22, 23, *range(6)],
}
TITLES = {
    "M01": "疑似犬声（条）",
    "M03": "声音时长（秒）",
    "M02": "声音段数",
    "active": "活动（分钟）",
    "still": "静止（分钟）",
    "run": "跑动（分钟）",
    "longest": "最长连续静止（分钟）",
    "bouts": "活动段数",
    "switches": "动静转换次数",
    "intensity": "平均动态加速度（g）",
    "night": "夜间活动（分钟）",
    "restRate": "静止时声音（条/小时）",
    "moveRate": "活动时声音（条/小时）",
}
VERSION = "collar.multi/1"


def frames(rows, hz=100):
    """One device/session per stream. g and degrees/s. Discard incomplete two-second windows."""
    check(hz in (50, 100, 104), "RATE")
    groups = defaultdict(dict)
    for r in rows:
        key = (r["dog_id"], r["device_id"], r["boot"])
        t = ts(r["timestamp"]) + r.get("offset_s", 0)
        check(groups[key].setdefault(t, r) == r, "FRAME")
    for key, frameset in groups.items():
        buf = []
        for t, r in sorted(frameset.items()):
            if buf and abs(t - buf[-1][0] - 1 / hz) > 0.25 / hz:
                buf = []
            buf.append((t, r))
            if len(buf) == 2 * hz:
                a = [math.hypot(*f["acc"]) for _, f in buf]
                w = [math.hypot(*f["gyro"]) for _, f in buf]
                yield dict(
                    dog_id=key[0],
                    device_id=key[1],
                    boot=key[2],
                    timestamp=buf[0][0],
                    sampling_rate=hz,
                    acc=st.mean(a),
                    variance=st.pvariance(a),
                    intensity=st.pstdev(a),
                    gyro_change=st.mean(abs(x - y) for x, y in zip(w, w[1:])),
                )
                buf = []


def projection(data):
    d = deepcopy(data)
    rows = unique(d.get("motion", []), "id")
    d["activity"] = []
    d["motion"] = rows
    items = {("motion", r["id"]): r for r in rows}
    items.update({("audio", r["id"]): r for r in d["observations"]})
    live = {}
    for r in unique(d.get("edits", []), "revision_id"):
        ts(r["at"])
        if r["action"] == "undo":
            check(r["target"] in live, "UNDO")
            del live[r["target"]]
        else:
            live[r["revision_id"]] = r
    for r in live.values():
        e = items[r["sensor"], r["id"]]
        if r["action"] == "off":
            e["wear_status"] = "off"
        else:
            check(
                r["sensor"] == "motion"
                and r["action"] == "behavior"
                and r["value"] in LABELS,
                "ACTION",
            )
            e["label"] = r["value"]
            e["annotation_status"] = "owner"
    for e in rows:
        check(
            (d["profile"]["source"] == "simulation") == (e["source"] == "simulation"),
            "SOURCE_MIX",
        )
        check(
            e["label"] in LABELS and e["source"] in ["imu", "manual", "simulation"],
            "LABEL",
        )
        check(
            e.get("intensity", 0) >= 0
            and 0 <= e["confidence"] <= 1
            and e["sampling_rate"] > 0,
            "MOTION",
        )
        e["state"] = "unused"
        for k in ("start_timestamp", "end_timestamp"):
            e[k] = datetime.fromtimestamp(
                ts(e[k]) + e.get("offset_s", 0), timezone.utc
            ).isoformat()
        d["activity"].append(e)
    return Ledger(d)


def hours(l, h, tz):
    while l < h:
        t = datetime.fromtimestamp(l, tz)
        b = min(h, l + 3600 - t.minute * 60 - t.second - t.microsecond / 1e6)
        yield t.hour, l, b
        l = b


def day_view(book, day, cut=None):
    a = book.day(day, cut)
    l = a["start"]
    h = a["end"]
    q = a["quality"]
    windows = list(hours(l, h, book.tz))
    bins = [0] * 24
    active = [0] * 24
    flags = set()
    versions = set()
    segments = []
    bad = []
    for x, y, r in sorted(book.index[day][2], key=lambda v: v[:2]):
        x = max(x, l)
        y = min(y, h)
        if y <= x:
            continue
        versions.add(r["model_version"])
        if r.get("timezone", book.zone) != book.zone:
            flags.add("timezone")
        if abs(r.get("drift_s", 0)) > 2:
            flags.add("clock")
        if (
            r["wear_status"] != "worn"
            or r["quality_status"] != "valid"
            or r["label"] == "other"
        ):
            bad.append((x, y))
            flags.add("unknown" if r["wear_status"] == "worn" else r["wear_status"])
            continue
        if segments and x < segments[-1][1]:
            flags.add("overlap")
        segments.append((x, y, r))
    if len(versions) > 1:
        flags.add("version")
    if "overlap" in flags:
        segments = []
    segments = [(x, y, r) for s, e, r in segments for x, y in subtract([(s, e)], bad)]
    states = defaultdict(list)
    weighted = 0
    den = 0
    changes = 0
    prev = None
    for x, y, r in segments:
        label = r["label"]
        k = "still" if label == "still" else "active"
        states[k].append((x, y))
        if label == "run":
            states["run"].append((x, y))
        if prev and prev[0] == x and prev[1] != k:
            changes += 1
        prev = y, k
        if r.get("intensity") is not None:
            weighted += (y - x) * r["intensity"]
            den += y - x
        for i, s, e in hours(x, y, book.tz):
            bins[i] += e - s
            active[i] += (e - s) * (k == "active") / 60
    m = sum(bins) / 3600
    values = {k: a["metrics"].get(k) for k in ["M01", "M02", "M03"]}
    if m:
        values.update({k: length(states[k]) / 60 for k in ["active", "still", "run"]})
        values.update(
            longest=max([y - x for x, y in union(states["still"])] + [0]) / 60,
            bouts=len(union(states["active"])),
            switches=changes,
            intensity=weighted / den if den and abs(den - m * 3600) < 0.001 else None,
            night=(
                sum(active[i] for i in BLOCKS["夜间"])
                if sum(bins[i] for i in BLOCKS["夜间"])
                else None
            ),
        )
    profile = [
        dict(
            hour=i,
            motion_s=bins[i],
            audio_s=q["hour_seconds"][i],
            active_min=active[i] if bins[i] else None,
            count=a["hourly"][i],
        )
        for i in range(24)
    ]
    cond = {}
    if not flags and not q["flags"] and m and q["hours"]:
        moving = union(states["active"])
        states["before"] = intersect(
            states["still"], union([(x - 3600, x) for x, y in moving])
        )
        states["after"] = intersect(
            states["still"], union([(y, y + 3600) for x, y in moving])
        )
        onsets = [ts(r["start_timestamp"]) for r in a["timeline"] if r["included"]]
        for state, intervals in states.items():
            joint = intersect(union(intervals), q["valid"])
            for block, ranges in [
                ("all", joint),
                (
                    "night",
                    intersect(
                        joint, [(x, y) for i, x, y in windows if i in BLOCKS["夜间"]]
                    ),
                ),
            ]:
                exposure = length(ranges) / 3600
                if not exposure:
                    continue
                n = sum(any(x <= t < y for x, y in ranges) for t in onsets)
                cond[state + "_" + block] = dict(
                    hours=exposure, count=n, rate=n / exposure
                )
                if state in ("active", "still") and block == "all":
                    values["moveRate" if state == "active" else "restRate"] = (
                        n / exposure
                    )
    coverage = dict(
        audio=dict(
            hours=q["hours"],
            flags=q["flags"],
            versions=q["versions"],
            bins=q["hour_seconds"],
            gaps=q["gaps"],
        ),
        motion=dict(
            hours=m,
            flags=sorted(flags),
            versions=sorted(versions),
            bins=bins,
            gaps=subtract([(l, h)], [(x, y) for x, y, r in segments]),
        ),
    )
    return dict(
        zone=book.zone,
        date=str(day),
        values=values,
        coverage=coverage,
        profile=profile,
        conditional=cond,
        events=a["timeline"],
        motion=[dict(r, start=x, end=y) for x, y, r in segments],
        observations=[v["id"] for x, y, v in book.index[day][0] if x < h],
        acoustics=a["metrics"],
    )


def sensors(k):
    return (
        ["audio", "motion"]
        if k.endswith("Rate")
        else ["audio"] if k.startswith("M") else ["motion"]
    )


def reason(view, k, ref):
    for s in sensors(k):
        q = view["coverage"][s]
        base = ref["coverage"][s]
        if q["flags"]:
            return ",".join(q["flags"])
        if not q["hours"]:
            return "missing"
        if q["versions"] != base["versions"]:
            return "version"
        if (
            q["hours"] < 4
            or sum(abs(a - b) for a, b in zip(q["bins"], base["bins"])) > 60
        ):
            return "coverage"
        if k == "night" and sum(q["bins"][i] for i in BLOCKS["夜间"]) < 7 * 3600:
            return "night"
    if view["values"].get(k) is None:
        return "missing"
    if (
        k.endswith("Rate")
        and view["conditional"]["still_all" if k == "restRate" else "active_all"][
            "hours"
        ]
        < 1
    ):
        return "coverage"
    return ""


def section(k, days):
    now = days[-1]
    value = now["values"].get(k)
    why = reason(now, k, now)
    recent = days[-29:-1]
    history = [a for a in recent if not reason(a, k, now)]
    vals = [a["values"][k] for a in history]
    n = len(vals)
    duration = lambda a: min(a["coverage"][s]["hours"] for s in sensors(k))
    exposure = sum(map(duration, history))
    stats = (
        estimate(vals, count=k in ["M01", "M02", "bouts", "switches"]) if vals else {}
    )
    center = stats.get("center")
    se = stats.get("variation", 0) / math.sqrt(max(n, 1))
    if k.endswith("Rate") and n:
        condition = "still_all" if k == "restRate" else "active_all"
        observations = sum(x["conditional"][condition]["count"] for x in history)
        se = max(se, (center or 0) / math.sqrt(max(1, observations)))
    level = 0 if value is None else 1 if n < 3 else 2
    if why and why != "missing":
        level = 5
    elif (
        value is not None
        and n >= 14
        and exposure >= 168
        and history[-1] in recent[-7:]
        and center
        and se <= 0.15 * center
        and (k != "M01" or sum(vals) >= 100)
    ):
        level = 4 if n >= 28 and se <= 0.1 * center else 3
    if not why and level < 3:
        why = (
            "version"
            if any(
                a["coverage"][s]["versions"]
                and a["coverage"][s]["versions"] != now["coverage"][s]["versions"]
                for a in recent
                for s in sensors(k)
            )
            else "learning"
        )
        if why == "version":
            level = 5
    compare = level in [3, 4]
    delta = value - center if compare else None
    ids = []
    if "audio" in sensors(k):
        ids.extend(
            ["audio:" + i for i in now["observations"]]
            + ["event:" + e["event_id"] for e in now["events"] if e["included"]]
        )
    if "motion" in sensors(k):
        ids.extend("motion:" + r["id"] for r in now["motion"])
    text = TITLES[k] + (" 暂无有效观测" if value is None else f" {value:.2f}")
    if compare:
        text += f"，较同期均值 {delta:+.2f}"
    elif value is not None:
        text += "，" + ("历史积累中" if why == "learning" else "暂缓比较")
    return dict(
        metric_id=k,
        title=TITLES[k],
        current_value=value,
        baseline_value=center if n >= 3 else None,
        reference_interval=stats.get("reference") if n >= 3 else None,
        observed_duration=(
            now["conditional"]
            .get("still_all" if k == "restRate" else "active_all", {})
            .get("hours", 0)
            if k.endswith("Rate")
            else duration(now)
        ),
        state_history_hours=(
            sum(
                x["conditional"]["still_all" if k == "restRate" else "active_all"][
                    "hours"
                ]
                for x in history
            )
            if k.endswith("Rate")
            else None
        ),
        comparison_period=[a["date"] for a in history],
        comparison_status=level,
        quality_status=why or "ok",
        evidence_ids=ids,
        algorithm_version=VERSION,
        delta=delta,
        relative=delta / center if compare else None,
        days=n,
        history_hours=exposure,
        text=text,
        priority=abs(delta) / max(stats["variation"], 0.05 * center) if compare else 0,
    )


def sparse(days):
    valid = [x for x in days[-31:-1] if not reason(x, "M01", days[-1])]
    n = len(valid)
    h = sum(d["coverage"]["audio"]["hours"] for d in valid)
    if not n:
        return None
    c = sum(x["values"]["M01"] for x in valid)

    def invert(k, target):
        # invert lower-tail Poisson CDF using log-sum-exp
        a = 0
        b = k + 20 * math.sqrt(k + 1) + 30
        logs = [math.lgamma(i + 1) for i in range(k + 1)]
        for _ in range(46):
            v = (a + b) / 2
            if (
                sum(math.exp(i * math.log(v) - v - f) for i, f in enumerate(logs))
                > target
            ):
                a = v
            else:
                b = v
        return b / h

    return dict(
        days=n,
        hours=h,
        count=c,
        positive_days=sum(x["values"]["M01"] > 0 for x in valid),
        rate=c / h,
        interval95_per_h=(
            [invert(c - 1, 0.975) if c else 0, invert(c, 0.025)] if c <= 100 else None
        ),
        zero_upper95_per_h=-math.log(0.05) / h if not c else None,
        empty_day_hours=sum(
            x["coverage"]["audio"]["hours"] for x in valid if x["values"]["M01"] == 0
        ),
    )


def attribution(days):
    now = days[-1]
    states = ["still_all", "active_all"]

    def complete(x):
        return (
            all(
                s in x["conditional"] and x["conditional"][s]["hours"] >= 1
                for s in states
            )
            and not reason(x, "moveRate", now)
            and abs(
                sum(x["conditional"][s]["hours"] for s in states)
                - x["coverage"]["audio"]["hours"]
            )
            < 1e-5
        )

    past = [x for x in days[-31:-1] if complete(x)]
    if (
        not complete(now)
        or len(past) < 14
        or sum(x["values"]["M01"] for x in past) < 100
    ):
        return None

    def summarize(rows):
        h = [sum(x["conditional"][s]["hours"] for x in rows) for s in states]
        rates = [
            sum(x["conditional"][s]["count"] for x in rows) / t
            for s, t in zip(states, h)
        ]
        return sum(h) / len(rows), [t / sum(h) for t in h], rates

    t, p, r = summarize(past)
    u, q, s = summarize([now])
    dot = lambda a, b: sum(x * y for x, y in zip(a, b))
    base = dot(p, r)
    std = dot(p, s)
    raw = dot(q, s)
    return dict(
        history_days=len(past),
        historical_rate=base,
        standard_rate=std,
        raw_rate=raw,
        exposure=(u - t) * base,
        within=u * (std - base),
        composition=u * (raw - std),
        delta=u * raw - t * base,
    )


def trend(days, k, n, mode):
    now = days[-1]
    prev = days[-2 * n : -n] if mode == "prior" else days[:-n]
    a = [x for x in days[-n:] if not reason(x, k, now)]
    b = [x for x in prev if not reason(x, k, now)]
    mean = lambda rows: st.mean(x["values"][k] for x in rows) if rows else None
    ok = (
        len(a) >= math.ceil(n * 0.85)
        and len(b) >= (14 if mode != "prior" else math.ceil(n * 0.85))
        and not reason(now, k, now)
    )
    weekday = lambda x: date.fromisoformat(x["date"]).weekday()
    ref = mean(b)
    if mode == "weekday":
        matches = [mean([y for y in b if weekday(y) == weekday(x)]) for x in a]
        ok = ok and None not in matches
        ref = st.mean(matches) if ok else None
    return dict(
        current=mean(a),
        previous=ref if ok else None,
        valid=len(a),
        reference_days=len(b),
        excluded=[x["date"] for x in days[-n:] if x not in a],
        series=[dict(date=x["date"], value=x["values"][k]) for x in a],
    )


def report(d, when=None):
    book = projection(d)
    end = date.fromisoformat(when or d["date"])
    cut = datetime.fromtimestamp(ts(d["as_of"]), book.tz) if d.get("as_of") else None
    if cut and cut.date() != end:
        check(end < cut.date(), "FUTURE")
        cut = None
    days = [
        day_view(book, end - i * DAY, cut.time() if cut else None)
        for i in range(89, -1, -1)
    ]
    now = days[-1]
    items = [section(k, days) for k in TITLES]
    blocks = {}
    for name, indices in {**BLOCKS, **d["profile"].get("blocks", {})}.items():
        check(
            indices
            and len(set(indices)) == len(indices)
            and all(0 <= i < 24 for i in indices),
            "BLOCK",
        )
        blocks[name] = {}
        for sensor, key in [("motion", "active_min"), ("audio", "count")]:

            def total(x):
                q = x["coverage"][sensor]
                if (
                    q["flags"]
                    or q["versions"] != now["coverage"][sensor]["versions"]
                    or any(q["bins"][i] != 3600 for i in indices)
                ):
                    return None
                return sum(x["profile"][i][key] for i in indices)

            history = [v for x in days[-31:-1] if (v := total(x)) is not None]
            eligible = (
                len(history) >= 14
                and total(now) is not None
                and sum(history) > 0
                and st.stdev(history) / math.sqrt(len(history))
                <= 0.15 * st.mean(history)
                and (sensor != "audio" or sum(history) >= 100)
            )
            blocks[name][sensor] = dict(
                value=total(now),
                days=len(history),
                mean=st.mean(history) if eligible else None,
            )
    result = dict(
        schema=VERSION,
        dog_id=book.dog,
        timezone=book.zone,
        source=d["profile"]["source"],
        daily=now,
        sections=items,
        blocks=blocks,
        sparse=sparse(days),
        attribution=attribution(days),
        changes=[],
        revisions=d.get("corrections", []) + d.get("edits", []),
    )
    for name, n, mode in [
        ("weekly", 7, "prior"),
        ("monthly", 30, "prior"),
        ("long", 7, "long"),
        ("weekday", 7, "weekday"),
    ]:
        result[name] = {
            k: trend(days, k, n, mode) for k in ["M01", "active", "still", "night"]
        }
    result["time_mix"] = time_mix(days)
    for item in items:
        key = item["metric_id"]
        segment = days[-7:]
        reference = [x["values"][key] for x in days[-37:-7] if not reason(x, key, now)]
        item["recent_mean"] = None
        item["anchor"] = None
        item["consecutive_above"] = None
        if (
            item["comparison_status"] in (3, 4)
            and len(reference) >= 14
            and all(not reason(x, key, now) for x in segment)
        ):
            item["anchor"] = st.mean(reference)
            item["recent_mean"] = st.mean(x["values"][key] for x in segment)
            streak = 0
            for x in reversed(segment):
                if x["values"][key] <= item["anchor"]:
                    break
                streak += 1
            item["consecutive_above"] = streak
    for period in ("weekly", "monthly", "long", "weekday"):
        for key, series in result[period].items():
            if items[list(TITLES).index(key)]["comparison_status"] not in (3, 4):
                series["previous"] = None
    result["changes"] = ranking(items, now["acoustics"].get("M14", 0))
    result["revision"] = digest(result)
    return result


def time_mix(days):
    """Sequential decomposition of common support. Clock blocks first, then activity."""

    def cells(x):
        if any(q["flags"] for q in x["coverage"].values()):
            return {}
        if any(
            x["coverage"][s]["versions"] != days[-1]["coverage"][s]["versions"]
            for s in ("audio", "motion")
        ):
            return {}
        if not x["motion"] or x["coverage"]["audio"]["gaps"]:
            return {}
        times = [ts(e["start_timestamp"]) for e in x["events"] if e["included"]]
        out = defaultdict(lambda: [0, 0])
        for r in x["motion"]:
            for hour, a, b in hours(r["start"], r["end"], ZoneInfo(x["zone"])):
                k = (hour // 6, "still" if r["label"] == "still" else "active")
                out[k][0] += (b - a) / 3600
                out[k][1] += sum(a <= t < b for t in times)
        return out

    now = cells(days[-1])
    if not now:
        return None
    history = [v for x in days[-31:-1] if (v := cells(x)) and set(v) == set(now)]
    if len(history) < 14 or sum(v[1] for x in history for v in x.values()) < 100:
        return None
    base = {k: [st.mean(v[k][i] for v in history) for i in (0, 1)] for k in now}

    def total(v, i, block=None):
        return sum(x[i] for k, x in v.items() if block is None or k[0] == block)

    h = total(base, 0)
    u = total(now, 0)
    count = total(base, 1)
    hours_only = count * u / h
    time_only = sum(
        total(now, 0, b) * total(base, 1, b) / total(base, 0, b)
        for b in sorted({k[0] for k in now})
    )
    both = sum(now[k][0] * base[k][1] / base[k][0] for k in now)
    adjusted = sum(base[k][0] * now[k][1] / now[k][0] for k in now)
    return dict(
        history_days=len(history),
        exposure=hours_only - count,
        time=time_only - hours_only,
        activity=both - time_only,
        within=total(now, 1) - both,
        delta=total(now, 1) - count,
        standardized=adjusted,
        environment=None,
        version=None,
        residual=days[-1]["values"]["M01"] - total(now, 1),
    )


def ranking(items, confirmed, budget=3):
    """Keep one related finding per group. No alert is emitted."""
    selected = []
    groups = set()

    def score(x):
        return (
            min(10, x["priority"])
            + min(1, abs(x["relative"] or 0))
            + 0.1 * (x["consecutive_above"] or 0)
            + 0.2 * ("audio" in sensors(x["metric_id"]) and confirmed > 0)
        )

    for x in sorted(items, key=score, reverse=True):
        k = x["metric_id"]
        group = (
            "time"
            if k in ("active", "still", "longest", "run")
            else "audio" if k.startswith("M") else "state" if k.endswith("Rate") else k
        )
        if group in groups or not x["evidence_ids"] or not x["priority"]:
            continue
        groups.add(group)
        selected.append(k)
        if len(selected) == budget:
            break
    return selected


def minute_profile(data, when):
    """On-demand minute data with explicit sensor exposure and UTC offsets."""
    book = projection(data)
    day = date.fromisoformat(when)
    cut = (
        datetime.fromtimestamp(ts(data["as_of"]), book.tz)
        if data.get("as_of")
        else None
    )
    if cut:
        check(day <= cut.date(), "FUTURE")
    view = day_view(book, day, cut.time() if cut and day == cut.date() else None)
    l = book.mid(day)
    end = cut.timestamp() if cut and day == cut.date() else book.mid(day + DAY)
    occupied = union(
        [(r["start"], r["end"]) for r in view["motion"] if r["label"] != "still"]
    )
    counts = Counter(
        int((ts(r["start_timestamp"]) - l) // 60)
        for r in view["events"]
        if r["included"]
    )
    bins = []
    for i in range(math.ceil((end - l) / 60)):
        w = [(l + i * 60, min(end, l + (i + 1) * 60))]
        a, m = [
            length(subtract(w, view["coverage"][s]["gaps"]))
            for s in ("audio", "motion")
        ]
        bins.append(
            dict(
                timestamp=datetime.fromtimestamp(w[0][0], book.tz).isoformat(),
                audio_s=a,
                motion_s=m,
                active_s=length(intersect(w, occupied)) if m else None,
                count=counts[i] if a else None,
            )
        )
    return dict(date=when, minutes=bins)
