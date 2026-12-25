//go:build windows

package main

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sync"
	"syscall"
	"time"
	"unsafe"
)

var (
	kernel32 = syscall.NewLazyDLL("kernel32.dll")
	user32   = syscall.NewLazyDLL("user32.dll")
	winmm    = syscall.NewLazyDLL("winmm.dll")
	shell32  = syscall.NewLazyDLL("shell32.dll")
	advapi32 = syscall.NewLazyDLL("advapi32.dll")

	procGlobalMemoryStatusEx = kernel32.NewProc("GlobalMemoryStatusEx")
	procGetDiskFreeSpaceExW  = kernel32.NewProc("GetDiskFreeSpaceExW")
	procGetLogicalDrives     = kernel32.NewProc("GetLogicalDrives")
	procLCMapStringEx        = kernel32.NewProc("LCMapStringEx")
	procGlobalAlloc          = kernel32.NewProc("GlobalAlloc")
	procGlobalLock           = kernel32.NewProc("GlobalLock")
	procGlobalUnlock         = kernel32.NewProc("GlobalUnlock")
	procGlobalFree           = kernel32.NewProc("GlobalFree")
	procGetModuleHandleW     = kernel32.NewProc("GetModuleHandleW")

	procRegisterHotKey     = user32.NewProc("RegisterHotKey")
	procUnregisterHotKey   = user32.NewProc("UnregisterHotKey")
	procGetMessageW        = user32.NewProc("GetMessageW")
	procTranslateMessage   = user32.NewProc("TranslateMessage")
	procDispatchMessageW   = user32.NewProc("DispatchMessageW")
	procPostQuitMessage    = user32.NewProc("PostQuitMessage")
	procPostMessageW       = user32.NewProc("PostMessageW")
	procDefWindowProcW     = user32.NewProc("DefWindowProcW")
	procRegisterClassExW   = user32.NewProc("RegisterClassExW")
	procCreateWindowExW    = user32.NewProc("CreateWindowExW")
	procDestroyWindow      = user32.NewProc("DestroyWindow")
	procCreatePopupMenu    = user32.NewProc("CreatePopupMenu")
	procAppendMenuW        = user32.NewProc("AppendMenuW")
	procTrackPopupMenu     = user32.NewProc("TrackPopupMenu")
	procDestroyMenu        = user32.NewProc("DestroyMenu")
	procGetCursorPos       = user32.NewProc("GetCursorPos")
	procSetForegroundWin   = user32.NewProc("SetForegroundWindow")
	procGetForegroundWin   = user32.NewProc("GetForegroundWindow")
	procGetWindowTextW     = user32.NewProc("GetWindowTextW")
	procOpenClipboard      = user32.NewProc("OpenClipboard")
	procCloseClipboard     = user32.NewProc("CloseClipboard")
	procEmptyClipboard     = user32.NewProc("EmptyClipboard")
	procGetClipboardData   = user32.NewProc("GetClipboardData")
	procSetClipboardData   = user32.NewProc("SetClipboardData")
	procGetClipboardSeqNo  = user32.NewProc("GetClipboardSequenceNumber")
	procSendInput          = user32.NewProc("SendInput")
	procLoadImageW         = user32.NewProc("LoadImageW")
	procLoadIconW          = user32.NewProc("LoadIconW")

	procShellNotifyIconW = shell32.NewProc("Shell_NotifyIconW")

	procWaveInGetNumDevs     = winmm.NewProc("waveInGetNumDevs")
	procWaveInGetDevCapsW    = winmm.NewProc("waveInGetDevCapsW")
	procWaveInOpen           = winmm.NewProc("waveInOpen")
	procWaveInPrepareHeader  = winmm.NewProc("waveInPrepareHeader")
	procWaveInUnprepareHdr   = winmm.NewProc("waveInUnprepareHeader")
	procWaveInAddBuffer      = winmm.NewProc("waveInAddBuffer")
	procWaveInStart          = winmm.NewProc("waveInStart")
	procWaveInStop           = winmm.NewProc("waveInStop")
	procWaveInReset          = winmm.NewProc("waveInReset")
	procWaveInClose          = winmm.NewProc("waveInClose")

	procCredReadW  = advapi32.NewProc("CredReadW")
	procCredWriteW = advapi32.NewProc("CredWriteW")
	procCredDeleteW = advapi32.NewProc("CredDeleteW")
	procCredFree   = advapi32.NewProc("CredFree")
)

