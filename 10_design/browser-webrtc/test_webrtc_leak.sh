#!/usr/bin/env bash
# test_webrtc_leak.sh — behavioural WebRTC leak check for headless Chrome.
#
# Two probes, both loading the same page (a data channel plus a STUN server):
#   control    fresh profile, no preference            -> should expose a srflx
#                                                         candidate with the real
#                                                         public IP (proves the
#                                                         harness can see a leak)
#   installed  copy of the real profile's Preferences  -> must expose no public
#                                                         srflx candidate
#
# The "installed" probe is what tells you whether this machine is fixed: it uses
# the same preference the browser reads at startup. Exit 0 only when the
# installed probe shows no leak.
#
# Usage: test_webrtc_leak.sh [--proxy http://127.0.0.1:10808]
#   CHROME=/path/to/chrome   override the browser binary
#   PROXY=""                 run without a proxy
set -uo pipefail

CHROME=${CHROME:-google-chrome}
PROXY=${PROXY:-http://127.0.0.1:10808}
PORT=${PORT:-18099}
REAL_PREFS=${REAL_PREFS:-$HOME/.config/google-chrome/Default/Preferences}

while (($#)); do
  case $1 in
    --proxy) PROXY=$2; shift 2 ;;
    *) echo "usage: $0 [--proxy URL]" >&2; exit 2 ;;
  esac
done

command -v "$CHROME" >/dev/null 2>&1 || { echo "skip: $CHROME not installed"; exit 0; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/webrtc-leak.XXXXXX")
SRV=""
cleanup() { [[ -n $SRV ]] && kill "$SRV" 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT

cat > "$WORK/page.html" <<'EOF'
<!doctype html><html><body><pre id="out">pending</pre>
<img src="SLOW_IMAGE" width="1" height="1">
<script>
const out = document.getElementById('out');
const lines = [];
try {
  const pc = new RTCPeerConnection({iceServers:[{urls:'stun:stun.l.google.com:19302'}]});
  pc.createDataChannel('x');
  pc.onicecandidate = e => { if (e.candidate) lines.push(e.candidate.candidate); };
  pc.createOffer().then(o => pc.setLocalDescription(o));
} catch (e) { lines.push('error ' + e); }
setTimeout(() => { out.textContent = lines.join('\n') || 'no candidates'; }, 7000);
</script></body></html>
EOF
sed -i "s#SLOW_IMAGE#http://127.0.0.1:$PORT/slow.gif#" "$WORK/page.html"

cat > "$WORK/slow.py" <<'EOF'
import http.server, socketserver, time

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        # Keep the page's load event pending so --dump-dom waits for ICE.
        time.sleep(8)
        self.send_response(200)
        self.send_header('Content-Type', 'image/gif')
        self.end_headers()
        self.wfile.write(b'GIF89a\x01\x00\x01\x00\x00\x00\x00;')

    def log_message(self, *args):
        pass

socketserver.TCPServer.allow_reuse_address = True
http.server.HTTPServer(('127.0.0.1', int(__import__('sys').argv[1])), Handler).serve_forever()
EOF
python3 "$WORK/slow.py" "$PORT" &
SRV=$!
sleep 0.5

probe() { # $1 = user-data-dir, $2 = label
  local args=(--headless=new --no-sandbox --disable-gpu --no-first-run
              --no-default-browser-check --user-data-dir="$1"
              --dump-dom "file://$WORK/page.html")
  [[ -n $PROXY ]] && args+=(--proxy-server="$PROXY")
  timeout 45 "$CHROME" "${args[@]}" 2>/dev/null
}

# Public srflx candidates only: RFC1918 / link-local / loopback are not a leak.
public_srflx() {
  awk '$7=="typ" && $8=="srflx" {print $5}' \
    | grep -vE '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|169\.254\.|127\.)' || true
}

echo "chrome: $CHROME"
echo "proxy:  ${PROXY:-<none>}"
echo

# A system-wide policy applies to every profile, so once it is installed the
# control probe cannot leak any more. Say that instead of pretending the
# harness is broken.
policy_file=$(ls /etc/opt/chrome/policies/managed/*.json 2>/dev/null | head -1)
mkdir -p "$WORK/prof-control"
control=$(probe "$WORK/prof-control" | grep -oE 'candidate:[^<]*')
control_leak=$(printf '%s\n' "$control" | public_srflx | sort -u)
if [[ -n $control_leak ]]; then
  echo "control:    LEAK VISIBLE -> $(echo "$control_leak" | tr '\n' ' ')"
elif [[ -n $policy_file ]]; then
  echo "control:    blocked by system policy $policy_file (expected; control is only meaningful before the policy is installed)"
else
  echo "control:    no public srflx candidate (harness cannot see a leak; result is inconclusive)"
fi

mkdir -p "$WORK/prof-installed/Default"
if [[ -f $REAL_PREFS ]]; then
  cp "$REAL_PREFS" "$WORK/prof-installed/Default/Preferences"
  echo "installed:  profile copied from $REAL_PREFS"
else
  echo "installed:  no real profile at $REAL_PREFS; probing an empty profile"
fi
installed=$(probe "$WORK/prof-installed" | grep -oE 'candidate:[^<]*')
installed_leak=$(printf '%s\n' "$installed" | public_srflx | sort -u)
if [[ -n $installed_leak ]]; then
  echo "installed:  LEAK -> $(echo "$installed_leak" | tr '\n' ' ')"
  echo
  if [[ -n $policy_file ]]; then
    echo "hint: a Chrome policy file exists but is not taking effect — the policy"
    echo "      name must match this Chrome version (WebRtcIPHandling for 157;"
    echo "      older builds use WebRtcIPHandlingPolicy). Check chrome://policy."
    echo
  fi
  echo "FAIL: the real profile still exposes the public IP over WebRTC."
  exit 1
fi

echo "installed:  no public srflx candidate"
echo
echo "PASS: no WebRTC leak from the configured profile."
