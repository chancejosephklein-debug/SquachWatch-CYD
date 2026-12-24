import Foundation

// v19 "Field Intelligence": the shared observation model, classification
// levels, quality checks, advert fingerprints and correlation rules.
//
// Nothing in this file imports UIKit or SwiftUI, so the same code compiles
// into the iPhone app and into the Core logic tests that run with swiftc on
// the macOS build runner.

enum AppInfo {
    static let version = "19.0"
    static let codename = "Field Intelligence"
    static let short = "v19"
    static let firmware = "1.56.0"
    static let dbSchema = 1
    static let signatureVersion = "1.56.0"
}

// What kind of record an observation is. Each kind keeps its own typed
// fields in the store; this value only names it for queries and display.
enum ObservationKind: String, CaseIterable, Codable {
    case ble = "ble"
    case wifiHost = "wifi_host"
    case siren = "siren"
    case location = "location"
    case system = "system"

    var label: String {
        switch self {
        case .ble: return "Bluetooth"
        case .wifiHost: return "Wi-Fi host"
        case .siren: return "Siren event"
        case .location: return "Location fix"
        case .system: return "System event"
        }
    }

    static func from(_ raw: String) -> ObservationKind {
        ObservationKind(rawValue: raw) ?? .system
    }
}

enum ObservationSource: String, Codable {
    case bluetooth, wifi, audio, location, system

    static func from(_ raw: String) -> ObservationSource {
        ObservationSource(rawValue: raw) ?? .system
    }
}

enum ObservationOrigin: String, Codable {
    case production, test

    var label: String { self == .test ? "Test data" : "Field data" }

    static func from(_ raw: String) -> ObservationOrigin {
        raw == "test" ? .test : .production
    }
}

// How sure a classification is, in plain steps. This is never a probability:
// it comes from the firmware table grade and how much advert evidence exists.
enum ConfidenceLevel: String, CaseIterable, Codable {
    case exact, strong, partial, weak, unknown

    var label: String {
        switch self {
        case .exact: return "Exact signature"
        case .strong: return "Strong match"
        case .partial: return "Partial match"
        case .weak: return "Weak match"
        case .unknown: return "Unknown observation"
        }
    }

    var short: String {
        switch self {
        case .exact: return "EXACT"
        case .strong: return "STRONG"
        case .partial: return "PARTIAL"
        case .weak: return "WEAK"
        case .unknown: return "NONE"
        }
    }

    // Higher means more evidence. Used only to order levels.
    var rank: Int {
        switch self {
        case .exact: return 5
        case .strong: return 4
        case .partial: return 3
        case .weak: return 2
        case .unknown: return 1
        }
    }

    static func from(_ raw: String) -> ConfidenceLevel {
        ConfidenceLevel(rawValue: raw) ?? .unknown
    }
}

// The interpretation of one observation. The raw observation stays in its own
// fields and is never overwritten by this classification.
struct Classification: Equatable, Codable {
    var type: String        // firmware type code: FLOCK, AXON, META, ...
    var title: String       // firmware device page heading
    var vendor: String      // firmware vendor label
    var grade: String       // firmware grade text, e.g. "HIGH CONF"; may be empty
    var level: ConfidenceLevel
    var score: Int          // 0...96 match score, a heuristic, not a probability
    var factors: [String]   // observed advert fields that took part in the match
    var signatureVersion: String

    var isMatch: Bool { level != .unknown && !type.isEmpty }

    // Plain text score. Says "match score" so it is not read as a probability.
    var scoreText: String { "\(score)/100 match score" }
}

// Builds the classification from the firmware table grade and the fields that
// were really present in the advert. No field is invented when it is empty.
enum ClassificationScorer {
    static func level(forGrade grade: String) -> ConfidenceLevel {
        let g = grade.uppercased()
        if g.contains("HIGH") { return .strong }
        if g.contains("MED") { return .partial }
        if g.contains("LOW") { return .weak }
        return .unknown
    }

