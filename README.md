<div align="center">

<img src="assets/app-icon/scrcpy-link-icon-full.svg" width="112" height="112" alt="scrcpy-link icon" />

<h1>scrcpy-link</h1>

<p><strong>让 iPad / iPhone 变身 Android 原生多窗口桌面 —— 零电脑 · 90% 核心功能免 Root 开箱即用</strong></p>

<p>
  <strong>简体中文</strong> · <a href="README_en.md">English</a>
</p>

<p>
  <a href="https://github.com/fengkaobanli/scrcpy-link/releases/latest">
    <img src="https://img.shields.io/github/v/release/fengkaobanli/scrcpy-link?display_name=tag&style=flat-square&color=22D3EE&labelColor=14161B" alt="Latest Release" />
  </a>
  <a href="https://github.com/fengkaobanli/scrcpy-link/actions/workflows/build-ios-ipa.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/fengkaobanli/scrcpy-link/build-ios-ipa.yml?branch=main&style=flat-square&label=iOS%20SideStore%20IPA&labelColor=14161B" alt="iOS SideStore IPA CI" />
  </a>
  <a href="https://github.com/fengkaobanli/scrcpy-link/actions/workflows/build-android-apk.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/fengkaobanli/scrcpy-link/build-android-apk.yml?branch=main&style=flat-square&label=Android%20APK&labelColor=14161B" alt="Android APK CI" />
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-MIT-34D399?style=flat-square&labelColor=14161B" alt="License: MIT" />
  </a>
  <img src="https://img.shields.io/badge/Platforms-iOS%20%2F%20iPadOS%20%C2%B7%20Android-38BDF8?style=flat-square&labelColor=14161B" alt="Platforms" />
</p>

</div>

> [!TIP]
> **90% 核心功能完全免 Root、无需电脑！**
> 无线扫码配对、超低延迟投屏、**iPadOS 原生多窗口并行虚拟屏**、全量应用列表与双开分身启动、锁屏检测与解锁小窗、多应用共享低延迟音频、局域网 + Tailscale 多 IP 自动切换、跨品牌实时通知同步与媒体控制，**全部免 Root 开箱即用**。
> 仅进阶玩法「**iPhone → Android 系统级虚拟摄像头注入**（供微信/支付宝等应用直接调用）」需要 Android 端具备 **Root + LSPosed**。

---

## 为什么选择 `scrcpy-link`？

双持党与 iPad 生产力用户长期被三大难题困住：传统 iOS scrcpy 客户端配置繁琐且端口一变就失联；远控软件画质糊、延迟高、还依赖中转服务器；厂商自带互联只认自家品牌。`scrcpy-link` 专为跨生态直连重构：

| 核心能力 | `scrcpy-link` | 传统 iOS scrcpy 客户端 | RustDesk / ToDesk 远控 | 国产厂商互联（O+ / 小米互联等） |
| --- | :---: | :---: | :---: | :---: |
| **零电脑纯移动端直连**（AOSP 原生扫码配对） | ✅ 原生二维码 + 6 位码 + mDNS | ⚠️ 多需手动敲 IP/端口或电脑配对 | ⚠️ 需账号或中继 ID | ✅ 仅限同品牌生态 |
| **iPadOS 原生多窗口并行虚拟屏**（类 DeX） | ✅ 长按拖出多 App 并行运行 | ❌ 单窗镜像为主 | ❌ 仅整机镜像 | ⚠️ 多数限平板自家品牌 |
| **应用列表 + 应用分身 / 双开直接启动** | ✅ 原生拉取 + 双开标签直启 | ❌ 无或仅支持单实例 | ❌ 无 | ⚠️ 仅限自家系统 |
| **锁屏检测 + 解锁小窗**（解锁后自动关窗续开） | ✅ 自动弹窗 + `FLAG_SECURE` 兜底 | ❌ 锁屏直接黑屏卡住 | ❌ 需手动滑屏解锁 | ⚠️ 部分支持 |
| **局域网 + Tailscale 多 IP 合并 & 端口自动刷新** | ✅ 单卡合并 · 并发探活 · 端口折叠 | ❌ 换网/换端口重复堆卡片 | ✅ 依赖云端中转 | ❌ 仅限近场局域网 |
| **多应用共享低延迟音频 + 后台混音不打断音乐** | ✅ 设备级共享 + SDL3 混音 | ❌ 多窗抢占/断流 · 易打断音乐 | ⚠️ 延迟偏高 | ⚠️ 视机型而定 |
| **跨品牌免 Root 实时通知同步与媒体控制** | ✅ 全品牌 Android 通用 | ❌ 无 | ❌ 无 | ❌ 仅限同品牌手机 |
| **可选 iPhone → Android 虚拟相机 + CoreHaptics 震动** | ✅ SCAM/SCMC + 震动精准回传 | ❌ 无 | ❌ 无 | ❌ 无 |
| **开源免费 · 无中转服务器 · 零账号追踪** | ✅ MIT 开源 · 纯点对点直连 | ✅ 开源 | ❌ 闭源/商业限速或需自建 | ❌ 闭源且绑定账号 |

