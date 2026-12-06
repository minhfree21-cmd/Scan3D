import SwiftUI
import RoomPlan
import RealityKit

@main
struct Scan3DApp: App {
    var body: some SwiftUI.Scene {
        WindowGroup { HomeView() }
    }
}

struct HomeView: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    NavigationLink {
                        RoomScanView()
                    } label: {
                        ModeCard(icon: "square.split.bottomrightquarter",
                                 title: "Quét phòng / nhà xưởng",
                                 detail: "Kích thước từng bức tường, chiều cao, diện tích. Xuất mặt bằng PDF, DXF và 3D USDZ.",
                                 supported: RoomCaptureSession.isSupported)
                    }
                    NavigationLink {
                        ObjectScanView()
                    } label: {
                        ModeCard(icon: "cube.transparent",
                                 title: "Quét vật thể / chi tiết",
                                 detail: "Đi một vòng quanh vật. Xuất STL, OBJ (đơn vị mm) và USDZ, kèm kích thước bao L×W×H.",
                                 supported: ObjectCaptureSession.isSupported)
                    }
                    Text("File được lưu trong app Tệp → Trên iPhone → Quét 3D.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
                .padding()
            }
            .navigationTitle("Quét 3D")
        }
    }
}

struct ModeCard: View {
    let icon: String
    let title: String
    let detail: String
    let supported: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.blue)
                .frame(width: 48)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title3.bold()).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                if !supported {
                    Text("Máy này không hỗ trợ chế độ này").font(.caption).foregroundStyle(.red)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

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
}

func mmText(_ meters: Float) -> String {
    "\(Int((meters * 1000).rounded()))"
}
