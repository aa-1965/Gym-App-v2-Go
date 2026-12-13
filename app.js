const $ = (selector) => document.querySelector(selector);
const $$ = (selector) => [...document.querySelectorAll(selector)];

const toast = $("#toast");
const traineeScene = $("#traineeScene");
const cameraVideo = $("#cameraVideo");
const trainerVideo = $("#trainerVideo");
const poseCanvas = $("#poseCanvas");
const poseContext = poseCanvas.getContext("2d");
const cameraPlaceholder = $("#cameraPlaceholder");
const cameraButton = $("#cameraButton");
const startButton = $("#startButton");
const sessionState = $("#sessionState");
const recordingState = $(".recording-state");
const flipModePanel = $("#flipModePanel");
const exerciseDialog = $("#exerciseDialog");

let cameraStream;
let sessionActive = false;
let isMuted = false;
let trainerPlaying = true;
let currentExercise = 0;
let toastTimeout;
let incorrectFrameCount = 0;
let incorrectStartedAt = 0;
let demoFrameTimer;
let analysisTimer;
let analysisBusy = false;
let analysisErrorShown = false;
let referenceId = null;
let trainerObjectUrl = null;
let lastFormResult = null;

const exercises = [
  { title: "Barbell back squat", difficulty: "Intermediate", sets: "3 sets × 10 reps", cue: "Feet shoulder-width apart. Brace your core before you descend." },
  { title: "Dumbbell shoulder press", difficulty: "Beginner", sets: "3 sets × 12 reps", cue: "Keep your ribs stacked over your hips as you press overhead." },
  { title: "Romanian deadlift", difficulty: "Intermediate", sets: "3 sets × 10 reps", cue: "Hinge at your hips and keep the weights close to your legs." },
  { title: "Goblet lunge", difficulty: "Beginner", sets: "3 sets × 8 reps", cue: "Step far enough forward to keep your front heel grounded." },
];

function showToast(message, kind = "") {
  toast.textContent = message;
  toast.className = `toast visible ${kind}`.trim();
  window.clearTimeout(toastTimeout);
  toastTimeout = window.setTimeout(() => toast.classList.remove("visible"), 3600);
}

function updateExercise(index) {
  clearTrainerReference();
  setMobileVideoView("trainer");
  currentExercise = (index + exercises.length) % exercises.length;
  const exercise = exercises[currentExercise];
  $("#exerciseTitle").textContent = exercise.title;
  $(".difficulty").innerHTML = `<span>●</span> ${exercise.difficulty} <b>·</b> ${exercise.sets}`;
  $(".exercise-index").textContent = `${String(currentExercise + 1).padStart(2, "0")} / 04`;
  $("#cueBanner strong").textContent = exercise.cue;
  $("#trainerCaption").textContent = `Coach Jordan · ${exercise.title}`;
  $("#trainerTime").textContent = currentExercise === 0 ? "00:18" : "00:12";
  $("#scrubProgress").style.width = currentExercise === 0 ? "43%" : "29%";
  $("#exerciseDialog").close();
  if (sessionActive) stopSession();
  showToast(`${exercise.title} selected`);
}

function clearTrainerReference() {
  referenceId = null;
  if (trainerObjectUrl) URL.revokeObjectURL(trainerObjectUrl);
  trainerObjectUrl = null;
  trainerVideo.pause();
  trainerVideo.removeAttribute("src");
  trainerVideo.load();
  $("#trainerScene").classList.remove("has-video");
  traineeScene.classList.remove("comparison-active");
  $("#uploadTrainerButton").disabled = false;
  $("#uploadTrainerButton").innerHTML = '＋ <span>Upload video</span>';
}

async function enableCamera() {
  if (cameraStream) return true;
  if (!navigator.mediaDevices?.getUserMedia) {
    showToast("Camera access requires a secure browser context (HTTPS or localhost).", "error");
    return false;
  }
  try {
    cameraStream = await navigator.mediaDevices.getUserMedia({
      video: { facingMode: "user", width: { ideal: 1280 }, height: { ideal: 720 } },
      audio: false,
    });
    cameraVideo.srcObject = cameraStream;
    traineeScene.classList.add("video-active", "camera-live");
    cameraPlaceholder.hidden = true;
    $("#cameraStatus").textContent = "CAMERA READY";
    cameraButton.innerHTML = "<span>✓</span> Camera enabled";
    return true;
  } catch (error) {
    const message = error.name === "NotAllowedError"
      ? "Camera permission was denied. Allow camera access in your browser to continue."
      : error.name === "NotFoundError"
        ? "No camera was found. Connect a camera and try again."
        : "Unable to start the camera. Check your browser permissions and try again.";
    showToast(message, "error");
    return false;
  }
}

