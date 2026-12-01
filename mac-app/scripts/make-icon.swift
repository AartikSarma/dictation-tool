// make-icon.swift: draws the app icon, a white microphone on a blue
// rounded square, at every size an .iconset needs. Uses only CoreGraphics
// and ImageIO, so nothing extra to install.
//
//   swift scripts/make-icon.swift build/AppIcon.iconset
//   iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
//
// build-app.sh runs both steps.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws the icon on a 1024-point canvas (origin bottom left), scaled to `size` pixels.
func drawIcon(size: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(size) / 1024
    ctx.scaleBy(x: s, y: s)

    // The rounded square, inset like Apple's own icons, with a soft shadow.
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24,
                  color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.3))
    ctx.addPath(tile)
    ctx.setFillColor(CGColor(srgbRed: 0.17, green: 0.2, blue: 0.62, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    // Lighter indigo at the top, deeper blue at the bottom.
    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [
        CGColor(srgbRed: 0.40, green: 0.47, blue: 1.0, alpha: 1),
        CGColor(srgbRed: 0.17, green: 0.20, blue: 0.62, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // The microphone: a capsule, the cradle around it, a stem and a base.
    let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    ctx.setFillColor(white)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 412, y: 445, width: 200, height: 340),
                       cornerWidth: 100, cornerHeight: 100, transform: nil))
    ctx.fillPath()

    ctx.setStrokeColor(white)
    ctx.setLineWidth(44)
    ctx.setLineCap(.round)
    let cradle = CGMutablePath()
    cradle.move(to: CGPoint(x: 342, y: 600))
    cradle.addLine(to: CGPoint(x: 342, y: 535))
    cradle.addArc(center: CGPoint(x: 512, y: 535), radius: 170, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
    cradle.addLine(to: CGPoint(x: 682, y: 600))
    ctx.addPath(cradle)
    ctx.strokePath()

    ctx.move(to: CGPoint(x: 512, y: 365))
    ctx.addLine(to: CGPoint(x: 512, y: 265))
    ctx.move(to: CGPoint(x: 412, y: 265))
    ctx.addLine(to: CGPoint(x: 612, y: 265))
    ctx.strokePath()

    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("can't write \(url.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("can't write \(url.path)") }
}

let args = CommandLine.arguments
guard args.count == 2 else {
    print("usage: swift make-icon.swift <output.iconset>")
    exit(2)
}
let dir = URL(fileURLWithPath: args[1])
try? FileManager.default.removeItem(at: dir)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    writePNG(drawIcon(size: points), to: dir.appendingPathComponent("icon_\(points)x\(points).png"))
    writePNG(drawIcon(size: points * 2), to: dir.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
