import XCTest

final class SportCameraUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        XCTAssertTrue(app.buttons["相机"].waitForExistence(timeout: 20))
        if !preservesCurrentPreRecordDuration {
            restorePreRecordDuration()
        }
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        app.activate()
        if !preservesCurrentPreRecordDuration {
            restorePreRecordDuration()
        }
        app.terminate()
        super.tearDown()
    }

    /// 真机验证录像保护、连续转屏、后台保存和操作锁，并确认资源库新增成片。
    func testRecordingLifecycleSmoke() {
        let initialRecordingLabel = firstRecordingLabelInLibrary()
        app.buttons["相机"].tap()

        selectPreRecordDuration("5 秒")
        let startButton = app.buttons["开始录制"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 20))
        startButton.tap()

        let stopButton = app.buttons["停止录制"]
        XCTAssertTrue(stopButton.waitForExistence(timeout: 10))
        let preRecordButton = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '预录制'")
        ).firstMatch
        XCTAssertTrue(preRecordButton.exists)
        XCTAssertFalse(preRecordButton.isEnabled)

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(1)
        XCUIDevice.shared.orientation = .landscapeRight
        sleep(1)
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        XCUIDevice.shared.orientation = .portrait

        XCTAssertTrue(waitUntilEnabled(app.buttons["开始录制"], timeout: 40))
        verifyOperationLock()
        selectPreRecordDuration("30 秒")

        app.buttons["资源库"].tap()
        XCTAssertTrue(app.navigationBars["资源库"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitForFirstRecordingChange(from: initialRecordingLabel, timeout: 20))
    }

    /// 真机横放后录制一条短视频，供测试机外部核验实际成片方向。
    func testLandscapeRecordingCreatesMedia() {
        let initialRecordingLabel = firstRecordingLabelInLibrary()
        app.buttons["相机"].tap()
        selectPreRecordDuration("5 秒")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)

        let startButton = app.buttons["开始录制"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 20))
        startButton.tap()
        XCTAssertTrue(app.buttons["停止录制"].waitForExistence(timeout: 10))
        sleep(4)
        app.buttons["停止录制"].tap()

        XCTAssertTrue(waitUntilEnabled(startButton, timeout: 40))
        app.buttons["资源库"].tap()
        XCTAssertTrue(app.navigationBars["资源库"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitForFirstRecordingChange(from: initialRecordingLabel, timeout: 20))
    }

    /// 验证真机启动完成且测试后的用户预录设置已恢复。
    func testLaunchConfiguration() {
        let preRecordButton = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '预录制已开启'")
        ).firstMatch
        XCTAssertTrue(preRecordButton.waitForExistence(timeout: 10))
        XCTAssertTrue(preRecordButton.label.contains("30s"))
    }

    /// 验证离开相机页再返回后仍使用用户选择的超广角镜头。
    func testUltraWideLensPersistsAcrossSections() {
        let wideButton = app.buttons["普通"]
        XCTAssertTrue(wideButton.waitForExistence(timeout: 20))
        wideButton.tap()

        let ultraWideButton = app.buttons["超广角"]
        XCTAssertTrue(ultraWideButton.waitForExistence(timeout: 15))
        app.buttons["资源库"].tap()
        XCTAssertTrue(app.navigationBars["资源库"].waitForExistence(timeout: 10))
        app.buttons["相机"].tap()
        XCTAssertTrue(ultraWideButton.waitForExistence(timeout: 20))
    }

    /// 验证设备横放时 App 控件界面仍保持竖屏布局。
    func testInterfaceRemainsPortraitWhenDeviceRotates() {
        XCTAssertTrue(isAppWindowPortrait)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(1)
        XCTAssertTrue(isAppWindowPortrait)
        XCUIDevice.shared.orientation = .landscapeRight
        sleep(1)
        XCTAssertTrue(isAppWindowPortrait)
    }

    /// 验证界面方向模拟不会覆盖由真实重力决定的相机预览角。
    func testInterfaceRotationDoesNotOverridePreviewAngle() throws {
        let preview = app.otherElements["相机预览"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        guard let portraitAngle = waitForPreviewAngle(preview, timeout: 5) else {
            throw XCTSkip("当前测试设备没有可用相机预览角。")
        }

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCTAssertTrue(isAppWindowPortrait)
        XCTAssertEqual(preview.value as? String, portraitAngle)

        XCUIDevice.shared.orientation = .landscapeRight
        sleep(2)
        XCTAssertTrue(isAppWindowPortrait)
        XCTAssertEqual(preview.value as? String, portraitAngle)
    }

    /// 验证资源库播放页允许自然横屏，退出后恢复竖屏界面策略。
    func testPlaybackAllowsLandscapeAndRestoresPortrait() throws {
        app.buttons["资源库"].tap()
        XCTAssertTrue(app.navigationBars["资源库"].waitForExistence(timeout: 10))
        let firstRecording = app.cells.firstMatch
        guard firstRecording.waitForExistence(timeout: 5) else {
            throw XCTSkip("资源库没有可用于播放方向测试的视频。")
        }

        firstRecording.tap()
        let playbackNavigationBar = app.navigationBars["播放"]
        XCTAssertTrue(playbackNavigationBar.waitForExistence(timeout: 10))

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitForAppWindow(portrait: false, timeout: 5))
        sleep(1)
        XCTAssertFalse(isAppWindowPortrait)

        playbackNavigationBar.buttons.firstMatch.tap()
        XCTAssertTrue(waitForAppWindow(portrait: true, timeout: 5))
    }

    /// 验证设置页可进入今日能耗详情，并展示正在统计的当日记录。
    func testEnergyStatisticsNavigation() {
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))

        let detailLink = app.buttons["查看详细统计"]
        for _ in 0..<8 {
            if detailLink.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(detailLink.waitForExistence(timeout: 5))
        detailLink.tap()

        XCTAssertTrue(app.navigationBars["能耗统计"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["今日统计"].waitForExistence(timeout: 5))
    }

    /// 验证诊断页可查看日志详情，并在清空前显示二次确认。
    func testDiagnosticLogNavigationAndClearConfirmation() {
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["相机"].waitForExistence(timeout: 10))

        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))

        let diagnosticLink = app.buttons["诊断日志"]
        for _ in 0..<10 {
            if diagnosticLink.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(diagnosticLink.waitForExistence(timeout: 5))
        diagnosticLink.tap()

        XCTAssertTrue(app.navigationBars["诊断日志"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(
            NSPredicate(format: "label CONTAINS 'App 已进入前台'")
        ).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(
            NSPredicate(format: "label CONTAINS 'App 已进入后台'")
        ).firstMatch.waitForExistence(timeout: 5))
        let firstEntry = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'diagnostic-log-entry-'")
        ).firstMatch
        XCTAssertTrue(firstEntry.waitForExistence(timeout: 10))
        firstEntry.tap()
        XCTAssertTrue(app.navigationBars["日志详情"].waitForExistence(timeout: 5))
        app.navigationBars["日志详情"].buttons["诊断日志"].tap()

        let clearButton = app.buttons["清空诊断日志"]
        XCTAssertTrue(clearButton.waitForExistence(timeout: 5))
        clearButton.tap()
        XCTAssertTrue(app.staticTexts["清空诊断日志？"].waitForExistence(timeout: 5))
        let confirmButton = app.buttons["确认清空"]
        XCTAssertTrue(confirmButton.exists)
        confirmButton.tap()
        XCTAssertTrue(app.staticTexts["暂无诊断日志"].waitForExistence(timeout: 5))
    }

    /// 验证浏览器传输地址复制后显示明确的成功状态，并在结束前关闭临时服务。
    func testBrowserAddressCopyFeedback() throws {
        app.buttons["资源库"].tap()
        XCTAssertTrue(app.navigationBars["资源库"].waitForExistence(timeout: 10))
        let firstRecording = app.cells.firstMatch
        guard firstRecording.waitForExistence(timeout: 5) else {
            throw XCTSkip("资源库没有可用于复制反馈测试的视频。")
        }

        app.buttons["选择"].tap()
        firstRecording.tap()

        let transferButton = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '无线传输 '")
        ).firstMatch
        XCTAssertTrue(transferButton.waitForExistence(timeout: 5))
        transferButton.tap()

        XCTAssertTrue(app.navigationBars["无线传输"].waitForExistence(timeout: 10))
        let startButton = app.buttons["启动浏览器传输"]
        for _ in 0..<8 {
            if startButton.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(startButton.waitForExistence(timeout: 5))
        startButton.tap()

        let copyButton = app.buttons["复制无线传输地址"]
        for _ in 0..<8 {
            if copyButton.exists { break }
            app.swipeDown()
        }
        XCTAssertTrue(copyButton.waitForExistence(timeout: 15))
        copyButton.tap()

        let copyFeedback = app.descendants(matching: .any)["wireless-copy-feedback"]
        XCTAssertTrue(copyFeedback.exists)
        XCTAssertTrue(app.buttons["无线传输地址已复制"].exists)

        let stopButton = app.buttons["停止无线传输"]
        for _ in 0..<8 {
            if stopButton.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(stopButton.waitForExistence(timeout: 5))
        stopButton.tap()
        XCTAssertTrue(startButton.waitForExistence(timeout: 5))
    }

    /// 返回当前资源库首条录像标题，避免大列表只暴露可见 Cell 时误判总数。
    private func firstRecordingLabelInLibrary() -> String? {
        app.buttons["资源库"].tap()
        XCTAssertTrue(app.navigationBars["资源库"].waitForExistence(timeout: 10))
        let firstTitle = app.cells.firstMatch.staticTexts.firstMatch
        return firstTitle.exists ? firstTitle.label : nil
    }

    /// 无线传输回归不依赖预录时长，避免测试修改用户当前设置。
    private var preservesCurrentPreRecordDuration: Bool {
        name.contains("testBrowserAddressCopyFeedback")
    }

    /// 验证点击锁定后必须长按才能恢复辅助按钮。
    private func verifyOperationLock() {
        let lockButton = app.buttons["锁定拍摄辅助按钮"]
        XCTAssertTrue(lockButton.waitForExistence(timeout: 10))
        lockButton.tap()
        let unlockButton = app.buttons["长按解除操作锁"]
        XCTAssertTrue(unlockButton.waitForExistence(timeout: 5))
        unlockButton.press(forDuration: 1)
        XCTAssertTrue(app.buttons["锁定拍摄辅助按钮"].waitForExistence(timeout: 5))
    }

    /// 选择预录时长，用于缩短测试录像并在结束后恢复用户原设置。
    private func selectPreRecordDuration(_ title: String) {
        let preRecordButton = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '预录制'")
        ).firstMatch
        XCTAssertTrue(preRecordButton.waitForExistence(timeout: 10))
        guard preRecordButton.isEnabled else { return }
        preRecordButton.tap()
        let option = app.buttons[title]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
    }

    /// 失败或结束时尽力回到相机页并恢复 30 秒预录设置。
    private func restorePreRecordDuration() {
        if app.buttons["相机"].exists {
            app.buttons["相机"].tap()
        }
        let preRecordButton = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '预录制'")
        ).firstMatch
        guard preRecordButton.waitForExistence(timeout: 5), preRecordButton.isEnabled else { return }
        preRecordButton.tap()
        let option = app.buttons["30 秒"]
        if option.waitForExistence(timeout: 3) {
            option.tap()
        }
    }

    /// 等待按钮结束导出并重新可操作。
    private func waitUntilEnabled(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "exists == true AND enabled == true")
        return XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
            timeout: timeout
        ) == .completed
    }

    /// 等待本次录像插入资源库首位，兼容 SwiftUI 大列表只实例化可见行。
    private func waitForFirstRecordingChange(from previousLabel: String?, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let firstTitle = app.cells.firstMatch.staticTexts.firstMatch
            if firstTitle.exists,
               previousLabel == nil || firstTitle.label != previousLabel {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    /// 根据当前主窗口尺寸判断界面是否保持竖屏。
    private var isAppWindowPortrait: Bool {
        let frame = app.windows.firstMatch.frame
        return frame.height > frame.width
    }

    /// 等待主窗口达到目标横竖屏尺寸，覆盖系统旋转动画耗时。
    private func waitForAppWindow(portrait: Bool, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isAppWindowPortrait == portrait { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }

    /// 等待预览层发布系统计算出的有效旋转角。
    private func waitForPreviewAngle(_ preview: XCUIElement, timeout: TimeInterval) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let value = preview.value as? String, !value.isEmpty { return value }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return nil
    }

}