---

## 五大核心场景与杀手锏能力

### ① iPadOS / iOS 原生多窗口并行虚拟屏（掌上 DeX）
- **应用列表与双开分身直启**：自动读取 Android 端已安装应用列表并识别**工作资料 / 双开分身**标签，直接点选独立虚拟屏启动，无需先亮屏解锁找图标。
- **iPadOS 原生多窗口拖拽**：在 iPadOS 中**长按应用图标直接拖出到桌面**，搭配台前调度（Stage Manager）或分屏同时并行运行多个独立 Android App，手机本体可直接熄屏放口袋。
- **点对点无黑边自适应分辨率与自动 DPI**：打开窗口自动按当前视口比例计算点对点分辨率与合适 DPI，首开即满屏对齐，彻底告别 iPhone/iPad 黑边与反复手调参数。
- **多应用设备级共享低延迟音频**：多窗口共用同一条低延迟音频引擎，优先 `playback` 采集并在系统受限时自动降级 `output`；默认手机静音，支持按需开启「手机同时出声」与自动开声，彻底解决多窗抢占音频与静音断流。
- **Android 17+ 桌面模式兼容性顾问**：根据设备系统版本与厂商 ROM 动态评估桌面/虚拟屏模式支持状态，内置完整开启教程并在不兼容时自动降级保护，避免闪退黑屏。

### ② 零电脑无感连接 · 终结所有 ADB 折腾痛点
- **零电脑 AOSP 原生扫码配对**：iPhone / iPad 屏幕直接展示兼容 AOSP `AdbQrCode.java` 规范的高对比度二维码（深色模式自动强制纯白静区，**无需请求相机权限**）；Android 打开「开发者选项 → 无线调试 → 使用二维码配对设备」一扫即配，同时支持 **6 位配对码**与 mDNS 零配置自动发现。
- **多 IP 单卡合并与并发探活优选**：将同一台 Android 手机的**家庭 Wi-Fi、公司 Wi-Fi 与 Tailscale 异地组网 IP** 自动合并至同一张设备卡片；**同 IP 随机轮换的无线调试端口自动折叠刷新**，告别主页堆满失效条目。点击连接时自动并发探活可用端点，全部超时时也可手动点选指定地址重试。
- **开应用前自动锁屏检测 + 解锁小窗**：启动 App 前自动探测手机锁屏状态；若处于锁屏，先弹出**不抢触控手势**的独立解锁小窗（提供一键唤醒 / 上滑快捷按钮，并内置应对 `FLAG_SECURE` 黑屏密码界面的盲输 PIN/密码兜底，发送后立即清空永不留存），解锁成功自动关窗并无缝续开目标应用。

