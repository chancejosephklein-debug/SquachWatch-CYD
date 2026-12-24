import SwiftUI

// Watch tab: the live firmware display with a Full Screen button, an
// instrument strip (Bluetooth state, adverts, location accuracy) and the Wi-Fi
// scan of the network this iPhone is joined to. It watches the engine state,
// the BLE scanner and the location manager; the Wi-Fi card watches its own
// scanner.
struct WatchTab: View {
    @ObservedObject private var engine: EngineController
    @ObservedObject private var ble: BleManager
    @ObservedObject private var location: LocationManager
    private let wifi: WifiLanScanner
    private let screen: CGSize
    private let onFullScreen: () -> Void

    init(model: AppModel, screen: CGSize, onFullScreen: @escaping () -> Void) {
        _engine = ObservedObject(wrappedValue: model.engine)
        _ble = ObservedObject(wrappedValue: model.ble)
        _location = ObservedObject(wrappedValue: model.location)
        self.wifi = model.wifiLan
        self.screen = screen
        self.onFullScreen = onFullScreen
    }

    private enum BleMode {
        case scanning
        case paused
        case off
        case unavailable
    }

    var body: some View {
        let width = min(max(1, screen.width - 32), 500)
        let canvasMaxHeight = max(170, min(340, screen.height * 0.40))
        PageScroll {
            header
            display(width: width, canvasMaxHeight: canvasMaxHeight)
            readoutStrip
            // Wi-Fi scan of the network this iPhone is joined to, on the same
            // tab as the live Bluetooth display. It runs with every scan.
            WatchWifiCard(wifi: wifi)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image("EyeMark")
                .resizable()
                .scaledToFill()
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Theme.stroke, lineWidth: 1)
                )
                .shadow(color: Theme.mint.opacity(0.20), radius: 10, x: 0, y: 3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Squatcher")
                    .font(.system(size: 30, weight: .bold))
                    .tracking(-0.5)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("SquatchWatch 1.56.0")
                    .font(.caption.weight(.medium))
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            StatusChip(text: displayState, color: stateColor)
                .accessibilityLabel("Firmware screen: \(displayState)")
        }
        .padding(.top, 2)
    }

    // MARK: Display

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
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.16), Color.white.opacity(0.04)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(0.45), radius: 16, x: 0, y: 8)

            Button {
                onFullScreen()
            } label: {
                Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.mint)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Theme.mint.opacity(0.10), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .stroke(Theme.mint.opacity(0.25), lineWidth: 1)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle())
            .accessibilityHint("Shows only the Squatch display. Tap Exit to come back.")
        }
    }

    // MARK: Readout strip

    private var readoutStrip: some View {
        Panel {
            HStack(spacing: 0) {
                Readout(value: bleValue, label: "Bluetooth", tint: bleTint)
                stripDivider
                Readout(value: ble.poweredOn ? ble.adverts.formatted() : "—", label: "Adverts")
                stripDivider
                Readout(value: location.accuracyText, label: "Location")
            }
            .padding(.vertical, 12)
        }
    }

    private var stripDivider: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: 1, height: 26)
    }

    // MARK: State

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

    private var bleTint: Color {
        switch bleMode {
        case .scanning: return Theme.mint
        case .paused: return Theme.amber
        case .off: return Theme.coral
        case .unavailable: return Theme.textTertiary
        }
    }

    private var displayState: String {
        engine.stateText.replacingOccurrences(of: "_", with: " ")
    }

    private var stateColor: Color {
        let state = engine.stateText.uppercased()
        if state == "ALERT" || state == "WATCH_ALERT" { return Theme.coral }
        if state == "CLEAR" || state == "HUNT" || state == "SENSING" { return Theme.mint }
        return Color.white.opacity(0.7)
    }
}
