// 梅花转译 — 统一视觉系统（自适应浅色 / 深色外观）。
import AppKit
import SwiftUI

let plum = Color(nsColor: NSColor(name: nil) { appearance in
    let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return dark
        ? NSColor(red: 0.89, green: 0.33, blue: 0.45, alpha: 1.0)
        : NSColor(red: 0.73, green: 0.17, blue: 0.31, alpha: 1.0)
})

enum PlumTheme {
    static let accent = plum
    static let accentSoft = plum.opacity(0.12)
    static let accentBorder = plum.opacity(0.28)

    static let canvas = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark
            ? NSColor(red: 0.09, green: 0.09, blue: 0.105, alpha: 1.0)
            : NSColor(red: 0.965, green: 0.965, blue: 0.972, alpha: 1.0)
    })

    static let card = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark
            ? NSColor(red: 0.13, green: 0.13, blue: 0.148, alpha: 1.0)
            : NSColor(white: 1.0, alpha: 1.0)
    })

    static let well = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark
            ? NSColor(red: 0.075, green: 0.075, blue: 0.088, alpha: 1.0)
            : NSColor(red: 0.978, green: 0.978, blue: 0.985, alpha: 1.0)
    })

    static let line = Color.primary.opacity(0.085)
    static let strongLine = Color.primary.opacity(0.14)
    static let muted = Color(nsColor: .secondaryLabelColor)
}

/// Native macOS translucent sidebar surface.
struct SidebarSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct PlumCardModifier: ViewModifier {
    var padding: CGFloat = 16
    var radius: CGFloat = 14
    var tint: Color? = nil

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous).fill(PlumTheme.card)
                    if let tint {
                        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(tint)
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(PlumTheme.line, lineWidth: 1)
            )
    }
}

extension View {
    func plumCard(padding: CGFloat = 16, radius: CGFloat = 14, tint: Color? = nil) -> some View {
        modifier(PlumCardModifier(padding: padding, radius: radius, tint: tint))
    }

    func plumWell(padding: CGFloat = 10, radius: CGFloat = 10) -> some View {
        self
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(PlumTheme.well))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(PlumTheme.line, lineWidth: 1))
    }
}

struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(PlumTheme.line, lineWidth: 1))
    }
}

struct StatusDot: View {
    var color: Color
    var size: CGFloat = 7
    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
    }
}

struct StatusPill: View {
    let text: String
    let color: Color
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
            } else {
                StatusDot(color: color, size: 6)
            }
            Text(text).font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.13)))
    }
}

struct CommandChip: View {
    let phrase: String
    let key: String
    var body: some View {
        HStack(spacing: 4) {
            Text(phrase).font(.system(size: 10.5)).foregroundStyle(.secondary)
            Text(key)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(PlumTheme.line, lineWidth: 1))
    }
}

struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .tracking(1.1)
            .foregroundStyle(plum)
    }
}
