import SwiftUI
import AVFoundation

struct LibraryView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let open: (Take) -> Void
    @State private var renaming: Take?
    @State private var name = ""
    @State private var deleting: [Take] = []
    @State private var sharing: ShareItems?
    @State private var batchFolder: URL?
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var job: Task<Void, Never>?
    @State private var progress = 0.0
    @State private var failure: String?

    private var selection: [Take] { library.takes.filter { selected.contains($0.id) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 20) {
                    ForEach(library.takes) { take in card(take) }
                }
                .padding(16)
            }
            .navigationTitle(selecting ? "\(selected.count) Selected" : "Recordings")
            .navigationBarTitleDisplayMode(selecting ? .inline : .large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if selecting {
                        let all = selected.count == library.takes.count
                        Button(all ? "Deselect All" : "Select All") {
                            selected = all ? [] : Set(library.takes.map(\.id))
                        }
                    } else {
                        Button("Close", systemImage: "xmark") { dismiss() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selecting ? "Cancel" : "Select") {
                        selected.removeAll()
                        selecting.toggle()
                    }
                }
                if selecting {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Menu {
                            Button("Share Edited", systemImage: "film") { share(selection, originals: false) }
                            Button("Share Originals", systemImage: "square.stack") { share(selection, originals: true) }
                        } label: { Label("Share", systemImage: "square.and.arrow.up") }
                        .disabled(selected.isEmpty)
                        Spacer()
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = selection }
                            .disabled(selected.isEmpty)
                    }
                }
            }
        }
        .disabled(job != nil)
        .interactiveDismissDisabled(job != nil)
        .overlay {
            if job != nil {
                VStack(spacing: 18) {
                    ProgressView("Preparing recordings", value: progress)
                    Button("Cancel") { job?.cancel() }
                }
                .padding(24).frame(width: 260).background(.regularMaterial, in: .rect(cornerRadius: 22))
            }
        }
        .onDisappear { job?.cancel() }
        .onChange(of: library.takes.isEmpty) { if library.takes.isEmpty { dismiss() } }
        .alert("Rename", isPresented: .init(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if var t = renaming, !name.trimmingCharacters(in: .whitespaces).isEmpty { t.name = name; library.save(t) }
            }
        }
        .alert(deleting.count == 1 ? "Delete this recording?" : "Delete \(deleting.count) recordings?",
               isPresented: .init(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
               presenting: deleting) { takes in
            Button("Delete", role: .destructive) {
                for take in takes {
                    do { try library.delete(take); selected.remove(take.id) }
                    catch { failure = error.localizedDescription }
                }
                if selected.isEmpty { selecting = false }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Originals and edits will be permanently deleted.") }
        .alert("Couldn’t finish", isPresented: .init(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
        .sheet(item: $sharing, onDismiss: {
            if let batchFolder { try? FileManager.default.removeItem(at: batchFolder) }
            batchFolder = nil
        }) { ShareSheet(urls: $0.urls) }
    }

    private func card(_ take: Take) -> some View {
        let checked = selected.contains(take.id)
        return Button {
            if !selecting { open(take) }
            else if checked { selected.remove(take.id) }
            else { selected.insert(take.id) }
        } label: {
            TakeCard(take: take)
                .overlay(alignment: .topTrailing) {
                    if selecting {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .font(.title2.bold()).foregroundStyle(.white, Color.accentColor)
                            .background(.black.opacity(0.45), in: Circle()).padding(10)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .contextMenu {
            if !selecting {
                Button("Rename", systemImage: "pencil") { name = take.name; renaming = take }
                Button("Share Originals", systemImage: "square.and.arrow.up") { sharing = ShareItems(urls: take.clips.map(take.url)) }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = [take] }
            }
        }
    }

    private func share(_ takes: [Take], originals: Bool) {
        guard job == nil, !takes.isEmpty else { return }
        progress = 0
        job = Task {
            defer { job = nil }
            do {
                let urls = try await BatchShare.prepare(takes, originals: originals) { progress = $0 }
                batchFolder = urls.first?.deletingLastPathComponent()
                sharing = ShareItems(urls: urls)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

private struct TakeCard: View {
    let take: Take
    @State private var poster: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color(white: 0.13)
                .aspectRatio(3 / 4, contentMode: .fit)
                .overlay {
                    if let poster { Image(decorative: poster, scale: 1).resizable().scaledToFill() }
                    else { Image(systemName: "waveform").font(.largeTitle).foregroundStyle(.secondary) }
                }
                .clipShape(.rect(cornerRadius: 18))
            HStack {
                Text(take.name).lineLimit(1)
                Spacer()
                Text(clock(take.edit?.duration ?? take.duration)).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.medium))
        }
        .contentShape(.rect)
        .task { poster = await Thumbnails.poster(take) }
    }
}

struct ShareItems: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// Check every original before asking another app to import a batch of files.
struct ShareSheet: View {
    let urls: [URL]
    @State private var ready = false
    @State private var failedFile: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if ready {
                ActivitySheet(urls: urls)
            } else if let failedFile {
                VStack(spacing: 16) {
                    Text("Couldn’t open \(failedFile)").font(.headline)
                    Button("Close") { dismiss() }
                }
            } else {
                ProgressView().task {
                    for url in urls {
                        let asset = AVURLAsset(url: url)
                        let kind: AVMediaType = url.pathExtension == "m4a" ? .audio : .video
                        guard (try? await asset.loadTracks(withMediaType: kind).first) != nil,
                              let duration = try? await asset.load(.duration), duration.seconds > 0 else {
                            failedFile = url.lastPathComponent
                            return
                        }
                    }
                    ready = true
                }
            }
        }
    }
}

private struct ActivitySheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
