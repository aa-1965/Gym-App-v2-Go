package main

import (
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	ort "github.com/yalue/onnxruntime_go"
)

func main() {
	modelPath, err := poseModelPath()
	if err != nil {
		log.Fatalf("resolve pose model path: %v", err)
	}
	engine, err := newPoseEngine(modelPath)
	if err != nil {
		log.Fatalf("start pose inference: %v", err)
	}
	defer func() {
		if err := engine.close(); err != nil {
			log.Printf("close pose inference session: %v", err)
		}
		if err := ort.DestroyEnvironment(); err != nil {
			log.Printf("close ONNX Runtime: %v", err)
		}
	}()

	webRoot := os.Getenv("WEB_ROOT")
	if webRoot == "" {
		webRoot = ".."
	}
	webRoot, err = filepath.Abs(webRoot)
	if err != nil {
		log.Fatalf("resolve web root: %v", err)
	}
	if _, err := os.Stat(filepath.Join(webRoot, "index.html")); err != nil {
		log.Fatalf("web UI not found under %q: %v", webRoot, err)
	}

	address := os.Getenv("LISTEN_ADDR")
	if address == "" {
		address = "127.0.0.1:8000"
	}
	server := &http.Server{
		Addr:              address,
		Handler:           (&apiServer{engine: engine, webRoot: webRoot, references: newReferenceStore()}).routes(),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       2 * time.Minute,
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	go func() {
		<-ctx.Done()
		shutdownContext, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		if err := server.Shutdown(shutdownContext); err != nil {
			log.Printf("gracefully shut down HTTP server: %v", err)
		}
	}()

	log.Printf("Form Pose Coach listening on http://%s", address)
	log.Printf("Using pose model %s", modelPath)
	if err := server.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatalf("serve HTTP: %v", err)
	}
}
