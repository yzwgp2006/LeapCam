import CreateML
import Foundation

let projectURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let trainingURL = projectURL.appendingPathComponent("VoiceCommandDataset/Training", isDirectory: true)
let testingURL = projectURL.appendingPathComponent("VoiceCommandDataset/Testing", isDirectory: true)
let outputURL = projectURL.appendingPathComponent("SportCameraVoiceCommand.mlmodel")

let trainingData = MLSoundClassifier.DataSource.labeledDirectories(at: trainingURL)
let testingData = MLSoundClassifier.DataSource.labeledDirectories(at: testingURL)

let classifier = try MLSoundClassifier(trainingData: trainingData)
let evaluation = classifier.evaluation(on: testingData)

print("Training error: \(classifier.trainingMetrics.classificationError)")
print("Validation error: \(classifier.validationMetrics.classificationError)")
print("Evaluation error: \(evaluation.classificationError)")

try classifier.write(to: outputURL)
print("Wrote model to \(outputURL.path)")
