# Android 伴生端开发手册（`Scrcpy Link 伴生 v1.2.1`）

本手册面向 `android-cam/` 子项目的开发、调试、测试与发布维护。

---

## 1. 应用身份与不可变更契约

`android-cam/app/build.gradle.kts` 与 `android-cam/app/src/main/AndroidManifest.xml` 中存在**刻意分离的包名与组件名设计**，任何重构都必须严格遵守：

| 标识项 | 当前值 | 约束说明 |
| --- | --- | --- |
| `applicationId` | `com.fengkaobanli.scrcpylink` | 安装包名（`v1.2.1` / `versionCode = 4`），iOS 端第 1 顺位识别目标 |
| `namespace` | `com.fengkaobanli.scrcpycam` | **禁止重命名**（保持 Kotlin 源码包、`R` 类与历史引用稳定） |
| Xposed 入口（`assets/xposed_init`） | `com.fengkaobanli.scrcpycam.hook.VirtualCamHookEntry` | **禁止重命名**（保持 LSPosed 模块加载与作用域兼容） |
| 伴生主服务（exported） | `com.scrcpy.remote.companion.CompanionService` | **禁止改包/改名**，完整组件名 `com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService` |
| 通知监听服务（exported） | `com.scrcpy.remote.companion.CompanionNotificationListener` | **禁止改包/改名**，供 `cmd notification allow_listener` 授权 |
| 启动跳板页（exported） | `com.scrcpy.remote.companion.CompanionLaunchActivity` | **禁止改包/改名**，无 extra 保持 ADB 唤醒 `CompanionService`；`remote_cam` 模式强制校验进程内一次性随机令牌，防止外部滥用触发 `su` |
| 虚拟相机前台服务（**non-exported**） | `com.fengkaobanli.scrcpycam.stream.RemoteCamForegroundService` | **必须保持 `android:exported="false"`**，仅允许同进程 UI 或 `CompanionService` 经 `CompanionRemoteCamController` 受控启停 |
| SDK / 工具链 | `minSdk 26`、`compileSdk 35`、`targetSdk 35`、`JDK 17` | `ViewBinding` + `BuildConfig` 启用；`release` 默认用 `debug` keystore 签名以便开源/Root 设备直装 |

---

## 2. 双 Tab 架构与 Tab 1 零 `su` 探测铁律

`MainActivity.kt` 采用 Material 3 + ViewBinding + 底部双 Tab（`res/menu/menu_bottom_nav.xml`），由纯状态机 `ui/TabAndRootProbePolicy.kt` 严格管控 Root 探测时机：

### Tab 1 · 基础伴生（`MainTab.COMPANION`，默认落地页，100% 免 Root）
- **铁律**：冷启动（`onColdStart()`）、切回 Tab 1、在 Tab 1 触发 `onResume()` 或点击顶部刷新，**绝不执行 `su` 或 ReCam 探测**，保证非 Root 用户零 Root 弹窗打扰。
- **核心功能**：
  1. 伴生服务一键启停主卡（Android 13+ 自动校验 `POST_NOTIFICATIONS`，实时展示 iOS 客户端/订阅连接数）；
  2. 4 项免 Root 环境自检：前台通知权限、通知使用权（`CompanionNotificationListener`）、电池优化白名单、只读无线调试/ADB 状态（`device/AdbDebugStatusReader.kt` 读取 `Settings.Global` `adb_enabled` & `adb_wifi_enabled`）；
  3. 设备概览与一键复制诊断报告（`device/DeviceIdentityResolver.kt` + `DeviceCardPresentation.kt`）。

### Tab 2 · Root 增强（`MainTab.ROOT_ENHANCE`，严格按需探测）
- 仅在以下 3 种时机触发 Root (`su`) / ReCam 探测：
  1. 首次切入 Tab 2（且未探测过、当前无虚拟相机在运行）；
  2. 在 Tab 2 内点击「检测环境」或工具栏刷新；
  3. 停留在 Tab 2 时触发 `Activity.onResume`。
