import SwiftUI
import Combine
import UIKit

// Radar tab: the field hub. A siren listener (iPhone microphone) and a scope
// for nearby flagged Bluetooth devices, plus the field controls (spoken
// callouts, dim screen, battery guard, known spots, tracked-device alarm) and
// a pre-drive check. Rings show signal strength and loudness only: iPhone
// gives apps no direction for Bluetooth or sound.
struct RadarTab: View {
    @ObservedObject private var ble: BleManager
    @ObservedObject private var location: LocationManager
    @ObservedObject private var wifi: WifiLanScanner
    @ObservedObject private var siren: SirenDetector
    @ObservedObject private var sirenLog: SirenLogStore
    @ObservedObject private var monitor: FieldMonitor
    @ObservedObject private var store: ObservationStore
    private let onOpenTester: () -> Void

    @AppStorage(FieldKeys.speech) private var speechOn = true
    @AppStorage(FieldKeys.surveillanceOnly) private var surveillanceOnly = false
    @AppStorage(FieldKeys.sirenCallout) private var sirenCallout = true
    @AppStorage(FieldKeys.dim) private var dimScreen = false
    @AppStorage(FieldKeys.batteryGuard) private var batteryGuard = true
    @AppStorage(FieldKeys.knownSpot) private var knownSpot = true
    @AppStorage(FieldKeys.trackLost) private var trackLost = true
    @AppStorage(FieldKeys.sirenSensitivity) private var sensitivityRaw = "normal"

    init(model: AppModel, onOpenTester: @escaping () -> Void) {
        _ble = ObservedObject(wrappedValue: model.ble)
        _location = ObservedObject(wrappedValue: model.location)
        _wifi = ObservedObject(wrappedValue: model.wifiLan)
        _siren = ObservedObject(wrappedValue: model.siren)
        _sirenLog = ObservedObject(wrappedValue: model.sirenLog)
        _monitor = ObservedObject(wrappedValue: model.monitor)
        _store = ObservedObject(wrappedValue: model.store)
        self.onOpenTester = onOpenTester
    }

    private var sensitivity: SirenSensitivity { SirenSensitivity.from(sensitivityRaw) }

    private var flaggedNearby: [BleDevice] {
        ble.devices.filter { $0.match != nil }
    }

    var body: some View {
        PageScroll {
            PageHeader(title: "Radar", subtitle: "Siren listening and nearby flagged signals.") {
                SmallButton(title: "Tester", systemImage: "bolt.fill", tint: Theme.amber) {
                    onOpenTester()
                }
                .accessibilityLabel("Open the Tester to fake a detection")
            }
            sirenCard
            sirenEventsCard
            blipCard
            controlsPanel
            checkPanel
            NoteText("Rings show signal strength and loudness, not direction. iPhone gives apps no direction for Bluetooth or sound.")
        }
        .onAppear {
            sirenLog.refreshToday()
            siren.reloadSensitivity()
        }
        .onDisappear { siren.stop() }
    }

    // MARK: Siren radar

    private var sirenColor: Color {
        if siren.detected { return Theme.coral }
        return siren.listening ? Theme.mint : Theme.textTertiary
    }

    private var sirenTitle: String {
        if siren.detected { return "Siren detected · \(siren.pattern)" }
        if siren.permissionDenied { return "Microphone is off" }
        return siren.listening ? "Listening for sirens" : "Siren radar is off"
    }

    private var sirenSubtitle: String {
        if siren.listening {
            return "Level \(Int(siren.levelDb.rounded())) dB · \(siren.proximity) · \(siren.trend) · tone \(siren.toneHz) Hz"
        }
        if siren.permissionDenied { return "Allow the microphone in Settings, then tap Listen." }
        return "Tap Listen. The microphone runs only while this tab is open."
    }

