import SwiftUI

// v20 Drive mode: one big screen for the car. Starting it saves the current
// choices, then turns on Spoken alerts, Surveillance types only, Dim screen
// and the battery guard. Ending it (or closing the screen) restores the earlier
// choices. Bluetooth, Wi-Fi and microphone capture still stop when the app is
// not in front; the footer says so.
struct DriveModeView: View {
    @ObservedObject private var ble: BleManager
    @ObservedObject private var siren: SirenDetector
    @ObservedObject private var sirenLog: SirenLogStore
    @ObservedObject private var monitor: FieldMonitor
    @ObservedObject private var known: KnownDevicesStore
    @ObservedObject private var wifi: WifiLanScanner
    let onExit: () -> Void

    @AppStorage(FieldKeys.speech) private var speechOn = true
    @AppStorage(FieldKeys.surveillanceOnly) private var surveillanceOnly = false
    @AppStorage(FieldKeys.dim) private var dimScreen = false
    @AppStorage(FieldKeys.batteryGuard) private var batteryGuard = true

    @State private var prevSpeech = true
    @State private var prevSurveillance = false
    @State private var prevDim = false
    @State private var prevGuard = true
    @State private var applied = false
    @State private var restored = false
    @State private var started = Date()
    @State private var now = Date()

    init(model: AppModel, onExit: @escaping () -> Void) {
        _ble = ObservedObject(wrappedValue: model.ble)
        _siren = ObservedObject(wrappedValue: model.siren)
        _sirenLog = ObservedObject(wrappedValue: model.sirenLog)
        _monitor = ObservedObject(wrappedValue: model.monitor)
        _known = ObservedObject(wrappedValue: model.known)
        _wifi = ObservedObject(wrappedValue: model.wifiLan)
        self.onExit = onExit
    }

    private var flagged: [BleDevice] {
        ble.devices
            .filter { $0.match != nil && !known.isKnown($0) }
            .sorted { $0.rssi > $1.rssi }
    }

    private var knownNearby: Int {
        ble.devices.filter { $0.match != nil && known.isKnown($0) }.count
    }

