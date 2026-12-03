# VPS Tailscale Exit Node 与远程访问架构（2026-10-28 建立，10-29 修订）

2026-10-28 完成部署与体检；2026-10-29 处理"代理断连 + VPS tailnet 掉线"事件并修订。
本文档不含任何密钥/UUID/token；密钥位置见文末「安全说明」。

## 1. 设备与地址清单

| 设备 | tailnet 名称 | Tailscale IP | 备注 |
|------|-------------|--------------|------|
| 本机 Fedora | `fedora` | `100.105.202.118` | dsh Web UI 宿主机 |
| 境外 VPS（香港，1C/1G/50G/10M 不限流量，HK-VP02-A） | `vm-z4ziutm3` | `100.118.65.105` | exit node + xray 代理同机 |
| 手机 OnePlus | `hong-oneplus-2v` | `100.81.67.71` | 经 exit node 上 Google |
| 平板 OPPO | `oppo-pad-mini` | `100.119.198.113` | — |

- VPS SSH 从本机连接，别名：`hong`（配置在 `~/.ssh/config`，公网 IP `156.238.127.216`
  （2026-11-13 由 `207.56.18.51` 迁移而来，旧段 207.56/207.57 被服务商退役，过渡期内
  旧 IP 仍挂在 eth0 上），端口 22，用户 `hong525`，仅密钥登录）。
- VPS 系统：Ubuntu 22.04.1 LTS，x86_64。
- **VPS 有 ufw 防火墙（10-29 才发现）**：INPUT 默认 DROP，只放行 22 和代理端口。
  代理换端口时必须同步 `sudo ufw allow <端口>/tcp`，否则换完即死。

## 2. VPS 上的 Tailscale（exit node）

- 安装：官方脚本 `curl -fsSL https://tailscale.com/install.sh | sh`，版本 **1.104.4**
  （commit 9382131983ca16de1357091618fd903e35db3c4e），systemd `tailscaled` 常驻。
- IP 转发持久化在 `/etc/sysctl.d/99-tailscale.conf`：

  ```
  net.ipv4.ip_forward = 1
  net.ipv6.conf.all.forwarding = 1
  ```

- 入网与声明 exit node（2026-10-28 执行过一次，浏览器交互授权完成）：

  ```bash
  sudo tailscale up --advertise-exit-node --accept-dns=false
  ```

