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

扩展用 `declarativeNetRequest` 给每个 `www.google.com/search` 顶层导航补上
`gws_rd=cr`；已带 `gws_rd` 的 URL 由一条高优先级 `allow` 规则放行，不会重复追加。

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

覆盖：JSON 结构、规则正则分类、线上 302/200 行为、无头 Chrome 真实加载扩展后
裸 `google.com/search` 不再出现 `hkredirect` 标记（2026-12-03：5/5 通过）。

## 它改变不了什么

这个扩展只去掉**国家域名跳转**。搜索结果页顶部的“📍 深圳市宝安区 · 选择区域”
**不会**因此消失——那是 Google 按**出口 IP**（当前为 156.238.127.216，香港机房）
做的地理定位，与该用哪个域名无关。想让那个定位变化，只能换出口 IP，
或点页面上的“选择区域/更新位置信息”手动指定。详见
`10_design/browser-webrtc/README.md` §3.1 与根 README 2026-12-03 变更记录。

## 变更记录

- 2026-12-03 — What: 新增 `10_design/google-ncr/`（MV3 扩展 `manifest.json` + `rules.json`、`test_google_ncr.sh`、本 README）。 | Why: 用户要求“每次使用 www.google.com 搜索都强制走 /ncr”；实测 `gws_rd=cr` 参数与 /ncr 等效且无需 Cookie，适合用 DNR 静态规则实现。 | Who: user instruction -> assistant executed. | When: 2026-12-03 20:10–20:25. | Where: `10_design/google-ncr/`。 | How: 先用 curl 逐一验证 `gws_rd=cr`/`gl=us`/`ncr=1`/伪造 NID（仅 `gws_rd=cr` 与真 NID 有效），再写扩展与测试；`test_google_ncr.sh` 5/5 通过（含无头 Chrome 真实加载扩展验证）；blast radius = 仅本目录新增文件，浏览器侧需用户手动加载（rollback: 删除本目录并在 chrome://extensions 移除扩展）。
