import SwiftUI
import UIKit

// The device whose detail card is open (by private ID, so the card keeps
// reading live updates from BleManager while it is open).
private struct DevicePick: Identifiable {
    let id: String
}

// Sort order for the nearby Bluetooth list.
private enum BleSort: String, CaseIterable, Identifiable {
    case signal, frequency, lastSeen, firstSeen, name

    var id: String { rawValue }

    var title: String {
        switch self {
        case .signal: return "Signal strength"
        case .frequency: return "Advert count"
        case .lastSeen: return "Last heard"
        case .firstSeen: return "Newest first"
        case .name: return "Name"
        }
    }

    var symbol: String {
        switch self {
        case .signal: return "cellularbars"
        case .frequency: return "number"
        case .lastSeen: return "clock"
        case .firstSeen: return "sparkles"
        case .name: return "textformat.abc"
        }
    }
}

// Signals tab: Bluetooth and location state, the area list of flagged BLE
// devices inside a radius, nearby Bluetooth devices by category, the local
// network and the live Wi-Fi scan of the joined network. It watches the BLE
// scanner, location, local network, Wi-Fi scanner and area list; nothing here
// redraws the other tabs.
struct SignalsTab: View {
    @ObservedObject private var ble: BleManager
    @ObservedObject private var location: LocationManager
    @ObservedObject private var localNet: LocalNetworkManager
    @ObservedObject private var wifiLan: WifiLanScanner
    @ObservedObject private var area: AreaSightingsStore
    @ObservedObject private var store: ObservationStore
    @AppStorage("signalsSort") private var sortRaw = BleSort.signal.rawValue
    @State private var bleCategory: DeviceCategory? = nil
    @State private var bleQuery = ""
    @State private var bleFlaggedOnly = false
    @FocusState private var bleSearchFocused: Bool
    @State private var selectedDevice: DevicePick? = nil
    @State private var pickedWifi: WifiPick? = nil

    init(model: AppModel) {
        _ble = ObservedObject(wrappedValue: model.ble)
        _location = ObservedObject(wrappedValue: model.location)
        _localNet = ObservedObject(wrappedValue: model.localNet)
        _wifiLan = ObservedObject(wrappedValue: model.wifiLan)
        _area = ObservedObject(wrappedValue: model.area)
        _store = ObservedObject(wrappedValue: model.store)
    }

    private var sortMode: BleSort { BleSort(rawValue: sortRaw) ?? .signal }

