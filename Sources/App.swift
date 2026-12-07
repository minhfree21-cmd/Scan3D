import SwiftUI
import RoomPlan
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

// MARK: - Chế độ quét

enum ScanMode: String, CaseIterable, Identifiable, Hashable {
    case floorPlan, space3D
    var id: String { rawValue }

    var title: String {
        switch self {
        case .floorPlan: return "Sơ đồ tầng"
        case .space3D: return "Không gian 3D"
        }
    }

    var subtitle: String {
        switch self {
        case .floorPlan: return "Kích thước tường · PDF · DXF"
        case .space3D: return "Lưới 3D có màu · PLY · OBJ · STL"
        }
    }

    var icon: String {
        switch self {
        case .floorPlan: return "square.split.bottomrightquarter"
        case .space3D: return "cube.transparent"
        }
    }

    var accent: Color {
        switch self {
        case .floorPlan: return accentYellow
        case .space3D: return accentGreen
        }
    }

    var folderPrefix: String {
        switch self {
        case .floorPlan: return "Phong"
        case .space3D: return "KhongGian"
        }
    }

    @MainActor var supported: Bool {
        switch self {
        case .floorPlan: return RoomCaptureSession.isSupported
        case .space3D: return ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
        }
    }

    static func from(folder: URL) -> ScanMode? {
        let name = folder.lastPathComponent
        return ScanMode.allCases.first { name.hasPrefix($0.folderPrefix + "-") }
    }
}

// MARK: - Phong cách kính trong (Liquid Glass) – tông xanh lá & vàng

let accentGreen = Color(red: 0.30, green: 0.95, blue: 0.45)
let accentYellow = Color(red: 1.0, green: 0.84, blue: 0.20)

struct AppBackground: View {
    var body: some View {
        ZStack {
            Color.black
            Circle().fill(Color(red: 0.10, green: 0.75, blue: 0.30))
                .frame(width: 420, height: 420).blur(radius: 120)
                .offset(x: -140, y: -320).opacity(0.50)
            Circle().fill(Color(red: 1.0, green: 0.80, blue: 0.10))
                .frame(width: 340, height: 340).blur(radius: 120)
                .offset(x: 170, y: -60).opacity(0.30)
            Circle().fill(Color(red: 0.05, green: 0.55, blue: 0.35))
                .frame(width: 400, height: 400).blur(radius: 130)
                .offset(x: -60, y: 380).opacity(0.45)
        }
        .ignoresSafeArea()
    }
}

extension View {
    @ViewBuilder
    func glass<S: Shape>(_ shape: S) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.18), lineWidth: 1))
        }
        #else
        self.background(.ultraThinMaterial, in: shape)
            .overlay(shape.stroke(Color.white.opacity(0.18), lineWidth: 1))
        #endif
    }
}

struct GlassCircleButton: View {
    let systemName: String
    var size: CGFloat = 52
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glass(Circle())
    }
}

struct GlassCapsuleButton: View {
    let title: String
    var systemName: String? = nil
    var tint: Color = .white
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let s = systemName { Image(systemName: s) }
                Text(title)
            }
            .font(.headline)
            .foregroundStyle(tint)
            .padding(.horizontal, 22).padding(.vertical, 15)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glass(Capsule())
    }
}

/// Viên thông tin dạng "Dynamic Island": nền đen, chữ màu nhấn.
struct IslandPill: View {
    let text: String
    var tint: Color = .white
    var systemName: String? = nil
    var body: some View {
        HStack(spacing: 8) {
            if let s = systemName { Image(systemName: s).foregroundStyle(tint) }
            Text(text).foregroundStyle(tint)
        }
        .font(.system(.subheadline, design: .rounded).weight(.semibold))
        .monospacedDigit()
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Capsule().fill(Color.black.opacity(0.85)))
        .overlay(Capsule().stroke(tint.opacity(0.35), lineWidth: 1))
    }
}

// MARK: - Màn hình chính

