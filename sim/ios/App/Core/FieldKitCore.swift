import Foundation

// v20 "Field Kit": pure helpers shared by the app and the Core tests. Nothing
// here imports UIKit or SwiftUI, so the same code runs on the build runner.
// Each helper only formats or compares data that was really observed; none of
// it invents certainty.

// MARK: - Evidence tier

// One plain word for how strong a classification is. The tier is derived from
// the firmware grade and never claims a verified identity.
enum EvidenceTier: String, CaseIterable {
    case strongMatch, possibleMatch, unusual, none

    var label: String {
        switch self {
        case .strongMatch: return "Strong match"
        case .possibleMatch: return "Possible match"
        case .unusual: return "Unusual advert"
        case .none: return "No signature match"
        }
    }

    var detail: String {
        switch self {
        case .strongMatch: return "High-confidence firmware signature match. Still not a verified identity."
        case .possibleMatch: return "Medium-confidence firmware match. Treat it as a lead, not a fact."
        case .unusual: return "Low-confidence match on a weak field. Check the evidence before you act."
        case .none: return "The firmware signature tables did not match this advert. It is an observation, not a match."
        }
    }

    static func tier(level: ConfidenceLevel, isMatch: Bool) -> EvidenceTier {
        guard isMatch else { return .none }
        switch level {
        case .strong: return .strongMatch
        case .partial: return .possibleMatch
        case .weak, .unknown: return .unusual
        }
    }
}

// MARK: - Alert policy

// Quiet hours and the repeat window. Quiet hours stop sound, vibration and
// banners, but alerts still go into the history list. The repeat window limits
// how often detection and siren alerts fire for the same type.
struct AlertPolicy: Equatable {
    var quietEnabled = false
    var quietStartHour = 22
    var quietEndHour = 7
    var repeatMinutes = 5

    static let repeatChoices = [0, 2, 5, 10, 30]
    static let hourChoices = Array(0..<24)

    // True when `hour` is inside the quiet range. A range that wraps past
    // midnight (22 to 7) is supported. Equal start and end means no quiet time.
    static func inQuiet(hour: Int, start: Int, end: Int) -> Bool {
        let s = ((start % 24) + 24) % 24
        let e = ((end % 24) + 24) % 24
        let h = ((hour % 24) + 24) % 24
        if s == e { return false }
        if s < e { return h >= s && h < e }
        return h >= s || h < e
    }

    func isQuiet(now: Date, calendar: Calendar = .current) -> Bool {
        guard quietEnabled else { return false }
        return AlertPolicy.inQuiet(
            hour: calendar.component(.hour, from: now),
            start: quietStartHour,
            end: quietEndHour
        )
    }

    // True when enough time has passed since the last alert of the same kind.
    // A window of 0 minutes turns the repeat limit off.
    static func allowsRepeat(last: Date?, now: Date, minutes: Int) -> Bool {
        guard minutes > 0, let last = last else { return true }
        return now.timeIntervalSince(last) >= Double(minutes) * 60
    }

    static func hourTitle(_ hour: Int) -> String {
        let h = ((hour % 24) + 24) % 24
        if h == 0 { return "12 AM" }
        if h < 12 { return "\(h) AM" }
        if h == 12 { return "12 PM" }
        return "\(h - 12) PM"
    }

    static func repeatTitle(_ minutes: Int) -> String {
        minutes <= 0 ? "Every alert" : "Once per \(minutes) min"
    }
}

// The user's own label on an alert: was it real, not real, or are you unsure?
enum FeedbackLabel: String, CaseIterable, Codable {
    case real, notReal, unsure

    var title: String {
        switch self {
        case .real: return "Real"
        case .notReal: return "Not real"
        case .unsure: return "Unsure"
        }
    }
}

// The user's own counts, per alert kind. These are the only accuracy numbers
// the app shows, and they come from the user's labels, not from a model.
struct FeedbackStats: Equatable {
    private(set) var counts: [String: [FeedbackLabel: Int]] = [:]

    mutating func add(kind: String, label: FeedbackLabel) {
        let key = kind.isEmpty ? "alert" : kind
        counts[key, default: [:]][label, default: 0] += 1
    }

    var total: Int {
        counts.values.reduce(0) { $0 + $1.values.reduce(0, +) }
    }

    func tally(kind: String) -> (real: Int, notReal: Int, unsure: Int) {
        let row = counts[kind] ?? [:]
        return (row[.real] ?? 0, row[.notReal] ?? 0, row[.unsure] ?? 0)
    }

