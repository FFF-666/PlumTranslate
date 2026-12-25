// 梅花转译 — 首次启动时把本地模型下载到 ~/models（下载后逐个核对 SHA-256）。
// 安装包（deploy/make-pkg.sh）只装 App；第一次打开，这个文件负责把后端的模型库补齐。
import CryptoKit
import Foundation

struct ModelAsset: Identifiable {
    let id: String
    let title: String
    let note: String
    let path: String
    let sha256: String
    let bytes: Int64
    let remote: String          // path after the host, e.g. tencent/Hy-MT3-7B-GGUF/resolve/main/…

    var filename: String { (path as NSString).lastPathComponent }

    var sizeText: String {
        let gb = Double(bytes) / 1_073_741_824
        return gb >= 1
            ? String(format: "%.1f GB", gb)
            : String(format: "%.0f MB", Double(bytes) / 1_048_576)
    }
}

struct ModelDownloadError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class ModelSetup: ObservableObject {
    static let shared = ModelSetup()

    @Published var installed = false
    @Published var active = false
    @Published var progress = 0.0
    @Published var statusLine = "准备下载…"
    @Published var failed: String?
    @Published var depsReady = false
    @Published var depsInstalling = false
    @Published var depsLine = ""
    @Published var quant: String

    private let fm = FileManager.default
    private var job: Task<Void, Never>?

    init() {
        let stored = UserDefaults.standard.string(forKey: "modelQuant") ?? "q4"
        quant = stored == "q8" ? "q8" : "q4"
        refresh()
    }

    // 和 deploy/setup.sh 里是同一组文件、同一组 SHA-256。
    private static let qwenRepo = "ggml-org/Qwen3-ASR-1.7B-GGUF/resolve/main/"
    private static let whisperRepo = "ggerganov/whisper.cpp/resolve/main/"
    private static let mtRepo = "tencent/Hy-MT3-7B-GGUF/resolve/main/"

    var qwen: ModelAsset {
        ModelAsset(id: "qwen-asr", title: "Qwen3-ASR-1.7B", note: "语音识别 · 中文更准",
                   path: Config.asrModel,
                   sha256: "cd5f5ce9d7c9c03ff47d54d7f2726e63a39e61e3001640c5d08b6e4d3aed1e6d",
                   bytes: 2_165_035_232, remote: Self.qwenRepo + "Qwen3-ASR-1.7B-Q8_0.gguf")
    }
    var qwenProjector: ModelAsset {
        ModelAsset(id: "qwen-mmproj", title: "Qwen3-ASR 音频编码器", note: "语音识别 · Qwen3-ASR 的一部分",
                   path: Config.asrProjector,
                   sha256: "24eaf9a96fa94fe36ed0c1de68d44cccdb3f2229ee614e5b1b5bab951bc37883",
                   bytes: 355_709_376, remote: Self.qwenRepo + "mmproj-Qwen3-ASR-1.7B-Q8_0.gguf")
    }
    var whisper: ModelAsset {
        ModelAsset(id: "whisper", title: "Whisper large-v3-turbo", note: "语音识别 · 备用，更省内存",
                   path: Config.whisperModel,
                   sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",
                   bytes: 574_041_195, remote: Self.whisperRepo + "ggml-large-v3-turbo-q5_0.bin")
    }
    func translationAsset(_ q: String) -> ModelAsset {
        if q == "q8" {
            return ModelAsset(id: "mt-q8", title: "Hy-MT3-7B Q8_0", note: "翻译模型 · 质量更高，约 8.1 GB",
                              path: Config.home + "/models/hy-mt3/Hy-MT3-7B-Q8_0.gguf",
                              sha256: "f116ef733c802630375183ba5f6c8f92506f2d354ed708f5b2b9efb7cf621849",
                              bytes: 8_725_748_608, remote: Self.mtRepo + "Hy-MT3-7B-Q8_0.gguf")
        }
        return ModelAsset(id: "mt-q4", title: "Hy-MT3-7B Q4_K_M", note: "翻译模型 · 省内存，推荐 16 GB 的 Mac",
                          path: Config.home + "/models/hy-mt3/Hy-MT3-7B-Q4_K_M.gguf",
                          sha256: "e08a5098918c6615e1a84fbe714637237bfdc832e17761bdde4bb65878eb17c9",
                          bytes: 5_145_531_232, remote: Self.mtRepo + "Hy-MT3-7B-Q4_K_M.gguf")
    }

