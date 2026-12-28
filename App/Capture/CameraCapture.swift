import AVFoundation
import UIKit

/// Runs any combination of cameras the phone can handle at once.
final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var onFrame: ((Source, CMSampleBuffer, CMClock?) -> Void)?

    private struct Feed {
        let device: AVCaptureDevice
        let input: AVCaptureDeviceInput
        let output: AVCaptureVideoDataOutput
        let connection: AVCaptureConnection
        let rotation: AVCaptureDevice.RotationCoordinator
        let observation: NSKeyValueObservation
    }

    private let queue = DispatchQueue(label: "camera.session", qos: .userInitiated)
    private var session: AVCaptureSession?
    private var feeds: [Source: Feed] = [:]
    private let lock = NSLock()
    private var sourceForOutput: [ObjectIdentifier: Source] = [:]
    private var screens: [Source: NSHashTable<AVSampleBufferDisplayLayer>] = [:]
    private var clock: CMClock?
    private var observers: [NSObjectProtocol] = []

    static func device(_ source: Source) -> AVCaptureDevice? {
        switch source {
        case .front: .default(.builtInWideAngleCamera, for: .video, position: .front)
        case .back: .default(.builtInWideAngleCamera, for: .video, position: .back)
        case .ultraWide: .default(.builtInUltraWideCamera, for: .video, position: .back)
        case .telephoto: .default(.builtInTelephotoCamera, for: .video, position: .back)
        default: nil
        }
    }

    static let available: [Source] = Source.cameras.filter { device($0) != nil }

    private static let combinations: [Set<String>] = {
        guard AVCaptureMultiCamSession.isMultiCamSupported else { return [] }
        let search = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
            mediaType: .video, position: .unspecified)
        return search.supportedMultiCamDeviceSets.map { Set($0.map(\.uniqueID)) }
    }()

    static func canCombine(_ sources: [Source]) -> Bool {
        guard sources.count > 1 else { return true }
        let ids = Set(sources.compactMap { device($0)?.uniqueID })
        return combinations.contains { ids.isSubset(of: $0) }
    }

    func use(_ wanted: [Source]) {
        queue.async { self.configure(wanted) }
    }

    func attach(_ layer: AVSampleBufferDisplayLayer, to source: Source) {
        lock.withLock {
            let table = screens[source] ?? .weakObjects()
            table.add(layer)
            screens[source] = table
        }
    }

    // MARK: Session queue

    private func configure(_ wanted: [Source]) {
        guard !wanted.isEmpty else { teardown(); return }
        let multiSupported = AVCaptureMultiCamSession.isMultiCamSupported
        // Prefer one session type throughout, so adding a camera mid-recording doesn't interrupt the first.
        // Only fall back to a plain session when that is what background camera access needs.
        let probe = multiSupported && AVCaptureMultiCamSession().isMultitaskingCameraAccessSupported
        let useMulti = multiSupported && (wanted.count > 1 || probe)
        if let session, (session is AVCaptureMultiCamSession) != useMulti { teardown() }

        let session = self.session ?? (useMulti ? AVCaptureMultiCamSession() : AVCaptureSession())
        if self.session == nil { observe(session) }
        self.session = session

        session.beginConfiguration()
        session.automaticallyConfiguresApplicationAudioSession = false
        for source in feeds.keys where !wanted.contains(source) { remove(source, from: session) }
        for source in wanted where feeds[source] == nil { add(source, to: session, multi: useMulti) }
        if let multi = session as? AVCaptureMultiCamSession, multi.hardwareCost > 1 {
            for feed in feeds.values { setFormat(feed.device, multi: true, height: 720) }
        }
        if session.isMultitaskingCameraAccessSupported { session.isMultitaskingCameraAccessEnabled = true }
        session.commitConfiguration()
        if !session.isRunning { session.startRunning() }
        lock.withLock { clock = session.synchronizationClock }
    }

    private func add(_ source: Source, to session: AVCaptureSession, multi: Bool) {
        guard let device = Self.device(source), let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInputWithNoConnections(input)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        // A busy renderer on one camera must not hold up the other previews.
        output.alwaysDiscardsLateVideoFrames = true
        let frames = DispatchQueue(label: "camera.frames.\(source.rawValue)", qos: .userInteractive)
        output.setSampleBufferDelegate(self, queue: frames)
        guard session.canAddOutput(output),
              let port = input.ports(for: .video, sourceDeviceType: device.deviceType, sourceDevicePosition: device.position).first
        else { session.removeInput(input); return }
        session.addOutputWithNoConnections(output)
        let connection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(connection) else {
            session.removeOutput(output); session.removeInput(input); return
        }
        session.addConnection(connection)
        setFormat(device, multi: multi, height: 1080)
        if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .lowLatency }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }

        let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        let turn: (CGFloat) -> Void = { angle in
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        }
        turn(rotation.videoRotationAngleForHorizonLevelCapture)
        let observation = rotation.observe(\.videoRotationAngleForHorizonLevelCapture, options: .new) { [weak self] _, change in
            guard let angle = change.newValue else { return }
            self?.queue.async { turn(angle) }
        }
        lock.withLock { sourceForOutput[ObjectIdentifier(output)] = source }
        feeds[source] = Feed(device: device, input: input, output: output, connection: connection,
                             rotation: rotation, observation: observation)
    }

    private func setFormat(_ device: AVCaptureDevice, multi: Bool, height: Int32) {
        let fits = device.formats.filter { f in
            let d = f.formatDescription.dimensions
            return d.height == height && d.width * 9 == d.height * 16
                && (!multi || f.isMultiCamSupported)
                && f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }
        }
        let best = fits.min { rate($0) < rate($1) }
        guard let best, (try? device.lockForConfiguration()) != nil else { return }
        device.activeFormat = best
        let frame = CMTime(value: 1, timescale: 30)
        device.activeVideoMinFrameDuration = frame
        device.activeVideoMaxFrameDuration = frame
        device.unlockForConfiguration()
    }

    private func rate(_ f: AVCaptureDevice.Format) -> Double {
        f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
    }

    private func remove(_ source: Source, from session: AVCaptureSession) {
        guard let feed = feeds.removeValue(forKey: source) else { return }
        feed.observation.invalidate()
        session.removeConnection(feed.connection)
        session.removeOutput(feed.output)
        session.removeInput(feed.input)
        lock.withLock { _ = sourceForOutput.removeValue(forKey: ObjectIdentifier(feed.output)) }
    }

    private func teardown() {
        guard let session else { return }
        session.stopRunning()
        session.beginConfiguration()
        for source in feeds.keys { remove(source, from: session) }
        session.commitConfiguration()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        self.session = nil
    }

    private func observe(_ session: AVCaptureSession) {
        let restart: (Notification) -> Void = { [weak self] _ in
            self?.queue.async {
                guard let s = self?.session, !s.isRunning else { return }
                s.startRunning()
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil, using: restart),
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil, using: restart),
        ]
    }

    // MARK: Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let (source, layers, clock) = lock.withLock { () -> (Source?, [AVSampleBufferDisplayLayer], CMClock?) in
            let s = sourceForOutput[ObjectIdentifier(output)]
            return (s, s.flatMap { screens[$0]?.allObjects } ?? [], self.clock)
        }
        guard let source else { return }
        defer { onFrame?(source, buffer, clock) }
        guard !layers.isEmpty, let shown = try? CMSampleBuffer(copying: buffer) else { return }
        shown.sampleAttachments[0][.displayImmediately] = true
        for layer in layers {
            let renderer = layer.sampleBufferRenderer
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
            if renderer.isReadyForMoreMediaData { renderer.enqueue(shown) }
        }
    }
}
