import SwiftUI
import AVFoundation

// Demo profiles in catalog order, one group per detection type, for the
// Tester submenus.
private struct CatalogGroup: Identifiable {
    let type: String
    let items: [DemoProfile]
    var id: String { type }
}

// Deterministic self-tests for the shared logic: correlation, classification,
// profiles, summaries and report rendering. They use synthetic values only
// and never touch the logs or the history store.
private enum DiagnosticsSelfTest {
    static func run() -> [CoreTestResult] {
        var out: [CoreTestResult] = []
        let now = Date()

        // Correlation outcomes.
        let a = CorrelationFeature(deviceKey: "AA", type: "FLOCK", vendor: "Flock-BLE", mfgId: "0x09C8", services: ["0x180F"], name: "Flock-AB12", lat: 39.10, lon: -121.60, acc: 10, firstSeen: now, lastSeen: now)
        let b = CorrelationFeature(deviceKey: "AA", type: "FLOCK", vendor: "Flock-BLE", mfgId: "0x09C8", services: ["0x180F"], name: "Flock-AB12", lat: 39.10, lon: -121.60, acc: 10, firstSeen: now, lastSeen: now)
        let c = CorrelationFeature(deviceKey: "BB", type: "FLOCK", vendor: "Flock-BLE", mfgId: "0x09C8", services: ["0x180F"], name: "Flock-AB12", lat: nil, lon: nil, acc: nil, firstSeen: now, lastSeen: now)
        let d = CorrelationFeature(deviceKey: "CC", type: "AXON", vendor: "Axon-BWC", mfgId: "0x0001", services: [], name: "Axon", lat: nil, lon: nil, acc: nil, firstSeen: now, lastSeen: now)
        let e = CorrelationFeature(deviceKey: "DD", type: "", vendor: "", mfgId: "", services: [], name: "", lat: nil, lon: nil, acc: nil, firstSeen: now, lastSeen: now)
        let f = CorrelationFeature(deviceKey: "EE", type: "", vendor: "", mfgId: "", services: [], name: "", lat: nil, lon: nil, acc: nil, firstSeen: now, lastSeen: now)
        let same = CorrelationEngine.compare(a, b)
        let rotated = CorrelationEngine.compare(a, c)
        let other = CorrelationEngine.compare(a, d)
        let thin = CorrelationEngine.compare(e, f)
        out.append(CoreTestResult(name: "Correlation: same address", passed: same.outcome == .likely, detail: same.outcome.label))
        out.append(CoreTestResult(name: "Correlation: rotated address", passed: rotated.outcome == .possible, detail: "\(rotated.outcome.label) · \(String(format: "%.2f", rotated.score))"))
        out.append(CoreTestResult(name: "Correlation: different type", passed: other.outcome == .unrelated, detail: other.outcome.label))
        out.append(CoreTestResult(name: "Correlation: empty adverts", passed: thin.outcome == .insufficient, detail: thin.outcome.label))

        // Classification level and evidence.
        let factors = ClassificationScorer.factors(mfgId: "0x004C", mfgName: "Apple", services: "0x180F", name: "AirTag", hint: "(Apple?)", mfgHex: "4C0012", serviceData: "")
        let cls = ClassificationScorer.make(type: "AIRTAG", title: "AIR TAG", vendor: "Apple", grade: "HIGH CONF", factors: factors)
        out.append(CoreTestResult(
            name: "Classification: high grade",
            passed: cls.level == .strong && cls.score >= 80 && factors.contains { $0.contains("0x004C") },
            detail: "\(cls.level.short) · \(cls.score)/100 · \(factors.count) fields"
        ))

        // Profiles: group by app address, leave test rows out.
        let r1 = ObservationRecord(id: "ble:X:s1", kind: .ble, source: .bluetooth, firstSeen: now, lastSeen: now, count: 5, deviceKey: "X", sessionKey: "s1", name: "Flock-AB12", classification: cls)
        let r2 = ObservationRecord(id: "ble:X:s2", kind: .ble, source: .bluetooth, firstSeen: now.addingTimeInterval(60), lastSeen: now.addingTimeInterval(60), count: 3, deviceKey: "X", sessionKey: "s2", name: "Flock-AB12", classification: cls)
        let testRow = ObservationRecord(id: "ble:Y:s1", kind: .ble, source: .bluetooth, origin: .test, firstSeen: now, lastSeen: now, count: 9, deviceKey: "Y", sessionKey: "s1", name: "Demo")
        let profiles = ProfileBuilder.build(from: [r1, r2, testRow])
        let okProfile = profiles.count == 1 && profiles.first?.advertCount == 8 && profiles.first?.sessionCount == 2
        out.append(CoreTestResult(name: "Profiles: group and exclude test", passed: okProfile, detail: "\(profiles.count) profile · \(profiles.first?.advertCount ?? 0) adverts"))

        // Summary sentences with exact numbers.
        var stats = AnalysisStats()
        stats.adverts = 42
        stats.groups = 11
        stats.matchedGroups = 3
        stats.matchCountsByType = ["FLOCK": 2, "AIRTAG": 1]
        stats.groupKeys = ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k"]
        stats.previousKeys = ["a", "x"]
        stats.wifiHosts = 6
        stats.sirenEvents = 1
        stats.sirenSeconds = 5.6
        stats.sirenPatterns = ["Wail": 1]
        let summary = SummaryEngine.summary(stats, periodAdverb: "today")
        let okSummary = summary.contains { $0.contains("42 Bluetooth advertisements") }
            && summary.contains { $0.contains("11 distinct observation groups") }
            && summary.contains { $0.contains("AIRTAG 1") }
            && summary.contains { $0.contains("6 hosts") }
        out.append(CoreTestResult(name: "Summary: numbers from stats", passed: okSummary, detail: summary.first ?? ""))

        // Report text and JSON.
        let doc = ReportDocument(
            kind: .bluetooth,
            generatedAt: now,
            appVersion: AppInfo.version,
            firmwareVersion: AppInfo.firmware,
            sections: [ReportDocument.Section(title: "Test section", lines: ["42 adverts"])],
            limitations: ReportDocument.standardLimitations
        )
        let text = doc.text()
        let jsonOK: Bool
        if let data = doc.jsonData(), let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            jsonOK = (obj["report"] as? String) == "bluetooth" && (obj["limitations"] as? [String])?.isEmpty == false
        } else {
            jsonOK = false
        }
        out.append(CoreTestResult(
            name: "Report: text and JSON",
            passed: text.contains("42 adverts") && text.contains("END OF REPORT") && jsonOK,
            detail: jsonOK ? "text + JSON valid" : "JSON failed"
        ))
        return out
    }
}

