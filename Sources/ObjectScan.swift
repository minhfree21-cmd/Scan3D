import SwiftUI
import RealityKit
import QuickLook

@MainActor
final class ObjectScanModel: ObservableObject {
    enum Phase {
        case capturing
        case reconstructing(Double)
        case done(URL)
        case failed(String)
    }

    @Published var session: ObjectCaptureSession?
    @Published var state: ObjectCaptureSession.CaptureState = .initializing
    @Published var phase: Phase = .capturing

    let folder: URL
    let imagesDir: URL
    let checkpointDir: URL
    private var started = false

    init() {
        folder = FileStore.newFolder(prefix: "Vat")
        imagesDir = folder.appendingPathComponent("Images", isDirectory: true)
        checkpointDir = folder.appendingPathComponent("Checkpoint", isDirectory: true)
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: checkpointDir, withIntermediateDirectories: true)
    }

    func start() {
        guard !started, ObjectCaptureSession.isSupported else { return }
        started = true
        let s = ObjectCaptureSession()
        var cfg = ObjectCaptureSession.Configuration()
        cfg.checkpointDirectory = checkpointDir
        s.start(imagesDirectory: imagesDir, configuration: cfg)
        session = s
        // Đọc trạng thái định kỳ (stateUpdates có thể bỏ lỡ trạng thái đầu tiên)
        Task { [weak self] in
            var last = ""
            while let me = self, let s = me.session {
                let st = s.state
                let key = String(describing: st)
                if key != last {
                    last = key
                    me.state = st
                }
                if case .completed = st {
                    await me.reconstruct()
                    break
                }
                if case .failed(let e) = st {
                    me.phase = .failed(e.localizedDescription)
                    break
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
    }

    private func reconstruct() async {
        phase = .reconstructing(0)
        session = nil
        let out = folder.appendingPathComponent("Model.usdz")
        do {
            var cfg = PhotogrammetrySession.Configuration()
            cfg.checkpointDirectory = checkpointDir
            let ps = try PhotogrammetrySession(input: imagesDir, configuration: cfg)
            try ps.process(requests: [.modelFile(url: out)])
            for try await output in ps.outputs {
                switch output {
                case .requestProgress(_, let fraction):
                    phase = .reconstructing(fraction)
                case .requestError(_, let error):
                    phase = .failed(error.localizedDescription)
                case .processingComplete:
                    if FileManager.default.fileExists(atPath: out.path) {
                        phase = .done(out)
                    } else if case .reconstructing = phase {
                        phase = .failed("Không tạo được mô hình. Thử quét lại, chụp chậm và đủ sáng.")
                    }
                default:
                    break
                }
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}

struct ObjectScanView: View {
    @StateObject private var model = ObjectScanModel()

    var body: some View {
        Group {
            switch model.phase {
            case .capturing:
                captureScreen
            case .reconstructing(let f):
                VStack(spacing: 16) {
                    ProgressView(value: f)
                        .progressViewStyle(.linear)
                        .frame(maxWidth: 260)
                    Text("Đang dựng 3D… \(Int(f * 100))%").font(.title3.bold())
                    Text("Giữ app mở, có thể mất vài phút.").foregroundStyle(.secondary)
                }
            case .done(let url):
                ObjectResultView(usdz: url)
            case .failed(let msg):
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text(msg).multilineTextAlignment(.center)
                }
                .padding()
            }
        }
        .navigationTitle("Quét vật thể")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.start() }
    }

    @ViewBuilder
    private var captureScreen: some View {
        if let session = model.session {
            ZStack(alignment: .bottom) {
                ObjectCaptureView(session: session)
                    .ignoresSafeArea()
                VStack(spacing: 10) {
                    Text(hint)
                        .font(.footnote)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                    actionButton(session)
                }
                .padding(24)
            }
        } else if !ObjectCaptureSession.isSupported {
            Text("Máy không hỗ trợ quét vật thể (cần LiDAR).")
        } else {
            ProgressView("Đang khởi động camera…")
        }
    }

    private var hint: String {
        switch model.state {
        case .ready: return "Đặt vật giữa màn hình, trên nền khác màu"
        case .detecting: return "Chỉnh khung bao vừa vật rồi bấm Bắt đầu chụp"
        case .capturing: return "Đi chậm 1–3 vòng quanh vật, cả trên cao và thấp"
        case .finishing: return "Đang lưu ảnh…"
        default: return "Đang chuẩn bị…"
        }
    }

    @ViewBuilder
    private func actionButton(_ session: ObjectCaptureSession) -> some View {
        switch model.state {
        case .ready:
            bigButton("Nhận diện vật") { _ = session.startDetecting() }
        case .detecting:
            bigButton("Bắt đầu chụp") { session.startCapturing() }
        case .capturing:
            bigButton("Hoàn tất & dựng 3D") { session.finish() }
        case .finishing:
            ProgressView()
        default:
            EmptyView()
        }
    }

    private func bigButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).frame(maxWidth: .infinity).padding()
        }
        .buttonStyle(.borderedProminent)
        .clipShape(Capsule())
    }
}

struct ObjectResultView: View {
    let usdz: URL
    @State private var size: SIMD3<Float>?
    @State private var files: [URL] = []
    @State private var preview: URL?
    @State private var triCount = 0
    @State private var errorText: String?

    var body: some View {
        List {
            Section("Kích thước bao (mm)") {
                if let s = size {
                    HStack {
                        BigNumber(value: mmText(s.x / 1000), unit: "", label: "X")
                        Spacer()
                        BigNumber(value: mmText(s.y / 1000), unit: "", label: "Y (cao)")
                        Spacer()
                        BigNumber(value: mmText(s.z / 1000), unit: "", label: "Z")
                    }
                    Text("\(triCount) tam giác").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView("Đang xử lý lưới…")
                }
            }
            Section("File") {
                Button { preview = usdz } label: { Label("Xem mô hình 3D", systemImage: "cube") }
                if !files.isEmpty {
                    ShareLink(items: files) {
                        Label("Gửi STL + OBJ + USDZ", systemImage: "square.and.arrow.up")
                    }
                }
                Text("STL/OBJ đơn vị mm. Muốn có STEP: mở STL trong SolidWorks (Import as Solid/Surface body) rồi Save As → STEP.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let e = errorText { Text(e).foregroundStyle(.red) }
        }
        .quickLookPreview($preview)
        .task { await process() }
    }

    private func process() async {
        guard files.isEmpty else { return }
        let src = usdz
        let result = await Task.detached(priority: .userInitiated) { () -> (SIMD3<Float>, Int, [URL])? in
            let tris = MeshIO.triangles(from: src)
            guard !tris.isEmpty else { return nil }
            let dir = src.deletingLastPathComponent()
            let stl = dir.appendingPathComponent("Model.stl")
            let obj = dir.appendingPathComponent("Model.obj")
            do {
                try MeshIO.writeSTL(tris, to: stl)
                try MeshIO.writeOBJ(tris, to: obj)
            } catch {
                return nil
            }
            return (MeshIO.boundingSizeMM(tris), tris.count / 3, [stl, obj, src])
        }.value
        if let r = result {
            size = r.0
            triCount = r.1
            files = r.2
        } else {
            errorText = "Không đọc được lưới 3D để xuất STL/OBJ. Vẫn có thể gửi file USDZ."
            files = [src]
        }
    }
}
