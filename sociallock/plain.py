"""Passwords kept *without* sealing ("Seal it" off): encrypted, copy-only, never shown in the app.

Every place (this Mac, Documents, iCloud Drive, extra backup folders) holds the same files:
  askesis-key.json                    the vault key, wrapped by your paper recovery key (public, safe to copy)
  <account> <time> <id>.askesis       one password, AES-256-GCM. Never overwritten: a newer password is a new file,
                                      and the ones before it stay as older versions
The vault key itself reaches this process only while the app is unlocked (Touch ID), over its private pipe.
The encryption is Apple's CryptoKit, in the helper bin/askesis-crypt (sources: app/VaultCrypto.swift, app/Crypt).

Older versions of the app kept readable <account>.txt files. On the first unlock each one is encrypted, read back
and decrypted from every place, and only then removed.
Tests set SOCIALLOCK_SAVED_DIRS (folders separated by ":") to use throwaway folders.
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import shutil
import subprocess
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

from . import core
from .core import SocialLockError

FOLDER = "Passwords"
HEADER = "askesis-key.json"
README = "READ ME.txt"
KEY_FILES = re.compile(r"askesis-key( [0-9A-Fa-f]{8})?\.json")
TXT = re.compile(r"([a-z0-9][a-z0-9_-]{0,39})( older .+)?\.txt")
LOCKED = "Askesis is locked. Unlock it with Touch ID or your Mac's password first."

_key: Optional[str] = None      # base64, only while unlocked
_header: Optional[dict] = None  # the key file that belongs to it


# ----------------------------------------------------------------------------------- places and files
def places() -> List[Path]:
    if core.ENV("SOCIALLOCK_SAVED_DIRS") is not None:
        return ([Path(p) for p in core.ENV("SOCIALLOCK_SAVED_DIRS", "").split(os.pathsep) if p]
                + [b / core.ROOT / FOLDER for b in core.backup_folders()])
    return [core.STORE / "saved"] + [r / FOLDER for r in core.roots()]


def _names(folder: Path) -> List[str]:
    """File names in a place. Raises OSError when it's there but macOS won't let us look."""
    return sorted(os.listdir(folder)) if folder.exists() else []


def _txt_places() -> List[Path]:
    """Where readable files can be: every place, and the old folders in case they couldn't be moved."""
    return places() + ([] if core.ENV("SOCIALLOCK_SAVED_DIRS") is not None else core.old_saved())


def _no(x):
    raise ValueError("not allowed")


def _load(f: Path, fetch: bool = False, first: Optional[Path] = None) -> dict:
    """Strict: a damaged or hostile file raises ValueError here instead of upsetting something later. `fetch`: download it
    if it's only in iCloud and this Mac doesn't have the same file."""
    try:
        d = json.loads(core.read_copy(f, (first or places()[0]) / f.name, fetch).decode(), parse_constant=_no)
    except RecursionError:
        raise ValueError("nested too deeply")
    if not isinstance(d, dict):
        raise ValueError("not an object")
    return d


def _b64(x) -> bool:
    return isinstance(x, str) and re.fullmatch(r"[A-Za-z0-9+/]{16,}={0,2}", x) is not None and len(x) % 4 == 0


def _uuid(x) -> bool:
    return isinstance(x, str) and re.fullmatch(r"[0-9A-Fa-f-]{36}", x) is not None


def unreadable() -> List[str]:
    out = []
    bases = [] if core.ENV("SOCIALLOCK_SAVED_DIRS") is not None else [r.parent for r in core.roots()]
    for p in _txt_places() + bases:
        try:
            _names(p)
        except OSError:
            out.append(str(p))
    return out


def _write(folder: Path, name: str, data: bytes) -> bool:
    try:
        folder.mkdir(parents=True, exist_ok=True)
        os.chmod(folder, 0o700)
        core.write_atomic(folder / name, data)
        os.chmod(folder / name, 0o600)
        return (folder / name).read_bytes() == data
    except OSError:
        return False


