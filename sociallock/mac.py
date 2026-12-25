"""The Mac tab: profiles of what to block on this Mac, and locks that turn them on until a time.

This part runs as you and only writes files in your own folder. The blocking itself is done by a background service
that runs as root (macguard.py), which copies each lock the moment it appears. So nothing here can end a lock early.

A lock is a timer, unless you seal it: then it ends with a key that is locked away in the same ways as a password, by
date (drand), by a puzzle, or both.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import secrets
import subprocess
import time
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Optional, Tuple

from . import core, macguard, others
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
    {"id": "web-filter", "name": "Web Filter", "youtube": "open", "channels": "", "extras": [], "items": [], "web": True},
]
STARTERS = [dict(p, web=p.get("web", False), icon="") for p in STARTERS]
MIN_SECONDS, MAX_SECONDS = float(os.environ.get("ASKESIS_MAC_MIN", 5 * 60)), macguard.MAX_SECONDS
ID = re.compile(r"[a-z0-9][a-z0-9-]{0,40}")


def _profiles_file() -> Path:
    return core.STORE / "mac-profiles.json"


def locks_dir() -> Path:
    return core.STORE / "mac-locks"


# ------------------------------------------------------------------------------------------------ profiles
def profiles() -> List[dict]:
    try:
        saved = json.loads(_profiles_file().read_text())
        ps = [clean_profile(p) for p in saved["profiles"]]
        if saved.get("version", 1) < 2 and "web-filter" not in [p["id"] for p in ps]:  # from before there was a web filter
            ps.append(dict(STARTERS[-1]))
        return ps
    except FileNotFoundError:
        return [dict(p) for p in STARTERS]
    except (OSError, ValueError, KeyError, TypeError, AttributeError, SocialLockError):
        raise SocialLockError("Your Mac profiles can't be read. They're in mac-profiles.json, next to your other Askesis files.")


def _save_profiles(ps: List[dict]) -> None:
    core.STORE.mkdir(parents=True, exist_ok=True)
    core.write_atomic(_profiles_file(), json.dumps({"version": 2, "profiles": ps}, indent=1, ensure_ascii=False).encode())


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
    ident, icon = str(p.get("id") or ""), str(p.get("icon") or "")[:40]
    return {"id": ident if ID.fullmatch(ident) else secrets.token_hex(5), "name": name, "youtube": youtube, "extras": extras,
            "web": p.get("web") is True, "icon": icon if icon.isprintable() else "",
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
    if not new["items"] and not new["extras"] and not new["web"] and new["youtube"] == "open":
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
    return [dict(v, id=k) for k, v in ((_state() if st is None else st).get("locks") or {}).items() if v.get("until", 0) > now or "seal" in v]


def _lead(locks: List[dict]) -> Optional[dict]:
    """The lock to show for a profile: a sealed one that should have ended, else the one that lasts longest."""
    now = time.time()
    return max(locks, key=lambda x: (x["until"] <= now, x["until"]), default=None)


def _since(x: dict) -> float:
    """When you started going without it. A lock that made an earlier one longer remembers that one's start (only to show it)."""
    started = float(x.get("started") or time.time())
    since = (macguard.read(locks_dir() / f"{x['id']}.json") or {}).get("since")
    return min(started, float(since)) if isinstance(since, (int, float)) and not isinstance(since, bool) and since > 0 else started


def _puzzles(x: dict, locks: List[dict]) -> List[dict]:
    """The locks whose puzzles are solved in one go with this one's, the oldest first. A lock that only a puzzle opens is
    made longer with another puzzle, and it takes both."""
    if x["seal"]["method"] != "puzzle":
        return [x]
    return sorted((y for y in locks if y["profile"] == x["profile"] and (y.get("seal") or {}).get("method") == "puzzle"),
                  key=lambda y: (y.get("started") or 0, y["id"]))


def _work(chain: List[dict]) -> Tuple[List[Tuple[dict, Path]], Path]:
    """Their puzzles, where the progress of each is, and the file their one solver holds."""
    return [(y["seal"]["puzzle"], locks_dir() / f"{y['id']}.progress") for y in chain], locks_dir() / f"{chain[0]['id']}.pid"


def _facts(x: dict, locks: List[dict]) -> dict:
    """What the window needs to know about a lock."""
    seal = x.get("seal") or {}
    out = {"lock": x["id"], "since": _since(x), "until": x["until"], "method": seal.get("method", "timer"),
           "progress": None, "solving": False, "timer": None, "puzzle": None}
    if "puzzle" not in seal:
        return out
    chain = _puzzles(x, locks)
    works, pid = _work(chain)
    solving = pid.exists() and core.solver_running(pid)
    return dict(out, since=min(map(_since, chain)), solving=solving, **core.puzzles_state(works, solving))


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
            "--tube", str(tube()), "--tle", core.tle_path(), "--user", os.environ.get("USER") or __import__("getpass").getuser()]


def blocks(p: dict) -> List[str]:
    """Everything a profile blocks, by name: what you agree to when you lock it."""
    tube_ = {"learning": ["YouTube (except learning)"], "blocked": ["YouTube"], "open": []}[p["youtube"]]
    return (["Adult websites"] if p["web"] else []) + tube_ + [ITEMS[k]["label"] for k in p["items"]] + [e["name"] for e in p["extras"]]


