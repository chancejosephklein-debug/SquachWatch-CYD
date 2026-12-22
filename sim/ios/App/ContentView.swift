import SwiftUI
import UIKit
import Combine

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var engine: EngineController
    @StateObject private var ble: BleManager
    @StateObject private var location: LocationManager

    @State private var selectedProfile: Int = 0
    @State private var rssiText: String = "-50"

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
        ZStack {
            Color(red: 0.03, green: 0.015, blue: 0.055).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 12) {
                    HStack {
                        Text("SQUACHWATCH")
                            .font(.system(size: 18, weight: .bold, design: .monospaced))
                            .foregroundColor(Color(red: 0, green: 1, blue: 0.96))
                        Spacer()
                        Text(engine.stateText)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    EngineCanvas(engine: engine)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color(red: 0.7, green: 0, blue: 1).opacity(0.45), lineWidth: 1)
                        )

                    radioCard
                    locationCard
                    demoCard

                    Text("Wi-Fi scanning is not available on iPhone: iOS does not let apps scan nearby Wi-Fi networks. Bluetooth LE, the firmware screens, alerts and CSV logs work here.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text("Logs are in the Files app: On My iPhone > SquachWatch > SquachWatch-Logs.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
            }
        }
        .preferredColorScheme(.dark)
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

    private var radioCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(ble.poweredOn ? Color.green : Color.red)
                    .frame(width: 9, height: 9)
                Text("Bluetooth LE")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundColor(Color(red: 0, green: 1, blue: 0.96))
                Spacer()
                Text(ble.scanning ? "SCANNING" : "PAUSED")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(ble.scanning ? .green : .secondary)
            }
            Text(ble.stateText)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            HStack {
                Text("\(ble.adverts) advertisement(s) received")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
                Button(ble.scanning ? "Pause BLE" : "Resume BLE") {
                    ble.toggleScan()
                }
                .buttonStyle(.bordered)
                .disabled(!ble.poweredOn)
            }
        }
        .padding(12)
        .background(Color(red: 0.075, green: 0.03, blue: 0.11))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var locationCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("LOCATION (IPHONE GPS)")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(Color(red: 0, green: 1, blue: 0.96))
            Text(location.statusText)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            Text("When allowed, coordinates go into CSV logs and alert cards through the firmware's phone-position path.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(red: 0.075, green: 0.03, blue: 0.11))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var demoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("DEMO TRIGGER (SYNTHETIC)")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(.orange)
            HStack(spacing: 8) {
                Picker("Profile", selection: $selectedProfile) {
                    ForEach(engine.catalog) { profile in
                        Text("\(profile.type) - \(profile.label)").tag(profile.id)
                    }
                }
                .pickerStyle(.menu)
                .tint(.white)
                TextField("RSSI", text: $rssiText)
                    .keyboardType(.numbersAndPunctuation)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 58)
                Button("Trigger") {
                    engine.trigger(profile: selectedProfile, rssi: Int(rssiText) ?? -50)
                }
                .buttonStyle(.borderedProminent)
            }
            Text("Use this to test alert screens when no nearby device is present.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
        .padding(12)
        .background(Color(red: 0.075, green: 0.03, blue: 0.11))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// Draws firmware frames and turns touches into firmware touches. It listens to
// framePublisher itself, so the parent view and its 99-entry picker do not
// redraw 30 times per second. Frame width/height come from the engine, so a
// rotation to 240x320 changes the aspect ratio and the touch mapping too.
// A cancelled gesture or a move to the background releases the finger so the
// firmware never sees a stuck press.
struct EngineCanvas: View {
    let engine: EngineController

    @Environment(\.scenePhase) private var scenePhase
    @State private var frame: EngineFrame?
    @State private var touchActive = false
    @State private var lastX = -1
    @State private var lastY = -1

    var body: some View {
        GeometryReader { geo in
            let w = max(1, frame?.width ?? 320)
            let h = max(1, frame?.height ?? 240)
            ZStack {
                Color.black
                if let current = frame {
                    Image(uiImage: UIImage(cgImage: current.image))
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    ProgressView().tint(.cyan)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let px = max(0, min(1, value.location.x / max(1, geo.size.width)))
                        let py = max(0, min(1, value.location.y / max(1, geo.size.height)))
                        let sx = min(w - 1, Int(px * CGFloat(w)))
                        let sy = min(h - 1, Int(py * CGFloat(h)))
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
        }
        .aspectRatio(
            CGFloat(max(1, frame?.width ?? 320)) / CGFloat(max(1, frame?.height ?? 240)),
            contentMode: .fit
        )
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
