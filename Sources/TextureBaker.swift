import Foundation
import UIKit
import simd

/// Bộ đệm độ sâu dựng từ chính lưới, nhìn từ vị trí của từng ảnh — để biết mặt nào bị che (không dán nhầm ảnh).
struct VisBuffer {
    static let W = 240, H = 180
    var z: [Float]
    let fx: Float, fy: Float, cx: Float, cy: Float
    let views: [simd_float4x4]   // theo từng mảnh lưới (đã bù trôi)

    /// true nếu điểm p (thế giới, thuộc mảnh lưới a) nhìn thấy được từ ảnh này
    func visible(_ p: SIMD3<Float>, _ a: Int) -> Bool {
        let pc = views[a] * SIMD4<Float>(p.x, p.y, p.z, 1)
        let d = -pc.z
        if d < 0.08 { return false }
        let x = Int(fx * pc.x / d + cx), y = Int(fy * (-pc.y) / d + cy)
        if x < 0 || y < 0 || x >= VisBuffer.W || y >= VisBuffer.H { return false }
        var zmin = Float.greatestFiniteMagnitude
        for yy in max(0, y - 1)...min(VisBuffer.H - 1, y + 1) {
            for xx in max(0, x - 1)...min(VisBuffer.W - 1, x + 1) { zmin = min(zmin, z[yy * VisBuffer.W + xx]) }
        }
        return d <= zmin + 0.03 + 0.02 * d
    }

    static func build(mesh: ColoredMesh, keyframes: [Keyframe], views: [[simd_float4x4]]) -> [VisBuffer] {
        let nv = mesh.positions.count, nf = mesh.indices.count / 3
        var out = [VisBuffer?](repeating: nil, count: keyframes.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: keyframes.count) { k in
            let kf = keyframes[k]
            let sx = Float(W) / Float(kf.w), sy = Float(H) / Float(kf.h)
            let fx = kf.fx * sx, fy = kf.fy * sy, cx = kf.cx * sx, cy = kf.cy * sy
            var zb = [Float](repeating: .greatestFiniteMagnitude, count: W * H)
            var px = [Float](repeating: 0, count: nv), py = [Float](repeating: 0, count: nv), pz = [Float](repeating: -1, count: nv)
            for i in 0..<nv {
                let p = mesh.positions[i]
                let pc = views[k][mesh.anchor(i)] * SIMD4<Float>(p.x, p.y, p.z, 1)
                let d = -pc.z
                if d > 0.05 && d < 8 {
                    pz[i] = d
                    px[i] = fx * pc.x / d + cx
                    py[i] = fy * (-pc.y) / d + cy
                }
            }
            for f in 0..<nf {
                let a = Int(mesh.indices[f * 3]), b = Int(mesh.indices[f * 3 + 1]), c = Int(mesh.indices[f * 3 + 2])
                if pz[a] < 0 || pz[b] < 0 || pz[c] < 0 { continue }
                let x0 = px[a], y0 = py[a], x1 = px[b], y1 = py[b], x2 = px[c], y2 = py[c]
                let minX = max(0, Int(min(x0, x1, x2).rounded(.down)))
                let maxX = min(W - 1, Int(max(x0, x1, x2).rounded(.up)))
                let minY = max(0, Int(min(y0, y1, y2).rounded(.down)))
                let maxY = min(H - 1, Int(max(y0, y1, y2).rounded(.up)))
                if minX > maxX || minY > maxY { continue }
                let area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)
                if abs(area) < 1e-6 {
                    // tam giác rất nhỏ: ghi 1 điểm
                    let xi = Int(x0), yi = Int(y0)
                    if xi >= 0 && yi >= 0 && xi < W && yi < H {
                        let d = min(pz[a], pz[b], pz[c])
                        if d < zb[yi * W + xi] { zb[yi * W + xi] = d }
                    }
                    continue
                }
                let inv = 1 / area
                for y in minY...maxY {
                    let fyp = Float(y) + 0.5
                    for x in minX...maxX {
                        let fxp = Float(x) + 0.5
                        let w0 = ((x1 - fxp) * (y2 - fyp) - (x2 - fxp) * (y1 - fyp)) * inv
                        let w1 = ((x2 - fxp) * (y0 - fyp) - (x0 - fxp) * (y2 - fyp)) * inv
                        let w2 = 1 - w0 - w1
                        if w0 < -0.01 || w1 < -0.01 || w2 < -0.01 { continue }
                        let d = w0 * pz[a] + w1 * pz[b] + w2 * pz[c]
                        let o = y * W + x
                        if d < zb[o] { zb[o] = d }
                    }
                }
            }
            let vb = VisBuffer(z: zb, fx: fx, fy: fy, cx: cx, cy: cy, views: views[k])
            lock.lock(); out[k] = vb; lock.unlock()
        }
        return out.map { $0! }
    }
}

