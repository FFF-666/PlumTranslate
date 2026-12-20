// 梅花翻译 — local text translation, live speech translation, dictation into any app,
// and proofreading on a LAN model.
// Text: llama-server + Tencent Hy-MT3-7B (Q8 if present, else Q4), loaded on first use and unloaded
//       when idle. Speech: own capture + sentence detection → Qwen3-ASR-1.7B on llama-server (or
//       Whisper large-v3-turbo on whisper-server) → Hy-MT3, translated as soon as each sentence ends.
// Dictation (Dictation.swift): floating panel, same speech path, text pasted into the front app.
// Proofreading (Proofread.swift): an OpenAI-compatible server on this Mac or the LAN only.
import AVFoundation
import AppKit
import AudioToolbox
import Carbon.HIToolbox
import CoreAudio
import SwiftUI

// MARK: - Configuration

enum Config {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let llamaServer = "/opt/homebrew/bin/llama-server"
    static let whisperServer = "/opt/homebrew/bin/whisper-server"
    static let whisperPort = 18090
    static let whisperModel = home + "/models/whisper/ggml-large-v3-turbo-q5_0.bin"
    /// Qwen3-ASR-1.7B (Apache-2.0): far fewer Chinese mistakes than Whisper turbo (0.5 % vs 18 % of
    /// characters in tests/asr-compare), ~0.25 s slower per sentence, ~3 GB of memory instead of ~0.8 GB.
    static let asrModel = home + "/models/qwen3-asr/Qwen3-ASR-1.7B-Q8_0.gguf"
    static let asrProjector = home + "/models/qwen3-asr/mmproj-Qwen3-ASR-1.7B-Q8_0.gguf"
    static let asrPort = 18091
    static var asrInstalled: Bool {
        FileManager.default.fileExists(atPath: asrModel) && FileManager.default.fileExists(atPath: asrProjector)
    }
    static let logDir = home + "/Library/Logs/PlumTranslate"
    static let pidFile = logDir + "/server.pid"
    static let recordDir = home + "/Documents/梅花翻译记录"
    static let ownPort = 18080
    /// Ports where a Hy-MT3 server may already be running (8081 = the `mt` command on the Air).
    static let knownPorts = [18080, 8081]

    /// Best model on this machine: Q8 (Mac mini) or Q4 (MacBook Air).
    /// `needGB` = memory that must be free before loading it (what it uses + headroom), so a 16 GB Mac never
    /// runs out of memory and freezes (it did once on 2026-12-19, with Q8 plus another big job running).
    static let models: [(path: String, label: String, ctx: String, needGB: Double)] = [
        (home + "/models/hy-mt3/Hy-MT3-7B-Q8_0.gguf", "Q8", "8192", 10.5),
        (home + "/models/hy-mt3/Hy-MT3-7B-Q4_K_M.gguf", "Q4", "4096", 6.5),
    ]
    /// Unload a model this many minutes after it was last used (0 = keep it loaded).
    static var idleMinutes: Double { UserDefaults.standard.object(forKey: "idleMinutes") as? Double ?? 10 }
}

/// Memory that can be handed out without squeezing other apps: total − (app memory + wired + compressed),
/// the same sum as Activity Monitor's “Memory Used”.
func availableMemoryGB() -> Double {
    // testing: `defaults write local.plum.translate testFreeGB -float 3` pretends only 3 GB are free
    if let fake = UserDefaults.standard.object(forKey: "testFreeGB") as? Double { return fake }
    var stats = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &stats) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
    }
    guard kr == KERN_SUCCESS else { return .infinity }
    let page = Double(vm_kernel_page_size)
    let used = (Double(stats.internal_page_count) - Double(stats.purgeable_count) + Double(stats.wire_count)
        + Double(stats.compressor_page_count)) * page
    return (Double(ProcessInfo.processInfo.physicalMemory) - used) / 1_073_741_824
}

struct Lang: Identifiable, Hashable {
    let id: String, zh: String, en: String
}

let languages: [Lang] = [
    Lang(id: "zh", zh: "中文", en: "Chinese"),
    Lang(id: "en", zh: "英语", en: "English"),
    Lang(id: "zh-Hant", zh: "繁体中文", en: "Traditional Chinese"),
    Lang(id: "ja", zh: "日语", en: "Japanese"),
    Lang(id: "ko", zh: "韩语", en: "Korean"),
    Lang(id: "fr", zh: "法语", en: "French"),
    Lang(id: "de", zh: "德语", en: "German"),
    Lang(id: "es", zh: "西班牙语", en: "Spanish"),
    Lang(id: "ru", zh: "俄语", en: "Russian"),
]

/// Languages whisper can be told to expect (code, label).
let spokenLanguages: [(String, String)] = [
    ("auto", "自动识别"), ("zh", "中文"), ("en", "英语"), ("ja", "日语"), ("ko", "韩语"),
    ("fr", "法语"), ("de", "德语"), ("es", "西班牙语"), ("ru", "俄语"),
]

/// Localhost must never go through a system proxy (the Mac mini runs Clash on 17890).
let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
    c.timeoutIntervalForRequest = 600
    return URLSession(configuration: c)
}()

func isChinese(_ s: String) -> Bool {
    var han = 0, latin = 0
    for u in s.unicodeScalars {
        switch u.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF: han += 1
        case 0x41...0x5A, 0x61...0x7A: latin += 1
        default: break
        }
    }
    return han > 0 && Double(han) >= Double(latin) / 3.0
}

func resolveTarget(_ id: String, for text: String) -> Lang {
    if let l = languages.first(where: { $0.id == id }) { return l }
    return isChinese(text) ? languages[1] : languages[0]
}

// MARK: - Translation engine (llama-server)

/// Executable path of a running process, or nil.
func processPath(_ pid: pid_t) -> String? {
    var buf = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
    return String(cString: buf)
}

@MainActor
final class Engine: ObservableObject {
    static let shared = Engine()

    /// Not loaded at launch: dictation and proofreading do not need it, and it takes 5–9 GB.
    enum State: Equatable { case idle, starting, ready, failed(String) }
    @Published var state: State = .idle
    @Published var label = ""
    @Published var lowMemory = false
    private(set) var port = Config.ownPort

    private var process: Process?
    private var adoptedPID: pid_t?
    private var lastUsed = Date()

