package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"math"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
)

const (
	maxVideoBytes       = 100 << 20
	maxFrameBytes       = 5 << 20
	maxVideoDuration    = 300.0
	referenceSampleRate = 5.0
	maxDecodedPixels    = 12_000_000
)

var allowedVideoExtensions = map[string]bool{
	".mp4": true, ".mov": true, ".m4v": true, ".webm": true, ".avi": true,
}

type referenceSample struct {
	Time      float64
	Landmarks []posePoint
	Width     int
	Height    int
}

type poseReference struct {
	ID       string
	Filename string
	Duration float64
	Samples  []referenceSample
}

type referenceStore struct {
	mu    sync.RWMutex
	byID  map[string]*poseReference
	order []string
}

type apiServer struct {
	engine     *poseEngine
	webRoot    string
	references *referenceStore
}

type analysisResponse struct {
	Detected        bool                       `json:"detected"`
	Message         string                     `json:"message"`
	Pose            []posePoint                `json:"pose"`
	Segments        []segmentComparison        `json:"segments"`
	Score           *int                       `json:"score"`
	IsIncorrect     bool                       `json:"is_incorrect"`
	IncorrectJoints []string                   `json:"incorrect_joints"`
	Joints          map[string]jointComparison `json:"joints"`
	ReferenceTime   *float64                   `json:"reference_time"`
}

func newReferenceStore() *referenceStore {
	return &referenceStore{byID: make(map[string]*poseReference)}
}

func (store *referenceStore) add(reference *poseReference) {
	store.mu.Lock()
	defer store.mu.Unlock()
	store.byID[reference.ID] = reference
	store.order = append(store.order, reference.ID)
	for len(store.order) > 5 {
		oldest := store.order[0]
		store.order = store.order[1:]
		delete(store.byID, oldest)
	}
}

func (store *referenceStore) get(id string) (*poseReference, bool) {
	store.mu.RLock()
	defer store.mu.RUnlock()
	reference, ok := store.byID[id]
	return reference, ok
}

func (store *referenceStore) count() int {
	store.mu.RLock()
	defer store.mu.RUnlock()
	return len(store.byID)
}

func (server *apiServer) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /", server.serveIndex)
	mux.HandleFunc("GET /index.html", server.serveIndex)
	mux.HandleFunc("GET /styles.css", server.serveAsset("styles.css", "text/css; charset=utf-8"))
	mux.HandleFunc("GET /app.js", server.serveAsset("app.js", "application/javascript; charset=utf-8"))
	mux.HandleFunc("GET /api/health", server.serveHealth)
	mux.HandleFunc("POST /api/reference", server.uploadReference)
	mux.HandleFunc("POST /api/analyze", server.analyzeFrame)
	return mux
}

func (server *apiServer) serveIndex(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" && r.URL.Path != "/index.html" {
		http.NotFound(w, r)
		return
	}
	http.ServeFile(w, r, filepath.Join(server.webRoot, "index.html"))
}

func (server *apiServer) serveAsset(name, contentType string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", contentType)
		http.ServeFile(w, r, filepath.Join(server.webRoot, name))
	}
}

func (server *apiServer) serveHealth(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":                   true,
		"pose_model":           "MoveNet Lightning (ONNX)",
		"references_in_memory": server.references.count(),
	})
}

