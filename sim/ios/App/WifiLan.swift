import Foundation
import Combine
import Network
import Darwin

// The Wi-Fi scan. iPhone gives apps no way to list neighboring Wi-Fi networks
// (Apple TN3111: no public API, and the Wi-Fi Scanner in AirPort Utility is
// gone), so this scans the Wi-Fi network the iPhone is joined to instead, with
// no key and no limit:
//
//   1. UPnP search: a unicast M-SEARCH to port 1900 of every host on the
//      network (IP multicast needs an Apple entitlement that a free-account
//      build cannot have), then each answer's description document for the
//      device's name, maker and model.
//   2. A TCP connect sweep of the hosts on the same subnet on the ports that
//      cameras, recorders, printers, Cast devices and SSH answer on.
//   3. Banners from what answered: web page titles and Server headers, RTSP
//      OPTIONS replies, SSH banners.
//   4. Classification with the firmware's own Wi-Fi rules
//      (sqw_ios_classify_wifi: flock-, Flock Camera, AXON-, AB2-...,
//      Pineapple_, pwned, the dashcam and hidden-camera names) plus camera,
//      recorder, dashcam, doorbell and smart-speaker brand words.
//
// It runs with every Squatcher scan (and from the Scan button) and every
// device it finds is written into the active scan session file by the engine
// (sqw_ios_scan_wifi), so the Wi-Fi rows sit next to the BLE rows.

// One device found on the Wi-Fi network this iPhone is joined to.
struct WifiLanDevice: Identifiable, Equatable {
    let ip: String
    var name: String
    var kind: String          // Router, Camera, Recorder, Dashcam, Doorbell, Speaker, TV, Printer, Computer, Smart home, Phone, Device
    var type: String          // firmware Wi-Fi match: FLOCK, AXON, CAMERA, META, RING, HACKER, LISTENER ("" none)
    var vendor: String
    var conf: String          // HIGH CONF / MED CONF / LOW CONF
    var heading: String       // firmware device page heading ("" when a brand word matched, not the firmware rules)
    var reason: String        // the rule or port that flagged it ("" when not flagged)
    var model: String
    var services: String      // "UPnP;HTTP:80;RTSP:554"
    var evidence: String
    var firstSeen: Date
    var lastSeen: Date

    var id: String { ip }
    var flagged: Bool { !type.isEmpty }

    // Why the row is flagged, in one line ("" when not flagged).
    var whyFlagged: String {
        if !reason.isEmpty { return reason }
        if heading.isEmpty { return "" }
        return "Firmware Wi-Fi rule · device page \(heading)"
    }

    var serviceList: [String] {
        services.isEmpty ? [] : services.split(separator: ";").map(String.init)
    }

    // "Flock-Cam · RTSP:554 · HTTP:80" (the badge shows FLOCK) or
    // "Router · HTTP:80 · UPnP".
    var subtitle: String {
        var parts: [String] = []
        if !type.isEmpty {
            parts.append(vendor.isEmpty ? kind : vendor)
        } else if !kind.isEmpty {
            parts.append(kind)
        }
        parts.append(contentsOf: serviceList)
        return parts.joined(separator: " · ")
    }
}

// What the TCP sweep and the banner reads learned about one address.
struct WifiHostFacts {
    let ip: String
    var gateway = false          // the address the phone uses as its router
    var ports: Set<UInt16> = []
    var upnp: WifiUpnpInfo? = nil
    var httpTitle = ""
    var httpServer = ""
    var httpAuth = ""
    var httpStatus = ""
    var rtspServer = ""
    var rtspPublic = ""
    var sshBanner = ""

    // Everything the device said about itself, for the brand rules.
    var searchText: String {
        var parts: [String] = []
        if let u = upnp {
            parts.append(contentsOf: [u.friendlyName, u.manufacturer, u.modelName, u.modelNumber, u.deviceType, u.server])
        }
        parts.append(contentsOf: [httpTitle, httpServer, httpAuth, rtspServer, rtspPublic, sshBanner])
        return parts.filter { !$0.isEmpty }.joined(separator: " | ")
    }
}

struct WifiUpnpInfo {
    var friendlyName = ""
    var manufacturer = ""
    var modelName = ""
    var modelNumber = ""
    var deviceType = ""
    var server = ""
}

final class WifiLanScanner: ObservableObject {
    @Published private(set) var devices: [WifiLanDevice] = []
    @Published private(set) var isScanning = false
    @Published private(set) var onWifi = false
    @Published private(set) var networkText = "Not on Wi-Fi"
    @Published private(set) var statusText = "Wi-Fi scan has not run yet"
    @Published private(set) var progressText = ""
    @Published private(set) var lastScan: Date?

    // Called on the main thread after every sweep with the current list, so the
    // app can write the Wi-Fi rows into the active scan session file.
    var onDevices: (([WifiLanDevice]) -> Void)?

    // Ports probed on every host: web interfaces, RTSP, Dahua and XMeye/DVR
    // ports, IPP printers, Google Cast and SSH.
    static let ports: [UInt16] = [80, 554, 8000, 8080, 8554, 37777, 34567, 631, 8008, 8009, 22]

