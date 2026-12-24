import SwiftUI
import UIKit

// Squatcher: a five-tab shell around the SquatchWatch-CYD firmware engine.
//   Watch   - live firmware display, full screen and an instrument readout
//   Log     - detections from the firmware CSV log, newest first, and scan logs
//   Look    - the character, his outfit and the holiday overlay
//   Tester  - demo triggers that fake detections without a nearby device
//   Signals - the area list of flagged BLE devices inside a radius around the
//             phone, nearby BLE devices by category, location, the local
//             network, and the live Wi-Fi scan of the joined network
// The stores live in AppModel above the tabs, so they keep running while the
// user moves between tabs. Each tab is its own view and watches only the
// stores it shows, so a busy scanner redraws its own tab, not all five.
enum AppTab: Hashable {
    case watch
    case log
    case look
    case tester
    case signals
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    // AppModel publishes nothing; it only keeps the stores alive and wired.
    @StateObject private var model = AppModel()
    @State private var selectedTab: AppTab = .watch
    @State private var isFullScreen = false

    var body: some View {
        GeometryReader { safe in
            ZStack {
                AppBackground()
                if isFullScreen {
                    fullScreen(insets: safe.safeAreaInsets)
                } else {
                    TabView(selection: $selectedTab) {
                        WatchTab(model: model, screen: safe.size) {
                            setFullScreen(true)
                        }
                        .tabItem { Label("Watch", systemImage: "binoculars.fill") }
                        .tag(AppTab.watch)
                        LogTab()
                            .tabItem { Label("Log", systemImage: "list.bullet.rectangle") }
                            .tag(AppTab.log)
                        LookTab(engine: model.engine, screen: safe.size)
                            .tabItem { Label("Look", systemImage: "pawprint.fill") }
                            .tag(AppTab.look)
                        TesterTab(engine: model.engine) {
                            selectedTab = .watch
                        }
                        .tabItem { Label("Tester", systemImage: "bolt.fill") }
                        .tag(AppTab.tester)
                        SignalsTab(model: model)
                            .tabItem { Label("Signals", systemImage: "antenna.radiowaves.left.and.right") }
                            .tag(AppTab.signals)
                    }
                    .tint(Theme.mint)
                    .overlay(alignment: .top) {
                        AlertBannerOverlay(engine: model.engine, selectedTab: $selectedTab)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(isFullScreen)
        .persistentSystemOverlays(isFullScreen ? .hidden : .automatic)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            let active = scenePhase == .active
            model.start(active: active, background: scenePhase == .background)
            // CoreBluetooth can power on a moment after the first layout; look
            // again once this update has finished.
            DispatchQueue.main.async { model.syncWifiScan() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.stop()
        }
        .onChange(of: scenePhase) { phase in
            model.scenePhaseChanged(phase)
            DispatchQueue.main.async { model.syncWifiScan() }
        }
        // The Wi-Fi scan runs with the Bluetooth scan: a sweep when it starts,
        // then one every 2 minutes while it runs and the app is in front.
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
}

// The red alert banner above the tabs. It watches the firmware screen itself,
// so a screen change never redraws the root view or the other tabs.
private struct AlertBannerOverlay: View {
    @ObservedObject var engine: EngineController
    @Binding var selectedTab: AppTab

    // Only the real alert screens count. The Settings > MY ALERTS list has
    // "ALERTS" in its name but is not an alert.
    private var alertOpen: Bool {
        let state = engine.stateText.uppercased()
        return state == "ALERT" || state == "WATCH_ALERT"
    }

    private var show: Bool {
        alertOpen && selectedTab != .watch
    }

    var body: some View {
        Group {
            if show {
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
                    .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.35), radius: 10, x: 0, y: 4)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                }
                .buttonStyle(PressButtonStyle(scale: 0.98))
                .accessibilityLabel("Alert open. Tap to view the display.")
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: show)
    }
}
