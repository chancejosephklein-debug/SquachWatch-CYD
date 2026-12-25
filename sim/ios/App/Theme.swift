import SwiftUI

// Shared look for the Squatcher app shell: a dark, quiet instrument panel
// around the bright firmware display. Mint marks live and OK states, sky is
// for network and data, amber is for the tester tools, coral is for alerts and
// problems. Everything else stays neutral so the data reads first.
enum Theme {
    static let ink = Color(red: 0.031, green: 0.043, blue: 0.051)
    static let panel = Color(red: 0.064, green: 0.084, blue: 0.096)
    static let panelHi = Color(red: 0.094, green: 0.121, blue: 0.138)
    static let panelRaised = Color(red: 0.11, green: 0.14, blue: 0.158)
    static let hairline = Color.white.opacity(0.075)
    static let stroke = Color.white.opacity(0.10)
    static let mint = Color(red: 0.33, green: 0.90, blue: 0.72)
    static let amber = Color(red: 1.0, green: 0.70, blue: 0.36)
    static let coral = Color(red: 1.0, green: 0.42, blue: 0.54)
    static let sky = Color(red: 0.45, green: 0.76, blue: 1.0)
    // Footnote notes and captions use textTertiary, so it stays at or above
    // 4.5:1 on the panel colour.
    static let textSecondary = Color.white.opacity(0.64)
    static let textTertiary = Color.white.opacity(0.48)
    static let amberHi = Color(red: 1.0, green: 0.76, blue: 0.44)
    // Text and icons drawn on a mint, sky, amber or coral fill.
    static let onAccent = Color(red: 0.03, green: 0.08, blue: 0.07)
    static let onWarm = Color(red: 0.10, green: 0.07, blue: 0.02)
    static let onAlert = Color(red: 0.11, green: 0.05, blue: 0.07)
}

enum Metrics {
    static let rowPadding: CGFloat = 14
    static let panelCorner: CGFloat = 12
}

// v19 design tokens: spacing steps and type styles used by the instrument
// panels. Colours stay in Theme.
enum Spacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
}

enum Typography {
    static let readout = Font.system(size: 16, weight: .semibold, design: .monospaced)
    static let label = Font.system(size: 10, weight: .semibold)
    static let value = Font.footnote.weight(.semibold).monospacedDigit()
    static let data = Font.caption.monospacedDigit()
}

// Backdrop for every screen and sheet: deep charcoal with one quiet lift at
// the top. No coloured glows, so the data reads first.
struct AppBackground: View {
    var body: some View {
        ZStack {
            Theme.ink
            LinearGradient(
                colors: [Color(red: 0.050, green: 0.062, blue: 0.070), Theme.ink],
                startPoint: .top,
                endPoint: .center
            )
        }
        .ignoresSafeArea()
    }
}

// Flat instrument card: one charcoal fill, a 1-point edge and a 12-point
// corner. Cards never use gradients; the data and the status colour carry
// the hierarchy.
struct Panel<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Theme.panel,
                in: RoundedRectangle(cornerRadius: Metrics.panelCorner, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.panelCorner, style: .continuous)
                    .stroke(Theme.stroke, lineWidth: 1)
            )
    }
}

// Black bezel around a firmware canvas: rounded frame, bright top edge and a
// soft shadow underneath. Shared by the Watch tab and the Look preview.
struct DisplayBezel<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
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
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(height: 1)
            .padding(.leading, Metrics.rowPadding)
    }
}

// Standard scrolling page: one centred column (up to 532 points wide), the
// shared background, and a keyboard that leaves with your finger.
struct PageScroll<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                content
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 28)
            .frame(maxWidth: 532)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(AppBackground())
    }
}

// Small press feedback for buttons and tappable rows. Rows get a faint white
// wash; controls shrink a touch.
struct PressButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.white.opacity(0.055) : Color.clear)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

// Status row with a small LED-style dot. The dot color carries the state, so
// the text can stay short.
struct DotRow<Accessory: View>: View {
    let color: Color
    let title: String
    let subtitle: String
    var titleColor: Color = .white
    var digits: Bool = false
    let accessory: Accessory

    init(
        color: Color,
        title: String,
        subtitle: String,
        titleColor: Color = .white,
        digits: Bool = false,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.color = color
        self.title = title
        self.subtitle = subtitle
        self.titleColor = titleColor
        self.digits = digits
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.20))
                    .frame(width: 16, height: 16)
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(titleColor)
                Text(subtitle)
                    .font(digits ? .footnote.monospacedDigit() : .footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            accessory
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 13)
    }
}

extension DotRow where Accessory == EmptyView {
    init(color: Color, title: String, subtitle: String, titleColor: Color = .white, digits: Bool = false) {
        self.init(color: color, title: title, subtitle: subtitle, titleColor: titleColor, digits: digits) {
            EmptyView()
        }
    }
}

// Firmware screen name at the top of the Watch tab.
struct StatusChip: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.footnote.weight(.semibold))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(color.opacity(0.12), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.26), lineWidth: 1))
    }
}

struct SmallButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // 36-point capsule with 4 points of clear padding around it: a
            // 44-point touch target that still sits neatly in a row.
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundColor(tint)
                .padding(.horizontal, 13)
                .frame(height: 36)
                .background(tint.opacity(0.14), in: Capsule())
                .overlay(Capsule().stroke(tint.opacity(0.28), lineWidth: 1))
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(scale: 0.95))
    }
}

// One column of the instrument strip: a monospaced value over a small caps
// label, like a readout on a handheld meter.
struct Readout: View {
    let value: String
    let label: String
    var tint: Color = .white

