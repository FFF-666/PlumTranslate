package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// Settings persists user preferences in %APPDATA%\PlumTranslate\settings.json.
type Settings struct {
	ModelsDir      string  `json:"modelsDir"`
	ModelQuant     string  `json:"modelQuant"`     // "q4" | "q8"
	ASREngine      string  `json:"asrEngine"`      // "auto" | "qwen" | "whisper"
	DictLanguage   string  `json:"dictLanguage"`   // "auto" | "zh" | "en"
	DictOutput     string  `json:"dictOutput"`     // "original" | "toEnglish" | "toChinese"
	DictSimplified bool    `json:"dictSimplified"` // convert Traditional→Simplified
	DictDevice     int     `json:"dictDevice"`     // -1 = default waveIn device
	EndSilence     float64 `json:"endSilence"`     // seconds
	IdleMinutes    float64 `json:"idleMinutes"`    // 0 = keep loaded
	ProofURL       string  `json:"proofURL"`
	ProofModel     string  `json:"proofModel"`
}

const credTarget = "PlumTranslate.ProofreadToken"

func defaultModelsDir() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "models")
}

func settingsPath() string {
	if base := os.Getenv("APPDATA"); base != "" {
		return filepath.Join(base, "PlumTranslate", "settings.json")
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".plumtranslate", "settings.json")
}

func logDir() string {
	if base := os.Getenv("LOCALAPPDATA"); base != "" {
		return filepath.Join(base, "PlumTranslate", "logs")
	}
	return filepath.Join(os.TempDir(), "PlumTranslate", "logs")
}

func recordDir() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Documents", "梅花转译记录")
}

func loadSettings() Settings {
	s := Settings{
		ModelsDir:      defaultModelsDir(),
		ModelQuant:     "q4",
		ASREngine:      "auto",
		DictLanguage:   "auto",
		DictOutput:     "original",
		DictSimplified: true,
		DictDevice:     -1,
		EndSilence:     0.45,
		IdleMinutes:    10,
	}
	data, err := os.ReadFile(settingsPath())
	if err == nil {
		_ = json.Unmarshal(data, &s)
	}
	if s.ModelsDir == "" {
		s.ModelsDir = defaultModelsDir()
	}
	if s.ModelQuant != "q8" {
		s.ModelQuant = "q4"
	}
	if s.EndSilence <= 0 {
		s.EndSilence = 0.45
	}
	return s
}

func saveSettings(s Settings) error {
	p := settingsPath()
	if err := os.MkdirAll(filepath.Dir(p), 0755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(p, data, 0644)
}

var localHTTP = &http.Client{
	Transport: &http.Transport{
		Proxy: nil, // Never route 127.0.0.1 / LAN traffic through a system proxy.
	},
	Timeout: 600 * time.Second,
}

func checkHealthy(port int, path string) bool {
	ctx, cancel := context.WithTimeout(context.Background(), 1500*time.Millisecond)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, fmt.Sprintf("http://127.0.0.1:%d%s", port, path), nil)
	if err != nil {
		return false
	}
	resp, err := localHTTP.Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return false
	}
	if path == "/health" {
		b, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		return strings.Contains(string(b), "ok")
	}
	return true
}

func startHiddenProc(exe string, args []string, logName string) (*exec.Cmd, error) {
	_ = os.MkdirAll(logDir(), 0755)
	logPath := filepath.Join(logDir(), logName)
	lf, err := os.OpenFile(logPath, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0644)
	if err != nil {
		return nil, err
	}
	cmd := exec.Command(exe, args...)
	cmd.Dir = filepath.Dir(exe)
	cmd.Stdout = lf
	cmd.Stderr = lf
	setHiddenProc(cmd)
	if err := cmd.Start(); err != nil {
		lf.Close()
		return nil, err
	}
	go func() {
		_ = cmd.Wait()
		lf.Close()
	}()
	return cmd, nil
}

