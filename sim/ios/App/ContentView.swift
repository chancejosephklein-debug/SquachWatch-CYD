import SwiftUI
import UIKit

// Squatcher: a five-tab shell around the SquatchWatch-CYD firmware engine,
// ordered from live display to records to the character:
//   Watch   - live firmware display, full screen and the field status board
//   Radar   - siren listener, flagged Bluetooth scope, field controls and a
//             pre-drive check (Diagnostics / the Tester opens from here)
//   Signals - nearby Bluetooth devices, the area list of flagged devices and
//             the Wi-Fi scan of the joined network
//   Log     - detections, scan logs, the reporting center and storage
//   Look    - the character, his outfit and the holiday overlay
// The stores live in AppModel above the tabs, so they keep running while the
// user moves between tabs. Each tab is its own view and watches only the
// stores it shows, so a busy scanner redraws its own tab, not all five.
enum AppTab: String, Hashable {
    case watch
    case log
    case radar
    case look
    case signals

    var title: String {
        switch self {
        case .watch: return "Watch"
        case .log: return "Log"
        case .radar: return "Radar"
        case .look: return "Look"
        case .signals: return "Signals"
        }
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    // AppModel publishes nothing; it only keeps the stores alive and wired.
    @StateObject private var model = AppModel()
    @State private var selectedTab: AppTab = .watch
    @State private var isFullScreen = false
    @State private var showTester = false
    @State private var showSettings = false
    @State private var showDrive = false
    @State private var showOnboarding = false
    @AppStorage(FieldKeys.dim) private var dimScreen = false
    @AppStorage(FieldKitKeys.onboarded) private var onboarded = false
    @AppStorage(FieldKitKeys.startTab) private var startTabRaw = ""
    @AppStorage(FieldKitKeys.lastTab) private var lastTabRaw = ""
    var body: some View {
        GeometryReader { safe in
            ZStack {
                AppBackground()
                if isFullScreen {
                    fullScreen(insets: safe.safeAreaInsets)
                } else {
                    TabView(selection: $selectedTab) {
                        WatchTab(model: model, screen: safe.size, active: selectedTab == .watch) {
                            setFullScreen(true)
                        }
                        .tabItem { Label("Watch", systemImage: "binoculars.fill") }
                        .tag(AppTab.watch)
                        RadarTab(model: model) { showTester = true }
                            .tabItem { Label("Radar", systemImage: "scope") }
                            .tag(AppTab.radar)
                        SignalsTab(model: model)
                            .tabItem { Label("Signals", systemImage: "antenna.radiowaves.left.and.right") }
                            .tag(AppTab.signals)
                        LogTab(model: model)
                            .tabItem { Label("Log", systemImage: "list.bullet.rectangle") }
                            .tag(AppTab.log)
                        LookTab(engine: model.engine, screen: safe.size, active: selectedTab == .look)
                            .tabItem { Label("Look", systemImage: "pawprint.fill") }
                            .tag(AppTab.look)
                    }
                    .tint(Theme.mint)
                    .overlay(alignment: .top) {
                        FieldBannerOverlay(alert: model.alert, engine: model.engine, selectedTab: $selectedTab)
                    }
                    .sheet(isPresented: $showTester) {
                        TesterTab(model: model, onTriggered: {
                            showTester = false
                            selectedTab = .watch
                        }, onClose: {
                            showTester = false
                        })
                        .presentationDragIndicator(.visible)
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsHubView(model: model) {
                    showSettings = false
                }
                .presentationDragIndicator(.visible)
            }
            .fullScreenCover(isPresented: $showDrive) {
                DriveModeView(model: model) {
                    showDrive = false
                }
            }
            .fullScreenCover(isPresented: $showOnboarding) {
                OnboardingView {
                    finishOnboarding()
                }
            }
        }
        .statusBarHidden(isFullScreen)
        .persistentSystemOverlays(isFullScreen ? .hidden : .automatic)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            ScreenDim.apply(dimScreen)
            restoreTab()
            if !onboarded { showOnboarding = true }
            let active = scenePhase == .active
            model.start(active: active, background: scenePhase == .background)
            // CoreBluetooth can power on a moment after the first layout; look
            // again once this update has finished.
            DispatchQueue.main.async { model.syncWifiScan() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            ScreenDim.restore()
            model.stop()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                ScreenDim.restore()
            } else if phase == .active {
                ScreenDim.apply(dimScreen)
            }
            model.scenePhaseChanged(phase)
            DispatchQueue.main.async { model.syncWifiScan() }
        }
        .onChange(of: dimScreen) { on in
            ScreenDim.apply(on)
        }
        .onChange(of: selectedTab) { tab in
            lastTabRaw = tab.rawValue
        }
        .onReceive(NotificationCenter.default.publisher(for: .squatcherOpenSettings)) { _ in
            if isFullScreen { isFullScreen = false }
            showSettings = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .squatcherStartDrive)) { _ in
            showSettings = false
            showDrive = true
        }
        // The Wi-Fi scan runs with the Bluetooth scan: a sweep when it starts,
        // then a quick re-check of known hosts every 25 seconds and a full
        // sweep every 100 seconds while it runs and the app is in front.
        .onReceive(model.ble.$scanning) { _ in
            model.syncWifiScan()
        }
    }

    // MARK: Full screen

    // Full screen shows only the firmware display. The canvas fills the whole
    // screen, and a compact Exit button stays in the top corner at all times.
    private func fullScreen(insets: EdgeInsets) -> some View {
        GeometryReader { full in
            ZStack {
                Color.black
                EngineCanvas(
                    engine: model.engine,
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
            .buttonStyle(PressButtonStyle(scale: 0.96))
            .accessibilityLabel("Exit full screen")
            .padding(.top, insets.top + 6)
            .padding(.trailing, insets.trailing + 12)
        }
    }

    private func setFullScreen(_ on: Bool) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        isFullScreen = on
    }

    // v20: open on the chosen start tab, or on the tab that was last used.
    private func restoreTab() {
        let raw = startTabRaw.isEmpty ? lastTabRaw : startTabRaw
        selectedTab = AppTab(rawValue: raw) ?? .watch
    }

    private func finishOnboarding() {
        onboarded = true
        showOnboarding = false
        AuditLog.write("Intro finished")
    }
}

// The banner above the tabs. A firmware alert on another tab wins; else a
// field banner (siren, known spot, tracked device lost) shows until it times
// out. Tapping a firmware alert jumps to the Watch tab.
private struct FieldBannerOverlay: View {
    @ObservedObject var alert: AlertCenter
    @ObservedObject var engine: EngineController
    @Binding var selectedTab: AppTab

    private struct Item {
        let text: String
        let symbol: String
        let tint: Color
        let foreground: Color
        let action: () -> Void
    }

    // Only the real alert screens count. The Settings > MY ALERTS list has
    // "ALERTS" in its name but is not an alert.
    private var alertOpen: Bool {
        let state = engine.stateText.uppercased()
        return state == "ALERT" || state == "WATCH_ALERT"
    }

    private var item: Item? {
        if alertOpen && selectedTab != .watch {
            return Item(
                text: "Alert open — tap to view",
                symbol: "exclamationmark.triangle.fill",
                tint: Theme.coral,
                foreground: Theme.onAlert,
                action: { selectedTab = .watch }
            )
        }
        if let banner = alert.banner, banner.hideOn != selectedTab, banner.until > Date() {
            return Item(
                text: banner.text,
                symbol: banner.symbol,
                tint: banner.tint,
                foreground: Theme.onAccent,
                action: {
                    if let target = banner.target { selectedTab = target }
                    alert.dismissBanner()
                }
            )
        }
        return nil
    }

    var body: some View {
        Group {
            if let item = item {
                Button(action: item.action) {
                    HStack(spacing: 8) {
                        Image(systemName: item.symbol)
                            .font(.footnote.weight(.bold))
                        Text(item.text)
                            .font(.footnote.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundColor(item.foreground)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(item.tint, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.35), radius: 10, x: 0, y: 4)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                }
                .buttonStyle(PressButtonStyle(scale: 0.98))
                .accessibilityLabel(item.text)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: item?.text)
    }
}