function stopCamera() {
  if (cameraStream) {
    cameraStream.getTracks().forEach((track) => track.stop());
    cameraStream = undefined;
  }
  cameraVideo.srcObject = null;
  traineeScene.classList.remove("video-active", "camera-live");
  cameraPlaceholder.hidden = false;
  $("#cameraStatus").textContent = "CAMERA OFF";
  cameraButton.innerHTML = "<span>▣</span> Enable camera";
}

async function startSession() {
  if (sessionActive) {
    stopSession();
    return;
  }
  const ready = await enableCamera();
  if (!ready) return;
  sessionActive = true;
  document.body.classList.add("session-active");
  document.body.classList.remove("warning-state");
  incorrectFrameCount = 0;
  incorrectStartedAt = 0;
  recordingState.classList.add("live");
  sessionState.textContent = "SESSION ACTIVE · FORM TRACKING";
  startButton.classList.add("stop-session");
  startButton.innerHTML = '<span class="start-symbol">■</span> End session';
  $("#scoreValue").textContent = "—";
  $("#scoreMessage").textContent = "Finding your pose…";
  $("#scoreSubmessage").textContent = "MoveNet · local analysis";
  $("#cameraStatus").textContent = "ANALYZING";
  $("#cameraStatus").classList.add("analyzing");
  $("#cameraOverlay").innerHTML = '<span class="overlay-dot"></span> MOVENET POSE';
  $("#cameraOverlay").style.display = "flex";
  $("#coachCue").classList.add("visible");
  analysisErrorShown = false;
  analysisTimer = window.setInterval(analyzeCameraFrame, 250);
  analyzeCameraFrame();
  showToast(referenceId
    ? "Pose tracking started. Comparing your movement with the trainer."
    : "Pose tracking started. Upload a trainer video to compare form.");
}

function stopSession() {
  sessionActive = false;
  window.clearInterval(analysisTimer);
  analysisTimer = undefined;
  document.body.classList.remove("session-active");
  recordingState.classList.remove("live");
  sessionState.textContent = cameraStream ? "CAMERA READY" : "READY WHEN YOU ARE";
  startButton.classList.remove("stop-session");
  startButton.innerHTML = '<span class="start-symbol">▶</span> Start session';
  $("#cameraOverlay").style.display = "";
  $("#cameraOverlay").innerHTML = '<span class="overlay-dot"></span> FORM CHECK ON';
  $("#cameraStatus").classList.remove("analyzing", "error");
  poseContext.clearRect(0, 0, poseCanvas.width, poseCanvas.height);
  $("#coachCue").classList.remove("visible");
  document.body.classList.remove("warning-state", "corrections-visible");
  if (cameraStream) stopCamera();
}

function playTrainer() {
  if (trainerSceneHasVideo()) {
    if (trainerVideo.paused) {
      trainerVideo.play().catch(() => showToast("Tap play again to start the trainer video.", "error"));
    } else {
      trainerVideo.pause();
    }
    return;
  }
  trainerPlaying = !trainerPlaying;
  $("#playButton").textContent = trainerPlaying ? "Ⅱ" : "▶";
  $("#playButton").setAttribute("aria-label", trainerPlaying ? "Pause trainer video" : "Play trainer video");
  $("#trainerCaption").textContent = trainerPlaying
    ? `Coach Jordan · ${exercises[currentExercise].title}`
    : "Trainer demo paused";
  showToast(trainerPlaying ? "Trainer demo playing" : "Trainer demo paused");
}

function replayLastExercise() {
  if (trainerSceneHasVideo()) {
    trainerVideo.currentTime = 0;
    trainerVideo.play().catch(() => showToast("Tap play again to replay the trainer video.", "error"));
    return;
  }
  const scene = $("#trainerScene");
  scene.classList.remove("squat-motion");
  void scene.offsetWidth;
  scene.classList.add("squat-motion");
  $("#trainerCaption").textContent = "Replaying the last movement";
  window.setTimeout(() => {
    scene.classList.remove("squat-motion");
    $("#trainerCaption").textContent = `Coach Jordan · ${exercises[currentExercise].title}`;
  }, 1700);
  showToast("Replaying the last movement");
}

