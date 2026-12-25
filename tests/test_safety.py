"""Disaster tests: can a password ever get lost? Throwaway vaults, folders and clipboard; no waiting.
Run: python3 tests/test_safety.py"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="sociallock-safety-test-"))
ENVV = dict(os.environ, SOCIALLOCK_STORE=str(TMP / "store"),
            SOCIALLOCK_COPY_DIRS=os.pathsep.join([str(TMP / "Documents copy"), str(TMP / "iCloud copy")]),
            SOCIALLOCK_PUZZLE_T="300000", SOCIALLOCK_TLE=str(ROOT / "bin/tle"), PYTHONDONTWRITEBYTECODE="1",
            SOCIALLOCK_PASTEBOARD="sociallock-safety-test-" + str(os.getpid()),
            SOCIALLOCK_SAVED_DIRS=os.pathsep.join([str(TMP / "saved mac"), str(TMP / "saved docs"), str(TMP / "saved icloud")]))
os.environ.update(ENVV)
sys.path.insert(0, str(ROOT))
from sociallock import clipboard, core, plain  # noqa: E402

PY = os.environ.get("TEST_PY", "/usr/bin/python3")
VAULTS = TMP / "store" / "vaults"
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
        self.i = 0

    def __call__(self, path, **body):
        self.i += 1
        self.p.stdin.write(json.dumps({"id": self.i, "path": path, "body": body}) + "\n")
        self.p.stdin.flush()
        r = json.loads(self.p.stdout.readline())
        return (200, r["data"]) if r["ok"] else (400, {"error": r["error"]})

    def close(self):
        self.p.stdin.close()
        self.p.wait(15)


def wait_open(b, account, tries=150):
    b("solve", vault=f"own-{account}")  # puzzles only run once asked ("Start Unlocking")
    for _ in range(tries):
        s = b("status")[1]
        if s["accounts"].get(account, {}).get("is_open"):
            return s
        time.sleep(0.2)
    return s


def main():
    b = Bridge()
    b("init", days=1)
    b("account", account="instagram", login="dummy_ig")
    b("account", account="proton", role="mailbox", provider="proton", login="dummy@proton.test")
    b("own-date", account="instagram", method="puzzle", puzzle_days=1)
    e = b("seal", vault="own-instagram", account="instagram")[1]["entry_id"]
    b("copy", vault="own-instagram", what="new", entry_id=e)
    ig_pw = clipboard.read_text()
    b("confirm", vault="own-instagram", entry_id=e, ok=True)
    keys = plain.crypt("setup")
    b("protect", key=keys["key"], header=keys["header"])
    b("save", account="proton")
    b("copy", what="new", entry_id="plain:proton")
    proton_pw = clipboard.read_text()
    b("confirm", entry_id="plain:proton", ok=True)
    b.close()

    print("the Mac's folder is lost")
    shutil.rmtree(VAULTS / "own-instagram")
    shutil.rmtree(VAULTS / "social")
    v = core.Vault("social", VAULTS / "social")
    try:
        v.create(time.time() + 86400)
        made = True
    except core.SocialLockError as err:
        made = "Restore" in str(err)
    ok(made is True and not v.exists, "a new vault is never made over an existing copy")
    b = Bridge()
    code, s = b("status")
    ok(s["protection"]["state"] == "locked" and b("open", vault="own-instagram")[0] == 400, "a fresh start is locked: nothing opens")
    ok(b("unlock", key=keys["key"])[0] == 200, "and the key unlocks it")
    plain.unlock(keys["key"])
    ok(s["exists"] and s["accounts"]["instagram"]["confirmed"] and s["accounts"]["instagram"]["vault"] == "own-instagram",
       "opening the app restores both vaults from their copies")
    s = wait_open(b, "instagram")
    r = b("open", vault="own-instagram")[1]
    sid = r["accounts"][0]["secrets"][0]["id"]
    ok(b("reveal", id=sid)[1]["value"] == ig_pw, "and the restored password is the right one")

    print("damage never spreads to the copies")
    copy = TMP / "Documents copy" / "Askesis/Vaults/social" / "accounts.json"
    good = copy.read_text()
    (VAULTS / "social" / "accounts.json").write_text("{broken")
    ok(core.Vault("social", VAULTS / "social").mirror() == [] and copy.read_text() == good,
       "a broken account list is never copied over a good one")
    (VAULTS / "social" / "accounts.json").write_text(good)
    ent = sorted((VAULTS / "own-instagram" / "entries").glob("*.json"))[0]
    ent.unlink()
    core.Vault("own-instagram", VAULTS / "own-instagram").mirror()
    ok((TMP / "iCloud copy" / "Askesis/Vaults/own-instagram" / "entries" / ent.name).exists(),
       "a file missing here is never deleted from the copies")
    shutil.copy(TMP / "iCloud copy" / "Askesis/Vaults/own-instagram" / "entries" / ent.name, ent)

    print("a list that forgot an entry")
    ov = core.Vault("own-instagram", VAULTS / "own-instagram")
    accs = ov.accounts
    accs["instagram"]["entries"] = []
    ov._save_accounts(accs)
    data = ov.open()
    ok(any(x["value"] == ig_pw for x in data.get("instagram", {}).get("secrets", [])), "opening still finds the sealed file")

    print("lock again, twice")
    code, s = b("relock", vault="own-instagram", method="puzzle", puzzle_days=1)
    ok(code == 200 and (VAULTS / "own-instagram.previous").exists(), "the old vault is kept as .previous")
    older = [p for p in (TMP / "iCloud copy/Askesis/Archive").iterdir() if p.name.startswith("own-instagram (older")]
    ok(len(older) == 1 and (older[0] / "puzzle.json").exists() and any((older[0] / "entries").glob("*.json")),
       "the old vault's copy (old key, old password) is moved aside, not overwritten")
    wait_open(b, "instagram")
    code, s = b("relock", vault="own-instagram", method="puzzle", puzzle_days=1)
    archived = [p for p in (TMP / "store" / "archive").iterdir() if p.is_dir() and p.name.startswith("own-instagram-archived-")]
    ok(code == 200 and len(archived) == 1, f"a second Lock Again archives the oldest one; nothing is deleted {s.get('error') if code != 200 else ''}")

    print("can't remove an account that holds a password")
    code, r = b("remove-account", account="proton")
    ok(code == 400, "an account with a saved password stays on the list")
    code, r = b("remove-account", account="instagram")
    ok(code == 400, "an account with its own sealed vault stays on the list")

    print("saved (not sealed) copies heal and clean up")
    def enc():
        return [f for d in ("saved mac", "saved docs", "saved icloud") for f in (TMP / d).glob("proton *.askesis")]
    next((TMP / "saved docs").glob("proton *.askesis")).unlink()
    ok(plain.sync() == 1 and len(enc()) == 3 and plain.read("proton") == proton_pw, "a deleted copy is put back")
    stale = next((TMP / "saved icloud").glob("proton *.askesis"))
    keep = stale.read_bytes()
    stale.write_bytes(keep[:-30])
    ok(plain.sync() == 1 and len(enc()) == 3 and (TMP / "saved icloud" / (stale.name + ".damaged")).exists(), "a damaged one is replaced, and stays next to it")
    (TMP / "saved icloud" / (stale.name + ".damaged")).unlink()
    scan, away = plain._scan, core.is_offloaded
    plain._scan = lambda *a, **k: [x for x in scan(*a, **k) if x[0] != stale.parent]  # not read yet: only in iCloud
    core.is_offloaded = lambda path, st=None: False  # and there a moment later
    ok(plain.sync() == 0 and stale.read_bytes() == keep and not list(stale.parent.glob("*.damaged")), "a copy that arrives from iCloud just then isn't taken for damaged")
    plain._scan, core.is_offloaded = scan, away
    code, s = b("seal-saved", account="proton", method="puzzle", puzzle_days=1)
    ok(code == 200 and not enc(), "sealing deletes every unsealed copy")
    stale.write_bytes(keep)  # a drive that was unplugged during the seal
    plain.sync()
    ok(not enc(), "a stale copy on a returning drive is cleaned up, not spread")

    print("the tool that opens a copy")
    tool, copies = TMP / "tle", [TMP / d / "Askesis/Vaults/social/tool/bin/tle" for d in ("Documents copy", "iCloud copy")]
    copies = [c for c in copies if c.exists()] or list(TMP.rglob("tool/bin/tle"))
    ok(copies and all(core.digest(c) == core.digest(Path(core.tle_path())) and os.access(c, os.X_OK) for c in copies), f"every copy has it, ready to run ({len(copies)})")
    shutil.copy2(core.tle_path(), tool)
    subprocess.run(["/usr/bin/xattr", "-w", "com.apple.quarantine", "0081;00000000;test;", str(tool)], check=True)
    core.copy_atomic(tool, TMP / "new folder" / "tle")
    got = TMP / "new folder" / "tle"
    ok(got.read_bytes() == tool.read_bytes() and os.access(got, os.X_OK)
       and "quarantine" not in subprocess.run(["/usr/bin/xattr", str(got)], capture_output=True, text=True).stdout, "without the mark that keeps macOS from running a download")
    tool.write_bytes(b"changed")
    ok(core.digest(got) == core.digest(copies[0]) and len(list(got.parent.iterdir())) == 1, "a copy stays what it was when the original changes")

    print("extra backup folder")
    usb_drive = TMP / "USB stick"
    usb_drive.mkdir()
    code, r = b("backup-folders", add=str(usb_drive))
    ok(code == 200 and (usb_drive / "Askesis/Vaults/social" / "vault.json").exists()
       and (usb_drive / "Askesis/Vaults/own-proton" / "vault.json").exists(),
       "adding a folder copies every vault there")
    code, r = b("backup-folders", remove=str(usb_drive))
    ok(code == 200 and (usb_drive / "Askesis").exists(), "removing it from the list deletes nothing there")

    print("drand fails its test at the very end")
    def snapshot():
        return {str(p.relative_to(TMP)): p.read_bytes() for p in (TMP / "store").rglob("*") if p.is_file() and "tool" not in p.parts}
    v, test, before = core.Vault("own-late"), core.drand_selftest, None
    core.drand_selftest = lambda: time.sleep(0.3) or (_ for _ in ()).throw(core.SocialLockError("could not reach drand"))
    def fails(f, *a, **k):
        try:
            f(*a, **k)
        except core.SocialLockError as e:
            return "drand" in str(e)
        return False
    before = snapshot()
    ok(fails(v.create, time.time() + 86400) and not v.exists and snapshot() == before, "then no vault is made")
    v.create(None, puzzle_days=1, method="puzzle")
    eid = v.seal_secret("late", "KEEP-ME-1", "password", "me")
    v.confirm(eid, True)
    core.solve_puzzle(json.loads((v.path / "puzzle.json").read_text()), v.progress_file, lambda *a: None)
    before = snapshot()
    ok(fails(v.relock, time.time() + 86400, method="both") and v.open(True)["late"]["secrets"][0]["value"] == "KEEP-ME-1", "and locking again leaves the old one as it was")
    ok({k: d for k, d in snapshot().items() if "own-late" in k and k in before} == {k: d for k, d in before.items() if "own-late" in k}, "every file of it")
    core.drand_selftest = test

    print("tle talks to nobody")
    fake = TMP / "fake-tle"
    fake.write_text("#!/usr/bin/python3\nimport re, socket, sys\nsocket.create_connection(('127.0.0.1', int(re.search(r'127.0.0.1:(\\d+)', ' '.join(sys.argv))[1]))).close()\nsys.exit(1)\n")
    fake.chmod(0o755)
    os.environ["SOCIALLOCK_TLE"] = str(fake)
    try:
        core._tle_here(["-e"], b"x")
        ok(False, "a tle that hangs up is an error")
    except core.SocialLockError:
        time.sleep(0.2)
        cpu = time.process_time()
        time.sleep(0.5)
        ok(time.process_time() - cpu < 0.2, "a connection that's dropped at once doesn't keep a processor busy")
    os.environ["SOCIALLOCK_TLE"] = ENVV["SOCIALLOCK_TLE"]

    print("one solver at a time")
    b.close()
    v = core.Vault("own-proton", VAULTS / "own-proton")
    subprocess.run([PY, "-m", "sociallock", "solve", "--vault", "own-proton"], cwd=ROOT, env=ENVV, timeout=60)
    procs = [subprocess.Popen([PY, "-m", "sociallock", "solve", "--vault", "own-proton"], cwd=ROOT, env=ENVV) for _ in range(2)]
    for p in procs:
        p.wait(60)
    for _ in range(150):  # the app's own solver may still be finishing; the two extra ones stand down
        if (v.puzzle_fraction() or 0) >= 1 and not v.solving():
            break
        time.sleep(0.2)
    ok((v.puzzle_fraction() or 0) >= 1 and not v.solving(), f"two solvers started at once finish cleanly ({v.puzzle_fraction()}, {v.solving()}, {[p.returncode for p in procs]})")
    asked, make = [], core.make_puzzle
    core.make_puzzle = lambda pem, days: asked.append(days) or make(pem, days)
    core.Vault("own-length").create(time.time() + 5 * 86400, method="both")
    core.make_puzzle = make
    ok(len(asked) == 1 and abs(asked[0] - 5) < 0.01, "a backup puzzle is as long as the lock unless you choose")
    print("the numbers in a puzzle")
    primes = [core._prime(1024) for _ in range(4)]
    ok(len(set(primes)) == 4 and all(p.bit_length() == 1024 and core._is_prime(p) for p in primes), "openssl finds big primes, a new one each time")
    real, core.OPENSSL = core.OPENSSL, "/nowhere/openssl"
    ok(core._is_prime(core._prime(512)), "and without openssl they're still found")
    core.OPENSSL = real
    rate = core.measure_rate()
    ok(rate >= core.FALLBACK_RATE, "a puzzle never counts on less than the fixed speed")

    print(f"\nALL {n} SAFETY CHECKS PASSED")


if __name__ == "__main__":
    main()
