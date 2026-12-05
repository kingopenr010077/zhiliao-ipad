import SwiftUI

struct ContentView: View {
    @EnvironmentObject var session: ChatSession
    @State private var tab = 0

    var body: some View {
        NavigationStack {
            TabView(selection: $tab) {
                ChatView().tabItem { Label("消息", systemImage: "bubble.left.and.bubble.right") }.tag(0)
                ConnectView().tabItem { Label("连接设置", systemImage: "wifi") }.tag(1)
            }
            .navigationTitle(tab == 0 ? "DirectTalk 直聊" : "连接设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Text("Demo v1").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - 聊天页
struct ChatView: View {
    @EnvironmentObject var session: ChatSession

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Circle().fill(session.rtc.dataChannelOpen ? .green : .orange).frame(width: 8, height: 8)
                Text(session.status).font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if session.messages.isEmpty {
                        Text("尚未连接。到「连接设置」用同一 WiFi 或记事本建连。")
                            .foregroundStyle(.secondary).font(.subheadline)
                            .padding(.top, 40)
                    }
                    ForEach(session.messages) { m in
                        HStack {
                            if m.mine { Spacer() }
                            Text(m.text)
                                .padding(10)
                                .background(m.mine ? Color.blue : Color.gray.opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
                                .foregroundStyle(m.mine ? .white : .primary)
                            if !m.mine { Spacer() }
                        }
                    }
                }.padding()
            }

            HStack {
                TextField("输入消息…", text: $session.inputText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { session.sendMessage() }
                Button("发送") { session.sendMessage() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.inputText.isEmpty)
            }
            .padding()
        }
    }
}

// MARK: - 连接设置页
struct ConnectView: View {
    @EnvironmentObject var session: ChatSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                GroupBox("我的身份") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("设备：\(session.myName)")
                        Text("指纹：\(session.myFingerprint)")
                            .font(.system(.caption, design: .monospaced))
                        Text("把指纹发给对方，用于记事本定向连接")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("① 同一 WiFi 直连") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("同一 WiFi 下的设备（自动发现）").font(.caption).foregroundStyle(.secondary)
                        if session.nearbyPeers.isEmpty {
                            Text("搜索中…（需开启本地网络权限）").font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            ForEach(session.nearbyPeers) { peer in
                                Button {
                                    session.connectLAN(to: peer)
                                } label: {
                                    HStack {
                                        Image(systemName: "iphone").foregroundStyle(.blue)
                                        Text(peer.name)
                                        Spacer()
                                        Text("连接").font(.caption).foregroundStyle(.blue)
                                    }
                                }
                                .buttonStyle(.plain)
                                .padding(8)
                                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("② 记事本信令（跨网络）") {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("记事本地址", text: Binding(get: { session.notepadURL }, set: { session.notepadURL = $0 }))
                            .textFieldStyle(.roundedBorder)
                            .autocapitalization(.none)
                        SecureField("记事本密码（两台填一样）", text: Binding(get: { session.notepadPassword }, set: { session.notepadPassword = $0 }))
                            .textFieldStyle(.roundedBorder)
                        TextField("对方指纹（定向连接，可留空=任何人）", text: $session.notepadTarget)
                            .textFieldStyle(.roundedBorder)
                            .autocapitalization(.none)
                        HStack {
                            Button("开始监听") { session.startNotepad() }
                                .buttonStyle(.bordered)
                            Button("生成 offer") { Task { await session.generateNotepadOffer() } }
                                .buttonStyle(.borderedProminent)
                            Button("停止") { session.stopNotepad() }
                                .buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("诊断日志") {
                    ScrollView {
                        Text(session.log.isEmpty ? "（空）" : session.log)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 120)
                }
            }
            .padding()
        }
    }
}

#Preview { ContentView().environmentObject(ChatSession()) }
