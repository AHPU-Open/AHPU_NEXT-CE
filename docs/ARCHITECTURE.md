# AHPU Next 架构导览（开发者 5 分钟上手）

本文帮助新贡献者快速理解 **AHPU Next** 的分层边界、关键代码入口与测试验证方式。

---

## 1. 整体分层与依赖方向

本项目采用 **单向分层 + 功能域物理隔离** 架构，并通过 CI 静态脚本强制拦截违规依赖：

```mermaid
flowchart TB
    APP["lib/app/<br/>应用壳层、路由组装、全局同步胶水"]
    FEAT["lib/features/&lt;module&gt;/<br/>独立业务模块（严禁跨 feature 互相 import）"]
    CORE["lib/core/<br/>认证单飞锁、网络池、缓存、设计系统 Prism、原生桥接"]
    ANDROID["android/.../com/goesblank/ahpu_next/<br/>Glance 4尺寸小组件、课表闹钟、实况通知、后台下载服务"]
    IOS["ios/ (Runner + AhpuWidgetExtension)<br/>Swift 桥接、WidgetKit 双小组件、ActivityKit 灵动岛"]

    APP --> FEAT
    APP --> CORE
    FEAT --> CORE
    APP <-->|"MethodChannel:<br/>com.goesblank.ahpu_next/native"| ANDROID
    APP <-->|"MethodChannel + App Groups"| IOS
```

> **核心红线**：`lib/features/<A>/` 只能依赖 `lib/core/` 与自身目录，**禁止直接导入 `lib/features/<B>/`**。跨模块联动（例如：校历叠显考试、小组件/实况通知汇总课表+天气+电费）一律收口在 `lib/app/` 组装层完成。

---

## 2. 目录与关键文件速查

| 路径 | 职责说明 |
| :--- | :--- |
| `lib/core/auth/` | `AhpuAuthEngine`（金智统一认证单飞锁）、`wisedu_crypto.dart`（AES 加密）、`wxsmart_hall.dart`（微校园跳转） |
| `lib/core/config/` | `app_meta.dart`（版本、双版本风味 `APP_EDITION=official/ce`、协议与免定位双校区坐标）、`campus_config.dart`（十六进制编码的校园主机清单） |
| `lib/core/net/` | `HttpPool`（统一 CookieJar 与 WebVPN 透明路由）、`CampusNetDetector`（校内外网络自动切换） |
| `lib/core/design/` | `Prism` 设计系统（主题种子色、颜色风格、`PrismPageScaffold` 防覆盖皮肤容器、Bento 卡片与动效；开发规范见 [THEME_DESIGN_SPEC.md](THEME_DESIGN_SPEC.md)） |
| `lib/core/logging/` | `AppLog`（默认关闭、支持连点版本号 5 次开启的脱敏本地诊断日志） |
| `lib/core/native/` | `NativeBridge`（唯一 Flutter ↔ Android/iOS `MethodChannel` 门面，对测试/非原生环境优雅降级） |
| `lib/core/storage/` | `HotCache`（分区热缓存与防抖落盘）与 `SecureVault`（Android Keystore / iOS Keychain 加密凭据存储） |
| `lib/core/update/` | `AppUpdateService`（国内多源并发测速、VPN 双路由回退、64 位 SHA-256 强制校验与 iOS SideInstaller/SideStore 链路） |
| `lib/app/app.dart` | 根组件、冷启动错峰同步队列、切号缓存隔离与小组件/实况通知防抖去重下发 |
| `lib/app/router.dart` | `GoRouter` 全站路由表、兜底错误页与跨模块只读模型注入 |
| `lib/app/widget_sync.dart` | 统一构建推送给 Android Glance 与 iOS WidgetKit/ActivityKit 的 JSON 快照（课表、考试、天气、电费与皮肤） |
| `lib/features/timetable/` | 教务课表解析（`eams_parser.dart`）、实时状态机（`timetable_schedule_engine.dart`）、周课表/考试/搭子课表/作业 DDL/小组件工坊 |
| `lib/features/academic/` | 学业概览、培养计划学分波浪进度、成绩查询、安工程 4.0 GPA 模拟沙盘与多学期滑动联动 |
| `lib/features/electricity/` | 宿舍电费查询、楼栋目录与 7/30 天历史余额聚合 |
| `lib/features/second_class/` | 第二课堂五育学时预警、活动广场与签到检索 |
| `lib/features/weather/` | 基于双校区固定坐标的免定位中央气象台融合校园天气与课前/考前 ±30 分钟出行提醒 |
| `lib/features/{bulletin,calendar,campus_map,library,pe_test,services}/` | 校内公告订阅、双学期校历与 12 节实时作息表、双校区手绘地图、超星馆藏检索、体测查询与微校园 WebView 承载 |
| `android/.../MainActivity.kt` | Android `MethodChannel` 分发、图标原地切换、原生 HTTP/下载兜底与通知点击路由 |
| `android/.../{WidgetStore,TimetableWidgets,WidgetRefreshReceiver,ReminderReceiver,LiveActivityController,UpdateDownloadService}.kt` | Android 4 尺寸 Glance 小组件、7 天离线队列、课表闹钟、Android 16 实况胶囊与前台下载服务 |
| `ios/Runner/{IosNativeBridge,IosLiveActivityController}.swift` & `ios/Shared/AhpuLiveAttributes.swift` | iOS `MethodChannel` 桥接、WKWebView HttpOnly Cookie 双向同步、App Group 共享容器与 ActivityKit 灵动岛引擎 |
| `ios/AhpuWidgetExtension/{AhpuTimetableWidget,AhpuWeekTimetableWidget,AhpuLiveActivityWidget}.swift` | iOS WidgetKit 单日/本周双小组件与灵动岛/锁屏实时活动视图（共享单一 `.appex` 零额外 App ID） |

---

## 3. 本地开发、调试与离线测试

```bash
# 1. 拉取依赖
flutter pub get

# 2. 静态检查（需 0 warning / 0 error）
flutter analyze

# 3. 运行全部离线单元与 Widget 测试（无需校网与真实账号）
flutter test

# 4. 构建 arm64 Debug 包（包名自动带 .debug 后缀，可与正式版共存）
flutter build apk --debug --target-platform android-arm64
```

### 测试文件索引
- `test/core_infra_test.dart`：认证加解密、WebVPN 编解码、脱敏日志与更新校验；
- `test/timetable_engine_weather_test.dart`：课表三态状态机、明日预览、结课识别与天气出行窗口；
- `test/phase4_modules_test.dart` / `test/phase5_modules_test.dart` / `test/phase6_regression_test.dart`：各业务模块解析、小组件载荷、考试联动与页面交互回归；
- `test/design_system_test.dart` / `test/shell_test.dart`：Prism 主题与导航壳层。

---

## 4. CI 净室与安全红线（提 PR 必过）

[.github/workflows/ci.yml](../.github/workflows/ci.yml) 的 `verify` 作业会自动拦截以下违规改动：
1. `lib/`、`test/`、`android/`、`ios/`、`README.md`、`PRIVACY.md` 中不得出现明文校内域名或校园内网 IP（统一经 `lib/core/config/campus_config.dart` 的十六进制配置读取）；
2. `lib/` 业务代码（`lib/core/logging/` 除外）禁止直接调用 `print` / `debugPrint`，统一使用 `AppLog`；
3. `lib/features/<name>/` 禁止跨 feature 直接互引；
4. 禁止提交任何疑似真实 12 位学号（单测请统一使用占位学号 `202512340001`）、密码、Cookie、Token 或未脱敏截图。
