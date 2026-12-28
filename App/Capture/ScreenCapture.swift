import AVFoundation

#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
import UIKit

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

    private var rotationObserver: NSObjectProtocol?
    // Accessed on the same serial queue as incoming frames.
    private var fallback: UInt32 = 1

    @MainActor private func trackRotation() {
        guard rotationObserver == nil else { return }
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        let initial: UInt32
        switch scene?.effectiveGeometry.interfaceOrientation {
        case .landscapeLeft: initial = 6
        case .landscapeRight: initial = 8
        case .portraitUpsideDown: initial = 3
        default: initial = 1
        }
        queue.async { self.fallback = initial }
        rotationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Device and interface landscape directions have opposite names.
                let value: UInt32
                switch UIDevice.current.orientation {
                case .landscapeLeft: value = 8
                case .landscapeRight: value = 6
                case .portrait: value = 1
                case .portraitUpsideDown: value = 3
                default: return
                }
                self.queue.async { self.fallback = value }
            }
        }
    }

    @MainActor private func endRotation() {
        guard let rotationObserver else { return }
        NotificationCenter.default.removeObserver(rotationObserver)
        self.rotationObserver = nil
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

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
        await trackRotation()
        self.stream = stream
        do { try await stream.startCapture() } catch {
            self.stream = nil
            await endRotation()
            throw error
        }
    }

    func stop() async {
        await endRotation()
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
            self.endRotation()
            self.onStopped?()
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? NSArray)?.firstObject as? NSDictionary
            if let raw = info?[SCStreamFrameInfo.status.rawValue] as? Int,
               let status = SCFrameStatus(rawValue: raw), status != .complete, status != .started { return }
            guard buffer.imageBuffer != nil, let size = buffer.formatDescription?.dimensions else { return }
            let key = SCStreamFrameInfo.videoOrientation.rawValue
            let tag = (info?[key] as? NSNumber) ?? (CMGetAttachment(buffer, key: key as CFString, attachmentModeOut: nil) as? NSNumber)
            let orientation = ScreenOrientation.resolve(width: size.width, height: size.height,
                                                        reported: tag?.uint32Value, fallback: fallback)
            onSamples?(.screen, buffer, stream.synchronizationClock, orientation)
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
