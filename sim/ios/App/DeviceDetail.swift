import SwiftUI

// Detail card for one nearby Bluetooth device: what the firmware's tables
// matched (FLOCK, AXON, META, ... with its device page), live and best
// signal, first seen, a short signal history, and Track (the iPhone vibrates
// when the device is heard close).
struct DeviceDetailView: View {
    let device: BleDevice
    let tracked: Bool
    @ObservedObject private var store: ObservationStore
    @ObservedObject private var known: KnownDevicesStore
    @ObservedObject private var meta: DeviceMetaStore
    let onTrack: () -> Void
    let onClose: () -> Void
    // The firmware's device page for this match, looked up once when the card
    // is built (the sheet rebuilds it as the device updates).
    private let info: DetectionInfoText?
    // History stored on the phone for this private address.
    @State private var history: DeviceHistory?
    @State private var labelText = ""
    @State private var noteText = ""
    @State private var savedNote = ""
    @State private var metaLoaded = false

    init(device: BleDevice, tracked: Bool, store: ObservationStore, known: KnownDevicesStore, meta: DeviceMetaStore, onTrack: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.device = device
        self.tracked = tracked
        _store = ObservedObject(wrappedValue: store)
        _known = ObservedObject(wrappedValue: known)
        _meta = ObservedObject(wrappedValue: meta)
        self.onTrack = onTrack
        self.onClose = onClose
        if let match = device.match {
            self.info = DetectionInfoText.load(type: match.type, vendor: match.vendor, name: device.name)
        } else {
            self.info = nil
        }
    }

