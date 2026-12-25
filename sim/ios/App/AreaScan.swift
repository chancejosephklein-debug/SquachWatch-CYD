import Foundation
import Combine
import SwiftUI

// The area scan: every flagged Bluetooth device (FLOCK, AXON, META, SKIMMER,
// RAVEN, ALPR...) Squatcher hears while scanning, saved with the phone's
// position at that moment. Bluetooth reaches tens of metres, not a kilometre,
// so a single scan cannot sweep a 1 km circle; instead this list builds up as
// the user drives and scans, and the Signals tab shows the catches inside the
// radius picked around the phone's current position.

// One flagged device heard at a place.
struct AreaSighting: Identifiable, Codable, Equatable {
    let id: String            // UUID of this sighting
    let bleId: String         // the app's private Bluetooth ID for the device
    let type: String          // firmware match code: FLOCK, AXON, META, SKIMMER...
    let heading: String       // firmware device page heading (FLOCK BLE...)
    let vendor: String
    let conf: String
    var name: String          // advertised name ("" when none)
    let lat: Double
    let lon: Double
    let acc: Double           // phone position accuracy in metres
    let firstSeen: Date
    var lastSeen: Date
    var bestRssi: Int
    var adverts: Int

    var displayName: String {
        if !name.isEmpty { return name }
        if !heading.isEmpty { return heading }
        return type
    }

    // FLOCK, AXON, META, SKIMMER, RAVEN, ALPR, DRONE, CAMERA, RING and HACKER
    // count as surveillance gear; speakers (LISTENER), tags and beacons do not.
    static let surveillanceTypes: Set<String> = [
        "FLOCK", "AXON", "META", "SKIMMER", "RAVEN", "ALPR", "DRONE", "CAMERA", "RING", "HACKER",
    ]
    var surveillance: Bool { AreaSighting.surveillanceTypes.contains(type) }
}

// Keeps the area sightings in memory and in Documents/SquachWatch-Logs/
// area-sightings.json. Main thread only for reads and record(); the file is
// written on a background queue.
final class AreaSightingsStore: ObservableObject {
    @Published private(set) var sightings: [AreaSighting] = []

    static let maxSightings = 500
    // The same device heard again within this distance of a saved sighting
    // updates that sighting instead of adding a new one. A drive-by is heard
    // many times over a few seconds, so 600 m merges the whole pass into one
    // row, while the same device heard in another part of town gets a new row.
    static let mergeMeters = 600.0

    let fileURL: URL
    private let queue = DispatchQueue(label: "com.squachwatch.area", qos: .utility)
    private var saveTimer: Timer?

