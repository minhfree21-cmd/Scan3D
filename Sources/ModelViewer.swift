import SwiftUI
import SceneKit
import SceneKit.ModelIO
import ModelIO
import simd
import QuickLook

// MARK: - Lưới có màu

struct ColoredMesh {
    var positions: [SIMD3<Float>] = []   // mét
    var normals: [SIMD3<Float>] = []
    var colors: [SIMD3<UInt8>] = []
    var indices: [UInt32] = []

    var boundingSizeMM: SIMD3<Float> {
        guard var mn = positions.first else { return .zero }
        var mx = mn
        for p in positions { mn = simd_min(mn, p); mx = simd_max(mx, p) }
        return (mx - mn) * 1000
    }

    /// Gộp các đỉnh trùng nhau (giữa các mảnh lưới) theo lưới 2 mm.
    mutating func weld(cell: Float = 0.002) {
        var map: [SIMD3<Int32>: UInt32] = [:]
        map.reserveCapacity(positions.count)
        var newPos: [SIMD3<Float>] = []
        var newNor: [SIMD3<Float>] = []
        var remap = [UInt32](repeating: 0, count: positions.count)
        newPos.reserveCapacity(positions.count)
        for i in 0..<positions.count {
            let p = positions[i]
            let key = SIMD3<Int32>(Int32((p.x / cell).rounded()), Int32((p.y / cell).rounded()), Int32((p.z / cell).rounded()))
            if let j = map[key] {
                remap[i] = j
                if i < normals.count { newNor[Int(j)] += normals[i] }
            } else {
                let j = UInt32(newPos.count)
                map[key] = j
                remap[i] = j
                newPos.append(p)
                newNor.append(i < normals.count ? normals[i] : SIMD3(0, 1, 0))
            }
        }
        var newIdx: [UInt32] = []
        newIdx.reserveCapacity(indices.count)
        var k = 0
        while k + 2 < indices.count {
            let a = remap[Int(indices[k])], b = remap[Int(indices[k + 1])], c = remap[Int(indices[k + 2])]
            if a != b && b != c && a != c { newIdx.append(a); newIdx.append(b); newIdx.append(c) }
            k += 3
        }
        positions = newPos
        normals = newNor.map { n in
            let l = simd_length(n)
            return l > 0 ? n / l : SIMD3<Float>(0, 1, 0)
        }
        indices = newIdx
        colors = []
    }

    /// Xóa các mảnh lưới rời nhỏ (bụi, nhiễu bay lơ lửng).
    mutating func removeSmallPieces(minTriangles: Int = 300) {
        let n = positions.count
        guard n > 0 else { return }
        var parent = [Int32](0..<Int32(n))
        func find(_ x: Int32) -> Int32 {
            var r = x
            while parent[Int(r)] != r { r = parent[Int(r)] }
            var y = x
            while parent[Int(y)] != r { let nx = parent[Int(y)]; parent[Int(y)] = r; y = nx }
            return r
        }
        var k = 0
        while k + 2 < indices.count {
            let a = find(Int32(indices[k])), b = find(Int32(indices[k + 1])), c = find(Int32(indices[k + 2]))
            if a != b { parent[Int(b)] = a }
            let a2 = find(a)
            if a2 != find(c) { parent[Int(find(c))] = a2 }
            k += 3
        }
        var triCount = [Int32: Int]()
        k = 0
        while k + 2 < indices.count {
            triCount[find(Int32(indices[k])), default: 0] += 1
            k += 3
        }
        var newIdx: [UInt32] = []
        newIdx.reserveCapacity(indices.count)
        k = 0
        while k + 2 < indices.count {
            if (triCount[find(Int32(indices[k]))] ?? 0) >= minTriangles {
                newIdx.append(indices[k]); newIdx.append(indices[k + 1]); newIdx.append(indices[k + 2])
            }
            k += 3
        }
        indices = newIdx
    }

