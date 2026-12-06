// Vẽ icon app 1024x1024 (chạy trên máy Mac của GitHub khi biên dịch)
import Foundation
import CoreGraphics
import ImageIO

let size = 1024
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let colors = [CGColor(red: 0.16, green: 0.17, blue: 0.62, alpha: 1),
              CGColor(red: 0.42, green: 0.27, blue: 0.95, alpha: 1)] as CFArray
let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 1024, y: 1024), options: [])

ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.setLineJoin(.round)
ctx.setLineCap(.round)

// Khối lập phương
let c = CGPoint(x: 512, y: 500)
let r: CGFloat = 250
func p(_ deg: CGFloat) -> CGPoint {
    CGPoint(x: c.x + r * cos(deg * .pi / 180), y: c.y + r * sin(deg * .pi / 180))
}
ctx.setLineWidth(40)
let hex = [90, 150, 210, 270, 330, 30].map { p(CGFloat($0)) }
ctx.move(to: hex[0])
for q in hex.dropFirst() { ctx.addLine(to: q) }
ctx.closePath()
ctx.strokePath()
for deg in [150, 30, 270] {
    ctx.move(to: c)
    ctx.addLine(to: p(CGFloat(deg)))
}
ctx.strokePath()

// 4 góc khung quét
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.75))
ctx.setLineWidth(30)
let m: CGFloat = 130, L: CGFloat = 120
let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
    (m, m, 1, 1), (1024 - m, m, -1, 1), (m, 1024 - m, 1, -1), (1024 - m, 1024 - m, -1, -1)
]
for (x, y, dx, dy) in corners {
    ctx.move(to: CGPoint(x: x + dx * L, y: y))
    ctx.addLine(to: CGPoint(x: x, y: y))
    ctx.addLine(to: CGPoint(x: x, y: y + dy * L))
}
ctx.strokePath()

let img = ctx.makeImage()!
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
print("Icon: \(url.path)")
