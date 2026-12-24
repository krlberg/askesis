"""Tests the list of locks that other tools hold: shown, their puzzles worked on when asked, and nothing odd in the
file can break the tab.
Throwaway folders. Run: python3 tests/test_others.py"""
import json
import os
import sys
import tempfile
import time
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="askesis-others-test-"))
os.environ.update(SOCIALLOCK_STORE=str(TMP / "store"), SOCIALLOCK_COPY_DIRS=str(TMP / "docs"), PYTHONDONTWRITEBYTECODE="1")
sys.path.insert(0, str(ROOT))
from sociallock import core, others, phone, ui  # noqa: E402
n = 0


def ok(cond, what):
    global n
    if not cond:
        raise SystemExit(f"FAIL: {what}")
    n += 1
    print(f"  ok  {what}")


def soon(what, seconds=30):
    end = time.time() + seconds
    while time.time() < end:
        if what():
            return True
        time.sleep(0.1)
    return False


def refused(f, *a):
    try:
        f(*a)
    except core.SocialLockError as e:
        return str(e)
    return ""


def working():
    """Starting, pausing, stopping and resetting a puzzle. Its solver is a real one, with a puzzle far too long to finish."""
    big = {"n": str((1 << 2047) + 9), "T": 10 ** 12, "rate": 100_000, "days": 115.7, "ciphertext": "SECRET", "created": "2026-12-14T17:33:00"}
    small = dict(big, T=300_000, days=1)
    (TMP / "big.json").write_text(json.dumps(big))
    (TMP / "small.json").write_text(json.dumps(small))
    done = TMP / "big-progress.json"
    rows = [{"tab": "iphone", "name": "Codes", "puzzle": str(TMP / "big.json"), "progress": str(done)},
            {"tab": "ipad", "name": "Codes", "puzzle": str(TMP / "big.json"), "progress": str(done)},
            {"tab": "mac", "name": "Small", "puzzle": str(TMP / "small.json"), "progress": str(TMP / "small-progress.json")},
            {"tab": "mac", "name": "Shown only", "puzzle": str(TMP / "big.json")}]
    (TMP / "store/other-locks.json").write_text(json.dumps(rows))
    at = lambda i: others.listed(rows[i]["tab"])[0 if i < 3 else 1]  # noqa: E731
    ok(at(0)["can_solve"] and not at(0)["solving"] and "progress" not in at(0) and not done.exists(), "nothing runs until you ask")
    ok("can_solve" not in at(3) and "can't work" in refused(others.solve, "mac-3") and "can't work" in refused(others.solve, "mac-9"), "one without a progress file is only shown")
    try:
        others.solve("iphone-0")
        ok(soon(lambda: at(0).get("timer")) and at(0)["solving"] and abs(at(0)["timer"]["from"] - time.time()) < 15, "started: the timer runs")
        ok(at(1)["solving"], "a puzzle two devices share is worked on once, and both show it")
        ok(soon(lambda: time.time() - at(0)["timer"]["from"] > 4), "and counts on")
        others.solve("ipad-1", "pause")
        t = at(0)["timer"]
        ok(not at(0)["solving"] and t["from"] is None and t["spent"] >= 3 and json.loads(done.read_text())["done"] > 0, f"paused from the other tab: the timer stands still at {t['spent']} s")
        ok(t["left"] > 10 ** 6, "and says how long is left")
        kept = json.loads(done.read_text())
        others.solve("iphone-0")
        ok(soon(lambda: at(0)["solving"] and at(0)["timer"]["from"]) and time.time() - at(0)["timer"]["from"] >= t["spent"] - 1, "resumed: the timer goes on from there")
        others.solve("iphone-0", "stop")
        st = json.loads(done.read_text())
        ok(not at(0)["solving"] and at(0)["timer"]["spent"] == 0 and st["done"] >= kept["done"] and int(st["x"]) > 2, "stopped: the timer is at zero, the work is kept")
        ok("Unknown" in refused(others.solve, "iphone-0", "nonsense") and done.exists(), "anything else is refused")
        others.solve("iphone-0")
        soon(lambda: at(0)["solving"])
        others.solve("iphone-0", "reset")
        time.sleep(0.5)
        ok(not at(0)["solving"] and not done.exists() and "progress" not in at(0), "reset: back to the beginning, also while it was running")
        done.write_text(json.dumps({"n": "5", "done": 7, "x": "4"}))
        others.solve("iphone-0", "reset")
        ok(done.exists(), "another puzzle's progress isn't thrown away")
        done.unlink()
        ui.api(ui.State(core.Vault("social", TMP / "store/vaults/social"), 5), "other-solve", {"id": "mac-2", "do": "start"}) if sys.platform == "darwin" else others.solve("mac-2")
        ok(soon(lambda: at(2).get("progress") == 1.0 and not at(2)["solving"]), "a short one gets solved")
        st, x = json.loads((TMP / "small-progress.json").read_text()), 2
        for _ in range(small["T"]):
            x = x * x % int(small["n"])
        ok(int(st["x"]) == x and st["done"] == small["T"], "with the right answer, saved for the tool that made it")
        ok("already solved" in refused(others.solve, "mac-2", "reset") and (TMP / "small-progress.json").exists(), "a solved one can't be reset by accident")
        for odd in ({"done": 5}, {"n": big["n"], "done": 1e400}, {"n": big["n"], "done": 5, "spent": "x", "saved": None, "rate": 0}, []):
            done.write_text(json.dumps(odd))
            json.dumps(others.listed("iphone"), allow_nan=False)
        ok(True, "odd progress files don't break the list")
    finally:
        for k in ("iphone-0", "mac-2"):
            others.solve(k, "pause")


