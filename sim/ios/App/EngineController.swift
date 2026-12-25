import Foundation
import CoreGraphics
import QuartzCore
import Combine
import UIKit
import os.log

// Firmware Serial lines go to the unified log as public text so they appear in
// Xcode's console and in `pymobiledevice3 syslog live -m SquachWatch` while the
// app runs on the phone. NSLog hides its message as <private> in syslog.
private let squachWatchLog = OSLog(subsystem: "com.squachwatch.iphone", category: "firmware")
private func squachWatchLogSink(_ text: UnsafePointer<CChar>?) {
    guard let text = text else { return }
    os_log("SquachWatch: %{public}@", log: squachWatchLog, type: .default, String(cString: text))
}

struct DemoProfile: Identifiable, Hashable {
    let id: Int
    let type: String
    let label: String
}

// One frame plus its current pixel size. The firmware can rotate the screen
// between 320x240 and 240x320, so the canvas and touch mapping read both from
// the engine instead of assuming a fixed size.
struct EngineFrame {
    let image: CGImage
    let width: Int
    let height: Int
}

// Breaks the CADisplayLink -> target retain cycle.
private final class DisplayLinkProxy: NSObject {
    weak var controller: EngineController?

    @objc func tick(_ link: CADisplayLink) {
        controller?.frameTick(link)
    }
}

// Owns the firmware engine: boots it, ticks the real loop() at 30 Hz on vsync,
// turns its RGB565 frame buffer into a CGImage, and forwards touches and BLE
// input. Frames go out on framePublisher so only the canvas redraws at 30 Hz;
// the rest of the screen only redraws when stateText (or BLE status) changes.
final class EngineController: NSObject, ObservableObject {
    @Published private(set) var stateText: String = "BOOT"

    let catalog: [DemoProfile]
    // Look tab choices, in firmware index order.
    let characters: [String]
    let outfits: [String]
    let framePublisher = PassthroughSubject<EngineFrame, Never>()
    // Called on the main thread when the firmware screen changes (the field
    // callouts listen for ALERT / WATCH_ALERT here).
    var onScreenChange: ((String) -> Void)?
    // Called on the main thread just before the Diagnostics demo trigger
    // posts its fake detection, so its alert is logged as test data.
    var onDemoTrigger: (() -> Void)?
    private(set) var currentFrame: EngineFrame?
    private let alertFeedback = UINotificationFeedbackGenerator()
    private let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private let linkProxy = DisplayLinkProxy()
    private var displayLink: CADisplayLink?
    private var lastStepTime: CFTimeInterval = 0