    init() {
        let fm = FileManager.default
        let documents = (try? fm.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        let folder = documents.appendingPathComponent("SquachWatch-Logs", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("area-sightings.json")
        if let data = try? Data(contentsOf: fileURL),
           let list = try? JSONDecoder().decode([AreaSighting].self, from: data) {
            sightings = list.sorted { $0.lastSeen > $1.lastSeen }
        }
    }

    deinit {
        saveTimer?.invalidate()
    }

    // One flagged device heard with a position fix: update the sighting at
    // this place, or add a new one. A device heard at a new place gets a new
    // sighting, so every spot it was heard at stays on the list.
    func record(device: BleDevice, fix: (lat: Double, lon: Double, acc: Double)) {
        guard let match = device.match, !match.type.isEmpty else { return }
        guard fix.lat.isFinite, fix.lon.isFinite, abs(fix.lat) <= 90, abs(fix.lon) <= 180 else { return }
        if fix.lat == 0 && fix.lon == 0 { return }
        let now = Date()
        if let index = sightings.firstIndex(where: { sighting in
            sighting.bleId == device.id &&
                AreaGeo.distance(lat1: sighting.lat, lon1: sighting.lon, lat2: fix.lat, lon2: fix.lon) <= AreaSightingsStore.mergeMeters
        }) {
            var updated = sightings[index]
            updated.lastSeen = now
            updated.bestRssi = max(updated.bestRssi, device.bestRssi)
            updated.adverts = max(updated.adverts, device.adverts)
            if updated.name.isEmpty && !device.name.isEmpty { updated.name = device.name }
            sightings[index] = updated
        } else {
            let sighting = AreaSighting(
                id: UUID().uuidString,
                bleId: device.id,
                type: match.type,
                heading: match.title,
                vendor: match.vendor,
                conf: match.conf,
                name: device.name,
                lat: fix.lat,
                lon: fix.lon,
                acc: fix.acc,
                firstSeen: now,
                lastSeen: now,
                bestRssi: device.bestRssi,
                adverts: device.adverts
            )
            sightings.append(sighting)
            if sightings.count > AreaSightingsStore.maxSightings {
                sightings.sort { $0.lastSeen > $1.lastSeen }
                sightings = Array(sightings.prefix(AreaSightingsStore.maxSightings))
            }
        }
        scheduleSave()
    }

    // Main thread (Clear button).
    func clearAll() {
        sightings = []
        saveNow()
    }

    // Saves two seconds after the last change, and at once when the app goes
    // to the background.
    private func scheduleSave() {
        guard saveTimer == nil else { return }
        let t = Timer(timeInterval: 2.0, repeats: false) { [weak self] _ in
            self?.saveTimer = nil
            self?.save()
        }
        RunLoop.main.add(t, forMode: .common)
        saveTimer = t
    }

    func saveNow() {
        saveTimer?.invalidate()
        saveTimer = nil
        save()
    }

    private func save() {
        let snapshot = sightings
        let url = fileURL
        queue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}

// Distance, direction and text for places on the Earth.
enum AreaGeo {
    private static let earthRadius = 6_371_000.0
    private static let compassPoints = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]

    // Straight-line distance in metres (haversine).
    static func distance(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let p1 = lat1 * .pi / 180
        let p2 = lat2 * .pi / 180
        let dp = (lat2 - lat1) * .pi / 180
        let dl = (lon2 - lon1) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        let clamped = min(1, max(0, a))
        return 2 * earthRadius * atan2(sqrt(clamped), sqrt(1 - clamped))
    }

    // Compass bearing in degrees from the first point to the second (0 = north).
    static func bearing(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let p1 = lat1 * .pi / 180
        let p2 = lat2 * .pi / 180
        let dl = (lon2 - lon1) * .pi / 180
        let y = sin(dl) * cos(p2)
        let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        let degrees = atan2(y, x) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    // "N", "NE", "E"... from the first point toward the second.
    static func compass(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> String {
        let b = bearing(lat1: lat1, lon1: lon1, lat2: lat2, lon2: lon2)
        let index = Int((b + 22.5) / 45.0) % 8
        return compassPoints[index]
    }

    // "35 m", "420 m", "1.2 km", "12 km".
    static func distanceText(_ meters: Double) -> String {
        if meters < 10 { return "\(Int(meters.rounded())) m" }
        if meters < 995 { return "\(Int((meters / 10).rounded()) * 10) m" }
        let km = meters / 1000
        if km < 9.95 { return String(format: "%.1f km", km) }
        return "\(Int(km.rounded())) km"
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        return formatter
    }()

    // "just now", "4 min ago", "2 h ago", "Dec 23".
    static func ageText(_ date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return "just now" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) h ago" }
        return dayFormatter.string(from: date)
    }
}

// Radius choices around the phone for the area list. The raw value is the
// radius in metres; 0 means no limit.
enum AreaRadius: Int, CaseIterable, Identifiable {
    case m250 = 250
    case km1 = 1000
    case km5 = 5000
    case km25 = 25000
    case all = 0

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .m250: return "250 m"
        case .km1: return "1 km"
        case .km5: return "5 km"
        case .km25: return "25 km"
        case .all: return "All"
        }
    }

    // nil = no limit.
    var meters: Double? { self == .all ? nil : Double(rawValue) }
}

// What the area list shows: surveillance gear, or every firmware match
// (which adds speakers, tags and beacons).
enum AreaScope: String, CaseIterable, Identifiable {
    case surveillance = "Surveillance"
    case all = "All matches"

