"""The Mac tab: profiles of what to block on this Mac, and locks that turn them on until a time.

This part runs as you and only writes files in your own folder. The blocking itself is done by a background service
that runs as root (macguard.py), which copies each lock the moment it appears. So nothing here can end a lock early.
"""
from __future__ import annotations

import json
import os
import plistlib
import re
import secrets
import subprocess
import time
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Optional

from . import core, macguard
from .core import SocialLockError

# A hosts file can't say "and everything below it", so these list the names that matter for each service.
ITEMS: Dict[str, dict] = {
    "slack": {"label": "Slack", "apps": ["com.tinyspeck.slackmacgap"], "sites": ["slack.com", "app.slack.com", "edgeapi.slack.com", "wss-primary.slack.com", "wss-backup.slack.com"]},
    "email": {"label": "Email", "apps": ["com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.readdle.SparkDesktop", "com.superhuman.electron", "com.superhuman.mail",
                                         "com.mimestream.Mimestream", "ch.protonmail.desktop", "org.mozilla.thunderbird", "it.bloop.airmail2", "io.canarymail.mac", "notion.mail.id"],
              "sites": ["mail.google.com", "gmail.com", "inbox.google.com", "outlook.live.com", "outlook.office.com", "outlook.office365.com", "outlook.cloud.microsoft", "outlook.com",
                        "mail.proton.me", "mail.yahoo.com", "app.tuta.com", "mail.tutanota.com", "app.fastmail.com", "mail.superhuman.com", "app.hey.com", "mail.zoho.com",
                        "mail.zoho.eu", "mail.notion.so", "webmail.aol.com", "mail.aol.com", "www.gmx.net", "www.gmx.com"]},
    "whatsapp": {"label": "WhatsApp", "apps": ["net.whatsapp.WhatsApp"], "sites": ["web.whatsapp.com"]},
    "telegram": {"label": "Telegram", "apps": ["ru.keepcoder.Telegram", "com.tdesktop.Telegram", "org.telegram.desktop"], "sites": ["web.telegram.org", "webk.telegram.org", "weba.telegram.org"]},
    "discord": {"label": "Discord", "apps": ["com.hnc.Discord", "com.hnc.DiscordPTB", "com.hnc.DiscordCanary"], "sites": [
        "discord.com", "canary.discord.com", "ptb.discord.com", "discordapp.com", "discord.gg", "gateway.discord.gg"]},
    "teams": {"label": "Teams", "apps": ["com.microsoft.teams2", "com.microsoft.teams"], "sites": ["teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft"]},
    "music": {"label": "Music", "apps": ["com.apple.Music", "com.spotify.client", "com.tidal.desktop", "com.deezer.deezer-desktop", "com.amazon.music"],
              "sites": ["open.spotify.com", "music.apple.com", "music.youtube.com", "soundcloud.com", "listen.tidal.com", "tidal.com", "www.deezer.com", "deezer.com", "music.amazon.com",
                        "music.amazon.de", "music.amazon.co.uk", "bandcamp.com", "pandora.com", "last.fm", "qobuz.com", "play.qobuz.com", "mixcloud.com", "brain.fm"]},
    "instagram": {"label": "Instagram", "apps": [], "sites": ["instagram.com", "i.instagram.com", "graph.instagram.com"]},
    "threads": {"label": "Threads", "apps": [], "sites": ["threads.net", "threads.com"]},
    "reddit": {"label": "Reddit", "apps": [], "sites": ["reddit.com", "old.reddit.com", "new.reddit.com", "np.reddit.com", "sh.reddit.com", "amp.reddit.com", "oauth.reddit.com",
                                                        "gateway.reddit.com", "gql.reddit.com", "gql-fed.reddit.com", "chat.reddit.com", "redd.it", "i.redd.it", "v.redd.it", "preview.redd.it"]},
    "x": {"label": "X", "apps": ["com.atebits.Tweetie2", "maccatalyst.com.atebits.Tweetie2"], "sites": ["x.com", "mobile.x.com", "api.x.com", "pro.x.com", "twitter.com", "mobile.twitter.com",
                                                                                                       "api.twitter.com", "tweetdeck.twitter.com", "t.co"]},
    "tiktok": {"label": "TikTok", "apps": [], "sites": ["tiktok.com", "vm.tiktok.com", "vt.tiktok.com", "tiktokv.com"]},
    "facebook": {"label": "Facebook", "apps": ["com.facebook.archon", "com.facebook.archon.developerID"], "sites": ["facebook.com", "web.facebook.com", "fb.com", "messenger.com"]},
    "linkedin": {"label": "LinkedIn", "apps": [], "sites": ["linkedin.com", "lnkd.in"]},
    "news": {"label": "News", "apps": ["com.apple.news"], "sites": ["news.google.com", "news.ycombinator.com", "nytimes.com", "theguardian.com", "bbc.com", "bbc.co.uk", "cnn.com", "nos.nl", "nu.nl",
                                                                    "elpais.com", "spiegel.de", "lemonde.fr", "reuters.com", "bloomberg.com", "news.yahoo.com"]},
    "streaming": {"label": "TV and Streams", "apps": ["com.apple.TV", "com.amazon.aiv.AIVApp"], "sites": ["netflix.com", "twitch.tv", "gql.twitch.tv", "primevideo.com", "disneyplus.com", "hbomax.com", "max.com",
                                                                                                           "play.hbomax.com", "play.max.com", "tv.apple.com", "hulu.com", "kick.com", "videoland.com"]},
}
STARTERS = [
    {"id": "deep-work", "name": "Deep Work", "youtube": "learning", "channels": "", "extras": [],
     "items": ["slack", "email", "whatsapp", "telegram", "discord", "teams", "music", "instagram", "threads", "reddit", "x", "tiktok", "facebook", "linkedin", "news", "streaming"]},
    {"id": "youtube-learning", "name": "YouTube for Learning", "youtube": "learning", "channels": "", "extras": [], "items": []},
    {"id": "no-music", "name": "No Music", "youtube": "open", "channels": "", "extras": [], "items": ["music"]},
]
MIN_SECONDS, MAX_SECONDS = 5 * 60, macguard.MAX_SECONDS
ID = re.compile(r"[a-z0-9][a-z0-9-]{0,40}")


