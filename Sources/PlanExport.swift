import UIKit
import simd

// MARK: - PDF mặt bằng (A4 ngang, nét đen)

enum FloorPlanExporter {
    static func makePDF(_ s: RoomSummary, title: String, url: URL) throws {
        let page = CGRect(x: 0, y: 0, width: 842, height: 595)
        let renderer = UIGraphicsPDFRenderer(bounds: page)
        try renderer.writePDF(to: url) { ctx in
            ctx.beginPage()
            let cg = ctx.cgContext
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setLineWidth(1)
            cg.stroke(page.insetBy(dx: 20, dy: 20))

            drawText(title, at: CGPoint(x: 36, y: 32), size: 15, bold: true)

            let planRect = CGRect(x: 70, y: 90, width: 500, height: 440)
            let w = max(s.maxP.x - s.minP.x, 0.01)
            let h = max(s.maxP.y - s.minP.y, 0.01)
            let scale = min(Float(planRect.width) / w, Float(planRect.height) / h)
            let ox = planRect.midX - CGFloat(w * scale) / 2
            let oy = planRect.midY - CGFloat(h * scale) / 2
            func P(_ p: SIMD2<Float>) -> CGPoint {
                CGPoint(x: ox + CGFloat((p.x - s.minP.x) * scale),
                        y: oy + CGFloat((p.y - s.minP.y) * scale))
            }

            // Đồ vật
            for o in s.objects where o.corners.count == 4 {
                cg.beginPath()
                cg.move(to: P(o.corners[0]))
                for c in o.corners.dropFirst() { cg.addLine(to: P(c)) }
                cg.closePath()
                cg.setFillColor(UIColor(white: 0.92, alpha: 1).cgColor)
                cg.setStrokeColor(UIColor(white: 0.5, alpha: 1).cgColor)
                cg.setLineWidth(0.6)
                cg.drawPath(using: .fillStroke)
                let c = o.corners.reduce(SIMD2<Float>(0, 0), +) / 4
                drawCentered(o.name, at: P(c), size: 7, color: .darkGray, box: false)
            }

            // Tường
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setLineWidth(5)
            cg.setLineCap(.square)
            for g in s.walls { line(cg, P(g.a), P(g.b)) }

            // Cửa sổ: khoét trắng + 2 nét mảnh
            for g in s.windows {
                cg.setStrokeColor(UIColor.white.cgColor); cg.setLineWidth(5); cg.setLineCap(.butt)
                line(cg, P(g.a), P(g.b))
                cg.setStrokeColor(UIColor.black.cgColor); cg.setLineWidth(0.7)
                let n = s.outward(g)
                let off = CGFloat(1.8)
                let na = CGPoint(x: CGFloat(n.x) * off, y: CGFloat(n.y) * off)
                line(cg, P(g.a) + na, P(g.b) + na)
                line(cg, P(g.a) - na, P(g.b) - na)
            }
            // Cửa đi + ô trống
            for g in s.doors + s.openings {
                cg.setStrokeColor(UIColor.white.cgColor); cg.setLineWidth(5.5); cg.setLineCap(.butt)
                line(cg, P(g.a), P(g.b))
                cg.setStrokeColor(UIColor.black.cgColor); cg.setLineWidth(0.7)
                let n = s.outward(g)
                let a = P(g.a)
                let len = CGFloat(g.length * scale)
                let tip = CGPoint(x: a.x - CGFloat(n.x) * len, y: a.y - CGFloat(n.y) * len)
                line(cg, a, tip)
            }

            // Kích thước tường
            for (i, g) in s.walls.enumerated() {
                let n = s.outward(g)
                let m = P(g.mid)
                let pt = CGPoint(x: m.x + CGFloat(n.x) * 16, y: m.y + CGFloat(n.y) * 16)
                drawCentered("T\(i + 1): \(mmText(g.length))", at: pt, size: 8.5, color: .black, box: true)
            }

            // Bảng thông tin bên phải
            var y: CGFloat = 92
            let x: CGFloat = 610
            cg.setStrokeColor(UIColor.black.cgColor); cg.setLineWidth(0.8)
            cg.stroke(CGRect(x: x - 10, y: 80, width: 222, height: 470))
            func row(_ t: String, bold: Bool = false, size: CGFloat = 9) {
                drawText(t, at: CGPoint(x: x, y: y), size: size, bold: bold)
                y += size + 6
            }
            row("THÔNG SỐ", bold: true, size: 11)
            row("Chiều cao trần: \(mmText(s.height)) mm")
            row(String(format: "Diện tích sàn: %.2f m²", s.floorArea))
            row("Bao ngoài: \(mmText(s.maxP.x - s.minP.x)) × \(mmText(s.maxP.y - s.minP.y)) mm")
            y += 6
            row("TƯỜNG (mm)", bold: true, size: 10)
            for (i, g) in s.walls.enumerated() where y < 470 { row("T\(i + 1):  \(mmText(g.length))") }
            if !s.doors.isEmpty && y < 480 {
                y += 4
                row("CỬA ĐI (rộng, mm)", bold: true, size: 10)
                for (i, g) in s.doors.enumerated() where y < 500 { row("Cửa \(i + 1):  \(mmText(g.length))") }
            }
            drawText("Đơn vị: mm. Đo bằng LiDAR iPhone, sai số ~1–2 cm.",
                     at: CGPoint(x: x, y: 530), size: 7, bold: false)
        }
    }

