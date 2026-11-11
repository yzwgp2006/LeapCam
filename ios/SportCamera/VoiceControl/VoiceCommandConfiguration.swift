import Foundation

struct VoiceCommandConfiguration: Equatable {
    let startPhrase: String
    let stopPhrase: String

    /// 返回按语音匹配规则检查后的配置错误。
    var validationError: ValidationError? {
        let normalizedStart = Self.normalize(startPhrase)
        let normalizedStop = Self.normalize(stopPhrase)
        guard !normalizedStart.isEmpty, !normalizedStop.isEmpty else { return .emptyPhrase }
        guard normalizedStart != normalizedStop else { return .identicalPhrases }
        guard !normalizedStart.contains(normalizedStop),
              !normalizedStop.contains(normalizedStart) else { return .overlappingPhrases }
        return nil
    }

    /// 统一移除空白标点、忽略大小写并修正常见同音转写。
    static func normalize(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
            .replacingOccurrences(of: "錄像", with: "录像")
            .replacingOccurrences(of: "录相", with: "录像")
            .replacingOccurrences(of: "录象", with: "录像")
            .replacingOccurrences(of: "錄影", with: "录像")
            .replacingOccurrences(of: "录影", with: "录像")
    }

    enum ValidationError: LocalizedError, Equatable {
        case emptyPhrase
        case identicalPhrases
        case overlappingPhrases

        var errorDescription: String? {
            switch self {
            case .emptyPhrase:
                return "开始和停止口令都不能为空。"
            case .identicalPhrases:
                return "开始和停止口令不能相同。"
            case .overlappingPhrases:
                return "开始和停止口令不能互相包含。"
            }
        }
    }
}
