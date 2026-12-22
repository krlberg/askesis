"""End-to-end test on dummy accounts with a short unlock time. Uses a private test clipboard and
temporary folders; touches nothing real. Run: python3 tests/test_e2e.py"""
import hashlib
import json
import os
import select
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="sociallock-test-"))
ENVV = dict(os.environ, SOCIALLOCK_STORE=str(TMP / "store"),
            SOCIALLOCK_COPY_DIRS=os.pathsep.join([str(TMP / "Documents copy"), str(TMP / "iCloud copy")]),
            SOCIALLOCK_PUZZLE_T="300000", SOCIALLOCK_TLE=str(ROOT / "bin/tle"),
            SOCIALLOCK_PASTEBOARD="sociallock-test-" + str(os.getpid()), PYTHONDONTWRITEBYTECODE="1")
os.environ.update(ENVV)
sys.path.insert(0, str(ROOT))
from sociallock import clipboard, core  # noqa: E402

PY = os.environ.get("TEST_PY", "/usr/bin/python3")
h = lambda s: hashlib.sha256(s.encode()).hexdigest()[:12]
passed = []


def ok(cond, what):
    if not cond:
        raise SystemExit(f"FAIL: {what}")
    passed.append(what)
    print(f"  ok  {what}")


def run(*args, stdin="", check=True):
    r = subprocess.run([PY, "-m", "sociallock", *args], cwd=ROOT, env=ENVV, input=stdin,
                       capture_output=True, text=True, timeout=600)
    if check and r.returncode != 0:
        raise SystemExit(f"FAIL: {args} -> {r.returncode}\n{r.stdout}\n{r.stderr}")
    return r