    static func score(for level: ConfidenceLevel, factorCount: Int) -> Int {
        let base: Int
        switch level {
        case .exact: base = 92
        case .strong: base = 80
        case .partial: base = 55
        case .weak: base = 35
        case .unknown: return 0
        }
        return min(96, base + min(12, max(0, factorCount) * 3))
    }

    // Observed advertisement fields only. Empty values add nothing.
    static func factors(
        mfgId: String = "",
        mfgName: String = "",
        services: String = "",
        name: String = "",
        hint: String = "",
        mfgHex: String = "",
        serviceData: String = ""
    ) -> [String] {
        var out: [String] = []
        let mfg = mfgId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !mfg.isEmpty {
            let nm = mfgName.trimmingCharacters(in: .whitespacesAndNewlines)
            out.append("Manufacturer \(mfg)" + (nm.isEmpty ? "" : " (\(nm))"))
        }
        let svc = services
            .split(separator: ";")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !svc.isEmpty {
            let head = svc.prefix(4).joined(separator: ", ")
            out.append("Service \(head)" + (svc.count > 4 ? " +\(svc.count - 4) more" : ""))
        }
        if !serviceData.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append("Service data present")
        }
        let nm = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !nm.isEmpty {
            out.append("Local name \"\(nm)\"")
        }
        let h = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !h.isEmpty && h != "(unnamed)" {
            out.append("Advert shape \(h)")
        }
        let hex = mfgHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hex.isEmpty {
            out.append("Manufacturer data \(hex.count / 2) bytes")
        }
        return out
    }

    static func make(
        type: String,
        title: String,
        vendor: String,
        grade: String,
        factors: [String]
    ) -> Classification {
        let level = level(forGrade: grade)
        return Classification(
            type: type,
            title: title,
            vendor: vendor,
            grade: grade,
            level: level,
            score: score(for: level, factorCount: factors.count),
            factors: factors,
            signatureVersion: AppInfo.signatureVersion
        )
    }

    // A firmware detection log row imported from CSV. The CSV row does not
    // store the confidence grade, so the level stays "partial" and says why.
    static func legacy(type: String, vendor: String, factors: [String]) -> Classification {
        var all = factors
        all.append("Firmware detection log row (confidence grade not stored)")
        let level = ConfidenceLevel.partial
        return Classification(
            type: type,
            title: "",
            vendor: vendor,
            grade: "GRADE NOT RECORDED",
            level: level,
            score: score(for: level, factorCount: all.count),
            factors: all,
            signatureVersion: AppInfo.signatureVersion
        )
    }
}

// Data quality notes for one observation. These describe the evidence, not
// how dangerous a device is.
struct ObservationQuality: Equatable {
    var label: String
    var notes: [String]
}

enum QualityAssessor {
    static func assess(rssi: Int?, acc: Double?, count: Int, hasLocation: Bool) -> ObservationQuality {
        var notes: [String] = []
        if !hasLocation { notes.append("No location fix") }
        if let acc = acc, acc > 30 {
            notes.append("Location accuracy ±\(Int(acc.rounded())) m")
        }
        if let rssi = rssi, rssi < -85 {
            notes.append("Weak signal (\(rssi) dBm)")
        }
        if count <= 1 { notes.append("Single advertisement") }
        let weak = rssi.map { $0 < -88 } ?? false
        let roughFix = acc.map { $0 > 35 } ?? false
        var label = "Good"
        if weak && !hasLocation {
            label = "Poor"
        } else if weak || !hasLocation || roughFix || count <= 1 {
            label = "Fair"
        }
        return ObservationQuality(label: label, notes: notes)
    }

    static func label(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Unknown" : trimmed
    }
}

