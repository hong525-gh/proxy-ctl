#!/usr/bin/env bash
# net-failover.sh — keep the wired (USB-RNDIS) link preferred, but demote it
# whenever its data plane stops working, so WiFi takes over by itself.
#
# Design: ./design.md. The NetworkManager profile's route metric is the only
# state that matters:
#   normal  -> ipv4 700, ipv6 auto (-1: ethernet RA metric 100)
#   demoted -> ipv4 20000, ipv6 20000
#
# State machine (5 s sampling):
#   normal  --2 failed probes, WiFi verified-->  demote
#   demoted --2 good probes, 60 s cooldown--->   promote
#   wired not active + demoted                ->  reset metrics
set -euo pipefail

PROFILE_UUID="b6ce4854-528b-4afe-bd4a-eef29ea5b60a"
WIFI_IFACE="wlo1"
NORMAL_V4_METRIC=700
NORMAL_V6_METRIC=-1
DEMOTED_METRIC=20000
PING_TARGETS=(223.5.5.5 180.76.76.76)
INTERVAL=5
FAIL_THRESHOLD=2
OK_THRESHOLD=2
PROMOTE_COOLDOWN=60
# A USB re-enumeration takes a few seconds (observed 07:48:13-07:48:20 on
# 2026-12-03, enp0s20f0u4u2 -> enp0s20f0u4u1). Resetting the metrics the
# moment the device disappears would re-arm a dead link as the default
# route the second it comes back, so only a long absence resets the state.
INACTIVE_RESET=600

MODE=normal
ACTION=none
FAILS=0
OKS=0
DEMOTED_AT=0
INACTIVE_SINCE=0
WIRED_DEV=""

log() { printf 'net-failover: %s\n' "$*"; }

# Device currently carrying the wired profile, or empty when it is not active.
# The profile is bound by MAC, so a USB re-enumeration changes the name but not
# the UUID: resolving through the profile survives re-enumeration.
wired_dev() {
  nmcli -t -f UUID,DEVICE connection show --active 2>/dev/null |
    awk -F: -v u="$PROFILE_UUID" '$1 == u { print $2; exit }'
}

wifi_connected() {
  [[ $(nmcli -g GENERAL.STATE device show "$WIFI_IFACE" 2>/dev/null || true) == 100* ]]
}

# Data-plane probe bound to one interface: IP literals only (no DNS, no proxy),
# so a hung link cannot be mistaken for a DNS failure and vice versa.
probe() {
  local iface=$1 target
  for target in "${PING_TARGETS[@]}"; do
    ping -I "$iface" -c 2 -i 0.3 -W 2 -q "$target" >/dev/null 2>&1 && return 0
  done
  return 1
}

set_metrics() {  # set_metrics <ipv4-metric> <ipv6-metric>
  nmcli connection modify "$PROFILE_UUID" \
    ipv4.route-metric "$1" ipv6.route-metric "$2" >/dev/null
}

reapply() {  # reapply <iface>: apply the new metrics without reconnecting
  nmcli device reapply "$1" >/dev/null 2>&1 || true
}

# Would traffic to a public address actually leave through <iface>? Ask the
# kernel instead of grepping the default routes: after a demote the device
# keeps a default route with metric 20000, and the 1.1 check counted that as
# "still in use" (2026-12-03 08:19:03 false WARNING + needless reactivation).
route_uses() {  # route_uses <iface>
  ip -4 route get 223.5.5.5 2>/dev/null | grep -Eq "dev $1( |$)" && return 0
  ip -6 route get 2001:4860:4860::8888 2>/dev/null | grep -Eq "dev $1( |$)" && return 0
  return 1
}

# Pure decision function: reads MODE/FAILS/OKS, sets ACTION, no side effects
# except the counters. Kept separate so the offline test can drive every edge.
update_state() {  # update_state <probe_ok:0|1> <wifi_ok:0|1>
  local ok=$1 wifi=$2
  ACTION=none
  if [[ $MODE == normal ]]; then
    if [[ $ok == 1 ]]; then
      FAILS=0
    else
      FAILS=$((FAILS + 1))
      if ((FAILS >= FAIL_THRESHOLD)) && [[ $wifi == 1 ]]; then
        ACTION=demote
      fi
    fi
  else
    if [[ $ok == 1 ]]; then
      OKS=$((OKS + 1))
      if ((OKS >= OK_THRESHOLD)) && ((( $(date +%s) - DEMOTED_AT ) >= PROMOTE_COOLDOWN)); then
        ACTION=promote
      fi
    else
      OKS=0
    fi
  fi
}

