import SwiftUI

/// Eclipse (dark) and Porcelain (light) share these semantic tokens. Feature screens never hard-code colours.
/// Eclipse (dark) and Porcelain (light) tokens. Colours come from the brand asset catalogue, which adapts to appearance.
/// Feature screens use these tokens and never hard-code colours.
enum Theme {
    static let accent = Color("AccentColor")
    static let canvas = Color("BrandBackground")
    static let surface = Color("BrandSurface")
    static let surfaceRaised = Color("BrandSoftSurface")
    static let stroke = Color("BrandBorder")
    /// Secondary text with stronger contrast than the system default on brand surfaces.
    static let secondaryText = Color("BrandSecondaryText")
    static let lavender = Color("BrandChartSecondary")
    static let chartSecondary = Color("BrandChartSecondary")
    /// Hero tint region.
    static let heroBackground = Color("BrandSoftSurface")
    // Financial status only. Always pair with a sign, arrow or text.
    static let positive = Color("BrandPositive")
    static let negative = Color("BrandNegative")
    static let warning = Color("BrandWarning")
    // Allocation series by asset class.
    static func allocation(_ assetClass: String, fallbackIndex: Int) -> Color {
        switch assetClass {
        case "Equity": return Color("BrandAllocationEquity")
        case "Debt": return Color("BrandAllocationDebt")
        case "Gold": return Color("BrandAllocationGold")
        default: return [Color(hex: 0xD38BFF), Color(hex: 0x8A8FB5), Color(hex: 0x4C8DF6)][fallbackIndex % 3]
        }
    }
    static let radius: CGFloat = 20
    /// Bounded readable width for lists/forms on iPad.
    static let readableWidth: CGFloat = 720
}

struct ReadableWidth: ViewModifier {
    func body(content: Content) -> some View {
        // Bound the content column on iPad, but keep the brand canvas full-bleed so no system-white gutters appear beside it.
        content
            .scrollContentBackground(.hidden)
            .frame(maxWidth: Theme.readableWidth)
            .frame(maxWidth: .infinity)
            .background(Theme.canvas.ignoresSafeArea())
    }
}
extension View { func readableWidth() -> some View { modifier(ReadableWidth()) } }

/// Money text that honours “hide balances”. Monospaced digits, never truncated.
struct MoneyText: View {
    typealias Style = MoneyStyle
    @Environment(AppStore.self) private var store
    var money: Money
    var style: Style = .full
    var signed = false

    var body: some View {
        Text(text)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .accessibilityLabel(store.prefs.hideBalances ? "Balance hidden" : MoneyFormat.fullString(money))
    }
    private var text: String {
        if store.prefs.hideBalances { return "₹ ••••••" }
        let s = style == .full ? MoneyFormat.fullString(money) : MoneyFormat.abbreviatedString(money)
        return signed && money.paise > 0 ? "+" + s : s
    }
}

/// Large hero figure on a themed surface.
struct HeroFigure<Footer: View>: View {
    var label: String
    var money: Money
    var caption: String
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            MoneyText(money: money)
                .font(.system(size: 44, weight: .bold, design: .rounded))
            Text(caption).font(.footnote).foregroundStyle(.secondary)
            footer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .fill(LinearGradient(colors: [Theme.heroBackground, Theme.accent.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .accessibilityElement(children: .combine)
    }
}

struct ProvenanceTag: View {
    var provenance: Provenance
    var body: some View {
        Text(provenance.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(provenance == .estimated || provenance == .unknown ? Theme.warning.opacity(0.18) : Theme.accent.opacity(0.15), in: Capsule())
            .foregroundStyle(provenance == .estimated || provenance == .unknown ? Theme.warning : Theme.accent)
    }
}

struct UtilizationBar: View {
    var percent: Double?            // nil = unknown
    var body: some View {
        if let percent {
            let tint: Color = percent >= 80 ? Theme.negative : (percent >= 50 ? Theme.warning : Theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: min(percent, 100), total: 100).tint(tint)
                Text("Utilisation \(MoneyFormat.percent(percent, digits: 1))").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Utilisation \(MoneyFormat.percent(percent, digits: 1))")
        } else {
            Label("Limit unknown", systemImage: "questionmark.circle").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct MetricRow: View {
    var title: String
    var money: Money
    var detail: String? = nil
    var style: MoneyStyle = .full
    var body: some View {
        LabeledContent {
            MoneyText(money: money, style: style).fontWeight(.semibold)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// Compact demo-mode indicator. Replaces the old per-screen paragraph.
struct DemoBanner: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        if store.isDemo {
            Label("Demo", systemImage: "testtube.2")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Theme.accent.opacity(0.16), in: Capsule())
                .foregroundStyle(Theme.accent)
                .accessibilityLabel("Demo data. Fictional figures.")
        }
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
extension Color {
    init(hex: UInt32) { self.init(uiColor: UIColor(hex: hex)) }
}

struct MoneyField: View {
    var title: String
    @Binding var rupees: Double?
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { Text(title); Spacer(minLength: 12); field.multilineTextAlignment(.trailing) }
            VStack(alignment: .leading, spacing: 4) { Text(title); field }
        }
    }
    private var field: some View {
        TextField("0", value: $rupees, format: .number).keyboardType(.decimalPad)
    }
}

