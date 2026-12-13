package main

import (
	"fmt"
	"image"
	"image/color"
	"image/draw"
	"math"
	"os"
	"path/filepath"
	"runtime"
	"sync"

	ort "github.com/yalue/onnxruntime_go"
)

const (
	minVisibility = 0.4
)

type posePoint struct {
	X          float64 `json:"x"`
	Y          float64 `json:"y"`
	Z          float64 `json:"z"`
	Visibility float64 `json:"visibility"`
}

type poseEngine struct {
	session       *ort.DynamicAdvancedSession
	inputShape    ort.Shape
	inputLayout   tensorLayout
	inputType     ort.TensorElementDataType
	inputChannels int
	inputWidth    int
	inputHeight   int
	runMu         sync.Mutex
}

type inputTransform struct {
	offsetX       float64
	offsetY       float64
	resizedWidth  int
	resizedHeight int
}

type tensorLayout int

const (
	layoutNHWC tensorLayout = iota
	layoutNCHW
)

func newPoseEngine(modelPath string) (*poseEngine, error) {
	if _, err := os.Stat(modelPath); err != nil {
		return nil, fmt.Errorf("pose model not found at %q: %w", modelPath, err)
	}

	if library := os.Getenv("ONNXRUNTIME_SHARED_LIBRARY_PATH"); library != "" {
		ort.SetSharedLibraryPath(library)
	} else {
		ort.SetSharedLibraryPath(runtimeLibraryName())
	}

	if err := ort.InitializeEnvironment(); err != nil {
		return nil, fmt.Errorf("initialize ONNX Runtime: %w", err)
	}
	if err := ort.DisableTelemetry(); err != nil {
		_ = ort.DestroyEnvironment()
		return nil, fmt.Errorf("disable ONNX Runtime telemetry: %w", err)
	}

	inputs, outputs, err := ort.GetInputOutputInfo(modelPath)
	if err != nil {
		_ = ort.DestroyEnvironment()
		return nil, fmt.Errorf("inspect pose model: %w", err)
	}
	if len(inputs) != 1 || len(outputs) != 1 {
		_ = ort.DestroyEnvironment()
		return nil, fmt.Errorf("unsupported pose model: expected one input and output, got %d and %d", len(inputs), len(outputs))
	}
	if inputs[0].OrtValueType != ort.ONNXTypeTensor || outputs[0].OrtValueType != ort.ONNXTypeTensor {
		_ = ort.DestroyEnvironment()
		return nil, fmt.Errorf("unsupported pose model: input and output must be tensors")
	}
	if inputs[0].DataType != ort.TensorElementDataTypeFloat &&
		inputs[0].DataType != ort.TensorElementDataTypeInt32 &&
		inputs[0].DataType != ort.TensorElementDataTypeUint8 {
		_ = ort.DestroyEnvironment()
		return nil, fmt.Errorf("unsupported pose model input type: %s", inputs[0].DataType)
	}
	if outputs[0].DataType != ort.TensorElementDataTypeFloat {
		_ = ort.DestroyEnvironment()
		return nil, fmt.Errorf("unsupported pose model output type: %s", outputs[0].DataType)
	}

	layout, height, width, channels, err := imageInputLayout(inputs[0].Dimensions)
	if err != nil {
		_ = ort.DestroyEnvironment()
		return nil, err
	}
	if !hasOutputLandmarks(outputs[0].Dimensions) {
		_ = ort.DestroyEnvironment()
		return nil, fmt.Errorf("unsupported pose model output shape: %v", outputs[0].Dimensions)
	}

	session, err := ort.NewDynamicAdvancedSession(
		modelPath,
		[]string{inputs[0].Name},
		[]string{outputs[0].Name},
		nil,
	)
	if err != nil {
		_ = ort.DestroyEnvironment()
		return nil, fmt.Errorf("load pose model: %w", err)
	}

	return &poseEngine{
		session:       session,
		inputShape:    ort.NewShape(1, int64(inputs[0].Dimensions[1]), int64(inputs[0].Dimensions[2]), int64(inputs[0].Dimensions[3])),
		inputLayout:   layout,
		inputType:     inputs[0].DataType,
		inputChannels: channels,
		inputWidth:    width,
		inputHeight:   height,
	}, nil
}

