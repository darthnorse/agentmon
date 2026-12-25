import SwiftUI

struct RGB: Equatable {
    let red, green, blue: Double
    var opacity = 1.0

    init(_ hex: UInt32, opacity: Double = 1) {
        red = Double(hex >> 16 & 0xff) / 255
        green = Double(hex >> 8 & 0xff) / 255
        blue = Double(hex & 0xff) / 255
        self.opacity = opacity
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity) }
}

enum Palette {
    static let background = RGB(0x141416).color
    static let sidebar = RGB(0x1f1f23).color
    static let raised = RGB(0x2b2b30).color
    static let selected = RGB(0x3a3a41).color
    static let card = RGB(0x202024).color
    static let ownMessage = RGB(0x2c3b55).color
    static let text = RGB(0xf5f5f7).color
    static let secondaryText = RGB(0xa9a9b2).color
    static let divider = RGB(0x34343a).color
    static let ring = Color.white.opacity(0.09)
    static let code = RGB(0xafd7ff).color
    static let codeButton = RGB(0x1d2632).color
    static let codeButtonBorder = RGB(0x465364).color

    static let blocked = RGB(0xff6257).color
    static let working = RGB(0xffb938).color
    static let done = RGB(0x6aa8ff).color
    static let idle = RGB(0x77777f).color
}

extension View {
    /// The surface that buttons, pills and fields sit on.
    func raised(in shape: some InsettableShape, fill: Color = Palette.raised, border: Color = Palette.ring) -> some View {
        background(fill, in: shape).overlay { shape.strokeBorder(border) }
    }
}

extension View {
    /// A size in points that grows and shrinks with the system's text size.
    func textSize(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ScaledText(size: size, weight: weight, design: design))
    }

    /// For rows of a fixed height, which the largest sizes would burst.
    func limitsTextSize() -> some View { dynamicTypeSize(...DynamicTypeSize.xxxLarge) }

    /// Without the movement if the system is set to reduce it.
    func animates(_ animation: Animation, value: some Equatable) -> some View {
        modifier(Animated(animation: animation, value: value))
    }
}

private struct ScaledText: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    init(size: CGFloat, weight: Font.Weight, design: Font.Design) {
        _size = ScaledMetric(wrappedValue: size)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View { content.font(.system(size: size, weight: weight, design: design)) }
}

private struct Animated<Value: Equatable>: ViewModifier {
    let animation: Animation
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    func body(content: Content) -> some View { content.animation(reducesMotion ? nil : animation, value: value) }
}

struct RoundButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textSize(17, weight: .medium)
            .foregroundStyle(Palette.text)
            .limitsTextSize()
            .frame(width: controlLength, height: controlLength)
            .raised(in: .circle, fill: configuration.isPressed ? Palette.selected : Palette.raised)
            .contentShape(.circle)
    }
}

/// The web app's terminal colours, from web/src/lib/terminal-themes.ts.
enum TerminalTheme {
    case dark, light

    var background: RGB { self == .dark ? RGB(0x111418) : RGB(0xfbfbfd) }
    var foreground: RGB { self == .dark ? RGB(0xcdd6e0) : RGB(0x1b1f24) }
    var selection: RGB { self == .dark ? RGB(0x3b82f6, opacity: 0.7) : RGB(0x79b8ff) }

    /// The sixteen that xterm.js starts with, in both of the web app's themes.
    static let ansi: [UInt32] = [
        0x2e3436, 0xcc0000, 0x4e9a06, 0xc4a000, 0x3465a4, 0x75507b, 0x06989a, 0xd3d7cf,
        0x555753, 0xef2929, 0x8ae234, 0xfce94f, 0x729fcf, 0xad7fa8, 0x34e2e2, 0xeeeeec,
    ]
}
