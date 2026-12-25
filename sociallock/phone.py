"""iPhone and iPad locks: configuration profiles that block apps and websites until a time, then remove themselves.

Only a SUPERVISED device obeys them (Apple Configurator, which erases it once). Each profile has a random
removal password. It's sealed (drand until the end time, plus a puzzle) and saved in every place before the profile
exists, so a lock that doesn't end by itself can always be removed. The profile itself is only ever in memory.

The device gets it over the local Wi-Fi from a link with a random token: at most 10 minutes, one lock at a time,
and never handed to this Mac itself (the file contains the removal password).
"""
from __future__ import annotations

import html
import json
import plistlib
import re
import secrets
import socket
import subprocess
import threading
import time
import uuid
from datetime import datetime, timezone
from typing import Dict, List, Optional

from . import core, others
from .core import SocialLockError

# Bundle IDs checked against the App Store (itunes.apple.com/lookup), December 2026.
APPS: Dict[str, dict] = {
    "instagram": {"label": "Instagram", "ids": ["com.burbn.instagram"], "sites": ["instagram.com"]},
    "threads": {"label": "Threads", "ids": ["com.burbn.barcelona"], "sites": ["threads.net", "threads.com"]},
    "tiktok": {"label": "TikTok", "ids": ["com.zhiliaoapp.musically"], "sites": ["tiktok.com"]},
    "reddit": {"label": "Reddit", "ids": ["com.reddit.Reddit"], "sites": ["reddit.com", "old.reddit.com"]},
    "x": {"label": "X", "ids": ["com.atebits.Tweetie2"], "sites": ["x.com", "twitter.com", "mobile.twitter.com"]},
    "youtube": {"label": "YouTube", "ids": ["com.google.ios.youtube"], "sites": ["youtube.com", "m.youtube.com", "youtu.be"]},
    "facebook": {"label": "Facebook", "ids": ["com.facebook.Facebook"], "sites": ["facebook.com", "m.facebook.com"]},
    "snapchat": {"label": "Snapchat", "ids": ["com.toyopagroup.picaboo"], "sites": ["snapchat.com", "web.snapchat.com"]},
    "linkedin": {"label": "LinkedIn", "ids": ["com.linkedin.LinkedIn"], "sites": ["linkedin.com"]},
    "discord": {"label": "Discord", "ids": ["com.hammerandchisel.discord"], "sites": ["discord.com"]},
    "whatsapp": {"label": "WhatsApp", "ids": ["net.whatsapp.WhatsApp", "net.whatsapp.WhatsAppSMB"], "sites": ["web.whatsapp.com"]},
    "telegram": {"label": "Telegram", "ids": ["ph.telegra.Telegraph"], "sites": ["web.telegram.org"]},
    "slack": {"label": "Slack", "ids": ["com.tinyspeck.chatlyio"], "sites": ["slack.com", "app.slack.com"]},
    "mail": {"label": "Mail", "ids": ["com.apple.mobilemail"], "sites": []},
    "gmail": {"label": "Gmail", "ids": ["com.google.Gmail"], "sites": ["mail.google.com"]},
    "outlook": {"label": "Outlook", "ids": ["com.microsoft.Office.Outlook"], "sites": ["outlook.live.com", "outlook.office.com"]},
}
MIN_SECONDS, MAX_SECONDS = 10 * 60, 30 * 86400
LINK_SECONDS = 600
SITE = re.compile(r"(?=.{4,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}")
BUNDLE = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9_-]+)+")
KEEP = {"com.apple.preferences", "com.apple.mobilephone"}  # Settings is where a lock is removed; Phone is for emergencies
ID = re.compile(r"[0-9]{8}-[0-9]{6}-[0-9a-f]{6}")


# Each has its own locks, folders and setup. `name` is also the folder's name in the copies.
DEVICES = {"iphone": {"name": "iPhone", "locks": "phone-locks", "settings": "phone.json"},
           "ipad": {"name": "iPad", "locks": "ipad-locks", "settings": "ipad.json"}}


