# scrcpy-link · AI 工程索引与开发规范

> 公开仓 `fengkaobanli/scrcpy-link`（MIT）。**严禁**在本仓文档/脚本中写入真机 UDID、个人 Apple Team ID、本机绝对路径、私有 IP/Tailnet、代理端口或任何密钥；所有示例均用 `<YOUR_TEAM_ID>`、`<DEVICE_UDID>`、`<ANDROID_LAN_IP>`、`100.x.y.z`、`$REPO_ROOT`。

## 1. 项目快照

- **产品定位**：零电脑、90% 免 Root 的跨生态直连工具（iOS/iPadOS 原生多窗口虚拟屏 + Android 二合一伴生端 + 可选 Root/LSPosed 虚拟相机与震动同步）。
- **iOS / iPadOS（`scrcpy-app/`）**：Swift 5/6 + Objective-C/C++，Xcode 16.4+（`objectVersion = 77`），静态链接 `libscrcpy.a` / `libSDL3.a` (3.4.8) / `FFmpeg` (8.1.1) / `libadb-full.a` / `libtsnet-forwarder.a`。
  - Bundle ID：`com.mobile.scrcpy-ios.remotecam`，Display Name：`Scrcpy Remote Cam`，URL Scheme：`scrcpy2://`、`scrcpy2cam://`。
- **Android 伴生端（`android-cam/`）**：Kotlin + Java，JDK 17，AGP/Gradle，`minSdk 26` / `targetSdk 35`，ViewBinding + Material 3。
  - `applicationId`：`com.fengkaobanli.scrcpylink`（`v1.2.1` / `versionCode 4`）；`namespace`：`com.fengkaobanli.scrcpycam`（刻意保留）。
- **底层移植与脚本**：`porting/`（C/C++/Go/Java patch）、`scripts/`（CI 构建/图标/文档校验）、`assets/app-icon/`（`v4-B` 单源 SVG）、`.github/workflows/`。

## 2. 子系统路由表（10 秒直达目标文件）