# ----------------------------------------------------------------------------------- the helper
def crypt_path() -> Path:
    return Path(core.ENV("SOCIALLOCK_CRYPT") or core.TOOL_DIR / "bin/askesis-crypt")


def crypt(op: str, **body) -> dict:
    try:
        r = subprocess.run([str(crypt_path())], input=json.dumps(dict(body, op=op)).encode(), capture_output=True, timeout=60)
        out = json.loads(r.stdout)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        raise SocialLockError("Askesis's encryption helper didn't answer. Reinstall Askesis; your files are untouched.")
    if not out.get("ok"):
        raise SocialLockError(out.get("error") or "Encryption failed.")
    return out["data"]


def _aad(rec: dict) -> str:
    return "askesis-item-v1|{vault_id}|{id}|{account}|{created}".format(**rec)


def _need_key() -> str:
    if state() == "none":
        raise SocialLockError("Set up protection first, so the password can be saved encrypted.")
    if _key is None:
        raise SocialLockError(LOCKED)
    return _key


# ----------------------------------------------------------------------------------- key file
def _headers(fetch: bool = False, where: Optional[List[Path]] = None) -> List[Tuple[Path, dict]]:
    out = []
    for p in where or places():
        try:
            names = [n for n in _names(p) if KEY_FILES.fullmatch(n)]
        except OSError:
            continue
        for n in sorted(names, key=lambda n: (n != HEADER, n)):  # the main one first, then any set aside
            try:
                h = _load(p / n, fetch)
                r = h["recovery"]
                if (_uuid(h["vault_id"]) and type(h["rev"]) is int and 0 < h["rev"] < 10**9 and _b64(h["mac"])
                        and isinstance(r, dict) and _b64(r["salt"]) and _b64(r["wrapped"])):
                    out.append((p, h))
            except (OSError, ValueError, KeyError, TypeError):
                continue
    return out


def other_vaults() -> List[str]:
    """Key files of another setup (say, protection was set up on a new Mac before iCloud had caught up). Its
    passwords can be brought in with its own recovery key."""
    if _header is None:
        return []
    try:
        merged = set(json.loads((core.STORE / "merged-vaults.json").read_text()))
    except (OSError, ValueError, TypeError):
        merged = set()
    return sorted({h["vault_id"] for _, h in _headers()} - merged - {_header["vault_id"]})


def merge(key: str) -> dict:
    """Brings another setup's passwords into this one, as versions with their own dates. Its files stay."""
    mine = _need_key()
    found = [h for _, h in _headers(fetch=True) if h["vault_id"] != _header["vault_id"]]
    ids = {h["vault_id"] for h, good in zip(found, crypt("check", key=key, headers=found)["ok"]) if good}
    recs = [r for _, _, r in _scan(None, fetch=True) if r["vault_id"] in ids]
    if not ids:
        raise SocialLockError("That recovery key doesn't open the other passwords.")
    for i in ids:  # for passwords sealed under that setup, which open on their own dates
        _add_ring(i, key)
    good = _good()
    have = {(r["account"], pw) for r, pw in good.values()}
    for r, pw in zip(recs, _decrypt(recs, key)):
        if pw is not None and (r["account"], pw) not in have:
            if len(set(_add(r["account"], pw, r["created"])[1])) < min(2, len(places())):
                raise SocialLockError("Couldn't save them in two places. Nothing was removed; try again.")
            have.add((r["account"], pw))
    f = core.STORE / "merged-vaults.json"
    try:
        old = json.loads(f.read_text())
    except (OSError, ValueError):
        old = []
    core.write_atomic(f, json.dumps(sorted(set(old) | ids)).encode())
    assert mine == _key
    return {}


