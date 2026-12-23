"""Saved-password encryption: does it leak, can it lose anything, does the paper key bring everything back?
Uses a throwaway home folder laid out like an older Askesis. Run: python3 tests/test_protect.py"""
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="askesis-protect-test-"))
for k in [k for k in os.environ if k.startswith("SOCIALLOCK_")]:
    del os.environ[k]
ENVV = dict(os.environ, HOME=str(TMP), SOCIALLOCK_PUZZLE_T="300000", SOCIALLOCK_TLE=str(ROOT / "bin/tle"), PYTHONDONTWRITEBYTECODE="1",
            SOCIALLOCK_PASTEBOARD="askesis-protect-test-" + str(os.getpid()))
os.environ.update(ENVV)
sys.path.insert(0, str(ROOT))
from sociallock import clipboard, core, plain  # noqa: E402

PY = os.environ.get("TEST_PY", "/usr/bin/python3")
DOCS, CLOUD = TMP / "Documents", TMP / "Library/Mobile Documents/com~apple~CloudDocs"
LOCAL = core.STORE / "saved"
n = 0


def ok(cond, what):
    global n
    if not cond:
        raise SystemExit(f"FAIL: {what}")
    n += 1
    print(f"  ok  {what}")


class Bridge:
    def __init__(self):
        self.p = subprocess.Popen([PY, "-m", "sociallock", "bridge", "--wait", "8"], cwd=ROOT, env=ENVV,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)

    def __call__(self, path, **body):
        self.p.stdin.write(json.dumps({"id": 1, "path": path, "body": body}) + "\n")
        self.p.stdin.flush()
        r = json.loads(self.p.stdout.readline())
        return (200, r["data"]) if r["ok"] else (400, {"error": r["error"]})

    def close(self):
        self.p.stdin.close()
        self.p.wait(15)


def grep(text):
    """Every file under the throwaway home that contains this text."""
    return [str(f.relative_to(TMP)) for f in TMP.rglob("*") if f.is_file() and text.encode() in f.read_bytes()]


def put(folder, name, text, t):
    folder.mkdir(parents=True, exist_ok=True)
    (folder / name).write_text(text)
    os.utime(folder / name, (t, t))


def items(folder, account=""):
    return sorted(folder.glob(f"{account}*.askesis"))


