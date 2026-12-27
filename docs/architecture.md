# 全局系统架构与模块地图（`scrcpy-link`）

本文档提供 `scrcpy-link` 的端到端系统架构总览、8 大逻辑子系统模块地图、4 条核心跨端数据流，以及 Android 伴生端三代包名兼容策略。

---

## 1. 全局系统架构图

```mermaid
flowchart LR
    subgraph iOS["iOS / iPadOS 客户端 (scrcpy-app)"]
        UI["SwiftUI + Liquid Glass UI\n(MainContent / Sessions / AppLauncher)"]
        EP["连接与端点解析\n(DeviceEndpointResolver / TailscaleManager)"]
        ADB["ADB 传输层\n(ADBClient + libadb-full.a + mDNS/QR)"]
        MainMirror["主屏投屏与音频\n(libscrcpy.a + SDL3 3.4.8 + FFmpeg 8.1.1)"]
        NativeMW["原生多窗口虚拟屏引擎\n(VirtualDisplayEngine / NativeVirtualApp*\n/ DeviceUnlockMiniWindow)"]
        CompClient["伴生通道客户端\n(AndroidCompanionBridge / HubClient)"]
        CamSender["远程相机推流 & 震动还原\n(RemoteCameraStreamer / ControlClient\n/ RemoteHapticPlayer)"]
    end

    subgraph Android["Android 设备"]
        ADBD["adbd 无线调试\n(Wi-Fi / Tailscale)"]
        Srv1["scrcpy-server\n(传统主屏投屏)"]
        Srv2["scrcpy-server-v52.jar\n(原生多窗口虚拟屏 + 解锁小窗)"]
        Helper["scrcpy-app-helper.jar\n(免安装 app_process 兜底)"]

        subgraph CompanionApp["Scrcpy Link 伴生 (com.fengkaobanli.scrcpylink v1.2.0)"]
            Tab1["Tab 1 · 基础伴生 (100% 免 Root)\nCompanionService + NotificationListener\nlocalabstract:scrcpy_companion (v3)"]
            Tab2["Tab 2 · Root 增强 (按需探测)\nRemoteCamServer (TCP 19527)\nSCAM v1 + SCMC v1"]
            ReCam["System ReCam (Root)\n127.0.0.1:27183 + cameraserver + Haptic"]
            LSP["LSPosed 模块\n127.0.0.1:19528 + Camera1/2 Hook"]
        end
    end

    UI --> EP --> ADB
    ADB <-->|"ADB TLS / TCP"| ADBD
    MainMirror <-->|"推送运行"| Srv1
    NativeMW <-->|"原生 Swift 协议"| Srv2
    NativeMW -.->|"未装伴生兜底"| Helper
    CompClient <-->|"ADB localabstract:scrcpy_companion"| Tab1
    CamSender <-->|"TCP 19527 (SCAM 视频 + SCMC 控制/震动)"| Tab2
    Tab2 --> ReCam
    Tab2 --> LSP
```

---

## 2. 仓库顶层目录与职责划分

