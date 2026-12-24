"""Locks that other tools hold. Askesis shows them and can work on their puzzles, but it can't change or open them.

`other-locks.json`, next to the app's own data, lists them. It's yours to write, and nothing is shown without it:

  [{"tab": "mac", "name": "Tor Browser", "text": "Closes when it opens",
    "service": "com.example.guard",                       or "file": "/a/file/that/exists/while/it's/on"
    "puzzle": "/path/puzzle.json", "progress": "/path/progress.json"}]

"tab" is mac, iphone or ipad. "service" is a background service of this Mac. Of a puzzle only its length, its date and
the number to compute with are used (`days`, `rate`, `created`, `T`, `n`), never what it holds.

With "progress", the app can start the puzzle. The work is saved there the way focuslock.py does it (`n`, `done`, `x`),
so the tool that made the lock can open it as soon as the puzzle is solved.
"""
from __future__ import annotations

import hashlib
import json
import re
import subprocess
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Optional, Tuple

from . import core
from .core import SocialLockError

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
    if e.get("progress") and _computable(p):
        progress, pid = _files(e)
        out["can_solve"] = True
        out["solving"] = pid.exists() and core.solver_running(pid)
        done = core.puzzle_progress(p, progress)
        if done is not None:
            out["progress"] = min(1.0, max(0.0, float(done)))
            out["timer"] = core.puzzle_timer(p, progress, out["solving"])
    return out


def _computable(p: dict) -> bool:
    try:
        return int(p["n"]) > 1 and int(p["T"]) > 0
    except (KeyError, TypeError, ValueError, OverflowError):
        return False


def _files(e: dict) -> Tuple[Path, Path]:
    """Where a puzzle's progress is, and the file its solver holds. Two devices can share one puzzle, so one solver."""
    progress = Path(str(e["progress"])).expanduser()
    return progress, core.STORE / "other-solvers" / (hashlib.sha256(str(progress.resolve()).encode()).hexdigest()[:16] + ".pid")


def listed(tab: str) -> List[dict]:
    return [dict(_puzzle(e), id=k, name=e["name"][:60], text=str(e.get("text") or "")[:160], on=_on(e))
            for k, e in _entries().items() if e["tab"] == tab][:20]


def _entries() -> Dict[str, dict]:
    found = _json(_file())
    return {f"{e['tab']}-{i}": e for i, e in enumerate(found if isinstance(found, list) else [])
            if isinstance(e, dict) and isinstance(e.get("tab"), str) and isinstance(e.get("name"), str)}


# ------------------------------------------------------------------------------------------------ working on a puzzle
def _workable(lock_id: str) -> Tuple[dict, Path, Path]:
    e = _entries().get(lock_id) or {}
    p = _json(e.get("puzzle")) if e.get("puzzle") and e.get("progress") else None
    if not isinstance(p, dict) or not _computable(p):
        raise SocialLockError("Askesis can't work on that lock's puzzle.")
    return (p, *_files(e))


def solve(lock_id: str, do: str = "start") -> None:
    """Starts (or resumes) the puzzle in the background, or pauses, stops or resets it (see core.halt_solver)."""
    p, progress, pid = _workable(lock_id)
    if do != "start":
        core.halt_solver(do, p, progress, pid)
    elif (core.puzzle_progress(p, progress) or 0) < 1:
        pid.parent.mkdir(parents=True, exist_ok=True)
        core.start_solver(["other-solve", lock_id], pid)


def run_solver(lock_id: str) -> None:
    p, progress, pid = _workable(lock_id)
    core.as_solver(pid, lambda: core.work_on_puzzle(p, progress, lambda *a: None))