    /// Tam giác rời (mét) để ghi STL.
    func triangleSoup() -> [SIMD3<Float>] {
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(indices.count)
        for i in indices where Int(i) < positions.count { out.append(positions[Int(i)]) }
        return out
    }

    /// Màu theo hướng bề mặt (dùng khi đang xử lý).
    func normalColors() -> [SIMD3<Float>] {
        normals.map { n in
            let c = n * 0.5 + SIMD3<Float>(repeating: 0.5)
            return simd_mix(c, SIMD3<Float>(0.55, 1.0, 0.45), SIMD3<Float>(repeating: 0.3))
        }
    }

    func scnGeometry(normalColors useNormals: Bool) -> SCNGeometry {
        let stride3 = MemoryLayout<SIMD3<Float>>.stride
        let vData = positions.withUnsafeBufferPointer { Data(buffer: $0) }
        let vSrc = SCNGeometrySource(data: vData, semantic: .vertex, vectorCount: positions.count,
                                     usesFloatComponents: true, componentsPerVector: 3,
                                     bytesPerComponent: 4, dataOffset: 0, dataStride: stride3)
        let cols: [SIMD3<Float>] = (useNormals || colors.count != positions.count)
            ? (normals.count == positions.count ? normalColors() : Array(repeating: SIMD3(0.8, 0.8, 0.8), count: positions.count))
            : colors.map { SIMD3(Float($0.x), Float($0.y), Float($0.z)) / 255 }
        let cData = cols.withUnsafeBufferPointer { Data(buffer: $0) }
        let cSrc = SCNGeometrySource(data: cData, semantic: .color, vectorCount: cols.count,
                                     usesFloatComponents: true, componentsPerVector: 3,
                                     bytesPerComponent: 4, dataOffset: 0, dataStride: stride3)
        let iData = indices.withUnsafeBufferPointer { Data(buffer: $0) }
        let el = SCNGeometryElement(data: iData, primitiveType: .triangles,
                                    primitiveCount: indices.count / 3, bytesPerIndex: 4)
        let geo = SCNGeometry(sources: [vSrc, cSrc], elements: [el])
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.isDoubleSided = false
        m.cullMode = .back
        m.diffuse.contents = UIColor.white
        geo.materials = [m]
        return geo
    }

