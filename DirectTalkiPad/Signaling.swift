import Foundation
import Network

/// 与安卓 Signaling 协议对齐的 TCP 信令（同 WiFi 通道）。
/// 端口 47831，行协议，每行一条 JSON：hello / offer / answer / candidate / direct-reject。
/// 只交换建连信息，不传聊天内容（聊天走 WebRTC DataChannel）。
final class Signaling {
    static let signalPort: UInt16 = 47831

    struct PeerHello {
        var name: String
        var fingerprint: String
        var pubkey: String
        var appv: Int
        var direct: Bool
    }

    enum SignalEvent {
        case hello(PeerHello)
        case offer(String)
        case answer(String)
        case candidate(sdp: String, mid: String, index: Int)
        case disconnected
    }

    /// 一条信令连接：读行 + 写行
    final class Link {
        private var connection: NWConnection
        private var buffer = Data()
        private let onEvent: (SignalEvent) -> Void
        private let queue = DispatchQueue(label: "dt.signal")

        init(connection: NWConnection, onEvent: @escaping (SignalEvent) -> Void) {
            self.connection = connection
            self.onEvent = onEvent
            connection.stateUpdateHandler = { [weak self] state in
                if case .failed = state, let self = self { self.onEvent(.disconnected) }
            }
            connection.start(queue: queue)
            readLoop()
        }

        private func readLoop() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self = self else { return }
                if let d = data, !d.isEmpty {
                    self.buffer.append(d)
                    self.drainLines()
                }
                if isComplete || error != nil {
                    self.onEvent(.disconnected)
                    return
                }
                self.readLoop()
            }
        }

        private func drainLines() {
            while let nl = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<nl]
                buffer = buffer[buffer.index(after: nl)...]
                guard let line = String(data: lineData, encoding: .utf8) else { continue }
                dispatch(line)
            }
        }

        private func dispatch(_ line: String) {
            guard let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let type = obj["type"] as? String else { return }
            switch type {
            case "hello":
                onEvent(.hello(PeerHello(
                    name: obj["name"] as? String ?? "",
                    fingerprint: obj["fingerprint"] as? String ?? "",
                    pubkey: obj["pubkey"] as? String ?? "",
                    appv: obj["appv"] as? Int ?? 0,
                    direct: obj["direct"] as? Bool ?? false)))
            case "offer": onEvent(.offer(obj["sdp"] as? String ?? ""))
            case "answer": onEvent(.answer(obj["sdp"] as? String ?? ""))
            case "candidate":
                onEvent(.candidate(sdp: obj["sdp"] as? String ?? "",
                                   mid: obj["sdpMid"] as? String ?? "",
                                   index: obj["sdpMLineIndex"] as? Int ?? 0))
            default: break
            }
        }

        func send(_ obj: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: obj),
                  var line = String(data: data, encoding: .utf8) else { return }
            line += "\n"
            let payload = Data(line.utf8)
            connection.send(content: payload, completion: .contentProcessed({ _ in }))
        }

        func sendHello(name: String, fingerprint: String, pubkey: String, appv: Int, direct: Bool) {
            send(["type": "hello", "name": name, "fingerprint": fingerprint,
                  "pubkey": pubkey, "appv": appv, "direct": direct])
        }
        func sendOffer(_ sdp: String) { send(["type": "offer", "sdp": sdp]) }
        func sendAnswer(_ sdp: String) { send(["type": "answer", "sdp": sdp]) }
        func sendCandidate(sdp: String, mid: String, index: Int) {
            send(["type": "candidate", "sdp": sdp, "sdpMid": mid, "sdpMLineIndex": index])
        }
        func cancel() { connection.cancel() }
    }

    /// 主动连到对方信令端口（用 mDNS 发现的 NWEndpoint）
    static func connect(endpoint: NWEndpoint, onEvent: @escaping (SignalEvent) -> Void,
                        onConnected: @escaping (Link) -> Void, onFailed: @escaping (String) -> Void) {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let conn = NWConnection(to: endpoint, using: params)
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                onConnected(Link(connection: conn, onEvent: onEvent))
            case .failed(let err):
                onFailed(err.localizedDescription)
            default: break
            }
        }
        conn.start(queue: .global())
    }

    /// 主动连到对方信令端口（用 IP 字符串）
    static func connect(host: String, onEvent: @escaping (SignalEvent) -> Void,
                        onConnected: @escaping (Link) -> Void, onFailed: @escaping (String) -> Void) {
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: signalPort)!)
        connect(endpoint: endpoint, onEvent: onEvent, onConnected: onConnected, onFailed: onFailed)
    }

}
