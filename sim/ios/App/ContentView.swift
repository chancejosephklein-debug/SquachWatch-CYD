import SwiftUI
import UIKit
import Combine

// Dark, quiet "ink" shell around the bright firmware display. One brand
// accent (mint), one warm accent (amber) for the demo tools, and coral only
// for alerts and problems.
private enum Theme {
    static let ink = Color(red: 0.035, green: 0.047, blue: 0.05)
    static let panel = Color(red: 0.078, green: 0.098, blue: 0.102)
    static let panelRaised = Color(red: 0.11, green: 0.135, blue: 0.14)
    static let hairline = Color.white.opacity(0.07)
    static let mint = Color(red: 0.33, green: 0.90, blue: 0.72)
    static let amber = Color(red: 1.0, green: 0.70, blue: 0.36)
    static let coral = Color(red: 1.0, green: 0.42, blue: 0.54)
    static let sky = Color(red: 0.45, green: 0.76, blue: 1.0)
    static let textSecondary = Color.white.opacity(0.58)
    static let textTertiary = Color.white.opacity(0.36)
}

private struct IconTile: View {
    let systemName: String
    let tint: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(tint)
            .frame(width: Metrics.iconSize, height: Metrics.iconSize)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct Panel<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
    }
}

private enum Metrics {
    static let rowPadding: CGFloat = 14
    static let iconSize: CGFloat = 30
    static let iconSpacing: CGFloat = 12
    static let dividerInset = rowPadding + iconSize + iconSpacing
}

private struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(height: 1)
            .padding(.leading, Metrics.dividerInset)
    }
}

// One settings-style row: icon tile, title, subtitle and an optional control.
private struct StatusRow<Accessory: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    var titleColor: Color = .white
    var digits: Bool = false
    let accessory: Accessory

    init(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        titleColor: Color = .white,
        digits: Bool = false,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.icon = icon
        self.tint = tint
        self.title = title
        self.subtitle = subtitle
        self.titleColor = titleColor
        self.digits = digits
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .center, spacing: Metrics.iconSpacing) {
            IconTile(systemName: icon, tint: tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(titleColor)
                Text(subtitle)
                    .font(digits ? .footnote.monospacedDigit() : .footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            accessory
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 12)
    }
}

private extension StatusRow where Accessory == EmptyView {
    init(icon: String, tint: Color, title: String, subtitle: String, titleColor: Color = .white, digits: Bool = false) {
        self.init(icon: icon, tint: tint, title: title, subtitle: subtitle, titleColor: titleColor, digits: digits) {
            EmptyView()
        }
    }
}

private struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.footnote.weight(.semibold))
            .kerning(0.6)
            .foregroundColor(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}

private struct StatusChip: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.footnote.weight(.semibold))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(color.opacity(0.12), in: Capsule())
    }
}

