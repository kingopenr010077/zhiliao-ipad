import SwiftUI

@main
struct DirectTalkApp: App {
    @StateObject private var session = ChatSession()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(session)
        }
    }
}
