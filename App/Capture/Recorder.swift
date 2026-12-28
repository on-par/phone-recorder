import AVFoundation
import Observation
import UIKit

@MainActor @Observable
final class Recorder {
    enum Phase { case ready, starting, recording, saving }

    private(set) var phase = Phase.ready
    private(set) var countdown: Int?
    @ObservationIgnored private var countdownTask: Task<Bool, Never>?
    private(set) var on: Set<Source> = [.screen, .front, .mic, .phone]
    private var wantsPhoneSound = true
    private var changingScreen = false
    private(set) var mics: [Mic] = []
    private(set) var mic: Mic?
    private(set) var startedAt = Date()
    /// Set when a permission is switched off and only Settings can turn it back on.
    var blocked: Source?
    var problem: String?

    let cameras = CameraCapture()
    @ObservationIgnored private let dot = RecordingDot()
    @ObservationIgnored weak var dotAnchor: UIView? {
        didSet { if oldValue !== dotAnchor { dot.disarm(); updateDot() } }
    }

    private func updateDot() {
        guard isRecording || countdown != nil, !activeCameras.isEmpty, let dotAnchor else { dot.disarm(); return }
        dot.arm(from: dotAnchor)
    }

    func returnedToApp() { dot.dismiss() }

    func enteredBackground() {
        // Switching to a demo app must keep an active narration running.
        guard phase == .ready else { return }
        microphone.stop()
    }

    @ObservationIgnored private let microphone = MicCapture()
    @ObservationIgnored private let screen = ScreenCapture()

    @ObservationIgnored private var take: Take?
    @ObservationIgnored private var origin = CMTime.zero
    @ObservationIgnored private let sink = Sink()

    var isRecording: Bool { phase == .recording }
    var activeCameras: [Source] { CameraCapture.available.filter(on.contains) }
    var canRecord: Bool { countdown != nil || phase == .recording || (phase == .ready && !on.isEmpty) }

    init() {
        if let saved = UserDefaults.standard.stringArray(forKey: "sources") {
            on = Set(saved.compactMap(Source.init))
            wantsPhoneSound = UserDefaults.standard.object(forKey: "wantsPhoneSound") as? Bool ?? on.contains(.phone)
            if !on.contains(.screen) { on.remove(.phone) }
        }
        let sink = sink
        cameras.onFrame = { sink[$0]?.append($1, clock: $2) }
        microphone.onSamples = { sink[.mic]?.append($0, clock: nil) }
        screen.onSamples = { sink[$0]?.append($1, clock: $2, orientation: $3) }
    }

    func prepare() async {
        microphone.prepare()
        microphone.onMicsChanged = { [weak self] in MainActor.assumeIsolated { self?.refreshMics() } }
        screen.onStopped = { [weak self] in
            // Stopping from the system's own controls means the person is done.
            MainActor.assumeIsolated { _ = Task { await self?.screenEnded() } }
        }
        if !ScreenCapture.isAvailable { on.subtract([.screen, .phone]) }
        on = on.filter { !$0.isCamera || CameraCapture.available.contains($0) }
        refreshMics()
        if let id = UserDefaults.standard.string(forKey: "mic") { mic = mics.first { $0.id == id } }
        microphone.select(mic)
        if !activeCameras.isEmpty, await !allowed(.front) { on.subtract(Source.cameras) }
        cameras.use(activeCameras)
    }

    // MARK: Choosing what to record

    func canTurnOn(_ source: Source) -> Bool {
        guard phase == .ready || phase == .recording else { return false }
        if source == .phone { return on.contains(.screen) && !changingScreen }
        if source == .screen {
            if isRecording, on.contains(.screen), on.subtracting([.screen, .phone]).isEmpty { return false }
            return !changingScreen && (on.contains(.screen) || ScreenCapture.isAvailable)
        }
        // Before recording, picking a camera that can't join the others simply replaces them.
        if source.isCamera, isRecording, !on.contains(source) { return CameraCapture.canCombine(activeCameras + [source]) }
        return true
    }

    func toggle(_ source: Source) async {
        guard canTurnOn(source) else { return }
        if source == .screen { changingScreen = true }
        defer { if source == .screen { changingScreen = false } }
        on.contains(source) ? await turnOff(source) : await turnOn(source)
        if source == .phone { wantsPhoneSound = on.contains(.phone) }
        UserDefaults.standard.set(wantsPhoneSound, forKey: "wantsPhoneSound")
        UserDefaults.standard.set(on.map(\.rawValue), forKey: "sources")
    }

    private func turnOn(_ source: Source) async {
        if source.isCamera || source == .mic {
            guard await allowed(source) else { blocked = source; return }
        }
        switch source {
        case .screen:
            // Screen owns the system sharing session. Phone Sound only adds a writer.
            if isRecording {
                guard let filter = await screen.ask(), isRecording else { return }
                do { try await screen.start(filter) } catch {
                    problem = "Screen recording couldn't start."
                    return
                }
                guard isRecording else { await screen.stop(); return }
                open(.screen)
                if wantsPhoneSound { open(.phone) }
            }
            on.insert(.screen)
            if wantsPhoneSound { on.insert(.phone) }
        case .phone:
            on.insert(.phone)
            if isRecording { open(.phone) }
        case .mic:
            on.insert(.mic)
            if isRecording { open(.mic); microphone.start() }
        default:
            if !CameraCapture.canCombine(activeCameras + [source]) { on.subtract(Source.cameras) }
            on.insert(source)
            if isRecording { open(source); updateDot() }
            cameras.use(activeCameras)
        }
    }