// MTModel describes one Hy-MT3 model option.
type MTModel struct {
	Path   string
	Label  string
	Ctx    string
	NeedGB float64
}

func installedMTModels(s Settings) []MTModel {
	all := []MTModel{
		{Path: filepath.Join(s.ModelsDir, "hy-mt3", "Hy-MT3-7B-Q8_0.gguf"), Label: "Q8", Ctx: "8192", NeedGB: 10.5},
		{Path: filepath.Join(s.ModelsDir, "hy-mt3", "Hy-MT3-7B-Q4_K_M.gguf"), Label: "Q4", Ctx: "4096", NeedGB: 6.5},
	}
	var out []MTModel
	for _, m := range all {
		if fileExists(m.Path) {
			out = append(out, m)
		}
	}
	return out
}

// TranslationEngine manages llama-server.exe for Hy-MT3-7B.
type TranslationEngine struct {
	mu        sync.Mutex
	state     string // "idle" | "starting" | "ready" | "failed"
	label     string
	message   string
	lowMemory bool
	port      int
	cmd       *exec.Cmd
	lastUsed  time.Time
}

func NewTranslationEngine() *TranslationEngine {
	return &TranslationEngine{state: "idle", port: 18080, lastUsed: time.Now()}
}

func (e *TranslationEngine) Base() string {
	e.mu.Lock()
	defer e.mu.Unlock()
	return fmt.Sprintf("http://127.0.0.1:%d", e.port)
}

func (e *TranslationEngine) Status() map[string]any {
	e.mu.Lock()
	defer e.mu.Unlock()
	return map[string]any{
		"state":     e.state,
		"label":     e.label,
		"message":   e.message,
		"lowMemory": e.lowMemory,
		"port":      e.port,
	}
}

func (e *TranslationEngine) Touch() {
	e.mu.Lock()
	e.lastUsed = time.Now()
	e.mu.Unlock()
}

func (e *TranslationEngine) SmallestNeedGB(s Settings) float64 {
	ms := installedMTModels(s)
	if len(ms) == 0 {
		return 0
	}
	min := ms[0].NeedGB
	for _, m := range ms[1:] {
		if m.NeedGB < min {
			min = m.NeedGB
		}
	}
	return min
}

func (e *TranslationEngine) EnsureReady(s Settings, force bool) error {
	e.mu.Lock()
	e.lastUsed = time.Now()
	if e.state == "ready" && checkHealthy(e.port, "/health") {
		e.mu.Unlock()
		return nil
	}
	if e.state == "starting" {
		e.mu.Unlock()
		for i := 0; i < 240; i++ {
			time.Sleep(500 * time.Millisecond)
			e.mu.Lock()
			st, msg := e.state, e.message
			e.mu.Unlock()
			if st == "ready" {
				return nil
			}
			if st == "failed" {
				return errors.New(msg)
			}
		}
		return errors.New("模型加载超时")
	}
	e.state = "starting"
	e.message = ""
	e.lowMemory = false
	e.mu.Unlock()

	fail := func(msg string, lowMem bool) error {
		e.mu.Lock()
		e.state = "failed"
		e.message = msg
		e.lowMemory = lowMem
		e.mu.Unlock()
		return errors.New(msg)
	}

	present := installedMTModels(s)
	if len(present) == 0 {
		return fail("找不到翻译模型，请先在「本机模型」页下载", false)
	}
	for _, p := range []int{18080, 8081} {
		if checkHealthy(p, "/health") {
			e.mu.Lock()
			e.port = p
			e.label = "Hy-MT3-7B " + present[0].Label
			e.state = "ready"
			e.mu.Unlock()
			return nil
		}
	}
	free := availableMemoryGB()
	var chosen *MTModel
	if force {
		chosen = &present[0]
	} else {
		for i := range present {
			if free >= present[i].NeedGB {
				chosen = &present[i]
				break
			}
		}
	}
	if chosen == nil {
		return fail(fmt.Sprintf("内存不够：现在约 %.1f GB 可用，翻译模型需要 %.1f GB", free, present[len(present)-1].NeedGB), true)
	}
	exe := findExecutable(s.ModelsDir, "llama", "llama-server.exe")
	if exe == "" {
		return fail("找不到 llama-server.exe，请先在「本机模型」页下载运行引擎", false)
	}
	args := []string{
		"-m", chosen.Path, "--alias", "hy-mt3-7b",
		"--host", "127.0.0.1", "--port", "18080",
		"-ngl", "99", "-c", chosen.Ctx, "-np", "1", "-fa", "on", "--jinja",
		"--temp", "0.7", "--top-p", "0.6", "--top-k", "20", "--repeat-penalty", "1.05",
	}
	cmd, err := startHiddenProc(exe, args, "server.log")
	if err != nil {
		return fail("模型启动失败："+err.Error(), false)
	}
	e.mu.Lock()
	e.cmd = cmd
	e.port = 18080
	e.label = "Hy-MT3-7B " + chosen.Label
	e.mu.Unlock()

	for i := 0; i < 240; i++ {
		if checkHealthy(18080, "/health") {
			e.mu.Lock()
			e.state = "ready"
			e.mu.Unlock()
			return nil
		}
		if cmd.ProcessState != nil && cmd.ProcessState.Exited() {
			return fail("模型进程已退出，请查看日志："+filepath.Join(logDir(), "server.log"), false)
		}
		time.Sleep(500 * time.Millisecond)
	}
	return fail("模型加载超时，请查看日志："+filepath.Join(logDir(), "server.log"), false)
}