    private var sirenCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(
                icon: "light.beacon.max.fill",
                tint: siren.detected ? Theme.coral : Theme.mint,
                title: "Siren radar",
                trailing: sirenLog.todayCount > 0 ? "\(sirenLog.todayCount) today" : nil
            )
            Panel {
                SirenScopeView(siren: siren)
                    .frame(height: 232)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                DotRow(color: sirenColor, title: sirenTitle, subtitle: sirenSubtitle, digits: true) {
                    SmallButton(
                        title: siren.listening ? "Stop" : "Listen",
                        systemImage: siren.listening ? "stop.fill" : "mic.fill",
                        tint: siren.listening ? Theme.amber : Theme.mint
                    ) {
                        siren.toggle()
                    }
                    .accessibilityLabel(siren.listening ? "Stop listening for sirens" : "Listen for sirens")
                }
                if siren.permissionDenied {
                    RowDivider()
                    HStack(spacing: 10) {
                        Text("Microphone access is off. Allow it to listen for sirens.")
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        SmallButton(title: "Settings", systemImage: "gearshape.fill", tint: Theme.sky) {
                            openSettings()
                        }
                    }
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 10)
                }
                RowDivider()
                sirenMeasurements
            }
            NoteText("Listens through the iPhone microphone for wailing, yelp and hi-lo siren tones. Reads loudness only (no direction) and can be fooled by music, alarms or voices. Listening runs only while the Radar tab is open; siren events are saved in SquachWatch-Logs.")
        }
    }

    // Measured audio evidence behind the current decision: the pattern, the
    // heuristic confidence, the window length and the tone swing.
    private var sirenMeasurements: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(siren.detected ? "CLASSIFICATION" : "ANALYSIS")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.7)
                    .foregroundColor(Theme.textTertiary)
                Spacer(minLength: 6)
                Text("Sensitivity \(siren.sensitivityTitle)")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(Theme.textSecondary)
            }
            Text(measureText)
                .font(.caption.monospacedDigit())
                .foregroundColor(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 10)
    }

    private var measureText: String {
        if siren.detected, !siren.qualityText.isEmpty {
            return "\(siren.pattern) · \(siren.qualityText)"
        }
        return "A tone in 400–2400 Hz must hold near 1 s and move at least 90 Hz. Confidence is a heuristic score, not a probability. Loudness and tone only: no direction, no distance."
    }

    // Today's classified siren events, newest first, read from today's siren
    // log file.
    private var sirenEventsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(
                icon: "list.bullet",
                tint: Theme.coral,
                title: "Recent siren events",
                trailing: sirenLog.todayEvents.isEmpty ? nil : "\(sirenLog.todayEvents.count) today"
            )
            if sirenLog.todayEvents.isEmpty {
                EmptyStateCard(
                    icon: "light.beacon.max.fill",
                    title: "No siren events today",
                    text: "A classified siren appears here with its time, pattern, duration and peak level.",
                    tint: Theme.coral
                )
            } else {
                Panel {
                    ForEach(Array(sirenLog.todayEvents.prefix(6).enumerated()), id: \.element.id) { item in
                        if item.offset > 0 { RowDivider() }
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(item.element.pattern) · \(String(format: "%.1f", item.element.duration)) s")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.white)
                                Text("\(SirenLogStore.clock(item.element.start)) · peak \(Int(item.element.peakDb.rounded())) dBFS · \(item.element.proximity)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 6)
                            Text("CLASSIFIED TONE")
                                .font(.system(size: 9, weight: .heavy))
                                .tracking(0.3)
                                .foregroundColor(Theme.coral)
                        }
                        .padding(.horizontal, Metrics.rowPadding)
                        .padding(.vertical, 10)
                    }
                }
                NoteText("Each row is a tone the heuristic classified as a siren. Check the sound yourself before you act on it.")
            }
        }
    }

    // MARK: Flagged Bluetooth scope

    private var blipCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(
                icon: "dot.radiowaves.left.and.right",
                tint: Theme.mint,
                title: "Flagged Bluetooth nearby",
                trailing: flaggedNearby.isEmpty ? nil : "\(flaggedNearby.count)"
            )
            Panel {
                FlaggedScopeView(devices: flaggedNearby, trackedId: ble.trackedId)
                    .frame(height: 206)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                if flaggedNearby.isEmpty {
                    Text(ble.poweredOn ? "No flagged devices in range right now." : "Bluetooth is not scanning.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .padding(.horizontal, Metrics.rowPadding)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(flaggedNearby.prefix(4))) { device in
                        RowDivider()
                        HStack(spacing: 9) {
                            ScanCategoryBadge(category: device.category.rawValue, matched: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name.isEmpty ? (device.match?.title ?? "Flagged device") : device.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text("\(device.rssi) dBm · \(SignalTrend.text(device.signalHistory))\(ble.trackedId == device.id ? " · tracked" : "")")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(Theme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            Text(proximityWord(device.rssi))
                                .font(.caption.weight(.semibold))
                                .foregroundColor(device.rssi >= -65 ? Theme.mint : (device.rssi >= -80 ? Theme.amber : Theme.textSecondary))
                        }
                        .padding(.horizontal, Metrics.rowPadding)
                        .padding(.vertical, 9)
                    }
                }
            }
            NoteText("Each blip is a flagged Bluetooth device in range. Its ring comes from signal strength (dBm); iPhone gives no direction for Bluetooth. The pane lists the strongest four.")
        }
    }

    private func proximityWord(_ rssi: Int) -> String {
        if rssi >= -60 { return "Very close" }
        if rssi >= -72 { return "Close" }
        if rssi >= -85 { return "Near" }
        return "Far"
    }

    // MARK: Field controls

    private var controlsPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "slider.horizontal.3", tint: Theme.sky, title: "Field controls")
            Panel {
                VStack(alignment: .leading, spacing: 8) {
                    Text("SIREN SENSITIVITY")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Theme.textSecondary)
                        .tracking(0.8)
                    HStack(spacing: 8) {
                        ForEach(SirenSensitivity.allCases) { option in
                            SelectChip(title: option.title, selected: sensitivity == option) {
                                sensitivityRaw = option.rawValue
                                siren.reloadSensitivity()
                            }
                        }
                    }
                    Text(sensitivity.detail)
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.top, 12)
                .padding(.bottom, 4)
                RowDivider()
                toggleRow("Spoken alerts", "Read alerts out loud while you drive.", isOn: $speechOn)
                RowDivider()
                toggleRow("Surveillance types only", "Call out FLOCK, AXON, ALPR, CAMERA, RING and the other surveillance types; tags and beacons stay quiet.", isOn: $surveillanceOnly)
                RowDivider()
                toggleRow("Siren callout", "Vibrate and speak when a siren tone is heard.", isOn: $sirenCallout)
                RowDivider()
                toggleRow("Dim screen", "Dims the display to save battery on long drives. It turns back on when you leave the app.", isOn: $dimScreen)
                RowDivider()
                toggleRow("Battery guard", "Stops automatic Wi-Fi sweeps at 20% or less while not charging, and in Low Power Mode. The Scan button still works.", isOn: $batteryGuard)
                RowDivider()
                toggleRow("Known-spot reminder", "Vibrates and shows a banner when you come within 200 m of a saved area sighting.", isOn: $knownSpot)
                RowDivider()
                toggleRow("Tracked-device lost alarm", "Vibrates and shows a banner when the tracked device is out of range for 50 seconds.", isOn: $trackLost)
            }
        }
    }

    private func toggleRow(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Text(detail)
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Theme.mint)
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 11)
    }

    // MARK: Pre-drive check

    private var batteryText: String {
        var parts: [String] = []
        if let pct = monitor.batteryPercent {
            parts.append("\(pct)%")
        } else {
            parts.append("—")
        }
        if monitor.batteryCharging { parts.append("charging") }
        if monitor.lowPowerMode { parts.append("Low Power Mode") }
        if monitor.batteryGuardOn { parts.append("Wi-Fi sweeps paused") }
        return parts.joined(separator: " · ")
    }

    private var batteryColor: Color {
        if monitor.batteryGuardOn { return Theme.amber }
        if let pct = monitor.batteryPercent, pct <= 20, !monitor.batteryCharging { return Theme.coral }
        return Theme.mint
    }

    private var checkPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "checklist", tint: Theme.mint, title: "Pre-drive check")
            Panel {
                checkRow(
                    color: ble.poweredOn ? (ble.scanning ? Theme.mint : Theme.amber) : Theme.coral,
                    title: "Bluetooth",
                    value: ble.poweredOn
                        ? (ble.scanning ? "Scanning · \(ble.adverts.formatted()) adverts" : "Paused")
                        : ble.stateText
                )
                RowDivider()
                checkRow(
                    color: location.fixAvailable ? Theme.mint : (location.needsSettings ? Theme.coral : Theme.amber),
                    title: "Location",
                    value: location.statusText
                )
                RowDivider()
                checkRow(
                    color: siren.permissionDenied ? Theme.coral : (siren.listening ? Theme.mint : Theme.textSecondary),
                    title: "Microphone",
                    value: siren.permissionDenied ? "Off · open Settings" : (siren.listening ? "Listening for sirens" : "Off · tap Listen")
                )
                RowDivider()
                checkRow(
                    color: wifi.onWifi ? Theme.mint : Theme.amber,
                    title: "Wi-Fi",
                    value: wifi.onWifi ? wifi.networkText : "Not on Wi-Fi"
                )
                RowDivider()
                checkRow(color: batteryColor, title: "Battery", value: batteryText)
                RowDivider()
                checkRow(color: Theme.sky, title: "Storage", value: monitor.freeStorageText)
                RowDivider()
                checkRow(
                    color: Theme.sky,
                    title: "App & history",
                    value: "Squatcher \(AppInfo.short) · \(store.stats.observations) observations · \(store.stats.profiles) profiles"
                )
                RowDivider()
                checkRow(
                    color: InstallInfo.daysLeft() <= 1 ? Theme.coral : (InstallInfo.daysLeft() <= 2 ? Theme.amber : Theme.mint),
                    title: "Free Apple ID build",
                    value: "\(InstallInfo.resignText()) · by \(InstallInfo.resignByText())"
                )
            }
            NoteText("A free Apple ID build stops working 7 days after each install. Sideload the current IPA again before the date shown.")
        }
    }

    private func checkRow(color: Color, title: String, value: String) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.20))
                    .frame(width: 16, height: 16)
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(value)
                .font(.footnote.monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 11)
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// The round siren scope: rings, a rotating sweep and a ring of spectrum bars
// from the microphone. The centre icon turns coral when a siren tone is held.
struct SirenScopeView: View {
    @ObservedObject var siren: SirenDetector

