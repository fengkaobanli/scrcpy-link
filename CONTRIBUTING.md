# 贡献指南（Contributing to `scrcpy-link`）

欢迎为 **`scrcpy-link`** 贡献代码、文档、本地化翻译或问题排查！本仓库采用**AI 工程索引与人类贡献者共享同一事实源**的文档架构，提交代码前请先通读本指南与 [AGENTS.md](AGENTS.md) 中的核心约束。

---

## 1. 仓库文档导览

| 文档 | 适用场景 |
| --- | --- |
| [AGENTS.md](AGENTS.md) | 速查入口：技术栈快照、子系统路由表、11 条工程/CI 铁律、文档联动约定 |
| [docs/architecture.md](docs/architecture.md) | 理解双端整体架构、8 大逻辑子系统地图与 4 条核心数据流 |
| [docs/ios-guide.md](docs/ios-guide.md) | 开发 iOS / iPadOS 客户端、`porting/` 原生静态库、原生多窗口引擎与本地化 |
| [docs/android-guide.md](docs/android-guide.md) | 开发 Android 伴生端（`Scrcpy Link 伴生 v1.2.0`）、双 Tab 免 Root 策略与 ReCam/LSPosed 引擎 |
| [docs/companion-protocol.md](docs/companion-protocol.md) | 查阅或扩展 `localabstract:scrcpy_companion`（v3）协议与三代包名兼容契约 |
| [docs/remote-camera-protocol.md](docs/remote-camera-protocol.md) | 查阅或扩展 `SCAM v1` 视频帧与 `SCMC v1`（相机跟随 + `EVT_HAPTIC` 震动）协议 |
| [docs/archive/upgrade-v4.md](docs/archive/upgrade-v4.md) | 历史归档：上游 `scrcpy v3.3.4 → v4.0` 与 SDL2 → SDL3 升级记录 |

---

## 2. 开发环境前置要求

### iOS / iPadOS 端（`scrcpy-app/` + `porting/`）
- **操作系统与 IDE**：macOS 15+，**Xcode 16.4+**（与 GitHub Actions `macos-15` Runner 对齐；使用 iOS 26 / Swift 6.2+ API 必须加 `#if compiler(>=6.2)` 或 `__IPHONE_OS_VERSION_MAX_ALLOWED >= 260000` 守卫）。
- **原生静态库工具链**（首次构建 `porting/` 时需要）：
  ```sh
  brew install cmake meson ninja pkg-config nasm autoconf automake libtool go fmt googletest lz4 brotli zstd
  ```
  以及 `gas-preprocessor.pl`（参考 [`.github/workflows/build-ios-ipa.yml`](.github/workflows/build-ios-ipa.yml)）。
- **子模块初始化**：
  ```sh
  git submodule update --init --recursive
  ```

### Android 伴生端（`android-cam/`）
- **JDK**：**JDK 17**（推荐 Temurin 17）。
- **Android SDK**：Android SDK Platform 35、`build-tools;35.0.0`（Gradle Wrapper `android-cam/gradlew` 会自动拉取 Gradle 与依赖）。

### 通用脚本工具
- **Python 3.9+**（标准库即可运行 `scripts/check_docs.py`；运行 `scripts/generate_app_icons.py` 需系统具备图标渲染依赖，详见 [docs/ios-guide.md](docs/ios-guide.md#6-utf-16-be-本地化与-v4-b-图标规范)）。

---

## 3. 本地构建与测试流程

### 3.1 构建与测试 Android 伴生端
```sh
cd android-cam
./gradlew testDebugUnitTest lintVitalRelease assembleDebug assembleRelease
```
- 全部 12 个 JUnit 4 单元测试位于 `android-cam/app/src/test/`。
- Release APK 默认使用 debug keystore 签名，便于开源社区与 Root 设备直接安装；CI 产物命名见 [`.github/workflows/build-android-apk.yml`](.github/workflows/build-android-apk.yml)。

### 3.2 构建与测试 iOS / iPadOS 客户端
1. **构建原生静态库（首次或 `porting/` 变更后）**：
   ```sh
   bash scripts/ci-build-porting-libs.sh
   ```
   如需重新构建 `scrcpy-server`，执行 `make -C porting scrcpy-server`。
2. **运行 iOS 单元测试（无签名 Simulator）**：
   ```sh
   xcodebuild test \
     -project "scrcpy-app/Scrcpy Remote.xcodeproj" \
     -scheme "Scrcpy Remote" \
     -configuration Debug \
     -destination "platform=iOS Simulator,id=<SIMULATOR_UDID>" \
     CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM=""
   ```
   > **提示**：GitHub Actions 目前仅自动跑 `RemoteCameraProtocolTests`，提交涉及多窗口、ADB 配对、多 IP 解析、设备识别或截图/按键的改动时，请务必在本地跑全量 9 个测试套件。
3. **无签名真机构建（对齐 SideStore IPA）**：
   ```sh
   xcodebuild build \
     -project "scrcpy-app/Scrcpy Remote.xcodeproj" \
     -scheme "Scrcpy Remote" \
     -configuration Release \
     -sdk iphoneos \
     -destination "generic/platform=iOS" \
     CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM=""
   ```
   > 如需使用个人 Apple ID 在真机签名调试，请在 Xcode 中临时选择个人 Signing Team，**切勿将个人 `<YOUR_TEAM_ID>`、真机 `<DEVICE_UDID>` 或重签配置提交回公开仓库**。

### 3.3 多语言本地化与 `v4-B` 图标工具
- **本地化（iOS）**：`scrcpy-app/Scrcpy Remote/{en,zh-Hans}.lproj/Localizable.strings` 必须保持 **UTF-16 Big-Endian（带 BOM `FE FF`）**，且双语 key 数量与名称完全一致（严禁用默认 UTF-8 覆盖保存）。
- **本地化（Android）**：默认英文在 `android-cam/app/src/main/res/values/strings.xml`，简体中文同步维护 `values-zh/strings.xml` 与 `values-zh-rCN/strings.xml`。
- **双端图标重生成**：修改 `assets/app-icon/` 下的单源 SVG 或更换底色后运行：
  ```sh
  python3 scripts/generate_app_icons.py --bg-color '#14161B'
  ```

---

## 4. Pull Request 检查清单

发起 PR 前，请逐项确认：

- [ ] **文档一致性自检通过**：已运行 `python3 scripts/check_docs.py` 且全部 6 项检查绿灯退出 `0`。
- [ ] **已按联动表同步文档**：若改动了协议字段、CI 断言、伴生组件/包名、或新增重要工程约束，已同步更新 [AGENTS.md](AGENTS.md) 及对应 `docs/*.md`。
- [ ] **严格脱敏**：diff 中不包含个人 Apple Team ID、真机 UDID、私有内网/Tailscale IP、本机绝对路径或任何密钥/keystore。
- [ ] **不触碰红线**：未修改 CI 强断言的 `CFBundleIdentifier` / `CFBundleDisplayName`，未重命名 Android `namespace` 或导出组件类名，未在 Android Tab 1 冷启动引入 `su` 探测，未向 Xcode 同步目录遗留临时文件。
- [ ] **测试通过**：Android 改动通过 `./gradlew testDebugUnitTest lintVitalRelease`；iOS 改动在 Xcode 16.4+ 无编译警告回归并通过对应单元测试。
- [ ] **Commit 规范**：推荐使用 Conventional Commits 前缀，如 `feat(ios): ...`、`fix(android): ...`、`docs: ...`、`ci(ios): ...`。
