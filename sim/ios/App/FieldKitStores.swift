import Foundation
import Combine
import UserNotifications
import UIKit

// v20 "Field Kit" stores and helpers: known devices, device labels and notes,
// your labels on alerts, the audit log, saved places, the coverage counter,
// the re-sign reminder and the backup writer. All of them keep their files in
// Application Support/SquachWatch (audit logs and the backup include them);
// none of them edits the CSV logs in Documents.

enum FieldKitKeys {
    static let quietEnabled = "alertQuietEnabled"
    static let quietStart = "alertQuietStart"
    static let quietEnd = "alertQuietEnd"
    static let repeatMinutes = "alertRepeatMinutes"
    static let wifiSensorURL = "wifiSensorURL"
    static let startTab = "appStartTab"
    static let lastTab = "appLastTab"
    static let onboarded = "onboardedV20"
    static let sirenNoiseFloor = "sirenNoiseFloorDb"
}

// The one place that reads the alert policy from UserDefaults, so the alert
// center, the engine's haptic gate and the settings screen agree.
enum AlertGate {
    static func policy(defaults: UserDefaults = .standard) -> AlertPolicy {
        var p = AlertPolicy()
        p.quietEnabled = defaults.bool(forKey: FieldKitKeys.quietEnabled)
        p.quietStartHour = defaults.object(forKey: FieldKitKeys.quietStart) as? Int ?? 22
        p.quietEndHour = defaults.object(forKey: FieldKitKeys.quietEnd) as? Int ?? 7
        p.repeatMinutes = defaults.object(forKey: FieldKitKeys.repeatMinutes) as? Int ?? 5
        return p
    }

    static func isQuiet(now: Date = Date()) -> Bool {
        policy().isQuiet(now: now)
    }

    static func allowsRepeat(last: Date?, now: Date = Date()) -> Bool {
        AlertPolicy.allowsRepeat(last: last, now: now, minutes: policy().repeatMinutes)
    }

    // The last fresh match the alert center heard was a known device. The
    // engine's own alert-screen haptic asks this so a known device (and quiet
    // hours) do not vibrate the phone.
    private static let lock = NSLock()
    private static var knownAt = Date.distantPast

    static func noteMatch(known: Bool) {
        lock.lock()
        knownAt = known ? Date() : .distantPast
        lock.unlock()
    }

    static func hapticSuppressed(now: Date = Date()) -> Bool {
        if isQuiet(now: now) { return true }
        lock.lock()
        let known = now.timeIntervalSince(knownAt) < 6
        lock.unlock()
        return known
    }
}

// MARK: - Known devices

struct KnownDevice: Codable, Identifiable, Equatable {
    var id: String
    var label: String
    var deviceKey: String
    var fingerprint: String
    var added: Date
}

// Devices you marked as your own. A known device stays in the scan file and
// in the nearby list with a KNOWN tag, but it raises no detection alert, adds
// nothing to the area list and is left out of the flagged counts on Radar
// and Signals. Matching uses the app device address or the advert shape
// (fingerprint), because iOS rotates the private address.
final class KnownDevicesStore: ObservableObject {
    @Published private(set) var entries: [KnownDevice] = []
    private let fileURL: URL

