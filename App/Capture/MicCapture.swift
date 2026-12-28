import AVFoundation

struct Mic: Identifiable, Hashable {
    let id: String
    let name: String
    let port: String
    let dataSource: NSNumber?
}

/// Records the microphone separately from the cameras, so a camera interruption never cuts your voice.
final class MicCapture {
    var onSamples: ((CMSampleBuffer) -> Void)?
    /// Called on the main queue when mics are plugged in or removed.
    var onMicsChanged: (() -> Void)?

    private var engine = AVAudioEngine()
    private var running = false
    private var choice: Mic?
    private let session = AVAudioSession.sharedInstance()
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.onMicsChanged?()
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
                self?.restart()
            },
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                if raw == AVAudioSession.InterruptionType.ended.rawValue { self?.restart() }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                self?.prepare()
                self?.restart()
            },
        ]
    }

    /// Mixes with other apps so the app being shown keeps playing its own sound.
    func prepare() {
        try? session.setCategory(.playAndRecord, mode: .default,
                                 options: [.mixWithOthers, .allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker])
        try? session.setPreferredSampleRate(48000)
    }

    func mics() -> [Mic] {
        (session.availableInputs ?? []).flatMap { port -> [Mic] in
            let parts = port.dataSources ?? []
            guard parts.count > 1 else {
                return [Mic(id: port.uid, name: port.portName, port: port.uid, dataSource: nil)]
            }
            return parts.map {
                Mic(id: "\(port.uid)/\($0.dataSourceID)", name: "\(port.portName) (\($0.dataSourceName))", port: port.uid, dataSource: $0.dataSourceID)
            }
        }
    }

    /// Nil means automatic.
    func select(_ mic: Mic?) {
        choice = mic
        if running { restart() }
    }

    private func applyChoice() {
        guard let choice, let port = session.availableInputs?.first(where: { $0.uid == choice.port }) else {
            try? session.setPreferredInput(nil)
            return
        }
        if let part = port.dataSources?.first(where: { $0.dataSourceID == choice.dataSource }) {
            try? port.setPreferredDataSource(part)
        }
        try? session.setPreferredInput(port)
    }

    func start() {
        guard !running else { return }
        running = true
        launch()
    }

    func stop() {
        if running {
            running = false
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        if session.category == .playAndRecord {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func restart() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        launch()
    }

    private func launch() {
        try? session.setActive(true)
        applyChoice()
        engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { retry(); return }
        node.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, time in
            guard time.isHostTimeValid, let sample = Self.sample(buffer, at: time.hostTime) else { return }
            self?.onSamples?(sample)
        }
        engine.prepare()
        do { try engine.start() } catch { retry() }
    }

    private func retry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.running, !self.engine.isRunning else { return }
            self.restart()
        }
    }

    private static func sample(_ buffer: AVAudioPCMBuffer, at hostTime: UInt64) -> CMSampleBuffer? {
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: buffer.format.formatDescription, sampleCount: CMItemCount(buffer.frameLength),
            presentationTimeStamp: CMClockMakeHostTimeFromSystemUnits(hostTime), packetDescriptions: nil, sampleBufferOut: &sample)
        guard let sample else { return nil }
        let status = CMSampleBufferSetDataBufferFromAudioBufferList(
            sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList)
        guard status == noErr else { return nil }
        CMSampleBufferSetDataReady(sample)
        return sample
    }
}
