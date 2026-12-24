import SwiftUI

// Look tab: a live preview of the real firmware CLEAR screen and the picks
// for the animal, his outfit and the holiday overlay. The preview canvas
// listens to the firmware frames itself, and only while this tab is on
// screen, so this tab redraws only when the firmware screen or a pick changes.
struct LookTab: View {
    @ObservedObject var engine: EngineController
    let screen: CGSize
    let active: Bool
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
            DisplayBezel {
                EngineCanvas(
                    engine: engine,
                    maxWidth: width - 12,
                    maxHeight: canvasMaxHeight - 12,
                    interactive: false,
                    active: active
                )
            }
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
                .frame(height: 40)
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
