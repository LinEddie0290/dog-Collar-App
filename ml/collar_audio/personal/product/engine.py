"""Deterministic event ledger projection. All instants require UTC offsets."""

import json, math, statistics as st, hashlib
from collections import defaultdict
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo


def ts(x):
    t = datetime.fromisoformat(x.replace("Z", "+00:00"))
    if t.tzinfo is None:
        raise ValueError("missing timezone")
    return t.timestamp()


def span(r):
    s = ts(r["start_timestamp"])
    e = ts(r["end_timestamp"])
    if e <= s:
        raise ValueError("bad interval")
    return s, e


def unique(rows, key):
    seen = {}
    for r in rows:
        if seen.setdefault(r[key], r) != r:
            raise ValueError("conflicting ID")
    return list(seen.values())


def union(a, gap=0):
    u = []
    for s, e in sorted(a):
        if u and (s <= u[-1][1] or s - u[-1][1] < gap):
            u[-1][1] = max(u[-1][1], e)
        else:
            u.append([s, e])
    return u


def length(a):
    return sum(e - s for s, e in a)


VERSION = "collar.personal/1"
DAY = timedelta(days=1)


def encode(x):
    return json.dumps(
        x, ensure_ascii=False, allow_nan=False, sort_keys=True, separators=(",", ":")
    )


def digest(x):
    return hashlib.sha256(encode(x).encode()).hexdigest()


def check(f, msg):
    if not f:
        raise ValueError(msg)


def project(d):
    records = {
        e["event_id"]: dict(e, status="model") for e in unique(d["events"], "event_id")
    }
    corrections = unique(d.get("corrections", []), "revision_id")
    undone = set()
    live = {}
    for r in corrections:
        e = records[r["event_id"]]
        check(
            e["model_version"] == r["model_version"]
            and r["role"] in ["owner", "reviewer"],
            "LINEAGE",
        )
        ts(r["at"])
        if r["action"] == "undo":
            prev = live.get(r["target"])
            check(
                prev
                and prev["role"] == r["role"]
                and prev["event_id"] == r["event_id"]
                and r["target"] not in undone,
                "UNDO",
            )
            undone.add(r["target"])
        else:
            live[r["revision_id"]] = r
    for key, r in live.items():
        if key in undone:
            continue
        e = records[r["event_id"]]
        if e.get("review_status") == "reviewer" and r["role"] != "reviewer":
            continue
        a = r["action"]
        if a == "bounds":
            span(r)
            for k in ("start_timestamp", "end_timestamp"):
                e[k] = r[k]
        elif a == "category":
            e["event_type"] = r["value"]
        elif a in ("confirm", "background", "other_dog", "uncertain"):
            e["status"] = a
        else:
            raise ValueError("ACTION")
        e["review_status"] = r["role"]
    return records.values()


def intersect(a, b):
    return union(
        [(max(s, x), min(e, y)) for s, e in a for x, y in b if max(s, x) < min(e, y)]
    )


def subtract(a, b):
    for x, y in union(b):
        a = [
            piece
            for s, e in a
            for piece in [(s, min(e, x)), (max(s, y), e)]
            if piece[0] < piece[1]
        ]
    return [list(w) for w in a]


