import CoreText
import SwiftUI

/// Each module's colours: the gradient of its icon tiles (`highlight` to `accent`). Every module shares the same light
/// surface, navy text and navy main button.
struct ModuleTheme: Sendable {
    let top: Color
    let bottom: Color
    let accent: Color
    let highlight: Color
    var scrim: Double = 0
    var shade: Double = 0

    var glow: [Color] { [highlight, accent] }

    private static func tile(_ accent: UInt32, _ highlight: UInt32) -> ModuleTheme {
        ModuleTheme(top: .canvasTop, bottom: .canvasBottom, accent: Color(hex: accent), highlight: Color(hex: highlight))
    }

    static let smartScan = tile(0x4F72D9, 0x83A0EC)
    static let cleanup = tile(0x34A877, 0x72D4A4)
    static let applications = tile(0x3F86EC, 0x80B3F7)
    static let largeFiles = tile(0xEC7F35, 0xF6B06C)
    static let duplicates = tile(0x7E66DB, 0xAE9CF0)
    static let spaceMap = tile(0x2A9DBA, 0x69C8DA)
    static let performance = tile(0xDE5A54, 0xF08E86)
    static let activity = tile(0x5664D6, 0x8C96EA)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// Navy text, and the main buttons.
    static let ink = Color(hex: 0x1D2846)
    static let navy = Color(hex: 0x2A4D9B)
    /// The blue of selection: checked boxes, the picked segment, switches.
    static let brand = Color(hex: 0x5A85D0)
    static let brandLight = Color(hex: 0x9EBCF4)
    static let success = Color(hex: 0x1F9D5C)
    /// A note that is only a heads-up, not a warning (signed by, kept by).
    static let inkNote = Color(hex: 0x56627F)
    /// Warnings and "held back" notes: icons and fills.
    static let warning = Color(hex: 0xF0A030)
    /// Amber dark enough for text on the light surfaces (4.5:1).
    static let warningText = Color(hex: 0xA2600A)
    /// The window's soft periwinkle wash, top-left to bottom-right.
    static let canvasTop = Color(hex: 0xEEF3FF)
    static let canvasBottom = Color(hex: 0xD6E2FD)
    /// A panel when transparency is reduced.
    static let surfaceRaised = Color(hex: 0xF8FAFF)
    /// Text and marks on a navy or blue fill.
    static let onAccent = Color.white
}

extension Font {
    /// The app's typeface, Mona Sans (bundled, see Resources/Fonts). Without a weight, text of 12 points and up is Light,
    /// for an airy body text, and smaller text Regular so it stays readable. Characters Mona Sans doesn't
    /// have fall back to the Tabler icon font, so an icon (`TablerIcon`) set in this font takes its size. Falls back to
    /// the system font where the fonts aren't registered (tests, `swift run`).
    static func app(_ size: CGFloat, _ weight: Font.Weight? = nil) -> Font {
        Font(appFont(face(weight ?? (size >= 12 ? .light : .regular)), size: size))
    }

    /// Fonts already made, by face and size: views ask for them on every update, and making one with its cascade list
    /// is far slower than looking it up. NSCache is safe to use from any thread.
    nonisolated(unsafe) private static let cache = NSCache<NSString, CTFont>()

    private static func appFont(_ name: String, size: CGFloat) -> CTFont {
        let key = "\(name)|\(size)" as NSString
        if let font = cache.object(forKey: key) { return font }
        let icons = CTFontDescriptorCreateWithNameAndSize("tabler-icons" as CFString, size)
        let attributes: [CFString: Any] = [kCTFontNameAttribute: name, kCTFontCascadeListAttribute: [icons]]
        let font = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes as CFDictionary), size, nil)
        cache.setObject(font, forKey: key)
        return font
    }

    private static func face(_ weight: Font.Weight) -> String {
        switch weight {
        case .ultraLight, .thin, .light: "MonaSans-Light"
        case .regular: "MonaSans-Regular"
        case .medium: "MonaSans-Medium"
        case .semibold: "MonaSans-SemiBold"
        default: "MonaSans-Bold"
        }
    }
}