    var base: String { "http://127.0.0.1:\(port)" }

    func start(force: Bool = false) {
        guard state != .starting, state != .ready else { return }
        state = .starting
        Task { await startAsync(force: force) }
    }

    func touch() { lastUsed = Date() }

    /// Load the model if needed and wait for it; true once it can translate.
    func ensureReady() async -> Bool {
        touch()
        if state != .ready { start() }
        while state == .starting { try? await Task.sleep(nanoseconds: 300_000_000) }
        return state == .ready
    }

    /// Called every minute: unload our own server after `Config.idleMinutes` without use.
    func unloadIfIdle(busy: Bool) {
        guard state == .ready, process != nil, Config.idleMinutes > 0, !busy,
              Date().timeIntervalSince(lastUsed) > Config.idleMinutes * 60 else { return }
        stop()
    }

    /// Memory the smallest installed translation model needs before it loads (0 if none is installed).
    var smallestNeedGB: Double {
        Config.models.filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.needGB).min() ?? 0
    }

    private func startAsync(force: Bool) async {
        lowMemory = false
        let fm = FileManager.default
        let present = Config.models.filter { fm.fileExists(atPath: $0.path) }
        guard let best = present.first else {
            state = .failed("找不到翻译模型（~/models/hy-mt3/）"); return
        }
        label = "Hy-MT3-7B \(best.label)"

        for p in Config.knownPorts where await healthy(p) {  // reuse a server that is already up
            port = p
            if p == Config.ownPort,  // left over from an earlier run of this app: stop it on quit
               let s = try? String(contentsOfFile: Config.pidFile, encoding: .utf8),
               let pid = pid_t(s.trimmingCharacters(in: .whitespacesAndNewlines)),
               processPath(pid) == Config.llamaServer {  // the pid file may be stale after a restart
                adoptedPID = pid
            }
            state = .ready
            return
        }
        // Pick the biggest model that fits in the memory that is free right now.
        let free = availableMemoryGB()
        guard let model = force ? best : present.first(where: { free >= $0.needGB }) else {
            lowMemory = true
            state = .failed(String(format: "内存不够：现在约 %.1f GB 可用，翻译模型要 %.1f GB。先关掉占内存的程序再重试", free, present.last!.needGB))
            return
        }
        label = "Hy-MT3-7B \(model.label)"
        guard fm.isExecutableFile(atPath: Config.llamaServer) else {
            state = .failed("找不到 llama-server，请先运行 brew install llama.cpp"); return
        }
        try? fm.createDirectory(atPath: Config.logDir, withIntermediateDirectories: true)
        let logPath = Config.logDir + "/server.log"
        fm.createFile(atPath: logPath, contents: nil)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: Config.llamaServer)
        p.arguments = [
            "-m", model.path, "--alias", "hy-mt3-7b",
            "--host", "127.0.0.1", "--port", String(Config.ownPort),
            "-ngl", "99", "-c", model.ctx, "-np", "1", "-fa", "on", "--jinja",
            "--temp", "0.7", "--top-p", "0.6", "--top-k", "20", "--repeat-penalty", "1.05",
        ]
        let log = FileHandle(forWritingAtPath: logPath)
        p.standardOutput = log
        p.standardError = log
        do { try p.run() } catch {
            state = .failed("模型启动失败：\(error.localizedDescription)"); return
        }
        process = p
        port = Config.ownPort
        try? String(p.processIdentifier).write(toFile: Config.pidFile, atomically: true, encoding: .utf8)

        for _ in 0..<240 {  // up to 2 minutes
            if await healthy(port) { state = .ready; return }
            if !p.isRunning { state = .failed("模型进程退出了，详见 \(logPath)"); return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        state = .failed("模型加载超时，详见 \(logPath)")
    }

    private func healthy(_ port: Int) async -> Bool {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/health")!)
        r.timeoutInterval = 1.5
        guard let (data, resp) = try? await session.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return String(decoding: data, as: UTF8.self).contains("ok")
    }

    func stop() {
        if let p = process, p.isRunning {
            p.terminate()
            p.waitUntilExit()
        }
        if let pid = adoptedPID, processPath(pid) == Config.llamaServer { kill(pid, SIGTERM) }
        if process != nil || adoptedPID != nil {
            try? FileManager.default.removeItem(atPath: Config.pidFile)
        }
        process = nil; adoptedPID = nil
        if state == .ready || state == .starting { state = .idle }
    }
}

func buildPrompt(_ text: String, target: Lang) -> String {
    if target.id.hasPrefix("zh") || isChinese(text) {
        return "将以下文本翻译为\(target.zh)，注意只需要输出翻译后的结果，不要额外解释：\n\n\(text)"
    }
    return "Translate the following text into \(target.en). Note that you should only output the translated result without any additional explanation:\n\n\(text)"
}

func streamTranslation(_ text: String, target: Lang, base: String) -> AsyncThrowingStream<String, Error> {
    streamChat(base: base, body: [
        "model": "hy-mt3-7b", "stream": true, "max_tokens": 4096,
        "temperature": 0.7, "top_p": 0.6, "top_k": 20, "repeat_penalty": 1.05,
        "messages": [["role": "user", "content": buildPrompt(text, target: target)]],
    ])
}

/// Collects a whole streamed answer.
func translateAll(_ text: String, target: Lang, base: String) async throws -> String {
    var out = ""
    for try await piece in streamTranslation(text, target: target, base: base) { out += piece }
    return out.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// POST an OpenAI-style chat request with `stream: true` and yield the content pieces.
func streamChat(base: String, body: [String: Any], token: String = "", timeout: TimeInterval = 600) -> AsyncThrowingStream<String, Error> {
    AsyncThrowingStream { cont in
        let task = Task {
            do {
                var r = URLRequest(url: URL(string: base + "/v1/chat/completions")!)
                r.httpMethod = "POST"
                r.timeoutInterval = timeout
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                if !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
                r.httpBody = try JSONSerialization.data(withJSONObject: body)
                let (bytes, resp) = try await session.bytes(for: r)
                if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
                    throw NSError(domain: "Plum", code: h.statusCode,
                                  userInfo: [NSLocalizedDescriptionKey: "服务返回 \(h.statusCode)"])
                }
                for try await line in bytes.lines {
                    guard line.hasPrefix("data: ") else { continue }
                    let payload = line.dropFirst(6)
                    if payload == "[DONE]" { break }
                    guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
                          let choices = obj["choices"] as? [[String: Any]],
                          let delta = choices.first?["delta"] as? [String: Any],
                          let piece = delta["content"] as? String else { continue }
                    cont.yield(piece)
                }
                cont.finish()
            } catch {
                cont.finish(throwing: error)
            }
        }
        cont.onTermination = { _ in task.cancel() }
    }
}

