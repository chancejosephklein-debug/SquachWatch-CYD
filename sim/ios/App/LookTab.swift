import SwiftUI
import Foundation

// Look tab: the character closet. A live preview of the real firmware CLEAR
// screen in its bezel, a strip that names the current pick, and one wardrobe
// panel with a sideways-scrolling row for the character, a row for the outfit
// and the holiday overlay switch. The preview canvas listens to the firmware
// frames itself, and only while this tab is on screen, so this tab redraws
// only when the firmware screen or a pick changes.
struct LookTab: View {
    @ObservedObject var engine: EngineController
    let screen: CGSize
    let active: Bool
    // 0 is YETI and 22 is TUXEDO: the app opens on a yeti in a tuxedo until
    // the player picks something else.
    @AppStorage("lookChar") private var lookChar: Int = 0
    @AppStorage("lookOutfit") private var lookOutfit: Int = 22
    @AppStorage("lookSeasonal") private var lookSeasonal: Bool = true

    private var characterName: String {
        engine.characters.indices.contains(lookChar) ? engine.characters[lookChar] : "Unnamed"
    }

    private var outfitName: String {
        engine.outfits.indices.contains(lookOutfit) ? engine.outfits[lookOutfit] : "Unnamed"
    }

    private var characterIndexText: String {
        engine.characters.isEmpty ? "—" : "\(lookChar + 1) of \(engine.characters.count)"
    }

    private var outfitIndexText: String {
        engine.outfits.isEmpty ? "—" : "\(lookOutfit + 1) of \(engine.outfits.count)"
    }

    var body: some View {
        let width = min(max(1, screen.width - 32), 500)
        let canvasMaxHeight = max(170, min(320, screen.height * 0.36))
        PageScroll {
            PageHeader(title: "Look", subtitle: "Dress the character. He keeps this look on the Watch tab too.")
            // The preview is the real firmware CLEAR screen, drawn from the
            // same buffer the Watch tab shows, so what you pick is exactly
            // what he is.
            VStack(spacing: 10) {
                DisplayBezel {
                    EngineCanvas(
                        engine: engine,
                        maxWidth: width - 12,
                        maxHeight: canvasMaxHeight - 12,
                        interactive: false,
                        active: active
                    )
                }
                currentLookStrip
            }
            wardrobePanel
            NoteText("All outfits are free. Outfits marked with a hat (wizard, pirate, chef and so on) hide the December hat so the two do not fight.")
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

    // The strip under the preview: what the watch is wearing right now.
    private var currentLookStrip: some View {
        Panel {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("NOW ON THE WATCH")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.7)
                        .foregroundColor(Theme.textTertiary)
                    Text("\(characterName) · \(outfitName)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 6)
                Text(lookSeasonal ? "Holiday on" : "Holiday off")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(lookSeasonal ? Theme.mint : Theme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background((lookSeasonal ? Theme.mint : Theme.textSecondary).opacity(0.12), in: Capsule())
                    .overlay(Capsule().stroke((lookSeasonal ? Theme.mint : Theme.textSecondary).opacity(0.26), lineWidth: 1))
            }
            .padding(.horizontal, Metrics.rowPadding)
            .padding(.vertical, 10)
        }
    }

    // The wardrobe: one panel, one row per pick, each row a sideways strip
    // of capsule chips so all choices sit one thumb swipe apart. Each row
    // scrolls to the current pick when it appears (the default tuxedo is near
    // the end of the outfit row).
    private var wardrobePanel: some View {
        InstrumentSection(
            icon: "pawprint.fill",
            tint: Theme.mint,
            title: "Wardrobe",
            trailing: "\(characterName) · \(outfitName)"
        ) {
            chipRow(
                label: "Character",
                indexText: characterIndexText,
                names: engine.characters,
                selected: lookChar
            ) { lookChar = $0 }
            RowDivider()
            chipRow(
                label: "Outfit",
                indexText: outfitIndexText,
                names: engine.outfits,
                selected: lookOutfit
            ) { lookOutfit = $0 }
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
            .padding(.vertical, 11)
        }
    }

    private func chipRow(label: String, indexText: String, names: [String], selected: Int, pick: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PanelLabel(label)
                Text(indexText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundColor(Theme.textTertiary)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(names.indices, id: \.self) { index in
                            chip(title: names[index], selected: selected == index) { pick(index) }
                                .id(index)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .accessibilityLabel(label)
                .onAppear {
                    DispatchQueue.main.async { proxy.scrollTo(selected, anchor: .center) }
                }
            }
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundColor(selected ? Theme.onAccent : .white)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(selected ? Theme.mint : Theme.panelRaised, in: Capsule())
                .overlay(Capsule().stroke(selected ? Theme.mint : Theme.stroke, lineWidth: 1))
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(scale: 0.96))
        .animation(.easeOut(duration: 0.14), value: selected)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
