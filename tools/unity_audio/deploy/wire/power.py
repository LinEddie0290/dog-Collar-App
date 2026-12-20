"""Collar audio power manager: STANDBY / ACTIVE — integer reference (bit-exact with C).

Why: running the feature front end on every 10 ms hop keeps the MCU awake ~100
times a second all day. Most of a dog's day is quiet. In STANDBY the CPU wakes
once per DMA block (block_frames x 20 ms), computes only frame energies, keeps
the noise floor and the 1 s/s ENV summary; the front end (log-mel) and the
feature upload run only in ACTIVE. Raw audio keeps flowing into the ring by DMA
in both states, so nothing before a wake is lost: features are backfilled.

Per 20 ms frame (320 int16 samples), E = sum(x^2), clipped = any |x| >= clip_level:
  noise floor : same integer rule as trigger.py (own parameters).
  STANDBY     : frames are processed at block ends (frame f with (f+1) % block == 0),
                in order. A frame is wake-loud if E*16 > floor*wake_q4 and E >= abs_min,
                LOUD if also E >= loud_e (absolute, near-field heuristic).
                `wake_frames` consecutive wake-loud frames (the run carries across
                blocks) wake: reason LOUD if the run has a LOUD frame (also while
                HABITUATED), else reason WAKE (not while HABITUATED). -> ACTIVE from the next frame, feature segment
                starts at max(prev_end, onset*320 - backfill, (block_start - wake_frames + 1)*320 - backfill, 0),
                onset = start of the run (backfill never reaches further back than one
                backfill before the waking block).
                hold (caller: the raw-clip trigger has an open clip) in the block ->
                ACTIVE, start = max(prev_end, first hold frame*320 - backfill), reason HOLD
                (same block_start bound).
                probe: probe_period frames since STANDBY began -> ACTIVE for at least
                probe_frames, segment starts at the next frame (no backfill), reason PROBE.
                Precedence at one block end: LOUD/WAKE > HOLD > PROBE.
  ACTIVE      : every frame. stay-loud: E*16 > floor*stay_q4 and E >= abs_min.
                Leaves (segment end = end of this frame) when this frame ends at or after
                the probe minimum and the last stay-loud / hold frame is >= hang_frames ago.
  cap         : a segment ends (flag CAPPED) once max_seg_frames ACTIVE frames have passed
                since its activation or its last LOUD / hold frame, whichever is later
                (in STANDBY a LOUD/hold frame of the waking block counts), and normal
                wakes are off for habituate_frames
                (HABITUATED; LOUD wakes, holds and probes still work). Sustained
                fluctuating sounds (TV, snoring) otherwise stay ACTIVE: the floor follows
                their minima, so their peaks stay above stay_db.
  budget      : tokens (units of 1/den frame) += num per frame, cap burst*den; every
                ACTIVE frame costs den. ACTIVE with tokens <= 0, no hold and no priority
                -> leave at once, segment flag THROTTLED. A WAKE needs
                tokens >= wake_min*den, a PROBE tokens >= probe_frames*den (hold and
                priority bypass both). A denied wake is counted; the loud run is reset.
  ENV         : every env_frames frames (aligned to absolute frame index): max and
                mean frame level (dBFS, integer, see db()), floor (dBFS), flags
                ACTIVE / PROBE / THROTTLED / CLIPPED seen in that second.
Sample indices are absolute stream indices (same counter as feature frames and clips).
"""
from __future__ import annotations

import json, math, os, struct
from dataclasses import dataclass, field

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
STANDBY, ACTIVE = 0, 1
REASON_WAKE, REASON_HOLD, REASON_PROBE, REASON_LOUD = 1, 2, 3, 4
SEG_THROTTLED, SEG_OPEN, SEG_CAPPED = 1, 2, 4
ENV_ACTIVE, ENV_PROBE, ENV_THROTTLED, ENV_CLIPPED, ENV_HABITUATED = 1, 2, 4, 8, 16
KIND_ENV, KIND_SEG = 0x05, 0x06
VERSION = 1
LOG2_Q8 = [int(math.floor(256.0 * math.log2(1.0 + (i + 0.5) / 64.0) + 0.5)) for i in range(64)]


