import SwiftUI
import AVFoundation
import UIKit
import Combine

// Keys and defaults for the field tools on the Radar tab and the drive report.
enum FieldKeys {
    static let speech = "alertSpeech"
    static let surveillanceOnly = "alertSurveillanceOnly"
    static let sirenCallout = "sirenCallout"
    static let knownSpot = "knownSpotAlerts"
    static let trackLost = "trackLostAlarm"
    static let dim = "fieldDim"
    static let dimLevel = "fieldDimLevel"
    static let batteryGuard = "fieldBatteryGuard"
    static let retentionDays = "scanRetentionDays"
    static let lightLog = "scanLightLog"
    // v19
    static let watchExpanded = "watchExpanded"
    static let sirenSensitivity = "sirenSensitivity"
    static let reportKind = "reportKind"
    static let reportFormat = "reportFormat"
}

// The one owner of the audio session, shared by the spoken callouts and the
// siren listener. While the siren listener runs the session stays in record
// mode so a spoken callout does not stop the microphone. When nothing needs
// the session any more it is deactivated with notifyOthersOnDeactivation, so
// music or CarPlay comes back to full volume instead of staying ducked.
enum FieldAudio {
    private static var recording = false
    private static var speaking = false

    // Switches to the category the current use needs and activates the
    // session. Returns false when the session could not be activated.
    @discardableResult
    static func configure(recording want: Bool) -> Bool {
        let session = AVAudioSession.sharedInstance()
        recording = want
        if want {
            if session.category != .playAndRecord {
                try? session.setCategory(.playAndRecord, mode: .default,
                                         options: [.defaultToSpeaker, .mixWithOthers, .duckOthers])
            }
        } else if session.category != .playback {
            try? session.setCategory(.playback, mode: .default, options: [.duckOthers])
        }
        do {
            try session.setActive(true)
            return true
        } catch {
            return false
        }
    }

    static func speechStarted() {
        speaking = true
    }

    // Called when a spoken callout finishes or is cancelled.
    static func speechEnded() {
        speaking = false
        if !recording { deactivate() }
    }

    // The microphone stopped: back to plain playback while a callout is still
    // speaking, else hand the session back so other audio returns to normal.
    static func releaseRecording() {
        recording = false
        if speaking {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playback {
                try? session.setCategory(.playback, mode: .default, options: [.duckOthers])
            }
            try? session.setActive(true)
        } else {
            deactivate()
        }
    }

    private static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}

// A short banner shown over the tabs: siren, known spot, tracked device lost.
struct FieldBanner: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let symbol: String
    let tint: Color
    let target: AppTab?
    let hideOn: AppTab?
    let until: Date
}

// One alert that was raised, kept for the alert history in the diagnostics
// sheet. Priority 2 is an urgent alert (detection, siren, storage); 1 is a
// reminder (known spot, tracked device lost).
struct AlertRecord: Identifiable, Equatable, Codable {
    let id: UUID
    let at: Date
    let category: String
    let priority: Int
    let message: String
    let detail: String
    var acknowledged: Bool
    // Set on alerts raised by the Diagnostics demo trigger. Optional so an
    // alert history file written by an older build still decodes.
    var demo: Bool?
}

