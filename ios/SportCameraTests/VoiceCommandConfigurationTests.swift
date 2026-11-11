import XCTest
@testable import SportCamera

final class VoiceCommandConfigurationTests: XCTestCase {
    /// 验证相同和互相包含的口令都会被拒绝。
    func testRejectsConflictingPhrases() {
        XCTAssertEqual(
            VoiceCommandConfiguration(startPhrase: "开始录像", stopPhrase: "开始录像").validationError,
            .identicalPhrases
        )
        XCTAssertEqual(
            VoiceCommandConfiguration(startPhrase: "开始录像", stopPhrase: "录像").validationError,
            .overlappingPhrases
        )
    }

    /// 验证标点、空白和常见同音转写使用同一归一化规则。
    func testNormalizesSpeechText() {
        XCTAssertEqual(VoiceCommandConfiguration.normalize(" 开始，录相！"), "开始录像")
    }
}
