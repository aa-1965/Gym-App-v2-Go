package main

import (
	"image"
	"testing"
)

func TestExpandMoveNetLandmarks(t *testing.T) {
	points := make([]posePoint, 17)
	for i := range points {
		points[i] = posePoint{X: float64(i), Y: float64(i + 1), Visibility: 1}
	}

	expanded := expandMoveNetLandmarks(points)
	if len(expanded) != 33 {
		t.Fatalf("got %d landmarks; want 33", len(expanded))
	}
	if expanded[11] != points[5] || expanded[13] != points[7] ||
		expanded[15] != points[9] || expanded[23] != points[11] ||
		expanded[27] != points[15] {
		t.Fatalf("body landmarks were mapped incorrectly: %+v", expanded)
	}
	if expanded[17] != points[9] || expanded[31] != points[15] {
		t.Fatal("unsupported finger and foot landmarks should map to the nearest MoveNet point")
	}
}

func TestComparePosesMatchingAndIncorrectElbow(t *testing.T) {
	reference := comparisonTestPose()
	matching := comparePoses(reference, reference, 640, 480, 1280, 960)
	if matching.Score == nil || *matching.Score != 100 {
		t.Fatalf("matching pose score = %v; want 100", matching.Score)
	}
	if matching.IsIncorrect {
		t.Fatal("identical poses should not be incorrect")
	}
	if len(matching.Segments) != len(poseConnections) {
		t.Fatalf("got %d segments; want %d", len(matching.Segments), len(poseConnections))
	}

	incorrect := comparisonTestPose()
	incorrect[15].Y = 0.1
	result := comparePoses(reference, incorrect, 640, 480, 640, 480)
	if !result.IsIncorrect {
		t.Fatal("a sufficiently different elbow angle should be incorrect")
	}
	if len(result.IncorrectJoints) != 1 || result.IncorrectJoints[0] != "left_elbow" {
		t.Fatalf("incorrect joints = %v; want [left_elbow]", result.IncorrectJoints)
	}
	if result.Score == nil || *result.Score >= 100 {
		t.Fatalf("incorrect pose score = %v; want less than 100", result.Score)
	}
}

func TestComparePosesUnobservableJointIsNeutral(t *testing.T) {
	reference := comparisonTestPose()
	trainee := comparisonTestPose()
	reference[11].Visibility = 0.1
	result := comparePoses(reference, trainee, 640, 480, 640, 480)
	if joint := result.Joints["left_elbow"]; joint.Correct != nil || joint.ErrorDegrees != nil {
		t.Fatalf("unobservable elbow should be ungraded, got %+v", joint)
	}
	if result.IsIncorrect {
		t.Fatal("an unobservable joint should not be reported as incorrect")
	}
}

func TestImageInputLayoutSupportsMoveNetRGBA(t *testing.T) {
	layout, width, height, channels, err := imageInputLayout([]int64{-1, 192, 192, 4})
	if err != nil {
		t.Fatal(err)
	}
	if layout != layoutNHWC || width != 192 || height != 192 || channels != 4 {
		t.Fatalf("got layout=%v size=%dx%d channels=%d", layout, width, height, channels)
	}
}

func TestPrepareInputHandlesExtremeAspectRatio(t *testing.T) {
	engine := &poseEngine{
		inputLayout:   layoutNHWC,
		inputChannels: 4,
		inputWidth:    192,
		inputHeight:   192,
	}
	values, transform, err := engine.prepareInput(image.NewRGBA(image.Rect(0, 0, 1, 1000)))
	if err != nil {
		t.Fatal(err)
	}
	if transform.resizedWidth < 1 || transform.resizedHeight < 1 {
		t.Fatalf("invalid resized dimensions: %dx%d", transform.resizedWidth, transform.resizedHeight)
	}
	if want := 192 * 192 * 4; len(values) != want {
		t.Fatalf("input size = %d; want %d", len(values), want)
	}
}

func TestPoseDetectedRequiresVisibleFullBodyLandmarks(t *testing.T) {
	movenetPoints := make([]posePoint, 17)
	for _, index := range []int{5, 6, 11, 12} {
		movenetPoints[index].Visibility = 0.9
	}
	if poseDetected(expandMoveNetLandmarks(movenetPoints)) {
		t.Fatal("visible shoulders and hips alone should not count as a full-body pose")
	}

	for _, index := range []int{13, 14, 15, 16} {
		movenetPoints[index].Visibility = 0.9
	}
	if !poseDetected(expandMoveNetLandmarks(movenetPoints)) {
		t.Fatal("visible torso, knees, and ankles should count as a full-body pose")
	}
}

func TestReferenceStoreKeepsFiveMostRecent(t *testing.T) {
	store := newReferenceStore()
	for index := range 6 {
		id := string(rune('a' + index))
		store.add(&poseReference{ID: id})
	}
	if store.count() != 5 {
		t.Fatalf("reference count = %d; want 5", store.count())
	}
	if _, ok := store.get("a"); ok {
		t.Fatal("oldest reference should have been evicted")
	}
	if _, ok := store.get("f"); !ok {
		t.Fatal("most recent reference should be retained")
	}
}

func comparisonTestPose() []posePoint {
	points := make([]posePoint, 33)
	for i := range points {
		points[i] = posePoint{X: 0.5, Y: 0.5, Visibility: 0.9}
	}
	points[11] = posePoint{X: 0.4, Y: 0.25, Visibility: 0.9}
	points[12] = posePoint{X: 0.6, Y: 0.25, Visibility: 0.9}
	points[13] = posePoint{X: 0.35, Y: 0.4, Visibility: 0.9}
	points[14] = posePoint{X: 0.65, Y: 0.4, Visibility: 0.9}
	points[15] = posePoint{X: 0.35, Y: 0.55, Visibility: 0.9}
	points[16] = posePoint{X: 0.65, Y: 0.55, Visibility: 0.9}
	points[23] = posePoint{X: 0.45, Y: 0.55, Visibility: 0.9}
	points[24] = posePoint{X: 0.55, Y: 0.55, Visibility: 0.9}
	points[25] = posePoint{X: 0.45, Y: 0.72, Visibility: 0.9}
	points[26] = posePoint{X: 0.55, Y: 0.72, Visibility: 0.9}
	points[27] = posePoint{X: 0.45, Y: 0.9, Visibility: 0.9}
	points[28] = posePoint{X: 0.55, Y: 0.9, Visibility: 0.9}
	return points
}
