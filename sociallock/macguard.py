#!/usr/bin/python3 -I
"""The background service behind the Mac tab. It runs as root, because only root can block a website for every browser.

It reads lock records from one folder, and copies each into its own root-only state the moment it appears. From then
on, changing or deleting the record doesn't matter: a lock can get longer or stricter, never shorter. It ends by
itself, and so does everything it changed. While a lock is on:

  * websites: their names go into /etc/hosts, which every browser on the Mac reads
  * apps: closed when they run
  * web filter: every browser has to go through askesis-tube's proxy, which refuses adult sites. A browser that connects
    to anything else (its own VPN or proxy, for example) is cut off. A VPN app or a proxy set in System Settings still works
  * YouTube: sent through askesis-tube on this Mac, which lets only learning videos (or no music) through

A plain lock is a timer. A sealed lock only ends when this service gets the key that belongs to it. Nobody has that key
while the lock is on: it's inside a drand time-lock, a puzzle, or both. Once the date has come, the service opens the
time-lock itself; a solved puzzle is handed over as a file.

Honest limit: whoever has the Mac's admin password can stop a root service. This is a strong speed bump, not a wall.

    macguard.py install --watch DIR --tube FILE --tle FILE --user NAME  (root) install or update, and start
    macguard.py uninstall                                               (root) refused while a lock is on
    macguard.py run                                                     what launchd runs
"""
from __future__ import annotations

import argparse
import ctypes
import errno
import functools
import hashlib
import ipaddress
import json
import os
import plistlib
import pwd
import re
import shutil
import signal
import socket
import stat
import struct
import subprocess
import sys
import time
from pathlib import Path

VERSION = 5
ENV = os.environ.get
LABEL = "local.askesis.guard"
HOME = Path(ENV("ASKESIS_GUARD_HOME", "/Library/Application Support/Askesis"))
STATE, LOG, CERTS = HOME / "state.json", HOME / "guard.log", HOME / "youtube"
HOSTS = Path(ENV("ASKESIS_GUARD_HOSTS", "/etc/hosts"))
PLIST = Path(ENV("ASKESIS_GUARD_PLIST", f"/Library/LaunchDaemons/{LABEL}.plist"))
TEST_PORT = int(ENV("ASKESIS_GUARD_TEST_PORT", "0"))  # tests: YouTube on this port of 127.0.0.1, no network changes
TICK, GRACE = float(ENV("ASKESIS_GUARD_TICK", "2")), float(ENV("ASKESIS_GUARD_GRACE", "20"))
MAX_SECONDS = 90 * 86400
# Addresses of our own on the loopback interface, so nothing else that uses port 443 on this Mac is in the way.
LOOP4, LOOP6 = "127.77.0.1", "fd61:736b:6573::1"
BEGIN, END = "# >>> Askesis lock: changes here are undone >>>", "# <<< Askesis lock <<<"
SITE = re.compile(r"(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}")
BUNDLE = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9_-]+)+")
METHODS = ("drand", "puzzle", "both")  # how a lock can be sealed
DRAND = ("https://api.drand.sh/", "https://api2.drand.sh/", "https://api3.drand.sh/", "https://drand.cloudflare.com/")
CHAIN = "52db9ba70e0cc0f6eaf7803dd07447a1f5477735fd3f661792ba94600c84e971"
KEEP_SITES = {u.split("/")[2] for u in DRAND}  # never blocked, or a sealed lock could never open
MODES = ("open", "learning", "blocked")  # YouTube, from loose to strict
TUBE_HOSTS = ("youtube.com", "www.youtube.com", "m.youtube.com", "youtube-nocookie.com", "www.youtube-nocookie.com")
TUBE_REST = ("youtu.be", "music.youtube.com", "tv.youtube.com", "youtubekids.com", "www.youtubekids.com", "gaming.youtube.com",
             "youtubei.googleapis.com")
# Never closed: what you need to use the Mac, and to see the lock.
KEEP = {"com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver", "com.apple.controlcenter",
        "com.apple.systempreferences", "com.apple.Terminal", "com.apple.ActivityMonitor", "local.sociallock.app"}
BROWSERS = ("com.apple.Safari", "com.brave.Browser", "com.google.Chrome", "com.microsoft.edgemac", "company.thebrowser.Browser",
            "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium", "com.openai.atlas", "ai.perplexity.comet",
            "net.imput.helium", "org.mozilla.firefox")


def log(msg: str) -> None:
    try:
        if LOG.exists() and LOG.stat().st_size > 1_000_000:
            os.replace(LOG, LOG.with_suffix(".old.log"))
        with open(LOG, "a") as f:
            f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {msg}\n")
    except OSError:
        pass


class Clock:
    """The Mac's clock, except that setting it forward doesn't count: time can't pass faster than it really does."""

    def __init__(self, wall=time.time, steady=lambda: time.clock_gettime(time.CLOCK_MONOTONIC)):
        self.wall, self.steady, self.base = wall, steady, (wall(), steady())
        self.jumped = False

    def now(self) -> float:
        wall, steady = self.wall(), self.steady()
        real = self.base[0] + steady - self.base[1]
        if wall > real + 90:
            if not self.jumped:
                log("the clock was set forward; locks keep to the real time")
            self.jumped = True
            return real
        self.base, self.jumped = (wall, steady), False
        return wall


# ------------------------------------------------------------------------------------------------ state
def load() -> dict:
    try:
        st = json.loads(STATE.read_text())
    except (OSError, ValueError):
        st = {}
    st.setdefault("locks", {})
    st.setdefault("watch", "")
    st["version"] = VERSION
    return st


def save(st: dict) -> None:
    tmp = STATE.with_name(STATE.name + ".tmp")
    with open(tmp, "w") as f:
        json.dump(st, f, indent=1, sort_keys=True)
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp, 0o644)
    os.replace(tmp, STATE)


