#!/usr/bin/env python3
"""Exercise Mac → Swift → Mac → Swift in a disposable folder, without iCloud access."""
import base64
import hashlib
from contextlib import closing
from datetime import date
from decimal import Decimal
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest import TestCase
from xml.sax.saxutils import escape
from zipfile import ZipFile

HERE = Path(__file__).resolve().parent
APP = HERE.parent / "Shizhang"
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE.parents[1]))
from finance import cloud, service, store

MONTH = "2024-02"
TODAY = date(2024, 3, 15)
CHECK = TestCase()
MAC_MERCHANT = 'Suzhou "Tea/House" 🍵'
MAC_NOTE = 'Receipt A\\B\nSecond line\t/🍜'
PHONE_MERCHANT = 'Phone "Coffee/Shop" ☕️'
PHONE_NOTE = 'Reimbursement A\\B\nSecond line\t/🧾'


def write_month(folder):
    """Minimal inline-string workbook using the production Details reader."""
    rows = [
        cloud.HEADERS,
        ["2024-02-01", "11:15", "Test Noodle House/A", "Dining", "Lunch", "1.23456789", "8.30", "CNY",
         "", "", "", "ORDER-1", "approx 1.23"],
        ["2024-02-02", "12:00", "Test Noodle House/A", "Dining", "Partial Refund", "-0.12345678", "-0.80", "CNY",
         "", "", "", "ORDER-2", "Partial Refund"],
        ["2024-02-03", "12:00", "Small Income", "Income", "Reward", "-0.00000009", "-0.00000009", "USDT",
         "", "", "", "ORDER-3", "Eight decimals"],
    ]
    folder.mkdir()
    path = folder / f"{MONTH} Ledger.xlsx"
    xml = "".join("<row>" + "".join(f'<c t="inlineStr"><is><t>{escape(v)}</t></is></c>' for v in row)
                  + "</row>" for row in rows)
    with ZipFile(path, "w") as archive:
        archive.writestr("xl/workbook.xml", '<workbook xmlns:r="urn:rels"><sheets>'
                         '<sheet name="Details" r:id="rId1"/></sheets></workbook>')
        archive.writestr("xl/_rels/workbook.xml.rels",
                         '<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>')
        archive.writestr("xl/worksheets/sheet1.xml", "<worksheet><sheetData>" + xml + "</sheetData></worksheet>")
    return path


def state(app):
    result = app.call("state", {"month": MONTH}, TODAY)
    CHECK.assertFalse(result["cloud"]["issues"])
    return result


def write(app, action, **changes):
    return app.call(action, dict(changes, revision=state(app)["revision"]), TODAY)


def create_fixture(root):
    drive = root / "synthetic-drive"
    drive.mkdir()
    workbook = write_month(drive / MONTH)
    app = service.Application(root / "mac-A", cloud_root=drive)
    CHECK.assertEqual(len(state(app)["rows"]), 3)
    account = write(app, "account", item={"name": "USD Card/Trial", "currency": "USD",
                                         "opening_balance": "120.00"})["id"]
    original = write(app, "transaction", item={
        "kind": "expense", "date": "2024-02-04", "amount": "21.97", "currency": "CNY",
        "account_id": account, "settlement_amount": "3.02", "report_amount": "3.01123456",
        "merchant": MAC_MERCHANT, "note": MAC_NOTE, "category": "Dining", "remember": True})["id"]
    write(app, "base", base="SGD")
    write(app, "transaction", item={"id": original, "report_amount": "4.07"})
    write(app, "base", base="USDT")
    write(app, "rate", item={"date": "2024-02-01", "currency": "USD", "base": "USDT", "rate": "1.0012"})
    contents = "Date,Amount,Merchant,Type,Transaction No.\n2024-02-05,2.30,Imported Merchant,Expense,TEST-001\n"
    params = dict(filename="Test Bill.csv", content=base64.b64encode(contents.encode()).decode(),
                  options={"source": "Credit Card", "account_id": account})
    preview = app.call("preview", params, TODAY)
    write(app, "commit", **params, token=preview["token"], decisions={})
    write(app, "transaction", item={"kind": "expense", "date": "2024-02-06", "amount": "4.40",
                                    "currency": "USD", "account_id": account, "merchant": "To Be Deleted by Phone"})
    # Leave a gap above max(id), as happens after deleting the latest record.
    gap = write(app, "transaction", item={"kind": "expense", "date": "2024-02-07",
                                         "amount": "1.00", "account_id": account})["id"]
    write(app, "delete-transaction", id=gap)
    (root / "mac.json").write_bytes(app.cloud.path.read_bytes())
    reference = state(app)
    (root / "reference.json").write_text(json.dumps(reference, ensure_ascii=False), encoding="utf-8")
    CHECK.assertEqual(len(reference["rows"]), 6)
    return app, workbook


