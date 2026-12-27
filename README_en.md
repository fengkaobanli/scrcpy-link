<div align="center">

<img src="assets/app-icon/scrcpy-link-icon-full.svg" width="112" height="112" alt="scrcpy-link icon" />

<h1>scrcpy-link</h1>

<p><strong>Turn Your iPad / iPhone into a Native Multi-Window Android Desktop — Zero PC · 90% Core Features Work Root-Free</strong></p>

<p>
  <a href="README.md">简体中文</a> · <strong>English</strong>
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
> **No PC required — and 90% of core features need ZERO Root!**
> Wireless QR pairing, ultra-low-latency mirroring, **native iPadOS multi-window virtual displays**, full Android app launcher with Dual/Work-Profile clone support, lock-screen detection & unlock mini-window, shared multi-app audio, LAN + Tailscale multi-IP auto-switching, and cross-brand live notification & media sync all **work out of the box without Root**.
> **Root + LSPosed** is only required for the optional advanced feature: **system-level iPhone → Android virtual camera injection** (for apps like WeChat/Alipay).

---

## Why `scrcpy-link`?

Dual-phone users and iPad productivity enthusiasts have long been stuck between compromises: traditional iOS scrcpy clients break whenever wireless ADB rotates ports; remote-desktop apps suffer from compression lag and relay servers; vendor ecosystems lock you into a single brand. `scrcpy-link` fixes all of it natively:

| Capability | `scrcpy-link` | Traditional iOS scrcpy Clients | RustDesk / ToDesk | Vendor Ecosystems (O+ Connect / Xiaomi, etc.) |
| --- | :---: | :---: | :---: | :---: |
| **Zero-PC Mobile-to-Mobile Setup** (Native AOSP QR Pairing) | ✅ AOSP QR + 6-digit code + mDNS | ⚠️ Manual IP/port or PC pairing | ⚠️ Accounts / relay IDs | ✅ Same-brand only |
| **Native iPadOS Multi-Window Virtual Displays** (DeX-like) | ✅ Drag apps out into parallel windows | ❌ Single-screen mirroring | ❌ Full-screen mirror only | ⚠️ Mostly brand-locked tablets |
| **App Launcher + Dual / Cloned App Support** | ✅ Full list + clone badges | ❌ None or single-instance only | ❌ None | ⚠️ Same-brand ROMs only |
| **Lock-Screen Detection + Unlock Mini-Window** | ✅ Auto pop-up + `FLAG_SECURE` fallback | ❌ Black screen when locked | ❌ Manual swipe required | ⚠️ Partial |
| **LAN + Tailscale Multi-IP Merging & Port Auto-Refresh** | ✅ Single card · parallel probe · port folding | ❌ Duplicate dead cards on port change | ✅ Via cloud relay | ❌ Local network only |
| **Shared Multi-App Low-Latency Audio + Background Mixing** | ✅ Device-level shared audio + SDL3 mixing | ❌ Audio contention / kills iOS music | ⚠️ Higher latency | ⚠️ Device-dependent |
| **Cross-Brand Root-Free Notification Sync & Media Control** | ✅ Any Android brand | ❌ None | ❌ None | ❌ Brand-locked |
| **Optional iPhone → Android Virtual Camera + CoreHaptics** | ✅ SCAM/SCMC + live haptic sync | ❌ None | ❌ None | ❌ None |
| **Open Source · No Relay Servers · Zero Tracking** | ✅ MIT · direct P2P connection | ✅ Open source | ❌ Proprietary / throttled | ❌ Proprietary & account-bound |

---

## Five Flagship Scenarios & Capabilities

