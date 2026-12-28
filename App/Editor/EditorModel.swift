import AVFoundation
import Observation
import UIKit

@MainActor @Observable
final class EditorModel {
    private(set) var take: Take
    private(set) var edit: Edit
    private(set) var ready = false
    private(set) var isPlaying = false
    /// Position in the finished video, in seconds.
    private(set) var time = 0.0
    private(set) var pictures: [Source: CGImage] = [:]
    var focus: Source

    let player = AVPlayer()
    let thumbnails: Thumbnails
    @ObservationIgnored private var program: Program?
    @ObservationIgnored private var built: Program.Built?
    @ObservationIgnored private var spans: [Program.Span] = []
    @ObservationIgnored private let monitor = FeedMonitor()
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var pendingSeek: (time: Double, scrubbing: Bool)?
    @ObservationIgnored private var gestureStart: Edit?
    private var undoStack: [Edit] = []
    private var redoStack: [Edit] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var duration: Double { edit.duration }
    var index: Int { edit.locate(time).index }
    var shot: Shot { edit.shots[index] }
    func jump(forward: Bool) {
        pause()
        let (i, start) = edit.locate(time)
        if forward { seek(start + shot.length) }
        else if time > start + 0.05 || i == 0 { seek(start) }
        else { seek(edit.shots.prefix(i - 1).reduce(0) { $0 + $1.length }) }
    }

    func switchMain(_ source: Source) {
        let look = shot.look
        let second = source == look.second ? look.main : look.second
        show(Look(layout: look.layout, main: source, second: second))
    }

    func setLayout(_ layout: Layout) {
        let look = shot.look
        let other = look.second ?? take.videoSources.first { $0 != look.main }
        show(Look(layout: layout, main: look.main, second: layout == .full ? nil : other))
    }

    var screenAspect: Double {
        let sourceTime = shot.start + (time - edit.locate(time).start) * shot.speed
        guard let size = take.clips.first(where: {
            $0.source == .screen && $0.start <= sourceTime && sourceTime < $0.end
        })?.displaySize, size.height > 0 else { return program?.screenAspect ?? 0.46 }
        return size.width / size.height
    }
    var canSplit: Bool {
        let (i, start) = edit.locate(time)
        return time - start > 0.2 && edit.shots[i].length - (time - start) > 0.2
    }

    init(take: Take) {
        self.take = take
        let edit = take.edit ?? .initial(for: take)
        self.edit = edit
        focus = edit.shots[0].look.main
        thumbnails = Thumbnails(take: take)
        monitor.onPictures = { [weak self] p in MainActor.assumeIsolated { self?.pictures.merge(p) { $1 } } }
    }

