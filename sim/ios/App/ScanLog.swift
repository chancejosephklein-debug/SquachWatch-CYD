import Foundation
import Combine

// One device row of a scan session file (Documents/SquachWatch-Logs/Scans).
// Column order comes from sqw_ios_scan_note() in ios_engine.cpp:
// first_seen,last_seen,seconds,adverts,best_rssi,last_rssi,category,type,
// vendor,conf,heading,name,id,hint,kind,connectable,tx,mfg_id,mfg_name,
// mfg_data,services,service_data,payloads,payload_count,lat,lon,acc,
// last_lat,last_lon,last_acc.
struct ScanDevice: Identifiable, Equatable {
    let line: Int            // 1-based line number of the row in the file
    let firstRaw: String
    let lastRaw: String
    let firstSeen: Date?
    let lastSeen: Date?
    let seconds: Int
    let adverts: Int
    let bestRssi: Int
    let lastRssi: Int
    let category: String     // group label: FLOCK, AXON, Phones, Audio, TV, ...
    let type: String         // firmware match code, "" for an unmatched device
    let vendor: String
    let conf: String
    let heading: String      // firmware device page heading (FLOCK POWER, ...)
    let name: String
    let address: String      // app pseudonym (iOS hides the real Bluetooth address)
    let hint: String         // raw-scan shape hint: "(iPhone?)", "(Samsung?)", ...
    let kind: String         // raw-scan kind: PHONES, AUDIO, TVS, ...
    let connectable: Bool
    let tx: String           // TX power in dBm, "" when the advert gave none
    let mfgId: String        // "0x004C", ""
    let mfgName: String      // "Apple", ""
    let mfgData: String
    let services: String     // "0x180F;..." or ""
    let serviceData: String  // "0xFE9F=0102..." or ""
    let payloads: [String]   // up to 4 distinct AD payloads as hex
    let payloadCount: Int
    let lat: String
    let lon: String
    let acc: String
    let lastLat: String
    let lastLon: String
    let lastAcc: String
    let raw: String

    var id: Int { line }
    // True when the firmware's signature tables matched the advert (FLOCK, AXON...).
    var isMatch: Bool { !type.isEmpty }

    // What the row is called: name, else the firmware heading, else the shape hint.
    var displayName: String {
        if !name.isEmpty { return name }
        if !heading.isEmpty { return heading }
        if !hint.isEmpty { return "Unnamed \(hint)" }
        return "Unnamed device"
    }

    // One line: what it is, how often it was heard, and its best signal.
    var detailLine: String {
        var parts: [String] = []
        if isMatch {
            if !heading.isEmpty { parts.append(heading) }
            if !vendor.isEmpty { parts.append(vendor) }
        } else {
            if !kind.isEmpty { parts.append(kind) }
            if !hint.isEmpty && hint != "(unnamed)" { parts.append(hint) }
        }
        parts.append("\(adverts) \(adverts == 1 ? "advert" : "adverts")")
        parts.append("best \(bestRssi) dBm")
        return parts.joined(separator: " · ")
    }

    var hasFirstFix: Bool { !lat.isEmpty && !lon.isEmpty }
    var hasLastFix: Bool { !lastLat.isEmpty && !lastLon.isEmpty }
    var servicesList: [String] {
        services.isEmpty ? [] : services.split(separator: ";").map(String.init)
    }
    var serviceDataList: [String] {
        serviceData.isEmpty ? [] : serviceData.split(separator: ";").map(String.init)
    }
    var mfgLine: String {
        if mfgId.isEmpty && mfgData.isEmpty { return "None" }
        let parts = [mfgId, mfgName].filter { !$0.isEmpty }
        return parts.isEmpty ? "None" : parts.joined(separator: " · ")
    }
}

// One device the Wi-Fi scan found on the network the phone was joined to,
// read from the wifi_* table at the end of a scan session file.
struct ScanWifiDevice: Identifiable, Equatable {
    let address: String
    let name: String
    let kind: String
    let type: String
    let vendor: String
    let conf: String
    let heading: String
    let model: String
    let services: String
    let evidence: String
    let firstSeen: Date?
    let lastSeen: Date?