    private let queue = DispatchQueue(label: "com.squachwatch.wifilan", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var autoOn = false          // queue only
    private var busy = false            // queue only
    private var rerun = false           // queue only
    private var pendingFull = false     // queue only
    private var lowPower = false        // queue only: battery guard pauses auto sweeps
    private var tickCount = 0           // queue only
    private var seenAt: [String: Date] = [:]   // queue only: first time each address answered
    // Hosts that answered on the joined network, and their last facts, so a
    // quick sweep only re-checks them; a full sweep rediscovers the subnet.
    private var knownHosts: Set<String> = []
    private var cachedFacts: [String: WifiHostFacts] = [:]
    private var netKey = ""

    static let quickSweepSeconds = 25

    // Start or stop the automatic sweeps that run with the Bluetooth scan: a
    // full sweep at once, then a quick re-check of the hosts that answered
    // every 25 seconds and a full sweep every 4th tick (about 100 seconds),
    // while the scan runs and the app is in front. Main thread only.
    func sync(bleScanning: Bool, appActive: Bool) {
        let want = bleScanning && appActive
        queue.async {
            guard want != self.autoOn else { return }
            self.autoOn = want
            self.timer?.cancel()
            self.timer = nil
            if want && !self.lowPower {
                self.tickCount = 0
                self.startTimer()
                self.sweepRequested(full: true)
            }
        }
    }

    // The battery guard: while on, the automatic sweeps stop; the Scan button
    // and the next sync still work.
    func setLowPower(_ on: Bool) {
        queue.async {
            guard on != self.lowPower else { return }
            self.lowPower = on
            self.timer?.cancel()
            self.timer = nil
            if !on && self.autoOn {
                self.tickCount = 0
                self.startTimer()
                self.sweepRequested(full: false)
            }
        }
    }

    // Queue only.
    private func startTimer() {
        timer?.cancel()
        timer = nil
        guard autoOn, !lowPower else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .seconds(WifiLanScanner.quickSweepSeconds),
                   repeating: .seconds(WifiLanScanner.quickSweepSeconds), leeway: .seconds(3))
        t.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.tickCount += 1
            let full = self.knownHosts.isEmpty || self.tickCount % 4 == 0
            self.sweepRequested(full: full)
        }
        t.resume()
        timer = t
    }

    // A manual sweep (the Scan button). Works with the Bluetooth scan paused.
    func scanNow() {
        queue.async { self.sweepRequested(full: true) }
    }

    // Queue only. One sweep at a time; a request that arrives during a sweep
    // runs once more right after it (a full request wins).
    private func sweepRequested(full: Bool) {
        if busy {
            rerun = true
            pendingFull = pendingFull || full
            return
        }
        busy = true
        var nextFull = full
        DispatchQueue.main.async { self.isScanning = true }
        repeat {
            rerun = false
            sweep(full: nextFull)
            nextFull = pendingFull
            pendingFull = false
        } while rerun
        busy = false
        DispatchQueue.main.async {
            self.isScanning = false
            self.progressText = ""
        }
    }

    // Queue only. A quick sweep re-checks the hosts that answered before; a
    // full sweep also runs the UPnP search and checks every host on the subnet.
    private func sweep(full: Bool) {
        guard let iface = WifiLanScanner.wifiIPv4() else {
            publish([], onWifi: false, network: "Not on Wi-Fi",
                    status: "Not on Wi-Fi. Join a Wi-Fi network, then scan again.")
            return
        }
        let router = WifiLanScanner.routerText(iface)
        let network = "Wi-Fi · \(iface.ip) · router \(router)"
        publishProgress(network: network)
        let key = "\(iface.addr)/\(iface.mask)"
        if key != netKey {
            netKey = key
            knownHosts = []
            cachedFacts = [:]
            seenAt = [:]
        }
        let allHosts = WifiLanScanner.hosts(iface)
        guard !allHosts.isEmpty else {
            publish([], onWifi: true, network: network, status: "Could not read this network's address range.")
            return
        }
        let doFull = full || knownHosts.isEmpty
        let hosts = doFull ? allHosts : allHosts.filter { knownHosts.contains($0) }
        guard !hosts.isEmpty else {
            publish([], onWifi: true, network: network, status: "No known hosts to re-check. Tap Scan for a full sweep.")
            return
        }
        DispatchQueue.main.async {
            self.progressText = doFull
                ? "Checking 0 of \(hosts.count) hosts · 0%"
                : "Re-checking \(hosts.count) known \(hosts.count == 1 ? "host" : "hosts")"
        }

        // 1. UPnP (full sweep only): who answers a search, and its document.
        var facts: [String: WifiHostFacts] = doFull ? [:] : cachedFacts.filter { knownHosts.contains($0.key) }
        if doFull {
            for (ip, upnp) in WifiLanScanner.discoverUpnp(hosts: hosts) {
                var f = facts[ip] ?? WifiHostFacts(ip: ip)
                f.upnp = upnp
                facts[ip] = f
            }
        }

        // 2. TCP sweep of the hosts.
        let ports = WifiLanScanner.ports
        var targets: [(String, UInt16)] = []
        targets.reserveCapacity(hosts.count * ports.count)
        for h in hosts {
            for p in ports { targets.append((h, p)) }
        }
        var lastPct = -1
        let hostCount = hosts.count
        let portCount = max(1, ports.count)
        let onProgress: (Int, Int) -> Void = { [weak self] done, total in
            let pct = total > 0 ? (done * 100 / total) : 0
            if lastPct < 0 || pct != lastPct {
                lastPct = pct
                let hostDone = min(hostCount, done / portCount + 1)
                DispatchQueue.main.async {
                    guard let self = self, self.isScanning else { return }
                    let next = "Checking \(hostDone) of \(hostCount) hosts · \(pct)%"
                    if self.progressText != next { self.progressText = next }
                }
            }
        }
        for (ip, open) in TcpSweep(targets: targets, onProgress: onProgress).run() {
            var f = facts[ip] ?? WifiHostFacts(ip: ip)
            f.ports = open
            facts[ip] = f
        }

        // 3. Read the banners of the hosts that answered: web pages, RTSP,
        // SSH. A handful of hosts at most, so they run side by side.
        var tasks: [(ip: String, port: UInt16)] = []
        for (ip, f) in facts {
            for p in f.ports.sorted() where WifiLanScanner.isProbePort(p) { tasks.append((ip, p)) }
        }
        if !tasks.isEmpty {
            let lock = NSLock()
            var banners: [String: String] = [:]
            DispatchQueue.concurrentPerform(iterations: tasks.count) { index in
                let t = tasks[index]
                let text = WifiLanScanner.banner(ip: t.ip, port: t.port)
                lock.lock()
                banners["\(t.ip)|\(t.port)"] = text
                lock.unlock()
            }
            for (key, text) in banners {
                guard !text.isEmpty else { continue }
                let parts = key.split(separator: "|")
                guard parts.count == 2, let port = UInt16(parts[1]) else { continue }
                let ip = String(parts[0])
                guard var f = facts[ip] else { continue }
                WifiLanScanner.absorbBanner(&f, port: port, text: text)
                facts[ip] = f
            }
        }

        // 4. Classify and publish. The router's address is labelled as such
        // when the device itself gave no better name.
        if var g = facts[router] { g.gateway = true; facts[router] = g }
        let now = Date()
        var out: [WifiLanDevice] = []
        for (ip, f) in facts {
            var d = WifiLanClassifier.classify(f)
            d.firstSeen = seenAt[ip] ?? now
            if seenAt[ip] == nil { seenAt[ip] = now }
            d.lastSeen = now
            out.append(d)
        }
        // An address that did not answer this sweep is no longer on the list;
        // its row still stays in the scan session file, where it was recorded.
        seenAt = seenAt.filter { facts[$0.key] != nil }
        cachedFacts = facts
        knownHosts = Set(facts.keys)
        out.sort { a, b in
            if a.flagged != b.flagged { return a.flagged }
            return (WifiLanScanner.ipValue(a.ip) ?? 0) < (WifiLanScanner.ipValue(b.ip) ?? 0)
        }
        publish(out, onWifi: true, network: network, status: WifiLanScanner.statusLine(out, when: now))
    }

    private func publishProgress(network: String) {
        DispatchQueue.main.async {
            self.onWifi = true
            self.networkText = network
        }
    }

    private func publish(_ list: [WifiLanDevice], onWifi: Bool, network: String, status: String) {
        DispatchQueue.main.async {
            self.devices = list
            self.onWifi = onWifi
            self.networkText = network
            self.statusText = status
            self.lastScan = Date()
            self.onDevices?(list)
        }
    }

    // Built once: a sweep ends every couple of minutes, but the list is
    // rebuilt on each scan and a fresh DateFormatter is slow to make.
    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm a"
        return formatter
    }()

    static func statusLine(_ list: [WifiLanDevice], when: Date) -> String {
        let clock = clockFormatter.string(from: when)
        if list.isEmpty { return "No devices answered on this network · scanned \(clock)" }
        let flagged = list.filter { $0.flagged }.count
        let n = "\(list.count) \(list.count == 1 ? "device" : "devices")"
        if flagged > 0 { return "\(n) · \(flagged) flagged · scanned \(clock)" }
        return "\(n) · scanned \(clock)"
    }

    // MARK: Interface and address range

    struct Iface4 {
        let ip: String
        let addr: UInt32
        let mask: UInt32
    }

    // The iPhone's own IPv4 address, netmask and address on Wi-Fi (en0/en1),
    // read from the OS interface list. No entitlement needed. nil when the
    // phone is not on Wi-Fi with a routable address.
    static func wifiIPv4() -> Iface4? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            guard name == "en0" || name == "en1" else { continue }   // Wi-Fi on iPhone
            guard let sa = ptr.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if ip.hasPrefix("169.254.") { continue }       // link-local: no network behind it
            let sin = UnsafeRawPointer(sa).assumingMemoryBound(to: sockaddr_in.self)
            let addr = UInt32(bigEndian: sin.pointee.sin_addr.s_addr)
            var mask: UInt32 = 0xFFFFFF00
            if let ma = ptr.pointee.ifa_netmask {
                let m = UnsafeRawPointer(ma).assumingMemoryBound(to: sockaddr_in.self)
                let mv = UInt32(bigEndian: m.pointee.sin_addr.s_addr)
                if mv != 0 { mask = mv }
            }
            return Iface4(ip: ip, addr: addr, mask: mask)
        }
        return nil
    }

    // Never sweep wider than a /24, and never wider than the phone's own
    // network: a guest /16 is still 254 hosts around the phone.
    static func scanMask(_ iface: Iface4) -> UInt32 {
        iface.mask.nonzeroBitCount >= 24 ? iface.mask : 0xFFFFFF00
    }

    static func routerText(_ iface: Iface4) -> String {
        ipString((iface.addr & scanMask(iface)) &+ 1)
    }

    // Every host on the network except the phone, the two likely router
    // addresses first.
    static func hosts(_ iface: Iface4) -> [String] {
        let mask = scanMask(iface)
        let network = iface.addr & mask
        let size = ~mask
        guard size >= 3 else { return [] }
        var out: [String] = []
        var h = network &+ 1
        let end = network &+ size
        while h < end && out.count < 254 {
            if h != iface.addr { out.append(ipString(h)) }
            h &+= 1
        }
        let first = out.filter { $0.hasSuffix(".1") || $0.hasSuffix(".254") }
        let rest = out.filter { !($0.hasSuffix(".1") || $0.hasSuffix(".254")) }
        return first + rest
    }

    static func ipString(_ v: UInt32) -> String {
        "\((v >> 24) & 0xFF).\((v >> 16) & 0xFF).\((v >> 8) & 0xFF).\(v & 0xFF)"
    }

    static func ipValue(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".")
        guard parts.count == 4 else { return nil }
        var v: UInt32 = 0
        for p in parts {
            guard let n = UInt32(p), n <= 255 else { return nil }
            v = (v << 8) | n
        }
        return v
    }

    static func isPrivateIPv4(_ s: String) -> Bool {
        guard let v = ipValue(s) else { return false }
        let a = (v >> 24) & 0xFF
        let b = (v >> 16) & 0xFF
        if a == 10 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && b >= 16 && b <= 31 { return true }
        if a == 169 && b == 254 { return true }
        return false
    }

    // MARK: UPnP / SSDP

    private struct SsdpReply {
        var location = ""
        var server = ""
        var st = ""
        var usn = ""
    }

    // UPnP discovery, then the description document of each answer. Takes
    // about 2 s: the M-SEARCH goes to every host once and replies are
    // collected until the deadline.
    static func discoverUpnp(hosts: [String]) -> [String: WifiUpnpInfo] {
        let replies = ssdpSearch(hosts: hosts)
        if replies.isEmpty { return [:] }
        var out: [String: WifiUpnpInfo] = [:]
        for (ip, r) in replies {
            var info = WifiUpnpInfo()
            info.server = r.server
            if !r.location.isEmpty, let u = URL(string: r.location), let h = u.host,
               isPrivateIPv4(h), let x = fetchUpnp(r.location) {
                info.friendlyName = x.friendlyName
                info.manufacturer = x.manufacturer
                info.modelName = x.modelName
                info.modelNumber = x.modelNumber
                info.deviceType = x.deviceType
            }
            if info.deviceType.isEmpty { info.deviceType = r.st }
            if !info.friendlyName.isEmpty || !info.manufacturer.isEmpty || !info.modelName.isEmpty ||
                !info.modelNumber.isEmpty || !info.server.isEmpty || !r.st.isEmpty || !r.usn.isEmpty {
                out[ip] = info
            }
        }
        return out
    }

    // Apple requires the restricted com.apple.developer.networking.multicast
    // entitlement for IP multicast on iOS 14+, which a free-account build
    // cannot have. So the M-SEARCH goes out as a unicast datagram to port
    // 1900 of every host on the network instead; many, not all, UPnP devices
    // answer a unicast search.
    private static func ssdpSearch(hosts: [String]) -> [String: SsdpReply] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        if fd < 0 { return [:] }
        defer { close(fd) }
        // Room for one search datagram per host without dropping any.
        var sndbuf: Int32 = 256 * 1024
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sndbuf, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(1900).bigEndian
        let msg = Array("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: ssdp:all\r\n\r\n".utf8)
        for ip in hosts {
            guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { continue }
            _ = withUnsafePointer(to: &addr) { ap in
                ap.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(fd, msg, msg.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        var out: [String: SsdpReply] = [:]
        let deadline = Date().addingTimeInterval(2.0)
        var buf = [UInt8](repeating: 0, count: 2048)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&pfd, 1, 120) <= 0 { continue }
            var from = sockaddr_storage()
            var flen = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let n = withUnsafeMutablePointer(to: &from) { fp in
                fp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(fd, &buf, buf.count, 0, sa, &flen)
                }
            }
            if n <= 0 { continue }
            let text = String(decoding: buf[0..<Int(n)], as: UTF8.self)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = withUnsafePointer(to: &from) { fp in
                fp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    getnameinfo(sa, flen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                }
            }
            var reply = SsdpReply()
            for rawLine in text.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
                guard let colon = rawLine.firstIndex(of: ":") else { continue }
                let key = rawLine[..<colon].trimmingCharacters(in: .whitespaces).uppercased()
                let val = rawLine[rawLine.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                switch key {
                case "LOCATION": reply.location = val
                case "SERVER": reply.server = val
                case "ST": reply.st = val
                case "USN": reply.usn = val
                default: break
                }
            }
            var ip = rc == 0 ? String(cString: host) : ""
            if ip.isEmpty, let u = URL(string: reply.location), let h = u.host { ip = h }
            guard !ip.isEmpty else { continue }
            if var old = out[ip] {
                if old.location.isEmpty { old.location = reply.location }
                if old.server.isEmpty { old.server = reply.server }
                if old.st.isEmpty { old.st = reply.st }
                if old.usn.isEmpty { old.usn = reply.usn }
                out[ip] = old
            } else {
                out[ip] = reply
            }
        }
        return out
    }

    private static func fetchUpnp(_ urlString: String) -> WifiUpnpInfo? {
        guard let url = URL(string: urlString) else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3.0
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 2.5)
        req.httpMethod = "GET"
        let sem = DispatchSemaphore(value: 0)
        var body: Data?
        session.dataTask(with: req) { data, _, _ in
            body = data
            sem.signal()
        }.resume()
        if sem.wait(timeout: .now() + 3.2) == .timedOut { return nil }
        guard let data = body, !data.isEmpty, data.count < 300_000 else { return nil }
        let xml = String(decoding: data.prefix(200_000), as: UTF8.self)
        var info = WifiUpnpInfo()
        info.friendlyName = xmlTag(xml, "friendlyName")
        info.manufacturer = xmlTag(xml, "manufacturer")
        info.modelName = xmlTag(xml, "modelName")
        info.modelNumber = xmlTag(xml, "modelNumber")
        info.deviceType = xmlTag(xml, "deviceType")
        return info
    }

    private static func xmlTag(_ xml: String, _ tag: String) -> String {
        guard let open = xml.range(of: "<\(tag)>"),
              let close = xml.range(of: "</\(tag)>", range: open.upperBound..<xml.endIndex) else { return "" }
        var s = String(xml[open.upperBound..<close.lowerBound])
        s = s.replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: "")
        s = s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
        return clean(s, limit: 80)
    }

    // Collapse whitespace and control characters to single spaces, cut to a
    // set length. Commas are fine here: the engine turns them into dots when
    // it writes the CSV.
    static func clean(_ s: String, limit: Int) -> String {
        let collapsed = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.count > limit ? String(collapsed.prefix(limit)) : collapsed
    }

    // MARK: Banners

    static func isProbePort(_ p: UInt16) -> Bool {
        switch p {
        case 80, 8000, 8080, 554, 8554, 22: return true
        default: return false
        }
    }

    static func banner(ip: String, port: UInt16) -> String {
        switch port {
        case 80, 8000, 8080:
            let req = "GET / HTTP/1.0\r\nHost: \(ip)\r\nUser-Agent: Squatcher\r\nAccept: */*\r\nConnection: close\r\n\r\n"
            return tcpBanner(ip: ip, port: port, request: req, waitMs: 900)
        case 554, 8554:
            let req = "OPTIONS rtsp://\(ip):\(port)/ RTSP/1.0\r\nCSeq: 1\r\nUser-Agent: Squatcher\r\n\r\n"
            return tcpBanner(ip: ip, port: port, request: req, waitMs: 700)
        case 22:
            return tcpBanner(ip: ip, port: port, request: "", waitMs: 700)
        default:
            return ""
        }
    }

    static func absorbBanner(_ f: inout WifiHostFacts, port: UInt16, text: String) {
        switch port {
        case 80, 8000, 8080:
            if f.httpTitle.isEmpty { f.httpTitle = httpTitle(text) }
            if f.httpServer.isEmpty { f.httpServer = httpField(text, "Server") }
            if f.httpAuth.isEmpty { f.httpAuth = httpRealm(httpField(text, "WWW-Authenticate")) }
            if f.httpStatus.isEmpty, let first = text.components(separatedBy: .newlines).first {
                let parts = first.split(separator: " ", maxSplits: 2)
                if parts.count >= 2 { f.httpStatus = String(parts[1]) }
            }
        case 554, 8554:
            if f.rtspServer.isEmpty { f.rtspServer = httpField(text, "Server") }
            if f.rtspPublic.isEmpty { f.rtspPublic = clean(httpField(text, "Public"), limit: 80) }
        case 22:
            for line in text.components(separatedBy: .newlines) {
                let l = line.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("SSH-") { f.sshBanner = clean(l, limit: 60); break }
            }
        default:
            break
        }
    }

    // The value of one header line (the first one with that name). Lines are
    // split on "\n" only: splitting on .newlines also splits on the "\r" of
    // every CRLF pair and leaves an empty line right after the status line.
    static func httpField(_ text: String, _ name: String) -> String {
        var first = true
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                if first { continue }
                break
            }
            first = false
            if line.hasPrefix("<") { break }     // the body began: no more headers
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if key == name.lowercased() {
                return clean(String(line[line.index(after: colon)...]), limit: 90)
            }
        }
        return ""
    }

    static func httpTitle(_ text: String) -> String {
        guard let open = text.range(of: "<title", options: .caseInsensitive),
              let gt = text.range(of: ">", range: open.upperBound..<text.endIndex),
              let close = text.range(of: "</title>", options: .caseInsensitive, range: gt.upperBound..<text.endIndex) else { return "" }
        return clean(String(text[gt.upperBound..<close.lowerBound]), limit: 60)
    }

    static func httpRealm(_ header: String) -> String {
        guard let r = header.range(of: "realm=", options: .caseInsensitive) else { return "" }
        var rest = header[r.upperBound...].trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("\"") {
            rest.removeFirst()
            if let end = rest.firstIndex(of: "\"") { rest = String(rest[..<end]) }
        } else if let comma = rest.firstIndex(of: ",") {
            rest = String(rest[..<comma])
        }
        return clean(rest, limit: 50)
    }

    // Connect, send the request (when there is one) and read the first reply.
    // Plain BSD sockets so the same code runs on the phone and is easy to
    // reason about; every wait has a fixed deadline.
    static func tcpBanner(ip: String, port: UInt16, request: String, waitMs: Int32) -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return "" }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return "" }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let rc = withUnsafePointer(to: &addr) { ap in
            ap.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 {
            if errno != EINPROGRESS { return "" }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            if poll(&pfd, 1, 600) <= 0 { return "" }
            var err: Int32 = 0
            var elen = socklen_t(MemoryLayout<Int32>.size)
            _ = withUnsafeMutablePointer(to: &err) { ep in
                ep.withMemoryRebound(to: UInt8.self, capacity: 4) { raw in
                    getsockopt(fd, SOL_SOCKET, SO_ERROR, raw, &elen)
                }
            }
            if err != 0 { return "" }
        }
        _ = fcntl(fd, F_SETFL, flags)       // back to blocking for send/recv
        var tv = timeval(tv_sec: 0, tv_usec: waitMs * 1000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        if !request.isEmpty {
            let bytes = Array(request.utf8)
            _ = send(fd, bytes, bytes.count, 0)
        }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = recv(fd, &buf, buf.count, 0)
        if n <= 0 { return "" }
        return String(decoding: buf[0..<Int(n)], as: UTF8.self)
    }
}

