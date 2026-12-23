import SwiftUI
import UIKit

// Squatcher: a five-tab shell around the SquatchWatch-CYD firmware engine.
//   Watch   - live firmware display, full screen and an instrument readout
//   Log     - detections from the firmware CSV log, newest first
//   Look    - the character, his outfit and the holiday overlay
//   Tester  - demo triggers that fake detections without a nearby device
//   Signals - nearby BLE devices by category, location, the local network, and
//             nearby Wi-Fi networks from public wardriving databases
// The engine, BLE scanner, location manager, local network manager and log
// reader live here, above the tabs, so they keep running while the user moves
// between tabs.
enum AppTab: Hashable {
    case watch
    case log
    case look
    case tester
    case signals
}

private struct CatalogGroup: Identifiable {
    let type: String
    let items: [DemoProfile]
    var id: String { type }
}

// Log tab filter chip data: one type code from the newest log and its count.
private struct LogTypeCount: Identifiable {
    let type: String
    let count: Int
    var id: String { type }
}

// The device whose detail card is open (by private ID, so the card keeps
// reading live updates from BleManager while it is open).
private struct DevicePick: Identifiable {
    let id: String
}

// One Log tab row opened in the detail card, with the file it came from.
private struct LogPick: Identifiable {
    let entry: DetectionEntry
    let fileName: String
    var id: String { "\(fileName)|\(entry.id)" }
}

// The two views of the Log tab: the firmware's detection rows for the day, or
// the scan session files (every advert the phone heard, matched or not).
private enum LogMode {
    case detections
    case scans
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var engine: EngineController
    @StateObject private var ble: BleManager
    @StateObject private var location: LocationManager
    @StateObject private var localNet: LocalNetworkManager
    @StateObject private var wifiLookup: WifiLookupManager
    @StateObject private var log: DetectionLogStore
    @StateObject private var scanLog: ScanLogStore
    // Demo profiles in catalog order, one group per detection type, for the
    // Tester submenus.
    private let catalogGroups: [CatalogGroup]

