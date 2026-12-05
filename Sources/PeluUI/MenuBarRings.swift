#if os(macOS)
import AppKit
import PeluCore
import SwiftUI

/// Menu bar glyph: one ring per provider. The outer ring is quota used (the
/// system accent colour, amber / coral when it runs high), the inner ring is
/// how far the window has run (soft white), and the provider letter sits in the
/// middle. Drawn lazily so the accent and `labelColor` follow the system.
public enum MenuBarRings {
    public struct Item: Equatable, Sendable {
        public let letter: String
        public let percent: Double?
        public let elapsed: Double?
        public let status: UsageStatus

        public init(metric: UsageMetric, now: Date = Date()) {
            letter = metric.provider.menuBarLetter
            percent = metric.usedPercent
            elapsed = metric.primaryWindowElapsed(at: now)
            status = metric.usedPercent == nil ? .unknown : UsageStatus.from(percent: metric.usedPercent)
        }
    }

    static let height: CGFloat = 18
    static let ringDiameter: CGFloat = 18
    static let gap: CGFloat = 4
    static let lineWidth: CGFloat = 2
    static let ringSpacing: CGFloat = 1

    /// Soft white on dark bars, so it sits behind the used ring; on a light
    /// bar white would vanish, so it takes a soft label colour there.
    static let elapsedColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .white.withAlphaComponent(0.55)
            : .black.withAlphaComponent(0.45)
    }

    /// Pelu 1.x colours: status teal / amber / coral outside, sky inside.
    static let classicElapsedColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(PeluTheme.sky)
            : NSColor(red: 34 / 255, green: 116 / 255, blue: 230 / 255, alpha: 1)
    }

    static func usedColor(_ status: UsageStatus, classic: Bool) -> NSColor {
        status == .normal && !classic ? .controlAccentColor : NSColor(status.tintColor)
    }

    /// `classic` draws the 1.x colours instead of the system accent.
    public static func image(items: [Item], classic: Bool = false) -> NSImage {
        let width = CGFloat(items.count) * ringDiameter + CGFloat(max(0, items.count - 1)) * gap
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            for (index, item) in items.enumerated() {
                let x = CGFloat(index) * (gap + ringDiameter)
                draw(item, classic: classic, in: NSRect(x: x, y: (height - ringDiameter) / 2, width: ringDiameter, height: ringDiameter))
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Pelu " + items.map { "\($0.letter) \(PercentFormatter.string(from: $0.percent))" }.joined(separator: "，")
        return image
    }

    private static func draw(_ item: Item, classic: Bool, in rect: NSRect) {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let track = NSColor.labelColor.withAlphaComponent(0.16)

        let outerRadius = rect.width / 2 - lineWidth / 2
        ring(center: center, radius: outerRadius, fraction: 1, color: track)
        if let percent = item.percent, percent.isFinite {
            ring(center: center, radius: outerRadius,
                 fraction: min(1, max(0, percent / 100)), color: usedColor(item.status, classic: classic))
        }

        let innerRadius = outerRadius - lineWidth - ringSpacing
        ring(center: center, radius: innerRadius, fraction: 1, color: track)
        if let elapsed = item.elapsed {
            ring(center: center, radius: innerRadius, fraction: elapsed, color: classic ? classicElapsedColor : elapsedColor)
        }

        let text = NSAttributedString(string: item.letter, attributes: [
            .font: NSFont.systemFont(ofSize: 7, weight: .heavy),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(item.percent == nil ? 0.45 : 1),
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
    }

    private static func ring(center: NSPoint, radius: CGFloat, fraction: Double, color: NSColor) {
        guard fraction > 0 else { return }
        let path = NSBezierPath()
        if fraction >= 1 {
            path.appendOval(in: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        } else {
            path.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * CGFloat(fraction), clockwise: true)
            path.lineCapStyle = .round
        }
        path.lineWidth = lineWidth
        color.setStroke()
        path.stroke()
    }
}
#endif
