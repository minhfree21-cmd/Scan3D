import SwiftUI
import RoomPlan
import ARKit
import QuickLook
import AVFoundation

// MARK: - Bộ quét phòng

final class RoomScanner: NSObject, ObservableObject, RoomCaptureViewDelegate {
    let captureView: RoomCaptureView
    @Published var result: CapturedRoom?
    @Published var showResult = false
    @Published var processing = false
    private var running = false
    private var cancelled = false

    /// Dừng mà không dựng kết quả (khi đóng / đổi chế độ trước khi bấm ghi)
    func cancel() {
        guard running else { return }
        cancelled = true
        running = false
        captureView.captureSession.stop()
    }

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
        !cancelled
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        guard !cancelled else { return }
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

    var body: some View {
        ScanChrome(mode: .floorPlan, started: started, paused: scanner.paused,
                   doneEnabled: !stopped || scanner.result != nil,
                   busy: stopped && scanner.result == nil,
                   hint: started ? (scanner.paused ? "Đã tạm dừng" : nil) : "Nhấn nút ghi để bắt đầu quét phòng",
                   onSwitch: onSwitch,
                   onClose: { dismiss() },
                   onStart: {
                       guard RoomCaptureSession.isSupported else { return }
                       // Phiên quét đã chạy sẵn từ lúc mở màn hình → bấm ghi là quét ngay, không phải chờ
                       started = true
                   },
                   onPause: { scanner.togglePause() },
                   onDone: {
                       if stopped { scanner.showResult = true } else { stopped = true; scanner.stop() }
                   }) {
            if !RoomCaptureSession.isSupported {
                Text("Máy không hỗ trợ quét phòng (cần LiDAR).").foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                RoomCaptureRepresentable(captureView: scanner.captureView)
            }
        } overlay: {
            if stopped && scanner.result == nil {
                WhitePill(text: "Đang dựng mô hình…", systemName: "hourglass")
            }
        }
        .navigationDestination(isPresented: $scanner.showResult) {
            if let room = scanner.result { RoomResultView(room: room) }
        }
        // Bật quét phòng ngay khi mở màn hình để camera hiện liền và khởi động xong trước khi bấm ghi
        .onAppear { if RoomCaptureSession.isSupported && !stopped { scanner.start() } }
        .onDisappear { if !stopped && !scanner.showResult { scanner.cancel() } }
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

// MARK: - Camera xem trước (trước khi bấm ghi) — dùng AVFoundation, tắt hẳn trước khi RoomPlan chạy

final class CameraFeed {
    let session = AVCaptureSession()
    private let q = DispatchQueue(label: "scan3d.preview")
    private var configured = false

    func start() {
        q.async {
            if !self.configured {
                self.configured = true
                self.session.beginConfiguration()
                self.session.sessionPreset = .high
                if let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                   let input = try? AVCaptureDeviceInput(device: dev), self.session.canAddInput(input) {
                    self.session.addInput(input)
                }
                self.session.commitConfiguration()
            }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    func stop(_ done: @escaping () -> Void) {
        q.async {
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async(execute: done)
        }
    }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

struct CameraPreview: UIViewRepresentable {
    let feed: CameraFeed
    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.backgroundColor = .black
        v.previewLayer.session = feed.session
        v.previewLayer.videoGravity = .resizeAspectFill
        return v
    }
    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}