func imageInputLayout(shape ort.Shape) (tensorLayout, int, int, int, error) {
	if len(shape) != 4 {
		return layoutNHWC, 0, 0, 0, fmt.Errorf("unsupported pose model input shape: %v", shape)
	}
	if (shape[1] == 3 || shape[1] == 4) && shape[2] > 0 && shape[3] > 0 {
		return layoutNCHW, int(shape[3]), int(shape[2]), int(shape[1]), nil
	}
	if (shape[3] == 3 || shape[3] == 4) && shape[1] > 0 && shape[2] > 0 {
		return layoutNHWC, int(shape[2]), int(shape[1]), int(shape[3]), nil
	}
	return layoutNHWC, 0, 0, 0, fmt.Errorf("pose model input must have a concrete RGB or RGBA image shape: %v", shape)
}

func hasOutputLandmarks(shape ort.Shape) bool {
	if len(shape) < 2 {
		return false
	}
	last := shape[len(shape)-1]
	previous := shape[len(shape)-2]
	return last == 3 && (previous == 17 || previous == -1)
}

func (engine *poseEngine) close() error {
	if engine.session == nil {
		return nil
	}
	err := engine.session.Destroy()
	engine.session = nil
	return err
}

func (engine *poseEngine) detect(img image.Image) ([]posePoint, error) {
	data, transform, err := engine.prepareInput(img)
	if err != nil {
		return nil, err
	}

	engine.runMu.Lock()
	defer engine.runMu.Unlock()

	var input ort.Value
	switch engine.inputType {
	case ort.TensorElementDataTypeUint8:
		values := make([]uint8, len(data))
		for i, value := range data {
			values[i] = uint8(value)
		}
		input, err = ort.NewTensor(engine.inputShape, values)
	case ort.TensorElementDataTypeInt32:
		values := make([]int32, len(data))
		for i, value := range data {
			values[i] = int32(value)
		}
		input, err = ort.NewTensor(engine.inputShape, values)
	case ort.TensorElementDataTypeFloat:
		values := make([]float32, len(data))
		for i, value := range data {
			values[i] = float32(value)
		}
		input, err = ort.NewTensor(engine.inputShape, values)
	default:
		return nil, fmt.Errorf("unsupported model input data type: %s", engine.inputType)
	}
	if err != nil {
		return nil, fmt.Errorf("create pose input tensor: %w", err)
	}
	defer input.Destroy()

	outputs := []ort.Value{nil}
	if err := engine.session.Run([]ort.Value{input}, outputs); err != nil {
		return nil, fmt.Errorf("run pose model: %w", err)
	}
	if outputs[0] == nil {
		return nil, fmt.Errorf("pose model returned no output")
	}
	defer outputs[0].Destroy()

	result, ok := outputs[0].(*ort.Tensor[float32])
	if !ok {
		return nil, fmt.Errorf("pose model returned an unexpected output tensor type")
	}
	values := result.GetData()
	if len(values) < 17*3 {
		return nil, fmt.Errorf("pose model returned %d values; expected at least 51", len(values))
	}

	points17 := make([]posePoint, 17)
	for i := range points17 {
		y := float64(values[i*3])
		x := float64(values[i*3+1])
		confidence := clamp(float64(values[i*3+2]), 0, 1)
		x = (x*float64(engine.inputWidth) - transform.offsetX) / float64(transform.resizedWidth)
		y = (y*float64(engine.inputHeight) - transform.offsetY) / float64(transform.resizedHeight)
		points17[i] = posePoint{
			X:          clamp(x, 0, 1),
			Y:          clamp(y, 0, 1),
			Visibility: confidence,
		}
	}
	return expandMoveNetLandmarks(points17), nil
}