    private func turnOff(_ source: Source) async {
        // The last feed can't be switched off mid-recording; the stop button does that.
        if isRecording, on.count == 1 { return }
        on.remove(source)
        if source == .screen { on.remove(.phone) }
        if source.isCamera { cameras.use(activeCameras) }
        guard isRecording else { return }
        switch source {
        case .mic: microphone.stop()
        case .screen:
            await screen.stop()
            await close(.phone)
        case .phone: break
        default: updateDot()
        }
        await close(source)
    }

    func choose(_ mic: Mic?) async {
        self.mic = mic
        UserDefaults.standard.set(mic?.id, forKey: "mic")
        microphone.select(mic)
        if !on.contains(.mic) { await toggle(.mic) }
    }

    private func refreshMics() {
        mics = microphone.mics()
        if let mic, !mics.contains(mic) { self.mic = nil; microphone.select(nil) }
    }

    private func allowed(_ source: Source) async -> Bool {
        if source == .mic { return await AVAudioApplication.requestRecordPermission() }
        return await AVCaptureDevice.requestAccess(for: .video)
    }

    // MARK: Recording

    func start() async {
        guard phase == .ready, !on.isEmpty else { return }
        phase = .starting
        if on.contains(.mic), await !allowed(.mic) { on.remove(.mic); blocked = .mic; phase = .ready; return }

        if on.contains(.screen) {
            guard let filter = await screen.ask() else { phase = .ready; return }
            // Establish sharing in the foreground so the user can switch apps during
            // the countdown. No feed has a writer until the countdown finishes.
            do { try await screen.start(filter) } catch {
                await screen.stop()
                phase = .ready
                problem = "Screen recording couldn't start."
                return
            }
        }

        UIApplication.shared.isIdleTimerDisabled = true
        // Activate the selected mic before leaving the foreground. The sink discards
        // all incoming samples until writers are installed at zero.
        if on.contains(.mic) { microphone.start() }
        countdown = 3
        updateDot()
        let task = Task { @MainActor in
            await Self.countDown { self.countdown = $0 }
        }
        countdownTask = task
        let completed = await task.value
        countdownTask = nil
        countdown = nil
        guard completed, !task.isCancelled else {
            await finish()
            phase = .ready
            return
        }

        let take = Take(name: Date().formatted(.dateTime.month(.abbreviated).day().hour().minute()))
        Library.write(take)
        self.take = take
        origin = CMClockGetTime(CMClockGetHostTimeClock())
        startedAt = Date()
        for source in on { open(source) }
        phase = .recording
        updateDot()
    }

    func cancelCountdown() { countdownTask?.cancel() }

    static func countDown(_ display: (Int?) -> Void) async -> Bool {
        let start = ContinuousClock.now
        do {
            for elapsed in 0..<3 {
                try await Task.sleep(until: start + .seconds(elapsed), clock: .continuous)
                display(3 - elapsed)
            }
            try await Task.sleep(until: start + .milliseconds(2920), clock: .continuous)
            // Clear the number before the first saved display frame.
            display(nil)
            try await Task.sleep(until: start + .seconds(3), clock: .continuous)
            return true
        } catch { return false }
    }

    /// Returns the finished recording.
    func stop() async -> Take? {
        guard phase == .recording else { return nil }
        phase = .saving
        await finish()
        defer { phase = .ready }
        guard var take else { return nil }
        self.take = nil
        take.clips.removeAll { ($0.duration ?? 0) < 0.1 }
        guard !take.videoSources.isEmpty || take.has(.mic) || take.has(.phone) else {
            try? FileManager.default.removeItem(at: take.folder)
            problem = "Nothing was recorded."
            return nil
        }
        Library.write(take)
        return take
    }

    @ObservationIgnored var onFinished: ((Take) -> Void)?

    private func screenEnded() async {
        if countdownTask != nil { cancelCountdown(); return }
        guard isRecording else { return }
        if let take = await stop() { onFinished?(take) }
    }

    private func finish() async {
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        dot.disarm()
        UIApplication.shared.isIdleTimerDisabled = false
        let writers = sink.removeAll()
        microphone.stop()
        await screen.stop()
        await withTaskGroup(of: Void.self) { group in
            for w in writers { group.addTask { await w.finish(at: end) } }
        }
        // Clip updates hop to the main actor; let the last ones land.
        await Task.yield()
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    }

    private func open(_ source: Source) {
        guard let take else { return }
        let existing = take.clips.filter { $0.source == source }.count
        sink[source] = FeedWriter(source: source, folder: take.folder, origin: origin, existing: existing) { [weak self] clip in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.record(clip) } }
        }
    }

    private func close(_ source: Source) async {
        let writer = sink[source]
        sink[source] = nil
        await writer?.finish(at: CMClockGetTime(CMClockGetHostTimeClock()))
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    }

    private func record(_ clip: Clip) {
        guard var take else { return }
        if let i = take.clips.firstIndex(where: { $0.id == clip.id }) { take.clips[i] = clip } else { take.clips.append(clip) }
        self.take = take
        Library.write(take)
    }
}

/// Lets capture threads find the right writer without touching the main thread.
private final class Sink: @unchecked Sendable {
    private let lock = NSLock()
    private var writers: [Source: FeedWriter] = [:]
    subscript(source: Source) -> FeedWriter? {
        get { lock.withLock { writers[source] } }
        set { lock.withLock { writers[source] = newValue } }
    }
    func removeAll() -> [FeedWriter] {
        lock.withLock { defer { writers = [:] }; return Array(writers.values) }
    }
}
