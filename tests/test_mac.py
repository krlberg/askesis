"""Tests the Mac tab's blocking with a pretend hosts file, a throwaway app and a private port: nothing on the real Mac
changes and no admin rights are needed. Run: python3 tests/test_mac.py"""
import json
import os
import plistlib
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="askesis-mac-test-"))
PORT = 20000 + os.getpid() % 20000
HOSTS = TMP / "hosts"
os.environ.update(SOCIALLOCK_STORE=str(TMP / "store"), SOCIALLOCK_COPY_DIRS=str(TMP / "docs"), ASKESIS_GUARD_HOME=str(TMP / "guard"), ASKESIS_GUARD_HOSTS=str(HOSTS),
                  ASKESIS_GUARD_TEST_PORT=str(PORT), ASKESIS_GUARD_TICK="0.2", ASKESIS_GUARD_GRACE="2", ASKESIS_MAC_MIN="80", SOCIALLOCK_PUZZLE_T="300000", PYTHONDONTWRITEBYTECODE="1")
sys.path.insert(0, str(ROOT))
from sociallock import core, mac, macguard  # noqa: E402
n = 0
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36"
PLAIN = "127.0.0.1\tlocalhost\n255.255.255.255\tbroadcasthost\n::1             localhost\n10.0.0.5 my-printer\n"


def ok(cond, what):
    global n
    if not cond:
        raise SystemExit(f"FAIL: {what}")
    n += 1
    print(f"  ok  {what}", flush=True)


def refused(f, *a, **k):
    try:
        f(*a, **k)
    except core.SocialLockError as e:
        return str(e)
    return ""


def soon(f, seconds=6.0):
    end = time.time() + seconds
    while time.time() < end:
        if f():
            return True
        time.sleep(0.05)
    return False


def blocked(name):
    return f"0.0.0.0 {name}\n" in HOSTS.read_text() and f":: {name}\n" in HOSTS.read_text()


def watch(video):
    out = subprocess.run(["curl", "-sm", "20", "--cacert", str(TMP / "guard/youtube/root.pem"), "--connect-to", f"::127.0.0.1:{PORT}", "-A", UA,
                          f"https://www.youtube.com/watch?v={video}&hl=en"], capture_output=True, text=True).stdout
    i = out.find("ytInitialPlayerResponse = ")
    return json.JSONDecoder().raw_decode(out[i + 26:])[0] if i > 0 else {}


def start_guard():
    return subprocess.Popen([sys.executable, "-B", str(ROOT / "sociallock/macguard.py"), "run"])


def set_up():
    HOSTS.write_text(PLAIN)
    home = TMP / "guard"
    (home / "youtube").mkdir(parents=True)
    for tool in ("askesis-tube", "tle"):
        shutil.copy2(ROOT / "bin" / tool, home / tool)
    subprocess.run([str(home / "askesis-tube"), "cert", str(home / "youtube")], check=True)
    return home


