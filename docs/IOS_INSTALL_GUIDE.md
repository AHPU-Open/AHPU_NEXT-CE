# AHPU Next iOS 版安装、更新与使用全指南

AHPU Next iOS 版基于 Flutter 3.47.4 与 Swift 原生桥接构建（支持 **iOS 15.0+**，灵动岛需 **iOS 16.2+**），**完全免费、开源（GNU GPL v3.0）、零第三方中转服务器**。账号凭据仅通过本机 iOS 钥匙串（Keychain）加密保存，严禁开启 `keychain-access-groups`（彻底规避免费 Apple ID 侧载 `-34018` 报错），原生兼容主流免费侧载工具。

> **v0.3.0 起已完整支持**：
> - **统一身份认证三路径**：账密 AES-128 直连 + **原生图形验证码弹窗**（普通验证码免跳网页）+ 加固版 `WKWebView` 网页认证（支持移动/桌面 UA 一键切换、原生 `WKHTTPCookieStore` 双向同步与退避轮询）+ **跨设备通行密钥 `ahpukey2:`**（Android → iPhone 一键免风控迁号）；
> - **全校高频功能**：校内外 WebVPN 自动切换、课表/成绩/考试/安工程 4.0 绩点沙盘/第二课堂/宿舍电费/学期报告/手绘地图、系统原生课前/考前/次日通知提醒；
> - **WidgetKit 双桌面小组件（1:1 复刻 Android，单扩展零额外 App ID）**：
>   - **「AHPU Next 课表」**：2×2 双风格（大号时间焦点 / 双课紧凑堆叠）、4×2 & 4×4 三布局（焦点时间轴 / 今明双栏并排 / 极简清单），支持降雨降温横幅、未来考试倒计时条、明日早八标、周末无课顺延、教师/节次/剩余节数/课表配色/结课徽章、皮肤壁纸与贴纸同步，下课按分钟自动翻页与 7 天离线跨天；
>   - **「AHPU Next 本周总览」**：支持 iPhone 4×4 与 iPad 8×4，复刻 **Bento 日程条** 与 **彩色周网格** 双风格；
> - **ActivityKit 灵动岛与锁屏实时活动（iOS 16.2+）**：三态极简无进度条（课前提醒 / 考前提醒 / 宿舍低电费），原生实时走秒倒计时，完整联动「智能 / 倒计时 / 教室时间」三种短文案模式；
> - **全站个性化**：`.ahputheme` 皮肤包外部直导（QQ / 微信 / 文件）、在线皮肤广场、手机端 DIY 皮肤工坊与 8 款应用图标原地切换（仅真机独立安装生效）。
>
> **双版本 IPA 选择指南**：
> - **`ahpu-next-ios-unsigned.ipa`（完整版，主力推荐）**：内置单一 `AhpuWidgetExtension.appex` 扩展目标（同时承载双桌面小组件与灵动岛，仅占 2 个免费 App ID：主 App + 扩展），支持 `ALTAppGroups` 动态重映射，适配 SideStore / SideInstaller / Sideloadly / TrollStore 独立侧载。
> - **`ahpu-next-ios-lite-unsigned.ipa`（精简无扩展版）**：移除了 `PlugIns/*.appex`，专为 **LiveContainer** 或免费 Apple ID 名额/App ID 极度紧张的场景准备（不含桌面小组件与灵动岛，其余全部主 App 功能完全一致）。

---

## 一、推荐安装方式分级（必读）

### 🥇 1. 主力日常使用（强烈推荐）：SideStore / SideInstaller 独立安装

将 AHPU Next 直接独立安装为手机上的一个常规 App（占免费 Apple ID **3 个名额中的 1 个**），可获得 **100% 完整原生体验**：
- 系统课前 / 考前 / 次日课表本地通知准时触发；
- 8 款应用图标原地切换（`setAlternateIconName`）正常生效；
- 在 QQ / 微信 /「文件」中点击 `.ahputheme` 皮肤包可直接「拷贝到 AHPU Next」一键导入。

#### A. 使用 FrizzleM / SideInstaller（按 iOS 系统版本分流）

