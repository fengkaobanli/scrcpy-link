# 远程相机与触觉震动协议规范（`SCAM v1` + `SCMC v1`）

## 1. 概述

本协议规范定义了 **Scrcpy Link（iOS / iPadOS）** 与 **Scrcpy Link 伴生（`com.fengkaobanli.scrcpylink` · Android Tab 2 Root 增强）** 在单一 TCP 端口（默认 **`19527`**）上复用的两套轻量级二进制协议：

1. **`SCAM v1`**（Magic `"SCAM"`）：iPhone / iPad 向 Android 推送低延迟实时相机视频帧；
2. **`SCMC v1`**（Magic `"SCMC"`）：双向控制与事件推送通道，支持目标应用开闭相机自动跟随（`EVT_CAMERA_STATE 0x10`）以及 Android → iPhone 实时 CoreHaptics 震动同步（`EVT_HAPTIC 0x11`）。

Android 接收端（`RemoteCamServer.kt` + `RemoteCamForegroundService.kt`）支持双虚拟相机引擎：
- **System ReCam（Root 全局模式）**：注入 `cameraserver`（SELinux Enforcing 兼容），通过 `RecamTcpBridge` 转发至 `127.0.0.1:27183`，**完整支持相机推流与 `EVT_HAPTIC (0x11)` 震动同步**；
- **LSPosed 模块模式**：应用作用域 Camera1 / Camera2 Hook，通过 `LoopbackRelayServer`（`127.0.0.1:19528`）提供视频帧、实时预览与空闲物理摄像头旁路（不支持 `EVT_HAPTIC`）。

---

## 2. 传输与端口复用模型

- **传输层**：TCP（IPv4 / IPv6，`TCP_NODELAY = true` 禁用 Nagle 缓冲），所有多字节整数统一采用 **网络字节序（Big-Endian）**。
- **角色与端口**：
  - **Android 端（Server）**：`RemoteCamServer` 监听 `0.0.0.0:19527`（端口可配，支持局域网 `<ANDROID_LAN_IP>:19527` 与 Tailscale `100.x.y.z:19527`）。
  - **iOS 端（Client）**：
    - `RemoteCameraStreamer` 建立 `SCAM` 视频推流连接；
    - `RemoteCameraControlClient` 建立独立的 `SCMC` 控制/震动订阅连接（由 `SCMCControlPolicy.shouldConnect` 管控：只要开启「相机自动跟随」或「震动同步」任一项即保持连接）。
- **协议分流**：接收端读取每条 TCP 连接的前 4 字节 Magic：
  - `0x53 0x43 0x41 0x4D`（`"SCAM"`）→ 路由至视频流解析器；
  - `0x53 0x43 0x4D 0x43`（`"SCMC"`）→ 路由至双向控制/事件分发器。
- **生命周期与旁路**：`SCAM` 连接断开或连续 `IDLE_TIMEOUT_MS = 3000 ms` 无帧时，Android 端立即退出虚拟画面并毫秒级恢复实体物理摄像头。

---

## 3. `SCAM v1` 视频帧协议

### 3.1 固定 20 字节大端帧头 + 可变负载

