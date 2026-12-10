import SwiftUI

@main
struct iTamasWatchApp: App {
    @AppStorage("airsim.language") private var language = "en"
    @StateObject private var callSession = WatchCallSession()

    var body: some Scene {
        WindowGroup {
            WatchCallView()
                .environmentObject(callSession)
                .environment(\.locale, Locale(identifier: language))
                .environment(\.layoutDirection, language == "fa" ? .rightToLeft : .leftToRight)
        }
    }
}
