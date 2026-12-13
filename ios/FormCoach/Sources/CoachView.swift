import AVKit
import PhotosUI
import SwiftUI

struct CoachView: View {
    @StateObject private var model = CoachViewModel()
    @State private var selectedVideo: PhotosPickerItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                exerciseHeading
                stage
                playbackControls
                coachCard
                progressCard
                flipModeCard
            }

            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 30)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background(Color(hex: 0x101311).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onChange(of: selectedVideo) { _, item in
            guard let item else { return }
            Task {
                do {
                    guard let video = try await item.loadTransferable(type: TrainerVideoFile.self) else {
                        model.errorMessage = "The selected video could not be loaded."
                        return
                    }
                    model.importTrainerVideo(at: video.url)
                } catch {
                    model.errorMessage = "Could not load the trainer video: \(error.localizedDescription)"
                }
                selectedVideo = nil
            }
        }
        .alert("Form Coach", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var trainerVideoPicker: some View {
        let hasVideo = model.trainerURL != nil
        return PhotosPicker(selection: $selectedVideo, matching: .videos) {
            Label(hasVideo ? "Change video" : "Upload trainer video", systemImage: "plus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(hex: 0xE0EBE2))
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 11))
        }
    }

    private var header: some View {
        HStack {
            HStack(spacing: 8) {
                HStack(alignment: .bottom, spacing: 2) {
                    Capsule().frame(width: 4, height: 12)
                    Capsule().frame(width: 4, height: 18)
                    Capsule().frame(width: 4, height: 9)
                }
                .foregroundStyle(Color(hex: 0x84E0A1))
                Text("form").font(.system(size: 23, weight: .bold, design: .rounded))
                Text(".").font(.system(size: 23, weight: .bold, design: .rounded)).foregroundStyle(Color(hex: 0x84E0A1))
                    .padding(.leading, -8)
            }
            Spacer()
            Label("ON-DEVICE", systemImage: "lock.fill")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(0.7)
                .foregroundStyle(Color(hex: 0xA6B7AA))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.06), in: Capsule())
        }
        .foregroundStyle(.white)
        .padding(.bottom, 2)
    }

    private var exerciseHeading: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("TODAY’S EXERCISE")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(Color(hex: 0x91A095))
                Spacer()
                Text(String(format: "%02d / 04", model.selectedExercise + 1))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(hex: 0x9EAAA1))
            }
            Text(model.exerciseTitle)
                .font(.system(size: 27, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.8)
                .lineLimit(1)
            HStack(spacing: 7) {
                Text("Intermediate")
                Text("·")
                Text(model.exerciseSubtitle)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color(hex: 0xA6B1A8))
        }
    }

    private var stage: some View {
        VStack(spacing: 12) {
            HStack {
                Text("TRAINER VIDEO")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(Color(hex: 0x91A095))
                Spacer()
                if model.isAnalyzingVideo {
                    ProgressView(value: model.analysisProgress)
                        .tint(Color(hex: 0x84E0A1))
                        .frame(width: 54)
                }
            }

            ZStack(alignment: .bottomLeading) {
                trainerScene
                .frame(height: 340)
                .clipShape(RoundedRectangle(cornerRadius: 18))

                HStack(spacing: 6) {
                    Circle().fill(model.isCameraReady ? Color(hex: 0x84E0A1) : Color(hex: 0xB6B1A8))
                        .frame(width: 6, height: 6)
                    Text(model.isCameraReady ? "CAMERA LIVE · TRAINER DEMO" : stageStatus)
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.8)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.black.opacity(0.62), in: Capsule())
                .padding(12)
            }

            formTipCard

            if model.isWorkoutActive || model.isCameraReady {
                HStack(alignment: .top, spacing: 10) {
                    cameraFeedWindow
                    skeletonWindow
                }
                .animation(.easeInOut(duration: 0.2), value: model.cameraAspect)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(spacing: 10) {
                trainerVideoPicker
                Button {
                    model.toggleWorkout()
                } label: {
                    Label(model.isWorkoutActive ? "Stop session" : "Start session", systemImage: model.isWorkoutActive ? "stop.fill" : "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(hex: 0x102015))
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(Color(hex: 0x84E0A1), in: RoundedRectangle(cornerRadius: 11))
                }
            }
        }
    }

    private var stageStatus: String {
        switch model.cameraStatus {
        case "Camera is off", "Camera paused":
            return "TRAINER DEMO"
        default:
            return model.cameraStatus.uppercased()
        }
    }

    private var formTipCard: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: model.score.map { $0 < 75 ? "arrow.up.right.circle.fill" : "checkmark.circle.fill" } ?? "sparkle")
                .font(.system(size: 17))
                .foregroundStyle(model.score.map { $0 < 75 ? Color(hex: 0xFF9B71) : Color(hex: 0x84E0A1) } ?? Color(hex: 0x84E0A1))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text(model.score.map { $0 < 75 ? "TRY THIS" : "COACH TIP" } ?? "COACH TIP")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(Color(hex: 0x8B9990))
                Text(model.textCuesEnabled ? model.correction : "Turn on Text cues to see written pose tips.")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xE2EAE4))
                    .lineLimit(2)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(height: 104, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: 0x191E1A), in: RoundedRectangle(cornerRadius: 14))
    }

    private var trainerScene: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x202923), Color(hex: 0x111713)], startPoint: .top, endPoint: .bottom)
            grid
            if let player = model.player {
                VideoPlayer(player: player)
                    .background(.black)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "figure.strengthtraining.traditional")
                        .font(.system(size: 58, weight: .light))
                        .foregroundStyle(Color(hex: 0x91CDA2))
                    Text("Add your trainer’s video")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                    Text("Choose a clip up to five minutes long")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
    }

    private var grid: some View {
        Canvas { context, size in
            var path = Path()
            stride(from: 0.0, through: Double(size.width), by: 30).forEach { x in
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
            }
            stride(from: 0.0, through: Double(size.height), by: 30).forEach { y in
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(path, with: .color(.white.opacity(0.035)), lineWidth: 0.6)
        }
    }

    private var cameraFeedWindow: some View {
        VStack(spacing: 7) {
            HStack(spacing: 4) {
                Circle()
                    .fill(model.isCameraReady ? Color(hex: 0x84E0A1) : Color(hex: 0x87948B))
                    .frame(width: 6, height: 6)
                Text("CAMERA FEED")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Button {
                    model.mirrored.toggle()
                } label: {
                    Image(systemName: "arrow.left.and.right")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Mirror camera preview")
            }
            .foregroundStyle(Color(hex: 0xDCE6DE))

            ZStack {
                if model.isCameraReady {
                    CameraPreview(session: model.cameraSession)
                        .scaleEffect(x: model.mirrored ? -1 : 1)
                } else {
                    cameraPlaceholder
                }
            }
            .aspectRatio(cameraDisplayAspect, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .background(Color(hex: 0x111713))
            .clipShape(RoundedRectangle(cornerRadius: 11))
        }
        .frame(maxWidth: .infinity)
    }

    private var skeletonWindow: some View {
        VStack(spacing: 7) {
            HStack(spacing: 4) {
                Image(systemName: "figure.stand")
                    .foregroundStyle(Color(hex: 0x84E0A1))
                Text("POSE SKELETON")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if let score = model.score {
                    Text("\(score)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(hex: 0x102015))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(Color(hex: 0x84E0A1), in: Capsule())
                }
            }
            .foregroundStyle(Color(hex: 0xDCE6DE))

            ZStack {
                RoundedRectangle(cornerRadius: 11)
                    .fill(Color(hex: 0x111713))
                if model.cameraPoints.count >= 33 {
                    PoseSkeleton(
                        points: model.cameraPoints,
                        jointStatuses: model.jointStatuses
                    )
                    .scaleEffect(x: model.mirrored ? -1 : 1)
                    .aspectRatio(cameraDisplayAspect, contentMode: .fit)
                } else {
                    Text(model.cameraStatus == "Starting camera…" ? "Finding your pose…" : "Waiting for your pose")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(hex: 0x87948B))
                        .multilineTextAlignment(.center)
                        .padding(10)
                }
            }
            .aspectRatio(cameraDisplayAspect, contentMode: .fit)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
    }

    private var cameraDisplayAspect: CGFloat {
        let aspect = max(0.1, CGFloat(model.cameraAspect))
        return aspect > 1 ? 1 / aspect : aspect
    }

    private var cameraPlaceholder: some View {
        VStack(spacing: 7) {
            if model.isWorkoutActive {
                ProgressView()
                    .tint(Color(hex: 0x84E0A1))
            } else {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(Color(hex: 0x91CDA2))
            }
            Text(model.isWorkoutActive ? "Starting camera" : "Camera unavailable")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
            Text(model.cameraStatus)
                .font(.system(size: 8))
                .foregroundStyle(.white.opacity(0.62))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 6)
        }
    }

    private var playbackControls: some View {
        VStack(spacing: 12) {
            HStack {
                Text("PLAYBACK SPEED")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Color(hex: 0x87948B))
                Spacer()
                ForEach([Float(0.5), 1, 1.5, 2], id: \.self) { speed in
                    Button {
                        model.setSpeed(speed)
                    } label: {
                        Text(speed == 1 ? "1×" : "\(speed.formatted())×")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(model.playbackSpeed == speed ? Color(hex: 0x101A13) : Color(hex: 0xA6B1A8))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(model.playbackSpeed == speed ? Color(hex: 0x84E0A1) : Color.white.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 0) {
                playbackButton("backward.end.fill") { model.stepExercise(-1) }
                Spacer()
                playbackButton("playpause.fill", prominent: true) { model.togglePlayback() }
                Spacer()
                playbackButton("stop.fill") { model.stopPlayback() }
                Spacer()
                playbackButton("arrow.counterclockwise") { model.replay() }
                Spacer()
                playbackButton("forward.end.fill") { model.stepExercise(1) }
            }
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
            HStack(spacing: 10) {
                Button { model.toggleVoice() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "waveform")
                            .foregroundStyle(model.voiceCoachEnabled ? Color(hex: 0x84E0A1) : Color(hex: 0x87948B))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Voice coach").font(.system(size: 10, weight: .semibold))
                            Text(model.voiceCoachEnabled ? "Audio cues on" : "Audio cues off")
                                .font(.system(size: 9)).foregroundStyle(Color(hex: 0x87948B))
                        }
                    }
                }
                .buttonStyle(.plain)
                Button { model.toggleTrainerMute() } label: {
                    Image(systemName: model.isTrainerMuted || model.audioVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: 0x87948B))
                }
                .buttonStyle(.plain)
                Slider(value: Binding(
                    get: { Double(model.audioVolume) },
                    set: { model.setAudioVolume(Float($0)) }
                ), in: 0...1)
                .tint(Color(hex: 0x84E0A1))
                .frame(width: 64)
                Button { model.toggleTextCues() } label: {
                    Label("Text cues", systemImage: "text.bubble")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(model.textCuesEnabled ? Color(hex: 0x84E0A1) : Color(hex: 0x87948B))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color(hex: 0x191E1A), in: RoundedRectangle(cornerRadius: 16))
    }

    private func playbackButton(_ symbol: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 14 : 12, weight: .semibold))
                .foregroundStyle(prominent ? Color(hex: 0x102015) : Color(hex: 0xC6D0C8))
                .frame(width: prominent ? 38 : 28, height: prominent ? 38 : 30)
                .background(prominent ? Color(hex: 0x84E0A1) : .clear, in: Circle())
        }
        .buttonStyle(.plain)
    }

    private var coachCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("LIVE FEEDBACK")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(Color(hex: 0x8B9990))
                    Text("Your form score")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                Spacer()
                Text(model.score.map(String.init) ?? "—")
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .foregroundStyle(model.score == nil ? Color(hex: 0x7F8A82) : Color(hex: 0x84E0A1))
                Text("/100")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(hex: 0x829087))
                    .padding(.top, 9)
            }
            ProgressView(value: Double(model.score ?? 0), total: 100)
                .tint(Color(hex: 0x84E0A1))
            Text("Joints within 25° of the trainer are marked green; differences are red.")
                .font(.system(size: 10))
                .foregroundStyle(Color(hex: 0x819087))
        }
        .padding(16)
        .background(Color(hex: 0x191E1A), in: RoundedRectangle(cornerRadius: 16))
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("YOUR PROGRESS")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(Color(hex: 0x8B9990))
                    Text("You’re building consistency")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                Spacer()
                Text("DAY  /  WEEK")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color(hex: 0x9AA69D))
            }
            HStack(spacing: 10) {
                progressMetric(value: "2", label: "exercises", icon: "figure.run")
                progressMetric(value: "18", label: "minutes", icon: "clock")
                progressMetric(value: "84%", label: "form score", icon: "chart.line.uptrend.xyaxis")
            }
        }
        .padding(16)
        .background(Color(hex: 0x191E1A), in: RoundedRectangle(cornerRadius: 16))
    }

    private func progressMetric(value: String, label: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Color(hex: 0x84E0A1))
            Text(value).font(.system(size: 17, weight: .bold, design: .rounded)).foregroundStyle(.white)
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(Color(hex: 0x8B9990))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 11))
    }

    private var flipModeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "arrow.left.and.right")
                    .foregroundStyle(Color(hex: 0x84E0A1))
                Text("MIRROR & PRACTICE")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(Color(hex: 0xAAB6AD))
                Spacer()
                Button(model.mirrored ? "Mirrored" : "Normal") { model.mirrored.toggle() }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x84E0A1))
            }
            Text("Follow the trainer, then practice with your camera. Your video stays on this iPhone.")
                .font(.system(size: 11))
                .foregroundStyle(Color(hex: 0xA0ADA4))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Color(hex: 0x191E1A), in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.previewLayer.session = session
        if let connection = uiView.previewLayer.connection {
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        }
    }
}

