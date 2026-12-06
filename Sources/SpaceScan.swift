import SwiftUI
import ARKit
import SceneKit
import RealityKit
import AVFoundation

// MARK: - Khung hình lưu lại để tô màu

struct Keyframe {
    let rgb: [UInt8]          // RGB, w*h*3
    let w: Int
    let h: Int
    let depth: [Float]        // mét, dw*dh (có thể rỗng)
    let dw: Int
    let dh: Int
    let fx: Float, fy: Float, cx: Float, cy: Float
    let view: simd_float4x4   // thế giới -> camera
    let pos: SIMD3<Float>
}

// MARK: - Bộ quét không gian (LiDAR)

final class SpaceScanner: NSObject, ObservableObject, ARSessionDelegate {
    let arView = ARView(frame: .zero)
    @Published var areaM2: Float = 0
    @Published var paused = false
    @Published var keyframeCount = 0
    private(set) var keyframes: [Keyframe] = []

    private var lastKF = Date.distantPast
    private var lastKFPos = SIMD3<Float>(repeating: 1000)
    private var lastKFFwd = SIMD3<Float>(0, 0, -1)
    private var busy = false
    private var lastArea = Date.distantPast
    private var running = false
    private let queue = DispatchQueue(label: "scan3d.keyframe", qos: .userInitiated)
    static let maxKeyframes = 160

    override init() {
        super.init()
        arView.session.delegate = self
        // Giữ kiểu lưới nhiều màu của RealityKit khi quét
        arView.debugOptions.insert(.showSceneUnderstanding)
    }

    private var config: ARWorldTrackingConfiguration {
        let c = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { c.sceneReconstruction = .mesh }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { c.frameSemantics.insert(.sceneDepth) }
        return c
    }

