# Android 伴生端协议契约（`localabstract:scrcpy_companion` · v3）

本文档精确定义 iOS / iPadOS 端（`AndroidCompanionBridge.swift`、`AndroidCompanionHubClient.swift`）与 Android 伴生端（`CompanionService.java`、`CompanionNotificationListener.java`、`CompanionTelemetryCollector.java`）之间的全部交互契约。**所有字段与行为均以源码实现为准。**

---

## 1. 传输模型与核心常量

- **传输通道**：Android Unix 抽象命名空间套接字 `localabstract:scrcpy_companion`（由 `CompanionService` 内的 `LocalServerSocket("scrcpy_companion")` 监听）。
- **零端口暴露**：iOS 端直接经由已建立的 ADB 通道打开 `localabstract:scrcpy_companion`，**无需暴露任何局域网 TCP 端口，也无需 `adb reverse`**。
- **协议版本**：`PROTOCOL_VERSION = 3`（UTF-8 行协议：文本制表符分隔命令 + JSON-Lines 订阅/控制流）。
- **Android 15+ 前台服务超时保护**：`CompanionService` 使用 `FOREGROUND_SERVICE_TYPE_DATA_SYNC`，在触发 `onTimeout(int startId, int fgsType)` 时会主动关闭套接字、唤醒全部 `SUBSCRIBE` 客户端、移除前台通知并调用 `stopSelf(startId)`。

---

## 2. 导出组件、Service Action 与三代包名兼容

### 2.1 三代包名优先级与完整组件名

| 优先级 | 包名 | 最低版本 | `CompanionService` | `CompanionNotificationListener` | `CompanionLaunchActivity` |
| :-: | --- | --- | --- | --- | --- |
| **1（主推）** | `com.fengkaobanli.scrcpylink` | `v1.2.0` (`versionCode >= 3`) | `com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService` | `com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener` | `com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionLaunchActivity` |
| **2（兼容）** | `com.fengkaobanli.scrcpycam` | `v1.1.0` (`versionCode >= 2`) | `com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionService` | `com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionNotificationListener` | `com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionLaunchActivity` |
| **3（兜底）** | `com.scrcpy.remote.companion` | `versionCode > 0` | `com.scrcpy.remote.companion/.CompanionService` | `com.scrcpy.remote.companion/.CompanionNotificationListener` | `com.scrcpy.remote.companion/.CompanionLaunchActivity` |

> iOS 端自动授权通知使用权命令：`cmd notification allow_listener <NotificationListenerComponent>`。当第 1 顺位主包与旧包并存时，iOS 端提示端口/套接字冲突并支持 `am force-stop <pkg>` + `pm uninstall <pkg>` 一键清理。

### 2.2 支持的 Service Action（兼容新旧双代）

- **伴生服务（`CompanionService`）**：
  - 启动：`com.fengkaobanli.scrcpylink.action.COMPANION_START`（兼容：`com.fengkaobanli.scrcpycam.action.COMPANION_START`，或 `null` / 空字符串）
  - 停止：`com.fengkaobanli.scrcpylink.action.COMPANION_STOP`（兼容：`com.fengkaobanli.scrcpycam.action.COMPANION_STOP`）
- **虚拟相机前台服务（`RemoteCamForegroundService`）**：
  - 启动：`com.fengkaobanli.scrcpylink.action.START`（兼容：`com.fengkaobanli.scrcpycam.action.START` 或 `null`）
  - 停止：`com.fengkaobanli.scrcpylink.action.STOP`（兼容：`com.fengkaobanli.scrcpycam.action.STOP`）
  - 重启：`com.fengkaobanli.scrcpylink.action.RESTART`（兼容：`com.fengkaobanli.scrcpycam.action.RESTART`）

---

## 3. 套接字命令参考（单连接单请求，以 `\n` 结尾）

每次连入 `localabstract:scrcpy_companion`，服务端读取首行请求，按空白拆分首 token 并转为大写识别以下 6 个命令（其余返回 `HELPER_ERR\tUnknown command: <cmd>\n`）；可选参数形式为 `key=value`（如 `extra_clones=pkg1,pkg2`、`mode=auto`、`size=112`）。

### 3.1 `PING` — 探活与协议协商
- **请求**：`PING\n`
- **响应**：
  ```text
  PONG\t3\t<Build.BRAND>\t<Build.VERSION.SDK_INT>\n
  ```

### 3.2 `LIST [extra_clones=pkg1,pkg2]` — 全量用户、图标包与可启动应用列表
- **请求**：`LIST\n`（可附带 `extra_clones=...` 逗号分隔包名）
- **响应（制表符 `\t` 分隔）**：
  ```text
  HELPER_OK\t3
  USER\t<userId>\t<userName>
  PACK\t<packPackageName>\t<base64(displayName)>\t<isActive: 1|0>
  APP\t<userId>\t<packageName>\t<isSystem: 1|0>\t<activityName>\t<base64(label)>\t<base64(customAlias)>
  HELPER_END
  ```