// MARK: - Live speech (own capture + sentence detection + resident whisper-server)

/// Input devices from Core Audio (id, name), so a non-default microphone or a virtual device can be chosen.
func inputDevices() -> [(id: Int, name: String)] {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                          mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
    var out: [(Int, String)] = []
    for id in ids {
        var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var ssize: UInt32 = 0
        AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &ssize)
        guard ssize > 0 else { continue }
        var nameAddr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                  mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var nsize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        if AudioObjectGetPropertyData(id, &nameAddr, 0, nil, &nsize, &name) == noErr, let n = name?.takeRetainedValue() {
            out.append((Int(id), n as String))
        }
    }
    return out.map { (id: $0.0, name: $0.1) }
}

func debugLog(_ s: String) {
    guard UserDefaults.standard.bool(forKey: "debugLog") else { return }
    let path = Config.logDir + "/segments.log"
    let line = "\(Date().timeIntervalSince1970)\t\(s)\n"
    if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
    else { try? line.write(toFile: path, atomically: true, encoding: .utf8) }
}

func isCJK(_ u: Unicode.Scalar) -> Bool { (0x3000...0x9FFF).contains(u.value) || (0xFF00...0xFFEF).contains(u.value) }

/// Whisper sometimes loops on short clips ("Salad report. Salad report. Salad report.").
/// Drop a sentence that repeats the one before it, and a phrase repeated back to back.
func collapseRepeats(_ text: String) -> String {
    let parts = text.components(separatedBy: CharacterSet(charactersIn: ".!?。！？")).map {
        $0.trimmingCharacters(in: .whitespaces).lowercased()
    }.filter { !$0.isEmpty }
    var out = text
    if parts.count >= 2, Set(parts).count < parts.count {
        // rebuild sentence by sentence, skipping exact repeats of the previous sentence
        let re = try! NSRegularExpression(pattern: #"[^.!?。！？]+[.!?。！？]*"#)
        var kept: [String] = [], last = ""
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let piece = String(text[Range(m.range, in: text)!])
            let key = piece.trimmingCharacters(in: CharacterSet(charactersIn: " .!?。！？")).lowercased()
            if key.isEmpty || key == last { continue }
            kept.append(piece); last = key
        }
        out = kept.joined().trimmingCharacters(in: .whitespaces)
    }
    // a phrase of 2+ words / 3+ characters said three or more times in a row
    let loop = try! NSRegularExpression(pattern: #"(\p{L}.{2,}?)(?:[\s,，、]*\1){2,}"#)
    out = loop.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1")
    return out
}

/// Splits 16 kHz mono audio into sentences using energy with an adaptive noise floor.
/// Runs on the audio queue; reports through callbacks.
final class Segmenter {
    var endSilence: Double = 0.45         // seconds of quiet that end a sentence
    let frame = 480                       // 30 ms
    let softMax = 6.0, hardMax = 8.5      // long monologues are cut at a short pause, or hard at 8.5 s
    var onStart: () -> Void = {}
    var onFinal: ([Float], Date) -> Void = { _, _ in }

    private var pending: [Float] = []
    private var preroll: [Float] = []
    private var utter: [Float] = []
    private var noise: Float = 0.001
    private var inSpeech = false
    private var loud = 0, quiet = 0, voiced = 0
    private var level: Float = 0          // running loudness of the current speaker
    private var hist: [Float] = []        // loudness of the last 3 s of frames

    func reset() {
        pending = []; preroll = []; utter = []; hist = []; inSpeech = false; loud = 0; quiet = 0; voiced = 0
    }

    func feed(_ samples: [Float]) {
        pending += samples
        while pending.count >= frame {
            let f = Array(pending[0..<frame]); pending.removeFirst(frame)
            step(f)
        }
    }

    private func step(_ f: [Float]) {
        var sum: Float = 0
        for s in f { sum += s * s }
        let rms = (sum / Float(f.count)).squareRoot()
        // Background level = the quietest fifth of the last 3 s, so a TV or chatter in the room raises it too.
        hist.append(rms); if hist.count > 100 { hist.removeFirst() }
        if hist.count >= 30 {
            let floor = hist.sorted()[hist.count / 5]
            noise += (floor - noise) * (floor > noise ? 0.01 : 0.05)
        }
        let thr = max(noise * 3, 0.0025)   // quiet speech on a laptop mic is ~0.005–0.01
        if !inSpeech {
            preroll += f
            if preroll.count > frame * 10 { preroll.removeFirst(preroll.count - frame * 10) }  // keep 300 ms
            if rms > thr {
                loud += 1
                if loud >= 3 {  // 90 ms of sound starts a sentence
                    debugLog(String(format: "start rms=%.4f noise=%.4f thr=%.4f", rms, noise, thr))
                    inSpeech = true; utter = preroll; quiet = 0; voiced = loud; level = rms
                    onStart()
                }
            } else {
                loud = 0
            }
            return
        }
        utter += f
        // a pause is quiet relative to this speaker too, so a nearby voice or TV does not glue sentences together
        let endThr = max(thr * 0.6, level * 0.25)
        if rms < endThr { quiet += 1 } else { quiet = 0; voiced += 1; level = level * 0.95 + rms * 0.05 }
        let secs = Double(utter.count) / 16000
        let quietSecs = Double(quiet * frame) / 16000
        if quietSecs >= endSilence || (secs >= softMax && quietSecs >= 0.18) || secs >= hardMax {
            let keep = utter.count - max(0, quiet * frame - 4800)  // trim trailing silence, keep 300 ms
            let audio = Array(utter[0..<max(0, keep)])
            debugLog(String(format: "final len=%.2fs voiced=%.2fs noise=%.4f thr=%.4f", Double(audio.count) / 16000, Double(voiced * frame) / 16000, noise, thr))
            inSpeech = false; loud = 0; preroll = []
            if Double(voiced * frame) / 16000 >= 0.15 { onFinal(audio, Date()) } else { onFinal([], Date()) }
            utter = []
        }
    }
}

struct PlumError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Which speech-to-text model to use. 「自动」 = Qwen3-ASR when it is installed and there is memory
/// for it, otherwise Whisper. Stored in the user default `asrEngine`.
enum ASRChoice: String, CaseIterable, Identifiable {
    case auto, qwen, whisper
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "自动（优先 Qwen3-ASR）"
        case .qwen: return "Qwen3-ASR（中文更准）"
        case .whisper: return "Whisper（更省内存）"
        }
    }
    static var current: ASRChoice { ASRChoice(rawValue: UserDefaults.standard.string(forKey: "asrEngine") ?? "") ?? .auto }
}

