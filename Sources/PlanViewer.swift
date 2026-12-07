import SwiftUI
import SceneKit
import RoomPlan
import QuickLook

// MARK: - Xem sơ đồ tầng kiểu Polycam (mô hình 3D trắng + đo lường + mặt bằng + xuất)

struct PlanViewerScreen: View {
    let folder: URL
    @State private var node: SCNNode?
    @State private var summary: RoomSummary?
    @State private var files: [URL] = []
    @State private var title = ""
    @State private var topDown = false
    @State private var preview: URL?
    @State private var showMeasure = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var missing = false

    private var usdz: URL? { files.first { $0.pathExtension.lowercased() == "usdz" } }
    private var pdf: URL? { files.first { $0.pathExtension.lowercased() == "pdf" } }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                viewerBG
                if let n = node {
                    MeshSceneView(node: n, lit: true, topDown: topDown)
                } else if missing {
                    Text("Không có mô hình 3D của sơ đồ").foregroundStyle(.black.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().tint(.black).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // Chuyển góc nhìn 3D / mặt bằng
                HStack(spacing: 4) {
                    seg("cube", !topDown) { topDown = false }
                    seg("square.split.bottomrightquarter", topDown) { topDown = true }
                }
                .padding(4)
                .background(Capsule().fill(Color(white: 0.12)))
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .topLeading)

                VStack(spacing: 12) {
                    if let u = usdz {
                        ToolCircle(systemName: "arkit") { preview = u }
                    }
                    ToolCircle(systemName: "pencil") { newName = title; renaming = true }
                }
                .padding(14)

                if let s = summary {
                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            chip(String(format: "%.1f m²", s.floorArea))
                            chip("Cao \(mmText(s.height))")
                            chip("\(s.walls.count) tường")
                            Spacer()
                        }
                    }
                    .padding(14)
                }
            }

            HStack(spacing: 0) {
                Button { showMeasure = true } label: {
                    TabItemLabel(systemName: "ruler", title: "Đo lường", enabled: summary != nil)
                }
                .buttonStyle(.plain)
                .disabled(summary == nil)
                Button { preview = pdf } label: {
                    TabItemLabel(systemName: "doc.richtext", title: "Bản vẽ PDF", enabled: pdf != nil)
                }
                .buttonStyle(.plain)
                .disabled(pdf == nil)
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
        .quickLookPreview($preview)
        .task { await load() }
    }

    private func seg(_ icon: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.white)
                .frame(width: 44, height: 34)
                .background(Capsule().fill(on ? accentGreen : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private func chip(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Capsule().fill(Color(white: 0.12)))
    }

    private var measureSheet: some View {
        NavigationStack {
            List {
                if let s = summary {
                    Section {
                        HStack {
                            BigNumber(value: mmText(s.height), unit: "mm", label: "Chiều cao trần")
                            Spacer()
                            BigNumber(value: String(format: "%.2f", s.floorArea), unit: "m²", label: "Diện tích sàn")
                        }
                        .padding(.vertical, 6)
                    }
                    Section("Tường (dài, mm)") {
                        ForEach(Array(s.walls.enumerated()), id: \.offset) { i, w in
                            HStack { Text("T\(i + 1)"); Spacer(); Text(mmText(w.length)).monospacedDigit().bold() }
                        }
                    }
                    if !s.doors.isEmpty {
                        Section("Cửa đi (rộng, mm)") {
                            ForEach(Array(s.doors.enumerated()), id: \.offset) { i, d in
                                HStack { Text("Cửa \(i + 1)"); Spacer(); Text(mmText(d.length)).monospacedDigit() }
                            }
                        }
                    }
                    if !s.windows.isEmpty {
                        Section("Cửa sổ (rộng, mm)") {
                            ForEach(Array(s.windows.enumerated()), id: \.offset) { i, d in
                                HStack { Text("Cửa sổ \(i + 1)"); Spacer(); Text(mmText(d.length)).monospacedDigit() }
                            }
                        }
                    }
                    if !s.objects.isEmpty {
                        Section("Đồ vật (D × R × C, mm)") {
                            ForEach(Array(s.objects.enumerated()), id: \.offset) { _, o in
                                HStack {
                                    Text(o.name); Spacer()
                                    Text("\(mmText(o.size.x)) × \(mmText(o.size.z)) × \(mmText(o.size.y))")
                                        .monospacedDigit().font(.callout)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Đo lường")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        title = FileStore.name(folder)
        files = FileStore.files(in: folder)
        guard node == nil else { return }
        let jsonURL = folder.appendingPathComponent("room.json")
        if let data = try? Data(contentsOf: jsonURL),
           let room = try? JSONDecoder().decode(CapturedRoom.self, from: data) {
            summary = RoomSummary(room: room)
        }
        guard let u = usdz, let scene = try? SCNScene(url: u) else { missing = true; return }
        let n = scene.rootNode.flattenedClone()
        // Tô trắng/xám nhạt giống Polycam
        n.enumerateHierarchy { child, _ in
            for m in child.geometry?.materials ?? [] {
                m.lightingModel = .physicallyBased
                m.diffuse.contents = UIColor(white: 0.93, alpha: 1)
                m.roughness.contents = 0.9
                m.metalness.contents = 0.0
                m.isDoubleSided = true
            }
        }
        node = n
    }
}

// MARK: - Mở kết quả ngay sau khi quét phòng

struct RoomResultView: View {
    let room: CapturedRoom
    @State private var folder: URL?
    @State private var errorText: String?

    var body: some View {
        Group {
            if let f = folder {
                PlanViewerScreen(folder: f)
            } else {
                VStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text(errorText ?? "Đang tạo sơ đồ…").foregroundStyle(.white.opacity(0.8))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.ignoresSafeArea())
            }
        }
        .task { build() }
    }

    private func build() {
        guard folder == nil else { return }
        let s = RoomSummary(room: room)
        let f = FileStore.newFolder(prefix: ScanMode.floorPlan.folderPrefix)
        do {
            try FloorPlanExporter.makePDF(s, title: "SƠ ĐỒ TẦNG – \(f.lastPathComponent)",
                                          url: f.appendingPathComponent("SoDoTang.pdf"))
            try DXFExporter.make(s, url: f.appendingPathComponent("SoDoTang.dxf"))
            try room.export(to: f.appendingPathComponent("SoDoTang3D.usdz"), exportOptions: .parametric)
            if let data = try? JSONEncoder().encode(room) {
                try? data.write(to: f.appendingPathComponent("room.json"))
            }
        } catch {
            errorText = "Lỗi xuất file: \(error.localizedDescription)"
        }
        folder = f
    }
}