    // What the firmware's tables say this device is: the type code, the
    // device page heading, the confidence grade and vendor label the Log row
    // would carry, then the same page text the Log detail card shows.
    private func matchPanel(_ match: BleMatch) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(match.type)
                        .font(.footnote.weight(.heavy))
                        .foregroundColor(Theme.onAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Theme.mint, in: Capsule())
                    Text(match.title.isEmpty ? match.type : match.title)
                        .font(.headline.weight(.bold))
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(matchMeta(match))
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.mint)
                    .fixedSize(horizontal: false, vertical: true)
                if let info = info, !info.explain.isEmpty {
                    Text(info.explain)
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(Metrics.rowPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let info = info, !info.why.isEmpty {
                RowDivider()
                matchRow("Why it flagged", info.why)
            }
            if let info = info, !info.tip.isEmpty {
                RowDivider()
                matchRow("What to do", info.tip)
            }
        }
    }

    // The same classification the history store saves: firmware grade plus
    // the advert fields that were really present.
    private var classification: Classification? {
        guard let match = device.match else { return nil }
        let factors = ClassificationScorer.factors(
            mfgId: device.mfgId,
            mfgName: device.mfgName,
            services: device.servicesText,
            name: device.name,
            hint: device.hint
        )
        return ClassificationScorer.make(
            type: match.type,
            title: match.title,
            vendor: match.vendor,
            grade: match.conf,
            factors: factors
        )
    }

    // Transparent scoring panel: level, heuristic score, signature catalog
    // note and the observed advert fields.
    private var classificationPanel: some View {
        Panel {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Classification")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(Theme.textSecondary)
                        .textCase(.uppercase)
                        .tracking(0.6)
                    Spacer(minLength: 6)
                    if let cls = classification {
                        LevelBadge(level: cls.level)
                        Text(cls.scoreText)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundColor(.white)
                    } else {
                        LevelBadge(level: .unknown)
                        Text("No signature match")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(Theme.textSecondary)
                    }
                }
                let tier = EvidenceTier.tier(level: classification?.level ?? .unknown, isMatch: classification != nil)
                Text("\(tier.label) · \(tier.detail)")
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let cls = classification {
                    Text("\(cls.type) · \(cls.title.isEmpty ? cls.vendor : cls.title)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Firmware grade \(cls.grade.isEmpty ? "not given" : cls.grade) · signature tables v\(cls.signatureVersion)")
                        .font(.caption)
                        .foregroundColor(Theme.textSecondary)
                    if let info = SignatureCatalog.info(for: cls.type) {
                        Text(info.summary)
                            .font(.footnote)
                            .foregroundColor(.white.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(info.limitation)
                            .font(.footnote)
                            .foregroundColor(Theme.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !cls.factors.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("OBSERVED FIELDS")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.6)
                                .foregroundColor(Theme.textTertiary)
                            ForEach(cls.factors, id: \.self) { factor in
                                Text("· \(factor)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.white.opacity(0.85))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                } else {
                    Text("The firmware's signature tables did not match this advert. The kind below comes from the device name and the shape of the advert.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("The match score is a heuristic built from the firmware grade and the fields present. It is not a probability or a verified identity.")
                    .font(.caption)
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Metrics.rowPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // Stored sightings for this private address, plus the count of other
    // addresses that carried the same advert shape (possibly related only).
    private var historyPanel: some View {
        Panel {
            VStack(alignment: .leading, spacing: 8) {
                Text("History on this iPhone")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.textSecondary)
                    .textCase(.uppercase)
                    .tracking(0.6)
                if let h = history, h.records > 0 {
                    historyRow("Sessions stored", "\(h.sessions) · \(h.adverts.formatted()) adverts")
                    if let first = h.firstSeen {
                        historyRow("First stored", DetectionLogStore.longDate(first))
                    }
                    if let best = h.bestRssi {
                        historyRow("Best signal stored", "\(best) dBm")
                    }
                    if h.otherAddresses > 0 {
                        historyRow("Possibly related", "\(h.otherAddresses) other private address\(h.otherAddresses == 1 ? "" : "es") carried the same advert shape. iOS can rotate addresses, so this is a clue, not proof of one device.")
                    } else {
                        historyRow("Possibly related", "No other stored address carries this advert shape yet.")
                    }
                } else {
                    Text("No stored history for this private address yet. Squatcher saves nearby devices while Bluetooth is on and the app is open.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("iOS rotates the private Bluetooth address. A new address can be the same device; the history keeps the two separate and marks the advert-shape link as a clue only.")
                    .font(.caption)
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Metrics.rowPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func historyRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(Theme.textTertiary)
            Text(value)
                .font(.footnote.monospacedDigit())
                .foregroundColor(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func loadHistory() {
        let key = device.id
        let fp = Fingerprint.ble(
            type: device.match?.type ?? "",
            mfgId: device.mfgId,
            services: device.servicesText,
            name: device.name
        )
        store.history(deviceKey: key, fingerprint: fp) { result in
            self.history = result
        }
    }

    private func matchMeta(_ match: BleMatch) -> String {
        var parts: [String] = []
        if !match.conf.isEmpty { parts.append(match.conf) }
        if !match.vendor.isEmpty { parts.append("Vendor label \(match.vendor)") }
        return parts.joined(separator: " · ")
    }

    private func matchRow(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundColor(Theme.textTertiary)
                .textCase(.uppercase)
                .tracking(0.5)
            Text(text)
                .font(.footnote)
                .foregroundColor(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var proximityText: String {
        if device.rssi >= -55 { return "Very close" }
        if device.rssi >= -70 { return "Close" }
        if device.rssi >= -85 { return "Near" }
        return "Far"
    }

    private var proximityColor: Color {
        if device.rssi >= -70 { return Theme.mint }
        if device.rssi >= -85 { return Theme.amber }
        return Theme.textSecondary
    }

    private var firstSeenText: String {
        let seconds = max(0, Int(Date().timeIntervalSince(device.firstSeen)))
        if seconds < 60 { return "\(seconds) s ago" }
        return "\(seconds / 60) min ago"
    }

    // v20: your own label wins over the advert name.
    private var displayTitle: String {
        let custom = meta.meta(device.id).label
        if !custom.isEmpty { return custom }
        return device.name.isEmpty ? "Unnamed device" : device.name
    }

    // v20: known device toggle and your label and note for this device.
    private var knownPanel: some View {
        let isKnown = known.isKnown(device)
        let fallback = displayTitle == "Unnamed device" ? (device.match?.title ?? "this device") : displayTitle
        return Panel {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Known device")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                    Text(isKnown
                         ? "Left out of detection alerts, the area list and the flagged counts. It keeps its KNOWN tag in the nearby list and stays in the scan log."
                         : "Mark your own gear once. It keeps its KNOWN tag and stays in the scan log, but raises no alert, adds nothing to the area list and stays out of the flagged counts.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Toggle("", isOn: Binding(get: { isKnown }, set: { _ in
                    let clean = labelText.trimmingCharacters(in: .whitespacesAndNewlines)
                    known.toggle(deviceKey: device.id, fingerprint: known.fingerprint(for: device), label: clean.isEmpty ? fallback : clean)
                }))
                .labelsHidden()
                .tint(Theme.sky)
                .accessibilityLabel("Known device")
            }
            .padding(.horizontal, Metrics.rowPadding)
            .padding(.vertical, 11)
            RowDivider()
            VStack(alignment: .leading, spacing: 7) {
                PanelLabel("Your label")
                TextField("My device name", text: $labelText)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
                PanelLabel("Your note")
                TextField("Why it is known or what to check", text: $noteText)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
                HStack(spacing: 8) {
                    SmallButton(title: "Save", systemImage: "checkmark", tint: Theme.mint) {
                        meta.set(key: device.id, label: labelText, note: noteText)
                        savedNote = "Saved on this iPhone."
                    }
                    .accessibilityLabel("Save your label and note for this device")
                    if !savedNote.isEmpty {
                        Text(savedNote)
                            .font(.caption)
                            .foregroundColor(Theme.mint)
                    }
                    Spacer(minLength: 4)
                }
            }
            .padding(.horizontal, Metrics.rowPadding)
            .padding(.vertical, 11)
        }
    }

    private func loadMeta() {
        guard !metaLoaded else { return }
        metaLoaded = true
        let m = meta.meta(device.id)
        labelText = m.label
        noteText = m.note
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayTitle)
                            .font(.title3.weight(.bold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                        Text(device.categoryLine)
                            .font(.caption.monospaced())
                            .foregroundColor(Theme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    knownPanel
                    if let match = device.match {
                        matchPanel(match)
                    }
                    classificationPanel

                    Panel {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(device.rssi) dBm")
                                    .font(.system(size: 30, weight: .bold, design: .monospaced))
                                    .foregroundColor(proximityColor)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                Text(proximityText)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundColor(proximityColor)
                            }
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 3) {
                                Text("Best \(device.bestRssi) dBm")
                                    .font(.footnote.weight(.semibold).monospacedDigit())
                                    .foregroundColor(.white)
                                Text("\(device.adverts.formatted()) adverts")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundColor(Theme.textSecondary)
                                Text("First seen \(firstSeenText)")
                                    .font(.footnote)
                                    .foregroundColor(Theme.textSecondary)
                            }
                        }
                        .padding(Metrics.rowPadding)
                    }

                    Panel {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Signal, last few seconds")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundColor(Theme.textSecondary)
                                    .textCase(.uppercase)
                                    .tracking(0.6)
                                Spacer(minLength: 6)
                                Text(SignalTrend.text(device.signalHistory))
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(SignalTrend.color(device.signalHistory))
                            }
                            SignalHistoryGraph(samples: device.signalHistory)
                                .frame(height: 74)
                            HStack {
                                Text("weak")
                                Spacer()
                                Text("strong")
                            }
                            .font(.caption2)
                            .foregroundColor(Theme.textTertiary)
                        }
                        .padding(Metrics.rowPadding)
                    }

                    historyPanel

                    Button(action: onTrack) {
                        Label(
                            tracked ? "Stop tracking" : "Track this device",
                            systemImage: tracked ? "bell.slash.fill" : "bell.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(tracked ? Theme.amber : Theme.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(
                            tracked ? Theme.amber.opacity(0.16) : Theme.mint,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(PressButtonStyle())
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(tracked ? Theme.amber.opacity(0.35) : Color.white.opacity(0.2), lineWidth: 1)
                    )
                    .accessibilityLabel(tracked ? "Stop tracking this device" : "Track this device")

                    Text("Track vibrates the iPhone when this device is heard at -65 dBm or stronger (about arm's length). Tracking keeps running while the app is open, also after you close this card.")
                        .font(.footnote)
                        .foregroundColor(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
            .background(AppBackground())
            .navigationTitle("Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Close", action: onClose)
                        .foregroundColor(Theme.mint)
                }
            }
        }
        .task(id: device.id) {
            loadHistory()
            loadMeta()
        }
        // The store publishes fresh statistics after new rows are saved, so an
        // open card picks up new stored rows without being reopened.
        .onChange(of: store.stats) { _ in loadHistory() }
        .preferredColorScheme(.dark)
    }
}

// Shown when the picked device stops advertising and drops out of the list.
// If that device is the tracked one, Stop tracking is offered here too, so
// tracking can be cancelled while the device is out of range.
struct DeviceLostView: View {
    let tracked: Bool
    let onStopTracking: () -> Void
    let onClose: () -> Void

    var body: some View {
        NavigationView {
            VStack(spacing: 12) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundColor(Theme.textTertiary)
                Text("Signal lost")
                    .font(.headline.weight(.semibold))
                    .foregroundColor(.white)
                Text("This device is not heard any more. Move closer and it will show up in the list again.")
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if tracked {
                    Button(action: onStopTracking) {
                        Label("Stop tracking", systemImage: "bell.slash.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(Theme.amber)
                            .padding(.horizontal, 18)
                            .frame(height: 44)
                            .background(Theme.amber.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Theme.amber.opacity(0.35), lineWidth: 1)
                            )
                    }
                    .buttonStyle(PressButtonStyle(scale: 0.97))
                    .accessibilityLabel("Stop tracking this device")
                    .padding(.top, 4)
                }
                Button("Close", action: onClose)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.mint)
                    .padding(.top, 4)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppBackground())
            .navigationTitle("Device")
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
}

// A line of the last RSSI samples (about the last 12 seconds) on a fixed
// -100 to -35 dBm scale, so a taller line always means a stronger signal.
struct SignalHistoryGraph: View {
    let samples: [Int]
    private let low = -100.0
    private let high = -35.0

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.panelRaised)
                if samples.count >= 2 {
                    Path { path in
                        for (index, rssi) in samples.enumerated() {
                            let x = w * CGFloat(index) / CGFloat(max(1, samples.count - 1))
                            let t = min(1.0, max(0.0, (Double(rssi) - low) / (high - low)))
                            let y = h - h * CGFloat(t)
                            if index == 0 {
                                path.move(to: CGPoint(x: x, y: y))
                            } else {
                                path.addLine(to: CGPoint(x: x, y: y))
                            }
                        }
                    }
                    .stroke(Theme.mint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                } else {
                    Text("Waiting for more adverts...")
                        .font(.caption)
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
    }
}