private struct SmallButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundColor(tint)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(tint.opacity(0.14), in: Capsule())
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var engine: EngineController
    @StateObject private var ble: BleManager
    @StateObject private var location: LocationManager

    @AppStorage("demoProfile") private var selectedProfile: Int = -1
    @AppStorage("demoRssi") private var rssiText: String = "-50"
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
                    main(safe: safe)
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
    }

    // MARK: Normal view

    private func main(safe: GeometryProxy) -> some View {
        let width = min(max(1, safe.size.width - 32), 500)
        let canvasMaxHeight = max(170, min(340, safe.size.height * 0.40))
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                display(width: width, canvasMaxHeight: canvasMaxHeight)
                signalsSection
                demoSection
                footer
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 24)
            .frame(maxWidth: 532)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "binoculars.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(Theme.mint)
                Text("SquatchWatch")
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            StatusChip(text: displayState, color: stateColor)
                .accessibilityLabel("Firmware screen: \(displayState)")
        }
        .padding(.top, 2)
    }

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
            .accessibilityHint("Shows only the Squatch display. Tap Exit Full Screen to come back.")
        }
    }

    private var signalsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Signals")
            Panel {
                bleRow
                RowDivider()
                locationRow
                RowDivider()
                wifiRow
            }
        }
    }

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
            subtitle: "iPhone does not let apps scan nearby Wi-Fi networks. Wi-Fi scanning works on the PC and CYD builds.",
            titleColor: .white.opacity(0.75)
        )
    }

    private func settingsButton(label: String) -> some View {
        SmallButton(title: "Open", systemImage: "gearshape.fill", tint: Theme.sky) {
            openSettings()
        }
        .accessibilityLabel(label)
    }

    // MARK: Demo trigger

    private var demoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Demo Trigger")
            Panel {
                profileRow
                RowDivider()
                rssiRow
                RowDivider()
                triggerButton
            }
            Text("Sends a fake detection to the app so you can test alert screens without a nearby device.")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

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

    private var footer: some View {
        Text("SquachWatch-CYD 1.56.0 engine · CSV logs are in the Files app under On My iPhone › SquatchWatch › SquachWatch-Logs.")
            .font(.footnote)
            .foregroundColor(Theme.textTertiary)
            .padding(.horizontal, 4)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Full screen

    // Full screen shows only the firmware display. The canvas fills the whole
    // screen, and an Exit Full Screen button stays in the top corner at all
    // times.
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

// Draws firmware frames and turns touches into firmware touches. It listens to
// framePublisher itself, so the parent view and its 99-entry menu do not redraw
// 30 times per second. The canvas fits within maxWidth and maxHeight, so the
// portrait firmware rotation keeps the controls below on screen. A cancelled
// gesture or a move to the background releases the finger so the firmware
// never sees a stuck press.
struct EngineCanvas: View {
    let engine: EngineController
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    var fullBleed: Bool = false

    @Environment(\.scenePhase) private var scenePhase
    @State private var frame: EngineFrame?
    @State private var touchActive = false
    @State private var lastX = -1
    @State private var lastY = -1

    private var nativeSize: (w: Int, h: Int) {
        (max(1, frame?.width ?? 320), max(1, frame?.height ?? 240))
    }

    private var canvasSize: CGSize {
        let n = nativeSize
        let aspect = CGFloat(n.w) / CGFloat(n.h)
        let width = min(maxWidth, maxHeight * aspect)
        return CGSize(width: max(1, width), height: max(1, width / aspect))
    }

    var body: some View {
        let size = canvasSize
        let native = nativeSize
        ZStack {
            Color.black
            if let current = frame {
                Image(uiImage: UIImage(cgImage: current.image))
                    .interpolation(.none)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                ProgressView().tint(Theme.mint)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: fullBleed ? 0 : 10, style: .continuous))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let px = max(0, min(1, value.location.x / max(1, size.width)))
                    let py = max(0, min(1, value.location.y / max(1, size.height)))
                    let sx = min(native.w - 1, Int(px * CGFloat(native.w)))
                    let sy = min(native.h - 1, Int(py * CGFloat(native.h)))
                    if !touchActive {
                        touchActive = true
                        lastX = sx
                        lastY = sy
                        engine.touch(phase: 0, x: sx, y: sy)
                    } else if sx != lastX || sy != lastY {
                        lastX = sx
                        lastY = sy
                        engine.touch(phase: 1, x: sx, y: sy)
                    }
                }
                .onEnded { _ in
                    releaseTouch()
                }
        )
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("SquatchWatch display")
        .accessibilityHint("Touch and drag to use the firmware screens")
        .onAppear { frame = engine.currentFrame }
        .onReceive(engine.framePublisher) { update in
            frame = update
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                releaseTouch()
            }
        }
        .onDisappear { releaseTouch() }
    }

    private func releaseTouch() {
        guard touchActive else { return }
        touchActive = false
        lastX = -1
        lastY = -1
        engine.touch(phase: 2, x: 0, y: 0)
    }
}