def summary(p: dict) -> str:
    """What a profile blocks, in one short line."""
    names = [ITEMS[k]["label"] for k in p["items"] if k != "music"] + [e["name"] for e in p["extras"]]
    if "music" in p["items"]:  # on YouTube too, unless YouTube is limited anyway
        names.insert(0, "Music, on YouTube too" if p["youtube"] == "open" else "Music")
    tube_ = {"learning": "YouTube: learning only", "blocked": "YouTube", "open": ""}[p["youtube"]]
    if p["youtube"] == "blocked":
        names, tube_ = [tube_] + names, ""
    if p["web"]:
        names.insert(0, "Adult sites, in every browser")
    text = ", ".join(names[:4]) + (f" and {len(names) - 4} more" if len(names) > 4 else "")
    return ". ".join(x for x in (tube_, text) if x)


def status() -> dict:
    st = _state()
    on = _locks(st)
    out = []
    for p in profiles():
        lead = _lead([x for x in on if x["profile"] == p["id"]])
        out.append(dict(p, summary=summary(p), blocks=blocks(p), apps=_record(p, 0)["apps"], **(_facts(lead, on) if lead else {})))
    known = {p["id"] for p in out}
    up = running()
    return {"service": up, "outdated": up and (st.get("version", 0) < macguard.VERSION or _old_certificate()), "profiles": out,
            "others": [dict(_facts(x, on), id=x["id"], name=x["name"] or "Lock") for x in on if x["profile"] not in known
                       and ("seal" not in x or _puzzles(x, on)[0] is x)],
            "guards": others.listed("mac"), "around": st.get("around") if any(x.get("web") for x in on) else None,
            "items": [{"key": k, "label": v["label"]} for k, v in ITEMS.items()], "install": install_command(),
            "remove": ["/usr/bin/python3", "-I", "-B", str(macguard.HOME / "macguard.py"), "uninstall"], "root": str(macguard.CERTS / "root.pem")}


def _record(p: dict, until: float) -> dict:
    sites = [s for k in p["items"] for s in ITEMS[k]["sites"]] + [e["id"] for e in p["extras"] if e["site"]]
    apps = [a for k in p["items"] for a in ITEMS[k]["apps"]] + [e["id"] for e in p["extras"] if not e["site"]]
    return {"profile": p["id"], "name": p["name"], "until": until, "created": time.time(), "sites": list(dict.fromkeys(sites)), "apps": list(dict.fromkeys(apps)),
            "youtube": p["youtube"], "music": "music" in p["items"], "web": p["web"], "channels": channels(p["channels"])}


def _seal(method: str, end: float, puzzle_seconds: float) -> dict:
    """Makes the key that ends a lock, and locks it away. Nothing keeps the key itself."""
    key = secrets.token_hex(32)
    seal = {"method": method, "hash": hashlib.sha256(key.encode()).hexdigest()}
    if method != "puzzle":
        tested = core.beside(core.drand_selftest)  # takes as long as the network does, so the rest is made meanwhile
        rnd = core.round_at(end)
        capsule = core.tlock(key.encode(), rnd)
        if core.capsule_round(capsule) != rnd:
            raise SocialLockError("The date seal couldn't be checked, so nothing is locked.")
        seal["capsule"] = capsule.decode("ascii")
    if method != "drand":
        seal["puzzle"] = core.make_puzzle(key.encode(), puzzle_seconds / 86400)
    if method != "puzzle":
        tested()  # nothing is locked unless drand answered and opened its test
    return seal


def _more_puzzle(profile_id: str, seconds: float, now: float) -> float:
    """Whether a lock that only a puzzle opens can take this much more computing. Returns the date for its record, which
    ends nothing: the service wants one, and the latest is the one that's shown."""
    on = [x for x in _locks() if x["profile"] == profile_id and (x.get("seal") or {}).get("method") == "puzzle"]
    if not on:
        raise SocialLockError("That lock isn't on any more.")
    if not MIN_SECONDS <= seconds <= MAX_SECONDS or core.puzzles_state(_work(on)[0], False)["puzzle"] + seconds > MAX_SECONDS + 60:
        raise SocialLockError("Add at least 5 minutes, up to 90 days in all.")
    return min(now + MAX_SECONDS, max([now, *(x["until"] for x in on)]) + seconds)


