import AVFoundation

/// Turns a recording plus its edit into something AVFoundation can play or export.
struct Program {
    struct Loaded {
        let clip: Clip
        let track: AVAssetTrack
        let range: CMTimeRange
        let asset: AVURLAsset
    }

    let take: Take
    let loaded: [Loaded]
    let screenAspect: Double

    init(take: Take) async {
        self.take = take
        var all: [Loaded] = []
        for clip in take.clips {
            let asset = AVURLAsset(url: take.url(clip), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let track = try? await asset.loadTracks(withMediaType: clip.source.isVideo ? .video : .audio).first,
                  let range = try? await track.load(.timeRange) else { continue }
            all.append(Loaded(clip: clip, track: track, range: range, asset: asset))
        }
        loaded = all
        let size = take.clips.first { $0.source == .screen }?.displaySize ?? CGSize(width: 9, height: 19.5)
        screenAspect = size.height > 0 ? size.width / size.height : 0.46
    }

    struct Built {
        let composition: AVMutableComposition
        let tracks: [Source: CMPersistentTrackID]
        let insertionError: Error?
    }

    /// Ranges of the recording that play back to back. Changing only what is shown never changes these,
    /// so switching views during playback doesn't interrupt it.
    struct Span: Equatable { var start, end, speed: Double }

    static func spans(_ edit: Edit) -> [Span] {
        edit.shots.reduce(into: []) { out, s in
            if let last = out.last, last.speed == s.speed, abs(last.end - s.start) < 0.001 { out[out.count - 1].end = s.end }
            else { out.append(Span(start: s.start, end: s.end, speed: s.speed)) }
        }
    }

    static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }

    func build(_ edit: Edit) -> Built {
        let composition = AVMutableComposition()
        var tracks: [Source: AVMutableCompositionTrack] = [:]
        var insertionError: Error?
        let ordered = loaded.sorted { $0.clip.start < $1.clip.start }
        var cursor = 0.0
        for span in Self.spans(edit) {
            let length = span.end - span.start
            for item in ordered {
                let clip = item.clip
                let a = max(span.start, clip.start), b = min(span.end, clip.start + item.range.duration.seconds)
                guard b - a > 0.01 else { continue }
                let track: AVMutableCompositionTrack
                if let t = tracks[clip.source] { track = t } else {
                    guard let t = composition.addMutableTrack(withMediaType: clip.source.isVideo ? .video : .audio,
                                                              preferredTrackID: kCMPersistentTrackID_Invalid) else {
                        insertionError = CocoaError(.fileReadCorruptFile)
                        continue
                    }
                    tracks[clip.source] = t
                    track = t
                }
                let from = CMTimeRange(start: item.range.start + Self.time(a - clip.start), duration: Self.time(b - a))
                let at = Self.time(cursor + a - span.start)
                do {
                    // Preserve early microphone audio. Hold the first available picture
                    // over capture startup instead of producing a black poster frame.
                    if cursor == 0, clip.source.isVideo, at > .zero,
                       !tracks.contains(where: { $0.key.isVideo && !$0.value.segments.isEmpty }) {
                        let tick = CMTime(value: 1, timescale: 600)
                        try track.insertTimeRange(CMTimeRange(start: from.start, duration: tick), of: item.track, at: .zero)
                        track.scaleTimeRange(CMTimeRange(start: .zero, duration: tick), toDuration: at)
                    }
                    try track.insertTimeRange(from, of: item.track, at: at)
                } catch { insertionError = error }
            }
            if span.speed != 1 {
                composition.scaleTimeRange(CMTimeRange(start: Self.time(cursor), end: Self.time(cursor + length)),
                                           toDuration: Self.time(length / span.speed))
            }
            cursor += length / span.speed
        }
        return Built(composition: composition, tracks: tracks.mapValues(\.trackID), insertionError: insertionError)
    }

