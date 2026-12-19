// 生成 App 图标：暖橙渐变圆角方块 + 白色光芒 + 环形用量刻度
// 用法：swift tools/make_icon.swift <输出 .iconset 目录>
import AppKit

let canvas: CGFloat = 1024
let tileInset: CGFloat = 100            // macOS 图标网格：824 的内容方块
let tileRadius: CGFloat = 185
let gaugeFraction: CGFloat = 0.7

func render(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)

    let tile = NSRect(x: tileInset, y: tileInset, width: canvas - tileInset * 2, height: canvas - tileInset * 2)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: tileRadius, yRadius: tileRadius)

    // 投影
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    NSColor.black.setFill(); tilePath.fill()
    ctx.restoreGState()

    // 渐变底
    NSGradient(colors: [NSColor(srgbRed: 0.93, green: 0.58, blue: 0.43, alpha: 1),
                        NSColor(srgbRed: 0.76, green: 0.33, blue: 0.22, alpha: 1)])!
        .draw(in: tilePath, angle: -90)
    // 顶部高光
    ctx.saveGState(); tilePath.addClip()
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
    ctx.restoreGState()

    let center = CGPoint(x: canvas / 2, y: canvas / 2)
    // 环形刻度：底轨 + 70% 的进度弧（从顶部顺时针）
    let ringRadius: CGFloat = 300, ringWidth: CGFloat = 46
    let track = NSBezierPath(); track.appendArc(withCenter: center, radius: ringRadius, startAngle: 0, endAngle: 360)
    track.lineWidth = ringWidth; NSColor.white.withAlphaComponent(0.22).setStroke(); track.stroke()
    let arc = NSBezierPath()
    arc.appendArc(withCenter: center, radius: ringRadius, startAngle: 90, endAngle: 90 - 360 * gaugeFraction, clockwise: true)
    arc.lineWidth = ringWidth; arc.lineCapStyle = .round; NSColor.white.setStroke(); arc.stroke()

    // 中心光芒
    let rays = 10, outer: CGFloat = 190, inner: CGFloat = 0
    let burst = NSBezierPath()
    for i in 0..<rays {
        let a = CGFloat(i) / CGFloat(rays) * 2 * .pi - .pi / 2
        let r = outer * (i % 2 == 0 ? 1.0 : 0.75)
        burst.move(to: CGPoint(x: center.x + cos(a) * inner, y: center.y + sin(a) * inner))
        burst.line(to: CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r))
    }
    burst.lineWidth = 44; burst.lineCapStyle = .round
    NSColor.white.setStroke(); burst.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(size: base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(size: base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
