# AstraCast（星穹映界）改动变更文档

> **适用仓库**：`D:\gemini_workspace\project_ULTRAscreensharer`  
> **变更日期**：2026-12-19  
> **变更背景**：为接入 **King of Astrodium 3rd（KOA 3rd）** AstroDX 锦标赛直播平台，对 AstraCast 服务端（Go + Pion WebRTC SFU）与跨平台客户端（Flutter Windows / Android / iOS）进行了 **音视频双轨同步转发**、**固定房间号自动建房/入房** 以及 **实时房间聊天与赛场指令支持** 三大核心升级。

---

## 一、变更总览

本次共修改 **9 个既有源码文件**、新增 **1 个组件文件**（总计 `+1,425 / -58` 行），并重新构建了 Windows/Linux 服务端内核与 Windows 桌面客户端。所有改动均保持 **100% 向后兼容** 旧版客户端（无音频轨道的旧客户端或纯视频原生推流仍可正常秒开）。

### 文件变更清单

| 模块 | 文件路径 | 变更类型 | 变更行数 | 核心职责 |
| :--- | :--- | :---: | :---: | :--- |
| Go 协议层 | `server/internal/protocol/messages.go` | 修改 | `+50 / -8` | 扩展固定房间码、音轨元数据、房间聊天消息与历史快照 |
| Go SFU 引擎 | `server/internal/sfu/engine.go` | 修改 | `+139 / -7` | 新增 WebRTC 音频轨（Opus 48kHz）零转码转发与同源 `MediaStream` 捆绑 |
| Go 信令中心 | `server/internal/signaling/hub.go` | 修改 | `+210 / -16` | 新增 `room.join_or_create`、`preferredCode`、音轨状态广播与房间聊天室 |
| Go 端到端测试 | `server/internal/signaling/e2e_fanout_test.go` | 修改 | `+226` | 新增音视频双轨 SFU 零转码转发与同源流 ID 端到端验证 |
| Go 信令测试 | `server/internal/signaling/hub_test.go` | 修改 | `+59` | 新增房间聊天实时广播与晚加入成员 `chatHistory` 同步测试 |
| Android 权限 | `app/android/app/src/main/AndroidManifest.xml` | 修改 | `+2` | 补充 `RECORD_AUDIO` 与 `MODIFY_AUDIO_SETTINGS` 权限 |
| Flutter 模型 | `app/lib/core/models/astra_models.dart` | 修改 | `+45` | 新增 `RoomChatMessage` 数据模型并扩展 `RoomSnapshot.chatHistory` |
| Flutter 控制器 | `app/lib/core/rtc/astracast_controller.dart` | 修改 | `+75 / -5` | 新增音频采集开关与降级保护、房间聊天收发、未读计数与房间切换清理 |
| Flutter 聊天组件 | `app/lib/features/room/room_chat_panel.dart` | **新增** | `+375` | 深空玻璃拟态星域聊天室、区分自己/他人/机器人气泡、赛场快捷指令条 |
| Flutter 房间主视图 | `app/lib/features/room/room_workspace_view.dart` | 修改 | `+302 / -31` | 桌面端右侧「成员/聊天」双标签切换 + Rail 快捷按钮；移动端底部弹出聊天抽屉 |

---

## 二、Go 服务端详细改动（`server/`）

### 1. 信令协议扩展（`server/internal/protocol/messages.go`）
- **固定房间码支持**：`RoomCreateRequest` 新增可选字段 `preferredCode`（4~12 位字母数字，若未被占用则直接使用，方便赛事使用固定房间码如 `KOA3RD` / `KOAPGM`）。
- **音频轨道元数据**：`StreamInfo` 与 `PublishStartRequest` 新增：
  - `hasAudio` (`bool`)：标识该推流是否包含同步音频轨；
  - `audioCodec` (`string`)：音频编码 MIME（如 `audio/opus`）。
- **房间实时聊天与历史记录**：
  - `RoomSnapshot` 新增 `chatHistory` (`[]ChatMessage`)，成员加入房间时立即同步最新聊天上下文；
  - 新增 `ChatSendRequest`：包含 `text`、`clientMsgId`、`isSystem`、`side`（`RED` / `BLUE` / `SYSTEM`）、`displayName`；
  - 新增 `ChatMessage`：包含 `id`、`roomCode`、`senderPeerId`、`senderName`、`senderPlatform`、`isSystem`、`side`、`text`、`timestampMs`。

