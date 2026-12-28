#!/usr/bin/env python3
"""Run from any directory on a Mac with Xcode. No simulator, network or signing.

The existing in-process WSGI test fixture creates its own disposable owner,
session and SQLite database. The Swift executable receives only generated data.
"""
import base64
from decimal import Decimal
import json
from pathlib import Path
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve().parent
APP = HERE.parent / "Shizhang"
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE.parents[1]))
from tests.test_vps import SiteTests


def exercise(executable, folder, api):
    def request(action, body, expected=200):
        code, _, raw = api.request("/api/" + action, body)
        api.assertEqual(code, expected, raw[:200])
        return json.loads(raw)

    def state():
        return request("state", {"demo": False, "month": "2024-02"})

    def create(action, **item):
        return request(action, {"item": item, "revision": state()["revision"]})["id"]

    api.login()
    cash = create("account", name="Test Wallet", currency="CNY", opening_balance="100")
    usd = create("account", name="Test USD Card", currency="USD", opening_balance="20")
    usdt = create("account", name="Test Token Account", currency="USDT")
    create("rate", date="2024-02-01", currency="USD", rate="7.20")
    create("transaction", kind="expense", date="2024-01-31", amount="7", account_id=cash)
    meal = create("transaction", kind="expense", date="2024-02-01", amount="28.50",
                  merchant="Test Noodle House", category="Dining", remember=True, account_id=cash)
    create("transaction", kind="refund", date="2024-02-02", amount="8.50", refund_of=meal)
    create("transaction", kind="income", date="2024-02-03", amount="2000", account_id=cash)
    create("transaction", kind="adjustment", date="2024-02-04", amount="-2", account_id=cash)
    create("transaction", kind="transfer", date="2024-02-05", amount="100", account_id=cash,
           to_account_id=usd, to_amount="14", fee="1.25")
    create("transaction", kind="expense", date="2024-02-06", amount="2", account_id=usd)
    create("transaction", kind="expense", date="2024-02-29", amount="0.12345678", account_id=usdt)
    initial = state()

    def swift(phase, book):
        (folder / "book.json").write_text(json.dumps(book, ensure_ascii=False), encoding="utf-8")
        subprocess.run([executable, phase, folder], check=True)

    swift("enqueue", initial)
    first = json.loads((folder / "request.json").read_bytes())
    body = dict(first, revision=initial["revision"])
    created = request("transaction", body)
    after = state()
    api.assertNotEqual(after["revision"], initial["revision"])
    api.assertEqual(len(after["rows"]), len(initial["rows"]) + 1)
    api.assertEqual(Decimal(after["accounts"][0]["balance"]),
                    Decimal(initial["accounts"][0]["balance"]) - Decimal("12.30"))
    # Simulate losing the 200 response. Restart Swift with the new state and
    # the previous process's unacknowledged on-disk queue, then replay its JSON.
    swift("retry", after)
    retry = json.loads((folder / "request.json").read_bytes())
    api.assertEqual(first, retry)
    api.assertEqual(request("transaction", dict(retry, revision=initial["revision"])), created)
    api.assertEqual(request("transaction", dict(retry, revision=after["revision"])), created)
    request("transaction", dict(body, item=dict(body["item"], amount="999.00")), 400)
    api.assertEqual(state(), after)
    snapshot = api.request("/api/backup", {})[2]
    request("restore", {"content": base64.b64encode(snapshot).decode(), "revision": after["revision"]})
    restored = state()
    api.assertNotEqual(after["sync_id"], restored["sync_id"])
    request("transaction", dict(retry, revision=restored["revision"]), 400)
    api.assertEqual(restored, state())
    swift("restore", restored)
    print("PASS  WSGI accepted Swift JSON, deduplicated retries, refused conflicts and stale queues")

    # Reference states come from real ledger operations. The Swift side gets
    # the initial rows and must reproduce each subsequent report on its own.
    create("transaction", kind="expense", date="2024-02-07", amount="3", account_id=usd,
           report_amount="21.71", merchant="Manual Conversion")
    create("transaction", kind="expense", date="2024-02-08", amount="8", currency="SGD",
           account_id=usd, settlement_amount="6.03", merchant="Foreign Currency Settlement")
    original = state()
    steps = []
    for change in [
        "USD",
        ("2024-03-01", "CNY", "USD", "0.2"),       # Future rate must not apply.
        ("2024-02-03", "CNY", "USD", "0.15"),
        ("2024-02-03", "USD", "CNY", "7.50"),     # Same-day direct quote wins.
        ("2024-02-03", "CNY", "USD", "0.155"),    # Update, not another row.
        ("2024-02-04", "USD", "CNY", "7.30"),     # Newer inverse supersedes it.
        "SGD",                                      # Missing rates, actual original amount.
        ("2024-01-01", "CNY", "SGD", "0.185"),
        "USDT",
        ("2024-01-01", "USDT", "CNY", "7.23"),
        "CNY",                                      # Restore the manual amount.
    ]:
        if isinstance(change, str):
            request("base", {"base": change, "revision": state()["revision"]})
            step = {"base": change}
        else:
            rate = dict(zip(("date", "currency", "base", "rate"), change))
            create("rate", **rate)
            step = {"quote": rate}
        steps.append(dict(step, expected=state()))
    (folder / "steps.json").write_text(json.dumps(steps, ensure_ascii=False), encoding="utf-8")
    swift("rates", original)


def main():
    with tempfile.TemporaryDirectory(prefix="shizhang-ios-") as tmp:
        folder = Path(tmp)
        executable = folder / "CoreTests"
        sources = [APP / name for name in ("Models.swift", "LocalBook.swift")] + [APP.parent / "Server" / "Cloud.swift"]
        subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-swift-version", "5",
                        "-module-cache-path", folder / "SwiftModules", "-parse-as-library",
                        *sources, HERE / "CoreTests.swift", "-o", executable], check=True)
        SiteTests.setUpClass()
        api = SiteTests()
        try:
            api.setUp()
            exercise(executable, folder, api)
        finally:
            api.doCleanups()
            SiteTests.tearDownClass()


if __name__ == "__main__":
    main()