    /// OBJ có màu đỉnh (đơn vị mm), mở được bằng Blender / MeshLab.
    func writeOBJ(to url: URL) throws {
        var s = "# Scan3D - don vi mm, mau dinh\n"
        s.reserveCapacity(positions.count * 48 + indices.count * 12)
        let hasColor = colors.count == positions.count
        for (i, p) in positions.enumerated() {
            if hasColor {
                let c = colors[i]
                s += String(format: "v %.2f %.2f %.2f %.3f %.3f %.3f\n", p.x * 1000, p.y * 1000, p.z * 1000,
                            Float(c.x) / 255, Float(c.y) / 255, Float(c.z) / 255)
            } else {
                s += String(format: "v %.2f %.2f %.2f\n", p.x * 1000, p.y * 1000, p.z * 1000)
            }
        }
        var k = 0
        while k + 2 < indices.count {
            s += "f \(indices[k] + 1) \(indices[k + 1] + 1) \(indices[k + 2] + 1)\n"
            k += 3
        }
        try s.write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - PLY nhị phân có màu (mm)

enum PLYIO {
    static func write(_ m: ColoredMesh, to url: URL) throws {
        let faces = m.indices.count / 3
        let hasColor = m.colors.count == m.positions.count
        let header = """
        ply
        format binary_little_endian 1.0
        comment Scan3D don vi mm
        element vertex \(m.positions.count)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        element face \(faces)
        property list uchar uint vertex_indices
        end_header

        """
        var data = Data(header.utf8)
        data.reserveCapacity(data.count + m.positions.count * 15 + faces * 13)
        for (i, p) in m.positions.enumerated() {
            var xyz = [p.x * 1000, p.y * 1000, p.z * 1000]
            xyz.withUnsafeBytes { data.append(contentsOf: $0) }
            let c = hasColor ? m.colors[i] : SIMD3<UInt8>(180, 180, 180)
            data.append(contentsOf: [c.x, c.y, c.z])
        }
        for f in 0..<faces {
            data.append(3)
            var tri = [m.indices[f * 3], m.indices[f * 3 + 1], m.indices[f * 3 + 2]]
            tri.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        try data.write(to: url)
    }

    /// Đọc lại file PLY do Scan3D ghi.
    static func read(_ url: URL) -> ColoredMesh? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let marker = Data("end_header\n".utf8)
        guard let r = data.range(of: marker),
              let header = String(data: data[..<r.lowerBound], encoding: .utf8) else { return nil }
        var nv = 0, nf = 0
        for line in header.split(separator: "\n") {
            let parts = line.split(separator: " ")
            if parts.count == 3 && parts[0] == "element" {
                if parts[1] == "vertex" { nv = Int(parts[2]) ?? 0 }
                if parts[1] == "face" { nf = Int(parts[2]) ?? 0 }
            }
        }
        var mesh = ColoredMesh()
        mesh.positions.reserveCapacity(nv)
        mesh.colors.reserveCapacity(nv)
        mesh.indices.reserveCapacity(nf * 3)
        let start = r.upperBound - data.startIndex
        let ok: Bool = data.withUnsafeBytes { raw -> Bool in
            var off = start
            guard raw.count >= off + nv * 15 + nf * 13 else { return false }
            for _ in 0..<nv {
                let x = raw.loadUnaligned(fromByteOffset: off, as: Float.self)
                let y = raw.loadUnaligned(fromByteOffset: off + 4, as: Float.self)
                let z = raw.loadUnaligned(fromByteOffset: off + 8, as: Float.self)
                mesh.positions.append(SIMD3(x, y, z) / 1000)
                mesh.colors.append(SIMD3(raw[off + 12], raw[off + 13], raw[off + 14]))
                off += 15
            }
            for _ in 0..<nf {
                off += 1
                for k in 0..<3 {
                    mesh.indices.append(raw.loadUnaligned(fromByteOffset: off + k * 4, as: UInt32.self))
                }
                off += 12
            }
            return true
        }
        return ok ? mesh : nil
    }
}

// MARK: - Khung xem 3D

struct MeshSceneView: UIViewRepresentable {
    let node: SCNNode

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.backgroundColor = .clear
        v.allowsCameraControl = true
        v.antialiasingMode = .multisampling4X
        v.scene = Self.makeScene(node)
        v.pointOfView = v.scene?.rootNode.childNode(withName: "cam", recursively: false)
        Self.setupControl(v)
        return v
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        if uiView.scene?.rootNode.childNodes.first(where: { $0.name == "mesh" }) !== node {
            uiView.scene = Self.makeScene(node)
            uiView.pointOfView = uiView.scene?.rootNode.childNode(withName: "cam", recursively: false)
            Self.setupControl(uiView)
        }
    }

    /// Xoay kiểu bàn xoay: luôn giữ sàn ở dưới, không bị lật ngược.
    static func setupControl(_ v: SCNView) {
        let c = v.defaultCameraController
        c.interactionMode = .orbitTurntable
        c.target = SCNVector3(0, 0, 0)
        c.worldUp = SCNVector3(0, 1, 0)
        c.inertiaEnabled = true
    }

    static func makeScene(_ node: SCNNode) -> SCNScene {
        let scene = SCNScene()
        node.name = "mesh"
        let (mn, mx) = node.boundingBox
        let maxDim = max(mx.x - mn.x, mx.y - mn.y, mx.z - mn.z, 0.0001)
        let s = 1 / maxDim
        node.scale = SCNVector3(s, s, s)
        node.position = SCNVector3(-(mn.x + mx.x) / 2 * s, -(mn.y + mx.y) / 2 * s, -(mn.z + mx.z) / 2 * s)
        scene.rootNode.addChildNode(node)

        let cam = SCNNode()
        cam.name = "cam"
        cam.camera = SCNCamera()
        cam.camera?.zNear = 0.01
        cam.camera?.zFar = 100
        cam.position = SCNVector3(0.75, 1.1, 0.95)
        cam.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cam)
        return scene
    }
}