    init() {
        let fm = FileManager.default
        let appSupport = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)) ?? fm.temporaryDirectory
        let folder = appSupport.appendingPathComponent("SquachWatch", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("known-devices.json")
        if let data = try? Data(contentsOf: fileURL),
           let rows = try? JSONDecoder().decode([KnownDevice].self, from: data) {
            entries = rows
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func isKnown(deviceKey: String, fingerprint: String) -> Bool {
        entries.contains { e in
            (!deviceKey.isEmpty && e.deviceKey == deviceKey) || (!fingerprint.isEmpty && e.fingerprint == fingerprint)
        }
    }

    func entry(deviceKey: String, fingerprint: String) -> KnownDevice? {
        entries.first { e in
            (!deviceKey.isEmpty && e.deviceKey == deviceKey) || (!fingerprint.isEmpty && e.fingerprint == fingerprint)
        }
    }

    func add(deviceKey: String, fingerprint: String, label: String) {
        guard !isKnown(deviceKey: deviceKey, fingerprint: fingerprint) else { return }
        let name = label.isEmpty ? "Unnamed device" : label
        let row = KnownDevice(id: "k:" + UUID().uuidString, label: name, deviceKey: deviceKey, fingerprint: fingerprint, added: Date())
        entries.insert(row, at: 0)
        save()
        AuditLog.write("Known device added: \(name)")
    }

    func remove(id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let name = entries[index].label
        entries.remove(at: index)
        save()
        AuditLog.write("Known device removed: \(name)")
    }

    func toggle(deviceKey: String, fingerprint: String, label: String) {
        if let row = entry(deviceKey: deviceKey, fingerprint: fingerprint) {
            remove(id: row.id)
        } else {
            add(deviceKey: deviceKey, fingerprint: fingerprint, label: label)
        }
    }

    // Convenience for live Bluetooth devices: the fingerprint uses the fields
    // that survive an address rotation.
    func isKnown(_ device: BleDevice) -> Bool {
        let fp = Fingerprint.ble(
            type: device.match?.type ?? "",
            mfgId: device.mfgId,
            services: device.servicesText,
            name: device.name
        )
        return isKnown(deviceKey: device.id, fingerprint: fp)
    }

    func fingerprint(for device: BleDevice) -> String {
        Fingerprint.ble(
            type: device.match?.type ?? "",
            mfgId: device.mfgId,
            services: device.servicesText,
            name: device.name
        )
    }
}

// MARK: - Device labels and notes

struct DeviceMeta: Codable, Equatable {
    var label = ""
    var note = ""
}

final class DeviceMetaStore: ObservableObject {
    @Published private(set) var items: [String: DeviceMeta] = [:]
    private let fileURL: URL

    init() {
        let fm = FileManager.default
        let appSupport = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)) ?? fm.temporaryDirectory
        let folder = appSupport.appendingPathComponent("SquachWatch", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("device-meta.json")
        if let data = try? Data(contentsOf: fileURL),
           let rows = try? JSONDecoder().decode([String: DeviceMeta].self, from: data) {
            items = rows
        }
    }

    func meta(_ key: String) -> DeviceMeta {
        items[key] ?? DeviceMeta()
    }

    func set(key: String, label: String, note: String) {
        let cleanLabel = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        let cleanNote = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
        if cleanLabel.isEmpty && cleanNote.isEmpty {
            items.removeValue(forKey: key)
        } else {
            items[key] = DeviceMeta(label: cleanLabel, note: cleanNote)
        }
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: fileURL, options: .atomic)
        }
        AuditLog.write("Device label saved" + (cleanLabel.isEmpty ? "" : ": \(cleanLabel)"))
    }
}

// MARK: - Your labels on alerts

final class AlertFeedbackStore: ObservableObject {
    private struct File: Codable {
        var labels: [String: FeedbackLabel] = [:]
        var kinds: [String: String] = [:]
    }

    @Published private(set) var labels: [String: FeedbackLabel] = [:]
    @Published private(set) var kinds: [String: String] = [:]
    private let fileURL: URL

    init() {
        let fm = FileManager.default
        let appSupport = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)) ?? fm.temporaryDirectory
        let folder = appSupport.appendingPathComponent("SquachWatch", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("alert-feedback.json")
        if let data = try? Data(contentsOf: fileURL),
           let file = try? JSONDecoder().decode(File.self, from: data) {
            labels = file.labels
            kinds = file.kinds
        }
    }

    private func save() {
        let file = File(labels: labels, kinds: kinds)
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func label(for id: UUID) -> FeedbackLabel? {
        labels[id.uuidString]
    }

    func set(_ label: FeedbackLabel?, for id: UUID, kind: String) {
        let key = id.uuidString
        if let label = label {
            labels[key] = label
            kinds[key] = kind
            AuditLog.write("Alert labelled \(label.title) (\(kind))")
        } else {
            labels.removeValue(forKey: key)
            kinds.removeValue(forKey: key)
        }
        save()
    }

    var stats: FeedbackStats {
        var s = FeedbackStats()
        for (id, label) in labels {
            s.add(kind: kinds[id] ?? "alert", label: label)
        }
        return s
    }
}

// MARK: - Audit log

