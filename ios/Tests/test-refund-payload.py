"""Offline Swift request -> legacy monthly parser. All rows are synthetic."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

here = Path(__file__).resolve().parent
app = here.parent / "Shizhang"
sys.path.insert(0, str(here.parents[1]))
from finance import cloud

with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp) / "refund-tests"
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library",
                    "-module-cache-path", Path(tmp) / "Modules",
                    app / "Models.swift", app / "LocalBook.swift", app / "ServerSession.swift",
                    here / "RefundPayloadTests.swift", "-o", binary], check=True)
    cases = json.loads(subprocess.check_output([binary]))

def parse(payload):
    row = [payload["date"], payload["time"], payload["merchant"], payload["category"],
           payload["items"], "-1", str(payload["total"]), payload["currency"],
           "", "", "", "", payload["notes"]]
    rows = [(1, cloud.HEADERS, ""), (103, row, "")]
    with patch.object(cloud.imports, "_read_xlsx", return_value=(rows, "XLSX", [])):
        return cloud.parse(b"synthetic", "2026-12")[0][2]

try:
    parse(dict(cases[0], notes=""))
except ValueError as error:
    assert "Details row 103: Please state in the category or note whether a negative amount is income or a refund" in str(error)
else:
    raise AssertionError("legacy ambiguous negative unexpectedly accepted")

for payload in cases:
    assert payload["kind"] == "refund" and payload["total"] == -7.25
    assert "Refund" in payload["notes"]
    rebuilt = parse(payload)
    assert rebuilt["kind"] == "refund" and rebuilt["amount"] == "7.25"
print("PASS: ambiguous row 103 reproduced; unlinked, legacy, SID, edited refunds rebuild correctly")
print("PASS: stale index, mismatched SID, false confirmations and ambiguous responses rejected")