    func video(_ edit: Edit, _ built: Built, scale: Double, monitor: FeedMonitor?) -> AVVideoComposition? {
        let tracks = built.tracks.filter { $0.key.isVideo }
        guard !tracks.isEmpty else { return nil }
        let clips = loaded.map(\.clip)
        var cursor = 0.0
        var instructions: [ShotInstruction] = []
        for (i, shot) in edit.shots.enumerated() {
            let start = Self.time(cursor)
            cursor += shot.length
            var end = Self.time(cursor)
            if i == edit.shots.count - 1 { end = max(end, built.composition.duration) }
            guard end > start else { continue }
            // Export decodes only what a shot shows. The editor decodes everything, for its live buttons.
            var needed = tracks
            if monitor == nil {
                let covered = shot.look.sources.allSatisfy { s in
                    clips.contains { $0.source == s && $0.start <= shot.start + 0.05 && $0.end >= shot.end - 0.05 }
                }
                if covered { needed = tracks.filter { shot.look.sources.contains($0.key) } }
            }
            instructions.append(ShotInstruction(range: CMTimeRange(start: start, end: end), shot: shot, tracks: needed,
                                                clips: clips, screenAspect: screenAspect, monitor: monitor))
        }
        let v = AVMutableVideoComposition()
        v.customVideoCompositorClass = Compositor.self
        v.renderSize = CGSize(width: edit.canvas.size.width * scale, height: edit.canvas.size.height * scale)
        let smooth = monitor == nil && take.has(.screen)
        v.frameDuration = CMTime(value: 1, timescale: smooth ? 60 : 30)
        v.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        v.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        v.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        v.instructions = instructions
        return v
    }

    func audio(_ edit: Edit, _ built: Built) -> AVAudioMix {
        let mix = AVMutableAudioMix()
        mix.inputParameters = [(Source.mic, \Shot.mic), (.phone, \Shot.phone)].compactMap { source, level in
            guard let id = built.tracks[source], let track = built.composition.track(withTrackID: id) else { return nil }
            let p = AVMutableAudioMixInputParameters(track: track)
            p.audioTimePitchAlgorithm = .timeDomain
            var cursor = 0.0
            var previous: Double?
            for shot in edit.shots {
                let volume = shot[keyPath: level]
                if let previous, previous != volume {
                    // A very short fade, so changing levels doesn't click.
                    p.setVolumeRamp(fromStartVolume: Float(previous), toEndVolume: Float(volume),
                                    timeRange: CMTimeRange(start: Self.time(cursor), duration: Self.time(min(0.06, shot.length / 2))))
                } else if previous == nil {
                    p.setVolume(Float(volume), at: .zero)
                }
                previous = volume
                cursor += shot.length
            }
            return p
        }
        return mix
    }

    func export(_ edit: Edit, fourK: Bool, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let built = build(edit)
        if let error = built.insertionError { throw error }
        let audioOnly = take.videoSources.isEmpty
        guard audioOnly || built.tracks.keys.contains(where: { $0.isVideo }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let preset = audioOnly ? AVAssetExportPresetAppleM4A :
            (fourK ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality)
        guard let session = AVAssetExportSession(asset: built.composition, presetName: preset) else { throw CocoaError(.fileWriteUnknown) }
        session.videoComposition = video(edit, built, scale: fourK ? 2 : 1, monitor: nil)
        session.audioMix = audio(edit, built)
        session.audioTimePitchAlgorithm = .timeDomain
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Export", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        session.shouldOptimizeForNetworkUse = true
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = take.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        let url = folder.appendingPathComponent(name + (audioOnly ? ".m4a" : ".mp4"))
        let watcher = Task {
            for await state in session.states(updateInterval: 0.2) {
                if case .exporting(let p) = state { await progress(p.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }
        do {
            try await session.export(to: url, as: audioOnly ? .m4a : .mp4)
            try Task.checkCancellation()
            let file = AVURLAsset(url: url)
            guard try await file.load(.isPlayable), try await file.load(.duration).seconds > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if !audioOnly {
                let decoder = AVAssetImageGenerator(asset: file)
                decoder.maximumSize = CGSize(width: 320, height: 320)
                decoder.requestedTimeToleranceAfter = .zero
                _ = try await decoder.image(at: .zero)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return url
    }
}