// TCP connect sweep with Network.framework: many connections in flight at
// once, each given up after 0.35 s, so a /24 on 11 ports takes a few seconds.
private final class TcpSweep {
    private final class Attempt {
        private let lock = NSLock()
        private var done = false
        func finish() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    private let targets: [(String, UInt16)]
    private let onProgress: ((Int, Int) -> Void)?
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.squachwatch.wifilan.tcp")
    private let done = DispatchSemaphore(value: 0)
    private let maxInFlight = 64
    private let timeout: TimeInterval = 0.35
    private var next = 0
    private var inFlight = 0
    private var completed = 0
    private var open: [String: Set<UInt16>] = [:]
    private var signalled = false
    private var stopped = false

    init(targets: [(String, UInt16)], onProgress: ((Int, Int) -> Void)? = nil) {
        self.targets = targets
        self.onProgress = onProgress
    }

    func run() -> [String: Set<UInt16>] {
        lock.lock()
        let first = takeLocked(maxInFlight)
        lock.unlock()
        for (ip, port) in first { begin(ip: ip, port: port) }
        // A sweep cut off by the hard cap stops starting new connections, so
        // a late timeout callback cannot keep the pool running.
        if done.wait(timeout: .now() + 40) == .timedOut {
            lock.lock()
            stopped = true
            lock.unlock()
        }
        lock.lock()
        let out = open
        lock.unlock()
        return out
    }

