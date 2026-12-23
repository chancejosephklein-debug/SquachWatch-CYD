import Foundation
import Combine
import SwiftUI

// One parsed row of a squachwatch-YYYYMMDD.log file. Column order comes from
// src/sd_row.cpp: when,type,rssi,mac,channel,vendor,name,lat,lon,acc.
// Every column is kept, so the Log tab's detail card can show the whole row:
// date and time, address, signal, channel, place, and the raw CSV line.
struct DetectionEntry: Identifiable, Equatable {
    let id: Int            // 1-based line number in the log file
    let when: Date?        // UTC time from the row; nil when the clock was not set
    let whenRaw: String    // first column exactly as the firmware wrote it
    let timeText: String   // local HH:MM:SS
    let type: String
    let rssi: Int
    let mac: String
    let channel: Int
    let vendor: String
    let name: String
    let lat: String
    let lon: String
    let accuracy: String   // "±12 m" or ""
    let raw: String        // the whole CSV line

    // "Apple AirTag" or "Flock" for the detail line. A part that only repeats
    // the type code (type FLOCK, vendor Flock) is left out.
    var source: String {
        [vendor, name]
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare(type) != .orderedSame }
            .joined(separator: " ")
    }

    var detail: String {
        var parts = ["\(rssi) dBm"]
        if channel > 0 { parts.append("ch \(channel)") }
        return parts.joined(separator: " · ")
    }

    var hasLocation: Bool { !lat.isEmpty && !lon.isEmpty }
}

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

    static let maxRows = 250

    private let folder: URL
    private var pinnedName: String?     // nil = follow the newest file
    private var shownSignature = ""
    private var parsed: [String: (signature: String, rows: [DetectionEntry])] = [:]
    private var timer: Timer?

    private static let isoParser: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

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
                rows = DetectionLogStore.parse(text)
                parsed[item.name] = (signature, rows)
            }
            list.append(LogFile(
                url: item.url,
                name: item.name,
                dayTitle: DetectionLogStore.dayTitle(for: item.name),
                chipTitle: DetectionLogStore.chipTitle(for: item.name),
                rowCount: rows.count,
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
                shownSignature = ""
            }
            return
        }
        guard force || chosen.signature != shownSignature || fileURL != chosen.url else { return }
        shownSignature = chosen.signature
        let rows = parsed[chosen.name]?.rows ?? []
        entries = Array(rows.reversed().prefix(DetectionLogStore.maxRows))
        rowCount = rows.count
        isTrimmed = rows.count > DetectionLogStore.maxRows
        fileURL = chosen.url
        fileName = chosen.name
        dayTitle = chosen.dayTitle
    }

    private static func parse(_ text: String) -> [DetectionEntry] {
        var rows: [DetectionEntry] = []
        // Split on any newline (LF or CRLF, which Swift reads as one
        // Character) and keep empty lines so the row number is the real line
        // number in the file (the detail card shows it).
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        for (offset, rawLine) in lines.enumerated() {
            let line = String(rawLine)
            if line.isEmpty { continue }
            let fields = line
                .split(separator: ",", omittingEmptySubsequences: false)
                .map(String.init)
            guard fields.count >= 7 else { continue }
            let whenRaw = fields[0]
            let when = isoParser.date(from: whenRaw)
            let timeText = when.map { clockFormatter.string(from: $0) } ?? whenRaw
            let accRaw = fields.count > 9 ? fields[9] : ""
            let accuracy = !accRaw.isEmpty && accRaw != "FAKE" ? "±\(accRaw) m" : ""
            rows.append(DetectionEntry(
                id: offset + 1,
                when: when,
                whenRaw: whenRaw,
                timeText: timeText,
                type: fields[1],
                rssi: Int(fields[2]) ?? 0,
                mac: fields[3],
                channel: Int(fields[4]) ?? -1,
                vendor: fields[5],
                name: fields[6],
                lat: fields.count > 7 ? fields[7] : "",
                lon: fields.count > 8 ? fields[8] : "",
                accuracy: accuracy,
                raw: line
            ))
        }
        return rows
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
