"""Tests the web filter with a pretend lookup service, pretend network settings and a pretend browser: nothing on the
real Mac changes and no admin rights are needed. Run: python3 tests/test_web.py"""
import http.server
import json
import os
import plistlib
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from urllib.parse import parse_qs, urlparse

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="askesis-web-test-")).resolve()
PORT = 40000 + os.getpid() % 9000
HOSTS, NET = TMP / "hosts", TMP / "net.json"
os.environ.update(SOCIALLOCK_STORE=str(TMP / "store"), SOCIALLOCK_COPY_DIRS=str(TMP / "docs"), ASKESIS_GUARD_HOME=str(TMP / "guard"), ASKESIS_GUARD_HOSTS=str(HOSTS),
                  ASKESIS_GUARD_TEST_PORT=str(PORT), ASKESIS_GUARD_TICK="0.2", ASKESIS_GUARD_GRACE="3", ASKESIS_MAC_MIN="5", PYTHONDONTWRITEBYTECODE="1", FAKE_NET=str(NET),
                  ASKESIS_GUARD_NETWORKSETUP=str(TMP / "networksetup"), ASKESIS_GUARD_SCUTIL=str(TMP / "scutil"), ASKESIS_GUARD_ONLY_UNDER=str(TMP) + "/",
                  ASKESIS_GUARD_LOOKUP=f"http://127.0.0.1:{PORT + 2}/dns-query")
sys.path.insert(0, str(ROOT))
from sociallock import mac, macguard  # noqa: E402
n = 0
FILTER = f"127.0.0.1:{PORT + 1}"
PAC = f"http://{FILTER}/askesis.pac"
BEFORE = {"Wi-Fi": ["(null)", "No"], "Study net": ["http://pac.example/a.pac", "Yes"]}

NETWORKSETUP = r'''#!/usr/bin/python3
import json, os, sys
p = os.environ["FAKE_NET"]; d = json.load(open(p)); a = sys.argv[1:]
if a[0] == "-listallnetworkservices": print("An asterisk (*) denotes that a network service is disabled.\n" + "\n".join(d["services"]) + "\n*Old Modem")
elif a[0] == "-getautoproxyurl": print("URL: %s\nEnabled: %s" % tuple(d["services"][a[1]]))
elif a[0] == "-setautoproxyurl": d["services"][a[1]] = [a[2].strip() or "(null)", "Yes"]
elif a[0] == "-setautoproxystate": d["services"][a[1]][1] = "Yes" if a[2] == "on" else "No"
json.dump(d, open(p + str(os.getpid()), "w")); os.replace(p + str(os.getpid()), p)
'''
SCUTIL = r'''#!/usr/bin/python3
import json, os, re, sys
p = os.environ["FAKE_NET"]; d = json.load(open(p))
if sys.argv[1:] == ["--proxy"]:
    if d["vpn"] is not None: rows = dict(d["vpn"])
    else:
        url, on = d["services"]["Wi-Fi"]; rows = {"ProxyAutoConfigEnable": "1", "ProxyAutoConfigURLString": url} if on == "Yes" else {}
    rows.update(d["own"]); print("<dictionary> {"); [print("  %s : %s" % r) for r in rows.items()]; print("}")
else:
    text = sys.stdin.read()
    if "show State:/Network/Global/IPv4" in text: print("<dictionary> {\n  PrimaryService : %s\n}" % ("VPN-1" if d["vpn"] is not None else "WIFI-1"))
    elif text.startswith("show"): print(json.dumps(d["vpn"]))
    elif "set State:/Network/Service/VPN-1/Proxies" in text:
        for k, v in re.findall(r"d\.add (\w+) (?:# )?(\S+)", text): d["vpn"][k] = v
        for k in re.findall(r"d\.remove (\w+)", text): d["vpn"].pop(k, None)
        json.dump(d, open(p + str(os.getpid()), "w")); os.replace(p + str(os.getpid()), p)
'''
# A pretend browser: one part that's the app, one that does its networking. Both connect where they're told and wait.
C = r'''#include <arpa/inet.h>
#include <netdb.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>
int main(int c, char **v) { struct addrinfo *a; if (c > 2 && !getaddrinfo(v[1], v[2], 0, &a)) { int s = socket(a->ai_family, SOCK_STREAM, 0); connect(s, a->ai_addr, a->ai_addrlen); } for (;;) sleep(1); }
'''


