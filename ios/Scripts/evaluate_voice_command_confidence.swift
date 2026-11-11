import CoreML
import Foundation
import SoundAnalysis

final class ClassificationObserver: NSObject, SNResultsObserving {
    private let completion = DispatchSemaphore(value: 0)
    private(set) var classifications: [SNClassification] = []

    func waitForCompletion() {
        completion.wait()
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult,
              let classification = result.classifications.first else { return }
        classifications.append(classification)
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        print("Analysis failed: \(error.localizedDescription)")
        completion.signal()
    }

    func requestDidComplete(_ request: SNRequest) {
        completion.signal()
    }
}

let projectURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let modelURL = projectURL.appendingPathComponent("SportCameraVoiceCommand.mlmodel")
let testingURL = projectURL.appendingPathComponent("VoiceCommandDataset/Testing", isDirectory: true)
let compiledModelURL = try MLModel.compileModel(at: modelURL)
let model = try MLModel(contentsOf: compiledModelURL)

for expectedLabel in ["start_recording", "stop_recording", "background"] {
    let categoryURL = testingURL.appendingPathComponent(expectedLabel, isDirectory: true)
    let files = try FileManager.default.contentsOfDirectory(
        at: categoryURL,
        includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "m4a" }.sorted { $0.lastPathComponent < $1.lastPathComponent }

    var expectedConfidences: [Double] = []
    var matchingWindows = 0
    var totalWindows = 0
    var predictedCounts: [String: Int] = [:]
    var highConfidencePredictedCounts: [String: Int] = [:]
    var commandPredictions: [String] = []

    for fileURL in files {
        let request = try SNClassifySoundRequest(mlModel: model)
        request.windowDuration = CMTime(seconds: 1, preferredTimescale: 48_000)
        request.overlapFactor = 0.5

        let observer = ClassificationObserver()
        let analyzer = try SNAudioFileAnalyzer(url: fileURL)
        try analyzer.add(request, withObserver: observer)
        analyzer.analyze()
        observer.waitForCompletion()

        for classification in observer.classifications {
            totalWindows += 1
            predictedCounts[classification.identifier, default: 0] += 1
            if classification.confidence >= 0.90 {
                highConfidencePredictedCounts[classification.identifier, default: 0] += 1
            }
            if classification.identifier != "background" {
                commandPredictions.append("\(classification.identifier):\(String(format: "%.4f", classification.confidence))")
            }
            if classification.identifier == expectedLabel {
                matchingWindows += 1
                expectedConfidences.append(classification.confidence)
            }
        }
    }

    let average = expectedConfidences.isEmpty
        ? 0
        : expectedConfidences.reduce(0, +) / Double(expectedConfidences.count)
    let maximum = expectedConfidences.max() ?? 0
    let above60 = expectedConfidences.filter { $0 >= 0.60 }.count
    let above80 = expectedConfidences.filter { $0 >= 0.80 }.count
    print("\(expectedLabel): files=\(files.count), windows=\(totalWindows), matches=\(matchingWindows), avg=\(String(format: "%.2f", average)), max=\(String(format: "%.2f", maximum)), >=60%=\(above60), >=80%=\(above80)")
    print("  predicted=\(predictedCounts.sorted { $0.key < $1.key })")
    print("  predicted>=90%=\(highConfidencePredictedCounts.sorted { $0.key < $1.key })")
    print("  commands=\(commandPredictions)")
}

for modelName in ["Start", "Stop"] {
    let binaryModelURL = projectURL.appendingPathComponent("SportCamera/VoiceControl/SportCamera\(modelName)Command.mlmodel")
    guard FileManager.default.fileExists(atPath: binaryModelURL.path) else {
        print("\nSkipping missing \(modelName) binary model: \(binaryModelURL.path)")
        continue
    }
    let binaryCompiledModelURL = try MLModel.compileModel(at: binaryModelURL)
    let binaryModel = try MLModel(contentsOf: binaryCompiledModelURL)
    print("\n\(modelName) binary model")

    for sourceLabel in ["start_recording", "stop_recording", "background"] {
        let categoryURL = testingURL.appendingPathComponent(sourceLabel, isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(
            at: categoryURL,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "m4a" }
        var commandWindows = 0
        var highConfidenceCommandWindows = 0
        var totalWindows = 0

        for fileURL in files {
            let request = try SNClassifySoundRequest(mlModel: binaryModel)
            request.windowDuration = CMTime(seconds: 1, preferredTimescale: 48_000)
            request.overlapFactor = 0.5
            let observer = ClassificationObserver()
            let analyzer = try SNAudioFileAnalyzer(url: fileURL)
            try analyzer.add(request, withObserver: observer)
            analyzer.analyze()
            observer.waitForCompletion()

            for classification in observer.classifications {
                totalWindows += 1
                if classification.identifier == "command" {
                    commandWindows += 1
                    if classification.confidence >= 0.90 {
                        highConfidenceCommandWindows += 1
                    }
                }
            }
        }

        print("  \(sourceLabel): windows=\(totalWindows), command=\(commandWindows), command>=90%=\(highConfidenceCommandWindows)")
    }
}