    func open() async {
        guard !ready else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        program = await Program(take: take)
        player.actionAtItemEnd = .pause
        refresh()
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying, !self.seeking else { return }
                self.time = min(t.seconds, self.duration)
                self.keepFocusValid()
            }
        }
        statusObserver = player.observe(\.timeControlStatus) { [weak self] p, _ in
            let playing = p.timeControlStatus != .paused
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.isPlaying = playing } }
        }
        ready = true
    }

    func shut() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.replaceCurrentItem(with: nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Playback

    func togglePlay() {
        if isPlaying { player.pause(); return }
        if time >= duration - 0.1 { seek(0) }
        player.play()
    }

    func pause() { if isPlaying { player.pause() } }

    func seek(_ t: Double, scrubbing: Bool = false) {
        time = min(max(t, 0), duration)
        keepFocusValid()
        pendingSeek = (time, scrubbing)
        pump()
    }

    /// One seek at a time, always finishing on the newest position, keeps scrubbing smooth.
    private func pump() {
        guard !seeking, let (t, scrubbing) = pendingSeek else { return }
        pendingSeek = nil
        seeking = true
        let slack = scrubbing ? CMTime(value: 1, timescale: 15) : .zero
        player.seek(to: Program.time(min(t, max(0, duration - 0.02))), toleranceBefore: slack, toleranceAfter: slack) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.seeking = false
                    self?.pump()
                }
            }
        }
    }

    // MARK: Editing

    /// While playing, picking a view cuts to it at that moment. While paused, it changes the current shot.
    func show(_ look: Look) {
        let (i, start) = edit.locate(time)
        guard edit.shots[i].look != look else { return }
        change { e in
            if isPlaying, time - start > 0.2, time < duration {
                Self.cut(&e, at: i, offset: time - start)
                e.shots[i + 1].look = look
            } else {
                e.shots[i].look = look
            }
        }
        focus = look.main
    }

    func split() {
        guard canSplit else { return }
        let (i, start) = edit.locate(time)
        change { Self.cut(&$0, at: i, offset: time - start) }
    }

    private static func cut(_ e: inout Edit, at i: Int, offset: Double) {
        let point = e.shots[i].start + offset * e.shots[i].speed
        var tail = e.shots[i]
        tail.id = UUID()
        tail.start = point
        e.shots[i].end = point
        e.shots.insert(tail, at: i + 1)
    }

    func deleteShot() {
        guard edit.shots.count > 1 else { return }
        let (i, start) = edit.locate(time)
        change { $0.shots.remove(at: i) }
        seek(min(start, duration))
    }

    func updateShot(_ body: (inout Shot) -> Void) {
        let i = index
        change { body(&$0.shots[i]) }
    }

    func updateFocused(_ body: (inout Framing) -> Void) { updateShot { $0.setFraming(focus, body) } }

    func useFramingEverywhere() {
        let s = shot
        change { e in for i in e.shots.indices { e.shots[i].copyStyle(from: s) } }
    }

    func useSoundEverywhere() {
        let s = shot
        change { e in for i in e.shots.indices { e.shots[i].mic = s.mic; e.shots[i].phone = s.phone } }
    }

    func setCanvas(_ c: CanvasShape) { change { $0.canvas = c } }

    func change(_ body: (inout Edit) -> Void) {
        var next = edit
        body(&next)
        guard next != edit else { return }
        if gestureStart == nil { remember(edit) }
        edit = next
        refresh()
        if gestureStart == nil { persist() }
    }

    /// Groups a whole drag or pinch into one undo step.
    func beginGesture() { if gestureStart == nil { gestureStart = edit } }
    func endGesture() {
        guard let start = gestureStart else { return }
        gestureStart = nil
        if start != edit { remember(start); persist() }
        refresh()
    }

    private func remember(_ e: Edit) {
        undoStack.append(e)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack = []
    }

    func undo() {
        guard let e = undoStack.popLast() else { return }
        redoStack.append(edit)
        restore(e)
    }

    func redo() {
        guard let e = redoStack.popLast() else { return }
        undoStack.append(edit)
        restore(e)
    }

    private func restore(_ e: Edit) {
        edit = e
        refresh()
        seek(time)
        persist()
    }

    private func keepFocusValid() {
        let sources = shot.look.sources
        if !sources.contains(focus) { focus = sources[0] }
    }

    private func persist() {
        take.edit = edit
        Library.write(take)
    }

    private func refresh() {
        guard let program else { return }
        let next = Program.spans(edit)
        keepFocusValid()
        if built == nil || next != spans {
            // Trimming rebuilds once, when the finger lifts.
            if gestureStart != nil { return }
            spans = next
            let b = program.build(edit)
            built = b
            let resume = isPlaying
            let item = AVPlayerItem(asset: b.composition)
            item.videoComposition = program.video(edit, b, scale: 2.0 / 3, monitor: monitor)
            item.audioMix = program.audio(edit, b)
            item.audioTimePitchAlgorithm = .timeDomain
            player.replaceCurrentItem(with: item)
            time = min(time, duration)
            seeking = false
            seek(time)
            if resume { player.play() }
        } else if let b = built, let item = player.currentItem {
            item.videoComposition = program.video(edit, b, scale: 2.0 / 3, monitor: monitor)
            item.audioMix = program.audio(edit, b)
        }
    }

    func export(fourK: Bool, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        pause()
        let p = if let program { program } else { await Program(take: take) }
        return try await p.export(edit, fourK: fourK, progress: progress)
    }
}

/// Filmstrip pictures, made on demand.
@MainActor @Observable
final class Thumbnails {
    private var images: [Key: CGImage] = [:]
    @ObservationIgnored private var asked: Set<Key> = []
    @ObservationIgnored private var generators: [UUID: AVAssetImageGenerator] = [:]
    private let take: Take

    struct Key: Hashable { let source: Source; let second: Int }

    init(take: Take) { self.take = take }

    func image(_ source: Source, at t: Double) -> CGImage? {
        let key = Key(source: source, second: Int(t))
        if let hit = images[key] { return hit }
        if !asked.contains(key) {
            asked.insert(key)
            Task { await make(key) }
        }
        return nil
    }

    private func make(_ key: Key) async {
        let t = Double(key.second) + 0.3
        guard let clip = take.clips.first(where: { $0.source == key.source && t >= $0.start && t <= $0.end })
                ?? take.clips.first(where: { $0.source == key.source && abs($0.start - t) < 1.5 }) else { return }
        let g = generators[clip.id] ?? {
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: take.url(clip)))
            g.appliesPreferredTrackTransform = true
            g.maximumSize = CGSize(width: 160, height: 160)
            g.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
            g.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
            generators[clip.id] = g
            return g
        }()
        let at = CMTime(seconds: max(0, t - clip.start), preferredTimescale: 600)
        if let made = try? await g.image(at: at).image { images[key] = made }
    }

    static func poster(_ take: Take) async -> CGImage? {
        guard let source = take.videoSources.first, let clip = take.clips.first(where: { $0.source == source }) else { return nil }
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: take.url(clip)))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 600, height: 600)
        g.requestedTimeToleranceBefore = .positiveInfinity
        g.requestedTimeToleranceAfter = .positiveInfinity
        return try? await g.image(at: CMTime(seconds: (clip.duration ?? 0) / 2, preferredTimescale: 600)).image
    }
}
