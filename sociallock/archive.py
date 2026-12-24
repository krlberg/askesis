"""The puzzle archive: a copy of the puzzle of every lock, sorted into folders you can open in the Finder.

  Askesis/Archive/Puzzles/Passwords/Instagram/2026-12-24 20.00.11, 7 days.json
  Askesis/Archive/Puzzles/Mac/Deep Work/...
  Askesis/Archive/Puzzles/iPhone/...

It only ever grows: nothing in it is changed or removed. A puzzle here is as sealed as the lock it belongs to; opening
it takes the same computing. Each file says what it's for and how to solve it without Askesis ("how").
"""
from __future__ import annotations

import json
import re
from datetime import datetime
from pathlib import Path
from typing import Iterator, List, Optional, Tuple

from . import core, mac, phone

FOLDER = "Archive/Puzzles"
KNOWN = {"x": "X", "linkedin": "LinkedIn", "tiktok": "TikTok", "proton": "Proton Mail", "social": "All Passwords", "backup": "Tuta"}


def folders() -> List[Path]:
    """This Mac's own first, then the ones you can see: Documents, iCloud Drive, backup folders."""
    return [core.STORE / "archive/Puzzles"] + [r / FOLDER for r in core.roots()]


def _safe(name: str) -> str:
    """A name as a folder name."""
    return re.sub(r"[/:\\\x00-\x1f\x7f]+", "-", name).strip(" .")[:60] or "Lock"


def _length(puzzle: dict) -> str:
    minutes = max(1, round(float(puzzle.get("days") or int(puzzle["T"]) / float(puzzle["rate"]) / 86400) * 1440))
    n, word = (minutes, "minute") if minutes < 60 else (round(minutes / 60), "hour") if minutes < 1440 else (round(minutes / 1440), "day")
    return f"{n} {word}{'' if n == 1 else 's'}"


def _vaults(store: Path, main: dict) -> Iterator[Tuple[str, str, datetime, dict, dict]]:
    for folder in (store, core.STORE / "archive"):
        for d in sorted(folder.iterdir()) if folder.is_dir() else []:
            try:
                puzzle, meta = json.loads((d / "puzzle.json").read_text()), json.loads((d / "vault.json").read_text())
                name = d.name.split("-archived-")[0].split(".previous")[0]
                key = name[len(core.OWN_PREFIX):] if name.startswith(core.OWN_PREFIX) else name
                label = main.get(key, {}).get("label") or KNOWN.get(key) or key.capitalize()
                yield "Passwords", label, datetime.fromisoformat(meta["created"]), puzzle, {
                    "opens": meta.get("unlock_at") if meta.get("round") else None, "vault": name,
                    "holds": f"The private key of the vault “{name}”. The vault itself is in Askesis/Vaults, or in Askesis/Archive once it's locked again."}
            except (OSError, ValueError, KeyError, TypeError):
                continue


def _macs() -> Iterator[Tuple[str, str, datetime, dict, dict]]:
    for f in sorted(mac.locks_dir().glob("*.json")) if mac.locks_dir().is_dir() else []:
        try:
            rec = json.loads(f.read_text())
            seal = rec.get("seal") or {}
            if "puzzle" in seal:
                yield "Mac", rec["name"], datetime.fromtimestamp(rec["created"]), seal["puzzle"], {
                    "opens": datetime.fromtimestamp(rec["until"]).isoformat(timespec="seconds") if "capsule" in seal else None,
                    "holds": "The key that ends this lock."}
        except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError):
            continue


def _phones() -> Iterator[Tuple[str, str, datetime, dict, dict]]:
    for device in phone.DEVICES:
        for rec in phone.records(device):
            try:
                if rec.get("installed"):
                    yield phone.DEVICES[device]["name"], "", datetime.strptime(rec["id"][:15], "%Y%m%d-%H%M%S"), rec["puzzle"], {
                        "opens": datetime.fromtimestamp(rec["until"]).isoformat(timespec="seconds"), "blocks": rec["label"],
                        "holds": "The removal password of this lock."}
            except (KeyError, TypeError, ValueError, OverflowError):
                continue


def _place(home: Path, where: str, made: datetime, puzzle: dict) -> Optional[Path]:
    """The file for a puzzle in this Mac's own archive, or None if it's already there."""
    for n in range(1, 50):
        f = home / where / f"{made:%Y-%m-%d %H.%M.%S}, {_length(puzzle)}{'' if n == 1 else f' ({n})'}.json"
        if not f.exists():
            return f
        try:
            if json.loads(f.read_text())["puzzle"]["n"] == puzzle["n"]:
                return None
        except (OSError, ValueError, KeyError, TypeError):
            pass
    return None


def update(vaults: Path, main: dict) -> None:
    """Adds the puzzles that aren't in the archive yet. `vaults` is where the vaults are, `main` the account list."""
    home, *copies = folders()
    known = _known(home)
    for found in (_vaults(vaults, main), _macs(), _phones()):
        for kind, name, made, puzzle, facts in found:
            try:
                if puzzle["n"] in known:  # kept under the name it had then
                    continue
                f = _place(home, f"{kind}/{_safe(name)}" if name else kind, made, puzzle)
                if f:
                    core.write_atomic(f, json.dumps({"lock": name or f"{kind} lock", "made": made.isoformat(timespec="seconds"),
                                                     **{k: v for k, v in facts.items() if v}, "puzzle": puzzle}, indent=1, ensure_ascii=False).encode())
            except (OSError, ValueError, KeyError, TypeError, ZeroDivisionError):
                continue
    for f in sorted(home.rglob("*.json")):
        for c in copies:
            to = c / f.relative_to(home)
            try:
                if not to.exists():
                    core.write_atomic(to, f.read_bytes())
            except OSError:  # a drive that isn't there, or a folder macOS keeps closed: next time
                continue


def _known(home: Path) -> set:
    out = set()
    for f in home.rglob("*.json"):
        try:
            out.add(json.loads(f.read_text())["puzzle"]["n"])
        except (OSError, ValueError, KeyError, TypeError):
            continue
    return out


def folder() -> Path:
    """The one to show in the Finder: Documents if it's there."""
    home, *copies = folders()
    for d in copies + [home]:
        try:
            d.mkdir(parents=True, exist_ok=True)
            return d
        except OSError:
            continue
    return home
