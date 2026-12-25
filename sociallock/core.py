"""SocialLock core: a vault of social-media logins that opens on a chosen date (drand time-lock).

No printing and no prompts in here, so a command line or an app can sit on top of it.

How a vault works
  * Secrets (account passwords, the mailbox password, ...) are encrypted to the vault's PUBLIC key,
    so new ones can be added any time without being able to read old ones.
  * The PRIVATE key is time-lock encrypted with drand (League of Entropy, quicknet) to the round that
    comes out on the unlock date. Before that round exists nobody can decrypt it.
  * Backup door: the same private key is also locked in a local proof-of-work puzzle that takes far
    longer than the detox (default: twice the detox, at least 60 days). It only matters if drand dies.
  * The vault folder is copied to ~/Documents and iCloud Drive after every change.
"""
from __future__ import annotations

import base64
import ctypes
import hashlib
import json
import math
import os
import queue
import re
import secrets
import shutil
import signal
import socket
import string
import subprocess
import sys
import tempfile
import threading
import time
import contextlib
import fcntl
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

ENV = os.environ.get
HOME = Path.home()
TOOL_DIR = Path(__file__).resolve().parent.parent
_SUPPORT = HOME / "Library/Application Support"
_EARLIER = _SUPPORT / "iphone-agent/sociallock"  # where the first versions kept everything; used only if it's there
STORE = Path(ENV("SOCIALLOCK_STORE", str(_EARLIER if _EARLIER.is_dir() else _SUPPORT / "Askesis")))
OPENSSL = "/usr/bin/openssl"
FORMAT = 1

# drand quicknet
CHAIN = "52db9ba70e0cc0f6eaf7803dd07447a1f5477735fd3f661792ba94600c84e971"
GENESIS = 1692803367
PERIOD = 3
ENDPOINTS = [e for e in ENV("SOCIALLOCK_DRAND", "").split(",") if e] or [
    "https://api.drand.sh/", "https://api2.drand.sh/", "https://api3.drand.sh/", "https://drand.cloudflare.com/"]

FALLBACK_RATE = 357_925  # squarings/s with gmpy2 on an Apple silicon Mac (measured)
NAME_RE = re.compile(r"[a-z0-9][a-z0-9_-]{0,39}")
OWN_PREFIX = "own-"  # a vault that holds one account under its own date: own-<account>
BACKUP_OF = {"backup": "social"}  # backup vault -> the vault it backs up (must open later)
MAIN_OF = {v: k for k, v in BACKUP_OF.items()}


class SocialLockError(Exception):
    pass


class PuzzleNotSolved(SocialLockError):
    def __init__(self, done: float):
        super().__init__(f"Not yet: this Mac has solved {done * 100:.1f}% of the puzzle.")
        self.done = done


class TooEarly(SocialLockError):
    def __init__(self, unlock_ts: float):
        self.unlock_ts = unlock_ts
        super().__init__(f"too early: opens {fmt_time(unlock_ts)} ({fmt_left(unlock_ts - time.time())} left)")


# ----------------------------------------------------------------------------------- helpers
def fmt_time(ts: float) -> str:
    return datetime.fromtimestamp(ts).strftime("%a %d %b %Y, %H:%M")


def fmt_left(seconds: float) -> str:
    if seconds <= 0:
        return "0 minutes"
    d, rem = divmod(int(seconds), 86400)
    h, rem = divmod(rem, 3600)
    m = rem // 60
    parts = ([f"{d} day" + ("s" if d != 1 else "")] if d else []) + ([f"{h} h"] if h else [])
    if not d:
        parts.append(f"{m} min" if m or not h else "")
    return " ".join(p for p in parts if p) or "under a minute"


def round_at(ts: float) -> int:
    """First drand round published at or after `ts`."""
    return max(1, math.ceil((ts - GENESIS) / PERIOD) + 1)


def round_time(rnd: int) -> float:
    return GENESIS + (rnd - 1) * PERIOD


def new_password(length: int = 24) -> str:
    """Random password with upper, lower, digit and a symbol most sites accept."""
    rng = secrets.SystemRandom()
    letters = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
    chars = [rng.choice("ABCDEFGHJKLMNPQRSTUVWXYZ"), rng.choice("abcdefghijkmnopqrstuvwxyz"),
             rng.choice("23456789"), rng.choice("-_.!#%")]
    chars += [rng.choice(letters) for _ in range(length - len(chars))]
    rng.shuffle(chars)
    return "".join(chars)


def write_atomic(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f"{path.name}.{os.getpid()}.{secrets.token_hex(4)}.tmp")
    with open(tmp, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())  # handed to the drive before it replaces the old file
    os.replace(tmp, path)


def copy_atomic(src: Path, dest: Path) -> None:
    """A copy of a big program, ready to run. On the same disk macOS clones it: a file of its own that takes no room
    until one of the two changes. Anywhere else (a USB stick) it's written out."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(f"{dest.name}.{os.getpid()}.{secrets.token_hex(4)}.tmp")
    if ctypes.CDLL(None).clonefile(os.fsencode(src), os.fsencode(tmp), 0) != 0:
        write_atomic(dest, src.read_bytes())
        return dest.chmod(0o755)
    fd = os.open(tmp, os.O_RDONLY)
    try:
        os.fchmod(fd, 0o755)  # (the next line needs a file that can be written)
        ctypes.CDLL(None).fremovexattr(fd, b"com.apple.quarantine", 0)  # "downloaded from the internet": macOS might not run it then
        os.fsync(fd)
    finally:
        os.close(fd)
    os.replace(tmp, dest)


# ----------------------------------------------------------------------------------- reading copies
# When the disk is nearly full, macOS keeps files of iCloud Drive only in iCloud ("dataless"). Reading one downloads
# it first, a second or two each, so nothing you wait for may do that while this Mac has the same file itself. What
# every copy contained is remembered by its date and size. macOS only takes a file off the Mac once it's in iCloud.
DATALESS = 0x40000000


class Offloaded(OSError):
    """The file is only in iCloud right now, and what's in it isn't known here."""


wanted: set = set()       # files that are only in iCloud and have to be read once
_bytes: Dict[str, tuple] = {}   # path -> (version, contents), small files only
_digests: Dict[str, tuple] = {}  # path -> (version, sha256)
_seen: Optional[dict] = None    # copies-seen.json: path -> [date, size, sha256, reached iCloud]
_seen_changed = False


def is_offloaded(path: Path, st: Optional[os.stat_result] = None) -> bool:
    try:
        return bool((st or os.stat(path)).st_flags & DATALESS)
    except (OSError, AttributeError):
        return False


def _is_copy(path: Path) -> bool:  # iCloud Drive, or Documents (which iCloud can also keep), or a backup folder
    return not str(path).startswith((str(STORE), str(TOOL_DIR)))


def _memory() -> dict:
    global _seen
    if _seen is None:
        try:
            d = json.loads((STORE / "copies-seen.json").read_text())
            _seen = {k: v for k, v in d.items() if isinstance(v, list) and len(v) == 4}
        except (OSError, ValueError, AttributeError):
            _seen = {}
    return _seen


def _remember(path: Path, st: os.stat_result, sha: str, uploaded: Optional[bool] = None) -> None:
    global _seen_changed
    old = _memory().get(str(path))
    same = old is not None and old[:3] == [st.st_mtime_ns, st.st_size, sha]
    new = [st.st_mtime_ns, st.st_size, sha, uploaded if uploaded is not None else bool(same and old[3])]
    if new != old:
        _memory()[str(path)] = new
        _seen_changed = True


def save_memory() -> None:
    """Keeps what's known about the copies for the next start. Only losing time depends on it, never a password."""
    global _seen_changed
    if _seen_changed:
        _seen_changed = False
        try:
            write_atomic(STORE / "copies-seen.json", json.dumps({k: v for k, v in list(_memory().items()) if os.path.exists(k)}).encode())
        except OSError:
            pass


