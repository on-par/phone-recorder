import SwiftUI

/// Filmstrip with a fixed playhead in the middle. Swipe to scrub, pinch to zoom, drag a shot's edges to trim.
struct FilmTimeline: View {
    let model: EditorModel
    @State private var position = ScrollPosition(edge: .leading)
    @State private var scale = 40.0
    @State private var scaleStart: Double?
    @State private var offset = 0.0
    @State private var touching = false
    @State private var trim: Trim?

    private struct Trim { let id: UUID; let leading: Bool; let start: Double; let end: Double }

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            ZStack {
                ScrollView(.horizontal) {
                    ZStack(alignment: .topLeading) {
                        Color.clear.frame(width: max(1, model.duration * scale), height: height)
                        ForEach(placed, id: \.shot.id) { item in
                            block(item.shot, x: item.start * scale, height: height, viewport: geo.size.width)
                        }
                    }
                    .padding(.horizontal, geo.size.width / 2)
                }
                .scrollIndicators(.hidden)
                .scrollPosition($position)
                .scrollDisabled(trim != nil || scaleStart != nil)
                .onScrollPhaseChange { old, phase in
                    touching = phase == .tracking || phase == .interacting || phase == .decelerating
                    if phase == .interacting { model.pause() }
                    if phase == .idle, old == .decelerating || old == .interacting,
                       trim == nil, scaleStart == nil {
                        model.seek(offset / scale)
                    }
                }
                .onScrollGeometryChange(for: Double.self) { $0.contentOffset.x + $0.contentInsets.leading } action: { _, x in
                    offset = x
                    if touching, trim == nil, scaleStart == nil { model.seek(x / scale, scrubbing: true) }
                }
                .onChange(of: model.time) { follow() }
                .onChange(of: scale) { follow() }
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { g in
                            if scaleStart == nil { scaleStart = scale; model.pause() }
                            scale = min(max(scaleStart! * g.magnification, 4), 300)
                        }
                        .onEnded { _ in scaleStart = nil }
                )
                Capsule().fill(.white)
                    .frame(width: 3, height: height + 10)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .allowsHitTesting(false)
            }
        }
        .sensoryFeedback(.selection, trigger: model.index)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(clock(model.time))
        .accessibilityAdjustableAction { model.seek(model.time + ($0 == .increment ? 1 : -1)) }
        .onAppear { if model.duration > 90 { scale = max(8, 3600 / model.duration) } }
    }

    private var placed: [(shot: Shot, start: Double)] {
        var t = 0.0
        return model.edit.shots.map { s in
            defer { t += s.length }
            return (s, t)
        }
    }

    private func follow() {
        guard !touching, trim == nil else { return }
        position.scrollTo(x: model.time * scale)
    }

    private func block(_ shot: Shot, x: Double, height: Double, viewport: Double) -> some View {
        let width = max(2, shot.length * scale - 2)
        let current = model.shot.id == shot.id
        return ZStack(alignment: .topLeading) {
            Color(white: 0.16)
            film(shot, x: x, width: width, height: height, viewport: viewport)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipShape(.rect(cornerRadius: 10))
        .overlay {
            if current {
                RoundedRectangle(cornerRadius: 10).strokeBorder(.white, lineWidth: 3)
                HStack {
                    handle(shot, leading: true, height)
                    Spacer(minLength: 0)
                    handle(shot, leading: false, height)
                }
            }
        }
        .contentShape(.rect)
        .onTapGesture { point in
            model.pause()
            model.seek((x + point.x) / scale)
            position.scrollTo(x: model.time * scale)
        }
        .offset(x: x)
        .zIndex(current ? 1 : 0)
    }

    /// Only draws pictures near the visible part, so hour-long recordings stay smooth.
    private func film(_ shot: Shot, x: Double, width: Double, height: Double, viewport: Double) -> some View {
        let w = height * 0.8
        let page = max(1, viewport / 2)
        let left = (offset / page).rounded(.down) * page - viewport
        let first = max(0, Int((left - x) / w))
        let last = min(Int(width / w), Int((left + viewport * 2.5 - x) / w))
        return ForEach(first <= last ? Array(first...last) : [], id: \.self) { i in
            let t = shot.start + (Double(i) + 0.5) * w / scale * shot.speed
            Group {
                if let image = model.thumbnails.image(shot.look.main, at: min(t, shot.end)) {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Color.clear
                }
            }
            .frame(width: w, height: height)
            .clipped()
            .offset(x: Double(i) * w)
        }
    }

    private func handle(_ shot: Shot, leading: Bool, _ height: Double) -> some View {
        ZStack {
            UnevenRoundedRectangle(topLeadingRadius: leading ? 10 : 0, bottomLeadingRadius: leading ? 10 : 0,
                                   bottomTrailingRadius: leading ? 0 : 10, topTrailingRadius: leading ? 0 : 10)
                .fill(.white)
                .frame(width: 14)
            Capsule().fill(.black.opacity(0.5)).frame(width: 3, height: height * 0.35)
        }
        .frame(width: 14, height: height)
        .contentShape(Rectangle().inset(by: -12))
        .highPriorityGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    if trim == nil {
                        model.pause()
                        model.beginGesture()
                        trim = Trim(id: shot.id, leading: leading, start: shot.start, end: shot.end)
                    }
                    drag(g.translation.width)
                }
                .onEnded { _ in finish() }
        )
    }

    private func drag(_ dx: Double) {
        guard let trim, let i = model.edit.shots.firstIndex(where: { $0.id == trim.id }) else { return }
        let shots = model.edit.shots
        let delta = dx / scale * shots[i].speed
        let shortest = 0.3 * shots[i].speed
        model.change { e in
            if trim.leading {
                let floor = i > 0 ? shots[i - 1].end : 0
                e.shots[i].start = max(floor, min(trim.start + delta, trim.end - shortest))
            } else {
                let ceiling = i < shots.count - 1 ? shots[i + 1].start : model.take.duration
                e.shots[i].end = min(ceiling, max(trim.end + delta, trim.start + shortest))
            }
        }
    }

    private func finish() {
        guard let done = trim else { return }
        trim = nil
        model.endGesture()
        if let item = placed.first(where: { $0.shot.id == done.id }) {
            model.seek(done.leading ? item.start : item.start + item.shot.length - 0.05)
        }
    }
}