// Vibration, spoken callouts and the top banner. The firmware screen opens an
// alert for any matched detection; the latest Bluetooth match gives the words.
// Every alert also goes into a short local history file.
final class AlertCenter: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var banner: FieldBanner?
    @Published private(set) var history: [AlertRecord] = []

    weak var siren: SirenDetector?

    private static let historyLimit = 40
    private static let historyURL: URL = {
        let fm = FileManager.default
        let appSupport = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)) ?? fm.temporaryDirectory
        let folder = appSupport.appendingPathComponent("SquachWatch", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("alert-history.json")
    }()
    private let historyQueue = DispatchQueue(label: "com.squachwatch.alerthistory", qos: .utility)

    private let synth = AVSpeechSynthesizer()
    private let notify = UINotificationFeedbackGenerator()
    private let impact = UIImpactFeedbackGenerator(style: .heavy)
    private var clearWork: DispatchWorkItem?
    private var matchText = ""
    private var matchType = ""
    private var matchAt = Date.distantPast
    private var demoPending = false
    // v20: known devices, the repeat window and quiet hours.
    private var lastMatchKnown = false
    private var lastDetectionByType: [String: Date] = [:]
    private var lastSirenAlertAt = Date.distantPast

    override init() {
        super.init()
        synth.delegate = self
        notify.prepare()
        impact.prepare()
        if let data = try? Data(contentsOf: AlertCenter.historyURL),
           let rows = try? JSONDecoder().decode([AlertRecord].self, from: data) {
            history = rows
        }
    }

    // MARK: Alert history

    private func log(category: String, priority: Int, message: String, detail: String = "", demo: Bool = false) {
        let record = AlertRecord(id: UUID(), at: Date(), category: category, priority: priority, message: message, detail: detail, acknowledged: false, demo: demo ? true : nil)
        history.insert(record, at: 0)
        if history.count > AlertCenter.historyLimit {
            history.removeLast(history.count - AlertCenter.historyLimit)
        }
        saveHistory()
    }

    func acknowledge(_ id: UUID) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        if !history[index].acknowledged {
            history[index].acknowledged = true
            saveHistory()
        }
    }

    func acknowledgeAll() {
        var changed = false
        for i in history.indices where !history[i].acknowledged {
            history[i].acknowledged = true
            changed = true
        }
        if changed {
            saveHistory()
            AuditLog.write("Alert history: all rows acknowledged (\(history.count) rows)")
        }
    }

    func clearHistory() {
        let count = history.count
        history.removeAll()
        saveHistory()
        AuditLog.write("Alert history cleared (\(count) rows)")
    }

    private func saveHistory() {
        let snapshot = history
        let url = AlertCenter.historyURL
        historyQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    // The synth calls these on the main thread when an utterance ends, so the
    // audio session can be handed back to other audio.
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if !synthesizer.isSpeaking { FieldAudio.speechEnded() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        if !synthesizer.isSpeaking { FieldAudio.speechEnded() }
    }

    private static func bool(_ key: String, default def: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? def
    }

    // Called by EngineController.trigger just before the Diagnostics demo
    // alert opens, so the next alert screen is logged as test data. The flag
    // is consumed by that alert screen and expires after 3 s.
    func noteDemo() {
        demoPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.demoPending = false
        }
    }

    // Called by BleManager when a device matches the firmware tables (at most
    // once per device every 2.5 s), so the next alert screen can be spoken.
    func noteMatch(type: String, name: String, title: String, rssi: Int, known: Bool = false) {
        matchType = type
        matchAt = Date()
        lastMatchKnown = known
        AlertGate.noteMatch(known: known)
        let label = name.isEmpty ? (title.isEmpty ? type : title) : name
        matchText = "\(label). Signal \(rssi) dBm."
    }

    // The firmware opened an alert screen (ALERT or WATCH_ALERT). The engine
    // already vibrates once for this; here it speaks.
    func engineScreen(_ state: String) {
        guard state == "ALERT" || state == "WATCH_ALERT" else { return }
        let fresh = Date().timeIntervalSince(matchAt) < 6
        let message: String
        if fresh {
            message = "Alert. \(matchText)"
        } else {
            message = "Alert. Look at the Squatcher screen."
        }
        let isDemo = demoPending
        demoPending = false
        // A device the user marked as known raises no detection alert.
        if fresh, lastMatchKnown, !isDemo { return }
        // With the filter on, only a fresh surveillance match is called out.
        var allowed = true
        if AlertCenter.bool(FieldKeys.surveillanceOnly, default: false) {
            allowed = fresh && AreaSighting.surveillanceTypes.contains(matchType)
        }
        // Repeat window: at most one alert per type per window; a demo alert
        // always fires.
        let policy = AlertGate.policy()
        let now = Date()
        let key = matchType.isEmpty ? "alert" : matchType
        if allowed, !isDemo, policy.repeatMinutes > 0 {
            if AlertGate.allowsRepeat(last: lastDetectionByType[key], now: now) {
                lastDetectionByType[key] = now
            } else {
                allowed = false
            }
        }
        // Quiet hours: the alert still goes into history, but nothing is
        // spoken and no banner shows (the engine haptic is muted too).
        let quiet = policy.isQuiet(now: now)
        if allowed {
            let base = isDemo ? "Diagnostics demo trigger (not a field event)" : "Firmware screen \(state)"
            log(
                category: isDemo ? "test" : "detection",
                priority: 2,
                message: message,
                detail: base + (quiet && !isDemo ? " · quiet hours" : ""),
                demo: isDemo
            )
        }
        guard allowed, (!quiet || isDemo), AlertCenter.bool(FieldKeys.speech, default: true) else { return }
        speak(message)
    }

    // SirenDetector found a siren tone.
    func sirenDetected(pattern: String, level: Double) {
        guard AlertCenter.bool(FieldKeys.sirenCallout, default: true) else { return }
        let now = Date()
        let policy = AlertGate.policy()
        guard AlertGate.allowsRepeat(last: lastSirenAlertAt, now: now) else { return }
        lastSirenAlertAt = now
        let loud = level > -16 ? "Close" : (level > -28 ? "Near" : "Far")
        let quiet = policy.isQuiet(now: now)
        log(category: "siren", priority: 2, message: "Siren detected · \(pattern)", detail: "Level \(Int(level.rounded())) dBFS · \(loud) (loudness only)" + (quiet ? " · quiet hours" : ""))
        if quiet { return }
        impact.impactOccurred()
        if AlertCenter.bool(FieldKeys.speech, default: true) {
            speak("Siren detected. \(pattern). \(loud).")
        }
        presentBanner(
            text: "Siren detected · \(pattern)",
            symbol: "light.beacon.max.fill",
            tint: Theme.coral,
            target: .radar,
            hideOn: .radar,
            seconds: 8
        )
    }

    // The phone came within 200 m of a saved area sighting.
    func knownSpot(type: String, name: String, distance: Double) {
        let meters = distance < 1000
            ? "\(Int(distance.rounded())) meters"
            : String(format: "%.1f km", distance / 1000)
        guard AlertCenter.bool(FieldKeys.knownSpot, default: true) else { return }
        let quiet = AlertGate.isQuiet()
        log(category: "area", priority: 1, message: "Known \(type) · \(meters)", detail: (name.isEmpty ? "Saved area sighting" : "Saved sighting \(name)") + (quiet ? " · quiet hours" : ""))
        if quiet { return }
        notify.notificationOccurred(.warning)
        if AlertCenter.bool(FieldKeys.speech, default: true) {
            speak("Known \(type) ahead, \(meters).")
        }
        let label = name.isEmpty ? type : "\(type) \(name)"
        presentBanner(
            text: "Known \(label) · \(meters)",
            symbol: "mappin.and.ellipse",
            tint: Theme.amber,
            target: .signals,
            hideOn: nil,
            seconds: 9
        )
    }

    // The tracked device has not been heard for 50 seconds.
    func trackedLost(name: String) {
        guard AlertCenter.bool(FieldKeys.trackLost, default: true) else { return }
        let label = name.isEmpty ? "Tracked device" : name
        let quiet = AlertGate.isQuiet()
        log(category: "tracker", priority: 1, message: "\(label) is out of range", detail: "Not heard for 50 seconds" + (quiet ? " · quiet hours" : ""))
        if quiet { return }
        notify.notificationOccurred(.warning)
        if AlertCenter.bool(FieldKeys.speech, default: true) {
            speak("Tracked device lost. \(label).")
        }
        presentBanner(
            text: "\(label) is out of range",
            symbol: "bell.slash.fill",
            tint: Theme.amber,
            target: .signals,
            hideOn: nil,
            seconds: 8
        )
    }

    // Free storage fell below 600 MB (checked at most every 6 hours by
    // FieldMonitor). The banner points at Log > Report, where old scan files
    // can be deleted.
    func storageLow(freeText: String) {
        log(category: "storage", priority: 2, message: "Storage low · \(freeText) free", detail: "Free space is below 600 MB. Delete old scan files in Log > Report.")
        if AlertGate.isQuiet() { return }
        presentBanner(text: "Storage low · \(freeText)", symbol: "externaldrive.badge.exclamationmark", tint: Theme.coral, target: .log, hideOn: nil, seconds: 9)
        if AlertCenter.bool(FieldKeys.speech, default: true) {
            speak("Storage is low. Delete old scan files in Log Report.")
        }
    }

    func presentBanner(text: String, symbol: String, tint: Color, target: AppTab?, hideOn: AppTab?, seconds: Double) {
        let item = FieldBanner(
            text: text,
            symbol: symbol,
            tint: tint,
            target: target,
            hideOn: hideOn,
            until: Date().addingTimeInterval(seconds)
        )
        banner = item
        clearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            if self?.banner?.id == item.id { self?.banner = nil }
        }
        clearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func dismissBanner() {
        clearWork?.cancel()
        banner = nil
    }

    func speak(_ text: String) {
        FieldAudio.configure(recording: siren?.listening ?? false)
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        FieldAudio.speechStarted()
        synth.speak(utterance)
    }
}