def lock(profile_id: str, seconds: float, until: Optional[float] = None, method: str = "timer", puzzle: Optional[float] = None, add: bool = False) -> dict:
    """Turns a profile on until a time. If it's already on, this can only make it longer or seal it.
    `method`: "timer", or sealed: "drand" (by date), "puzzle" (ends once `seconds` of computing are done), or "both"
    (by date, with a puzzle of `puzzle` seconds as a way in if drand is gone; as long as the lock unless given).
    `add`: it's locked by a puzzle, and this puts another one of `seconds` behind it. What's solved already still counts."""
    now = time.time()
    if add and method != "puzzle":
        raise SocialLockError("Only a puzzle can be added to a puzzle.")
    end = _more_puzzle(profile_id, float(seconds), now) if add else float(until) if until is not None else now + float(seconds)
    if not now + MIN_SECONDS - 60 <= end <= now + MAX_SECONDS + 60:  # also refuses "not a number"
        raise SocialLockError("Choose between 5 minutes and 90 days.")
    if method != "timer" and method not in macguard.METHODS:
        raise SocialLockError("Pick how to lock it: a timer, a date, a puzzle, or both.")
    if method == "drand":  # a date always gets a puzzle as long as the lock, in case drand is ever gone
        method = "both"
    length = float(seconds) if add else end - now
    work = length if puzzle is None or method != "both" else float(puzzle)
    if not length - 60 <= work <= 5 * 366 * 86400:
        raise SocialLockError("The backup puzzle has to take at least as long as the lock, or it would be a shortcut.")
    p = _get(profile_id)
    if not running():
        raise SocialLockError("Set up Mac blocking first.")
    if _state().get("version", 0) < macguard.VERSION:
        raise SocialLockError("Update Mac blocking first, with the button in this tab.")
    if not add and any(x["profile"] == profile_id and x["until"] >= end and (method == "timer" or "seal" in x) for x in _locks()):
        raise SocialLockError("It's already locked for longer than that.")
    rec = _record(p, end)
    rec["since"] = min([_since(x) for x in _locks() if x["profile"] == profile_id], default=now)
    if not rec["sites"] and not rec["apps"] and not rec["music"] and not rec["web"] and rec["youtube"] == "open":
        raise SocialLockError("This profile doesn't block anything yet.")
    if method != "timer":
        rec["seal"] = _seal(method, end, max(work, length))
    locks_dir().mkdir(parents=True, exist_ok=True)
    _tidy(now)
    name = f"{datetime.now():%Y%m%d-%H%M%S}-{secrets.token_hex(3)}"
    path = locks_dir() / f"{name}.json"
    core.write_atomic(path, json.dumps(rec, indent=1).encode())
    for _ in range(60):
        if name in (_state().get("locks") or {}):
            return status()
        time.sleep(0.2)
    path.unlink(missing_ok=True)  # or it would start later, by surprise
    raise SocialLockError("The background service didn't answer, so nothing is locked. Try setting up Mac blocking again.")


def _tidy(now: float) -> None:
    """Removes the files of locks that ended more than a day ago. The service has long forgotten them."""
    on = {x["id"] for x in _locks()}
    for f in locks_dir().iterdir():
        try:
            if f.stem not in on and f.is_file() and not f.is_symlink() and f.stat().st_mtime < now - 86400 and (macguard.read(f) or {}).get("until", 0) < now:
                f.unlink()
        except (OSError, TypeError):
            pass


# ------------------------------------------------------------------------------------------------ opening a sealed lock
def _sealed(lock_id: str) -> dict:
    for x in _locks():
        if x["id"] == lock_id and "seal" in x:
            return x
    raise SocialLockError("That lock isn't on any more.")


def _hand_over(lock_id: str, key: bytes) -> None:
    core.write_atomic(locks_dir() / f"{lock_id}.key", json.dumps({"key": key.decode()}).encode())


def _wait_until_over(lock_id: str) -> dict:
    for _ in range(25):
        if lock_id not in (_state().get("locks") or {}):
            break
        time.sleep(0.2)
    return status()


def solve(lock_id: str, do: str = "start") -> dict:
    """"Start Unlocking": this Mac starts (or resumes) solving the lock's puzzle in the background. Or it pauses, stops
    or resets that (see core.halt_solver)."""
    x = _sealed(lock_id)
    if "puzzle" not in x["seal"]:
        raise SocialLockError("This lock has no puzzle. It opens on its date.")
    works, pid = _work(_puzzles(x, _locks()))
    if do == "start":
        core.start_solver(["mac-solve", lock_id], pid)
    else:
        core.halt_solvers(do, works, pid)
    return status()


def run_solver(lock_id: str) -> None:
    x = _sealed(lock_id)
    core.as_solver(_work(_puzzles(x, _locks()))[1], lambda: _solve_all(x))


def _solve_all(x: dict) -> None:
    """One puzzle after the other, also one that's added meanwhile. The keys are handed over together at the end, so the
    progress you see never jumps back."""
    keys: Dict[str, bytes] = {}
    while True:
        todo = [y for y in _puzzles(x, _locks()) if y["id"] not in keys]
        if not todo:
            break
        y = todo[0]
        keys[y["id"]] = core.solve_puzzle(y["seal"]["puzzle"], locks_dir() / f"{y['id']}.progress", lambda *a: None)
    for lock_id, key in keys.items():
        _hand_over(lock_id, key)


def open_due() -> dict:
    """The service opens a date seal by itself. If it can't reach drand but this app can, this helps it along."""
    for x in _locks():
        if "capsule" in x.get("seal", {}) and x["until"] <= time.time():
            _hand_over(x["id"], core.tunlock(x["seal"]["capsule"].encode()))
            _wait_until_over(x["id"])
    return status()
