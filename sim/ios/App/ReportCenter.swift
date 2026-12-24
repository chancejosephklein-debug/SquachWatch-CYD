import Foundation

// v19 reporting center: builds every report kind from the history store and
// the live field stores, writes text or JSON files into
// Documents/SquachWatch-Logs/Reports, and hands the file to ShareLink.
// Numbers come only from stored records; no line is invented.

enum ReportFormat: String, CaseIterable, Identifiable {
    case text, json

    var id: String { rawValue }
    var title: String { self == .text ? "Text" : "JSON" }
    var ext: String { self == .text ? "txt" : "json" }
}

// Live readings from the current session, gathered by the Report view before
// it asks the store for its statistics.
struct ReportExtras {
    var driveLines: [String] = []
    var areaLines: [String] = []
    var areaTotal: Int = 0
    var areaToday: Int = 0
    var sirenEventLines: [String] = []
    var sirenTodayCount: Int = 0
    var sirenTodaySeconds: Double = 0
    var wifiLines: [String] = []
    var wifiOn: Bool = false
    var wifiNetwork: String = ""
    var wifiHosts: Int = 0
    var wifiFlagged: Int = 0
    var scanLines: [String] = []
    var scanSessionsToday: Int = 0
}

enum ReportCenter {
    static func window(for kind: ReportKind) -> PeriodWindow {
        switch kind {
        case .weekly: return .last7Days
        case .daily, .bluetooth, .wifi, .siren, .area: return .today
        }
    }

    static func previousDate(for kind: ReportKind, now: Date) -> Date? {
        switch kind {
        case .weekly: return now.addingTimeInterval(-7 * 86400)
        case .daily, .bluetooth, .wifi, .siren, .area: return now.addingTimeInterval(-86400)
        }
    }

    // Fetches the current and previous period statistics from the store, then
    // builds the document on the main thread.
    static func make(
        kind: ReportKind,
        extras: ReportExtras,
        store: ObservationStore,
        now: Date = Date(),
        completion: @escaping (ReportDocument) -> Void
    ) {
        let window = ReportCenter.window(for: kind)
        var current: AnalysisStats?
        var previous: AnalysisStats?
        let group = DispatchGroup()
        group.enter()
        store.summary(window: window, now: now) { stats in
            current = stats
            group.leave()
        }
        if let prevNow = ReportCenter.previousDate(for: kind, now: now) {
            group.enter()
            store.summary(window: window, now: prevNow) { stats in
                previous = stats
                group.leave()
            }
        }
        group.notify(queue: .main) {
            var cur = current ?? AnalysisStats(periodStart: now, periodEnd: now)
            cur.areaSightings = (kind == .area) ? extras.areaTotal : extras.areaToday
            let comparison = previous.map { AnalysisEngine.compare(current: cur, previous: $0) }
            let summary = SummaryEngine.summary(cur, periodAdverb: window.adverb, comparison: comparison)
            var sections: [ReportDocument.Section] = []
            switch kind {
            case .daily:
                sections.append(ReportDocument.Section(title: "Today at a glance (history store)", lines: summary))
                sections.append(ReportDocument.Section(title: "Scans today", lines: extras.scanLines.isEmpty ? ["No scan sessions today."] : extras.scanLines))
                sections.append(ReportDocument.Section(title: "Drive report (live stores)", lines: extras.driveLines.isEmpty ? ["No drive report lines."] : extras.driveLines))
            case .bluetooth:
                sections.append(ReportDocument.Section(title: "Bluetooth observations", lines: summary))
                sections.append(ReportDocument.Section(title: "Matched groups by type", lines: matchedTypeLines(cur)))
                sections.append(ReportDocument.Section(title: "Top observation profiles (field data)", lines: profileLines(store.profiles)))
            case .weekly:
                sections.append(ReportDocument.Section(title: "Last 7 days", lines: summary))
                sections.append(ReportDocument.Section(title: "Matched groups by type", lines: matchedTypeLines(cur)))
                sections.append(ReportDocument.Section(title: "Top observation profiles (field data)", lines: profileLines(store.profiles, limit: 20)))
            case .wifi:
                sections.append(ReportDocument.Section(title: "Joined network", lines: wifiSummary(extras)))
                sections.append(ReportDocument.Section(title: "Hosts in the current sweep", lines: extras.wifiLines.isEmpty ? ["No hosts stored in the current sweep."] : extras.wifiLines))
                sections.append(ReportDocument.Section(title: "History store", lines: summary))
            case .siren:
                sections.append(ReportDocument.Section(title: "Siren history", lines: summary))
                sections.append(ReportDocument.Section(title: "Today's siren events", lines: extras.sirenEventLines.isEmpty ? ["No siren events logged today."] : extras.sirenEventLines))
            case .area:
                sections.append(ReportDocument.Section(title: "Area list", lines: ["Saved flagged sightings: \(extras.areaTotal) · updated today: \(extras.areaToday)"] + summary))
                sections.append(ReportDocument.Section(title: "Saved sightings", lines: extras.areaLines.isEmpty ? ["No saved area sightings yet."] : extras.areaLines))
            }
            let doc = ReportDocument(
                kind: kind,
                generatedAt: now,
                appVersion: AppInfo.version,
                firmwareVersion: AppInfo.firmware,
                sections: sections,
                limitations: ReportDocument.standardLimitations
            )
            completion(doc)
        }
    }

    static func matchedTypeLines(_ stats: AnalysisStats) -> [String] {
        if stats.matchCountsByType.isEmpty { return ["No matched groups in this period."] }
        return stats.matchCountsByType
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { "\($0.key)  \(SummaryEngine.plural($0.value, "group"))" }
    }

    static func profileLines(_ profiles: [ObservationProfile], limit: Int = 12) -> [String] {
        guard !profiles.isEmpty else {
            return ["No stored field profiles yet. A profile is built from real records with an app device address; test rows are left out."]
        }
        return profiles.prefix(limit).map { p in
            let best = p.bestRssi.map { "best \($0) dBm" } ?? "no signal"
            return "\(p.typeLabel)  \(p.label)  \(SummaryEngine.plural(p.advertCount, "advert")) in \(SummaryEngine.plural(p.sessionCount, "session")) · \(best) · last \(DetectionLogStore.zonedTime(p.lastSeen)) · \(p.bestLevel.short)"
        }
    }

    static func wifiSummary(_ extras: ReportExtras) -> [String] {
        var lines: [String] = []
        if extras.wifiOn {
            lines.append("Network: \(extras.wifiNetwork)")
            lines.append("Hosts: \(extras.wifiHosts) · flagged \(extras.wifiFlagged)")
        } else {
            lines.append("Not joined to Wi-Fi right now.")
        }
        lines.append("A joined-network sweep checks only the network this iPhone is on. iPhone gives apps no way to list neighboring networks.")
        return lines
    }

    // Writes the report into Documents/SquachWatch-Logs/Reports and returns
    // the file URL for ShareLink.
    static func write(_ doc: ReportDocument, format: ReportFormat, now: Date = Date()) -> URL? {
        let fm = FileManager.default
        let folder = DriveReport.logsFolder().appendingPathComponent("Reports", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let url = folder.appendingPathComponent("report-\(doc.kind.rawValue)-\(stamp.string(from: now)).\(format.ext)")
        let payload: Data?
        if format == .json {
            payload = doc.jsonData()
        } else {
            payload = doc.text().data(using: .utf8)
        }
        guard let data = payload else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
