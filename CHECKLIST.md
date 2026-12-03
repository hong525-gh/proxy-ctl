# Check List

每类错误一条可执行检查项，进验收/自查阶段；新错误按"症状/根因/修复/本应拦住它的检查"追加。

- [ ] **网络拓扑变更类**（2026-11-18，metric 700→500 当日回退）：调整默认路由优先级 / 切换主备物理线路**之前**，先在目标拓扑下验证依赖链数据面，而非只 ping 网关——最小检查集：① `tailscale netcheck` 在该线路上 UDP 是否可用（本例蜂窝有线 UDP 被阻断）；② MagicDNS 上游路径（`dig @100.100.100.100`）在该线路上是否可达；③ tailscaled DERP/控制面的出口路径（GNOME 系统代理 → xray → 出站）是否与被切换线路构成循环依赖；④ `vpnctl status` 的当前出站是 primary 还是 backup（backup=tailnet 时，tailnet 死 = 代理死）。
  - 症状：metric 改 500 后，用户断开 WiFi 仅用有线，国内外网站一律打不开（其他设备走 M245 WiFi 正常）。
  - 根因：循环依赖死锁——蜂窝线路 UDP 阻断 → tailnet 仅剩 DERP；DERP/控制面经 GNOME 代理 → xray → 默认出站 = proxy-backup（tailnet，因主出口 8443 从本机不通而卡在 backup）→ 死锁；系统 DNS（MagicDNS→VPS）与 xray 非 cn DoH 同死。
  - 修复：当日回退 metric 700；①号结构修复 = tailscaled systemd drop-in 注入 `no_proxy`（见 vps 文档 2026-11-18 修订段）；根因与教训记入 `10_design/vps-tailscale-exit-node.md`。
  - 本应拦住它的检查：上述①–④（只做了 ICMP 预检，未验证 UDP/DNS/代理依赖链）。
- [ ] **链路假死判读类**（2026-12-03，USB RNDIS 假死 43 分钟）：把某条链路当作默认路径、或排查"整机无网"之前，判定依据必须是**数据面探测**而不是链路状态——`carrier 1`、NM `activated`、DHCP 租约未变都不等于"有网"。最小检查：① `ping -I <iface> -c 2 <IP 字面量>`（国内、国外各一个，先 IP 后域名）；② `ip route` 与 `ip -6 route` 看默认路由落在哪条链路（双栈要一起看）；③ `nmcli -f ipv4.route-metric,ipv6.route-metric con show <profile>` 确认度量；④ 不把 NM 自带 connectivity check 当保障（Fedora 配 `fedoraproject.org`，300 s 一轮，本次 43 分钟内未降权）。
  - 症状：WiFi 有租约、USB 链路 `activated`、carrier 1，但整机国内外网站全断；手动断开 USB 后立即恢复。
  - 根因：USB 数据面停止转发而链路层未断；默认路由（IPv4 700、IPv6 RA 100）仍指向它。
  - 修复：`10_design/net-failover/`（数据面探测 + 自动降权/回切，双栈一起改）+ 本项检查用于验收与排查。
  - 本应拦住它的检查：①–④（本次只看了 NM 状态与租约，未做接口绑定探测）。
- [ ] **DNS 兜底/解析器改动类**（2026-11-18，方案 B 实害回退）：给 DNS 加兜底解析器或钉解析器路径**之前**，先实测目标解析器的可达性与污染面——① 境外 DoH/IP 直连是否被墙（本例 `1.1.1.1:443` TCP FAIL、DoH 直连无响应）；② UDP:53 兜底对**境外域名**的回答是否会被 GFW 抢答污染，污染答案是否会与 geoip 分流叠加形成"→direct 挂死"（本例 gstatic `[socks -> direct]` 连续复现）。判定：污染注入比解析失败更危险，境外解析保持 fail-closed。
  - 本应拦住它的检查：改动前对目标解析器做直连 DoH/UDP 探测 + 对代表性境外域名做"兜底链解析→geoip 路由"端到端验证。
- [ ] **「某类地址必须直连」实现核对类**（2026-11-19，tailnet 绕 VPS 发夹）：给代理工具写分流模板时，凡设计写了「X 类地址直连」，逐条对照模板规则清单核实实现，**不得假设**上游内置规则已覆盖——sing-box 的 `ip_is_private` 只含 RFC1918，**不含 CGNAT `100.64.0.0/10`（Tailscale 段）**，tailnet IP 落 `route.final` 绕 VPS 发夹回本机（quiz 3.19s+）。修复：模板显式 `ip_cidr 100.64.0.0/10 → direct` + `domain_suffix .ts.net → direct`；固化：`test_singboxctl.sh` 结构断言「tailnet/ts.net direct」。检查方法：设计条目 ↔ 模板规则逐条勾对 + 用该网段真实地址实测一次并看 journal 出队。
- [ ] **流程偏离记录**（2026-11-18）：主出口被封锁期间 `vpnctl edit/rollback/restart` 的健康探针（`probe-in` 钉死主出口）必然失败，edit 会自动回滚——本次实验改用 `vpnctl validate` + 手动备份/安装/重启 + 主端口探测的偏离流程，结束即恢复原配置（与备份逐字节比对一致）。待主出口恢复后，验证 `vpnctl edit` 流程恢复正常。
- [ ] **tailnet 直连/中继判读类**（2026-11-27）：平板/手机经 Tailscale 访问本机变慢时，**先判路径、再查网络**——① `tailscale status` 里该 peer 是 `direct <endpoint>` 还是 `relay <region>`；② `tailscale netcheck` 的 `IPv6:` 与 `MappingVariesByDestIP`（对称 NAT）：**两端都有全局 IPv6 才可能直连**，一端缺失时 IPv4 对称 NAT 必然退 DERP；③ 双上行主机用 `ping -I <iface>` 分接口测网关，区分空口抖动与运营商抖动。
  - 症状：平板连本机 0.5–4s、`direct connection not established`，但同一线路 API 请求 0 丢包、25/25 成功。
  - 根因：`mifi-usb-test` 的 `ipv6.method: disabled`，本机无全局 IPv6；平板只有 IPv4 时没有可直连的地址族。
  - 修复：`nmcli con mod mifi-usb-test ipv6.method auto` + `nmcli dev reapply enp0s20f0u4u2`；IPv4 默认改走 USB（`M245_A953` 度量 800）。
  - 本应拦住它的检查：上述①–③（此前只测了 ping 丢包与 API 成功率，未看 direct/relay 与地址族）。

