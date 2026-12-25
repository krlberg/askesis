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
    for name in ("date", "puzzle", "both", "more"):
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
        # ---- drand can't be reached, which only turns out at the very end
        test = core.drand_selftest
        core.drand_selftest = lambda: time.sleep(0.3) or (_ for _ in ()).throw(core.SocialLockError("could not reach drand"))
        for how in ("drand", "both"):
            ok("drand" in refused(mac.lock, ids["date"], 900, method=how) and not on("date") and not list(mac.locks_dir().glob("*.json")), f"without drand nothing is locked ({how})")
        core.drand_selftest = test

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

        # ---- a puzzle made longer: it takes both, one after the other, and looks like one
        ok("isn't on" in refused(mac.lock, ids["more"], 900, method="puzzle", add=True), "a puzzle can only be added to a puzzle lock")
        mac.lock(ids["more"], 900, method="puzzle")
        one = row("more")
        mac.solve(one["lock"])
        ok(soon(lambda: (row("more")["progress"] or 0) > 0), "it's being solved")
        mac.solve(row("more")["lock"], "pause")
        before = row("more")
        ok("at least 5" in refused(mac.lock, ids["more"], 1, method="puzzle", add=True) and "90 days" in refused(mac.lock, ids["more"], 91 * 86400, method="puzzle", add=True)
           and refused(mac.lock, ids["more"], float("nan"), method="puzzle", add=True) and refused(mac.lock, ids["more"], 900, add=True), "the limits hold for what's added too")
        core.os.environ["SOCIALLOCK_PUZZLE_T"] = "1500000"  # five times as long as the first
        mac.lock(ids["more"], 600, method="puzzle", add=True)
        core.os.environ["SOCIALLOCK_PUZZLE_T"] = "300000"
        r, seals = row("more"), [v for v in json.loads(state.read_text())["locks"].values() if v["profile"] == ids["more"]]
        ok(len(seals) == 2 and r["puzzle"] > 2 * one["puzzle"], "made longer: two puzzles, shown as one")
        ok(abs(r["progress"] - before["progress"] / 6) < 0.01 and abs(r["since"] - one["since"]) < 0.5 and abs(r["timer"]["spent"] - before["timer"]["spent"]) < 0.2,
           "what's solved, the timer and the start all still count")
        mac.solve(r["lock"])
        ok(row("more")["solving"] and soon(lambda: 0.16 < (row("more").get("progress") or 0) < 1, 60) and len([v for v in json.loads(state.read_text())["locks"].values() if v["profile"] == ids["more"]]) == 2,
           "past the first puzzle it's still locked, and the progress goes on")
        mac.solve(row("more")["lock"], "stop")
        r = row("more")
        ok(not r["solving"] and r["progress"] > 0.16 and r["timer"]["spent"] == 0 and blocked("more.example.com"), "Stop sets the whole timer to zero and keeps the work")
        mac.solve(r["lock"], "reset")
        ok(row("more")["progress"] is None and on("more"), "Reset starts both over")
        mac.solve(r["lock"])
        ok(soon(lambda: not on("more"), 60) and soon(lambda: not blocked("more.example.com")), "solving both opens it")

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
