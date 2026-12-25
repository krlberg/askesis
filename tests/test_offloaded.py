"""Files that macOS keeps only in iCloud (it does that when the disk is nearly full): does Askesis still answer at once,
and does it never lose, damage or forget a copy because of it? Throwaway home. Run: python3 tests/test_offloaded.py"""
import json
import os
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
if len(sys.argv) > 1 and sys.argv[1] == "bridge":  # the engine, with files that take 2 s to download
    sys.path.insert(0, str(ROOT))
    from sociallock import core, ui
    flag = Path(os.environ["OFFLOADED"])
    away = set(json.loads(flag.read_text()))
    core.is_offloaded = lambda path, st=None: str(path) in away
    log = open(os.environ["OFFLOADED"] + ".log", "a", buffering=1)

    def slow(real):
        def read(self, *a, **k):
            if str(self) in away:
                log.write(f"{threading.current_thread() is threading.main_thread()} {self}\n")
                time.sleep(2)
                away.discard(str(self))
            return real(self, *a, **k)
        return read
    Path.read_bytes, Path.read_text = slow(Path.read_bytes), slow(Path.read_text)
    ui.run_bridge(core.Vault("social"))
    raise SystemExit

TMP = Path(tempfile.mkdtemp(prefix="askesis-offloaded-test-"))
for k in [k for k in os.environ if k.startswith("SOCIALLOCK_")]:
    del os.environ[k]
os.environ.update(HOME=str(TMP), SOCIALLOCK_PUZZLE_T="300000", SOCIALLOCK_TLE=str(ROOT / "bin/tle"), PYTHONDONTWRITEBYTECODE="1",
                  SOCIALLOCK_PASTEBOARD="askesis-offloaded-" + str(os.getpid()), OFFLOADED=str(TMP / "away.json"))
sys.path.insert(0, str(ROOT))
from sociallock import core, plain  # noqa: E402

CLOUD, DOCS = TMP / "Library/Mobile Documents/com~apple~CloudDocs", TMP / "Documents"
CLOUD.mkdir(parents=True)
DOCS.mkdir()
PY = os.environ.get("TEST_PY", "/usr/bin/python3")
n = 0


def ok(cond, what):
    global n
    if not cond:
        raise SystemExit(f"FAIL: {what}")
    n += 1
    print(f"  ok  {what}")


