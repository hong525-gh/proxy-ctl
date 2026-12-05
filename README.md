# proxy-ctl

A tiny Bash snippet that keeps your terminal's proxy environment
variables in sync with the GNOME system-proxy state — the same way
your browser already does.

## What it does

Every time you open a new interactive Bash shell, `proxy.sh`:

1. Reads GNOME's system proxy state via `gsettings`.
2. If it's `manual` **and** the configured host:port is reachable,
   exports `http_proxy` / `https_proxy` / `all_proxy` (+ uppercase
   variants) and `no_proxy`. `no_proxy` is built from GNOME's
   `ignore-hosts`, with only the local exceptions appended (`.local`,
   the kimi.com names, and the opencode.ai names). OpenCode uses a
   direct connection by default; there is no automatic proxy fallback
   when that direct connection fails.
3. Otherwise, unsets all of them so the shell goes direct.
4. Only prints anything (to `stderr`) when the state is anomalous —
   e.g. system proxy is on but the port is dead.

Non-interactive shells (`scp`, `rsync`, `sftp`, `git-over-ssh`,
`bash -c`) short-circuit at the very first line and touch nothing.

## Target environment

Designed and tested against one specific machine:

- Fedora Linux 44 (Workstation) / GNOME on Wayland
- Bash 5+
- GUI proxy tool: **v2rayN** with the **xray** core (since 2026-11-19 the
  production listener is **sing-box**; v2rayN/xray remains the rollback path)
- `127.0.0.1:10808` serves an HTTP + SOCKS mux (the only contract proxy.sh
  depends on, unchanged by the sing-box switch)

Other environments (KDE / XFCE, zsh / fish, WSL, SSH sessions
without D-Bus, GNOME `mode=auto` PAC) are explicitly out of scope.
See `DESIGN.md` for the full rationale.

## Install

```bash
mkdir -p ~/.config/proxy-ctl
cp proxy.sh ~/.config/proxy-ctl/proxy.sh
chmod +x ~/.config/proxy-ctl/proxy.sh

# then append this line to ~/.bashrc:
[ -f ~/.config/proxy-ctl/proxy.sh ] && . ~/.config/proxy-ctl/proxy.sh
```

Reload the current shell with `. ~/.bashrc`, or just open a new
terminal.

## Verify

```bash
$ env | grep -i proxy
http_proxy=http://127.0.0.1:10808
HTTP_PROXY=http://127.0.0.1:10808
https_proxy=http://127.0.0.1:10808
HTTPS_PROXY=http://127.0.0.1:10808
all_proxy=socks5://127.0.0.1:10808
ALL_PROXY=socks5://127.0.0.1:10808
no_proxy=localhost,127.0.0.0/8,::1,.local,.kimi.com,kimi.com,api.kimi.com,code.kimi.com,auth.kimi.com,telemetry-logs.kimi.com,.opencode.ai,opencode.ai,models.opencode.ai
NO_PROXY=localhost,127.0.0.0/8,::1,.local,.kimi.com,kimi.com,api.kimi.com,code.kimi.com,auth.kimi.com,telemetry-logs.kimi.com,.opencode.ai,opencode.ai,models.opencode.ai
```

Turn off system proxy in GNOME Settings → open a fresh terminal →
all of the above should be gone.

## Tests

```bash
$ bash test_proxy.sh
```

Offline: `gsettings` is mocked and the "xray port" is a throwaway
listener, so nothing real is touched. Covers the three behaviours
above plus "`no_proxy` really follows `ignore-hosts`" and
"non-interactive shells are untouched".

## Documents

- [DESIGN.md](DESIGN.md) — full design document (requirements,
  architecture, non-goals, scenario handling).
- [xray-client design](10_design/xray-client/design.md) — the current
  production proxy core design.
- [sing-box client design](10_design/sing-box-client/design.md) — the
  approved Scheme B design for a parallel sing-box client migration.
- [browser WebRTC hardening](10_design/browser-webrtc/README.md) — why a
  proxy does not cover WebRTC and how the Chrome policy / Firefox user.js
  close the real-IP leak.
- [net-failover](10_design/net-failover/design.md) — keeps the wired
  (USB-RNDIS) link preferred and demotes it automatically when its data
  plane dies, so WiFi takes over without manual switching.
- [proxy.sh](proxy.sh) — the script itself, ~110 lines of annotated
  Bash.
- [test_proxy.sh](test_proxy.sh) — offline acceptance tests.

