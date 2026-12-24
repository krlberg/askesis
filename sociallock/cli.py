"""social-lock: hand over your social-media logins until a date you choose.

Commands
  social-lock init --until 2027-02-01        make the vault (or --days 30). Opens on that date, not before.
  social-lock add ACCOUNT --login NAME       make a new password for ACCOUNT, seal it, then put it on the
                                             clipboard just long enough to paste into "change password"
  social-lock paste ACCOUNT                  seal whatever text is on the clipboard (e.g. a recovery phrase)
                                             under ACCOUNT, then clear the clipboard
  social-lock status                         unlock date, time left, what's sealed, backup copies
  social-lock open                           on/after the date: copy each password (or --show to print)
  social-lock relock --days 30               after opening: new vault for a new period; then `add` each
                                             account again (it hands you the current password first)
  social-lock forget-previous                delete the old vault once every account has a new password
  social-lock sync                           re-copy the vault to ~/Documents and iCloud Drive
  social-lock ui                             open the Askesis app
  social-lock install                        copy the tool to its permanent folder (+ /Applications/Askesis.app)

Options
  --vault NAME       another vault (default: social)
  --vault-dir PATH   use the vault in PATH (e.g. a copy in iCloud Drive)
  --puzzle           (open) use the slow backup door instead of drand
  --wait SECONDS     (add) clear the clipboard after this long even without Enter (default 180)
"""
from __future__ import annotations

import argparse
import getpass
import os
import select
import shutil
import subprocess
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path

from . import clipboard
from . import core
from .core import SocialLockError, TooEarly, Vault, fmt_left, fmt_time


def say(msg: str = "") -> None:
    print(msg, flush=True)


def wait_enter(prompt: str, timeout: float | None = None) -> bool:
    """True if Enter was pressed, False on timeout."""
    print(prompt, end="", flush=True)
    if timeout is None or not sys.stdin.isatty():
        sys.stdin.readline()
        return True
    ready, _, _ = select.select([sys.stdin], [], [], timeout)
    if ready:
        sys.stdin.readline()
        return True
    print()
    return False


def ask(prompt: str) -> str:
    print(prompt, end="", flush=True)
    return sys.stdin.readline().strip().lower()


def parse_when(args) -> float:
    if args.days is not None:
        return time.time() + float(args.days) * 86400
    if not args.until:
        sys.exit("Say when it opens: --until 2027-02-01 (09:00 that day) or --until '2027-02-01 18:30', or --days 30")
    for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
        try:
            dt = datetime.strptime(args.until.strip(), fmt)
            if fmt == "%Y-%m-%d":
                dt = dt.replace(hour=9)
            return dt.timestamp()
        except ValueError:
            pass
    sys.exit("Couldn't read the date. Use 2027-02-01 or '2027-02-01 18:30'.")


def describe_copies(v: Vault, copies) -> str:
    want = core.copy_dirs(v.name)
    return f"Saved on this Mac + {len(copies)} of {len(want)} backup copies verified" + (
        "" if len(copies) == len(want) else "  (run `status` to see which one is missing)")


def get_vault(args) -> Vault:
    if args.vault_dir:
        p = Path(args.vault_dir).expanduser().resolve()
        name = p.name.replace("SocialLock vault - ", "") if p.name.startswith("SocialLock vault - ") else args.vault
        return Vault(core.check_name(name.split(".")[0]), p)
    return Vault(args.vault)


def need_vault(v: Vault) -> None:
    if not v.exists:
        sys.exit(f"No vault {v.name!r} yet. Make one: social-lock init --until YYYY-MM-DD")


# ----------------------------------------------------------------------------------- commands
def cmd_init(v: Vault, args) -> None:
    ts = None if args.method == "puzzle" else parse_when(args)
    if ts:
        say(f"Making vault {v.name!r} that opens {fmt_time(ts)} ({fmt_left(ts - time.time())} from now).")
    say("Checking drand, making keys and the slow backup puzzle (takes a few seconds)...")
    v.create(ts, args.puzzle_days, method=args.method)
    copies = v.mirror()
    say(f"Done. Opens {fmt_time(v.unlock_ts())}. {describe_copies(v, copies)}.")
    say("Next: social-lock add ACCOUNT --login NAME   (one account at a time)")