    // Caller holds the lock.
    private func takeLocked(_ n: Int) -> [(String, UInt16)] {
        var out: [(String, UInt16)] = []
        while inFlight < maxInFlight && next < targets.count && out.count < n {
            out.append(targets[next])
            next += 1
            inFlight += 1
        }
        return out
    }

    private func begin(ip: String, port: UInt16) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            complete(ip: ip, port: port, ok: false)
            return
        }
        let params = NWParameters.tcp
        params.prohibitedInterfaceTypes = [.cellular, .loopback]
        let conn = NWConnection(host: NWEndpoint.Host(ip), port: nwPort, using: params)
        let attempt = Attempt()
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self = self, let conn = conn else { return }
            switch state {
            case .ready:
                if attempt.finish() {
                    conn.cancel()
                    self.complete(ip: ip, port: port, ok: true)
                }
            case .failed, .waiting, .cancelled:
                if attempt.finish() {
                    conn.cancel()
                    self.complete(ip: ip, port: port, ok: false)
                }
            default:
                break
            }
        }
        queue.asyncAfter(deadline: .now() + timeout) {
            if attempt.finish() {
                conn.cancel()
                self.complete(ip: ip, port: port, ok: false)
            }
        }
        conn.start(queue: queue)
    }

    private func complete(ip: String, port: UInt16, ok: Bool) {
        var fire = false
        var progress = 0
        var total = 0
        lock.lock()
        if ok { open[ip, default: []].insert(port) }
        if stopped {
            lock.unlock()
            return
        }
        inFlight -= 1
        completed += 1
        progress = completed
        total = targets.count
        let more = takeLocked(maxInFlight)
        if inFlight == 0 && next >= targets.count && !signalled {
            signalled = true
            fire = true
        }
        lock.unlock()
        for (i, p) in more { begin(ip: i, port: p) }
        onProgress?(progress, total)
        if fire { done.signal() }
    }
}

