// 文档校对: proofreading on a model you run yourself, on this Mac or on your own LAN
// (e.g. the Windows laptop's llama.cpp gateway over the Thunderbolt bridge). Any OpenAI-compatible
// server works (llama-server, the local-agent-gateway, LM Studio, Ollama). Addresses outside the
// private ranges are refused, so text never leaves your own network.
import AppKit
import Security
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Only private-network servers

/// 127/8, 10/8, 172.16/12, 192.168/16, 169.254/16, 100.64/10 (Tailscale), ::1, fc00::/7, fe80::/10,
/// `localhost`, `*.local` and single-label names (resolved by the LAN).
func isPrivateHost(_ host: String) -> Bool {
    let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if h == "localhost" || h.hasSuffix(".local") { return true }
    if h.contains(":") { return h == "::1" || h.hasPrefix("fc") || h.hasPrefix("fd") || h.hasPrefix("fe80") }
    let parts = h.split(separator: ".").compactMap { Int($0) }
    if parts.count == 4 {
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }
    return !h.contains(".") && !h.isEmpty  // a bare host name on the LAN
}

// MARK: - Token in the Keychain

enum Keychain {
    private static let service = "local.plum.translate.proofread"
    static func get() -> String {
        var out: AnyObject?
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    static func set(_ token: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(q as CFDictionary)
        guard !token.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(token.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Client

@MainActor
final class Proofreader: ObservableObject {
    static let shared = Proofreader()

    /// An OpenAI-compatible server on this Mac or the local network, e.g. llama-server on another computer.
    /// Empty until the user fills it in (or: defaults write local.plum.translate proofURL http://…).
    @AppStorage("proofURL") var url = ""
    @AppStorage("proofModel") var model = ""
    /// Read from the Keychain on first use and off the main thread: after each rebuild macOS asks once
    /// whether the app may read it, and windows and dictation must keep working while that prompt is open.
    @Published var token = "" { didSet { if !loadingToken { tokenLoaded = true; Keychain.set(token) } } }
    private var tokenLoaded = false, loadingToken = false
    @Published var models: [String] = []
    @Published var ok = false
    @Published var message = "还没连接"
    @Published var checking = false

    var shortName: String { model.isEmpty ? "默认" : model }

    var base: String? {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/v1") { s.removeLast(3) }
        guard let u = URL(string: s), let scheme = u.scheme, ["http", "https"].contains(scheme),
              let host = u.host, isPrivateHost(host) else { return nil }
        return s
    }

    private func loadToken() async {
        guard !tokenLoaded else { return }
        let saved = await Task.detached { Keychain.get() }.value
        guard !tokenLoaded else { return }   // the user typed one meanwhile
        loadingToken = true; token = saved; loadingToken = false
        tokenLoaded = true
    }

    private func request(_ path: String, base: String) -> URLRequest {
        var r = URLRequest(url: URL(string: base + path)!)
        if !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return r
    }

    /// GET /v1/models: is the server there, and which models does it offer?
    func check() async {
        guard let base else {
            ok = false
            message = url.trimmingCharacters(in: .whitespaces).isEmpty
                ? "先填校对服务的地址（局域网里的 OpenAI 兼容服务，如 http://192.168.1.20:8080）"
                : "只能填本机或局域网地址（如 http://192.168.1.20:8080），外网地址一律拒绝"
            return
        }
        checking = true
        defer { checking = false }
        await loadToken()
        var r = request("/v1/models", base: base)
        r.timeoutInterval = 4
        do {
            let (data, resp) = try await session.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                ok = false; message = code == 401 ? "需要访问令牌（或令牌不对）" : "服务返回 \(code)"; return
            }
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            models = ((obj?["data"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
            if !models.isEmpty, !models.contains(model) { model = models[0] }
            ok = true
            message = "已连接 · \(models.count) 个模型"
        } catch {
            ok = false
            message = "连不上 \(base)：\(error.localizedDescription)"
        }
    }

    static let system = """
    你是严谨的中英文校对编辑。只改正明确的错误：错别字、同音字误用、漏字多字、语法错误、标点误用、中英文混排的空格与全半角、明显的用词不当。
    不要润色、不要改写句式、不要改变原意、语气和专业术语，不要增删内容，保留原有换行和段落。
    只输出改正后的全文，不要任何解释、标题、引号或代码块。没有错误就原样输出。
    """

    /// Proofread one chunk (≤ ~1200 characters).
    func proofreadChunk(_ text: String) async throws -> String {
        guard let base else { throw NSError(domain: "Plum", code: 1, userInfo: [NSLocalizedDescriptionKey: "校对服务地址不是本机或局域网地址"]) }
        var body: [String: Any] = [
            "stream": true, "temperature": 0.1, "top_p": 0.9,
            "max_tokens": max(256, text.count * 2 + 128),
            "chat_template_kwargs": ["enable_thinking": false],  // Qwen-style models: answer directly
            "messages": [["role": "system", "content": Proofreader.system],
                         ["role": "user", "content": "请校对下面的文字：\n\n" + text]],
        ]
        if !model.isEmpty { body["model"] = model }
        var out = ""
        for try await piece in streamChat(base: base, body: body, token: token, timeout: 300) { out += piece }
        return Proofreader.tidy(out, original: text)
    }

    /// Drop thinking blocks, code fences and preambles; refuse answers that rewrote the text.
    static func tidy(_ raw: String, original: String) -> String {
        var s = raw.replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^```[a-zA-Z]*\n|\n```\s*$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^(改正后(的全文)?|校对后(的文字)?|校对结果)[：:]\s*"#, with: "", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let o = original.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return original }
        let ratio = Double(s.count) / Double(max(1, o.count))
        if ratio < 0.7 || ratio > 1.3 { return original }  // the model rewrote or explained: keep the original
        // keep the chunk's own leading/trailing whitespace
        let lead = original.prefix { $0.isWhitespace }, trail = String(original.reversed().prefix { $0.isWhitespace }.reversed())
        return lead + s + trail
    }

    /// Paragraph-aligned chunks so long documents fit small models and line breaks survive.
    static func chunks(_ text: String, limit: Int = 1200) -> [String] {
        var out: [String] = [], cur = ""
        for line in text.components(separatedBy: "\n") {
            let piece = line + "\n"
            if !cur.isEmpty, cur.count + piece.count > limit { out.append(cur); cur = "" }
            cur += piece
        }
        if !cur.isEmpty { out.append(cur) }
        if !text.hasSuffix("\n"), var last = out.popLast() { last.removeLast(); out.append(last) }
        return out
    }
}

// MARK: - Showing what changed

struct Diff {
    let marked: AttributedString
    let changes: Int
}

/// Character diff: deletions red and struck through, insertions green.
func diff(_ old: String, _ new: String) -> Diff {
    let a = Array(old), b = Array(new)
    var removed = Set<Int>(), inserted = Set<Int>()
    for c in b.difference(from: a) {
        switch c {
        case .remove(let o, _, _): removed.insert(o)
        case .insert(let o, _, _): inserted.insert(o)
        }
    }
    var out = AttributedString()
    var run = "", kind = 0, changes = 0  // 0 same, 1 removed, 2 inserted
    func flush() {
        guard !run.isEmpty else { return }
        var s = AttributedString(run)
        if kind == 1 { s.foregroundColor = .red; s.strikethroughStyle = .single; s.backgroundColor = Color.red.opacity(0.12) }
        if kind == 2 { s.foregroundColor = Color(red: 0.05, green: 0.55, blue: 0.2); s.backgroundColor = Color.green.opacity(0.15); s.underlineStyle = .single }
        out += s; run = ""
    }
    func put(_ ch: Character, _ k: Int) {
        if k != kind { flush(); if k != 0 && !(kind == 1 && k == 2) { changes += 1 }; kind = k }
        run.append(ch)
    }
    var i = 0, j = 0
    while i < a.count || j < b.count {
        if i < a.count, removed.contains(i) { put(a[i], 1); i += 1 }
        else if j < b.count, inserted.contains(j) { put(b[j], 2); j += 1 }
        else if i < a.count, j < b.count { put(b[j], 0); i += 1; j += 1 }
        else { break }
    }
    flush()
    return Diff(marked: out, changes: changes)
}

// MARK: - Proofreading the selection in another app (from the floating panel)

@MainActor
final class SelectionProofread: ObservableObject {
    static let shared = SelectionProofread()
    enum Phase { case idle, working, done }
    @Published var phase = Phase.idle
    @Published var original = ""
    @Published var corrected = ""
    @Published var note = ""

    func start() {
        Task { @MainActor in
            phase = .working; note = "读取选中的文字…"
            guard let text = await Inserter.copySelection(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                note = Inserter.frontIsUs ? "请先在 Pages / Word 里选中要校对的文字" : (Inserter.trusted() ? "没读到选中的文字" : "需要「辅助功能」权限")
                phase = .done; original = ""; corrected = ""; return
            }
            original = text; corrected = ""
            let p = Proofreader.shared
            if !p.ok { await p.check() }
            guard p.ok else { note = p.message; phase = .done; return }
            var out = ""
            let parts = Proofreader.chunks(text)
            for (k, c) in parts.enumerated() {
                note = parts.count > 1 ? "校对中 \(k + 1)/\(parts.count)…" : "校对中…（\(p.shortName)）"
                do { out += try await p.proofreadChunk(c) } catch { note = "校对失败：\(error.localizedDescription)"; out += c }
            }
            corrected = out
            let d = diff(original, corrected)
            note = d.changes == 0 ? "没有发现错误" : "改了 \(d.changes) 处（红色删去，绿色加入）"
            phase = .done
        }
    }

    /// The selection is still active in the document, so pasting replaces it.
    func replace() {
        Task { @MainActor in
            if await Inserter.paste(corrected) { close() } else { note = "替换失败：先点回文档，保持文字选中" }
        }
    }

    func close() { phase = .idle; original = ""; corrected = ""; note = "" }
}

struct SelectionReview: View {
    @ObservedObject var s = SelectionProofread.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if s.phase == .working { ProgressView().controlSize(.small) }
                Text(s.note).font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            if !s.corrected.isEmpty {
                ScrollView { Text(diff(s.original, s.corrected).marked).font(.system(size: 13)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(minHeight: 50, maxHeight: 140)
            }
            HStack {
                Button("替换选中文字") { s.replace() }.buttonStyle(.borderedProminent).tint(plum)
                    .disabled(s.corrected.isEmpty || s.corrected == s.original)
                Button("复制结果") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s.corrected, forType: .string)
                }.disabled(s.corrected.isEmpty)
                Spacer()
                Button("关闭") { s.close() }
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
    }
}

// MARK: - Whole-document tab in the main window

struct ProofreadPane: View {
    @ObservedObject var p = Proofreader.shared
    @State private var source = ""
    @State private var result = ""
    @State private var fileName = ""
    @State private var info = ""
    @State private var job: Task<Void, Never>?
    @State private var showMarks = true
    @State private var checked = ""   // the text the current result belongs to

    var body: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text("校对服务").font(.system(size: 12.5, weight: .semibold))
                    TextField("http://192.168.1.20:8080", text: $p.url)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await p.check() } }
                        .frame(maxWidth: .infinity)
                    SecureField("访问令牌（可空）", text: $p.token)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 155)
                    Button(p.checking ? "连接中…" : "连接") { Task { await p.check() } }
                        .buttonStyle(.borderedProminent)
                        .tint(plum)
                        .disabled(p.checking)
                }
                HStack(spacing: 10) {
                    Picker("模型", selection: $p.model) {
                        if p.models.isEmpty { Text(p.model.isEmpty ? "默认模型" : p.model).tag(p.model) }
                        ForEach(p.models, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                    StatusPill(text: p.ok ? "已连接" : "未连接", color: p.ok ? .green : .secondary)
                    Text(p.message)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
            }
            .plumCard(padding: 14, radius: 14)

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(fileName.isEmpty ? "原文" : "原文 · \(fileName)")
                            .font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                        Spacer()
                        Button("打开文件…") { open() }.controlSize(.small)
                        Button("粘贴") { source = NSPasteboard.general.string(forType: .string) ?? source; fileName = "" }.controlSize(.small)
                        Button("清空") { source = ""; result = ""; info = ""; fileName = "" }.controlSize(.small)
                    }
                    TextEditor(text: $source)
                        .font(.system(size: 14))
                        .lineSpacing(4)
                        .scrollContentBackground(.hidden)
                        .plumWell(padding: 10, radius: 10)
                }
                .plumCard(padding: 14, radius: 14)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("校对结果").font(.system(size: 13.5, weight: .semibold))
                        Toggle("标出修改", isOn: $showMarks).toggleStyle(.checkbox).font(.system(size: 11.5))
                        Spacer()
                        Button("复制") {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(result, forType: .string)
                        }.controlSize(.small).disabled(result.isEmpty)
                        Button("另存为…") { save() }.controlSize(.small).disabled(result.isEmpty)
                    }
                    ScrollView {
                        Group {
                            if showMarks, job == nil, !result.isEmpty { Text(diff(checked, result).marked) }
                            else {
                                Text(result.isEmpty ? "校对后的文本会显示在这里，红色删除、绿色新增…" : result)
                                    .foregroundStyle(result.isEmpty ? .tertiary : .primary)
                            }
                        }
                        .font(.system(size: 14))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .plumWell(padding: 12, radius: 10)
                }
                .plumCard(padding: 14, radius: 14)
            }
            HStack(spacing: 8) {
                Image(systemName: "lock.shield").foregroundStyle(.secondary)
                Text(info.isEmpty ? "文字只发给本机或局域网私网地址，外网地址一律拒绝" : info)
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                if job != nil {
                    Button("停止") { job?.cancel(); job = nil }.keyboardShortcut(".", modifiers: .command)
                } else {
                    Button("开始校对  ⌘↩") { run() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent).tint(plum)
                        .controlSize(.large)
                        .disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .task { if !p.ok { await p.check() } }
    }

    private func run() {
        let text = source
        result = ""
        checked = text
        let started = Date()
        job = Task { @MainActor in
            if !p.ok { await p.check() }
            guard p.ok else { info = p.message; job = nil; return }
            let parts = Proofreader.chunks(text)
            var out = ""
            for (k, c) in parts.enumerated() {
                if Task.isCancelled { break }
                info = "校对中 \(k + 1)/\(parts.count) 段…（\(p.shortName)）"
                do { out += try await p.proofreadChunk(c) } catch {
                    if Task.isCancelled { break }
                    info = "第 \(k + 1) 段失败，已保留原文：\(error.localizedDescription)"; out += c
                }
                result = out
            }
            if Task.isCancelled { info = "已停止"; job = nil; return }
            result = out
            let d = diff(text, out)
            info = String(format: "完成：改了 %d 处，用时 %.1f 秒（红色是删去的，绿色是改成的）", d.changes, Date().timeIntervalSince(started))
            job = nil
        }
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .rtf, UTType(filenameExtension: "md")!, UTType(filenameExtension: "docx")!]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.pathExtension.lowercased() == "docx" || url.pathExtension.lowercased() == "rtf" {
            source = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string ?? ""
        } else {
            source = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        fileName = url.lastPathComponent; result = ""; info = ""
    }

    private func save() {
        let panel = NSSavePanel()
        let stem = fileName.isEmpty ? "校对结果" : (fileName as NSString).deletingPathExtension + "（已校对）"
        panel.nameFieldStringValue = stem + ".docx"
        panel.allowedContentTypes = [UTType(filenameExtension: "docx")!, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.pathExtension.lowercased() == "docx" {
            let attr = NSAttributedString(string: result, attributes: [.font: NSFont.systemFont(ofSize: 12)])
            if let d = try? attr.data(from: NSRange(location: 0, length: attr.length),
                                      documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]) {
                try? d.write(to: url)
            }
        } else {
            try? result.write(to: url, atomically: true, encoding: .utf8)
        }
        info = "已保存：\(url.path)"
    }
}
