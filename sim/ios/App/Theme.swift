import SwiftUI

// Shared look for the Squatcher app shell: dark, quiet "ink" surface around
// the bright firmware display. One brand accent (mint), one warm accent
// (amber) for the tester tools, and coral only for alerts and problems.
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
    static let iconSize: CGFloat = 30
    static let iconSpacing: CGFloat = 12
    static let dividerInset = rowPadding + iconSize + iconSpacing
}

struct IconTile: View {
    let systemName: String
    let tint: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(tint)
            .frame(width: Metrics.iconSize, height: Metrics.iconSize)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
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
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(height: 1)
            .padding(.leading, Metrics.dividerInset)
    }
}

// One settings-style row: icon tile, title, subtitle and an optional control.
struct StatusRow<Accessory: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    var titleColor: Color = .white
    var digits: Bool = false
    let accessory: Accessory

    init(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        titleColor: Color = .white,
        digits: Bool = false,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.icon = icon
        self.tint = tint
        self.title = title
        self.subtitle = subtitle
        self.titleColor = titleColor
        self.digits = digits
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .center, spacing: Metrics.iconSpacing) {
            IconTile(systemName: icon, tint: tint)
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
        .padding(.vertical, 12)
    }
}

extension StatusRow where Accessory == EmptyView {
    init(icon: String, tint: Color, title: String, subtitle: String, titleColor: Color = .white, digits: Bool = false) {
        self.init(icon: icon, tint: tint, title: title, subtitle: subtitle, titleColor: titleColor, digits: digits) {
            EmptyView()
        }
    }
}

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

// Title row at the top of each tab, with optional trailing status.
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
                    .font(.system(.title, design: .rounded).weight(.bold))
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
