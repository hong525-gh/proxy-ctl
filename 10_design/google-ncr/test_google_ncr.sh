#!/usr/bin/env bash
# test_google_ncr.sh — offline checks + live behaviour for the Google NCR extension.
#
# 1. manifest.json / rules.json parse and the DNR rule set is well formed.
# 2. The rule regexes classify URLs the way Chrome will (allow vs redirect).
# 3. Live: https://www.google.com/search?q=...&gws_rd=cr returns 200 without a
#    country redirect, while the bare URL 302s to google.com.hk (via the proxy).
# 4. If google-chrome is available: load the extension headless and confirm a
#    real navigation to google.com/search stays on www.google.com.
#
# Usage: test_google_ncr.sh [--proxy http://127.0.0.1:10808]
set -uo pipefail

DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PROXY=${PROXY:-http://127.0.0.1:10808}
while (($#)); do
  case $1 in
    --proxy) PROXY=$2; shift 2 ;;
    *) echo "usage: $0 [--proxy URL]" >&2; exit 2 ;;
  esac
done

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf 'ok   %s\n' "$*"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }

# --- 1. JSON + structure ------------------------------------------------------
python3 - "$DIR" <<'PY' && ok "manifest/rules JSON well formed" || bad "manifest/rules JSON well formed"
import json, sys
d = sys.argv[1]
m = json.load(open(d + "/manifest.json"))
assert m["manifest_version"] == 3
assert "declarativeNetRequest" in m["permissions"]
res = m["declarative_net_request"]["rule_resources"][0]
rules = json.load(open(d + "/" + res["path"]))
ids = [r["id"] for r in rules]
assert len(ids) == len(set(ids)), "duplicate rule ids"
for r in rules:
    assert r["action"]["type"] in ("allow", "redirect", "block")
    assert "regexFilter" in r["condition"]
    assert "main_frame" in r["condition"]["resourceTypes"]
redir = [r for r in rules if r["action"]["type"] == "redirect"]
assert redir and "gws_rd=cr" in redir[0]["action"]["redirect"]["regexSubstitution"]
PY

# --- 2. rule classification mirrors Chrome ------------------------------------
python3 - "$DIR" <<'PY' && ok "rule regexes classify URLs correctly" || bad "rule regexes classify URLs correctly"
import json, re, sys
d = sys.argv[1]
rules = json.load(open(d + "/rules.json"))
compiled = [(r["priority"], r["action"]["type"], re.compile(r["condition"]["regexFilter"]))
            for r in rules]
def outcome(url):
    for prio, action, rx in sorted(compiled, key=lambda x: -x[0]):
        if rx.search(url):
            return action
    return "direct"
cases = {
    "https://www.google.com/search?q=test": "redirect",
    "https://www.google.com/search?q=test&hl=zh-CN": "redirect",
    "https://www.google.com/search?q=test&start=10&sa=N": "redirect",
    "https://www.google.com/search?q=test&gws_rd=cr": "allow",
    "https://www.google.com/search?q=test&hl=en&gws_rd=cr": "allow",
    "https://www.google.com/search?q=gws_rd": "redirect",
    "https://www.google.com.hk/search?q=test": "redirect",
    "https://www.google.com.hk/search?q=test&start=10": "redirect",
    "https://www.google.com/": "direct",
    "https://www.google.com/search": "direct",
    "https://mail.google.com/search?q=test": "direct",
    "https://www.google.com.hk/": "direct",
}
for url, want in cases.items():
    got = outcome(url)
    assert got == want, f"{url}: want {want}, got {got}"
# pagination is an SPA fetch: the redirect rules must cover xmlhttprequest too
for r in rules:
    if r["action"]["type"] == "redirect":
        assert "xmlhttprequest" in r["condition"]["resourceTypes"], r["id"]