// Field mode: dims the screen to save battery on long drives. The old
// brightness comes back when the switch goes off or the app leaves the front.
enum ScreenDim {
    private static var saved: CGFloat?

    static func apply(_ on: Bool) {
        if on {
            if saved == nil { saved = UIScreen.main.brightness }
            let raw = UserDefaults.standard.object(forKey: FieldKeys.dimLevel) as? Double ?? 0.2
            let level = CGFloat(min(0.6, max(0.05, raw)))
            UIScreen.main.brightness = level
        } else {
            restore()
        }
    }

    static func restore() {
        if let old = saved {
            UIScreen.main.brightness = old
            saved = nil
        }
    }
}

// "Getting closer" / "Getting farther" from the RSSI samples of a device.
enum SignalTrend {
    static func text(_ samples: [Int]) -> String {
        guard samples.count >= 8 else { return "Steady" }
        let half = samples.count / 2
        let early = samples.prefix(half).reduce(0, +) / max(1, half)
        let late = samples.suffix(half).reduce(0, +) / max(1, half)
        let diff = late - early
        if diff >= 4 { return "Getting closer" }
        if diff <= -4 { return "Getting farther" }
        return "Steady"
    }

    static func color(_ samples: [Int]) -> Color {
        let t = text(samples)
        if t == "Getting closer" { return Theme.mint }
        if t == "Getting farther" { return Theme.amber }
        return Theme.textSecondary
    }
}

