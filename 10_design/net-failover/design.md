# net-failover：有线优先 + 数据面探测降权

- 版本：1.2（1.1 回切验收时发现"按默认路由表判断"会误报；1.2 改为内核查路 + 双包探测）
- 日期：2026-12-03
- 状态：已实施（离线测试通过），未安装到系统
- 关联文档：[VPS Tailscale Exit Node 与远程访问架构](../vps-tailscale-exit-node.md) §6.11、§6.12；[CHECKLIST](../../CHECKLIST.md)

## 1. 结论与边界

2026-12-03 早晨的断网不是配置写错，而是**链路假死**：USB RNDIS 有线（`enp0s20f0u4u2`，M245 随身 WiFi 的 USB 网卡）链路层一直是 `activated`、carrier 为 1、IPv4 地址 `192.168.0.103` 自 11-26 起未变，日志里没有掉线记录，但数据面已经不能转发。NetworkManager 按 metric（有线 700 < WiFi 800）继续把默认路由压在它上面，整机从 06:19 起完全无网，`tailscaled` 连续报 `connectivity impacted`，直到 07:02:26 用户手动断开有线才恢复。

本组件在**不改动"有线优先"**的前提下补上"数据面健康判定"：有线不通时自动把它的度量抬到 20000，让 WiFi 接管；有线恢复且探测通过后自动切回。边界：

1. **不改依赖链**：不碰 WiFi、不碰 M245 上游、不碰 tailscale/sing-box 配置。
2. **不做负载均衡**：同一时刻只有一条默认路由，避免出口地址漂移（与 xray 设计 D9 的哲学一致）。
3. **不处理"两条链路同时无网"**：WiFi 与 USB 是同一台 M245 的两条路径、同一个上游；上游整体断掉时降权没有意义，本组件明确不降权（见 §4）。
4. **不断连接**：降权只改 route metric，不断开 DHCP、不重连，避免 USB 网卡重枚举（11-13 的 13 次掉线教训）。
5. **状态只存一处**：以 NetworkManager profile 里的 metric 为唯一事实源，服务重启或机器重启后自愈，不引入第二个状态文件。

## 2. 5W1H

What: 一个常驻的链路看门狗 `net-failover.service`：有线优先保持不变，有线数据面失效时自动降权到 WiFi，恢复后自动回切。  
Why: 2026-12-03 早晨有线假死导致整机断网 43 分钟，只能手动断开有线；NM 自带的连通性检查（300 秒一轮）没有起效。  
Who: 用户确认方案；助手设计、实现、离线测试；root 安装与实机切换由用户执行。  
When: 2026-12-03 设计并实施；用户后续手动切换有线网络做验收。  
Where: 本机 NetworkManager profile `mifi-usb-test`（UUID `b6ce4854-528b-4afe-bd4a-eef29ea5b60a`，按 MAC `AC:00:33:AA:96:33` 绑定）与 WiFi `wlo1`。  
How: IP 字面量 + 绑定接口探测 → 连续判定 → `nmcli` 改 metric + `reapply` → 失败兜底重激活；systemd 单元常驻，日志进 journal。

## 3. 为什么必须保持有线优先

这不是偏好问题，是 2026-11-27 定稿的测量结论（见 `../vps-tailscale-exit-node.md` §6.11）：

| 项 | USB RNDIS 有线 | WiFi（M245_A953） |
|---|---|---|
| 网关 RTT | 0.34 / 0.52 / 0.93 ms | 1.4 / 23 / 211 ms |
| 全局 IPv6 | 有（`ipv6.method auto` 后） | 有 |
| 平板直连 | 直连 87–120 ms | 同样可直连 |

- USB 链路是当前最稳、抖动最小的路径；WiFi 的空口抖动会让 API 请求出现 1.5 s 级尖峰。
- 平板经 Tailscale 直连依赖 IPv6 存在；把默认路径换走不会立刻破坏这一点（WiFi 也有 IPv6），但会丢掉"低抖动"这一收益。
- 2026-11-18 曾把有线改成优先（metric 500）并在当天回退：当时"有线-only"触发 tailnet 依赖死锁。因此本组件的每一次切换都以**数据面探测通过**为前提，正好满足 `CHECKLIST.md` 第 5 条的"先验证依赖链再切"。

## 4. 判定与状态机

采样周期 5 秒。两类状态：`normal`（有线优先，metric 700 / auto）与 `demoted`（有线降权，metric 20000 / 20000）。

