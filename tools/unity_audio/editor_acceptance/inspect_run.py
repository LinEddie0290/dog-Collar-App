"""Report measurements without declaring an Editor run from server logs alone."""

import csv, json, sys
from pathlib import Path
import numpy as np


def inspect(path, ui=None):
    session = json.loads((path / "session.json").read_text())
    delays = []
    timings = []
    model = []
    transitions = []
    previous = None
    ended = False
    with (path / "output.jsonl").open() as f:
        for i, line in enumerate(f):
            msg = json.loads(line)
            assert msg["session_id"] == session["session_id"] and not ended
            if msg["type"] == "end":
                ended = msg["frames"] == i
                continue
            assert msg["timestamp_us"] == (i + 1) * 20000
            timings.append(msg["tcp_ms"])
            if msg["model_running"]:
                model.append(msg["tcp_ms"])
            if previous != msg["mode"]:
                transitions.append((msg["timestamp_us"], msg["mode"]))
                previous = msg["mode"]
    if ui:
        with ui.open() as f:
            for i, r in enumerate(csv.DictReader(f, delimiter="\t")):
                assert (
                    r["session"] == session["session_id"]
                    and int(r["t_us"]) == (i + 1) * 20000
                )
                delays.append(int(r["ui_update_ms"]) - int(r["source_pc_ms"]))

    def pct(v):
        return np.percentile(v, [50, 95, 99]).tolist() if v else None

    return dict(
        session=session["session_id"],
        request=session["request"],
        matched_end=ended,
        seconds=len(timings) * 0.02,
        transitions=transitions,
        tcp_ms=pct(timings),
        model_frame_tcp_ms=pct(model),
        ui_update_ms=pct(delays),
        ui_rows=len(delays),
        editor_acceptance="REQUIRES_MANUAL_EVIDENCE",
    )


if __name__ == "__main__":
    print(json.dumps(inspect(*map(Path, sys.argv[1:])), indent=2))