def main():
    (TMP / "store").mkdir()
    ok(others.listed("mac") == [], "no file: nothing is shown")
    made = datetime(2026, 12, 14, 17, 33)
    puzzle = {"n": "77", "T": 1000, "a": 2, "rate": 10, "days": 7.0, "ciphertext": "SECRET", "created": made.isoformat(timespec="seconds")}
    (TMP / "puzzle.json").write_text(json.dumps(puzzle))
    (TMP / "progress.json").write_text(json.dumps({"n": "77", "done": 250, "x": "5"}))
    (TMP / "other.json").write_text(json.dumps({"n": "78", "done": 900}))
    (TMP / "bad.json").write_text("{")
    (TMP / "on").write_text("")
    here = lambda f: str(TMP / f)  # noqa: E731
    rows = [
        {"tab": "mac", "name": "Tor Browser", "text": "Closes", "file": here("on"), "puzzle": here("puzzle.json"), "progress": here("progress.json")},
        {"tab": "mac", "name": "Gone", "file": here("off"), "puzzle": here("puzzle.json"), "progress": here("other.json")},
        {"tab": "mac", "name": "Service", "service": "local.askesis.no-such-service"},
        {"tab": "mac", "name": "Damaged", "puzzle": here("bad.json")},
        {"tab": "mac", "name": "Missing", "puzzle": here("nothing.json"), "service": "bad name; rm"},
        {"tab": "ipad", "name": "Screen Time", "puzzle": here("puzzle.json")},
        {"tab": "mac"}, "nonsense", None, {"tab": "mac", "name": 5},
    ]
    (TMP / "store/other-locks.json").write_text(json.dumps(rows))
    got = others.listed("mac")
    ok([x["name"] for x in got] == ["Tor Browser", "Gone", "Service", "Damaged", "Missing"], "each tab gets its own, and nonsense is skipped")
    ok(got[0]["puzzle"] == 7 * 86400 and got[0]["since"] == made.timestamp() and got[0]["progress"] == 0.25 and got[0]["on"] is True, "how long its puzzle is, since when, and how far it got")
    ok(got[1]["on"] is False and "progress" not in got[1], "one that's off says so, and another puzzle's progress doesn't count")
    ok(got[2]["on"] is False and "puzzle" not in got[2], "a service that isn't there is off")
    ok(got[3]["on"] is None and "puzzle" not in got[3] and got[4]["on"] is None, "damaged or missing files: shown without a puzzle")
    ok("SECRET" not in json.dumps(got), "nothing else of the puzzle's file comes along")
    ok([x["name"] for x in phone.status("ipad")["others"]] == ["Screen Time"] and phone.status("iphone")["others"] == [], "the iPad's shows up on the iPad tab only")
    for odd in ("{}", "[", "5", '"x"'):
        (TMP / "store/other-locks.json").write_text(odd)
        ok(others.listed("mac") == [], f"a damaged list is an empty one: {odd}")
    working()
    print(f"\nALL {n} OTHER-LOCK CHECKS PASSED")


main()
