import UIKit
import RoomPlan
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

// MARK: - Sơ đồ tầng từ lưới quét không gian (cắt ngang ở độ cao 0,4–1,8 m)

enum MeshPlanExporter {
    static func makePDF(_ mesh: ColoredMesh, title: String, url: URL) throws {
        let nf = mesh.indices.count / 3
        guard nf > 0 else { return }
        var floorYs: [Float] = []
        var minY: Float = .greatestFiniteMagnitude
        var maxY: Float = -.greatestFiniteMagnitude
        var angHist = [Float](repeating: 0, count: 90)
        var wallPts: [SIMD3<Float>] = []
        wallPts.reserveCapacity(nf)
        for f in 0..<nf {
            let p0 = mesh.positions[Int(mesh.indices[f * 3])]
            let p1 = mesh.positions[Int(mesh.indices[f * 3 + 1])]
            let p2 = mesh.positions[Int(mesh.indices[f * 3 + 2])]
            minY = min(minY, p0.y); maxY = max(maxY, p0.y)
            var n = simd_cross(p1 - p0, p2 - p0)
            let len = simd_length(n)
            if len <= 0 { continue }
            n /= len
            let area = len / 2
            if abs(n.y) > 0.9 {
                floorYs.append(min(p0.y, min(p1.y, p2.y)))
            } else if abs(n.y) < 0.3 {
                var a = atan2(n.z, n.x) * 180 / Float.pi
                a = (a + 360).truncatingRemainder(dividingBy: 90)
                angHist[min(89, max(0, Int(a)))] += area
                wallPts.append(p0); wallPts.append(p1); wallPts.append(p2)
            }
        }
        floorYs.sort()
        let floorY = floorYs.isEmpty ? minY : floorYs[Int(Float(floorYs.count - 1) * 0.05)]
        var bestBin = 0
        for i in 0..<90 where angHist[i] > angHist[bestBin] { bestBin = i }
        let ang = -Float(bestBin) * Float.pi / 180
        let c = cos(ang), s = sin(ang)
        let cell: Float = 0.025
        var cells: [SIMD2<Int32>: Int] = [:]
        for p in wallPts where p.y > floorY + 0.4 && p.y < floorY + 1.8 {
            let x = c * p.x - s * p.z
            let z = s * p.x + c * p.z
            let key = SIMD2<Int32>(Int32((x / cell).rounded(.down)), Int32((z / cell).rounded(.down)))
            cells[key, default: 0] += 1
        }
        let occ = cells.filter { $0.value >= 2 }.map { $0.key }
        guard let first = occ.first else { return }
        var mn = first, mx = first
        for k in occ { mn = simd_min(mn, k); mx = simd_max(mx, k) }
        let widthM = Float(mx.x - mn.x + 1) * cell
        let depthM = Float(mx.y - mn.y + 1) * cell
        let heightM = maxY - floorY

        let page = CGRect(x: 0, y: 0, width: 842, height: 595)
        let renderer = UIGraphicsPDFRenderer(bounds: page)
        try renderer.writePDF(to: url) { ctx in
            ctx.beginPage()
            let cg = ctx.cgContext
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setLineWidth(1)
            cg.stroke(page.insetBy(dx: 20, dy: 20))
            FloorPlanExporter.drawText(title, at: CGPoint(x: 36, y: 32), size: 15, bold: true)

            let planRect = CGRect(x: 90, y: 110, width: 480, height: 420)
            let scale = min(Float(planRect.width) / widthM, Float(planRect.height) / depthM)
            let ox = planRect.midX - CGFloat(widthM * scale) / 2
            let oy = planRect.midY - CGFloat(depthM * scale) / 2
            let cs = CGFloat(cell * scale)
            cg.setFillColor(UIColor.black.cgColor)
            for k in occ {
                let x = ox + CGFloat(Float(k.x - mn.x) * cell * scale)
                let y = oy + CGFloat(Float(k.y - mn.y) * cell * scale)
                cg.fill(CGRect(x: x, y: y, width: max(cs, 0.8), height: max(cs, 0.8)))
            }
            // Kích thước bao
            let w = CGFloat(widthM * scale), h = CGFloat(depthM * scale)
            cg.setLineWidth(0.8)
            let ty = oy - 22
            cg.beginPath(); cg.move(to: CGPoint(x: ox, y: ty)); cg.addLine(to: CGPoint(x: ox + w, y: ty))
            cg.move(to: CGPoint(x: ox, y: ty - 5)); cg.addLine(to: CGPoint(x: ox, y: ty + 5))
            cg.move(to: CGPoint(x: ox + w, y: ty - 5)); cg.addLine(to: CGPoint(x: ox + w, y: ty + 5))
            let lx = ox - 22
            cg.move(to: CGPoint(x: lx, y: oy)); cg.addLine(to: CGPoint(x: lx, y: oy + h))
            cg.move(to: CGPoint(x: lx - 5, y: oy)); cg.addLine(to: CGPoint(x: lx + 5, y: oy))
            cg.move(to: CGPoint(x: lx - 5, y: oy + h)); cg.addLine(to: CGPoint(x: lx + 5, y: oy + h))
            cg.strokePath()
            FloorPlanExporter.drawCentered(mmText(widthM), at: CGPoint(x: ox + w / 2, y: ty), size: 9, color: .black, box: true)
            FloorPlanExporter.drawCentered(mmText(depthM), at: CGPoint(x: lx, y: oy + h / 2), size: 9, color: .black, box: true)

            var y: CGFloat = 92
            let x: CGFloat = 610
            cg.stroke(CGRect(x: x - 10, y: 80, width: 222, height: 470))
            func row(_ t: String, bold: Bool = false, size: CGFloat = 9) {
                FloorPlanExporter.drawText(t, at: CGPoint(x: x, y: y), size: size, bold: bold)
                y += size + 6
            }
            row("THÔNG SỐ", bold: true, size: 11)
            row("Dài (bao): \(mmText(widthM)) mm")
            row("Rộng (bao): \(mmText(depthM)) mm")
            row("Cao (sàn → trần): \(mmText(heightM)) mm")
            y += 8
            row("Mặt cắt ngang tường ở độ cao", size: 8)
            row("0,4 – 1,8 m so với sàn.", size: 8)
            row("Đơn vị: mm. Sai số LiDAR ~1–2 cm.", size: 8)
            row("Kích thước từng tường chi tiết:", size: 8)
            row("dùng chế độ Sơ đồ tầng.", size: 8)
        }
    }
}