/// The speech recogniser: Qwen3-ASR on llama-server or Whisper on whisper-server, kept in memory
/// while in use, started on first use, unloaded when idle.
@MainActor
final class Speech {
    static let shared = Speech()
    enum Backend { case qwen, whisper }
    private var process: Process?
    private(set) var ready = false
    /// The model that is loaded now (nil = none).
    private(set) var backend: Backend?
    /// Why 「自动」 fell back to Whisper, shown once in the status line.
    private(set) var note: String?
    var base: String { "http://127.0.0.1:\(backend == .qwen ? Config.asrPort : Config.whisperPort)" }
    var label: String { backend == .qwen ? "Qwen3-ASR" : "Whisper" }

    private(set) var lastUsed = Date()

    /// The model to load for the current choice, or an error message.
    /// `alsoNeedGB`: memory another model still has to load into (the translation model for 实时语音),
    /// so 「自动」 does not take memory that the translation model will need a moment later.
    private func wanted(alsoNeedGB: Double) async -> Result<Backend, PlumError> {
        let qwenUp = await alive(Config.asrPort, path: "/health")
        switch ASRChoice.current {
        case .whisper: note = nil; return .success(.whisper)
        case .qwen:
            note = nil
            guard Config.asrInstalled else { return .failure(PlumError("找不到 Qwen3-ASR 模型：\(Config.asrModel)，运行 deploy/setup.sh 下载，或在「…」菜单里改用 Whisper")) }
            return .success(.qwen)
        case .auto:
            guard Config.asrInstalled else { note = nil; return .success(.whisper) }
            let free = availableMemoryGB()
            if qwenUp || free >= 3.5 + alsoNeedGB { note = nil; return .success(.qwen) }
            note = alsoNeedGB > 0
                ? String(format: "内存约 %.1f GB，放不下 Qwen3-ASR 和翻译模型，这次用 Whisper 识别", free)
                : String(format: "内存紧张（约 %.1f GB 可用），这次用 Whisper 识别", free)
            return .success(.whisper)
        }
    }

    func ensure(alsoNeedGB: Double = 0) async -> String? {
        lastUsed = Date()
        let want: Backend
        switch await wanted(alsoNeedGB: alsoNeedGB) {
        case .failure(let e): return e.message
        case .success(let b): want = b
        }
        if ready, backend == want { return nil }
        if ready { stop() }  // the choice changed: swap models
        return want == .qwen ? await startQwen() : await startWhisper()
    }