    var id: String { address }
    var flagged: Bool { !type.isEmpty }
    var displayName: String { name.isEmpty ? address : name }

    // Why the row is flagged, rebuilt from the scan file columns (the live row
    // carries the exact rule that matched). Camera port matches have no
    // firmware device page, so they are named from the evidence they leave.
    var whyFlagged: String {
        guard flagged else { return "" }
        let ev = evidence.lowercased()
        var parts: [String] = []
        if !heading.isEmpty {
            parts.append("The firmware's Wi-Fi rules matched this device (device page \(heading))")
        } else if ev.contains("rtsp port open") {
            parts.append("RTSP port open")
        } else if ev.contains("37777") {
            parts.append("Dahua camera port 37777 open")
        } else if ev.contains("34567") {
            parts.append("XMeye / DVR port 34567 open")
        } else if !vendor.isEmpty && vendor != type {
            parts.append("Brand word \"\(vendor)\" matched in what the device said about itself")
        } else {
            parts.append("Flagged as \(type)")
        }
        if !conf.isEmpty { parts.append(conf) }
        if !evidence.isEmpty && parts.first != evidence { parts.append(evidence) }
        return parts.joined(separator: " · ")
    }
    var serviceList: [String] {
        services.isEmpty ? [] : services.split(separator: ";").map(String.init)
    }

    // "FLOCK Flock-Cam · RTSP:554 · HTTP:80" or "Router · HTTP:80 · UPnP".
    var summaryLine: String {
        var parts: [String] = []
        if !type.isEmpty {
            parts.append(vendor.isEmpty || vendor == type ? type : "\(type) \(vendor)")
        } else if !kind.isEmpty {
            parts.append(kind)
        }
        parts.append(contentsOf: serviceList)
        return parts.joined(separator: " · ")
    }
}

// One scan session: a header (start, end, counts), the Bluetooth devices it
// heard and the Wi-Fi devices found on the joined network.
// Read from one scan-*.csv file in Documents/SquachWatch-Logs/Scans.
struct ScanSession: Identifiable, Equatable {
    let url: URL
    let name: String
    let header: [String: String]
    let devices: [ScanDevice]
    let wifi: [ScanWifiDevice]
    let live: Bool          // this is the session the scanner is writing now
    let modified: Date

    var id: String { name }
    var started: Date? { ScanLogStore.parseISO(header["started"] ?? "") }
    var ended: Date? { ScanLogStore.parseISO(header["ended"] ?? "") }
    var updated: Date? { ScanLogStore.parseISO(header["updated"] ?? "") }
    var endReason: String { header["end_reason"] ?? "" }
    // No end line and not the live session: the app closed during the scan.
    var isInterrupted: Bool { !live && ended == nil }
    var adverts: Int {
        Int(header["adverts"] ?? "") ?? devices.reduce(0) { $0 + $1.adverts }
    }
    var matchedCount: Int { devices.filter { $0.isMatch }.count }
    var wifiCount: Int { wifi.count }
    var wifiFlaggedCount: Int { wifi.filter { $0.flagged }.count }

    var durationSeconds: Int {
        guard let started = started else { return 0 }
        if let ended = ended { return max(0, Int(ended.timeIntervalSince(started))) }
        if live { return max(0, Int(Date().timeIntervalSince(started))) }
        if let updated = updated { return max(0, Int(updated.timeIntervalSince(started))) }
        return devices.map { $0.seconds }.max() ?? 0
    }

    // "Today · 2:10:05 PM" or "Dec 23, 2026 · 2:10:05 PM" in local time.
    var titleText: String {
        guard let started = started else { return "Scan" }
        return ScanLogStore.sessionTitle(started)
    }

