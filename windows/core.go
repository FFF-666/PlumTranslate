package main

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"encoding/xml"
	"io"
	"math"
	"net/netip"
	"os"
	"regexp"
	"sort"
	"strings"
	"unicode"
	"unicode/utf8"
)

// Lang defines a supported translation target language.
type Lang struct {
	ID string `json:"id"`
	ZH string `json:"zh"`
	EN string `json:"en"`
}

var languages = []Lang{
	{ID: "zh", ZH: "中文", EN: "Chinese"},
	{ID: "en", ZH: "英语", EN: "English"},
	{ID: "zh-Hant", ZH: "繁体中文", EN: "Traditional Chinese"},
	{ID: "ja", ZH: "日语", EN: "Japanese"},
	{ID: "ko", ZH: "韩语", EN: "Korean"},
	{ID: "fr", ZH: "法语", EN: "French"},
	{ID: "de", ZH: "德语", EN: "German"},
	{ID: "es", ZH: "西班牙语", EN: "Spanish"},
	{ID: "ru", ZH: "俄语", EN: "Russian"},
}

var spokenLanguages = [][2]string{
	{"auto", "自动识别"},
	{"zh", "中文"},
	{"en", "英语"},
	{"ja", "日语"},
	{"ko", "韩语"},
	{"fr", "法语"},
	{"de", "德语"},
	{"es", "西班牙语"},
	{"ru", "俄语"},
}

// isChinese matches app/main.swift:isChinese.
func isChinese(s string) bool {
	han, latin := 0, 0
	for _, r := range s {
		switch {
		case (r >= 0x4E00 && r <= 0x9FFF) || (r >= 0x3400 && r <= 0x4DBF):
			han++
		case (r >= 'A' && r <= 'Z') || (r >= 'a' && r <= 'z'):
			latin++
		}
	}
	return han > 0 && float64(han) >= float64(latin)/3.0
}

func isCJK(r rune) bool {
	return (r >= 0x3000 && r <= 0x9FFF) || (r >= 0xFF00 && r <= 0xFFEF)
}

func resolveTarget(id, text string) Lang {
	for _, l := range languages {
		if l.ID == id {
			return l
		}
	}
	if isChinese(text) {
		return languages[1] // en
	}
	return languages[0] // zh
}

func buildPrompt(text string, target Lang) string {
	if strings.HasPrefix(target.ID, "zh") || isChinese(text) {
		return "将以下文本翻译为" + target.ZH + "，注意只需要输出翻译后的结果，不要额外解释：\n\n" + text
	}
	return "Translate the following text into " + target.EN + ". Note that you should only output the translated result without any additional explanation:\n\n" + text
}

var (
	sentenceSplitRE = regexp.MustCompile(`[^.!?。！？]+[.!?。！？]*`)
	// Go regexp (RE2) does not support backreferences (\1), so phrase loops are collapsed programmatically.
	junkRE = regexp.MustCompile(`(?i)^[\[(（【*♪].*[\])）】*♪]$|^(谢谢观看|谢谢大家|请不吝点赞.*|字幕由.*|Thank you\.?|Thanks for watching!?|you|Bye\.?)$`)
	thinkRE = regexp.MustCompile(`(?s)<think>.*?</think>`)
	fenceRE = regexp.MustCompile("^```[a-zA-Z]*\\n|\\n```\\s*$")
	preRE   = regexp.MustCompile(`^(改正后(的全文)?|校对后(的文字)?|校对结果)[：:]\s*`)
)

func isWhisperJunk(s string) bool {
	return junkRE.MatchString(strings.TrimSpace(s))
}