extension LinearGradient {
    /// The blue of a picked segment, a checked box or a highlighted card.
    static let brand = LinearGradient(colors: [.brandLight, .brand], startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension EnvironmentValues {
    /// The scene the view sits on, so shared surfaces (panels) can match it.
    @Entry var moduleTheme: ModuleTheme = .smartScan
}

// MARK: - Text

/// Navy text at a few fixed strengths on the light surfaces. Tertiary text still reaches 4.5:1 on a card; Increase
/// Contrast darkens every level.
struct Ink: ShapeStyle {
    enum Level { case secondary, tertiary, glyph }
    let level: Level

    func resolve(in environment: EnvironmentValues) -> Color {
        let increased = environment.colorSchemeContrast == .increased
        return switch level {
        case .secondary: Color(hex: increased ? 0x2E3A5E : 0x56627F)
        case .tertiary: Color(hex: increased ? 0x3A4668 : 0x646F8C)
        case .glyph: Color(hex: increased ? 0x56627F : 0x9AA3BD)
        }
    }
}

extension ShapeStyle where Self == Ink {
    /// Captions, subtitles and values beside a title.
    static var inkSecondary: Ink { Ink(level: .secondary) }
    /// Paths, dates and other small print; still 4.5:1.
    static var inkTertiary: Ink { Ink(level: .tertiary) }
    /// Decorative glyphs and outlines (3:1 for non-text).
    static var inkGlyph: Ink { Ink(level: .glyph) }
}

// MARK: - Background

/// The window's surface: a periwinkle wash with soft, out-of-focus pastel pills scattered behind
/// everything, which the frosted cards then blur and tint. While the module on screen works (`isFlowing`), the pills
/// drift, turn and swell like a slowly moving gradient, easing in when the work starts and settling back when it ends.
/// Still under Reduce Motion and Increase Contrast. `drifts` is kept for callers.
struct AuroraBackground: View {
    let theme: ModuleTheme
    var drifts = true
    var isFlowing = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(colors: [.canvasTop, .canvasBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
                if contrast != .increased {
                    let flows = isFlowing && !reduceMotion
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !flows)) { context in
                        PillField(size: proxy.size, time: context.date.timeIntervalSinceReferenceDate, intensity: flows ? 1 : 0)
                            .animation(.easeInOut(duration: 1.4), value: flows)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .compositingGroup()
        }
        .ignoresSafeArea()
    }
}

/// The blurred pastel pills of the background. `intensity` (0 at rest, 1 while flowing) scales every movement, and is
/// animated, so the field eases into and out of motion whatever the time when it starts or stops.
private struct PillField: View, Animatable {
    let size: CGSize
    let time: TimeInterval
    var intensity: Double

    nonisolated var animatableData: Double {
        get { intensity }
        set { intensity = newValue }
    }

    /// Each pill: centre (fractions of the window), length and thickness (fractions of the width), angle, colour.
    private static let pills: [(x: Double, y: Double, length: Double, thickness: Double, angle: Double, color: UInt32, opacity: Double)] = [
        (0.16, 0.20, 0.30, 0.11, -28, 0x7FA8F5, 0.8),
        (0.84, 0.10, 0.28, 0.10, 24, 0xFFFFFF, 1),
        (0.60, 0.40, 0.32, 0.11, -12, 0x9CBAF9, 0.7),
        (0.30, 0.74, 0.28, 0.10, 32, 0x9DE3C8, 0.8),
        (0.88, 0.68, 0.30, 0.11, -38, 0xBBA8F5, 0.75),
        (0.55, 0.96, 0.34, 0.11, 8, 0xFFFFFF, 1),
        (0.04, 0.52, 0.20, 0.08, 64, 0xAEE8D6, 0.7),
        (0.74, 0.88, 0.16, 0.07, -60, 0x8FB2F7, 0.7),
    ]

    var body: some View {
        let width = size.width, height = size.height
        ZStack {
            ForEach(Array(Self.pills.enumerated()), id: \.offset) { index, pill in
                let phase = Double(index) * 1.37
                // Slow, out-of-step waves per pill, so the field never visibly loops.
                let dx = sin(time * 0.33 + phase) * 0.16 * intensity
                let dy = cos(time * 0.27 + phase * 0.8) * 0.14 * intensity
                let turn = sin(time * 0.21 + phase) * 32 * intensity
                let swell = 1 + sin(time * 0.45 + phase * 1.3) * 0.22 * intensity
                Capsule()
                    .fill(LinearGradient(colors: [Color(hex: pill.color), Color(hex: pill.color).opacity(0.6)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: width * pill.length * swell, height: width * pill.thickness * swell)
                    .rotationEffect(.degrees(pill.angle + turn))
                    .opacity(min(1, pill.opacity * (1 + 0.25 * intensity)))
                    .position(x: width * (pill.x + dx), y: height * (pill.y + dy))
            }
        }
        .frame(width: width, height: height)
        .drawingGroup()
        .blur(radius: 34)
    }
}

// MARK: - Surfaces

/// Frosted glass for cards and lists: a real blur of what is behind, a cool blue-white tint, a bright
/// white rim that fades downwards, and a soft blue shadow. Solid under Reduce Transparency, with a firmer rim under
/// Increase Contrast.
struct GlassPanel: ViewModifier {
    var cornerRadius: CGFloat = 26
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if reduceTransparency {
                    shape.fill(Color.surfaceRaised)
                } else {
                    shape.fill(.ultraThinMaterial)
                        .overlay(shape.fill(LinearGradient(colors: [Color(hex: 0xF4F8FF).opacity(0.62), Color(hex: 0xE3ECFF).opacity(0.38)],
                                                           startPoint: .top, endPoint: .bottom)))
                }
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Color.ink.opacity(0.35), lineWidth: 1)
                } else {
                    shape.strokeBorder(LinearGradient(colors: [.white, .white.opacity(0.55)], startPoint: .top, endPoint: .bottom),
                                       lineWidth: 1.5)
                }
            }
            .clipShape(shape)
            .shadow(color: Color(hex: 0x3A5AB0).opacity(0.12), radius: 22, y: 10)
    }
}

