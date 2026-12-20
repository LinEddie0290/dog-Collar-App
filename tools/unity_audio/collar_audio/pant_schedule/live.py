"""20 ms offline bridge. Requires continuous PCM access for the schedule experiment."""

from collections import deque
import numpy as np
from ..weak.controller import Controller
from ..recovery.controller import History
from .module import RATE, WINDOW, Detector


class Gate:
    def __init__(self):
        self.base = Controller()
        self.energy = deque(maxlen=200)
        self.post = None

    def update(self, e, clip, qualified=False):
        self.base.step(e, clip, False)
        self.energy.append(e)
        n = self.base.frames * 320
        if qualified:
            self.post = n
        if n < WINDOW or n % RATE:
            return {}
        a = n - WINDOW
        g = self.base.g
        acoustic = bool(
            (g.state and g.seg_start <= a)
            or (g.segments and g.segments[-1].start <= a and g.segments[-1].end == n)
        )
        post = self.post is not None and self.post <= a and n <= self.post + 10 * RATE
        recent = list(self.energy)
        light = len(recent) == 200 and sum(recent[100:]) >= 2 * max(
            1, sum(recent[:100])
        )
        return dict(P0=True, P1=acoustic, P2=post, P3=post or acoustic, P4=light)


def wire(samples):
    # Extra PCM, 244 byte application packet with a 9-byte header.
    return samples * 2 + 9 * ((samples * 2 + 234) // 235)


def energy(base_mj, imu, duration, wire_bytes):
    return base_mj + (0.06 * duration if imu else 0) + wire_bytes * 0.00015


class Bridge:
    def __init__(self, plan, encode, model=None):
        if plan not in ("P0", "P1", "P2", "P3", "P4"):
            raise ValueError(plan)
        self.plan = plan
        self.gate = Gate()
        self.encode = encode
        self.history = History()
        self.frames = deque(maxlen=100)
        self.detector = model or Detector()
        self.calls = self.heads = self.sent = self.last = 0

    def push(self, timestamp_us, pcm, imu):
        if (
            timestamp_us != (self.gate.base.frames + 1) * 20000
            or pcm.shape != (320,)
            or pcm.dtype != np.int16
            or np.shape(imu) != (2, 6)
            or not np.isfinite(imu).all()
        ):
            raise ValueError("contiguous 20ms, mono PCM16 and 2x6 SI IMU")
        self.frames.append(pcm.copy())
        state = self.history.update(imu)
        x = pcm.astype(np.int64)
        flags = self.gate.update(
            int(x @ x), bool(abs(x).max() >= 32767), state.qualified
        )
        running = flags.get(self.plan, False)
        result = None
        if running:
            n = self.gate.base.frames * 320
            wave = np.concatenate(self.frames).astype("float32") / 32768
            result = dict(
                start=n - WINDOW, end=n, **self.detector.classify(self.encode(wave))
            )
            self.calls += 1
            self.heads += result["heads"]
            self.sent += wire(min(WINDOW, n - self.last))
            self.last = n
        return dict(
            timestamp_us=timestamp_us,
            plan=self.plan,
            acoustic_active=bool(self.gate.base.g.state),
            motion_transition=state.transition,
            qualified_end=state.qualified,
            post_end_us=(
                None if self.gate.post is None else self.gate.post * 1000000 // RATE
            ),
            running=running,
            detection=result,
            ced_calls=self.calls,
            head_calls=self.heads,
            extra_pcm_bytes=self.sent,
            provisional_mJ=energy(
                self.gate.base.cost()[0], True, timestamp_us / 1e6, self.sent
            ),
        )