func (e *TranslationEngine) Stop() {
	e.mu.Lock()
	cmd := e.cmd
	e.cmd = nil
	if e.state == "ready" || e.state == "starting" {
		e.state = "idle"
	}
	e.mu.Unlock()
	if cmd != nil && cmd.Process != nil {
		_ = cmd.Process.Kill()
	}
}

func (e *TranslationEngine) UnloadIfIdle(busy bool, idleMinutes float64) {
	if busy || idleMinutes <= 0 {
		return
	}
	e.mu.Lock()
	should := e.state == "ready" && e.cmd != nil && time.Since(e.lastUsed) > time.Duration(idleMinutes*float64(time.Minute))
	e.mu.Unlock()
	if should {
		e.Stop()
	}
}

// SpeechEngine manages Qwen3-ASR (llama-server.exe:18091) or Whisper (whisper-server.exe:18090).
type SpeechEngine struct {
	mu       sync.Mutex
	ready    bool
	backend  string // "" | "qwen" | "whisper"
	note     string
	cmd      *exec.Cmd
	lastUsed time.Time
}

func NewSpeechEngine() *SpeechEngine {
	return &SpeechEngine{lastUsed: time.Now()}
}

func (sp *SpeechEngine) Status() map[string]any {
	sp.mu.Lock()
	defer sp.mu.Unlock()
	lbl := "按需加载"
	if sp.ready {
		if sp.backend == "qwen" {
			lbl = "Qwen3-ASR"
		} else {
			lbl = "Whisper"
		}
	}
	return map[string]any{
		"ready":   sp.ready,
		"backend": sp.backend,
		"label":   lbl,
		"note":    sp.note,
	}
}