extension View {
    func glassPanel(cornerRadius: CGFloat = 26) -> some View { modifier(GlassPanel(cornerRadius: cornerRadius)) }
}

/// The fill of a picked row in a master list (a category, an app, a group of copies): a white card on the glass.
struct RowHighlight: View {
    var isSelected: Bool
    var isHovering: Bool
    var cornerRadius: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(.white.opacity(isSelected ? 0.95 : isHovering ? 0.5 : 0))
            .shadow(color: Color(hex: 0x3A55A8).opacity(isSelected ? 0.12 : 0), radius: 10, y: 4)
    }
}

extension Shape {
    /// A soft tile: a gradient of the colours, a light top sheen and a white rim.
    func glossy(_ colors: [Color], rim: Double = 0.75) -> some View {
        ZStack {
            fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            fill(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0)], startPoint: .top, endPoint: .center))
            stroke(.white.opacity(rim * 0.6), lineWidth: 1)
        }
    }
}

/// A module or category symbol: white on a rounded tile of the module's gradient.
struct GlossyIcon: View {
    let symbol: String
    let theme: ModuleTheme
    var size: CGFloat = 28

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .glossy([theme.highlight, theme.accent], rim: 0.6)
            .frame(width: size, height: size)
            .overlay {
                TablerIcon(symbol)
                    .font(.app(size * 0.5))
                    .foregroundStyle(.white)
                    .tablerFilled()
            }
            .shadow(color: theme.accent.opacity(0.3), radius: size * 0.2, y: size * 0.1)
            .accessibilityHidden(true)
    }
}

// MARK: - Layout

/// Fixed measures shared by every module screen, so titles, toolbars and lists line up from one module to the next.
enum Metrics {
    /// The master list of a master–detail screen grows with the window between these widths.
    static let masterWidth: ClosedRange<CGFloat> = 330 ... 440
    /// Right-aligned size column of every list.
    static let sizeColumn: CGFloat = 82
    /// Top bar of every module screen, holding its section picker when it has one.
    /// The screen title bar: the title, and the section picker beside it.
    static let toolbarHeight: CGFloat = 40
    /// The fade at the end of every list, and the room left under its last row.
    static let listFade: CGFloat = 32
}

/// A list beside its detail: the list takes about a third of the width, within `Metrics.masterWidth`, the detail the rest.
struct MasterDetail: Layout {
    var spacing: CGFloat = 16

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 800, height: 400))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let range = Metrics.masterWidth
        let master = min(max((bounds.width - spacing) * 0.36, range.lowerBound), range.upperBound)
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: master, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.minX + master + spacing, y: bounds.minY),
                          proposal: ProposedViewSize(width: bounds.width - master - spacing, height: bounds.height))
    }

}

/// Lets its content take its own width up to `maximum`, never more, so a capsule around short text hugs it.
struct CappedWidth: Layout {
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let width = min(proposal.width ?? .infinity, maximum)
        return child.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

// MARK: - Motion

/// How a screen comes in: it fades in and settles 8 points (only fades under Reduce Motion).
private struct ScreenEntrance: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(active ? 0 : 1)
            .offset(y: active && !reduceMotion ? 8 : 0)
    }
}