    func start() {
        guard !running else { return }
        running = true
        arView.session.run(config)
        // Khóa phơi sáng & cân bằng trắng sau 1.5 s để màu các ảnh đồng đều (ít vết nối)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard let dev = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera else { return }
            do {
                try dev.lockForConfiguration()
                if dev.isExposureModeSupported(.locked) { dev.exposureMode = .locked }
                if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
                dev.unlockForConfiguration()
            } catch {}
        }
    }

    func togglePause() {
        if paused {
            arView.session.run(config)
            paused = false
        } else {
            arView.session.pause()
            paused = true
        }
    }

    func stop() {
        running = false
        arView.session.pause()
    }

    // Mỗi khung hình camera
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        updateArea(frame)
        guard !paused, !busy, keyframes.count < Self.maxKeyframes else { return }
        guard case .normal = frame.camera.trackingState else { return }
        let now = Date()
        guard now.timeIntervalSince(lastKF) > 0.3 else { return }
        let t = frame.camera.transform
        let pos = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let fwd = -SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)
        let moved = simd_distance(pos, lastKFPos)
        let turned = acos(min(1, max(-1, simd_dot(fwd, lastKFFwd)))) * 180 / .pi
        guard moved > 0.12 || turned > 10 else { return }
        lastKF = now
        lastKFPos = pos
        lastKFFwd = fwd
        busy = true
        let pb = frame.capturedImage
        let dm = frame.sceneDepth?.depthMap
        let K = frame.camera.intrinsics
        let res = frame.camera.imageResolution
        let view = t.inverse
        queue.async { [weak self] in
            let kf = SpaceScanner.makeKeyframe(pb: pb, depth: dm, K: K, res: res, view: view, pos: pos)
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let kf = kf {
                    self.keyframes.append(kf)
                    self.keyframeCount = self.keyframes.count
                }
                self.busy = false
            }
        }
    }

    static func makeKeyframe(pb: CVPixelBuffer, depth: CVPixelBuffer?, K: simd_float3x3, res: CGSize,
                             view: simd_float4x4, pos: SIMD3<Float>) -> Keyframe? {
        guard CVPixelBufferGetPlaneCount(pb) >= 2 else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let step = 3
        let W = CVPixelBufferGetWidthOfPlane(pb, 0) / step
        let H = CVPixelBufferGetHeightOfPlane(pb, 0) / step
        guard W > 0, H > 0,
              let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return nil }
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let cRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let yp = yBase.assumingMemoryBound(to: UInt8.self)
        let cp = cBase.assumingMemoryBound(to: UInt8.self)
        var rgb = [UInt8](repeating: 0, count: W * H * 3)
        for y in 0..<H {
            for x in 0..<W {
                let Y = Float(yp[(y * step) * yRow + x * step])
                let ci = (y * step / 2) * cRow + (x * step / 2) * 2
                let cb = Float(cp[ci]) - 128
                let cr = Float(cp[ci + 1]) - 128
                let r = Y + 1.402 * cr
                let g = Y - 0.344136 * cb - 0.714136 * cr
                let b = Y + 1.772 * cb
                let o = (y * W + x) * 3
                rgb[o] = UInt8(max(0, min(255, r)))
                rgb[o + 1] = UInt8(max(0, min(255, g)))
                rgb[o + 2] = UInt8(max(0, min(255, b)))
            }
        }
        var dvals: [Float] = []
        var dw = 0, dh = 0
        if let d = depth {
            CVPixelBufferLockBaseAddress(d, .readOnly)
            dw = CVPixelBufferGetWidth(d)
            dh = CVPixelBufferGetHeight(d)
            let row = CVPixelBufferGetBytesPerRow(d)
            if let base = CVPixelBufferGetBaseAddress(d) {
                dvals = [Float](repeating: 0, count: dw * dh)
                for y in 0..<dh {
                    let p = base.advanced(by: y * row).assumingMemoryBound(to: Float32.self)
                    for x in 0..<dw { dvals[y * dw + x] = p[x] }
                }
            }
            CVPixelBufferUnlockBaseAddress(d, .readOnly)
        }
        let sx = Float(W) / Float(res.width)
        let sy = Float(H) / Float(res.height)
        return Keyframe(rgb: rgb, w: W, h: H, depth: dvals, dw: dw, dh: dh,
                        fx: K[0][0] * sx, fy: K[1][1] * sy, cx: K[2][0] * sx, cy: K[2][1] * sy,
                        view: view, pos: pos)
    }

    /// Ước tính diện tích sàn (m²) từ các tam giác nằm ngang phía dưới.
    private func updateArea(_ frame: ARFrame) {
        guard Date().timeIntervalSince(lastArea) > 1 else { return }
        lastArea = Date()
        let camY = frame.camera.transform.columns.3.y
        var area: Float = 0
        for case let a as ARMeshAnchor in frame.anchors {
            let g = a.geometry
            let v = g.vertices
            let f = g.faces
            guard f.indexCountPerPrimitive == 3 else { continue }
            let vb = v.buffer.contents()
            let fb = f.buffer.contents()
            let t = a.transform
            for fi in 0..<f.count {
                var p = [SIMD3<Float>](repeating: .zero, count: 3)
                for k in 0..<3 {
                    let ip = fb.advanced(by: (fi * 3 + k) * f.bytesPerIndex)
                    let idx = f.bytesPerIndex == 4
                        ? Int(ip.assumingMemoryBound(to: UInt32.self).pointee)
                        : Int(ip.assumingMemoryBound(to: UInt16.self).pointee)
                    let vp = vb.advanced(by: v.offset + v.stride * idx).assumingMemoryBound(to: Float.self)
                    let w = t * SIMD4<Float>(vp[0], vp[1], vp[2], 1)
                    p[k] = SIMD3(w.x, w.y, w.z)
                }
                let c = simd_cross(p[1] - p[0], p[2] - p[0])
                let len = simd_length(c)
                if len > 0, abs(c.y) / len > 0.9, p[0].y < camY - 0.6 { area += len / 2 }
            }
        }
        areaM2 = area
    }

    /// Gom lưới của tất cả anchor thành 1 lưới (mét, toạ độ thế giới).
    func buildMesh() -> ColoredMesh {
        var mesh = ColoredMesh()
        guard let anchors = arView.session.currentFrame?.anchors else { return mesh }
        for case let a as ARMeshAnchor in anchors {
            let g = a.geometry
            let v = g.vertices
            let nrm = g.normals
            let f = g.faces
            guard f.indexCountPerPrimitive == 3 else { continue }
            let base = UInt32(mesh.positions.count)
            let t = a.transform
            let rot = simd_float3x3(SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z),
                                    SIMD3(t.columns.1.x, t.columns.1.y, t.columns.1.z),
                                    SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z))
            let vb = v.buffer.contents()
            let nb = nrm.buffer.contents()
            for i in 0..<v.count {
                let vp = vb.advanced(by: v.offset + v.stride * i).assumingMemoryBound(to: Float.self)
                let w = t * SIMD4<Float>(vp[0], vp[1], vp[2], 1)
                mesh.positions.append(SIMD3(w.x, w.y, w.z))
                let np = nb.advanced(by: nrm.offset + nrm.stride * i).assumingMemoryBound(to: Float.self)
                let n = rot * SIMD3<Float>(np[0], np[1], np[2])
                let l = simd_length(n)
                mesh.normals.append(l > 0 ? n / l : SIMD3(0, 1, 0))
            }
            let fb = f.buffer.contents()
            for k in 0..<(f.count * 3) {
                let ip = fb.advanced(by: k * f.bytesPerIndex)
                let idx = f.bytesPerIndex == 4
                    ? ip.assumingMemoryBound(to: UInt32.self).pointee
                    : UInt32(ip.assumingMemoryBound(to: UInt16.self).pointee)
                mesh.indices.append(base + idx)
            }
        }
        return mesh
    }
}

