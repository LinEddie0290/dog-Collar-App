"""Local JSON API and command line interface. SQLite append-only transactions per dog."""

from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlsplit, parse_qs
import sys, json, sqlite3, argparse
from mm import minute_profile, report, unique, check, digest
from engine import encode, VERSION


class History:
    def __init__(self, path):
        self.db = sqlite3.connect(path)
        self.db.execute(
            "create table if not exists journal(seq integer primary key,dog text,token text,payload text,unique(dog,token))"
        )

    def read(self, dog):
        data = None
        for (line,) in self.db.execute(
            "select payload from journal where dog=? order by seq", (dog,)
        ):
            batch = json.loads(line)
            if data is None:
                data = batch
                continue
            for k, id in [
                ("observations", "id"),
                ("events", "event_id"),
                ("motion", "id"),
                ("corrections", "revision_id"),
                ("edits", "revision_id"),
            ]:
                if k in batch:
                    data[k] = unique(data.get(k, []) + batch[k], id)
            if "date" in batch and batch["date"] >= data["date"]:
                data["date"] = batch["date"]
                data.pop("as_of", None)
                if "as_of" in batch:
                    data["as_of"] = batch["as_of"]
        if not data:
            raise KeyError("dog")
        return data

    def append(self, dog, batch, when=None):
        with self.db:
            self.db.execute("begin immediate")
            first = not self.db.execute(
                "select 1 from journal where dog=?", (dog,)
            ).fetchone()
            check(batch.get("schema_version", VERSION) == VERSION, "VERSION")
            if first:
                check(batch["profile"]["dog_id"] == dog, "DOG")
                for field in ("observations", "events", "corrections", "date"):
                    check(field in batch, "SNAPSHOT")
            if "profile" in batch:
                check(batch["profile"]["dog_id"] == dog, "DOG")
                if not first:
                    check(batch["profile"] == self.read(dog)["profile"], "PROFILE")
            self.db.execute(
                "insert or ignore into journal(dog,token,payload) values(?,?,?)",
                (dog, digest(batch), encode(batch)),
            )
            d = self.read(dog)
            ids = [
                r["revision_id"] for k in ("edits", "corrections") for r in d.get(k, [])
            ]
            check(len(ids) == len(set(ids)), "REVISION")
            return report(d, when)


class Api(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, data, code=200):
        body = encode(data).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def handle_request(self, write):
        try:
            parts = urlsplit(self.path)
            q = parse_qs(parts.query)
            path = parts.path.strip("/")
            dog = q["dog"][0]
            when = q.get("date", [None])[0]
            db = self.server.history
            check(
                self.headers.get("Host")
                in [
                    f"{host}:{self.server.server_port}"
                    for host in ["localhost", "127.0.0.1"]
                ],
                "HOST",
            )
            if write:
                check(
                    self.headers.get_content_type() == "application/json"
                    and 0 < int(self.headers["Content-Length"]) <= 32000000,
                    "BODY",
                )
                data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                if path == "import":
                    check(
                        not data.get("corrections") and not data.get("edits"), "IMPORT"
                    )
                    batch = data
                else:
                    check(
                        path in ["correction", "undo"]
                        and (path == "undo") == (data["action"] == "undo"),
                        "PATH",
                    )
                    check(data.get("role", "owner") == "owner", "ROLE")
                    batch = {"corrections" if "event_id" in data else "edits": [data]}
                return self.reply(db.append(dog, batch, when))
            if path == "minutes":
                d = db.read(dog)
                return self.reply(minute_profile(d, when or d["date"]))
            result = report(db.read(dog), when)
            return self.reply(
                dict(
                    daily=result,
                    baseline=result["sections"],
                    weekly=result["weekly"],
                    monthly=result["monthly"],
                    coverage=result["daily"]["coverage"],
                    evidence=result["daily"],
                    revision=result["revision"],
                )[path]
            )
        except (
            ValueError,
            KeyError,
            TypeError,
            AttributeError,
            IndexError,
            OverflowError,
            AssertionError,
        ):
            self.reply({"error": "invalid request or unknown record"}, code=400)

    def do_GET(self):
        self.handle_request(False)

    def do_POST(self):
        self.handle_request(True)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("command", choices=["serve", "report", "import", "correct", "undo"])
    p.add_argument("--port", type=int, default=8789)
    p.add_argument("--db", default="multi.sqlite")
    p.add_argument("--dog")
    p.add_argument("--date")
    a = p.parse_args()
    if a.command != "serve" and not a.dog:
        p.error("--dog is required")
    db = History(a.db)
    if a.command == "serve":
        server = HTTPServer(("127.0.0.1", a.port), Api)
        server.history = db
        server.serve_forever()
    elif a.command == "report":
        print(encode(report(db.read(a.dog), a.date)))
    else:
        data = json.load(sys.stdin)
        if a.command == "import":
            check(not data.get("corrections") and not data.get("edits"), "IMPORT")
        else:
            check((a.command == "undo") == (data["action"] == "undo"), "ACTION")
            data = {"corrections" if "event_id" in data else "edits": [data]}
        print(encode(db.append(a.dog, data, a.date)))