extension AnyTransition {
    /// Between modules, sections and the states of one screen: the old screen fades out in 0.1 s, then the new one
    /// fades in and settles over 0.2 s, so two screens never show at once and everything rests under 0.3 s after the click.
    /// One animation for the whole screen, never a stagger.
    static var screen: AnyTransition {
        .asymmetric(
            insertion: AnyTransition.modifier(active: ScreenEntrance(active: true), identity: ScreenEntrance(active: false))
                .animation(.easeOut(duration: 0.2).delay(0.07)),
            removal: AnyTransition.opacity.animation(.easeOut(duration: 0.1)))
    }
}

extension Animation {
    static let screen = Animation.easeOut(duration: 0.3)
    /// Switching between sections of one screen with a chip picker: quick, so the content keeps up with the click.
    static let section = Animation.snappy(duration: 0.25)
    /// Switching modules in the sidebar: the highlight and the background colours move together.
    static let moduleSwitch = Animation.snappy(duration: 0.3)
}

/// Bytes that count smoothly to a new value.
struct AnimatedBytes: View, Animatable {
    var value: Double
    nonisolated var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View { Text(ByteFormat.string(Int64(value.rounded()))).monospacedDigit() }
}

/// A big figure. It shows its value at once; when the value changes (a filter, a selection) the digits roll over in
/// 0.25 s. Only the outcome of an action (`countsIn`) counts up, once, in 0.6 s. Nothing moves under Reduce Motion.
struct FigureText: View {
    enum Style { case bytes, count(suffix: String) }

    let value: Double
    var style: Style = .bytes
    var countsIn = false
    @State private var counted: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if countsIn {
                CountingFigure(value: counted ?? 0, style: style)
            } else {
                Text(verbatim: Self.text(value, style))
                    .contentTransition(.numericText(value: value))
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: value)
        .onAppear {
            guard countsIn else { return }
            if reduceMotion { counted = value } else { withAnimation(.easeOut(duration: 0.6).delay(0.1)) { counted = value } }
        }
        .onChange(of: value) { _, new in if countsIn { counted = new } }
    }

    static func text(_ value: Double, _ style: Style) -> String {
        switch style {
        case .bytes: ByteFormat.string(Int64(value.rounded()))
        case .count(let suffix): "\(Int(value.rounded()).formatted())\(suffix)"
        }
    }
}

private struct CountingFigure: View, Animatable {
    var value: Double
    let style: FigureText.Style
    nonisolated var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View { Text(verbatim: FigureText.text(value, style)) }
}

// MARK: - Controls

enum CheckState { case on, off, mixed }

/// Round selection mark: an outlined circle, filled with the brand blue and a white check when on.
struct SelectionCheck: View {
    let state: CheckState
    var tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(.white.opacity(0.7)).opacity(state == .off ? 1 : 0)
                Circle().strokeBorder(.inkGlyph, lineWidth: 1.4).opacity(state == .off ? 1 : 0)
                Circle().fill(LinearGradient.brand).opacity(state == .off ? 0 : 1)
                TablerIcon(state == .mixed ? "minus" : "checkmark")
                    .font(.app(9.5, .bold))
                    .foregroundStyle(.white)
                    .opacity(state == .off ? 0 : 1)
            }
            .frame(width: 20, height: 20)
            .shadow(color: Color.brand.opacity(state == .off ? 0 : 0.3), radius: 4, y: 2)
            .animation(.easeOut(duration: 0.15), value: state)
            .contentShape(Circle().inset(by: -5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Select")
        .accessibilityValue(state == .on ? "Selected" : state == .mixed ? "Partly selected" : "Not selected")
    }
}

