"""Tests the engine the way it's compiled into the app: it uses the compiled files, never an outdated one, and still
runs without them or somewhere else. Throwaway folders. Run: python3 tests/test_compiled.py"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="askesis-compiled-test-")).resolve()
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT))
from sociallock import appbuild  # noqa: E402

n = 0


def ok(cond, what):
    global n
    if not cond:
        raise SystemExit(f"FAIL: {what}")
    n += 1
    print(f"  ok  {what}")


def answer(engine: Path):
    env = {"HOME": str(TMP / "home"), "PATH": "/usr/bin:/bin", "SOCIALLOCK_STORE": str(TMP / "store"), "SOCIALLOCK_COPY_DIRS": str(TMP / "copy"),
           "SOCIALLOCK_SAVED_DIRS": str(TMP / "saved"), "SOCIALLOCK_PASTEBOARD": f"askesis-compiled-test-{os.getpid()}", "SOCIALLOCK_NO_NOTIFY": "1"}
    r = subprocess.run(["/bin/sh", str(engine / "social-lock"), "bridge"], input='{"id": 1, "path": "status", "body": {}}\n',
                       capture_output=True, text=True, env=env, timeout=60)
    line = r.stdout.splitlines()[0] if r.stdout else "{}"
    return json.loads(line).get("ok") is True, r.stderr


def files(d: Path):
    return {str(p.relative_to(d)): p.read_bytes() for p in d.rglob("*") if p.is_file()}


try:
    engine = TMP / "My Apps/engine"
    (engine / "sociallock").mkdir(parents=True)
    (TMP / "home").mkdir()
    for f in appbuild.ENGINE_FILES:
        shutil.copy2(ROOT / "sociallock" / f, engine / "sociallock" / f)
    (engine / "social-lock").write_text(appbuild.BUNDLE_LAUNCHER)
    appbuild.compile_engine(engine, str(engine))
    before = files(engine)
    ok(answer(engine)[0], "the compiled engine answers")

    # Which modules came from the cache, asked of the interpreter itself
    seen = subprocess.run(["/usr/bin/python3", "-I", "-B", "-v", "-X", f"pycache_prefix={engine / 'cache'}", "-c",
                           "import sys; sys.path.insert(0, sys.argv[1]); import sociallock.ui, sociallock.cli, http.server", str(engine)],
                          capture_output=True, text=True).stderr
    slow = [line.split()[2] for line in seen.splitlines() if line.startswith("# code object from") and ".pyc" not in line]
    ok("matches" in seen and not slow, f"nothing is compiled again at every start {slow}")

    src = engine / "sociallock/others.py"
    text = src.read_text()
    src.write_text(text + "\nimport sys\nprint('the new source', file=sys.stderr)\n")
    good, err = answer(engine)
    ok(good and "the new source" in err, "a source file that changed wins from its compiled one")
    src.write_text(text)
    ok(files(engine) == before, "running it writes nothing into the app")

    moved = TMP / "elsewhere"
    shutil.copytree(engine, moved)
    ok(answer(moved)[0], "it runs from another folder")
    shutil.rmtree(moved / "cache")
    ok(answer(moved)[0], "it runs without the compiled files")

    release = TMP / "release"
    shutil.copytree(engine / "sociallock", release / "sociallock")
    appbuild.compile_engine(release)
    made = files(release / "cache")
    ok(any(p.startswith("Applications/Askesis.app/") for p in made), "a release is compiled for the Applications folder")
    ok(not any(str(TMP).encode() in b or str(Path.home()).encode() in b for b in made.values()), "no folder of the Mac that built it is in there")
    print(f"\nAll {n} checks passed.")
finally:
    shutil.rmtree(TMP, ignore_errors=True)
