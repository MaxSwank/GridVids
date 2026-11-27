import SwiftUI

@main
struct GridVidsApp: App {
    @State private var engine = GridPlaybackEngine()

    var body: some Scene {
        WindowGroup {
            ContentView(engine: engine)
                .preferredColorScheme(.dark)
        }
    }
}
