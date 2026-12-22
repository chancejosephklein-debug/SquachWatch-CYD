import SwiftUI
import UIKit

// Squatcher: a four-tab shell around the SquatchWatch-CYD firmware engine.
//   Watch   - live firmware display, full screen and an instrument readout
//   Log     - detections from the firmware CSV log, newest first
//   Tester  - demo triggers that fake detections without a nearby device
//   Signals - Bluetooth LE, Location and the iPhone Wi-Fi limit
// The engine, BLE scanner, location manager and log reader live here, above
// the tabs, so they keep running while the user moves between tabs.
enum AppTab: Hashable {
    case watch
    case log
    case tester
    case signals
}

private struct CatalogGroup: Identifiable {
    let type: String
    let items: [DemoProfile]
    var id: String { type }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var engine: EngineController
    @StateObject private var ble: BleManager
    @StateObject private var location: LocationManager
    @StateObject private var log: DetectionLogStore
    // Demo profiles in catalog order, one group per detection type, for the
    // Tester submenus.
    private let catalogGroups: [CatalogGroup]

    @AppStorage("demoProfile") private var selectedProfile: Int = -1
    @AppStorage("demoRssi") private var rssiText: String = "-50"
    @State private var selectedTab: AppTab = .watch
    @State private var isFullScreen = false
    @FocusState private var rssiFocused: Bool

    init() {
        let engine = EngineController()
        let ble = BleManager()
        ble.onAdvertisement = { addr, rssi, advType, payload in
            engine.feedBle(addr: addr, rssi: rssi, advType: advType, payload: payload)
        }
        let location = LocationManager()
        location.onLocation = { lat, lon, acc, epoch in
            engine.setLocation(lat: lat, lon: lon, accuracy: acc, epoch: epoch)
        }
        _engine = StateObject(wrappedValue: engine)
        _ble = StateObject(wrappedValue: ble)
        _location = StateObject(wrappedValue: location)
        _log = StateObject(wrappedValue: DetectionLogStore())
        var order: [String] = []
        var byType: [String: [DemoProfile]] = [:]
        for profile in engine.catalog {
            if byType[profile.type] == nil {
                order.append(profile.type)
                byType[profile.type] = []
            }
            byType[profile.type]?.append(profile)
        }
        catalogGroups = order.map { CatalogGroup(type: $0, items: byType[$0] ?? []) }
    }