// Turns the facts gathered about one address into a row: the firmware's own
// Wi-Fi rules first (so a Flock or Axon name, or a network the firmware knows,
// gets the same type, vendor and confidence as on the CYD), then the camera,
// recorder, dashcam, doorbell and speaker brand words, then open camera ports.
enum WifiLanClassifier {
    private struct BrandRule {
        let tokens: [String]
        let type: String
        let kind: String
        let label: String
        let conf: String
    }

    // First match wins. Every token must start and end a word, so "ring" does
    // not match "during" and "tv" does not match "atv".
    private static let rules: [BrandRule] = [
        // Flock, Axon and Meta: the makers the firmware names too.
        BrandRule(tokens: ["flock", "flockcamera", "flock-"], type: "FLOCK", kind: "Camera", label: "Flock", conf: "HIGH CONF"),
        BrandRule(tokens: ["axon", "taser"], type: "AXON", kind: "Camera", label: "Axon", conf: "HIGH CONF"),
        BrandRule(tokens: ["meta", "ray-ban", "rayban", "wayfarer", "oculus", "meta quest"], type: "META", kind: "Glasses", label: "Meta", conf: "HIGH CONF"),
        // Camera and recorder makers.
        BrandRule(tokens: ["hikvision", "hik-connect", "hikconnect", "ezviz", "hilook"], type: "CAMERA", kind: "Camera", label: "Hikvision", conf: "HIGH CONF"),
        BrandRule(tokens: ["dahua", "amcrest", "lorex", "imou", "lechange"], type: "CAMERA", kind: "Camera", label: "Dahua", conf: "HIGH CONF"),
        BrandRule(tokens: ["reolink"], type: "CAMERA", kind: "Camera", label: "Reolink", conf: "HIGH CONF"),
        BrandRule(tokens: ["uniview", "unv"], type: "CAMERA", kind: "Camera", label: "Uniview", conf: "HIGH CONF"),
        BrandRule(tokens: ["annke"], type: "CAMERA", kind: "Camera", label: "Annke", conf: "HIGH CONF"),
        BrandRule(tokens: ["swann"], type: "CAMERA", kind: "Camera", label: "Swann", conf: "HIGH CONF"),
        BrandRule(tokens: ["foscam"], type: "CAMERA", kind: "Camera", label: "Foscam", conf: "HIGH CONF"),
        BrandRule(tokens: ["axis communications", "axis_com"], type: "CAMERA", kind: "Camera", label: "Axis", conf: "HIGH CONF"),
        BrandRule(tokens: ["vivotek"], type: "CAMERA", kind: "Camera", label: "Vivotek", conf: "HIGH CONF"),
        BrandRule(tokens: ["pelco"], type: "CAMERA", kind: "Recorder", label: "Pelco", conf: "HIGH CONF"),
        BrandRule(tokens: ["geovision"], type: "CAMERA", kind: "Camera", label: "GeoVision", conf: "HIGH CONF"),
        BrandRule(tokens: ["hanwha", "wisenet"], type: "CAMERA", kind: "Camera", label: "Hanwha", conf: "HIGH CONF"),
        BrandRule(tokens: ["avigilon"], type: "CAMERA", kind: "Camera", label: "Avigilon", conf: "HIGH CONF"),
        BrandRule(tokens: ["tiandy"], type: "CAMERA", kind: "Camera", label: "Tiandy", conf: "HIGH CONF"),
        BrandRule(tokens: ["mobotix"], type: "CAMERA", kind: "Camera", label: "Mobotix", conf: "HIGH CONF"),
        BrandRule(tokens: ["wyze"], type: "CAMERA", kind: "Camera", label: "Wyze", conf: "HIGH CONF"),
        BrandRule(tokens: ["tapo"], type: "CAMERA", kind: "Camera", label: "Tapo", conf: "HIGH CONF"),
        // Doorbells, home cameras and dashcams.
        BrandRule(tokens: ["ring"], type: "RING", kind: "Doorbell", label: "Ring", conf: "HIGH CONF"),
        BrandRule(tokens: ["nest"], type: "CAMERA", kind: "Camera", label: "Nest", conf: "HIGH CONF"),
        BrandRule(tokens: ["arlo"], type: "CAMERA", kind: "Camera", label: "Arlo", conf: "HIGH CONF"),
        BrandRule(tokens: ["blink"], type: "CAMERA", kind: "Camera", label: "Blink", conf: "HIGH CONF"),
        BrandRule(tokens: ["eufy"], type: "CAMERA", kind: "Camera", label: "Eufy", conf: "HIGH CONF"),
        BrandRule(tokens: ["vantrue"], type: "CAMERA", kind: "Dashcam", label: "Vantrue", conf: "HIGH CONF"),
        BrandRule(tokens: ["viofo"], type: "CAMERA", kind: "Dashcam", label: "Viofo", conf: "HIGH CONF"),
        BrandRule(tokens: ["blackvue"], type: "CAMERA", kind: "Dashcam", label: "BlackVue", conf: "HIGH CONF"),
        BrandRule(tokens: ["70mai"], type: "CAMERA", kind: "Dashcam", label: "70mai", conf: "HIGH CONF"),
        BrandRule(tokens: ["thinkware"], type: "CAMERA", kind: "Dashcam", label: "Thinkware", conf: "HIGH CONF"),
        BrandRule(tokens: ["nextbase"], type: "CAMERA", kind: "Dashcam", label: "Nextbase", conf: "HIGH CONF"),
        BrandRule(tokens: ["redtiger"], type: "CAMERA", kind: "Dashcam", label: "Redtiger", conf: "HIGH CONF"),
        BrandRule(tokens: ["lytx", "auxcamera"], type: "CAMERA", kind: "Dashcam", label: "Lytx", conf: "HIGH CONF"),
        // Wi-Fi attack tools, by the names their pages use.
        BrandRule(tokens: ["pineapple", "pwnagotchi", "deauther"], type: "HACKER", kind: "Device", label: "Wi-Fi Pineapple", conf: "HIGH CONF"),
        // Speakers the firmware calls listeners.
        BrandRule(tokens: ["sonos"], type: "LISTENER", kind: "Speaker", label: "Sonos", conf: "HIGH CONF"),
        BrandRule(tokens: ["homepod"], type: "LISTENER", kind: "Speaker", label: "HomePod", conf: "HIGH CONF"),
        BrandRule(tokens: ["alexa", "echo dot", "echo show", "echo studio", "echo pop"], type: "LISTENER", kind: "Speaker", label: "Echo", conf: "HIGH CONF"),
        // Set-top boxes that give themselves away only in their web login realm.
        BrandRule(tokens: ["rokudev", "roku"], type: "", kind: "TV", label: "Roku", conf: ""),
        // Generic words: real but weaker, so MED CONF.
        BrandRule(tokens: ["ipcam", "ipcamera", "ip camera", "ip-camera", "network camera", "net surveillance", "netsurveillance", "webcam", "cctv", "video server"], type: "CAMERA", kind: "Camera", label: "Camera", conf: "MED CONF"),
        BrandRule(tokens: ["nvr", "dvr", "xvr"], type: "CAMERA", kind: "Recorder", label: "Camera", conf: "MED CONF"),
    ]