| 顶层目录 | 角色 | 核心资产与统计 |
| --- | --- | --- |
| `scrcpy-app/` | iOS / iPadOS Xcode 工程 | 主 App（`Scrcpy Remote/` 61 Swift + 27 ObjC + 6 `.strings`）、`ADBClient/`（含 4 个内嵌 Android 二进制）、`ScrcpyLiveActivityWidget/`、`Scrcpy Remote Tests/`（9 套单测）、`VNCClient/`、`Scrcpy SDL/`、`AndroidAppHelper/`、`AndroidCompanion/`、`LatencyTest/` |
| `android-cam/` | Android 二合一伴生端（Gradle/JDK 17） | `app/src/main/`（29 Kotlin + 6 Java + 42 XML + ReCam 二进制 + `xposed_init`）、`app/src/test/`（12 套 JUnit 4 单测） |
| `porting/` | iOS 原生静态库移植与编译脚本 | `src/`（15 个 C/C++ hijack 源）、`include/`、`scripts/`（6 个交叉编译脚本）、`cmake/`、`server/`（`Controller.java` patch）、`libtsnet/`（Go Tailscale c-archive） |
| `assets/app-icon/` | 双端图标单一事实源 | `v4-B` 分层 SVG 源文件（`full`、`foreground`、`monochrome`、`tinted`） |
| `scripts/` | 构建、图标与工程校验脚本 | `ci-build-porting-libs.sh`、`generate_app_icons.py`、`check_docs.py`（以及上游遗留打包脚本） |
| `.github/workflows/` | GitHub Actions CI/CD | `build-ios-ipa.yml`（SideStore 无签名 IPA + 滚动预发布同步）、`build-android-apk.yml`（单测/Lint/双 APK） |
| `docs/` | 架构、双端开发手册与协议规范 | `architecture.md`、`ios-guide.md`、`android-guide.md`、`companion-protocol.md`、`remote-camera-protocol.md`、`archive/` |
| `scrcpy/` & `external/` | 上游第三方子模块 | `Genymobile/scrcpy`、`adb-mobile`、`OpenSSL-for-iPhone`、`libvncserver`、`ios-cmake` |

---

## 3. 8 大逻辑子系统地图

