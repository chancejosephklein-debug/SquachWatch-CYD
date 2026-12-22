import SwiftUI
import UIKit
import Combine

private enum Palette {
    static let background = Color(red: 0.03, green: 0.015, blue: 0.055)
    static let card = Color(red: 0.075, green: 0.03, blue: 0.11)
    static let field = Color.white.opacity(0.06)
    static let stroke = Color(red: 0.7, green: 0, blue: 1).opacity(0.28)
    static let cyan = Color(red: 0, green: 1, blue: 0.96)
    static let orange = Color(red: 1, green: 0.62, blue: 0.16)
    static let pink = Color(red: 1, green: 0.29, blue: 0.78)
}

private struct CardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Palette.card)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Palette.stroke, lineWidth: 1)
            )
    }
}

private extension View {
    func cardStyle() -> some View {
        modifier(CardStyle())
    }

    @ViewBuilder
    func shadowIf(_ enabled: Bool, color: Color, radius: CGFloat) -> some View {
        if enabled {
            shadow(color: color, radius: radius)
        } else {
            self
        }
    }
}

private struct Pill: View {
    let text: String
    var color: Color = Palette.cyan
    var dot: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            if dot {
                Circle().fill(color).frame(width: 7, height: 7)
            }
            Text(text)
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(color.opacity(0.14))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Palette.stroke, lineWidth: 1))
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var engine: EngineController
    @StateObject private var ble: BleManager
    @StateObject private var location: LocationManager

    @State private var selectedProfile: Int = 0
    @State private var rssiText: String = "-50"
    @State private var isFullScreen = false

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
        let initial = engine.catalog.first(where: { $0.label == "Apple AirTag" }) ?? engine.catalog.first
        _selectedProfile = State(initialValue: initial?.id ?? 0)
    }

    var body: some View {
        GeometryReader { safe in
            ZStack {
                Palette.background.ignoresSafeArea()
                if isFullScreen {
                    fullScreenContent(insets: safe.safeAreaInsets)
                } else {
                    normalContent(size: safe.size)
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(isFullScreen)
        .persistentSystemOverlays(isFullScreen ? .hidden : .automatic)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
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

    private func normalContent(size: CGSize) -> some View {
        let contentWidth = min(max(1, size.width - 28), 532)
        let canvasHeight = max(180, min(360, size.height * 0.42))
        return ScrollView {
            VStack(spacing: 12) {
                header
                EngineCanvas(
                    engine: engine,
                    maxWidth: contentWidth,
                    maxHeight: canvasHeight
                )
                radioCard
                locationCard
                demoCard
                notes
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 18)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // Full screen shows only the firmware display. The canvas fills the whole
    // screen, and a small Exit button stays in the top corner at all times.
    private func fullScreenContent(insets: EdgeInsets) -> some View {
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
                isFullScreen = false
            } label: {
                Label("Exit", systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(Palette.cyan)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(Palette.background.opacity(0.78))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Palette.stroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Exit full screen")
            .padding(.top, insets.top + 6)
            .padding(.trailing, insets.trailing + 10)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "binoculars.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(Palette.cyan)
                Text("SQUATCHWATCH")
                    .font(.system(size: 19, weight: .heavy, design: .monospaced))
                    .foregroundColor(Palette.cyan)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Spacer(minLength: 4)
            Pill(text: engine.stateText, color: stateColor, dot: true)
                .accessibilityLabel("Firmware state: \(engine.stateText)")
            Button {
                isFullScreen = true
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(Palette.cyan)
                    .frame(width: 44, height: 44)
                    .background(Palette.field)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Palette.stroke, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Full screen")
        }
    }

    private var stateColor: Color {
        let state = engine.stateText.uppercased()
        if state.contains("ALERT") { return Palette.pink }
        if state.contains("CLEAR") || state.contains("HUNT") { return Color.green }
        return Palette.cyan
    }

    private var radioCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Circle()
                    .fill(ble.poweredOn ? Color.green : Color.red)
                    .frame(width: 9, height: 9)
                Text("BLUETOOTH LE")
                    .font(.system(size: 12, weight: .heavy, design: .monospaced))
                    .foregroundColor(Palette.cyan)
                Spacer()
                Pill(
                    text: ble.scanning ? "SCANNING" : "PAUSED",
                    color: ble.scanning ? .green : .secondary
                )
            }
            Text(ble.stateText)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
            HStack(alignment: .center, spacing: 8) {
                Text("\(ble.adverts.formatted()) advertisement(s)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Button {
                    ble.toggleScan()
                } label: {
                    Label(ble.scanning ? "Pause" : "Resume",
                          systemImage: ble.scanning ? "pause.fill" : "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .tint(Palette.cyan)
                .controlSize(.small)
                .disabled(!ble.poweredOn)
            }
        }
        .cardStyle()
    }

    private var locationCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "location.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Palette.cyan)
                Text("LOCATION (IPHONE GPS)")
                    .font(.system(size: 12, weight: .heavy, design: .monospaced))
                    .foregroundColor(Palette.cyan)
            }
            Text(location.statusText)
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            Text("When allowed, coordinates go into CSV logs and alert cards through the firmware's phone-position path.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardStyle()
    }

    private var selectedProfileTitle: String {
        guard let profile = engine.catalog.first(where: { $0.id == selectedProfile }) else {
            return "No profile"
        }
        return "\(profile.type) · \(profile.label)"
    }

    private var demoCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("DEMO TRIGGER (SYNTHETIC)")
                .font(.system(size: 12, weight: .heavy, design: .monospaced))
                .foregroundColor(Palette.orange)

            VStack(alignment: .leading, spacing: 5) {
                Text("PROFILE")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.secondary)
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
                    HStack(spacing: 8) {
                        Text(selectedProfileTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Palette.field)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                }
                .disabled(engine.catalog.isEmpty)
            }

            HStack(spacing: 10) {
                Text("RSSI")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.secondary)
                TextField("RSSI", text: $rssiText)
                    .keyboardType(.numbersAndPunctuation)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center)
                    .frame(width: 62)
                    .submitLabel(.done)
                Spacer(minLength: 6)
                Button {
                    engine.trigger(profile: selectedProfile, rssi: Int(rssiText) ?? -50)
                } label: {
                    Label("Trigger", systemImage: "bolt.fill")
                        .font(.system(size: 13, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.pink)
                .disabled(engine.catalog.isEmpty)
            }

            Text("Use this to test alert screens when no nearby device is present.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardStyle()
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Wi-Fi scanning is not available on iPhone: iOS does not let apps scan nearby Wi-Fi networks. Bluetooth LE, the firmware screens, alerts and CSV logs work here.")
            Text("Logs are in the Files app: On My iPhone > SquachWatch > SquachWatch-Logs.")
        }
        .font(.system(size: 11))
        .foregroundColor(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 2)
        .fixedSize(horizontal: false, vertical: true)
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

    private var cornerRadius: CGFloat { fullBleed ? 0 : 12 }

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
                ProgressView().tint(Palette.cyan)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            if !fullBleed {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Palette.stroke, lineWidth: 1)
            }
        }
        .shadowIf(!fullBleed, color: Palette.stroke.opacity(0.6), radius: 10)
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