def _device(device: str) -> dict:
    if device not in DEVICES:
        raise SocialLockError("Unknown device.")
    return DEVICES[device]


def _of(rec: dict) -> str:
    return "ipad" if rec.get("device") == "ipad" else "iphone"  # the first locks didn't say: they're the iPhone's


def _dir(device: str = "iphone"):
    return core.STORE / _device(device)["locks"]


def _settings_file(device: str):
    return core.STORE / _device(device)["settings"]


def ready(device: str = "iphone") -> bool:
    try:
        return json.loads(_settings_file(device).read_text()).get("supervised") is True
    except (OSError, ValueError, AttributeError):
        return False


def set_ready(on: bool, device: str = "iphone") -> None:
    core.write_atomic(_settings_file(device), json.dumps({"supervised": bool(on)}).encode())


# ------------------------------------------------------------------------------------ records (sealed, never plain)
def _save(rec: dict) -> int:
    """This Mac first (that one has to work), then the copies. Returns how many places have it."""
    data = json.dumps(rec, indent=1).encode()
    here, name = _dir(_of(rec)), DEVICES[_of(rec)]["name"]
    here.mkdir(parents=True, exist_ok=True)
    core.write_atomic(here / f"{rec['id']}.json", data)
    n = 1
    for r in core.roots():
        try:
            (r / name).mkdir(parents=True, exist_ok=True)
            core.write_atomic(r / name / f"{rec['id']}.json", data)
            n += (r / name / f"{rec['id']}.json").read_bytes() == data
        except OSError:
            continue
    return n


def records(device: str = "iphone") -> List[dict]:
    """A device's locks, newest first, from this Mac and (on a new Mac) from the copies."""
    out: Dict[str, dict] = {}
    for d in [_dir(device)] + [r / DEVICES[device]["name"] for r in core.roots()]:
        try:
            files = sorted(d.glob("*.json"))
        except OSError:
            continue
        for f in files:
            if f.stem in out:  # this Mac has it, so its copies don't have to be read (or downloaded)
                continue
            try:
                r = json.loads(f.read_text())
                if ID.fullmatch(r["id"]) and _of(r) == device and float(r["until"]) and r["capsule"] and isinstance(r["label"], str):
                    out.setdefault(r["id"], r)
            except (OSError, ValueError, KeyError, TypeError):
                continue
    return sorted(out.values(), key=lambda r: r["id"], reverse=True)


def _get(lock_id: str) -> dict:
    for device in DEVICES:
        for r in records(device):
            if r["id"] == lock_id:
                return r
    raise SocialLockError("That lock isn't here any more.")


def state_of(rec: dict) -> str:
    if rec.get("discarded"):
        return "discarded"
    if rec["until"] <= time.time():
        return "ended"
    return "on" if rec.get("installed") else "waiting"


def _since(rec: dict) -> float:
    """When it was installed, or (for the first locks) made. Only to show it."""
    at = rec.get("since")
    return float(at) if isinstance(at, (int, float)) and at > 0 else datetime.strptime(rec["id"][:15], "%Y%m%d-%H%M%S").timestamp()


def _facts(rec: dict) -> dict:
    out = {"id": rec["id"], "label": rec["label"], "until": rec["until"], "state": state_of(rec), "no_new_apps": rec.get("no_new_apps") is True}
    try:
        out["since"] = _since(rec)
        out["puzzle"] = max(1, round(int(rec["puzzle"]["T"]) / rec["puzzle"]["rate"]))
    except (KeyError, TypeError, ValueError, ZeroDivisionError):
        pass
    return out


def status(device: str = "iphone") -> dict:
    link = _links.get(device)
    return {"ready": ready(device), "link": link.info() if link else None,
            "locks": [_facts(r) for r in records(device) if state_of(r) != "discarded"][:20], "others": others.listed(device),
            "apps": [{"key": k, "label": a["label"]} for k, a in APPS.items()]}


