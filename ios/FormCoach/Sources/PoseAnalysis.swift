import AVFoundation
import CoreImage
import MediaPipeTasksVision
import UIKit

struct PosePoint: Sendable {
    let x: Float
    let y: Float
    let z: Float
    let visibility: Float
}

struct ReferencePose: Sendable {
    let time: Double
    let points: [PosePoint]
}

struct PoseComparison: Sendable {
    let score: Int
    let jointStatus: [Int: Bool]
    let correction: String?
}

enum PoseComparator {
    private static let angleTriples: [(joint: Int, points: (Int, Int, Int), label: String)] = [
        (13, (11, 13, 15), "left elbow"),
        (14, (12, 14, 16), "right elbow"),
        (11, (13, 11, 23), "left shoulder"),
        (12, (14, 12, 24), "right shoulder"),
        (23, (11, 23, 25), "left hip"),
        (24, (12, 24, 26), "right hip"),
        (25, (23, 25, 27), "left knee"),
        (26, (24, 26, 28), "right knee")
    ]

    static let connections: [(Int, Int)] = [
        (0, 1), (1, 2), (2, 3), (3, 7), (0, 4), (4, 5), (5, 6), (6, 8),
        (9, 10), (11, 12), (11, 13), (13, 15), (15, 17), (15, 19), (15, 21),
        (17, 19), (12, 14), (14, 16), (16, 18), (16, 20), (16, 22), (18, 20),
        (11, 23), (12, 24), (23, 24), (23, 25), (25, 27), (27, 29), (27, 31),
        (29, 31), (24, 26), (26, 28), (28, 30), (28, 32), (30, 32)
    ]

    static func compare(reference: [PosePoint], trainee: [PosePoint]) -> PoseComparison {
        guard reference.count >= 33, trainee.count >= 33 else {
            return PoseComparison(score: 0, jointStatus: [:], correction: nil)
        }

        var differences: [(joint: Int, label: String, delta: Double)] = []
        for item in angleTriples {
            let indices = [item.points.0, item.points.1, item.points.2]
            guard indices.allSatisfy({ reference[$0].visibility > 0.25 && trainee[$0].visibility > 0.25 }),
                  let referenceAngle = angle(reference, item.points),
                  let traineeAngle = angle(trainee, item.points) else { continue }
            differences.append((item.joint, item.label, abs(referenceAngle - traineeAngle)))
        }
        guard !differences.isEmpty else {
            return PoseComparison(score: 0, jointStatus: [:], correction: nil)
        }

        let averageDifference = differences.map(\.delta).reduce(0, +) / Double(differences.count)
        let score = max(0, min(100, Int((100 - averageDifference * 1.5).rounded())))
        let status = Dictionary(uniqueKeysWithValues: differences.map { ($0.joint, $0.delta <= 25) })
        let correction = differences
            .filter { $0.delta > 25 }
            .max(by: { $0.delta < $1.delta })
            .map { correction(for: $0.label) }
        return PoseComparison(score: score, jointStatus: status, correction: correction)
    }

    private static func correction(for joint: String) -> String {
        switch joint {
        case "left elbow": return "Match the bend of your left arm to the trainer."
        case "right elbow": return "Match the bend of your right arm to the trainer."
        case "left shoulder": return "Adjust your left arm position to match the trainer."
        case "right shoulder": return "Adjust your right arm position to match the trainer."
        case "left hip": return "Adjust your left hip bend to match the trainer."
        case "right hip": return "Adjust your right hip bend to match the trainer."
        case "left knee": return "Adjust your left knee bend to match the trainer."
        case "right knee": return "Adjust your right knee bend to match the trainer."
        default: return "Adjust your pose to match the trainer."
        }
    }

    static func isCorrect(_ connection: (Int, Int), statuses: [Int: Bool]) -> Bool {
        let keys: [Int]
        switch connection {
        case (11, 12): keys = [11, 12]
        case (11, 13): keys = [11, 13]
        case (13, 15): keys = [13]
        case (12, 14): keys = [12, 14]
        case (14, 16): keys = [14]
        case (11, 23): keys = [11, 23]
        case (12, 24): keys = [12, 24]
        case (23, 24): keys = [23, 24]
        case (23, 25): keys = [23, 25]
        case (25, 27): keys = [25]
        case (24, 26): keys = [24, 26]
        case (26, 28): keys = [26]
        default: keys = []
        }
        guard !keys.isEmpty else { return true }
        return keys.allSatisfy { statuses[$0] ?? true }
    }

    private static func angle(_ pose: [PosePoint], _ points: (Int, Int, Int)) -> Double? {
        let a = pose[points.0]
        let b = pose[points.1]
        let c = pose[points.2]
        let ab = (Double(a.x - b.x), Double(a.y - b.y), Double(a.z - b.z))
        let cb = (Double(c.x - b.x), Double(c.y - b.y), Double(c.z - b.z))
        let dot = ab.0 * cb.0 + ab.1 * cb.1 + ab.2 * cb.2
        let magnitudeAB = sqrt(ab.0 * ab.0 + ab.1 * ab.1 + ab.2 * ab.2)
        let magnitudeCB = sqrt(cb.0 * cb.0 + cb.1 * cb.1 + cb.2 * cb.2)
        guard magnitudeAB > 0, magnitudeCB > 0 else { return nil }
        let cosine = max(-1, min(1, dot / (magnitudeAB * magnitudeCB)))
        return acos(cosine) * 180 / .pi
    }
}