// Diagnostics sheet, opened from the Radar header. It keeps the demo trigger
// (now marked as test data) and adds permission checks, hardware state,
// deterministic self-tests, build and history store details, and the alert
// history.
struct TesterTab: View {
    @ObservedObject private var engine: EngineController
    @ObservedObject private var store: ObservationStore
    @ObservedObject private var alert: AlertCenter
    @ObservedObject private var ble: BleManager
    @ObservedObject private var location: LocationManager
    @ObservedObject private var monitor: FieldMonitor
    @ObservedObject private var feedback: AlertFeedbackStore
    @ObservedObject private var siren: SirenDetector
    let onTriggered: () -> Void
    let onClose: (() -> Void)?

    @AppStorage("demoProfile") private var selectedProfile: Int = -1
    @AppStorage("demoRssi") private var rssiText: String = "-50"
    @FocusState private var rssiFocused: Bool
    @State private var testResults: [CoreTestResult] = []
    @State private var testRuns = 0
    @State private var clearedMessage = ""
    private let catalogGroups: [CatalogGroup]

    init(model: AppModel, onTriggered: @escaping () -> Void, onClose: (() -> Void)? = nil) {
        _engine = ObservedObject(wrappedValue: model.engine)
        _store = ObservedObject(wrappedValue: model.store)
        _alert = ObservedObject(wrappedValue: model.alert)
        _ble = ObservedObject(wrappedValue: model.ble)
        _location = ObservedObject(wrappedValue: model.location)
        _monitor = ObservedObject(wrappedValue: model.monitor)
        _siren = ObservedObject(wrappedValue: model.siren)
        _feedback = ObservedObject(wrappedValue: model.feedback)
        self.onTriggered = onTriggered
        self.onClose = onClose
        var order: [String] = []
        var byType: [String: [DemoProfile]] = [:]
        for profile in model.engine.catalog {
            if byType[profile.type] == nil {
                order.append(profile.type)
                byType[profile.type] = []
            }
            byType[profile.type]?.append(profile)
        }
        catalogGroups = order.map { CatalogGroup(type: $0, items: byType[$0] ?? []) }
    }

