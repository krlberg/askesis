"""Tests the app backend (the pipe the Social Lock app talks to) on a throwaway vault: dummy accounts,
private test clipboard, short date. Run: python3 tests/test_ui.py"""
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="sociallock-ui-test-"))
ENVV = dict(os.environ, SOCIALLOCK_STORE=str(TMP / "store"),
            SOCIALLOCK_COPY_DIRS=os.pathsep.join([str(TMP / "Documents copy"), str(TMP / "iCloud copy")]),
            SOCIALLOCK_PUZZLE_T="300000", SOCIALLOCK_TLE=str(ROOT / "bin/tle"),
            SOCIALLOCK_PASTEBOARD="sociallock-ui-test-" + str(os.getpid()), PYTHONDONTWRITEBYTECODE="1")
os.environ.update(ENVV)
sys.path.insert(0, str(ROOT))
from sociallock import clipboard  # noqa: E402

PY = os.environ.get("TEST_PY", "/usr/bin/python3")
h = lambda s: hashlib.sha256(s.encode()).hexdigest()[:12]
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
        reply = json.loads(srv.stdout.readline())
        assert reply["id"] == rid[0]
        return (200, reply["data"]) if reply["ok"] else (400, {"error": reply["error"]})

    try:
        print("safety")
        lsof = subprocess.run(["lsof", "-a", "-p", str(srv.pid), "-i"], capture_output=True, text=True).stdout
        ok(lsof.strip() == "", "backend opens no network sockets")
        ok(post("nonsense")[1]["error"] == "Unknown action.", "unknown actions refused")

        print("create + lock dummy accounts")
        code, s = post("status")
        ok(code == 200 and s["exists"] is False, "status before a vault")
        until = time.strftime("%Y-%m-%dT%H:%M", time.localtime(time.time() + 120))
        code, s = post("init", {"until": until})
        ok(code == 200 and s.get("exists") and s["verified"] == 2, f"create vault (2 verified copies) {code} {s.get('error')}")
        unlock_ts = s["unlock_ts"]

        code, r = post("seal", {"account": "discord", "login": "dummy#0001"})
        ok(code == 200 and r["entry_id"] == "discord.1" and not r["has_current"], "seal discord")
        ok(r["saved"] == r["expected"] and len(r["saved"]) == 2, "seal reports both copy folders saved and verified")
        code, r2 = post("copy", {"what": "new", "entry_id": "discord.1"})
        pasted = clipboard.read_text()
        ok(code == 200 and len(pasted) == 24, "new password put on the (test) clipboard, not sent to the page")
        ok("value" not in r and "pw" not in json.dumps(r) and pasted not in json.dumps(r) + json.dumps(r2),
           "seal/copy responses don't contain the password")
        code, s = post("confirm", {"entry_id": "discord.1", "ok": True})
        ok(clipboard.read_text() == "" and s["accounts"]["discord"]["confirmed"], "confirm clears clipboard, marks locked")
        ok(post("copy", {"what": "new", "entry_id": "discord.1"})[0] == 400, "password forgotten from memory after confirm")

        post("seal", {"account": "tiktok", "login": "dummy_tt"})
        post("copy", {"what": "new", "entry_id": "tiktok.1"})
        time.sleep(10)
        ok(clipboard.read_text() == "", "clipboard auto-clears after the wait time")
        post("discard", {"entry_id": "tiktok.1"})

        clipboard.copy_secret("dummy recovery words")
        code, r = post("paste", {"account": "proton", "label": "recovery-phrase"})
        ok(code == 200 and clipboard.read_text() == "", "seal text from clipboard")

        code, r = post("open")
        ok(code == 400 and "Not yet" in r["error"], "open refused before the date")
        ok(post("reveal", {"id": "social/discord/discord.1"})[0] == 400, "nothing to reveal before opening")

        print("mailboxes")
        code, s = post("account", {"account": "proton", "role": "mailbox", "provider": "proton", "login": "dummy@proton.test"})
        ok(code == 200 and s["accounts"]["proton"]["role"] == "mailbox" and s["accounts"]["proton"]["login"] == "dummy@proton.test",
           "mark Proton as a mailbox with its address")
        code, s = post("account", {"account": "gmail", "role": "mailbox", "provider": "gmail", "login": "dummy@gmail.test"})
        code, s = post("account", {"account": "tiktok", "mailbox": "gmail"})
        ok(code == 200 and s["accounts"]["tiktok"]["mailbox"] == "gmail" and s["accounts"]["gmail"]["passwords"] == 0,
           "attach TikTok to a second mailbox")
        code, r = post("account", {"account": "tiktok", "role": "boss"})
        ok(code == 400, "unknown roles refused")
        code, r = post("remove-account", {"account": "discord"})
        ok(code == 400 and "stays on the list" in r["error"], "an account with something sealed can't be removed")
        was = post("account", {"account": "tiktok"})[1]["accounts"]["discord"]
        code, s = post("remove-account", {"account": "discord", "hide": True})
        a = s["accounts"]["discord"]
        ok(code == 200 and a.pop("hidden") == "1" and a == was, "but it can go off the list: only out of sight, still sealed")
        code, s = post("account", {"account": "discord", "hidden": ""})
        ok(s["accounts"]["discord"] == was, "and back, as if nothing happened")
        code, s = post("remove-account", {"account": "gmail"})
        ok(code == 200 and "gmail" not in s["accounts"] and "mailbox" not in s["accounts"]["tiktok"],
           "remove an unused mailbox; TikTok goes back to the default")
        code, s = post("account", {"account": "tiktok", "mailbox": "proton"})
        ok(s["accounts"]["tiktok"]["mailbox"] == "proton", "attach TikTok to Proton")
        code, s = post("account", {"account": "snapchat", "role": "social", "label": "Snapchat", "login": "dummy_snap",
                                   "mailbox": "proton"})
        a = s["accounts"]["snapchat"]
        ok(a["label"] == "Snapchat" and a["role"] == "social" and a["passwords"] == 0, "add a custom social account")
        code, s = post("remove-account", {"account": "snapchat", "hide": True})
        ok("snapchat" not in s["accounts"], "remove a custom account before anything is sealed")
        code, s = post("account", {"account": "proton", "stage": "signed-in"})
        ok(s["accounts"]["proton"]["stage"] == "signed-in", "mailbox marked as set up and still signed in")
        ok(post("account", {"account": "proton", "stage": "whatever"})[0] == 400, "unknown stage refused")
        code, s = post("account", {"account": "proton", "stage": ""})
        ok("stage" not in s["accounts"]["proton"], "signing out clears the stage")
        code, s = post("account", {"account": "proton", "stage": "signed-in"})

        print("backup vault (Tuta)")
        fmt = lambda t: time.strftime("%Y-%m-%dT%H:%M", time.localtime(t))
        code, s = post("init", {"vault": "backup", "until": fmt(time.time() + 2 * 3600)})
        ok(code == 200 and s["vaults"]["backup"]["exists"], "backup vault created")
        clipboard.copy_secret("TUTA-DUMMY-RECOVERY-CODE")
        code, r = post("paste", {"vault": "backup", "account": "tuta", "label": "recovery-code"})
        ok(code == 200 and clipboard.read_text() == "", "Tuta recovery code sealed into the backup vault")
        code, r = post("seal", {"vault": "backup", "account": "tuta", "login": "dummy@tuta.test"})
        post("copy", {"vault": "backup", "what": "new", "entry_id": r["entry_id"]})
        tuta_pw = clipboard.read_text()
        ok(len(tuta_pw) == 24, "Tuta password made and put on the clipboard")
        ok(post("copy", {"what": "new", "entry_id": r["entry_id"]})[0] == 400, "entries are kept apart per vault")
        code, s = post("confirm", {"vault": "backup", "entry_id": r["entry_id"], "ok": True})
        bk = s["vaults"]["backup"]["accounts"]["tuta"]
        ok(bk["confirmed"] and bk["other"] == 1 and "tuta" not in s["accounts"], "Tuta locked in the backup vault only")
        code, r = post("open", {"vault": "backup"})
        ok(code == 400 and "Not yet" in r["error"], "backup vault refuses to open early")

        wait = unlock_ts - time.time() + 4
        print(f"waiting {wait:.0f}s for the unlock round...")
        time.sleep(max(0, wait))

        print("after the date")
        code, r = post("open")
        ok(code == 200 and [a["account"] for a in r["accounts"]] == ["discord", "tiktok", "proton"], "open lists accounts")
        code, r = post("reveal", {"id": "social/discord/discord.1"})
        ok(h(r["value"]) == h(pasted), "revealed discord password == the one pasted")
        post("copy", {"what": "secret", "id": "social/discord/discord.1"})
        ok(h(clipboard.read_text()) == h(pasted), "copy after opening")
        post("clear")

        print("relock")
        until = fmt(time.time() + 3600)
        code, s = post("relock", {"until": until})
        ok(code == 200 and s["pending_relock"] == ["discord", "tiktok", "proton"] and s["previous"], "relock")
        ok(s["accounts"]["proton"]["role"] == "mailbox" and s["accounts"]["tiktok"]["mailbox"] == "proton",
           "relock keeps which mailbox each account uses")
        ok("stage" not in s["accounts"]["proton"], "relock starts mailboxes fresh (no signed-in stage)")
        code, r = post("seal", {"account": "discord"})
        ok(r["has_current"], "relock: current password available")
        post("copy", {"what": "current", "entry_id": r["entry_id"]})
        ok(h(clipboard.read_text()) == h(pasted), "relock: current password copied first")
        post("copy", {"what": "new", "entry_id": r["entry_id"]})
        ok(h(clipboard.read_text()) != h(pasted), "relock: then the new one")
        code, s = post("confirm", {"entry_id": r["entry_id"], "ok": True})
        ok(s["pending_relock"] == ["tiktok", "proton"] and not s["relock_done"], "relock progress tracked")
        code, r = post("open")
        ok(code == 400, "new vault locked again")
        code, r = post("seal", {"account": "linkedin"})
        post("copy", {"what": "new", "entry_id": r["entry_id"]})
        ok(len(clipboard.read_text()) == 24, "password on clipboard before quitting")
        srv.stdin.close()
        srv.wait(timeout=10)
        ok(clipboard.read_text() == "", "quitting the app clears a password left on the clipboard")
        print(f"\nALL {n} UI CHECKS PASSED")
    finally:
        if srv.poll() is None:
            srv.kill()


if __name__ == "__main__":
    main()