### 3.3 `ICONS [mode=auto] [size=112] [extra_clones=...]` — 并发流式拉取高清应用图标
- **参数**：`size` 范围钳制在 `48..192`（默认 `112` px）；内部按「分身应用 (`userId != 0`) → 第三方应用 → 系统应用」顺序并发（4 线程）流式输出全部可启动应用图标。
- **响应**：
  ```text
  HELPER_ICONS_BEGIN\t<activePackPkg>\t<base64(activePackLabel)>
  ICON\t<userId>\t<packageName>\t<base64(PNG)>
  ...
  HELPER_ICONS_END
  ```

### 3.4 `SUBSCRIBE` — 实时 JSON-Lines 遥测 / 通知 / 媒体流（长连接）
- **请求**：`SUBSCRIBE\n`
- **推送机制**：
  1. 建立后立即推送完整初始快照（依次为 `permissions`、`telemetry`、`notifications`、`media` 4 行 JSON）；
  2. 通知或媒体状态变更时经 40ms 合并窗口（`EVENT_COALESCE_MS = 40`）立即推送 `notifications` + `media`；
  3. 音量等遥测变更时立即唤醒推送 `telemetry`；
  4. 每 2.5 秒（`SUBSCRIBE_TICK_MS = 2500`）周期刷新 `telemetry`、`media`、`permissions`；
  5. 服务端同时监听客户端读端 EOF，连接断开后立刻退出循环并扣减 `ACTIVE_SUBSCRIBER_COUNT`。

**4 种 JSON-Lines 推送报文格式（每行一个 JSON 对象）**：

1. **`permissions`**（`v1.2.1` 起补充保活与远程相机只读状态，全量字段严格零 `su`）：
   ```json
   {
     "type": "permissions",
     "notification_listener": true,
     "post_notifications": true,
     "ignoring_battery_optimizations": true,
     "remote_cam_running": false,
     "remote_cam_port": 19527,
     "companion_version": 3
   }
   ```
   - `notification_listener` (`Boolean`)：通知使用权（`CompanionNotificationListener`）是否已授予；
   - `post_notifications` (`Boolean`)：Android 13+（API 33+）为 `POST_NOTIFICATIONS` 运行时权限授予态，Android 12 及以下恒为 `true`；
   - `ignoring_battery_optimizations` (`Boolean`)：`PowerManager.isIgnoringBatteryOptimizations(packageName)`；
   - `remote_cam_running` (`Boolean`)：纯内存读取 `ServiceStateBus` 状态，**绝不触发 `su`**；
   - `remote_cam_port` (`Int`)：当前配置的 SCAM TCP 端口（默认 `19527`）；
   - `companion_version` (`Int`)：协议版本 `3`（向后兼容）。
   - 当远程通过 `CMD` 执行 `start_remote_cam` / `stop_remote_cam` 后，服务端会立即唤醒 `SUBSCRIBE` 推送最新 `permissions` 与 `telemetry`。
2. **`telemetry`**：
   ```json
   {
     "type": "telemetry",
     "battery": {
       "percentage": 85,
       "charging": false,
       "plugged": 0,
       "temperature": 31.2,
       "voltage": 4.18,
       "current_ma": -260,
       "battery_saver": false
     },
     "states": {
       "wifi": true,
       "wifi_name": "ExampleWiFi",
       "bluetooth": true,
       "airplane": false,
       "mute": false,
       "rotation_lock": false,
       "screen_on": true
     },
     "volumes": [
       { "stream": "music", "current": 8, "max": 15 },
       { "stream": "ring", "current": 5, "max": 7 },
       { "stream": "notification", "current": 5, "max": 7 },
       { "stream": "alarm", "current": 6, "max": 7 }
     ]
   }
   ```
3. **`notifications`**（最多 30 条，标题截断 200 字符、正文截断 600 字符）：
   ```json
   {
     "type": "notifications",
     "enabled": true,
     "items": [
       {
         "key": "0|com.example.chat|101|null|10234",
         "package": "com.example.chat",
         "app_name": "Chat",
         "title": "New message",
         "text": "Hello",
         "post_time": 1735280000000,
         "ongoing": false,
         "clearable": true
       }
     ]
   }
   ```
4. **`media`**（封面最大边 96px，Base64 上限 24 KiB，带缓存防重复编码）：
   ```json
   {
     "type": "media",
     "active": true,
     "package": "com.example.music",
     "app_name": "Music",
     "title": "Track Name",
     "artist": "Artist",
     "album": "Album",
     "playing": true,
     "position_ms": 42000,
     "duration_ms": 215000,
     "artwork_b64": "<base64-jpeg-or-empty>"
   }
   ```

