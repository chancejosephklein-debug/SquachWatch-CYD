import SwiftUI

// v20 Settings hub: the "Field Kit" controls that used to be spread over the
// tabs. Alerts (spoken callouts, quiet hours, repeat window, room
// sensitivity), known devices, your alert labels, coverage, the laptop Wi-Fi
// sensor, the data tools (history explorer, profiles, map, tracker check,
// audit log, backup, multi-select share), the re-sign reminder, the start tab
// and the intro. The gear button on Watch, Radar, Signals and Log opens it.

extension Notification.Name {
    static let squatcherOpenSettings = Notification.Name("squatcherOpenSettings")
    static let squatcherStartDrive = Notification.Name("squatcherStartDrive")
}

struct SettingsGearButton: View {
    var body: some View {
        Button {
            NotificationCenter.default.post(name: .squatcherOpenSettings, object: nil)
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .frame(width: 40, height: 40)
                .background(Theme.panelRaised, in: Circle())
                .overlay(Circle().stroke(Theme.stroke, lineWidth: 1))
        }
        .buttonStyle(PressButtonStyle(scale: 0.95))
        .accessibilityLabel("Open settings")
    }
}

struct SettingsHubView: View {
    @ObservedObject private var known: KnownDevicesStore
    @ObservedObject private var feedback: AlertFeedbackStore
    @ObservedObject private var places: PlacesStore
    @ObservedObject private var nearby: NearbyWifiSensor
    @ObservedObject private var coverage: CoverageTracker
    @ObservedObject private var location: LocationManager
    @ObservedObject private var area: AreaSightingsStore
    @ObservedObject private var wifi: WifiLanScanner
    private let store: ObservationStore
    let onClose: () -> Void

    @AppStorage(FieldKeys.speech) private var speechOn = true
    @AppStorage(FieldKeys.surveillanceOnly) private var surveillanceOnly = false
    @AppStorage(FieldKeys.sirenCallout) private var sirenCalloutOn = true
    @AppStorage(FieldKeys.knownSpot) private var knownSpotOn = true
    @AppStorage(FieldKeys.trackLost) private var trackLostOn = true
    @AppStorage(FieldKeys.sirenSensitivity) private var sensitivityRaw = SirenSensitivity.normal.rawValue
    @AppStorage(FieldKeys.batteryGuard) private var guardOn = true
    @AppStorage(FieldKitKeys.quietEnabled) private var quietOn = false
    @AppStorage(FieldKitKeys.quietStart) private var quietStart = 22
    @AppStorage(FieldKitKeys.quietEnd) private var quietEnd = 7
    @AppStorage(FieldKitKeys.repeatMinutes) private var repeatMinutes = 5
    @AppStorage(FieldKitKeys.startTab) private var startTabRaw = ""

    @State private var sensorText = ""
    @State private var sensorMessage = ""
    @State private var backupMessage = ""
    @State private var backupURL: URL?
    @State private var showMap = false
    @State private var showIntro = false
    @State private var resignOn = ResignReminder.isOn
    @State private var resignText = ResignReminder.statusText()

    init(model: AppModel, onClose: @escaping () -> Void) {
        _known = ObservedObject(wrappedValue: model.known)
        _feedback = ObservedObject(wrappedValue: model.feedback)
        _places = ObservedObject(wrappedValue: model.places)
        _nearby = ObservedObject(wrappedValue: model.nearbyWifi)
        _coverage = ObservedObject(wrappedValue: model.coverage)
        _location = ObservedObject(wrappedValue: model.location)
        _area = ObservedObject(wrappedValue: model.area)
        _wifi = ObservedObject(wrappedValue: model.wifiLan)
        self.store = model.store
        self.onClose = onClose
    }

    private static let startChoices: [(title: String, raw: String)] = [
        ("Last used", ""),
        ("Watch", "watch"),
        ("Radar", "radar"),
        ("Signals", "signals"),
        ("Log", "log"),
        ("Look", "look"),
    ]

    private var sensitivity: SirenSensitivity { SirenSensitivity.from(sensitivityRaw) }