    var body: some View {
        PageScroll {
            PageHeader(title: "Signals", subtitle: "Nearby Bluetooth, area catches and this network.")
            Panel {
                bleRow
                RowDivider()
                locationRow
            }
            areaScanSection
            nearbyBleSection
            wifiSection
            NoteText("Engine 1.56.0 · Logs: Files › On My iPhone › Squatcher › SquachWatch-Logs")
        }
        .onAppear { localNet.start() }
        .onDisappear { localNet.stop() }
        .sheet(item: $selectedDevice) { pick in
            deviceDetail(for: pick)
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $pickedWifi) { pick in
            // Look the device up again on every redraw so an open card stays
            // current while sweeps run; fall back to the row that was tapped.
            WifiDeviceDetailView(device: wifiLan.devices.first(where: { $0.ip == pick.id }) ?? pick.device) {
                pickedWifi = nil
            }
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: Bluetooth and location rows

    private enum BleMode {
        case scanning
        case paused
        case off
        case unavailable
    }

    private var bleMode: BleMode {
        if ble.poweredOn { return ble.scanning ? .scanning : .paused }
        return ble.needsSettings ? .off : .unavailable
    }

    private var bleTint: Color {
        switch bleMode {
        case .scanning: return Theme.mint
        case .paused: return Theme.amber
        case .off: return Theme.coral
        case .unavailable: return Theme.textTertiary
        }
    }

    private var bleSubtitle: String {
        guard ble.poweredOn else { return ble.stateText }
        let count = ble.adverts.formatted()
        return ble.scanning ? "Scanning · \(count) adverts" : "Paused · \(count) adverts"
    }

    private var bleRow: some View {
        DotRow(
            color: bleTint,
            title: "Bluetooth LE",
            subtitle: bleSubtitle,
            digits: ble.poweredOn
        ) {
            switch bleMode {
            case .scanning, .paused:
                SmallButton(
                    title: ble.scanning ? "Pause" : "Resume",
                    systemImage: ble.scanning ? "pause.fill" : "play.fill",
                    tint: ble.scanning ? Theme.mint : Theme.amber
                ) {
                    ble.toggleScan()
                }
                .accessibilityLabel(ble.scanning ? "Pause Bluetooth scanning" : "Resume Bluetooth scanning")
            case .off:
                settingsButton(label: "Open iPhone settings for Bluetooth")
            case .unavailable:
                EmptyView()
            }
        }
    }

    private var locationRow: some View {
        DotRow(
            color: location.needsSettings ? Theme.coral : (location.fixAvailable ? Theme.mint : Theme.textTertiary),
            title: "Location",
            subtitle: location.statusText,
            digits: location.fixAvailable
        ) {
            if location.needsSettings {
                settingsButton(label: "Open iPhone settings for Location")
            }
        }
    }

    private func settingsButton(label: String) -> some View {
        SmallButton(title: "Open", systemImage: "gearshape.fill", tint: Theme.sky) {
            openSettings()
        }
        .accessibilityLabel(label)
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: Area scan

    private var areaScanSection: some View {
        AreaScanSection(area: area, location: location, scanning: ble.scanning)
    }

    // MARK: Nearby BLE devices

    private var filteredDevices: [BleDevice] {
        var list = ble.devices
        if let category = bleCategory { list = list.filter { $0.category == category } }
        if bleFlaggedOnly { list = list.filter { $0.match != nil } }
        let query = bleQuery.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            list = list.filter { d in
                d.name.lowercased().contains(query)
                    || d.category.rawValue.lowercased().contains(query)
                    || (d.match?.type.lowercased().contains(query) ?? false)
                    || (d.match?.title.lowercased().contains(query) ?? false)
                    || (d.match?.vendor.lowercased().contains(query) ?? false)
                    || d.id.lowercased().contains(query)
            }
        }
        switch sortMode {
        case .signal:
            return list.sorted { $0.rssi != $1.rssi ? $0.rssi > $1.rssi : $0.id < $1.id }
        case .frequency:
            return list.sorted { $0.adverts != $1.adverts ? $0.adverts > $1.adverts : $0.rssi > $1.rssi }
        case .lastSeen:
            return list.sorted { $0.seen > $1.seen }
        case .firstSeen:
            return list.sorted { $0.firstSeen > $1.firstSeen }
        case .name:
            return list.sorted {
                let a = $0.name.isEmpty ? $0.category.rawValue : $0.name
                let b = $1.name.isEmpty ? $1.category.rawValue : $1.name
                return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
            }
        }
    }

    private var bleCategoryCounts: [DeviceCategory: Int] {
        var out: [DeviceCategory: Int] = [:]
        for device in ble.devices { out[device.category, default: 0] += 1 }
        return out
    }

    private var nearbyBleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(
                icon: "dot.radiowaves.left.and.right",
                tint: Theme.sky,
                title: "Nearby Bluetooth devices",
                trailing: ble.devices.isEmpty ? nil : "\(ble.devices.count)"
            )
            if let trackedId = ble.trackedId {
                trackedButton(id: trackedId)
            }
            if ble.devices.isEmpty {
                EmptyStateCard(
                    icon: "dot.radiowaves.left.and.right",
                    title: ble.poweredOn ? "Nothing heard yet" : "Bluetooth is not scanning",
                    text: "Names appear here as devices advertise around you. iPhone hides the real Bluetooth address, so each device gets a private ID.",
                    tint: Theme.sky
                )
            } else {
                nearbyFilterBar
                HStack(alignment: .top, spacing: 10) {
                    categorySidebar
                    Panel {
                        if filteredDevices.isEmpty {
                            Text(bleFlaggedOnly || !bleQuery.isEmpty ? "No devices match this filter right now." : "None of these in range right now.")
                                .font(.footnote)
                                .foregroundColor(Theme.textSecondary)
                                .padding(Metrics.rowPadding)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(filteredDevices.enumerated()), id: \.element.id) { item in
                                    if item.offset > 0 { RowDivider() }
                                    deviceRow(item.element)
                                }
                            }
                        }
                    }
                }
            }
            NoteText("Mint labels (FLOCK, AXON, META, SKIMMER, AIRTAG...) come from the firmware's own device lists, the same labels the Log tab uses; the text beside one is the device page heading. Phones and the other kinds come from the device name and the shape of its advert.")
            NoteText("Scanning runs on every tab while Squatcher is open, and the screen stays on. Keep Squatcher in front while you drive: iOS stops Bluetooth scans in the background. Every device heard is saved in the scan log under Log > Scans.")
        }
    }

    // Search field and the Flagged chip above the nearby list.
    private var nearbyFilterBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.textTertiary)
                TextField("Search name, type or ID", text: $bleQuery)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .focused($bleSearchFocused)
                    .onSubmit { bleSearchFocused = false }
                if !bleQuery.isEmpty {
                    Button {
                        bleQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(Theme.textTertiary)
                    }
                    .accessibilityLabel("Clear the search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Theme.stroke, lineWidth: 1)
            )
            SelectChip(title: "Flagged", systemImage: "flag.fill", selected: bleFlaggedOnly) {
                bleFlaggedOnly.toggle()
            }
            .accessibilityLabel("Show flagged devices only")
            Menu {
                ForEach(BleSort.allCases) { option in
                    Button {
                        sortRaw = option.rawValue
                        bleSearchFocused = false
                    } label: {
                        if option.rawValue == sortRaw {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Theme.stroke, lineWidth: 1)
                    )
                    .padding(.vertical, 4)
            }
            .accessibilityLabel("Sort nearby devices: \(sortMode.title)")
        }
    }

    // The tracked device at a glance, above the list: name, live signal and
    // whether it is strong enough to make the iPhone vibrate. Tap it for the
    // full device card. It also shows when the device is out of range.
    private func trackedButton(id: String) -> some View {
        let live = ble.devices.first(where: { $0.id == id })
        let liveName = live?.name ?? ""
        let name = liveName.isEmpty ? ble.trackedName : liveName
        let title = "Tracking \(name.isEmpty ? "Unnamed device" : name)"
        let threshold = BleManager.trackPulseRssi
        let subtitle: String
        let color: Color
        if let live = live {
            subtitle = "\(live.rssi) dBm now · \(SignalTrend.text(live.signalHistory)) · vibrates at \(threshold) dBm or stronger"
            color = live.rssi >= threshold ? Theme.mint : Theme.amber
        } else {
            subtitle = "Not heard in the last 45 seconds · vibrates at \(threshold) dBm or stronger"
            color = Theme.textTertiary
        }
        return Button {
            selectedDevice = DevicePick(id: id)
        } label: {
            Panel {
                DotRow(color: color, title: title, subtitle: subtitle) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
        .buttonStyle(PressButtonStyle(scale: 0.985))
        .accessibilityLabel(title)
        .accessibilityValue(live == nil ? "Out of range" : "\(live?.rssi ?? 0) dBm")
        .accessibilityHint("Shows the device card.")
    }

    // The side bar: All, then every kind that was actually heard, with how
    // many of each. Tap one to show only that kind; tap it again for All.
    private var categorySidebar: some View {
        let counts = bleCategoryCounts
        return VStack(alignment: .leading, spacing: 2) {
            sidebarRow(title: "All", count: ble.devices.count, symbol: "square.grid.2x2.fill", selected: bleCategory == nil) {
                bleCategory = nil
            }
            ForEach(DeviceCategory.allCases) { category in
                let count = counts[category] ?? 0
                if count > 0 {
                    sidebarRow(title: category.rawValue, count: count, symbol: category.symbol, selected: bleCategory == category) {
                        bleCategory = (bleCategory == category) ? nil : category
                    }
                }
            }
        }
        .frame(width: 116, alignment: .leading)
    }

    private func sidebarRow(title: String, count: Int, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption2.weight(.semibold))
                    .frame(width: 15)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 2)
                Text("\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
            }
            .foregroundColor(selected ? Theme.onAccent : .white)
            .padding(.horizontal, 9)
            .frame(height: 36)
            .frame(maxWidth: .infinity)
            .background(selected ? Theme.mint : Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(selected ? Theme.mint : Theme.stroke, lineWidth: 1)
            )
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(scale: 0.97))
        .animation(.easeOut(duration: 0.14), value: selected)
        .accessibilityLabel("\(title), \(count) devices")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func deviceRow(_ device: BleDevice) -> some View {
        Button {
            selectedDevice = DevicePick(id: device.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: device.category.symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.mint)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(device.name.isEmpty ? "Unnamed device" : device.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(device.name.isEmpty ? Theme.textSecondary : .white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if device.firstSeen.timeIntervalSinceNow > -30 {
                            Text("NEW")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundColor(Theme.onAccent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Theme.mint, in: Capsule())
                        }
                        if ble.trackedId == device.id {
                            Image(systemName: "bell.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(Theme.amber)
                                .accessibilityLabel("Tracked")
                        }
                    }
                    deviceSubtitle(device)
                }
                Spacer(minLength: 6)
                Text("\(device.rssi)")
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundColor(device.rssi >= -65 ? Theme.mint : (device.rssi >= -80 ? Theme.amber : Theme.textSecondary))
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel("\(device.name.isEmpty ? "Unnamed device" : device.name), \(device.category.rawValue), \(device.rssi) dBm")
        .accessibilityHint("Shows signal history and tracking.")
    }

    // Second line of a nearby-device row. A device the firmware's signature
    // tables matched gets its type code in a mint capsule (FLOCK, AXON, META,
    // SKIMMER...) and the device page heading beside it (FLOCK BLE, RAY-BAN
    // META, HC-05 MODULE...). Everything else shows its kind and, when the
    // advert gives one, the shape hint ("(iPhone?)", "(audio?)").
    @ViewBuilder
    private func deviceSubtitle(_ device: BleDevice) -> some View {
        if let match = device.match {
            HStack(spacing: 4) {
                Text(match.type)
                    .font(.system(size: 9, weight: .heavy))
                    .tracking(0.3)
                    .foregroundColor(Theme.onAccent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Theme.mint, in: Capsule())
                    .fixedSize()
                Text(matchDetail(match))
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else {
            Text(device.categoryLine)
                .font(.caption2.monospaced())
                .foregroundColor(Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    // The device page heading when it adds to the type code (FLOCK BLE, AXON
    // BODY CAM, HC-05 MODULE), else the vendor label (Apple, DroneID).
    private func matchDetail(_ match: BleMatch) -> String {
        if !match.title.isEmpty && match.title != match.type { return match.title }
        return match.vendor.isEmpty ? match.type : match.vendor
    }

    @ViewBuilder
    private func deviceDetail(for pick: DevicePick) -> some View {
        if let device = ble.devices.first(where: { $0.id == pick.id }) {
            DeviceDetailView(
                device: device,
                tracked: ble.trackedId == device.id,
                store: store,
                onTrack: { ble.toggleTrack(device.id, name: device.name) },
                onClose: { selectedDevice = nil }
            )
        } else {
            DeviceLostView(
                tracked: ble.trackedId == pick.id,
                onStopTracking: {
                    ble.toggleTrack(pick.id, name: ble.trackedName)
                    selectedDevice = nil
                },
                onClose: { selectedDevice = nil }
            )
        }
    }

    // MARK: Wi-Fi and local network

    private var wifiSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "network", tint: Theme.sky, title: "Wi-Fi & local network")
            Panel {
                DotRow(
                    color: Theme.sky,
                    title: "This iPhone's connection",
                    subtitle: "\(localNet.pathText) · IP \(localNet.ipText)",
                    digits: true
                )
                RowDivider()
                DotRow(
                    color: localNet.blocked ? Theme.coral : (localNet.services.isEmpty ? Theme.textTertiary : Theme.mint),
                    title: "Devices on this network",
                    subtitle: localNet.statusText
                )
                if !localNet.services.isEmpty {
                    RowDivider()
                    ForEach(localNet.services) { service in
                        if service.id != localNet.services.first?.id { RowDivider() }
                        HStack(spacing: 10) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(Theme.sky)
                                .frame(width: 20)
                            Text(service.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 6)
                            Text(service.type)
                                .font(.caption2.monospaced())
                                .foregroundColor(Theme.textTertiary)
                        }
                        .padding(.horizontal, Metrics.rowPadding)
                        .padding(.vertical, 10)
                    }
                }
            }
            NoteText("The network this iPhone is on, and the devices that answer Bonjour on it. iPhone does not let apps scan the Wi-Fi radio.")
            wifiScanPanel
        }
    }

    // The honest workaround for the iOS Wi-Fi limit: a live scan of the Wi-Fi
    // network this iPhone is joined to. Not a scan of neighboring networks
    // (iPhone gives apps no way to do that), and the text says so.

    private var wifiScanFlagged: Int { wifiLan.devices.filter { $0.flagged }.count }

    private var wifiScanDot: Color {
        if wifiLan.isScanning { return Theme.amber }
        if !wifiLan.onWifi { return Theme.textTertiary }
        return wifiScanFlagged > 0 ? Theme.mint : (wifiLan.devices.isEmpty ? Theme.textTertiary : Theme.sky)
    }

    private var wifiScanPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(
                icon: "wifi",
                tint: Theme.sky,
                title: "Wi-Fi scan · this network",
                trailing: wifiLan.devices.isEmpty ? nil : "\(wifiLan.devices.count)"
            )
            Panel {
                DotRow(
                    color: wifiScanDot,
                    title: wifiLan.onWifi ? wifiLan.networkText : "Wi-Fi scan",
                    subtitle: wifiLan.isScanning && !wifiLan.progressText.isEmpty ? wifiLan.progressText : wifiLan.statusText,
                    digits: true
                ) {
                    if wifiLan.isScanning {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(Theme.mint)
                            .frame(width: 64, height: 32)
                    } else {
                        SmallButton(title: "Scan", systemImage: "wifi", tint: Theme.mint) {
                            wifiLan.scanNow()
                        }
                        .accessibilityLabel("Scan the Wi-Fi network this iPhone is joined to")
                    }
                }
                if !wifiLan.devices.isEmpty {
                    RowDivider()
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(wifiLan.devices.count) \(wifiLan.devices.count == 1 ? "device" : "devices") on this network")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                            Text(wifiScanFlagged > 0 ? "\(wifiScanFlagged) flagged · runs with every Squatcher scan" : "Nothing flagged · runs with every Squatcher scan")
                                .font(.caption)
                                .foregroundColor(wifiScanFlagged > 0 ? Theme.mint : Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6)
                    }
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 10)
                    LazyVStack(spacing: 0) {
                        ForEach(Array(wifiLan.devices.enumerated()), id: \.element.id) { item in
                            RowDivider()
                            Button {
                                pickedWifi = WifiPick(device: item.element)
                            } label: {
                                WifiDeviceRow(device: item.element)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(RowButtonStyle())
                            .accessibilityLabel("\(item.element.name), \(item.element.subtitle). Show all details")
                            .accessibilityHint("Shows the IP, services, evidence, first and last seen, and why it was flagged.")
                        }
                    }
                }
            }
            NoteText("iPhone does not let apps list neighboring Wi-Fi networks. This scans the Wi-Fi network this iPhone is joined to: the router, the devices that answer a UPnP search, and hosts with open web, camera or RTSP ports. It runs with every Squatcher scan and on the Scan button; devices found while a Squatcher scan is running are saved in that scan's file next to the Bluetooth devices. The firmware's own Wi-Fi rules (FLOCK, AXON, dashcam and camera names, Pineapple, pwned) run on every name a device gives, plus camera, recorder and doorbell brand words (Hikvision, Dahua, Ring, Meta...). Tap a Wi-Fi row for its IP, open services, evidence, first and last seen, and why it was flagged.")
        }
    }
}
