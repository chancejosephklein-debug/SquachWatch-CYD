import Foundation
import Combine

// Nearby Wi-Fi networks from public wardriving databases.
//
// iOS gives third-party apps no API to scan Wi-Fi (Apple TN3111). This is the
// workaround: look up the networks other people's wardriving runs recorded
// around the iPhone's GPS position. WiGLE is the largest database and asks
// for a free API name and token; THUGS(red) and OpenWardrive answer without a
// key. The data is a snapshot of past sightings, not a live radio scan, and
// the screen says so.

enum WifiSecurity: String, Equatable, Codable {
    case open = "OPEN"
    case wep = "WEP"
    case wpa = "WPA"
    case wpa2 = "WPA2"
    case wpa3 = "WPA3"
    case unknown = "UNKNOWN"

    var isOpen: Bool { self == .open }
    var isWeak: Bool { self == .open || self == .wep }

    // Handles WiGLE ("None", "WPA2", "WPA3"), THUGS ("open", "wpa2") and
    // OpenWardrive ("WPA2", "[WPA2-PSK-CCMP][ESS]") spellings.
    static func parse(_ raw: String) -> WifiSecurity {
        let s = raw.lowercased().replacingOccurrences(of: " ", with: "")
        if s.isEmpty || s == "none" || s == "open" || s == "[open]" || s == "n/a" { return .open }
        if s.contains("open") { return .open }
        if s.contains("wep") { return .wep }
        if s.contains("wpa3") || s.contains("sae") { return .wpa3 }
        if s.contains("wpa2") { return .wpa2 }
        if s.contains("wpa") { return .wpa }
        return .unknown
    }
}

// One network shown in the Signals tab. distance is in meters from the
// iPhone's current position; lastSeen is when a wardriver last recorded it.
struct NearbyNetwork: Identifiable, Equatable, Codable {
    let bssid: String
    let ssid: String
    let security: WifiSecurity
    let channel: Int
    let bestRssi: Int?
    let distance: Double
    let lastSeen: Date?
    let source: String

    var id: String { bssid }
    var displayName: String { ssid.isEmpty ? "(hidden name)" : ssid }
}

// One database row before the distance from the iPhone is worked out.
private struct WifiRecord {
    let bssid: String
    let ssid: String
    let security: WifiSecurity
    let channel: Int
    let rssi: Int?
    let lat: Double
    let lon: Double
    let lastSeen: Date?
    let source: String
}

// Saved shape of the last lookup that found networks. It lives in the app's
// settings, so the list is still there after a relaunch and one lookup feeds
// both the Watch tab card and the Signals panel without spending a second
// WiGLE query. A free WiGLE key allows only a limited number of queries a day.
private struct CachedWifiLookup: Codable {
    let savedAt: Date
    let radius: Double
    let totalCount: Int
    let openTotal: Int
    let weakTotal: Int
    let sourcesText: String
    let networks: [NearbyNetwork]
}

// Gathered on URLSession's background queues, read once on the main queue.
private final class WifiCollector {
    private let lock = NSLock()
    private var records: [WifiRecord] = []
    private var notes: [String] = []
    private var reachable = 0

    func add(_ list: [WifiRecord], note: String? = nil, reachable: Bool = true) {
        lock.lock()
        records.append(contentsOf: list)
        if let note = note, !notes.contains(note) { notes.append(note) }
        if reachable { self.reachable += 1 }
        lock.unlock()
    }

    func snapshot() -> (records: [WifiRecord], notes: [String], reachable: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (records, notes, reachable)
    }
}

final class WifiLookupManager: ObservableObject {
    static let maxShown = 25
    static let collapsedShown = 8

    @Published private(set) var networks: [NearbyNetwork] = []
    @Published private(set) var totalCount = 0
    @Published private(set) var openTotal = 0
    @Published private(set) var weakTotal = 0
    @Published private(set) var statusText = "Tap Look Up to search public databases near your location."
    @Published private(set) var errorText: String?
    @Published private(set) var sourcesText = ""
    @Published private(set) var isLoading = false
    @Published private(set) var hasSearched = false

    private static let cacheKey = "wifiCacheV1"

    init() {
        loadCache()
    }

