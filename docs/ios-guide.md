# iOS / iPadOS 开发与排坑手册

本手册面向在 `scrcpy-app/` 与 `porting/` 中进行开发、调试、测试和 CI 维护的工程师与 AI 代理。

---

## 1. Xcode 工程结构与硬性约束

### 1.1 `Info.plist` 元数据受 CI 硬断言锁死
- `.github/workflows/build-ios-ipa.yml` 在打包 SideStore IPA 时会用 `PlistBuddy` 强断言：
  - `CFBundleIdentifier == "com.mobile.scrcpy-ios.remotecam"`
  - `CFBundleDisplayName == "Scrcpy Remote Cam"`
- 保留该标识是为了让 `scrcpy-link` 的 SideStore 包与原版 `scrcpy-mobile` 在同一台设备上和平并存（URL Scheme 同时声明 `scrcpy2://` 与 `scrcpy2cam://`）。**任何非发布计划内的改名都会直接导致 iOS CI 失败。**

### 1.2 Xcode 16 同步目录机制（`objectVersion = 77`）
`scrcpy-app/Scrcpy Remote.xcodeproj/project.pbxproj` 使用 `PBXFileSystemSynchronizedRootGroup` 管理以下 7 个目录：
- `Scrcpy Remote`、`Scrcpy Remote Tests`、`ADBClient`、`Scrcpy SDL`、`VNCClient`、`ScrcpyLiveActivityWidget`、`LatencyTest`

**规则**：
- 在上述目录内新增 `.swift` / `.m` / `.h` / `.mm` 文件会被 Xcode 自动纳入编译，**无需手动编辑 `project.pbxproj`**；
- **严禁**把临时脚本、实验草稿、备份文件放进这 7 个同步目录，否则会被 Xcode 自动编进目标导致编译失败。

### 1.3 Swift 6.1 / Xcode 16.4 CI 兼容守卫
- GitHub Actions 运行在 `macos-15`（Xcode 16.4 / Swift 6.1），而工程内存在 `SWIFT_VERSION = 5.0` 与 `6.0` 混合配置（`IPHONEOS_DEPLOYMENT_TARGET` 含 `15.0` / `18.1` / `18.2`）。
- 凡涉及 iOS 26 SDK 或 Swift 6.2+ API（如新 Liquid Glass 修饰符、系统玻璃外观），**必须**添加编译期守卫（参考 `LiquidGlassDesignSystem.swift`、`HardwareKeyControl.swift`、`RemoteScreenshotController.swift`、`ScrcpyMenuView.m`）：
  - Swift：`#if compiler(>=6.2)`
  - Objective-C：`#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000`
- 公共协议/并发模型优先声明 `Sendable`，避免 Swift 6 target 报并发隔离错误。

---

## 2. `porting/` 原生静态库与 SDL3 补丁

`scrcpy-app` 依赖 `porting/libs/{iphoneos,iphonesimulator}/arm64/` 下的 7 组静态库（由 `scripts/ci-build-porting-libs.sh` 统一交叉编译）：

1. **OpenSSL**：`libssl.a`、`libcrypto.a`
2. **adb-mobile（`libadb-full.a`）**：
   - 依赖 `CMAKE_POLICY_VERSION_MINIMUM=3.5`（兼容 CMake 4.x）；
   - 必须使用 host `protobuf v28.3` + `abseil 20240722.0`，且确保 host `absl/base/options.h` 与子模块内文件**字节一致**（防 C++17 `std::string_view` 下 `ParseFromString` 链接符号错配）。
3. **SDL3（`libSDL3.a`，`release-3.4.8`）**：
   - **必须构建为静态库**（不能使用官方 `.xcframework`），因为 `SDLUIKitDelegate+Extend.m` 与 `SDL_uikitviewcontroller+Extend.m` 通过 ObjC Category 挂接 SDL 内部实现；
   - 编译参数必须携带 `-DCFRunLoopRunInMode=CFRunLoopRunInMode_fix`（实现位于 `scrcpy-app/VNCClient/ScrcpyCommonRuntime.m`）；
   - 必须完整保留 3 处源码补丁：
     1. `SDL_uikitview.m`：禁用 `UITouchTypeIndirectPointer` 间接指针识别器路径；
     2. `SDL_render_metal.m`：`METAL_DestroyRenderer` 销毁前提交悬空的 `mtlcmdbuffer`；
     3. `SDL_coreaudio.m`：引入 `SCRCPY_IOS_AUDIO_MIX_MODE`（默认 `"mix"`，可选 `"duck"` / `"solo"`），实现投屏音频与 iOS 后台音乐混音共存。
