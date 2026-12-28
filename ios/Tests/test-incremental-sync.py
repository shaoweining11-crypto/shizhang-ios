"""Loopback-only app/server integration. No production files or external requests."""
import json
import hashlib
import os
from collections import defaultdict
from datetime import date, timedelta
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
from unittest.mock import patch

here = Path(__file__).resolve().parent
repo = here.parents[1]
sys.path.insert(0, str(repo / "ledger-server"))
from accept import accounts, migrate, password, seed, server
import archive_builder
from ledger_ext import _canonical


def run(target, binary):
    with tempfile.TemporaryDirectory() as tmp:
        root = server.ROOT = Path(tmp).resolve()
        seed(root)
        migrate(root, accounts.hash_password(password))
        calls = defaultdict(list)
        outcomes = []
        retry_ids = []
        phase = root / "phase"
        rates = archive_builder._rates

        def add_quotes(*args, **kwargs):
            # A nonempty prefix larger than the Swift verification buffer,
            # then a short daily update. Never contact an external FX source.
            original = rates(*args, **kwargs)
            rows = list(original.rows)
            n = 1024 if not rows else 3
            for _ in range(n):
                day = date(2020, 1, 1) + timedelta(days=len(rows))
                rows.append(dict(id=len(rows)+1, date=day.isoformat(), currency="CNY", base="USDT", rate="0.149"))
            values = _canonical(rows)
            return archive_builder._Rates(original.source, rows, values, hashlib.sha256(values).hexdigest(), False)

        class Fixture(server.Handler):
            def prepare_response(self):
                if self.command == "POST" and phase.read_text() in ("lost-before-commit", "manual-retry"):
                    retry_ids.append(self.headers.get("X-Request-ID"))
                if phase.read_text() == "denied":
                    return self._send(403, {"error": "simulated denial"})
                if phase.read_text() == "lost-before-commit" and self.command == "POST":
                    self.close_connection = True
                    return self._send(503, {"error": "simulated failure"})
                if self.path == "/api/events" and phase.read_text() == "fallback":
                    self.close_connection = True
                    return self._send(503, {"error":"simulated interruption"})
                if phase.read_text().startswith("rate-") and self.command == "POST":
                    with patch.object(archive_builder, "_rates", add_quotes):
                        return super().prepare_response()
                super().prepare_response()

            def flush_response(self):
                stage = phase.read_text()
                status, data, mime, headers = self.response
                path = self.path.split("?")[0][5:]
                if path.startswith("requests/"):
                    path = "requests"
                outcomes.append((stage, self.command, path, status))
                kind = ""
                if headers.get("X-Ledger-Version"):
                    doc = json.loads(data)
                    kind = "delta" if "delta" in doc else "full"
                    if headers.get("X-Sync-Context"):
                        assert doc["context"]["version"] == headers["X-Ledger-Version"]
                        assert doc["context"]["count"] == int(headers["X-Ledger-Count"])
                        assert "identity" in doc["context"] and "paymentMethods" in doc["context"]
                        kind = "context-" + kind
                        if stage == "stripped-header":
                            del headers["X-Sync-Context"]
                        if stage in ("context-open", "damaged-context", "mismatched-receipts"):
                            if stage == "mismatched-receipts":
                                headers["X-Receipts-Version"] = doc["context"]["receipts_version"] = "bad-revision"
                            else:
                                del doc["context"]["identity"]
                            self.response = status, _canonical(doc), mime, headers
                        if stage == "batch-read":
                            assert len(doc["delta"]["deleted"]) == 1
                            assert len(doc["delta"]["changed"]) == 4
                    if stage.startswith("broken") and "delta" in doc:
                        doc["delta"]["digest"] = "0" * 64
                        self.response = status, json.dumps(doc).encode(), mime, headers
                    if stage == "rate-damaged" and "delta" in doc:
                        # Pass the outer checksum but fail the independently
                        # authenticated rate table. Only a read may be retried.
                        doc["delta"]["rates_append"][0]["rate"] = "0.999"
                        doc["sha256"] = hashlib.sha256(_canonical(doc["delta"])).hexdigest()
                        self.response = status, _canonical(doc), mime, headers
                if stage == "receipt" and path == "entries/with-receipt":
                    assert self.headers["Content-Type"].startswith("multipart/form-data")
                calls[stage].append((self.command, path, kind))
                # Freeze one already-built response outside the publication
                # lock. The writer must be able to advance while it is delayed.
                if stage in ("burst", "overlap") and kind == "context-delta":
                    ready = root / (stage + "-ready")
                    if not ready.exists():
                        ready.touch()
                        deadline = time.monotonic() + 10
                        while not (root / (stage + "-release")).exists():
                            if time.monotonic() > deadline:
                                raise TimeoutError("test reader did not release the pinned reply")
                            time.sleep(.005)
                if stage == "lost-after-commit" and self.command == "POST":
                    assert status == 200
                    self.close_connection = True
                    return
                if stage == "drop-history":
                    with server.incremental._guard:
                        server.incremental._history.clear()
                super().flush_response()

        with server.Server(("127.0.0.1", 0), Fixture) as service:
            threading.Thread(target=service.serve_forever, daemon=True).start()
            try:
                subprocess.run([binary, "http://127.0.0.1:%d" % service.server_port, root], check=True)
            except subprocess.CalledProcessError:
                print("Failed stage:", phase.read_text(), "recent calls:", outcomes[-10:],
                      "committed count:", server.Ledger(root / "users/1").metadata()[1], file=sys.stderr)
                raise
            finally:
                service.shutdown()
        for stage, method in [("receipt", "POST"), ("edit", "PUT"), ("refund", "POST"), ("delete", "DELETE"), ("replace", "PUT")]:
            assert calls[stage] == [(method, "entries/with-receipt" if stage == "receipt" else "entries", "delta")], calls
        meta = ("GET", "ledger", "")
        change = ("GET", "ledger", "context-delta")
        initial = ("GET", "ledger", "context-full")
        full = ("GET", "ledger", "full")
        assert calls["open"] == [initial, initial], calls
        assert calls["context-open"][0] == initial and sorted(calls["context-open"][1:]) == [
            ("GET", "me", ""), ("GET", "payment-methods", "")], calls
        assert calls["denied"] == [meta], calls
        assert not calls["blocked-intent"], calls
        assert calls["peer"] == calls["restart"] == [change], calls
        assert calls["receipt-revision"] == calls["batch-read"] == [change], calls
        assert calls["stripped-header"] == [change, meta, full], calls
        assert calls["mismatched-receipts"] == [change, full], calls
        assert calls["damaged-context"] == [change, meta, ("GET", "sync", "delta")], calls
        lookup = ("GET", "requests", "")
        assert calls["lost-after-commit"] == [("POST", "entries", "delta"), lookup, full], calls
        assert calls["lost-before-commit"] == [("POST", "entries", ""), lookup], calls
        assert calls["recover-after-loss"] == [meta, full], calls
        assert len(retry_ids) == 2 and retry_ids[0] and retry_ids[0] == retry_ids[1]
        assert calls["manual-retry"] == [lookup, ("POST", "entries", "delta")], calls
        assert calls["broken-inline"] == [("POST","entries","delta"), full], calls
        assert calls["broken-peer"] == [change, full], calls
        assert calls["gap"] == [initial], calls
        assert ("GET","events","") in calls["fallback"] and change in calls["fallback"], calls
        assert calls["stream"].count(change) == 2 and meta not in calls["stream"], calls
        for stage, count in [("burst", 7), ("overlap", 2)]:
            assert calls[stage].count(change) == 2, (stage, calls[stage])
            assert calls[stage].count(("POST", "entries", "delta")) == count, (stage, calls[stage])
            assert len(calls[stage]) == count + 2, (stage, calls[stage])
        assert calls["nochange"] == [meta], calls
        assert calls["rate-first"] == calls["rate-next"] == [("POST","entries","delta"), change], calls
        assert calls["rate-damaged"] == [("POST","entries","delta"), full], calls
        assert calls["stale"][-2:] == [meta, full], calls
        assert not any(route == "index" for group in calls.values() for _, route, _ in group), calls
        raw = server.Ledger(root / "users/1").ledger_version_count()[2]
        rows = json.loads(raw)["payload"]["tables"]["transactions"]
        assert len({row["merchant"] for row in rows}) == len(rows)
        assert len(rows) == 1 + sum((command == "POST") - (command == "DELETE")
                                    for _, command, _, status in outcomes if status == 200)
        print("PASS", target, "one request per open, mutation and sync, verified FX append, safe read-only fallback")


with tempfile.TemporaryDirectory() as work:
    for target in sys.argv[1:] or ("ios", "macos"):
        assert target in ("ios", "macos")
        app = repo / target / "Shizhang"
        sources = [app / (name + ".swift") for name in
                   ("Models", "LocalBook", "DriveCodec", "ServerSession", "ServerBook", "BookStore",
                    "DriveFile", "DriveSession", "BookBackup", "ReceiptParser", "ReceiptRecognizer")]
        binary = Path(work) / ("sync-" + target)
        subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library",
                        "-module-cache-path", Path(work) / "modules", *sources,
                        here / "IncrementalSyncTests.swift", "-o", binary], check=True)
        for _ in range(int(os.environ.get("SYNC_TEST_RUNS", "1"))):
            run(target, binary)
