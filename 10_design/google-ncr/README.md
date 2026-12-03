# Google NCR 扩展（强制 www.google.com 不走国家跳转）

## 作用

让 `https://www.google.com/search?...` 始终留在 `www.google.com`，不再被 302 到
`google.com.hk`（或其他国家域名）。等价于每次搜索前访问 `google.com/ncr`，但不丢查询词。

## 原理（2026-12-03 实测）

- 无 Cookie 访问 `google.com/search` → `302` 到 `google.com.hk/url?...pref=hkredirect...`；
- 访问 `google.com/ncr` → 服务器签发 `NID` Cookie（约 6 个月），之后 `google.com/search`
  不再跳转；伪造的 NID 无效（服务端校验）；
- **URL 参数 `gws_rd=cr` 同样让服务器跳过跳转**（`gws_rd` = google web search redirect，
  `cr` = country redirect 已完成），不需要任何 Cookie。

扩展用 `declarativeNetRequest` 给每个 `www.google.com/search` 请求补上 `gws_rd=cr`；
已带 `gws_rd` 的 URL 由一条高优先级 `allow` 规则放行，不会重复追加。

### 翻页为什么会失效（v1.1.0 修复）

v1.0.0 只覆盖 `main_frame`（整页导航）。但 Google 结果页的翻页是 **SPA 行为**：
点击页码不触发整页跳转，而是 JS 在后台发 `fetch`（`xmlhttprequest`）取下一页——
这个请求不带 `gws_rd`，服务器回 `302` 到 `google.com.hk`，前端随即把地址栏切到
`.com.hk`，之后所有翻页都留在 `.com.hk`，表现为“一翻页就失效”（2026-12-03 实测：
翻页 URL 无 `gws_rd` 时无论整页还是 XHR 都 302，带 `gws_rd=cr` 则 200）。

v1.1.0 的修复：

- 重定向规则的 `resourceTypes` 增加 `xmlhttprequest`，SPA 的翻页请求同样被补上
  `gws_rd=cr`，服务器直接回 200，前端不再切换域名；
- 新增一条规则：`google.com.hk/search?...` → `www.google.com/search?...&gws_rd=cr`，
  无论整页还是 XHR，落到 `.com.hk` 搜索都会被弹回 `www.google.com`（双保险；
  `manifest.json` 的 `host_permissions` 相应加入 `https://www.google.com.hk/*`）。

改完必须在 `chrome://extensions` 点扩展卡片上的**重新加载**（圆形箭头）才生效。

## 安装（一次性，约 1 分钟）

1. Chrome 打开 `chrome://extensions`，右上角打开**开发者模式**；
2. 点**加载已解压的扩展程序**，选择本目录
   `~/Desktop/20_AREAS/proxy-ctl/10_design/google-ncr`；
3. 要在**无痕窗口**也生效：扩展详情页打开**在无痕模式下启用**。

卸载：同一页面移除扩展即可，无任何残留。

## 验证

```bash
10_design/google-ncr/test_google_ncr.sh
```

覆盖：JSON 结构、规则正则分类（含翻页 URL 与 `.com.hk` 弹回）、线上 302/200 行为、
无头 Chrome 真实加载扩展后裸搜索 / 翻页 URL / `.com.hk` 搜索均不再出现
`hkredirect` 标记（2026-12-03 v1.1.0：7/7 通过）。

## 它改变不了什么

这个扩展只去掉**国家域名跳转**。搜索结果页顶部的“📍 深圳市宝安区 · 选择区域”
**不会**因此消失——那是 Google 按**出口 IP**（当前为 156.238.127.216，香港机房）
做的地理定位，与该用哪个域名无关。想让那个定位变化，只能换出口 IP，
或点页面上的“选择区域/更新位置信息”手动指定——**注意**：那个流程的首选按钮是
“使用精确位置”，走的是浏览器定位 API（WiFi 级精度），点了允许会比 IP 定位更精确；
要手动指定请在该页面**输入地名**而不是点精确位置按钮。详见
`10_design/browser-webrtc/README.md` §3.1 与根 README 2026-12-03 变更记录。

## 变更记录

- 2026-12-03 — What: 新增 `10_design/google-ncr/`（MV3 扩展 `manifest.json` + `rules.json`、`test_google_ncr.sh`、本 README）。 | Why: 用户要求“每次使用 www.google.com 搜索都强制走 /ncr”；实测 `gws_rd=cr` 参数与 /ncr 等效且无需 Cookie，适合用 DNR 静态规则实现。 | Who: user instruction -> assistant executed. | When: 2026-12-03 20:10–20:25. | Where: `10_design/google-ncr/`。 | How: 先用 curl 逐一验证 `gws_rd=cr`/`gl=us`/`ncr=1`/伪造 NID（仅 `gws_rd=cr` 与真 NID 有效），再写扩展与测试；`test_google_ncr.sh` 5/5 通过（含无头 Chrome 真实加载扩展验证）；blast radius = 仅本目录新增文件，浏览器侧需用户手动加载（rollback: 删除本目录并在 chrome://extensions 移除扩展）。

- 2026-12-03 — What: v1.1.0——重定向规则 `resourceTypes` 增加 `xmlhttprequest`（覆盖 SPA 翻页的后台请求），新增 `google.com.hk/search` → `www.google.com/search?...&gws_rd=cr` 弹回规则（双保险），`host_permissions` 加 `.com.hk`，测试增至 7 项（7/7 通过）；README 补翻页失效根因与“更新位置信息”流程的精确位置警告。 | Why: 用户实测 v1.0.0 一翻页就失效——翻页是 SPA 的 XHR（不经 main_frame 规则），无 `gws_rd` 被 302 到 `.com.hk`；且“更新位置信息”首选按钮走浏览器定位 API，用户点了之后定位更精确。 | Who: user report -> assistant fixed. | When: 2026-12-03 20:26–20:45. | Where: `10_design/google-ncr/{rules.json,manifest.json,test_google_ncr.sh,README.md}`。 | How: 用真实翻页 URL 实测（无 `gws_rd` 时整页/XHR 均 302，带 `gws_rd=cr` 均 200），无头 Chrome 加载扩展验证三种导航；blast radius = 扩展规则（rollback: revert 本次合并并在 chrome://extensions 重新加载旧版）。