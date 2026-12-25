package main

import (
	"context"
	"crypto/rand"
	"embed"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"io/fs"
	"math"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"
)

//go:embed assets/ui/*
var uiFS embed.FS

const appVersion = "2.5.0"

// App owns all runtime state for PlumTranslate Windows.
type App struct {
	mu          sync.Mutex
	settings    Settings
	models      *ModelManager
	mt          *TranslationEngine
	speech      *SpeechEngine
	mic         *MicRecorder
	sessionTok  string
	listenPort  int
	dictRunning bool
	dictStatus  string
	dictLevel   float64
	dictRecent  []string
	dictTarget  string
	liveRunning bool
	liveStatus  string
	liveEntries []LiveEntry
	liveTarget  string
	liveLang    string
	liveCancel  func()
}

type LiveEntry struct {
	ID          int64  `json:"id"`
	Time        string `json:"time"`
	Source      string `json:"source"`
	Translation string `json:"translation"`
	Partial     bool   `json:"partial"`
	Timing      string `json:"timing"`
}

func newApp() *App {
	b := make([]byte, 16)
	_, _ = rand.Read(b)
	return &App{
		settings:   loadSettings(),
		models:     &ModelManager{},
		mt:         NewTranslationEngine(),
		speech:     NewSpeechEngine(),
		mic:        &MicRecorder{},
		sessionTok: hex.EncodeToString(b),
		dictStatus: "点麦克风或按 Ctrl+Alt+D 开始，说完一句稍停一下就会输入",
		liveStatus: "选好输入设备，点「开始监听」后说话",
	}
}

func (a *App) uiURL(pill bool) string {
	u := fmt.Sprintf("http://127.0.0.1:%d/?token=%s", a.listenPort, a.sessionTok)
	if pill {
		u += "&mode=pill"
	}
	return u
}

