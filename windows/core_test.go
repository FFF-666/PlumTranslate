package main

import (
	"bytes"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestIsChineseAndResolve(t *testing.T) {
	if !isChinese("我们下周一开会") {
		t.Fatal("expected Chinese")
	}
	if isChinese("This is an English sentence.") {
		t.Fatal("expected English")
	}
	if resolveTarget("auto", "你好世界").ID != "en" {
		t.Fatal("auto zh should resolve to en")
	}
	if resolveTarget("auto", "Hello world").ID != "zh" {
		t.Fatal("auto en should resolve to zh")
	}
	if resolveTarget("ja", "你好").ID != "ja" {
		t.Fatal("explicit ja should stay ja")
	}
}

func TestVoiceCommands(t *testing.T) {
	cases := []struct {
		in    string
		label string
		shift bool
		ctrl  bool
	}{
		{"换行。", "换行", true, false},
		{"换航", "换行", true, false},
		{"下一行", "换行", true, false},
		{"New line.", "换行", true, false},
		{"另起一段", "换段", false, false},
		{"new paragraph!", "换段", false, false},
		{"撤销", "撤销", false, true},
		{"撤消", "撤销", false, true},
		{"Undo that", "撤销", false, true},
	}
	for _, tc := range cases {
		cmd, ok := matchVoiceCommand(tc.in)
		if !ok {
			t.Fatalf("expected command for %q", tc.in)
		}
		if cmd.Label != tc.label || cmd.Shift != tc.shift || cmd.Ctrl != tc.ctrl {
			t.Fatalf("bad command for %q: %+v", tc.in, cmd)
		}
	}
	if _, ok := matchVoiceCommand("今天天气真不错我们去散步吧"); ok {
		t.Fatal("normal sentence should not trigger command")
	}
}

func TestCleanAndJunkAndRepeats(t *testing.T) {
	if got := cleanDictation("這是一個測試", true); got != "这是一个测试。" {
		t.Fatalf("got %q", got)
	}
	if !isWhisperJunk("谢谢观看") || !isWhisperJunk("[music]") || !isWhisperJunk("Thank you.") {
		t.Fatal("expected junk detection")
	}
	if isWhisperJunk("明天上午十点开会") {
		t.Fatal("real speech flagged as junk")
	}
	if got := collapseRepeats("Okay. Okay. Okay."); got != "Okay." {
		t.Fatalf("collapseRepeats got %q", got)
	}
	if got := collapseRepeats("谢谢,谢谢,谢谢,谢谢"); got != "谢谢" {
		t.Fatalf("phrase loop got %q", got)
	}
}

func TestPrivateHost(t *testing.T) {
	allow := []string{"127.0.0.1", "localhost", "192.168.1.20", "10.0.0.5", "172.16.0.1", "100.64.0.10", "mybox.local", "host", "::1", "[fe80::1]", "fd00::1"}
	deny := []string{"8.8.8.8", "api.openai.com", "example.com", "1.1.1.1", "172.32.0.1", "100.128.0.1", ""}
	for _, h := range allow {
		if !isPrivateHost(h) {
			t.Fatalf("expected allow for %q", h)
		}
	}
	for _, h := range deny {
		if isPrivateHost(h) {
			t.Fatalf("expected deny for %q", h)
		}
	}
}

func TestProofreadHelpersAndDiffAndDocx(t *testing.T) {
	raw := "<think>hmm</think>校对结果：本周工作完成登陆改版，积极配合。"
	orig := "本周工作完成登陆改版，积极配和。"
	if got := tidyProofread(raw, orig); got != "本周工作完成登陆改版，积极配合。" {
		t.Fatalf("tidyProofread got %q", got)
	}
	// Rewrite rejection (>30% change)
	if got := tidyProofread("太短", orig); got != orig {
		t.Fatalf("expected rewrite rejection, got %q", got)
	}
	chunks := chunkText(strings.Repeat("这是一段测试文字。\n", 200), 1200)
	if len(chunks) < 2 {
		t.Fatalf("expected multiple chunks, got %d", len(chunks))
	}
	spans, changes := charDiff("完成登陆，积极配和", "完成登录，积极配合")
	if changes != 2 || len(spans) == 0 {
		t.Fatalf("expected 2 changes, got %d (%+v)", changes, spans)
	}
	// DOCX roundtrip
	docText := "第一段内容 <special> & 中文\n第二段内容"
	data, err := buildDocx(docText)
	if err != nil {
		t.Fatalf("buildDocx: %v", err)
	}
	tmp := filepath.Join(t.TempDir(), "test.docx")
	if err := os.WriteFile(tmp, data, 0644); err != nil {
		t.Fatal(err)
	}
	got, err := readDocx(tmp)
	if err != nil {
		t.Fatalf("readDocx: %v", err)
	}
	if got != docText {
		t.Fatalf("docx roundtrip mismatch: got %q want %q", got, docText)
	}
}

func TestSegmenterAndWAV(t *testing.T) {
	seg := NewSegmenter(0.45)
	var out [][]float32
	seg.OnFinal = func(a []float32) {
		if len(a) > 0 {
			out = append(out, a)
		}
	}
	tone := make([]float32, 16000)
	for i := range tone {
		tone[i] = float32(0.08 * math.Sin(2*math.Pi*440*float64(i)/16000.0))
	}
	silence := make([]float32, 16000)
	seg.Feed(silence[:8000])
	seg.Feed(tone)
	seg.Feed(silence)
	seg.Feed(tone)
	seg.Feed(silence)
	if len(out) != 2 {
		t.Fatalf("expected 2 segments, got %d", len(out))
	}
	wav := encodeWAV(tone[:100])
	if !bytes.HasPrefix(wav, []byte("RIFF")) || len(wav) != 44+200 {
		t.Fatalf("bad wav header/size: %d", len(wav))
	}
}
