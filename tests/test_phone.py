"""Tests iPhone locks up to the phone's door: the profile, the sealed way back in, and the link. Throwaway folders;
whether iOS obeys the profile can only be tested on a supervised iPhone. Run: python3 tests/test_phone.py"""
import json
import os
import plistlib
import sys
import tempfile
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="askesis-phone-test-"))
os.environ.update(SOCIALLOCK_STORE=str(TMP / "store"), SOCIALLOCK_COPY_DIRS=os.pathsep.join([str(TMP / "docs"), str(TMP / "cloud")]),
                  SOCIALLOCK_PUZZLE_T="300000", SOCIALLOCK_TLE=str(ROOT / "bin/tle"), SOCIALLOCK_PHONE_TEST="1", PYTHONDONTWRITEBYTECODE="1")
sys.path.insert(0, str(ROOT))
from sociallock import core, phone  # noqa: E402
n = 0


def ok(cond, what):
    global n
    if not cond:
        raise SystemExit(f"FAIL: {what}")
    n += 1
    print(f"  ok  {what}")


def refused(f, *a, **k):
    try:
        f(*a, **k)
    except core.SocialLockError as e:
        return str(e)
    return ""


def get(url):
    try:
        with urllib.request.urlopen(url, timeout=10) as r:
            return r.status, r.headers.get("Content-Type"), r.read()
    except urllib.error.HTTPError as e:
        return e.code, "", e.read()
    except urllib.error.URLError:
        return 0, "", b""


def local(url):
    return "http://127.0.0.1:" + url.split(":", 2)[2]