def read_file(path: Path, fetch: bool = False) -> bytes:
    """The contents. Offloaded is raised for a file that's only in iCloud, unless `fetch` allows the wait."""
    st = os.stat(path)
    if is_offloaded(path, st) and not fetch:
        wanted.add(str(path))
        raise Offloaded(11, "only in iCloud right now", str(path))
    version = (st.st_ino, st.st_mtime_ns, st.st_ctime_ns, st.st_size)
    known = _bytes.get(str(path))
    if known and known[0] == version:
        return known[1]
    data = Path(path).read_bytes()
    st = os.stat(path)  # a download changes it
    version = (st.st_ino, st.st_mtime_ns, st.st_ctime_ns, st.st_size)
    if len(data) == st.st_size:
        sha = hashlib.sha256(data).hexdigest()
        _digests[str(path)] = (version, sha)
        if len(data) < 65536:
            _bytes[str(path)] = (version, data)
        if _is_copy(path):
            _remember(path, st, sha)
    return data


def digest(path: Path, fetch: bool = False) -> str:
    """Tells two files apart without reading them again while they haven't changed."""
    st = os.stat(path)
    if is_offloaded(path, st):
        known = _memory().get(str(path))
        if known and known[:2] == [st.st_mtime_ns, st.st_size]:
            return known[2]
    else:
        known = _digests.get(str(path))
        if known and known[0] == (st.st_ino, st.st_mtime_ns, st.st_ctime_ns, st.st_size):
            return known[1]
    return hashlib.sha256(read_file(path, fetch)).hexdigest()


def is_known(path: Path) -> bool:
    """Whether it can be compared right now. If not, it's put on the list of files to download."""
    try:
        digest(path)
    except Offloaded:
        return False
    except OSError:
        pass
    return True


def read_copy(path: Path, twin: Path, fetch: bool = False) -> bytes:
    """Reads a copy; if it's only in iCloud and known to be the same as `twin` on this Mac, reads that one."""
    if path != twin and is_offloaded(path):
        try:
            if digest(path) == digest(twin):
                return read_file(twin)
        except OSError:
            pass
    return read_file(path, fetch)


def fetch_wanted() -> None:
    """Downloads the files nothing is known about, so the next start knows them. Run in the background."""
    def one(f: str) -> None:
        try:
            read_file(Path(f), fetch=True)
        except OSError:
            pass
        wanted.discard(f)
    with ThreadPoolExecutor(4) as pool:
        list(pool.map(one, sorted(list(wanted))))


def flush_disks(folders: List[Path]) -> None:
    """Call before deleting anything whose replacement was just written. fsync can leave data in the drive's own
    cache, where a power cut loses it; F_FULLFSYNC empties that cache for the whole drive, so once is enough."""
    for f in folders:
        try:
            fd = os.open(f, os.O_RDONLY)
        except OSError:
            continue
        try:
            os.fsync(fd)
            fcntl.fcntl(fd, fcntl.F_FULLFSYNC)
        except (AttributeError, OSError):  # some network and USB drives don't support it
            pass
        finally:
            os.close(fd)


def stamp() -> str:
    return datetime.now().strftime("%Y-%m-%d %H%M%S")


META_FIELDS = ("role", "mailbox", "provider", "label", "stage", "vault", "plain", "icon",
               "hidden")  # off the list in the app, though something is kept for it
METHODS = ("drand", "puzzle", "both")  # non-secret facts kept per account
STAGES = ("signed-in", "existing")  # a mailbox made with a sealed password and still signed in / one you already had


def check_name(name: str) -> str:
    name = name.strip().lower()
    if not NAME_RE.fullmatch(name):
        raise SocialLockError("Use a short lowercase name: letters, digits, - or _ (e.g. instagram, proton).")
    return name


# ----------------------------------------------------------------------------------- openssl
def ssl(args: List[str], data: bytes = b"", env: Optional[dict] = None) -> bytes:
    r = subprocess.run([OPENSSL, *args], input=data, capture_output=True, env=dict(os.environ, **(env or {})))
    if r.returncode != 0:
        raise SocialLockError(f"openssl {args[0]} failed: {r.stderr.decode(errors='replace').strip()[:200]}")
    return r.stdout


def new_private_key() -> bytes:
    return ssl(["genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:3072"])


def public_of(private_pem: bytes) -> bytes:
    return ssl(["pkey", "-pubout", "-in", "/dev/stdin"], private_pem)


def aes_encrypt(data: bytes, password: str, iters: int = 600000) -> str:
    return ssl(["enc", "-aes-256-cbc", "-pbkdf2", "-iter", str(iters), "-salt", "-a", "-A",
                "-pass", "env:SL_PASS"], data, {"SL_PASS": password}).decode()


def aes_decrypt(b64: str, password: str, iters: int = 600000) -> bytes:
    return ssl(["enc", "-d", "-aes-256-cbc", "-pbkdf2", "-iter", str(iters), "-a", "-A",
                "-pass", "env:SL_PASS"], b64.encode() + b"\n", {"SL_PASS": password})


def seal(text: str, public_pem_path: Path) -> dict:
    """Hybrid: a random key, RSA-OAEP encrypted to the vault, protects the text (any length)."""
    k = secrets.token_hex(32)
    rk = ssl(["pkeyutl", "-encrypt", "-pubin", "-inkey", str(public_pem_path),
              "-pkeyopt", "rsa_padding_mode:oaep"], k.encode())
    return {"k": base64.b64encode(rk).decode(), "c": aes_encrypt(text.encode(), k, 10000)}


def unseal(entry: dict, private_pem: bytes) -> str:
    with tempfile.NamedTemporaryFile() as f:  # wrapped key only; the private key goes through stdin
        f.write(base64.b64decode(entry["k"]))
        f.flush()
        k = ssl(["pkeyutl", "-decrypt", "-inkey", "/dev/stdin", "-in", f.name,
                 "-pkeyopt", "rsa_padding_mode:oaep"], private_pem).decode()
    return aes_decrypt(entry["c"], k, 10000).decode()


# ----------------------------------------------------------------------------------- drand / tle
def tle_path() -> str:
    for p in [ENV("SOCIALLOCK_TLE"), TOOL_DIR / "bin/tle", STORE / "bin/tle"]:
        if p and Path(p).is_file() and os.access(p, os.X_OK):
            return str(p)
    found = shutil.which("tle")
    if found:
        return found
    raise SocialLockError("drand's `tle` tool is missing (expected in bin/tle next to the tool).")


_good_endpoint = ""  # the drand server that answered last; asked first next time


# What drand says about its chain. It never changes: CHAIN is the hash of it (all but the schemeID), which tle checks every time.
CHAIN_INFO = (b'{"public_key":"83cf0f2896adee7eb8b5f01fcad3912212c437e0073e911fb90022d3e760183c8c4b450b6a0a6c3ac6a5776a2d1064510d1fec758c921cc22b0e'
              b'17e63aaf4bcb5ed66304de9cf809bd274ca73bab4af5a6e9c76a4bc09e76eae8991ef5ece45a","period":3,"genesis_time":1692803367,"hash":"'
              + CHAIN.encode() + b'","groupHash":"f477d5c89f21a17c863a7f937c6a6d15859414d2be09cd448d4279af331c5d3e","schemeID":"bls-unchained-g1-rfc9380",'
              b'"metadata":{"beaconID":"quicknet"}}')


def _tle_here(args: List[str], data: bytes) -> bytes:
    """Encrypting needs nothing from drand but CHAIN_INFO, so tle gets that from this process, over this Mac's own loopback.
    So it says nothing about drand being there: see drand_selftest."""
    with socket.create_server(("127.0.0.1", 0)) as server:
        server.settimeout(10)

        def answer() -> None:
            try:
                c, _ = server.accept()
                with c:
                    c.settimeout(5)
                    asked = b""
                    while b"\r\n\r\n" not in asked:
                        more = c.recv(4096)
                        if not more or len(asked) > 65536:
                            return
                        asked += more
                    c.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: %d\r\n\r\n" % len(CHAIN_INFO) + CHAIN_INFO)
            except OSError:
                pass
        threading.Thread(target=answer, daemon=True).start()
        r = subprocess.run([tle_path(), "-n", "http://127.0.0.1:%d/" % server.getsockname()[1], "-c", CHAIN, *args], input=data, capture_output=True, timeout=20)
    if r.returncode != 0:
        raise SocialLockError("tle couldn't seal it: " + r.stderr.decode(errors="replace").strip()[-160:])
    return r.stdout