    private var generation = 0
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        // Short, because one keyless database is down (HTTP 503) and should
        // not hold the list back when another database has an answer.
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    // Main thread only (SwiftUI button).
    func lookup(lat: Double, lon: Double, radius: Double, wigleName: String, wigleToken: String) {
        generation += 1
        let gen = generation
        isLoading = true
        errorText = nil
        sourcesText = ""
        networks = []
        totalCount = 0
        openTotal = 0
        weakTotal = 0
        hasSearched = true
        statusText = "Searching public databases..."

        let dLat = radius / 111_320.0
        let dLon = radius / (111_320.0 * max(0.2, cos(lat * .pi / 180.0)))
        let south = max(-90.0, lat - dLat)
        let north = min(90.0, lat + dLat)
        let west = max(-180.0, lon - dLon)
        let east = min(180.0, lon + dLon)

        let collector = WifiCollector()
        let group = DispatchGroup()

        group.enter()
        fetchTHUGS(south: south, north: north, west: west, east: east) { list, ok in
            collector.add(list, reachable: ok)
            group.leave()
        }

        group.enter()
        fetchOpenWardrive(south: south, north: north, west: west, east: east) { list, ok in
            collector.add(list, reachable: ok)
            group.leave()
        }

        let name = wigleName.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = wigleToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty && !token.isEmpty {
            group.enter()
            fetchWiGLE(south: south, north: north, west: west, east: east, name: name, token: token) { list, note in
                collector.add(list, note: note, reachable: note == nil || !list.isEmpty)
                group.leave()
            }
        }

        group.notify(queue: .main) { [weak self] in
            guard let self = self, self.generation == gen else { return }
            let result = collector.snapshot()
            var merged: [String: NearbyNetwork] = [:]
            for record in result.records {
                let key = record.bssid.uppercased()
                let net = NearbyNetwork(
                    bssid: key,
                    ssid: record.ssid,
                    security: record.security,
                    channel: record.channel,
                    bestRssi: record.rssi,
                    distance: WifiLookupManager.meters(lat, lon, record.lat, record.lon),
                    lastSeen: record.lastSeen,
                    source: record.source
                )
                if let old = merged[key] {
                    merged[key] = WifiLookupManager.prefer(old, net)
                } else {
                    merged[key] = net
                }
            }
            let sorted = merged.values
                .filter { $0.distance <= radius }
                .sorted { $0.distance < $1.distance }
            self.totalCount = sorted.count
            self.openTotal = sorted.filter { $0.security.isOpen }.count
            self.weakTotal = sorted.filter { $0.security.isWeak }.count
            self.networks = Array(sorted.prefix(WifiLookupManager.maxShown))
            self.isLoading = false
            var sources: [String] = []
            for net in sorted where !sources.contains(net.source) { sources.append(net.source) }
            self.sourcesText = sources.joined(separator: ", ")
            self.errorText = result.notes.isEmpty ? nil : result.notes.joined(separator: " ")
            let whereText = WifiLookupManager.radiusText(radius)
            if sorted.isEmpty {
                // A database error is the reason the list is empty, so say it
                // in the status line itself, not only under a list that is
                // not there. A lookup that failed somewhere (for example the
                // WiGLE daily limit) keeps the saved result: it is still the
                // last real answer, so pressing Again too often does not lose
                // it. Only a clean answer from a database that found nothing
                // drops the saved result.
                if result.reachable > 0 && result.notes.isEmpty {
                    self.clearCache()
                }
                if result.reachable == 0 {
                    self.statusText = "No database could be reached. Check the internet connection and try again."
                } else if !result.notes.isEmpty {
                    self.statusText = result.notes.joined(separator: " ")
                } else {
                    self.statusText = "No networks recorded within \(whereText) in the public databases."
                }
            } else {
                self.saveCache(radius: radius)
                if sorted.count > self.networks.count {
                    self.statusText = "\(sorted.count) networks within \(whereText) · nearest \(self.networks.count) shown"
                } else {
                    self.statusText = "\(sorted.count) \(sorted.count == 1 ? "network" : "networks") within \(whereText)"
                }
            }
        }
    }

    // MARK: Saved result

    // Put the last saved result back at launch, so the list and the summary
    // are there without a new database query.
    private func loadCache() {
        guard let data = UserDefaults.standard.data(forKey: WifiLookupManager.cacheKey),
              let cached = try? JSONDecoder().decode(CachedWifiLookup.self, from: data),
              !cached.networks.isEmpty else { return }
        networks = cached.networks
        totalCount = cached.totalCount
        openTotal = cached.openTotal
        weakTotal = cached.weakTotal
        sourcesText = cached.sourcesText
        hasSearched = true
        statusText = WifiLookupManager.savedStatus(cached)
    }

    private func saveCache(radius: Double) {
        let cached = CachedWifiLookup(
            savedAt: Date(),
            radius: radius,
            totalCount: totalCount,
            openTotal: openTotal,
            weakTotal: weakTotal,
            sourcesText: sourcesText,
            networks: networks
        )
        if let data = try? JSONEncoder().encode(cached) {
            UserDefaults.standard.set(data, forKey: WifiLookupManager.cacheKey)
        }
    }