def main():
    ok("Set up" in refused(phone.make, ["instagram"], "", 900), "no lock before the iPhone is set up")
    phone.set_ready(True)
    ok(refused(phone.make, [], "", 900) and refused(phone.make, ["nope"], "", 900), "needs something real to block")
    ok(refused(phone.make, ["x"], "", 60) and refused(phone.make, ["x"], "", 31 * 86400) and refused(phone.make, ["x"], "", float("nan")), "length limits hold")
    ok(phone.clean_sites("https://www.News.example.com/a?b, foo.org") == ["news.example.com", "foo.org"], "websites are tidied")
    ok(refused(phone.clean_sites, "not a site") and refused(phone.clean_sites, "a.b<c>.com"), "and nonsense is refused")
    duo = {"id": "com.duolingo.DuolingoMobile", "name": " Duolingo\n"}
    ok(phone.clean_apps([duo, duo]) == [{"id": duo["id"], "name": "Duolingo"}], "an app you typed is tidied, and counted once")
    ok(refused(phone.clean_apps, [{"id": "no dots", "name": "X"}]) and refused(phone.clean_apps, [{"id": "a.b<c>", "name": "X"}])
       and refused(phone.clean_apps, [{"id": "com.apple.Preferences", "name": "Settings"}]), "nonsense and the Settings app are refused")
    tl = core.tlock
    core.tlock = lambda *a, **k: (_ for _ in ()).throw(core.SocialLockError("could not reach drand"))
    ok("drand" in refused(phone.make, ["x"], "", 900) and not phone.records() and not phone._links, "drand unreachable: no lock is made")
    core.tlock = tl
    test = core.drand_selftest
    core.drand_selftest = lambda: time.sleep(0.3) or (_ for _ in ()).throw(core.SocialLockError("could not reach drand"))
    ok("drand" in refused(phone.make, ["x"], "", 900) and not phone.records() and not phone._links, "nor when that only turns out at the very end")
    core.drand_selftest = test

    before = time.time()
    s = phone.make(["instagram", "reddit"], "example.com", 900, True)
    lock, link = s["locks"][0], s["link"]
    ok(lock["state"] == "waiting" and before + 899 <= lock["until"] <= time.time() + 904, "a 15-minute lock, waiting for the iPhone")
    copies = [TMP / "store/phone-locks", TMP / "docs/Askesis/iPhone", TMP / "cloud/Askesis/iPhone"]
    ok(all((d / f"{lock['id']}.json").exists() for d in copies), "its way back in is saved in all three places")
    url = local(link["url"])
    code, _, page = get(url)
    ok(code == 200 and b"Download Lock" in page and b"Instagram" in page, "the iPhone's page opens")
    code, ctype, raw = get(url + "Askesis.mobileconfig")
    ok(code == 200 and ctype == "application/x-apple-aspen-config" and phone.status()["link"]["fetched"], "and hands over the profile")
    p = plistlib.loads(raw)
    parts = {c["PayloadType"]: c for c in p["PayloadContent"]}
    r = parts["com.apple.applicationaccess"]
    ok(r["blockedAppBundleIDs"] == ["com.burbn.instagram", "com.reddit.Reddit"] and r["allowAppInstallation"] is False
       and r["forceAutomaticDateAndTime"] is True, "it blocks the apps, the App Store and clock changes")
    ok("https://www.example.com" in parts["com.apple.webcontent-filter"]["DenyListURLs"]
       and "https://reddit.com" in parts["com.apple.webcontent-filter"]["DenyListURLs"], "and the websites")
    ok(abs(p["RemovalDate"].replace(tzinfo=timezone.utc).timestamp() - lock["until"]) < 1.1, "it removes itself at the end time (UTC)")
    pw = parts["com.apple.profileRemovalPassword"]["RemovalPassword"]
    ok(len(pw) == 24 and not any(pw in f.read_text() for f in TMP.rglob("*") if f.is_file()), "its removal password is in no file")
    ok("Not yet" in refused(phone.removal_password, lock["id"]), "and nobody gets it early")
    rec = phone._get(lock["id"])
    ok(core.capsule_round(rec["capsule"].encode()) == rec["round"] and core.round_time(rec["round"]) >= lock["until"], "drand holds it until the end")
    ok(refused(core.tunlock, rec["capsule"].encode()), "drand itself refuses it now")
    ok(phone.solve(lock["id"], lambda *a: None) == pw, "the backup puzzle gives the same password")

    os.environ.pop("SOCIALLOCK_PHONE_TEST")
    code, _, body = get(url + "Askesis.mobileconfig")
    ok(code == 403 and pw.encode() not in body, "this Mac itself can't fetch it")
    os.environ["SOCIALLOCK_PHONE_TEST"] = "1"
    ok(get(url.replace(url.split("/")[3], "wrong"))[0] == 404, "a wrong link gets nothing")
    ok(refused(phone.make, ["x"], "", 900), "no second lock while one is waiting")
    phone.confirm(lock["id"])
    ok(phone.status()["locks"][0]["state"] == "on" and phone.status()["link"] is None and get(url)[0] == 0, "installed: it's on, and the link is closed")
    ok("already on" in refused(phone.make, ["x"], "", 900) and refused(phone.discard, lock["id"]), "a lock that's on can't be doubled or dropped")

    # A finished lock: same record, with a drand time that has passed.
    past = core.round_at(time.time()) - 20
    rec = dict(phone._get(lock["id"]), until=core.round_time(past), round=past, capsule=core.tlock(b"removal-pw", past, force=True).decode())
    phone._save(rec)
    good, core.ENDPOINTS, core._good_endpoint = core.ENDPOINTS, ["http://127.0.0.1:9/"] + core.ENDPOINTS, ""
    ok(core.tunlock(rec["capsule"].encode()) == b"removal-pw", "a drand server that's down doesn't stop it: the next one is asked")
    core.ENDPOINTS = good
    ok(phone.status()["locks"][0]["state"] == "ended" and phone.removal_password(lock["id"]) == "removal-pw", "after the end, the removal password opens")
    for f in (TMP / "store/phone-locks").iterdir():
        f.unlink()
    ok(phone.removal_password(lock["id"]) == "removal-pw", "also on a new Mac, from a copy")
    s = phone.make(["mail"], "", 1200)
    new = s["locks"][0]["id"]
    s = phone.discard(new)
    ok(all(x["id"] != new for x in s["locks"]) and phone._get(new)["capsule"], "not installed: off the list, but its way back in is kept")
    (TMP / "docs/Askesis/iPhone/broken.json").write_text("{")
    (TMP / "docs/Askesis/iPhone/odd.json").write_text(json.dumps({"id": "../x", "until": 1, "capsule": "x", "label": "x"}))
    ok(len(phone.status()["locks"]) == 1, "damaged files are skipped")
    # The iPad: the same, with its own setup, locks and link.
    ok("Set up the iPad" in refused(phone.make, ["x"], "", 900, device="ipad") and refused(phone.make, ["x"], "", 900, device="toaster"), "the iPad has its own setup")
    phone.set_ready(True, "ipad")
    a = phone.make(["x"], "", 1200)
    b = phone.make(["instagram"], "", 1500, device="ipad")
    ok([x["label"] for x in b["locks"]] == ["Instagram"] and phone.status()["locks"][0]["label"] == "X", "each has its own list")
    ok(a["link"]["url"] != b["link"]["url"] and phone.status()["link"] and phone.status("ipad")["link"], "and its own link, at the same time")
    page = get(local(b["link"]["url"]))[2]
    ok(b"Lock this iPad" in page and b"iPhone" not in page, "the iPad's page is about the iPad")
    prof = plistlib.loads(get(local(b["link"]["url"]) + "Askesis.mobileconfig")[2])
    ok(prof["PayloadIdentifier"].startswith("local.askesis.ipad."), "and so is its profile")
    ident = b["locks"][0]["id"]
    ok(all((d / f"{ident}.json").exists() for d in (TMP / "store/ipad-locks", TMP / "docs/Askesis/iPad", TMP / "cloud/Askesis/iPad")), "its way back in is saved in all three places")
    t0 = time.time()
    s = phone.confirm(ident)
    ok(s["locks"][0]["state"] == "on" and t0 - 1 <= s["locks"][0]["since"] <= time.time() and s["locks"][0]["puzzle"] >= 1 and s["link"] is None, "installed on the iPad: since when, and its puzzle")
    ok(phone.status()["locks"][0]["state"] == "waiting" and phone.status()["link"], "the iPhone's lock still waits, its link is untouched")
    ok("An iPad lock is already on" in refused(phone.make, ["x"], "", 900, device="ipad"), "no second lock on the iPad")
    phone.stop_link()
    ok(not phone._links, "quitting closes every link")
    print(f"\nALL {n} PHONE CHECKS PASSED")


main()
