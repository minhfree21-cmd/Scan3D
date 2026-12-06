import SwiftUI
import ARKit
import RealityKit

struct ARViewContainer: UIViewRepresentable {
    let view: ARView
    func makeUIView(context: Context) -> ARView { view }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

// MARK: - Không gian 3D (lưới LiDAR)

final class SpaceScanner: NSObject, ObservableObject, ARSessionDelegate {
    let arView = ARView(frame: .zero)
    @Published var faceCount = 0
    private var lastUpdate = Date.distantPast
    private var running = false

    func start() {
        guard !running, ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) else { return }
        running = true
        let cfg = ARWorldTrackingConfiguration()
        cfg.sceneReconstruction = .mesh
        arView.debugOptions.insert(.showSceneUnderstanding)
        arView.session.delegate = self
        arView.session.run(cfg)
    }

    func stop() {
        guard running else { return }
        running = false
        arView.session.pause()
    }

    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) { refresh(session) }
    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) { refresh(session) }

    private func refresh(_ session: ARSession) {
        guard Date().timeIntervalSince(lastUpdate) > 0.5 else { return }
        lastUpdate = Date()
        let n = session.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor }
            .reduce(0) { $0 + $1.geometry.faces.count } ?? 0
        DispatchQueue.main.async { self.faceCount = n }
    }

    /// Lấy toàn bộ tam giác (mét, toạ độ thế giới).
    func triangles() -> [SIMD3<Float>] {
        guard let anchors = arView.session.currentFrame?.anchors.compactMap({ $0 as? ARMeshAnchor }) else { return [] }
        var out: [SIMD3<Float>] = []
        for a in anchors {
            let g = a.geometry
            let v = g.vertices
            let f = g.faces
            guard f.indexCountPerPrimitive == 3 else { continue }
            let vbase = v.buffer.contents()
            let fbase = f.buffer.contents()
            out.reserveCapacity(out.count + f.count * 3)
            for fi in 0..<f.count {
                for k in 0..<3 {
                    let ip = fbase.advanced(by: (fi * 3 + k) * f.bytesPerIndex)
                    let idx = f.bytesPerIndex == 4
                        ? Int(ip.assumingMemoryBound(to: UInt32.self).pointee)
                        : Int(ip.assumingMemoryBound(to: UInt16.self).pointee)
                    guard idx < v.count else { continue }
                    let vp = vbase.advanced(by: v.offset + v.stride * idx).assumingMemoryBound(to: Float.self)
                    let w = a.transform * SIMD4<Float>(vp[0], vp[1], vp[2], 1)
                    out.append(SIMD3(w.x, w.y, w.z))
                }
            }
        }
        return out
    }
}

struct SpaceScanView: View {
    @StateObject private var scanner = SpaceScanner()
    @State private var saving = false
    @State private var result: URL?
    @State private var errorText: String?

    var body: some View {
        ZStack(alignment: .bottom) {
            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
                ARViewContainer(view: scanner.arView).ignoresSafeArea()
            } else {
                Text("Máy không hỗ trợ quét không gian (cần LiDAR).")
            }
            VStack(spacing: 10) {
                Text(errorText ?? "Quét chậm khắp không gian · \(scanner.faceCount) tam giác")
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                if saving {
                    ProgressView("Đang lưu lưới 3D…")
                        .padding()
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                } else {
                    Button { save() } label: {
                        Text("Xong & lưu").font(.headline).frame(maxWidth: .infinity).padding()
                    }
                    .buttonStyle(.borderedProminent)
                    .clipShape(Capsule())
                }
            }
            .padding(24)
        }
        .navigationTitle("Không gian 3D")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { scanner.start() }
        .onDisappear { scanner.stop() }
        .navigationDestination(item: $result) { url in ModelViewerScreen(url: url) }
    }

    private func save() {
        let tris = scanner.triangles()
        guard !tris.isEmpty else {
            errorText = "Chưa có dữ liệu, quét thêm rồi bấm lại"
            return
        }
        saving = true
        scanner.stop()
        Task.detached(priority: .userInitiated) {
            let folder = FileStore.newFolder(prefix: ScanMode.space3D.folderPrefix)
            let obj = folder.appendingPathComponent("KhongGian.obj")
            let stl = folder.appendingPathComponent("KhongGian.stl")
            try? MeshIO.writeOBJ(tris, to: obj)
            try? MeshIO.writeSTL(tris, to: stl)
            await MainActor.run {
                saving = false
                result = obj
            }
        }
    }
}