func collapseRepeats(text string) string {
	// 1. Remove consecutive duplicate sentences.
	matches := sentenceSplitRE.FindAllString(text, -1)
	if len(matches) >= 2 {
		seen := make(map[string]struct{}, len(matches))
		hasDup := false
		for _, m := range matches {
			k := strings.ToLower(strings.Trim(m, " \t\r\n.!?。！？"))
			if k == "" {
				continue
			}
			if _, ok := seen[k]; ok {
				hasDup = true
				break
			}
			seen[k] = struct{}{}
		}
		if hasDup {
			var kept []string
			last := ""
			for _, m := range matches {
				k := strings.ToLower(strings.Trim(m, " \t\r\n.!?。！？"))
				if k == "" || k == last {
					continue
				}
				kept = append(kept, m)
				last = k
			}
			text = strings.TrimSpace(strings.Join(kept, ""))
		}
	}
	// 2. Collapse a phrase (2+ runes) repeated 3+ times back-to-back.
	runes := []rune(text)
	for n := 2; n <= len(runes)/3 && n <= 24; n++ {
		out := make([]rune, 0, len(runes))
		i := 0
		changed := false
		for i < len(runes) {
			if i+3*n <= len(runes) {
				pat := runes[i : i+n]
				if hasLetter(pat) {
					j := i + n
					reps := 1
					for j+n <= len(runes) {
						k := j
						for k < len(runes) && isSep(runes[k]) {
							k++
						}
						if k+n > len(runes) || !equalRunes(pat, runes[k:k+n]) {
							break
						}
						reps++
						j = k + n
					}
					if reps >= 3 {
						out = append(out, pat...)
						i = j
						changed = true
						continue
					}
				}
			}
			out = append(out, runes[i])
			i++
		}
		if changed {
			runes = out
		}
	}
	return string(runes)
}

func hasLetter(rs []rune) bool {
	for _, r := range rs {
		if unicode.IsLetter(r) {
			return true
		}
	}
	return false
}

func isSep(r rune) bool {
	return unicode.IsSpace(r) || r == ',' || r == '，' || r == '、'
}

func equalRunes(a, b []rune) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// VoiceCommandSpec describes the keyboard action for a voice command.
type VoiceCommandSpec struct {
	VK    uint16
	Shift bool
	Ctrl  bool
	Label string
}

const (
	vkReturn uint16 = 0x0D
	vkZ      uint16 = 0x5A
)

var voiceCommandTable = map[string]VoiceCommandSpec{
	"huanhang":     {VK: vkReturn, Shift: true, Label: "换行"},
	"huanxing":     {VK: vkReturn, Shift: true, Label: "换行"},
	"xiayihang":    {VK: vkReturn, Shift: true, Label: "换行"},
	"xiayixing":    {VK: vkReturn, Shift: true, Label: "换行"},
	"newline":      {VK: vkReturn, Shift: true, Label: "换行"},
	"lingqiyiduan": {VK: vkReturn, Label: "换段"},
	"xinduanluo":   {VK: vkReturn, Label: "换段"},
	"newparagraph": {VK: vkReturn, Label: "换段"},
	"chexiao":      {VK: vkZ, Ctrl: true, Label: "撤销"},
	"chehui":       {VK: vkZ, Ctrl: true, Label: "撤销"},
	"undothat":     {VK: vkZ, Ctrl: true, Label: "撤销"},
}

// Compact pinyin map for voice command words + common ASR homophones.
var commandPinyin = map[rune]string{
	'换': "huan", '欢': "huan", '环': "huan", '还': "huan", '缓': "huan", '幻': "huan", '唤': "huan",
	'行': "hang", '航': "hang", '杭': "hang", '夯': "hang", '吭': "hang",
	'下': "xia", '夏': "xia", '吓': "xia",
	'一': "yi", '以': "yi", '已': "yi", '义': "yi", '易': "yi", '意': "yi", '异': "yi",
	'另': "ling", '令': "ling", '零': "ling", '灵': "ling", '领': "ling",
	'起': "qi", '气': "qi", '期': "qi", '七': "qi", '其': "qi", '齐': "qi",
	'段': "duan", '断': "duan", '短': "duan", '端': "duan",
	'新': "xin", '心': "xin", '信': "xin", '辛': "xin",
	'落': "luo", '洛': "luo", '罗': "luo", '络': "luo",
	'撤': "che", '车': "che", '彻': "che", '扯': "che",
	'销': "xiao", '消': "xiao", '小': "xiao", '笑': "xiao", '校': "xiao", '效': "xiao",
	'回': "hui", '会': "hui", '汇': "hui", '灰': "hui", '辉': "hui",
}

