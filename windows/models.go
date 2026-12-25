package main

import (
	"archive/zip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

// ModelAsset mirrors app/ModelSetup.swift and deploy/setup.sh (exact same SHA-256 checksums).
type ModelAsset struct {
	ID       string `json:"id"`
	Title    string `json:"title"`
	Note     string `json:"note"`
	RelPath  string `json:"relPath"`
	Path     string `json:"path"`
	SHA256   string `json:"sha256"`
	Bytes    int64  `json:"bytes"`
	SizeText string `json:"sizeText"`
	Remote   string `json:"remote"`
	Exists   bool   `json:"exists"`
}

func formatSize(b int64) string {
	gb := float64(b) / 1_073_741_824.0
	if gb >= 0.95 {
		return fmt.Sprintf("%.1f GB", gb)
	}
	return fmt.Sprintf("%.0f MB", float64(b)/1_048_576.0)
}

func (s *Settings) qwenAsset() ModelAsset {
	rel := filepath.Join("qwen3-asr", "Qwen3-ASR-1.7B-Q8_0.gguf")
	p := filepath.Join(s.ModelsDir, rel)
	return ModelAsset{
		ID: "qwen-asr", Title: "Qwen3-ASR-1.7B", Note: "语音识别 · 中文更准",
		RelPath: rel, Path: p,
		SHA256: "cd5f5ce9d7c9c03ff47d54d7f2726e63a39e61e3001640c5d08b6e4d3aed1e6d",
		Bytes: 2_165_035_232, SizeText: formatSize(2_165_035_232),
		Remote: "ggml-org/Qwen3-ASR-1.7B-GGUF/resolve/main/Qwen3-ASR-1.7B-Q8_0.gguf",
		Exists: fileExists(p),
	}
}

func (s *Settings) qwenProjectorAsset() ModelAsset {
	rel := filepath.Join("qwen3-asr", "mmproj-Qwen3-ASR-1.7B-Q8_0.gguf")
	p := filepath.Join(s.ModelsDir, rel)
	return ModelAsset{
		ID: "qwen-mmproj", Title: "Qwen3-ASR 音频编码器", Note: "语音识别 · Qwen3-ASR 配套",
		RelPath: rel, Path: p,
		SHA256: "24eaf9a96fa94fe36ed0c1de68d44cccdb3f2229ee614e5b1b5bab951bc37883",
		Bytes: 355_709_376, SizeText: formatSize(355_709_376),
		Remote: "ggml-org/Qwen3-ASR-1.7B-GGUF/resolve/main/mmproj-Qwen3-ASR-1.7B-Q8_0.gguf",
		Exists: fileExists(p),
	}
}

func (s *Settings) whisperAsset() ModelAsset {
	rel := filepath.Join("whisper", "ggml-large-v3-turbo-q5_0.bin")
	p := filepath.Join(s.ModelsDir, rel)
	return ModelAsset{
		ID: "whisper", Title: "Whisper large-v3-turbo", Note: "语音识别 · 备用，更省内存",
		RelPath: rel, Path: p,
		SHA256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",
		Bytes: 574_041_195, SizeText: formatSize(574_041_195),
		Remote: "ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin",
		Exists: fileExists(p),
	}
}

func (s *Settings) mtAsset(q string) ModelAsset {
	if q == "q8" {
		rel := filepath.Join("hy-mt3", "Hy-MT3-7B-Q8_0.gguf")
		p := filepath.Join(s.ModelsDir, rel)
		return ModelAsset{
			ID: "mt-q8", Title: "Hy-MT3-7B Q8_0", Note: "翻译模型 · 质量更高，约 8.1 GB",
			RelPath: rel, Path: p,
			SHA256: "f116ef733c802630375183ba5f6c8f92506f2d354ed708f5b2b9efb7cf621849",
			Bytes: 8_725_748_608, SizeText: formatSize(8_725_748_608),
			Remote: "tencent/Hy-MT3-7B-GGUF/resolve/main/Hy-MT3-7B-Q8_0.gguf",
			Exists: fileExists(p),
		}
	}
	rel := filepath.Join("hy-mt3", "Hy-MT3-7B-Q4_K_M.gguf")
	p := filepath.Join(s.ModelsDir, rel)
	return ModelAsset{
		ID: "mt-q4", Title: "Hy-MT3-7B Q4_K_M", Note: "翻译模型 · 省内存，推荐 16 GB 电脑",
		RelPath: rel, Path: p,
		SHA256: "e08a5098918c6615e1a84fbe714637237bfdc832e17761bdde4bb65878eb17c9",
		Bytes: 5_145_531_232, SizeText: formatSize(5_145_531_232),
		Remote: "tencent/Hy-MT3-7B-GGUF/resolve/main/Hy-MT3-7B-Q4_K_M.gguf",
		Exists: fileExists(p),
	}
}

func (s *Settings) displayAssets() []ModelAsset {
	mt := s.mtAsset(s.ModelQuant)
	if !mt.Exists {
		other := "q8"
		if s.ModelQuant == "q8" {
			other = "q4"
		}
		if o := s.mtAsset(other); o.Exists {
			mt = o
		}
	}
	return []ModelAsset{s.qwenAsset(), s.qwenProjectorAsset(), s.whisperAsset(), mt}
}

func (s *Settings) translationReady() bool {
	return s.mtAsset("q8").Exists || s.mtAsset("q4").Exists
}

func (s *Settings) asrInstalled() bool {
	return s.qwenAsset().Exists && s.qwenProjectorAsset().Exists
}

func (s *Settings) speechReady() bool {
	return s.asrInstalled() || s.whisperAsset().Exists
}

func (s *Settings) missingAssets() []ModelAsset {
	var out []ModelAsset
	if !s.asrInstalled() {
		if a := s.qwenAsset(); !a.Exists {
			out = append(out, a)
		}
		if a := s.qwenProjectorAsset(); !a.Exists {
			out = append(out, a)
		}
	}
	if a := s.whisperAsset(); !a.Exists {
		out = append(out, a)
	}
	if !s.translationReady() {
		out = append(out, s.mtAsset(s.ModelQuant))
	}
	return out
}

func findExecutable(modelsDir, subdir, exeName string) string {
	candidates := []string{
		filepath.Join(modelsDir, "engines", subdir, exeName),
		filepath.Join(modelsDir, "engines", exeName),
	}
	if self, err := os.Executable(); err == nil {
		base := filepath.Dir(self)
		candidates = append(candidates,
			filepath.Join(base, "engines", subdir, exeName),
			filepath.Join(base, exeName),
		)
	}
	for _, c := range candidates {
		if fileExists(c) {
			return c
		}
	}
	if p, err := exec.LookPath(exeName); err == nil {
		return p
	}
	return ""
}

func fileExists(p string) bool {
	st, err := os.Stat(p)
	return err == nil && !st.IsDir() && st.Size() > 0
}

// ModelManager coordinates SHA-256 verified downloads (with HTTP Range resume) and engine installs.
type ModelManager struct {
	mu          sync.Mutex
	active      bool
	progress    float64
	statusLine  string
	failed      string
	cancel      context.CancelFunc
	engActive   bool
	engStatus   string
	engFailed   string
	engCancel   context.CancelFunc
}

type ModelStatus struct {
	Installed        bool         `json:"installed"`
	TranslationReady bool         `json:"translationReady"`
	SpeechReady      bool         `json:"speechReady"`
	ModelsDir        string       `json:"modelsDir"`
	FreeDiskGB       float64      `json:"freeDiskGB"`
	AvailableRAMGB   float64      `json:"availableRAMGB"`
	Quant            string       `json:"quant"`
	Assets           []ModelAsset `json:"assets"`
	MissingBytes     int64        `json:"missingBytes"`
	MissingSizeText  string       `json:"missingSizeText"`
	Active           bool         `json:"active"`
	Progress         float64      `json:"progress"`
	StatusLine       string       `json:"statusLine"`
	Failed           string       `json:"failed"`
	LlamaExe         string       `json:"llamaExe"`
	WhisperExe       string       `json:"whisperExe"`
	DepsReady        bool         `json:"depsReady"`
	EngActive        bool         `json:"engActive"`
	EngStatus        string       `json:"engStatus"`
	EngFailed        string       `json:"engFailed"`
	Drives           []string     `json:"drives"`
}

func (m *ModelManager) Snapshot(s *Settings) ModelStatus {
	m.mu.Lock()
	defer m.mu.Unlock()
	missing := s.missingAssets()
	var mb int64
	for _, a := range missing {
		mb += a.Bytes
	}
	llama := findExecutable(s.ModelsDir, "llama", "llama-server.exe")
	whisper := findExecutable(s.ModelsDir, "whisper", "whisper-server.exe")
	return ModelStatus{
		Installed:        s.translationReady() && s.speechReady(),
		TranslationReady: s.translationReady(),
		SpeechReady:      s.speechReady(),
		ModelsDir:        s.ModelsDir,
		FreeDiskGB:       freeDiskGB(s.ModelsDir),
		AvailableRAMGB:   availableMemoryGB(),
		Quant:            s.ModelQuant,
		Assets:           s.displayAssets(),
		MissingBytes:     mb,
		MissingSizeText:  formatSize(mb),
		Active:           m.active,
		Progress:         m.progress,
		StatusLine:       m.statusLine,
		Failed:           m.failed,
		LlamaExe:         llama,
		WhisperExe:       whisper,
		DepsReady:        llama != "" && whisper != "",
		EngActive:        m.engActive,
		EngStatus:        m.engStatus,
		EngFailed:        m.engFailed,
		Drives:           listDrives(),
	}
}

func (m *ModelManager) Start(s Settings) {
	m.mu.Lock()
	if m.active {
		m.mu.Unlock()
		return
	}
	list := s.missingAssets()
	if len(list) == 0 {
		m.progress = 1
		m.statusLine = "本地模型已就绪"
		m.mu.Unlock()
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	m.active = true
	m.failed = ""
	m.progress = 0
	m.statusLine = "准备下载…"
	m.cancel = cancel
	m.mu.Unlock()

	go func() {
		var total float64
		for _, a := range list {
			total += float64(a.Bytes)
		}
		completed := 0.0
		for _, a := range list {
			if ctx.Err() != nil {
				break
			}
			err := m.downloadAsset(ctx, a, func(frac float64, line string) {
				m.mu.Lock()
				m.progress = (completed + frac*float64(a.Bytes)) / maxFloat(total, 1)
				if line != "" {
					m.statusLine = line
				}
				m.mu.Unlock()
			})
			if errors.Is(err, context.Canceled) {
				break
			}
			if err != nil {
				m.mu.Lock()
				m.active = false
				m.failed = a.Title + " 下载失败：" + err.Error()
				m.mu.Unlock()
				return
			}
			completed += float64(a.Bytes)
		}
		m.mu.Lock()
		m.active = false
		if ctx.Err() != nil {
			m.statusLine = "已取消，可随时断点续传"
		} else if m.failed == "" {
			m.progress = 1
			m.statusLine = "本地模型已就绪"
		}
		m.mu.Unlock()
	}()
}

func (m *ModelManager) Cancel() {
	m.mu.Lock()
	if m.cancel != nil {
		m.cancel()
	}
	m.mu.Unlock()
}

func (m *ModelManager) downloadAsset(ctx context.Context, asset ModelAsset, onProgress func(float64, string)) error {
	if err := os.MkdirAll(filepath.Dir(asset.Path), 0755); err != nil {
		return err
	}
	partPath := asset.Path + ".part"
	hosts := []string{"https://hf-mirror.com", "https://huggingface.co"}
	var lastErr error
	for _, host := range hosts {
		url := host + "/" + asset.Remote
		label := "hf-mirror.com"
		if strings.Contains(host, "huggingface.co") {
			label = "huggingface.co"
		}
		onProgress(0, "正在下载 "+asset.Title+" · "+label)
		if err := downloadWithResume(ctx, url, partPath, asset.Bytes, func(frac float64) {
			onProgress(frac, "")
		}); err != nil {
			if errors.Is(err, context.Canceled) {
				return err
			}
			lastErr = err
			continue
		}
		onProgress(1, "正在校验 "+asset.Title+" 的 SHA-256…")
		sum, err := sha256File(partPath)
		if err != nil {
			lastErr = err
			continue
		}
		if !strings.EqualFold(sum, asset.SHA256) {
			_ = os.Remove(partPath)
			lastErr = errors.New("SHA-256 不一致，已清理不完整文件")
			continue
		}
		_ = os.Remove(asset.Path)
		if err := os.Rename(partPath, asset.Path); err != nil {
			return err
		}
		return nil
	}
	if lastErr == nil {
		lastErr = errors.New("下载失败")
	}
	return lastErr
}

func downloadWithResume(ctx context.Context, url, partPath string, expected int64, onFrac func(float64)) error {
	var offset int64
	if st, err := os.Stat(partPath); err == nil {
		offset = st.Size()
		if expected > 0 && offset > expected {
			_ = os.Remove(partPath)
			offset = 0
		}
	}
	if expected > 0 && offset == expected {
		onFrac(1)
		return nil
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", "PlumTranslate/2.5.0")
	if offset > 0 {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
	}
	client := &http.Client{Timeout: 0}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	flags := os.O_CREATE | os.O_WRONLY
	if resp.StatusCode == http.StatusPartialContent && offset > 0 {
		flags |= os.O_APPEND
	} else if resp.StatusCode == http.StatusOK {
		flags |= os.O_TRUNC
		offset = 0
	} else {
		return fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	f, err := os.OpenFile(partPath, flags, 0644)
	if err != nil {
		return err
	}
	defer f.Close()

	total := expected
	if total <= 0 && resp.ContentLength > 0 {
		total = offset + resp.ContentLength
	}
	buf := make([]byte, 256*1024)
	written := offset
	lastEmit := time.Time{}
	for {
		n, rerr := resp.Body.Read(buf)
		if n > 0 {
			if _, werr := f.Write(buf[:n]); werr != nil {
				return werr
			}
			written += int64(n)
			if total > 0 && time.Since(lastEmit) >= 120*time.Millisecond {
				lastEmit = time.Now()
				frac := float64(written) / float64(total)
				if frac > 1 {
					frac = 1
				}
				onFrac(frac)
			}
		}
		if rerr == io.EOF {
			break
		}
		if rerr != nil {
			return rerr
		}
	}
	if total > 0 {
		onFrac(1)
	}
	return f.Close()
}

func sha256File(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// InstallEngines downloads prebuilt Windows x64 llama.cpp and whisper.cpp binaries from GitHub Releases.
func (m *ModelManager) InstallEngines(modelsDir, backend string) {
	m.mu.Lock()
	if m.engActive {
		m.mu.Unlock()
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	m.engActive = true
	m.engFailed = ""
	m.engStatus = "正在查询 llama.cpp / whisper.cpp 最新 Windows 发布…"
	m.engCancel = cancel
	m.mu.Unlock()

	if backend != "cuda" && backend != "cpu" {
		backend = "vulkan"
	}

	go func() {
		setStatus := func(s string) {
			m.mu.Lock()
			m.engStatus = s
			m.mu.Unlock()
		}
		fail := func(err error) {
			m.mu.Lock()
			m.engActive = false
			m.engFailed = err.Error()
			m.mu.Unlock()
		}
		var llamaPat *regexp.Regexp
		switch backend {
		case "cuda":
			llamaPat = regexp.MustCompile(`^llama-.*-bin-win-cuda-12\.4-x64\.zip$`)
		case "cpu":
			llamaPat = regexp.MustCompile(`^llama-.*-bin-win-cpu-x64\.zip$`)
		default:
			llamaPat = regexp.MustCompile(`^llama-.*-bin-win-vulkan-x64\.zip$`)
		}
		whisperPat := regexp.MustCompile(`^whisper-bin-x64\.zip$`)
		if backend == "cuda" {
			whisperPat = regexp.MustCompile(`^whisper-bin-win-cuda-12\.4\.0-x64\.zip$`)
		}

		if findExecutable(modelsDir, "llama", "llama-server.exe") == "" {
			name, dlURL, err := findGitHubAsset(ctx, "ggml-org/llama.cpp", llamaPat)
			if err != nil {
				fail(fmt.Errorf("查找 llama.cpp Windows 包失败：%w", err))
				return
			}
			setStatus("正在下载 " + name + "…")
			if err := downloadAndExtractZip(ctx, dlURL, filepath.Join(modelsDir, "engines", "llama")); err != nil {
				fail(fmt.Errorf("下载/解压 llama.cpp 失败：%w", err))
				return
			}
			if backend == "cuda" {
				if cname, curl, cerr := findGitHubAsset(ctx, "ggml-org/llama.cpp", regexp.MustCompile(`^cudart-llama-bin-win-cuda-12\.4-x64\.zip$`)); cerr == nil {
					setStatus("正在下载 " + cname + "…")
					if err := downloadAndExtractZip(ctx, curl, filepath.Join(modelsDir, "engines", "llama")); err != nil {
						fail(fmt.Errorf("下载/解压 CUDA 运行库失败：%w", err))
						return
					}
				}
			}
		}

		if findExecutable(modelsDir, "whisper", "whisper-server.exe") == "" {
			name, dlURL, err := findGitHubAsset(ctx, "ggml-org/whisper.cpp", whisperPat)
			if err != nil && backend == "cuda" {
				name, dlURL, err = findGitHubAsset(ctx, "ggml-org/whisper.cpp", regexp.MustCompile(`^whisper-bin-x64\.zip$`))
			}
			if err != nil {
				fail(fmt.Errorf("查找 whisper.cpp Windows 包失败：%w", err))
				return
			}
			setStatus("正在下载 " + name + "…")
			if err := downloadAndExtractZip(ctx, dlURL, filepath.Join(modelsDir, "engines", "whisper")); err != nil {
				fail(fmt.Errorf("下载/解压 whisper.cpp 失败：%w", err))
				return
			}
		}

		m.mu.Lock()
		m.engActive = false
		m.engStatus = "运行引擎已就绪"
		m.mu.Unlock()
	}()
}

func findGitHubAsset(ctx context.Context, repo string, pat *regexp.Regexp) (string, string, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://api.github.com/repos/"+repo+"/releases?per_page=15", nil)
	if err != nil {
		return "", "", err
	}
	req.Header.Set("User-Agent", "PlumTranslate/2.5.0")
	req.Header.Set("Accept", "application/vnd.github+json")
	client := &http.Client{Timeout: 30 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return "", "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return "", "", fmt.Errorf("GitHub API HTTP %d", resp.StatusCode)
	}
	var releases []struct {
		TagName string `json:"tag_name"`
		Assets  []struct {
			Name string `json:"name"`
			URL  string `json:"browser_download_url"`
		} `json:"assets"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&releases); err != nil {
		return "", "", err
	}
	for _, rel := range releases {
		for _, a := range rel.Assets {
			if pat.MatchString(a.Name) {
				return a.Name, a.URL, nil
			}
		}
	}
	return "", "", errors.New("未找到匹配的 Windows x64 构建包")
}

func downloadAndExtractZip(ctx context.Context, url, destDir string) error {
	if err := os.MkdirAll(destDir, 0755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp("", "plum-engine-*.zip")
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	tmp.Close()
	defer os.Remove(tmpPath)

	if err := downloadWithResume(ctx, url, tmpPath, 0, func(float64) {}); err != nil {
		return err
	}
	zr, err := zip.OpenReader(tmpPath)
	if err != nil {
		return err
	}
	defer zr.Close()
	cleanDest := filepath.Clean(destDir) + string(os.PathSeparator)
	for _, f := range zr.File {
		// Flatten single nested Release/ folder if whisper zip wraps files in it.
		target := filepath.Join(destDir, filepath.FromSlash(f.Name))
		if !strings.HasPrefix(filepath.Clean(target)+string(os.PathSeparator), cleanDest) && filepath.Clean(target) != filepath.Clean(destDir) {
			continue // zip-slip protection
		}
		if f.FileInfo().IsDir() {
			_ = os.MkdirAll(target, 0755)
			continue
		}
		if err := os.MkdirAll(filepath.Dir(target), 0755); err != nil {
			return err
		}
		rc, err := f.Open()
		if err != nil {
			return err
		}
		out, err := os.OpenFile(target, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0755)
		if err != nil {
			rc.Close()
			return err
		}
		_, err = io.Copy(out, rc)
		rc.Close()
		out.Close()
		if err != nil {
			return err
		}
		// Copy llama-server.exe / whisper-server.exe / DLLs to top level if inside a nested subdir.
		base := filepath.Base(target)
		if strings.HasSuffix(strings.ToLower(base), ".exe") || strings.HasSuffix(strings.ToLower(base), ".dll") {
			top := filepath.Join(destDir, base)
			if filepath.Clean(top) != filepath.Clean(target) {
				if data, rerr := os.ReadFile(target); rerr == nil {
					_ = os.WriteFile(top, data, 0755)
				}
			}
		}
	}
	return nil
}

func maxFloat(a, b float64) float64 {
	if a > b {
		return a
	}
	return b
}
