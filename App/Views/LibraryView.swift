import SwiftUI
import AVFoundation

struct LibraryView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let open: (Take) -> Void
    @State private var renaming: Take?
    @State private var name = ""
    @State private var deleting: Take?
    @State private var sharing: ShareItems?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 20) {
                    ForEach(library.takes) { take in
                        Button { open(take) } label: { TakeCard(take: take) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") { name = take.name; renaming = take }
                                Button("Share Originals", systemImage: "square.and.arrow.up") {
                                    sharing = ShareItems(urls: take.clips.map(take.url))
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = take }
                            }
                    }
                }
                .padding(16)
            }
            .navigationTitle("Recordings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
            }
        }
        .onChange(of: library.takes.isEmpty) { if library.takes.isEmpty { dismiss() } }
        .alert("Rename", isPresented: .init(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if var t = renaming, !name.trimmingCharacters(in: .whitespaces).isEmpty { t.name = name; library.save(t) }
            }
        }
        .alert("Delete this recording?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let deleting { library.delete(deleting) } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $sharing) { ShareSheet(urls: $0.urls) }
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