    /// 这组里包含「首选语音模型 + 备用 Whisper + 所选翻译模型」。
    var assets: [ModelAsset] { [qwen, qwenProjector, whisper, translationAsset(quant)] }

    /// 界面展示用：若本机已安装另一档翻译模型（如已装 Q8 但默认选中 Q4），展示实际已安装的那一档。
    var displayAssets: [ModelAsset] {
        let mt: ModelAsset
        if let existing = Config.models.first(where: { fm.fileExists(atPath: $0.path) }) {
            mt = translationAsset(existing.label.lowercased())
        } else {
            mt = translationAsset(quant)
        }
        return [qwen, qwenProjector, whisper, mt]
    }

    var translationReady: Bool {
        Config.models.contains { fm.fileExists(atPath: $0.path) }
    }
    var speechReady: Bool {
        Config.asrInstalled || fm.fileExists(atPath: Config.whisperModel)
    }
    var brewAvailable: Bool { fm.isExecutableFile(atPath: "/opt/homebrew/bin/brew") }

    func refresh() {
        installed = translationReady && speechReady
        depsReady = fm.isExecutableFile(atPath: Config.llamaServer) && fm.isExecutableFile(atPath: Config.whisperServer)
    }

    func exists(_ a: ModelAsset) -> Bool { fm.fileExists(atPath: a.path) }

    /// What is still missing. If a machine already has the other quant, the translation model is fine.
    var missingAssets: [ModelAsset] {
        var out: [ModelAsset] = []
        if !Config.asrInstalled {
            out += [qwen, qwenProjector].filter { !fm.fileExists(atPath: $0.path) }
        }
        if !fm.fileExists(atPath: Config.whisperModel) { out.append(whisper) }
        if !translationReady { out.append(translationAsset(quant)) }
        return out
    }

    var missingBytes: Int64 { missingAssets.reduce(0) { $0 + $1.bytes } }
    var missingSizeText: String {
        let gb = Double(missingBytes) / 1_073_741_824
        return gb >= 0.95 ? String(format: "%.1f GB", gb) : String(format: "%.0f MB", Double(missingBytes) / 1_048_576)
    }

    func setQuant(_ q: String) {
        guard q == "q4" || q == "q8" else { return }
        quant = q
        UserDefaults.standard.set(q, forKey: "modelQuant")
    }

    func start() {
        guard !active else { return }
        refresh()
        let list = missingAssets
        guard !list.isEmpty else { progress = 1; return }
        active = true
        failed = nil
        progress = 0
        statusLine = "准备下载…"
        job = Task { await run(list) }
    }

    func cancel() {
        job?.cancel()
        job = nil
        active = false
        statusLine = "已取消，可随时继续下载"
    }

    private func run(_ list: [ModelAsset]) async {
        let total = list.reduce(0.0) { $0 + Double($1.bytes) }
        var completed = 0.0
        for a in list {
            if Task.isCancelled { break }
            statusLine = "正在下载 \(a.title)…"
            do {
                try await download(a) { [weak self] fraction in
                    Task { @MainActor in
                        self?.progress = (completed + fraction * Double(a.bytes)) / max(total, 1)
                    }
                }
                completed += Double(a.bytes)
                progress = completed / max(total, 1)
            } catch is CancellationError {
                break
            } catch {
                if Task.isCancelled { break }
                failed = "\(a.title) 下载失败：\(error.localizedDescription)"
                active = false
                return
            }
        }
        active = false
        if failed == nil, !Task.isCancelled {
            refresh()
            statusLine = installed ? "本地模型已就绪" : "还有模型未就绪"
        }
    }

