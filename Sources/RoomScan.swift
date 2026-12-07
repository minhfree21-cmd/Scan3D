import SwiftUI
import RoomPlan
import ARKit
import QuickLook
import RealityKit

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

    @Published var paused = false

    func togglePause() {
        let ar = captureView.captureSession.arSession
        if paused {
            if let cfg = ar.configuration { ar.run(cfg) }
            paused = false
        } else {
            ar.pause()
            paused = true
        }
    }

    func stop() {
        guard running else { return }
        if paused {
            if let cfg = captureView.captureSession.arSession.configuration { captureView.captureSession.arSession.run(cfg) }
            paused = false
        }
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
            self.showResult = true
        }
    }
}

struct RoomCaptureRepresentable: UIViewRepresentable {
    let captureView: RoomCaptureView
    func makeUIView(context: Context) -> RoomCaptureView { captureView }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

struct RoomScanView: View {
    var onSwitch: ((ScanMode) -> Void)? = nil
    @StateObject private var scanner = RoomScanner()
    @Environment(\.dismiss) private var dismiss
    @State private var started = false
    @State private var stopped = false
    @State private var preview = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)

    var body: some View {
        ScanChrome(mode: .floorPlan, started: started, paused: scanner.paused,
                   doneEnabled: !stopped || scanner.result != nil,
                   busy: stopped && scanner.result == nil,
                   hint: started ? (scanner.paused ? "Đã tạm dừng" : nil) : "Nhấn nút ghi để bắt đầu quét phòng",
                   onSwitch: onSwitch,
                   onClose: { dismiss() },
                   onStart: {
                       guard RoomCaptureSession.isSupported else { return }
                       preview.session.pause()
                       started = true
                       scanner.start()
                   },
                   onPause: { scanner.togglePause() },
                   onDone: {
                       if stopped { scanner.showResult = true } else { stopped = true; scanner.stop() }
                   }) {
            if !RoomCaptureSession.isSupported {
                Text("Máy không hỗ trợ quét phòng (cần LiDAR).").foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if started {
                RoomCaptureRepresentable(captureView: scanner.captureView)
            } else {
                // Xem trước camera trước khi bấm ghi
                ARViewContainer(view: preview)
            }
        } overlay: {
            if stopped && scanner.result == nil {
                WhitePill(text: "Đang dựng mô hình…", systemName: "hourglass")
            }
        }
        .navigationDestination(isPresented: $scanner.showResult) {
            if let room = scanner.result { RoomResultView(room: room) }
        }
        .onAppear { if !started && RoomCaptureSession.isSupported { preview.session.run(ARWorldTrackingConfiguration()) } }
        .onDisappear {
            preview.session.pause()
            if started && !stopped && !scanner.showResult { scanner.stop() }
        }
    }
}

// MARK: - Kết quả: xem PlanViewer.swift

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