def _profiles_file() -> Path:
    return core.STORE / "mac-profiles.json"


def locks_dir() -> Path:
    return core.STORE / "mac-locks"


# ------------------------------------------------------------------------------------------------ profiles
def profiles() -> List[dict]:
    try:
        saved = json.loads(_profiles_file().read_text())
        return [clean_profile(p) for p in saved["profiles"]]
    except FileNotFoundError:
        return [dict(p) for p in STARTERS]
    except (OSError, ValueError, KeyError, TypeError, AttributeError, SocialLockError):
        raise SocialLockError("Your Mac profiles can't be read. They're in mac-profiles.json, next to your other Askesis files.")


def _save_profiles(ps: List[dict]) -> None:
    core.STORE.mkdir(parents=True, exist_ok=True)
    core.write_atomic(_profiles_file(), json.dumps({"profiles": ps}, indent=1, ensure_ascii=False).encode())


def clean_profile(p: dict) -> dict:
    name = " ".join(str(p.get("name") or "").split())[:60]
    if not name or not name.isprintable():
        raise SocialLockError("Give the profile a name.")
    extras = []
    for e in p.get("extras") or []:
        ident, label, site = str(e.get("id") or ""), " ".join(str(e.get("name") or "").split())[:60], e.get("site") is True
        if site:
            ident = ident.lower()
        if not (macguard.SITE if site else macguard.BUNDLE).fullmatch(ident) or len(ident) > 155:
            raise SocialLockError(f"“{label or ident}” can't be blocked.")
        if ident in macguard.KEEP:
            raise SocialLockError(f"{label or ident} has to stay available.")
        if ident not in [x["id"] for x in extras]:
            extras.append({"id": ident, "name": label or ident, "site": site})
    if len(extras) > 200:
        raise SocialLockError("That's more than 200 apps and websites.")
    youtube = p.get("youtube") if p.get("youtube") in macguard.MODES else "open"
    if any(x["site"] and x["id"] in macguard.TUBE_HOSTS for x in extras):
        youtube, extras = "blocked", [x for x in extras if x["id"] not in macguard.TUBE_HOSTS]
    ident = str(p.get("id") or "")
    return {"id": ident if ID.fullmatch(ident) else secrets.token_hex(5), "name": name, "youtube": youtube, "extras": extras,
            "items": [k for k in ITEMS if k in (p.get("items") or [])], "channels": ", ".join(channels(str(p.get("channels") or "")))}


