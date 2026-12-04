#!/usr/bin/env bash
# test_google_ncr.sh — checks for the Google NCR extension.
#
# 1. manifest.json / rules.json / background.js structure.
# 2. DNR rule classification (navigations and SPA fetches).
# 3. Live redirect behaviour: bare URL 302s, gws_rd=cr 200, /ncr sets NID and a
#    bare pagination URL then 200s (this is the mechanism the extension relies on).
# 4. Headless Chrome with the extension loaded: it stores NID by itself, a bare
#    search stays on www.google.com, and clicking 下一页 does not lose the host.
#
# Usage: test_google_ncr.sh [--proxy http://127.0.0.1:10808]
set -uo pipefail

DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PROXY=${PROXY:-http://127.0.0.1:10808}
CHROME=${CHROME:-google-chrome}
while (($#)); do
  case $1 in
    --proxy) PROXY=$2; shift 2 ;;
    *) echo "usage: $0 [--proxy URL]" >&2; exit 2 ;;
  esac
done

PASS=0; FAIL=0; SKIP=0
ok()   { PASS=$((PASS + 1)); printf 'ok   %s\n' "$*"; }
bad()  { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }
skip() { SKIP=$((SKIP + 1)); printf 'skip %s\n' "$*"; }

# --- 1. structure -------------------------------------------------------------
python3 - "$DIR" <<'PY' && ok "manifest/rules/background well formed" || bad "manifest/rules/background well formed"
import json, sys
d = sys.argv[1]
m = json.load(open(d + "/manifest.json"))
assert m["manifest_version"] == 3
assert "declarativeNetRequest" in m["permissions"]
assert "alarms" in m["permissions"], "alarms permission missing"
assert m["background"]["service_worker"] == "background.js"
bg = open(d + "/background.js").read()
assert "google.com/ncr" in bg and "credentials: 'include'" in bg, "background.js must fetch /ncr with credentials"
res = m["declarative_net_request"]["rule_resources"][0]
rules = json.load(open(d + "/" + res["path"]))
ids = [r["id"] for r in rules]
assert len(ids) == len(set(ids)), "duplicate rule ids"
for r in rules:
    assert r["action"]["type"] in ("allow", "redirect", "block")
    assert "regexFilter" in r["condition"]
    assert "main_frame" in r["condition"]["resourceTypes"]
redir = [r for r in rules if r["action"]["type"] == "redirect"]
assert len(redir) == 2, redir
for r in redir:
    assert "gws_rd=cr" in r["action"]["redirect"]["regexSubstitution"]
hk = [r for r in rules if "hk/search" in r["condition"]["regexFilter"]]
assert hk and hk[0]["condition"]["resourceTypes"] == ["main_frame"], hk
PY

# --- 2. rule classification ---------------------------------------------------
python3 - "$DIR" <<'PY' && ok "rule regexes classify URLs correctly" || bad "rule regexes classify URLs correctly"
import json, re, sys
d = sys.argv[1]
rules = json.load(open(d + "/rules.json"))
compiled = [(r["priority"], r["action"]["type"], re.compile(r["condition"]["regexFilter"]),
             r["condition"]["resourceTypes"]) for r in rules]
def outcome(url, rtype="main_frame"):
    for prio, action, rx, types in sorted(compiled, key=lambda x: -x[0]):
        if rtype in types and rx.search(url):
            return action
    return "direct"
cases = [
    ("https://www.google.com/search?q=test", "main_frame", "redirect"),
    ("https://www.google.com/search?q=test&start=10&sa=N", "main_frame", "redirect"),
    ("https://www.google.com/search?q=test&start=10", "xmlhttprequest", "redirect"),
    ("https://www.google.com/search?q=test&gws_rd=cr", "main_frame", "allow"),
    ("https://www.google.com/search?q=test&gws_rd=cr", "xmlhttprequest", "allow"),
    ("https://www.google.com/search?q=gws_rd", "main_frame", "redirect"),
    ("https://www.google.com.hk/search?q=test", "main_frame", "redirect"),
    ("https://www.google.com.hk/search?q=test&start=10", "xmlhttprequest", "direct"),
    ("https://www.google.com/", "main_frame", "direct"),
    ("https://www.google.com/search", "main_frame", "direct"),
    ("https://mail.google.com/search?q=test", "main_frame", "direct"),
]
for url, rtype, want in cases:
    got = outcome(url, rtype)
    assert got == want, f"{url} ({rtype}): want {want}, got {got}"
by_id = {r["id"]: r for r in rules}
for rid, src, want in (
    (2, "https://www.google.com/search?q=test", "https://www.google.com/search?q=test&gws_rd=cr"),
    (3, "https://www.google.com.hk/search?q=test&start=10",
        "https://www.google.com/search?q=test&start=10&gws_rd=cr"),
):
    sub = by_id[rid]["action"]["redirect"]["regexSubstitution"]
    rx = by_id[rid]["condition"]["regexFilter"]
    out = re.sub(rx, sub.replace("\\1", r"\1"), src)
    assert out == want, out
    assert outcome(out) == "allow"
PY

# --- 3. live behaviour --------------------------------------------------------
UA='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36'
CURL=(curl -s --max-time 20 -A "$UA")
[[ -n $PROXY ]] && CURL+=(-x "$PROXY")

bare=$("${CURL[@]}" -o /dev/null -w '%{http_code}' 'https://www.google.com/search?q=test')
ncr=$("${CURL[@]}" -o /dev/null -w '%{http_code}' 'https://www.google.com/search?q=test&gws_rd=cr')
[[ $bare == 302 ]] && ok "live: bare search redirects ($bare)" || bad "live: bare search redirects (got $bare)"
[[ $ncr == 200 ]] && ok "live: gws_rd=cr stays on google.com" || bad "live: gws_rd=cr stays on google.com (got $ncr)"

JAR=$(mktemp)
"${CURL[@]}" -c "$JAR" -o /dev/null 'https://www.google.com/ncr'
if grep -q NID "$JAR"; then ok "live: /ncr issues the NID cookie"; else bad "live: /ncr issues the NID cookie"; fi
paged=$("${CURL[@]}" -b "$JAR" -o /dev/null -w '%{http_code}' \
  'https://www.google.com/search?q=test&hl=zh-CN&start=10&sa=N')
rm -f "$JAR"
[[ $paged == 200 ]] && ok "live: NID makes a bare pagination URL stay on google.com" \
                    || bad "live: NID makes a bare pagination URL stay on google.com (got $paged)"

# --- 4. headless Chrome: extension seeds NID and pagination keeps the host -----
if command -v "$CHROME" >/dev/null 2>&1 && python3 -c 'import websocket' 2>/dev/null; then
  out=$(python3 - "$DIR" "$CHROME" "${PROXY:-}" <<'PY'
import json, os, shutil, subprocess, sys, tempfile, time, urllib.request
from websocket import create_connection

ext, chrome, proxy = sys.argv[1], sys.argv[2], sys.argv[3]
src = os.path.expanduser("~/.config/google-chrome")
work = tempfile.mkdtemp(prefix="ncr-cdp-")
prof = os.path.join(work, "prof")
os.makedirs(os.path.join(prof, "Default", "Network"), exist_ok=True)
for rel in ("Local State", "Default/Preferences"):
    s = os.path.join(src, rel)
    if os.path.exists(s):
        shutil.copy(s, os.path.join(prof, rel))

port = 9339
args = [chrome, "--headless=new", "--no-sandbox", "--disable-gpu",
        f"--user-data-dir={prof}", f"--load-extension={ext}",
        f"--remote-debugging-port={port}", "--lang=zh-CN",
        "--disable-blink-features=AutomationControlled", "about:blank"]
if proxy:
    args.append(f"--proxy-server={proxy}")
proc = subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

def pages():
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/json", timeout=2) as r:
        return [t for t in json.load(r) if t.get("type") == "page"]

t0 = time.time()
targets = []
while time.time() - t0 < 30:
    try:
        targets = pages()
        if targets:
            break
    except Exception:
        pass
    time.sleep(0.5)
if not targets:
    proc.kill()
    print("FAIL no-devtools")
    raise SystemExit

ws = create_connection(targets[0]["webSocketDebuggerUrl"], timeout=40)
mid = [0]
def cmd(method, **params):
    mid[0] += 1
    ws.send(json.dumps({"id": mid[0], "method": method, "params": params}))
    while True:
        msg = json.loads(ws.recv())
        if msg.get("id") == mid[0]:
            return msg
def ev(expr):
    r = cmd("Runtime.evaluate", expression=expr, returnByValue=True, awaitPromise=True)
    return r.get("result", {}).get("result", {}).get("value")

cmd("Network.enable"); cmd("Page.enable"); cmd("Runtime.enable")
cmd("Page.addScriptToEvaluateOnNewDocument",
    source="Object.defineProperty(navigator,'webdriver',{get:()=>false});")
time.sleep(8)
cookies = cmd("Network.getAllCookies").get("result", {}).get("cookies", [])
seeded = any(c["name"] == "NID" and "google.com" in c["domain"] for c in cookies)

cmd("Page.navigate", url="https://www.google.com/search?q=%E7%88%AC%E5%B1%B1&hl=zh-CN")
time.sleep(10)
host1 = ev("location.host") or ""
ev("(document.querySelector('#pnnext')||{click(){}}).click()")
time.sleep(12)
host2 = ev("location.host") or ""
ws.close()
proc.terminate()
proc.wait(timeout=10)
shutil.rmtree(work, ignore_errors=True)

result = "PASS" if (seeded and host1 == "www.google.com" and host2 == "www.google.com") else "FAIL"
print(result, "seeded=%s host1=%s host2=%s" % (seeded, host1, host2))
PY
)
  if [[ $out == PASS* ]]; then
    ok "headless: extension seeds NID; search and 下一页 stay on www.google.com (${out#PASS })"
  else
    bad "headless: extension seeds NID and pagination keeps the host (${out})"
  fi
else
  skip "headless Chrome / websocket-client not available"
fi

printf '\n%d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
[[ $FAIL == 0 ]]