func matchVoiceCommand(raw string) (VoiceCommandSpec, bool) {
	cleaned := strings.TrimFunc(raw, func(r rune) bool {
		return unicode.IsSpace(r) || unicode.IsPunct(r) || unicode.IsSymbol(r)
	})
	if cleaned == "" || utf8.RuneCountInString(cleaned) > 16 {
		return VoiceCommandSpec{}, false
	}
	var b strings.Builder
	for _, r := range cleaned {
		if r < 128 {
			if unicode.IsLetter(r) || unicode.IsDigit(r) {
				b.WriteRune(unicode.ToLower(r))
			}
			continue
		}
		if py, ok := commandPinyin[r]; ok {
			b.WriteString(py)
		} else {
			return VoiceCommandSpec{}, false
		}
	}
	spec, ok := voiceCommandTable[b.String()]
	return spec, ok
}

// Small built-in Traditional→Simplified table for common dictation characters.
var tradToSimp = map[rune]rune{
	'這': '这', '個': '个', '們': '们', '來': '来', '說': '说', '話': '话', '語': '语',
	'譯': '译', '轉': '转', '寫': '写', '讀': '读', '聽': '听', '開': '开', '關': '关',
	'進': '进', '過': '过', '對': '对', '會': '会', '為': '为', '時': '时', '間': '间',
	'點': '点', '電': '电', '腦': '脑', '機': '机', '問': '问', '題': '题', '結': '结',
	'果': '果', '記': '记', '錄': '录', '檔': '档', '案': '案', '實': '实', '現': '现',
	'發': '发', '見': '见', '長': '长', '門': '门', '學': '学', '習': '习', '準': '准',
	'備': '备', '經': '经', '驗': '验', '請': '请', '謝': '谢', '換': '换', '撤': '撤',
	'銷': '销', '標': '标', '頁': '页', '內': '内', '容': '容', '網': '网', '絡': '络',
	'線': '线', '體': '体', '應': '应', '該': '该', '還': '还', '從': '从', '動': '动',
	'無': '无', '與': '与', '產': '产', '業': '业', '書': '书', '數': '数', '據': '据',
	'計': '计', '算': '算', '環': '环', '境': '境', '設': '设', '置': '置', '錯': '错',
	'誤': '误', '確': '确', '認': '认', '選': '选', '擇': '择', '刪': '删', '復': '复',
	'製': '制', '貼': '贴', '保': '保', '存': '存', '剛': '刚', '總': '总',
	'議': '议', '室': '室', '啟': '启', '項': '项', '度': '度',
	'明': '明', '預': '预', '專': '专', '資': '资', '料': '料', '庫': '库',
	'軟': '软', '件': '件', '硬': '硬', '盤': '盘', '區': '区', '域': '域', '聯': '联',
	'繫': '系', '統': '统', '幫': '帮', '助': '助', '處': '处', '理': '理', '聲': '声',
	'音': '音', '麥': '麦', '克': '克', '風': '风', '斷': '断', '句': '句', '則': '则',
	'裡': '里', '邊': '边', '後': '后', '兩': '两', '號': '号', '給': '给', '測': '测', '試': '试',
}

func toSimplified(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		if sr, ok := tradToSimp[r]; ok {
			b.WriteRune(sr)
		} else {
			b.WriteRune(r)
		}
	}
	return b.String()
}

func cleanDictation(raw string, simplified bool) string {
	t := strings.TrimSpace(raw)
	if simplified && isChinese(t) {
		t = toSimplifiedOS(t)
	}
	if t == "" {
		return ""
	}
	last, _ := utf8.DecodeLastRuneInString(t)
	if isCJK(last) && !strings.ContainsRune("。！？，、；：…」』）”", last) {
		t += "。"
	}
	return t
}

func dictationPrompt(lang string) string {
	switch lang {
	case "zh":
		return "以下是普通话的句子，使用简体中文，并带有标点符号。"
	case "en":
		return "Hello. This is a dictated sentence, with punctuation."
	default:
		return ""
	}
}

func speechTooLong(text string, seconds float64) bool {
	cjk := 0
	total := 0
	for _, r := range text {
		total++
		if r >= 0x3400 && r <= 0x9FFF {
			cjk++
		}
	}
	other := total - cjk
	return float64(cjk) > seconds*8+6 || float64(other) > seconds*25+20
}

