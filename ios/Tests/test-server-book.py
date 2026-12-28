"""Measure serial and parallel opens against a delayed loopback fixture."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
import json
import subprocess
import tempfile
import time

here = Path(__file__).resolve().parent
app = here.parent / "Shizhang"
requests = {}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        mode = (folder / "mode").read_text()
        requests.setdefault(mode, []).append(self.path)
        assert self.path == "/api/entries" and mode == "lost"
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert body["request_id"] == self.headers["X-Request-ID"]
        (folder / "operation").write_text(body["request_id"])
        self.send_response(503)
        self.end_headers()

    def do_GET(self):
        mode = (folder / "mode").read_text()
        requests.setdefault(mode, []).append(self.path)
        assert self.headers["Authorization"] == "Bearer " + "x" * 43
        status = 200
        version = "v1" if mode in ("baseline", "cold", "warm") else "v2"
        if self.path.startswith("/api/requests/"):
            assert self.path == "/api/requests/" + (folder / "operation").read_text()
            status = 503 if mode == "lost" else 200
            data = json.dumps(dict(ok=True, status="appended", version="v3", sid="1234567890abcdef", count=2001)).encode()
        elif self.path == "/api/me":
            status = {"revoked": 401, "legacy": 404}.get(mode, 200)
            data = json.dumps(dict(username="bob" if mode == "new-user" else "alice",
                                   kind="read", admin=False)).encode()
        elif self.path == "/api/ledger?meta=1":
            status = {"denied": 403, "offline": 503}.get(mode, 200)
            meta = dict(version="v2" if mode in ("changed", "changed-live", "unchanged-live") else "v1", count=10 if mode == "wrong-count" else 2000)
            if mode in ("warm", "slow", "changed-live") and self.headers.get("X-Include-Identity") == "1":
                meta["identity"] = dict(username="alice", kind="full" if mode == "slow" else "read", admin=False)
            data = json.dumps(meta).encode()
        elif self.path == "/api/index":
            data = json.dumps(dict(version="v1", count=0, entries={})).encode()
        else:
            assert self.path == "/api/ledger"
            data = (folder / "ledger").read_bytes()
        time.sleep(7.5 if mode == "slow" and "meta" in self.path else 0.15)
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("X-Ledger-Version", version)
        self.end_headers()
        self.wfile.write(data)

with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    binary = folder / "test"
    sources = [app / (name + ".swift") for name in
               ("Models", "LocalBook", "DriveCodec", "ServerSession", "ServerBook", "BookStore",
                "DriveFile", "DriveSession", "BookBackup", "ReceiptParser", "ReceiptRecognizer")]
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-O", "-parse-as-library",
                    "-module-cache-path", folder / "modules", *sources,
                    here / "ServerBookTests.swift", "-o", binary], check=True)
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            subprocess.run([binary, folder, "http://127.0.0.1:%d" % server.server_port], check=True)
        finally:
            server.shutdown()
    assert sorted(requests["cold"]) == ["/api/ledger", "/api/me"]
    assert requests["warm"] == ["/api/ledger?meta=1"]
    assert requests["slow"] == ["/api/ledger?meta=1", "/api/index"], requests
    assert requests["changed-live"] == ["/api/ledger?meta=1", "/api/ledger"]
    assert requests["unchanged-live"] == ["/api/ledger?meta=1"]
    assert not requests.get("damaged-pending")
    assert len(requests["lost"]) == 2 and requests["recovered"] == requests["lost"][1:]
    print("PASS: encrypted packed fields, manual refresh and lost response recovery across restart")
    print("PASS: unchanged ledger skipped full download, changed ledger refreshed exactly once")