final class PoseAnalyzer {
    private let landmarker: PoseLandmarker

    init(modelPath: String) throws {
        var options = PoseLandmarkerOptions()
        options.baseOptions.modelAssetPath = modelPath
        options.runningMode = .image
        options.numPoses = 1
        options.minPoseDetectionConfidence = 0.5
        options.minPosePresenceConfidence = 0.5
        options.minTrackingConfidence = 0.5
        landmarker = try PoseLandmarker(options: options)
    }

    func detect(_ image: UIImage) throws -> [PosePoint] {
        let mpImage = try MPImage(uiImage: image)
        guard let landmarks = try landmarker.detect(image: mpImage).landmarks.first else {
            return []
        }
        return landmarks.map {
            PosePoint(x: $0.x, y: $0.y, z: $0.z, visibility: $0.visibility ?? 1)
        }
    }
}

final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    var onPose: (([PosePoint], Float) -> Void)?
    var onStatus: ((String, Bool) -> Void)?

    private let sessionQueue = DispatchQueue(label: "formcoach.camera.session")
    private let inferenceQueue = DispatchQueue(label: "formcoach.camera.inference")
    private let stateLock = NSLock()
    private let ciContext = CIContext()
    private let modelPath: String
    private var analyzer: PoseAnalyzer?
    private var configured = false
    private var lastFrameTime = 0.0
    private var startRequested = false
    private var inferenceFailed = false

    init(modelPath: String) {
        self.modelPath = modelPath
        super.init()
    }

    func start() {
        stateLock.lock()
        guard !startRequested else {
            stateLock.unlock()
            return
        }
        startRequested = true
        inferenceFailed = false
        stateLock.unlock()
        onStatus?("Starting camera…", false)

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.configureAndStart()
                } else {
                    self.resetStartRequest()
                    self.onStatus?("Camera access is off. Enable it in Settings.", false)
                }
            }
        default:
            resetStartRequest()
            onStatus?("Camera access is off. Enable it in Settings.", false)
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.resetStartRequest()
            self.onStatus?("Camera paused", false)
        }
    }

    private func configureAndStart() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard !self.session.isRunning else { return }
            if !self.configured {
                self.session.beginConfiguration()
                self.session.sessionPreset = self.session.canSetSessionPreset(.vga640x480)
                    ? .vga640x480
                    : .medium
                do {
                    guard let device = AVCaptureDevice.default(
                        .builtInWideAngleCamera,
                        for: .video,
                        position: .front
                    ) else {
                        throw CameraError.unavailable
                    }
                    let input = try AVCaptureDeviceInput(device: device)
                    guard self.session.canAddInput(input) else { throw CameraError.configuration }
                    self.session.addInput(input)

                    let output = AVCaptureVideoDataOutput()
                    output.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ]
                    output.alwaysDiscardsLateVideoFrames = true
                    output.setSampleBufferDelegate(self, queue: self.inferenceQueue)
                    guard self.session.canAddOutput(output) else { throw CameraError.configuration }
                    self.session.addOutput(output)
                    if let connection = output.connection(with: .video) {
                        if connection.isVideoRotationAngleSupported(90) {
                            connection.videoRotationAngle = 90
                        }
                    }
                    self.configured = true
                } catch {
                    self.session.commitConfiguration()
                    self.resetStartRequest()
                    self.onStatus?("Could not start camera: \(error.localizedDescription)", false)
                    return
                }
                self.session.commitConfiguration()
            }
            self.session.startRunning()
            self.onStatus?("Camera ready", true)
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard timestamp.isFinite, timestamp - lastFrameTime >= 0.2 else { return }
        lastFrameTime = timestamp
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        autoreleasepool {
            do {
                if analyzer == nil { analyzer = try PoseAnalyzer(modelPath: modelPath) }
                let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
                guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
                let image = UIImage(cgImage: cgImage, scale: 1, orientation: .up)
                onPose?(try analyzer?.detect(image) ?? [], Float(cgImage.width) / Float(cgImage.height))
            } catch {
                stateLock.lock()
                let shouldReport = !inferenceFailed
                inferenceFailed = true
                stateLock.unlock()
                guard shouldReport else { return }
                let message = "Pose tracking error: \(error.localizedDescription)"
                sessionQueue.async { [weak self] in
                    guard let self else { return }
                    if self.session.isRunning { self.session.stopRunning() }
                    self.resetStartRequest()
                    self.onStatus?(message, false)
                }
            }
        }
    }

    private func resetStartRequest() {
        stateLock.lock()
        startRequested = false
        stateLock.unlock()
    }

    private enum CameraError: LocalizedError {
        case unavailable
        case configuration

        var errorDescription: String? {
            switch self {
            case .unavailable: return "No front camera was found."
            case .configuration: return "The camera session could not be configured."
            }
        }
    }
}
