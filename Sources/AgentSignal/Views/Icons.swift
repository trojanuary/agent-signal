import SwiftUI

/// Agent icons drawn after each product's mark (same shapes as in the design), with the
/// Personal/Business badge in the corner.
struct AgentIcon: View {
    let agent: AgentKind
    var runsIn: RunsIn = .other
    var account: Account?
    var size: CGFloat = 24

    var body: some View {
        mark
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if let account { AccountBadge(business: account.isBusiness).frame(width: size * 0.55, height: size * 0.55).offset(x: 4, y: 4) }
            }
            .help("\(agent.displayName)\(runsIn == .claudeApp ? " app" : "")\(account.map { ", \($0.label) account" } ?? "")")
    }

    @ViewBuilder private var mark: some View {
        switch agent {
        case .claude:
            // Claude Code: dark tile, orange burst. Claude app: orange tile, white burst.
            let isApp = runsIn == .claudeApp
            Canvas { ctx, sz in
                let s = sz.width / 24
                ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: sz), cornerRadius: 6 * s), with: .color(isApp ? Color(hex: 0xD97757) : Color(hex: 0x1A1A1A)))
                var burst = Path()
                for i in 0..<8 {
                    let a = Double(i) * .pi / 4 + .pi / 8
                    burst.move(to: CGPoint(x: (12 + cos(a) * 2.2) * s, y: (12 + sin(a) * 2.2) * s))
                    burst.addLine(to: CGPoint(x: (12 + cos(a) * 8.6) * s, y: (12 + sin(a) * 8.6) * s))
                }
                ctx.stroke(burst, with: .color(isApp ? .white : Color(hex: 0xD97757)), style: StrokeStyle(lineWidth: 2.4 * s, lineCap: .round))
            }
        case .codex:
            // Codex: black tile with three crossed ellipses.
            Canvas { ctx, sz in
                let s = sz.width / 24
                ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: sz), cornerRadius: 6 * s), with: .color(.black))
                for angle in [0.0, 60, 120] {
                    var p = Path(ellipseIn: CGRect(x: 4.4 * s, y: 8.4 * s, width: 15.2 * s, height: 7.2 * s))
                    p = p.applying(CGAffineTransform(translationX: -12 * s, y: -12 * s)
                        .concatenating(CGAffineTransform(rotationAngle: angle * .pi / 180))
                        .concatenating(CGAffineTransform(translationX: 12 * s, y: 12 * s)))
                    ctx.stroke(p, with: .color(.white), lineWidth: 1.7 * s)
                }
            }
        case .agy:
            // Antigravity: white tile with the rainbow arch.
            Canvas { ctx, sz in
                let s = sz.width / 24
                let tile = Path(roundedRect: CGRect(origin: .zero, size: sz).insetBy(dx: 0.5, dy: 0.5), cornerRadius: 6 * s)
                ctx.fill(tile, with: .color(.white))
                ctx.stroke(tile, with: .color(.black.opacity(0.15)), lineWidth: 1)   // edge, so it shows on white
                var arch = Path()
                arch.move(to: CGPoint(x: 5.5 * s, y: 19 * s))
                arch.addCurve(to: CGPoint(x: 12 * s, y: 5 * s), control1: CGPoint(x: 5.5 * s, y: 10 * s), control2: CGPoint(x: 8.5 * s, y: 5 * s))
                arch.addCurve(to: CGPoint(x: 18.5 * s, y: 19 * s), control1: CGPoint(x: 15.5 * s, y: 5 * s), control2: CGPoint(x: 18.5 * s, y: 10 * s))
                let gradient = Gradient(colors: [Color(hex: 0x4285F4), Color(hex: 0x34A853), Color(hex: 0xFBBC04), Color(hex: 0xEA4335)])
                ctx.stroke(arch, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: sz.height), endPoint: CGPoint(x: sz.width, y: 0)),
                           style: StrokeStyle(lineWidth: 3.6 * s, lineCap: .round))
            }
        case .opencode:
            // opencode: black tile, square outline with a filled bar.
            Canvas { ctx, sz in
                let s = sz.width / 24
                ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: sz), cornerRadius: 6 * s), with: .color(Color(hex: 0x0B0B0B)))
                ctx.stroke(Path(CGRect(x: 6 * s, y: 6 * s, width: 12 * s, height: 12 * s)), with: .color(.white), lineWidth: 2.6 * s)
                ctx.fill(Path(CGRect(x: 10 * s, y: 10 * s, width: 4 * s, height: 8 * s)), with: .color(.white))
            }
        }
    }
}

struct AccountBadge: View {
    let business: Bool
    var body: some View {
        ZStack {
            Circle().fill(business ? Theme.business : Theme.personal)
            Circle().stroke(Color(hex: 0x1C2230), lineWidth: 1.5)
            Image(systemName: business ? "briefcase.fill" : "person.fill")
                .resizable().scaledToFit().padding(3).foregroundStyle(.white)
        }
    }
}

/// Laptop, desktop or server glyph for a machine name.
func machineSymbol(_ name: String) -> String {
    let n = name.lowercased()
    if n == "cloud" { return "cloud" }
    if n == "another computer" { return "desktopcomputer" }
    if ["ssh", "hpc", "login", "server", "gpu", "box", "node", "cluster"].contains(where: n.contains) { return "server.rack" }
    if n.contains("studio") || n.contains("mini") || n.contains("imac") { return "desktopcomputer" }
    return "laptopcomputer"
}