def header() -> Optional[dict]:
    """The key file to unlock with: this Mac's own first; the newest revision of it anywhere."""
    if _header:
        return _header
    found = [h for _, h in _headers()] or [h for _, h in _headers(fetch=True)]  # a new Mac: worth waiting for
    if not found:
        return None
    return max((h for h in found if h["vault_id"] == found[0]["vault_id"]), key=lambda h: h["rev"])


def headers() -> List[dict]:
    """Every distinct key file found, so a damaged or swapped one can't lock you out."""
    out: List[dict] = []
    for h in ([header()] if header() else []) + [h for _, h in _headers()]:
        if h not in out:
            out.append(h)
    return out


def own_header(vault: str) -> List[dict]:
    """The key file of `vault` in this Mac's own folder: enough to ask for Touch ID, without looking anywhere else."""
    return [h for _, h in _headers(where=places()[:1]) if h["vault_id"] == vault][:1]


def _any_items() -> bool:
    for p in places():
        try:
            if any(n.endswith(".askesis") for n in _names(p)):
                return True
        except OSError:
            continue
    return False


def state() -> str:
    if _key is not None:
        return "unlocked"
    return "locked" if header() or _any_items() else "none"


def _write_headers(fetch: bool = False) -> None:
    data = json.dumps(_header, indent=1, sort_keys=True).encode()
    for p in places():
        try:
            was = core.read_file(p / HEADER, fetch) if fetch else core.read_copy(p / HEADER, places()[0] / HEADER)
        except FileNotFoundError:
            was = None
        except OSError:
            continue
        if was == data:
            continue
        if was is not None:
            try:
                old = _load(p / HEADER)
            except (OSError, ValueError):
                old = {}
            if old.get("vault_id") != _header["vault_id"]:
                # another setup's key file, or a damaged one: kept next to ours, never the only copy overwritten
                aside = (f"askesis-key {old['vault_id'][:8]}.json" if _uuid(old.get("vault_id"))
                         else f"askesis-key damaged {secrets.token_hex(3)}.json")
                if not (p / aside).exists() and not _write(p, aside, was):
                    continue
        _write(p, HEADER, data)
        _write(p, README, HOW_TO.encode())
        tool = p / "recovery tool"
        for src in (crypt_path(), Path(__file__).with_name("app") / "VaultCrypto.swift", Path(__file__).with_name("app") / "Crypt/main.swift"):
            try:
                if _write(tool, src.name, src.read_bytes()) and src == crypt_path():
                    os.chmod(tool / src.name, 0o700)
            except OSError:
                pass


def setup(key: str, new_header: dict) -> dict:
    """First time: starts using this vault key. The app has already checked that the recovery key opens it."""
    global _key, _header
    if state() != "none":
        raise SocialLockError("Your passwords are already protected.")
    if unreadable():
        raise SocialLockError("Askesis can't look in " + unreadable()[0] + ". Allow it in System Settings, Privacy & Security, "
                              "Files & Folders, then try again.")
    if crypt("check", key=key, headers=[new_header])["ok"] != [True]:
        raise SocialLockError("That key file doesn't match.")
    _key, _header = key, new_header
    _write_headers(fetch=True)
    if sum(1 for _, h in _headers() if h == new_header) < min(2, len(places())):
        for p, h in _headers():
            if h == new_header:
                (p / HEADER).unlink()
        _key = _header = None
        raise SocialLockError("Couldn't save the key file in two places, so nothing was changed.")
    return finish()


def unlock(key: str) -> dict:
    """`key` came out of the Secure Enclave, or the recovery key. Checks it against the key files, then tidies up."""
    global _key, _header
    found = headers()
    mine = [h for h, good in zip(found, crypt("check", key=key, headers=found)["ok"]) if good]
    if not mine:
        raise SocialLockError("That key doesn't belong to these passwords.")
    _key, _header = key, max(mine, key=lambda h: h["rev"])
    _write_headers()
    return finish()