/// A segmented control for picking one option. The highlight slides to the picked chip on its
/// own quick animation, whatever slower animation the screen around it runs for the same change.
struct ChipPicker<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    var tint: Color
    @Namespace private var highlight
    @State private var hovered: Value?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button {
                    selection = option
                } label: {
                    Text(title(option))
                        .font(.app(12.5, .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(Color.ink))
                        .background {
                            if isSelected {
                                Capsule().fill(LinearGradient.brand)
                                    .shadow(color: Color.brand.opacity(0.3), radius: 6, y: 3)
                                    .matchedGeometryEffect(id: "chip", in: highlight)
                            } else if hovered == option {
                                Capsule().fill(.white.opacity(0.6))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in hovered = hovering ? option : (hovered == option ? nil : hovered) }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .animation(.snappy(duration: 0.22), value: selection)
        .padding(3)
        .background(Capsule().fill(.white.opacity(0.55)))
        .overlay(Capsule().strokeBorder(.white, lineWidth: 1))
        .shadow(color: Color(hex: 0x3A55A8).opacity(0.08), radius: 10, y: 4)
    }
}

/// Scales down slightly while pressed.
struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// A secondary button, as a pill. White with navy text by default; any other tint means emphasis and fills it with the
/// brand blue, except the warning amber, which only colours its text. Brighter on hover, faded when disabled.
struct PillButtonStyle: ButtonStyle {
    var tint: Color = .white

    func makeBody(configuration: Configuration) -> some View {
        PillBody(label: configuration.label, tint: tint, isPressed: configuration.isPressed)
    }
}

private struct PillBody<Label: View>: View {
    let label: Label
    let tint: Color
    let isPressed: Bool
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    private var isEmphasis: Bool { tint != .white && tint != .warning }

    var body: some View {
        label
            .font(.app(12.5, .semibold))
            .foregroundStyle(isEmphasis ? Color.white : tint == .warning ? Color.warningText : Color.navy)
            .lineLimit(1)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background {
                if isEmphasis {
                    Capsule().fill(LinearGradient.brand).overlay(Capsule().fill(.white.opacity(isHovering && isEnabled ? 0.1 : 0)))
                } else {
                    Capsule().fill(.white.opacity(isPressed ? 0.7 : isHovering && isEnabled ? 1 : 0.85))
                        .overlay(Capsule().strokeBorder(.white, lineWidth: 1))
                }
            }
            .shadow(color: (isEmphasis ? Color.brand : Color(hex: 0x3A55A8)).opacity(isHovering && isEnabled ? 0.25 : 0.14), radius: 8, y: 3)
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.5)
            .animation(.easeOut(duration: 0.15), value: isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

/// "Scan Again" on a results screen. Its ⌘R lives in the View menu, which this button fills while it is on screen.
struct RescanButton: View {
    var title: LocalizedStringKey = "Scan Again"
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(PillButtonStyle())
            .help(Text(title) + Text(verbatim: " (⌘R)"))
            .focusedSceneValue(\.rescan, RescanCommand(title: title, action: action))
    }
}

// MARK: - Content blocks

/// Feature bullet shown next to the hero artwork.
struct FeatureBullet: View {
    let symbol: String
    let title: String
    let theme: ModuleTheme

    var body: some View {
        HStack(spacing: 12) {
            GlossyIcon(symbol: symbol, theme: theme, size: 26)
            Text(title).font(.app(14))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The artwork and the text block of an idle, working or finished screen. The text starts level with the top of the
/// artwork, so the title sits at the same height on every module and state, whatever the length of the text below it.
struct HeroLayout<Art: View, Copy: View>: View {
    @ViewBuilder var art: Art
    @ViewBuilder var text: Copy

    var body: some View {
        HStack(alignment: .top, spacing: 44) {
            art
            // The art's height sets the block's, so a longer text grows downwards instead of lifting the title.
            text
                .padding(.top, 34)
                .frame(width: 420, height: 300, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Idle screen of a module: artwork on the left, title, subtitle and features on the right.
struct ModuleIntro: View {
    let module: Module
    let subtitle: String
    let features: [(symbol: String, title: String)]
    /// A section's own name, for a module with several views; the module's name is already in the title bar.
    var title: String? = nil

    var body: some View {
        HeroLayout {
            Illustration(module: module, size: 300)
        } text: {
            VStack(alignment: .leading, spacing: 16) {
                if let title {
                    Text(title).font(.app(24, .bold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                // Without a section title above it, the subtitle leads, a size up.
                Text(subtitle.keepingLastWordsTogether)
                    .font(.app(title == nil ? 17 : 14))
                    .foregroundStyle(.inkSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(features.enumerated()), id: \.offset) { _, feature in
                        FeatureBullet(symbol: feature.symbol, title: feature.title, theme: module.theme)
                    }
                }
                .padding(.top, 8)
            }
        }
    }
}

/// One selectable line in a review list. Line 1 is the name; line 2 leads with a short note badge, then a fixed detail
/// (a date, an owner) and the folder, which shortens from its start so its last folders stay readable. A note too long
/// for a badge gets its own wrapping line. Sizes and buttons share one right edge in every list.
struct ReviewRow: View {
    let title: String
    /// Text that never shortens, e.g. "Modified 3 months ago" or the app a cache belongs to.
    var detail: String? = nil
    /// The folder the item is in; shortens from the start ("…/Library/Caches").
    var path: String? = nil
    /// Why the item starts unselected, e.g. "App is running".
    var note: String? = nil
    /// Yellow for a warning; a dimmer colour for a note that is only a heads-up.
    var noteTint: Color = .warning
    let size: Int64
    let isOn: Bool
    var tint: Color = .white
    var icon: NSImage? = nil
    var symbol: String? = nil
    var isLocked = false
    /// Can't be selected right now; the note says why.
    var isHeld = false
    let toggle: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            if isLocked {
                TablerIcon("checkmark.circle.fill").font(.app(19)).foregroundStyle(Color.brand.opacity(0.45)).frame(width: 20)
                    .accessibilityHidden(true)
            } else {
                SelectionCheck(state: isOn ? .on : .off, tint: tint, action: toggle)
                    .disabled(isHeld)
                    .opacity(isHeld ? 0.35 : 1)
            }
            if let icon {
                Image(nsImage: icon).resizable().frame(width: 28, height: 28).accessibilityHidden(true)
            } else if let symbol {
                TablerIcon(symbol)
                    .font(.app(13, .medium))
                    .foregroundStyle(Color.brand)
                    .tablerFilled()
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.85), in: .rect(cornerRadius: 10))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                // Long names wrap to a second line before they shorten.
                Text(DisplayName.sanitized(title).wrappingAfterDots).font(.app(14, .medium)).lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                if shortNote != nil || detail != nil || path != nil {
                    SubtitleLine(badge: shortNote.map { NoteBadge(text: $0, tint: noteTint, showsHelp: false) }, detail: detail, path: path)
                }
                if let longNote {
                    Text(longNote)
                        .font(.app(11, .medium))
                        .foregroundStyle(noteTint == .warning ? AnyShapeStyle(Color.warningText) : AnyShapeStyle(.inkSecondary))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            SizeText(bytes: size)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(isHovering ? 0.55 : 0)))
        .padding(.horizontal, 6)
        .contentShape(.rect)
        .onTapGesture { if canToggle { toggle() } }
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
        // One element and one tooltip for the whole row, so VoiceOver reads each part once.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityAddTraits(canToggle ? .isButton : [])
        .accessibilityValue(isLocked ? "" : isOn ? String(localized: "Selected") : String(localized: "Not selected"))
        .accessibilityAction { if canToggle { toggle() } }
        .help(Text(verbatim: tooltip))
    }

    private var canToggle: Bool { !isLocked && !isHeld }

    private var shortNote: String? { note.flatMap { NoteBadge.fits($0) ? $0 : nil } }
    private var longNote: String? { note.flatMap { NoteBadge.fits($0) ? nil : $0 } }

    private var tooltip: String {
        let rest = [note, detail, path].compactMap { $0 }.map(DisplayName.sanitized).joined(separator: " · ")
        let name = DisplayName.sanitized(title)
        return rest.isEmpty ? name : "\(name) — \(rest)"
    }

    private var spoken: String {
        ([title, note, detail, path].compactMap { $0 }.map(DisplayName.sanitized) + [ByteFormat.string(size)]).joined(separator: ", ")
    }
}

/// Line 2 of a row: the note badge, the detail, then the folder, shortened by whole folders ("…/Library/Caches",
/// "…/Caches") to fit beside them. When even the last folder doesn't fit, the folder takes a line of its own.
struct SubtitleLine: View {
    let badge: NoteBadge?
    let detail: String?
    let path: String?

    var body: some View {
        if let path, badge != nil || detail != nil {
            let path = DisplayName.sanitized(path)
            let options = [path] + PathText.tails(path.split(separator: "/", omittingEmptySubsequences: false).map(String.init))
            ViewThatFits(in: .horizontal) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    HStack(spacing: 6) {
                        lead(fixed: true)
                        Text(verbatim: option).font(.app(11)).foregroundStyle(.inkTertiary).lineLimit(1).fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    lead(fixed: false)
                    RowSubtitle(detail: nil, path: path)
                }
            }
        } else {
            HStack(spacing: 6) {
                lead(fixed: false)
                if let path { RowSubtitle(detail: nil, path: path) }
            }
        }
    }

    @ViewBuilder private func lead(fixed: Bool) -> some View {
        HStack(spacing: 6) {
            if let badge { badge }
            if let detail {
                Text(DisplayName.sanitized(detail) + (path != nil && fixed ? " ·" : ""))
                    .font(.app(11)).foregroundStyle(.inkTertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: fixed, vertical: false)
            }
        }
    }
}

/// The second line of a row: a detail that keeps its words, then a folder that shortens from its start.
struct RowSubtitle: View {
    let detail: String?
    let path: String?

    var body: some View {
        HStack(spacing: 0) {
            if let detail {
                Text(DisplayName.sanitized(detail)).lineLimit(1).truncationMode(.tail).layoutPriority(1)
                if path != nil { Text(verbatim: " · ").fixedSize() }
            }
            if let path {
                PathText(path: DisplayName.sanitized(path))
            }
        }
        .font(.app(11))
        .foregroundStyle(.inkTertiary)
    }
}

/// A folder path that shortens by whole folders from its start ("…/Library/Caches", then "…/Caches"), never through
/// the middle of a name.
struct PathText: View {
    let path: String

    var body: some View {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        ViewThatFits(in: .horizontal) {
            Text(verbatim: path).lineLimit(1).fixedSize()
            ForEach(Array(Self.tails(parts).enumerated()), id: \.offset) { _, tail in
                Text(verbatim: tail).lineLimit(1).fixedSize()
            }
            Text(verbatim: path).lineLimit(1).truncationMode(.head)
        }
    }

    /// "…/b/c", "…/c" for "a/b/c": the last folders, longest first.
    static func tails(_ parts: [String]) -> [String] {
        guard parts.count > 1 else { return [] }
        return (1 ..< parts.count).reversed().compactMap { count in
            let tail = parts.suffix(count)
            return tail.allSatisfy(\.isEmpty) ? nil : "…/" + tail.joined(separator: "/")
        }
    }
}

/// A short note (three words or so) on a faint tint of its colour; a longer note belongs on its own line (`fits`).
struct NoteBadge: View {
    let text: String
    var tint: Color = .warning
    var showsHelp = true

    /// Notes up to this many characters go in a badge; longer ones wrap on their own line.
    static func fits(_ note: String) -> Bool { note.count <= 26 }

    var body: some View {
        CappedWidth(maximum: 220) {
            Text(text)
                .font(.app(10.5, .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(tint == .warning ? Color.warningText : tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Capsule().fill(tint.opacity(0.16)))
        }
        .help(showsHelp ? text : "")
        .layoutPriority(1)
    }
}

/// A warning set on the window itself, outside a panel: amber text on a faint amber tint.
struct WarningLabel: View {
    let text: String
    var symbol = "exclamationmark.triangle.fill"

    var body: some View {
        Label(text, tabler: symbol)
            .font(.app(12, .medium))
            .foregroundStyle(Color.warningText)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.warning.opacity(0.16)))
            .help(text)
    }
}

/// The size at the right of a list row, in a fixed column so sizes line up down the list.
struct SizeText: View {
    let bytes: Int64
    var dimmed = false

    var body: some View {
        Text(ByteFormat.string(bytes))
            .font(.app(14, .semibold))
            .monospacedDigit()
            .foregroundStyle(dimmed ? AnyShapeStyle(.inkTertiary) : AnyShapeStyle(Color.ink))
            .lineLimit(1)
            .frame(width: Metrics.sizeColumn, alignment: .trailing)
    }
}

extension View {
    /// Fades the last 32 points of a scrolling list, and leaves as much room under its last row, so the list ends in
    /// the fade instead of cutting through a row, and the last row can still scroll clear of it.
    func listEdgeFade() -> some View {
        contentMargins(.bottom, Metrics.listFade, for: .scrollContent)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: Metrics.listFade)
                }
            }
    }
}

/// What a list currently shows (its order and filters). A new key swaps the list in one quick fade.
struct ListKey: Hashable {
    let parts: [AnyHashable]
    init(_ parts: AnyHashable...) { self.parts = parts }
}

extension AnyTransition {
    /// A row leaving or joining a filtered list: it fades out in 0.12 s, or in over 0.18 s; the rows that stay keep
    /// their place or close the gap.
    static var row: AnyTransition {
        .asymmetric(insertion: AnyTransition.opacity.animation(.easeOut(duration: 0.18).delay(0.06)),
                    removal: AnyTransition.opacity.animation(.easeOut(duration: 0.12)))
    }

    /// A list re-sorted: the old order fades out in 0.08 s, the new one in over 0.16 s, so rows never slide through each other.
    static var listSwap: AnyTransition {
        .asymmetric(insertion: AnyTransition.opacity.animation(.easeOut(duration: 0.16).delay(0.06)),
                    removal: AnyTransition.opacity.animation(.easeOut(duration: 0.08)))
    }
}

/// A filter's label and its chips.
struct FilterLabel<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.app(12, .medium)).foregroundStyle(.inkSecondary).fixedSize()
            content
        }
    }
}

