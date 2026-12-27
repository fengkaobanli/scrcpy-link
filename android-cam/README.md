# Scrcpy Link 伴生 / Scrcpy Link Companion (`android-cam`)

Android Companion app (`com.fengkaobanli.scrcpylink`, `v1.2.1` / `versionCode 4`) for **Scrcpy Link** (`iOS / iPadOS`).

## Dual-Tab Architecture (v1.2.0)

### Tab 1 · Companion / 基础伴生 (Default Landing, 100% Root-Free)
- **Zero Root Probing**: Cold start always opens Tab 1 and never executes `su` or ReCam checks while staying on Tab 1.
- **Companion Service Hero Card**: One-tap start/stop with Android 13+ `POST_NOTIFICATIONS` permission check and live iOS client / subscriber count display.
- **4-Item Root-Free Environment Checklist**:
  1. Foreground Notification Permission (`POST_NOTIFICATIONS` / system notifications enabled)
  2. Notification Access (`CompanionNotificationListener`)
  3. Battery Optimization Whitelist (`ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` with graceful fallbacks)
  4. Read-Only Wireless Debugging / ADB Status (`Settings.Global` `adb_enabled` & `adb_wifi_enabled`)
- **Device Overview & Diagnostics**: Auto-resolved vendor/marketing model, `com.fengkaobanli.scrcpylink · v1.2.1 (4)` identity, collapsible guide, and one-tap copy full diagnostics.

### Tab 2 · Root Tools / Root 增强 (On-Demand Root / ReCam / LSPosed)
- **Strict On-Demand Root Probing**: Runs Root (`su`) / ReCam checks only on first entry to Tab 2, explicit Refresh / Detect Environment on Tab 2, or `onResume` while on Tab 2.
- **Gentle Environment Status Card**: Displays Root (`su`), ReCam injection, and LSPosed module status without alarming red banners when Root/LSPosed are absent.
- **Engine-Adaptive Controls**:
  - **System ReCam (Root)**: Global `cameraserver` injection (SELinux Enforcing compatible), `EVT_HAPTIC (0x11)` haptic sync to iPhone, and automatically collapses the 216dp empty preview box when no local preview frame exists.
  - **LSPosed Module**: App-scoped Camera1 + Camera2/CameraX virtual camera with live local preview; dims/disables the haptic sync toggle with an explicit ReCam-only hint.
- **SCAM v1 TCP Receiver (`0.0.0.0:19527`)**: Supports H.265 All-I, H.264, RAW NV12, and automatic transparent physical-camera bypass when idle or disabled.

## Component & Protocol Contract (iOS Alignment)

- **Application ID**: `com.fengkaobanli.scrcpylink`
- **Version**: `1.2.1` (`versionCode = 4`)
- **Display Name**: `Scrcpy Link 伴生` (ZH) / `Scrcpy Link Companion` (EN)
- **Companion Abstract Socket**: `localabstract:scrcpy_companion` (`PROTOCOL_VERSION = 3`, commands `PING`, `LIST`, `ICONS`, `SUBSCRIBE`, `CMD`, `STOP`)
  - `CMD` supports controlled in-process remote camera operations (`{"op":"start_remote_cam"}`, `{"op":"stop_remote_cam"}`, `{"op":"remote_cam_status"}`) while keeping `RemoteCamForegroundService` `android:exported="false"`.
  - `SUBSCRIBE` `permissions` payload includes read-only `notification_listener`, `post_notifications`, `ignoring_battery_optimizations`, `remote_cam_running`, `remote_cam_port`, and `companion_version`.
- **Exported Components** (preserving legacy class names for protocol & Xposed stability):
  - `com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService`
  - `com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener`
  - `com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionLaunchActivity`
- **Supported Service Actions**:
  - Companion Start: `com.fengkaobanli.scrcpylink.action.COMPANION_START` (legacy compatible: `com.fengkaobanli.scrcpycam.action.COMPANION_START`, or null/empty action)
  - Companion Stop: `com.fengkaobanli.scrcpylink.action.COMPANION_STOP` (legacy compatible: `com.fengkaobanli.scrcpycam.action.COMPANION_STOP`)
  - Virtual Cam Start / Stop / Restart: `com.fengkaobanli.scrcpylink.action.{START,STOP,RESTART}` (legacy compatible: `com.fengkaobanli.scrcpycam.action.{START,STOP,RESTART}`)
- **Self-Notification Loop Filter**: Automatically ignores notifications from `com.fengkaobanli.scrcpylink`, `com.fengkaobanli.scrcpycam`, and `com.scrcpy.remote.companion`.

## Build Locally

```bash
cd android-cam
./gradlew testDebugUnitTest lintVitalRelease assembleDebug assembleRelease
```

CI workflow `.github/workflows/build-android-apk.yml` outputs:
- `dist/scrcpy-link-companion-debug.apk`
- `dist/scrcpy-link-companion-release.apk`
- Artifact name: `scrcpy-link-companion-apk`

## Related Engineering Docs

- Full Android development guide & dual-engine architecture: [docs/android-guide.md](../docs/android-guide.md)
- Companion socket v3 protocol contract: [docs/companion-protocol.md](../docs/companion-protocol.md)
- Remote camera & haptic protocol (`SCAM v1` / `SCMC v1`): [docs/remote-camera-protocol.md](../docs/remote-camera-protocol.md)