var whisperBuckets = []int{384, 512, 768, 1500}

func whisperBucket(seconds float64) int {
	need := int(seconds*50*1.15) + 64
	for _, b := range whisperBuckets {
		if b >= need {
			return b
		}
	}
	return 1500
}

// Segmenter mirrors app/main.swift:Segmenter (16 kHz mono float32 samples, 30 ms frames).
type Segmenter struct {
	EndSilence float64
	OnStart    func()
	OnFinal    func([]float32)

	pending  []float32
	preroll  []float32
	utter    []float32
	noise    float64
	inSpeech bool
	loud     int
	quiet    int
	voiced   int
	level    float64
	hist     []float64
}

const segFrame = 480

func NewSegmenter(endSilence float64) *Segmenter {
	if endSilence <= 0 {
		endSilence = 0.45
	}
	return &Segmenter{EndSilence: endSilence, noise: 0.001}
}

func (s *Segmenter) Reset() {
	s.pending = nil
	s.preroll = nil
	s.utter = nil
	s.hist = nil
	s.inSpeech = false
	s.loud = 0
	s.quiet = 0
	s.voiced = 0
	s.level = 0
	s.noise = 0.001
}

func (s *Segmenter) Feed(samples []float32) {
	s.pending = append(s.pending, samples...)
	for len(s.pending) >= segFrame {
		f := make([]float32, segFrame)
		copy(f, s.pending[:segFrame])
		s.pending = s.pending[segFrame:]
		s.step(f)
	}
}

func (s *Segmenter) step(f []float32) {
	var sum float64
	for _, v := range f {
		sum += float64(v) * float64(v)
	}
	rms := math.Sqrt(sum / float64(len(f)))
	s.hist = append(s.hist, rms)
	if len(s.hist) > 100 {
		s.hist = s.hist[1:]
	}
	if len(s.hist) >= 30 {
		cp := make([]float64, len(s.hist))
		copy(cp, s.hist)
		sort.Float64s(cp)
		floor := cp[len(cp)/5]
		if floor > s.noise {
			s.noise += (floor - s.noise) * 0.01
		} else {
			s.noise += (floor - s.noise) * 0.05
		}
	}
	thr := math.Max(s.noise*3, 0.0025)
	if !s.inSpeech {
		s.preroll = append(s.preroll, f...)
		if len(s.preroll) > segFrame*10 {
			s.preroll = s.preroll[len(s.preroll)-segFrame*10:]
		}
		if rms > thr {
			s.loud++
			if s.loud >= 3 {
				s.inSpeech = true
				s.utter = append([]float32(nil), s.preroll...)
				s.quiet = 0
				s.voiced = s.loud
				s.level = rms
				if s.OnStart != nil {
					s.OnStart()
				}
			}
		} else {
			s.loud = 0
		}
		return
	}
	s.utter = append(s.utter, f...)
	endThr := math.Max(thr*0.6, s.level*0.25)
	if rms < endThr {
		s.quiet++
	} else {
		s.quiet = 0
		s.voiced++
		s.level = s.level*0.95 + rms*0.05
	}
	secs := float64(len(s.utter)) / 16000.0
	quietSecs := float64(s.quiet*segFrame) / 16000.0
	if quietSecs >= s.EndSilence || (secs >= 6.0 && quietSecs >= 0.18) || secs >= 8.5 {
		trim := s.quiet*segFrame - 4800
		if trim < 0 {
			trim = 0
		}
		keep := len(s.utter) - trim
		if keep < 0 {
			keep = 0
		}
		audio := make([]float32, keep)
		copy(audio, s.utter[:keep])
		voicedSecs := float64(s.voiced*segFrame) / 16000.0
		s.inSpeech = false
		s.loud = 0
		s.preroll = nil
		s.utter = nil
		if s.OnFinal != nil {
			if voicedSecs >= 0.15 {
				s.OnFinal(audio)
			} else {
				s.OnFinal(nil)
			}
		}
	}
}

