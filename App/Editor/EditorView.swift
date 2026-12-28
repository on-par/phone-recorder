import AVFoundation
import SwiftUI

struct EditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: EditorModel
    @State private var exporting: Double?
    @State private var exportTask: Task<Void, Never>?
    @State private var sharing: ShareItems?
    @State private var failed = false
    @State private var failureMessage = ""
    @State private var showSound = false

    init(take: Take) { _model = State(initialValue: EditorModel(take: take)) }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            VStack(spacing: wide ? 8 : 14) {
                topBar
                if wide {
                    HStack(spacing: 16) {
                        ProgramView(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
                        if model.take.videoSources.count > 1 {
                            LookPicker(model: model, vertical: true).frame(width: max(240, geo.size.width * 0.30))
                        }
                    }
                    .padding(.horizontal, 16)
                    FilmTimeline(model: model).frame(height: geo.size.height > 600 ? 84 : 56)
                    tools(compact: geo.size.height < 600)
                } else {
                    ProgramView(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 16)
                    if model.take.videoSources.count > 1 {
                        LookPicker(model: model, vertical: false).frame(height: geo.size.width > 600 ? 136 : 106)
                    }
                    FilmTimeline(model: model).frame(height: geo.size.width > 600 ? 84 : 66)
                    tools(compact: false)
                }
            }
            .padding(.bottom, 6)
        }
        .background(.black)
        .overlay { if let exporting { exportProgress(exporting) } }
        .task { await model.open() }
        .onDisappear { model.shut() }
        .sheet(item: $sharing) { ShareSheet(urls: $0.urls) }
        .sheet(isPresented: $showSound) { SoundSheet(model: model) }
        .alert("Couldn’t share this recording", isPresented: $failed) {
            Button("OK") {}
        } message: { Text(failureMessage) }
        .preferredColorScheme(.dark)
        .statusBarHidden()
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            Button("Back", systemImage: "chevron.left") { dismiss() }
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }.disabled(!model.canUndo)
            Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }.disabled(!model.canRedo)
            Menu {
                Picker("Shape", selection: Binding(get: { model.edit.canvas }, set: { model.setCanvas($0) })) {
                    ForEach(CanvasShape.allCases) { Label($0.name, systemImage: $0.icon).tag($0) }
                }
            } label: { Label("Shape", systemImage: model.edit.canvas.icon) }
            Spacer()
            Menu {
                if model.take.videoSources.isEmpty {
                    Button("Share Audio", systemImage: "waveform") { export(fourK: false) }
                } else {
                    Button("Share Video", systemImage: "film") { export(fourK: false) }
                    Button("Share Video in 4K", systemImage: "4k.tv") { export(fourK: true) }
                }
                Button("Share Originals", systemImage: "square.stack") {
                    model.pause()
                    sharing = ShareItems(urls: model.take.clips.map(model.take.url))
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .fontWeight(.semibold)
                    .foregroundStyle(.black)
                    .frame(width: 60, height: 40)
                    .background(.white, in: .capsule)
            }
            .accessibilityLabel("Share")
        }
        .labelStyle(BarIcon())
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
    }

    private struct BarIcon: LabelStyle {
        @Environment(\.isEnabled) private var enabled
        func makeBody(configuration: Configuration) -> some View {
            configuration.icon
                .font(.system(size: 19, weight: .medium))
                .frame(width: 46, height: 44)
                .opacity(enabled ? 1 : 0.3)
                .contentShape(.rect)
        }
    }

    private func tools(compact: Bool) -> some View {
        let filled = model.shot.framing(model.focus).fill
        return ScrollView(.horizontal) {
            HStack(spacing: 4) {
                Tool("Split", "scissors", compact) { model.split() }.disabled(!model.canSplit)
                Tool("Delete", "trash", compact) { model.deleteShot() }.disabled(model.edit.shots.count < 2)
                Tool(filled ? "Fit" : "Fill", filled ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", compact) {
                    model.updateFocused { $0 = Framing(turns: $0.turns, fill: !filled) }
                }
                Tool("Rotate", "rotate.right", compact) {
                    model.updateFocused { $0.turns = ($0.turns + 1) % 4; $0.x = 0; $0.y = 0 }
                }
                Tool("Sound", "speaker.wave.2", compact) { model.pause(); showSound = true }
                Menu {
                    Picker("Speed", selection: Binding(get: { model.shot.speed }, set: { s in model.updateShot { $0.speed = s } })) {
                        ForEach([0.5, 1, 1.5, 2, 4], id: \.self) { Text("\($0.formatted())×").tag($0) }
                    }
                } label: { ToolLabel(name: model.shot.speed == 1 ? "Speed" : "\(model.shot.speed.formatted())×", icon: "gauge.with.needle", compact: compact) }
                if model.edit.shots.count > 1 {
                    Tool("Match All", "square.on.square", compact) { model.useFramingEverywhere() }
                }
            }
            .padding(.horizontal, 12)
            .containerRelativeFrame(.horizontal, alignment: .center) { w, _ in max(w, CGFloat(model.edit.shots.count > 1 ? 7 : 6) * 76 + 24) }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func exportProgress(_ value: Double) -> some View {
        ZStack {
            Color.black.opacity(0.75).ignoresSafeArea()
            VStack(spacing: 24) {
                ZStack {
                    Circle().stroke(.white.opacity(0.15), lineWidth: 8)
                    Circle().trim(from: 0, to: value)
                        .stroke(.white, style: .init(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(value, format: .percent.precision(.fractionLength(0))).font(.title2.weight(.semibold).monospacedDigit())
                }
                .frame(width: 120, height: 120)
                .animation(.linear(duration: 0.2), value: value)
                Button("Cancel") { exportTask?.cancel() }.buttonStyle(.glass).controlSize(.large)
            }
        }
    }

    private func export(fourK: Bool) {
        exporting = 0
        UIApplication.shared.isIdleTimerDisabled = true
        exportTask = Task {
            do {
                let url = try await model.export(fourK: fourK) { if exporting != nil { exporting = $0 } }
                exporting = nil
                sharing = ShareItems(urls: [url])
            } catch {
                failureMessage = error.localizedDescription
                failed = !Task.isCancelled
            }
            exporting = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}

private struct ToolLabel: View {
    @Environment(\.isEnabled) private var enabled
    let name: String, icon: String, compact: Bool
    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 20, weight: .medium)).frame(height: 24)
            Text(name).font(.caption.weight(.medium)).lineLimit(1)
        }
        .frame(width: 72, height: compact ? 46 : 56)
        .opacity(enabled ? 1 : 0.3)
        .contentShape(.rect)
    }
}

private struct Tool: View {
    let name: String, icon: String, compact: Bool
    let action: () -> Void
    init(_ name: String, _ icon: String, _ compact: Bool, action: @escaping () -> Void) {
        self.name = name; self.icon = icon; self.compact = compact; self.action = action
    }
    var body: some View { Button(action: action) { ToolLabel(name: name, icon: icon, compact: compact) } }
}

/// The finished picture. Drag to move, pinch to zoom, tap a feed to pick which one you're adjusting.
private struct ProgramView: View {
    @Bindable var model: EditorModel
    @State private var start: Shot?
    @State private var target: Source?

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let c = model.edit.canvas.size
                let s = min(geo.size.width / c.width, geo.size.height / c.height)
                let size = CGSize(width: c.width * s, height: c.height * s)
                ZStack(alignment: .topLeading) {
                    PlayerSurface(player: model.player)
                    if model.shot.look.second != nil, !model.isPlaying { outline(size) }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(.rect(cornerRadius: 14))
                .contentShape(.rect)
                .gesture(SpatialTapGesture().onEnded { tap in model.focus = hit(tap.location, size) })
                .simultaneousGesture(drag(size))
                .simultaneousGesture(pinch(size))
                .frame(width: geo.size.width, height: geo.size.height)
            }
            HStack {
                Text(clock(model.time)).frame(maxWidth: .infinity, alignment: .leading)
                Button("Previous cut", systemImage: "backward.end.fill") { model.jump(forward: false) }
                    .labelStyle(.iconOnly).frame(width: 44, height: 44).disabled(model.time <= 0)
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 26))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 64, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                Button("Next cut", systemImage: "forward.end.fill") { model.jump(forward: true) }
                    .labelStyle(.iconOnly).frame(width: 44, height: 44).disabled(model.time >= model.duration)
                Text(clock(model.duration)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .buttonStyle(.plain)
            .font(.subheadline.monospacedDigit().weight(.medium))
        }
    }

    private func frames(_ shot: Shot) -> [(Source, CGRect)] {
        shot.frames(canvas: model.edit.canvas.size, screenAspect: model.screenAspect)
    }

    private func hit(_ p: CGPoint, _ size: CGSize) -> Source {
        let u = CGPoint(x: p.x / size.width, y: p.y / size.height)
        return frames(model.shot).last { $0.1.contains(u) }?.0 ?? model.shot.look.main
    }

    @ViewBuilder private func outline(_ size: CGSize) -> some View {
        if let (source, r) = frames(model.shot).first(where: { $0.0 == model.focus }) {
            let round = model.shot.look.layout == .bubble && source != model.shot.look.main && source.isCamera
            RoundedRectangle(cornerRadius: round ? r.width * size.width / 2 : 14)
                .strokeBorder(.white.opacity(0.9), lineWidth: 2)
                .frame(width: r.width * size.width, height: r.height * size.height)
                .offset(x: r.minX * size.width, y: r.minY * size.height)
                .allowsHitTesting(false)
        }
    }

    private func isBubble(_ s: Source) -> Bool { model.shot.look.layout == .bubble && model.shot.look.second == s }

    private func begin(at p: CGPoint, _ size: CGSize) {
        guard start == nil else { return }
        model.pause()
        start = model.shot
        target = hit(p, size)
        model.focus = target!
        model.beginGesture()
    }

    private func end() {
        start = nil
        target = nil
        model.endGesture()
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { g in
                begin(at: g.startLocation, size)
                guard let start, let target else { return }
                let dx = g.translation.width / size.width, dy = g.translation.height / size.height
                if isBubble(target) {
                    // Start from where the bubble is actually drawn, since it is kept inside the picture.
                    let r = frames(start).last!.1
                    model.updateShot {
                        $0.bubbleX = min(max(r.midX + dx, 0), 1)
                        $0.bubbleY = min(max(r.midY + dy, 0), 1)
                    }
                } else {
                    let r = frames(start).first { $0.0 == target }?.1 ?? CGRect(x: 0, y: 0, width: 1, height: 1)
                    let f = start.framing(target)
                    model.updateShot {
                        $0.setFraming(target) {
                            $0.x = snap(min(max(f.x + dx / r.width, -1.5), 1.5))
                            $0.y = snap(min(max(f.y + dy / r.height, -1.5), 1.5))
                        }
                    }
                }
            }
            .onEnded { _ in end() }
    }

    private func pinch(_ size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { g in
                begin(at: g.startLocation, size)
                guard let start, let target else { return }
                if isBubble(target) {
                    model.updateShot { $0.bubbleSize = min(max(start.bubbleSize * g.magnification, 0.15), 0.75) }
                } else {
                    let f = start.framing(target)
                    model.updateShot { $0.setFraming(target) { $0.zoom = min(max(f.zoom * g.magnification, 0.3), 8) } }
                }
            }
            .onEnded { _ in end() }
    }

    private func snap(_ v: Double) -> Double { abs(v) < 0.015 ? 0 : v }
}

private struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        (v.layer as! AVPlayerLayer).player = player
        return v
    }
    func updateUIView(_ v: LayerView, context: Context) {}
}

/// Pick a layout once, then switch the main feed with one tap.
private struct LookPicker: View {
    let model: EditorModel
    let vertical: Bool
    private var look: Look { model.shot.look }
    private var feeds: [Source] { model.take.videoSources }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Picker("Layout", selection: Binding(get: { look.layout }, set: { model.setLayout($0) })) {
                    Text("Solo").tag(Layout.full)
                    Text("Inset").tag(Layout.bubble)
                    Text("Split").tag(Layout.split)
                }
                .pickerStyle(.segmented)
                if let other = look.second {
                    Menu {
                        Button("Swap views", systemImage: "arrow.left.arrow.right") { model.switchMain(other) }
                        if feeds.count > 2 {
                            Picker("Second feed", selection: Binding(get: { other }, set: { source in
                                model.show(Look(layout: look.layout, main: look.main, second: source))
                            })) {
                                ForEach(feeds.filter { $0 != look.main }) { Text($0.name).tag($0) }
                            }
                        }
                    } label: {
                        Label(other.name, systemImage: other.icon)
                            .labelStyle(.iconOnly).frame(width: 40, height: 32)
                            .background(.white.opacity(0.14), in: Capsule())
                    }
                    .accessibilityLabel("Second feed: \(other.name). Swap or change")
                }
            }
            .padding(.horizontal, vertical ? 0 : 16)
            ScrollView(vertical ? .vertical : .horizontal) {
                let layout = vertical ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    ForEach(feeds) { source in
                        tile(source)
                            .frame(width: vertical ? nil : 94, height: vertical ? 70 : nil)
                    }
                }
                .padding(.horizontal, vertical ? 0 : 16)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .tint(.white)
        .sensoryFeedback(.selection, trigger: look)
    }

    private func tile(_ source: Source) -> some View {
        let main = source == look.main
        let secondary = source == look.second
        return Button { model.switchMain(source) } label: {
            Color(white: 0.16)
                .overlay {
                    if let picture = model.pictures[source] {
                        Image(decorative: picture, scale: 1).resizable().scaledToFill()
                    }
                }
                .overlay { LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom) }
                .overlay(alignment: .bottomLeading) {
                    Text(source.name).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, 8).padding(.bottom, 5)
                }
                .overlay(alignment: .topTrailing) {
                    if main || secondary {
                        Image(systemName: main ? "checkmark.circle.fill" : "rectangle.inset.filled")
                            .font(.caption).padding(5).background(.black.opacity(0.55), in: Circle()).padding(4)
                    }
                }
                .clipShape(.rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white, lineWidth: main ? 2 : 0) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(source.name)
        .accessibilityValue(main ? "Main" : secondary ? "Second" : "")
        .accessibilityAddTraits(main ? .isSelected : [])
    }
}