// Free Apple ID builds stop when the signing profile runs out, 7 days after
// each sideload. The profile embedded by Sideloadly carries that exact date;
// the bundle folder's creation date and the first launch after install are
// fallbacks. (On iOS the bundle folder date can read as 1970, so it is only
// used when it looks like a real date.)
enum InstallInfo {
    static let freeDays = 7
    private static let fallbackKey = "installBundleDate"

    // The profile is read once and cached: the Radar tab's check panel asks
    // for these values several times a second while the tab is open.
    private static var expiryLoaded = false
    private static var cachedExpiry: Date?
    // Short (month + day): the pre-drive check row has room for "Dec 31"
    // but not for the year.
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    // The ExpirationDate inside the CMS-wrapped embedded.mobileprovision.
    static func expiryDate() -> Date? {
        if expiryLoaded { return cachedExpiry }
        expiryLoaded = true
        cachedExpiry = loadExpiryDate()
        return cachedExpiry
    }

    private static func loadExpiryDate() -> Date? {
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let data = FileManager.default.contents(atPath: path) else { return nil }
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), options: .backwards),
              end.lowerBound > start.lowerBound else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let obj = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let plist = obj as? [String: Any],
              let exp = plist["ExpirationDate"] as? Date,
              exp.timeIntervalSince1970 > 946684800 else { return nil }   // after 2000
        return exp
    }

    static func installDate() -> Date {
        if let values = try? Bundle.main.bundleURL.resourceValues(forKeys: [.creationDateKey]),
           let created = values.creationDate,
           created.timeIntervalSince1970 > 1577836800 {   // after 2020
            return created
        }
        let defaults = UserDefaults.standard
        if let stamp = defaults.object(forKey: fallbackKey) as? Double {
            return Date(timeIntervalSince1970: stamp)
        }
        let now = Date()
        defaults.set(now.timeIntervalSince1970, forKey: fallbackKey)
        return now
    }

    static func expired(now: Date = Date()) -> Bool {
        if let exp = expiryDate() { return exp <= now }
        return now.timeIntervalSince(installDate()) >= Double(freeDays) * 86400
    }

    static func daysLeft(now: Date = Date()) -> Int {
        if let exp = expiryDate() {
            let left = exp.timeIntervalSince(now)
            if left <= 0 { return 0 }
            return max(1, min(freeDays, Int(ceil(left / 86400))))
        }
        let elapsed = now.timeIntervalSince(installDate())
        let left = freeDays - Int(elapsed / 86400)
        return max(0, min(freeDays, left))
    }

    static func resignText(now: Date = Date()) -> String {
        if expired(now: now) { return "Expired — re-sign now" }
        let left = daysLeft(now: now)
        if left <= 0 { return "Re-sign today" }
        if left == 1 { return "Re-sign in 1 day" }
        return "Re-sign in \(left) days"
    }

    static func resignByText() -> String {
        let date = expiryDate() ?? installDate().addingTimeInterval(Double(freeDays) * 86400)
        return dayFormatter.string(from: date)
    }
}

// Runs while the app is open: checks the battery guard, the tracked-device
// lost alarm and the known-spot reminder, and reads the free storage.
final class FieldMonitor: ObservableObject {
    @Published private(set) var batteryPercent: Int?
    @Published private(set) var batteryCharging = false
    @Published private(set) var lowPowerMode = false
    @Published private(set) var batteryGuardOn = false
    @Published private(set) var freeStorageText = "—"