4. **FFmpeg（`n8.1.1`）**：`libav*.a` / `libsw*.a`，保留 `h264_slice.c` colorspace VideoToolbox 补丁。
5. **libvncclient（`libvncclient.a`）**：显式关闭 host `gcrypt` / `jpeg` / `lzo` 自动探测（仅用 OpenSSL + 内置 miniLZO）。
6. **libtsnet-forwarder（`libtsnet-forwarder.a`）**：`porting/libtsnet/` Go `c-archive`，提供内嵌 Tailscale 转发能力。
7. **libscrcpy（`libscrcpy.a`）**：由 `porting/src/*` hijack 上游 `scrcpy v4.0` 源码生成；上游迁移细节归档在 [archive/upgrade-v4.md](archive/upgrade-v4.md)。

> **CI 缓存联动红线**：一旦修改了 `porting/` 静态库补丁、依赖版本或 `scripts/ci-build-porting-libs.sh`，**必须同步递增 `.github/workflows/build-ios-ipa.yml` 中的缓存 key 后缀**（当前为 `adbfix4-telemetry-complete`），否则 CI 会直接命中旧的 `.a` 缓存！

---

## 3. ADB 传输与锁竞争铁律

- **内嵌 Android 二进制职责区分（`scrcpy-app/ADBClient/`）**：
  - `scrcpy-server`（~715 KB）：供传统 `libscrcpy` / SDL3 主屏投屏推送运行；
  - `scrcpy-server-v52`（~717 KB）：供纯 Swift 原生多窗口虚拟屏引擎与解锁小窗推送至 `/data/local/tmp/scrcpy-server-v52.jar`；
  - `scrcpy-app-helper`（~20 KB DEX，源码 `scrcpy-app/AndroidAppHelper/`）：未装伴生端时通过 `adb shell app_process` 拉取应用列表与图标的免安装兜底。
  - 注：早期旧版内嵌独立伴生 APK `scrcpy-companion-apk` 与 `scrcpy-app/AndroidCompanion/` 已彻底移除，iOS 端唯一对接 `Scrcpy Link 伴生`（`com.fengkaobanli.scrcpylink`）。
- **防 75s `commandLock` 锁饥饿铁律**：
  - `ADBClient.m` 内部持有全局 `NSRecursiveLock *commandLock`。对任何非回环目标发起 `adb connect` 前，**必须先执行无锁 TCP 预探活** `+preProbeTCPReachableForTarget:`，将不可达/黑洞 IP 挡在 `commandLock` 之外。
- **HyperOS 锁屏探测 3s fail-open**：
  - `DeviceUnlockMiniWindow.swift` 的锁屏状态探测（`dumpsys window` / `dumpsys trust` / `dumpsys power`）必须走无锁 `ADBPOSIXSocket`，且硬超时为 3 秒 fail-open（超时返回 `.unknown` 并直接放行启动，避免 HyperOS 等 ROM 卡死整个应用启动流）。

---

## 4. 多 IP 与 Tailscale 端点解析架构

- 核心文件：`DeviceEndpointResolver.swift`、`SessionManager.swift`、`SessionConnectionManager.swift`、`ADBDiscoveryService.swift`、`DeviceIdentityResolver.swift`、`DeviceIdentityProbeService.swift`、`TailscaleManager.swift`。
- 设计原则：
  - **单卡多端点合并**：同一台 Android 设备的家庭 Wi-Fi、公司 Wi-Fi 与 Tailscale IP（`100.x.y.z`）合并至同一张设备卡片；
  - **同 IP 端口轮换折叠**：Android 无线调试重启更换端口后，mDNS 发现的新端口会自动覆盖/折叠同一 IP 下的旧端口条目，避免卡片列表膨胀；
  - **并发探活优选**：点击连接时并行探测所有候选端点并优先选用最快可达端点，全部超时时支持用户手动点选目标地址重试。