func (server *apiServer) uploadReference(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, maxVideoBytes+(1<<20))
	if err := r.ParseMultipartForm(8 << 20); err != nil {
		var maxBytesError *http.MaxBytesError
		if errors.As(err, &maxBytesError) {
			writeError(w, http.StatusRequestEntityTooLarge, "Trainer video must be 100 MB or smaller.")
			return
		}
		writeError(w, http.StatusBadRequest, "Upload a trainer video using multipart form data.")
		return
	}
	if r.MultipartForm != nil {
		defer r.MultipartForm.RemoveAll()
	}

	file, header, err := r.FormFile("video")
	if err != nil {
		writeError(w, http.StatusBadRequest, "Choose a trainer video to upload.")
		return
	}
	defer file.Close()

	extension := strings.ToLower(filepath.Ext(filepath.Base(header.Filename)))
	if !allowedVideoExtensions[extension] {
		writeError(w, http.StatusUnsupportedMediaType, "Upload an MP4, MOV, M4V, WebM, or AVI trainer video.")
		return
	}

	tempDir, err := os.MkdirTemp("", "formcoach-reference-*")
	if err != nil {
		writeError(w, http.StatusInternalServerError, "Could not prepare temporary video storage.")
		return
	}
	defer os.RemoveAll(tempDir)

	videoPath := filepath.Join(tempDir, "trainer"+extension)
	videoFile, err := os.Create(videoPath)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "Could not save the uploaded trainer video.")
		return
	}
	videoSize, copyErr := io.Copy(videoFile, io.LimitReader(file, maxVideoBytes+1))
	closeErr := videoFile.Close()
	if copyErr != nil || closeErr != nil {
		writeError(w, http.StatusInternalServerError, "Could not save the uploaded trainer video.")
		return
	}
	if videoSize > maxVideoBytes {
		writeError(w, http.StatusRequestEntityTooLarge, "Trainer video must be 100 MB or smaller.")
		return
	}
	if videoSize == 0 {
		writeError(w, http.StatusBadRequest, "The uploaded trainer video is empty.")
		return
	}

	duration, err := probeDuration(r.Context(), videoPath)
	if err != nil {
		writeError(w, http.StatusUnsupportedMediaType, "This video could not be decoded. Try MP4 or MOV.")
		return
	}
	if duration <= 0 || !isFinite(duration) {
		writeError(w, http.StatusUnsupportedMediaType, "The trainer video has no valid duration.")
		return
	}
	if duration > maxVideoDuration {
		writeError(w, http.StatusRequestEntityTooLarge, "Trainer videos must be five minutes or shorter.")
		return
	}

	frameDir := filepath.Join(tempDir, "frames")
	if err := os.Mkdir(frameDir, 0o700); err != nil {
		writeError(w, http.StatusInternalServerError, "Could not prepare trainer video frames.")
		return
	}
	if err := extractVideoFrames(r.Context(), videoPath, frameDir); err != nil {
		if r.Context().Err() != nil {
			return
		}
		writeError(w, http.StatusUnsupportedMediaType, "This video could not be decoded. Try MP4 or MOV.")
		return
	}
	entries, err := os.ReadDir(frameDir)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "Could not read the trainer video frames.")
		return
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })

	samples := make([]referenceSample, 0, len(entries))
	for index, entry := range entries {
		if r.Context().Err() != nil {
			return
		}
		if entry.IsDir() || filepath.Ext(entry.Name()) != ".jpg" {
			continue
		}
		frame, err := decodeImageFile(filepath.Join(frameDir, entry.Name()), maxDecodedPixels)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "Could not decode a sampled trainer video frame.")
			return
		}
		landmarks, err := server.engine.detect(frame)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "Pose inference failed while processing the trainer video.")
			return
		}
		if !poseDetected(landmarks) {
			continue
		}
		bounds := frame.Bounds()
		samples = append(samples, referenceSample{
			Time:      float64(index) / referenceSampleRate,
			Landmarks: landmarks,
			Width:     bounds.Dx(),
			Height:    bounds.Dy(),
		})
	}

	if len(samples) == 0 {
		writeError(w, http.StatusUnprocessableEntity, "No full-body pose was detected in the trainer video. Use a clear, well-lit clip with the trainer visible.")
		return
	}
	referenceID, err := newReferenceID()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "Could not create a trainer reference.")
		return
	}
	filename := filepath.Base(header.Filename)
	reference := &poseReference{
		ID:       referenceID,
		Filename: filename,
		Duration: duration,
		Samples:  samples,
	}
	server.references.add(reference)

	writeJSON(w, http.StatusOK, map[string]any{
		"reference_id":            referenceID,
		"filename":                filename,
		"duration":                math.Round(duration*100) / 100,
		"samples":                 len(samples),
		"sample_interval_seconds": 1 / referenceSampleRate,
	})
}