    func line(for kind: String) -> String? {
        let t = tally(kind: kind)
        guard t.real + t.notReal + t.unsure > 0 else { return nil }
        var parts: [String] = []
        if t.real > 0 { parts.append("\(t.real) real") }
        if t.notReal > 0 { parts.append("\(t.notReal) not real") }
        if t.unsure > 0 { parts.append("\(t.unsure) unsure") }
        var line = "\(kind.capitalized): " + parts.joined(separator: ", ")
        let judged = t.real + t.notReal
        if judged > 0 {
            let pct = Int((Double(t.real) / Double(judged) * 100).rounded())
            line += " · \(pct)% of judged alerts were real"
        }
        return line
    }

    var lines: [String] {
        counts.keys.sorted().compactMap { line(for: $0) }
    }
}

// MARK: - Coverage

// What the app actually ran this session. The numbers are approximate
// (sampled every few seconds) and only describe this iPhone.
struct CoverageSnapshot: Equatable {
    var started: Date?
    var sessionSeconds: Double = 0
    var bleSeconds: Double = 0
    var bleGaps: Int = 0
    var wifiSweeps: Int = 0
    var sirenSeconds: Double = 0
    var adverts: Int = 0
}

enum CoverageReport {
    static func duration(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        if s < 60 { return "\(s) s" }
        let minutes = s / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    static func lines(_ c: CoverageSnapshot) -> [String] {
        var out: [String] = []
        out.append("Session: \(duration(c.sessionSeconds))")
        var ble = "Bluetooth on for \(duration(c.bleSeconds)) of \(duration(c.sessionSeconds))"
        if c.bleGaps > 0 {
            ble += " · \(c.bleGaps) pause\(c.bleGaps == 1 ? "" : "s")"
        }
        out.append(ble)
        out.append("Wi-Fi sweeps completed: \(c.wifiSweeps)")
        out.append("Microphone listened for \(duration(c.sirenSeconds))")
        out.append("Not checked: nothing while the app was in the background; Wi-Fi only on the joined network; no direction for sound or Bluetooth.")
        return out
    }
}

// MARK: - Follow-me check

// One stored Bluetooth sighting used by the follow-me check. The same advert
// shape (fingerprint) under different app addresses and at different places is
// a clue, never proof of one physical device.
struct FollowMeSighting: Equatable {
    var fingerprint: String
    var deviceKey: String
    var name: String
    var type: String
    var lat: Double?
    var lon: Double?
    var firstSeen: Date
    var lastSeen: Date
}

struct FollowMeGroup: Equatable, Identifiable {
    var fingerprint: String
    var label: String
    var type: String
    var addresses: Int
    var places: Int
    var spanMeters: Double
    var firstSeen: Date
    var lastSeen: Date
    var reasons: [String]

    var id: String { fingerprint }
}

enum FollowMeAnalyzer {
    static let clusterMeters = 250.0
    static let minPlaces = 2
    static let minSpanMeters = 600.0

