import Foundation
import UIKit
import simd

/// "Dán ảnh" lên lưới giống Polycam: mỗi tam giác lấy ảnh camera rõ nhất làm texture.
enum TextureBaker {
    private static func project(_ kf: Keyframe, _ p: SIMD3<Float>) -> SIMD2<Float>? {
        let pc = kf.view * SIMD4<Float>(p.x, p.y, p.z, 1)
        let z = -pc.z
        if z < 0.1 { return nil }
        let u = kf.fx * pc.x / z + kf.cx
        let v = kf.fy * (-pc.y) / z + kf.cy
        if u < 0 || v < 0 || u > Float(kf.w - 1) || v > Float(kf.h - 1) { return nil }
        return SIMD2(u, v)
    }

    /// Ghi Textured.obj + Textured.mtl + ảnh JPG vào thư mục `dir` (đơn vị mm).
    static func bake(mesh: ColoredMesh, keyframes: [Keyframe], to dir: URL, progress: (Double) -> Void) {
        let nf = mesh.indices.count / 3
        guard nf > 0 else { return }
        let maxSharp = keyframes.map { $0.sharp }.max() ?? 1
        var faceKF = [Int](repeating: -1, count: nf)
        var faceUV = [SIMD2<Float>](repeating: .zero, count: nf * 3)
        let chunk = max(1, nf / 40)

        for f in 0..<nf {
            let i0 = Int(mesh.indices[f * 3]), i1 = Int(mesh.indices[f * 3 + 1]), i2 = Int(mesh.indices[f * 3 + 2])
            let p0 = mesh.positions[i0], p1 = mesh.positions[i1], p2 = mesh.positions[i2]
            var n = simd_cross(p1 - p0, p2 - p0)
            let len = simd_length(n)
            if len > 0 {
                n /= len
                if i2 < mesh.normals.count {
                    let vn = mesh.normals[i0] + mesh.normals[i1] + mesh.normals[i2]
                    if simd_dot(n, vn) < 0 { n = -n }
                }
                let c = (p0 + p1 + p2) / 3
                var best = -1
                var bestScore = Float.greatestFiniteMagnitude
                var buv = (SIMD2<Float>.zero, SIMD2<Float>.zero, SIMD2<Float>.zero)
                for (k, kf) in keyframes.enumerated() {
                    let pc = kf.view * SIMD4<Float>(c.x, c.y, c.z, 1)
                    let z = -pc.z
                    if z < 0.15 || z > 5 { continue }
                    let toCam = simd_normalize(kf.pos - c)
                    let facing = simd_dot(n, toCam)
                    if facing < 0.25 { continue }
                    guard let a = project(kf, p0), let b = project(kf, p1), let d = project(kf, p2) else { continue }
                    let m = (a + b + d) / 3
                    if kf.dw > 0 {
                        let du = min(kf.dw - 1, Int(m.x * Float(kf.dw) / Float(kf.w)))
                        let dv = min(kf.dh - 1, Int(m.y * Float(kf.dh) / Float(kf.h)))
                        let dd = kf.depth[dv * kf.dw + du]
                        if dd > 0 && abs(dd - z) > 0.05 + 0.03 * z { continue }
                    }
                    let ex = m.x / Float(kf.w) - 0.5
                    let ey = m.y / Float(kf.h) - 0.5
                    // ưu tiên ảnh gần, chính diện, ở giữa khung và không bị rung
                    let sharpRel = max(0.15, kf.sharp / maxSharp)
                    let score = z * (1 + 2 * (ex * ex + ey * ey)) / (facing * sqrt(sharpRel))
                    if score < bestScore {
                        bestScore = score
                        best = k
                        buv = (a, b, d)
                    }
                }
                if best >= 0 {
                    let kf = keyframes[best]
                    let W = Float(kf.w), H = Float(kf.h)
                    faceKF[f] = best
                    faceUV[f * 3] = SIMD2(buv.0.x / W, 1 - buv.0.y / H)
                    faceUV[f * 3 + 1] = SIMD2(buv.1.x / W, 1 - buv.1.y / H)
                    faceUV[f * 3 + 2] = SIMD2(buv.2.x / W, 1 - buv.2.y / H)
                }
            }
            if f % chunk == 0 { progress(Double(f) / Double(nf) * 0.6) }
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
        for (k, faces) in groups.sorted(by: { $0.key < $1.key }) {
            obj += k >= 0 ? "usemtl m\(k)\n" : "usemtl gray\n"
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