    // Short state word for the card and the session header. An ended file is
    // never called live, even if the scanner is still reporting a path.
    var stateText: String {
        if ended == nil && live { return "Scanning now" }
        if ended == nil { return "Interrupted" }
        switch endReason {
        case "paused": return "Paused by you"
        case "background": return "App went to background"
        case "bluetooth_off": return "Bluetooth turned off"
        case "permission": return "Bluetooth permission off"
        case "bluetooth_reset": return "Bluetooth restarted"
        case "stopped": return "Stopped"
        default: return "Ended"
        }
    }

    var endReasonText: String {
        if ended == nil && live { return "Scanning now. This file updates while the scan runs." }
        if ended == nil { return "Interrupted: the app closed before the scan stopped." }
        switch endReason {
        case "paused": return "Ended: paused by you."
        case "background": return "Ended: the app went to the background."
        case "bluetooth_off": return "Ended: Bluetooth turned off."
        case "permission": return "Ended: Bluetooth permission is off."
        case "bluetooth_reset": return "Ended: Bluetooth restarted."
        case "stopped": return "Ended: the scan stopped."
        default: return "Ended."
        }
    }

    // What the scan heard, grouped by label, most seen first.
    var categoryCounts: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for device in devices {
            let key = device.category.isEmpty ? "Other" : device.category
            counts[key, default: 0] += 1
        }
        return counts
            .map { (name: $0.key, count: $0.value) }
            .sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                return a.name < b.name
            }
    }
}

// Lists the scan session files in Documents/SquachWatch-Logs/Scans, newest
// first. Checks the folder every two seconds and parses a file again only when
// it changed (a live session is rewritten about every 3 s while adverts
// arrive). The session the scanner is writing now is marked live through
// sqw_ios_scan_file().
final class ScanLogStore: ObservableObject {
    @Published private(set) var sessions: [ScanSession] = []
    // Path of the scan file being written now ("" when no scan is active).
    private(set) var activePath: String = ""

    private let folder: URL
    private var parsed: [String: (signature: String, session: ScanSession)] = [:]
    private var timer: Timer?