    static func analyze(_ sightings: [FollowMeSighting]) -> [FollowMeGroup] {
        var buckets: [String: [FollowMeSighting]] = [:]
        for s in sightings where !s.fingerprint.isEmpty {
            buckets[s.fingerprint, default: []].append(s)
        }
        var out: [FollowMeGroup] = []
        for (fp, list) in buckets {
            let located = list.filter { s in
                guard let la = s.lat, let lo = s.lon else { return false }
                return la.isFinite && lo.isFinite && abs(la) <= 90 && abs(lo) <= 180 && !(la == 0 && lo == 0)
            }
            guard !located.isEmpty else { continue }
            // Greedy place clusters: a fix within clusterMeters of a cluster
            // centre joins that place; anything else starts a new place.
            var centers: [(lat: Double, lon: Double, count: Int)] = []
            for s in located {
                guard let la = s.lat, let lo = s.lon else { continue }
                if let idx = centers.firstIndex(where: { c in
                    CorrelationEngine.distanceMeters(lat1: c.lat, lon1: c.lon, lat2: la, lon2: lo) <= clusterMeters
                }) {
                    let c = centers[idx]
                    let n = Double(c.count)
                    centers[idx] = (
                        lat: (c.lat * n + la) / (n + 1),
                        lon: (c.lon * n + lo) / (n + 1),
                        count: c.count + 1
                    )
                } else {
                    centers.append((lat: la, lon: lo, count: 1))
                }
            }
            guard centers.count >= minPlaces else { continue }
            var span = 0.0
            if centers.count >= 2 {
                for i in 0..<centers.count {
                    for j in (i + 1)..<centers.count {
                        let d = CorrelationEngine.distanceMeters(
                            lat1: centers[i].lat, lon1: centers[i].lon,
                            lat2: centers[j].lat, lon2: centers[j].lon
                        )
                        if d > span { span = d }
                    }
                }
            }
            guard span >= minSpanMeters else { continue }
            let addresses = Set(located.map { $0.deviceKey }).filter { !$0.isEmpty }.count
            let name = located.reversed().first(where: { !$0.name.isEmpty })?.name ?? ""
            let type = located.reversed().first(where: { !$0.type.isEmpty })?.type ?? ""
            let label = !name.isEmpty ? name : (!type.isEmpty ? type : "Device " + String(fp.suffix(6)))
            let first = located.map { $0.firstSeen }.min() ?? Date(timeIntervalSince1970: 0)
            let last = located.map { $0.lastSeen }.max() ?? first
            var reasons: [String] = []
            reasons.append("The same advert shape was heard in \(centers.count) separate places, up to \(Int(span.rounded())) m apart.")
            if addresses > 1 {
                reasons.append("\(addresses) different app device addresses carried this advert shape. iOS can rotate addresses, so this is a clue, not proof.")
            } else {
                reasons.append("One app device address carried this advert shape.")
            }
            reasons.append("This does not prove the same physical device followed you. Similar devices can share an advert shape.")
            out.append(FollowMeGroup(
                fingerprint: fp,
                label: label,
                type: type,
                addresses: addresses,
                places: centers.count,
                spanMeters: span,
                firstSeen: first,
                lastSeen: last,
                reasons: reasons
            ))
        }
        return out.sorted { a, b in
            a.places != b.places ? a.places > b.places : a.spanMeters > b.spanMeters
        }
    }
}

// MARK: - Places

struct PlacePoint: Equatable {
    var id: String
    var name: String
    var lat: Double
    var lon: Double
}

enum PlaceMatch {
    // The nearest saved place within maxMeters of a position, if any.
    static func nearest(lat: Double, lon: Double, places: [PlacePoint], maxMeters: Double = 300) -> (name: String, meters: Double)? {
        var best: (name: String, meters: Double)?
        for p in places {
            let d = CorrelationEngine.distanceMeters(lat1: lat, lon1: lon, lat2: p.lat, lon2: p.lon)
            if d <= maxMeters, best == nil || d < (best?.meters ?? Double.greatestFiniteMagnitude) {
                best = (p.name, d)
            }
        }
        return best
    }
}

// MARK: - Freshness

enum Freshness {
    static func ageText(since: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(since)))
        if s < 5 { return "just now" }
        if s < 60 { return "\(s) s ago" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return "\(s / 86400) d ago"
    }

    static func isStale(since: Date, now: Date = Date(), after: Double) -> Bool {
        now.timeIntervalSince(since) > after
    }
}

// MARK: - WAV writer

// 16-bit mono PCM WAV data from floating point samples (-1...1). Used for the
// optional siren clip saved with a siren event.
enum WavWriter {
    static func pcm16Mono(samples: [Float], sampleRate: Double) -> Data {
        let rate = UInt32(max(8000, min(96000, sampleRate)))
        let dataBytes = samples.count * 2
        var out = Data(capacity: 44 + dataBytes)
        func le32(_ v: UInt32) { out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF)); out.append(UInt8((v >> 16) & 0xFF)); out.append(UInt8((v >> 24) & 0xFF)) }
        func le16(_ v: UInt16) { out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF)) }
        out.append(contentsOf: Array("RIFF".utf8))
        le32(UInt32(36 + dataBytes))
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8))
        le32(16)
        le16(1)                 // PCM
        le16(1)                 // mono
        le32(rate)
        le32(rate * 2)          // byte rate
        le16(2)                 // block align
        le16(16)                // bits per sample
        out.append(contentsOf: Array("data".utf8))
        le32(UInt32(dataBytes))
        for s in samples {
            let clamped = max(-1.0, min(1.0, Double(s)))
            let v = Int16(clamped * 32767.0)
            le16(UInt16(bitPattern: v))
        }
        return out
    }
}

// MARK: - ZIP archive (stored, no compression)

// A small ZIP writer and reader for stored entries. It makes the backup file
// and is covered by the Core tests. Only method 0 (stored) is written or read.
enum ZipArchive {
    struct Entry {
        let name: String
        let data: Data

        init(name: String, data: Data) {
            self.name = name
            self.data = data
        }
    }

