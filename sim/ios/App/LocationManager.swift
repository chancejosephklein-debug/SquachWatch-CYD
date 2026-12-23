import Foundation
import CoreLocation
import Combine

// Feeds the iPhone's location into the firmware's existing phone-position path
// (Gnss::phone), the same path used for a squadmate's FIX frame. Detection CSV
// rows, alert cards and Places then get coordinates when location is allowed.
// This works only while the app is in the foreground.
final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var statusText = "Location off"
    // Accuracy of the current fix for the Watch readout ("±3 m"), or "—".
    @Published private(set) var accuracyText = "—"
    @Published private(set) var fixAvailable = false
    // True when iOS denied location, so the screen can offer a Settings button.
    @Published private(set) var needsSettings = false
    // Last valid fix, for lookups on the Signals tab (Wi-Fi database search).
    @Published private(set) var latitude: Double?
    @Published private(set) var longitude: Double?
    // Latest fix for the BLE scan log, or nil without permission or before the
    // first fix. Read by BleManager while it notes an advert.
    private(set) var scanFix: (lat: Double, lon: Double, acc: Double)?

    private let manager = CLLocationManager()
    private var refreshTimer: Timer?
    private var lastFix: (lat: Double, lon: Double, acc: Double, epoch: Int64)?
    var onLocation: ((Double, Double, Double, Int64) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
    }

    deinit {
        refreshTimer?.invalidate()
        manager.stopUpdatingLocation()
    }

    func start() {
        switch manager.authorizationStatus {
        case .notDetermined:
            needsSettings = false
            statusText = "Waiting for location permission"
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            needsSettings = false
            beginUpdates()
        case .denied, .restricted:
            needsSettings = true
            fixAvailable = false
            accuracyText = "—"
            statusText = "Location is off. Allow it in Settings."
        @unknown default:
            statusText = "Location state is unknown."
        }
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        lastFix = nil
        fixAvailable = false
        accuracyText = "—"
        latitude = nil
        longitude = nil
        scanFix = nil
        manager.stopUpdatingLocation()
    }

    private func beginUpdates() {
        needsSettings = false
        statusText = "Finding location..."
        manager.startUpdatingLocation()
        // The firmware writes CSV coordinates only for a fix younger than
        // 5 seconds, so re-send the last fix while active even if CoreLocation
        // gives no new update (for example, while standing still).
        refreshTimer?.invalidate()
        let t = Timer(timeInterval: 4.0, repeats: true) { [weak self] _ in
            self?.sendLastFix()
        }
        RunLoop.main.add(t, forMode: .common)
        refreshTimer = t
    }

    private func sendLastFix() {
        guard let fix = lastFix else { return }
        onLocation?(fix.lat, fix.lon, fix.acc, fix.epoch)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            needsSettings = false
            beginUpdates()
        case .denied, .restricted:
            stop()
            needsSettings = true
            statusText = "Location is off. Allow it in Settings."
        case .notDetermined:
            needsSettings = false
            statusText = "Waiting for location permission"
        @unknown default:
            statusText = "Location state is unknown."
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        let lat = loc.coordinate.latitude
        let lon = loc.coordinate.longitude
        let acc = loc.horizontalAccuracy
        let epoch = Int64(loc.timestamp.timeIntervalSince1970)
        lastFix = (lat, lon, acc, epoch)
        scanFix = (lat, lon, acc)
        fixAvailable = true
        latitude = lat
        longitude = lon
        sendLastFix()
        let next = String(format: "%.5f, %.5f  (±%.0f m)", lat, lon, acc)
        if next != statusText {
            statusText = next
        }
        let nextAccuracy = String(format: "±%.0f m", acc)
        if nextAccuracy != accuracyText {
            accuracyText = nextAccuracy
        }
    }
}
