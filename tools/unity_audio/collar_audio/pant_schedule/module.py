"""Research only. All time intervals use global samples at 16 kHz, end exclusive."""

from pathlib import Path
import os
import numpy as np
from scipy.special import softmax

RATE = 16000
WINDOW = 2 * RATE
WEIGHTS = Path(os.environ.get("COLLAR_HEADS", "private/heads"))


class Head:
    def __init__(self, path):
        with np.load(path, allow_pickle=False) as z:
            self.mean, self.scale, self.weight, self.bias = (
                z[k] for k in ("mean", "scale", "weight", "bias")
            )
            self.threshold = float(z["threshold"])
            self.fold = int(z["fold"])

    def score(self, x):
        x = np.asarray(x)
        if x.shape[-1] != 384 or not np.isfinite(x).all():
            raise ValueError("CED-tiny W2 embedding")
        return softmax(
            ((x - self.mean) / self.scale) @ self.weight.T + self.bias, axis=-1
        )[..., 1]


class Detector:
    def __init__(self, fold=None, weights=WEIGHTS):
        self.heads = [
            Head(weights / f"fold{k}.npz")
            for k in (range(1, 6) if fold is None else [fold])
        ]

    def classify(self, e):
        p = [float(h.score(e)) for h in self.heads]
        votes = sum(s >= h.threshold for s, h in zip(p, self.heads))
        return dict(
            score=sum(p) / len(p),
            votes=votes,
            pant=bool(votes > len(p) // 2),
            heads=len(p),
        )

    def segment(self, recording, origin, first_sample, pcm, encode):
        if (
            origin not in ("continuous", "acoustic", "recovery")
            or type(first_sample) != int
            or first_sample < 0
            or pcm.ndim != 1
            or pcm.dtype != np.int16
        ):
            raise ValueError("origin, sample offset, mono 16 kHz int16 required")
        for start in range(
            first_sample + (-first_sample) % RATE,
            first_sample + len(pcm) - WINDOW + 1,
            RATE,
        ):
            wave = (
                pcm[start - first_sample : start - first_sample + WINDOW].astype(
                    "float32"
                )
                / 32768
            )
            yield dict(
                recording=recording,
                origin=origin,
                start=start,
                end=start + WINDOW,
                available_after=start + WINDOW,
                **self.classify(encode(wave)),
            )


def events(rows):
    """Merge consecutive positive center cells. Never bridge skipped windows."""
    result = []
    last = -1
    for r in rows:
        start = r["start"]
        if start <= last or start % RATE:
            raise ValueError("unordered grid")
        last = start
        if not r["pant"]:
            continue
        a = start / RATE + 0.5
        if result and result[-1]["end"] == a:
            result[-1]["end"] = a + 1
            result[-1]["peak"] = max(result[-1]["peak"], r["score"])
        else:
            result.append(
                dict(start=a, end=a + 1, first_available=a + 1.5, peak=r["score"])
            )
    return result


class SharedW2:
    """One precomputed, trusted Model A W2 slot per stream. No future reads."""

    def __init__(self, version, encode):
        self.version = version
        self.encode = encode
        self.slot = None
        self.hits = self.calls = 0

    def offer(self, version, recording, start, wave, embedding, available):
        if (
            version != self.version
            or wave.dtype != np.float32
            or wave.shape != (WINDOW,)
            or embedding.shape != (384,)
            or available < start + WINDOW
        ):
            raise ValueError("incompatible W2 artifact")
        self.slot = (recording, start, wave.copy(), embedding.copy(), available)

    def get(self, recording, start, wave, now):
        if now < start + WINDOW or wave.shape != (WINDOW,) or wave.dtype != np.float32:
            raise ValueError("invalid or incomplete window")
        if self.slot is not None:
            key, a, x, e, ready = self.slot
            if (
                key == recording
                and a == start
                and ready <= now
                and np.array_equal(x, wave)
            ):
                self.hits += 1
                return e.copy()
        self.calls += 1
        return self.encode(wave)