    private static func line(_ cg: CGContext, _ a: CGPoint, _ b: CGPoint) {
        cg.beginPath(); cg.move(to: a); cg.addLine(to: b); cg.strokePath()
    }

    private static func attrs(_ size: CGFloat, bold: Bool, color: UIColor) -> [NSAttributedString.Key: Any] {
        [.font: bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size),
         .foregroundColor: color]
    }

    static func drawText(_ t: String, at p: CGPoint, size: CGFloat, bold: Bool) {
        (t as NSString).draw(at: p, withAttributes: attrs(size, bold: bold, color: .black))
    }

    static func drawCentered(_ t: String, at p: CGPoint, size: CGFloat, color: UIColor, box: Bool) {
        let a = attrs(size, bold: box, color: color)
        let sz = (t as NSString).size(withAttributes: a)
        let r = CGRect(x: p.x - sz.width / 2, y: p.y - sz.height / 2, width: sz.width, height: sz.height)
        if box {
            UIColor.white.setFill()
            UIBezierPath(rect: r.insetBy(dx: -2, dy: -1)).fill()
        }
        (t as NSString).draw(in: r, withAttributes: a)
    }
}

private func + (l: CGPoint, r: CGPoint) -> CGPoint { CGPoint(x: l.x + r.x, y: l.y + r.y) }
private func - (l: CGPoint, r: CGPoint) -> CGPoint { CGPoint(x: l.x - r.x, y: l.y - r.y) }

// MARK: - DXF (R12, đơn vị mm) để mở bằng AutoCAD

enum DXFExporter {
    static func make(_ s: RoomSummary, url: URL) throws {
        var out = "0\nSECTION\n2\nENTITIES\n"
        func X(_ p: SIMD2<Float>) -> String { String(format: "%.1f", (p.x - s.minP.x) * 1000) }
        func Y(_ p: SIMD2<Float>) -> String { String(format: "%.1f", -(p.y - s.minP.y) * 1000) }
        func line(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ layer: String) {
            out += "0\nLINE\n8\n\(layer)\n10\n\(X(a))\n20\n\(Y(a))\n30\n0.0\n11\n\(X(b))\n21\n\(Y(b))\n31\n0.0\n"
        }
        func text(_ t: String, _ p: SIMD2<Float>, _ height: Float, _ layer: String) {
            // canh giữa (72=1, 73=2)
            out += "0\nTEXT\n8\n\(layer)\n10\n\(X(p))\n20\n\(Y(p))\n30\n0.0\n40\n\(height)\n1\n\(t)\n72\n1\n73\n2\n11\n\(X(p))\n21\n\(Y(p))\n31\n0.0\n"
        }
        for g in s.walls { line(g.a, g.b, "WALL") }
        for g in s.doors { line(g.a, g.b, "DOOR") }
        for g in s.windows { line(g.a, g.b, "WINDOW") }
        for g in s.openings { line(g.a, g.b, "OPENING") }
        for o in s.objects where o.corners.count == 4 {
            for i in 0..<4 { line(o.corners[i], o.corners[(i + 1) % 4], "OBJECT") }
        }
        for (i, g) in s.walls.enumerated() {
            let p = g.mid + s.outward(g) * 0.25
            text("T\(i + 1) \(mmText(g.length))", p, 100, "DIM")
        }
        out += "0\nENDSEC\n0\nEOF\n"
        try out.write(to: url, atomically: true, encoding: .utf8)
    }
}
