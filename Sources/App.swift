import SwiftUI
import RoomPlan
import RealityKit
import ARKit
import QuickLook

@main
struct Scan3DApp: App {
    var body: some SwiftUI.Scene {
        WindowGroup {
            HomeView().preferredColorScheme(.dark)
        }
    }
}

// MARK: - 5 chế độ

enum ScanMode: String, CaseIterable, Identifiable, Hashable {
    case floorPlan, frames, file3D, space3D, object3D
    var id: String { rawValue }

    var title: String {
        switch self {
        case .floorPlan: return "Sơ đồ tầng"
        case .frames: return "Xem từng khung hình"
        case .file3D: return "Tệp 3D"
        case .space3D: return "Không gian 3D"
        case .object3D: return "Vật thể 3D"
        }
    }

    var icon: String {
        switch self {
        case .floorPlan: return "square.split.bottomrightquarter"
        case .frames: return "figure.walk"
        case .file3D: return "square.and.arrow.down"
        case .space3D: return "cube"
        case .object3D: return "chair"
        }
    }

    var folderPrefix: String {
        switch self {
        case .floorPlan: return "Phong"
        case .frames: return "KhungHinh"
        case .file3D: return "Tep"
        case .space3D: return "KhongGian"
        case .object3D: return "Vat"
        }
    }

    @MainActor var supported: Bool {
        switch self {
        case .floorPlan: return RoomCaptureSession.isSupported
        case .frames: return ARWorldTrackingConfiguration.isSupported
        case .file3D: return true
        case .space3D: return ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
        case .object3D: return ObjectCaptureSession.isSupported
        }
    }

    static func from(folder: URL) -> ScanMode? {
        let name = folder.lastPathComponent
        return ScanMode.allCases.first { name.hasPrefix($0.folderPrefix + "-") }
    }
}

let appBackground = Color(red: 0.08, green: 0.08, blue: 0.10)
let cardIndigo = Color(red: 0.22, green: 0.20, blue: 0.68)
let tileColor = Color(red: 0.13, green: 0.13, blue: 0.15)

// MARK: - Màn hình chính

struct HomeView: View {
    @State private var folders: [URL] = []
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("Bạn muốn tạo gì?")
                            .font(.title2.bold())
                            .foregroundStyle(Color(red: 0.88, green: 0.87, blue: 1))
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(ScanMode.allCases) { m in
                                NavigationLink(value: m) { ModeTile(mode: m) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(20)
                    .background(cardIndigo, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

                    Text("Bản quét của bạn").font(.headline)
                    if folders.isEmpty {
                        Text("Chưa có bản quét nào. Chọn một mục ở trên để bắt đầu.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(folders, id: \.self) { f in
                        NavigationLink(value: f) { FolderRow(folder: f) }
                            .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .background(appBackground.ignoresSafeArea())
            .navigationTitle("Scan3D")
            .navigationDestination(for: ScanMode.self) { m in destination(m) }
            .navigationDestination(for: URL.self) { u in FolderView(folder: u) }
            .onAppear { folders = FileStore.listFolders() }
        }
    }

    @ViewBuilder
    private func destination(_ m: ScanMode) -> some View {
        switch m {
        case .floorPlan: RoomScanView()
        case .frames: FrameScanView()
        case .file3D: FileImportView()
        case .space3D: SpaceScanView()
        case .object3D: ObjectScanView()
        }
    }
}

struct ModeTile: View {
    let mode: ScanMode
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: mode.icon)
                .font(.system(size: 26, weight: .regular))
                .frame(height: 32)
            Text(mode.title)
                .font(.footnote.bold())
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(Color(red: 0.90, green: 0.89, blue: 1))
        .frame(maxWidth: .infinity, minHeight: 104)
        .padding(.horizontal, 4)
        .background(tileColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .opacity(mode.supported ? 1 : 0.4)
    }
}

struct FolderRow: View {
    let folder: URL
    var body: some View {
        let mode = ScanMode.from(folder: folder)
        HStack(spacing: 14) {
            Image(systemName: mode?.icon ?? "folder")
                .font(.title3)
                .frame(width: 44, height: 44)
                .background(cardIndigo.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(mode?.title ?? folder.lastPathComponent).font(.body.bold())
                Text(FileStore.dateText(folder)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(tileColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Thư mục 1 bản quét

struct FolderView: View {
    let folder: URL
    @State private var files: [URL] = []
    @State private var preview: URL?
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismiss

    private let models = ["stl", "obj", "usdz", "ply"]

    var body: some View {
        List {
            if ScanMode.from(folder: folder) == .frames {
                NavigationLink {
                    FrameGalleryView(folder: folder)
                } label: {
                    Label("Xem từng khung hình", systemImage: "photo.on.rectangle")
                }
            }
            Section("File") {
                ForEach(files.filter { $0.pathExtension.lowercased() != "jpg" && $0.pathExtension.lowercased() != "json" }, id: \.self) { f in
                    if models.contains(f.pathExtension.lowercased()) {
                        NavigationLink {
                            ModelViewerScreen(url: f)
                        } label: {
                            Label(f.lastPathComponent, systemImage: "cube")
                        }
                    } else {
                        Button { preview = f } label: {
                            Label(f.lastPathComponent, systemImage: "doc")
                        }
                    }
                }
            }
            if !files.isEmpty {
                Section {
                    ShareLink(items: files) {
                        Label("Gửi tất cả file", systemImage: "square.and.arrow.up")
                    }
                }
            }
            Section {
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Xóa bản quét này", systemImage: "trash")
                }
            }
        }
        .navigationTitle(ScanMode.from(folder: folder)?.title ?? folder.lastPathComponent)
        .quickLookPreview($preview)
        .onAppear { files = FileStore.files(in: folder) }
        .confirmationDialog("Xóa bản quét này? Không khôi phục được.", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Xóa", role: .destructive) {
                try? FileManager.default.removeItem(at: folder)
                dismiss()
            }
        }
    }
}

// MARK: - Lưu file

enum FileStore {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func newFolder(prefix: String) -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let url = documents.appendingPathComponent("\(prefix)-\(f.string(from: Date()))", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func files(in folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Các thư mục bản quét có file, mới nhất lên đầu.
    static func listFolders() -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return items.filter { u in
            (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && ScanMode.from(folder: u) != nil
                && !files(in: u).isEmpty
        }
        .sorted { stamp($0) > stamp($1) }
    }

    static func stamp(_ folder: URL) -> String {
        let parts = folder.lastPathComponent.split(separator: "-")
        return parts.count >= 3 ? "\(parts[parts.count - 2])\(parts[parts.count - 1])" : folder.lastPathComponent
    }

    static func dateText(_ folder: URL) -> String {
        let s = stamp(folder)
        guard s.count == 14 else { return folder.lastPathComponent }
        let c = Array(s)
        return "\(String(c[6...7]))/\(String(c[4...5]))/\(String(c[0...3]))  \(String(c[8...9])):\(String(c[10...11]))"
    }
}

func mmText(_ meters: Float) -> String {
    "\(Int((meters * 1000).rounded()))"
}
