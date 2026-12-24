import Foundation

// Deterministic local analysis: period statistics, comparisons and natural
// language summaries. Every number comes from the stored records; nothing
// here guesses and nothing calls an external service.

enum PeriodWindow: String, CaseIterable, Identifiable {
    case today
    case last7Days
    case allTime

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "Today"
        case .last7Days: return "7 days"
        case .allTime: return "All time"
        }
    }

    var adverb: String {
        switch self {
        case .today: return "today"
        case .last7Days: return "in the last 7 days"
        case .allTime: return "since records began"
        }
    }
}

struct PeriodBounds: Equatable {
    var start: Date
    var end: Date
    var previousStart: Date?
    var previousEnd: Date?
}

extension PeriodWindow {
    func bounds(now: Date = Date(), calendar: Calendar = .current) -> PeriodBounds {
        let end = now
        switch self {
        case .today:
            let start = calendar.startOfDay(for: now)
            let prevStart = calendar.date(byAdding: .day, value: -1, to: start) ?? start
            let prevEnd = calendar.date(byAdding: .day, value: -1, to: now) ?? now
            return PeriodBounds(start: start, end: end, previousStart: prevStart, previousEnd: prevEnd)
        case .last7Days:
            let dayStart = calendar.startOfDay(for: now)
            let start = calendar.date(byAdding: .day, value: -6, to: dayStart) ?? dayStart
            let prevStart = calendar.date(byAdding: .day, value: -7, to: start) ?? start
            return PeriodBounds(start: start, end: end, previousStart: prevStart, previousEnd: start)
        case .allTime:
            return PeriodBounds(start: Date(timeIntervalSince1970: 0), end: end, previousStart: nil, previousEnd: nil)
        }
    }
}

// Verified statistics for one period. Filled by the store from real records.
struct AnalysisStats: Equatable {
    var periodStart: Date = Date(timeIntervalSince1970: 0)
    var periodEnd: Date = Date()
    var adverts: Int = 0                 // every Bluetooth advertisement counted
    var groups: Int = 0                  // distinct observation groups
    var matchedGroups: Int = 0           // groups with a firmware signature match
    var matchCountsByType: [String: Int] = [:]
    var groupKeys: [String] = []         // keys active in the period
    var previousKeys: [String] = []      // keys seen before the period started
    var wifiHosts: Int = 0
    var flaggedHosts: Int = 0
    var sirenEvents: Int = 0
    var sirenSeconds: Double = 0
    var sirenPatterns: [String: Int] = [:]
    var areaSightings: Int = 0
    var sessions: Int = 0
    var lastSeen: Date?

    var returningGroups: Int {
        Set(groupKeys).intersection(Set(previousKeys)).count
    }

    var newGroups: Int {
        Set(groupKeys).subtracting(Set(previousKeys)).count
    }
}

struct AnalysisComparison: Equatable {
    var lines: [String]
    var newTypes: [String]
    var droppedTypes: [String]
    var returningGroups: Int
    var groupsNotObservedAgain: Int
}

