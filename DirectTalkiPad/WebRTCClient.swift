import Foundation
import CryptoKit
import WebRTC

/// 与安卓 PeerConnectionManager 对齐的 WebRTC 直连封装。
/// - DataChannel 名 "chat"，与安卓一致
/// - STUN: stun.l.google.com:19302 + stun.cloudflare.com:3478，不配 TURN（打洞失败不中继）
/// - 消息走应用层 AES-GCM 加密（密钥由 ECDH 协商），DataChannel 只传密文
@MainActor
final class WebRTCClient: NSObject, ObservableObject {
    @Published private(set) var connectionState: String = "new"
    @Published private(set) var dataChannelOpen: Bool = false
    @Published private(set) var log: String = ""

    var onMessage: ((String) -> Void)?
    var onSignal: (([String: Any]) -> Void)?

    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory()
        )
    }()

    private var pc: RTCPeerConnection?
    private var dataChannel: RTCDataChannel?
    private var sharedKey: SymmetricKey?

    private func appendLog(_ s: String) { Task { @MainActor in self.log += s + "\n" } }

    // MARK: - 建连

    private func buildPC() -> RTCPeerConnection? {
        let config = RTCConfiguration()
        config.iceServers = [
            RTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"]),
            RTCIceServer(urlStrings: ["stun:stun.cloudflare.com:3478"])
        ]
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherContinually
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = WebRTCClient.factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            appendLog("PeerConnection 创建失败")
            return nil
        }
        return pc
    }

    func startAsOfficer(sharedKey: SymmetricKey?) async {
        self.sharedKey = sharedKey
        guard let newPC = buildPC() else { return }
        self.pc = newPC
        if let dc = newPC.dataChannel(forLabel: "chat", configuration: RTCDataChannelConfiguration()) {
            dc.delegate = self
            self.dataChannel = dc
        }
        appendLog("生成 offer…")
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let offer = await withCheckedContinuation({ (c: CheckedContinuation<RTCSessionDescription?, Never>) in
            newPC.offer(for: constraints) { sdp, _ in c.resume(returning: sdp) }
        }) else { appendLog("offer 生成失败"); return }
        _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            newPC.setLocalDescription(offer) { err in c.resume(returning: err == nil) }
        }
        // 等 ICE 收集（简化等 3 秒，等价安卓 waitForGatheringThen）
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let finalSDP = newPC.localDescription?.sdp ?? offer.sdp
        appendLog("offer 就绪，长度 \(finalSDP.count)")
        onSignal?(["type": "offer", "sdp": finalSDP])
    }

    func startAsAnswerer(offerSDP: String, sharedKey: SymmetricKey?) async {
        self.sharedKey = sharedKey
        guard let newPC = buildPC() else { return }
        self.pc = newPC
        let offer = RTCSessionDescription(type: .offer, sdp: offerSDP)
        _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            newPC.setRemoteDescription(offer) { err in c.resume(returning: err == nil) }
        }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let answer = await withCheckedContinuation({ (c: CheckedContinuation<RTCSessionDescription?, Never>) in
            newPC.answer(for: constraints) { sdp, _ in c.resume(returning: sdp) }
        }) else { appendLog("answer 生成失败"); return }
        _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            newPC.setLocalDescription(answer) { err in c.resume(returning: err == nil) }
        }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let finalSDP = newPC.localDescription?.sdp ?? answer.sdp
        appendLog("answer 就绪，长度 \(finalSDP.count)")
        onSignal?(["type": "answer", "sdp": finalSDP])
    }

    func applyAnswer(_ sdp: String) async {
        let answer = RTCSessionDescription(type: .answer, sdp: sdp)
        _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            pc?.setRemoteDescription(answer) { err in c.resume(returning: err == nil) }
        }
        appendLog("已应用 answer")
    }

    func addCandidate(_ sdp: String, mid: String, index: Int) {
        let cand = RTCIceCandidate(sdp: sdp, sdpMLineIndex: Int32(index), sdpMid: mid)
        pc?.add(cand)
    }

    // MARK: - 消息

    func send(text: String) -> Bool {
        guard let dc = dataChannel, dc.readyState == .open else { return false }
        var payload = text
        if let key = sharedKey, let enc = CryptoKitBridge.encrypt(key, text) as Data? {
            payload = enc.base64EncodedString()
        }
        let buffer = RTCDataBuffer(data: Data(payload.utf8), isBinary: false)
        return dc.sendData(buffer)
    }

    func close() {
        dataChannel?.close(); dataChannel = nil
        pc?.close(); pc = nil
        dataChannelOpen = false
        connectionState = "closed"
    }
}

// MARK: - RTCPeerConnectionDelegate
extension WebRTCClient: RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Task { @MainActor in self.connectionState = "\(newState.rawValue)" }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        onSignal?(["type": "candidate", "sdp": candidate.sdp,
                   "sdpMid": candidate.sdpMid ?? "", "sdpMLineIndex": candidate.sdpMLineIndex])
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        Task { @MainActor in
            self.dataChannel = dataChannel
            dataChannel.delegate = self
            self.appendLog("收到对方 DataChannel")
        }
    }
}

// MARK: - RTCDataChannelDelegate
extension WebRTCClient: RTCDataChannelDelegate {
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        Task { @MainActor in
            self.dataChannelOpen = dataChannel.readyState == .open
            if self.dataChannelOpen { self.appendLog("DataChannel 已打开 ✅") }
        }
    }
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let text = String(data: buffer.data, encoding: .utf8) ?? ""
        var plain = text
        if let key = sharedKey, let d = Data(base64Encoded: text), let dec = CryptoKitBridge.decrypt(key, d) {
            plain = dec
        }
        onMessage?(plain)
    }
}
