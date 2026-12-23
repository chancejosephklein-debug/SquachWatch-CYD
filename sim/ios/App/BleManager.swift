import Foundation
import CoreBluetooth
import Combine

// A device heard in the scan, kept in a small table so the Signals tab can
// show what is nearby under a readable name and a category.
struct BleDevice: Identifiable, Equatable {
    let id: String            // printable private address, e.g. "C0:11:22:33:44:55"
    var name: String          // advertised name, or "" when none was sent
    var category: DeviceCategory
    var rssi: Int
    var seen: Date
    var adverts: Int
}

// What a thing probably is, from its advertised name and advert. The same idea
// as the watch's BY KIND list: the name is the best clue an iPhone gets,
// because iOS hides the real Bluetooth address and most maker data.
enum DeviceCategory: String, CaseIterable, Identifiable {
    case trackers = "Trackers"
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
    case other = "Other"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .trackers: return "tag.fill"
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

    static func classify(_ name: String, hasAppleFindMy: Bool = false) -> DeviceCategory {
        if hasAppleFindMy { return .trackers }
        let tokens = name.lowercased()
            .split { !($0.isLetter || $0.isNumber) }
            .map(String.init)
        guard !tokens.isEmpty else { return .other }
        for (category, keys) in words {
            for token in tokens {
                let bare = token.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789"))
                if keys.contains(token) || (bare.count >= 3 && keys.contains(bare)) {
                    return category
                }
            }
        }
        return .other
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
    // Devices heard in the last 45 seconds, strongest first.
    @Published private(set) var devices: [BleDevice] = []

    var onAdvertisement: (([UInt8], Int, Int, [UInt8]) -> Void)?

    private var central: CBCentralManager!
    private var pausedByUser = false
    private var advertTotal = 0
    private var publishTimer: Timer?
    private var deviceTable: [String: BleDevice] = [:]

    override init() {
        super.init()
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
        let cutoff = Date().addingTimeInterval(-45)
        let live = deviceTable.filter { $0.value.seen >= cutoff }
        if live.count != deviceTable.count {
            deviceTable = live
        }
        let sorted = live.values.sorted { $0.rssi > $1.rssi }
        if sorted != devices {
            devices = sorted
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
            poweredOn = false
            scanning = false
            needsSettings = true
            stateText = "Bluetooth is off. Turn it on in Settings."
        case .unauthorized:
            poweredOn = false
            scanning = false
            needsSettings = true
            stateText = "Bluetooth permission is off. Allow it in Settings."
        case .unsupported:
            poweredOn = false
            scanning = false
            needsSettings = false
            stateText = "This iPhone does not support Bluetooth LE."
        case .resetting:
            poweredOn = false
            scanning = false
            needsSettings = false
            stateText = "Bluetooth is restarting..."
        case .unknown:
            poweredOn = false
            scanning = false
            needsSettings = false
            stateText = "Waiting for Bluetooth..."
        @unknown default:
            poweredOn = false
            scanning = false
            needsSettings = false
            stateText = "Bluetooth state is unknown."
        }
    }

    func startScan() {
        guard poweredOn else { return }
        central.stopScan()
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
        scanning = true
    }

    func stopScan() {
        central.stopScan()
        scanning = false
    }

    func toggleScan() {
        if scanning {
            pausedByUser = true
            stopScan()
        } else {
            pausedByUser = false
            startScan()
        }
    }

    // Leaving the foreground stops scanning; returning restarts it only if the
    // user did not pause it with the button.
    func handleScenePhase(active: Bool) {
        guard poweredOn else { return }
        if active {
            if !pausedByUser {
                startScan()
            }
        } else {
            central.stopScan()
            scanning = false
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
        var device = deviceTable[id] ?? BleDevice(id: id, name: name, category: .other, rssi: rssi, seen: Date(), adverts: 0)
        if !name.isEmpty { device.name = name }
        device.rssi = rssi
        device.seen = Date()
        device.adverts += 1
        device.category = DeviceCategory.classify(device.name, hasAppleFindMy: findMy)
        deviceTable[id] = device

        onAdvertisement?(addr, rssi, connectable ? 0x00 : 0x03, payload)
    }
}
