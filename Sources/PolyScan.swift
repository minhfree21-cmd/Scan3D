import SwiftUI
import ARKit
import SceneKit
import RoomPlan
import AVFoundation

// MARK: - Đèn pin

enum Torch {
    static func set(_ on: Bool) {
        guard let d = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              d.hasTorch else { return }
        do {
            try d.lockForConfiguration()
            d.torchMode = on ? .on : .off
            d.unlockForConfiguration()
        } catch {}
    }
}

// MARK: - Chuyển chế độ ngay trên màn hình quét (giống Polycam)

struct ScanFlowView: View {
    @State var mode: ScanMode
    var body: some View {
        switch mode {
        case .floorPlan: RoomScanView(onSwitch: { mode = $0 })
        case .space3D: SpaceScanView(onSwitch: { mode = $0 })
        }
    }
}

// MARK: - Khung màn hình quét kiểu Polycam

struct ScanChrome<Camera: View, Overlay: View>: View {
    let mode: ScanMode
    let started: Bool
    let paused: Bool
    var doneEnabled: Bool = true
    var busy: Bool = false
    var hint: String? = nil
    var status: Int? = nil
    var onSwitch: ((ScanMode) -> Void)? = nil
    let onClose: () -> Void
    let onStart: () -> Void
    let onPause: () -> Void
    let onDone: () -> Void
    @ViewBuilder let camera: () -> Camera
    @ViewBuilder let overlay: () -> Overlay

    @State var torch = false
    @State var showTips = false

    private var tips: String {
        mode == .floorPlan
            ? "• Đứng giữa phòng, quét quanh một vòng.\n• Quét hết các góc tường, cửa đi, cửa sổ.\n• Đi chậm, giữ máy ngang tầm ngực.\n• Bấm Hoàn tất khi các tường đã khép kín."
            : "• Di chuyển chậm và đều, cách vật 0,5–3 m.\n• Quét mỗi vùng từ vài góc khác nhau.\n• Bật đèn pin khi phòng tối.\n• Đèn vàng/đỏ góc phải = đang đi quá nhanh."
    }

