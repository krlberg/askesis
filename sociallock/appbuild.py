"""Builds Askesis.app from the Swift files in app/ with Apple's own compiler (no Xcode project, no downloads)."""
from __future__ import annotations

import plistlib
import shutil
import subprocess
import tempfile
from pathlib import Path

TARGET = "arm64-apple-macos15.0"


def _run(cmd) -> None:
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(f"{Path(str(cmd[0])).name} failed:\n{(r.stderr or r.stdout).strip()[-1500:]}")


def compile_app(src: Path, out: Path) -> None:
    sources = sorted(p for p in src.glob("*.swift") if p.name != "make_icon.swift")
    _run(["swiftc", "-O", "-whole-module-optimization", "-swift-version", "5", "-parse-as-library", "-target", TARGET, *sources, "-o", out])
    _run(["strip", "-x", out])  # names only a debugger needs: half the size


ENGINE_FILES = ("__init__.py", "__main__.py", "core.py", "clipboard.py", "plain.py", "phone.py", "others.py", "mac.py", "macguard.py", "archive.py", "cli.py", "ui.py", "appbuild.py")

# The engine's launcher inside the app. It handles passwords, so it runs on Apple's Python in isolated mode: no
# settings from the environment and no code from folders other apps can write to. (The puzzle solver, which never
# sees a password, uses a Python with gmpy2 if there is one.)
# No .pyc files are written, so the app bundle (and its signature) never changes after install.
BUNDLE_LAUNCHER = """#!/bin/sh
DIR="$(cd "$(dirname "$0")" && pwd)"
PY=/usr/bin/python3
cd "$DIR" && exec "$PY" -I -B -c 'import runpy, sys; sys.path.insert(0, sys.argv.pop(1)); runpy.run_module("sociallock", run_name="__main__", alter_sys=True)' "$DIR" "$@"
"""


def compile_crypt(src: Path, out: Path) -> None:
    """The small encryption helper the engine calls (Apple's CryptoKit)."""
    out.parent.mkdir(parents=True, exist_ok=True)
    _run(["swiftc", "-O", "-swift-version", "5", "-target", TARGET, src / "VaultCrypto.swift", src / "Crypt/main.swift", "-o", out])
    _run(["codesign", "--force", "--options", "runtime", "--sign", "-", out])


def build(src: Path, app: Path, tle: Path, bundle_id: str = "local.sociallock.app", name: str = "Askesis") -> Path:
    """Builds a self-contained Askesis.app: the window, plus the engine (Python package and drand's
    `tle`) in Contents/Resources/engine. Vaults stay in ~/Library/Application Support."""
    with tempfile.TemporaryDirectory() as t:
        tmp = Path(t)
        compile_app(src, tmp / "SocialLock")
        _run(["swiftc", "-O", "-swift-version", "5", src / "make_icon.swift", "-o", tmp / "make_icon"])
        (tmp / "Faces").mkdir()
        _run([tmp / "make_icon", tmp / "AppIcon.iconset", tmp / "Faces"])
        _run(["iconutil", "-c", "icns", tmp / "AppIcon.iconset", "-o", tmp / "AppIcon.icns"])

        new = app.with_name("." + app.name + ".new")
        shutil.rmtree(new, ignore_errors=True)
        (new / "Contents/MacOS").mkdir(parents=True)
        (new / "Contents/Resources").mkdir(parents=True)
        shutil.copy2(tmp / "SocialLock", new / "Contents/MacOS/SocialLock")
        shutil.copy2(tmp / "AppIcon.icns", new / "Contents/Resources/AppIcon.icns")
        shutil.copytree(tmp / "Faces", new / "Contents/Resources/Faces", ignore=shutil.ignore_patterns("Portrait.*"))  # (that one is for the README)
        logos = sorted((src / "Logos").glob("*.png"))  # each service's own icon, for the account tiles
        if logos:
            (new / "Contents/Resources/Logos").mkdir()
            for f in logos:
                shutil.copy2(f, new / "Contents/Resources/Logos" / f.name)
        plist = {
            "CFBundleName": name, "CFBundleDisplayName": name,
            "CFBundleIdentifier": bundle_id, "CFBundleExecutable": "SocialLock",
            "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "1.12", "CFBundleVersion": "18",
            "CFBundleIconFile": "AppIcon", "NSHighResolutionCapable": True, "LSMinimumSystemVersion": "15.0",
            "LSApplicationCategoryType": "public.app-category.productivity",
            "NSHumanReadableCopyright": "Askesis: training attention by holding back.",
        }
        for f in ("LICENSE", "THIRD-PARTY-LICENSES"):
            if (src.parent.parent / f).exists():
                shutil.copy2(src.parent.parent / f, new / "Contents/Resources" / f)
        engine = new / "Contents/Resources/engine"
        for f in ENGINE_FILES:
            (engine / "sociallock").mkdir(parents=True, exist_ok=True)
            shutil.copy2(src.parent / f, engine / "sociallock" / f)
        (engine / "bin").mkdir()
        shutil.copy2(tle, engine / "bin/tle")
        shutil.copy2(tle.with_name("askesis-tube"), engine / "bin/askesis-tube")
        compile_crypt(src, engine / "bin/askesis-crypt")
        (engine / "sociallock/app/Crypt").mkdir(parents=True)
        for f in ("VaultCrypto.swift", "Crypt/main.swift"):  # sources, for the recovery tool in the backups
            shutil.copy2(src / f, engine / "sociallock/app" / f)
        (engine / "social-lock").write_text(BUNDLE_LAUNCHER)
        (engine / "social-lock").chmod(0o755)
        (new / "Contents/Info.plist").write_bytes(plistlib.dumps(plist))
        # Ad-hoc signature for a locally built app. Hardened runtime: no injected libraries, no debugger attached.
        _run(["codesign", "--force", "--options", "runtime", "--sign", "-", new])
        app.parent.mkdir(parents=True, exist_ok=True)
        if app.exists():
            shutil.rmtree(app)
        new.rename(app)
    return app
