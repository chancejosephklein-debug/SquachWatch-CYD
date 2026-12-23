import SwiftUI

// Nearby Wi-Fi on the Watch tab: the same public-database lookup as the
// Signals tab, right under the live Bluetooth display. iPhone gives apps no
// live Wi-Fi scan (Apple TN3111), so these rows are networks that wardrivers
// recorded near here, not readings from this iPhone's radio, and the card
// says so. One lookup feeds this card and the Signals panel, and the last
// result is saved in settings, so one WiGLE query goes a long way. The nearest
// three show first; All opens the rest of the list right here.
struct WatchWifiCard: View {
    @ObservedObject var wifiLookup: WifiLookupManager
    @ObservedObject var location: LocationManager
    // The radius, WiGLE key and tab switch all come from the Signals tab's
    // own settings, so both tabs always look up the same thing.
    @Binding var wifiRadius: Double
    let wigleName: String
    let wigleToken: String

    private static let glanceCount = 3
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nearby Wi-Fi · public database")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 4)
            Panel {
                lookupRow
                RowDivider()
                radiusRow
                if !wifiLookup.networks.isEmpty {
                    RowDivider()
                    summaryRow
                    ForEach(glanceNetworks) { net in
                        RowDivider()
                        glanceRow(net)
                    }
                }
            }
            Text("Past sightings from public wardriving databases, not a live Wi-Fi scan: iPhone hides nearby Wi-Fi from apps. The last result is saved on this iPhone, so one lookup also shows after a relaunch and on the Signals tab.")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var glanceNetworks: [NearbyNetwork] {
        if showAll || wifiLookup.networks.count <= WatchWifiCard.glanceCount { return wifiLookup.networks }
        return Array(wifiLookup.networks.prefix(WatchWifiCard.glanceCount))
    }

    private var dotColor: Color {
        if wifiLookup.isLoading || wifiLookup.errorText != nil { return Theme.amber }
        return wifiLookup.totalCount > 0 ? Theme.mint : Theme.textTertiary
    }

    private var lookupRow: some View {
        DotRow(
            color: dotColor,
            title: "Look up networks near me",
            subtitle: wifiLookup.statusText
        ) {
            if wifiLookup.isLoading {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(Theme.mint)
                    .frame(width: 64, height: 32)
            } else {
                SmallButton(
                    title: wifiLookup.hasSearched ? "Again" : "Look Up",
                    systemImage: "wifi",
                    tint: Theme.mint
                ) {
                    lookup()
                }
                .disabled(location.latitude == nil)
                .opacity(location.latitude == nil ? 0.4 : 1)
                .accessibilityLabel("Look up nearby Wi-Fi networks in public databases")
            }
        }
    }

    private var radiusRow: some View {
        HStack(spacing: 10) {
            Text("Radius")
                .font(.footnote.weight(.semibold))
                .foregroundColor(Theme.textSecondary)
            Picker("Radius", selection: $wifiRadius) {
                Text("100 m").tag(100.0)
                Text("300 m").tag(300.0)
                Text("1 km").tag(1000.0)
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 10)
    }

    private var summaryText: String {
        var parts: [String] = [
            "\(wifiLookup.openTotal) open",
            "\(wifiLookup.weakTotal) weak (open or WEP)",
        ]
        if !wifiLookup.sourcesText.isEmpty { parts.append("from \(wifiLookup.sourcesText)") }
        return parts.joined(separator: " · ")
    }

    private var summaryRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(wifiLookup.totalCount) recorded \(wifiLookup.totalCount == 1 ? "network" : "networks")")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Text(summaryText)
                    .font(.caption)
                    .foregroundColor(wifiLookup.openTotal > 0 ? Theme.amber : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if wifiLookup.networks.count > WatchWifiCard.glanceCount || showAll {
                SmallButton(
                    title: showAll ? "Less" : "All \(wifiLookup.networks.count)",
                    systemImage: showAll ? "chevron.up" : "chevron.down",
                    tint: Theme.sky
                ) {
                    showAll.toggle()
                }
                .accessibilityLabel(showAll ? "Show fewer networks" : "Show all \(wifiLookup.networks.count) networks")
            }
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 10)
    }

    private func glanceRow(_ net: NearbyNetwork) -> some View {
        HStack(spacing: 10) {
            Image(systemName: net.security.isOpen ? "lock.open.fill" : "lock.fill")
                .font(.caption.weight(.semibold))
                .foregroundColor(net.security.isOpen ? Theme.amber : (net.security == .wep ? Theme.coral : Theme.mint))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(net.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(net.ssid.isEmpty ? Theme.textSecondary : .white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(glanceSubtitle(net))
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(net.security.isWeak ? Theme.amber : Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text(WifiLookupManager.distanceText(net.distance))
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundColor(.white)
                Text(net.source)
                    .font(.caption2)
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private func glanceSubtitle(_ net: NearbyNetwork) -> String {
        var parts = [net.security.rawValue]
        if net.channel > 0 { parts.append("ch \(net.channel)") }
        return parts.joined(separator: " · ")
    }

    private func lookup() {
        guard let lat = location.latitude, let lon = location.longitude else { return }
        wifiLookup.lookup(lat: lat, lon: lon, radius: wifiRadius, wigleName: wigleName, wigleToken: wigleToken)
    }
}