/// "Dán ảnh" lên lưới giống Polycam: mỗi tam giác lấy ảnh camera rõ nhất làm texture,
/// kiểm tra che khuất bằng bộ đệm độ sâu, và ưu tiên dùng chung ảnh với các tam giác bên cạnh để bớt vết nối.
enum TextureBaker {
    private static func project(_ kf: Keyframe, _ v: simd_float4x4, _ p: SIMD3<Float>) -> SIMD2<Float>? {
        let pc = v * SIMD4<Float>(p.x, p.y, p.z, 1)
        let z = -pc.z
        if z < 0.1 { return nil }
        let u = kf.fx * pc.x / z + kf.cx
        let v = kf.fy * (-pc.y) / z + kf.cy
        if u < 1 || v < 1 || u > Float(kf.w - 2) || v > Float(kf.h - 2) { return nil }
        return SIMD2(u, v)
    }

    /// Điểm của ảnh k cho tam giác f (càng nhỏ càng tốt); nil nếu không dùng được.
    private static func score(_ f: Int, _ k: Int, mesh: ColoredMesh, kfs: [Keyframe], views: [[simd_float4x4]],
                              cams: [[SIMD3<Float>]], vis: [VisBuffer], maxSharp: Float) -> (Float, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)? {
        let i0 = Int(mesh.indices[f * 3]), i1 = Int(mesh.indices[f * 3 + 1]), i2 = Int(mesh.indices[f * 3 + 2])
        let p0 = mesh.positions[i0], p1 = mesh.positions[i1], p2 = mesh.positions[i2]
        var n = simd_cross(p1 - p0, p2 - p0)
        let len = simd_length(n)
        if len <= 0 { return nil }
        n /= len
        if i2 < mesh.normals.count {
            let vn = mesh.normals[i0] + mesh.normals[i1] + mesh.normals[i2]
            if simd_dot(n, vn) < 0 { n = -n }
        }
        let c = (p0 + p1 + p2) / 3
        let kf = kfs[k]
        let a0 = mesh.anchor(i0), a1 = mesh.anchor(i1), a2 = mesh.anchor(i2)
        let pc = views[k][a0] * SIMD4<Float>(c.x, c.y, c.z, 1)
        let z = -pc.z
        if z < 0.15 || z > 4.5 { return nil }
        let facing = simd_dot(n, simd_normalize(cams[k][a0] - c))
        if facing < 0.3 { return nil }
        guard let a = project(kf, views[k][a0], p0), let b = project(kf, views[k][a1], p1),
              let d = project(kf, views[k][a2], p2) else { return nil }
        let vb = vis[k]
        if !vb.visible(c, a0) || !vb.visible(p0, a0) || !vb.visible(p1, a1) || !vb.visible(p2, a2) { return nil }
        let m = (a + b + d) / 3
        // Ảnh chụp lúc iPhone đã trôi vị trí → độ sâu LiDAR lúc chụp không khớp lưới → bỏ (tránh chồng hình)
        if kf.dw > 0 {
            let du = min(kf.dw - 1, max(0, Int(m.x * Float(kf.dw) / Float(kf.w))))
            let dv = min(kf.dh - 1, max(0, Int(m.y * Float(kf.dh) / Float(kf.h))))
            let dd = kf.depth[dv * kf.dw + du]
            if dd > 0 && abs(dd - z) > 0.04 + 0.02 * z { return nil }
        }
        let ex = m.x / Float(kf.w) - 0.5, ey = m.y / Float(kf.h) - 0.5
        let sharpRel = max(0.15, kf.sharp / maxSharp)
        let s = z * (1 + 2.2 * (ex * ex + ey * ey)) / (facing * facing * sqrt(sharpRel))
        let W = Float(kf.w), H = Float(kf.h)
        return (s, SIMD2(a.x / W, 1 - a.y / H), SIMD2(b.x / W, 1 - b.y / H), SIMD2(d.x / W, 1 - d.y / H))
    }