| # | 子系统 | 关键代码分布 | 核心职责 |
| :-: | --- | --- | --- |
| **1** | **连接管理、设备识别与多 IP 解析** | `scrcpy-app/Scrcpy Remote/{SessionManager,SessionConnectionManager,SessionNetworking,DeviceEndpointResolver,DeviceIdentityResolver,DeviceIdentityProbeService,TailscaleManager,AppSchemeManagerV2,BackgroundKeepAliveManager}.swift`、`porting/libtsnet/` | 同设备多端点合并（Wi-Fi + Tailscale）、同 IP 轮换端口自动折叠、并发 TCP 探活优选、厂商与营销机型名映射、URL Scheme（`scrcpy2://`、`scrcpy2cam://`）、后台保活 |
| **2** | **ADB 传输层、扫码配对与 mDNS 发现** | `scrcpy-app/ADBClient/{ADBClient.*,ADBDaemonRecovery.mm,ScrcpyADBClient.*,ScrcpyCoreBridge.*,ScrcpyRuntime.*}`、`ADBDiscoveryService.swift`、`ADBWirelessPairing.swift`、`ADBQRPairingView.swift`、`NearbyADBDevicesSheet.swift`、`ADBMediaEncoderProbeService.swift` | 封装 `libadb-full.a`、进 `commandLock` 前无锁 TCP 预探活防 75s 饥饿、AOSP `AdbQrCode.java` 扫码配对与 6 位码配对、Bonjour/mDNS（`_adb-tls-pairing._tcp` / `_adb-tls-connect._tcp`）自动发现 |
| **3** | **主屏投屏、SDL3 音频与移植层** | `porting/src/*`、`porting/server/*`、`scrcpy-app/Scrcpy SDL/*`、`SDLUIKitDelegate+Extend.*`、`SDL_uikitviewcontroller+Extend.*`、`ScrcpyMenuView*`、`ScrcpyInputMaskView.*`、`ScrcpyActions*`、`ScrcpyMainStreamTelemetryBridge.swift`、`scrcpy-app/VNCClient/*` | `libscrcpy.a` hijack 移植层、SDL3 3.4.8 静态库（含背景混音 `SCRCPY_IOS_AUDIO_MIX_MODE` 与 `CFRunLoopRunInMode_fix`）、FFmpeg 8.1.1 VideoToolbox 硬解、悬浮菜单/文件传输/动作宏与 VNC 支持 |
| **4** | **原生多窗口虚拟屏引擎与锁屏解锁** | `VirtualDisplayEngine.swift`、`NativeScrcpyProtocol.swift`、`NativeVirtualApp{Session,DisplayView,WindowView,AudioPlayer}.swift`、`MultiWindow{Preferences,SceneCoordinator,SettingsView}.swift`、`DeviceUnlockMiniWindow.swift`、`DesktopModeGuideSheet.swift`、`RemoteAppLauncher.swift`、`DeviceAppLauncherView.swift`、`AndroidAppHelperBridge.swift`、`AndroidAPKIconExtractor.swift`、`ADBClient/scrcpy-server-v52` | 纯 Swift 多窗口并行虚拟屏（独立于 SDL3，驱动 `scrcpy-server-v52`）、iPadOS Stage Manager 多 Scene 拖拽、首开视口自适应分辨率/DPI、设备级共享低延迟音频、锁屏 3s fail-open 探测与 `.overFullScreen` 非拖拽解锁小窗、Android 17+ 桌面模式顾问 |
| **5** | **伴生端协议 v3 与三代兼容（双端）** | **iOS**：`AndroidCompanionBridge.swift`、`AndroidCompanionHubClient.swift`、`DeviceControlCenterBar.swift`；**Android**：`android-cam/.../com/scrcpy/remote/companion/*`、`companion/CompanionBridge.kt`、`device/*`、`ui/TabAndRootProbePolicy.kt` | 基于 ADB `localabstract:scrcpy_companion` 抽象套接字（零局域网端口暴露）提供应用列表、高清图标、实时电池/状态/音量遥测、跨品牌通知同步与媒体播放控制；Android Tab 1 默认免 Root 零探测 |
| **6** | **远程相机 `SCAM/SCMC` 与震动同步（双端）** | **iOS**：`RemoteCamera{Protocol,Streamer,ControlClient,OverlayController}.swift`、`RemoteHapticPlayer.swift`；**Android**：`android-cam/.../stream/*`、`hook/*`、`assets/recam/` | TCP `19527` 复用 `SCAM v1` 视频帧（HEVC/H.264 All-Intra、RAW NV12、JPEG）与 `SCMC v1` 双向控制（`EVT_CAMERA_STATE 0x10` 自动跟随 + `EVT_HAPTIC 0x11` CoreHaptics 震动同步）；支持 System ReCam（Root 全局）与 LSPosed（应用作用域）双引擎 |
| **7** | **UI、Liquid Glass、本地化与辅助能力** | `Scrcpy_RemoteApp.swift`、`MainContentView.swift`、`SessionsView.swift`、`SessionCreateView.swift`、`SettingsView.swift`、`ActionsView.swift`、`ActionCreation*.swift`、`LiquidGlassDesignSystem.swift`、`IPadLayoutMetrics.swift`、`ManufacturerLogoView.swift`、`HardwareKeyControl.swift`、`RemoteScreenshotController.swift`、`DebugHarnessServer.swift`、`ScrcpyLiveActivityManager.swift`、`ScrcpyLiveActivityWidget/`、`*.lproj/*.strings` | Liquid Glass 视觉体系与 Xcode 16.4 兼容守卫、离线厂商 SVG 识别、三大金刚键、一键截图存相册、Live Activity（注：SideStore IPA 剥离）、UTF-16 BE 双语本地化 |
| **8** | **依赖编译、图标流水线与 CI** | `scripts/ci-build-porting-libs.sh`、`scripts/generate_app_icons.py`、`scripts/check_docs.py`、`assets/app-icon/*`、`.github/workflows/*` | 7 大原生静态库增量缓存编译、单源 SVG 批量生成 iOS 18–27 + Android 8–17 `v4-B` 图标、文档/协议/编码一致性校验、GitHub Actions 自动化发布 |

---

## 4. 四条核心跨端数据流

1. **主屏投屏数据流（SDL3 / `libscrcpy`）**
   - `SessionConnectionManager` 经 `DeviceEndpointResolver` 并发探活选出最优 `<IP>:<Port>` → `ADBClient` 推送 `ADBClient/scrcpy-server` → `porting/src/*` 拦截 `libscrcpy` 生命周期与渲染，经 FFmpeg 8.1.1 VideoToolbox 硬解并由 SDL3 3.4.8 Metal 呈现与混音播放。
