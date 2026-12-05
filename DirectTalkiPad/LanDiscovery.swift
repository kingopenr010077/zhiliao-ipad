import Foundation
import Network

/// 同一 WiFi 的 mDNS 发现（对应安卓 Discovery.kt）。
/// 广播 _directtalk._tcp. 服务，同时搜索同 WiFi 下的其他设备。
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
        ln.newConnectionHandler = { _ in }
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
        let myName = self.serviceName
        br.browseResultsChangedHandler = { (results: Set<NWBrowser.Result>, changes: Set<NWBrowser.Result.Change>) in
            _ = changes
            var found: [Peer] = []
            for r in results {
                if case .service(let name, _, _) = r.endpoint, name != myName {
                    found.append(Peer(name: name, host: name))
                }
            }
            DispatchQueue.main.async {
                // 用对象标识回写，避免捕获 self 造成的 actor 歧义
                NotificationCenter.default.post(name: .dtPeersUpdated, object: found)
            }
        }
        br.start(queue: .global())
        self.browser = br
    }
}

extension Notification.Name {
    static let dtPeersUpdated = Notification.Name("dtPeersUpdated")
}
