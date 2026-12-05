import SwiftUI

struct ContentView: View {
    @EnvironmentObject var session: ChatSession

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("DirectTalk 直聊")
                    .font(.largeTitle.bold())
                Text("iPad 端 Demo v1")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                // 功能入口（后续接入）
                VStack(spacing: 12) {
                    Label("同一 WiFi 直连", systemImage: "wifi")
                    Label("记事本信令", systemImage: "doc.text")
                }
                .font(.headline)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))

                Spacer()
            }
            .padding()
            .navigationTitle("直聊")
        }
    }
}

#Preview {
    ContentView().environmentObject(ChatSession())
}