    override init() {
        let fm = FileManager.default
        let appSupport = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        let documents = (try? fm.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        let nvsPath = appSupport.appendingPathComponent("SquachWatch/nvs", isDirectory: true).path
        let logsPath = documents.appendingPathComponent("SquachWatch-Logs", isDirectory: true).path

        sqw_ios_set_log_sink(squachWatchLogSink)
        sqw_ios_set_paths(nvsPath, logsPath)
        sqw_ios_boot()
        self.catalog = EngineController.loadCatalog()
        self.characters = EngineController.loadNames(sqw_ios_chars())
        self.outfits = EngineController.loadNames(sqw_ios_outfits())

        // Put the saved look on before the first frame is shown: YETI in his
        // TUXEDO (index 22) unless the Look tab stored another pick.
        let defaults = UserDefaults.standard
        let savedChar = defaults.object(forKey: "lookChar") as? Int ?? 0
        let savedOutfit = defaults.object(forKey: "lookOutfit") as? Int ?? 22
        let savedSeasonal = defaults.object(forKey: "lookSeasonal") as? Bool ?? true
        _ = sqw_ios_set_char(Int32(savedChar))
        _ = sqw_ios_set_outfit(Int32(savedOutfit))
        _ = sqw_ios_set_seasonal(savedSeasonal ? 1 : 0)

        super.init()

        self.stateText = String(cString: sqw_ios_state())
        alertFeedback.prepare()
        refreshFrame()

        linkProxy.controller = self
        let link = CADisplayLink(
            target: linkProxy,
            selector: #selector(DisplayLinkProxy.tick(_:))
        )
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: 30,
            maximum: 60,
            preferred: 60
        )
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    deinit {
        displayLink?.invalidate()
    }

    private static func loadCatalog() -> [DemoProfile] {
        guard let raw = sqw_ios_catalog() else { return [] }
        let json = String(cString: raw)
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let rows = object as? [Any] else {
            return []
        }
        var out: [DemoProfile] = []
        for case let row as [Any] in rows {
            guard row.count >= 3,
                  let number = row[0] as? NSNumber,
                  let type = row[1] as? String,
                  let label = row[2] as? String else { continue }
            out.append(DemoProfile(id: number.intValue, type: type, label: label))
        }
        return out
    }

    // [[name, selected], ...] from the look lists -> names in index order.
    private static func loadNames(_ raw: UnsafePointer<CChar>?) -> [String] {
        guard let raw = raw else { return [] }
        let json = String(cString: raw)
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let rows = object as? [Any] else {
            return []
        }
        var out: [String] = []
        for case let row as [Any] in rows {
            guard let name = row.first as? String else { continue }
            out.append(name)
        }
        return out
    }

    // Paces the firmware at 30 steps per second on display vsync. After a
    // pause (for example, returning from the background) it restarts cleanly
    // instead of trying to catch up.
    fileprivate func frameTick(_ link: CADisplayLink) {
        let now = link.timestamp
        if lastStepTime == 0 {
            lastStepTime = now
            return
        }
        let interval = 1.0 / 30.0
        guard now - lastStepTime >= interval - 0.002 else { return }
        lastStepTime += interval
        if now - lastStepTime > interval * 2 {
            lastStepTime = now
        }
        step()
    }

    private func step() {
        sqw_ios_tick()
        refreshFrame()
        let current = String(cString: sqw_ios_state())
        if current != stateText {
            stateText = current
            // The device has a speaker. On iPhone the alert gets a vibration,
            // unless quiet hours are on or the match was a known device.
            if current == "ALERT" || current == "WATCH_ALERT" {
                if !AlertGate.hapticSuppressed() {
                    alertFeedback.notificationOccurred(.warning)
                }
            }
            onScreenChange?(current)
        }
    }

    private func refreshFrame() {
        guard let ptr = sqw_ios_rgba() else { return }
        let size = Int(sqw_ios_rgba_size())
        let w = Int(sqw_ios_width())
        let h = Int(sqw_ios_height())
        guard w > 0, h > 0, size == w * h * 4 else { return }
        let data = Data(bytes: ptr, count: size)
        guard let provider = CGDataProvider(data: data as CFData) else { return }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let image = CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: w * 4,
            space: rgbColorSpace,
            bitmapInfo: info,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else { return }
        let update = EngineFrame(image: image, width: w, height: h)
        currentFrame = update
        framePublisher.send(update)
    }

    // phase: 0 finger down, 1 drag move, 2 finger up.
    // A tap must be seen by at least one loop() while down and one while up,
    // so down and up each advance one immediate tick (the PC app does D/S/U/S).
    func touch(phase: Int, x: Int, y: Int) {
        // Read the live size: the firmware can rotate to 240x320.
        let w = max(1, Int(sqw_ios_width()))
        let h = max(1, Int(sqw_ios_height()))
        let cx = Int32(max(0, min(w - 1, x)))
        let cy = Int32(max(0, min(h - 1, y)))
        sqw_ios_touch(Int32(phase), cx, cy)
        if phase == 0 || phase == 2 {
            step()
        }
    }

    func trigger(profile: Int, rssi: Int) {
        onDemoTrigger?()
        _ = sqw_ios_demo(String(profile), Int32(rssi))
        step()
    }

    func setLocation(lat: Double, lon: Double, accuracy: Double, epoch: Int64) {
        _ = sqw_ios_set_location(lat, lon, accuracy, epoch)
    }

    // One device the Wi-Fi scan found on the joined network, into the scan
    // session file that is being written now. The engine ignores it when no
    // scan is active.
    func noteWifiScan(_ device: WifiLanDevice) {
        let epoch = Int64(Date().timeIntervalSince1970)
        _ = sqw_ios_scan_wifi(epoch, device.ip, device.name, device.kind, device.type, device.vendor,
                              device.conf, device.heading, device.model, device.services, device.evidence)
    }

    // ---- Look tab ----
    func setCharacter(_ index: Int) {
        _ = sqw_ios_set_char(Int32(index))
        step()
    }

    func setOutfit(_ index: Int) {
        _ = sqw_ios_set_outfit(Int32(index))
        step()
    }

    func setSeasonal(_ on: Bool) {
        _ = sqw_ios_set_seasonal(on ? 1 : 0)
        step()
    }

    // Bring the firmware to CLEAR so the preview (and the Watch tab) shows
    // the character rather than whatever screen was open.
    func showClear() {
        sqw_ios_show_clear()
        step()
    }

    func feedBle(addr: [UInt8], rssi: Int, advType: Int, payload: [UInt8]) {
        guard addr.count == 6, !payload.isEmpty else { return }
        addr.withUnsafeBufferPointer { addrBuf in
            payload.withUnsafeBufferPointer { payloadBuf in
                guard let a = addrBuf.baseAddress, let p = payloadBuf.baseAddress else { return }
                _ = sqw_ios_feed_ble(a, 1, Int32(rssi), Int32(advType), p, Int32(payload.count))
            }
        }
    }
}
