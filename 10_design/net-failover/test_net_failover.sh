#!/usr/bin/env bash
# test_net_failover.sh — offline tests for net-failover.sh
#
# No root, no network: nmcli/ping/ip are mocked through PATH so the decision
# function and the command construction can be checked without touching the
# real routing table.
set -uo pipefail

REPO=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/net-failover-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$*"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }

mkdir -p "$TMP/bin"
export MOCK_ACTIVE="$TMP/active"
export MOCK_NMCLI_LOG="$TMP/nmcli.log"
export MOCK_IP_ROUTE="$TMP/iproute"
export MOCK_IP6_ROUTE="$TMP/ip6route"
export MOCK_IP_GET="$TMP/ipget"
export MOCK_IP6_GET="$TMP/ip6get"
: > "$MOCK_NMCLI_LOG"
: > "$MOCK_IP6_ROUTE"
: > "$MOCK_IP_GET"
: > "$MOCK_IP6_GET"

# --- mocks ---------------------------------------------------------------
cat > "$TMP/bin/nmcli" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_NMCLI_LOG"
case "$*" in
  "-t -f UUID,DEVICE connection show --active") cat "$MOCK_ACTIVE" ;;
  "-g ipv4.route-metric connection show "*) echo 700 ;;
  "-g GENERAL.STATE device show "*) echo "100 (connected)" ;;
esac
exit 0
EOF

cat > "$TMP/bin/ip" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" route get "*)
    if [[ " $* " == *" -6 "* ]]; then cat "$MOCK_IP6_GET"; else cat "$MOCK_IP_GET"; fi
    ;;
  *" -6 "*) cat "$MOCK_IP6_ROUTE" ;;
  *)        cat "$MOCK_IP_ROUTE" ;;
esac
EOF

cat > "$TMP/bin/ping" <<'EOF'
#!/usr/bin/env bash
exit "${MOCK_PING_RC:-1}"
EOF
chmod +x "$TMP/bin/nmcli" "$TMP/bin/ip" "$TMP/bin/ping"
export PATH="$TMP/bin:$PATH"

# --- load the script under test (main() is not executed when sourced) ----
# shellcheck source=net-failover.sh
source "$REPO/net-failover.sh"
set +eu

reset_state() {
  MODE=normal
  ACTION=none
  FAILS=0
  OKS=0
  DEMOTED_AT=0
  INACTIVE_SINCE=0
  WIRED_DEV=enp0s20f0u4u2
}

# --- 1. state machine ----------------------------------------------------
reset_state
update_state 1 1
[[ $ACTION == none && $FAILS -eq 0 ]] \
  && ok "healthy wired probe keeps normal state" || bad "healthy probe produced: $ACTION/$FAILS"

reset_state
update_state 0 1
[[ $ACTION == none && $FAILS -eq 1 ]] \
  && ok "one failed probe is not enough to demote" || bad "single failure produced: $ACTION/$FAILS"

reset_state
update_state 0 1
update_state 0 1
[[ $ACTION == demote ]] \
  && ok "two failed probes with WiFi verified demote the wired link" || bad "expected demote, got $ACTION"

reset_state
update_state 0 0
update_state 0 0
[[ $ACTION == none ]] \
  && ok "no demote when WiFi is not verified" || bad "demoted without working WiFi: $ACTION"

reset_state
MODE=demoted
DEMOTED_AT=$(($(date +%s) - 120))
update_state 1 0
update_state 1 0
[[ $ACTION == promote ]] \
  && ok "two good probes after cooldown restore wired-first" || bad "expected promote, got $ACTION"

reset_state
MODE=demoted
DEMOTED_AT=$(date +%s)
update_state 1 0
update_state 1 0
[[ $ACTION == none ]] \
  && ok "promotion waits for the 60 s cooldown" || bad "promoted before cooldown: $ACTION"