## Change Log

- 2026-12-05 — What: refreshed the local (gitignored) `clash-verge-rev-guide.zh-CN.html` to the current node endpoint — `server: 156.238.127.216`, `port: 8443`, the §4.6/§5.7 ip.sb checks now expect 156.238.127.216, and a callout records the 2026-10-29 port change (443 → 8443) and the 2026-11-13 address change; also produced `~/Desktop/HK-REALITY-clash.txt` (outside the repo, mode 0600) as a paste-ready Clash Verge Rev profile for forwarding by email. | Why: the guide still carried 207.56.18.51:443, the values from before the two changes, so anyone following it cannot connect; the user asked for a plain-text copy to mail to another person. | Who: user instruction -> assistant executed. | When: 2026-12-05 21:00-21:10. | Where: `clash-verge-rev-guide.zh-CN.html` §3/§4.6/§5.7 (untracked via `.gitignore`), `README.md`; `~/Desktop/HK-REALITY-clash.txt`. | How: re-verified uuid / shortId / REALITY public key against the VPS config by SHA-256 comparison before reuse, validated the YAML with a parser, checked HTML tag balance; blast radius = one local guide and one file outside the repo (rollback: revert this merge; delete the desktop file).
- 2026-12-04 — What: google-ncr v1.2.0 — the extension now fetches https://www.google.com/ncr from its background worker (install / browser start / every 12 h) so Google issues the NID cookie, which suppresses country redirects server-side for navigations and SPA pagination alike; rules kept as a first-hop fallback, the .com.hk bounce limited to main_frame (cross-origin XHR redirects break CORS), Chrome's generated `_metadata/` untracked and gitignored; tests 7/7 incl. a CDP run that really clicks 下一页. | Why: v1.1.0 still broke on pagination — URL rewriting cannot cover requests the SPA issues without gws_rd, and the redirect decision is cookie-based. | Who: user report -> assistant re-diagnosed and fixed. | When: 2026-12-04 19:41-20:35. | Where: `10_design/google-ncr/`, `.gitignore`, `README.md`. | How: curl contrast (with NID a bare pagination URL returns 200, without it 302) then CDP-driven headless Chrome clicking the real next-page link (host stays www.google.com) (rollback: revert this merge and reload the extension).
- 2026-12-03 — What: google-ncr extension v1.1.0 — the redirect rules now also cover `xmlhttprequest` (Google's SPA pagination fetches, which bypassed the main_frame-only rule and got 302'd to google.com.hk) and a new rule bounces `google.com.hk/search` back to `www.google.com/search?...&gws_rd=cr`; tests 7/7; docs warn that Google's '更新位置信息' flow defaults to the browser Geolocation API (more precise than IP). | Why: user reported pagination broke /ncr and that the location-update flow made the fix worse. | Who: user report -> assistant fixed. | When: 2026-12-03 20:26-20:45. | Where: `10_design/google-ncr/`, `10_design/browser-webrtc/README.md`, `README.md`. | How: measured a real pagination URL (302 without gws_rd for both document and XHR, 200 with it), headless Chrome with the extension loaded stays on www.google.com for bare search, pagination and google.com.hk URLs (rollback: revert this merge and reload the extension).
- 2026-12-03 — What: recorded the evening outage in `10_design/vps-tailscale-exit-node.md` §6.13; disabled the stale `vpn-health.timer`, switched the xray outbound order back to `proxy` and restarted sing-box; on the VPS force-restarted the wedged `warp-svc` and restored WARP proxy mode on `127.0.0.1:40000`. | Why: most foreign sites failed (github/bbc/x/reddit) while Telegram worked — the stale timer (xray era, every 3 min) kept flipping the config to the backup egress (14 dial timeouts in 2 h), and the VPS xray routes akamai/fastly/cloudflare/github geos to a WARP SOCKS egress whose daemon had been wedged for 21 days (`deactivating`, IPC timeouts, port 40000 not listening). Client-side DNS pollution was ruled out: sing-box forwards domains to the VPS and never resolves them locally. | Who: user reported -> assistant diagnosed; the VPS sudo steps were run by the user. | When: 2026-12-03 19:13-20:12. | Where: `10_design/vps-tailscale-exit-node.md` §6.13, `README.md`; runtime: systemd user timer, `~/.config/xray/config.json`, VPS `warp-svc`. | How: layered comparison (client vs VPS DNS, primary vs backup egress, SSH SOCKS remote-DNS control) then targeted restarts; rollback: `systemctl --user enable --now vpn-health.timer` + `vpnctl use backup` + restart sing-box; the WARP state on the VPS is runtime-only.
- 2026-12-03 — What: added `10_design/google-ncr/` (MV3 extension that appends `gws_rd=cr` to every www.google.com/search navigation so it never redirects to a country domain; test script 5/5 incl. a headless load-extension run) and recorded the definitive root cause of the 宝安区 location chip. | Why: the user rejected the earlier 'coincidence' explanation and asked for a forced /ncr. | Who: user instruction -> assistant executed. | When: 2026-12-03 19:59-20:30. | Where: `10_design/google-ncr/`, `README.md`, `CHECKLIST.md`. | How: rendered google.com/search headless through the proxy with NO cookies, NO uule parameter, WebRTC sealed and a profile verified to contain no geographic data — Google still served 深圳市宝安区, and the sing-box journal showed every request leaving via the VPS exit (156.238.127.216); conclusion: Google's crowdsourced IP intelligence maps this VPN exit to Bao'an, Shenzhen (no client-side leak; only a different exit IP or Google's manual '选择区域' override changes it). For /ncr: measured that a real NID cookie or the `gws_rd=cr` URL parameter suppresses the country redirect (forged NID does not), and implemented the parameter approach (rollback: delete `10_design/google-ncr/`, remove the extension in chrome://extensions).
- 2026-12-03 (v1.2) — What: `net-failover` decides "did the demote take effect" with `ip route get` / `ip -6 route get` (the kernel's real choice) instead of grepping the default-route table, and probes each target with two packets (`-c 2 -i 0.3 -W 2`) (tests 18/18, 3 rewritten). | Why: the promote acceptance run at 08:18:21 worked, but at 08:19:03 the demote check printed `WARNING: default route still on ...` and reactivated a healthy connection: the demoted link keeps a metric-20000 default route in the table, which the old check counted as "still in use", even though traffic had already moved to WiFi. | Who: user ran the acceptance sequence and pasted the journal -> assistant diagnosed and fixed. | When: 2026-12-03 08:19-08:32. | Where: `10_design/net-failover/{net-failover.sh,test_net_failover.sh,design.md}`, `10_design/vps-tailscale-exit-node.md` §6.12, `README.md`. | How: `route_uses()` replaces `default_via()`, with a regression assertion that a standby 20000-metric route is not "in use"; reinstall with `sudo ./install.sh` (rollback: revert this merge and reinstall).
- 2026-12-03 (v1.1) — What: `net-failover` no longer resets the profile metric when the wired device merely disappears; it keeps the demoted state and only resets after a 600 s absence, and `install.sh` now runs `systemctl enable` + `restart` so a reinstall actually loads the new script (tests 15 -> 18). | Why: live acceptance showed the USB NIC re-enumerating (`enp0s20f0u4u2` -> `enp0s20f0u4u1`) between 07:48:13 and 07:48:20; the 1.0 reset at 07:48:19 re-armed the profile at metric 700 and the re-appearing link immediately took the default route back — with a dead link that would be a ~10 s outage on every re-enumeration (13 in one day on 2026-11-13). | Who: user ran the install and pasted the journal -> assistant diagnosed and fixed. | When: 2026-12-03 07:48-07:58. | Where: `10_design/net-failover/{net-failover.sh,install.sh,test_net_failover.sh,design.md}`, `10_design/vps-tailscale-exit-node.md` §6.12, `README.md`. | How: `inactive_tick` state plus 3 new offline assertions; reinstall with `sudo ./install.sh` (rollback: revert this merge and reinstall).
- 2026-12-03 — What: recorded why Google still shows 深圳宝安 after the WebRTC fix — Google's own IP database maps the HK exit 156.238.127.216 to Bao'an, Shenzhen; the search request is proven proxied (360/360 via `proxy-backup`, no direct/UDP), and Google's page itself reports that IP. Also fixed the leak test's control-group message when a system policy is installed. | Why: the user saw Shenzhen again after the policy took effect and the probe passed. | Who: user report -> assistant measured. | When: 2026-12-03 07:35-07:50. | Where: `10_design/browser-webrtc/{README.md,test_webrtc_leak.sh}`. | How: journal egress counts, Google's self-reported IP, the google.com->google.com.hk redirect and News/YouTube `gl=US` fallback; blast radius = docs and one test message (rollback: revert this merge).
- 2026-12-03 — What: added `10_design/net-failover/` (design.md, net-failover.sh, net-failover.service, install.sh, test_net_failover.sh) — a systemd watchdog that keeps the USB-RNDIS link preferred and demotes it (ipv4 route-metric 700 -> 20000, ipv6 auto -> 20000) after two failed data-plane probes while WiFi is verified, restoring wired-first after two good probes and a 60 s cooldown. | Why: the 2026-12-03 06:19-07:02 blackout — the USB link stayed `activated` with its 11-26 DHCP lease but stopped forwarding; NetworkManager kept it as the IPv4/IPv6 default and its own 300 s connectivity check never moved the route, so the machine had no network until the wired link was disconnected by hand. | Who: user chose the wired-first + watchdog option -> assistant designed, implemented and tested. | When: 2026-12-03. | Where: `10_design/net-failover/`, `README.md`, `CHECKLIST.md`, `10_design/vps-tailscale-exit-node.md` §6.12. | How: design first, then script/unit/tests; `test_net_failover.sh` 15/15 green against mocked nmcli/ping/ip; installation needs root (user runs `sudo ./install.sh`); blast radius = the default-route metric of one NetworkManager profile (rollback: `sudo ./install.sh --uninstall`).
- 2026-12-03 — What: corrected the Chrome WebRTC policy name from `WebRtcIPHandlingPolicy` to `WebRtcIPHandling` (both keys kept in the file for older builds); the leak test now prints a policy-name hint when it still sees a leak while a policy file exists. | Why: the 2026-12-02 file was installed and Chrome was restarted at 07:12, but `test_webrtc_leak.sh` still reported `112.97.204.9`; Chrome 157's policy registry (read from the binary with `strings`) contains `WebRtcIPHandling` and not the old name, so the policy was silently ignored. | Who: user question (reboot?) -> assistant verified and corrected. | When: 2026-12-03 07:12-07:25. | Where: `10_design/browser-webrtc/{chrome-webrtc-policy.json,README.md,test_webrtc_leak.sh}`. | How: `strings /opt/google/chrome/chrome` for the policy registry and enum values, then behavioural re-probe; the system policy file must be reinstalled by the user (root) and Chrome restarted (rollback: delete the policy file and restart Chrome).
- 2026-12-02 — What: added `10_design/browser-webrtc/` (policy file, Firefox `user.js`, `test_webrtc_leak.sh`, README) and installed the Firefox pref in both profiles; the Chrome policy still needs one root-owned install (`/etc/opt/chrome/policies/managed/webrtc.json`). | Why: the proxy only covers HTTP(S)/SOCKS, so WebRTC ICE went out directly and STUN returned the real public IP `112.97.204.9` (Shenzhen Unicom) even in incognito; any page, not just Google, can read it. | Who: user instruction -> assistant executed. | When: 2026-12-02 10:20-10:45. | Where: `10_design/browser-webrtc/`, `~/.mozilla/firefox/*/user.js`, `README.md`, `CHECKLIST.md`. | How: behavioural probe (headless Chrome + a local slow-response server) proved the leak and the fix (`webrtc.ip_handling_policy=disable_non_proxied_udp` yields no public srflx candidate); the CLI switch `--force-webrtc-ip-handling-policy` and user-level policy files were measured to have no effect; blast radius = WebRTC calls may stop working (rollback: delete the policy file / `user.js` and restart the browser).
- 2026-12-02 — What: fixed Google traffic leaking to `direct` — `config.template.json` now carries a Google override rule (`domain` + `domain_suffix`, 16 apexes) placed before `geosite-cn`, routed to `__FINAL_OUTBOUND__` so the primary/backup mode is unchanged; `singboxctl.sh` resolves that placeholder in rules and `validate` gained a static check plus a rule-set audit that decompiles `geosite-cn.srs` and refuses to start when a Google domain is not covered; `test_singboxctl.sh` grew 3 assertions and a negative regression test (19/19 green); design §7.8 / §14 SB-R13 / §15.2 / §17 updated. | Why: user reported Chrome incognito showed a Shenzhen district while browsing Google; `geosite-cn.srs` ships 52 Google domains (`dl.google.com`, `fonts.googleapis.com`, `clientservices.googleapis.com`, `safebrowsing.googleapis.com`, `www.gstatic.com`, ...) that matched the CN domain rule, left via `direct` with the real public IP (112.97.204.9, Shenzhen Unicom) and timed out (6 s) because direct Google is blocked. | Who: user report -> assistant diagnosed and executed. | When: 2026-12-02 10:0x. | Where: `10_design/sing-box-client/{config.template.json,singboxctl.sh,test_singboxctl.sh,design.md}`, `CHECKLIST.md`, `README.md`; runtime config and `sing-box-client.service`. | How: doc-first edit, tests green, production validate green (`google audit: ok (52 ...)`), service restarted, journal re-checked — `safebrowsing.googleapis.com`/`www.gstatic.com`/`fonts.googleapis.com`/`dl.google.com`/`update.googleapis.com`/`clientservices.googleapis.com` now leave via `outbound/vless[proxy-backup]` while `www.baidu.com` stays `direct` (rollback: revert this merge and restart the service, or `vpnctl on` to fall back to xray).
- 2026-11-27 — What: 新增 `10_design/vps-tailscale-exit-node.md` §6.11 — 平板经 Tailscale 访问本机变慢的根因（`mifi-usb-test` 的 `ipv6.method: disabled` 使 USB 链路无全局 IPv6，两端无共同地址族 → DERP(hkg/sin) 中继 0.5–4s；同一台 M245 的 Wi-Fi 链路带 IPv6 → 与平板直连 87–122ms），并把 `mifi-usb-test` 改为 `ipv6.method auto`、`M245_A953` 的 `ipv4.route-metric` 改为 800（IPv4 默认走 USB）；CHECKLIST 增一条 relay/IPv6 判读检查项。 | Why: 用户报障平板连本机卡；实测排除丢包与 API 端点（国内 DNS 与 `api.deepseek.com` 各 30 包 0% 丢包，两端点各 25/25 HTTPS 成功），定位到链路选择（IPv6 决定直连或中继）与 Wi-Fi 空口抖动（网关 1.4–211ms vs USB 0.34–0.93ms）。 | Who: 用户报障并决策 → 助手诊断与实施。 | When: 2026-11-27. | Where: `10_design/vps-tailscale-exit-node.md` §6.11+§7、`README.md`、`CHECKLIST.md`；本机 NM 配置 `mifi-usb-test`/`M245_A953`。 | How: 先用 `tailscale status`/`ping`/`netcheck`/`debug netmap` 与分接口 ping 定位，再改 NM 配置并 `nmcli dev reapply`，实测默认路由、网关 RTT、平板 `direct`、API 25/25；blast radius = 本机默认路由与 IPv6 行为（Wi-Fi 降为备用）；回滚：`nmcli con mod mifi-usb-test ipv6.method disabled`、`nmcli con mod M245_A953 ipv4.route-metric 600` + 各自 `nmcli dev reapply <dev>`，文档回滚 = revert 本次合并。
- 2026-11-19 — What: doc cleanup — TODO.md: retired completed items 6 (IP migration; only the provider-side old-IP netplan removal remains) and 3 (duplicate of 4.4), moved closed item 5 (ts.net ownership) into `vps-tailscale-exit-node.md` §6.10, added sing-box-production status notes to items 1/2/4.7; AGENTS.md Repository Status rewritten (was stale "empty repo"); CHECKLIST.md gained the tailnet/CGNAT lesson; stopped debug scripts moved to `~/.local/state/vpn/attic-20261119/` (not deleted). | Why: user instruction — completed todos should be deleted, stale content updated. | Who: user instruction -> assistant executed. | When: 2026-11-19. | Where: `TODO.md`, `AGENTS.md`, `CHECKLIST.md`, `10_design/vps-tailscale-exit-node.md`, `~/.local/state/vpn/`. | How: facts verified first (tailnet SSH confirmed old IP still on eth0; watch processes long stopped); scripts moved, not deleted (rollback: revert this commit; move scripts back from the attic directory).
- 2026-11-19 — What: fixed tailnet traffic leaking into the proxy — template now routes `100.64.0.0/10` (CGNAT) and `.ts.net` to `direct` explicitly, with a matching offline assertion in `test_singboxctl.sh`. | Why: after the cutover, `http://100.105.202.118:8080/quiz` took 3.19s+ because sing-box's `ip_is_private` does not cover the CGNAT range, so tailnet IPs fell through to `route.final` and hairpinned via the VPS; the design rule "tailnet goes direct" was lost in implementation. | Who: user report -> assistant executed. | When: 2026-11-19 22:14. | Where: `10_design/sing-box-client/{config.template.json,test_singboxctl.sh,design.md}`; evidence `~/.local/state/sing-box-client/cutover/2026-11-19-tailnet-direct-fix.md`. | How: doc-first edit, 16/16 tests + production validate green, service restarted; quiz now 0.189s via `outbound/direct[direct]` (rollback: revert this commit and restart, or `vpnctl on`).
- 2026-11-19 — What: production cutover — sing-box now owns 10808-10811 (`sing-box-client.service`, enabled), xray is disabled but untouched as the rollback path (`vpnctl on`); GNOME system proxy unchanged (`manual`, 127.0.0.1:10808); `singboxctl.sh` gained the `SINGBOXCTL_PROFILE` switch. | Why: user instructed "直接切换" after the staging first run passed. | Who: user instruction -> assistant executed. | When: 2026-11-19 21:32-21:45. | Where: systemd user services, GNOME proxy, `10_design/sing-box-client/`; evidence `~/.local/state/sing-box-client/cutover/2026-11-19-production-cutover.md`. | How: design section 13.2 seven-step sequence plus a real rollback drill (xray restored and re-replaced); all test suites green (rollback: `systemctl --user stop sing-box-client.service && vpnctl on`).
- 2026-11-19 — What: staged the sing-box client for real use — source baseline (sing-box 1.14.1 + official rule-sets with SHA256 evidence), generator/validator/test service under `10_design/sing-box-client/`, first live run on ports 18080-18083 with journal scrub hardening; xray and ports 10808-10811 untouched. | Why: execute the approved Scheme B in its staging phase. | Who: user instruction -> assistant executed. | When: 2026-11-19. | Where: `10_design/sing-box-client/`, `~/.local/{lib,share,state}/sing-box*/`, systemd user unit `sing-box-client-test.service`. | How: branch commits `808eab9`, `a23a835` merged via `cfe3bb8`, `28d0b2c`; hardening commit `9549400`; full evidence in `~/.local/state/sing-box-client/` (rollback: `systemctl --user stop sing-box-client-test.service` and revert the named commits).
- 2026-11-19 — What: process-mistake record — commits `9549400` and `1ee49e0` were both made directly on `main` and pushed, bypassing the branch-then-merge rule **twice in one day**; installed repo-local `.git/hooks/pre-commit` that hard-blocks direct commits on `main`/`master` (merge commits unaffected). | Why: after each merge the shell was still on `main` and the commit landed there by oversight; the first "check the branch before committing" prevention proved to be theater — the check ran and the chain continued anyway, so prevention had to become mechanical per the mistakes rule. | Who: assistant mistake, self-reported. | When: 2026-11-19. | Where: commits `9549400` and `1ee49e0` on `main`; guard at `.git/hooks/pre-commit` (local, not version-controlled). | How: contents were fully tested beforehand, so history was kept rather than rewritten; hook verified to reject a test commit on `main` with exit 1 (rollback of this entry: revert the merge of this branch; remove the hook by deleting `.git/hooks/pre-commit`).
- 2026-11-19 — What: added the approved sing-box Scheme B design under `10_design/sing-box-client/` and linked it with the xray Scheme A design. | Why: user approved a documented client-side sing-box + Tailscale migration before implementation. | Who: user instruction -> assistant executed. | When: 2026-11-19. | Where: `README.md`, `10_design/xray-client/design.md`, and `10_design/sing-box-client/design.md`. | How: hand edit after protocol compatibility and project-architecture review; blast radius is documentation only (rollback: revert the `sing-box-client-design` merge commit).
- 2026-11-19 — What: added `.opencode.ai`, `opencode.ai`, and `models.opencode.ai` to the local `no_proxy` exceptions and documented direct-first behavior without automatic proxy fallback. | Why: user confirmed that OpenCode works directly and wants to avoid proxy-related resets unless direct connectivity fails. | Who: user instruction -> assistant executed. | When: 2026-11-19. | Where: `README.md`, `DESIGN.md`, `proxy.sh`, `test_proxy.sh`, and `~/.config/proxy-ctl/proxy.sh`. | How: updated documentation before code, added an offline assertion, and synchronized the verified script to the installed copy; blast radius is limited to OpenCode domain routing in newly started shells (rollback: restore `~/.config/proxy-ctl/proxy.sh.backup-20261119-direct-opencode-ai` and revert the `direct-opencode-ai` merge commit).

## License

MIT
