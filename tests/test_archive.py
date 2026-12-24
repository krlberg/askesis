"""Tests the puzzle archive: every lock leaves a copy of its puzzle, sorted by what it locks. Throwaway folders.
Needs the internet, for drand. Run: python3 tests/test_archive.py"""
import json
import os
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="askesis-archive-test-"))
DOCS, CLOUD = TMP / "docs", TMP / "cloud"
os.environ.update(SOCIALLOCK_STORE=str(TMP / "store"), SOCIALLOCK_COPY_DIRS=os.pathsep.join([str(DOCS), str(CLOUD)]),
                  SOCIALLOCK_PUZZLE_T="3000", SOCIALLOCK_TLE=str(ROOT / "bin/tle"), SOCIALLOCK_PHONE_TEST="1", PYTHONDONTWRITEBYTECODE="1")
sys.path.insert(0, str(ROOT))
from sociallock import archive, core, mac, phone, ui  # noqa: E402
n = 0


def ok(cond, what):
    global n
    if not cond:
        raise SystemExit(f"FAIL: {what}")
    n += 1
    print(f"  ok  {what}")


def files(root=DOCS):
    base = root / "Askesis/Archive/Puzzles"
    return sorted(str(p.relative_to(base)) for p in base.rglob("*.json"))


def main():
    for d in (DOCS, CLOUD):
        d.mkdir()
    st = ui.State(core.Vault("social"), 5)
    ui.api(st, "init", {"days": 3})
    ok(len(files()) == 1 and files()[0].startswith("Passwords/All Passwords/"), "the main vault's puzzle is in the archive")
    ui.api(st, "account", {"account": "website", "label": "My: Forum/Club", "site": "forum.example.com"})
    ui.api(st, "account", {"account": "instagram"})
    ui.api(st, "own-date", {"account": "website", "method": "puzzle", "puzzle_days": 2})
    ui.api(st, "own-date", {"account": "instagram", "method": "drand", "days": 4})
    got = files()
    ok(sum(f.startswith("Passwords/My- Forum-Club/") for f in got) == 1, "a website under its own name, safe as a folder")
    ok(sum(f.startswith("Passwords/Instagram/") for f in got) == 1, "and one sealed by date")

    # A Mac lock's record, the way mac.lock() writes it.
    seal = mac._seal("both", time.time() + 7200, 7200)
    mac.locks_dir().mkdir(parents=True)
    rec = {"profile": "deep", "name": "Deep Work", "until": time.time() + 7200, "created": time.time(), "sites": ["x.example.com"], "apps": [], "seal": seal}
    (mac.locks_dir() / "20260101-100000-aaaaaa.json").write_text(json.dumps(rec))
    (mac.locks_dir() / "20260101-100000-bbbbbb.json").write_text(json.dumps({k: v for k, v in rec.items() if k != "seal"}))
    (mac.locks_dir() / "20260101-100000-cccccc.json").write_text("not json")
    path = Path(ui.api(st, "archive", {})["path"])
    ok(path == DOCS / "Askesis/Archive/Puzzles" and path.is_dir(), "it opens in Documents")
    ok(sum(f.startswith("Mac/Deep Work/") for f in files()) == 1, "a Mac lock's puzzle; a timer has none, and a broken file is skipped")

    phone.set_ready(True)
    lock = phone.make(["instagram"], "", 900)["locks"][0]
    ui.keep_puzzles(st)
    ok(not any(f.startswith("iPhone") for f in files()), "an iPhone lock that isn't installed yet isn't in it")
    ui.api(st, "phone-confirm", {"id": lock["id"]})
    ok(sum(f.startswith("iPhone/") for f in files()) == 1, "once it's installed, it is")

    before = files()
    ui.api(st, "archive", {})
    ok(files() == before and files(CLOUD) == before, "nothing twice, and the same in iCloud Drive")
    text = "".join((path / f).read_text() for f in before)
    ok("PRIVATE KEY" not in text and '"key"' not in text, "no key is in it")
    (mac.locks_dir() / "20260101-100000-aaaaaa.json").unlink()
    ui.api(st, "account", {"account": "instagram", "label": "Insta"})
    ui.api(st, "archive", {})
    ok(files() == before, "it stays when the lock is gone or renamed")

    d = json.loads((path / next(f for f in before if f.startswith("Mac/"))).read_text())
    key = core.solve_puzzle(d["puzzle"], TMP / "p", lambda *a: None)
    ok(__import__("hashlib").sha256(key).hexdigest() == seal["hash"], "solving the archived puzzle gives the lock's key")

    vault = core.Vault("own-website")
    core.solve_puzzle(json.loads((vault.path / "puzzle.json").read_text()), vault.progress_file, lambda *a: None)
    ui.api(st, "relock", {"vault": "own-website", "method": "puzzle", "puzzle_days": 5})
    ok(sum(f.startswith("Passwords/My- Forum-Club/") for f in files()) == 2, "locked again: the new puzzle joins the old one")
    core.consolidate()
    ok(len(files()) == len(before) + 1, "tidying the Askesis folder leaves it alone")
    print(f"\nALL {n} ARCHIVE CHECKS PASSED")


main()