    var body: some View {
        VStack(spacing: 0) {
            // Thanh trên
            HStack {
                if !started {
                    Button { showTips = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "lightbulb")
                            Text("Mẹo")
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .overlay(Capsule().stroke(Color.white.opacity(0.45), lineWidth: 1.2))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                GlassCircleButton(systemName: "xmark", size: 46, action: onClose)
            }
            .padding(.horizontal, 18)
            .frame(height: 70)

            // Camera
            ZStack {
                camera()
                VStack {
                    HStack(alignment: .top) {
                        overlay()
                        Spacer()
                        if let st = status { statusIcon(st) }
                    }
                    Spacer()
                }
                .padding(12)
                if let h = hint {
                    VStack {
                        Spacer().frame(height: 64)
                        Text(h)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(Capsule().fill(Color.black.opacity(0.7)))
                        Spacer()
                    }
                    .transition(.opacity)
                }
                HStack {
                    Spacer()
                    Button {
                        torch.toggle()
                        Torch.set(torch)
                    } label: {
                        Image(systemName: torch ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(torch ? Color.black : Color.white)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(torch ? accentYellow : Color.black.opacity(0.45)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.trailing, 12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(.horizontal, 4)
            .animation(.easeInOut(duration: 0.25), value: hint)

            // Thanh dưới
            HStack(spacing: 0) {
                VStack(spacing: 5) {
                    HStack(spacing: 8) {
                        Text(mode == .floorPlan ? "Sơ đồ" : "Tự động").font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.up").font(.caption.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .overlay(Capsule().stroke(Color.white.opacity(0.45), lineWidth: 1.3))
                    Text("Chế độ").font(.caption2).foregroundStyle(.white.opacity(0.35))
                }
                .frame(maxWidth: .infinity)
                .opacity(started ? 0 : 1)

                centerButton

                Button(action: onDone) {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark")
                        Text("Hoàn tất")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(doneOn ? Color.black : Color.white.opacity(0.55))
                    .padding(.horizontal, 18).padding(.vertical, 13)
                    .background(
                        Capsule().fill(doneOn
                            ? AnyShapeStyle(LinearGradient(colors: [accentGreen, accentYellow], startPoint: .leading, endPoint: .trailing))
                            : AnyShapeStyle(Color.clear))
                    )
                    .overlay(Capsule().stroke(Color.white.opacity(doneOn ? 0 : 0.35), lineWidth: 1.3))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!doneOn)
                .frame(maxWidth: .infinity)
            }
            .frame(height: 118)

            // Dải chọn chế độ
            HStack(spacing: 26) {
                ForEach(ScanMode.allCases) { m in
                    Button { if m != mode { onSwitch?(m) } } label: {
                        Text(m == .floorPlan ? "SƠ ĐỒ TẦNG" : "KHÔNG GIAN")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(m == mode ? accentYellow : Color.white.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(height: 34)
            .opacity(started || onSwitch == nil ? 0 : 1)
        }
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .alert("Mẹo quét", isPresented: $showTips) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(tips)
        }
        .onDisappear { if torch { Torch.set(false) } }
    }

    private var doneOn: Bool { started && doneEnabled && !busy }

    @ViewBuilder private var centerButton: some View {
        if !started {
            Button(action: onStart) {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 80, height: 80)
                    Circle().fill(Color.white).frame(width: 66, height: 66)
                }
                .frame(width: 90, height: 90)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
        } else {
            Button(action: onPause) {
                ZStack {
                    Circle().stroke(Color.white.opacity(busy ? 0.25 : 1), lineWidth: 4).frame(width: 80, height: 80)
                    if busy {
                        ProgressView().tint(.white).scaleEffect(1.4)
                    } else {
                        Image(systemName: paused ? "record.circle" : "pause.fill")
                            .font(.system(size: paused ? 34 : 28, weight: .bold))
                            .foregroundStyle(paused ? Color.red : Color.white)
                    }
                }
                .frame(width: 90, height: 90)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
        }
    }

    private func statusIcon(_ s: Int) -> some View {
        let (icon, color): (String, Color) = s == 0
            ? ("checkmark", Color(red: 0.2, green: 0.8, blue: 0.35))
            : ("exclamationmark.triangle.fill", s == 1 ? Color(red: 1, green: 0.75, blue: 0.1) : Color(red: 1, green: 0.3, blue: 0.3))
        return Image(systemName: icon)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(s == 0 ? Color.white : Color.black.opacity(0.8))
            .frame(width: 34, height: 34)
            .background(Circle().fill(color))
    }
}

/// Viên trắng nhỏ ở góc trên camera (giống "est 19 m²" của Polycam).
struct WhitePill: View {
    let text: String
    var systemName: String? = nil
    var body: some View {
        HStack(spacing: 6) {
            if let s = systemName { Image(systemName: s) }
            Text(text)
        }
        .font(.system(size: 13, weight: .semibold, design: .monospaced))
        .foregroundStyle(.black)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Capsule().fill(Color.white))
    }
}

// MARK: - Quét không gian 3D

struct SpaceScanView: View {
    var onSwitch: ((ScanMode) -> Void)? = nil
    enum Phase { case scanning, processing, done(URL) }

    @StateObject private var scanner = SpaceScanner()
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .scanning
    @State private var progress: Double = 0
    @State private var stepText = "Đang chuẩn bị…"
    @State private var previewNode: SCNNode?
    @State private var errorText: String?
    @State private var startTime = Date()

    var body: some View {
        Group {
            switch phase {
            case .scanning: scanningScreen
            case .processing: processingScreen
            case .done(let folder): ModelViewerScreen(folder: folder)
            }
        }
        .onAppear { scanner.preview() }
        .onDisappear { scanner.stop() }
    }

    private var hint: String? {
        if !scanner.started { return "Nhấn nút ghi một lần để bắt đầu" }
        if let e = errorText { return e }
        if scanner.paused { return "Đã tạm dừng" }
        return scanner.speedLevel == 2 ? "Giảm tốc độ" : nil
    }

    private var scanningScreen: some View {
        ScanChrome(mode: .space3D, started: scanner.started, paused: scanner.paused,
                   hint: hint, status: scanner.started ? scanner.speedLevel : nil,
                   onSwitch: onSwitch,
                   onClose: { dismiss() },
                   onStart: { scanner.start() },
                   onPause: { scanner.togglePause() },
                   onDone: { finish() }) {
            ARViewContainer(view: scanner.arView)
        } overlay: {
            if !scanner.started {
                Button { scanner.withPlan.toggle() } label: {
                    WhitePill(text: "Sơ đồ tầng",
                              systemName: scanner.withPlan ? "checkmark.square.fill" : "square")
                }
                .buttonStyle(.plain)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        WhitePill(text: scanner.areaM2 < 0.5 ? "est … m²" : String(format: "est %.0f m²", scanner.areaM2),
                                  systemName: "square.dashed")
                        if !scanner.resLabel.isEmpty { WhitePill(text: scanner.resLabel) }
                    }
                    if scanner.withPlan && scanner.planWalls > 0 {
                        WhitePill(text: "\(scanner.planWalls) tường", systemName: "square.split.bottomrightquarter")
                    }
                }
            }
        }
    }

    // Màn hình xử lý kiểu Polycam: nền tối, lưới màu pháp tuyến xoay chậm, các bước xử lý.
    private var processingScreen: some View {
        ZStack {
            Color(white: 0.08).ignoresSafeArea()
            VStack(spacing: 0) {
                Text("Đang xử lý")
                    .font(.headline).foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                if let n = previewNode {
                    MeshSceneView(node: n).frame(maxHeight: .infinity)
                } else {
                    Spacer()
                }
                VStack(spacing: 12) {
                    ProgressView(value: progress)
                        .tint(accentGreen)
                    HStack {
                        Text(stepText)
                            .font(.system(size: 14, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white)
                        Spacer()
                        Text(etaText)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    Text("Giữ Scan3D mở khi đang xử lý")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 20).padding(.vertical, 18)
                .background(Color(white: 0.13).ignoresSafeArea(edges: .bottom))
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var etaText: String {
        guard progress > 0.04 else { return "est. …" }
        let elapsed = Date().timeIntervalSince(startTime)
        let left = max(1, Int(elapsed * (1 - progress) / progress))
        return "est. \(left) giây"
    }

    private func finish() {
        if scanner.paused { scanner.togglePause() }
        let mesh = scanner.buildMesh()
        guard !mesh.indices.isEmpty else {
            errorText = "Chưa có lưới, quét thêm"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { errorText = nil }
            return
        }
        errorText = nil
        let inner = SCNNode(geometry: mesh.scnGeometry(normalColors: true))
        let (mn, mx) = inner.boundingBox
        inner.position = SCNVector3(-(mn.x + mx.x) / 2, -(mn.y + mx.y) / 2, -(mn.z + mx.z) / 2)
        let holder = SCNNode()
        holder.addChildNode(inner)
        holder.runAction(.repeatForever(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 14)))
        previewNode = holder
        startTime = Date()
        progress = 0
        stepText = "Hoàn thiện sơ đồ tầng…"
        phase = .processing
        Task { @MainActor in
            let room = await scanner.finishPlan()
            let kfs = scanner.keyframes
            scanner.stop()
            process(mesh: mesh, keyframes: kfs, room: room)
        }
    }

    private func process(mesh: ColoredMesh, keyframes kfs: [Keyframe], room: CapturedRoom?) {
        Task.detached(priority: .userInitiated) {
            var mesh = mesh
            await MainActor.run { stepText = "Tinh chỉnh lưới…"; progress = 0.03 }
            mesh.weld()
            mesh.removeSmallPieces()
            await MainActor.run { stepText = "Tính che khuất…"; progress = 0.06 }
            let views = AnchorFix.views(mesh: mesh, kfs: kfs)
            let cams = AnchorFix.camPos(views)
            let vis = VisBuffer.build(mesh: mesh, keyframes: kfs, views: views)
            await MainActor.run { stepText = "Tô màu lưới…"; progress = 0.1 }
            MeshColorizer.colorize(&mesh, keyframes: kfs, views: views, cams: cams, vis: vis) { p in
                Task { @MainActor in progress = 0.08 + p * 0.3 }
            }
            let folder = FileStore.newFolder(prefix: ScanMode.space3D.folderPrefix)
            await MainActor.run { stepText = "Dán ảnh lên lưới…" }
            let texDir = folder.appendingPathComponent("Textured", isDirectory: true)
            try? FileManager.default.createDirectory(at: texDir, withIntermediateDirectories: true)
            TextureBaker.bake(mesh: mesh, keyframes: kfs, views: views, cams: cams, vis: vis, to: texDir) { p in
                Task { @MainActor in progress = 0.38 + p * 0.42 }
            }
            await MainActor.run { stepText = "Nén texture…"; progress = 0.82 }
            TextureBaker.zip(texDir, to: folder.appendingPathComponent("Textured.zip"))

            await MainActor.run { stepText = "Vẽ sơ đồ tầng…"; progress = 0.88 }
            if let room = room, !room.walls.isEmpty {
                let s = RoomSummary(room: room)
                try? FloorPlanExporter.makePDF(s, title: "SƠ ĐỒ TẦNG – \(folder.lastPathComponent)",
                                               url: folder.appendingPathComponent("SoDoTang.pdf"))
                try? DXFExporter.make(s, url: folder.appendingPathComponent("SoDoTang.dxf"))
                try? StepExporter.make(room, name: folder.lastPathComponent, url: folder.appendingPathComponent("SoDoTang.step"))
                try? room.export(to: folder.appendingPathComponent("SoDoTang3D.usdz"), exportOptions: .parametric)
                if let data = try? JSONEncoder().encode(room) {
                    try? data.write(to: folder.appendingPathComponent("room.json"))
                }
            } else {
                try? MeshPlanExporter.makePDF(mesh, title: "SƠ ĐỒ TẦNG – \(folder.lastPathComponent)",
                                              url: folder.appendingPathComponent("SoDoTang.pdf"))
            }
            await MainActor.run { stepText = "Lưu file…"; progress = 0.93 }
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
