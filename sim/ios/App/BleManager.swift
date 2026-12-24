import Foundation
import CoreBluetooth
import Combine
import UIKit

// What the firmware's BLE signature tables call this advert: the same match a
// Log tab row gets (type code, device page heading, vendor label and grade).
struct BleMatch: Equatable {
    let type: String    // "FLOCK", "AXON", "META", "SKIMMER", "AIRTAG", ...
    var title: String   // device page heading: "FLOCK BLE", "RAY-BAN META", "HC-05 MODULE", ...
    var vendor: String  // vendor label the log row carries: "Flock-BLE", "RayBanMeta", "Axon-BWC", ...
    var conf: String    // "HIGH CONF", "MED CONF" or "LOW CONF"
}

// One advert's reading from sqw_ios_classify_ble(): the match (if any), the
// raw-scan shape hint ("(iPhone?)", "(audio?)"...), its kind category
// ("PHONES", "AUDIO", "TVS"...) and the manufacturer company ID with the
// firmware's name for it ("0x004C" / "Apple").
struct BleAdvertInfo: Equatable {
    var match: BleMatch?
    var hint: String
    var kindCategory: String
    var mfgId: String
    var mfgName: String
}

// The raw advert fields the scan log keeps: manufacturer data and the service
// lists, formatted once per unique advert payload.
struct BleAdvertDetail: Equatable {
    var mfgHex: String
    var services: String
    var serviceData: String
}

// A device heard in the scan, kept in a small table so the Signals tab can
// show what is nearby under a readable name and a category.
struct BleDevice: Identifiable, Equatable {
    let id: String            // printable private address, e.g. "C0:11:22:33:44:55"
    var name: String          // advertised name, or "" when none was sent
    var category: DeviceCategory
    var rssi: Int
    var seen: Date
    var adverts: Int
    var firstSeen: Date
    var bestRssi: Int
    // One RSSI sample per publish tick (0.4 s) while the device is heard,
    // newest last, at most 30 samples (about 12 seconds). For the detail card.
    var signalHistory: [Int]
    // Set when the advert matched the firmware's device tables (FLOCK, AXON,
    // META, SKIMMER...); nil for everything else. The category is then the
    // match's type.
    var match: BleMatch?
    // Raw-scan shape hint from the advert ("(iPhone?)", "(Android?)", ...).
    var hint: String
    // Advert fields kept for the classification explanation and fingerprint.
    var mfgId: String = ""
    var mfgName: String = ""
    var servicesText: String = ""

    // Kind, shape hint when there is one, and the private address. A matched
    // device shows its type label on its own line instead, so the hint is
    // left out there.
    var categoryLine: String {
        let h = (match == nil && !hint.isEmpty && hint != "(unnamed)") ? " \(hint)" : ""
        return "\(category.rawValue)\(h) · \(id)"
    }
}

// What a thing is. The first group is what the firmware's own signature tables
// matched on the advert (the same labels the Log tab shows). The second group
// is the kind read from the device name or the shape of the advert (the
// watch's rawBleKindOf): an unnamed iPhone sends Apple's Nearby Info frame, so
// its hint is "(iPhone?)" and it lands under Phones.
enum DeviceCategory: String, CaseIterable, Identifiable {
    case flock = "FLOCK"
    case axon = "AXON"
    case meta = "META"
    case skimmer = "SKIMMER"
    case raven = "RAVEN"
    case alpr = "ALPR"
    case drone = "DRONE"
    case camera = "CAMERA"
    case ring = "RING"
    case hacker = "HACKER"
    case listener = "LISTENER"
    case ibeacon = "IBEACON"
    case airtag = "AIRTAG"
    case samsungTag = "SAMSUNG_TAG"
    case googleTag = "GOOGLE_TAG"
    case tile = "TILE"
    case phones = "Phones"
    case audio = "Audio"
    case tv = "TV"
    case mic = "Mic"
    case bed = "Bed"
    case wearables = "Wearables"
    case computers = "Computers"
    case toys = "Toys"
    case home = "Home"
    case cars = "Cars"
    case trackers = "Trackers"
    case other = "Other"

