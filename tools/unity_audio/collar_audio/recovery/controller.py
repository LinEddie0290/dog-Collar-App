"""Causal 20 ms exercise history and recovery audio controller."""

from collections import deque
from dataclasses import dataclass
import numpy as np
from ..weak.controller import Controller, pw
from ..simulation.sensing import Config, motion_features


@dataclass(frozen=True)
class Plan:
    arm: str
    db: int = 9
    absolute: int = -65
    seconds: int = 0
    control: str = "normal"

    def __post_init__(self):
        if (
            self.arm not in tuple("ABCDEFX")
            or self.seconds not in (0, 2, 5, 10, 20, 30)
            or self.absolute not in (-65, -70, -75)
            or self.db not in range(10)
        ):
            raise ValueError("unsupported plan")
        if self.control not in (
            "normal",
            "shuffle",
            "shift",
            "edge",
            "cnn",
            "random",
            "independent",
        ):
            raise ValueError("control")
        if (
            self.arm == "A"
            and (self.db, self.absolute) != (9, -65)
            or self.arm == "B"
            and (self.db, self.absolute) != (6, -70)
        ):
            raise ValueError("fixed baseline")

    @property
    def key(self):
        return f"{self.arm}_{self.db}_{self.absolute}_{self.seconds}_{self.control}"


@dataclass(frozen=True)
class State:
    intensity: float
    recent: float
    moving: bool
    duration_ms: int
    transition: str
    end_us: int | None
    qualified: bool
    cnn_seen: bool
    cnn_calls: int


class History:
    def __init__(self):
        self.queue = deque()
        self.features = motion_features(iter(self.queue.popleft, None), Config(), 100)
        self.recent = deque()
        self.total = self.frames = self.duration = self.quiet = self.calls = 0
        self.moving = self.run_seen = False
        self.end = None
        self.area = 0.0

    def update(self, axes, predictions=()):
        for j, row in enumerate(axes):
            self.queue.append((self.frames * 20000 + 10000 * j, *row))
            _, a, g = next(self.features)
        self.frames += 1
        intensity = min(10.0, max(a / 0.7, g))
        self.recent.append(intensity)
        self.total += intensity
        if len(self.recent) > 250:
            self.total -= self.recent.popleft()
        change = "none"
        if not self.moving and intensity >= 1:
            self.moving = True
            self.duration = self.area = self.quiet = 0
            self.run_seen = False
            change = "start"
        self.calls += len(predictions)
        if self.moving:
            self.run_seen |= "run" in predictions
            self.quiet = self.quiet + 1 if intensity < 0.5 else 0
            self.area += intensity
            self.duration += 1
            if self.quiet >= 15:
                self.moving = False
                change = "end"
                self.end = self.frames * 20000
        qualified = (
            change == "end" and self.duration >= 200 and self.area / self.duration >= 2
        )
        return State(
            float(intensity),
            float(self.total / len(self.recent)),
            self.moving,
            self.duration * 20,
            change,
            self.end,
            qualified,
            self.run_seen,
            self.calls,
        )