    /// Try the mirror first, then the official Hugging Face host. Downloads to a temp file and only
    /// moves it into ~/models after the SHA-256 matches.
    private func download(_ asset: ModelAsset, onChange: @escaping (Double) -> Void) async throws {
        let dest = URL(fileURLWithPath: asset.path)
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        var lastError: Error?
        for (index, host) in ["https://hf-mirror.com", "https://huggingface.co"].enumerated() {
            do {
                try Task.checkCancellation()
                guard let url = URL(string: host + "/" + asset.remote) else { continue }
                var request = URLRequest(url: url)
                request.timeoutInterval = 3600
                statusLine = "正在下载 \(asset.title) · \(index == 0 ? "hf-mirror.com" : "huggingface.co")"
                let session = URLSession(configuration: .ephemeral)
                defer { session.finishTasksAndInvalidate() }
                let delegate = DownloadProgress(expected: asset.bytes, onChange: onChange)
                let (tmp, response) = try await session.download(for: request, delegate: delegate)
                if let code = (response as? HTTPURLResponse)?.statusCode, code != 200 {
                    throw ModelDownloadError("HTTP \(code)")
                }
                statusLine = "正在校验 \(asset.title) 的 SHA-256…"
                let digest = try await Task.detached(priority: .userInitiated) { try sha256File(tmp) }.value
                guard digest.lowercased() == asset.sha256.lowercased() else {
                    throw ModelDownloadError("SHA-256 不一致，文件可能没有下载完整")
                }
                onChange(1)
                let part = dest.appendingPathExtension("part")
                try? fm.removeItem(at: part)
                try? fm.removeItem(at: dest)
                try fm.moveItem(at: tmp, to: part)
                try fm.moveItem(at: part, to: dest)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
            }
        }
        throw lastError ?? ModelDownloadError("下载失败")
    }

    // MARK: optional one-click engine install

    func installDependencies() {
        guard !depsInstalling, brewAvailable else { return }
        depsInstalling = true
        depsLine = "正在用 Homebrew 安装或更新 llama.cpp、whisper.cpp（可能要几分钟）…"
        Task.detached {
            func runBrew(_ args: [String]) -> (Int32, String) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/brew")
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
                env["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
                p.environment = env
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                do {
                    try p.run()
                } catch {
                    return (-1, error.localizedDescription)
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()  // 必须排空，否则 brew 会卡在管道写入
                p.waitUntilExit()
                return (p.terminationStatus, String(decoding: data, as: UTF8.self))
            }
            let (code, errText) = runBrew(["install", "llama.cpp", "whisper.cpp"])
            if code == 0 {
                // Qwen3-ASR requires llama.cpp >= 1.2.0
                let (vc, vout) = runBrew(["list", "--versions", "llama.cpp"])
                if vc == 0 {
                    let parts = vout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
                    let ver = parts.last.map(String.init) ?? ""
                    let nums = ver.split(separator: ".").compactMap { Int($0) }
                    if nums.count >= 2, (nums[0], nums[1]) < (1, 2) {
                        _ = runBrew(["upgrade", "llama.cpp"])
                    }
                }
            }
            await MainActor.run {
                let s = ModelSetup.shared
                s.depsInstalling = false
                s.refresh()
                if code == -1 {
                    s.depsLine = "没能运行 Homebrew：\(errText)"
                } else {
                    s.depsLine = code == 0 ? "运行引擎已安装" : "Homebrew 退出码 \(code)"
                }
            }
        }
    }
}

/// Fires from URLSession's delegate queue (not the main actor).
private final class DownloadProgress: NSObject, URLSessionTaskDelegate {
    let expected: Int64
    let onChange: (Double) -> Void
    private var lastEmit: TimeInterval = 0

    init(expected: Int64, onChange: @escaping (Double) -> Void) {
        self.expected = expected
        self.onChange = onChange
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expected
        guard total > 0 else { return }
        let now = Date.timeIntervalSinceReferenceDate
        let fraction = min(1, max(0, Double(totalBytesWritten) / Double(total)))
        if fraction >= 1 || now - lastEmit >= 0.1 {
            lastEmit = now
            onChange(fraction)
        }
    }
}

func sha256File(_ url: URL) throws -> String {
    var hasher = SHA256()
    let fh = try FileHandle(forReadingFrom: url)
    defer { try? fh.close() }
    while true {
        let data = try fh.read(upToCount: 8 * 1_048_576) ?? Data()
        if data.isEmpty { break }
        hasher.update(data: data)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}