# ------------------------------------------------------------------------------------ the profile
def clean_sites(text: str) -> List[str]:
    out = []
    for word in re.split(r"[\s,;]+", text.strip().lower()):
        if not word:
            continue
        s = re.sub(r"^[a-z]+://", "", word).split("/")[0].split(":")[0]
        s = s[4:] if s.startswith("www.") else s
        if not SITE.fullmatch(s):
            raise SocialLockError(f"“{word}” isn't a website address. Use something like example.com.")
        if s not in out:
            out.append(s)
    return out


def clean_apps(more: list) -> List[dict]:
    """Apps you typed yourself, found in the App Store: [{"id": bundle ID, "name": ...}]."""
    out: Dict[str, dict] = {}
    for a in more:
        ident, name = str(a.get("id") or ""), " ".join(str(a.get("name") or "").split())[:60]
        if not BUNDLE.fullmatch(ident) or len(ident) > 155 or not name.isprintable():
            raise SocialLockError("That app can't be blocked.")
        if ident.lower() in KEEP:
            raise SocialLockError(f"{name or ident} has to stay available.")
        out.setdefault(ident, {"id": ident, "name": name or ident})
    if len(out) > 50:
        raise SocialLockError("That's more than 50 apps.")
    return list(out.values())


def _payload(ptype: str, ident: str, name: str, content: dict) -> dict:
    return dict({"PayloadType": ptype, "PayloadIdentifier": f"{ident}.{ptype}", "PayloadVersion": 1,
                 "PayloadUUID": str(uuid.uuid4()).upper(), "PayloadDisplayName": name}, **content)


def build_profile(rec: dict, password: str) -> bytes:
    ident = f"local.askesis.{'ipad' if _of(rec) == 'ipad' else 'phone'}.{rec['id']}"
    limits: dict = {"forceAutomaticDateAndTime": True}  # or moving the clock forward would end the lock
    if rec["bundle_ids"]:
        limits["blockedAppBundleIDs"] = rec["bundle_ids"]
    if rec["no_new_apps"]:
        limits["allowAppInstallation"] = False
    content = [_payload("com.apple.applicationaccess", ident, "Blocked apps", limits)]
    if rec["sites"]:
        urls = [f"{scheme}://{h}" for s in rec["sites"] for h in (s, f"www.{s}") for scheme in ("https", "http")]
        content.append(_payload("com.apple.webcontent-filter", ident, "Blocked websites", {
            "FilterType": "BuiltIn", "AutoFilterEnabled": False, "DenyListURLs": urls, "BlacklistedURLs": urls}))
    content.append(_payload("com.apple.profileRemovalPassword", ident, "Removal password", {"RemovalPassword": password}))
    end = datetime.fromtimestamp(rec["until"], timezone.utc).replace(tzinfo=None, microsecond=0)  # plists are in UTC
    return plistlib.dumps({
        "PayloadType": "Configuration", "PayloadIdentifier": ident, "PayloadVersion": 1, "PayloadScope": "System",
        "PayloadUUID": str(uuid.uuid4()).upper(), "PayloadDisplayName": "Askesis lock", "PayloadOrganization": "Askesis",
        "PayloadDescription": f"Blocks {rec['label']} until {core.fmt_time(rec['until'])}. Removes itself then.",
        "RemovalDate": end, "PayloadContent": content})