    var id: String { rawValue }

    // True for the firmware detection types (FLOCK, AXON, META...); false for
    // the name/shape kinds (Phones, Audio, TV...).
    var isMatchedType: Bool { DeviceCategory(typeCode: rawValue) != nil }

    // The label for a type code from sqw_ios_classify_ble(), or nil for a
    // code that is not a BLE-matchable detection type.
    init?(typeCode: String) {
        switch typeCode {
        case "FLOCK": self = .flock
        case "AXON": self = .axon
        case "META": self = .meta
        case "SKIMMER": self = .skimmer
        case "RAVEN": self = .raven
        case "ALPR": self = .alpr
        case "DRONE": self = .drone
        case "CAMERA": self = .camera
        case "RING": self = .ring
        case "HACKER": self = .hacker
        case "LISTENER": self = .listener
        case "IBEACON": self = .ibeacon
        case "AIRTAG": self = .airtag
        case "SAMSUNG_TAG": self = .samsungTag
        case "GOOGLE_TAG": self = .googleTag
        case "TILE": self = .tile
        default: return nil
        }
    }

    var symbol: String {
        switch self {
        case .flock: return "camera.fill"
        case .axon: return "video.fill"
        case .meta: return "eyeglasses"
        case .skimmer: return "creditcard.fill"
        case .raven: return "waveform"
        case .alpr: return "camera.viewfinder"
        case .drone: return "airplane"
        case .camera: return "camera.fill"
        case .ring: return "bell.fill"
        case .hacker: return "wrench.and.screwdriver.fill"
        case .listener: return "speaker.wave.2.fill"
        case .ibeacon: return "dot.radiowaves.left.and.right"
        case .airtag, .samsungTag, .googleTag, .tile, .trackers: return "tag.fill"
        case .phones: return "iphone"
        case .audio: return "headphones"
        case .tv: return "tv"
        case .mic: return "mic.fill"
        case .bed: return "bed.double.fill"
        case .wearables: return "applewatch"
        case .computers: return "laptopcomputer"
        case .toys: return "gamecontroller.fill"
        case .home: return "house.fill"
        case .cars: return "car.fill"
        case .other: return "questionmark.circle"
        }
    }

    // Checked in this order, so "Samsung TV" is a TV and not a phone, and
    // "Galaxy Buds2" is audio and not a phone. Whole words only, with a
    // trailing model number ignored ("Buds2", "Watch6", "iPhone15").
    private static let words: [(DeviceCategory, [String])] = [
        (.trackers, ["airtag", "airtags", "tile", "smarttag", "chipolo", "tracker", "trackers", "findmy"]),
        (.tv, ["tv", "television", "bravia", "roku", "chromecast", "firetv", "appletv", "smarttv", "vizio", "hisense", "sanyo", "sharp", "philips"]),
        (.mic, ["mic", "mics", "microphone", "microphones", "rode", "saramonic", "wirelessmic"]),
        (.bed, ["bed", "beds", "sleepnumber", "eightsleep", "sleep"]),
        (.audio, ["airpods", "buds", "earbuds", "headphones", "headset", "speaker", "speakers", "soundbar", "sonos", "bose", "jbl", "beats", "soundcore", "echo", "homepod", "marshall", "audio", "sennheiser", "megaboom"]),
        (.wearables, ["watch", "band", "fitbit", "garmin", "whoop", "ring", "polar", "amazfit"]),
        (.computers, ["macbook", "mac", "imac", "ipad", "pc", "laptop", "keyboard", "mouse", "logitech", "surface", "thinkpad", "computer", "desktop", "lenovo", "asus", "acer"]),
        (.toys, ["dji", "drone", "dualsense", "dualshock", "controller", "gamepad", "xbox", "switch", "toy", "toys", "rc", "mini", "lego", "sphero", "anki"]),
        (.cars, ["tesla", "car", "cars", "auto", "bmw", "ford", "toyota", "honda", "chevy", "audi", "vw", "kia", "hyundai", "subaru", "mazda", "volvo", "nissan", "jeep", "vehicle"]),
        (.home, ["hue", "bulb", "bulbs", "lamp", "lamps", "plug", "plugs", "thermostat", "nest", "tuya", "home", "smarthome", "switchbot", "ecobee", "wyze", "tapo", "kasa", "sonoff", "shelly"]),
        (.phones, ["iphone", "galaxy", "pixel", "android", "phone", "oneplus", "xiaomi", "redmi", "motorola", "moto", "huawei", "oppo", "vivo", "samsung"]),
    ]