| 子系统 | 深度文档 | 关键源码路径 |
| --- | --- | --- |
| 全局架构与数据流 | [docs/architecture.md](docs/architecture.md) | 跨端总览、8 大模块地图、唯一伴生包契约 |
| 连接管理与多 IP 解析 | [docs/ios-guide.md](docs/ios-guide.md#4-多-ip-与-tailscale-端点解析架构) | `scrcpy-app/Scrcpy Remote/{Session*,DeviceEndpointResolver,DeviceIdentity*,TailscaleManager}.swift` |
| ADB 传输、扫码配对与发现 | [docs/ios-guide.md](docs/ios-guide.md#3-adb-传输与锁竞争铁律) | `scrcpy-app/ADBClient/*`、`ADBDiscoveryService.swift`、`ADBWirelessPairing.swift`、`ADBQRPairingView.swift` |
| 主屏投屏、SDL3 音频与移植层 | [docs/ios-guide.md](docs/ios-guide.md#2-porting-原生静态库与-sdl3-补丁) | `porting/{src,include,scripts,server,libtsnet}/`、`scrcpy-app/{Scrcpy SDL,VNCClient}/`、`SDL*+Extend.*` |
| 原生多窗口引擎与解锁小窗 | [docs/ios-guide.md](docs/ios-guide.md#5-原生多窗口虚拟屏共享音频与解锁小窗) | `VirtualDisplayEngine.swift`、`Native*.swift`、`MultiWindow*.swift`、`DeviceUnlockMiniWindow.swift`、`DesktopModeGuideSheet.swift` |
| 伴生端协议 v3（双端） | [docs/companion-protocol.md](docs/companion-protocol.md) | iOS：`AndroidCompanion{Bridge,HubClient}.swift`；Android：`android-cam/.../com/scrcpy/remote/companion/*` |
| Android 伴生端与双引擎 | [docs/android-guide.md](docs/android-guide.md) | `android-cam/app/src/main/{java/com/fengkaobanli/scrcpycam,res}/`、`AndroidManifest.xml` |
| 远程相机 SCAM/SCMC 与震动 | [docs/remote-camera-protocol.md](docs/remote-camera-protocol.md) | iOS：`RemoteCamera*.swift`、`RemoteHapticPlayer.swift`；Android：`android-cam/.../{stream,hook}/*` |
| UI、本地化、Live Activity | [docs/ios-guide.md](docs/ios-guide.md#6-utf-16-be-本地化与-v4-b-图标规范) | `LiquidGlassDesignSystem.swift`、`*.lproj/*.strings`、`ScrcpyLiveActivityWidget/`、`scripts/generate_app_icons.py` |
| 构建、CI 与人类贡献指南 | [CONTRIBUTING.md](CONTRIBUTING.md) | `.github/workflows/{build-ios-ipa,build-android-apk}.yml`、`scripts/ci-build-porting-libs.sh`、`scripts/check_docs.py` |

## 3. 11 条不可逾越的工程 / CI 铁律（Gotchas）

1. **iOS `Info.plist` CI 硬断言**：`.github/workflows/build-ios-ipa.yml` 强校验 `CFBundleIdentifier == com.mobile.scrcpy-ios.remotecam` 且 `CFBundleDisplayName == Scrcpy Remote Cam`；**严禁擅改**。
2. **Xcode 16 同步目录（`PBXFileSystemSynchronizedRootGroup`）**：7 个目录（含 `Scrcpy Remote`、`Scrcpy Remote Tests`、`ADBClient`、`Scrcpy SDL`、`VNCClient`、`ScrcpyLiveActivityWidget`、`LatencyTest`）自动同步进工程。**新增源码勿手改 `project.pbxproj`**；**严禁**放临时草稿/脚本进这些目录。
3. **iOS `Localizable.strings` 必须为 UTF-16 BE**：`scrcpy-app/Scrcpy Remote/{en,zh-Hans,ja,ko}.lproj/*.strings` 均为 **UTF-16 BE（BOM `FE FF`）**，且 `en` 与 `zh-Hans` 键集必须 **0 差异**（`python3 scripts/check_docs.py` 自动验证）。
4. **Swift 6.1 / Xcode 16.4 CI 兼容守卫**：CI 运行在 `macos-15`（Xcode 16.4 / Swift 6.1）。涉及 iOS 26 / Swift 6.2+ 新 API（如 Liquid Glass）必须用 `#if compiler(>=6.2)`（Swift）或 `#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000`（ObjC）包裹。
5. **两套 `scrcpy-server` 职责分离**：`ADBClient/scrcpy-server` 服务传统 `libscrcpy`/SDL3 主投屏；`ADBClient/scrcpy-server-v52` 服务纯 Swift 原生多窗口引擎（推至 `/data/local/tmp/scrcpy-server-v52.jar`）。不可混用或误删。
6. **`porting/` 静态库与 CI 缓存键联动**：SDL3 3.4.8 必须静态构建并保留 3 处补丁（`UITouchTypeIndirectPointer`、Metal `mtlcmdbuffer commit`、`SCRCPY_IOS_AUDIO_MIX_MODE`）及 `-DCFRunLoopRunInMode=CFRunLoopRunInMode_fix`；修改 `porting/` 补丁或依赖后，**必须更新 `build-ios-ipa.yml` 缓存键后缀**（当前 `adbfix4-telemetry-complete`）。
7. **ADB 无锁预探活与 3s fail-open**：进入 `ADBClient.commandLock` 前必须通过无锁 `preProbeTCPReachableForTarget:` 快速剔除不可达目标，防止 75s 锁饥饿；锁屏探测必须走无锁 POSIX socket 且保持 3s 硬超时 fail-open（防 HyperOS 卡死）。
8. **iPadOS 解锁小窗禁改回 `.sheet`**：必须保持 `.overFullScreen` 非拖拽容器 + `NativeVirtualAppDisplayUIView` 屏蔽祖先 `UIPanGestureRecognizer` 竞争，避免 iPadOS form-sheet 劫持手势导致小窗被拖走。
9. **SideStore IPA 剥离与 CI 测试盲区**：CI 打包 IPA 会剥离 `PlugIns/`（`ScrcpyLiveActivityWidgetExtension.appex`）；且 `build-ios-ipa.yml` 仅自动运行 `-only-testing:"Scrcpy Remote Tests/RemoteCameraProtocolTests"`，**其余 8 个测试套件需在本地主动补跑**；`main` 推送仅上传 Actions Artifact，绝不自动覆盖或复活任何 GitHub Release。
10. **Android `applicationId` 与 `namespace`/组件类名刻意分离**：`applicationId = com.fengkaobanli.scrcpylink`，但 `namespace = com.fengkaobanli.scrcpycam`、Xposed 入口 `com.fengkaobanli.scrcpycam.hook.VirtualCamHookEntry`、导出组件 `com.scrcpy.remote.companion.{CompanionService,CompanionNotificationListener,CompanionLaunchActivity}` **严禁重命名**，否则破坏 LSPosed 与 iOS 显式启动契约。
11. **Android Tab 1 冷启动零 `su` + iOS 唯一伴生包契约**：冷启动落 Tab 1（基础伴生）期间严禁执行 `su` / ReCam 探测（`TabAndRootProbePolicy`）；iOS 端仅认唯一运行包 `com.fengkaobanli.scrcpylink`（v1.2.1 / `versionCode >= 4` 支持远程启停 TCP 19527），对旧包 `com.fengkaobanli.scrcpycam` 与 `com.scrcpy.remote.companion` 仅提供残留检测与二次确认卸载，不再保留运行降级或内嵌旧 APK。

## 4. 常用构建与验证命令（已脱敏）

```sh
# 文档、链接、UTF-16 BE 本地化与协议常量一致性自检（提交前必跑）
python3 scripts/check_docs.py

# Android 伴生端：单测 + Lint + Debug/Release APK（需 JDK 17）
cd android-cam && ./gradlew testDebugUnitTest lintVitalRelease assembleDebug assembleRelease

# iOS 单元测试（Simulator 无签名；建议全量跑全部 9 个测试套件）
xcodebuild test -project "scrcpy-app/Scrcpy Remote.xcodeproj" -scheme "Scrcpy Remote" \
  -configuration Debug -destination "platform=iOS Simulator,id=<SIMULATOR_UDID>" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM=""

# iOS 真机无签名构建（与 SideStore CI 对齐）
xcodebuild build -project "scrcpy-app/Scrcpy Remote.xcodeproj" -scheme "Scrcpy Remote" \
  -configuration Release -sdk iphoneos -destination "generic/platform=iOS" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM=""

# 重生成双端 v4-B 分层自适应图标（默认底色 #14161B）
python3 scripts/generate_app_icons.py --bg-color '#14161B'
```

## 5. 代码变更 → 文档同步联动表（强制约定）

| 触发代码/配置变更 | 必须同步更新的文档 | 必跑校验 |
| --- | --- | --- |
| 新增/重组子系统、变更伴生包契约或清理策略 | `AGENTS.md` 路由表 + `docs/architecture.md` | `python3 scripts/check_docs.py` |
| 修改 `localabstract:scrcpy_companion` 命令/字段/Action/组件名 | `docs/companion-protocol.md` + `android-cam/README.md` | `python3 scripts/check_docs.py` |
| 修改 `SCAM v1` / `SCMC v1` 帧头、codec、`EVT_HAPTIC` 或端口 | `docs/remote-camera-protocol.md` | `python3 scripts/check_docs.py` |
| 修改 `porting/` 补丁、SDL3/FFmpeg/ADB 依赖、CI 缓存键或断言 | `AGENTS.md` 铁律 + `docs/ios-guide.md` | `python3 scripts/check_docs.py` |
| 修改 Android 双 Tab / Root 探测策略 / ReCam / Gradle 标识 | `AGENTS.md` 铁律 + `docs/android-guide.md` + `android-cam/README.md` | `python3 scripts/check_docs.py` |
| 增删 iOS `Localizable.strings` 键或调整 `v4-B` 图标流程 | `docs/ios-guide.md`（若流程变化） | `python3 scripts/check_docs.py` |

> 历史参考：上游 `scrcpy v3.3.4 → v4.0` 与 SDL3 迁移记录已归档至 [docs/archive/upgrade-v4.md](docs/archive/upgrade-v4.md)。本机私有环境配置（如有）请放在仓外或 gitignored 的 `AGENTS.local.md` 中，**切勿提交**。
