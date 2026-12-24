"""Tests accounts with their own dates (each in its own vault, all independent), sealing by date / puzzle /
both, and saving without sealing. Throwaway vaults and folders, no waiting. Run: python3 tests/test_dates.py"""
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="sociallock-dates-test-"))
ENVV = dict(os.environ, SOCIALLOCK_STORE=str(TMP / "store"),
            SOCIALLOCK_COPY_DIRS=os.pathsep.join([str(TMP / "Documents copy"), str(TMP / "iCloud copy")]),
            SOCIALLOCK_PUZZLE_T="300000", SOCIALLOCK_TLE=str(ROOT / "bin/tle"),
            SOCIALLOCK_PASTEBOARD="sociallock-dates-test-" + str(os.getpid()), PYTHONDONTWRITEBYTECODE="1",
            SOCIALLOCK_SAVED_DIRS=os.pathsep.join([str(TMP / "saved on mac"), str(TMP / "saved in icloud")]))
os.environ.update(ENVV)
sys.path.insert(0, str(ROOT))
from sociallock import clipboard, plain  # noqa: E402
PY = os.environ.get("TEST_PY", "/usr/bin/python3")
DAY = 86400
n = 0


def ok(cond, what):
    global n
    if not cond:
        raise SystemExit(f"FAIL: {what}")
    n += 1
    print(f"  ok  {what}")


