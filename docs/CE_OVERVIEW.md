# AHPU Next 社区版（CE）开发与共建指南

欢迎来到 **`AHPU-Open/AHPU_NEXT-CE`** —— 基于 [`goesblank/AHPU_NEXT`](https://github.com/goesblank/AHPU_NEXT) 的官方认证开源社区维护版（采用类似 PCL2 与 PCL2-CE 的双轨协作模式）。

---

## 为什么存在「本体」与「社区版（CE）」？

- **本体（`goesblank/AHPU_NEXT`）**：保持稳定、克制与官方独家签名，适合追求稳妥日常使用的同学；
- **社区版（`AHPU-Open/AHPU_NEXT-CE`）**：面向所有愿意共同维护与玩出花样的安工程同学开放，支持大胆尝试实验性功能、社区插件、UI 新布局与新特性抢先体验。经真机验证成熟的特性会定期通过 PR 反哺回本体。

---

## 双端完美同机共存（不覆盖本体）

社区版全部通过**编译期构建变量**注入独立标识，不破坏与上游本体的代码同步：

| 配置项 | 本体（Official） | 社区版（CE） |
| :--- | :--- | :--- |
| 应用名 | `AHPU Next` | `AHPU Next CE` |
| Android 包名 | `com.goesblank.ahpu_next` | `com.goesblank.ahpu_next.ce` |
| iOS Bundle ID | `com.goesblank.ahpu-next` | `com.goesblank.ahpu-next.ce` |
| iOS App Group | `group.com.goesblank.ahpu-next` | `group.com.goesblank.ahpu-next.ce` |
| 更新检测源 | `goesblank/AHPU_NEXT` | `AHPU-Open/AHPU_NEXT-CE` |

---

## 本地构建社区版（CE）调试包

```bash
# Android 社区版调试包
APP_ID_SUFFIX=.ce APP_LABEL="AHPU Next CE" \
flutter build apk --debug --target-platform android-arm64 \
  --dart-define=APP_EDITION=ce \
  --dart-define="APP_NAME=AHPU Next CE" \
  --dart-define="APP_AUTHOR=AHPU-Open 社区维护团队" \
  --dart-define=APP_REPO_OWNER=AHPU-Open \
  --dart-define=APP_REPO_NAME=AHPU_NEXT-CE
```

> 推送到本仓库的 PR 与 `main` 分支会自动读取已配置好的仓库 Actions Variables，产出完整的 CE 双端测试包（无需本地配置任何密钥）。

---

## 同步上游本体与发版说明

- **自动同步**：仓库已配置 `.github/workflows/sync-upstream.yml`，每周一自动对比 `goesblank/AHPU_NEXT:main` 并创建同步 PR（也可在 Actions 页面手动点击 `Run workflow` 立即同步）；
- **社区版正式签名**：如需在 CE 仓库发布正式签名版 Android APK，请在 `Settings → Environments → release` 中配置一套**社区版独立的 Android Keystore**（`SIGNING_KEY_BASE64`、`KEYSTORE_PASSWORD`、`KEY_ALIAS`、`KEY_PASSWORD`），并开启 Org Owner 审批门控。