    private let ble: BleManager
    private let location: LocationManager
    private let area: AreaSightingsStore
    private let wifi: WifiLanScanner
    private let alert: AlertCenter
    private var timer: Timer?
    private var tickCount = 0
    private var nearIds: Set<String> = []
    private var lastReminded: [String: Date] = [:]
    private var trackedSeen: Date?
    private var trackedLostNotified = false
    private var lastStorageWarn = Date.distantPast

    init(ble: BleManager, location: LocationManager, area: AreaSightingsStore, wifi: WifiLanScanner, alert: AlertCenter) {
        self.ble = ble
        self.location = location
        self.area = area
        self.wifi = wifi
        self.alert = alert
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    deinit {
        timer?.invalidate()
    }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        nearIds = []
        trackedSeen = nil
        trackedLostNotified = false
        if batteryGuardOn {
            batteryGuardOn = false
            wifi.setLowPower(false)
        }
    }

    private func tick() {
        tickCount += 1
        let lowMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        if lowPowerMode != lowMode { lowPowerMode = lowMode }

        let level = UIDevice.current.batteryLevel
        let state = UIDevice.current.batteryState
        let pct: Int? = level >= 0 ? Int((level * 100).rounded()) : nil
        if batteryPercent != pct { batteryPercent = pct }
        let charging = state == .charging || state == .full
        if batteryCharging != charging { batteryCharging = charging }

        let guardWanted = UserDefaults.standard.object(forKey: FieldKeys.batteryGuard) as? Bool ?? true
        let weak = (pct ?? 100) <= 20 && !charging
        let guardOn = guardWanted && (weak || lowMode)
        if guardOn != batteryGuardOn {
            batteryGuardOn = guardOn
            wifi.setLowPower(guardOn)
        }

        if tickCount % 10 == 0 { updateStorage() }
        if tickCount % 2 == 0 {
            checkTracked()
            checkKnownSpot()
        }
    }

    private func checkTracked() {
        guard let id = ble.trackedId else {
            trackedSeen = nil
            trackedLostNotified = false
            return
        }
        // Count from the last advert. The device list drops a device 45 s
        // after its last advert, so the list alone would delay the alarm to
        // about 95 s; lastHeard keeps the real advert time.
        if let heard = ble.lastHeardTime(id: id) {
            trackedSeen = heard
            if Date().timeIntervalSince(heard) >= 50 {
                if !trackedLostNotified {
                    trackedLostNotified = true
                    alert.trackedLost(name: ble.trackedName)
                }
            } else if trackedLostNotified {
                trackedLostNotified = false
            }
            return
        }
        guard let seen = trackedSeen, !trackedLostNotified else { return }
        if Date().timeIntervalSince(seen) >= 50 {
            trackedLostNotified = true
            alert.trackedLost(name: ble.trackedName)
        }
    }

    // Known-spot reminder: fires when the phone enters 200 m of a saved
    // sighting; the sighting stays "near" until the phone is more than 350 m
    // away, so the edge of the circle does not re-fire it.
    private func checkKnownSpot() {
        let enabled = UserDefaults.standard.object(forKey: FieldKeys.knownSpot) as? Bool ?? true
        guard enabled, let lat = location.latitude, let lon = location.longitude, !area.sightings.isEmpty else {
            nearIds = []
            return
        }
        let now = Date()
        var nowNear: Set<String> = []
        var keep: Set<String> = []
        for sighting in area.sightings {
            let d = AreaGeo.distance(lat1: lat, lon1: lon, lat2: sighting.lat, lon2: sighting.lon)
            if d <= 200 {
                nowNear.insert(sighting.id)
                if !nearIds.contains(sighting.id) {
                    if let last = lastReminded[sighting.id], now.timeIntervalSince(last) < 600 { continue }
                    lastReminded[sighting.id] = now
                    alert.knownSpot(type: sighting.type, name: sighting.displayName, distance: d)
                }
            } else if d <= 350, nearIds.contains(sighting.id) {
                keep.insert(sighting.id)
            }
        }
        nearIds = nowNear.union(keep)
    }

    private func updateStorage() {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let bytes = values.volumeAvailableCapacityForImportantUsage, bytes > 0 {
            let text = String(format: "%.1f GB free", Double(bytes) / 1_073_741_824.0)
            if freeStorageText != text { freeStorageText = text }
            let now = Date()
            if bytes < 600_000_000, now.timeIntervalSince(lastStorageWarn) > 6 * 3600 {
                lastStorageWarn = now
                alert.storageLow(freeText: text)
            }
        } else if freeStorageText != "—" {
            freeStorageText = "—"
        }
    }
}