    private static let kindRules: [(tokens: [String], kind: String)] = [
        (["router", "gateway", "internetgatewaydevice", "wanconnectiondevice", "wanipconnection", "access point", "wireless router", "tp-link", "tplink", "archer", "netgear", "nighthawk", "orbi", "asus", "zenwifi", "linksys", "d-link", "eero", "xfinity", "xfi", "comcast", "arris", "surfboard", "touchstone", "ubiquiti", "unifi", "udm", "mikrotik", "routeros", "gl.inet", "gl-sft", "zyxel", "sagemcom", "technicolor", "calix", "fritz", "speedport"], "Router"),
        (["printer", "ipp", "epson", "brother", "xerox", "lexmark", "deskjet", "officejet", "pixma", "canon", "kyocera", "ricoh"], "Printer"),
        (["tv", "television", "bravia", "googlecast", "chromecast", "roku", "fire tv", "firetv", "androidtv", "android tv", "webos", "vizio", "hisense", "apple tv", "airplay"], "TV"),
        (["sonos", "homepod", "alexa", "echo", "speaker", "bose", "jbl", "marshall", "denon", "heos"], "Speaker"),
        (["macbook", "imac", "windows", "workstation", "desktop", "laptop", "linux", "raspberry", "synology", "diskstation", "qnap", "ubuntu", "debian", "nas"], "Computer"),
        (["iphone", "ipad", "android", "pixel", "galaxy", "oneplus"], "Phone"),
        (["hue bridge", "philips hue", "smartthings", "thermostat", "ecobee", "roborock", "roomba", "vacuum", "smart plug", "bulb"], "Smart home"),
    ]

