import SwiftUI
import SceneKit
import SceneKit.ModelIO
import ModelIO
import simd
import QuickLook
import ImageIO

// MARK: - Lưới có màu

struct ColoredMesh {
    var positions: [SIMD3<Float>] = []   // mét
    var normals: [SIMD3<Float>] = []
    var colors: [SIMD3<UInt8>] = []
    var indices: [UInt32] = []
    /// Đỉnh thuộc mảnh lưới (ARMeshAnchor) nào — để bù trôi vị trí khi dán ảnh
    var anchorIdx: [Int32] = []
    var anchorIDs: [UUID] = []
    var anchorNow: [simd_float4x4] = []
    func anchor(_ v: Int) -> Int { v < anchorIdx.count ? Int(anchorIdx[v]) : 0 }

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
        var newAnc: [Int32] = []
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
                newAnc.append(i < anchorIdx.count ? anchorIdx[i] : 0)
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
        if !anchorIdx.isEmpty { anchorIdx = newAnc }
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
    var lit: Bool = false
    var topDown: Bool = false

    final class Coordinator { var topDown = false }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.backgroundColor = .clear
        v.allowsCameraControl = true
        v.antialiasingMode = .multisampling4X
        v.autoenablesDefaultLighting = lit
        configure(v, context)
        return v
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        let same = uiView.scene?.rootNode.childNodes.first(where: { $0.name == "mesh" }) === node
        if !same || context.coordinator.topDown != topDown {
            configure(uiView, context)
        }
    }

    private func configure(_ v: SCNView, _ context: Context) {
        context.coordinator.topDown = topDown
        node.removeFromParentNode()
        v.scene = Self.makeScene(node, topDown: topDown)
        v.pointOfView = v.scene?.rootNode.childNode(withName: "cam", recursively: false)
        Self.setupControl(v, topDown: topDown)
    }

    /// Xoay kiểu bàn xoay: luôn giữ sàn ở dưới, không bị lật ngược.
    static func setupControl(_ v: SCNView, topDown: Bool = false) {
        let c = v.defaultCameraController
        c.interactionMode = topDown ? .pan : .orbitTurntable
        c.target = SCNVector3(0, 0, 0)
        c.worldUp = SCNVector3(0, 1, 0)
        c.inertiaEnabled = true
    }

    static func makeScene(_ node: SCNNode, topDown: Bool = false) -> SCNScene {
        let scene = SCNScene()
        node.name = "mesh"
        node.scale = SCNVector3(1, 1, 1)
        node.position = SCNVector3(0, 0, 0)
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
        if topDown {
            cam.camera?.usesOrthographicProjection = true
            cam.camera?.orthographicScale = 0.62
            cam.position = SCNVector3(0, 3, 0)
            cam.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        } else {
            cam.position = SCNVector3(0.75, 1.1, 0.95)
            cam.look(at: SCNVector3(0, 0, 0))
        }
        scene.rootNode.addChildNode(cam)
        return scene
    }
}

// MARK: - Thanh công cụ kiểu Polycam

let viewerBG = Color(red: 0.95, green: 0.95, blue: 0.94)

struct ToolCircle: View {
    let systemName: String
    var active = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? Color.black : Color.white)
                .frame(width: 42, height: 42)
                .background(Circle().fill(active ? accentGreen : Color(white: 0.12)))
        }
        .buttonStyle(.plain)
    }
}

struct TabItemLabel: View {
    let systemName: String
    let title: String
    var enabled = true
    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: systemName).font(.system(size: 19))
            Text(title).font(.system(size: 11, weight: .medium, design: .monospaced))
        }
        .foregroundStyle(.white.opacity(enabled ? 1 : 0.35))
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

// MARK: - Xem bản quét không gian 3D

struct ModelViewerScreen: View {
    let folder: URL
    enum Look: Int { case photo, color, wire }
    @State private var texNode: SCNNode?
    @State private var colorNode: SCNNode?
    @State private var wireNode: SCNNode?
    @State private var look: Look = .photo
    @State private var size: SIMD3<Float>?
    @State private var triCount = 0
    @State private var title = ""
    @State private var renaming = false
    @State private var newName = ""
    @State private var files: [URL] = []
    @State private var failed = false
    @State private var planPreview: URL?
    @State private var showMeasure = false
    @State private var openPlan = false

