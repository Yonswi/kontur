import AppKit
import QuartzCore
import SwiftUI

enum MetroStationState: Equatable {
    case off, waiting, skipped, passed, failed

    fileprivate var description: String {
        switch self {
        case .off: L10n.text("Off", "Выключен")
        case .waiting: L10n.text("Checking", "Проверка")
        case .skipped: L10n.text("Not checked", "Без проверки")
        case .passed: L10n.text("Reachable", "Доступен")
        case .failed: L10n.text("No response", "Нет ответа")
        }
    }

    fileprivate var icon: String? {
        switch self {
        case .off: "minus"
        case .waiting: "ellipsis"
        case .skipped: nil
        case .passed: "checkmark"
        case .failed: "xmark"
        }
    }
}

struct MetroMap: View {
    let stations: [MetroStationState]
    let zapretOn: Bool
    let telegramOn: Bool
    let onStation: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    private final class Reveal: ObservableObject { @Published var drawn = false }
    @StateObject private var reveal = Reveal()

    private struct Inputs: Equatable {
        let stations: [MetroStationState]
        let zapretOn: Bool
        let telegramOn: Bool

        func enabled(_ line: Int) -> Bool { line == 0 ? zapretOn : telegramOn }
        func results(_ line: Int) -> ArraySlice<MetroStationState> { line == 0 ? stations[0..<3] : stations[3..<4] }
        func active(_ line: Int) -> Bool { enabled(line) && results(line).contains(.passed) }
    }

    private var inputs: Inputs { Inputs(stations: statuses, zapretOn: zapretOn, telegramOn: telegramOn) }

    private static let width: CGFloat = 320
    private static let height: CGFloat = 186
    private static let names = ["YouTube", "Media", "Discord", "DC2"]
    private static let zapretOrigin = CGPoint(x: 28, y: 46)
    private static let telegramOrigin = CGPoint(x: 28, y: 151)
    private static let destinations = [
        CGPoint(x: 109, y: 46), CGPoint(x: 203, y: 46),
        CGPoint(x: 278, y: 100), CGPoint(x: 217, y: 151)
    ]