    // True when the text has the word `token` (case-insensitive). The token
    // must start a word and, unless it ends in '-', end one too.
    static func hasWord(_ text: String, _ token: String) -> Bool {
        let t = token.lowercased()
        if t.isEmpty { return false }
        var from = text.startIndex
        while from < text.endIndex, let r = text.range(of: t, options: [.caseInsensitive], range: from..<text.endIndex) {
            let before: Character? = r.lowerBound > text.startIndex ? text[text.index(before: r.lowerBound)] : nil
            let after: Character? = r.upperBound < text.endIndex ? text[r.upperBound] : nil
            let startOK = before == nil || !(before!.isLetter || before!.isNumber)
            let endOK: Bool
            if t.hasSuffix("-") {
                endOK = true
            } else {
                endOK = after == nil || !(after!.isLetter || after!.isNumber)
            }
            if startOK && endOK { return true }
            from = r.upperBound
        }
        return false
    }

    // The firmware's Wi-Fi rules on one name (src/detection.cpp processWiFiQ
    // through sqw_ios_classify_wifi): type, vendor, confidence and the device
    // page heading. nil when the name matches nothing.
    private static func engineWifiRule(_ name: String) -> (type: String, vendor: String, conf: String, title: String)? {
        guard let p = sqw_ios_classify_wifi(name, "") else { return nil }
        let json = String(cString: p)
        guard let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String, !type.isEmpty else { return nil }
        return (type, obj["vendor"] as? String ?? "", obj["conf"] as? String ?? "", obj["title"] as? String ?? "")
    }

    private static func kindFor(_ type: String) -> String {
        switch type {
        case "RING": return "Doorbell"
        case "LISTENER": return "Speaker"
        case "META": return "Glasses"
        case "FLOCK", "AXON", "CAMERA": return "Camera"
        default: return "Device"
        }
    }

    private static func servicesText(_ f: WifiHostFacts) -> String {
        let labels: [UInt16: String] = [
            80: "HTTP:80", 8000: "HTTP:8000", 8080: "HTTP:8080", 554: "RTSP:554", 8554: "RTSP:8554",
            37777: "Dahua:37777", 34567: "XMeye:34567", 631: "IPP:631", 8008: "Cast:8008",
            8009: "Cast:8009", 22: "SSH:22",
        ]
        var out: [String] = []
        if f.upnp != nil { out.append("UPnP") }
        for p in f.ports.sorted() {
            out.append(labels[p] ?? "TCP:\(p)")
        }
        return out.joined(separator: ";")
    }

    private static func isGenericUpnpName(_ s: String) -> Bool {
        let l = s.lowercased()
        let bad = ["upnp device", "internet gateway device", "wan device", "wan connection device", "unknown", "unnamed"]
        return bad.contains(where: { l == $0 })
    }

