import Foundation
import Network

/// 同一 WiFi 的 mDNS 发现（对应安卓 Discovery.kt）。
/// 广播 _directtalk._tcp. 服务，同时搜索同 WiFi 下的其他设备。
/// 只交换"对方存在 + 局域网地址"，不经任何服务器。
@MainActor
final class LanDiscovery: ObservableObject {
    @Published private(set) var peers: [Peer] = []

    struct Peer: Identifiable, Hashable {
        var id: String { name }
        var name: String
        var host: String
    }

    private let serviceType = "_directtalk._tcp."
    private let port: UInt16 = 47831
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var serviceName: String = ""

    func start(serviceName: String) {
        self.serviceName = serviceName
        startAdvertising()
        startBrowsing()
    }

    func stop() {
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
    }

    func rediscover() {
        browser?.cancel()
        startBrowsing()
    }

    private func startAdvertising() {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        guard let ln = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!) else { return }
        ln.service = NWListener.Service(name: serviceName, type: serviceType)
        ln.newConnectionHandler = { _ in /* 来电由 SignalingServer 处理，这里只广播 */ }
        ln.stateUpdateHandler = { state in
            if case .failed = state { ln.cancel() }
        }
        ln.start(queue: .global())
        self.listener = ln
    }

    private func startBrowsing() {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let br = NWBrowser(for: .bonjour(type: serviceType, domain: nil), using: params)
        br.stateUpdateHandler = { state in
            if case .failed = state { br.cancel() }
        }
        br.browseResultsChangedHandler = { [weak self] (results: Set<NWBrowser.Result>, _: Set<NWBrowser.Result.Change>) in
            Task { @MainActor in
                guard let self = self else { return }
                var found: [Peer] = []
                for r in results {
                    if case .service(let name, _, _) = r.endpoint, name != self.serviceName {
                        found.append(Peer(name: name, host: name))
                    }
                }
                self.peers = found
            }
        }
        br.start(queue: .global())
        self.browser = br
    }

    /// 解析服务名到主机地址（供信令连接用）
    func resolve(name: String, completion: @escaping (String?) -> Void) {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: serviceType, domain: nil), using: params)
        browser.browseResultsChangedHandler = { (results: Set<NWBrowser.Result>, _: Set<NWBrowser.Result.Change>) in
            for r in results {
                if case .service(let n, _, _) = r.endpoint, n == name {
                    browser.cancel()
                    completion(name)  // Network.framework 可直接用 endpoint 连，这里简化返回 name
                    return
                }
            }
        }
        browser.start(queue: .global())
    }
}