    var body: some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .monospaced))
                .foregroundColor(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

// One reading in a ReadoutStrip: a short value, a small caps label and an
// optional tint for the value.
struct Metric: Identifiable {
    let label: String
    let value: String
    var tint: Color = .white
    var id: String { label }
}

// Thin vertical rule between readouts.
struct StripDivider: View {
    var body: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: 1, height: 28)
    }
}

// Horizontal row of readouts separated by thin rules. Used for the Watch
// status board, the Radar siren meters and the Log ledger strip, so every
// instrument row on every tab has the same rhythm.
struct ReadoutStrip: View {
    let items: [Metric]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { item in
                if item.offset > 0 { StripDivider() }
                Readout(value: item.element.value, label: item.element.label, tint: item.element.tint)
            }
        }
    }
}

// Small caps label inside a panel, e.g. SIREN SENSITIVITY or FORMAT. Every
// panel sub-heading uses this so the labels match from screen to screen.
struct PanelLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .tracking(0.8)
            .textCase(.uppercase)
            .foregroundColor(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// One page section: the title row with its icon tile, the panel, and an
// optional short footnote. Radar wraps every section with it, and the Watch
// Wi-Fi card, the Signals Wi-Fi card and the Look wardrobe use it too; the
// other tabs keep the same header-panel-note stack.
struct InstrumentSection<Content: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let trailing: String?
    let note: String?
    let content: Content

    init(icon: String, tint: Color = Theme.mint, title: String, trailing: String? = nil, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.icon = icon
        self.tint = tint
        self.title = title
        self.trailing = trailing
        self.note = note
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(icon: icon, tint: tint, title: title, trailing: trailing)
            Panel { content }
            if let note = note {
                NoteText(note)
            }
        }
    }
}

// Title row at the top of each tab, with an optional data subtitle and
// trailing control.
struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let trailing: Trailing

    init(title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 32, weight: .bold))
                    .tracking(-0.5)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.top, 2)
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

// Section title above a panel: a small tinted icon tile, the name, and an
// optional count on the right.
struct SectionHeader: View {
    let icon: String
    var tint: Color = Theme.mint
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(tint)
                .frame(width: 24, height: 24)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
            Spacer(minLength: 6)
            if let trailing = trailing {
                Text(trailing)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
    }
}

// Capsule choice for a radius, scope or other single pick. Selected chips take
// the tint fill; the rest stay quiet on the panel colour.
struct SelectChip: View {
    let title: String
    var systemImage: String? = nil
    let selected: Bool
    var tint: Color = Theme.mint
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage = systemImage, selected {
                    Image(systemName: systemImage)
                        .font(.caption2.weight(.bold))
                }
                Text(title)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
            }
            .foregroundColor(selected ? Theme.onAccent : .white)
            .padding(.horizontal, 13)
            .frame(height: 36)
            .background(selected ? tint : Theme.panel, in: Capsule())
            .overlay(Capsule().stroke(selected ? tint : Theme.stroke, lineWidth: 1))
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(scale: 0.96))
        .animation(.easeOut(duration: 0.14), value: selected)
    }
}

// Capsule filter chip with a count: log types, log files and scan groups.
struct CountChip: View {
    let title: String
    let count: Int
    let selected: Bool
    var systemImage: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage = systemImage {
                    Image(systemName: systemImage)
                        .font(.caption2.weight(.semibold))
                }
                Text(title)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .opacity(0.75)
            }
            .foregroundColor(selected ? Theme.onAccent : .white)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(selected ? Theme.mint : Theme.panel, in: Capsule())
            .overlay(Capsule().stroke(selected ? Theme.mint : Theme.stroke, lineWidth: 1))
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(scale: 0.96))
        .animation(.easeOut(duration: 0.14), value: selected)
    }
}

// Small grey note under a panel.
struct NoteText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundColor(Theme.textTertiary)
            .lineSpacing(1.5)
            .padding(.horizontal, 4)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// Friendly empty state inside a panel: icon tile, short title and one line
// that says what will show up here.
struct EmptyStateCard: View {
    let icon: String
    let title: String
    let text: String
    var tint: Color = Theme.sky

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(tint)
                    .frame(width: 32, height: 32)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Text(text)
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Metrics.rowPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// Compact status row for the Watch dashboard: a small LED dot, the subsystem
// name, a right-aligned value and one line of detail.
struct StatusRow: View {
    let color: Color
    let title: String
    let value: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.20))
                    .frame(width: 14, height: 14)
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
            }
            .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                    Spacer(minLength: 6)
                    Text(value)
                        .font(Typography.value)
                        .foregroundColor(color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 9)
    }
}

// Small capsule that shows a classification level (STRONG, PARTIAL, ...).
struct LevelBadge: View {
    let level: ConfidenceLevel

    private var tint: Color {
        switch level {
        case .strong: return Theme.mint
        case .partial: return Theme.amber
        case .weak: return Theme.textSecondary
        case .unknown: return Theme.textTertiary
        }
    }

    var body: some View {
        Text(level.short)
            .font(.system(size: 9, weight: .heavy))
            .tracking(0.4)
            .foregroundColor(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
            .overlay(Capsule().stroke(tint.opacity(0.3), lineWidth: 1))
    }
}

// Section title inside a detail card, with the hairline under it.
struct DetailSectionHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(Theme.mint.opacity(0.9))
                .textCase(.uppercase)
                .tracking(0.8)
                .padding(.horizontal, Metrics.rowPadding)
                .padding(.top, 13)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            RowDivider()
        }
    }
}