def main():
    home = set_up()

    ok(((home / "youtube/youtube.key").stat().st_mode & 0o777) == 0o600, "the filter's key can only be read by the service")

    # ---- profiles
    s = mac.status()
    ok([p["name"] for p in s["profiles"]] == ["Deep Work", "YouTube for Learning", "No Music", "Web Filter"] and not s["service"], "four profiles to start with, nothing on")
    ok("Set up" in refused(mac.lock, "deep-work", 900), "no lock before the background service is there")
    ok(s["profiles"][2]["summary"] == "Music, on YouTube too", "No Music says it means YouTube too")
    ok(tuple(core.ENDPOINTS) == macguard.DRAND and core.CHAIN == macguard.CHAIN, "the service asks the same drand as the seals")
    ok(refused(mac.save_profile, {"name": " "}) and refused(mac.save_profile, {"name": "Empty"}), "a profile needs a name and something to block")
    ok(refused(mac.save_profile, {"name": "Bad", "extras": [{"id": "a.b\n0.0.0.0 evil.com", "name": "x", "site": True}]}), "nonsense can't get into the hosts file")
    ok("stay available" in refused(mac.save_profile, {"name": "Bad", "extras": [{"id": "com.apple.finder", "name": "Finder", "site": False}]}), "Finder can't be blocked")
    test_app = "local.askesis.testapp"
    s = mac.save_profile({"name": "Mine", "items": ["slack", "nope"], "youtube": "open", "extras": [{"id": "Example.com", "name": "example.com", "site": True}, {"id": test_app, "name": "Test", "site": False}]})
    mine = s["profiles"][-1]
    ok(mine["items"] == ["slack"] and mine["extras"][0]["id"] == "example.com" and mine["summary"] == "Slack, example.com, Test", f"a profile of your own: {mine['summary']}")
    ok(mac.save_profile({"name": "Tube", "extras": [{"id": "youtube.com", "name": "youtube.com", "site": True}]})["profiles"][-1]["youtube"] == "blocked", "typing youtube.com means YouTube is blocked")

    # ---- the service
    (home / "state.json").write_text(json.dumps({"watch": str(mac.locks_dir()), "version": macguard.VERSION}))
    mac.locks_dir().mkdir(parents=True, exist_ok=True)
    guard = start_guard()
    app = TMP / "Test.app/Contents"
    (app / "MacOS").mkdir(parents=True)
    (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": test_app, "CFBundleExecutable": "test"}))
    (TMP / "t.c").write_text("#include <unistd.h>\nint main(){for(;;)sleep(1);}\n")
    subprocess.run(["cc", str(TMP / "t.c"), "-o", str(app / "MacOS/test")], check=True)
    try:
        ok(refused(mac.lock, mine["id"], 10) and refused(mac.lock, mine["id"], 91 * 86400) and refused(mac.lock, mine["id"], float("nan")) and refused(mac.lock, "gone", 900), "length limits hold")
        run = subprocess.Popen([str(app / "MacOS/test")])
        t = time.time()
        s = mac.lock(mine["id"], 900)
        row = next(p for p in s["profiles"] if p["id"] == mine["id"])
        ok(row["until"] and abs(row["until"] - t - 900) < 5, "locked for 15 minutes")
        ok(soon(lambda: blocked("example.com")) and blocked("www.example.com") and blocked("app.slack.com"), "its websites are blocked")
        ok(HOSTS.read_text().startswith(PLAIN.rstrip("\n")) and "my-printer" in HOSTS.read_text(), "your own lines in the hosts file stay")
        ok(run.poll() is None, "an open app gets a moment to save its work")
        ok(soon(lambda: run.poll() is not None, 8), "then it's closed")
        run = subprocess.Popen([str(app / "MacOS/test")])
        ok(soon(lambda: run.poll() is not None, 5), "and closed again when it's reopened")
        ok("already locked" in refused(mac.lock, mine["id"], 400), "a shorter lock is refused")
        first = row["since"]
        time.sleep(1.5)
        row = next(p for p in mac.lock(mine["id"], 0, until=row["until"] + 420)["profiles"] if p["id"] == mine["id"])
        ok(abs(row["until"] - t - 1320) < 5 and abs(row["since"] - first) < 0.5 and abs(first - t) < 5, "made 7 minutes longer, and the time without it counts on from the start")
        ok("locked" in refused(mac.save_profile, dict(mine, name="Softer")) and "locked" in refused(mac.delete_profile, mine["id"]), "a locked profile can't be changed or deleted")
        for f in mac.locks_dir().glob("*.json"):
            f.write_text(json.dumps(dict(json.loads(f.read_text()), until=time.time() + 1, sites=["other.org"])))
        ok(soon(lambda: blocked("other.org")) and blocked("example.com"), "an edited record can only add")
        for f in mac.locks_dir().glob("*.json"):
            f.unlink()
        HOSTS.write_text(PLAIN)
        ok(soon(lambda: blocked("example.com")), "deleting the record or cleaning the hosts file doesn't end it")
        guard.kill()
        guard.wait()
        HOSTS.write_text(PLAIN)
        guard = start_guard()
        ok(soon(lambda: blocked("example.com")), "nor does stopping the service: it carries on when it's back")
        (mac.locks_dir() / "link.json").symlink_to(TMP / "hosts")
        os.mkfifo(mac.locks_dir() / "pipe.json")
        (mac.locks_dir() / "junk.json").write_text('{"until": 1e999, "sites": ["x.org"]}')
        (mac.locks_dir() / "years.json").write_text(json.dumps({"until": time.time() + 400 * 86400, "sites": ["x.org"]}))
        time.sleep(0.6)
        ok(guard.poll() is None and "x.org" not in HOSTS.read_text(), "links, pipes, junk and locks over 90 days are ignored")

        # ---- YouTube
        mac.lock("youtube-learning", 600)
        ok(soon(lambda: f"{macguard.LOOP4} www.youtube.com\n" in HOSTS.read_text()) and blocked("music.youtube.com"), "YouTube goes through the filter, YouTube Music is closed")
        ok(soon(lambda: "streamingData" in watch("aircAruvnKk"), 20), "a lecture plays")
        ok(mac.lock("no-music", 600) and soon(lambda: "streamingData" in watch("aircAruvnKk"), 20), "with No Music on as well, the lecture still plays")
        r = watch("dQw4w9WgXcQ")
        ok("streamingData" not in r and r["playabilityStatus"]["reason"] == "No music right now", "a music video doesn't")
        pids = subprocess.run(["pgrep", "-f", str(home / "askesis-tube")], capture_output=True, text=True).stdout.split()
        os.kill(int(pids[0]), signal.SIGKILL)
        ok(soon(lambda: "streamingData" in watch("aircAruvnKk"), 20), "the filter comes back if it's killed")
        mac.lock(next(p["id"] for p in mac.status()["profiles"] if p["name"] == "Tube"), 600)
        ok(soon(lambda: blocked("www.youtube.com")) and soon(lambda: not watch("aircAruvnKk")), "two locks at once: the stricter one counts")

        # ---- the end
        guard.kill()
        guard.wait()
        for f in mac.locks_dir().glob("*.json"):
            f.unlink()
        st = json.loads((home / "state.json").read_text())
        for v in st["locks"].values():
            v["until"] = time.time() + 2
        (home / "state.json").write_text(json.dumps(st))
        guard = start_guard()
        ok(soon(lambda: HOSTS.read_text() == PLAIN, 10), "when the time is up, the hosts file is exactly what it was")
        ok(not json.loads((home / "state.json").read_text())["locks"] and all(p.get("until") is None for p in mac.status()["profiles"]), "nothing is locked any more")
        run = subprocess.Popen([str(app / "MacOS/test")])
        time.sleep(1.5)
        ok(run.poll() is None, "and the app stays open")
        run.kill()
        ok(mac.delete_profile(mine["id"]) and mine["id"] not in [p["id"] for p in mac.status()["profiles"]], "the profile can be deleted again")
    finally:
        guard.terminate()
        guard.wait()
    ok(soon(lambda: not subprocess.run(["pgrep", "-f", str(home / "askesis-tube")], capture_output=True).stdout), "the filter stops with the service")

    asked = []
    programs, port = macguard.programs, macguard.TEST_PORT
    macguard.programs, kill = lambda *_: [(999999, "/Applications/Slack.app/Contents/MacOS/Slack")], os.kill
    macguard._bundles["/Applications/Slack.app"], os.kill = "com.tinyspeck.slackmacgap", lambda *a: asked.append(a)
    try:
        macguard.close_apps({"com.tinyspeck.slackmacgap": 0}, 1)
        ok(not asked, "these tests can't close your real apps")
        macguard.TEST_PORT = 0
        macguard.close_apps({"com.tinyspeck.slackmacgap": 0}, 1)
        ok(asked == [(999999, signal.SIGTERM)], "outside a test, Slack would be closed")
    finally:
        os.kill, macguard.programs, macguard.TEST_PORT = kill, programs, port

    # ---- asking macOS itself instead of ps, lsof and scutil
    exe, native = str(app / "MacOS/test"), macguard.native
    ps = lambda pid: subprocess.run(["/bin/ps", "-ww", "-o", "comm=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()  # noqa: E731
    run = subprocess.Popen([exe])
    turn = subprocess.Popen(["/bin/sh", "-c", 'read x; exec "$0"', exe], stdin=subprocess.PIPE)
    try:
        time.sleep(0.2)
        for _ in range(3):  # known for good after two looks
            seen = dict(native.programs())
        ok(seen[run.pid] == ps(run.pid) == exe and seen[turn.pid] == ps(turn.pid) == "/bin/sh", "it names programs like ps does")
        turn.stdin.write(b"\n")
        turn.stdin.close()
        ok(soon(lambda: dict(native.programs())[turn.pid] == exe, 5), "a known program that turns into a blocked app is noticed")
    finally:
        for x in (run, turn):
            x.kill()
            x.wait()
    ok(not {run.pid, turn.pid} & set(dict(native.programs())), "and one that has ended isn't listed")
    with socket.create_server(("127.0.0.1", 0)) as server, socket.create_connection(server.getsockname()) as c, socket.socket(socket.AF_INET, socket.SOCK_DGRAM):
        me, real, lib = [os.getpid()], native.connections, native.lib
        mine_now = real(me)
        ok((os.getpid(), *c.getpeername()) in mine_now and len(mine_now) == 1, "it finds a connection, and only connections")
        native.connections = lambda pids: None
        ok(sorted(macguard.connections(me)) == sorted(mine_now), "the same ones as lsof")
        del native.connections

        class Broken:
            """macOS, but one question goes wrong."""
            def __init__(self, name):
                self.name = name

            def __getattr__(self, name):
                return (lambda *a: 0) if name == self.name else getattr(lib, name)
        for name in ("proc_pidinfo", "proc_pidfdinfo"):
            native.lib = Broken(name)
            ok(native.connections(me) is None and macguard.connections(me) == mine_now, f"when {name} fails, lsof is asked")
        ok(native.programs() is not None, "(the list of programs doesn't need that one)")
        native.lib = Broken("proc_pidinfo")
        ok(native.programs() is None and os.getpid() in dict(macguard.programs()), "when the list of programs fails, ps is asked")
        native.lib = None
        ok(os.getpid() in dict(macguard.programs()) and macguard.connections(me) == mine_now, "and without any of it, both are")
        native.lib = lib
    said = macguard.dict_of(subprocess.run(["/usr/sbin/scutil", "--proxy"], capture_output=True, text=True).stdout)
    ok(native.proxies() is not None and {k: v for k, v in native.proxies().items() if k in said} == said, "the proxy settings are what scutil says")

    # ---- the clock
    t = [1000.0, 50.0]
    c = macguard.Clock(lambda: t[0], lambda: t[1])
    t[:] = [1100.0, 150.0]
    ok(c.now() == 1100.0, "time passes normally")
    t[:] = [1100.0 + 86400, 160.0]
    ok(c.now() == 1110.0, "setting the clock a day forward doesn't end a lock")
    t[:] = [1120.0, 170.0]
    ok(c.now() == 1120.0, "and all is well when it's set right again")
    print(f"ALL {n} MAC CHECKS PASSED")


if __name__ == "__main__":
    try:
        main()
    finally:
        shutil.rmtree(TMP, ignore_errors=True)