- [ ] **规则集内容审计类**（2026-12-02，geosite-cn 内含 Google 域名）：改分流模板或更新规则集后，**反编译规则集抽查**关键域名落在哪条分支，不能只看规则顺序想当然——`geosite-cn.srs` 收录了 60 余条"在中国可直连"的 Google 域名（`dl.google.com`、`fonts.googleapis.com`、`fonts.gstatic.com`、`clientservices.googleapis.com`、`safebrowsing.googleapis.com`、`www.gstatic.com`、`google-analytics.com`、`googleadservices.com` 等），域名规则先于 `geoip-cn` 命中，这些请求走 `direct` 并带真实公网 IP 出网，而本机直连 Google 又被阻断（实测 6s 超时）。检查方法：`sing-box rule-set decompile geosite-cn.srs` + 对代表域名 `grep`，或跑 `singboxctl.sh validate` 的 Google 覆盖审计（未覆盖即拒绝启动）。
  - 症状：Chrome 无痕访问 Google 被定位到真实城市；journal 显示 `safebrowsing.googleapis.com` / `www.gstatic.com` 等 `outbound/direct[direct]` 且请求超时。
  - 根因：`geosite-cn` 的域名规则先命中，`direct` 出站带真实 IP；2026-11-18 条目把同一症状归因于"DNS 污染 + geoip 叠加"，本次实测更正为**域名规则命中**。
  - 修复：模板在 `geosite-cn` 之前加 Google 覆盖规则（跟随 `route.final`，不固定 tag）；`validate` 增加静态检查 + 反编译审计；`test_singboxctl.sh` 增正向断言与"删掉覆盖规则必须拒绝启动"的负向回归测试。
  - 本应拦住它的检查：规则集反编译抽查 + 改模板后对关键域名做一次 journal 出队复核。

- [ ] **浏览器真实 IP 泄漏类**（2026-12-02，WebRTC）：只要代理是 SOCKS/HTTP 而不是 TUN，"代理已开"不等于"没有真实 IP 泄漏"——先分清三条通道：① HTTP(S) 走代理；② WebRTC/ICE 走 UDP 直连（`RTCPeerConnection` 一发 STUN 就拿到真实公网 IP）；③ 浏览器自身后台域名（safebrowsing/update）可能被分流规则送去直连。检查方法：跑 `10_design/browser-webrtc/test_webrtc_leak.sh`（控制组必须能看到真实 `srflx` 地址，加固组不得出现），并在 `chrome://policy` 确认 `WebRtcIPHandlingPolicy`。
  - 症状：Chrome 无痕访问境外站点仍被定位到真实城市；`chrome://webrtc-internals` 或测试页出现公网 `srflx` 候选。
  - 根因：WebRTC ICE 不经代理，无痕模式只隔离存储不改变网络路径；命令行开关 `--force-webrtc-ip-handling-policy` 与用户目录 policy 文件均无效（实测）。
  - 修复：Chrome 用 `/etc/opt/chrome/policies/managed/webrtc.json` 的 `WebRtcIPHandlingPolicy=disable_non_proxied_udp`；Firefox 用 profile 内 `user.js` 的 `media.peerconnection.ice.proxy_only=true`。
  - 本应拦住它的检查：改代理方案后，用行为探针（而不是看配置）确认浏览器侧没有旁路通道。

- [ ] **代理出口 IP 被 Google 定位到本机城市 ≠ 泄漏**（2026-12-03，宝安区误判复盘）：看到 Google 显示真实城市时，先按四条判据区分"主动泄漏"与"Google 对出口 IP 的众包定位"——① 同窗口开 `ipinfo.io` 确认请求走代理；② 无 Cookie 无头渲染搜索页（`--dump-dom`）看定位是否仍在；③ 页面源码查 `uule=` 参数（有 = 客户端发了位置，没有 = 纯服务端按连接 IP 判定）；④ journal 确认 Google 域名全部走代理出站。四条都指向出口 IP 时，结论是 Google 的 IP 情报库把该出口定位到了用户所在城市（VPN 出口的用户群在哪，Google 就学成哪），改客户端无用，只能换出口 IP 或点"选择区域"手动覆盖。
  - 症状：无痕、未登录、WebRTC 已封，Google 仍显示"宝安区…根据您的 IP 地址推断"。
  - 根因：Google 按连接源 IP（代理出口 156.238.127.216）做众包地理定位；该出口的用户（含本机历史使用）物理上在深圳宝安，被学成该地址。
  - 修复：定位无法靠客户端设置改变；`gws_rd=cr` 扩展（`10_design/google-ncr/`）只解决 google.com→google.com.hk 国家跳转，不去除城市定位。
  - 本应拦住它的检查：下结论"泄漏"或"巧合"之前，必须做①–④的对照实验，不得只凭 News/YouTube 的 gl 字段推断。