func (a *App) startDictation() error {
	a.mu.Lock()
	if a.dictRunning {
		a.mu.Unlock()
		return nil
	}
	if a.liveRunning {
		a.stopLiveLocked()
	}
	s := a.settings
	a.dictRunning = true
	a.dictStatus = "正在准备语音模型…"
	a.mu.Unlock()

	go func() {
		alsoNeed := 0.0
		if s.DictOutput != "original" {
			alsoNeed = a.mt.SmallestNeedGB(s)
		}
		if err := a.speech.Ensure(s, alsoNeed); err != nil {
			a.mu.Lock()
			a.dictRunning = false
			a.dictStatus = err.Error()
			a.mu.Unlock()
			return
		}
		a.mu.Lock()
		if !a.dictRunning {
			a.mu.Unlock()
			return
		}
		endSilence := s.EndSilence
		lang := s.DictLanguage
		output := s.DictOutput
		simp := s.DictSimplified
		dev := s.DictDevice
		a.mu.Unlock()

		seg := NewSegmenter(endSilence)
		segCh := make(chan []float32, 8)
		seg.OnStart = func() {
			a.mu.Lock()
			a.dictStatus = "在听…"
			a.mu.Unlock()
		}
		seg.OnFinal = func(samples []float32) {
			if len(samples) > 0 {
				select {
				case segCh <- samples:
				default:
				}
			}
		}
		var lastTick time.Time
		if err := a.mic.Start(dev, func(samples []float32) {
			seg.Feed(samples)
			if time.Since(lastTick) > 80*time.Millisecond {
				lastTick = time.Now()
				var sum float64
				for _, v := range samples {
					sum += float64(v) * float64(v)
				}
				rms := math.Sqrt(sum / float64(maxInt(1, len(samples))))
				lvl := math.Min(1, math.Sqrt(rms)*4)
				a.mu.Lock()
				a.dictLevel = lvl
				a.mu.Unlock()
			}
		}); err != nil {
			a.mu.Lock()
			a.dictRunning = false
			a.dictStatus = err.Error()
			a.mu.Unlock()
			return
		}

		a.mu.Lock()
		a.dictStatus = "正在听…"
		a.mu.Unlock()

		lastLatin := false
		prompt := dictationPrompt(lang)
		for {
			a.mu.Lock()
			run := a.dictRunning
			a.mu.Unlock()
			if !run {
				break
			}
			select {
			case audio := <-segCh:
				a.mu.Lock()
				a.dictStatus = "识别中…"
				a.mu.Unlock()
				raw, err := a.speech.Recognize(audio, lang, prompt)
				if err != nil || raw == "" || isWhisperJunk(raw) || raw == prompt {
					a.mu.Lock()
					if a.dictRunning {
						a.dictStatus = "正在听…"
					}
					a.mu.Unlock()
					continue
				}
				if cmd, ok := matchVoiceCommand(raw); ok {
					_ = sendCommandKey(cmd)
					a.rememberDict("⏎ " + cmd.Label)
					lastLatin = false
					a.mu.Lock()
					if a.dictRunning {
						a.dictStatus = "已执行：" + cmd.Label
					}
					a.mu.Unlock()
					continue
				}
				text := cleanDictation(raw, simp)
				if output != "original" {
					if err := a.mt.EnsureReady(s, false); err == nil {
						tgt := languages[1]
						if output == "toChinese" {
							tgt = languages[0]
						}
						var tr strings.Builder
						_ = streamChat(context.Background(), a.mt.Base(), map[string]any{
							"model": "hy-mt3-7b", "stream": true, "max_tokens": 2048,
							"temperature": 0.7, "top_p": 0.6, "top_k": 20, "repeat_penalty": 1.05,
							"messages": []any{map[string]any{"role": "user", "content": buildPrompt(text, tgt)}},
						}, "", func(p string) { tr.WriteString(p) })
						if res := strings.TrimSpace(tr.String()); res != "" {
							text = cleanDictation(res, simp)
						}
					}
				}
				toType := text
				rs := []rune(text)
				if lastLatin && len(rs) > 0 && !isCJK(rs[0]) {
					toType = " " + text
				}
				if err := pasteText(toType); err != nil {
					a.rememberDict(text)
					a.mu.Lock()
					a.dictStatus = "已记录（未自动粘贴）：" + err.Error()
					a.mu.Unlock()
				} else {
					if len(rs) > 0 {
						lastLatin = !isCJK(rs[len(rs)-1])
					}
					a.rememberDict(text)
					a.mu.Lock()
					if a.dictRunning {
						a.dictStatus = "已输入，继续说…"
					}
					a.mu.Unlock()
				}
			case <-time.After(150 * time.Millisecond):
			}
		}
		a.mic.Stop()
		a.mu.Lock()
		a.dictLevel = 0
		a.mu.Unlock()
	}()
	return nil
}

func (a *App) stopDictation() {
	a.mu.Lock()
	a.dictRunning = false
	a.dictLevel = 0
	a.dictStatus = "已停止"
	a.mu.Unlock()
	a.mic.Stop()
}

func (a *App) toggleDictation() {
	a.mu.Lock()
	run := a.dictRunning
	a.mu.Unlock()
	if run {
		a.stopDictation()
	} else {
		_ = a.startDictation()
	}
}

func (a *App) rememberDict(s string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.dictRecent = append(a.dictRecent, s)
	if len(a.dictRecent) > 30 {
		a.dictRecent = a.dictRecent[len(a.dictRecent)-30:]
	}
}

