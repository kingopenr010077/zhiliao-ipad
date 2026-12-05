import Foundation
import Network

/// 同一 WiFi 的 mDNS 发现（对应安卓 Discovery.kt）。
/// 广播 _directtalk._tcp. 服务，同时搜索同 WiFi 下的其他设备。
/// 用 Timer 定期读 browser.browseResults，避免闭包类型推断问题。
final class LanDiscovery: ObservableObject {
    @Published private(set) var peers: [Peer] = []

    struct Peer: Identifiable {
        var id: String { name }
        var name: String
        var endpoint: NWEndpoint
    }

    private let serviceType = "_directtalk._tcp."
    private let port: UInt16 = 47831
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var timer: Timer?
    private var serviceName: String = ""

    func start(serviceName: String) {
        self.serviceName = serviceName
        startAdvertising()
        startBrowsing()
        DispatchQueue.main.async {
            self.timer?.invalidate()
            self.timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                self?.poll()
            }
        }
    }

    func stop() {
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        DispatchQueue.main.async { self.timer?.invalidate(); self.timer = nil }
    }

    func rediscover() { poll() }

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
        br.start(queue: .global())
        self.browser = br
    }

    /// 定期从 browser 读取当前结果。不解构 service 关联值（避免类型歧义），
    /// 直接保留 NWEndpoint 供连接使用，显示名用 endpoint 描述。
    private func poll() {
        guard let results = browser?.browseResults else { return }
        let myName = self.serviceName
        var found: [Peer] = []
        for r in results {
            let endpoint = r.endpoint
            var isService = false
            switch endpoint {
            case .service:
                isService = true
            default:
                isService = false
            }
            if !isService { continue }
            let desc = String(describing: endpoint)
            if desc.contains(myName) { continue }  // 跳过自己
            found.append(Peer(name: desc, endpoint: endpoint))
        }
        self.peers = found
    }
}
