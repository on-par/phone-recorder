import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

/// Everything the renderer needs for one shot in the finished video.
final class ShotInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    let shot: Shot
    let tracks: [Source: CMPersistentTrackID]
    let clips: [Clip]
    let screenAspect: Double
    let monitor: FeedMonitor?

    init(range: CMTimeRange, shot: Shot, tracks: [Source: CMPersistentTrackID], clips: [Clip], screenAspect: Double, monitor: FeedMonitor?) {
        timeRange = range
        self.shot = shot
        self.tracks = tracks
        self.clips = clips
        self.screenAspect = screenAspect
        self.monitor = monitor
        requiredSourceTrackIDs = tracks.values.map { NSNumber(value: $0) }
    }

    func clip(_ source: Source, at time: CMTime) -> Clip? {
        let t = shot.start + (time - timeRange.start).seconds * shot.speed
        return clips.first { $0.source == source && t >= $0.start && t < $0.end }
            ?? clips.filter { $0.source == source }.min { abs($0.start - t) < abs($1.start - t) }
    }
}

/// Small live pictures of every feed, for the switcher buttons.
final class FeedMonitor: @unchecked Sendable {
    var onPictures: (([Source: CGImage]) -> Void)?
    private var last = 0.0
    private let lock = NSLock()

    func isDue() -> Bool {
        lock.withLock {
            let now = CACurrentMediaTime()
            guard now - last > 0.12 else { return false }
            last = now
            return true
        }
    }
    func send(_ pictures: [Source: CGImage]) { DispatchQueue.main.async { self.onPictures?(pictures) } }
}

final class Compositor: NSObject, AVVideoCompositing {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange],
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]
    private let queue = DispatchQueue(label: "compositor", qos: .userInteractive)
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let color = CGColorSpace(name: CGColorSpace.itur_709)!

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async {
            autoreleasepool {
                guard let instruction = request.videoCompositionInstruction as? ShotInstruction,
                      let output = request.renderContext.newPixelBuffer() else {
                    request.finish(with: NSError(domain: "Compositor", code: 1))
                    return
                }
                self.render(request, instruction, into: output)
                request.finish(withComposedVideoFrame: output)
            }
        }
    }

    private func render(_ request: AVAsynchronousVideoCompositionRequest, _ instruction: ShotInstruction, into output: CVPixelBuffer) {
        let size = request.renderContext.size
        let canvas = CGRect(origin: .zero, size: size)
        let shot = instruction.shot
        var feeds: [Source: CIImage] = [:]
        for (source, id) in instruction.tracks {
            guard let buffer = request.sourceFrame(byTrackID: id), let clip = instruction.clip(source, at: request.compositionTime) else { continue }
            let orientation = CGImagePropertyOrientation(rawValue: clip.orientation) ?? .up
            feeds[source] = CIImage(cvPixelBuffer: buffer).oriented(orientation).atOrigin()
        }

        let aspect = feeds[.screen].map { $0.extent.width / $0.extent.height } ?? instruction.screenAspect
        var frames = shot.frames(canvas: size, screenAspect: aspect).filter { feeds[$0.0] != nil }
        // If a feed wasn't recording at this moment, fill the picture with whatever was.
        if frames.count == 1 || shot.look.layout == .full, let only = frames.first?.0 {
            frames = [(only, CGRect(x: 0, y: 0, width: 1, height: 1))]
        } else if frames.isEmpty, let other = Source.video.first(where: { feeds[$0] != nil }) {
            frames = [(other, CGRect(x: 0, y: 0, width: 1, height: 1))]
        }

        var picture = CIImage(color: .black).cropped(to: canvas)
        for (i, (source, unit)) in frames.enumerated() {
            guard let feed = feeds[source] else { continue }
            let rect = CGRect(x: unit.minX * size.width, y: (1 - unit.maxY) * size.height,
                              width: unit.width * size.width, height: unit.height * size.height).integral
            let placed = place(feed, in: rect, framing: shot.framing(source))
            if i == 1, shot.look.layout == .bubble {
                picture = bubble(placed, rect: rect, round: source.isCamera, over: picture)
            } else {
                picture = placed.composited(over: picture)
            }
        }
        Self.context.render(picture.cropped(to: canvas), to: output, bounds: canvas, colorSpace: Self.color)

        if let monitor = instruction.monitor, monitor.isDue() {
            monitor.send(feeds.compactMapValues { feed in
                let s = 200 / max(feed.extent.width, feed.extent.height)
                let small = feed.transformed(by: .init(scaleX: s, y: s))
                return Self.context.createCGImage(small, from: small.extent.integral.insetBy(dx: 1, dy: 1))
            })
        }
    }

    /// Fits, zooms, moves and turns a feed inside its frame. Empty space gets a soft blur of the same picture.
    private func place(_ feed: CIImage, in rect: CGRect, framing: Framing) -> CIImage {
        var image = feed
        for _ in 0..<((framing.turns % 4 + 4) % 4) { image = image.oriented(.right).atOrigin() }
        let e = image.extent
        let fit = min(rect.width / e.width, rect.height / e.height)
        let fill = max(rect.width / e.width, rect.height / e.height)
        let s = (framing.fill ? fill : fit) * framing.zoom
        let w = e.width * s, h = e.height * s
        let x = rect.midX - w / 2 + framing.x * rect.width
        let y = rect.midY - h / 2 - framing.y * rect.height
        let placed = image.transformed(by: CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: x, ty: y), highQualityDownsample: s < 0.6)
            .cropped(to: rect)
        if placed.extent.insetBy(dx: -2, dy: -2).contains(rect) { return placed }

        let tiny = 48 / max(e.width, e.height)
        let small = image.transformed(by: .init(scaleX: tiny, y: tiny))
        let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: 3).cropped(to: small.extent)
        let up = fill / tiny * 1.05
        let backdrop = blurred
            .transformed(by: CGAffineTransform(a: up, b: 0, c: 0, d: up, tx: rect.midX - small.extent.width * up / 2, ty: rect.midY - small.extent.height * up / 2))
            .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.12, kCIInputSaturationKey: 0.9])
            .cropped(to: rect)
        return placed.composited(over: backdrop)
    }

    private func bubble(_ image: CIImage, rect: CGRect, round: Bool, over background: CIImage) -> CIImage {
        let shape = CIFilter.roundedRectangleGenerator()
        shape.extent = rect
        shape.radius = Float(min(rect.width, rect.height) * (round ? 0.5 : 0.09))
        shape.color = .white
        guard let mask = shape.outputImage else { return image.composited(over: background) }
        let shadow = mask
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.35),
            ])
            .applyingGaussianBlur(sigma: rect.width * 0.04)
            .transformed(by: .init(translationX: 0, y: -rect.width * 0.015))
        let cut = image.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask])
        return cut.composited(over: shadow.composited(over: background))
    }
}

private extension CIImage {
    func atOrigin() -> CIImage { transformed(by: .init(translationX: -extent.minX, y: -extent.minY)) }
}