def main():
    assert str(core.STORE).startswith(str(TMP)), "must never touch the real folders"
    now = time.time()
    CLOUD.mkdir(parents=True)
    old_name = "SocialLock saved passwords"
    for f in (LOCAL, DOCS / old_name, CLOUD / old_name):
        put(f, "linkedin.txt", "LINKEDIN-now-1234", now - 50)
        put(f, "proton.txt", "PROTON-now-123456", now - 500)
        put(f, "proton older 2026-12-08 225553.txt", "PROTON-old-123456", now - 900)
    v = core.Vault("social")
    v.create(now + 86400)
    v.set_meta("linkedin", plain="saved")
    v.set_meta("proton", plain="pending", role="mailbox", provider="proton")
    v.mirror()
    for base in (DOCS, CLOUD):  # the old layout: one folder per vault, and an archived vault saved twice
        shutil.move(str(base / "Askesis/Vaults/social"), str(base / "SocialLock vault - social"))
        shutil.rmtree(base / "Askesis")
        a = base / "SocialLock vault - social-archived-20261217-132014"
        shutil.copytree(base / "SocialLock vault - social", a)
        (a / "entries").mkdir(exist_ok=True)
        (a / "entries/reddit.1.json").write_text("{}")
        shutil.copytree(a, base / "SocialLock vault - social (older 2026-12-17 132014)")
        d = base / "SocialLock vault - social (older 2026-12-16 000000)"
        shutil.copytree(a, d)
        (d / "entries/x.1.json").write_text('{"different": 1}')

    print("one folder")
    b = Bridge()
    code, s = b("status")
    ok(all([p.name for p in sorted(base.iterdir()) if not p.name.startswith(".")] == ["Askesis"] for base in (DOCS, CLOUD)),
       "Documents and iCloud each have one Askesis folder and nothing else")
    ok(all((base / "Askesis/Vaults/social/key.tle").exists() and len(list((base / "Askesis/Archive").iterdir())) == 2 for base in (DOCS, CLOUD)),
       "the live vault moved; the identical duplicate went, the archived vault and the different one stayed")
    ok(all(c["state"] == "up to date" for c in s["copies"]) and s["exists"], "and its copies count as up to date")
    ok(s["protection"] == dict(s["protection"], state="none", readable_left=9), "readable files are noticed")
    ok(b("copy", what="saved", account="linkedin")[0] == 200 and clipboard.read_text() == "LINKEDIN-now-1234", "still usable before setup")

    print("setup")
    keys = plain.crypt("setup")
    wrong = plain.crypt("setup")
    ok(b("protect", key=wrong["key"], header=keys["header"])[0] == 400 and not (LOCAL / plain.HEADER).exists() and grep("LINKEDIN-now"),
       "a key that doesn't match its key file changes nothing")
    code, s = b("protect", key=keys["key"], header=keys["header"])
    ok(code == 200 and s["protection"] == dict(s["protection"], state="unlocked", readable_left=0, unchecked=[]), "protected, no readable files left")
    ok(not grep("LINKEDIN-now") and not grep("PROTON-now") and not grep("PROTON-old"), "no password is readable in any file anywhere")
    ok(not grep(keys["key"]) and not grep(keys["recovery"]) and not grep(plain.crypt_path().name + "KEY"), "nor is the vault key or the recovery key")
    pw = DOCS / "Askesis/Passwords"
    ok(all(len(items(p)) == 3 for p in (LOCAL, pw, CLOUD / "Askesis/Passwords")), "all three versions are in all three places")
    ok(len({f.stat().st_size for f in items(LOCAL, "proton")}) == 1 and b("status")[1]["accounts"]["proton"]["plain_older"] == 1, "older version kept")
    b("copy", what="saved", account="proton", index=0)
    first = clipboard.read_text()
    b("copy", what="saved", account="proton", index=1)
    ok((first, clipboard.read_text()) == ("PROTON-now-123456", "PROTON-old-123456"), "current and older are in the right order")
    ok(b("protect", key=wrong["key"], header=wrong["header"])[0] == 400, "setup can't run again over existing passwords")

    print("locking")
    b("lock")
    ok(all(b(p, what="saved", account="linkedin", vault="social")[0] == 400 for p in ("copy", "save", "open", "reveal", "seal", "seal-saved", "reseal", "paste")),
       "locked: nothing can be copied, opened, saved or sealed")
    ok(b("unlock", key=wrong["key"])[0] == 400 and b("status")[1]["protection"]["state"] == "locked", "a wrong key doesn't unlock")
    ok(b("unlock", key=keys["key"])[0] == 200, "the right one does")
    e = b("save", account="linkedin")[1]
    b("copy", what="new", entry_id=e["entry_id"])
    new = clipboard.read_text()
    b("lock"); b("unlock", key=keys["key"])
    ok(b("copy", what="new", entry_id=e["entry_id"])[0] == 200 and clipboard.read_text() == new, "locking halfway through a change loses nothing")
    b("copy", what="current", entry_id=e["entry_id"])
    ok(clipboard.read_text() == "LINKEDIN-now-1234" and not grep(new), "the one before it is still there; the new one isn't readable on disk")

    print("tampering and damage")
    plain.unlock(keys["key"])
    f = items(pw, "linkedin")[-1]
    r = json.loads(f.read_text())
    f.write_text(json.dumps(dict(r, account="proton", created=r["created"] + 10**9)))  # passed off as Proton's newest
    ok(plain.read("proton") == "PROTON-now-123456", "a file relabelled as another account is rejected")
    plain.sync()
    ok(plain.read("linkedin") == new and json.loads(f.read_text()) == r, "and the real one is put back")
    f.write_text("{half a fi")
    (LOCAL / f.name).unlink()
    plain.sync()
    ok((LOCAL / f.name).exists() and json.loads(f.read_text()) == r, "a cut-off file and a deleted one are repaired from iCloud")
    (LOCAL / plain.HEADER).write_text("garbage")
    (pw / plain.HEADER).write_text(json.dumps(wrong["header"]))
    plain.lock()
    plain.unlock(keys["key"])
    ok(all(json.loads((p / plain.HEADER).read_text()) == keys["header"] for p in plain.places()) and list(pw.glob("askesis-key *.json")),
       "damaged and swapped key files are repaired; the foreign one is kept, not overwritten")
    evil = plain.crypt("setup")
    fake = dict(evil["header"], vault_id=keys["header"]["vault_id"], rev=99)
    (LOCAL / plain.HEADER).write_text(json.dumps(fake))
    plain.lock()
    plain.unlock(keys["key"])
    ok(json.loads((LOCAL / plain.HEADER).read_text()) == keys["header"], "a forged newer key file is not trusted")

    print("a drive with old readable files comes back")
    usb = TMP / "usb"
    put(usb / "Askesis/Passwords", "linkedin.txt", "LINKEDIN-now-1234", now - 5000)
    put(usb / "Askesis/Passwords", "proton.txt", "PROTON-ancient-12", now - 90000)
    ok(b("backup-folders", add=str(usb))[0] == 200, "added")
    b("lock"); s = b("unlock", key=keys["key"])[1]
    ok(not grep("ancient-12") and not grep("LINKEDIN-now") and s["protection"]["readable_left"] == 0, "its readable files are encrypted too")
    ok(plain.history("proton") == ["PROTON-now-123456", "PROTON-old-123456", "PROTON-ancient-12"] and plain.read("linkedin") == new,
       "as older versions: they never take over as the current password")

    print("review findings")
    bad = items(LOCAL, "linkedin")[0]
    for i, text in enumerate(('{"data": "\\ud800"}', '[1]', 'NaN', json.dumps(dict(r, id="f" * 32, data="\ud800")))):
        (LOCAL / f"linkedin bad{i}.askesis").write_text(text)
    for text in ('[1]', json.dumps(dict(keys["header"], rev=float("nan"))), '{"vault_id": 5}'):
        (LOCAL / plain.HEADER).write_text(text)
        b("lock")
        ok(b("unlock", key=keys["key"])[0] == 200 and b("key-files")[0] == 200, "a malformed file can't block unlocking")
    for f in LOCAL.glob("linkedin bad*"):
        f.unlink()
    b("own-date", account="proton", method="puzzle", puzzle_days=1)
    late = DOCS / "Askesis/Passwords"
    ok(b("seal-saved", account="proton", method="puzzle", puzzle_days=1)[0] == 200 and not items(late, "proton"), "Proton sealed")
    put(late, "proton.txt", "PROTON-now-123456", now - 99999)   # known: it was sealed
    put(late, "proton older 1.txt", "PROTON-unknown-123", now - 99999)  # never seen before
    b("lock"); s = b("unlock", key=keys["key"])[1]
    plain.lock(); plain.unlock(keys["key"])
    ok(plain.history("proton") == ["PROTON-unknown-123"] and not grep("PROTON-now") and not grep("unknown-123") and s["accounts"]["proton"]["plain"] == "unconfirmed",
       "a sealed password that comes back is removed; one never seen is kept, not shredded")
    os.chflags(CLOUD / "Askesis/Passwords", stat.UF_IMMUTABLE)
    k2 = plain.crypt("rekey", key=keys["key"], header=keys["header"])
    code, _ = b("new-recovery", header=k2["header"])
    os.chflags(CLOUD / "Askesis/Passwords", 0)
    ok(code == 400 and all(json.loads((p / plain.HEADER).read_text()) == keys["header"] for p in plain.places()),
       "a new recovery key is all or nothing: iCloud not writable, so the old one still works everywhere")
    put(DOCS / old_name, "late.txt", "LATE-readable-123", now)
    ok(b("status")[1]["protection"]["readable_left"] == 1, "a readable file in an old folder is reported")
    os.chmod(DOCS / old_name, 0o000)
    ok(b("status")[1]["protection"]["unchecked"], "and so is a folder that can't be looked in")
    os.chmod(DOCS / old_name, 0o700)
    b("lock"); b("unlock", key=keys["key"])
    ok(not grep("LATE-readable") and plain.read("late") == "LATE-readable-123", "it's encrypted from there too")
    accs = core.Vault("social").accounts
    b("start-over", confirm="archive"); s = b("init", days=1)[1]
    ok({"linkedin", "late", "proton"} <= set(s["accounts"]), "after Start Over, saved passwords still have a row")

    print("a place that can't be written")
    put(LOCAL, "x.txt", "ONLY-HERE-123456", now)
    for p in plain.places():
        os.chmod(p, 0o500)
    real, plain._write = plain._write, lambda *a: False
    plain.migrate()
    plain._write = real
    for p in plain.places():
        os.chmod(p, 0o700)
    ok((LOCAL / "x.txt").read_text() == "ONLY-HERE-123456", "if encrypted copies can't be saved, the readable one is kept")
    plain.migrate()
    ok(plain.read("x") == "ONLY-HERE-123456" and not grep("ONLY-HERE"), "and it's converted once they can")

    print("a new Mac, with only iCloud and the paper")
    b.close()
    want = {a: plain.history(a) for a in ("linkedin", "proton", "x")}
    plain.lock()
    shutil.rmtree(core.STORE); shutil.rmtree(DOCS); shutil.rmtree(usb)
    DOCS.mkdir()
    ok(plain.state() == "locked", "it knows there are protected passwords")
    try:
        plain.crypt("recover", header=plain.header(), recovery=wrong["recovery"])
        bad = False
    except core.SocialLockError:
        bad = True
    ok(bad, "someone else's recovery key doesn't open it")
    key = plain.crypt("recover", header=plain.header(), recovery=keys["recovery"].lower().replace("-", " "))["key"]
    b = Bridge()
    s = b("unlock", key=key)[1]
    plain.unlock(key)
    ok({a: plain.history(a) for a in want} == want and len(items(LOCAL)) == len(items(CLOUD / "Askesis/Passwords")), "every password and older version is back")
    ok(s["accounts"]["linkedin"]["plain"] == "unconfirmed", "with the account list")

    print("sealed passwords have both locks")
    b("lock"); b("unlock", key=key); plain.unlock(key)
    b("own-date", account="reddit", method="puzzle", puzzle_days=1) if b("account", account="reddit", login="")[0] == 200 else None
    e = b("seal", vault="own-reddit", account="reddit")[1]["entry_id"]
    b("copy", vault="own-reddit", what="new", entry_id=e)
    red = clipboard.read_text()
    b("confirm", vault="own-reddit", entry_id=e, ok=True)
    ok(b("open", vault="own-reddit")[0] == 400, "unlocked with the right key, and it still doesn't open early")
    b("solve", vault="own-reddit")
    for _ in range(200):
        if b("status")[1]["accounts"]["reddit"]["is_open"]:
            break
        time.sleep(0.1)
    rv = core.Vault("own-reddit")
    b("lock"); plain.lock()
    ok(b("open", vault="own-reddit")[0] == 400, "its time has come, but Askesis is locked: it doesn't open")
    raw = core.unseal(json.loads(next((rv.path / "entries").glob("*.json")).read_text()), rv.private_key())
    ok(raw.startswith(core.WRAPPED) and red not in raw, "someone with only the files gets nothing readable, even then")
    b("unlock", key=key)
    sid = b("open", vault="own-reddit")[1]["accounts"][0]["secrets"][0]["id"]
    b("copy", what="secret", id=sid)
    ok(clipboard.read_text() == red, "the time and the key together open it")
    (TMP / "raw.txt").write_text(raw)
    got = subprocess.run([str(plain.crypt_path()), "unwrap", str(CLOUD / "Askesis/Passwords"), str(TMP / "raw.txt")], input=keys["recovery"] + "\n", capture_output=True, text=True).stdout
    ok(red in got, "without Askesis, the paper key and the tool open it too")
    ok(b("reseal", account="reddit", method="puzzle", puzzle_days=1)[0] == 200, "lock again with the same password works")

    print("recovery phrases")
    words = "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima"
    def note_files():
        return [f for d in (LOCAL, DOCS / "Askesis/Passwords", CLOUD / "Askesis/Passwords") for f in d.glob("discord_recovery*.askesis")]
    def wait_open(a):
        b("solve", vault="own-" + a)
        for _ in range(200):
            if b("status")[1]["accounts"][a]["is_open"]:
                return
            time.sleep(0.1)
    clipboard.copy_secret(words)
    code, s = b("save-note", account="discord")
    ok(code == 200 and s["accounts"]["discord"]["note"] and len(note_files()) == 3 and clipboard.read_text() == "", "saved in three places, clipboard cleared")
    ok(not grep("foxtrot"), "and readable nowhere")
    ok("discord_recovery" not in s["accounts"], "it isn't an account of its own")
    b("lock")
    ok(b("copy", what="note", account="discord")[0] == 400, "locked: it can't be copied")
    s = b("unlock", key=key)[1]
    b("copy", what="note", account="discord")
    ok(clipboard.read_text() == words and "discord_recovery" not in s["accounts"], "unlocked: it comes back exactly")
    e = b("save", account="discord")[1]["entry_id"]
    b("confirm", vault="social", entry_id=e, ok=True)
    ok(b("status")[1]["accounts"]["discord"]["note"], "a new saved password leaves it alone")
    s = b("seal-saved", account="discord", method="puzzle", puzzle_days=1)[1]
    ok(not s["accounts"]["discord"]["note"] and not note_files() and b("copy", what="note", account="discord")[0] == 400, "sealing the account seals it too")
    clipboard.copy_secret(words + " two")
    s = b("save-note", account="discord")[1]
    ok(not s["accounts"]["discord"]["note"] and not note_files(), "saved while the account is sealed: goes straight into the seal")
    wait_open("discord")
    got = [x for x in b("open", vault="own-discord")[1]["accounts"][0]["secrets"] if x["kind"] == "recovery"]
    texts = []
    for x in got:
        b("copy", what="secret", id=x["id"])
        texts.append(clipboard.read_text())
    ok(texts == [words + " two", words], "once it opens, both are there, newest first")
    ok(b("reseal", account="discord", method="puzzle", puzzle_days=1)[0] == 200 and b("open", vault="own-discord")[0] == 400, "lock again")
    wait_open("discord")
    ok(sum(x["kind"] == "recovery" for x in b("open", vault="own-discord")[1]["accounts"][0]["secrets"]) == 2, "takes them along")

    # the other way to seal: a new password that's sealed from the start
    def tiktok_files():
        return [f for d in (LOCAL, DOCS / "Askesis/Passwords", CLOUD / "Askesis/Passwords") for f in d.glob("tiktok_recovery*.askesis")]
    clipboard.copy_secret(words)
    b("save-note", account="tiktok")
    r1 = b("own-date", account="tiktok", method="puzzle", puzzle_days=1)
    r2 = b("seal", vault="own-tiktok", account="tiktok")
    ok(r1[0] == r2[0] == 200, f"sealing starts {r1[1].get('error', '')} {r2[1].get('error', '')}")
    e = r2[1]["entry_id"]
    ok(len(tiktok_files()) == 3, "a new sealed password that isn't confirmed yet: the phrase stays reachable")
    b("confirm", vault="own-tiktok", entry_id=e, ok=False)
    ok(len(tiktok_files()) == 3, "the site didn't take it: still reachable")
    r2 = b("seal", vault="own-tiktok", account="tiktok")
    ok(r2[0] == 200, f"a second try {r2[1].get('error', '')}")
    e = r2[1]["entry_id"]
    b("confirm", vault="own-tiktok", entry_id=e, ok=True)
    ok(not tiktok_files() and not b("status")[1]["accounts"]["tiktok"]["note"] and b("open", vault="own-tiktok")[0] == 400, "the site took it: both are sealed")
    for d in (DOCS, CLOUD):
        ok(len(list((d / "Askesis/Vaults/own-tiktok/entries").glob("*.json"))) == 3, f"with a full copy in {d.name}")
    wait_open("tiktok")
    x = [x for x in b("open", vault="own-tiktok")[1]["accounts"][0]["secrets"] if x["kind"] == "recovery"][0]
    b("copy", what="secret", id=x["id"])
    ok(clipboard.read_text() == words, "and the phrase comes back word for word")
    clipboard.copy_secret(words)
    b("save-note", account="linkedin")
    plain.unlock(key)
    want["linkedin_recovery"] = [words]

    print("checking every copy")
    got = b("check-passwords")[1]["places"]
    ok(len(got) == 3 and all(x["good"] == x["total"] > 3 and x["key"] and x["readable"] == 0 for x in got), "every password opens in all three places")
    f = sorted((CLOUD / "Askesis/Passwords").glob("*.askesis"))[0]
    keep = f.read_bytes()
    f.write_bytes(keep.replace(json.loads(keep)["data"][:8].encode(), b"AAAAAAAA"))
    cloud = [x for x in b("check-passwords")[1]["places"] if "Mobile Documents" in x["path"]][0]
    ok(cloud["good"] == cloud["total"] - 1 and "uploaded" in cloud, "a damaged iCloud copy is noticed")
    f.write_bytes(keep)
    rep = (TMP / "store/last-check.json").read_text() if (TMP / "store/last-check.json").exists() else (core.STORE / "last-check.json").read_text()
    ok("linkedin" not in rep and "proton" not in rep, "the report has counts, no names")
    b("lock")
    ok(b("check-passwords")[0] == 400, "and it needs the app unlocked")
    b("unlock", key=key)
    b("copy", what="note", account="linkedin")
    clipboard.copy_secret("something you copied yourself")
    b("clear")
    ok(clipboard.read_text() == "something you copied yourself", "clearing leaves what you copied since")
    b("copy", what="note", account="linkedin"); b("clear")
    ok(clipboard.read_text() == "", "and clears its own")

    print("set up again before iCloud caught up")
    b.close(); plain.lock()
    held = TMP / "held"
    shutil.move(str(CLOUD / "Askesis/Passwords"), str(held)); shutil.rmtree(LOCAL); shutil.rmtree(DOCS / "Askesis/Passwords")
    b = Bridge()
    second = plain.crypt("setup")
    ok(b("protect", key=second["key"], header=second["header"])[0] == 200, "a second setup, with nothing there yet")
    b("save", account="linkedin")
    for f in held.iterdir():
        if f.is_file():
            shutil.copy(f, CLOUD / "Askesis/Passwords" / f.name)  # the first setup's files arrive, key file included
    b("lock"); s = b("unlock", key=second["key"])[1]
    ok(s["protection"]["other_vaults"] == 1, "the app notices the other setup")
    ok(b("merge", key=plain.crypt("setup")["key"])[0] == 400, "a wrong key adds nothing")
    out = plain.crypt("recover", header=[h for h in plain.headers() if h["vault_id"] == keys["header"]["vault_id"]][0], recovery=keys["recovery"])
    s = b("merge", key=out["key"])[1]
    plain.unlock(second["key"])
    ok(s["protection"]["other_vaults"] == 0 and all(set(want[a]) <= set(plain.history(a)) for a in want), "its paper key brings every password and recovery phrase in")
    b("solve", vault="own-reddit")
    for _ in range(200):
        if b("status")[1]["accounts"]["reddit"]["is_open"]:
            break
        time.sleep(0.1)
    r = b("open", vault="own-reddit")[1]["accounts"][0]["secrets"][0]
    b("copy", what="secret", id=r["id"])
    ok(clipboard.read_text() == red, "and what was sealed under the first setup still opens")
    tool = subprocess.run([str(plain.crypt_path()), "recover", str(CLOUD / "Askesis/Passwords")], input=keys["recovery"] + "\n", capture_output=True, text=True).stdout
    ok(want["linkedin"][0] in tool, "the recovery tool finds the set-aside key file too")
    keys, key = second, second["key"]
    want = {a: plain.history(a) for a in want}

    print("a new recovery key")
    old = plain.header()
    new_k = plain.crypt("rekey", key=key, header=old)
    ok(b("new-recovery", header=old)[0] == 400 and b("new-recovery", header=new_k["header"])[0] == 200, "replaced")
    b.close()
    plain.lock()
    try:
        plain.crypt("recover", header=plain.header(), recovery=keys["recovery"])
        bad = False
    except core.SocialLockError:
        bad = True
    ok(bad and plain.crypt("recover", header=plain.header(), recovery=new_k["recovery"])["key"] == key, "the old paper stops working, the new one works")

    print("without Askesis at all")
    folder = CLOUD / "Askesis/Passwords"
    out = subprocess.run([str(folder / "recovery tool/askesis-crypt"), "recover", str(folder)], input=new_k["recovery"] + "\n", capture_output=True, text=True).stdout
    ok(all(pw in out for h in want.values() for pw in h), "the tool in the backup folder opens everything with the paper key")
    built = TMP / "built"
    subprocess.run(["swiftc", str(folder / "recovery tool/VaultCrypto.swift"), str(folder / "recovery tool/main.swift"), "-o", str(built)], check=True, capture_output=True)
    out = subprocess.run([str(built), "recover", str(folder)], input=new_k["recovery"] + "\n", capture_output=True, text=True).stdout
    ok(want["linkedin"][0] in out, "and so does one built from the sources next to it")
    print(f"\nALL {n} PROTECTION CHECKS PASSED")


if __name__ == "__main__":
    try:
        main()
    finally:
        shutil.rmtree(TMP, ignore_errors=True)
