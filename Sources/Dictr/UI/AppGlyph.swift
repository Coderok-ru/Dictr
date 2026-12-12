import AppKit
import QuartzCore

/// Глиф Dictr — буква D со столбиками голоса, как на иконке приложения (`Resources/AppIcon.icon`).
/// Координаты заданы на холсте иконки 1024×1024 (ось Y вниз).
enum AppGlyph {
    private static let bounds = CGRect(x: 280, y: 198, width: 542, height: 628)
    /// В строке меню столбики толще, чем на иконке, чтобы читаться при 18 pt.
    private static let bars: [CGRect] = [
        CGRect(x: 394, y: 427, width: 60, height: 170),
        CGRect(x: 500, y: 347, width: 60, height: 330),
        CGRect(x: 606, y: 397, width: 60, height: 230),
    ]

    private struct Mapping {
        let scale: CGFloat
        let origin: CGPoint

        init(into rect: CGRect) {
            scale = min(rect.width / AppGlyph.bounds.width, rect.height / AppGlyph.bounds.height)
            origin = CGPoint(
                x: rect.midX - AppGlyph.bounds.width * scale / 2,
                y: rect.midY + AppGlyph.bounds.height * scale / 2
            )
        }

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + (x - AppGlyph.bounds.minX) * scale, y: origin.y - (y - AppGlyph.bounds.minY) * scale)
        }

        func rect(_ canvas: CGRect) -> CGRect {
            let topLeft = point(canvas.minX, canvas.minY)
            return CGRect(x: topLeft.x, y: topLeft.y - canvas.height * scale, width: canvas.width * scale, height: canvas.height * scale)
        }
    }

    static func letter(in rect: CGRect) -> CGPath {
        let map = Mapping(into: rect)
        let path = CGMutablePath()
        path.move(to: map.point(318, 198))
        path.addLine(to: map.point(500, 198))
        path.addCurve(to: map.point(822, 512), control1: map.point(690, 198), control2: map.point(822, 340))
        path.addCurve(to: map.point(500, 826), control1: map.point(822, 684), control2: map.point(690, 826))
        path.addLine(to: map.point(318, 826))
        path.addQuadCurve(to: map.point(280, 788), control: map.point(280, 826))
        path.addLine(to: map.point(280, 236))
        path.addQuadCurve(to: map.point(318, 198), control: map.point(280, 198))
        path.closeSubpath()
        return path
    }

    static func voice(in rect: CGRect) -> CGPath {
        let map = Mapping(into: rect)
        let path = CGMutablePath()
        for bar in bars {
            let frame = map.rect(bar)
            path.addRoundedRect(in: frame, cornerWidth: frame.width / 2, cornerHeight: frame.width / 2)
        }
        return path
    }

    /// Шаблонная иконка 18×18 для строки меню.
    static func image(dimmed: Bool, badge: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: bounds.insetBy(dx: 1.5, dy: 1.5), context: context, ink: .black, strength: dimmed ? 0.45 : 1)
            if badge {
                let center = CGPoint(x: bounds.maxX - 3.5, y: bounds.minY + 3.5)
                context.setBlendMode(.clear)
                context.fillEllipse(in: CGRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9))
                context.setBlendMode(.normal)
                context.setFillColor(NSColor.black.cgColor)
                context.fillEllipse(in: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6))
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Рисует D и вырезает в ней столбики голоса.
    static func draw(in rect: CGRect, context: CGContext, ink: NSColor, strength: CGFloat = 1) {
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(ink.withAlphaComponent(strength).cgColor)
        context.addPath(letter(in: rect))
        context.fillPath()
        context.setBlendMode(.clear)
        context.addPath(voice(in: rect))
        context.fillPath()
        context.endTransparencyLayer()
        context.restoreGState()
    }
}

/// Анимация значка в строке меню: столбики во время записи и бегущие точки во время загрузки модели.
@MainActor
final class StatusIconMotion {
    enum Mode: Equatable {
        case still
        case working
        case recording
    }

    private let host = CALayer()
    private var mode = Mode.still
    private var ink = NSColor.black
    private var watch: NSKeyValueObservation?

    static func empty() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in true }
        image.isTemplate = true
        return image
    }

    private func attach(_ button: NSStatusBarButton) {
        button.wantsLayer = true
        guard host.superlayer == nil, let layer = button.layer else { return }
        layer.masksToBounds = false
        host.frame = layer.bounds
        layer.addSublayer(host)
        watch = button.observe(\.effectiveAppearance) { [weak self, weak button] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let button else { return }
                    let mode = self.mode
                    self.mode = .still
                    self.set(mode, button)
                }
            }
        }
    }

    func set(_ next: Mode, _ button: NSStatusBarButton) {
        attach(button)
        let dark = button.effectiveAppearance
            .bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark])
            .map { $0 == .darkAqua || $0 == .vibrantDark } ?? false
        let color = dark ? NSColor.white : NSColor.black
        guard next != mode || color != ink else { return }
        mode = next
        ink = color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.frame = button.layer?.bounds ?? host.frame
        host.sublayers?.forEach { $0.removeFromSuperlayer() }
        let center = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
        switch next {
        case .still:
            break
        case .working:
            let radius: CGFloat = 9.5
            let path = CGMutablePath()
            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            for (index, look) in [(3.0, 1.0), (2.4, 0.5), (1.8, 0.25)].enumerated() {
                let dot = CALayer()
                dot.bounds = CGRect(x: 0, y: 0, width: look.0, height: look.0)
                dot.cornerRadius = look.0 / 2
                dot.backgroundColor = color.cgColor
                dot.opacity = Float(look.1)
                dot.position = CGPoint(x: center.x + radius, y: center.y)
                host.addSublayer(dot)
                let orbit = CAKeyframeAnimation(keyPath: "position")
                orbit.path = path
                orbit.calculationMode = .paced
                orbit.duration = 1.3
                orbit.repeatCount = .infinity
                orbit.isRemovedOnCompletion = false
                orbit.timeOffset = 1.3 - Double(index) * 0.075
                dot.add(orbit, forKey: "orbit")
            }
        case .recording:
            let heights: [[CGFloat]] = [[4, 11, 6, 9, 4], [9, 4, 12, 5, 9], [5, 12, 4, 10, 5], [10, 5, 8, 4, 10]]
            let durations = [0.62, 0.74, 0.56, 0.68]
            for index in 0 ..< 4 {
                let bar = CALayer()
                bar.bounds = CGRect(x: 0, y: 0, width: 2, height: heights[index][0])
                bar.cornerRadius = 1
                bar.backgroundColor = color.cgColor
                bar.position = CGPoint(x: center.x - 6 + CGFloat(index) * 4, y: center.y)
                host.addSublayer(bar)
                let wave = CAKeyframeAnimation(keyPath: "bounds.size.height")
                wave.values = heights[index]
                wave.duration = durations[index]
                wave.repeatCount = .infinity
                wave.isRemovedOnCompletion = false
                wave.timingFunctions = Array(
                    repeating: CAMediaTimingFunction(name: .easeInEaseOut),
                    count: heights[index].count - 1
                )
                bar.add(wave, forKey: "wave")
            }
        }
        CATransaction.commit()
    }
}
