import AVFoundation
import SwiftUI

struct RecordView: View {
    @Environment(Recorder.self) private var recorder
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @State private var editing: Take?
    @State private var showLibrary = false
    @State private var poster: CGImage?

    var body: some View {
        @Bindable var recorder = recorder
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 16))
            layout {
                Stage()
                    .overlay {
                        if let seconds = recorder.countdown {
                            Text("\(seconds)")
                                .font(.system(size: 76, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .frame(width: 116, height: 116)
                                .background(.black.opacity(0.72), in: Circle())
                                .contentTransition(.numericText(countsDown: true))
                                .animation(.easeOut(duration: 0.15), value: seconds)
                                .accessibilityLabel("Recording in \(seconds)")
                        }
                    }
                VStack(spacing: wide ? 14 : 20) {
                    if wide { Spacer(minLength: 0) }
                    choices
                    if wide { Spacer(minLength: 0) }
                    bottomBar
                }
                .frame(maxWidth: wide ? 380 : 620)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.black)
        .task {
            await library.load()
            await recorder.prepare()
            recorder.onFinished = { take in finish(take) }
        }
        .task(id: library.takes.first?.id) {
            poster = if let t = library.takes.first { await Thumbnails.poster(t) } else { nil }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active { recorder.returnedToApp() }
            if scenePhase == .background { recorder.enteredBackground() }
        }
        .fullScreenCover(item: $editing, onDismiss: resume) { EditorView(take: $0) }
        .sheet(isPresented: $showLibrary) {
            LibraryView { take in
                showLibrary = false
                open(take)
            }
        }
        .alert(blockedTitle, isPresented: .init(get: { recorder.blocked != nil }, set: { if !$0 { recorder.blocked = nil } })) {
            Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
            Button("Not Now", role: .cancel) {}
        }
        .alert(recorder.problem ?? "", isPresented: .init(get: { recorder.problem != nil }, set: { if !$0 { recorder.problem = nil } })) {
            Button("OK") {}
        }
        .sensoryFeedback(.impact(weight: .heavy), trigger: recorder.isRecording)
    }

    private var blockedTitle: String {
        recorder.blocked == .mic ? "Turn on the microphone in Settings" : "Turn on the camera in Settings"
    }

    private var choices: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 80, maximum: 140), spacing: 10)], spacing: 10) {
            ForEach([Source.screen] + CameraCapture.available) { source in
                button(source)
            }
            MicButton()
            button(.phone)
        }
    }

    private func button(_ source: Source) -> some View {
        Button { Task { await recorder.toggle(source) } } label: {
            SourceTile(icon: source.icon, name: source.name, on: recorder.on.contains(source))
        }
        .buttonStyle(.plain)
        .disabled(!recorder.canTurnOn(source))
        .opacity(recorder.canTurnOn(source) ? 1 : 0.35)
        .accessibilityAddTraits(recorder.on.contains(source) ? .isSelected : [])
    }

    private var bottomBar: some View {
        ZStack {
            RecordButton { Task { await record() } }
                .background { DotAnchor().frame(width: 4, height: 4).allowsHitTesting(false) }
            HStack {
                if recorder.isRecording {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        Text(clock(Date().timeIntervalSince(recorder.startedAt)))
                            .font(.title3.monospacedDigit().weight(.semibold))
                    }
                } else if !library.takes.isEmpty {
                    Button { showLibrary = true } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.16))
                            if let poster {
                                Image(decorative: poster, scale: 1).resizable().scaledToFill()
                            } else {
                                Image(systemName: "waveform")
                            }
                        }
                        .frame(width: 54, height: 54)
                        .clipShape(.rect(cornerRadius: 12))
                    }
                    .accessibilityLabel("Recordings")
                    .disabled(recorder.phase != .ready)
                }
                Spacer()
            }
        }
        .frame(height: 84)
    }

    private func record() async {
        if recorder.countdown != nil {
            recorder.cancelCountdown()
        } else if recorder.isRecording {
            if let take = await recorder.stop() { finish(take) }
        } else {
            await recorder.start()
        }
    }

    private func finish(_ take: Take) {
        library.save(take)
        open(take)
    }

    private func open(_ take: Take) {
        // Free the cameras while editing.
        recorder.cameras.use([])
        editing = take
    }

    private func resume() {
        Task {
            await library.load()
            await recorder.prepare()
        }
    }
}