func (a *App) startLive(device int, spoken, target string, endSilence float64) {
	a.mu.Lock()
	if a.liveRunning {
		a.mu.Unlock()
		return
	}
	if a.dictRunning {
		a.dictRunning = false
	}
	a.liveRunning = true
	a.liveLang = spoken
	a.liveTarget = target
	a.liveStatus = "正在准备语音模型…"
	s := a.settings
	ctx, cancel := context.WithCancel(context.Background())
	a.liveCancel = cancel
	a.mu.Unlock()

	go func() {
		if err := a.speech.Ensure(s, a.mt.SmallestNeedGB(s)); err != nil {
			a.mu.Lock()
			a.liveRunning = false
			a.liveStatus = err.Error()
			a.mu.Unlock()
			return
		}
		seg := NewSegmenter(endSilence)
		segCh := make(chan []float32, 8)
		seg.OnFinal = func(samples []float32) {
			if len(samples) > 0 {
				select {
				case segCh <- samples:
				default:
				}
			}
		}
		if err := a.mic.Start(device, func(samples []float32) { seg.Feed(samples) }); err != nil {
			a.mu.Lock()
			a.liveRunning = false
			a.liveStatus = err.Error()
			a.mu.Unlock()
			return
		}
		a.mu.Lock()
		a.liveStatus = "正在听，说完一句稍停一下…"
		a.mu.Unlock()
		for {
			select {
			case <-ctx.Done():
				a.mic.Stop()
				return
			case audio := <-segCh:
				t0 := time.Now()
				txt, err := a.speech.Recognize(audio, spoken, "")
				if err != nil || txt == "" || isWhisperJunk(txt) {
					continue
				}
				id := time.Now().UnixNano()
				entry := LiveEntry{
					ID:     id,
					Time:   time.Now().Format("15:04:05"),
					Source: txt,
					Timing: fmt.Sprintf("识别 %.1fs", time.Since(t0).Seconds()),
				}
				a.mu.Lock()
				a.liveEntries = append(a.liveEntries, entry)
				a.mu.Unlock()
				if merr := a.mt.EnsureReady(s, false); merr != nil {
					a.mu.Lock()
					for i := range a.liveEntries {
						if a.liveEntries[i].ID == id {
							a.liveEntries[i].Translation = "（未翻译：" + merr.Error() + "）"
						}
					}
					a.mu.Unlock()
					continue
				}
				tgt := resolveTarget(target, txt)
				var out strings.Builder
				_ = streamChat(ctx, a.mt.Base(), map[string]any{
					"model": "hy-mt3-7b", "stream": true, "max_tokens": 2048,
					"temperature": 0.7, "top_p": 0.6, "top_k": 20, "repeat_penalty": 1.05,
					"messages": []any{map[string]any{"role": "user", "content": buildPrompt(txt, tgt)}},
				}, "", func(piece string) {
					out.WriteString(piece)
					cur := out.String()
					a.mu.Lock()
					for i := range a.liveEntries {
						if a.liveEntries[i].ID == id {
							a.liveEntries[i].Translation = cur
						}
					}
					a.mu.Unlock()
				})
				a.mu.Lock()
				for i := range a.liveEntries {
					if a.liveEntries[i].ID == id {
						a.liveEntries[i].Translation = strings.TrimSpace(out.String())
						a.liveEntries[i].Timing += fmt.Sprintf(" · 整句 %.1fs", time.Since(t0).Seconds())
					}
				}
				a.mu.Unlock()
			}
		}
	}()
}

func (a *App) stopLiveLocked() {
	if a.liveCancel != nil {
		a.liveCancel()
		a.liveCancel = nil
	}
	a.liveRunning = false
	a.liveStatus = "已停止"
}

func (a *App) shutdown() {
	a.stopDictation()
	a.mu.Lock()
	a.stopLiveLocked()
	a.mu.Unlock()
	a.speech.Stop()
	a.mt.Stop()
}

func (a *App) requireToken(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tok := r.Header.Get("X-Plum-Token")
		if tok == "" {
			tok = r.URL.Query().Get("token")
		}
		if tok != a.sessionTok {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		next(w, r)
	}
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	_ = json.NewEncoder(w).Encode(v)
}