def channels(text: str) -> List[str]:
    return list(dict.fromkeys(c.strip()[:120] for c in re.split(r"[,\n]", text) if c.strip() and c.strip().isprintable()))[:100]


def _get(profile_id: str) -> dict:
    for p in profiles():
        if p["id"] == profile_id:
            return p
    raise SocialLockError("That profile isn't there any more.")


def save_profile(p: dict) -> dict:
    new = clean_profile(p)
    if not new["items"] and not new["extras"] and new["youtube"] == "open":
        raise SocialLockError("Pick at least one thing to block.")
    if any(x["profile"] == new["id"] for x in _locks()):
        raise SocialLockError("This profile is locked. You can change it when the lock ends.")
    ps = profiles()
    if new["id"] in [x["id"] for x in ps]:
        ps = [new if x["id"] == new["id"] else x for x in ps]
    else:
        ps.append(new)
    _save_profiles(ps)
    return status()


def delete_profile(profile_id: str) -> dict:
    if any(x["profile"] == profile_id for x in _locks()):
        raise SocialLockError("This profile is locked. You can delete it when the lock ends.")
    _save_profiles([p for p in profiles() if p["id"] != profile_id])
    return status()


# ------------------------------------------------------------------------------------------------ the service
def _state() -> dict:
    try:
        st = json.loads(macguard.STATE.read_text())
        return st if isinstance(st, dict) else {}
    except (OSError, ValueError):
        return {}


def _locks(st: Optional[dict] = None) -> List[dict]:
    """What the service has on right now. Its own copy is the only one that counts."""
    now = time.time()
    return [dict(v, id=k) for k, v in ((_state() if st is None else st).get("locks") or {}).items() if v.get("until", 0) > now]


def running() -> bool:
    if os.environ.get("ASKESIS_GUARD_TEST_PORT"):
        return bool(_state().get("version"))
    return subprocess.run(["/bin/launchctl", "print", f"system/{macguard.LABEL}"], capture_output=True).returncode == 0


def _old_certificate() -> bool:
    try:
        return time.time() - (macguard.CERTS / "youtube.pem").stat().st_mtime > 700 * 86400
    except OSError:
        return True


def tube() -> Path:
    return Path(__file__).resolve().parent.parent / "bin/askesis-tube"


def install_command() -> List[str]:
    """What the app runs with your permission, once. macOS asks for the password; it never comes past here."""
    locks_dir().mkdir(parents=True, exist_ok=True)
    return ["/usr/bin/python3", "-I", "-B", str(Path(macguard.__file__).resolve()), "install", "--watch", str(locks_dir().resolve()),
            "--tube", str(tube()), "--user", os.environ.get("USER") or __import__("getpass").getuser()]


def adult_filter() -> bool:
    """Whether Apple's adult website filter is set on this Mac by a configuration profile."""
    try:
        with open(os.environ.get("ASKESIS_ADULT_FILTER", "/Library/Managed Preferences/com.apple.familycontrols.contentfilter.plist"), "rb") as f:
            return plistlib.load(f).get("restrictWeb") is True
    except (OSError, ValueError, AttributeError, plistlib.InvalidFileException):
        return False