    private var node: SCNNode? {
        switch look {
        case .photo: return texNode ?? colorNode
        case .color: return colorNode
        case .wire: return wireNode
        }
    }
    private var hasRoomPlan: Bool { files.contains { $0.lastPathComponent == "SoDoTang3D.usdz" } }
    private var planPDF: URL? { files.first { $0.pathExtension.lowercased() == "pdf" } }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                viewerBG
                if let n = node {
                    MeshSceneView(node: n)
                } else if failed {
                    Text("Không đọc được bản quét").foregroundStyle(.black.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView("Đang mở…").tint(.black).foregroundStyle(.black)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                VStack(spacing: 12) {
                    if texNode != nil {
                        ToolCircle(systemName: "photo", active: look == .photo) { look = .photo }
                    }
                    ToolCircle(systemName: "paintpalette", active: look == .color) { look = .color }
                    ToolCircle(systemName: "cube.transparent", active: look == .wire) { look = .wire }
                    ToolCircle(systemName: "pencil") { newName = title; renaming = true }
                }
                .padding(14)
                if let sz = size {
                    VStack {
                        Spacer()
                        HStack {
                            Text(verbatim: "\(Int(sz.x.rounded())) × \(Int(sz.z.rounded())) × \(Int(sz.y.rounded())) mm")
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(Capsule().fill(Color(white: 0.12)))
                            Spacer()
                        }
                    }
                    .padding(14)
                }
            }

            // Thanh dưới
            HStack(spacing: 0) {
                Button { showMeasure = true } label: { TabItemLabel(systemName: "ruler", title: "Đo lường") }
                    .buttonStyle(.plain)
                Button {
                    if hasRoomPlan { openPlan = true } else if let p = planPDF { planPreview = p }
                } label: {
                    TabItemLabel(systemName: "square.split.bottomrightquarter", title: "Sơ đồ tầng",
                                 enabled: hasRoomPlan || planPDF != nil)
                }
                .buttonStyle(.plain)
                .disabled(!(hasRoomPlan || planPDF != nil))
                ShareLink(items: files) {
                    TabItemLabel(systemName: "square.and.arrow.up", title: "Xuất file", enabled: !files.isEmpty)
                }
                .disabled(files.isEmpty)
            }
            .padding(.top, 12).padding(.bottom, 6)
            .background(Color.black.ignoresSafeArea(edges: .bottom))
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .alert("Đổi tên bản quét", isPresented: $renaming) {
            TextField("Tên", text: $newName)
            Button("Lưu") { FileStore.setName(newName, folder: folder); title = FileStore.name(folder) }
            Button("Hủy", role: .cancel) {}
        }
        .sheet(isPresented: $showMeasure) { measureSheet }
        .navigationDestination(isPresented: $openPlan) { PlanViewerScreen(folder: folder) }
        .quickLookPreview($planPreview)
        .task { await load() }
    }