// Append-only lines in Application Support/SquachWatch/audit-YYYYMMDD.log.
// Every change that matters (cleared history, known devices, alert rules,
// backup, deletions, drive mode) leaves a line here, so the history of the
// app can be explained later.
enum AuditLog {
    private static let folder: URL = {
        let fm = FileManager.default
        let appSupport = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)) ?? fm.temporaryDirectory
        let url = appSupport.appendingPathComponent("SquachWatch", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static let queue = DispatchQueue(label: "com.squachwatch.audit", qos: .utility)

    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    static func write(_ text: String) {
        let now = Date()
        let clean = text.replacingOccurrences(of: "\n", with: " ")
        let line = "\(stamp.string(from: now))  \(clean)\n"
        let url = folder.appendingPathComponent("audit-\(dayFormatter.string(from: now)).log")
        queue.async {
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            } else if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            }
        }
    }

    static func readRecent(limit: Int = 120) -> [String] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix("audit-") && $0.hasSuffix(".log") }
            .sorted()
        var out: [String] = []
        for name in names.reversed() {
            guard let text = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) else { continue }
            let rows = text.split(whereSeparator: { $0.isNewline }).map(String.init)
            for row in rows.reversed() {
                out.append(row)
                if out.count >= limit { return out }
            }
        }
        return out
    }
}

// MARK: - Saved places

struct SavedPlace: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var lat: Double
    var lon: Double
    var created: Date

    var point: PlacePoint {
        PlacePoint(id: id, name: name, lat: lat, lon: lon)
    }
}

final class PlacesStore: ObservableObject {
    @Published private(set) var places: [SavedPlace] = []
    private let fileURL: URL

    init() {
        let fm = FileManager.default
        let appSupport = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)) ?? fm.temporaryDirectory
        let folder = appSupport.appendingPathComponent("SquachWatch", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("places.json")
        if let data = try? Data(contentsOf: fileURL),
           let rows = try? JSONDecoder().decode([SavedPlace].self, from: data) {
            places = rows
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(places) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    @discardableResult
    func add(name: String, lat: Double, lon: Double) -> Bool {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !clean.isEmpty, lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180, !(lat == 0 && lon == 0) else { return false }
        places.insert(SavedPlace(id: UUID().uuidString, name: clean, lat: lat, lon: lon, created: Date()), at: 0)
        save()
        AuditLog.write("Place saved: \(clean)")
        return true
    }

    func remove(id: String) {
        guard let index = places.firstIndex(where: { $0.id == id }) else { return }
        let name = places[index].name
        places.remove(at: index)
        save()
        AuditLog.write("Place removed: \(name)")
    }

    func nearest(lat: Double, lon: Double, maxMeters: Double = 300) -> (name: String, meters: Double)? {
        PlaceMatch.nearest(lat: lat, lon: lon, places: places.map { $0.point }, maxMeters: maxMeters)
    }
}

// MARK: - Coverage

// Samples what the app actually ran while it is open: Bluetooth time, pauses,
// Wi-Fi sweeps completed, microphone listening time. The numbers are
// approximate (one tick every five seconds).
final class CoverageTracker: ObservableObject {
    @Published private(set) var snapshot = CoverageSnapshot()
    private let ble: BleManager
    private let wifi: WifiLanScanner
    private let siren: SirenDetector
    private var timer: Timer?
    private var started = Date()
    private var wasScanning = false

    init(ble: BleManager, wifi: WifiLanScanner, siren: SirenDetector) {
        self.ble = ble
        self.wifi = wifi
        self.siren = siren
    }

    deinit {
        timer?.invalidate()
    }

    func start() {
        guard timer == nil else { return }
        started = Date()
        snapshot = CoverageSnapshot(started: started)
        let t = Timer(timeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    private func tick() {
        let now = Date()
        var s = snapshot
        s.started = started
        s.sessionSeconds = now.timeIntervalSince(started)
        s.wifiSweeps = wifi.sweepsCompleted
        if ble.scanning {
            s.bleSeconds += 5
        } else if wasScanning {
            s.bleGaps += 1
        }
        wasScanning = ble.scanning
        if siren.listening { s.sirenSeconds += 5 }
        s.adverts = ble.adverts
        if s != snapshot { snapshot = s }
    }
}

// MARK: - Re-sign reminder

// A local notification 24 hours before the free Apple ID build stops working.
// It only fires while the app is installed; an expired build cannot notify.
enum ResignReminder {
    static let identifier = "squatcher.resign.reminder"
    static let enabledKey = "resignReminderOn"

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static func expiry(now: Date = Date()) -> Date {
        InstallInfo.expiryDate() ?? InstallInfo.installDate().addingTimeInterval(Double(InstallInfo.freeDays) * 86400)
    }

    static var isOn: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func statusText() -> String {
        guard isOn else { return "Off" }
        let exp = expiry()
        let fire = exp.addingTimeInterval(-86400)
        if fire <= Date() { return "Expires \(formatter.string(from: exp)) · reminder is due now" }
        return "Reminder \(formatter.string(from: fire)) · build expires \(formatter.string(from: exp))"
    }

    static func enable(completion: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                UserDefaults.standard.set(granted, forKey: enabledKey)
                if granted {
                    schedule()
                } else {
                    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
                }
                completion(granted)
            }
        }
    }

    static func disable() {
        UserDefaults.standard.set(false, forKey: enabledKey)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    static func schedule() {
        guard isOn else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        let exp = expiry()
        var fire = exp.addingTimeInterval(-86400)
        if fire <= Date() { fire = Date().addingTimeInterval(60) }
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fire)
        let content = UNMutableNotificationContent()
        content.title = "Squatcher expires soon"
        content.body = "The free Apple ID build stops working on \(formatter.string(from: exp)). Install the current IPA again with Sideloadly."
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)) { _ in }
    }

    static func refresh() {
        guard isOn else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async {
                if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                    schedule()
                }
            }
        }
    }
}