func (server *apiServer) analyzeFrame(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, maxFrameBytes+(1<<20))
	if err := r.ParseMultipartForm(2 << 20); err != nil {
		var maxBytesError *http.MaxBytesError
		if errors.As(err, &maxBytesError) {
			writeError(w, http.StatusRequestEntityTooLarge, "Camera frame is too large.")
			return
		}
		writeError(w, http.StatusBadRequest, "Send the camera frame using multipart form data.")
		return
	}
	if r.MultipartForm != nil {
		defer r.MultipartForm.RemoveAll()
	}

	referenceID := strings.TrimSpace(r.FormValue("reference_id"))
	var reference *poseReference
	if referenceID != "" {
		var ok bool
		reference, ok = server.references.get(referenceID)
		if !ok {
			writeError(w, http.StatusNotFound, "Trainer reference expired. Upload the video again.")
			return
		}
	}
	referenceTime := 0.0
	if rawTime := strings.TrimSpace(r.FormValue("reference_time")); rawTime != "" {
		parsed, err := strconv.ParseFloat(rawTime, 64)
		if err != nil || !isFinite(parsed) {
			writeError(w, http.StatusUnprocessableEntity, "Reference time must be a finite number.")
			return
		}
		referenceTime = math.Max(0, parsed)
	}

	file, _, err := r.FormFile("frame")
	if err != nil {
		writeError(w, http.StatusBadRequest, "Send a camera frame to analyze.")
		return
	}
	defer file.Close()
	frameData, err := io.ReadAll(io.LimitReader(file, maxFrameBytes+1))
	if err != nil {
		writeError(w, http.StatusBadRequest, "Could not read the camera frame.")
		return
	}
	if len(frameData) > maxFrameBytes {
		writeError(w, http.StatusRequestEntityTooLarge, "Camera frame is too large.")
		return
	}
	if len(frameData) == 0 {
		writeError(w, http.StatusBadRequest, "The camera frame is empty.")
		return
	}

	frame, err := decodeImage(frameData, maxDecodedPixels)
	if err != nil {
		writeError(w, http.StatusUnsupportedMediaType, "Camera frame must be a JPEG or PNG image.")
		return
	}
	bounds := frame.Bounds()
	width, height := bounds.Dx(), bounds.Dy()
	landmarks, err := server.engine.detect(frame)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "Pose inference failed.")
		return
	}
	if !poseDetected(landmarks) {
		writeJSON(w, http.StatusOK, analysisResponse{
			Detected:        false,
			Message:         "Keep your full body in view and try again.",
			Pose:            []posePoint{},
			Segments:        []segmentComparison{},
			IncorrectJoints: []string{},
			Joints:          map[string]jointComparison{},
		})
		return
	}

	comparison := comparisonResult{
		Joints:          map[string]jointComparison{},
		Segments:        ungradedSegments(),
		IncorrectJoints: []string{},
	}
	var responseReferenceTime *float64
	if reference != nil {
		referenceSample := nearestReference(reference, referenceTime)
		comparison = comparePoses(
			referenceSample.Landmarks,
			landmarks,
			referenceSample.Width,
			referenceSample.Height,
			width,
			height,
		)
		responseReferenceTime = &referenceSample.Time
	}
	message := "Pose detected. Upload a trainer video to compare your form."
	if reference != nil {
		message = "Pose compared with the trainer reference."
	}
	writeJSON(w, http.StatusOK, analysisResponse{
		Detected:        true,
		Message:         message,
		Pose:            landmarks,
		Segments:        comparison.Segments,
		Score:           comparison.Score,
		IsIncorrect:     comparison.IsIncorrect,
		IncorrectJoints: comparison.IncorrectJoints,
		Joints:          comparison.Joints,
		ReferenceTime:   responseReferenceTime,
	})
}