// MARK: - Tô màu lưới từ các khung hình camera

enum MeshColorizer {
    static func colorize(_ mesh: inout ColoredMesh, keyframes: [Keyframe], progress: (Double) -> Void) {
        let n = mesh.positions.count
        var colors = [SIMD3<UInt8>](repeating: SIMD3(170, 170, 170), count: n)
        let chunk = max(1, n / 50)
        for i in 0..<n {
            let p = mesh.positions[i]
            let nor = mesh.normals[i]
            var bestK = [-1, -1, -1]
            var bestS = [Float.greatestFiniteMagnitude, .greatestFiniteMagnitude, .greatestFiniteMagnitude]
            var bestU: [Float] = [0, 0, 0]
            var bestV: [Float] = [0, 0, 0]
            for (k, kf) in keyframes.enumerated() {
                let pc = kf.view * SIMD4<Float>(p.x, p.y, p.z, 1)
                let z = -pc.z
                if z < 0.1 || z > 5 { continue }
                let u = kf.fx * pc.x / z + kf.cx
                let v = kf.fy * (-pc.y) / z + kf.cy
                if u < 0 || v < 0 || u >= Float(kf.w - 1) || v >= Float(kf.h - 1) { continue }
                let toCam = simd_normalize(kf.pos - p)
                let facing = simd_dot(nor, toCam)
                if facing < 0.15 { continue }
                if kf.dw > 0 {
                    let du = min(kf.dw - 1, Int(u * Float(kf.dw) / Float(kf.w)))
                    let dv = min(kf.dh - 1, Int(v * Float(kf.dh) / Float(kf.h)))
                    let d = kf.depth[dv * kf.dw + du]
                    if d > 0 && abs(d - z) > 0.05 + 0.03 * z { continue }
                }
                let ex = u / Float(kf.w) - 0.5, ey = v / Float(kf.h) - 0.5
                let score = z * (1 + 2.5 * (ex * ex + ey * ey)) / facing
                // chèn vào top 3
                var slot = -1
                for s in 0..<3 where score < bestS[s] { slot = s; break }
                if slot >= 0 {
                    var s = 2
                    while s > slot {
                        bestS[s] = bestS[s - 1]; bestK[s] = bestK[s - 1]
                        bestU[s] = bestU[s - 1]; bestV[s] = bestV[s - 1]
                        s -= 1
                    }
                    bestS[slot] = score; bestK[slot] = k; bestU[slot] = u; bestV[slot] = v
                }
            }
            if bestK[0] >= 0 {
                var acc = SIMD3<Float>(0, 0, 0)
                var wsum: Float = 0
                for s in 0..<3 where bestK[s] >= 0 {
                    // chỉ trộn các ảnh gần bằng ảnh tốt nhất để giữ độ nét
                    if bestS[s] > bestS[0] * 1.6 { continue }
                    let w: Float = 1 / (bestS[s] * bestS[s])
                    acc += sample(keyframes[bestK[s]], bestU[s], bestV[s]) * w
                    wsum += w
                }
                let c = acc / max(wsum, 1e-6)
                colors[i] = SIMD3(UInt8(max(0, min(255, c.x))), UInt8(max(0, min(255, c.y))), UInt8(max(0, min(255, c.z))))
            }
            if i % chunk == 0 { progress(Double(i) / Double(n)) }
        }
        mesh.colors = colors
        progress(1)
    }

