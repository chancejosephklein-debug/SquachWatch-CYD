import SwiftUI
import MapKit

// v20 Map & places. Pins come only from stored records: saved area sightings,
// siren events that had a position fix, and places the user named. No new
// location is recorded here and nothing is sent anywhere. Map tiles come from
// Apple's built-in map and need internet.

struct FieldMapPin: Identifiable {
    enum Kind {
        case area, siren, place
    }

    let id: String
    let coordinate: CLLocationCoordinate2D
    let kind: Kind
    let title: String
    let subtitle: String
    let valid: Bool

    var color: Color {
        switch kind {
        case .area: return Theme.mint
        case .siren: return Theme.coral
        case .place: return Theme.sky
        }
    }

    var symbol: String {
        switch kind {
        case .area: return "scope"
        case .siren: return "light.beacon.max.fill"
        case .place: return "mappin"
        }
    }
}

struct FieldMapView: View {
    @ObservedObject var area: AreaSightingsStore
    @ObservedObject var places: PlacesStore
    @ObservedObject var location: LocationManager
    let store: ObservationStore
    let onClose: () -> Void
    @State private var region: MKCoordinateRegion
    @State private var sirenPins: [FieldMapPin] = []
    @State private var sirenLoaded = false
    @State private var placeName = ""
    @State private var message = ""

    init(area: AreaSightingsStore, places: PlacesStore, location: LocationManager, store: ObservationStore, onClose: @escaping () -> Void) {
        _area = ObservedObject(wrappedValue: area)
        _places = ObservedObject(wrappedValue: places)
        _location = ObservedObject(wrappedValue: location)
        self.store = store
        self.onClose = onClose
        let center: CLLocationCoordinate2D
        if let lat = location.latitude, let lon = location.longitude {
            center = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        } else if let first = area.sightings.first {
            center = CLLocationCoordinate2D(latitude: first.lat, longitude: first.lon)
        } else if let first = places.places.first {
            center = CLLocationCoordinate2D(latitude: first.lat, longitude: first.lon)
        } else {
            center = CLLocationCoordinate2D(latitude: 39.5, longitude: -98.35)
        }
        _region = State(initialValue: MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: 0.06, longitudeDelta: 0.06)))
    }

    private var pins: [FieldMapPin] {
        var out: [FieldMapPin] = []
        for s in area.sightings {
            out.append(FieldMapPin(
                id: "a:" + s.id,
                coordinate: CLLocationCoordinate2D(latitude: s.lat, longitude: s.lon),
                kind: .area,
                title: "\(s.type) · \(s.displayName)",
                subtitle: "Area sighting · best \(s.bestRssi) dBm · last \(DetectionLogStore.zonedTime(s.lastSeen))",
                valid: true
            ))
        }
        out.append(contentsOf: sirenPins)
        for p in places.places {
            out.append(FieldMapPin(
                id: "p:" + p.id,
                coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon),
                kind: .place,
                title: p.name,
                subtitle: String(format: "Saved place · %.5f, %.5f", p.lat, p.lon),
                valid: true
            ))
        }
        return out.filter { $0.valid }
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Map(coordinateRegion: $region, annotationItems: pins) { pin in
                        MapAnnotation(coordinate: pin.coordinate) {
                            ZStack {
                                Circle()
                                    .fill(pin.color)
                                    .frame(width: 24, height: 24)
                                Image(systemName: pin.symbol)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(Theme.onAccent)
                            }
                            .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 1))
                            .accessibilityLabel(pin.title)
                        }
                    }
                    .frame(height: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.stroke, lineWidth: 1))

                    legend
                    placesPanel
                    pinsPanel
                    NoteText("Pins come only from saved records: area sightings, siren events with a fix, and places you named. No new location is recorded here. Map tiles need internet. A missing pin proves nothing; it shows only what was stored.")
                }
                .padding(16)
            }
            .background(AppBackground())
            .navigationTitle("Map & places")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Close", action: onClose)
                        .foregroundColor(Theme.mint)
                }
            }
            .onAppear {
                if !sirenLoaded {
                    sirenLoaded = true
                    store.fetchObservations(kind: .siren, from: nil, to: nil, limit: 200, offset: 0, productionOnly: true) { rows in
                        sirenPins = rows.compactMap { row in
                            guard let lat = row.lat, let lon = row.lon else { return nil }
                            return FieldMapPin(
                                id: "s:" + row.id,
                                coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                kind: .siren,
                                title: "Siren · \(row.name.isEmpty ? "tone" : row.name)",
                                subtitle: "\(DetectionLogStore.zonedTime(row.lastSeen)) · \(row.note)",
                                valid: true
                            )
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            legendItem(color: Theme.mint, text: "Area \(area.sightings.count)")
            legendItem(color: Theme.coral, text: "Siren \(sirenPins.count)")
            legendItem(color: Theme.sky, text: "Places \(places.places.count)")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    private func legendItem(color: Color, text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundColor(Theme.textSecondary)
        }
    }

    private var placesPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "mappin.and.ellipse", tint: Theme.sky, title: "Saved places", trailing: places.places.isEmpty ? nil : "\(places.places.count)")
            Panel {
                VStack(alignment: .leading, spacing: 8) {
                    PanelLabel("Name this spot")
                    HStack(spacing: 8) {
                        TextField("Home, Work, the school street", text: $placeName)
                            .font(.subheadline)
                            .foregroundColor(.white)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
                        SmallButton(title: "Save here", systemImage: "location.fill", tint: Theme.mint) {
                            savePlace()
                        }
                    }
                }
                .padding(Metrics.rowPadding)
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
                ForEach(Array(places.places.enumerated()), id: \.element.id) { item in
                    RowDivider()
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.element.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                            Text(String(format: "%.5f, %.5f", item.element.lat, item.element.lon))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(Theme.textSecondary)
                        }
                        Spacer(minLength: 6)
                        SmallButton(title: "Remove", systemImage: "trash", tint: Theme.coral) {
                            places.remove(id: item.element.id)
                        }
                        .accessibilityLabel("Remove place \(item.element.name)")
                    }
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 6)
                }
            }
            NoteText("Places are labels you give to a position. The area list shows the nearest place when a sighting is within 300 m.")
        }
    }

    private var pinsPanel: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "list.bullet", tint: Theme.mint, title: "Pins", trailing: pins.isEmpty ? nil : "\(pins.count)")
            Panel {
                if pins.isEmpty {
                    Text("No pins yet. Area sightings and siren events with a position fix appear here after a scan.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .padding(Metrics.rowPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(pins.prefix(80).enumerated()), id: \.element.id) { item in
                        if item.offset > 0 { RowDivider() }
                        Button {
                            region = MKCoordinateRegion(
                                center: item.element.coordinate,
                                span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                            )
                        } label: {
                            HStack(alignment: .top, spacing: 9) {
                                Circle()
                                    .fill(item.element.color)
                                    .frame(width: 8, height: 8)
                                    .padding(.top, 5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.element.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    Text(item.element.subtitle)
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(Theme.textSecondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, Metrics.rowPadding)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityLabel("\(item.element.title). Center the map here.")
                    }
                }
            }
        }
    }

    private func savePlace() {
        guard let lat = location.latitude, let lon = location.longitude else {
            message = "No location fix yet. Wait for the Location row on Signals to show accuracy."
            return
        }
        let clean = placeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if places.add(name: clean, lat: lat, lon: lon) {
            message = "Saved \(clean)."
            placeName = ""
            region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lon), span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02))
        } else {
            message = "Type a name first."
        }
    }
}