    private func startQwen() async -> String? {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: Config.llamaServer) else { return "找不到 llama-server，请先运行 brew install llama.cpp" }
        backend = .qwen
        if !(await alive(Config.asrPort, path: "/health")) {
            let free = availableMemoryGB()
            if free < 3.5 { backend = nil; return String(format: "内存不够：现在约 %.1f GB 可用，Qwen3-ASR 要约 3.5 GB。先关掉占内存的程序，或在「…」菜单里改用 Whisper", free) }
            // Short context and batches: a sentence is at most ~30 s of audio; this keeps it at ~3 GB.
            let err = launch(Config.llamaServer, log: "qwen-asr.log", args: [
                "-m", Config.asrModel, "--mmproj", Config.asrProjector, "--host", "127.0.0.1", "--port", String(Config.asrPort),
                "-ngl", "99", "-c", "1024", "-b", "512", "-ub", "512", "-np", "1", "--temp", "0", "--no-webui"])
            if let err { backend = nil; return err }
            if let err = await waitAlive(Config.asrPort, path: "/health", log: "qwen-asr.log") { backend = nil; return err }
        }
        _ = try? await transcribeQwen([Float](repeating: 0, count: 16000))  // first request builds the GPU graphs
        ready = true
        return nil
    }

    private func startWhisper() async -> String? {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: Config.whisperServer) else { return "找不到 whisper-server，请先运行 brew install whisper-cpp" }
        guard fm.fileExists(atPath: Config.whisperModel) else { return "找不到语音模型：\(Config.whisperModel)" }
        backend = .whisper
        if !(await alive(Config.whisperPort, path: "/")) {
            let free = availableMemoryGB()
            if free < 1.5 { backend = nil; return String(format: "内存不够：现在约 %.1f GB 可用，语音模型要约 1.5 GB。先关掉占内存的程序", free) }
            // keep timestamps on: without them short clips loop ("Okay. Okay. Okay…")
            let err = launch(Config.whisperServer, log: "whisper.log", args: [
                "-m", Config.whisperModel, "--host", "127.0.0.1", "--port", String(Config.whisperPort), "-t", "4", "-nf", "-l", "auto"])
            if let err { backend = nil; return err }
            if let err = await waitAlive(Config.whisperPort, path: "/", log: "whisper.log") { backend = nil; return err }
        }
        // Compile the GPU graph for each window size now, so the first sentences are not slow.
        let silence = [Float](repeating: 0, count: 16000)
        for ctx in Speech.buckets.prefix(3) { _ = try? await transcribe(silence, language: "en", ctx: ctx) }
        ready = true
        return nil
    }

    private func launch(_ exe: String, log name: String, args: [String]) -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: Config.logDir, withIntermediateDirectories: true)
        let logPath = Config.logDir + "/" + name
        fm.createFile(atPath: logPath, contents: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let log = FileHandle(forWritingAtPath: logPath)
        p.standardOutput = log; p.standardError = log
        do { try p.run() } catch { return "语音识别启动失败：\(error.localizedDescription)" }
        process = p
        return nil
    }

    private func waitAlive(_ port: Int, path: String, log: String) async -> String? {
        for _ in 0..<240 {  // up to 60 s
            if await alive(port, path: path) { return nil }
            if let p = process, !p.isRunning { process = nil; return "语音识别进程退出了，详见 \(Config.logDir)/\(log)" }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return "语音模型加载超时，详见 \(Config.logDir)/\(log)"
    }

    private func alive(_ port: Int, path: String) async -> Bool {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        r.timeoutInterval = 1
        guard let (_, resp) = try? await session.data(for: r) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200  // llama-server answers 503 while loading
    }

    /// Encoder window sizes (1500 = 30 s). Each sentence uses the smallest that covers it with a margin:
    /// on an M1 that is ~0.7 s for a short sentence instead of ~4.2 s for the full window.
    /// Nothing below 384: smaller windows make Whisper loop or cut off short sentences.
    static let buckets = [384, 512, 768, 1500]
    static func bucket(for seconds: Double) -> Int {
        let need = Int(seconds * 50 * 1.15) + 64
        return buckets.first { $0 >= need } ?? 1500
    }

    /// Transcribe a sentence. If Whisper's text is far longer than anyone can say in that time,
    /// it has looped: redo it once with a wider window and keep the shorter result.
    /// `prompt` (a style hint) is only used by Whisper; Qwen3-ASR detects the language itself.
    func recognize(_ samples: [Float], language: String, prompt: String? = nil) async throws -> String {
        lastUsed = Date()
        if backend == .qwen { return try await transcribeQwen(samples) }
        let secs = Double(samples.count) / 16000
        let ctx = Speech.bucket(for: secs)
        let text = try await transcribe(samples, language: language, ctx: ctx, prompt: prompt)
        guard Speech.tooLong(text, seconds: secs),
              let wider = Speech.buckets.first(where: { $0 >= ctx * 2 }) else { return text }
        let again = (try? await transcribe(samples, language: language, ctx: wider, prompt: prompt)) ?? text
        return again.count < text.count ? again : text
    }

    static func tooLong(_ text: String, seconds: Double) -> Bool {
        let cjk = text.unicodeScalars.filter { (0x3400...0x9FFF).contains($0.value) }.count
        let other = text.count - cjk
        // people say at most ~7 Chinese characters or ~22 letters a second
        return Double(cjk) > seconds * 8 + 6 || Double(other) > seconds * 25 + 20
    }

    func transcribe(_ samples: [Float], language: String, ctx: Int? = nil, prompt: String? = nil) async throws -> String {
        lastUsed = Date()
        let secs = Double(samples.count) / 16000
        var r = URLRequest(url: URL(string: base + "/inference")!)
        r.httpMethod = "POST"
        let boundary = "plum\(UUID().uuidString)"
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("response_format", "json")
        field("temperature", "0.0")
        field("temperature_inc", "0.0")
        field("language", language)
        field("audio_ctx", String(ctx ?? Speech.bucket(for: secs)))
        if let prompt, !prompt.isEmpty { field("prompt", prompt) }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav(samples))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        r.httpBody = body
        let (data, _) = try await session.data(for: r)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        // with timestamps on, each segment comes back on its own line
        var joined = ""
        for line in (obj?["text"] as? String ?? "").split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if let last = joined.unicodeScalars.last, let first = t.unicodeScalars.first,
               !(isCJK(last) && isCJK(first)) { joined += " " }
            joined += t
        }
        return collapseRepeats(joined)
    }

    /// Qwen3-ASR through llama-server's chat endpoint, audio sent inline as WAV.
    func transcribeQwen(_ samples: [Float]) async throws -> String {
        lastUsed = Date()
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(Config.asrPort)/v1/chat/completions")!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let secs = Double(samples.count) / 16000
        let audio: [String: Any] = ["type": "input_audio", "input_audio": ["data": wav(samples).base64EncodedString(), "format": "wav"]]
        let body: [String: Any] = ["messages": [["role": "user", "content": [audio]]], "temperature": 0,
                                   "max_tokens": Int(secs * 12) + 32]  // ~8 Chinese characters a second at most
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await session.data(for: r)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let msg = ((obj?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String ?? ""
        // Some builds answer "language Chinese<asr_text>…": keep only the text.
        let text = msg.components(separatedBy: "<asr_text>").last ?? msg
        return collapseRepeats(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func wav(_ s: [Float]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + s.count * 2)); d.append("WAVEfmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(s.count * 2))
        var pcm = [Int16](repeating: 0, count: s.count)
        for i in 0..<s.count { pcm[i] = Int16(max(-1, min(1, s[i])) * 32767) }
        pcm.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
        return d
    }

    func stop() {
        if let p = process, p.isRunning { p.terminate() }
        process = nil; ready = false; backend = nil
    }
}

/// Microphone → 16 kHz mono samples, handed to `onSamples` on `queue`.
/// For tests and screenshots on a Mac without a microphone, `defaults write local.plum.translate testWAV <file>`
/// (or the PLUM_TEST_WAV environment variable) plays that file through the same path in real time instead.
final class MicCapture {
    private let engine = AVAudioEngine()
    private var fileFeed: DispatchWorkItem?

    static var testFile: String? {
        let s = ProcessInfo.processInfo.environment["PLUM_TEST_WAV"] ?? UserDefaults.standard.string(forKey: "testWAV")
        return (s?.isEmpty ?? true) ? nil : s
    }

    /// Returns an error message, or nil once audio is flowing.
    func start(device: Int, queue: DispatchQueue, onSamples: @escaping ([Float]) -> Void) -> String? {
        if let f = MicCapture.testFile { return startFile(f, queue: queue, onSamples: onSamples) }
        let input = engine.inputNode
        if device >= 0, let unit = input.audioUnit {
            var id = AudioDeviceID(device)
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                 &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let inFmt = input.outputFormat(forBus: 0)
        guard inFmt.sampleRate > 0, inFmt.channelCount > 0,
              let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: inFmt, to: outFmt) else {
            return "这个输入设备打不开（Mac mini 没有内置麦克风，请接上话筒或耳麦）"
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: inFmt) { buf, _ in
            let cap = AVAudioFrameCount(Double(buf.frameLength) * 16000 / inFmt.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: cap) else { return }
            var fed = false
            var err: NSError?
            conv.convert(to: out, error: &err) { _, st in
                if fed { st.pointee = .noDataNow; return nil }
                fed = true; st.pointee = .haveData; return buf
            }
            guard let ch = out.floatChannelData, out.frameLength > 0 else { return }
            let samples = Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
            queue.async { onSamples(samples) }
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            return "麦克风启动失败：\(error.localizedDescription)"
        }
        return nil
    }

    private func startFile(_ path: String, queue: DispatchQueue, onSamples: @escaping ([Float]) -> Void) -> String? {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
              let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: file.processingFormat, to: outFmt),
              let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: inBuf)) != nil,
              let out = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: AVAudioFrameCount(Double(file.length) * 16000 / file.processingFormat.sampleRate) + 1024)
        else { return "测试音频打不开：\(path)" }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, st in
            if fed { st.pointee = .endOfStream; return nil }
            fed = true; st.pointee = .haveData; return inBuf
        }
        let all = Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
            + [Float](repeating: 0, count: 16000 * 2)  // trailing quiet so the last sentence ends
        var item: DispatchWorkItem!
        item = DispatchWorkItem {
            var i = 0
            while i < all.count, !item.isCancelled {
                let chunk = Array(all[i..<min(i + 2048, all.count)]); i += 2048
                queue.async { onSamples(chunk) }
                Thread.sleep(forTimeInterval: 2048.0 / 16000)
            }
        }
        fileFeed = item
        DispatchQueue.global(qos: .userInitiated).async(execute: item)
        return nil
    }

    func stop() {
        fileFeed?.cancel(); fileFeed = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// Ask for the microphone if needed, then run `go`; `denied` gets a message otherwise.
@MainActor
func withMicrophone(_ go: @escaping @MainActor () -> Void, denied: @escaping @MainActor (String) -> Void) {
    let msg = "没有麦克风权限：到「系统设置 → 隐私与安全性 → 麦克风」打开「梅花翻译」"
    if MicCapture.testFile != nil { go(); return }
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: go()
    case .notDetermined:
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            Task { @MainActor in ok ? go() : denied(msg) }
        }
    default: denied(msg)
    }
}

