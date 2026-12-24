import SwiftUI

// Look tab: a live preview of the real firmware CLEAR screen and the picks
// for the animal, his outfit and the holiday overlay. The preview canvas
// listens to the firmware frames itself, so this tab only redraws when the
// firmware screen changes or a pick changes.
struct LookTab: View {
    @ObservedObject var engine: EngineController
    let screen: CGSize
    // 0 is YETI and 22 is TUXEDO: the app opens on a yeti in a tuxedo until
    // the player picks something else.
    @AppStorage("lookChar") private var lookChar: Int = 0
    @AppStorage("lookOutfit") private var lookOutfit: Int = 22
    @AppStorage("lookSeasonal") private var lookSeasonal: Bool = true

    var body: some View {
        let width = min(max(1, screen.width - 32), 500)
        let canvasMaxHeight = max(170, min(340, screen.height * 0.40))
        PageScroll {
            PageHeader(title: "Look", subtitle: "Pick the animal and what he wears. He keeps it on the watch too.")
            // The preview is the real firmware CLEAR screen, drawn from the
            // same buffer the Watch tab shows, so what you pick is exactly
            // what he is.
            EngineCanvas(
                engine: engine,
                maxWidth: width - 12,
                maxHeight: canvasMaxHeight - 12,
                interactive: false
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
            NoteText("Outfits are all free on the phone. Slots marked with a hat (wizard, pirate, chef and so on) hide the December hat so they do not fight it.")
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
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(Theme.textSecondary)
            .textCase(.uppercase)
            .tracking(0.8)
            .padding(.horizontal, Metrics.rowPadding)
            .padding(.top, 13)
            .padding(.bottom, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(selected ? Theme.onAccent : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(selected ? Theme.mint : Theme.panelRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(selected ? Theme.mint : Theme.stroke, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(scale: 0.96))
        .animation(.easeOut(duration: 0.14), value: selected)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

// Demo profiles in catalog order, one group per detection type, for the
// Tester submenus.
private struct CatalogGroup: Identifiable {
    let type: String
    let items: [DemoProfile]
    var id: String { type }
}

// Tester tab: demo triggers that fake a detection without a nearby device, so
// the alert screen, the vibration and the log row can be checked anywhere.
struct TesterTab: View {
    @ObservedObject var engine: EngineController
    let onTriggered: () -> Void
    @AppStorage("demoProfile") private var selectedProfile: Int = -1
    @AppStorage("demoRssi") private var rssiText: String = "-50"
    @FocusState private var rssiFocused: Bool
    private let catalogGroups: [CatalogGroup]

    init(engine: EngineController, onTriggered: @escaping () -> Void) {
        self.engine = engine
        self.onTriggered = onTriggered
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
        PageScroll {
            PageHeader(title: "Tester", subtitle: "Fake a detection to test alerts and logs.")
            Panel {
                profileRow
                RowDivider()
                rssiRow
                RowDivider()
                triggerButton
            }
            NoteText("Writes a log row and vibrates like a real alert.")
        }
        .onAppear { ensureSelectedProfile() }
        .onDisappear { rssiFocused = false }
    }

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
                        .stroke(rssiFocused ? Theme.mint.opacity(0.6) : Theme.stroke, lineWidth: 1)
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
                .foregroundColor(Theme.onWarm)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    LinearGradient(
                        colors: [Color(red: 1.0, green: 0.76, blue: 0.44), Theme.amber],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color.white.opacity(0.25), lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
        .disabled(engine.catalog.isEmpty)
        .opacity(engine.catalog.isEmpty ? 0.4 : 1)
        .padding(12)
        .accessibilityHint("Sends a fake detection and shows the alert on the Watch tab")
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

    private func triggerDemo() {
        rssiFocused = false
        let typed = Int(rssiText.trimmingCharacters(in: .whitespaces)) ?? -50
        let rssi = max(-100, min(0, typed))
        engine.trigger(profile: selectedProfile, rssi: rssi)
        onTriggered()
    }
}