func (sp *SpeechEngine) Ensure(s Settings, alsoNeedGB float64) error {
	sp.mu.Lock()
	sp.lastUsed = time.Now()
	choice := s.ASREngine
	if choice == "" {
		choice = "auto"
	}
	qwenUp := checkHealthy(18091, "/health")
	want := "whisper"
	note := ""
	switch choice {
	case "whisper":
		want = "whisper"
	case "qwen":
		if !s.asrInstalled() {
			sp.mu.Unlock()
			return errors.New("找不到 Qwen3-ASR 模型，请先在「本机模型」页下载")
		}
		want = "qwen"
	default:
		if s.asrInstalled() {
			free := availableMemoryGB()
			if qwenUp || free >= 3.5+alsoNeedGB {
				want = "qwen"
			} else {
				want = "whisper"
				if alsoNeedGB > 0 {
					note = fmt.Sprintf("内存约 %.1f GB，放不下 Qwen3-ASR 和翻译模型，本次使用 Whisper", free)
				} else {
					note = fmt.Sprintf("内存紧张（约 %.1f GB 可用），本次使用 Whisper", free)
				}
			}
		}
	}
	sp.note = note
	if sp.ready && sp.backend == want {
		sp.mu.Unlock()
		return nil
	}
	old := sp.cmd
	sp.cmd = nil
	sp.ready = false
	sp.backend = ""
	sp.mu.Unlock()
	if old != nil && old.Process != nil {
		_ = old.Process.Kill()
	}

	if want == "qwen" {
		exe := findExecutable(s.ModelsDir, "llama", "llama-server.exe")
		if exe == "" {
			return errors.New("找不到 llama-server.exe，请先在「本机模型」页下载运行引擎")
		}
		if !checkHealthy(18091, "/health") {
			if free := availableMemoryGB(); free < 3.5 {
				return fmt.Errorf("内存不够：现在约 %.1f GB 可用，Qwen3-ASR 需要约 3.5 GB", free)
			}
			args := []string{
				"-m", s.qwenAsset().Path, "--mmproj", s.qwenProjectorAsset().Path,
				"--host", "127.0.0.1", "--port", "18091",
				"-ngl", "99", "-c", "1024", "-b", "512", "-ub", "512", "-np", "1", "--temp", "0", "--no-webui",
			}
			cmd, err := startHiddenProc(exe, args, "qwen-asr.log")
			if err != nil {
				return err
			}
			sp.mu.Lock()
			sp.cmd = cmd
			sp.mu.Unlock()
			if err := waitPort(18091, "/health", cmd, "qwen-asr.log"); err != nil {
				return err
			}
		}
		sp.mu.Lock()
		sp.ready = true
		sp.backend = "qwen"
		sp.mu.Unlock()
		return nil
	}

	exe := findExecutable(s.ModelsDir, "whisper", "whisper-server.exe")
	if exe == "" {
		return errors.New("找不到 whisper-server.exe，请先在「本机模型」页下载运行引擎")
	}
	if !s.whisperAsset().Exists {
		return errors.New("找不到 Whisper 模型，请先在「本机模型」页下载")
	}
	if !checkHealthy(18090, "/") {
		if free := availableMemoryGB(); free < 1.5 {
			return fmt.Errorf("内存不够：现在约 %.1f GB 可用，Whisper 需要约 1.5 GB", free)
		}
		args := []string{
			"-m", s.whisperAsset().Path, "--host", "127.0.0.1", "--port", "18090", "-t", "4", "-nf", "-l", "auto",
		}
		cmd, err := startHiddenProc(exe, args, "whisper.log")
		if err != nil {
			return err
		}
		sp.mu.Lock()
		sp.cmd = cmd
		sp.mu.Unlock()
		if err := waitPort(18090, "/", cmd, "whisper.log"); err != nil {
			return err
		}
	}
	sp.mu.Lock()
	sp.ready = true
	sp.backend = "whisper"
	sp.mu.Unlock()
	return nil
}

func waitPort(port int, path string, cmd *exec.Cmd, logName string) error {
	for i := 0; i < 240; i++ {
		if checkHealthy(port, path) {
			return nil
		}
		if cmd.ProcessState != nil && cmd.ProcessState.Exited() {
			return fmt.Errorf("语音识别进程已退出，请查看日志：%s", filepath.Join(logDir(), logName))
		}
		time.Sleep(250 * time.Millisecond)
	}
	return fmt.Errorf("语音模型加载超时，请查看日志：%s", filepath.Join(logDir(), logName))
}

