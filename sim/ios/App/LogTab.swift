import SwiftUI

// Log tab: the records system. Three modes share one segmented control: the
// Detections ledger (the firmware's CSV detection log for the day, with a
// readout strip, search, a file menu and type filters), the Scans list (one
// card per BLE scan session) and the Report screen (today's summary, the
// reporting center and scan storage). This tab owns its two log readers, so a
// log change never redraws the other tabs.
struct LogTab: View {
    @StateObject private var log = DetectionLogStore()
    @StateObject private var scanLog = ScanLogStore()
    @ObservedObject private var area: AreaSightingsStore
    @ObservedObject private var siren: SirenLogStore
    @ObservedObject private var wifi: WifiLanScanner
    private let nearbyWifi: NearbyWifiSensor
    private let store: ObservationStore
    @State private var logFilter: String? = nil
    @State private var logQuery = ""
    @FocusState private var logSearchFocused: Bool
    @State private var logMode: LogMode = .detections
    @State private var pickedLog: LogPick? = nil
    @State private var pickedSession: ScanSession? = nil

    init(model: AppModel) {
        _area = ObservedObject(wrappedValue: model.area)
        _siren = ObservedObject(wrappedValue: model.sirenLog)
        _wifi = ObservedObject(wrappedValue: model.wifiLan)
        self.nearbyWifi = model.nearbyWifi
        self.store = model.store
    }

