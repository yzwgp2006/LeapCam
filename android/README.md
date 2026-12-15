# LeapCam Android

基于 Kotlin + Jetpack Compose 构建的 **LeapCam（跃影相机）** Android 客户端，与配套电脑端 **[LeapCam Studio](https://github.com/yzwgp2006/LeapCam-Studio)** 共用 `/api/v2` 局域网无损直传协议与 `leapcam-pair-v2` 扫码配对契约。

## 环境要求

- JDK 17 / 21
- Android SDK（API 35，`minSdk = 29` / Android 10+）

## 本地构建与测试

```bash
cd LeapCam/android
./gradlew testDebugUnitTest
./gradlew assembleDebug
```