// MARK: - Xuất STEP (mở bằng SolidWorks): tường, cửa, cửa sổ, sàn, đồ vật thành khối đặc, đơn vị mm

enum StepExporter {
    static func make(_ room: CapturedRoom, name: String, url: URL) throws {
        var out: [String] = []
        var nid = 0
        @discardableResult func add(_ s: String) -> Int { nid += 1; out.append("#\(nid)=\(s);"); return nid }
        func f(_ v: Float) -> String { String(format: "%.3f", v) }
        func clean(_ s: String) -> String {
            s.folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "đ", with: "d")
                .replacingOccurrences(of: "Đ", with: "D").replacingOccurrences(of: "'", with: "")
        }

        let appCtx = add("APPLICATION_CONTEXT('automotive design')")
        add("APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,#\(appCtx))")
        let prodCtx = add("PRODUCT_CONTEXT('',#\(appCtx),'mechanical')")
        let prod = add("PRODUCT('\(clean(name))','\(clean(name))','',(#\(prodCtx)))")
        let pdf = add("PRODUCT_DEFINITION_FORMATION('','',#\(prod))")
        let pdc = add("PRODUCT_DEFINITION_CONTEXT('part definition',#\(appCtx),'design')")
        let pd = add("PRODUCT_DEFINITION('design','',#\(pdf),#\(pdc))")
        let pds = add("PRODUCT_DEFINITION_SHAPE('','',#\(pd))")
        let lenU = add("(LENGTH_UNIT()NAMED_UNIT(*)SI_UNIT(.MILLI.,.METRE.))")
        let angU = add("(NAMED_UNIT(*)PLANE_ANGLE_UNIT()SI_UNIT($,.RADIAN.))")
        let solU = add("(NAMED_UNIT(*)SI_UNIT($,.STERADIAN.)SOLID_ANGLE_UNIT())")
        let unc = add("UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(0.01),#\(lenU),'distance_accuracy_value','')")
        let ctx = add("(GEOMETRIC_REPRESENTATION_CONTEXT(3)GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#\(unc)))GLOBAL_UNIT_ASSIGNED_CONTEXT((#\(lenU),#\(angU),#\(solU)))REPRESENTATION_CONTEXT('',''))")
        let o = add("CARTESIAN_POINT('',(0.,0.,0.))")
        let dz = add("DIRECTION('',(0.,0.,1.))")
        let dx = add("DIRECTION('',(1.,0.,0.))")
        let origin = add("AXIS2_PLACEMENT_3D('',#\(o),#\(dz),#\(dx))")