    var body: some View {
        PageScroll {
            PageHeader(title: "Log", subtitle: logSubtitleText) {
                HStack(spacing: 8) {
                    if logMode == .detections, let url = log.fileURL {
                        ShareLink(item: url) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(Theme.mint)
                                .frame(width: 40, height: 40)
                                .background(Theme.panelRaised, in: Circle())
                                .overlay(Circle().stroke(Theme.stroke, lineWidth: 1))
                        }
                        .accessibilityLabel("Share the log file")
                    }
                    SettingsGearButton()
                }
            }
            logModeBar
            if logMode == .detections {
                detectionsTab
            } else if logMode == .scans {
                scansTab
            } else {
                DriveReportView(log: log, scanLog: scanLog, area: area, siren: siren, wifi: wifi, nearbyWifi: nearbyWifi, store: store)
            }
        }
        .refreshable {
            log.refresh()
            scanLog.refresh()
        }
        .onChange(of: log.entries) { entries in
            // The log can switch to a new day's file while a filter is on.
            if let filter = logFilter, !entries.contains(where: { $0.type == filter }) {
                logFilter = nil
            }
        }
        .sheet(item: $pickedLog) { pick in
            LogDetailView(entry: pick.entry, fileName: pick.fileName) {
                pickedLog = nil
            }
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $pickedSession) { pick in
            // Look the session up again on every redraw so a scan that is
            // still running stays current while its sheet is open.
            ScanSessionView(session: scanLog.sessions.first(where: { $0.name == pick.name }) ?? pick) {
                pickedSession = nil
            }
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: Mode bar

    // One segmented control at the top of the Log tab: the day's detections,
    // one card per BLE scan session, or the report screen.
    private var logModeBar: some View {
        HStack(spacing: 4) {
            logModeButton(
                "Detections",
                systemImage: "list.bullet",
                count: log.rowCount,
                selected: logMode == .detections
            ) {
                logMode = .detections
            }
            logModeButton(
                "Scans",
                systemImage: "dot.radiowaves.left.and.right",
                count: scanLog.sessions.count,
                selected: logMode == .scans
            ) {
                logMode = .scans
            }
            logModeButton(
                "Report",
                systemImage: "doc.text.image",
                count: nil,
                selected: logMode == .report
            ) {
                logMode = .report
            }
        }
        .padding(4)
        .background(Theme.panel, in: Capsule())
        .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
        .animation(.easeOut(duration: 0.16), value: logMode)
    }

    private func logModeButton(_ title: String, systemImage: String, count: Int?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                if let count = count {
                    Text("\(count)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .opacity(0.75)
                }
            }
            .foregroundColor(selected ? Theme.onAccent : .white)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(selected ? Theme.mint : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressButtonStyle(scale: 0.98))
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: Detections

    @ViewBuilder
    private var detectionsTab: some View {
        if log.entries.isEmpty {
            if log.files.count > 1 {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    logFileMenu
                }
            }
            EmptyStateCard(
                icon: "tray",
                title: log.files.isEmpty ? "No detections yet" : "This log is empty",
                text: logEmptyMessage
            )
        } else {
            ledgerStrip
            logToolbar
            logFilterBar
            Panel {
                if filteredLog.isEmpty {
                    Text(logQuery.isEmpty ? "No rows of this type in this log." : "No detections match this search and filter.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .padding(Metrics.rowPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(filteredLog.enumerated()), id: \.element.id) { item in
                            if item.offset > 0 { RowDivider() }
                            Button {
                                pickedLog = LogPick(entry: item.element, fileName: log.fileName)
                            } label: {
                                LogRow(entry: item.element)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(RowButtonStyle())
                            .accessibilityLabel("\(item.element.type) at \(item.element.timeText). Show all details")
                        }
                    }
                }
            }
            if log.isTrimmed {
                NoteText("Newest \(DetectionLogStore.maxRows) rows shown.")
            }
            if log.hiddenTestRows > 0 {
                NoteText("\(log.hiddenTestRows) test row\(log.hiddenTestRows == 1 ? "" : "s") from the Diagnostics demo are kept out of field records. The CSV file is not changed.")
            }
            NoteText("Tap a row for every column and the firmware's device page.")
        }
    }

    // The ledger strip: records, types and strongest signal in the same
    // readout style as the Watch and Radar meters, with the first and last
    // detection time on a line under it. The numbers cover every field row in
    // the open file, not only the 250 rows kept for the list.
    private var ledgerStrip: some View {
        let recordsValue = log.isTrimmed ? "\(log.entries.count) of \(log.rowCount)" : "\(log.rowCount)"
        return Panel {
            ReadoutStrip(items: [
                Metric(label: "Records", value: recordsValue),
                Metric(label: "Types", value: "\(log.typeCount)"),
                Metric(label: "Strongest", value: log.strongestRssi.map { "\($0) dBm" } ?? "—"),
            ])
            .padding(.vertical, 12)
            if let first = log.firstDetection, let last = log.lastDetection {
                RowDivider()
                HStack(spacing: 8) {
                    Text("First–last detection")
                    Spacer(minLength: 6)
                    Text(first == last
                        ? DetectionLogStore.clockTime(first)
                        : "\(DetectionLogStore.clockTime(first))–\(DetectionLogStore.clockTime(last))")
                }
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 8)
            }
        }
    }