def make(apps: List[str], sites: str, seconds: float, no_new_apps: bool = False, more: Optional[list] = None,
         device: str = "iphone") -> dict:
    """Makes a lock and starts offering it to the device. Nothing is blocked until it's installed there."""
    name = _device(device)["name"]
    if not ready(device):
        raise SocialLockError(f"Set up the {name} first.")
    if any(state_of(r) == "on" for r in records(device)):
        raise SocialLockError(f"An {name} lock is already on. Start the next one when it ends.")
    if any(state_of(r) == "waiting" for r in records(device)):
        raise SocialLockError("Say first whether the last lock was installed.")
    if any(a not in APPS for a in apps):
        raise SocialLockError("Unknown app.")
    extra, typed = clean_sites(sites), clean_apps(more or [])
    apps = [a for a in APPS if a in apps]
    if not apps and not extra and not typed:
        raise SocialLockError("Pick at least one app or website.")
    if not MIN_SECONDS <= seconds <= MAX_SECONDS:
        raise SocialLockError(f"An {name} lock lasts between 10 minutes and 30 days.")
    until = core.round_time(core.round_at(time.time() + seconds))
    blocked = [s for a in apps for s in APPS[a]["sites"]]
    rec = {"id": f"{datetime.now():%Y%m%d-%H%M%S}-{secrets.token_hex(3)}", "v": 1, "device": device, "until": until,
           "label": ", ".join([APPS[a]["label"] for a in apps] + [t["name"] for t in typed] + extra),
           "bundle_ids": list(dict.fromkeys([i for a in apps for i in APPS[a]["ids"]] + [t["id"] for t in typed])),
           "sites": blocked + [s for s in extra if s not in blocked], "no_new_apps": bool(no_new_apps)}
    password = core.new_password(24)
    tested = core.beside(core.drand_selftest)  # takes as long as the network does, so the rest is made meanwhile
    rnd = core.round_at(until)
    capsule = core.tlock(password.encode(), rnd)
    if core.capsule_round(capsule) != rnd:
        raise SocialLockError("The way back in has the wrong date, so no lock was made.")
    # The puzzle is only for the case that drand is gone. It takes as long as the lock, so it's never a shortcut.
    puzzle = core.make_puzzle(password.encode(), (until - time.time()) / 86400)
    puzzle["how"] = puzzle["how"].replace("the vault's private key", "the removal password")
    tested()  # there's no lock unless drand answered and opened its test
    rec.update(capsule=capsule.decode(), round=rnd, puzzle=puzzle,
               how=f"Removal password for the lock on the {name}. After the date: save \"capsule\" to a file and run  tle -d <file>")
    if _save(rec) < min(2, 1 + len(core.roots())):
        discard(rec["id"])
        raise SocialLockError("Couldn't save the way back in to a second place, so no lock was made.")
    offer(rec["id"], build_profile(rec, password), device)
    return status(device)


def confirm(lock_id: str) -> dict:
    rec = _get(lock_id)
    if not rec.get("installed"):
        rec.update(installed=True, since=time.time())
        _save(rec)
    stop_link(_of(rec))
    return status(_of(rec))


def discard(lock_id: str) -> dict:
    """It was never installed. The record stays on disk (in case it was, after all), just not in the list."""
    rec = _get(lock_id)
    if rec.get("installed") and rec["until"] > time.time():
        raise SocialLockError("That lock is on. It ends by itself.")
    rec["discarded"] = True
    _save(rec)
    stop_link(_of(rec))
    return status(_of(rec))


def removal_password(lock_id: str) -> str:
    rec = _get(lock_id)
    left = core.round_time(rec["round"]) - time.time()
    if left > 0:
        raise SocialLockError(f"Not yet. The lock ends in {core.fmt_left(left)}.")
    return core.tunlock(rec["capsule"].encode()).decode()


def solve(lock_id: str, report) -> str:
    rec = _get(lock_id)
    return core.solve_puzzle(rec["puzzle"], _dir(_of(rec)) / f"{lock_id}.progress", report).decode()


