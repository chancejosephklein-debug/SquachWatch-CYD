import Foundation

// Parsing for the firmware detection log rows (Documents/SquachWatch-Logs/
// squachwatch-YYYYMMDD.log). Column order comes from src/sd_row.cpp:
// when,type,rssi,mac,channel,vendor,name,lat,lon,acc.
// Foundation only, so the Core tests compile the same parser as the app.

// One parsed row of a detection log file. Every column is kept, so the Log
// tab's detail card can show the whole row, and rows written by the
// Diagnostics demo trigger are marked as test data.
struct DetectionEntry: Identifiable, Equatable {
    let id: Int            // 1-based line number in the log file
    let when: Date?        // UTC time from the row; nil when the clock was not set
    let whenRaw: String    // first column exactly as the firmware wrote it
    let timeText: String   // local clock time of the row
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
    let isTest: Bool       // written by the Diagnostics demo trigger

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

// Rows the Diagnostics demo trigger writes carry a reserved local-use
// address prefix. The firmware row stays in the CSV file; the app keeps
// these rows out of field counts, profiles and reports.
enum TestMarker {
    static let demoMacPrefix = "02:5A:51"

    static func isTestRow(mac: String) -> Bool {
        let m = mac.trimmingCharacters(in: .whitespaces).uppercased()
        return m.hasPrefix(demoMacPrefix + ":")
    }
}

// Totals over the field rows of one detection log (test rows left out).
struct DetectionTotals: Equatable {
    var records = 0
    var hiddenTestRows = 0
    var typeCounts: [String: Int] = [:]
    var strongestRssi: Int? = nil
    var first: Date? = nil
    var last: Date? = nil

    var types: Int { typeCounts.count }
}

enum DetectionCSV {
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

    // Reads a detection log. Malformed lines and the header row (if one is
    // present) are skipped; row ids keep the real 1-based line number so the
    // detail card matches the file.
    static func parse(_ text: String) -> [DetectionEntry] {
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
            if fields[0].lowercased() == "when" { continue }
            let whenRaw = fields[0]
            let when = isoParser.date(from: whenRaw)
            let timeText = when.map { clockFormatter.string(from: $0) } ?? whenRaw
            let accRaw = fields.count > 9 ? fields[9] : ""
            let accuracy = !accRaw.isEmpty && accRaw != "FAKE" ? "±\(accRaw) m" : ""
            let mac = fields[3]
            rows.append(DetectionEntry(
                id: offset + 1,
                when: when,
                whenRaw: whenRaw,
                timeText: timeText,
                type: fields[1],
                rssi: Int(fields[2]) ?? 0,
                mac: mac,
                channel: Int(fields[4]) ?? -1,
                vendor: fields[5],
                name: fields[6],
                lat: fields.count > 7 ? fields[7] : "",
                lon: fields.count > 8 ? fields[8] : "",
                accuracy: accuracy,
                raw: line,
                isTest: TestMarker.isTestRow(mac: mac)
            ))
        }
        return rows
    }

    // Records, types, strongest signal and time span over every field row of
    // a log, and how many demo rows were left out.
    static func totals(_ rows: [DetectionEntry]) -> DetectionTotals {
        var t = DetectionTotals()
        for row in rows {
            if row.isTest {
                t.hiddenTestRows += 1
                continue
            }
            t.records += 1
            t.typeCounts[row.type, default: 0] += 1
            if t.strongestRssi == nil || row.rssi > (t.strongestRssi ?? Int.min) {
                t.strongestRssi = row.rssi
            }
            if let when = row.when {
                if t.first == nil || when < (t.first ?? when) { t.first = when }
                if t.last == nil || when > (t.last ?? when) { t.last = when }
            }
        }
        return t
    }
}
