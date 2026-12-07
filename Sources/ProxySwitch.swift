import AppKit
import QuartzCore

enum ProxySwitchPosition: Int {
    case off = 0, waiting = 1, on = 2

    var fraction: CGFloat { CGFloat(rawValue) / 2 }
}

final class ProxySwitchButton: NSButton {
    private let track = CALayer()
    private let thumb = CALayer()
    private var position: ProxySwitchPosition = .off
    private var failed = false

    override var isEnabled: Bool {
        didSet {
            render(animated: false)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = ""
        isBordered = false
        wantsLayer = true
        layer?.addSublayer(track)
        layer?.addSublayer(thumb)
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
    }

    required init?(coder: NSCoder) { nil }

    override var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: 1, dy: 2)
    }

    override func drawFocusRingMask() {
        let rail = bounds.insetBy(dx: 1, dy: 2)
        NSBezierPath(roundedRect: rail, xRadius: rail.height / 2, yRadius: rail.height / 2).fill()
    }

    override func layout() {
        super.layout()
        render(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        render(animated: false)
    }

    func show(_ position: ProxySwitchPosition, failed: Bool) {
        let changed = self.position != position || self.failed != failed
        self.position = position
        self.failed = failed
        setAccessibilityValue(NSNumber(value: position == .waiting ? 2 : position == .on ? 1 : 0))
        render(animated: changed && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func render(animated: Bool) {
        let rail = bounds.insetBy(dx: 1, dy: 2)
        let radius: CGFloat = 7
        let inset: CGFloat = 10
        let x = rail.minX + inset + max(0, rail.width - inset * 2) * position.fraction
        let color: NSColor = failed ? .systemRed : position == .waiting ? .systemOrange
            : position == .on ? .systemGreen : .secondaryLabelColor
        var trackBg: CGColor = NSColor.clear.cgColor
        var trackBorder: CGColor = NSColor.clear.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            trackBg = color.withAlphaComponent(position == .on ? 0.92 : position == .waiting ? 0.28 : 0.20).cgColor
            trackBorder = color.withAlphaComponent(failed || position == .waiting ? 0.85 : position == .on ? 0.15 : 0.14).cgColor
        }
        let from = thumb.presentation()?.position ?? thumb.position

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.opacity = isEnabled ? 1.0 : 0.42
        track.frame = rail
        track.cornerRadius = rail.height / 2
        track.backgroundColor = trackBg
        track.borderColor = trackBorder
        track.borderWidth = 1
        thumb.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        thumb.cornerRadius = radius
        thumb.position = CGPoint(x: x, y: rail.midY)
        thumb.backgroundColor = NSColor.white.cgColor
        thumb.shadowColor = NSColor.black.cgColor
        thumb.shadowOpacity = 0.24
        thumb.shadowRadius = 2.0
        thumb.shadowOffset = CGSize(width: 0, height: -0.5)
        CATransaction.commit()

        if animated && from != .zero && from != thumb.position {
            let motion = CABasicAnimation(keyPath: "position")
            motion.fromValue = NSValue(point: from)
            motion.toValue = NSValue(point: thumb.position)
            motion.duration = 0.18
            motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
            thumb.add(motion, forKey: "thumb-position")
        }
    }
}
