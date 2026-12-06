import SwiftUI
import SceneKit
import SceneKit.ModelIO
import ModelIO
import UniformTypeIdentifiers

// MARK: - Xem mô hình 3D (STL / OBJ / USDZ / PLY)

struct SceneViewer: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.backgroundColor = UIColor(red: 0.08, green: 0.08, blue: 0.10, alpha: 1)
        v.allowsCameraControl = true
        v.autoenablesDefaultLighting = true
        v.antialiasingMode = .multisampling4X

        let asset = MDLAsset(url: url)
        asset.loadTextures()
        let loaded = SCNScene(mdlAsset: asset)
        let scene = SCNScene()
        let holder = SCNNode()
        for child in loaded.rootNode.childNodes { holder.addChildNode(child) }

        // Đưa mô hình về giữa và vừa khung nhìn
        let (mn, mx) = holder.boundingBox
        let size = SCNVector3(mx.x - mn.x, mx.y - mn.y, mx.z - mn.z)
        let maxDim = max(size.x, size.y, size.z, 0.0001)
        let s = 1 / maxDim
        holder.scale = SCNVector3(s, s, s)
        holder.position = SCNVector3(-(mn.x + mx.x) / 2 * s, -(mn.y + mx.y) / 2 * s, -(mn.z + mx.z) / 2 * s)
        scene.rootNode.addChildNode(holder)

        let cam = SCNNode()
        cam.camera = SCNCamera()
        cam.camera?.zNear = 0.01
        cam.camera?.zFar = 100
        cam.position = SCNVector3(0, 0.4, 1.8)
        cam.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cam)
        v.pointOfView = cam
        v.scene = scene
        return v
    }

    func updateUIView(_ uiView: SCNView, context: Context) {}
}

struct ModelViewerScreen: View {
    let url: URL
    @State private var size: SIMD3<Float>?
    @State private var triCount = 0
    @State private var stlURL: URL?

    /// USDZ tính bằng mét, các định dạng khác coi như mm.
    private var isMeters: Bool { url.pathExtension.lowercased() == "usdz" }

    var body: some View {
        VStack(spacing: 0) {
            SceneViewer(url: url)
            VStack(spacing: 12) {
                if let s = size {
                    HStack {
                        BigNumber(value: "\(Int(s.x.rounded()))", unit: "", label: "X (mm)")
                        Spacer()
                        BigNumber(value: "\(Int(s.y.rounded()))", unit: "", label: "Y (mm)")
                        Spacer()
                        BigNumber(value: "\(Int(s.z.rounded()))", unit: "", label: "Z (mm)")
                    }
                    Text("\(triCount) tam giác · \(url.lastPathComponent)")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView("Đang đọc lưới…")
                }
                HStack {
                    ShareLink(item: url) { Label("Gửi file", systemImage: "square.and.arrow.up") }
                    if let stl = stlURL {
                        Spacer()
                        ShareLink(item: stl) { Label("Gửi STL (mm)", systemImage: "cube") }
                    }
                }
            }
            .padding()
            .background(.regularMaterial)
        }
        .navigationTitle("Mô hình 3D")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        guard size == nil else { return }
        let src = url
        let meters = isMeters
        let r = await Task.detached(priority: .userInitiated) { () -> (SIMD3<Float>, Int, URL?) in
            let tris = MeshIO.triangles(from: src)
            var bb = MeshIO.boundingSizeMM(tris)        // giả định nguồn là mét
            if !meters { bb /= 1000 }
            var stl: URL?
            if src.pathExtension.lowercased() != "stl" && !tris.isEmpty {
                let out = src.deletingPathExtension().appendingPathExtension("stl")
                let scaled = meters ? tris : tris.map { $0 / 1000 }
                if (try? MeshIO.writeSTL(scaled, to: out)) != nil { stl = out }
            }
            return (bb, tris.count / 3, stl)
        }.value
        size = r.0
        triCount = r.1
        stlURL = r.2
    }
}

// MARK: - Tệp 3D: mở file có sẵn

struct FileImportView: View {
    @State private var picking = false
    @State private var opened: URL?
    @State private var errorText: String?

    private let allowed = ["stl", "obj", "usdz", "ply"]

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 56))
                .foregroundStyle(Color(red: 0.6, green: 0.58, blue: 1))
            Text("Mở file STL, OBJ, USDZ hoặc PLY để xem 3D, đo kích thước bao và đổi sang STL (mm).")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
            Button {
                picking = true
            } label: {
                Text("Chọn file 3D").font(.headline).frame(maxWidth: .infinity).padding()
            }
            .buttonStyle(.borderedProminent)
            .clipShape(Capsule())
            .padding(.horizontal, 40)
            if let e = errorText { Text(e).foregroundStyle(.red).font(.footnote) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appBackground.ignoresSafeArea())
        .navigationTitle("Tệp 3D")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data, .usdz, .item]) { result in
            switch result {
            case .success(let url):
                importFile(url)
            case .failure(let e):
                errorText = e.localizedDescription
            }
        }
        .navigationDestination(item: $opened) { u in ModelViewerScreen(url: u) }
    }

    private func importFile(_ url: URL) {
        guard allowed.contains(url.pathExtension.lowercased()) else {
            errorText = "Chỉ hỗ trợ STL, OBJ, USDZ, PLY"
            return
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let folder = FileStore.newFolder(prefix: ScanMode.file3D.folderPrefix)
        let dest = folder.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            errorText = nil
            opened = dest
        } catch {
            errorText = "Không mở được file: \(error.localizedDescription)"
        }
    }
}
