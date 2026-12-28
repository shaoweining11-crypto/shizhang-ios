"""Run the real Swift store against a disposable multi-user loopback ledger."""
from pathlib import Path
import subprocess
import sys
import tempfile
import threading

here = Path(__file__).resolve().parent
app = here.parent / "Shizhang"
sys.path.insert(0, str(here.parents[1] / "ledger-server"))
from accept import accounts, migrate, password, seed, server

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    binary = root / "payment-sync"
    sources = [app / (name + ".swift") for name in
               ("Models", "LocalBook", "DriveCodec", "ServerSession", "ServerBook", "BookStore",
                "DriveFile", "DriveSession", "BookBackup", "ReceiptParser", "ReceiptRecognizer")]
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library",
                    "-module-cache-path", root / "modules", *sources,
                    here / "PaymentSyncTests.swift", "-o", binary], check=True)
    server.ROOT = root
    seed(root)
    migrate(root, accounts.hash_password(password))
    with server.Server(("127.0.0.1", 0), server.Handler) as service:
        threading.Thread(target=service.serve_forever, daemon=True).start()
        try:
            subprocess.run([binary, "http://127.0.0.1:%d" % service.server_port, root], check=True)
        finally:
            service.shutdown()
