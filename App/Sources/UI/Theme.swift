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

// MARK: - Minimal glass (design 2c)

extension Color {
    /// An adaptive color with its own alpha in each appearance.
    init(light: UInt32, lightAlpha: CGFloat, dark: UInt32, darkAlpha: CGFloat) {
        self.init(UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            return UIColor(rgb: isDark ? dark : light).withAlphaComponent(isDark ? darkAlpha : lightAlpha)
        })
    }
}

/// Tokens of the "Minimal glass" session design: monochrome ink on a near-black canvas (a soft
/// light canvas in light mode), Liquid Glass chrome, green only for live status. Fills are ink at
/// low opacity so they work in both appearances.
enum Mini {
    /// Solid primary action fill (white in dark, near-black in light) and its label color.
    static let solid = Color(light: 0x111113, dark: 0xF5F5F7)
    static let onSolid = Color(light: 0xFFFFFF, dark: 0x0B0B0C)
    static let canvas = Color(light: 0xF2F2F4, dark: 0x0B0B0C)

    static let live = Color(light: 0x1F9D55, dark: 0x5FD38A)
    static let diffAdd = Color(light: 0x1E8A4C, dark: 0x7FD6A0)
    static let diffDel = Color(light: 0xD0453A, dark: 0xFF8F86)

    /// Ink at an opacity (the design's "N% white").
    static func ink(_ opacity: Double) -> Color { Color.primary.opacity(opacity) }

    /// Code / output blocks: black 35% on dark, a light gray wash on light.
    static let codeFill = Color(light: 0x000000, lightAlpha: 0.05, dark: 0x000000, darkAlpha: 0.35)
    /// Rows of grouped lists inside sheets.
    static let groupFill = Color(light: 0xFFFFFF, lightAlpha: 0.9, dark: 0xFFFFFF, darkAlpha: 0.07)
    static let separator = Color(light: 0x000000, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.07)

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static let press = Animation.snappy(duration: 0.18)
}

/// The session canvas: flat near-black with two soft glows (gives the glass something to refract).
struct MiniBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Mini.canvas
            RadialGradient(
                colors: [dark ? Color(rgb: 0x2C2C31) : Color.white, .clear],
                center: UnitPoint(x: 0.85, y: 0.08),
                startRadius: 0,
                endRadius: 420
            )
            RadialGradient(
                colors: [dark ? Color(rgb: 0x1D1D21) : Color(rgb: 0xE2E2E8), .clear],
                center: UnitPoint(x: 0, y: 0.75),
                startRadius: 0,
                endRadius: 460
            )
        }
        .ignoresSafeArea()
    }
}

extension Color {
    init(rgb: UInt32) { self.init(UIColor(rgb: rgb)) }
}

/// Scales a button down while pressed (design: 0.92–0.98).
struct PressScaleStyle: ButtonStyle {
    var scale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(Mini.press, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressScaleStyle {
    static var press: PressScaleStyle { PressScaleStyle() }
    static func press(_ scale: CGFloat) -> PressScaleStyle { PressScaleStyle(scale: scale) }
}

/// A solid pill button (the design's white primary action).
struct SolidCapsule: View {
    let title: String
    var height: CGFloat = 44
    var weight: Font.Weight = .bold
    var size: CGFloat = 15

    var body: some View {
        Text(title)
            .font(Mini.font(size, weight))
            .lineLimit(1)
            .foregroundStyle(Mini.onSolid)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Mini.solid, in: .capsule)
            .contentShape(.capsule)
    }
}

/// A quiet filled pill button (the design's 10% white secondary action).
struct QuietCapsule: View {
    let title: String
    var height: CGFloat = 44

    var body: some View {
        Text(title)
            .font(Mini.font(15, .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Mini.ink(0.10), in: .capsule)
            .contentShape(.capsule)
    }
}

/// A sheet's custom header: large title, optional subtitle, and a Done button.
struct MiniSheetHeader: View {
    let title: String
    var size: CGFloat = 21
    var subtitle: String? = nil
    let onDone: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Mini.font(size, .bold))
                    .tracking(-0.3)
                if let subtitle {
                    Text(subtitle)
                        .font(Mini.font(13.5))
                        .foregroundStyle(Mini.ink(0.55))
                }
            }
            Spacer()
            Button("Done", action: onDone)
                .font(Mini.font(16, .semibold))
                .foregroundStyle(.primary)
                .buttonStyle(.press)
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 10)
    }
}

/// Small caps section label inside sheets ("THINKING", "ROLES").
struct MiniSectionLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(Mini.font(12, .medium))
            .foregroundStyle(Mini.ink(0.5))
            .padding(.leading, 6)
            .padding(.top, 6)
    }
}

/// An inset group of rows with hairline separators (radius 22).
struct MiniGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { index, subview in
                    if index > 0 {
                        Rectangle().fill(Mini.separator).frame(height: 1)
                    }
                    subview
                }
            }
        }
        .background(Mini.groupFill, in: .rect(cornerRadius: 22, style: .continuous))
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
    }
}

/// A pulsing dot (running step / live status).
struct PulseDot: View {
    var color: Color = Mini.live
    var size: CGFloat = 7
    var pulsing = true

    var body: some View {
        if pulsing {
            Circle().fill(color)
                .frame(width: size, height: size)
                .phaseAnimator([false, true]) { view, dim in
                    view.opacity(dim ? 0.3 : 1).scaleEffect(dim ? 0.6 : 1)
                } animation: { _ in .easeInOut(duration: 0.7) }
        } else {
            Circle().fill(color).frame(width: size, height: size)
        }
    }
}