    var body: some View {
        GeometryReader { safe in
            ZStack {
                Theme.ink.ignoresSafeArea()
                if isFullScreen {
                    fullScreen(insets: safe.safeAreaInsets)
                } else {
                    TabView(selection: $selectedTab) {
                        watchPage(safe: safe)
                            .tabItem { Label("Watch", systemImage: "binoculars.fill") }
                            .tag(AppTab.watch)
                        logPage
                            .tabItem { Label("Log", systemImage: "list.bullet.rectangle") }
                            .tag(AppTab.log)
                        testerPage
                            .tabItem { Label("Tester", systemImage: "bolt.fill") }
                            .tag(AppTab.tester)
                        signalsPage
                            .tabItem { Label("Signals", systemImage: "antenna.radiowaves.left.and.right") }
                            .tag(AppTab.signals)
                    }
                    .tint(Theme.mint)
                    .overlay(alignment: .top) {
                        if showAlertBanner {
                            alertBanner
                        }
                    }
                    .animation(.easeOut(duration: 0.18), value: showAlertBanner)
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(isFullScreen)
        .persistentSystemOverlays(isFullScreen ? .hidden : .automatic)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            ensureSelectedProfile()
            let active = scenePhase == .active
            ble.handleScenePhase(active: active)
            if active { location.start() } else { location.stop() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            ble.handleScenePhase(active: false)
            location.stop()
        }
        .onChange(of: scenePhase) { phase in
            let active = phase == .active
            ble.handleScenePhase(active: active)
            if active { location.start() } else { location.stop() }
        }
        .onChange(of: selectedTab) { _ in
            rssiFocused = false
        }
    }

    // MARK: Pages

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                content()
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .frame(maxWidth: 532)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.ink.ignoresSafeArea())
    }

    private func watchPage(safe: GeometryProxy) -> some View {
        let width = min(max(1, safe.size.width - 32), 500)
        let canvasMaxHeight = max(170, min(340, safe.size.height * 0.40))
        return page {
            PageHeader(title: "Squatcher") {
                StatusChip(text: displayState, color: stateColor)
                    .accessibilityLabel("Firmware screen: \(displayState)")
            }
            display(width: width, canvasMaxHeight: canvasMaxHeight)
            Panel {
                HStack(spacing: 0) {
                    Readout(value: bleValue, label: "Bluetooth", tint: bleTint)
                    stripDivider
                    Readout(value: ble.poweredOn ? ble.adverts.formatted() : "—", label: "Adverts")
                    stripDivider
                    Readout(value: location.accuracyText, label: "Location")
                }
                .padding(.vertical, 11)
            }
        }
    }

    private var logPage: some View {
        page {
            PageHeader(title: "Log", subtitle: logSubtitle) {
                if let url = log.fileURL {
                    ShareLink(item: url) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(Theme.mint)
                            .frame(width: 40, height: 40)
                            .background(Theme.panel, in: Circle())
                            .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
                    }
                    .accessibilityLabel("Share the log file")
                }
            }
            if log.entries.isEmpty {
                Panel {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("No detections yet")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Text("Rows appear here as soon as the watch or the Tester writes a log.")
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Metrics.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Panel {
                    ForEach(log.entries.indices, id: \.self) { index in
                        if index > 0 { RowDivider() }
                        LogRow(entry: log.entries[index])
                    }
                }
                if log.isTrimmed {
                    Text("Newest \(DetectionLogStore.maxRows) rows shown.")
                        .font(.footnote)
                        .foregroundColor(Theme.textTertiary)
                        .padding(.horizontal, 4)
                }
            }
        }
        .refreshable { log.refresh() }
    }

    private var testerPage: some View {
        page {
            PageHeader(title: "Tester")
            Panel {
                profileRow
                RowDivider()
                rssiRow
                RowDivider()
                triggerButton
            }
            Text("Writes a log row and vibrates like a real alert.")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
        }
    }

    private var signalsPage: some View {
        page {
            PageHeader(title: "Signals")
            Panel {
                bleRow
                RowDivider()
                locationRow
                RowDivider()
                wifiRow
            }
            Text("Engine 1.56.0 · Logs: Files › On My iPhone › Squatcher › SquachWatch-Logs")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Watch page

    private func display(width: CGFloat, canvasMaxHeight: CGFloat) -> some View {
        VStack(spacing: 10) {
            EngineCanvas(
                engine: engine,
                maxWidth: width - 12,
                maxHeight: canvasMaxHeight - 12
            )
            .padding(6)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )

            Button {
                setFullScreen(true)
            } label: {
                Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.mint)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Theme.mint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows only the Squatch display. Tap Exit to come back.")
        }
    }

    private var stripDivider: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: 1, height: 26)
    }

    private enum BleMode {
        case scanning
        case paused
        case off
        case unavailable
    }

    private var bleMode: BleMode {
        if ble.poweredOn { return ble.scanning ? .scanning : .paused }
        return ble.needsSettings ? .off : .unavailable
    }

    private var bleValue: String {
        switch bleMode {
        case .scanning: return "Scanning"
        case .paused: return "Paused"
        case .off: return "Off"
        case .unavailable: return "—"
        }
    }

    // MARK: Alert banner

    // Only the real alert screens count. The Settings > MY ALERTS list has
    // "ALERTS" in its name but is not an alert.
    private var alertOpen: Bool {
        let state = engine.stateText.uppercased()
        return state == "ALERT" || state == "WATCH_ALERT"
    }

    private var showAlertBanner: Bool {
        alertOpen && selectedTab != .watch
    }

