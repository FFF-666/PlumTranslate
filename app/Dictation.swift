// 语音输入：a floating panel that types what you say into the document you are editing
// (Pages, Word, TextEdit, any text field). Speech → the same resident whisper-server as live
// translation, all on this Mac. Each finished sentence is pasted into the front app.
import AppKit
import ApplicationServices
import AVFoundation
import Carbon.HIToolbox
import Security
import SwiftUI

// MARK: - Global hot key (Carbon: needs no extra permission)

enum HotKey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var refs: [EventHotKeyRef] = []
    private static var installed = false

    static func register(keyCode: UInt32, modifiers: UInt32, _ action: @escaping () -> Void) {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
                let id = hk.id
                DispatchQueue.main.async { HotKey.actions[id]?() }
                return noErr
            }, 1, &spec, nil, nil)
        }
        let id = UInt32(actions.count + 1)
        actions[id] = action
        var ref: EventHotKeyRef?
        if RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x504C_554D), id: id),
                               GetApplicationEventTarget(), 0, &ref) == noErr, let ref { refs.append(ref) }
    }
}

// MARK: - Typing into the front app (clipboard + ⌘V, clipboard put back afterwards)

@MainActor
enum Inserter {
    /// Pasting into another app needs 「辅助功能」 permission. `ask` shows the system prompt once.
    static func trusted(ask: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: ask] as CFDictionary)
    }

    /// True when the running app is ad-hoc signed (its cdhash changes on every rebuild).
    static var isAdHocSigned: Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let rawFlags = dict[kSecCodeInfoFlags as String] as? UInt32 else { return false }
        return (rawFlags & SecCodeSignatureFlags.adhoc.rawValue) != 0
    }

    static func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    private static let pb = NSPasteboard.general
    /// Marks our temporary clipboard contents so clipboard managers skip them.
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private static func snapshot() -> [NSPasteboardItem] {
        (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
    }

    private static func restore(_ items: [NSPasteboardItem]) {
        pb.clearContents()
        if !items.isEmpty { pb.writeObjects(items) }
    }

    static func key(_ code: Int, _ flags: CGEventFlags = []) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
    }

    static var frontIsUs: Bool { NSWorkspace.shared.frontmostApplication == NSRunningApplication.current }

    /// System password / permission prompts. A keychain prompt can pop up while dictation is running
    /// and becomes the front app: nothing is ever pasted or pressed there.
    private static let systemPrompts: Set<String> = [
        "com.apple.SecurityAgent", "com.apple.coreautha", "com.apple.LocalAuthentication.UIAgent",
        "com.apple.loginwindow", "com.apple.UserNotificationCenter", "com.apple.ScreenSaver.Engine",
    ]
    static var frontIsSystemPrompt: Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return true }
        return systemPrompts.contains(app.bundleIdentifier ?? "") || app.localizedName == "SecurityAgent"
    }
    /// Somewhere it is all right to type: another app, not a system prompt.
    static var frontIsTarget: Bool { !frontIsUs && !frontIsSystemPrompt }

    /// Press a key for a voice command, unless the front app is us or a system prompt.
    static func command(_ code: Int, _ flags: CGEventFlags) -> Bool {
        guard trusted(), frontIsTarget else { return false }
        key(code, flags)
        return true
    }

    /// Paste `text` where the cursor is in the front app; the user's clipboard is put back after.
    static func paste(_ text: String) async -> Bool {
        guard !text.isEmpty, trusted(), frontIsTarget else { return false }
        let saved = snapshot()
        pb.clearContents()
        pb.setString(text, forType: .string)
        pb.setString("", forType: transient)
        let ours = pb.changeCount
        key(kVK_ANSI_V, .maskCommand)
        try? await Task.sleep(nanoseconds: 300_000_000)  // let the app read the clipboard first
        if pb.changeCount == ours { restore(saved) }
        return true
    }

    /// The text selected in the front app (copied with ⌘C, clipboard put back after).
    static func copySelection() async -> String? {
        guard trusted(), frontIsTarget else { return nil }
        let saved = snapshot()
        let before = pb.changeCount
        key(kVK_ANSI_C, .maskCommand)
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 40_000_000)
            if pb.changeCount != before { break }
        }
        guard pb.changeCount != before else { return nil }
        let text = pb.string(forType: .string)
        restore(saved)
        return text
    }
}