    private func clearCache() {
        UserDefaults.standard.removeObject(forKey: WifiLookupManager.cacheKey)
    }

    private static func savedStatus(_ cached: CachedWifiLookup) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let when = formatter.string(from: cached.savedAt)
        let count = cached.totalCount
        return "Saved \(when) · \(count) \(count == 1 ? "network" : "networks") within \(WifiLookupManager.radiusText(cached.radius))"
    }

    // MARK: Sources

    // THUGS(red) Wardrive: public reads, no key. Its archive covers some
    // regions well (for example Denmark) and others not at all.
    private func fetchTHUGS(south: Double, north: Double, west: Double, east: Double, done: @escaping ([WifiRecord], Bool) -> Void) {
        let text = String(
            format: "https://wardrive.thugs.red/api/v1/networks?south=%.6f&north=%.6f&west=%.6f&east=%.6f&limit=100",
            south, north, west, east
        )
        guard let url = URL(string: text) else { done([], false); return }
        getJSON(url, basic: nil) { status, json in
            guard status == 200, let root = json as? [String: Any],
                  let rows = root["networks"] as? [[String: Any]] else {
                done([], false)
                return
            }
            var out: [WifiRecord] = []
            for row in rows {
                guard let lat = WifiLookupManager.number(row["best_lat"]),
                      let lon = WifiLookupManager.number(row["best_lon"]) else { continue }
                let bssid = WifiLookupManager.text(row["bssid"]).uppercased()
                guard !bssid.isEmpty else { continue }
                out.append(WifiRecord(
                    bssid: bssid,
                    ssid: WifiLookupManager.text(row["ssid"]),
                    security: WifiSecurity.parse(WifiLookupManager.text(row["encryption"])),
                    channel: Int(WifiLookupManager.number(row["channel"]) ?? 0),
                    rssi: WifiLookupManager.number(row["best_signal_dbm"]).map { Int($0) },
                    lat: lat,
                    lon: lon,
                    lastSeen: WifiLookupManager.date(WifiLookupManager.text(row["last_seen_at"])),
                    source: "THUGS(red)"
                ))
            }
            done(out, true)
        }
    }

    // OpenWardrive: public reads, no key. Its cache API was down (HTTP 503)
    // when this build was made, so a failed request is simply left out.
    private func fetchOpenWardrive(south: Double, north: Double, west: Double, east: Double, done: @escaping ([WifiRecord], Bool) -> Void) {
        let text = String(
            format: "https://cache.api.openwardrive.com/api/networks?bbox=%.6f,%.6f,%.6f,%.6f&limit=100",
            west, south, east, north
        )
        guard let url = URL(string: text) else { done([], false); return }
        getJSON(url, basic: nil) { status, json in
            guard status == 200, let root = json as? [String: Any],
                  let rows = root["networks"] as? [[String: Any]] else {
                done([], false)
                return
            }
            var out: [WifiRecord] = []
            for row in rows {
                guard let lat = WifiLookupManager.number(row["lat"]),
                      let lon = WifiLookupManager.number(row["lon"]) else { continue }
                let given = WifiLookupManager.text(row["bssid"])
                let bssid = (given.isEmpty ? WifiLookupManager.text(row["id"]) : given).uppercased()
                guard !bssid.isEmpty else { continue }
                out.append(WifiRecord(
                    bssid: bssid,
                    ssid: WifiLookupManager.text(row["ssid"]),
                    security: WifiSecurity.parse(WifiLookupManager.text(row["authMode"])),
                    channel: Int(WifiLookupManager.number(row["channel"]) ?? 0),
                    rssi: WifiLookupManager.number(row["bestRssi"]).map { Int($0) },
                    lat: lat,
                    lon: lon,
                    lastSeen: nil,
                    source: "OpenWardrive"
                ))
            }
            done(out, true)
        }
    }

    // WiGLE: the largest public wardriving database. Needs a free account's
    // API name and token (wigle.net/account), sent as HTTP Basic auth.
    private func fetchWiGLE(south: Double, north: Double, west: Double, east: Double, name: String, token: String, done: @escaping ([WifiRecord], String?) -> Void) {
        let text = String(
            format: "https://api.wigle.net/api/v2/network/search?latrange1=%.6f&latrange2=%.6f&longrange1=%.6f&longrange2=%.6f&resultsPerPage=100",
            south, north, west, east
        )
        guard let url = URL(string: text), let auth = "\(name):\(token)".data(using: .utf8)?.base64EncodedString() else {
            done([], "WiGLE key could not be read.")
            return
        }
        getJSON(url, basic: auth) { status, json in
            if status == 401 || status == 403 {
                done([], "WiGLE did not accept the API name or token.")
                return
            }
            if status == 429 {
                // WiGLE answers a spent free quota with HTTP 429 and the
                // message "too many queries today". WiGLE's FAQ says the
                // daily limit resets at 00:00 US/Pacific time.
                let message = WifiLookupManager.text((json as? [String: Any])?["message"]).lowercased()
                if message.contains("today") || message.contains("daily") || message.contains("quota") {
                    done([], "WiGLE daily query limit reached. WiGLE allows a limited number of queries a day, reset at midnight Pacific time. Try again later.")
                } else {
                    done([], "WiGLE is busy (HTTP 429). Try again in a minute.")
                }
                return
            }
            if status == 0 {
                done([], "WiGLE could not be reached.")
                return
            }
            guard status == 200, let root = json as? [String: Any] else {
                done([], "WiGLE did not answer (HTTP \(status)).")
                return
            }
            if let ok = root["success"] as? Bool, !ok {
                let message = WifiLookupManager.text(root["message"])
                done([], message.isEmpty ? "WiGLE refused the search." : "WiGLE: \(message)")
                return
            }
            let rows = (root["results"] as? [[String: Any]]) ?? []
            var out: [WifiRecord] = []
            for row in rows {
                guard let lat = WifiLookupManager.number(row["trilat"]) ?? WifiLookupManager.number(row["bestlat"]),
                      let lon = WifiLookupManager.number(row["trilong"]) ?? WifiLookupManager.number(row["bestlon"]),
                      !(lat == 0 && lon == 0) else { continue }
                let bssid = WifiLookupManager.text(row["netid"]).uppercased()
                guard !bssid.isEmpty else { continue }
                let seen = WifiLookupManager.date(WifiLookupManager.text(row["lastupdt"]))
                    ?? WifiLookupManager.date(WifiLookupManager.text(row["lasttime"]))
                out.append(WifiRecord(
                    bssid: bssid,
                    ssid: WifiLookupManager.text(row["ssid"]),
                    security: WifiSecurity.parse(WifiLookupManager.text(row["encryption"])),
                    channel: Int(WifiLookupManager.number(row["channel"]) ?? 0),
                    rssi: WifiLookupManager.number(row["bestlevel"]).map { Int($0) },
                    lat: lat,
                    lon: lon,
                    lastSeen: seen,
                    source: "WiGLE"
                ))
            }
            done(out, nil)
        }
    }

    private func getJSON(_ url: URL, basic: String?, done: @escaping (Int, Any?) -> Void) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Squatcher/1.57 (iOS; Wi-Fi database lookup)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let basic = basic {
            request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        }
        session.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard error == nil, let data = data, !data.isEmpty else {
                done(status, nil)
                return
            }
            let json = try? JSONSerialization.jsonObject(with: data)
            done(status, json)
        }.resume()
    }

    // MARK: Helpers

    // The same access point can be in more than one database. Keep the record
    // with the most useful fields, preferring WiGLE when both are complete.
    private static func prefer(_ a: NearbyNetwork, _ b: NearbyNetwork) -> NearbyNetwork {
        func rank(_ net: NearbyNetwork) -> Int {
            var score = 0
            if net.source == "WiGLE" { score += 4 }
            if !net.ssid.isEmpty { score += 2 }
            if net.security != .unknown { score += 1 }
            if net.channel > 0 { score += 1 }
            if net.lastSeen != nil { score += 1 }
            return score
        }
        return rank(b) > rank(a) ? b : a
    }

    static func meters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let earth = 6_371_000.0
        let p1 = lat1 * .pi / 180.0
        let p2 = lat2 * .pi / 180.0
        let dp = (lat2 - lat1) * .pi / 180.0
        let dl = (lon2 - lon1) * .pi / 180.0
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * earth * atan2(sqrt(a), sqrt(max(0, 1 - a)))
    }

    static func radiusText(_ radius: Double) -> String {
        if radius >= 1000 { return String(format: "%.0f km", radius / 1000) }
        return "\(Int(radius)) m"
    }

    static func distanceText(_ meters: Double) -> String {
        if meters < 15 { return "< 15 m" }
        if meters < 1000 { return "\(Int((meters / 5).rounded() * 5)) m" }
        return String(format: "%.1f km", meters / 1000)
    }

    // "Aug 2025" for the last time a wardriver recorded the network.
    static func seenText(_ date: Date?) -> String {
        guard let date = date else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM yyyy"
        return formatter.string(from: date)
    }

    private static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static func text(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    private static func date(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != "null" else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: text) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: text) { return d }
        let formats = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyyMMddHHmmss", "yyyyMMdd"]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let d = formatter.date(from: text) { return d }
        }
        return nil
    }
}