// MARK: - Xem bản quét không gian 3D

struct ModelViewerScreen: View {
    let folder: URL
    @State private var node: SCNNode?
    @State private var size: SIMD3<Float>?
    @State private var triCount = 0
    @State private var title = ""
    @State private var renaming = false
    @State private var newName = ""
    @State private var files: [URL] = []
    @State private var failed = false
    @State private var planPreview: URL?

    private let accent = accentGreen

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 0) {
                if let n = node {
                    MeshSceneView(node: n)
                } else if failed {
                    Spacer()
                    Text("Không đọc được bản quét").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    Spacer()
                    ProgressView("Đang mở…")
                    Spacer()
                }
                panel
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { newName = title; renaming = true } label: { Image(systemName: "pencil") }
            }
        }
        .alert("Đổi tên bản quét", isPresented: $renaming) {
            TextField("Tên", text: $newName)
            Button("Lưu") { FileStore.setName(newName, folder: folder); title = FileStore.name(folder) }
            Button("Hủy", role: .cancel) {}
        }
        .quickLookPreview($planPreview)
        .task { await load() }
    }

    private var panel: some View {
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                dim(size?.x, "Dài")
                dim(size?.z, "Rộng")
                dim(size?.y, "Cao")
            }
            if triCount > 0 {
                Text("\(triCount.formatted()) tam giác · đơn vị mm")
                    .font(.caption).foregroundStyle(.white.opacity(0.6))
            }
            if let plan = files.first(where: { $0.lastPathComponent == "SoDoTang.pdf" }) {
                Button { planPreview = plan } label: {
                    Label("Xem sơ đồ tầng", systemImage: "square.split.bottomrightquarter")
                        .font(.headline).foregroundStyle(accentYellow)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                }
                .buttonStyle(.plain)
            }
            if !files.isEmpty {
                ShareLink(items: files) {
                    Label("Gửi file (có texture .zip)", systemImage: "square.and.arrow.up")
                        .font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .glass(Capsule())
                }
            }
        }
        .padding(20)
        .glass(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private func dim(_ v: Float?, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: v.map { "\(Int($0.rounded()))" } ?? "—")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(label).font(.caption).foregroundStyle(.white.opacity(0.65))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(0.55)))
    }

    private func load() async {
        title = FileStore.name(folder)
        files = FileStore.files(in: folder)
        guard node == nil else { return }
        let url = folder.appendingPathComponent("Model.ply")
        let texURL = folder.appendingPathComponent("Textured/Textured.obj")
        let result = await Task.detached(priority: .userInitiated) { () -> (SCNNode, SIMD3<Float>, Int)? in
            guard let mesh = PLYIO.read(url), !mesh.indices.isEmpty else { return nil }
            var shown = SCNNode(geometry: mesh.scnGeometry(normalColors: false))
            // Ưu tiên bản đã dán ảnh (nét như ảnh chụp)
            if FileManager.default.fileExists(atPath: texURL.path) {
                let asset = MDLAsset(url: texURL)
                asset.loadTextures()
                let flat = SCNScene(mdlAsset: asset).rootNode.flattenedClone()
                if let g = flat.geometry, !g.elements.isEmpty {
                    for m in g.materials {
                        m.lightingModel = .constant
                        m.isDoubleSided = false
                        m.cullMode = .back
                        m.diffuse.mipFilter = .linear
                    }
                    shown = flat
                }
            }
            return (shown, mesh.boundingSizeMM, mesh.indices.count / 3)
        }.value
        if let r = result {
            node = r.0
            size = r.1
            triCount = r.2
        } else {
            failed = true
        }
    }
}
