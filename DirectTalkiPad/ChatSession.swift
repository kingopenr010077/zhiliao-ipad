import SwiftUI
import CryptoKit

/// 会话核心：串联身份、同 WiFi 信令、记事本信令、WebRTC、加密。
/// Demo 范围：①同 WiFi 直连 ②记事本信令。其余（Tailscale/通讯录/文件/通话）暂不实现。
@MainActor
final class ChatSession: ObservableObject {
    @Published var status: String = "就绪"
    @Published var log: String = ""
    @Published var messages: [ChatMessage] = []
    @Published var nearbyPeers: [LanDiscovery.Peer] = []
    @Published var myFingerprint: String = ""
    @Published var inputText: String = ""
    @Published var notepadTarget: String = ""      // 对方指纹（记事本定向）
    @Published var myName: String = UIDevice.current.name

    let discovery = LanDiscovery()
    let notepad = NotepadSync()
    let rtc = WebRTCClient()

    // 记事本配置的转发绑定（供 SwiftUI TextField 用）
    var notepadURL: String {
        get { notepad.boardURL }
        set { notepad.boardURL = newValue }
    }
    var notepadPassword: String {
        get { notepad.password }
        set { notepad.password = newValue }
    }

    private var identity: P256.KeyAgreement.PrivateKey!
    private var pubDER: Data!
    private var pubB64: String = ""
    private var sharedKey: SymmetricKey?
    private var signalLink: Signaling.Link?
    private var notepadTask: Task<Void, Never>?
    private var myId: String = ""
    private var sessionId: String = ""
    private var lastHelloPub: String = ""

    struct ChatMessage: Identifiable {
        let id = UUID()
        let text: String
        let mine: Bool
    }

    init() {
        identity = CryptoKitBridge.loadOrCreateIdentity()
        pubDER = CryptoKitBridge.publicKeyDER(identity)
        pubB64 = pubDER.base64EncodedString()
        myFingerprint = CryptoKitBridge.fingerprintHex(pubDER)
        myId = myFingerprint
        sessionId = String(format: "%08x", UInt32.random(in: 0...UInt32.max))

        rtc.onMessage = { [weak self] text in
            Task { @MainActor in self?.receive(text) }
        }
        rtc.onSignal = { [weak self] obj in
            guard let self = self, let type = obj["type"] as? String else { return }
            Task { @MainActor in self.handleOutgoingSignal(type: type, obj: obj) }
        }
        NotificationCenter.default.addObserver(
            forName: .dtPeersUpdated, object: nil, queue: .main
        ) { [weak self] note in
            guard let peers = note.object as? [LanDiscovery.Peer] else { return }
            Task { @MainActor in self?.nearbyPeers = peers }
        }
        startDiscovery()
    }

    private func appendLog(_ s: String) { log += s + "\n" }

    // MARK: - 发现

    func startDiscovery() {
        discovery.start(serviceName: "DirectTalk-" + String(myFingerprint.prefix(6)))
        appendLog("已开启同 WiFi 发现")
    }

    // MARK: - 同 WiFi 连接

    func connectLAN(to peer: LanDiscovery.Peer) {
        status = "正在连接 \(peer.name)…"
        appendLog("同 WiFi 连接 \(peer.name)")
        Signaling.connect(host: peer.host, onEvent: { [weak self] ev in
            Task { @MainActor in self?.handleSignal(ev) }
        }, onConnected: { [weak self] link in
            Task { @MainActor in
                guard let self = self else { return }
                self.signalLink = link
                link.sendHello(name: self.myName, fingerprint: self.myFingerprint,
                               pubkey: self.pubB64, appv: ConnectionToken.appVersion, direct: true)
                await self.rtc.startAsOfficer(sharedKey: self.sharedKey)
                self.status = "已发起连接（同 WiFi）"
            }
        }, onFailed: { [weak self] err in
            Task { @MainActor in self?.status = "连不上：\(err)" }
        })
    }