private struct SoundSheet: View {
    let model: EditorModel

    var body: some View {
        VStack(spacing: 26) {
            if model.take.has(.mic) { level(.mic, \.mic) }
            if model.take.has(.phone) { level(.phone, \.phone) }
            if !model.take.has(.mic), !model.take.has(.phone) {
                Image(systemName: "speaker.slash").font(.largeTitle).foregroundStyle(.secondary)
            }
            if model.edit.shots.count > 1, model.take.has(.mic) || model.take.has(.phone) {
                Button("Use for Whole Video") { model.useSoundEverywhere() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
            }
        }
        .padding(28)
        .presentationDetents([.height(280)])
        .presentationDragIndicator(.visible)
    }

    private func level(_ source: Source, _ path: WritableKeyPath<Shot, Double>) -> some View {
        let value = model.shot[keyPath: path]
        return HStack(spacing: 16) {
            Button { model.updateShot { $0[keyPath: path] = value > 0 ? 0 : 1 } } label: {
                Image(systemName: value > 0 ? source.icon + ".fill" : (source == .mic ? "mic.slash.fill" : "speaker.slash.fill"))
                    .font(.title2)
                    .frame(width: 48, height: 48)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(value > 0 ? "Mute \(source.name)" : "Unmute \(source.name)")
            VStack(alignment: .leading, spacing: 4) {
                Text(source.name).font(.headline)
                Slider(value: Binding(get: { value }, set: { v in model.updateShot { $0[keyPath: path] = v } }), in: 0...1) { editing in
                    editing ? model.beginGesture() : model.endGesture()
                }
                .accessibilityLabel(source.name)
            }
        }
    }
}
