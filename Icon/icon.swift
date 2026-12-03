// Lightbox 的 App 图标：一张反转片（幻灯片片框）加一个「预览」风格的放大镜。
// 用 CoreGraphics 画出 1024×1024 的 PNG；Icon/make-icon.sh 会把它做成 Resources/AppIcon.icns。
// 用法：swift Icon/icon.swift 输出.png

import AppKit
import CoreGraphics

let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: cs, components: [r, g, b, a])! }
func hex(_ h: UInt32, _ a: CGFloat = 1) -> CGColor { rgb(CGFloat((h >> 16) & 255) / 255, CGFloat((h >> 8) & 255) / 255, CGFloat(h & 255) / 255, a) }

// macOS icon grid: 824×824 body centered, continuous-ish corner radius
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
func squircle(_ r: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil) }

func linear(_ ctx: CGContext, _ colors: [CGColor], _ from: CGPoint, _ to: CGPoint, locs: [CGFloat]? = nil) {
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func radial(_ ctx: CGContext, _ colors: [CGColor], _ c: CGPoint, _ r: CGFloat, locs: [CGFloat]? = nil) {
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
    ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [.drawsAfterEndLocation])
}
func clip(_ ctx: CGContext, _ p: CGPath, _ body: () -> Void) { ctx.saveGState(); ctx.addPath(p); ctx.clip(); body(); ctx.restoreGState() }

/// The icon body: drop shadow, background, glass rim highlight.
func iconBase(_ ctx: CGContext, bg: [CGColor], rim: CGFloat = 0.5) {
    let p = squircle(body, 186)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.35))
    ctx.addPath(p); ctx.setFillColor(bg.last!); ctx.fillPath()
    ctx.restoreGState()
    clip(ctx, p) { linear(ctx, bg, CGPoint(x: 512, y: 924), CGPoint(x: 512, y: 100)) }
}
func rimLight(_ ctx: CGContext, _ alpha: CGFloat = 0.55) {
    let p = squircle(body.insetBy(dx: 1.5, dy: 1.5), 185)
    ctx.saveGState()
    ctx.addPath(p); ctx.setLineWidth(3); ctx.replacePathWithStrokedPath(); ctx.clip()
    linear(ctx, [rgb(1, 1, 1, alpha), rgb(1, 1, 1, 0.05), rgb(1, 1, 1, alpha * 0.4)], CGPoint(x: 512, y: 924), CGPoint(x: 512, y: 100), locs: [0, 0.5, 1])
    ctx.restoreGState()
}

func render(_ name: String, _ draw: (CGContext) -> Void) {
    let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name))
}


