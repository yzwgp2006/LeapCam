import CreateML
import Foundation

let projectURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let datasetURL = projectURL.appendingPathComponent("VoiceCommandBinaryDataset", isDirectory: true)
let outputDirectory = projectURL.appendingPathComponent("SportCamera/VoiceControl", isDirectory: true)

for modelName in ["Start", "Stop"] {
    let modelDatasetURL = datasetURL.appendingPathComponent(modelName, isDirectory: true)
    let trainingData = MLSoundClassifier.DataSource.labeledDirectories(
        at: modelDatasetURL.appendingPathComponent("Training", isDirectory: true)
    )
    let testingData = MLSoundClassifier.DataSource.labeledDirectories(
        at: modelDatasetURL.appendingPathComponent("Testing", isDirectory: true)
    )

    let classifier = try MLSoundClassifier(trainingData: trainingData)
    let evaluation = classifier.evaluation(on: testingData)
    print("\(modelName) training error: \(classifier.trainingMetrics.classificationError)")
    print("\(modelName) validation error: \(classifier.validationMetrics.classificationError)")
    print("\(modelName) evaluation error: \(evaluation.classificationError)")

    let outputURL = outputDirectory.appendingPathComponent("SportCamera\(modelName)Command.mlmodel")
    try classifier.write(to: outputURL)
    print("Wrote model to \(outputURL.path)")
}