    private func handleSignal(_ ev: Signaling.SignalEvent) {
        switch ev {
        case .hello(let h):
            appendLog("收到 hello：\(h.name) 指纹 \(String(h.fingerprint.prefix(12)))")
            lastHelloPub = h.pubkey
            if !h.pubkey.isEmpty, let der = ConnectionToken.base64UrlDecode(h.pubkey),
               let key = try? CryptoKitBridge.deriveSharedKey(own: identity, peerPubDER: der) {
                sharedKey = key
                appendLog("已协商共享密钥")
            }
        case .offer(let sdp):
            Task { await self.rtc.startAsAnswerer(offerSDP: sdp, sharedKey: self.sharedKey) }
        case .answer(let sdp):
            Task { await self.rtc.applyAnswer(sdp) }
        case .candidate(let sdp, let mid, let index):
            rtc.addCandidate(sdp, mid: mid, index: index)
        case .disconnected:
            status = "对方断开"
        }
    }

    private func handleOutgoingSignal(type: String, obj: [String: Any]) {
        guard let sdp = obj["sdp"] as? String else { return }
        if type == "candidate" {
            signalLink?.sendCandidate(sdp: sdp, mid: obj["sdpMid"] as? String ?? "",
                                      index: obj["sdpMLineIndex"] as? Int ?? 0)
            return
        }
        // offer/answer：同 WiFi 走信令连接；记事本走板
        if let link = signalLink {
            if type == "offer" { link.sendOffer(sdp) } else { link.sendAnswer(sdp) }
        } else if type == "offer" {
            Task { await writeNotepadOffer(sdp) }
        } else if type == "answer" {
            Task { await writeNotepadAnswer(sdp) }
        }
    }

    private func writeNotepadOffer(_ sdp: String) async {
        let token = ConnectionToken.encodeOffer(sdp: sdp, fingerprint: myFingerprint,
                                                 pubkeyB64: pubB64, name: myName, session: sessionId)
        let line = NotepadSync.BoardLine(from: myId, to: notepadTarget.isEmpty ? "*" : notepadTarget,
                                         ts: Int64(Date().timeIntervalSince1970 * 1000),
                                         kind: "offer", payload: token)
        _ = await notepad.writeBoardLine(line)
        appendLog("offer 已写入记事本，等对方回执")
        status = "offer 已写入记事本，等对方回执"
    }

    // MARK: - 记事本信令

    func startNotepad() {
        guard notepad.isConfigured else {
            status = "请先在设置里填记事本地址和密码"
            return
        }
        status = "记事本监听中…"
        appendLog("记事本开始轮询")
        notepadTask?.cancel()
        notepadTask = Task {
            while !Task.isCancelled {
                guard let lines = await notepad.readBoard() else {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                if let offerLine = notepad.latestOffer(lines: lines, myId: myId),
                   let token = ConnectionToken.decode(offerLine.payload), ConnectionToken.verifyIdentity(token) {
                    appendLog("记事本收到 offer，生成 answer")
                    // 从连接码公钥算共享密钥
                    if let der = ConnectionToken.base64UrlDecode(token.pubkey),
                       let key = try? CryptoKitBridge.deriveSharedKey(own: identity, peerPubDER: der) {
                        sharedKey = key
                    }
                    await self.rtc.startAsAnswerer(offerSDP: token.sdp, sharedKey: self.sharedKey)
                    notepadTarget = token.fingerprint
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    func stopNotepad() {
        notepadTask?.cancel()
        notepadTask = nil
        appendLog("记事本轮询已停")
    }

    func generateNotepadOffer() async {
        guard notepad.isConfigured, !notepadTarget.isEmpty else {
            status = "请填对方指纹和记事本配置"
            return
        }
        status = "正在生成记事本 offer…"
        await rtc.startAsOfficer(sharedKey: sharedKey)
        // offer 就绪后由 onSignal → handleOutgoingSignal 写板（需补 offer 写板）
    }

    private func writeNotepadAnswer(_ sdp: String) async {
        let token = ConnectionToken.encodeAnswer(sdp: sdp, fingerprint: myFingerprint,
                                                  pubkeyB64: pubB64, name: myName, session: sessionId)
        let line = NotepadSync.BoardLine(from: myId, to: notepadTarget.isEmpty ? "*" : notepadTarget,
                                         ts: Int64(Date().timeIntervalSince1970 * 1000),
                                         kind: "answer", payload: token)
        _ = await notepad.writeBoardLine(line)
        appendLog("answer 已写入记事本")
    }

    // MARK: - 消息

    func sendMessage() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if rtc.send(text: text) {
            messages.append(ChatMessage(text: text, mine: true))
            inputText = ""
        } else {
            status = "还没连上对方"
        }
    }

    private func receive(_ text: String) {
        messages.append(ChatMessage(text: text, mine: false))
        appendLog("收到消息：\(text)")
    }
}