@MainActor
final class Live: ObservableObject {
    static let shared = Live()

    struct Entry: Identifiable {
        let id = UUID()
        let time = Date()
        var source = ""
        var translation = ""
        var partial = true
        var done = false
        var spokenEnd: Date?
        var timing = ""
    }

    @Published var entries: [Entry] = []
    @Published var running = false
    @Published var status = "点「开始」后说话，每句话说完稍停一下就会翻译"
    @Published var devices: [(id: Int, name: String)] = []

    private let mic = MicCapture()
    private let segmenter = Segmenter()
    private let audioQueue = DispatchQueue(label: "plum.audio")
    private var spoken = "auto"
    private var targetID = "auto"
    private var current: UUID?               // entry being spoken right now
    private var finals: [(UUID, [Float])] = []
    private var asrBusy = false
    private var pending: [UUID] = []
    private var translating = false

    func loadDevices() { devices = inputDevices() }
    func setTarget(_ id: String) { targetID = id }
    func setSensitivity(_ s: Double) { audioQueue.async { self.segmenter.endSilence = s } }

    func start(device: Int, spoken: String, target: String, endSilence: Double) {
        guard !running else { return }
        Dictation.shared.stop()  // one capture at a time
        self.spoken = spoken; targetID = target
        status = "请在弹窗里允许使用麦克风"
        withMicrophone({ Task { await Live.shared.begin(device: device, endSilence: endSilence) } },
                       denied: { Live.shared.status = $0 })
    }

    private func begin(device: Int, endSilence: Double) async {
        running = true
        if !Speech.shared.ready { status = "正在加载语音模型（第一次约 5–10 秒）…" }
        // Leave room for the translation model, which loads with the first sentence.
        if let err = await Speech.shared.ensure(alsoNeedGB: Engine.shared.state == .ready ? 0 : Engine.shared.smallestNeedGB) {
            status = err; running = false; return
        }
        guard running else { return }

        let seg = segmenter
        audioQueue.sync {
            seg.reset(); seg.endSilence = endSilence
            seg.onStart = { Task { @MainActor in Live.shared.speechStarted() } }
            seg.onFinal = { a, t in Task { @MainActor in Live.shared.finalAudio(a, end: t) } }
        }
        if let err = mic.start(device: device, queue: audioQueue, onSamples: { seg.feed($0) }) {
            status = err; running = false; return
        }
        status = "正在听（\(Speech.shared.label)）…说完一句稍停一下" + (Speech.shared.note.map { "。\($0)" } ?? "")
    }

    func stop() {
        guard running else { return }
        running = false
        mic.stop()
        if let id = current, let i = entries.firstIndex(where: { $0.id == id }), entries[i].partial { entries.remove(at: i) }
        current = nil
        status = "已停止"
    }

    func shutdown() { stop(); Speech.shared.stop() }

    // MARK: speech events (main actor)

    private func speechStarted() {
        guard running else { return }
        let e = Entry()
        entries.append(e)
        current = e.id
    }