> [!CAUTION]
> **官方来源与防钓鱼警示（必看）**：
> - SideInstaller **唯一官网**为 **[https://sideinstaller.net/](https://sideinstaller.net/)**，请务必警惕钓鱼仿冒站 `sideinstaller.com`；
> - 本仓库与交流群**严禁二次分发 SideInstaller 的 IPA**，请始终通过官网自行获取；
> - 请务必使用 **SideInstaller v2.7.0+（推荐 v2.7.1+）**，且在设置中将 **Anisette Server 保持为 `Auto`**，以规避苹果近期 `-29004` 登录风控；
> - 因 `LocalDevVPN` 已从 App Store 下架，统一改用 **WireGuard + `Loopback.conf`** 维持本机回环续签通道。

| 你的 iOS 版本 | SideInstaller 支持情况与操作路径 |
| :--- | :--- |
| **iOS 27+** | ✅ **完全免电脑自配对**：使用 SideInstaller v2.7.1+ 搭配 `a-Shell mini` + `WireGuard (Loopback.conf)` + `siboot` 在手机端直接完成配对与安装。 |
| **iOS 26.4 – 26.7** 与 **iOS 17.4 – 26.3** | ⚠️ **仍需电脑首次生成配对文件**（Mac / Windows 均可，后续免电脑续签）；临时应急可走易掉签的 Legacy 企业签，但不推荐作主力。 |
| **iOS 17.4 以下** | ❌ SideInstaller 不支持，请直接使用下方 **Sideloadly** 或 **TrollStore（巨魔商店）**。 |

已装好 SideInstaller 后，在 AHPU Next 应用内更新弹窗直接点击 **「通过 SideInstaller 一键安装」**（自动跳转官方中转页 `https://sideinstaller.net/open.html?url=...`），即可拉起安装或覆盖更新。

#### B. 使用 SideStore / AltStore 订阅源一键更新

打开 SideStore → **Sources** → 右上角 **+**，粘贴以下任意一个官方订阅源地址：

- **国内加速源（推荐，解决 Loopback VPN 下无代理直连超时）**：
  ```text
  https://fastly.jsdelivr.net/gh/goesblank/AHPU_NEXT@release-meta/altstore-source-cn.json
  ```
- **GitHub 官方直连源（海外或直连通畅环境）**：
  ```text
  https://cdn.jsdelivr.net/gh/goesblank/AHPU_NEXT@release-meta/altstore-source.json
  ```

---

### ⚠️ 解决「Loopback VPN 与代理互斥」导致国内拉不动 IPA 的兜底路径

SideStore / SideInstaller 安装或续签时**必须开启 WireGuard Loopback VPN**，但 iOS 系统同一时刻只允许运行一个 VPN 通道，无法同时开启代理软件；若校园网/移动网络在开启 Loopback 后连国内镜像源也出现超时，请使用 **100% 成功的本地导入兜底法**：

1. **先开启你的常用代理**（或使用可访问 GitHub Releases 的网络），在 Safari 打开 [AHPU Next Releases](https://github.com/goesblank/AHPU_NEXT/releases/latest)，下载 `ahpu-next-ios-unsigned.ipa` 并保存到系统 **「文件」App**；
2. **关闭代理软件**，打开 **WireGuard** 开启 `Loopback.conf` 通道；
3. 打开 **SideStore** 或 **SideInstaller** → 点击左上角 **+** → 选择刚才存到「文件」App 中的 `.ipa` 即可离线重签安装（无需再走外网下载）。

---

### 🥈 2. 电脑有线一键安装：Sideloadly（Windows / macOS 通用）

适合手边有 Windows 电脑、不想折腾 Loopback 的同学：
1. 在电脑安装 [Sideloadly](https://sideloadly.io/)（Windows 需安装非 Microsoft Store 版 iTunes 与 iCloud）；
2. 从 [GitHub Releases](https://github.com/goesblank/AHPU_NEXT/releases/latest) 下载 `ahpu-next-ios-unsigned.ipa`；
3. 数据线连接 iPhone，把 `.ipa` 拖进 Sideloadly，输入个人免费 Apple ID 点击 **Start**；
4. 安装后在 iPhone 打开 **设置 → 通用 → VPN 与设备管理**，信任对应开发者证书即可启动。

---

### 🥉 3. 名额不足备选：LiveContainer（推荐使用精简版 Lite IPA）

如果你免费 Apple ID 的 3 个侧载名额已用满，请下载 **`ahpu-next-ios-lite-unsigned.ipa`**（精简无扩展版，避免容器内扩展签名冲突）导入 **LiveContainer** 运行，并注意以下 **4 项容器限制**（非 AHPU Next 自身 Bug）：
1. **不支持桌面小组件与灵动岛**：LiveContainer 容器无法向系统主屏注册 WidgetKit / ActivityKit 扩展；
2. **本地通知默认失效**：必须在 LiveContainer 内找到 AHPU Next 设置并手动开启 **Fix Local Notification**；
3. **8 款原生应用图标切换不可用**：iOS 容器内无法调用主屏备用图标接口；
4. **外部点击 `.ahputheme` 皮肤包无法直接唤起 AHPU Next**：请先将 `.ahputheme` 存至「文件」App，再进入 AHPU Next「外观 → 导入本地皮肤包」手动选取。

---

### ♾️ 4. 永久免签（若系统支持）：TrollStore（巨魔商店）

若你的 iPhone 系统在 TrollStore 支持范围内（如 iOS 14.0 – 17.0 特定版本，本作最低要求 iOS 15.0），直接将 `ahpu-next-ios-unsigned.ipa` 分享至 **TrollStore** 安装即可永久使用，免 7 天续签、无 3 个 App 数量限制，且全部原生功能 100% 完整。

---

## 二、桌面小组件、灵动岛与免风控迁号教程

### 1. 添加「AHPU Next 课表」与「AHPU Next 本周总览」桌面小组件
1. 确认安装的是 **完整版 `ahpu-next-ios-unsigned.ipa`**（通过 SideStore / SideInstaller / Sideloadly / TrollStore 独立侧载），并**先打开一次 AHPU Next** 完成课表同步；
2. 可在 **课表 → 设置 → 桌面小组件** 工坊内自由定制：
   - 2×2 风格（大号时间焦点 / 双课紧凑堆叠）；
   - 4×2 / 4×4 布局（焦点时间轴 / 今明双栏并排 / 极简清单）；
   - 本周总览样式（Bento 日程条 / 彩色周网格）；
   - 教师/教室/节次/剩余节数/天气提示/皮肤壁纸与透明度（所有切换即刻同步）；
3. 返回 iPhone / iPad 主屏幕，长按空白处 → 点击左上角 **「编辑 / +」** → **「添加小组件」** → 搜索 **`AHPU Next`**，按需添加 **「AHPU Next 课表」**（小/中/大号）或 **「AHPU Next 本周总览」**（iPhone 大号 / iPad 超大号）。

### 2. 开启 iOS 16.2+ 灵动岛与锁屏实时活动
1. 前往 iPhone **设置 → AHPU Next → 实时活动**，确认已开启 **「允许实时活动」** 与通知权限；
2. 打开 AHPU Next → **我的 → 灵动岛与课表实况**（或 **课表 → 设置 → 灵动岛与课表实况**）；
3. 打开总开关，按需配置课前提前时长（10–30 分钟）、考前提醒、低电费阈值与短文案模式（智能 / 倒计时 / 教室时间），点击 **「发送 30 秒实况预览」** 即可立刻在灵动岛和锁屏预览真机效果。

### 3. Android → iPhone 一键免风控迁号（`ahpukey2:` 通行密钥）
如果新设备直接登统一认证频繁触发滑块/短信验证，推荐用旧手机一键导出带会话票根的 `ahpukey2:` 密钥：
1. 在已登录的 **Android 版 AHPU Next** 进入 **我的 → 统一身份认证 → 导出密钥**；
2. 打开 **「附带当前登录会话票根（免风控）」** 开关，点击 **「复制加密密钥」**（生成以 `ahpukey2:` 开头的 AES-128 加密串，**切勿发给他人**）；
3. 在 **iPhone 版 AHPU Next** 进入 **统一身份认证 → 导入通行密钥**，粘贴导入后将直接复用已过风控的 `CASTGC` 票根完成登录；
4. 若直接在 iPhone 上首次登录：普通图形验证码会直接弹出原生验证码窗口填码直连；如需官方电脑端扫码登录，可在「网页认证 / 补签」页右上角点 **「桌面版」** 一键切换。

---

## 三、常见问题排查

- **启动提示「未受信任的开发者」**：前往 `设置 → 通用 → VPN 与设备管理` 点击信任你的 Apple ID 证书。
- **无法在校园网直连教务 / 体测系统**：首次启动时请允许「本地网络」权限（或前往 `设置 → AHPU Next → 本地网络` 开启）。
- **桌面小组件显示「小组件共享容器未就绪」**：说明当前安装包或运行环境缺少有效的 App Group 共享容器权限（常见于使用 Lite 精简版、LiveContainer 或部分会剥离 entitlements 的第三方云模拟器）。请改用完整版 `ahpu-next-ios-unsigned.ipa` 并通过 SideStore / SideInstaller / TrollStore 独立安装。
- **如何确认 8 款图标切换功能**：iOS 模拟器（Simulator）中 `supportsAlternateIcons` 默认返回 `false`，且 LiveContainer 容器不支持；请在**真机独立侧载**环境下验证。
- **交流反馈与内测群**：欢迎加入 QQ 群 **`190749704`** 反馈 iOS 真机体验（校园网直连 / WebVPN / 教务 / 二课 / 电费 / 小组件与灵动岛）。

---

## 四、无苹果设备云端验收与开源真机云测（给开发者与贡献者）

即使手头没有 Mac 或 iPhone，也可以通过以下三轨免费完成 iOS 验证：

1. **GitHub Actions 云端 iOS Simulator 自动截屏（零配置）**：
   - 运行仓库中的 `iOS Simulator Smoke & Screenshots`（`.github/workflows/ios-simulator-test.yml`），自动在 `macos-15` 启动最新 iPhone 模拟器并产出 9:41 标准状态栏的真机渲染截图 Artifact（`ahpu-next-ios-simulator-screenshots`）。
2. **Appetize.io 网页交互点击试玩（免费约 30 分钟/月）**：
   - 在 CI `build-ios-unsigned` 产物中下载 `ahpu-next-ios-simulator-app`（`ahpu-next-ios-simulator.zip`），直接拖入 [Appetize.io](https://appetize.io/) 即可在 Windows 浏览器中点击操作。
3. **BrowserStack Open Source Program（开源免费真实 iPhone 云测）**：
   - 本项目为公开的 **GNU GPL v3.0** 非商业开源项目，符合 [BrowserStack Open Source Program](https://www.browserstack.com/open-source) 终身免费申请资格。
   - **重要边界说明**：BrowserStack 真机机房位于境外，**无法直连安徽工程大学校内纯内网（如校内直连教务与 `172.16.x.x` 体测）**，仅用于验收 **iOS 真机 UI 布局、安全区避让、WKWebView 兼容与校外 WebVPN 登录链路**；校内直连体验请由 QQ 群 `190749704` 的校内 iPhone 同学实机协助验收。

### BrowserStack Open Source 申请参考模板（英文）

提交地址：[https://www.browserstack.com/open-source](https://www.browserstack.com/open-source)

```text
Project Name: AHPU Next
Repository URL: https://github.com/goesblank/AHPU_NEXT
License: GNU General Public License v3.0 (GPL-3.0)
Website / Releases: https://github.com/goesblank/AHPU_NEXT/releases

Project Description:
AHPU Next is a free, non-commercial, open-source cross-platform campus client
(Flutter + Kotlin/Jetpack Glance + Swift) built for students of Anhui Polytechnic
University. It is strictly local-first with zero third-party backend servers,
privacy-respecting (zero location/camera permissions), and distributed under GPL-3.0.

Why we need BrowserStack Open Source:
The core maintainers develop on Windows without physical macOS/iOS hardware and
compile unsigned iOS builds via GitHub Actions. Access to real iOS devices on
BrowserStack App Live will allow us to verify iOS layout safe areas, WKWebView
cookie handoff, alternate app icons, and WebVPN flows before community releases.
```