- **admin 后台批准（每次重装/重置后必须重做）**：
  [login.tailscale.com/admin/machines](https://login.tailscale.com/admin/machines)
  → `vm-z4ziutm3` → Edit route settings → 勾选 Use as exit node。
- **DNS 解耦（重要坑，2026-10-28 已修）**：`tailscale up` 默认用 MagicDNS 接管
  `resolv.conf`（写入 `nameserver 100.100.100.100`），会让 VPS 上 xray 的 freedom
  出站解析依赖 tailscaled 进程。已用 `--accept-dns=false` 修复。**以后在 VPS 上
  重跑 `tailscale up` 时必须带 `--accept-dns=false`，否则坑会回来。**
- **系统 DNS 现状（2026-10-29 起）**：`resolv.conf` 为 `223.5.5.5` + `114.114.114.114`。
  原因：这台三网优化机器到 8.8.8.8 / 1.1.1.1 的 **UDP 53 被掐死**（实测超时），
  原配置（10-11 遗留）只有 8.8.8.8 一个且无备用，等于全机失解析。
  备份在 `/etc/resolv.conf.bak-20261029`。**注意**：中国公共 DNS 对 Google 等被封域名
  会返回污染答案（实测 www.google.com 解析到 Facebook 段 IP），所以 xray 服务端
  不能依赖系统 DNS——已在 xray 配置内置 DoH 解决（见第 5 节）。
  `resolv.conf` 是普通文件，重启后可能被 cloud-init/DHCP 覆盖复原；若复发需改
  netplan/systemd-resolved 做永久固化。
- **tailnet 全局 DNS（2026-10-29 部署）**：VPS 上运行 dnsproxy（v0.86.0，
  `/usr/local/bin/dnsproxy`，systemd `dnsproxy.service`），仅监听
  `100.118.65.105:53`，上游为 DoH（`https://1.1.1.1/dns-query`、
  `https://8.8.8.8/dns-query`），带缓存与乐观缓存，`--ipv6-disabled`（本机无
  IPv6 路由，强制 A 记录避免客户端空等）。用途：tailnet 全局 nameserver 指向它后，
  各设备 DNS 查询全程在 WireGuard 隧道内到 VPS，再经 DoH 出境——UDP 53 不暴露在
  易被掐的路径上，也不经中国 DNS（无污染）。admin 后台 DNS 页将 nameserver 设为
  `100.118.65.105` 并开 Override local DNS 后生效。
  来源与哈希：GitHub AdguardTeam/dnsproxy v0.86.0（2026-10-01），
  `dnsproxy-linux-amd64-v0.86.0.tar.gz` sha256
  `17ac43f76ebfcedf547c663f6f31aa70e68b8eb6fc41d2fc37d3bfe21a2ced66`（下载时校验通过）。

### 客户端使用

- 手机：Tailscale app → Use exit node → 选 `vm-z4ziutm3`。
  注意 Android 端 "App split tunneling" 里勾选的应用是**绕过** Tailscale（语义是反的），
  浏览器不要勾选，否则既出不了境也访问不了 tailnet。
- Fedora 临时接管全部流量（一般不用，见第 4 节决策）：

  ```bash
  sudo tailscale up --exit-node=vm-z4ziutm3 --exit-node-allow-lan-access
  # 切回：
  sudo tailscale up --exit-node=
  ```

## 3. 手机访问 Fedora 的 dsh Web UI

dsh 版本 0.2.1-rc.2。配置在 `~/.dsh/profiles/web/cordis.patch.yml`（2026-10-28 追加，
原有 llm-deepseek 等条目保留）：

```yaml
- id: webserver
  config:
    host: '100.105.202.118'
    port: 3080
```

原理与坑（均已在源码中核实）：

- webserver 加载器在**载入时**拒绝通配地址（`0.0.0.0`），不是只有 CLI 拒绝
  （`dsh-host-webserver/lib/index.js:255`）。绑 tailscale0 的具体 IP 既过校验，
  又只暴露给 tailnet，比 `0.0.0.0` 更安全。
- 监听 IP 自动通过 /api 信任栅栏，**不需要** `trustedHosts`（该键属于 `connection`
  加载器，写在 `webserver` 下无效）。
- Tailscale IP 若变化需同步改此文件（`tailscale ip -4` 查新值）。
- 防火墙无需配置：`tailscale0` 落入 firewalld 默认 zone `FedoraWorkstation`，
  该 zone 已放行 `1025-65535/tcp`。

使用方式：Fedora 上 `dsh web --no-open` 启动后，**必须用终端打印的带
`?token=...` 的完整 URL 访问**（token 每次启动重新生成、只存在内存里，
直接访问根路径会 401）。手机打开一次后种下 cookie，之后裸地址即可。

注意：本机 shell 有全局代理（`http_proxy=127.0.0.1:10808`），本机自测 dsh 要加
`curl --noproxy '*'`，否则结果是代理伪造的假象。

## 4. 架构决策：手机走 exit node，Fedora 保留智能分流代理

2026-10-28 讨论定调。依据：

- **同机同管**：xray 代理和 Tailscale exit node 都在这台 VPS 上，共享同一个
  10M 端口和同一个 IP——带宽、单点故障两者等价，不构成选择依据。
- **分水岭是分流粒度**：Fedora 现有 xray 客户端是 GFW-list 智能分流（国内直连满速）；
  Tailscale exit node 是全有或全无，国内 CDN 流量（dnf/docker/aria2/B站）会被拖进
  10M 香港管子。Linux 桌面端没有官方 per-app 分流（该功能 Android 独占，
  官方文档：tailscale.com/docs/features/client/android-app-split-tunneling；
  Windows 同类需求 github.com/tailscale/tailscale/issues/15489 仍 open）。
- **指纹**：xray 的 TLS 伪装 vs WireGuard 可识别的 UDP 握手——跨境 UDP 晚高峰
  被 QoS 是常态（当晚实测有丢包）。
- 手机受 Android 单 VPN 槽限制，代理 app 与 Tailscale 不能共存，exit node 是唯一解。

实测数据（2026-10-28 晚高峰 ~20:20）：Fedora↔VPS 初为 DERP 香港中继（282ms），
NAT 打洞后转 UDP 直连（214ms，4 包丢 1）；tailnet 隧道吞吐下行 9.6 Mbps /
上行 8 Mbps（跑满 10M 端口）。

## 5. VPS 代理配置（2026-10-29 重大变更：端口 443→8443 + 内置 DoH）

服务端 xray（`/usr/local/etc/xray/config.json`，systemd `xray.service`）：

- VLESS + XTLS Vision（`xtls-rprx-vision`）+ **Reality**，decoy `www.nvidia.com`
  （实测 TLS 1.3 + HTTP/2 健康）。xray 26.3.27；内核 BBR + fq 已开；sniffing 已开；
  BT 出站已封；日志 loglevel warning（走 journald，`/var/log/xray/*.log` 为空属正常）。
- **端口 8443**（2026-10-29 自 443 改来，原因见第 6 节事件记录）。ufw 已放行
  8443/tcp；443/tcp 的 ufw 规则保留未删，便于回滚。
  **注意 xray 官方警告**：Reality 监听非 443 端口本身是一个弱特征
  （"Listening on non-443 ports may get your IP blocked by the GFW"）——
  若 8443 再次被干扰，考虑换回 443 或换 IP，不要无限换端口。
- **内置 DoH（2026-10-29 新增）**：顶层 `"dns"` 模块，servers 为
  `https://1.1.1.1/dns-query`、`https://8.8.8.8/dns-query`、`localhost`（兜底）；
  freedom 出站 `domainStrategy: "UseIPv4"`（强制 IPv4，本机无 IPv6 路由）。
  原因：系统 DNS（中国公共 DNS）对 Google 等域名返回污染答案，
  而干净 DNS 的 UDP 53 在此机被掐、DoH（TCP 443）畅通。xray 出站解析自此
  不依赖系统 DNS。
- Fedora 客户端（`~/.config/xray/config.json`）：`fingerprint: chrome`、
  `mux.enabled: false`、服务器端口已同步为 8443。备份 `config.json.bak-20261029`。
- **手机端若也直连此节点（非 exit node 方式），节点配置里的端口要同步改成 8443。**
- SSH 加固：`PermitRootLogin no`、仅密钥登录；2026-10-28 清理了 sshd_config
  第 124 行的死配置 `PasswordAuthentication yes`（生效的一直是第 58 行的 no）。

## 6. 故障排查手册 + 2026-10-29 事件记录

「断联」定位三步法（断联发生当下在 Fedora 执行）：

```bash
ping -c 4 207.56.18.51                            # IP 层是否被墙
curl -v telnet://207.56.18.51:8443 --max-time 5   # 代理端口可达性
```

- ping 通 + 端口通 + 代理仍断 → 进服务端查 DNS（见下）
- ping 通但端口不通 → 端口被定向封锁
- ping 不通 → IP 被临时封锁或 VPS 商网络问题

服务端快速体检（SSH `hong` 后执行，均无需 sudo）：

```bash
systemctl status xray --no-pager | head -12   # 运行时长/重启
uptime; free -h                                # 负载/内存
tailscale status                               # tailnet 连通
grep -v "^#" /etc/resolv.conf                  # 系统 DNS 是否被覆盖
dig +time=3 +tries=1 www.google.com A +short   # DNS 污染检查：答 142.2*/172.2* 等才正常；
                                               # 答 31.13.*（Facebook 段）或 2001::1 即被污染
```

### 2026-10-29 事件：代理断连 + VPS tailnet 掉线（三个叠加根因）

1. **系统 DNS 死亡**：resolv.conf 唯一的 8.8.8.8 的 UDP 53 被掐（1.1.1.1 同样死，
   中国 DNS 畅通）→ 全机失解析 → xray 出站解析失败（代理断）、tailscaled 无法
   重连控制面（节点掉线）。修复：换 223.5.5.5 + 114.114.114.114。
2. **DNS 污染（修复 1 后暴露）**：中国公共 DNS 对 www.google.com 返回 Facebook 段
   假 IP → 代理链路通但 Google 仍打不开。修复：xray 内置 DoH + UseIPv4。
3. **控制面 TLS 路径延迟**：VPS→controlplane.tailscale.com（美国）TCP 秒连但
   TLS 握手被延迟 ~5.5s（GitHub 仅 0.18s，目的地特异性；ICMP/MTU 均正常），
   超过 tailscaled 登录超时（约 5s，无环境变量可调）→ tailscaled 反复登录失败。
   **无服务端解法，等路径自愈；tailscaled 永久重试，状态文件完好，恢复后自动上线，
   无需重新浏览器授权。**
   教训：tailscaled"半掉线"（控制面断、数据面活）时**不要轻易重启 tailscaled**——
   重启后数据面也断，且重登依赖当时不可用的控制面。

**复盘修正（2026-10-29 晚，回答"是否与 exit node 有关"时补记）**：

- 当天上午曾把代理故障归因为"GFW 对 IP:443 定向干扰"，**复盘后认为该诊断证据不足**：
  openssl 直连 443 秒通（链路层健康）；失败均表现为连接建立后挂起
  （符合服务端 DNS 重试风暴特征，openssl 测试不经过服务端 DNS）；换端口后
  并未先用未污染域名（gstatic）单独验证 443 是否恢复，无法排除"换端口并非必要"。
- 当日夜间实测 8.8.8.8 / 1.1.1.1 的 UDP 53 **已自行恢复**（返回正确 Google IP）——
  说明 UDP 53 死亡是数小时的瞬时路径/服务商问题，不是定向封锁。
- 结论：本次代理故障主因是 **DNS 连锁故障**（UDP53 瞬时死亡 → 换中国 DNS →
  撞上污染 → 内置 DoH 根治），与手机走 exit node **大概率无直接因果**。
  旁证：整个故障期间 UDP 41641（tailnet）始终畅通（74ms pong），IP 未被整体拉黑。
  但因无 GFW 侧数据，无法 100% 排除 exit node 流量画像的间接影响。
- tailscaled 于当日傍晚自动重连上线（如预判，无需重新授权），exit node 恢复可用。

### 2026-11-03 IPv6 复测结论

- VPS 无任何全局 IPv6：netplan 只有 IPv4 段；`accept_ra` 置 2 观察 18 秒仍**收不到任何 RA**，说明该线路没有 IPv6 分配（不是被 forwarding 抑制）。
- 因此「给 VPS 开 IPv6」这条路堵死，除非向服务商申请 /64；客户端侧改为：优先 IPv4（gai.conf）+ 对 Telegram/Google 的 IPv6 前缀做快速拦截。
- 若日后服务商分配了 IPv6：先删掉 xray 的首条 block 规则、再删 `/etc/gai.conf`，然后 `vpnctl check` 应显示 `ipv6 ok`。
- **跟进项**：向服务商咨询/申请 IPv6 这件事已整理成待办，见 `../TODO.md` 待办 1（含工单措辞、配置步骤、验收标准与回滚）。

## 6.5 WARP 出口分流（2026-11-04）

**问题**：2026-11-04 早晨用户报「代理又开始卡」。实测（全部在 VPS 上直接跑，不经隧道）：

| 目标 | 路径 RTT | 单连接吞吐 |
|---|---|---|
| Cloudflare（speed.cloudflare.com / cdnjs） | 5.3ms | **37–46 KB/s** |
| OVH（proof.ovh.net，绕远 176ms） | 176ms | **319 KB/s** |

低延迟 + 低吞吐，且 4 并发时每条仍约 36 KB/s（合计 145 KB/s），判断为**到 Cloudflare/Fastly 方向的单流限速**，不是丢包、不是距离、不是隧道问题（本机↔VPS 0% 丢包、RTT 215ms、4 并发隧道合计约 750 KB/s）。

**处置**：在 VPS 上装 Cloudflare WARP（免费），以 `proxy` 模式提供本地 SOCKS5（127.0.0.1:40000），再让 VPS 的 xray 把 Cloudflare / Fastly / GitHub 的流量走这个出站。

```json
// /usr/local/etc/xray/config.json（备份 config.json.bak-20261104-warp）
"outbounds": [..., {"protocol":"socks","tag":"warp","settings":{"servers":[{"address":"127.0.0.1","port":40000}]}}],
"routing": {
  "domainStrategy": "IPIfNonMatch",          // 没有它 ip 规则不会对域名生效
  "rules": [
    {"type":"field","protocol":["bittorrent"],"outboundTag":"block"},
    {"type":"field","domain":["github.com","githubusercontent.com","githubassets.com","github.io","githubapp.com","ghcr.io"],"outboundTag":"warp"},
    {"type":"field","ip":["geoip:cloudflare"],"outboundTag":"warp"},
    {"type":"field","ip":["geoip:fastly"],"outboundTag":"warp"}
  ]
}
```

**效果**（同一时段、经隧道实测）：

| 目标 | 改前 | 改后 |
|---|---|---|
| cdnjs（Cloudflare） | 36 KB/s / 18.5s | **304 KB/s / 2.2s** |
| speed.cloudflare.com | 41 KB/s | **233 KB/s** |
| github.com | 54 KB/s / 9.7s | **250 KB/s / 2.1s** |
| OVH（对照组，非 CF/Fastly） | 278 KB/s | 278 KB/s（未受影响） |

**保活**：`/usr/local/bin/warp-keepalive` + `warp-proxy.timer`（每 1 分钟检查 `warp-cli status`，掉线就重连）。已实测：手动 `warp-cli disconnect` 后跑一次 keepalive 即恢复 `Status update: Connected`。

**回滚**：`sudo cp /usr/local/etc/xray/config.json.bak-20261104-warp /usr/local/etc/xray/config.json && sudo systemctl restart xray`；WARP 本身 `sudo systemctl disable --now warp-proxy.timer && sudo warp-cli disconnect`（卸载：`sudo apt remove cloudflare-warp`）。

**注意**：WARP 官方定位是「个人设备客户端」，装在服务器上做出站属灰色用法，且依赖 UDP 2408；若服务商策略变化可能失效。失效时的表现是「Cloudflare/Fastly/GitHub 打不开或很慢（socks 出站不可用）」，其余站点不受影响——此时上面的回滚可立刻恢复原状。

## 6.6 Telegram 分流走 Tailscale（2026-11-05）

**问题**：2026-11-04 傍晚与 2026-11-05 清晨，Fedora → VPS 的公网路径出现成片丢包（60 包采样丢包 27.5% / 52.5% / 46.7%，RTT 稳定 216 ms；`mtr` 显示丢包集中在第 7 跳 `219.158.7.21` 联通国际出口 86.7%，其后 NTT 各跳干净）。后果：每条新连接都要对 VPS 重做一次 TCP + REALITY 握手，`mux` 关闭时 SYN 重传把握手从 0.2 s 拉到 1–3.4 s（10 次采样 8 次 > 1 s）；`tg_jlpt_bot` 的 `sendMessage` 撞 10 s `CONNECT_TIMEOUT`，长轮询卡过 120 s 触发看门狗重启（当日 03:32、03:36、06:17、06:22、06:27）。

**思路**：Tailscale 始终维持一条长连接（WireGuard UDP 或 DERP 中继），应用新建的连接只在隧道内部开流，**不需要在丢包链路上重新握手**，正好避开该故障点。同条件下实测：坏窗口里 3 MB 传输走公网 44.8 s（~67 KB/s），走 Tailscale 5.46 s（~550 KB/s）；链路恢复后两条路基本持平（Telegram 302 / 1.9 s，2 MB 吞吐 625 vs 635 KB/s）——即 Tailscale 不是更快，而是更抗抖动。

**改动**（Fedora 客户端 `~/.config/xray/config.json`，备份 `config.json.bak-20261105`）：

```jsonc
// outbounds 追加：与 proxy 出站逐字段相同，仅 tag 与地址不同
{"tag":"proxy-ts","protocol":"vless",
 "settings":{"vnext":[{"address":"100.118.65.105","port":8443,
   "users":[{"id":"<与 proxy 相同的 UUID>","encryption":"none","flow":"xtls-rprx-vision"}]}]},
 "streamSettings": { /* REALITY 参数与 proxy 完全一致 */ }}

// routing.rules：只改 Telegram 两条规则的目标，其余不动
// rule 2  domain=[geosite:telegram, domain:telegram.org, telegram.me, t.me, telesco.pe] -> proxy-ts
// rule 3  ip=[geoip:telegram] -> proxy-ts
```

`proxy` 仍是 outbounds 第一项（未匹配流量的默认出口），Google/其它域名照旧走 `proxy`。

**验证**：

```bash
XRAY_LOCATION_ASSET=$HOME/.local/share/xray xray run -test -c /tmp/xray-candidate.json   # Configuration OK.
systemctl --user restart xray-client.service
ss -tn | grep 100.118.65.105:8443      # 隧道确实建在 tailnet 地址上
journalctl --user -u xray-client -f | grep accepted   # Telegram -> proxy-ts，Google -> proxy
```

已实测：`//api.telegram.org:443 [socks -> proxy-ts]`，`//www.google.com:443 [socks -> proxy]`，Telegram 10/10 成功，6 条 ESTAB 连接落在 `100.105.202.118 → 100.118.65.105:8443`。

**代价与回滚**：

- Tailscale 目前走 **DERP(hkg) 中继**（`tailscale ping` 显示 `via DERP(hkg)`，非直连 UDP）。若 DERP 或控制面不可用，Telegram 流量会一起断，其余流量不受影响；需要自动回退时可加 Xray `observatory` + `balancer`（`fallbackTag: proxy`），当前未启用。
- 回滚：`cp ~/.config/xray/config.json.bak-20261105 ~/.config/xray/config.json && systemctl --user restart xray-client.service`。

## 6.7 2026-11-09 平板 DNS 失效：客户端版本，不是服务器

**症状**：平板（OPPO Pad Mini，Android 16 / ColorOS 16）连上 Tailscale 后弹出
`dns-forward-failing: DNS unavailable / Tailscale can't reach the configured DNS servers`；
浏览器打不开 Google 与 X（推特），但 Telegram 正常；通过 tailnet 的 `100.105.202.118:3080`
访问 dsh 正常。手机（同一 tailnet、同一 exit node）一切正常。

**排查过程**：

1. 服务器侧先排除：`dnsproxy` 自 2026-10-29 起零重启、监听 `100.118.65.105:53`、UDP/TCP 均可查，
   从 VPS 本机与从 Fedora 经 tailnet 都能毫秒级解析出干净结果；VPS 与 Fedora 的
   `tailscale status --json` 里 `Health` 均为空。
2. exit node 转发规则核对：`net.ipv4.ip_forward=1`；`FORWARD` 首条为 `-j ts-forward`，
   内含 `-i tailscale0 … MARK` + `ACCEPT`；`POSTROUTING` 首条为 `-j ts-postrouting`，
   内含 `MARK … MASQUERADE`；ufw 默认 `deny (routed)` 但 `ts-*` 链先于 `ufw-*` 链执行，
   而且 `INPUT` 首条 `-j ts-input` 让 tailnet 流量（含 53 端口）先被接受。
3. **抓包定性**（VPS 上 `tcpdump -ni tailscale0 "host <平板 tailnet IP>"`）：平板发往
   `1.1.1.1:443` 的 SYN 9 个、SynAck 9 个、带数据包 89 个 —— 数据面经 exit node 完全正常；
   但发往 `100.118.65.105:53` 的 DNS 包 **0 个**。
4. 结论：包没出设备，是**客户端自己的 DNS 转发器**没把查询送进隧道。
   补充（官方文档，2026-11-09 核对）：设备使用 exit node 时，Tailscale **默认让出口节点代答所有域名的 DNS**，
   不受全局/受限解析器配置影响——所以抓包里本就不该出现发往 `100.118.65.105:53` 的查询，出口节点侧才是
   当时的解析路径。旧客户端在这条“出口节点代答”的路径上失效，升级后恢复。

**根因**：平板 Tailscale **1.102.3** 在 **Android 16** 上 DNS 转发器失效（数据面正常、
DNS 面不工作）。升级到应用商店最新版后立刻恢复。

**预防**：

- 移动端 Tailscale 与桌面/VPS 保持同一版本线（当时桌面 1.104.5、VPS 1.104.4、平板 1.102.3）。
- 遇到“IP 能通、域名不通 + `dns-forward-failing`”时，先看客户端版本，再抓包确认 DNS 是否离开设备；
  不要先怀疑服务器 —— 本次服务器完全无辜。
- 抓包是判定“设备侧 / 服务器侧”的最快手段：看发往解析器的 53 端口包存不存在，一眼定性。

**清理**：抓包进程已停止，`/tmp/pad-cap.log` 已删除；VPS 上未留下临时文件。

### 2026-11-12 事件：上游国际方向中断（207.56/207.57 段）+ 机场备用上线

**症状**：约 04:36 起 VPS 全球不可达。`vpn-health.timer` 连续失败（08:10 时 62 轮）；tailnet 显示 `offline`（本机 `tailscale ping` 超时，tx 10920 rx 0）；本机对 `207.56.18.51` 的 ping / TCP 22 / TCP 8443 全部超时。

**排查与证据链**（当日完成，方法可复用）：

1. **机器活着**：check-host.net 全球多点探测，仅雅加达节点可通——ICMP 48ms、**TCP 22 连接 49ms**（sshd 正常应答）；其余节点（港/美/加/英/瑞/荷/伊朗等）全部超时。→ 不是机器死，不是 GFW（无法解释海外节点失败）。
2. **出站选择性黑洞**（VNC 控制台实测，20 包定量）：`8.8.8.8` 0% 丢包 4.3ms 且 mtr 全程干净；`1.1.1.1` 与 `114.114.114.114` 稳定 100% 丢包；`223.5.5.5` 可达但 RTT 劣化到 ~118ms（平时 ~30ms），路径绕上海电信。→ 上游对特定前缀黑洞/清洗，不是整体断网。**教训：4 包 ping 是抛硬币，定性要 20 包。**
3. **Tailscale 掉线的直接原因**：VPS 上 `dig controlplane.tailscale.com` 解析正常（192.200.0.x），但 `curl` 000 超时，`tailscale netcheck` 连 DERP map 都拉不下来。→ 控制面前缀落在被黑洞段里；DERP「自动中转」救不了——中继要求 VPS 自己先出得去（中继只改变会面地点，不消除到达会面地点的要求）。
4. **入站定性（决定性证据）**：VPS 上 `sudo tcpdump -ni any host <家庭IP> -c 20` 抓包期间，本机发出 18 个包（6 ICMP + 6 SYN:22 + 6 SYN:8443），结果 **0 packets captured / 0 received by filter**。→ 入站流量在到达网卡之前就被上游丢弃。

**根因**（服务商当日通知原文要点）：「由于上游供应商出现技术故障，目前涉及 **207.56、207.57 IP 段的国际方向网络已中断**……正在协调新的 IP 地址段，切换安排另行通知。」与排查结论逐点吻合。

**客户端应对（当日已上线，详见 `xray-client/design.md` §6.11）**：

- xray-client v1.2.0：机场 trojan 节点（新加坡中转2）作为 strict 备用出口，`AUTO_FAILOVER=1` 下首轮 check 即自动切换，exit IP 变为机场节点；VPS 恢复后自动切回。
- 两个实机教训：① 新加坡中转1 对 Google 系站点挂起（其他正常），换中转2 全通——备用节点以实测为准；② 路由表里 `geosite:google → proxy`、`telegram → proxy-ts` 这类 pin 在 backup 模式下会把流量钉在死出口上，已删除改为跟随默认路由（诊断探针的 pin 保留）。

**后续**：

- 等服务商的新 IP 段切换通知 → 迁移清单见 `../TODO.md` 待办 6。
- 新 IP 切换后：tailnet IP（100.118.65.105）不变，tailscaled 状态文件不受影响、无需重新授权；需要改的只有公网 IP 出现的地方（SSH 别名、客户端 `proxy` 出站、监视脚本、本文档）。
- 本机 `~/.local/state/vpn/vps-watch.sh` 持续每 10 分钟探测旧 IP；若服务商直接弃用旧段，监视永远不会触发，迁移时一并处理。

**取证方法沉淀**：「tcpdump 抓指定来源 IP + 对端定量发包」是判定"入站丢在上游还是本机"的决定性一步，比任何间接探测都硬；配合 check-host.net 全球多点可区分"GFW 封锁"（仅中国方向死）与"机器/上游故障"（全球都死）。

**解决（2026-11-13）**：服务商发布新旧 IP 对照查询页，本实例 `207.56.18.51` → `156.238.127.216`。当日完成迁移，见 §6.9。

### 2026-11-13 事件：新 IP 迁移完成 + 主出口改走 tailnet + 机场线路封锁插曲

**VPS 侧迁移（按 `../TODO.md` 待办 6 执行）**：

1. `ip addr add 156.238.127.216/24 dev eth0`（临时）→ 本机实测新 IP SSH 通；
2. `ip route replace default via 156.238.127.254` → 出方向全恢复（8.8.8.8 与 1.1.1.1 均 ~4.8ms、controlplane 302、generate_204 204、出口 IP 即新 IP）；
3. netplan 持久化：`addresses: [207.56.18.51/24, 156.238.127.216/24]`、`gateway4: 156.238.127.254`，`netplan apply` 后验证 tailscaled/xray/dnsproxy/warp/ufw 全部正常（tailscaled 自动回到 tailnet，无需重新授权）。
   **遗留**：旧 IP `207.56.18.51/24` 仍挂在 eth0 上过渡，待服务商正式退役旧段后从 netplan 删除。
4. 教训：VPS 出方向 DNS 全死时 `sudo` 会因 hostname 解析卡住 ~10 秒（`sudo: unable to resolve host`），不是 sudo 坏了；配好网关后自愈。

**本机侧（用户决策）：主出口改走 tailnet**。`~/.config/xray/config.json` 的 `proxy` 出站地址由 `207.56.18.51` 改为 `100.118.65.105`（tailnet IP，不受公网换段影响），`proxy-ts` 未动；`vpnctl use primary` 切回后实测：generate_204 204 / 1.4s、google 200 / 0.82s、telegram 302 / 0.94s、出口 IP `156.238.127.216`。
动机：tailnet 路径对"家宽线路封锁单个 IP"免疫（可走 DERP 中转），公网直连没有这层保险。`proxy` 与 `proxy-ts` 目前指向同一地址（冗余但无害，vpnctl 机制全部不变）。（2026-11-13 13:07 修订：备用出口由机场改为 VPS 公网路径——机场订阅到期不续。14:21 再修订：主备路径互换定稿——`proxy` 回公网、`proxy-backup` 改 tailnet，主用公网求快、备用 tailnet 防封锁；细节见 `xray-client/design.md` §6.11。）
`~/.ssh/config` 的 Host `hong` 已改指新 IP；`~/.local/state/vpn/vps-watch.sh` 监视任务已于 11-12 停止（任务已杀，文件保留未改）。

**插曲：当日早晨机场全线疑似被封（后自恢复）**。约 07:48 起备用出口失效，实测：trojan 中继 `143.20.71.8` 全端口死、同段 `143.20.71.42`（香港中转）也死、ss 美西直连 8 节点 TCP 通但不转发、订阅域名 TLS 握手完成后 HTTP 挂起。排查排除了错误方向：DNS 无污染（路由器/阿里/DNSPod/1.1.1.1/两家 DoH 解析一致）；随身 WiFi（M245）设备防火墙/端口过滤均为关闭且规则为空（经设备 CGI 接口核实）；手机移动数据下同节点正常 → 锁定为本机所连联通线路对该 /24 的定向封锁（TTL 逐跳显示包进联通骨干 219.158.8.114 后消失）。12:48 健康检查显示机场备用自行恢复（204）。**教训**：① 判断"通不通"必须先 IP 字面量后域名（本次一度把 DNS 失败误判为断网）；② 不要做端口段扫描式探测（143.20.71.8 的 13003–13014 全扫了两轮），既触发误判也可能触发对端防护。

### 2026-11-13（下午）：本机链路层三件事——twitter 卡顿定位、随身 WiFi 电量、USB 网卡降优先级

当日下午本机网络环境为随身 WiFi（M245，联通 LTE），Wi-Fi（wlo1，SSID M245_A953）与 USB RNDIS 有线（enp0s20f0*）双路径并存。三件事都是链路层，代理配置全程无罪。

**事件一：twitter.com 卡顿 = 蜂窝最后一英里的延迟抖动**。分段计时 + 对照实验：

| 测量 | 结果 | 解读 |
|------|------|------|
| 国内 ping（223.5.5.5，不走代理） | 68–294ms，均值 141，mdev 91 | 链路本身在大幅波动 |
| VPS 公网 ping（156.238.127.216） | 48–238ms，均值 143，mdev 95 | 同样的波动，劣化发生在到达 VPS 之前 |
| 吞吐（大文件实测） | ~832 KB/s | 带宽正常，问题只在抖动 |

处置：配置层不动；物理层改善（见事件二）后复测 mdev 收敛到 26–51。

**事件二：抖动的物理根因是随身 WiFi 低电量 + 充电异常**。经设备 CGI 接口（192.168.0.1，digest 认证，凭据不入库）读取设备自报数据：电量 1 格且插在电脑上但未充进电；rssi 50（偏弱）、sinr 0（信噪比极差，与抖动吻合）；频段自动选择。处置：换能充电的接法充上电，傍晚电量 90%（设备字段 `Battery_voltage` 是百分比），链路 mdev 同步收敛。**教训：蜂窝链路抖动先查设备电量/信号（设备自己能报），再怀疑代理配置。**

**事件三：USB RNDIS 网卡反复掉线拖死整机 → 压成备选路由**。M245 的 USB 网卡当日掉线 13 次（journal：`activated -> unmanaged/deactivating`，跨 3 次接口重枚举 enp0s20f0u1u3/u1u4/u4u2）。NetworkManager 给有线的默认 metric 100 优先于 Wi-Fi 的 600，每次掉线瞬间默认路由跟着震荡，整机（含国内直连）全断——上午"一连随身 WiFi 就全断"即此，与代理/Tailscale 无关。处置：新建 NM 配置 `mifi-usb-test`，按 MAC `AC:00:33:AA:96:33` 匹配（不绑接口名，重枚举后仍生效），`ipv4.method auto`、`ipv4.route-metric 700`、`ipv6.method disabled`；USB 路径从此排在 Wi-Fi（600）之后作纯备选，14:43 的一次掉线实测整机无感。回滚：`nmcli connection delete mifi-usb-test`。

**修订（2026-11-18）：有线优先当日执行、当日回退；根因已查清。**
- 17:28 按供电根因已解除的判断，将 `mifi-usb-test` 的 `ipv4.route-metric` 由 700 改为 500（预检网关 30/30 零丢包 mdev 0.06ms、出公网 10/10）。17:39 用户反馈"断开 WiFi、仅用有线时整机无法访问任何网站（国内外一律）"，遂回退 metric 700（WiFi 优先恢复）。
- **根因（journal 12:21–16:17 无线-only 窗口实证）**：有线-only 时整机瘫痪不是链路问题（ICMP/直连公网均通），而是本机"DNS 与代理全部收敛于 tailnet"的结构性循环依赖——
  1. 蜂窝有线链路 **UDP 被阻断**（`netcheck: UDP is blocked`）→ WireGuard 直连死，tailnet 只剩 DERP 中继；
  2. tailscaled 经 **GNOME 系统代理**（manual → `127.0.0.1:10808`，`tshttpproxy: using proxy` 实证）发起 DERP/控制面连接；
  3. 而 xray 因主出口 `156.238.127.216:8443` 从本机 TCP 不通（wifi/有线两路实测均 fail）**卡在 backup（默认出站 = proxy-backup = tailnet）**；
  4. 于是 DERP→xray→tailnet→（需要 DERP）**循环死锁**；
  5. 系统解析 = MagicDNS → 上游 `100.118.65.105`（走 tailnet）→ **全机 DNS 死**；xray 对非 cn 域名的 DoH（cloudflare，非规则命中 → 默认出站）也死。其他设备走 M245 自身 WiFi 无此依赖链，故正常。
- **教训**：调整默认路由优先级前，必须先在目标拓扑下验证备用依赖链（UDP/DERP/系统 DNS）的数据面，而不是只 ping 网关。已录入 `CHECKLIST.md`。
- **当日修复与排查（2026-11-18 晚，三项）**：
  - ① **tailscaled 绕过 GNOME 代理（已落地）**：实测 tailscale 的 `tshttpproxy` **不认 GNOME ignore-hosts**（设置后 netcheck 仍走代理），但**尊重环境变量 `no_proxy`**。落法：systemd drop-in `/etc/systemd/system/tailscaled.service.d/no-proxy.conf`（`Environment=no_proxy=.tailscale.com,.ts.net,.tailscale.io` + 同值 NO_PROXY）→ `daemon-reload` → restart。验证：重启后 tailscaled 日志 tshttpproxy 出现 0 次、`tailscale ping` 直连 111ms。DERP 直连实测：蜂窝有线仅 `derp20b`(103.6.84.152) 可达（426/3.36s），20d/20c 不通——derp20b 是有线-only 下 tailnet 的唯一活路。回滚：删除 drop-in + `daemon-reload` + restart（需 root）。
  - ② **主出口不通的归属（已定性）**：SSH 上 VPS（经 tailnet `100.118.65.105`）核实 xray 进程正常、`*:8443` 监听正常；本机两条线路对公网 IP 的 **TCP（22/8443）全部超时、ICMP 50% 丢、UDP 41641 直连正常** → 判定 GFW 对该 IP 的 **TCP 定向封锁**（11-13 对旧 IP 的同类事件；当日自愈过）。**封锁特征测定（2026-11-18 晚，有界探测，遵守"先 IP 字面量、不做端口段扫描"教训）**：
  - **范围：段级，非单 IP**。`156.238.127.1:443`、`.216`（本机）、`.217:8443` 三个样本点 TCP 全部静默丢弃——服务商整段被拉黑的典型形态；
  - **协议：仅 TCP**。TCP 全端口（80/443/22/8443）一律 timeout 而非 refused（RST 缺失 = 包在路中被丢，不是服务没开）；UDP（WireGuard 41641 直连 62–233ms）与 ICMP（6/6 全通）正常；
  - **方向：入向过滤（回程丢）**。VPS 端 `ss -tn state syn-recv` 存在本机出口 `223.160.228.23` 的半开连接——SYN 去程到达、SYN-ACK 回程被丢，三次握手永远完不成。与 11-13"包进联通骨干后消失"（出向丢）的形态不同；
  - **本机出国 TCP 基线正常**：阳性对照 derp20b（103.6.84.152:443）CONNECTED——封锁精确指向该段，不是全局出国 TCP 问题；
  - tracepath 路径未完成（中段跳 221.183.x 中国移动骨干后不再应答），与 11-13 的逐跳定位法结论一致。
  **处置决策（2026-11-18 用户拍板）：不换 IP、不换端口，等待封锁自愈**；`AUTO_FAILOVER=1`（`~/.config/vpn/vpn.conf`，11-12 起）下 `vpnctl check` 每 3 分钟探针一次主出口（backup 模式下也持续探测主出口），探针转绿即自动切回主出口。切回静默完成（`NOTIFY=0`，无桌面通知），但必写 syslog（`journalctl -t vpn-health`）且 `vpnctl status` 可见；封锁期间系统按 §6.11 靠 backup（tailnet）兜底运行，属设计内行为。**段级 + 全端口的特征意味着"换端口"同样无意义**；若等待不可接受，唯一可能立刻生效的替代是在 VPS 增加 UDP 类协议（该段 UDP 未被封锁的证据：WireGuard 41641 直连正常；其他端口 UDP 未测），属新部署动作，未经用户授权不实施。
  - ③ **xray DNS 兜底（实验后否决，未改动）**：两方案均被实测否决——境外 DoH 解析器 IP 直连被墙（方案 A 死）；国内 UDP 兜底会注入污染答案并经 geoip 分流静默劣化（方案 B 有实害，gstatic→direct 挂死连续复现后回滚）。详见 `xray-client/design.md` §6.12；同时记录 `vpnctl edit` 探针钉死主出口、主出口故障期 edit 结构性不可用的限制。附带新发现：主端口 gstatic 直连挂死的既有问题（待办）。

**同期部署的临时调试件**：`~/.local/state/vpn/net-debug-watch.{sh,log}`（每 5 秒记录路由/DNS/ping，供断网后离线分析）已停用，2026-11-19 与同批停用的 `vps-watch.{sh,log}` 一并移入 `~/.local/state/vpn/attic-20261119/`（未删除，需要时可取回）。

---

## 6.10 `ts.net → 199.247.155.53` 的归属（2026-11-09 结论，自 TODO.md 待办 5 迁入）

`tailscale dns status` 里的 `ts.net → 199.247.155.53` 记录**不是**用户添加的 Split DNS，而是 **Tailscale 自己下发的**：它是 `ts.net` 域名的公网权威服务器（DNSimple，IPv4 `199.247.155.53` + IPv6 `2620:111:8007::53` 两条一起出现），随 MagicDNS 一起下发给每台设备，并且在设备使用 exit node 时由 `ExitNodeFilteredSet`（含 `.ts.net`、`.tailscale.net`）排除，不会把 MagicDNS 名字送进隧道。后台找不到它、也没有可删的条目——**无法也不需要删除**。

证据（2026-11-09）：

| 检查 | 结果 |
|---|---|
| `GET /api/v2/tailnet/-/dns/split-dns` | `{}`（用户没有配置任何受限解析器） |
| `GET /api/v2/tailnet/-/dns/config` | `resolvers: [100.118.65.105]`、`routes: null`、`domains: null`、`proxied: true` |
| `tailscale dns status --json`（Fedora 与 VPS 一致） | `SplitDNSRoutes: {"ts.net.": [199.247.155.53, 2620:111:8007::53]}`、`SearchDomains: ["tail61cf19.ts.net"]`、`ExitNodeFilteredSet: [".ts.net", ".tailscale.net"]` |

API 里 `domains: null` 而客户端有 `SearchDomains: tail61cf19.ts.net`——两者对比说明：**API 反映的是「用户配置」，客户端拿到的是「用户配置 + MagicDNS 自动条目」**。`ts.net` 的路由和搜索域都属于后者。设备名（`*.tail61cf19.ts.net`）由 MagicDNS 在本地解析，`100.100.100.100` 能返回正确地址；这条路由只服务**非设备**的 `*.ts.net` 名字（跨 tailnet 解析），属正常设计；exit node 场景下它被过滤，不参与解析。

---

## 6.11 2026-11-27 平板经 Tailscale 连接本机变慢：缺 IPv6 是分水岭，Wi-Fi 空口抖动是叠加项

**症状**：平板 `oppo-pad-mini`（`100.119.198.113`）经 Tailscale 访问本机 dsh Web UI（`100.105.202.118:3080`）卡顿、偶发连不上；同一时段本机访问 API 正常。

**测量**（2026-11-23/27）：

| 检查 | 结果 |
|---|---|
| `tailscale status`（本机） | peer 全部 `relay "hkg"`（后变 `relay "sin"`），`CurAddr` 空 |
| `tailscale ping oppo-pad-mini` | `via DERP(hkg)` 460ms–4.4s，20 次中 5 次超时，末行 `direct connection not established` |
| `tailscale netcheck` | `MappingVariesByDestIP: true`（对称 NAT）、`PortMapping:` 空（无 UPnP/NAT-PMP/PCP）、`IPv6: no` |
| hkg DERP 节点 `205.147.105.78`/`103.6.84.152` | ICMP 460ms；TLS 握手 3.4s（`derp20b` 返 426，`20c`/`20d` 连不上） |
| tailscaled 日志 | `derp.Recv: unexpected EOF` ×2、`tls: bad record MAC`；home DERP 每 5–10 分钟在 `derp-17/2/6/26` 间重选（300–476ms） |
| NM 配置 `mifi-usb-test` | `ipv6.method: disabled` → USB 链路**没有任何全局 IPv6** |
| NM 配置 `M245_A953`（同一台 M245 的 Wi-Fi） | `ipv6.method: auto` → `2408:8956:1960:c114:…`，随即与平板 `[240a:42cc:…]` **直连 122ms**，与 VPS 也变 IPv4 直连 |
| 网关 RTT：Wi-Fi vs USB | `wlo1` 1.4/23/211ms；`enp0s20f0u4u2` 0.34/0.52/0.93ms |
| 丢包基线 | 国内 DNS 与 `api.deepseek.com` 各 30 包 **0% 丢包**；`api.deepseek.com` 25/25 HTTPS 成功，TTFB 中位 0.40s（`opencode.ai` 25/25，0.70s） |

**根因链**：M245 后的本机 IPv4 是对称 NAT 且无 UPnP，打不了洞；USB 配置又禁用 IPv6，平板与本机没有共同的可直连地址族，Tailscale 只能退到 DERP。**hkg/sin 对国内双端都是国际绕行**，于是 0.5–4s；这不是“网络丢包”——同一线路 API 请求 0 丢包、成功率 100%。

**处置（2026-11-27 已执行）**：

```bash
nmcli con mod mifi-usb-test ipv6.method auto
nmcli dev reapply enp0s20f0u4u2      # USB 获得 2408:8956:1960:c114:3617:…，RA 默认路由 metric 100
nmcli con mod M245_A953 ipv4.route-metric 800
nmcli dev reapply wlo1              # IPv4 默认改走 USB（700），Wi-Fi 降为 800 备用
```

回滚：`nmcli con mod mifi-usb-test ipv6.method disabled`、`nmcli con mod M245_A953 ipv4.route-metric 600`，各自执行 `nmcli dev reapply <dev>`。

**验证**：IPv4 默认走 USB；网关 0.27/1.25/4.2ms；`tailscale status` 平板 `direct [240a:42c6:…]`，`tailscale ping` 87–120ms；API 25/25 仍成功（偶发一次 1.49s 尖峰，属运营商侧抖动，切 USB 后仍在）。

**经验**：① 判“平板/手机连本机慢”先看 `tailscale status` 是 `direct <endpoint>` 还是 `relay <region>`；② 直连前提是**两端都有全局 IPv6**，一端缺就只剩 IPv4 对称 NAT + DERP；③ 双上行主机用 `ping -I <iface>` 分接口测网关，才能把“空口抖动”和“运营商抖动”分开；④ `opencode.log` 中的 `update check failed` 是 CLI 自更新（GitHub/npm），不是推理 API 故障。

**边界**：平板 IPv6 不稳定（隐私地址轮换，11-27 曾一度只剩 IPv4 而回落到 `relay sin`）。若长期只有 IPv4，备选是在 VPS（`156.238.127.216`，48ms、0% 丢包、Tailscale 1.104.7）上开 UDP peer relay：`tailscale set --relay-server-port=40000 --relay-server-static-endpoints=156.238.127.216:40000`（需 sudo；本机到 VPS 的 TCP 22/8443 当前被过滤，UDP 40000 未实测）。

---

## 6.12 2026-12-03 有线假死：carrier 在但不转发，整机断网 43 分钟

**症状**：06:19 起整机无法访问任何网站（国内外一律），`tailscaled` 持续报 `connectivity impacted` 直到 07:01；WiFi 有租约（06:18，`192.168.0.105`），USB 有线 `enp0s20f0u4u2` 处于 `activated`、carrier 1、IPv4 `192.168.0.103`（11-26 的 DHCP 租约），journal 无掉线事件。07:02:26 用户手动断开 USB 后，NetworkManager 立即把 `M245_A953`（wlo1）设为 IPv4 默认，网络恢复。

**根因**：USB RNDIS 路径的数据面假死——链路层与 DHCP 都正常，但不再转发。默认路由按度量压在这条路上（IPv4 700 < WiFi 800；IPv6 RA 100 < WiFi 600），于是全机流量进了死路。NM 自带的连通性检查（`/usr/lib/NetworkManager/conf.d/20-connectivity-fedora.conf`，`fedoraproject.org`，300 秒一轮）在 43 分钟里没有把默认路由挪走。

**处置（2026-12-03）**：新增 `10_design/net-failover/` —— 常驻 systemd 单元用 `ping -I <iface>` 到 IP 字面量（223.5.5.5 / 180.76.76.76）做数据面探测；连续 2 次失败且 WiFi 数据面通过时，把 `mifi-usb-test` 的 `ipv4/ipv6 route-metric` 一起抬到 20000 并 `nmcli device reapply`（不断连接、不重连）；连续 2 次成功且过 60 秒冷却后恢复 700 / auto。设计、验收与回滚见该目录 `design.md`；安装需 root（`sudo ./install.sh`，用户执行）。降权前验证 WiFi 数据面、回切前验证有线数据面，同时满足 `CHECKLIST.md` 第 5 条"调整路由优先级前先验证依赖链"。

**实机验收（2026-12-03 07:42–07:48，用户操作）**：07:47:29 USB 链路接回并激活，07:47:45 连续 2 次探测失败（WiFi 探测通过），07:47:47 降权成功（`device-reapply` 生效，默认路由离开有线），全程约 18 秒。随后 07:48:13 USB 网卡重枚举（`rndis_host ... unregister`），07:48:20 以 `enp0s20f0u4u1` 重新出现并自动接回 profile——1.0 在这个 6 秒窗口里把 metric 复位成 700，新设备一接回就抢走默认路由；若链路仍假死，每次重枚举都会变成一次 10 秒级断网（11-13 记录过一天 13 次）。1.1 修复：不活跃只开始计时，连续缺席 600 秒才复位；窗口内链路回来仍带 20000，探测通过后才 promote。修复后重装服务即可生效（`install.sh` 现在会 `restart`）。

**回切验收（2026-12-03 08:17–08:20）**：人为把 profile 置 20000 后重启服务 → 08:17:17 `starting in demoted state`，08:18:21 连续探测通过且冷却到期，`restored`（默认路由回到有线）。随后 08:18:59 有线再次连续探测失败 → 08:19:01 降权；脚本按"默认路由表里仍有有线"误报 `WARNING` 并多做了一次重激活，而实际流量已走 WiFi——降权后 20000 度的默认路由仍留在表中，是这个误判的根因。1.2 改为用 `ip route get` / `ip -6 route get` 判断实际路径，并把探测改为每目标 2 包（`-c 2 -i 0.3 -W 2`），降低蜂窝瞬时丢包导致的假失败与来回切换。1.2 复测（08:22:53 以 20000 启动 → 08:23:53 `restored`，无 `WARNING`，双栈默认路由均回到有线）通过；`route_uses()` 在实机上与内核选路一致（有线在用、WiFi 非有效路径）。

**经验**：① 链路"在"≠"通"，判定必须走数据面；② 双栈要一起降权，只改 IPv4 会把 Tailscale 留在死掉的 IPv6 默认路由上；③ 降权优先用 metric + reapply，避免断连触发 USB 网卡重枚举（11-13 教训）；④ 同一条 M245 的 USB 与 WiFi 是两条独立路径，USB 假死时 WiFi 仍正常——这是本次能自动兜底的前提。

---

## 6.13 2026-12-03 晚：境外站点不可达 = VPS WARP 出口假死 + 遗留 health timer 把出口切到 backup

**症状**：19:13 起本机多数境外站点打不开（github / bbc / x.com / reddit 全失败），但 Telegram 正常；google / youtube 时好时坏。

**两层根因**：

1. **遗留定时器把出站切到 backup**：`vpn-health.timer` 是 xray 时代的单元（`vpnctl check --quiet`，每 3 分钟），xray 自 11-19 起已停用（生产为 sing-box），它仍按"服务 inactive → 主出口失败"处理，把 `~/.config/xray/config.json` 的出站顺序改成 backup；sing-box 启动时按这份顺序生成 `route.final`，于是全部流量走 tailnet 备用出口。该出口 2 小时内出现 14 次 `context deadline exceeded`。
2. **VPS WARP 出口假死**：VPS xray 把 `geosite:akamai|microsoft|apple|bing|azure|adobe`、`github.com`/`githubusercontent.com` 等域名和 `geoip:cloudflare|fastly` 网段转给 `warp` 出站（socks `127.0.0.1:40000`）。`warp-svc` 进程已运行 21 天并卡在 `deactivating`，所有 `warp-cli` 调用 IPC 超时，40000 无监听——命中这些规则的站点在客户端表现为 TLS `unexpected eof`，其余站点（google/youtube/Telegram）正常。

**客户端 DNS 复核（不是本次原因）**：本机 systemd-resolved 对境外域名的回答确为污染（google→`185.45.5.35`、bbc→`128.121.243.107` 等），但 sing-box 不解析这些域名（debug 日志无本地查询），是把域名交给 VPS 解析的；因此"客户端加 DoH"不解决该故障，方案未实施。

**处置**：

```bash
# 本机
systemctl --user disable --now vpn-health.timer
vpnctl use primary
systemctl --user restart sing-box-client.service

# VPS（sudo）
systemctl kill -s SIGKILL warp-svc.service
systemctl reset-failed warp-svc.service
systemctl start warp-svc.service
warp-cli --accept-tos mode proxy
warp-cli --accept-tos proxy port 40000
warp-cli --accept-tos connect
```

**验证（20:09）**：github 200/0.92s、bbc 200/1.31s、x.com 200/0.92s、reddit 200/0.46s、google 302/0.46s；百度直连正常；`route.final=proxy`；WARP `Network: healthy`；VPS 端 `ss -ltn` 可见 `127.0.0.1:40000`。

**遗留**：① M245 LTE 晚间抖动（有线 3% 丢包、TLS 握手 1–3 s）是当前"慢"的主因，属运营商侧；② WiFi 链路 33% 丢包，只作备份；③ VPS 提示需要重启（未执行，避免中断代理）；④ `warp-proxy.service` 仍由 `warp-proxy.timer` 周期触发，WARP 已手工连上，timer 会幂等跳过；⑤ VPS 的 `sudo: unable to resolve host` 是 /etc/hosts 缺主机名，无害。

**经验**：① 停用 xray 后必须同步停掉它的健康定时器，否则它会持续改配置；② "部分站点 TLS EOF、其余正常"要先查 VPS 端路由与出口服务，不要只怀疑客户端 DNS；③ WARP 守护进程会假死，排查三件套 = `systemctl is-active warp-svc` + `ss -ltn | grep 40000` + `warp-cli --accept-tos status`。

---

## 7. 变更记录

| 日期 | 改动 | 原因 |
|------|------|------|
| 2026-12-03（四） | 新增 §6.13（境外站点不可达：VPS WARP 出口假死 + 遗留 `vpn-health.timer` 把出站切到 backup）；本机停用该定时器、切回 primary；VPS 强制重启 `warp-svc` 并恢复 proxy/40000 | 用户报 19:13 起境外站点不通、Telegram 正常；证据见本节 |
| 2026-12-03（三） | net-failover v1.2：用内核查路（`ip route get`）判断降权是否生效，探测改为每目标 2 包 | 08:19:03 的 `WARNING` 是误报（20000 度待用路由仍在表中）；细节见 §6.12 |
| 2026-12-03（二） | net-failover v1.1：有线"不活跃"不再立刻复位 metric，改为缺席 600 s 才复位（覆盖 USB 重枚举窗口）；`install.sh` 改为 enable + restart；离线测试 18 项 | 07:48:13 重枚举、07:48:19 复位、07:48:20 新设备抢走默认路由——实测暴露 1.0 的窗口；细节见 §6.12 |
| 2026-12-03 | 新增 §6.12（USB RNDIS 数据面假死 43 分钟：carrier/DHCP 正常但不转发，NM 300 s 连通性检查未降权）+ `10_design/net-failover/`（接口绑定 IP 探测、双栈 metric 降权/回切）；README/CHECKLIST 同步 | 用户报早晨整机断网、断开有线后恢复；证据见本节 |
| 2026-11-27 | 新增 §6.11（平板经 Tailscale 连接本机变慢：`mifi-usb-test` 的 `ipv6.method: disabled` 使两端无共同地址族 → DERP 中继 0.5–4s；同一台 M245 的 Wi-Fi 链路带 IPv6 → 直连 87–122ms）；`mifi-usb-test` 开 IPv6、`M245_A953` IPv4 度量 800（USB 升为主用）；README/CHECKLIST 同步 | 用户报障平板连本机卡；实测排除丢包与 API 端点（0% / 50-50 成功），定位到链路选择（IPv6 决定直连或中继）与 Wi-Fi 空口抖动 |
| 2026-11-19 | 新增 §6.10（`ts.net → 199.247.155.53` 归属结论，自 TODO.md 待办 5 迁入）；「同期部署的临时调试件」一行更新为已移入 `~/.local/state/vpn/attic-20261119/` | 用户指示清理 TODO.md 已完成条目；已关闭条目的结论迁入库防失忆 |
| 2026-11-18（五） | 封锁特征测定入库：段级（.1/.216/.217 三样本全灭）、仅 TCP 全端口（timeout 非 refused）、入向过滤（VPS 端 syn-recv 半开连接 = SYN 去程通、SYN-ACK 回程丢）、出国 TCP 基线正常（derp20b 对照）；结论"换端口同样无意义"；提出 UDP 类协议为唯一可能立刻生效的替代（未授权不实施） | 用户要求弄清封锁特征与原因；探测遵守 11-13 教训（不做端口段扫描，样本点 3 个） |
| 2026-11-18（四） | 主出口处置决策入库：不换 IP/端口、等自愈自动切回；核验自动切回链在位（`AUTO_FAILOVER=1` 在 `~/.config/vpn/vpn.conf`、`vpn-health.timer` 每 3 分钟跑 `vpnctl check`、backup 模式下持续探测主出口）；注明切回静默（NOTIFY=0），可查 journalctl -t vpn-health | 用户拍板"换 IP 不可能，等正门恢复自动切换"；核验中发现 systemd unit 无该开关曾误判，实为 vpn.conf 配置点 |
| 2026-11-18（三） | 三项修复/排查：① tailscaled systemd drop-in 注入 `no_proxy`（tshttpproxy 不认 GNOME ignore-hosts 但认环境变量），DERP/控制面改直连，验证 ping 直连 111ms；② 主出口定性为 GFW 对新 IP 的 TCP 定向封锁（VPS 端监听/进程正常、本端两线 TCP 22/8443 全超时、UDP 直连正常）；③ xray DNS 兜底两方案实测否决（境外 DoH 直连被墙、UDP 兜底注污染→geoip→direct 挂死），配置未改动并恢复原状；新发现主端口 gstatic 直连挂死的既有问题；CHECKLIST 增两条检查项 | 用户授权"都做"；①依赖 `no_proxy` 环境变量的实验发现；②经 tailnet SSH 上 VPS 核实；③实害回退 |
| 2026-11-18（二） | metric 700→500 当日执行当日回退（WiFi 优先恢复）；事件三增补根因：有线-only 全断 = "DNS/代理全收敛 tailnet + 蜂窝 UDP 阻断 + DERP 经 GNOME 代理 + xray 卡 backup" 的循环死锁；教训入 CHECKLIST.md；遗留 3 项待办 | 用户反馈有线-only 全断并要求回退；journal 12:21–16:17 窗口实证 |
| 2026-11-18 | 事件三增补修订：`mifi-usb-test` 的 metric 700→500，USB 有线恢复优先线路、Wi-Fi 退为备用；回滚命令更新为改回 700 | 用户确认 M245/USB 网卡供电根因已解决，"压成备选"的前提失效；预检网关 30/30 零丢包（mdev 0.06ms）后执行 |
| 2026-11-13（四） | 新增"2026-11-13（下午）"小节：twitter 卡顿定位（蜂窝抖动，测量表入库）、随身 WiFi 低电量/充电异常为物理根因（1 格→90% 后 mdev 91→26–51）、USB RNDIS 掉线拖死整机的根因与处置（新建 NM 配置 `mifi-usb-test`，MAC 匹配 + metric 700 压成备选）；TODO.md 待办 6 状态行的主备描述同步为定稿、遗留收尾补记 net-debug-watch 清理项 | 用户反馈 twitter 卡；上午"连随身 WiFi 就全断"根因查明（USB 网卡掉线震荡默认路由，与代理无关）；结论、测量方法与回滚命令入库防失忆 |
| 2026-11-13（三） | 主备路径互换定稿：`proxy` → 公网 `156.238.127.216`、`proxy-backup` → tailnet `100.118.65.105`；§6.9 与 design.md §6.11 同步 | tailnet 主用在蜂窝网络下退化（常退 DERP 中转，延迟数倍）；公网主用更快更稳，tailnet 备用仍保防封锁价值 |
| 2026-11-13（二） | §6.9 修订：备用出口由机场改为 VPS 公网路径（`proxy-backup` → `156.238.127.216:8443`，vless+REALITY）；`xray-client/design.md` §6.11 同步重写，`vpnctl` 状态行动态显示备用地址 | 用户决定机场到期不续、公网路径接任备用；实测公网路径更快（204 探针 0.4s vs 机场 2.5s）；`vpnctl use backup`/`use primary` 往返实测通过 |
| 2026-11-13 | 记录 §6.9：新 IP 迁移完成（`207.56.18.51` → `156.238.127.216`，netplan 已持久化，旧 IP 留 eth0 过渡）；§1 SSH 行的公网 IP 同步更新；本机 `proxy` 出站改指 tailnet IP `100.118.65.105`（主出口走 tailnet，用户决策）；`~/.ssh/config` Host `hong` 改指新 IP；记录当日机场被联通线路定向封锁后自恢复的插曲与两条教训（先 IP 字面量后域名、勿做端口段扫描） | 服务商完成换段并发布新旧 IP 对照页；主出口走 tailnet 可免疫"家宽线路封锁单个 IP"（DERP 中转兜底）；旧配置全部有备份（`~/.local/state/vpn/backups/config-20261113-124742.json`、VPS netplan `.bak-20261113`），可回退 |
| 2026-11-12 | 记录 §6.8：上游国际方向中断事件（04:36 起全球不可达；证据链：全球多点仅雅加达通、出站选择性黑洞、controlplane 不可达、tcpdump 入站 0 抓包；服务商确认 207.56/207.57 段国际方向故障、筹备新 IP 段）；新增 `../TODO.md` 待办 6（新 IP 迁移清单）；未改任何服务器配置 | 服务商通知确认根因；排查方法（20 包定量、tcpdump 入站定性、全球多点区分 GFW 与上游故障）沉淀复用；客户端当日已上线机场 strict failover（xray-client v1.2.0）兜底 |
| 2026-11-09 | 记录 §6.7：平板 DNS 失效的排查与根因（Tailscale Android 1.102.3 在 Android 16 上 DNS 转发器失效，升级后恢复）；未改动任何服务器配置 | 平板报 `dns-forward-failing` 且只有浏览器失败。抓包证明 exit node 数据面正常（9 次握手/89 个数据包）、发往解析器的 DNS 包为 0，定位到客户端；升级即修复。顺带留下“先看 53 端口包是否存在”的定性方法 |
| 2026-11-09 | Fedora 客户端 IPv6 拦截由五个手写前缀改为一条策略规则 `ip: ["::/0"] → block`，位置在直连（private / 国内 IP / DNS 服务器 / 国内域名 / DNS 模块直连）之后、代理与 Telegram 规则之前；配置备份 `~/.local/state/vpn/backups/config-20261109-101803.json` | 前缀清单必然漏项：Cloudflare `2606:4700::/32` 不在原五个前缀里，实测其 IPv6 字面量经代理挂起；改为 catch-all 后 8 ms 失败并回落 IPv4，国内/内网 IPv6 仍直连（规则顺序保证）。来源：sing-box 配置生成器把 IPv6 当策略而非黑名单 |
| 2026-11-09 | vpnctl 新增 `geo-manifest`（`geo-manifest.py` 读 `geosite.dat`/`geoip.dat` 的代码清单），`validate` 在 xray `-test` 失败时点名不存在的代码；同时修 policy 断言：VLESS 出站由 `== 1` 改为 `>= 1` 且每个都必须是 REALITY + Vision | ① 11-04 事故（`geosite:office` 不存在 → 服务起不来）：现在失败信息直接点出代码；② 11-05 加入 `proxy-ts` 后配置有两个 VLESS 出站，而断言要求“恰好一个”，从那天起 `validate` 一直拒绝真实配置，连带 `restart`/`edit`/`install` 全部不可用（本次才发现）。离线测试 42 → 51 项 |
| 2026-11-09 | proxy-ctl：`no_proxy` 改为每次开终端读 GNOME `ignore-hosts`，只追加本机例外（`.local` + kimi 域名）；新增 `test_proxy.sh`（10 项，离线）；commit `5503857` 已推送 | `DESIGN.md` 声称“复用 ignore-hosts”，脚本却硬编码了另一份（GNOME 3 项、脚本 8 项）——文档与实现分叉，例外清单散在三处；改为单一来源 |
| 2026-11-05 | 新增 §6.6：Fedora 客户端 xray 增加 `proxy-ts` 出站（vless → `100.118.65.105:8443`，REALITY 参数同 `proxy`），routing 第 2/3 条 Telegram 规则改指向 `proxy-ts`（备份 `config.json.bak-20261105`） | 联通国际出口成片丢包（27.5%–52.5%），新连接每条都要重做 TCP+REALITY 握手导致 `tg_jlpt_bot` 回复超时/看门狗重启；Tailscale 是常驻隧道，新流不需要在丢包路径上重新握手。坏窗口实测 3 MB 传输 44.8 s → 5.46 s |
| 2026-10-28 | VPS 安装 Tailscale 1.104.4，开启 IP 转发，声明并获批 exit node | 手机在 Android 单 VPN 槽限制下同时上 Google 和访问 tailnet |
| 2026-10-28 | VPS `tailscale set --accept-dns=false` | MagicDNS 接管 resolv.conf 使 xray 出站解析依赖 tailscaled |
| 2026-10-28 | VPS sshd_config 删除第 124 行死配置 `PasswordAuthentication yes` | 配置清理，行为不变 |
| 2026-10-28 | `~/.dsh/profiles/web/cordis.patch.yml` 追加 webserver 条目（绑 100.105.202.118:3080） | 手机经 Tailscale 访问 dsh Web UI；通配地址被加载器拒绝故绑具体 IP |
| 2026-10-28 | VPS 代理与 Fedora 客户端全面体检 | 当日多次断联；结论：配置无病，疑线路高峰拥塞 |
| 2026-10-28 | 部署期间临时给 hong525 配 NOPASSWD sudo（`/etc/sudoers.d/99-temp-tailscale-setup`），完事即删并验证失效 | 非交互环境无法输密码；临时授权最小化暴露 |
| 2026-10-29 | VPS `resolv.conf` 改为 223.5.5.5 + 114.114.114.114（备份 `.bak-20261029`） | 8.8.8.8/1.1.1.1 的 UDP 53 被掐死，原配置无备用导致全机失解析 |
| 2026-10-29 | xray 端口 443→8443（ufw 同步放行；VPS 配置备份 `config.json.bak-20261029`；Fedora 客户端同步改端口，备份同名） | 当时判断为 GFW 对 IP:443 定向干扰；当晚复盘认为证据不足（主因实为 DNS 连锁故障），换端口可能非必要但已实施且运行正常，保持现状观察（见第 6 节复盘修正） |
| 2026-10-29 | xray 新增内置 DoH（1.1.1.1/8.8.8.8）+ freedom `UseIPv4` | 中国公共 DNS 对 Google 返回污染答案；UDP 53 干净源被掐但 DoH 畅通 |
| 2026-10-29 | 重启 tailscaled 后遇控制面 TLS 延迟无法重登，转后台自动重试待自愈（当日傍晚已自愈上线） | DNS 修复后尝试恢复控制面；发现路径级 TLS 延迟（见第 6 节事件记录） |
| 2026-10-29 | VPS 部署 dnsproxy v0.86.0（`dnsproxy.service`，监听 100.118.65.105:53，DoH 上游），作为 tailnet 全局 DNS；当晚 admin 后台完成 nameserver 设置并开启 Override DNS servers，已下发验证生效 | 手机走 exit node 时 DNS 查询经 VPS 出境，上午曾撞 UDP 53 死亡；隧道内 DNS + DoH 上游彻底规避路径过滤与 DNS 污染 |
| 2026-11-03 | Fedora 客户端 xray 路由新增首条规则：`ip=[2001:67c:4e8::/48, 2001:b28:f23d::/48, 2a03:2880::/32, 2a00:1450::/32, 2607:f8b0::/32] → block`（配置备份 `config.json.bak-20261103`） | 报障「代理偶发卡死」。实测 IPv4 经代理 20/20 成功，但本机有公网 IPv6、应用优先连 IPv6，而 VPS 无任何全局 IPv6（`ping6` 报 Network is unreachable），IPv6 连接必然挂起/EOF（24h 内 3,105 次 `[2001:…]:80 unexpected EOF`）；健康检查只探 IPv4 所以从不告警。加规则让这些 IPv6 目标立即失败、客户端回落 IPv4（实测由 12s 挂起变 0.009s 失败，Telegram 15/15 恢复） |
| 2026-11-03 | Fedora 建 `/etc/gai.conf`：`precedence ::ffff:0:0/96  100`（优先 IPv4；回滚 `sudo rm /etc/gai.conf`） | 配合客户端 IPv6 拦截，让所有应用解析时把 IPv4 排在前面，避免先撞 IPv6 再回落 |
| 2026-11-03 | `vpnctl check` 增加 IPv6 路径探针：新增 `probe_ipv6_path`/`has_global_ipv6`/`ipv6_block_rule_present`，`health.json` 增加 `ipv6_state`/`ipv6_ms`/`ipv6_local`，`status` 增加 ipv6 行与告警（备份 `~/.local/bin/vpnctl.bak-20261103`） | 原健康检查只探 IPv4，故 24h 内 3,105 次 IPv6 挂起完全不被发现。现在区分 ok / blocked（有拦截规则且快速失败，健康）/ hang（超 3s，故障）/ fail（快速失败但无规则，故障）；实测拔掉规则即报 fail 并返回退出码 4，装回即 ok |
| 2026-11-04 | VPS 安装 Cloudflare WARP（proxy 模式，SOCKS5 127.0.0.1:40000），xray 增加 `warp` 出站与三条规则（GitHub 域名 / geoip:cloudflare / geoip:fastly），`routing.domainStrategy=IPIfNonMatch`；新增 `warp-keepalive` + `warp-proxy.timer` 每分钟保活 | 实测到 Cloudflare/Fastly 方向单流被限到 ~38 KB/s（OVH 对照 319 KB/s，4 并发合计 145 KB/s）；走 WARP 后 cdnjs 36→304 KB/s、GitHub 54→250 KB/s，非 CF 流量不受影响 |
| 2026-11-04 | VPS 新增 `/usr/local/bin/xray-apply`：改配置的唯一入口——JSON 检查 → `xray -test` → 备份 → 落盘 → 重启 → 起后自检（服务 active + 8443 监听），任一步失败自动回滚，线上配置不动 | 同日 07:33 的一次手工改动引用了不存在的 `geosite:office` 且 `-test` 与 `restart` 用了 `;` 串联，导致 xray 启动失败、代理宕机约 1 小时（记录见 `2026-11-04-xray-geosite-office-incident.zh-CN.md`）；把「先验证再重启、失败即回滚」固化成工具 |
| 2026-10-29 | Fedora 执行 `sudo tailscale set --accept-dns=false`，退出 tailnet 统一 DNS | 全局 Override 会使 Fedora 国内站解析绕香港 VPS 的 DoH，CDN 分配非最优节点；改回本地运营商 DNS（隧道与代理不受影响，手机仍走隧道 DNS）。恢复命令：`sudo tailscale set --accept-dns=true` |

## 8. 安全说明

- 本文档不含密钥。真实凭据位置：Fedora 客户端 `~/.config/xray/config.json`（0600，
  含 UUID/Reality 公钥/shortId）；VPS 服务端 `/usr/local/etc/xray/config.json`。
- dsh 的 `?token=` URL 每次启动重新生成，不要写入任何文档。
- VPS 仅允许密钥 SSH（密码登录已禁）；sudo 需要密码。
