import AVFoundation
import ImageIO
import Observation

/// Anything that can be recorded. Each source is written to its own file.
enum Source: String, Codable, CaseIterable, Identifiable {
    case screen, front, back, ultraWide, telephoto, mic, phone

    var id: String { rawValue }
    var isCamera: Bool { [.front, .back, .ultraWide, .telephoto].contains(self) }
    var isVideo: Bool { self == .screen || isCamera }

    static let cameras: [Source] = [.front, .back, .ultraWide, .telephoto]
    static let video: [Source] = [.screen] + cameras

    var name: String {
        switch self {
        case .screen: "Screen"
        case .front: "Front"
        case .back: "Back"
        case .ultraWide: "Ultra Wide"
        case .telephoto: "Telephoto"
        case .mic: "Microphone"
        case .phone: "Phone Sound"
        }
    }

    var icon: String {
        switch self {
        case .screen: "iphone"
        case .front: "person.crop.circle"
        case .back: "camera"
        case .ultraWide: "arrow.up.left.and.arrow.down.right"
        case .telephoto: "scope"
        case .mic: "mic"
        case .phone: "speaker.wave.2"
        }
    }
}

/// ScreenCaptureKit may send portrait pixel buffers even when the interface is sideways.
/// Prefer explicit rotation metadata. Never turn an already wide frame a second time
/// just because the phone is horizontal.
enum ScreenOrientation {
    static func resolve(width: Int32, height: Int32, reported: UInt32?, fallback: UInt32) -> UInt32 {
        if let reported, (2...8).contains(reported) { return reported }
        return width < height ? fallback : 1
    }
}

/// One continuous file from one source, placed on the recording's shared clock.
struct Clip: Codable, Identifiable, Equatable {
    var id = UUID()
    var source: Source
    var file: String
    var start: Double
    /// Nil until the file is finished; recovered from the file itself after a crash.
    var duration: Double?
    var width = 0
    var height = 0
    var orientation: UInt32 = 1

    var end: Double { start + (duration ?? 0) }
    var displaySize: CGSize {
        orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }
}

struct Take: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var date = Date()
    var clips: [Clip] = []
    var edit: Edit?

    var folder: URL { Library.root.appendingPathComponent(id.uuidString, isDirectory: true) }
    var duration: Double { clips.map(\.end).max() ?? 0 }
    var videoSources: [Source] { Source.video.filter { s in clips.contains { $0.source == s } } }
    func url(_ clip: Clip) -> URL { folder.appendingPathComponent(clip.file) }
    func has(_ source: Source) -> Bool { clips.contains { $0.source == source } }
}

// MARK: - Edit

enum Layout: String, Codable { case full, bubble, split }

enum CanvasShape: String, Codable, CaseIterable, Identifiable {
    case tall, wide, square
    var id: String { rawValue }
    var name: String { switch self { case .tall: "Tall"; case .wide: "Wide"; case .square: "Square" } }
    var icon: String { switch self { case .tall: "rectangle.portrait"; case .wide: "rectangle"; case .square: "square" } }
    /// Pixel size with a 1080 short side.
    var size: CGSize {
        switch self {
        case .tall: CGSize(width: 1080, height: 1920)
        case .wide: CGSize(width: 1920, height: 1080)
        case .square: CGSize(width: 1080, height: 1080)
        }
    }
}

struct Framing: Codable, Equatable {
    var zoom = 1.0
    /// Offset as a fraction of the frame the feed is shown in. Positive y is down.
    var x = 0.0
    var y = 0.0
    var turns = 0
    var fill = true
}

/// What is on screen: one feed, or two arranged together.
struct Look: Codable, Equatable, Hashable {
    var layout: Layout
    var main: Source
    var second: Source?

    var sources: [Source] { [main] + (second.map { [$0] } ?? []) }
}

