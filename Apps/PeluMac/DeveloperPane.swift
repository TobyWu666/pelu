import AppKit
import SwiftUI

/// Settings pane about the person who makes Pelu: a paper card whose lines
/// rise into the Pelu "p", tilting and rippling under the pointer.
struct DeveloperPane: View {
    static let githubURL = URL(string: "https://github.com/TobyWu666")!
    static let emailURL = URL(string: "mailto:mail@wutoby.com")!
    static let issuesURL = URL(string: "https://github.com/TobyWu666/pelu/issues")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("開發者")
                        .font(.largeTitle.weight(.bold))
                    Text("做出 Pelu 的人。")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                DeveloperCard()
                contact
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
    }

    private var contact: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("聯絡")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 8)
            VStack(spacing: 0) {
                ContactRow(title: "Email", detail: "mail@wutoby.com", url: Self.emailURL)
                Divider().padding(.leading, 18)
                ContactRow(title: "GitHub", detail: "github.com/TobyWu666", url: Self.githubURL)
                Divider().padding(.leading, 18)
                ContactRow(title: "問題與建議", detail: "在 GitHub 上公開回報", url: Self.issuesURL)
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
            }
        }
    }
}

private struct ContactRow: View {
    let title: String
    let detail: String
    let url: URL
    @State private var hovering = false

