# SportCamera iOS

iPhone 应用负责普通录像、回溯录像、语音与声纹控制、媒体库、异常恢复、设备监控和无线传输服务。

## 打开工程

```bash
open "SportCamera.xcodeproj"
```

## 主要目录

- `SportCamera/`：正式应用源码与资源。
- `SportCameraTests/`：单元测试。
- `SportCameraUITests/`：界面测试。
- `Scripts/`：图标与语音模型脚本。
- `DeviceRecordings/`：真机媒体验证样本元数据。
- `VoiceCommand*`：语音命令训练、评估数据和模型。
- `Design/AppIcon/`：App 图标设计资料。
- `Design/iPhonePrototype/`：媒体库选择、无线传输和 Studio 待发送队列原型。

## 平台边界

- 最低支持 iOS 17。
- 仅支持 iPhone。
- 无线传输服务运行期间保持 App 在前台，可返回媒体库查看状态；锁屏、进入后台或 Wi-Fi 地址变化后停止服务，由用户重新启动。
- 原视频保存在 App 私有媒体库，传输和相册导出都不删除原文件。
- 双端无线协议为 `/api/v2`，手机与电脑需同步升级。发送清单绑定可信电脑身份；停止服务后保留清单，取消不撤销信任。
