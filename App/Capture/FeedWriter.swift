import AVFoundation

/// Writes one source to disk. Starts a new file whenever the picture size, orientation or
/// audio format changes, so rotating the phone or plugging in a mic never breaks a recording.
final class FeedWriter {
    let source: Source
    private let folder: URL
    private let origin: CMTime
    private let onClip: (Clip) -> Void
    private let queue: DispatchQueue

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var clip: Clip?
    private var firstPTS = CMTime.zero
    private var lastEnd = CMTime.zero
    private var lastBuffer: CMSampleBuffer?
    private var count = 0
    private var closed = false
    private let finishing = DispatchGroup()

    /// `origin` is the host time at which the whole recording began.
    init(source: Source, folder: URL, origin: CMTime, existing: Int, onClip: @escaping (Clip) -> Void) {
        self.source = source
        self.folder = folder
        self.origin = origin
        self.count = existing
        self.onClip = onClip
        queue = DispatchQueue(label: "writer.\(source.rawValue)", qos: .userInitiated)
    }

    func append(_ buffer: CMSampleBuffer, clock: CMClock?, orientation: UInt32 = 1) {
        queue.async { self.write(buffer, clock: clock, orientation: orientation) }
    }

    func finish(at end: CMTime) async {
        await withCheckedContinuation { done in
            queue.async {
                self.close(at: end)
                self.closed = true
                self.finishing.notify(queue: self.queue) { done.resume() }
            }
        }
    }

    // MARK: Queue only

    private func write(_ raw: CMSampleBuffer, clock: CMClock?, orientation: UInt32) {
        guard !closed, raw.isValid, raw.dataReadiness == .ready, let format = raw.formatDescription else { return }
        let host = CMClockGetHostTimeClock()
        let original = raw.presentationTimeStamp
        let pts = clock.map { CMSyncConvertTime(original, from: $0, to: host) } ?? original
        guard pts.isNumeric, pts >= origin else { return }

        if writer != nil, needsNewFile(format: format, orientation: orientation, pts: pts) { close(at: lastEnd) }
        if writer == nil {
            guard open(format: format, orientation: orientation, at: pts) else { return }
        } else if source.isVideo, pts <= lastEnd {
            return
        } else if !source.isVideo {
            fillSilence(until: pts, format: format)
        }
        guard let input, input.isReadyForMoreMediaData, let shifted = shift(raw, by: pts - original) else { return }
        guard input.append(shifted) else {
            if writer?.status == .failed { close(at: lastEnd) }
            return
        }
        if source.isVideo {
            lastEnd = pts
            if source == .screen { lastBuffer = shifted }
        } else {
            lastEnd = pts + CMTime(value: CMTimeValue(raw.numSamples), timescale: CMTimeScale(format.audioStreamBasicDescription?.mSampleRate ?? 48000))
        }
    }

    private func needsNewFile(format: CMFormatDescription, orientation: UInt32, pts: CMTime) -> Bool {
        guard let clip else { return true }
        let gap = (pts - lastEnd).seconds
        if source.isVideo {
            let d = format.dimensions
            // A still screen sends no frames, so only a camera gap means the feed really stopped.
            return Int(d.width) != clip.width || Int(d.height) != clip.height || orientation != clip.orientation
                || (source.isCamera && gap > 1)
        }
        guard let a = format.audioStreamBasicDescription else { return true }
        return Int(a.mSampleRate) != clip.width || Int(a.mChannelsPerFrame) != clip.height || gap > 10
    }

    private func open(format: CMFormatDescription, orientation: UInt32, at pts: CMTime) -> Bool {
        count += 1
        let ext = source.isVideo ? "mov" : "m4a"
        let name = count == 1 ? "\(source.name).\(ext)" : "\(source.name) \(count).\(ext)"
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        guard let w = try? AVAssetWriter(outputURL: url, fileType: source.isVideo ? .mov : .m4a) else { return false }
        w.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)