    var body: some View {
        PageScroll {
            PageHeader(title: "Diagnostics", subtitle: "Self-tests, permissions, build info and the demo trigger.") {
                if let onClose = onClose {
                    SmallButton(title: "Close", systemImage: "xmark", tint: Theme.mint) {
                        onClose()
                    }
                    .accessibilityLabel("Close diagnostics")
                }
            }
            selfTestPanel
            systemPanel
            dataPanel
            if !alert.history.isEmpty {
                alertHistoryPanel
            }
            demoPanel
        }
        .onAppear { ensureSelectedProfile() }
        .onDisappear { rssiFocused = false }
    }

    // MARK: Self-tests

    private var selfTestPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(
                icon: "checkmark.seal",
                tint: Theme.mint,
                title: "Self-tests",
                trailing: testResults.isEmpty ? nil : "\(testResults.filter { $0.passed }.count)/\(testResults.count) pass"
            )
            Panel {
                if testResults.isEmpty {
                    Text("Runs the siren detector, correlation, profile, summary and report checks on synthetic data. It never writes a log row.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(Metrics.rowPadding)
                } else {
                    ForEach(Array(testResults.enumerated()), id: \.offset) { item in
                        if item.offset > 0 { RowDivider() }
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.element.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.footnote.weight(.bold))
                                .foregroundColor(item.element.passed ? Theme.mint : Theme.coral)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.element.name)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundColor(.white)
                                Text(item.element.detail)
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.horizontal, Metrics.rowPadding)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                RowDivider()
                HStack(spacing: 10) {
                    Button {
                        testResults = DiagnosticsSelfTest.run() + SirenSelfTest.runAll()
                        testRuns += 1
                    } label: {
                        Label("Run self-tests", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(Theme.onAccent)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Theme.mint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressButtonStyle())
                    if testRuns > 0 {
                        Text("\(testRuns) run\(testRuns == 1 ? "" : "s")")
                            .font(.caption)
                            .foregroundColor(Theme.textTertiary)
                    }
                }
                .padding(Metrics.rowPadding)
            }
            NoteText("These checks cover the shared logic with synthetic inputs. They do not prove audio, Bluetooth or GPS behavior on this iPhone; those need real signals.")
        }
    }

    // MARK: Permissions and hardware

    private var micText: String {
        if siren.listening { return "Listening for sirens" }
        if siren.permissionDenied { return "Denied · open Settings from Radar" }
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted: return "Allowed · tap Listen on Radar to test"
        case .denied: return "Denied · open Settings from Radar"
        case .undetermined: return "Not asked yet · tap Listen on Radar"
        @unknown default: return "Unknown"
        }
    }

    private var systemPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "lock.shield", tint: Theme.sky, title: "Permissions & hardware")
            Panel {
                StatusRow(
                    color: ble.needsSettings ? Theme.coral : (ble.scanning ? Theme.mint : (ble.poweredOn ? Theme.amber : Theme.textTertiary)),
                    title: "Bluetooth",
                    value: ble.scanning ? "Scanning" : (ble.poweredOn ? "Paused" : (ble.needsSettings ? "Needs Settings" : "Unavailable")),
                    detail: ble.stateText
                )
                RowDivider()
                StatusRow(
                    color: location.needsSettings ? Theme.coral : (location.fixAvailable ? Theme.mint : Theme.amber),
                    title: "Location",
                    value: location.fixAvailable ? location.accuracyText : (location.needsSettings ? "Denied" : "Waiting"),
                    detail: location.statusText
                )
                RowDivider()
                StatusRow(
                    color: siren.permissionDenied ? Theme.coral : (siren.listening ? Theme.mint : Theme.textSecondary),
                    title: "Microphone",
                    value: siren.permissionDenied ? "Denied" : (siren.listening ? "On" : "Off"),
                    detail: micText
                )
                RowDivider()
                StatusRow(
                    color: monitor.batteryGuardOn ? Theme.amber : Theme.mint,
                    title: "Battery & storage",
                    value: (monitor.batteryPercent.map { "\($0)%" } ?? "—") + (monitor.batteryCharging ? " · Charging" : ""),
                    detail: "Battery guard \(monitor.batteryGuardOn ? "on" : "off") · Low Power Mode \(monitor.lowPowerMode ? "on" : "off") · \(monitor.freeStorageText)"
                )
            }
            NoteText("Bluetooth, location and the microphone run only while Squatcher is in the foreground. iOS stops them in the background.")
        }
    }

    // MARK: Build and data

    private var dataPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "internaldrive", tint: Theme.sky, title: "Build & history store")
            Panel {
                StatusRow(
                    color: Theme.mint,
                    title: "Application",
                    value: "Squatcher \(AppInfo.short) (\(AppInfo.version))",
                    detail: "\(AppInfo.codename) · firmware SquatchWatch \(AppInfo.firmware) · signatures v\(AppInfo.signatureVersion)"
                )
                RowDivider()
                StatusRow(
                    color: store.stats.lastError.isEmpty ? Theme.sky : Theme.coral,
                    title: "History store",
                    value: "schema v\(store.stats.schemaVersion) · \(store.stats.databaseBytes / 1024) KB",
                    detail: "\(store.stats.observations) field observations · \(store.stats.bleGroups) BLE groups · \(store.stats.matches) matched · \(store.stats.profiles) profiles · \(store.stats.wifiHosts) Wi-Fi hosts · \(store.stats.sirenEvents) siren events · \(store.stats.testRows) test rows"
                )
                RowDivider()
                StatusRow(
                    color: store.ready ? Theme.mint : Theme.amber,
                    title: "Today",
                    value: "\(store.stats.todayAdverts.formatted()) adverts",
                    detail: "\(store.stats.todayGroups) groups · \(store.stats.todayMatches) matched · \(store.lastUpdated.map { "flushed \(SirenLogStore.clock($0))" } ?? "not flushed yet")\(store.stats.lastError.isEmpty ? "" : " · error: \(store.stats.lastError)")"
                )
                if store.stats.testRows > 0 {
                    RowDivider()
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Test data")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                            Text(clearedMessage.isEmpty ? "\(store.stats.testRows) row\(store.stats.testRows == 1 ? "" : "s") marked as test data. They are left out of field counts, profiles and reports." : clearedMessage)
                                .font(.footnote)
                                .foregroundColor(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6)
                        SmallButton(title: "Remove", systemImage: "trash.fill", tint: Theme.coral) {
                            store.deleteTestRows { removed in
                                self.clearedMessage = "Removed \(removed) test row\(removed == 1 ? "" : "s"). CSV logs are not changed."
                            }
                        }
                        .accessibilityLabel("Remove test rows from the history store")
                    }
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 10)
                }
            }
            NoteText("The history store is a local SQLite file in Application Support. It imports older detection and siren CSV logs once and never edits or deletes them. Test rows are flagged and kept out of field counts, profiles and reports.")
        }
    }

    // MARK: Alert history

    private var alertHistoryPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "bell.badge", tint: Theme.amber, title: "Alert history", trailing: "\(alert.history.count)")
            Panel {
                ForEach(Array(alert.history.prefix(6).enumerated()), id: \.element.id) { item in
                    if item.offset > 0 { RowDivider() }
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(item.element.priority >= 2 ? Theme.coral : Theme.amber)
                            .frame(width: 7, height: 7)
                            .padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.element.message)
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(.white)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(item.element.category.uppercased()) · \(SirenLogStore.clock(item.element.at))\(item.element.demo == true ? " · DEMO" : "")\(item.element.acknowledged ? " · ACKNOWLEDGED" : "")")
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(Theme.textTertiary)
                            if !item.element.detail.isEmpty {
                                Text(item.element.detail)
                                    .font(.caption)
                                    .foregroundColor(Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            feedbackMenu(for: item.element)
                        }
                        Spacer(minLength: 6)
                        if !item.element.acknowledged {
                            Button("Ack") {
                                alert.acknowledge(item.element.id)
                            }
                            .font(.caption.weight(.bold))
                            .foregroundColor(Theme.mint)
                            .frame(minHeight: 32)
                        }
                    }
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 9)
                }
                RowDivider()
                HStack(spacing: 10) {
                    SmallButton(title: "Acknowledge all", systemImage: "checkmark", tint: Theme.mint) {
                        alert.acknowledgeAll()
                    }
                    Spacer(minLength: 6)
                    SmallButton(title: "Clear history", systemImage: "trash.fill", tint: Theme.coral) {
                        alert.clearHistory()
                    }
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 4)
            }
            NoteText("Alerts from detections, sirens, known spots, the tracked-device alarm and low storage. The newest 40 are kept on this iPhone. Label a row Real, Not real or Unsure; your counts show in Settings > Your alert labels.")
        }
    }

    // v20: your own label on an alert (Real, Not real, Unsure). The counts on
    // Settings are your labels only, not a model score.
    private func feedbackMenu(for record: AlertRecord) -> some View {
        let current = feedback.label(for: record.id)
        let tint: Color = current == nil ? Theme.amber : (current == .real ? Theme.mint : (current == .notReal ? Theme.coral : Theme.textSecondary))
        return Menu {
            ForEach(FeedbackLabel.allCases, id: \.self) { option in
                Button(option.title) {
                    feedback.set(option, for: record.id, kind: record.category)
                }
            }
            if current != nil {
                Button("Clear label") {
                    feedback.set(nil, for: record.id, kind: record.category)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: current == nil ? "hand.thumbsup" : "hand.thumbsup.fill")
                    .font(.caption2.weight(.bold))
                Text(current == nil ? "Label this alert" : "Your label: \(current?.title ?? "")")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundColor(tint)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Color.white.opacity(0.06), in: Capsule())
            .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
        }
        .accessibilityLabel(current == nil ? "Label this alert Real, Not real or Unsure" : "Your label: \(current?.title ?? ""). Change it")
        .padding(.top, 3)
    }

    // MARK: Demo trigger

    private var demoPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(icon: "bolt.fill", tint: Theme.amber, title: "Demo trigger")
            Panel {
                profileRow
                RowDivider()
                rssiRow
                RowDivider()
                triggerButton
            }
            NoteText("Fakes a detection without a nearby device. It writes a firmware log row marked with the test address 02:5A:51, vibrates like a real alert, and adds one test row to the history store. Test rows stay out of field counts, profiles and reports; the Log tab hides the marked row and notes how many it left out. Remove deletes the history test rows; CSV files are not changed.")
        }
    }

    private var profileRow: some View {
        Menu {
            ForEach(catalogGroups) { group in
                Menu("\(group.type) (\(group.items.count))") {
                    ForEach(group.items) { profile in
                        Button {
                            selectedProfile = profile.id
                        } label: {
                            if profile.id == selectedProfile {
                                Label(profile.label, systemImage: "checkmark")
                            } else {
                                Text(profile.label)
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Text("Profile")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Spacer(minLength: 8)
                Text(selectedProfileTitle)
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.textTertiary)
            }
            .padding(.horizontal, Metrics.rowPadding)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .disabled(engine.catalog.isEmpty)
        .accessibilityLabel("Demo profile: \(selectedProfileTitle)")
    }

    private var rssiRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Signal strength")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Text("RSSI in dBm, -100 to 0")
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            TextField("-50", text: $rssiText)
                .keyboardType(.numbersAndPunctuation)
                .multilineTextAlignment(.center)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundColor(.white)
                .frame(width: 76, height: 44)
                .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(rssiFocused ? Theme.mint.opacity(0.6) : Theme.stroke, lineWidth: 1)
                )
                .focused($rssiFocused)
                .submitLabel(.done)
                .onSubmit { triggerDemo() }
                .accessibilityLabel("RSSI in dBm")
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 12)
    }

    private var triggerButton: some View {
        Button {
            triggerDemo()
        } label: {
            Label("Trigger Demo Alert", systemImage: "bolt.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(Theme.onWarm)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(
                    LinearGradient(
                        colors: [Theme.amberHi, Theme.amber],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.25), lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
        .disabled(engine.catalog.isEmpty)
        .opacity(engine.catalog.isEmpty ? 0.4 : 1)
        .padding(12)
        .accessibilityHint("Sends a fake detection and shows the alert on the Watch tab")
    }

    private var selectedProfileTitle: String {
        guard let profile = engine.catalog.first(where: { $0.id == selectedProfile }) else {
            return "Choose a profile"
        }
        return "\(profile.type) · \(profile.label)"
    }

    private func ensureSelectedProfile() {
        if !engine.catalog.contains(where: { $0.id == selectedProfile }) {
            let fallback = engine.catalog.first(where: { $0.label == "Apple AirTag" }) ?? engine.catalog.first
            selectedProfile = fallback?.id ?? 0
        }
    }

    private func triggerDemo() {
        rssiFocused = false
        let typed = Int(rssiText.trimmingCharacters(in: .whitespaces)) ?? -50
        let rssi = max(-100, min(0, typed))
        engine.trigger(profile: selectedProfile, rssi: rssi)
        // One explicit test row for Diagnostics; real devices heard while the
        // demo alert runs stay production records.
        store.recordTestRow(
            name: selectedProfileTitle,
            note: "Diagnostics demo trigger at \(rssi) dBm. Not a field observation."
        )
        onTriggered()
    }
}
