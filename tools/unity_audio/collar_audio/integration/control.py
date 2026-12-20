"""Isolated session facade. No change to production gates or the frozen cascade."""

import numpy as np
from ..weak.controller import Controller
from ..recovery.controller import Recovery, Plan
from ..pant_schedule.live import Bridge
from .power import DEFAULT, validate, price, usage

IDS = ("scene_id", "device_id", "session_id")


def identity(r):
    ids = {k: r[k] for k in IDS}
    if not all(isinstance(v, str) and 0 < len(v.strip()) <= 128 for v in ids.values()):
        raise ValueError("invalid stream id")
    return ids


class Unified:
    def __init__(
        self, ids, capture="acoustic", schedule="off", encode=None, power=None
    ):
        self.ids = identity(ids)
        if capture not in ("acoustic", "dual", "post10") or schedule not in (
            "off",
            "P3",
            "P4",
        ):
            raise ValueError("mode")
        if schedule != "off" and encode is None:
            raise ValueError("research inference disabled on server")
        self.power = validate(dict(DEFAULT if power is None else power))
        self.capture, self.schedule = capture, schedule
        self.post_start = None
        self.branch = Bridge(schedule, encode) if schedule != "off" else None
        self.shared = bool(self.branch and capture == "acoustic")
        if self.shared:
            self.ctrl = self.branch.gate.base
        elif capture == "post10":
            self.ctrl = Recovery(Plan("E", 3, -70, 10))
        else:
            self.ctrl = Controller("S2" if capture == "dual" else "S0")

    def push(self, msg):
        if identity(msg) != self.ids:
            raise ValueError("stream changed")
        t = msg["timestamp_us"]
        pcm = np.asarray(msg["pcm"])
        axes = np.asarray(msg["imu"])
        if (
            type(t) != int
            or t != (self.ctrl.frames + 1) * 20000
            or pcm.shape != (320,)
            or pcm.dtype.kind not in "iu"
            or pcm.min() < -32768
            or pcm.max() > 32767
        ):
            raise ValueError("timestamp or PCM16")
        if (
            axes.shape != (2, 7)
            or axes.dtype.kind not in "fiu"
            or not np.isfinite(axes).all()
            or not np.array_equal(axes[:, 0], [t - 20000, t - 10000])
        ):
            raise ValueError("IMU timestamps or axes")
        x = pcm.astype(np.int16)
        axes = axes[:, 1:].astype(float)
        branch = self.branch.push(t, x, axes) if self.branch else {}
        state = {} if self.shared else self.ctrl.push(t, axes, x)
        reason = state.get("trigger")
        if (
            self.shared
            and self.ctrl.starts
            and self.ctrl.starts[-1][0] == self.ctrl.frames
        ):
            reason = self.ctrl.starts[-1][1]
        end = branch.get("post_end_us")
        if self.capture == "post10":
            if state["qualified_end"]:
                self.post_start = t
            end = self.post_start
        remaining = (
            max(0, (end + 10000000 - t) // 1000)
            if end is not None and (self.capture == "post10" or self.schedule == "P3")
            else 0
        )
        active = bool(self.ctrl.g.state)
        calls = branch.get("ced_calls", 0)
        counts = usage(
            self.ctrl,
            self.capture != "acoustic" or bool(self.branch),
            calls,
            branch.get("extra_pcm_bytes", 0),
            max(0, t // 1000000 - 3) if self.schedule == "P4" else 0,
        )
        qualified = state.get("qualified_end", branch.get("qualified_end", False))
        return dict(
            **self.ids,
            timestamp_us=t,
            capture=self.capture,
            schedule=self.schedule,
            microphone="capturing" if active else "listening",
            mode="high" if active else "low",
            acoustic_reason=reason if reason in ("wake", "loud", "probe") else None,
            imu_reason=(
                reason
                if reason in ("imu", "post_hold")
                else "exercise_end" if qualified else None
            ),
            qualified_end=qualified,
            remaining_ms=remaining,
            model_running=branch.get("running", False),
            prediction=branch.get("detection"),
            ced_calls=calls,
            usage=counts,
            energy=price(counts, self.power)
        )
