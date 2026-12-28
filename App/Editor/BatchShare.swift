import Foundation

enum BatchShare {
    static func prepare(_ takes: [Take], originals: Bool,
                        progress: @escaping @MainActor (Double) -> Void) async throws -> [URL] {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var urls: [URL] = []
        do {
            for (index, take) in takes.enumerated() {
                try Task.checkCancellation()
                let prefix = String(format: "%02d - ", index + 1)
                if originals {
                    // Every take can contain a Screen.mov. Give each a distinct name without copying its bytes.
                    for clip in take.clips {
                        let url = folder.appendingPathComponent(prefix + take.url(clip).lastPathComponent)
                        try fm.linkItem(at: take.url(clip), to: url)
                        urls.append(url)
                    }
                } else {
                    let program = await Program(take: take)
                    let movie = try await program.export(take.edit ?? .initial(for: take), fourK: false) { fraction in
                        progress((Double(index) + fraction) / Double(takes.count))
                    }
                    let url = folder.appendingPathComponent(prefix + movie.lastPathComponent)
                    try fm.moveItem(at: movie, to: url)
                    urls.append(url)
                }
                await progress(Double(index + 1) / Double(takes.count))
            }
            try Task.checkCancellation()
            return urls
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
}
