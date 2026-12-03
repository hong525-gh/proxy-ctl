# 浏览器 WebRTC 泄漏加固（2026-12-02）

## 1. 问题

代理只接管 HTTP(S)/SOCKS 请求；WebRTC 的 ICE 走 UDP 直连，**不经过代理**。
任何页面只要调用 `RTCPeerConnection`，就能从 STUN 反射地址拿到真实公网 IP。

2026-12-02 实测（本机，代理运行中）：

```
$ python3 <STUN binding request to stun.l.google.com:19302, sent directly>
STUN sees: 112.97.204.9        # 真实出口（广东深圳联通），代理出口是 156.238.127.216（香港）
```

`10_design/browser-webrtc/test_webrtc_leak.sh` 用无头 Chrome 复现同一现象：控制组（空配置）
必定出现 `typ srflx` 的真实地址，加固组不得出现。

这与 Google 无关：任何站点（视频会议、广告、反欺诈脚本）都能用同一手段取到真实 IP。
它与代理分流也无关：sing-box 的路由规则管不到浏览器自己发的 UDP。

## 2. 修复

### 2.1 Chrome（需要 root，一条命令）

Chrome 的策略文件只能放在系统目录，用户目录下的 `~/.config/google-chrome/policies/` 不被读取
（2026-12-02 实测：放进去后 `test_webrtc_leak.sh` 仍然泄漏）。

```bash
sudo install -d -m 0755 /etc/opt/chrome/policies/managed
sudo install -m 0644 10_design/browser-webrtc/chrome-webrtc-policy.json \
  /etc/opt/chrome/policies/managed/webrtc.json
```

（重装同一个路径即可覆盖旧文件；装完必须重启 Chrome，策略只在启动时读取。）

`chrome-webrtc-policy.json` 内容（两个键并存只为一个原因，见下）：

```json
{
  "WebRtcIPHandling": "disable_non_proxied_udp",
  "WebRtcIPHandlingPolicy": "disable_non_proxied_udp"
}
```

**策略名随版本变化**：Chrome 157 的策略注册表里只有 `WebRtcIPHandling`，没有
`WebRtcIPHandlingPolicy`（2026-12-03 用 `strings /opt/google/chrome/chrome` 核实：注册表列出
`WebRtcIPHandling`、`WebRtcIPHandlingUrl`，枚举值含 `disable_non_proxied_udp`）。只写旧名会被
静默忽略——2026-12-02 装的是旧名，07:11 装好、07:12 重启 Chrome 后 `test_webrtc_leak.sh` 仍然泄漏。
文件里保留旧名是给更老的 Chrome 做兼容；当前版本忽略它，不会报错。

含义：WebRTC 只允许走代理的 TCP 通道，禁止任何非代理 UDP。代价是视频通话可能退化或不可用
（本机代理是 SOCKS5/TCP，没有 UDP 中继）；隐私优先时这是正确取舍。

装完**重启 Chrome**（不需要重启系统），在 `chrome://policy` 里应看到 `WebRtcIPHandling`，
再用 `test_webrtc_leak.sh` 复核：已配置组不得出现公网 `srflx` 候选。若仍然泄漏，先核对策略名是否
与本机 Chrome 版本匹配，再看 `chrome://policy` 里该策略是否显示为已生效。
卸载：`sudo rm /etc/opt/chrome/policies/managed/webrtc.json`，重启 Chrome。

### 2.2 Chrome（无需 root 的替代路径）

Chrome 只在启动时读取配置；运行中改 `Preferences` 会被退出时的写回覆盖，所以必须**先关闭 Chrome**，
再写入偏好 `webrtc.ip_handling_policy`（`~/.config/google-chrome/Default/Preferences` 里
`"webrtc": {"ip_handling_policy": "disable_non_proxied_udp"}`），然后重新打开。
这条路径只覆盖单个 profile，且不如策略文件稳（策略文件对无痕、所有 profile 都生效），仅作为
拿不到 root 时的兜底。

命令行开关 `--force-webrtc-ip-handling-policy=disable_non_proxied_udp` **无效**（2026-12-02 实测
仍然泄漏），不要用它。

### 2.3 Firefox（不需要 root）

Firefox 在每次启动时重新应用 profile 里的 `user.js`：

