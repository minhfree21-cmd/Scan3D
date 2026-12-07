import SwiftUI
import ARKit
import SceneKit
import RealityKit
import AVFoundation
import RoomPlan
import CoreImage
import ImageIO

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
    /// Ảnh gốc độ phân giải đầy đủ (1920×1440) nén JPEG — dùng làm texture nét như Polycam
    var jpeg: Data? = nil
    /// Độ nét (phương sai Laplacian) — ảnh bị rung sẽ thấp
    var sharp: Float = 1
    /// Vị trí các mảnh lưới lúc chụp — ARKit hay chỉnh lại vị trí lưới về sau (trôi), dùng để bù
    var anchors: [UUID: simd_float4x4] = [:]
}

/// Bù trôi: ma trận thế giới→camera của từng ảnh, tính riêng cho từng mảnh lưới.
enum AnchorFix {
    static func views(mesh: ColoredMesh, kfs: [Keyframe]) -> [[simd_float4x4]] {
        let na = max(1, mesh.anchorIDs.count)
        return kfs.map { kf -> [simd_float4x4] in
            (0..<na).map { a -> simd_float4x4 in
                guard a < mesh.anchorIDs.count, a < mesh.anchorNow.count,
                      let cap = kf.anchors[mesh.anchorIDs[a]] else { return kf.view }
                return kf.view * cap * mesh.anchorNow[a].inverse
            }
        }
    }

    static func camPos(_ views: [[simd_float4x4]]) -> [[SIMD3<Float>]] {
        views.map { row -> [SIMD3<Float>] in
            row.map { v -> SIMD3<Float> in
                let c = v.inverse.columns.3
                return SIMD3<Float>(c.x, c.y, c.z)
            }
        }
    }
}

// MARK: - Bộ quét không gian (LiDAR)

final class SpaceScanner: NSObject, ObservableObject, RoomCaptureSessionDelegate {
    let arView = ARView(frame: .zero)
    @Published var areaM2: Float = 0
    @Published var paused = false
    @Published var keyframeCount = 0
    @Published var started = false
    /// 0 = tốt, 1 = hơi nhanh, 2 = quá nhanh
    @Published var speedLevel = 0
    /// Quét kèm sơ đồ tầng (RoomPlan chạy song song như Polycam)
    @Published var withPlan = true {
        didSet {
            guard !started else { return }
            if withPlan { if previewing { startRoom() } }
            else { roomSession?.stop(pauseARSession: false); roomSession = nil }
        }
    }
    @Published var planWalls = 0
    private(set) var keyframes: [Keyframe] = []

    private var lastKF = Date.distantPast
    private var lastKFPos = SIMD3<Float>(repeating: 1000)
    private var lastKFFwd = SIMD3<Float>(0, 0, -1)
    private var busy = false
    private var lastArea = Date.distantPast
    private var running = false
    private let queue = DispatchQueue(label: "scan3d.keyframe", qos: .userInitiated)
    static let maxKeyframes = 110
    static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var timer: Timer?
    private var roomSession: RoomCaptureSession?
    private var roomWait: CheckedContinuation<CapturedRoomData?, Never>?
    private let outlineRoot = AnchorEntity(world: .zero)
    private var lastOutline = Date.distantPast
    private var lastFix = Date.distantPast
    private var lastTickPos: SIMD3<Float>?
    private var lastTickFwd = SIMD3<Float>(0, 0, -1)
    private var lastTickTime: TimeInterval = 0
    private var speedEMA: Float = 0
    private var turnEMA: Float = 0
    private lazy var edgeMesh = MeshResource.generateBox(size: SIMD3<Float>(1, 0.008, 0.008))

    override init() {
        super.init()
        arView.scene.addAnchor(outlineRoot)
    }

    private var config: ARWorldTrackingConfiguration {
        let c = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { c.sceneReconstruction = .mesh }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { c.frameSemantics.insert(.sceneDepth) }
        c.planeDetection = [.horizontal, .vertical]
        // Video 4K (3840×2160): ảnh nét hơn mà KHÔNG có tiếng chụp
        if use4K, let f = Self.video4K { c.videoFormat = f }
        return c
    }

