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

`chrome-webrtc-policy.json` 内容：

```json
{
  "WebRtcIPHandlingPolicy": "disable_non_proxied_udp"
}
```

含义：WebRTC 只允许走代理的 TCP 通道，禁止任何非代理 UDP。代价是视频通话可能退化或不可用
（本机代理是 SOCKS5/TCP，没有 UDP 中继）；隐私优先时这是正确取舍。

装完**重启 Chrome**，在 `chrome://policy` 里应看到 `WebRtcIPHandlingPolicy`。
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

## 4. 变更记录

- 2026-12-02 — What: 新增本目录（`README.md`、`chrome-webrtc-policy.json`、`firefox-user.js`、`test_webrtc_leak.sh`）；Firefox 两个 profile 已装 `user.js`；Chrome 策略文件待以 root 安装。 | Why: 用户要求修复 WebRTC 泄漏；实测 STUN 直连返回真实公网 IP `112.97.204.9`，无痕模式无法阻止。 | Who: user instruction -> assistant executed. | When: 2026-12-02 10:20–10:45. | Where: `10_design/browser-webrtc/`；`~/.mozilla/firefox/{3heihzk1.default-release,dfnzkax4.default}/user.js`；`/etc/opt/chrome/policies/managed/webrtc.json`（待安装）。 | How: 先用无头 Chrome + 本地慢响应服务器做行为探针（控制组确认能复现泄漏），再验证 Chrome 偏好与 Firefox `user.js`；Chrome 策略需 root，交由用户执行一条 `sudo install`；blast radius = 浏览器 WebRTC 可用性（通话可能失效），回滚见 §2 各条。