    private static func sample(_ kf: Keyframe, _ u: Float, _ v: Float) -> SIMD3<Float> {
        let x0 = Int(u), y0 = Int(v)
        let fx = u - Float(x0), fy = v - Float(y0)
        func px(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let o = (y * kf.w + x) * 3
            return SIMD3(Float(kf.rgb[o]), Float(kf.rgb[o + 1]), Float(kf.rgb[o + 2]))
        }
        let w00: Float = (1 - fx) * (1 - fy)
        let w10: Float = fx * (1 - fy)
        let w01: Float = (1 - fx) * fy
        let w11: Float = fx * fy
        var c: SIMD3<Float> = px(x0, y0) * w00
        c += px(x0 + 1, y0) * w10
        c += px(x0, y0 + 1) * w01
        c += px(x0 + 1, y0 + 1) * w11
        return c
    }
}

// MARK: - Giao diện quét

struct ARViewContainer: UIViewRepresentable {
    let view: ARView
    func makeUIView(context: Context) -> ARView { view }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

/// Khung màn hình quét kiểu Polycam: thanh đen trên/dưới, camera ở giữa.
struct ScanChrome<Camera: View, Overlay: View>: View {
    let modeTitle: String
    let paused: Bool
    var doneEnabled: Bool = true
    var busy: Bool = false
    let onClose: () -> Void
    let onPause: () -> Void
    let onDone: () -> Void
    @ViewBuilder let camera: () -> Camera
    @ViewBuilder let overlay: () -> Overlay

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                GlassCircleButton(systemName: "xmark", size: 50, action: onClose)
            }
            .padding(.horizontal, 20)
            .frame(height: 74)

            ZStack(alignment: .top) {
                camera()
                overlay()
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, 6)