### 3.5 `CMD <json>` — 远程控制指令
- **请求**：`CMD {"action": "...", ...}\n` 或 `CMD {"op": "...", ...}\n`（服务端同时兼容 `op` 与 `action` 字段，优先读取 `op`，为空则回退 `action`）。
- **既有基础控制 `action` 列表**：

| `action` / `op` | 附加参数 | 行为 |
| --- | --- | --- |
| `media_play_pause` | 无 | 切换媒体播放/暂停 |
| `media_play` | 无 | 媒体播放 |
| `media_pause` | 无 | 媒体暂停 |
| `media_next` | 无 | 下一曲 |
| `media_prev` | 无 | 上一曲 |
| `set_volume` | `stream` (`music`/`ring`/`notification`/`alarm`), `value` (int) | 设置对应音频流音量（自动钳制在 `[min, max]`）并立即唤醒 `telemetry` + `permissions` 订阅推送 |
| `dismiss_notification` | `key` (string) | 通过 `CompanionNotificationListener` 清除单条通知 |
| `clear_all_notifications` | 无 | 清除全部可清除通知 |
| `open_notification_settings` | 无 | 打开系统 `ACTION_NOTIFICATION_LISTENER_SETTINGS` 授权页 |

- **既有指令响应**：
  - 成功：`{"ok":true,"action":"<action>"}\n`
  - 失败：`{"ok":false,"error":"<reason>"}\n`

- **`v1.2.1` 新增受控远程相机指令（安全同进程桥接）**：
  - `RemoteCamForegroundService` 始终保持 `android:exported="false"`，外部第三方 App 无法直接拉起。
  - **严格零 `su` 只读边界**：冷启动、健康检查、遥测采集与 `remote_cam_status` 均**绝不调用 `su`**，仅在收到显式 `start_remote_cam` 时才启动服务。
  - 若严格 Android 12–16 ROM 后台直接拉起 FGS 抛出 `ForegroundServiceStartNotAllowedException` 或后台启动限制异常，服务端签发进程内一次性高熵随机令牌（`SecureRandom` 24 字节，15 秒过期，单次消费即销毁）并通过 `CompanionLaunchActivity` 跳板拉起；外部伪造 extra 无有效进程内令牌将被直接拒绝。

| `op`（兼容 `action`） | 行为 |
| --- | --- |
| `start_remote_cam` | 同进程调用 `RemoteCamForegroundService.start(context)` 启动 TCP 19527 远程相机与震动转发服务；若遇后台 FGS 限制自动走令牌鉴权跳板兜底 |
| `stop_remote_cam` | 同进程调用 `RemoteCamForegroundService.stop(context)` 优雅停止服务（未运行时幂等返回 `ok: true, running: false`） |
| `remote_cam_status` | 纯只读读取内存 `ServiceStateBus` 与只读 `SharedPreferences` 状态，**绝不调用 `su`** |

- **远程相机指令响应 JSON 结构（稳定全字段，同时返回 `op` 与 `action` 以便兼容）**：
  ```json
  {
    "ok": true,
    "op": "start_remote_cam",
    "action": "start_remote_cam",
    "running": true,
    "starting": false,
    "port": 19527,
    "engine": "system_recam",
    "streaming": false,
    "client_connected": false,
    "haptic_enabled": true,
    "lsposed_active": false,
    "launched_via": "direct",
    "error_code": "",
    "error": ""
  }
  ```
  - `engine`：`String`，取值为 `"system_recam"` 或 `"lsposed"`；
  - `starting`：`Boolean`，仅在异步启动已提交但 `ServiceStateBus` 尚未翻转为 `running=true` 时为 `true`；
  - `launched_via`：`String`，取值为 `"direct"` / `"already_running"` / `"launch_activity_trampoline"` / `"trampoline_failed"` / `""`；
  - `error_code`：`String`，成功为 `""`；失败时为 `"fgs_start_blocked"` / `"root_unavailable"` / `"lsposed_inactive"` / `"start_failed"` / `"stop_failed"` / `"invalid_context"`。

### 3.6 `STOP` — 优雅停止伴生服务
- **请求**：`STOP\n`
- **响应**：`BYE\n`（随后关闭套接字、移除前台通知并 `stopSelf()`）

---

## 4. 自我通知防循环规则

`CompanionNotificationListener.isIgnoredSelfPackage(context, pkg)` 会自动忽略以下包名发出的通知，避免伴生服务自身的前台常驻通知被同步回 iOS 形成噪音或循环：
- `com.fengkaobanli.scrcpylink`（当前主包）
- `com.fengkaobanli.scrcpycam`（旧统一包）
- `com.scrcpy.remote.companion`（旧独立伴生包）
- 运行时 `context.getPackageName()` 自身及空包名