const (
	createNoWindow = 0x08000000

	cfUnicodeText = 13
	gmemMoveable  = 0x0002

	inputKeyboard    = 1
	keyeventfKeyUp   = 0x0002
	vkControl        = 0x11
	vkShift          = 0x10
	vkC              = 0x43
	vkV              = 0x56

	modAlt      = 0x0001
	modControl  = 0x0002
	modNoRepeat = 0x4000
	vkD         = 0x44

	wmDestroy     = 0x0002
	wmHotKey      = 0x0312
	wmTrayCallback = 0x8000 + 1
	wmRButtonUp   = 0x0205
	wmLButtonUp   = 0x0202
	wmLButtonDbl  = 0x0203
	wmQuitApp     = 0x8000 + 2

	nimAdd    = 0x00000000
	nimDelete = 0x00000002
	nifMessage = 0x00000001
	nifIcon    = 0x00000002
	nifTip     = 0x00000004

	tpmReturnCmd  = 0x0100
	tpmRightBtn   = 0x0002
	mfString      = 0x0000
	mfSeparator   = 0x0800

	imageIcon      = 1
	lrLoadFromFile = 0x00000010
	lrDefaultSize  = 0x00000040
	idiApplication = 32512

	credTypeGeneric          = 1
	credPersistLocalMachine  = 2

	waveFormatPCM = 1
	waveMapper    = 0xFFFFFFFF
	callbackNull  = 0
	whdrDone      = 0x00000001
)

func setHiddenProc(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: createNoWindow}
}

const lcmapSimplifiedChinese = 0x02000000

func toSimplifiedOS(s string) string {
	src, err := syscall.UTF16FromString(s)
	if err != nil || len(src) == 0 {
		return toSimplified(s)
	}
	loc, _ := syscall.UTF16PtrFromString("zh-CN")
	n, _, _ := procLCMapStringEx.Call(
		uintptr(unsafe.Pointer(loc)),
		lcmapSimplifiedChinese,
		uintptr(unsafe.Pointer(&src[0])),
		uintptr(len(src)),
		0, 0, 0, 0, 0,
	)
	if n == 0 {
		return toSimplified(s)
	}
	dst := make([]uint16, int(n))
	r, _, _ := procLCMapStringEx.Call(
		uintptr(unsafe.Pointer(loc)),
		lcmapSimplifiedChinese,
		uintptr(unsafe.Pointer(&src[0])),
		uintptr(len(src)),
		uintptr(unsafe.Pointer(&dst[0])),
		n, 0, 0, 0,
	)
	if r == 0 {
		return toSimplified(s)
	}
	return syscall.UTF16ToString(dst[:r])
}

type memoryStatusEx struct {
	Length               uint32
	MemoryLoad           uint32
	TotalPhys            uint64
	AvailPhys            uint64
	TotalPageFile        uint64
	AvailPageFile        uint64
	TotalVirtual         uint64
	AvailVirtual         uint64
	AvailExtendedVirtual uint64
}

func availableMemoryGB() float64 {
	var st memoryStatusEx
	st.Length = uint32(unsafe.Sizeof(st))
	r, _, _ := procGlobalMemoryStatusEx.Call(uintptr(unsafe.Pointer(&st)))
	if r == 0 {
		return 16.0
	}
	return float64(st.AvailPhys) / 1_073_741_824.0
}

