"""Tests sealed Mac locks (drand, puzzle, both), with the same pretend Mac as test_mac.py. Needs the internet, for drand.
Run: python3 tests/test_mac_seals.py"""
import json
import shutil
import time

import test_mac as t
from test_mac import blocked, core, mac, macguard, ok, refused, soon


def main():
    home = t.set_up()
    state = home / "state.json"
    state.write_text(json.dumps({"watch": str(mac.locks_dir()), "version": 1}))
    for name in ("date", "puzzle", "both"):
        s = mac.save_profile({"name": name, "extras": [{"id": f"{name}.example.com", "name": name, "site": True}]})
    ids = {p["name"]: p["id"] for p in s["profiles"]}

    def row(name):
        return next(p for p in mac.status()["profiles"] if p["id"] == ids[name])

    def on(name):
        return row(name).get("until") is not None

    ok("Update" in refused(mac.lock, ids["date"], 900), "an older service has to be updated first")
    state.write_text(json.dumps({"watch": str(mac.locks_dir()), "version": macguard.VERSION}))
    mac.locks_dir().mkdir(parents=True, exist_ok=True)
    guard = t.start_guard()
    try:
        # ---- a puzzle
        mac.lock(ids["puzzle"], 900, method="puzzle")
        r = row("puzzle")
        ok(r["method"] == "puzzle" and r["puzzle"] > 0 and r["progress"] is None and not r["solving"], "sealed by a puzzle; nothing runs until you ask")
        ok(soon(lambda: blocked("puzzle.example.com")), "and its website is blocked")
        lock_id = r["lock"]
        text = "".join(p.read_text() for p in mac.locks_dir().glob("*.json")) + state.read_text()
        ok(f'"hash": "{json.loads(state.read_text())["locks"][lock_id]["seal"]["hash"]}"' in text and '"key"' not in text, "the key isn't kept anywhere")
        (mac.locks_dir() / f"{lock_id}.key").write_text(json.dumps({"key": "0" * 64}))
        time.sleep(0.8)
        ok(on("puzzle"), "a wrong key doesn't end it")
        mac.solve(lock_id)
        mac.solve(lock_id, "pause")
        ok(not row("puzzle")["solving"] and row("puzzle")["timer"]["from"] is None and on("puzzle"), "started and paused: it has a timer, and it's still locked")
        mac.solve(lock_id, "reset")
        ok(row("puzzle")["progress"] is None and row("puzzle")["timer"] is None and on("puzzle"), "reset: not started any more")
        (mac.locks_dir() / f"{lock_id}.json").unlink()
        ok("no puzzle" not in refused(mac.solve, lock_id) and soon(lambda: not on("puzzle"), 40), "solving the puzzle does, even with the record gone")
        ok(soon(lambda: not blocked("puzzle.example.com")), "and the website is back")
        guard.kill()
        guard.wait()
        guard = t.start_guard()
        time.sleep(0.8)
        ok(not on("puzzle"), "it doesn't come back when the service restarts")

        # ---- a date with a puzzle
        ok("shortcut" in refused(mac.lock, ids["both"], 3600, method="both", puzzle=600), "a backup puzzle shorter than the lock is refused")
        mac.lock(ids["both"], 600)
        ok(row("both")["method"] == "timer", "a plain lock is a timer")
        mac.lock(ids["both"], 3600, method="both")
        r = row("both")
        seal = json.loads(state.read_text())["locks"][r["lock"]]["seal"]
        ok(r["method"] == "both" and seal["capsule"] and seal["puzzle"], "and can be sealed while it's on")
        ok("locked for longer" in refused(mac.lock, ids["both"], 1800, method="drand"), "but not for less time")
        mac.solve(r["lock"])
        ok(soon(lambda: row("both").get("method") == "timer", 40), "the puzzle opens the seal; the timer goes on")
        guard.kill()
        guard.wait()
        guard = t.start_guard()
        time.sleep(1)
        ok((mac.locks_dir() / f"{r['lock']}.json").exists() and row("both").get("method") == "timer", "and the seal's own record doesn't bring it back")

        # ---- a date
        mac.lock(ids["date"], 25, method="drand")
        end = row("date")["until"]
        seal = json.loads(state.read_text())["locks"][row("date")["lock"]]["seal"]
        ok(row("date")["method"] == "both" and seal["capsule"] and seal["puzzle"], "sealed by date, always with a backup puzzle")
        guard.kill()
        guard.wait()
        for f in mac.locks_dir().glob("*.json"):  # or the service would take the real date from it again
            f.unlink()
        st = json.loads(state.read_text())
        for v in st["locks"].values():
            if "seal" in v:
                v["until"] = time.time() - 5
        state.write_text(json.dumps(st))
        guard = t.start_guard()
        time.sleep(4)
        ok(time.time() < end and row("date")["until"] < time.time() and on("date") and blocked("date.example.com"), "making the Mac think the date has come doesn't open it: drand hasn't published the key")
        ok("too early" in refused(mac.open_due) and on("date"), "nor can the app")
        ok(soon(lambda: not on("date"), 60) and time.time() >= end - 1, "on the real date, the service opens it by itself")
        ok(soon(lambda: not blocked("date.example.com")), "and the website is back")
    finally:
        guard.terminate()
        guard.wait()
    ok("drand" not in str(macguard.clean({"until": time.time() + 900, "sites": ["api.drand.sh", "x.org"]}, time.time())["sites"]), "drand itself can't be blocked, or a seal could never open")
    ok(macguard.clean({"until": time.time() + 900, "sites": ["x.org"], "seal": {"method": "drand", "hash": "nonsense"}}, time.time()) is None, "a broken seal is refused, not turned into a timer")
    print(f"ALL {t.n} MAC SEAL CHECKS PASSED")


if __name__ == "__main__":
    try:
        main()
    finally:
        shutil.rmtree(t.TMP, ignore_errors=True)