function trainerSceneHasVideo() {
  return $("#trainerScene").classList.contains("has-video");
}

function setMobileVideoView(view) {
  const grid = $(".video-grid");
  grid.dataset.mobileView = view;
  $$(".mobile-view-button").forEach((button) => {
    button.classList.toggle("active", button.dataset.mobileView === view);
  });
  if (view === "trainer" && cameraStream && !sessionActive) stopCamera();
}

function updateFormScore(result) {
  lastFormResult = result;
  if (result.score === null) {
    $("#scoreValue").textContent = "—";
    $("#scoreMessage").textContent = referenceId ? "Pose partially visible" : "Upload a trainer video";
    $("#scoreSubmessage").textContent = referenceId
      ? "Keep your full body in the camera frame"
      : "Pose is detected; comparison needs a reference";
    return;
  }

  const score = Math.max(0, Math.min(100, result.score));
  $("#scoreValue").textContent = score;
  $("#scoreMessage").textContent = result.is_incorrect ? "Form needs a small adjustment" : "Matching the trainer";
  $("#scoreSubmessage").textContent = "Compared with the trainer’s current pose";
  $("#scoreRing").style.background = `conic-gradient(var(--lime) 0deg ${score * 3.6}deg, #343a35 ${score * 3.6}deg 360deg)`;

  const knees = [result.joints.left_knee, result.joints.right_knee].filter(Boolean);
  const upper = [result.joints.left_shoulder, result.joints.right_shoulder].filter(Boolean);
  const depth = [result.joints.left_hip, result.joints.right_hip].filter(Boolean);
  const kneeOk = knees.length > 0 && knees.every((joint) => joint.correct === true);
  const backOk = upper.length > 0 && upper.every((joint) => joint.correct === true);
  const depthOk = depth.length > 0 && depth.every((joint) => joint.correct === true);
  setCheck("#kneeCheck", kneeOk, knees.some((joint) => joint.correct === false));
  setCheck("#backCheck", backOk, upper.some((joint) => joint.correct === false));
  setCheck("#depthCheck", depthOk, depth.some((joint) => joint.correct === false));
}

function setCheck(selector, isGood, isWrong) {
  const value = $(selector);
  const icon = value.parentElement.querySelector(".check-icon");
  value.classList.toggle("good", isGood);
  value.classList.toggle("warn", isWrong);
  icon.classList.toggle("good", isGood);
  icon.classList.toggle("warn", isWrong);
  icon.classList.toggle("neutral", !isGood && !isWrong);
  icon.textContent = isGood ? "✓" : isWrong ? "!" : "–";
  value.textContent = isGood ? "On target" : isWrong ? "Adjust" : "Checking";
}

function drawPose(result) {
  const bounds = traineeScene.getBoundingClientRect();
  const width = Math.max(1, Math.round(bounds.width));
  const height = Math.max(1, Math.round(bounds.height));
  if (poseCanvas.width !== width || poseCanvas.height !== height) {
    poseCanvas.width = width;
    poseCanvas.height = height;
  }
  poseContext.clearRect(0, 0, width, height);

  const videoWidth = cameraVideo.videoWidth;
  const videoHeight = cameraVideo.videoHeight;
  if (!videoWidth || !videoHeight || !result.pose.length) return;
  const scale = Math.max(width / videoWidth, height / videoHeight);
  const renderedWidth = videoWidth * scale;
  const renderedHeight = videoHeight * scale;
  const offsetX = (width - renderedWidth) / 2;
  const offsetY = (height - renderedHeight) / 2;
  const coordinates = result.pose.map((point) => ({
    x: offsetX + point.x * renderedWidth,
    y: offsetY + point.y * renderedHeight,
    visible: point.visibility >= 0.35,
  }));
  const lineByPair = new Map(result.segments.map((segment) => [
    `${Math.min(segment.from, segment.to)}:${Math.max(segment.from, segment.to)}`,
    segment.correct,
  ]));

  poseContext.lineWidth = 2.5;
  poseContext.lineCap = "round";
  poseContext.lineJoin = "round";
  for (const [from, to] of result.segments.map((segment) => [segment.from, segment.to])) {
    const start = coordinates[from];
    const end = coordinates[to];
    if (!start?.visible || !end?.visible) continue;
    const correct = lineByPair.get(`${Math.min(from, to)}:${Math.max(from, to)}`);
    poseContext.strokeStyle = correct === false ? "#ff7774" : correct === true ? "#c8f169" : "#c8f169a8";
    poseContext.beginPath();
    poseContext.moveTo(start.x, start.y);
    poseContext.lineTo(end.x, end.y);
    poseContext.stroke();
  }
  for (const point of coordinates) {
    if (!point.visible) continue;
    poseContext.fillStyle = "#f3f5ef";
    poseContext.beginPath();
    poseContext.arc(point.x, point.y, 2.8, 0, Math.PI * 2);
    poseContext.fill();
  }
}

