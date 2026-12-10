import SwiftUI
import UIKit

/*
 * Theme: native iOS 26 (Liquid Glass). This is NOT a Material port.
 *
 * - Chrome that floats over content (top/bottom bars, the composer, pending panel, banners,
 *   floating buttons, chips over the transcript) uses Liquid Glass: `.glassEffect(...)`,
 *   `GlassEffectContainer`, `.buttonStyle(.glass)` / `.glassProminent`. Toolbars and sheets get
 *   glass from the system automatically: don't paint backgrounds behind them.
 * - Content (transcript rows, cards, lists) uses system semantic colors and grouped backgrounds,
 *   hierarchical foreground styles (`.primary/.secondary/.tertiary`) and SF Symbols.
 * - Brand color is only the app tint (system indigo, so prominent glass buttons keep white-on-color
 *   contrast in both appearances). Status colors are system colors.
 *
 * The `Oms.<slot>` names below are kept so ported code compiles; they all resolve to adaptive
 * system colors. Prefer `.foregroundStyle(.secondary)`, `.background(.fill.tertiary)`, glass,
 * etc. in new code over these slots.
 */

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Color {
    /// A color that follows the light/dark appearance.
    init(light: UInt32, dark: UInt32) {
        self.init(UIColor { traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

enum Oms {
    /// App tint (system indigo). Set once on the root; use `.tint` / `Color.accentColor` elsewhere.
    static let accent = Color.indigo

    // MARK: Semantic slots → system colors

    static let primary = accent
    static let onPrimary = Color.white
    static let primaryContainer = accent.opacity(0.15)
    static let onPrimaryContainer = accent
    static let secondary = Color(.secondaryLabel)
    static let secondaryContainer = Color(.tertiarySystemFill)
    static let onSecondaryContainer = Color(.label)
    static let tertiary = Color(.systemTeal)
    static let tertiaryContainer = Color(.systemTeal).opacity(0.15)
    static let onTertiaryContainer = Color(.systemTeal)
    static let background = Color(.systemBackground)
    static let groupedBackground = Color(.systemGroupedBackground)
    static let surface = Color(.systemBackground)
    static let onSurface = Color(.label)
    static let surfaceVariant = Color(.secondarySystemFill)
    static let onSurfaceVariant = Color(.secondaryLabel)
    static let inverseSurface = Color(.label)
    static let inverseOnSurface = Color(.systemBackground)
    static let error = Color(.systemRed)
    static let onError = Color.white
    static let errorContainer = Color(.systemRed).opacity(0.14)
    static let onErrorContainer = Color(.systemRed)
    static let outline = Color(.separator)
    static let outlineVariant = Color(.separator).opacity(0.6)
    static let surfaceContainerLowest = Color(.systemBackground)
    static let surfaceContainerLow = Color(.secondarySystemBackground)
    static let surfaceContainer = Color(.secondarySystemBackground)
    static let surfaceContainerHigh = Color(.tertiarySystemBackground)
    static let surfaceContainerHighest = Color(.tertiarySystemFill)

    // MARK: Status colors

    enum Status {
        /// Connected / done / running agent.
        static let live = Color(.systemGreen)
        /// Reconnecting / near context limit.
        static let warn = Color(.systemOrange)
        static let warnContainer = Color(.systemOrange).opacity(0.15)
        static let onWarnContainer = Color(.systemOrange)
        /// Parked agents and other inactive states.
        static let parked = Color(.systemGray)
    }

    // MARK: Type (Dynamic Type friendly)

    /// Tool output, args JSON, approval bodies.
    static let mono = Font.system(.footnote, design: .monospaced)
    /// One-line summaries in tool cards.
    static let monoSmall = Font.system(.caption, design: .monospaced)
    /// Transcript body text.
    static let body = Font.body
    static let monoLineSpacing: CGFloat = 3
    static let bodyLineSpacing: CGFloat = 3

    // MARK: Shape

    /// Corner radius of content cards (tool cards, agent cards); glass chrome uses capsules or
    /// `.rect(cornerRadius: 28)` with `.containerConcentric` where it hugs the screen edge.
    static let cardRadius: CGFloat = 18
}

/// Root wrapper for every screen: tint and the Settings › Appearance choice; backgrounds are the system's.
struct OmsTheme<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .tint(Oms.accent)
            .preferredColorScheme(AppSettings.shared.theme.colorScheme)
    }
}

/// A Settings-style icon: a white SF Symbol on a colored rounded square.
struct IconTile: View {
    let systemName: String
    let color: Color
    var size: CGFloat = 29

    init(_ systemName: String, color: Color, size: CGFloat = 29) {
        self.systemName = systemName
        self.color = color
        self.size = size
    }

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.52, weight: .medium))
            .foregroundStyle(Color.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: .rect(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityHidden(true)
    }
}