def new_recovery(new_header: dict) -> None:
    """Replaces the paper recovery key: the same vault key, wrapped anew. The old paper key stops working on
    every copy that's reachable now."""
    global _header
    key, old = _need_key(), _header
    if (crypt("check", key=key, headers=[new_header])["ok"] != [True] or new_header["vault_id"] != _header["vault_id"]
            or new_header["rev"] <= _header["rev"]):
        raise SocialLockError("That key file doesn't match.")
    _header = new_header
    _write_headers(fetch=True)
    missed = [p for p in places() if (p, new_header) not in _headers()]
    if missed:  # all or nothing: the old paper must never be the only one that opens a copy without you knowing
        _header = old
        _write_headers(fetch=True)
        raise SocialLockError(f"Couldn't update {missed[0]}, so your recovery key was not changed. Keep using the old one.")


# ----------------------------------------------------------------------------------- the second lock inside a seal
def wrap(account: str, secret: str) -> str:
    """Encrypts a secret with the vault key before it's sealed. Without protection set up it stays as it is."""
    if state() == "none":
        return secret
    key = _need_key()
    r = {"vault_id": _header["vault_id"], "id": secrets.token_hex(16), "account": account}
    aad = "askesis-sealed-v1|{vault_id}|{id}|{account}".format(**r)
    text = json.dumps({"password": secret})
    text += " " * (-len(text) % 256)
    r["data"] = crypt("seal", key=key, items=[{"aad": aad, "data": base64.b64encode(text.encode()).decode()}])["items"][0]
    out = core.WRAPPED + json.dumps(r)
    if not r["data"] or unwrap(account, out) != secret:  # never seal something that doesn't open again
        raise SocialLockError("Couldn't encrypt the password, so nothing was sealed.")
    return out


def unwrap(account: str, text: str) -> Optional[str]:
    """The secret, or None if it belongs to an earlier setup whose recovery key hasn't been added."""
    if not text.startswith(core.WRAPPED):
        return text  # sealed before protection was set up
    key = _need_key()
    try:
        r = json.loads(text[len(core.WRAPPED):])
        k = key if r["vault_id"] == _header["vault_id"] else _ring().get(r["vault_id"])
        if k is None or r["account"] != account:
            return None
        got = crypt("open", key=k, items=[{"aad": "askesis-sealed-v1|{vault_id}|{id}|{account}".format(**r), "data": r["data"]}])["items"][0]
        return json.loads(base64.b64decode(got))["password"] if got else None
    except (ValueError, KeyError, TypeError):
        return None


core.WRAP, core.UNWRAP = wrap, unwrap


def _ring_files() -> Dict[str, bytes]:
    out = {}
    for p in places():
        try:
            for n in _names(p):
                if re.fullmatch(r"askesis-ring [0-9a-f]{32}\.json", n):
                    r = _load(p / n)
                    if r.get("vault_id") == _header["vault_id"] and _uuid(r.get("for")) and _b64(r.get("data")):
                        out.setdefault(n, core.read_copy(p / n, places()[0] / n))
        except (OSError, ValueError):
            continue
    return out


def _ring() -> Dict[str, str]:
    """Keys of earlier setups that were added to this one, each encrypted with this vault's key: vault id -> key."""
    out = {}
    for data in _ring_files().values():
        r = json.loads(data)
        got = crypt("open", key=_need_key(), items=[{"aad": f"askesis-ring-v1|{r['vault_id']}|{r['for']}", "data": r["data"]}])["items"][0]
        if got:
            out[r["for"]] = base64.b64decode(got).decode()
    return out


def _add_ring(vault: str, key: str) -> None:
    if vault in _ring():
        return
    r = {"v": 1, "vault_id": _header["vault_id"], "for": vault}
    r["data"] = crypt("seal", key=_need_key(), items=[{"aad": f"askesis-ring-v1|{r['vault_id']}|{vault}",
                                                      "data": base64.b64encode(key.encode()).decode()}])["items"][0]
    name = f"askesis-ring {secrets.token_hex(16)}.json"
    if sum(_write(p, name, json.dumps(r).encode()) for p in places()) < min(2, len(places())) or _ring().get(vault) != key:
        raise SocialLockError("Couldn't save the earlier key in two places. Nothing was removed; try again.")