// MARK: - Dictation

/// Words that act as commands instead of being typed, keyed by toneless pinyin / lower-case English
/// without spaces, so a homophone Whisper picks (换航, 换杭, 撤消) still works.
let voiceCommands: [String: (code: Int, flags: CGEventFlags, label: String)] = [
    // 换行 is ⇧Return: a line break in Pages / Word, and in chat apps a new line instead of sending the message.
    "huanhang": (kVK_Return, .maskShift, "换行"), "huanxing": (kVK_Return, .maskShift, "换行"),  // 换行 (行 read either way)
    "xiayihang": (kVK_Return, .maskShift, "换行"), "xiayixing": (kVK_Return, .maskShift, "换行"), // 下一行
    "newline": (kVK_Return, .maskShift, "换行"),
    // 另起一段 is a plain Return: a new paragraph in documents (it sends the message in most chat apps).
    "lingqiyiduan": (kVK_Return, [], "换段"), "xinduanluo": (kVK_Return, [], "换段"), "newparagraph": (kVK_Return, [], "换段"),
    "chexiao": (kVK_ANSI_Z, .maskCommand, "撤销"), "chehui": (kVK_ANSI_Z, .maskCommand, "撤销"), "undothat": (kVK_ANSI_Z, .maskCommand, "撤销"),
]

/// Tidy one dictated sentence: simplified characters, closing punctuation, no hallucinated filler.
func cleanDictation(_ raw: String, simplified: Bool) -> String {
    var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if simplified, isChinese(t) { t = t.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? t }
    guard let last = t.unicodeScalars.last else { return t }
    if isCJK(last), !"。！？，、；：…」』）”".unicodeScalars.contains(last) { t += "。" }
    return t
}

/// Whisper's initial prompt: nudges Chinese towards simplified characters with punctuation.
func dictationPrompt(_ language: String) -> String? {
    switch language {
    case "zh": return "以下是普通话的句子，使用简体中文，并带有标点符号。"
    case "en": return "Hello. This is a dictated sentence, with punctuation."
    default: return nil
    }
}

private let junkRE = try! NSRegularExpression(
    pattern: #"^[\[(（【*♪].*[\])）】*♪]$|^(谢谢观看|谢谢大家|请不吝点赞.*|字幕由.*|Thank you\.?|Thanks for watching!?|you|Bye\.?)$"#,
    options: [.caseInsensitive])

/// Things Whisper makes up from silence or noise.
func isWhisperJunk(_ s: String) -> Bool {
    junkRE.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
}

/// The voice command a recognised sentence is, if any (short sentences only).
func voiceCommand(_ raw: String) -> (code: Int, flags: CGEventFlags, label: String)? {
    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    guard !t.isEmpty, t.count <= 16 else { return nil }
    let latin = (t.applyingTransform(.mandarinToLatin, reverse: false) ?? t)
        .applyingTransform(.stripDiacritics, reverse: false) ?? t
    let key = latin.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    return voiceCommands[key]
}

@MainActor
final class Dictation: ObservableObject {
    static let shared = Dictation()

    enum Output: String, CaseIterable, Identifiable {
        case original = "原话", toEnglish = "译成英文", toChinese = "译成中文"
        var id: String { rawValue }
    }

    @Published var running = false
    @Published var status = "点一下目标输入框，再点麦克风说话" { didSet { debugLog("dictation: \(status)") } }
    @Published var level: Float = 0
    @Published var recent: [String] = []
    @Published var targetApp = ""
    @Published var translating = false
    @AppStorage("dictLanguage") var language = "zh"
    @AppStorage("dictOutput") var output = Output.original.rawValue
    @AppStorage("dictSimplified") var simplified = true
    @AppStorage("dictDevice") var device = -1
    @AppStorage("endSilence") var endSilence = 0.45