### ③ 免 Root 伴生端（`Scrcpy Link 伴生 v1.2.1`）与日常打磨
- **底部双 Tab 架构，免 Root 开箱零打扰**：Android 伴生端正式升级更名为 **`Scrcpy Link 伴生`**（英文 `Scrcpy Link Companion`，唯一包名 `com.fengkaobanli.scrcpylink`，当前 `v1.2.1` / `versionCode 4`）：
  - **基础伴生页（默认首页 · 100% 免 Root）**：冷启动零 Root 探测、零弹窗，提供一键启停伴生服务（含 iOS 实时连接数）、4 项免 Root 环境自检（通知权限 / 通知使用权 / 电池优化白名单 / 无线调试状态），免 Root 即可同步高清应用图标与分身标签、开启跨品牌**实时通知同步与媒体播放控制**；
  - **Root 增强页（按需探测）**：仅在切入本页时按需检测 Root / ReCam / LSPosed，集中管理远程虚拟相机与震动同步；
  - **iOS 端远程一键掌控 + 旧包清理**：在 iOS 设置页伴生状态卡直接**远程一键启停 TCP 19527 远程相机与震动服务**、一键授予 **Android 13+ 通知权限**与**通知使用权**、一键加入**电池优化白名单与后台豁免**；若检测到旧包 `com.fengkaobanli.scrcpycam` 或 `com.scrcpy.remote.companion` 残留，支持二次确认一键卸载。
- **把日常交互打磨到极致**：
  - 经典 Android **三大金刚键**（返回 / 主页 / 多任务）；
  - **边缘防误触手势开关**，化解 iPad / iPhone 侧滑返回冲突；
  - **SDL3 音频混音模式**，投屏期间不打断 iOS 后台音乐或播客；
  - **一键保存 Android 截图至 iOS 系统相册**；
  - **实时码率 / 延迟遥测悬浮栏**，网络波动一目了然；
  - **离线厂商矢量 Logo 自动机型识别**，主页自动展示品牌标识、营销机型名与系统版本。

### ④ 进阶黑科技：iPhone 变身 Android 远程虚拟相机 + CoreHaptics 震动同步（可选 Root + LSPosed）
- **多档低延迟视频推流**：基于 `SCAM v1` / `SCMC v1` 协议（默认 TCP `19527`），将 iPhone 相机实时画面低延迟推送至 Android 系统级虚拟摄像头，支持 **HEVC All-Intra**、**H.264 All-Intra**、**HD 低延迟**与 **RAW NV12** 模式，内置迷你胶囊画中画（PiP）、水平镜像与旋转调节。
- **SCMC 自动跟随启停与毫秒级旁路**：微信、支付宝等应用调用相机时自动触发 iPhone 推流，关闭相机后毫秒级旁路恢复实体物理摄像头，日常拍照零干扰。
- **跨端 CoreHaptics 触觉震动同步**：实时采集 Android 端震动事件（`EVT_HAPTIC 0x11`）并在 iPhone 上通过 **CoreHaptics** 精准还原触感反馈，提供独立开关与参数调节。

### ⑤ 原生系统规范与视觉体验
- **Liquid Glass 视觉与全量双语**：全新 Liquid Glass 风格界面、重设计设备卡片与清晰状态页，完整覆盖**简体中文（`zh-Hans`）与英文**本地化。
- **全新 `v4-B` 分层自适应图标**：默认深炭黑底色（`#14161B`），原生适配 **iOS 18–27**（默认 / 深色透明底 / 着色单色）与 **Android 8–17**（Adaptive Icon + Material You Monochrome 主题图标）。仓库内置单一 SVG 矢量源（`assets/app-icon/`）与 [`scripts/generate_app_icons.py`](scripts/generate_app_icons.py)，一行命令即可更换底色并重生成双端全套图标。

---

## 3 分钟极速安装与上手