// One stored observation: the raw reading (source, times, signal, position,
// count) plus the optional interpretation (classification) and the quality
// flags. Every kind uses this common interface for display and analysis.
struct ObservationRecord: Equatable, Identifiable {
    var id: String
    var kind: ObservationKind
    var source: ObservationSource
    var origin: ObservationOrigin
    var firstSeen: Date
    var lastSeen: Date
    var count: Int
    var bestRssi: Int?
    var lastRssi: Int?
    var lat: Double?
    var lon: Double?
    var acc: Double?
    var deviceKey: String       // iOS app device address for Bluetooth, IP for a Wi-Fi host
    var sessionKey: String      // scan session file name, or a day key for Wi-Fi
    var name: String
    var category: String
    var classification: Classification?
    var quality: ObservationQuality
    var status: String
    var fingerprint: String     // advert shape that survives an address rotation
    var rawRef: String          // source file or session the record came from
    var note: String
    var metric: Double?         // siren duration in seconds; nil for other kinds

    init(
        id: String,
        kind: ObservationKind,
        source: ObservationSource,
        origin: ObservationOrigin = .production,
        firstSeen: Date,
        lastSeen: Date,
        count: Int = 1,
        bestRssi: Int? = nil,
        lastRssi: Int? = nil,
        lat: Double? = nil,
        lon: Double? = nil,
        acc: Double? = nil,
        deviceKey: String = "",
        sessionKey: String = "",
        name: String = "",
        category: String = "",
        classification: Classification? = nil,
        quality: ObservationQuality = ObservationQuality(label: "Fair", notes: []),
        status: String = "active",
        fingerprint: String = "",
        rawRef: String = "",
        note: String = "",
        metric: Double? = nil
    ) {
        self.id = id
        self.kind = kind
        self.source = source
        self.origin = origin
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.count = count
        self.bestRssi = bestRssi
        self.lastRssi = lastRssi
        self.lat = lat
        self.lon = lon
        self.acc = acc
        self.deviceKey = deviceKey
        self.sessionKey = sessionKey
        self.name = name
        self.category = category
        self.classification = classification
        self.quality = quality
        self.status = status
        self.fingerprint = fingerprint
        self.rawRef = rawRef
        self.note = note
        self.metric = metric
    }

    var timestamp: Date { lastSeen }

    var isMatch: Bool { classification?.isMatch ?? false }

    // The defensible group key: the app device address when there is one,
    // else the advert fingerprint, else the record's own id.
    var groupKey: String {
        if !deviceKey.isEmpty { return deviceKey }
        if !fingerprint.isEmpty { return fingerprint }
        return id
    }

    var displayTitle: String {
        if !name.isEmpty { return name }
        if let title = classification?.title, !title.isEmpty { return title }
        if !category.isEmpty { return category }
        return kind.label
    }
}

// Device address hint: which sources are real field data and which came from
// the Tester. Tester triggers mark a short window; records written inside it
// are stored with origin "test" and kept out of profiles.
enum TesterMarker {
    static let key = "testerTriggerAt"
    static let window: TimeInterval = 30

    static func mark(now: Date = Date()) {
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: key)
    }

    static func recent(now: Date = Date()) -> Bool {
        let stamp = UserDefaults.standard.double(forKey: key)
        guard stamp > 0 else { return false }
        return now.timeIntervalSince1970 - stamp < window
    }
}

// Deterministic 64-bit hash and the advertisement fingerprint. The
// fingerprint uses only fields that stay the same when iOS rotates the
// private address: signature type, manufacturer ID, service list and name.
enum Fingerprint {
    static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    static func ble(type: String, mfgId: String, services: String, name: String) -> String {
        var parts: [String] = []
        let t = type.trimmingCharacters(in: .whitespaces).uppercased()
        let m = mfgId.trimmingCharacters(in: .whitespaces).uppercased()
        let svc = services
            .split(separator: ";")
            .map { String($0).trimmingCharacters(in: .whitespaces).uppercased() }
            .filter { !$0.isEmpty }
            .sorted()
            .joined(separator: ";")
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        if !t.isEmpty { parts.append("t=" + t) }
        if !m.isEmpty { parts.append("m=" + m) }
        if !svc.isEmpty { parts.append("s=" + svc) }
        if !n.isEmpty { parts.append("n=" + n) }
        guard !parts.isEmpty else { return "" }
        return "fp" + fnv1a(parts.joined(separator: "|"))
    }
}