- 缺少 Root / LSPosed 时仅展示温和状态卡，不弹出恐吓式错误横幅。

---

## 3. 源码包分层地图（`android-cam/app/src/main/`）

| 包路径 / 目录 | 职责与核心文件 |
| --- | --- |
| `java/com/scrcpy/remote/companion/` | 伴生服务 v3 纯 Java 实现：`CompanionService.java`（`localabstract:scrcpy_companion` 套接字服务 + Android 15 `dataSync` `onTimeout` 优雅退出）、`CompanionNotificationListener.java`（通知与 MediaSession 监控 + 三代自我通知防循环）、`CompanionTelemetryCollector.java`（电量/状态/音量 JSON）、`CompanionAppScanner.java`（应用与分身扫描）、`CompanionIconEngine.java`（多用户高清图标渲染）、`CompanionLaunchActivity.java` |
| `java/com/fengkaobanli/scrcpycam/` | `MainActivity.kt`（双 Tab 交互与生命周期）、`ScrcpyCamApp.kt`（Application 入口） |
| `.../companion/` | `CompanionBridge.kt`（Kotlin 桥接层）、`CompanionRemoteCamController.kt`（`CMD` 远程相机受控启停/只读状态与进程内一次性跳板令牌鉴权，只读路径零 `su`） |
| `.../device/` | `AdbDebugStatusReader.kt`、`DeviceIdentityResolver.kt`、`DeviceCardPresentation.kt` |
| `.../ui/` | `TabAndRootProbePolicy.kt`（零 `su` 策略状态机）、`VirtualCamUiPolicy.kt`（引擎自适应 UI 策略） |
| `.../stream/` | `RemoteCamForegroundService.kt`（前台服务，协调双引擎）、`RemoteCamServer.kt`（TCP `19527` 复用 `SCAM` + `SCMC`）、`ScamProtocol.kt`、`ScmcHapticProtocol.kt`、`RecamEngineManager.kt`、`RecamTcpBridge.kt`、`H264Decoder.kt`、`YuvConverter.kt`、`FrameStore.kt`、`LoopbackRelayServer.kt`、`LoopbackRelayClient.kt`、`LoopbackRelayProtocol.kt`、`ServicePowerPolicy.kt`、`ServiceStateBus.kt`、`NetworkUtils.kt` |
| `.../hook/` | LSPosed Hook：`VirtualCamHookEntry.kt`、`Camera1Hook.kt`、`Camera2Hook.kt`、`RemoteFrameProvider.kt`、`ModuleStatus.kt`、`HookLogger.kt` |
| `assets/recam/` | System ReCam `arm64-v8a` 原生二进制（`recam`、`librecam.so`）及 `LICENSE` / `NOTICE` |

---

## 4. System ReCam vs LSPosed 双引擎差异

| 维度 | System ReCam（Root 全局模式） | LSPosed 模块模式 |
| --- | --- | --- |
| **生效范围** | 全局注入 `cameraserver`（兼容 SELinux Enforcing），无需在 LSPosed 逐一勾选目标 App | 需在 LSPosed 启用模块并勾选本应用 + 目标 App（如微信/支付宝） |
| **内部转发通道** | `RecamTcpBridge` 将 SCAM H.264/HEVC 桥接至 `127.0.0.1:27183` | `LoopbackRelayServer` 监听 `127.0.0.1:19528` 向 Hook 进程喂帧与旁路状态 |
| **本地预览框** | 无本地解码帧时由 `VirtualCamUiPolicy` 自动折叠 216dp 空白预览框 | 支持本地实时画面预览 |
| **震动同步（`EVT_HAPTIC 0x11`）** | **支持**：`RecamEngineManager` 通过 `--haptic-sync` 与控制文件热切换震动采集并经 SCMC 推送至 iPhone | **不支持**：UI 自动置灰禁用震动开关并提示仅 System ReCam 模式可用 |
| **空闲旁路** | 断开或空闲时毫秒级恢复物理摄像头 | 同上，空闲或关闭时透明旁路至物理摄像头 |

---

