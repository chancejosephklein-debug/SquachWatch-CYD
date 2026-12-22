import SwiftUI
import UIKit

// Squatcher: a tabbed shell around the SquatchWatch-CYD firmware engine.
//   Watch   - the live firmware display, full screen mode and a status glance
//   Tester  - demo triggers that fake detections without a nearby device
//   Signals - radio status: Bluetooth LE, Location and the iPhone Wi-Fi limit
// The engine, BLE scanner and location manager live here, above the tabs, so
// they keep running while the user moves between tabs.
enum AppTab: Hashable {
    case watch
    case tester
    case signals
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var engine: EngineController
    @StateObject private var ble: BleManager
    @StateObject private var location: LocationManager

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
                        testerPage
                            .tabItem { Label("Tester", systemImage: "bolt.fill") }
                            .tag(AppTab.tester)
                        signalsPage
                            .tabItem { Label("Signals", systemImage: "antenna.radiowaves.left.and.right") }
                            .tag(AppTab.signals)
                    }
                    .tint(Theme.mint)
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
            VStack(alignment: .leading, spacing: 18) {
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
            VStack(spacing: 4) {
                Text(bleGlance)
                Text(location.statusText)
                    .monospacedDigit()
            }
            .font(.footnote)
            .foregroundColor(Theme.textSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            Text("Tap the display to use SquatchWatch.")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .frame(maxWidth: .infinity)
        }
    }

    private var testerPage: some View {
        page {
            PageHeader(title: "Tester", subtitle: "Send fake detections to test alert screens.")
            Panel {
                profileRow
                RowDivider()
                rssiRow
                RowDivider()
                triggerButton
            }
            Text("A demo alert writes a CSV row and vibrates like a real alert. Pick a profile, set the RSSI, then tap Trigger Demo Alert.")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var signalsPage: some View {
        page {
            PageHeader(title: "Signals", subtitle: "What this iPhone can hear right now.")
            Panel {
                bleRow
                RowDivider()
                locationRow
                RowDivider()
                wifiRow
            }
            Text("Squatcher runs the SquatchWatch-CYD 1.56.0 engine. CSV logs are in the Files app under On My iPhone › Squatcher › SquatchWatch-Logs.")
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
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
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

    private var bleGlance: String {
        guard ble.poweredOn else { return ble.stateText }
        let count = ble.adverts.formatted()
        return ble.scanning ? "Bluetooth LE scanning · \(count) adverts" : "Bluetooth LE paused · \(count) adverts"
    }

    // MARK: Signal rows

    private var bleTint: Color {
        if ble.poweredOn { return Theme.mint }
        return ble.needsSettings ? Theme.coral : Theme.textTertiary
    }

    private var bleRow: some View {
        StatusRow(
            icon: "dot.radiowaves.left.and.right",
            tint: bleTint,
            title: "Bluetooth LE",
            subtitle: bleSubtitle,
            digits: ble.poweredOn
        ) {
            if ble.poweredOn {
                SmallButton(
                    title: ble.scanning ? "Pause" : "Resume",
                    systemImage: ble.scanning ? "pause.fill" : "play.fill",
                    tint: ble.scanning ? Theme.mint : Theme.amber
                ) {
                    ble.toggleScan()
                }
                .accessibilityLabel(ble.scanning ? "Pause Bluetooth scanning" : "Resume Bluetooth scanning")
            } else if ble.needsSettings {
                settingsButton(label: "Open iPhone settings for Bluetooth")
            }
        }
    }

    private var bleSubtitle: String {
        guard ble.poweredOn else { return ble.stateText }
        let count = ble.adverts.formatted()
        return ble.scanning ? "Scanning · \(count) adverts" : "Paused · \(count) adverts"
    }

    private var locationRow: some View {
        StatusRow(
            icon: "location.fill",
            tint: location.needsSettings ? Theme.coral : Theme.mint,
            title: "Location",
            subtitle: location.statusText,
            digits: true
        ) {
            if location.needsSettings {
                settingsButton(label: "Open iPhone settings for Location")
            }
        }
    }

    private var wifiRow: some View {
        StatusRow(
            icon: "wifi.slash",
            tint: Theme.textTertiary,
            title: "Wi-Fi",
            subtitle: "iPhone does not let apps scan nearby Wi-Fi networks. The WIFI screen inside the display needs the PC or CYD build.",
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
            ForEach(engine.catalog) { profile in
                Button {
                    selectedProfile = profile.id
                } label: {
                    if profile.id == selectedProfile {
                        Label("\(profile.type) · \(profile.label)", systemImage: "checkmark")
                    } else {
                        Text("\(profile.type) · \(profile.label)")
                    }
                }
            }
        } label: {
            HStack(spacing: 12) {
                IconTile(systemName: "waveform", tint: Theme.amber)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Profile")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                    Text(selectedProfileTitle)
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.textTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .disabled(engine.catalog.isEmpty)
        .accessibilityLabel("Demo profile: \(selectedProfileTitle)")
    }

    private var rssiRow: some View {
        HStack(alignment: .center, spacing: 12) {
            IconTile(systemName: "antenna.radiowaves.left.and.right", tint: Theme.amber)
            VStack(alignment: .leading, spacing: 3) {
                Text("Signal strength")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Text("RSSI in dBm, from -100 to 0")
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
        .padding(.horizontal, 14)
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
        .accessibilityHint("Sends a fake detection to test alert screens")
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
        let state = engine.stateText.uppercased()
        if state.contains("ALERT") { return Theme.coral }
        if state.contains("CLEAR") || state.contains("HUNT") || state.contains("SENSING") { return Theme.mint }
        return Color.white.opacity(0.7)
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
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
