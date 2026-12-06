import Foundation
import ModelIO
import simd

/// Đọc lưới tam giác từ USDZ và ghi STL/OBJ theo đơn vị mm.
enum MeshIO {
    /// Trả về danh sách đỉnh, cứ 3 đỉnh là 1 tam giác (đơn vị mét, toạ độ thế giới).
    static func triangles(from url: URL) -> [SIMD3<Float>] {
        let asset = MDLAsset(url: url)
        var out: [SIMD3<Float>] = []
        for i in 0..<asset.count {
            collect(asset.object(at: i), parent: matrix_identity_float4x4, into: &out)
        }
        return out
    }

    private static func collect(_ obj: MDLObject, parent: simd_float4x4, into out: inout [SIMD3<Float>]) {
        var m = parent
        if let t = obj.transform {
            m = parent * t.matrix
        }
        if let mesh = obj as? MDLMesh,
           let attr = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3),
           let subs = mesh.submeshes as? [MDLSubmesh] {
            let base = attr.dataStart
            let stride = attr.stride
            let vcount = mesh.vertexCount
            for sub in subs where sub.geometryType == .triangles {
                let ib = sub.indexBuffer(asIndexType: .uInt32)
                let map = ib.map()
                let idx = map.bytes.assumingMemoryBound(to: UInt32.self)
                let n = sub.indexCount - sub.indexCount % 3
                var k = 0
                while k < n {
                    let i0 = Int(idx[k]), i1 = Int(idx[k + 1]), i2 = Int(idx[k + 2])
                    if i0 < vcount && i1 < vcount && i2 < vcount {
                        for vi in [i0, i1, i2] {
                            let p = base.advanced(by: vi * stride).assumingMemoryBound(to: Float.self)
                            let w = m * SIMD4<Float>(p[0], p[1], p[2], 1)
                            out.append(SIMD3(w.x, w.y, w.z))
                        }
                    }
                    k += 3
                }
                _ = map
            }
        }
        for child in obj.children.objects {
            collect(child, parent: m, into: &out)
        }
    }

    static func boundingSizeMM(_ v: [SIMD3<Float>]) -> SIMD3<Float> {
        guard var mn = v.first else { return .zero }
        var mx = mn
        for p in v { mn = simd_min(mn, p); mx = simd_max(mx, p) }
        return (mx - mn) * 1000
    }

    static func writeSTL(_ v: [SIMD3<Float>], to url: URL) throws {
        let triCount = v.count / 3
        var data = Data(capacity: 84 + triCount * 50)
        data.append(Data(count: 80))
        var n = UInt32(triCount).littleEndian
        withUnsafeBytes(of: &n) { data.append(contentsOf: $0) }
        var floats = [Float](repeating: 0, count: 12)
        for t in 0..<triCount {
            let a = v[t * 3] * 1000, b = v[t * 3 + 1] * 1000, c = v[t * 3 + 2] * 1000
            var nrm = simd_cross(b - a, c - a)
            let len = simd_length(nrm)
            nrm = len > 0 ? nrm / len : .zero
            floats[0] = nrm.x; floats[1] = nrm.y; floats[2] = nrm.z
            floats[3] = a.x; floats[4] = a.y; floats[5] = a.z
            floats[6] = b.x; floats[7] = b.y; floats[8] = b.z
            floats[9] = c.x; floats[10] = c.y; floats[11] = c.z
            floats.withUnsafeBytes { data.append(contentsOf: $0) }
            data.append(contentsOf: [0, 0])
        }
        try data.write(to: url)
    }

    static func writeOBJ(_ v: [SIMD3<Float>], to url: URL) throws {
        var s = "# Scan3D - don vi mm\n"
        s.reserveCapacity(v.count * 40)
        for p in v {
            s += String(format: "v %.3f %.3f %.3f\n", p.x * 1000, p.y * 1000, p.z * 1000)
        }
        var i = 1
        while i + 2 <= v.count {
            s += "f \(i) \(i + 1) \(i + 2)\n"
            i += 3
        }
        try s.write(to: url, atomically: true, encoding: .utf8)
    }
}