    private var elapsedText: String {
        let s = max(0, Int(now.timeIntervalSince(started)))
        if s >= 3600 {
            return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    var body: some View {
        ZStack {
            AppBackground()
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("DRIVE MODE")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(1.0)
                            .foregroundColor(Theme.mint)
                        Text(elapsedText)
                            .font(.system(size: 32, weight: .bold, design: .monospaced))
                            .foregroundColor(.white)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    Button {
                        finish()
                    } label: {
                        Label("End drive", systemImage: "xmark")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(Theme.onAlert)
                            .padding(.horizontal, 16)
                            .frame(height: 46)
                            .background(Theme.coral, in: Capsule())
                    }
                    .buttonStyle(PressButtonStyle())
                    .accessibilityLabel("End drive mode")
                }

                Panel {
                    ReadoutStrip(items: [
                        Metric(
                            label: "Bluetooth",
                            value: ble.poweredOn ? (ble.scanning ? "Scanning" : "Paused") : "Off",
                            tint: ble.scanning ? Theme.mint : (ble.poweredOn ? Theme.amber : Theme.coral)
                        ),
                        Metric(label: "Flagged", value: "\(flagged.count)", tint: flagged.isEmpty ? .white : Theme.mint),
                        Metric(label: "Adverts", value: ble.poweredOn ? ble.adverts.formatted() : "—"),
                        Metric(label: "Sirens", value: "\(sirenLog.todayCount)", tint: sirenLog.todayCount > 0 ? Theme.coral : .white),
                    ])
                    .padding(.vertical, 14)
                }

                Panel {
                    VStack(alignment: .leading, spacing: 6) {
                        PanelLabel("Strongest flagged nearby")
                        if let d = flagged.first {
                            Text(d.name.isEmpty ? (d.match?.title ?? d.match?.type ?? "Flagged device") : d.name)
                                .font(.system(size: 26, weight: .bold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                            Text("\(d.match?.type ?? "") · \(d.rssi) dBm · \(SignalTrend.text(d.signalHistory))")
                                .font(.subheadline.monospacedDigit())
                                .foregroundColor(Theme.mint)
                        } else {
                            Text(ble.poweredOn ? "No flagged devices in range right now." : "Bluetooth is not scanning.")
                                .font(.headline.weight(.semibold))
                                .foregroundColor(Theme.textSecondary)
                        }
                        if knownNearby > 0 {
                            Text("\(knownNearby) known device\(knownNearby == 1 ? "" : "s") nearby left out.")
                                .font(.caption)
                                .foregroundColor(Theme.textTertiary)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Panel {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(siren.detected ? "Siren detected · \(siren.pattern)" : (siren.listening ? "Listening for sirens" : "Siren radar off"))
                                .font(.headline.weight(.bold))
                                .foregroundColor(siren.detected ? Theme.coral : .white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(siren.listening
                                 ? "\(Int(siren.levelDb.rounded())) dB · \(siren.toneHz) Hz · loudness only"
                                 : "Tap Listen to use the microphone. It runs only while this screen is open.")
                                .font(.footnote.monospacedDigit())
                                .foregroundColor(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6)
                        Button {
                            siren.toggle()
                        } label: {
                            Label(siren.listening ? "Stop" : "Listen", systemImage: siren.listening ? "stop.fill" : "mic.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(siren.listening ? Theme.onWarm : Theme.onAccent)
                                .padding(.horizontal, 16)
                                .frame(height: 46)
                                .background(siren.listening ? Theme.amber : Theme.mint, in: Capsule())
                        }
                        .buttonStyle(PressButtonStyle())
                        .accessibilityLabel(siren.listening ? "Stop listening for sirens" : "Listen for sirens")
                    }
                    .padding(14)
                }

                Panel {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Wi-Fi on this network")
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(Theme.textSecondary)
                            Text(wifi.onWifi ? "\(wifi.devices.count) hosts · \(wifi.devices.filter { $0.flagged }.count) flagged" : "Not on Wi-Fi")
                                .font(.subheadline.monospacedDigit())
                                .foregroundColor(.white)
                            Text("Battery \(monitor.batteryPercent.map { "\($0)%" } ?? "—")\(monitor.batteryCharging ? " · charging" : "") · \(monitor.freeStorageText) free")
                                .font(.caption.monospacedDigit())
                                .foregroundColor(Theme.textTertiary)
                        }
                        Spacer(minLength: 6)
                    }
                    .padding(14)
                }

                Spacer(minLength: 2)

                HStack(spacing: 10) {
                    Button {
                        ble.toggleScan()
                    } label: {
                        Label(ble.scanning ? "Pause scan" : "Resume scan", systemImage: ble.scanning ? "pause.fill" : "play.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
                    }
                    .buttonStyle(PressButtonStyle())
                    .accessibilityLabel(ble.scanning ? "Pause Bluetooth scanning" : "Resume Bluetooth scanning")
                    Button {
                        finish()
                    } label: {
                        Label("End drive", systemImage: "stop.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(Theme.onAlert)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .background(Theme.coral, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(PressButtonStyle())
                    .accessibilityLabel("End drive mode and restore settings")
                }

                Text("Drive mode turns on Spoken alerts, Surveillance types only, Dim screen and the battery guard, and restores your earlier choices when you end it. iPhone stops Bluetooth, Wi-Fi and microphone capture while the app is not in front.")
                    .font(.footnote)
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .padding(.top, 6)
        }
        .onAppear { applyDriveSettings() }
        .onDisappear { restoreIfNeeded() }
        .task {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func applyDriveSettings() {
        guard !applied else { return }
        applied = true
        prevSpeech = speechOn
        prevSurveillance = surveillanceOnly
        prevDim = dimScreen
        prevGuard = batteryGuard
        speechOn = true
        surveillanceOnly = true
        dimScreen = true
        batteryGuard = true
        ScreenDim.apply(true)
        AuditLog.write("Drive mode started")
    }

    private func finish() {
        restoreIfNeeded()
        onExit()
    }

    private func restoreIfNeeded() {
        guard applied, !restored else { return }
        restored = true
        speechOn = prevSpeech
        surveillanceOnly = prevSurveillance
        dimScreen = prevDim
        batteryGuard = prevGuard
        ScreenDim.apply(prevDim)
        if siren.listening { siren.stop() }
        let seconds = Int(Date().timeIntervalSince(started))
        AuditLog.write("Drive mode ended after \(CoverageReport.duration(Double(seconds)))")
    }
}
