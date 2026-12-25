import SwiftUI

// Builds the drive report text, saves it in Documents/SquachWatch-Logs/Reports,
// and holds the scan file storage helpers (size, retention cleanup).
enum DriveReport {
    static func logsFolder() -> URL {
        let fm = FileManager.default
        let documents = (try? fm.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        let folder = documents.appendingPathComponent("SquachWatch-Logs", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func scanFolder() -> URL {
        logsFolder().appendingPathComponent("Scans", isDirectory: true)
    }

    static func scanFiles() -> [URL] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: scanFolder().path)) ?? []
        return names
            .filter { $0.hasPrefix("scan-") && $0.hasSuffix(".csv") }
            .map { scanFolder().appendingPathComponent($0) }
    }

    static func scanBytes() -> Int {
        var total = 0
        for url in scanFiles() {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = (attrs[.size] as? NSNumber)?.intValue {
                total += size
            }
        }
        return total
    }

    static func sizeText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private static let nameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    // scan-YYYYMMDD-HHMMSS.csv or scan-YYYYMMDD-HHMMSS-N.csv, in local time.
    static func scanDate(_ url: URL) -> Date? {
        let name = url.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("scan-") else { return nil }
        let rest = name.dropFirst(5)
        let parts = rest.split(separator: "-")
        guard parts.count >= 2 else { return nil }
        if let date = nameFormatter.date(from: "\(parts[0])-\(parts[1])") {
            return date
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let modified = attrs[.modificationDate] as? Date {
            return modified
        }
        return nil
    }

    // Deletes scan files older than `days` (0 keeps all). The running scan
    // and the detection logs stay. Returns the number of files removed.
    @discardableResult
    static func deleteScans(olderThan days: Int, livePath: String) -> Int {
        guard days > 0 else { return 0 }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        var removed = 0
        for url in scanFiles() {
            if !livePath.isEmpty && url.path == livePath { continue }
            guard let date = scanDate(url), date < cutoff else { continue }
            if (try? FileManager.default.removeItem(at: url)) != nil {
                removed += 1
            }
        }
        return removed
    }

    // One report file per day; a rebuild replaces it.
    static func writeReport(_ text: String, now: Date = Date()) -> URL? {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyyMMdd"
        let dir = logsFolder().appendingPathComponent("Reports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("drive-report-\(day.string(from: now)).txt")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}

// The report lines built from the live stores: today's detections, scans,
// joined Wi-Fi network, saved area list and siren events.
enum DriveReportBuilder {
    static func build(
        log: DetectionLogStore,
        scanLog: ScanLogStore,
        area: AreaSightingsStore,
        siren: SirenLogStore,
        wifi: WifiLanScanner,
        now: Date = Date()
    ) -> [String] {
        var lines: [String] = []
        let stamp = DateFormatter()
        stamp.dateStyle = .medium
        stamp.timeStyle = .short
        lines.append("SQUATCHER DRIVE REPORT")
        lines.append("Generated: \(stamp.string(from: now))")
        lines.append("App: Squatcher \(AppInfo.version) (SquatchWatch \(AppInfo.firmware))")
        lines.append("")

        // Detections from the firmware log. Totals cover every field row in
        // the open file; demo test rows are left out and only counted.
        lines.append("DETECTIONS — \(log.dayTitle.isEmpty ? "no log file" : log.dayTitle)")
        let entries = log.entries
        if log.rowCount == 0 {
            lines.append("  No detections in this log.")
            if log.hiddenTestRows > 0 {
                lines.append("  Test rows left out: \(log.hiddenTestRows)")
            }
        } else {
            let types = log.typeCounts
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .map { "\($0.key) \($0.value)" }
                .joined(separator: ", ")
            lines.append("  Rows: \(log.rowCount)\(log.isTrimmed ? " (newest \(entries.count) shown)" : "")")
            if log.hiddenTestRows > 0 {
                lines.append("  Test rows left out: \(log.hiddenTestRows)")
            }
            lines.append("  Types: \(types.isEmpty ? "none" : types)")
            lines.append("  Strongest: \(log.strongestRssi.map { "\($0) dBm" } ?? "—")")
            if let low = log.firstDetection, let high = log.lastDetection {
                lines.append("  Time span: \(DetectionLogStore.clockTime(low))–\(DetectionLogStore.clockTime(high))")
            }
            lines.append("  Rows (newest first):")
            for e in entries.prefix(100) {
                var parts = [e.timeText, e.type, "\(e.rssi) dBm"]
                if !e.name.isEmpty { parts.append(e.name) }
                if e.hasLocation { parts.append("(\(e.lat), \(e.lon))") }
                lines.append("    " + parts.joined(separator: "  "))
            }
            if entries.count > 100 {
                lines.append("    ... \(entries.count - 100) more rows in \(log.fileName)")
            }
        }
        lines.append("")

        // Scan sessions opened today.
        let today = scanLog.sessions.filter { session in
            guard let started = session.started else { return false }
            return Calendar.current.isDateInToday(started)
        }
        lines.append("SCANS (today)")
        if today.isEmpty {
            lines.append("  No scans opened today.")
        } else {
            let total = today.reduce(0) { $0 + $1.durationSeconds }
            let adverts = today.reduce(0) { $0 + $1.adverts }
            let running = today.contains { $0.live }
            lines.append("  Sessions: \(today.count)\(running ? " (one running now)" : "")")
            lines.append("  Total time: \(ScanLogStore.durationText(total))")
            lines.append("  Adverts: \(adverts)")
            var matched: [String: (type: String, name: String, best: Int, scans: Int)] = [:]
            for session in today {
                for device in session.devices where device.isMatch {
                    let key = "\(device.type)|\(device.displayName)"
                    if var hit = matched[key] {
                        hit.best = max(hit.best, device.bestRssi)
                        hit.scans += 1
                        matched[key] = hit
                    } else {
                        matched[key] = (device.type, device.displayName, device.bestRssi, 1)
                    }
                }
            }
            if matched.isEmpty {
                lines.append("  Flagged devices heard: none")
            } else {
                lines.append("  Flagged devices heard:")
                for hit in matched.values.sorted(by: { $0.best > $1.best }) {
                    lines.append("    \(hit.type)  \(hit.name)  best \(hit.best) dBm  (\(hit.scans) \(hit.scans == 1 ? "scan" : "scans"))")
                }
            }
        }
        lines.append("")

        // Wi-Fi network the phone is joined to.
        lines.append("WI-FI (joined network)")
        if wifi.onWifi {
            let flagged = wifi.devices.filter { $0.flagged }.count
            lines.append("  \(wifi.networkText)")
            lines.append("  \(wifi.devices.count) \(wifi.devices.count == 1 ? "device" : "devices"), \(flagged) flagged")
            for device in wifi.devices where device.flagged {
                lines.append("    \(device.type)  \(device.name)  \(device.ip)  \(device.evidence)")
            }
        } else {
            lines.append("  Not on Wi-Fi.")
        }
        lines.append("")

        // Saved area sightings.
        lines.append("AREA LIST (saved flagged sightings)")
        lines.append("  Saved: \(area.sightings.count)")
        let todayArea = area.sightings.filter { Calendar.current.isDateInToday($0.lastSeen) }
        lines.append("  Heard today: \(todayArea.count)")
        for sighting in area.sightings.prefix(50) {
            lines.append("    \(sighting.type)  \(sighting.displayName)  best \(sighting.bestRssi) dBm  last \(DetectionLogStore.zonedTime(sighting.lastSeen))  (\(String(format: "%.5f", sighting.lat)), \(String(format: "%.5f", sighting.lon)))")
        }
        lines.append("")

        // Siren events today.
        lines.append("SIREN EVENTS (today)")
        lines.append("  Count: \(siren.todayCount)")
        lines.append("  Total time: \(ScanLogStore.durationText(Int(siren.todaySeconds.rounded())))")
        if !siren.lastPattern.isEmpty {
            lines.append("  Last pattern: \(siren.lastPattern)")
        }
        lines.append("")
        lines.append("END OF REPORT")
        return lines
    }
}

// Log tab > Report: today's summary, the shareable drive report, and the scan
// file storage controls (size, retention, light files).
struct DriveReportView: View {
    @ObservedObject var log: DetectionLogStore
    @ObservedObject var scanLog: ScanLogStore
    @ObservedObject var area: AreaSightingsStore
    @ObservedObject var siren: SirenLogStore
    @ObservedObject var wifi: WifiLanScanner
    @ObservedObject var nearbyWifi: NearbyWifiSensor
    @ObservedObject var store: ObservationStore

    @AppStorage(FieldKeys.retentionDays) private var retention = 30
    @AppStorage(FieldKeys.lightLog) private var lightLog = false
    @AppStorage(FieldKeys.reportKind) private var kindRaw = ReportKind.daily.rawValue
    @AppStorage(FieldKeys.reportFormat) private var formatRaw = ReportFormat.text.rawValue

    @State private var reportLines: [String] = []
    @State private var building = false
    @State private var reportURL: URL?
    @State private var storageText = ""
    @State private var confirmDelete = false
    @State private var deleteMessage = ""
    @State private var areaFileExists = false
    @State private var deleteCount = 0
    @State private var deleteBytes = 0

    private struct RetentionChoice: Identifiable {
        let days: Int
        let title: String
        var id: Int { days }
    }

    private static let retentionChoices: [RetentionChoice] = [
        RetentionChoice(days: 7, title: "7 days"),
        RetentionChoice(days: 30, title: "30 days"),
        RetentionChoice(days: 90, title: "90 days"),
        RetentionChoice(days: 0, title: "Keep all"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            glancePanel
            reportPanel
            exportPanel
            storagePanel
        }
        .onAppear { rebuild() }
        .onChange(of: log.rowCount) { _ in refreshStorage() }
        .onChange(of: scanLog.sessions.count) { _ in refreshStorage() }
        .onChange(of: kindRaw) { _ in rebuild() }
        .onChange(of: formatRaw) { _ in rebuild() }
        .onChange(of: store.ready) { _ in rebuild() }
        .confirmationDialog(
            "Delete \(deleteCount) scan \(deleteCount == 1 ? "file" : "files") older than \(retention) days?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete old scans", role: .destructive) { deleteOld() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes \(DriveReport.sizeText(deleteBytes)) from SquachWatch-Logs/Scans. The running scan and the detection logs stay. This cannot be undone.")
        }
    }

    // MARK: Glance

    private var todayScans: [ScanSession] {
        scanLog.sessions.filter { session in
            guard let started = session.started else { return false }
            return Calendar.current.isDateInToday(started)
        }
    }

    private var flaggedToday: Int {
        let today = todayScans
        var ids: Set<String> = []
        for session in today {
            for device in session.devices where device.isMatch {
                ids.insert("\(device.type)|\(device.displayName)")
            }
        }
        return ids.count
    }

    private var glancePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "doc.text.image", tint: Theme.sky, title: "Today at a glance")
            Panel {
                glanceRow("Detections", log.files.isEmpty ? "No log yet" : "\(log.rowCount) · \(log.dayTitle)")
                RowDivider()
                glanceRow("Scan sessions", todayScans.isEmpty ? "None today" : "\(todayScans.count) · \(flaggedToday) flagged heard")
                RowDivider()
                glanceRow("Siren events", siren.todayCount == 0 ? "None today" : "\(siren.todayCount) · \(ScanLogStore.durationText(Int(siren.todaySeconds.rounded())))")
                RowDivider()
                glanceRow("Area list", area.sightings.isEmpty ? "No saved sightings" : "\(area.sightings.count) saved")
                RowDivider()
                glanceRow("Wi-Fi scan", wifi.onWifi ? "\(wifi.devices.count) devices · \(wifi.devices.filter { $0.flagged }.count) flagged" : "Not on Wi-Fi")
                RowDivider()
                glanceRow("Nearby Wi-Fi sensor", nearbyWifi.rows.isEmpty ? nearbyWifi.status : "\(nearbyWifi.rows.count) networks · \(nearbyWifi.flaggedCount) flagged")
                RowDivider()
                glanceRow("History store", "\(store.stats.observations) observations · \(store.stats.profiles) profiles · \(store.stats.matches) matched groups")
            }
        }
    }

    private func glanceRow(_ title: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
            Spacer(minLength: 6)
            Text(value)
                .font(.footnote.monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 11)
    }

    // MARK: Report

    private var reportPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "list.clipboard", tint: Theme.mint, title: "Reporting center", trailing: reportFormat.title)
            Panel {
                VStack(alignment: .leading, spacing: 8) {
                    PanelLabel("Report kind")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(ReportKind.allCases) { kind in
                                SelectChip(title: kind.title, systemImage: kind.symbol, selected: reportKind == kind) {
                                    kindRaw = kind.rawValue
                                }
                                .accessibilityAddTraits(reportKind == kind ? [.isSelected] : [])
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    HStack(spacing: 8) {
                        Text("FORMAT")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.8)
                            .foregroundColor(Theme.textSecondary)
                        ForEach(ReportFormat.allCases) { format in
                            SelectChip(title: format.title, selected: reportFormat == format) {
                                formatRaw = format.rawValue
                            }
                            .accessibilityAddTraits(reportFormat == format ? [.isSelected] : [])
                        }
                        Spacer(minLength: 6)
                        if building {
                            Text("Building...")
                                .font(.caption)
                                .foregroundColor(Theme.textTertiary)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.top, 12)
                .padding(.bottom, 4)
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text(reportLines.prefix(40).joined(separator: "\n"))
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundColor(Theme.textSecondary)
                        .lineSpacing(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    if reportLines.count > 40 {
                        Text("\(reportLines.count - 40) more lines in the shared report.")
                            .font(.caption)
                            .foregroundColor(Theme.textTertiary)
                    }
                }
                .padding(Metrics.rowPadding)
                RowDivider()
                HStack(spacing: 10) {
                    if let url = reportURL {
                        ShareLink(item: url) {
                            Label("Share \(reportFormat.title) report", systemImage: "square.and.arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(Theme.onAccent)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(Theme.mint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .contentShape(Rectangle())
                        }
                    } else {
                        Text("Report file not ready.")
                            .font(.footnote)
                            .foregroundColor(Theme.textTertiary)
                    }
                    SmallButton(title: "Rebuild", systemImage: "arrow.clockwise", tint: Theme.sky) {
                        rebuild()
                    }
                    .accessibilityLabel("Rebuild the report from current data")
                }
                .padding(Metrics.rowPadding)
            }
            NoteText("Every report is built from real stored records and saved in SquachWatch-Logs/Reports. Daily is the drive report; Bluetooth, Wi-Fi, Siren, Area and Weekly come from the history store. Each report ends with its data limits.")
        }
    }

    // MARK: Export

    private var exportPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "square.and.arrow.up", tint: Theme.amber, title: "Export")
            Panel {
                if areaFileExists {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Saved area list")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                            Text("area-sightings.json · \(area.sightings.count) \(area.sightings.count == 1 ? "sighting" : "sightings")")
                                .font(.footnote)
                                .foregroundColor(Theme.textSecondary)
                        }
                        Spacer(minLength: 6)
                        ShareLink(item: area.fileURL) {
                            Label("Share", systemImage: "square.and.arrow.up")
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(Theme.sky)
                                .padding(.horizontal, 13)
                                .frame(height: 36)
                                .background(Theme.sky.opacity(0.14), in: Capsule())
                                .overlay(Capsule().stroke(Theme.sky.opacity(0.28), lineWidth: 1))
                                .padding(.vertical, 4)
                        }
                        .accessibilityLabel("Share the saved area list file")
                    }
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 10)
                } else {
                    Text("No saved area list yet. Sightings are saved when a flagged Bluetooth device is heard with a position fix.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .padding(Metrics.rowPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: Storage

    private var storagePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "externaldrive.fill", tint: Theme.sky, title: "Scan file storage")
            Panel {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Scan files")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Text(storageText)
                            .font(.footnote.monospacedDigit())
                            .foregroundColor(Theme.textSecondary)
                    }
                    Spacer(minLength: 6)
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 11)
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("DELETE SCAN FILES OLDER THAN")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Theme.textSecondary)
                        .tracking(0.8)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(DriveReportView.retentionChoices) { choice in
                                SelectChip(title: choice.title, selected: retention == choice.days) {
                                    retention = choice.days
                                    deleteMessage = ""
                                }
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.top, 12)
                .padding(.bottom, 4)
                RowDivider()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Light scan files")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Text("Leaves the payload hex out of new scan files to keep long drives small. Names, types, signal and positions stay.")
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Toggle("", isOn: $lightLog)
                        .labelsHidden()
                        .tint(Theme.mint)
                        .accessibilityLabel("Light scan files")
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 11)
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        let c = deleteCandidates
                        deleteCount = c.count
                        deleteBytes = c.bytes
                        confirmDelete = true
                    } label: {
                        Label("Delete old scans", systemImage: "trash.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(retention == 0 ? Theme.textTertiary : Theme.coral)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(
                                (retention == 0 ? Theme.textTertiary : Theme.coral).opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke((retention == 0 ? Theme.textTertiary : Theme.coral).opacity(0.25), lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressButtonStyle())
                    .disabled(retention == 0 || deleteCandidates.count == 0)
                    .accessibilityLabel("Delete scan files older than the chosen days")
                    if retention == 0 {
                        Text("Keep all: nothing is deleted.")
                            .font(.footnote)
                            .foregroundColor(Theme.textTertiary)
                    } else if deleteCandidates.count == 0 {
                        Text("No scan files are older than \(retention) days. Files appear here as they age.")
                            .font(.footnote)
                            .foregroundColor(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if !deleteMessage.isEmpty {
                        Text(deleteMessage)
                            .font(.footnote)
                            .foregroundColor(Theme.mint)
                    }
                }
                .padding(Metrics.rowPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            NoteText("Deleting clears old files in SquachWatch-Logs/Scans only. The running scan, the detection logs and the area list stay.")
        }
    }

    // MARK: Actions

    private var reportKind: ReportKind { ReportKind(rawValue: kindRaw) ?? .daily }
    private var reportFormat: ReportFormat { ReportFormat(rawValue: formatRaw) ?? .text }

    private func rebuild() {
        siren.refreshToday()
        scanLog.refresh()
        let now = Date()
        let kind = reportKind
        let format = reportFormat

        var extras = ReportExtras()
        var drive = DriveReportBuilder.build(log: log, scanLog: scanLog, area: area, siren: siren, wifi: wifi)
        if drive.count > 4, drive[0].hasPrefix("SQUATCHER DRIVE REPORT") {
            drive.removeFirst(4)
        }
        while let last = drive.last, last.trimmingCharacters(in: .whitespaces).isEmpty || last == "END OF REPORT" {
            drive.removeLast()
        }
        extras.driveLines = drive
        extras.areaTotal = area.sightings.count
        extras.areaToday = area.sightings.filter { Calendar.current.isDateInToday($0.lastSeen) }.count
        extras.areaLines = area.sightings.prefix(60).map { s in
            "\(s.type)  \(s.displayName)  best \(s.bestRssi) dBm  last \(DetectionLogStore.zonedTime(s.lastSeen))  (\(String(format: "%.5f", s.lat)), \(String(format: "%.5f", s.lon)))"
        }
        extras.sirenTodayCount = siren.todayCount
        extras.sirenTodaySeconds = siren.todaySeconds
        extras.sirenEventLines = siren.todayEvents.map { e in
            "\(SirenLogStore.clock(e.start))  \(e.pattern)  \(String(format: "%.1f", e.duration)) s  peak \(String(format: "%.1f", e.peakDb)) dBFS  \(e.proximity)"
        }
        extras.wifiOn = wifi.onWifi
        extras.wifiNetwork = wifi.networkText
        extras.wifiHosts = wifi.devices.count
        extras.wifiFlagged = wifi.devices.filter { $0.flagged }.count
        extras.wifiLines = wifi.devices.prefix(40).map { d in
            "\(d.flagged ? d.type + " " : "")\(d.name)  \(d.ip)  \(d.flagged ? d.vendor : d.kind)  \(d.services)"
        }
        extras.scanSessionsToday = todayScans.count
        extras.scanLines = todayScans.map { s in
            "\(s.titleText)  \(s.stateText)  \(SummaryEngine.plural(s.adverts, "advert"))  \(SummaryEngine.plural(s.devices.count, "device"))"
        }
        extras.nearbyWifiLines = nearbyWifi.rows.prefix(40).map { r in
            var line = "\(r.flagged ? r.type + " " : "")\(r.ap.displayName)  \(r.ap.rssi) dBm"
            if r.ap.channel > 0 { line += "  \(r.ap.band) ch \(r.ap.channel)" }
            if !r.ap.bssid.isEmpty { line += "  \(r.ap.bssid)" }
            if r.flagged && !r.vendor.isEmpty { line += "  \(r.vendor)" }
            return line
        }

        let dayStart = Calendar.current.startOfDay(for: now)
        building = true
        // Route timeline and report share one store read, so the report waits
        // for the timeline before it is built.
        store.timelineLines(from: dayStart, to: now) { lines in
            var ready = extras
            ready.routeLines = lines
            ReportCenter.make(kind: kind, extras: ready, store: self.store, now: now) { doc in
                self.building = false
                self.reportLines = doc.text().split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                self.reportURL = ReportCenter.write(doc, format: format, now: now)
            }
        }
        areaFileExists = FileManager.default.fileExists(atPath: area.fileURL.path)
        refreshStorage()
    }

    // Scan files that the chosen retention would delete now: the same rule as
    // DriveReport.deleteScans, counted first for the confirmation question.
    private var deleteCandidates: (count: Int, bytes: Int) {
        guard retention > 0 else { return (0, 0) }
        let cutoff = Date().addingTimeInterval(-Double(retention) * 86400)
        var count = 0
        var bytes = 0
        for url in DriveReport.scanFiles() {
            if !scanLog.activePath.isEmpty && url.path == scanLog.activePath { continue }
            guard let date = DriveReport.scanDate(url), date < cutoff else { continue }
            count += 1
            bytes += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return (count, bytes)
    }

    private func refreshStorage() {
        let count = DriveReport.scanFiles().count
        let bytes = DriveReport.scanBytes()
        storageText = "\(count) \(count == 1 ? "file" : "files") · \(DriveReport.sizeText(bytes))"
    }

    private func deleteOld() {
        let removed = DriveReport.deleteScans(olderThan: retention, livePath: scanLog.activePath)
        scanLog.refresh()
        refreshStorage()
        deleteMessage = removed == 0
            ? "No scan files were older than \(retention) days."
            : "Deleted \(removed) scan \(removed == 1 ? "file" : "files")."
        AuditLog.write("Scan files deleted: \(removed) older than \(retention) days")
        rebuild()
    }
}