# ------------------------------------------------------------------------------------ handing it to the device
PAGE = """<!doctype html><meta name=viewport content="width=device-width,initial-scale=1"><title>Askesis</title>
<style>:root{color-scheme:light dark}body{font:17px/1.45 -apple-system;margin:0;padding:32px 20px;max-width:32em}
h1{font-size:28px;margin:0 0 8px}a.b{display:block;background:#0a5fd6;color:#fff;text-align:center;padding:15px;
border-radius:14px;text-decoration:none;font-weight:600;margin:24px 0}li{margin:8px 0}</style>"""


class _Link:
    def __init__(self, lock_id: str, profile: bytes, device: str):
        self.lock_id, self.profile, self.token = lock_id, profile, secrets.token_urlsafe(16)
        self.expires, self.fetched = time.time() + LINK_SECONDS, False
        link, name = self, _device(device)["name"]

        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer  # only here: it's slow to load, and the app opens sooner without it

        class Handler(BaseHTTPRequestHandler):
            timeout = 20

            def _reply(self, code: int, body: bytes, ctype: str = "text/html; charset=utf-8") -> None:
                self.send_response(code)
                for k, v in (("Content-Type", ctype), ("Content-Length", str(len(body))), ("Cache-Control", "no-store"),
                             ("Referrer-Policy", "no-referrer"), ("X-Content-Type-Options", "nosniff")):
                    self.send_header(k, v)
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self) -> None:  # noqa: N802
                parts = self.path.split("?")[0].split("/")
                good = len(parts) >= 2 and secrets.compare_digest(parts[1].encode(), link.token.encode())
                if not good or time.time() > link.expires:
                    return self._reply(404, (PAGE + "<h1>This link has expired</h1><p>Make a new lock in Askesis.").encode())
                if not core.ENV("SOCIALLOCK_PHONE_TEST") and self.client_address[0] in ("127.0.0.1", self.connection.getsockname()[0]):
                    return self._reply(403, (PAGE + f"<h1>Open this on the {name}</h1><p>Scan the code with its camera.").encode())
                if parts[2:] == ["Askesis.mobileconfig"]:
                    link.fetched = True
                    return self._reply(200, link.profile, "application/x-apple-aspen-config")
                rec = _get(link.lock_id)
                self._reply(200, (PAGE + f"""<h1>Lock this {name}</h1><p>{html.escape(rec['label'])}<br>
until <b>{html.escape(core.fmt_time(rec['until']))}</b></p><a class=b href="/{link.token}/Askesis.mobileconfig">Download Lock</a>
<ol><li>Tap Allow.<li>Open Settings, then <b>Profile Downloaded</b>.<li>Tap Install and enter your {name} passcode.</ol>
<p>Not in Safari? Copy this address into Safari, other browsers can't install it.""").encode())

            def log_message(self, *a) -> None:  # the token never goes into a log
                pass

        self.server = ThreadingHTTPServer(("0.0.0.0", 0), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.timer = threading.Timer(LINK_SECONDS, self.stop)
        self.timer.daemon = True
        self.timer.start()

    def info(self) -> Optional[dict]:
        if time.time() > self.expires:
            return None
        return {"id": self.lock_id, "url": f"http://{_host()}:{self.server.server_address[1]}/{self.token}/",
                "expires": self.expires, "fetched": self.fetched}

    def stop(self) -> None:
        self.expires, self.profile = 0, b""
        self.timer.cancel()
        self.server.shutdown()
        self.server.server_close()


_links: Dict[str, _Link] = {}


def _host() -> str:
    try:
        name = subprocess.run(["/usr/sbin/scutil", "--get", "LocalHostName"], capture_output=True, text=True, timeout=5).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        name = ""
    return f"{name or socket.gethostname().split('.')[0]}.local"


def offer(lock_id: str, profile: bytes, device: str = "iphone") -> None:
    stop_link(device)
    _links[device] = _Link(lock_id, profile, device)


def stop_link(device: Optional[str] = None) -> None:
    """That device's link, or all of them."""
    for d in [device] if device else list(_links):
        link = _links.pop(d, None)
        if link:
            link.stop()