    var id: String { rawValue }
    var title: String { rawValue }
    var accessibilityTitle: String {
        self == .all ? "Show every firmware match, including tags, beacons and speakers" : "Show surveillance matches only"
    }
}

// The sighting a finger opened on the area list.
struct AreaPick: Identifiable {
    let sighting: AreaSighting
    var id: String { sighting.id }
}

// The area scan card on the Signals tab: radius chips, a one-line status, and
// the saved flagged devices inside the radius, nearest first. Tap one for its
// full card.
struct AreaScanSection: View {
    @ObservedObject var area: AreaSightingsStore
    @ObservedObject var location: LocationManager
    let scanning: Bool
    // v20: optional named places and two tools that open from the area card.
    var places: PlacesStore? = nil
    var onMap: (() -> Void)? = nil
    var onTrackerCheck: (() -> Void)? = nil
    @AppStorage("areaRadiusMeters") private var radiusRaw: Int = 1000
    @AppStorage("areaScopeAll") private var scopeAll = false
    @State private var picked: AreaPick?
    @State private var confirmClear = false

    private static let maxRows = 60

    private struct Hit: Identifiable {
        let sighting: AreaSighting
        let distance: Double?
        var id: String { sighting.id }
    }

    private var radius: AreaRadius { AreaRadius(rawValue: radiusRaw) ?? .km1 }

    private var scope: AreaScope { scopeAll ? .all : .surveillance }

    private func inScope(_ sighting: AreaSighting) -> Bool {
        scope == .all || sighting.surveillance
    }

    private var here: (lat: Double, lon: Double)? {
        guard let lat = location.latitude, let lon = location.longitude else { return nil }
        return (lat, lon)
    }

    // Saved sightings inside the chosen radius, nearest first; all saved ones
    // (newest first, no distance) while the phone has no location fix yet.
    private var hits: [Hit] {
        guard let here = here else {
            return area.sightings
                .filter(inScope)
                .sorted { $0.lastSeen > $1.lastSeen }
                .map { Hit(sighting: $0, distance: nil) }
        }
        var out: [Hit] = []
        for sighting in area.sightings where inScope(sighting) {
            let d = AreaGeo.distance(lat1: here.lat, lon1: here.lon, lat2: sighting.lat, lon2: sighting.lon)
            if let limit = radius.meters, d > limit { continue }
            out.append(Hit(sighting: sighting, distance: d))
        }
        out.sort { a, b in
            let da = a.distance ?? 0
            let db = b.distance ?? 0
            if da != db { return da < db }
            return a.sighting.lastSeen > b.sighting.lastSeen
        }
        return out
    }

    private func scanningColor(_ all: [Hit]) -> Color {
        if here == nil { return Theme.textTertiary }
        if !all.isEmpty { return Theme.mint }
        return scanning ? Theme.sky : Theme.textTertiary
    }

    private func radiusPhrase() -> String {
        radius == .all ? "at any distance" : "within \(radius.title)"
    }

