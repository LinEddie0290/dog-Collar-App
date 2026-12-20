"""Causal sensor-only policies. All scheduler timestamps are integer microseconds."""
from collections import deque
from dataclasses import asdict, dataclass
from math import isfinite, sqrt
from typing import Protocol


@dataclass(frozen=True)
class Config:
    window_us: int = 300000
    acc_on: float = 0.7
    acc_off: float = 0.35
    gyro_on: float = 1.0
    gyro_off: float = 0.5
    combine: str = "any"
    confirm_us: int = 100000
    wake_us: int = 120000
    min_on_us: int = 2000000
    max_on_us: int = 15000000
    silence_us: int = 1000000
    cooldown_us: int = 1000000
    period_us: int = 10000000
    sample_us: int = 3000000
    preroll_us: int = 0
    hold_rms: float = 0.0
    cnn_latency_us: int = 50000
    cnn_labels: tuple = ("walk", "run", "lick", "scratch", "shake")
    cnn_mj: float = 1.0
    switch_mj: float = 0.1
    feature_mj: float = 0.0001
    mic_mw: float = 1.0
    processing_mw: float = 10.0

    def __post_init__(self):
        for key, value in asdict(self).items():
            if key in ("combine", "cnn_labels"):
                continue
            if (type(value) not in (int, float) or not isfinite(value) or value < 0
                    or (key.endswith("_us") and type(value) is not int)):
                raise ValueError(f"invalid {key}")
        if self.hold_rms > 1:
            raise ValueError("hold_rms must be in [0,1]")
        if self.preroll_us:
            raise ValueError("Cold-off microphone has no history. Only preroll_us=0 is supported")
        if not (0 < self.window_us and 0 < self.min_on_us <= self.max_on_us
                and 0 < self.sample_us <= self.max_on_us
                and self.sample_us + self.wake_us < self.period_us):
            raise ValueError("invalid window, on duration or periodic schedule")
        if not (self.acc_off < self.acc_on and self.gyro_off < self.gyro_on
                and self.combine in ("any", "all", "acc", "gyro")):
            raise ValueError("invalid hysteresis or combination")
        if self.cnn_latency_us > 1000000:
            raise ValueError("CNN execution must fit its one-second cadence")
        if not isinstance(self.cnn_labels, (list, tuple)) or not self.cnn_labels or not set(
                self.cnn_labels) <= {"still", "walk", "run", "other", "lick", "scratch", "shake"}:
            raise ValueError("expected CNN v2 labels")


def motion_features(samples, cfg, hz):
    """O(1) rolling acceleration norm stddev and angular speed RMS in SI."""
    window = deque()
    total = squares = gyro2 = 0.
    previous = None
    for t, ax, ay, az, gx, gy, gz in samples:
        if previous is not None and t - previous > 1.5e6 / hz:
            window.clear()
            total = squares = gyro2 = 0.
        previous = t
        a, g2 = sqrt(ax*ax + ay*ay + az*az), gx*gx + gy*gy + gz*gz
        window.append((t, a, g2))
        total += a
        squares += a*a
        gyro2 += g2
        while window[0][0] <= t - cfg.window_us:
            _, old, g = window.popleft()
            total -= old
            squares -= old*old
            gyro2 -= g
        n = len(window)
        yield (t, sqrt(max(0., squares/n - (total/n)**2)), sqrt(max(0., gyro2/n)))


@dataclass(frozen=True)
class Signal:
    active: bool = False
    reason: str = ""
    periodic: bool = False


class TriggerPolicy(Protocol):
    def update(self, now: int, feature: tuple | None, prediction: dict | None) -> Signal: ...


class AlwaysOn:
    def update(self, now, feature, prediction):
        return Signal(True, "always")


class Periodic:
    def __init__(self, cfg):
        self.cfg = cfg

    def update(self, now, feature, prediction):
        return Signal(periodic=now % self.cfg.period_us == 0)


class Motion:
    def __init__(self, cfg, hybrid=False):
        self.cfg, self.hybrid = cfg, hybrid
        self.active = False

    def update(self, now, feature, prediction):
        c = self.cfg
        if feature is None:
            self.active = False
        else:
            a, g = feature
            acc = a > c.acc_off if self.active else a >= c.acc_on
            gyro = g > c.gyro_off if self.active else g >= c.gyro_on
            self.active = {"acc": acc, "gyro": gyro, "any": acc or gyro,
                           "all": acc and gyro}[c.combine]
        return Signal(self.active, "motion", self.hybrid and now % c.period_us == 0)


class Behavior:
    def __init__(self, cfg):
        self.labels = cfg.cnn_labels

    def update(self, now, feature, prediction):
        if prediction is None:
            return Signal()
        if prediction["available_us"] > now:
            raise ValueError("future CNN observation")
        label = prediction["label"]
        return Signal(label in self.labels, "cnn:" + label)


POLICIES = {"S0": lambda c: AlwaysOn(), "S1": Periodic, "S2": Motion,
            "S3": Behavior, "S4": lambda c: Motion(c, hybrid=True)}