struct SourceTile: View {
    let icon: String
    let name: String
    let on: Bool

    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: icon)
                .symbolVariant(on ? .fill : .none)
                .font(.system(size: 23, weight: .medium))
                .frame(height: 28)
            Text(name)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 78)
        .foregroundStyle(on ? .black : .white)
        .background(on ? Color.white : Color(white: 0.13), in: .rect(cornerRadius: 20))
        .contentShape(.rect(cornerRadius: 20))
        .animation(.snappy(duration: 0.2), value: on)
    }
}

private struct MicButton: View {
    @Environment(Recorder.self) private var recorder

    var body: some View {
        let on = recorder.on.contains(.mic)
        Menu {
            Picker("Microphone", selection: Binding(
                get: { on ? (recorder.mic?.id ?? "auto") : "off" },
                set: { id in
                    Task {
                        if id == "off" { if on { await recorder.toggle(.mic) } }
                        else { await recorder.choose(recorder.mics.first { $0.id == id }) }
                    }
                })) {
                Text("Automatic").tag("auto")
                ForEach(recorder.mics) { Text($0.name).tag($0.id) }
                Text("Off").tag("off")
            }
        } label: {
            SourceTile(icon: Source.mic.icon, name: Source.mic.name, on: on)
        }
        .buttonStyle(.plain)
        .accessibilityValue(on ? (recorder.mic?.name ?? "Automatic") : "Off")
    }
}

private struct DotAnchor: UIViewRepresentable {
    @Environment(Recorder.self) private var recorder

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        recorder.dotAnchor = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { recorder.dotAnchor = view }
}

private struct RecordButton: View {
    @Environment(Recorder.self) private var recorder
    let action: () -> Void

    var body: some View {
        let recording = recorder.isRecording
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(.white, lineWidth: 5)
                RoundedRectangle(cornerRadius: recording ? 9 : 34)
                    .fill(Color.accentColor)
                    .frame(width: recording ? 34 : 66, height: recording ? 34 : 66)
                if recorder.countdown != nil {
                    Image(systemName: "xmark").font(.title.bold()).foregroundStyle(.white)
                }
                if recorder.phase == .saving { ProgressView().tint(.white) }
            }
            .frame(width: 84, height: 84)
            .contentShape(Circle())
            .animation(.spring(duration: 0.3), value: recording)
        }
        .buttonStyle(.plain)
        .disabled(!recorder.canRecord)
        .opacity(recorder.canRecord ? 1 : 0.5)
        .accessibilityLabel(recorder.countdown != nil ? "Cancel countdown" : recording ? "Stop" : "Record")
    }
}

/// Live view of everything that will be recorded.
private struct Stage: View {
    @Environment(Recorder.self) private var recorder

    var body: some View {
        let feeds = (recorder.on.contains(.screen) ? [Source.screen] : []) + recorder.activeCameras
        GeometryReader { geo in
            let columns = max(1, feeds.count <= 1 ? 1 : (geo.size.width > geo.size.height * 1.3 ? feeds.count : 2))
            let rows = max(1, Int((Double(feeds.count) / Double(columns)).rounded(.up)))
            let w = (geo.size.width - CGFloat(columns - 1) * 8) / CGFloat(columns)
            let h = (geo.size.height - CGFloat(rows - 1) * 8) / CGFloat(rows)
            VStack(spacing: 8) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: 8) {
                        ForEach(feeds.dropFirst(row * columns).prefix(columns)) { source in
                            tile(source).frame(height: max(0, h)).frame(maxWidth: row * columns + columns > feeds.count ? .infinity : max(0, w))
                        }
                    }
                }
                if feeds.isEmpty {
                    Image(systemName: "waveform")
                        .font(.system(size: 60, weight: .light))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .animation(.snappy, value: feeds)
    }

    @ViewBuilder private func tile(_ source: Source) -> some View {
        ZStack {
            Color(white: 0.1)
            if source == .screen {
                VStack(spacing: 14) {
                    Image(systemName: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")
                        .font(.system(size: 64, weight: .ultraLight))
                    if recorder.isRecording {
                        Text("Open any app.\nCome back here to stop.")
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
            } else {
                CameraPreview(source: source)
            }
        }
        .clipShape(.rect(cornerRadius: 26))
        .accessibilityLabel(source.name)
    }
}

struct CameraPreview: UIViewRepresentable {
    @Environment(Recorder.self) private var recorder
    let source: Source

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        let layer = v.layer as! AVSampleBufferDisplayLayer
        layer.videoGravity = .resizeAspectFill
        // Show the front camera like a mirror; the recording itself is not mirrored.
        if source == .front { v.transform = CGAffineTransform(scaleX: -1, y: 1) }
        recorder.cameras.attach(layer, to: source)
        return v
    }
    func updateUIView(_ v: LayerView, context: Context) {}
}