前往 [**GitHub Releases（最新版 `v4.9.0`）**](https://github.com/fengkaobanli/scrcpy-link/releases/latest) 下载对应安装包：

| 平台 | Release 资产名 | 标识与版本 | 说明 |
| --- | --- | --- | --- |
| **iOS / iPadOS** | `Scrcpy-Remote-Cam-SideStore.ipa` | `com.mobile.scrcpy-ios.remotecam` · `scrcpy2cam://` | 无签名 SideStore / AltStore 友好包（已剥离 Extension，不占额外 App ID；独立 Bundle ID 可与原版并存） |
| **Android** | `scrcpy-link-companion-release.apk` / `scrcpy-link-companion-debug.apk` | `com.fengkaobanli.scrcpylink` · `v1.2.1` | **Scrcpy Link 伴生（双 Tab）**：默认免 Root 基础伴生页（图标/通知/媒体同步）；支持 iOS 远程一键启停 TCP `19527` 虚拟相机与震动同步 |

### 第一步：免 Root 基础投屏与 iPad 多窗口（约 1 分钟）
1. 通过 SideStore / AltStore 等自签工具在 iPhone 或 iPad 安装 `Scrcpy-Remote-Cam-SideStore.ipa`。
2. 确保 iOS 与 Android 位于同一 Wi-Fi（或已加入同一 Tailscale 网络），在 Android 开启 **设置 → 开发者选项 → 无线调试**。
3. 在 iOS 端点击 **扫码配对**，用 Android 的 **「使用二维码配对设备」** 扫描屏幕二维码（或切换到 6 位配对码）；配对成功后设备自动出现在主页，点击即可投屏，或打开应用列表直接启动应用（iPadOS 支持**长按应用图标拖出多窗口**）。

### 第二步：免 Root 伴生服务（应用图标 + 通知同步与媒体控制）
1. 在 Android 安装 `scrcpy-link-companion-release.apk` 并打开 **Scrcpy Link 伴生**，默认进入「**基础伴生**」页（100% 免 Root，零 Root 弹窗），按页面自检清单授予通知权限/通知使用权后开启伴生服务。
2. 在 iOS 设置页的伴生状态卡可一键启动伴生服务、远程授予通知权限/通知使用权与电池优化白名单（如检测到旧包残留也可一键卸载）：即可实时拉取高清应用图标、识别双开分身，并在 iOS 端接收 Android 实时通知与遥控媒体播放。

### 第三步（进阶可选）：Root / LSPosed 远程虚拟摄像头推流与震动同步
1. 在已 Root 的 Android 设备打开 **Scrcpy Link 伴生** 并切换至「**Root 增强**」页：
   - **推荐系统级 ReCam（Root）**：无需配置 LSPosed 作用域，直接启动接收服务并授权 Root 即可全局生效并支持震动同步；
   - **或 LSPosed 模式**：前往 **LSPosed** 启用 `Scrcpy Link 伴生` 模块，勾选 `Scrcpy Link 伴生` 本身及需要调用虚拟相机的目标应用（如微信、支付宝等），强制停止并重启目标应用。
2. 在「**Root 增强**」页启动接收服务（默认端口 `19527`，支持局域网与 Tailscale）。
3. 在 iOS 端开启远程摄像头推流并指向 Android 的 `IP:19527`（开启 SCMC 自动跟随后，目标应用打开相机即自动推流，关闭即恢复实体摄像头）。

---

## 常见问题（FAQ）

<details>
<summary><strong>1. 使用 scrcpy-link 需要电脑或 Root 吗？</strong></summary>

<br />

**不需要电脑，90% 的核心功能也完全不需要 Root。**
无线扫码配对、低延迟投屏、iPadOS 原生多窗口并行虚拟屏、应用列表与双开分身、锁屏解锁小窗、多应用共享音频、多 IP 自动切换，以及安装伴生端后的通知同步与媒体控制，全部纯移动端免 Root 开箱即用。只有进阶的「iPhone → Android 系统级虚拟摄像头注入」需要 Android 端具备 Root + LSPosed。

</details>

<details>
<summary><strong>2. Android 无线调试端口每次重启/重开都会变，每次都要重新添加设备吗？</strong></summary>

<br />

**不需要。**
首次通过二维码或配对码建立 ADB 信任后，iOS 端会通过 mDNS 自动发现新端口，并将**同一 IP 下轮换的随机端口自动折叠刷新**到原有设备卡片上，不会堆叠失效记录，点卡片即可直接重连。

</details>

<details>
<summary><strong>3. 怎么跨外网（家里 / 公司 / 蜂窝网络）异地连接？</strong></summary>

<br />

推荐使用 **Tailscale**（或其他同类内网穿透/组网工具）：
1. 在 iPhone / iPad 与 Android 上同时安装并登录同一 Tailscale 账号；
2. 将 Android 的 Tailscale IP（`100.x.y.z`）添加到同一台设备卡片的端点列表（与家里/公司 Wi-Fi 合并为单张卡片）；
3. 外出切蜂窝网或跨网段时，点击设备卡片会自动并发探活所有端点并秒切至可用的 Tailscale 通道；若端口有变也可手动点选对应地址快速重试。

</details>

<details>
<summary><strong>4. Android 17+ 桌面模式提示受限或不支持怎么办？</strong></summary>

<br />

应用内置了 **Android 17+ 桌面模式兼容性顾问**：会根据你的 Android 系统版本与厂商 ROM 动态提示当前推荐状态，并提供图文步骤引导开启对应开发者选项；若当前系统或特定厂商限制了多窗口虚拟屏，也会自动降级保护，确保主屏投屏与常规功能正常可用。

</details>

<details>
<summary><strong>5. 如何自定义 App 图标的默认底色？</strong></summary>

<br />

仓库采用单源分层 SVG 设计（位于 `assets/app-icon/`，含 `scrcpy-link-icon-full.svg`、`scrcpy-link-icon-foreground.svg`、`scrcpy-link-icon-monochrome.svg`、`scrcpy-link-icon-tinted.svg`），默认底色为深炭黑 `#14161B`。运行 [`scripts/generate_app_icons.py`](scripts/generate_app_icons.py) 即可一键替换底色并同步重生成 iOS 18–27 与 Android 8–17 全套图标资产：

```sh
python3 scripts/generate_app_icons.py --bg-color '#14161B'
# 例如换为深午夜蓝：
python3 scripts/generate_app_icons.py --bg-color '#0F172A'
```

</details>

---

## 本地构建与协议文档

- **iOS / iPadOS 端**（`scrcpy-app/`）：
  ```sh
  make libs && make -C porting scrcpy-server
  ```
  完成后使用 Xcode 打开 `scrcpy-app/Scrcpy Remote.xcodeproj` 构建 `Scrcpy Remote` Scheme（也可参考 [`.github/workflows/build-ios-ipa.yml`](.github/workflows/build-ios-ipa.yml) 打包无签名 SideStore IPA）。
- **Android 端**（`android-cam/`，JDK 17）：
  ```sh
  cd android-cam
  ./gradlew testDebugUnitTest assembleDebug assembleRelease
  ```
- **开发文档与贡献指南**：全局架构见 [docs/architecture.md](docs/architecture.md)，参与开发与本地自检见 [CONTRIBUTING.md](CONTRIBUTING.md)（AI 工程索引见 [AGENTS.md](AGENTS.md)）。
- **协议规范**：`SCAM v1` / `SCMC v1`（含 `EVT_HAPTIC` 震动同步）见 [docs/remote-camera-protocol.md](docs/remote-camera-protocol.md)；伴生端 `localabstract:scrcpy_companion` v3 协议见 [docs/companion-protocol.md](docs/companion-protocol.md)。

---

## 致谢与开源许可

- 衷心感谢上游项目 [**wsvn53/scrcpy-mobile**](https://github.com/wsvn53/scrcpy-mobile) 奠定的 iOS 移动端移植基础，以及核心引擎 [**Genymobile/scrcpy**](https://github.com/Genymobile/scrcpy) 的卓越开源贡献。
- 本项目沿用 [**MIT License**](LICENSE) 开源许可协议。
