import SwiftUI
import UIKit

/// 按当前页面控制系统界面方向；相机与普通页面固定竖屏，播放页允许自然旋转。
@MainActor
final class InterfaceOrientationController {
    static let shared = InterfaceOrientationController()

    private(set) var supportedOrientations: UIInterfaceOrientationMask = .portrait

    private init() {}

    func lockToPortrait() {
        updateSupportedOrientations(.portrait)
    }

    func allowPlaybackRotation() {
        updateSupportedOrientations(.allButUpsideDown)
    }

    private func updateSupportedOrientations(_ orientations: UIInterfaceOrientationMask) {
        supportedOrientations = orientations

        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.windows.forEach {
                $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            scene.requestGeometryUpdate(
                .iOS(interfaceOrientations: orientations)
            )
        }
    }
}

/// 将页面级方向策略提供给 UIKit 的窗口方向判定。
@MainActor
final class SportCameraAppDelegate: NSObject, UIApplicationDelegate {
    /// 记录本次进程启动和仅需保存一次的版本、系统信息。
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let bundle = Bundle.main
        DiagnosticLogger.shared.record(
            .appLaunch,
            context: [
                "appVersion": bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                "buildNumber": bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                "osVersion": "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
                "deviceModel": UIDevice.current.model
            ]
        )
        return true
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        InterfaceOrientationController.shared.supportedOrientations
    }
}

@main
struct SportCameraApp: App {
    @UIApplicationDelegateAdaptor(SportCameraAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                .environmentObject(appState.powerMonitor)
                .environmentObject(appState.energySessionMonitor)
        }
    }
}