/// A compact "Sort: Size" menu for a results header: one pill instead of another row of chips.
struct SortMenu<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String

    var body: some View {
        Menu {
            Picker(selection: $selection) {
                ForEach(options, id: \.self) { Text(title($0)).tag($0) }
            } label: {
                Text("Sort by")
            }
            .pickerStyle(.inline)
        } label: {
            Text("Sort: \(title(selection))").font(.app(13, .semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .tint(Color.navy)
        .fixedSize()
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Capsule().fill(.white.opacity(0.85)))
        .overlay(Capsule().strokeBorder(.white, lineWidth: 1))
        .shadow(color: Color(hex: 0x3A55A8).opacity(0.1), radius: 8, y: 3)
        .help("Sort by")
    }
}

extension String {
    /// A name with no spaces (a bundle ID, "ABCDE12345.com.example.App") may wrap after its dots, instead of in the
    /// middle of a word. Display only: tooltips and VoiceOver keep the name as it is.
    var wrappingAfterDots: String {
        contains(" ") ? self : replacingOccurrences(of: ".", with: ".\u{200B}")
    }

    /// Joins the last two words with a no-break space, so a wrapped paragraph never ends on one short word.
    var keepingLastWordsTogether: String {
        guard let space = lastIndex(of: " ") else { return self }
        return replacingCharacters(in: space ... space, with: "\u{00A0}")
    }
}

// MARK: - Hero card, chips, round buttons

/// The blue gradient card that leads a screen: light blue to deep blue, a
/// bright rim fading downwards and a soft blue shadow. Content on it is white.
struct HeroBackground: View {
    var cornerRadius: CGFloat = 30

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(LinearGradient(colors: [Color(hex: 0x9EBCF4), Color(hex: 0x6F96DE), Color(hex: 0x5079CB)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(shape.fill(RadialGradient(colors: [.white.opacity(0.22), .clear], center: .topLeading, startRadius: 0, endRadius: 320)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.1)], startPoint: .top, endPoint: .bottom),
                                        lineWidth: 1.5))
            .shadow(color: Color(hex: 0x3F67C4).opacity(0.35), radius: 24, y: 12)
    }
}

