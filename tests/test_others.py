"""Tests the list of locks that other tools hold: only shown, and nothing odd in the file can break the tab.
Throwaway folders. Run: python3 tests/test_others.py"""
import json
import os
import sys
import tempfile
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="askesis-others-test-"))
os.environ.update(SOCIALLOCK_STORE=str(TMP / "store"), SOCIALLOCK_COPY_DIRS=str(TMP / "docs"), PYTHONDONTWRITEBYTECODE="1")
sys.path.insert(0, str(ROOT))
from sociallock import others, phone  # noqa: E402
n = 0


def ok(cond, what):
    global n
    if not cond:
        raise SystemExit(f"FAIL: {what}")
    n += 1
    print(f"  ok  {what}")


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
    print(f"\nALL {n} OTHER-LOCK CHECKS PASSED")


main()