### 2. WebRTC SFU 音视频双轨同步转发（`server/internal/sfu/engine.go`）
- **原状限制**：此前 `HandlePublisherOffer` 的 `pc.OnTrack` 仅转发 `webrtc.RTPCodecTypeVideo`，音频轨道会被直接忽略。
- **本次升级**：
  - 在 `Stream` 结构体中新增 `audioRtpTrack`、`expectAudio`、`audioReadyCh`、`audioReadySet` 与回调 `OnAudioReady`。
  - **主动 SDP 探测**：新增辅助函数 `sdpHasActiveAudio(sdp)`，在协商推流 Offer 时检测是否声明了有效音频媒体段（非 `a=inactive` / `a=recvonly`），标记 `expectAudio = true`。
  - **同源 StreamID 音画同步转发**：当远端 `audio` 轨道抵达时，创建 `TrackLocalStaticRTP("audio-"+s.ID, "astracast-"+s.ID)`，与视频轨 `TrackLocalStaticRTP("video-"+s.ID, "astracast-"+s.ID)` **共享完全一致的 `MediaStream ID`**，以零转码循环直转 Opus RTP 包。浏览器和 WebRTC 订阅端据此可直接使用 RTCP SR 时间戳实现单流音画严格对齐。
  - **订阅端智能双轨打包**：`CreateSubscriberOffer` 在视频轨就绪后，若 `expectsAudio()` 为真则最多等待 `1500ms`（`waitAudioTrackTimeout`）让音频轨同步就绪，随后将视频与音频双轨打包进同一次 SDP Offer 下发给观众，并起独立 goroutine 排空音频 `RTPSender` 的 RTCP 缓冲以防阻塞；超时或纯视频推流则立刻仅下发视频轨，绝不卡死。
  - **类型安全修复**：修复了 `localTrack()` 与 `localAudioTrack()` 的 Go typed-nil interface 边界问题（无音频轨时严格返回 `nil` 接口值而非 `(*TrackLocalStaticRTP)(nil)`），保证 `native_ingest` 等纯视频模式零 panic。

### 3. 信令 Hub 扩展（`server/internal/signaling/hub.go`）
- **新增 `room.join_or_create` 指令**：若目标房间码不存在则自动创建并加入，若已存在则直接鉴权加入；解决比赛导播端、机器人与选手启动顺序不固定导致的 `room_not_found` 问题。
- **新增 `updateStreamAudio` 回调**：当 SFU 检测到推流音频轨真正就绪后，自动更新 `StreamInfo.HasAudio = true` 与 `AudioCodec` 并向全房间广播最新 `room.state`。
- **新增 `chat.send` 处理器与内存聊天历史**：
  - 限制单条消息最大长度 400 字符、单房间最多缓存最近 100 条聊天记录（FIFO 滚动淘汰）；
  - 广播 `chat.message` 给房间内所有在线成员，并向发送者返回 `chat.ack`；
  - 支持外部裁判机器人（`isSystem: true`）附带 `side` 阵营标识与自定义系统署名发送结构化回执。

---

## 三、Flutter 三端客户端详细改动（`app/`）

### 1. 音频采集配置与权限（`AndroidManifest.xml` / `astracast_controller.dart`）
- Android 清单新增 `android.permission.RECORD_AUDIO` 与 `android.permission.MODIFY_AUDIO_SETTINGS`。
- `AstraCastController` 新增 `bool captureAudio = true`：
  - 在 Android 与 Windows WebRTC 屏幕共享路径中，将 `getDisplayMedia` 约束的 `'audio'` 改为跟随 `captureAudio`；
  - **优雅降级保护**：若目标设备或系统拒绝共享音频轨道导致 `getDisplayMedia` 抛错，自动回退为 `'audio': false` 重试，确保推流流程绝不中断；
  - 成功获取 `audioTrack` 时一并调用 `pc.addTrack(audioTrack, mediaStream)`，并在 `stream.publish.start` 中上报 `hasAudio: true` 与 `audioCodec: 'audio/opus'`。

### 2. 数据模型与状态控制（`astra_models.dart` / `astracast_controller.dart`）
- 新增不可变模型 `RoomChatMessage`（含 `id`、`roomCode`、`senderPeerId`、`senderName`、`senderPlatform`、`isSystem`、`side`、`text`、`timestampMs`）。
- `RoomSnapshot` 解析 `chatHistory` 字段，进入房间或重连时自动恢复上下文聊天。
- `AstraCastController` 新增：
  - 状态：`chatMessages`、`unreadChatCount`、`isChatVisible`；
  - 方法：`sendChatMessage(String rawText)`、`setChatVisibility(bool visible)`（打开聊天面板自动清零未读计数）；
  - 信令监听：处理 `chat.message` 去重追加（客户端上限保留 150 条）并触发未读计数；离开房间 `leaveRoom()` 时自动清空聊天记录与未读数。