    private func finalAudio(_ a: [Float], end: Date) {
        guard let id = current else { return }
        current = nil
        if a.isEmpty {  // too short to be speech
            entries.removeAll { $0.id == id && $0.partial }
            return
        }
        if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].spokenEnd = end }
        finals.append((id, a))
        kickASR()
    }

    /// One recognition at a time, in the order the sentences were spoken.
    private func kickASR() {
        guard !asrBusy else { return }
        if !finals.isEmpty {
            let (id, a) = finals.removeFirst()
            asrBusy = true
            Task { @MainActor in
                let text = (try? await Speech.shared.recognize(a, language: spoken)) ?? ""
                if let i = entries.firstIndex(where: { $0.id == id }) {
                    if text.isEmpty || Live.isJunk(text) {
                        entries.remove(at: i)
                    } else {
                        entries[i].source = text
                        entries[i].partial = false
                        if let end = entries[i].spokenEnd {
                            entries[i].timing = String(format: "识别 %.1fs", Date().timeIntervalSince(end))
                        }
                        pending.append(id)
                        pump()
                    }
                }
                asrBusy = false
                kickASR()
            }
        }
    }

    /// Translate finished sentences in order, streaming each translation as it is generated.
    private func pump() {
        guard !translating, !pending.isEmpty else { return }
        switch Engine.shared.state {
        case .ready: Engine.shared.touch()
        case .failed(let msg):  // show why instead of waiting forever
            let id = pending.removeFirst()
            if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].translation = "（没有翻译：\(msg)）"; entries[i].done = true }
            pump(); return
        default:
            Engine.shared.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Live.shared.pump() }
            return
        }
        let id = pending.removeFirst()
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { pump(); return }
        translating = true
        let text = entries[idx].source
        let target = resolveTarget(targetID, for: text)
        Task { @MainActor in
            var first = true
            do {
                for try await piece in streamTranslation(text, target: target, base: Engine.shared.base) {
                    if let i = entries.firstIndex(where: { $0.id == id }) {
                        entries[i].translation += piece
                        if first, let end = entries[i].spokenEnd, !piece.trimmingCharacters(in: .whitespaces).isEmpty {
                            first = false
                            entries[i].timing += String(format: " · 首字 %.1fs", Date().timeIntervalSince(end))
                        }
                    }
                }
            } catch {
                if let i = entries.firstIndex(where: { $0.id == id }) {
                    entries[i].translation = "（翻译失败：\(error.localizedDescription)）"
                }
            }
            if let i = entries.firstIndex(where: { $0.id == id }) {
                entries[i].translation = entries[i].translation.trimmingCharacters(in: .whitespacesAndNewlines)
                entries[i].done = true
                if let end = entries[i].spokenEnd {
                    entries[i].timing += String(format: " · 整句 %.1fs", Date().timeIntervalSince(end))
                    appendTimingLog(entries[i])
                }
            }
            translating = false
            pump()
        }
    }

    private func appendTimingLog(_ e: Entry) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))\t\(e.timing)\t\(e.source.count) 字\n"  // timings only, not what was said
        let path = Config.logDir + "/latency.log"
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.write(toFile: path, atomically: true, encoding: .utf8) }
    }

    var transcript: String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        return entries.filter { !$0.partial }.map { "[\(f.string(from: $0.time))] \($0.source)\n\($0.translation)" }
            .joined(separator: "\n\n")
    }

    func save() -> String? {
        guard entries.contains(where: { !$0.partial }) else { return nil }
        try? FileManager.default.createDirectory(atPath: Config.recordDir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmm"
        let path = Config.recordDir + "/同传_\(f.string(from: Date())).md"
        let body = "# 实时语音翻译记录 \(f.string(from: Date()))\n\n" + transcript + "\n"
        return (try? body.write(toFile: path, atomically: true, encoding: .utf8)) != nil ? path : nil
    }
}

// MARK: - Views

let plum = Color(red: 0.80, green: 0.22, blue: 0.36)

struct ContentView: View {
    @ObservedObject var engine = Engine.shared
    @State private var mode = 0
    @State private var targetID = "auto"

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Picker("", selection: $mode) {
                    Text("文字翻译").tag(0)
                    Text("实时语音").tag(1)
                    Text("文档校对").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                statusView
                Spacer()
                Button { DictationPanel.shared.toggle() } label: {
                    Label("语音输入悬浮窗", systemImage: "mic.badge.plus")
                }
                .help("打开一个总在最前面的小窗：对着话筒说话，文字直接输入到 Pages、Word 等正在编辑的文档里（快捷键 ⌃⌥D）")
                if mode != 2 {
                    Picker("译为", selection: $targetID) {
                        Text("自动（中⇄英）").tag("auto")
                        Divider()
                        ForEach(languages) { Text($0.zh).tag($0.id) }
                    }
                    .frame(width: 190)
                    .onChange(of: targetID) { Live.shared.setTarget($0) }
                }
            }
            if case .failed(let msg) = engine.state { failureBar(msg) }
            switch mode {
            case 0: TextPane(targetID: targetID)
            case 1: LivePane(targetID: targetID)
            default: ProofreadPane()
            }
        }
        .padding(14)
        .frame(minWidth: 900, minHeight: 560)
    }

    @ViewBuilder private var statusView: some View {
        switch engine.state {
        case .idle:
            HStack(spacing: 6) {
                Circle().fill(.gray).frame(width: 8, height: 8)
                Text("翻译模型未加载").foregroundStyle(.secondary).lineLimit(1).fixedSize()
                Button("现在加载") { engine.start() }.controlSize(.small)
            }
            .help("用到时自动加载。为了省内存，打开 App 时不加载翻译模型（Q8 约 9 GB、Q4 约 5 GB），闲置 10 分钟后自动卸载")
        case .starting:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("模型加载中…") }
        case .ready:
            HStack(spacing: 6) {
                Circle().fill(.green).frame(width: 8, height: 8)
                Text("就绪 · \(engine.label)").foregroundStyle(.secondary)
            }
        case .failed:
            HStack(spacing: 6) {
                Circle().fill(.red).frame(width: 8, height: 8)
                Text(engine.lowMemory ? "内存不够，没加载" : "翻译模型没加载").foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
            }
        }
    }

    /// The full reason under the toolbar, where it has room, with what can be done about it.
    private func failureBar(_ msg: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(msg).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("重试") { engine.start() }
            if engine.lowMemory {
                Button("仍然加载") { engine.start(force: true) }
                    .help("内存紧张时强行加载可能让整台 Mac 卡住，建议先关掉其他大程序")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.12)))
    }
}

struct TextPane: View {
    @ObservedObject var engine = Engine.shared
    let targetID: String
    @State private var source = ""
    @State private var output = ""
    @State private var job: Task<Void, Never>?
    @State private var info = ""

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                box(title: "原文", text: $source) {
                    Button("粘贴") { source = NSPasteboard.general.string(forType: .string) ?? source }
                    Button("清空") { source = ""; output = ""; info = "" }
                }
                box(title: "译文 · \(resolveTarget(targetID, for: source).zh)", text: $output) {
                    Button("复制") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(output, forType: .string)
                    }.disabled(output.isEmpty)
                }
            }
            HStack {
                Text(info).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if job != nil {
                    Button("停止") { job?.cancel(); job = nil }
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button("翻译  ⌘↩") { translate() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .tint(plum)
                        .disabled(engine.state == .starting || source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func box<B: View>(title: String, text: Binding<String>, @ViewBuilder buttons: () -> B) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text(title).font(.headline); Spacer(); buttons() }
            TextEditor(text: text)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        }
    }

    private func translate() {
        let text = source
        let target = resolveTarget(targetID, for: text)
        output = ""
        info = "翻译中…"
        let started = Date()
        job = Task { @MainActor in
            if engine.state != .ready { info = "正在加载翻译模型…" }
            guard await engine.ensureReady() else {
                if case .failed(let m) = engine.state { info = m }
                job = nil; return
            }
            info = "翻译中…"
            do {
                for try await piece in streamTranslation(text, target: target, base: engine.base) {
                    output += piece
                }
                output = output.trimmingCharacters(in: .whitespacesAndNewlines)
                info = String(format: "用时 %.1f 秒", Date().timeIntervalSince(started))
            } catch {
                info = Task.isCancelled ? "已停止" : "出错：\(error.localizedDescription)"
            }
            job = nil
        }
    }
}