    var body: some View {
        NavigationStack {
            PageScroll {
                PageHeader(title: "Settings", subtitle: "Field Kit · \(AppInfo.version) \(AppInfo.codename)") {
                    Button("Close", action: onClose)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.mint)
                        .frame(minHeight: 40)
                        .accessibilityLabel("Close settings")
                }

                alertPanel
                knownPanel
                feedbackPanel
                coveragePanel
                wifiSensorPanel
                toolsPanel
                reminderPanel
                startPanel
                introPanel
                NoteText("Squatcher runs only while it is in front. iPhone stops Bluetooth, Wi-Fi and microphone capture when the app goes to the background. The free Apple ID build expires after 7 days.")
            }
            .navigationBarHidden(true)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            sensorText = NearbyWifiSensor.normalize(UserDefaults.standard.string(forKey: FieldKitKeys.wifiSensorURL) ?? "")
            resignOn = ResignReminder.isOn
            resignText = ResignReminder.statusText()
        }
        .sheet(isPresented: $showMap) {
            FieldMapView(area: area, places: places, location: location, store: store) {
                showMap = false
            }
            .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $showIntro) {
            OnboardingView {
                showIntro = false
            }
        }
    }

    // MARK: Alerts

    private var alertPanel: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "bell.badge", tint: Theme.mint, title: "Alerts")
            Panel {
                toggleRow("Spoken alerts", "Reads detection alerts out loud. Quiet hours and known devices hold it back.", isOn: $speechOn)
                RowDivider()
                toggleRow("Surveillance types only", "Call out only fresh matches from the surveillance family.", isOn: $surveillanceOnly)
                RowDivider()
                toggleRow("Siren callout", "Speaks and vibrates when the siren listener hears a siren pattern.", isOn: $sirenCalloutOn)
                RowDivider()
                toggleRow("Known spot reminder", "Banners a saved area sighting when the beacon repeats near its spot.", isOn: $knownSpotOn)
                RowDivider()
                toggleRow("Tracked device lost alarm", "Banners when a tracked device is not heard for 50 seconds.", isOn: $trackLostOn)
                RowDivider()
                toggleRow("Quiet hours", "No sound, vibration or banners inside this window. Alerts still go into the history list, marked \"quiet hours\".", isOn: $quietOn)
                if quietOn {
                    hourRow("Quiet from", value: $quietStart)
                    hourRow("Quiet to", value: $quietEnd)
                    Text(quietSummary)
                        .font(.caption)
                        .foregroundColor(quietHoursActive ? Theme.amber : Theme.textTertiary)
                        .padding(.horizontal, Metrics.rowPadding)
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    PanelLabel("Repeat window")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(AlertPolicy.repeatChoices, id: \.self) { choice in
                                SelectChip(title: AlertPolicy.repeatTitle(choice), selected: repeatMinutes == choice) {
                                    repeatMinutes = choice
                                }
                                .accessibilityAddTraits(repeatMinutes == choice ? [.isSelected] : [])
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    Text("Limits detection and siren alerts to one per type inside the window. The scan log and history store keep every record.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 10)
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    PanelLabel("Siren room sensitivity")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(SirenSensitivity.allCases) { option in
                                SelectChip(title: option.title, selected: sensitivity == option) {
                                    sensitivityRaw = option.rawValue
                                }
                                .accessibilityAddTraits(sensitivity == option ? [.isSelected] : [])
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    Text(sensitivity.detail + " Calibrate a room from the siren panel on Radar: it learns the room's noise floor for this session.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 10)
            }
        }
        .onChange(of: speechOn) { v in AuditLog.write("Setting: spoken alerts \(v ? "on" : "off")") }
        .onChange(of: surveillanceOnly) { v in AuditLog.write("Setting: surveillance only \(v ? "on" : "off")") }
        .onChange(of: quietOn) { v in AuditLog.write("Setting: quiet hours \(v ? "on" : "off")") }
        .onChange(of: quietStart) { v in AuditLog.write("Setting: quiet from \(AlertPolicy.hourTitle(v))") }
        .onChange(of: quietEnd) { v in AuditLog.write("Setting: quiet to \(AlertPolicy.hourTitle(v))") }
        .onChange(of: repeatMinutes) { v in AuditLog.write("Setting: repeat window \(v) min") }
        .onChange(of: sensitivityRaw) { v in AuditLog.write("Setting: siren sensitivity \(SirenSensitivity.from(v).title)") }
    }

    private var quietSummary: String {
        if quietStart == quietEnd {
            return "Start and end are the same hour, so quiet hours stay off. Pick two different hours."
        }
        let active = AlertGate.isQuiet()
        return "Quiet \(AlertPolicy.hourTitle(quietStart)) to \(AlertPolicy.hourTitle(quietEnd)) every day. \(active ? "Quiet hours are active now." : "Quiet hours are not active now.")"
    }

    private var quietHoursActive: Bool { quietOn && AlertGate.isQuiet() }

    private func toggleRow(_ title: String, _ detail: String, isOn: Binding<Bool>, tint: Color = Theme.mint) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Text(detail)
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(tint)
                .accessibilityLabel(title)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 11)
    }

    private func hourRow(_ title: String, value: Binding<Int>) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
            Spacer(minLength: 6)
            Menu {
                ForEach(AlertPolicy.hourChoices, id: \.self) { h in
                    Button(AlertPolicy.hourTitle(h)) { value.wrappedValue = h }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(AlertPolicy.hourTitle(value.wrappedValue))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundColor(Theme.mint)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(Theme.textTertiary)
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Theme.mint.opacity(0.12), in: Capsule())
                .overlay(Capsule().stroke(Theme.mint.opacity(0.26), lineWidth: 1))
            }
            .accessibilityLabel("\(title): \(AlertPolicy.hourTitle(value.wrappedValue))")
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 6)
    }

    // MARK: Known devices

    private var knownPanel: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "checkmark.seal.fill", tint: Theme.sky, title: "Known devices", trailing: known.entries.isEmpty ? nil : "\(known.entries.count)")
            Panel {
                if known.entries.isEmpty {
                    Text("No known devices yet. Open a flagged device on Radar or Signals and turn on \"Known device\". Known devices keep their KNOWN tag and stay in the scan file, but raise no alert, add nothing to the area list and stay out of the flagged counts.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(Metrics.rowPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(known.entries.enumerated()), id: \.element.id) { item in
                        if item.offset > 0 { RowDivider() }
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.element.label)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(knownLine(item.element))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(Theme.textSecondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 6)
                            SmallButton(title: "Remove", systemImage: "trash", tint: Theme.coral) {
                                known.remove(id: item.element.id)
                            }
                            .accessibilityLabel("Remove \(item.element.label) from known devices")
                        }
                        .padding(.horizontal, Metrics.rowPadding)
                        .padding(.vertical, 7)
                    }
                }
            }
            NoteText("Matching uses the app device address or the advert shape (type, manufacturer, services, name), because iOS rotates the Bluetooth address. A shape can be shared by other devices of the same model.")
        }
    }

    private func knownLine(_ k: KnownDevice) -> String {
        var parts: [String] = []
        if !k.deviceKey.isEmpty { parts.append("address \(k.deviceKey)") }
        if !k.fingerprint.isEmpty { parts.append("shape \(k.fingerprint)") }
        parts.append("added \(DetectionLogStore.zonedTime(k.added))")
        return parts.joined(separator: " · ")
    }

    // MARK: Feedback stats

    private var feedbackPanel: some View {
        let lines = feedback.stats.lines
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "hand.thumbsup", tint: Theme.amber, title: "Your alert labels", trailing: lines.isEmpty ? nil : "\(feedback.stats.total)")
            Panel {
                VStack(alignment: .leading, spacing: 5) {
                    if lines.isEmpty {
                        Text("No labels yet. In the Tester > Alert history, label an alert Real, Not real or Unsure. The counts here are your own labels; they are not a model accuracy score.")
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(Array(lines.enumerated()), id: \.offset) { item in
                            Text(item.element)
                                .font(.footnote.monospacedDigit())
                                .foregroundColor(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(Metrics.rowPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Coverage

    private var coveragePanel: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "chart.bar.doc.horizontal", tint: Theme.sky, title: "Coverage this session")
            Panel {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(CoverageReport.lines(coverage.snapshot).enumerated()), id: \.offset) { item in
                        Text(item.element)
                            .font(.footnote.monospacedDigit())
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(Metrics.rowPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Wi-Fi sensor

    private var wifiSensorPanel: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "wifi.router", tint: Theme.sky, title: "Nearby Wi-Fi · laptop sensor")
            Panel {
                VStack(alignment: .leading, spacing: 9) {
                    PanelLabel("Sensor URL")
                    HStack(spacing: 8) {
                        TextField("http://192.168.1.20:8787", text: $sensorText)
                            .font(.subheadline.monospaced())
                            .foregroundColor(.white)
                            .keyboardType(.URL)
                            .autocapitalization(.none)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
                    }
                    HStack(spacing: 10) {
                        SmallButton(title: "Save", systemImage: "checkmark", tint: Theme.mint) {
                            nearby.setURL(sensorText)
                            sensorText = NearbyWifiSensor.normalize(sensorText)
                            sensorMessage = sensorText.isEmpty ? "Sensor URL cleared." : "Saved. Squatcher asks \(sensorText)/networks every 15 s while it is in front."
                            AuditLog.write("Wi-Fi sensor URL saved: \(sensorText.isEmpty ? "none" : sensorText)")
                        }
                        SmallButton(title: "Test now", systemImage: "antenna.radiowaves.left.and.right", tint: Theme.sky) {
                            sensorMessage = "Asking the sensor..."
                            let probe = sensorText
                            NearbyWifiSensor.test(probe) { answer in
                                sensorMessage = answer
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    Text(nearby.status + (nearby.lastUpdate.map { " · updated \(Freshness.ageText(since: $0))" } ?? ""))
                        .font(.footnote.monospacedDigit())
                        .foregroundColor(nearby.rows.isEmpty ? Theme.textSecondary : Theme.mint)
                        .fixedSize(horizontal: false, vertical: true)
                    if !sensorMessage.isEmpty {
                        Text(sensorMessage)
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(Metrics.rowPadding)
            }
            NoteText("iPhone gives apps no way to list nearby Wi-Fi networks (Apple TN3111). The honest workaround: run sim/ios/tools/wifi_sensor.py on a laptop joined to the same Wi-Fi. The laptop scans with its own adapter and Squatcher on the iPhone reads the list from it. The phone's own radio is not scanning Wi-Fi; the laptop's is. On-phone scanning needs the paid Apple Developer Program and Apple's approval for the NEHotspotHelper entitlement, which this build does not have. Full steps: docs/V20-FIELD-KIT.md in the repository.")
        }
    }

    // MARK: Data tools

    private var toolsPanel: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "wrench.and.screwdriver", tint: Theme.mint, title: "Data tools")
            Panel {
                NavigationLink {
                    HistoryExplorerView(store: store)
                } label: {
                    toolRow(icon: "clock.arrow.circlepath", tint: Theme.sky, title: "History explorer", detail: "Day chart, today vs yesterday, export CSV, delete a day")
                }
                .buttonStyle(RowButtonStyle())
                RowDivider()
                NavigationLink {
                    ProfilesView(store: store)
                } label: {
                    toolRow(icon: "person.2.crop.square.stack", tint: Theme.sky, title: "Profiles", detail: "Searchable list of stored devices and hosts")
                }
                .buttonStyle(RowButtonStyle())
                RowDivider()
                Button {
                    showMap = true
                } label: {
                    toolRow(icon: "map", tint: Theme.sky, title: "Map & places", detail: "Pins from area sightings, sirens and named places; \(places.places.count) saved")
                }
                .buttonStyle(RowButtonStyle())
                RowDivider()
                NavigationLink {
                    TrackerCheckView(store: store, known: known)
                } label: {
                    toolRow(icon: "figure.walk", tint: Theme.mint, title: "Tracker check", detail: "One advert shape in separate places, last 30 days")
                }
                .buttonStyle(RowButtonStyle())
                RowDivider()
                NavigationLink {
                    AuditLogView()
                } label: {
                    toolRow(icon: "list.bullet.rectangle.portrait", tint: Theme.textSecondary, title: "Audit log", detail: "Every clear, delete, backup and setting change")
                }
                .buttonStyle(RowButtonStyle())
                RowDivider()
                NavigationLink {
                    ScanShareView()
                } label: {
                    toolRow(icon: "square.and.arrow.up.on.square", tint: Theme.amber, title: "Share files", detail: "Pick several scan files and reports to share together")
                }
                .buttonStyle(RowButtonStyle())
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        SmallButton(title: "Backup now", systemImage: "archivebox.fill", tint: Theme.mint) {
                            backupMessage = "Building the backup ZIP..."
                            backupURL = nil
                            BackupWriter.make(store: store) { url in
                                backupURL = url
                                backupMessage = url == nil ? "Could not build the backup." : "Backup saved in SquachWatch-Logs/Reports."
                                AuditLog.write(url == nil ? "Backup failed" : "Backup written: \(url?.lastPathComponent ?? "")")
                            }
                        }
                        if let url = backupURL {
                            ShareLink(item: url) {
                                Label("Share backup", systemImage: "square.and.arrow.up")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundColor(Theme.mint)
                                    .padding(.horizontal, 13)
                                    .frame(height: 36)
                                    .background(Theme.mint.opacity(0.14), in: Capsule())
                                    .overlay(Capsule().stroke(Theme.mint.opacity(0.28), lineWidth: 1))
                                    .padding(.vertical, 4)
                            }
                            .accessibilityLabel("Share the backup ZIP")
                        }
                        Spacer(minLength: 4)
                    }
                    if !backupMessage.isEmpty {
                        Text(backupMessage)
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("One ZIP with the CSV logs, scans, reports, siren clips, area list, the history database and the Field Kit files. Nothing is uploaded; share it where you choose.")
                        .font(.footnote)
                        .foregroundColor(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 10)
            }
        }
    }

    private func toolRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundColor(Theme.textTertiary)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    // MARK: Reminder

    private var reminderPanel: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "calendar.badge.clock", tint: Theme.amber, title: "Re-sign reminder")
            Panel {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Remind me before the build expires")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Text(resignText)
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Toggle("", isOn: Binding(get: { resignOn }, set: { setResign($0) }))
                        .labelsHidden()
                        .tint(Theme.mint)
                        .accessibilityLabel("Re-sign reminder")
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 11)
                RowDivider()
                Text("One local notification 24 hours before the free Apple ID build stops working (install date + 7 days). It only fires while the app is installed. Allow notifications when iPhone asks. A notification may arrive only if the phone is on and has not already expired the build.")
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Metrics.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func setResign(_ on: Bool) {
        if on {
            ResignReminder.enable { granted in
                resignOn = granted
                resignText = granted
                    ? ResignReminder.statusText()
                    : "Notifications are not allowed. Allow them in iPhone Settings > Notifications > Squatcher."
                AuditLog.write("Re-sign reminder \(granted ? "on" : "not allowed")")
            }
        } else {
            ResignReminder.disable()
            resignOn = false
            resignText = ResignReminder.statusText()
            AuditLog.write("Re-sign reminder off")
        }
    }

    // MARK: Start tab

    private var startPanel: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "rectangle.stack", tint: Theme.sky, title: "Start tab")
            Panel {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(SettingsHubView.startChoices.enumerated()), id: \.offset) { item in
                            SelectChip(title: item.element.title, selected: startTabRaw == item.element.raw) {
                                startTabRaw = item.element.raw
                                AuditLog.write("Setting: start tab \(item.element.title)")
                            }
                            .accessibilityAddTraits(startTabRaw == item.element.raw ? [.isSelected] : [])
                        }
                    }
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 8)
                }
                RowDivider()
                Text("Squatcher opens on this tab. \"Last used\" opens on the tab you were on when the app closed.")
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Metrics.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Intro

    private var introPanel: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: "questionmark.circle", tint: Theme.sky, title: "Intro")
            Panel {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("What Squatcher does and does not do")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Text("The three-page intro shows again. It covers Bluetooth limits, the Wi-Fi block and the laptop sensor.")
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    SmallButton(title: "Show intro", systemImage: "play.fill", tint: Theme.sky) {
                        showIntro = true
                    }
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 11)
            }
        }
    }
}