    private var accent: Color {
        if siren.detected { return Theme.coral }
        return siren.listening ? Theme.mint : Theme.textTertiary
    }

    private var centerLabel: String {
        if siren.detected {
            return "\(siren.pattern.uppercased()) · \(siren.proximity.uppercased())"
        }
        if siren.listening { return "LISTENING" }
        return "OFF"
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let radius = side / 2 - 6
                    for i in 1...4 {
                        let rr = radius * CGFloat(i) / 4
                        let rect = CGRect(x: center.x - rr, y: center.y - rr, width: rr * 2, height: rr * 2)
                        context.stroke(
                            Path(ellipseIn: rect),
                            with: .color(Color.white.opacity(i == 4 ? 0.18 : 0.08)),
                            lineWidth: 1
                        )
                    }
                    var cross = Path()
                    cross.move(to: CGPoint(x: center.x - radius, y: center.y))
                    cross.addLine(to: CGPoint(x: center.x + radius, y: center.y))
                    cross.move(to: CGPoint(x: center.x, y: center.y - radius))
                    cross.addLine(to: CGPoint(x: center.x, y: center.y + radius))
                    context.stroke(cross, with: .color(Color.white.opacity(0.06)), lineWidth: 1)

                    let bars = siren.spectrum
                    if !bars.isEmpty {
                        for (i, v) in bars.enumerated() {
                            let angle = Double(i) / Double(bars.count) * 2.0 * Double.pi - Double.pi / 2
                            let inner = radius * 0.60
                            let outer = inner + (radius * 0.32) * CGFloat(max(0.04, v))
                            var bar = Path()
                            bar.move(to: CGPoint(x: center.x + CGFloat(cos(angle)) * inner, y: center.y + CGFloat(sin(angle)) * inner))
                            bar.addLine(to: CGPoint(x: center.x + CGFloat(cos(angle)) * outer, y: center.y + CGFloat(sin(angle)) * outer))
                            context.stroke(
                                bar,
                                with: .color(accent.opacity(siren.listening ? 0.85 : 0.28)),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round)
                            )
                        }
                    }
                }
                .opacity(siren.listening ? 1 : 0.5)

                if siren.listening {
                    TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                        let angle = (t.truncatingRemainder(dividingBy: 3.0)) / 3.0 * 360.0
                        AngularGradient(
                            gradient: Gradient(colors: [Color.clear, accent.opacity(0.30)]),
                            center: .center
                        )
                        .frame(width: side - 12, height: side - 12)
                        .clipShape(Circle())
                        .rotationEffect(.degrees(angle))
                    }
                }

                VStack(spacing: 5) {
                    Image(systemName: siren.detected ? "light.beacon.max.fill" : "waveform")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundColor(accent)
                    Text(centerLabel)
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .foregroundColor(siren.detected ? Theme.coral : Theme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if siren.listening {
                        Text("\(Int(siren.levelDb.rounded())) dB · \(siren.toneHz) Hz")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(Theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                .frame(width: side * 0.52)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

// The flagged-device scope: one blip per flagged Bluetooth device in range.
// The radius comes from RSSI (strong signal near the centre); the angle is a
// stable hash of the private ID and is NOT a direction.
struct FlaggedScopeView: View {
    let devices: [BleDevice]
    let trackedId: String?

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let radius = side / 2 - 6
                    for i in 1...4 {
                        let rr = radius * CGFloat(i) / 4
                        let rect = CGRect(x: center.x - rr, y: center.y - rr, width: rr * 2, height: rr * 2)
                        context.stroke(
                            Path(ellipseIn: rect),
                            with: .color(Color.white.opacity(i == 4 ? 0.18 : 0.08)),
                            lineWidth: 1
                        )
                    }
                    for device in devices {
                        let dist = FlaggedScopeView.radiusFraction(rssi: device.rssi) * radius
                        let angle = FlaggedScopeView.angle(for: device.id)
                        let point = CGPoint(
                            x: center.x + CGFloat(cos(angle)) * dist,
                            y: center.y + CGFloat(sin(angle)) * dist
                        )
                        let size: CGFloat = device.rssi >= -65 ? 9 : (device.rssi >= -80 ? 7 : 5)
                        let rect = CGRect(x: point.x - size, y: point.y - size, width: size * 2, height: size * 2)
                        let color = trackedId == device.id ? Theme.amber : Theme.mint
                        context.fill(Path(ellipseIn: rect.insetBy(dx: -4, dy: -4)), with: .color(color.opacity(0.20)))
                        context.fill(Path(ellipseIn: rect), with: .color(color))
                        let label = device.match?.type ?? ""
                        if !label.isEmpty {
                            context.draw(
                                Text(label).font(.system(size: 9, weight: .bold)),
                                at: CGPoint(x: point.x, y: point.y - size - 9)
                            )
                        }
                    }
                }

                if !devices.isEmpty {
                    TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                        let angle = (t.truncatingRemainder(dividingBy: 3.0)) / 3.0 * 360.0
                        AngularGradient(
                            gradient: Gradient(colors: [Color.clear, Theme.mint.opacity(0.22)]),
                            center: .center
                        )
                        .frame(width: side - 12, height: side - 12)
                        .clipShape(Circle())
                        .rotationEffect(.degrees(angle))
                    }
                }

                Text(devices.isEmpty ? "No flagged signals" : "\(devices.count) flagged · rings = signal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Theme.textTertiary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Theme.ink.opacity(0.78), in: Capsule())
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    // -35 dBm sits near the centre, -100 dBm at the outer ring.
    static func radiusFraction(rssi: Int) -> CGFloat {
        let clamped = max(-100, min(-35, rssi))
        return 0.14 + 0.86 * CGFloat(-35 - clamped) / 65.0
    }

    // Stable pseudo-angle from the private ID; the same device keeps its place.
    static func angle(for id: String) -> Double {
        var hash: UInt64 = 1469598103934665603
        for byte in id.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return Double(hash % 360) * Double.pi / 180.0
    }
}