def _sync_ring() -> None:
    files = _ring_files()
    for p in places():
        for n, data in files.items():
            if not (p / n).exists():
                _write(p, n, data)


def lock() -> None:
    global _key, _header
    _key = _header = None


def finish() -> dict:
    """Tidying after a good key. A problem here never keeps you from your passwords; what's left shows in status."""
    out = {}
    for step in (_sync_ring, sync, migrate):
        try:
            out = step()
        except (SocialLockError, OSError, ValueError, KeyError, TypeError):
            pass
    return out if isinstance(out, dict) else {}


# ----------------------------------------------------------------------------------- encrypted versions
def _deleted_file() -> Path:
    return core.STORE / "deleted-saved.json"


def _deleted() -> set:
    try:
        return set(json.loads(_deleted_file().read_text()))
    except (OSError, ValueError, TypeError):
        return set()


def _scan(vault: Optional[str] = "", fetch: bool = False) -> List[Tuple[Path, str, dict]]:
    """(place, file name, record) of every encrypted file that belongs to this vault (None: to any vault)."""
    h = header()
    vault = h["vault_id"] if vault == "" and h else vault
    out, all_places = [], places()
    for p in all_places:
        try:
            names = _names(p)
        except OSError:
            continue
        for n in names:
            if not n.endswith(".askesis"):
                continue
            try:
                r = _load(p / n, fetch, all_places[0])
                if ((vault is None or r["vault_id"] == vault) and _uuid(r["vault_id"]) and core.NAME_RE.fullmatch(r["account"])
                        and type(r["created"]) is int and 0 <= r["created"] < 10**14
                        and re.fullmatch(r"[0-9a-f]{32}", r["id"]) and _b64(r["data"])):
                    out.append((p, n, r))
            except (OSError, ValueError, KeyError, TypeError):
                continue
    return out


def _decrypt(recs: List[dict], key: Optional[str] = None) -> List[Optional[str]]:
    if not recs:
        return []
    got = crypt("open", key=key or _need_key(), items=[{"aad": _aad(r), "data": r["data"]} for r in recs])["items"]
    out = []
    for g in got:
        try:
            pw = json.loads(base64.b64decode(g))["password"] if g else None
            out.append(pw if isinstance(pw, str) else None)
        except (ValueError, KeyError, TypeError):
            out.append(None)
    return out


def _good(found: Optional[List[Tuple[Path, str, dict]]] = None) -> Dict[str, Tuple[dict, str]]:
    """Every version that decrypts, from whichever place has an undamaged copy: id -> (record, password)."""
    recs = [r for _, _, r in (_scan() if found is None else found)]
    gone = _deleted()
    return {r["id"]: (r, pw) for r, pw in zip(recs, _decrypt(recs)) if pw is not None and r["id"] not in gone}


def _file(r: dict) -> str:
    return f"{r['account']} {time.strftime('%Y-%m-%d %H%M%S', time.localtime(r['created'] / 1000))} {r['id'][:8]}.askesis"


def _add(account: str, password: str, created: int) -> Tuple[str, List[Path]]:
    """Encrypts one version and writes it everywhere. Returns its id and the places whose copy decrypts again."""
    key = _need_key()
    rec = {"v": 1, "vault_id": _header["vault_id"], "id": secrets.token_hex(16), "account": core.check_name(account), "created": created}
    text = json.dumps({"password": password})
    text += " " * (-len(text) % 256)  # so the size says nothing about the password
    sealed = crypt("seal", key=key, items=[{"aad": _aad(rec), "data": base64.b64encode(text.encode()).decode()}])["items"][0]
    if not sealed:
        raise SocialLockError("Couldn't encrypt the password, so nothing was saved.")
    rec["data"] = sealed
    data = json.dumps(rec, indent=1).encode()
    for p in places():
        _write(p, _file(rec), data)
    back = [(p, r) for p, _, r in _scan() if r["id"] == rec["id"]]
    return rec["id"], [p for (p, _), pw in zip(back, _decrypt([r for _, r in back])) if pw == password]