    private var statuses: [MetroStationState] {
        (0..<4).map { stations.indices.contains($0) ? stations[$0] : .skipped }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                let dot = colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.12)
                context.fill(Self.grid, with: .color(dot))
            }.allowsHitTesting(false).accessibilityHidden(true)
            Canvas { context, _ in drawTracks(context) }
                .mask(alignment: .leading) {
                    Rectangle().scaleEffect(x: reveal.drawn || reduceMotion ? 1 : 0, anchor: .leading)
                }
                .onAppear {
                    withAnimation(reduceMotion ? nil : .timingCurve(0.33, 0, 0.3, 1, duration: 0.82).delay(0.08)) {
                        reveal.drawn = true
                    }
                }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            origin("Z", index: 0, enabled: zapretOn).position(Self.zapretOrigin)
            origin("T", index: 3, enabled: telegramOn).position(Self.telegramOrigin)
            ForEach(0..<4) { index in
                station(index).metroRise([0.16, 0.25, 0.36, 0.29][index])
            }
            Signals(inputs: inputs, reduced: reduceMotion, dark: colorScheme == .dark)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(width: Self.width, height: Self.height)
    }

    private func origin(_ label: String, index: Int, enabled: Bool) -> some View {
        Text(label)
            .font(.system(size: 12, weight: .bold, design: .monospaced))
            .foregroundStyle(MetroPalette.surface)
            .frame(width: 26, height: 26)
            .background((enabled ? lineColor(index) : Color.secondary).opacity(enabled ? 1 : 0.65), in: Circle())
            .accessibilityHidden(true)
    }

    private func station(_ index: Int) -> some View {
        let state = statuses[index]
        let origin = Self.destinations[index]
        let labelBelow = index == 2
        let hitCenter = CGPoint(x: origin.x, y: origin.y + (labelBelow ? 10 : -10))
        let color = stationColor(index, state)
        return Button {
            onStation(index)
        } label: {
            ZStack {
                Text(Self.names[index])
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(state == .failed ? Color.red : Color.primary)
                    .offset(y: labelBelow ? 12 : -12)
                ZStack {
                    Circle().fill(MetroPalette.surface)
                    Circle().strokeBorder(color, lineWidth: 2)
                    if let icon = state.icon {
                        Image(systemName: icon)
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(color)
                    } else {
                        Circle().strokeBorder(color, lineWidth: 1.2).frame(width: 5, height: 5)
                    }
                }
                .frame(width: 19, height: 19)
                .offset(y: labelBelow ? -10 : 10)
            }
            .frame(width: index == 2 ? 72 : 80, height: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(index == 3 ? "Telegram DC2" : Self.names[index])
        .accessibilityValue(state.description)
        .position(hitCenter)
    }

    private func lineColor(_ index: Int) -> Color {
        index == 3 ? MetroPalette.telegram : MetroPalette.zapret
    }

    private func stationColor(_ index: Int, _ status: MetroStationState) -> Color {
        switch status {
        case .passed: lineColor(index)
        case .waiting: .orange
        case .failed: .red
        case .off, .skipped: .secondary
        }
    }

    private func drawTracks(_ context: GraphicsContext) {

        for index in 0..<4 {
            drawTrack(context, path: Self.sections[index], state: statuses[index], index: index)
        }
        for index in [2, 3] {
            let path = Self.termini[index - 2]
            drawTrack(context, path: path.0, state: statuses[index], index: index)
            context.stroke(path.1, with: .color(.secondary.opacity(0.6)), lineWidth: 2.5)
        }
    }

    private func drawTrack(_ context: GraphicsContext, path: Path, state: MetroStationState, index: Int) {
        let routeActive = state == .passed || state == .failed
        let color = routeActive ? lineColor(index) : Color.secondary
        let opacity: Double
        let lineWidth: CGFloat
        let dash: [CGFloat]
        switch state {
        case .passed, .failed:
            opacity = 0.86
            lineWidth = 6.5
            dash = []
        case .waiting:
            opacity = 0.46
            lineWidth = 5
            dash = [3, 5]
        case .skipped:
            opacity = 0.30
            lineWidth = 4
            dash = [3, 5]
        case .off:
            opacity = 0.24
            lineWidth = 3
            dash = [3, 5]
        }

        // The three Zapret stations share the rail visually but retain independent results.
        // An unavailable station stays red even when later stations on that rail respond.
        context.stroke(path, with: .color(color.opacity(opacity)),
                       style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dash))
    }

    // Keep motion on the compositor. SwiftUI only supplies changes to the lines.
    private struct Signals: NSViewRepresentable {
        let inputs: Inputs
        let reduced: Bool
        let dark: Bool

        func makeNSView(context: Context) -> SignalView { SignalView(frame: .zero) }
        func updateNSView(_ view: SignalView, context: Context) {
            view.update(inputs, reduced: reduced, dark: dark)
        }
    }

    private final class SignalView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        private let lights = [CAGradientLayer(), CAGradientLayer()]
        private let rings = (0..<4).map { _ in CALayer() }
        private var previous: Inputs?
        private var hovered: Int?
        private var reduced = false
        private var previousDark: Bool?
        private var tracking: NSTrackingArea?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for (index, ring) in rings.enumerated() {
                ring.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
                ring.position = MetroMap.destinations[index]
                ring.cornerRadius = 10
                ring.borderWidth = 1.5
                ring.opacity = 0
                layer?.addSublayer(ring)
            }
            for light in lights {
                light.bounds = CGRect(x: 0, y: 0, width: 19, height: 19)
                light.type = .radial
                light.startPoint = CGPoint(x: 0.5, y: 0.5)
                light.endPoint = CGPoint(x: 1, y: 1)
                light.locations = [0, 0.28, 0.43, 0.51, 0.64, 1]
                light.opacity = 0
                layer?.addSublayer(light)
            }
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect,
                .mouseMoved, .mouseEnteredAndExited], owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseExited(with event: NSEvent) { hovered = nil }
        override func mouseMoved(with event: NSEvent) {
            guard !reduced, let previous else { return }
            let point = convert(event.locationInWindow, from: nil)
            let line = MetroMap.line(at: point)
            guard line != hovered else { return }
            hovered = line
            guard let line, previous.active(line), lights[line].animation(forKey: "ride") == nil else { return }
            ride(line, returning: false)
        }

        func update(_ next: Inputs, reduced: Bool, dark: Bool) {
            let appearanceChanged = previousDark != dark
            guard next != previous || reduced != self.reduced || appearanceChanged else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            self.reduced = reduced
            for i in lights.indices {
                let light = lights[i]
                let tint = i == 0 ? NSColor(srgbRed: 0.24, green: 0.76, blue: 0.59, alpha: 1)
                                  : NSColor(srgbRed: 0.32, green: 0.62, blue: 0.91, alpha: 1)
                if appearanceChanged {
                    let edge = tint.blended(withFraction: dark ? 0.36 : 0.5, of: .black) ?? tint
                    let center = tint.blended(withFraction: 0.76, of: .white) ?? .white
                    light.colors = [NSColor.white, center, tint, edge,
                                    tint.withAlphaComponent(0.17), tint.withAlphaComponent(0)].map(\.cgColor)
                }
                for index in next.results(i).indices {
                    let color: NSColor = next.stations[index] == .failed ? .systemRed : tint
                    rings[index].borderColor = color.cgColor
                    if reduced || !next.active(i) { rings[index].removeAllAnimations() }
                }
                if reduced {
                    light.removeAllAnimations()
                } else if next.active(i) {
                    if previous?.active(i) != true || previous?.results(i) != next.results(i) {
                        ride(i, returning: false, initial: previous == nil)
                    }
                } else if previous?.active(i) == true && !next.enabled(i) {
                    ride(i, returning: true)
                } else if next.enabled(i) && !next.results(i).contains(.waiting) {
                    light.removeAllAnimations()
                }
            }
            previous = next
            previousDark = dark
        }

        private func ride(_ i: Int, returning: Bool, initial: Bool = false) {
            let route = MetroMap.routes[i]
            let light = lights[i]
            let current = light.animation(forKey: "ride") == nil ? nil : light.presentation()
            let alpha = current?.opacity ?? 0
            let start = current.map { route.nearestFraction(to: $0.position) } ?? (returning ? 1 : 0)
            let indices = i == 0 ? [0, 1, 2] : [3]
            for index in indices { rings[index].removeAllAnimations() }

            // Distance along the rail is the only position coordinate. Each leg
            // decelerates to zero, dwells at the stop and starts again from rest.
            var time = initial ? (i == 0 ? 0.23 : 0.36) : 0.0
            var times = [0.0]
            var points = [NSValue(point: route.point(at: start))]
            var opacity = [Double(alpha)]
            var from = start
            if time > 0 {
                times.append(time)
                points.append(points[0])
                opacity.append(0)
            }
            let stops = returning ? Array(indices.reversed()) + [-1] : indices
            for index in stops {
                let to = index < 0 ? 0 : route.nearestFraction(to: MetroMap.destinations[index])
                guard returning ? to < from - 0.001 : to > from + 0.001 else { continue }
                let length = abs(to - from) * route.length
                let travel = max(0.18, length / (returning ? 165 : 116))
                let count = max(12, Int(ceil(travel * 90)))
                let startingAlpha = opacity.last ?? 0
                for step in 1...count {
                    let t = Double(step) / Double(count)
                    let eased = t * t * (3 - 2 * t)
                    points.append(NSValue(point: route.point(at: from + (to - from) * eased)))
                    times.append(time + t * travel)
                    let approach = index < 0 ? (1 - t) * 5 : 0.76 + (1 - t) * 2
                    opacity.append(min(1, startingAlpha + t * 4, approach))
                }
                time += travel
                from = to
                if index >= 0 {
                    arrival(index, after: time - 0.08)
                    time += returning ? 0.17 : 0.34
                    points.append(NSValue(point: MetroMap.destinations[index]))
                    times.append(time)
                    opacity.append(index == stops.last ? 0 : 0.65)
                }
            }
            guard points.count > 2 else { light.removeAllAnimations(); return }
            let keys = times.map { NSNumber(value: $0 / time) }
            let movement = CAKeyframeAnimation(keyPath: "position")
            movement.values = points
            movement.keyTimes = keys
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = opacity
            fade.keyTimes = keys
            let ride = CAAnimationGroup()
            movement.duration = time
            fade.duration = time
            ride.animations = [movement, fade]
            ride.duration = time
            light.add(ride, forKey: "ride")
        }

        private func arrival(_ index: Int, after delay: Double) {
            let ring = rings[index]
            let size = CABasicAnimation(keyPath: "transform.scale")
            size.fromValue = 0.91
            size.toValue = 1.68
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 0.85, 0.46, 0]
            fade.keyTimes = [0, 0.18, 0.58, 1]
            let pulse = CAAnimationGroup()
            pulse.duration = 0.52
            pulse.beginTime = ring.convertTime(CACurrentMediaTime(), from: nil) + delay
            size.duration = pulse.duration
            fade.duration = pulse.duration
            size.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pulse.animations = [size, fade]
            ring.add(pulse, forKey: "arrival")
        }
    }

    private static func line(at p: CGPoint) -> Int? {
        for (i, station) in destinations.enumerated() {
            if abs(p.x - station.x) <= 36 && abs(p.y - station.y - (i == 2 ? 10 : -10)) <= 21 {
                return i == 3 ? 1 : 0
            }
        }
        if p.x >= 278 && p.x <= 309 && abs(p.y - 100) < 11 { return 0 }
        if p.x >= 217 && p.x <= 309 && abs(p.y - 151) < 11 { return 1 }
        for (i, route) in routes.enumerated() {
            let near = route.point(at: route.nearestFraction(to: p))
            if hypot(p.x - near.x, p.y - near.y) <= 13 { return i }
        }
        return nil
    }

    private static let grid = Path { path in
        for x in stride(from: 6, to: Int(width), by: 12) {
            for y in stride(from: 6, to: Int(height), by: 12) {
                path.addEllipse(in: CGRect(x: CGFloat(x) - 0.65, y: CGFloat(y) - 0.65, width: 1.3, height: 1.3))
            }
        }
    }

    private static let sections = [
        line(zapretOrigin, destinations[0]),
        line(destinations[0], destinations[1]),
        Path {
            $0.move(to: destinations[1])
            $0.addLine(to: CGPoint(x: 210, y: 46))
            $0.addQuadCurve(to: CGPoint(x: 226, y: 53), control: CGPoint(x: 219, y: 46))
            $0.addLine(to: CGPoint(x: 266, y: 93))
            $0.addQuadCurve(to: destinations[2], control: CGPoint(x: 272, y: 99))
        },
        Path {
            $0.move(to: telegramOrigin)
            $0.addLine(to: CGPoint(x: 95, y: 151))
            $0.addQuadCurve(to: CGPoint(x: 111, y: 144), control: CGPoint(x: 104, y: 151))
            $0.addLine(to: CGPoint(x: 126, y: 129))
            $0.addQuadCurve(to: CGPoint(x: 140, y: 123), control: CGPoint(x: 132, y: 123))
            $0.addLine(to: CGPoint(x: 155, y: 123))
            $0.addQuadCurve(to: CGPoint(x: 170, y: 130), control: CGPoint(x: 163, y: 123))
            $0.addLine(to: CGPoint(x: 184, y: 144))
            $0.addQuadCurve(to: CGPoint(x: 199, y: 151), control: CGPoint(x: 191, y: 151))
            $0.addLine(to: destinations[3])
        }
    ]

    private static let termini = [
        (line(destinations[2], CGPoint(x: 307, y: 100)), line(CGPoint(x: 307, y: 91), CGPoint(x: 307, y: 109))),
        (line(destinations[3], CGPoint(x: 306, y: 151)), line(CGPoint(x: 306, y: 142), CGPoint(x: 306, y: 160)))
    ]

    private static let routes = [
        SampledRoute(Array(sections[0...2])),
        SampledRoute([sections[3]])
    ]

    private static func line(_ start: CGPoint, _ end: CGPoint) -> Path {
        Path { path in
            path.move(to: start)
            path.addLine(to: end)
        }
    }

    private struct SampledRoute {
        let points: [CGPoint]
        let distances: [CGFloat]
        var length: CGFloat { distances.last ?? 0 }

        init(_ sections: [Path]) {
            var points: [CGPoint] = []
            for section in sections {
                section.forEach { element in
                    switch element {
                    case let .move(to), let .line(to):
                        if points.last != to { points.append(to) }
                    case let .quadCurve(to, control):
                        guard let start = points.last else { return }
                        for step in 1...16 {
                            let t = CGFloat(step) / 16
                            let u = 1 - t
                            points.append(CGPoint(
                                x: u * u * start.x + 2 * u * t * control.x + t * t * to.x,
                                y: u * u * start.y + 2 * u * t * control.y + t * t * to.y
                            ))
                        }
                    case .curve, .closeSubpath:
                        break
                    }
                }
            }
            var distances: [CGFloat] = [0]
            for i in points.indices.dropFirst() {
                let p = points[i - 1]
                let q = points[i]
                distances.append(distances[i - 1] + hypot(q.x - p.x, q.y - p.y))
            }
            self.points = points
            self.distances = distances
        }

        func nearestFraction(to p: CGPoint) -> CGFloat {
            var best = CGFloat.infinity
            var found: CGFloat = 0
            for i in 1..<points.count {
                let a = points[i - 1], b = points[i]
                let dx = b.x - a.x, dy = b.y - a.y
                let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / (dx * dx + dy * dy)))
                let d = hypot(a.x + t * dx - p.x, a.y + t * dy - p.y)
                if d < best {
                    best = d
                    found = distances[i - 1] + t * (distances[i] - distances[i - 1])
                }
            }
            return found / length
        }

        func point(at fraction: Double) -> CGPoint {
            let distance = length * CGFloat(fraction)
            var lo = 1
            var hi = distances.count - 1
            while lo < hi {
                let mid = (lo + hi) / 2
                if distances[mid] < distance { lo = mid + 1 } else { hi = mid }
            }
            let blend = (distance - distances[lo - 1]) / (distances[lo] - distances[lo - 1])
            let start = points[lo - 1]
            let end = points[lo]
            return CGPoint(x: start.x + blend * (end.x - start.x), y: start.y + blend * (end.y - start.y))
        }
    }
}