---

## 5. 原生多窗口虚拟屏、共享音频与解锁小窗

- **引擎文件**：`VirtualDisplayEngine.swift`、`NativeScrcpyProtocol.swift`、`NativeVirtualAppSession.swift`、`NativeVirtualAppDisplayView.swift`、`NativeVirtualAppWindowView.swift`、`MultiWindowSceneCoordinator.swift`、`MultiWindowPreferences.swift`、`DesktopModeGuideSheet.swift`、`AndroidInputFocusProbe.swift`、`VirtualAppDirectKeyboardProxy.swift`、`VirtualAppClipboardCoordinator.swift`。
- **首开视口与 DPI**：`VirtualDisplayEngine` 根据实际视口物理尺寸（区分 iPhone 与 iPad 分屏/Stage Manager）计算点对点宽高与合理 DPI，避免首开黑边。
- **多窗口本机软键盘中文直输与焦点自动唤起**：
  - **按虚拟屏隐藏安卓软键盘**：多窗口默认携带 `display_ime_policy=hide`（Android 12+），仅隐藏对应虚拟屏内的安卓软键盘而零影响手机主屏，用户可在设置中切换回 `display_ime_policy=local`；全部按键与文本注入严格走按 `virtualDisplayId` 隔离的 `INJECT_KEYCODE` / `INJECT_TEXT` / `SET_CLIPBOARD(paste=true)`（不引入 UHID，彻底规避多窗串窗与全局隐藏主屏软键盘）。
  - **无锁单击脉冲焦点探测**：`AndroidInputFocusProbe` 在单指短按单击后经无锁 `ADBPOSIXSocket`（1.0s 硬超时 fail-open）读取裁剪版 `dumpsys input_method`，严格校验 `displayId == virtualDisplayId` 并以 `mCurEditorInfo`/`mCurAttribute` 的 `inputType != 0` 判定编辑态（无视 `mInputShown=false`），同时识别密码框与数字/电话键盘；解锁小窗（`display_id=0`）严格隔离关闭。
  - **中文直输代理与剪贴板回声屏蔽**：`VirtualAppDirectKeyboardProxyView` 封装隐藏 `UITextView` 与超薄顶部工具条（Esc / Tab / 粘贴 / 拼音组合胶囊 / 收起，带离屏 `window != nil` 防 `NSISEngine` 崩溃守卫），通过 `markedTextRange` 门控拼音/五笔/手写/语音组合态、零宽哨兵 `\u{200B}` 防空退格单发 `KEYCODE_DEL`；`VirtualAppClipboardCoordinator` 在 1.2s 内屏蔽多窗口剪贴板回声并对并发安卓复制去重；悬浮栏 `.textInput` 短按一键切换直连软键盘、长按打开多行草稿弹窗。
- **多应用设备级共享音频**：`NativeVirtualAppAudioPlayer.swift` 在同设备多窗口间共享单一低延迟音频通道，优先 `playback` 采集、受限自动降级 `output`，支持按需开启“手机同时出声”。
- **解锁小窗手势红线**：
  - `DeviceUnlockMiniWindow.swift` 与 `DeviceAppLauncherView.swift` **禁止使用 SwiftUI `.sheet`**（iPadOS form-sheet 会劫持触控拖拽导致解锁卡片随手指移动）；
  - 必须维持 `.overFullScreen` 非拖拽居中模态容器，并在 `NativeVirtualAppDisplayUIView` 中阻断祖先 `UIPanGestureRecognizer` / `UISwipeGestureRecognizer` 竞争（同时保留触控板间接滚动）。
  - 面对 `FLAG_SECURE` 黑屏密码页提供盲输 PIN/密码兜底，发送后立即清空内存，**绝不持久化**。

---

## 6. UTF-16 BE 本地化与 `v4-B` 图标规范

