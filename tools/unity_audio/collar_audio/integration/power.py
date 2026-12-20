"""Reprice the existing Controller.cost and pant_schedule PCM transport assumptions."""

import json, math
from pathlib import Path
from ..weak.controller import feat, pw

ROOT = Path(__file__).resolve().parents[2]
DEFAULT = json.loads((ROOT / "integration/power.json").read_text())


def validate(p):
    if set(p) != set(DEFAULT) or p["site"] not in ("phone", "server", "collar"):
        raise ValueError("invalid power schema")
    for k in DEFAULT.keys() - {"site", "evidence"}:
        if k in ("ced_mJ", "head_mJ") and p[k] is None:
            continue
        if type(p[k]) not in (int, float) or not math.isfinite(p[k]) or p[k] < 0:
            raise ValueError(k)
    if not p["other_mW"] or p["mic_low_mW"] > p["mic_high_mW"]:
        raise ValueError("invalid operating powers")
    return p


def usage(c, imu, calls=0, extra=0, screens=0):
    g = c.g
    lengths = [s.end - s.start for s in g.segments]
    if g.state:
        lengths.append(g.f * 320 - g.seg_start)
    n = sum(feat(x)[0] for x in lengths)
    _, b = c.cost()
    env = len(g.env)
    return dict(
        seconds=c.frames * 0.02,
        high_s=g.st["active_frames"] * 0.02,
        imu_s=c.frames * 0.02 * imu,
        irq=g.st["blocks"] + 2 * g.st["active_frames"],
        features=n,
        wakes=len(c.starts),
        base_B=b
        + 12 * len(g.segments)
        + 4 * env
        + 8 * math.ceil(env / pw.env_records_per_packet()),
        pcm_B=extra,
        ced=calls,
        heads=5 * calls,
        screens=screens,
    )


def price(u, p):
    if not all(
        type(v) in (int, float) and math.isfinite(v) and v >= 0 for v in u.values()
    ):
        raise ValueError("invalid usage")
    t = u["seconds"]
    if not t or max(u["high_s"], u["imu_s"]) > t + 1e-7 or u["heads"] != 5 * u["ced"]:
        raise ValueError("inconsistent usage")
    mic = (t - u["high_s"]) * p["mic_low_mW"] + u["high_s"] * p["mic_high_mW"]
    local = p["site"] == "collar"
    extra = 0 if local else u["pcm_B"]
    base = (
        mic
        + t * p["frontend_mW"]
        + u["imu_s"] * p["imu_mW"]
        + u["irq"] * p["irq_mJ"]
        + u["features"] * p["feature_mJ"]
        + (u["base_B"] + extra) * p["ble_mJ_B"]
        + u["wakes"] * p["wake_mJ"]
        + u["screens"] * p["screen_mJ"]
    )
    compute = (
        None
        if u["ced"] and (p["ced_mJ"] is None or p["head_mJ"] is None)
        else u["ced"] * (p["ced_mJ"] or 0) + u["heads"] * (p["head_mJ"] or 0)
    )
    total = base + ((compute or 0) if local else 0)
    whole = total + t * p["other_mW"]
    return dict(
        status="provisional",
        site=p["site"],
        provisional_mJ=total,
        compute_mJ=compute,
        mic_pct=100 * mic / whole,
        chain_pct=100 * total / whole,
        within_3pct=None if local and compute is None else total <= whole * 0.03,
        headroom_mJ=t * p["other_mW"] * 0.03 / 0.97 - total,
        extra_B=extra,
    )