    private let mic = MicCapture()
    private let segmenter = Segmenter()
    private let audioQueue = DispatchQueue(label: "plum.dictation")
    private var finals: [[Float]] = []
    private var busy = false
    private var lastWasLatin = false
    private var levelTick = Date.distantPast
    private var lastTargetPID: pid_t?

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app != NSRunningApplication.current else { return }
            let bid = app.bundleIdentifier ?? ""
            if bid == "com.apple.SecurityAgent" || bid == "com.apple.coreautha"
                || bid == "com.apple.LocalAuthentication.UIAgent" || bid == "com.apple.loginwindow"
                || bid == "com.apple.UserNotificationCenter" || bid == "com.apple.ScreenSaver.Engine" {
                return
            }
            let name = app.localizedName ?? ""
            let pid = app.processIdentifier
            Task { @MainActor in
                Dictation.shared.lastTargetPID = pid
                Dictation.shared.targetApp = name
            }
        }
        if let app = NSWorkspace.shared.frontmostApplication, app != NSRunningApplication.current {
            lastTargetPID = app.processIdentifier
            targetApp = app.localizedName ?? ""
        }
    }

    private var prompt: String? { dictationPrompt(language) }

    func toggle() { running ? stop() : start() }

    func start() {
        guard !running else { return }
        if !Inserter.trusted(ask: true) {
            status = "需要「辅助功能」权限：已请求弹窗；请在系统设置 → 隐私与安全性 → 辅助功能 中打开「梅花转译」"
            Inserter.openAccessibilitySettings()
            return
        }
        Live.shared.stop()  // one capture at a time
        // Running from here on, so a stop while the microphone prompt or the model load is pending
        // cancels the start instead of being ignored (it used to start listening afterwards anyway).
        running = true
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            status = "请在弹窗里允许使用麦克风"
        } else {
            status = "正在启动语音输入…"
        }
        withMicrophone({ Task { await Dictation.shared.begin() } },
                       denied: { Dictation.shared.running = false; Dictation.shared.status = $0 })
    }

    private func begin() async {
        guard running else { return }  // stopped while waiting for the microphone permission
        if !Speech.shared.ready { status = "正在加载语音模型（第一次约 5–10 秒）…" }
        let needsMT = output != Output.original.rawValue && Engine.shared.state != .ready
        if let err = await Speech.shared.ensure(alsoNeedGB: needsMT ? Engine.shared.smallestNeedGB : 0) {
            status = err; running = false; return
        }
        guard running else { return }
        let seg = segmenter
        audioQueue.sync {
            seg.reset(); seg.endSilence = endSilence
            seg.onStart = { Task { @MainActor in Dictation.shared.status = "在听…" } }
            seg.onFinal = { a, _ in Task { @MainActor in Dictation.shared.sentence(a) } }
        }
        if let err = mic.start(device: device, queue: audioQueue, onSamples: { samples in
            seg.feed(samples)
            var sum: Float = 0
            for s in samples { sum += s * s }
            let rms = (sum / Float(max(1, samples.count))).squareRoot()
            Task { @MainActor in Dictation.shared.meter(rms) }
        }) {
            status = err; running = false; return
        }
        lastWasLatin = false
        status = (targetApp.isEmpty ? "正在听…先点一下要输入的文档" : "正在听 → 输入到「\(targetApp)」")
            + (Speech.shared.note.map { "。\($0)" } ?? "")
    }

    func stop() {
        guard running else { return }
        running = false
        mic.stop()
        level = 0
        status = "已停止"
    }

    func setPause(_ s: Double) { endSilence = s; audioQueue.async { self.segmenter.endSilence = s } }

    private func meter(_ rms: Float) {
        guard running, Date().timeIntervalSince(levelTick) > 0.08 else { return }
        levelTick = Date()
        level = min(1, sqrt(rms) * 4)  // rough loudness for the meter
    }

    private func sentence(_ audio: [Float]) {
        guard running, !audio.isEmpty else { return }
        finals.append(audio)
        next()
    }

    /// One sentence at a time, in order: recognise → (translate) → type.
    private func next() {
        guard !busy, !finals.isEmpty else { return }
        busy = true
        let audio = finals.removeFirst()
        Task { @MainActor in
            defer { busy = false; next() }
            status = "识别中…"
            let raw = (try? await Speech.shared.recognize(audio, language: language, prompt: prompt)) ?? ""
            if raw.isEmpty || isWhisperJunk(raw) || raw == prompt { status = running ? "正在听…" : status; return }
            if let cmd = voiceCommand(raw) {
                guard Inserter.command(cmd.code, cmd.flags) else { status = blockedMessage; return }
                remember("⏎ \(cmd.label)")
                lastWasLatin = false
                status = running ? "正在听…" : "已停止"
                return
            }
            var text = cleanDictation(raw, simplified: simplified)
            if let o = Output(rawValue: output), o != .original {
                translating = true
                defer { translating = false }
                if Engine.shared.state != .ready { status = "正在加载翻译模型…" }
                guard await Engine.shared.ensureReady() else {
                    status = "翻译模型没加载（多半是内存不够），先输入原话"; await type(text); return
                }
                status = "翻译中…"
                let target = languages.first { $0.id == (o == .toEnglish ? "en" : "zh") }!
                if let t = try? await translateAll(text, target: target, base: Engine.shared.base), !t.isEmpty {
                    text = cleanDictation(t, simplified: simplified)
                }
                Engine.shared.touch()
            }
            await type(text)
        }
    }

    private func type(_ text: String) async {
        var t = text
        // English sentences after one another need a space; Chinese ones do not.
        if lastWasLatin, let f = t.unicodeScalars.first, !isCJK(f) { t = " " + t }
        debugLog("dictation: typing \(t.count) chars")  // length only, never the words
        // If focus is still inside 梅花转译, hand focus back to the last target app so text pastes directly.
        if Inserter.frontIsUs, let pid = lastTargetPID,
           let target = NSRunningApplication(processIdentifier: pid), !target.isTerminated {
            target.activate(options: [])
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 25_000_000)
                if !Inserter.frontIsUs { break }
            }
        }
        if await Inserter.paste(t) {
            lastWasLatin = t.unicodeScalars.last.map { !isCJK($0) } ?? false
            remember(text)
            status = running ? "已输入到「\(targetApp)」，继续说…" : "已停止"
        } else if Inserter.frontIsUs {
            remember(text)
            status = "没有输入：请先点一下要输入的文档（文字已记在下面，可复制）"
        } else if Inserter.frontIsSystemPrompt {
            remember(text)
            status = blockedMessage
        } else {
            remember(text)
            status = "没有「辅助功能」权限，无法输入到其他 App"
        }
    }

    private var blockedMessage: String { "没有输入：最前面是系统的密码/权限对话框，先处理它（文字可在「…」菜单里复制）" }

    private func remember(_ s: String) {
        recent.append(s)
        if recent.count > 30 { recent.removeFirst(recent.count - 30) }
    }
}

