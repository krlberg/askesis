"""App backend for SocialLock: the Askesis app talks to this over a private pipe (no network).

The app starts `social-lock bridge`, sends one JSON request per line on stdin
({"id": 1, "path": "status", "body": {}}) and reads one JSON reply per line on stdout
({"id": 1, "ok": true, "data": {...}} or {"id": 1, "ok": false, "error": "..."}).

Safety
  * No port, no web server: only the app that started this process can talk to it.
  * New passwords never go to the window: this process puts them on the clipboard itself (concealed,
    this Mac only) and clears it after `wait` seconds. They're kept in memory only between "seal" and
    "did the site accept it?". After the unlock date, the window can ask to show a value.
  * When the app quits (stdin closes), the clipboard is cleared if it holds a secret.
"""
from __future__ import annotations

import json
import queue
import os
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from datetime import datetime

from . import archive, clipboard, core, mac, others, phone, plain
from .core import SocialLockError, TooEarly, Vault


class State:
    def __init__(self, vault: Vault, wait: float):
        self.vault = vault  # the main vault; the backup vault and accounts' own vaults sit next to it
        self.vaults = {vault.name: vault}
        backup = core.MAIN_OF.get(vault.name)
        if backup:
            self.vaults[backup] = Vault(backup, vault.path.parent / backup)
        self.wait = wait
        self.lock = threading.RLock()
        self.pending: dict = {}  # "vault/entry_id" -> {"pw", "current", "account"}
        self.opened: dict = {}  # "vault/account/entry_id" -> value (after the date)
        self.clip_timer = None
        self.clip_count = ""
        self.clip_until = 0.0

    # --- clipboard with auto-clear
    def copy(self, text: str) -> float:
        with self.lock:
            self.clip_count = clipboard.copy_secret(text)
            if self.clip_timer:
                self.clip_timer.cancel()
            self.clip_timer = threading.Timer(self.wait, self.clear)
            self.clip_timer.daemon = True
            self.clip_timer.start()
            self.clip_until = time.time() + self.wait
            return self.clip_until

    def clear(self) -> None:
        with self.lock:
            if self.clip_timer:
                self.clip_timer.cancel()
                self.clip_timer = None
            if self.clip_until:
                clipboard.clear(self.clip_count)  # never something you copied yourself since
            self.clip_until = 0.0