    @AppStorage("demoProfile") private var selectedProfile: Int = -1
    @AppStorage("demoRssi") private var rssiText: String = "-50"
    // Look tab picks. 0 is YETI and 22 is TUXEDO: the app opens on a yeti in
    // a tuxedo until the player picks something else.
    @AppStorage("lookChar") private var lookChar: Int = 0
    @AppStorage("lookOutfit") private var lookOutfit: Int = 22
    @AppStorage("lookSeasonal") private var lookSeasonal: Bool = true
    // Wi-Fi database lookup (Signals tab): the free WiGLE API name and token
    // stay in this app's settings on the phone.
    @AppStorage("wigleName") private var wigleName: String = ""
    @AppStorage("wigleToken") private var wigleToken: String = ""
    @State private var selectedTab: AppTab = .watch
    @State private var bleCategory: DeviceCategory? = nil
    @State private var isFullScreen = false
    @State private var logFilter: String? = nil
    @State private var logMode: LogMode = .detections
    @State private var pickedLog: LogPick? = nil
    @State private var pickedSession: ScanSession? = nil
    @State private var selectedDevice: DevicePick? = nil
    // Saved, so the radius picked for the last lookup is still picked after
    // the app restarts.
    @AppStorage("wifiRadius") private var wifiRadius: Double = 300
    @State private var showWifiKey = false
    @State private var showAllWifi = false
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
        // Every advert noted in the scan session log carries the phone's
        // position when there is a fix.
        ble.fixProvider = { location.scanFix }
        _engine = StateObject(wrappedValue: engine)
        _ble = StateObject(wrappedValue: ble)
        _location = StateObject(wrappedValue: location)
        _localNet = StateObject(wrappedValue: LocalNetworkManager())
        _wifiLookup = StateObject(wrappedValue: WifiLookupManager())
        _log = StateObject(wrappedValue: DetectionLogStore())
        _scanLog = StateObject(wrappedValue: ScanLogStore())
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
                        lookPage(safe: safe)
                            .tabItem { Label("Look", systemImage: "pawprint.fill") }
                            .tag(AppTab.look)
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
            ble.handleScenePhase(active: active, background: scenePhase == .background)
            if active { location.start() } else if scenePhase == .background { location.stop() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            ble.handleScenePhase(active: false, background: true)
            location.stop()
        }
        .onChange(of: scenePhase) { phase in
            // Only the background stops the radios; the short inactive state
            // (Control Center, a system alert, the app switcher) keeps both
            // scanning and location running, so a catch there still has
            // coordinates.
            ble.handleScenePhase(active: phase == .active, background: phase == .background)
            if phase == .background { location.stop() } else if phase == .active { location.start() }
        }
        .onChange(of: selectedTab) { _ in
            rssiFocused = false
        }
        .sheet(item: $selectedDevice) { pick in
            deviceDetail(for: pick)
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
            HStack(alignment: .center, spacing: 10) {
                Image("EyeMark")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Theme.hairline, lineWidth: 1)
                    )
                    .accessibilityHidden(true)
                Text("Squatcher")
                    .font(.system(size: 30, weight: .bold))
                    .tracking(-0.4)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                StatusChip(text: displayState, color: stateColor)
                    .accessibilityLabel("Firmware screen: \(displayState)")
            }
            .padding(.top, 2)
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
            // Nearby Wi-Fi from the public database, on the same tab as the
            // live Bluetooth display. iPhone gives apps no live Wi-Fi scan.
            WatchWifiCard(
                wifiLookup: wifiLookup,
                location: location,
                wifiRadius: $wifiRadius,
                wigleName: wigleName,
                wigleToken: wigleToken
            )
        }
    }

    private var logPage: some View {
        page {
            PageHeader(title: "Log", subtitle: logMode == .detections ? logSubtitle : scanSubtitle) {
                if logMode == .detections, let url = log.fileURL {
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
            logModeBar
            if logMode == .detections {
                detectionsTab
            } else {
                scansTab
            }
        }
        .refreshable {
            log.refresh()
            scanLog.refresh()
        }
        .onChange(of: log.entries) { entries in
            // The log can switch to a new day's file while a filter is on.
            if let filter = logFilter, !entries.contains(where: { $0.type == filter }) {
                logFilter = nil
            }
        }
        .sheet(item: $pickedLog) { pick in
            LogDetailView(entry: pick.entry, fileName: pick.fileName) {
                pickedLog = nil
            }
        }
        .sheet(item: $pickedSession) { pick in
            // Look the session up again on every redraw so a scan that is
            // still running stays current while its sheet is open.
            ScanSessionView(session: scanLog.sessions.first(where: { $0.name == pick.name }) ?? pick) {
                pickedSession = nil
            }
        }
    }

    // Two equal buttons at the top of the Log tab: the day's detections, or
    // one card per BLE scan session (every advert heard, matched or not).
    private var logModeBar: some View {
        HStack(spacing: 8) {
            logModeButton(
                "Detections",
                systemImage: "list.bullet",
                count: log.rowCount,
                selected: logMode == .detections
            ) {
                logMode = .detections
            }
            logModeButton(
                "Scans",
                systemImage: "dot.radiowaves.left.and.right",
                count: scanLog.sessions.count,
                selected: logMode == .scans
            ) {
                logMode = .scans
            }
        }
    }

    private func logModeButton(_ title: String, systemImage: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.bold))
                Text("\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .opacity(0.75)
            }
            .foregroundColor(selected ? Color(red: 0.04, green: 0.09, blue: 0.08) : .white)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(selected ? Theme.mint : Theme.panel, in: Capsule())
            .overlay(Capsule().stroke(selected ? Theme.mint : Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: Log tab - detections

    @ViewBuilder
    private var detectionsTab: some View {
        if log.files.count > 1 {
            logFileBar
        }
        if log.entries.isEmpty {
            Panel {
                VStack(alignment: .leading, spacing: 5) {
                    Text(log.files.isEmpty ? "No detections yet" : "This log is empty")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                    Text(logEmptyMessage)
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Metrics.rowPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            if !logSummaryLine.isEmpty {
                Text(logSummaryLine)
                    .font(.footnote.monospacedDigit())
                    .foregroundColor(Theme.textSecondary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            logFilterBar
            Panel {
                if filteredLog.isEmpty {
                    Text("No rows of this type in this log.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .padding(Metrics.rowPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(filteredLog.enumerated()), id: \.element.id) { item in
                        if item.offset > 0 { RowDivider() }
                        Button {
                            rssiFocused = false
                            pickedLog = LogPick(entry: item.element, fileName: log.fileName)
                        } label: {
                            LogRow(entry: item.element)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.element.type) at \(item.element.timeText). Show all details")
                    }
                }
            }
            if log.isTrimmed {
                Text("Newest \(DetectionLogStore.maxRows) rows shown.")
                    .font(.footnote)
                    .foregroundColor(Theme.textTertiary)
                    .padding(.horizontal, 4)
            }
            Text("Tap a row for all details: date, time, address, signal, place, and what the device is.")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // One line above the type chips: how many detections, how many types, the
    // time span they cover and the strongest signal.
    private var logSummaryLine: String {
        let rows = log.entries
        guard !rows.isEmpty else { return "" }
        var types = Set<String>()
        var strongest = -127
        var times: [Date] = []
        for row in rows {
            types.insert(row.type)
            strongest = max(strongest, row.rssi)
            if let when = row.when { times.append(when) }
        }
        var parts: [String] = []
        if log.isTrimmed {
            parts.append("Newest \(rows.count) of \(log.rowCount) detections")
        } else {
            parts.append("\(rows.count) \(rows.count == 1 ? "detection" : "detections")")
        }
        parts.append("\(types.count) \(types.count == 1 ? "type" : "types")")
        if let low = times.min(), let high = times.max() {
            parts.append("\(DetectionLogStore.clockTime(low))–\(DetectionLogStore.clockTime(high))")
        }
        parts.append("strongest \(strongest) dBm")
        return parts.joined(separator: " · ")
    }

    // MARK: Log tab - scans

    @ViewBuilder
    private var scansTab: some View {
        if scanLog.sessions.isEmpty {
            Panel {
                VStack(alignment: .leading, spacing: 5) {
                    Text("No scans yet")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                    Text("A scan log opens when Bluetooth scanning starts and closes when you pause or leave the app. Every device the scan hears goes into it, matched or not.")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Metrics.rowPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Panel {
                ForEach(Array(scanLog.sessions.enumerated()), id: \.element.id) { item in
                    if item.offset > 0 { RowDivider() }
                    Button {
                        rssiFocused = false
                        pickedSession = item.element
                    } label: {
                        ScanSessionCard(session: item.element)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Scan \(item.element.titleText), \(item.element.adverts) adverts, \(item.element.devices.count) devices. Show the scan.")
                }
            }
            Text("One log per scan, saved in SquachWatch-Logs/Scans. Tap a scan for its devices and what was heard; tap a device for every detail.")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var scanSubtitle: String? {
        let total = scanLog.sessions.count
        if total == 0 { return nil }
        let live = scanLog.sessions.filter { $0.live }.count
        let noun = total == 1 ? "scan" : "scans"
        if live > 0 { return "\(total) \(noun) · scanning now" }
        return "\(total) \(noun) logged"
    }

    // Past log files in Documents/SquachWatch-Logs, newest first. Tapping one
    // opens that day's rows; the newest chip follows the newest file again.
    private var logFileBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(log.files) { file in
                    fileChip(file)
                }
            }
            .padding(.horizontal, 2)
        }
        .accessibilityLabel("Log files")
    }

    private func fileChip(_ file: LogFile) -> some View {
        let selected = log.fileName == file.name
        return Button {
            log.select(file)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "doc.text")
                    .font(.caption2.weight(.semibold))
                Text(file.chipTitle)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                Text("\(file.rowCount)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .opacity(0.75)
            }
            .foregroundColor(selected ? Color(red: 0.04, green: 0.09, blue: 0.08) : .white)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(selected ? Theme.mint : Theme.panel, in: Capsule())
            .overlay(Capsule().stroke(selected ? Theme.mint : Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Log file \(file.dayTitle), \(file.rowCount) rows")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var logTypeCounts: [LogTypeCount] {
        var counts: [String: Int] = [:]
        for entry in log.entries { counts[entry.type, default: 0] += 1 }
        return counts
            .map { LogTypeCount(type: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.type < $1.type }
    }

    private var filteredLog: [DetectionEntry] {
        guard let filter = logFilter else { return log.entries }
        return log.entries.filter { $0.type == filter }
    }

    private var logFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(title: "All", count: log.entries.count, selected: logFilter == nil) {
                    logFilter = nil
                }
                ForEach(logTypeCounts) { item in
                    filterChip(title: item.type, count: item.count, selected: logFilter == item.type) {
                        logFilter = (logFilter == item.type) ? nil : item.type
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .accessibilityLabel("Filter detections by type")
    }

    private func filterChip(title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.caption.weight(.bold))
                Text("\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .opacity(0.75)
            }
            .foregroundColor(selected ? Color(red: 0.04, green: 0.09, blue: 0.08) : .white)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(selected ? Theme.mint : Theme.panel, in: Capsule())
            .overlay(Capsule().stroke(selected ? Theme.mint : Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count) rows")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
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
            }
            nearbyBleSection
            wifiSection
            Text("Engine 1.56.0 · Logs: Files › On My iPhone › Squatcher › SquachWatch-Logs")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { localNet.start() }
        .onDisappear { localNet.stop() }
    }

    // MARK: Look page

    // The preview is the real firmware CLEAR screen, drawn from the same
    // buffer the Watch tab shows, so what you pick is exactly what he is.
    private func lookPage(safe: GeometryProxy) -> some View {
        let width = min(max(1, safe.size.width - 32), 500)
        let canvasMaxHeight = max(170, min(340, safe.size.height * 0.40))
        return page {
            PageHeader(title: "Look", subtitle: "Pick the animal and what he wears. He keeps it on the watch too.")
            EngineCanvas(
                engine: engine,
                maxWidth: width - 12,
                maxHeight: canvasMaxHeight - 12,
                interactive: false
            )
            .padding(6)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )
            Panel {
                sectionLabel("Character")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                    ForEach(engine.characters.indices, id: \.self) { index in
                        chip(title: engine.characters[index], selected: lookChar == index) { lookChar = index }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                RowDivider()
                sectionLabel("Outfit")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                    ForEach(engine.outfits.indices, id: \.self) { index in
                        chip(title: engine.outfits[index], selected: lookOutfit == index) { lookOutfit = index }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                RowDivider()
                Toggle(isOn: $lookSeasonal) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Holiday overlay")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Text("Santa hat and snow, December 1 to 26")
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                    }
                }
                .tint(Theme.mint)
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 12)
            }
            Text("Outfits are all free on the phone. Slots marked with a hat (wizard, pirate, chef and so on) hide the December hat so they do not fight it.")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            engine.setCharacter(lookChar)
            engine.setOutfit(lookOutfit)
            engine.setSeasonal(lookSeasonal)
            // The preview is the real CLEAR screen, so bring it up -- but do
            // not tear down an open alert card just because Look was tapped.
            let state = engine.stateText
            if state != "ALERT" && state != "WATCH_ALERT" && state != "BOOT" {
                engine.showClear()
            }
        }
        .onChange(of: lookChar) { value in engine.setCharacter(value) }
        .onChange(of: lookOutfit) { value in engine.setOutfit(value) }
        .onChange(of: lookSeasonal) { value in engine.setSeasonal(value) }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundColor(Theme.textSecondary)
            .textCase(.uppercase)
            .tracking(0.6)
            .padding(.horizontal, Metrics.rowPadding)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(selected ? Color(red: 0.04, green: 0.09, blue: 0.08) : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(selected ? Theme.mint : Theme.panelRaised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(selected ? Theme.mint : Theme.hairline, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: Nearby BLE devices (Signals page)

    private var filteredDevices: [BleDevice] {
        guard let category = bleCategory else { return ble.devices }
        return ble.devices.filter { $0.category == category }
    }

    private var bleCategoryCounts: [DeviceCategory: Int] {
        var out: [DeviceCategory: Int] = [:]
        for device in ble.devices { out[device.category, default: 0] += 1 }
        return out
    }

    private var nearbyBleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nearby Bluetooth devices")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 4)
            if let trackedId = ble.trackedId {
                trackedButton(id: trackedId)
            }
            if ble.devices.isEmpty {
                Panel {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(ble.poweredOn ? "Nothing heard yet" : "Bluetooth is not scanning")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Text("Names appear here as devices advertise around you. iPhone hides the real Bluetooth address, so each device gets a private ID.")
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Metrics.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    categorySidebar
                    Panel {
                        if filteredDevices.isEmpty {
                            Text("None of these in range right now.")
                                .font(.footnote)
                                .foregroundColor(Theme.textSecondary)
                                .padding(Metrics.rowPadding)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            ForEach(filteredDevices) { device in
                                if device.id != filteredDevices.first?.id { RowDivider() }
                                deviceRow(device)
                            }
                        }
                    }
                }
            }
            Text("Mint labels (FLOCK, AXON, META, SKIMMER, AIRTAG...) come from the firmware's own device lists, the same labels the Log tab uses; the text beside one is the device page heading. Phones and the other kinds come from the device name and the shape of its advert.")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
            Text("Scanning runs on every tab while Squatcher is open, and the screen stays on. Keep Squatcher in front while you drive: iOS stops Bluetooth scans in the background. Every device heard is saved in the scan log under Log > Scans.")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // The tracked device at a glance, above the list: name, live signal and
    // whether it is strong enough to make the iPhone vibrate. Tap it for the
    // full device card. It also shows when the device is out of range.
    private func trackedButton(id: String) -> some View {
        let live = ble.devices.first(where: { $0.id == id })
        let liveName = live?.name ?? ""
        let name = liveName.isEmpty ? ble.trackedName : liveName
        let title = "Tracking \(name.isEmpty ? "Unnamed device" : name)"
        let threshold = BleManager.trackPulseRssi
        let subtitle: String
        let color: Color
        if let live = live {
            subtitle = "\(live.rssi) dBm now · vibrates at \(threshold) dBm or stronger"
            color = live.rssi >= threshold ? Theme.mint : Theme.amber
        } else {
            subtitle = "Not heard in the last 45 seconds · vibrates at \(threshold) dBm or stronger"
            color = Theme.textTertiary
        }
        return Button {
            selectedDevice = DevicePick(id: id)
        } label: {
            Panel {
                DotRow(color: color, title: title, subtitle: subtitle) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(live == nil ? "Out of range" : "\(live?.rssi ?? 0) dBm")
        .accessibilityHint("Shows the device card.")
    }

    // The side bar: All, then every kind that was actually heard, with how
    // many of each. Tap one to show only that kind; tap it again for All.
    private var categorySidebar: some View {
        let counts = bleCategoryCounts
        return VStack(alignment: .leading, spacing: 6) {
            sidebarRow(title: "All", count: ble.devices.count, symbol: "square.grid.2x2.fill", selected: bleCategory == nil) {
                bleCategory = nil
            }
            ForEach(DeviceCategory.allCases) { category in
                let count = counts[category] ?? 0
                if count > 0 {
                    sidebarRow(title: category.rawValue, count: count, symbol: category.symbol, selected: bleCategory == category) {
                        bleCategory = (bleCategory == category) ? nil : category
                    }
                }
            }
        }
        .frame(width: 116, alignment: .leading)
    }

    private func sidebarRow(title: String, count: Int, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption2.weight(.semibold))
                    .frame(width: 15)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 2)
                Text("\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
            }
            .foregroundColor(selected ? Color(red: 0.04, green: 0.09, blue: 0.08) : .white)
            .padding(.horizontal, 8)
            .frame(height: 34)
            .frame(maxWidth: .infinity)
            .background(selected ? Theme.mint : Theme.panel, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(selected ? Theme.mint : Theme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count) devices")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func deviceRow(_ device: BleDevice) -> some View {
        Button {
            selectedDevice = DevicePick(id: device.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: device.category.symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.mint)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(device.name.isEmpty ? "Unnamed device" : device.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(device.name.isEmpty ? Theme.textSecondary : .white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if device.firstSeen.timeIntervalSinceNow > -30 {
                            Text("NEW")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundColor(Color(red: 0.04, green: 0.09, blue: 0.08))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Theme.mint, in: Capsule())
                        }
                        if ble.trackedId == device.id {
                            Image(systemName: "bell.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(Theme.amber)
                                .accessibilityLabel("Tracked")
                        }
                    }
                    deviceSubtitle(device)
                }
                Spacer(minLength: 6)
                Text("\(device.rssi)")
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundColor(device.rssi >= -65 ? Theme.mint : (device.rssi >= -80 ? Theme.amber : Theme.textSecondary))
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(device.name.isEmpty ? "Unnamed device" : device.name), \(device.category.rawValue), \(device.rssi) dBm")
        .accessibilityHint("Shows signal history and tracking.")
    }

    // Second line of a nearby-device row. A device the firmware's signature
    // tables matched gets its type code in a mint capsule (FLOCK, AXON, META,
    // SKIMMER...) and the device page heading beside it (FLOCK BLE, RAY-BAN
    // META, HC-05 MODULE...). Everything else shows its kind and, when the
    // advert gives one, the shape hint ("(iPhone?)", "(audio?)").
    @ViewBuilder
    private func deviceSubtitle(_ device: BleDevice) -> some View {
        if let match = device.match {
            HStack(spacing: 4) {
                Text(match.type)
                    .font(.system(size: 9, weight: .heavy))
                    .tracking(0.3)
                    .foregroundColor(Color(red: 0.04, green: 0.09, blue: 0.08))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Theme.mint, in: Capsule())
                    .fixedSize()
                Text(matchDetail(match))
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else {
            Text(device.categoryLine)
                .font(.caption2.monospaced())
                .foregroundColor(Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    // The device page heading when it adds to the type code (FLOCK BLE, AXON
    // BODY CAM, HC-05 MODULE), else the vendor label (Apple, DroneID).
    private func matchDetail(_ match: BleMatch) -> String {
        if !match.title.isEmpty && match.title != match.type { return match.title }
        return match.vendor.isEmpty ? match.type : match.vendor
    }

    @ViewBuilder
    private func deviceDetail(for pick: DevicePick) -> some View {
        if let device = ble.devices.first(where: { $0.id == pick.id }) {
            DeviceDetailView(
                device: device,
                tracked: ble.trackedId == device.id,
                onTrack: { ble.toggleTrack(device.id, name: device.name) },
                onClose: { selectedDevice = nil }
            )
        } else {
            DeviceLostView(
                tracked: ble.trackedId == pick.id,
                onStopTracking: {
                    ble.toggleTrack(pick.id, name: ble.trackedName)
                    selectedDevice = nil
                },
                onClose: { selectedDevice = nil }
            )
        }
    }

    // MARK: Wi-Fi and local network (Signals page)

    private var wifiSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Wi-Fi & local network")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 4)
            Panel {
                DotRow(
                    color: Theme.sky,
                    title: "This iPhone's connection",
                    subtitle: "\(localNet.pathText) · IP \(localNet.ipText)",
                    digits: true
                )
                RowDivider()
                DotRow(
                    color: localNet.blocked ? Theme.coral : (localNet.services.isEmpty ? Theme.textTertiary : Theme.mint),
                    title: "Devices on this network",
                    subtitle: localNet.statusText
                )
                if !localNet.services.isEmpty {
                    RowDivider()
                    ForEach(localNet.services) { service in
                        if service.id != localNet.services.first?.id { RowDivider() }
                        HStack(spacing: 10) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(Theme.sky)
                                .frame(width: 20)
                            Text(service.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 6)
                            Text(service.type)
                                .font(.caption2.monospaced())
                                .foregroundColor(Theme.textTertiary)
                        }
                        .padding(.horizontal, Metrics.rowPadding)
                        .padding(.vertical, 10)
                    }
                }
            }
            Text("iPhone does not let apps scan the Wi-Fi radio. Above: the network you are on, and the devices that answer Bonjour on it.")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
            nearbyWifiPanel
        }
    }

    // The honest workaround for the iOS Wi-Fi limit: look the location up in
    // public wardriving databases. Not a live scan, and the text says so.

    private var wigleKeySet: Bool {
        !wigleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !wigleToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var visibleWifiNetworks: [NearbyNetwork] {
        if showAllWifi || wifiLookup.networks.count <= WifiLookupManager.collapsedShown {
            return wifiLookup.networks
        }
        return Array(wifiLookup.networks.prefix(WifiLookupManager.collapsedShown))
    }

    private var nearbyWifiPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nearby Wi-Fi · public database")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 4)
            Panel {
                DotRow(
                    color: wifiLookup.isLoading || wifiLookup.errorText != nil ? Theme.amber : (wifiLookup.totalCount > 0 ? Theme.mint : Theme.textTertiary),
                    title: "Look up networks near me",
                    subtitle: wifiLookup.statusText
                ) {
                    if wifiLookup.isLoading {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(Theme.mint)
                            .frame(width: 64, height: 32)
                    } else {
                        SmallButton(
                            title: wifiLookup.hasSearched ? "Again" : "Look Up",
                            systemImage: "wifi",
                            tint: Theme.mint
                        ) {
                            lookupWifi()
                        }
                        .disabled(location.latitude == nil)
                        .opacity(location.latitude == nil ? 0.4 : 1)
                        .accessibilityLabel("Look up nearby Wi-Fi networks in public databases")
                    }
                }
                RowDivider()
                HStack(spacing: 10) {
                    Text("Radius")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(Theme.textSecondary)
                    Picker("Radius", selection: $wifiRadius) {
                        Text("100 m").tag(100.0)
                        Text("300 m").tag(300.0)
                        Text("1 km").tag(1000.0)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 10)
                RowDivider()
                DisclosureGroup(isExpanded: $showWifiKey) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("WiGLE is the largest public wardriving database. A free account gives an API name and token at wigle.net/account. Both stay on this iPhone and go only to WiGLE. A free account has a small daily query limit that resets at midnight Pacific time, so press Look Up only when you need it.")
                            .font(.footnote)
                            .foregroundColor(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        TextField("API name", text: $wigleName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.footnote.monospaced())
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 38)
                            .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(Theme.hairline, lineWidth: 1)
                            )
                            .accessibilityLabel("WiGLE API name")
                        SecureField("API token", text: $wigleToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.footnote.monospaced())
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 38)
                            .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(Theme.hairline, lineWidth: 1)
                            )
                            .accessibilityLabel("WiGLE API token")
                        Link(destination: URL(string: "https://wigle.net/account")!) {
                            Label("Open wigle.net/account for a free key", systemImage: "safari.fill")
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(Theme.sky)
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "key.fill")
                            .font(.caption.weight(.semibold))
                        Text(wigleKeySet ? "WiGLE key set" : "WiGLE key (free, optional)")
                            .font(.footnote.weight(.semibold))
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(wigleKeySet ? Theme.mint : Theme.textSecondary)
                }
                .tint(Theme.textTertiary)
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.vertical, 12)
            }
            if wifiLookup.hasSearched && !wifiLookup.networks.isEmpty {
                wifiResultsPanel
            }
            wifiFootnote
        }
    }

    private var wifiResultsPanel: some View {
        Panel {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(wifiLookup.totalCount) recorded \(wifiLookup.totalCount == 1 ? "network" : "networks")")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                    Text(wifiSummaryText)
                        .font(.caption)
                        .foregroundColor(wifiLookup.openTotal > 0 ? Theme.amber : Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                if wifiLookup.networks.count > WifiLookupManager.collapsedShown || showAllWifi {
                    SmallButton(
                        title: showAllWifi ? "Less" : "All \(wifiLookup.networks.count)",
                        systemImage: showAllWifi ? "chevron.up" : "chevron.down",
                        tint: Theme.sky
                    ) {
                        showAllWifi.toggle()
                    }
                    .accessibilityLabel(showAllWifi ? "Show fewer networks" : "Show all \(wifiLookup.networks.count) networks")
                }
            }
            .padding(.horizontal, Metrics.rowPadding)
            .padding(.vertical, 10)
            ForEach(visibleWifiNetworks) { net in
                RowDivider()
                wifiNetworkRow(net)
            }
            if let error = wifiLookup.errorText {
                RowDivider()
                Text(error)
                    .font(.footnote)
                    .foregroundColor(Theme.amber)
                    .padding(.horizontal, Metrics.rowPadding)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var wifiSummaryText: String {
        var parts: [String] = [
            "\(wifiLookup.openTotal) open",
            "\(wifiLookup.weakTotal) weak (open or WEP)",
        ]
        if !wifiLookup.sourcesText.isEmpty { parts.append("from \(wifiLookup.sourcesText)") }
        if wifiLookup.totalCount > wifiLookup.networks.count {
            parts.append("nearest \(wifiLookup.networks.count) shown")
        }
        return parts.joined(separator: " · ")
    }

    private func wifiNetworkRow(_ net: NearbyNetwork) -> some View {
        HStack(spacing: 10) {
            Image(systemName: net.security.isOpen ? "lock.open.fill" : "lock.fill")
                .font(.caption.weight(.semibold))
                .foregroundColor(net.security.isOpen ? Theme.amber : (net.security == .wep ? Theme.coral : Theme.mint))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(net.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(net.ssid.isEmpty ? Theme.textSecondary : .white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(wifiSubtitle(net))
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(net.security.isWeak ? Theme.amber : Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text(WifiLookupManager.distanceText(net.distance))
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundColor(.white)
                if !WifiLookupManager.seenText(net.lastSeen).isEmpty {
                    Text("seen \(WifiLookupManager.seenText(net.lastSeen))")
                        .font(.caption2)
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private func wifiSubtitle(_ net: NearbyNetwork) -> String {
        var parts = [net.security.rawValue]
        if net.channel > 0 { parts.append("ch \(net.channel)") }
        if let rssi = net.bestRssi { parts.append("best \(rssi) dBm") }
        return parts.joined(separator: " · ")
    }

    private var wifiFootnote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("These names come from public wardriving databases, not from this iPhone's radio: they are networks that were recorded near here before. iOS does not let apps scan Wi-Fi. The only live scanner on iPhone is inside Apple's AirPort Utility, if you already have it (Settings › Apps › AirPort Utility › Wi-Fi Scanner).")
                .font(.footnote)
                .foregroundColor(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            if !wigleKeySet && wifiLookup.hasSearched && !wifiLookup.isLoading && wifiLookup.totalCount == 0 && wifiLookup.errorText == nil {
                Text("No WiGLE key yet. WiGLE has far more coverage than the two keyless databases. Tap WiGLE key above to add a free key.")
                    .font(.footnote)
                    .foregroundColor(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 4)
    }

    private func lookupWifi() {
        rssiFocused = false
        guard let lat = location.latitude, let lon = location.longitude else { return }
        showAllWifi = false
        wifiLookup.lookup(lat: lat, lon: lon, radius: wifiRadius, wigleName: wigleName, wigleToken: wigleToken)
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

    private var logEmptyMessage: String {
        if log.files.isEmpty { return "Rows appear here as soon as the watch or the Tester writes a log." }
        if log.files.count > 1 { return "Pick another log above, or wait for the next detection." }
        return "Wait for the next detection."
    }

    private var logSubtitle: String? {
        guard log.fileURL != nil else { return nil }
        let count = log.rowCount
        let noun = count == 1 ? "detection" : "detections"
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