func (a *App) routes() http.Handler {
	mux := http.NewServeMux()
	sub, _ := fs.Sub(uiFS, "assets/ui")
	fileServer := http.FileServer(http.FS(sub))
	mux.Handle("/", fileServer)

	mux.HandleFunc("/api/state", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		a.mu.Lock()
		s := a.settings
		ms := a.models.Snapshot(&s)
		resp := map[string]any{
			"version":     appVersion,
			"platform":    runtime.GOOS + "/" + runtime.GOARCH,
			"settings":    s,
			"hasToken":    credGet(credTarget) != "",
			"models":      ms,
			"mt":          a.mt.Status(),
			"speech":      a.speech.Status(),
			"devices":     listInputDevices(),
			"languages":   languages,
			"spokenLangs": spokenLanguages,
			"dict": map[string]any{
				"running":   a.dictRunning,
				"status":    a.dictStatus,
				"level":     a.dictLevel,
				"recent":    a.dictRecent,
				"targetApp": frontWindowTitle(),
			},
			"live": map[string]any{
				"running": a.liveRunning,
				"status":  a.liveStatus,
				"entries": a.liveEntries,
			},
		}
		a.mu.Unlock()
		writeJSON(w, resp)
	}))

	mux.HandleFunc("/api/settings", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		var in Settings
		if err := json.NewDecoder(r.Body).Decode(&in); err != nil {
			http.Error(w, err.Error(), 400)
			return
		}
		a.mu.Lock()
		if in.ModelsDir != "" {
			a.settings.ModelsDir = in.ModelsDir
		}
		if in.ModelQuant == "q4" || in.ModelQuant == "q8" {
			a.settings.ModelQuant = in.ModelQuant
		}
		if in.ASREngine != "" {
			a.settings.ASREngine = in.ASREngine
		}
		if in.DictLanguage != "" {
			a.settings.DictLanguage = in.DictLanguage
		}
		if in.DictOutput != "" {
			a.settings.DictOutput = in.DictOutput
		}
		a.settings.DictSimplified = in.DictSimplified
		a.settings.DictDevice = in.DictDevice
		if in.EndSilence > 0 {
			a.settings.EndSilence = in.EndSilence
		}
		a.settings.ProofURL = in.ProofURL
		a.settings.ProofModel = in.ProofModel
		_ = saveSettings(a.settings)
		s := a.settings
		a.mu.Unlock()
		writeJSON(w, map[string]any{"ok": true, "settings": s})
	}))

	mux.HandleFunc("/api/dict/toggle", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		a.toggleDictation()
		writeJSON(w, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/api/dict/clear", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		a.mu.Lock()
		a.dictRecent = nil
		a.mu.Unlock()
		writeJSON(w, map[string]any{"ok": true})
	}))

	mux.HandleFunc("/api/live/start", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Device     int     `json:"device"`
			Spoken     string  `json:"spoken"`
			Target     string  `json:"target"`
			EndSilence float64 `json:"endSilence"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		if body.Spoken == "" {
			body.Spoken = "auto"
		}
		if body.Target == "" {
			body.Target = "auto"
		}
		if body.EndSilence <= 0 {
			body.EndSilence = 0.45
		}
		a.startLive(body.Device, body.Spoken, body.Target, body.EndSilence)
		writeJSON(w, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/api/live/stop", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		a.mu.Lock()
		a.stopLiveLocked()
		a.mu.Unlock()
		a.mic.Stop()
		writeJSON(w, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/api/live/clear", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		a.mu.Lock()
		a.liveEntries = nil
		a.mu.Unlock()
		writeJSON(w, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/api/live/save", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		a.mu.Lock()
		entries := append([]LiveEntry(nil), a.liveEntries...)
		a.mu.Unlock()
		if len(entries) == 0 {
			writeJSON(w, map[string]any{"ok": false, "error": "没有可保存的记录"})
			return
		}
		dir := recordDir()
		_ = os.MkdirAll(dir, 0755)
		p := filepath.Join(dir, "同传_"+time.Now().Format("2006-01-02_1504")+".md")
		var b strings.Builder
		b.WriteString("# 实时语音翻译记录 " + time.Now().Format("2006-01-02 15:04") + "\n\n")
		for _, e := range entries {
			fmt.Fprintf(&b, "[%s] %s\n%s\n\n", e.Time, e.Source, e.Translation)
		}
		if err := os.WriteFile(p, []byte(b.String()), 0644); err != nil {
			writeJSON(w, map[string]any{"ok": false, "error": err.Error()})
			return
		}
		writeJSON(w, map[string]any{"ok": true, "path": p})
	}))

	mux.HandleFunc("/api/translate", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Text   string `json:"text"`
			Target string `json:"target"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			http.Error(w, err.Error(), 400)
			return
		}
		a.mu.Lock()
		s := a.settings
		a.mu.Unlock()
		w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
		w.Header().Set("Cache-Control", "no-cache")
		fl, _ := w.(http.Flusher)
		send := func(kind, data string) {
			b, _ := json.Marshal(map[string]string{"type": kind, "data": data})
			fmt.Fprintf(w, "data: %s\n\n", b)
			if fl != nil {
				fl.Flush()
			}
		}
		send("status", "正在加载翻译模型…")
		if err := a.mt.EnsureReady(s, false); err != nil {
			send("error", err.Error())
			return
		}
		tgt := resolveTarget(body.Target, body.Text)
		send("status", "翻译中…")
		err := streamChat(r.Context(), a.mt.Base(), map[string]any{
			"model": "hy-mt3-7b", "stream": true, "max_tokens": 4096,
			"temperature": 0.7, "top_p": 0.6, "top_k": 20, "repeat_penalty": 1.05,
			"messages": []any{map[string]any{"role": "user", "content": buildPrompt(body.Text, tgt)}},
		}, "", func(piece string) { send("chunk", piece) })
		if err != nil {
			send("error", err.Error())
			return
		}
		send("done", tgt.ZH)
	}))

	mux.HandleFunc("/api/models/download", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		a.mu.Lock()
		s := a.settings
		a.mu.Unlock()
		a.models.Start(s)
		writeJSON(w, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/api/models/cancel", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		a.models.Cancel()
		writeJSON(w, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/api/engines/install", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Backend string `json:"backend"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		a.mu.Lock()
		dir := a.settings.ModelsDir
		a.mu.Unlock()
		a.models.InstallEngines(dir, body.Backend)
		writeJSON(w, map[string]any{"ok": true})
	}))

	mux.HandleFunc("/api/proof/check", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			URL   string `json:"url"`
			Token string `json:"token"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		if body.Token != "" {
			_ = credSet(credTarget, body.Token)
		}
		tok := credGet(credTarget)
		a.mu.Lock()
		a.settings.ProofURL = body.URL
		_ = saveSettings(a.settings)
		a.mu.Unlock()
		base, ids, err := checkProofModels(body.URL, tok)
		if err != nil {
			writeJSON(w, map[string]any{"ok": false, "message": err.Error(), "models": []string{}})
			return
		}
		a.mu.Lock()
		if len(ids) > 0 && a.settings.ProofModel == "" {
			a.settings.ProofModel = ids[0]
			_ = saveSettings(a.settings)
		}
		a.mu.Unlock()
		writeJSON(w, map[string]any{"ok": true, "base": base, "models": ids, "message": fmt.Sprintf("已连接 · %d 个模型", len(ids))})
	}))

	mux.HandleFunc("/api/proof/run", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			URL   string `json:"url"`
			Model string `json:"model"`
			Text  string `json:"text"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			http.Error(w, err.Error(), 400)
			return
		}
		tok := credGet(credTarget)
		base, err := normalizePrivateBase(body.URL)
		if err != nil {
			writeJSON(w, map[string]any{"ok": false, "error": err.Error()})
			return
		}
		parts := chunkText(body.Text, 1200)
		var out strings.Builder
		for _, p := range parts {
			res, perr := proofreadChunk(r.Context(), base, body.Model, tok, p)
			if perr != nil {
				writeJSON(w, map[string]any{"ok": false, "error": perr.Error()})
				return
			}
			out.WriteString(res)
		}
		corrected := out.String()
		spans, changes := charDiff(body.Text, corrected)
		writeJSON(w, map[string]any{"ok": true, "result": corrected, "changes": changes, "diff": spans})
	}))

	mux.HandleFunc("/api/proof/export-docx", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Text string `json:"text"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		data, err := buildDocx(body.Text)
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		w.Header().Set("Content-Type", "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
		w.Header().Set("Content-Disposition", `attachment; filename="proofread.docx"`)
		_, _ = w.Write(data)
	}))

	mux.HandleFunc("/api/proof/import-docx", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		if err := r.ParseMultipartForm(32 << 20); err != nil {
			http.Error(w, err.Error(), 400)
			return
		}
		f, hdr, err := r.FormFile("file")
		if err != nil {
			http.Error(w, err.Error(), 400)
			return
		}
		defer f.Close()
		tmp, err := os.CreateTemp("", "plum-*.docx")
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		tmpPath := tmp.Name()
		defer os.Remove(tmpPath)
		buf := make([]byte, 32*1024)
		for {
			n, rerr := f.Read(buf)
			if n > 0 {
				_, _ = tmp.Write(buf[:n])
			}
			if rerr != nil {
				break
			}
		}
		tmp.Close()
		ext := strings.ToLower(filepath.Ext(hdr.Filename))
		var text string
		if ext == ".docx" {
			text, err = readDocx(tmpPath)
		} else {
			raw, rerr := os.ReadFile(tmpPath)
			text, err = string(raw), rerr
		}
		if err != nil {
			writeJSON(w, map[string]any{"ok": false, "error": err.Error()})
			return
		}
		writeJSON(w, map[string]any{"ok": true, "name": hdr.Filename, "text": text})
	}))

	mux.HandleFunc("/api/pill/open", a.requireToken(func(w http.ResponseWriter, r *http.Request) {
		_ = openBrowserApp(a.uiURL(true), true)
		writeJSON(w, map[string]any{"ok": true})
	}))

	return mux
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}

func main() {
	selfTest := flag.Bool("self-test", false, "run non-GUI platform probes and print JSON")
	noOpen := flag.Bool("no-open", false, "do not launch browser UI automatically")
	headless := flag.Bool("headless", false, "run without system tray loop")
	port := flag.Int("port", 0, "HTTP listen port on 127.0.0.1 (0 = auto)")
	flag.Parse()

	app := newApp()
	if *selfTest {
		ms := app.models.Snapshot(&app.settings)
		rep := map[string]any{
			"ok":       true,
			"app":      "PlumTranslate",
			"version":  appVersion,
			"platform": runtime.GOOS + "/" + runtime.GOARCH,
			"ramGB":    ms.AvailableRAMGB,
			"diskGB":   ms.FreeDiskGB,
			"drives":   ms.Drives,
			"devices":  listInputDevices(),
			"llamaExe": ms.LlamaExe,
			"whispExe": ms.WhisperExe,
			"models":   ms.Installed,
		}
		b, _ := json.MarshalIndent(rep, "", "  ")
		fmt.Println(string(b))
		return
	}

	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", *port))
	if err != nil {
		fmt.Fprintln(os.Stderr, "listen:", err)
		os.Exit(1)
	}
	app.listenPort = ln.Addr().(*net.TCPAddr).Port
	srv := &http.Server{Handler: app.routes()}
	go func() {
		_ = srv.Serve(ln)
	}()

	// Idle model unload housekeeper
	go func() {
		for range time.Tick(time.Minute) {
			app.mu.Lock()
			busy := app.dictRunning || app.liveRunning
			idle := app.settings.IdleMinutes
			app.mu.Unlock()
			app.mt.UnloadIfIdle(busy, idle)
			app.speech.UnloadIfIdle(busy, idle)
		}
	}()

	if !*noOpen {
		_ = openBrowserApp(app.uiURL(false), false)
	}
	if *headless {
		fmt.Println(app.uiURL(false))
		select {}
	}
	runTrayAndHotkey(
		func() { _ = openBrowserApp(app.uiURL(false), false) },
		func() { _ = openBrowserApp(app.uiURL(true), true) },
		func() { app.toggleDictation() },
		func() { app.shutdown(); _ = srv.Close() },
	)
	app.shutdown()
	_ = srv.Close()
}