func (sp *SpeechEngine) Recognize(samples []float32, language, prompt string) (string, error) {
	sp.mu.Lock()
	sp.lastUsed = time.Now()
	backend := sp.backend
	sp.mu.Unlock()

	if backend == "qwen" {
		return transcribeQwen(samples)
	}
	secs := float64(len(samples)) / 16000.0
	ctx := whisperBucket(secs)
	txt, err := transcribeWhisper(samples, language, ctx, prompt)
	if err != nil {
		return "", err
	}
	if speechTooLong(txt, secs) {
		for _, w := range whisperBuckets {
			if w >= ctx*2 {
				if again, aerr := transcribeWhisper(samples, language, w, prompt); aerr == nil && len(again) < len(txt) {
					return again, nil
				}
				break
			}
		}
	}
	return txt, nil
}

func transcribeWhisper(samples []float32, language string, ctx int, prompt string) (string, error) {
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	_ = mw.WriteField("response_format", "json")
	_ = mw.WriteField("temperature", "0.0")
	_ = mw.WriteField("temperature_inc", "0.0")
	_ = mw.WriteField("language", language)
	_ = mw.WriteField("audio_ctx", fmt.Sprintf("%d", ctx))
	if prompt != "" {
		_ = mw.WriteField("prompt", prompt)
	}
	fw, err := mw.CreateFormFile("file", "a.wav")
	if err != nil {
		return "", err
	}
	_, _ = fw.Write(encodeWAV(samples))
	_ = mw.Close()

	req, err := http.NewRequest(http.MethodPost, "http://127.0.0.1:18090/inference", &body)
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", mw.FormDataContentType())
	resp, err := localHTTP.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	var obj struct {
		Text string `json:"text"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&obj); err != nil {
		return "", err
	}
	var joined strings.Builder
	var lastRune rune
	for _, line := range strings.Split(obj.Text, "\n") {
		t := strings.TrimSpace(line)
		if t == "" {
			continue
		}
		first := []rune(t)[0]
		if joined.Len() > 0 && !(isCJK(lastRune) && isCJK(first)) {
			joined.WriteByte(' ')
		}
		joined.WriteString(t)
		rs := []rune(t)
		lastRune = rs[len(rs)-1]
	}
	return collapseRepeats(joined.String()), nil
}

func transcribeQwen(samples []float32) (string, error) {
	secs := float64(len(samples)) / 16000.0
	b64 := base64.StdEncoding.EncodeToString(encodeWAV(samples))
	payload := map[string]any{
		"messages": []any{
			map[string]any{
				"role": "user",
				"content": []any{
					map[string]any{
						"type":        "input_audio",
						"input_audio": map[string]any{"data": b64, "format": "wav"},
					},
				},
			},
		},
		"temperature": 0,
		"max_tokens":  int(secs*12) + 32,
	}
	raw, _ := json.Marshal(payload)
	req, err := http.NewRequest(http.MethodPost, "http://127.0.0.1:18091/v1/chat/completions", bytes.NewReader(raw))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := localHTTP.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	var obj struct {
		Choices []struct {
			Message struct {
				Content string `json:"content"`
			} `json:"message"`
		} `json:"choices"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&obj); err != nil {
		return "", err
	}
	if len(obj.Choices) == 0 {
		return "", nil
	}
	msg := obj.Choices[0].Message.Content
	if idx := strings.LastIndex(msg, "<asr_text>"); idx >= 0 {
		msg = msg[idx+len("<asr_text>"):]
	}
	return collapseRepeats(strings.TrimSpace(msg)), nil
}

func (sp *SpeechEngine) Stop() {
	sp.mu.Lock()
	cmd := sp.cmd
	sp.cmd = nil
	sp.ready = false
	sp.backend = ""
	sp.mu.Unlock()
	if cmd != nil && cmd.Process != nil {
		_ = cmd.Process.Kill()
	}
}

func (sp *SpeechEngine) UnloadIfIdle(busy bool, idleMinutes float64) {
	if busy || idleMinutes <= 0 {
		return
	}
	sp.mu.Lock()
	should := sp.ready && sp.cmd != nil && time.Since(sp.lastUsed) > time.Duration(idleMinutes*float64(time.Minute))
	sp.mu.Unlock()
	if should {
		sp.Stop()
	}
}

