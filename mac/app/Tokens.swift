// Duodot design system. Views use these names, never raw numbers or colors;
// `mac/scripts/check-tokens.sh` fails the build if one slips in.
// Structure follows Clutch's style system; the values are Duodot's own (light, 4-pt grid).
import SwiftUI

/// Spacing on a 4-pt grid (2 only for hairline gaps).
enum Space {
    static let s2: CGFloat = 2
    static let s4: CGFloat = 4
    static let s8: CGFloat = 8
    static let s12: CGFloat = 12
    static let s16: CGFloat = 16
    static let s20: CGFloat = 20
    static let s24: CGFloat = 24
    static let s32: CGFloat = 32
    static let s48: CGFloat = 48
    static let s64: CGFloat = 64
}

/// Type scale, largest to smallest.
enum TextSize {
    static let display: CGFloat = 32  // the status ("Connected")
    static let title: CGFloat = 22    // app name, panel status
    static let headline: CGFloat = 18 // panel header
    static let subhead: CGFloat = 16  // status explanation, section titles
    static let body: CGFloat = 14     // default text, buttons, list items
    static let callout: CGFloat = 13  // step text, errors
    static let footnote: CGFloat = 12 // hints, labels
    static let caption: CGFloat = 11  // badges, tiny UI text
}

/// Heights of buttons and list rows.
enum Control {
    static let sm: CGFloat = 28
    static let md: CGFloat = 32
    static let lg: CGFloat = 36
}

enum IconSize {
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let lg: CGFloat = 20
    static let xl: CGFloat = 24
}

/// Corner radii. Fully round shapes use Capsule() / Circle().
enum Radius {
    static let sm: CGFloat = 4
    static let md: CGFloat = 8
    static let lg: CGFloat = 12
}

/// Light-only palette.
enum Palette {
    static let background = Color.white
    static let surface = Color(white: 0.975)     // cards on white (details row)
    static let fill = Color(white: 0.94)         // selected row, badges, secondary button
    static let border = Color(white: 0.92)       // dividers
    static let borderStrong = Color(white: 0.84) // drawn phone outline, off switches
    static let text = Color.black
    static let textSecondary = Color(white: 0.5)
    static let textTertiary = Color(white: 0.58)
    static let idle = Color(white: 0.75)         // status icon when not connected
    static let accent = Color(red: 0.13, green: 0.70, blue: 0.40)
    static let accentSoft = accent.opacity(0.12)
    static let accentMuted = accent.opacity(0.35)  // upload share in the usage bar
    static let accentGlow = accent.opacity(0.9)    // glow on the live "connected for" dot
    static let danger = Color(red: 0.8, green: 0.2, blue: 0.2)
    static let warning = Color(red: 0.85, green: 0.5, blue: 0.0)
    static let scrim = Color.black.opacity(0.35)  // behind the play mark on video thumbnails
    static let veil = Color.white.opacity(0.92)     // pinned month headers over the photo grid
}

enum Motion {
    static let fade: Double = 0.2   // gallery thumbnails fading in
    static let wheel: Double = 0.12 // one mouse-wheel notch gliding to its stop (most of it in the first 50 ms)
    static let hover: Double = 0.12 // hover and press feedback
}

// Interaction: every button and tap target reacts to the pointer the same way.
enum Feedback {
    static let hoverDim: Double = 0.78   // a button under the pointer
    static let pressDim: Double = 0.6    // while it's held down
    static let pressScale: CGFloat = 0.97
    static let hoverGrow: CGFloat = 1.03 // photos under the pointer
}

/// Buttons dim a little on hover and shrink a touch while pressed. Rows (sidebar) get a grey fill instead.
struct DuodotButtonStyle: ButtonStyle {
    var row = false

    func makeBody(configuration: Configuration) -> some View { Pointer(configuration: configuration, row: row) }

    private struct Pointer: View {
        let configuration: Configuration
        let row: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let hot = hovered && enabled, pressed = configuration.isPressed && enabled
            configuration.label
                .background {
                    if row && hot { RoundedRectangle(cornerRadius: Radius.lg).fill(Palette.fill) }
                }
                .opacity(row ? 1 : pressed ? Feedback.pressDim : hot ? Feedback.hoverDim : 1)
                .scaleEffect(pressed ? Feedback.pressScale : 1)
                .animation(.easeOut(duration: Motion.hover), value: hot)
                .animation(.easeOut(duration: Motion.hover), value: pressed)
                .onHover { hovered = $0 }
        }
    }
}

extension ButtonStyle where Self == DuodotButtonStyle {
    static var duodot: DuodotButtonStyle { DuodotButtonStyle() }
    static var duodotRow: DuodotButtonStyle { DuodotButtonStyle(row: true) }
}

/// Grey fill under the pointer, for tap targets that aren't buttons (file rows and tiles).
struct HoverFill: ViewModifier {
    @State private var hovered = false
    func body(content: Content) -> some View {
        content
            .background { if hovered { RoundedRectangle(cornerRadius: Radius.md).fill(Palette.fill) } }
            .animation(.easeOut(duration: Motion.hover), value: hovered)
            .onHover { hovered = $0 }
    }
}

/// Photos grow slightly under the pointer.
struct HoverGrow: ViewModifier {
    @State private var hovered = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(hovered ? Feedback.hoverGrow : 1)
            .zIndex(hovered ? 1 : 0)
            .animation(.easeOut(duration: Motion.hover), value: hovered)
            .onHover { hovered = $0 }
    }
}

enum Scroll {
    static let wheelStep: CGFloat = 40  // points per mouse-wheel line (AppKit's default is 10)
}

extension Font {
    /// A type-scale font: `.text(TextSize.body, .semibold)`.
    static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}

/// Illustration geometry (hero circle, drawn phone screens), not part of the scales.
enum Hero {
    static let circle: CGFloat = 160
    static let circleCompact: CGFloat = 96
    static let glyph: CGFloat = 64
    static let glyphCompact: CGFloat = 40
    static let phoneCorner: CGFloat = 20
    static let stateGlyph: CGFloat = 40  // Files page: no phone / not approved
}

/// The month usage bars on the Internet page.
enum Chart {
    static let height: CGFloat = 56
    static let barWidth: CGFloat = 14
}