# Called when the wired device is not active. Keeps the demoted state across a
# short re-enumeration, and only resets after a long absence (unplugged for
# good, user turned the link off) so the profile does not stay demoted forever.
inactive_tick() {
  ACTION=none
  if [[ $MODE != demoted ]]; then
    INACTIVE_SINCE=0
    return
  fi
  local now
  now=$(date +%s)
  if [[ $INACTIVE_SINCE == 0 ]]; then
    INACTIVE_SINCE=$now
  elif ((now - INACTIVE_SINCE >= INACTIVE_RESET)); then
    ACTION=reset
  fi
}

apply_action() {  # apply_action <demote|promote>
  case $1 in
    demote)
      set_metrics "$DEMOTED_METRIC" "$DEMOTED_METRIC"
      reapply "$WIRED_DEV"
      sleep 2
      if route_uses "$WIRED_DEV"; then
        log "reapply left the default route on $WIRED_DEV; reactivating $PROFILE_UUID"
        nmcli connection up "$PROFILE_UUID" >/dev/null 2>&1 || log "reactivation failed"
        sleep 2
        if route_uses "$WIRED_DEV"; then
          log "WARNING: default route still on $WIRED_DEV after demote"
        fi
      fi
      MODE=demoted
      DEMOTED_AT=$(date +%s)
      FAILS=0
      OKS=0
      log "demoted: $WIRED_DEV has no internet, traffic now uses another link"
      ;;
    promote)
      set_metrics "$NORMAL_V4_METRIC" "$NORMAL_V6_METRIC"
      reapply "$WIRED_DEV"
      MODE=normal
      FAILS=0
      OKS=0
      log "restored: $WIRED_DEV is reachable, wired-first is back"
      ;;
  esac
}

main() {
  [[ $EUID -eq 0 ]] || { printf 'net-failover: must run as root\n' >&2; exit 1; }

  local metric ok wifi
  metric=$(nmcli -g ipv4.route-metric connection show "$PROFILE_UUID" 2>/dev/null || true)
  if [[ $metric == "$DEMOTED_METRIC" ]]; then
    MODE=demoted
    DEMOTED_AT=$(date +%s)
    log "starting in demoted state (metric $DEMOTED_METRIC)"
  fi
  log "watching $PROFILE_UUID (wired-first, WiFi $WIFI_IFACE, interval ${INTERVAL}s)"

  while :; do
    WIRED_DEV=$(wired_dev)
    if [[ -z $WIRED_DEV ]]; then
      inactive_tick
      if [[ $ACTION == reset ]]; then
        log "wired link absent for ${INACTIVE_RESET}s; resetting metrics to normal"
        set_metrics "$NORMAL_V4_METRIC" "$NORMAL_V6_METRIC"
        MODE=normal
        INACTIVE_SINCE=0
      fi
      FAILS=0
      OKS=0
      sleep "$INTERVAL"
      continue
    fi
    INACTIVE_SINCE=0

    ok=0
    wifi=0
    probe "$WIRED_DEV" && ok=1
    # Only pay for the WiFi probe when it can change the outcome, and only
    # demote when WiFi itself demonstrably works (otherwise the machine would
    # be left with no working default route at all).
    if [[ $ok == 0 && $MODE == normal ]] && wifi_connected && probe "$WIFI_IFACE"; then
      wifi=1
    fi

    update_state "$ok" "$wifi"
    case $ACTION in
      demote)
        log "wired $WIRED_DEV failed ${FAIL_THRESHOLD} probes in a row; WiFi is verified"
        apply_action demote
        ;;
      promote)
        log "wired $WIRED_DEV answers again"
        apply_action promote
        ;;
    esac
    sleep "$INTERVAL"
  done
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