    // Search field and the log file menu on one row. The file menu lists
    // every day log in Documents/SquachWatch-Logs, newest first.
    private var logToolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.textTertiary)
                TextField("Search detections", text: $logQuery)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .focused($logSearchFocused)
                    .onSubmit { logSearchFocused = false }
                if !logQuery.isEmpty {
                    Button {
                        logQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(Theme.textTertiary)
                    }
                    .accessibilityLabel("Clear the detection search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Theme.stroke, lineWidth: 1)
            )
            if log.files.count > 1 {
                logFileMenu
            }
        }
    }

    private var currentFileTitle: String {
        if let file = log.files.first(where: { $0.name == log.fileName }) { return file.chipTitle }
        return log.dayTitle.isEmpty ? "Log file" : log.dayTitle
    }

    private var logFileMenu: some View {
        Menu {
            ForEach(log.files) { file in
                Button {
                    log.select(file)
                } label: {
                    if log.fileName == file.name {
                        Label("\(file.dayTitle) · \(file.rowCount) rows", systemImage: "checkmark")
                    } else {
                        Text("\(file.dayTitle) · \(file.rowCount) rows")
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "doc.text")
                    .font(.caption.weight(.semibold))
                Text(currentFileTitle)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Theme.panel, in: Capsule())
            .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Log file: \(currentFileTitle)")
    }

    // Counts over every field row of the open file, like the ledger.
    private var logTypeCounts: [LogTypeCount] {
        log.typeCounts
            .map { LogTypeCount(type: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.type < $1.type }
    }

    private var filteredLog: [DetectionEntry] {
        var rows = log.entries
        if let filter = logFilter { rows = rows.filter { $0.type == filter } }
        let query = logQuery.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            rows = rows.filter { entry in
                entry.type.lowercased().contains(query)
                    || entry.vendor.lowercased().contains(query)
                    || entry.name.lowercased().contains(query)
                    || entry.mac.lowercased().contains(query)
                    || entry.raw.lowercased().contains(query)
            }
        }
        return rows
    }

    private var logFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                CountChip(title: "All", count: log.rowCount, selected: logFilter == nil) {
                    logFilter = nil
                }
                ForEach(logTypeCounts) { item in
                    CountChip(title: item.type, count: item.count, selected: logFilter == item.type) {
                        logFilter = (logFilter == item.type) ? nil : item.type
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .accessibilityLabel("Filter detections by type")
    }

    // MARK: Scans

    @ViewBuilder
    private var scansTab: some View {
        if scanLog.sessions.isEmpty {
            EmptyStateCard(
                icon: "dot.radiowaves.left.and.right",
                title: "No scans yet",
                text: "A scan log opens when Bluetooth scanning starts and closes when you pause or leave the app. Every device the scan hears goes into it, matched or not."
            )
        } else {
            Panel {
                ForEach(Array(scanLog.sessions.enumerated()), id: \.element.id) { item in
                    if item.offset > 0 { RowDivider() }
                    Button {
                        pickedSession = item.element
                    } label: {
                        ScanSessionCard(session: item.element)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityLabel("Scan \(item.element.titleText), \(item.element.adverts) adverts, \(item.element.devices.count) devices. Show the scan.")
                }
            }
            NoteText("One log per scan, saved in SquachWatch-Logs/Scans. Tap a scan for its devices; tap a device for every detail.")
        }
    }

    // MARK: Titles

    private var logEmptyMessage: String {
        if log.files.isEmpty { return "Rows appear here as soon as the watch or the Tester writes a log." }
        if log.hiddenTestRows > 0 { return "Only test rows from the Diagnostics demo are in this log. They are kept out of field records." }
        if log.files.count > 1 { return "Pick another log with the file menu, or wait for the next detection." }
        return "Wait for the next detection."
    }

    private var logSubtitleText: String? {
        switch logMode {
        case .detections: return logSubtitle
        case .scans: return scanSubtitle
        case .report: return "Today's summary, export and scan storage"
        }
    }

    private var logSubtitle: String? {
        guard log.fileURL != nil else { return nil }
        let count = log.rowCount
        let noun = count == 1 ? "detection" : "detections"
        return "\(count) \(noun) · \(log.dayTitle)"
    }

    private var scanSubtitle: String? {
        let total = scanLog.sessions.count
        if total == 0 { return nil }
        let live = scanLog.sessions.filter { $0.live }.count
        let noun = total == 1 ? "scan" : "scans"
        if live > 0 { return "\(total) \(noun) · scanning now" }
        return "\(total) \(noun) logged"
    }
}

// Log tab filter chip data: one type code from the newest log and its count.
private struct LogTypeCount: Identifiable {
    let type: String
    let count: Int
    var id: String { type }
}

// One Log tab row opened in the detail card, with the file it came from.
private struct LogPick: Identifiable {
    let entry: DetectionEntry
    let fileName: String
    var id: String { "\(fileName)|\(entry.id)" }
}

// The three views of the Log tab: the firmware's detection rows for the day,
// the scan session files (every advert the phone heard, matched or not), or
// the report screen.
private enum LogMode: Equatable {
    case detections
    case scans
    case report
}