class Live:
    """Drives an interactive command, reading prompts that don't end in a newline."""

    def __init__(self, *args):
        self.p = subprocess.Popen([PY, "-m", "sociallock", *args], cwd=ROOT, env=ENVV, stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.buf = ""

    def expect(self, text, timeout=60):
        end = time.time() + timeout
        while text not in self.buf:
            if time.time() > end or self.p.poll() is not None and not select.select([self.p.stdout], [], [], 0)[0]:
                raise SystemExit(f"FAIL: never saw {text!r}; output so far:\n{self.buf}")
            if select.select([self.p.stdout], [], [], 0.2)[0]:
                chunk = os.read(self.p.stdout.fileno(), 4096).decode()
                if not chunk and self.p.poll() is not None:
                    continue
                self.buf += chunk
        i = self.buf.index(text) + len(text)
        self.buf = self.buf[i:]

    def send(self, line):
        self.p.stdin.write((line + "\n").encode())
        self.p.stdin.flush()

    def finish(self):
        out, _ = self.p.communicate(timeout=60)
        return self.buf + out.decode()


def add_account(account, login, accept="yes", expect_current=None):
    """Runs `add`, returns hash of the password it put on the clipboard."""
    lv = Live("add", account, "--login", login, "--site", f"https://{account}.example")
    lv.expect("Type y to make and seal")
    lv.send("y")
    if expect_current:
        lv.expect("copy your CURRENT password")
        lv.send("")
        lv.expect("Paste it, then press Enter")
        ok(h(clipboard.read_text()) == expect_current, f"{account}: current password handed over first")
        lv.send("")
    lv.expect("copy the NEW password")
    lv.send("")
    lv.expect("then press Enter here")
    got = clipboard.read_text()
    lv.send("")
    lv.expect("Did the site accept")
    ok(clipboard.read_text() == "", f"{account}: clipboard cleared after paste")
    lv.send(accept)
    out = lv.finish()
    ok(lv.p.returncode == 0, f"{account}: add finished ({out.strip().splitlines()[-1][:70]})")
    return h(got), len(got)


def main():
    print(f"Test folder: {TMP}")
    v = core.Vault("social")

    print("clipboard")
    clipboard.copy_secret("dummy-secret-1")
    ok(clipboard.read_text() == "dummy-secret-1", "copy to (test) clipboard")
    types = subprocess.run(["osascript", "-l", "JavaScript", "-e",
                            f"ObjC.import('AppKit'); ObjC.deepUnwrap($.NSPasteboard.pasteboardWithName("
                            f"'{ENVV['SOCIALLOCK_PASTEBOARD']}').types).join(',')"],
                           capture_output=True, text=True).stdout
    ok("org.nspasteboard.ConcealedType" in types, "marked concealed for clipboard managers")
    clipboard.clear()
    ok(clipboard.read_text() == "", "clear")

    print("init")
    unlock_in = 75
    t_before = time.time()
    r = run("init", "--days", str(unlock_in / 86400))
    t_after = time.time()
    ok("Opens" in r.stdout and "2 of 2 backup copies verified" in r.stdout, "init + 2 verified copies")
    ok(run("init", "--days", "1", check=False).returncode != 0, "init refuses to overwrite a vault")
    rnd = v.meta["round"]
    ok(core.capsule_round((v.path / "key.tle").read_bytes()) == rnd, "key capsule locked to the unlock round")
    ok(t_before + unlock_in - 1 <= core.round_time(rnd) <= t_after + unlock_in + 4, "unlock round matches the requested time")

    print("add (dummy accounts)")
    ig_hash, ig_len = add_account("instagram", "dummy.ig@proton.test")
    ok(ig_len == 24, "generated password is 24 characters")
    li_hash, _ = add_account("linkedin", "dummy.li@proton.test", accept="no")
    pr_hash, _ = add_account("proton", "dummy.mailbox@proton.test")
    clipboard.copy_secret("alpha bravo charlie delta (dummy recovery phrase)")
    r = run("paste", "proton", "--label", "recovery-phrase")
    ok("Sealed" in r.stdout and clipboard.read_text() == "", "paste seals clipboard text and clears it")

    print("before the date")
    r = run("status")
    print("    " + r.stdout.replace("\n", "\n    ").rstrip())
    ok("left)" in r.stdout and "instagram" in r.stdout and "NOT confirmed" in r.stdout, "status shows time left/accounts")
    r = run("open", "--show", check=False)
    ok(r.returncode != 0 and "Not yet" in r.stderr, "open refuses before the date")
    try:
        core.tunlock((v.path / "key.tle").read_bytes())
        ok(False, "drand refuses early decrypt")
    except core.SocialLockError as e:
        ok(str(e) == "too early", "drand itself refuses to decrypt early (not just our clock check)")
    copies = [Path(p) / "Askesis/Vaults/social" for p in ENVV["SOCIALLOCK_COPY_DIRS"].split(os.pathsep)]
    same = all((c / f).read_bytes() == (v.path / f).read_bytes() for c in copies for f in
               ("key.tle", "accounts.json", "puzzle.json", "public.pem"))
    ok(same, "both backup copies match the vault")

    print("backup puzzle door (tiny test puzzle)")
    data = v.open(use_puzzle=True)
    ok(h(data["instagram"]["secrets"][0]["value"]) == ig_hash, "puzzle door opens the vault too")

    wait = core.round_time(rnd) - time.time() + 4
    print(f"waiting {wait:.0f}s for the unlock round...")
    time.sleep(max(0, wait))

    print("after the date")
    r = run("open", "--show")
    data = v.open()
    ok(h(data["instagram"]["secrets"][0]["value"]) == ig_hash, "instagram: opened password == pasted password")
    ok(h(data["linkedin"]["secrets"][0]["value"]) == li_hash and not data["linkedin"]["secrets"][0]["confirmed"],
       "linkedin: unconfirmed password still kept")
    ok(h(data["proton"]["secrets"][1]["value"]) == pr_hash, "proton: mailbox password")
    ok(data["proton"]["secrets"][0]["value"].startswith("alpha bravo"), "proton: pasted recovery text")
    ok("instagram" in r.stdout and "OPEN" not in r.stderr, "open --show prints the logins")
    lv = Live("open")
    lv.expect("press Enter to copy")
    lv.send("")
    lv.expect("press Enter to copy")
    ok(h(clipboard.read_text()) == ig_hash, "open copies passwords one by one")
    for _ in range(3):  # linkedin, proton x2
        lv.send("")
    lv.expect("clear the clipboard")
    lv.send("")
    lv.finish()
    ok(clipboard.read_text() == "", "open clears the clipboard at the end")
    r = subprocess.run([PY, "-m", "sociallock", "open", "--show", "--vault-dir", str(copies[1])],
                       cwd=copies[1] / "tool", env=ENVV, capture_output=True, text=True)
    ok(r.returncode == 0 and "linkedin" in r.stdout, "the iCloud copy opens on its own (its own tool/ folder)")

    print("relock")
    r = run("relock", "--days", str(3 / 86400 * 40))
    ok("social-lock add instagram" in r.stdout and v.previous.path.exists(), "relock keeps previous, lists accounts")
    new_ig, _ = add_account("instagram", "dummy.ig@proton.test", expect_current=ig_hash)
    ok(new_ig != ig_hash, "instagram got a new password")
    r = run("status")
    ok("still to do: linkedin, proton" in r.stdout, "status lists accounts still to re-lock")
    run("forget-previous", stdin="yes\n")
    ok(not v.previous.path.exists(), "forget-previous deletes the old vault")
    r = run("open", "--show", check=False)
    ok("Not yet" in r.stderr, "new vault is locked again")

    print(f"\nALL {len(passed)} CHECKS PASSED")


if __name__ == "__main__":
    main()