def _strings(items, ok, limit: int) -> list:
    out = []
    for i in items if isinstance(items, list) else []:
        if isinstance(i, str) and ok(i) and i not in out:
            out.append(i)
    return out[:limit]


def clean(rec: dict, now: float) -> dict | None:
    """A lock record from the user's folder, reduced to exactly what a lock may contain."""
    until = rec.get("until")
    if isinstance(until, bool) or not isinstance(until, (int, float)) or not now < until < now + MAX_SECONDS + 3600:
        return None
    lock = {"until": float(until), "started": now,
            "profile": str(rec.get("profile") or "")[:80], "name": str(rec.get("name") or "")[:80],
            "sites": _strings(rec.get("sites"), lambda s: SITE.fullmatch(s) and s not in KEEP_SITES, 2000),
            "apps": _strings(rec.get("apps"), lambda b: len(b) < 156 and BUNDLE.fullmatch(b) and b not in KEEP, 500),
            "youtube": rec.get("youtube") if rec.get("youtube") in MODES else "open", "music": rec.get("music") is True,
            "channels": _strings(rec.get("channels"), lambda c: 0 < len(c) <= 120 and c.isprintable(), 200), "web": rec.get("web") is True}
    if rec.get("seal") is not None:
        lock["seal"] = clean_seal(rec["seal"])
        if lock["seal"] is None:
            return None
    if any(s in TUBE_HOSTS for s in lock["sites"]):
        lock["youtube"] = "blocked"
    return lock if lock["sites"] or lock["apps"] or lock["music"] or lock["web"] or lock["youtube"] != "open" else None


def clean_seal(s) -> dict | None:
    """What has to open before the lock ends. The puzzle is kept here too, so it can't get lost."""
    if not isinstance(s, dict) or s.get("method") not in METHODS or not re.fullmatch(r"[0-9a-f]{64}", str(s.get("hash"))):
        return None
    capsule, puzzle, out = s.get("capsule"), s.get("puzzle"), {"method": s["method"], "hash": s["hash"]}
    if s["method"] != "puzzle":
        if not isinstance(capsule, str) or not 0 < len(capsule) < 8000 or not capsule.isascii():
            return None
        out["capsule"] = capsule
    if s["method"] != "drand":
        if not isinstance(puzzle, dict) or len(json.dumps(puzzle)) > 12000:
            return None
        out["puzzle"] = puzzle
    return out


def fits(seal: dict, key) -> bool:
    return isinstance(key, str) and hashlib.sha256(key.strip().encode("utf-8", "replace")).hexdigest() == seal["hash"]


def handed_over(st: dict, lock_id: str, seal: dict) -> bool:
    """Whether the right key is in the folder: from a solved puzzle, or from the app."""
    return fits(seal, (read(Path(st["watch"]) / f"{lock_id}.key") or {}).get("key"))


def read(path: Path) -> dict | None:
    """Reads a file the user can write to: no links, no pipes, no surprises in size."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return None
    with os.fdopen(fd, "rb") as f:
        try:
            st = os.fstat(f.fileno())
            if not stat.S_ISREG(st.st_mode) or st.st_size > 512 * 1024:
                return None
            data = json.loads(f.read())
            return data if isinstance(data, dict) else None
        except (OSError, ValueError, RecursionError):
            return None


_seen: dict = {}


def ingest(st: dict, now: float) -> bool:
    changed = False
    try:
        paths = sorted(Path(st["watch"]).glob("*.json"))[:500] if st["watch"] else []
    except OSError:
        paths = []
    for p in paths:
        try:
            s = os.lstat(p)
        except OSError:
            continue
        key = (s.st_mtime_ns, s.st_size, s.st_ino)
        if _seen.get(p) == key:
            continue
        _seen[p] = key
        rec, lock_id = read(p), p.stem[:120]
        new = clean(rec, now) if rec else None
        old = st["locks"].get(lock_id)
        if new is None or old is None and "seal" in new and handed_over(st, lock_id, new["seal"]):  # over already
            continue
        if old is None:
            st["locks"][lock_id] = new
            log(f"lock {lock_id} started: {len(new['sites'])} sites, {len(new['apps'])} apps, YouTube {new['youtube']}, "
                f"{'no music, ' if new['music'] else ''}{'web filter, ' if new['web'] else ''}{'sealed: ' + new['seal']['method'] if 'seal' in new else 'timer'}, until {time.strftime('%Y-%m-%d %H:%M', time.localtime(new['until']))}")
            changed = True
            continue
        merged = dict(old, until=max(old["until"], new["until"]), music=old["music"] or new["music"], web=old.get("web", False) or new["web"],
                      youtube=max(old["youtube"], new["youtube"], key=MODES.index),
                      sites=old["sites"] + [x for x in new["sites"] if x not in old["sites"]],
                      apps=old["apps"] + [x for x in new["apps"] if x not in old["apps"]],
                      channels=[c for c in old["channels"] if c in new["channels"]])
        if merged != old:
            st["locks"][lock_id] = merged
            changed = True
    for k in [k for k, v in st["locks"].items() if (handed_over(st, k, v["seal"]) if "seal" in v else v["until"] <= now)]:
        log(f"lock {k} ended")
        del st["locks"][k]
        changed = True
    return changed


def rules(st: dict) -> dict:
    """Everything that's on now, added up."""
    locks = list(st["locks"].values())
    learn = [v for v in locks if v["youtube"] == "learning"]
    channels = [c for c in learn[0]["channels"] if all(c in v["channels"] for v in learn)] if learn else []
    out = {"sites": sorted({s for v in locks for s in v["sites"]}), "music": any(v["music"] for v in locks), "web": any(v.get("web") for v in locks), "channels": channels,
           "youtube": max((v["youtube"] for v in locks), key=MODES.index, default="open"), "apps": {}}
    for v in locks:
        for a in v["apps"]:
            out["apps"][a] = min(out["apps"].get(a, 1e12), v["started"] + GRACE)
    return out