2. **原生多窗口虚拟屏与解锁数据流（纯 Swift / `scrcpy-server-v52`）**
   - 启动应用前：`DeviceUnlockMiniWindow` 通过无锁 `ADBPOSIXSocket` 进行 3s fail-open 锁屏检测；若已锁屏则以 `.overFullScreen` 非拖拽小窗镜像主屏辅助解锁（含 `FLAG_SECURE` 盲输兜底），解锁后自动关闭并续开目标应用。
   - 虚拟屏会话：`VirtualDisplayEngine` 按当前窗口视口尺寸计算点对点分辨率与 DPI → `NativeVirtualAppSession` 推送 `ADBClient/scrcpy-server-v52` 至 `/data/local/tmp/scrcpy-server-v52.jar` → 原生 Swift 协议解码视频至 `NativeVirtualAppDisplayView`，并复用设备级 `NativeVirtualAppAudioPlayer`（优先 `playback`，受限降级 `output`）。
3. **免 Root 伴生通道数据流（`localabstract:scrcpy_companion`, v3）**
   - 无需暴露局域网端口、无需 `adb reverse`：iOS `AndroidCompanionBridge` / `AndroidCompanionHubClient` 直接经 ADB 连接 Android 抽象命名空间套接字 `localabstract:scrcpy_companion`，通过短连接执行 `PING` / `LIST` / `ICONS` / `CMD <json>`，通过长连接 `SUBSCRIBE` 接收 JSON-Lines 实时流（`permissions` / `telemetry` / `notifications` / `media`）。详见 [docs/companion-protocol.md](companion-protocol.md)。
4. **远程相机与触觉震动数据流（TCP `19527` 协议复用）**
   - iOS `RemoteCameraStreamer` 发送 `SCAM v1`（magic `"SCAM"`）视频帧至 Android `RemoteCamServer`（默认 `0.0.0.0:19527`）；
   - iOS `RemoteCameraControlClient` 在同一端口发起 `SCMC v1`（magic `"SCMC"`）订阅连接，接收 `EVT_CAMERA_STATE (0x10)` 实现目标应用开闭相机自动跟随，并在 System ReCam 模式下接收 `EVT_HAPTIC (0x11)` 经 `RemoteHapticPlayer` 还原 CoreHaptics 触觉反馈。详见 [docs/remote-camera-protocol.md](remote-camera-protocol.md)。

---

## 5. Android 伴生端三代包名演进与兼容边界

为保证用户从早期版本平滑迁移且不出现双服务争抢 `localabstract:scrcpy_companion` 或 TCP `19527`，iOS 端在 `AndroidCompanionBridge.swift` 中实现了严格的三代优先级解析：

| 优先级 | 代际名称 | Android 包名 | 最低版本要求 | 导出 Service ComponentName | 状态 |
| :-: | --- | --- | --- | --- | --- |
| **1（主推）** | `Scrcpy Link 伴生` | `com.fengkaobanli.scrcpylink` | `v1.2.0+` (`versionCode >= 3`) | `com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService` | 当前正式版（双 Tab 免 Root 首页 + Root 增强页） |
| **2（兼容）** | 旧统一版 `Scrcpy Cam` | `com.fengkaobanli.scrcpycam` | `v1.1.0+` (`versionCode >= 2`) | `com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionService` | 向下兼容，装新包后提示冲突清理 |
| **3（兜底）** | 旧独立伴生 APK | `com.scrcpy.remote.companion` | `versionCode > 0` | `com.scrcpy.remote.companion/.CompanionService` | 已废弃（内嵌兜底资源 `ADBClient/scrcpy-companion-apk`） |

当检测到主包（第 1 顺位）已安装且设备仍残留第 2 或第 3 顺位旧包时，iOS 设置页会明确提示潜在套接字/端口冲突，并提供带二次确认的一键 `am force-stop` + `pm uninstall` 清理流程。
