import Foundation
import Combine
import SwiftUI

// DetectionEntry, TestMarker and the CSV parser live in
// Core/DetectionCore.swift so the Core tests compile the same parser as the
// app.

// One squachwatch-*.log file in Documents/SquachWatch-Logs, as a chip on the
// Log tab's file bar.
struct LogFile: Identifiable, Equatable {
    let url: URL
    let name: String
    let dayTitle: String   // "Today", "Dec 22, 2026" or "Undated log"
    let chipTitle: String  // "Today", "Dec 22" or "Undated"
    let rowCount: Int
    let signature: String

    var id: String { name }
}

// Reads the CSV log files that the firmware engine writes into
// Documents/SquachWatch-Logs. It checks the folder every two seconds, parses
// a file again only when it changed, and shows the newest file unless the
// user picked a past one on the Log tab.
final class DetectionLogStore: ObservableObject {
    @Published private(set) var entries: [DetectionEntry] = []
    @Published private(set) var files: [LogFile] = []
    @Published private(set) var fileURL: URL?
    @Published private(set) var fileName: String = ""
    @Published private(set) var dayTitle: String = ""
    @Published private(set) var isTrimmed = false
    @Published private(set) var rowCount = 0
    // Totals over every field row in the open file (test rows left out), so
    // the ledger and the drive report stay right when a day holds more rows
    // than the 250 kept for the list.
    @Published private(set) var hiddenTestRows = 0
    @Published private(set) var typeCount = 0
    @Published private(set) var typeCounts: [String: Int] = [:]
    @Published private(set) var strongestRssi: Int?
    @Published private(set) var firstDetection: Date?
    @Published private(set) var lastDetection: Date?

    static let maxRows = 250

    private let folder: URL
    private var pinnedName: String?     // nil = follow the newest file
    private var shownSignature = ""
    private var parsed: [String: (signature: String, rows: [DetectionEntry])] = [:]
    private var timer: Timer?

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()