def cmd_add(v: Vault, args) -> None:
    need_vault(v)
    account = core.check_name(args.account)
    acc = v.accounts.get(account, {})
    login = args.login if args.login is not None else acc.get("login") or None
    site = args.site if args.site is not None else acc.get("site") or None
    current = None
    if v.previous.path.exists() and account in v.previous.accounts:
        try:
            current = v.previous.current_password(account)
        except SocialLockError as e:
            say(f"(Couldn't get the current password from the previous vault: {e})")

    say(f"Account: {account}" + (f"   login: {login}" if login else "") + (f"   site: {site}" if site else ""))
    say("Before you start: on the site, open the 'change password' page and stay logged in there.")
    say("If the browser offers to save or suggest a password, choose Never / Not now.\n")
    if ask("Ready? Type y to make and seal the new password: ") not in ("y", "yes"):
        sys.exit("Nothing changed.")

    entry_id, pw = v.new_password(account, login, site, args.length)
    copies = v.mirror()
    say(f"Sealed as {entry_id} before use. {describe_copies(v, copies)}.")

    try:
        if current:
            wait_enter("\nPress Enter to copy your CURRENT password (for the 'current/old password' field)... ")
            clipboard.copy_secret(current)
            current = None
            wait_enter("Paste it, then press Enter here... ", args.wait)
        wait_enter("\nPress Enter to copy the NEW password... ")
        clipboard.copy_secret(pw)
        del pw
        pressed = wait_enter(f"Paste it into the new-password field (and 'confirm' if asked), tick 'log out of other "
                             f"devices' if offered, save,\nthen press Enter here (the clipboard clears itself after "
                             f"{int(args.wait)} s)... ", args.wait)
    finally:
        clipboard.clear()
    say("Clipboard cleared." if pressed else "Time's up: clipboard cleared. Run `add` again if you didn't finish.")

    answer = ask("Did the site accept the new password? (yes/no): ")
    ok = answer in ("y", "yes")
    v.confirm(entry_id, ok)
    v.mirror()
    if ok:
        say(f"{account} is locked until {fmt_time(v.unlock_ts())}.")
        say("If the browser or iCloud Passwords saved it anyway, delete it there now (Passwords app / browser settings).")
    else:
        say("Kept the sealed password anyway (in case it did get set). Run `add` again to try once more;"
            " every sealed password is shown on opening, newest first.")
    left = v.pending_relock()
    if v.previous.path.exists():
        if left:
            say(f"Still to re-lock: {', '.join(left)}")
        elif v.finish_relock_if_done():
            say("Every account has a new password: the previous vault was deleted.")


def cmd_paste(v: Vault, args) -> None:
    need_vault(v)
    text = clipboard.read_text()
    if not text.strip():
        sys.exit("The clipboard is empty: copy the text first (e.g. the recovery phrase), then run this again.")
    entry_id = v.seal_secret(args.account, text.strip(), kind=args.label or "text")
    clipboard.clear()
    copies = v.mirror()
    say(f"Sealed {len(text.strip())} characters as {entry_id} and cleared the clipboard. {describe_copies(v, copies)}.")
    say("If you saved that text anywhere else (screenshot, file, notes), delete it.")


def cmd_status(v: Vault, args) -> None:
    need_vault(v)
    s = v.status()
    say(f"Vault:      {s['name']}  ({s['path']})")
    if s["open"]:
        say(f"Opens:      {s['unlock_at']}  -> OPEN NOW (social-lock open)")
    else:
        say(f"Opens:      {s['unlock_at']}  ({fmt_left(s['left'])} left)")
    if not s["accounts"]:
        say("Accounts:   (none yet: social-lock add ACCOUNT --login NAME)")
    for a, info in s["accounts"].items():
        bits = []
        if info["passwords"]:
            bits.append(f"{info['passwords']} password" + ("s" if info["passwords"] > 1 else ""))
        if info["other"]:
            bits.append(f"{info['other']} other")
        state = "locked" if info["confirmed"] else ("sealed, NOT confirmed on the site" if bits else "waiting for `add`")
        say(f"  {a:<12} {info['login'] or '':<28} {', '.join(bits) or '-':<20} {state}")
    for c in s["copies"]:
        say(f"Copy:       {c['path']}  ({c['state']}" + (f", iCloud: {c['icloud']}" if c.get("icloud") else "") + ")")
    if s["pending_relock"]:
        say(f"Re-lock:    still to do: {', '.join(s['pending_relock'])}")
    if s["previous"] and not s["pending_relock"]:
        say("Previous:   old vault still kept (social-lock forget-previous once all new passwords work)")
    if s["puzzle_progress"] is not None:
        say(f"Backup puzzle: {s['puzzle_progress']:.3%} solved")