/// A range of the recording and how it is shown. The finished video is every shot in order.
struct Shot: Codable, Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var speed = 1.0
    var look: Look
    var framing: [String: Framing] = [:]
    var bubbleX = 0.78
    var bubbleY = 0.84
    var bubbleSize = 0.34
    var mic = 1.0
    var phone = 1.0

    var length: Double { (end - start) / speed }

    func framing(_ s: Source) -> Framing { framing[s.rawValue] ?? Framing(fill: s.isCamera) }
    mutating func setFraming(_ s: Source, _ change: (inout Framing) -> Void) {
        var f = framing(s)
        change(&f)
        framing[s.rawValue] = f
    }

    mutating func copyStyle(from o: Shot) {
        framing = o.framing
        bubbleX = o.bubbleX; bubbleY = o.bubbleY; bubbleSize = o.bubbleSize
    }

    /// Where each feed sits, in a unit square with a top-left origin.
    /// Used by the renderer and by touch handling, so they always agree.
    func frames(canvas: CGSize, screenAspect: Double) -> [(Source, CGRect)] {
        guard let second = look.second else { return [(look.main, CGRect(x: 0, y: 0, width: 1, height: 1))] }
        switch look.layout {
        case .full:
            return [(look.main, CGRect(x: 0, y: 0, width: 1, height: 1))]
        case .split where canvas.width > canvas.height:
            return [(look.main, CGRect(x: 0, y: 0, width: 0.5, height: 1)),
                    (second, CGRect(x: 0.5, y: 0, width: 0.5, height: 1))]
        case .split:
            return [(look.main, CGRect(x: 0, y: 0, width: 1, height: 0.5)),
                    (second, CGRect(x: 0, y: 0.5, width: 1, height: 0.5))]
        case .bubble:
            let side = bubbleSize * min(canvas.width, canvas.height)
            var w = side, h = side
            if second == .screen {
                let sideways = framing(.screen).turns % 2 != 0
                let aspect = sideways ? 1 / screenAspect : screenAspect
                if aspect < 1 { h = side * 1.3; w = h * aspect } else { w = side * 1.3; h = w / aspect }
            }
            let nw = w / canvas.width, nh = h / canvas.height
            let x = min(max(bubbleX - nw / 2, 0.02), max(0.02, 0.98 - nw))
            let y = min(max(bubbleY - nh / 2, 0.02), max(0.02, 0.98 - nh))
            return [(look.main, CGRect(x: 0, y: 0, width: 1, height: 1)),
                    (second, CGRect(x: x, y: y, width: nw, height: nh))]
        }
    }
}

struct Edit: Codable, Equatable {
    var canvas: CanvasShape
    var shots: [Shot]

    var duration: Double { shots.reduce(0) { $0 + $1.length } }

    static func initial(for take: Take) -> Edit {
        let sources = take.videoSources
        let main = sources.first ?? .screen
        let second = sources.dropFirst().first
        // A brief setup or stop in portrait should not dictate a landscape demo.
        let primary = take.clips.filter { $0.source == main }
        let balance = primary.reduce(0.0) { total, clip in
            let wide = clip.displaySize.width > clip.displaySize.height
            return total + (wide ? 1 : -1) * (clip.duration ?? 0)
        }
        let first = primary.first?.displaySize ?? .zero
        let wide = balance == 0 ? first.width > first.height : balance > 0
        let look = second.map { Look(layout: .bubble, main: main, second: $0) } ?? Look(layout: .full, main: main)
        return Edit(canvas: wide ? .wide : .tall,
                    shots: [Shot(start: 0, end: max(take.duration, 0.1), look: look)])
    }

    /// Index of the shot under an output time, and that shot's own output start.
    func locate(_ time: Double) -> (index: Int, start: Double) {
        var t = 0.0
        for (i, s) in shots.enumerated() {
            if time < t + s.length || i == shots.count - 1 { return (i, t) }
            t += s.length
        }
        return (0, 0)
    }
}

// MARK: - Library

@MainActor @Observable
final class Library {
    nonisolated static let root = URL.documentsDirectory.appendingPathComponent("Recordings", isDirectory: true)
    private(set) var takes: [Take] = []

    func load() async {
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        var found: [Take] = []
        for folder in folders {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("take.json")),
                  var take = try? JSONDecoder().decode(Take.self, from: data) else { continue }
            if take.clips.contains(where: { $0.duration == nil }) {
                await Self.recover(&take)
                Self.write(take)
            }
            if !take.clips.isEmpty { found.append(take) }
        }
        takes = found.sorted { $0.date > $1.date }
    }

    /// If the app was closed mid-recording, the files are still playable up to the last few seconds.
    private static func recover(_ take: inout Take) async {
        var clips: [Clip] = []
        for var clip in take.clips {
            if clip.duration == nil {
                let d = try? await AVURLAsset(url: take.url(clip)).load(.duration)
                guard let d, d.seconds > 0.1 else { continue }
                clip.duration = d.seconds
            }
            clips.append(clip)
        }
        take.clips = clips
    }

    func save(_ take: Take) {
        if let i = takes.firstIndex(where: { $0.id == take.id }) { takes[i] = take } else { takes.insert(take, at: 0) }
        Self.write(take)
    }

    func delete(_ take: Take) throws {
        try FileManager.default.removeItem(at: take.folder)
        takes.removeAll { $0.id == take.id }
    }

    nonisolated static func write(_ take: Take) {
        try? FileManager.default.createDirectory(at: take.folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(take).write(to: take.folder.appendingPathComponent("take.json"), options: .atomic)
    }
}

func clock(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}