func encodeWAV(samples []float32) []byte {
	dataLen := len(samples) * 2
	var buf bytes.Buffer
	buf.Grow(44 + dataLen)
	buf.WriteString("RIFF")
	_ = binary.Write(&buf, binary.LittleEndian, uint32(36+dataLen))
	buf.WriteString("WAVEfmt ")
	_ = binary.Write(&buf, binary.LittleEndian, uint32(16))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1))
	_ = binary.Write(&buf, binary.LittleEndian, uint32(16000))
	_ = binary.Write(&buf, binary.LittleEndian, uint32(32000))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(2))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(16))
	buf.WriteString("data")
	_ = binary.Write(&buf, binary.LittleEndian, uint32(dataLen))
	for _, s := range samples {
		if s > 1 {
			s = 1
		} else if s < -1 {
			s = -1
		}
		_ = binary.Write(&buf, binary.LittleEndian, int16(s*32767))
	}
	return buf.Bytes()
}

// isPrivateHost matches app/Proofread.swift:isPrivateHost.
func isPrivateHost(host string) bool {
	h := strings.ToLower(strings.Trim(strings.TrimSpace(host), "[]"))
	if h == "" {
		return false
	}
	if h == "localhost" || strings.HasSuffix(h, ".local") {
		return true
	}
	if addr, err := netip.ParseAddr(h); err == nil {
		addr = addr.Unmap()
		if addr.IsLoopback() || addr.IsPrivate() || addr.IsLinkLocalUnicast() {
			return true
		}
		if addr.Is4() {
			b := addr.As4()
			if b[0] == 100 && b[1] >= 64 && b[1] <= 127 {
				return true // Tailscale CGNAT
			}
		}
		return false
	}
	return !strings.Contains(h, ".")
}

func tidyProofread(raw, original string) string {
	s := thinkRE.ReplaceAllString(raw, "")
	s = fenceRE.ReplaceAllString(s, "")
	s = preRE.ReplaceAllString(s, "")
	s = strings.TrimSpace(s)
	o := strings.TrimSpace(original)
	if s == "" {
		return original
	}
	oLen := utf8.RuneCountInString(o)
	if oLen < 1 {
		oLen = 1
	}
	ratio := float64(utf8.RuneCountInString(s)) / float64(oLen)
	if ratio < 0.7 || ratio > 1.3 {
		return original
	}
	lead := original[:len(original)-len(strings.TrimLeftFunc(original, unicode.IsSpace))]
	trail := original[len(strings.TrimRightFunc(original, unicode.IsSpace)):]
	return lead + s + trail
}

func chunkText(text string, limit int) []string {
	if limit <= 0 {
		limit = 1200
	}
	lines := strings.Split(text, "\n")
	var out []string
	cur := ""
	for _, line := range lines {
		piece := line + "\n"
		if cur != "" && utf8.RuneCountInString(cur)+utf8.RuneCountInString(piece) > limit {
			out = append(out, cur)
			cur = ""
		}
		cur += piece
	}
	if cur != "" {
		out = append(out, cur)
	}
	if !strings.HasSuffix(text, "\n") && len(out) > 0 {
		last := out[len(out)-1]
		out[len(out)-1] = strings.TrimSuffix(last, "\n")
	}
	return out
}

// DiffSpan represents one contiguous segment in a character diff.
type DiffSpan struct {
	Kind string `json:"kind"` // "same", "del", "ins"
	Text string `json:"text"`
}