    // Name first (whole words), then the advert-shape hint and category from
    // sqw_ios_classify_ble() when the name said nothing.
    static func classify(_ name: String, hint: String = "", kindCategory: String = "", hasAppleFindMy: Bool = false) -> DeviceCategory {
        if hasAppleFindMy { return .trackers }
        let tokens = name.lowercased()
            .split { !($0.isLetter || $0.isNumber) }
            .map(String.init)
        if !tokens.isEmpty {
            for (category, keys) in words {
                for token in tokens {
                    let bare = token.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789"))
                    if keys.contains(token) || (bare.count >= 3 && keys.contains(bare)) {
                        return category
                    }
                }
            }
        }
        // Samsung's company ID covers Galaxy phones, Buds, tags and TVs; the
        // raw scan calls it "(Samsung?)". A device named Buds or TV was
        // already sorted by its name above, so what is left is a phone.
        if hint == "(Samsung?)" { return .phones }
        switch kindCategory {
        case "PHONES": return .phones
        case "AUDIO": return .audio
        case "TVS": return .tv
        case "MICS": return .mic
        case "BEDS": return .bed
        case "WEARABLE": return .wearables
        case "COMPUTERS": return .computers
        case "TOYS": return .toys
        case "HOME": return .home
        case "CARS": return .cars
        default: return .other
        }
    }
}

// Calls the firmware's BLE matcher through the C bridge. The JSON is small:
// {"type","title","vendor","conf","hint","cat"}.
enum BleClassifier {
    static func classify(_ payload: [UInt8]) -> BleAdvertInfo {
        let empty = BleAdvertInfo(match: nil, hint: "", kindCategory: "", mfgId: "", mfgName: "")
        guard !payload.isEmpty else { return empty }
        let raw = payload.withUnsafeBufferPointer { buf -> UnsafePointer<CChar>? in
            guard let base = buf.baseAddress else { return nil }
            return sqw_ios_classify_ble(base, Int32(buf.count))
        }
        guard let raw = raw else { return empty }
        let json = String(cString: raw)
        guard let data = json.data(using: .utf8),
              let row = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return empty
        }
        let type = row["type"] as? String ?? ""
        var match: BleMatch?
        if !type.isEmpty {
            match = BleMatch(
                type: type,
                title: row["title"] as? String ?? "",
                vendor: row["vendor"] as? String ?? "",
                conf: row["conf"] as? String ?? ""
            )
        }
        return BleAdvertInfo(
            match: match,
            hint: row["hint"] as? String ?? "",
            kindCategory: row["cat"] as? String ?? "",
            mfgId: row["mfg"] as? String ?? "",
            mfgName: row["mfgName"] as? String ?? ""
        )
    }
}