def check() -> List[dict]:
    """For every place: how many of the saved passwords are there and really open, whether the key file is, how many
    readable files are left, and (iCloud Drive) how many of the files have finished uploading."""
    gone = _deleted()
    found = [(p, n, r) for p, n, r in _scan() if r["id"] not in gone]
    opens = _decrypt([r for _, _, r in found])
    total = len({r["id"] for (_, _, r), pw in zip(found, opens) if pw is not None})
    txt = _txt_files()
    out = []
    for p in places():
        mine = [(n, r["id"]) for (q, n, r), pw in zip(found, opens) if q == p and pw is not None]
        try:
            key = _load(p / HEADER).get("vault_id") == _header["vault_id"]
        except (OSError, ValueError):
            key = False
        info = {"path": str(p), "good": len({i for _, i in mine}), "total": total, "key": key,
                "readable": sum(q == p for q, *_ in txt),
                "waiting": sum(str(p) == os.path.dirname(f) for f in core.wanted)}
        if "Mobile Documents" in str(p):
            files = [p / n for n, _ in mine] + ([p / HEADER] if key else [])
            info["files"], info["uploaded"] = len(files), core.icloud_uploaded(files)
        out.append(info)
    return out


def save(account: str, password: str) -> List[Path]:
    """Saves a new version everywhere; the ones before it stay. Returns the places that verified."""
    account = core.check_name(account)
    _need_key()
    newest = max([r["created"] for _, _, r in _scan() if r["account"] == account] or [0])
    _, done = _add(account, password, max(int(time.time() * 1000), newest + 1))  # newest even if the clock went back
    if not done:
        raise SocialLockError("Couldn't save the password anywhere.")
    return done


def history(account: str) -> List[str]:
    """Every saved version, newest first."""
    if state() == "none":
        return _txt_history(account)
    out: List[str] = []
    for r, pw in sorted(_good().values(), key=lambda x: -x[0]["created"]):
        if r["account"] == core.check_name(account) and pw not in out:
            out.append(pw)
    return out + [x for x in _txt_history(account) if x not in out]


def read(account: str, index: int = 0) -> Optional[str]:
    """0 = the current password, 1 = the one before it, and so on."""
    h = history(account)
    return h[index] if 0 <= index < len(h) else None


def versions() -> Dict[str, int]:
    """How many encrypted versions each account has (known without unlocking). One look at the files for all of them."""
    gone, ids = _deleted(), {}
    for _, _, r in _scan():
        if r["id"] not in gone:
            ids.setdefault(r["account"], set()).add(r["id"])
    return {a: len(x) for a, x in ids.items()}


def count_older(account: str, kept: Optional[Dict[str, int]] = None) -> int:
    """How many versions there are besides the current one. `kept`: versions(), when asking about many accounts."""
    n = (versions() if kept is None else kept).get(account, 0)
    if n:
        return n - 1
    return max(0, len(_txt_history(account)) - 1)


def accounts() -> List[str]:
    """Accounts with at least one encrypted password."""
    return sorted(versions())