private final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

private struct PoseSkeleton: View {
    let points: [PosePoint]
    let jointStatuses: [Int: Bool]

    var body: some View {
        Canvas { context, size in
            guard points.count >= 33 else { return }
            let point = { (index: Int) -> CGPoint in
                return CGPoint(
                    x: CGFloat(points[index].x) * size.width,
                    y: CGFloat(points[index].y) * size.height
                )
            }

            for (index, edge) in PoseComparator.connections.enumerated() {
                guard points[edge.0].visibility > 0.25, points[edge.1].visibility > 0.25 else { continue }
                var path = Path()
                path.move(to: point(edge.0))
                path.addLine(to: point(edge.1))
                let correct = PoseComparator.isCorrect(edge, statuses: jointStatuses)
                context.stroke(
                    path,
                    with: .color(correct ? Color(hex: 0x79E59A) : Color(hex: 0xFF5C62)),
                    style: StrokeStyle(lineWidth: index < 9 ? 2 : 3, lineCap: .round, lineJoin: .round)
                )
            }
            for index in points.indices {
                guard points[index].visibility > 0.25 else { continue }
                let center = point(index)
                let rect = CGRect(x: center.x - 2.5, y: center.y - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: rect), with: .color(Color(hex: 0xF5FFF6)))
            }
        }
        .allowsHitTesting(false)
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
