import Combine
import CoreMotion
import Foundation

@MainActor
final class LevelMonitor: ObservableObject {
    @Published private(set) var angleDegrees = 0.0
    @Published private(set) var isLevel = false

    private let motionManager = CMMotionManager()
    private let operationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.sportcamera.level-monitor"
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private var orientation: CameraOrientation = .portrait
    private var smoothedAngle = 0.0
    private var hasMeasurement = false

    /// 以 20Hz 启动水平仪，足以平滑显示且不会占用视频处理队列。
    func start(orientation: CameraOrientation) {
        self.orientation = orientation
        guard motionManager.isDeviceMotionAvailable, !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 20.0
        motionManager.startDeviceMotionUpdates(to: operationQueue) { [weak self] motion, _ in
            guard let self, let gravity = motion?.gravity else { return }
            Task { @MainActor in
                self.update(gravityX: gravity.x, gravityY: gravity.y)
            }
        }
    }

    /// 更新水平仪使用的当前界面方向。
    func updateOrientation(_ orientation: CameraOrientation) {
        guard self.orientation != orientation else { return }
        self.orientation = orientation
        hasMeasurement = false
    }

    /// 停止运动传感器更新。
    func stop() {
        motionManager.stopDeviceMotionUpdates()
    }

    private func update(gravityX: Double, gravityY: Double) {
        var radians = atan2(gravityX, -gravityY)
        switch orientation {
        case .portrait:
            break
        case .landscapeLeft:
            radians -= .pi / 2
        case .landscapeRight:
            radians += .pi / 2
        }
        while radians > .pi { radians -= 2 * .pi }
        while radians < -.pi { radians += 2 * .pi }

        if hasMeasurement {
            let shortestDifference = atan2(
                sin(radians - smoothedAngle),
                cos(radians - smoothedAngle)
            )
            smoothedAngle += shortestDifference * 0.18
        } else {
            smoothedAngle = radians
            hasMeasurement = true
        }
        while smoothedAngle > .pi { smoothedAngle -= 2 * .pi }
        while smoothedAngle < -.pi { smoothedAngle += 2 * .pi }
        angleDegrees = smoothedAngle * 180 / .pi
        isLevel = abs(angleDegrees) <= 1.5
    }
}