## 5. 图标、深色 SplashScreen 与多语言规范

- **自适应与主题图标（Android 8–17）**：
  - `res/mipmap-anydpi-v26/ic_launcher{,_round}.xml` 组合 `@color/ic_launcher_background`、`drawable/ic_launcher_foreground.xml`（108dp 矢量，61.6dp 安全区几何 + 青绿渐变）与 `drawable/ic_launcher_monochrome.xml`（Material You 单色主题层）；
  - `mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/` 提供传统方形与圆形 PNG 兜底；
  - 统一由根目录 `python3 scripts/generate_app_icons.py --bg-color '#14161B'` 生成。
- **状态栏通知小图标**：`res/drawable/ic_stat_scrcpy_link.xml`（24dp 纯白透明矢量），同时用于 `CompanionService` 与 `RemoteCamForegroundService` 通知栏。
- **Android 12+ 深色启动屏**：`res/values-v31/themes.xml` 配置深色 SplashScreen 背景与居中图标，避免冷启动白屏闪烁。
- **双语资源**：默认英文位于 `res/values/strings.xml`，简体中文同步维护 `res/values-zh/strings.xml` 与 `res/values-zh-rCN/strings.xml`。

---

## 6. 单元测试清单、构建与 `aapt2` 产物校验

### 6.1 全部 13 个单元测试套件（`android-cam/app/src/test/`）
1. `companion/CompanionUnifiedContractTest.kt`（三代包名、Action、组件名、`versionCode=4`、`RemoteCamForegroundService` 非导出与自我通知过滤契约）
2. `companion/CompanionRemoteCamAndTelemetryTest.kt`（`start_remote_cam` / `stop_remote_cam` / `remote_cam_status` 分发、FGS 限制跳板兜底、一次性令牌防重放/防伪造、`permissions` 遥测新增字段与零 `su` 只读保证）
3. `companion/CompanionInternalHelpersTest.java`（协议 `PONG`/选项解析/活跃连接计数/工具方法）
4. `device/AdbDebugStatusReaderTest.kt`（只读 ADB/无线调试状态读取）
5. `device/DeviceCardPresentationTest.kt`（设备卡片信息展示）
6. `device/DeviceIdentityResolverTest.kt`（机型与品牌映射）
7. `stream/ScamProtocolTest.kt`（`SCAM v1` 帧头、16 MiB 上限、RAW NV12 尺寸校验与分包读取）
8. `stream/ScmcHapticProtocolTest.kt`（`SCMC v1` `EVT_HAPTIC 0x11` 20 字节编解码）
9. `stream/RecamBridgeAndFilterTest.kt`（ReCam 桥接与镜头过滤逻辑）
10. `stream/LoopbackRelayTest.kt`（LSPosed 回环中继协议）
11. `stream/ServicePowerPolicyTest.kt`（WakeLock / WifiLock 策略）
12. `stream/YuvConverterTest.kt`（NV12 / YUV 格式转换）
13. `ui/TabAndEngineUiPolicyTest.kt`（Tab 1 零 `su` 状态机与引擎自适应 UI 策略）

### 6.2 本地构建与 APK 元数据核验命令
```sh
cd android-cam
./gradlew testDebugUnitTest lintVitalRelease assembleDebug assembleRelease

# 可选：使用 Android SDK 中的 aapt2 验证产物包名、版本号与导出组件
$ANDROID_HOME/build-tools/35.0.0/aapt2 dump badging app/build/outputs/apk/release/app-release.apk | head -n 20
$ANDROID_HOME/build-tools/35.0.0/aapt2 dump xmltree app/build/outputs/apk/release/app-release.apk --file AndroidManifest.xml | grep -E "CompanionService|CompanionNotificationListener|CompanionLaunchActivity"
```

CI 工作流（`.github/workflows/build-android-apk.yml`）会在 `ubuntu-latest` + Temurin JDK 17 上运行完整单测、Lint 与双包构建，并输出 `dist/scrcpy-link-companion-debug.apk` 与 `dist/scrcpy-link-companion-release.apk`。