def summary(p: dict) -> str:
    """What a profile blocks, in one short line."""
    names = [ITEMS[k]["label"] for k in p["items"]] + [e["name"] for e in p["extras"]]
    tube_ = {"learning": "YouTube: learning only", "blocked": "YouTube", "open": ""}[p["youtube"]]
    if p["youtube"] == "blocked":
        names, tube_ = [tube_] + names, ""
    text = ", ".join(names[:4]) + (f" and {len(names) - 4} more" if len(names) > 4 else "")
    return ". ".join(x for x in (tube_, text) if x)


def status() -> dict:
    st = _state()
    on = _locks(st)
    out = []
    for p in profiles():
        mine = [x["until"] for x in on if x["profile"] == p["id"]]
        out.append(dict(p, summary=summary(p), until=max(mine) if mine else None, apps=_record(p, 0)["apps"]))
    known = {p["id"] for p in out}
    up = running()
    return {"service": up, "outdated": up and (st.get("version", 0) < macguard.VERSION or _old_certificate()), "adult": adult_filter(), "profiles": out,
            "others": [{"id": x["id"], "name": x["name"] or "Lock", "until": x["until"]} for x in on if x["profile"] not in known],
            "items": [{"key": k, "label": v["label"]} for k, v in ITEMS.items()], "install": install_command(),
            "remove": ["/usr/bin/python3", "-I", "-B", str(macguard.HOME / "macguard.py"), "uninstall"],
            "root": str(macguard.CERTS / "root.pem"), "filtering": any(x["youtube"] == "learning" or x["music"] for x in on)}


def _record(p: dict, until: float) -> dict:
    sites = [s for k in p["items"] for s in ITEMS[k]["sites"]] + [e["id"] for e in p["extras"] if e["site"]]
    apps = [a for k in p["items"] for a in ITEMS[k]["apps"]] + [e["id"] for e in p["extras"] if not e["site"]]
    return {"profile": p["id"], "name": p["name"], "until": until, "created": time.time(), "sites": list(dict.fromkeys(sites)), "apps": list(dict.fromkeys(apps)),
            "youtube": p["youtube"], "music": "music" in p["items"], "channels": channels(p["channels"])}


def lock(profile_id: str, seconds: float, until: Optional[float] = None) -> dict:
    """Turns a profile on until a time. If it's already on, this can only make it longer."""
    now = time.time()
    end = float(until) if until is not None else now + float(seconds)
    if not now + MIN_SECONDS - 60 <= end <= now + MAX_SECONDS + 60:  # also refuses "not a number"
        raise SocialLockError("Choose between 5 minutes and 90 days.")
    p = _get(profile_id)
    if not running():
        raise SocialLockError("Set up Mac blocking first.")
    if any(x["profile"] == profile_id and x["until"] >= end for x in _locks()):
        raise SocialLockError("It's already locked for longer than that.")
    rec = _record(p, end)
    if not rec["sites"] and not rec["apps"] and not rec["music"] and rec["youtube"] == "open":
        raise SocialLockError("This profile doesn't block anything yet.")
    locks_dir().mkdir(parents=True, exist_ok=True)
    for old in locks_dir().glob("*.json"):  # ended a week ago or more; the service has long forgotten them
        try:
            if (macguard.read(old) or {}).get("until", now) < now - 7 * 86400:
                old.unlink()
        except (OSError, TypeError):
            pass
    name = f"{datetime.now():%Y%m%d-%H%M%S}-{secrets.token_hex(3)}"
    path = locks_dir() / f"{name}.json"
    core.write_atomic(path, json.dumps(rec, indent=1).encode())
    for _ in range(60):
        if name in (_state().get("locks") or {}):
            return status()
        time.sleep(0.2)
    path.unlink(missing_ok=True)  # or it would start later, by surprise
    raise SocialLockError("The background service didn't answer, so nothing is locked. Try setting up Mac blocking again.")
