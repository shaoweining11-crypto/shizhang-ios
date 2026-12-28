"""Exercise iOS -> disposable CSV/XLSX server -> iOS without network access."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

here = Path(__file__).resolve().parent
app = here.parent / "Shizhang"
sys.path.insert(0, str(here.parents[1] / "ledger-server" / "server"))
os.environ["LEDGER_OFFLINE"] = "1"
from ledger_server import Ledger

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    binary = root / "payment"
    sources = [app / (file + ".swift") for file in ("Models", "LocalBook", "DriveCodec", "ServerSession")]
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library",
                    "-module-cache-path", root / "modules", *sources,
                    here / "PaymentTests.swift", "-o", binary], check=True)
    book = Ledger(root)
    book.initialize()
    path = book.OUT / "Personal Ledger.json"
    payload = json.loads(subprocess.check_output([binary, path, "0"]))
    status, _, sid = book.append_entry(payload)
    assert status == "appended"
    book.rebuild()
    for stage in ("1", "2"):
        change = json.loads(subprocess.check_output([binary, path, stage, sid]))
        book.update_entry(change)
    subprocess.run([binary, path, "3"], check=True)
    print("PASS: card, cash and clearing round-trip through CSV, XLSX and server JSON")
