import SwiftUI

// v20 history tools: the history explorer (day chart, compare, paging, CSV
// export, delete day), the profiles list, the audit log viewer, the tracker
// check and the multi-select file sharer. All of them read the local store;
// none of them edits CSV logs.

struct HistoryExplorerView: View {
    @ObservedObject var store: ObservationStore
    @State private var days: [DayCount] = []
    @State private var selectedDay = ""
    @State private var kindFilter: ObservationKind? = nil
    @State private var rows: [StoredObservation] = []
    @State private var loading = false
    @State private var compareLines: [String] = []
    @State private var exportURL: URL?
    @State private var confirmDelete = false
    @State private var message = ""
    private let pageSize = 100

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let labelFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        return f
    }()

    private var todayKey: String { HistoryExplorerView.dayFormatter.string(from: Date()) }

    private static let kinds: [ObservationKind?] = [nil, .ble, .wifiHost, .siren]

    var body: some View {
        PageScroll {
            PageHeader(title: "History", subtitle: "Every stored observation, by day and kind. Deleting here never touches CSV logs or the area list.")
            chartPanel
            comparePanel
            dayPanel
            kindPanel
            actionsPanel
            listPanel
        }
        .navigationTitle("History explorer")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadDays() }
        .onChange(of: store.stats) { _ in loadDays() }
        .confirmationDialog("Delete stored history for this day?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete stored rows", role: .destructive) { deleteDay() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only the history database rows for this day\(kindFilter.map { " (\($0.label) only)" } ?? "") are removed. CSV logs, scan files and the area list stay. This cannot be undone.")
        }
    }

    // MARK: Chart

    private var chartPanel: some View {
        let maxCount = max(1, days.map { $0.count }.max() ?? 1)
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "chart.bar.fill", tint: Theme.sky, title: "Stored rows per day", trailing: "14 days")
            Panel {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(days, id: \.day) { d in
                            Button {
                                selectedDay = d.day
                                exportURL = nil
                                message = ""
                                reload(reset: true)
                            } label: {
                                VStack(spacing: 4) {
                                    Text(d.count > 0 ? "\(d.count)" : "")
                                        .font(.system(size: 8, weight: .semibold).monospacedDigit())
                                        .foregroundColor(Theme.textTertiary)
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .fill(selectedDay == d.day ? Theme.mint : Theme.sky.opacity(0.45))
                                        .frame(width: 16, height: max(3, CGFloat(46.0 * Double(d.count) / Double(maxCount))))
                                    Text(HistoryExplorerView.labelFormatter.string(from: d.date))
                                        .font(.system(size: 8, weight: .semibold))
                                        .foregroundColor(selectedDay == d.day ? .white : Theme.textTertiary)
                                        .lineLimit(1)
                                }
                                .frame(minWidth: 26)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PressButtonStyle(scale: 0.96))
                            .accessibilityLabel("\(HistoryExplorerView.labelFormatter.string(from: d.date)), \(d.count) stored rows")
                        }
                    }
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 6)
                }
                RowDivider()
                Text("Production rows only. Tap a bar to open that day.")
                    .font(.caption)
                    .foregroundColor(Theme.textTertiary)
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Compare

    private var comparePanel: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "arrow.left.arrow.right", tint: Theme.mint, title: "Today vs yesterday", trailing: "to this hour")
            Panel {
                VStack(alignment: .leading, spacing: 5) {
                    if compareLines.isEmpty {
                        Text("No comparison yet. It appears when the store has records for today or yesterday.")
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                    } else {
                        ForEach(Array(compareLines.enumerated()), id: \.offset) { item in
                            Text(item.element)
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundColor(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(Metrics.rowPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Controls

    private var dayPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            PanelLabel("Day")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(days.reversed(), id: \.day) { d in
                        SelectChip(
                            title: d.day == todayKey ? "Today" : HistoryExplorerView.labelFormatter.string(from: d.date),
                            selected: selectedDay == d.day
                        ) {
                            selectedDay = d.day
                            exportURL = nil
                            message = ""
                            reload(reset: true)
                        }
                        .accessibilityAddTraits(selectedDay == d.day ? [.isSelected] : [])
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private var kindPanel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(HistoryExplorerView.kinds.enumerated()), id: \.offset) { item in
                    SelectChip(
                        title: item.element?.label ?? "All kinds",
                        selected: kindFilter == item.element,
                        tint: Theme.sky
                    ) {
                        kindFilter = item.element
                        exportURL = nil
                        reload(reset: true)
                    }
                    .accessibilityAddTraits(kindFilter == item.element ? [.isSelected] : [])
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var actionsPanel: some View {
        Panel {
            HStack(spacing: 10) {
                SmallButton(title: "Export CSV", systemImage: "tablecells", tint: Theme.sky) { exportDay() }
                if let url = exportURL {
                    ShareLink(item: url) {
                        Label("Share CSV", systemImage: "square.and.arrow.up")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(Theme.mint)
                            .padding(.horizontal, 13)
                            .frame(height: 36)
                            .background(Theme.mint.opacity(0.14), in: Capsule())
                            .overlay(Capsule().stroke(Theme.mint.opacity(0.28), lineWidth: 1))
                            .padding(.vertical, 4)
                    }
                    .accessibilityLabel("Share the exported history CSV")
                }
                Spacer(minLength: 6)
                SmallButton(title: "Delete day", systemImage: "trash.fill", tint: Theme.coral) {
                    confirmDelete = true
                }
                .accessibilityLabel("Delete stored history for the chosen day")
            }
            .padding(.horizontal, Metrics.rowPadding)
            .padding(.vertical, 4)
            if !message.isEmpty {
                RowDivider()
                Text(message)
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Rows

    private var listPanel: some View {
        Panel {
            if rows.isEmpty {
                Text(loading ? "Loading stored rows..." : "No stored rows for this day and kind.")
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .padding(Metrics.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.id) { item in
                    if item.offset > 0 { RowDivider() }
                    row(item.element)
                }
                if rows.count >= pageSize {
                    RowDivider()
                    HStack {
                        SmallButton(title: loading ? "Loading..." : "Show more", systemImage: "chevron.down", tint: Theme.sky) {
                            reload(reset: false)
                        }
                        .disabled(loading)
                        Spacer(minLength: 6)
                        Text("\(rows.count) shown")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(Theme.textTertiary)
                    }
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func row(_ r: StoredObservation) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(r.kind == .siren ? (r.name.isEmpty ? "SIREN" : r.name.uppercased()) : r.typeLabel)
                    .font(.system(size: 9, weight: .heavy))
                    .tracking(0.3)
                    .foregroundColor(r.type.isEmpty && r.kind != .siren ? Theme.sky : Theme.onAccent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(r.type.isEmpty && r.kind != .siren ? Theme.sky.opacity(0.14) : Theme.mint, in: Capsule())
                    .lineLimit(1)
                if r.origin == .test {
                    Text("TEST")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundColor(Theme.amber)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Theme.amber.opacity(0.14), in: Capsule())
                }
                Spacer(minLength: 4)
                Text(DetectionLogStore.zonedTime(r.lastSeen))
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
            }
            Text(r.name.isEmpty ? (r.title.isEmpty ? r.kind.label : r.title) : r.name)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .lineLimit(1)
            Text(detailLine(r))
                .font(.caption2.monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailLine(_ r: StoredObservation) -> String {
        var parts: [String] = []
        if r.count > 1 { parts.append("\(r.count) ×") }
        if let best = r.bestRssi { parts.append("best \(best) dBm") }
        if let la = r.lat, let lo = r.lon {
            parts.append(String(format: "%.5f, %.5f", la, lo))
        }
        if !r.note.isEmpty { parts.append(r.note.replacingOccurrences(of: "\n", with: " · ")) }
        if !r.type.isEmpty { parts.append(r.level.label) }
        if !r.deviceKey.isEmpty { parts.append(r.deviceKey) }
        return parts.joined(separator: " · ")
    }

    // MARK: Actions

    private func dayBounds(for day: String) -> (start: Date, end: Date) {
        let cal = Calendar.current
        let base = HistoryExplorerView.dayFormatter.date(from: day) ?? Date()
        let start = cal.startOfDay(for: base)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        return (start, end)
    }

    private func loadDays() {
        store.dayCounts(days: 14) { list in
            days = list
            if selectedDay.isEmpty {
                selectedDay = list.last?.day ?? todayKey
            }
            if !list.contains(where: { $0.day == selectedDay }) {
                selectedDay = list.last?.day ?? todayKey
            }
            reload(reset: true)
            loadCompare()
        }
    }

    private func loadCompare() {
        let now = Date()
        let yesterday = now.addingTimeInterval(-86400)
        var todayStats: AnalysisStats?
        var yearStats: AnalysisStats?
        let group = DispatchGroup()
        group.enter()
        store.summary(window: .today, now: now) { s in
            todayStats = s
            group.leave()
        }
        group.enter()
        store.summary(window: .today, now: yesterday) { s in
            yearStats = s
            group.leave()
        }
        group.notify(queue: .main) {
            guard let t = todayStats, let y = yearStats else { return }
            let cmp = AnalysisEngine.compare(current: t, previous: y)
            compareLines = Array(cmp.lines.prefix(6))
        }
    }

    private func reload(reset: Bool) {
        let bounds = dayBounds(for: selectedDay)
        let currentOffset = reset ? 0 : rows.count
        if reset { rows = [] }
        loading = true
        store.fetchObservations(
            kind: kindFilter,
            from: bounds.start,
            to: bounds.end,
            limit: pageSize,
            offset: currentOffset
        ) { fetched in
            loading = false
            if reset {
                rows = fetched
            } else {
                rows.append(contentsOf: fetched)
            }
        }
    }

    private func exportDay() {
        let bounds = dayBounds(for: selectedDay)
        store.exportObservationsCSV(from: bounds.start, to: bounds.end, kind: kindFilter) { url in
            exportURL = url
            message = url == nil ? "Could not write the CSV file." : "CSV saved in SquachWatch-Logs/Reports."
        }
    }

    private func deleteDay() {
        let bounds = dayBounds(for: selectedDay)
        let kind = kindFilter
        let day = selectedDay
        store.deleteObservations(from: bounds.start, to: bounds.end, kind: kind) { removed in
            message = removed == 0 ? "No stored rows to remove for this day." : "Removed \(removed) stored row\(removed == 1 ? "" : "s"). CSV logs and the area list stay."
            exportURL = nil
            AuditLog.write("History deleted: \(removed) rows (\(kind?.rawValue ?? "all")) for \(day)")
            loadDays()
        }
    }
}

// MARK: - Profiles

struct ProfilesView: View {
    @ObservedObject var store: ObservationStore
    @State private var profiles: [ObservationProfile] = []
    @State private var query = ""

    private var filtered: [ObservationProfile] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return profiles }
        return profiles.filter { p in
            p.label.lowercased().contains(q) || p.type.lowercased().contains(q) || p.key.lowercased().contains(q)
        }
    }

    var body: some View {
        PageScroll {
            PageHeader(title: "Profiles", subtitle: "Devices and hosts seen more than once, grouped by app device address. Test rows stay out.")
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.textTertiary)
                TextField("Search label, type or address", text: $query)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !query.isEmpty {
                    Button {
                        query = ""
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
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
            if filtered.isEmpty {
                EmptyStateCard(
                    icon: "person.crop.circle.badge.questionmark",
                    title: profiles.isEmpty ? "No profiles yet" : "No profile matches",
                    text: profiles.isEmpty
                        ? "Profiles are built from stored Bluetooth and Wi-Fi records with an app device address. Run a scan and they appear here."
                        : "Try another label, type or address."
                )
            } else {
                Panel {
                    ForEach(Array(filtered.enumerated()), id: \.element.id) { item in
                        if item.offset > 0 { RowDivider() }
                        row(item.element)
                    }
                }
            }
            NoteText("A profile is a record group, not a verified device identity. iOS rotates Bluetooth addresses, so one device can have more than one profile. Up to 300 newest profiles show here.")
        }
        .navigationTitle("Profiles")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
        .onChange(of: store.stats) { _ in load() }
    }

    private func load() {
        store.allProfiles(limit: 300) { list in
            profiles = list
        }
    }

    private func row(_ p: ObservationProfile) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(p.typeLabel)
                    .font(.system(size: 9, weight: .heavy))
                    .tracking(0.3)
                    .foregroundColor(p.type.isEmpty ? Theme.sky : Theme.onAccent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(p.type.isEmpty ? Theme.sky.opacity(0.14) : Theme.mint, in: Capsule())
                if p.bestLevel != .unknown {
                    LevelBadge(level: p.bestLevel)
                }
                Spacer(minLength: 4)
                Text("\(p.sessionCount) session\(p.sessionCount == 1 ? "" : "s")")
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(Theme.textTertiary)
            }
            Text(p.label)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .lineLimit(1)
            Text(metaLine(p))
                .font(.caption2.monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metaLine(_ p: ObservationProfile) -> String {
        var parts: [String] = []
        parts.append("\(p.advertCount) advert\(p.advertCount == 1 ? "" : "s")")
        if let best = p.bestRssi { parts.append("best \(best) dBm") }
        parts.append("first \(DetectionLogStore.zonedTime(p.firstSeen))")
        parts.append("last \(DetectionLogStore.zonedTime(p.lastSeen))")
        parts.append(p.key)
        return parts.joined(separator: " · ")
    }
}

// MARK: - Audit log

struct AuditLogView: View {
    @State private var lines: [String] = []

    var body: some View {
        PageScroll {
            PageHeader(title: "Audit log", subtitle: "Changes on this iPhone: cleared history, known devices, alert rules, drive mode, backups and deletions.") {
                SmallButton(title: "Refresh", systemImage: "arrow.clockwise", tint: Theme.sky) {
                    lines = AuditLog.readRecent(limit: 150)
                }
            }
            Panel {
                if lines.isEmpty {
                    Text("No audit lines yet.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .padding(Metrics.rowPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { item in
                            Text(item.element)
                                .font(.system(size: 10, weight: .regular, design: .monospaced))
                                .foregroundColor(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(Metrics.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            NoteText("Lines are appended to audit-YYYYMMDD.log in Application Support/SquachWatch and are kept in the backup file. The newest 150 lines show here.")
        }
        .navigationTitle("Audit log")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { lines = AuditLog.readRecent(limit: 150) }
    }
}

// MARK: - Tracker check (follow-me)

struct TrackerCheckView: View {
    let store: ObservationStore
    @ObservedObject var known: KnownDevicesStore
    @State private var groups: [FollowMeGroup] = []
    @State private var loaded = false

    var body: some View {
        PageScroll {
            PageHeader(title: "Tracker check", subtitle: "Looks for one advert shape seen in separate places over the last 30 days. A clue, not proof.")
            stepsPanel
            if !loaded {
                Panel {
                    HStack(spacing: 10) {
                        ProgressView().tint(Theme.mint)
                        Text("Reading stored sightings...")
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                    }
                    .padding(Metrics.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if groups.isEmpty {
                EmptyStateCard(
                    icon: "checkmark.shield",
                    title: "Nothing travel-shaped yet",
                    text: "No advert shape was stored in two or more places at least 600 m apart. Keep scanning on your normal drives; this check grows with the history."
                )
            } else {
                ForEach(groups) { group in
                    groupCard(group)
                }
            }
            NoteText("iOS hides the Bluetooth hardware address, so this works on advert shape (type, manufacturer, services, name), which similar devices can share. It never proves that one device followed you. To check a real tracker: leave the item at home, drive the same route, and run the check again.")
        }
        .navigationTitle("Tracker check")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
        .onChange(of: store.stats) { _ in load() }
    }

    private var stepsPanel: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "figure.walk", tint: Theme.sky, title: "How this works")
            Panel {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Squatcher groups stored Bluetooth sightings by advert shape (not by address).")
                    Text("2. Fixes within 250 m count as one place. Two or more places at least 600 m apart start a check.")
                    Text("3. Known devices you marked are left out.")
                }
                .font(.footnote)
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Metrics.rowPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func groupCard(_ g: FollowMeGroup) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Panel {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(g.type.isEmpty ? "SHAPE" : g.type)
                            .font(.system(size: 9, weight: .heavy))
                            .tracking(0.3)
                            .foregroundColor(g.type.isEmpty ? Theme.sky : Theme.onAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(g.type.isEmpty ? Theme.sky.opacity(0.14) : Theme.mint, in: Capsule())
                        Text("\(g.places) places · \(g.addresses) address\(g.addresses == 1 ? "" : "es")")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundColor(Theme.sky)
                        Spacer(minLength: 4)
                        Text(spanText(g.spanMeters))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundColor(Theme.textSecondary)
                    }
                    Text(g.label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    ForEach(Array(g.reasons.enumerated()), id: \.offset) { item in
                        Text("· \(item.element)")
                            .font(.caption)
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("First \(DetectionLogStore.zonedTime(g.firstSeen)) · last \(DetectionLogStore.zonedTime(g.lastSeen))")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Metrics.rowPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func spanText(_ meters: Double) -> String {
        if meters >= 1000 { return String(format: "%.1f km apart", meters / 1000) }
        return "\(Int(meters.rounded())) m apart"
    }

    private func load() {
        store.fetchBleSightings(days: 30, limit: 4000) { sightings in
            let list = sightings.filter { !known.isKnown(deviceKey: $0.deviceKey, fingerprint: $0.fingerprint) }
            groups = FollowMeAnalyzer.analyze(list)
            loaded = true
        }
    }
}

// MARK: - Multi-select file share

struct ScanShareView: View {
    @State private var files: [URL] = []
    @State private var selected: Set<String> = []

    var body: some View {
        PageScroll {
            PageHeader(title: "Share files", subtitle: "Pick scan files, logs, reports or a backup, then share them together.") {
                SmallButton(title: "All", systemImage: "checkmark.circle", tint: Theme.sky) {
                    selected = Set(files.map { $0.path })
                }
            }
            Panel {
                if files.isEmpty {
                    Text("No scan files or reports yet.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .padding(Metrics.rowPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(files.enumerated()), id: \.offset) { item in
                        if item.offset > 0 { RowDivider() }
                        Button {
                            if selected.contains(item.element.path) {
                                selected.remove(item.element.path)
                            } else {
                                selected.insert(item.element.path)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected.contains(item.element.path) ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(selected.contains(item.element.path) ? Theme.mint : Theme.textTertiary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.element.lastPathComponent)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text("\(folderName(item.element)) · \(sizeText(item.element))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(Theme.textSecondary)
                                }
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, Metrics.rowPadding)
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityLabel("\(item.element.lastPathComponent), \(selected.contains(item.element.path) ? "selected" : "not selected")")
                    }
                }
            }
            let chosen = files.filter { selected.contains($0.path) }
            if chosen.isEmpty {
                Text("Select one or more files to share.")
                    .font(.footnote)
                    .foregroundColor(Theme.textTertiary)
                    .padding(.horizontal, 4)
            } else {
                ShareLink(items: chosen) {
                    Label("Share \(chosen.count) file\(chosen.count == 1 ? "" : "s")", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Theme.mint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Share the selected files")
            }
            NoteText("Files come from SquachWatch-Logs (Scans, Reports, logs and clips). Squatcher uploads nothing; the share sheet sends them where you choose.")
        }
        .navigationTitle("Share files")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
    }

    private func load() {
        var list = DriveReport.scanFiles()
        let reports = DriveReport.logsFolder().appendingPathComponent("Reports", isDirectory: true)
        let reportNames = (try? FileManager.default.contentsOfDirectory(atPath: reports.path)) ?? []
        let reportURLs = reportNames
            .filter { name in
                let lower = name.lowercased()
                return lower.hasSuffix(".txt") || lower.hasSuffix(".json") || lower.hasSuffix(".pdf") || lower.hasSuffix(".csv") || lower.hasSuffix(".zip")
            }
            .sorted()
            .map { reports.appendingPathComponent($0) }
        list.append(contentsOf: reportURLs)
        files = list.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            return da > db
        }
    }

    private func folderName(_ url: URL) -> String {
        url.deletingLastPathComponent().lastPathComponent
    }

    private func sizeText(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return DriveReport.sizeText(bytes)
    }
}
