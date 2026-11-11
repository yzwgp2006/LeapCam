enum RecordingState: Equatable {
    case idle
    case requestingPermission
    case configuring
    case buffering
    case bufferReady
    case recording
    case finishing
    case exporting
    case interrupted
    case failed
}