// MARK: - Backup

// Writes one ZIP with the CSV logs, scans, reports, siren clips, area list,
// history database (after a WAL checkpoint) and the Field Kit JSON files into
// SquachWatch-Logs/Reports/squatcher-backup-<stamp>.zip for sharing.
enum BackupWriter {
    static func make(store: ObservationStore, completion: @escaping (URL?) -> Void) {
        store.checkpoint {
            DispatchQueue.global(qos: .utility).async {
                let fm = FileManager.default
                guard let docs = try? fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false) else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                let logs = docs.appendingPathComponent("SquachWatch-Logs", isDirectory: true)
                let appSupport = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false))?
                    .appendingPathComponent("SquachWatch", isDirectory: true)
                var entries: [ZipArchive.Entry] = []

                func addFolder(_ base: URL, prefix: String, skip: (String) -> Bool) {
                    guard let en = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return }
                    for case let url as URL in en {
                        let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                        guard isFile else { continue }
                        let name = url.lastPathComponent
                        if skip(name) { continue }
                        let basePath = base.path.hasSuffix("/") ? base.path : base.path + "/"
                        var rel = url.path
                        if rel.hasPrefix(basePath) { rel = String(rel.dropFirst(basePath.count)) }
                        guard let data = try? Data(contentsOf: url) else { continue }
                        entries.append(ZipArchive.Entry(name: prefix + "/" + rel, data: data))
                    }
                }

                if fm.fileExists(atPath: logs.path) {
                    addFolder(logs, prefix: "SquachWatch-Logs") { name in
                        name.hasPrefix("squatcher-backup-")
                    }
                }
                if let appSupport = appSupport, fm.fileExists(atPath: appSupport.path) {
                    addFolder(appSupport, prefix: "ApplicationSupport/SquachWatch") { name in
                        name.hasSuffix("-shm")
                    }
                }
                entries.sort { $0.name < $1.name }
                let archive = ZipArchive.make(entries: entries)
                let stamp = DateFormatter()
                stamp.locale = Locale(identifier: "en_US_POSIX")
                stamp.dateFormat = "yyyyMMdd-HHmmss"
                let reports = logs.appendingPathComponent("Reports", isDirectory: true)
                try? fm.createDirectory(at: reports, withIntermediateDirectories: true)
                let url = reports.appendingPathComponent("squatcher-backup-\(stamp.string(from: Date())).zip")
                var ok = false
                do {
                    try archive.write(to: url, options: .atomic)
                    ok = true
                } catch {
                    ok = false
                }
                if ok {
                    AuditLog.write("Backup created: \(url.lastPathComponent) (\(entries.count) files)")
                }
                DispatchQueue.main.async { completion(ok ? url : nil) }
            }
        }
    }
}