function receivePoseFrame(isIncorrect, result = null, isDemo = false) {
  if (isIncorrect && document.body.classList.contains("warning-state")) return;
  if (!isIncorrect) {
    incorrectFrameCount = 0;
    incorrectStartedAt = 0;
    if (document.body.classList.contains("warning-state")) {
      document.body.classList.remove("warning-state");
    }
    return;
  }
  if (incorrectFrameCount === 0) incorrectStartedAt = performance.now();
  incorrectFrameCount += 1;
  const sustainedMs = performance.now() - incorrectStartedAt;
  if (incorrectFrameCount >= 15 && sustainedMs >= 2000) {
    window.clearInterval(demoFrameTimer);
    demoFrameTimer = undefined;
    document.body.classList.add("warning-state");
    if (isDemo) {
      $("#scoreValue").textContent = "72";
      $("#scoreMessage").textContent = "Knees drifting inward";
      $("#scoreSubmessage").textContent = "Demo correction · not live analysis";
      $("#kneeCheck").textContent = "Adjust form";
      $("#kneeCheck").classList.add("warn");
    } else if (result) {
      const joints = result.incorrect_joints || [];
      const jointName = joints[0] ? joints[0].replace("_", " ") : "body position";
      const suggestion = jointName.includes("knee")
        ? "Keep the knee tracking over your toes"
        : jointName.includes("elbow")
          ? "Match the trainer’s arm angle"
          : "Adjust your position to match the trainer";
      $("#scoreMessage").textContent = `Adjust your ${jointName}`;
      $("#scoreSubmessage").textContent = "The difference stayed outside the target range";
      $("#coachCue").innerHTML = `<span class="cue-icon">↗</span><span><b>${suggestion}</b><small>Compare with the trainer reference</small></span>`;
    }
    $("#coachCue").classList.add("visible");
    showToast(isDemo
      ? "Demo form cue: gently push your knees outward to track over your toes."
      : "Form difference detected for 15+ frames over 2 seconds.", "warning");
    if (!isDemo && $("#voiceToggle").classList.contains("active") && "speechSynthesis" in window) {
      window.speechSynthesis.cancel();
      window.speechSynthesis.speak(new SpeechSynthesisUtterance($("#coachCue b").textContent));
    }
  }
}

async function analyzeCameraFrame() {
  if (!sessionActive || analysisBusy || cameraVideo.readyState < HTMLMediaElement.HAVE_CURRENT_DATA) return;
  analysisBusy = true;
  try {
    const frameCanvas = document.createElement("canvas");
    frameCanvas.width = cameraVideo.videoWidth;
    frameCanvas.height = cameraVideo.videoHeight;
    frameCanvas.getContext("2d").drawImage(cameraVideo, 0, 0);
    const blob = await new Promise((resolve) => frameCanvas.toBlob(resolve, "image/jpeg", 0.72));
    if (!blob) throw new Error("Could not capture a camera frame.");
    const data = new FormData();
    data.append("frame", blob, "camera.jpg");
    data.append("reference_id", referenceId || "");
    data.append("reference_time", String(trainerSceneHasVideo() ? trainerVideo.currentTime : 0));
    const response = await fetch("/api/analyze", { method: "POST", body: data });
    const result = await response.json();
    if (!response.ok) throw new Error(result.detail || "Pose analysis failed.");

    if (!result.detected) {
      poseContext.clearRect(0, 0, poseCanvas.width, poseCanvas.height);
      $("#cameraStatus").textContent = "BODY NOT VISIBLE";
      receivePoseFrame(false);
    } else {
      drawPose(result);
      updateFormScore(result);
      receivePoseFrame(result.is_incorrect, result);
      $("#cameraStatus").textContent = referenceId ? "FORM MATCHING" : "POSE DETECTED";
      $("#cameraStatus").classList.remove("error");
    }
  } catch (error) {
    $("#cameraStatus").textContent = "BACKEND OFFLINE";
    $("#cameraStatus").classList.add("error");
    if (!analysisErrorShown) {
      showToast(`Pose backend unavailable: ${error.message}`, "error");
      analysisErrorShown = true;
    }
  } finally {
    analysisBusy = false;
  }
}

