import AVFoundation

#if canImport(ScreenCaptureKit)
import ScreenCaptureKit

typealias ScreenGrant = SCContentFilter

/// Captures the whole screen and the sound other apps play, and keeps going when you switch apps.
final class ScreenCapture: NSObject, SCContentSharingPickerObserver, SCStreamDelegate, SCStreamOutput {
    var onSamples: ((Source, CMSampleBuffer, CMClock?, UInt32) -> Void)?
    /// Called on the main queue when the system or the person ends capture outside the app.
    var onStopped: (() -> Void)?

    private let queue = DispatchQueue(label: "screen", qos: .userInitiated)
    private let picker = SCContentSharingPicker.shared
    private var stream: SCStream?
    private var waiting: CheckedContinuation<SCContentFilter?, Never>?

    static var isAvailable: Bool { SCContentSharingPicker.shared.isAvailable }

    /// Shows the system screen-recording prompt. Returns nil if it was dismissed.
    @MainActor
    func ask() async -> SCContentFilter? {
        waiting?.resume(returning: nil)
        waiting = nil
        var config = SCContentSharingPickerConfiguration()
        config.showsMicrophoneControl = false
        picker.defaultConfiguration = config
        picker.add(self)
        picker.isActive = true
        return await withCheckedContinuation {
            waiting = $0
            picker.present()
        }
    }

    func start(_ filter: SCContentFilter) async throws {
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        self.stream = stream
        do { try await stream.startCapture() } catch {
            self.stream = nil
            throw error
        }
    }

    func stop() async {
        let old = stream
        stream = nil
        try? await old?.stopCapture()
        picker.isActive = false
        picker.remove(self)
    }

    private func answer(_ filter: SCContentFilter?) {
        DispatchQueue.main.async {
            self.waiting?.resume(returning: filter)
            self.waiting = nil
        }
    }

    // MARK: Picker

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) { answer(filter) }
    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) { answer(nil) }
    func contentSharingPickerStartDidFailWithError(_ error: any Error) { answer(nil) }

    // MARK: Stream

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        DispatchQueue.main.async {
            guard self.stream === stream else { return }
            self.stream = nil
            self.onStopped?()
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
            if let raw = info?[.status] as? Int, let status = SCFrameStatus(rawValue: raw), status != .complete, status != .started { return }
            guard buffer.imageBuffer != nil else { return }
            let orientation = (info?[.videoOrientation] as? NSNumber)?.uint32Value ?? 1
            onSamples?(.screen, buffer, stream.synchronizationClock, (1...8).contains(orientation) ? orientation : 1)
        case .audio:
            onSamples?(.phone, buffer, stream.synchronizationClock, 1)
        default:
            break
        }
    }
}

#else

/// ScreenCaptureKit is missing from the iOS Simulator, so screen recording is simply unavailable there.
struct ScreenGrant {}

final class ScreenCapture {
    var onSamples: ((Source, CMSampleBuffer, CMClock?, UInt32) -> Void)?
    var onStopped: (() -> Void)?
    static let isAvailable = false
    @MainActor func ask() async -> ScreenGrant? { nil }
    func start(_ grant: ScreenGrant) async throws {}
    func stop() async {}
}
#endif
