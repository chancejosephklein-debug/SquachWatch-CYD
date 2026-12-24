import SwiftUI

// Demo profiles in catalog order, one group per detection type, for the
// Tester submenus.
private struct CatalogGroup: Identifiable {
    let type: String
    let items: [DemoProfile]
    var id: String { type }
}

// Tester tab: demo triggers that fake a detection without a nearby device, so
// the alert screen, the vibration and the log row can be checked anywhere.
// It watches only the engine state (to enable the button and show the alert).
struct TesterTab: View {
    @ObservedObject var engine: EngineController
    let onTriggered: () -> Void
    let onClose: (() -> Void)?
    @AppStorage("demoProfile") private var selectedProfile: Int = -1
    @AppStorage("demoRssi") private var rssiText: String = "-50"
    @FocusState private var rssiFocused: Bool
    private let catalogGroups: [CatalogGroup]

    init(engine: EngineController, onTriggered: @escaping () -> Void, onClose: (() -> Void)? = nil) {
        self.engine = engine
        self.onTriggered = onTriggered
        self.onClose = onClose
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
            PageHeader(title: "Tester", subtitle: "Fake a detection to test alerts and logs.") {
                if let onClose = onClose {
                    SmallButton(title: "Close", systemImage: "xmark", tint: Theme.mint) {
                        onClose()
                    }
                    .accessibilityLabel("Close the Tester")
                }
            }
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
            .frame(minHeight: 48)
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
                .frame(width: 76, height: 44)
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
                .frame(height: 48)
                .background(
                    LinearGradient(
                        colors: [Theme.amberHi, Theme.amber],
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
