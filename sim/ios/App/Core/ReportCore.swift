import Foundation

// Report documents: a small, consistent format for every report kind. The
// app fills the sections from stored records; this file renders text and
// JSON without UIKit so it can be tested on the build runner.

enum ReportKind: String, CaseIterable, Identifiable {
    case daily
    case bluetooth
    case wifi
    case siren
    case area
    case weekly
    case route

    var id: String { rawValue }

    var title: String {
        switch self {
        case .daily: return "Daily"
        case .bluetooth: return "Bluetooth"
        case .wifi: return "Wi-Fi"
        case .siren: return "Siren"
        case .area: return "Area"
        case .weekly: return "Weekly"
        case .route: return "Route"
        }
    }

    var symbol: String {
        switch self {
        case .daily: return "doc.text.image"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .wifi: return "wifi"
        case .siren: return "light.beacon.max.fill"
        case .area: return "mappin.and.ellipse"
        case .weekly: return "calendar"
        case .route: return "map"
        }
    }

    var heading: String {
        switch self {
        case .daily: return "DAILY FIELD REPORT"
        case .bluetooth: return "BLUETOOTH REPORT"
        case .wifi: return "JOINED-NETWORK REPORT"
        case .siren: return "SIREN REPORT"
        case .area: return "AREA REPORT"
        case .weekly: return "WEEKLY FIELD REPORT"
        case .route: return "ROUTE REPORT"
        }
    }
}

struct ReportDocument: Equatable {
    struct Section: Equatable {
        var title: String
        var lines: [String]
    }

    var kind: ReportKind
    var generatedAt: Date
    var appVersion: String
    var firmwareVersion: String
    var sections: [Section]
    var limitations: [String]

    static let standardLimitations: [String] = [
        "Bluetooth results are table matches on advertisements that iOS exposes. They are not verified device identities.",
        "iOS hides hardware addresses; the app device ID can change when iOS rotates it.",
        "Absence of an observation does not prove that a device left an area.",
        "Joined-network results cover only the Wi-Fi network this iPhone is joined to.",
        "Siren classification is a loudness-and-tone heuristic; direction and distance are not measured.",
        "Signal strength is not converted to distance.",
        "Test-origin rows are marked as test data and are kept out of field profiles and report counts.",
    ]

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    func text() -> String {
        var lines: [String] = []
        lines.append(kind.heading)
        lines.append("Generated: \(ReportDocument.iso(generatedAt))")
        lines.append("App: Squatcher \(appVersion) · Firmware SquatchWatch \(firmwareVersion)")
        lines.append("")
        for section in sections {
            lines.append(section.title.uppercased())
            if section.lines.isEmpty {
                lines.append("  (none)")
            } else {
                for line in section.lines {
                    if line.isEmpty {
                        lines.append("")
                    } else if line.hasPrefix("  ") {
                        lines.append(line)
                    } else {
                        lines.append("  " + line)
                    }
                }
            }
            lines.append("")
        }
        lines.append("LIMITATIONS")
        for item in limitations {
            lines.append("  - \(item)")
        }
        lines.append("")
        lines.append("END OF REPORT")
        return lines.joined(separator: "\n") + "\n"
    }

    func jsonObject() -> [String: Any] {
        return [
            "report": kind.rawValue,
            "title": kind.title,
            "generated_at": ReportDocument.iso(generatedAt),
            "app_version": appVersion,
            "firmware_version": firmwareVersion,
            "sections": sections.map { ["title": $0.title, "lines": $0.lines] as [String: Any] },
            "limitations": limitations,
        ]
    }

    func jsonData() -> Data? {
        guard JSONSerialization.isValidJSONObject(jsonObject()) else { return nil }
        return try? JSONSerialization.data(withJSONObject: jsonObject(), options: [.prettyPrinted, .sortedKeys])
    }
}
