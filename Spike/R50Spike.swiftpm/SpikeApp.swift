import SwiftUI

@main
struct SpikeApp: App {
    init() {
        #if BG_PROBE
        BackgroundProbe.register()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