async function uploadTrainerVideo(file) {
  if (!file) return;
  if (file.size > 100 * 1024 * 1024) {
    showToast("Trainer video must be 100 MB or smaller.", "error");
    return;
  }
  if (trainerObjectUrl) URL.revokeObjectURL(trainerObjectUrl);
  trainerObjectUrl = URL.createObjectURL(file);
  trainerVideo.src = trainerObjectUrl;
  trainerVideo.load();
  $("#trainerScene").classList.add("has-video");
  $("#trainerCaption").textContent = file.name;
  const uploadButton = $("#uploadTrainerButton");
  uploadButton.disabled = true;
  uploadButton.innerHTML = '<span>Processing…</span>';
  showToast("Extracting trainer poses. Keep this page open while the clip is processed.");
  try {
    const data = new FormData();
    data.append("video", file);
    const response = await fetch("/api/reference", { method: "POST", body: data });
    const result = await response.json();
    if (!response.ok) throw new Error(result.detail || "Could not process the trainer video.");
    referenceId = result.reference_id;
    traineeScene.classList.add("comparison-active");
    $("#trainerCaption").textContent = `Reference ready · ${result.samples} samples`;
    uploadButton.innerHTML = '<span>✓ Trainer loaded</span>';
    $("#scoreMessage").textContent = "Trainer reference ready";
    $("#scoreSubmessage").textContent = "Start a session to compare poses";
    trainerVideo.currentTime = 0;
    trainerVideo.volume = Number($("#volumeSlider").value) / 100;
    trainerVideo.muted = isMuted;
    trainerVideo.play().catch(() => {});
    showToast(`Trainer video ready. ${result.samples} reference poses extracted.`);
  } catch (error) {
    referenceId = null;
    uploadButton.innerHTML = "＋ <span>Upload video</span>";
    showToast(`Trainer video processing failed: ${error.message}`, "error");
  } finally {
    uploadButton.disabled = false;
  }
}

function previewCorrection() {
  if (demoFrameTimer) {
    showToast("Correction preview is already running.");
    return;
  }
  document.body.classList.remove("warning-state");
  $("#scoreValue").textContent = "—";
  $("#scoreMessage").textContent = "Checking your form…";
  $("#scoreSubmessage").textContent = "Demo: waiting for 15 frames + 2 seconds";
  $("#kneeCheck").textContent = "Checking";
  $("#kneeCheck").classList.remove("warn", "good");
  incorrectFrameCount = 0;
  incorrectStartedAt = 0;
  showToast("Demo only: simulating a form issue to show the delayed correction.");
  demoFrameTimer = window.setInterval(() => receivePoseFrame(true, null, true), 100);
}

