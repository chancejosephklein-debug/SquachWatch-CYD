import Foundation
import Combine
import Network

// One thing found on the local network by Bonjour.
struct LocalService: Identifiable, Equatable {
    let id: String
    let name: String
    let type: String      // "googlecast", "airplay", ...
}

// What the iPhone can honestly tell about Wi-Fi without the paid Apple
// Developer "wifi-info" entitlement: the kind of connection it is on, its own
// address on the network, and the devices that answer Bonjour (mDNS) on that
// same network. iOS has no API that lists nearby Wi-Fi networks (Apple
// TN3111), so this is the real, working substitute.
final class LocalNetworkManager: ObservableObject {
    @Published private(set) var pathText = "Checking..."
    @Published private(set) var ipText = "—"
    @Published private(set) var services: [LocalService] = []
    @Published private(set) var statusText = "Not started"
    @Published private(set) var blocked = false

    // The service types browsed. Info.plist NSBonjourServices lists the same
    // names; iOS shows the local network prompt and refuses unlisted types.
    private static let types = [
        "_googlecast._tcp",
        "_airplay._tcp",
        "_raop._tcp",
        "_ipp._tcp",
        "_printer._tcp",
        "_hap._tcp",
        "_matter._tcp",
        "_smb._tcp",
        "_ssh._tcp",
        "_spotify-connect._tcp",
        "_workstation._tcp",
        "_http._tcp",
    ]

    private let queue = DispatchQueue(label: "com.squachwatch.localnetwork")
    // A cancelled NWPathMonitor cannot be restarted, so start() makes a new
    // one each time the Signals tab appears.
    private var monitor: NWPathMonitor?
    private var browsers: [NWBrowser] = []
    private var perType: [String: Set<String>] = [:]
    private var started = false

    // Main thread only (SwiftUI onAppear / onDisappear).
    func start() {
        if started { return }
        started = true
        blocked = false
        statusText = "Looking for devices..."

        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let text: String
            switch path.status {
            case .satisfied:
                if path.usesInterfaceType(.wifi) { text = "Wi-Fi" }
                else if path.usesInterfaceType(.cellular) { text = "Cellular" }
                else if path.usesInterfaceType(.wiredEthernet) { text = "Wired" }
                else { text = "Online" }
            case .requiresConnection: text = "Not connected"
            case .unsatisfied: text = "Offline"
            @unknown default: text = "Unknown"
            }
            let ip = LocalNetworkManager.wifiAddress() ?? "—"
            DispatchQueue.main.async {
                self?.pathText = text
                self?.ipText = ip
            }
        }
        pathMonitor.start(queue: queue)
        monitor = pathMonitor

        for type in LocalNetworkManager.types {
            let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: .tcp)
            browser.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    DispatchQueue.main.async { self?.clearBlocked() }
                case .failed(let error), .waiting(let error):
                    // Local network permission being off arrives as a DNS
                    // policy-denied error (-65570), sometimes as .waiting
                    // rather than .failed (Apple TN3179).
                    if LocalNetworkManager.isPolicyDenied(error) {
                        DispatchQueue.main.async { self?.markBlocked() }
                    } else if case .failed = state {
                        DispatchQueue.main.async { self?.statusText = "Local network browse failed: \(error.localizedDescription)" }
                    }
                default:
                    break
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                var names: Set<String> = []
                for result in results {
                    if case let .service(name, _, _, _) = result.endpoint, !name.isEmpty {
                        names.insert(name)
                    }
                }
                DispatchQueue.main.async {
                    self?.update(type: type, names: names)
                }
            }
            browser.start(queue: queue)
            browsers.append(browser)
        }
    }

    func stop() {
        guard started else { return }
        started = false
        monitor?.cancel()
        monitor = nil
        for browser in browsers { browser.cancel() }
        browsers.removeAll()
        perType.removeAll()
        services = []
        blocked = false
        statusText = "Paused"
    }

    private static func isPolicyDenied(_ error: NWError) -> Bool {
        switch error {
        case .dns(let code):
            return code == -65570          // kDNSServiceErr_PolicyDenied
        case .posix(let code):
            return code == .EPERM
        default:
            return false
        }
    }

    private func markBlocked() {
        blocked = true
        statusText = "Local network is blocked. Allow it in Settings › Privacy › Local Network."
    }

    private func clearBlocked() {
        guard blocked else { return }
        blocked = false
        statusText = services.isEmpty ? "No local devices answered yet" : "\(services.count) local \(services.count == 1 ? "device" : "devices")"
    }

    private func update(type: String, names: Set<String>) {
        if names.isEmpty {
            perType.removeValue(forKey: type)
        } else {
            perType[type] = names
        }
        var out: [LocalService] = []
        for t in LocalNetworkManager.types {
            guard let set = perType[t] else { continue }
            let kind = t.replacingOccurrences(of: "_", with: "")
                .replacingOccurrences(of: "._tcp", with: "")
                .replacingOccurrences(of: ".", with: "")
            for name in set.sorted() {
                out.append(LocalService(id: "\(t)|\(name)", name: name, type: kind))
            }
        }
        services = out
        guard !blocked else { return }
        if out.isEmpty {
            statusText = "No local devices answered yet"
        } else {
            statusText = "\(out.count) local \(out.count == 1 ? "device" : "devices")"
        }
    }

    // The iPhone's own IPv4 address on Wi-Fi (en0), by asking the OS for its
    // interfaces. No entitlement needed.
    private static func wifiAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard let sa = ptr.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            guard name == "en0" || name == "en1" else { continue }
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                address = String(cString: host)
                break
            }
        }
        return address
    }
}
