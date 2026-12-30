import AppKit
import SwiftUI

/// Colors from the AgentSignal design. Change them here and every view follows.
enum Theme {
    // Each color has a light and a dark version (see Settings → Appearance).
    static let popoverBackground = Color(light: 0xF3F4F7, dark: 0x262C3A)
    static let card = Color(light: 0xFFFFFF, dark: 0x313848)
    static let cardRaised = Color(light: 0xF7F8FA, dark: 0x3A4256)
    static let cardSelected = Color(light: 0xE6E9EF, dark: 0x434B60)
    static let cardBorder = Color(light: 0xD8DCE4, dark: 0x434B60)
    static let needsYouCard = Color(light: 0xFFF6E0, dark: 0x3F475C)
    static let stoppedCard = Color(light: 0xECEEF2, dark: 0x252A37)
    static let chip = Color(light: 0xFFFFFF, dark: 0x141822).opacity(0.45)
    static let chipBorder = Color(light: 0xCBD1DC, dark: 0x4A5268)
    static let inset = Color(light: 0xEEF0F4, dark: 0x2B3142)        // the question box on a card
    static let selectedBorder = Color(light: 0x6B7280, dark: 0xC3C9D6)
    static let button = Color(light: 0xDDE1E8, dark: 0x555E75)
    /// Small buttons on glass: a visible grey in light mode, none needed in dark.
    static let pillTint = Color(light: 0x1C2230, dark: 0x000000).opacity(0.10)
    static let track = Color(light: 0xE2E5EB, dark: 0x1F2431)
    static let field = Color(light: 0xF5F6F9, dark: 0x1F2431)
    static let fieldBorder = Color(light: 0xCBD1DC, dark: 0x424A5F)

    // The main window's backdrop (see glassWash below).
    static let washBase = Color(light: 0xF4F5F8, dark: 0x121318)
    static let washTop = Color(light: 0xE3DDFF, dark: 0x2A2350)
    static let washBottom = Color(light: 0xD6EEF4, dark: 0x0F3A4A)

    static let text = Color(light: 0x1C2230, dark: 0xE8EAF0)
    static let secondaryText = Color(light: 0x5B6478, dark: 0xAAB2C4)
    static let cardDetail = Color(light: 0x3F4759, dark: 0xD0D5E0)   // the line under a session card's name

    static let amber = Color(light: 0xB45309, dark: 0xFBBF5B)
    static let amberStrong = Color(light: 0xD97706, dark: 0xF59E0B)
    static let blue = Color(light: 0x1D4ED8, dark: 0x8CBCFF)
    static let green = Color(light: 0x15803D, dark: 0x4ADE80)
    static let grey = Color(light: 0x6B7280, dark: 0xAAB2C4)
    static let red = Color(light: 0xBE123C, dark: 0xFF8A9A)

    static let dangerText = Color(light: 0xB91C1C, dark: 0xFFB4BF)
    static let dangerFill = Color(light: 0xFEE2E2, dark: 0x5B2630)
    static let goText = Color(light: 0x166534, dark: 0x9BE3BF)
    static let goFill = Color(light: 0xDCFCE7, dark: 0x1F4D3A)

    static let personal = Color(hex: 0x14B8A6)
    static let business = Color(hex: 0x7C5CFF)

    /// The soft fill behind a status (filter chips, project pills).
    static func fill(for status: SessionStatus?) -> Color {
        switch status {
        case .needsYou: Color(light: 0xFEF3C7, dark: 0x3A2F17)
        case .working, .starting: Color(light: 0xDBEAFE, dark: 0x1E2F4D)
        case .finished: Color(light: 0xDCFCE7, dark: 0x1D3326)
        case .stopped, .untracked: Color(light: 0xE5E7EB, dark: 0x2A2F3B)
        case nil: Color(light: 0xD1D5DE, dark: 0x4A5470)
        }
    }

    static func color(for status: SessionStatus) -> Color {
        switch status {
        case .needsYou: amber
        case .working, .starting: blue
        case .finished: green
        case .stopped, .untracked: grey
        }
    }

    static func symbol(for status: SessionStatus) -> String {
        switch status {
        case .needsYou: "exclamationmark.triangle.fill"
        case .working, .starting: "circle.fill"
        case .finished: "checkmark"
        case .stopped: "stop.fill"
        case .untracked: "cloud"
        }
    }

    static func usageColor(_ agent: AgentKind) -> Color {
        switch agent {
        case .claude: Color(hex: 0xD97757)
        case .codex: Color(light: 0x1C2230, dark: 0xE8EAF0)
        case .agy: Color(hex: 0x4F7CF7)
        case .opencode: Color(hex: 0x9AA3B8)
        }
    }
}