// MARK: - Correlation

enum CorrelationOutcome: String, CaseIterable {
    case likely, possible, unrelated, insufficient

    var label: String {
        switch self {
        case .likely: return "Likely related"
        case .possible: return "Possibly related"
        case .unrelated: return "Unrelated"
        case .insufficient: return "Not enough information"
        }
    }
}

struct CorrelationFeature: Equatable {
    var deviceKey: String = ""
    var type: String = ""
    var vendor: String = ""
    var mfgId: String = ""
    var services: [String] = []
    var name: String = ""
    var lat: Double?
    var lon: Double?
    var acc: Double?
    var firstSeen: Date
    var lastSeen: Date
}

struct CorrelationResult: Equatable {
    var outcome: CorrelationOutcome
    var score: Double       // 0...1 evidence score, a heuristic
    var reasons: [String]
}

// Compares two observations using only available fields. Similar adverts are
// never proof of one physical device: iOS rotates Bluetooth addresses.
enum CorrelationEngine {
    static func distanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let r = 6371000.0
        let p1 = lat1 * .pi / 180
        let p2 = lat2 * .pi / 180
        let dp = (lat2 - lat1) * .pi / 180
        let dl = (lon2 - lon1) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * atan2(sqrt(a), sqrt(max(0, 1 - a)))
    }

    static func compare(_ a: CorrelationFeature, _ b: CorrelationFeature) -> CorrelationResult {
        var reasons: [String] = []

        // Same app-level device address: iOS keeps a peripheral identifier
        // stable for this app until the address rotates.
        if !a.deviceKey.isEmpty && a.deviceKey == b.deviceKey {
            reasons.append("Same app device address; iOS keeps it stable for this app until the address rotates.")
            if let la = a.lat, let loa = a.lon, let lb = b.lat, let lob = b.lon {
                let d = distanceMeters(lat1: la, lon1: loa, lat2: lb, lon2: lob)
                let slack = max(50.0, 3 * max(a.acc ?? 30, b.acc ?? 30))
                if d > slack {
                    reasons.append(String(format: "Positions are %.0f m apart; they can still be the same device seen in different places.", d))
                }
            }
            return CorrelationResult(outcome: .likely, score: 1.0, reasons: reasons)
        }

        var score = 0.0
        let ta = a.type.trimmingCharacters(in: .whitespaces).uppercased()
        let tb = b.type.trimmingCharacters(in: .whitespaces).uppercased()
        if !ta.isEmpty && !tb.isEmpty {
            if ta != tb {
                return CorrelationResult(outcome: .unrelated, score: 0.0, reasons: ["Different signature types (\(ta) and \(tb))."])
            }
            score += 0.25
            reasons.append("Same signature type (\(ta)).")
        }
        let ma = a.mfgId.trimmingCharacters(in: .whitespaces).uppercased()
        let mb = b.mfgId.trimmingCharacters(in: .whitespaces).uppercased()
        if !ma.isEmpty && !mb.isEmpty {
            if ma != mb {
                return CorrelationResult(outcome: .unrelated, score: 0.0, reasons: ["Different manufacturer IDs (\(ma) and \(mb))."])
            }
            score += 0.15
            reasons.append("Same manufacturer ID (\(ma)).")
        }
        let sa = Set(a.services.map { $0.uppercased() })
        let sb = Set(b.services.map { $0.uppercased() })
        if !sa.isEmpty && !sb.isEmpty {
            if sa == sb {
                score += 0.25
                reasons.append("Same service list.")
            } else if !sa.isDisjoint(with: sb) {
                score += 0.10
                reasons.append("Service lists overlap.")
            } else {
                return CorrelationResult(outcome: .unrelated, score: 0.0, reasons: ["No service UUID in common."])
            }
        }
        let na = a.name.trimmingCharacters(in: .whitespaces).lowercased()
        let nb = b.name.trimmingCharacters(in: .whitespaces).lowercased()
        if !na.isEmpty && !nb.isEmpty {
            if na == nb {
                score += 0.25
                reasons.append("Same local name.")
            } else if nameStem(na) == nameStem(nb) {
                score += 0.15
                reasons.append("Names share the same stem.")
            }
        }
        if let la = a.lat, let loa = a.lon, let lb = b.lat, let lob = b.lon {
            let aa = a.acc ?? 30
            let ab = b.acc ?? 30
            let d = distanceMeters(lat1: la, lon1: loa, lat2: lb, lon2: lob)
            let slack = max(60.0, 2 * (aa + ab))
            if d <= slack {
                score += 0.15
                reasons.append("Positions agree within GPS accuracy.")
            } else if d > 2000 {
                score -= 0.35
                reasons.append(String(format: "Sightings are %.1f km apart; far apart weakens the match.", d / 1000))
            } else {
                reasons.append(String(format: "Sightings are %.0f m apart.", d))
            }
        }
        if score >= 0.65 {
            return CorrelationResult(outcome: .possible, score: min(1.0, score), reasons: reasons)
        }
        reasons.append("Not enough shared fields to say the observations are related.")
        return CorrelationResult(outcome: .insufficient, score: max(0.0, score), reasons: reasons)
    }

    private static func nameStem(_ name: String) -> String {
        let parts = name.split(whereSeparator: { !$0.isLetter })
        return parts.first.map(String.init) ?? name
    }
}