### 1. Native iPadOS / iOS Multi-Window Virtual Displays (Pocket DeX)
- **Full App Launcher with Clone / Work-Profile Recognition**: Browse all installed Android apps with automatic **Dual App / Work Profile** badges and launch directly into an isolated virtual display.
- **Drag-Out Native iPadOS Multi-Window**: **Long-press any Android app icon on iPadOS and drag it onto the workspace** to run multiple independent Android apps side by side in Stage Manager or Split View—while your Android phone stays locked or screen-off in your pocket.
- **Pixel-Matched Borderless Resolution & Auto DPI**: Automatically computes viewport-matched resolution and DPI from the very first frame, eliminating black bars on both iPhone and iPad with zero manual tweaking.
- **Device-Level Shared Low-Latency Audio**: Multiple concurrent app windows share one audio pipeline (prefers `playback` capture with automatic fallback to `output`), muting the phone by default with optional simultaneous phone speaker output and auto-unmute—no more audio hijacking or silence dropouts.
- **Android 17+ Desktop Mode Compatibility Advisor**: Dynamically evaluates desktop/virtual-display support per OS version and vendor ROM, includes an in-app setup walkthrough, and gracefully falls back when unsupported.

### 2. Zero-PC Frictionless Connection — No More ADB Headaches
- **Zero-PC Native AOSP QR Pairing**: Displays a high-contrast QR code compliant with AOSP `AdbQrCode.java` right on your iPhone/iPad (enforces a pure white quiet zone in Dark Mode and **needs zero camera permissions**). Scan it from Android's *Wireless debugging → Pair device with QR code*, or use **6-digit pairing codes** and zero-config mDNS discovery.
- **Multi-IP Card Unification & Smart Endpoint Probing**: Merges your Android device's **Home Wi-Fi, Office Wi-Fi, and Tailscale overlay IPs** into a single device card, while **collapsing and refreshing rotated wireless ADB ports on the same IP** so stale entries never pile up. Tapping connect probes endpoints in parallel and lets you manually pick a specific endpoint if all time out.
- **Pre-Launch Lock-Screen Detection & Unlock Mini-Window**: Detects a locked Android screen before launching an app and opens a dedicated **gesture-safe unlock mini-window** (with quick Wake / Swipe-Up buttons and a blind PIN/password fallback for `FLAG_SECURE` lock screens—cleared immediately after sending and never stored). Once unlocked, the mini-window closes automatically and launches your target app seamlessly.

### 3. Root-Free Companion (`Scrcpy Link Companion v1.2.1`) & Everyday Polish
- **Dual-Tab Android Architecture — Zero Root Friction**: Branded **`Scrcpy Link Companion`** (sole active package `com.fengkaobanli.scrcpylink`, `v1.2.1` / `versionCode 4`) with a clean two-tab layout:
  - **Tab 1 · Companion (Default Landing, 100% Root-Free)**: Never invokes `su` on startup; offers one-tap companion service toggle (with live iOS subscriber count) and a 4-item root-free readiness checklist (Notification permission, Notification Access, Battery Optimization whitelist, read-only Wireless Debugging status) for **live app icon/clone sync, real-time notification forwarding, and remote media controls** across any Android brand;
  - **Tab 2 · Root Tools (On-Demand Probing)**: Probes Root / ReCam / LSPosed strictly on demand when opened, isolating virtual camera and haptic sync controls cleanly;
  - **iOS One-Tap Remote Control & Legacy Cleanup**: Directly **start/stop TCP 19527 Remote Camera & Haptics**, grant **Android 13+ Notification Permission** & **Notification Access**, and apply **Battery Optimization Whitelist** right from iOS Settings; detects legacy `com.fengkaobanli.scrcpycam` / `com.scrcpy.remote.companion` residue for confirmed one-tap uninstall.
- **Thoughtful Daily-Driver Refinements**:
  - Classic Android **3-button navigation bar** (Back / Home / Recents);
  - **Edge-gesture guard toggle** to stop iOS/iPadOS back-swipe collisions;
  - **SDL3 audio mixing mode** so mirroring never interrupts iOS background music or podcasts;
  - **One-tap Android screenshot saving** directly to the iOS Photos library;
  - **Live bitrate & latency telemetry HUD**;
  - **Offline vendor vector logos** with automatic brand, marketing model, and OS detection.