// MARK: Liquid Glass (macOS 26 and later)

extension View {
    /// A Liquid Glass surface on macOS 26 and later, lightly tinted. Before that, the flat design color.
    /// Glass itself takes no clicks, so its shape is set for them: without that, only the text or symbol on a button does.
    @ViewBuilder
    func glass(_ fallback: Color, tint: Color? = nil, cornerRadius: CGFloat = 12, interactive: Bool = false) -> some View {
        if #available(macOS 26, *) {
            glassEffect(Glass.regular.tint(tint).interactive(interactive), in: .rect(cornerRadius: cornerRadius))
                .contentShape(.rect(cornerRadius: cornerRadius))
        } else {
            background(fallback, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }

    /// The popover and details panel backdrop: translucent with a deep blue wash on macOS 26.
    @ViewBuilder
    func glassBackdrop() -> some View {
        if #available(macOS 26, *) {
            background {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    LinearGradient(colors: [Color(light: 0xF3F4F7, dark: 0x1B2133).opacity(0.55), Color(light: 0xE9ECF1, dark: 0x262C3A).opacity(0.8)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
        } else {
            background(Theme.popoverBackground)
        }
    }
}

extension View {
    /// The main window's backdrop: a soft violet and teal wash, so the glass and the table have something to show through.
    func glassWash() -> some View {
        background {
            ZStack {
                Theme.washBase
                RadialGradient(colors: [Theme.washTop, .clear], center: .topLeading, startRadius: 0, endRadius: 750)
                RadialGradient(colors: [Theme.washBottom, .clear], center: .bottomTrailing, startRadius: 0, endRadius: 750)
            }
            .ignoresSafeArea()
        }
    }
}

/// Settings → Appearance: Dark (the default), Light, or follow macOS.
enum Appearance {
    static func apply() {
        switch UserDefaults.standard.string(forKey: "appearance") ?? "dark" {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "system": NSApp.appearance = nil
        default: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

extension Color {
    /// A color with a light-mode and a dark-mode version; it follows the app's appearance.
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// A server's name without its domain ("login1.cluster.edu" is "login1"), at most 22 characters. Addresses stay whole.
func shortMachine(_ name: String) -> String {
    let parts = name.split(separator: ".")
    let isHostname = parts.count > 1 && !name.contains(" ") && Int(parts.last!) == nil
    let short = isHostname ? String(parts[0]) : name
    return short.count > 22 ? short.prefix(21) + "…" : short
}

/// "4m", "2h", "3d"
func shortAge(_ date: Date) -> String {
    let s = Int(Date().timeIntervalSince(date))
    if s < 60 { return "now" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h" }
    return "\(s / 86400)d"
}

/// Time until a date, a little more exact than shortAge: "45m", "1h 8m", "2d 3h".
func timeLeft(until date: Date, now: Date = Date()) -> String {
    let m = max(Int(date.timeIntervalSince(now)) / 60, 1)
    if m < 60 { return "\(m)m" }
    if m < 1440 { return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m" }
    return m / 60 % 24 == 0 ? "\(m / 1440)d" : "\(m / 1440)d \(m / 60 % 24)h"
}

/// When a usage card's numbers are from: "10:30 PM" today, otherwise "12/4 at 2:32 PM".
func asOfText(_ date: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = Calendar.current.isDateInToday(date) ? "h:mm a" : "M/d 'at' h:mm a"
    return f.string(from: date)
}

/// When a limit resets: "10:30 PM" today, otherwise "Fri 6 PM".
func resetText(_ date: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = Calendar.current.isDateInToday(date) ? "h:mm a" : "EEE h a"
    return f.string(from: date)
}

/// Shows the end of a long path and the full path on hover ("…/chapter-4/thesis-solver").
func tildePath(_ path: String) -> String {
    // macOS reports /tmp and /var as /private/tmp and /private/var.
    let path = path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    return path.hasPrefix(Paths.home) ? "~" + path.dropFirst(Paths.home.count) : path
}

extension View {
    /// Section and column titles: small, spaced capitals in the secondary colour. The same look as
    /// the table's column header (see TableHeader.swift), so every label in the window matches.
    /// Not for names of projects, folders or accounts: those keep their own capitals.
    func capsLabel() -> some View {
        font(.system(size: 10, weight: .semibold)).kerning(0.8).textCase(.uppercase).foregroundStyle(Theme.secondaryText)
    }
}
