import SwiftUI
import ARKit
import RealityKit

struct Shot: Identifiable, Codable {
    var id = UUID()
    var file: String
    var x: Float
    var y: Float
    var z: Float
}

// MARK: - Xem từng khung hình: chụp ảnh kèm vị trí đứng

final class FrameCapturer: ObservableObject {
    let arView = ARView(frame: .zero)
    @Published var shots: [Shot] = []
    let folder = FileStore.newFolder(prefix: ScanMode.frames.folderPrefix)
    private var running = false

    func start() {
        guard !running, ARWorldTrackingConfiguration.isSupported else { return }
        running = true
        arView.session.run(ARWorldTrackingConfiguration())
    }

    func stop() {
        guard running else { return }
        running = false
        arView.session.pause()
    }

    func capture() {
        let t = arView.cameraTransform.translation
        arView.snapshot(saveToHDR: false) { [weak self] img in
            guard let self = self, let img = img, let data = img.jpegData(compressionQuality: 0.85) else { return }
            DispatchQueue.main.async {
                let name = String(format: "Khung%03d.jpg", self.shots.count + 1)
                try? data.write(to: self.folder.appendingPathComponent(name))
                self.shots.append(Shot(file: name, x: t.x, y: t.y, z: t.z))
                if let json = try? JSONEncoder().encode(self.shots) {
                    try? json.write(to: self.folder.appendingPathComponent("shots.json"))
                }
            }
        }
    }
}

struct FrameScanView: View {
    @StateObject private var cap = FrameCapturer()
    @State private var showGallery = false
    @State private var flash = false

    var body: some View {
        ZStack(alignment: .bottom) {
            ARViewContainer(view: cap.arView).ignoresSafeArea()
            Color.white.opacity(flash ? 0.6 : 0).ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 14) {
                Text("Đi tới từng vị trí rồi bấm chụp · \(cap.shots.count) khung")
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                HStack {
                    Spacer().frame(width: 90)
                    Spacer()
                    Button {
                        cap.capture()
                        withAnimation(.easeOut(duration: 0.15)) { flash = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            withAnimation { flash = false }
                        }
                    } label: {
                        Circle().fill(.white).frame(width: 74, height: 74)
                            .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 4).padding(-8))
                    }
                    Spacer()
                    Button {
                        cap.stop()
                        showGallery = true
                    } label: {
                        Text("Xong").font(.headline).frame(width: 90, height: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .clipShape(Capsule())
                    .disabled(cap.shots.isEmpty)
                }
            }
            .padding(24)
        }
        .navigationTitle("Xem từng khung hình")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { cap.start() }
        .onDisappear { cap.stop() }
        .navigationDestination(isPresented: $showGallery) { FrameGalleryView(folder: cap.folder) }
    }
}

struct FrameGalleryView: View {
    let folder: URL
    @State private var shots: [Shot] = []
    @State private var index = 0

    var body: some View {
        VStack(spacing: 12) {
            if shots.isEmpty {
                Text("Chưa có khung hình nào").foregroundStyle(.secondary)
            } else {
                TabView(selection: $index) {
                    ForEach(Array(shots.enumerated()), id: \.offset) { i, s in
                        if let img = UIImage(contentsOfFile: folder.appendingPathComponent(s.file).path) {
                            Image(uiImage: img).resizable().scaledToFit().tag(i)
                        } else {
                            Color.black.tag(i)
                        }
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                Text("Khung \(index + 1) / \(shots.count)").font(.headline).monospacedDigit()
                PathMap(shots: shots, current: index)
                    .frame(height: 160)
                    .background(tileColor, in: RoundedRectangle(cornerRadius: 16))
                    .padding(.horizontal)
                ShareLink(items: shots.map { folder.appendingPathComponent($0.file) }) {
                    Label("Gửi tất cả ảnh", systemImage: "square.and.arrow.up")
                }
                .padding(.bottom, 8)
            }
        }
        .navigationTitle("Khung hình")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let d = try? Data(contentsOf: folder.appendingPathComponent("shots.json")),
               let s = try? JSONDecoder().decode([Shot].self, from: d) {
                shots = s
            }
        }
    }
}

/// Sơ đồ vị trí các điểm chụp nhìn từ trên xuống; chạm để chuyển khung.
struct PathMap: View {
    let shots: [Shot]
    let current: Int

    var body: some View {
        Canvas { ctx, size in
            guard !shots.isEmpty else { return }
            let xs = shots.map { $0.x }, zs = shots.map { $0.z }
            let minX = xs.min()!, maxX = xs.max()!, minZ = zs.min()!, maxZ = zs.max()!
            let span = max(maxX - minX, maxZ - minZ, 0.5)
            let pad: CGFloat = 20
            let s = min(size.width, size.height) - pad * 2
            func pt(_ sh: Shot) -> CGPoint {
                CGPoint(x: size.width / 2 + CGFloat((sh.x - (minX + maxX) / 2) / span) * s,
                        y: size.height / 2 + CGFloat((sh.z - (minZ + maxZ) / 2) / span) * s)
            }
            var path = Path()
            path.move(to: pt(shots[0]))
            for sh in shots.dropFirst() { path.addLine(to: pt(sh)) }
            ctx.stroke(path, with: .color(.white.opacity(0.4)), lineWidth: 2)
            for (i, sh) in shots.enumerated() {
                let p = pt(sh)
                let r: CGFloat = i == current ? 8 : 5
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                         with: .color(i == current ? .orange : .white))
            }
        }
    }
}