    var body: some View {
        let all = hits
        let shown = Array(all.prefix(AreaScanSection.maxRows))
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(
                icon: "scope",
                tint: Theme.mint,
                title: "Area scan · flagged Bluetooth devices",
                trailing: area.sightings.isEmpty ? nil : "\(area.sightings.count) saved"
            )
            Panel {
                controls
                RowDivider()
                statusRow(all: all)
                if onMap != nil || onTrackerCheck != nil {
                    RowDivider()
                    HStack(spacing: 10) {
                        if let onMap = onMap {
                            SmallButton(title: "Map", systemImage: "map", tint: Theme.sky) {
                                onMap()
                            }
                            .accessibilityLabel("Open the map of area sightings and siren events")
                        }
                        if let onTrackerCheck = onTrackerCheck {
                            SmallButton(title: "Tracker check", systemImage: "figure.walk", tint: Theme.mint) {
                                onTrackerCheck()
                            }
                            .accessibilityLabel("Open the tracker check")
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 4)
                }
                if !shown.isEmpty {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { item in
                        RowDivider()
                        Button {
                            picked = AreaPick(sighting: item.element.sighting)
                        } label: {
                            row(item.element)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityLabel("\(item.element.sighting.type), \(item.element.sighting.displayName), \(whereLine(item.element)). Show all details")
                        .accessibilityHint("Shows where it was heard, its position and why it was flagged.")
                    }
                }
            }
            overflowNote(all: all, shown: shown)
            clearButton
            footnote
        }
        .sheet(item: $picked) { pick in
            AreaSightingDetailView(sighting: pick.sighting, here: here) {
                picked = nil
            }
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog("Clear all saved area sightings?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear \(area.sightings.count) \(area.sightings.count == 1 ? "sighting" : "sightings")", role: .destructive) {
                area.clearAll()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This erases area-sightings.json. New scans add to the list again.")
        }
    }

    // Radius and scope pickers inside the panel, with small caps labels so
    // they read like the control blocks on Radar and in the Log report.
    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelLabel("Radius from you")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(AreaRadius.allCases) { option in
                        SelectChip(
                            title: option.title,
                            systemImage: "scope",
                            selected: option == radius,
                            tint: Theme.mint
                        ) {
                            radiusRaw = option.rawValue
                        }
                        .accessibilityLabel(option == .all ? "Any distance" : "Radius \(option.title)")
                        .accessibilityAddTraits(option == radius ? [.isSelected] : [])
                    }
                }
                .padding(.horizontal, 2)
            }
            .accessibilityLabel("Radius around you")
            HStack(spacing: 8) {
                Text("SHOW")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(Theme.textSecondary)
                ForEach(AreaScope.allCases) { option in
                    SelectChip(title: option.title, selected: option == scope, tint: Theme.sky) {
                        scopeAll = (option == .all)
                    }
                    .accessibilityLabel(option.accessibilityTitle)
                    .accessibilityAddTraits(option == scope ? [.isSelected] : [])
                }
                Spacer(minLength: 0)
            }
            .accessibilityLabel("What the area list shows")
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func statusRow(all: [Hit]) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(scanningColor(all).opacity(0.20))
                    .frame(width: 16, height: 16)
                Circle()
                    .fill(scanningColor(all))
                    .frame(width: 8, height: 8)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(statusTitle(all))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Text(statusSubtitle)
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            StatusChip(text: scanning ? "SCANNING" : "PAUSED", color: scanning ? Theme.mint : Theme.amber)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 13)
    }

    @ViewBuilder
    private func overflowNote(all: [Hit], shown: [Hit]) -> some View {
        if all.count > shown.count {
            Text("Nearest \(shown.count) of \(all.count) in this radius. Pick a smaller radius to narrow the list.")
                .font(.footnote)
                .foregroundColor(Theme.textSecondary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var clearButton: some View {
        if !area.sightings.isEmpty {
            Button {
                confirmClear = true
            } label: {
                Label("Clear saved area list", systemImage: "trash")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.coral)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(Theme.coral.opacity(0.12), in: Capsule())
                    .overlay(Capsule().stroke(Theme.coral.opacity(0.28), lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressButtonStyle(scale: 0.96))
            .padding(.horizontal, 2)
            .accessibilityLabel("Clear the saved area list")
        }
    }

    private var footnote: some View {
        NoteText("Bluetooth reaches tens of metres, not a kilometre, so no scan can sweep a 1 km circle from where you stand. This list keeps every flagged device Squatcher hears while you drive and scan, with the phone's position at that moment, filtered by the radius from where you are now. Surveillance leaves out speakers, tags and beacons; All matches shows them too.")
    }

    private func statusTitle(_ all: [Hit]) -> String {
        guard here != nil else {
            return area.sightings.isEmpty ? "Waiting for location" : "Waiting for location · \(area.sightings.count) saved"
        }
        if all.isEmpty { return "No flagged devices \(radiusPhrase())" }
        return "\(all.count) flagged \(radiusPhrase())"
    }

    private var statusSubtitle: String {
        if area.sightings.isEmpty {
            return "Saved catches appear here as you drive and scan."
        }
        return "\(area.sightings.count) saved · new catches join while you drive and scan"
    }

    private func row(_ hit: Hit) -> some View {
        let s = hit.sighting
        return HStack(alignment: .top, spacing: 9) {
            ScanCategoryBadge(category: s.type, matched: true)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(whereLine(hit))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(Theme.mint)
                    .lineLimit(2)
                Text(signalLine(s))
                    .font(.caption2)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundColor(Theme.textTertiary)
                .padding(.top, 3)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 9)
    }

    private func whereLine(_ hit: Hit) -> String {
        let s = hit.sighting
        var parts: [String] = []
        if let d = hit.distance, let here = here {
            if d < 25 {
                parts.append("\(AreaGeo.distanceText(d)) from you")
            } else {
                parts.append("\(AreaGeo.distanceText(d)) \(AreaGeo.compass(lat1: here.lat, lon1: here.lon, lat2: s.lat, lon2: s.lon))")
            }
        }
        if let near = places?.nearest(lat: s.lat, lon: s.lon) {
            parts.append("near \(near.name) (\(AreaGeo.distanceText(near.meters)))")
        }
        parts.append("last heard \(AreaGeo.ageText(s.lastSeen))")
        return parts.joined(separator: " · ")
    }

    private func signalLine(_ s: AreaSighting) -> String {
        var parts: [String] = []
        if !s.heading.isEmpty {
            parts.append(s.heading)
        } else if !s.vendor.isEmpty {
            parts.append(s.vendor)
        }
        if !s.conf.isEmpty { parts.append(s.conf) }
        parts.append("best \(s.bestRssi) dBm")
        return parts.joined(separator: " · ")
    }
}

// Full card for one saved area sighting: what it is, why it was flagged,
// where it was heard (distance, direction, position, Maps link), its signal
// and when it was heard.
struct AreaSightingDetailView: View {
    let sighting: AreaSighting
    let here: (lat: Double, lon: Double)?
    let onClose: () -> Void
    private let info: DetectionInfoText?

    init(sighting: AreaSighting, here: (lat: Double, lon: Double)?, onClose: @escaping () -> Void) {
        self.sighting = sighting
        self.here = here
        self.onClose = onClose
        self.info = DetectionInfoText.load(type: sighting.type, vendor: sighting.vendor, name: sighting.name)
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    flagPanel
                    wherePanel
                    whenPanel
                    signalPanel
                    savedPanel
                }
                .padding(16)
            }
            .background(AppBackground())
            .navigationTitle("Area sighting")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Close", action: onClose)
                        .foregroundColor(Theme.mint)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ScanCategoryBadge(category: sighting.type, matched: true)
                if !sighting.conf.isEmpty {
                    Text(sighting.conf)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(Theme.mint)
                }
            }
            Text(sighting.displayName)
                .font(.title3.weight(.bold))
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
            if !sighting.heading.isEmpty {
                Text(sighting.heading)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.mint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("First heard \(DetectionLogStore.zonedTime(sighting.firstSeen)) · last heard \(DetectionLogStore.zonedTime(sighting.lastSeen))")
                .font(.footnote.monospacedDigit())
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var flagPanel: some View {
        Panel {
            VStack(spacing: 0) {
                DetailSectionHeader("Why it was flagged")
                ScanDetailRow(
                    label: "Match",
                    value: "The firmware's BLE signature tables matched this device"
                        + (sighting.heading.isEmpty ? "" : " (device page \(sighting.heading))"),
                    first: true
                )
                if let info = info, !info.explain.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(info.title.isEmpty ? sighting.type : info.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(Theme.mint)
                            .textCase(.uppercase)
                            .tracking(0.6)
                        Text(info.explain)
                            .font(.footnote)
                            .foregroundColor(.white.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(Metrics.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let info = info, !info.why.isEmpty {
                    ScanDetailRow(label: "Why it flagged", value: info.why)
                }
                if let info = info, !info.tip.isEmpty {
                    ScanDetailRow(label: "What to do", value: info.tip)
                }
            }
        }
    }

    private var wherePanel: some View {
        Panel {
            DetailSectionHeader("Where")
            if let here = here {
                ScanDetailRow(
                    label: "From you now",
                    value: fromYouText(here),
                    note: "Straight-line distance and compass direction from the phone's current position.",
                    first: true
                )
                ScanDetailRow(
                    label: "Position",
                    value: positionText,
                    mono: true,
                    note: "The phone's position when this device was heard. Accuracy ±\(Int(sighting.acc.rounded())) m."
                )
            } else {
                ScanDetailRow(
                    label: "Position",
                    value: positionText,
                    mono: true,
                    note: "The phone's position when this device was heard. Accuracy ±\(Int(sighting.acc.rounded())) m. Allow location to see the distance from you.",
                    first: true
                )
            }
            if let url = mapURL {
                RowDivider()
                Link(destination: url) {
                    HStack(spacing: 6) {
                        Image(systemName: "map.fill")
                        Text("Show where it was heard in Maps")
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right")
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.mint)
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Show where it was heard in Maps")
            }
        }
    }

    private var positionText: String {
        String(format: "%.5f, %.5f", sighting.lat, sighting.lon)
    }

    private func fromYouText(_ here: (lat: Double, lon: Double)) -> String {
        let d = AreaGeo.distance(lat1: here.lat, lon1: here.lon, lat2: sighting.lat, lon2: sighting.lon)
        if d < 25 { return "\(AreaGeo.distanceText(d)) away, right around you" }
        let dir = AreaGeo.compass(lat1: here.lat, lon1: here.lon, lat2: sighting.lat, lon2: sighting.lon)
        return "\(AreaGeo.distanceText(d)) \(dir)"
    }

    private var mapURL: URL? {
        URL(string: String(format: "https://maps.apple.com/?ll=%.6f,%.6f&q=Flagged%%20device", sighting.lat, sighting.lon))
    }

    private var whenPanel: some View {
        Panel {
            DetailSectionHeader("When")
            ScanDetailRow(
                label: "First heard",
                value: "\(DetectionLogStore.longDate(sighting.firstSeen)) · \(DetectionLogStore.zonedTime(sighting.firstSeen))",
                note: "First time this device was heard at this place.",
                first: true
            )
            ScanDetailRow(
                label: "Last heard",
                value: "\(DetectionLogStore.longDate(sighting.lastSeen)) · \(DetectionLogStore.zonedTime(sighting.lastSeen))",
                note: "Last time this device was heard at this place (\(AreaGeo.ageText(sighting.lastSeen)))."
            )
        }
    }

    private var signalPanel: some View {
        Panel {
            DetailSectionHeader("Device and signal")
            ScanDetailRow(label: "Type code", value: sighting.type, mono: true, first: true)
            ScanDetailRow(label: "Device page", value: sighting.heading.isEmpty ? "None" : sighting.heading)
            ScanDetailRow(label: "Vendor label", value: sighting.vendor.isEmpty ? "None" : sighting.vendor)
            ScanDetailRow(label: "Confidence", value: sighting.conf.isEmpty ? "None" : sighting.conf, mono: true)
            ScanDetailRow(label: "Name", value: sighting.name.isEmpty ? "None" : sighting.name, note: sighting.name.isEmpty ? "The advert carried no name." : "The name the device advertised.")
            ScanDetailRow(label: "Best RSSI", value: "\(sighting.bestRssi) dBm", mono: true, note: "Strongest signal heard at this place. Closer to zero is stronger.")
            ScanDetailRow(label: "Adverts heard", value: "\(sighting.adverts)", mono: true)
            ScanDetailRow(label: "Device ID", value: sighting.bleId, mono: true, note: "iOS hides the real Bluetooth address. This is the app's private ID for the device.")
        }
    }

    private var savedPanel: some View {
        Panel {
            DetailSectionHeader("Saved")
            ScanDetailRow(
                label: "File",
                value: "area-sightings.json",
                mono: true,
                note: "In SquachWatch-Logs, visible in the Files app under On My iPhone > Squatcher. The area list keeps up to \(AreaSightingsStore.maxSightings) sightings.",
                first: true
            )
        }
    }

}