def schedule(name, cfg, duration, features=(), predictions=(), hz=100, frame_rms=None):
    """Merge observation arrivals with independent timer deadlines. Policies never receive audio or truth."""
    policy: TriggerPolicy = POLICIES[name](cfg)
    audio_hold = cfg.hold_rms > 0 and name in ("S2", "S3", "S4")
    if audio_hold and frame_rms is None:
        raise ValueError("audio hold requires a captured-frame RMS reader")
    observations = {}
    if name in ("S2", "S4"):
        for t, a, g in features:
            if observations and t <= next(reversed(observations)):
                raise ValueError("nonmonotonic feature")
            observations[t] = (a, g)
    if name == "S3":
        for p in predictions:
            if not p["end_us"] <= p["input_through_us"] <= p["available_us"]:
                raise ValueError("invalid CNN observation clock")
            if observations and p["available_us"] <= next(reversed(observations)):
                raise ValueError("nonmonotonic CNN observation")
            observations[p["available_us"]] = p
    ticks = set(observations)
    if name in ("S1", "S4"):
        ticks.update(range(0, duration, cfg.period_us))
    expiry = 1100000 if name == "S3" else round(1.5e6/hz)
    ticks.update(t + expiry for t in observations)
    arrivals = iter(sorted(t for t in ticks if 0 < t < duration))
    next_tick = next(arrivals, duration)
    states, activations, triggers = [], [], []
    state, since, reason = "LOW_POWER", 0, "initial"
    now = hold_until = cooldown = 0
    latest, stale = None, 0
    previous = Signal()

    def change(new, why):
        nonlocal state, since, reason
        states.append(dict(start_us=since, end_us=now, label=state, reason=reason,
                           exit_reason=why, mic_on=state in ("WAKING_UP", "HIGH_POWER", "HOLD"),
                           pcm_valid=state in ("HIGH_POWER", "HOLD")))
        state, since, reason = new, now, why

    while now < duration:
        if now in observations:
            latest, stale = observations[now], now + expiry
        if now >= stale:
            latest = None
        signal = policy.update(now, latest if name != "S3" else None,
                               latest if name == "S3" else None)
        rising = signal.active and not previous.active
        if rising or signal.periodic:
            triggers.append(dict(t_us=now, reason="periodic" if signal.periodic else signal.reason))
        previous = signal
        if state == "COOLDOWN" and (now >= cooldown or rising or signal.periodic):
            change("LOW_POWER", "retrigger" if now < cooldown else "cooldown elapsed")
        if state == "CONFIRMING" and not signal.active:
            change("LOW_POWER", "released")
        if state == "LOW_POWER" and signal.active and name != "S0":
            change("CONFIRMING", signal.reason)
        if state in ("LOW_POWER", "CONFIRMING") and (
                signal.periodic or name == "S0" or
                (state == "CONFIRMING" and now >= since + cfg.confirm_us)):
            why = "periodic" if signal.periodic else signal.reason
            change("WAKING_UP", why)
            ready = now + (0 if name == "S0" else cfg.wake_us)
            activations.append(dict(request_us=now, ready_us=ready, reason=why))
            minimum = cfg.sample_us if name == "S1" else cfg.min_on_us
            hold_until = ready + (max(minimum, cfg.sample_us) if signal.periodic else minimum)
        if state == "WAKING_UP" and now >= ready:
            change("HIGH_POWER", "mic ready")
            frame_end = ready + 20000
        if state in ("HIGH_POWER", "HOLD"):
            if audio_hold and now == frame_end:
                # Query only the just-completed 20 ms of an already valid capture.
                if frame_rms(now - 20000, now) >= cfg.hold_rms:
                    hold_until = max(hold_until, now + cfg.silence_us)
                    activations[-1]["last_sound_us"] = now
                frame_end += 20000
            if signal.periodic:
                hold_until = max(hold_until, now + cfg.sample_us)
            if signal.active and state == "HOLD":
                change("HIGH_POWER", signal.reason)
            if not signal.active and state == "HIGH_POWER":
                change("HOLD", "periodic capture" if name == "S1" else "released")
                if name != "S1":
                    hold_until = max(hold_until, now + cfg.silence_us)
            capped = name != "S0" and now >= ready + cfg.max_on_us
            if capped or (state == "HOLD" and now >= hold_until):
                activations[-1]["end_us"] = now
                change("COOLDOWN", "maximum" if capped else "hold elapsed")
                cooldown = now + cfg.cooldown_us
        deadline = next_tick
        if state == "CONFIRMING":
            deadline = min(deadline, since + cfg.confirm_us)
        elif state == "WAKING_UP":
            deadline = min(deadline, ready)
        elif state == "COOLDOWN":
            deadline = min(deadline, cooldown)
        elif state in ("HIGH_POWER", "HOLD") and name != "S0":
            if audio_hold:
                deadline = min(deadline, frame_end)
            deadline = min(deadline, ready + cfg.max_on_us)
            if state == "HOLD":
                deadline = min(deadline, hold_until)
        now = deadline
        if now == next_tick:
            next_tick = next(arrivals, duration)
    if activations:
        activations[-1].setdefault("end_us", duration)
    change("LOW_POWER", "scene end")
    return dict(states=states, activations=activations, triggers=triggers)