def ok(cond, what):
    global n
    if not cond:
        print((TMP / "guard/guard.log").read_text() if (TMP / "guard/guard.log").exists() else "")
        raise SystemExit(f"FAIL: {what}")
    n += 1
    print(f"  ok  {what}", flush=True)


def soon(f, seconds=8.0):
    end = time.time() + seconds
    while time.time() < end:
        if f():
            return True
        time.sleep(0.05)
    return False


def net(**change):
    d = dict(json.loads(NET.read_text()), **change) if NET.exists() else change
    if change:
        tmp = NET.with_suffix(".tmp")
        tmp.write_text(json.dumps(d))
        os.replace(tmp, NET)
    return d


class Lookup(http.server.BaseHTTPRequestHandler):
    """The lookup service, and an ordinary website, in one."""
    asked, down = [], False

    def do_GET(self):
        q = parse_qs(urlparse(self.path).query)
        if "name" in q:
            name = q["name"][0]
            Lookup.asked.append(name)
            answer = {"Status": 0, "Answer": [{"type": 1, "data": "0.0.0.0" if "adult" in name else "127.0.0.1"}]}
            if name == "search.test":
                answer["Answer"] = [{"type": 5, "data": "forcesafesearch.google.com."}, {"type": 1, "data": "127.0.0.1"}]
            body = json.dumps(answer).encode()
        else:
            body = f"hello from {self.headers['Host']}".encode()
        self.send_response(503 if Lookup.down and "name" in q else 200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def get(url, proxy=FILTER, *more):
    out = subprocess.run(["curl", "-sm", "8", "-w", "\n%{http_code} %{http_connect}", "-x", f"http://{proxy}", url, *more], capture_output=True, text=True).stdout
    body, _, codes = out.rpartition("\n")
    return body, codes


def socks_proxy(port, seen):
    """Your own proxy: answers for every name with the pretend website."""
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", port))
    s.listen(20)

    def one(c):
        try:
            c.recv(3)
            c.sendall(b"\5\0")
            h = c.recv(4)
            if len(h) < 4:
                return
            name = c.recv(c.recv(1)[0]).decode() if h[3] == 3 else socket.inet_ntoa(c.recv(4))
            c.recv(2)
            seen.append(name)
            o = socket.create_connection(("127.0.0.1", PORT + 2))
            c.sendall(b"\5\0\0\1\0\0\0\0\0\0")
            o.sendall(c.recv(65536))
            while d := o.recv(65536):
                c.sendall(d)
        except OSError:
            pass
        finally:
            c.close()

    def run():
        while True:
            threading.Thread(target=one, args=(s.accept()[0],), daemon=True).start()
    threading.Thread(target=run, daemon=True).start()


def make_app(name, framework, ident):
    """An app with a part that does its networking. Never run one with a browser engine: this Mac may have a guard of its own."""
    app = TMP / f"{name}.app/Contents"
    helper = app / f"Frameworks/{framework}/Versions/1/Helpers/{name} Helper.app/Contents/MacOS"
    helper.mkdir(parents=True)
    (app / "MacOS").mkdir()
    (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": ident}))
    for p in (app / f"MacOS/{name}", helper / f"{name} Helper"):
        shutil.copy2(TMP / "part", p)
    return str(app / f"MacOS/{name}"), str(helper / f"{name} Helper")


def main():
    for name, text in (("networksetup", NETWORKSETUP), ("scutil", SCUTIL)):
        (TMP / name).write_text(text)
        (TMP / name).chmod(0o755)
    net(services={k: list(v) for k, v in BEFORE.items()}, vpn=None, own={})
    HOSTS.write_text("127.0.0.1 localhost\n")
    (TMP / "guard/youtube").mkdir(parents=True)
    for t in ("askesis-tube", "tle"):
        shutil.copy2(ROOT / "bin" / t, TMP / "guard" / t)
    (TMP / "guard/state.json").write_text(json.dumps({"watch": str(mac.locks_dir()), "version": macguard.VERSION}))
    mac.locks_dir().mkdir(parents=True)
    (TMP / "part.c").write_text(C)
    subprocess.run(["cc", str(TMP / "part.c"), "-o", str(TMP / "part")], check=True)
    site = http.server.ThreadingHTTPServer(("127.0.0.1", PORT + 2), Lookup)
    threading.Thread(target=site.serve_forever, daemon=True).start()

    # ---- what is a browser
    make_app("Unheard", "Unheard Framework.framework", "test.unheard")
    app, helper = make_app("Novel", "Electron Framework.framework", "local.askesis.test.novel")
    _, slack_helper = make_app("Chatty", "Electron Framework.framework", "test.chatty")
    ok(macguard.is_browser(str(TMP / "Unheard.app")) and not macguard.is_browser(str(TMP / "Chatty.app")), "a browser nobody has heard of is recognised, a chat app isn't one")

    here = ("127.77.0.1", 7373)
    ok(not any(macguard.goes_around(h, 443, here) for h in ("1.1.1.3", "2606:4700:4700::1113", "8.8.8.8")) and not macguard.goes_around(*here, here), "looking names up isn't going around it")
    ok(all(macguard.goes_around(*x, here) for x in (("142.251.36.4", 443), ("2a00:1450:4001::1", 443), ("1.1.1.1", 8080), ("::ffff:142.251.36.4", 443))), "connecting to a website is")

    # ---- the profile
    s = mac.status()
    p = s["profiles"][-1]
    ok(p["name"] == "Web Filter" and p["web"] and p["summary"] == "Adult sites, in every browser", "there's a Web Filter profile to start with")
    mac._profiles_file().write_text(json.dumps({"profiles": [{"id": "mine", "name": "Mine", "items": ["slack"]}]}))
    ok([x["name"] for x in mac.profiles()] == ["Mine", "Web Filter"], "it's added next to profiles from before")
    mac.delete_profile("web-filter")
    ok([x["name"] for x in mac.profiles()] == ["Mine"], "deleted, it stays gone")
    web = mac.save_profile({"name": "Clean", "web": True})["profiles"][-1]

    guard = subprocess.Popen([sys.executable, "-B", str(ROOT / "sociallock/macguard.py"), "run"])
    parts = []

    def part(*cmd):
        parts.append(subprocess.Popen(list(cmd), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        return parts[-1]
    try:
        free = part(helper, "example.com", "443")
        time.sleep(1)
        ok(free.poll() is None and net()["services"] == BEFORE, "without a lock, nothing is touched")

        # ---- on
        s = mac.lock(web["id"], 60)
        ok(soon(lambda: all(v == [PAC, "Yes"] for v in net()["services"].values())), "a lock sends every network of this Mac through the filter")
        ok(soon(lambda: free.poll() is not None, 3), "a browser's connections from before are cut")
        script = get(PAC, "")[0] or subprocess.run(["curl", "-s", PAC], capture_output=True, text=True).stdout
        ok(f'"PROXY {FILTER}; DIRECT"' in script, "browsers are told where the filter is")
        ok(get("http://fine.test:%d/" % (PORT + 2))[1].startswith("50"), "a name that doesn't exist gives an error")
        ok("hello from search.test" in get("http://search.test:%d/" % (PORT + 2))[0], "a search engine goes to its safe version")
        body, codes = get("http://adult.test/")
        ok(codes.startswith("403") and "blocked right now" in body and get("https://adult.test/")[1] == "000 403", "adult sites are refused, encrypted or not")
        asked = len(Lookup.asked)
        get("https://adult.test/")
        ok(len(Lookup.asked) == asked, "an answer is remembered for a while")
        HOSTS.write_text(HOSTS.read_text() + "0.0.0.0 other-lock.test\n")
        ok(soon(lambda: get("https://other-lock.test/")[1] == "000 403"), "what other locks block stays blocked for browsers behind the filter")
        ok(get("https://croxyproxy.com/")[1] == "000 403" and get("https://a.croxyproxy.com/")[1] == "000 403", "websites that show other websites are refused")
        Lookup.down = True
        ok(get("https://unknown.test/")[1] == "000 502", "a site that can't be checked stays closed")
        Lookup.down = False

        # ---- going around it
        time.sleep(3)
        host, port = FILTER.split(":")
        good, local, chat = part(helper, host, port), part(helper, "127.0.0.1", str(PORT + 2)), part(slack_helper, "example.com", "443")
        window = part(app)
        bad = part(helper, "example.com", "443")
        ok(soon(lambda: bad.poll() is not None, 3), "a browser that connects past the filter is cut off")
        time.sleep(1)
        ok(all(x.poll() is None for x in (good, local, chat, window)), "the filter, a website you're building and other apps are left alone")
        seen = []
        socks_proxy(PORT + 3, seen)
        sneaky = part(helper, "127.0.0.1", str(PORT + 3))
        ok(soon(lambda: sneaky.poll() is not None, 5), "a proxy inside the browser is noticed, on this Mac too")
        part(helper, "example.com", "443")
        ok(soon(lambda: window.poll() is not None, 5) and soon(lambda: (mac.status()["around"] or {}).get("name") == "Novel"), "the third time, the browser is closed, and the app says why")

        # ---- your own proxy and VPN
        net(own={"SOCKSEnable": "1", "SOCKSProxy": "127.0.0.1", "SOCKSPort": str(PORT + 3)})
        ok(soon(lambda: "hello from far.test" in get("http://far.test/")[0]), "with a proxy in System Settings, everything goes on to it")
        ok("far.test" in seen and get("http://adult2.test/")[1].startswith("403") and "adult2.test" not in seen, "and it never hears about a blocked site")
        net(own={}, vpn={"HTTPEnable": "0"})
        ok(soon(lambda: net()["vpn"].get("ProxyAutoConfigURLString") == PAC), "a VPN with its own network goes through the filter too")
        net(vpn=None, services=dict(net()["services"], **{"Wi-Fi": ["(null)", "No"], "New phone": ["(null)", "No"]}))
        ok(soon(lambda: all(v == [PAC, "Yes"] for v in net()["services"].values())), "switched off in System Settings, or on a new network, it comes back")
        subprocess.run(["pkill", "-f", f"{TMP}/guard/askesis-tube web"])
        ok(soon(lambda: get("https://adult.test/")[1] == "000 403"), "a filter that stops is started again")

        # ---- the end
        log = lambda: (TMP / "guard/guard.log").read_text()  # noqa: E731
        guard.terminate()
        guard.wait()
        ok(soon(lambda: get("https://adult.test/")[1] == "000 000"), "the filter stops with the service")
        guard = subprocess.Popen([sys.executable, "-B", str(ROOT / "sociallock/macguard.py"), "run"])
        ok(soon(lambda: get("https://adult.test/")[1] == "000 403"), "and is back after a restart")
        ok(soon(lambda: "web filter stopped" in log(), 60), "it ends by itself")
        ok(soon(lambda: net()["services"] == dict(BEFORE, **{"New phone": ["(null)", "No"]})), "and the network settings are exactly what they were")
        late = part(helper, "example.com", "443")
        time.sleep(1)
        ok(late.poll() is None and mac.status()["around"] is None, "browsers are free again")
    finally:
        guard.send_signal(signal.SIGTERM)
        for x in parts:
            x.kill()
        site.shutdown()
        shutil.rmtree(TMP, ignore_errors=True)
    print(f"{n} checks passed")


if __name__ == "__main__":
    main()
