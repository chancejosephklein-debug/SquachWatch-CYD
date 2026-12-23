import Foundation
import Combine
import SwiftUI

// One parsed row of a squachwatch-YYYYMMDD.log file. Column order comes from
// src/sd_row.cpp: when,type,rssi,mac,channel,vendor,name,lat,lon,acc.
struct DetectionEntry: Identifiable, Equatable {
    let id: Int
    let timeText: String
    let type: String
    let rssi: Int
    let channel: Int
    let vendor: String
    let name: String
    let accuracy: String

    // "Apple AirTag" or "Flock" for the detail line. A part that only repeats
    // the type code (type FLOCK, vendor Flock) is left out.
    var source: String {
        [vendor, name]
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare(type) != .orderedSame }
            .joined(separator: " ")
    }

    var detail: String {
        var parts = ["\(rssi) dBm"]
        if channel >= 0 { parts.append("ch \(channel)") }
        return parts.joined(separator: " · ")
    }
}

// Reads the newest CSV log file that the firmware engine writes into
// Documents/SquachWatch-Logs. It checks the folder every two seconds and only
// parses again when the file changed, so the Log tab stays current without
// extra bookkeeping in the C++ engine.
final class DetectionLogStore: ObservableObject {
    @Published private(set) var entries: [DetectionEntry] = []
    @Published private(set) var fileURL: URL?
    @Published private(set) var dayTitle: String = ""
    @Published private(set) var isTrimmed = false

    static let maxRows = 250

    private let folder: URL
    private var lastSignature = ""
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
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        var newest: (url: URL, modified: Date, size: Int)?
        for name in names where name.hasPrefix("squachwatch-") && name.hasSuffix(".log") {
            let url = folder.appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let modified = attrs[.modificationDate] as? Date,
                  let size = (attrs[.size] as? NSNumber)?.intValue else { continue }
            if let current = newest {
                if modified > current.modified || (modified == current.modified && size > current.size) {
                    newest = (url, modified, size)
                }
            } else {
                newest = (url, modified, size)
            }
        }
        guard let pick = newest else {
            if fileURL != nil {
                fileURL = nil
                entries = []
                dayTitle = ""
                isTrimmed = false
                lastSignature = ""
            }
            return
        }
        let signature = "\(pick.url.lastPathComponent)|\(pick.modified.timeIntervalSince1970)|\(pick.size)"
        guard signature != lastSignature else { return }
        lastSignature = signature
        guard let text = try? String(contentsOf: pick.url, encoding: .utf8) else { return }
        let rows = DetectionLogStore.parse(text)
        entries = Array(rows.reversed().prefix(DetectionLogStore.maxRows))
        isTrimmed = rows.count > DetectionLogStore.maxRows
        fileURL = pick.url
        dayTitle = DetectionLogStore.dayTitle(for: pick.url.lastPathComponent)
    }

    private static func parse(_ text: String) -> [DetectionEntry] {
        var rows: [DetectionEntry] = []
        var index = 0
        for rawLine in text.split(whereSeparator: \.isNewline) {
            index += 1
            let fields = String(rawLine)
                .split(separator: ",", omittingEmptySubsequences: false)
                .map(String.init)
            guard fields.count >= 7 else { continue }
            let when = fields[0]
            let timeText = isoParser.date(from: when).map { clockFormatter.string(from: $0) } ?? when
            let accuracy = fields.count > 9 && !fields[9].isEmpty && fields[9] != "FAKE" ? "±\(fields[9]) m" : ""
            rows.append(DetectionEntry(
                id: index,
                timeText: timeText,
                type: fields[1],
                rssi: Int(fields[2]) ?? 0,
                channel: Int(fields[4]) ?? -1,
                vendor: fields[5],
                name: fields[6],
                accuracy: accuracy
            ))
        }
        return rows
    }

    private static func dayTitle(for fileName: String) -> String {
        let digits = fileName
            .replacingOccurrences(of: "squachwatch-", with: "")
            .replacingOccurrences(of: ".log", with: "")
        guard digits.count == 8, let day = dayParser.date(from: digits) else { return "Undated log" }
        if Calendar.current.isDateInToday(day) { return "Today" }
        return dayFormatter.string(from: day)
    }
}

// One detection row in the Log tab: type code and source on the left, signal
// detail underneath, local time and fix accuracy on the right.
struct LogRow: View {
    let entry: DetectionEntry

    var body: some View {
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
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 11)
    }
}
