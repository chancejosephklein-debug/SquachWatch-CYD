import Foundation
import CoreBluetooth
import Combine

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

    var onAdvertisement: (([UInt8], Int, Int, [UInt8]) -> Void)?

    private var central: CBCentralManager!
    private var pausedByUser = false
    private var advertTotal = 0
    private var publishTimer: Timer?

    override init() {
        super.init()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: true]
        )
        // CoreBluetooth can deliver many advertisements per second. Count
        // every one for the engine, but refresh the visible counter only a
        // few times per second so SwiftUI does not redraw on every packet.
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
        let payload = AdPayload.build(from: advertisementData)
        if payload.isEmpty { return }
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? false
        let addr = AdPayload.pseudoAddress(peripheral.identifier)
        advertTotal += 1
        onAdvertisement?(addr, rssi, connectable ? 0x00 : 0x03, payload)
    }
}