def cmd_open(v: Vault, args) -> None:
    need_vault(v)

    def report(frac, rate, left):
        print(f"\r  {frac:8.4%} done, about {timedelta(seconds=int(left))} left   ", end="", flush=True)

    try:
        if args.puzzle:
            say("Solving the backup puzzle (Ctrl+C pauses; run again to resume)...")
        data = v.open(use_puzzle=args.puzzle, report=report)
    except TooEarly as e:
        sys.exit(f"Not yet. Opens {fmt_time(e.unlock_ts)} ({fmt_left(e.unlock_ts - time.time())} left).")
    except KeyboardInterrupt:
        sys.exit("\nPaused. Progress is saved.")
    if args.puzzle:
        say()
    say(f"Vault {v.name!r} is open.\n")
    try:
        for account, info in data.items():
            say(f"{account}" + (f"  login: {info['login']}" if info["login"] else "") +
                (f"  site: {info['site']}" if info["site"] else ""))
            if not info["secrets"]:
                say("  (nothing sealed)")
            for i, s in enumerate(info["secrets"]):
                tag = s["kind"] + (" (newest)" if i == 0 else "") + ("" if s.get("confirmed") else " - not confirmed")
                if str(s["value"]).startswith(core.WRAPPED) and not args.show:
                    say(f"  {tag}: also needs Touch ID or your recovery key. Open it in Askesis.")
                elif args.show:
                    say(f"  {tag}: {s['value']}")
                else:
                    wait_enter(f"  {tag}: press Enter to copy... ")
                    clipboard.copy_secret(s["value"])
            say()
    finally:
        if not args.show:
            wait_enter("Press Enter to clear the clipboard... ")
            clipboard.clear()
    say("To lock again for a new period:  social-lock relock --days N   (then `add` each account)")


def cmd_solve(v: Vault, args) -> None:
    """Solves a vault's puzzle in the background (the app starts this for puzzle-sealed vaults). Resumable."""
    need_vault(v)
    core.as_solver(v.solver_pid_file, lambda: v.private_key(use_puzzle=True, report=lambda *a: None))


def cmd_mac_solve(v: Vault, args) -> None:
    """Solves the puzzle of a sealed Mac lock in the background. Resumable."""
    from . import mac
    mac.run_solver(args.account or "")


def cmd_other_solve(v: Vault, args) -> None:
    """Works on the puzzle of a lock another tool holds, in the background. Resumable. It opens nothing."""
    from . import others
    others.run_solver(args.account or "")


def cmd_relock(v: Vault, args) -> None:
    need_vault(v)
    ts = None if args.method == "puzzle" else parse_when(args)
    try:
        v.relock(ts, args.puzzle_days, args.method if args.method != "both" else None)
    except TooEarly as e:
        sys.exit(f"Not yet: the current vault opens {fmt_time(e.unlock_ts)}.")
    copies = v.mirror()
    say(f"New vault opens {fmt_time(v.unlock_ts())}. {describe_copies(v, copies)}.")
    left = v.pending_relock()
    if left:
        say("Now give each account a new password (it hands you the current one first):")
        for a in left:
            say(f"  social-lock add {a}")


def cmd_phone_solve(v: Vault, args) -> None:
    """Backup for an iPhone or iPad lock that didn't end and drand is gone: solves its puzzle. Resumable."""
    from . import phone
    say("Solving (Ctrl+C pauses; run again to resume)...")
    try:
        pw = phone.solve(args.account or "", lambda f, r, left: print(f"\r  {f:8.4%} done, about {timedelta(seconds=int(left))} left   ", end="", flush=True))
    except KeyboardInterrupt:
        sys.exit("\nPaused. Progress is saved.")
    say(f"\nRemoval password: {pw}")


def cmd_forget_previous(v: Vault, args) -> None:
    if not v.previous.path.exists():
        say("There's no previous vault.")
        return
    if ask("Delete the previous vault (old passwords)? Type yes: ") == "yes":
        v.forget_previous()
        say("Deleted.")


def cmd_sync(v: Vault, args) -> None:
    need_vault(v)
    v.write_readme()
    say(describe_copies(v, v.mirror()) + ".")


def cmd_ui(v: Vault, args) -> None:
    app = app_location()
    if not app.exists():
        sys.exit("The app isn't installed yet: run  social-lock install")
    subprocess.run(["open", str(app)])


def cmd_bridge(v: Vault, args) -> None:
    from . import ui
    ui.run_bridge(v, wait=args.wait)


def app_location() -> Path:
    """/Applications like any other app (it's writable for admin users), else ~/Applications."""
    system = Path("/Applications")
    return (system if os.access(system, os.W_OK) else Path.home() / "Applications") / "Askesis.app"