class Bridge:
    def __init__(self, away=()):
        (TMP / "away.json").write_text(json.dumps([str(a) for a in away]))
        (TMP / "away.json.log").write_text("")
        self.p = subprocess.Popen([PY, __file__, "bridge"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)

    def __call__(self, path, **body):
        t = time.time()
        self.p.stdin.write(json.dumps({"id": 1, "path": path, "body": body}) + "\n")
        self.p.stdin.flush()
        r = json.loads(self.p.stdout.readline())
        self.took = time.time() - t
        if not r["ok"]:
            raise SystemExit(f"FAIL: {path}: {r['error']}")
        return r["data"]

    def waited(self):
        """Downloads the window had to wait for, and the ones in the background."""
        log = (TMP / "away.json.log").read_text().splitlines()
        return [x for x in log if x.startswith("True")], [x for x in log if x.startswith("False")]

    def close(self):
        self.p.stdin.close()
        self.p.wait(30)


def files(base):
    return [p for p in base.rglob("*") if p.is_file()]


def contents(base):
    return {str(p.relative_to(base)): p.read_bytes() for p in files(base)}


try:
    keys = plain.crypt("setup")
    b = Bridge()
    b("init", days=3)
    b("protect", key=keys["key"], header=keys["header"])
    for a in ("linkedin", "my-forum"):
        b("account", account=a, login="me", label="My Forum" if a == "my-forum" else "")
        e = b("save", account=a)["entry_id"]
        b("confirm", vault="social", entry_id=e, ok=True)
    b.close()
    (core.STORE / "device-key.json").write_text(json.dumps({"vault_id": keys["header"]["vault_id"]}))
    before = contents(CLOUD)

    print("a normal start, once every copy has been seen")
    b = Bridge(files(CLOUD))
    k = b("key-files")
    first = b.took
    ok(first < 1.5 and k["state"] == "locked" and k["headers"] == [keys["header"]], f"unlocking can begin at once ({first:.2f} s)")
    b("unlock", key=keys["key"])
    ok(b.took < 1.5, f"and opens without waiting ({b.took:.2f} s)")
    s = b("status")
    ok(all(c["state"] == "up to date" for c in s["copies"]), "copies that are only in iCloud count as up to date")
    ok(b("check-passwords")["places"][2]["good"] == 2, "so do the passwords there")
    time.sleep(2)
    ok(b.waited() == ([], []), "nothing was downloaded")
    ok(contents(CLOUD) == before, "and nothing in iCloud was changed")

    print("sealing while the copies are only in iCloud")
    b("account", account="linkedin", label="Work", site="linkedin.com")
    a = b("seal-saved", account="linkedin", days=2, method="drand")["accounts"]["linkedin"]
    ok(a["label"] == "Work" and a["site"] == "linkedin.com" and a["passwords"] == 1, "a website keeps its name and address when it's sealed")
    a = b("account", account="linkedin", label="Old work", site="")["accounts"]["linkedin"]
    ok(a["label"] == "Old work" and a["passwords"] == 1 and a["vault"] == "own-linkedin", "and can be renamed while sealed")
    ok(not list((CLOUD / "Askesis/Passwords").glob("linkedin*")), "the unsealed copy in iCloud is removed too")
    ok((CLOUD / "Askesis/Vaults/own-linkedin/key.tle").exists(), "and the seal is saved there")
    b.close()

    print("files nothing is known about (another Mac changed them, or the first start)")
    (core.STORE / "copies-seen.json").unlink()
    before = contents(CLOUD)
    away = [f for f in files(CLOUD) if "tool" not in str(f)]
    b = Bridge(away)
    b("key-files")
    ok(b.took < 1.5, f"unlocking still begins at once ({b.took:.2f} s)")
    b("unlock", key=keys["key"])
    ok(b.took < 1.5, f"and opens without waiting ({b.took:.2f} s)")
    b("status")
    ok(b.took < 1, f"the list too ({b.took:.2f} s)")
    ok(not b.waited()[0], "the window never waits for a download")
    end = time.time() + 60
    while time.time() < end and b("status") and not all(c["state"] == "up to date" for c in b("status")["copies"]):
        time.sleep(0.5)
    if not all(c["state"] == "up to date" for c in b("status")["copies"]):
        print(b("status")["copies"], len(b.waited()[1]), "read of", len(away))
    ok(all(c["state"] == "up to date" for c in b("status")["copies"]), "they're read in the background, then count again")
    ok(b.waited()[1] and not b.waited()[0], f"{len(b.waited()[1])} were read there")
    ok(b.took < 1, "and it answers meanwhile")
    after = contents(CLOUD)
    ok(all(after.get(f) == d for f, d in before.items()) and not [f for f in after if "damaged" in f or "older" in f],
       "every copy is still what it was, none set aside")
    b.close()

    print("archived vaults and iPhone locks that are only in iCloud")
    arch, own = CLOUD / "Askesis/Archive", CLOUD / "Askesis/Vaults/own-linkedin"
    names = ["own-linkedin-archived-1", "own-linkedin-archived-1 (older 2)", "own-linkedin-archived-3", "own-linkedin-archived-4"]
    for name in names:
        shutil.copytree(own, arch / name)
    (arch / names[2] / "accounts.json").write_text("{}")  # the same vault, but not the same copy
    (arch / names[3] / "public.pem").write_text("another key")
    lock = json.dumps({"id": "20260101-120000-abcdef", "device": "iphone", "until": 1767268800.0, "label": "Test", "capsule": "x", "installed": True})
    for d in (core.STORE / "phone-locks", CLOUD / "Askesis/iPhone"):
        d.mkdir(parents=True, exist_ok=True)
        (d / "20260101-120000-abcdef.json").write_text(lock)
    away = files(arch) + files(CLOUD / "Askesis/iPhone")
    b = Bridge(away)
    b("key-files")
    b("unlock", key=keys["key"])
    ok(b.took < 1.5 and not b.waited()[0], f"opening doesn't wait for any of them ({b.took:.2f} s)")
    ok([x["id"] for x in b("phone", device="iphone")["locks"]] == ["20260101-120000-abcdef"] and b.took < 1.5, f"nor does the iPhone page ({b.took:.2f} s)")
    ok(all((arch / x).is_dir() for x in names), "and none is removed unread")
    b.close()
    b = Bridge()
    b("key-files")
    b("unlock", key=keys["key"])
    b.close()
    ok([(arch / x).is_dir() for x in names] == [True, False, True, True], "once they're here, only the copy that's the same byte for byte goes")

    print("a damaged copy is still found and repaired")
    f = next((CLOUD / "Askesis/Passwords").glob("my-forum*"))
    good = f.read_bytes()
    f.write_bytes(good[:-30] + b"x" * 30)
    b = Bridge()
    b("key-files")
    b("unlock", key=keys["key"])
    ok(f.read_bytes() == good or json.loads(f.read_text()) == json.loads(good), "in the passwords")
    v = CLOUD / "Askesis/Vaults/social/accounts.json"
    good = v.read_bytes()
    v.write_bytes(good.replace(b"My Forum", b"My Porum"))
    b("account", account="my-forum", login="you")
    ok(v.read_bytes() == (core.STORE / "vaults/social/accounts.json").read_bytes(), "and in the account list")
    b.close()

    print("a new Mac, with everything only in iCloud")
    shutil.rmtree(core.STORE)
    shutil.rmtree(DOCS / "Askesis")
    b = Bridge([f for f in files(CLOUD) if "tool" not in str(f)])
    k = b("key-files", all=True)
    ok(keys["header"] in k["headers"], "the key file is fetched, so the paper key works")
    b("unlock", key=plain.crypt("recover", header=keys["header"], recovery=keys["recovery"])["key"])
    end = time.time() + 60
    while time.time() < end and b("check-passwords")["places"][0]["good"] < 1:
        time.sleep(1)
    ok(b("check-passwords")["places"][0]["good"] == 1, "and the passwords come back to this Mac")
    ok("my-forum" in b("status")["accounts"], "with the list")
    b.close()
    print(f"\nAll {n} checks passed.")
finally:
    shutil.rmtree(TMP, ignore_errors=True)
