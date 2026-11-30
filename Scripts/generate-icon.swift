import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct GenerateIcon {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.count == 2 && args[0] == "--preview" {
            try renderPreviewSheet(to: URL(fileURLWithPath: args[1]))
            return
        }
        guard args.count == 1 else {
            fputs("Usage: generate-icon <output.iconset> | --preview <output.png>\n", stderr)
            exit(64)
        }
        let iconset = URL(fileURLWithPath: args[0], isDirectory: true)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

        let entries: [(String, Int)] = [
            ("icon_16x16.png", 16),
            ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32),
            ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128),
            ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512),
            ("icon_512x512@2x.png", 1024),
        ]
        for (filename, size) in entries {
            try KonturLogo.renderAppIconPNG(pixelSize: size, to: iconset.appendingPathComponent(filename))
        }
    }

    private static func renderPreviewSheet(to url: URL) throws {
        let width = 1040
        let height = 560
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: bitmapInfo
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }

        // Neutral light backdrop
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.95, 0.96, 0.98, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Large App Icon on the left (512x512 rendered crisply)
        ctx.saveGState()
        ctx.translateBy(x: 36, y: 24)
        KonturLogo.drawAppIcon(in: ctx, size: 512)
        ctx.restoreGState()

        // Right column: small Login Items 32x32 & 64x64 preview + Light/Dark menu bar pills
        // 1. Small icon tiles (32px, 64px, 128px)
        let tileCard = CGRect(x: 580, y: 310, width: 420, height: 200)
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!)
        ctx.addPath(CGPath(roundedRect: tileCard, cornerWidth: 18, cornerHeight: 18, transform: nil))
        ctx.fillPath()

        ctx.saveGState()
        ctx.translateBy(x: 610, y: 346)
        KonturLogo.drawAppIcon(in: ctx, size: 128)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.translateBy(x: 770, y: 378)
        KonturLogo.drawAppIcon(in: ctx, size: 64)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.translateBy(x: 874, y: 394)
        KonturLogo.drawAppIcon(in: ctx, size: 32)
        ctx.restoreGState()

        // 2. Light menu bar strip (top-right bottom area)
        let lightBar = CGRect(x: 580, y: 175, width: 420, height: 105)
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!)
        ctx.addPath(CGPath(roundedRect: lightBar, cornerWidth: 18, cornerHeight: 18, transform: nil))
        ctx.fillPath()

        for (index, barSize): (Int, CGFloat) in [(0, 36), (1, 48), (2, 64)] {
            ctx.saveGState()
            ctx.translateBy(x: 626 + CGFloat(index) * 120, y: 228 - barSize / 2)
            KonturLogo.drawMenuBarMark(in: ctx, size: barSize)
            ctx.restoreGState()
        }

        // 3. Dark menu bar strip
        let darkBar = CGRect(x: 580, y: 46, width: 420, height: 105)
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.11, 0.12, 0.15, 1])!)
        ctx.addPath(CGPath(roundedRect: darkBar, cornerWidth: 18, cornerHeight: 18, transform: nil))
        ctx.fillPath()

        // Render white template version via transparency layer / mask or offscreen alpha flip
        for (index, barSize): (Int, CGFloat) in [(0, 36), (1, 48), (2, 64)] {
            let px = Int(barSize)
            guard let tmp = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                                      bytesPerRow: px * 4, space: colorSpace, bitmapInfo: bitmapInfo) else { continue }
            KonturLogo.drawMenuBarMark(in: tmp, size: barSize)
            if let maskImg = tmp.makeImage() {
                let drawRect = CGRect(x: 626 + CGFloat(index) * 120, y: 98 - barSize / 2, width: barSize, height: barSize)
                ctx.saveGState()
                ctx.clip(to: drawRect, mask: maskImg)
                ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.94])!)
                ctx.fill(drawRect)
                ctx.restoreGState()
            }
        }

        guard let out = ctx.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, out, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
