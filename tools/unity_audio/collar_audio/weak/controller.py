"""20 ms causal bridge. One instance per uninterrupted recording."""

from collections import deque
from math import ceil
import numpy as np
from deploy.wire import power as pw
from deploy.wire.packets import frames_per_packet
from ..simulation.sensing import Config, Motion, motion_features

PACK = frames_per_packet(64, 244)


def feat(samples):
    n = max(0, samples // 160 - 3)
    return n, 64 * n + 9 * ceil(n / PACK)


class Controller:
    def __init__(self, policy="S0", db=3, absolute=-65):
        if policy not in ("S0", "S1", "S2", "S3", "S4") or db not in range(0, 10):
            raise ValueError("policy or threshold")
        self.policy, self.db = policy, db
        self.imu = policy in ("S2", "S3", "S4")
        self.g = pw.Power(
            pw.params_from_cfg(
                dict(pw.load_config(), backfill_samples=16000, abs_min_dbfs=absolute)
            )
        )
        self.queue = deque()
        self.features = motion_features(iter(self.queue.popleft, None), Config(), 100)
        self.motion = Motion(Config())
        self.run = self.frames = 0
        self.previous = False
        self.starts = []
        self.threshold = 9

    def push(self, timestamp_us, imu, pcm, prediction=None):
        """End-exclusive timestamp, two 100 Hz SI samples, mono int16."""
        audio = np.asarray(pcm)
        axes = np.asarray(imu, dtype=float)
        if (
            timestamp_us != (self.frames + 1) * 20000
            or axes.shape != (2, 6)
            or not np.isfinite(axes).all()
            or audio.shape != (320,)
            or audio.dtype != np.int16
        ):
            raise ValueError("clock, axes or PCM")
        if prediction is not None and prediction not in (
            "still",
            "walk",
            "run",
            "lick",
            "scratch",
            "shake",
            "other",
        ):
            raise ValueError("unknown prediction")
        if self.imu:
            for j, row in enumerate(axes):
                self.queue.append((timestamp_us - 20000 + 10000 * j, *row))
                t, a, g = next(self.features)
                self.run = (
                    self.run + 1 if self.motion.update(t, (a, g), None).active else 0
                )
        motion = (
            self.run >= 10
            if prediction is None
            else prediction not in ("still", "other")
        )
        x = audio.astype(np.int64)
        wake, exit_reason = self.step(int(x @ x), bool(max(abs(x)) >= 32767), motion)
        return dict(
            timestamp_us=timestamp_us,
            mode="high" if self.g.state else "low",
            acoustic=wake in ("wake", "loud"),
            imu=self.imu and motion,
            threshold_db=self.threshold,
            absolute_dbfs=self.g.p["abs_min_dbfs"],
            trigger=wake,
            exit=exit_reason,
            provisional_mJ=self.cost()[0],
        )

    def step(self, energy, clip, motion):
        g = self.g
        active = g.state
        self.threshold = (
            self.db
            if self.policy == "S1" or (motion and self.policy in ("S3", "S4"))
            else 9
        )
        g.p["wake_q4"] = pw.ratio_q4(self.threshold)
        g.p["hang_frames"] = 125 if self.policy == "S4" and motion else 100
        request = (
            self.policy in ("S2", "S4") and motion and not self.previous and not active
        )
        self.previous = motion
        self.frames += 1
        g.push_energy(energy, clip, hold=request)
        if not active and g.state:
            reason = ("", "wake", "imu", "probe", "loud")[g.seg_reason]
            self.starts.append((self.frames, reason))
            return reason, None
        if active and not g.state:
            return None, {0: "silence", 1: "budget", 4: "cap"}[g.segments[-1].flags]
        return None, None

    def cost(self, shared=True):
        """Provisional collar mJ including accrued backfill, excluding baseline."""
        g = self.g
        lengths = [s.end - s.start for s in g.segments]
        if g.state:
            lengths.append(g.f * 320 - g.seg_start)
        n = b = 0
        for size in lengths:
            frames, wire = feat(size)
            n += frames
            b += wire
        env = len(g.env)
        total = (
            b
            + 12 * len(g.segments)
            + 4 * env
            + 8 * ceil(env / pw.env_records_per_packet())
        )
        t = self.frames * 0.02
        irq = g.st["blocks"] + 2 * g.st["active_frames"]
        mj = (
            t * (1.10 + self.imu * (0.06 + (0.0 if shared else 0.4)))
            + 0.0005 * irq
            + 0.002 * n
            + 0.00015 * total
        )
        return mj, b