class Recovery(Controller):
    def __init__(self, plan, random_start=None):
        super().__init__(
            "S3" if plan.arm in "CDEF" and plan.control != "random" else "S1", plan.db
        )
        self.plan = plan
        self.history = History()
        self.random_start = random_start
        self.until = self.nominal = self.limit = 0
        self.confirm = self.monitored = self.extensions = self.calls = 0
        self.q = pw.ratio_q4(plan.db)
        self.abs_e = pw.dbfs_to_energy(plan.absolute, 320)
        self.base_q = pw.ratio_q4(9)
        self.base_e = pw.dbfs_to_energy(-65, 320)

    def step(self, energy, clip, state):
        s = self.plan
        g = self.g
        i = self.frames
        post = s.arm in "DEF"
        if s.control == "cnn":
            self.calls = state.cnn_calls
        start = state.qualified
        if s.control == "edge":
            start = state.transition == "end"
        if s.control == "cnn":
            start = start and state.cnn_seen
        if s.control == "random":
            start = i == self.random_start
        if post and start:
            self.feedback_seen = False
            self.nominal = i + 50 * s.seconds
            self.until = i + 50 * (min(s.seconds, 5) if s.arm == "F" else s.seconds)
            self.limit = i + 1500
            self.confirm = 0
        self.listening = state.moving if s.arm == "C" else post and i < self.until
        self.monitored += int(self.listening)
        enabled = self.listening or s.arm in "ABX"
        if s.arm == "F" and self.listening:
            # The floor is from previously processed samples only.
            loud = energy >= self.abs_e and 16 * energy > self.q * g.floor
            self.confirm = self.confirm + 1 if loud else 0
            if self.confirm >= 2:
                new = min(self.limit, max(self.nominal, i + 1 + 250))
                if new > self.until:
                    self.feedback_seen = True
                    self.extensions += 1
                    self.until = new
        self.threshold = s.db if enabled else 9
        g.p["wake_q4"] = self.q if enabled else self.base_q
        g.p["abs_min_e"] = self.abs_e if enabled else self.base_e
        g.p["abs_min_dbfs"] = s.absolute if enabled else -65
        active = g.state
        self.frames += 1
        g.push_energy(energy, clip, hold=s.arm == "E" and self.listening)
        if not active and g.state:
            why = ("", "wake", "post_hold", "probe", "loud")[g.seg_reason]
            self.starts.append((self.frames, why))
            return why, None
        if active and not g.state:
            return None, {0: "silence", 1: "budget", 4: "cap"}[g.segments[-1].flags]
        return None, None

    def cost(self, shared=True):
        mj, b = super().cost(shared)
        return mj + self.calls * 1.0005, b

    def push(self, timestamp_us, imu, pcm, prediction=None):
        x = np.asarray(pcm)
        axes = np.asarray(imu, dtype=float)
        if (
            timestamp_us != (self.frames + 1) * 20000
            or axes.shape != (2, 6)
            or not np.isfinite(axes).all()
            or x.dtype != np.int16
            or x.shape != (320,)
        ):
            raise ValueError("non-contiguous clock, SI axes or int16 PCM")
        pred = []
        if prediction is not None:
            if (
                not 0
                <= prediction["input_through_us"]
                <= prediction["available_us"]
                <= timestamp_us
                or prediction["available_us"] <= timestamp_us - 20000
            ):
                raise ValueError("prediction must be newly available")
            if prediction["label"] not in (
                "still",
                "walk",
                "run",
                "other",
                "lick",
                "scratch",
                "shake",
            ):
                raise ValueError("unknown CNN label")
            pred = [prediction["label"]]
        m = self.history.update(axes, pred)
        y = x.astype(np.int64)
        trigger, exit_reason = self.step(int(y @ y), bool(abs(y).max() >= 32767), m)
        return dict(
            timestamp_us=timestamp_us,
            motion="moving" if m.moving else "rest",
            intensity=m.intensity,
            recent_5s=m.recent,
            bout_ms=m.duration_ms,
            transition=m.transition,
            exercise_end_us=m.end_us,
            qualified_end=m.qualified,
            monitoring=self.listening,
            monitoring_reason=(
                (
                    "motion"
                    if self.plan.arm == "C"
                    else (
                        "sound_extension"
                        if self.plan.arm == "F" and self.feedback_seen
                        else "post_motion"
                    )
                )
                if self.listening
                else None
            ),
            acoustic=trigger in ("loud", "wake"),
            imu_hint=self.listening,
            threshold_db=self.threshold,
            remaining_ms=max(0, self.until - self.frames) * 20,
            relative_db=self.threshold,
            absolute_dbfs=self.g.p["abs_min_dbfs"],
            mode="high" if self.g.state else "low",
            trigger=trigger,
            exit=exit_reason,
            provisional_mJ=self.cost()[0],
        )