### 6.1 本地化编码铁律
- `scrcpy-app/Scrcpy Remote/{en,zh-Hans,ja,ko}.lproj/*.strings` 均为 **UTF-16 Big-Endian（带 BOM `FE FF`）**。
- `scrcpy-app/ScrcpyLiveActivityWidget/{en,zh-Hans}.lproj/Localizable.strings` 为 ASCII / UTF-8。
- **操作要求**：
  - 严禁用默认 UTF-8 直接覆写主 App 的 `.strings` 文件；使用 Python 编辑时显式指定 `encoding="utf-16-be"` 并保留 `\ufeff`（或 `encoding="utf-16"` 写回后转为带 `FE FF` BOM 的 UTF-16 BE）；
  - 新增任何用户可见文案必须同步更新 `en.lproj/Localizable.strings` 与 `zh-Hans.lproj/Localizable.strings`，确保键集 0 差异；提交前执行 `python3 scripts/check_docs.py` 自动验证。

### 6.2 `v4-B` 分层自适应图标
- 矢量源位于 `assets/app-icon/`（`scrcpy-link-icon-full.svg`、`foreground.svg`、`monochrome.svg`、`tinted.svg`），默认底色 `#14161B`。
- 一行命令同步生成 iOS 18–27（Any 24-bit RGB、Dark 透明前景、Tinted 单色前景、Launch Screen、Live Activity、`CompanionCardIcon.imageset`）与 Android 8–17 全套图标：
  ```sh
  python3 scripts/generate_app_icons.py --bg-color '#14161B'
  ```

---

## 7. iOS 单元测试清单与 SideStore CI 打包

### 7.1 全部 9 个单元测试套件（`scrcpy-app/Scrcpy Remote Tests/`）

| 测试文件 | 覆盖范围 | CI 是否自动运行 |
| --- | --- | :---: |
| `RemoteCameraProtocolTests.swift` | `SCAM v1` / `SCMC v1` / `EVT_HAPTIC` 编解码与分包解析 | ✅ 自动运行 |
| `NativeMultiWindowVirtualAppTests.swift` | 多窗口视口/DPI、唯一伴生契约与远程相机/权限控制、锁屏解锁非拖拽策略、共享音频、Android 17+ 桌面顾问 | ⚠️ 需本地补跑 |
| `MultiIPEndpointResolutionTests.swift` | 多 IP 合并、同 IP 端口折叠与并发探活优选 | ⚠️ 需本地补跑 |
| `ADBWirelessPairingAndDiscoveryTests.swift` | AOSP 扫码配对、6 位码配对与 mDNS 发现 | ⚠️ 需本地补跑 |
| `DeviceIdentityTests.swift` | 厂商 Logo 识别、营销机型名解析 | ⚠️ 需本地补跑 |
| `ScreenshotHardwareKeyIPadTests.swift` | 截图保存、三大金刚键、iPad 布局指标 | ⚠️ 需本地补跑 |
| `VirtualDesktopRotationDeviceScreenshotTests.swift` | 虚拟桌面旋转与设备截图 | ⚠️ 需本地补跑 |
| `FeatureUpgradesTests.swift` | 特性开关与升级兼容逻辑 | ⚠️ 需本地补跑 |
| `Scrcpy_Remote_Tests.swift` | 基础工程测试入口 | ⚠️ 需本地补跑 |

本地全量运行命令（脱敏示例）：
```sh
xcodebuild test \
  -project "scrcpy-app/Scrcpy Remote.xcodeproj" \
  -scheme "Scrcpy Remote" \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=<SIMULATOR_UDID>" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM=""
```

### 7.2 SideStore 无签名 IPA 打包与发布策略
- `.github/workflows/build-ios-ipa.yml` 构建无签名 Release `.app` 后，会移除 `Payload/Scrcpy Remote.app/PlugIns`（剥离 `ScrcpyLiveActivityWidgetExtension.appex` 以避免占用免费 Apple ID 的 3 App ID 限额）、`_CodeSignature` 和 `embedded.mobileprovision`，打包输出 `Scrcpy-Remote-Cam-SideStore.ipa`。
- 发布策略：`main` 分支 CI 仅上传 `Scrcpy-Remote-Cam-SideStore.ipa` Actions Artifact，不再自动同步或复活旧滚动预发布 Release；正式版本由维护者按需发布带版本号的官方 Release（如 `v4.9.0`）。
