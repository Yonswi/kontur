import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum KonturLogo {
    nonisolated static func drawAppIcon(in ctx: CGContext, size: CGFloat) {
        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let tileInset = size * 0.098
        let tileRect = CGRect(x: tileInset, y: tileInset,
                              width: size - tileInset * 2,
                              height: size - tileInset * 2)
        let cornerRadius = tileRect.width * 0.225
        let tilePath = CGPath(roundedRect: tileRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        // Subtle native macOS squircle drop shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.014),
                      blur: size * 0.03,
                      color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.34])!)
        ctx.addPath(tilePath)
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.067, 0.075, 0.094, 1])!)
        ctx.fillPath()
        ctx.restoreGState()

        // Clip to squircle tile
        ctx.saveGState()
        ctx.addPath(tilePath)
        ctx.clip()

        // Matte obsidian studio backdrop (#111318 bottom -> #1B1F27 top)
        let bgColors = [
            CGColor(colorSpace: colorSpace, components: [0.067, 0.075, 0.094, 1])!,
            CGColor(colorSpace: colorSpace, components: [0.106, 0.122, 0.153, 1])!,
        ] as CFArray
        if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                bgGrad,
                start: CGPoint(x: tileRect.midX, y: tileRect.minY),
                end: CGPoint(x: tileRect.midX, y: tileRect.maxY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Razor-thin top hairline rim
        let borderInset = max(0.75, size * 0.004)
        let innerRect = tileRect.insetBy(dx: borderInset, dy: borderInset)
        let innerRadius = max(2, cornerRadius - borderInset)
        let innerPath = CGPath(roundedRect: innerRect, cornerWidth: innerRadius, cornerHeight: innerRadius, transform: nil)
        ctx.saveGState()
        ctx.addPath(innerPath)
        ctx.setLineWidth(max(1.0, size * 0.006))
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        let rimColors = [
            CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.02])!,
            CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.12])!,
        ] as CFArray
        if let rimGrad = CGGradient(colorsSpace: colorSpace, colors: rimColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                rimGrad,
                start: CGPoint(x: tileRect.midX, y: tileRect.minY),
                end: CGPoint(x: tileRect.midX, y: tileRect.maxY),
                options: []
            )
        }
        ctx.restoreGState()

        // Symmetric monochrome white Split-K mark, dead-centered in tile
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!)
        drawSplitK(
            in: ctx,
            center: CGPoint(x: tileRect.midX, y: tileRect.midY),
            halfHeight: tileRect.width * 0.255,
            totalWidth: tileRect.width * 0.48,
            barWidth: tileRect.width * 0.112,
            gap: tileRect.width * 0.052,
            armCapWidth: tileRect.width * 0.142,
            barCornerRadius: tileRect.width * 0.022,
            chevronCornerRadius: tileRect.width * 0.016
        )

        ctx.restoreGState() // tile clip
        ctx.restoreGState()
    }

    nonisolated static func drawMenuBarMark(in ctx: CGContext, size: CGFloat) {
        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0, 0, 0, 1])!)
        drawSplitK(
            in: ctx,
            center: CGPoint(x: size * 0.5, y: size * 0.5),
            halfHeight: size * 0.36,
            totalWidth: size * 0.68,
            barWidth: size * 0.16,
            gap: size * 0.072,
            armCapWidth: size * 0.205,
            barCornerRadius: size * 0.024,
            chevronCornerRadius: size * 0.018
        )

        ctx.restoreGState()
    }

    private nonisolated static func drawSplitK(
        in ctx: CGContext,
        center: CGPoint,
        halfHeight hh: CGFloat,
        totalWidth totalW: CGFloat,
        barWidth t: CGFloat,
        gap: CGFloat,
        armCapWidth armCapW: CGFloat,
        barCornerRadius barR: CGFloat,
        chevronCornerRadius chevR: CGFloat
    ) {
        let leftX = center.x - totalW * 0.5
        let rightX = center.x + totalW * 0.5
        let topY = center.y + hh
        let bottomY = center.y - hh

        // 1. Left vertical pillar
        let barRect = CGRect(x: leftX, y: bottomY, width: t, height: hh * 2)
        ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: barR, cornerHeight: barR, transform: nil))
        ctx.fillPath()

        // 2. Right symmetric chevron (<), exact mirror across y = center.y
        let apexX = leftX + t + gap
        let vertices = [
            CGPoint(x: apexX, y: center.y),
            CGPoint(x: rightX - armCapW, y: topY),
            CGPoint(x: rightX, y: topY),
            CGPoint(x: apexX + armCapW, y: center.y),
            CGPoint(x: rightX, y: bottomY),
            CGPoint(x: rightX - armCapW, y: bottomY),
        ]
        ctx.addPath(roundedPolygonPath(vertices: vertices, radius: chevR))
        ctx.fillPath()
    }

    private nonisolated static func roundedPolygonPath(vertices: [CGPoint], radius: CGFloat) -> CGPath {
        let p = CGMutablePath()
        guard vertices.count >= 3 else { return p }
        let last = vertices[vertices.count - 1]
        let first = vertices[0]
        p.move(to: CGPoint(x: (last.x + first.x) * 0.5, y: (last.y + first.y) * 0.5))
        for i in vertices.indices {
            let current = vertices[i]
            let next = vertices[(i + 1) % vertices.count]
            p.addArc(tangent1End: current, tangent2End: next, radius: radius)
        }
        p.closeSubpath()
        return p
    }

    @MainActor
    static func menuBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            drawMenuBarMark(in: ctx, size: min(rect.width, rect.height))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Kontur"
        return image
    }

    @MainActor private static var iconCache: [CGFloat: NSImage] = [:]

    @MainActor
    static func appIcon(size: CGFloat = 256) -> NSImage {
        if let cached = iconCache[size] { return cached }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            drawAppIcon(in: ctx, size: min(rect.width, rect.height))
            return true
        }
        iconCache[size] = image
        return image
    }

    nonisolated static func renderAppIconPNG(pixelSize: Int, to url: URL) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: pixelSize * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        drawAppIcon(in: ctx, size: CGFloat(pixelSize))
        guard let image = ctx.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

struct KonturIconView: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: KonturLogo.appIcon(size: size * 2))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