    private static func isGenericTitle(_ s: String) -> Bool {
        let l = s.lowercased()
        let bad = ["401", "authorization required", "unauthorized", "login", "log in", "sign in", "sign-in",
                   "authentication", "index of /", "directory listing", "error", "not found", "forbidden",
                   "redirecting", "document moved", "object moved", "welcome"]
        return bad.contains(where: { l.contains($0) })
    }

    private static func kindFromFacts(_ f: WifiHostFacts) -> String {
        // Open ports first: a printer port or the Cast ports say what the
        // device is even when it gives no name.
        if f.ports.contains(631) { return "Printer" }
        if f.ports.contains(8008) || f.ports.contains(8009) { return "TV" }
        let text = f.searchText
        for rule in kindRules {
            if rule.tokens.contains(where: { hasWord(text, $0) }) { return rule.kind }
        }
        return "Device"
    }

    static func classify(_ f: WifiHostFacts) -> WifiLanDevice {
        let text = f.searchText
        var name = ""
        var model = ""
        var type = ""
        var vendor = ""
        var conf = ""
        var heading = ""
        var reason = ""
        var kind = ""
        var evidence: [String] = []

        if let u = f.upnp {
            if !u.friendlyName.isEmpty && !isGenericUpnpName(u.friendlyName) { name = u.friendlyName }
            model = [u.modelName, u.modelNumber].filter { !$0.isEmpty }.joined(separator: " ")
            var up: [String] = []
            if !u.manufacturer.isEmpty { up.append(u.manufacturer) }
            if !model.isEmpty {
                up.append(model)
            } else if !deviceClass(u.deviceType).isEmpty {
                // The last part of "urn:schemas-upnp-org:device:InternetGatewayDevice:2"
                up.append(deviceClass(u.deviceType))
            }
            if !up.isEmpty { evidence.append("UPnP: " + up.joined(separator: " ")) }
        }
        if name.isEmpty {
            if !f.httpTitle.isEmpty && !isGenericTitle(f.httpTitle) {
                name = f.httpTitle
            } else if !model.isEmpty {
                name = model
            }
        }
        if name.isEmpty { name = f.ip }

        if !f.httpTitle.isEmpty { evidence.append("HTTP title: \(f.httpTitle)") }
        if !f.httpServer.isEmpty { evidence.append("HTTP server: \(f.httpServer)") }
        if !f.httpAuth.isEmpty { evidence.append("HTTP auth: \(f.httpAuth)") }
        if !f.rtspServer.isEmpty { evidence.append("RTSP server: \(f.rtspServer)") }
        if !f.rtspPublic.isEmpty { evidence.append("RTSP methods: \(f.rtspPublic)") }
        if !f.sshBanner.isEmpty { evidence.append("SSH: \(f.sshBanner)") }

        // 1. The firmware's own Wi-Fi rules on the names the device gave
        // (UPnP friendly name first, then the web title, then the model).
        let candidates: [String] = [f.upnp?.friendlyName ?? "", f.httpTitle, f.upnp?.modelName ?? ""]
        for candidate in candidates where !candidate.isEmpty {
            if let rule = engineWifiRule(candidate) {
                type = rule.type
                vendor = rule.vendor
                conf = rule.conf
                heading = rule.title
                reason = "The firmware's Wi-Fi rules matched \"\(candidate)\""
                    + (rule.title.isEmpty ? "" : " (device page \(rule.title))")
                break
            }
        }
        // 2. Camera, recorder, dashcam, doorbell and speaker brand words in
        // anything the device said about itself.
        if type.isEmpty {
            for rule in rules {
                if rule.tokens.contains(where: { hasWord(text, $0) }) {
                    type = rule.type
                    vendor = rule.label
                    conf = rule.conf
                    kind = rule.kind
                    reason = "Brand word \"\(rule.label)\" matched in what the device said about itself"
                    break
                }
            }
        }
        // 3. Open camera ports: RTSP, Dahua's 37777, XMeye / DVR 34567.
        if type.isEmpty && (f.ports.contains(554) || f.ports.contains(8554)) {
            type = "CAMERA"
            vendor = "Camera"
            conf = "MED CONF"
            kind = "Camera"
            evidence.append("RTSP port open")
            let rtsp = [UInt16(554), UInt16(8554)].filter { f.ports.contains($0) }.map { String($0) }.joined(separator: " and ")
            reason = "RTSP port \(rtsp) open"
        }
        if type.isEmpty && f.ports.contains(37777) {
            type = "CAMERA"
            vendor = "Dahua"
            conf = "MED CONF"
            kind = "Camera"
            evidence.append("Dahua TCP port 37777 open")
            reason = "Dahua camera port 37777 open"
        }
        if type.isEmpty && f.ports.contains(34567) {
            type = "CAMERA"
            vendor = "XMeye"
            conf = "MED CONF"
            kind = "Recorder"
            evidence.append("XMeye / DVR port 34567 open")
            reason = "XMeye / DVR port 34567 open"
        }
        if !type.isEmpty && kind.isEmpty { kind = kindFor(type) }
        if type.isEmpty && kind.isEmpty {
            kind = kindFromFacts(f)
            if kind == "Device" && f.gateway { kind = "Router" }
        }

        if f.ports.contains(8008) || f.ports.contains(8009) { evidence.append("Google Cast ports 8008/8009 open") }
        if f.ports.contains(631) { evidence.append("IPP printer port 631 open") }

        let ev = WifiLanScanner.clean(evidence.joined(separator: " · "), limit: 220)
        return WifiLanDevice(
            ip: f.ip,
            name: WifiLanScanner.clean(name, limit: 60),
            kind: kind.isEmpty ? "Device" : kind,
            type: type,
            vendor: vendor,
            conf: conf,
            heading: heading,
            reason: reason,
            model: WifiLanScanner.clean(model, limit: 60),
            services: servicesText(f),
            evidence: ev,
            firstSeen: Date(),
            lastSeen: Date()
        )
    }

    // "urn:schemas-upnp-org:device:InternetGatewayDevice:2" -> "InternetGatewayDevice"
    private static func deviceClass(_ deviceType: String) -> String {
        let parts = deviceType.split(separator: ":")
        guard parts.count >= 4, !parts[3].isEmpty else { return "" }
        let s = String(parts[3])
        return s == "device" ? "" : s
    }
}