def test_drive(root):
    app, workbook = create_fixture(root)
    original_workbook = workbook.read_bytes()
    before = json.loads((root / "mac.json").read_bytes())
    snapshot = json.loads((root / "mac.json").read_bytes())
    snapshot["payload"]["tables"]["entries"][0]["amount"] = "-999.00"
    (root / "bad-hash.json").write_bytes(store.canonical(snapshot))
    snapshot["sha256"] = hashlib.sha256(store.canonical(snapshot["payload"])).hexdigest()
    (root / "bad-entries.json").write_bytes(store.canonical(snapshot))
    executable = root / "DriveRoundTrip"
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-swift-version", "5",
                    "-module-cache-path", root / "SwiftModules", "-parse-as-library",
                    APP / "Models.swift", APP / "LocalBook.swift", APP / "DriveCodec.swift",
                    HERE / "DriveRoundTrip.swift", "-o", executable], check=True)
    subprocess.run([executable, "edit", root], check=True)
    encoded = (root / "phone.json").read_bytes()
    archive = json.loads(encoded)
    CHECK.assertEqual(store.canonical(archive), encoded)
    with closing(store.connect(":memory:")) as db, db:
        store.initialize(db)
        db.execute("BEGIN")
        store.restore(db, encoded)
        store.validate(db)
    old = before["payload"]["tables"]
    new = archive["payload"]["tables"]
    for table in ("cloud_files", "cloud_accounts", "sources", "import_batches", "import_templates"):
        CHECK.assertEqual(old[table], new[table], table)
    expected_links = old["cloud_rows"]
    expected_links[0]["edited"] = 1
    CHECK.assertEqual(expected_links, new["cloud_rows"])
    CHECK.assertEqual(old["audit_log"], new["audit_log"][:len(old["audit_log"])])
    CHECK.assertGreater(len(new["audit_log"]), len(old["audit_log"]))
    CHECK.assertEqual({r["merchant"] for r in new["rules"]}, {MAC_MERCHANT, PHONE_MERCHANT})
    CHECK.assertEqual(max(t["id"] for t in new["transactions"]), archive["payload"]["sequence"]["transactions"])
    app.cloud.path.write_bytes(encoded)
    # The old Mac cache and a second clean Mac must see the same phone data.
    second = service.Application(root / "mac-B", cloud_root=app.cloud.folder)
    first = state(app)
    CHECK.assertEqual(first["rows"], state(second)["rows"])
    CHECK.assertEqual(first["accounts"], state(second)["accounts"])
    CHECK.assertEqual(app.cloud.path.read_bytes(), encoded)
    CHECK.assertEqual(len(first["rows"]), 8)
    CHECK.assertEqual(first["cloud"]["months"], [{"month": MONTH, "count": 3}])
    by_id = {r["id"]: r for r in first["rows"]}
    CHECK.assertNotIn(6, by_id)
    CHECK.assertNotIn(7, by_id)
    CHECK.assertEqual(by_id[1]["category"], "Work Meal")
    CHECK.assertEqual(by_id[1]["base_amount"], "1.23456789")
    CHECK.assertTrue(by_id[1]["cloud"]["edited"])
    CHECK.assertEqual(by_id[2]["kind"], "refund")
    CHECK.assertIsNone(by_id[2]["refund_of"])
    CHECK.assertEqual(by_id[3]["amount"], "0.00000009")
    CHECK.assertEqual(by_id[4]["note"], MAC_NOTE)
    CHECK.assertEqual(by_id[4]["merchant"], MAC_MERCHANT)
    CHECK.assertEqual(by_id[5]["sources"][0]["source_id"], "TEST-001")
    transfer = next(row for row in first["rows"] if row["kind"] == "transfer")
    CHECK.assertEqual(Decimal(transfer["base_fee"]), Decimal("0.10012"))
    purchase = next(row for row in first["rows"] if row["merchant"] == PHONE_MERCHANT and row["kind"] == "expense")
    CHECK.assertEqual(purchase["note"], PHONE_NOTE)
    CHECK.assertEqual(purchase["currency"], "USD")
    CHECK.assertEqual((purchase["amount"], purchase["settlement_amount"]), ("2.20", "3.10"))
    CHECK.assertEqual(purchase["report_amount"], "2.28123456")
    quotes = {(q["transaction_id"], q["base"]): Decimal(q["amount"]) for q in new["transaction_quotes"]}
    CHECK.assertEqual(quotes[4, "SGD"], Decimal("4.07"))
    CHECK.assertEqual(quotes[purchase["id"], "CNY"], Decimal("16.20"))
    balances = {a["currency"]: Decimal(a["balance"]) for a in first["accounts"]}
    CHECK.assertEqual(balances["SGD"], Decimal("34.78"))
    CHECK.assertEqual(balances["USD"], Decimal("94.58"))
    phone = json.loads((root / "phone-state.json").read_bytes())
    CHECK.assertEqual([Decimal(a["balance"]) for a in phone["accounts"]],
                      [Decimal(a["balance"]) for a in first["accounts"]])
    for key in ("refund", "expense", "income", "balance", "net"):
        CHECK.assertEqual(Decimal(phone["report"]["current"]["totals"][key]),
                          Decimal(first["report"]["current"]["totals"][key]), key)
    print("PASS  Python checksum, store.restore, CloudBook.sync, history, sources, transfers and manual values", flush=True)
    write(second, "transaction", item={"id": purchase["id"], "note": "Mac reviewed test entry ✅"})
    write(second, "base", base="CNY")
    synced = state(app)
    CHECK.assertEqual(synced["rows"], state(second)["rows"])
    # A note-only Mac edit must preserve all manual quotes. The desktop compares
    # the stored strings to normalized values, including trailing zeroes.
    edited = next(r for r in synced["rows"] if r["id"] == purchase["id"])
    CHECK.assertIsNotNone(edited["report_amount"], "Mac note edit erased phone amounts")
    CHECK.assertEqual(Decimal(edited["report_amount"]), Decimal("16.20"))
    returned = json.loads(app.cloud.path.read_bytes())["payload"]["tables"]
    CHECK.assertEqual({(q["transaction_id"], q["base"]): Decimal(q["amount"])
                       for q in returned["transaction_quotes"]}, quotes)
    (root / "mac-return.json").write_bytes(app.cloud.path.read_bytes())
    (root / "mac-reference.json").write_text(json.dumps(synced, ensure_ascii=False), encoding="utf-8")
    subprocess.run([executable, "read", root], check=True)
    CHECK.assertEqual(workbook.read_bytes(), original_workbook)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shizhang-drive-") as tmp:
        test_drive(Path(tmp))