    static func crc32(_ data: Data) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            table[i] = c
        }
        var crc: UInt32 = 0xFFFFFFFF
        for b in data {
            crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    private static func le16(_ v: UInt16) -> Data {
        Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
    }

    private static func le32(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
    }

    static func make(entries: [Entry], date: Date = Date()) -> Data {
        var out = Data()
        var central = Data()
        let calendar = Calendar(identifier: .gregorian)
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let rawYear = comps.year ?? 2026
        let year = max(1980, min(2107, rawYear))
        let hour = UInt16(clamping: comps.hour ?? 0)
        let minute = UInt16(clamping: comps.minute ?? 0)
        let second = UInt16(clamping: comps.second ?? 0)
        let dosTime: UInt16 = (hour << 11) | (minute << 5) | (second / 2)
        let month = UInt16(clamping: comps.month ?? 1)
        let dayOfMonth = UInt16(clamping: comps.day ?? 1)
        let dosDate: UInt16 = (UInt16(year - 1980) << 9) | (month << 5) | dayOfMonth
        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let offset = UInt32(out.count)
            out.append(le32(0x04034b50))
            out.append(le16(20))
            out.append(le16(0x0800))       // UTF-8 names
            out.append(le16(0))            // stored
            out.append(le16(dosTime))
            out.append(le16(dosDate))
            out.append(le32(crc))
            out.append(le32(size))
            out.append(le32(size))
            out.append(le16(UInt16(nameData.count)))
            out.append(le16(0))
            out.append(nameData)
            out.append(entry.data)

            central.append(le32(0x02014b50))
            central.append(le16(20))
            central.append(le16(20))
            central.append(le16(0x0800))
            central.append(le16(0))
            central.append(le16(dosTime))
            central.append(le16(dosDate))
            central.append(le32(crc))
            central.append(le32(size))
            central.append(le32(size))
            central.append(le16(UInt16(nameData.count)))
            central.append(le16(0))
            central.append(le16(0))
            central.append(le16(0))
            central.append(le16(0))
            central.append(le32(0))
            central.append(le32(offset))
            central.append(nameData)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.append(le32(0x06054b50))
        out.append(le16(0))
        out.append(le16(0))
        out.append(le16(UInt16(min(65535, entries.count))))
        out.append(le16(UInt16(min(65535, entries.count))))
        out.append(le32(UInt32(central.count)))
        out.append(le32(centralOffset))
        out.append(le16(0))
        return out
    }

    // Reads stored entries back. Returns an empty map when the data is not a
    // ZIP archive this reader understands.
    static func extract(_ data: Data) -> [String: Data] {
        let bytes = [UInt8](data)
        func u16(_ o: Int) -> Int {
            guard o >= 0, o + 1 < bytes.count else { return 0 }
            return Int(bytes[o]) | (Int(bytes[o + 1]) << 8)
        }
        func u32(_ o: Int) -> Int {
            guard o >= 0, o + 3 < bytes.count else { return 0 }
            return Int(bytes[o]) | (Int(bytes[o + 1]) << 8) | (Int(bytes[o + 2]) << 16) | (Int(bytes[o + 3]) << 24)
        }
        guard bytes.count >= 22 else { return [:] }
        var eocd = -1
        var probe = bytes.count - 22
        while probe >= 0 {
            if u32(probe) == 0x06054b50 { eocd = probe; break }
            probe -= 1
        }
        guard eocd >= 0 else { return [:] }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        var out: [String: Data] = [:]
        for _ in 0..<count {
            guard p >= 0, p + 46 <= bytes.count, u32(p) == 0x02014b50 else { break }
            let method = u16(p + 10)
            let compSize = u32(p + 20)
            let nameLen = u16(p + 28)
            let extraLen = u16(p + 30)
            let commentLen = u16(p + 32)
            let local = u32(p + 42)
            let nameStart = p + 46
            guard nameStart + nameLen <= bytes.count else { break }
            let name = String(bytes: bytes[nameStart..<(nameStart + nameLen)], encoding: .utf8) ?? ""
            if method == 0, local + 30 <= bytes.count, u32(local) == 0x04034b50 {
                let lName = u16(local + 26)
                let lExtra = u16(local + 28)
                let start = local + 30 + lName + lExtra
                if start >= 0, start + compSize <= bytes.count {
                    out[name] = Data(bytes[start..<(start + compSize)])
                }
            }
            p = nameStart + nameLen + extraLen + commentLen
        }
        return out
    }
}