enum AnalysisEngine {
    static func compare(current: AnalysisStats, previous: AnalysisStats?) -> AnalysisComparison {
        guard let previous = previous else {
            return AnalysisComparison(
                lines: ["No earlier period with the same length exists yet, so there is nothing to compare."],
                newTypes: [],
                droppedTypes: [],
                returningGroups: current.returningGroups,
                groupsNotObservedAgain: 0
            )
        }
        var lines: [String] = []
        let currentTypes = Set(current.matchCountsByType.keys)
        let previousTypes = Set(previous.matchCountsByType.keys)
        let newTypes = currentTypes.subtracting(previousTypes).sorted()
        let droppedTypes = previousTypes.subtracting(currentTypes).sorted()

        lines.append("Bluetooth adverts: \(current.adverts) vs \(previous.adverts) (\(signed(current.adverts - previous.adverts))).")
        lines.append("Observation groups: \(current.groups) vs \(previous.groups) (\(signed(current.groups - previous.groups))).")

        let currentKeys = Set(current.groupKeys)
        let previousKeys = Set(previous.groupKeys)
        let returning = currentKeys.intersection(previousKeys).count
        let notAgain = previousKeys.subtracting(currentKeys).count
        lines.append("\(returning) group\(returning == 1 ? "" : "s") appeared in both periods. \(notAgain) group\(notAgain == 1 ? "" : "s") from the earlier period \(notAgain == 1 ? "was" : "were") not observed again.")
        lines.append("Absence of an observation is not proof that a device or signal left the area.")

        if newTypes.isEmpty {
            lines.append("New signature categories: none.")
        } else {
            lines.append("New signature categories: \(newTypes.joined(separator: ", ")).")
        }
        if droppedTypes.isEmpty {
            lines.append("Categories seen earlier but not now: none.")
        } else {
            lines.append("Categories seen earlier but not now: \(droppedTypes.joined(separator: ", ")).")
        }
        lines.append("Joined-network hosts: \(current.wifiHosts) vs \(previous.wifiHosts) (\(signed(current.wifiHosts - previous.wifiHosts))); flagged \(current.flaggedHosts) vs \(previous.flaggedHosts).")
        lines.append("Siren events: \(current.sirenEvents) vs \(previous.sirenEvents); total time \(secondsText(current.sirenSeconds)) vs \(secondsText(previous.sirenSeconds)).")
        return AnalysisComparison(
            lines: lines,
            newTypes: newTypes,
            droppedTypes: droppedTypes,
            returningGroups: returning,
            groupsNotObservedAgain: notAgain
        )
    }

    static func signed(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }

    static func secondsText(_ seconds: Double) -> String {
        String(format: "%.1f s", max(0, seconds))
    }
}

enum SummaryEngine {
    static func plural(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(count) \(count == 1 ? singular : (plural ?? singular + "s"))"
    }

    // Deterministic sentences built only from stored numbers.
    static func summary(_ stats: AnalysisStats, periodAdverb: String, comparison: AnalysisComparison? = nil) -> [String] {
        var lines: [String] = []
        let start = "During this period (\(periodAdverb))" 
        if stats.adverts == 0 && stats.groups == 0 {
            lines.append("\(start), no Bluetooth advertisements were observed.")
        } else {
            lines.append("\(start), \(plural(stats.adverts, "Bluetooth advertisement")) \(stats.adverts == 1 ? "was" : "were") observed across \(plural(stats.groups, "distinct observation group")).")
        }
        if stats.matchedGroups > 0 {
            let parts = stats.matchCountsByType
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .map { "\($0.key) \($0.value)" }
                .joined(separator: ", ")
            lines.append("\(plural(stats.matchedGroups, "group")) matched firmware signatures (\(parts)).")
        } else {
            lines.append("No group matched firmware signatures.")
        }
        if stats.returningGroups > 0 {
            lines.append("\(plural(stats.returningGroups, "previously observed group")) appeared again.")
        }
        if stats.newGroups > 0 {
            lines.append("\(plural(stats.newGroups, "group")) \(stats.newGroups == 1 ? "was" : "were") not seen before this period.")
        }
        if stats.wifiHosts > 0 {
            lines.append("The joined-network scan stored \(plural(stats.wifiHosts, "host")); \(stats.flaggedHosts) carried a firmware match.")
        } else {
            lines.append("No joined-network hosts were stored for this period.")
        }
        if stats.sirenEvents > 0 {
            let patterns = stats.sirenPatterns
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .map { "\($0.key) \($0.value)" }
                .joined(separator: ", ")
            let patternText = patterns.isEmpty ? "" : " (\(patterns))"
            lines.append("The siren listener logged \(plural(stats.sirenEvents, "event")) totalling \(AnalysisEngine.secondsText(stats.sirenSeconds))\(patternText).")
        } else {
            lines.append("The siren listener logged no events.")
        }
        if stats.areaSightings > 0 {
            lines.append("The area list holds \(plural(stats.areaSightings, "saved flagged sighting")).")
        }
        if let comparison = comparison {
            lines.append(contentsOf: comparison.lines)
        }
        return lines
    }
}