        var clip = Clip(source: source, file: name, start: (pts - origin).seconds)
        let input: AVAssetWriterInput
        if source.isVideo {
            let d = format.dimensions
            let pixels = Double(d.width) * Double(d.height)
            clip.width = Int(d.width); clip.height = Int(d.height); clip.orientation = orientation
            input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: Int(d.width) & ~1,
                AVVideoHeightKey: Int(d.height) & ~1,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: Int(max(6_000_000, pixels * 5)),
                    AVVideoExpectedSourceFrameRateKey: source == .screen ? 60 : 30,
                ] as [String: Any],
            ])
            input.transform = Self.transform(orientation)
        } else {
            let a = format.audioStreamBasicDescription
            clip.width = Int(a?.mSampleRate ?? 48000); clip.height = Int(a?.mChannelsPerFrame ?? 1)
            let channels = min(2, max(1, clip.height))
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels * 96_000,
            ])
        }
        input.expectsMediaDataInRealTime = true
        guard w.canAdd(input) else { return false }
        w.add(input)
        guard w.startWriting() else { return false }
        w.startSession(atSourceTime: pts)
        writer = w
        self.input = input
        self.clip = clip
        firstPTS = pts
        lastEnd = pts
        onClip(clip)
        return true
    }

    private func close(at end: CMTime) {
        guard let writer, let input, var clip else { return }
        // Hold the last screen frame so a still screen lasts until the recording stops.
        if source == .screen, let last = lastBuffer, writer.status == .writing, end > lastEnd,
           input.isReadyForMoreMediaData, let hold = shift(last, by: end - last.presentationTimeStamp) {
            if input.append(hold) { lastEnd = end }
        }
        clip.duration = max(0, (lastEnd - firstPTS).seconds)
        self.writer = nil
        self.input = nil
        self.clip = nil
        lastBuffer = nil
        guard writer.status == .writing else { onClip(clip); return }
        input.markAsFinished()
        // Without this the last frame would be stretched by as long as the gap before it.
        writer.endSession(atSourceTime: source == .screen ? lastEnd + CMTime(value: 1, timescale: 60) : (source.isVideo ? lastEnd + CMTime(value: 1, timescale: 30) : lastEnd))
        finishing.enter()
        writer.finishWriting { [onClip, finishing] in
            onClip(clip)
            finishing.leave()
        }
    }

    private func shift(_ buffer: CMSampleBuffer, by delta: CMTime) -> CMSampleBuffer? {
        if delta == .zero { return buffer }
        guard var timing = try? buffer.sampleTimingInfos() else { return nil }
        for i in timing.indices {
            timing[i].presentationTimeStamp = timing[i].presentationTimeStamp + delta
            timing[i].decodeTimeStamp = .invalid
        }
        return try? CMSampleBuffer(copying: buffer, withNewTiming: timing)
    }

    private func fillSilence(until pts: CMTime, format: CMFormatDescription) {
        guard let asbd = format.audioStreamBasicDescription, asbd.mFormatID == kAudioFormatLinearPCM else { return }
        let rate = asbd.mSampleRate
        var missing = Int((pts - lastEnd).seconds * rate)
        guard Double(missing) / rate > 0.05 else { return }
        let planes = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 ? Int(asbd.mChannelsPerFrame) : 1
        while missing > 0 {
            let frames = min(missing, Int(rate))
            missing -= frames
            let bytes = frames * Int(asbd.mBytesPerFrame) * planes
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                               customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                               flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard let block else { return }
            CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
            var sample: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format,
                                                                 sampleCount: frames, presentationTimeStamp: lastEnd,
                                                                 packetDescriptions: nil, sampleBufferOut: &sample)
            guard let sample, let input, input.isReadyForMoreMediaData, input.append(sample) else { return }
            lastEnd = lastEnd + CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(rate))
        }
    }

    /// Makes the original files play upright in other apps.
    private static func transform(_ orientation: UInt32) -> CGAffineTransform {
        switch orientation {
        case 3: CGAffineTransform(rotationAngle: .pi)
        case 6: CGAffineTransform(rotationAngle: .pi / 2)
        case 8: CGAffineTransform(rotationAngle: -.pi / 2)
        default: .identity
        }
    }
}
