
// Test driver for dictation. Run ./run.sh (it builds this together with the app's own code).
// Usage: harness <wav> <auto|zh|en> [-asrEngine auto|qwen|whisper]
@main
struct Driver {
    @MainActor static func main() async {
        let args = CommandLine.arguments
        let lang = args.count > 2 ? args[2] : "auto"
        let f = try! AVAudioFile(forReading: URL(fileURLWithPath: args[1]), commonFormat: .pcmFormatFloat32, interleaved: false)
        let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
        try! f.read(into: b)
        guard f.processingFormat.sampleRate == 16000 else { print("需要 16 kHz 单声道 WAV（afconvert -f WAVE -d LEI16@16000 -c 1 in out.wav）"); exit(1) }
        let audio = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))) + [Float](repeating: 0, count: 32000)
        var sentences: [[Float]] = []
        let seg = Segmenter()
        seg.onFinal = { a, _ in if !a.isEmpty { sentences.append(a) } }
        seg.feed(audio)
        if let err = await Speech.shared.ensure() { print("✗ \(err)"); exit(1) }
        print("语音识别模型：\(Speech.shared.label)" + (Speech.shared.note.map { "（\($0)）" } ?? ""))
        let prompt = ProcessInfo.processInfo.environment["NOPROMPT"] == nil ? dictationPrompt(lang) : nil
        var typed = ""
        for (i, a) in sentences.enumerated() {
            let t0 = Date()
            let raw = (try? await Speech.shared.recognize(a, language: lang, prompt: prompt)) ?? ""
            let secs = Date().timeIntervalSince(t0)
            if raw.isEmpty || isWhisperJunk(raw) || raw == prompt { print(String(format: "%d  (丢弃) %@", i + 1, raw)); continue }
            if let cmd = voiceCommand(raw) { print("\(i + 1)  ⏎ \(cmd.label)"); typed += "\n"; continue }
            let text = cleanDictation(raw, simplified: true)
            print(String(format: "%d  %.2fs 音频 · 识别 %.2fs · %@", i + 1, Double(a.count) / 16000, secs, text))
            if let l = typed.unicodeScalars.last, !isCJK(l), l != "\n", let f = text.unicodeScalars.first, !isCJK(f) { typed += " " }
            typed += text
        }
        print("— 会输入到文档里的内容：\n" + typed)
        Speech.shared.stop()
    }
}
