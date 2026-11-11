# LeapCam · 跃影相机手机端

仓库：<https://github.com/yzwgp2006/LeapCam>

## 目录

- `ios/`：iPhone 应用源码、Xcode 工程、测试和必需的模型资源。
- `ios/Design/iPhonePrototype/`：手机媒体库交互 Demo。
- `android/`：Android 平台规划占位。

## 开发入口

```bash
open "ios/SportCamera.xcodeproj"
```

现有 Xcode 工程与 scheme 名为 `SportCamera`。详细说明见 [iOS README](ios/README.md)。
真机录制资料、语音训练原始数据、Xcode 用户状态和构建产物不纳入版本管理。

## 双端 Demo

电脑端仓库：[LeapCam-Studio](https://github.com/yzwgp2006/LeapCam-Studio)。
将两个仓库分别放在同一父目录下的 `LeapCam/` 和 `LeapCam-Studio/`，在该父目录运行：

```bash
python3 -m http.server 8931 --bind 127.0.0.1
```

- 手机端：<http://127.0.0.1:8931/LeapCam/ios/Design/iPhonePrototype/index.html>
- 电脑端：<http://127.0.0.1:8931/LeapCam-Studio/mac/Design/MacStudioPrototype/index.html>

双端通过同源浏览器存储模拟发送队列，目录与传输操作均为演示。
