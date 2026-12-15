<div align="center">

<img src="ios/SportCamera/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="96" height="96" alt="LeapCam App Icon" />

# LeapCam · 跃影相机

**面向运动与赛事拍摄的 iOS 回溯录像相机 · 离线声纹声控 · 局域网无损直传**

*A sports-focused iOS rollback camera with pre-recording, offline Chinese voiceprint control, highlight markers, and lossless LAN transfer.*

<p>
  <a href="https://github.com/yzwgp2006/LeapCam/releases"><img src="https://img.shields.io/github/v/release/yzwgp2006/LeapCam?style=flat-square&color=4ee0c6&labelColor=0e171f&label=Release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/Platform-iOS%2017%2B%20(iPhone)-0e171f?style=flat-square&logo=apple&logoColor=4ee0c6" alt="iOS 17+" />
  <img src="https://img.shields.io/badge/Swift-SwiftUI%20%7C%20AVFoundation%20%7C%20CoreML-0e171f?style=flat-square&logo=swift&logoColor=4ee0c6" alt="Swift" />
  <img src="https://img.shields.io/badge/Transfer-LAN%20HTTP%20v2%20%7C%20Bonjour-0e171f?style=flat-square&color=15222d" alt="LAN Transfer" />
  <a href="https://github.com/yzwgp2006/LeapCam-Studio"><img src="https://img.shields.io/badge/Companion-LeapCam%20Studio-4ee0c6?style=flat-square&labelColor=0e171f" alt="Companion" /></a>
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-Apache%202.0-4ee0c6?style=flat-square&labelColor=0e171f" alt="Apache-2.0 License" /></a>
</p>

<p>
  <a href="https://github.com/yzwgp2006/LeapCam/releases">
    <img src="https://img.shields.io/badge/%E2%AC%87%EF%B8%8F%20%E4%B8%8B%E8%BD%BD%E6%9C%80%E6%96%B0%E7%89%88%20iOS%20%E5%AE%89%E8%A3%85%E5%8C%85%20(.ipa)-GitHub%20Releases-4ee0c6?style=for-the-badge&labelColor=0e171f" alt="前往 GitHub Releases 下载最新版 iOS 安装包" />
  </a>
</p>