    private var measureSheet: some View {
        NavigationStack {
            List {
                Section("Kích thước bao (mm)") {
                    row("Dài", size?.x)
                    row("Rộng", size?.z)
                    row("Cao", size?.y)
                }
                Section {
                    HStack { Text("Số tam giác"); Spacer(); Text(verbatim: "\(triCount)").monospacedDigit() }
                    Text("Sai số LiDAR khoảng 1–2 cm. Kích thước từng tường xem ở Sơ đồ tầng.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Đo lường")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }

    private func row(_ label: String, _ v: Float?) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(verbatim: v.map { "\(Int($0.rounded()))" } ?? "—").bold().monospacedDigit()
        }
    }

    private func load() async {
        title = FileStore.name(folder)
        files = FileStore.files(in: folder)
        guard colorNode == nil else { return }
        let url = folder.appendingPathComponent("Model.ply")
        let texURL = folder.appendingPathComponent("Textured/Textured.obj")
        let result = await Task.detached(priority: .userInitiated) { () -> (SCNNode?, SCNNode, SCNNode, SIMD3<Float>, Int)? in
            guard let mesh = PLYIO.read(url), !mesh.indices.isEmpty else { return nil }
            let colored = SCNNode(geometry: mesh.scnGeometry(normalColors: false))
            let wireGeo = mesh.scnGeometry(normalColors: true)
            for m in wireGeo.materials { m.fillMode = .lines }
            let wire = SCNNode(geometry: wireGeo)
            // Bản đã dán ảnh (nét như ảnh chụp)
            let tex: SCNNode? = TexturedOBJ.load(dir: texURL.deletingLastPathComponent())
            return (tex, colored, wire, mesh.boundingSizeMM, mesh.indices.count / 3)
        }.value
        if let r = result {
            texNode = r.0
            colorNode = r.1
            wireNode = r.2
            size = r.3
            triCount = r.4
            if texNode == nil { look = .color }
        } else {
            failed = true
        }
    }
}

// MARK: - Đọc nhanh Textured.obj (định dạng do TextureBaker ghi) + ảnh texture

enum TexturedOBJ {
    /// Ảnh texture: giảm còn tối đa `maxPixel` để vừa bộ nhớ GPU, vẫn nét hơn nhiều so với màu điểm.
    static func image(_ url: URL, maxPixel: Int = 1600) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: false,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    static func load(dir: URL) -> SCNNode? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("Textured.obj")) else { return nil }
        var pos: [SCNVector3] = []
        var uv: [CGPoint] = []
        var groups: [(String, [UInt32])] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let p = raw.bindMemory(to: UInt8.self)
            let n = p.count
            var i = 0
            func skipLine() { while i < n && p[i] != 10 { i += 1 }; i += 1 }
            func skipSpaces() { while i < n && p[i] == 32 { i += 1 } }
            func readFloat() -> Float {
                skipSpaces()
                var neg = false
                if i < n && p[i] == 45 { neg = true; i += 1 }
                var v: Double = 0
                while i < n && p[i] >= 48 && p[i] <= 57 { v = v * 10 + Double(p[i] - 48); i += 1 }
                if i < n && p[i] == 46 {
                    i += 1
                    var f = 0.1
                    while i < n && p[i] >= 48 && p[i] <= 57 { v += Double(p[i] - 48) * f; f *= 0.1; i += 1 }
                }
                return Float(neg ? -v : v)
            }
            func readInt() -> Int {
                skipSpaces()
                var v = 0
                while i < n && p[i] >= 48 && p[i] <= 57 { v = v * 10 + Int(p[i] - 48); i += 1 }
                return v
            }
            while i < n {
                let c = p[i]
                if c == 118 && i + 1 < n && p[i + 1] == 32 {          // "v "
                    i += 2
                    let x = readFloat(), y = readFloat(), z = readFloat()
                    pos.append(SCNVector3(x / 1000, y / 1000, z / 1000))
                    skipLine()
                } else if c == 118 && i + 1 < n && p[i + 1] == 116 {  // "vt"
                    i += 2
                    let u = readFloat(), v = readFloat()
                    uv.append(CGPoint(x: CGFloat(u), y: CGFloat(v)))
                    skipLine()
                } else if c == 102 && i + 1 < n && p[i + 1] == 32 {   // "f "
                    i += 2
                    if groups.isEmpty { groups.append(("gray", [])) }
                    for _ in 0..<3 {
                        let a = readInt()
                        if i < n && p[i] == 47 { i += 1; _ = readInt() }
                        if a > 0 { groups[groups.count - 1].1.append(UInt32(a - 1)) }
                    }
                    skipLine()
                } else if c == 117 {                                    // "usemtl"
                    i += 7
                    let s0 = i
                    while i < n && p[i] != 10 && p[i] != 13 { i += 1 }
                    let name = String(decoding: UnsafeBufferPointer(rebasing: p[s0..<i]), as: UTF8.self)
                    groups.append((name.trimmingCharacters(in: .whitespaces), []))
                    skipLine()
                } else {
                    skipLine()
                }
            }
        }
        guard !pos.isEmpty, uv.count == pos.count else { return nil }
        var elements: [SCNGeometryElement] = []
        var mats: [SCNMaterial] = []
        // Càng ít ảnh thì mỗi ảnh càng được giữ nét (giới hạn bộ nhớ GPU)
        let nImg = groups.filter { $0.0.hasPrefix("m") }.count
        // Giới hạn bộ nhớ GPU để không bị thoát app ở phòng lớn
        let maxPx = nImg <= 30 ? 2048 : (nImg <= 60 ? 1600 : 1280)
        for (name, idx) in groups where idx.count >= 3 {
            elements.append(SCNGeometryElement(indices: idx, primitiveType: .triangles))
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.cullMode = .back
            if name.hasPrefix("m"), let k = Int(name.dropFirst()),
               let img = image(dir.appendingPathComponent("kf\(k).jpg"), maxPixel: maxPx) {
                m.diffuse.contents = img
                m.diffuse.mipFilter = .linear
                m.diffuse.minificationFilter = .linear
                m.diffuse.magnificationFilter = .linear
                m.diffuse.maxAnisotropy = 16
                m.diffuse.wrapS = .clamp
                m.diffuse.wrapT = .clamp
            } else {
                m.diffuse.contents = UIColor(white: 0.72, alpha: 1)
            }
            mats.append(m)
        }
        guard !elements.isEmpty else { return nil }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(textureCoordinates: uv)],
                            elements: elements)
        g.materials = mats
        return SCNNode(geometry: g)
    }
}
