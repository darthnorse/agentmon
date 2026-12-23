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
    static let text = RGB(0xf5f5f7).color
    static let secondaryText = RGB(0xa9a9b2).color
    static let divider = RGB(0x34343a).color
    static let ring = Color.white.opacity(0.09)
    static let code = RGB(0xafd7ff).color

    static let blocked = RGB(0xff6257).color
    static let working = RGB(0xffb938).color
    static let done = RGB(0x6aa8ff).color
    static let idle = RGB(0x77777f).color
}

/// The web app's terminal colours, from web/src/lib/terminal-themes.ts.
public enum TerminalTheme: String, CaseIterable, Sendable {
    case dark, light

    var background: RGB { self == .dark ? RGB(0x111418) : RGB(0xfbfbfd) }
    var foreground: RGB { self == .dark ? RGB(0xcdd6e0) : RGB(0x1b1f24) }
    var selection: RGB { self == .dark ? RGB(0x3b82f6, opacity: 0.7) : RGB(0x79b8ff) }
}
