import AVFoundation
import AVKit
import Combine
import Foundation

@MainActor
final class CoachViewModel: ObservableObject {
    @Published var trainerURL: URL?
    @Published var player: AVPlayer?
    @Published var trainerTime = 0.0
    @Published var playbackSpeed: Float = 1
    @Published var isPlaying = false
    @Published var audioVolume: Float = 0.7
    @Published var isTrainerMuted = false
    @Published var isCameraReady = false
    @Published var cameraStatus = "Camera is off"
    @Published var cameraPoints: [PosePoint] = []
    @Published var cameraAspect: Float = 0.75
    @Published var referencePoses: [ReferencePose] = []
    @Published var jointStatuses: [Int: Bool] = [:]
    @Published var score: Int?
    @Published var correction = "Upload a trainer video to compare your form"
    @Published var isAnalyzingVideo = false
    @Published var analysisProgress = 0.0
    @Published var isWorkoutActive = false
    @Published var voiceCoachEnabled = true
    @Published var textCuesEnabled = true
    @Published var mirrored = true
    @Published var selectedExercise = 0
    @Published var errorMessage: String?

    let camera: CameraCapture
    private let modelPath: String
    private let speech = AVSpeechSynthesizer()
    private var playerLooper: AVPlayerLooper?
    private var playerObserver: Any?
    private var observedPlayer: AVPlayer?
    private var incorrectFrameCount = 0
    private var firstIncorrectAt: Date?
    private var incorrectJointSince: [Int: Date] = [:]
    private var lastSpokenCorrection = ""
    private var lastSpokenAt = Date.distantPast
    private var analysisRequestID = UUID()

    private let exercises = [
        ("Barbell back squat", "3 sets × 10 reps"),
        ("Dumbbell shoulder press", "3 sets × 12 reps"),
        ("Romanian deadlift", "3 sets × 10 reps"),
        ("Reverse lunge", "3 sets × 10 reps")
    ]

    init() {
        modelPath = Bundle.main.path(forResource: "pose_landmarker_lite", ofType: "task") ?? ""
        camera = CameraCapture(modelPath: modelPath)
        camera.onPose = { [weak self] points, aspect in
            Task { @MainActor in self?.receiveCameraPose(points, aspect: aspect) }
        }
        camera.onStatus = { [weak self] status, ready in
            Task { @MainActor in
                self?.cameraStatus = status
                self?.isCameraReady = ready
                if ready {
                    self?.isWorkoutActive = true
                } else if status != "Starting camera…" {
                    self?.isWorkoutActive = false
                }
            }
        }
    }

    var exerciseTitle: String { exercises[selectedExercise].0 }
    var exerciseSubtitle: String { exercises[selectedExercise].1 }
    var cameraSession: AVCaptureSession { camera.session }

    func toggleWorkout() {
        if isWorkoutActive {
            isWorkoutActive = false
            camera.stop()
            player?.pause()
            isPlaying = false
            return
        }
        camera.start()
        isWorkoutActive = true
        if player != nil {
            player?.playImmediately(atRate: playbackSpeed)
            isPlaying = true
        }
    }

    func importTrainerVideo(at destination: URL) {
        guard !modelPath.isEmpty else {
            errorMessage = "The pose model is missing from this app build."
            return
        }

        trainerURL = destination
        player?.pause()
        playerLooper = nil
        let queuePlayer = AVQueuePlayer()
        player = queuePlayer
        playerLooper = AVPlayerLooper(
            player: queuePlayer,
            templateItem: AVPlayerItem(url: destination)
        )
        queuePlayer.volume = audioVolume
        queuePlayer.isMuted = isTrainerMuted
        observePlayer()
        analyzeTrainerVideo(at: destination)
    }