            HStack(spacing: 0) {
                VStack(spacing: 6) {
                    HStack(spacing: 10) {
                        Text(modeTitle).font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.up").font(.caption.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 13)
                    .overlay(Capsule().stroke(Color.white.opacity(0.45), lineWidth: 1.5))
                    Text("Chế độ").font(.caption2).foregroundStyle(.white.opacity(0.35))
                }
                .frame(maxWidth: .infinity)

                Button(action: onPause) {
                    ZStack {
                        Circle().stroke(Color.white, lineWidth: 5).frame(width: 82, height: 82)
                        Image(systemName: paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 92, height: 92)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(busy)

                Button(action: onDone) {
                    HStack(spacing: 8) {
                        if busy { ProgressView().tint(.black) } else { Image(systemName: "checkmark") }
                        Text("Hoàn tất")
                    }
                    .font(.headline)
                    .foregroundStyle(doneEnabled ? Color.black : Color.white.opacity(0.6))
                    .padding(.horizontal, 20).padding(.vertical, 15)
                    .background(
                        Capsule().fill(doneEnabled
                            ? AnyShapeStyle(LinearGradient(colors: [accentGreen, accentYellow], startPoint: .leading, endPoint: .trailing))
                            : AnyShapeStyle(Color.clear))
                    )
                    .overlay(Capsule().stroke(Color.white.opacity(doneEnabled ? 0 : 0.4), lineWidth: 1.5))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!doneEnabled || busy)
                .frame(maxWidth: .infinity)
            }
            .frame(height: 150)
        }
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct SpaceScanView: View {
    enum Phase { case scanning, review, processing, done(URL) }
    enum Quality: String, CaseIterable { case fast = "Nhanh", detail = "Chi tiết" }

    @StateObject private var scanner = SpaceScanner()
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .scanning
    @State private var progress: Double = 0
    @State private var stepText = "Đang chuẩn bị…"
    @State private var previewNode: SCNNode?
    @State private var reviewMesh = ColoredMesh()
    @State private var quality: Quality = .detail
    @State private var errorText: String?

    var body: some View {
        Group {
            switch phase {
            case .scanning: scanningScreen
            case .review: reviewScreen
            case .processing: processingScreen
            case .done(let folder): ModelViewerScreen(folder: folder)
            }
        }
        .onAppear { scanner.start() }
        .onDisappear { scanner.stop() }
    }

    private var scanningScreen: some View {
        ScanChrome(modeTitle: "Không gian", paused: scanner.paused,
                   onClose: { dismiss() },
                   onPause: { scanner.togglePause() },
                   onDone: { review() }) {
            ARViewContainer(view: scanner.arView)
        } overlay: {
            VStack(alignment: .leading, spacing: 8) {
                IslandPill(text: String(format: "≈ %.0f m²", scanner.areaM2),
                           tint: accentYellow, systemName: "square.dashed")
                IslandPill(text: "\(scanner.keyframeCount) ảnh", tint: accentGreen, systemName: "camera.fill")
                if let e = errorText {
                    IslandPill(text: e, tint: .orange, systemName: "exclamationmark.triangle.fill")
                }
            }
        }
    }

    /// Bước xem lại trước khi xử lý (giống Polycam).
    private var reviewScreen: some View {
        ZStack {
            Color(red: 0.07, green: 0.08, blue: 0.08).ignoresSafeArea()
            VStack(spacing: 0) {
                if let n = previewNode {
                    MeshSceneView(node: n).frame(maxHeight: .infinity)
                } else {
                    Spacer()
                }
                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        GlassCircleButton(systemName: "xmark", size: 50) { dismiss() }
                        Spacer()
                        GlassCapsuleButton(title: "Quét tiếp", systemName: "plus") {
                            previewNode = nil
                            scanner.togglePause()
                            phase = .scanning
                        }
                        Button { process() } label: {
                            HStack(spacing: 8) { Image(systemName: "checkmark"); Text("Xử lý") }
                                .font(.headline).foregroundStyle(.black)
                                .padding(.horizontal, 24).padding(.vertical, 15)
                                .background(Capsule().fill(LinearGradient(colors: [accentGreen, accentYellow],
                                                                          startPoint: .leading, endPoint: .trailing)))
                        }
                        .buttonStyle(.plain)
                    }
                    HStack(spacing: 8) {
                        ForEach(Quality.allCases, id: \.self) { q in
                            Button { quality = q } label: {
                                VStack(spacing: 6) {
                                    Image(systemName: q == .fast ? "bolt.fill" : "photo.fill")
                                        .font(.title3)
                                    Text(q.rawValue).font(.subheadline.weight(.semibold))
                                    Text(q == .fast ? "Màu điểm · vài giây" : "Dán ảnh · nét như Polycam")
                                        .font(.caption2).foregroundStyle(.white.opacity(0.6))
                                }
                                .foregroundStyle(quality == q ? accentGreen : .white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(quality == q ? Color.black : Color.white.opacity(0.06)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.08)))
                    Text("\(reviewMesh.indices.count / 3) tam giác · \(scanner.keyframeCount) ảnh · có kèm sơ đồ tầng")
                        .font(.caption).foregroundStyle(.white.opacity(0.55))
                }
                .padding(18)
                .glass(RoundedRectangle(cornerRadius: 30, style: .continuous))
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var processingScreen: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 0) {
                if let n = previewNode {
                    MeshSceneView(node: n).frame(maxHeight: .infinity)
                } else {
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(stepText).font(.system(.headline, design: .rounded))
                        Spacer()
                        Text("\(Int(progress * 100))%")
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(accentGreen)
                    }
                    ProgressView(value: progress)
                        .tint(accentGreen)
                    Text("Giữ Scan3D mở khi đang xử lý")
                        .font(.footnote).foregroundStyle(.white.opacity(0.6))
                }
                .padding(22)
                .glass(RoundedRectangle(cornerRadius: 30, style: .continuous))
                .padding(16)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func review() {
        let mesh = scanner.buildMesh()
        guard !mesh.indices.isEmpty else {
            errorText = "Chưa có lưới, quét thêm"
            return
        }
        errorText = nil
        if !scanner.paused { scanner.togglePause() }
        reviewMesh = mesh
        previewNode = SCNNode(geometry: mesh.scnGeometry(normalColors: true))
        phase = .review
    }

    private func process() {
        let mesh = reviewMesh
        let kfs = scanner.keyframes
        let detail = quality == .detail
        scanner.stop()
        stepText = "Đang làm sạch lưới…"
        progress = 0
        phase = .processing
        Task.detached(priority: .userInitiated) {
            var mesh = mesh
            mesh.weld()
            mesh.removeSmallPieces()
            await MainActor.run { stepText = "Đang tô màu…" }
            MeshColorizer.colorize(&mesh, keyframes: kfs) { p in
                Task { @MainActor in progress = p * (detail ? 0.35 : 0.8) }
            }
            let folder = FileStore.newFolder(prefix: ScanMode.space3D.folderPrefix)
            if detail {
                await MainActor.run { stepText = "Đang dán ảnh lên bề mặt…" }
                let texDir = folder.appendingPathComponent("Textured", isDirectory: true)
                try? FileManager.default.createDirectory(at: texDir, withIntermediateDirectories: true)
                TextureBaker.bake(mesh: mesh, keyframes: kfs, to: texDir) { p in
                    Task { @MainActor in progress = 0.35 + p * 0.5 }
                }
                TextureBaker.zip(texDir, to: folder.appendingPathComponent("Textured.zip"))
            }
            await MainActor.run { stepText = "Đang vẽ sơ đồ tầng…"; progress = 0.88 }
            try? MeshPlanExporter.makePDF(mesh, title: "SƠ ĐỒ TẦNG – \(folder.lastPathComponent)",
                                          url: folder.appendingPathComponent("SoDoTang.pdf"))
            await MainActor.run { stepText = "Đang lưu file…"; progress = 0.92 }
            try? PLYIO.write(mesh, to: folder.appendingPathComponent("Model.ply"))
            try? mesh.writeOBJ(to: folder.appendingPathComponent("Model.obj"))
            try? MeshIO.writeSTL(mesh.triangleSoup(), to: folder.appendingPathComponent("Model.stl"))
            await MainActor.run {
                progress = 1
                phase = .done(folder)
            }
        }
    }
}