```bash
for p in ~/.mozilla/firefox/*/; do
  [[ -f $p/prefs.js ]] && install -m 0644 10_design/browser-webrtc/firefox-user.js "$p/user.js"
done
```

`firefox-user.js` 内容：

```js
user_pref("media.peerconnection.ice.proxy_only", true);
```

**重启 Firefox** 生效。代价同上：WebRTC 只能经代理，通话可能不可用。
卸载：删除各 profile 的 `user.js`，重启 Firefox。

## 3. 验证

```bash
10_design/browser-webrtc/test_webrtc_leak.sh              # 用默认代理 127.0.0.1:10808
10_design/browser-webrtc/test_webrtc_leak.sh --proxy ""   # 不走代理（控制组）
```

脚本做两次探测：控制组（空 profile，应看到真实 `srflx` 地址，证明探针有效）与已配置组
（复制真实 profile 的 `Preferences`，不得出现公网 `srflx`）。退出码 0 表示已配置组无泄漏。
Chrome 策略路径的验证要看 `chrome://policy`；Firefox 的验证是打开任意 WebRTC 测试页，
确认候选地址里没有 `112.97.204.9` 这类公网地址。

## 3.1 为什么修完 WebRTC，Google 还显示“深圳宝安”（2026-12-03）

策略生效、探针 PASS 之后，Chrome 无痕访问 Google 仍显示“宝安区 中国广东省深圳市 - 是根据您的 IP 地址推断出来的”。
这是 **Google 自己的 IP 库对代理出口的判定**，不是真实 IP 泄漏：

- `journal` 里 15 分钟内 360 条 `www.google.com` 全部走 `outbound/vless[proxy-backup]`，没有 direct、没有 reject，Chrome 也没有 UDP 连接；
- 用同一出口打开 Google，它自己的页面打印 `IP 地址：156.238.127.216`（代理出口，香港，HONG_KONG_LIGHTLAYER_TECHNOLOGY / AS54801）；
- `https://www.google.com/...` 会被 302 到 `google.com.hk`（Google 把这个 IP 判成港澳/内地），而 Google News / YouTube 的 `gl` 是 `US`——那是中国区没有对应版本时的兜底；
- 真实 IP 是 `112.97.204.9`（广东深圳联通），Google 把**香港机房 IP** 归到接壤的宝安区，于是看起来“精确到了真实位置”，属于巧合。

自证方法：在同一个无痕窗口打开 `https://ipinfo.io`，显示 `156.238.127.216 / Hong Kong` 就说明请求走的是代理；
Google 的“深圳宝安”只是它对这台香港服务器的定位。要换掉这个判定，只能换出口 IP，改客户端配置没用。

> ⚠️ “更新位置信息 / 选择区域”流程的首选按钮是**使用精确位置**——它调用浏览器定位 API（WiFi/基站级，比 IP 定位精确得多），点“允许”后 Google 会显示更精确的位置（2026-12-03 用户实测踩坑）。要手动指定，在该页面**输入地名**而不是点精确位置按钮；已经授权的话：无痕窗口全部关闭即失效；普通窗口在 chrome://settings/content/location 移除 google.com，并清除 google.com 的 Cookie。

### 3.1.1 决定性实验（2026-12-03 晚，推翻“证据不足”的质疑）

早期结论只靠 News/YouTube 的 `gl` 字段间接推断，证据不够。补做的对照实验：

1. 复制真实 Chrome 配置的 `Preferences`/`Local State` 到干净目录（**不复制任何 Cookie**），逐项检查确认
   其中**没有任何地理数据**（16 处 `location` 均为扩展安装位置枚举）；
2. 无头 Chrome 加载该配置、经 `127.0.0.1:10808` 代理渲染 `google.com/search?q=咖啡&hl=zh-CN`；
3. 结果：页面顶部显示“📍 深圳市宝安区 · 选择区域”，地图与“地点”结果全部落在宝安沙井一带；
4. 渲染后的 DOM（1.7 MB）里**没有 `uule=` 参数**——客户端没有向 Google 发送任何编码位置；
5. 同时段 journal：该实例的 `www.google.com` 等请求**全部**经 VPS 出口（156.238.127.216）；
6. WebRTC 策略在装、探针 PASS、无 geolocation 权限条目。

