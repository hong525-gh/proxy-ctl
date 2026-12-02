#!/usr/bin/env bash
# install.sh — install or remove the net-failover watchdog (needs root).
#
#   sudo ./install.sh              install + enable + start
#   sudo ./install.sh --uninstall  stop + remove + reset the route metrics
#   sudo ./install.sh --status     show service state and current metrics
set -euo pipefail

PROFILE_UUID="b6ce4854-528b-4afe-bd4a-eef29ea5b60a"
NORMAL_V4_METRIC=700
NORMAL_V6_METRIC=-1
SCRIPT=/usr/local/sbin/net-failover.sh
DOCDIR=/usr/local/share/doc/net-failover
UNIT=/etc/systemd/system/net-failover.service
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

need_root() {
  [[ $EUID -eq 0 ]] || { echo "install.sh: must run as root (sudo $0 $*)" >&2; exit 1; }
}

reset_metrics() {
  nmcli connection modify "$PROFILE_UUID" \
    ipv4.route-metric "$NORMAL_V4_METRIC" ipv6.route-metric "$NORMAL_V6_METRIC" >/dev/null
  local dev
  dev=$(nmcli -t -f UUID,DEVICE connection show --active 2>/dev/null |
    awk -F: -v u="$PROFILE_UUID" '$1 == u { print $2; exit }')
  [[ -n $dev ]] && nmcli device reapply "$dev" >/dev/null 2>&1 || true
  echo "route metrics reset to $NORMAL_V4_METRIC / $NORMAL_V6_METRIC"
}

case ${1:-} in
  --uninstall)
    need_root "$@"
    systemctl disable --now net-failover.service 2>/dev/null || true
    rm -f "$UNIT" "$SCRIPT" "$DOCDIR/design.md"
    rmdir "$DOCDIR" 2>/dev/null || true
    systemctl daemon-reload
    reset_metrics
    echo "net-failover removed"
    ;;
  --status)
    systemctl --no-pager --full status net-failover.service || true
    nmcli -f ipv4.route-metric,ipv6.route-metric connection show "$PROFILE_UUID" || true
    ;;
  "")
    need_root "$@"
    install -Dm755 "$HERE/net-failover.sh" "$SCRIPT"
    install -Dm644 "$HERE/design.md" "$DOCDIR/design.md"
    install -Dm644 "$HERE/net-failover.service" "$UNIT"
    systemctl daemon-reload
    systemctl enable net-failover.service
    # restart (not just enable --now): a reinstall must pick up the new script
    systemctl restart net-failover.service
    echo "net-failover installed; follow it with: journalctl -u net-failover -f"
    ;;
  *)
    echo "usage: $0 [--uninstall|--status]" >&2
    exit 2
    ;;
esac