func (engine *poseEngine) prepareInput(img image.Image) ([]float64, inputTransform, error) {
	bounds := img.Bounds()
	width, height := bounds.Dx(), bounds.Dy()
	if width == 0 || height == 0 {
		return nil, inputTransform{}, fmt.Errorf("empty image")
	}

	scale := math.Min(float64(engine.inputWidth)/float64(width), float64(engine.inputHeight)/float64(height))
	resizedWidth := max(1, int(math.Round(float64(width)*scale)))
	resizedHeight := max(1, int(math.Round(float64(height)*scale)))
	offsetX := (engine.inputWidth - resizedWidth) / 2
	offsetY := (engine.inputHeight - resizedHeight) / 2

	canvas := image.NewRGBA(image.Rect(0, 0, engine.inputWidth, engine.inputHeight))
	draw.Draw(canvas, canvas.Bounds(), &image.Uniform{C: color.Black}, image.Point{}, draw.Src)
	for y := 0; y < resizedHeight; y++ {
		sourceY := bounds.Min.Y + min(height-1, int((float64(y)+0.5)/scale))
		for x := 0; x < resizedWidth; x++ {
			sourceX := bounds.Min.X + min(width-1, int((float64(x)+0.5)/scale))
			canvas.Set(offsetX+x, offsetY+y, img.At(sourceX, sourceY))
		}
	}

	values := make([]float64, engine.inputWidth*engine.inputHeight*engine.inputChannels)
	for y := 0; y < engine.inputHeight; y++ {
		for x := 0; x < engine.inputWidth; x++ {
			r, g, b, a := canvas.At(x, y).RGBA()
			red, green, blue, alpha := float64(r>>8), float64(g>>8), float64(b>>8), float64(a>>8)
			if engine.inputLayout == layoutNHWC {
				offset := (y*engine.inputWidth + x) * engine.inputChannels
				values[offset], values[offset+1], values[offset+2] = red, green, blue
				if engine.inputChannels == 4 {
					values[offset+3] = alpha
				}
			} else {
				pixelCount := engine.inputWidth * engine.inputHeight
				offset := y*engine.inputWidth + x
				values[offset], values[pixelCount+offset], values[2*pixelCount+offset] = red, green, blue
				if engine.inputChannels == 4 {
					values[3*pixelCount+offset] = alpha
				}
			}
		}
	}
	return values, inputTransform{
		offsetX:       float64(offsetX),
		offsetY:       float64(offsetY),
		resizedWidth:  resizedWidth,
		resizedHeight: resizedHeight,
	}, nil
}

func expandMoveNetLandmarks(points []posePoint) []posePoint {
	landmarkMap := []int{
		0, 1, 1, 1, 2, 2, 2, 3, 4, 0, 0,
		5, 6, 7, 8, 9, 10, 9, 10, 9, 10, 9, 10,
		11, 12, 13, 14, 15, 16, 15, 16, 15, 16,
	}
	expanded := make([]posePoint, len(landmarkMap))
	for i, source := range landmarkMap {
		expanded[i] = points[source]
	}
	return expanded
}

func poseModelPath() (string, error) {
	if configured := os.Getenv("POSE_MODEL_PATH"); configured != "" {
		return filepath.Abs(configured)
	}
	return filepath.Abs(filepath.Join("models", "movenet-lightning-int8.onnx"))
}

func runtimeLibraryName() string {
	if explicit := os.Getenv("ONNXRUNTIME_SHARED_LIBRARY_PATH"); explicit != "" {
		return explicit
	}
	if runtime.GOOS == "darwin" {
		if runtime.GOARCH == "arm64" {
			return "/opt/homebrew/opt/onnxruntime/lib/libonnxruntime.dylib"
		}
		return "/usr/local/opt/onnxruntime/lib/libonnxruntime.dylib"
	}
	if runtime.GOOS == "windows" {
		return "onnxruntime.dll"
	}
	return "libonnxruntime.so"
}

func clamp(value, lower, upper float64) float64 {
	return math.Max(lower, math.Min(upper, value))
}