[📦 下载安装包](#-下载安装包) •
[界面预览](#-界面预览) •
[核心特性](#-核心特性) •
[双端协作](#-双端协作流程) •
[快速开始](#-快速开始) •
[项目结构](#-项目结构) •
[平台边界](#-平台支持与边界说明) •
[致谢与许可](#-致谢与开源许可)

</div>

---

## 为什么做 LeapCam？

拍摄篮球、足球、羽毛球、网球等运动场景时，最常见的两个痛点是：

1. **全程长录占爆存储、事后翻片极其痛苦；想等精彩瞬间发生再按录制又已经来不及。**
2. **拍完几十段 1080p/4K 60fps 原片，AirDrop 经常中断、数据线导片繁琐，传完还分不清哪些已经传到电脑。**

**LeapCam（跃影相机）** 围绕「**不漏拍精彩 + 拍完即传电脑**」打造：平时在后台循环缓存触发前数秒至 2 分钟画面，精彩发生后再按下快门或说出语音口令，即可把“触发前 + 触发后”无缝封装成完整原片；录制过程中一键打精彩标记，回到媒体库扫码即可通过局域网无损直传至配套电脑端 **[LeapCam Studio](https://github.com/yzwgp2006/LeapCam-Studio)**。

---

## 📦 下载安装包

> [!TIP]
> **直接获取已编译好的 iOS 安装包（`.ipa`）**：前往 👉 **[GitHub Releases 页面下载最新版本](https://github.com/yzwgp2006/LeapCam/releases)**（选择最新版本的 `Assets` → `LeapCam-ios-*-unsigned.ipa`）。

- **方式一：使用自签工具安装 `.ipa`（无需 Xcode）**
  下载 Release 中的未签名 `.ipa` 后，可使用 [Sideloadly](https://sideloadly.io/)、[AltStore](https://altstore.io/)、[SideStore](https://sidestore.io/) 或 TrollStore 通过个人免费 Apple ID 重签安装到 iPhone（iOS 17+）。
- **方式二：使用 Xcode 源码编译安装**
  有 Mac 的开发者可直接按下方 [快速开始](#-快速开始) 在 Xcode 中切换自己的 Team 后一键运行到真机。

---

## 📸 界面预览

<table>
  <tr>
    <td align="center" width="33.3%">
      <img src="docs/images/camera-view.png" alt="相机取景与回溯录像" width="240" /><br />
      <sub><b>全屏取景 · 回溯预录 · AE/AF 锁定 · 精彩标记</b></sub>
    </td>
    <td align="center" width="33.3%">
      <img src="docs/images/media-library.png" alt="媒体库与已传状态" width="240" /><br />
      <sub><b>私有媒体库 · 连接状态 · 已传标记与选未传</b></sub>
    </td>
    <td align="center" width="33.3%">
      <img src="docs/images/transfer-detail.png" alt="局域网无线直传进度" width="240" /><br />
      <sub><b>局域网无损直传 · ETag 秒级复用 · 一键取消</b></sub>
    </td>
  </tr>
</table>

---

## ✨ 核心特性

### 🎬 回溯预录制与专业拍摄
- **循环回溯缓存（Pre-Record）**：支持禁用 / `5 秒` / `10 秒` / `15 秒` / `30 秒` / `1 分钟` / `2 分钟` 预录制，环形分段落盘并实时显示缓冲就绪进度。
- **实时精彩打点（Highlight Markers）**：录制期间一键记录精确时间戳，回看时支持**零容差精准跳转**，并随原片元数据同步传至电脑端。
- **全屏「静速」专业取景器**：
  - `0.5×` 超广角 / `1×` 主摄切换并持久化记忆焦段；
  - `720p / 1080p / 4K` 与 `24 / 30 / 60 fps` 硬件能力自适应；
  - AE/AF 对焦与曝光锁定（自动区分主摄全锁与定焦超广角曝光锁）、九宫格、重力水平仪、补光灯、运动防抖；
  - 支持音量键（`音量 +` 开始 / `音量 -` 停止）、自动停止定时、0.8 秒长按防误触操作锁、以及前台极暗黑屏省电模式。
- **异常中断自动恢复**：录制意外中断时基于原子恢复清单自动修复完整分段，不丢已录素材。

### 🎙️ 离线中文语音与声纹验证
- **纯本地中文语音口令**：可自定义开始/停止口令，离线运行、仅在相机前台生效，内置短口令与冲突校验。
- **机主声纹绑定**：内置 `FluidAudio` + `WeSpeaker` CoreML 模型，录入 5 条样本后仅响应机主本人声音，彻底避免球场旁人误触发；仅本地保存受保护的声纹向量，不留存原始录音。

### 📡 极速局域网无线传输（零云端 · 原片无损）
- **4 种灵活传输方式**：
  1. **扫码直连上传**：扫描电脑端 [LeapCam Studio](https://github.com/yzwgp2006/LeapCam-Studio) 二维码，一次性校验自动信任并立刻开始向目标合辑子目录传输；
  2. **已信任电脑一键直传**：记住可信电脑凭据（iOS Keychain），媒体库勾选视频后一键直传，支持电脑端全局后台自动接单；
  3. **电脑端主动拉片**：电脑端直接浏览手机完整媒体库，按「未入库」筛选拉取并自动回执手机同步 `✓ 已传` 标记；
  4. **电脑浏览器免装软件下载**：开启局域网临时网页（静速深色界面），同 Wi-Fi 下电脑浏览器输入地址即可下载本次所选原片，支持 HTTP `Range 206` 断点下载。
- **按电脑维度的防误重传机制**：持久化记录每段视频针对不同电脑的传输历史（`✓ 已传` 角标 + 一键「选未传」）；误勾已传视频时弹确认窗，支持「仅发送未传」或「全部发送（同合辑同版本由电脑端复用秒完成）」。
- **清爽媒体库体验**：默认纯浏览模式，点击视频即全屏自动播放（支持横竖屏与标记跳转，右上 `•••` 导出至系统相册或查看详情）；点击右上角「选择」才进入多选发送，支持服务空闲时直接左滑删除。

### 📊 设备健康、能耗统计与本地诊断
- 实时监测剩余存储（平滑估算可录时长）、机身温升与电量告警；
- 按自然日归档前台/取景/录像时长与电量变化曲线；
- 本地结构化诊断日志（仅存 App 私有目录，主动分享才会离开设备）。

---

## 🔗 双端协作流程

LeapCam 手机端与 **[LeapCam Studio](https://github.com/yzwgp2006/LeapCam-Studio)** 电脑端通过局域网 `/api/v2` 协议协同工作，所有视频和元数据均在本地局域网内流转，不经由任何云端服务器：

```mermaid
flowchart LR
    Phone["📱 LeapCam (iPhone)\n回溯录像 · 打精彩标记 · 本地媒体库"]
    QR["📷 扫码一次性握手\nPOST /api/v2/desktop/handshake"]
    LAN["📡 局域网直传 (/api/v2)\nETag 校验 · Range 206 续传 · Bonjour 自动发现"]
    PC["💻 LeapCam Studio (Mac / Win)\n真实磁盘多级目录 · 原片预览与标记跳转"]
    Browser["🌐 任意电脑浏览器\n免装软件直接下载所选原片"]

    Phone -- "首次配对 / 换电脑" --> QR --> PC
    Phone <-- "手机推送队列 / 电脑主动拉片 / 已传回执" --> LAN <--> PC
    Phone -- "备用浏览器模式" --> Browser
```

---

## 🚀 快速开始

### 环境要求
- macOS + **Xcode 15.0+**（建议 Xcode 16+）
- 目标设备：**iPhone（iOS 17.0 及以上）**
- Swift Package 依赖（Xcode 打开工程后自动解析）：
  - [FlyingFox](https://github.com/swhitty/FlyingFox)（内嵌异步 HTTP 服务器）
  - [FluidAudio](https://github.com/FluidInference/FluidAudio)（离线声纹推理框架）

### 1. 克隆并打开工程

```bash
git clone https://github.com/yzwgp2006/LeapCam.git
cd LeapCam
open ios/SportCamera.xcodeproj
```

### 2. 真机签名配置
- 在 Xcode 选中 `SportCamera` Target → **Signing & Capabilities**；
- 将 **Team** 修改为你自己的 Apple 开发者账号（Personal Team 也可免费调试运行），按需调整 Bundle Identifier；
- 连接 iPhone 真机后按 `⌘R` 编译运行（首次安装需在手机「设置 → 通用 → VPN 与设备管理」中信任开发者证书）。

> 提示：相机采集、预录制和扫码依赖真机硬件摄像头，模拟器仅用于界面检查和单元测试。

### 3. 运行无线传输单元测试

```bash
xcodebuild \
  -project ios/SportCamera.xcodeproj \
  -scheme SportCamera \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:SportCameraTests/WirelessTransferTests \
  test
```

*(可根据本机已安装的 Simulator 名称调整 `name=iPhone 17`。)*

---

## 📂 项目结构

```text
LeapCam/
├── ios/
│   ├── SportCamera.xcodeproj/             # Xcode 工程配置
│   ├── SportCamera/
│   │   ├── App/                           # 应用入口、全局状态（AppState）与悬浮底栏容器
│   │   ├── Camera/                        # AVFoundation 采集会话、镜头能力、方向与权限协调
│   │   ├── Recording/                     # 回溯分段环形缓冲、录像协调、中断恢复与相册导出
│   │   ├── VoiceControl/                  # 本地中文语音识别与离线声纹验证服务
│   │   ├── MediaLibrary/                  # 私有媒体库仓储与录像元数据
│   │   ├── WirelessTransfer/              # HTTP v2 服务、鉴权、队列持久化、已传历史与静态网页
│   │   ├── DeviceMonitoring/              # 存储/电量/温控监控与自然日能耗统计
│   │   ├── Diagnostics/                   # 本地诊断日志
│   │   ├── Models/                        # 内置离线 CoreML 声纹模型（WeSpeaker / pyannote）
│   │   └── UI/                            # Camera / MediaLibrary / Playback / Settings SwiftUI 视图
│   ├── SportCameraTests/                  # 单元测试与本地 HTTP 端到端无线传输测试
│   └── SportCameraUITests/                # UI 测试
└── android/                               # Kotlin + Jetpack Compose 原生 Android 工程（API 29+）
    ├── app/src/main/kotlin/com/leapcam/android/
    │   ├── camera/                        # CameraX 采集、环形回溯预录、无损 MP4 拼接与存储估算
    │   ├── data/                          # 私有媒体库仓储、路径安全校验与强 ETag
    │   ├── transfer/                      # 内嵌流式 HTTP v2 服务、队列/历史存储、NsdManager 与扫码握手
    │   └── ui/                            # 静速深色主题：相机 / 媒体库 / 播放 / 离线扫码 / 传输 / 设置
    └── app/src/test/                      # JVM 单元测试与真实本地 HTTP v2 端到端测试
```

---

## 🛠️ 技术栈与工程亮点

| 模块 | 技术选型 | 说明 |
| :--- | :--- | :--- |
| 界面框架 | `SwiftUI` + `AVKit` + `Charts` | 静速深色视觉体系、全屏沉浸播放与原生能耗折线图 |
| 音视频采集 | `AVFoundation` | 环形分段预录制缓存、零容差标记跳转、硬件能力自适应 |
| 离线声纹 | `CoreML` + `FluidAudio` + `WeSpeaker` | 完全离线端侧推理，不上传原始音频 |
| 局域网传输 | `FlyingFox` + `NetService (Bonjour)` | 支持 `If-Match/ETag` 强校验、`Range 206` 断点续传与安全目录隔离 |
| 安全存储 | `Security (Keychain)` | 可信电脑访问令牌仅保存于系统钥匙串 |

---

## 📋 平台支持与边界说明

| 平台 | 当前状态 | 说明 |
| :--- | :--- | :--- |
| **iOS (iPhone)** | ✅ 已支持（iOS 17+） | 完整支持拍摄、回溯、离线声纹、媒体库与无线传输（已完成真机联调） |
| **Android** | 🧪 核心功能已完成（Android 10+） | 已完成拍摄、回溯预录、精彩标记、媒体库、纯离线 ZXing 扫码与 `/api/v2` 无线传输及本地单测/编译；离线声纹与真机实测待后续补齐 |

**使用须知**：
- iOS 系统不保证第三方 App 锁屏后持续录像，因此省电模式采用「前台极暗黑屏 + 禁用自动锁屏」实现；
- 无线传输期间需保持 App 在前台（可自由切回媒体库浏览），退到后台或切换 Wi-Fi 后服务会安全停止并保留未完成发送清单；
- 所有原片均保存在 App 私有目录，无线传输与导出相册均**不会删除**手机原片；
- 双端无线协议为 `/api/v2`，请与 **[LeapCam Studio](https://github.com/yzwgp2006/LeapCam-Studio)** 配套同步使用。

---

## 🤝 配套仓库与贡献

- 电脑端配套仓库：**[LeapCam-Studio](https://github.com/yzwgp2006/LeapCam-Studio)**（macOS / Windows 素材站与无线接收端）
- 欢迎通过 Issue 反馈真机机型兼容问题、拍摄体验建议，或直接提交 Pull Request！

---

## 🙏 致谢与开源许可

### 第三方开源组件与模型致谢
- [FlyingFox](https://github.com/swhitty/FlyingFox) — 轻量级 Swift 异步 HTTP 服务器（MIT License）
- [FluidAudio](https://github.com/FluidInference/FluidAudio) — Apple 平台离线音频与说话人验证框架（Apache-2.0 License）
- [WeSpeaker](https://github.com/wenet-e2e/wespeaker) / pyannote — 仓库 `ios/SportCamera/Models/` 中内置的离线声纹与语音分段 CoreML 模型权重遵循各自上游许可证（含 **CC BY 4.0**，使用时请保留署名）。

### 开源协议
- 本仓库源代码基于 **[Apache License 2.0](./LICENSE)** 开源（Copyright © 2026 yzwgp2006）。
- 内置离线 CoreML 模型权重独立遵循其上游开源协议（含 CC BY 4.0）。