// MARK: - Onboarding

// Shown once on first launch after the update (onboardedV20), or from
// Settings > Intro. Three pages: what Field Kit adds, the Wi-Fi block and the
// laptop sensor, and how to handle the stored data.
struct OnboardingView: View {
    let onDone: () -> Void
    @State private var page = 0
    private let pageCount = 3

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 0) {
                HStack {
                    Text("SQUATCHER · FIELD KIT")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.0)
                        .foregroundColor(Theme.mint)
                    Spacer()
                    if page < pageCount - 1 {
                        Button("Skip") { onDone() }
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(Theme.textSecondary)
                            .frame(minHeight: 44)
                            .accessibilityLabel("Skip the intro")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)

                TabView(selection: $page) {
                    introPage(
                        symbol: "shippingbox.fill",
                        tint: Theme.mint,
                        title: "Field Kit",
                        lines: [
                            "Known devices: mark your own gear once. It keeps its KNOWN tag, but raises no alert, adds nothing to the area list and stays out of the flagged counts.",
                            "Quiet hours and a repeat window: no sound, vibration or banners inside the window. Alerts still go into the history list.",
                            "Drive mode: one big screen for the car. It turns on spoken alerts, Surveillance types only and Dim screen, and restores your choices when you end it.",
                            "Your alert labels: mark alerts Real, Not real or Unsure. The only accuracy numbers are your own counts.",
                        ]
                    )
                    .tag(0)

                    introPage(
                        symbol: "wifi.exclamationmark",
                        tint: Theme.sky,
                        title: "Wi-Fi: the iPhone block",
                        lines: [
                            "iPhone gives apps no way to list nearby Wi-Fi networks. Apple's rule (TN3111) is clear: an app may scan only the network the phone is joined to.",
                            "The honest workaround: run tools/wifi_sensor.py on a laptop joined to the same Wi-Fi. The laptop scans with its own adapter and answers with a network list. Squatcher on the iPhone asks it every 15 s while in front.",
                            "Set the sensor URL in Settings > Nearby Wi-Fi. The phone's radio still does not scan Wi-Fi; the laptop's does. The phone must reach the laptop on the same network.",
                            "On-phone scanning needs the paid Apple Developer Program and Apple's approval for the NEHotspotHelper entitlement. This build does not have it.",
                        ]
                    )
                    .tag(1)

                    introPage(
                        symbol: "externaldrive.fill.badge.checkmark",
                        tint: Theme.amber,
                        title: "Your data stays here",
                        lines: [
                            "History explorer: a day chart, today vs yesterday, CSV export and deleting one day. Deleting history never touches CSV logs or the area list.",
                            "Backup: one ZIP with logs, scans, reports, siren clips, area list, the history database and the Field Kit files, made on the phone for you to share.",
                            "Audit log: every clear, delete, backup and setting change leaves a line.",
                            "Re-sign reminder: one local notification 24 hours before the free Apple ID build expires.",
                            "iPhone stops Bluetooth, Wi-Fi and microphone capture while Squatcher is in the background. Nothing is uploaded.",
                        ]
                    )
                    .tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                HStack(spacing: 8) {
                    ForEach(0..<pageCount, id: \.self) { index in
                        Circle()
                            .fill(index == page ? Theme.mint : Color.white.opacity(0.22))
                            .frame(width: 7, height: 7)
                    }
                    Spacer(minLength: 6)
                    if page < pageCount - 1 {
                        Button {
                            page += 1
                        } label: {
                            Label("Next", systemImage: "arrow.right")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(Theme.onAccent)
                                .padding(.horizontal, 22)
                                .frame(height: 46)
                                .background(Theme.mint, in: Capsule())
                        }
                        .buttonStyle(PressButtonStyle())
                        .accessibilityLabel("Next page")
                    } else {
                        Button {
                            onDone()
                        } label: {
                            Label("Get started", systemImage: "checkmark")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(Theme.onAccent)
                                .padding(.horizontal, 22)
                                .frame(height: 46)
                                .background(Theme.mint, in: Capsule())
                        }
                        .buttonStyle(PressButtonStyle())
                        .accessibilityLabel("Finish the intro")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func introPage(symbol: String, tint: Color, title: String, lines: [String]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(tint)
                    .frame(width: 58, height: 58)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(tint.opacity(0.26), lineWidth: 1))
                Text(title)
                    .font(.system(size: 30, weight: .bold))
                    .tracking(-0.5)
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Panel {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { item in
                            if item.offset > 0 { RowDivider() }
                            Text(item.element)
                                .font(.footnote)
                                .foregroundColor(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, item.offset == 0 ? 0 : 0)
                        }
                    }
                    .padding(Metrics.rowPadding)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)
            .frame(maxWidth: 532)
            .frame(maxWidth: .infinity)
        }
    }
}