/// A photographer's loupe seen from above, in the style of Preview's icon: a thick clear glass puck that
/// slightly magnifies what's under it, with a black eyepiece ring on top whose small lens magnifies a lot.
func loupe(_ ctx: CGContext, c: CGPoint, R: CGFloat, focus: CGPoint, content: (CGContext) -> Void) {
    let disc = CGRect(x: c.x - R, y: c.y - R, width: R * 2, height: R * 2)
    let discPath = CGPath(ellipseIn: disc, transform: nil)
    /// What's under the glass, magnified `z`× so that `src` appears at `dst`.
    func zoomed(_ z: CGFloat, around dst: CGPoint, from src: CGPoint? = nil) {
        let src = src ?? dst
        ctx.saveGState()
        ctx.translateBy(x: dst.x, y: dst.y); ctx.scaleBy(x: z, y: z); ctx.translateBy(x: -src.x, y: -src.y)
        content(ctx)
        ctx.restoreGState()
    }

    // 1. soft shadow of the puck on the icon
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -R * 0.1), blur: R * 0.28, color: rgb(0, 0, 0, 0.28))
    ctx.addPath(discPath); ctx.setFillColor(rgb(0.95, 0.96, 0.98)); ctx.fillPath()
    ctx.restoreGState()

    // 2. the glass: what's below, slightly magnified, with a faint milky tint and darker toward the edge
    clip(ctx, discPath) {
        ctx.setFillColor(rgb(0.95, 0.96, 0.98)); ctx.fill(disc)
        zoomed(1.12, around: c)
        ctx.setFillColor(rgb(1, 1, 1, 0.12)); ctx.fill(disc)
        radial(ctx, [rgb(1, 1, 1, 0), rgb(1, 1, 1, 0), rgb(0.7, 0.75, 0.85, 0.35)], c, R, locs: [0, 0.8, 1])
        // bright crescent inside the rim: thickest lower-right, tapering off toward the upper-left
        let crescent = CGMutablePath()
        crescent.addEllipse(in: disc.insetBy(dx: R * 0.05, dy: R * 0.05))
        let off = R * 0.1, r2 = R * 0.83
        crescent.addEllipse(in: CGRect(x: c.x - off - r2, y: c.y + off - r2, width: r2 * 2, height: r2 * 2))
        ctx.saveGState()
        ctx.addPath(crescent); ctx.clip(using: .evenOdd)
        ctx.setShadow(offset: .zero, blur: R * 0.06, color: rgb(1, 1, 1, 1))
        linear(ctx, [rgb(1, 1, 1, 0.95), rgb(1, 1, 1, 0.75), rgb(1, 1, 1, 0.2)], CGPoint(x: c.x + R * 0.7, y: c.y - R * 0.7), CGPoint(x: c.x - R * 0.5, y: c.y + R * 0.5), locs: [0, 0.5, 1])
        ctx.restoreGState()
        // faint highlight upper-left
        ctx.setStrokeColor(rgb(1, 1, 1, 0.5)); ctx.setLineWidth(R * 0.025); ctx.setLineCap(.round)
        ctx.addArc(center: c, radius: R * 0.93, startAngle: .pi * 0.62, endAngle: .pi * 1.05, clockwise: false)
        ctx.strokePath()
    }
    // 3. iridescent edge
    ctx.saveGState()
    ctx.addPath(CGPath(ellipseIn: disc.insetBy(dx: 1.5, dy: 1.5), transform: nil)); ctx.setLineWidth(4)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    linear(ctx, [hex(0x8FE3FF), hex(0xF3B6F0), hex(0xFFFFFF), hex(0x9FD8FF)], CGPoint(x: disc.minX, y: disc.maxY), CGPoint(x: disc.maxX, y: disc.minY), locs: [0, 0.4, 0.7, 1])
    ctx.restoreGState()

    // 4. black eyepiece ring (a torus), slightly up-left of the puck's center
    let e = CGPoint(x: c.x - R * 0.02, y: c.y + R * 0.02)
    let Ro = R * 0.69, Ri = R * 0.37
    let outerRect = CGRect(x: e.x - Ro, y: e.y - Ro, width: Ro * 2, height: Ro * 2)
    let innerRect = CGRect(x: e.x - Ri, y: e.y - Ri, width: Ri * 2, height: Ri * 2)
    let ring = CGMutablePath(); ring.addEllipse(in: outerRect); ring.addEllipse(in: innerRect)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -R * 0.05), blur: R * 0.12, color: rgb(0, 0, 0, 0.45))
    ctx.addPath(ring); ctx.setFillColor(hex(0x1A1A1C)); ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(ring); ctx.clip(using: .evenOdd)
    // rounded profile: dark at both edges, lighter on the crown
    let g = CGGradient(colorsSpace: cs, colors: [hex(0x0C0C0E), hex(0x3E3E42), hex(0x2A2A2D), hex(0x2E2E31), hex(0x0E0E10)] as CFArray,
                       locations: [0, 0.18, 0.5, 0.8, 1])!
    ctx.drawRadialGradient(g, startCenter: e, startRadius: Ri, endCenter: e, endRadius: Ro, options: [])
    // light from the top-left
    linear(ctx, [rgb(1, 1, 1, 0.16), rgb(1, 1, 1, 0), rgb(0, 0, 0, 0.25)], CGPoint(x: e.x - Ro, y: e.y + Ro), CGPoint(x: e.x + Ro, y: e.y - Ro))
    ctx.restoreGState()
    // thin bright lip around the inner hole and the outer edge
    ctx.setStrokeColor(rgb(1, 1, 1, 0.35)); ctx.setLineWidth(R * 0.018)
    ctx.strokeEllipse(in: innerRect.insetBy(dx: -R * 0.02, dy: -R * 0.02))
    ctx.setStrokeColor(rgb(1, 1, 1, 0.12)); ctx.setLineWidth(R * 0.012)
    ctx.strokeEllipse(in: outerRect.insetBy(dx: R * 0.012, dy: R * 0.012))


    // 5. the eyepiece lens: strongly magnified, slightly hazy, dark rim
    clip(ctx, CGPath(ellipseIn: innerRect, transform: nil)) {
        ctx.setFillColor(rgb(0.95, 0.95, 0.97)); ctx.fill(innerRect)
        zoomed(2.4, around: e, from: focus)
        ctx.setFillColor(rgb(1, 1, 1, 0.1)); ctx.fill(innerRect)
        radial(ctx, [rgb(0, 0, 0, 0), rgb(0, 0, 0, 0), rgb(0.1, 0.1, 0.15, 0.55)], e, Ri, locs: [0, 0.78, 1])
    }
}