def load_config(path=None) -> dict:
    return json.load(open(path or os.path.join(HERE, "power_config.json"), encoding="utf-8"))


def ratio_q4(db: float) -> int:
    return int(round(16 * 10 ** (db / 10.0)))


def dbfs_to_energy(dbfs: float, frame: int) -> int:
    return int(round(frame * (32768.0 ** 2) * 10.0 ** (dbfs / 10.0)))


def params_from_cfg(cfg: dict) -> dict:
    p = {k: v for k, v in cfg.items() if not isinstance(v, (dict, str))}
    n = p["frame_samples"]
    p["wake_q4"], p["stay_q4"] = ratio_q4(p["wake_db"]), ratio_q4(p["stay_db"])
    p["abs_min_e"] = dbfs_to_energy(p["abs_min_dbfs"], n)
    p["floor_min_e"] = dbfs_to_energy(p["floor_min_dbfs"], n)
    p["loud_e"] = dbfs_to_energy(p["loud_dbfs"], n)
    # optional relative habituation (default off; see _standby_frame). When rel_habituate_db
    # is set, a wake run may also wake while HABITUATED if a frame reaches the median frame
    # energy of the segment that caused the habituation + rel_habituate_db, OR'd with LOUD.
    rel = cfg.get("rel_habituate_db")
    p["rel_enabled"] = rel is not None
    p["rel_ratio_q4"] = ratio_q4(float(rel)) if rel is not None else 0
    assert p["env_frames"] % p["block_frames"] == 0, "ENV period must be whole blocks"
    assert p["backfill_samples"] <= 65536 - p["block_frames"] * n, "backfill must fit in the ring"
    return p


def ilog2_q8(e: int) -> int:
    """floor(log2 e) * 256 + LUT(top 6 mantissa bits), e >= 1."""
    n = e.bit_length() - 1
    return n * 256 + LOG2_Q8[((e << 6) >> n) & 63]


def db(e: int, frame: int = 320) -> int:
    """Integer dBFS of a frame energy (0 = full-scale square), clamped to [-127, 0]."""
    if e <= 0:
        return -127
    d = ilog2_q8(frame << 30) - ilog2_q8(e)           # 32768^2 = 2^30
    if d <= 0:
        return 0
    return -min(127, (d * 771 + 32768) >> 16)          # 771/65536 = 10 log10(2) / 256


@dataclass
class Segment:
    start: int
    end: int
    reason: int
    flags: int


@dataclass
class Env:
    first_sample: int
    max_db: int
    mean_db: int
    floor_db: int
    flags: int