def delete(account: str, passwords: List[str]) -> bool:
    """Removes exactly these passwords everywhere, once they've been sealed. Anything else (one that arrived from
    another place meanwhile, or that doesn't decrypt) stays. Remembers which, so a backup drive that was unplugged
    at the time gets cleaned up instead of copied back. True if nothing is left for the account."""
    account = core.check_name(account)
    ids = {i for i, (r, pw) in _good().items() if r["account"] == account and pw in passwords} if state() != "none" else set()
    if _key:
        core.write_atomic(_sealed_file(), json.dumps(sorted(_sealed() | {_tag(account, x) for x in passwords})).encode())
    core.write_atomic(_deleted_file(), json.dumps(sorted(_deleted() | ids)).encode())
    core.flush_disks([core.STORE / "vaults"] + core.roots())  # the sealed copies first, then delete
    for p, n, r in _scan(fetch=True):  # a copy that's only in iCloud has to go too
        if r["id"] in ids:
            try:
                (p / n).unlink()
            except OSError:
                pass
    for p, n, a, _ in _txt_files():
        try:
            if a == account and (p / n).read_text() in passwords:
                _shred(p / n)
        except (OSError, ValueError):
            pass
    return not history(account)


def sync() -> int:
    """Puts every good version in every place: fills gaps, repairs damaged copies, removes what was sealed since.
    Never replaces a good file. Returns how many files were written."""
    listed = {}  # before the scan: a file that arrives in between counts as there, not as damaged
    for p in places():
        try:
            listed[p] = _names(p)
        except OSError:
            continue
    found = _scan()
    good, gone, n = _good(found), _deleted(), 0
    for p, names in listed.items():
        have = set()
        for q, name, r in found:
            if q != p:
                continue
            if r["id"] in gone:
                try:
                    (p / name).unlink()
                except OSError:
                    pass
            elif r["id"] in good and r == good[r["id"]][0]:
                have.add(r["id"])
        for i, (r, _) in good.items():
            if i not in have:
                name = _file(r)
                if name in names and core.is_offloaded(p / name):
                    continue  # it's in iCloud; it gets read in the background and looked at next time
                try:
                    if _load(p / name) == r:
                        continue  # it has just come from iCloud
                except (OSError, ValueError, KeyError, TypeError):
                    pass
                if name in names:  # the damaged one stays, out of the way
                    try:
                        os.replace(p / name, p / (name + ".damaged"))
                    except OSError:
                        pass
                n += _write(p, name, json.dumps(r, indent=1).encode())
    return n


# ----------------------------------------------------------------------------------- the old readable files
def _sealed_file() -> Path:
    return core.STORE / "saved-then-sealed.json"


def _sealed() -> set:
    try:
        d = json.loads(_sealed_file().read_text())
        return set(d) if isinstance(d, list) else set()
    except (OSError, ValueError, TypeError):
        return set()


def _tag(account: str, password: str) -> str:
    """Recognizes a password that was sealed, without storing it (keyed, so the list gives nothing away)."""
    k = hmac.new(base64.b64decode(_need_key()), b"askesis-sealed-v1", hashlib.sha256).digest()
    return hmac.new(k, f"{account}|{password}".encode(), hashlib.sha256).hexdigest()


def _txt_files() -> List[Tuple[Path, str, str, bool]]:
    """(place, file name, account, is an older version)"""
    out = []
    for p in _txt_places():
        try:
            names = _names(p)
        except OSError:
            continue
        for n in names:
            m = TXT.fullmatch(n)
            if m:
                out.append((p, n, m.group(1), bool(m.group(2))))
    return out


def _txt_history(account: str) -> List[str]:
    found = []
    for p, n, a, older in _txt_files():
        if a == account:
            try:
                found.append((older, -(p / n).stat().st_mtime, (p / n).read_text()))
            except (OSError, ValueError):
                continue
    out: List[str] = []
    for _, _, v in sorted(found):
        if v and v not in out:
            out.append(v)
    return out


def readable_left() -> int:
    """Readable password files still around, including anything in our folders we don't recognize."""
    n = 0
    for p in _txt_places():
        try:
            n += sum(1 for x in _names(p) if ".txt" in x and x != README)
        except OSError:
            continue
    return n


def _shred(f: Path) -> None:
    """Overwrites, then deletes. (On an SSD and in iCloud's own trash that's best effort; FileVault covers the disk.)"""
    try:
        size = f.stat().st_size
        with open(f, "r+b") as fh:
            fh.write(os.urandom(max(size, 1)))
            fh.flush()
            os.fsync(fh.fileno())
        f.unlink()
    except OSError:
        pass