    private static let isoParser: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let sessionClockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm:ss a"
        return formatter
    }()

    private static let sessionDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    init() {
        let fm = FileManager.default
        let documents = (try? fm.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        folder = documents.appendingPathComponent("SquachWatch-Logs/Scans", isDirectory: true)
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }

    deinit {
        timer?.invalidate()
    }

    static func parseISO(_ text: String) -> Date? {
        text.isEmpty ? nil : isoParser.date(from: text)
    }

    // "Today · 2:10:05 PM", "Yesterday · ..." or "Dec 23, 2026 · ...".
    static func sessionTitle(_ date: Date) -> String {
        let clock = sessionClockFormatter.string(from: date)
        if Calendar.current.isDateInToday(date) { return "Today · \(clock)" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday · \(clock)" }
        return "\(sessionDayFormatter.string(from: date)) · \(clock)"
    }

    // "45 s", "32 min", "1 h 12 min".
    static func durationText(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s < 60 { return "\(s) s" }
        let m = s / 60
        let r = s % 60
        if m < 60 { return r == 0 ? "\(m) min" : "\(m) min \(r) s" }
        let h = m / 60
        let rm = m % 60
        return rm == 0 ? "\(h) h" : "\(h) h \(rm) min"
    }

    func refresh() {
        let active: String
        if let path = sqw_ios_scan_file() {
            active = String(cString: path)
        } else {
            active = ""
        }
        if active != activePath { activePath = active }
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        var found: [(name: String, url: URL, modified: Date, size: Int)] = []
        for name in names where name.hasPrefix("scan-") && name.hasSuffix(".csv") {
            let url = folder.appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let modified = attrs[.modificationDate] as? Date,
                  let size = (attrs[.size] as? NSNumber)?.intValue else { continue }
            found.append((name, url, modified, size))
        }
        var list: [ScanSession] = []
        for item in found {
            let isLive = !active.isEmpty && item.url.path == active
            let signature = "\(item.name)|\(item.modified.timeIntervalSince1970)|\(item.size)|\(isLive)"
            let session: ScanSession
            if let hit = parsed[item.name], hit.signature == signature {
                session = hit.session
            } else {
                let text = (try? String(contentsOf: item.url, encoding: .utf8)) ?? ""
                session = ScanLogStore.parse(
                    text,
                    url: item.url,
                    name: item.name,
                    live: isLive,
                    modified: item.modified
                )
                parsed[item.name] = (signature, session)
            }
            list.append(session)
        }
        let alive = Set(found.map { $0.name })
        parsed = parsed.filter { alive.contains($0.key) }
        // Newest session first; the start time is in the header, the name is
        // the fallback when a file has no header.
        list.sort { a, b in
            let da = a.started ?? a.modified
            let db = b.started ?? b.modified
            if da != db { return da > db }
            return a.name > b.name
        }
        if sessions != list { sessions = list }
    }

    static func parse(_ text: String, url: URL, name: String, live: Bool, modified: Date) -> ScanSession {
        var header: [String: String] = [:]
        var devices: [ScanDevice] = []
        var wifi: [ScanWifiDevice] = []
        var sawColumns = false
        var inWifi = false
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        for (offset, rawLine) in lines.enumerated() {
            let line = String(rawLine)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
                if let comma = body.firstIndex(of: ",") {
                    let key = String(body[..<comma]).trimmingCharacters(in: .whitespaces)
                    let value = String(body[body.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
                    header[key] = value
                }
                continue
            }
            // The Wi-Fi table follows the Bluetooth rows under its own column
            // header; older files have none.
            if line.hasPrefix("wifi_address,") {
                inWifi = true
                continue
            }
            if inWifi {
                let fields = line
                    .split(separator: ",", omittingEmptySubsequences: false)
                    .map(String.init)
                guard fields.count >= 12 else { continue }
                wifi.append(ScanWifiDevice(
                    address: fields[0],
                    name: fields[1],
                    kind: fields[2],
                    type: fields[3],
                    vendor: fields[4],
                    conf: fields[5],
                    heading: fields[6],
                    model: fields[7],
                    services: fields[8],
                    evidence: fields[9],
                    firstSeen: parseISO(fields[10]),
                    lastSeen: parseISO(fields[11])
                ))
                continue
            }
            if !sawColumns {
                sawColumns = true      // the column header line
                continue
            }
            let fields = line
                .split(separator: ",", omittingEmptySubsequences: false)
                .map(String.init)
            guard fields.count >= 24 else { continue }
            func col(_ index: Int) -> String { index < fields.count ? fields[index] : "" }
            let firstRaw = col(0)
            let lastRaw = col(1)
            let payloadText = col(22)
            devices.append(ScanDevice(
                line: offset + 1,
                firstRaw: firstRaw,
                lastRaw: lastRaw,
                firstSeen: parseISO(firstRaw),
                lastSeen: parseISO(lastRaw),
                seconds: Int(col(2)) ?? 0,
                adverts: Int(col(3)) ?? 0,
                bestRssi: Int(col(4)) ?? 0,
                lastRssi: Int(col(5)) ?? 0,
                category: col(6),
                type: col(7),
                vendor: col(8),
                conf: col(9),
                heading: col(10),
                name: col(11),
                address: col(12),
                hint: col(13),
                kind: col(14),
                connectable: col(15) == "true",
                tx: col(16),
                mfgId: col(17),
                mfgName: col(18),
                mfgData: col(19),
                services: col(20),
                serviceData: col(21),
                payloads: payloadText.isEmpty ? [] : payloadText.split(separator: ";").map(String.init),
                payloadCount: Int(col(23)) ?? 0,
                lat: col(24),
                lon: col(25),
                acc: col(26),
                lastLat: col(27),
                lastLon: col(28),
                lastAcc: col(29),
                raw: line
            ))
        }
        return ScanSession(
            url: url,
            name: name,
            header: header,
            devices: devices,
            wifi: wifi,
            live: live && header["ended"] == nil,
            modified: modified
        )
    }
}