extension Live {
    static func isJunk(_ s: String) -> Bool { isWhisperJunk(s) }
}

// MARK: - Floating panel

/// A small borderless pill: always on top, on every Space, and never takes focus from the document.
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DictationPanel: NSObject, ObservableObject {
    static let shared = DictationPanel()
    private var panel: FloatingPanel?

    @Published private(set) var isVisible = false

    func toggle() { isVisible ? hide() : show() }

    /// Called from the main window's 「开始说话」: show the top-right floating pill, tuck away the
    /// main window so the user can click their target text box and tap the pill's mic, and pre-warm
    /// Qwen3-ASR in the background so recognition starts promptly.
    func enterFloatingMode() {
        show()
        for w in NSApp.windows where w !== panel && w.isVisible {
            w.orderOut(nil)
        }
        if Inserter.trusted(ask: false) {
            Task { _ = await Speech.shared.ensure() }
        }
    }

    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let main = NSApp.windows.first(where: { $0 !== panel && $0.title == "梅花转译" })
            ?? NSApp.windows.first(where: { $0 !== panel }) {
            main.makeKeyAndOrderFront(nil)
        }
    }

    func show() {
        if panel == nil {
            let p = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 56),
                                  styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .floating
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.becomesKeyOnlyIfNeeded = true
            p.isMovableByWindowBackground = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isReleasedWhenClosed = false
            p.contentView = NSHostingView(rootView: DictationView())
            p.setFrameAutosaveName("PlumDictationPill")
            p.setFrameUsingName("PlumDictationPill")
            panel = p
            // A display was unplugged or rearranged: bring the panel back when the screens change.
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                   object: nil, queue: .main) { _ in
                Task { @MainActor in DictationPanel.shared.keepOnScreen() }
            }
        }
        keepOnScreen()
        panel?.orderFrontRegardless()
        isVisible = true
        UserDefaults.standard.set(true, forKey: "openDictationPanel")
    }

    /// The saved position can be on a display that is no longer there (it was found 1 000 points off
    /// screen after an external monitor was unplugged): if the panel is not fully visible on any
    /// screen, put it at the top right of the main screen.
    func keepOnScreen() {
        guard let p = panel else { return }
        if NSScreen.screens.contains(where: { $0.visibleFrame.contains(p.frame) }) { return }
        guard let v = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        p.setFrameTopLeftPoint(NSPoint(x: v.maxX - p.frame.width - 20, y: v.maxY - 20))
    }

    func hide() {
        Dictation.shared.stop()
        panel?.orderOut(nil)
        isVisible = false
        UserDefaults.standard.set(false, forKey: "openDictationPanel")
        if !NSApp.windows.contains(where: { $0.isVisible && $0 !== panel }) { NSApp.terminate(nil) }
    }
}