    var body: some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(hovering ? .primary : .tertiary)
                    .offset(x: hovering ? 2 : 0, y: hovering ? -2 : 0)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .background(hovering ? Color.primary.opacity(0.04) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

// MARK: - Card

private struct DeveloperCard: View {
    private static let paper = Color(red: 0.945, green: 0.941, blue: 0.925)
    private static let ink = Color(white: 0.07)
    private static let artHeight: CGFloat = 300

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pointer: CGPoint?
    @State private var lastPointer: CGPoint?
    @State private var pointerChanged = Date.distantPast
    @State private var appeared = Date()
    @State private var size: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            TimelineView(.animation(minimumInterval: 1.0 / 40, paused: reduceMotion)) { context in
                Canvas(rendersAsynchronously: true) { canvas, canvasSize in
                    ReliefArt.draw(
                        in: &canvas, size: canvasSize,
                        time: reduceMotion ? 0 : context.date.timeIntervalSince(appeared),
                        pointer: lastPointer,
                        pointerStrength: pointerStrength(at: context.date),
                        paper: Self.paper, ink: Self.ink
                    )
                }
            }
            .frame(height: Self.artHeight)

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("TobyWu")
                        .font(.system(size: 46, weight: .bold))
                        .tracking(-1.2)
                        .foregroundStyle(Self.ink)
                    Text("Pelu 的開發者")
                        .font(.title3)
                        .foregroundStyle(Self.ink.opacity(0.6))
                }
                Spacer()
                HandleButton(ink: Self.ink, paper: Self.paper)
            }
            .padding(.horizontal, 34)
            .padding(.top, 6)
            .padding(.bottom, 30)
        }
        .background(Self.paper)
        .overlay { glare }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(.white.opacity(0.6), lineWidth: 1)
        }
        .environment(\.colorScheme, .light)
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        .rotation3DEffect(.degrees(tilt.x), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
        .rotation3DEffect(.degrees(tilt.y), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
        .scaleEffect(pointer == nil ? 1 : 1.012)
        .shadow(color: .black.opacity(pointer == nil ? 0.18 : 0.28),
                radius: pointer == nil ? 14 : 26,
                x: -tilt.x * 1.4, y: 10 + tilt.y * 1.4)
        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: pointer)
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let location):
                if pointer == nil { pointerChanged = Date() }
                pointer = location
                lastPointer = location
            case .ended:
                pointer = nil
                pointerChanged = Date()
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Degrees around the y and x axes, leaning toward the pointer.
    private var tilt: (x: Double, y: Double) {
        guard let pointer, size.width > 0, size.height > 0 else { return (0, 0) }
        let dx = (pointer.x / size.width - 0.5) * 2
        let dy = (pointer.y / size.height - 0.5) * 2
        return (dx * (reduceMotion ? 0 : 7), -dy * (reduceMotion ? 0 : 7))
    }

    private func pointerStrength(at date: Date) -> Double {
        let since = date.timeIntervalSince(pointerChanged)
        return pointer != nil ? min(1, since / 0.35) : max(0, 1 - since / 0.6)
    }

    @ViewBuilder
    private var glare: some View {
        if let pointer {
            RadialGradient(colors: [.white.opacity(0.55), .white.opacity(0)],
                           center: UnitPoint(x: pointer.x / max(size.width, 1), y: pointer.y / max(size.height, 1)),
                           startRadius: 0, endRadius: max(size.width, 1) * 0.55)
                .blendMode(.softLight)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}

private struct HandleButton: View {
    let ink: Color
    let paper: Color
    @State private var hovering = false

    var body: some View {
        Button {
            NSWorkspace.shared.open(DeveloperPane.githubURL)
        } label: {
            HStack(spacing: 8) {
                Text("@TobyWu666")
                Image(systemName: "arrow.up.right")
                    .offset(x: hovering ? 2 : 0, y: hovering ? -2 : 0)
            }
            .font(.title3.weight(.semibold))
            .foregroundStyle(paper)
            .padding(.horizontal, 22)
            .padding(.vertical, 13)
            .background(ink, in: Capsule())
            .scaleEffect(hovering ? 1.04 : 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: hovering)
    }
}

// MARK: - Line relief

/// Horizontal lines lifted by a height map of the Pelu "p", drawn back to
/// front so raised lines hide the ones behind them.
private enum ReliefArt {
    static let lineCount = 44

    static func draw(in canvas: inout GraphicsContext, size: CGSize, time: Double,
                     pointer: CGPoint?, pointerStrength: Double, paper: Color, ink: Color) {
        let mask = ReliefMask.shared
        let spacing = size.height / CGFloat(lineCount + 3)
        let step: CGFloat = 3
        let rise = 1 - pow(1 - min(1, time / 1.4), 3)   // ease-out entrance
        let lift = spacing * 1.7 * rise
        let thin = ink.opacity(0.32)

        for line in 0..<lineCount {
            let baseY = spacing * CGFloat(line + 2)
            var points: [(CGPoint, Float)] = []
            points.reserveCapacity(Int(size.width / step) + 2)
            var x: CGFloat = 0
            while x <= size.width + step {
                // Keep the mask's 3:1 shape whatever the card's width.
                let height = mask.sample(x: 0.5 + (x - size.width / 2) / (size.height * 3), y: baseY / size.height)
                var y = baseY - CGFloat(height) * lift
                let phase = Double(line) * 0.33
                y += CGFloat(sin(Double(x) * 0.011 + time * 0.55 + phase)) * 1.6
                y += CGFloat(sin(Double(x) * 0.029 - time * 0.8 + phase * 0.6)) * 0.7
                if let pointer, pointerStrength > 0 {
                    let dx = Double(x - pointer.x), dy = Double(baseY - pointer.y)
                    let distance = (dx * dx + dy * dy).squareRoot()
                    let falloff = exp(-(distance * distance) / (2 * 75 * 75)) * pointerStrength
                    y -= CGFloat(falloff) * spacing * 1.1
                    y += CGFloat(sin(distance * 0.07 - time * 5) * falloff) * 2.2
                }
                points.append((CGPoint(x: x, y: y), height))
                x += step
            }

            var curve = Path()
            curve.move(to: points[0].0)
            for point in points.dropFirst() { curve.addLine(to: point.0) }

            var cover = curve
            cover.addLine(to: CGPoint(x: size.width + step, y: size.height))
            cover.addLine(to: CGPoint(x: 0, y: size.height))
            cover.closeSubpath()
            canvas.fill(cover, with: .color(paper))
            canvas.stroke(curve, with: .color(thin), lineWidth: 0.8)

            var bold = Path()
            var drawing = false
            for (point, height) in points {
                if height > 0.5 {
                    if drawing { bold.addLine(to: point) } else { bold.move(to: point); drawing = true }
                } else {
                    drawing = false
                }
            }
            canvas.stroke(bold, with: .color(ink), style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
        }
    }
}

/// The Pelu "p" as a soft height map (0…1), centered in a 3:1 frame.
private final class ReliefMask: @unchecked Sendable {
    static let shared = ReliefMask()

    private let width = 300
    private let height = 100
    private var values: [Float]

    private init() {
        values = Array(repeating: 0, count: width * height)
        guard let image = NSImage(named: "PeluSimpleLogo")?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        // The logo has generous padding: scale it so the "p" fills most of the height.
        let side = CGFloat(height) * 1.2
        context.draw(image, in: CGRect(x: (CGFloat(width) - side) / 2, y: (CGFloat(height) - side) / 2,
                                       width: side, height: side))
        guard let data = context.data else { return }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        // Only the alpha channel matters; the bitmap's first row is the top.
        for row in 0..<height {
            for column in 0..<width {
                values[row * width + column] = Float(bytes[(row * width + column) * 4 + 3]) / 255
            }
        }
        blur(radius: 2)
        blur(radius: 2)
    }

    func sample(x: CGFloat, y: CGFloat) -> Float {
        let fx = Float(x) * Float(width - 1), fy = Float(y) * Float(height - 1)
        guard fx >= 0, fy >= 0, fx < Float(width - 1), fy < Float(height - 1) else { return 0 }
        let x0 = Int(fx), y0 = Int(fy)
        let tx = fx - Float(x0), ty = fy - Float(y0)
        let a = values[y0 * width + x0], b = values[y0 * width + x0 + 1]
        let c = values[(y0 + 1) * width + x0], d = values[(y0 + 1) * width + x0 + 1]
        return (a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty
    }

    private func blur(radius: Int) {
        var horizontal = values
        for row in 0..<height {
            for column in 0..<width {
                var sum: Float = 0
                var count: Float = 0
                for k in -radius...radius where (0..<width).contains(column + k) {
                    sum += values[row * width + column + k]; count += 1
                }
                horizontal[row * width + column] = sum / count
            }
        }
        for row in 0..<height {
            for column in 0..<width {
                var sum: Float = 0
                var count: Float = 0
                for k in -radius...radius where (0..<height).contains(row + k) {
                    sum += horizontal[(row + k) * width + column]; count += 1
                }
                values[row * width + column] = sum / count
            }
        }
    }
}