    private var alertBanner: some View {
        Button {
            selectedTab = .watch
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.bold))
                Text("Alert open — tap to view")
                    .font(.footnote.weight(.bold))
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
            }
            .foregroundColor(Color(red: 0.11, green: 0.05, blue: 0.07))
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Theme.coral, in: Capsule())
            .padding(.horizontal, 16)
            .padding(.top, 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Alert open. Tap to view the display.")
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: Signal rows

    private var bleTint: Color {
        switch bleMode {
        case .scanning: return Theme.mint
        case .paused: return Theme.amber
        case .off: return Theme.coral
        case .unavailable: return Theme.textTertiary
        }
    }

    private var bleRow: some View {
        DotRow(
            color: bleTint,
            title: "Bluetooth LE",
            subtitle: bleSubtitle,
            digits: ble.poweredOn
        ) {
            switch bleMode {
            case .scanning, .paused:
                SmallButton(
                    title: ble.scanning ? "Pause" : "Resume",
                    systemImage: ble.scanning ? "pause.fill" : "play.fill",
                    tint: ble.scanning ? Theme.mint : Theme.amber
                ) {
                    ble.toggleScan()
                }
                .accessibilityLabel(ble.scanning ? "Pause Bluetooth scanning" : "Resume Bluetooth scanning")
            case .off:
                settingsButton(label: "Open iPhone settings for Bluetooth")
            case .unavailable:
                EmptyView()
            }
        }
    }

    private var bleSubtitle: String {
        guard ble.poweredOn else { return ble.stateText }
        let count = ble.adverts.formatted()
        return ble.scanning ? "Scanning · \(count) adverts" : "Paused · \(count) adverts"
    }

    private var locationRow: some View {
        DotRow(
            color: location.needsSettings ? Theme.coral : (location.fixAvailable ? Theme.mint : Theme.textTertiary),
            title: "Location",
            subtitle: location.statusText,
            digits: location.fixAvailable
        ) {
            if location.needsSettings {
                settingsButton(label: "Open iPhone settings for Location")
            }
        }
    }

    private var wifiRow: some View {
        DotRow(
            color: Theme.textTertiary,
            title: "Wi-Fi",
            subtitle: "iPhone blocks app Wi-Fi scans. Use the PC or CYD build.",
            titleColor: .white.opacity(0.75)
        )
    }

    private func settingsButton(label: String) -> some View {
        SmallButton(title: "Open", systemImage: "gearshape.fill", tint: Theme.sky) {
            openSettings()
        }
        .accessibilityLabel(label)
    }

    // MARK: Tester rows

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
            .padding(.vertical, 14)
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
                .frame(width: 72, height: 40)
                .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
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
                .foregroundColor(Color(red: 0.10, green: 0.07, blue: 0.02))
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Theme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(engine.catalog.isEmpty)
        .opacity(engine.catalog.isEmpty ? 0.4 : 1)
        .padding(12)
        .accessibilityHint("Sends a fake detection and shows the alert on the Watch tab")
    }

    // MARK: Full screen

    // Full screen shows only the firmware display. The canvas fills the whole
    // screen, and a compact Exit button stays in the top corner at all times.
    private func fullScreen(insets: EdgeInsets) -> some View {
        GeometryReader { full in
            ZStack {
                Color.black
                EngineCanvas(
                    engine: engine,
                    maxWidth: full.size.width,
                    maxHeight: full.size.height,
                    fullBleed: true
                )
                .frame(width: full.size.width, height: full.size.height)
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
            Button {
                setFullScreen(false)
            } label: {
                Label("Exit", systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Exit full screen")
            .padding(.top, insets.top + 6)
            .padding(.trailing, insets.trailing + 12)
        }
    }

    // MARK: Actions and state

    private var displayState: String {
        engine.stateText.replacingOccurrences(of: "_", with: " ")
    }

    private var stateColor: Color {
        if alertOpen { return Theme.coral }
        let state = engine.stateText.uppercased()
        if state == "CLEAR" || state == "HUNT" || state == "SENSING" { return Theme.mint }
        return Color.white.opacity(0.7)
    }

    private var logSubtitle: String? {
        guard log.fileURL != nil else { return nil }
        let trimmed = log.isTrimmed
        let count = trimmed ? "\(log.entries.count)+" : "\(log.entries.count)"
        let noun = log.entries.count == 1 && !trimmed ? "detection" : "detections"
        return "\(count) \(noun) · \(log.dayTitle)"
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

    private func setFullScreen(_ on: Bool) {
        rssiFocused = false
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        isFullScreen = on
    }

    private func triggerDemo() {
        rssiFocused = false
        let typed = Int(rssiText.trimmingCharacters(in: .whitespaces)) ?? -50
        let rssi = max(-100, min(0, typed))
        engine.trigger(profile: selectedProfile, rssi: rssi)
        selectedTab = .watch
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
