import SwiftUI
import Combine

/// 会话核心（Demo 骨架，后续接入身份/加密/信令/WebRTC）
@MainActor
final class ChatSession: ObservableObject {
    @Published var status: String = "就绪"

    init() {}
}