/// Slide mount (反转片): white plastic frame, rounded window.
func mount(_ ctx: CGContext, center: CGPoint, size: CGFloat, angle: CGFloat) -> CGAffineTransform {
    let r = CGRect(x: -size / 2, y: -size / 2, width: size, height: size)
    let win = CGRect(x: -size * 0.37, y: -size * 0.255, width: size * 0.74, height: size * 0.51)
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y); ctx.rotate(by: angle * .pi / 180)
    let t = ctx.ctm
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0, 0, 0, 0.45))
    ctx.addPath(squircle(r, size * 0.07)); ctx.setFillColor(rgb(0.97, 0.97, 0.97)); ctx.fillPath()
    ctx.restoreGState()
    clip(ctx, squircle(r, size * 0.07)) {
        linear(ctx, [rgb(1, 1, 1), rgb(0.95, 0.95, 0.96), rgb(0.88, 0.89, 0.9)], CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.minY), locs: [0, 0.6, 1])
    }
    // embossed window bevel
    let winPath = squircle(win, size * 0.035)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 3, color: rgb(1, 1, 1, 0.9))
    ctx.addPath(squircle(win.insetBy(dx: -size * 0.012, dy: -size * 0.012), size * 0.045)); ctx.setFillColor(rgb(0.84, 0.85, 0.87)); ctx.fillPath()
    ctx.restoreGState()
    clip(ctx, winPath) { slidePhoto(ctx, win) }
    // inner shadow on the film edge
    clip(ctx, winPath) {
        ctx.addPath(CGPath(rect: win.insetBy(dx: -40, dy: -40), transform: nil)); ctx.addPath(winPath)
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: rgb(0, 0, 0, 0.45))
        ctx.setFillColor(rgb(0, 0, 0, 1)); ctx.fillPath(using: .evenOdd)
    }
    ctx.restoreGState()
    return t
}

/// The transparency itself: a rich dusk landscape (Ektachrome-ish colors).
func slidePhoto(_ ctx: CGContext, _ r: CGRect) {
    linear(ctx, [hex(0x2E3A8C), hex(0x8E5BB5), hex(0xFF8A6B), hex(0xFFD08A)], CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.midX, y: r.minY + r.height * 0.3), locs: [0, 0.35, 0.75, 1])
    radial(ctx, [rgb(1, 0.97, 0.85, 1), rgb(1, 0.85, 0.6, 0.6), rgb(1, 0.7, 0.5, 0)], CGPoint(x: r.minX + r.width * 0.64, y: r.minY + r.height * 0.42), r.width * 0.2, locs: [0, 0.35, 1])
    let hills: [(CGColor, CGFloat, CGFloat)] = [(hex(0x5B3A7A), 0.44, 0.2), (hex(0x3A2660), 0.32, 0.55), (hex(0x1F1840), 0.2, 0.85)]
    for (c, h0, phase) in hills {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + r.height * h0))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * (h0 - 0.05)),
                   control1: CGPoint(x: r.minX + r.width * phase * 0.6, y: r.minY + r.height * (h0 + 0.16)),
                   control2: CGPoint(x: r.minX + r.width * (0.4 + phase * 0.5), y: r.minY + r.height * (h0 - 0.14)))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.closeSubpath()
        ctx.addPath(p); ctx.setFillColor(c); ctx.fillPath()
    }
    // water reflection strip
    linear(ctx, [rgb(1, 0.8, 0.6, 0.0), rgb(1, 0.85, 0.65, 0.0)], CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.midX, y: r.minY + 10))
}

func renderIcon(_ name: String, bg: [CGColor], glow: CGColor) {
    render(name) { ctx in
        iconBase(ctx, bg: bg)
        clip(ctx, squircle(body, 186)) { radial(ctx, [glow, rgb(1, 1, 1, 0)], CGPoint(x: 512, y: 540), 460) }
        // 反转片微微向左倾斜，放在正中；放大镜压在右下角
        let center = CGPoint(x: 512, y: 512), size: CGFloat = 540, angle: CGFloat = -4
        _ = mount(ctx, center: center, size: size, angle: angle)
        loupe(ctx, c: CGPoint(x: 676, y: 399), R: 190, focus: CGPoint(x: 580, y: 481)) { ctx in   // 目镜里放大的是地平线上的余晖
            _ = mount(ctx, center: center, size: size, angle: angle)
        }
        rimLight(ctx, 0.35)
    }
}

let out = CommandLine.arguments.dropFirst().first ?? "AppIcon-1024.png"
renderIcon(out, bg: [hex(0xFFFFFF), hex(0xE6EAF0)], glow: rgb(1, 1, 1, 0.9))