// streamChat sends an OpenAI-compatible SSE request and streams delta content pieces.
func streamChat(ctx context.Context, base string, body map[string]any, token string, onPiece func(string)) error {
	raw, err := json.Marshal(body)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, base+"/v1/chat/completions", bytes.NewReader(raw))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := localHTTP.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("服务返回 %d", resp.StatusCode)
	}
	sc := bufio.NewScanner(resp.Body)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for sc.Scan() {
		line := sc.Text()
		if !strings.HasPrefix(line, "data: ") {
			continue
		}
		payload := strings.TrimPrefix(line, "data: ")
		if payload == "[DONE]" {
			break
		}
		var obj struct {
			Choices []struct {
				Delta struct {
					Content string `json:"content"`
				} `json:"delta"`
			} `json:"choices"`
		}
		if err := json.Unmarshal([]byte(payload), &obj); err != nil || len(obj.Choices) == 0 {
			continue
		}
		if piece := obj.Choices[0].Delta.Content; piece != "" {
			onPiece(piece)
		}
	}
	return sc.Err()
}

func normalizePrivateBase(rawURL string) (string, error) {
	s := strings.TrimSpace(rawURL)
	for strings.HasSuffix(s, "/") {
		s = strings.TrimSuffix(s, "/")
	}
	s = strings.TrimSuffix(s, "/v1")
	u, err := url.Parse(s)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" {
		return "", errors.New("请填写合法的局域网服务地址，例如 http://192.168.1.20:8080")
	}
	if !isPrivateHost(u.Hostname()) {
		return "", errors.New("只能连接本机或局域网私网地址，外网地址一律拒绝")
	}
	return s, nil
}

func checkProofModels(rawURL, token string) (string, []string, error) {
	base, err := normalizePrivateBase(rawURL)
	if err != nil {
		return "", nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, base+"/v1/models", nil)
	if err != nil {
		return base, nil, err
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := localHTTP.Do(req)
	if err != nil {
		return base, nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == 401 {
		return base, nil, errors.New("需要访问令牌（或令牌不正确）")
	}
	if resp.StatusCode != 200 {
		return base, nil, fmt.Errorf("服务返回 %d", resp.StatusCode)
	}
	var obj struct {
		Data []struct {
			ID string `json:"id"`
		} `json:"data"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&obj); err != nil {
		return base, nil, err
	}
	var ids []string
	for _, d := range obj.Data {
		if d.ID != "" {
			ids = append(ids, d.ID)
		}
	}
	return base, ids, nil
}

const proofreadSystemPrompt = "你是严谨的中英文校对编辑。只改正明确的错误：错别字、同音字误用、漏字多字、语法错误、标点误用、中英文混排的空格与全半角、明显的用词不当。\n不要润色、不要改写句式、不要改变原意、语气和专业术语，不要增删内容，保留原有换行和段落。\n只输出改正后的全文，不要任何解释、标题、引号或代码块。没有错误就原样输出。"

func proofreadChunk(ctx context.Context, base, model, token, text string) (string, error) {
	maxTok := len([]rune(text))*2 + 128
	if maxTok < 256 {
		maxTok = 256
	}
	body := map[string]any{
		"stream":               true,
		"temperature":          0.1,
		"top_p":                0.9,
		"max_tokens":           maxTok,
		"chat_template_kwargs": map[string]any{"enable_thinking": false},
		"messages": []any{
			map[string]any{"role": "system", "content": proofreadSystemPrompt},
			map[string]any{"role": "user", "content": "请校对下面的文字：\n\n" + text},
		},
	}
	if model != "" {
		body["model"] = model
	}
	var out strings.Builder
	err := streamChat(ctx, base, body, token, func(p string) { out.WriteString(p) })
	if err != nil {
		return text, err
	}
	return tidyProofread(out.String(), text), nil
}
