# Form pose coach

The web app uses a Go HTTP backend and MoveNet Lightning running locally through ONNX Runtime. It samples an uploaded trainer video, then compares camera snapshots with the nearest trainer pose at the current video time. MoveNet detects 17 body landmarks; the API maps them into the web UI's 33-point skeleton format, with face, hand, and foot details approximated from their nearest detected landmark.

## Run locally

Install Go 1.24 or newer, FFmpeg (including `ffprobe`), and ONNX Runtime. On macOS with Homebrew:

```bash
brew install go ffmpeg onnxruntime
```

From the project folder:

```bash
cd backend
go run .
```

The ONNX model is included at `backend/models/movenet-lightning-int8.onnx` from [onnx-community/movenet-lightning-web](https://huggingface.co/onnx-community/movenet-lightning-web) (Apache-2.0). Open `http://localhost:8000`, grant camera access, and upload a trainer video (MP4, MOV, M4V, WebM, or AVI; up to 100 MB and five minutes). The trainer should be visible head-to-toe in a well-lit video. Camera permission requires a secure context; `localhost` qualifies for local testing.

Set `LISTEN_ADDR` to change the bind address, `POSE_MODEL_PATH` to use another compatible ONNX model, `ONNXRUNTIME_SHARED_LIBRARY_PATH` when ONNX Runtime is installed outside its default location, or `WEB_ROOT` to serve the UI from another directory. By default, the server listens only on `127.0.0.1:8000`.

## Pose comparison

Trainer poses are sampled five times per second. During a workout, camera frames are sent to `/api/analyze` at about four frames per second. Elbow, shoulder, hip, and knee angles are compared; a joint is marked outside the target when its angle differs by more than 25 degrees. The UI waits for at least 15 consecutive incorrect analysis frames and two seconds before showing a correction.

The service stores reference landmarks only in process memory, accepts up to five recent trainer references, and discards them when it stops. Uploaded video is written to a short-lived temporary directory for decoding and removed afterward; camera frames are processed in memory and are not saved. This is a form-coaching aid, not medical or safety-critical guidance.

For use from a separate phone, deploy behind HTTPS with authentication and appropriate network controls; do not expose this development server directly to the internet.

## Native iOS app

The SwiftUI app is in `ios/`. It uses MediaPipe Tasks Vision and the bundled Lite pose model to analyze both the imported trainer video and the front-camera feed on the iPhone. The trainer video loops continuously and stays unobstructed in the main view when a session starts; the trainee camera and the color-coded pose skeleton appear in separate portrait panels that preserve the camera image's aspect ratio. A fixed-size coach-tip card directly below the trainer video gives a specific arm, shoulder, hip, or knee adjustment based on the largest angle difference, and prompts the trainee to move back if the full body is not visible. Trainer landmarks are sampled at five frames per second; camera poses are compared to the nearest trainer-video timestamp using shoulder, elbow, hip, and knee angles. A joint remains green until its mismatch exceeds the 25-degree tolerance continuously for two seconds, then turns red. A spoken correction is announced after 15 consecutive mismatching frames spanning at least two seconds.

The video, camera frames, and landmarks stay on the device. Videos selected from Photos (up to 250 MB and five minutes) are copied into the app's Documents folder for local playback and analysis, and the copy is excluded from device backups. The iOS app does not use the Go web backend.

### Open and install

1. Install Xcode and XcodeGen (`brew install xcodegen` if needed).
2. From the project folder run `cd ios && xcodegen generate`, then open `FormCoach.xcodeproj`.
3. In Xcode, select the FormCoach target and choose your Apple development team under **Signing & Capabilities**. Change the bundle identifier if it conflicts with another app.
4. Connect and trust your iPhone, enable Developer Mode if prompted, select it as the run destination, and press **Run**.

The app supports iOS 17 and later. The first Xcode build resolves the MediaPipe Swift package and needs an internet connection. Simulator builds are useful for layout checks; camera-based pose tracking requires a physical iPhone. Lighting, camera framing, clothing, and the trainer video's visibility affect pose estimates; this is a coaching aid, not medical or safety-critical guidance.

Build for a physical iPhone from the command line:

```bash
xcodebuild -project ios/FormCoach.xcodeproj -scheme FormCoach \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES build
```
