import SwiftUI
import UIKit

// The long-lived app objects, created once and handed to the tab views. It
// publishes nothing itself: each tab watches only the stores it shows, so a
// change in one store does not redraw the other four tabs.
final class AppModel: ObservableObject {
    let engine: EngineController
    let ble: BleManager
    let location: LocationManager
    let localNet: LocalNetworkManager
    let wifiLan: WifiLanScanner
    let area: AreaSightingsStore

    init() {
        let engine = EngineController()
        let ble = BleManager()
        ble.onAdvertisement = { addr, rssi, advType, payload in
            engine.feedBle(addr: addr, rssi: rssi, advType: advType, payload: payload)
        }
        let location = LocationManager()
        location.onLocation = { lat, lon, acc, epoch in
            engine.setLocation(lat: lat, lon: lon, accuracy: acc, epoch: epoch)
        }
        // Every advert noted in the scan session log carries the phone's
        // position when there is a fix.
        ble.fixProvider = { location.scanFix }
        // The area list: every flagged Bluetooth device heard with a position
        // fix is saved, so the Signals tab can show them inside a radius.
        let area = AreaSightingsStore()
        ble.onFlagged = { [weak area] device, fix in
            area?.record(device: device, fix: fix)
        }
        // The Wi-Fi scan: every sweep writes its rows into the active scan
        // session file, next to the Bluetooth rows.
        let wifiLan = WifiLanScanner()
        wifiLan.onDevices = { [weak engine] devices in
            for device in devices { engine?.noteWifiScan(device) }
        }
        // The old WiGLE lookup is gone: drop the key it stored.
        UserDefaults.standard.removeObject(forKey: "wigleName")
        UserDefaults.standard.removeObject(forKey: "wigleToken")

        self.engine = engine
        self.ble = ble
        self.location = location
        self.localNet = LocalNetworkManager()
        self.wifiLan = wifiLan
        self.area = area
    }

    // Cold start or return from the app switcher (ContentView.onAppear).
    func start(active: Bool, background: Bool) {
        ble.handleScenePhase(active: active, background: background)
        if active { location.start() } else if background { location.stop() }
        syncWifiScan(appActive: active)
    }

    // Only the background stops the radios; the short inactive state (Control
    // Center, a system alert, the app switcher) keeps both scanning and
    // location running, so a catch there still has coordinates.
    func scenePhaseChanged(_ phase: ScenePhase) {
        ble.handleScenePhase(active: phase == .active, background: phase == .background)
        if phase == .background {
            location.stop()
            area.saveNow()
        } else if phase == .active {
            location.start()
        }
        // Use the phase this callback carries: the scenePhase property can
        // still hold the old value here, and on a cold start the Bluetooth
        // scan begins in the same update as the change to active.
        syncWifiScan(appActive: phase == .active)
    }

    func stop() {
        ble.handleScenePhase(active: false, background: true)
        location.stop()
    }

    // The Wi-Fi scan follows the Bluetooth scan (see WifiLanScanner.sync).
    func syncWifiScan(appActive: Bool? = nil) {
        let active = appActive ?? (UIApplication.shared.applicationState == .active)
        wifiLan.sync(bleScanning: ble.scanning, appActive: active)
    }
}