    private static let timeZoneFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm:ss a zzz"
        return formatter
    }()

    private static let dayParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private static let shortFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        return formatter
    }()

    init() {
        let fm = FileManager.default
        let documents = (try? fm.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        folder = documents.appendingPathComponent("SquachWatch-Logs", isDirectory: true)
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }

    deinit {
        timer?.invalidate()
    }

    func refresh() {
        refresh(force: false)
    }

    // Pin the Log tab to one past file (a chip tap). Tapping the newest file
    // goes back to following the newest file, so a new day's log opens by itself.
    func select(_ file: LogFile) {
        pinnedName = (file.name == files.first?.name) ? nil : file.name
        refresh(force: true)
    }

    private func refresh(force: Bool) {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        var found: [(name: String, url: URL, modified: Date, size: Int)] = []
        for name in names where name.hasPrefix("squachwatch-") && name.hasSuffix(".log") {
            let url = folder.appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let modified = attrs[.modificationDate] as? Date,
                  let size = (attrs[.size] as? NSNumber)?.intValue else { continue }
            found.append((name, url, modified, size))
        }
        // Newest day first; undated logs after dated ones.
        found.sort { a, b in
            let sa = DetectionLogStore.dayStamp(a.name)
            let sb = DetectionLogStore.dayStamp(b.name)
            if sa != sb { return sa > sb }
            if a.modified != b.modified { return a.modified > b.modified }
            return a.name > b.name
        }

        var list: [LogFile] = []
        for item in found {
            let signature = "\(item.name)|\(item.modified.timeIntervalSince1970)|\(item.size)"
            let rows: [DetectionEntry]
            if let hit = parsed[item.name], hit.signature == signature {
                rows = hit.rows
            } else {
                let text = (try? String(contentsOf: item.url, encoding: .utf8)) ?? ""
                rows = DetectionCSV.parse(text)
                parsed[item.name] = (signature, rows)
            }
            // The menu count is the field records; demo rows are left out.
            let fieldRows = rows.reduce(0) { $0 + ($1.isTest ? 0 : 1) }
            list.append(LogFile(
                url: item.url,
                name: item.name,
                dayTitle: DetectionLogStore.dayTitle(for: item.name),
                chipTitle: DetectionLogStore.chipTitle(for: item.name),
                rowCount: fieldRows,
                signature: signature
            ))
        }
        // Drop parsed rows of files that are gone.
        let alive = Set(found.map { $0.name })
        parsed = parsed.filter { alive.contains($0.key) }
        if files != list { files = list }

        var pick: LogFile? = list.first
        if let pinned = pinnedName {
            if let hit = list.first(where: { $0.name == pinned }) {
                pick = hit
            } else {
                pinnedName = nil      // the picked file was wiped or removed
            }
        }
        guard let chosen = pick else {
            if fileURL != nil {
                fileURL = nil
                fileName = ""
                entries = []
                dayTitle = ""
                isTrimmed = false
                rowCount = 0
                hiddenTestRows = 0
                typeCount = 0
                typeCounts = [:]
                strongestRssi = nil
                firstDetection = nil
                lastDetection = nil
                shownSignature = ""
            }
            return
        }
        guard force || chosen.signature != shownSignature || fileURL != chosen.url else { return }
        shownSignature = chosen.signature
        let rows = parsed[chosen.name]?.rows ?? []
        let totals = DetectionCSV.totals(rows)
        let fieldRows = rows.filter { !$0.isTest }
        entries = Array(fieldRows.reversed().prefix(DetectionLogStore.maxRows))
        rowCount = totals.records
        isTrimmed = totals.records > DetectionLogStore.maxRows
        hiddenTestRows = totals.hiddenTestRows
        typeCount = totals.types
        typeCounts = totals.typeCounts
        strongestRssi = totals.strongestRssi
        firstDetection = totals.first
        lastDetection = totals.last
        fileURL = chosen.url
        fileName = chosen.name
        dayTitle = chosen.dayTitle
    }

    // "squachwatch-20261223.log" -> 20261223; "squachwatch-nodate.log" -> 0.
    private static func dayStamp(_ fileName: String) -> Int {
        guard let stem = stemDigits(fileName) else { return 0 }
        return Int(stem) ?? 0
    }

    private static func stemDigits(_ fileName: String) -> String? {
        let stem = fileName
            .replacingOccurrences(of: "squachwatch-", with: "")
            .replacingOccurrences(of: ".log", with: "")
        guard stem.count == 8, stem.allSatisfy({ $0.isNumber }) else { return nil }
        return stem
    }

    private static func dayDate(_ fileName: String) -> Date? {
        guard let stem = stemDigits(fileName) else { return nil }
        return dayParser.date(from: stem)
    }

    private static func dayTitle(for fileName: String) -> String {
        guard let day = dayDate(fileName) else { return "Undated log" }
        if Calendar.current.isDateInToday(day) { return "Today" }
        return dayFormatter.string(from: day)
    }

    private static func chipTitle(for fileName: String) -> String {
        guard let day = dayDate(fileName) else { return "Undated" }
        if Calendar.current.isDateInToday(day) { return "Today" }
        return shortFormatter.string(from: day)
    }

    // ---- Text for the detail card -------------------------------------------

    private static let longDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .none
        return formatter
    }()

    private static let utcFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss 'UTC'"
        return formatter
    }()

    // The local date of a row, written out in full ("Wednesday, December 23, 2026").
    static func longDate(_ date: Date) -> String {
        longDateFormatter.string(from: date)
    }

    // The local time with seconds and zone ("10:21:05 AM PST").
    static func zonedTime(_ date: Date) -> String {
        timeZoneFormatter.string(from: date)
    }

    // The local clock time with seconds ("10:21:05 AM"), for time ranges.
    static func clockTime(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    // The same moment in UTC: "2026-12-23 18:21:05 UTC".
    static func utcText(_ date: Date) -> String {
        utcFormatter.string(from: date)
    }
}

// One detection row in the Log tab: type code and source on the left, signal
// detail underneath, local time and fix accuracy on the right, and a chevron
// that says the row opens its full detail card.
struct LogRow: View {
    let entry: DetectionEntry

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(entry.type)
                            .font(.system(.subheadline, design: .monospaced).weight(.bold))
                            .foregroundColor(.white)
                        if !entry.source.isEmpty {
                            Text(entry.source)
                                .font(.footnote)
                                .foregroundColor(Theme.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Text(entry.detail)
                        .font(.footnote.monospacedDigit())
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(entry.timeText)
                        .font(.footnote.monospacedDigit())
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(1)
                    if !entry.accuracy.isEmpty {
                        Text(entry.accuracy)
                            .font(.footnote.monospacedDigit())
                            .foregroundColor(Theme.textTertiary)
                            .lineLimit(1)
                    }
                }
            }
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundColor(Theme.textTertiary)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 11)
    }
}