$("#cameraButton").addEventListener("click", enableCamera);
$("#uploadTrainerButton").addEventListener("click", () => $("#trainerUpload").click());
$("#trainerUpload").addEventListener("change", (event) => {
  uploadTrainerVideo(event.target.files[0]);
  event.target.value = "";
});
startButton.addEventListener("click", startSession);
$("#stopButton").addEventListener("click", () => {
  stopSession();
  showToast("Workout session stopped");
});
$("#playButton").addEventListener("click", playTrainer);
$("#previousButton").addEventListener("click", () => updateExercise(currentExercise - 1));
$("#nextButton").addEventListener("click", () => updateExercise(currentExercise + 1));
$("#replayButton").addEventListener("click", replayLastExercise);
$("#replayAction").addEventListener("click", replayLastExercise);
trainerVideo.addEventListener("timeupdate", () => {
  if (!trainerSceneHasVideo()) return;
  const duration = Number.isFinite(trainerVideo.duration) ? trainerVideo.duration : 0;
  const current = trainerVideo.currentTime;
  const format = (seconds) => `${String(Math.floor(seconds / 60)).padStart(2, "0")}:${String(Math.floor(seconds % 60)).padStart(2, "0")}`;
  $("#trainerTime").textContent = format(current);
  $("#scrubProgress").style.width = duration ? `${(current / duration) * 100}%` : "0%";
});
trainerVideo.addEventListener("play", () => {
  trainerPlaying = true;
  $("#playButton").textContent = "Ⅱ";
});
trainerVideo.addEventListener("pause", () => {
  trainerPlaying = false;
  $("#playButton").textContent = "▶";
});
$("#scrubProgress").parentElement.addEventListener("click", (event) => {
  if (!trainerSceneHasVideo() || !Number.isFinite(trainerVideo.duration)) return;
  const bounds = event.currentTarget.getBoundingClientRect();
  trainerVideo.currentTime = Math.max(0, Math.min(1, (event.clientX - bounds.left) / bounds.width)) * trainerVideo.duration;
});

$("#flipView").addEventListener("click", () => {
  if (window.matchMedia("(max-width: 760px)").matches) {
    flipModePanel.hidden = false;
    setMobileVideoView("camera");
    enableCamera();
    flipModePanel.scrollIntoView({ behavior: "smooth", block: "nearest" });
    return;
  }
  const opening = flipModePanel.hidden;
  flipModePanel.hidden = !opening;
  $("#trainerScene").classList.toggle("flipped", opening);
  $("#mirrorAction").classList.toggle("active", opening);
  $("#flipView").setAttribute("aria-label", opening ? "Close mirror practice controls" : "Switch to mirror view");
  if (opening) flipModePanel.scrollIntoView({ behavior: "smooth", block: "nearest" });
});
$("#closeFlipMode").addEventListener("click", () => {
  flipModePanel.hidden = true;
  $("#trainerScene").classList.remove("flipped");
});
$("#mirrorAction").addEventListener("click", () => {
  $("#trainerScene").classList.toggle("flipped");
  $("#mirrorAction").classList.toggle("active");
  showToast($("#trainerScene").classList.contains("flipped") ? "Trainer view mirrored" : "Trainer view restored");
});
$("#mirrorButton").addEventListener("click", () => {
  traineeScene.classList.toggle("camera-mirrored");
  showToast(traineeScene.classList.contains("camera-mirrored") ? "Camera mirror turned off" : "Camera mirror turned on");
});
$("#correctionsAction").addEventListener("click", () => {
  document.body.classList.toggle("corrections-visible");
  $("#correctionsAction").classList.toggle("active");
  showToast(document.body.classList.contains("corrections-visible") ? "Trainer correction marks are shown" : "Trainer correction marks hidden");
});
$("#practiceAction").addEventListener("click", async () => {
  flipModePanel.hidden = true;
  setMobileVideoView("camera");
  const ready = await enableCamera();
  if (ready) {
    if (!sessionActive) await startSession();
    $("#cameraVideo").scrollIntoView({ behavior: "smooth", block: "center" });
  }
});
$$(".mobile-view-button").forEach((button) => button.addEventListener("click", () => {
  setMobileVideoView(button.dataset.mobileView);
  if (button.dataset.mobileView === "camera") enableCamera();
}));

$$(".speed-options button").forEach((button) => button.addEventListener("click", () => {
  $$(".speed-options button").forEach((item) => item.classList.remove("selected"));
  button.classList.add("selected");
  if (trainerSceneHasVideo()) trainerVideo.playbackRate = Number(button.dataset.speed);
  showToast(`Trainer playback speed set to ${button.dataset.speed}×`);
}));