# ------------------------------------------------------------------------------------------------ websites
def _names(sites: list) -> list:
    out = []
    for s in sites:
        out += [n for n in ([s] + ([f"www.{s}", f"m.{s}"] if s.count(".") == 1 else [])) if n not in out]
    return out


def hosts_lines(r: dict) -> list:
    filtered = r["youtube"] == "learning" or (r["music"] and r["youtube"] == "open")
    blocked = _names(r["sites"])
    if r["youtube"] == "blocked":
        blocked += [h for h in TUBE_HOSTS + TUBE_REST if h not in blocked]
    elif filtered:
        blocked += [h for h in TUBE_REST if h != "youtu.be" and h not in blocked]  # youtu.be only forwards to YouTube
    lines = [f"{a} {n}" for n in blocked for a in ("0.0.0.0", "::")]
    if filtered:
        lines += [f"{a} {n}" for n in TUBE_HOSTS for a in (LOOP4, LOOP6)]
    return lines


def with_block(text: str, lines: list) -> str:
    kept, inside = [], False
    for ln in text.splitlines():
        if ln.strip() == BEGIN:
            inside = True
        elif ln.strip() == END and inside:
            inside = False
        elif not inside:
            kept.append(ln)
    while kept and not kept[-1].strip():
        kept.pop()
    return "\n".join(kept + (["", BEGIN, *lines, END] if lines else [])) + "\n"


def apply_hosts(lines: list) -> bool:
    try:
        now = HOSTS.read_text()
    except OSError:
        now = "127.0.0.1\tlocalhost\n255.255.255.255\tbroadcasthost\n::1             localhost\n"
    new = with_block(now, lines)
    if new == now:
        return False
    tmp = HOSTS.with_name(HOSTS.name + ".askesis")
    tmp.write_text(new)
    os.chmod(tmp, 0o644)
    os.replace(tmp, HOSTS)
    if not TEST_PORT:
        for cmd in (["/usr/bin/dscacheutil", "-flushcache"], ["/usr/bin/killall", "-HUP", "mDNSResponder"]):
            subprocess.run(cmd, capture_output=True, timeout=10)
    return True


# ------------------------------------------------------------------------------------------------ YouTube
def nobody() -> dict:
    """Runs a helper without any rights: it needs none."""
    return {} if os.geteuid() else {"user": "nobody", "group": "nobody", "extra_groups": []}


class Tube:
    """Keeps askesis-tube running with the current rules. If it can't, YouTube is simply unreachable during the lock."""

    def __init__(self):
        self.proc, self.rules, self.sockets, self.next_try = None, None, [], 0.0

    def _listen(self) -> list:
        if self.sockets:
            return self.sockets
        found = []
        for family, addr, mask in ((socket.AF_INET, LOOP4, ["netmask", "255.255.255.255"]), (socket.AF_INET6, LOOP6, ["prefixlen", "128"])):
            if TEST_PORT:
                if family == socket.AF_INET6:
                    continue
                where = ("127.0.0.1", TEST_PORT)
            else:
                kind = "inet6" if family == socket.AF_INET6 else "inet"
                subprocess.run(["/sbin/ifconfig", "lo0", kind, addr, *mask, "alias"], capture_output=True, timeout=10)
                where = (addr, 443)
            s = socket.socket(family, socket.SOCK_STREAM)
            try:
                s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                s.bind(where)
                s.listen(128)
                found.append(s)
            except OSError as e:
                s.close()
                log(f"can't listen on {where}: {e}")
        self.sockets = found
        return found

    def ensure(self, want: dict | None) -> None:
        alive = self.proc is not None and self.proc.poll() is None
        if alive and want == self.rules:
            return
        if self.proc is not None:
            self.stop()
        if want is None or time.monotonic() < self.next_try:
            return
        self.next_try = time.monotonic() + 5
        try:
            socks = self._listen()
            if not socks:
                return
            fds = [s.fileno() for s in socks]
            self.proc = subprocess.Popen([str(HOME / "askesis-tube"), "serve", "-fds", ",".join(map(str, fds))], stdin=subprocess.PIPE,
                                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, pass_fds=fds, cwd="/", env={}, **nobody())
            self.proc.stdin.write(json.dumps({"cert": (CERTS / "youtube.pem").read_text(), "key": (CERTS / "youtube.key").read_text(),
                                              "rules": want}).encode() + b"\n")
            self.proc.stdin.flush()  # and stays open: when this service stops, so does the filter
            self.rules = want
            log("YouTube filter started")
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as e:
            log(f"YouTube filter can't start: {e!r}")

    def stop(self) -> None:
        if self.proc is not None:
            try:
                self.proc.kill()
                self.proc.wait(5)
            except (OSError, subprocess.SubprocessError):
                pass
        self.proc = self.rules = None

    def close(self) -> None:
        self.stop()
        for s in self.sockets:
            s.close()
        self.sockets = []


