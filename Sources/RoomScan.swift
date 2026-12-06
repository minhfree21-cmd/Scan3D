import SwiftUI
import RoomPlan
import QuickLook

// MARK: - Bộ quét phòng

final class RoomScanner: NSObject, ObservableObject, RoomCaptureViewDelegate {
    let captureView: RoomCaptureView
    @Published var result: CapturedRoom?
    @Published var showResult = false
    @Published var processing = false
    private var running = false

    override init() {
        captureView = RoomCaptureView(frame: .zero)
        super.init()
        captureView.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    func encode(with coder: NSCoder) {}

    func start() {
        guard !running else { return }
        running = true
        captureView.captureSession.run(configuration: RoomCaptureSession.Configuration())
    }

    func stop() {
        guard running else { return }
        running = false
        processing = true
        captureView.captureSession.stop()
    }

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        true
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        DispatchQueue.main.async {
            self.processing = false
            self.result = processedResult
        }
    }
}

struct RoomCaptureRepresentable: UIViewRepresentable {
    let captureView: RoomCaptureView
    func makeUIView(context: Context) -> RoomCaptureView { captureView }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

struct RoomScanView: View {
    @StateObject private var scanner = RoomScanner()
    @State private var stopped = false

    var body: some View {
        ZStack(alignment: .bottom) {
            if RoomCaptureSession.isSupported {
                RoomCaptureRepresentable(captureView: scanner.captureView)
                    .ignoresSafeArea()
            } else {
                Text("Máy không hỗ trợ quét phòng (cần LiDAR).")
            }

            VStack(spacing: 12) {
                if !stopped {
                    Text("Đi chậm, quét hết các bức tường, cửa và đồ vật")
                        .font(.footnote)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .glass(Capsule())
                    Button {
                        stopped = true
                        scanner.stop()
                    } label: {
                        Text("Xong").font(.headline).frame(maxWidth: .infinity).padding()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .glass(Capsule())
                } else if scanner.result == nil {
                    ProgressView("Đang dựng mô hình…")
                        .padding()
                        .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
                } else {
                    Button {
                        scanner.showResult = true
                    } label: {
                        Text("Xem kích thước & xuất file").font(.headline)
                            .frame(maxWidth: .infinity).padding()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .glass(Capsule())
                }
            }
            .padding(24)
        }
        .navigationTitle("Quét phòng")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if RoomCaptureSession.isSupported && !stopped { scanner.start() } }
        .navigationDestination(isPresented: $scanner.showResult) {
            if let room = scanner.result { RoomResultView(room: room) }
        }
    }
}

// MARK: - Kết quả

struct RoomResultView: View {
    let room: CapturedRoom
    @State private var summary: RoomSummary?
    @State private var files: [URL] = []
    @State private var usdz: URL?
    @State private var preview: URL?
    @State private var errorText: String?

    var body: some View {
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
                Section("Xuất file") {
                    if let u = usdz {
                        Button { preview = u } label: { Label("Xem mô hình 3D", systemImage: "cube") }
                    }
                    if !files.isEmpty {
                        ShareLink(items: files) {
                            Label("Gửi PDF + DXF + USDZ (AirDrop, Zalo…)", systemImage: "square.and.arrow.up")
                        }
                    }
                    Text("Đã lưu trong app Tệp → Scan3D. Sai số LiDAR khoảng 1–2 cm.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Đang tính kích thước…")
            }
            if let e = errorText {
                Text(e).foregroundStyle(.red)
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Kết quả")
        .quickLookPreview($preview)
        .task { await build() }
    }

    private func build() async {
        guard summary == nil else { return }
        let s = RoomSummary(room: room)
        summary = s
        let folder = FileStore.newFolder(prefix: ScanMode.floorPlan.folderPrefix)
        var out: [URL] = []
        do {
            let pdf = folder.appendingPathComponent("MatBang.pdf")
            try FloorPlanExporter.makePDF(s, title: "MẶT BẰNG – \(folder.lastPathComponent)", url: pdf)
            out.append(pdf)
            let dxf = folder.appendingPathComponent("MatBang.dxf")
            try DXFExporter.make(s, url: dxf)
            out.append(dxf)
            let model = folder.appendingPathComponent("Phong3D.usdz")
            try room.export(to: model, exportOptions: .parametric)
            out.append(model)
            usdz = model
        } catch {
            errorText = "Lỗi xuất file: \(error.localizedDescription)"
        }
        files = out
    }
}

struct BigNumber: View {
    let value: String
    let unit: String
    let label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                Text(unit).font(.headline).foregroundStyle(.secondary)
            }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}