struct DictationView: View {
    @ObservedObject var d = Dictation.shared
    @ObservedObject var proof = Proofreader.shared
    @AppStorage("asrEngine") private var asr = ASRChoice.auto.rawValue  // applied the next time listening starts
    @ObservedObject var sel = SelectionProofread.shared

    /// The second line: the last thing typed while it is fresh, otherwise the status.
    private var line2: String {
        if d.running, let last = d.recent.last, d.status.hasPrefix("已输入") { return last }
        return d.status
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { d.toggle() } label: {
                    ZStack {
                        Circle().stroke(plum.opacity(0.35), lineWidth: 3)
                            .frame(width: 34 + CGFloat(d.level) * 10, height: 34 + CGFloat(d.level) * 10)
                            .opacity(d.running ? 1 : 0)
                        Circle().fill(d.running ? plum : plum.opacity(0.12)).frame(width: 34, height: 34)
                        Image(systemName: d.running ? "stop.fill" : "mic.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(d.running ? .white : plum)
                    }
                    .frame(width: 42, height: 42)
                }
                .buttonStyle(.plain)
                .help(d.running ? "停止（⌃⌥D）" : "开始语音输入（⌃⌥D）")

                VStack(alignment: .leading, spacing: 1) {
                    Text(d.targetApp.isEmpty ? "语音输入" : "→ \(d.targetApp)")
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(line2).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button { sel.start() } label: {
                    Image(systemName: "text.badge.checkmark").font(.system(size: 14))
                        .foregroundStyle(proof.ok ? plum : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(sel.phase == .working)
                .accessibilityLabel("校对选中文字")
                .help(proof.ok ? "校对选中文字（\(proof.shortName)，只在局域网里）" : "校对选中文字（校对模型还没连上：\(proof.message)）")

                Menu {
                    Picker("说的语言", selection: $d.language) {
                        Text("自动识别").tag("auto"); Text("中文").tag("zh"); Text("英文").tag("en")
                    }
                    Picker("输入内容", selection: $d.output) {
                        ForEach(Dictation.Output.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Picker("停顿多久算一句", selection: Binding(get: { d.endSilence }, set: { d.setPause($0) })) {
                        ForEach(pauseSteps, id: \.self) { Text(String(format: "%.2g 秒", $0)).tag($0) }
                    }
                    Toggle("中文转成简体", isOn: $d.simplified)
                    Picker("语音识别模型", selection: $asr) {
                        ForEach(ASRChoice.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Divider()
                    Button("复制刚才说的全部") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(d.recent.filter { !$0.hasPrefix("⏎") }.joined(separator: "\n"), forType: .string)
                    }
                    .disabled(d.recent.isEmpty)
                    Button("打开主窗口") {
                        DictationPanel.shared.showMainWindow()
                    }
                    Button("关闭悬浮窗") { DictationPanel.shared.hide() }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 14))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            if sel.phase != .idle { SelectionReview() }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.secondary.opacity(0.2)))
        .fixedSize(horizontal: false, vertical: true)
        .task { await proof.check() }
    }
}