```text
 0                   1                   2                   3
 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                    Magic ("SCAM" = 0x5343414D)                |  Bytes 0..3
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|    version    |     codec     |     flags     | rot_quarters  |  Bytes 4..7
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|             width             |            height             |  Bytes 8..11
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                            pts_ms                             |  Bytes 12..15
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                          payload_len                          |  Bytes 16..19
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                        payload bytes ...                      |  Bytes 20..(20+payload_len-1)
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

### 3.2 字段定义

| 偏移 | 长度 | 类型 | 字段名 | 说明 |
| --- | --- | --- | --- | --- |
| `0..3` | 4 B | ASCII | `magic` | 固定 `"SCAM"`（`0x53, 0x43, 0x41, 0x4D`） |
| `4` | 1 B | `uint8` | `version` | 协议版本，必须为 `0x01` |
| `5` | 1 B | `uint8` | `codec` | 负载编码类型（见下表） |
| `6` | 1 B | `uint8` | `flags` | 帧属性位掩码（见下表） |
| `7` | 1 B | `uint8` | `rotation_quarters` | 顺时针旋转 90° 步数：`0`=0°、`1`=90°、`2`=180°、`3`=270° |
| `8..9` | 2 B | `uint16` BE | `width` | 图像宽度（像素；Heartbeat 帧为 `0`） |
| `10..11` | 2 B | `uint16` BE | `height` | 图像高度（像素；Heartbeat 帧为 `0`） |
| `12..15` | 4 B | `uint32` BE | `pts_ms` | 单调递增呈现时间戳（毫秒，模 $2^{32}$ 回绕） |
| `16..19` | 4 B | `uint32` BE | `payload_len` | 负载字节数，合法范围 **`0 .. 16_777_216`（16 MiB）**（与 `RemoteCameraProtocol.swift`、`ScamProtocol.kt` 严格一致） |
| `20..` | `payload_len` B | bytes | `payload` | 编码负载（`payload_len == 0` 时省略） |

### 3.3 `codec` 取值（Byte 5）

| 值 | 名称 | 说明 |
| --- | --- | --- |
| `0x01` | **H.264 Annex-B** | 以 4 字节起始码 `00 00 00 01` 分隔的原始 H.264 NAL 单元 |
| `0x02` | **JPEG** | 完整单帧 JPEG 图像（`FF D8 ... FF D9`），兼容兜底（~15 fps） |
| `0x03` | **RAW NV12** | 无压缩紧密排列 NV12（`width * height * 3 / 2` 字节，无行对齐填充） |
| `0x04` | **H.265 / HEVC Annex-B** | 以 `00 00 00 01` 分隔的原始 HEVC NAL 单元，全 I 帧（All-Intra，无 B 帧） |
| `0x7F` | **Heartbeat** | 保活心跳帧，`payload_len` 必须为 `0` |

### 3.4 `flags` 位掩码（Byte 6）

| Bit | 掩码 | 名称 | 说明 |
| --- | --- | --- | --- |
| 0 | `0x01` | `is_keyframe` | 关键帧（H.264/HEVC IDR、独立 JPEG 或 RAW 帧） |
| 1 | `0x02` | `is_config` | 仅包含解码器参数集（如 SPS/PPS/VPS） |
| 2 | `0x04` | `mirror_horizontal` | 指示接收端水平镜像（如前置摄像头） |
| 3..7 | `0xF8` | Reserved | v1 置 `0`，解析器忽略未知高位 |

---

## 4. 编码负载与传输模式规范

iOS 端 `RemoteCameraTransferMode`（`RemoteCameraProtocol.swift`）提供以下传输模式（支持 `720p` = `1280×720` 与 `1080p` = `1920×1080`）：

### 4.1 H.265 / HEVC All-Intra（`codec = 0x04`，推荐）
- 每个 NAL 单元前缀 4 字节 Annex-B 起始码 `00 00 00 01`；
- 每帧均为独立关键帧（无 B 帧、无 P 帧参考链），关键帧前必须紧邻附带 `VPS` + `SPS` + `PPS`，且置位 `flags` bit 0 (`is_keyframe`)；
- 目标码率：`720p` 约 **16 Mbps**，`1080p` 约 **22 Mbps**（`VideoToolbox` `RealTime = true`、`AllowFrameReordering = false`）。

### 4.2 H.264 Annex-B（`codec = 0x01`）
- **H.264 全 I 帧（`h264_all_intra`，默认）**：每帧均为 IDR 关键帧并在同一负载内前置 `SPS (NAL 7)` + `PPS (NAL 8)`，目标码率 `720p` **20 Mbps** / `1080p` **28 Mbps**；
- **H.264 高清低延迟（`h264_high_bitrate`）**：短 GOP（15 帧关键帧间隔，无 B 帧），目标码率 `720p` **12 Mbps** / `1080p` **16 Mbps**，适合省带宽/抗抖动场景；
- 建连成功与每次 TCP 重连后必须立即强制输出 IDR 关键帧。

### 4.3 RAW NV12（`codec = 0x03`）
- 无压缩紧密排列 NV12 像素缓冲（先 Y 平面 `W × H` 字节，后交错 UV 平面 `W × H / 2` 字节，零 stride padding）；
- `width` 与 `height` 必须均为 `>= 2` 的偶数，且 `payload_len` 必须精确等于 `width * height * 3 / 2`（例如 `1280×720` 为 `1_382_400` B，`1920×1080` 为 `3_110_400` B，均在 `16 MiB` 上限内）。

### 4.4 JPEG（`codec = 0x02`）与 Heartbeat（`codec = 0x7F`）
- **JPEG**：单帧自包含 JPEG（约 15 fps），建议每帧置位 `is_keyframe`，用于极端设备兼容兜底。
- **Heartbeat**：若过去 **1000 ms** 无视频帧发送则发送心跳包，`width = 0`、`height = 0`、`flags = 0`、`rotation_quarters = 0`、`payload_len = 0`。

---

## 5. 背压、重连与校验规则

- **Drop-oldest 背压**：发送端禁止无限积压未发送帧队列；TCP 发送阻塞时最多保留 1 个待发槽位并优先保留关键帧，确保端到端最低延迟。
- **指数退避重连**：瞬时网络错误采用有界指数退避（如 `0.5s → 1s → 2s → 4s → 5s`）。
- **严格校验**：双方解析器遇到以下情形必须拒绝帧：
  - 帧头不足 20 字节、`magic != "SCAM"`、`version != 0x01`；
  - `codec` 不属于 `{0x01, 0x02, 0x03, 0x04, 0x7F}`；
  - `rotation_quarters > 3`（发送校验）或 `payload_len > 16_777_216`；
  - `codec == 0x7F` 且 `payload_len != 0`；
  - `codec == 0x03` 且宽高非正偶数或 `payload_len != width * height * 3 / 2`。

---

## 6. `SCMC v1` 双向控制与震动同步协议（端口 `19527` 复用）

`SCMC v1` 与 `SCAM v1` 复用同一 TCP 端口，所有字段为 **Big-Endian**，单条消息最大负载上限 `maxPayloadByteCount = 4096` 字节。

### 6.1 公共 8 字节帧头

| 偏移 | 长度 | 类型 | 字段名 | 说明 |
| --- | --- | --- | --- | --- |
| `0..3` | 4 B | ASCII | `magic` | 固定 `"SCMC"`（`0x53, 0x43, 0x4D, 0x43`） |
| `4` | 1 B | `uint8` | `version` | 固定 `0x01` |
| `5` | 1 B | `uint8` | `type` | 消息类型（见下表） |
| `6..7` | 2 B | `uint16` BE | `payload_len` | 后续负载字节数（控制命令为 `0`，事件帧为 `12` / `0x000C`） |

### 6.2 消息类型（Byte 5）

| 值 | 名称 | 方向 | 负载长度 | 说明 |
| --- | --- | --- | ---: | --- |
| `0x01` | `CMD_SUBSCRIBE` | iOS → Android | `0` | 订阅相机状态与震动事件（建连后首包） |
| `0x02` | `CMD_PING` | 双向 | `0` | 控制通道保活探测 |
| `0x03` | `CMD_PONG` | 双向 | `0` | 保活响应 |
| `0x10` | `EVT_CAMERA_STATE` | Android → iOS | `12` | Android 目标应用相机状态变更事件（总长 20 B） |
| `0x11` | `EVT_HAPTIC` | Android → iOS | `12` | Android 触觉震动同步事件（总长 20 B，仅 System ReCam 模式） |

### 6.3 `EVT_CAMERA_STATE`（`type = 0x10`，固定 20 字节）

| 偏移 | 长度 | 类型 | 字段名 | 说明 |
| --- | --- | --- | --- | --- |
| `0..7` | 8 B | header | SCMC Header | `magic="SCMC"`, `version=0x01`, `type=0x10`, `payload_len=12` |
| `8` | 1 B | `uint8` | `state` | `0 = IDLE`（空闲旁路）、`1 = BACK_ACTIVE`（后摄活跃）、`2 = FRONT_ACTIVE`（前摄活跃） |
| `9` | 1 B | `uint8` | `flags` | Bit 0 (`0x01`) = `filtered_applied` |
| `10..11` | 2 B | `uint16` BE | `target_width` | Android 目标应用请求的采集宽度 |
| `12..13` | 2 B | `uint16` BE | `target_height` | Android 目标应用请求的采集高度 |
| `14..15` | 2 B | `uint16` BE | `active_streams` | 当前活跃虚拟相机流数量 |
| `16..19` | 4 B | `uint32` BE | `seq` | 单调递增事件序号 |

### 6.4 `EVT_HAPTIC`（`type = 0x11`，固定 20 字节）

基于双端实现 `ScmcHapticProtocol.kt` 与 `RemoteCameraProtocol.swift` / `RemoteHapticPlayer.swift`：

| 偏移 | 长度 | 类型 | 字段名 | 说明 |
| --- | --- | --- | --- | --- |
| `0..7` | 8 B | header | SCMC Header | `magic="SCMC"`, `version=0x01`, `type=0x11`, `payload_len=12` |
| `8` | 1 B | `uint8` | `kind` | `0x00 = STOP`（停止连续震动）、`0x01 = TRANSIENT`（瞬态点按震动）、`0x02 = CONTINUOUS`（持续震动） |
| `9` | 1 B | `uint8` | `intensity` | 震动强度 `0..255`（归一化为 `0.0..1.0`；`STOP` 时固定为 `0`） |
| `10` | 1 B | `uint8` | `sharpness` | 震动锐度 `0..255`（归一化为 `0.0..1.0`；`STOP` 时固定为 `0`） |
| `11` | 1 B | `uint8` | `usage` | 场景分类：`0=UNKNOWN`、`1=TOUCH`、`2=IME`、`3=NOTIFICATION`、`4=RINGTONE`、`5=ALARM`、`6=MEDIA` |
| `12..13` | 2 B | `uint16` BE | `duration_ms` | 持续时长 `0..5000` ms（`STOP` 时固定为 `0`） |
| `14..15` | 2 B | `int16` BE (signed) | `effect_id` | Android 系统预设震动效果 ID（无对应效果或 `STOP` 时为 `-1` / `0xFFFF`） |
| `16..19` | 4 B | `uint32` BE | `seq` | 单调递增事件序号 |