    /// Chỉ mở camera để xem trước (chưa ghi).
    func preview() {
        guard !running else { return }
        // Chạy luôn cấu hình quét (lưới LiDAR) để bấm ghi là có lưới ngay
        arView.session.run(config)
        previewing = true
        // Bật luôn sơ đồ tầng từ lúc xem trước → bấm ghi không bị khựng
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self, self.withPlan, !self.running else { return }
            self.startRoom()
        }
    }

    private func startRoom() {
        guard roomSession == nil, RoomCaptureSession.isSupported else { return }
        let rs = RoomCaptureSession(arSession: arView.session)
        rs.delegate = self
        roomSession = rs
        rs.run(configuration: RoomCaptureSession.Configuration())
    }

    /// Nếu máy không chạy được video 4K cùng lưới LiDAR → dùng video thường
    private func check4K() {
        guard use4K else { return }
        let f = arView.session.currentFrame
        let hasMesh = f?.anchors.contains { $0 is ARMeshAnchor } ?? false
        if f == nil || !hasMesh {
            use4K = false
            arView.session.run(config)
        }
    }

    func start() {
        guard !running else { return }
        running = true
        started = true
        startedAt = Date()
        // Giữ kiểu lưới nhiều màu của RealityKit khi quét
        arView.debugOptions.insert(.showSceneUnderstanding)
        if !previewing { arView.session.run(config) }
        if withPlan { startRoom() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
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
        previewing = false
        timer?.invalidate()
        timer = nil
        outlineRoot.children.removeAll()
        roomSession?.stop()
        roomSession = nil
        arView.session.pause()
    }

    /// Dừng RoomPlan, dựng sơ đồ tầng (CapturedRoom). Phiên AR vẫn chạy.
    @MainActor func finishPlan() async -> CapturedRoom? {
        guard let rs = roomSession else { return nil }
        let data: CapturedRoomData? = await withCheckedContinuation { c in
            roomWait = c
            rs.stop(pauseARSession: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.resumeRoom(nil) }
        }
        roomSession = nil
        outlineRoot.children.removeAll()
        guard let d = data else { return nil }
        return try? await RoomBuilder(options: [.beautifyObjects]).capturedRoom(from: d)
    }

    private func resumeRoom(_ d: CapturedRoomData?) {
        if let c = roomWait {
            roomWait = nil
            c.resume(returning: d)
        }
    }

    // MARK: RoomPlan
    func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        DispatchQueue.main.async { self.drawOutlines(room) }
    }

    func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        DispatchQueue.main.async { self.resumeRoom(data) }
    }

    /// Vẽ khung trắng của tường, cửa, đồ vật lên camera (giống Polycam).
    private func drawOutlines(_ room: CapturedRoom) {
        guard started, roomSession != nil, Date().timeIntervalSince(lastOutline) > 0.8 else { return }
        lastOutline = Date()
        planWalls = room.walls.count
        outlineRoot.children.removeAll()
        let mat = UnlitMaterial(color: .white)
        for s in room.walls + room.doors + room.windows + room.openings {
            let e = Entity()
            e.transform = Transform(matrix: s.transform)
            let w = s.dimensions.x / 2, h = s.dimensions.y / 2
            let c = [SIMD3<Float>(-w, -h, 0), SIMD3<Float>(w, -h, 0), SIMD3<Float>(w, h, 0), SIMD3<Float>(-w, h, 0)]
            for i in 0..<4 { e.addChild(edge(c[i], c[(i + 1) % 4], mat)) }
            outlineRoot.addChild(e)
        }
        for o in room.objects {
            let e = Entity()
            e.transform = Transform(matrix: o.transform)
            let d = o.dimensions / 2
            var pts: [SIMD3<Float>] = []
            for sx in [-1, 1] as [Float] { for sy in [-1, 1] as [Float] { for sz in [-1, 1] as [Float] {
                pts.append(SIMD3<Float>(sx * d.x, sy * d.y, sz * d.z))
            } } }
            for i in 0..<8 {
                for j in (i + 1)..<8 {
                    let diff = pts[i] - pts[j]
                    let nz = (diff.x != 0 ? 1 : 0) + (diff.y != 0 ? 1 : 0) + (diff.z != 0 ? 1 : 0)
                    if nz == 1 { e.addChild(edge(pts[i], pts[j], mat)) }
                }
            }
            outlineRoot.addChild(e)
        }
    }

    private func edge(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ mat: UnlitMaterial) -> ModelEntity {
        let len = simd_distance(a, b)
        let m = ModelEntity(mesh: edgeMesh, materials: [mat])
        m.position = (a + b) / 2
        m.scale = SIMD3<Float>(max(len, 0.001), 1, 1)
        if len > 0 { m.orientation = simd_quatf(from: SIMD3<Float>(1, 0, 0), to: (b - a) / len) }
        return m
    }

    // MARK: Mỗi 0,1 s lấy khung hình hiện tại
    private func tick() {
        guard running, !paused else { return }
        guard let frame = arView.session.currentFrame else {
            // Máy không chạy được 4K cùng lưới LiDAR → quay về video thường
            if use4K && Date().timeIntervalSince(startedAt) > 3 {
                use4K = false
                arView.session.run(config)
            }
            return
        }
        // RoomPlan có thể tắt lưới của phiên AR → bật lại
        if Date().timeIntervalSince(lastFix) > 3 {
            let wt = arView.session.configuration as? ARWorldTrackingConfiguration
            let noDepth = frame.sceneDepth == nil && depthFixes < 2
            if noDepth { depthFixes += 1 }
            if wt?.sceneReconstruction != .mesh || noDepth {
                lastFix = Date()
                arView.session.run(config)
            }
        }
        let lbl = frame.camera.imageResolution.width >= 3000 ? "4K" : "HD"
        if lbl != resLabel { resLabel = lbl }
        updateSpeed(frame)
        handle(frame)
    }

    private func updateSpeed(_ frame: ARFrame) {
        let t = frame.camera.transform
        let pos = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let fwd = -SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)
        let now = frame.timestamp
        if let lp = lastTickPos, now > lastTickTime {
            let dt = Float(now - lastTickTime)
            let v = simd_distance(pos, lp) / dt
            let w = acos(min(1, max(-1, simd_dot(fwd, lastTickFwd)))) * 180 / .pi / dt
            speedEMA = speedEMA * 0.7 + v * 0.3
            turnEMA = turnEMA * 0.7 + w * 0.3
            let lvl = (speedEMA > 0.8 || turnEMA > 80) ? 2 : (speedEMA > 0.45 || turnEMA > 45) ? 1 : 0
            if lvl != speedLevel { speedLevel = lvl }
        }
        lastTickPos = pos
        lastTickFwd = fwd
        lastTickTime = now
    }

    private func handle(_ frame: ARFrame) {
        updateArea(frame)
        guard !paused, !busy, keyframes.count < Self.maxKeyframes, speedLevel < 2 else { return }
        guard case .normal = frame.camera.trackingState else { return }
        let now = Date()
        guard now.timeIntervalSince(lastKF) > 0.45 else { return }
        let t = frame.camera.transform
        let pos = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let fwd = -SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)
        let moved = simd_distance(pos, lastKFPos)
        let turned = acos(min(1, max(-1, simd_dot(fwd, lastKFFwd)))) * 180 / .pi
        guard moved > 0.2 || turned > 15 else { return }
        lastKF = now
        lastKFPos = pos
        lastKFFwd = fwd
        busy = true
        process(frame)
    }

    private func process(_ frame: ARFrame) {
        let t = frame.camera.transform
        let pos = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let pb = frame.capturedImage
        let dm = frame.sceneDepth?.depthMap
        let K = frame.camera.intrinsics
        let res = frame.camera.imageResolution
        let view = t.inverse
        var anc: [UUID: simd_float4x4] = [:]
        for case let a as ARMeshAnchor in frame.anchors { anc[a.identifier] = a.transform }
        queue.async { [weak self] in
            var kf = SpaceScanner.makeKeyframe(pb: pb, depth: dm, K: K, res: res, view: view, pos: pos)
            kf?.anchors = anc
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

    static let video4K = ARWorldTrackingConfiguration.recommendedVideoFormatFor4KResolution
    private var use4K = false   // iPhone không chạy 4K cùng lưới LiDAR → dùng video thường để lưới hiện ngay
    private var startedAt = Date()
    private var previewing = false
    private var depthFixes = 0
    @Published var resLabel = ""

    static func makeKeyframe(pb: CVPixelBuffer, depth: CVPixelBuffer?, K: simd_float3x3, res: CGSize,
                             view: simd_float4x4, pos: SIMD3<Float>) -> Keyframe? {
        guard CVPixelBufferGetPlaneCount(pb) >= 2 else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        // Ảnh nhỏ (~640 px) để chọn ảnh/tô màu; ảnh gốc giữ dạng JPEG làm texture
        let step = max(1, CVPixelBufferGetWidthOfPlane(pb, 0) / 640)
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
        // Độ nét: phương sai Laplacian trên ảnh xám (bước 2)
        var sum: Double = 0, sum2: Double = 0, cnt: Double = 0
        var yy = 2
        while yy < H - 2 {
            var xx = 2
            while xx < W - 2 {
                func L(_ x: Int, _ y: Int) -> Double {
                    let o = (y * W + x) * 3
                    return Double(rgb[o + 1])
                }
                let lap = 4 * L(xx, yy) - L(xx - 1, yy) - L(xx + 1, yy) - L(xx, yy - 1) - L(xx, yy + 1)
                sum += lap; sum2 += lap * lap; cnt += 1
                xx += 2
            }
            yy += 2
        }
        let sharp = cnt > 0 ? Float(sum2 / cnt - (sum / cnt) * (sum / cnt)) : 1
        // JPEG độ phân giải đầy đủ
        let ci = CIImage(cvPixelBuffer: pb)
        let jpg = ciContext.jpegRepresentation(of: ci, colorSpace: CGColorSpaceCreateDeviceRGB(),
                                               options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.82])
        return Keyframe(rgb: rgb, w: W, h: H, depth: dvals, dw: dw, dh: dh,
                        fx: K[0][0] * sx, fy: K[1][1] * sy, cx: K[2][0] * sx, cy: K[2][1] * sy,
                        view: view, pos: pos, jpeg: jpg, sharp: max(sharp, 1))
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
            let ai = Int32(mesh.anchorIDs.count)
            mesh.anchorIDs.append(a.identifier)
            mesh.anchorNow.append(t)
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
                mesh.anchorIdx.append(ai)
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
    static func colorize(_ mesh: inout ColoredMesh, keyframes: [Keyframe], views: [[simd_float4x4]], cams: [[SIMD3<Float>]],
                         vis: [VisBuffer], progress: (Double) -> Void) {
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
            let an = mesh.anchor(i)
            for (k, kf) in keyframes.enumerated() {
                let pc = views[k][an] * SIMD4<Float>(p.x, p.y, p.z, 1)
                let z = -pc.z
                if z < 0.1 || z > 5 { continue }
                let u = kf.fx * pc.x / z + kf.cx
                let v = kf.fy * (-pc.y) / z + kf.cy
                if u < 0 || v < 0 || u >= Float(kf.w - 1) || v >= Float(kf.h - 1) { continue }
                let toCam = simd_normalize(cams[k][an] - p)
                let facing = simd_dot(nor, toCam)
                if facing < 0.15 { continue }
                if k < vis.count && !vis[k].visible(p, an) { continue }
                // Ảnh lệch so với lưới (iPhone trôi vị trí) → độ sâu đo lúc chụp không khớp → bỏ
                if kf.dw > 0 {
                    let du = min(kf.dw - 1, Int(u * Float(kf.dw) / Float(kf.w)))
                    let dv = min(kf.dh - 1, Int(v * Float(kf.dh) / Float(kf.h)))
                    let d = kf.depth[dv * kf.dw + du]
                    if d > 0 && abs(d - z) > 0.04 + 0.02 * z { continue }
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