| 当前态 | 条件 | 动作 |
|---|---|---|
| normal | 有线探测通过 | 无（清零失败计数） |
| normal | 连续 2 次失败，**且** WiFi 已连接且其探测通过 | demote |
| normal | 连续 2 次失败，但 WiFi 未连接/探测失败 | 无（日志记录原因，不制造更坏的结果） |
| demoted | 连续 2 次成功，且距上次降权 ≥ 60 s | promote |
| demoted | 其他 | 无 |
| 任意 | 有线连接不再激活（拔掉/被用户断开/USB 重枚举） | demoted 时**保持**降权；缺席满 600 s 才复位 metric 为 700 / -1 |

探测口径（遵守 11-13 的"先 IP 字面量后域名"教训）：

```bash
ping -I <iface> -c 2 -i 0.3 -W 2 -q 223.5.5.5      # 任一目标有回应即算"通"
ping -I <iface> -c 2 -i 0.3 -W 2 -q 180.76.76.76
```

- 不用域名：有线假死时系统 DNS 也不可信，用域名会把"DNS 挂"误判成"链路挂"。
- 不走代理：`ping` 不读代理环境变量，天然绕开 GNOME 系统代理 → xray/sing-box 的依赖链。
- 绑定接口：不依赖当前默认路由，被测链路即使不是默认路由也能测。
- 每个目标发 2 个包：蜂窝链路有瞬时丢包，单包探测会把"丢了一个包"误判成"链路断了"，导致降权/回切来回抖（1.2）。

**为什么"不活跃"不立刻复位**（1.1，2026-12-03 实机发现）：USB 网卡会重枚举。验收时 07:47:47 降权后，07:48:13 设备 `unmanaged`（`rndis_host ... unregister`），07:48:20 以 `enp0s20f0u4u1` 重新出现并自动接回同一 profile。1.0 在 07:48:19 看到"不活跃"就把 metric 复位成 700，于是一秒后接回的死链路又抢走默认路由——13 次/天的重枚举会把"自动恢复"变成"每 10 秒断一次"。1.1 改为：不活跃只开始计时，连续缺席 600 秒才复位；这段时间里链路回来仍带着 20000，探测通过后才 promote。

降权为什么要**同时改 IPv6**：`ipv6.route-metric` 为 `-1`（auto）时，NM 给以太网 RA 默认路由的度量是 100、WiFi 是 600 —— IPv6 默认路由本来就偏有线，只改 IPv4 会让 Tailscale 仍挂在死链上。因此 demote 把两族一起抬到 20000，promote 恢复 `700` 与 `-1`。

## 5. 实现

| 文件 | 作用 |
|---|---|
| `net-failover.sh` | 看门狗本体（常驻循环）；`update_state` 为纯判定函数，便于离线测试 |
| `net-failover.service` | systemd system unit，`After=NetworkManager.service`，`Restart=always` |
| `install.sh` | 安装/卸载（需 root）；`--uninstall` 会停服务并把 metric 复位 |
| `test_net_failover.sh` | 离线测试 18 项：状态机 7 例 + 不活跃处理 3 例 + 设备解析 2 例 + 探测 2 例 + 实际路径 3 例（含"20000 度待用路由不算在用"回归）+ metric 命令 1 例 |

安装路径（SELinux Enforcing 下必须避开 `lib_t`）：

| 路径 | 内容 | 上下文 |
|---|---|---|
| `/usr/local/sbin/net-failover.sh` | 看门狗脚本 | `bin_t`（可执行） |
| `/usr/local/share/doc/net-failover/design.md` | 本设计（`Documentation=` 指向它） | `usr_t` |
| `/etc/systemd/system/net-failover.service` | unit | `systemd_unit_file_t` |

关键常量（脚本顶部集中定义）：

```bash
PROFILE_UUID="b6ce4854-528b-4afe-bd4a-eef29ea5b60a"
WIFI_IFACE="wlo1"
NORMAL_V4_METRIC=700
NORMAL_V6_METRIC=-1
DEMOTED_METRIC=20000
INTERVAL=5
FAIL_THRESHOLD=2
OK_THRESHOLD=2
PROMOTE_COOLDOWN=60
INACTIVE_RESET=600
```

降权动作与兜底：

1. `nmcli connection modify "$PROFILE_UUID" ipv4.route-metric 20000 ipv6.route-metric 20000`
2. `nmcli device reapply <wired-dev>`（不断连接）
3. 2 秒后用 `ip route get 223.5.5.5` 与 `ip -6 route get 2001:4860:4860::8888` 看流量实际从哪条链路出去（**不能只 grep 默认路由表**：降权后 20000 度的默认路由仍在表里，会误判成"没搬走"，见 1.2）；若仍走有线，`nmcli connection up "$PROFILE_UUID"` 重激活后再查一次
4. 仍失败则只记日志，保持降权态（宁可让降权生效不足，也不反复重连制造更大故障）