/// Pause lengths (seconds) that end a sentence.
let pauseSteps: [Double] = [0.25, 0.3, 0.35, 0.45, 0.6, 0.8, 1.0, 1.5]

struct LivePane: View {
    @ObservedObject var live = Live.shared
    @ObservedObject var engine = Engine.shared
    let targetID: String
    @State private var device = -1
    @State private var spoken = "auto"
    @AppStorage("endSilence") private var endSilence = 0.45   // remembered between launches
    @State private var note = ""

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Picker("输入", selection: $device) {
                    Text("系统默认输入").tag(-1)
                    ForEach(live.devices, id: \.id) { Text($0.name).tag($0.id) }
                }
                .frame(width: 250)
                .disabled(live.running)
                Picker("说的语言", selection: $spoken) {
                    ForEach(spokenLanguages, id: \.0) { Text($0.1).tag($0.0) }
                }
                .frame(width: 170)
                .disabled(live.running)
                Picker("停顿多久算一句", selection: $endSilence) {
                    ForEach(pauseSteps, id: \.self) { s in
                        Text(String(format: "%.2g 秒", s) + (s == 0.45 ? "（推荐）" : s <= 0.3 ? "（最快，可能断半句）" : s >= 1.0 ? "（适合慢慢说）" : ""))
                            .tag(s)
                    }
                }
                .frame(width: 290)
                .help("说完话后停顿多久就当作一句话结束、马上翻译。越短越快，但说话中间停顿时可能把一句话切成两半。")
                .onChange(of: endSilence) { live.setSensitivity($0) }
                Spacer()
                if live.running {
                    Button { live.stop() } label: { Label("停止", systemImage: "stop.fill") }
                        .buttonStyle(.borderedProminent).tint(.gray)
                } else {
                    Button { live.start(device: device, spoken: spoken, target: targetID, endSilence: endSilence) } label: {
                        Label("开始", systemImage: "mic.fill")
                    }
                    .buttonStyle(.borderedProminent).tint(plum)
                }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(live.entries) { e in
                            VStack(alignment: .leading, spacing: 4) {
                                if e.partial {
                                    Text(e.source.isEmpty ? "正在听…" : e.source)
                                        .font(.system(size: 14)).italic().foregroundStyle(.tertiary)
                                } else {
                                    Text(e.source).font(.system(size: 14)).foregroundStyle(.secondary)
                                    Text(e.translation.isEmpty ? "…" : e.translation)
                                        .font(.system(size: 18, weight: .medium))
                                    if !e.timing.isEmpty {
                                        Text(e.timing).font(.system(size: 11)).foregroundStyle(.tertiary)
                                    }
                                }
                            }
                            .textSelection(.enabled)
                            .id(e.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                .onChange(of: (live.entries.last?.translation ?? "") + (live.entries.last?.source ?? "")) { _ in
                    if let last = live.entries.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }

            HStack {
                if live.running { Circle().fill(.red).frame(width: 8, height: 8) }
                Text(note.isEmpty ? live.status : note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("复制全部") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(live.transcript, forType: .string)
                }.disabled(live.entries.isEmpty)
                Button("保存记录") {
                    if let p = live.save() { note = "已保存：\(p)" }
                }.disabled(live.entries.isEmpty)
                Button("清空") { live.entries.removeAll(); note = "" }.disabled(live.entries.isEmpty)
            }
        }
        .onAppear {
            live.setTarget(targetID)
            live.loadDevices()
        }
    }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var housekeeping: Timer?

    /// plumtranslate://dictation/start|stop|toggle, plumtranslate://panel/show|hide|toggle,
    /// plumtranslate://proofread/selection — for Shortcuts, Karabiner, or `open -g` from a script.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
    }

    @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: s), url.scheme == "plumtranslate" else { return }
        let action = (url.host ?? "") + url.path
        switch action {
        case "dictation/start": DictationPanel.shared.show(); Dictation.shared.start()
        case "dictation/stop": Dictation.shared.stop()
        case "dictation/toggle": DictationPanel.shared.show(); Dictation.shared.toggle()
        case "panel/show": DictationPanel.shared.show()
        case "panel/hide": DictationPanel.shared.hide()
        case "panel/toggle": DictationPanel.shared.toggle()
        case "proofread/selection": DictationPanel.shared.show(); SelectionProofread.shared.start()
        default: break
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Models load when first used and are unloaded after `Config.idleMinutes` of no use.
        housekeeping = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in
                let busy = Live.shared.running || Dictation.shared.running
                Engine.shared.unloadIfIdle(busy: busy || Dictation.shared.translating)
                if !busy, Config.idleMinutes > 0, Speech.shared.ready,
                   Date().timeIntervalSince(Speech.shared.lastUsed) > Config.idleMinutes * 60 { Speech.shared.stop() }
            }
        }
        // ⌃⌥D anywhere: open the dictation panel and start / stop listening.
        HotKey.register(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(controlKey | optionKey)) {
            DictationPanel.shared.show()
            Dictation.shared.toggle()
        }
        if UserDefaults.standard.bool(forKey: "openDictationPanel") { DictationPanel.shared.show() }
    }
    func applicationWillTerminate(_ notification: Notification) {
        Dictation.shared.stop()
        Live.shared.shutdown()
        Engine.shared.stop()
    }
    /// Quit with the main window, unless the dictation panel is still open.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !DictationPanel.shared.isVisible
    }
}

@main
struct PlumTranslateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Window("梅花翻译", id: "main") {
            ContentView()
        }
        .windowResizability(.contentMinSize)
    }
}
