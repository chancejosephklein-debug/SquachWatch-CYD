import SwiftUI

// Watch tab: the live firmware display with a Full Screen button, an
// instrument strip (Bluetooth state, adverts, location accuracy), the field
// status dashboard (what is really operating right now) and the Wi-Fi scan of
// the network this iPhone is joined to. It watches the engine state, the BLE
// scanner, the location manager, the field monitor and the history store.
struct WatchTab: View {
    @ObservedObject private var engine: EngineController
    @ObservedObject private var ble: BleManager
    @ObservedObject private var location: LocationManager
    @ObservedObject private var monitor: FieldMonitor
    @ObservedObject private var wifi: WifiLanScanner
    @ObservedObject private var store: ObservationStore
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
            readoutStrip
            fieldStatus
            // Wi-Fi scan of the network this iPhone is joined to, on the same
            // tab as the live Bluetooth display. It runs with every scan.
            WatchWifiCard(wifi: wifi)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image("EyeMark")
                .resizable()
                .scaledToFill()
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Theme.stroke, lineWidth: 1)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Squatcher")
                    .font(.system(size: 30, weight: .bold))
                    .tracking(-0.5)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("Firmware \(AppInfo.firmware) · \(AppInfo.short) \(AppInfo.codename)")
                    .font(.caption.weight(.medium))
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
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
                    .frame(height: 44)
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

    // MARK: Readout strip

    private var readoutStrip: some View {
        Panel {
            HStack(spacing: 0) {
                Readout(value: bleValue, label: "Bluetooth", tint: bleTint)
                stripDivider
                Readout(value: ble.poweredOn ? ble.adverts.formatted() : "—", label: "Adverts")
                stripDivider
                Readout(value: location.accuracyText, label: "Location")
            }
            .padding(.vertical, 12)
        }
    }

    private var stripDivider: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: 1, height: 26)
    }

    // MARK: Field status

    private var fieldStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionHeader(icon: "gauge.with.dots.needle.50percent", tint: Theme.sky, title: "Field status", trailing: expanded ? nil : "Compact")
                SmallButton(
                    title: expanded ? "Compact" : "Expand",
                    systemImage: expanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical",
                    tint: Theme.sky
                ) {
                    expanded.toggle()
                }
                .accessibilityLabel(expanded ? "Compact the field status" : "Expand the field status")
            }
            if expanded {
                Panel {
                    bluetoothRow
                    RowDivider()
                    locationStatusRow
                    RowDivider()
                    wifiStatusRow
                    RowDivider()
                    loggingRow
                    RowDivider()
                    powerRow
                    RowDivider()
                    signingRow
                }
            } else {
                Panel {
                    HStack(spacing: 0) {
                        Readout(value: bleValue, label: "Bluetooth", tint: bleTint)
                        stripDivider
                        Readout(value: location.fixAvailable ? location.accuracyText : "—", label: "Location")
                        stripDivider
                        Readout(value: wifi.isScanning ? "Scan" : "\(wifi.devices.count)", label: "Wi-Fi hosts", tint: wifi.isScanning ? Theme.amber : Theme.sky)
                        stripDivider
                        Readout(value: "\(store.stats.observations)", label: "History")
                    }
                    .padding(.vertical, 12)
                }
            }
            NoteText("Every indicator shows the live state of the iPhone. Bluetooth and Wi-Fi scanning, location and sound listening stop when iOS moves Squatcher to the background.")
        }
    }

    private var bluetoothRow: some View {
        let detail: String
        if ble.poweredOn {
            let last = ble.lastAdvertDate.map { "last advert \(WatchTab.clockFormatter.string(from: $0))" } ?? "no advert yet"
            detail = "\(ble.adverts.formatted()) adverts · \(ble.devices.count) groups · \(ble.classifiedCount) classified · \(last)"
        } else {
            detail = ble.stateText
        }
        return StatusRow(color: bleTint, title: "Bluetooth", value: bleValue, detail: detail)
    }

    private var locationStatusRow: some View {
        let color: Color = location.needsSettings ? Theme.coral : (location.fixAvailable ? Theme.mint : Theme.amber)
        let value: String
        if location.fixAvailable {
            value = location.accuracyText
        } else if location.needsSettings {
            value = "Denied"
        } else {
            value = "Waiting"
        }
        let detail = location.fixAvailable
            ? "\(location.statusText) · foreground only"
            : location.statusText
        return StatusRow(color: color, title: "Location", value: value, detail: detail)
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
