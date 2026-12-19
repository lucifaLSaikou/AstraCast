# AstraCast（星穹映界）

> **跨平台高性能 1080p60fps 屏幕共享软件** — 支持 **Windows / Android / iOS** 三端发起共享与观看，融合 **主机直连 + 独立中继双模 SFU 架构**（参考 Discord Go Live 单流扇出机制）与 **宇宙星空（Astra）美学设计系统**。

---

## 核心特性

- **逼近 1080p @ 60fps 硬件加速管线**：
  - **Windows 原生 C++20 引擎**（`native/windows_capture`）：DXGI Desktop Duplication 全显示器捕获 + `PrintWindow(PW_RENDERFULLCONTENT)` 单窗口捕获 + D3D11 GPU VideoProcessor 色彩缩放 + **Media Foundation 硬件编码器（自动启用 NVIDIA NVENC / Intel QSV / AMD AMF）**，实测 RTX 4060 上 **1080p 60.0 fps · 单帧编码 ~1.6 ms**。
  - **Android 端**（`app/android`）：`MediaProjection` + `MediaCodec` 硬件编码 + 完整适配 Android 14/15 `foregroundServiceType="mediaProjection"` 前台保活服务。
  - **iOS 端**（`app/ios/AstraBroadcastExtension`）：严格控制内存 < 25 MB 的纯 Swift `ReplayKit` 广播上传扩展 + App Group Unix Socket + `VideoToolbox` 硬件编码。
- **混合双模组网（主机直连 + 独立中继 SFU）**：
  - **本地主机模式（零额外服务器）**：Windows 端一键创建星域房间，自动拉起内嵌的 Go 轻量级 Pion WebRTC SFU（`astracast-core`），局域网 UDP `:47777` 自动发现主机（星域雷达），支持 6 位星域邀请码与二维码扫码接入。
  - **独立中继模式（跨公网多人）**：同一份 `astracast-core` 可单命令或 Docker Compose 部署至云服务器，房主仅需上传 1 路视频流，由 SFU 内存级零转码分发给所有观众。
- **宇宙星空（Astra）三端定制 UI**：
  - 自定义 GLSL 实时深空星云与视差星空片元着色器（`app/shaders/astra_nebula.frag`），在进入 1080p60 推流或观影时自动开启 **Eco Shader 休眠模式**，把 GPU 算力 100% 留给编解码。
  - Windows 桌面端采用类 Discord 三栏「星舰指挥台」布局与深空暗色原生标题栏；移动端采用竖屏星域大厅 + 横屏全屏影院 + **双指 4.5x 无级缩放与拖动**。

---

## 仓库目录结构

```text
project_ULTRAscreensharer/
├── server/                      # Go + Pion WebRTC v4 轻量 SFU、信令与局域网发现 (astracast-core)
├── native/windows_capture/      # Windows C++20 DXGI + D3D11 + NVENC/MFT 硬件捕获编码 DLL 与压测工具
├── app/                         # Flutter 三端统一客户端 (Windows / Android / iOS)
│   ├── shaders/                 # GLSL 宇宙星云着色器
│   ├── lib/                     # Astra 设计系统、信令/WebRTC 控制、FFI 桥接与响应式页面
│   ├── windows/                 # Windows 深空标题栏定制与自动打包规则
│   ├── android/                 # Kotlin MediaProjection 前台保活服务与权限配置
│   └── ios/                     # Swift AppDelegate + AstraBroadcastExtension (ReplayKit)
├── deploy/                      # 独立中继 SFU Dockerfile 与 Docker Compose (含可选 Coturn)
├── scripts/                     # 工作区便携工具链环境脚本与一键构建脚本
└── .github/workflows/           # Windows / Android / iOS (macOS) / Server 自动 CI 构建
```

---

## 快速开发与构建指南

所有便携工具链均位于工作区 `.tools/` 目录内，加载环境变量后即可在 PowerShell 中直接开发：

```powershell
# 1. 加载工作区工具链环境变量 (Go / Flutter / JDK 17 / Android SDK / CMake / Ninja)
. .\scripts\env.ps1

# 2. 一键构建全部组件 (Go Core + Windows C++ DLL + Windows Release + Android APK)
powershell -ExecutionPolicy Bypass -File .\scripts\build_all.ps1
```

### 单独运行各模块

- **Windows 1080p60 硬件编码基准测试**：
  ```powershell
  .\native\windows_capture\build\astracast_capture_bench.exe --seconds 5 --width 1920 --height 1080 --fps 60 --bitrate 10000
  ```
- **独立启动云端中继 SFU（Linux / Docker）**：
  ```bash
  cd deploy
  ASTRA_PUBLIC_IP=<你的公网IP> docker compose up -d
  # 如需同时开启 Coturn TURN 中继穿透严格防火墙：
  ASTRA_PUBLIC_IP=<你的公网IP> docker compose --profile turn up -d
  ```
- **iOS 真机编译说明（macOS Xcode）**：
  1. 在 macOS 上执行 `cd app && flutter pub get && flutter build ios --release --no-codesign` 或使用 GitHub Actions（`.github/workflows/build-all.yml`）。
  2. 若需在真机启用全系统 ReplayKit 录屏，在 Xcode 打开 `app/ios/Runner.xcworkspace`，添加一个 **Broadcast Upload Extension** Target 命名为 `AstraBroadcastExtension`（Bundle ID：`com.astracast.astracast.AstraBroadcastExtension`），指向已准备好的 `app/ios/AstraBroadcastExtension/SampleHandler.swift`、`Info.plist` 与 `AstraBroadcastExtension.entitlements`，并为 Runner 与 Extension 开启相同的 App Group：`group.com.astracast.shared`。