// CoreBluetooth scanner. Advertisements go straight to EngineController on the
// main queue; the C++ engine runs on that same thread, so no extra locking is
// needed around the firmware callbacks.
final class BleManager: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published private(set) var stateText = "Starting Bluetooth..."
    @Published private(set) var poweredOn = false
    @Published private(set) var scanning = false
    @Published private(set) var adverts = 0
    // True when iOS turned Bluetooth off or denied permission, so the screen
    // can offer a Settings button.
    @Published private(set) var needsSettings = false
    // Devices heard in the last 45 seconds. Typed devices (FLOCK, AXON, META,
    // ...) first, then the rest; each group keeps its row order.
    @Published private(set) var devices: [BleDevice] = []
    // The device the user asked to track. The iPhone vibrates when it hears
    // this device close (trackPulseRssi or stronger), at most every 2 s.
    @Published private(set) var trackedId: String?
    // Name of the tracked device, kept in settings, so the Signals tab can
    // still name it while it is out of range or after a relaunch.
    @Published private(set) var trackedName = ""
    // Last time each device id was heard (main thread only). Kept after a
    // device drops out of `devices` at 45 s, so the tracked-device lost alarm
    // can count 50 s from the last advert instead of from the list window.
    private var lastHeard: [String: Date] = [:]
    // Time of the latest advertisement (main thread only).
    private(set) var lastAdvertDate: Date?
    // Number of nearby devices that carry a firmware signature match.
    var classifiedCount: Int { devices.filter { $0.match != nil }.count }

    // Main thread only.
    func lastHeardTime(id: String) -> Date? { lastHeard[id] }

    static let trackPulseRssi = -65
    private static let trackedDefaultsKey = "trackedBleId"
    private static let trackedNameKey = "trackedBleName"
    private let trackFeedback = UINotificationFeedbackGenerator()
    private var lastTrackPulse = Date.distantPast

    var onAdvertisement: (([UInt8], Int, Int, [UInt8]) -> Void)?
    // The phone's current position for the scan log (lat, lon, accuracy in
    // metres), or nil when there is no fix. Set by ContentView from
    // LocationManager.
    var fixProvider: (() -> (lat: Double, lon: Double, acc: Double)?)?
    // Called on the main thread when a matched device (FLOCK, AXON, META,
    // SKIMMER...) is heard with a position fix, for the area list. At most one
    // call per device every 2.5 s.
    var onFlagged: ((BleDevice, (lat: Double, lon: Double, acc: Double)) -> Void)?
    // Called on the main thread when a device matches the firmware tables (at
    // most once per device every 2.5 s), so the next alert can be spoken.
    var onMatch: ((BleMatch, BleDevice) -> Void)?

    private var central: CBCentralManager!
    private var pausedByUser = false
    private var advertTotal = 0
    private var publishTimer: Timer?
    private var deviceTable: [String: BleDevice] = [:]
    // Row order of the visible list, so rows stay put between a device
    // arriving and leaving (see publishAdvertCount).
    private var orderedIds: [String] = []
    // Latest advert reading and log fields per device, kept with the advert
    // bytes they came from so the matcher and hex formatting run again only
    // when the advert changes.
    private var advertCache: [String: (payload: [UInt8], info: BleAdvertInfo, detail: BleAdvertDetail)] = [:]
    // Last time each matched device was passed to onFlagged, so a device that
    // advertises many times a second notes its area sighting only now and then.
    private var lastFlaggedNote: [String: Date] = [:]
    private var lastMatchNote: [String: Date] = [:]

    override init() {
        super.init()
        trackedId = UserDefaults.standard.string(forKey: BleManager.trackedDefaultsKey)
        trackedName = UserDefaults.standard.string(forKey: BleManager.trackedNameKey) ?? ""
        trackFeedback.prepare()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: true]
        )
        // CoreBluetooth can deliver many advertisements per second. Count
        // every one for the engine, but refresh the visible counter and the
        // device list only a few times per second so SwiftUI does not redraw
        // on every packet.
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.publishAdvertCount()
        }
        RunLoop.main.add(timer, forMode: .common)
        publishTimer = timer
    }

    deinit {
        publishTimer?.invalidate()
    }

    private func publishAdvertCount() {
        if adverts != advertTotal {
            adverts = advertTotal
        }
        // Drop devices not heard for 45 seconds: they have moved out of range.
        let now = Date()
        let cutoff = now.addingTimeInterval(-45)
        var live: [String: BleDevice] = [:]
        for (id, var device) in deviceTable where device.seen >= cutoff {
            // One sample per tick while it is heard, for the signal graph.
            if now.timeIntervalSince(device.seen) < 2.0 {
                device.signalHistory.append(device.rssi)
                if device.signalHistory.count > 30 {
                    device.signalHistory.removeFirst(device.signalHistory.count - 30)
                }
            }
            live[id] = device
        }
        deviceTable = live
        advertCache = advertCache.filter { live[$0.key] != nil }
        lastFlaggedNote = lastFlaggedNote.filter { live[$0.key] != nil }
        lastMatchNote = lastMatchNote.filter { live[$0.key] != nil }
        lastHeard = lastHeard.filter { now.timeIntervalSince($0.value) < 600 }
        let sorted = live.values.sorted { $0.rssi > $1.rssi }
        var byId: [String: BleDevice] = [:]
        for device in sorted { byId[device.id] = device }
        // Rows keep their place while a device stays in range, so rows do not
        // jump under a finger while the list is read or tapped. Devices that
        // leave drop out; new ones join at the end (strongest first among
        // themselves). The first fill after the list was empty is sorted by
        // signal. RSSI values and the graph still update every tick.
        let known = Set(orderedIds)
        var next = orderedIds.filter { byId[$0] != nil }
        for device in sorted where !known.contains(device.id) {
            next.append(device.id)
        }
        // Typed devices sit at the top of the list, so a catch is in view at
        // once while driving; each group keeps its order.
        next = next.filter { byId[$0]?.match != nil } + next.filter { byId[$0]?.match == nil }
        orderedIds = next
        let visible = next.compactMap { byId[$0] }
        if visible != devices {
            devices = visible
        }
        // Keep the saved name of the tracked device current while it is in
        // range (a device tracked by an older build has no saved name yet).
        if let id = trackedId, let tracked = byId[id], !tracked.name.isEmpty, tracked.name != trackedName {
            trackedName = tracked.name
            UserDefaults.standard.set(tracked.name, forKey: BleManager.trackedNameKey)
        }
    }

    // Main thread only (device detail card).
    func toggleTrack(_ id: String, name: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if trackedId == id {
            trackedId = nil
            trackedName = ""
            UserDefaults.standard.removeObject(forKey: BleManager.trackedDefaultsKey)
            UserDefaults.standard.removeObject(forKey: BleManager.trackedNameKey)
        } else {
            trackedId = id
            trackedName = name
            UserDefaults.standard.set(id, forKey: BleManager.trackedDefaultsKey)
            UserDefaults.standard.set(name, forKey: BleManager.trackedNameKey)
            lastTrackPulse = Date.distantPast
            trackFeedback.prepare()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            poweredOn = true
            needsSettings = false
            pausedByUser = false
            stateText = "Bluetooth is ready"
            startScan()
        case .poweredOff:
            stopScanSession("bluetooth_off")
            poweredOn = false
            needsSettings = true
            stateText = "Bluetooth is off. Turn it on in Settings."
        case .unauthorized:
            stopScanSession("permission")
            poweredOn = false
            needsSettings = true
            stateText = "Bluetooth permission is off. Allow it in Settings."
        case .unsupported:
            stopScanSession("bluetooth_off")
            poweredOn = false
            needsSettings = false
            stateText = "This iPhone does not support Bluetooth LE."
        case .resetting:
            stopScanSession("bluetooth_reset")
            poweredOn = false
            needsSettings = false
            stateText = "Bluetooth is restarting..."
        case .unknown:
            stopScanSession("bluetooth_off")
            poweredOn = false
            needsSettings = false
            stateText = "Waiting for Bluetooth..."
        @unknown default:
            stopScanSession("bluetooth_off")
            poweredOn = false
            needsSettings = false
            stateText = "Bluetooth state is unknown."
        }
    }

    func startScan() {
        guard poweredOn, !scanning else { return }
        central.stopScan()
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
        scanning = true
        // One scan log file per scan session: it opens when scanning starts
        // and closes when scanning stops (pause, background, Bluetooth off).
        _ = sqw_ios_scan_begin(Int64(Date().timeIntervalSince1970))
    }

    // Stops CoreBluetooth and closes the scan session file; reason is written
    // into the file's "# end_reason" line.
    private func stopScanSession(_ reason: String) {
        central.stopScan()
        scanning = false
        _ = sqw_ios_scan_end(Int64(Date().timeIntervalSince1970), reason)
    }

    func stopScan() {
        stopScanSession("stopped")
    }

    func toggleScan() {
        if scanning {
            pausedByUser = true
            stopScanSession("paused")
        } else {
            pausedByUser = false
            startScan()
        }
    }

    // Entering the background stops scanning (iOS does not let an app scan
    // freely there); returning to the foreground restarts it unless the user
    // paused it with the button. The short inactive state in between -- the
    // app switcher, Control Center, a system alert -- keeps the scan running
    // and the scan session open.
    func handleScenePhase(active: Bool, background: Bool) {
        guard poweredOn else { return }
        if background {
            stopScanSession("background")
        } else if active, !pausedByUser {
            startScan()
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssi = RSSI.intValue
        if rssi == 127 || rssi == 0 { return }
        // The name can come in the advertisement itself or in the scan
        // response; when neither has one, CoreBluetooth's cached name is the
        // last chance to show what the thing is called.
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        let name = localName.isEmpty ? (peripheral.name ?? "") : localName
        let payload = AdPayload.build(from: advertisementData, fallbackName: name)
        if payload.isEmpty { return }
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? false
        // TX power in dBm, or 128 when the advert gave none (the scan log
        // takes 128.. as "no value").
        let txPower = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue
        let tx = (txPower != nil && txPower! >= -127 && txPower! <= 127) ? txPower! : 128
        let addr = AdPayload.pseudoAddress(peripheral.identifier)
        advertTotal += 1

        // Apple's Find My block (company 0x004C, type 0x12) is how an AirTag
        // or a Find My tag looks before it is set up.
        var findMy = false
        if let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, mfg.count >= 3 {
            let company = UInt16(mfg[0]) | (UInt16(mfg[1]) << 8)
            if company == 0x004C && mfg[2] == 0x12 { findMy = true }
        }
        let id = addr.reversed().map { String(format: "%02X", $0) }.joined(separator: ":")
        let now = Date()
        var device = deviceTable[id] ?? BleDevice(
            id: id, name: name, category: .other, rssi: rssi, seen: now, adverts: 0,
            firstSeen: now, bestRssi: rssi, signalHistory: [rssi], match: nil, hint: ""
        )
        if !name.isEmpty { device.name = name }
        device.rssi = rssi
        device.seen = now
        device.adverts += 1
        device.bestRssi = max(device.bestRssi, rssi)

        // Ask the firmware's signature tables what this advert is. Re-run only
        // when the advert bytes change (the scan response adds a name, etc.).
        let info: BleAdvertInfo
        let detail: BleAdvertDetail
        if let cached = advertCache[id], cached.payload == payload {
            info = cached.info
            detail = cached.detail
        } else {
            info = BleClassifier.classify(payload)
            detail = BleManager.advertDetail(advertisementData)
            advertCache[id] = (payload, info, detail)
        }
        // A match, once found, is kept: a later advert without the field that
        // matched does not take the label away.
        if let match = info.match { device.match = match }
        if device.match == nil { device.hint = info.hint }
        if !info.mfgId.isEmpty {
            device.mfgId = info.mfgId
            device.mfgName = info.mfgName
        }
        if device.servicesText.isEmpty, !detail.services.isEmpty {
            device.servicesText = detail.services
        }
        if let match = device.match, let cat = DeviceCategory(typeCode: match.type) {
            device.category = cat
        } else {
            device.category = DeviceCategory.classify(
                device.name,
                hint: info.hint,
                kindCategory: info.kindCategory,
                hasAppleFindMy: findMy
            )
        }
        deviceTable[id] = device
        lastHeard[id] = now
        lastAdvertDate = now

        // A match tells the field callouts what was heard, so the alert
        // screen that follows can be read out loud.
        if let match = device.match {
            let last = lastMatchNote[id] ?? .distantPast
            if now.timeIntervalSince(last) >= 2.5 {
                lastMatchNote[id] = now
                onMatch?(match, device)
            }
        }

        // Every advert goes into the open scan session file, matched or not,
        // with the phone's position when there is a fix.
        let fix = fixProvider?()

        // A flagged device with a fix goes into the area list: a new sighting
        // at this place, or an update of the one already saved here.
        if device.match != nil, let fix = fix, !(fix.lat == 0 && fix.lon == 0) {
            let last = lastFlaggedNote[id] ?? .distantPast
            if now.timeIntervalSince(last) >= 2.5 {
                lastFlaggedNote[id] = now
                onFlagged?(device, fix)
            }
        }
        // Light scan files (Radar tab / Report storage): names, types, signal
        // and positions stay; the payload hex is left out to keep files small.
        let light = UserDefaults.standard.bool(forKey: FieldKeys.lightLog)
        payload.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            _ = sqw_ios_scan_note(
                Int64(now.timeIntervalSince1970),
                id, device.name, Int32(rssi),
                device.category.rawValue,
                device.match?.type ?? "", device.match?.vendor ?? "",
                device.match?.conf ?? "", device.match?.title ?? "",
                device.hint, info.kindCategory,
                connectable ? 1 : 0, Int32(tx),
                info.mfgId, info.mfgName,
                light ? "" : detail.mfgHex,
                light ? "" : detail.services,
                light ? "" : detail.serviceData,
                base, light ? 0 : Int32(buf.count),
                fix?.lat ?? 0, fix?.lon ?? 0, fix?.acc ?? 0
            )
        }

        // Track: vibrate when the chosen device is heard close, at most once
        // every two seconds so the phone does not buzz without pause. This
        // delegate runs on the main queue (the manager was made on .main).
        if id == trackedId, rssi >= BleManager.trackPulseRssi, now.timeIntervalSince(lastTrackPulse) >= 2.0 {
            lastTrackPulse = now
            trackFeedback.notificationOccurred(.success)
            trackFeedback.prepare()
        }

        onAdvertisement?(addr, rssi, connectable ? 0x00 : 0x03, payload)
    }

    // The advert fields the scan log keeps: manufacturer data and the service
    // lists, formatted once per unique advert payload.
    private static func advertDetail(_ data: [String: Any]) -> BleAdvertDetail {
        var mfgHex = ""
        if let mfg = data[CBAdvertisementDataManufacturerDataKey] as? Data {
            mfgHex = hexText(mfg)
        }
        var services: [String] = []
        if let ids = data[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            services.append(contentsOf: ids.map(uuidText))
        }
        if let ids = data[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] {
            services.append(contentsOf: ids.map(uuidText))
        }
        var serviceData = ""
        if let dict = data[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            let pairs: [(String, String)] = dict.map { (uuidText($0.key), hexText($0.value)) }
            serviceData = pairs
                .sorted { $0.0 < $1.0 }
                .map { "\($0.0)=\($0.1)" }
                .joined(separator: ";")
        }
        return BleAdvertDetail(
            mfgHex: mfgHex,
            services: services.joined(separator: ";"),
            serviceData: serviceData
        )
    }

    private static func hexText(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    // "0x180F" for a 16-bit (or 32-bit) UUID, the full string for a 128-bit one.
    private static func uuidText(_ id: CBUUID) -> String {
        let n = id.data.count
        if n == 2 || n == 4 { return "0x" + id.uuidString }
        return id.uuidString
    }
}
