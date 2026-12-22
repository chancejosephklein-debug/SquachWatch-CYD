import SwiftUI

// Shared look for the Squatcher app shell: a dark, quiet instrument panel
// around the bright firmware display. Mint marks live and OK states, amber is
// for the tester tools, coral is for alerts and problems. Everything else
// stays neutral so the data reads first.
enum Theme {
    static let ink = Color(red: 0.035, green: 0.047, blue: 0.05)
    static let panel = Color(red: 0.078, green: 0.098, blue: 0.102)
    static let panelRaised = Color(red: 0.11, green: 0.135, blue: 0.14)
    static let hairline = Color.white.opacity(0.07)
    static let mint = Color(red: 0.33, green: 0.90, blue: 0.72)
    static let amber = Color(red: 1.0, green: 0.70, blue: 0.36)
    static let coral = Color(red: 1.0, green: 0.42, blue: 0.54)
    static let sky = Color(red: 0.45, green: 0.76, blue: 1.0)
    static let textSecondary = Color.white.opacity(0.58)
    static let textTertiary = Color.white.opacity(0.36)
}

enum Metrics {
    static let rowPadding: CGFloat = 14
}

// Rounded card that groups rows and controls.
struct Panel<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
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
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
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
                .frame(width: 7, height: 7)
            Text(text)
                .font(.footnote.weight(.semibold))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(color.opacity(0.12), in: Capsule())
    }
}

struct SmallButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundColor(tint)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(tint.opacity(0.14), in: Capsule())
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                .minimumScaleFactor(0.65)
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.7)
                .textCase(.uppercase)
                .foregroundColor(Theme.textTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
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
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 30, weight: .bold))
                    .tracking(-0.4)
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