### 4. Advanced Power Feature: iPhone as an Android Virtual Camera + CoreHaptics Sync (Optional Root + LSPosed)
- **Low-Latency Camera Streaming**: Streams live iPhone camera feeds into an Android system-level virtual camera over `SCAM v1` / `SCMC v1` (default TCP `19527`), supporting **HEVC All-Intra**, **H.264 All-Intra**, **HD Low-Latency**, and **RAW NV12**, complete with a mini capsule PiP preview, horizontal mirror, and rotation controls.
- **SCMC Auto-Follow & Millisecond Hardware Bypass**: Automatically starts streaming when target Android apps (such as WeChat or Alipay) open the camera and bypasses back to the physical lens in milliseconds once closed.
- **Real-Time CoreHaptics Sync**: Captures Android vibration events (`EVT_HAPTIC 0x11`) and reproduces tactile feedback on iPhone via **CoreHaptics** with independent toggles and tuning.

### 5. Native Platform Craft & Visual Identity
- **Liquid Glass UI & Full Bilingual Support**: Modern Liquid Glass styling, redesigned device cards, and complete **Simplified Chinese (`zh-Hans`) and English** localization.
- **Layered `v4-B` Adaptive Icons**: Deep charcoal default canvas (`#14161B`), natively tailored for **iOS 18–27** (Default / Dark / Tinted) and **Android 8–17** (Adaptive Icon + Material You Monochrome). Generated from a single layered SVG source (`assets/app-icon/`) via [`scripts/generate_app_icons.py`](scripts/generate_app_icons.py) so you can re-tint the background for both platforms with one command.

---

## 3-Minute Quick Start