@dataclass
class Power:
    p: dict
    priority: bool = False          # runtime: owner away etc. -> never throttled
    f: int = 0                      # next frame index
    floor: int = 0
    state: int = STANDBY
    run: int = 0
    run_start: int = 0
    standby_since: int = 0
    seg_start: int = 0
    seg_reason: int = 0
    min_end: int = 0                # ACTIVE may not end before this frame index
    act_start: int = 0              # first ACTIVE frame of the current segment
    last_strong: int = -(1 << 40)   # last LOUD frame or hold frame
    hab_until: int = 0              # normal wakes off before this frame index
    hab_ref_e: int = 0              # median frame energy of the segment that caused habituation
    run_loud: bool = False          # current wake-loud run contains a LOUD frame
    run_rel: bool = False           # current run has a frame >= hab_ref_e + rel_db (rel habituation)
    seg_e: list = field(default_factory=list)      # ACTIVE frame energies of the current segment
    last_loud: int = -(1 << 40)
    last_hold: int = -(1 << 40)
    prev_end: int = 0
    tokens: int = 0
    pend: list = field(default_factory=list)       # STANDBY frames waiting for the block end
    env_max: int = 0
    env_sum: int = 0
    env_flags: int = 0
    segments: list = field(default_factory=list)
    env: list = field(default_factory=list)
    st: dict = field(default_factory=lambda: dict(frames=0, active_frames=0, blocks=0, wakes=0, holds=0,
                                                  probes=0, denied=0, throttled=0, capped=0))

    def __post_init__(self):
        self.tokens = self.p["budget_burst_frames"] * self.p["budget_rate_den"]

    # ------------------------------------------------------------ helpers
    def _floor_update(self, E):
        p = self.p
        if self.f == 0:
            self.floor = max(E, p["floor_min_e"])
        elif E < self.floor:
            self.floor -= (self.floor - E) >> p["fall_shift"]
        else:
            self.floor = min(self.floor + (self.floor >> p["rise_shift"]) + 1, E)
        self.floor = max(self.floor, p["floor_min_e"])

    def _refill(self):
        p = self.p
        self.tokens = min(p["budget_burst_frames"] * p["budget_rate_den"], self.tokens + p["budget_rate_num"])

    def _env_frame(self, E, clipped, out):
        p = self.p
        self.env_max = max(self.env_max, E)
        self.env_sum += E
        if clipped:
            self.env_flags |= ENV_CLIPPED
        if (self.f + 1) % p["env_frames"] == 0:
            n, k = p["frame_samples"], p["env_frames"]
            r = Env((self.f + 1 - k) * n, db(self.env_max, n), db(self.env_sum // k, n), db(self.floor, n), self.env_flags)
            self.env.append(r); out.append(r)
            self.env_max = self.env_sum = self.env_flags = 0

    def _close(self, end_frame, flags, out):
        s = Segment(self.seg_start, end_frame * self.p["frame_samples"], self.seg_reason, flags)
        self.segments.append(s); out.append(s)
        self.prev_end = s.end
        self.state, self.run, self.run_loud, self.run_rel = STANDBY, 0, False, False
        self.standby_since = end_frame

    # ------------------------------------------------------------- frames
    def _standby_frame(self, E, clipped, hold, dec):
        """One STANDBY frame, processed in order at the block end. dec collects the
        first wake onset / hold frame of the block."""
        p = self.p
        self._refill()
        wl = E * 16 > self.floor * p["wake_q4"] and E >= p["abs_min_e"] and self.f >= p["warmup_frames"]
        if wl:
            if self.run == 0:
                self.run_start, self.run_loud, self.run_rel = self.f, False, False
            self.run += 1
            self.run_loud |= E >= p["loud_e"]
            if p["rel_enabled"] and self.hab_ref_e > 0:
                self.run_rel |= E * 16 >= self.hab_ref_e * p["rel_ratio_q4"]
        else:
            self.run, self.run_loud, self.run_rel = 0, False, False
        hab = self.f < self.hab_until
        if hab:
            self.env_flags |= ENV_HABITUATED
        if dec.get("wake") is None and self.run >= p["wake_frames"] and (self.run_loud or self.run_rel or not hab):
            if self.priority or self.tokens >= p["budget_wake_min_frames"] * p["budget_rate_den"]:
                dec["wake"], dec["loud"] = self.run_start, self.run_loud
            else:
                self.st["denied"] += 1
                self.env_flags |= ENV_THROTTLED
                self.run, self.run_loud = 0, False
        if dec.get("wake") is not None and E * 16 > self.floor * p["stay_q4"] and E >= p["abs_min_e"]:
            dec["last_loud"] = self.f
            if E >= p["loud_e"]:
                dec["loud"], dec["last_strong"] = True, self.f
        elif wl and E >= p["loud_e"]:
            dec["last_strong"] = self.f
        if hold:
            dec["last_strong"] = self.f
            if dec.get("hold") is None:
                dec["hold"] = self.f
        self._floor_update(E)

    def _active_frame(self, E, clipped, hold, out):
        p = self.p
        self._refill()
        self.tokens -= p["budget_rate_den"]
        self.st["active_frames"] += 1
        if p["rel_enabled"]:
            if self.f == self.act_start:
                self.seg_e = [E]
            else:
                self.seg_e.append(E)
        self.env_flags |= ENV_ACTIVE | (ENV_PROBE if self.seg_reason == REASON_PROBE else 0)
        if E * 16 > self.floor * p["stay_q4"] and E >= p["abs_min_e"]:
            self.last_loud = self.f
            if E >= p["loud_e"]:
                self.last_strong = self.f
        if hold:
            self.last_hold = self.last_strong = self.f
        self._floor_update(E)
        if self.tokens <= 0 and not hold and not self.priority:
            self.st["throttled"] += 1
            self.env_flags |= ENV_THROTTLED
            self._close(self.f + 1, SEG_THROTTLED, out)
        elif self.f + 1 >= self.min_end and self.f - max(self.last_loud, self.last_hold) >= p["hang_frames"]:
            self._close(self.f + 1, 0, out)
        elif self.f + 1 - max(self.act_start, self.last_strong + 1) >= p["max_seg_frames"]:
            self.st["capped"] += 1
            if p["rel_enabled"] and self.seg_e:
                self.hab_ref_e = int(np.median(self.seg_e))
            self.hab_until = self.f + 1 + p["habituate_frames"]
            self._close(self.f + 1, SEG_CAPPED, out)

    def _block_end(self, out):
        p = self.p
        n, bf = p["frame_samples"], p["backfill_samples"]
        dec = {}
        first = self.f                     # first frame of this block
        self.st["blocks"] += 1
        for (E, clipped, hold) in self.pend:
            self._standby_frame(E, clipped, hold, dec)
            self._env_frame(E, clipped, out)
            self.f += 1
        self.pend.clear()
        nxt = self.f                       # first frame after the block
        if dec.get("wake") is not None:
            self.state, self.min_end = ACTIVE, 0
            self.seg_reason = REASON_LOUD if dec["loud"] else REASON_WAKE
            self.seg_start = max(self.prev_end, dec["wake"] * n - bf, (first - p["wake_frames"] + 1) * n - bf, 0)
            self.last_loud = dec.get("last_loud", dec["wake"])
            self.last_hold = dec["hold"] if dec.get("hold") is not None else -(1 << 40)
            self.last_strong = dec.get("last_strong", -(1 << 40))
            self.act_start = nxt
            self.st["wakes"] += 1
        elif dec.get("hold") is not None:
            self.state, self.seg_reason, self.min_end = ACTIVE, REASON_HOLD, 0
            self.seg_start = max(self.prev_end, dec["hold"] * n - bf, (first - p["wake_frames"] + 1) * n - bf, 0)
            self.last_loud, self.last_hold = -(1 << 40), nxt - 1
            self.last_strong, self.act_start = dec["last_strong"], nxt
            self.st["holds"] += 1
        elif p["probe_period_frames"] > 0 and nxt - self.standby_since >= p["probe_period_frames"]:
            if self.priority or self.tokens >= p["probe_frames"] * p["budget_rate_den"]:
                self.state, self.seg_reason = ACTIVE, REASON_PROBE
                self.seg_start = max(self.prev_end, nxt * n)
                self.min_end = nxt + p["probe_frames"]
                self.last_loud = self.last_hold = self.last_strong = -(1 << 40)
                self.act_start = nxt
                self.st["probes"] += 1
            else:
                self.standby_since = nxt               # skip this probe, try one period later

    # ---------------------------------------------------------------- api
    def push_energy(self, E: int, clipped: bool = False, hold: bool = False) -> list:
        """One frame given as its energy (sum of squares of the 320 int16 samples)."""
        out = []
        self.st["frames"] += 1
        if self.state == ACTIVE:
            self._active_frame(E, clipped, hold, out)
            self._env_frame(E, clipped, out)
            self.f += 1
            if self.state == STANDBY:
                self.run, self.run_loud, self.run_rel = 0, False, False
        else:
            self.pend.append((E, clipped, hold))
            if (self.f + len(self.pend)) % self.p["block_frames"] == 0:
                self._block_end(out)
        return out

    def push(self, frame, hold: bool = False) -> list:
        x = np.asarray(frame, np.int16).astype(np.int64)
        assert len(x) == self.p["frame_samples"]
        return self.push_energy(int(np.dot(x, x)), bool(np.any(np.abs(x) >= self.p["clip_level"])), hold)

    def flush(self) -> list:
        """End of stream: an open segment is closed with flag OPEN (pending STANDBY
        frames of a partial block are dropped, as in firmware they are not processed yet)."""
        out = []
        if self.state == ACTIVE:
            self._close(self.f, SEG_OPEN, out)
        return out


def frame_stats(pcm16, frame: int = 320, clip_level: int = 32767):
    """Per-frame (E, clipped) for a whole int16 signal (trailing partial frame dropped)."""
    x = np.asarray(pcm16, np.int16)
    m = len(x) // frame
    x = x[:m * frame].reshape(m, frame).astype(np.int64)
    return (x * x).sum(1), (np.abs(x) >= clip_level).any(1)


def run(pcm16, cfg: dict | None = None, hold=None, priority: bool = False, p: dict | None = None) -> Power:
    p = p or params_from_cfg(cfg or load_config())
    pw = Power(dict(p), priority=priority)
    E, C = frame_stats(pcm16, p["frame_samples"], p["clip_level"])
    for i in range(len(E)):
        pw.push_energy(int(E[i]), bool(C[i]), bool(hold[i]) if hold is not None else False)
    pw.flush()
    return pw


def run_energy(E, C=None, hold=None, priority=False, p=None) -> Power:
    pw = Power(dict(p or params_from_cfg(load_config())), priority=priority)
    for i in range(len(E)):
        pw.push_energy(int(E[i]), bool(C[i]) if C is not None else False, bool(hold[i]) if hold is not None else False)
    pw.flush()
    return pw


# --------------------------------------------------------------- packets
_ENV_HDR = struct.Struct("<BBBBI")
_SEG = struct.Struct("<BBBBII")


def env_records_per_packet(max_payload: int = 244) -> int:
    return min(255, (max_payload - _ENV_HDR.size) // 4)


def pack_env(records, period_frames: int) -> bytes:
    """ENV (kind 0x05): u8 kind | u8 version | u8 period_frames | u8 n | u32 first_sample,
    then n x (i8 max_db, i8 mean_db, i8 floor_db, u8 flags); records are consecutive."""
    assert 0 < len(records) <= 255
    b = _ENV_HDR.pack(KIND_ENV, VERSION, period_frames, len(records), records[0].first_sample & 0xFFFFFFFF)
    return b + b"".join(struct.pack("<bbbB", r.max_db, r.mean_db, r.floor_db, r.flags) for r in records)


def unpack_env(b: bytes) -> dict:
    kind, ver, per, n, first = _ENV_HDR.unpack_from(b)
    assert kind == KIND_ENV and ver == VERSION
    recs = [struct.unpack_from("<bbbB", b, _ENV_HDR.size + 4 * i) for i in range(n)]
    return {"period_frames": per, "first_sample": first, "records": recs}


def pack_seg(s: Segment) -> bytes:
    """SEG (kind 0x06): u8 kind | u8 version | u8 reason | u8 flags | u32 start | u32 end.
    Sent when an ACTIVE segment ends: FEAT frames exist for [start, end); outside them
    the collar was in STANDBY (ENV records still cover every second)."""
    return _SEG.pack(KIND_SEG, VERSION, s.reason, s.flags, s.start & 0xFFFFFFFF, s.end & 0xFFFFFFFF)


def unpack_seg(b: bytes) -> dict:
    kind, ver, reason, flags, s, e = _SEG.unpack(b)
    assert kind == KIND_SEG and ver == VERSION
    return {"reason": reason, "flags": flags, "start": s, "end": e}