## 6. 验收

离线（`./test_net_failover.sh`）：状态机全部断言通过、`probe` 对不存在的接口返回失败、`wired_dev` 从模拟 `nmcli` 输出中正确解析设备名。

实机（用户手动切换有线网络时观察）：

- **场景 A（有线正常）**：默认路由走有线（IPv4 metric 700、IPv6 auto/100）；服务每 5 秒探测，journal 无动作。
- **场景 B（有线假死）**：断开 M245 的 USB 数据面（拔网线/USB，或让上游断开而链路仍在）→ 10–20 秒内出现 `demoted` 日志，默认路由切到 `wlo1`，国内外访问恢复；有线恢复后 ≤70 秒自动 `restored`。
- **场景 C（WiFi 不可用）**：先断开 WiFi 再让有线假死 → 服务不降权，日志给出原因；避免"降权后整机更惨"。

验收命令：

```bash
journalctl -u net-failover -f
ip route; ip -6 route
nmcli -f ipv4.route-metric,ipv6.route-metric connection show mifi-usb-test
```

## 7. 回滚

```bash
sudo ./install.sh --uninstall    # 停服务、删单元、metric 复位 700 / -1
```

文档回滚 = revert 本次合并。安装前的原始状态：有线 700 / auto、WiFi 800，无本服务。

## 8. 风险

| 编号 | 风险 | 处置 |
|---|---|---|
| R1 | `reapply` 不搬默认路由 | 兜底重激活并复检；仍失败只记日志 |
| R2 | 探测目标对 ICMP 不响应 | 两个目标任一成功即算通；误降权可用 `--uninstall` 立即撤销 |
| R3 | 有线恢复但很慢（RTT 高）仍回切 | 当前接受；后续可加"网关 RTT 阈值"（本次不做） |
| R4 | 与 11-18 同类的 tailnet 依赖 | 降权前验证 WiFi 数据面；回切前验证有线数据面 |
| R5 | 服务被停后停留在降权态 | `--uninstall` 复位；metric 为唯一状态源，服务重启自愈 |

## 9. 变更记录

- 2026-12-03（v1.2）— What: 判定"降权是否生效"改用 `ip route get`/`ip -6 route get`（内核实际选路），不再 grep 默认路由表；探测改为每目标 2 包（`-c 2 -i 0.3 -W 2`）。| Why: 1.1 回切验收时 08:19:03 出现 `WARNING: default route still on ...` 并触发一次多余的重激活；实际只是降权后 20000 度默认路由仍留在表中，流量已走 WiFi。| Who: 用户执行回切验收并贴日志 → 助手定位与修复。| When: 2026-12-03 08:19-08:30. | Where: `10_design/net-failover/{net-failover.sh,test_net_failover.sh,design.md}`、`10_design/vps-tailscale-exit-node.md` §6.12、`README.md`。| How: `route_uses()` 替换 `default_via()`，测试改为 3 项实际路径断言（含回归项）。回滚：revert 本次合并并重装。
- 2026-12-03（v1.1）— What: `inactive_tick` + `INACTIVE_RESET=600`：有线不活跃不再立刻复位度量，缺席满 600 秒才复位；`install.sh` 改为 `enable` + `restart`（重装才能换上新脚本）；测试 15→18 项。| Why: 1.0 安装后实测，07:48:13 USB 重枚举、07:48:19 脚本复位 metric=700、07:48:20 新设备 `enp0s20f0u4u1` 自动接回并抢走默认路由；若链路仍假死，每次重枚举都会造成一次 10 秒级断网。| Who: 用户执行安装并贴日志 → 助手定位与修复。| When: 2026-12-03. | Where: `10_design/net-failover/{net-failover.sh,install.sh,test_net_failover.sh,design.md}`、`10_design/vps-tailscale-exit-node.md` §6.12、`README.md`。| How: 状态机加"不活跃计时"分支并补 3 项离线断言；安装改为强制重启服务。回滚：revert 本次合并并重装。
- 2026-12-03 — What: 新增 `10_design/net-failover/`（design.md + net-failover.sh + net-failover.service + install.sh + test_net_failover.sh）；README、CHECKLIST、vps 文档 §6.12 同步。| Why: 2026-12-03 有线假死导致整机断网 43 分钟，需在保持有线优先的前提下自动切换。| Who: 用户确认方案 → 助手设计与实施。| When: 2026-12-03. | Where: `10_design/net-failover/`、`README.md`、`CHECKLIST.md`、`10_design/vps-tailscale-exit-node.md`。| How: 先写设计再落代码；离线测试全绿后合并；安装（root）由用户执行。回滚：`install.sh --uninstall` + revert 合并提交。