# substitution produces a URL the allow-rule then accepts
by_id = {r["id"]: r for r in rules}
sub = by_id[2]["action"]["redirect"]["regexSubstitution"]
rx = by_id[2]["condition"]["regexFilter"]
out = re.sub(rx, sub.replace("\\1", r"\1"), "https://www.google.com/search?q=test")
assert out == "https://www.google.com/search?q=test&gws_rd=cr", out
assert outcome(out) == "allow"
# the .com.hk bounce lands on google.com with gws_rd
sub3 = by_id[3]["action"]["redirect"]["regexSubstitution"]
rx3 = by_id[3]["condition"]["regexFilter"]
out_hk = re.sub(rx3, sub3.replace("\\1", r"\1"), "https://www.google.com.hk/search?q=test&start=10")
assert out_hk == "https://www.google.com/search?q=test&start=10&gws_rd=cr", out_hk
assert outcome(out_hk) == "allow"
PY

# --- 3. live redirect behaviour ------------------------------------------------
UA='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36'
bare=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 ${PROXY:+-x "$PROXY"} -A "$UA" 'https://www.google.com/search?q=test')
ncr=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --max-time 15 ${PROXY:+-x "$PROXY"} -A "$UA" 'https://www.google.com/search?q=test&gws_rd=cr')
[[ $bare == 302 ]] && ok "live: bare google.com/search redirects ($bare)" \
                   || bad "live: bare google.com/search redirects (got $bare)"
[[ $ncr == 200* ]] && ok "live: gws_rd=cr stays on google.com (200, no redirect)" \
                   || bad "live: gws_rd=cr stays on google.com (got $ncr)"

# --- 4. headless Chrome with the extension loaded ------------------------------
CHROME=${CHROME:-google-chrome}
if command -v "$CHROME" >/dev/null 2>&1; then
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/ncr-test.XXXXXX")
  headless_dom() { # $1 = url
    timeout 60 "$CHROME" --headless=new --no-sandbox --disable-gpu \
      --user-data-dir="$TMP/prof" --load-extension="$DIR" \
      ${PROXY:+--proxy-server="$PROXY"} --lang=zh-CN \
      --virtual-time-budget=20000 --dump-dom "$1" 2>/dev/null
  }
  # Navigate to the BARE url: with the rule active the tab stays on
  # www.google.com; without it Google 302s to the google.com.hk redirect stub,
  # whose markup carries the hkredirect marker.
  dom=$(headless_dom 'https://www.google.com/search?q=test')
  if echo "$dom" | grep -qE 'hkredirect|google\.com\.hk/url\?sa=p'; then
    bad "headless: extension keeps search on www.google.com"
  elif [[ -n $dom ]]; then
    ok "headless: extension keeps search on www.google.com"
  else
    bad "headless: extension keeps search on www.google.com (empty DOM)"
  fi
  # A pagination-style URL must survive as a full navigation too.
  dom2=$(headless_dom 'https://www.google.com/search?q=test&start=10&sa=N')
  if echo "$dom2" | grep -qE 'hkredirect|google\.com\.hk/url\?sa=p'; then
    bad "headless: pagination URL stays on www.google.com"
  elif [[ -n $dom2 ]]; then
    ok "headless: pagination URL stays on www.google.com"
  else
    bad "headless: pagination URL stays on www.google.com (empty DOM)"
  fi
  # A google.com.hk search URL is bounced back to www.google.com.
  dom3=$(headless_dom 'https://www.google.com.hk/search?q=test')
  if echo "$dom3" | grep -qE 'hkredirect|google\.com\.hk/url\?sa=p'; then
    bad "headless: google.com.hk/search is bounced to www.google.com"
  elif [[ -n $dom3 ]]; then
    ok "headless: google.com.hk/search is bounced to www.google.com"
  else
    bad "headless: google.com.hk/search is bounced to www.google.com (empty DOM)"
  fi
  rm -rf "$TMP"
else
  echo "skip headless Chrome not installed"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL == 0 ]]
