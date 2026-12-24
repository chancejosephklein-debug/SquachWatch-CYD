import SwiftUI

// One scan session in the Log tab's Scans view: when it ran, how long, how
// many adverts and devices, and what kinds of things it heard. Matched types
// (FLOCK, AXON, META...) show in mint.
struct ScanSessionCard: View {
    let session: ScanSession

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                Text(session.titleText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 6)
                if session.live {
                    StatusChip(text: "SCANNING NOW", color: Theme.mint)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(Theme.textTertiary)
                }
            }
            Text(statsLine)
                .font(.footnote.monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if !session.devices.isEmpty {
                categoryLine
            }
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statsLine: String {
        var parts = [ScanLogStore.durationText(session.durationSeconds)]
        parts.append("\(session.adverts.formatted()) \(session.adverts == 1 ? "advert" : "adverts")")
        let n = session.devices.count
        parts.append("\(n) \(n == 1 ? "device" : "devices")")
        if session.wifiCount > 0 {
            parts.append("\(session.wifiCount) Wi-Fi")
        }
        if !session.live {
            parts.append(session.stateText)
        }
        return parts.joined(separator: " · ")
    }

    // "FLOCK 2 · Phones 12 · TV 3" for the five biggest groups, then "+N more".
    private var categoryLine: some View {
        let counts = session.categoryCounts
        let shown = Array(counts.prefix(5))
        var text = Text("")
        for (index, item) in shown.enumerated() {
            if index > 0 {
                text = text + Text(" · ").foregroundColor(Theme.textTertiary)
            }
            let matched = DeviceCategory(rawValue: item.name)?.isMatchedType == true
            text = text + Text("\(item.name) \(item.count)").foregroundColor(matched ? Theme.mint : Theme.textSecondary)
        }
        if counts.count > shown.count {
            text = text + Text(" · +\(counts.count - shown.count) more").foregroundColor(Theme.textTertiary)
        }
        return text
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
    }
}

// Small capsule with the group label: mint for a firmware match (FLOCK, AXON,
// META...), neutral for a name/shape kind (PHONES, TV, AUDIO...).
struct ScanCategoryBadge: View {
    let category: String
    let matched: Bool

    var body: some View {
        Text(category.isEmpty ? "OTHER" : category.uppercased())
            .font(.caption2.weight(.heavy).monospaced())
            .foregroundColor(matched ? Color(red: 0.04, green: 0.09, blue: 0.08) : .white.opacity(0.85))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(matched ? Theme.mint : Theme.panelRaised, in: Capsule())
            .overlay(Capsule().stroke(matched ? Theme.mint : Theme.hairline, lineWidth: 1))
            .lineLimit(1)
    }
}

// One device row in a scan session: badge, name, what it is and its signal.
struct ScanDeviceRow: View {
    let device: ScanDevice

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ScanCategoryBadge(category: device.category, matched: device.isMatch)
                    Text(device.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Text(device.detailLine)
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let first = device.firstSeen {
                    Text("First heard \(DetectionLogStore.clockTime(first))")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundColor(Theme.textTertiary)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 10)
    }
}

// One label / value row of a detail card, with an optional hairline above it.
struct ScanDetailRow: View {
    let label: String
    let value: String
    var mono: Bool = false
    var note: String? = nil
    var first: Bool = false