$("#muteButton").addEventListener("click", () => {
  isMuted = !isMuted;
  $("#muteButton").textContent = isMuted ? "◌" : "◖";
  $("#muteButton").setAttribute("aria-label", isMuted ? "Unmute trainer audio" : "Mute trainer audio");
  $("#volumeSlider").disabled = isMuted;
  trainerVideo.muted = isMuted;
  showToast(isMuted ? "Trainer audio muted" : "Trainer audio on");
});
$("#volumeSlider").addEventListener("input", (event) => {
  trainerVideo.volume = Number(event.target.value) / 100;
  if (Number(event.target.value) === 0) {
    isMuted = true;
    trainerVideo.muted = true;
    $("#muteButton").textContent = "◌";
  } else if (isMuted) {
    isMuted = false;
    trainerVideo.muted = false;
    $("#muteButton").textContent = "◖";
  }
  $("#volumeSlider").disabled = false;
});

$("#voiceToggle").addEventListener("click", (event) => {
  const button = event.currentTarget;
  button.classList.toggle("active");
  const enabled = button.classList.contains("active");
  button.querySelector("small").textContent = enabled ? "Audio cues on" : "Audio cues off";
  showToast(enabled ? "Voice coach enabled" : "Voice coach muted");
});
$("#textToggle").addEventListener("click", (event) => {
  event.currentTarget.classList.toggle("active");
  $("#cueBanner").classList.toggle("hidden", !event.currentTarget.classList.contains("active"));
});
$("#closeCue").addEventListener("click", () => $("#cueBanner").classList.add("hidden"));
$("#demoCorrection").addEventListener("click", previewCorrection);
$("#speakTip").addEventListener("click", () => {
  if (!("speechSynthesis" in window)) {
    showToast("Spoken tips are not supported in this browser.", "error");
    return;
  }
  window.speechSynthesis.cancel();
  const utterance = new SpeechSynthesisUtterance("As you lower, push your knees gently outward. Keep them in line with your toes.");
  utterance.rate = 0.92;
  window.speechSynthesis.speak(utterance);
  showToast("Playing coach Jordan’s tip");
});

$("#selectExercise").addEventListener("click", () => exerciseDialog.showModal());
$("#closeExerciseDialog").addEventListener("click", () => exerciseDialog.close());
$$(".exercise-options button").forEach((button) => button.addEventListener("click", () => {
  const selected = {
    title: button.dataset.exercise,
    difficulty: button.dataset.difficulty,
    sets: button.dataset.sets,
    cue: "Set your stance, brace your core, and move with control.",
  };
  exercises.splice(0, exercises.length, selected, ...exercises.filter((item) => item.title !== selected.title));
  updateExercise(0);
}));
exerciseDialog.addEventListener("click", (event) => {
  if (event.target === exerciseDialog) exerciseDialog.close();
});

function setProgressPeriod(period) {
  const isDay = period === "day";
  $("#periodDay").classList.toggle("selected", isDay);
  $("#periodWeek").classList.toggle("selected", !isDay);
  $("#progressHeading").textContent = isDay ? "Today" : "This week";
  $("#progressTotal").innerHTML = isDay ? "28 <small>active min</small>" : "4 <small>workouts</small>";
  $("#progressChange").innerHTML = isDay ? "Goal: 45 min" : "+1 <i>vs last week</i>";
  const labels = isDay ? ["6a", "9a", "12p", "3p", "6p", "9p", "Now"] : ["M", "T", "W", "T", "F", "S", "S"];
  const heights = isDay ? [0, 0, 20, 38, 86, 0, 56] : [42, 70, 28, 88, 0, 56, 0];
  $$(".week-chart .chart-column").forEach((column, index) => {
    const bar = column.querySelector(".chart-bar");
    bar.classList.toggle("rest", heights[index] === 0);
    bar.classList.toggle("today-bar", isDay ? index === 6 : index === 5);
    bar.style.setProperty("--bar", `${heights[index]}%`);
    const oldLabel = bar.querySelector("i");
    if (oldLabel) oldLabel.remove();
    if ((isDay && index === 6) || (!isDay && index === 5)) bar.innerHTML = "<i>28m</i>";
    column.querySelector("small").textContent = labels[index];
  });
  $(".progress-foot span:last-child").textContent = isDay ? "Daily goal: 45 minutes" : "Goal: 5 days / week";
}

$("#periodDay").addEventListener("click", () => setProgressPeriod("day"));
$("#periodWeek").addEventListener("click", () => setProgressPeriod("week"));

window.addEventListener("pagehide", () => {
  window.clearInterval(demoFrameTimer);
  if (cameraStream) cameraStream.getTracks().forEach((track) => track.stop());
});
