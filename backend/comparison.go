package main

import (
	"math"
)

const angleToleranceDegrees = 25.0

var poseConnections = [][2]int{
	{0, 1}, {1, 2}, {2, 3}, {3, 7}, {0, 4}, {4, 5}, {5, 6}, {6, 8},
	{9, 10}, {11, 12}, {11, 13}, {13, 15}, {15, 17}, {15, 19}, {15, 21},
	{17, 19}, {12, 14}, {14, 16}, {16, 18}, {16, 20}, {16, 22}, {18, 20},
	{11, 23}, {12, 24}, {23, 24}, {23, 25}, {25, 27}, {27, 29}, {29, 31},
	{27, 31}, {24, 26}, {26, 28}, {28, 30}, {30, 32}, {28, 32},
}

var jointAngles = map[string][3]int{
	"left_elbow":     {11, 13, 15},
	"right_elbow":    {12, 14, 16},
	"left_knee":      {23, 25, 27},
	"right_knee":     {24, 26, 28},
	"left_hip":       {11, 23, 25},
	"right_hip":      {12, 24, 26},
	"left_shoulder":  {13, 11, 23},
	"right_shoulder": {14, 12, 24},
}

var jointAngleOrder = []string{
	"left_elbow", "right_elbow",
	"left_knee", "right_knee",
	"left_hip", "right_hip",
	"left_shoulder", "right_shoulder",
}

var segmentAngle = map[[2]int]string{
	{11, 13}: "left_elbow", {13, 15}: "left_elbow", {15, 17}: "left_elbow",
	{15, 19}: "left_elbow", {15, 21}: "left_elbow", {17, 19}: "left_elbow",
	{12, 14}: "right_elbow", {14, 16}: "right_elbow", {16, 18}: "right_elbow",
	{16, 20}: "right_elbow", {16, 22}: "right_elbow", {18, 20}: "right_elbow",
	{23, 25}: "left_knee", {25, 27}: "left_knee", {27, 29}: "left_knee",
	{27, 31}: "left_knee", {29, 31}: "left_knee",
	{24, 26}: "right_knee", {26, 28}: "right_knee", {28, 30}: "right_knee",
	{28, 32}: "right_knee", {30, 32}: "right_knee",
	{11, 23}: "left_hip", {12, 24}: "right_hip",
}

type jointComparison struct {
	Correct      *bool    `json:"correct"`
	ErrorDegrees *float64 `json:"error_degrees"`
}

type segmentComparison struct {
	From         int      `json:"from"`
	To           int      `json:"to"`
	Correct      *bool    `json:"correct"`
	ErrorDegrees *float64 `json:"error_degrees"`
}

type comparisonResult struct {
	Score           *int                       `json:"score"`
	Joints          map[string]jointComparison `json:"joints"`
	Segments        []segmentComparison        `json:"segments"`
	IncorrectJoints []string                   `json:"incorrect_joints"`
	IsIncorrect     bool                       `json:"is_incorrect"`
}

func comparePoses(reference, trainee []posePoint, referenceWidth, referenceHeight, traineeWidth, traineeHeight int) comparisonResult {
	result := comparisonResult{
		Joints:          make(map[string]jointComparison, len(jointAngles)),
		Segments:        make([]segmentComparison, 0, len(poseConnections)),
		IncorrectJoints: []string{},
	}
	if len(reference) < 33 || len(trainee) < 33 {
		return result
	}

	var errors []float64
	for _, name := range jointAngleOrder {
		triple := jointAngles[name]
		referenceAngle := jointAngle(reference, triple, referenceWidth, referenceHeight)
		traineeAngle := jointAngle(trainee, triple, traineeWidth, traineeHeight)
		if referenceAngle == nil || traineeAngle == nil {
			result.Joints[name] = jointComparison{}
			continue
		}
		errorDegrees := math.Abs(*referenceAngle - *traineeAngle)
		errorValue := math.Round(errorDegrees*10) / 10
		correct := errorDegrees <= angleToleranceDegrees
		result.Joints[name] = jointComparison{Correct: &correct, ErrorDegrees: &errorValue}
		errors = append(errors, errorDegrees)
		if !correct {
			result.IncorrectJoints = append(result.IncorrectJoints, name)
		}
	}

	for _, connection := range poseConnections {
		name, hasAngle := segmentAngle[connection]
		if !hasAngle {
			name, hasAngle = segmentAngle[[2]int{connection[1], connection[0]}]
		}
		joint, hasJoint := result.Joints[name]
		if !hasAngle || !hasJoint {
			result.Segments = append(result.Segments, segmentComparison{From: connection[0], To: connection[1]})
			continue
		}
		result.Segments = append(result.Segments, segmentComparison{
			From: connection[0], To: connection[1],
			Correct: joint.Correct, ErrorDegrees: joint.ErrorDegrees,
		})
	}

	if len(errors) > 0 {
		score := max(0, int(math.Round(100-(sum(errors)/float64(len(errors)))*1.4)))
		result.Score = &score
	}
	result.IsIncorrect = len(result.IncorrectJoints) > 0
	return result
}

func jointAngle(points []posePoint, triple [3]int, width, height int) *float64 {
	if width <= 0 || height <= 0 {
		return nil
	}
	a, b, c := points[triple[0]], points[triple[1]], points[triple[2]]
	if min(a.Visibility, b.Visibility, c.Visibility) < minVisibility {
		return nil
	}
	ax, ay := a.X*float64(width), a.Y*float64(height)
	bx, by := b.X*float64(width), b.Y*float64(height)
	cx, cy := c.X*float64(width), c.Y*float64(height)
	firstX, firstY := ax-bx, ay-by
	secondX, secondY := cx-bx, cy-by
	denominator := math.Hypot(firstX, firstY) * math.Hypot(secondX, secondY)
	if denominator < 1e-8 {
		return nil
	}
	cosine := clamp((firstX*secondX+firstY*secondY)/denominator, -1, 1)
	angle := math.Acos(cosine) * 180 / math.Pi
	return &angle
}

func sum(values []float64) float64 {
	total := 0.0
	for _, value := range values {
		total += value
	}
	return total
}