def _ask(ep: str, args: List[str], data: bytes, answers: queue.Queue, running: list) -> None:
    try:
        p = subprocess.Popen([tle_path(), "-n", ep, "-c", CHAIN, *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        running.append(p)
        try:
            out, err = p.communicate(data, timeout=20)
        except subprocess.TimeoutExpired:
            p.kill()
            p.communicate()
            answers.put((ep, None, "no answer"))
            return
        answers.put((ep, out if p.returncode == 0 else None, err.decode(errors="replace").strip()))
    except Exception as e:  # whatever it is, somebody waits for an answer
        answers.put((ep, None, str(e)))


HEDGE = 1.0  # seconds without an answer before the next server is asked too


def _tle(args: List[str], data: bytes) -> bytes:
    global _good_endpoint
    tle_path()  # missing: said at once
    due = "-d" not in args or round_time(capsule_round(data)) <= time.time()
    errors: List[str] = []
    for attempt in range(3):  # a Wi-Fi hiccup or a server that's a few seconds behind shouldn't fail the whole thing
        if attempt:
            time.sleep(2 * attempt)
        errors, running = [], []
        answers: queue.Queue = queue.Queue()
        todo, open_ = sorted(ENDPOINTS, key=lambda e: e != _good_endpoint), 0
        try:
            while todo or open_:
                if todo:
                    threading.Thread(target=_ask, args=(todo.pop(0), args, data, answers, running), daemon=True).start()
                    open_ += 1
                try:
                    ep, out, err = answers.get(timeout=HEDGE if todo else None)
                except queue.Empty:
                    continue
                open_ -= 1
                if out is not None:
                    _good_endpoint = ep
                    return out
                if "too early" in err and not due:  # tle also says this when a server is down, so once it's due ask the others
                    raise SocialLockError("too early")
                errors.append(f"{ep}: {err[-160:]}")
        finally:
            for p in running:
                if p.poll() is None:
                    p.kill()
    raise SocialLockError("could not reach drand:\n  " + "\n  ".join(errors))


def tlock(data: bytes, rnd: int, force: bool = False) -> bytes:
    args = ["-e", "-a", "-r", str(rnd)] + (["-f"] if force else [])
    try:
        return _tle_here(args, data)
    except (OSError, subprocess.SubprocessError, SocialLockError):
        return _tle(args, data)  # something on this Mac stops programs from talking to each other: drand is asked after all


def tunlock(capsule: bytes) -> bytes:
    return _tle(["-d"], capsule)


def capsule_round(capsule: bytes) -> int:
    """Reads the round a tlock capsule is locked to (it's in the clear in the age header)."""
    body = b"".join(l for l in capsule.strip().splitlines() if not l.startswith(b"-----"))
    raw = base64.b64decode(body)
    m = re.search(rb"-> tlock (\d+) ([0-9a-f]{64})", raw)
    if not m or m.group(2).decode() != CHAIN:
        raise SocialLockError("time-lock capsule has an unexpected header")
    return int(m.group(1))


def beside(work: Callable[[], None]) -> Callable[[], None]:
    """Does something in the background. Call what this returns to wait for it; it raises what the work raised."""
    failed: List[BaseException] = []

    def run() -> None:
        try:
            work()
        except BaseException as e:
            failed.append(e)
    t = threading.Thread(target=run, daemon=True)
    t.start()

    def wait() -> None:
        t.join()
        if failed:
            raise failed[0]
    return wait


def drand_selftest() -> None:
    """Encrypts a random token to an already-published round and decrypts it again."""
    token = secrets.token_hex(16).encode()
    if tunlock(tlock(token, round_at(time.time()) - 20, force=True)) != token:
        raise SocialLockError("drand self-test failed")


# ----------------------------------------------------------------------------------- puzzle (backup door)
def _is_prime(n: int, rounds: int = 40) -> bool:
    if n < 4:
        return n in (2, 3)
    for p in (2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37):
        if n % p == 0:
            return n == p
    d, s = n - 1, 0
    while d % 2 == 0:
        d //= 2
        s += 1
    for _ in range(rounds):
        x = pow(secrets.randbelow(n - 3) + 2, d, n)
        if x in (1, n - 1):
            continue
        for _ in range(s - 1):
            x = pow(x, 2, n)
            if x == n - 1:
                break
        else:
            return False
    return True


def _prime(bits: int) -> int:
    try:  # the same openssl that makes the vault's key; Python alone needs about half a second for each
        c = int(ssl(["prime", "-generate", "-bits", str(bits)]))
        if c.bit_length() == bits and _is_prime(c):
            return c
    except (SocialLockError, ValueError, OSError):
        pass
    while True:
        c = secrets.randbits(bits) | (1 << (bits - 1)) | 1
        if _is_prime(c):
            return c


def _puzzle_password(x: int, n: int) -> str:
    return hashlib.sha256(x.to_bytes((n.bit_length() + 7) // 8, "big")).hexdigest()


def _squarer(n: int):
    try:
        import gmpy2
        return gmpy2.mpz, (lambda v: gmpy2.powmod(v, 2, n)), True
    except ImportError:
        return int, (lambda v: v * v % n), False


def measure_rate(windows: int = 4, seconds: float = 0.1) -> float:
    """Squarings per second, assuming the fast gmpy2 library (so installing it can't shortcut the wait). The best of a
    few short runs: something else running at that moment can't make the puzzle shorter."""
    n = secrets.randbits(2048) | (1 << 2047) | 1
    mpz, sq, fast = _squarer(n)
    x, rate = mpz(3), 0.0
    for _ in range(windows):
        done, t0 = 0, time.perf_counter()
        while time.perf_counter() - t0 < seconds:
            for _ in range(2_000):
                x = sq(x)
            done += 2_000
        rate = max(rate, done / (time.perf_counter() - t0) * 1.02)
    return max(rate if fast else rate * 4.4, FALLBACK_RATE)


def make_puzzle(private_pem: bytes, days: float) -> dict:
    if ENV("SOCIALLOCK_PUZZLE_T"):
        T, rate = int(ENV("SOCIALLOCK_PUZZLE_T")), float(FALLBACK_RATE)
    else:
        rate = measure_rate()
        T = int(rate * days * 86400)
    p, q = _prime(1024), _prime(1024)
    n, phi = p * q, (p - 1) * (q - 1)
    x = pow(2, pow(2, T, phi), n)
    puzzle = {"n": str(n), "T": T, "rate": round(rate), "days": round(T / rate / 86400, 4),
              "ciphertext": aes_encrypt(private_pem, _puzzle_password(x, n)),
              "how": "x=2; repeat T times: x = x*x mod n; password = sha256(x as big-endian bytes, length of n)"
                     ".hex(); then: echo <ciphertext> | openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -a -A "
                     "-pass pass:<password>   -> the vault's private key"}
    del p, q, phi, x
    return puzzle


def solve_puzzle(puzzle: dict, progress_file: Path, report: Callable[[float, float, float], None]) -> bytes:
    """Does the work, then opens what the puzzle holds. Resumable, see work_on_puzzle."""
    x = work_on_puzzle(puzzle, progress_file, report)
    return aes_decrypt(puzzle["ciphertext"], _puzzle_password(x, int(puzzle["n"])))


def work_on_puzzle(puzzle: dict, progress_file: Path, report: Callable[[float, float, float], None]) -> int:
    """Only the computing. Resumable. report(fraction_done, rate, seconds_left). Raises KeyboardInterrupt after saving.
    Along with the progress it keeps how long it has worked ("spent", in seconds) and how fast ("rate")."""
    n, T = int(puzzle["n"]), int(puzzle["T"])
    mpz, sq, _ = _squarer(n)
    done, x, spent, speed = 0, 2, 0.0, None
    if progress_file.exists():
        st = json.loads(progress_file.read_text())
        if st.get("n") == puzzle["n"]:
            done, x, spent, speed = st["done"], int(st["x"]), _number(st.get("spent")) or 0.0, _number(st.get("rate"))
    x = mpz(x)
    t0, d0 = time.monotonic(), done  # this clock stands still while the Mac sleeps, and so does the work
    last = t0
    safe = (done, x)

    def save(d, v):
        ran = time.monotonic() - t0
        st = {"n": puzzle["n"], "done": d, "x": str(int(v)), "spent": round(spent + ran, 1), "saved": time.time()}
        rate = (d - d0) / ran if ran >= 5 else speed  # a few seconds say little about the speed
        write_atomic(progress_file, json.dumps(dict(st, rate=round(rate)) if rate else st).encode())

    if done < T:
        save(done, x)  # so the timer runs from the first second
    try:
        while done < T:
            step = min(20_000, T - done)  # pausing loses one step at most
            for _ in range(step):
                x = sq(x)
            done += step
            safe = (done, x)
            if time.monotonic() - last > 30 or done == T:
                save(done, x)
                last = time.monotonic()
            rate = (done - d0) / max(time.monotonic() - t0, 1e-9)
            report(done / T, rate, (T - done) / max(rate, 1))
    except KeyboardInterrupt:
        save(*safe)
        raise
    return int(x)


def _number(v: object) -> Optional[float]:
    """A number above zero from a file, or None."""
    return float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) and 0 < v < 1e15 else None


def _saved_work(puzzle: dict, progress_file: Path) -> Optional[dict]:
    """What the solver saved last for this puzzle, if anything."""
    try:
        st = json.loads(progress_file.read_text())
        return st if st["n"] == puzzle["n"] and isinstance(st["done"], int) and st["done"] / int(puzzle["T"]) >= 0 else None
    except (OSError, ValueError, KeyError, TypeError, ZeroDivisionError):
        return None  # unreadable: treated as not started (the solver resumes from its own last save)


def puzzle_progress(puzzle: dict, progress_file: Path) -> Optional[float]:
    """How much of a puzzle this Mac has solved (None if it hasn't started)."""
    st = _saved_work(puzzle, progress_file)
    return st["done"] / int(puzzle["T"]) if st else None


def puzzle_timer(puzzle: dict, progress_file: Path, running: bool) -> Optional[dict]:
    """How long this Mac has worked on a puzzle ("spent") and about how long is left, in seconds. While it's running,
    "from" is the moment to count from. None if it hasn't started."""
    st = _saved_work(puzzle, progress_file)
    if not st:
        return None
    spent, saved, rate = _number(st.get("spent")) or 0.0, _number(st.get("saved")), _number(st.get("rate")) or _number(puzzle.get("rate"))
    return {"spent": spent, "from": round(saved - spent) if running and saved else None,
            "left": max(0, round((int(puzzle["T"]) - st["done"]) / rate)) if rate else None}


def solver_running(pid_file: Path) -> bool:
    """A solver holds a lock on its pid file while it runs (pid numbers alone can be reused)."""
    try:
        with open(pid_file, "a") as f:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                return True
            fcntl.flock(f, fcntl.LOCK_UN)
            return False
    except OSError:
        return False


def start_solver(command: List[str], pid_file: Path) -> None:
    """Runs a `social-lock` solve command detached, so it keeps going after the app quits."""
    if solver_running(pid_file):
        return
    fast = STORE.parent / "focuslock/venv/bin/python"  # optional: a Python with gmpy2 solves about 4x faster
    subprocess.Popen([str(fast) if fast.exists() else sys.executable, "-m", "sociallock", *command], cwd=str(TOOL_DIR),
                     env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"), stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    for _ in range(20):  # wait briefly for it to say it's running
        if solver_running(pid_file):
            break
        time.sleep(0.05)


def stop_solver(pid_file: Path) -> None:
    told = False
    for _ in range(40):
        if not solver_running(pid_file):
            break
        if not told:
            try:
                os.kill(int(pid_file.read_text().strip()), signal.SIGINT)  # the solver saves its progress on Ctrl-C
                told = True
            except (OSError, ValueError):
                pass  # it has only just started: its number isn't in the file yet
        time.sleep(0.05)


def puzzles_state(works: List[Tuple[dict, Path]], running: bool) -> dict:
    """Puzzles that are solved one after the other, as if they were one: their length, how much is done, and the timer."""
    saved = [_saved_work(p, f) for p, f in works]
    lengths = [int(p["T"]) / p["rate"] for p, _ in works]
    out = {"puzzle": max(1, round(sum(lengths))), "progress": None, "timer": None}
    if not any(saved):
        return out
    speeds = [r for r in (_number(s.get("rate")) for s in saved if s) if r]
    left = sum((int(p["T"]) - (s["done"] if s else 0)) / (speeds[-1] if speeds else p["rate"]) for (p, _), s in zip(works, saved))
    spent = sum(_number(s.get("spent")) or 0.0 for s in saved if s)
    last = max((_number(s.get("saved")) or 0.0 for s in saved if s), default=0.0)
    return dict(out, progress=sum(s["done"] for s in saved if s) / sum(int(p["T"]) for p, _ in works),
                timer={"spent": spent, "from": round(last - spent) if running and last else None, "left": max(0, round(left))})


def halt_solver(do: str, puzzle: dict, progress_file: Path, pid_file: Path) -> None:
    halt_solvers(do, [(puzzle, progress_file)], pid_file)


def halt_solvers(do: str, works: List[Tuple[dict, Path]], pid_file: Path) -> None:
    """"pause" stops the work and keeps everything. "stop" also sets the timer back to zero. "reset" throws the work
    away, so the puzzle starts from the beginning."""
    if do not in ("pause", "stop", "reset"):
        raise SocialLockError("Unknown action.")
    stop_solver(pid_file)
    if solver_running(pid_file):  # it would save over what's changed here
        raise SocialLockError("It's still stopping. Try again in a moment.")
    saved = [(f, st, st["done"] >= int(p["T"])) for p, f in works for st in [_saved_work(p, f)] if st]
    if not saved or do == "pause":
        return
    if len(saved) == len(works) and all(solved for _, _, solved in saved):
        raise SocialLockError("This puzzle is already solved.")
    for f, st, _ in saved:
        if do == "reset":
            f.unlink(missing_ok=True)
        else:
            write_atomic(f, json.dumps(dict(st, spent=0)).encode())


def as_solver(pid_file: Path, work: Callable[[], None]) -> None:
    """The solver itself: gentle, only one at a time, and it can be paused."""
    try:
        os.nice(10)  # other apps come first
    except OSError:
        pass
    signal.signal(signal.SIGINT, signal.default_int_handler)  # it can be off, depending on what started the app
    with open(pid_file, "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return
        lock.truncate(0)
        lock.write(str(os.getpid()))
        lock.flush()
        try:
            work()
        except KeyboardInterrupt:
            pass


# ----------------------------------------------------------------------------------- vault
# A second lock inside the seal, set by the app (plain.py): what gets sealed is first encrypted with the vault key,
# so once the date comes it still takes Touch ID or the paper recovery key. Neither one opens anything early.
WRAPPED = "askesis-wrapped-v1:"
WRAP: Callable[[str, str], str] = lambda account, secret: secret
UNWRAP: Callable[[str, str], Optional[str]] = lambda account, text: text


def backup_folders() -> List[Path]:
    """Extra places the user added (a USB stick, an external drive, Dropbox...). Ones not plugged in are skipped."""
    try:
        return [Path(p) for p in json.loads((STORE / "backup-folders.json").read_text()) if Path(p).is_dir()]
    except (OSError, ValueError):
        return []


def set_backup_folders(folders: List[str]) -> None:
    write_atomic(STORE / "backup-folders.json", json.dumps(sorted(set(folders)), indent=1).encode())


ROOT = "Askesis"  # the one folder this app keeps in each place: Askesis/Vaults, Askesis/Passwords, Askesis/Archive


def _bases() -> List[Path]:
    if ENV("SOCIALLOCK_COPY_DIRS") is not None:  # tests
        return [Path(p) for p in ENV("SOCIALLOCK_COPY_DIRS", "").split(os.pathsep) if p]
    icloud = HOME / "Library/Mobile Documents/com~apple~CloudDocs"
    return [HOME / "Documents"] + ([icloud] if icloud.exists() else [])


def roots() -> List[Path]:
    return [b / ROOT for b in _bases() + backup_folders()]


def old_saved() -> List[Path]:
    """Folders with readable passwords from earlier versions that haven't been moved yet."""
    return [b / "SocialLock saved passwords" for b in _bases()] + [b / "SocialLock/SocialLock saved passwords" for b in backup_folders()]


def copy_dirs(name: str) -> List[Path]:
    return [r / ("Archive" if "-archived-" in name else "Vaults") / name for r in roots()]


def set_aside(d: Path) -> None:
    """Moves a vault copy to the Archive folder next to it, as "<name> (older <time>)". Never deletes."""
    dest = d.parent.parent / "Archive" / f"{d.name} (older {stamp()})"
    dest.parent.mkdir(parents=True, exist_ok=True)
    while dest.exists():
        dest = dest.with_name(dest.name + "+")
    d.rename(dest)


def _facts(d: Path) -> Optional[dict]:
    """What makes a vault copy what it is: every file but the bundled tools and the README."""
    try:
        files = {str(p.relative_to(d)): read_file(p) for p in d.rglob("*")
                 if p.is_file() and p.name not in ("README.txt", ".DS_Store") and p.relative_to(d).parts[0] != "tool"}
    except OSError:
        return None
    return files if "vault.json" in files and "public.pem" in files else None


def consolidate() -> List[str]:
    """Earlier versions kept a separate folder per vault ("SocialLock vault - ...", "SocialLock saved passwords").
    Moves them all into the one Askesis folder. The only thing removed is an archived copy that's identical,
    byte for byte, to another archived copy next to it."""
    moved = []
    for base, root in [(b, b / ROOT) for b in _bases()] + [(b / "SocialLock", b / ROOT) for b in backup_folders()]:
        try:
            old = sorted(p for p in map(base.joinpath, os.listdir(base)) if p.name.startswith("SocialLock ") and p.is_dir())
        except OSError:
            continue
        for d in old:
            try:
                if d.name == "SocialLock saved passwords":
                    dest = root / "Passwords"
                    dest.mkdir(parents=True, exist_ok=True)
                    os.chmod(dest, 0o700)
                    for f in sorted(d.iterdir()):
                        if f.name == ".DS_Store":
                            continue
                        to = dest / f.name
                        if to.exists() and to.read_bytes() == f.read_bytes():
                            f.unlink()
                            continue
                        if to.exists():
                            to = dest / f"{f.name.split(' older ')[0].split('.')[0]} older {stamp()} {secrets.token_hex(2)}.txt"
                        f.rename(to)
                elif d.name.startswith("SocialLock vault - "):
                    name = d.name[len("SocialLock vault - "):]
                    dest = root / ("Archive" if "-archived-" in name or " (older " in name else "Vaults") / name
                    if dest.exists():
                        dest = root / "Archive" / f"{name} (older {stamp()} {secrets.token_hex(2)})"
                    dest.parent.mkdir(parents=True, exist_ok=True)
                    d.rename(dest)
                else:
                    continue
                moved.append(d.name)
                if d.exists() and all(f.name == ".DS_Store" for f in d.iterdir()):
                    shutil.rmtree(d)
            except OSError:
                continue
        try:
            if moved and base.name == "SocialLock" and all(n == ".DS_Store" for n in os.listdir(base)):
                shutil.rmtree(base)
        except OSError:
            pass
        kept: List[dict] = []
        try:
            archive = sorted((root / "Archive").iterdir(), key=lambda p: " (older " in p.name) if (root / "Archive").exists() else []
        except OSError:
            archive = []
        keys: Dict[str, List[Path]] = {}
        for d in archive:  # (Puzzles: see archive.py)
            try:
                if d.name != "Puzzles":
                    keys.setdefault(digest(d / "public.pem"), []).append(d)
            except OSError:  # not a vault, or only in iCloud and not known yet: next time
                continue
        for d in [d for same in keys.values() if len(same) > 1 for d in same]:  # every seal has its own key: only copies of one can be the same
            facts = _facts(d)
            if facts is None:
                continue
            if facts in kept:
                shutil.rmtree(d, ignore_errors=True)
            else:
                kept.append(facts)
    return moved


class Vault:
    """One detox vault on disk: vaults/<name>/ (and vaults/<name>.previous/ while re-locking)."""

    def __init__(self, name: str = "social", path: Optional[Path] = None):
        self.name = check_name(name)
        self.path = path or STORE / "vaults" / self.name

    # --- files
    @property
    def exists(self) -> bool:
        return (self.path / "vault.json").exists()

    @property
    def meta(self) -> dict:
        return json.loads((self.path / "vault.json").read_text())

    @property
    def accounts(self) -> Dict[str, dict]:
        p = self.path / "accounts.json"
        return json.loads(p.read_text()) if p.exists() else {}

    def _save_accounts(self, accounts: Dict[str, dict]) -> None:
        write_atomic(self.path / "accounts.json", json.dumps(accounts, indent=1).encode())

    @contextlib.contextmanager
    def locked(self):
        """One writer at a time for this vault's account list (the app, the CLI, a second app)."""
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with open(self.path.with_name(f".{self.path.name}.lock"), "a") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            try:
                yield
            finally:
                fcntl.flock(f, fcntl.LOCK_UN)

    @property
    def previous(self) -> "Vault":
        return Vault(self.name, self.path.with_name(self.name + ".previous"))

    @property
    def progress_file(self) -> Path:
        return self.path.with_name(self.path.name + "-puzzle-progress.json")

    def unlock_ts(self) -> float:
        """When it opens: the drand round's time, or (puzzle only) the estimate made when it was sealed."""
        m = self.meta
        if m.get("round"):
            return round_time(int(m["round"]))
        return datetime.fromisoformat(m["unlock_at"]).timestamp()

    # --- create
    def create(self, unlock_ts: Optional[float], puzzle_days: Optional[float] = None,
               accounts: Optional[Dict[str, dict]] = None, method: str = "both") -> dict:
        """Makes a fresh vault. `method`:
          "drand"  the same as "both": a date never comes without a backup puzzle any more (older vaults may have none)
          "puzzle" opens after about `puzzle_days` of computing on this Mac (no date, no drand)
          "both"   opens at `unlock_ts`, with a puzzle of `puzzle_days` (as long as the lock, unless given) as a backup door if drand is gone
        `accounts` carries over names/logins on re-lock."""
        if self.exists:
            raise SocialLockError(f"A vault named {self.name!r} already exists.")
        if accounts is None and any((d / "vault.json").exists() for d in copy_dirs(self.name)):
            raise SocialLockError("A copy of this vault exists (Documents or iCloud). Restore it instead of making a new one.")
        if method not in METHODS:
            raise SocialLockError("Pick how to seal it: date, puzzle, or both.")
        if method == "drand":  # a date always gets a puzzle as long as the lock, in case drand is ever gone
            method = "both"
        now = time.time()
        if method == "puzzle":
            if not puzzle_days or puzzle_days <= 0:
                raise SocialLockError("Pick how long the puzzle should take.")
            if puzzle_days > 5 * 366:
                raise SocialLockError("Pick a puzzle under 5 years.")
            unlock_ts = now + puzzle_days * 86400  # an estimate: it opens when this Mac has solved it
        else:
            if unlock_ts is None:
                raise SocialLockError("Pick a date.")
        if unlock_ts < now + 60:
            raise SocialLockError("The unlock time must be at least a minute in the future.")
        if unlock_ts > now + 5 * 366 * 86400:
            raise SocialLockError("Pick an unlock date within 5 years.")
        detox_days = (unlock_ts - now) / 86400
        if method == "both":
            if puzzle_days is None:
                puzzle_days = detox_days
            if puzzle_days < detox_days:  # a backup door that opens first would be a shortcut
                raise SocialLockError(f"The backup puzzle has to take at least as long as the lock "
                                      f"({detox_days:.1f} days), or it would be a shortcut.")
        private_pem = new_private_key()
        staging = self.path.with_name(self.path.name + ".new")
        shutil.rmtree(staging, ignore_errors=True)
        rnd = None
        if method in ("drand", "both"):
            tested = beside(drand_selftest)  # takes as long as the network does, so the rest is made meanwhile
            rnd = round_at(unlock_ts)
            capsule = tlock(private_pem, rnd)
            if capsule_round(capsule) != rnd:
                raise SocialLockError("time-lock capsule check failed; nothing created")
            write_atomic(staging / "key.tle", capsule)
        write_atomic(staging / "public.pem", public_of(private_pem))
        if method in ("puzzle", "both"):
            write_atomic(staging / "puzzle.json", json.dumps(make_puzzle(private_pem, puzzle_days), indent=1).encode())
        probe = seal("probe", staging / "public.pem")
        if unseal(probe, private_pem) != "probe":
            shutil.rmtree(staging)
            raise SocialLockError("key self-check failed; nothing created")
        del private_pem
        opens = round_time(rnd) if rnd else unlock_ts
        meta = {"format": FORMAT, "name": self.name, "created": datetime.now().isoformat(timespec="seconds"),
                "method": method, "round": rnd, "unlock_at": datetime.fromtimestamp(opens).isoformat(timespec="seconds"),
                "chain": CHAIN, "genesis": GENESIS, "period": PERIOD}
        write_atomic(staging / "vault.json", json.dumps(meta, indent=1).encode())
        carried = {a: dict({k: v[k] for k in META_FIELDS if k in v and k != "stage"}, login=v.get("login", ""), site=v.get("site", ""),
                           entries=[])
                   for a, v in (accounts or {}).items()}
        write_atomic(staging / "accounts.json", json.dumps(carried, indent=1).encode())
        if rnd:
            try:
                tested()  # nothing is created unless drand answered and opened its test
            except Exception:
                shutil.rmtree(staging, ignore_errors=True)
                raise
        staging.rename(self.path)
        self.write_readme()
        return meta

    @property
    def method(self) -> str:
        return self.meta.get("method", "both")

    @property
    def puzzle_days(self) -> Optional[float]:
        p = self.path / "puzzle.json"
        return json.loads(p.read_text()).get("days") if p.exists() else None

    def puzzle_fraction(self) -> Optional[float]:
        """How much of the puzzle this Mac has solved (None if it isn't being solved)."""
        try:
            return puzzle_progress(json.loads((self.path / "puzzle.json").read_text()), self.progress_file)
        except (OSError, ValueError):
            return None

    def puzzle_timer(self) -> Optional[dict]:
        try:
            return puzzle_timer(json.loads((self.path / "puzzle.json").read_text()), self.progress_file, self.solving())
        except (OSError, ValueError):
            return None

    @property
    def solver_pid_file(self) -> Path:
        return self.path.with_name(self.path.name + "-solver.pid")

    def solving(self) -> bool:
        return solver_running(self.solver_pid_file)

    def solve(self, do: str = "start") -> None:
        """Starts (or resumes) the puzzle in the background, or pauses, stops or resets it (see halt_solver)."""
        if do != "start":
            halt_solver(do, json.loads((self.path / "puzzle.json").read_text()), self.progress_file, self.solver_pid_file)
        elif (self.puzzle_fraction() or 0) < 1:
            start_solver(["solve", "--vault", self.name], self.solver_pid_file)

    def siblings(self) -> List["Vault"]:
        """The other vaults next to this one (not the ones being replaced or made)."""
        out = []
        if self.path.parent.is_dir():
            for p in sorted(self.path.parent.iterdir()):
                if p.is_dir() and p.name != self.name and "." not in p.name and (p / "vault.json").exists():
                    out.append(Vault(p.name, p))
        return out

    def is_empty(self) -> bool:
        return not any(a.get("entries") for a in self.accounts.values())

    def remove_if_empty(self) -> None:
        """Deletes a vault that never held anything (e.g. an account's own date that was changed before use)."""
        if not self.exists:
            return
        # Empty means: the list says nothing is sealed AND there's no sealed file here or in any copy
        # (so a damaged list can never make it delete real passwords).
        has_files = any((d / "entries").is_dir() and any((d / "entries").glob("*.json"))
                        for d in [self.path] + copy_dirs(self.name))
        if not self.is_empty() or has_files:
            raise SocialLockError("Something is already sealed in that vault, so its date stays.")
        shutil.rmtree(self.path)
        for d in copy_dirs(self.name):
            shutil.rmtree(d, ignore_errors=True)

    # --- add
    def _next_entry_name(self, account: str) -> str:
        used = {e["file"] for a in self.accounts.values() for e in a.get("entries", [])}
        i = 1
        while f"{account}.{i}" in used or (self.path / "entries" / f"{account}.{i}.json").exists():
            i += 1
        return f"{account}.{i}"

    def _seal_secret_unlocked(self, account: str, secret: str, kind: str = "password",
                    login: Optional[str] = None, site: Optional[str] = None) -> str:
        """Seals `secret` under `account`, keeping earlier entries. Returns the entry id."""
        if not self.exists:
            raise SocialLockError("No vault yet. Create one first.")
        account = check_name(account)
        if not secret or len(secret) > 20000:
            raise SocialLockError("Nothing sealed: the secret is empty or too long.")
        entry_id = self._next_entry_name(account)
        entry = seal(WRAP(account, secret), self.path / "public.pem")
        write_atomic(self.path / "entries" / f"{entry_id}.json", json.dumps(entry).encode())
        accounts = self.accounts
        acc = accounts.setdefault(account, {"login": "", "site": "", "entries": []})
        if login is not None:
            acc["login"] = login
        if site is not None:
            acc["site"] = site
        acc["entries"].append({"file": entry_id, "kind": kind, "confirmed": False,
                               "sealed": datetime.now().isoformat(timespec="seconds")})
        self._save_accounts(accounts)
        return entry_id

    def _set_meta_unlocked(self, account: str, **fields) -> None:
        """Records non-secret facts about an account (no password involved): its login, whether it's a
        mailbox, which mailbox a social account uses. Adds the account to the list if it's new."""
        if not self.exists:
            raise SocialLockError("No vault yet. Create one first.")
        account = check_name(account)
        accounts = self.accounts
        acc = accounts.setdefault(account, {"login": "", "site": "", "entries": []})
        for k, v in fields.items():
            if k not in META_FIELDS + ("login", "site"):
                raise SocialLockError(f"Unknown account field: {k}")
            if k == "role" and v not in ("social", "mailbox"):
                raise SocialLockError("An account is either a social account or a mailbox.")
            if k in ("mailbox", "vault") and v:
                v = check_name(v)
            if k == "stage" and v and v not in STAGES:
                raise SocialLockError("Unknown mailbox stage.")
            v = str(v or "").strip()[:200]
            if v:
                acc[k] = v
            elif k in META_FIELDS:
                acc.pop(k, None)
            else:
                acc[k] = ""
        self._save_accounts(accounts)

    def _remove_account_unlocked(self, account: str) -> None:
        """Takes an account off the list, only while nothing is kept for it anywhere (sealed here, in its own
        vault, in the previous vault, or saved plainly)."""
        accounts = self.accounts
        if account not in accounts:
            return
        a = accounts[account]
        own = Vault(a["vault"], self.path.parent / a["vault"]) if a.get("vault") else None
        if (a.get("entries") or a.get("plain") or (own and (own.exists or own.previous.path.exists()))
                or self.previous.accounts.get(account, {}).get("entries")):
            raise SocialLockError("A password is kept for this account, so it stays on the list.")
        del accounts[account]
        for a in accounts.values():  # social accounts that used this mailbox
            if a.get("mailbox") == account:
                a.pop("mailbox", None)
        self._save_accounts(accounts)

    def seal_secret(self, *args, **kwargs):
        with self.locked():
            return self._seal_secret_unlocked(*args, **kwargs)

    def set_meta(self, *args, **kwargs):
        with self.locked():
            return self._set_meta_unlocked(*args, **kwargs)

    def remove_account(self, *args, **kwargs):
        with self.locked():
            return self._remove_account_unlocked(*args, **kwargs)

    def confirm(self, *args, **kwargs):
        with self.locked():
            return self._confirm_unlocked(*args, **kwargs)

    def new_password(self, account: str, login: Optional[str] = None, site: Optional[str] = None,
                     length: int = 24) -> tuple:
        """Generates a password and seals it BEFORE anyone uses it. Returns (entry id, password)."""
        pw = new_password(length)
        return self.seal_secret(account, pw, "password", login, site), pw

    def _confirm_unlocked(self, entry_id: str, ok: bool = True) -> None:
        accounts = self.accounts
        for acc in accounts.values():
            for e in acc.get("entries", []):
                if e["file"] == entry_id:
                    e["confirmed"] = ok
        self._save_accounts(accounts)

    # --- open
    def private_key(self, use_puzzle: bool = False,
                    report: Optional[Callable[[float, float, float], None]] = None) -> bytes:
        if not (self.path / "key.tle").exists():
            use_puzzle = True  # puzzle-only vault
            done = self.puzzle_fraction() or 0.0
            if done < 1 and report is None:
                raise PuzzleNotSolved(done)
        if use_puzzle:
            if not (self.path / "puzzle.json").exists():
                raise SocialLockError("This vault has no puzzle; it opens on its date only.")
            puzzle = json.loads((self.path / "puzzle.json").read_text())
            key = solve_puzzle(puzzle, self.progress_file, report or (lambda *a: None))
        else:
            if time.time() < self.unlock_ts():
                raise TooEarly(self.unlock_ts())
            try:
                key = tunlock((self.path / "key.tle").read_bytes())
            except SocialLockError as e:
                if str(e) == "too early":
                    raise TooEarly(self.unlock_ts())
                raise
        if public_of(key) != (self.path / "public.pem").read_bytes():
            raise SocialLockError("The unlocked key doesn't match this vault.")
        return key

    def open(self, use_puzzle: bool = False, report=None, key: Optional[bytes] = None) -> Dict[str, dict]:
        """{account: {login, site, secrets: [{id, kind, confirmed, sealed, value}] newest first}}."""
        key = key or self.private_key(use_puzzle, report)
        out = {}
        listed = set()
        for name, acc in self.accounts.items():
            items = []
            for e in reversed(acc.get("entries", [])):
                listed.add(e["file"])
                entry = json.loads((self.path / "entries" / f"{e['file']}.json").read_text())
                items.append(dict(e, id=e["file"], value=UNWRAP(name, unseal(entry, key))))
            out[name] = {"login": acc.get("login", ""), "site": acc.get("site", ""), "secrets": items}
        # Sealed files the list doesn't mention (e.g. after two programs wrote at once): never hide them.
        for f in sorted((self.path / "entries").glob("*.json")) if (self.path / "entries").is_dir() else []:
            if f.stem in listed:
                continue
            name = f.stem.rsplit(".", 1)[0]
            try:
                value = UNWRAP(name, unseal(json.loads(f.read_text()), key))
            except Exception:
                continue
            acc = out.setdefault(name, {"login": "", "site": "", "secrets": []})
            acc["secrets"].append({"id": f.stem, "kind": "password", "confirmed": None, "value": value, "unlisted": True})
        if (self.path / "key.tle").exists():  # a puzzle-only vault keeps its solved puzzle, so it stays open
            self.progress_file.unlink(missing_ok=True)
        return out

    def current_password(self, account: str) -> Optional[str]:
        """Latest password of `account` in this (already openable) vault, or None."""
        acc = self.accounts.get(account)
        if not acc or not any(e["kind"] == "password" for e in acc.get("entries", [])):
            return None
        key = self.private_key()
        for e in reversed(acc["entries"]):
            if e["kind"] == "password":
                entry = json.loads((self.path / "entries" / f"{e['file']}.json").read_text())
                return UNWRAP(account, unseal(entry, key))
        return None

    # --- re-lock
    def relock(self, unlock_ts: Optional[float], puzzle_days: Optional[float] = None,
               method: Optional[str] = None, key: Optional[bytes] = None) -> dict:
        """After the date: keeps this vault as `.previous` (still openable, for the current passwords),
        and makes a new empty vault with the same account list. Add each account again to rotate it."""
        if public_of(key or self.private_key()) != (self.path / "public.pem").read_bytes():  # having the key proves the date has passed (or the puzzle is solved)
            raise SocialLockError("The unlocked key doesn't match this vault.")
        method = method or self.method
        prev = self.previous
        if prev.path.exists():  # an even older one: kept as an archive (with its own copies), never deleted
            self.archive_previous()
        accounts = self.accounts
        self.path.rename(prev.path)
        if self.progress_file.exists():  # a solved puzzle goes with the old vault, so it still opens
            self.progress_file.rename(prev.progress_file)
        prev.mirror()  # the current passwords get their own copies, before anything else changes
        try:
            meta = self.create(unlock_ts, puzzle_days, accounts, method)
        except Exception:
            if not self.path.exists():
                prev.path.rename(self.path)
                if prev.progress_file.exists():
                    prev.progress_file.rename(self.progress_file)
            raise
        return meta

    def archive_previous(self) -> Optional[Path]:
        """Moves the previous vault (and its solved puzzle) to <store>/archive/<name>-archived-<time>, and copies
        it to the copy folders under that name. Nothing is ever deleted."""
        prev = self.previous
        if not prev.path.exists():
            return None
        name = f"{self.name}-archived-{datetime.now():%Y%m%d-%H%M%S}"
        dest = STORE / "archive" / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(prev.path), str(dest))
        if prev.progress_file.exists():
            shutil.move(str(prev.progress_file), str(dest.with_name(name + "-puzzle-progress.json")))
        Vault(name, dest).mirror()
        return dest

    def archive_self(self) -> Optional[Path]:
        """Start over: moves this vault to <store>/archive/<name>-archived-<time> (with its own copies), and renames
        its copy folders to "... (older <time>)". Nothing is deleted; everything still opens on its date."""
        if not self.exists:
            return None
        name = f"{self.name}-archived-{datetime.now():%Y%m%d-%H%M%S}"
        dest = STORE / "archive" / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(self.path), str(dest))
        if self.progress_file.exists():
            shutil.move(str(self.progress_file), str(dest.with_name(name + "-puzzle-progress.json")))
        Vault(name, dest).mirror()
        for d in copy_dirs(self.name):
            if d.exists():
                try:
                    set_aside(d)
                except OSError:
                    pass
        return dest

    def forget_previous(self) -> None:
        """Kept for the command line: archives the previous vault (never deletes)."""
        self.archive_previous()

    def finish_relock_if_done(self) -> bool:
        """True once every carried-over account has a confirmed new password. The previous vault is kept
        anyway (never deleted automatically): a wrong "yes, it worked" must not cost the old password."""
        if not self.previous.path.exists() or self.pending_relock():
            return False
        return all(e.get("confirmed") for a in self.accounts.values() for e in a.get("entries", [])[-1:])

    def pending_relock(self) -> List[str]:
        """Accounts carried over from the previous vault that have no new password yet."""
        if not self.previous.path.exists():
            return []
        prev = self.previous.accounts
        return [a for a, v in self.accounts.items()
                if a in prev and prev[a].get("entries")
                and not any(e.get("confirmed") and e["kind"] == "password" for e in v.get("entries", []))]

    # --- copies
    def write_readme(self) -> None:
        m = self.meta
        text = README.format(name=self.name, unlock=fmt_time(self.unlock_ts()), round=m.get("round") or "none",
                             days=self.puzzle_days or "none", method=self.method)
        write_atomic(self.path / "README.txt", text.encode())
        for f in ("core.py", "clipboard.py", "plain.py", "cli.py", "ui.py", "__init__.py", "__main__.py"):
            src = Path(__file__).with_name(f)
            if src.exists():
                write_atomic(self.path / "tool" / "sociallock" / f, src.read_bytes())
        try:  # drand's tle tool too, so a copy opens on any Mac without installing anything
            tle = Path(tle_path())
            dest = self.path / "tool" / "bin" / "tle"
            if not dest.exists() or digest(dest) != digest(tle):
                copy_atomic(tle, dest)
                dest.chmod(0o755)
        except (SocialLockError, OSError):
            pass

    def mirror(self, fetch: bool = True) -> List[Path]:
        """Copies the vault to every copy folder (only changed files). It never deletes anything in a copy,
        a copy made with a different key is moved aside (renamed "... (older <date>)") instead of overwritten,
        and a broken local account list is never copied. Returns the folders whose copy verified.
        Without `fetch`, a copy that's only in iCloud and not known here doesn't count and is left alone."""
        try:
            json.loads((self.path / "accounts.json").read_text())
            json.loads((self.path / "vault.json").read_text())
        except (OSError, ValueError):
            return []  # something is wrong here: leave the copies alone
        ok = []
        want = {p.relative_to(self.path) for p in self.path.rglob("*")
                if p.is_file() and not p.name.endswith(".tmp") and "__pycache__" not in p.parts}
        mine = digest(self.path / "public.pem")
        for dest in copy_dirs(self.name):
            try:
                if not fetch and not all([is_known(dest / rel) for rel in want]):  # (a list: every one of them is noted)
                    continue
                theirs = dest / "public.pem"
                if theirs.exists() and digest(theirs, fetch) != mine:
                    set_aside(dest)
                for rel in want:
                    d = dest / rel
                    if not d.exists() or digest(d, fetch) != digest(self.path / rel):
                        if rel.parts[:2] == ("tool", "bin"):
                            copy_atomic(self.path / rel, d)
                        else:
                            write_atomic(d, (self.path / rel).read_bytes())
                if all(digest(dest / rel, fetch) == digest(self.path / rel) for rel in want):
                    ok.append(dest)
            except OSError:
                pass
        return ok

    def restore_from_copy(self) -> Optional[Path]:
        """If this vault is missing here but a copy exists (Documents or iCloud), copies it back. Never overwrites."""
        if self.exists:
            return None
        for src in copy_dirs(self.name):
            try:
                json.loads((src / "vault.json").read_text())
                json.loads((src / "accounts.json").read_text())
            except (OSError, ValueError):
                continue
            staging = self.path.with_name(self.path.name + ".restoring")
            shutil.rmtree(staging, ignore_errors=True)
            shutil.copytree(src, staging)
            staging.rename(self.path)
            return src
        return None

    def copies_state(self) -> List[dict]:
        out = []
        for d in copy_dirs(self.name):
            try:
                same = all((d / rel).exists() and digest(d / rel) == digest(self.path / rel)
                           for rel in (Path("vault.json"), Path("key.tle"), Path("puzzle.json"), Path("accounts.json"))
                           if (self.path / rel).exists())
                state = "up to date" if same else "MISSING or out of date"
            except Offloaded:
                state = "Coming from iCloud"
            except OSError as e:
                state = f"can't check ({e.strerror})"
            info = {"path": str(d), "state": state}
            if "Mobile Documents" in str(d):
                info["icloud"] = icloud_upload_state(d / "key.tle")
            out.append(info)
        return out

    def icloud_files(self) -> List[Path]:
        """The files whose upload copies_state asks about."""
        return [d / "key.tle" for d in copy_dirs(self.name) if "Mobile Documents" in str(d)]

    # --- status
    def status(self) -> dict:
        m = self.meta
        ts = self.unlock_ts()
        accs = {a: {"login": v.get("login", ""), "site": v.get("site", ""),
                    "passwords": sum(e["kind"] == "password" for e in v.get("entries", [])),
                    "other": sum(e["kind"] != "password" for e in v.get("entries", [])),
                    "confirmed": any(e.get("confirmed") for e in v.get("entries", [])),
                    "locked_at": next((e.get("sealed", "") for e in reversed(v.get("entries", []))
                                       if e.get("confirmed") and e["kind"] == "password"), ""),
                    **{k: v[k] for k in META_FIELDS if k in v}}
                for a, v in self.accounts.items()}
        prog = self.puzzle_fraction()
        try:
            created_ts = datetime.fromisoformat(m["created"]).timestamp()
        except (KeyError, ValueError):
            created_ts = None
        method = self.method
        is_open = (prog or 0) >= 1 if method == "puzzle" else time.time() >= ts
        return {"name": self.name, "path": str(self.path), "unlock_ts": ts, "created_ts": created_ts, "unlock_at": fmt_time(ts),
                "left": max(0.0, ts - time.time()), "open": is_open, "accounts": accs,
                "copies": self.copies_state(), "previous": self.previous.path.exists(),
                "pending_relock": self.pending_relock(), "puzzle_progress": prog,
                "puzzle_days": self.puzzle_days, "method": method, "solving": self.solving(), "timer": self.puzzle_timer()}


def icloud_uploaded(paths: List[Path]) -> int:
    """How many of these files macOS says have reached iCloud."""
    sure, ask = 0, []
    for p in paths:
        try:
            st = os.stat(p)
        except OSError:
            continue
        known = _memory().get(str(p))
        if is_offloaded(p, st) or (known and known[3] and known[:2] == [st.st_mtime_ns, st.st_size]):
            sure += 1
        else:
            ask.append((p, st))
    if not ask:
        return sure
    paths = [p for p, _ in ask]
    js = """
ObjC.import('Foundation');
function run(argv) {
  return String(argv.filter(p => { const r = Ref();
    $.NSURL.fileURLWithPath(p).getResourceValueForKeyError(r, 'NSURLUbiquitousItemIsUploadedKey', null);
    return r[0] && !r[0].isNil() && ObjC.unwrap(r[0]); }).length);
}"""
    try:
        r = subprocess.run(["osascript", "-l", "JavaScript", "-e", js, *map(str, paths)], capture_output=True, text=True, timeout=30)
        n = int(r.stdout.strip() or 0)
        if n == len(ask):  # all of them, so each one: no need to ask again until it changes
            for p, st in ask:
                known = _memory().get(str(p))
                if known and known[:2] == [st.st_mtime_ns, st.st_size]:
                    _remember(p, st, known[2], True)
        return sure + n
    except (OSError, ValueError, subprocess.SubprocessError):
        return sure


_uploads: Dict[str, tuple] = {}  # path -> (that version of the file, what macOS said, when)


def icloud_upload_state(path: Path) -> str:
    return icloud_upload_states([path])[0]


def icloud_upload_states(paths: List[Path]) -> List[str]:
    """Asking macOS starts a program (0.05 s), so it's asked about all of them at once, and the answer is kept: for good
    once this version of the file is uploaded, for a few seconds while it isn't."""
    out: Dict[Path, str] = {}
    ask: List[tuple] = []
    for path in paths:
        try:
            s = path.stat()
            version = (s.st_ino, s.st_mtime_ns, s.st_size)
        except OSError:
            out[path] = "unknown"
            continue
        before = _memory().get(str(path))
        known = _uploads.get(str(path))
        if is_offloaded(path, s) or (before and before[3] and before[:2] == [s.st_mtime_ns, s.st_size]):
            out[path] = "uploaded"
        elif known and known[0] == version and (known[1] == "uploaded" or time.monotonic() - known[2] < 10):
            out[path] = known[1]
        else:
            ask.append((path, s, version, before))
    if ask:
        for (path, s, version, before), state in zip(ask, _ask_icloud([str(a[0]) for a in ask])):
            out[path] = state
            _uploads[str(path)] = (version, state, time.monotonic())
            if state == "uploaded" and before and before[:2] == [s.st_mtime_ns, s.st_size]:
                _remember(path, s, before[2], True)
    return [out[p] for p in paths]


def _ask_icloud(paths: List[str]) -> List[str]:
    js = """
ObjC.import('Foundation');
function state(p) {
  const url = $.NSURL.fileURLWithPath(p);
  function get(k) { const r = Ref(); url.getResourceValueForKeyError(r, k, null); return r[0]; }
  const up = get('NSURLUbiquitousItemIsUploadedKey'), ing = get('NSURLUbiquitousItemIsUploadingKey');
  const err = get('NSURLUbiquitousItemUploadingErrorKey');
  if (err && !err.isNil()) return 'upload error: ' + ObjC.unwrap(err.localizedDescription);
  if (up && ObjC.unwrap(up)) return 'uploaded';
  if (ing && ObjC.unwrap(ing)) return 'uploading';
  return 'waiting to upload';
}
function run(argv) { return JSON.stringify(argv.map(state)); }"""
    try:
        r = subprocess.run(["osascript", "-l", "JavaScript", "-e", js, *paths], capture_output=True, text=True, timeout=15)
        states = json.loads(r.stdout)
        if len(states) == len(paths):
            return [str(x) for x in states]
    except (OSError, ValueError, TypeError, subprocess.SubprocessError):
        pass
    return ["unknown"] * len(paths)


README = """Askesis vault "{name}" - DO NOT DELETE THIS FOLDER (copies: Mac, ~/Documents, iCloud Drive)

Sealed with: {method} ("drand" = a date, "puzzle" = days of computing, "both" = a date plus a backup puzzle).
Opens: {unlock} (drand quicknet round {round}). Not before - nobody can open it earlier.

What's inside
  entries/*.json   passwords and other secrets, each encrypted to public.pem
  accounts.json    which account each entry belongs to, its login name and site (not secret)
  key.tle          the vault's private key, time-locked with drand (League of Entropy) to the date above
  puzzle.json      backup door if drand ever disappears: the same key behind a proof-of-work puzzle,
                   about {days} days of nonstop computing (always much longer than the detox)
  tool/            the program that made this vault

Open it (on or after the date):
  cd "<this folder>/tool" && python3 -m sociallock open --vault-dir ..
  (needs drand's `tle` tool in tool/bin/tle: go install github.com/drand/tlock/cmd/tle@v1.2.0)
If a value starts with "askesis-wrapped-v1:", it has a second lock: open it in Askesis, or save it to a file and run
"recovery tool/askesis-crypt" unwrap <passwords folder> <that file>   (in Askesis/Passwords; asks for your recovery key)
By hand: tle -d key.tle > key.pem  (or paste key.tle into https://timevault.drand.love), then for each entry:
  k = base64-decode(entry.k), RSA-OAEP decrypt with key.pem  -> a 64-char hex key
  echo <entry.c> | openssl enc -d -aes-256-cbc -pbkdf2 -iter 10000 -a -A -pass pass:<hex key>
"""
