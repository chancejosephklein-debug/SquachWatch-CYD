import Foundation
import SwiftUI

// The firmware's own words for a detection, looked up by the type code, vendor
// label and name that the log row carries. A FLOCK row resolves to the device
// page the watch would show for the same match (FLOCK CAMERA, FLOCK BLE,
// FLOCK POWER for the external battery, FLOCK SETUP, FLOCK HOTSPOT, LITEON
// CHIP, WIFI MODULE, FACTORY MAC or FLOCK MAYBE); a row with no device page
// gets its type's paragraph. The text lives in the engine's detection_info.cpp
// and device_info.cpp, reached through sqw_ios_detect_info().
struct DetectionInfoText: Equatable {
    let title: String
    let head: String
    let why: String
    let tip: String
    let explain: String

    static func load(type: String, vendor: String, name: String) -> DetectionInfoText? {
        guard let raw = sqw_ios_detect_info(type, vendor, name) else { return nil }
        let json = String(cString: raw)
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let row = object as? [String: Any] else { return nil }
        return DetectionInfoText(
            title: row["title"] as? String ?? "",
            head: row["head"] as? String ?? "",
            why: row["why"] as? String ?? "",
            tip: row["tip"] as? String ?? "",
            explain: row["explain"] as? String ?? ""
        )
    }
}

// The full detail card for one Log tab row: every column of the CSV row, the
// date and time written out, and what the firmware knows about the device
// (for a FLOCK row: which Flock gear the match is and how sure that is).
struct LogDetailView: View {
    let entry: DetectionEntry
    let fileName: String
    let onClose: () -> Void
    // Looked up once when the card opens, not again on every redraw.
    private let info: DetectionInfoText?

    init(entry: DetectionEntry, fileName: String, onClose: @escaping () -> Void) {
        self.entry = entry
        self.fileName = fileName
        self.onClose = onClose
        self.info = DetectionInfoText.load(type: entry.type, vendor: entry.vendor, name: entry.name)
    }

    private var timestampLine: String {
        guard let when = entry.when else {
            return "Watch uptime \(entry.whenRaw) ms (clock was not set)"
        }
        return "\(DetectionLogStore.longDate(when)) · \(DetectionLogStore.zonedTime(when))"
    }

    private var channelValue: String {
        guard entry.channel >= 0 else { return "Not in this row" }
        return "\(entry.channel)"
    }

    private var channelNote: String {
        if entry.channel < 0 { return "This older row has no channel column." }
        if entry.channel > 0 { return "Wi-Fi channel the radio heard it on." }
        return "0 means no channel: Bluetooth rows carry none."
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
                    devicePanel
                    signalPanel
                    wherePanel
                    sourcePanel
                }
                .padding(16)
            }
            .background(Theme.ink.ignoresSafeArea())
            .navigationTitle("Log detail")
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
        Panel {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.type)
                        .font(.system(.title2, design: .monospaced).weight(.bold))
                        .foregroundColor(.white)
                    if !entry.source.isEmpty {
                        Text(entry.source)
                            .font(.subheadline)
                            .foregroundColor(Theme.textSecondary)
                            .lineLimit(2)
                    }
                }
                if let info = info, !info.head.isEmpty {
                    Text(info.head)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.mint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(timestampLine)
                    .font(.footnote.monospacedDigit())
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Metrics.rowPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func infoPanel(_ info: DetectionInfoText) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: 8) {
                Text(info.title.isEmpty ? entry.type : info.title)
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
                RowDivider()
                detailRow("Why it flagged", info.why)
            }
            if !info.tip.isEmpty {
                RowDivider()
                detailRow("What to do", info.tip)
            }
        }
    }

    private var whenPanel: some View {
        Panel {
            sectionHeader("When")
            if let when = entry.when {
                detailRow("Date", DetectionLogStore.longDate(when))
                RowDivider()
                detailRow("Time", DetectionLogStore.zonedTime(when), note: "Local time on the iPhone, with its time zone.")
                RowDivider()
                detailRow("UTC", DetectionLogStore.utcText(when), mono: true)
                RowDivider()
                detailRow("Row timestamp", entry.whenRaw, mono: true, note: "The first column of the log row, as the firmware wrote it.")
            } else {
                detailRow("Row timestamp", entry.whenRaw, mono: true, note: "The watch clock was not set when this row was written, so the value is the watch's uptime in milliseconds, not a date.")
            }
        }
    }

    private var devicePanel: some View {
        Panel {
            sectionHeader("Device")
            if let info = info, !info.title.isEmpty {
                detailRow("Kind", info.title)
                RowDivider()
            }
            detailRow("Type code", entry.type, mono: true)
            RowDivider()
            detailRow("Vendor label", entry.vendor.isEmpty ? "None" : entry.vendor)
            RowDivider()
            detailRow(
                "Name",
                entry.name.isEmpty ? "None" : entry.name,
                note: entry.name.isEmpty
                    ? "This row carries no advertised name or network name."
                    : "The name the device advertised, or the network name for a Wi-Fi row."
            )
            RowDivider()
            detailRow("Address", entry.mac.isEmpty ? "None" : entry.mac, mono: true, note: "MAC address (BSSID for a Wi-Fi row) of the radio.")
        }
    }

    private var signalPanel: some View {
        Panel {
            sectionHeader("Signal")
            detailRow("RSSI", "\(entry.rssi) dBm", mono: true, note: "Signal strength in dBm. Closer to zero is stronger; more negative is farther.")
            RowDivider()
            detailRow("Channel", channelValue, mono: true, note: channelNote)
        }
    }

    private var wherePanel: some View {
        Panel {
            sectionHeader("Where")
            if entry.hasLocation {
                detailRow("Latitude", entry.lat, mono: true)
                RowDivider()
                detailRow("Longitude", entry.lon, mono: true)
                RowDivider()
                detailRow("Accuracy", entry.accuracy.isEmpty ? "Not given" : entry.accuracy, note: "The phone's own position when this row was written.")
            } else {
                detailRow("Location", "None in this row", note: "The phone had no GPS fix when the row was written.")
            }
        }
    }

    private var sourcePanel: some View {
        Panel {
            sectionHeader("In the log file")
            detailRow("File", fileName, mono: true)
            RowDivider()
            detailRow("Line", "\(entry.id)", mono: true)
            RowDivider()
            detailRow("Raw row", entry.raw, mono: true, note: "Columns: when,type,rssi,mac,channel,vendor,name,lat,lon,acc")
        }
    }

    // MARK: Pieces

    // Small caps section title with the hairline under it, as one child, so
    // the panels stay well inside SwiftUI's ten-child ViewBuilder limit.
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

    private func detailRow(_ label: String, _ value: String, mono: Bool = false, note: String? = nil) -> some View {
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
