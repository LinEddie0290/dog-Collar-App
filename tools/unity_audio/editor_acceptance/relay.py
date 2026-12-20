"""Receive Unity's existing /imu stream. Return results on a separate local socket."""

import argparse, hashlib, json, socket, socketserver, time, uuid, wave, shutil
from pathlib import Path

import numpy as np
from websockets.sync.client import connect
from collar_audio.integration.example import frames

MODES = {
    "acoustic": ("acoustic", "off"),
    "dual": ("dual", "off"),
    "P3": ("acoustic", "P3"),
    "P4": ("acoustic", "P4"),
    "post10": ("post10", "P3"),
}


def line(obj):
    return (json.dumps(obj, allow_nan=False) + "\n").encode()


def relay(request, assets, logs, emit, ws_port=8765, tcp_port=18761):
    name = request["scene"]
    capture, plan = MODES[request["mode"]]
    if name not in ("bark", "silent", "pant", "weak", "noise"):
        raise ValueError("unknown WAV scene")
    p = assets / (name + ".wav")
    source = dict(file=p.name, wav_sha256=hashlib.sha256(p.read_bytes()).hexdigest())
    manifest = assets / "sources.json"
    if (
        manifest.is_file()
        and json.loads(manifest.read_text())[name]["wav_sha256"] != source["wav_sha256"]
    ):
        raise ValueError("WAV does not match local manifest")
    with wave.open(str(p)) as wav:
        if wav.getparams()[:3] != (1, 2, 16000) or wav.getnframes() != 800000:
            raise ValueError("expected 50 s mono 16 kHz PCM16 WAV")
        pcm = np.frombuffer(wav.readframes(wav.getnframes()), dtype="<i2")
        if len(pcm) != 800000:
            raise ValueError("truncated WAV")
    ids = dict(scene_id=name, device_id="virtual-front", session_id=uuid.uuid4().hex)
    path = logs / ids["session_id"]
    path.mkdir(parents=True)
    shutil.copyfile(p, path / "cycle.wav")
    (path / "session.json").write_bytes(
        line(dict(**ids, request=request, source=source, verified_editor=False))
    )
    seq = 0
    calls = 0
    with (path / "input.jsonl").open("ab") as raw, (path / "output.jsonl").open(
        "ab"
    ) as record, socket.create_connection(
        ("127.0.0.1", tcp_port), timeout=10
    ) as tcp, tcp.makefile(
        "rwb"
    ) as io, connect(
        f"ws://127.0.0.1:{ws_port}/imu",
        proxy=None,
        open_timeout=5,
        close_timeout=2,
        ping_interval=None,
    ) as ws:

        def get():
            pkt = json.loads(ws.recv(timeout=20))
            raw.write(line(dict(rx_ns=time.time_ns(), packet=pkt)))
            raw.flush()
            if pkt["v"] != 1:
                raise ValueError("version")
            return pkt

        def send(msg):
            io.write(line(msg))
            io.flush()
            reply = json.loads(io.readline())
            if reply.get("session_id") != ids["session_id"]:
                raise ValueError(str(reply))
            return reply

        hello = get()
        if any(
            hello.get(k) != v
            for k, v in dict(
                type="hello",
                fs_hz=100,
                sensor="front",
                acc_unit="g",
                gyro_unit="deg/s",
                data="generated",
            ).items()
        ):
            raise ValueError("expected generated front 100Hz g/deg-s")
        if (
            send(dict(v=1, type="open", capture=capture, schedule=plan, **ids))["type"]
            != "ready"
        ):
            raise ValueError("ready")
        while True:
            pkt = get()
            if pkt["type"] == "end":
                if not seq:
                    raise ValueError("empty stream")
                done = dict(type="end", frames=seq * 5, ced_calls=calls, **ids)
                record.write(line(done))
                emit(done)
                return path
            if pkt["type"] == "label":
                continue
            if (
                pkt["type"] != "imu"
                or pkt["seq"] != seq
                or len(pkt["rows"]) != 10
                or any(
                    r[0] != (seq * 10 + i) * 10000 for i, r in enumerate(pkt["rows"])
                )
            ):
                raise ValueError(
                    "IMU sequence or clock gap, reconnect with new session"
                )
            offset = (seq * 1600) % len(pcm)
            for f in frames(pkt, pcm[offset : offset + 1600], ids, "g", "deg/s"):
                t = time.perf_counter_ns()
                s = send(f)
                ms = (time.perf_counter_ns() - t) / 1e6
                if s["type"] != "state" or s["timestamp_us"] != f["timestamp_us"]:
                    raise ValueError("state clock")
                calls = s["ced_calls"]
                s.update(
                    tcp_ms=ms,
                    source_pc_ms=pkt["pc_ms"],
                    pcm_offset=(s["timestamp_us"] // 20000 - 1) * 320 % len(pcm),
                    rx_ms=time.time_ns() // 1000000,
                )
                record.write(line(s))
                record.flush()
                emit(s)
            seq += 1


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(15)

        def emit(x):
            self.wfile.write(line(x))

        try:
            request = json.loads(self.rfile.readline(2048))
            relay(request, self.server.assets, self.server.logs, emit)
        except Exception as e:
            print("Incomplete session:", str(e), flush=True)
            try:
                emit(dict(type="error", reason=str(e)))
            except OSError:
                pass


class Local(socketserver.TCPServer):
    allow_reuse_address = True


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("wav_dir", type=Path)
    parser.add_argument("log_dir", type=Path)
    args = parser.parse_args()
    if not args.wav_dir.is_dir():
        parser.error("WAV directory missing")
    with Local(("127.0.0.1", 18762), Handler) as server:
        server.assets, server.logs = args.wav_dir, args.log_dir
        print(server.server_address, flush=True)
        server.serve_forever()