func freeDiskGB(path string) float64 {
	dir := path
	for {
		if st, err := os.Stat(dir); err == nil && st.IsDir() {
			break
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	p, err := syscall.UTF16PtrFromString(dir)
	if err != nil {
		return 0
	}
	var freeAvail, total, freeTotal uint64
	r, _, _ := procGetDiskFreeSpaceExW.Call(
		uintptr(unsafe.Pointer(p)),
		uintptr(unsafe.Pointer(&freeAvail)),
		uintptr(unsafe.Pointer(&total)),
		uintptr(unsafe.Pointer(&freeTotal)),
	)
	if r == 0 {
		return 0
	}
	return float64(freeAvail) / 1_073_741_824.0
}

func listDrives() []string {
	mask, _, _ := procGetLogicalDrives.Call()
	var out []string
	for i := 0; i < 26; i++ {
		if mask&(1<<uint(i)) != 0 {
			out = append(out, fmt.Sprintf("%c:\\", 'A'+i))
		}
	}
	return out
}

// AudioDevice describes a Windows waveIn capture device.
type AudioDevice struct {
	ID   int    `json:"id"`
	Name string `json:"name"`
}

type waveInCapsW struct {
	Mid           uint16
	Pid           uint16
	DriverVersion uint32
	Pname         [32]uint16
	Formats       uint32
	Channels      uint16
	Reserved1     uint16
}

func listInputDevices() []AudioDevice {
	n, _, _ := procWaveInGetNumDevs.Call()
	out := make([]AudioDevice, 0, int(n))
	for i := 0; i < int(n); i++ {
		var caps waveInCapsW
		r, _, _ := procWaveInGetDevCapsW.Call(uintptr(i), uintptr(unsafe.Pointer(&caps)), unsafe.Sizeof(caps))
		if r == 0 {
			out = append(out, AudioDevice{ID: i, Name: syscall.UTF16ToString(caps.Pname[:])})
		}
	}
	return out
}

type waveFormatEx struct {
	FormatTag      uint16
	Channels       uint16
	SamplesPerSec  uint32
	AvgBytesPerSec uint32
	BlockAlign     uint16
	BitsPerSample  uint16
	Size           uint16
}

type waveHdr struct {
	Data          uintptr
	BufferLength  uint32
	BytesRecorded uint32
	User          uintptr
	Flags         uint32
	Loops         uint32
	Next          uintptr
	Reserved      uintptr
}

// MicRecorder captures 16 kHz mono PCM from a Windows waveIn device.
type MicRecorder struct {
	mu      sync.Mutex
	running bool
	stopCh  chan struct{}
	doneCh  chan struct{}
}

func (m *MicRecorder) Start(deviceID int, onSamples func([]float32)) error {
	m.mu.Lock()
	if m.running {
		m.mu.Unlock()
		return nil
	}
	if n, _, _ := procWaveInGetNumDevs.Call(); n == 0 {
		m.mu.Unlock()
		return errors.New("未检测到麦克风输入设备，请连接麦克风或耳麦")
	}
	dev := uintptr(waveMapper)
	if deviceID >= 0 {
		dev = uintptr(deviceID)
	}
	fmtEx := waveFormatEx{
		FormatTag:      waveFormatPCM,
		Channels:       1,
		SamplesPerSec:  16000,
		AvgBytesPerSec: 32000,
		BlockAlign:     2,
		BitsPerSample:  16,
		Size:           0,
	}
	var hwi uintptr
	r, _, _ := procWaveInOpen.Call(uintptr(unsafe.Pointer(&hwi)), dev, uintptr(unsafe.Pointer(&fmtEx)), 0, 0, callbackNull)
	if r != 0 {
		m.mu.Unlock()
		return fmt.Errorf("打开麦克风失败（waveInOpen=%d），请检查 Windows 麦克风隐私权限", r)
	}

	const numBufs = 6
	const bufSamples = 1600 // 100 ms per buffer
	rawBufs := make([][]byte, numBufs)
	hdrs := make([]waveHdr, numBufs)
	for i := 0; i < numBufs; i++ {
		rawBufs[i] = make([]byte, bufSamples*2)
		hdrs[i] = waveHdr{
			Data:         uintptr(unsafe.Pointer(&rawBufs[i][0])),
			BufferLength: uint32(len(rawBufs[i])),
		}
		procWaveInPrepareHeader.Call(hwi, uintptr(unsafe.Pointer(&hdrs[i])), unsafe.Sizeof(hdrs[i]))
		procWaveInAddBuffer.Call(hwi, uintptr(unsafe.Pointer(&hdrs[i])), unsafe.Sizeof(hdrs[i]))
	}
	if r, _, _ := procWaveInStart.Call(hwi); r != 0 {
		procWaveInClose.Call(hwi)
		m.mu.Unlock()
		return fmt.Errorf("启动麦克风失败（waveInStart=%d）", r)
	}
	stopCh := make(chan struct{})
	doneCh := make(chan struct{})
	m.running = true
	m.stopCh = stopCh
	m.doneCh = doneCh
	m.mu.Unlock()

	go func() {
		defer close(doneCh)
		defer func() {
			procWaveInStop.Call(hwi)
			procWaveInReset.Call(hwi)
			for i := 0; i < numBufs; i++ {
				procWaveInUnprepareHdr.Call(hwi, uintptr(unsafe.Pointer(&hdrs[i])), unsafe.Sizeof(hdrs[i]))
			}
			procWaveInClose.Call(hwi)
		}()
		ticker := time.NewTicker(20 * time.Millisecond)
		defer ticker.Stop()
		idx := 0
		for {
			select {
			case <-stopCh:
				return
			case <-ticker.C:
				for checked := 0; checked < numBufs; checked++ {
					h := &hdrs[idx]
					if h.Flags&whdrDone == 0 {
						break
					}
					nBytes := int(h.BytesRecorded)
					if nBytes >= 2 {
						nSamp := nBytes / 2
						samples := make([]float32, nSamp)
						b := rawBufs[idx][:nBytes]
						for j := 0; j < nSamp; j++ {
							v := int16(uint16(b[j*2]) | (uint16(b[j*2+1]) << 8))
							samples[j] = float32(v) / 32768.0
						}
						if onSamples != nil {
							onSamples(samples)
						}
					}
					h.BytesRecorded = 0
					procWaveInAddBuffer.Call(hwi, uintptr(unsafe.Pointer(h)), unsafe.Sizeof(*h))
					idx = (idx + 1) % numBufs
				}
			}
		}
	}()
	return nil
}

func (m *MicRecorder) Stop() {
	m.mu.Lock()
	if !m.running {
		m.mu.Unlock()
		return
	}
	stopCh := m.stopCh
	doneCh := m.doneCh
	m.running = false
	m.mu.Unlock()
	close(stopCh)
	<-doneCh
}

// Keyboard + Clipboard (SendInput)

type keybdInput struct {
	Type  uint32
	Pad   uint32
	VK    uint16
	Scan  uint16
	Flags uint32
	Time  uint32
	Extra uintptr
	Pad2  [8]byte
}

func makeKeyEvent(vk uint16, up bool) keybdInput {
	flags := uint32(0)
	if up {
		flags = keyeventfKeyUp
	}
	return keybdInput{Type: inputKeyboard, VK: vk, Flags: flags}
}

func sendKeys(events []keybdInput) {
	if len(events) == 0 {
		return
	}
	procSendInput.Call(uintptr(len(events)), uintptr(unsafe.Pointer(&events[0])), unsafe.Sizeof(events[0]))
}

func sendCommandKey(v VoiceCommandSpec) error {
	var ev []keybdInput
	if v.Ctrl {
		ev = append(ev, makeKeyEvent(vkControl, false))
	}
	if v.Shift {
		ev = append(ev, makeKeyEvent(vkShift, false))
	}
	ev = append(ev, makeKeyEvent(v.VK, false), makeKeyEvent(v.VK, true))
	if v.Shift {
		ev = append(ev, makeKeyEvent(vkShift, true))
	}
	if v.Ctrl {
		ev = append(ev, makeKeyEvent(vkControl, true))
	}
	sendKeys(ev)
	return nil
}

func getClipboardText() (string, bool) {
	for i := 0; i < 10; i++ {
		if r, _, _ := procOpenClipboard.Call(0); r != 0 {
			defer procCloseClipboard.Call()
			h, _, _ := procGetClipboardData.Call(cfUnicodeText)
			if h == 0 {
				return "", false
			}
			ptr, _, _ := procGlobalLock.Call(h)
			if ptr == 0 {
				return "", false
			}
			defer procGlobalUnlock.Call(h)
			// Read null-terminated UTF-16 string safely (cap at 4 MB).
			const maxChars = 2 * 1024 * 1024
			buf := make([]uint16, 0, 256)
			for idx := 0; idx < maxChars; idx++ {
				ch := *(*uint16)(unsafe.Pointer(ptr + uintptr(idx*2)))
				if ch == 0 {
					break
				}
				buf = append(buf, ch)
			}
			return syscall.UTF16ToString(buf), true
		}
		time.Sleep(15 * time.Millisecond)
	}
	return "", false
}

func setClipboardText(s string) bool {
	u16, err := syscall.UTF16FromString(s)
	if err != nil {
		return false
	}
	byteLen := len(u16) * 2
	for i := 0; i < 10; i++ {
		if r, _, _ := procOpenClipboard.Call(0); r != 0 {
			procEmptyClipboard.Call()
			h, _, _ := procGlobalAlloc.Call(gmemMoveable, uintptr(byteLen))
			if h == 0 {
				procCloseClipboard.Call()
				return false
			}
			ptr, _, _ := procGlobalLock.Call(h)
			if ptr == 0 {
				procGlobalFree.Call(h)
				procCloseClipboard.Call()
				return false
			}
			dst := unsafe.Slice((*uint16)(unsafe.Pointer(ptr)), len(u16))
			copy(dst, u16)
			procGlobalUnlock.Call(h)
			if r2, _, _ := procSetClipboardData.Call(cfUnicodeText, h); r2 == 0 {
				procGlobalFree.Call(h)
				procCloseClipboard.Call()
				return false
			}
			procCloseClipboard.Call()
			return true
		}
		time.Sleep(15 * time.Millisecond)
	}
	return false
}

func pasteText(text string) error {
	if text == "" {
		return nil
	}
	prev, hadPrev := getClipboardText()
	if !setClipboardText(text) {
		return errors.New("无法写入剪贴板")
	}
	seq, _, _ := procGetClipboardSeqNo.Call()
	sendKeys([]keybdInput{
		makeKeyEvent(vkControl, false),
		makeKeyEvent(vkV, false),
		makeKeyEvent(vkV, true),
		makeKeyEvent(vkControl, true),
	})
	time.Sleep(260 * time.Millisecond)
	if cur, _, _ := procGetClipboardSeqNo.Call(); cur == seq && hadPrev {
		setClipboardText(prev)
	}
	return nil
}

func copySelection() (string, error) {
	prev, hadPrev := getClipboardText()
	before, _, _ := procGetClipboardSeqNo.Call()
	sendKeys([]keybdInput{
		makeKeyEvent(vkControl, false),
		makeKeyEvent(vkC, false),
		makeKeyEvent(vkC, true),
		makeKeyEvent(vkControl, true),
	})
	for i := 0; i < 20; i++ {
		time.Sleep(40 * time.Millisecond)
		if cur, _, _ := procGetClipboardSeqNo.Call(); cur != before {
			break
		}
	}
	cur, _, _ := procGetClipboardSeqNo.Call()
	if cur == before {
		return "", errors.New("未读取到选中的文字")
	}
	got, _ := getClipboardText()
	if hadPrev {
		setClipboardText(prev)
	}
	return got, nil
}

func frontWindowTitle() string {
	hwnd, _, _ := procGetForegroundWin.Call()
	if hwnd == 0 {
		return ""
	}
	buf := make([]uint16, 256)
	n, _, _ := procGetWindowTextW.Call(hwnd, uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	if n == 0 {
		return ""
	}
	return syscall.UTF16ToString(buf[:n])
}

// Windows Credential Manager (same role as macOS Keychain).

type credentialW struct {
	Flags              uint32
	Type               uint32
	TargetName         *uint16
	Comment            *uint16
	LastWritten        syscall.Filetime
	CredentialBlobSize uint32
	CredentialBlob     *byte
	Persist            uint32
	AttributeCount     uint32
	Attributes         uintptr
	TargetAlias        *uint16
	UserName           *uint16
}

func credGet(target string) string {
	tp, err := syscall.UTF16PtrFromString(target)
	if err != nil {
		return ""
	}
	var pcred uintptr
	r, _, _ := procCredReadW.Call(uintptr(unsafe.Pointer(tp)), credTypeGeneric, 0, uintptr(unsafe.Pointer(&pcred)))
	if r == 0 || pcred == 0 {
		return ""
	}
	defer procCredFree.Call(pcred)
	c := (*credentialW)(unsafe.Pointer(pcred))
	if c.CredentialBlobSize == 0 || c.CredentialBlob == nil {
		return ""
	}
	raw := unsafe.Slice(c.CredentialBlob, int(c.CredentialBlobSize))
	return string(raw)
}

func credSet(target, value string) error {
	tp, err := syscall.UTF16PtrFromString(target)
	if err != nil {
		return err
	}
	if value == "" {
		procCredDeleteW.Call(uintptr(unsafe.Pointer(tp)), credTypeGeneric, 0)
		return nil
	}
	blob := []byte(value)
	user, _ := syscall.UTF16PtrFromString("PlumTranslate")
	c := credentialW{
		Type:               credTypeGeneric,
		TargetName:         tp,
		CredentialBlobSize: uint32(len(blob)),
		CredentialBlob:     &blob[0],
		Persist:            credPersistLocalMachine,
		UserName:           user,
	}
	r, _, callErr := procCredWriteW.Call(uintptr(unsafe.Pointer(&c)), 0)
	if r == 0 {
		return callErr
	}
	return nil
}

// Edge / Chrome app-window launcher.

func findEdgeOrChrome() string {
	candidates := []string{
		`C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe`,
		`C:\Program Files\Microsoft\Edge\Application\msedge.exe`,
		`C:\Program Files\Google\Chrome\Application\chrome.exe`,
		`C:\Program Files (x86)\Google\Chrome\Application\chrome.exe`,
	}
	for _, c := range candidates {
		if fileExists(c) {
			return c
		}
	}
	for _, name := range []string{"msedge.exe", "chrome.exe"} {
		if p, err := exec.LookPath(name); err == nil {
			return p
		}
	}
	return ""
}

func openBrowserApp(targetURL string, pill bool) error {
	browser := findEdgeOrChrome()
	if browser == "" {
		return exec.Command("rundll32", "url.dll,FileProtocolHandler", targetURL).Start()
	}
	args := []string{"--app=" + targetURL}
	if pill {
		args = append(args, "--window-size=400,150")
	} else {
		args = append(args, "--window-size=1140,760")
	}
	cmd := exec.Command(browser, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: createNoWindow}
	return cmd.Start()
}

// System tray icon + global Ctrl+Alt+D hotkey.

type wndClassExW struct {
	Size       uint32
	Style      uint32
	WndProc    uintptr
	ClsExtra   int32
	WndExtra   int32
	Instance   uintptr
	Icon       uintptr
	Cursor     uintptr
	Background uintptr
	MenuName   *uint16
	ClassName  *uint16
	IconSm     uintptr
}

type notifyIconDataW struct {
	Size             uint32
	Wnd              uintptr
	ID               uint32
	Flags            uint32
	CallbackMessage  uint32
	Icon             uintptr
	Tip              [128]uint16
	State            uint32
	StateMask        uint32
	Info             [256]uint16
	Version          uint32
	InfoTitle        [64]uint16
	InfoFlags        uint32
}

type winMsg struct {
	Hwnd    uintptr
	Message uint32
	WParam  uintptr
	LParam  uintptr
	Time    uint32
	PtX     int32
	PtY     int32
}

type winPoint struct{ X, Y int32 }

var (
	trayHwnd   uintptr
	trayOnOpen func()
	trayOnPill func()
	trayOnTog  func()
	trayOnQuit func()
)

func trayWndProc(hwnd uintptr, msg uint32, wparam, lparam uintptr) uintptr {
	switch msg {
	case wmHotKey:
		if trayOnTog != nil {
			go trayOnTog()
		}
		return 0
	case wmTrayCallback:
		switch lparam & 0xFFFF {
		case wmLButtonDbl, wmLButtonUp:
			if trayOnOpen != nil {
				go trayOnOpen()
			}
		case wmRButtonUp:
			menu, _, _ := procCreatePopupMenu.Call()
			if menu != 0 {
				add := func(id uintptr, label string) {
					p, _ := syscall.UTF16PtrFromString(label)
					procAppendMenuW.Call(menu, mfString, id, uintptr(unsafe.Pointer(p)))
				}
				add(1, "打开梅花转译")
				add(2, "打开语音输入小条")
				add(3, "开始 / 停止语音输入 (Ctrl+Alt+D)")
				procAppendMenuW.Call(menu, mfSeparator, 0, 0)
				add(4, "退出")
				var pt winPoint
				procGetCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
				procSetForegroundWin.Call(hwnd)
				cmd, _, _ := procTrackPopupMenu.Call(menu, tpmReturnCmd|tpmRightBtn, uintptr(pt.X), uintptr(pt.Y), 0, hwnd, 0)
				procDestroyMenu.Call(menu)
				switch cmd {
				case 1:
					if trayOnOpen != nil {
						go trayOnOpen()
					}
				case 2:
					if trayOnPill != nil {
						go trayOnPill()
					}
				case 3:
					if trayOnTog != nil {
						go trayOnTog()
					}
				case 4:
					if trayOnQuit != nil {
						trayOnQuit()
					}
					procDestroyWindow.Call(hwnd)
				}
			}
		}
		return 0
	case wmQuitApp:
		procDestroyWindow.Call(hwnd)
		return 0
	case wmDestroy:
		procPostQuitMessage.Call(0)
		return 0
	}
	ret, _, _ := procDefWindowProcW.Call(hwnd, uintptr(msg), wparam, lparam)
	return ret
}

func runTrayAndHotkey(onOpen, onPill, onToggle, onQuit func()) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	trayOnOpen, trayOnPill, trayOnTog, trayOnQuit = onOpen, onPill, onToggle, onQuit

	clsName, _ := syscall.UTF16PtrFromString("PlumTranslateTrayClass")
	hInst, _, _ := procGetModuleHandleW.Call(0)
	wc := wndClassExW{
		Size:      uint32(unsafe.Sizeof(wndClassExW{})),
		WndProc:   syscall.NewCallback(trayWndProc),
		Instance:  hInst,
		ClassName: clsName,
	}
	procRegisterClassExW.Call(uintptr(unsafe.Pointer(&wc)))
	hwnd, _, _ := procCreateWindowExW.Call(0, uintptr(unsafe.Pointer(clsName)), uintptr(unsafe.Pointer(clsName)), 0, 0, 0, 0, 0, 0, 0, hInst, 0)
	if hwnd == 0 {
		select {}
	}
	trayHwnd = hwnd
	defer func() {
		procUnregisterHotKey.Call(hwnd, 1)
		trayHwnd = 0
	}()

	procRegisterHotKey.Call(hwnd, 1, modAlt|modControl|modNoRepeat, vkD)

	var hIcon uintptr
	if self, err := os.Executable(); err == nil {
		icoPath := filepath.Join(filepath.Dir(self), "plum.ico")
		if fileExists(icoPath) {
			ip, _ := syscall.UTF16PtrFromString(icoPath)
			hIcon, _, _ = procLoadImageW.Call(0, uintptr(unsafe.Pointer(ip)), imageIcon, 0, 0, lrLoadFromFile|lrDefaultSize)
		}
	}
	if hIcon == 0 {
		hIcon, _, _ = procLoadIconW.Call(0, idiApplication)
	}
	nid := notifyIconDataW{
		Size:            uint32(unsafe.Sizeof(notifyIconDataW{})),
		Wnd:             hwnd,
		ID:              1,
		Flags:           nifMessage | nifIcon | nifTip,
		CallbackMessage: wmTrayCallback,
		Icon:            hIcon,
	}
	tip, _ := syscall.UTF16FromString("梅花转译 · Ctrl+Alt+D 语音输入")
	copy(nid.Tip[:], tip)
	procShellNotifyIconW.Call(nimAdd, uintptr(unsafe.Pointer(&nid)))
	defer procShellNotifyIconW.Call(nimDelete, uintptr(unsafe.Pointer(&nid)))

	var m winMsg
	for {
		r, _, _ := procGetMessageW.Call(uintptr(unsafe.Pointer(&m)), 0, 0, 0)
		if int32(r) <= 0 {
			break
		}
		procTranslateMessage.Call(uintptr(unsafe.Pointer(&m)))
		procDispatchMessageW.Call(uintptr(unsafe.Pointer(&m)))
	}
}

func stopTrayLoop() {
	if trayHwnd != 0 {
		procPostMessageW.Call(trayHwnd, wmQuitApp, 0, 0)
	}
}