def build_app(dest: Path) -> Path:
    """Compiles the Askesis app (Swift, no downloads), with the engine inside it."""
    from . import appbuild
    app = appbuild.build(Path(__file__).resolve().parent / "app", app_location(), tle=dest / "bin/tle")
    for old in (Path.home() / "Applications" / "Social Lock.app", Path("/Applications/Social Lock.app"),
                Path.home() / "Applications" / "Askesis.app"):  # earlier names and places (the app only; no data)
        if old != app and old.exists():
            shutil.rmtree(old, ignore_errors=True)
    return app


def cmd_install(v: Vault, args) -> None:
    dest = core.STORE
    src = Path(__file__).resolve().parent
    files = ["__init__.py", "__main__.py", "core.py", "clipboard.py", "plain.py", "phone.py", "others.py", "mac.py", "macguard.py", "archive.py", "cli.py", "ui.py", "appbuild.py", "app/Crypt/main.swift"]
    files += [str(p.relative_to(src)) for p in sorted((src / "app").glob("*.swift"))]
    files += [str(p.relative_to(src)) for p in sorted((src / "app" / "Logos").glob("*.png"))]
    for old in ("ui.html", "app/SocialLock.swift"):  # the old web-view window
        (dest / "sociallock" / old).unlink(missing_ok=True)
    for f in files:
        core.write_atomic(dest / "sociallock" / f, (src / f).read_bytes())
    tle = core.tle_path()
    if Path(tle).resolve() != (dest / "bin/tle").resolve():
        (dest / "bin").mkdir(parents=True, exist_ok=True)
        shutil.copy2(tle, dest / "bin/tle")
    tube = src.parent / "bin/askesis-tube"
    if tube.resolve() != (dest / "bin/askesis-tube").resolve():
        core.write_atomic(dest / "bin/askesis-tube", tube.read_bytes())
        (dest / "bin/askesis-tube").chmod(0o755)
    from . import appbuild
    appbuild.compile_crypt(src / "app", dest / "bin/askesis-crypt")
    launcher = dest / "social-lock"
    launcher.write_text(LAUNCHER)
    launcher.chmod(0o755)
    say("Building the Askesis app...")
    app = build_app(dest)
    say(f"Installed. Open {app} (or Spotlight: Askesis), or in Terminal:\n  \"{launcher}\" status")


LAUNCHER = """#!/bin/sh
# social-lock launcher: uses a Python with gmpy2 if there is one (faster puzzles), else macOS's own.
DIR="$(cd "$(dirname "$0")" && pwd)"
PY="$DIR/../focuslock/venv/bin/python"
[ -x "$PY" ] || PY=/usr/bin/python3
cd "$DIR" && exec "$PY" -m sociallock "$@"
"""


def main(argv=None) -> None:
    p = argparse.ArgumentParser(prog="social-lock", add_help=False)
    p.add_argument("command", nargs="?")
    p.add_argument("account", nargs="?")
    p.add_argument("--vault", default="social")
    p.add_argument("--vault-dir")
    p.add_argument("--until")
    p.add_argument("--days", type=float)
    p.add_argument("--puzzle-days", type=float)
    p.add_argument("--method", choices=core.METHODS, default="both")
    p.add_argument("--login")
    p.add_argument("--site")
    p.add_argument("--label")
    p.add_argument("--length", type=int, default=24)
    p.add_argument("--wait", type=float, default=180)
    p.add_argument("--show", action="store_true")
    p.add_argument("--puzzle", action="store_true")
    p.add_argument("--no-browser", action="store_true")
    p.add_argument("-h", "--help", action="store_true")
    args = p.parse_args(argv)
    if args.help or not args.command or args.command == "help":
        print(__doc__)
        return
    cmds = {"init": cmd_init, "add": cmd_add, "paste": cmd_paste, "status": cmd_status, "open": cmd_open,
            "relock": cmd_relock, "forget-previous": cmd_forget_previous, "sync": cmd_sync,
            "install": cmd_install, "ui": cmd_ui, "bridge": cmd_bridge, "solve": cmd_solve, "phone-solve": cmd_phone_solve, "mac-solve": cmd_mac_solve, "other-solve": cmd_other_solve}
    if args.command not in cmds:
        sys.exit(f"Unknown command {args.command!r}. Try: social-lock help")
    if args.command in ("add", "paste") and not args.account:
        sys.exit(f"Usage: social-lock {args.command} ACCOUNT   (e.g. instagram, proton)")
    args.length = max(16, min(args.length, 64))
    try:
        cmds[args.command](get_vault(args), args)
    except SocialLockError as e:
        sys.exit(f"Error: {e}")