// charDiff computes a character-level diff using Myers/LCS DP (bounded for huge docs).
func charDiff(oldStr, newStr string) ([]DiffSpan, int) {
	a := []rune(oldStr)
	b := []rune(newStr)
	if oldStr == newStr {
		if oldStr == "" {
			return nil, 0
		}
		return []DiffSpan{{Kind: "same", Text: oldStr}}, 0
	}
	// Strip common prefix/suffix to keep DP small and fast.
	pre := 0
	for pre < len(a) && pre < len(b) && a[pre] == b[pre] {
		pre++
	}
	suf := 0
	for suf < len(a)-pre && suf < len(b)-pre && a[len(a)-1-suf] == b[len(b)-1-suf] {
		suf++
	}
	ma := a[pre : len(a)-suf]
	mb := b[pre : len(b)-suf]
	var spans []DiffSpan
	changes := 0
	push := func(kind, s string) {
		if s == "" {
			return
		}
		if len(spans) > 0 && spans[len(spans)-1].Kind == kind {
			spans[len(spans)-1].Text += s
			return
		}
		if kind != "same" && !(len(spans) > 0 && spans[len(spans)-1].Kind == "del" && kind == "ins") {
			changes++
		}
		spans = append(spans, DiffSpan{Kind: kind, Text: s})
	}
	push("same", string(a[:pre]))
	if len(ma)*len(mb) <= 4_000_000 {
		m, n := len(ma), len(mb)
		dp := make([][]int, m+1)
		for i := range dp {
			dp[i] = make([]int, n+1)
		}
		for i := m - 1; i >= 0; i-- {
			for j := n - 1; j >= 0; j-- {
				if ma[i] == mb[j] {
					dp[i][j] = dp[i+1][j+1] + 1
				} else if dp[i+1][j] >= dp[i][j+1] {
					dp[i][j] = dp[i+1][j]
				} else {
					dp[i][j] = dp[i][j+1]
				}
			}
		}
		i, j := 0, 0
		for i < m && j < n {
			if ma[i] == mb[j] {
				push("same", string(ma[i]))
				i++
				j++
			} else if dp[i+1][j] >= dp[i][j+1] {
				push("del", string(ma[i]))
				i++
			} else {
				push("ins", string(mb[j]))
				j++
			}
		}
		for ; i < m; i++ {
			push("del", string(ma[i]))
		}
		for ; j < n; j++ {
			push("ins", string(mb[j]))
		}
	} else {
		push("del", string(ma))
		push("ins", string(mb))
	}
	push("same", string(a[len(a)-suf:]))
	return spans, changes
}

// readDocx extracts plain paragraph text from a .docx archive without external tools.
func readDocx(path string) (string, error) {
	zr, err := zip.OpenReader(path)
	if err != nil {
		return "", err
	}
	defer zr.Close()
	for _, f := range zr.File {
		if f.Name == "word/document.xml" {
			rc, err := f.Open()
			if err != nil {
				return "", err
			}
			defer rc.Close()
			return extractDocxXML(rc)
		}
	}
	return "", os.ErrNotExist
}

func extractDocxXML(r io.Reader) (string, error) {
	dec := xml.NewDecoder(r)
	var paras []string
	var cur strings.Builder
	inText := false
	inPara := false
	for {
		tok, err := dec.Token()
		if err == io.EOF {
			break
		}
		if err != nil {
			return "", err
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "p":
				inPara = true
				cur.Reset()
			case "t":
				inText = true
			case "tab":
				if inPara {
					cur.WriteByte('\t')
				}
			case "br":
				if inPara {
					cur.WriteByte('\n')
				}
			}
		case xml.EndElement:
			switch t.Name.Local {
			case "t":
				inText = false
			case "p":
				if inPara {
					paras = append(paras, cur.String())
					inPara = false
				}
			}
		case xml.CharData:
			if inText {
				cur.Write(t)
			}
		}
	}
	return strings.Join(paras, "\n"), nil
}

// buildDocx creates a valid minimal .docx archive from plain UTF-8 text.
func buildDocx(text string) ([]byte, error) {
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	writeEntry := func(name, content string) error {
		w, err := zw.Create(name)
		if err != nil {
			return err
		}
		_, err = w.Write([]byte(content))
		return err
	}
	if err := writeEntry("[Content_Types].xml", `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
<Default Extension="xml" ContentType="application/xml"/>
<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
</Types>`); err != nil {
		return nil, err
	}
	if err := writeEntry("_rels/.rels", `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>`); err != nil {
		return nil, err
	}
	var body bytes.Buffer
	body.WriteString(`<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>`)
	for _, line := range strings.Split(strings.ReplaceAll(text, "\r\n", "\n"), "\n") {
		body.WriteString(`<w:p><w:r><w:t xml:space="preserve">`)
		_ = xml.EscapeText(&body, []byte(line))
		body.WriteString(`</w:t></w:r></w:p>`)
	}
	body.WriteString(`<w:sectPr/></w:body></w:document>`)
	if err := writeEntry("word/document.xml", body.String()); err != nil {
		return nil, err
	}
	if err := zw.Close(); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}