    func togglePlayback() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.playImmediately(atRate: playbackSpeed)
            isPlaying = true
        }
    }

    func setSpeed(_ speed: Float) {
        playbackSpeed = speed
        if isPlaying { player?.rate = speed }
    }

    func replay() {
        player?.seek(to: .zero)
        trainerTime = 0
        player?.playImmediately(atRate: playbackSpeed)
        isPlaying = true
    }

    func stopPlayback() {
        player?.pause()
        player?.seek(to: .zero)
        trainerTime = 0
        isPlaying = false
    }

    func stepExercise(_ offset: Int) {
        selectedExercise = (selectedExercise + offset + exercises.count) % exercises.count
        stopPlayback()
    }

    func updateTrainerTime() {
        guard let player else { return }
        let seconds = player.currentTime().seconds
        if seconds.isFinite { trainerTime = seconds }
    }

    func toggleVoice() {
        voiceCoachEnabled.toggle()
        if !voiceCoachEnabled { speech.stopSpeaking(at: .immediate) }
    }

    func toggleTextCues() {
        textCuesEnabled.toggle()
    }

    func setAudioVolume(_ volume: Float) {
        audioVolume = volume
        player?.volume = volume
    }

    func toggleTrainerMute() {
        isTrainerMuted.toggle()
        player?.isMuted = isTrainerMuted
    }

    private func observePlayer() {
        if let playerObserver, let observedPlayer {
            observedPlayer.removeTimeObserver(playerObserver)
        }
        observedPlayer = player
        playerObserver = player?.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.updateTrainerTime() }
        }
    }

    private func analyzeTrainerVideo(at url: URL) {
        isAnalyzingVideo = true
        analysisProgress = 0
        referencePoses = []
        correction = "Analyzing trainer video…"
        let modelPath = self.modelPath
        let requestID = UUID()
        analysisRequestID = requestID

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let analyzer = try PoseAnalyzer(modelPath: modelPath)
                let asset = AVURLAsset(url: url)
                let duration = try await asset.load(.duration).seconds
                guard duration.isFinite, duration > 0, duration <= 300 else {
                    throw VideoAnalysisError.invalidDuration
                }
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                let interval = 0.2
                let frameCount = max(1, Int(duration / interval) + 1)
                var samples: [ReferencePose] = []
                samples.reserveCapacity(frameCount)

                for index in 0..<frameCount {
                    let time = min(Double(index) * interval, duration)
                    let imageRef = try generator.copyCGImage(
                        at: CMTime(seconds: time, preferredTimescale: 600),
                        actualTime: nil
                    )
                    let image = UIImage(cgImage: imageRef)
                    let points = try analyzer.detect(image)
                    if points.count >= 33 {
                        samples.append(ReferencePose(time: time, points: points))
                    }
                    let progress = Double(index + 1) / Double(frameCount)
                    await self?.updateAnalysisProgress(progress, requestID: requestID)
                }
                guard !samples.isEmpty else { throw VideoAnalysisError.noPose }
                await self?.completeAnalysis(samples, requestID: requestID)
            } catch {
                await self?.failAnalysis(error.localizedDescription, requestID: requestID)
            }
        }
    }

    private func updateAnalysisProgress(_ progress: Double, requestID: UUID) {
        guard analysisRequestID == requestID else { return }
        analysisProgress = progress
    }

    private func completeAnalysis(_ samples: [ReferencePose], requestID: UUID) {
        guard analysisRequestID == requestID else { return }
        referencePoses = samples
        isAnalyzingVideo = false
        correction = "Trainer pose ready — start your camera to compare"
    }

    private func failAnalysis(_ message: String, requestID: UUID) {
        guard analysisRequestID == requestID else { return }
        isAnalyzingVideo = false
        correction = "Trainer pose could not be detected"
        errorMessage = message
    }

    private func receiveCameraPose(_ points: [PosePoint], aspect: Float) {
        cameraPoints = points
        cameraAspect = aspect
        guard points.count >= 33 else {
            score = nil
            jointStatuses = [:]
            incorrectJointSince.removeAll()
            incorrectFrameCount = 0
            firstIncorrectAt = nil
            if isCameraReady {
                correction = "Move back so your full body is visible in the camera."
            }
            return
        }
        guard !referencePoses.isEmpty else {
            score = nil
            jointStatuses = [:]
            incorrectJointSince.removeAll()
            correction = "Upload a trainer video to get personalized pose tips."
            return
        }
        let reference = referencePoses.min {
            abs($0.time - trainerTime) < abs($1.time - trainerTime)
        }
        guard let reference else { return }
        let result = PoseComparator.compare(reference: reference.points, trainee: points)
        score = result.score
        let now = Date()
        var visibleJointStatuses: [Int: Bool] = [:]
        for (joint, isCorrect) in result.jointStatus {
            if isCorrect {
                incorrectJointSince.removeValue(forKey: joint)
                visibleJointStatuses[joint] = true
            } else {
                let incorrectSince = incorrectJointSince[joint] ?? now
                incorrectJointSince[joint] = incorrectSince
                visibleJointStatuses[joint] = now.timeIntervalSince(incorrectSince) >= 2
                    ? false
                    : true
            }
        }
        for joint in Array(incorrectJointSince.keys) where result.jointStatus[joint] == nil {
            incorrectJointSince.removeValue(forKey: joint)
        }
        jointStatuses = visibleJointStatuses

        if let correction = result.correction {
            self.correction = correction
            incorrectFrameCount += 1
            if firstIncorrectAt == nil { firstIncorrectAt = Date() }
            if incorrectFrameCount >= 15,
               let firstIncorrectAt,
               Date().timeIntervalSince(firstIncorrectAt) >= 2 {
                if lastSpokenCorrection != correction || Date().timeIntervalSince(lastSpokenAt) >= 6 {
                    speak(correction)
                    lastSpokenCorrection = correction
                    lastSpokenAt = Date()
                }
            }
        } else {
            incorrectFrameCount = 0
            firstIncorrectAt = nil
            correction = result.score >= 85 ? "Great form — keep it steady" : "Good work. Keep matching the trainer."
        }
    }

    private func speak(_ text: String) {
        guard voiceCoachEnabled else { return }
        if speech.isSpeaking { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = 0.48
        speech.speak(utterance)
    }

    private enum VideoAnalysisError: LocalizedError {
        case invalidDuration
        case noPose

        var errorDescription: String? {
            switch self {
            case .invalidDuration: return "Trainer videos must be between zero and five minutes."
            case .noPose: return "No clear full-body pose was found in the video."
            }
        }
    }
}