    var body: some View {
        Group {
            if !first {
                RowDivider()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.textTertiary)
                    .textCase(.uppercase)
                    .tracking(0.5)
                Text(value)
                    .font(mono ? Font.footnote.monospaced() : Font.subheadline)
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let note = note {
                    Text(note)
                        .font(.caption)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, Metrics.rowPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// One scan session opened from the Scans view: when it ran, what it recorded,
// and every device it heard grouped by label (matched types first, strongest
// signal first inside a group). Tap a device for its full detail card.
struct ScanSessionView: View {
    let session: ScanSession
    let onClose: () -> Void
    @State private var categoryFilter: String? = nil
    @State private var pickedDevice: PickedScanDevice?
    @State private var pickedWifi: PickedScanWifi?

    // The open device card is keyed by the device's Bluetooth ID, not by the
    // picked value: a scan that is still running re-sorts and updates its
    // rows, so the card looks the device up again on every redraw.
    private struct PickedScanDevice: Identifiable {
        let id: String
        let fallback: ScanDevice
    }

    // The same for a Wi-Fi row: keyed by its IP address, with the row it was
    // built from as the fallback if the device left the table.
    private struct PickedScanWifi: Identifiable {
        let id: String
        let fallback: ScanWifiDevice
    }

    private struct DeviceGroup: Identifiable {
        let category: String
        let devices: [ScanDevice]
        var id: String { category }
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerPanel
                    statsPanel
                    devicesSection
                    wifiSection
                    Text("Every Bluetooth device this scan heard, matched or not, is one row: first and last time, advert count and best signal. Tap a device or a Wi-Fi device for all its details. Wi-Fi devices found on the joined network are listed under Wi-Fi devices. The scan file is saved in SquachWatch-Logs/Scans.")
                        .font(.footnote)
                        .foregroundColor(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
            .background(Theme.ink.ignoresSafeArea())
            .navigationTitle("Scan session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    ShareLink(item: session.url) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(Theme.mint)
                    }
                    .accessibilityLabel("Share the scan file")
                    Button("Close", action: onClose)
                        .foregroundColor(Theme.mint)
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(item: $pickedDevice) { pick in
            ScanDeviceDetailView(
                device: session.devices.first(where: { deviceKey($0) == pick.id }) ?? pick.fallback,
                sessionName: session.name
            ) {
                pickedDevice = nil
            }
        }
        .sheet(item: $pickedWifi) { pick in
            ScanWifiDetailView(
                device: session.wifi.first(where: { $0.address == pick.id }) ?? pick.fallback,
                sessionName: session.name
            ) {
                pickedWifi = nil
            }
        }
    }

    // MARK: Panels

    private var headerPanel: some View {
        Panel {
            VStack(alignment: .leading, spacing: 7) {
                Text(session.live ? "SCANNING NOW" : "BLE SCAN")
                    .font(.caption.weight(.heavy))
                    .foregroundColor(session.live ? Color(red: 0.04, green: 0.09, blue: 0.08) : Theme.mint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(session.live ? Theme.mint : Theme.mint.opacity(0.14), in: Capsule())
                Text(session.titleText)
                    .font(.title3.weight(.bold))
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                if let started = session.started {
                    Text(timeLine(started))
                        .font(.footnote.monospacedDigit())
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(session.endReasonText)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(session.live ? Theme.mint : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Metrics.rowPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func timeLine(_ started: Date) -> String {
        let start = "\(DetectionLogStore.longDate(started)) · \(DetectionLogStore.zonedTime(started))"
        if let ended = session.ended {
            return "\(start) – \(DetectionLogStore.zonedTime(ended))"
        }
        return start
    }

    private var statsPanel: some View {
        Panel {
            VStack(spacing: 0) {
                sectionHeader("What this scan recorded")
                VStack(spacing: 0) {
                    ScanDetailRow(label: "Duration", value: ScanLogStore.durationText(session.durationSeconds), mono: true, first: true)
                    ScanDetailRow(label: "Adverts heard", value: session.adverts.formatted(), mono: true)
                    ScanDetailRow(label: "Devices", value: "\(session.devices.count) unique", mono: true)
                    ScanDetailRow(
                        label: "Detection matches",
                        value: "\(session.matchedCount)",
                        mono: true,
                        note: "Devices that matched the firmware's signature tables (FLOCK, AXON, META...). All other devices are still in the list below."
                    )
                    if session.wifiCount > 0 {
                        ScanDetailRow(
                            label: "Wi-Fi devices",
                            value: session.wifiFlaggedCount > 0
                                ? "\(session.wifiCount) on the joined network · \(session.wifiFlaggedCount) flagged"
                                : "\(session.wifiCount) on the joined network",
                            mono: true,
                            note: "Found by the Wi-Fi scan on the Wi-Fi network this iPhone was joined to (router, devices that answer a UPnP search, hosts with open camera or web ports), classified with the firmware's Wi-Fi rules."
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Bluetooth devices in this scan")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 4)
            if session.devices.isEmpty {
                Panel {
                    Text(session.live ? "No adverts in this scan yet." : "No adverts in this scan.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .padding(Metrics.rowPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                scanFilterBar
                Panel {
                    VStack(spacing: 0) {
                        ForEach(Array(visibleGroups.enumerated()), id: \.offset) { item in
                            if item.offset > 0 { RowDivider() }
                            groupHeader(item.element)
                            ForEach(item.element.devices) { device in
                                RowDivider()
                                Button {
                                    pickedDevice = PickedScanDevice(id: deviceKey(device), fallback: device)
                                } label: {
                                    ScanDeviceRow(device: device)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(device.category), \(device.displayName). Show all details")
                            }
                        }
                    }
                }
                Text("Matched types are listed first, then the other kinds. Strongest signal first inside each group.")
                    .font(.footnote)
                    .foregroundColor(Theme.textTertiary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // Wi-Fi devices found on the network the phone was joined to during this
    // scan, written by the engine under the wifi_* table.
    @ViewBuilder
    private var wifiSection: some View {
        if !session.wifi.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Wi-Fi devices on the joined network")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 4)
                Panel {
                    VStack(spacing: 0) {
                        ForEach(Array(session.wifi.enumerated()), id: \.offset) { item in
                            if item.offset > 0 { RowDivider() }
                            Button {
                                pickedWifi = PickedScanWifi(id: item.element.address, fallback: item.element)
                            } label: {
                                wifiRow(item.element)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(item.element.summaryLine). Show all details")
                            .accessibilityHint("Shows the IP, services, evidence, first and last seen, and why it was flagged.")
                        }
                    }
                }
                Text("Every device the Wi-Fi scan found on the Wi-Fi network this iPhone was joined to during the scan, matched or not. Flagged rows matched the firmware's Wi-Fi rules or a camera, recorder or doorbell brand word. Tap a Wi-Fi row for its IP, open services, evidence, first and last seen, and why it was flagged.")
                    .font(.footnote)
                    .foregroundColor(Theme.textTertiary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func wifiRow(_ device: ScanWifiDevice) -> some View {
        HStack(alignment: .top, spacing: 9) {
            ScanCategoryBadge(category: device.flagged ? device.type : device.kind, matched: device.flagged)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(device.summaryLine)
                    .font(.caption.monospacedDigit())
                    .foregroundColor(device.flagged ? Theme.mint : Theme.textSecondary)
                    .lineLimit(2)
                if !device.evidence.isEmpty {
                    Text(device.evidence)
                        .font(.caption2)
                        .foregroundColor(Theme.textTertiary)
                        .lineLimit(3)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 5) {
                // Without a name the address is already the title of the row.
                if device.displayName != device.address {
                    Text(device.address)
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(Theme.textTertiary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(Theme.textTertiary)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 9)
    }

    private func groupHeader(_ group: DeviceGroup) -> some View {
        let matched = DeviceCategory(rawValue: group.category)?.isMatchedType == true
        return HStack(spacing: 6) {
            Text(group.category.uppercased())
                .font(.caption.weight(.heavy).monospaced())
                .foregroundColor(matched ? Theme.mint : Theme.textSecondary)
            Text("\(group.devices.count)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundColor(Theme.textTertiary)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.top, 10)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panelRaised.opacity(0.55))
    }

    private var scanFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                scanChip(title: "All", count: session.devices.count, selected: categoryFilter == nil) {
                    categoryFilter = nil
                }
                ForEach(orderedCategories, id: \.self) { cat in
                    scanChip(title: cat, count: count(of: cat), selected: categoryFilter == cat) {
                        categoryFilter = (categoryFilter == cat) ? nil : cat
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .accessibilityLabel("Filter scan devices by group")
    }

    private func scanChip(title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.caption.weight(.bold))
                Text("\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .opacity(0.75)
            }
            .foregroundColor(selected ? Color(red: 0.04, green: 0.09, blue: 0.08) : .white)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(selected ? Theme.mint : Theme.panel, in: Capsule())
            .overlay(Capsule().stroke(selected ? Theme.mint : Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count) devices")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: Grouping

    // Stable key for one device across file rewrites: its Bluetooth ID
    // (pseudonym), else its raw row text.
    private func deviceKey(_ device: ScanDevice) -> String {
        device.address.isEmpty ? device.raw : device.address
    }

    private func key(_ device: ScanDevice) -> String {
        device.category.isEmpty ? "Other" : device.category
    }

    // Matched types first in the app's category order, then the name/shape
    // kinds, then anything the app does not know; only groups with devices.
    private var orderedCategories: [String] {
        let present = Set(session.devices.map(key))
        var order: [String] = []
        for cat in DeviceCategory.allCases where present.contains(cat.rawValue) {
            order.append(cat.rawValue)
        }
        for cat in present.sorted() where !order.contains(cat) {
            order.append(cat)
        }
        return order
    }

    private func count(of category: String) -> Int {
        session.devices.filter { key($0) == category }.count
    }

    private var visibleGroups: [DeviceGroup] {
        if let filter = categoryFilter {
            let rows = session.devices
                .filter { key($0) == filter }
                .sorted { $0.bestRssi > $1.bestRssi }
            return rows.isEmpty ? [] : [DeviceGroup(category: filter, devices: rows)]
        }
        var out: [DeviceGroup] = []
        for cat in orderedCategories {
            let rows = session.devices
                .filter { key($0) == cat }
                .sorted { a, b in
                    if a.bestRssi != b.bestRssi { return a.bestRssi > b.bestRssi }
                    return a.adverts > b.adverts
                }
            if !rows.isEmpty { out.append(DeviceGroup(category: cat, devices: rows)) }
        }
        return out
    }

    // MARK: Pieces

    private func sectionHeader(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .font(.footnote.weight(.semibold))
                .foregroundColor(Theme.textSecondary)
                .textCase(.uppercase)
                .tracking(0.6)
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            RowDivider()
        }
    }
}

// Every detail of one device from a scan session: what the firmware calls it,
// the firmware's device page when it is a match, when it was heard, its
// signal, the advert bytes, the phone's position, and the file row.
struct ScanDeviceDetailView: View {
    let device: ScanDevice
    let sessionName: String
    let onClose: () -> Void
    private let info: DetectionInfoText?

    init(device: ScanDevice, sessionName: String, onClose: @escaping () -> Void) {
        self.device = device
        self.sessionName = sessionName
        self.onClose = onClose
        if !device.type.isEmpty {
            self.info = DetectionInfoText.load(type: device.type, vendor: device.vendor, name: device.name)
        } else {
            self.info = nil
        }
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if let info = info, !info.explain.isEmpty || !info.tip.isEmpty {
                        infoPanel(info)
                    }
                    whenPanel
                    signalPanel
                    devicePanel
                    advertPanel
                    wherePanel
                    filePanel
                }
                .padding(16)
            }
            .background(Theme.ink.ignoresSafeArea())
            .navigationTitle("Scan device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Close", action: onClose)
                        .foregroundColor(Theme.mint)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Panels

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ScanCategoryBadge(category: device.category, matched: device.isMatch)
                if !device.conf.isEmpty {
                    Text(device.conf)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(Theme.mint)
                }
            }
            Text(device.displayName)
                .font(.title3.weight(.bold))
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
            if !device.heading.isEmpty {
                Text(device.heading)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.mint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(firstLastLine)
                .font(.footnote.monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var firstLastLine: String {
        guard let first = device.firstSeen else { return "Scan file \(sessionName)" }
        let t1 = DetectionLogStore.zonedTime(first)
        if let last = device.lastSeen, last != first {
            return "\(DetectionLogStore.longDate(first)) · \(t1) – \(DetectionLogStore.zonedTime(last))"
        }
        return "\(DetectionLogStore.longDate(first)) · \(t1)"
    }

    private func infoPanel(_ info: DetectionInfoText) -> some View {
        Panel {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(info.title.isEmpty ? device.type : info.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(Theme.mint)
                        .textCase(.uppercase)
                        .tracking(0.6)
                    if !info.explain.isEmpty {
                        Text(info.explain)
                            .font(.footnote)
                            .foregroundColor(.white.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(Metrics.rowPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !info.why.isEmpty {
                    ScanDetailRow(label: "Why it flagged", value: info.why)
                }
                if !info.tip.isEmpty {
                    ScanDetailRow(label: "What to do", value: info.tip)
                }
            }
        }
    }

    private var whenPanel: some View {
        section("When") {
            ScanDetailRow(
                label: "First heard",
                value: timeValue(device.firstSeen, raw: device.firstRaw),
                note: utcNote(device.firstSeen, raw: device.firstRaw),
                first: true
            )
            ScanDetailRow(
                label: "Last heard",
                value: timeValue(device.lastSeen, raw: device.lastRaw),
                note: utcNote(device.lastSeen, raw: device.lastRaw)
            )
            ScanDetailRow(
                label: "In this scan",
                value: "\(ScanLogStore.durationText(device.seconds)) · \(device.adverts) \(device.adverts == 1 ? "advert" : "adverts")",
                note: "Time from the first advert to the last advert of this device in this scan."
            )
        }
    }

    private func timeValue(_ date: Date?, raw: String) -> String {
        guard let date = date else { return raw.isEmpty ? "Unknown" : raw }
        return "\(DetectionLogStore.longDate(date)) · \(DetectionLogStore.zonedTime(date))"
    }

    private func utcNote(_ date: Date?, raw: String) -> String? {
        guard let date = date else { return nil }
        return "\(DetectionLogStore.utcText(date)) · row timestamp \(raw)"
    }

    private var signalPanel: some View {
        section("Signal") {
            ScanDetailRow(
                label: "Best RSSI",
                value: "\(device.bestRssi) dBm",
                mono: true,
                note: "Strongest signal heard in this scan. Closer to zero is stronger.",
                first: true
            )
            ScanDetailRow(
                label: "Last RSSI",
                value: "\(device.lastRssi) dBm",
                mono: true,
                note: "Signal of the last advert of this device that the scan heard."
            )
            ScanDetailRow(
                label: "TX power",
                value: device.tx.isEmpty ? "Not given" : "\(device.tx) dBm",
                mono: true,
                note: device.tx.isEmpty ? "The advert carried no TX power value." : "The power the device says it transmits with."
            )
            ScanDetailRow(
                label: "Connectable",
                value: device.connectable ? "Yes" : "No",
                note: device.connectable ? "The device accepts a Bluetooth connection." : "Broadcast only: the device does not accept a connection."
            )
        }
    }

    private var devicePanel: some View {
        section("Device") {
            ScanDetailRow(label: "Group", value: device.category.isEmpty ? "Other" : device.category, mono: true, note: "The label the scan list groups this device under.", first: true)
            ScanDetailRow(label: "Type code", value: device.type.isEmpty ? "No firmware match" : device.type, mono: true, note: device.type.isEmpty ? "The firmware's BLE signature tables did not match this advert." : "The firmware's own detection type for this match.")
            ScanDetailRow(label: "Device page", value: device.heading.isEmpty ? "None" : device.heading)
            ScanDetailRow(label: "Vendor label", value: device.vendor.isEmpty ? "None" : device.vendor)
            ScanDetailRow(label: "Confidence", value: device.conf.isEmpty ? "None" : device.conf, mono: true)
            ScanDetailRow(label: "Name", value: device.name.isEmpty ? "None" : device.name, note: device.name.isEmpty ? "The advert carried no name." : "The name the device advertised (or the iPhone's cached name for it).")
            ScanDetailRow(label: "Shape hint", value: device.hint.isEmpty ? "None" : device.hint, mono: true)
            ScanDetailRow(label: "Kind", value: device.kind.isEmpty ? "None" : device.kind, mono: true)
        }
    }

    private var advertPanel: some View {
        section("Advert") {
            ScanDetailRow(
                label: "Device ID",
                value: device.address.isEmpty ? "None" : device.address,
                mono: true,
                note: "iOS hides the real Bluetooth address. This is the app's stable ID for the device.",
                first: true
            )
            ScanDetailRow(
                label: "Manufacturer",
                value: device.mfgLine,
                note: device.mfgId.isEmpty ? "The advert carried no manufacturer data." : "Company ID from the advert's manufacturer data."
            )
            ScanDetailRow(label: "Manufacturer data", value: device.mfgData.isEmpty ? "None" : device.mfgData, mono: true)
            ScanDetailRow(label: "Service UUIDs", value: device.servicesList.isEmpty ? "None" : device.servicesList.joined(separator: "\n"), mono: true)
            ScanDetailRow(label: "Service data", value: device.serviceDataList.isEmpty ? "None" : device.serviceDataList.joined(separator: "\n"), mono: true)
            ScanDetailRow(
                label: "Payloads (\(device.payloadCount))",
                value: device.payloads.isEmpty ? "None" : device.payloads.joined(separator: "\n"),
                mono: true,
                note: payloadNote
            )
        }
    }

    private var payloadNote: String {
        if device.payloads.isEmpty { return "No advert bytes were recorded." }
        if device.payloadCount > device.payloads.count {
            return "The first \(device.payloads.count) of \(device.payloadCount) different advert payloads heard for this device, as hex. Payload = the raw AD structures CoreBluetooth gave the app."
        }
        return "Every different advert payload heard for this device in this scan, as hex. Payload = the raw AD structures CoreBluetooth gave the app."
    }

    private var wherePanel: some View {
        section("Where") {
            if device.hasFirstFix {
                ScanDetailRow(
                    label: "First fix",
                    value: "\(device.lat), \(device.lon)",
                    mono: true,
                    note: fixNote(device.acc, "The phone's position when this device was first heard with a GPS fix."),
                    first: true
                )
                if device.hasLastFix {
                    ScanDetailRow(
                        label: "Last fix",
                        value: "\(device.lastLat), \(device.lastLon)",
                        mono: true,
                        note: fixNote(device.lastAcc, "The phone's position at the last advert of this device that had a GPS fix.")
                    )
                    if let url = mapURL {
                        RowDivider()
                        Link(destination: url) {
                            HStack(spacing: 6) {
                                Image(systemName: "map.fill")
                                Text("Show last position in Maps")
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.right")
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(Theme.mint)
                            .padding(.horizontal, Metrics.rowPadding)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Show last position in Maps")
                    }
                }
            } else {
                ScanDetailRow(
                    label: "Location",
                    value: "None in this scan",
                    note: "The phone had no GPS fix when this device was heard. Allow location for Squatcher to get positions.",
                    first: true
                )
            }
        }
    }

    private func fixNote(_ acc: String, _ text: String) -> String {
        acc.isEmpty ? text : "\(text) Accuracy ±\(acc) m."
    }

    private var mapURL: URL? {
        guard device.hasLastFix else { return nil }
        return URL(string: "https://maps.apple.com/?ll=\(device.lastLat),\(device.lastLon)&q=Scan%20position")
    }

    private var filePanel: some View {
        section("In the scan file") {
            ScanDetailRow(label: "File", value: sessionName, mono: true, note: "In SquachWatch-Logs/Scans, visible in the Files app under On My iPhone > Squatcher.", first: true)
            ScanDetailRow(label: "Line", value: "\(device.line)", mono: true)
            ScanDetailRow(label: "Raw row", value: device.raw, mono: true, note: "Columns: first_seen,last_seen,seconds,adverts,best_rssi,last_rssi,category,type,vendor,conf,heading,name,id,hint,kind,connectable,tx,mfg_id,mfg_name,mfg_data,services,service_data,payloads,payload_count,lat,lon,acc,last_lat,last_lon,last_acc")
        }
    }

    // MARK: Pieces

    private func section<Content: View>(_ title: String, @ViewBuilder rows: () -> Content) -> some View {
        Panel {
            VStack(spacing: 0) {
                sectionHeader(title)
                VStack(spacing: 0) { rows() }
            }
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .font(.footnote.weight(.semibold))
                .foregroundColor(Theme.textSecondary)
                .textCase(.uppercase)
                .tracking(0.6)
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            RowDivider()
        }
    }
}
