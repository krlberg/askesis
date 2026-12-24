"""Locks that other tools hold, only to show them. Askesis can't change or open them.

`other-locks.json`, next to the app's own data, lists them. It's yours to write, and nothing is shown without it:

  [{"tab": "mac", "name": "Tor Browser", "text": "Closes when it opens",
    "service": "com.example.guard",                       or "file": "/a/file/that/exists/while/it's/on"
    "puzzle": "/path/puzzle.json", "progress": "/path/progress.json"}]

"tab" is mac, iphone or ipad. "service" is a background service of this Mac. Of a puzzle only its length and its date
are used (`days`, `created`, `T`, `n`), and of the progress how far it got (`done`, `n`).
"""
from __future__ import annotations

import json
import re
import subprocess
from datetime import datetime
from pathlib import Path
from typing import List, Optional

from . import core

LABEL = re.compile(r"[A-Za-z0-9._-]{1,120}")
MOST = 1_000_000  # bytes; anything bigger isn't one of these files


def _file():
    return core.STORE / "other-locks.json"


def _json(path: object):
    try:
        p = Path(str(path)).expanduser()
        return json.loads(p.read_text()) if p.is_file() and p.stat().st_size < MOST else None
    except (OSError, ValueError):
        return None


def _on(e: dict) -> Optional[bool]:
    """Whether it's on, or None if this Mac can't tell (a lock on another device)."""
    if LABEL.fullmatch(str(e.get("service") or "")):
        try:
            return subprocess.run(["/bin/launchctl", "print", f"system/{e['service']}"], capture_output=True, timeout=5).returncode == 0
        except (OSError, subprocess.SubprocessError):
            return None
    if e.get("file"):
        try:
            return Path(str(e["file"])).expanduser().exists()
        except OSError:
            return None
    return None


def _puzzle(e: dict) -> dict:
    p = _json(e.get("puzzle")) if e.get("puzzle") else None
    if not isinstance(p, dict):
        return {}
    out: dict = {}
    try:
        days = float(p.get("days") or int(p["T"]) / float(p["rate"]) / 86400)
        if 0 < days < 36600:
            out["puzzle"] = days * 86400
    except (KeyError, TypeError, ValueError, ZeroDivisionError, OverflowError):
        return {}
    try:
        out["since"] = datetime.fromisoformat(str(p["created"])).timestamp()
    except (KeyError, ValueError, OverflowError, OSError):
        pass
    done = core.puzzle_progress(p, Path(str(e["progress"])).expanduser()) if e.get("progress") else None
    if done is not None:
        out["progress"] = min(1.0, max(0.0, float(done)))
    return out


def listed(tab: str) -> List[dict]:
    found = _json(_file())
    out = []
    for i, e in enumerate(found if isinstance(found, list) else []):
        if not isinstance(e, dict) or e.get("tab") != tab or not isinstance(e.get("name"), str):
            continue
        out.append(dict(_puzzle(e), id=f"{tab}-{i}", name=e["name"][:60], text=str(e.get("text") or "")[:160], on=_on(e)))
    return out[:20]
