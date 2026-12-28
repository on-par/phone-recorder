import SwiftUI

@main
struct PhoneRecorderApp: App {
    @State private var library = Library()
    @State private var recorder = Recorder()

    var body: some Scene {
        WindowGroup {
            RecordView()
                .environment(library)
                .environment(recorder)
                .preferredColorScheme(.dark)
                .tint(.white)
        }
    }
}