def main():
    srv = subprocess.Popen([PY, "-m", "sociallock", "bridge", "--wait", "8"], cwd=ROOT, env=ENVV,
                           stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
    rid = [0]

    def post(path, body=None):
        rid[0] += 1
        srv.stdin.write(json.dumps({"id": rid[0], "path": path, "body": body or {}}) + "\n")
        srv.stdin.flush()
        r = json.loads(srv.stdout.readline())
        return (200, r["data"]) if r["ok"] else (400, {"error": r["error"]})

    try:
        now = time.time()
        post("init", {"days": 30})
        post("init", {"vault": "backup", "days": 90})
        for a in ("instagram", "tiktok"):
            post("account", {"account": a, "login": "dummy_" + a})

        code, s = post("own-date", {"account": "instagram", "days": 7})
        ig = s["accounts"]["instagram"]
        ok(code == 200 and ig["vault"] == "own-instagram" and abs(ig["unlock_ts"] - (now + 7 * DAY)) < 120,
           f"Instagram gets its own vault, 7 days {s.get('error')}")
        ok(s["vaults"]["own-instagram"]["exists"] and s["verified"] == 2, "its own vault has its own 2 verified copies")
        ok((TMP / "iCloud copy" / "Askesis/Vaults/own-instagram" / "key.tle").exists(), "own vault copied to its own folder")

        code, s = post("own-date", {"account": "tiktok", "days": 40})
        ok(code == 200 and s["accounts"]["tiktok"]["vault"] == "own-tiktok", "dates are independent: TikTok 40 days, main vault 30")
        code, r = post("account", {"account": "proton", "role": "mailbox", "provider": "proton"})
        code, s = post("own-date", {"account": "proton", "days": 3})
        ok(code == 200 and s["accounts"]["proton"]["vault"] == "own-proton", "the mailbox can open first (independent)")
        code, s = post("own-date", {"account": "proton", "days": 100})
        ok(code == 200, "and later than the backup vault too")
        code, s = post("own-date", {"account": "tiktok", "days": 10})
        ok(code == 200 and abs(s["accounts"]["tiktok"]["unlock_ts"] - (now + 10 * DAY)) < 300,
           "an empty own vault can still change its date")

        code, r = post("seal", {"vault": "own-instagram", "account": "instagram"})
        ok(code == 200 and r["saved"] == r["expected"], "seal into the own vault, both copies saved")
        code, s = post("confirm", {"vault": "own-instagram", "entry_id": r["entry_id"], "ok": True})
        ig = s["accounts"]["instagram"]
        ok(ig["confirmed"] and ig["passwords"] == 1 and ig["vault"] == "own-instagram", "status shows it locked, own date")
        main_accounts = json.loads((TMP / "store/vaults/social/accounts.json").read_text())
        ok(not main_accounts["instagram"]["entries"], "the main vault holds no password for it")
        code, r = post("same-date", {"account": "instagram"})
        ok(code == 400 and "already sealed" in r["error"], "a sealed own date can't be undone")
        code, r = post("open", {"vault": "own-instagram"})
        ok(code == 400 and "Not yet" in r["error"], "own vault refuses to open early")

        code, s = post("same-date", {"account": "tiktok"})
        ok(code == 200 and "vault" not in s["accounts"]["tiktok"] and not (TMP / "store/vaults/own-tiktok").exists()
           and not (TMP / "Documents copy" / "Askesis/Vaults/own-tiktok").exists(),
           "back to the main date: the empty own vault and its copies are removed")
        code, r = post("own-date", {"account": "x", "days": 3})
        ok(code == 400 and "Add the account" in r["error"], "only accounts on the list")
        code, r = post("init", {"vault": "backup", "days": 10})
        ok(code == 400, "backup vault can't be made again over the old one")
        print("sealing methods")
        for a in ("reddit", "x", "linkedin"):
            post("account", {"account": a, "login": "dummy_" + a})
        code, s = post("own-date", {"account": "reddit", "method": "drand", "days": 5})
        ok(code == 200 and s["accounts"]["reddit"]["method"] == "both" and (TMP / "store/vaults/own-reddit/key.tle").exists()
           and (TMP / "store/vaults/own-reddit/puzzle.json").exists(), f"a date always comes with a backup puzzle {s.get('error', '')}")
        code, r = post("own-date", {"account": "x", "method": "both", "days": 20, "puzzle_days": 5})
        ok(code == 400 and "shortcut" in r["error"], "both: a backup puzzle shorter than the date is refused")
        code, s = post("own-date", {"account": "x", "method": "both", "days": 5, "puzzle_days": 12})
        ok(code == 200 and s["accounts"]["x"]["method"] == "both" and (TMP / "store/vaults/own-x/key.tle").exists()
           and (TMP / "store/vaults/own-x/puzzle.json").exists(), "both: a date plus a backup puzzle")
        code, s = post("own-date", {"account": "linkedin", "method": "puzzle", "puzzle_days": 2})
        ok(code == 200 and s["accounts"]["linkedin"]["method"] == "puzzle"
           and not (TMP / "store/vaults/own-linkedin/key.tle").exists(), "puzzle only: no drand capsule")
        r = post("seal", {"vault": "own-linkedin", "account": "linkedin"})[1]
        post("copy", {"vault": "own-linkedin", "what": "new", "entry_id": r["entry_id"]})
        li_pw = clipboard.read_text()
        post("confirm", {"vault": "own-linkedin", "entry_id": r["entry_id"], "ok": True})
        time.sleep(1)
        s = post("status")[1]
        ok(not s["accounts"]["linkedin"]["solving"] and s["accounts"]["linkedin"]["puzzle_progress"] is None,
           "puzzle only: nothing runs until you press Start Unlocking")
        post("solve", {"vault": "own-linkedin"})
        s = post("solve", {"vault": "own-linkedin", "do": "pause"})[1]
        t = s["accounts"]["linkedin"]["timer"]
        ok(not s["accounts"]["linkedin"]["solving"] and t["from"] is None and t["spent"] >= 0 and t["left"] is not None, "paused, with a timer")
        s = post("solve", {"vault": "own-linkedin", "do": "reset"})[1]
        ok(s["accounts"]["linkedin"]["puzzle_progress"] is None and s["accounts"]["linkedin"]["timer"] is None, "reset: not started any more")
        ok(post("open", {"vault": "own-linkedin"})[0] == 400, "and still sealed")
        post("solve", {"vault": "own-linkedin"})
        for _ in range(100):  # the test puzzle is tiny, so the background solver finishes in moments
            s = post("status")[1]
            if s["accounts"]["linkedin"].get("is_open"):
                break
            time.sleep(0.2)
        ok(s["accounts"]["linkedin"]["is_open"] and s["vaults"]["own-linkedin"]["puzzle_progress"] >= 1,
           "puzzle only: solved by the background solver")
        code, r = post("open", {"vault": "own-linkedin"})
        sid = r["accounts"][0]["secrets"][0]["id"]
        ok(code == 200 and post("reveal", {"id": sid})[1]["value"] == li_pw, "puzzle only: opens with the right password")
        ok(post("open", {"vault": "own-linkedin"})[0] == 200, "puzzle only: stays open after opening once")
        code, s = post("reseal", {"account": "linkedin", "method": "drand", "days": 4})
        li = s["accounts"]["linkedin"]
        ok(code == 200 and li["method"] == "both" and li["confirmed"] and not li["is_open"]
           and (TMP / "store/vaults/own-linkedin.previous").exists(), "lock again with the same password: new date, old vault kept")
        ok(post("open", {"vault": "own-linkedin"})[0] == 400, "and it's locked again")

        print("saved, not sealed")
        post("account", {"account": "outlook", "role": "mailbox", "provider": "outlook"})
        ok(post("save", {"account": "outlook"})[0] == 400, "nothing is saved before protection is set up")
        keys = plain.crypt("setup")
        ok(post("protect", {"key": keys["key"], "header": keys["header"]})[0] == 200, "protection set up")
        plain.unlock(keys["key"])
        code, r = post("save", {"account": "outlook", "login": "dummy@outlook.test"})
        ok(code == 200 and r["plain"] and r["entry_id"] == "plain:outlook" and len(r["saved"]) == 2
           and "pw" not in json.dumps(r), "save without sealing: on the Mac and in iCloud (not sent to the window)")
        post("copy", {"what": "new", "entry_id": "plain:outlook"})
        saved_pw = clipboard.read_text()
        files = [f for d in ("saved on mac", "saved in icloud") for f in (TMP / d).glob("outlook *.askesis")]
        ok(len(saved_pw) == 24 and len(files) == 2 and not any(saved_pw.encode() in f.read_bytes() for f in files)
           and plain.read("outlook") == saved_pw and oct(files[0].stat().st_mode)[-3:] == "600", "both copies hold it, encrypted; it's on the clipboard")
        code, s = post("confirm", {"entry_id": "plain:outlook", "ok": True})
        ok(s["accounts"]["outlook"]["plain"] == "saved" and clipboard.read_text() == "", "confirmed: saved, clipboard cleared")
        post("copy", {"what": "saved", "account": "outlook"})
        ok(clipboard.read_text() == saved_pw, "copy the saved password any time")
        post("clear")
        code, r = post("save", {"account": "outlook"})
        post("copy", {"what": "new", "entry_id": "plain:outlook"})
        newer_pw = clipboard.read_text()
        post("confirm", {"entry_id": "plain:outlook", "ok": False})  # say the site didn't take it
        ok(newer_pw != saved_pw and plain.history("outlook") == [newer_pw, saved_pw] and all(f.exists() for f in files),
           "a second new password never overwrites the first: it's kept as an older copy")
        s = post("status")[1]
        ok(s["accounts"]["outlook"]["plain_older"] == 1, "the app knows there's an older one to copy")
        post("copy", {"what": "saved", "account": "outlook", "index": 1})
        ok(clipboard.read_text() == saved_pw, "copy the older password")
        post("clear")
        code, s = post("seal-saved", {"account": "outlook", "method": "drand", "days": 6})
        o = s["accounts"]["outlook"]
        ok(code == 200 and not o["confirmed"] and o["vault"] == "own-outlook" and "plain" not in o and o["passwords"] == 2
           and not any(f.exists() for f in files) and not list((TMP / "saved on mac").glob("outlook*")),
           "seal it later: current AND older sealed (not marked confirmed, since the last answer was No), plain copies deleted")
        code, r = post("copy", {"what": "saved", "account": "outlook"})
        ok(code == 400, "nothing plain left to copy")
        print(f"\nALL {n} DATE CHECKS PASSED")
    finally:
        srv.stdin.close()
        srv.wait(timeout=10)


if __name__ == "__main__":
    main()