// A persistent observation profile: a defensible group of related records.
// Only real field records with an app device address go into a profile.
struct ObservationProfile: Equatable, Identifiable {
    var id: String
    var key: String
    var label: String
    var type: String
    var kind: ObservationKind
    var firstSeen: Date
    var lastSeen: Date
    var observationCount: Int
    var advertCount: Int
    var sessionCount: Int
    var bestRssi: Int?
    var bestLevel: ConfidenceLevel

    var typeLabel: String { type.isEmpty ? kind.label.uppercased() : type }
}

enum ProfileBuilder {
    // Groups production records by app device address. Records with no stable
    // address are left out instead of being merged on weak evidence.
    static func build(from records: [ObservationRecord]) -> [ObservationProfile] {
        var buckets: [String: [ObservationRecord]] = [:]
        for record in records where record.origin == .production && !record.deviceKey.isEmpty {
            guard record.kind == .ble || record.kind == .wifiHost else { continue }
            let key = record.kind.rawValue + ":" + record.deviceKey
            buckets[key, default: []].append(record)
        }
        var out: [ObservationProfile] = []
        for (key, list) in buckets {
            let ordered = list.sorted { $0.firstSeen < $1.firstSeen }
            let first = ordered.first?.firstSeen ?? Date(timeIntervalSince1970: 0)
            let last = ordered.map { $0.lastSeen }.max() ?? first
            let named = ordered.last(where: { !$0.name.isEmpty })?.name
            let titled = ordered.last(where: { !($0.classification?.title ?? "").isEmpty })?.classification?.title ?? ""
            let label: String
            if let named = named, !named.isEmpty {
                label = named
            } else if !titled.isEmpty {
                label = titled
            } else {
                label = ordered.last?.category.isEmpty == false ? (ordered.last?.category ?? "Unnamed") : "Unnamed device"
            }
            let type = ordered.last(where: { !($0.classification?.type ?? "").isEmpty })?.classification?.type ?? ""
            let sessions = Set(ordered.map { $0.sessionKey }).count
            let best = ordered.compactMap { $0.bestRssi }.min()
            let level = ordered.compactMap { $0.classification?.level }.max(by: { $0.rank < $1.rank }) ?? .unknown
            out.append(ObservationProfile(
                id: "p:" + key,
                key: key,
                label: label,
                type: type,
                kind: ordered.first?.kind ?? .ble,
                firstSeen: first,
                lastSeen: last,
                observationCount: ordered.count,
                advertCount: ordered.reduce(0) { $0 + $1.count },
                sessionCount: sessions,
                bestRssi: best,
                bestLevel: level
            ))
        }
        return out.sorted { $0.lastSeen > $1.lastSeen }
    }
}