def parse_until(body: dict) -> float:
    if body.get("days") not in (None, ""):
        return time.time() + float(body["days"]) * 86400
    raw = str(body.get("until") or "").strip()
    for fmt in ("%Y-%m-%dT%H:%M", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
        try:
            dt = datetime.strptime(raw, fmt)
            return (dt.replace(hour=9) if fmt == "%Y-%m-%d" else dt).timestamp()
        except ValueError:
            pass
    raise SocialLockError("Pick a date and time.")


def vault_status(v: Vault) -> dict:
    if not v.exists:
        return {"exists": False, "name": v.name}
    s = v.status()
    s["exists"] = True
    return s


def list_vault(st: State, account: str) -> Vault:
    """The vault whose account list holds this account's facts (Tuta: the backup vault)."""
    b = st.vaults.get("backup")
    if account == "tuta" and b is not None and b.exists and "tuta" in b.accounts:
        return b  # older setups kept Tuta in the backup vault
    return st.vault


def make_own_vault(st: State, account: str, body: dict) -> Vault:
    """A vault just for this account, sealed by date (drand), puzzle, or both."""
    main = st.vault
    method = body.get("method") or "both"
    if method not in core.METHODS:
        raise SocialLockError("Pick how to seal it: date, puzzle, or both.")
    if method == "drand":  # a date always comes with a backup puzzle now
        method = "both"
    puzzle_days = float(body["puzzle_days"]) if body.get("puzzle_days") not in (None, "") else None
    ts = time.time() + (puzzle_days or 0) * 86400 if method == "puzzle" else parse_until(body)
    own = get_vault(st, core.OWN_PREFIX + account)
    if own.exists:
        if own.method == method and abs(own.unlock_ts() - ts) < 90 and (method == "drand" or own.puzzle_days == puzzle_days):
            return own
        own.remove_if_empty()
    prev = main.accounts[account].get("vault")
    main.set_meta(account, vault=own.name)
    try:
        own.create(None if method == "puzzle" else ts, puzzle_days, method=method,
                   accounts={account: {k: v_ for k, v_ in main.accounts[account].items() if k in ("login", "site")}})
    except Exception:
        main.set_meta(account, vault=prev or "")
        raise
    main.mirror()
    return own


def get_vault(st: State, name: str) -> Vault:
    """The main vault, the backup vault, or an account's own vault (own-<account>)."""
    if name not in st.vaults:
        if not name.startswith(core.OWN_PREFIX) or not core.NAME_RE.fullmatch(name):
            raise SocialLockError("Unknown vault.")
        st.vaults[name] = Vault(name, st.vault.path.parent / name)
    return st.vaults[name]


def own_vaults(st: State) -> list:
    base = st.vault.path.parent
    if not base.is_dir():
        return []
    return [get_vault(st, p.name) for p in sorted(base.iterdir())
            if p.is_dir() and p.name.startswith(core.OWN_PREFIX) and "." not in p.name and "-archived-" not in p.name
            and (p / "vault.json").exists()]


def vault_of(st: State, account: str) -> str:
    """Where an account's passwords are sealed: its own vault if it has one, else the main vault."""
    own = st.vault.accounts.get(account, {}).get("vault", "")
    return own if own and get_vault(st, own).exists else st.vault.name


def mailbox_of(st: State, account: str) -> str:
    accs = st.vault.accounts
    m = accs.get(account, {}).get("mailbox")
    boxes = [a for a, v in accs.items() if v.get("role") == "mailbox"] or ["proton"]
    return m if m in boxes else sorted(boxes, key=lambda b: (b != "proton", b))[0]


def status(st: State) -> dict:
    v = st.vault
    out = {"exists": v.exists, "now": time.time(), "clip_until": st.clip_until if st.clip_until > time.time() else 0,
           "copies_expected": [str(p) for p in core.copy_dirs(v.name)], "opened": bool(st.opened)}
    others = [x for name, x in st.vaults.items() if x is not v and not name.startswith(core.OWN_PREFIX)]
    owns = own_vaults(st)
    files = [f for x in [v, *others, *owns] if x.exists for f in x.icloud_files()]
    if files:  # all at once: one after the other they would hold up the window
        with ThreadPoolExecutor(4) as pool:
            list(pool.map(core.icloud_upload_state, files))
    own_status = {x.name: vault_status(x) for x in others + owns}
    if v.exists:
        s = v.status()
        # Accounts with their own date: their passwords live in their own vault.
        for own in owns:
            os_ = own_status[own.name]
            for a, info in os_["accounts"].items():
                if a in s["accounts"] and s["accounts"][a].get("vault") == own.name:
                    meta = {k: s["accounts"][a][k] for k in core.META_FIELDS if k in s["accounts"][a]}
                    s["accounts"][a] = dict(info, **meta, login=s["accounts"][a]["login"] or info["login"],
                                            site=s["accounts"][a]["site"] or info["site"],
                                            unlock_ts=os_["unlock_ts"], unlock_at=os_["unlock_at"],
                                            method=os_["method"], puzzle_progress=os_["puzzle_progress"],
                                            is_open=os_["open"], solving=os_["solving"], timer=os_["timer"],
                                            puzzle_days=os_["puzzle_days"])
        kept = plain.versions()
        for a, info in s["accounts"].items():
            info["note"] = a + NOTE in kept
            if info.get("plain"):
                info["plain_older"] = plain.count_older(a, kept)
        out.update(s)
        out["has_previous_for"] = list(v.previous.accounts) if v.previous.path.exists() else []
    out["protection"] = {"state": plain.state(), "readable_left": plain.readable_left(), "unchecked": plain.unreadable(),
                         "other_vaults": len(plain.other_vaults()),
                         "places": [str(p) for p in plain.places()]}
    out["vaults"] = own_status
    return out


# ----------------------------------------------------------------------------------- API
NEEDS_UNLOCK = {"copy", "open", "reveal", "seal", "save", "seal-saved", "reseal", "paste", "save-note", "check-passwords"}
NOTE = "_recovery"  # an account's recovery phrase or backup codes, kept like a password under <account>_recovery


def sealed_in(st: State, account: str):
    """The still-locked vault this account's password is sealed in, or None."""
    if list_vault(st, account).accounts.get(account, {}).get("plain"):
        return None
    v = list_vault(st, account) if account == "tuta" else get_vault(st, vault_of(st, account))
    if not v.exists:
        return None
    s = v.status()
    return v if not s["open"] and s["accounts"].get(account, {}).get("passwords") else None


def seal_note(st: State, v: Vault, account: str) -> None:
    """A recovery phrase can reset the password, so once the password is sealed it's sealed too, in the same vault."""
    if plain.state() != "unlocked":
        return  # the next unlock does it (relist)
    texts = plain.history(account + NOTE)
    for t in reversed(texts):
        v.seal_secret(account, t, kind="recovery")
    if texts and v.mirror():
        plain.delete(account + NOTE, texts)


def relist(st: State) -> None:
    """An encrypted password always has a row in the app, also after Start Over or on a new Mac."""
    if plain.state() != "unlocked" or not st.vault.exists:
        return
    for a in plain.accounts():
        if a.endswith(NOTE):
            a = a[:-len(NOTE)]
            if a not in list_vault(st, a).accounts:
                list_vault(st, a).set_meta(a)
                list_vault(st, a).mirror()
            v = sealed_in(st, a)
            if v:
                seal_note(st, v, a)
            continue
        if not list_vault(st, a).accounts.get(a, {}).get("plain"):
            list_vault(st, a).set_meta(a, plain="unconfirmed")  # we can't know if the site took it
            list_vault(st, a).mirror()


def device_file() -> Path:
    return core.STORE / "device-key.json"


# What makes a lock with a puzzle: afterwards the archive gets a copy of it.
LOCKING = {"init", "relock", "own-date", "seal-saved", "reseal", "mac-lock", "phone-confirm"}


def api(st: State, path: str, body: dict):
    if path == "archive":  # the folder with every puzzle, for the Finder
        keep_puzzles(st)
        return {"path": str(archive.folder())}
    out = answer(st, path, body)
    if path in LOCKING:
        keep_puzzles(st)
    return out


def keep_puzzles(st: State) -> None:
    try:
        archive.update(st.vault.path.parent, st.vault.accounts)
    except Exception:
        pass  # the lock is on and has its own copies; the archive catches up next time


def answer(st: State, path: str, body: dict):
    vname = body.get("vault") or st.vault.name
    v = get_vault(st, vname)
    key = f"{vname}/{body.get('entry_id', '')}"
    if path == "key-files":  # what the app needs to unlock: the public key file(s), and this Mac's wrapped key
        try:
            device = json.loads(device_file().read_text())
        except (OSError, ValueError):
            device = None
        if isinstance(device, dict) and not body.get("all"):  # the everyday case: this Mac has all it takes
            own = plain.own_header(str(device.get("vault_id")))
            if own:
                return {"state": "locked", "headers": own, "device": device}
        return {"state": plain.state(), "headers": plain.headers(), "device": device}
    if path == "device-key":  # this Mac's wrapped key; only its Secure Enclave can use it
        core.write_atomic(device_file(), json.dumps(body["device"]).encode())
        os.chmod(device_file(), 0o600)
        return {"ok": True}
    if path == "protect":
        plain.setup(body["key"], body["header"])
        relist(st)
        return status(st)
    if path == "unlock":
        plain.unlock(body["key"])
        relist(st)
        return status(st)
    if path == "merge":  # another setup's passwords, with that setup's key
        plain.merge(body["key"])
        relist(st)
        return status(st)
    if path == "new-recovery":
        plain.new_recovery(body["header"])
        return status(st)
    if path == "lock":  # forget the key and everything opened; sealed passwords being set up right now stay
        plain.lock()
        with st.lock:
            st.opened.clear()
            for k in [k for k in st.pending if "/plain:" in k]:
                del st.pending[k]
        return status(st)
    if path == "mac":
        return mac.status()
    if path == "mac-save":
        return mac.save_profile(body.get("profile") or {})
    if path == "mac-delete":
        return mac.delete_profile(str(body.get("id")))
    if path == "mac-lock":
        return mac.lock(str(body.get("id")), float(body.get("seconds") or 0), body.get("until"), str(body.get("method") or "timer"), body.get("puzzle"),
                        body.get("add") is True)
    if path == "mac-solve":
        return mac.solve(str(body.get("id")), str(body.get("do") or "start"))
    if path == "other-solve":  # the puzzle of a lock another tool holds; from the Mac tab, or a device's
        others.solve(str(body.get("id")), str(body.get("do") or "start"))
        return phone.status(str(body["device"])) if body.get("device") else mac.status()
    if path == "mac-open":
        return mac.open_due()
    device = str(body.get("device") or "iphone")
    if path == "phone":
        return phone.status(device)
    if path == "phone-ready":
        phone.set_ready(body.get("on") is True, device)
        return phone.status(device)
    if path == "phone-make":
        return phone.make([str(a) for a in body.get("apps") or []], str(body.get("sites") or ""), float(body["seconds"]),
                          body.get("no_new_apps") is True,
                          [m for m in body.get("more") or [] if isinstance(m, dict)], device)
    if path == "phone-confirm":
        return phone.confirm(str(body.get("id")))
    if path == "phone-discard":
        return phone.discard(str(body.get("id")))
    if path == "phone-password":
        return {"password": phone.removal_password(str(body.get("id")))}
    if path in NEEDS_UNLOCK and plain.state() == "locked":
        raise SocialLockError(plain.LOCKED)
    if path == "status":
        return status(st)
    if path == "init":
        ts = parse_until(body)
        v.create(ts)
        st.opened.clear()
        relist(st)
        verified = len(v.mirror())
        return dict(status(st), verified=verified)
    if path == "seal":
        account = core.check_name(body.get("account", ""))
        login = (body.get("login") or "").strip() or None
        site = (body.get("site") or "").strip() or None
        current = None
        if v.previous.path.exists() and account in v.previous.accounts:
            current = v.previous.current_password(account)
        elif list_vault(st, account).accounts.get(account, {}).get("plain"):
            current = plain.read(account)  # it was saved (not sealed) before
        entry_id, pw = v.new_password(account, login, site)
        copies = v.mirror()
        with st.lock:
            st.pending[f"{vname}/{entry_id}"] = {"pw": pw, "current": current, "account": account}
        return {"entry_id": entry_id, "has_current": current is not None, "copies": len(copies),
                "copies_expected": len(core.copy_dirs(v.name)),
                "saved": [str(p) for p in copies], "expected": [str(p) for p in core.copy_dirs(v.name)]}
    if path == "copy":
        what = body.get("what")
        if what in ("new", "current"):
            p = st.pending.get(key)
            if not p and body.get("entry_id", "").startswith("plain:"):  # locked in between: it's saved, read it back
                old = plain.history(body["entry_id"].split(":", 1)[1])
                p = {"pw": old[0], "current": old[1] if len(old) > 1 else None} if old else None
            if not p:
                raise SocialLockError("That password is no longer in memory. Start this account again.")
            text = p["pw"] if what == "new" else p["current"]
            if not text:
                raise SocialLockError("There's no current password stored for this account.")
        elif what == "saved":
            text = plain.read(core.check_name(body.get("account", "")), int(body.get("index") or 0))
            if not text:
                raise SocialLockError("There's no saved password for it.")
        elif what == "note":
            text = plain.read(core.check_name(body.get("account", "")) + NOTE)
            if not text:
                raise SocialLockError("There's no recovery phrase saved for it.")
        elif what == "secret":
            if body.get("id", "") in st.opened and st.opened[body["id"]] is None:
                raise SocialLockError("It was sealed under an earlier setup. Add that recovery key first: Backups, Details, "
                                      "Add Passwords From Another Setup. Then lock and unlock Askesis.")
            text = st.opened.get(body.get("id", ""))
            if text is None:
                raise SocialLockError("Open the vault first.")
        else:
            raise SocialLockError("Nothing to copy.")
        return {"clip_until": st.copy(text)}
    if path == "clear":
        st.clear()
        return {"ok": True}
    if path == "confirm":
        entry_id = body.get("entry_id", "")
        ok = bool(body.get("ok"))
        st.clear()
        if entry_id.startswith("plain:"):
            account = entry_id.split(":", 1)[1]
            list_vault(st, account).set_meta(account, plain="saved" if ok else "unconfirmed")
            list_vault(st, account).mirror()
            with st.lock:
                st.pending.pop(f"{list_vault(st, account).name}/{entry_id}", None)
            return {"ok": ok, "relock_done": False, **status(st)}
        v.confirm(entry_id, ok)
        with st.lock:
            p = st.pending.pop(key, None)
        if ok and p:  # a sealed password replaces one that was only saved plainly
            lv = list_vault(st, p["account"])
            if lv.accounts.get(p["account"], {}).get("plain"):
                if plain.delete(p["account"], plain.history(p["account"])):
                    lv.set_meta(p["account"], plain="")
                lv.mirror()
            seal_note(st, v, p["account"])
        relock_done = v.finish_relock_if_done()
        v.mirror()
        return {"ok": ok, "relock_done": relock_done, **status(st)}
    if path == "discard":  # wizard closed before confirming: the sealed password stays (it may have been set)
        with st.lock:
            st.pending.pop(key, None)
            eid = body.get("entry_id", "")
            if eid.startswith("plain:"):
                st.pending.pop(f"{list_vault(st, eid.split(':', 1)[1]).name}/{eid}", None)
        st.clear()
        return {"ok": True}
    if path == "check-passwords":  # opens every copy in every place, and asks macOS what has reached iCloud
        found = plain.check()
        # Counts only, no names: so a problem can be looked into without access to iCloud Drive.
        core.write_atomic(core.STORE / "last-check.json", json.dumps({"checked": time.time(), "places": found}, indent=1).encode())
        return {"places": found}
    if path == "save-note":  # a recovery phrase or backup codes: encrypted, copy it any time the app is unlocked
        account = core.check_name(body.get("account", ""))
        text = clipboard.read_text().strip()
        if not text:
            raise SocialLockError("The clipboard is empty. Copy the text first.")
        if len(text) > 20000:
            raise SocialLockError("That's too long to be a recovery phrase. Copy only the words or codes.")
        if account not in list_vault(st, account).accounts:
            list_vault(st, account).set_meta(account)
            list_vault(st, account).mirror()
        where = plain.save(account + NOTE, text)
        if len(where) < min(2, len(plain.places())) or plain.read(account + NOTE) != text:
            raise SocialLockError("Couldn't save it in two places. Keep your original and try again.")
        v = sealed_in(st, account)
        if v:
            seal_note(st, v, account)
        clipboard.clear()
        return status(st)
    if path == "paste":
        text = clipboard.read_text().strip()
        if not text:
            raise SocialLockError("The clipboard is empty. Copy the text first.")
        entry_id = v.seal_secret(body.get("account", ""), text, kind=(body.get("label") or "text").strip()[:40])
        clipboard.clear()
        return {"entry_id": entry_id, "chars": len(text), "copies": len(v.mirror())}
    if path == "open":
        try:
            data = v.open()
        except TooEarly as e:
            raise SocialLockError(f"Not yet. Opens {core.fmt_time(e.unlock_ts)} "
                                  f"({core.fmt_left(e.unlock_ts - time.time())} left).")
        accounts = []
        with st.lock:
            for k in [k for k in st.opened if k.startswith(vname + "/")]:
                del st.opened[k]
            for name, info in data.items():
                items = []
                for i, s in enumerate(info["secrets"]):
                    sid = f"{vname}/{name}/{s['id']}"
                    st.opened[sid] = s["value"]
                    items.append({"id": sid, "kind": s["kind"], "confirmed": s.get("confirmed"),
                                  "newest": i == 0, "sealed": s.get("sealed")})
                accounts.append({"account": name, "login": info["login"], "site": info["site"], "secrets": items})
        return {"accounts": accounts}
    if path == "reveal":
        text = st.opened.get(body.get("id", ""))
        if text is None:
            raise SocialLockError("Open the vault first.")
        return {"value": text}
    if path == "relock":
        method = body.get("method") or v.method
        puzzle_days = float(body["puzzle_days"]) if body.get("puzzle_days") not in (None, "") else None
        ts = time.time() + (puzzle_days or 0) * 86400 if method == "puzzle" else parse_until(body)
        v.relock(None if method == "puzzle" else ts, puzzle_days, method)
        st.opened.clear()
        verified = len(v.mirror())
        return dict(status(st), verified=verified)
    if path == "account":  # non-secret facts: login, mailbox or social, which mailbox it uses
        fields = {k: body[k] for k in ("login", "site", "role", "mailbox", "provider", "label", "stage", "icon", "hidden") if k in body}
        v.set_meta(body.get("account", ""), **fields)
        v.mirror()  # the copies carry the account list too
        return status(st)
    if path == "own-date":  # seal this account in a vault of its own: by date, puzzle, or both
        account = core.check_name(body.get("account", ""))
        main = st.vault
        if account not in main.accounts:
            raise SocialLockError("Add the account first.")
        if main.accounts[account].get("entries"):
            raise SocialLockError(f"It's already sealed until {core.fmt_time(main.unlock_ts())}. It can get its own date "
                                  "when that opens (Lock Again).")
        own = make_own_vault(st, account, body)
        verified = len(own.mirror())
        return dict(status(st), verified=verified)
    if path == "save":  # a new password, encrypted but not sealed: copy it any time the app is unlocked
        account = core.check_name(body.get("account", ""))
        lv = list_vault(st, account)
        login = (body.get("login") or "").strip()
        current = plain.read(account) if lv.accounts.get(account, {}).get("plain") else None
        pw = core.new_password()
        where = plain.save(account, pw)
        fields = {"plain": "pending"}
        if login:
            fields["login"] = login
        lv.set_meta(account, **fields)
        lv.mirror()
        entry_id = "plain:" + account
        with st.lock:
            st.pending[f"{lv.name}/{entry_id}"] = {"pw": pw, "current": current, "account": account}
        return {"entry_id": entry_id, "has_current": current is not None, "copies": 0, "copies_expected": 0,
                "saved": [str(p) for p in where], "expected": [str(p) for p in plain.places()], "plain": True}
    if path == "seal-saved":  # seal a password that was saved plainly, then delete the plain copies
        account = core.check_name(body.get("account", ""))
        main = st.vault
        versions = plain.history(account)  # current first, then older ones
        if not versions:
            raise SocialLockError("There's no saved password for it.")
        confirmed = main.accounts.get(account, {}).get("plain") == "saved"
        own = make_own_vault(st, account, body)
        login = main.accounts[account].get("login") or None
        for older in reversed(versions[1:]):  # oldest first, so the current one ends up newest
            own.seal_secret(account, older, "password", login)
        entry_id = own.seal_secret(account, versions[0], "password", login)
        own.confirm(entry_id, confirmed)  # only "confirmed" if you said the site took it
        copies = own.mirror()
        if not copies:  # only delete the plain copies once a sealed copy exists outside this folder too
            raise SocialLockError("Sealed on this Mac, but no copy could be saved, so the plain copies were kept.")
        if plain.delete(account, versions):  # exactly what was sealed; anything that arrived meanwhile stays saved
            main.set_meta(account, plain="")
        seal_note(st, own, account)
        main.mirror()
        return dict(status(st), verified=len(copies))
    if path == "backup-folders":  # list, or add/remove an extra backup place; adding copies everything there
        folders = [str(p) for p in core.backup_folders()]
        try:
            saved = json.loads((core.STORE / "backup-folders.json").read_text())
        except (OSError, ValueError):
            saved = []
        if body.get("add"):
            f = Path(str(body["add"])).expanduser()
            if not f.is_dir():
                raise SocialLockError("That folder isn't there.")
            saved = list(set(saved + [str(f)]))
            core.set_backup_folders(saved)
            for x in list(st.vaults.values()) + own_vaults(st):
                if x.exists:
                    x.mirror()
            if plain.state() == "unlocked":  # saved (not sealed) passwords go there too, still encrypted
                plain.unlock(plain._key)
        if body.get("remove"):  # forgets the place; never deletes anything in it
            saved = [x for x in saved if x != str(body["remove"])]
            core.set_backup_folders(saved)
        return {"folders": saved, "connected": [str(p) for p in core.backup_folders()]}
    if path == "start-over":  # archive every vault (nothing deleted) and begin with an empty list
        if body.get("confirm") != "archive":
            raise SocialLockError("Not confirmed.")
        done = []
        for x in own_vaults(st) + [x for x in st.vaults.values() if x is not st.vault] + [st.vault]:
            if x.exists:
                x.archive_previous()
                if x.archive_self():
                    done.append(x.name)
        st.opened.clear()
        return dict(status(st), archived=done)
    if path == "solve":  # start (or resume) solving the puzzle in the background, or pause, stop or reset it
        v.solve(str(body.get("do") or "start"))
        return status(st)
    if path == "reseal":  # lock again with the SAME password (nothing changes on the site)
        account = core.check_name(body.get("account", ""))
        main = st.vault
        own_name = main.accounts.get(account, {}).get("vault")
        if not own_name:
            raise SocialLockError("This account isn't sealed in a vault of its own.")
        own = get_vault(st, own_name)
        key = own.private_key()
        data = own.open(key=key)  # only works once it's open (date passed or puzzle solved)
        secrets = [x for x in data.get(account, {}).get("secrets", []) if x["kind"] == "password" and x["value"]]
        if not secrets:
            raise SocialLockError("There's no password in it to seal again.")
        keep = next((x for x in secrets if x.get("confirmed")), secrets[0])  # newest that worked, else newest
        method = body.get("method") or own.method
        puzzle_days = float(body["puzzle_days"]) if body.get("puzzle_days") not in (None, "") else None
        ts = time.time() + (puzzle_days or 0) * 86400 if method == "puzzle" else parse_until(body)
        own.relock(None if method == "puzzle" else ts, puzzle_days, method, key)  # the old vault is kept, never deleted
        for x in reversed(data[account]["secrets"]):  # recovery phrases and codes stay locked along with it
            if x["kind"] != "password" and x["value"]:
                own.seal_secret(account, x["value"], x["kind"])
        entry_id = own.seal_secret(account, keep["value"], "password", main.accounts[account].get("login") or None)
        own.confirm(entry_id, bool(keep.get("confirmed")))
        copies = own.mirror()
        with st.lock:
            for k in [k for k in st.opened if k.startswith(own_name + "/")]:
                del st.opened[k]
        return dict(status(st), verified=len(copies))
    if path == "same-date":  # back to the main vault's date (only while nothing is sealed under its own)
        account = core.check_name(body.get("account", ""))
        own = get_vault(st, core.OWN_PREFIX + account)
        own.remove_if_empty()
        st.vault.set_meta(account, vault="")
        st.vault.mirror()
        return status(st)
    if path == "remove-account":
        account = core.check_name(body.get("account", ""))
        try:
            if body.get("hide") and account + NOTE in plain.accounts():
                raise SocialLockError("Its backup codes are saved.")
            v.remove_account(account)
        except SocialLockError:  # something is kept for it: that stays, and it only goes out of sight
            if not body.get("hide"):
                raise
            v.set_meta(account, hidden="1")
        v.mirror()
        return status(st)
    if path == "forget-previous":
        v.forget_previous()
        return status(st)
    if path == "sync":
        v.write_readme()
        verified = len(v.mirror())
        return dict(status(st), verified=verified)
    raise KeyError(path)


# What's answered before the copies have been looked at: only looking, and unlocking.
ANYTIME = {"key-files", "status", "unlock", "lock", "clear", "copy", "reveal", "discard", "check-passwords", "mac", "phone", "phone-password"}


def restore_missing(st: State) -> list:
    """A vault that's missing on this Mac but exists in a copy (Documents, iCloud, a backup folder) is copied
    back, so nothing is ever recreated over it. Covers the main vault, the backup vault and accounts' own vaults."""
    names = {st.vault.name, "backup"}
    for d in core.copy_dirs("x"):
        try:
            for p in d.parent.iterdir():
                if p.is_dir() and " (older " not in p.name and "-archived-" not in p.name:
                    names.add(p.name)
        except OSError:
            continue
    restored = []
    for name in sorted(names):
        if not core.NAME_RE.fullmatch(name):
            continue
        v = st.vaults.get(name) or Vault(name, st.vault.path.parent / name)
        try:
            if v.restore_from_copy():
                restored.append(name)
        except OSError:
            pass
    return restored


def run_bridge(vault: Vault, wait: float = 180) -> None:
    out = os.fdopen(os.dup(1), "w", buffering=1)
    sys.stdout = sys.stderr  # nothing else may write into the reply channel
    st = State(vault, wait)
    lines: queue.Queue = queue.Queue()

    def listen() -> None:
        for line in sys.stdin:
            lines.put(line)
        lines.put(None)

    def fetch() -> None:
        core.fetch_wanted()
        lines.put("fetched")

    def catch_up(again: bool = False):
        """Brings every copy up to date after the app starts, in small steps between requests."""
        if not again:
            try:
                core.consolidate()  # one Askesis folder in each place, not one per vault
            except Exception:
                pass
            yield
            restore_missing(st)
            yield
        for x in list(st.vaults.values()) + own_vaults(st):
            if x.exists:
                try:
                    x.mirror(fetch=False)
                except Exception:
                    pass
            yield
        if again and plain.state() == "unlocked":
            plain.finish()

    chores = catch_up()
    if not vault.exists:  # a new Mac: what's in Documents or iCloud comes first
        for _ in chores:
            pass
    threading.Thread(target=listen, daemon=True).start()
    fetches, tidied = 0, False
    try:
        while True:
            try:
                line = lines.get(timeout=0.25 if chores else None)
            except queue.Empty:
                if next(chores, "done") == "done":
                    chores = None
                    core.save_memory()
                    if core.wanted and fetches < 3:  # (more than once: a file can be known about only after another)
                        fetches += 1
                        threading.Thread(target=fetch, daemon=True).start()
                continue
            if line is None:
                break
            if line == "fetched":
                chores = catch_up(again=True)
                continue
            if not line.strip():
                continue
            rid = None
            try:
                req = json.loads(line)
                rid = req.get("id")
                if chores and not tidied and req.get("path") != "key-files":
                    tidied = True
                    next(chores, None)
                if chores and req.get("path") not in ANYTIME:  # anything that changes something needs the copies first
                    for _ in chores:
                        pass
                    chores = None
                reply = {"id": rid, "ok": True, "data": api(st, str(req.get("path", "")), req.get("body") or {})}
            except KeyError:
                reply = {"id": rid, "ok": False, "error": "Unknown action."}
            except (SocialLockError, ValueError) as e:
                reply = {"id": rid, "ok": False, "error": str(e)}
            except Exception as e:  # keep running; report plainly
                reply = {"id": rid, "ok": False, "error": f"{type(e).__name__}: {e}"}
            try:
                text = json.dumps(reply, allow_nan=False)  # the app can't read NaN and would wait forever
            except ValueError:
                text = json.dumps({"id": rid, "ok": False, "error": "A file couldn't be read properly."})
            out.write(text + "\n")
            out.flush()
            core.save_memory()
    finally:
        phone.stop_link()
        plain.lock()
        st.clear()