无 Cookie、无 uule、无 WebRTC、无权限、配置无位置数据——Google 仍返回宝安区。结论坐实：
**Google 的众包 IP 情报把出口 IP 156.238.127.216 定位到了深圳宝安**（该 VPN 出口的用户群物理上在哪，
Google 就从设备位置信号里学成哪；本机过去的正常使用也参与了这个学习）。这不是本机的主动泄漏，
客户端任何设置都改不了它；能改变的只有出口 IP 本身，或点页面上的“选择区域”手动覆盖。

证据：`~/.local/state/proxy-ctl/evidence/2026-12-03-google-geolocation/`（截图 + 渲染后 DOM）。

## 4. 变更记录

- 2026-12-02 — What: 新增本目录（`README.md`、`chrome-webrtc-policy.json`、`firefox-user.js`、`test_webrtc_leak.sh`）；Firefox 两个 profile 已装 `user.js`；Chrome 策略文件待以 root 安装。 | Why: 用户要求修复 WebRTC 泄漏；实测 STUN 直连返回真实公网 IP `112.97.204.9`，无痕模式无法阻止。 | Who: user instruction -> assistant executed. | When: 2026-12-02 10:20–10:45. | Where: `10_design/browser-webrtc/`；`~/.mozilla/firefox/{3heihzk1.default-release,dfnzkax4.default}/user.js`；`/etc/opt/chrome/policies/managed/webrtc.json`（待安装）。 | How: 先用无头 Chrome + 本地慢响应服务器做行为探针（控制组确认能复现泄漏），再验证 Chrome 偏好与 Firefox `user.js`；Chrome 策略需 root，交由用户执行一条 `sudo install`；blast radius = 浏览器 WebRTC 可用性（通话可能失效），回滚见 §2 各条。

- 2026-12-03 — What: 修正 Chrome 策略名——由 `WebRtcIPHandlingPolicy` 改为 `WebRtcIPHandling`（文件里同时保留旧名做版本兼容）；§2.1 补策略名随版本变化与复核方法。 | Why: 2026-12-02 装的旧名策略在 Chrome 157 上被静默忽略（`strings` 核实注册表只有 `WebRtcIPHandling`），07:12 重启后探针仍泄漏 `112.97.204.9`。 | Who: user question（是否需要重启）-> assistant 复核发现. | When: 2026-12-03 07:12–07:20. | Where: `10_design/browser-webrtc/{chrome-webrtc-policy.json,README.md}`；系统文件 `/etc/opt/chrome/policies/managed/webrtc.json` 需重装。 | How: 用 `strings` 读 Chrome 二进制里的策略注册表与枚举值，再用 `test_webrtc_leak.sh` 行为复核；blast radius = 仅 Chrome WebRTC 策略（回滚：删除该策略文件并重启 Chrome）。

- 2026-12-03 — What: 新增 §3.1（为什么修完 WebRTC，Google 还显示深圳宝安），并把探针控制组提示改为被系统策略拦下（预期）。 | Why: 用户装好策略、探针 PASS 后 Google 仍显示宝安；实测证明所有 Google 流量都走代理、Google 看到的 IP 是出口 IP 156.238.127.216，属 Google IP 库误判而非泄漏；旧提示会让人误以为探针失效。 | Who: user report -> assistant 复测归因. | When: 2026-12-03 07:35–07:50. | Where: `10_design/browser-webrtc/{README.md,test_webrtc_leak.sh}`. | How: journal 出站统计 + Google 页面自报 IP + google.com→.com.hk 跳转 + News/YouTube 的 gl 交叉验证；blast radius 仅文档与测试提示文案（回滚：revert 本次合并）。

- 2026-12-03 — What: §3.1 增补 §3.1.1 决定性实验（无 Cookie/无 uule/无 WebRTC/配置无位置数据的无头渲染仍显示宝安区），证据落盘 `~/.local/state/proxy-ctl/evidence/2026-12-03-google-geolocation/`。 | Why: 用户质疑早先仅凭 News/YouTube gl 字段的推断证据不足；补做对照实验后结论坐实为 Google 对出口 IP 的众包定位。 | Who: user challenge -> assistant executed. | When: 2026-12-03 20:00–20:35. | Where: `10_design/browser-webrtc/README.md` §3.1.1。 | How: 复制 Preferences/Local State（不含 Cookie）做无头渲染 + DOM 查 uule + journal 出站核对；blast radius 仅文档（rollback: revert 本次合并）。