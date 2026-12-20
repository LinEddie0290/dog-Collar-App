"""Local TCP, UTF-8 newline-delimited JSON. One connection per session."""

import argparse, json, socketserver
from pathlib import Path
from .control import Unified
from .power import DEFAULT, validate


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(30)
        session = None
        while True:
            line = self.rfile.readline(16385)
            if not line:
                return
            try:
                if len(line) > 16384 or not line.endswith(b"\n"):
                    raise ValueError("packet length")
                r = json.loads(line)
                if not isinstance(r, dict) or r.get("v") != 1:
                    raise ValueError("version")
                if session is None:
                    if r["type"] != "open":
                        raise ValueError("open required")
                    session = Unified(
                        r,
                        r.get("capture", "acoustic"),
                        r.get("schedule", "off"),
                        self.server.encode,
                        self.server.power,
                    )
                    response = dict(type="ready", **session.ids)
                elif r["type"] == "frame":
                    response = dict(type="state", **session.push(r))
                else:
                    raise ValueError("frame required")
                self.wfile.write(
                    (json.dumps(dict(v=1, **response), allow_nan=False) + "\n").encode()
                )
            except (ValueError, TypeError, KeyError, OverflowError) as e:
                self.wfile.write(
                    (json.dumps(dict(v=1, type="error", reason=str(e))) + "\n").encode()
                )
                return


class Server(socketserver.TCPServer):
    allow_reuse_address = True

    def __init__(self, port, encode=None, power=DEFAULT):
        self.encode = encode
        self.power = validate(power)
        super().__init__(("127.0.0.1", port), Handler)


def encoder():
    from .research import load_encoder

    return load_encoder()


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--port", type=int, default=18761)
    p.add_argument("--research", action="store_true")
    p.add_argument("--power", type=Path)
    args = p.parse_args()
    with Server(
        args.port,
        encoder() if args.research else None,
        json.loads(args.power.read_text()) if args.power else DEFAULT,
    ) as server:
        print(server.server_address, flush=True)
        server.serve_forever()
