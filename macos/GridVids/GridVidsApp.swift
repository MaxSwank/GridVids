import Darwin
import SwiftUI

@main
struct GridVidsApp: App {
    @State private var engine = GridPlaybackEngine()

    init() {
        // Required by libmpv before calling mpv_create()
        setlocale(LC_NUMERIC, "C")
    }

    var body: some Scene {
        WindowGroup {
            ContentView(engine: engine)
                .frame(minWidth: 720, minHeight: 480)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1280, height: 800)
        .windowStyle(.hiddenTitleBar)
    }
}