### 3. 星域聊天室与赛场指令 UI（`room_chat_panel.dart` / `room_workspace_view.dart`）
- **新增组件 `RoomChatPanel`**：
  - 延续 AstraCast 深空星云暗色玻璃风格（`AstraColors`）；
  - 顶部内置 4 个赛场快捷指令芯片：`!pool 图池`（点击直发）、`!status 赛况`（点击直发）、`!ban 禁用`（点击预填 `!ban ` 等待输入编号/曲名）、`!help`（点击直发）；
  - 差异化气泡渲染：自己靠右星光青气泡、他人靠左星云灰气泡、命令文本金色高亮、`KOA 裁判机器人` 等系统回执按 `RED` / `BLUE` / `SYSTEM` 阵营配色全宽横幅展示，支持文本选中复制与自动滚动到底部。
- **跨端响应式集成（`RoomWorkspaceView` 升级为 `StatefulWidget`）**：
  - **Windows / 宽屏桌面端（`width >= 920`）**：
    - 左侧导航栏（Rail）新增带未读角标的 `💬 星域聊天与赛场指令` 快捷按钮；
    - 右侧抽屉宽度由 `286` 微调至 `312`，顶部新增「成员 (`N`) / 聊天指令（未读红点）」双标签无缝切换，不遮挡中央 1080p60 观影区。
  - **Android / iOS 移动端**：
    - 底部悬浮操作栏在「发起本机屏幕投映」右侧新增「💬 聊天/Ban」按钮（带未读红点角标）；
    - 点击弹出占屏高 72%、自动避让软键盘的深空玻璃拟态底部抽屉，方便选手在手机端快速执行 `!pool` / `!ban` 操作。

---

## 四、测试验证与构建产物

### 1. 自动化测试结果
- **Go 服务端单元测试与端到端测试（`go test -v ./...`）**：全部通过
  - `TestTCPIngestRoundTripAndKeyframeSignal` — PASS
  - `TestMultiViewer1080p60Fanout` — PASS（3 端并发 H.264 60fps 扇出）
  - `TestWebRTCAudioVideoDualTrackFanout` (**新增**) — PASS（验证 H.264 视频 + Opus 48kHz 立体声音频双轨转发与共享 `MediaStream ID`）
  - `TestRoomLifecycleAndNativeIngestFanout` — PASS
  - `TestWaitForIngestAndDetachedMobileBroadcast` — PASS
  - `TestRoomChatAndHistorySync` (**新增**) — PASS（验证 `chat.send` 广播及晚入房成员自动获取 `chatHistory`）
- **Flutter 静态分析与组件测试**：
  - `flutter analyze` — `No issues found!`（0 error / 0 warning）
  - `flutter test` — `8/8 All tests passed!`

### 2. 已重新编译的二进制产物

| 产物 | 路径 | 大小 | 用途 |
| :--- | :--- | :---: | :--- |
| Windows SFU 核心 | `server/bin/astracast-core.exe` | 16.13 MB | Windows 本地/ZeroTier 主机及 KOA 3rd 后台一键启停 |
| Linux 云端中继 SFU | `server/bin/astracast-core-linux-amd64` | 15.93 MB | 部署至公网 Linux 云服务器的中继模式二进制 |
| Windows 桌面客户端 | `app/build/windows/x64/runner/Release/astracast.exe` | Release 目录完整包 | 含最新星域聊天室、赛场指令条及同步更新的内嵌 `astracast-core.exe` |

---

## 五、部署与使用注意事项

1. **云服务器更新**：直接用 `server/bin/astracast-core-linux-amd64` 替换云服务器上的旧二进制（或在 `deploy/` 下重新执行 `docker compose build && docker compose up -d`）即可同时开启音视频双轨转发与房间聊天。
2. **移动端重新打包**：本次已完成 Android 权限与三端 Flutter 代码改动且单测通过，Windows 桌面版已打包就绪；如需将聊天室与音频采集更新下发给 Android/iOS 选手，按仓库既有流程执行 `.\scripts\build_all.ps1` 或通过 GitHub Actions（`.github/workflows/build-all.yml`）产出最新 APK / IPA 即可。
3. **赛事指令身份对应**：配合 KOA 3rd 房间机器人使用 `!ban` / `!pick` 时，请提示参赛选手将 AstraCast 设置中的「星航员代号（显示名称）」修改为其在 KOA 3rd 平台的注册昵称或参赛编号（如 `A-001`），以便机器人自动核验战队归属与 Ban 选轮次。
