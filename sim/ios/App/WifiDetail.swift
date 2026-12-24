import SwiftUI

// The Wi-Fi row a finger opened: keyed by its IP address, with the row it was
// built from as the fallback if the device stops answering while the card is
// open.
struct WifiPick: Identifiable {
    let device: WifiLanDevice
    var id: String { device.ip }
}

// Detail card for one Wi-Fi device found on the network this iPhone is joined
// to, opened by tapping a live Wi-Fi row (Watch card or Signals page). Shows
// its IP and name, what kind of device it is, the services that answered, what
// the device said about itself, when it was first and last seen, and why it
// was flagged.
struct WifiDeviceDetailView: View {
    let device: WifiLanDevice
    let onClose: () -> Void
    private let info: DetectionInfoText?

    init(device: WifiLanDevice, onClose: @escaping () -> Void) {
        self.device = device
        self.onClose = onClose
        if device.flagged {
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
                    if device.flagged {
                        flagPanel
                    }
                    devicePanel
                    WifiServicesPanel(services: device.serviceList)
                    WifiEvidencePanel(evidence: device.evidence)
                    whenPanel
                }
                .padding(16)
            }
            .background(Theme.ink.ignoresSafeArea())
            .navigationTitle("Wi-Fi device")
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
                ScanCategoryBadge(category: device.flagged ? device.type : device.kind, matched: device.flagged)
                if device.flagged && !device.conf.isEmpty {
                    Text(device.conf)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(Theme.mint)
                }
            }
            Text(device.name)
                .font(.title3.weight(.bold))
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
            if !device.heading.isEmpty {
                Text(device.heading)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.mint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("\(device.kind) · \(device.ip)")
                .font(.footnote.monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("First seen \(DetectionLogStore.zonedTime(device.firstSeen)) · last seen \(DetectionLogStore.zonedTime(device.lastSeen))")
                .font(.footnote.monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Why the row is flagged: the firmware rule, brand word or open camera
    // port that matched, then the firmware's own device page text when it has
    // one for this type.
    private var flagPanel: some View {
        Panel {
            VStack(spacing: 0) {
                sectionHeader("Why it was flagged")
                ScanDetailRow(
                    label: "Match",
                    value: device.whyFlagged.isEmpty ? "Flagged as \(device.type)" : device.whyFlagged,
                    first: true
                )
                if let info = info, !info.explain.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(info.title.isEmpty ? device.type : info.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(Theme.mint)
                            .textCase(.uppercase)
                            .tracking(0.6)
                        Text(info.explain)
                            .font(.footnote)
                            .foregroundColor(.white.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(Metrics.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let info = info, !info.why.isEmpty {
                    ScanDetailRow(label: "Why it flagged", value: info.why)
                }
                if let info = info, !info.tip.isEmpty {
                    ScanDetailRow(label: "What to do", value: info.tip)
                }
            }
        }
    }

    private var devicePanel: some View {
        Panel {
            sectionHeader("Device")
            ScanDetailRow(
                label: "IP address",
                value: device.ip,
                mono: true,
                note: device.kind == "Router" ? "This is the router address this iPhone uses on this network." : "Address on the Wi-Fi network this iPhone is joined to.",
                first: true
            )
            ScanDetailRow(label: "Name", value: device.name == device.ip ? "No name given" : device.name, note: device.name == device.ip ? "The device gave no name of its own; the row shows its address." : "The name from its UPnP description or its web page title.")
            ScanDetailRow(label: "Kind", value: device.kind)
            ScanDetailRow(label: "Type code", value: device.flagged ? device.type : "Not flagged", mono: true, note: device.flagged ? "The firmware's Wi-Fi detection type for this match." : "No firmware Wi-Fi rule, camera brand word or open camera port matched.")
            ScanDetailRow(label: "Model", value: device.model.isEmpty ? "Not given" : device.model)
            ScanDetailRow(label: "Device page", value: device.heading.isEmpty ? "None" : device.heading)
            ScanDetailRow(label: "Vendor label", value: device.vendor.isEmpty ? "None" : device.vendor)
            ScanDetailRow(label: "Confidence", value: device.conf.isEmpty ? "None" : device.conf, mono: true)
        }
    }

    private var whenPanel: some View {
        Panel {
            sectionHeader("When")
            ScanDetailRow(
                label: "First seen",
                value: "\(DetectionLogStore.longDate(device.firstSeen)) · \(DetectionLogStore.zonedTime(device.firstSeen))",
                note: "First sweep that found this device while Squatcher has been open.",
                first: true
            )
            ScanDetailRow(
                label: "Last seen",
                value: "\(DetectionLogStore.longDate(device.lastSeen)) · \(DetectionLogStore.zonedTime(device.lastSeen))",
                note: "Last sweep in which the device answered."
            )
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

// Detail card for one Wi-Fi device saved in a scan session file, opened by
// tapping its row in the scan session sheet. Same fields as the live Wi-Fi
// card, read from the wifi_* table of the scan file.
struct ScanWifiDetailView: View {
    let device: ScanWifiDevice
    let sessionName: String
    let onClose: () -> Void
    private let info: DetectionInfoText?

    init(device: ScanWifiDevice, sessionName: String, onClose: @escaping () -> Void) {
        self.device = device
        self.sessionName = sessionName
        self.onClose = onClose
        if device.flagged {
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
                    if device.flagged {
                        flagPanel
                    }
                    devicePanel
                    WifiServicesPanel(services: device.serviceList)
                    WifiEvidencePanel(evidence: device.evidence)
                    whenPanel
                }
                .padding(16)
            }
            .background(Theme.ink.ignoresSafeArea())
            .navigationTitle("Wi-Fi device")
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ScanCategoryBadge(category: device.flagged ? device.type : device.kind, matched: device.flagged)
                if device.flagged && !device.conf.isEmpty {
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
            Text("\(device.kind.isEmpty ? "Device" : device.kind) · \(device.address)")
                .font(.footnote.monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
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

    private var flagPanel: some View {
        Panel {
            VStack(spacing: 0) {
                sectionHeader("Why it was flagged")
                ScanDetailRow(
                    label: "Match",
                    value: device.whyFlagged.isEmpty ? "Flagged as \(device.type)" : device.whyFlagged,
                    first: true
                )
                if let info = info, !info.explain.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(info.title.isEmpty ? device.type : info.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(Theme.mint)
                            .textCase(.uppercase)
                            .tracking(0.6)
                        Text(info.explain)
                            .font(.footnote)
                            .foregroundColor(.white.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(Metrics.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let info = info, !info.why.isEmpty {
                    ScanDetailRow(label: "Why it flagged", value: info.why)
                }
                if let info = info, !info.tip.isEmpty {
                    ScanDetailRow(label: "What to do", value: info.tip)
                }
            }
        }
    }

    private var devicePanel: some View {
        Panel {
            sectionHeader("Device")
            ScanDetailRow(
                label: "IP address",
                value: device.address,
                mono: true,
                note: "Address on the Wi-Fi network this iPhone was joined to during the scan.",
                first: true
            )
            ScanDetailRow(label: "Name", value: device.displayName == device.address ? "No name given" : device.displayName, note: device.displayName == device.address ? "The device gave no name of its own; the row shows its address." : "The name from its UPnP description or its web page title.")
            ScanDetailRow(label: "Kind", value: device.kind.isEmpty ? "Device" : device.kind)
            ScanDetailRow(label: "Type code", value: device.flagged ? device.type : "Not flagged", mono: true, note: device.flagged ? "The firmware's Wi-Fi detection type for this match." : "No firmware Wi-Fi rule, camera brand word or open camera port matched.")
            ScanDetailRow(label: "Model", value: device.model.isEmpty ? "Not given" : device.model)
            ScanDetailRow(label: "Device page", value: device.heading.isEmpty ? "None" : device.heading)
            ScanDetailRow(label: "Vendor label", value: device.vendor.isEmpty ? "None" : device.vendor)
            ScanDetailRow(label: "Confidence", value: device.conf.isEmpty ? "None" : device.conf, mono: true)
            ScanDetailRow(label: "Scan file", value: sessionName, mono: true, note: "In SquachWatch-Logs/Scans, visible in the Files app under On My iPhone > Squatcher.")
        }
    }

    private var whenPanel: some View {
        Panel {
            sectionHeader("When")
            ScanDetailRow(
                label: "First seen",
                value: timeValue(device.firstSeen),
                note: "First time this device answered the Wi-Fi scan during the scan session.",
                first: true
            )
            ScanDetailRow(
                label: "Last seen",
                value: timeValue(device.lastSeen),
                note: "Last time the device answered during the scan session."
            )
        }
    }

    private func timeValue(_ date: Date?) -> String {
        guard let date = date else { return "Unknown" }
        return "\(DetectionLogStore.longDate(date)) · \(DetectionLogStore.zonedTime(date))"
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

// Open services of a Wi-Fi device: UPnP plus every port that accepted a
// connection ("HTTP:80", "RTSP:554", "Cast:8008/8009"...). Shared by the live
// Wi-Fi card and the scan session Wi-Fi card.
private struct WifiServicesPanel: View {
    let services: [String]

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 0) {
                Text("Open services")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.textSecondary)
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                RowDivider()
                ScanDetailRow(
                    label: "Services found (\(services.count))",
                    value: services.isEmpty ? "None" : services.joined(separator: "\n"),
                    mono: true,
                    note: services.isEmpty ? "No probed port answered and the device did not answer a UPnP search." : "UPnP = answered the UPnP search. HTTP, RTSP, SSH, IPP, Cast, Dahua and XMeye = the port accepted a connection.",
                    first: true
                )
            }
        }
    }
}

// What the Wi-Fi device said about itself: UPnP description, web page title,
// Server and login realm headers, RTSP and SSH banners.
private struct WifiEvidencePanel: View {
    let evidence: String

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 0) {
                Text("Evidence")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.textSecondary)
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                RowDivider()
                ScanDetailRow(
                    label: "What the device said",
                    value: evidence.isEmpty ? "Nothing" : evidence,
                    note: evidence.isEmpty ? "The device answered on an open port but gave no banner or UPnP description." : "Text the device itself sent: UPnP fields, web page title, HTTP headers, RTSP reply or SSH banner.",
                    first: true
                )
            }
        }
    }
}