struct HomeView: View {
    @State private var folders: [URL] = []
    @State private var renameTarget: URL?
    @State private var newName = ""
    @State private var deleteTarget: URL?

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("Bạn muốn quét gì?")
                            .font(.system(.title3, design: .rounded).weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                            .padding(.top, 4)

                        ForEach(ScanMode.allCases) { m in
                            NavigationLink(value: m) { ModeCard(mode: m) }
                                .buttonStyle(.plain)
                        }

                        HStack {
                            Text("Bản quét của bạn")
                                .font(.system(.title3, design: .rounded).weight(.bold))
                            Spacer()
                            if !folders.isEmpty {
                                IslandPill(text: "\(folders.count)", tint: .white.opacity(0.8))
                            }
                        }
                        .padding(.top, 10)

                        if folders.isEmpty {
                            Text("Chưa có bản quét nào.")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                                .glass(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        }
                        ForEach(folders, id: \.self) { f in
                            NavigationLink(value: f) { FolderRow(folder: f) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button { newName = FileStore.name(f); renameTarget = f } label: {
                                        Label("Đổi tên", systemImage: "pencil")
                                    }
                                    Button(role: .destructive) { deleteTarget = f } label: {
                                        Label("Xóa", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 30)
                }
            }
            .navigationTitle("Scan3D")
            .navigationDestination(for: ScanMode.self) { m in
                ScanFlowView(mode: m)
            }
            .navigationDestination(for: URL.self) { u in
                if ScanMode.from(folder: u) == .space3D {
                    ModelViewerScreen(folder: u)
                } else if FileManager.default.fileExists(atPath: u.appendingPathComponent("room.json").path)
                            || FileStore.files(in: u).contains(where: { $0.pathExtension.lowercased() == "usdz" }) {
                    PlanViewerScreen(folder: u)
                } else {
                    FolderView(folder: u)
                }
            }
            .onAppear { folders = FileStore.listFolders() }
            .alert("Đổi tên bản quét", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
                TextField("Tên", text: $newName)
                Button("Lưu") {
                    if let f = renameTarget { FileStore.setName(newName, folder: f) }
                    renameTarget = nil
                    folders = FileStore.listFolders()
                }
                Button("Hủy", role: .cancel) { renameTarget = nil }
            }
            .confirmationDialog("Xóa bản quét này? Không khôi phục được.",
                                isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
                                titleVisibility: .visible) {
                Button("Xóa", role: .destructive) {
                    if let f = deleteTarget { try? FileManager.default.removeItem(at: f) }
                    deleteTarget = nil
                    folders = FileStore.listFolders()
                }
            }
        }
    }
}

struct ModeCard: View {
    let mode: ScanMode
    var body: some View {
        HStack(spacing: 18) {
            ZStack {
                Circle().fill(mode.accent.opacity(0.22))
                Image(systemName: mode.icon)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(mode.accent)
            }
            .frame(width: 66, height: 66)
            VStack(alignment: .leading, spacing: 6) {
                Text(mode.title)
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .foregroundStyle(.white)
                Text(mode.supported ? mode.subtitle : "Máy không hỗ trợ (cần LiDAR)")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.right")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.white.opacity(0.12)))
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .glass(RoundedRectangle(cornerRadius: 30, style: .continuous))
    }
}

struct FolderRow: View {
    let folder: URL
    var body: some View {
        let mode = ScanMode.from(folder: folder)
        HStack(spacing: 14) {
            Image(systemName: mode?.icon ?? "folder")
                .font(.title3)
                .foregroundStyle(mode?.accent ?? .white)
                .frame(width: 46, height: 46)
                .background(Circle().fill((mode?.accent ?? .white).opacity(0.18)))
            VStack(alignment: .leading, spacing: 3) {
                Text(FileStore.name(folder))
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("\(mode?.title ?? "") · \(FileStore.dateText(folder))")
                    .font(.caption).foregroundStyle(.white.opacity(0.6))
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.4))
        }
        .padding(14)
        .glass(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

// MARK: - Thư mục sơ đồ tầng

struct FolderView: View {
    let folder: URL
    @State private var files: [URL] = []
    @State private var preview: URL?
    @State private var title = ""
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(files, id: \.self) { f in
                        Button { preview = f } label: {
                            HStack(spacing: 12) {
                                Image(systemName: icon(f)).font(.title3).frame(width: 30)
                                Text(f.lastPathComponent).font(.body.weight(.medium))
                                Spacer()
                                Image(systemName: "eye").foregroundStyle(.white.opacity(0.5))
                            }
                            .foregroundStyle(.white)
                            .padding(16)
                            .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    if !files.isEmpty {
                        ShareLink(items: files) {
                            Label("Gửi tất cả file", systemImage: "square.and.arrow.up")
                                .font(.headline).foregroundStyle(.white)
                                .padding(.horizontal, 22).padding(.vertical, 15)
                                .glass(Capsule())
                        }
                        .padding(.top, 8)
                    }
                }
                .padding(20)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { newName = title; renaming = true } label: { Image(systemName: "pencil") }
            }
        }
        .quickLookPreview($preview)
        .onAppear {
            files = FileStore.files(in: folder)
            title = FileStore.name(folder)
        }
        .alert("Đổi tên bản quét", isPresented: $renaming) {
            TextField("Tên", text: $newName)
            Button("Lưu") { FileStore.setName(newName, folder: folder); title = FileStore.name(folder) }
            Button("Hủy", role: .cancel) {}
        }
    }

    private func icon(_ f: URL) -> String {
        switch f.pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "dxf": return "ruler"
        case "usdz": return "cube"
        default: return "doc"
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
        return items.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
                && $0.lastPathComponent != "name.txt"
        }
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

    static func name(_ folder: URL) -> String {
        if let s = try? String(contentsOf: folder.appendingPathComponent("name.txt"), encoding: .utf8) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        return "\(ScanMode.from(folder: folder)?.title ?? "Bản quét") \(dateText(folder))"
    }

    static func setName(_ name: String, folder: URL) {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        try? t.write(to: folder.appendingPathComponent("name.txt"), atomically: true, encoding: .utf8)
    }

    static func stamp(_ folder: URL) -> String {
        let parts = folder.lastPathComponent.split(separator: "-")
        return parts.count >= 3 ? "\(parts[parts.count - 2])\(parts[parts.count - 1])" : folder.lastPathComponent
    }

    static func dateText(_ folder: URL) -> String {
        let s = stamp(folder)
        guard s.count == 14 else { return folder.lastPathComponent }
        let c = Array(s)
        return "\(String(c[6...7]))/\(String(c[4...5])) \(String(c[8...9])):\(String(c[10...11]))"
    }
}

func mmText(_ meters: Float) -> String {
    "\(Int((meters * 1000).rounded()))"
}