# ------------------------------------------------------------------------------------------------ drand
class Opener:
    """Opens the time-lock of a sealed lock once its date has come. Before that, drand hasn't published what it takes,
    whatever this Mac's clock says."""

    def __init__(self):
        self.job, self.tries, self.next = None, {}, {}

    def tick(self, locks: dict, now: float) -> str:
        """The lock that just opened, or nothing."""
        if self.job is None:
            for k, v in locks.items():
                if "capsule" in v.get("seal", {}) and v["until"] <= now and self.next.get(k, 0) <= time.monotonic():
                    self.start(k, v["seal"])
                    break
            return ""
        lock_id, proc, started = self.job
        if proc.poll() is None:
            if time.monotonic() - started > 25:
                proc.kill()
            return ""
        self.job = None
        key = proc.stdout.read(200).decode("ascii", "replace")
        proc.stdout.close()
        self.tries[lock_id] = self.tries.get(lock_id, 0) + 1
        self.next[lock_id] = time.monotonic() + min(60, 3 * self.tries[lock_id])
        return lock_id if lock_id in locks and fits(locks[lock_id]["seal"], key) else ""

    def start(self, lock_id: str, seal: dict) -> None:
        self.next[lock_id] = time.monotonic() + 30
        try:
            server = DRAND[self.tries.get(lock_id, 0) % len(DRAND)]
            proc = subprocess.Popen([str(HOME / "tle"), "-n", server, "-c", CHAIN, "-d"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                    stderr=subprocess.DEVNULL, cwd="/", env={}, **nobody())
            self.job = (lock_id, proc, time.monotonic())
            proc.stdin.write(seal["capsule"].encode())
            proc.stdin.close()
        except (OSError, ValueError, subprocess.SubprocessError) as e:
            log(f"can't ask drand: {e!r}")


# ------------------------------------------------------------------------------------------------ apps
_bundles: dict = {}


def bundle_id(app: str) -> str:
    if app not in _bundles:
        try:
            with os.fdopen(os.open(os.path.join(app, "Contents/Info.plist"), os.O_RDONLY | os.O_NONBLOCK), "rb") as f:
                _bundles[app] = str(plistlib.load(f).get("CFBundleIdentifier", ""))
        except Exception:
            _bundles[app] = ""
    return _bundles[app]


@functools.lru_cache(maxsize=4096)
def bundles_of(path: str) -> list:
    """The apps a program belongs to: itself, and any app it sits inside."""
    out, i = [], path.find(".app/")
    while i != -1:
        out.append(bundle_id(path[:i + 4]))
        i = path.find(".app/", i + 5)
    return out


class Native:
    """Asks macOS itself what `ps`, `lsof` and `scutil` would say, without starting them. None: ask them after all."""

    def __init__(self):
        self.known: dict = {}
        self.buf, self.args = ctypes.create_string_buffer(4096), ctypes.create_string_buffer(1 << 20)
        try:
            self.lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
            self.lib.proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64, ctypes.c_void_p, ctypes.c_int]
        except (OSError, AttributeError):
            self.lib = None

    def programs(self) -> list | None:
        """[(pid, path)]. A program is looked at when it's new or has become another one (then its version is another), and
        once more in the next round, in case it was only just starting."""
        try:
            pids = (ctypes.c_int * (self.lib.proc_listallpids(None, 0) + 500))()
            count = self.lib.proc_listallpids(pids, ctypes.sizeof(pids))
            if count >= len(pids):
                return None  # there may be more
            ask, buf, was, now = self.lib.proc_pidinfo, self.buf, self.known, {}
            for pid in pids[:count]:
                if ask(pid, 17, 0, buf, 56) != 56:  # which program this is: PROC_PIDUNIQIDENTIFIERINFO
                    if pid and ask(pid, 17, 1, buf, 56) != 56 and not self.gone(pid):  # with 1, it also answers for one that has ended
                        return None
                    continue
                mark = buf.raw[16:36]
                old = was.get(pid)
                now[pid] = old if old and old[0] == mark and old[1] and old[2] else (mark, self.path(pid), bool(old and old[0] == mark))
            self.known = now
            return [(pid, x[1]) for pid, x in now.items()] if len(now) > 5 else None
        except (AttributeError, OSError, ValueError, TypeError, ctypes.ArgumentError):
            return None

    @staticmethod
    def gone(pid: int) -> bool:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return True
        except OSError:
            pass
        return False

    def path(self, pid: int) -> str:
        """The name it was started with, like `ps`. If there's none, where the program is."""
        name, size = "", ctypes.c_size_t(len(self.args))
        if self.lib.sysctl((ctypes.c_int * 3)(1, 49, pid), 3, self.args, ctypes.byref(size), None, 0) == 0:  # KERN_PROCARGS2
            rest = ctypes.string_at(ctypes.addressof(self.args) + 4, max(0, min(size.value - 4, 16384)))
            name = rest.partition(b"\0")[2].lstrip(b"\0").partition(b"\0")[0].decode("utf-8", "replace").strip()
        if not name:
            n = self.lib.proc_pidpath(pid, self.buf, 4096)
            name = self.buf.raw[:n].decode("utf-8", "replace") if n > 0 else ""
        return name

    @staticmethod
    def ask(f, *args) -> tuple:
        """(the answer, the error): the answer is 0 both when there's nothing and when it went wrong."""
        ctypes.set_errno(0)
        return f(*args), ctypes.get_errno()

    def connections(self, pids: list) -> list | None:
        """[(pid, address, port)] of what's connected or connecting. A question that goes wrong never counts as "none"."""
        out = []
        try:
            info, entry = self.lib.proc_pidinfo, ctypes.create_string_buffer(792)
            for pid in pids:
                for flavor, one in ((1, self.lib.proc_pidfdinfo), (14, self.lib.proc_pidfileportinfo)):  # open files, and those in a message
                    size, table = 512, b""
                    while True:
                        table = ctypes.create_string_buffer(size)
                        got, wrong = self.ask(info, pid, flavor, 0, table, size)
                        if got < size:
                            break
                        size *= 4
                    if got <= 0:
                        if (flavor == 1 or wrong) and not self.gone(pid):
                            return None
                        continue
                    for fd, kind in struct.iter_unpack("=iI", table.raw[:got // 8 * 8]):
                        if kind != 2:  # not a socket
                            continue
                        got, wrong = self.ask(one, pid, fd, 3, entry, 792)
                        if got != 792:
                            if wrong != errno.EBADF and not self.gone(pid):  # (EBADF: closed since)
                                return None
                            continue
                        raw = entry.raw
                        if raw[256] != 2:  # not TCP
                            continue
                        if raw[344] in (2, 4):  # SYN_SENT, ESTABLISHED
                            host = socket.inet_ntop(socket.AF_INET, raw[308:312]) if raw[288] & 1 else socket.inet_ntop(socket.AF_INET6, raw[296:312])
                            out.append((pid, host, int.from_bytes(raw[264:266], "big")))
            return out
        except (AttributeError, OSError, ValueError, TypeError, ctypes.ArgumentError):
            return None

    def proxies(self) -> dict | None:
        try:
            if not hasattr(self, "sc"):
                self.sc = ctypes.CDLL("/System/Library/Frameworks/SystemConfiguration.framework/SystemConfiguration")
                self.cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
                for f, res, args in ((self.sc.SCDynamicStoreCopyProxies, ctypes.c_void_p, [ctypes.c_void_p]), (self.cf.CFRelease, None, [ctypes.c_void_p]),
                                     (self.cf.CFPropertyListCreateData, ctypes.c_void_p, [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_long, ctypes.c_ulong, ctypes.c_void_p]),
                                     (self.cf.CFDataGetLength, ctypes.c_long, [ctypes.c_void_p]), (self.cf.CFDataGetBytePtr, ctypes.c_void_p, [ctypes.c_void_p])):
                    f.restype, f.argtypes = res, args
            d = self.sc.SCDynamicStoreCopyProxies(None)
            if not d:
                return None
            data = self.cf.CFPropertyListCreateData(None, d, 200, 0, None)
            self.cf.CFRelease(d)
            if not data:
                return None
            raw = ctypes.string_at(self.cf.CFDataGetBytePtr(data), self.cf.CFDataGetLength(data))
            self.cf.CFRelease(data)
            return {k: str(int(v)) if isinstance(v, (bool, int)) else v for k, v in plistlib.loads(raw).items() if isinstance(v, (bool, int, str))}
        except Exception:
            return None


native = Native()


def programs(column: str = "comm") -> list:
    found = native.programs() if column == "comm" else None
    if found is not None:
        return found
    try:
        text = subprocess.run(["/bin/ps", "-axwwo", f"pid=,{column}="], capture_output=True, timeout=10).stdout.decode("utf-8", "replace")
    except (OSError, subprocess.SubprocessError):
        return []
    rows = (ln.strip().partition(" ") for ln in text.splitlines())
    return [(int(pid), rest.strip()) for pid, _, rest in rows if pid.isdigit()]


_asked: dict = {}


def close_apps(apps: dict, now: float) -> None:
    if TEST_PORT:  # a test must never close the real apps of whoever runs it
        apps = {b: t for b, t in apps.items() if b.startswith("local.askesis.test")}
    if not apps:
        _asked.clear()
        return
    running = programs()
    for pid in [p for p in _asked if p not in {q for q, _ in running}]:
        del _asked[pid]
    for pid, path in running:
        hit = next((b for b in bundles_of(path) if b in apps and apps[b] <= now), None)
        if hit is None or pid == os.getpid() or ".appex/" in path:  # not the parts macOS itself runs, like Mail's search index
            continue
        try:
            os.kill(pid, signal.SIGKILL if pid in _asked and time.monotonic() - _asked[pid] > 5 else signal.SIGTERM)
            if pid not in _asked:
                log(f"closed {hit}")
        except OSError:
            pass
        _asked.setdefault(pid, time.monotonic())


def browser_connections() -> list:
    """The part of each open browser that does its networking."""
    out = []
    for pid, cmd in programs("command"):
        web = "com.apple.WebKit.Networking" in cmd and cmd.startswith(("/System/", "/Library/Apple/"))
        if web or ("network.mojom.NetworkService" in cmd and any(b in BROWSERS for b in bundles_of(cmd.split(" --", 1)[0]))):
            out.append(pid)
    return out


def reset_browsers() -> None:
    """Ends the browsers' open connections, so a tab that was already open is blocked too. Only the part of a browser
    that does its networking is restarted (it comes back by itself): windows, tabs and text you typed stay."""
    if TEST_PORT:
        return
    for pid in browser_connections():
        try:
            os.kill(pid, signal.SIGKILL)  # Safari's part ignores a polite SIGTERM; both kinds are made to be restarted
        except OSError:
            pass


# ------------------------------------------------------------------------------------------------ the web filter
WEB_PORTS = [TEST_PORT + 1] if TEST_PORT else list(range(7373, 7383))
NETWORKSETUP, SCUTIL = ENV("ASKESIS_GUARD_NETWORKSETUP", "/usr/sbin/networksetup"), ENV("ASKESIS_GUARD_SCUTIL", "/usr/sbin/scutil")
NO_NETWORK = bool(TEST_PORT) and "ASKESIS_GUARD_NETWORKSETUP" not in os.environ  # a test never changes the real settings
ONLY_UNDER = ENV("ASKESIS_GUARD_ONLY_UNDER", "/nowhere/" if TEST_PORT else "")  # tests: only pretend browsers in this folder
STRIKES, STRIKE_TIME = 3, 180.0


def tool(*cmd, text: str = "") -> str:
    try:
        return subprocess.run(list(cmd), input=text, capture_output=True, timeout=10, text=True, errors="replace").stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def proxies() -> dict:
    """The proxy settings that count right now, whatever set them: System Settings, a VPN or a proxy app."""
    found = native.proxies() if SCUTIL == "/usr/sbin/scutil" else None
    if found is not None:
        return found
    return dict_of(tool(SCUTIL, "--proxy"))


def dict_of(text: str) -> dict:
    """The settings in what scutil prints."""
    return dict(re.findall(r"^  (\w+) : (\S+)$", text, re.M))


def own_proxy(p: dict, filter_at: str) -> str:
    """Your own proxy, which the filter passes everything on to."""
    for kind, scheme in (("HTTPS", "http"), ("SOCKS", "socks5"), ("HTTP", "http")):
        host, port = p.get(kind + "Proxy", ""), p.get(kind + "Port", "")
        if p.get(kind + "Enable") == "1" and re.fullmatch(r"[A-Za-z0-9.:_-]{1,253}", host) and port.isdigit() and f"{host}:{port}" != filter_at:
            return f"{scheme}://{f'[{host}]' if ':' in host else host}:{port}"
    return ""


def services() -> list:
    return [ln for ln in tool(NETWORKSETUP, "-listallnetworkservices").splitlines()[1:] if ln and not ln.startswith("*")]


class Network:
    """Points this Mac's "automatic proxy configuration" at the filter, and puts back what was there. Your other proxy
    settings aren't touched."""

    def __init__(self, st: dict):
        self.st = st

    def on(self, url: str) -> bool:
        """Whether something had to be changed."""
        now = proxies()
        if now.get("ProxyAutoConfigEnable") == "1" and now.get("ProxyAutoConfigURLString") == url:
            return False
        old = self.st.setdefault("network", {})
        for s in services():
            m = re.search(r"URL: (.*)\nEnabled: (\w+)", tool(NETWORKSETUP, "-getautoproxyurl", s))
            if m and m[1] == url and m[2] == "Yes":
                continue
            if s not in old:
                mine = m and m[1].endswith("/askesis.pac")
                old[s] = [m[1], m[2] == "Yes"] if m and m[1] != "(null)" and not mine else ["", False]
                save(self.st)  # before anything changes
            tool(NETWORKSETUP, "-setautoproxyurl", s, url)
        for _ in range(5):  # it takes macOS a moment
            if proxies().get("ProxyAutoConfigURLString") == url:
                break
            time.sleep(0.1)
        else:
            self.vpn(url)
        return True

    def vpn(self, url: str) -> None:
        """A VPN brings its own network service, which System Settings' proxy settings don't reach."""
        m = re.search(r"PrimaryService : ([\w.-]+)", tool(SCUTIL, text="show State:/Network/Global/IPv4\n"))
        if not m:
            return
        key = f"State:/Network/Service/{m[1]}/Proxies"
        if key not in self.st.setdefault("vpn", []):
            self.st["vpn"].append(key)
            save(self.st)
        tool(SCUTIL, text=f"d.init\nget {key}\nd.add ProxyAutoConfigEnable # 1\nd.add ProxyAutoConfigURLString {url}\nset {key}\n")

    def off(self) -> None:
        if not self.st.get("network") and not self.st.get("vpn"):
            return
        for s, (url, enabled) in list(self.st.get("network", {}).items()):
            m = re.search(r"URL: (.*)\n", tool(NETWORKSETUP, "-getautoproxyurl", s))
            if m and m[1].endswith("/askesis.pac"):  # not if you've changed it since
                tool(NETWORKSETUP, "-setautoproxyurl", s, url or " ")
                tool(NETWORKSETUP, "-setautoproxystate", s, "on" if enabled else "off")
        for key in self.st.get("vpn", []):
            if "askesis.pac" in tool(SCUTIL, text=f"show {key}\n"):
                tool(SCUTIL, text=f"d.init\nget {key}\nd.remove ProxyAutoConfigEnable\nd.remove ProxyAutoConfigURLString\nset {key}\n")
        self.st.pop("network", None)
        self.st.pop("vpn", None)
        save(self.st)
        log("network settings are back to what they were")


# Apps with a web engine inside that aren't browsers.
EMBEDDED = {"Electron Framework.framework", "Chromium Embedded Framework.framework", "QtWebEngineCore.framework", "nwjs Framework.framework"}
NOT_BROWSERS = {"org.zotero.zotero", "org.mozilla.thunderbird", "com.googlecode.mactlmgr.tlu", "com.cmuxterm.app"}
_engines: dict = {}


def is_browser(app: str) -> bool:
    """Whether an app has a whole Chrome or Firefox engine inside: judged by what's there, not by its name. Safari and
    browsers built on it have no proxy settings of their own, so they follow this Mac's."""
    c = Path(app) / "Contents"
    try:
        stamp = os.lstat(c / "Info.plist").st_mtime
    except OSError:
        return False
    if _engines.get(app, (None,))[0] != stamp:
        _engines[app] = (stamp, bundle_id(app) not in NOT_BROWSERS and _has_engine(c))
    return _engines[app][1]


def _has_engine(c: Path) -> bool:
    try:
        if (c / "MacOS/XUL").exists() or (c / "Frameworks/XUL.framework").exists():
            return True
        for fw in list((c / "Frameworks").glob("*.framework"))[:300]:
            if fw.name not in EMBEDDED and not fw.is_symlink() and any(fw.glob("Versions/*/Helpers/*.app")) and not _electron(fw):
                return True
    except OSError:
        pass
    return False


def _electron(fw: Path) -> bool:
    """An Electron app whose engine has another name."""
    marker, tail = b"ELECTRON_RUN_AS_NODE", b""
    try:
        with os.fdopen(os.open(fw / fw.stem, os.O_RDONLY | os.O_NONBLOCK), "rb") as f:
            if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                return False
            while True:
                chunk = f.read(8 << 20)
                if not chunk:
                    return False
                if marker in tail + chunk:
                    return True
                tail = chunk[-len(marker):]
    except OSError:
        return False


def browser_programs() -> dict:
    """Every running part of every browser: {pid: (the app, whether this is the app's main program)}."""
    out, known = {}, {}  # each app is looked at once a round, not once for each of its parts
    for pid, path in programs():
        i = path.find(".app/Contents/")
        app = path[:i + 4]
        if i <= 0 or not path.startswith(ONLY_UNDER) or path.startswith("/System/"):
            continue
        if app not in known:
            known[app] = is_browser(app) if not TEST_PORT else bundle_id(app).startswith("local.askesis.test")
        if known[app]:
            out[pid] = (app, path.startswith(app + "/Contents/MacOS/"))
    return out


def connections(pids: list) -> list:
    """Where these programs are connected to: [(pid, address, port)]."""
    found = native.connections(pids)
    if found is not None:
        return found
    out, pid = [], 0
    if pids:
        for ln in tool("/usr/sbin/lsof", "-nP", "-w", "-a", "-iTCP", "-sTCP:SYN_SENT,ESTABLISHED", "-p", ",".join(map(str, pids)), "-Fpn").splitlines():
            if ln[:1] == "p" and ln[1:].isdigit():
                pid = int(ln[1:])
            elif ln[:1] == "n" and "->" in ln:
                host, _, port = ln.split("->", 1)[1].rpartition(":")
                if port.isdigit():
                    out.append((pid, host.strip("[]").split("%")[0], int(port)))
    return out


_probed: dict = {}


def is_proxy(host: str, port: int) -> bool:
    """Whether something on this Mac or the local network is a proxy (and not, say, a website you're building)."""
    seen = _probed.get((host, port))
    if seen and time.monotonic() - seen[0] < 300:
        return seen[1]
    found = False
    for hello in (b"\x05\x01\x00", b"CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n"):
        try:
            with socket.create_connection((host, port), 0.5) as c:
                c.settimeout(2 if hello[0] != 5 else 0.5)
                c.sendall(hello)
                got = c.recv(2048)
        except OSError:
            continue
        head = got.lower()
        if hello[0] == 5 and got[:1] == b"\x05" and len(got) == 2 or hello[0] != 5 and re.match(rb"http/1\.[01] (200|407)", head) and (
                b" 407" in head[:13] or not re.search(rb"\ncontent-(type|length):|\ntransfer-encoding:", head)):
            found = True
            break
    if len(_probed) > 500:
        _probed.clear()
    _probed[(host, port)] = (time.monotonic(), found)
    return found


# Services that only look names up. Browsers ask them directly ("secure DNS"), but the pages still go through the filter.
LOOKUPS = [ipaddress.ip_network(x) for x in (
    "1.1.1.0/24", "1.0.0.0/24", "8.8.8.0/24", "8.8.4.0/24", "9.9.9.0/24", "149.112.112.0/24", "208.67.220.0/24", "208.67.222.0/24", "185.228.168.0/23",
    "94.140.14.0/23", "45.90.28.0/22", "2606:4700:4700::/48", "2001:4860:4860::/48", "2620:fe::/48", "2620:119::/32", "2a10:50c0::/32", "2a07:a8c0::/31")]


def goes_around(host: str, port: int, filter_at: tuple) -> bool:
    if (host, port) == filter_at:
        return False
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        return True
    ip = getattr(ip, "ipv4_mapped", None) or ip
    if port in (443, 853) and any(ip in net for net in LOOKUPS if net.version == ip.version):
        return False
    return ip.is_global or is_proxy(str(ip), port)


class Web:
    """Keeps the web filter running, and every browser behind it."""

    def __init__(self, st: dict):
        self.st, self.network, self.proc, self.sock, self.at = st, Network(st), None, None, None
        self.given, self.since, self.next_try, self.next_look, self.strikes = None, 0.0, 0.0, 0.0, {}

    def _listen(self) -> None:
        if not TEST_PORT:
            tool("/sbin/ifconfig", "lo0", "inet", LOOP4, "netmask", "255.255.255.255", "alias")
        for port in WEB_PORTS:
            s = socket.socket()
            try:
                s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                s.bind(("127.0.0.1" if TEST_PORT else LOOP4, port))
                s.listen(512)
                self.sock, self.at = s, s.getsockname()
                return
            except OSError as e:
                s.close()
                log(f"can't listen on port {port}: {e}")

    def tell(self) -> None:
        want = {"hosts": str(HOSTS), "lookup": ENV("ASKESIS_GUARD_LOOKUP", "") if TEST_PORT else "",
                "upstream": "" if NO_NETWORK else own_proxy(proxies(), "%s:%d" % self.at)}
        if want != self.given:
            self.proc.stdin.write(json.dumps(want).encode() + b"\n")
            self.proc.stdin.flush()
            if want["upstream"] and self.given is not None:
                log("the web filter now goes through your own proxy")
            self.given = want

    def tick(self, wanted: bool) -> None:
        if not wanted:
            self.stop()
            return
        if self.proc is None or self.proc.poll() is not None:
            if time.monotonic() < self.next_try:
                return
            self.next_try, self.given = time.monotonic() + 3, None
            try:
                if self.sock is None:
                    self._listen()
                if self.sock is None:
                    return
                self.proc = subprocess.Popen([str(HOME / "askesis-tube"), "web", "-fds", str(self.sock.fileno())], stdin=subprocess.PIPE,
                                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, pass_fds=[self.sock.fileno()], cwd="/", env={}, **nobody())
                self.tell()
            except (OSError, ValueError, subprocess.SubprocessError) as e:
                log(f"the web filter can't start: {e!r}")
                return
            self.since = self.since or time.monotonic()
            log("web filter started")
        if time.monotonic() >= self.next_look:
            self.next_look = time.monotonic() + (0.5 if TEST_PORT else 6)
            try:
                self.tell()
            except OSError:
                return  # it has just stopped; the next round starts it again
            if not NO_NETWORK and self.network.on("http://%s:%d/askesis.pac" % self.at):
                log("this Mac's browsers now go through the web filter")
        self.watch()

    def watch(self) -> None:
        """Cuts off a browser that connects to anything but the filter."""
        now, on_for = time.monotonic(), time.monotonic() - self.since
        parts = browser_programs()
        caught = {}
        for pid, host, port in connections(list(parts)):
            if pid not in caught and goes_around(host, port, self.at):
                caught[pid] = parts[pid]
        for app in {a for a, _ in caught.values()}:
            pids = [p for p, (a, _) in caught.items() if a == app]
            alone = [p for p in pids if not caught[p][1]]  # the part that does the networking: a browser starts a new one by itself
            if on_for < GRACE and alone:
                self.end(alone)
                continue
            if len(alone) < len(pids) and on_for < GRACE * 8:  # connections from before the filter was on; Firefox has no separate part
                continue
            hits = self.strikes[app] = [t for t in self.strikes.get(app, []) if now - t < STRIKE_TIME] + [now]
            if len(hits) < STRIKES and alone:
                self.end(alone)
                continue
            self.end([p for p, (a, _) in parts.items() if a == app])
            name = Path(app).stem[:80]
            log(f"closed {name}: it went around the web filter")
            self.st["around"] = {"name": name, "at": time.time()}
            save(self.st)

    @staticmethod
    def end(pids: list) -> None:
        for pid in pids:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass

    def stop(self) -> None:
        self.network.off() if not NO_NETWORK else None
        if self.proc is not None:
            self.end([self.proc.pid])
            self.proc.wait()
            log("web filter stopped")
        if self.sock is not None:
            self.sock.close()
        if self.st.pop("around", None):
            save(self.st)
        self.proc = self.sock = self.at = self.given = None
        self.since, self.next_look, self.strikes = 0.0, 0.0, {}


# ------------------------------------------------------------------------------------------------ the loop
class Guard:
    def __init__(self, clock: Clock | None = None):
        self.st, self.clock, self.tube, self.opener = load(), clock or Clock(), Tube(), Opener()
        self.web = Web(self.st)

    def tick(self) -> None:
        now = self.clock.now()
        before = len(self.st["locks"])
        opened = self.opener.tick(self.st["locks"], now)
        if opened:
            log(f"lock {opened} opened: its date has come")
            del self.st["locks"][opened]
        if ingest(self.st, now) or opened:
            save(self.st)
        r = rules(self.st)
        filtered = r["youtube"] == "learning" or (r["music"] and r["youtube"] == "open")
        until = max((v["until"] for v in self.st["locks"].values()), default=now)
        same_day = time.localtime(until)[:3] == time.localtime(now)[:3]
        self.tube.ensure({"learning": r["youtube"] == "learning", "no_music": r["music"], "channels": r["channels"],
                          "until": time.strftime("until %H:%M" if same_day else "until %d %b, %H:%M", time.localtime(until))} if filtered else None)
        if apply_hosts(hosts_lines(r)):
            log(f"websites updated: {len(r['sites'])} blocked, YouTube {r['youtube']}")
            if len(self.st["locks"]) >= before and self.st["locks"]:
                reset_browsers()
        close_apps(r["apps"], now)
        self.web.tick(r["web"])

    def run(self) -> None:
        log(f"started, version {VERSION}")
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
        while True:
            try:
                self.tick()
            except Exception as e:  # keep going whatever happens
                log(f"error: {e!r}")
            time.sleep(TICK)


# ------------------------------------------------------------------------------------------------ install
def need_root() -> None:
    if os.geteuid() != 0:
        sys.exit("This needs administrator rights.")


def launchctl(*args) -> int:
    return subprocess.run(["/bin/launchctl", *args], capture_output=True, timeout=30).returncode


def put(src: Path, dst: Path) -> None:
    tmp = dst.with_name("." + dst.name + ".new")
    shutil.copyfile(src, tmp)
    os.chown(tmp, 0, 0)
    os.chmod(tmp, 0o755)
    os.replace(tmp, dst)


def install(watch: str, tube: str, tle: str, user: str) -> None:
    need_root()
    folder, owner = Path(watch), pwd.getpwnam(user)
    if not folder.is_dir() or folder.is_symlink() or folder.stat().st_uid != owner.pw_uid:
        sys.exit("The folder for locks is missing.")
    for d in (HOME, CERTS):
        d.mkdir(parents=True, exist_ok=True)
        os.chown(d, 0, 0)
        os.chmod(d, 0o755)
    put(Path(__file__).resolve(), HOME / "macguard.py")
    put(Path(tube).resolve(), HOME / "askesis-tube")
    put(Path(tle).resolve(), HOME / "tle")
    if not (CERTS / "youtube.key").exists() or time.time() - (CERTS / "youtube.key").stat().st_mtime > 700 * 86400:
        subprocess.run([str(HOME / "askesis-tube"), "cert", str(CERTS)], check=True, timeout=30)
    st = load()
    st["watch"] = str(folder)
    save(st)
    PLIST.write_bytes(plistlib.dumps({"Label": LABEL, "ProgramArguments": ["/usr/bin/python3", "-I", "-B", str(HOME / "macguard.py"), "run"],
                                      "RunAtLoad": True, "KeepAlive": True, "ProcessType": "Interactive"}))
    os.chown(PLIST, 0, 0)
    os.chmod(PLIST, 0o644)
    launchctl("bootout", f"system/{LABEL}")
    for _ in range(20):  # the old one needs a moment to go
        if launchctl("bootstrap", "system", str(PLIST)) == 0:
            break
        time.sleep(0.5)
    else:
        sys.exit("The background service couldn't start.")
    print("ok")


def uninstall() -> None:
    need_root()
    if any(v["until"] > time.time() or "seal" in v for v in load()["locks"].values()):
        sys.exit("A lock is on. You can remove this when it has ended.")
    launchctl("bootout", f"system/{LABEL}")
    apply_hosts([])
    Network(load()).off()
    for kind, addr in (("inet", LOOP4), ("inet6", LOOP6)):
        subprocess.run(["/sbin/ifconfig", "lo0", kind, addr, "-alias"], capture_output=True, timeout=10)
    for p in (PLIST, HOME / "macguard.py", HOME / "askesis-tube", HOME / "tle", CERTS / "youtube.key", CERTS / "youtube.pem", CERTS / "root.pem", STATE):
        p.unlink(missing_ok=True)
    print("ok")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    i = sub.add_parser("install")
    for a in ("--watch", "--tube", "--tle", "--user"):
        i.add_argument(a, required=True)
    sub.add_parser("uninstall")
    sub.add_parser("run")
    a = ap.parse_args()
    if a.cmd == "install":
        install(a.watch, a.tube, a.tle, a.user)
    elif a.cmd == "uninstall":
        uninstall()
    else:
        Guard().run()


if __name__ == "__main__":
    main()
