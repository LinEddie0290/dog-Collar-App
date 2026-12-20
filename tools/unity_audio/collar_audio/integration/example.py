"""Unity v1 IMU batch and aligned PCM to controller frames."""

import math
import numpy as np

UNITS = {"g": 9.80665, "m/s2": 1.0, "deg/s": math.pi / 180, "rad/s": 1.0}


def frames(packet, pcm, ids, acc_unit, gyro_unit):
    if (
        packet.get("type") != "imu"
        or packet.get("v") != 1
        or acc_unit not in ("g", "m/s2")
        or gyro_unit not in ("deg/s", "rad/s")
    ):
        raise ValueError("Unity packet")
    rows = np.asarray(packet["rows"], dtype=float)
    if (
        rows.ndim != 2
        or rows.shape[1] != 7
        or len(rows) % 2
        or len(pcm) != len(rows) * 160
    ):
        raise ValueError("aligned batch")
    rows = rows * np.array([1] + [UNITS[acc_unit]] * 3 + [UNITS[gyro_unit]] * 3)
    for j in range(0, len(rows), 2):
        yield dict(
            v=1,
            type="frame",
            **ids,
            timestamp_us=int(rows[j, 0]) + 20000,
            imu=rows[j : j + 2].tolist(),
            pcm=pcm[160 * j : 160 * j + 320].tolist()
        )