        // Gốc toạ độ: góc thấp nhất của sàn; trục Z hướng lên (RoomPlan dùng Y hướng lên)
        var minP = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        func corners(_ dims: simd_float3, _ thick: Float?, _ t: simd_float4x4) -> [SIMD3<Float>] {
            let hx = dims.x / 2, hy = dims.y / 2, hz = (thick ?? max(dims.z, 0.01)) / 2
            return (0..<8).map { i -> SIMD3<Float> in
                let l = SIMD4<Float>((i & 1) != 0 ? hx : -hx, (i & 2) != 0 ? hy : -hy, (i & 4) != 0 ? hz : -hz, 1)
                let w = t * l
                return SIMD3<Float>(w.x * 1000, -w.z * 1000, w.y * 1000)   // mm, Z lên
            }
        }
        var items: [(String, [SIMD3<Float>])] = []
        for (i, w) in room.walls.enumerated() { items.append(("Tuong \(i + 1)", corners(w.dimensions, 0.1, w.transform))) }
        for (i, d) in room.doors.enumerated() { items.append(("Cua di \(i + 1)", corners(d.dimensions, 0.12, d.transform))) }
        for (i, w) in room.windows.enumerated() { items.append(("Cua so \(i + 1)", corners(w.dimensions, 0.12, w.transform))) }
        for (i, fl) in room.floors.enumerated() { items.append(("San \(i + 1)", corners(fl.dimensions, 0.02, fl.transform))) }
        for (i, ob) in room.objects.enumerated() {
            items.append(("\(clean(RoomSummary.name(String(describing: ob.category)))) \(i + 1)", corners(ob.dimensions, nil, ob.transform)))
        }
        for (_, c) in items { for p in c { minP = simd_min(minP, p) } }

        // 6 mặt của hộp (chỉ số góc: bit0 = x, bit1 = y, bit2 = z)
        let faces: [[Int]] = [[0, 2, 6, 4], [1, 5, 7, 3], [0, 4, 5, 1], [2, 3, 7, 6], [0, 1, 3, 2], [4, 6, 7, 5]]
        var solids: [Int] = []
        for (label, raw) in items {
            let c = raw.map { $0 - minP }
            let center = c.reduce(SIMD3<Float>.zero, +) / 8
            let pid = c.map { add("CARTESIAN_POINT('',(\(f($0.x)),\(f($0.y)),\(f($0.z))))") }
            var faceIds: [Int] = []
            for var q in faces {
                var n = simd_cross(c[q[1]] - c[q[0]], c[q[2]] - c[q[0]])
                let fc = (c[q[0]] + c[q[1]] + c[q[2]] + c[q[3]]) / 4
                if simd_dot(n, fc - center) < 0 { q.reverse(); n = -n }
                let ln = simd_length(n)
                if ln < 1e-6 { continue }
                n /= ln
                var e = c[q[1]] - c[q[0]]
                let le = simd_length(e)
                if le < 1e-6 { continue }
                e /= le
                let loop = add("POLY_LOOP('',(\(q.map { "#\(pid[$0])" }.joined(separator: ","))))")
                let bound = add("FACE_OUTER_BOUND('',#\(loop),.T.)")
                let nd = add("DIRECTION('',(\(String(format: "%.6f", n.x)),\(String(format: "%.6f", n.y)),\(String(format: "%.6f", n.z))))")
                let ed = add("DIRECTION('',(\(String(format: "%.6f", e.x)),\(String(format: "%.6f", e.y)),\(String(format: "%.6f", e.z))))")
                let ax = add("AXIS2_PLACEMENT_3D('',#\(pid[q[0]]),#\(nd),#\(ed))")
                let pl = add("PLANE('',#\(ax))")
                faceIds.append(add("FACE_SURFACE('',(#\(bound)),#\(pl),.T.)"))
            }
            guard faceIds.count == 6 else { continue }
            let shell = add("CLOSED_SHELL('',(\(faceIds.map { "#\($0)" }.joined(separator: ","))))")
            solids.append(add("FACETED_BREP('\(label)',#\(shell))"))
        }
        let rep = add("FACETED_BREP_SHAPE_REPRESENTATION('\(clean(name))',(#\(origin)\(solids.map { ",#\($0)" }.joined())),#\(ctx))")
        add("SHAPE_DEFINITION_REPRESENTATION(#\(pds),#\(rep))")
        add("PRODUCT_RELATED_PRODUCT_CATEGORY('part','',(#\(prod)))")

        let header = """
        ISO-10303-21;
        HEADER;
        FILE_DESCRIPTION(('Scan3D floor plan'),'2;1');
        FILE_NAME('\(clean(name)).step','2026-01-01T00:00:00',('Scan3D'),(''),'Scan3D','Scan3D','');
        FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));
        ENDSEC;
        DATA;

        """
        let text = header + out.joined(separator: "\n") + "\nENDSEC;\nEND-ISO-10303-21;\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}