/// A small frosted pill on a hero card ("in 25 min · with lunch").
struct GlassChip: View {
    var symbol: String? = nil
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { TablerIcon(symbol).font(.app(11, .semibold)) }
            Text(text).font(.app(12, .medium)).lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(.white.opacity(0.18)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1))
    }
}

/// The big pills on a hero card: white with navy text ("Take now"), or navy with white text ("Snooze").
struct HeroButtonStyle: ButtonStyle {
    enum Kind { case light, dark }
    var kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        HeroButtonBody(label: configuration.label, kind: kind, isPressed: configuration.isPressed)
    }
}

private struct HeroButtonBody<Label: View>: View {
    let label: Label
    let kind: HeroButtonStyle.Kind
    let isPressed: Bool
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        label
            .font(.app(15, .semibold))
            .lineLimit(1)
            .foregroundStyle(kind == .light ? Color.navy : .white)
            .padding(.horizontal, 26)
            .frame(minWidth: 150, minHeight: 46)
            .background(Capsule().fill(kind == .light ? Color.white : Color.navy))
            .overlay(Capsule().fill(.white.opacity(isHovering && isEnabled ? (kind == .light ? 0 : 0.1) : 0)))
            .shadow(color: (kind == .light ? Color(hex: 0x3A55A8) : Color.navy).opacity(0.25), radius: 10, y: 5)
            .scaleEffect(isPressed ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.55)
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.12), value: isPressed)
            .onHover { isHovering = $0 }
    }
}

/// A round white button holding one symbol, such as Back.
struct CircleIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            TablerIcon(symbol)
                .font(.app(17))
                .foregroundStyle(Color.navy)
                .frame(width: 40, height: 40)
                .background(Circle().fill(.white.opacity(isHovering ? 1 : 0.88)))
                .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                .shadow(color: Color(hex: 0x3A55A8).opacity(0.14), radius: 10, y: 4)
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A thin rounded progress bar in the brand gradient.
struct ProgressCapsule: View {
    let fraction: Double
    var height: CGFloat = 7

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Color.brand.opacity(0.13))
                .overlay(alignment: .leading) {
                    Capsule().fill(LinearGradient.brand)
                        .frame(width: max(fraction > 0 ? height : 0, proxy.size.width * min(max(fraction, 0), 1)))
                }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.3), value: fraction)
        .accessibilityHidden(true)
    }
}