Download the latest release assets from [**GitHub Releases (`v4.9.0`)**](https://github.com/fengkaobanli/scrcpy-link/releases/latest):

| Platform | Release Asset | Identifier & Version | Notes |
| --- | --- | --- | --- |
| **iOS / iPadOS** | `Scrcpy-Remote-Cam-SideStore.ipa` | `com.mobile.scrcpy-ios.remotecam` · `scrcpy2cam://` | Unsigned SideStore / AltStore-friendly IPA (Extensions stripped to save App IDs; installs side-by-side with upstream) |
| **Android** | `scrcpy-link-companion-release.apk` / `scrcpy-link-companion-debug.apk` | `com.fengkaobanli.scrcpylink` · `v1.2.1` | **Scrcpy Link Companion (Dual-Tab)**: Root-free Companion tab by default (icons/notifications/media sync); supports iOS one-tap remote start/stop for TCP `19527` virtual camera & haptics |

### Step 1: Root-Free Mirroring & iPad Multi-Window (~1 min)
1. Sideload `Scrcpy-Remote-Cam-SideStore.ipa` onto your iPhone or iPad via SideStore / AltStore.
2. Put both devices on the same Wi-Fi (or Tailscale network) and enable **Settings → Developer options → Wireless debugging** on Android.
3. Tap **QR Pair** on iOS and scan the screen from Android's **Pair device with QR code** (or switch to a 6-digit pairing code). Once paired, tap the device card to mirror—or open the app list and launch apps directly (**long-press and drag icons on iPadOS** for parallel windows).

### Step 2: Root-Free Companion Service (App Icons + Notification & Media Sync)
1. Install `scrcpy-link-companion-release.apk` on Android and open **Scrcpy Link Companion**. It lands directly on the **Companion** tab (100% Root-free, zero `su` prompts)—complete the checklist permissions and start the companion service.
2. From iOS Settings you can remotely start the companion service, grant notification permissions & battery optimization whitelist in one tap (and uninstall any legacy package residue)—unlocking crisp app icons, clone badges, real-time notification sync, and media playback controls.

### Step 3 (Optional Advanced): Root / LSPosed Remote Virtual Camera & Haptics
1. On a rooted Android device, open **Scrcpy Link Companion** and switch to the **Root Tools** tab:
   - **Recommended — System ReCam (Root)**: Global virtual camera + haptic sync with zero LSPosed app-scope configuration; simply start the receiver service and grant Root.
   - **Or LSPosed Mode**: Enable the `Scrcpy Link Companion` module in **LSPosed**, select `Scrcpy Link Companion` plus your target camera apps (e.g., WeChat, Alipay), and force-stop/relaunch those apps.
2. Start the receiver service in **Root Tools** (default port `19527`, works over LAN or Tailscale).
3. Start remote camera streaming from iOS pointing to `<android_ip>:19527` (with SCMC auto-follow enabled, streaming starts automatically when target apps open the camera and restores the physical camera when closed).

---

## FAQ

<details>
<summary><strong>1. Do I need a PC or Root access?</strong></summary>

<br />

**No PC is needed, and 90% of core features require no Root.**
Wireless QR pairing, low-latency mirroring, native iPadOS multi-window virtual displays, app & clone launching, lock-screen unlock mini-window, shared multi-app audio, multi-IP switching, and companion notification/media sync all work completely Root-free. Only the optional **iPhone → Android system-level virtual camera injection** requires Root + LSPosed on Android.

</details>

<details>
<summary><strong>2. Android wireless debugging changes ports on reboot — do I have to re-add my phone every time?</strong></summary>

<br />

**No.**
After the initial QR or 6-digit pairing establishes ADB trust, iOS listens via mDNS and automatically **collapses and refreshes rotated ports under the same IP** onto your existing device card—no duplicate dead entries.

</details>

<details>
<summary><strong>3. How do I connect remotely across networks (Home / Office / Cellular)?</strong></summary>

<br />

Use **Tailscale** (or a similar mesh VPN):
1. Install and sign into the same Tailscale account on both iOS/iPadOS and Android;
2. Add the Android device's Tailscale IP (`100.x.y.z`) alongside its Wi-Fi IPs inside the same unified device card;
3. When switching to cellular or another network, tapping connect probes all endpoints in parallel and automatically connects over Tailscale (with manual endpoint selection if a port needs retry).

</details>

<details>
<summary><strong>4. What if Android 17+ desktop mode shows as restricted or unsupported?</strong></summary>

<br />

`scrcpy-link` includes a built-in **Android 17+ Desktop Mode Compatibility Advisor** that inspects your OS version and OEM ROM, provides step-by-step instructions to enable the required developer toggles, and automatically falls back safely whenever a device or ROM restricts virtual desktop displays.

</details>

<details>
<summary><strong>5. How can I customize the default App Icon background color?</strong></summary>

<br />

All icons are generated from single-source layered SVGs in `assets/app-icon/` (`scrcpy-link-icon-full.svg`, `scrcpy-link-icon-foreground.svg`, `scrcpy-link-icon-monochrome.svg`, `scrcpy-link-icon-tinted.svg`), defaulting to `#14161B`. Run [`scripts/generate_app_icons.py`](scripts/generate_app_icons.py) to regenerate every iOS 18–27 and Android 8–17 icon asset with any hex background color:

```sh
python3 scripts/generate_app_icons.py --bg-color '#14161B'
# Example: deep midnight navy
python3 scripts/generate_app_icons.py --bg-color '#0F172A'
```

</details>

---

## Building from Source & Protocol Spec

- **iOS / iPadOS** (`scrcpy-app/`):
  ```sh
  make libs && make -C porting scrcpy-server
  ```
  Then open `scrcpy-app/Scrcpy Remote.xcodeproj` in Xcode and build the `Scrcpy Remote` scheme (see [`.github/workflows/build-ios-ipa.yml`](.github/workflows/build-ios-ipa.yml) for unsigned SideStore IPA packaging).
- **Android** (`android-cam/`, JDK 17):
  ```sh
  cd android-cam
  ./gradlew testDebugUnitTest assembleDebug assembleRelease
  ```
- **Engineering Docs & Contributing**: See [docs/architecture.md](docs/architecture.md) for the system architecture map and [CONTRIBUTING.md](CONTRIBUTING.md) for local setup & PR checks (AI engineering index: [AGENTS.md](AGENTS.md)).
- **Protocol Specifications**: Full `SCAM v1` / `SCMC v1` (including `EVT_HAPTIC`) spec in [docs/remote-camera-protocol.md](docs/remote-camera-protocol.md); Android Companion `localabstract:scrcpy_companion` v3 contract in [docs/companion-protocol.md](docs/companion-protocol.md).

---

## Acknowledgements & License

- Built upon the foundation of [**wsvn53/scrcpy-mobile**](https://github.com/wsvn53/scrcpy-mobile) and powered by the upstream [**Genymobile/scrcpy**](https://github.com/Genymobile/scrcpy) engine.
- Released under the [**MIT License**](LICENSE).
