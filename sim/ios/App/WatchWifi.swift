import SwiftUI

// Wi-Fi scan on the Watch tab: the same live scan of the joined network as the
// Signals tab, right under the live Bluetooth display. It runs with every
// Squatcher scan. Flagged devices (FLOCK, AXON, CAMERA...) show first; the
// first three show here and All opens the rest of the list. The card uses the
// shared Section layout so its heading and footnote match the other tabs.
struct WatchWifiCard: View {
    @ObservedObject var wifi: WifiLanScanner

    private static let glanceCount = 3
    @State private var showAll = false
    @State private var picked: WifiPick?

    var body: some View {
        InstrumentSection(
            icon: "wifi",
            tint: Theme.sky,
            title: "Wi-Fi scan · this network",
            trailing: wifi.devices.isEmpty ? nil : "\(wifi.devices.count)",
            note: "Checks only the Wi-Fi network this iPhone is joined to: the router, devices that answer a UPnP search, and hosts with open web, camera or RTSP ports. iPhone does not let apps list neighboring networks."
        ) {
            statusRow
            if !wifi.devices.isEmpty {
                RowDivider()
                summaryRow
                LazyVStack(spacing: 0) {
                    ForEach(Array(glanceDevices.enumerated()), id: \.element.id) { item in
                        RowDivider()
                        Button {
                            picked = WifiPick(device: item.element)
                        } label: {
                            WifiDeviceRow(device: item.element, compact: true)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityLabel("\(item.element.name), \(item.element.subtitle). Show all details")
                        .accessibilityHint("Shows the IP, services, evidence, first and last seen, and why it was flagged.")
                    }
                }
            }
        }
        .sheet(item: $picked) { pick in
            // Look the device up again on every redraw so an open card stays
            // current while sweeps run; fall back to the row that was tapped.
            WifiDeviceDetailView(device: wifi.devices.first(where: { $0.ip == pick.id }) ?? pick.device) {
                picked = nil
            }
            .presentationDragIndicator(.visible)
        }
    }

    private var glanceDevices: [WifiLanDevice] {
        if showAll || wifi.devices.count <= WatchWifiCard.glanceCount { return wifi.devices }
        return Array(wifi.devices.prefix(WatchWifiCard.glanceCount))
    }

    private var flaggedCount: Int { wifi.devices.filter { $0.flagged }.count }

    private var dotColor: Color {
        if wifi.isScanning { return Theme.amber }
        if !wifi.onWifi { return Theme.textTertiary }
        return flaggedCount > 0 ? Theme.mint : (wifi.devices.isEmpty ? Theme.textTertiary : Theme.sky)
    }

    private var statusRow: some View {
        DotRow(
            color: dotColor,
            title: wifi.onWifi ? wifi.networkText : "Wi-Fi scan",
            subtitle: wifi.isScanning && !wifi.progressText.isEmpty ? wifi.progressText : wifi.statusText,
            digits: true
        ) {
            if wifi.isScanning {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(Theme.mint)
                    .frame(width: 64, height: 32)
            } else {
                SmallButton(title: "Scan", systemImage: "wifi", tint: Theme.mint) {
                    wifi.scanNow()
                }
                .accessibilityLabel("Scan the Wi-Fi network this iPhone is joined to")
            }
        }
    }

    private var summaryRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(wifi.devices.count) \(wifi.devices.count == 1 ? "device" : "devices") on this network")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Text(flaggedCount > 0 ? "\(flaggedCount) flagged · runs with every Squatcher scan" : "Nothing flagged · runs with every Squatcher scan")
                    .font(.caption)
                    .foregroundColor(flaggedCount > 0 ? Theme.mint : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if wifi.devices.count > WatchWifiCard.glanceCount || showAll {
                SmallButton(
                    title: showAll ? "Less" : "All \(wifi.devices.count)",
                    systemImage: showAll ? "chevron.up" : "chevron.down",
                    tint: Theme.sky
                ) {
                    showAll.toggle()
                }
                .accessibilityLabel(showAll ? "Show fewer devices" : "Show all \(wifi.devices.count) devices")
            }
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 10)
    }
}

// One Wi-Fi device row, shared by the Watch card, the Signals panel and the
// scan session sheet. Flagged rows show their type code in the mint capsule
// (FLOCK, AXON, CAMERA...), others their kind (ROUTER, TV...).
struct WifiDeviceRow: View {
    let device: WifiLanDevice
    var compact = false
    // v20: true when this host address was not stored before today.
    var newHere = false

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            ScanCategoryBadge(category: device.flagged ? device.type : device.kind, matched: device.flagged)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(device.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if newHere {
                        Text("NEW HERE")
                            .font(.system(size: 8, weight: .heavy))
                            .foregroundColor(Theme.sky)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Theme.sky.opacity(0.14), in: Capsule())
                            .overlay(Capsule().stroke(Theme.sky.opacity(0.28), lineWidth: 1))
                            .fixedSize()
                            .accessibilityLabel("Not seen on this network before today")
                    }
                }
                Text(device.subtitle)
                    .font(.caption.monospacedDigit())
                    .foregroundColor(device.flagged ? Theme.mint : Theme.textSecondary)
                    .lineLimit(compact ? 1 : 2)
                if !device.evidence.isEmpty {
                    Text(device.evidence)
                        .font(.caption2)
                        .foregroundColor(Theme.textTertiary)
                        .lineLimit(compact ? 1 : 3)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 5) {
                // A device with no name of its own already shows its address as
                // the title; do not print it again on the right.
                if device.name != device.ip {
                    Text(device.ip)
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
}