    /// Ghi Textured.obj + Textured.mtl + ảnh JPG vào thư mục `dir` (đơn vị mm).
    static func bake(mesh: ColoredMesh, keyframes: [Keyframe], views: [[simd_float4x4]], cams: [[SIMD3<Float>]],
                     vis: [VisBuffer], to dir: URL, progress: (Double) -> Void) {
        let nf = mesh.indices.count / 3
        guard nf > 0, vis.count == keyframes.count else { return }
        let maxSharp = keyframes.map { $0.sharp }.max() ?? 1
        var faceKF = [Int](repeating: -1, count: nf)
        var faceS = [Float](repeating: .greatestFiniteMagnitude, count: nf)
        var faceUV = [SIMD2<Float>](repeating: .zero, count: nf * 3)
        let chunk = max(1, nf / 40)

        // 1) Ảnh tốt nhất cho từng tam giác (chạy song song nhiều nhân)
        let parts = 16
        let per = (nf + parts - 1) / parts
        let done = NSLock()
        var finished = 0
        faceKF.withUnsafeMutableBufferPointer { kfB in
            faceS.withUnsafeMutableBufferPointer { sB in
                faceUV.withUnsafeMutableBufferPointer { uvB in
                    DispatchQueue.concurrentPerform(iterations: parts) { part in
                        let lo = part * per, hi = min(nf, lo + per)
                        if lo >= hi { return }
                        for f in lo..<hi {
                            for k in 0..<keyframes.count {
                                if let r = score(f, k, mesh: mesh, kfs: keyframes, views: views, cams: cams, vis: vis, maxSharp: maxSharp), r.0 < sB[f] {
                                    sB[f] = r.0
                                    kfB[f] = k
                                    uvB[f * 3] = r.1; uvB[f * 3 + 1] = r.2; uvB[f * 3 + 2] = r.3
                                }
                            }
                        }
                        done.lock(); finished += 1; done.unlock()
                    }
                }
            }
        }
        progress(0.5)
        _ = chunk

        // 2) Làm mượt: tam giác chuyển sang ảnh mà đa số tam giác kề đang dùng (bớt vết vá, bớt chồng hình)
        let nv = mesh.positions.count
        var start = [Int](repeating: 0, count: nv + 1)
        for i in mesh.indices { start[Int(i) + 1] += 1 }
        for v in 0..<nv { start[v + 1] += start[v] }
        var fill = start
        var vf = [Int](repeating: 0, count: mesh.indices.count)
        for (j, i) in mesh.indices.enumerated() { vf[fill[Int(i)]] = j / 3; fill[Int(i)] += 1 }
        for pass in 0..<3 {
            for f in 0..<nf {
                var counts: [Int: Int] = [:]
                var total = 0
                for c in 0..<3 {
                    let v = Int(mesh.indices[f * 3 + c])
                    for j in start[v]..<start[v + 1] {
                        let g = vf[j]
                        if g != f, faceKF[g] >= 0 { counts[faceKF[g], default: 0] += 1; total += 1 }
                    }
                }
                guard let top = counts.max(by: { $0.value < $1.value }) else { continue }
                let k = top.key
                if k == faceKF[f] || top.value * 2 < total { continue }
                if let r = score(f, k, mesh: mesh, kfs: keyframes, views: views, cams: cams, vis: vis, maxSharp: maxSharp),
                   faceKF[f] < 0 || r.0 <= faceS[f] * 1.8 {
                    faceS[f] = r.0
                    faceKF[f] = k
                    faceUV[f * 3] = r.1; faceUV[f * 3 + 1] = r.2; faceUV[f * 3 + 2] = r.3
                }
            }
            progress(0.5 + 0.03 * Double(pass + 1))
        }

        // Ảnh texture
        let used = Array(Set(faceKF.filter { $0 >= 0 })).sorted()
        for (j, k) in used.enumerated() {
            if let data = keyframes[k].jpeg ?? jpeg(keyframes[k]) {
                try? data.write(to: dir.appendingPathComponent("kf\(k).jpg"))
            }
            if j % 10 == 0 { progress(0.6 + 0.15 * Double(j) / Double(max(1, used.count))) }
        }

        // MTL
        var mtl = ""
        for k in used {
            mtl += "newmtl m\(k)\nKa 1 1 1\nKd 1 1 1\nKs 0 0 0\nillum 1\nmap_Kd kf\(k).jpg\n\n"
        }
        mtl += "newmtl gray\nKa 1 1 1\nKd 0.75 0.75 0.75\nKs 0 0 0\nillum 1\n"
        try? mtl.write(to: dir.appendingPathComponent("Textured.mtl"), atomically: true, encoding: .utf8)

        // OBJ (mỗi tam giác 3 đỉnh riêng để có UV riêng)
        var obj = "# Scan3D textured mesh, don vi mm\nmtllib Textured.mtl\n"
        obj.reserveCapacity(nf * 3 * 60)
        for f in 0..<nf {
            for c in 0..<3 {
                let p = mesh.positions[Int(mesh.indices[f * 3 + c])] * 1000
                obj += String(format: "v %.1f %.1f %.1f\n", p.x, p.y, p.z)
            }
        }
        progress(0.85)
        for f in 0..<nf {
            for c in 0..<3 {
                let t = faceUV[f * 3 + c]
                obj += String(format: "vt %.5f %.5f\n", t.x, t.y)
            }
        }
        progress(0.92)
        var groups: [Int: [Int]] = [:]
        for f in 0..<nf { groups[faceKF[f], default: []].append(f) }
        // Bỏ các mặt không ảnh nào nhìn thấy (lớp lưới thừa/chồng phía sau) để hình sạch như Polycam
        for (k, faces) in groups.sorted(by: { $0.key < $1.key }) where k >= 0 {
            obj += "usemtl m\(k)\n"
            for f in faces {
                let a = f * 3 + 1
                obj += "f \(a)/\(a) \(a + 1)/\(a + 1) \(a + 2)/\(a + 2)\n"
            }
        }
        try? obj.write(to: dir.appendingPathComponent("Textured.obj"), atomically: true, encoding: .utf8)
        progress(1)
    }

    static func jpeg(_ kf: Keyframe) -> Data? {
        var rgba = [UInt8](repeating: 255, count: kf.w * kf.h * 4)
        for i in 0..<(kf.w * kf.h) {
            rgba[i * 4] = kf.rgb[i * 3]
            rgba[i * 4 + 1] = kf.rgb[i * 3 + 1]
            rgba[i * 4 + 2] = kf.rgb[i * 3 + 2]
        }
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(width: kf.w, height: kf.h, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: kf.w * 4, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true,
                               intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.88)
    }

    /// Nén thư mục thành .zip (dùng sẵn của iOS).
    static func zip(_ dir: URL, to dest: URL) {
        var err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: dir, options: .forUploading, error: &err) { tmp in
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: tmp, to: dest)
        }
    }
}
