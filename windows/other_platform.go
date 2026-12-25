//go:build !windows

package main

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sync"
)

type AudioDevice struct {
	ID   int    `json:"id"`
	Name string `json:"name"`
}

func availableMemoryGB() float64 { return 16.0 }

func freeDiskGB(path string) float64 { return 100.0 }

func listDrives() []string { return []string{filepath.Dir(os.TempDir())} }

func listInputDevices() []AudioDevice {
	return []AudioDevice{{ID: -1, Name: "系统默认输入（" + runtime.GOOS + " 预览）"}}
}

type MicRecorder struct{}

func (m *MicRecorder) Start(deviceID int, onSamples func([]float32)) error {
	return errors.New("Windows 麦克风采集仅在 Windows 上可用")
}
func (m *MicRecorder) Stop() {}

func pasteText(text string) error           { return errors.New("仅在 Windows 上支持跨应用粘贴") }
func copySelection() (string, error)        { return "", errors.New("仅在 Windows 上支持读取选中文字") }
func sendCommandKey(v VoiceCommandSpec) error { return errors.New("仅在 Windows 上支持按键命令") }
func frontWindowTitle() string              { return "" }
func setHiddenProc(cmd *exec.Cmd) {}
func toSimplifiedOS(s string) string { return toSimplified(s) }

var memCredMu sync.Mutex
var memCred = map[string]string{}

func credGet(target string) string {
	memCredMu.Lock()
	defer memCredMu.Unlock()
	return memCred[target]
}

func credSet(target, value string) error {
	memCredMu.Lock()
	defer memCredMu.Unlock()
	if value == "" {
		delete(memCred, target)
	} else {
		memCred[target] = value
	}
	return nil
}

func openBrowserApp(url string, pill bool) error { return nil }
func runTrayAndHotkey(onOpen, onPill, onToggle, onQuit func()) {
	select {}
}
func stopTrayLoop() {}