func probeDuration(ctx context.Context, videoPath string) (float64, error) {
	ffprobe, err := exec.LookPath("ffprobe")
	if err != nil {
		return 0, fmt.Errorf("ffprobe is required to inspect trainer videos: %w", err)
	}
	output, err := exec.CommandContext(ctx, ffprobe,
		"-v", "error",
		"-show_entries", "format=duration",
		"-of", "default=noprint_wrappers=1:nokey=1",
		videoPath,
	).Output()
	if err != nil {
		return 0, fmt.Errorf("probe trainer video: %w", err)
	}
	duration, err := strconv.ParseFloat(strings.TrimSpace(string(output)), 64)
	if err != nil || !isFinite(duration) {
		return 0, fmt.Errorf("invalid trainer video duration")
	}
	return duration, nil
}

func extractVideoFrames(ctx context.Context, videoPath, frameDir string) error {
	ffmpeg, err := exec.LookPath("ffmpeg")
	if err != nil {
		return fmt.Errorf("ffmpeg is required to process trainer videos: %w", err)
	}
	outputPattern := filepath.Join(frameDir, "%06d.jpg")
	command := exec.CommandContext(ctx, ffmpeg,
		"-hide_banner", "-loglevel", "error",
		"-i", videoPath,
		"-vf", "fps=5,scale=640:640:force_original_aspect_ratio=decrease",
		"-q:v", "3",
		"-start_number", "0",
		outputPattern,
	)
	if output, err := command.CombinedOutput(); err != nil {
		return fmt.Errorf("extract trainer frames: %w: %s", err, strings.TrimSpace(string(output)))
	}
	return nil
}

func decodeImageFile(path string, maxPixels int) (image.Image, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	config, _, err := image.DecodeConfig(file)
	if err != nil {
		return nil, err
	}
	if config.Width <= 0 || config.Height <= 0 || int64(config.Width)*int64(config.Height) > int64(maxPixels) {
		return nil, fmt.Errorf("image dimensions exceed limits")
	}
	if _, err := file.Seek(0, io.SeekStart); err != nil {
		return nil, err
	}
	decoded, _, err := image.Decode(file)
	return decoded, err
}

func decodeImage(data []byte, maxPixels int) (image.Image, error) {
	config, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	if config.Width <= 0 || config.Height <= 0 || int64(config.Width)*int64(config.Height) > int64(maxPixels) {
		return nil, fmt.Errorf("image dimensions exceed limits")
	}
	decoded, _, err := image.Decode(bytes.NewReader(data))
	return decoded, err
}

func poseDetected(points []posePoint) bool {
	if len(points) < 33 {
		return false
	}
	required := []int{11, 12, 23, 24}
	for _, index := range required {
		if points[index].Visibility < minVisibility {
			return false
		}
	}
	if max(points[25].Visibility, points[26].Visibility) < minVisibility ||
		max(points[27].Visibility, points[28].Visibility) < minVisibility {
		return false
	}

	visible := 0
	for _, index := range []int{0, 1, 4, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28} {
		if points[index].Visibility >= minVisibility {
			visible++
		}
	}
	return visible >= 8
}

func ungradedSegments() []segmentComparison {
	segments := make([]segmentComparison, 0, len(poseConnections))
	for _, connection := range poseConnections {
		segments = append(segments, segmentComparison{From: connection[0], To: connection[1]})
	}
	return segments
}

func nearestReference(reference *poseReference, timestamp float64) referenceSample {
	best := reference.Samples[0]
	bestDistance := math.Abs(best.Time - timestamp)
	for _, sample := range reference.Samples[1:] {
		distance := math.Abs(sample.Time - timestamp)
		if distance < bestDistance {
			best = sample
			bestDistance = distance
		}
	}
	return best
}

func newReferenceID() (string, error) {
	bytes := make([]byte, 16)
	if _, err := rand.Read(bytes); err != nil {
		return "", err
	}
	bytes[6] = (bytes[6] & 0x0f) | 0x40
	bytes[8] = (bytes[8] & 0x3f) | 0x80
	encoded := hex.EncodeToString(bytes)
	return encoded[:8] + "-" + encoded[8:12] + "-" + encoded[12:16] + "-" + encoded[16:20] + "-" + encoded[20:], nil
}

func isFinite(value float64) bool {
	return !math.IsNaN(value) && !math.IsInf(value, 0)
}

func writeError(w http.ResponseWriter, status int, detail string) {
	writeJSON(w, status, map[string]string{"detail": detail})
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}
