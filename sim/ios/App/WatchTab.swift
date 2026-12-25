import SwiftUI

// Watch tab: the live firmware display with a Full Screen button and the
// field status board (the live state of every iPhone subsystem Squatcher
// uses), then the Wi-Fi scan of the network this iPhone is joined to. It
// watches the engine state, the BLE scanner, the location manager, the field
// monitor, the Wi-Fi scanner and the history store.
struct WatchTab: View {
    @ObservedObject private var engine: EngineController
    @ObservedObject private var ble: BleManager
    @ObservedObject private var location: LocationManager
    @ObservedObject private var monitor: FieldMonitor
    @ObservedObject private var wifi: WifiLanScanner
    @ObservedObject private var store: ObservationStore
    @ObservedObject private var coverage: CoverageTracker
    private let screen: CGSize
    private let active: Bool
    private let onFullScreen: () -> Void

    @AppStorage(FieldKeys.watchExpanded) private var expanded = true
    @AppStorage(FieldKeys.speech) private var speechOn = true
    @AppStorage(FieldKeys.sirenCallout) private var sirenCallout = true

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .medium
        return f
    }()

    init(model: AppModel, screen: CGSize, active: Bool, onFullScreen: @escaping () -> Void) {
        _engine = ObservedObject(wrappedValue: model.engine)
        _ble = ObservedObject(wrappedValue: model.ble)
        _location = ObservedObject(wrappedValue: model.location)
        _monitor = ObservedObject(wrappedValue: model.monitor)
        _wifi = ObservedObject(wrappedValue: model.wifiLan)
        _store = ObservedObject(wrappedValue: model.store)
        _coverage = ObservedObject(wrappedValue: model.coverage)
        self.screen = screen
        self.active = active
        self.onFullScreen = onFullScreen
    }

    private enum BleMode {
        case scanning
        case paused
        case off
        case unavailable
    }

    var body: some View {
        let width = min(max(1, screen.width - 32), 500)
        let canvasMaxHeight = max(170, min(340, screen.height * 0.40))
        PageScroll {
            header
            display(width: width, canvasMaxHeight: canvasMaxHeight)
            fieldStatus
            // Wi-Fi scan of the network this iPhone is joined to, on the same
            // tab as the live Bluetooth display. It runs with every scan.
            WatchWifiCard(wifi: wifi)
        }
    }

    // MARK: Header

    // Brand row: the eye mark, the app name, the firmware version and the
    // live firmware screen state. The same type sizes as PageHeader on the
    // other tabs.
    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image("EyeMark")
                .resizable()
                .scaledToFill()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Theme.stroke, lineWidth: 1)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Squatcher")
                    .font(.system(size: 32, weight: .bold))
                    .tracking(-0.5)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("SquatchWatch \(AppInfo.firmware) · \(AppInfo.version) \(AppInfo.codename)")
                    .font(.caption.weight(.medium))
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            SettingsGearButton()
            StatusChip(text: displayState, color: stateColor)
                .accessibilityLabel("Firmware screen: \(displayState)")
        }
        .padding(.top, 2)
    }

    // MARK: Display

    private func display(width: CGFloat, canvasMaxHeight: CGFloat) -> some View {
        VStack(spacing: 10) {
            DisplayBezel {
                EngineCanvas(
                    engine: engine,
                    maxWidth: width - 12,
                    maxHeight: canvasMaxHeight - 12,
                    active: active
                )
            }

            Button {
                onFullScreen()
            } label: {
                Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.mint)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(Theme.mint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Theme.mint.opacity(0.25), lineWidth: 1)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle())
            .accessibilityHint("Shows only the Squatch display. Tap Exit to come back.")
        }
    }

    // MARK: Field status

    // One card for the whole iPhone subsystem state. The readout strip holds
    // the three live instruments (Bluetooth, adverts, location). The expanded
    // rows cover what the strip does not show: Wi-Fi, logging and alerts,
    // power and storage, and the free Apple ID signing clock.
    private var fieldStatus: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: 8) {
                SectionHeader(icon: "gauge.with.dots.needle.50percent", tint: Theme.sky, title: "Field status")
                SmallButton(
                    title: expanded ? "Compact" : "Expand",
                    systemImage: expanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical",
                    tint: Theme.sky
                ) {
                    expanded.toggle()
                }
                .accessibilityLabel(expanded ? "Compact the field status" : "Expand the field status")
            }
            Panel {
                ReadoutStrip(items: [
                    Metric(label: "Bluetooth", value: bleValue, tint: bleTint),
                    Metric(label: "Adverts", value: ble.poweredOn ? ble.adverts.formatted() : "—"),
                    Metric(label: "Location", value: locationValue, tint: locationTint),
                ])
                .padding(.vertical, 12)
                if expanded {
                    RowDivider()
                    radioLine
                    RowDivider()
                    wifiStatusRow
                    RowDivider()
                    loggingRow
                    RowDivider()
                    powerRow
                    RowDivider()
                    signingRow
                    RowDivider()
                    coverageRow
                }
            }
            NoteText(expanded
                ? "Live iPhone state. Bluetooth, Wi-Fi, location and listening pause when Squatcher is in the background."
                : "Bluetooth, adverts and location at a glance. Tap Expand for Wi-Fi, alerts, power and signing.")
        }
    }

    // v20: what Squatcher actually ran this session, with the gaps named.
    private var coverageRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            PanelLabel("Coverage this session")
            ForEach(Array(CoverageReport.lines(coverage.snapshot).enumerated()), id: \.offset) { item in
                Text(item.element)
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 10)
    }

    // One line under the readouts: how the Bluetooth table is filling.
    private var radioLine: some View {
        Text(radioLineText)
            .font(.caption2.monospacedDigit())
            .foregroundColor(Theme.textSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, Metrics.rowPadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var radioLineText: String {
        guard ble.poweredOn else { return ble.stateText }
        let last = ble.lastAdvertDate.map { "last \(WatchTab.clockFormatter.string(from: $0))" } ?? "no advert yet"
        return "\(ble.devices.count) groups · \(ble.classifiedCount) classified · \(last)"
    }

    private var wifiStatusRow: some View {
        let color: Color = wifi.isScanning ? Theme.amber : (wifi.onWifi ? Theme.sky : Theme.textTertiary)
        let value: String
        if wifi.isScanning {
            value = "Scanning"
        } else if wifi.onWifi {
            value = "Idle"
        } else {
            value = "Offline"
        }
        let flagged = wifi.devices.filter { $0.flagged }.count
        var detail = "\(wifi.networkText) · \(wifi.devices.count) hosts · \(flagged) flagged"
        if wifi.isScanning, !wifi.progressText.isEmpty {
            detail += " · \(wifi.progressText)"
        } else if let last = wifi.lastScan {
            detail += " · last scan \(WatchTab.clockFormatter.string(from: last))"
        }
        return StatusRow(color: color, title: "Wi-Fi scan", value: value, detail: detail)
    }

    private var loggingRow: some View {
        let color: Color = ble.scanning ? Theme.mint : Theme.amber
        let value = ble.scanning ? "Scan file open" : "No open scan"
        let speech = speechOn ? "speech on" : "speech off"
        let callout = sirenCallout ? "siren callout on" : "siren callout off"
        let history = store.ready ? "history ready" : "history starting"
        return StatusRow(color: color, title: "Logging & alerts", value: value, detail: "\(speech) · \(callout) · \(history)")
    }

    private var powerRow: some View {
        let pct = monitor.batteryPercent.map { "\($0)%" } ?? "—"
        let charging = monitor.batteryCharging ? " · Charging" : ""
        let color: Color = monitor.batteryGuardOn ? Theme.amber : Theme.mint
        let guardText = monitor.batteryGuardOn ? "Battery guard on" : "Battery guard off"
        return StatusRow(
            color: color,
            title: "Battery & storage",
            value: pct + charging,
            detail: "\(guardText) · Low Power Mode \(monitor.lowPowerMode ? "on" : "off") · \(monitor.freeStorageText)"
        )
    }

    private var signingRow: some View {
        let days = InstallInfo.daysLeft()
        let color: Color = days <= 1 ? Theme.coral : (days <= 2 ? Theme.amber : Theme.mint)
        let detail = "by \(InstallInfo.resignByText()) · Squatcher \(AppInfo.short) (\(AppInfo.version)) · \(store.stats.observations) stored observations · schema v\(store.stats.schemaVersion)"
        return StatusRow(color: color, title: "Free Apple ID build", value: InstallInfo.resignText(), detail: detail)
    }

    // MARK: State

    private var bleMode: BleMode {
        if ble.poweredOn { return ble.scanning ? .scanning : .paused }
        return ble.needsSettings ? .off : .unavailable
    }

    private var bleValue: String {
        switch bleMode {
        case .scanning: return "Scanning"
        case .paused: return "Paused"
        case .off: return "Off"
        case .unavailable: return "—"
        }
    }

    // Location readout: the accuracy when there is a fix, else the reason
    // there is none (Denied, or Waiting before the first fix).
    private var locationValue: String {
        if location.fixAvailable { return location.accuracyText }
        if location.needsSettings { return "Denied" }
        return "Waiting"
    }

    private var locationTint: Color {
        if location.needsSettings { return Theme.coral }
        return location.fixAvailable ? Theme.mint : Theme.amber
    }

    private var bleTint: Color {
        switch bleMode {
        case .scanning: return Theme.mint
        case .paused: return Theme.amber
        case .off: return Theme.coral
        case .unavailable: return Theme.textTertiary
        }
    }

    private var displayState: String {
        engine.stateText.replacingOccurrences(of: "_", with: " ")
    }

    private var stateColor: Color {
        let state = engine.stateText.uppercased()
        if state == "ALERT" || state == "WATCH_ALERT" { return Theme.coral }
        if state == "CLEAR" || state == "HUNT" || state == "SENSING" { return Theme.mint }
        return Color.white.opacity(0.7)
    }
}