reset_state
MODE=demoted
DEMOTED_AT=$(($(date +%s) - 120))
update_state 1 0
update_state 0 0
[[ $OKS -eq 0 ]] \
  && ok "a failed probe resets the success counter" || bad "success counter not reset: $OKS"

# --- 1b. inactivity handling (USB re-enumeration window) -----------------
reset_state
MODE=demoted
inactive_tick
[[ $ACTION == none && $INACTIVE_SINCE -gt 0 ]] \
  && ok "first inactive tick keeps the demoted state" || bad "inactive tick reset too early: $ACTION/$INACTIVE_SINCE"

INACTIVE_SINCE=$(($(date +%s) - 700))
inactive_tick
[[ $ACTION == reset ]] \
  && ok "a long absence resets the metrics" || bad "expected reset after long absence, got $ACTION"

reset_state
inactive_tick
[[ $ACTION == none && $INACTIVE_SINCE -eq 0 ]] \
  && ok "normal state ignores inactivity" || bad "normal state touched INACTIVE_SINCE: $INACTIVE_SINCE"

# --- 2. wired device resolution -----------------------------------------
printf '%s\n' \
  "2aaa5b78-5d50-40a0-9f76-24f96b7b546a:wlo1" \
  "b6ce4854-528b-4afe-bd4a-eef29ea5b60a:enp0s20f0u4u2" > "$MOCK_ACTIVE"
[[ $(wired_dev) == "enp0s20f0u4u2" ]] \
  && ok "wired_dev resolves the device through the profile UUID" || bad "wired_dev returned: $(wired_dev)"

printf '%s\n' "2aaa5b78-5d50-40a0-9f76-24f96b7b546a:wlo1" > "$MOCK_ACTIVE"
[[ -z $(wired_dev) ]] \
  && ok "wired_dev is empty when the wired profile is inactive" || bad "wired_dev should be empty"

# --- 3. probes ------------------------------------------------------------
export MOCK_PING_RC=1
probe enp0s20f0u4u2 && bad "probe reported success for an unreachable link" \
  || ok "probe fails when no ping target answers"
export MOCK_PING_RC=0
probe enp0s20f0u4u2 && ok "probe succeeds when a ping target answers" \
  || bad "probe failed although ping succeeded"
unset MOCK_PING_RC

# --- 4. effective-route detection -----------------------------------------
printf '%s\n' "223.5.5.5 via 192.168.0.1 dev enp0s20f0u4u1 src 192.168.0.103 uid 1000" > "$MOCK_IP_GET"
route_uses enp0s20f0u4u1 && ok "route_uses follows the kernel IPv4 lookup" \
  || bad "route_uses missed the effective IPv4 route"

printf '%s\n' "223.5.5.5 via 192.168.0.1 dev wlo1 src 192.168.0.105 uid 1000" > "$MOCK_IP_GET"
route_uses enp0s20f0u4u1 && bad "route_uses honoured a high-metric standby route" \
  || ok "route_uses ignores the demoted (metric 20000) standby route"

printf '%s\n' "2001:4860:4860::8888 via fe80::1234 dev enp0s20f0u4u1 src 2408:8956::1 metric 100" > "$MOCK_IP6_GET"
route_uses enp0s20f0u4u1 && ok "route_uses also follows the IPv6 lookup" \
  || bad "route_uses missed the effective IPv6 route"
: > "$MOCK_IP6_GET"
: > "$MOCK_IP_GET"
: > "$MOCK_IP6_GET"

# --- 5. metrics command ---------------------------------------------------
: > "$MOCK_NMCLI_LOG"
set_metrics 20000 20000
grep -q "connection modify b6ce4854-528b-4afe-bd4a-eef29ea5b60a ipv4.route-metric 20000 ipv6.route-metric 20000" "$MOCK_NMCLI_LOG" \
  && ok "set_metrics writes both families through the profile UUID" \
  || bad "unexpected nmcli call: $(cat "$MOCK_NMCLI_LOG")"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