def buckets(intervals, l, step):
    return {
        j
        for s, e in intervals
        for j in range(int((s - l) // step), math.ceil((e - l) / step))
    }


def metrics(iv, windows, l):
    starts = [a for a, b in iv if any(s <= a < e for s, e in windows)]
    clipped = intersect(iv, windows)
    bouts = [z for w in windows for z in union(intersect(clipped, [w]), 3)]
    seconds = length(clipped)
    hours = length(windows) / 3600
    if not hours:
        return {}, []
    dur = [e - s for s, e in bouts]
    return (
        dict(
            M01=len(starts),
            M02=len(bouts),
            M03=seconds,
            M04=max(dur, default=0),
            M05=st.mean(dur) if dur else None,
            M06=len(starts) / hours,
            M07=seconds / hours,
            M08=len(buckets(clipped, l, 60)),
            M09=len(buckets(clipped, l, 900)) / len(buckets(windows, l, 900)),
            M10=sum(sum(s <= v < e for v in starts) > 1 for s, e in bouts),
            M15=hours,
        ),
        bouts,
    )


class ExposureCalculator:
    @staticmethod
    def compute(rows, l, h, zone):
        sources = defaultdict(list)
        bad = defaultdict(list)
        flags = set()
        states = set()
        versions = set()
        for r in rows:
            a, b = span(r)
            if a >= h or b <= l:
                continue
            k = r["device_id"]
            state = r["state"]
            w = (max(l, a), min(h, b))
            states.add(state)
            if r["wear_status"] != "worn" or state != "valid":
                flags.add(state if state != "valid" else r["wear_status"])
                bad[k].append(w)
                continue
            sources[k].append(w)
            versions.add(r["model_version"])
            if r.get("timezone", zone) != zone:
                flags.add("timezone")
            if (
                r.get("background_quality") != "normal"
                or abs(r.get("noise_delta_db", 0)) > 6
            ):
                flags.add("environment")
            if abs(r.get("gain_delta_db", 0)) > 6:
                flags.add("gain")
            if abs(r.get("drift_s", 0)) > 2:
                flags.add("clock")
        valid = {k: subtract(union(v), bad[k]) for k, v in sources.items()}
        if len(versions) > 1:
            flags.add("version")
        if any(
            intersect(v, u)
            for k, v in valid.items()
            for j, u in valid.items()
            if j != k
        ):
            flags.add("overlap")
        iv = union([w for v in valid.values() for w in v])
        return dict(
            hours=length(iv) / 3600,
            fraction=length(iv) / (h - l),
            flags=sorted(flags),
            states=sorted(states),
            versions=sorted(versions),
            valid=iv,
            devices=valid,
            gaps=subtract([(l, h)], iv),
        )


class ComparablePeriodSelector:
    @staticmethod
    def periods(hours, custom=None):
        periods = {
            "夜间": list(range(6)) + [22, 23],
            "上午": list(range(6, 12)),
            "下午": list(range(12, 18)),
            "晚间": list(range(18, 22)),
        }
        for key, slots in (custom or {}).items():
            check(
                key not in periods
                and not key.startswith("rolling_")
                and len(set(slots)) == len(slots)
                and all(type(i) == int and 0 <= i < 24 for i in slots),
                "PERIOD",
            )
            periods[key] = slots
        periods.update(
            {f"rolling_{i}": list(range(i - 2, i + 1)) for i in range(2, 24)}
        )
        return {
            k: (
                sum(hours[i] for i in v)
                if v and all(hours[i] != None for i in v)
                else None
            )
            for k, v in periods.items()
        }


class Ledger:
    def __init__(self, d):
        check(d["schema_version"] == VERSION, "VERSION")
        self.data = d
        self.zone = d["profile"]["timezone"]
        self.tz = ZoneInfo(self.zone)
        self.dog = d["profile"]["dog_id"]
        self.index = defaultdict(lambda: [[], [], []])
        for i, rows in enumerate(
            [unique(d["observations"], "id"), project(d), d.get("activity", [])]
        ):
            for r in rows:
                check(r["dog_id"] == self.dog, "DOG")
                a, b = span(r)
                if i == 1:
                    check(0 <= r["confidence"] <= 1, "CONFIDENCE")
                if i == 2:
                    check(r["source"] in ["imu", "manual", "simulation"], "SOURCE")
                day = datetime.fromtimestamp(a, self.tz).date()
                while self.mid(day) < b:
                    self.index[day][i].append((a, b, r))
                    day += DAY

    def mid(self, day):
        return datetime.combine(day, datetime.min.time(), self.tz).timestamp()

    def day(self, day, cut=None):
        l = self.mid(day)
        end = self.mid(day + DAY)
        h = end if cut is None else datetime.combine(day, cut, self.tz).timestamp()
        check(l < h <= end, "CUTOFF")
        sessions, events, act = self.index.get(day, ([], [], []))
        q = ExposureCalculator.compute([r for _, _, r in sessions], l, h, self.zone)
        iv = q["valid"]
        timeline = []
        targets = []
        flags = set(q["flags"])
        confirmed = 0

        def hour(t):
            return datetime.fromtimestamp(t, self.tz).hour

        bins = [0] * 24
        for s, e in iv:
            while s < e:
                t = datetime.fromtimestamp(s, self.tz)
                n = min(e, s + 3600 - t.minute * 60 - t.second - t.microsecond / 1e6)
                bins[t.hour] += n - s
                s = n
        counts = [0 if x else None for x in bins]
        for a, b, r in sorted(events, key=lambda z: (z[0], z[2]["event_id"])):
            if a >= h:
                continue
            own = q["devices"].get(r["device_id"], [])
            if not intersect([(a, b)], own) or r["model_version"] not in q["versions"]:
                flags.add("unmatched")
                continue
            included = (
                r["status"] not in ["background", "other_dog"]
                and r["event_type"] == "bark_yelp"
            )
            projected = dict(r, included=included, event_duration=min(h, b) - max(l, a))
            if b > h and cut:
                projected["end_timestamp"] = datetime.fromtimestamp(
                    h, self.tz
                ).isoformat()
                projected["audio_available"] = False
            timeline.append(projected)
            if not included:
                continue
            if intersect([(a, b)], own) != intersect([(a, b)], iv):
                flags.add("device_gap")
            for start, stop in intersect([(a, b)], own):
                targets.append((start, stop))
            if any(x <= a < y for x, y in own):
                counts[hour(a)] += 1
                confirmed += (
                    r["status"] == "confirm" and r.get("review_status") == "owner"
                )
        # Count original onsets once, even when a span crosses an outage.
        m, bouts = metrics(targets, iv, l)
        q["flags"] = sorted(flags)
        q["hour_seconds"] = bins
        periods = ComparablePeriodSelector.periods(
            counts, self.data["profile"].get("periods")
        )
        n = sum(x or 0 for x in counts)
        if m:
            onsets = [
                ts(r["start_timestamp"])
                for r in timeline
                if r["included"]
                and any(
                    x <= ts(r["start_timestamp"]) < y
                    for x, y in q["devices"][r["device_id"]]
                )
            ]
            m["M10"] = sum(sum(x <= t < y for t in onsets) > 1 for x, y in bouts)
        if m:
            m.update(
                M01=n,
                M06=n / q["hours"],
                M11=periods["夜间"],
                M12=periods,
                M13=counts.index(max(x or 0 for x in counts)) if n else None,
                M14=confirmed,
            )
        m.update(M15=q["hours"], M16=q["fraction"])
        conditions = {}
        for state in ["active", "rest", "after", "night_rest"]:
            intervals = []
            for a, b, r in act:
                if state == r["state"]:
                    intervals.append((a, b))
                if state == "after" and r["state"] == "active":
                    intervals.append((b, b + 3600))
                if state == "night_rest" and r["state"] == "rest":
                    for x, y in [(0, 6), (22, 24)]:
                        start = datetime.combine(day, datetime.min.time(), self.tz)
                        intervals += intersect(
                            [(a, b)],
                            [
                                (
                                    (start + timedelta(hours=x)).timestamp(),
                                    (start + timedelta(hours=y)).timestamp(),
                                )
                            ],
                        )
            windows = intersect(iv, intervals)
            if windows:
                c = sum(
                    any(x <= a < y for x, y in windows)
                    for a, b, r in events
                    if r["event_id"]
                    in {u["event_id"] for u in timeline if u["included"]}
                )
                conditions[state] = dict(
                    hours=length(windows) / 3600, rate=c * 3600 / length(windows)
                )
        return dict(
            date=str(day),
            dog_id=self.dog,
            timezone=self.zone,
            start=l,
            end=h,
            final=h == end,
            quality=q,
            metrics=m,
            hourly=counts,
            timeline=timeline,
            bouts=bouts,
            conditions=conditions,
        )


def percentile(a, p):
    z = sorted(a)
    i = p * (len(z) - 1)
    return z[int(i)] + (z[math.ceil(i)] - z[int(i)]) * (i - int(i))


def estimate(a, count=True):
    """Historical mean and central 80% range, with a variance floor for counts."""
    center = st.mean(a)
    sd = st.stdev(a) if len(a) > 1 else 0
    return dict(
        center=center,
        variation=max(sd, math.sqrt(center)) if count else sd,
        reference=[percentile(a, p) for p in (0.1, 0.9)],
    )