def migrate() -> dict:
    """Encrypts the readable files, and removes each one only once its password decrypts from at least two places
    (or every place there is), this Mac's own folder included."""
    _need_key()
    sealed = _sealed()
    found: Dict[Tuple[str, str], dict] = {}
    for p, n, account, older in _txt_files():
        f = p / n
        try:
            t = f.stat().st_mtime
            v = f.read_text()
            if _tag(account, v) in sealed:
                _shred(f)  # this very password was sealed while this place was away
                continue
        except (OSError, ValueError):
            continue
        if not v:
            continue
        x = found.setdefault((account, v), {"t": t, "older": older, "files": []})
        x["t"], x["older"] = min(x["t"], t), x["older"] and older
        x["files"].append(f)
    if not found:  # nearly always: they were encrypted long ago
        return {"encrypted": 0, "readable_left": readable_left(), "unchecked": unreadable()}
    moved, done = 0, []
    good = _good()
    had = {r["account"] for r, _ in good.values()}  # (an unknown password on a returning drive becomes an older version)
    last: Dict[str, int] = {}
    for (account, v), x in sorted(found.items(), key=lambda i: (i[0][0], not i[1]["older"], i[1]["t"])):
        same = [i for i, (r, pw) in good.items() if r["account"] == account and pw == v]
        if same:
            recs = [(p, r) for p, _, r in _scan() if r["id"] == same[0]]
            ok = [p for (p, _), pw in zip(recs, _decrypt([r for _, r in recs])) if pw == v]
        else:
            created = int(x["t"] * 1000)
            if account not in had:  # oldest first, so the current one ends up newest
                created = max(created, last.get(account, 0) + 1)
            last[account] = created
            _, ok = _add(account, v, created)
        if places()[0] in ok and len(set(ok)) >= min(2, len(places())):
            done += x["files"]
            moved += 1
    if done:
        core.flush_disks(places())  # the encrypted copies are safely on disk first
        for f in done:
            _shred(f)
    return {"encrypted": moved, "readable_left": readable_left(), "unchecked": unreadable()}


HOW_TO = """Askesis: your saved passwords, encrypted. Keep this folder.

Each .askesis file is one password (AES-256-GCM). askesis-key.json is the key to all of them, locked with the
recovery key you wrote on paper. Nobody can read anything here without it, or without your Mac and your Touch ID.

Another askesis-key file with eight letters or digits in its name belongs to an earlier setup with its own recovery key.

On a new Mac: install Askesis with this folder in Documents or iCloud Drive, and enter your recovery key.

Without Askesis (any Apple silicon Mac, no internet needed), in Terminal:
  "recovery tool/askesis-crypt" recover .
It asks for the recovery key and prints the passwords. If macOS won't run it, build it from the sources next to it:
  swiftc "recovery tool/VaultCrypto.swift" "recovery tool/main.swift" -o /tmp/askesis-crypt

Sealed passwords (Askesis/Vaults) open on their date first; what comes out then needs this key too. See the README there.

The format, for anyone who has to do it by hand (all data is base64; "combined" = 12-byte nonce, ciphertext, 16-byte tag):
  recovery key -> 20 bytes: Crockford base 32, without the dashes
  k1 = HKDF-SHA256(recovery bytes, salt = recovery.salt, info "askesis-recovery-v1", 32 bytes)
  vault key = AES-256-GCM open(k1, recovery.wrapped, AAD "askesis-recovery-v1|<vault_id>")
  k2 = HKDF-SHA256(vault key, no salt, info "askesis-items-v1", 32 bytes)
  password = AES-256-GCM open(k2, data, AAD "askesis-item-v1|<vault_id>|<id>|<account>|<created>"), a small JSON text
  (inside a seal the AAD is "askesis-sealed-v1|<vault_id>|<id>|<account>")
"""
